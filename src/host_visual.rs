//! 主机窗口的视觉与交互层。保留原生控件的键盘和可访问名称，使用抗锯齿绘制统一外观。
//! 左侧展示主机状态，右侧只保留当前操作。所有帮助页、配置和确认均在同一窗口完成。
#[path = "host_layout.rs"]
mod layout;
use super::theme::current;
pub(super) use layout::layout;
use layout::Grid;

use super::*;
use codex_remote::connection_qr::ConnectionQr;
use std::result::Result::Ok;
use std::time::Instant;
use windows_sys::Win32::{
    Graphics::GdiPlus::*,
    UI::Input::KeyboardAndMouse::{
        GetFocus, IsWindowEnabled, SetFocus, TrackMouseEvent, TME_LEAVE, TRACKMOUSEEVENT,
    },
};

// 自绘遮罩与原生按钮的可访问名称保持一致，键盘和鼠标使用者都能了解下一步操作。
const QR_REVEAL_LABEL: &str = "点击显示二维码";

#[derive(Clone, Copy, Default, PartialEq, Eq)]
pub(super) enum Page {
    #[default]
    Connection,
    Preferences,
    Configuration,
    Attachments,
    CustomAddress,
    QrCode,
    Details,
    Confirm(usize),
}

pub(super) struct VisualState {
    pub page: Page,
    pub return_page: Page,
    pub theme: usize,
    scenery: Vec<Vec<u8>>,
    pub autorun: bool,
    pub copied_until: Option<Instant>,
    pub motion: bool,
    pub header_icon: HICON,
    pub small_font: HFONT,
    pub mono_font: HFONT,
    pub section_font: HFONT,
    pub button_font: HFONT,
    pub field_brush: HBRUSH,
    pub qr: Option<ConnectionQr>,
    // 显隐属于当前窗口。新窗口默认遮住访问口令，换地址、切页和重启服务只更新码的内容。
    pub qr_hidden: bool,
    pub qr_message: String,
    token: usize,
    started: Instant,
}

impl Default for VisualState {
    fn default() -> Self {
        Self {
            page: Page::Connection,
            return_page: Page::Connection,
            theme: FOLLOW,
            scenery: Vec::new(),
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
            qr_hidden: true,
            qr_message: "服务就绪后可查看连接二维码".into(),
            token: 0,
            started: Instant::now(),
        }
    }
}

impl VisualState {
    /// 绘制和放大只取允许展示的码。闭眼期间仍可更新缓存，睁眼后直接显示最新选择。
    pub fn visible_qr(&self) -> Option<&ConnectionQr> {
        self.qr.as_ref().filter(|_| !self.qr_hidden)
    }

    /// 遮罩与二维码共用一个原生按钮。首次点击只揭开遮罩，下一次点击才进入大图。
    /// 眼睛可双向切换；独立放大按钮可能在遮罩启用前已有消息排队，不能借此显示口令。
    pub(super) fn activate_qr(&mut self, command: usize) -> bool {
        if self.qr.is_none() {
            return false;
        }
        match (self.page, command) {
            (Page::Connection, QR_TOGGLE) => self.qr_hidden = !self.qr_hidden,
            (Page::Connection, QR) if self.qr_hidden => self.qr_hidden = false,
            (Page::Connection, QR | QR_ZOOM) if self.visible_qr().is_some() => {
                self.navigate(Page::QrCode)
            }
            (Page::QrCode, QR) => self.navigate(Page::Connection),
            _ => return false,
        }
        true
    }

    /// 切页不触发服务启停，退出配置前由控制器处理草稿。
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
    theme::initialize(w);
    // 每种状态仅在启动时解码一次，保存为 GDI 可直接读取的自顶向下 BGRA 像素。
    for png in [
        include_bytes!("../assets/brand/host-day-idle.png").as_slice(),
        include_bytes!("../assets/brand/host-day.png").as_slice(),
        include_bytes!("../assets/brand/host-night-idle.png").as_slice(),
        include_bytes!("../assets/brand/host-night.png").as_slice(),
    ] {
        let mut pixels = image::load_from_memory(png)
            .expect("内嵌主机插画无效")
            .to_rgba8()
            .into_raw();
        for px in pixels.chunks_exact_mut(4) {
            px.swap(0, 2);
        }
        w.visual.scenery.push(pixels);
    }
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
    w.title_font = make_font(w.px(25), 700);
    w.heading_font = make_font(w.px(32), 700);
    w.visual.small_font = make_font(w.px(12), 400);
    w.visual.section_font = make_font(w.px(16), 600);
    w.visual.button_font = make_font(w.px(15), 600);
    w.visual.mono_font = make_font(w.px(14), 500);
    w.visual.header_icon = brand_icon(w.px(28) as u32).unwrap_or(null_mut());

