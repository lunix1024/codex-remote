//! 桌面把同一份 Rust 程序作为内置 Codex 的启动入口。本模块保留原参数和工具环境，
//! 只把普通 app-server 常驻调用转为带鉴权的回环 WebSocket，再透明转发桌面 JSONL。
//! 不生成 initialize、不改请求编号、不在断线后重放任何请求。仅把已返回的输入预测
//! 按会话和轮次单独交给主机，不改写桌面收到的原始消息。

use crate::adapter_prediction::PredictionTracker;
use crate::error::{AppError, Result};
use crate::prediction::Publisher;
use crate::{platform, storage};
use base64::{engine::general_purpose::URL_SAFE_NO_PAD, Engine};
use futures_util::{SinkExt, StreamExt};
use rand::RngCore;
use serde_json::{json, Value};
use std::ffi::{OsStr, OsString};
use std::path::{Path, PathBuf};
use std::process::Stdio;
use std::time::Duration;
use tokio::io::{
    AsyncBufRead, AsyncBufReadExt, AsyncRead, AsyncReadExt, AsyncWrite, AsyncWriteExt, BufReader,
};
use tokio_tungstenite::tungstenite::{
    client::IntoClientRequest, protocol::WebSocketConfig, Message,
};

const MESSAGE_LIMIT: usize = 32 * 1024 * 1024;
const LOG_LIMIT: usize = 64 * 1024;

/// 正式桥接副本在任何工具环境下都属于 CLI；旧启动器仍可用内部模式变量进入。
/// 必须在主机配置、帮助参数和 GUI 初始化之前调用，避免辅助调用占用窗口单实例锁。
pub fn is_entry(executable: Option<&Path>, internal_mode: Option<&str>) -> bool {
    #[cfg(target_os = "macos")]
    if internal_mode == Some(platform::backend_group::MODE) {
        return true;
    }
    internal_mode == Some("adapter") || executable.is_some_and(crate::adapter_snapshot::is_snapshot)
}

/// 跳过明确带值的参数，避免把配置值中的 app-server 误当子命令。
/// 遇到未知参数、help、版本探测、显式监听或子命令时原样调用桌面自带后端。
pub fn classify_invocation(args: &[OsString]) -> bool {
    let valued = [
        "-c",
        "--config",
        "--enable",
        "--disable",
        "-p",
        "--profile",
        "-C",
        "--cd",
        "--code-mode-host",
        "--startup-client-info",
        "--cloud-skills-snapshot",
    ];
    let mut server = false;
    let mut index = 0;
    while index < args.len() {
        let Some(value) = args[index].to_str() else {
            return false;
        };
        if valued.contains(&value) {
            index += 2;
            if index > args.len() {
                return false;
            }
            continue;
        }
        if valued
            .iter()
            .any(|option| option.starts_with("--") && value.starts_with(&format!("{option}=")))
            || (value.starts_with("-c") && value.len() > 2)
        {
            index += 1;
            continue;
        }
        if !server && value == "app-server" {
            server = true;
            index += 1;
            continue;
        }
        let flags = if server {
            &[
                "--analytics-default-enabled",
                "--startup-sign-out",
                "--strict-config",
            ][..]
        } else {
            &["--no-alt-screen", "--no-daemon"][..]
        };
        if flags.contains(&value) {
            index += 1;
            continue;
        }
        return false;
    }
    server
}

pub fn listening_url(line: &str) -> Option<String> {
    let (_, text) = line.rsplit_once("listening on:")?;
    let candidate = text.trim();
    let parsed = url::Url::parse(candidate).ok()?;
    if parsed.scheme() != "ws"
        || parsed.host_str() != Some("127.0.0.1")
        || parsed.port().is_none()
        || parsed.port() == Some(0)
        || !parsed.username().is_empty()
        || parsed.password().is_some()
        || parsed.path() != "/"
        || parsed.query().is_some()
        || parsed.fragment().is_some()
    {
        return None;
    }
    Some(candidate.to_owned())
}

