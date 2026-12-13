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
            GetLastError, ERROR_INVALID_PARAMETER, ERROR_NO_MORE_FILES, HANDLE, HWND,
            INVALID_HANDLE_VALUE, LPARAM, WAIT_OBJECT_0, WAIT_TIMEOUT,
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
        UI::WindowsAndMessaging::{EnumWindows, GetWindowThreadProcessId, PostMessageW, WM_CLOSE},
    };

    struct DesktopProcess {
        pid: u32,
        handle: OwnedHandle,
    }

    impl DesktopProcess {
        /// 先打开句柄再核对路径，只有确实属于目标安装的进程才进入关闭列表。
        /// 查询失败与已经退出分开处理；无法确认身份时停止操作，交给用户手动退出。
        fn open(pid: u32, executable: &Path, terminate: bool) -> Result<Option<Self>> {
            let rights = PROCESS_QUERY_LIMITED_INFORMATION
                | SYNCHRONIZE
                | if terminate { PROCESS_TERMINATE } else { 0 };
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
    }

    /// 仅枚举当前登录会话中的目标 GUI，避开同名 CLI、其他应用和其他登录会话。
    fn collect(executable: &Path, terminate: bool) -> Result<Vec<DesktopProcess>> {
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
            if entry.th32ProcessID != std::process::id()
                && executable
                    .file_name()
                    .is_some_and(|file| file.to_string_lossy().eq_ignore_ascii_case(&name))
            {
                let mut target_session = 0;
                if unsafe { ProcessIdToSessionId(entry.th32ProcessID, &mut target_session) } == 0 {
                    // 快照之后进程可能已正常退出；仍存活但无法查询时不能猜测它的身份。
                    if crate::platform::process_exists(entry.th32ProcessID) {
                        return Err(AppError::internal(
                            "暂时无法确认 Codex App 所属的 Windows 会话，请先手动退出桌面后重试。",
                        ));
                    }
                } else if target_session == session {
                    if let Some(process) =
                        DesktopProcess::open(entry.th32ProcessID, executable, terminate)?
                    {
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
        Ok(!collect(executable, false)?.is_empty())
    }

    /// 异步投递正常关闭请求，避免无响应窗口阻塞启动线程；只触达核验过的进程窗口。
    unsafe extern "system" fn close_window(window: HWND, context: LPARAM) -> i32 {
        let processes = unsafe { &*(context as *const Vec<DesktopProcess>) };
        let mut pid = 0;
        unsafe { GetWindowThreadProcessId(window, &mut pid) };
        if processes
            .iter()
            .any(|process| process.pid == pid && matches!(process.exited(), Ok(false)))
        {
            unsafe { PostMessageW(window, WM_CLOSE, 0, 0) };
        }
        1
    }

    async fn wait_closed(processes: &[DesktopProcess], duration: Duration) -> Result<bool> {
        let deadline = tokio::time::Instant::now() + duration;
        loop {
            if processes.iter().try_fold(true, |all, process| {
                process.exited().map(|exited| all && exited)
            })? {
                return Ok(true);
            }
            if tokio::time::Instant::now() >= deadline {
                return Ok(false);
            }
            tokio::time::sleep(Duration::from_millis(100)).await;
        }
    }

    /// 只能在用户明确确认后调用。先正常关闭，超时再结束已核验句柄对应的桌面进程。
    /// 全部目标先取得权限，避免关闭一半后才发现剩余进程无权处理；完成后由调用方重新启动。
    pub(super) async fn stop(executable: &Path) -> Result<()> {
        let processes = collect(executable, true)?;
        close_processes(processes, Duration::from_secs(8)).await
    }

    /// 测试仅传入自己创建的子进程句柄，不枚举或关闭用户正在使用的真实桌面。
    async fn close_processes(processes: Vec<DesktopProcess>, grace: Duration) -> Result<()> {
        unsafe {
            EnumWindows(
                Some(close_window),
                &processes as *const Vec<DesktopProcess> as LPARAM,
            )
        };
        if !wait_closed(&processes, grace).await? {
            println!("  ⏳ Codex App 还没有退出，正在完成重启准备……");
            for process in &processes {
                if !process.exited()?
                    && unsafe { TerminateProcess(process.raw(), 1) } == 0
                    && !process.exited()?
                {
                    return Err(AppError::internal(
                        "这次没能关闭 Codex App，请手动退出桌面后再试一次。",
                    ));
                }
            }
            if !wait_closed(&processes, Duration::from_secs(5)).await? {
                return Err(AppError::internal(
                    "Codex App 还在退出中，请稍后再启动工作台。",
                ));
            }
        }
        Ok(())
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
        fn fixture() -> Fixture {
            use std::io::{BufRead, BufReader};
            use std::os::windows::process::CommandExt;
            let mut child = Command::new(std::env::current_exe().unwrap())
                .args([
                    "--exact",
                    "desktop_process::windows::tests::restart_fixture",
                    "--ignored",
                    "--nocapture",
                ])
                .env("CODEX_REMOTE_RESTART_FIXTURE", "1")
                .stdin(Stdio::null())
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
                        let _ = sender.send(());
                        break;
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
            std::thread::sleep(Duration::from_secs(30));
        }

        #[tokio::test]
        async fn restart_checks_full_path_and_closes_only_the_verified_fixture() {
            let mut child = fixture();
            let executable = std::env::current_exe().unwrap();
            let other_installation = executable
                .parent()
                .unwrap()
                .join("another-installation")
                .join(executable.file_name().unwrap());
            assert!(
                running(&executable).unwrap(),
                "应能发现同一会话中的隔离桌面"
            );
            assert!(
                !running(&other_installation).unwrap(),
                "同名但路径不同不能算作目标桌面"
            );
            assert!(
                DesktopProcess::open(child.0.id(), &other_installation, true)
                    .unwrap()
                    .is_none()
            );
            assert!(
                child.0.try_wait().unwrap().is_none(),
                "路径不匹配不能影响该进程"
            );
            let process = DesktopProcess::open(child.0.id(), &executable, true)
                .unwrap()
                .unwrap();
            assert!(!wait_closed(std::slice::from_ref(&process), Duration::ZERO)
                .await
                .unwrap());
            close_processes(vec![process], Duration::ZERO)
                .await
                .unwrap();
            assert!(
                child.0.try_wait().unwrap().is_some(),
                "无响应的已确认目标应完成退出"
            );
        }

        #[tokio::test]
        async fn normal_exit_is_observed_without_forcing_another_process() {
            let mut child = fixture();
            let process =
                DesktopProcess::open(child.0.id(), &std::env::current_exe().unwrap(), false)
                    .unwrap()
                    .unwrap();
            // 正常退出分支只观察句柄；此处由 fixture 所有者回收，不借用任何真实桌面。
            child.0.kill().unwrap();
            child.0.wait().unwrap();
            assert!(wait_closed(&[process], Duration::from_secs(1))
                .await
                .unwrap());
            close_processes(Vec::new(), Duration::ZERO).await.unwrap();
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
