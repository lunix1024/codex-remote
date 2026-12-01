//! Windows 平台能力集中在此模块。业务层不拼接 shell 命令，也不按进程名称结束程序。
//! 所有句柄只控制本项目创建的资源，存活探测只读取状态；无权限不能推断进程已退出。

use crate::error::{AppError, Result};
use fs2::FileExt;
use std::fs::{File, OpenOptions};
use std::io::{Read, Seek, SeekFrom, Write};
use std::path::{Path, PathBuf};

#[cfg(windows)]
pub fn wide(value: impl AsRef<std::ffi::OsStr>) -> Vec<u16> {
    use std::os::windows::ffi::OsStrExt;
    value.as_ref().encode_wide().chain(Some(0)).collect()
}

/// 进程不存在才返回 false；访问被拒绝时保守返回 true，避免覆盖仍在使用的连接。
#[cfg(windows)]
pub fn process_exists(pid: u32) -> bool {
    use windows_sys::Win32::Foundation::{
        CloseHandle, GetLastError, ERROR_ACCESS_DENIED, STILL_ACTIVE,
    };
    use windows_sys::Win32::System::Threading::{
        GetExitCodeProcess, OpenProcess, PROCESS_QUERY_LIMITED_INFORMATION,
    };
    if pid == 0 {
        return false;
    }
    unsafe {
        let handle = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, 0, pid);
        if handle.is_null() {
            return GetLastError() == ERROR_ACCESS_DENIED;
        }
        let mut code = 0;
        let read = GetExitCodeProcess(handle, &mut code);
        CloseHandle(handle);
        read == 0 || code == STILL_ACTIVE as u32
    }
}

#[cfg(not(windows))]
pub fn process_exists(pid: u32) -> bool {
    pid == std::process::id()
}

/// 持有排他文件锁，兼容旧 Node 版本仅写 PID 的 server.lock。
/// 获得文件锁后仍检查旧 PID；不能因为旧程序没有使用 OS 锁就覆盖其活记录。
pub struct StartupLock {
    file: File,
    path: PathBuf,
    pid: u32,
}

pub fn startup_lock(runtime: &Path) -> Result<StartupLock> {
    std::fs::create_dir_all(runtime)?;
    let path = runtime.join("server.lock");
    let mut file = OpenOptions::new()
        .read(true)
        .write(true)
        .create(true)
        .truncate(false)
        .open(&path)?;
    file.try_lock_exclusive().map_err(|_| {
        AppError::new(
            409,
            "主机服务已经在运行啦，请先在原窗口按 Ctrl+C 停止后再试。",
        )
    })?;
    let mut previous = String::new();
    file.read_to_string(&mut previous)?;
    if !previous.trim().is_empty() {
        let pid: u32 = previous
            .trim()
            .parse()
            .map_err(|_| AppError::new(409, "主机启动锁内容异常，请检查运行目录。"))?;
        if pid == 0 || process_exists(pid) {
            return Err(AppError::new(
                409,
                "主机服务已经在运行啦，请先在原窗口按 Ctrl+C 停止后再试。",
            ));
        }
    }
    let pid = std::process::id();
    file.set_len(0)?;
    file.seek(SeekFrom::Start(0))?;
    write!(file, "{pid}")?;
    file.sync_all()?;
    Ok(StartupLock { file, path, pid })
}

impl Drop for StartupLock {
    fn drop(&mut self) {
        // 先在持锁期间核对文件内容，只删除自己发布的 PID；失败时留下可恢复的陈旧锁。
        // Windows LockFileEx 会阻止同一进程的另一个句柄读取锁定字节，必须复用原句柄。
        let mut current = String::new();
        if self.file.seek(SeekFrom::Start(0)).is_ok()
            && self.file.read_to_string(&mut current).is_ok()
            && current == self.pid.to_string()
        {
            let _ = std::fs::remove_file(&self.path);
        }
        let _ = FileExt::unlock(&self.file);
    }
}

