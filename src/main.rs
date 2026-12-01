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

/// 主机端只有一个用户入口。桌面通过专用子进程环境进入适配器模式，
/// 因而桌面传入的原生 Codex 参数完全保留，不要求桌面认识自定义子命令。
struct Options {
    host: String,
    port: u16,
    check: bool,
    open: bool,
    pause: bool,
    password: Option<String>,
}

/// 配置文件只保存网页登录口令。严格检查字段，避免把拼错的字段悄悄忽略，
/// 导致用户以为已固定口令，实际仍使用每次启动生成的随机值。
#[derive(serde::Deserialize)]
#[serde(deny_unknown_fields)]
struct FileConfig {
    password: String,
}

/// 配置路径跟随应用目录，不依赖终端或快捷方式的工作目录。
/// 文件不存在时保留原有随机口令行为；文件存在但无法读取或格式错误时明确停止启动。
/// 不拼接底层解析错误，因为其中可能包含用户填写的口令或配置正文。
fn configured_password(directory: &Path) -> Result<Option<String>> {
    let path = directory.join("codex-remote.json");
    let content = match std::fs::read_to_string(&path) {
        Ok(content) => content,
        Err(error) if error.kind() == io::ErrorKind::NotFound => return Ok(None),
        Err(_) => {
            return Err(AppError::new(
                400,
                "无法读取 codex-remote.json，请检查文件权限及 UTF-8 编码。",
            ));
        }
    };
    // 兼容 Windows 编辑器保存的 UTF-8 BOM；口令字段本身的空格和特殊字符原样保留。
    let config: FileConfig =
        serde_json::from_str(content.trim_start_matches('\u{feff}')).map_err(|_| {
            AppError::new(
                400,
                "codex-remote.json 格式无效，请使用仅包含 password 字符串字段的 JSON 对象。",
            )
        })?;
    Ok(Some(config.password))
}

fn options(args: &[OsString], password: Option<String>) -> Result<Options> {
    let mut result = Options {
        // 默认监听全部 IPv4 网卡，局域网、VPN 和端口转发均可连接；登录仍需访问口令。
        // 保留 HOST / --host，方便有需要时显式指定某张网卡或仅开放本机。
        host: std::env::var("HOST").unwrap_or_else(|_| "0.0.0.0".into()),
        port: std::env::var("PORT")
            .unwrap_or_else(|_| "3210".into())
            .parse()
            .map_err(|_| AppError::new(400, "PORT 必须为 1 至 65535 的端口号。"))?,
        check: false,
        // 双击启动自动打开工作台网页；通过系统 URL 关联打开，避免调用资源管理器。
        open: true,
        pause: true,
        password,
    };
    let mut index = 0;
    while index < args.len() {
        let value = args[index]
            .to_str()
            .ok_or_else(|| AppError::new(400, "参数编码无效。"))?;
        match value {
            "--check" => result.check = true,
            "--no-open" => result.open = false,
            "--open" => result.open = true,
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
                    result.port = next
                        .parse()
                        .map_err(|_| AppError::new(400, "--port 必须为 1 至 65535 的端口号。"))?;
                }
            }
            _ => {
                return Err(AppError::new(
                    400,
                    "有参数没认出来，运行 codex-remote.exe --help 查看可用参数。",
                ))
            }
        }
        index += 1;
    }
    if result.port == 0 {
        return Err(AppError::new(400, "端口必须为 1 至 65535。"));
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
    directory.to_path_buf()
}

