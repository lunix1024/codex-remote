//! 项目浏览和登记只访问已有的本机目录。无项目会话单独分配工作目录，
//! 只从桌面握手信息生成路径，不允许手机指定任意新建位置。
use crate::{
    attachments::{canonical_local, validate_path},
    error::{AppError, Result},
};
use serde_json::{json, Value};
use std::{
    fs,
    path::{Path, PathBuf},
};

fn directory_error(error: std::io::Error) -> AppError {
    match error.kind() {
        std::io::ErrorKind::NotFound => AppError::new(404, "文件夹不存在，请重新选择。"),
        std::io::ErrorKind::PermissionDenied => AppError::new(403, "没有权限访问这个文件夹。"),
        _ => AppError::new(400, "无法打开文件夹，请检查路径和访问权限。"),
    }
}

/// 跳过符号链接和 Windows 联接点，避免进入网络位置或循环目录。
fn regular_directory(metadata: &fs::Metadata) -> bool {
    #[cfg(windows)]
    {
        use std::os::windows::fs::MetadataExt;
        use windows_sys::Win32::Storage::FileSystem::FILE_ATTRIBUTE_REPARSE_POINT;
        if metadata.file_attributes() & FILE_ATTRIBUTE_REPARSE_POINT != 0 {
            return false;
        }
    }
    metadata.is_dir() && !metadata.is_symlink()
}

#[cfg(target_os = "macos")]
mod macos {
    use std::{
        ffi::CStr,
        fs, io,
        os::{fd::AsRawFd, unix::fs::OpenOptionsExt},
        path::{Path, PathBuf},
    };

    /// 系统临时目录经常以 /var 开头。只展开已核对目标的根级系统别名，
    /// 再逐级检查 /private 下的真实路径，不提前解析用户目录中的符号链接。
    pub(super) fn expand_alias(path: &Path) -> PathBuf {
        for (alias, target) in [
            ("/var", "/private/var"),
            ("/tmp", "/private/tmp"),
            ("/etc", "/private/etc"),
        ] {
            if let Ok(rest) = path.strip_prefix(alias) {
                if fs::read_link(alias)
                    .is_ok_and(|link| Path::new("/").join(link) == Path::new(target))
                {
                    return Path::new(target).join(rest);
                }
            }
        }
        path.to_owned()
    }

    // /Users 所在的 APFS 数据卷也可能带 MNT_DONTBROWSE，不能仅依据该标识过滤。
    fn project_volume(flags: u32, kind: &[u8]) -> bool {
        flags & libc::MNT_LOCAL as u32 != 0
            && flags & libc::MNT_AUTOMOUNTED as u32 == 0
            && !matches!(kind, b"devfs" | b"autofs")
    }

    /// 仅打开目录元数据。检查挂载属性时仍禁止跟随任意层级的符号链接。
    pub(super) fn local_directory(path: &Path) -> io::Result<bool> {
        let directory = fs::OpenOptions::new()
            .read(true)
            .custom_flags(libc::O_DIRECTORY | libc::O_EVTONLY | libc::O_NOFOLLOW_ANY)
            .open(path)?;
        // statfs 仅包含标量和固定长度数组，先清零未使用的字符。调用期间目录句柄保持有效。
        let mut stat: libc::statfs = unsafe { std::mem::zeroed() };
        if unsafe { libc::fstatfs(directory.as_raw_fd(), &mut stat) } != 0 {
            return Err(io::Error::last_os_error());
        }
        let kind = stat.f_fstypename.map(|byte| byte as u8);
        Ok(CStr::from_bytes_until_nul(&kind)
            .is_ok_and(|kind| project_volume(stat.f_flags, kind.to_bytes())))
    }

    #[test]
    fn excludes_remote_automatic_and_device_mounts() {
        let local = libc::MNT_LOCAL as u32;
        assert!(project_volume(local | libc::MNT_DONTBROWSE as u32, b"apfs"));
        assert!(!project_volume(0, b"smbfs"));
        assert!(!project_volume(0, b"nfs"));
        assert!(!project_volume(local, b"devfs"));
        assert!(!project_volume(
            local | libc::MNT_AUTOMOUNTED as u32,
            b"autofs"
        ));
    }
}

