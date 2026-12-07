//! 主机窗口的视觉与交互层。保留原生控件的键盘和可访问名称，使用抗锯齿绘制统一外观。
//! 连接与偏好设置是两个一级页面；配置、自定义地址与二维码放大提供返回入口，错误就地展示。

use super::*;
use std::result::Result::Ok;
use std::time::Instant;
use windows_sys::Win32::{
    Graphics::{Dwm::*, GdiPlus::*},
    UI::Input::KeyboardAndMouse::{
        GetFocus, IsWindowEnabled, SetFocus, TrackMouseEvent, TME_LEAVE, TRACKMOUSEEVENT,
    },
};

// 与手机 RemoteTheme 使用相同的雾蓝主色、浅色面板和三段渐变；所有颜色集中管理。
// 绘制时分别转换为 GDI 的 COLORREF 和 GDI+ 的 ARGB，不改变品牌图标本身。
const BG: u32 = 0xF1F3FC;
const CARD: u32 = 0xFAFBFF;
const HERO: u32 = 0xF5F7FF;
const FIELD: u32 = 0xF0F3FC;
const BORDER: u32 = 0xD5DFF0;
const TEXT: u32 = 0x26334B;
const MUTED: u32 = 0x62708A;
const ACCENT: u32 = 0x4F68B0;
const GREEN: u32 = 0x287F6B;
const RED: u32 = 0xAD4D56;
const AMBER: u32 = 0x946A2F;

#[derive(Clone, Copy, Default, PartialEq, Eq)]
pub(super) enum Page {
    #[default]
    Connection,
    Preferences,
    Configuration,
    CustomAddress,
    QrCode,
}

pub(super) struct VisualState {
    pub page: Page,
    pub autorun: bool,
    pub copied_until: Option<Instant>,
    pub motion: bool,
    pub header_icon: HICON,
    pub small_font: HFONT,
    pub mono_font: HFONT,
    pub section_font: HFONT,
    pub button_font: HFONT,
    pub field_brush: HBRUSH,
    pub qr: Option<codex_remote::connection_qr::ConnectionQr>,
    pub qr_message: String,
    token: usize,
    started: Instant,
}

impl Default for VisualState {
    fn default() -> Self {
        Self {
            page: Page::Connection,
            autorun: false,
            copied_until: None,
            motion: true,
            header_icon: null_mut(),
            small_font: null_mut(),
            mono_font: null_mut(),
            section_font: null_mut(),
            button_font: null_mut(),
            field_brush: null_mut(),
            qr: None,
            qr_message: "服务就绪后显示连接二维码".into(),
            token: 0,
            started: Instant::now(),
        }
    }
}

impl VisualState {
    /// 两个一级页直接切换；配置草稿独立保留，导航不触发配置重载或服务启停。
    pub fn navigate(&mut self, page: Page) {
        self.page = page;
    }
}

impl Drop for VisualState {
    fn drop(&mut self) {
        unsafe {
            for font in [
                self.small_font,
                self.mono_font,
                self.section_font,
                self.button_font,
            ] {
                if !font.is_null() {
                    DeleteObject(font);
                }
            }
            if !self.header_icon.is_null() {
                DestroyIcon(self.header_icon);
            }
            if !self.field_brush.is_null() {
                DeleteObject(self.field_brush);
            }
            if self.token != 0 {
                GdiplusShutdown(self.token);
            }
        }
    }
}

pub(super) unsafe fn initialize(w: &mut Window) {
    let input = GdiplusStartupInput {
        GdiplusVersion: 1,
        DebugEventCallback: 0,
        SuppressBackgroundThread: 0,
        SuppressExternalCodecs: 0,
    };
    GdiplusStartup(&mut w.visual.token, &input, null_mut());
    w.visual.field_brush = CreateSolidBrush(colorref(FIELD));
    SetPropW(
        w.hwnd,
        wide("remote-field-brush").as_ptr(),
        w.visual.field_brush,
    );
    let mut animations = 1i32;
    SystemParametersInfoW(
        SPI_GETCLIENTAREAANIMATION,
        0,
        (&mut animations as *mut i32).cast(),
        0,
    );
    w.visual.motion = animations != 0;
    w.dpi = GetDpiForWindow(w.hwnd).max(96);
    w.refresh_shell_icons();
    w.font = make_font(w.px(14), 400);
    w.title_font = make_font(w.px(22), 600);
    w.heading_font = make_font(w.px(30), 600);
    w.visual.small_font = make_font(w.px(12), 400);
    w.visual.section_font = make_font(w.px(18), 600);
    w.visual.button_font = make_font(w.px(15), 600);
    w.visual.mono_font = make_font(w.px(17), 500);
    w.visual.header_icon = brand_icon(w.px(48) as u32).unwrap_or(null_mut());

    // 标题栏沿用手机雾蓝底色；系统仍负责拖动、缩放、窗口菜单与辅助功能。
    let dark = 0i32;
    DwmSetWindowAttribute(
        w.hwnd,
        DWMWA_USE_IMMERSIVE_DARK_MODE as u32,
        (&dark as *const i32).cast(),
        4,
    );
    let caption = colorref(0xDCE6FF);
    DwmSetWindowAttribute(
        w.hwnd,
        DWMWA_CAPTION_COLOR as u32,
        (&caption as *const u32).cast(),
        4,
    );
    let caption_text = colorref(TEXT);
    DwmSetWindowAttribute(
        w.hwnd,
        DWMWA_TEXT_COLOR as u32,
        (&caption_text as *const u32).cast(),
        4,
    );

    label(w, 202, "Codex Remote", w.title_font);
    label(w, 203, "你的工作，随时接续。", w.visual.small_font);
    w.status = label(w, 204, "正在准备连接", w.heading_font);
    w.detail = label(w, 205, "正在连接电脑上的 Codex App…", w.font);
    label(w, 213, "主机状态", w.visual.small_font);
    label(w, 206, "连接手机", w.visual.section_font);
    label(w, 207, "打开手机 App，选择扫码连接或扫码添加", w.font);
    label(
        w,
        209,
        "二维码包含访问口令，请勿分享。",
        w.visual.small_font,
    );
    label(w, 214, "本机设备", w.visual.small_font);
    let name = hostname::get()
        .unwrap_or_default()
        .to_string_lossy()
        .into_owned();
    label(
        w,
        215,
        if name.is_empty() {
            "我的电脑"
        } else {
            &name
        },
        w.visual.section_font,
    );
    label(w, 216, "保持电脑开机并联网。", w.font);
    label(w, 217, "手机即可随时接入。", w.visual.small_font);
    label(w, 218, "点击二维码可放大", w.visual.small_font);
    w.notice = label(w, 210, "", w.font);
    label(w, 219, "偏好设置", w.title_font);
    label(w, 220, "按你的习惯，让连接保持就绪。", w.font);
    label(w, 221, "开机启动", w.visual.section_font);
    label(w, 222, "登录 Windows 后自动运行并收起到托盘", w.font);
    label(w, 223, "关闭窗口时", w.visual.section_font);
    label(w, 224, "继续在托盘运行，随时从托盘恢复窗口", w.font);
    label(w, 225, "后台常驻", w.visual.small_font);
    label(w, 226, "连接配置", w.visual.section_font);
    label(w, 227, "管理监听地址、端口与访问口令", w.font);
    label(
        w,
        228,
        "在应用内修改，保存并一键重启服务。",
        w.visual.small_font,
    );
    label(
        w,
        229,
        &format!("Codex Remote  ·  {}", env!("CARGO_PKG_VERSION")),
        w.visual.small_font,
    );
    w.start = button(w, START, "启动服务");
    w.stop_button = button(w, STOP, "停止服务");
    button(w, HIDE, "收起到托盘");
    w.copy = button(w, COPY, "复制连接链接");
    button(w, QR, "点击放大连接二维码");
    EnableWindow(GetDlgItem(w.hwnd, QR as i32), 0);
    button(w, HOME, "连接");
    button(w, SETTINGS, "偏好设置");
    button(w, BACK, "返回偏好设置");
    button(w, CONFIG, "编辑连接配置");
    button(w, QUIT, "退出程序");
    button(w, REPAIR, "一键修复");
    button(w, CONFIRM_REPAIR, "确认重启");
    button(w, CANCEL_REPAIR, "取消");
    button(w, CONNECTION_SETTINGS, "连接设置");
    button(w, address::OPEN, "自定义地址");
    button(w, address::SAVE, "保存并使用");
    button(w, address::CANCEL, "取消");
    label(w, 260, "自定义访问地址", w.title_font);
    label(
        w,
        261,
        "填写手机实际访问的映射域名或 IP，可包含对外端口。",
        w.font,
    );
    label(w, 262, "对外访问地址", w.font);
    label(
        w,
        263,
        "例如 https://remote.example.com 或 http://203.0.113.8:18080",
        w.visual.small_font,
    );
    label(
        w,
        264,
        "自动使用当前访问口令，无需手动拼接到地址。",
        w.visual.small_font,
    );
    label(w, address::MESSAGE as usize, "", w.visual.small_font);
    label(
        w,
        266,
        "记住此地址，下次启动时沿用；服务重启后自动更新口令。",
        w.visual.small_font,
    );
    // 地址使用真正的原生编辑控件，保留选中、粘贴、长地址横向滚动和辅助技术支持。
    let address_field = w.control(
        "EDIT",
        "",
        WS_TABSTOP | ES_AUTOHSCROLL as u32,
        address::INPUT,
    );
    SendMessageW(address_field, EM_SETLIMITTEXT, 2048, 0);
    SendMessageW(
        address_field,
        EM_SETCUEBANNER,
        1,
        wide("https://remote.example.com:8443").as_ptr() as isize,
    );
    SetPropW(address_field, wide("remote-font").as_ptr(), w.font);
    w.autostart = button(w, AUTOSTART, "开机启动：已关闭");
    // 配置使用真正的原生输入控件，保留选中、复制、粘贴和键盘导航能力。
    // 口令默认遮挡，页面切换后自动恢复遮挡。
    label(w, 239, "连接配置", w.title_font);
    label(
        w,
        238,
        "保存后自动重启连接服务，电脑上的任务继续运行。",
        w.font,
    );
    for (id, title) in [
        (240, "监听地址"),
        (241, "端口"),
        (242, "固定访问口令（可选）"),
        (247, "网页访问"),
        (249, "启动时打开网页"),
    ] {
        label(w, id, title, w.font);
    }
    for (id, title) in [
        (245, "所有网卡：0.0.0.0；仅本机：127.0.0.1。"),
        (246, "留空时，每次启动生成新口令；固定口令至少 12 个字符。"),
        (248, "允许使用浏览器连接此主机"),
        (250, "开启网页访问后可用"),
        (form::MESSAGE as usize, ""),
    ] {
        label(w, id, title, w.visual.small_font);
    }
    for (id, style) in [
        (form::HOST, 0),
        (form::PORT, ES_NUMBER as u32),
        (form::PASSWORD, ES_PASSWORD as u32),
    ] {
        let field = w.control("EDIT", "", WS_TABSTOP | ES_AUTOHSCROLL as u32 | style, id);
        SendMessageW(
            field,
            EM_SETLIMITTEXT,
            if id == form::PASSWORD { 512 } else { 256 },
            0,
        );
        SetPropW(field, wide("remote-font").as_ptr(), w.font);
    }
    for (id, title) in [
        (form::REVEAL, "显示"),
        (form::WEB, "网页访问：已关闭"),
        (form::OPEN, "启动时打开网页：已关闭"),
        (form::SAVE, "保存并重启服务"),
        (form::RELOAD, "重新加载"),
    ] {
        button(w, id, title);
    }
    form::conceal(w);
    form::sync(w);
    match autostart_enabled() {
        Ok(enabled) => set_autorun(w, enabled),
        Err(_) => {
            // 读取失败直接标在相关设置处，避免只在独立记录页留下用户看不到的提示。
            SetWindowTextW(
                GetDlgItem(w.hwnd, 222),
                wide("无法读取开机启动状态，请重新打开程序后重试。").as_ptr(),
            );
            SetPropW(
                GetDlgItem(w.hwnd, 222),
                wide("remote-color").as_ptr(),
                RED as usize as HANDLE,
            );
            EnableWindow(w.autostart, 0);
        }
    }
    w.combo = w.control(
        "COMBOBOX",
        "",
        WS_TABSTOP
            | WS_VSCROLL
            | CBS_DROPDOWNLIST as u32
            | CBS_OWNERDRAWFIXED as u32
            | CBS_HASSTRINGS as u32,
        LINKS,
    );
    SendMessageW(w.combo, WM_SETFONT, w.visual.mono_font as usize, 1);
    SendMessageW(w.combo, CB_SETITEMHEIGHT, usize::MAX, w.px(42) as isize);
    SendMessageW(w.combo, CB_SETITEMHEIGHT, 0, w.px(38) as isize);
    SetWindowSubclass(w.combo, Some(control_proc), 1, 0);
    SetPropW(w.combo, wide("remote-font").as_ptr(), w.visual.mono_font);
    // 完整链接仅供复制，不在默认页面展示口令；隐藏编辑框仍负责 Unicode 剪贴板。
    w.link = w.control("EDIT", "", ES_READONLY as u32 | ES_AUTOHSCROLL as u32, 208);
    EnableWindow(w.copy, 0);
    EnableWindow(w.combo, 0);
    SetTimer(w.hwnd, 1, 100, None);
    let mut work: RECT = std::mem::zeroed();
    SystemParametersInfoW(SPI_GETWORKAREA, 0, (&mut work as *mut RECT).cast(), 0);
    let height = if work.bottom > work.top {
        w.px(690).min((work.bottom - work.top - 24).max(w.px(660)))
    } else {
        w.px(690)
    };
    SetWindowPos(
        w.hwnd,
        null_mut(),
        0,
        0,
        w.px(920),
        height,
        SWP_NOMOVE | SWP_NOZORDER,
    );
    layout(w);
}

