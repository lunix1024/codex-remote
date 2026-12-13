//! GUI 连接配置的数据层：复用启动参数规则，保留未编辑字段，校验后原子写入。
//! 不输出配置正文或口令；环境和命令行覆盖的项只展示实际值，不伪装成可编辑设置。

use super::{options_with_environment, EnvironmentConfig, FileConfig, Options};
use codex_remote::auth;
use serde_json::{Map, Value};
use std::{
    ffi::OsString,
    fs,
    io::{self, Write},
    net::TcpListener,
    path::{Path, PathBuf},
};

#[cfg_attr(
    target_os = "macos",
    derive(serde::Serialize),
    serde(rename_all = "lowercase")
)]
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(super) enum Field {
    General,
    Host,
    Port,
    Password,
    Web,
}

#[derive(Clone)]
pub(super) struct Failure {
    pub field: Field,
    pub message: String,
}
impl Failure {
    pub fn new(field: Field, message: impl Into<String>) -> Self {
        Self {
            field,
            message: message.into(),
        }
    }
}
type Result<T> = std::result::Result<T, Failure>;

#[derive(Clone, PartialEq, Eq)]
pub(super) struct Values {
    pub host: String,
    pub port: u16,
    pub password: Option<String>,
    pub web: bool,
    pub open: bool,
}
impl Values {
    fn from_options(options: Options) -> Self {
        Self {
            host: options.host,
            port: options.port,
            password: options.password,
            web: options.web,
            open: options.open,
        }
    }
}

#[cfg_attr(target_os = "macos", derive(serde::Deserialize))]
pub(super) struct Draft {
    pub host: String,
    pub port: String,
    pub password: String,
    pub web: bool,
    pub open: bool,
}

#[cfg_attr(target_os = "macos", derive(serde::Serialize))]
#[derive(Clone, Default)]
pub(super) struct Overrides {
    pub host: bool,
    pub port: bool,
    pub password: bool,
    pub web: bool,
    pub open: bool,
}
impl Overrides {
    #[cfg(windows)]
    pub fn any(&self) -> bool {
        self.host || self.port || self.password || self.web || self.open
    }
    fn detect(args: &[OsString], environment: &EnvironmentConfig) -> Self {
        let mut result = Self {
            host: environment.host.is_some(),
            port: environment.port.is_some(),
            password: environment.password.is_some(),
            ..Self::default()
        };
        let mut index = 0;
        while index < args.len() {
            match args[index].to_str().unwrap_or("") {
                "--host" => {
                    result.host = true;
                    index += 1;
                }
                "--port" => {
                    result.port = true;
                    index += 1;
                }
                "--password" => {
                    result.password = true;
                    index += 1;
                }
                "--web" => result.web = true,
                "--no-open" => result.open = true,
                "--open" | "--no-web" => {
                    result.web = true;
                    result.open = true;
                }
                _ => {}
            }
            index += 1;
        }
        result
    }
}

#[derive(Clone)]
pub(super) struct Document {
    path: PathBuf,
    original: Option<Vec<u8>>,
    json: Value,
    args: Vec<OsString>,
    environment: EnvironmentConfig,
    pub values: Values,
    pub overrides: Overrides,
}
impl Document {
    pub fn load(
        directory: &Path,
        args: &[OsString],
        environment: EnvironmentConfig,
    ) -> Result<Self> {
        let path = directory.join("codex-remote.json");
        let original = read_file(&path)?;
        let content = match &original {
            Some(bytes) => std::str::from_utf8(bytes)
                .map_err(|_| Failure::new(Field::General, "配置文件需要使用 UTF-8 编码。"))?,
            None => "{}",
        };
        let content = content.trim_start_matches('\u{feff}');
        // 先用原有严格结构验证未知字段、重复字段和类型，再保留原 JSON 的说明与顺序。
        let config: FileConfig = serde_json::from_str(content).map_err(|_| {
            Failure::new(Field::General, "配置文件格式有误，请检查字段名称和类型。")
        })?;
        let json = serde_json::from_str(content)
            .map_err(|_| Failure::new(Field::General, "配置文件格式有误。"))?;
        let values = options_with_environment(args, config, environment.clone())
            .map(Values::from_options)
            .map_err(|error| Failure::new(Field::General, error.to_string()))?;
        let overrides = Overrides::detect(args, &environment);
        Ok(Self {
            path,
            original,
            json,
            args: args.to_vec(),
            environment,
            values,
            overrides,
        })
    }

