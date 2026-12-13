//! 主机目录选择器只列出本机文件夹，不读取文件内容，也不创建、移动或修改目录。
//! 浏览和登记使用同一套路径检查，不能通过手输路径绕过列表中的限制。
use crate::{
    attachments::{canonical_local, validate_path},
    error::{AppError, Result},
};
use serde_json::{json, Value};
use std::{fs, path::Path};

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

#[cfg(test)]
mod tests {
    use super::*;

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