unsafe fn label(w: &Window, id: usize, text: &str, font: HFONT) -> HWND {
    let handle = w.control("STATIC", text, SS_OWNERDRAW, id);
    SendMessageW(handle, WM_SETFONT, font as usize, 0);
    SetPropW(handle, wide("remote-font").as_ptr(), font);
    handle
}

unsafe fn button(w: &Window, id: usize, text: &str) -> HWND {
    let handle = w.control("BUTTON", text, WS_TABSTOP | BS_OWNERDRAW as u32, id);
    SetWindowSubclass(handle, Some(control_proc), 1, 0);
    let font = if matches!(id, COPY | START | form::SAVE | address::SAVE) {
        w.visual.button_font
    } else {
        w.font
    };
    SendMessageW(handle, WM_SETFONT, font as usize, 0);
    SetPropW(handle, wide("remote-font").as_ptr(), font);
    SetPropW(
        handle,
        wide("remote-motion").as_ptr(),
        w.visual.motion as usize as HANDLE,
    );
    handle
}

/// 页面切换使用同一窗口，不重新启动服务；隐藏页面的控件也退出 Tab 顺序。
pub(super) unsafe fn layout(w: &Window) {
    let (width, height) = dimensions(w);
    let focused = GetFocus();
    let mut child = GetWindow(w.hwnd, GW_CHILD);
    while !child.is_null() {
        ShowWindow(child, SW_HIDE);
        child = GetWindow(child, GW_HWNDNEXT);
    }
    let place = |id: usize, x, y, cw, ch| {
        let handle = GetDlgItem(w.hwnd, id as i32);
        MoveWindow(handle, w.px(x), w.px(y), w.px(cw), w.px(ch), 0);
        ShowWindow(handle, SW_SHOWNA);
    };
    place(202, 88, 22, 260, 30);
    place(203, 89, 56, 260, 19);
    // 一级导航保持简短；编辑和放大页面提供返回入口，一级页面不附加多余返回路径。
    place(HOME, width - 288, 29, 108, 38);
    place(SETTINGS, width - 166, 29, 138, 38);
    let top = 112;
    if w.visual.page == Page::Configuration {
        SetWindowTextW(
            GetDlgItem(w.hwnd, BACK as i32),
            wide("返回偏好设置").as_ptr(),
        );
        place(BACK, 28, top, 166, 38);
    }
    match w.visual.page {
        Page::Connection => {
            // 二维码和连接操作共用一张宽卡片，最小窗口也能保持码面与文字分离。
            let cy = 290;
            let cw = width - 56;
            let ch = (height - 82 - cy - 16).max(230);
            let qr_size = (ch - 86).clamp(144, 200);
            let right = 284;
            place(213, 52, top + 23, cw - 20, 20);
            place(204, 52, top + 52, width - 360, 42);
            place(205, 52, top + 104, width - 360, 42);
            if w.connection.phase == connection::Phase::ConfirmRestart {
                place(CONFIRM_REPAIR, width - 292, top + 108, 156, 36);
                place(CANCEL_REPAIR, width - 124, top + 108, 84, 36);
            } else if w.connection.action_available() {
                if w.connection.fault() {
                    place(REPAIR, width - 292, top + 108, 120, 36);
                    place(CONNECTION_SETTINGS, width - 160, top + 108, 120, 36);
                } else {
                    place(REPAIR, width - 264, top + 108, 168, 36);
                }
            }
            place(206, 52, cy + 22, 210, 26);
            place(QR, 52, cy + 60, qr_size, qr_size);
            place(218, 52, cy + 66 + qr_size, 210, 16);
            place(215, right, cy + 22, width - right - 52, 26);
            place(207, right, cy + 60, width - right - 52, 23);
            place(LINKS, right, cy + 96, width - right - 52, 210);
            // 主操作保持在左侧，自定义入口使用次级按钮；最小窗口中两者仍有独立点击范围。
            place(COPY, right, cy + 152, width - right - 204, 44);
            place(address::OPEN, width - 192, cy + 152, 140, 44);
            place(209, right, cy + ch - 32, width - right - 52, 20);
            place(HIDE, width - 320, height - 66, 150, 36);

            place(
                if w.stop.is_some() { STOP } else { START },
                width - 160,
                height - 66,
                132,
                36,
            );
            if w.visual.copied_until.is_some() {
                ShowWindow(GetDlgItem(w.hwnd, 209), SW_HIDE);
                place(210, right, cy + ch - 32, width - right - 52, 20);
            }
        }
        Page::QrCode => {
            SetWindowTextW(
                GetDlgItem(w.hwnd, BACK as i32),
                wide("返回连接首页").as_ptr(),
            );
            place(BACK, 28, top, 166, 38);
            place(206, 216, top, width - 244, 32);
            let size = (width - 104).min(height - 260);
            place(QR, (width - size) / 2, 180, size, size);
            place(209, 52, height - 58, width - 104, 24);
        }
        Page::CustomAddress => {
            SetWindowTextW(
                GetDlgItem(w.hwnd, BACK as i32),
                wide("返回连接首页").as_ptr(),
            );
            place(BACK, 28, top, 166, 38);
            place(260, 216, top, width - 244, 32);
            place(261, 52, 220, width - 104, 24);
            place(262, 52, 272, width - 104, 22);
            place(address::INPUT, 64, 313, width - 128, 24);
            place(263, 52, 358, width - 104, 20);
            // 校验提示紧邻输入框，错误时保留草稿；提示区预留高度，不挤动底部按钮。
            place(address::MESSAGE as usize, 52, 390, width - 104, 40);
            place(264, 52, 442, width - 104, 20);
            place(266, 52, 480, width - 104, 20);
            place(address::CANCEL, width - 330, height - 138, 96, 42);
            place(address::SAVE, width - 222, height - 138, 170, 42);
        }
        Page::Preferences => {
            place(219, 28, top, width - 56, 32);
            place(220, 28, top + 42, width - 56, 23);
            place(221, 52, top + 102, width - 220, 26);
            place(222, 52, top + 138, width - 220, 24);
            place(AUTOSTART, width - 122, top + 119, 64, 34);
            place(223, 52, top + 198, width - 220, 26);
            place(224, 52, top + 234, width - 220, 24);
            place(225, width - 126, top + 218, 80, 22);
            place(226, 52, top + 306, width - 260, 28);
            place(227, 52, top + 342, width - 260, 23);
            place(CONFIG, width - 222, top + 314, 166, 42);
            place(228, 52, top + 378, width - 104, 20);
            place(229, 28, height - 57, width - 240, 22);
            place(QUIT, width - 158, height - 66, 130, 36);
        }
        Page::Configuration => {
            place(239, 216, top, width - 244, 32);
            place(238, 28, 154, width - 56, 24);
            place(240, 52, 220, width - 328, 22);
            place(241, width - 252, 220, 200, 22);
            place(form::HOST, 64, 255, width - 352, 24);
            place(form::PORT, width - 240, 255, 176, 24);
            place(245, 52, 294, width - 104, 20);
            place(242, 52, 330, width - 104, 22);
            place(form::PASSWORD, 64, 363, width - 236, 24);
            place(form::REVEAL, width - 148, 356, 96, 38);
            place(246, 52, 402, width - 104, 20);
            let middle = width / 2;
            place(247, 52, 442, middle - 150, 22);
            place(248, 52, 476, middle - 70, 20);
            place(form::WEB, middle - 84, 440, 64, 34);
            place(249, middle + 20, 442, middle - 160, 22);
            place(250, middle + 20, 476, middle - 72, 20);
            place(form::OPEN, width - 116, 440, 64, 34);
            place(form::MESSAGE as usize, 28, height - 103, width - 56, 24);
            place(form::RELOAD, 28, height - 66, 150, 40);
            place(form::SAVE, width - 244, height - 66, 216, 40);
        }
    }
    // 标签通过属性提供选中态，绘制函数无需借用窗口状态，避免 Win32 重入时的别名引用。
    for (id, active) in [
        (
            HOME,
            matches!(
                w.visual.page,
                Page::Connection | Page::QrCode | Page::CustomAddress
            ),
        ),
        (
            SETTINGS,
            matches!(w.visual.page, Page::Preferences | Page::Configuration),
        ),
    ] {
        SetPropW(
            GetDlgItem(w.hwnd, id as i32),
            wide("remote-selected").as_ptr(),
            active as usize as HANDLE,
        );
    }
    // Win32 的 Tab 顺序按子窗口 Z 顺序计算，而不是按屏幕坐标计算。
    // 按当前页面的视觉阅读顺序重新排列，隐藏或禁用的控件由系统自动跳过。
    let mut tab_order = vec![HOME, SETTINGS];
    tab_order.extend(match w.visual.page {
        Page::Connection => vec![
            REPAIR,
            CONFIRM_REPAIR,
            CANCEL_REPAIR,
            CONNECTION_SETTINGS,
            QR,
            LINKS,
            COPY,
            address::OPEN,
            HIDE,
            if w.stop.is_some() { STOP } else { START },
        ],
        Page::Preferences => vec![AUTOSTART, CONFIG, QUIT],
        Page::QrCode => vec![BACK, QR],
        Page::CustomAddress => vec![BACK, address::INPUT, address::CANCEL, address::SAVE],
        Page::Configuration => vec![
            BACK,
            form::HOST,
            form::PORT,
            form::PASSWORD,
            form::REVEAL,
            form::WEB,
            form::OPEN,
            form::RELOAD,
            form::SAVE,
        ],
    });
    for id in tab_order {
        SetWindowPos(
            GetDlgItem(w.hwnd, id as i32),
            HWND_BOTTOM,
            0,
            0,
            0,
            0,
            SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE | SWP_NOREDRAW,
        );
    }
    // 切页和复制反馈重排后保留键盘焦点，避免用户每次都从第一个控件重新 Tab。
    if !focused.is_null()
        && GetParent(focused) == w.hwnd
        && IsWindowVisible(focused) != 0
        && IsWindowEnabled(focused) != 0
    {
        SetFocus(focused);
    }
    InvalidateRect(w.hwnd, null(), 1);
}