/// 以字节数限制单条 JSONL；fill_buf/consume 不会先为无限长输入分配大块内存。
/// 中文可以跨任意 stdin 分片，只有整行收齐后才检查 UTF-8。调用端再校验 JSON。
async fn next_json_line<R: AsyncBufRead + Unpin>(
    input: &mut R,
    maximum: usize,
) -> Result<Option<String>> {
    loop {
        let mut line = Vec::new();
        loop {
            let available = input.fill_buf().await?;
            if available.is_empty() {
                if line.is_empty() {
                    return Ok(None);
                }
                break;
            }
            let boundary = available.iter().position(|byte| *byte == b'\n');
            let length = boundary.unwrap_or(available.len());
            if line.len() + length > maximum {
                return Err(AppError::internal("桌面协议消息超过大小限制。"));
            }
            line.extend_from_slice(&available[..length]);
            input.consume(length + usize::from(boundary.is_some()));
            if boundary.is_some() {
                break;
            }
        }
        if line.last() == Some(&b'\r') {
            line.pop();
        }
        let text = String::from_utf8(line)
            .map_err(|_| AppError::internal("桌面发出了无效 UTF-8 消息。"))?;
        if text.trim().is_empty() {
            continue;
        }
        return Ok(Some(text));
    }
}

/// 双向串行写形成自然背压：网络堵塞时不继续消费 stdin，桌面 stdout 堵塞时不读取
/// 下一个 WebSocket 帧。只有一个有上限的协议帧在途，不建立无限增长的转发队列。
pub async fn relay_streams<S, R, W>(
    socket: tokio_tungstenite::WebSocketStream<S>,
    input: R,
    output: W,
    maximum: usize,
) -> Result<()>
where
    S: AsyncRead + AsyncWrite + Unpin,
    R: AsyncRead + Unpin,
    W: AsyncWrite + Unpin,
{
    relay_with_predictions(socket, input, output, maximum, None).await
}

/// 仅在成功启用本机预测通道时旁路识别消息。复用原有的 JSON 校验结果，
/// 不重复解析大帧，也不让解析树跨越 await；所有桌面收发仍使用原始字节。
async fn relay_with_predictions<S, R, W>(
    socket: tokio_tungstenite::WebSocketStream<S>,
    input: R,
    mut output: W,
    maximum: usize,
    publisher: Option<&Publisher>,
) -> Result<()>
where
    S: AsyncRead + AsyncWrite + Unpin,
    R: AsyncRead + Unpin,
    W: AsyncWrite + Unpin,
{
    let tracker = PredictionTracker::default();
    let (mut sink, mut stream) = socket.split();
    let sending = async {
        let mut input = BufReader::new(input);
        while let Some(line) = next_json_line(&mut input, maximum).await? {
            {
                let request = serde_json::from_str::<Value>(&line)
                    .map_err(|_| AppError::internal("桌面发出了无效 JSON 消息。"))?;
                if publisher.is_some() {
                    tracker.outgoing(&request);
                }
            }
            sink.send(Message::text(line))
                .await
                .map_err(|_| AppError::internal("桌面协议发送失败，未重放请求。"))?;
        }
        Ok(())
    };
    let receiving = async {
        while let Some(message) = stream.next().await {
            match message.map_err(|_| AppError::internal("桌面与共享实例连接失败。"))? {
                Message::Text(text) => {
                    if text.len() > maximum
                        || text.bytes().any(|byte| byte == b'\n' || byte == b'\r')
                    {
                        return Err(AppError::internal("共享实例返回了无效协议帧。"));
                    }
                    {
                        let response = serde_json::from_str::<Value>(&text)
                            .map_err(|_| AppError::internal("共享实例返回了无效 JSON 消息。"))?;
                        if let Some(publisher) = publisher {
                            if let Some(prediction) = tracker.incoming(&response) {
                                publisher.publish(prediction);
                            }
                        }
                    }
                    output.write_all(text.as_bytes()).await?;
                    output.write_all(b"\n").await?;
                    output.flush().await?;
                }
                Message::Binary(_) => {
                    return Err(AppError::internal("共享实例返回了二进制协议帧。"))
                }
                Message::Close(_) => break,
                _ => {}
            }
        }
        Err(AppError::internal("共享实例连接已关闭，未重放任何请求。"))
    };
    tokio::select! { result = sending => result, result = receiving => result }
}

