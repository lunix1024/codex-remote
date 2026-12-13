//! 主机仅保存窗口中的三项连接设置。普通启动和保存均不依赖程序目录，
//! 仅首次升级时由 legacy 读取旧版本数据，不向原目录回写任何配置。

mod legacy;

use codex_remote::auth;
use sha2::{Digest, Sha256};
use std::{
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
}

#[derive(Clone, Debug)]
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

/// 这里只收监听主机名或 IP，端口在另一行填写。误把手机连接链接粘进来时，
/// 要在弹出重启确认、发起 DNS 查询或写入配置之前拦截，错误中不回显可能包含的口令。
/// 裸 IPv6 直接交给系统，带方括号的 IPv6 转换为 TcpListener 接受的无括号格式。
fn listen_host(input: &str) -> Result<String> {
    let host = input.trim();
    if host.parse::<std::net::Ipv6Addr>().is_ok() {
        return Ok(host.to_owned());
    }
    if !host.is_empty()
        && !host.contains('%')
        && !host.chars().any(|ch| ch.is_control() || ch.is_whitespace())
    {
        match url::Host::parse(host) {
            Ok(url::Host::Ipv6(ip)) => return Ok(ip.to_string()),
            // 只做语法检查，不使用 URL 规则重写主机名或把缩写数字扩展成监听地址。
            Ok(_) => return Ok(host.to_owned()),
            Err(_) => {}
        }
    }
    Err(Failure::new(
        Field::Host,
        "请填写本机 IP 或主机名，不要包含协议、端口或连接口令。",
    ))
}

#[derive(Clone, PartialEq, Eq)]
pub(super) struct Values {
    pub host: String,
    pub port: u16,
    pub password: Option<String>,
}

pub(super) const FILE_NAME: &str = "connection.dat";

impl Default for Values {
    fn default() -> Self {
        Self {
            host: "0.0.0.0".into(),
            port: 3210,
            password: None,
        }
    }
}

impl Values {
    /// 表单、旧版导入和读取用户设置共用校验，避免无效固定口令被误当成随机口令。
    fn checked(mut self) -> Result<Self> {
        self.host = listen_host(&self.host)?;
        if self.port == 0 {
            return Err(Failure::new(Field::Port, "端口必须是 1–65535 的整数。"));
        }
        if let Some(password) = &self.password {
            auth::validate_password(password).map_err(|_| {
                Failure::new(
                    Field::Password,
                    "固定口令需要 12–512 个字符，留空则使用随机口令。",
                )
            })?;
        }
        Ok(self)
    }

    /// 用户目录内的私有记录由版本、摘要和三项正文组成。主机名不允许换行，
    /// 所以只切分前两个换行符，末尾口令中的空格、特殊符号和换行原样保留。
    /// 摘要用于发现截断和损坏，不承担加密功能。口令的访问权限在写入前设置。
    const VERSION: &'static [u8] = b"CR\x01";

    fn encode(&self) -> Vec<u8> {
        let body = format!(
            "{}\n{}\n{}",
            self.host,
            self.port,
            self.password.as_deref().unwrap_or("")
        );
        let mut bytes = Self::VERSION.to_vec();
        bytes.extend_from_slice(&Sha256::digest(body.as_bytes()));
        bytes.extend_from_slice(body.as_bytes());
        bytes
    }

    fn decode(bytes: &[u8]) -> Result<Self> {
        let invalid = || {
            Failure::new(
                Field::General,
                "用户连接设置损坏或版本不兼容，已暂停启动服务。",
            )
        };
        let (digest, body) = bytes
            .strip_prefix(Self::VERSION)
            .and_then(|record| record.split_at_checked(32))
            .ok_or_else(invalid)?;
        if Sha256::digest(body)[..] != *digest {
            return Err(invalid());
        }
        let mut fields = std::str::from_utf8(body)
            .map_err(|_| invalid())?
            .splitn(3, '\n');
        let host = fields.next().ok_or_else(invalid)?.to_owned();
        let port = fields
            .next()
            .ok_or_else(invalid)?
            .parse()
            .map_err(|_| invalid())?;
        let password = fields.next().ok_or_else(invalid)?;
        Self {
            host,
            port,
            password: (!password.is_empty()).then(|| password.to_owned()),
        }
        .checked()
    }
}

#[cfg_attr(target_os = "macos", derive(serde::Deserialize))]
pub(super) struct Draft {
    pub host: String,
    pub port: String,
    pub password: String,
}

#[derive(Clone)]
pub(super) struct Document {
    path: PathBuf,
    original: Option<Vec<u8>>,
    recovery: bool,
    pub values: Values,
}

impl Document {
    pub fn load(directory: &Path) -> Result<Self> {
        Self::read(directory, false)
    }

    /// 只有编辑页允许用默认值准备恢复草稿。缺少记录或记录损坏时必须由用户明确保存，
    /// 读取权限错误仍直接返回，防止在不知道原内容时覆盖已有设置。
    pub fn for_editing(directory: &Path) -> Result<Self> {
        Self::read(directory, true)
    }

