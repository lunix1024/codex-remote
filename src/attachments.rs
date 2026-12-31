//! 附件只读通道：预览和小文件沿用 app-server；大文件经同样路径与元数据校验后分块读取。
//! 普通预览按内容识别 MIME，HTML/SVG 只显示源码。隔离的浏览器预览另行校验 HTML。
use crate::{
    error::{AppError, Result},
    rpc::Rpc,
};
use base64::{engine::general_purpose::STANDARD, Engine};
use serde_json::{json, Value};
use std::path::{Path, PathBuf};

/// 20 MiB 是下载确认阈值和自动预览预算，不再是上传、下载的硬上限。
pub const MAX_FILE_BYTES: usize = 20 * 1024 * 1024;
pub const MAX_TEXT_BYTES: usize = 1024 * 1024;

pub struct Attachment {
    pub bytes: Vec<u8>,
    pub content_type: &'static str,
}

/// 不把客户端提供的字符串当成 URI 或相对路径解析，也不允许 UNC/设备命名空间。
/// Windows 设备名即使放在普通目录下也可能绕过普通文件语义，因此逐段检查。
pub fn validate_path(path: &str) -> Result<()> {
    let invalid = || {
        AppError::new(
            400,
            "附件路径必须是本机绝对文件路径，不能使用网络或设备路径。",
        )
    };
    if path.is_empty()
        || path.chars().any(char::is_control)
        || path.starts_with("\\\\")
        || path.starts_with("//")
    {
        return Err(invalid());
    }
    #[cfg(windows)]
    {
        let bytes = path.as_bytes();
        if bytes.len() < 3
            || !bytes[0].is_ascii_alphabetic()
            || bytes[1] != b':'
            || !matches!(bytes[2], b'/' | b'\\')
            || path[2..].contains([':', '<', '>', '"', '|', '?', '*'])
        {
            return Err(invalid());
        }
        for part in path[3..].split(['/', '\\']) {
            let name = part
                .trim_end_matches([' ', '.'])
                .split('.')
                .next()
                .unwrap_or("");
            let name = name.trim_end_matches(' ').to_uppercase();
            let device = matches!(
                name.as_str(),
                "CON" | "PRN" | "AUX" | "NUL" | "CONIN$" | "CONOUT$"
            ) || ["COM", "LPT"].iter().any(|prefix| {
                name.strip_prefix(prefix).is_some_and(|suffix| {
                    matches!(
                        suffix,
                        "1" | "2" | "3" | "4" | "5" | "6" | "7" | "8" | "9" | "¹" | "²" | "³"
                    )
                })
            });
            if device {
                return Err(invalid());
            }
        }
        // 映射盘也可能指向网络共享；只拒绝远程盘，不把不存在的盘误报为设备路径。
        let root: Vec<u16> = format!("{}:\\", &path[..1])
            .encode_utf16()
            .chain([0])
            .collect();
        if unsafe { windows_sys::Win32::Storage::FileSystem::GetDriveTypeW(root.as_ptr()) } == 4 {
            return Err(invalid());
        }
    }
    if !Path::new(path).is_absolute() {
        return Err(invalid());
    }
    Ok(())
}

/// canonicalize 会在 Windows 返回可信的扩展路径前缀；只去掉本机盘符的前缀，
/// 然后重新校验，阻止目录联接/符号链接把一个看似本机的路径导向 UNC 共享。
pub(crate) fn canonical_local(path: PathBuf) -> Result<String> {
    let path = path
        .to_str()
        .ok_or_else(|| AppError::new(400, "附件路径包含无法识别的字符。"))?;
    #[cfg(windows)]
    let path = path.strip_prefix("\\\\?\\").unwrap_or(path);
    validate_path(path)?;
    Ok(path.to_string())
}

fn io_error(error: std::io::Error) -> AppError {
    match error.kind() {
        std::io::ErrorKind::NotFound => AppError::new(404, "文件不存在，可能已被移动或删除。"),
        std::io::ErrorKind::PermissionDenied => AppError::new(403, "没有权限读取这个文件。"),
        _ => AppError::new(502, "无法检查附件，请确认文件仍在本机且可以访问。"),
    }
}