    label(w, 202, "Codex Remote", w.visual.section_font);
    w.status = label(w, 204, "正在准备连接", w.heading_font);
    w.detail = label(w, 205, "正在检查电脑上的共享连接，请稍候…", w.font);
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
        w.font,
    );
    label(w, 206, "连接手机", w.title_font);
    label(w, 207, "打开手机 App，点击「扫码连接」", w.font);
    label(
        w,
        209,
        "二维码和链接含访问口令，请勿分享",
        w.visual.small_font,
    );
    label(w, 218, "点击二维码返回连接首页", w.font);
    w.notice = label(w, 210, "", w.font);
    label(w, 219, "偏好设置", w.title_font);
    label(w, 220, "通用", w.font);
    label(w, 213, "外观", w.visual.button_font);
    label(w, 221, "开机启动", w.visual.button_font);
    label(w, 222, "登录系统后自动启动并收起到托盘", w.font);
    label(w, 223, "关闭窗口时", w.visual.button_font);
    label(w, 224, "收起到托盘，保持手机连接", w.font);
    label(w, 290, dot::VIEW_LABEL, w.visual.button_font);
    label(
        w,
        291,
        "能登录主机的所有客户端都能查看，打开可能标为已读",
        w.font,
    );
    label(w, 292, dot::SEND_LABEL, w.visual.button_font);
    label(
        w,
        293,
        "能登录主机的所有客户端都能代表你向 Dot 发消息",
        w.font,
    );
    label(w, 294, RECOVERY_LABEL, w.visual.button_font);
    label(
        w,
        295,
        "故障时所有登录客户端均可重启桌面，可能中断任务",
        w.font,
    );
    label(w, 225, "关于", w.font);
    label(w, 226, "Codex Remote", w.visual.button_font);
    label(
        w,
        228,
        "退出后，电脑上的任务会继续运行。",
        w.visual.small_font,
    );
    label(
        w,
        229,
        &format!("版本 {} · Windows", env!("CARGO_PKG_VERSION")),
        w.font,
    );
    label(w, 230, "", w.title_font);
    label(w, 231, "", w.font);
    label(w, 232, "问题详情", w.title_font);
    label(w, 270, "", w.title_font);
    label(w, 271, "", w.font);
    for (id, name) in [
        (FOLLOW, "跟随系统"),
        (LIGHT, "浅色"),
        (DARK, "深色"),
        (MINIMIZE, "最小化"),
        (MAXIMIZE, "最大化"),
        (CLOSE, "关闭窗口并收起到托盘"),
        (DETAILS, "查看问题详情"),
        (DISMISS, "取消"),
        (ACCEPT, "确认"),
    ] {
        button(w, id, name);
    }
    w.start = button(w, START, "启动服务");
    w.stop_button = button(w, STOP, "停止服务");
    button(w, HIDE, "收起到托盘");
    w.copy = button(w, COPY, "复制连接链接");
    button(w, QR, QR_REVEAL_LABEL);
    button(w, QR_TOGGLE, "显示二维码");
    button(w, QR_ZOOM, "放大连接二维码");
    w.sync_qr_controls();
    button(w, HOME, "返回连接");
    button(w, SETTINGS, "偏好设置");
    button(w, BACK, "返回偏好设置");
    button(w, CONFIG, "连接配置");
    button(w, attachments::NAV, "附件管理");
    label(w, 280, "附件管理", w.title_font);
    label(w, 281, "手机等客户端上传到本机的图片和文件", w.font);
    label(w, 282, "本机占用", w.visual.small_font);
    label(w, 283, "", w.visual.section_font);
    label(w, 284, "保留期限", w.visual.button_font);
    label(w, 285, "默认永久保留，期限从上传时算起。确认后立即清理到期附件，之后每次启动服务时和运行期间每 24 小时检查一次。", w.font);
    label(w, 286, "手动清理", w.visual.button_font);
    label(w, 287, "手动清理也会删除未到期的附件。清理时会跳过使用中或状态不明的会话。历史消息会保留，已删除的附件无法恢复。", w.font);
    label(w, 288, "", w.font);
    button(w, attachments::REFRESH, "刷新");
    button(w, attachments::OPEN, "打开文件夹");
    button(w, attachments::CLEAR, "清理附件");
    for (id, _, title) in attachments::OPTIONS {
        button(w, id, title);
    }
    button(w, QUIT, "退出程序");
    button(w, REPAIR, "一键修复");
    button(w, CONFIRM_REPAIR, "确认重启");
    button(w, CANCEL_REPAIR, "取消");
    button(w, CONNECTION_SETTINGS, "连接配置");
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
    button(w, dot::VIEW, dot::VIEW_LABEL);
    button(w, dot::SEND, dot::SEND_LABEL);
    dot::sync(w);
    let repair = button(w, RECOVERY, RECOVERY_LABEL);
    let enabled = restore_recovery(&w.form.directory);
    codex_remote::set_recovery_enabled(enabled);
    set_switch(repair, RECOVERY_LABEL, enabled);
    // 配置使用真正的原生输入控件，保留选中、复制、粘贴和键盘导航能力。
    // 口令默认遮挡，页面切换后自动恢复遮挡。
    label(w, 239, "连接配置", w.title_font);
    label(w, 238, "更改这台电脑监听的地址、端口和访问口令。", w.font);
    for (id, title) in [
        (240, "监听地址"),
        (241, "端口"),
        (242, "固定访问口令（可选）"),
        (244, ""),
    ] {
        label(w, id, title, w.font);
    }
    for (id, title) in [
        (245, "所有网卡：0.0.0.0；仅本机：127.0.0.1。"),
        (246, "留空时，每次启动生成新口令；固定口令至少 12 个字符。"),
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
                wide("remote-error").as_ptr(),
                1usize as HANDLE,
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
    // 以原型的 940×624 为基准，在小工作区内收窄，避免把配置按钮压到任务栏下方。
    let width = w.px(940).min((work.right - work.left - 20).max(w.px(740)));
    let height = w.px(624).min((work.bottom - work.top - 18).max(w.px(538)));
    SetWindowPos(
        w.hwnd,
        null_mut(),
        (work.left + work.right - width) / 2,
        (work.top + work.bottom - height) / 2,
        width,
        height,
        SWP_NOZORDER | SWP_FRAMECHANGED,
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

/// 原生确认页只保存操作标识，不复制密码、地址等输入内容。默认焦点给取消键，避免连续回车误操作。
pub(super) unsafe fn ask(w: &mut Window, action: usize, title: &str, body: &str, button: &str) {
    form::conceal(w);
    w.visual.return_page = w.visual.page;
    w.visual.page = Page::Confirm(action);
    for (id, label) in [(270, title), (271, body), (ACCEPT, button)] {
        SetWindowTextW(GetDlgItem(w.hwnd, id as i32), wide(label).as_ptr());
    }
    layout(w);
    SetFocus(GetDlgItem(w.hwnd, DISMISS as i32));
}

/// 位于客户区的标题栏支持系统拖动和双击最大化，不干预内部子控件的鼠标事件。
pub(super) unsafe fn hit_test(hwnd: HWND, position: LPARAM) -> LRESULT {
    let mut p = POINT {
        x: position as i16 as i32,
        y: (position >> 16) as i16 as i32,
    };
    ScreenToClient(hwnd, &mut p);
    let mut r: RECT = std::mem::zeroed();
    GetClientRect(hwnd, &mut r);
    let dpi = GetDpiForWindow(hwnd).max(96) as i32;
    let edge = if IsZoomed(hwnd) == 0 { 5 * dpi / 96 } else { 0 };
    let area = match (
        p.x < edge,
        p.x >= r.right - edge,
        p.y < edge,
        p.y >= r.bottom - edge,
    ) {
        (true, _, true, _) => HTTOPLEFT,
        (_, true, true, _) => HTTOPRIGHT,
        (true, _, _, true) => HTBOTTOMLEFT,
        (_, true, _, true) => HTBOTTOMRIGHT,
        (true, _, _, _) => HTLEFT,
        (_, true, _, _) => HTRIGHT,
        (_, _, true, _) => HTTOP,
        (_, _, _, true) => HTBOTTOM,
        _ if p.y < 49 * dpi / 96 => {
            // 先让出标题区内真实按钮的点击区域。否则系统会把设置、返回或关闭操作当成拖动。
            let child = ChildWindowFromPointEx(
                hwnd,
                p,
                CWP_SKIPINVISIBLE | CWP_SKIPDISABLED | CWP_SKIPTRANSPARENT,
            );
            if !child.is_null()
                && child != hwnd
                && matches!(
                    GetDlgCtrlID(child) as usize,
                    SETTINGS | BACK | MINIMIZE | MAXIMIZE | CLOSE
                )
            {
                HTCLIENT
            } else {
                HTCAPTION
            }
        }
        _ => HTCLIENT,
    };
    area as LRESULT
}

pub(super) unsafe fn set_autorun(w: &mut Window, enabled: bool) {
    w.visual.autorun = enabled;
    set_switch(w.autostart, "开机启动", enabled);
}

/// 自绘开关只展示滑块。同步更新控件名称，让键盘用户和读屏软件也能识别功能与状态。
pub(super) unsafe fn set_switch(control: HWND, label: &str, enabled: bool) {
    SetPropW(
        control,
        wide("remote-checked").as_ptr(),
        enabled as usize as HANDLE,
    );
    let state = if enabled { "已开启" } else { "已关闭" };
    SetWindowTextW(control, wide(format!("{label}：{state}")).as_ptr());
    InvalidateRect(control, null(), 0);
}

/// 提交反馈固定在操作区上方，保持字段位置稳定；错误不用弹窗打断输入。
pub(super) unsafe fn form_message(w: &Window, message: &str, error: bool) {
    let control = GetDlgItem(w.hwnd, form::MESSAGE);
    SetPropW(
        control,
        wide("remote-error").as_ptr(),
        error as usize as HANDLE,
    );
    SetWindowTextW(control, wide(message).as_ptr());
    InvalidateRect(control, null(), 0);
}

/// 映射地址的保存错误在当前表单就地展示，不打断现有连接或弹出模态窗口。
pub(super) unsafe fn address_message(w: &Window, message: &str, error: bool) {
    let control = GetDlgItem(w.hwnd, address::MESSAGE);
    SetPropW(
        control,
        wide("remote-error").as_ptr(),
        error as usize as HANDLE,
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
        let g = Grid::new(w);
        let rect = RECT {
            left: w.px(g.center - 37),
            top: w.px(g.height / 2 - 130),
            right: w.px(g.center + 37),
            bottom: w.px(g.height / 2 - 55),
        };
        InvalidateRect(w.hwnd, &rect, 0);
    }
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
    w.title_font = make_font(w.px(25), 700);
    w.heading_font = make_font(w.px(32), 700);
    w.visual.small_font = make_font(w.px(12), 400);
    w.visual.section_font = make_font(w.px(16), 600);
    w.visual.button_font = make_font(w.px(15), 600);
    w.visual.mono_font = make_font(w.px(14), 500);
    let mut child = GetWindow(w.hwnd, GW_CHILD);
    while !child.is_null() {
        let font = match GetDlgCtrlID(child) {
            219 | 206 | 230 | 232 | 239 | 260 | 270 | 280 => w.title_font,
            204 => w.heading_font,
            202 | 283 => w.visual.section_font,
            213 | 221 | 223 | 226 | 284 | 286 | 290 | 292 | 294 => w.visual.button_font,
            209 | 228 | 245 | 246 | 251 | 263 | 264 | 265 | 282 => w.visual.small_font,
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
    w.visual.header_icon = brand_icon(w.px(28) as u32).unwrap_or(null_mut());
    SendMessageW(w.combo, CB_SETITEMHEIGHT, usize::MAX, w.px(42) as isize);
    SendMessageW(w.combo, CB_SETITEMHEIGHT, 0, w.px(38) as isize);
}

// 背景独立于子控件绘制，便于 DPI、外观切换和窗口尺寸变化时复用缓存。
#[path = "host_scene.rs"]
mod scene;
pub(super) use scene::paint;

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

pub(super) unsafe fn button_icon(id: usize, handle: HWND) -> Option<icons::Icon> {
    use icons::Icon;
    Some(match id {
        HOME => Icon::Back,
        FOLLOW | MAXIMIZE => Icon::Monitor,
        LIGHT => Icon::Sun,
        DARK => Icon::Moon,
        ACCEPT => Icon::Check,
        DISMISS | CLOSE => Icon::Back,
        MINIMIZE => Icon::Tray,
        DETAILS => Icon::Info,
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
        QR | QR_ZOOM => Icon::Expand,
        QR_TOGGLE => {
            if GetPropW(handle, wide("remote-selected").as_ptr()).is_null() {
                Icon::Eye
            } else {
                Icon::EyeClosed
            }
        }
        HIDE => Icon::Tray,
        CONFIG => Icon::Network,
        attachments::NAV => Icon::Attachment,
        attachments::OPEN => Icon::Folder,
        attachments::REFRESH => Icon::Restart,
        attachments::CLEAR => Icon::Trash,
        attachments::FOREVER..=attachments::QUARTER => Icon::Check,
        QUIT => Icon::Quit,
        BACK => Icon::Back,
        address::OPEN => Icon::Globe,
        address::SAVE => Icon::Check,
        address::CANCEL => Icon::Back,
        AUTOSTART => Icon::Power,
        dot::VIEW => Icon::Eye,
        dot::SEND => Icon::Radio,
        RECOVERY => Icon::Restart,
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

/// 闭眼时直接覆盖整个控件，不在底层绘制任何码点。锁和文字使用逻辑像素居中排列，
/// 既能适配紧凑窗口，又不会在高 DPI 显示器上挤进取景角。
unsafe fn draw_qr_mask(item: &DRAWITEMSTRUCT, dpi: f32, font: HFONT) {
    let dc = item.hDC;
    let rect = item.rcItem;
    let p = current(GetParent(item.hwndItem));
    fill(dc, &rect, if p.dark { 0x27253a } else { 0xf5f4fd });
    let center = rect.right as f32 / (2. * dpi);
    let canvas = Canvas::new(dc, dpi);
    icons::draw(
        canvas.graphics,
        dpi,
        icons::Icon::Lock,
        center - 16.,
        center - 32.,
        32.,
        p.accent,
    );
    drop(canvas);
    let mut label = RECT {
        top: ((center + 12.) * dpi).round() as i32,
        bottom: ((center + 32.) * dpi).round() as i32,
        ..rect
    };
    SetBkMode(dc, TRANSPARENT as i32);
    SetTextColor(dc, colorref(p.muted));
    let previous = SelectObject(dc, font);
    DrawTextW(
        dc,
        wide(QR_REVEAL_LABEL).as_ptr(),
        -1,
        &mut label,
        DT_CENTER | DT_SINGLELINE | DT_VCENTER | DT_NOPREFIX,
    );
    SelectObject(dc, previous);
}

/// 使用整数物理像素绘制二维码，四周保留四个模块的纯白留白。
/// 不经过渐变、圆角裁切或平滑缩放，避免高 DPI 下模块边界变模糊而难以识别。
unsafe fn draw_connection_qr(item: &DRAWITEMSTRUCT, scale: f32) {
    let dc = item.hDC;
    let rect = item.rcItem;
    let pointer = GetWindowLongPtrW(GetParent(item.hwndItem), GWLP_USERDATA) as *const Window;
    if pointer.is_null() {
        fill(dc, &rect, 0xFFFFFF);
        return;
    }
    let visual = &(*pointer).visual;
    if let Some(qr) = visual.visible_qr() {
        fill(dc, &rect, 0xFFFFFF);
        let modules = qr.size() + 8;
        let pixel = ((rect.right - rect.left).min(rect.bottom - rect.top) / modules).max(1);
        let left = rect.left + (rect.right - rect.left - modules * pixel) / 2 + 4 * pixel;
        let top = rect.top + (rect.bottom - rect.top - modules * pixel) / 2 + 4 * pixel;
        let black = CreateSolidBrush(colorref(0x1b1b2d));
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
    } else if visual.qr.is_some() {
        draw_qr_mask(item, scale, (*pointer).font);
    } else {
        fill(dc, &rect, 0xFFFFFF);
        let mut inset = RECT {
            left: rect.left + 14,
            top: rect.top + 28,
            right: rect.right - 14,
            bottom: rect.bottom - 14,
        };
        SetBkMode(dc, TRANSPARENT as i32);
        SetTextColor(dc, colorref(0x62627a));
        let previous = SelectObject(dc, (*pointer).font);
        DrawTextW(
            dc,
            wide(&visual.qr_message).as_ptr(),
            -1,
            &mut inset,
            DT_CENTER | DT_WORDBREAK | DT_NOPREFIX,
        );
        SelectObject(dc, previous);
        return;
    }
    // 两种状态共用原有四角，角标紧贴外围，不侵入四模块静区。
    let canvas = Canvas::new(dc, scale);
    let edge = (rect.right as f32 / scale) - 1.;
    for (x, y, dx, dy) in [
        (1., 1., 1., 1.),
        (edge, 1., -1., 1.),
        (edge, edge, -1., -1.),
        (1., edge, 1., -1.),
    ] {
        canvas.line(x, y, x + 24. * dx, y, 0x7863ff, 2.5);
        canvas.line(x, y, x, y + 24. * dy, 0x7863ff, 2.5);
    }
    drop(canvas);
    // 遮罩也可以通过 Tab 聚焦和空格激活，显隐两种状态均应标出当前焦点。
    if item.itemState & ODS_FOCUS != 0 {
        let focus = RECT {
            left: rect.left + 1,
            top: rect.top + 1,
            right: rect.right - 1,
            bottom: rect.bottom - 1,
        };
        DrawFocusRect(dc, &focus);
    }
}

pub(super) unsafe fn draw_item(item: &DRAWITEMSTRUCT) -> bool {
    let id = item.CtlID as usize;
    let mut rect = item.rcItem;
    let dc = item.hDC;
    let dpi = GetDpiForWindow(item.hwndItem).max(96) as f32 / 96.0;
    if id == QR && item.CtlType == ODT_BUTTON {
        draw_connection_qr(item, dpi);
        return true;
    }
    let p = current(GetParent(item.hwndItem));
    if item.CtlType == ODT_STATIC {
        if !copy_background(item.hwndItem, dc, &rect) {
            fill(dc, &rect, p.bg);
        }
        let error = !GetPropW(item.hwndItem, wide("remote-error").as_ptr()).is_null();
        let local = !GetPropW(item.hwndItem, wide("remote-selected").as_ptr()).is_null();
        let color = if error {
            p.red
        } else {
            match id {
                209 if local => p.amber,
                210 => {
                    if p.dark {
                        0x68e0bf
                    } else {
                        0x0d805e
                    }
                }
                205 | 207 | 209 | 215 | 218 | 220 | 222 | 224 | 225 | 228 | 229 | 231 | 238
                | 244 | 245 | 246 | 251 | 261 | 263 | 264 | 265 | 271 | 281 | 282 | 285 | 287
                | 291 | 293 | 295 => p.muted,
                288 => p.accent,
                _ => p.text,
            }
        };
        SetBkMode(dc, TRANSPARENT as i32);
        SetTextColor(dc, colorref(color));
        let font = GetPropW(item.hwndItem, wide("remote-font").as_ptr()) as HFONT;
        let previous = SelectObject(dc, font);
        let caption = wide(text(item.hwndItem));
        let centered = matches!(id, 206 | 207 | 209 | 210 | 218 | 230 | 231 | 270 | 271)
            || (id == 205 && IsWindowVisible(GetDlgItem(GetParent(item.hwndItem), 232)) == 0);
        let multiline = matches!(
            id,
            205 | 231 | 251 | 261 | 263 | 265 | 271 | 285 | 287 | 288
        );
        let flags = DT_NOPREFIX
            | if multiline {
                DT_WORDBREAK | DT_END_ELLIPSIS
            } else {
                DT_SINGLELINE | DT_VCENTER | DT_END_ELLIPSIS
            }
            | if centered { DT_CENTER } else { DT_LEFT };
        if id == 209 {
            let mut size: SIZE = std::mem::zeroed();
            GetTextExtentPoint32W(dc, caption.as_ptr(), (caption.len() - 1) as i32, &mut size);
            let canvas = Canvas::new(dc, dpi);
            let left = ((rect.right - size.cx) as f32 / dpi / 2. - 11.).max(0.);
            icons::draw(
                canvas.graphics,
                dpi,
                if local {
                    icons::Icon::Alert
                } else {
                    icons::Icon::Lock
                },
                left,
                (rect.bottom as f32 / dpi - 14.) / 2.,
                14.,
                color,
            );
            rect.left += (19. * dpi) as i32;
        }
        DrawTextW(dc, caption.as_ptr(), -1, &mut rect, flags);
        SelectObject(dc, previous);
        return true;
    }
    if item.CtlType == ODT_COMBOBOX {
        fill(dc, &rect, p.field);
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
            fill(dc, &rect, p.soft);
        }
        rect.left += (14.0 * dpi) as i32;
        rect.right -= (8.0 * dpi) as i32;
        SetBkMode(dc, TRANSPARENT as i32);
        SetTextColor(
            dc,
            colorref(if item.itemState & ODS_DISABLED != 0 {
                p.muted
            } else {
                p.text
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
    let hwnd = item.hwndItem;
    let p = current(GetParent(hwnd));
    let dpi = GetDpiForWindow(hwnd).max(96) as f32 / 96.;
    if !copy_background(hwnd, dc, &rect) {
        fill(dc, &rect, p.bg);
    }
    let width = (rect.right - rect.left) as f32 / dpi;
    let height = (rect.bottom - rect.top) as f32 / dpi;
    let c = Canvas::new(dc, dpi);
    let disabled = item.itemState & ODS_DISABLED != 0;
    let pressed = item.itemState & ODS_SELECTED != 0;
    let hover = if pressed {
        1.
    } else {
        GetPropW(hwnd, wide("remote-hover").as_ptr()) as usize as f32 / 100.
    };
    let selected = !GetPropW(hwnd, wide("remote-selected").as_ptr()).is_null();
    let focused = item.itemState & ODS_FOCUS != 0;
    let name = text(hwnd);
    let mut color = p.text;
    let mut fill = None;
    let mut border = None;
    let segment = matches!(
        id,
        FOLLOW | LIGHT | DARK | attachments::FOREVER..=attachments::QUARTER
    );
    let title_bar = matches!(id, CLOSE | MAXIMIZE | MINIMIZE);
    let nav = matches!(id, SETTINGS | CONFIG | HOME | attachments::NAV) && name != "设置";
    let primary = matches!(
        id,
        COPY | START | form::SAVE | address::SAVE | CONFIRM_REPAIR | ACCEPT
    ) || id == REPAIR && name != "更新连接"
        || id == CONNECTION_SETTINGS && width > 180.;
    let switch = matches!(id, AUTOSTART | dot::VIEW | dot::SEND | RECOVERY);
    if switch {
        let checked = !GetPropW(hwnd, wide("remote-checked").as_ptr()).is_null();
        let track = if disabled {
            p.line
        } else if checked {
            p.purple
        } else if p.dark {
            0x58596f
        } else {
            0xb2b3c8
        };
        c.rounded(
            2.,
            3.,
            width - 4.,
            height - 6.,
            (height - 6.) / 2.,
            track,
            None,
        );
        let d = height - 12.;
        c.ellipse(
            if checked { width - d - 5. } else { 5. },
            6.,
            d,
            d,
            argb(0xffffff),
            None,
        );
    } else if primary {
        let action = if id == ACCEPT
            && matches!(
                name.as_str(),
                "退出程序" | "停止服务" | "放弃更改" | "确认清理" | "确认启用"
            ) {
            0xc23850
        } else {
            p.purple
        };
        fill = Some(if disabled {
            mix(p.bg, action, 0.47)
        } else {
            mix(action, 0x251e73, hover * 0.25)
        });
        color = 0xffffff;
    } else if segment || nav {
        if selected {
            fill = Some(p.bg);
            color = p.accent;
        } else {
            color = if id == HOME || segment {
                p.muted
            } else {
                p.text
            };
            if hover > 0. {
                fill = Some(mix(p.chip, p.bg, hover * 0.72));
            }
        }
    } else if matches!(id, HIDE | STOP | CONNECTION_SETTINGS) {
        fill = Some(mix(if p.dark { 0x3b3c64 } else { 0xf6f7ff }, p.bg, hover));
        border = Some(if p.dark { 0x54547a } else { 0xffffff });
        if id == STOP && hover > 0. {
            color = p.red;
        }
    } else if id == QR_TOGGLE {
        fill = Some(mix(p.soft, p.accent, hover * 0.1));
        color = p.accent;
    } else if matches!(id, REPAIR | attachments::OPEN) {
        fill = Some(p.soft);
        color = p.accent;
    } else if matches!(id, DISMISS | CANCEL_REPAIR | address::CANCEL)
        || id == BACK && name == "取消"
    {
        fill = Some(mix(p.bg, p.chip, hover));
        border = Some(p.line);
    } else {
        color = if matches!(id, QUIT | attachments::CLEAR) {
            p.red
        } else if title_bar {
            p.text
        } else {
            p.muted
        };
        if hover > 0. {
            fill = Some(if id == CLOSE {
                color = 0xffffff;
                0xc23850
            } else {
                mix(p.bg, p.soft, hover)
            });
        }
    }
    if let Some(background) = fill {
        c.rounded(
            0.5,
            0.5,
            width - 1.,
            height - 1.,
            if segment || title_bar { 7. } else { 11. },
            background,
            border,
        );
    }
    if focused {
        let path = c.path(2., 2., width - 4., height - 4., 8.);
        let mut pen = null_mut();
        GdipCreatePen1(
            argb(if primary { 0xffffff } else { p.accent }),
            1.4 * dpi,
            UnitPixel,
            &mut pen,
        );
        GdipDrawPath(c.graphics, pen, path);
        GdipDeletePen(pen);
        GdipDeletePath(path);
    }
    if switch {
        return;
    }
    if title_bar {
        let x = width / 2.;
        let y = height / 2.;
        match id {
            MINIMIZE => c.line(x - 6., y, x + 6., y, color, 1.3),
            MAXIMIZE => {
                let restore = IsZoomed(GetParent(hwnd)) != 0;
                if restore {
                    c.rounded(
                        x - 3.,
                        y - 7.,
                        10.,
                        10.,
                        1.,
                        fill.unwrap_or(p.bg),
                        Some(color),
                    );
                }
                c.rounded(
                    x - 5.,
                    y - 5.,
                    10.,
                    10.,
                    1.,
                    fill.unwrap_or(p.bg),
                    Some(color),
                );
            }
            _ => {
                c.line(x - 5., y - 5., x + 5., y + 5., color, 1.3);
                c.line(x - 5., y + 5., x + 5., y - 5., color, 1.3);
            }
        }
        return;
    }
    if matches!(id, form::REVEAL | QR_TOGGLE | QR_ZOOM) {
        let size = match id {
            QR_TOGGLE => 20.,
            QR_ZOOM => 16.,
            _ => 18.,
        };
        if let Some(icon) = button_icon(id, hwnd) {
            icons::draw(
                c.graphics,
                dpi,
                icon,
                (width - size) / 2.,
                (height - size) / 2.,
                size,
                color,
            );
        }
        return;
    }
    drop(c);
    SetBkMode(dc, TRANSPARENT as i32);
    SetTextColor(dc, colorref(color));
    let previous = SelectObject(dc, GetPropW(hwnd, wide("remote-font").as_ptr()));
    // 紧凑分段按钮只显示文字。原生名称与图标按钮的可访问名称始终保留。
    let caption = wide(if id == REPAIR && name == "更新连接" {
        "当前连接可用，点击更新连接"
    } else {
        &name
    });
    let mut align = DT_CENTER;
    if !segment && name != "取消" && id != ACCEPT {
        if let Some(icon) = button_icon(id, hwnd) {
            let mut size: SIZE = std::mem::zeroed();
            GetTextExtentPoint32W(dc, caption.as_ptr(), (caption.len() - 1) as i32, &mut size);
            let x = if nav {
                14.
            } else {
                ((width - (size.cx as f32 / dpi + 24.)) / 2.).max(5.)
            };
            let canvas = Canvas::new(dc, dpi);
            icons::draw(
                canvas.graphics,
                dpi,
                icon,
                x,
                (height - 17.) / 2.,
                17.,
                color,
            );
            rect.left = ((x + 24.) * dpi).round() as i32;
            rect.right -= (4. * dpi) as i32;
            align = DT_LEFT;
        }
    }
    DrawTextW(
        dc,
        caption.as_ptr(),
        -1,
        &mut rect,
        align | DT_VCENTER | DT_SINGLELINE | DT_NOPREFIX | DT_END_ELLIPSIS,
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
    let p = current(GetParent(hwnd));
    if !copy_background(hwnd, dc, &rect) {
        fill(dc, &rect, p.bg);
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
        11.0,
        p.field,
        Some(if focused {
            p.accent
        } else if hover {
            0xB1C2E3
        } else {
            p.line
        }),
    );
    icons::draw(
        canvas.graphics,
        dpi,
        icons::Icon::Wifi,
        14.0,
        (height - 18.0) / 2.0,
        18.0,
        if IsWindowEnabled(hwnd) != 0 {
            p.accent
        } else {
            p.muted
        },
    );
    let center = height / 2.0;
    canvas.line(
        width - 29.0,
        center - 2.0,
        width - 24.0,
        center + 3.0,
        p.muted,
        1.5,
    );
    canvas.line(
        width - 24.0,
        center + 3.0,
        width - 19.0,
        center - 2.0,
        p.muted,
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
            p.text
        } else {
            p.muted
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
    let p = current(hwnd);
    SetTextColor(dc, colorref(p.text));
    SetBkColor(dc, colorref(p.field));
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
