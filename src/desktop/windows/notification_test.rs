//! 真实 Windows 桌面验收。先构建同一配置的 codex-remote，再显式运行此忽略用例。
//! 在空白目录重放通知激活参数，不创建系统通知、不读取个人消息，也不关闭已有桌面。

use super::{matches_process, prepare_launch};
use crate::{desktop, platform, rpc::Rpc};
use serde_json::json;
use std::{path::Path, process::Stdio, time::Duration};
use tokio::{process::Command, time::sleep};
use windows_sys::Win32::{
    Foundation::{HWND, LPARAM},
    UI::WindowsAndMessaging::{
        EnumWindows, GetWindow, GetWindowLongW, GetWindowThreadProcessId, IsWindowVisible,
        GWL_EXSTYLE, GW_OWNER, WS_EX_TOOLWINDOW,
    },
};

/// 只统计本次启动的进程可见、无父级的普通窗口，不读取窗口文字，不计托盘和工具窗。
fn main_windows(pid: u32) -> usize {
    unsafe extern "system" fn visit(hwnd: HWND, param: LPARAM) -> i32 {
        let (pid, count) = &mut *(param as *mut (u32, usize));
        let mut owner = 0;
        GetWindowThreadProcessId(hwnd, &mut owner);
        if owner == *pid
            && IsWindowVisible(hwnd) != 0
            && GetWindow(hwnd, GW_OWNER).is_null()
            && GetWindowLongW(hwnd, GWL_EXSTYLE) as u32 & WS_EX_TOOLWINDOW == 0
        {
            *count += 1;
        }
        1
    }
    let mut state = (pid, 0usize);
    // EnumWindows 在返回前同步调用回调，state 在整个枚举期间始终有效。
    unsafe { EnumWindows(Some(visit), (&mut state as *mut (u32, usize)) as LPARAM) };
    state.1
}

fn isolate(command: &mut Command, root: &Path) {
    // 早期的 Chromium 目录由待测代码或通知命令指定。这里仅隔离后端和 Electron，
    // 避免把当前会话的配置、工具管道、SQLite 及账号带入测试。
    command
        .env("CODEX_HOME", root.join("home"))
        .env("CODEX_ELECTRON_USER_DATA_PATH", root.join("electron"))
        .env_remove("CODEX_SQLITE_HOME")
        .env_remove("CODEX_APP_TOOLS_PIPE_PATH")
        .env_remove("CODEX_SESSION_ID")
        .env_remove("CODEX_THREAD_ID")
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .kill_on_drop(true);
}

#[tokio::test]
#[ignore = "需要 Windows ChatGPT 商店版及同配置主机 EXE；启动隔离桌面并重放通知点击"]
async fn notification_reuses_window_and_live_rpc() -> Result<(), Box<dyn std::error::Error>> {
    let build = std::env::current_exe()?;
    let host = build
        .parent()
        .unwrap()
        .parent()
        .unwrap()
        .join("codex-remote.exe");
    assert!(host.is_file(), "请先运行 cargo build --locked");
    let installation = desktop::check().await?;
    let tmp = tempfile::Builder::new()
        .prefix("通知 验收-")
        .tempdir_in(Path::new(env!("CARGO_MANIFEST_DIR")).join("target"))?;
    let root = tmp.path();
    platform::private_directory(root)?;
    let session = root.join("session");
    for dir in [&session, &root.join("home"), &root.join("electron")] {
        std::fs::create_dir(dir)?;
    }
    let mut command = desktop::desktop_command(&installation, &host, &session).await?;
    isolate(&mut command, root);
    // 仅把漫游根目录替换成隔离目录。若正式路径没有生成正确参数，必须在启动前失败，
    // 否则可能误激活正在使用的个人桌面。通知侧目录独立按实测系统路径构造。
    assert!(prepare_launch(
        &mut command,
        &installation.executable,
        Some(root)
    ));
    let profile = root.join(r"Codex\web\Codex");
    let argument = format!("--user-data-dir={}", profile.display());
    assert_eq!(
        command.as_std().get_args().collect::<Vec<_>>(),
        [argument.as_str()]
    );
    let mut gui = command.spawn()?;
    assert!(matches_process(&gui, &installation.executable));
    let pid = gui.id().unwrap();
    let file = session.join("connection.json");
    tokio::time::timeout(Duration::from_secs(45), async {
        while !file.exists() || main_windows(pid) == 0 {
            assert!(gui.try_wait().unwrap().is_none(), "隔离桌面提前退出");
            sleep(Duration::from_millis(100)).await;
        }
    })
    .await?;
    assert!(profile.join("lockfile").exists());
    // 避免本地调试时拿旧的主机二进制验证新代码。读取结果只用于比对，不输出令牌。
    let raw: serde_json::Value = serde_json::from_slice(&std::fs::read(&file)?)?;
    assert_eq!(
        raw["adapterFingerprint"],
        crate::adapter_snapshot::fingerprint()
    );
    let attached = desktop::load_attached(&file).await?;
    let rpc = Rpc::new(attached.url.clone(), attached.token.clone());
    rpc.connect().await?;
    let epoch = rpc.epoch();
    // 第一轮先验证初始连接。随后用虚构编号连续激活两次，既检查新进程退出，
    // 也检查旧进程没有另开窗口，且同一条 WebSocket 无需断线重连即可继续读取。
    for round in 0..=2 {
        if round != 0 {
            // 第一次使用通知命令行中的真实程序名，第二次通过已核验的别名保留
            // MSIX 包身份。两次都只带虚构点击和隔离目录，不给新进程提供桥接。
            let program = if round == 1 {
                installation.executable.as_os_str()
            } else {
                command.as_std().get_program()
            };
            let mut click = Command::new(program);
            isolate(&mut click, root);
            click
                .env_remove("CODEX_CLI_PATH")
                .env_remove("CODEX_REMOTE_INTERNAL_MODE")
                .env_remove("CODEX_REMOTE_DESKTOP_BINARY")
                .env_remove("CODEX_REMOTE_DESKTOP_RUNTIME")
                .arg(format!("type=click&tag=100000000000000000{round}"))
                .arg(&argument);
            let status = tokio::time::timeout(Duration::from_secs(10), click.status()).await??;
            assert!(status.success(), "通知激活进程没有正常交接");
            sleep(Duration::from_secs(1)).await;
        }
        let loaded = rpc.call("thread/loaded/list", json!({"limit": 1})).await?;
        assert_eq!(loaded["data"], json!([]));
        assert!(gui.try_wait()?.is_none());
        assert_eq!(main_windows(pid), 1, "通知激活后只能有一个主窗口");
        assert!(rpc.connected() && rpc.epoch() == epoch, "原远程连接已中断");
        let current = desktop::load_attached(&file).await?;
        assert_eq!(current.owner_pid, attached.owner_pid);
        assert_eq!(current.engine_pid, attached.engine_pid);
    }
    rpc.close();
    // 只回收本次持有的进程句柄。确认桥接及内置后端已退出后才释放临时目录。
    gui.kill().await?;
    tokio::time::timeout(Duration::from_secs(10), async {
        while platform::process_exists(attached.owner_pid)
            || platform::process_exists(attached.engine_pid)
        {
            sleep(Duration::from_millis(100)).await;
        }
    })
    .await?;
    Ok(())
}
