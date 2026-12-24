//! 重启只作用于当前登录会话、已核对完整安装路径的 Codex GUI 进程。
//! 进程名仅用于减少查询次数，不能据此结束进程；持有句柄避免等待期间误操作复用的 PID。

use crate::error::{AppError, Result};
use std::path::Path;

#[cfg(windows)]
mod windows {
    use super::*;
    use std::os::windows::io::{AsRawHandle, FromRawHandle, OwnedHandle};
    use std::time::Duration;
    use windows_sys::Win32::{
        Foundation::{
            CompareObjectHandles, GetLastError, ERROR_INVALID_PARAMETER, ERROR_NO_MORE_FILES,
            HANDLE, INVALID_HANDLE_VALUE, WAIT_OBJECT_0, WAIT_TIMEOUT,
        },
        Storage::FileSystem::SYNCHRONIZE,
        System::{
            Diagnostics::ToolHelp::{
                CreateToolhelp32Snapshot, Process32FirstW, Process32NextW, PROCESSENTRY32W,
                TH32CS_SNAPPROCESS,
            },
            RemoteDesktop::ProcessIdToSessionId,
            Threading::{
                OpenProcess, QueryFullProcessImageNameW, TerminateProcess, WaitForSingleObject,
                PROCESS_QUERY_LIMITED_INFORMATION, PROCESS_TERMINATE,
            },
        },
    };

    struct DesktopProcess {
        pid: u32,
        handle: OwnedHandle,
    }

    impl DesktopProcess {
        /// 先打开句柄再核对路径，只有确实属于目标安装的进程才进入关闭列表。
        /// 查询失败与已经退出分开处理；无法确认身份时停止操作，交给用户手动退出。
        fn open(pid: u32, executable: &Path) -> Result<Option<Self>> {
            // 诊断和路径筛选只需要查询与等待权限，同名的 CLI 和其他安装不申请结束权限。
            let rights = PROCESS_QUERY_LIMITED_INFORMATION | SYNCHRONIZE;
            let raw = unsafe { OpenProcess(rights, 0, pid) };
            if raw.is_null() {
                if unsafe { GetLastError() } == ERROR_INVALID_PARAMETER {
                    return Ok(None);
                }
                return Err(AppError::internal(
                    "暂时无法确认 Codex App 的进程权限，请先手动退出桌面后重试。",
                ));
            }
            let handle = unsafe { OwnedHandle::from_raw_handle(raw.cast()) };
            let mut path = vec![0u16; 32768];
            let mut length = path.len() as u32;
            if unsafe { QueryFullProcessImageNameW(raw, 0, path.as_mut_ptr(), &mut length) } == 0 {
                // Windows 在退出收尾期间可能已经无法查询映像，但进程句柄尚未置为退出。
                // 给它短暂完成退出的机会，避免多窗口同时关闭时把正常离开误报成权限问题。
                if unsafe { WaitForSingleObject(raw, 200) } == WAIT_OBJECT_0 {
                    return Ok(None);
                }
                return Err(AppError::internal(
                    "暂时无法确认 Codex App 的程序路径，请先手动退出桌面后重试。",
                ));
            }
            let actual =
                std::path::PathBuf::from(String::from_utf16_lossy(&path[..length as usize]));
            if !crate::desktop::same_path(&actual, executable) {
                return Ok(None);
            }
            Ok(Some(Self { pid, handle }))
        }

        fn raw(&self) -> HANDLE {
            self.handle.as_raw_handle().cast()
        }

        fn exited(&self) -> Result<bool> {
            match unsafe { WaitForSingleObject(self.raw(), 0) } {
                WAIT_OBJECT_0 => Ok(true),
                WAIT_TIMEOUT => Ok(false),
                _ => Err(AppError::internal(
                    "暂时无法确认 Codex App 是否已退出，请手动检查后重试。",
                )),
            }
        }

        /// 仅在确认重启后调用。原查询句柄始终保留，新的结束句柄必须指向同一个
        /// Windows 进程对象，防止 PID 变化或复用时误伤后来启动的实例。
        /// 返回值仅表示系统是否接受请求，进程是否已退出要通过原句柄单独确认。
        fn request_termination(&self) -> bool {
            let raw = unsafe { OpenProcess(PROCESS_TERMINATE, 0, self.pid) };
            if raw.is_null() {
                return false;
            }
            let target = unsafe { OwnedHandle::from_raw_handle(raw.cast()) };
            unsafe {
                CompareObjectHandles(self.raw(), target.as_raw_handle()) != 0
                    && TerminateProcess(target.as_raw_handle(), 1) != 0
            }
        }
    }

