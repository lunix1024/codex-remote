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
                OpenProcess, QueryFullProcessImageNameW, WaitForSingleObject,
                PROCESS_QUERY_LIMITED_INFORMATION,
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
        fn open(pid: u32, executable: &Path) -> Result<Option<Self>> {
            // 同一个句柄只用于核对身份和等待退出，重启也不申请强制结束进程的权限。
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
                    if let Some(process) = DesktopProcess::open(entry.th32ProcessID, executable)? {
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

    /// 始终检查最初核验过的进程句柄。用户可能在等待期间自行更新或打开另一份
    /// 桌面，不能跟着新进程重复发送关闭请求，也不能仅凭窗口已隐藏就认为退出。
    fn all_exited(processes: &[DesktopProcess]) -> Result<bool> {
        processes.iter().try_fold(true, |all, process| {
            process.exited().map(|exited| all && exited)
        })
    }

    async fn wait_closed(processes: &[DesktopProcess], duration: Duration) -> Result<bool> {
        let deadline = tokio::time::Instant::now() + duration;
        loop {
            if all_exited(processes)? {
                return Ok(true);
            }
            if tokio::time::Instant::now() >= deadline {
                return Ok(false);
            }
            tokio::time::sleep(Duration::from_millis(100)).await;
        }
    }

    /// 只能在用户明确确认后请求正常关闭。ChatGPT 可能正在完成任务、等待保存
    /// 或仅收起到托盘。无法确认已退出时必须保留原进程和共享记录，由用户手动处理。
    pub(super) async fn stop(
        executable: &Path,
        exit_wait: Option<&(dyn Fn(bool) + Sync)>,
    ) -> Result<()> {
        let processes = collect(executable)?;
        close_processes(processes, Duration::from_secs(8), exit_wait).await
    }

    /// 测试仅传入自己创建的子进程句柄，不枚举或关闭用户正在使用的真实桌面。
    async fn close_processes(
        processes: Vec<DesktopProcess>,
        grace: Duration,
        exit_wait: Option<&(dyn Fn(bool) + Sync)>,
    ) -> Result<()> {
        unsafe {
            EnumWindows(
                Some(close_window),
                &processes as *const Vec<DesktopProcess> as LPARAM,
            )
        };
        if wait_closed(&processes, grace).await? {
            return Ok(());
        }
        // 新版 Windows 桌面可以把关闭最后一个窗口解释为收起到托盘。仅在主机
        // 提供了提示和取消入口时继续等待，非交互调用仍按原来的时限返回错误。
        let Some(notify) = exit_wait else {
            return Err(AppError::internal(
                "ChatGPT 尚未退出。请等任务结束后，在 ChatGPT 中按 Ctrl+Q 手动退出，再重试连接。",
            ));
        };
        notify(true);
        // 不派生后台任务。主机取消时会直接丢弃当前等待并释放句柄，之后即使
        // 用户退出 ChatGPT 也不会触发重启，原有连接记录仍由用户保留。
        loop {
            tokio::time::sleep(Duration::from_millis(400)).await;
            if all_exited(&processes)? {
                notify(false);
                return Ok(());
            }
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
        async fn tray_desktop_resumes_only_after_manual_exit() {
            let mut child = fixture();
            let process = DesktopProcess::open(child.0.id(), &std::env::current_exe().unwrap())
                .unwrap()
                .unwrap();
            let (events, mut received) = tokio::sync::mpsc::unbounded_channel();
            let notify = |waiting| events.send(waiting).unwrap();
            let work = close_processes(vec![process], Duration::ZERO, Some(&notify));
            tokio::pin!(work);
            // 复现最后一个窗口已隐藏、进程仍驻留的情况。不能直接回到“重试连接”。
            tokio::select! {
                result = &mut work => panic!("托盘进程尚未退出就结束了修复：{result:?}"),
                waiting = received.recv() => assert_eq!(waiting, Some(true)),
                _ = tokio::time::sleep(Duration::from_secs(2)) => panic!("缺少手动退出提示"),
            }
            assert!(child.0.try_wait().unwrap().is_none());
            drop(child.0.stdin.take());
            tokio::time::timeout(Duration::from_secs(4), work)
                .await
                .unwrap()
                .unwrap();
            assert_eq!(received.try_recv(), Ok(false));
            assert!(received.try_recv().is_err(), "同一次修复只能恢复一次");
            assert!(child.0.wait().unwrap().success());
        }

        #[tokio::test]
        async fn cancelling_tray_wait_keeps_the_verified_process_alive() {
            let mut child = fixture();
            let process = DesktopProcess::open(child.0.id(), &std::env::current_exe().unwrap())
                .unwrap()
                .unwrap();
            let events = std::sync::Mutex::new(Vec::new());
            let notify = |waiting| events.lock().unwrap().push(waiting);
            // 主机的停止信号会丢弃等待中的 future。取消后既不再投递关闭消息，
            // 也不能留下一个脱离当前服务、会在用户退出后重新打开桌面的后台任务。
            let work = close_processes(vec![process], Duration::ZERO, Some(&notify));
            assert!(tokio::time::timeout(Duration::from_millis(80), work)
                .await
                .is_err());
            assert!(child.0.try_wait().unwrap().is_none());
            assert_eq!(*events.lock().unwrap(), vec![true]);
        }

        #[tokio::test]
        async fn restart_checks_full_path_and_never_forces_an_unresponsive_desktop() {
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
            assert!(DesktopProcess::open(child.0.id(), &other_installation)
                .unwrap()
                .is_none());
            assert!(
                child.0.try_wait().unwrap().is_none(),
                "路径不匹配不能影响该进程"
            );
            let process = DesktopProcess::open(child.0.id(), &executable)
                .unwrap()
                .unwrap();
            assert!(!wait_closed(std::slice::from_ref(&process), Duration::ZERO)
                .await
                .unwrap());
            // 隔离进程没有可接收 WM_CLOSE 的窗口，等价于仍有任务或驻留托盘而未退出。
            // 确认重启只允许请求正常关闭，超时后不能继续强杀或另开一份桌面。
            let error = close_processes(vec![process], Duration::ZERO, None)
                .await
                .unwrap_err();
            assert!(error.message.contains("手动退出"));
            assert!(
                child.0.try_wait().unwrap().is_none(),
                "桌面未正常退出时应保留原进程"
            );
        }

        #[tokio::test]
        async fn normal_exit_is_observed_without_forcing_another_process() {
            let mut child = fixture();
            let process = DesktopProcess::open(child.0.id(), &std::env::current_exe().unwrap())
                .unwrap()
                .unwrap();
            // 宽限期内正常退出时直接继续，不应闪现手动退出提示。
            drop(child.0.stdin.take());
            close_processes(
                vec![process],
                Duration::from_secs(2),
                Some(&|_| panic!("正常退出无需等待提示")),
            )
            .await
            .unwrap();
            assert!(child.0.wait().unwrap().success());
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

pub(crate) async fn stop(
    executable: &Path,
    _exit_wait: Option<&(dyn Fn(bool) + Sync)>,
) -> Result<()> {
    #[cfg(windows)]
    return windows::stop(executable, _exit_wait).await;
    #[cfg(target_os = "macos")]
    return macos::stop(executable).await;
    #[cfg(not(any(windows, target_os = "macos")))]
    {
        let _ = executable;
        Err(AppError::internal("桌面共享入口仅支持 Windows 和 macOS。"))
    }
}