    pub fn needs_recovery(&self) -> bool {
        self.recovery
    }

    fn read(directory: &Path, editing: bool) -> Result<Self> {
        let path = directory.join(FILE_NAME);
        let original = read_file(&path)?;
        let (values, recovery) = match original.as_deref().map(Values::decode) {
            Some(Ok(values)) => (values, false),
            Some(Err(error)) if !editing => return Err(error),
            // 保留原字节，恢复保存时也要检查磁盘内容是否在编辑过程中发生变化。
            _ => (Values::default(), editing),
        };
        Ok(Self {
            path,
            original,
            recovery,
            values,
        })
    }

    /// 失败时不清空原生控件，界面可以保留输入并将焦点放回有问题的字段。
    pub fn validate(&self, draft: &Draft) -> Result<Values> {
        let port = draft
            .port
            .trim()
            .parse::<u16>()
            .map_err(|_| Failure::new(Field::Port, "端口必须是 1–65535 的整数。"))?;
        Values {
            host: draft.host.clone(),
            port,
            password: (!draft.password.is_empty()).then(|| draft.password.clone()),
        }
        .checked()
    }

    /// 不重写未变更的设置。用户编辑期间如已发生其他保存，拒绝用旧快照覆盖。
    /// 临时文件与目标在同一个目录，完整写入并同步之后再一次性替换旧文件。
    pub fn save(&self, values: Values) -> Result<Self> {
        let values = values.checked()?;
        let bytes = values.encode();
        if read_file(&self.path)? != self.original {
            return Err(Failure::new(
                Field::General,
                "连接设置已修改，请重新加载后再保存。",
            ));
        }
        if self.original.as_ref() == Some(&bytes) {
            return Ok(self.clone());
        }
        let parent = self
            .path
            .parent()
            .ok_or_else(|| Failure::new(Field::General, "用户目录无效。"))?;
        let temporary = parent.join(format!(".connection-{}.tmp", uuid::Uuid::new_v4()));
        let written = (|| -> io::Result<()> {
            let mut directories = fs::DirBuilder::new();
            directories.recursive(true);
            let mut options = fs::OpenOptions::new();
            options.write(true).create_new(true);
            #[cfg(unix)]
            {
                use std::os::unix::fs::{DirBuilderExt, OpenOptionsExt};
                directories.mode(0o700);
                options.mode(0o600);
            }
            directories.create(parent)?;
            let mut file = options.open(&temporary)?;
            // 与运行口令使用同一套 ACL。先限制新建空文件的访问权限，再写固定口令。
            #[cfg(windows)]
            codex_remote::platform::private_directory(&temporary).map_err(io::Error::other)?;
            file.write_all(&bytes)?;
            file.sync_all()?;
            drop(file);
            fs::rename(&temporary, &self.path)
        })();
        if written.is_err() {
            let _ = fs::remove_file(&temporary);
            return Err(Failure::new(
                Field::General,
                "无法保存连接设置，请检查当前用户目录的写入权限。",
            ));
        }
        Ok(Self {
            path: self.path.clone(),
            original: Some(bytes),
            recovery: false,
            values,
        })
    }
}