    /// 进程可能在快照之后自行退出。仍在运行却无法核验会话时停止，不凭名称猜测。
    fn in_session(pid: u32, session: u32) -> Result<bool> {
        let mut actual = 0;
        if unsafe { ProcessIdToSessionId(pid, &mut actual) } != 0 {
            return Ok(actual == session);
        }
        if !crate::platform::process_exists(pid) {
            return Ok(false);
        }
        Err(AppError::internal(
            "暂时无法确认 Codex App 所属的 Windows 会话，请先手动退出桌面后重试。",
        ))
    }

    /// 仅枚举当前登录会话中的目标 GUI，避开同名 CLI、其他应用和其他登录会话。
    fn collect(executable: &Path) -> Result<Vec<DesktopProcess>> {
        let mut session = 0;
        if unsafe { ProcessIdToSessionId(std::process::id(), &mut session) } == 0 {
            return Err(AppError::internal(
                "暂时无法检查当前 Windows 会话，请稍后重试。",
            ));
        }
        let raw = unsafe { CreateToolhelp32Snapshot(TH32CS_SNAPPROCESS, 0) };
        if raw == INVALID_HANDLE_VALUE {
            return Err(AppError::internal(
                "暂时无法检查 Codex App 的运行状态，请稍后重试。",
            ));
        }
        let snapshot = unsafe { OwnedHandle::from_raw_handle(raw.cast()) };
        let mut entry: PROCESSENTRY32W = unsafe { std::mem::zeroed() };
        entry.dwSize = std::mem::size_of_val(&entry) as u32;
        let mut found = unsafe { Process32FirstW(snapshot.as_raw_handle().cast(), &mut entry) };
        let mut processes = Vec::new();
        while found != 0 {
            let end = entry
                .szExeFile
                .iter()
                .position(|value| *value == 0)
                .unwrap_or(entry.szExeFile.len());
            let name = String::from_utf16_lossy(&entry.szExeFile[..end]);
            let pid = entry.th32ProcessID;
            if pid != std::process::id()
                && executable
                    .file_name()
                    .is_some_and(|file| file.to_string_lossy().eq_ignore_ascii_case(&name))
                && in_session(pid, session)?
            {
                // 先跳过其他登录会话，避免请求无关进程的权限。拿到原始句柄后再复核，
                // 防止 PID 在快照与打开进程之间被另一个会话复用。
                if let Some(process) = DesktopProcess::open(pid, executable)? {
                    if !process.exited()? && in_session(pid, session)? {
                        processes.push(process);
                    }
                }
            }
            found = unsafe { Process32NextW(snapshot.as_raw_handle().cast(), &mut entry) };
        }
        if unsafe { GetLastError() } != ERROR_NO_MORE_FILES {
            return Err(AppError::internal(
                "Codex App 的进程检查暂时没有完成，请稍后重试。",
            ));
        }
        Ok(processes)
    }

    pub(super) fn running(executable: &Path) -> Result<bool> {
        Ok(!collect(executable)?.is_empty())
    }

    /// 本机与远程共用此入口。调用方已取得本次重启确认，只采集一次目标快照，
    /// 不按名称结束进程树，也不从连接记录读取 PID。新实例由重新打开前的只读检查处理。
    pub(super) async fn stop(executable: &Path) -> Result<()> {
        close_processes(&collect(executable)?).await
    }

    async fn close_processes(processes: &[DesktopProcess]) -> Result<()> {
        // 确认后立即结束所有仍存活的目标，包括已收起到托盘、没有窗口的子进程。
        // 主进程退出时可能连带结束其他进程，因此单次请求失败不能直接断言仍有残留。
        let mut rejected = false;
        for process in processes {
            if !process.exited()? && !process.request_termination() {
                rejected = true;
            }
        }

        // TerminateProcess 是异步的。只等待内核确认退出，全部结束就立即返回。
        // 文件或驱动仍忙时设置上限，超时由调用方保留连接记录，禁止重复启动。
        let deadline = tokio::time::Instant::now() + Duration::from_secs(3);
        loop {
            if processes.iter().try_fold(true, |all, process| {
                process.exited().map(|exited| all && exited)
            })? {
                return Ok(());
            }
            if tokio::time::Instant::now() >= deadline {
                return Err(AppError::internal(if rejected {
                    "无法结束已核验的 Codex App 进程，请检查桌面权限后重试。"
                } else {
                    "Codex App 进程仍未结束，请在任务管理器中检查后重试。"
                }));
            }
            tokio::time::sleep(Duration::from_millis(25)).await;
        }
    }