async fn launch(options: Options, internal: Option<&str>) -> Result<()> {
    if !cfg!(windows) {
        return Err(AppError::new(
            400,
            "当前版本仅支持安装了 Codex App 的 Windows 主机。",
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
    tokio::fs::create_dir_all(&runtime).await?;
    let runtime = tokio::fs::canonicalize(runtime).await?;
    // 启动锁与监听端口先取得，再发现/打开桌面；失败时不留下多余桌面实例。
    let _lock = platform::startup_lock(&runtime)?;
    let listener = TcpListener::bind((options.host.as_str(), options.port)).map_err(|_| {
        AppError::new(
            409,
            format!(
                "网页地址 {}:{} 无法使用，请停止原网页服务或修改端口。",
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
    } else {
        desktop::prepare(&runtime, &exe).await?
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
    server::run(
        server::Config {
            runtime,
            host: options.host,
            port: options.port,
            tls,
            open_browser: options.open,
            password: options.password,
        },
        attached,
        listener,
        async {
            let _ = tokio::signal::ctrl_c().await;
        },
    )
    .await
}

fn main() {
    let args: Vec<OsString> = std::env::args_os().skip(1).collect();
    let internal = std::env::var("CODEX_REMOTE_INTERNAL_MODE").ok();
    let runtime = match tokio::runtime::Runtime::new() {
        Ok(value) => value,
        Err(_) => {
            eprintln!("无法创建程序运行环境。");
            std::process::exit(1);
        }
    };
    if internal.as_deref() == Some("adapter") {
        let code = match runtime.block_on(adapter::run(args)) {
            Ok(code) => code,
            Err(error) => {
                eprintln!("桌面连接适配失败：{error}");
                1
            }
        };
        // 适配器 stdin 的系统阻塞读不参与退出等待。内核在本进程退出时关闭 Job，
        // 清理其普通子孙；此模式不显示留窗提示，不向协议 stdout 写入日志。
        std::process::exit(code);
    }
    if args.iter().any(|value| value == "--help" || value == "-h") {
        println!("✨ Codex Remote · 双击就能开工\n\n用法：codex-remote.exe [--host 地址] [--port 端口] [--password 固定口令] [--check] [--open] [--no-open] [--no-pause]\n\n默认自动打开工作台网页；--no-open 可关闭自动打开。\n未配置时每次启动生成新口令，终端链接也可直接登录。\n固定口令可写入程序同目录的 codex-remote.json：{{\"password\":\"至少12个字符的口令\"}}。\n优先级：--password 参数 > CODEX_REMOTE_PASSWORD 环境变量 > 配置文件；固定口令支持 12 至 512 个 UTF-16 字符单位。");
        return;
    }
    let pause = !args.iter().any(|value| value == "--no-pause") && internal.is_none();
    // 开发产物与发布程序都复用应用目录定位规则，避免从不同目录启动时丢失固定配置。
    // 即使有更高优先级的口令，仍检查文件格式，及时提示磁盘配置错误。
    let configured = std::env::current_exe()
        .map_err(AppError::from)
        .and_then(|exe| configured_password(&application_directory(&exe)))
        .and_then(|password| {
            options(
                &args,
                std::env::var("CODEX_REMOTE_PASSWORD").ok().or(password),
            )
        });
    let result = match configured {
        Ok(options) => runtime.block_on(launch(options, internal.as_deref())),
        Err(error) => Err(error),
    };
    let code = if let Err(error) = result {
        eprintln!("\n⚠️  这次没能启动：{error}");
        1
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
    #[test]
    fn fixed_password_arguments_keep_special_characters_and_validate_early() {
        let password = "青春出发 密码&+?#%= /2026";
        let parsed = options(&["--password", password].map(OsString::from), None).unwrap();
        assert_eq!(parsed.password.as_deref(), Some(password));
        for args in [
            vec!["--password"],
            vec!["--password", "too-short"],
            vec!["--password", "--no-open"],
        ] {
            let error = options(&args.iter().map(OsString::from).collect::<Vec<_>>(), None)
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
            assert!(options(&args.iter().map(OsString::from).collect::<Vec<_>>(), None).is_err());
        }
        let parsed = options(
            &["--host", "192.168.1.10", "--port", "3211", "--no-pause"].map(OsString::from),
            None,
        )
        .unwrap();
        assert_eq!(parsed.port, 3211);
        assert!(!parsed.pause);
    }

    #[test]
    fn file_password_is_loaded_verbatim_and_cli_can_override_it() {
        let directory = tempfile::tempdir().unwrap();
        assert!(configured_password(directory.path()).unwrap().is_none());
        let password = "  青春出发 固定口令&+?#%= /2026  ";
        // 同时覆盖 BOM、中文、空格及 URL 特殊字符，保证读取文件不会改写登录凭据。
        let content = format!("\u{feff}{}", serde_json::json!({"password": password}));
        std::fs::write(directory.path().join("codex-remote.json"), content).unwrap();
        let configured = configured_password(directory.path()).unwrap();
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
            r#"{}"#,
        ] {
            std::fs::write(&path, content).unwrap();
            let error = configured_password(directory.path()).unwrap_err();
            assert!(!error.message.contains("secret"));
        }
        // 语法正确但长度不合法的固定口令也必须报错，不能退回随机模式。
        std::fs::write(&path, r#"{"password":"short"}"#).unwrap();
        let error = options(&[], configured_password(directory.path()).unwrap())
            .err()
            .unwrap();
        assert!(!error.message.contains("short"));
    }
}