fn resolve(path: &str) -> Result<String> {
    let invalid = || {
        AppError::new(
            400,
            "请选择本机实际存在的文件夹，不支持网络、设备或链接路径。",
        )
    };
    validate_path(path).map_err(|_| invalid())?;
    let path = Path::new(path);
    #[cfg(target_os = "macos")]
    let path = macos::expand_alias(path);
    // 先逐级检查再解析实际路径。只检查最后一层会遗漏祖先目录的联接点。
    let mut current = std::path::PathBuf::new();
    for part in path.components() {
        if part == std::path::Component::ParentDir {
            return Err(invalid());
        }
        current.push(part);
        if current.is_absolute() {
            if !regular_directory(&fs::symlink_metadata(&current).map_err(directory_error)?) {
                return Err(invalid());
            }
            #[cfg(target_os = "macos")]
            if !macos::local_directory(&current).map_err(directory_error)? {
                return Err(invalid());
            }
        }
    }
    canonical_local(fs::canonicalize(path).map_err(directory_error)?).map_err(|_| invalid())
}

#[cfg(windows)]
fn drives() -> Vec<String> {
    use windows_sys::Win32::Storage::FileSystem::{GetDriveTypeW, GetLogicalDrives};
    // 只展示本地固定盘、移动盘和内存盘。GetDriveTypeW 接收以 NUL 结尾的盘符根路径。
    let mask = unsafe { GetLogicalDrives() };
    (0..26)
        .filter(|index| mask & (1 << index) != 0)
        .map(|index| format!("{}:\\", (b'A' + index) as char))
        .filter(|root| {
            let wide: Vec<u16> = root.encode_utf16().chain([0]).collect();
            matches!(unsafe { GetDriveTypeW(wide.as_ptr()) }, 2 | 3 | 6)
        })
        .collect()
}

#[cfg(not(windows))]
fn drives() -> Vec<String> {
    vec!["/".into()]
}

/// 磁盘操作放到阻塞线程，列表只返回下一层名称。空路径专指“我的电脑”。
pub async fn list(path: String) -> Result<Value> {
    tokio::task::spawn_blocking(move || {
        if path.is_empty() {
            return Ok(json!({"path":"","parent":null,"directories":drives()}));
        }
        let path = resolve(&path)?;
        let mut names = Vec::new();
        for entry in fs::read_dir(&path).map_err(directory_error)? {
            let entry = entry.map_err(directory_error)?;
            if entry.metadata().is_ok_and(|m| regular_directory(&m)) {
                #[cfg(target_os = "macos")]
                if !macos::local_directory(&entry.path()).unwrap_or(false) {
                    continue;
                }
                if let Ok(name) = entry.file_name().into_string() {
                    names.push(name);
                }
            }
        }
        names.sort_by_cached_key(|name| name.to_lowercase());
        let parent = Path::new(&path)
            .parent()
            .and_then(Path::to_str)
            .unwrap_or("");
        Ok(json!({"path":path,"parent":parent,"directories":names}))
    })
    .await
    .map_err(|_| AppError::internal("读取目录失败"))?
}

/// 提交时重新解析路径，防止浏览之后目录已被删除或替换；盘符根目录仅用来导航。
pub async fn project_path(path: String) -> Result<String> {
    tokio::task::spawn_blocking(move || {
        let path = resolve(&path)?;
        if Path::new(&path).parent().is_none() {
            return Err(AppError::new(400, "请选择磁盘内的项目文件夹。"));
        }
        fs::read_dir(&path).map_err(directory_error)?;
        Ok(path)
    })
    .await
    .map_err(|_| AppError::internal("检查目录失败"))?
}

/// 与桌面一样，按主机本地日期归档。跨午夜时也只取一次时钟，避免拼出错误日期。
fn local_date() -> Result<String> {
    #[cfg(unix)]
    let (year, month, day) = {
        // localtime_r 写入调用者自己的缓冲区，避免多台手机并发创建时共享静态 tm。
        let mut date = std::mem::MaybeUninit::<libc::tm>::uninit();
        let now = unsafe { libc::time(std::ptr::null_mut()) };
        if now == -1 || unsafe { libc::localtime_r(&now, date.as_mut_ptr()) }.is_null() {
            return Err(AppError::internal("无法读取主机日期，未创建会话。"));
        }
        // 只有 localtime_r 成功后才读取已初始化的日期字段。
        let date = unsafe { date.assume_init() };
        (date.tm_year + 1900, date.tm_mon + 1, date.tm_mday)
    };
    #[cfg(windows)]
    let (year, month, day) = {
        let mut date = windows_sys::Win32::Foundation::SYSTEMTIME::default();
        // GetLocalTime 同步写入完整结构，不保留传入的指针。
        unsafe { windows_sys::Win32::System::SystemInformation::GetLocalTime(&mut date) };
        (date.wYear, date.wMonth, date.wDay)
    };
    Ok(format!("{year:04}-{month:02}-{day:02}"))
}

