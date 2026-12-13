//! 主题以当前用户为单位保存。系统通知只影响“跟随系统”，原生子控件通过窗口属性读取颜色，
//! 即使系统在布局中同步发送 WM_DRAWITEM，也不需要再次借用整个 Window。
use super::*;
use windows_sys::Win32::Graphics::Dwm::*;

const PERSONALIZE: &str = r"Software\Microsoft\Windows\CurrentVersion\Themes\Personalize";
const PREFERENCES: &str = r"Software\CodexRemote";

#[derive(Clone, Copy)]
pub(super) struct Palette {
    pub dark: bool,
    pub bg: u32,
    pub text: u32,
    pub muted: u32,
    pub field: u32,
    pub line: u32,
    pub accent: u32,
    pub purple: u32,
    pub red: u32,
    pub amber: u32,
    pub soft: u32,
    pub chip: u32,
}

pub(super) fn colors(dark: bool) -> Palette {
    if dark {
        Palette {
            dark,
            bg: 0x1b1b25,
            text: 0xf4f4fe,
            muted: 0xb1b1c9,
            field: 0x242432,
            line: 0x43435b,
            accent: 0xb8aaff,
            purple: 0x7059ef,
            red: 0xff848f,
            amber: 0xffc470,
            soft: 0x302c51,
            chip: 0x383857,
        }
    } else {
        Palette {
            dark,
            bg: 0xffffff,
            text: 0x1b1b2b,
            muted: 0x60637f,
            field: 0xffffff,
            line: 0xdedff0,
            accent: 0x6044ed,
            purple: 0x6650ed,
            red: 0xc13249,
            amber: 0xad6506,
            soft: 0xeeebff,
            chip: 0xf5f5fc,
        }
    }
}

pub(super) unsafe fn current(hwnd: HWND) -> Palette {
    colors(!GetPropW(hwnd, wide("remote-dark").as_ptr()).is_null())
}

unsafe fn preference(key: &str, value: &str) -> Option<u32> {
    let mut data = 0u32;
    let mut len = 4u32;
    let result = RegGetValueW(
        HKEY_CURRENT_USER,
        wide(key).as_ptr(),
        wide(value).as_ptr(),
        RRF_RT_REG_DWORD,
        null_mut(),
        (&mut data as *mut u32).cast(),
        &mut len,
    );
    (result == ERROR_SUCCESS).then_some(data)
}

pub(super) unsafe fn initialize(w: &mut Window) {
    // GUI 验收始终从确定的浅色开始，不读取或修改用户在正式程序中的外观选择。
    w.visual.theme = if cfg!(test) {
        LIGHT
    } else {
        match preference(PREFERENCES, "Appearance") {
            Some(1) => LIGHT,
            Some(2) => DARK,
            _ => FOLLOW,
        }
    };
    apply(w);
}

pub(super) unsafe fn select(w: &mut Window, mode: usize) {
    w.visual.theme = mode;
    if !cfg!(test) {
        let value: u32 = match mode {
            LIGHT => 1,
            DARK => 2,
            _ => 0,
        };
        if RegSetKeyValueW(
            HKEY_CURRENT_USER,
            wide(PREFERENCES).as_ptr(),
            wide("Appearance").as_ptr(),
            REG_DWORD,
            (&value as *const u32).cast(),
            4,
        ) != ERROR_SUCCESS
        {
            show_error("本次已切换外观，但无法保存到当前用户的偏好设置。");
        }
    }
    apply(w);
    w.layout();
}

pub(super) unsafe fn system_changed(w: &mut Window) {
    if w.visual.theme == FOLLOW && !w.combo.is_null() {
        apply(w);
        w.layout();
    }
}

/// 颜色刷随主题替换，先发布新句柄再释放旧资源，避免编辑框引用失效的 GDI 画刷。
unsafe fn apply(w: &mut Window) {
    let dark = match w.visual.theme {
        DARK => true,
        LIGHT => false,
        _ => preference(PERSONALIZE, "AppsUseLightTheme") == Some(0),
    };
    SetPropW(
        w.hwnd,
        wide("remote-dark").as_ptr(),
        dark as usize as HANDLE,
    );
    let dark_mode = dark as i32;
    DwmSetWindowAttribute(
        w.hwnd,
        DWMWA_USE_IMMERSIVE_DARK_MODE as u32,
        (&dark_mode as *const i32).cast(),
        4,
    );
    let field = colors(dark).field;
    let brush = CreateSolidBrush(field.swap_bytes() >> 8);
    let old = std::mem::replace(&mut w.visual.field_brush, brush);
    SetPropW(w.hwnd, wide("remote-field-brush").as_ptr(), brush);
    if !old.is_null() {
        DeleteObject(old);
    }
}
