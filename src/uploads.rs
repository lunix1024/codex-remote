//! 手机附件仅写入本程序上传缓存，不接受调用方指定目标路径，也不暴露任意文件写入 RPC。
use crate::{
    attachments,
    error::{AppError, Result},
    storage::write_json,
};
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use std::{collections::HashSet, path::PathBuf, sync::Arc};
use tokio::{
    fs,
    io::{AsyncReadExt, AsyncWriteExt},
    sync::{Mutex, OwnedSemaphorePermit, Semaphore},
};

mod management;
pub use management::{UploadCommand, UploadManager, UploadStatus};

pub const MAX_ATTACHMENTS: usize = 8;

#[derive(Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct UploadedAttachment {
    pub id: String,
    pub thread_id: String,
    pub name: String,
    pub path: String,
    pub size: u64,
    pub image: bool,
}

#[derive(Serialize, Deserialize)]
struct StoredUpload {
    attachment: UploadedAttachment,
    sha256: String,
}

/// 上传重试和附件清理都要核对磁盘上的实际正文。文件大小没有业务上限，
/// 固定缓冲区逐块读取，提前遇到 EOF 或文件增长都视为不匹配。
/// 调用者保留句柄，便于清理时在最终复查前保护已经验证过的文件。
async fn matches_upload(
    file: &mut fs::File,
    expected_size: u64,
    expected_sha256: &str,
) -> std::io::Result<bool> {
    let mut hash = Sha256::new();
    let mut remaining = expected_size;
    let mut buffer = vec![0; 64 * 1024];
    loop {
        let n = file.read(&mut buffer).await?;
        if n == 0 {
            return Ok(remaining == 0 && format!("{:x}", hash.finalize()) == expected_sha256);
        }
        if n as u64 > remaining {
            return Ok(false);
        }
        remaining -= n as u64;
        hash.update(&buffer[..n]);
    }
}

pub struct UploadStore {
    directory: PathBuf,
    resolved_directory: PathBuf,
    writing: Mutex<()>,
    inflight: Arc<Semaphore>,
}

impl UploadStore {
    pub async fn open(runtime: PathBuf) -> Result<Arc<Self>> {
        let directory = runtime.join("uploads");
        fs::create_dir_all(&directory).await?;
        // 保留 uploads 这一层的目录名，清理时才能识别它是否被替换为链接或联接点。
        let directory = fs::canonicalize(runtime).await?.join("uploads");
        Ok(Arc::new(Self {
            // 原有的发送权限仍以解析后的仓库根目录为准，已有的外置仓库可继续读取。
            resolved_directory: fs::canonicalize(&directory).await?,
            directory,
            writing: Mutex::new(()),
            inflight: Arc::new(Semaphore::new(2)),
        }))
    }

    /// 在读取 HTTP 正文前获取许可，避免并发大附件占用无限量内存。
    pub async fn permit(&self) -> Result<OwnedSemaphorePermit> {
        self.inflight
            .clone()
            .acquire_owned()
            .await
            .map_err(|_| AppError::new(503, "附件上传服务不可用"))
    }

    #[cfg(test)]
    pub async fn put(
        &self,
        thread: &str,
        id: &str,
        name: &str,
        image: bool,
        bytes: &[u8],
    ) -> Result<UploadedAttachment> {
        self.put_stream(
            thread,
            id,
            name,
            image,
            axum::body::Body::from(bytes.to_vec()),
        )
        .await
    }

