//! 只连接 Codex 桌面 App 自带的后端。安装发现使用 Windows 包管理 API，
//! 本项目不搜索 PATH、不查 npm，也不启动用户单独安装的 CLI。

use crate::error::{AppError, Result};
use crate::{platform, storage};
use futures_util::{SinkExt, StreamExt};
use serde::Deserialize;
use serde_json::json;
use std::path::{Path, PathBuf};
use std::process::Stdio;
use std::time::Duration;
use tokio::io::AsyncReadExt;
use tokio_tungstenite::tungstenite::{client::IntoClientRequest, Message};

#[derive(Clone)]
pub struct AttachedConnection {
    pub url: String,
    pub token: String,
    pub binary: PathBuf,
    pub owner_pid: u32,
    pub engine_pid: u32,
    pub record_path: PathBuf,
}

#[derive(Clone, Debug)]
pub struct DesktopInstallation {
    pub executable: PathBuf,
    pub binary: PathBuf,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct ConnectionRecord {
    url: String,
    token: String,
    binary: PathBuf,
    pid: u32,
    engine_pid: u32,
    kind: String,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct DesktopPointer {
    connection_file: PathBuf,
    desktop_exe: PathBuf,
}

fn same_path(left: &Path, right: &Path) -> bool {
    fn normalized(path: &Path) -> String {
        path.to_string_lossy()
            .trim_start_matches(r"\\?\")
            .replace('\\', "/")
            .trim_end_matches('/')
            .to_lowercase()
    }
    normalized(left) == normalized(right)
}

/// PE 校验只读取文件头，不执行候选程序。失效的桌面安装不会降级到另一份 CLI。
async fn native_file(path: &Path) -> Result<PathBuf> {
    if !path.is_absolute() {
        return Err(AppError::internal("桌面程序必须使用绝对路径。"));
    }
    let canonical = tokio::fs::canonicalize(path)
        .await
        .map_err(|_| AppError::internal("桌面安装中的程序文件不存在。"))?;
    let mut file = tokio::fs::File::open(&canonical).await?;
    let mut header = [0u8; 2];
    if file.read_exact(&mut header).await.is_err() || header != *b"MZ" {
        return Err(AppError::internal(
            "桌面安装中的程序不是有效的 Windows 可执行文件。",
        ));
    }
    Ok(canonical)
}

fn validate_record(record: &ConnectionRecord) -> Result<()> {
    let endpoint =
        url::Url::parse(&record.url).map_err(|_| AppError::internal("桌面共享连接地址无效。"))?;
    if record.kind != "desktop-shared"
        || endpoint.scheme() != "ws"
        || endpoint.host_str() != Some("127.0.0.1")
        || endpoint.port().is_none()
        || endpoint.port() == Some(0)
        || !endpoint.username().is_empty()
        || endpoint.password().is_some()
        || endpoint.query().is_some()
        || endpoint.fragment().is_some()
        || endpoint.path() != "/"
    {
        return Err(AppError::internal(
            "桌面共享连接必须为带鉴权的本机回环 WebSocket。",
        ));
    }
    if !(32..=256).contains(&record.token.len())
        || !record
            .token
            .bytes()
            .all(|byte| byte.is_ascii_alphanumeric() || byte == b'-' || byte == b'_')
    {
        return Err(AppError::internal("桌面共享连接缺少有效认证令牌。"));
    }
    if record.pid == 0 || record.engine_pid == 0 || !record.binary.is_absolute() {
        return Err(AppError::internal("桌面共享连接内容无效。"));
    }
    // 内部 serve 入口也不能附加任意全局 CLI；后端必须来自桌面安装目录的 resources。
    if !record
        .binary
        .file_name()
        .is_some_and(|name| name.eq_ignore_ascii_case("codex.exe"))
        || !record
            .binary
            .parent()
            .and_then(Path::file_name)
            .is_some_and(|name| name.eq_ignore_ascii_case("resources"))
    {
        return Err(AppError::internal(
            "共享后端必须来自 Codex App 的 resources 目录。",
        ));
    }
    Ok(())
}

async fn read_record(file: &Path) -> Result<ConnectionRecord> {
    let metadata = tokio::fs::metadata(file)
        .await
        .map_err(|_| AppError::internal("无法读取桌面共享连接记录。"))?;
    if !metadata.is_file() || metadata.len() > 16384 {
        return Err(AppError::internal("桌面共享连接记录格式无效。"));
    }
    let data = tokio::fs::read(file).await?;
    let record = serde_json::from_slice(&data)
        .map_err(|_| AppError::internal("桌面共享连接记录格式无效。"))?;
    validate_record(&record)?;
    Ok(record)
}

/// 保留旧版连接记录字段，允许新 Rust 网关附加当前仍在工作的 Node 桌面包装器。
/// PID 探测只用于拒绝已退出实例；真正的身份仍由后续 token 握手校验。
pub async fn load_attached(file: &Path) -> Result<AttachedConnection> {
    if !file.is_absolute() {
        return Err(AppError::internal("桌面连接记录必须使用绝对路径。"));
    }
    let record = read_record(file).await?;
    if !platform::process_exists(record.pid) || !platform::process_exists(record.engine_pid) {
        return Err(AppError::new(
            409,
            "桌面执行实例已经退出，请通过本项目重新启动桌面。",
        ));
    }
    let binary = native_file(&record.binary).await?;
    Ok(AttachedConnection {
        url: record.url,
        token: record.token,
        binary,
        owner_pid: record.pid,
        engine_pid: record.engine_pid,
        record_path: file.to_path_buf(),
    })
}

/// 只完成独立 WebSocket 的初始化，绝不读取个人会话、创建任务或回答审批。
pub async fn probe(record: &AttachedConnection) -> Result<()> {
    let operation = async {
        let mut request = record
            .url
            .clone()
            .into_client_request()
            .map_err(|_| AppError::internal("无法验证桌面共享连接。"))?;
        request.headers_mut().insert(
            "Authorization",
            format!("Bearer {}", record.token)
                .parse()
                .map_err(|_| AppError::internal("桌面认证信息无效。"))?,
        );
        // 安装探测只需初始化结果，使用小于实际协议流的上限，拒绝异常巨大的握手回复。
        let mut config = tokio_tungstenite::tungstenite::protocol::WebSocketConfig::default();
        config.max_message_size = Some(1024 * 1024);
        config.max_frame_size = Some(1024 * 1024);
        let (mut socket, _) =
            tokio_tungstenite::connect_async_with_config(request, Some(config), false)
                .await
                .map_err(|_| AppError::internal("无法连接桌面共享后端。"))?;
        socket.send(Message::text(json!({"id":"desktop-launch-check","method":"initialize","params":{"clientInfo":{"name":"remote_codex_launch_check","version":env!("CARGO_PKG_VERSION")}}}).to_string())).await.map_err(|_| AppError::internal("桌面共享连接初始化失败。"))?;
        while let Some(message) = socket.next().await {
            let message = message.map_err(|_| AppError::internal("桌面共享连接初始化失败。"))?;
            match message {
                Message::Text(text) => {
                    let value: serde_json::Value = serde_json::from_str(&text)
                        .map_err(|_| AppError::internal("桌面共享连接返回无效消息。"))?;
                    if value["id"] != "desktop-launch-check" {
                        continue;
                    }
                    if value.get("error").is_some() || value.get("result").is_none() {
                        return Err(AppError::internal("桌面共享连接初始化被拒绝。"));
                    }
                    socket
                        .send(Message::text("{\"method\":\"initialized\"}"))
                        .await
                        .map_err(|_| AppError::internal("桌面共享连接初始化失败。"))?;
                    let _ = socket.close(None).await;
                    return Ok(());
                }
                Message::Close(_) | Message::Binary(_) => break,
                _ => {}
            }
        }
        Err(AppError::internal("桌面共享连接在初始化前关闭。"))
    };
    tokio::time::timeout(Duration::from_secs(5), operation)
        .await
        .map_err(|_| AppError::internal("验证桌面共享连接超时。"))?
}

/// 指针必须位于运行目录的直接子目录；真实路径检查额外排除目录链接越界。
fn valid_pointer(runtime: &Path, file: &Path) -> bool {
    if !file.is_absolute()
        || file.file_name().and_then(|part| part.to_str()) != Some("connection.json")
    {
        return false;
    }
    let Some(directory) = file.parent() else {
        return false;
    };
    if !directory
        .parent()
        .is_some_and(|parent| same_path(parent, runtime))
    {
        return false;
    }
    let name = directory
        .file_name()
        .and_then(|part| part.to_str())
        .unwrap_or_default();
    let Some(suffix) = name.strip_prefix("desktop-session-") else {
        return false;
    };
    suffix.len() == 20 && suffix.bytes().all(|byte| byte.is_ascii_hexdigit())
}

async fn reusable(runtime: &Path) -> Result<Option<AttachedConnection>> {
    let file = runtime.join("desktop-current.json");
    let metadata = match tokio::fs::metadata(&file).await {
        Ok(value) => value,
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => return Ok(None),
        Err(_) => return Err(AppError::internal("无法读取桌面复用记录。")),
    };
    if metadata.len() > 16384 {
        return Err(AppError::internal("桌面复用记录超出大小限制。"));
    }
    let pointer: DesktopPointer = serde_json::from_slice(&tokio::fs::read(&file).await?)
        .map_err(|_| AppError::internal("桌面复用记录损坏，未另开后端。"))?;
    if !valid_pointer(runtime, &pointer.connection_file) || !pointer.desktop_exe.is_absolute() {
        return Err(AppError::internal(
            "桌面复用记录指向运行目录之外，未另开后端。",
        ));
    }
    let canonical = match tokio::fs::canonicalize(&pointer.connection_file).await {
        Ok(value) => value,
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => return Ok(None),
        Err(_) => return Err(AppError::internal("桌面复用连接记录不可读取。")),
    };
    if !valid_pointer(&tokio::fs::canonicalize(runtime).await?, &canonical) {
        return Err(AppError::internal("桌面复用目录链接越界，未另开后端。"));
    }
    let record = read_record(&canonical).await?;
    let expected = pointer
        .desktop_exe
        .parent()
        .ok_or_else(|| AppError::internal("桌面复用记录无效。"))?
        .join("resources")
        .join("codex.exe");
    if !same_path(&record.binary, &expected) {
        return Err(AppError::internal("桌面复用记录的后端与安装不一致。"));
    }
    if !platform::process_exists(record.pid) || !platform::process_exists(record.engine_pid) {
        return Ok(None);
    }
    let connection = load_attached(&canonical).await?;
    probe(&connection).await?;
    Ok(Some(connection))
}

/// 当前用户安装的包路径。API 第一次获取缓冲区大小，第二次取得名称和安装目录。
#[cfg(windows)]
fn package_paths() -> Result<Vec<PathBuf>> {
    use std::ptr::null_mut;
    use windows_sys::Win32::Foundation::ERROR_INSUFFICIENT_BUFFER;
    use windows_sys::Win32::Storage::Packaging::Appx::{
        GetPackagePathByFullName, GetPackagesByPackageFamily,
    };
    unsafe {
        let family = platform::wide("OpenAI.Codex_2p2nqsd0c76g0");
        let mut count = 0;
        let mut length = 0;
        let result = GetPackagesByPackageFamily(
            family.as_ptr(),
            &mut count,
            null_mut(),
            &mut length,
            null_mut(),
        );
        if result == 0 && count == 0 {
            return Ok(vec![]);
        }
        if result != ERROR_INSUFFICIENT_BUFFER || count > 256 || length > 1024 * 1024 {
            return Err(AppError::internal(
                "无法读取当前用户的 Codex App 安装信息。",
            ));
        }
        let mut names = vec![null_mut(); count as usize];
        let mut buffer = vec![0u16; length as usize];
        if GetPackagesByPackageFamily(
            family.as_ptr(),
            &mut count,
            names.as_mut_ptr(),
            &mut length,
            buffer.as_mut_ptr(),
        ) != 0
        {
            return Err(AppError::internal("Codex App 安装信息已变化，请重试。"));
        }
        let mut installed = Vec::new();
        for name in names.into_iter().take(count as usize) {
            let mut size = 0;
            if GetPackagePathByFullName(name, &mut size, null_mut()) != ERROR_INSUFFICIENT_BUFFER
                || size > 32768
            {
                continue;
            }
            let mut path = vec![0u16; size as usize];
            if GetPackagePathByFullName(name, &mut size, path.as_mut_ptr()) == 0 {
                use std::os::windows::ffi::OsStringExt;
                if path.last() == Some(&0) {
                    path.pop();
                }
                installed.push(PathBuf::from(std::ffi::OsString::from_wide(&path)));
            }
        }
        // 旧版可同时存在于包目录，按版本数字选择最新安装；不依赖字符串字典序。
        installed.sort_by_key(|path| {
            path.file_name()
                .unwrap_or_default()
                .to_string_lossy()
                .split('_')
                .nth(1)
                .unwrap_or_default()
                .split('.')
                .filter_map(|n| n.parse::<u64>().ok())
                .collect::<Vec<_>>()
        });
        installed.reverse();
        Ok(installed)
    }
}

#[cfg(not(windows))]
fn package_paths() -> Result<Vec<PathBuf>> {
    Err(AppError::internal("桌面共享入口仅支持 Windows。"))
}

/// 清单中的 Application Id=App 才是实际 GUI。安装目录可能保留会立即退出的别名。
fn manifest_executable(text: &str) -> Option<PathBuf> {
    use quick_xml::{events::Event, Reader};
    let mut reader = Reader::from_str(text);
    loop {
        match reader.read_event().ok()? {
            Event::Start(tag) | Event::Empty(tag)
                if tag.local_name().as_ref() == b"Application" =>
            {
                let mut id = None;
                let mut executable = None;
                for attribute in tag.attributes() {
                    let attribute = attribute.ok()?;
                    let value = attribute
                        .decode_and_unescape_value(reader.decoder())
                        .ok()?
                        .into_owned();
                    match attribute.key.local_name().as_ref() {
                        b"Id" => id = Some(value),
                        b"Executable" => executable = Some(value),
                        _ => {}
                    }
                }
                if id.as_deref() == Some("App") {
                    return executable
                        .filter(|value| !value.trim().is_empty())
                        .map(PathBuf::from);
                }
            }
            Event::Eof => return None,
            _ => {}
        }
    }
}

pub async fn check() -> Result<DesktopInstallation> {
    let explicit = std::env::var_os("REMOTE_CODEX_DESKTOP_EXE").map(PathBuf::from);
    let candidates = if let Some(path) = explicit {
        vec![path]
    } else {
        let mut candidates = vec![];
        for directory in package_paths()? {
            if let Ok(manifest) =
                tokio::fs::read_to_string(directory.join("AppxManifest.xml")).await
            {
                if let Some(executable) = manifest_executable(&manifest) {
                    candidates.push(directory.join(executable));
                }
            }
        }
        candidates
    };
    for candidate in candidates {
        let Ok(executable) = native_file(&candidate).await else {
            continue;
        };
        let Some(directory) = executable.parent() else {
            continue;
        };
        let Ok(binary) = native_file(&directory.join("resources").join("codex.exe")).await else {
            continue;
        };
        return Ok(DesktopInstallation { executable, binary });
    }
    Err(AppError::internal(
        "未找到完整的 Codex App，请先安装并登录桌面 App。",
    ))
}

/// 只检查 GUI 是否已运行，不关闭它。路径无法读取时也拒绝新启动，防止 Electron
/// 单实例机制把包装器配置送给旧桌面而产生未共享的后端。
#[cfg(windows)]
fn assert_desktop_stopped(installation: &DesktopInstallation) -> Result<()> {
    use windows_sys::Win32::Foundation::{CloseHandle, INVALID_HANDLE_VALUE};
    use windows_sys::Win32::System::Diagnostics::ToolHelp::{
        CreateToolhelp32Snapshot, Process32FirstW, Process32NextW, PROCESSENTRY32W,
        TH32CS_SNAPPROCESS,
    };
    use windows_sys::Win32::System::Threading::{
        OpenProcess, QueryFullProcessImageNameW, PROCESS_QUERY_LIMITED_INFORMATION,
    };
    unsafe {
        let snapshot = CreateToolhelp32Snapshot(TH32CS_SNAPPROCESS, 0);
        if snapshot == INVALID_HANDLE_VALUE {
            return Err(AppError::internal("无法检查当前桌面进程。"));
        }
        let mut entry: PROCESSENTRY32W = std::mem::zeroed();
        entry.dwSize = std::mem::size_of_val(&entry) as u32;
        let mut found = Process32FirstW(snapshot, &mut entry);
        let mut conflict = false;
        while found != 0 {
            let end = entry
                .szExeFile
                .iter()
                .position(|value| *value == 0)
                .unwrap_or(entry.szExeFile.len());
            let name = String::from_utf16_lossy(&entry.szExeFile[..end]).to_lowercase();
            if name == "chatgpt.exe"
                || name == "codex.exe"
                || installation
                    .executable
                    .file_name()
                    .is_some_and(|value| value.to_string_lossy().eq_ignore_ascii_case(&name))
            {
                let process =
                    OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, 0, entry.th32ProcessID);
                if process.is_null() {
                    conflict = true;
                    break;
                }
                let mut path = vec![0u16; 32768];
                let mut size = path.len() as u32;
                let result = QueryFullProcessImageNameW(process, 0, path.as_mut_ptr(), &mut size);
                CloseHandle(process);
                if result == 0 {
                    conflict = true;
                    break;
                }
                let path = PathBuf::from(String::from_utf16_lossy(&path[..size as usize]));
                let normalized = path.to_string_lossy().replace('\\', "/").to_lowercase();
                if same_path(&path, &installation.executable)
                    || normalized.ends_with("/app/chatgpt.exe")
                    || normalized.ends_with("/app/codex.exe")
                {
                    conflict = true;
                    break;
                }
            }
            found = Process32NextW(snapshot, &mut entry);
        }
        CloseHandle(snapshot);
        if conflict {
            return Err(AppError::new(
                409,
                "Codex 桌面仍在独立运行，请正常退出桌面后再使用本项目启动；不会强制结束现有任务。",
            ));
        }
    }
    Ok(())
}

#[cfg(not(windows))]
fn assert_desktop_stopped(_installation: &DesktopInstallation) -> Result<()> {
    Err(AppError::internal("桌面共享入口仅支持 Windows。"))
}

/// 正式入口与隔离 GUI 验收共用同一份命令构造。验收只在返回的 Command 上追加
/// 独立 Electron/CODEX_HOME 目录，不复制参数清理和桌面工具环境的核心实现。
pub fn desktop_command(
    installation: &DesktopInstallation,
    exe: &Path,
    directory: &Path,
) -> tokio::process::Command {
    let mut command = tokio::process::Command::new(&installation.executable);
    command
        .current_dir(installation.executable.parent().unwrap())
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(Stdio::null());
    // 仅修改本次子进程环境。移除旧路线和旧包装器变量，保留桌面工具需要的其余环境。
    let replaced = [
        "CODEX_APP_SERVER_WS_URL",
        "CODEX_APP_SERVER_USE_LOCAL_DAEMON",
        "CODEX_APP_RUNTIME_CLI_PATH",
        "REMOTE_CODEX_ATTACH_FILE",
        "CODEX_CLI_PATH",
        "CODEX_APP_SERVER_FORCE_CLI",
        "REMOTE_CODEX_NODE_BINARY",
        "REMOTE_CODEX_DESKTOP_ADAPTER",
        "REMOTE_CODEX_DESKTOP_BINARY",
        "REMOTE_CODEX_DESKTOP_RUNTIME",
        "REMOTE_CODEX_INTERNAL_MODE",
    ];
    for (key, _) in std::env::vars_os() {
        if replaced
            .iter()
            .any(|item| key.to_string_lossy().eq_ignore_ascii_case(item))
        {
            command.env_remove(key);
        }
    }
    command
        .env("CODEX_CLI_PATH", exe)
        .env("CODEX_APP_SERVER_FORCE_CLI", "1")
        .env("REMOTE_CODEX_INTERNAL_MODE", "adapter")
        .env("REMOTE_CODEX_DESKTOP_BINARY", &installation.binary)
        .env("REMOTE_CODEX_DESKTOP_RUNTIME", directory);
    #[cfg(windows)]
    command.creation_flags(
        windows_sys::Win32::System::Threading::CREATE_NEW_PROCESS_GROUP
            | windows_sys::Win32::System::Threading::DETACHED_PROCESS,
    );
    command
}

/// 内部适配器和桌面保留独立进程组；用户关闭网页终端不会结束桌面及其后端。
pub async fn prepare(runtime: &Path, exe: &Path) -> Result<AttachedConnection> {
    tokio::fs::create_dir_all(runtime).await?;
    let runtime = tokio::fs::canonicalize(runtime).await?;
    if let Some(connection) = reusable(&runtime).await? {
        return Ok(connection);
    }
    let installation = check().await?;
    assert_desktop_stopped(&installation)?;
    let directory = runtime.join(format!(
        "desktop-session-{}",
        &uuid::Uuid::new_v4().simple().to_string()[..20]
    ));
    tokio::fs::create_dir(&directory).await?;
    if let Err(error) = platform::private_directory(&directory) {
        let _ = tokio::fs::remove_dir(&directory).await;
        return Err(error);
    }
    let mut desktop = desktop_command(&installation, exe, &directory)
        .spawn()
        .map_err(|_| AppError::internal("无法启动 Codex App，请检查安装权限。"))?;
    let record_path = directory.join("connection.json");
    let deadline = tokio::time::Instant::now() + Duration::from_secs(45);
    loop {
        if desktop.try_wait()?.is_some() {
            return Err(AppError::internal(
                "Codex App 在共享连接就绪前退出，请检查桌面安装。",
            ));
        }
        if record_path.exists() {
            let connection = load_attached(&record_path).await?;
            if !same_path(&connection.binary, &installation.binary) {
                return Err(AppError::internal("桌面共享后端与当前安装不一致。"));
            }
            probe(&connection).await?;
            storage::write_json(
                &runtime.join("desktop-current.json"),
                &json!({"connectionFile":record_path,"desktopExe":installation.executable}),
            )
            .await?;
            return Ok(connection);
        }
        if tokio::time::Instant::now() >= deadline {
            return Err(AppError::internal(
                "等待桌面共享连接超时，请正常退出刚启动的桌面后重试。",
            ));
        }
        tokio::time::sleep(Duration::from_millis(100)).await;
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn manifest_uses_registered_app_and_decodes_xml() {
        let xml = r#"<Package><Applications><Application Id="Other" Executable="bad.exe"/><Application Id="App" Executable="app\ChatGPT.exe"/></Applications></Package>"#;
        assert_eq!(
            manifest_executable(xml),
            Some(PathBuf::from(r"app\ChatGPT.exe"))
        );
        assert!(manifest_executable("<broken").is_none());
    }
    #[test]
    fn connection_rejects_remote_urls_tokens_and_external_cli() {
        let mut record = ConnectionRecord {
            url: "ws://127.0.0.1:1234".into(),
            token: "a".repeat(43),
            binary: PathBuf::from(r"C:\App\resources\codex.exe"),
            pid: 1,
            engine_pid: 2,
            kind: "desktop-shared".into(),
        };
        assert!(validate_record(&record).is_ok());
        for url in [
            "ws://example.com:1234",
            "ws://user@127.0.0.1:1234",
            "ws://127.0.0.1:1234/?token=secret",
            "ws://127.0.0.1:1234/path",
            "ws://127.0.0.1:0",
        ] {
            record.url = url.into();
            assert!(validate_record(&record).is_err());
        }
        record.url = "ws://127.0.0.1:1234".into();
        record.binary = PathBuf::from(r"C:\npm\codex.exe");
        assert!(validate_record(&record).is_err());
    }
    #[test]
    fn pointer_rejects_other_directories_and_wrong_shape() {
        let root = Path::new(r"C:\project\.runtime");
        assert!(valid_pointer(
            root,
            &root
                .join("desktop-session-0123456789abcdefabcd")
                .join("connection.json")
        ));
        assert!(!valid_pointer(
            root,
            Path::new(r"C:\other\desktop-session-0123456789abcdefabcd\connection.json")
        ));
        assert!(!valid_pointer(root, &root.join("connection.json")));
    }
}
