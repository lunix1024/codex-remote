//! 两端控制台共用的手机地址偏好与默认网卡选择。磁盘只保留无口令的服务根地址。
use codex_remote::connection_qr::normalize_access_address;
use std::{fs, io::Write, path::Path};

#[derive(serde::Serialize, serde::Deserialize)]
struct StoredAddress {
    address: String,
}

/// 偏好跟随主机配置目录；与运行凭据分开保存且绝不保存 token。
fn preference_path(directory: &Path) -> std::path::PathBuf {
    directory.join(".runtime").join("connection-address.json")
}

pub(super) fn load(directory: &Path) -> std::result::Result<Option<String>, &'static str> {
    let bytes = match fs::read(preference_path(directory)) {
        Ok(bytes) => bytes,
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => return Ok(None),
        Err(_) => return Err("无法读取已保存的地址，请重新填写后保存。"),
    };
    let stored: StoredAddress =
        serde_json::from_slice(&bytes).map_err(|_| "已保存的地址格式有误，请重新填写后保存。")?;
    normalize_access_address(&stored.address).map(Some)
}

/// 同目录临时文件写完并落盘后再替换，保存失败时保留原地址和当前连接。
pub(super) fn save(directory: &Path, input: &str) -> std::result::Result<String, &'static str> {
    let address = normalize_access_address(input)?;
    let path = preference_path(directory);
    let parent = path.parent().ok_or("地址保存目录无效。")?;
    let temporary = parent.join(format!(".connection-address-{}.tmp", uuid::Uuid::new_v4()));
    let written = (|| -> std::io::Result<()> {
        fs::create_dir_all(parent)?;
        let bytes = serde_json::to_vec_pretty(&StoredAddress {
            address: address.clone(),
        })?;
        let mut file = fs::OpenOptions::new()
            .write(true)
            .create_new(true)
            .open(&temporary)?;
        file.write_all(&bytes)?;
        file.sync_all()?;
        drop(file);
        fs::rename(&temporary, &path)
    })();
    if written.is_err() {
        let _ = fs::remove_file(&temporary);
        return Err("无法保存地址，请检查程序目录是否可写。当前连接保持不变。");
    }
    Ok(address)
}

/// 手机通常使用局域网；优先常见私网地址，避免把虚拟网卡或回环放在默认位置。
pub(super) fn preferred_link_index(addresses: &[String]) -> usize {
    addresses
        .iter()
        .enumerate()
        .min_by_key(|(_, address)| {
            let host = url::Url::parse(address)
                .ok()
                .and_then(|url| url.host_str().map(str::to_owned))
                .unwrap_or_default();
            if host.starts_with("192.168.") {
                0
            } else if host.starts_with("10.") {
                1
            } else if host == "127.0.0.1" || host == "[::1]" {
                4
            } else {
                2
            }
        })
        .map(|(index, _)| index)
        .unwrap_or(0)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn address_preference_is_atomic_and_never_keeps_tokens() {
        let root = tempfile::tempdir().unwrap();
        assert_eq!(load(root.path()).unwrap(), None);
        save(
            root.path(),
            "https://remote.example.com:8443/index.html?token=old#token=older",
        )
        .unwrap();
        assert_eq!(
            load(root.path()).unwrap().as_deref(),
            Some("https://remote.example.com:8443/")
        );
        let bytes = fs::read_to_string(preference_path(root.path())).unwrap();
        assert!(!bytes.contains("token"));
        assert!(!bytes.contains("old"));
        save(root.path(), "http://203.0.113.8:18080").unwrap();
        assert_eq!(
            load(root.path()).unwrap().as_deref(),
            Some("http://203.0.113.8:18080/")
        );
        let original = fs::read(preference_path(root.path())).unwrap();
        assert!(save(root.path(), "https://remote.example.com/prefix").is_err());
        assert_eq!(fs::read(preference_path(root.path())).unwrap(), original);
    }

    #[test]
    fn corrupt_and_unwritable_preferences_report_actionable_errors() {
        let root = tempfile::tempdir().unwrap();
        fs::create_dir(root.path().join(".runtime")).unwrap();
        fs::write(preference_path(root.path()), b"invalid").unwrap();
        assert!(load(root.path()).unwrap_err().contains("格式"));
        // 将父目录的位置换成普通文件，稳定模拟不可写路径，而不改动系统权限。
        let blocked = tempfile::tempdir().unwrap();
        fs::write(blocked.path().join(".runtime"), b"blocked").unwrap();
        assert!(save(blocked.path(), "https://remote.example.com")
            .unwrap_err()
            .contains("保持不变"));
    }

    #[test]
    fn phone_link_defaults_to_lan_before_vpn_or_loopback() {
        let links = [
            "http://127.0.0.1:3210/#token=fixture",
            "http://10.10.10.1:3210/#token=fixture",
            "http://192.168.1.10:3210/#token=fixture",
        ]
        .map(str::to_owned);
        assert_eq!(preferred_link_index(&links), 2);
        assert_eq!(preferred_link_index(&links[..2]), 1);
    }
}