    /// 逐块写私有临时文件并计算摘要，无单文件大小上限；成功后原子发布。
    /// 请求取消、网络中断或落盘失败时，守卫清理半成品，不留下可发送的损坏附件。
    pub async fn put_stream(
        &self,
        thread: &str,
        id: &str,
        name: &str,
        image: bool,
        body: axum::body::Body,
    ) -> Result<UploadedAttachment> {
        use futures_util::StreamExt;
        validate_id(id)?;
        validate_name(name)?;
        let temporary = TemporaryUpload(
            self.directory
                .join(format!(".upload-{}.part", uuid::Uuid::new_v4())),
        );
        let mut options = fs::OpenOptions::new();
        options.write(true).create_new(true);
        #[cfg(unix)]
        options.mode(0o600);
        let mut file = options.open(&temporary.0).await?;
        let mut stream = body.into_data_stream();
        let mut hash = Sha256::new();
        let mut size = 0u64;
        let mut prefix = Vec::new();
        while let Some(chunk) =
            tokio::time::timeout(std::time::Duration::from_secs(90), stream.next())
                .await
                .map_err(|_| AppError::new(408, "附件传输长时间无响应，请重试"))?
        {
            let chunk = chunk.map_err(|_| AppError::new(400, "附件上传中断，请重试"))?;
            prefix
                .extend_from_slice(&chunk[..chunk.len().min(32usize.saturating_sub(prefix.len()))]);
            size = size
                .checked_add(chunk.len() as u64)
                .ok_or_else(|| AppError::new(400, "附件大小无效"))?;
            hash.update(&chunk);
            file.write_all(&chunk).await?;
        }
        file.sync_all().await?;
        drop(file);
        let hash = format!("{:x}", hash.finalize());
        let raster = matches!(
            image::guess_format(&prefix),
            Ok(image::ImageFormat::Png
                | image::ImageFormat::Jpeg
                | image::ImageFormat::Gif
                | image::ImageFormat::WebP)
        );
        if image && !raster {
            return Err(AppError::new(415, "请选择 PNG、JPEG、GIF 或 WebP 图片"));
        }
        let _guard = self.writing.lock().await;
        let folder = self.directory.join(id);
        let record = self.directory.join(format!("{id}.json"));
        if let Ok(saved) = fs::read(&record).await {
            let old: StoredUpload = serde_json::from_slice(&saved)
                .map_err(|_| AppError::new(409, "附件记录异常，请重新选择文件"))?;
            if old.attachment.thread_id == thread
                && old.attachment.name == name
                && old.sha256 == hash
            {
                if fs::metadata(&old.attachment.path).await.is_ok() {
                    return Ok(old.attachment);
                }
                return Err(AppError::new(409, "上传附件已失效，请重新选择文件"));
            }
            return Err(AppError::new(409, "上传编号已用于其他附件，请重新选择文件"));
        }
        // 写入路径只限制条目数量。达到上限也不擅自淘汰历史附件，清理由主机设置控制。
        let mut entries = fs::read_dir(&self.directory).await?;
        let mut count = 0usize;
        while let Some(entry) = entries.next_entry().await? {
            if entry.file_type().await?.is_dir() {
                count += 1;
            }
        }
        if count >= 4096 {
            return Err(AppError::new(
                413,
                "主机上传条目已满，请在主机设置的附件管理中清理后重试",
            ));
        }
        fs::create_dir_all(&folder).await?;
        let public_path = attachments::canonical_local(folder.clone())?;
        attachments::validate_path(&format!("{public_path}/{name}"))?;
        let path = folder.join(name);
        if let Ok(mut existing) = fs::File::open(&path).await {
            // 上次未写完记录时，只有大小和摘要均一致的孤立正文才能继续使用。
            if !matches_upload(&mut existing, size, &hash).await? {
                return Err(AppError::new(409, "上传内容冲突，请重新选择文件"));
            }
        } else {
            fs::rename(&temporary.0, &path).await?;
        }
        let attachment = UploadedAttachment {
            id: id.into(),
            thread_id: thread.into(),
            name: name.into(),
            path: attachments::canonical_local(fs::canonicalize(path).await?)?,
            size,
            image: raster,
        };
        write_json(
            &record,
            &serde_json::to_value(StoredUpload {
                attachment: attachment.clone(),
                sha256: hash,
            })?,
        )
        .await?;
        Ok(attachment)
    }

    /// 发送只接受当前会话上传过的编号，不接受手机直接提交任意主机路径。
    pub async fn resolve(&self, thread: &str, ids: &[String]) -> Result<Vec<UploadedAttachment>> {
        if ids.len() > MAX_ATTACHMENTS {
            return Err(AppError::new(400, "一条消息最多附加 8 个文件"));
        }
        let mut seen = HashSet::new();
        let mut result = Vec::new();
        for id in ids {
            validate_id(id)?;
            if !seen.insert(id) {
                return Err(AppError::new(400, "附件编号重复"));
            }
            let bytes = fs::read(self.directory.join(format!("{id}.json")))
                .await
                .map_err(|_| AppError::new(404, "上传附件已失效，请重新选择文件"))?;
            let saved: StoredUpload =
                serde_json::from_slice(&bytes).map_err(|_| AppError::new(409, "附件记录异常"))?;
            if saved.attachment.thread_id != thread {
                return Err(AppError::new(403, "附件不属于当前会话"));
            }
            let actual = fs::canonicalize(&saved.attachment.path)
                .await
                .map_err(|_| AppError::new(404, "上传附件不存在，请重新选择文件"))?;
            if !actual.starts_with(&self.resolved_directory)
                || fs::metadata(&actual).await?.len() != saved.attachment.size
            {
                return Err(AppError::new(409, "上传附件已变化，请重新选择文件"));
            }
            result.push(saved.attachment);
        }
        Ok(result)
    }
}

/// 守卫只删除随机临时文件，绝不删除最终附件路径。
struct TemporaryUpload(PathBuf);
impl Drop for TemporaryUpload {
    fn drop(&mut self) {
        let _ = std::fs::remove_file(&self.0);
    }
}