/// 为刚创建的私有目录设置受保护 DACL，只允许当前用户和 SYSTEM 继承完全控制。
/// 目录必须在写 token 前调用此函数；不修改项目根目录、系统配置或已有用户文件权限。
#[cfg(windows)]
pub fn private_directory(directory: &Path) -> Result<()> {
    use std::ptr::null_mut;
    use windows_sys::Win32::Foundation::{CloseHandle, LocalFree};
    use windows_sys::Win32::Security::Authorization::{
        ConvertSidToStringSidW, ConvertStringSecurityDescriptorToSecurityDescriptorW,
    };
    use windows_sys::Win32::Security::{
        GetTokenInformation, SetFileSecurityW, TokenUser, DACL_SECURITY_INFORMATION,
        PROTECTED_DACL_SECURITY_INFORMATION, TOKEN_QUERY, TOKEN_USER,
    };
    use windows_sys::Win32::System::Threading::{GetCurrentProcess, OpenProcessToken};
    unsafe {
        let mut token = null_mut();
        if OpenProcessToken(GetCurrentProcess(), TOKEN_QUERY, &mut token) == 0 {
            return Err(AppError::internal("无法读取当前用户的安全标识。"));
        }
        let mut needed = 0;
        GetTokenInformation(token, TokenUser, null_mut(), 0, &mut needed);
        // 按 usize 分配保证 TOKEN_USER 对齐，不把任意 Vec<u8> 强制转换成未对齐结构。
        let mut buffer = vec![0usize; (needed as usize).div_ceil(std::mem::size_of::<usize>())];
        if needed == 0
            || GetTokenInformation(
                token,
                TokenUser,
                buffer.as_mut_ptr().cast(),
                needed,
                &mut needed,
            ) == 0
        {
            CloseHandle(token);
            return Err(AppError::internal("无法读取当前用户的安全标识。"));
        }
        CloseHandle(token);
        let user = &*(buffer.as_ptr().cast::<TOKEN_USER>());
        let mut sid_text = null_mut();
        if ConvertSidToStringSidW(user.User.Sid, &mut sid_text) == 0 {
            return Err(AppError::internal("无法转换当前用户的安全标识。"));
        }
        let mut length = 0;
        while *sid_text.add(length) != 0 {
            length += 1;
        }
        let sid = String::from_utf16_lossy(std::slice::from_raw_parts(sid_text, length));
        LocalFree(sid_text.cast());
        let sddl = wide(format!("D:P(A;OICI;FA;;;{sid})(A;OICI;FA;;;SY)"));
        let mut descriptor = null_mut();
        if ConvertStringSecurityDescriptorToSecurityDescriptorW(
            sddl.as_ptr(),
            1,
            &mut descriptor,
            null_mut(),
        ) == 0
        {
            return Err(AppError::internal("无法创建私有目录权限。"));
        }
        let result = SetFileSecurityW(
            wide(directory).as_ptr(),
            DACL_SECURITY_INFORMATION | PROTECTED_DACL_SECURITY_INFORMATION,
            descriptor,
        );
        LocalFree(descriptor);
        if result == 0 {
            return Err(AppError::internal("无法限制桌面连接目录的访问权限。"));
        }
    }
    Ok(())
}

#[cfg(not(windows))]
pub fn private_directory(_directory: &Path) -> Result<()> {
    Err(AppError::internal("桌面共享入口仅支持 Windows。"))
}

/// 在创建后端前把适配器自身加入 Job。句柄不继承、不命名，并一直保留到进程终止。
/// 不能用普通 RAII Drop 关闭此句柄，因为 KILL_ON_JOB_CLOSE 会同时结束当前适配器。
#[cfg(windows)]
pub fn install_owned_job() -> Result<()> {
    use std::ptr::null;
    use windows_sys::Win32::Foundation::CloseHandle;
    use windows_sys::Win32::System::JobObjects::{
        AssignProcessToJobObject, CreateJobObjectW, JobObjectExtendedLimitInformation,
        SetInformationJobObject, JOBOBJECT_EXTENDED_LIMIT_INFORMATION,
        JOB_OBJECT_LIMIT_BREAKAWAY_OK, JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE,
    };
    use windows_sys::Win32::System::Threading::GetCurrentProcess;
    unsafe {
        let job = CreateJobObjectW(null(), null());
        if job.is_null() {
            return Err(AppError::internal("无法建立桌面后端进程管理。"));
        }
        let mut limits: JOBOBJECT_EXTENDED_LIMIT_INFORMATION = std::mem::zeroed();
        // Codex 沙箱可显式脱离并加入自己的隔离 Job；普通后代仍由本 Job 管理。
        limits.BasicLimitInformation.LimitFlags =
            JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE | JOB_OBJECT_LIMIT_BREAKAWAY_OK;
        if SetInformationJobObject(
            job,
            JobObjectExtendedLimitInformation,
            (&limits as *const JOBOBJECT_EXTENDED_LIMIT_INFORMATION).cast(),
            std::mem::size_of_val(&limits) as u32,
        ) == 0
            || AssignProcessToJobObject(job, GetCurrentProcess()) == 0
        {
            CloseHandle(job);
            return Err(AppError::internal("无法建立桌面后端进程管理，已停止启动。"));
        }
        // 有意不 CloseHandle：进程退出由内核关闭唯一句柄，不存在继承者维持其存活。
    }
    Ok(())
}

