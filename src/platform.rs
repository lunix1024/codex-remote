//! 平台能力集中在此模块。业务层不拼接 shell 命令，也不按进程名称结束程序。
//! 所有句柄只控制本项目创建的资源，存活探测只读取状态；无权限不能推断进程已退出。

use crate::error::{AppError, Result};
use fs2::FileExt;
use std::fs::{File, OpenOptions};
use std::io::{Read, Seek, SeekFrom, Write};
use std::path::{Path, PathBuf};

/// 安装发现与桥接快照共享文件头检查，不执行候选程序。
pub(crate) fn is_native_header(bytes: &[u8]) -> bool {
    #[cfg(target_os = "macos")]
    {
        // 64 位 Mach-O 和通用二进制（fat / fat64），兼容两种字节序。
        matches!(
            bytes,
            [0xcf, 0xfa, 0xed, 0xfe, ..]
                | [0xfe, 0xed, 0xfa, 0xcf, ..]
                | [0xca, 0xfe, 0xba, 0xbe | 0xbf, ..]
                | [0xbe | 0xbf, 0xba, 0xfe, 0xca, ..]
        )
    }
    #[cfg(not(target_os = "macos"))]
    {
        bytes.starts_with(b"MZ")
    }
}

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

#[cfg(target_os = "macos")]
pub fn process_exists(pid: u32) -> bool {
    // 信号 0 只探测。拒绝非正 PID，防止 Unix 将其解释为进程组。
    let Ok(pid @ 1..) = libc::pid_t::try_from(pid) else {
        return false;
    };
    (unsafe { libc::kill(pid, 0) } == 0)
        || std::io::Error::last_os_error().raw_os_error() != Some(libc::ESRCH)
}

