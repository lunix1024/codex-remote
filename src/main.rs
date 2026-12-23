// 发布和开发产物双击都不创建命令框；内部适配器仍使用父进程传入的协议管道。
#![cfg_attr(windows, windows_subsystem = "windows")]

#[cfg(any(windows, target_os = "macos", test))]
mod host_links;
#[cfg(target_os = "macos")]
mod host_macos;
#[cfg(any(windows, target_os = "macos", test))]
mod host_settings;
#[cfg(windows)]
mod host_window;

use codex_remote::{
    adapter, desktop,
    error::{AppError, Result},
    platform, server,
};
use std::{
    ffi::OsString,
    io,
    net::TcpListener,
    path::{Path, PathBuf},
};

/// 桌面桥接会用同一份可执行文件转发原生参数，必须先于窗口入口识别。
/// 主机只接受常规打开和系统登录时的托盘启动。旧快捷方式携带参数时直接退出，
/// 避免忽略原来的地址或口令限制后意外开启服务。
#[derive(Debug, PartialEq, Eq)]
enum Entry {
    Adapter,
    Window { tray: bool },
    Invalid,
}

fn entry(executable: Option<&Path>, internal: Option<&str>, args: &[OsString]) -> Entry {
    if adapter::is_entry(executable, internal) {
        return Entry::Adapter;
    }
    if internal.is_some() {
        return Entry::Invalid;
    }
    match args {
        [] => Entry::Window { tray: false },
        [flag] if flag == "--tray" => Entry::Window { tray: true },
        _ => Entry::Invalid,
    }
}

/// 新版始终使用当前用户的应用数据目录，避免升级替换程序时丢失设置，
/// 也避免因工作目录、快捷方式起始位置变化而把口令写进其他项目。
#[cfg(any(windows, target_os = "macos"))]
fn user_directory() -> Result<PathBuf> {
    let home = std::env::home_dir().filter(|path| path.is_absolute());
    #[cfg(windows)]
    let base = std::env::var_os("APPDATA")
        .map(PathBuf::from)
        .filter(|path| path.is_absolute())
        .or_else(|| home.map(|path| path.join("AppData/Roaming")));
    #[cfg(target_os = "macos")]
    let base = home.map(|path| path.join("Library/Application Support"));
    base.map(|path| path.join("Codex Remote"))
        .ok_or_else(|| AppError::internal("无法获取当前用户的应用数据目录。"))
}

/// 旧开发版从项目根目录读取设置。已发布版本在 Windows 使用程序所在目录，
/// macOS 使用 Application Support，不能把签名包内的资源当成用户数据。
#[cfg(any(windows, target_os = "macos", test))]
fn previous_directory(exe: &Path, user: &Path) -> PathBuf {
    let directory = exe.parent().unwrap_or(user);
    if directory.ends_with("debug") || directory.ends_with("release") {
        if let Some(project) = directory.parent().and_then(Path::parent) {
            if project.join("Cargo.toml").is_file() {
                return project.to_path_buf();
            }
        }
    }
    if cfg!(target_os = "macos") {
        user.to_path_buf()
    } else {
        directory.to_path_buf()
    }
}

/// 运行目录包含正在使用的进程锁、桌面连接记录、附件绝对路径等，不能随设置直接搬家。
/// 仅识别旧版真实运行数据，单独的地址偏好不应让新主机继续向安装目录写入。
#[cfg(any(windows, target_os = "macos", test))]
fn runtime_directory(user: &Path, previous: &Path) -> PathBuf {
    let old = previous.join(".runtime");
    if [
        "server.lock",
        "desktop-current.json",
        "access.txt",
        "operations.json",
        "uploads",
    ]
    .iter()
    .any(|name| old.join(name).exists())
    {
        old
    } else {
        user.join(".runtime")
    }
}

#[cfg(any(windows, target_os = "macos"))]
enum InitialState {
    Start,
    Stopped,
    Error(String),
}