/// 发布和清理共用文件名约束，避免旧记录或被改写的元数据绕过上传时的路径检查。
fn validate_name(name: &str) -> Result<()> {
    if name.is_empty()
        || name.len() > 200
        || name == "."
        || name == ".."
        || name
            .chars()
            .any(|c| c.is_control() || "/\\:*?\"<>|".contains(c))
    {
        return Err(AppError::new(400, "附件文件名无效"));
    }
    Ok(())
}

fn validate_id(id: &str) -> Result<()> {
    if id.len() != 32 || !id.bytes().all(|c| c.is_ascii_hexdigit()) {
        return Err(AppError::new(400, "上传编号无效"));
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    /// 上传重试与进程重启不能产生第二份文件，编号必须绑定原会话与原始内容。
    #[tokio::test]
    async fn upload_retry_restart_and_thread_isolation() {
        let runtime = tempfile::tempdir().unwrap();
        let store = UploadStore::open(runtime.path().into()).await.unwrap();
        let id = "0123456789abcdef0123456789abcdef";
        let first = store
            .put("a", id, "中文说明.txt", false, b"hello")
            .await
            .unwrap();
        let retry = store
            .put("a", id, "中文说明.txt", false, b"hello")
            .await
            .unwrap();
        assert_eq!(first.path, retry.path);
        assert_eq!(fs::read(&first.path).await.unwrap(), b"hello");
        assert_eq!(
            store
                .put("a", id, "中文说明.txt", false, b"changed")
                .await
                .err()
                .unwrap()
                .status,
            409
        );
        assert_eq!(
            store
                .put("b", id, "中文说明.txt", false, b"hello")
                .await
                .err()
                .unwrap()
                .status,
            409
        );
        drop(store);
        let store = UploadStore::open(runtime.path().into()).await.unwrap();
        assert_eq!(
            store.resolve("a", &[id.into()]).await.unwrap()[0].path,
            first.path
        );
        assert_eq!(
            store.resolve("b", &[id.into()]).await.err().unwrap().status,
            403
        );
        assert_eq!(
            store
                .resolve("a", &[id.into(), id.into()])
                .await
                .err()
                .unwrap()
                .status,
            400
        );
        fs::remove_file(first.path).await.unwrap();
        assert_eq!(
            store.resolve("a", &[id.into()]).await.err().unwrap().status,
            404
        );
    }

    #[tokio::test]
    async fn large_stream_upload_and_interrupted_cleanup() {
        use axum::body::{Body, Bytes};
        let runtime = tempfile::tempdir().unwrap();
        let store = UploadStore::open(runtime.path().into()).await.unwrap();
        let size = attachments::MAX_FILE_BYTES + 123;
        let chunks = futures_util::stream::iter((0..=size / 65536).map(move |index| {
            Ok::<_, std::io::Error>(Bytes::from(vec![7; (size - index * 65536).min(65536)]))
        }));
        let saved = store
            .put_stream(
                "a",
                "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
                "large.bin",
                false,
                Body::from_stream(chunks),
            )
            .await
            .unwrap();
        assert_eq!(saved.size, size as u64);
        assert_eq!(fs::metadata(saved.path).await.unwrap().len(), size as u64);
        let broken = futures_util::stream::iter([
            Ok(Bytes::from_static(b"partial")),
            Err(std::io::Error::other("断线")),
        ]);
        assert!(store
            .put_stream(
                "a",
                "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb",
                "broken.bin",
                false,
                Body::from_stream(broken)
            )
            .await
            .is_err());
        let mut entries = fs::read_dir(store.directory.clone()).await.unwrap();
        while let Some(entry) = entries.next_entry().await.unwrap() {
            assert!(!entry.file_name().to_string_lossy().ends_with(".part"));
        }
    }

    /// 客户端无法指定落盘路径，声明图片也不能绕过主机格式检查与附件数量限制。
    #[tokio::test]
    async fn invalid_paths_formats_and_limits_are_rejected() {
        let runtime = tempfile::tempdir().unwrap();
        let store = UploadStore::open(runtime.path().into()).await.unwrap();
        let id = "0123456789abcdef0123456789abcdef";
        for name in ["../escape.txt", "D:\\secret.txt", "bad\n.txt", ".", ""] {
            assert_eq!(
                store
                    .put("a", id, name, false, b"x")
                    .await
                    .err()
                    .unwrap()
                    .status,
                400
            );
        }
        assert_eq!(
            store
                .put("a", "../x", "a.txt", false, b"x")
                .await
                .err()
                .unwrap()
                .status,
            400
        );
        assert_eq!(
            store
                .put("a", id, "fake.png", true, b"%PDF")
                .await
                .err()
                .unwrap()
                .status,
            415
        );
        assert_eq!(
            store
                .resolve("a", &vec![id.into(); 9])
                .await
                .err()
                .unwrap()
                .status,
            400
        );
        assert_eq!(
            store.resolve("a", &[id.into()]).await.err().unwrap().status,
            404
        );
    }
}