pub(super) unsafe fn set_autorun(w: &mut Window, enabled: bool) {
    w.visual.autorun = enabled;
    SetPropW(
        w.autostart,
        wide("remote-checked").as_ptr(),
        enabled as usize as HANDLE,
    );
    SetWindowTextW(
        w.autostart,
        wide(if enabled {
            "开机启动：已开启"
        } else {
            "开机启动：已关闭"
        })
        .as_ptr(),
    );
    InvalidateRect(w.autostart, null(), 0);
}

/// 提交反馈固定在操作区上方，保持字段位置稳定；错误不用弹窗打断输入。
pub(super) unsafe fn form_message(w: &Window, message: &str, error: bool) {
    let control = GetDlgItem(w.hwnd, form::MESSAGE);
    SetPropW(
        control,
        wide("remote-color").as_ptr(),
        (if error { RED } else { MUTED }) as usize as HANDLE,
    );
    SetWindowTextW(control, wide(message).as_ptr());
    InvalidateRect(control, null(), 0);
}

/// 映射地址的保存错误在当前表单就地展示，不打断现有连接或弹出模态窗口。
pub(super) unsafe fn address_message(w: &Window, message: &str, error: bool) {
    let control = GetDlgItem(w.hwnd, address::MESSAGE);
    SetPropW(
        control,
        wide("remote-color").as_ptr(),
        (if error { RED } else { MUTED }) as usize as HANDLE,
    );
    SetWindowTextW(control, wide(message).as_ptr());
    InvalidateRect(control, null(), 0);
}

pub(super) unsafe fn refresh(w: &mut Window) {
    if w.visual
        .copied_until
        .is_some_and(|deadline| deadline <= Instant::now())
    {
        w.visual.copied_until = None;
        SetWindowTextW(w.copy, wide("复制连接链接").as_ptr());
        layout(w);
    }
    if w.visual.motion
        && IsWindowVisible(w.hwnd) != 0
        && w.visual.page == Page::Connection
        && w.connection.animated()
    {
        // 只在等待连接时绘制活动提示；就绪或收到托盘后不持续重绘，减少后台消耗。
        let (width, _) = dimensions(w);
        let rect = RECT {
            left: w.px(width - 310),
            top: w.px(114),
            right: w.px(width - 30),
            bottom: w.px(268),
        };
        InvalidateRect(w.hwnd, &rect, 0);
    }
}