/// 运行记录只归本次适配器所有。已有锁（即使 PID 已过期）也明确拒绝，避免两个
/// 并发启动者通过“检查后删除”互相清理锁。正常重启使用全新的私有会话目录。
struct AdapterFiles {
    directory: PathBuf,
    token_path: PathBuf,
    pid: u32,
}
impl AdapterFiles {
    async fn acquire(directory: &Path) -> Result<Self> {
        let pid = std::process::id();
        let mut file = tokio::fs::OpenOptions::new()
            .write(true)
            .create_new(true)
            .open(directory.join("adapter.lock"))
            .await
            .map_err(|_| {
                AppError::new(409, "本次桌面已有启动记录，请正常退出桌面后重新统一启动。")
            })?;
        file.write_all(pid.to_string().as_bytes()).await?;
        Ok(Self {
            directory: directory.to_owned(),
            token_path: directory.join(format!("token-{pid}.txt")),
            pid,
        })
    }
}
impl Drop for AdapterFiles {
    fn drop(&mut self) {
        let record = self.directory.join("connection.json");
        if std::fs::read(&record)
            .ok()
            .and_then(|bytes| serde_json::from_slice::<Value>(&bytes).ok())
            .is_some_and(|value| value["pid"].as_u64() == Some(u64::from(self.pid)))
        {
            let _ = std::fs::remove_file(record);
        }
        let _ = std::fs::remove_file(&self.token_path);
        let _ = std::fs::remove_file(self.directory.join("adapter.lock"));
    }
}

fn clear_routing(command: &mut tokio::process::Command, binary: &Path) {
    for (key, _) in std::env::vars_os() {
        if ["CODEX_CLI_PATH", "CODEX_REMOTE_INTERNAL_MODE"]
            .iter()
            .any(|expected| key.to_string_lossy().eq_ignore_ascii_case(expected))
        {
            command.env_remove(key);
        }
    }
    command.env("CODEX_APP_RUNTIME_CLI_PATH", binary);
}

/// 完整行才脱敏并输出，避免 token 跨 read 分片时泄漏。超长整行一直丢弃到换行，
/// 不截取可能落在令牌中间的尾部。监听地址只认本次后端的标准监听公告。
async fn relay_logs<R: AsyncRead + Unpin>(
    mut input: R,
    token: String,
    sender: tokio::sync::oneshot::Sender<String>,
) {
    let mut sender = Some(sender);
    let mut chunk = [0u8; 4096];
    let mut line = Vec::new();
    let mut dropping = false;
    let mut stderr = tokio::io::stderr();
    loop {
        let size = match input.read(&mut chunk).await {
            Ok(value) => value,
            Err(_) => return,
        };
        if size == 0 {
            if !line.is_empty() && !dropping {
                let safe = String::from_utf8_lossy(&line).replace(&token, "<已隐藏>");
                let _ = stderr.write_all(safe.as_bytes()).await;
            }
            break;
        }
        for byte in &chunk[..size] {
            if *byte == b'\n' {
                if !dropping {
                    let safe = String::from_utf8_lossy(&line).replace(&token, "<已隐藏>");
                    if let Some(url) = listening_url(&safe) {
                        if let Some(channel) = sender.take() {
                            let _ = channel.send(url);
                        }
                    }
                    if stderr.write_all(safe.as_bytes()).await.is_err()
                        || stderr.write_all(b"\n").await.is_err()
                    {
                        return;
                    }
                }
                line.clear();
                dropping = false;
            } else if !dropping {
                if line.len() == LOG_LIMIT {
                    line.clear();
                    dropping = true;
                    let _ = stderr
                        .write_all("[桌面后端日志过长，已省略]\n".as_bytes())
                        .await;
                } else {
                    line.push(*byte);
                }
            }
        }
    }
}