    #[cfg(test)]
    mod tests {
        use super::*;
        use std::process::{Child, Command, Stdio};

        struct Fixture(Child);
        impl Drop for Fixture {
            fn drop(&mut self) {
                let _ = self.0.kill();
                let _ = self.0.wait();
            }
        }

        /// 用独立测试子进程模拟无响应桌面，测试失败时也只回收本次创建的进程。
        fn fixture(executable: &Path) -> Fixture {
            use std::io::{BufRead, BufReader};
            use std::os::windows::process::CommandExt;
            let mut child = Command::new(executable)
                .args([
                    "--exact",
                    "desktop_process::windows::tests::restart_fixture",
                    "--ignored",
                    "--nocapture",
                ])
                .env("CODEX_REMOTE_RESTART_FIXTURE", "1")
                .stdin(Stdio::piped())
                .stdout(Stdio::piped())
                .stderr(Stdio::null())
                .creation_flags(windows_sys::Win32::System::Threading::CREATE_NO_WINDOW)
                .spawn()
                .unwrap();
            let output = child.stdout.take().unwrap();
            let fixture = Fixture(child);
            let (sender, receiver) = std::sync::mpsc::channel();
            std::thread::spawn(move || {
                for line in BufReader::new(output)
                    .lines()
                    .map_while(std::result::Result::ok)
                {
                    if line == "RESTART_FIXTURE_READY" {
                        // 就绪后继续读取，直到测试进程自然结束。提前关闭管道会让
                        // 子进程写入测试结果时失败，掩盖原本正常的退出状态。
                        let _ = sender.send(());
                    }
                }
            });
            receiver
                .recv_timeout(Duration::from_secs(5))
                .expect("隔离桌面进程未就绪");
            fixture
        }

        #[test]
        #[ignore = "仅供桌面重启测试启动的隔离子进程"]
        fn restart_fixture() {
            if std::env::var("CODEX_REMOTE_RESTART_FIXTURE").as_deref() != Ok("1") {
                return;
            }
            use std::io::Write;
            println!("RESTART_FIXTURE_READY");
            std::io::stdout().flush().unwrap();
            // 由测试持有 stdin 写端，释放它模拟用户从托盘正常退出，无需操作个人桌面。
            let mut input = String::new();
            let _ = std::io::stdin().read_line(&mut input);
        }

        #[tokio::test]
        async fn confirmed_restart_clears_only_the_original_stuck_desktop() {
            // 用临时目录中的测试程序模拟同一安装的主窗口和无窗口子进程。
            // 通过主机实际使用的 stop 入口枚举，不能把当前测试程序或真实桌面当作目标。
            let root = tempfile::tempdir().unwrap();
            let executable = root.path().join("remote-desktop-fixture.exe");
            let other_exe = root
                .path()
                .join("resources")
                .join("remote-desktop-fixture.exe");
            std::fs::create_dir(other_exe.parent().unwrap()).unwrap();
            std::fs::copy(std::env::current_exe().unwrap(), &executable).unwrap();
            std::fs::copy(&executable, &other_exe).unwrap();
            let mut main = fixture(&executable);
            let mut hidden = fixture(&executable);
            let mut other = fixture(&other_exe);
            assert_eq!(collect(&executable).unwrap().len(), 2);
            assert!(running(&other_exe).unwrap());

            // 子进程都在等待 stdin，不会主动退出。确认重启后必须直接结束，
            // 不能像旧流程那样等待八秒、返回“手动退出”或永久停在托盘提示页。
            tokio::time::timeout(Duration::from_secs(4), stop(&executable))
                .await
                .expect("确认重启后不应等待用户手动退出")
                .expect("应结束本轮核验的所有桌面进程");
            assert!(main.0.try_wait().unwrap().is_some());
            assert!(hidden.0.try_wait().unwrap().is_some());
            assert!(!running(&executable).unwrap(), "残留进程仍会阻止重新启动");
            assert!(other.0.try_wait().unwrap().is_none(), "同名后端不能被结束");
        }