/// RPC 当前只保留上游 message，故按常见 OS 错误标记兼容 Windows/Unix；
/// 不向客户端直接转发上游路径或协议细节。读取超时没有写入副作用，不使用 RESULT_UNKNOWN。
fn rpc_error(error: AppError) -> AppError {
    let message = error.message.to_lowercase();
    if [
        "not found",
        "no such file",
        "os error 2)",
        "os error 3)",
        "找不到指定的文件",
        "找不到指定的路径",
    ]
    .iter()
    .any(|marker| message.contains(marker))
    {
        AppError::new(404, "文件不存在，可能已被移动或删除。")
    } else if [
        "permission denied",
        "access denied",
        "os error 5)",
        "os error 13)",
        "拒绝访问",
    ]
    .iter()
    .any(|marker| message.contains(marker))
    {
        AppError::new(403, "桌面后端没有权限读取这个文件。")
    } else if error.status == 504 {
        AppError::new(504, "读取附件超时，请稍后重试。")
    } else if error.status == 503 {
        AppError::new(503, "桌面连接已断开，请等待恢复后重新读取附件。")
    } else {
        AppError::new(502, "桌面后端无法读取附件，请确认文件可用并重试。")
    }
}

fn check_epoch(rpc: &Rpc, epoch: u64) -> Result<()> {
    if !rpc.connected() || rpc.epoch() != epoch {
        Err(AppError::new(503, "桌面连接已变化，请重新读取附件。"))
    } else {
        Ok(())
    }
}

/// 协议为整文件 base64，没有分块读取和 size 字段。先用同主机 stat 拦截已知大文件，
/// 再查询上游 metadata；读取期间文件仍可能变化，因此 encoded/decoded 大小都需检查。
/// 此路径不创建或恢复会话，也不会发出模型请求。
pub async fn read(rpc: &Rpc, requested_path: &str) -> Result<Attachment> {
    let bytes = read_bytes(rpc, requested_path).await?;
    let content_type = preview_type(&bytes)?;
    Ok(Attachment {
        bytes,
        content_type,
    })
}

pub enum Download {
    Buffered(Vec<u8>),
    Stream(DownloadFile),
}

/// 下载保留已校验的文件句柄，发送期间不重新解析用户路径；读取不越过确认时的大小。
pub struct DownloadFile {
    file: tokio::fs::File,
    pub size: u64,
    remaining: u64,
    rpc: Rpc,
    epoch: u64,
}
impl DownloadFile {
    pub async fn chunk(&mut self) -> std::io::Result<Option<Vec<u8>>> {
        use tokio::io::AsyncReadExt;
        check_epoch(&self.rpc, self.epoch).map_err(std::io::Error::other)?;
        if self.remaining == 0 {
            return Ok(None);
        }
        let mut bytes = vec![0; self.remaining.min(64 * 1024) as usize];
        let n = self.file.read(&mut bytes).await?;
        if n == 0 {
            return Err(std::io::Error::new(
                std::io::ErrorKind::UnexpectedEof,
                "附件在下载期间发生变化",
            ));
        }
        bytes.truncate(n);
        self.remaining -= n as u64;
        Ok(Some(bytes))
    }
}

/// 大小查询不读取正文，也不受预览预算影响；与下载共用路径和共享后端检查。
pub async fn file_info(rpc: &Rpc, requested_path: &str) -> Result<(String, u64)> {
    validate_path(requested_path)?;
    let epoch = rpc.epoch();
    check_epoch(rpc, epoch)?;
    let canonical = tokio::fs::canonicalize(requested_path)
        .await
        .map_err(io_error)?;
    let path = canonical_local(canonical)?;
    let local = tokio::fs::metadata(&path).await.map_err(io_error)?;
    if !local.is_file() {
        return Err(AppError::new(400, "附件路径必须指向普通文件。"));
    }
    let metadata = rpc
        .call("fs/getMetadata", json!({"path":path}))
        .await
        .map_err(rpc_error)?;
    check_epoch(rpc, epoch)?;
    if metadata["isFile"] != true || metadata["isDirectory"] != false {
        return Err(AppError::new(400, "附件路径已不再是可读取的普通文件。"));
    }
    Ok((path, local.len()))
}

