//! 为桌面准备独立、不可覆盖的桥接程序副本，解除桌面与可替换主 EXE 的文件占用关系。
//! 缓存按完整文件内容寻址；同一构建复用同一副本，新构建不会改写仍在运行的旧副本。

use crate::error::{AppError, Result};
use crate::platform;
use sha2::{Digest, Sha256};
use std::path::{Path, PathBuf};
use tokio::{fs, io::AsyncWriteExt};

const SNAPSHOT_PREFIX: &str = "codex-remote-adapter-";

/// 桌面工具可能只保留 CLI 路径而过滤全部 CODEX_REMOTE_* 变量，桥接必须能从自身文件名
/// 识别角色。严格匹配正式缓存名的 64 位十六进制摘要，避免把普通主机或相似文件名误判。
/// 这里只决定是否走无窗口 CLI 入口，不授予共享目录或后端路径任何额外信任。
pub(crate) fn is_snapshot(executable: &Path) -> bool {
    let Some(name) = executable.file_name().and_then(|name| name.to_str()) else {
        return false;
    };
    let name = name.to_ascii_lowercase();
    name.strip_prefix(SNAPSHOT_PREFIX)
        .and_then(|name| name.strip_suffix(".exe"))
        .is_some_and(|digest| {
            digest.len() == 64 && digest.bytes().all(|byte| byte.is_ascii_hexdigit())
        })
}

/// 桥接和主机各自携带编译时的兼容指纹；主机界面更新不会把健康桥接判为旧版。
/// 缓存文件仍按整个 EXE 内容区分，确保运行中的旧副本永远不会被新构建覆盖。
pub(crate) fn fingerprint() -> &'static str {
    env!("CODEX_REMOTE_ADAPTER_FINGERPRINT")
}

async fn read_executable(exe: &Path) -> Result<Vec<u8>> {
    let contents = fs::read(exe)
        .await
        .map_err(|_| AppError::internal("无法读取主机程序，不能核验桌面桥接构建。"))?;
    if !contents.starts_with(b"MZ") {
        return Err(AppError::internal(
            "主机程序不是有效的 Windows 可执行文件。",
        ));
    }
    Ok(contents)
}

/// 只有完整写入、刷盘并原子发布的文件才能作为 CODEX_CLI_PATH。
/// 已有缓存必须与本次主程序逐字节一致；损坏时明确失败，不覆盖可能仍被桌面使用的文件。
pub(crate) async fn prepare(exe: &Path, runtime: &Path) -> Result<PathBuf> {
    let contents = read_executable(exe).await?;
    let cache = runtime.join("desktop-adapters");
    match fs::create_dir(&cache).await {
        Ok(()) => platform::private_directory(&cache)?,
        Err(error) if error.kind() == std::io::ErrorKind::AlreadyExists => {}
        Err(_) => return Err(AppError::internal("无法创建桌面桥接缓存目录。")),
    }
    let target = cache.join(format!(
        "{SNAPSHOT_PREFIX}{:x}.exe",
        Sha256::digest(&contents)
    ));
    match fs::read(&target).await {
        Ok(existing) if existing == contents => return Ok(target),
        Ok(_) => return Err(AppError::internal("桌面桥接缓存校验失败，未覆盖已有副本。")),
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => {}
        Err(_) => return Err(AppError::internal("无法读取桌面桥接缓存。")),
    }

    // 每个准备者使用独立临时文件。崩溃不会留下看似可用的半个 EXE，另一启动者也
    // 不会读取到尚未写完的内容。Windows 上目标若已由并发准备者发布，只复核后复用。
    let temporary = cache.join(format!(".adapter-{}.tmp", uuid::Uuid::new_v4()));
    let result: Result<()> = async {
        let mut file = fs::OpenOptions::new()
            .write(true)
            .create_new(true)
            .open(&temporary)
            .await?;
        file.write_all(&contents).await?;
        file.sync_all().await?;
        drop(file);
        if fs::rename(&temporary, &target).await.is_err()
            && !fs::read(&target)
                .await
                .is_ok_and(|existing| existing == contents)
        {
            return Err(AppError::internal("无法发布完整的桌面桥接副本。"));
        }
        Ok(())
    }
    .await;
    // 成功改名时临时路径已不存在；并发复用或写入失败时，只清理自己创建的临时文件。
    let _ = fs::remove_file(&temporary).await;
    result?;
    Ok(target)
}

#[cfg(all(test, windows))]
mod tests {
    use super::*;

    #[tokio::test]
    async fn new_build_keeps_the_old_snapshot_and_same_build_reuses_it() {
        let root = tempfile::tempdir().unwrap();
        let exe = root.path().join("codex-remote.exe");
        fs::write(&exe, b"MZ first build").await.unwrap();
        let first = prepare(&exe, root.path()).await.unwrap();
        // 只读句柄禁止写入与删除，模拟 Windows 对运行中 EXE 的占用；复用不能重写它。
        use std::os::windows::fs::OpenOptionsExt;
        let _running = std::fs::OpenOptions::new()
            .read(true)
            .share_mode(1)
            .open(&first)
            .unwrap();
        assert_eq!(prepare(&exe, root.path()).await.unwrap(), first);
        fs::write(&exe, b"MZ second build").await.unwrap();
        let second = prepare(&exe, root.path()).await.unwrap();
        assert_ne!(first, second);
        assert_eq!(fs::read(&first).await.unwrap(), b"MZ first build");
        assert_eq!(fs::read(&second).await.unwrap(), b"MZ second build");
    }

    #[tokio::test]
    async fn concurrent_preparation_publishes_one_complete_copy() {
        let root = tempfile::tempdir().unwrap();
        let exe = root.path().join("codex-remote.exe");
        let contents = [b"MZ".as_slice(), &vec![7; 1024 * 1024]].concat();
        fs::write(&exe, &contents).await.unwrap();
        let (first, second) = tokio::join!(prepare(&exe, root.path()), prepare(&exe, root.path()));
        let first = first.unwrap();
        assert_eq!(first, second.unwrap());
        assert_eq!(fs::read(&first).await.unwrap(), contents);
        let mut files = fs::read_dir(first.parent().unwrap()).await.unwrap();
        assert!(files.next_entry().await.unwrap().is_some());
        assert!(
            files.next_entry().await.unwrap().is_none(),
            "不能留下临时副本"
        );
    }

    #[tokio::test]
    async fn damaged_cache_is_reported_without_overwriting_it() {
        let root = tempfile::tempdir().unwrap();
        let exe = root.path().join("codex-remote.exe");
        fs::write(&exe, b"MZ original").await.unwrap();
        let cached = prepare(&exe, root.path()).await.unwrap();
        fs::write(&cached, b"damaged").await.unwrap();
        assert!(prepare(&exe, root.path()).await.is_err());
        assert_eq!(fs::read(&cached).await.unwrap(), b"damaged");
    }
}
