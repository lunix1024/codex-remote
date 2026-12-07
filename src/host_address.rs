//! 自定义手机访问地址的原生编辑页。保存的是去掉口令的根地址，不修改监听配置或重启服务。
//! 本机候选地址始终保留；每轮服务就绪时用新口令重建映射地址，停止时随普通连接一起撤下。

use super::*;
use codex_remote::connection_qr::{custom_connection_link, normalize_access_address};
use std::{fs, io::Write};

pub(super) const OPEN: usize = 128;
pub(super) const INPUT: usize = 129;
pub(super) const SAVE: usize = 130;
pub(super) const CANCEL: usize = 131;
pub(super) const MESSAGE: i32 = 265;

#[derive(Default)]
pub(super) struct State {
    base: Option<String>,
    selected_base: Option<String>,
    initialized: bool,
    pub custom_index: Option<usize>,
    pub error: bool,
    load_error: Option<&'static str>,
}

#[derive(serde::Serialize, serde::Deserialize)]
struct StoredAddress {
    address: String,
}

/// 偏好跟随 EXE 目录，便携安装互不覆盖；与运行凭据分开保存且绝不保存 token。
fn preference_path(directory: &Path) -> std::path::PathBuf {
    directory.join(".runtime").join("connection-address.json")
}

fn load(directory: &Path) -> std::result::Result<Option<String>, &'static str> {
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
fn save(directory: &Path, input: &str) -> std::result::Result<String, &'static str> {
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

/// 延后到首次就绪或打开编辑页才读取，原生验收可先换到隔离目录，不触碰真实偏好。
pub(super) fn restore(w: &mut Window) {
    if w.address.initialized {
        return;
    }
    w.address.initialized = true;
    match load(&w.form.directory) {
        Ok(base) => {
            w.address.selected_base = base.clone();
            w.address.base = base;
        }
        Err(message) => w.address.load_error = Some(message),
    }
}

/// 仅在保存或收到新服务链接时重建列表；不保留上一轮任何包含口令的链接。
pub(super) unsafe fn rebuild(w: &mut Window) {
    restore(w);
    if let Some(index) = w.address.custom_index.take() {
        w.addresses.remove(index);
    }
    if let (Some(base), Some(current)) = (&w.address.base, w.addresses.first()) {
        match custom_connection_link(base, current) {
            Ok(link) => {
                w.address.custom_index = Some(w.addresses.len());
                w.addresses.push(link);
            }
            Err(message) => w.address.load_error = Some(message),
        }
    }
    SendMessageW(w.combo, CB_RESETCONTENT, 0, 0);
    for link in &w.addresses {
        // 列表只展示去掉口令的地址，完整链接仍交给隐藏的只读编辑框负责复制。
        let label = normalize_access_address(link).unwrap_or_default();
        SendMessageW(w.combo, CB_ADDSTRING, 0, wide(label).as_ptr() as isize);
    }
    // 只记住无口令的选择以匹配新一轮链接；原网卡消失时，从本机候选中重新选择。
    // 默认排序排除追加的映射地址，避免只有回环网卡时意外切回公网入口。
    let selected = w
        .address
        .selected_base
        .as_ref()
        .and_then(|base| {
            w.addresses
                .iter()
                .position(|link| normalize_access_address(link).as_ref() == Ok(base))
        })
        .unwrap_or_else(|| {
            let local_count = w.address.custom_index.unwrap_or(w.addresses.len());
            preferred_link_index(&w.addresses[..local_count])
        });
    SendMessageW(w.combo, CB_SETCURSEL, selected, 0);
    w.select_link();
}

/// 手动切回本机地址后，本轮重启优先恢复该地址；下次打开 EXE 默认使用保存的映射地址。
pub(super) fn selected(w: &mut Window, index: usize) {
    w.address.selected_base = w
        .addresses
        .get(index)
        .and_then(|link| normalize_access_address(link).ok());
}

pub(super) unsafe fn open(w: &mut Window) {
    restore(w);
    form::conceal(w);
    SetWindowTextW(
        GetDlgItem(w.hwnd, INPUT as i32),
        wide(w.address.base.as_deref().unwrap_or("")).as_ptr(),
    );
    w.address.error = false;
    message(
        w,
        w.address.load_error.unwrap_or(""),
        w.address.load_error.is_some(),
    );
    w.visual.navigate(visual::Page::CustomAddress);
    w.layout();
    SetFocus(GetDlgItem(w.hwnd, INPUT as i32));
}

pub(super) unsafe fn apply(w: &mut Window) {
    if w.closing || w.visual.page != visual::Page::CustomAddress {
        return;
    }
    let field = GetDlgItem(w.hwnd, INPUT as i32);
    let mut buffer = vec![0u16; GetWindowTextLengthW(field) as usize + 1];
    let length = GetWindowTextW(field, buffer.as_mut_ptr(), buffer.len() as i32);
    let input = String::from_utf16_lossy(&buffer[..length as usize]);
    match save(&w.form.directory, &input) {
        Ok(base) => {
            w.address.selected_base = Some(base.clone());
            w.address.base = Some(base);
            w.address.error = false;
            w.address.load_error = None;
            rebuild(w);
            back(w);
        }
        Err(error) => {
            w.address.error = true;
            message(w, error, true);
            InvalidateRect(w.hwnd, null(), 0);
            SetFocus(field);
        }
    }
}

pub(super) unsafe fn back(w: &mut Window) {
    w.visual.navigate(visual::Page::Connection);
    w.layout();
    SetFocus(GetDlgItem(w.hwnd, OPEN as i32));
}

pub(super) unsafe fn input_changed(w: &mut Window, notification: usize) {
    if notification == EN_CHANGE as usize && w.address.error {
        w.address.error = false;
        message(w, "", false);
        InvalidateRect(w.hwnd, null(), 0);
    } else if matches!(notification as u32, EN_SETFOCUS | EN_KILLFOCUS) {
        InvalidateRect(w.hwnd, null(), 0);
    }
}

unsafe fn message(w: &Window, text: &str, error: bool) {
    visual::address_message(w, text, error);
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
}
