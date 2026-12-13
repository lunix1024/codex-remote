//! 隔离的真实桌面内置后端联调，不复制登录态、不创建会话、不发送模型任务。
//! 通过本项目 Rust exe 进入真实 adapter 模式，再用完整 HTTP 网关接入同一个进程。
use base64::Engine;
use codex_remote::{desktop, platform, server};
use serde_json::{json, Value};
use std::{path::PathBuf, process::Stdio, time::Duration};
use tokio::{
    io::{AsyncBufReadExt, AsyncWriteExt, BufReader},
    process::Command,
    sync::oneshot,
};

#[tokio::main]
async fn main() -> Result<(), Box<dyn std::error::Error>> {
    let root = PathBuf::from(env!("CARGO_MANIFEST_DIR"));
    let runtime_root = root.join("target/verification");
    tokio::fs::create_dir_all(&runtime_root).await?;
    let directory = tempfile::Builder::new()
        .prefix("rust-shared-verify-")
        .tempdir_in(&runtime_root)?;
    platform::private_directory(directory.path())?;
    let session = directory.path().join("session");
    let gateway_runtime = directory.path().join("gateway");
    let home = directory.path().join("home");
    for path in [&session, &gateway_runtime, &home] {
        tokio::fs::create_dir(path).await?;
    }
    let installation = desktop::check().await?;
    let exe = root.join(format!(
        "target/debug/codex-remote{}",
        std::env::consts::EXE_SUFFIX
    ));
    if !exe.is_file() {
        return Err("请先 cargo build 生成 Rust 主程序".into());
    }
    let mut adapter = Command::new(&exe)
        .args(["-c", "features.code_mode_host=true", "app-server"])
        .env("CODEX_REMOTE_INTERNAL_MODE", "adapter")
        .env("CODEX_REMOTE_DESKTOP_BINARY", &installation.binary)
        .env("CODEX_REMOTE_DESKTOP_RUNTIME", &session)
        .env("CODEX_HOME", &home)
        .env_remove("CODEX_APP_TOOLS_PIPE_PATH")
        .env_remove("CODEX_THREAD_ID")
        .env_remove("CODEX_REMOTE_ATTACH_FILE")
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::null())
        .kill_on_drop(true)
        .spawn()?;
    let mut input = adapter.stdin.take().unwrap();
    let mut output = BufReader::new(adapter.stdout.take().unwrap()).lines();
    input.write_all((json!({"id":"verify-init","method":"initialize","params":{"clientInfo":{"name":"rust_desktop_readonly","version":"0.2.0"},"capabilities":{"experimentalApi":true}}}).to_string()+"\n").as_bytes()).await?;
    let initialize: Value = tokio::time::timeout(Duration::from_secs(30), async {
        loop {
            let line = output
                .next_line()
                .await?
                .ok_or_else(|| std::io::Error::from(std::io::ErrorKind::UnexpectedEof))?;
            let value: Value = serde_json::from_str(&line)?;
            if value["id"] == "verify-init" {
                break Ok::<Value, Box<dyn std::error::Error>>(value);
            }
        }
    })
    .await??;
    assert!(initialize.get("error").is_none(), "初始化失败");
    input.write_all(b"{\"method\":\"initialized\"}\n").await?;
    let record_path = session.join("connection.json");
    let record = desktop::load_attached(&record_path).await?;
    let engine_pid = record.engine_pid;
    let adapter_pid = record.owner_pid;
    let listener = std::net::TcpListener::bind("127.0.0.1:0")?;
    let port = listener.local_addr()?.port();
    let (stop, stopped) = oneshot::channel();
    let _lock = platform::startup_lock(&gateway_runtime)?;
    let gateway = tokio::spawn(server::run(
        server::Config {
            runtime: gateway_runtime.clone(),
            host: "127.0.0.1".into(),
            port,
            tls: None,
            web_enabled: false,
            open_browser: false,
            password: None,
        },
        record,
        listener,
        async {
            let _ = stopped.await;
        },
    ));
    let client = reqwest::Client::builder()
        .timeout(Duration::from_secs(15))
        .build()?;
    let base = format!("http://127.0.0.1:{port}");
    tokio::time::timeout(Duration::from_secs(20), async {
        loop {
            if gateway_runtime.join("access.txt").exists() {
                break;
            }
            tokio::time::sleep(Duration::from_millis(20)).await;
        }
    })
    .await?;
    let password = tokio::fs::read_to_string(gateway_runtime.join("access.txt")).await?;
    let login = client
        .post(format!("{base}/api/login"))
        .json(&json!({"password":password.trim()}))
        .send()
        .await?;
    assert_eq!(login.status(), 200);
    let cookie = login.headers()["set-cookie"]
        .to_str()?
        .split(';')
        .next()
        .unwrap()
        .to_string();
    let status: Value = client
        .get(format!("{base}/api/status"))
        .header("cookie", &cookie)
        .send()
        .await?
        .error_for_status()?
        .json()
        .await?;
    assert_eq!(status["connected"], true);
    assert_eq!(status["executionMode"], "desktop-shared");
    for endpoint in ["projects", "threads"] {
        let value: Value = client
            .get(format!("{base}/api/{endpoint}"))
            .header("cookie", &cookie)
            .send()
            .await?
            .error_for_status()?
            .json()
            .await?;
        assert_eq!(
            value["data"].as_array().unwrap().len(),
            0,
            "隔离后端不得读取个人记录"
        );
    }
    // 使用测试自己创建的文件验证真实 App 文件协议，不读取用户附件或发送模型任务。
    // 中文与空格路径经查询参数编码，确保手机拿到的内容来自主机而非浏览器本地磁盘。
    let attachment_dir = directory.path().join("附件验证");
    tokio::fs::create_dir(&attachment_dir).await?;
    let text_path = attachment_dir.join("说明 文件.txt");
    let text_content = "附件读取验证：你好，手机！\n第二行内容。\n";
    tokio::fs::write(&text_path, text_content).await?;
    let image_path = attachment_dir.join("测试 图片.png");
    let image_content = base64::engine::general_purpose::STANDARD.decode(
        "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+a5WQAAAAASUVORK5CYII=",
    )?;
    tokio::fs::write(&image_path, &image_content).await?;
    for (path, expected, mime) in [
        (&text_path, text_content.as_bytes(), "text/plain"),
        (&image_path, image_content.as_slice(), "image/png"),
    ] {
        let response = client
            .get(format!("{base}/api/files"))
            .header("cookie", &cookie)
            .query(&[("path", path.to_string_lossy().as_ref())])
            .send()
            .await?;
        assert_eq!(response.status(), 200, "真实文件协议预览失败");
        assert!(response.headers()["content-type"]
            .to_str()?
            .starts_with(mime));
        assert_eq!(response.bytes().await?.as_ref(), expected);
    }
    // 下载返回原件，预览与下载均需通过同一会话鉴权。
    let download = client
        .get(format!("{base}/api/files"))
        .header("cookie", &cookie)
        .query(&[
            ("path", text_path.to_string_lossy().as_ref()),
            ("download", "1"),
        ])
        .send()
        .await?;
    assert_eq!(download.status(), 200);
    assert!(download.headers()["content-disposition"]
        .to_str()?
        .starts_with("attachment"));
    assert_eq!(download.bytes().await?.as_ref(), text_content.as_bytes());
    let missing = attachment_dir.join("不存在.png");
    assert_eq!(
        client
            .get(format!("{base}/api/files"))
            .header("cookie", &cookie)
            .query(&[("path", missing.to_string_lossy().as_ref())])
            .send()
            .await?
            .status(),
        404
    );
    assert_eq!(
        client
            .get(format!("{base}/.runtime/access.txt"))
            .send()
            .await?
            .status(),
        404
    );
    stop.send(()).unwrap();
    tokio::time::timeout(Duration::from_secs(6), gateway).await???;
    let after = desktop::load_attached(&record_path).await?;
    assert_eq!(after.engine_pid, engine_pid);
    desktop::probe(&after).await?;
    drop(input);
    let exit = tokio::time::timeout(Duration::from_secs(8), adapter.wait()).await??;
    assert!(exit.success());
    tokio::time::timeout(Duration::from_secs(5), async {
        while platform::process_exists(engine_pid) || platform::process_exists(adapter_pid) {
            tokio::time::sleep(Duration::from_millis(30)).await;
        }
    })
    .await?;
    assert!(!record_path.exists());
    drop(_lock);
    directory.close()?;
    let evidence = json!({"implementation":"rust","verifiedAtUnixMs":codex_remote::storage::now_ms(),"modelRequests":0,"createdThreads":0,"existingDesktopTouched":false,"realGuiStarted":false,"bundledRuntime":initialize["result"]["userAgent"],"stdioInitialized":true,"httpAuthenticated":true,"sharedBackend":true,"attachmentRead":{"unicodeTextPreview":true,"imagePreview":true,"originalDownload":true,"missingFile404":true},"backendReadableAfterGatewayExit":true,"eofCleanup":true,"temporaryFilesRemoved":true});
    codex_remote::storage::write_json(
        &root.join(if cfg!(target_os = "macos") {
            "verification/macos-shared-readonly.json"
        } else {
            "verification/rust-shared-readonly.json"
        }),
        &evidence,
    )
    .await?;
    println!("{}", serde_json::to_string_pretty(&evidence)?);
    Ok(())
}