    /// 失败时不清空原生控件；只返回出错字段，界面可以保留全部输入并定位焦点。
    pub fn validate(&self, draft: &Draft) -> Result<Values> {
        let locks = &self.overrides;
        let host = if locks.host {
            self.values.host.clone()
        } else {
            draft.host.trim().to_owned()
        };
        if host.is_empty() {
            return Err(Failure::new(
                Field::Host,
                "请填写监听地址，例如 0.0.0.0 或 127.0.0.1。",
            ));
        }
        let port = if locks.port {
            self.values.port
        } else {
            draft
                .port
                .trim()
                .parse::<u16>()
                .ok()
                .filter(|port| *port != 0)
                .ok_or_else(|| Failure::new(Field::Port, "端口必须是 1–65535 的整数。"))?
        };
        let password = if locks.password {
            self.values.password.clone()
        } else if draft.password.is_empty() {
            None
        } else {
            Some(draft.password.clone())
        };
        if let Some(password) = &password {
            auth::validate_password(password).map_err(|_| {
                Failure::new(
                    Field::Password,
                    "固定口令需要 12–512 个字符；留空则使用随机口令。",
                )
            })?;
        }
        let web = if locks.web {
            self.values.web
        } else {
            draft.web
        };
        let open = if locks.open {
            self.values.open
        } else {
            draft.open
        };
        if open && !web {
            return Err(Failure::new(Field::Web, "自动打开网页需要先开启网页访问。"));
        }
        Ok(Values {
            host,
            port,
            password,
            web,
            open,
        })
    }

    /// 只覆盖本次允许编辑的连接项。pause/check/help 和各 *_desc 都原样保留。
    /// 文件被外部修改时停止保存；临时文件与目标同目录，写完同步后一次性替换。
    pub fn save(&self, values: Values) -> Result<Self> {
        if read_file(&self.path)? != self.original {
            return Err(Failure::new(
                Field::General,
                "配置文件已被其他程序修改，请重新加载后再保存。",
            ));
        }
        let mut json = self.json.clone();
        let fields = json
            .as_object_mut()
            .ok_or_else(|| Failure::new(Field::General, "配置文件需要是 JSON 对象。"))?;
        patch(
            fields,
            "host",
            Value::String(values.host.clone()),
            self.values.host != values.host,
            self.overrides.host,
        );
        patch(
            fields,
            "port",
            Value::from(values.port),
            self.values.port != values.port,
            self.overrides.port,
        );
        patch(
            fields,
            "web",
            Value::Bool(values.web),
            self.values.web != values.web,
            self.overrides.web,
        );
        patch(
            fields,
            "open",
            Value::Bool(values.open),
            self.values.open != values.open,
            self.overrides.open,
        );
        if !self.overrides.password && self.values.password != values.password {
            if let Some(password) = &values.password {
                fields.insert("password".into(), Value::String(password.clone()));
            } else {
                fields.remove("password");
            }
        }
        let config: FileConfig = serde_json::from_value(json.clone())
            .map_err(|_| Failure::new(Field::General, "保存的配置格式无效。"))?;
        let effective = options_with_environment(&self.args, config, self.environment.clone())
            .map(Values::from_options)
            .map_err(|error| Failure::new(Field::General, error.to_string()))?;
        let mut result = self.clone();
        result.values = effective;
        if json == self.json {
            return Ok(result);
        }
        let mut bytes = serde_json::to_vec_pretty(&json)
            .map_err(|_| Failure::new(Field::General, "无法编码连接配置。"))?;
        bytes.push(b'\n');
        let parent = self
            .path
            .parent()
            .ok_or_else(|| Failure::new(Field::General, "配置目录无效。"))?;
        let temporary = parent.join(format!(
            ".codex-remote-settings-{}.tmp",
            uuid::Uuid::new_v4()
        ));
        let written = (|| -> io::Result<()> {
            let mut options = fs::OpenOptions::new();
            options.write(true).create_new(true);
            #[cfg(unix)]
            {
                use std::os::unix::fs::OpenOptionsExt;
                options.mode(0o600);
            }
            let mut file = options.open(&temporary)?;
            file.write_all(&bytes)?;
            file.sync_all()?;
            drop(file);
            fs::rename(&temporary, &self.path)
        })();
        if written.is_err() {
            let _ = fs::remove_file(&temporary);
            return Err(Failure::new(
                Field::General,
                "无法保存配置，请检查程序目录是否可写。",
            ));
        }
        result.original = Some(bytes);
        result.json = json;
        Ok(result)
    }
}