        #[tokio::test]
        async fn restart_snapshot_excludes_later_instances_and_tolerates_normal_exit() {
            let executable = std::env::current_exe().unwrap();
            let mut stuck = fixture(&executable);
            let mut exited = fixture(&executable);
            let snapshot = [&stuck, &exited].map(|child| {
                DesktopProcess::open(child.0.id(), &executable)
                    .unwrap()
                    .unwrap()
            });
            // 一个已核验的进程在操作前自行退出，另一个同路径实例在快照后才启动。
            drop(exited.0.stdin.take());
            assert!(exited.0.wait().unwrap().success());
            let mut later = fixture(&executable);
            close_processes(&snapshot).await.unwrap();
            assert!(stuck.0.try_wait().unwrap().is_some());
            assert!(later.0.try_wait().unwrap().is_none(), "不能结束新开的桌面");
        }

        #[test]
        fn reused_pid_cannot_authorize_a_different_process() {
            let executable = std::env::current_exe().unwrap();
            let mut original = fixture(&executable);
            let mut replacement = fixture(&executable);
            let mut verified = DesktopProcess::open(original.0.id(), &executable)
                .unwrap()
                .unwrap();
            // 用同一路径的另一个隔离进程模拟 PID 复用，文件路径相同也必须拒绝。
            verified.pid = replacement.0.id();
            assert!(!verified.request_termination());
            assert!(original.0.try_wait().unwrap().is_none());
            assert!(replacement.0.try_wait().unwrap().is_none());
        }
    }
}

#[cfg(target_os = "macos")]
mod macos {
    use super::*;
    use std::ffi::{c_char, c_int, CString};
    use std::os::unix::ffi::OsStrExt;
    use std::time::Duration;

    extern "C" {
        fn codex_desktop_running(executable: *const c_char, request_quit: c_int) -> c_int;
    }

    fn query(executable: &Path, request_quit: bool) -> Result<bool> {
        let path = CString::new(executable.as_os_str().as_bytes())
            .map_err(|_| AppError::internal("Codex App 程序路径无效。"))?;
        // AppKit 不持有传入的指针，仅在当前调用内读取完整路径。
        match unsafe { codex_desktop_running(path.as_ptr(), request_quit.into()) } {
            0 => Ok(false),
            1 => Ok(true),
            _ => Err(AppError::internal(
                "无法确认 Codex App 的运行状态，请手动退出桌面后重试。",
            )),
        }
    }

    pub(super) fn running(executable: &Path) -> Result<bool> {
        query(executable, false)
    }

    /// 只有已确认的重启才发出一次退出请求；桌面尚未处理完退出时不强行打断。
    pub(super) async fn stop(executable: &Path) -> Result<()> {
        if !query(executable, true)? {
            return Ok(());
        }
        let deadline = tokio::time::Instant::now() + Duration::from_secs(10);
        while running(executable)? {
            if tokio::time::Instant::now() >= deadline {
                return Err(AppError::internal(
                    "Codex App 尚未退出，请手动退出桌面后重试。",
                ));
            }
            tokio::time::sleep(Duration::from_millis(100)).await;
        }
        Ok(())
    }

    #[tokio::test]
    #[ignore = "需要当前登录用户已经打开目标 Codex App，只读核验进程，不启动或关闭桌面"]
    async fn detects_running_app_by_bundle_and_full_path() {
        let installation = crate::desktop::check().await.unwrap();
        assert!(running(&installation.executable).unwrap());
        let other = tempfile::tempdir().unwrap();
        let other_executable = other
            .path()
            .join("Codex.app/Contents/MacOS")
            .join(installation.executable.file_name().unwrap());
        assert!(!running(&other_executable).unwrap());
    }
}

pub(crate) fn running(executable: &Path) -> Result<bool> {
    #[cfg(windows)]
    return windows::running(executable);
    #[cfg(target_os = "macos")]
    return macos::running(executable);
    #[cfg(not(any(windows, target_os = "macos")))]
    {
        let _ = executable;
        Err(AppError::internal("桌面共享入口仅支持 Windows 和 macOS。"))
    }
}

pub(crate) async fn stop(executable: &Path) -> Result<()> {
    #[cfg(windows)]
    return windows::stop(executable).await;
    #[cfg(target_os = "macos")]
    return macos::stop(executable).await;
    #[cfg(not(any(windows, target_os = "macos")))]
    {
        let _ = executable;
        Err(AppError::internal("桌面共享入口仅支持 Windows 和 macOS。"))
    }
}
