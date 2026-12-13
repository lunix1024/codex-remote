//! 自定义手机访问地址的原生编辑页。保存的是去掉口令的根地址，不修改监听配置或重启服务。
//! 本机候选地址始终保留；每轮服务就绪时用新口令重建映射地址，停止时随普通连接一起撤下。

use super::*;
use crate::host_links::{load, save};
use codex_remote::connection_qr::{custom_connection_link, normalize_access_address};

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
    // 下拉菜单末项只用作打开编辑器，不能传入二维码编码器或剪贴板。
    if !w.addresses.is_empty() {
        let label = if w.address.base.is_some() {
            "编辑自定义地址…"
        } else {
            "自定义地址…"
        };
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
    if let Some(base) = &w.address.selected_base {
        if let Some(index) = w
            .addresses
            .iter()
            .position(|link| normalize_access_address(link).as_ref() == Ok(base))
        {
            SendMessageW(w.combo, CB_SETCURSEL, index, 0);
        }
    }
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
    SetFocus(w.combo);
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
