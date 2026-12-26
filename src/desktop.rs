//! 只连接 Codex 桌面 App 自带的后端。安装发现使用 Windows 包管理 API 或 macOS 应用包，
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

pub use crate::prediction::Endpoint as PredictionEndpoint;

#[cfg(target_os = "macos")]
mod macos;
#[cfg(target_os = "macos")]
pub use macos::account_notice;
#[cfg(windows)]
mod windows;
#[cfg(windows)]
pub use windows::matches_process as windows_package_matches;
#[cfg(windows)]
mod windows_account;
#[cfg(windows)]
mod windows_network;
#[cfg(windows)]
pub use windows_account::account_notice;

/// 仅对可以通过重建桌面共享连接恢复的状态提供重启确认；安装和文件权限错误直接报告。
pub(crate) const DESKTOP_RESTART_REQUIRED: &str = "DESKTOP_RESTART_REQUIRED";

/// 区分断线恢复与可选的桥接升级：前者拒绝后结束启动，后者拒绝后继续复用健康连接。
/// 确认界面据此给出准确文案；两种情况都必须得到明确同意，才能关闭 Codex。
pub enum RestartPrompt<'a> {
    Required(&'a str),
    AdapterUpdate(&'a str),
}

#[derive(Clone)]
pub struct AttachedConnection {
    pub url: String,
    pub token: String,
    pub binary: PathBuf,
    pub owner_pid: u32,
    pub engine_pid: u32,
    pub record_path: PathBuf,
    /// 可选的本机预测通道。旧版桥接没有该字段，继续提供原来的会话功能。
    pub predictions: Option<PredictionEndpoint>,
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
    /// 旧版记录没有构建指纹，仍允许附加，并在交互启动时提示可重启以启用当前桥接。
    #[serde(default)]
    adapter_fingerprint: Option<String>,
    // 预测属于附加能力，格式不兼容时单独忽略，不能因此让桌面握手失败。
    #[serde(default)]
    predictions: serde_json::Value,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct DesktopPointer {
    connection_file: PathBuf,
    desktop_exe: PathBuf,
}

#[cfg(windows)]
pub(crate) fn same_path(left: &Path, right: &Path) -> bool {
    fn normalized(path: &Path) -> String {
        path.to_string_lossy()
            .trim_start_matches(r"\\?\")
            .replace('\\', "/")
            .trim_end_matches('/')
            .to_lowercase()
    }
    normalized(left) == normalized(right)
}

#[cfg(not(windows))]
fn same_path(left: &Path, right: &Path) -> bool {
    // macOS 允许使用区分大小写的卷，反斜杠也是合法文件名的一部分。
    left == right
}

/// PE / Mach-O 校验只读取文件头，不执行候选程序。失效的安装不会降级到另一份 CLI。
pub(crate) async fn native_file(path: &Path) -> Result<PathBuf> {
    if !path.is_absolute() {
        return Err(AppError::internal("桌面程序必须使用绝对路径。"));
    }
    let canonical = tokio::fs::canonicalize(path)
        .await
        .map_err(|_| AppError::internal("桌面安装中的程序文件不存在。"))?;
    #[cfg(target_os = "macos")]
    {
        use std::os::unix::fs::PermissionsExt;
        // macOS 候选路径从规范化后的应用包根目录构造，拒绝包内链接跳转到其他程序。
        if canonical != path {
            return Err(AppError::internal(
                "桌面程序路径不能通过符号链接指向其他程序。",
            ));
        }
        let metadata = tokio::fs::metadata(&canonical).await?;
        if !metadata.is_file() || metadata.permissions().mode() & 0o111 == 0 {
            return Err(AppError::internal("桌面安装中的程序不可执行。"));
        }
    }
    let mut file = tokio::fs::File::open(&canonical).await?;
    let mut header = [0u8; 4];
    if file.read_exact(&mut header).await.is_err() || !platform::is_native_header(&header) {
        return Err(AppError::internal(
            "桌面安装中的程序不是有效的本机可执行文件。",
        ));
    }
    Ok(canonical)
}

// 新版 macOS 的 codex-cli/bin/codex 是转发脚本。与桌面自身一致，直接使用其中的
// Mach-O 程序，兼容早期将 codex 放在 Resources 根目录的版本。
#[cfg(target_os = "macos")]
const MAC_BACKENDS: &[&str] = &[
    "Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex",
    "Contents/Resources/codex",
];

#[cfg(target_os = "macos")]
fn desktop_bundle(executable: &Path) -> Option<&Path> {
    let directory = executable.parent()?;
    if !directory.ends_with("Contents/MacOS") {
        return None;
    }
    directory
        .parent()?
        .parent()
        .filter(|path| path.extension().is_some_and(|ext| ext == "app"))
}

/// 安装发现与复用指针必须使用同一套后端布局。
fn bundled_binaries(executable: &Path) -> Vec<PathBuf> {
    #[cfg(target_os = "macos")]
    if let Some(bundle) = desktop_bundle(executable) {
        return MAC_BACKENDS.iter().map(|path| bundle.join(path)).collect();
    }
    #[cfg(not(target_os = "macos"))]
    if let Some(directory) = executable.parent() {
        return vec![directory.join("resources").join("codex.exe")];
    }
    Vec::new()
}

/// 供内部桌面连接校验和独立桥接共用，禁止把普通命令行安装当作内置后端。
pub(crate) fn is_bundled_binary(path: &Path) -> bool {
    if !path.is_absolute() {
        return false;
    }
    #[cfg(target_os = "macos")]
    {
        path.ancestors().any(|bundle| {
            bundle.extension().is_some_and(|ext| ext == "app")
                && MAC_BACKENDS.iter().any(|name| {
                    path.strip_prefix(bundle)
                        .is_ok_and(|p| p == Path::new(name))
                })
        })
    }
    #[cfg(not(target_os = "macos"))]
    {
        path.file_name()
            .is_some_and(|name| name.eq_ignore_ascii_case("codex.exe"))
            && path
                .parent()
                .and_then(Path::file_name)
                .is_some_and(|name| name.eq_ignore_ascii_case("resources"))
    }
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
    // 加载桌面记录时不能附加任意全局 CLI；后端必须来自桌面安装目录的 resources。
    if !is_bundled_binary(&record.binary) {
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
        predictions: serde_json::from_value::<PredictionEndpoint>(record.predictions)
            .ok()
            .filter(PredictionEndpoint::valid),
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
        socket.send(Message::text(json!({"id":"desktop-launch-check","method":"initialize","params":{"clientInfo":{"name":"codex_remote_launch_check","version":env!("CARGO_PKG_VERSION")}}}).to_string())).await.map_err(|_| AppError::internal("桌面共享连接初始化失败。"))?;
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

pub(crate) async fn reusable(runtime: &Path) -> Result<Option<AttachedConnection>> {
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
    if !bundled_binaries(&pointer.desktop_exe)
        .iter()
        .any(|expected| same_path(&record.binary, expected))
    {
        return Err(AppError::internal("桌面复用记录的后端与安装不一致。"));
    }
    if !platform::process_exists(record.pid) || !platform::process_exists(record.engine_pid) {
        return Ok(None);
    }
    let connection = load_attached(&canonical).await?;
    probe(&connection)
        .await
        .map_err(|error| error.with_code(DESKTOP_RESTART_REQUIRED))?;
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
        let family = platform::wide(windows::FAMILY);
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

#[cfg(not(any(windows, target_os = "macos")))]
fn package_paths() -> Result<Vec<PathBuf>> {
    Err(AppError::internal("桌面共享入口仅支持 Windows 和 macOS。"))
}

/// 清单中的 Application Id=App 才是实际 GUI。安装目录可能保留会立即退出的别名。
#[cfg(not(target_os = "macos"))]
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

#[cfg(not(target_os = "macos"))]
async fn default_candidates() -> Result<Vec<PathBuf>> {
    let mut candidates = vec![];
    for directory in package_paths()? {
        if let Ok(manifest) = tokio::fs::read_to_string(directory.join("AppxManifest.xml")).await {
            if let Some(executable) = manifest_executable(&manifest) {
                candidates.push(directory.join(executable));
            }
        }
    }
    Ok(candidates)
}

#[cfg(target_os = "macos")]
async fn default_candidates() -> Result<Vec<PathBuf>> {
    let mut directories = vec![PathBuf::from("/Applications")];
    if let Some(home) = std::env::home_dir() {
        directories.push(home.join("Applications"));
    }
    let mut candidates = vec![];
    for directory in directories {
        candidates.push(directory.join("Codex.app"));
        candidates.push(directory.join("ChatGPT.app"));
    }
    Ok(candidates)
}

/// 支持指定 .app 目录或其真实主程序。两种输入均按包标识、清单与路径核对，
/// 不能用同一目录下的任意辅助程序替换主程序。
#[cfg(target_os = "macos")]
fn macos_executable(candidate: &Path) -> Option<PathBuf> {
    use std::ffi::{c_char, c_int, CStr, CString, OsStr};
    use std::os::unix::ffi::OsStrExt;
    extern "C" {
        fn codex_desktop_executable(
            bundle: *const c_char,
            output: *mut c_char,
            capacity: usize,
        ) -> c_int;
    }
    if !candidate.is_absolute() {
        return None;
    }
    let candidate = candidate.canonicalize().ok()?;
    let bundle = if candidate.extension().is_some_and(|ext| ext == "app") {
        &candidate
    } else {
        desktop_bundle(&candidate)?
    };
    let input = CString::new(bundle.as_os_str().as_bytes()).ok()?;
    let mut output = [0u8; libc::PATH_MAX as usize];
    // 两个缓冲区在同步调用期间有效，返回值为 1 时才读取以 NUL 结尾的文件系统路径。
    if unsafe { codex_desktop_executable(input.as_ptr(), output.as_mut_ptr().cast(), output.len()) }
        != 1
    {
        return None;
    }
    let name = OsStr::from_bytes(CStr::from_bytes_until_nul(&output).ok()?.to_bytes());
    if Path::new(name).file_name()? != name {
        return None;
    }
    let executable = bundle.join("Contents/MacOS").join(name);
    (candidate == bundle || candidate == executable).then_some(executable)
}

pub async fn check() -> Result<DesktopInstallation> {
    let candidates = match std::env::var_os("CODEX_REMOTE_DESKTOP_EXE") {
        Some(path) => vec![PathBuf::from(path)],
        None => default_candidates().await?,
    };
    check_candidates(candidates).await
}

async fn check_candidates(candidates: Vec<PathBuf>) -> Result<DesktopInstallation> {
    for candidate in candidates {
        #[cfg(target_os = "macos")]
        let Some(candidate) = macos_executable(&candidate) else {
            continue;
        };
        let Ok(executable) = native_file(&candidate).await else {
            continue;
        };
        for path in bundled_binaries(&executable) {
            let Ok(binary) = native_file(&path).await else {
                continue;
            };
            return Ok(DesktopInstallation { executable, binary });
        }
    }
    Err(AppError::internal(
        "未找到完整的 Codex App，请先安装并登录桌面 App。",
    ))
}

/// 先确认是否存在同一安装的桌面实例，再决定是否需要用户确认重启。
/// 身份检查和关闭操作共用完整路径校验，避免把同名 CLI 或其他应用当成 Codex 桌面。
fn assert_desktop_stopped(installation: &DesktopInstallation) -> Result<()> {
    if crate::desktop_process::running(&installation.executable)? {
        return Err(
            AppError::new(409, "Codex App 已经打开，但还没有连接到当前工作台。")
                .with_code(DESKTOP_RESTART_REQUIRED),
        );
    }
    Ok(())
}

/// 正式入口与隔离 GUI 验收共用同一份桥接环境。macOS 正式启动只把指定的桥接
/// 变量转交给 NSWorkspace；隔离验收仍可给 Command 追加独立的 Electron/CODEX_HOME。
/// 桌面只持有独立桥接副本的路径，主机服务退出后即可替换用户下载的主 EXE。
pub async fn desktop_command(
    installation: &DesktopInstallation,
    exe: &Path,
    directory: &Path,
) -> Result<tokio::process::Command> {
    let runtime = directory
        .parent()
        .ok_or_else(|| AppError::internal("桌面会话目录缺少运行目录。"))?;
    let adapter = crate::adapter_snapshot::prepare(exe, runtime).await?;
    // 执行别名只改变 Windows 的激活入口。记录、工作目录、进程识别和内置 CLI
    // 始终使用安装清单中的真实路径，不能把零字节的别名当作桌面二进制文件。
    #[cfg(windows)]
    let program = windows::launch_program(&installation.executable);
    #[cfg(not(windows))]
    let program = &installation.executable;
    let mut command = tokio::process::Command::new(program);
    command
        .current_dir(installation.executable.parent().unwrap())
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(Stdio::null());
    // 仅修改本次子进程环境。移除旧路线和旧包装器变量，保留桌面工具需要的其余环境。
    let replaced = [
        "CODEX_APP_SERVER_WS_URL",
        "CODEX_APP_SERVER_FORCE_CLI",
        "CODEX_APP_SERVER_USE_LOCAL_DAEMON",
        "CODEX_APP_RUNTIME_CLI_PATH",
        "CODEX_REMOTE_ATTACH_FILE",
        "CODEX_CLI_PATH",
        "CODEX_REMOTE_NODE_BINARY",
        "CODEX_REMOTE_DESKTOP_ADAPTER",
        "CODEX_REMOTE_DESKTOP_BINARY",
        "CODEX_REMOTE_DESKTOP_RUNTIME",
        "CODEX_REMOTE_INTERNAL_MODE",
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
        .env("CODEX_CLI_PATH", adapter)
        // 主机口令只供 HTTP 入口使用，不能继承给桌面或模型工具。
        .env_remove("CODEX_REMOTE_PASSWORD")
        // CLI 路径只替换桌面的本地后端入口；不能强制所有 host 使用 CLI。
        // 新版 durable 默认连接云端，FORCE_CLI=1 会把它也改成同目录的适配器，
        // 与 local 争抢启动锁并使 Codex 自身初始化失败。显式移除还可覆盖旧桌面继承的值。
        .env_remove("CODEX_APP_SERVER_FORCE_CLI")
        .env("CODEX_REMOTE_INTERNAL_MODE", "adapter")
        .env("CODEX_REMOTE_DESKTOP_BINARY", &installation.binary)
        .env("CODEX_REMOTE_DESKTOP_RUNTIME", directory);
    #[cfg(windows)]
    command.creation_flags(
        windows_sys::Win32::System::Threading::CREATE_NEW_PROCESS_GROUP
            | windows_sys::Win32::System::Threading::DETACHED_PROCESS,
    );
    #[cfg(target_os = "macos")]
    // 隔离验收直接 spawn 时使用独立进程组；正式桌面的进程生命周期由系统管理。
    command.process_group(0).env_remove("ELECTRON_RUN_AS_NODE");
    Ok(command)
}

/// 内部适配器和桌面保留独立进程组；退出主机窗口不会结束桌面及其后端。
pub async fn prepare(runtime: &Path, exe: &Path) -> Result<AttachedConnection> {
    tokio::fs::create_dir_all(runtime).await?;
    let runtime = tokio::fs::canonicalize(runtime).await?;
    if let Some(connection) = reusable(&runtime).await? {
        return Ok(connection);
    }
    let installation = check().await?;
    assert_desktop_stopped(&installation)?;
    start_desktop(&runtime, exe, &installation).await
}

/// 正常连接先校验构建；仅旧版或无法确认构建的健康桥接提供可选升级。
/// 拒绝升级继续连接，断线恢复仍按原逻辑处理；整个启动最多确认并重启一次。
pub async fn prepare_with_confirmation(
    runtime: &Path,
    exe: &Path,
    confirm: impl FnOnce(RestartPrompt<'_>) -> bool,
) -> Result<AttachedConnection> {
    // 只有故障修复或可选桥接更新得到明确确认后才能执行，普通启动和自动重连只做检查。
    let restart = || restart(runtime, exe);
    match prepare(runtime, exe).await {
        Ok(connection) => {
            let record = read_record(&connection.record_path).await?;
            let reason = match record.adapter_fingerprint {
                Some(fingerprint) if fingerprint == crate::adapter_snapshot::fingerprint() => None,
                Some(_) => Some("检测到旧版桥接仍在运行。重启 Codex App 后，可以启用当前程序附带的新版桥接。"),
                None => Some("当前桥接没有构建信息，暂时无法确认是否为新版。可以重启 Codex App，切换到当前程序附带的桥接。"),
            };
            refresh_adapter(connection, reason, confirm, restart).await
        }
        attempt => recover_connection(attempt, confirm, restart).await,
    }
}

/// 桥接升级是可选操作：默认保留当前任务和健康连接，不把“暂不更新”当成启动失败。
/// 确认后只调用一次现有重启流程，不递归检查，也不自动重放任何任务或审批。
async fn refresh_adapter<T, F: std::future::Future<Output = Result<T>>>(
    connection: T,
    reason: Option<&str>,
    confirm: impl FnOnce(RestartPrompt<'_>) -> bool,
    restart: impl FnOnce() -> F,
) -> Result<T> {
    if let Some(reason) = reason {
        if confirm(RestartPrompt::AdapterUpdate(reason)) {
            return restart().await;
        }
    }
    Ok(connection)
}

/// 将确认与实际操作隔开，便于用内存替身验证拒绝确认和失败重试不会产生进程副作用。
async fn recover_connection<T, F: std::future::Future<Output = Result<T>>>(
    attempt: Result<T>,
    confirm: impl FnOnce(RestartPrompt<'_>) -> bool,
    restart: impl FnOnce() -> F,
) -> Result<T> {
    match attempt {
        Ok(connection) => Ok(connection),
        Err(error) if error.code == DESKTOP_RESTART_REQUIRED => {
            if !confirm(RestartPrompt::Required(&error.message)) {
                return Err(
                    AppError::new(409, "已为你保留当前桌面。准备好后，再启动工作台就好。")
                        .with_code("DESKTOP_RESTART_CANCELLED"),
                );
            }
            restart().await
        }
        Err(error) => Err(error),
    }
}

/// 确认后重新发现当前安装并核验目标；不使用连接文件中的 PID 来结束任何进程。
/// 只有桌面退出后才删除当前指针，历史会话目录保留，随后仍走正常共享启动与握手流程。
async fn restart(runtime: &Path, exe: &Path) -> Result<AttachedConnection> {
    let installation = check().await?;
    crate::desktop_process::stop(&installation.executable).await?;
    reopen(runtime, exe, &installation).await
}

/// 本地与远程都必须确认旧进程已结束，再走相同的指针清理、冷启动与握手。
/// 拆开两个阶段后，手机能区分“正在退出”和“正在启动”，不会重复请求关闭。
pub(crate) async fn reopen(
    runtime: &Path,
    exe: &Path,
    installation: &DesktopInstallation,
) -> Result<AttachedConnection> {
    // 结束进程期间，Microsoft Store 可能已经切换到新的安装目录。
    // 重新解析当前包并只读检查是否已有新实例，不能沿用旧路径或再次请求关闭。
    #[cfg(windows)]
    let refreshed = check().await?;
    #[cfg(windows)]
    let installation = if same_path(&refreshed.executable, &installation.executable) {
        installation
    } else {
        &refreshed
    };
    assert_desktop_stopped(installation)?;
    match tokio::fs::remove_file(runtime.join("desktop-current.json")).await {
        Ok(()) => {}
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => {}
        Err(_) => {
            return Err(AppError::internal(
                "桌面已退出，但连接记录暂时无法更新，请检查运行目录权限后再试。",
            ))
        }
    }
    start_desktop(runtime, exe, installation).await
}

/// 首次启动与确认重启共用相同入口，确保新桌面带上共享后端配置并通过真实握手校验。
pub(crate) async fn start_desktop(
    runtime: &Path,
    exe: &Path,
    installation: &DesktopInstallation,
) -> Result<AttachedConnection> {
    let directory = runtime.join(format!(
        "desktop-session-{}",
        &uuid::Uuid::new_v4().simple().to_string()[..20]
    ));
    tokio::fs::create_dir(&directory).await?;
    if let Err(error) = platform::private_directory(&directory) {
        let _ = tokio::fs::remove_dir(&directory).await;
        return Err(error);
    }
    #[cfg(target_os = "macos")]
    let desktop_pid = {
        let command = desktop_command(installation, exe, &directory).await?;
        macos::launch(installation, &command).await?
    };
    #[cfg(windows)]
    let mut desktop = {
        // 只有需要新开桌面才检查网络。等待后再解析别名并复查桌面，避免用户期间
        // 从开始菜单打开的实例接收第二次激活，也不能把旧实例误认为带桥接的新进程。
        windows_network::wait_for_service().await;
        let mut command = desktop_command(installation, exe, &directory).await?;
        assert_desktop_stopped(installation)?;
        windows::spawn(&mut command, &installation.executable)?
    };
    #[cfg(not(any(windows, target_os = "macos")))]
    let mut desktop = desktop_command(installation, exe, &directory)
        .await?
        .spawn()
        .map_err(|_| AppError::internal("无法启动 Codex App，请检查安装权限。"))?;
    let record_path = directory.join("connection.json");
    let deadline = tokio::time::Instant::now() + Duration::from_secs(45);
    loop {
        // Launch Services 返回的应用不是主机子进程，不能用 waitpid 或持有子进程句柄。
        // PID 仅用于判断提前退出，真正的成功条件仍是本次私有目录中的连接记录和握手。
        #[cfg(target_os = "macos")]
        let exited = !platform::process_exists(desktop_pid);
        #[cfg(not(target_os = "macos"))]
        let exited = desktop.try_wait()?.is_some();
        if exited {
            return Err(AppError::internal(
                "Codex App 在共享连接就绪前退出，请检查桌面安装。",
            ));
        }
        if record_path.exists() {
            let connection = load_attached(&record_path).await?;
            if !same_path(&connection.binary, &installation.binary) {
                return Err(AppError::internal("桌面共享后端与当前安装不一致。"));
            }
            probe(&connection)
                .await
                .map_err(|error| error.with_code(DESKTOP_RESTART_REQUIRED))?;
            storage::write_json(
                &runtime.join("desktop-current.json"),
                &json!({"connectionFile":record_path,"desktopExe":installation.executable}),
            )
            .await?;
            return Ok(connection);
        }
        if tokio::time::Instant::now() >= deadline {
            return Err(AppError::internal("桌面已经打开，但共享连接还没有准备好。")
                .with_code(DESKTOP_RESTART_REQUIRED));
        }
        tokio::time::sleep(Duration::from_millis(100)).await;
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    pub(super) fn fixture_installation(root: &Path) -> DesktopInstallation {
        #[cfg(target_os = "macos")]
        let executable = root.join("Codex.app/Contents/MacOS/Codex");
        #[cfg(not(target_os = "macos"))]
        let executable = root.join("fake-app").join("Codex.exe");
        DesktopInstallation {
            binary: bundled_binaries(&executable).remove(0),
            executable,
        }
    }

    pub(super) async fn native_fixture(path: &Path) {
        tokio::fs::create_dir_all(path.parent().unwrap())
            .await
            .unwrap();
        #[cfg(target_os = "macos")]
        {
            use std::os::unix::fs::PermissionsExt;
            tokio::fs::write(path, b"\xcf\xfa\xed\xfe fixture")
                .await
                .unwrap();
            tokio::fs::set_permissions(path, std::fs::Permissions::from_mode(0o700))
                .await
                .unwrap();
        }
        #[cfg(not(target_os = "macos"))]
        tokio::fs::write(path, b"MZ fixture").await.unwrap();
    }

    #[tokio::test]
    #[cfg(windows)]
    #[ignore = "需本机已安装提供 chatgpt-desktop.exe 的官方 MSIX 包，仅检查正式启动命令"]
    async fn registered_desktop_uses_package_specific_execution_alias() {
        // 必须通过正式的命令构造验证，避免独立检查能找到别名、实际启动却仍直开 EXE。
        let installation = check().await.unwrap();
        let root = tempfile::tempdir().unwrap();
        let exe = root.path().join("test-host.exe");
        native_fixture(&exe).await;
        let command = desktop_command(&installation, &exe, &root.path().join("session"))
            .await
            .unwrap();
        let command = command.as_std();
        let expected = PathBuf::from(std::env::var_os("LOCALAPPDATA").unwrap())
            .join("Microsoft/WindowsApps/OpenAI.Codex_2p2nqsd0c76g0/chatgpt-desktop.exe");
        assert!(
            same_path(Path::new(command.get_program()), &expected),
            "直开安装目录内的 EXE 会丢失 MSIX 包身份"
        );
        assert_eq!(command.get_current_dir(), installation.executable.parent());
        assert!(command.get_args().next().is_none());
        assert!(command
            .get_envs()
            .any(|(key, value)| key == "CODEX_CLI_PATH" && value.is_some()));
    }

    #[tokio::test]
    async fn desktop_startup_preserves_native_durable_routing() {
        // 新版桌面同时管理 local 与 durable。FORCE_CLI 会让云端 durable 也启动
        // 本地适配器，两份 app-server 争用同一 adapter.lock，进而使桌面初始化失败。
        // 回归从真实桌面命令构造处检查：移除继承的强制路由，但保留 local 的入口。
        let root = tempfile::tempdir().unwrap();
        let installation = fixture_installation(root.path());
        let exe = root.path().join("codex-remote");
        native_fixture(&exe).await;
        let runtime = root.path().join("desktop-session-0123456789abcdefabcd");
        let command = desktop_command(&installation, &exe, &runtime)
            .await
            .unwrap();
        let environment: std::collections::HashMap<_, _> = command.as_std().get_envs().collect();
        assert_eq!(
            environment.get(std::ffi::OsStr::new("CODEX_REMOTE_PASSWORD")),
            Some(&None)
        );
        assert_eq!(
            environment.get(std::ffi::OsStr::new("CODEX_APP_SERVER_FORCE_CLI")),
            Some(&None),
            "不能把 durable 云端连接强制改为第二个本地适配器"
        );
        let adapter = environment
            .get(std::ffi::OsStr::new("CODEX_CLI_PATH"))
            .unwrap()
            .unwrap();
        assert_ne!(adapter, exe.as_os_str(), "桌面不能继续占用主 EXE");
        assert_eq!(
            tokio::fs::read(adapter).await.unwrap(),
            tokio::fs::read(&exe).await.unwrap()
        );
        assert_eq!(
            environment.get(std::ffi::OsStr::new("CODEX_REMOTE_DESKTOP_RUNTIME")),
            Some(&Some(runtime.as_os_str()))
        );
    }

    #[tokio::test]
    async fn healthy_connection_and_install_errors_never_request_a_restart() {
        let result = recover_connection(
            Ok(7),
            |_| panic!("正常连接不应询问"),
            || async {
                panic!("正常连接不应重启");
            },
        )
        .await
        .unwrap();
        assert_eq!(result, 7);
        let result = recover_connection::<(), _>(
            Err(AppError::internal("安装未就绪")),
            |_| panic!("安装错误不应询问重启"),
            || async {
                panic!("安装错误不应重启");
            },
        )
        .await;
        assert_eq!(result.unwrap_err().message, "安装未就绪");
    }

    #[tokio::test]
    async fn current_adapter_never_prompts_or_restarts() {
        let result = refresh_adapter(
            7,
            None,
            |_| panic!("相同构建不能提示升级"),
            || async { panic!("相同构建不能重启桌面") },
        )
        .await
        .unwrap();
        assert_eq!(result, 7);
    }

    #[tokio::test]
    async fn declining_adapter_update_keeps_the_healthy_connection() {
        let result = refresh_adapter(
            7,
            Some("旧桥接可更新"),
            |prompt| {
                assert!(matches!(
                    prompt,
                    RestartPrompt::AdapterUpdate("旧桥接可更新")
                ));
                false
            },
            || async { panic!("暂不更新时不能关闭桌面或中断任务") },
        )
        .await
        .unwrap();
        assert_eq!(result, 7);
    }

    #[tokio::test]
    async fn confirming_adapter_update_restarts_once_without_a_second_prompt() {
        use std::cell::Cell;
        // 同时覆盖成功与失败；失败也直接返回，不能再次确认或反复重启桌面。
        for successful in [true, false] {
            let prompts = Cell::new(0);
            let restarts = Cell::new(0);
            let result = refresh_adapter(
                7,
                Some("旧桥接可更新"),
                |_| {
                    prompts.set(prompts.get() + 1);
                    true
                },
                || async {
                    restarts.set(restarts.get() + 1);
                    if successful {
                        Ok(42)
                    } else {
                        Err(AppError::internal("升级重启失败").with_code(DESKTOP_RESTART_REQUIRED))
                    }
                },
            )
            .await;
            assert_eq!((prompts.get(), restarts.get()), (1, 1));
            if successful {
                assert_eq!(result.unwrap(), 42);
            } else {
                assert_eq!(result.unwrap_err().message, "升级重启失败");
            }
        }
    }

    #[tokio::test]
    async fn declining_confirmation_preserves_desktop_without_starting_recovery() {
        let result = recover_connection::<(), _>(
            Err(AppError::new(409, "桌面需要连接").with_code(DESKTOP_RESTART_REQUIRED)),
            |reason| {
                assert!(matches!(reason, RestartPrompt::Required("桌面需要连接")));
                false
            },
            || async {
                panic!("未确认不能关闭或重启桌面");
            },
        )
        .await;
        assert_eq!(result.unwrap_err().code, "DESKTOP_RESTART_CANCELLED");
    }

    #[tokio::test]
    async fn confirming_retries_once_and_returns_the_recovery_result() {
        use std::cell::Cell;
        let prompts = Cell::new(0);
        let restarts = Cell::new(0);
        let result = recover_connection(
            Err(AppError::internal("共享连接失效").with_code(DESKTOP_RESTART_REQUIRED)),
            |_| {
                prompts.set(prompts.get() + 1);
                true
            },
            || async {
                restarts.set(restarts.get() + 1);
                Ok(42)
            },
        )
        .await
        .unwrap();
        assert_eq!(result, 42);
        assert_eq!((prompts.get(), restarts.get()), (1, 1));
        let error = recover_connection::<(), _>(
            Err(AppError::internal("共享连接失效").with_code(DESKTOP_RESTART_REQUIRED)),
            |_| true,
            || async {
                Err(AppError::internal("再次连接失败").with_code(DESKTOP_RESTART_REQUIRED))
            },
        )
        .await
        .unwrap_err();
        assert_eq!(error.message, "再次连接失败");
    }

    #[tokio::test]
    async fn stale_shared_connection_offers_confirmation_without_touching_desktop() {
        // 只创建假安装文件和一次性 TCP 服务，验证真实复用路径的握手失败会进入确认分支。
        let root = tempfile::tempdir().unwrap();
        let runtime = tokio::fs::canonicalize(root.path()).await.unwrap();
        let directory = runtime.join("desktop-session-0123456789abcdefabcd");
        tokio::fs::create_dir(&directory).await.unwrap();
        let installation = fixture_installation(&runtime);
        native_fixture(&installation.binary).await;
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let port = listener.local_addr().unwrap().port();
        let backend = tokio::spawn(async move {
            let _ = listener.accept().await;
        });
        let record = directory.join("connection.json");
        storage::write_json(&record, &json!({
            "url":format!("ws://127.0.0.1:{port}"), "token":"a".repeat(43),
            "binary":installation.binary, "pid":std::process::id(), "enginePid":std::process::id(), "kind":"desktop-shared",
        })).await.unwrap();
        storage::write_json(
            &runtime.join("desktop-current.json"),
            &json!({
                "connectionFile":record, "desktopExe":installation.executable,
            }),
        )
        .await
        .unwrap();
        let error = reusable(&runtime).await.err().unwrap();
        backend.await.unwrap();
        assert_eq!(error.code, DESKTOP_RESTART_REQUIRED);
        assert!(record.exists(), "失败校验不能删除旧连接或历史文件");
    }

    #[cfg(not(target_os = "macos"))]
    #[test]
    fn manifest_uses_registered_app_and_decodes_xml() {
        let xml = r#"<Package><Applications><Application Id="Other" Executable="bad.exe"/><Application Id="App" Executable="app\ChatGPT.exe"/></Applications></Package>"#;
        assert_eq!(
            manifest_executable(xml),
            Some(PathBuf::from(r"app\ChatGPT.exe"))
        );
        assert!(manifest_executable("<broken").is_none());
    }

    #[cfg(target_os = "macos")]
    #[tokio::test]
    async fn macos_checks_bundle_and_executable_for_both_desktop_layouts() {
        let root = tempfile::tempdir().unwrap();
        let root_path = root.path().canonicalize().unwrap();
        for (name, backend) in [
            ("Codex", "Contents/Resources/codex"),
            (
                "ChatGPT",
                "Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex",
            ),
        ] {
            let bundle = root_path.join(format!("测试 {name}.app"));
            let gui = bundle.join("Contents/MacOS").join(name);
            let binary = bundle.join(backend);
            native_fixture(&gui).await;
            native_fixture(&binary).await;
            tokio::fs::write(
                bundle.join("Contents/Info.plist"),
                format!(
                    r#"<?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict>
                <key>CFBundleIdentifier</key><string>com.openai.codex</string>
                <key>CFBundlePackageType</key><string>APPL</string>
                <key>CFBundleExecutable</key><string>{name}</string></dict></plist>"#
                ),
            )
            .await
            .unwrap();
            for input in [&bundle, &gui] {
                let installation = check_candidates(vec![input.clone()]).await.unwrap();
                assert_eq!(installation.executable, gui);
                assert_eq!(installation.binary, binary);
                assert!(is_bundled_binary(&binary));
            }
            let helper = gui.with_file_name("helper");
            native_fixture(&helper).await;
            assert!(check_candidates(vec![helper]).await.is_err());
            // 即使文件名和魔数符合，也不能越过应用包使用外部 CLI。
            tokio::fs::remove_file(&binary).await.unwrap();
            std::os::unix::fs::symlink(&gui, &binary).unwrap();
            assert!(check_candidates(vec![bundle]).await.is_err());
        }
    }

    #[cfg(target_os = "macos")]
    #[tokio::test]
    async fn macos_rejects_unrelated_bundles_scripts_and_non_executable_files() {
        use std::os::unix::fs::PermissionsExt;
        let root = tempfile::tempdir().unwrap();
        let installation = fixture_installation(&root.path().canonicalize().unwrap());
        let bundle = desktop_bundle(&installation.executable).unwrap();
        native_fixture(&installation.executable).await;
        native_fixture(&installation.binary).await;
        tokio::fs::write(
            bundle.join("Contents/Info.plist"),
            r#"<plist version="1.0"><dict>
            <key>CFBundleIdentifier</key><string>com.example.other</string>
            <key>CFBundleExecutable</key><string>Codex</string></dict></plist>"#,
        )
        .await
        .unwrap();
        assert!(check_candidates(vec![bundle.to_owned()]).await.is_err());
        tokio::fs::set_permissions(&installation.binary, std::fs::Permissions::from_mode(0o600))
            .await
            .unwrap();
        assert!(native_file(&installation.binary).await.is_err());
        tokio::fs::write(&installation.executable, b"#!/bin/sh\nexit 0\n")
            .await
            .unwrap();
        assert!(native_file(&installation.executable).await.is_err());
        assert!(!is_bundled_binary(Path::new(
            "/tmp/Contents/Resources/codex"
        )));
        assert!(!same_path(Path::new("/Users/A"), Path::new("/Users/a")));
    }

    #[test]
    fn connection_rejects_remote_urls_tokens_and_external_cli() {
        let root = std::env::temp_dir();
        let mut record = ConnectionRecord {
            url: "ws://127.0.0.1:1234".into(),
            token: "a".repeat(43),
            binary: fixture_installation(&root).binary,
            pid: 1,
            engine_pid: 2,
            kind: "desktop-shared".into(),
            adapter_fingerprint: None,
            predictions: serde_json::Value::Null,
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
        record.binary = root
            .join("npm")
            .join(format!("codex{}", std::env::consts::EXE_SUFFIX));
        assert!(validate_record(&record).is_err());
    }
    #[test]
    fn pointer_rejects_other_directories_and_wrong_shape() {
        let runtime = std::env::temp_dir().join("project").join(".runtime");
        let root = runtime.as_path();
        assert!(valid_pointer(
            root,
            &root
                .join("desktop-session-0123456789abcdefabcd")
                .join("connection.json")
        ));
        assert!(!valid_pointer(
            root,
            &std::env::temp_dir()
                .join("other")
                .join("desktop-session-0123456789abcdefabcd")
                .join("connection.json")
        ));
        assert!(!valid_pointer(root, &root.join("connection.json")));
    }
}