#[cfg(not(any(windows, target_os = "macos")))]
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
    use std::path::{Component, Prefix};
    use std::ptr::null_mut;
    use windows_sys::Win32::Foundation::{CloseHandle, LocalFree, MAX_PATH};
    use windows_sys::Win32::Security::Authorization::{
        ConvertSidToStringSidW, ConvertStringSecurityDescriptorToSecurityDescriptorW,
    };
    use windows_sys::Win32::Security::{
        GetTokenInformation, SetFileSecurityW, TokenUser, DACL_SECURITY_INFORMATION,
        PROTECTED_DACL_SECURITY_INFORMATION, TOKEN_QUERY, TOKEN_USER,
    };
    use windows_sys::Win32::System::Threading::{GetCurrentProcess, OpenProcessToken};

    // Rust 可以创建超过 MAX_PATH 的文件，但直接传普通长路径给 SetFileSecurityW
    // 会在写入口令之前失败。先展开相对路径和点段，避免扩展前缀改变它们的含义。
    // 只对普通盘符长路径加前缀，保留已有的扩展路径和 UNC 路径，不解析联接点。
    let absolute = std::path::absolute(directory)?;
    let ordinary_drive = matches!(
        absolute.components().next(),
        Some(Component::Prefix(prefix)) if matches!(prefix.kind(), Prefix::Disk(_))
    );
    let mut path = wide(&absolute);
    // wide 包含末尾 NUL，故 260 个 UTF-16 代码单元的路径在此长度为 261。
    if ordinary_drive && path.len() > MAX_PATH as usize {
        path.splice(..0, r"\\?\".encode_utf16());
    }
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
            path.as_ptr(),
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

#[cfg(target_os = "macos")]
pub fn private_directory(directory: &Path) -> Result<()> {
    use std::os::unix::fs::{MetadataExt, OpenOptionsExt, PermissionsExt};
    // 只改当前用户拥有的目录句柄，拒绝链接，避免检查与 chmod 之间路径被替换。
    let handle = OpenOptions::new()
        .read(true)
        .custom_flags(libc::O_DIRECTORY | libc::O_NOFOLLOW)
        .open(directory)?;
    if handle.metadata()?.uid() != unsafe { libc::geteuid() } {
        return Err(AppError::internal("桌面连接目录不属于当前用户。"));
    }
    handle.set_permissions(std::fs::Permissions::from_mode(0o700))?;
    Ok(())
}

#[cfg(not(any(windows, target_os = "macos")))]
pub fn private_directory(_directory: &Path) -> Result<()> {
    Err(AppError::internal("桌面共享入口仅支持 Windows 和 macOS。"))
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

#[cfg(not(any(windows, target_os = "macos")))]
pub fn install_owned_job() -> Result<()> {
    Err(AppError::internal("桌面共享入口仅支持 Windows 和 macOS。"))
}

/// macOS 没有 Windows 的 KILL_ON_JOB_CLOSE。用本程序的一个副本作为独立进程组长，
/// 仅让本次后端加入该组。桥接独占写端，即使被强制结束，监护进程也会收到 EOF。
#[cfg(target_os = "macos")]
pub(crate) mod backend_group {
    use super::*;
    use std::process::Stdio;
    use tokio::io::{AsyncReadExt, AsyncWriteExt};
    use tokio::process::{Child, Command};

    pub(crate) const MODE: &str = "adapter-guard";
    const HELLO: &[u8; 8] = b"CR-GROUP";

    pub(crate) async fn prepare(backend: &mut Command) -> Result<Child> {
        let mut guard = Command::new(std::env::current_exe()?)
            .env_clear()
            .env("CODEX_REMOTE_INTERNAL_MODE", MODE)
            .process_group(0)
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .stderr(Stdio::null())
            .spawn()?;
        let group = guard
            .id()
            .ok_or_else(|| AppError::internal("无法创建后端进程组。"))?;
        guard.stdin.as_mut().unwrap().write_all(HELLO).await?;
        let mut reply = [0; 8];
        guard.stdout.take().unwrap().read_exact(&mut reply).await?;
        if &reply != HELLO {
            return Err(AppError::internal("无法确认后端监护进程。"));
        }
        backend.process_group(group as libc::pid_t);
        Ok(guard)
    }

    /// 不接受外部指定的 PID / 组号。只有新组长在私有管道完成握手后才监护自己的组。
    pub(crate) fn watch() -> Result<i32> {
        use std::io::{IsTerminal, Read, Write};
        let mut input = std::io::stdin().lock();
        let mut request = [0; 8];
        let group = unsafe { libc::getpgrp() };
        if group <= 1
            || group != unsafe { libc::getpid() }
            || input.is_terminal()
            || input.read_exact(&mut request).is_err()
            || &request != HELLO
        {
            return Err(AppError::internal("后端监护进程启动环境无效。"));
        }
        std::io::stdout().write_all(HELLO)?;
        std::io::stdout().flush()?;
        let _ = std::io::copy(&mut input, &mut std::io::sink());
        // 包括组长自身，组号在这里始终由活着的当前进程持有。
        unsafe { libc::killpg(group, libc::SIGKILL) };
        Err(AppError::internal("无法回收桌面后端进程组。"))
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[cfg(target_os = "macos")]
    #[test]
    fn apple_headers_include_thin_and_universal_binaries() {
        for magic in [0xfeedfacfu32, 0xcafebabe, 0xcafebabf] {
            assert!(is_native_header(&magic.to_le_bytes()));
            assert!(is_native_header(&magic.to_be_bytes()));
        }
        for bytes in [b"MZ".as_slice(), b"#!/bin/sh", b"\x7fELF"] {
            assert!(!is_native_header(bytes));
        }
    }

    #[cfg(target_os = "macos")]
    #[test]
    fn process_probe_rejects_invalid_groups_and_observes_other_processes() {
        use std::process::Command;
        assert!(!process_exists(0));
        assert!(!process_exists(u32::MAX));
        let mut child = Command::new("/bin/sleep").arg("5").spawn().unwrap();
        let running = process_exists(child.id());
        let _ = child.kill();
        child.wait().unwrap();
        assert!(running);
        assert!(!process_exists(child.id()));
    }

    #[cfg(target_os = "macos")]
    #[test]
    fn private_directory_rejects_symlinks_without_changing_the_target() {
        use std::os::unix::fs::{symlink, MetadataExt};
        let root = tempfile::tempdir().unwrap();
        let target = root.path().join("target");
        std::fs::create_dir(&target).unwrap();
        let original = target.metadata().unwrap().mode();
        let link = root.path().join("link");
        symlink(&target, &link).unwrap();
        assert!(private_directory(&link).is_err());
        assert_eq!(target.metadata().unwrap().mode(), original);
        private_directory(&target).unwrap();
        assert_eq!(target.metadata().unwrap().mode() & 0o7777, 0o700);
    }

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
