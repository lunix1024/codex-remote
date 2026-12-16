//! 使用独立 Electron 数据目录和 CODEX_HOME 验证真实桌面 GUI 接入 Rust 适配器。
//! 不复制账号、不创建会话、不发送模型任务；清理只针对本次 spawn 返回的 GUI PID 树。

use codex_remote::{desktop, platform, rpc::Rpc, storage};
use serde_json::{json, Value};
use std::{path::PathBuf, process::Stdio, time::Duration};

#[tokio::main]
async fn main() -> Result<(), Box<dyn std::error::Error>> {
    let root = PathBuf::from(env!("CARGO_MANIFEST_DIR"));
    let runtime_root = root.join("target/verification");
    tokio::fs::create_dir_all(&runtime_root).await?;
    let temporary = tempfile::Builder::new()
        .prefix("rust-desktop-verify-")
        .tempdir_in(&runtime_root)?;
    platform::private_directory(temporary.path())?;
    let home = temporary.path().join("test-home");
    let app_data = temporary.path().join("test-app-data");
    // 桥接缓存位于会话目录的上一级，一并限制在本次测试的临时目录内。
    let session = temporary.path().join("session");
    tokio::fs::create_dir(&session).await?;
    platform::private_directory(&session)?;
    tokio::fs::create_dir(&home).await?;
    tokio::fs::create_dir(&app_data).await?;
    let installation = desktop::check().await?;
    // 验收发布包时使用同一个构建目录下的主程序，避免用旧的 debug 桥接验证新 EXE。
    let profile = if cfg!(debug_assertions) {
        "debug"
    } else {
        "release"
    };
    let exe = root.join(format!(
        "target/{profile}/codex-remote{}",
        std::env::consts::EXE_SUFFIX
    ));
    if !exe.is_file() {
        return Err("请先运行 cargo build，生成 Rust 主程序".into());
    }
    let mut command = desktop::desktop_command(&installation, &exe, &session).await?;
    #[cfg(windows)]
    let uses_alias = command.as_std().get_program() != installation.executable.as_os_str();
    // 本地共享入口应继续生效，但不能强制 durable 等其他 host 也走本地 CLI。
    // 同时检查正式命令的环境清理结果，防止空账号的隔离桌面未启用 durable 时漏掉回归。
    let native_routing = command
        .as_std()
        .get_envs()
        .any(|(key, value)| key == "CODEX_APP_SERVER_FORCE_CLI" && value.is_none());
    if !native_routing {
        return Err("桌面启动命令仍在强制覆盖原生后端路由".into());
    }
    let independent_adapter = command.as_std().get_envs().any(|(key, value)| {
        key == "CODEX_CLI_PATH" && value.is_some_and(|path| path != exe.as_os_str())
    });
    if !independent_adapter {
        return Err("桌面仍在直接使用主 EXE，更新时会继续占用它".into());
    }
    // 同时覆盖 Chromium 最早期参数和 Electron JS 初始化的 userData，防止已有桌面
    // 的单实例机制接收本次启动。两个测试目录均为空，不复制任何登录凭据或会话库。
    command
        .arg(format!("--user-data-dir={}", app_data.display()))
        .env("CODEX_ELECTRON_USER_DATA_PATH", &app_data)
        .env("CODEX_HOME", &home)
        .env_remove("CODEX_APP_TOOLS_PIPE_PATH")
        .env_remove("CODEX_THREAD_ID")
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(Stdio::null());
    let mut gui = command.spawn()?;
    let gui_pid = gui.id().ok_or("无法读取本次测试桌面的 PID")?;
    let mut record = None;
    let mut evidence = json!({"implementation":"rust","checkedAtUnixMs":storage::now_ms(),"isolatedDesktop":true,"modelRequests":0,"createdThreads":0,"existingDesktopStopped":false,"nativeDurableRoutingPreserved":native_routing,"independentAdapterExecutable":independent_adapter});
    let verification: Result<(), Box<dyn std::error::Error>> = async {
        #[cfg(windows)]
        {
            // 必须检查真实返回的 GUI 进程，且在失败时仍进入下方隔离实例清理流程。
            let identified = desktop::windows_package_matches(&gui, &installation.executable);
            evidence["windowsExecutionAlias"] = json!(uses_alias);
            evidence["windowsPackageIdentityMatches"] = json!(identified);
            if uses_alias && !identified {
                return Err("应用执行别名未激活所选 MSIX 包的桌面".into());
            }
        }
        let record_path = session.join("connection.json");
        let started = tokio::time::Instant::now();
        while !record_path.exists() {
            if gui.try_wait()?.is_some() {
                return Err("隔离桌面在共享连接就绪前退出".into());
            }
            if started.elapsed() > Duration::from_secs(45) {
                return Err("等待隔离桌面共享连接超时".into());
            }
            tokio::time::sleep(Duration::from_millis(100)).await;
        }
        let attached = desktop::load_attached(&record_path).await?;
        if attached.binary != installation.binary {
            return Err("隔离桌面后端与桌面内置程序不一致".into());
        }
        let raw: Value = serde_json::from_slice(&tokio::fs::read(&record_path).await?)?;
        if raw["implementation"] != "rust" {
            return Err("隔离桌面未使用 Rust 适配器".into());
        }
        if raw["adapterFingerprint"] != env!("CODEX_REMOTE_ADAPTER_FINGERPRINT") {
            return Err("隔离桌面桥接与当前程序的兼容指纹不一致".into());
        }
        evidence["adapterBuildMatches"] = json!(true);
        let rpc = Rpc::new(attached.url.clone(), attached.token.clone());
        record = Some(attached);
        rpc.connect().await?;
        #[cfg(windows)]
        {
            // 使用空账号复现首次登录提示，随后同一连接必须还能执行普通 RPC。
            // 只记录是否提示，绝不把账号内容或原始返回值保存为测试证据。
            let notice = desktop::account_notice(&rpc).await;
            evidence["loginNoticeOnEmptyHome"] =
                json!(notice.is_some_and(|s| s.contains("尚未登录")));
        }
        let loaded = rpc.call("thread/loaded/list", json!({"limit":10})).await;
        rpc.close();
        if loaded?["data"]
            .as_array()
            .is_none_or(|threads| !threads.is_empty())
        {
            return Err("隔离桌面不应带入个人会话".into());
        }
        evidence["nativeDesktopConnected"] = json!(true);
        evidence["sharedClientInitialized"] = json!(true);
        evidence["loadedThreads"] = json!(0);
        evidence["backendMatchesBundledRuntime"] = json!(true);
        Ok(())
    }
    .await;

    // 此处是隔离测试专用的关闭操作，正式启动器没有按 PID 杀桌面的功能。
    // GUI PID 直接来自本次 spawn，并保持 Child 句柄；绝不枚举后结束其他桌面进程。
    #[cfg(windows)]
    if gui.try_wait()?.is_none() {
        let mut stop = tokio::process::Command::new("taskkill.exe");
        stop.args(["/PID", &gui_pid.to_string(), "/T", "/F"])
            .stdin(Stdio::null())
            .stdout(Stdio::null())
            .stderr(Stdio::null());
        stop.creation_flags(windows_sys::Win32::System::Threading::CREATE_NO_WINDOW);
        let _ = tokio::time::timeout(Duration::from_secs(10), stop.status()).await;
    }
    #[cfg(target_os = "macos")]
    if gui.try_wait()?.is_none() {
        // 只向本例启动且尚未回收的子进程请求退出。子进程退出后适配器收到 EOF。
        unsafe { libc::kill(gui_pid as libc::pid_t, libc::SIGTERM) };
    }
    if tokio::time::timeout(Duration::from_secs(5), gui.wait())
        .await
        .is_err()
    {
        let _ = gui.kill().await;
    }
    let cleanup_ok = if let Some(attached) = &record {
        tokio::time::timeout(Duration::from_secs(6), async {
            while platform::process_exists(attached.owner_pid)
                || platform::process_exists(attached.engine_pid)
            {
                tokio::time::sleep(Duration::from_millis(50)).await;
            }
        })
        .await
        .is_ok()
    } else {
        !platform::process_exists(gui_pid)
    };
    evidence["testDesktopCleanupConfirmed"] = json!(cleanup_ok);
    if let Err(error) = &verification {
        evidence["nativeDesktopConnected"] = json!(false);
        evidence["error"] = json!(error.to_string());
    }
    // 只有本次进程全部退出才移除其临时目录；失败时保留隔离目录用于诊断，不碰其他运行数据。
    if cleanup_ok {
        // tempfile 仅拥有新建的唯一目录，close 前再次验证父目录，防止路径计算回归。
        assert_eq!(temporary.path().parent(), Some(runtime_root.as_path()));
        let directory = temporary.keep();
        let mut removed = false;
        for _ in 0..20 {
            if tokio::fs::remove_dir_all(&directory).await.is_ok() {
                removed = true;
                break;
            }
            tokio::time::sleep(Duration::from_millis(200)).await;
        }
        evidence["temporaryFilesRemoved"] = json!(removed);
    } else {
        let _ = temporary.keep();
        evidence["temporaryFilesRemoved"] = json!(false);
    }
    storage::write_json(
        &root.join(if cfg!(target_os = "macos") {
            "verification/macos-desktop-readonly.json"
        } else {
            "verification/rust-desktop-startup-readonly.json"
        }),
        &evidence,
    )
    .await?;
    println!("{}", serde_json::to_string_pretty(&evidence)?);
    verification?;
    if !cleanup_ok || evidence["temporaryFilesRemoved"] != true {
        return Err("隔离桌面验证完成，但测试进程或临时目录未完全清理".into());
    }
    Ok(())
}