/// app-server 的 fs/readFile 只有整文件 base64，且共享 RPC 有 32 MiB 消息预算。
/// 大文件下载因此改用主机只读流，保留共享后端元数据校验，不扩大 RPC 消息内存上限。
pub async fn download(
    rpc: &Rpc,
    requested_path: &str,
    confirmed_size: Option<u64>,
) -> Result<Download> {
    let epoch = rpc.epoch();
    let (path, size) = file_info(rpc, requested_path).await?;
    if size <= MAX_FILE_BYTES as u64 {
        return Ok(Download::Buffered(read_bytes(rpc, &path).await?));
    }
    if confirmed_size != Some(size) {
        return Err(
            AppError::new(409, "文件超过 20 MiB 或大小已变化，请确认大小后重新下载。")
                .with_code("DOWNLOAD_CONFIRMATION_REQUIRED"),
        );
    }
    let file = tokio::fs::File::open(path).await.map_err(io_error)?;
    if file.metadata().await.map_err(io_error)?.len() != size {
        return Err(AppError::new(409, "文件大小已变化，请重新点击下载并确认。")
            .with_code("DOWNLOAD_CONFIRMATION_REQUIRED"));
    }
    check_epoch(rpc, epoch)?;
    Ok(Download::Stream(DownloadFile {
        file,
        size,
        remaining: size,
        rpc: rpc.clone(),
        epoch,
    }))
}

pub(crate) async fn read_bytes(rpc: &Rpc, requested_path: &str) -> Result<Vec<u8>> {
    validate_path(requested_path)?;
    let epoch = rpc.epoch();
    check_epoch(rpc, epoch)?;
    let canonical = tokio::fs::canonicalize(requested_path)
        .await
        .map_err(io_error)?;
    let path = canonical_local(canonical)?;
    let metadata = tokio::fs::metadata(&path).await.map_err(io_error)?;
    if !metadata.is_file() {
        return Err(AppError::new(
            400,
            "附件路径必须指向普通文件，不能读取目录或设备。",
        ));
    }
    if metadata.len() > MAX_FILE_BYTES as u64 {
        return Err(AppError::new(
            413,
            "附件超过自动预览预算（20 MiB），请点击下载获取原文件。",
        ));
    }
    check_epoch(rpc, epoch)?;
    let metadata = rpc
        .call("fs/getMetadata", json!({"path":path}))
        .await
        .map_err(rpc_error)?;
    check_epoch(rpc, epoch)?;
    if metadata["isFile"] != true || metadata["isDirectory"] != false {
        return Err(AppError::new(400, "附件路径已不再是可读取的普通文件。"));
    }
    let response = rpc
        .call("fs/readFile", json!({"path":path}))
        .await
        .map_err(rpc_error)?;
    check_epoch(rpc, epoch)?;
    decode_contents(&response)
}

fn decode_contents(response: &Value) -> Result<Vec<u8>> {
    let encoded = response["dataBase64"]
        .as_str()
        .ok_or_else(|| AppError::new(502, "桌面后端返回了无效附件内容。"))?;
    // 限制解码前的分配，并在解码后处理 base64 四字节分组产生的最后 1–2 字节差异。
    if encoded.len() > MAX_FILE_BYTES.div_ceil(3) * 4 {
        return Err(AppError::new(
            413,
            "附件超过自动预览预算（20 MiB），请点击下载获取原文件。",
        ));
    }
    let bytes = STANDARD
        .decode(encoded)
        .map_err(|_| AppError::new(502, "桌面后端返回的附件编码无效。"))?;
    if bytes.len() > MAX_FILE_BYTES {
        return Err(AppError::new(
            413,
            "附件超过自动预览预算（20 MiB），请点击下载获取原文件。",
        ));
    }
    Ok(bytes)
}