#[cfg(not(windows))]
pub fn install_owned_job() -> Result<()> {
    Err(AppError::internal("桌面共享入口仅支持 Windows。"))
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn old_live_lock_is_not_overwritten() {
        let directory =
            std::env::temp_dir().join(format!("codex-remote-lock-{}", uuid::Uuid::new_v4()));
        std::fs::create_dir(&directory).unwrap();
        let path = directory.join("server.lock");
        std::fs::write(&path, std::process::id().to_string()).unwrap();
        assert!(startup_lock(&directory).is_err());
        assert_eq!(
            std::fs::read_to_string(&path).unwrap(),
            std::process::id().to_string()
        );
        std::fs::remove_file(path).unwrap();
        std::fs::remove_dir(directory).unwrap();
    }
    #[test]
    fn exclusive_lock_is_released_and_own_record_removed() {
        let directory =
            std::env::temp_dir().join(format!("codex-remote-lock-{}", uuid::Uuid::new_v4()));
        let first = startup_lock(&directory).unwrap();
        assert!(startup_lock(&directory).is_err());
        drop(first);
        let second = startup_lock(&directory).unwrap();
        drop(second);
        assert!(!directory.join("server.lock").exists());
        std::fs::remove_dir(directory).unwrap();
    }

    // 下面两个 fixture 只能由对应进程测试以特定环境启动，永远不在主测试进程调用
    // install_owned_job；这样 Job 的 KILL_ON_JOB_CLOSE 不会影响测试套件或当前桌面。
    #[test]
    #[ignore = "仅供 Job 生命周期测试启动的隔离子进程"]
    #[cfg(windows)]
    fn job_owner_fixture() {
        if std::env::var("CODEX_REMOTE_JOB_FIXTURE").as_deref() != Ok("owner") {
            return;
        }
        use std::os::windows::process::CommandExt;
        install_owned_job().unwrap();
        let child = std::process::Command::new(std::env::current_exe().unwrap())
            .args([
                "--exact",
                "platform::tests::job_descendant_fixture",
                "--ignored",
                "--nocapture",
            ])
            .env("CODEX_REMOTE_JOB_FIXTURE", "descendant")
            .stdin(std::process::Stdio::null())
            .stdout(std::process::Stdio::null())
            .stderr(std::process::Stdio::null())
            .creation_flags(windows_sys::Win32::System::Threading::CREATE_NO_WINDOW)
            .spawn()
            .unwrap();
        println!("JOB_DESCENDANT_PID={}", child.id());
        std::io::stdout().flush().unwrap();
        std::thread::sleep(std::time::Duration::from_secs(30));
    }

    #[test]
    #[ignore = "仅供 Job 生命周期测试启动的隔离孙进程"]
    #[cfg(windows)]
    fn job_descendant_fixture() {
        if std::env::var("CODEX_REMOTE_JOB_FIXTURE").as_deref() == Ok("descendant") {
            std::thread::sleep(std::time::Duration::from_secs(30));
        }
    }

    #[test]
    #[cfg(windows)]
    fn killing_owned_adapter_cleans_ordinary_descendant() {
        use std::io::{BufRead, BufReader};
        use std::os::windows::process::CommandExt;
        let mut owner = std::process::Command::new(std::env::current_exe().unwrap())
            .args([
                "--exact",
                "platform::tests::job_owner_fixture",
                "--ignored",
                "--nocapture",
            ])
            .env("CODEX_REMOTE_JOB_FIXTURE", "owner")
            .stdin(std::process::Stdio::null())
            .stdout(std::process::Stdio::piped())
            .stderr(std::process::Stdio::piped())
            .creation_flags(windows_sys::Win32::System::Threading::CREATE_NO_WINDOW)
            .spawn()
            .unwrap();
        let output = owner.stdout.take().unwrap();
        let (sender, receiver) = std::sync::mpsc::channel();
        std::thread::spawn(move || {
            for line in BufReader::new(output)
                .lines()
                .map_while(std::result::Result::ok)
            {
                if let Some(pid) = line
                    .strip_prefix("JOB_DESCENDANT_PID=")
                    .and_then(|value| value.parse::<u32>().ok())
                {
                    let _ = sender.send(pid);
                    break;
                }
            }
        });
        let observed = receiver.recv_timeout(std::time::Duration::from_secs(5));
        let _ = owner.kill();
        let _ = owner.wait();
        let descendant = observed.expect("隔离适配器没有报告自己的子进程");
        let deadline = std::time::Instant::now() + std::time::Duration::from_secs(5);
        while process_exists(descendant) && std::time::Instant::now() < deadline {
            std::thread::sleep(std::time::Duration::from_millis(20));
        }
        assert!(
            !process_exists(descendant),
            "适配器强制退出后不应留下普通后代进程"
        );
    }
}