/// 顶部标题采用明确的连接阶段配色，故障不再继续显示“正在连接”的活动提示。
pub(super) unsafe fn connection_tone(w: &Window) {
    let color = if w.connection.fault() {
        RED
    } else if w.connection.warning() {
        AMBER
    } else if !w.addresses.is_empty() {
        GREEN
    } else if w.connection.busy() {
        ACCENT
    } else {
        TEXT
    };
    SetPropW(
        w.status,
        wide("remote-color").as_ptr(),
        color as usize as HANDLE,
    );
    InvalidateRect(w.status, null(), 0);
}

pub(super) unsafe fn resize_resources(w: &mut Window) {
    let old = [
        w.font,
        w.title_font,
        w.heading_font,
        w.visual.small_font,
        w.visual.section_font,
        w.visual.mono_font,
        w.visual.button_font,
    ];
    w.font = make_font(w.px(14), 400);
    w.title_font = make_font(w.px(22), 600);
    w.heading_font = make_font(w.px(30), 600);
    w.visual.small_font = make_font(w.px(12), 400);
    w.visual.section_font = make_font(w.px(18), 600);
    w.visual.button_font = make_font(w.px(15), 600);
    w.visual.mono_font = make_font(w.px(17), 500);
    let mut child = GetWindow(w.hwnd, GW_CHILD);
    while !child.is_null() {
        let font = match GetDlgCtrlID(child) {
            202 | 219 | 211 | 239 | 260 => w.title_font,
            204 => w.heading_font,
            206 | 215 | 221 | 223 | 226 => w.visual.section_font,
            203 | 209 | 213 | 214 | 217 | 218 | 225 | 228 | 229 | 231 | 245 | 246 | 248 | 250
            | 251 | 263 | 264 | 265 | 266 => w.visual.small_font,
            value if value == LINKS as i32 => w.visual.mono_font,
            value
                if value == COPY as i32
                    || value == START as i32
                    || value == form::SAVE as i32
                    || value == address::SAVE as i32 =>
            {
                w.visual.button_font
            }
            _ => w.font,
        };
        SendMessageW(child, WM_SETFONT, font as usize, 0);
        SetPropW(child, wide("remote-font").as_ptr(), font);
        child = GetWindow(child, GW_HWNDNEXT);
    }
    for font in old {
        DeleteObject(font);
    }
    if !w.visual.header_icon.is_null() {
        DestroyIcon(w.visual.header_icon);
    }
    w.visual.header_icon = brand_icon(w.px(48) as u32).unwrap_or(null_mut());
    SendMessageW(w.combo, CB_SETITEMHEIGHT, usize::MAX, w.px(42) as isize);
    SendMessageW(w.combo, CB_SETITEMHEIGHT, 0, w.px(38) as isize);
}

/// 双缓冲绘制背景、卡片与连接示意图。字体和交互控件由原生窗口绘制，避免闪烁。
pub(super) unsafe fn paint(w: &Window, target: HDC) {
    let mut rect: RECT = std::mem::zeroed();
    GetClientRect(w.hwnd, &mut rect);
    if rect.right <= 0 || rect.bottom <= 0 {
        return;
    }
    let dc = CreateCompatibleDC(target);
    let bitmap = CreateCompatibleBitmap(target, rect.right, rect.bottom);
    let old = SelectObject(dc, bitmap);
    fill(dc, &rect, BG);
    let (width, height) = dimensions(w);
    let canvas = Canvas::new(dc, w.dpi as f32 / 96.0);
    canvas.backdrop(width as f32, height as f32);
    canvas.line(28.0, 94.0, (width - 28) as f32, 94.0, BORDER, 1.0);
    // 按实际 DPI 绘制原始采样的图标，再由窗口裁切圆角，不放大低分辨率 HICON。
    let saved = SaveDC(dc);
    let clip = CreateRoundRectRgn(w.px(28), w.px(24), w.px(76), w.px(72), w.px(20), w.px(20));
    SelectClipRgn(dc, clip);
    DrawIconEx(
        dc,
        w.px(28),
        w.px(24),
        w.visual.header_icon,
        w.px(48),
        w.px(48),
        0,
        null_mut(),
        DI_NORMAL,
    );
    RestoreDC(dc, saved);
    DeleteObject(clip);
    match w.visual.page {
        Page::Connection => {
            let cy = 290;
            let ch = (height - 82 - cy - 16).max(230);
            let (edge, from, to) = if w.connection.fault() {
                (0xE7C5CD, 0xFFF9FB, 0xF8EAF0)
            } else if w.connection.warning() {
                (0xE4D6BB, 0xFFFCF5, 0xF7EFE0)
            } else {
                (0xD3DEF1, 0xF8FAFF, 0xE8EEFC)
            };
            canvas.rounded(
                28.0,
                112.0,
                (width - 56) as f32,
                158.0,
                20.0,
                HERO,
                Some(edge),
            );
            canvas.gradient(29.0, 113.0, (width - 58) as f32, 156.0, 19.0, from, to);
            // 右侧渐隐光晕使用低透明度叠层，突出连接而不影响正文的对比度。
            let cx = (width - 172) as f32;
            for ring in (1..=8).rev() {
                let size = 28.0 + ring as f32 * 12.0;
                canvas.ellipse(
                    cx - size / 2.0,
                    190.0 - size / 2.0,
                    size,
                    size,
                    if w.connection.fault() {
                        0x06AD4D56
                    } else if w.connection.warning() {
                        0x06946A2F
                    } else {
                        0x062875CC
                    },
                    None,
                );
            }
            connection_art(
                &canvas,
                if w.connection.action_available() || w.connection.warning() {
                    width as f32 - 270.0
                } else {
                    width as f32 - 292.0
                },
                if w.connection.action_available() || w.connection.warning() {
                    128.0
                } else {
                    146.0
                },
                w.connection.phase,
                w.visual.started.elapsed().as_secs_f32(),
                if w.connection.action_available() || w.connection.warning() {
                    0.82
                } else {
                    1.0
                },
            );
            canvas.panel(28.0, cy as f32, (width - 56) as f32, ch as f32, 20.0);
        }
        Page::QrCode => {}
        Page::CustomAddress => {
            canvas.panel(
                28.0,
                196.0,
                (width - 56) as f32,
                (height - 270).max(340) as f32,
                20.0,
            );
            let color = if w.address.error {
                RED
            } else if GetFocus() == GetDlgItem(w.hwnd, address::INPUT as i32) {
                ACCENT
            } else {
                BORDER
            };
            canvas.rounded(
                52.0,
                304.0,
                (width - 104) as f32,
                44.0,
                10.0,
                FIELD,
                Some(color),
            );
        }
        Page::Preferences => {
            canvas.panel(28.0, 196.0, (width - 56) as f32, 194.0, 20.0);
            canvas.line(52.0, 294.0, (width - 52) as f32, 294.0, BORDER, 1.0);
            canvas.panel(28.0, 404.0, (width - 56) as f32, 128.0, 20.0);
        }
        Page::Configuration => {
            canvas.panel(
                28.0,
                196.0,
                (width - 56) as f32,
                (height - 312).max(308) as f32,
                20.0,
            );
            // 圆角输入框由背景绘制，内部保持无边框 EDIT；焦点和错误边框遵循同一套颜色。
            for (id, field, x, y, fw) in [
                (
                    form::HOST,
                    super::super::host_settings::Field::Host,
                    52,
                    248,
                    width - 328,
                ),
                (
                    form::PORT,
                    super::super::host_settings::Field::Port,
                    width - 252,
                    248,
                    200,
                ),
                (
                    form::PASSWORD,
                    super::super::host_settings::Field::Password,
                    52,
                    356,
                    width - 212,
                ),
            ] {
                let color = if w.form.error == Some(field) {
                    RED
                } else if GetFocus() == GetDlgItem(w.hwnd, id as i32) {
                    ACCENT
                } else {
                    BORDER
                };
                canvas.rounded(
                    x as f32,
                    y as f32,
                    fw as f32,
                    38.0,
                    10.0,
                    FIELD,
                    Some(color),
                );
            }
        }
    }
    drop(canvas);
    BitBlt(target, 0, 0, rect.right, rect.bottom, dc, 0, 0, SRCCOPY);
    SelectObject(dc, old);
    let previous_scene = GetPropW(w.hwnd, wide("remote-scene").as_ptr());
    SetPropW(w.hwnd, wide("remote-scene").as_ptr(), bitmap);
    if !previous_scene.is_null() {
        DeleteObject(previous_scene);
    }
    DeleteDC(dc);
}

fn colorref(rgb: u32) -> u32 {
    (rgb & 0xFF) << 16 | (rgb & 0xFF00) | ((rgb >> 16) & 0xFF)
}
fn argb(rgb: u32) -> u32 {
    0xFF000000 | rgb
}
unsafe fn fill(dc: HDC, rect: &RECT, color: u32) {
    let brush = CreateSolidBrush(colorref(color));
    FillRect(dc, rect, brush);
    DeleteObject(brush);
}
unsafe fn dimensions(w: &Window) -> (i32, i32) {
    let mut rect: RECT = std::mem::zeroed();
    GetClientRect(w.hwnd, &mut rect);
    (
        rect.right * 96 / w.dpi as i32,
        rect.bottom * 96 / w.dpi as i32,
    )
}
pub(super) unsafe fn text(hwnd: HWND) -> String {
    let mut data = vec![0u16; GetWindowTextLengthW(hwnd) as usize + 1];
    let n = GetWindowTextW(hwnd, data.as_mut_ptr(), data.len() as i32);
    String::from_utf16_lossy(&data[..n as usize])
}

