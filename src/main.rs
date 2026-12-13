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
    adapter, auth, desktop,
    error::{AppError, Result},
    platform, server,
};
use std::{
    ffi::OsString,
    io::{self, IsTerminal, Write},
    net::TcpListener,
    path::{Path, PathBuf},
};

/// 主机端只有一个用户入口。桌面桥接通过专用缓存名或兼容的子进程环境进入适配器模式，
/// 因而桌面传入的原生 Codex 参数完全保留，不要求桌面认识自定义子命令。
struct Options {
    host: String,
    port: u16,
    check: bool,
    help: bool,
    web: bool,
    open: bool,
    pause: bool,
    password: Option<String>,
}

/// 配置文件与命令行共用启动选项；每个字段可省略，旧版仅包含 password 的文件继续兼容。
/// 每个参数允许一个同名的 _desc 字符串作为说明，读取后丢弃，不参与实际配置合并。
/// 严格拒绝其他拼错的字段、错误类型和 null，避免用户以为配置已生效，实际却使用默认值。
#[derive(Clone, Default, serde::Deserialize)]
#[serde(default, deny_unknown_fields)]
struct FileConfig {
    #[serde(deserialize_with = "provided_value")]
    host: Option<String>,
    #[serde(rename = "host_desc", deserialize_with = "description")]
    _host_desc: (),
    #[serde(deserialize_with = "provided_value")]
    port: Option<u16>,
    #[serde(rename = "port_desc", deserialize_with = "description")]
    _port_desc: (),
    #[serde(deserialize_with = "provided_value")]
    password: Option<String>,
    #[serde(rename = "password_desc", deserialize_with = "description")]
    _password_desc: (),
    #[serde(deserialize_with = "provided_value")]
    web: Option<bool>,
    #[serde(rename = "web_desc", deserialize_with = "description")]
    _web_desc: (),
    #[serde(deserialize_with = "provided_value")]
    open: Option<bool>,
    #[serde(rename = "open_desc", deserialize_with = "description")]
    _open_desc: (),
    #[serde(deserialize_with = "provided_value")]
    pause: Option<bool>,
    #[serde(rename = "pause_desc", deserialize_with = "description")]
    _pause_desc: (),
    #[serde(deserialize_with = "provided_value")]
    check: Option<bool>,
    #[serde(rename = "check_desc", deserialize_with = "description")]
    _check_desc: (),
    #[serde(deserialize_with = "provided_value")]
    help: Option<bool>,
    #[serde(rename = "help_desc", deserialize_with = "description")]
    _help_desc: (),
}

/// 说明只允许文本，验证后立即丢弃；说明中的数字、布尔值或示例口令都不会成为实际参数。
/// 将允许的说明字段显式列在结构体中，保留未知字段和重复字段检查，避免掩盖配置拼写错误。
fn description<'de, D: serde::Deserializer<'de>>(
    deserializer: D,
) -> std::result::Result<(), D::Error> {
    <String as serde::Deserialize>::deserialize(deserializer).map(|_| ())
}

/// 缺失字段由结构体默认值提供 None；已提供的字段必须能反序列化为实际类型。
/// 直接使用 Option 的默认解析会接受 null，这里避免把错误配置悄悄当成“没有配置”。
fn provided_value<'de, D, T>(deserializer: D) -> std::result::Result<Option<T>, D::Error>
where
    D: serde::Deserializer<'de>,
    T: serde::Deserialize<'de>,
{
    T::deserialize(deserializer).map(Some)
}

/// 环境变量先快照，再与配置和参数合并；测试可传入独立值，不修改进程全局环境。
#[derive(Clone, Default)]
struct EnvironmentConfig {
    host: Option<String>,
    port: Option<String>,
    password: Option<String>,
}