fn preview_type(bytes: &[u8]) -> Result<&'static str> {
    // PDF 可能全由 ASCII 构成，但直接展示内部对象不等于文档预览；当前未接入阅读器。
    if bytes.starts_with(b"%PDF-") {
        return Err(AppError::new(415, "PDF 暂不支持预览，请在主机上查看。"));
    }
    let raster = if bytes.starts_with(b"\x89PNG\r\n\x1a\n") {
        Some("image/png")
    } else if bytes.starts_with(b"\xff\xd8\xff") {
        Some("image/jpeg")
    } else if bytes.starts_with(b"GIF87a") || bytes.starts_with(b"GIF89a") {
        Some("image/gif")
    } else if bytes.len() >= 12 && bytes.starts_with(b"RIFF") && &bytes[8..12] == b"WEBP" {
        Some("image/webp")
    } else {
        None
    };
    if let Some(content_type) = raster {
        return Ok(content_type);
    }
    let text = std::str::from_utf8(bytes)
        .ok()
        .filter(|text| {
            // 只允许常用文本控制符，避免把碰巧符合 UTF-8 的二进制直接塞进文本预览。
            !text
                .chars()
                .any(|ch| ch.is_control() && !matches!(ch, '\n' | '\r' | '\t'))
        })
        .ok_or_else(|| AppError::new(415, "该文件类型暂不支持预览，请在主机上查看。"))?;
    if text.len() > MAX_TEXT_BYTES {
        return Err(AppError::new(
            413,
            "文本超过 1 MiB，无法预览，请在主机上查看。",
        ));
    }
    Ok("text/plain; charset=utf-8")
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn rejects_non_local_and_ambiguous_paths() {
        for path in [
            "",
            "file.txt",
            "file:///C:/a.txt",
            "https://host/file",
            "C:file",
            "\\\\host\\file",
            "//host/file",
            "\\\\?\\C:\\file",
            "\\\\.\\pipe\\name",
            "C:\\a\0b",
        ] {
            assert!(validate_path(path).is_err(), "{path:?}");
        }
        #[cfg(windows)]
        for path in [
            "C:\\CON",
            "C:\\tmp\\nul.txt",
            "C:\\tmp\\COM1.log",
            "C:\\file:stream",
            "C:\\tmp\\a?",
        ] {
            assert!(validate_path(path).is_err(), "{path:?}");
        }
    }

    #[test]
    fn preview_uses_magic_and_serves_active_markup_as_plain_text() {
        for (bytes, mime) in [
            (&b"\x89PNG\r\n\x1a\n"[..], "image/png"),
            (&b"\xff\xd8\xff"[..], "image/jpeg"),
            (&b"GIF89a"[..], "image/gif"),
            (&b"RIFF1234WEBP"[..], "image/webp"),
        ] {
            assert_eq!(preview_type(bytes).unwrap(), mime);
        }
        for bytes in [
            b"<svg onload='alert(1)'/>".as_slice(),
            b"<!doctype html><script>alert(1)</script>",
            "中文文本".as_bytes(),
        ] {
            assert_eq!(preview_type(bytes).unwrap(), "text/plain; charset=utf-8");
        }
        assert_eq!(preview_type(b"\0binary").unwrap_err().status, 415);
        assert_eq!(preview_type(b"\xff\xfe").unwrap_err().status, 415);
        assert_eq!(
            preview_type(b"%PDF-1.7\n1 0 obj\n<<>>\nendobj\n%%EOF")
                .unwrap_err()
                .status,
            415
        );
        assert_eq!(
            preview_type(&vec![b'x'; MAX_TEXT_BYTES + 1])
                .unwrap_err()
                .status,
            413
        );
    }

    #[test]
    fn decoding_rechecks_limit_and_rejects_invalid_protocol() {
        assert_eq!(
            decode_contents(&json!({"dataBase64":"!"}))
                .unwrap_err()
                .status,
            502
        );
        assert_eq!(decode_contents(&json!({})).unwrap_err().status, 502);
        // 20 MiB 与 20 MiB + 1 落在同一个 base64 分组，必须保留解码后检查。
        let encoded = STANDARD.encode(vec![0; MAX_FILE_BYTES + 1]);
        assert_eq!(encoded.len(), MAX_FILE_BYTES.div_ceil(3) * 4);
        assert_eq!(
            decode_contents(&json!({"dataBase64":encoded}))
                .unwrap_err()
                .status,
            413
        );
    }

    #[test]
    fn upstream_errors_have_safe_contracts() {
        assert_eq!(
            rpc_error(AppError::new(409, "No such file or directory (os error 2)")).status,
            404
        );
        assert_eq!(
            rpc_error(AppError::new(409, "Access denied (os error 5)")).status,
            403
        );
        let error = rpc_error(AppError::unknown(504, "请求超时"));
        assert_eq!(error.status, 504);
        assert!(!error.uncertain);
    }
}
