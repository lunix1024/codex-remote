//! 从正式生成的桥接副本启动真实子进程，覆盖工具环境过滤掉私有变量的调用链。
//! 所有配置、CODEX_HOME 和连接记录均在临时目录，不访问账号或停止现有桌面。
#![cfg(windows)]

use codex_remote::desktop;
use std::{path::Path, process::Stdio, time::Duration};
use tokio::io::AsyncReadExt;
use tokio::process::{Child, Command};
use windows_sys::Win32::{
    Foundation::{HWND, LPARAM},
    UI::WindowsAndMessaging::{EnumWindows, GetClassNameW, GetWindowThreadProcessId},
};

/// 仅检查给定测试进程的窗口类，不读取其他窗口内容，也不依赖窗口是否可见。
fn owns_host_window(pid: u32) -> bool {
    struct Search {
        pid: u32,
        found: bool,
    }
    unsafe extern "system" fn visit(hwnd: HWND, parameter: LPARAM) -> i32 {
        let search = &mut *(parameter as *mut Search);
        let mut owner = 0;
        GetWindowThreadProcessId(hwnd, &mut owner);
        if owner == search.pid {
            let mut class = [0u16; 256];
            let length = GetClassNameW(hwnd, class.as_mut_ptr(), class.len() as i32);
            let name = String::from_utf16_lossy(&class[..length as usize]);
            if name.starts_with("CodexRemoteHost-") || name == "#32770" {
                search.found = true;
                return 0;
            }
        }
        1
    }
    let mut search = Search { pid, found: false };
    unsafe { EnumWindows(Some(visit), (&mut search as *mut Search) as LPARAM) };
    search.found
}

/// 模拟 Node REPL 只获得 CLI 路径的环境；移除全部私有变量，避免测试继承父进程后误过。
fn tool_command(executable: &Path, home: &Path, args: &[&str]) -> Command {
    let mut command = Command::new(executable);
    for (key, _) in std::env::vars_os() {
        let name = key.to_string_lossy().to_ascii_uppercase();
        if name.starts_with("CODEX_REMOTE_")
            || name == "CODEX_CLI_PATH"
            || name == "CODEX_APP_RUNTIME_CLI_PATH"
        {
            command.env_remove(key);
        }
    }
    command
        .args(args)
        .env("CODEX_HOME", home)
        .current_dir(home)
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .kill_on_drop(true)
        .creation_flags(windows_sys::Win32::System::Threading::CREATE_NO_WINDOW);
    command
}

/// 等待期间持续检查窗口，发现误开 GUI 或超时后先回收自己创建的进程，再报告失败。
async fn probe_without_window(mut child: Child) -> std::process::Output {
    let pid = child.id().unwrap();
    drop(child.stdin.take());
    let mut stdout = child.stdout.take().unwrap();
    let mut stderr = child.stderr.take().unwrap();
    let output = tokio::spawn(async move {
        let mut bytes = Vec::new();
        stdout.read_to_end(&mut bytes).await.unwrap();
        bytes
    });
    let error = tokio::spawn(async move {
        let mut bytes = Vec::new();
        stderr.read_to_end(&mut bytes).await.unwrap();
        bytes
    });
    let result = tokio::time::timeout(Duration::from_secs(10), async {
        loop {
            if owns_host_window(pid) {
                return Err("辅助 CLI 调用误开了 Remote 主机窗口或弹窗");
            }
            tokio::select! {
                status = child.wait() => return Ok(status.unwrap()),
                _ = tokio::time::sleep(Duration::from_millis(10)) => {}
            }
        }
    })
    .await;
    if !matches!(result, Ok(Ok(_))) {
        let _ = child.kill().await;
    }
    let stdout = output.await.unwrap();
    let stderr = error.await.unwrap();
    let status = result
        .expect("辅助 CLI 调用超时，未按原生命令正常退出")
        .expect("辅助 CLI 调用不能创建 Remote 窗口");
    std::process::Output {
        status,
        stdout,
        stderr,
    }
}