/// GDI+ 路径均按物理像素绘制，圆角与线条在不同 DPI 上保持抗锯齿；每次绘制释放资源。
struct Canvas {
    graphics: *mut GpGraphics,
    scale: f32,
}
impl Canvas {
    /// 三段渐变直接复用手机端的 dce6ff → f3f4fc → eee8f6，避免两端各自猜配色。
    unsafe fn backdrop(&self, width: f32, height: f32) {
        let rect = RectF {
            X: 0.0,
            Y: 0.0,
            Width: width * self.scale,
            Height: height * self.scale,
        };
        let mut brush = null_mut();
        GdipCreateLineBrushFromRect(
            &rect,
            argb(0xDCE6FF),
            argb(0xEEE8F6),
            LinearGradientModeForwardDiagonal,
            WrapModeTileFlipXY,
            &mut brush,
        );
        let colors = [argb(0xDCE6FF), argb(0xF3F4FC), argb(0xEEE8F6)];
        let positions = [0.0f32, 0.52, 1.0];
        GdipSetLinePresetBlend(brush, colors.as_ptr(), positions.as_ptr(), 3);
        GdipFillRectangle(
            self.graphics,
            brush.cast(),
            0.0,
            0.0,
            rect.Width,
            rect.Height,
        );
        GdipDeleteBrush(brush.cast());
    }

    /// 轻量玻璃卡片：低透明度雾蓝阴影配合半透明浅底，不采样桌面或其他应用内容。
    unsafe fn panel(&self, x: f32, y: f32, w: f32, h: f32, r: f32) {
        for spread in (1..=5).rev() {
            let offset = spread as f32;
            let path = self.path(
                x - offset,
                y + 3.0 - offset,
                w + offset * 2.0,
                h + offset * 2.0,
                r + offset,
            );
            let mut brush = null_mut();
            GdipCreateSolidFill(0x0226345B, &mut brush);
            GdipFillPath(self.graphics, brush.cast(), path);
            GdipDeleteBrush(brush.cast());
            GdipDeletePath(path);
        }
        let path = self.path(x, y, w, h, r);
        let mut brush = null_mut();
        GdipCreateSolidFill(0xEBFAFBFF, &mut brush);
        GdipFillPath(self.graphics, brush.cast(), path);
        GdipDeleteBrush(brush.cast());
        let mut pen = null_mut();
        GdipCreatePen1(argb(0xFFFFFF), self.scale, UnitPixel, &mut pen);
        GdipDrawPath(self.graphics, pen, path);
        GdipDeletePen(pen);
        GdipDeletePath(path);
    }
    unsafe fn new(dc: HDC, scale: f32) -> Self {
        let mut graphics = null_mut();
        GdipCreateFromHDC(dc, &mut graphics);
        GdipSetSmoothingMode(graphics, SmoothingModeAntiAlias);
        Self { graphics, scale }
    }
    unsafe fn path(&self, x: f32, y: f32, w: f32, h: f32, r: f32) -> *mut GpPath {
        let mut path = null_mut();
        GdipCreatePath(FillModeAlternate, &mut path);
        let (x, y, w, h, r) = (
            x * self.scale,
            y * self.scale,
            w * self.scale,
            h * self.scale,
            r * self.scale,
        );
        let d = r * 2.0;
        for (ax, ay, angle) in [
            (x, y, 180.0),
            (x + w - d, y, 270.0),
            (x + w - d, y + h - d, 0.0),
            (x, y + h - d, 90.0),
        ] {
            GdipAddPathArc(path, ax, ay, d, d, angle, 90.0);
        }
        GdipClosePathFigure(path);
        path
    }
    unsafe fn rounded(
        &self,
        x: f32,
        y: f32,
        w: f32,
        h: f32,
        r: f32,
        color: u32,
        border: Option<u32>,
    ) {
        let path = self.path(x, y, w, h, r);
        let mut brush = null_mut();
        GdipCreateSolidFill(argb(color), &mut brush);
        GdipFillPath(self.graphics, brush.cast(), path);
        GdipDeleteBrush(brush.cast());
        if let Some(color) = border {
            let mut pen = null_mut();
            GdipCreatePen1(argb(color), self.scale, UnitPixel, &mut pen);
            GdipDrawPath(self.graphics, pen, path);
            GdipDeletePen(pen);
        }
        GdipDeletePath(path);
    }
    unsafe fn gradient(&self, x: f32, y: f32, w: f32, h: f32, r: f32, a: u32, b: u32) {
        let path = self.path(x, y, w, h, r);
        let rect = RectF {
            X: x * self.scale,
            Y: y * self.scale,
            Width: w * self.scale,
            Height: h * self.scale,
        };
        let mut brush = null_mut();
        GdipCreateLineBrushFromRect(
            &rect,
            argb(a),
            argb(b),
            LinearGradientModeHorizontal,
            WrapModeTileFlipXY,
            &mut brush,
        );
        GdipFillPath(self.graphics, brush.cast(), path);
        GdipDeleteBrush(brush.cast());
        GdipDeletePath(path);
    }
    unsafe fn line(&self, x: f32, y: f32, ex: f32, ey: f32, color: u32, weight: f32) {
        let mut pen = null_mut();
        GdipCreatePen1(argb(color), weight * self.scale, UnitPixel, &mut pen);
        GdipDrawLine(
            self.graphics,
            pen,
            x * self.scale,
            y * self.scale,
            ex * self.scale,
            ey * self.scale,
        );
        GdipDeletePen(pen);
    }
    unsafe fn ellipse(&self, x: f32, y: f32, w: f32, h: f32, color: u32, border: Option<u32>) {
        let mut brush = null_mut();
        GdipCreateSolidFill(color, &mut brush);
        GdipFillEllipse(
            self.graphics,
            brush.cast(),
            x * self.scale,
            y * self.scale,
            w * self.scale,
            h * self.scale,
        );
        GdipDeleteBrush(brush.cast());
        if let Some(color) = border {
            let mut pen = null_mut();
            GdipCreatePen1(argb(color), self.scale, UnitPixel, &mut pen);
            GdipDrawEllipse(
                self.graphics,
                pen,
                x * self.scale,
                y * self.scale,
                w * self.scale,
                h * self.scale,
            );
            GdipDeletePen(pen);
        }
    }
}
impl Drop for Canvas {
    fn drop(&mut self) {
        unsafe {
            GdipDeleteGraphics(self.graphics);
        }
    }
}

unsafe fn connection_art(
    c: &Canvas,
    origin_x: f32,
    origin_y: f32,
    phase: connection::Phase,
    time: f32,
    scale: f32,
) {
    use connection::Phase;
    let mut saved = 0;
    GdipSaveGraphics(c.graphics, &mut saved);
    GdipTranslateWorldTransform(
        c.graphics,
        origin_x * c.scale,
        origin_y * c.scale,
        MatrixOrderAppend,
    );
    GdipScaleWorldTransform(c.graphics, scale, scale, MatrixOrderPrepend);
    let (x, y) = (0.0, 0.0);
    let ready = matches!(phase, Phase::Ready | Phase::UpdateAvailable);
    let fault = phase == Phase::Fault;
    let warning = matches!(phase, Phase::ConfirmRestart | Phase::UpdateAvailable);
    let animated = matches!(phase, Phase::Preparing | Phase::Repairing);
    let color = if fault {
        RED
    } else if warning {
        AMBER
    } else if ready || animated {
        ACCENT
    } else {
        MUTED
    };
    let frame = if fault {
        0xE3B8C2
    } else if warning {
        0xDAC9A8
    } else {
        0xA6B8DD
    };
    c.rounded(
        x,
        y + 8.0,
        89.0,
        62.0,
        9.0,
        if fault { 0xF4E0E7 } else { 0xDEE8FE },
        Some(frame),
    );
    c.rounded(x + 7.0, y + 15.0, 75.0, 42.0, 4.0, 0xF0F5FF, None);
    c.line(x + 44.0, y + 70.0, x + 44.0, y + 80.0, 0x8B9BBA, 2.0);
    c.line(x + 24.0, y + 81.0, x + 64.0, y + 81.0, 0x8B9BBA, 2.0);
    c.line(x + 22.0, y + 29.0, x + 32.0, y + 36.0, color, 2.0);
    c.line(x + 32.0, y + 36.0, x + 22.0, y + 43.0, color, 2.0);
    c.line(x + 41.0, y + 43.0, x + 59.0, y + 43.0, 0x8FA5CC, 2.0);
    c.rounded(
        x + 166.0,
        y - 2.0,
        43.0,
        86.0,
        9.0,
        if fault { 0xF4E0E7 } else { 0xE1E8F7 },
        Some(frame),
    );
    c.line(x + 179.0, y + 6.0, x + 195.0, y + 6.0, 0x8FA5CC, 2.0);
    c.line(x + 179.0, y + 75.0, x + 195.0, y + 75.0, 0x8FA5CC, 2.0);
    for index in 0..5 {
        if (fault || warning) && index == 2 {
            continue;
        }
        c.ellipse(
            x + 106.0 + index as f32 * 11.0,
            y + 36.0,
            3.0,
            3.0,
            argb(if fault {
                0xC9929F
            } else if warning {
                0xC6B18D
            } else {
                0x95AED0
            }),
            None,
        );
    }
    if fault || warning {
        let center = x + 130.0;
        c.ellipse(
            center - 12.0,
            y + 25.0,
            24.0,
            24.0,
            argb(if fault { 0xFBE9EF } else { 0xFFF5DF }),
            Some(color),
        );
        if fault {
            c.line(center - 4.0, y + 33.0, center + 4.0, y + 41.0, color, 2.0);
            c.line(center + 4.0, y + 33.0, center - 4.0, y + 41.0, color, 2.0);
        } else {
            c.line(center, y + 31.0, center, y + 37.0, color, 2.0);
            c.ellipse(center - 1.0, y + 41.0, 2.0, 2.0, argb(color), None);
        }
    } else if animated || ready {
        let px = if ready {
            x + 124.0
        } else {
            x + 106.0 + ((time * 0.55).fract() * 44.0)
        };
        c.ellipse(px - 6.0, y + 31.0, 14.0, 14.0, 0x224DE1CA, None);
        c.ellipse(
            px - 1.0,
            y + 36.0,
            4.0,
            4.0,
            argb(if ready { GREEN } else { ACCENT }),
            None,
        );
    }
    GdipRestoreGraphics(c.graphics, saved);
}