pub async fn run(args: Vec<OsString>) -> Result<i32> {
    #[cfg(target_os = "macos")]
    if std::env::var("CODEX_REMOTE_INTERNAL_MODE").as_deref() == Ok(platform::backend_group::MODE) {
        return platform::backend_group::watch();
    }
    let configured_binary = std::env::var_os("CODEX_REMOTE_DESKTOP_BINARY").map(PathBuf::from);
    // 只有桌面启动器同时传入后端和运行目录时，普通 app-server 调用才建立共享连接。
    // 工具环境可能过滤其中任意一项；上下文不完整时保留原生 stdio 行为，绝不猜测或
    // 复用其他桌面会话目录，避免辅助进程争抢共享锁、覆盖连接记录。
    let directory = std::env::var_os("CODEX_REMOTE_DESKTOP_RUNTIME")
        .map(PathBuf::from)
        .filter(|_| configured_binary.is_some() && classify_invocation(&args));
    let binary = match configured_binary {
        Some(binary) => binary,
        // 发现安装只读取包信息和校验程序文件，不启动 GUI、不建立连接，也不重启桌面。
        // 不搜索 PATH/npm 中的其他 CLI；显式提供但无效的路径仍在下面报错，不悄悄替换。
        None => crate::desktop::check().await?.binary,
    };
    #[cfg(target_os = "macos")]
    let binary = crate::desktop::native_file(&binary)
        .await
        .map_err(|_| AppError::internal("后端必须来自 Codex App 的 Resources 目录。"))?;
    if !crate::desktop::is_bundled_binary(&binary) || !binary.is_file() {
        return Err(AppError::internal(
            "后端必须来自 Codex App 的 resources 目录。",
        ));
    }
    // Windows 先加入 Job，再创建任何后端；强制结束适配器时普通后代也由内核清理。
    #[cfg(not(target_os = "macos"))]
    platform::install_owned_job()?;
    let Some(directory) = directory else {
        let mut child = tokio::process::Command::new(&binary);
        child
            .args(args)
            .stdin(Stdio::inherit())
            .stdout(Stdio::inherit())
            .stderr(Stdio::inherit())
            .kill_on_drop(true);
        clear_routing(&mut child, &binary);
        #[cfg(target_os = "macos")]
        {
            // 辅助调用无需驻留转发进程，保留桌面传入的管道、信号和退出状态。
            use std::os::unix::process::CommandExt;
            let _ = child.as_std_mut().exec();
            return Err(AppError::internal("无法启动桌面自带后端。"));
        }
        #[cfg(windows)]
        child.creation_flags(windows_sys::Win32::System::Threading::CREATE_NO_WINDOW);
        #[cfg(not(target_os = "macos"))]
        return Ok(child
            .spawn()
            .map_err(|_| AppError::internal("无法启动桌面自带后端。"))?
            .wait()
            .await?
            .code()
            .unwrap_or(1));
    };
    if !directory.is_absolute() || !directory.is_dir() {
        return Err(AppError::internal("本次桌面运行目录无效。"));
    }
    #[cfg(target_os = "macos")]
    let (mut terminate, mut hangup) = {
        use tokio::signal::unix::{signal, SignalKind};
        (
            signal(SignalKind::terminate())?,
            signal(SignalKind::hangup())?,
        )
    };
    // 记录运行中的桥接自身构建，而不是读取后来可能被替换的主 EXE。
    // 主机重启后据此判断是否需要提示升级，现有协议消息和请求编号均不受影响。
    let adapter_fingerprint = crate::adapter_snapshot::fingerprint();
    let files = AdapterFiles::acquire(&directory).await?;
    let record_path = directory.join("connection.json");
    if record_path.exists() {
        return Err(AppError::new(409, "本次桌面已有连接记录，拒绝覆盖。"));
    }
    let mut random = [0u8; 32];
    rand::thread_rng().fill_bytes(&mut random);
    let token = URL_SAFE_NO_PAD.encode(random);
    let mut options = tokio::fs::OpenOptions::new();
    options.write(true).create_new(true);
    #[cfg(unix)]
    options.mode(0o600);
    let mut token_file = options.open(&files.token_path).await?;
    token_file
        .write_all(format!("{token}\n").as_bytes())
        .await?;
    token_file.flush().await?;
    drop(token_file);
    let mut command = tokio::process::Command::new(&binary);
    command
        .args(args)
        .args([
            OsStr::new("--listen"),
            OsStr::new("ws://127.0.0.1:0"),
            OsStr::new("--ws-auth"),
            OsStr::new("capability-token"),
            OsStr::new("--ws-token-file"),
        ])
        .arg(&files.token_path)
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(Stdio::piped())
        .kill_on_drop(true);
    clear_routing(&mut command, &binary);
    #[cfg(target_os = "macos")]
    let mut guard = tokio::time::timeout(
        Duration::from_secs(5),
        platform::backend_group::prepare(&mut command),
    )
    .await
    .map_err(|_| AppError::internal("创建桌面后端进程组超时。"))??;
    #[cfg(windows)]
    command.creation_flags(windows_sys::Win32::System::Threading::CREATE_NO_WINDOW);
    let mut child = command
        .spawn()
        .map_err(|_| AppError::internal("无法启动桌面共享执行实例。"))?;
    let engine_pid = child
        .id()
        .ok_or_else(|| AppError::internal("无法确认桌面后端进程。"))?;
    let (url_sender, url_receiver) = tokio::sync::oneshot::channel();
    let log_task = tokio::spawn(relay_logs(
        child.stderr.take().unwrap(),
        token.clone(),
        url_sender,
    ));
    let work = async {
        let endpoint = tokio::select! {
            result = tokio::time::timeout(Duration::from_secs(20), url_receiver) => result.map_err(|_| AppError::internal("等待桌面共享执行实例监听超时。"))?.map_err(|_| AppError::internal("桌面共享执行实例没有发布监听地址。"))?,
            _ = child.wait() => return Err(AppError::internal("桌面共享执行实例在就绪前退出。")),
        };
        let mut request = endpoint
            .clone()
            .into_client_request()
            .map_err(|_| AppError::internal("桌面后端监听地址无效。"))?;
        request.headers_mut().insert(
            "Authorization",
            format!("Bearer {token}")
                .parse()
                .map_err(|_| AppError::internal("桌面认证信息无效。"))?,
        );
        let mut config = WebSocketConfig::default();
        config.max_message_size = Some(MESSAGE_LIMIT);
        config.max_frame_size = Some(MESSAGE_LIMIT);
        let (socket, _) = tokio::time::timeout(
            Duration::from_secs(10),
            tokio_tungstenite::connect_async_with_config(request, Some(config), false),
        )
        .await
        .map_err(|_| AppError::internal("桌面共享连接超时。"))?
        .map_err(|_| AppError::internal("桌面共享连接失败。"))?;
        // 预测通道仅作附加功能，即使创建失败也要继续发布 WS 连接并服务桌面。
        let publisher = Publisher::start().await;
        let record = json!({
            "url":endpoint, "token":token, "binary":binary, "pid":std::process::id(),
            "enginePid":engine_pid, "kind":"desktop-shared", "implementation":"rust",
            "adapterFingerprint":adapter_fingerprint,
            "predictions":publisher.as_ref().map(Publisher::endpoint),
        });
        // WS 就绪后才原子发布连接记录；另一端不能读到尚未启动完成的后端。
        storage::write_json(&record_path, &record).await?;
        tokio::select! {
            result = relay_with_predictions(socket, tokio::io::stdin(), tokio::io::stdout(), MESSAGE_LIMIT, publisher.as_ref()) => result,
            _ = tokio::signal::ctrl_c() => Ok(()),
            _ = child.wait() => Err(AppError::internal("桌面共享执行实例已退出。")),
        }
    };
    #[cfg(target_os = "macos")]
    let work = tokio::select! {
        result = work => result,
        _ = terminate.recv() => Ok(()),
        _ = hangup.recv() => Ok(()),
    };
    #[cfg(not(target_os = "macos"))]
    let work = work.await;
    // 只结束本适配器实际创建的后端；从不搜索其他 Codex 进程或按名字清理。
    let _ = child.start_kill();
    let _ = tokio::time::timeout(Duration::from_secs(3), child.wait()).await;
    // wait 先关闭监护管道写端，回收同组的普通后代。桌面自身不在这个组内。
    #[cfg(target_os = "macos")]
    let _ = tokio::time::timeout(Duration::from_secs(3), guard.wait()).await;
    log_task.abort();
    let _ = log_task.await;
    drop(files);
    work.map(|_| 0)
}