/// 桌面能从 Documents/Codex/YYYY-MM-DD/小写短名 识别本地无项目会话。
/// 这里不登记项目、不写桌面私有状态，也不以进程启动目录或已有项目作为兜底。
pub async fn projectless_workspace(codex_home: Option<PathBuf>) -> Result<PathBuf> {
    tokio::task::spawn_blocking(move || {
        let failure = || {
            AppError::internal(
                "无法为无项目会话创建工作目录，请检查 Documents/Codex 的访问权限，或选择已有项目。",
            )
        };
        // Windows 握手路径可能带有本机长路径前缀，先统一成可供目录校验的盘符路径。
        let codex_home =
            PathBuf::from(canonical_local(codex_home.ok_or_else(failure)?).map_err(|_| failure())?);
        // 标准位置为 <用户目录>/.codex，独立配置的 CODEX_HOME 则以该目录自身为基准。
        let home = if codex_home.ends_with(".codex") {
            codex_home.parent().ok_or_else(failure)?
        } else {
            &codex_home
        };
        let mut path =
            PathBuf::from(resolve(home.to_str().ok_or_else(failure)?).map_err(|_| failure())?);
        if path.parent().is_none() {
            return Err(failure());
        }
        // Windows 桌面仅从大小写匹配的 Documents/Codex 路径推断未登记的无项目会话。
        // 桌面自选目录依赖它另存的会话标记。保持握手指定的本地基准，既不把隔离
        // CODEX_HOME 下的数据写进个人文档，也不因系统文档重定向而自动写入云盘。
        for component in ["Documents", "Codex", &local_date()?] {
            path.push(component);
            match fs::create_dir(&path) {
                Ok(()) => {}
                Err(error) if error.kind() == std::io::ErrorKind::AlreadyExists => {
                    // 多个请求可以共享父目录，但不能跟随链接。单独提示这类冲突，
                    // 避免误导用户调整目录权限，也不向手机泄露用户路径或联接目标。
                    let meta = fs::symlink_metadata(&path).map_err(|_| failure())?;
                    if !regular_directory(&meta) {
                        return Err(AppError::internal(
                            "无法创建无项目会话。Documents/Codex 路径中存在文件、链接或重解析点，请选择已有的本机项目。",
                        ));
                    }
                }
                Err(_) => return Err(failure()),
            }
        }
        // 手机在首条消息前就创建会话，使用随机短名避免泄露正文。独占创建，禁止复用旧目录。
        let suffix = uuid::Uuid::new_v4().simple().to_string();
        path.push(format!("remote-{}", &suffix[..12]));
        fs::create_dir(&path).map_err(|_| failure())?;
        Ok(path)
    })
    .await
    .map_err(|_| AppError::internal("创建无项目会话目录失败。"))?
}

#[cfg(test)]
mod tests {
    use super::*;

    #[cfg(windows)]
    #[tokio::test]
    async fn windows_projectless_workspace_supports_unicode_and_long_paths() {
        use std::os::windows::ffi::OsStrExt;

        // 只模拟本地目录名，不依赖真实 OneDrive 或用户的文档重定向设置。
        // 将长度分摊到多个目录，确保测试的是完整路径超长，而非单个组件超限。
        let base = tempfile::tempdir().unwrap();
        let short = base.path().join("张三").join("OneDrive - 示例组织");
        let long = short.join("a".repeat(100)).join("b".repeat(100));
        for home in [&short, &long] {
            let codex_home = home.join(".codex");
            fs::create_dir_all(&codex_home).unwrap();
            // 模拟桌面握手返回的 Windows 扩展路径，检查实际创建位置而非只看字符串。
            let cwd = projectless_workspace(Some(codex_home.canonicalize().unwrap()))
                .await
                .unwrap();
            assert!(cwd.is_dir());
            assert_eq!(
                cwd.ancestors().nth(2).unwrap().canonicalize().unwrap(),
                home.join("Documents/Codex").canonicalize().unwrap()
            );
            if home == &long {
                assert!(cwd.as_os_str().encode_wide().count() > 260);
            }
        }
    }