#[tokio::test]
#[ignore = "需要已安装的 Windows Codex App 和交互桌面；只运行隔离的辅助 CLI 调用"]
async fn cached_adapter_cli_survives_filtered_tool_environment() {
    let installation = desktop::check().await.unwrap();
    let root = tempfile::tempdir().unwrap();
    let home = root.path().join("home");
    let session = root.path().join("desktop-session-fixture");
    tokio::fs::create_dir(&home).await.unwrap();
    tokio::fs::create_dir(&session).await.unwrap();
    let desktop_command = desktop::desktop_command(
        &installation,
        Path::new(env!("CARGO_BIN_EXE_codex-remote")),
        &session,
    )
    .await
    .unwrap();
    let adapter = desktop_command
        .as_std()
        .get_envs()
        .find_map(|(key, value)| (key == "CODEX_CLI_PATH").then_some(value).flatten())
        .map(std::path::PathBuf::from)
        .unwrap();
    // 桥接不能读取主机配置；即使旁置主机配置损坏，原生 CLI 帮助和版本也必须可用。
    tokio::fs::write(
        adapter.parent().unwrap().join("codex-remote.json"),
        b"invalid host config",
    )
    .await
    .unwrap();
    for args in [
        &["--version"][..],
        &["--help"][..],
        &["app-server", "--help"][..],
        &["--invalid-remote-regression-option"][..],
    ] {
        let native = probe_without_window(
            tool_command(&installation.binary, &home, args)
                .spawn()
                .unwrap(),
        )
        .await;
        let actual =
            probe_without_window(tool_command(&adapter, &home, args).spawn().unwrap()).await;
        assert_eq!(
            actual.status.code(),
            native.status.code(),
            "退出码没有透传：{args:?}"
        );
        assert_eq!(actual.stdout, native.stdout, "标准输出没有透传：{args:?}");
        assert_eq!(actual.stderr, native.stderr, "标准错误没有透传：{args:?}");
    }
    // 显式路径损坏时必须报错，不能借助安装发现掩盖错误配置或执行另一个后端。
    let invalid = probe_without_window(
        tool_command(&adapter, &home, &["--version"])
            .env(
                "CODEX_REMOTE_DESKTOP_BINARY",
                root.path().join("missing.exe"),
            )
            .spawn()
            .unwrap(),
    )
    .await;
    assert!(!invalid.status.success());
    assert!(invalid.stdout.is_empty());
    assert!(String::from_utf8_lossy(&invalid.stderr).contains("后端必须来自 Codex App"));
    assert!(
        !session.join("adapter.lock").exists(),
        "辅助调用不能取得共享启动锁"
    );
    assert!(
        !session.join("connection.json").exists(),
        "辅助调用不能发布共享连接"
    );
}

#[tokio::test]
#[ignore = "需要已安装的 Windows Codex App；仅向空 CODEX_HOME 的原生 stdio 后端发送初始化"]
async fn incomplete_shared_context_preserves_native_app_server_stdio() {
    use tokio::io::{AsyncBufReadExt, AsyncWriteExt, BufReader};
    let installation = desktop::check().await.unwrap();
    let root = tempfile::tempdir().unwrap();
    let home = root.path().join("home");
    let session = root.path().join("desktop-session-fixture");
    tokio::fs::create_dir(&home).await.unwrap();
    tokio::fs::create_dir(&session).await.unwrap();
    let desktop_command = desktop::desktop_command(
        &installation,
        Path::new(env!("CARGO_BIN_EXE_codex-remote")),
        &session,
    )
    .await
    .unwrap();
    let adapter = desktop_command
        .as_std()
        .get_envs()
        .find_map(|(key, value)| (key == "CODEX_CLI_PATH").then_some(value).flatten())
        .map(std::path::PathBuf::from)
        .unwrap();
    // 用已有的连接和锁模拟活动会话；辅助启动不能检查、覆盖或清理这些记录。
    tokio::fs::write(session.join("adapter.lock"), b"fixture-owner")
        .await
        .unwrap();
    tokio::fs::write(session.join("connection.json"), b"fixture-connection")
        .await
        .unwrap();
    for context in ["none", "binary-only", "directory-only"] {
        let mut command = tool_command(&adapter, &home, &["app-server"]);
        if context == "binary-only" {
            command.env("CODEX_REMOTE_DESKTOP_BINARY", &installation.binary);
        } else if context == "directory-only" {
            command.env("CODEX_REMOTE_DESKTOP_RUNTIME", &session);
        }
        let mut child = command.spawn().unwrap();
        let initialized = tokio::time::timeout(Duration::from_secs(10), async {
            let request = serde_json::json!({"id":1,"method":"initialize","params":{
                "clientInfo":{"name":"filtered_tool_regression","version":"0.0.0"}
            }});
            child
                .stdin
                .as_mut()
                .unwrap()
                .write_all(format!("{request}\n").as_bytes())
                .await
                .unwrap();
            let mut line = String::new();
            BufReader::new(child.stdout.as_mut().unwrap())
                .read_line(&mut line)
                .await
                .unwrap();
            serde_json::from_str::<serde_json::Value>(&line)
                .ok()
                .is_some_and(|value| value["id"] == 1 && value.get("result").is_some())
        })
        .await;
        // 无论断言是否成功，先关闭测试管道并回收本次桥接及其子进程。
        drop(child.stdin.take());
        if tokio::time::timeout(Duration::from_secs(5), child.wait())
            .await
            .is_err()
        {
            let _ = child.kill().await;
        }
        assert!(
            initialized.unwrap_or(false),
            "缺少共享上下文时应透传原生 stdio：{context}"
        );
        assert_eq!(
            tokio::fs::read(session.join("adapter.lock")).await.unwrap(),
            b"fixture-owner"
        );
        assert_eq!(
            tokio::fs::read(session.join("connection.json"))
                .await
                .unwrap(),
            b"fixture-connection"
        );
    }
}