#[cfg(test)]
mod tests {
    use super::*;
    fn args(values: &[&str]) -> Vec<OsString> {
        values.iter().map(OsString::from).collect()
    }
    #[test]
    fn cached_entry_does_not_depend_on_private_environment() {
        use std::env::consts::EXE_SUFFIX;
        // 模式变量缺失或被覆盖时，正式缓存副本仍必须走 CLI；普通主机保持原有入口。
        let name = format!("codex-remote-adapter-{}{EXE_SUFFIX}", "ab01".repeat(16));
        assert!(is_entry(Some(Path::new(&name)), None));
        assert!(is_entry(
            Some(Path::new(&name.to_uppercase())),
            Some("other")
        ));
        assert!(is_entry(
            Some(Path::new("codex-remote.exe")),
            Some("adapter")
        ));
        assert!(is_entry(None, Some("adapter")));
        for name in [
            "codex-remote.exe".to_owned(),
            "codex-remote-adapter.exe".to_owned(),
            format!("codex-remote-adapter-{}{EXE_SUFFIX}", "a".repeat(63)),
            format!("codex-remote-adapter-{}{EXE_SUFFIX}", "g".repeat(64)),
            format!("codex-remote-adapter-{}{EXE_SUFFIX}.bak", "a".repeat(64)),
        ] {
            assert!(
                !is_entry(Some(Path::new(&name)), None),
                "误判普通入口：{name}"
            );
        }
        assert!(!is_entry(None, None));
    }