/// 绘制请求只读取原生控件数据，不借用 Window，允许系统在绘制和通知期间重入。
/// 图标映射统一集中，按钮的文字仍是原生可访问名称；状态变化时同步切换相应图标。
pub(super) unsafe fn button_icon(id: usize, handle: HWND) -> Option<icons::Icon> {
    use icons::Icon;
    Some(match id {
        HOME => Icon::Connection,
        SETTINGS => Icon::Settings,
        START => Icon::Start,
        STOP => Icon::Stop,
        REPAIR | CONFIRM_REPAIR => Icon::Restart,
        CANCEL_REPAIR => Icon::Back,
        CONNECTION_SETTINGS => Icon::Config,
        COPY => {
            if text(handle).starts_with("已复制") {
                Icon::Check
            } else {
                Icon::Copy
            }
        }
        QR => Icon::Connection,
        HIDE => Icon::Tray,
        CONFIG => Icon::Config,
        QUIT => Icon::Quit,
        BACK => Icon::Back,
        address::OPEN => Icon::Globe,
        address::SAVE => Icon::Check,
        address::CANCEL => Icon::Back,
        AUTOSTART => Icon::Power,
        form::WEB => Icon::Globe,
        form::OPEN => Icon::ExternalLink,
        form::REVEAL => {
            if text(handle) == "隐藏" {
                Icon::EyeOff
            } else {
                Icon::Eye
            }
        }
        form::RELOAD => Icon::Reload,
        form::SAVE => {
            if text(handle) == "保存并重启服务" {
                Icon::Restart
            } else {
                Icon::Loading
            }
        }
        _ => return None,
    })
}

/// 使用整数物理像素绘制二维码，四周保留四个模块的纯白留白。
/// 不经过渐变、圆角裁切或平滑缩放，避免高 DPI 下模块边界变模糊而难以识别。
unsafe fn draw_connection_qr(item: &DRAWITEMSTRUCT) {
    let dc = item.hDC;
    let rect = item.rcItem;
    fill(dc, &rect, 0xFFFFFF);
    let pointer = GetWindowLongPtrW(GetParent(item.hwndItem), GWLP_USERDATA) as *const Window;
    if pointer.is_null() {
        return;
    }
    let visual = &(*pointer).visual;
    if let Some(qr) = &visual.qr {
        let modules = qr.size() + 8;
        let pixel = ((rect.right - rect.left).min(rect.bottom - rect.top) / modules).max(1);
        let left = rect.left + (rect.right - rect.left - modules * pixel) / 2 + 4 * pixel;
        let top = rect.top + (rect.bottom - rect.top - modules * pixel) / 2 + 4 * pixel;
        let black = CreateSolidBrush(0);
        for y in 0..qr.size() {
            for x in 0..qr.size() {
                if qr.module(x, y) {
                    FillRect(
                        dc,
                        &RECT {
                            left: left + x * pixel,
                            top: top + y * pixel,
                            right: left + (x + 1) * pixel,
                            bottom: top + (y + 1) * pixel,
                        },
                        black,
                    );
                }
            }
        }
        DeleteObject(black);
        if item.itemState & ODS_FOCUS != 0 {
            let focus = RECT {
                left: rect.left + 1,
                top: rect.top + 1,
                right: rect.right - 1,
                bottom: rect.bottom - 1,
            };
            DrawFocusRect(dc, &focus);
        }
    } else {
        let mut inset = RECT {
            left: rect.left + 14,
            top: rect.top + 28,
            right: rect.right - 14,
            bottom: rect.bottom - 14,
        };
        SetBkMode(dc, TRANSPARENT as i32);
        SetTextColor(dc, colorref(MUTED));
        let previous = SelectObject(dc, (*pointer).font);
        DrawTextW(
            dc,
            wide(&visual.qr_message).as_ptr(),
            -1,
            &mut inset,
            DT_CENTER | DT_WORDBREAK | DT_NOPREFIX,
        );
        SelectObject(dc, previous);
    }
}

pub(super) unsafe fn draw_item(item: &DRAWITEMSTRUCT) -> bool {
    let id = item.CtlID as usize;
    let mut rect = item.rcItem;
    let dc = item.hDC;
    let dpi = GetDpiForWindow(item.hwndItem).max(96) as f32 / 96.0;
    if id == QR && item.CtlType == ODT_BUTTON {
        draw_connection_qr(item);
        return true;
    }
    if item.CtlType == ODT_STATIC {
        let surface = match id {
            204 | 205 | 213 => HERO,
            206 | 207 | 209 | 214 | 215 | 216 | 217 | 221 | 222 | 223 | 224 | 225 | 226 | 227
            | 228 => CARD,
            _ => BG,
        };
        if !copy_background(item.hwndItem, dc, &rect) {
            fill(dc, &rect, surface);
        }
        let custom_color = GetPropW(item.hwndItem, wide("remote-color").as_ptr()) as usize as u32;
        let color = if custom_color != 0 {
            custom_color
        } else {
            match id {
                203 | 205 | 207 | 209 | 213 | 214 | 217 | 218 | 220 | 222 | 224 | 227 | 228
                | 229 | 230 | 261 | 263 | 264 | 266 => MUTED,
                210 | 225 | 231 => GREEN,
                _ => TEXT,
            }
        };
        SetBkMode(dc, TRANSPARENT as i32);
        SetTextColor(dc, colorref(color));
        let font = GetPropW(item.hwndItem, wide("remote-font").as_ptr()) as HFONT;
        let previous = SelectObject(dc, font);
        let flags = if id == 205 || id == address::MESSAGE as usize {
            DT_WORDBREAK | DT_NOPREFIX
        } else {
            DT_SINGLELINE | DT_VCENTER | DT_END_ELLIPSIS | DT_NOPREFIX
        };
        DrawTextW(dc, wide(text(item.hwndItem)).as_ptr(), -1, &mut rect, flags);
        SelectObject(dc, previous);
        return true;
    }
    if item.CtlType == ODT_COMBOBOX {
        fill(dc, &rect, FIELD);
        let mut value = String::new();
        if item.itemID != u32::MAX {
            let length = SendMessageW(item.hwndItem, CB_GETLBTEXTLEN, item.itemID as usize, 0);
            if length >= 0 {
                let mut data = vec![0u16; length as usize + 1];
                SendMessageW(
                    item.hwndItem,
                    CB_GETLBTEXT,
                    item.itemID as usize,
                    data.as_mut_ptr() as isize,
                );
                value = String::from_utf16_lossy(&data[..length as usize]);
            }
        }
        if value.is_empty() {
            value = "等待连接就绪".into();
        }
        if item.itemState & ODS_SELECTED != 0 {
            fill(dc, &rect, 0xDCE5FF);
        }
        rect.left += (14.0 * dpi) as i32;
        rect.right -= (8.0 * dpi) as i32;
        SetBkMode(dc, TRANSPARENT as i32);
        SetTextColor(
            dc,
            colorref(if item.itemState & ODS_DISABLED != 0 {
                MUTED
            } else {
                TEXT
            }),
        );
        let previous = SelectObject(
            dc,
            GetPropW(item.hwndItem, wide("remote-font").as_ptr()) as HFONT,
        );
        DrawTextW(
            dc,
            wide(value).as_ptr(),
            -1,
            &mut rect,
            DT_SINGLELINE | DT_VCENTER | DT_END_ELLIPSIS | DT_NOPREFIX,
        );
        SelectObject(dc, previous);
        return true;
    }
    if item.CtlType != ODT_BUTTON {
        return false;
    }
    // 悬停会连续重绘。先在内存里完成背景、圆角、图标和文字，再一次性提交，
    // 避免屏幕看到“背景刚擦掉、文字还没画完”的中间帧，表现为按钮抖动或闪字。
    if let Some(frame) = ControlFrame::new(item.hDC, item.rcItem.right, item.rcItem.bottom) {
        let mut buffered = *item;
        buffered.hDC = frame.dc;
        draw_button(&buffered);
        frame.present();
    } else {
        // 极端资源不足时仍保留可操作的按钮；缓冲资源始终通过 Drop 成对释放。
        draw_button(item);
    }
    true
}