/// 配置路径跟随应用目录，不依赖终端或快捷方式的工作目录。
/// 文件不存在时保留原有随机口令行为；文件存在但无法读取或格式错误时明确停止启动。
/// 不拼接底层解析错误，因为其中可能包含用户填写的口令或配置正文。
fn configured_options(directory: &Path) -> Result<FileConfig> {
    let path = directory.join("codex-remote.json");
    let content = match std::fs::read_to_string(&path) {
        Ok(content) => content,
        Err(error) if error.kind() == io::ErrorKind::NotFound => return Ok(FileConfig::default()),
        Err(_) => {
            return Err(AppError::new(
                400,
                "无法读取 codex-remote.json，请检查文件权限及 UTF-8 编码。",
            ));
        }
    };
    // 兼容 Windows 编辑器保存的 UTF-8 BOM；口令字段本身的空格和特殊字符原样保留。
    serde_json::from_str(content.trim_start_matches('\u{feff}')).map_err(|_| {
            AppError::new(
                400,
                "codex-remote.json 格式无效，请参考示例检查字段名称和类型；未使用的字段请省略，不要填写 null。",
            )
        })
}

impl EnvironmentConfig {
    fn current() -> Self {
        Self {
            host: std::env::var("HOST").ok(),
            port: std::env::var("PORT").ok(),
            password: std::env::var("CODEX_REMOTE_PASSWORD").ok(),
        }
    }
}

fn options(args: &[OsString], config: FileConfig) -> Result<Options> {
    options_with_environment(args, config, EnvironmentConfig::current())
}

/// 优先级统一为命令行 > 环境变量 > 配置文件 > 默认值。
/// 端口延后到合并完成再解析，低优先级的无效 PORT 不会阻止正确的 --port 覆盖它。
fn options_with_environment(
    args: &[OsString],
    config: FileConfig,
    environment: EnvironmentConfig,
) -> Result<Options> {
    let mut port = environment
        .port
        .or_else(|| config.port.map(|port| port.to_string()))
        .unwrap_or_else(|| "3210".into());
    let mut result = Options {
        // 默认监听全部 IPv4 网卡，局域网、VPN 和端口转发均可连接；登录仍需访问口令。
        // 保留 HOST / --host，方便有需要时显式指定某张网卡或仅开放本机。
        host: environment
            .host
            .or(config.host)
            .unwrap_or_else(|| "0.0.0.0".into()),
        port: 3210,
        check: config.check.unwrap_or(false),
        help: config.help.unwrap_or(false),
        // 默认仅提供 APP 使用的 HTTP / SSE 接口，不提供网页资源，也不打开浏览器。
        // 网页保留为显式选项，避免启动主机时产生不需要的页面和窗口。
        // open=true 与 --open 相同，省略 web 时同时启用网页；显式矛盾在最终合并后报错。
        web: config.web.unwrap_or(config.open.unwrap_or(false)),
        open: config.open.unwrap_or(false),
        pause: config.pause.unwrap_or(cfg!(windows)),
        password: environment.password.or(config.password),
    };
    let mut index = 0;
    while index < args.len() {
        let value = args[index]
            .to_str()
            .ok_or_else(|| AppError::new(400, "参数编码无效。"))?;
        match value {
            "--check" => result.check = true,
            "--help" | "-h" => result.help = true,
            "--web" => result.web = true,
            "--no-web" => {
                result.web = false;
                result.open = false;
            }
            "--no-open" => result.open = false,
            "--open" => {
                // 兼容原有打开网页参数：显式要求打开浏览器时，同时启用网页入口。
                result.web = true;
                result.open = true;
            }
            "--no-pause" => result.pause = false,
            "--password" => {
                index += 1;
                // 命令行优先于环境变量和配置文件；口令原样接收，保留空格和特殊字符。
                // 不把口令放进错误信息，也不输出整个 Options，避免无意重复展示凭据。
                result.password = Some(
                    args.get(index)
                        .and_then(|value| value.to_str())
                        .filter(|value| !value.starts_with("--"))
                        .ok_or_else(|| {
                            AppError::new(400, "--password 后需要填写固定口令，至少 12 个字符。")
                        })?
                        .to_owned(),
                );
            }
            "--host" | "--port" => {
                index += 1;
                let next = args
                    .get(index)
                    .and_then(|value| value.to_str())
                    .filter(|value| !value.trim().is_empty() && !value.starts_with("--"))
                    .ok_or_else(|| AppError::new(400, format!("{value} 后必须提供一个值。")))?;
                if value == "--host" {
                    result.host = next.into();
                } else {
                    port = next.into();
                }
            }
            _ => {
                return Err(AppError::new(
                    400,
                    "有参数没认出来，请使用 --help 查看可用参数。",
                ))
            }
        }
        index += 1;
    }
    result.port = port.parse().map_err(|_| {
        AppError::new(
            400,
            "端口必须为 1 至 65535 的整数，请检查 --port、PORT 或配置文件。",
        )
    })?;
    if result.port == 0 {
        return Err(AppError::new(400, "端口必须为 1 至 65535。"));
    }
    if result.host.trim().is_empty() {
        return Err(AppError::new(
            400,
            "监听地址不能为空，请检查 --host、HOST 或配置文件。",
        ));
    }
    if result.open && !result.web {
        return Err(AppError::new(
            400,
            "自动打开浏览器需要开启网页，请将 web 设为 true，或将 open 设为 false。",
        ));
    }
    if let Some(password) = &result.password {
        // 先检查配置，再发现或启动桌面；输入错误时不留下多余的桌面实例。
        auth::validate_password(password)?;
    }
    Ok(result)
}

