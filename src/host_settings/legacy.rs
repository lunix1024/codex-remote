//! 一次性升级兼容。旧文件只读，解析出错时阻止自动监听，避免用默认地址或随机口令替代用户设置。
use super::{read_file, Failure, Field, Path, Result, Values};
use serde::Deserialize;

/// 只接受旧版认可的字段和类型，防止拼写失误、重复键或 null 静默改变监听范围。
/// 说明文字与已退役的布尔选项只做类型检查，不会写入用户目录。
#[derive(Default, Deserialize)]
#[serde(default, deny_unknown_fields)]
struct Previous {
    #[serde(deserialize_with = "present")]
    host: Option<String>,
    #[serde(deserialize_with = "present")]
    port: Option<u16>,
    #[serde(deserialize_with = "present")]
    password: Option<String>,
    check: bool,
    help: bool,
    #[serde(rename = "pause")]
    _pause: bool,
    #[serde(rename = "web")]
    _web: bool,
    #[serde(rename = "open")]
    _open: bool,
    #[serde(rename = "host_desc")]
    _host_desc: String,
    #[serde(rename = "port_desc")]
    _port_desc: String,
    #[serde(rename = "password_desc")]
    _password_desc: String,
    #[serde(rename = "pause_desc")]
    _pause_desc: String,
    #[serde(rename = "check_desc")]
    _check_desc: String,
    #[serde(rename = "help_desc")]
    _help_desc: String,
    #[serde(rename = "web_desc")]
    _web_desc: String,
    #[serde(rename = "open_desc")]
    _open_desc: String,
}

/// 只有缺失的字段能沿用默认值，显式给出的字段必须能还原成对应类型。
fn present<'de, D: serde::Deserializer<'de>, T: Deserialize<'de>>(
    deserializer: D,
) -> std::result::Result<Option<T>, D::Error> {
    T::deserialize(deserializer).map(Some)
}

pub(super) fn import(directory: &Path) -> Result<(Values, bool)> {
    let defaults = Values::default();
    let Some(bytes) = read_file(&directory.join("codex-remote.json"))? else {
        return Ok((defaults, true));
    };
    let invalid = || {
        Failure::new(
            Field::General,
            "无法导入旧版设置。请在连接配置中确认并保存监听地址、端口和口令。",
        )
    };
    // Windows 记事本可能插入 UTF-8 BOM。任何错误都不向窗口回显原文件或口令。
    let bytes = bytes.strip_prefix(b"\xef\xbb\xbf").unwrap_or(&bytes);
    let old: Previous = serde_json::from_slice(bytes).map_err(|_| invalid())?;
    let values = Values {
        host: old.host.unwrap_or(defaults.host),
        port: old.port.unwrap_or(defaults.port),
        password: old.password,
    }
    .checked()
    .map_err(|_| invalid())?;
    // 诊断用户原本没有提供可访问的服务，迁移这一次先停在窗口中等待主动启动。
    Ok((values, !old.check && !old.help))
}

/// 手机显示地址独立于监听设置。只迁移无口令的合法根地址，不覆盖已有偏好。
/// 旧版 Mac 的用户目录与新版相同，也需要把子目录里的旧地址读出一次。
pub(super) fn import_address(directory: &Path, previous: &Path) {
    #[derive(Deserialize)]
    struct Address {
        address: String,
    }
    if !matches!(crate::host_links::load(directory), Ok(None)) {
        return;
    }
    let path = previous.join(".runtime").join("connection-address.json");
    if let Ok(Some(bytes)) = read_file(&path) {
        if let Ok(old) = serde_json::from_slice::<Address>(&bytes) {
            let _ = crate::host_links::save(directory, &old.address);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::super::{initialize, Document, FILE_NAME};
    use super::*;
    use std::fs;

    #[test]
    fn migrates_only_connection_values_once_and_preserves_the_source() {
        let old = tempfile::tempdir().unwrap();
        let new = tempfile::tempdir().unwrap();
        let path = old.path().join("codex-remote.json");
        let content = concat!(
            "\u{feff}",
            r#"{"host":"127.0.0.1","port":4361,"password":" fixture-中文-123 ",
            "host_desc":"旧说明","pause":true,"help":false,"web":true,"open":false}"#
        );
        fs::write(&path, content).unwrap();
        std::fs::create_dir(old.path().join(".runtime")).unwrap();
        fs::write(
            old.path().join(".runtime/connection-address.json"),
            r#"{"address":"https://remote.example/#token=previous"}"#,
        )
        .unwrap();
        let (values, start) = initialize(new.path(), old.path()).unwrap();
        assert!(start);
        assert_eq!(values.host, "127.0.0.1");
        assert_eq!(values.port, 4361);
        assert_eq!(values.password.as_deref(), Some(" fixture-中文-123 "));
        assert_eq!(fs::read_to_string(&path).unwrap(), content);
        assert_eq!(
            crate::host_links::load(new.path()).unwrap().as_deref(),
            Some("https://remote.example/")
        );
        assert!(!new.path().join("codex-remote.json").exists());
        fs::write(&path, b"broken backup").unwrap();
        assert!(initialize(new.path(), old.path()).unwrap().0 == values);
    }

    #[test]
    fn diagnostic_flags_only_suppress_first_automatic_start() {
        for content in [r#"{"check":true}"#, r#"{"help":true}"#] {
            let dir = tempfile::tempdir().unwrap();
            fs::write(dir.path().join("codex-remote.json"), content).unwrap();
            let (values, start) = initialize(dir.path(), dir.path()).unwrap();
            assert!(!start && values == Values::default());
            assert!(initialize(dir.path(), dir.path()).unwrap().1);
        }
    }

    #[test]
    fn malformed_old_file_never_falls_back_to_a_public_listener() {
        let dir = tempfile::tempdir().unwrap();
        for bad in [
            r#"{"host":null}"#,
            r#"{"prot":123}"#,
            r#"{"port":0}"#,
            r#"{"port":1,"port":2}"#,
            r#"{"password":"secret"}"#,
            r#"{"password":null}"#,
            r#"{"password":""}"#,
            r#"{"check":"false"}"#,
            r#"{"host_desc":true}"#,
            "{",
        ] {
            fs::write(dir.path().join("codex-remote.json"), bad).unwrap();
            let error = initialize(dir.path(), dir.path()).err().unwrap();
            assert!(!error.message.contains("secret"));
            assert!(!dir.path().join(FILE_NAME).exists());
        }
        // 原文件不可导入时仍允许从窗口显式保存新设置，避免每次启动都重复报错。
        let doc = Document::load(dir.path()).unwrap();
        doc.save(Values {
            host: "127.0.0.1".into(),
            ..Values::default()
        })
        .unwrap();
        assert_eq!(
            initialize(dir.path(), dir.path()).unwrap().0.host,
            "127.0.0.1"
        );
    }
}