/// 每帧独立持有位图和内存 DC，按钮切页、缩放或提前返回时均不会泄漏 GDI 对象。
struct ControlFrame {
    target: HDC,
    dc: HDC,
    bitmap: HBITMAP,
    previous: HGDIOBJ,
    width: i32,
    height: i32,
}
impl ControlFrame {
    unsafe fn new(target: HDC, width: i32, height: i32) -> Option<Self> {
        if width <= 0 || height <= 0 {
            return None;
        }
        let dc = CreateCompatibleDC(target);
        if dc.is_null() {
            return None;
        }
        let bitmap = CreateCompatibleBitmap(target, width, height);
        if bitmap.is_null() {
            DeleteDC(dc);
            return None;
        }
        let previous = SelectObject(dc, bitmap);
        if previous.is_null() {
            DeleteObject(bitmap);
            DeleteDC(dc);
            return None;
        }
        Some(Self {
            target,
            dc,
            bitmap,
            previous,
            width,
            height,
        })
    }
    unsafe fn present(&self) {
        BitBlt(
            self.target,
            0,
            0,
            self.width,
            self.height,
            self.dc,
            0,
            0,
            SRCCOPY,
        );
    }
}
impl Drop for ControlFrame {
    fn drop(&mut self) {
        unsafe {
            SelectObject(self.dc, self.previous);
            DeleteObject(self.bitmap);
            DeleteDC(self.dc);
        }
    }
}

/// 仅负责完成整帧内容；实际目标是内存 DC，不在这里向可见窗口逐步输出。
unsafe fn draw_button(item: &DRAWITEMSTRUCT) {
    let id = item.CtlID as usize;
    let mut rect = item.rcItem;
    let dc = item.hDC;
    let dpi = GetDpiForWindow(item.hwndItem).max(96) as f32 / 96.0;
    let surface = if matches!(id, COPY | HIDE | AUTOSTART | CONFIG) {
        CARD
    } else {
        BG
    };
    if !copy_background(item.hwndItem, dc, &rect) {
        fill(dc, &rect, surface);
    }
    let width = (rect.right - rect.left) as f32 / dpi;
    let height = (rect.bottom - rect.top) as f32 / dpi;
    let c = Canvas::new(dc, dpi);
    let disabled = item.itemState & ODS_DISABLED != 0;
    let pressed = item.itemState & ODS_SELECTED != 0;
    let hover = GetPropW(item.hwndItem, wide("remote-hover").as_ptr()) as usize as f32 / 100.0;
    let selected = !GetPropW(item.hwndItem, wide("remote-selected").as_ptr()).is_null();
    let mut text_color = TEXT;
    if matches!(id, AUTOSTART | form::WEB | form::OPEN) {
        if item.itemState & ODS_FOCUS != 0 {
            c.rounded(
                0.5,
                0.5,
                width - 1.0,
                height - 1.0,
                height / 2.0,
                surface,
                Some(ACCENT),
            );
        }
        let checked = !GetPropW(item.hwndItem, wide("remote-checked").as_ptr()).is_null();
        c.rounded(
            2.0,
            3.0,
            width - 4.0,
            height - 6.0,
            (height - 6.0) / 2.0,
            if disabled {
                0xDCE2ED
            } else if checked {
                0x4F68B0
            } else {
                0xCFD8E8
            },
            None,
        );
        let diameter = height - 14.0;
        let left = if checked { width - diameter - 6.0 } else { 6.0 };
        c.ellipse(
            left,
            7.0,
            diameter,
            diameter,
            argb(if checked { 0xFFFFFF } else { 0xFFFFFF }),
            None,
        );
        if let Some(icon) = button_icon(id, item.hwndItem) {
            icons::draw(
                c.graphics,
                dpi,
                icon,
                left + (diameter - 12.0) / 2.0,
                7.0 + (diameter - 12.0) / 2.0,
                12.0,
                if disabled {
                    0xA4AEBF
                } else if checked {
                    ACCENT
                } else {
                    MUTED
                },
            );
        }
        return;
    }
    let primary = matches!(
        id,
        COPY | START | form::SAVE | address::SAVE | REPAIR | CONFIRM_REPAIR
    );
    if primary && !disabled {
        c.gradient(
            0.5,
            0.5,
            width - 1.0,
            height - 1.0,
            height / 2.0,
            if pressed { 0x435B9E } else { 0x4F68B0 },
            mix(0x5B73B2, 0x586FAB, hover),
        );
        text_color = 0xFFFFFF;
    } else if matches!(id, HOME | SETTINGS) {
        if selected {
            c.rounded(
                0.5,
                0.5,
                width - 1.0,
                height - 1.0,
                height / 2.0,
                0xDCE5FF,
                Some(0xC7D4F5),
            );
            text_color = ACCENT;
        } else {
            text_color = MUTED;
            if hover > 0.0 {
                c.rounded(
                    0.5,
                    0.5,
                    width - 1.0,
                    height - 1.0,
                    height / 2.0,
                    0xEEF2FF,
                    None,
                );
            }
        }
    } else {
        let background = if disabled {
            0xECEFF5
        } else if pressed {
            0xD9E3F6
        } else {
            mix(0xEFF3FB, 0xE2EAF8, hover)
        };
        c.rounded(
            0.5,
            0.5,
            width - 1.0,
            height - 1.0,
            height / 2.0,
            background,
            Some(if disabled { 0xDDE3EF } else { BORDER }),
        );
        if id == QUIT {
            text_color = RED;
        }
        if disabled {
            text_color = 0x8C98AC;
        }
    }
    if item.itemState & ODS_FOCUS != 0 {
        let path = c.path(2.0, 2.0, width - 4.0, height - 4.0, (height - 4.0) / 2.0);
        let mut pen = null_mut();
        GdipCreatePen1(argb(ACCENT), 1.5 * dpi, UnitPixel, &mut pen);
        GdipDrawPath(c.graphics, pen, path);
        GdipDeletePen(pen);
        GdipDeletePath(path);
    }
    drop(c);
    SetBkMode(dc, TRANSPARENT as i32);
    SetTextColor(dc, colorref(text_color));
    let previous = SelectObject(
        dc,
        GetPropW(item.hwndItem, wide("remote-font").as_ptr()) as HFONT,
    );
    if let Some(symbol) = button_icon(id, item.hwndItem) {
        // 图标与实际文字宽度作为一组居中，统一 18px 图标和 8px 间距。
        // 每档 DPI 都从 Lucide 路径重新描边，避免位图拉伸或字体图标替换导致的模糊。
        let caption = wide(text(item.hwndItem));
        let mut size: SIZE = std::mem::zeroed();
        GetTextExtentPoint32W(dc, caption.as_ptr(), (caption.len() - 1) as i32, &mut size);
        let x = ((width - (size.cx as f32 / dpi + 26.0)) / 2.0).max(12.0);
        let canvas = Canvas::new(dc, dpi);
        icons::draw(
            canvas.graphics,
            dpi,
            symbol,
            x,
            (height - 18.0) / 2.0,
            18.0,
            text_color,
        );
        drop(canvas);
        rect.left = ((x + 26.0) * dpi).round() as i32;
        rect.right -= (12.0 * dpi).round() as i32;
    }
    DrawTextW(
        dc,
        wide(text(item.hwndItem)).as_ptr(),
        -1,
        &mut rect,
        DT_LEFT | DT_VCENTER | DT_SINGLELINE | DT_NOPREFIX | DT_END_ELLIPSIS,
    );
    SelectObject(dc, previous);
}

fn mix(a: u32, b: u32, t: f32) -> u32 {
    let t = t.clamp(0.0, 1.0);
    let mut output = 0;
    for shift in [0, 8, 16] {
        let av = ((a >> shift) & 255) as f32;
        let bv = ((b >> shift) & 255) as f32;
        output |= ((av + (bv - av) * t) as u32) << shift;
    }
    output
}