fn patch(fields: &mut Map<String, Value>, name: &str, value: Value, changed: bool, locked: bool) {
    if changed && !locked {
        fields.insert(name.into(), value);
    }
}
fn read_file(path: &Path) -> Result<Option<Vec<u8>>> {
    match fs::read(path) {
        Ok(bytes) => Ok(Some(bytes)),
        Err(error) if error.kind() == io::ErrorKind::NotFound => Ok(None),
        Err(_) => Err(Failure::new(
            Field::General,
            "无法读取连接配置，请检查文件权限。",
        )),
    }
}

/// 新地址先试绑定，失败时保留原服务和原配置；当前服务占用的同一端点无需重复试占。
pub(super) fn preflight(values: &Values, current: Option<&(String, u16)>) -> Result<()> {
    if current.is_some_and(|(host, port)| *host == values.host && *port == values.port) {
        return Ok(());
    }
    // 旧服务监听所有网卡时，会占用同端口的本机具体地址；反向切换也一样。
    // 这时改用临时端口检查新地址能否绑定，正式端口留到旧服务完全退出后再绑定。
    let overlaps_current = current.is_some_and(|(host, port)| {
        *port == values.port
            && (matches!(host.as_str(), "0.0.0.0" | "::")
                || matches!(values.host.as_str(), "0.0.0.0" | "::"))
    });
    TcpListener::bind((
        values.host.as_str(),
        if overlaps_current { 0 } else { values.port },
    ))
    .map(drop)
    .map_err(|error| {
        if matches!(
            error.kind(),
            io::ErrorKind::AddrNotAvailable | io::ErrorKind::InvalidInput
        ) {
            Failure::new(Field::Host, "监听地址不可用，请填写本机 IP 或 0.0.0.0。")
        } else {
            Failure::new(
                Field::Port,
                "该地址或端口无法监听，请检查端口占用及本机网卡地址。",
            )
        }
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    fn draft(document: &Document) -> Draft {
        let v = &document.values;
        Draft {
            host: v.host.clone(),
            port: v.port.to_string(),
            password: v.password.clone().unwrap_or_default(),
            web: v.web,
            open: v.open,
        }
    }
    fn load(directory: &Path) -> Document {
        Document::load(directory, &[], EnvironmentConfig::default())
            .unwrap_or_else(|error| panic!("{}", error.message))
    }

    #[test]
    fn form_preserves_descriptions_other_options_and_password_whitespace() {
        let root = tempfile::tempdir().unwrap();
        let path = root.path().join("codex-remote.json");
        fs::write(&path,r#"{"host":"127.0.0.1","port":3210,"password":"existing-password","pause":false,"check":false,"help":false,"port_desc":"端口说明"}"#).unwrap();
        let document = load(root.path());
        let mut input = draft(&document);
        input.port = "4321".into();
        input.password = "  pass+&中文#2026  ".into();
        input.web = true;
        let saved = document
            .save(
                document
                    .validate(&input)
                    .unwrap_or_else(|e| panic!("{}", e.message)),
            )
            .unwrap_or_else(|e| panic!("{}", e.message));
        assert_eq!(saved.values.port, 4321);
        assert_eq!(
            saved.values.password.as_deref(),
            Some("  pass+&中文#2026  ")
        );
        let json: Value = serde_json::from_slice(&fs::read(path).unwrap()).unwrap();
        assert_eq!(json["port_desc"], "端口说明");
        assert_eq!(json["pause"], false);
        assert_eq!(json["check"], false);
        assert_eq!(json["help"], false);
    }

    #[test]
    fn invalid_values_keep_original_file_and_never_echo_password() {
        let root = tempfile::tempdir().unwrap();
        let document = load(root.path());
        let mut input = draft(&document);
        for port in ["0", "65536", "not-a-port"] {
            input.port = port.into();
            assert_eq!(document.validate(&input).err().unwrap().field, Field::Port);
        }
        input.port = "3210".into();
        input.password = "secret".into();
        let error = document.validate(&input).err().unwrap();
        assert_eq!(error.field, Field::Password);
        assert!(!error.message.contains("secret"));
        assert!(!root.path().join("codex-remote.json").exists());
    }

    #[test]
    fn clearing_fixed_password_returns_to_random_without_removing_description() {
        let root = tempfile::tempdir().unwrap();
        let path = root.path().join("codex-remote.json");
        fs::write(
            &path,
            r#"{"password":"fixture-password-2026","password_desc":"口令说明"}"#,
        )
        .unwrap();
        let document = load(root.path());
        let mut input = draft(&document);
        input.password.clear();
        document
            .save(
                document
                    .validate(&input)
                    .unwrap_or_else(|e| panic!("{}", e.message)),
            )
            .unwrap_or_else(|e| panic!("{}", e.message));
        let json: Value = serde_json::from_slice(&fs::read(path).unwrap()).unwrap();
        assert!(json.get("password").is_none());
        assert_eq!(json["password_desc"], "口令说明");
    }

    #[test]
    fn external_edits_are_not_overwritten_and_unchanged_save_keeps_bytes() {
        let root = tempfile::tempdir().unwrap();
        let path = root.path().join("codex-remote.json");
        let original = b"{\"port\":3210}\r\n";
        fs::write(&path, original).unwrap();
        let document = load(root.path());
        document
            .save(document.values.clone())
            .unwrap_or_else(|e| panic!("{}", e.message));
        assert_eq!(fs::read(&path).unwrap(), original);
        fs::write(&path, b"{\"port\":4321}").unwrap();
        let error = document.save(document.values.clone()).err().unwrap();
        assert!(error.message.contains("重新加载"));
        assert_eq!(fs::read(path).unwrap(), b"{\"port\":4321}");
    }

    #[test]
    fn overrides_show_actual_values_and_cannot_be_saved_over_startup_options() {
        let root = tempfile::tempdir().unwrap();
        let path = root.path().join("codex-remote.json");
        fs::write(
            &path,
            r#"{"host":"0.0.0.0","port":3210,"password":"fixture-file-password"}"#,
        )
        .unwrap();
        let args = ["--port", "4321", "--open"].map(OsString::from);
        let document = Document::load(
            root.path(),
            &args,
            EnvironmentConfig {
                host: Some("127.0.0.1".into()),
                ..EnvironmentConfig::default()
            },
        )
        .unwrap_or_else(|e| panic!("{}", e.message));
        assert!(
            document.overrides.host
                && document.overrides.port
                && document.overrides.web
                && document.overrides.open
        );
        assert_eq!(document.values.port, 4321);
        let mut input = draft(&document);
        input.host = "invalid".into();
        input.port = "bad".into();
        input.web = false;
        input.open = false;
        let values = document
            .validate(&input)
            .unwrap_or_else(|e| panic!("{}", e.message));
        assert_eq!(values.host, "127.0.0.1");
        assert_eq!(values.port, 4321);
        assert!(values.web && values.open);
        document
            .save(values)
            .unwrap_or_else(|e| panic!("{}", e.message));
        let json: Value = serde_json::from_slice(&fs::read(path).unwrap()).unwrap();
        assert_eq!(json["port"], 3210);
        assert_eq!(json["host"], "0.0.0.0");
    }

    #[test]
    fn occupied_target_is_rejected_before_config_or_service_changes() {
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let values = Values {
            host: "127.0.0.1".into(),
            port: listener.local_addr().unwrap().port(),
            password: None,
            web: false,
            open: false,
        };
        assert_eq!(preflight(&values, None).err().unwrap().field, Field::Port);
        assert!(preflight(&values, Some(&(values.host.clone(), values.port))).is_ok());
    }

    #[test]
    fn changing_from_all_interfaces_to_loopback_can_keep_the_same_port() {
        let listener = TcpListener::bind("0.0.0.0:0").unwrap();
        let port = listener.local_addr().unwrap().port();
        let values = Values {
            host: "127.0.0.1".into(),
            port,
            password: None,
            web: false,
            open: false,
        };
        assert!(preflight(&values, Some(&("0.0.0.0".into(), port))).is_ok());
    }

    #[test]
    fn failed_write_reports_a_form_error_without_creating_partial_config() {
        let root = tempfile::tempdir().unwrap();
        let missing = root.path().join("missing-directory");
        let document = load(&missing);
        let mut values = document.values.clone();
        values.port = 4321;
        assert_eq!(document.save(values).err().unwrap().field, Field::General);
        assert!(!missing.exists());
    }
}