/// 首次启动就建立当前用户的设置，之后移动、替换程序都不会重新导入旁边的旧文件。
/// 返回值中的布尔值仅控制首次自动启动，旧诊断模式不会转化为新的持久设置。
pub(super) fn initialize(directory: &Path, previous: &Path) -> Result<(Values, bool)> {
    let document = Document::load(directory)?;
    if document.original.is_some() {
        return Ok((document.values, true));
    }
    let (values, auto_start) = legacy::import(previous)?;
    let saved = document.save(values)?;
    legacy::import_address(directory, previous);
    Ok((saved.values, auto_start))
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
        }
    }
    fn load(directory: &Path) -> Document {
        Document::load(directory).unwrap_or_else(|error| panic!("{}", error.message))
    }

    #[test]
    fn defaults_and_saved_fields_follow_the_user_without_an_external_config() {
        let root = tempfile::tempdir().unwrap();
        let user = root.path().join("用户目录");
        let previous = root.path().join("旧版本");
        let (initial, start) = initialize(&user, &previous).unwrap();
        assert!(start && initial == Values::default());
        assert!(!previous.exists());
        let doc = load(&user);
        let mut input = draft(&doc);
        input.host = "[::1]".into();
        input.port = " 4411 ".into();
        input.password = "  中文 💡#&%  \nend  ".into();
        doc.save(doc.validate(&input).unwrap()).unwrap();
        let saved = load(&user);
        assert_eq!(saved.values.host, "::1");
        assert_eq!(saved.values.port, 4411);
        assert_eq!(
            saved.values.password.as_deref(),
            Some(input.password.as_str())
        );
        input.password.clear();
        saved.save(saved.validate(&input).unwrap()).unwrap();
        assert_eq!(load(&user).values.password, None);
        assert_eq!(fs::read_dir(&user).unwrap().count(), 1);
        assert!(user.join(FILE_NAME).is_file());
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            assert_eq!(
                fs::metadata(user.join(FILE_NAME))
                    .unwrap()
                    .permissions()
                    .mode()
                    & 0o777,
                0o600
            );
        }
    }

    #[test]
    fn host_input_rejects_connection_links_and_normalizes_ipv6_before_confirmation() {
        let root = tempfile::tempdir().unwrap();
        let document = load(root.path());
        let mut input = draft(&document);
        for invalid in [
            "",
            "bad host",
            "https://example.com/#token=private",
            "127.0.0.1:3210",
            "name@host",
        ] {
            input.host = invalid.into();
            let error = document.validate(&input).err().unwrap();
            assert_eq!(error.field, Field::Host);
            assert!(!error.message.contains("private"));
        }
        for (raw, expected) in [
            (" :: ", "::"),
            ("[::1]", "::1"),
            ("0.0.0.0", "0.0.0.0"),
            ("localhost", "localhost"),
        ] {
            input.host = raw.into();
            let values = document
                .validate(&input)
                .unwrap_or_else(|e| panic!("{}", e.message));
            assert_eq!(values.host, expected);
        }
        assert!(!root.path().join("codex-remote.json").exists());
    }

    #[test]
    fn invalid_settings_do_not_leak_secrets_or_write_partial_files() {
        let root = tempfile::tempdir().unwrap();
        let doc = load(root.path());
        let mut input = draft(&doc);
        for port in ["", "0", "65536", "-1", "3.2"] {
            input.port = port.into();
            assert_eq!(doc.validate(&input).err().unwrap().field, Field::Port);
        }
        input.port = "3210".into();
        input.password = "secret".into();
        let error = doc.validate(&input).err().unwrap();
        assert_eq!(error.field, Field::Password);
        assert!(!error.message.contains("secret"));
        let mut bad = doc.values.clone();
        bad.password = Some(input.password);
        assert!(doc.save(bad).is_err());
        assert!(!doc.path.exists());
    }

    #[test]
    fn recovery_is_explicit_and_never_starts_or_overwrites_other_changes() {
        let root = tempfile::tempdir().unwrap();
        let path = root.path().join(FILE_NAME);
        assert!(Document::for_editing(root.path()).unwrap().needs_recovery());
        fs::write(&path, b"broken").unwrap();
        assert!(Document::load(root.path()).is_err());
        let draft = Document::for_editing(root.path()).unwrap();
        assert!(draft.needs_recovery());
        assert_eq!(fs::read(&path).unwrap(), b"broken");
        fs::write(&path, b"changed").unwrap();
        assert!(draft.save(draft.values.clone()).is_err());
        let draft = Document::for_editing(root.path()).unwrap();
        let saved = draft.save(draft.values.clone()).unwrap();
        assert!(!saved.needs_recovery());
        assert!(Document::load(root.path()).unwrap().values == Values::default());
    }

    #[test]
    fn stale_edits_and_corruption_never_replace_existing_settings() {
        let root = tempfile::tempdir().unwrap();
        let doc = load(root.path());
        let saved = doc
            .save(Values {
                password: Some("fixture-secret-123".into()),
                ..Values::default()
            })
            .unwrap();
        assert!(doc.save(doc.values.clone()).is_err());
        let bytes = fs::read(&saved.path).unwrap();
        saved.save(saved.values.clone()).unwrap();
        assert_eq!(fs::read(&saved.path).unwrap(), bytes);
        // 即使损坏后的口令仍有足够长度，也要在启动服务前拒绝。
        let mut altered = bytes.clone();
        *altered.last_mut().unwrap() ^= 1;
        for bad in [
            &bytes[..0],
            &bytes[..8],
            &bytes[..bytes.len() - 1],
            &altered[..],
        ] {
            fs::write(&saved.path, bad).unwrap();
            assert!(initialize(root.path(), root.path()).is_err());
            assert!(saved.save(Values::default()).is_err());
            assert_eq!(fs::read(&saved.path).unwrap(), bad);
        }
    }

    #[test]
    fn occupied_target_is_rejected_before_config_or_service_changes() {
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let values = Values {
            host: "127.0.0.1".into(),
            port: listener.local_addr().unwrap().port(),
            password: None,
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
        };
        assert!(preflight(&values, Some(&("0.0.0.0".into(), port))).is_ok());
    }

    #[test]
    fn failed_write_reports_a_form_error_without_creating_partial_config() {
        let root = tempfile::tempdir().unwrap();
        let blocked = root.path().join("不可写目录");
        let document = load(&blocked);
        fs::write(&blocked, b"existing").unwrap();
        assert_eq!(
            document.save(Values::default()).err().unwrap().field,
            Field::General
        );
        assert_eq!(fs::read(&blocked).unwrap(), b"existing");
    }
}