/// 悬停只让当前控件短暂运行计时器，160ms 内渐变完成；托盘后台没有动画计时器。
unsafe extern "system" fn control_proc(
    hwnd: HWND,
    message: u32,
    wparam: WPARAM,
    lparam: LPARAM,
    _id: usize,
    _data: usize,
) -> LRESULT {
    if GetDlgCtrlID(hwnd) == LINKS as i32 {
        match message {
            WM_PAINT => {
                let mut paint: PAINTSTRUCT = std::mem::zeroed();
                let dc = BeginPaint(hwnd, &mut paint);
                paint_selector(hwnd, dc);
                EndPaint(hwnd, &paint);
                return 0;
            }
            WM_PRINT | WM_PRINTCLIENT => {
                paint_selector(hwnd, wparam as HDC);
                return 0;
            }
            WM_ERASEBKGND | WM_NCPAINT => return 1,
            WM_SETFOCUS | WM_KILLFOCUS => {
                InvalidateRect(hwnd, null(), 0);
            }
            _ => {}
        }
    }
    match message {
        // 自绘按钮的整帧已经包含完整底色；阻止系统在提交前再擦一次背景。
        // 否则即便内容有双缓冲，原生 WM_ERASEBKGND 仍会先露出一帧底色。
        WM_ERASEBKGND => return 1,
        WM_MOUSEMOVE => {
            if GetPropW(hwnd, wide("remote-target").as_ptr()) as usize != 100 {
                SetPropW(hwnd, wide("remote-target").as_ptr(), 100usize as HANDLE);
                let mut tracking = TRACKMOUSEEVENT {
                    cbSize: std::mem::size_of::<TRACKMOUSEEVENT>() as u32,
                    dwFlags: TME_LEAVE,
                    hwndTrack: hwnd,
                    dwHoverTime: 0,
                };
                TrackMouseEvent(&mut tracking);
                SetTimer(hwnd, 9, 16, None);
            }
        }
        WM_MOUSELEAVE => {
            SetPropW(hwnd, wide("remote-target").as_ptr(), null_mut());
            SetTimer(hwnd, 9, 16, None);
        }
        WM_TIMER if wparam == 9 => {
            let target = GetPropW(hwnd, wide("remote-target").as_ptr()) as usize;
            let current = GetPropW(hwnd, wide("remote-hover").as_ptr()) as usize;
            // KillTimer 不会撤回已经到达的 WM_TIMER；完成后迟到的消息只能保持终态。
            // 原先把“等于目标”归入减小分支，会出现 100→86→100 的往返，造成颜色跳动。
            if current == target {
                KillTimer(hwnd, 9);
                return 0;
            }
            let next = if GetPropW(hwnd, wide("remote-motion").as_ptr()).is_null() {
                target
            } else if target > current {
                (current + 14).min(target)
            } else {
                current.saturating_sub(14)
            };
            SetPropW(hwnd, wide("remote-hover").as_ptr(), next as HANDLE);
            InvalidateRect(hwnd, null(), 0);
            if next == target {
                KillTimer(hwnd, 9);
            }
            return 0;
        }
        WM_SETCURSOR if GetDlgCtrlID(hwnd) != LINKS as i32 => {
            SetCursor(LoadCursorW(null_mut(), IDC_HAND));
            return 1;
        }
        WM_NCDESTROY => {
            KillTimer(hwnd, 9);
            for key in [
                "remote-hover",
                "remote-target",
                "remote-motion",
                "remote-selected",
                "remote-checked",
                "remote-font",
            ] {
                RemovePropW(hwnd, wide(key).as_ptr());
            }
        }
        _ => {}
    }
    DefSubclassProc(hwnd, message, wparam, lparam)
}

/// 仅重绘组合框的外观，地址选择、键盘导航和辅助技术仍使用原生 ComboBox 行为。
/// 地址框、箭头和焦点统一为雾蓝主题，同时保留系统下拉列表和键盘选择。
unsafe fn paint_selector(hwnd: HWND, dc: HDC) {
    let mut rect: RECT = std::mem::zeroed();
    GetClientRect(hwnd, &mut rect);
    // 地址框与按钮共享整帧缓冲，鼠标在两者之间经过时不会出现不同的闪烁表现。
    if let Some(frame) = ControlFrame::new(dc, rect.right, rect.bottom) {
        draw_selector(hwnd, frame.dc);
        frame.present();
    } else {
        draw_selector(hwnd, dc);
    }
}

unsafe fn draw_selector(hwnd: HWND, dc: HDC) {
    let mut rect: RECT = std::mem::zeroed();
    GetClientRect(hwnd, &mut rect);
    if !copy_background(hwnd, dc, &rect) {
        fill(dc, &rect, CARD);
    }
    let dpi = GetDpiForWindow(hwnd).max(96) as f32 / 96.0;
    let width = rect.right as f32 / dpi;
    let height = rect.bottom as f32 / dpi;
    let canvas = Canvas::new(dc, dpi);
    let focused = GetFocus() == hwnd;
    let hover = GetPropW(hwnd, wide("remote-hover").as_ptr()) as usize != 0;
    canvas.rounded(
        0.5,
        0.5,
        width - 1.0,
        height - 1.0,
        18.0,
        FIELD,
        Some(if focused {
            ACCENT
        } else if hover {
            0xB1C2E3
        } else {
            BORDER
        }),
    );
    icons::draw(
        canvas.graphics,
        dpi,
        icons::Icon::Network,
        14.0,
        (height - 18.0) / 2.0,
        18.0,
        if IsWindowEnabled(hwnd) != 0 {
            ACCENT
        } else {
            MUTED
        },
    );
    let center = height / 2.0;
    canvas.line(
        width - 29.0,
        center - 2.0,
        width - 24.0,
        center + 3.0,
        MUTED,
        1.5,
    );
    canvas.line(
        width - 24.0,
        center + 3.0,
        width - 19.0,
        center - 2.0,
        MUTED,
        1.5,
    );
    drop(canvas);
    let selected = SendMessageW(hwnd, CB_GETCURSEL, 0, 0);
    let mut label = String::new();
    if selected >= 0 {
        let length = SendMessageW(hwnd, CB_GETLBTEXTLEN, selected as usize, 0);
        if length >= 0 {
            let mut data = vec![0u16; length as usize + 1];
            SendMessageW(
                hwnd,
                CB_GETLBTEXT,
                selected as usize,
                data.as_mut_ptr() as isize,
            );
            label = String::from_utf16_lossy(&data[..length as usize]);
        }
    }
    if label.is_empty() {
        label = "等待连接就绪".into();
    }
    rect.left += (42.0 * dpi) as i32;
    rect.right -= (44.0 * dpi) as i32;
    SetBkMode(dc, TRANSPARENT as i32);
    SetTextColor(
        dc,
        colorref(if IsWindowEnabled(hwnd) != 0 {
            TEXT
        } else {
            MUTED
        }),
    );
    let font = GetPropW(hwnd, wide("remote-font").as_ptr());
    let old = SelectObject(dc, font);
    DrawTextW(
        dc,
        wide(label).as_ptr(),
        -1,
        &mut rect,
        DT_SINGLELINE | DT_VCENTER | DT_END_ELLIPSIS | DT_NOPREFIX,
    );
    SelectObject(dc, old);
}

pub(super) unsafe fn edit_color(hwnd: HWND, dc: HDC) -> LRESULT {
    SetTextColor(dc, colorref(TEXT));
    SetBkColor(dc, colorref(FIELD));
    GetPropW(hwnd, wide("remote-field-brush").as_ptr()) as isize
}

/// 原生标签和按钮从父窗口已绘制的材质取底色，保持渐变连续，不出现矩形色块。
/// 缓存只包含本窗口自身绘制的内容；不捕获用户桌面、其他应用或真实凭据。
unsafe fn copy_background(hwnd: HWND, dc: HDC, rect: &RECT) -> bool {
    let parent = GetParent(hwnd);
    let bitmap = GetPropW(parent, wide("remote-scene").as_ptr());
    if bitmap.is_null() {
        return false;
    }
    let mut origin = POINT { x: 0, y: 0 };
    MapWindowPoints(hwnd, parent, &mut origin, 1);
    let source = CreateCompatibleDC(dc);
    let old = SelectObject(source, bitmap);
    BitBlt(
        dc,
        rect.left,
        rect.top,
        rect.right - rect.left,
        rect.bottom - rect.top,
        source,
        origin.x + rect.left,
        origin.y + rect.top,
        SRCCOPY,
    );
    SelectObject(source, old);
    DeleteDC(source);
    true
}

pub(super) unsafe fn destroy(hwnd: HWND) {
    let bitmap = RemovePropW(hwnd, wide("remote-scene").as_ptr());
    if !bitmap.is_null() {
        DeleteObject(bitmap);
    }
}