fn application_directory(exe: &Path) -> PathBuf {
    let directory = exe.parent().unwrap_or(Path::new("."));
    // cargo run/build 的开发产物仍使用项目根目录；复制发布后的程序使用它所在目录。
    if ["debug", "release"]
        .iter()
        .any(|name| directory.ends_with(name))
    {
        if let Some(project) = directory.parent().and_then(Path::parent) {
            if project.join("Cargo.toml").is_file() {
                return project.to_path_buf();
            }
        }
    }
    // Finder 可能从只读或随机挂载的路径启动 .app。配置与桥接缓存应跨升级保留，
    // 也不能写入签名包内部。独立分发的 Mac 命令行入口与 .app 共用用户目录。
    #[cfg(target_os = "macos")]
    if let Some(home) = std::env::home_dir().filter(|path| path.is_absolute()) {
        return home.join("Library/Application Support/Codex Remote");
    }
    directory.to_path_buf()
}

async fn launch(options: Options, internal: Option<&str>) -> Result<()> {
    launch_with_ui(options, internal, None).await
}

/// 图形入口和命令行共用完整的主机生命周期；窗口只提供通知、确认和停止信号。
struct HostUi {
    ready: Box<dyn FnOnce(Vec<String>) + Send>,
    confirm: Box<dyn Fn(desktop::RestartPrompt<'_>) -> bool + Send>,
    shutdown: tokio::sync::watch::Receiver<bool>,
}

/// 两个原生窗口共用相同的配置读取、端口通知和后台服务生命周期。
#[cfg(any(windows, target_os = "macos"))]
fn run_host_worker(
    args: &[OsString],
    ui: HostUi,
    endpoint: impl FnOnce(String, u16),
) -> Result<()> {
    let config = configured_options(&application_directory(&std::env::current_exe()?))?;
    let options = options(args, config)?;
    if options.check || options.help {
        return Err(AppError::new(
            400,
            "配置中的 check / help 仅用于诊断，请设为 false 后启动服务。",
        ));
    }
    endpoint(options.host.clone(), options.port);
    let runtime = tokio::runtime::Runtime::new()?;
    let result = runtime.block_on(launch_with_ui(options, None, Some(ui)));
    runtime.shutdown_timeout(std::time::Duration::from_secs(2));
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

async fn launch_with_ui(
    options: Options,
    internal: Option<&str>,
    mut ui: Option<HostUi>,
) -> Result<()> {
    if !cfg!(any(windows, target_os = "macos")) {
        return Err(AppError::new(
            400,
            "当前版本仅支持安装了 Codex App 的 Windows 或 macOS 主机。",
        ));
    }
    let exe = std::env::current_exe()?;
    if options.check {
        let installation = desktop::check().await?;
        println!("桌面程序：{}", installation.executable.display());
        println!("桌面内置后端：{}", installation.binary.display());
        println!("检查完成。Rust 程序无需现场编译包装入口，未启动桌面或模型任务。");
        return Ok(());
    }
    let runtime = std::env::var_os("CODEX_REMOTE_RUNTIME_DIR")
        .map(PathBuf::from)
        .unwrap_or_else(|| application_directory(&exe).join(".runtime"));
    // 新建目录在写入连接信息前即为当前用户私有，不修改已有自定义目录权限。
    let mut builder = tokio::fs::DirBuilder::new();
    builder.recursive(true);
    #[cfg(unix)]
    builder.mode(0o700);
    builder.create(&runtime).await?;
    let runtime = tokio::fs::canonicalize(runtime).await?;
    // 启动锁与监听端口先取得，再发现/打开桌面；失败时不留下多余桌面实例。
    let _lock = platform::startup_lock(&runtime)?;
    let listener = TcpListener::bind((options.host.as_str(), options.port)).map_err(|_| {
        AppError::new(
            409,
            format!(
                "主机地址 {}:{} 无法使用，请停止原主机服务或修改端口。",
                options.host, options.port
            ),
        )
    })?;
    let attached = if internal == Some("serve") {
        let file = std::env::var_os("CODEX_REMOTE_ATTACH_FILE")
            .ok_or_else(|| AppError::new(400, "缺少桌面连接记录。"))?;
        let connection = desktop::load_attached(Path::new(&file)).await?;
        desktop::probe(&connection).await?;
        connection
    } else if let Some(ui) = &mut ui {
        // 初始化阶段也可取消；取消只释放主机资源，不结束 Codex 的桌面及任务。
        tokio::select! {
            connection = desktop::prepare_with_confirmation(&runtime, &exe, |prompt| (ui.confirm)(prompt)) => connection?,
            _ = wait_for_stop(&mut ui.shutdown) => return Ok(()),
        }
    } else {
        desktop::prepare_with_confirmation(&runtime, &exe, confirm_desktop_restart).await?
    };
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
    let (ready, shutdown): (
        _,
        std::pin::Pin<Box<dyn std::future::Future<Output = ()> + Send>>,
    ) = if let Some(mut ui) = ui {
        (
            ui.ready,
            Box::pin(async move { wait_for_stop(&mut ui.shutdown).await }),
        )
    } else {
        (
            Box::new(|_| {}) as Box<dyn FnOnce(Vec<String>) + Send>,
            Box::pin(async {
                let _ = tokio::signal::ctrl_c().await;
            }),
        )
    };
    server::run_with_ready(
        server::Config {
            runtime,
            host: options.host,
            port: options.port,
            tls,
            web_enabled: options.web,
            open_browser: options.open,
            password: options.password,
        },
        attached,
        listener,
        shutdown,
        ready,
    )
    .await
}

/// 双击 EXE 和交互终端共用友好的确认提示，默认保留现有桌面。
/// 自动化或重定向输入不展示会阻塞的确认，也不能把管道中的任意内容当成重启授权。
fn confirm_desktop_restart(prompt: desktop::RestartPrompt<'_>) -> bool {
    let (reason, optional) = match prompt {
        desktop::RestartPrompt::Required(reason) => (reason, false),
        desktop::RestartPrompt::AdapterUpdate(reason) => (reason, true),
    };
    if !io::stdin().is_terminal() {
        eprintln!("\n  💡 {reason}");
        if optional {
            eprintln!(
                "\n  💡 本次继续使用原桥接。需要更新时，请在交互终端启动并确认重启 Codex App。"
            );
        } else {
            eprintln!("\n  💡 需要你确认后才能重启 Codex App，请在终端中打开程序再试一次。");
        }
        return false;
    }
    if optional {
        println!("\n  🔄 检测到可更新的桌面桥接。\n");
    } else {
        println!("\n  🔄 Codex App 需要重新连接。\n");
    }
    println!("     {reason}");
    if optional {
        println!("     是否帮你重启 Codex App，启用当前桥接并继续连接？\n");
    } else {
        println!("     是否帮你重启桌面，并继续连接工作台？\n");
    }
    println!("  💡 重启会关闭现有窗口，并中断正在执行的任务。");
    println!("     请先确认任务已完成或可以停止。");
    #[cfg(windows)]
    println!("     如果桌面没有响应，会结束对应的桌面进程后重新打开。\n");
    #[cfg(target_os = "macos")]
    println!("     如果 Codex 集成在 ChatGPT 中，整个 ChatGPT 应用也会退出。\n");
    if optional {
        print!("     输入 y 重启并更新桥接，直接回车继续使用原桥接 [y/N]：");
    } else {
        print!("     输入 y 确认重启，直接回车保留当前桌面 [y/N]：");
    }
    if io::stdout().flush().is_err() {
        return false;
    }
    let mut answer = String::new();
    io::stdin().read_line(&mut answer).is_ok() && restart_answer(&answer)
}

/// 仅明确的肯定答复视为授权；空行、其他字符和读入失败一律保留当前桌面。
fn restart_answer(answer: &str) -> bool {
    matches!(
        answer.trim().to_ascii_lowercase().as_str(),
        "y" | "yes" | "是" | "确认"
    )
}

/// 帮助文本供命令行和配置文件共用；显式 --help 始终可用，不受损坏配置文件影响。
fn print_help() {
    let (program, window, directory) = if cfg!(target_os = "macos") {
        (
            "codex-remote",
            "关闭窗口后可从菜单栏恢复。--tray 启动时隐藏窗口。",
            "~/Library/Application Support/Codex Remote",
        )
    } else {
        (
            "codex-remote.exe",
            "最小化或关闭窗口后可从托盘恢复。--tray 启动后收起到托盘。",
            "程序所在目录",
        )
    };
    println!(
        r#"Codex Remote

用法：{program} [--console | --tray] [--host 地址] [--port 端口] [--password 固定口令] [--check] [--web] [--no-web] [--open] [--no-open] [--no-pause]

双击默认打开图形控制台，使用“退出程序”停止。{window}
--console 使用终端模式，--check 只检查桌面安装。
默认只提供 APP 连接。--web 启用网页，--open 同时打开浏览器，--no-web 恢复仅 APP 模式。
未配置时每次启动生成新口令，连接链接可直接粘贴到 APP 登录。
配置目录为 {directory}，cargo run 时使用项目根目录。
codex-remote.json 支持 host、port、password、web、open、pause、check、help，详见 codex-remote.json.example。
优先级为命令行 > 环境变量 > 配置文件 > 默认值。固定口令支持 12 至 512 个 UTF-16 字符单位。"#
    );
}

fn main() {
    let mut args: Vec<OsString> = std::env::args_os().skip(1).collect();
    let internal = std::env::var("CODEX_REMOTE_INTERNAL_MODE").ok();
    // 工具子进程可能没有私有环境变量；正式桥接文件名仍须优先决定 CLI 身份。
    // 这一判断先于主机配置与 --help，保证辅助调用不会弹窗或返回主机自己的帮助文本。
    let executable = std::env::current_exe().ok();
    let adapter_entry = adapter::is_entry(executable.as_deref(), internal.as_deref());
    #[cfg(any(windows, target_os = "macos"))]
    if internal.is_none() && !adapter_entry {
        // 诊断参数继续输出到终端；日常运行默认使用窗口，--tray 供登录自启动使用。
        // 兼容配置文件中的诊断模式；读取失败交给图形窗口显示，不在这里吞掉错误。
        let configured_diagnostic = std::env::current_exe()
            .ok()
            .and_then(|exe| configured_options(&application_directory(&exe)).ok())
            .is_some_and(|config| config.check == Some(true) || config.help == Some(true));
        let console = configured_diagnostic
            || args.iter().any(|value| {
                matches!(
                    value.to_str(),
                    Some("--console" | "--check" | "--help" | "-h")
                )
            });
        let tray = args.iter().any(|value| value == "--tray");
        args.retain(|value| value != "--console" && value != "--tray");
        if !console {
            #[cfg(target_os = "macos")]
            host_macos::run(args, tray);
            #[cfg(windows)]
            if let Err(error) = host_window::run(args, tray) {
                host_window::show_error(&error.to_string());
            }
            return;
        }
        #[cfg(windows)]
        host_window::attach_console();
    }
    let runtime = match tokio::runtime::Runtime::new() {
        Ok(value) => value,
        Err(_) => {
            eprintln!("无法创建程序运行环境。");
            std::process::exit(1);
        }
    };
    if adapter_entry {
        let code = match runtime.block_on(adapter::run(args)) {
            Ok(code) => code,
            Err(error) => {
                eprintln!("桌面连接适配失败：{error}");
                1
            }
        };
        // 适配器不等待 stdin 阻塞读，不显示窗口，也不向协议 stdout 写入日志。
        // 退出时由 Windows Job 或 macOS 的监护进程回收后端。
        std::process::exit(code);
    }
    if args.iter().any(|value| value == "--help" || value == "-h") {
        print_help();
        return;
    }
    let mut pause =
        cfg!(windows) && !args.iter().any(|value| value == "--no-pause") && internal.is_none();
    // 开发产物与发布程序都复用应用目录定位规则，避免从不同目录启动时丢失固定配置。
    // 即使有更高优先级的口令，仍检查文件格式，及时提示磁盘配置错误。
    let configured = std::env::current_exe()
        .map_err(AppError::from)
        .and_then(|exe| configured_options(&application_directory(&exe)))
        .and_then(|config| {
            // 即使后续参数校验失败，也尊重已成功读取的 pause=false；内部入口从不留窗。
            pause = config.pause.unwrap_or(cfg!(windows))
                && !args.iter().any(|value| value == "--no-pause")
                && internal.is_none();
            options(&args, config)
        });
    let result = match configured {
        Ok(options) => {
            pause = options.pause && internal.is_none();
            if options.help {
                print_help();
                return;
            }
            runtime.block_on(launch(options, internal.as_deref()))
        }
        Err(error) => Err(error),
    };
    let code = if let Err(error) = result {
        if error.code == "DESKTOP_RESTART_CANCELLED" && io::stdin().is_terminal() {
            // 用户主动保留当前桌面属于正常取消，沿用友好提示，不显示启动故障警告。
            println!("\n  👋 {error}");
            0
        } else {
            eprintln!("\n⚠️  这次没能启动：{error}");
            1
        }
    } else {
        0
    };
    runtime.shutdown_timeout(std::time::Duration::from_secs(2));
    if pause && io::stdin().is_terminal() {
        println!("\n👋 程序已结束，日志留在这里方便查看。按回车关闭窗口。");
        let _ = io::stdout().flush();
        let mut line = String::new();
        let _ = io::stdin().read_line(&mut line);
    }
    std::process::exit(code);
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

    // 单元测试不读取当前用户的环境变量，避免真实口令或其他测试影响配置优先级。
    fn options(args: &[OsString], config: FileConfig) -> Result<Options> {
        options_with_environment(args, config, EnvironmentConfig::default())
    }

    #[test]
    fn annotated_example_loads_and_descriptions_never_supply_actual_settings() {
        // 直接读取随项目发布的真实示例，保证每个参数都带说明，且示例本身能被程序接受。
        let content = include_str!("../codex-remote.json.example");
        let document: serde_json::Value = serde_json::from_str(content).unwrap();
        for field in [
            "host", "port", "password", "web", "open", "pause", "check", "help",
        ] {
            assert!(
                document[format!("{field}_desc")].is_string(),
                "缺少 {field} 的文本说明"
            );
        }
        let parsed = options(&[], serde_json::from_str(content).unwrap()).unwrap();
        assert_eq!(parsed.port, 3210);
        assert!(!parsed.web && !parsed.open && parsed.pause);
        // 删除实际参数但保留说明也合法，程序仍使用默认值，不能从说明文本猜测参数。
        let config = serde_json::from_str(r#"{"port_desc":"示例端口 9999","password_desc":"example-password-2026","web_desc":"true 开启网页"}"#).unwrap();
        let parsed = options(&[], config).unwrap();
        assert_eq!(parsed.port, 3210);
        assert!(parsed.password.is_none() && !parsed.web);
    }

    #[test]
    fn descriptions_keep_strict_types_unknown_fields_and_duplicate_parameter_checks() {
        for content in [
            r#"{"port_desc":3210}"#,
            r#"{"web_desc":null}"#,
            r#"{"host_desc":["说明"]}"#,
            r#"{"prot_desc":"拼错的字段仍需报错"}"#,
            r#"{"port":3210,"port":9999,"port_desc":"不允许重复配置"}"#,
        ] {
            assert!(serde_json::from_str::<FileConfig>(content).is_err());
        }
    }

    #[test]
    fn file_can_configure_every_command_line_capability() {
        let directory = tempfile::tempdir().unwrap();
        let content = r#"{"host":"192.168.1.20","port":4321,"password":"fixed-password-2026","web":true,"open":false,"pause":false,"check":true,"help":true}"#;
        std::fs::write(directory.path().join("codex-remote.json"), content).unwrap();
        let parsed = options(&[], configured_options(directory.path()).unwrap()).unwrap();
        assert_eq!(parsed.host, "192.168.1.20");
        assert_eq!(parsed.port, 4321);
        assert_eq!(parsed.password.as_deref(), Some("fixed-password-2026"));
        assert!(parsed.web && parsed.check && parsed.help);
        assert!(!parsed.open && !parsed.pause);
    }

    #[test]
    fn command_line_overrides_environment_then_file_including_invalid_environment_port() {
        let config: FileConfig = serde_json::from_str(r#"{"host":"file-host","port":4321,"password":"file-password-2026","web":true,"open":true,"pause":true}"#).unwrap();
        let environment = || EnvironmentConfig {
            host: Some("environment-host".into()),
            port: Some("5432".into()),
            password: Some("environment-password-2026".into()),
        };
        let parsed = options_with_environment(&[], config.clone(), environment()).unwrap();
        assert_eq!(
            (parsed.host.as_str(), parsed.port),
            ("environment-host", 5432)
        );
        assert_eq!(
            parsed.password.as_deref(),
            Some("environment-password-2026")
        );
        let mut invalid_port = environment();
        invalid_port.port = Some("invalid-port".into());
        let args = [
            "--host",
            "cli-host",
            "--port",
            "6543",
            "--password",
            "cli-password-2026",
            "--no-web",
            "--no-pause",
        ];
        let parsed =
            options_with_environment(&args.map(OsString::from), config, invalid_port).unwrap();
        assert_eq!((parsed.host.as_str(), parsed.port), ("cli-host", 6543));
        assert_eq!(parsed.password.as_deref(), Some("cli-password-2026"));
        assert!(!parsed.web && !parsed.open && !parsed.pause);
    }

    #[test]
    fn partial_and_empty_file_configs_keep_defaults_without_requiring_a_password() {
        for content in ["{}", r#"{"port":3211}"#] {
            let config: FileConfig = serde_json::from_str(content).unwrap();
            let expected_port = config.port.unwrap_or(3210);
            let parsed = options(&[], config).unwrap();
            assert_eq!(parsed.port, expected_port);
            assert!(parsed.password.is_none());
            assert_eq!(parsed.pause, cfg!(windows));
            assert!(!parsed.web && !parsed.open && !parsed.check && !parsed.help);
        }
    }

    #[test]
    fn file_browser_settings_match_flags_and_explicit_conflicts_are_reported() {
        let config: FileConfig = serde_json::from_str(r#"{"open":true}"#).unwrap();
        let parsed = options(&[], config).unwrap();
        assert!(parsed.web && parsed.open);
        let config: FileConfig = serde_json::from_str(r#"{"web":false,"open":true}"#).unwrap();
        assert!(options(&[], config.clone()).is_err());
        let parsed = options(&["--no-open".into()], config.clone()).unwrap();
        assert!(!parsed.web && !parsed.open);
        let parsed = options(&["--open".into()], config).unwrap();
        assert!(parsed.web && parsed.open);
        for content in [r#"{"port":0}"#, r#"{"host":" "}"#] {
            assert!(options(&[], serde_json::from_str(content).unwrap()).is_err());
        }
    }
    #[test]
    fn default_serves_only_app_and_web_requires_an_explicit_option() {
        let default = options(&[], FileConfig::default()).unwrap();
        assert!(
            !default.web && !default.open,
            "默认不能提供网页或自动打开浏览器"
        );
        for (args, web, open) in [
            (vec!["--web"], true, false),
            (vec!["--open"], true, true),
            (vec!["--no-open"], false, false),
            (vec!["--web", "--no-open"], true, false),
            (vec!["--open", "--no-web"], false, false),
            (vec!["--no-web", "--open"], true, true),
        ] {
            let parsed = options(
                &args.iter().map(OsString::from).collect::<Vec<_>>(),
                FileConfig::default(),
            )
            .unwrap();
            assert_eq!((parsed.web, parsed.open), (web, open), "参数：{args:?}");
        }
    }

    #[test]
    fn restart_confirmation_requires_an_explicit_yes() {
        for answer in ["y", "Y\r\n", " yes ", "是", "确认"] {
            assert!(restart_answer(answer));
        }
        for answer in ["", "\r\n", "n", "no", "随便", "restart", "y no"] {
            assert!(!restart_answer(answer));
        }
    }

    #[test]
    fn fixed_password_arguments_keep_special_characters_and_validate_early() {
        let password = "青春出发 密码&+?#%= /2026";
        let parsed = options(
            &["--password", password].map(OsString::from),
            FileConfig::default(),
        )
        .unwrap();
        assert_eq!(parsed.password.as_deref(), Some(password));
        for args in [
            vec!["--password"],
            vec!["--password", "too-short"],
            vec!["--password", "--no-open"],
        ] {
            let error = options(
                &args.iter().map(OsString::from).collect::<Vec<_>>(),
                FileConfig::default(),
            )
            .err()
            .unwrap();
            assert!(!error.message.contains("too-short"));
        }
    }

    #[test]
    fn arguments_reject_invalid_port_and_removed_cli_modes() {
        for args in [
            vec!["--port", "0"],
            vec!["--port", "65536"],
            vec!["cli"],
            vec!["--thread", "id"],
            vec!["--host"],
        ] {
            assert!(options(
                &args.iter().map(OsString::from).collect::<Vec<_>>(),
                FileConfig::default()
            )
            .is_err());
        }
        let parsed = options(
            &["--host", "192.168.1.10", "--port", "3211", "--no-pause"].map(OsString::from),
            FileConfig::default(),
        )
        .unwrap();
        assert_eq!(parsed.port, 3211);
        assert!(!parsed.pause);
    }

    #[test]
    fn file_password_is_loaded_verbatim_and_cli_can_override_it() {
        let directory = tempfile::tempdir().unwrap();
        assert!(configured_options(directory.path())
            .unwrap()
            .password
            .is_none());
        let password = "  青春出发 固定口令&+?#%= /2026  ";
        // 同时覆盖 BOM、中文、空格及 URL 特殊字符，保证读取文件不会改写登录凭据。
        let content = format!("\u{feff}{}", serde_json::json!({"password": password}));
        std::fs::write(directory.path().join("codex-remote.json"), content).unwrap();
        let configured = configured_options(directory.path()).unwrap();
        let parsed = options(&[], configured.clone()).unwrap();
        assert_eq!(parsed.password.as_deref(), Some(password));
        let replacement = "another-fixed-password-2026";
        let parsed = options(&["--password", replacement].map(OsString::from), configured).unwrap();
        assert_eq!(parsed.password.as_deref(), Some(replacement));
    }

    #[test]
    fn broken_file_config_fails_without_echoing_secrets_or_using_random_password() {
        let directory = tempfile::tempdir().unwrap();
        let path = directory.path().join("codex-remote.json");
        for content in [
            r#"{"password":"secret-malformed-json""#,
            r#"{"passwrod":"secret-misspelled-field"}"#,
            r#"{"password":null}"#,
            r#"{"password":123456789012}"#,
            r#"{"host":null}"#,
            r#"{"port":"3210"}"#,
            r#"{"port":65536}"#,
            r#"{"web":"false"}"#,
            r#"{"open":null}"#,
            r#"{"pause":1}"#,
            r#"{"check":"true"}"#,
            r#"{"help":null}"#,
        ] {
            std::fs::write(&path, content).unwrap();
            let error = configured_options(directory.path()).err().unwrap();
            assert!(!error.message.contains("secret"));
        }
        // 语法正确但长度不合法的固定口令也必须报错，不能退回随机模式。
        std::fs::write(&path, r#"{"password":"short"}"#).unwrap();
        let error = options(&[], configured_options(directory.path()).unwrap())
            .err()
            .unwrap();
        assert!(!error.message.contains("short"));
    }
}