#[cfg(any(windows, target_os = "macos"))]
fn open_window(tray: bool) -> Result<()> {
    let directory = user_directory()?;
    let previous = previous_directory(&std::env::current_exe()?, &directory);
    let initial = match host_settings::initialize(&directory, &previous) {
        Ok((_, true)) => InitialState::Start,
        Ok((_, false)) => InitialState::Stopped,
        Err(error) => InitialState::Error(error.message),
    };
    // 登录时发生迁移错误或需要手动确认时，不能把提示藏在托盘里。
    let tray = tray && matches!(initial, InitialState::Start);
    #[cfg(windows)]
    host_window::run(directory, tray, initial)?;
    #[cfg(target_os = "macos")]
    host_macos::run(directory, tray, initial);
    Ok(())
}

/// 两端原生窗口都通过回调展示连接信息、请求确认及停止服务。
#[cfg(any(windows, target_os = "macos"))]
struct HostUi {
    ready: Box<dyn FnOnce(Vec<String>, codex_remote::uploads::UploadManager) + Send>,
    confirm: Box<dyn Fn(desktop::RestartPrompt<'_>) -> bool + Send>,
    /// 只有 Windows 托盘驻留需要此进度通知。取消仍使用当前服务的停止信号。
    #[cfg(windows)]
    exit_wait: Box<dyn Fn(bool) + Send + Sync>,
    /// 登录状态与本地连接独立。界面只接收固定提示，不转交账号信息或上游错误正文。
    notice: Box<dyn Fn(&'static str) + Send + Sync>,
    shutdown: tokio::sync::watch::Receiver<bool>,
}

#[cfg(any(windows, target_os = "macos"))]
fn run_host_worker(directory: &Path, ui: HostUi, endpoint: impl FnOnce(String, u16)) -> Result<()> {
    let exe = std::env::current_exe()?;
    let previous = previous_directory(&exe, directory);
    // 每次重启都读取已落盘的值。导入失败时，直接重试也不能绕过检查启动默认服务。
    let (values, _) = host_settings::initialize(directory, &previous)
        .map_err(|error| AppError::new(400, error.message))?;
    let runtime = std::env::var_os("CODEX_REMOTE_RUNTIME_DIR")
        .map(PathBuf::from)
        .unwrap_or_else(|| runtime_directory(directory, &previous));
    endpoint(values.host.clone(), values.port);
    let executor = tokio::runtime::Runtime::new()?;
    let result = executor.block_on(launch(values, runtime, &exe, ui));
    executor.shutdown_timeout(std::time::Duration::from_secs(2));
    result
}

/// watch 会保留停止状态，避免服务尚在初始化时丢掉一次性的退出请求。
async fn wait_for_stop(receiver: &mut tokio::sync::watch::Receiver<bool>) {
    while !*receiver.borrow_and_update() {
        if receiver.changed().await.is_err() {
            break;
        }
    }
}

#[cfg(any(windows, target_os = "macos"))]
async fn launch(
    values: host_settings::Values,
    runtime: PathBuf,
    exe: &Path,
    ui: HostUi,
) -> Result<()> {
    let HostUi {
        ready,
        confirm,
        #[cfg(windows)]
        exit_wait,
        notice,
        mut shutdown,
    } = ui;
    // 保留现有 HTTPS 部署。证书配置不完整时在启动桌面前报错，不降级到 HTTP。
    let tls = match (std::env::var_os("TLS_CERT"), std::env::var_os("TLS_KEY")) {
        (None, None) => None,
        (Some(certificate), Some(key)) => Some((certificate.into(), key.into())),
        _ => {
            return Err(AppError::new(
                400,
                "HTTPS 必须同时配置 TLS_CERT 和 TLS_KEY。",
            ))
        }
    };
    // 新建目录在写入连接信息前即为当前用户私有，不修改已有自定义目录权限。
    let mut builder = tokio::fs::DirBuilder::new();
    builder.recursive(true);
    #[cfg(unix)]
    builder.mode(0o700);
    builder.create(&runtime).await?;
    let runtime = tokio::fs::canonicalize(runtime).await?;
    // 启动锁与监听端口先取得，再发现/打开桌面；失败时不留下多余桌面实例。
    let _lock = platform::startup_lock(&runtime)?;
    let listener = bind_listener(&values.host, values.port)?;
    if *shutdown.borrow() {
        return Ok(());
    }
    let desktop_runtime = runtime.clone();
    let exe = exe.to_path_buf();
    let preparation = async move {
        // 已开启远程修复时，不让无人值守的本地确认阻塞手机。拒绝仅表示本轮
        // 不重启；后续必须由客户端基于新诊断明确确认。可选升级保留本机流程。
        let prompt = move |reason: desktop::RestartPrompt<'_>| {
            if matches!(reason, desktop::RestartPrompt::Required(_))
                && codex_remote::recovery_enabled()
            {
                return false;
            }
            // 原生确认使用同步通道。让 Tokio 在单核主机也能继续处理登录及停止请求。
            tokio::task::block_in_place(|| confirm(reason))
        };
        #[cfg(windows)]
        return desktop::prepare_with_exit_wait(
            &desktop_runtime,
            &exe,
            prompt,
            Some(exit_wait.as_ref()),
        )
        .await;
        #[cfg(target_os = "macos")]
        return desktop::prepare_with_confirmation(&desktop_runtime, &exe, prompt).await;
    };
    server::run_managed(
        server::Config {
            runtime,
            tls,
            password: values.password,
        },
        preparation,
        listener,
        async move { wait_for_stop(&mut shutdown).await },
        move |links, rpc, uploads| {
            ready(links, uploads);
            tokio::spawn(async move {
                // 只在连接状态改变时更新提示。桌面掉线不清除登录链接，恢复后
                // 重新检查账号，不能把上一轮的登录提示带到新的桌面实例。
                let mut events = rpc.subscribe();
                let mut previous = None;
                loop {
                    let epoch = rpc.connected().then(|| rpc.epoch());
                    if previous != Some(epoch) {
                        previous = Some(epoch);
                        if let Some(epoch) = epoch {
                            notice("");
                            if let Some(message) = desktop::account_notice(&rpc).await {
                                if rpc.connected() && rpc.epoch() == epoch { notice(message); }
                            }
                        } else {
                            notice("主机可连接，Codex 桌面离线。请在手机查看诊断，或在电脑检查安装后重新启动服务。");
                        }
                    }
                    if matches!(events.recv().await, Err(tokio::sync::broadcast::error::RecvError::Closed)) {
                        break;
                    }
                }
            });
        },
    )
    .await
}

/// 地址绑定失败时让两端原生窗口都能直达连接配置。错误码不依赖系统语言，
/// 用户看到的说明仍区分端口冲突和其他监听失败，避免引导用户无谓地重启 Codex。
fn bind_listener(host: &str, port: u16) -> Result<TcpListener> {
    TcpListener::bind((host, port)).map_err(|error| {
        let message = match error.kind() {
            io::ErrorKind::AddrInUse => {
                format!("端口 {port} 已被占用，请停止原主机服务或修改端口。")
            }
            // 用户也可能误粘贴含口令的完整链接，不原样输出未校验过的主机字段。
            _ => format!("无法监听端口 {port}，请检查主机地址和端口设置。"),
        };
        AppError::new(409, message).with_code("HOST_BIND_FAILED")
    })
}

fn main() {
    let args: Vec<OsString> = std::env::args_os().skip(1).collect();
    let internal = std::env::var("CODEX_REMOTE_INTERNAL_MODE").ok();
    let executable = std::env::current_exe().ok();
    match entry(executable.as_deref(), internal.as_deref(), &args) {
        Entry::Adapter => {
            // 适配器只通过父进程传入的管道通信，绝不弹主机窗口，也不写入用户设置。
            // 直接按子进程状态退出，避免等待仍在阻塞的标准输入线程。
            let runtime = tokio::runtime::Runtime::new().unwrap_or_else(|_| std::process::exit(1));
            let code = runtime
                .block_on(adapter::run(args))
                .unwrap_or_else(|error| {
                    eprintln!("桌面连接适配失败：{error}");
                    1
                });
            std::process::exit(code);
        }
        Entry::Window { tray } => {
            #[cfg(any(windows, target_os = "macos"))]
            if let Err(error) = open_window(tray) {
                #[cfg(windows)]
                host_window::show_error(&error.to_string());
                #[cfg(target_os = "macos")]
                eprintln!("{error}");
                std::process::exit(1);
            }
            #[cfg(not(any(windows, target_os = "macos")))]
            {
                let _ = tray;
                std::process::exit(1);
            }
        }
        Entry::Invalid => std::process::exit(2),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[tokio::test]
    async fn stop_request_is_retained_before_service_initialization() {
        // 用户在服务尚未准备好时退出，也不能丢掉停止请求或永久等待下一次变化。
        let (sender, mut receiver) = tokio::sync::watch::channel(false);
        sender.send(true).unwrap();
        tokio::time::timeout(
            std::time::Duration::from_millis(100),
            wait_for_stop(&mut receiver),
        )
        .await
        .unwrap();
        let (sender, mut receiver) = tokio::sync::watch::channel(false);
        drop(sender);
        tokio::time::timeout(
            std::time::Duration::from_millis(100),
            wait_for_stop(&mut receiver),
        )
        .await
        .unwrap();
    }

    #[test]
    fn only_window_and_login_startup_are_host_entries() {
        assert_eq!(entry(None, None, &[]), Entry::Window { tray: false });
        assert_eq!(
            entry(None, None, &["--tray".into()]),
            Entry::Window { tray: true }
        );
        for flag in [
            "--console",
            "--help",
            "-h",
            "--check",
            "--no-pause",
            "--port",
            "--host",
            "--password",
            "--web",
            "--open",
            "serve",
            "--unknown",
        ] {
            assert_eq!(entry(None, None, &[flag.into()]), Entry::Invalid);
            assert_eq!(
                entry(None, None, &["--tray".into(), flag.into()]),
                Entry::Invalid
            );
        }
        assert_eq!(entry(None, Some("serve"), &[]), Entry::Invalid);
        assert_eq!(
            entry(
                None,
                Some("adapter"),
                &["app-server".into(), "--help".into()]
            ),
            Entry::Adapter
        );
    }

    #[test]
    fn user_storage_is_separate_from_development_and_old_runtime_paths() {
        let root = tempfile::tempdir().unwrap();
        let user = root.path().join("用户目录");
        let project = root.path().join("project");
        let old_runtime = project.join(".runtime");
        std::fs::create_dir_all(&old_runtime).unwrap();
        std::fs::write(project.join("Cargo.toml"), b"").unwrap();
        let exe = project.join("target/debug/codex-remote");
        assert_eq!(previous_directory(&exe, &user), project);
        assert_eq!(runtime_directory(&user, &project), user.join(".runtime"));
        std::fs::write(old_runtime.join("server.lock"), b"test").unwrap();
        assert_eq!(runtime_directory(&user, &project), old_runtime);
        let standalone = root.path().join("release-dir/codex-remote");
        assert_eq!(
            previous_directory(&standalone, &user),
            if cfg!(target_os = "macos") {
                user
            } else {
                root.path().join("release-dir")
            }
        );
    }

    #[test]
    fn occupied_port_selects_the_connection_settings_recovery_path() {
        let occupied = TcpListener::bind(("127.0.0.1", 0)).unwrap();
        let port = occupied.local_addr().unwrap().port();
        let error = bind_listener("127.0.0.1", port).unwrap_err();
        assert_eq!(error.status, 409);
        assert_eq!(error.code, "HOST_BIND_FAILED");
        assert!(error.message.contains(&port.to_string()));
    }
}