    #[test]
    fn classify_only_plain_server_invocations() {
        for input in [
            vec!["app-server"],
            vec!["-c", "some=app-server", "app-server"],
            vec!["--no-daemon", "app-server", "--strict-config"],
        ] {
            assert!(classify_invocation(&args(&input)));
        }
        for input in [
            vec!["--version"],
            vec!["-c", "app-server"],
            vec!["app-server", "--help"],
            vec!["app-server", "--print-startup-config"],
            vec!["app-server", "proxy"],
            vec!["app-server", "--listen", "stdio://"],
            vec!["--unknown", "app-server"],
        ] {
            assert!(!classify_invocation(&args(&input)));
        }
    }
    #[test]
    fn listener_only_accepts_local_announcements() {
        assert_eq!(
            listening_url(" INFO listening on: ws://127.0.0.1:1234"),
            Some("ws://127.0.0.1:1234".into())
        );
        for value in [
            "ws://127.0.0.1:1234",
            "listening on: ws://evil:1234",
            "listening on: ws://127.0.0.1:0",
            "listening on: ws://127.0.0.1:1234?x=token",
        ] {
            assert!(listening_url(value).is_none());
        }
    }
    #[tokio::test]
    async fn json_lines_preserve_unicode_and_reject_oversize() {
        let (mut writer, reader) = tokio::io::duplex(32);
        let task = tokio::spawn(async move {
            for byte in "{\"text\":\"中文\"}\r\n".as_bytes() {
                writer.write_all(&[*byte]).await.unwrap();
            }
        });
        let mut input = BufReader::new(reader);
        assert_eq!(
            next_json_line(&mut input, 100).await.unwrap().as_deref(),
            Some("{\"text\":\"中文\"}")
        );
        task.await.unwrap();
        assert!(next_json_line(&mut input, 100).await.unwrap().is_none());
        let mut input = BufReader::new(&b"123456789"[..]);
        assert!(next_json_line(&mut input, 4).await.is_err());
    }
    #[tokio::test]
    async fn composer_sample_reaches_host_without_changing_desktop_bytes() {
        use tokio_tungstenite::{tungstenite::protocol::Role, WebSocketStream};
        let publisher = Publisher::start().await.unwrap();
        let mut predictions = publisher.subscribe_for_test();
        // 让两个模拟端都经过正式收发循环。请求保留非规范空格，能发现重新序列化
        // JSON 导致的改写。响应还含有内部元数据，手机只能拿到建议本身。
        let request = r#"{"id":"thread/sample:abc", "method":"thread/sample","params":{"threadId":"a","expectedTurnId":"t","turnTrigger":"composer_predictions","prompt":"内部提示"}}"#;
        let response = r#"{"id":"thread/sample:abc", "result":{"sourceTurnId":"t","text":"{\"suggestion\":\"补一条测试\",\"confidence_score\":0.92}"}}"#;
        let (client, server) = tokio::io::duplex(4096);
        let client = WebSocketStream::from_raw_socket(client, Role::Client, None).await;
        let mut server = WebSocketStream::from_raw_socket(server, Role::Server, None).await;
        let (mut input, reader) = tokio::io::duplex(4096);
        let (writer, mut output) = tokio::io::duplex(4096);
        input
            .write_all(format!("{request}\n").as_bytes())
            .await
            .unwrap();
        let exchange = async {
            assert_eq!(
                server.next().await.unwrap().unwrap().into_text().unwrap(),
                request
            );
            server.send(Message::text(response)).await.unwrap();
            let mut line = vec![0; response.len() + 1];
            output.read_exact(&mut line).await.unwrap();
            assert_eq!(line, format!("{response}\n").as_bytes());
            let prediction = predictions.recv().await.unwrap();
            assert_eq!(prediction.thread_id, "a");
            assert_eq!(prediction.source_turn_id, "t");
            assert_eq!(prediction.text, "补一条测试");
            assert!(predictions.is_empty());
        };
        tokio::select! {
            result = relay_with_predictions(client, reader, writer, 4096, Some(&publisher)) => panic!("桥接提前结束：{result:?}"),
            result = tokio::time::timeout(Duration::from_secs(3), exchange) => result.unwrap(),
        }
    }
    #[tokio::test]
    async fn websocket_relay_preserves_ids_and_rejects_binary() {
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let endpoint = format!("ws://{}", listener.local_addr().unwrap());
        let server = tokio::spawn(async move {
            let (stream, _) = listener.accept().await.unwrap();
            let mut ws = tokio_tungstenite::accept_async(stream).await.unwrap();
            assert_eq!(
                ws.next().await.unwrap().unwrap().into_text().unwrap(),
                "{\"id\":17,\"method\":\"initialize\"}"
            );
            ws.send(Message::text("{\"id\":17,\"result\":{}}"))
                .await
                .unwrap();
            ws.send(Message::Binary(vec![1, 2].into())).await.unwrap();
        });
        let (client, _) = tokio_tungstenite::connect_async(endpoint).await.unwrap();
        let (mut input, reader) = tokio::io::duplex(1024);
        let (writer, mut output) = tokio::io::duplex(1024);
        input
            .write_all(b"{\"id\":17,\"method\":\"initialize\"}\n")
            .await
            .unwrap();
        let result = relay_streams(client, reader, writer, 1024).await;
        assert!(result.is_err());
        let mut value = String::new();
        output.read_to_string(&mut value).await.unwrap();
        assert_eq!(value, "{\"id\":17,\"result\":{}}\n");
        server.await.unwrap();
    }
}