    #[cfg(windows)]
    #[tokio::test]
    async fn windows_projectless_workspace_rejects_directory_junction() {
        // 使用真实 NTFS 联接点，区别于需要开发者模式或额外权限的目录符号链接。
        // 两端均位于同一个临时目录，命令仅接收固定相对名，不把用户路径拼进脚本。
        let home = tempfile::tempdir().unwrap();
        let target = home.path().join("target");
        let junction = home.path().join("Documents/Codex");
        fs::create_dir(home.path().join("Documents")).unwrap();
        fs::create_dir(&target).unwrap();
        let output = std::process::Command::new("cmd.exe")
            .current_dir(home.path())
            .args(["/d", "/c", "mklink", "/J", r"Documents\Codex", "target"])
            .output()
            .unwrap();
        assert!(output.status.success(), "创建测试联接点失败：{output:?}");
        assert_eq!(
            junction.canonicalize().unwrap(),
            target.canonicalize().unwrap()
        );

        // 无论联接出现在共享父目录，还是作为握手路径的祖先，都不能沿链接落盘。
        let error = projectless_workspace(Some(home.path().join(".codex")))
            .await
            .unwrap_err();
        assert!(error.message.contains("重解析点"));
        assert!(projectless_workspace(Some(junction.join(".codex")))
            .await
            .is_err());
        fs::remove_dir(junction).unwrap();
        assert_eq!(fs::read_dir(target).unwrap().count(), 0);
    }

    #[cfg(unix)]
    #[tokio::test]
    async fn projectless_workspace_rejects_redirected_codex_folder() {
        let home = tempfile::tempdir().unwrap();
        let other = tempfile::tempdir().unwrap();
        fs::create_dir(home.path().join("Documents")).unwrap();
        std::os::unix::fs::symlink(other.path(), home.path().join("Documents/Codex")).unwrap();
        assert!(projectless_workspace(Some(home.path().join(".codex")))
            .await
            .is_err());
        assert_eq!(fs::read_dir(other.path()).unwrap().count(), 0);
    }

    #[cfg(target_os = "macos")]
    #[tokio::test]
    async fn macos_system_aliases_work_but_nested_links_and_devices_stay_blocked() {
        use std::os::unix::fs::symlink;
        for alias in ["/var", "/tmp", "/etc"] {
            assert_eq!(resolve(alias).unwrap(), format!("/private{alias}"));
        }
        let base = tempfile::tempdir_in("/tmp").unwrap();
        let child = base.path().join("Mac 项目 + 空格");
        fs::create_dir_all(child.join("子目录")).unwrap();
        let link = base.path().join("tmp");
        symlink(&child, &link).unwrap();
        let page = list(base.path().to_str().unwrap().to_owned())
            .await
            .unwrap();
        assert_eq!(page["directories"], json!(["Mac 项目 + 空格"]));
        assert_eq!(page["parent"], "/private/tmp");
        let registered = project_path(child.to_str().unwrap().to_owned())
            .await
            .unwrap();
        assert_eq!(Path::new(&registered), child.canonicalize().unwrap());
        for rejected in [
            link.clone(),
            link.join("子目录"),
            child.join(".."),
            "/dev".into(),
            "/dev/fd".into(),
        ] {
            let path = rejected.to_str().unwrap().to_owned();
            assert_eq!(list(path.clone()).await.unwrap_err().status, 400);
            assert_eq!(project_path(path).await.unwrap_err().status, 400);
        }
        // 目录被替换为链接后，提交不能复用之前的浏览结果。
        let selected = child.join("子目录");
        fs::remove_dir(&selected).unwrap();
        symlink(base.path(), &selected).unwrap();
        assert!(project_path(selected.to_str().unwrap().to_owned())
            .await
            .is_err());
    }

    #[cfg(target_os = "macos")]
    #[tokio::test]
    async fn macos_picker_navigates_from_root_without_exposing_devices() {
        assert_eq!(list("".into()).await.unwrap()["directories"], json!(["/"]));
        let page = list("/".into()).await.unwrap();
        assert_eq!(page["parent"], "");
        let directories = page["directories"].as_array().unwrap();
        assert!(directories.contains(&json!("Users")));
        assert!(!directories.contains(&json!("dev")));
        assert!(project_path("/".to_owned()).await.is_err());
    }

    #[tokio::test]
    async fn browse_root_but_only_register_real_subdirectories() {
        let base = tempfile::tempdir().unwrap();
        let root = base.path().ancestors().last().unwrap().to_str().unwrap();
        assert!(project_path(root.to_owned()).await.is_err());
        let child = base.path().join("待删除");
        fs::create_dir(&child).unwrap();
        let path = child.to_str().unwrap().to_owned();
        let page = list(path.clone()).await.unwrap();
        assert_eq!(page["directories"], json!([]));
        // 列表回执不等于永久授权，提交前已经消失的目录必须明确拒绝。
        fs::remove_dir(&child).unwrap();
        assert_eq!(project_path(path).await.unwrap_err().status, 404);
        let traversal = base.path().join("..");
        assert!(list(traversal.to_string_lossy().into_owned())
            .await
            .is_err());
    }
}
