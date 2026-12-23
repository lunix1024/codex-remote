//! 所有坐标均以 96 DPI 的逻辑像素计算。原生控件与背景绘制共用这一份几何数据，
//! 避免跨屏缩放后输入框边线、扫码框和鼠标命中区域错位。
use super::*;

pub(super) struct Grid {
    pub width: i32,
    pub height: i32,
    pub split: i32,
    pub center: i32,
    pub x: i32,
    pub y: i32,
    pub span: i32,
    pub port: i32,
    pub qr: i32,
    pub qr_y: i32,
    pub side: bool,
}

impl Grid {
    pub unsafe fn new(w: &Window) -> Self {
        let (width, height) = dimensions(w);
        let side = matches!(
            w.visual.page,
            Page::Preferences | Page::Configuration | Page::Attachments
        );
        let split = if side {
            (width * 26 / 100).clamp(196, 260)
        } else {
            // 左栏最多占完整竖幅的宽度，宽屏多余空间用于连接面板，不复制两侧山脊。
            (width * 443 / 1000).min(width - 406).min(height * 2 / 3)
        };
        let center = split + (width - split) / 2;
        let span = if side {
            (width - split - 2 * ((width - 600) / 7).clamp(26, 50)).min(648)
        } else {
            (width - split - 58).min(364)
        };
        let x = center - span / 2;
        let y = ((height - 624) / 2 + 64).max(33);
        let port = (span / 4).clamp(108, 140);
        let update = w.connection.phase == connection::Phase::UpdateAvailable;
        let qr = (height - 371 - if update { 38 } else { 0 }).clamp(158, 222);
        let qr_y = (height - qr) / 2 - 27 + if update { 21 } else { 0 };
        Self {
            width,
            height,
            split,
            center,
            x,
            y,
            span,
            port,
            qr,
            qr_y,
            side,
        }
    }
    pub fn margin(&self) -> i32 {
        ((self.split - 275) / 3).clamp(18, 38)
    }
    pub fn qr_top(&self) -> i32 {
        self.qr_y + self.qr + 28
    }

    /// 前景控件与背景图标共享六行偏好设置的起点、行高和“关于”区域的起点。
    /// 最小窗口也给每行双行文字留下 46 个逻辑像素，底部为版本与退出操作预留空间。
    pub fn preference_rows(&self) -> (i32, i32, i32) {
        let start = self.y + 68;
        let gap = ((self.height - start - 159) / 6).clamp(46, 82);
        (start, gap, start + 6 * gap)
    }
}

/// 前景仅用 Win32 原生控件，隐藏的页面不进入 Tab 顺序。每次布局同时更新视觉与键盘顺序。
pub(in super::super) unsafe fn layout(w: &Window) {
    use connection::Phase;
    if w.combo.is_null() {
        return;
    }
    let grid = Grid::new(w);
    let Grid {
        width,
        height,
        split,
        center,
        x,
        y,
        span,
        port,
        qr,
        qr_y,
        side,
    } = grid;
    let focused = GetFocus();
    let mut visible = Vec::new();
    let mut place = |id: usize, left: i32, top: i32, cw: i32, ch: i32| {
        let hwnd = GetDlgItem(w.hwnd, id as i32);
        debug_assert!(!hwnd.is_null(), "控件 {id} 不存在");
        SetWindowPos(
            hwnd,
            HWND_BOTTOM,
            w.px(left),
            w.px(top),
            w.px(cw),
            w.px(ch),
            SWP_NOACTIVATE | SWP_NOREDRAW | SWP_SHOWWINDOW,
        );
        visible.push(hwnd);
    };
    let caption = |id: usize, title: &str| {
        let ctl = GetDlgItem(w.hwnd, id as i32);
        if text(ctl) != title {
            SetWindowTextW(ctl, wide(title).as_ptr());
        }
    };
    let select = |id: usize, active: bool| {
        SetPropW(
            GetDlgItem(w.hwnd, id as i32),
            wide("remote-selected").as_ptr(),
            active as usize as HANDLE,
        );
    };
    let margin = grid.margin();
    let ready = w.connection_ready();
    let update = w.connection.phase == Phase::UpdateAvailable;
    let head_y = (height * 15 / 100).clamp(72, 112);
    let brand_x = if side { 26 } else { 30 };
    place(202, brand_x + 38, 23, split - brand_x - 44, 30);
    select(SETTINGS, w.visual.page == Page::Preferences);
    select(CONFIG, w.visual.page == Page::Configuration);
    select(attachments::NAV, w.visual.page == Page::Attachments);
    if side {
        caption(HOME, "返回连接");
        caption(SETTINGS, "偏好设置");
        place(HOME, 20, 84, split - 40, 37);
        place(SETTINGS, 20, 143, split - 40, 45);
        place(CONFIG, 20, 194, split - 40, 45);
        place(attachments::NAV, 20, 245, split - 40, 45);
    } else {
        // 避免长主机名和服务状态在小屏幕上互相挤压。完整名称保留在静态控件里。
        place(204, margin + 30, head_y, split - margin - 38, 46);
        place(215, margin + 25, head_y + 56, split - margin - 43, 24);
        if w.visual.page == Page::Connection {
            caption(SETTINGS, "设置");
            place(SETTINGS, width - 214, 7, 78, 36);
            place(HIDE, margin, head_y + 104, 120, 38);
            if ready || w.connection.awaiting_restart() {
                place(STOP, margin + 129, head_y + 104, 104, 38);
            } else if w.connection.phase == Phase::Fault && w.connection.bind_error {
                // 右侧已提供修改端口的入口。用户释放占用的端口后，可直接重试原设置。
                place(REPAIR, margin + 129, head_y + 104, 108, 38);
            } else if matches!(w.connection.phase, Phase::Stopped | Phase::Fault) {
                place(CONNECTION_SETTINGS, margin + 129, head_y + 104, 108, 38);
            }
        }
    }
    match w.visual.page {
        Page::Connection if ready => {
            if update {
                place(REPAIR, center - 146, qr_y - 132, 292, 36);
            }
            place(206, x, qr_y - 97, span, 38);
            if w.account_notice.is_some() {
                // 复用多行详情控件显示两行短提示，位置仍位于标题与二维码之间。
                // 下方的口令提醒、地址选择和复制反馈始终独立，不随账号状态变化。
                place(205, x, qr_y - 54, span, 48);
            } else {
                place(207, x, qr_y - 54, span, 24);
            }
            let qr_x = center - qr / 2;
            place(QR, qr_x, qr_y, qr, qr);
            if w.visual.qr.is_some() {
                // 遮罩与眼睛都能显示二维码。独立放大按钮仅在二维码可见时进入布局和 Tab 顺序。
                let right = qr_x + qr + 8;
                let hidden = w.visual.qr_hidden;
                caption(
                    QR,
                    if hidden {
                        QR_REVEAL_LABEL
                    } else {
                        "点击放大连接二维码"
                    },
                );
                caption(
                    QR_TOGGLE,
                    if hidden {
                        "显示二维码"
                    } else {
                        "隐藏二维码"
                    },
                );
                select(QR_TOGGLE, hidden);
                place(QR_TOGGLE, right, qr_y, 32, 32);
                if !hidden {
                    place(QR_ZOOM, right, qr_y + qr - 32, 32, 32);
                }
            } else {
                caption(QR, &w.visual.qr_message);
            }
            let top = grid.qr_top();
            place(LINKS, center - 172, top, 344, 240);
            place(COPY, center - 172, top + 59, 344, 47);
            let local = url::Url::parse(&text(w.link)).ok().is_some_and(|url| {
                matches!(url.host(), Some(url::Host::Ipv4(ip)) if ip.is_loopback())
                    || matches!(url.host(),Some(url::Host::Ipv6(ip)) if ip.is_loopback())
                    || url.host_str() == Some("localhost")
            });
            caption(
                209,
                if local {
                    "该地址仅限本机，请选择手机可访问的地址"
                } else {
                    "二维码和链接含访问口令，请勿分享"
                },
            );
            select(209, local);
            if w.visual.copied_until.is_some() {
                place(210, x, top + 119, span, 24);
            } else {
                place(209, x, top + 119, span, 24);
            }
        }
        Page::Connection => {
            let base = height / 2 - 42;
            let (title, subtitle) = match w.connection.phase {
                Phase::Stopped => ("等待启动服务", "启动后，手机就能扫码连接这台电脑。"),
                Phase::Fault if w.connection.bind_error => (
                    "监听地址不可用",
                    "端口可能被占用，或监听地址不属于这台电脑。",
                ),
                Phase::Fault if w.connection.awaiting_restart() => (
                    "暂时无法连接",
                    "Codex App 的共享连接需要修复。重启前会请你确认。",
                ),
                Phase::Fault => ("暂时无法连接", "请查看问题详情，处理后重试连接。"),
                Phase::ConfirmRestart => ("重启 Codex App？", ""),
                Phase::WaitingForExit => ("请完全退出 ChatGPT", ""),
                _ => ("", ""),
            };
            let status = text(w.status);
            caption(230, if title.is_empty() { &status } else { title });
            place(230, x, base, span, 38);
            if subtitle.is_empty() {
                place(205, x, base + 53, span, 62);
            } else {
                caption(231, subtitle);
                place(231, x, base + 53, span, 62);
            }
            let top = base + 121;
            match w.connection.phase {
                Phase::Stopped => place(START, x, top, span, 46),
                Phase::Fault => {
                    if w.connection.bind_error {
                        place(CONNECTION_SETTINGS, x, top, span, 46);
                    } else {
                        place(REPAIR, x, top, span, 46);
                    }
                    place(DETAILS, center - 91, top + 58, 182, 36);
                }
                Phase::ConfirmRestart => {
                    place(CANCEL_REPAIR, center - 134, top, 112, 44);
                    place(CONFIRM_REPAIR, center - 10, top, 144, 44);
                }
                Phase::WaitingForExit => place(CANCEL_REPAIR, center - 84, top + 10, 168, 44),
                _ => {}
            }
        }
        Page::Preferences => {
            place(219, x, y, span, 36);
            place(220, x, y + 41, span, 22);
            let (row, gap, about) = grid.preference_rows();
            let a = x + 51;
            place(213, a, row + gap / 2 - 13, 100, 26);
            for (n, id) in [FOLLOW, LIGHT, DARK].into_iter().enumerate() {
                select(id, w.visual.theme == id);
                place(
                    id,
                    x + span - 180 + [0, 80, 130][n],
                    row + gap / 2 - 16,
                    [80, 50, 50][n],
                    32,
                );
            }
            for (num, id, switch) in [
                (1, 221, Some(AUTOSTART)),
                (2, 223, None),
                (3, 290, Some(dot::VIEW)),
                (4, 292, Some(dot::SEND)),
                (5, 294, Some(RECOVERY)),
            ] {
                let mid = row + num * gap + gap / 2;
                place(id, a, mid - 23, span - 110, 23);
                place(id + 1, a, mid + 1, span - 108, 22);
                if let Some(button) = switch {
                    place(button, x + span - 49, mid - 16, 49, 32);
                }
            }
            // 产品名和版本改为并排，缩放到小窗口时仍能保留两行完整的权限风险提示。
            place(225, x, about + 8, span, 24);
            place(226, a, about + 39, 125, 24);
            place(229, a + 132, about + 39, span - 188, 24);
            place(228, x, height - 66, span - 140, 28);
            place(QUIT, x + span - 117, height - 72, 117, 40);
        }
        Page::Attachments => {
            let view = &w.upload_status;
            let online = !view.directory.is_empty() && !w.stopping;
            let ready = online && !view.busy;
            let enable = |id: usize, enabled: bool| {
                EnableWindow(GetDlgItem(w.hwnd, id as i32), enabled as i32);
            };
            place(280, x, y, span, 36);
            place(281, x, y + 44, span, 24);
            place(282, x + 16, y + 97, span - 232, 22);
            caption(283, &view.summary);
            place(283, x + 16, y + 122, span - 232, 27);
            place(attachments::REFRESH, x + span - 213, y + 104, 78, 38);
            enable(attachments::REFRESH, ready);
            place(attachments::OPEN, x + span - 130, y + 104, 118, 38);
            enable(attachments::OPEN, online);
            place(284, x, y + 200, 120, 30);
            for (n, (id, days, _)) in attachments::OPTIONS.into_iter().enumerate() {
                select(id, view.days == days);
                enable(id, ready);
                place(
                    id,
                    x + span - 294 + [0, 86, 154, 222][n],
                    y + 199,
                    if n == 0 { 86 } else { 68 },
                    32,
                );
            }
            place(285, x, y + 251, span, 58);
            place(286, x, y + 337, 180, 30);
            place(attachments::CLEAR, x + span - 118, y + 331, 118, 40);
            enable(attachments::CLEAR, ready && view.can_clear);
            place(287, x, y + 383, span, 58);
            caption(288, &view.message);
            place(288, x, y + 443, span, 54);
        }
        Page::Configuration => {
            place(239, x, y, span, 36);
            place(238, x, y + 44, span, 25);
            let pos = y + 91;
            place(240, x, pos, span - port - 16, 22);
            place(241, x + span - port, pos, port, 22);
            place(form::HOST, x + 13, pos + 39, span - port - 42, 24);
            place(form::PORT, x + span - port + 13, pos + 39, port - 26, 24);
            place(245, x, pos + 80, span, 22);
            place(242, x, pos + 124, span, 22);
            place(form::PASSWORD, x + 13, pos + 163, span - 63, 24);
            place(form::REVEAL, x + span - 44, pos + 156, 38, 36);
            place(246, x, pos + 204, span, 22);
            place(244, x + 39, pos + 246, span - 49, 28);
            place(
                form::MESSAGE as usize,
                x,
                pos + 288,
                span,
                (height - 86 - pos - 288).max(34),
            );
            caption(BACK, "取消");
            place(form::RELOAD, x, height - 72, 118, 42);
            place(BACK, x + span - 248, height - 72, 78, 42);
            place(form::SAVE, x + span - 158, height - 72, 158, 42);
        }
        Page::CustomAddress => {
            let start = height / 2 - 177;
            place(260, x, start, span, 38);
            place(261, x, start + 47, span, 42);
            place(262, x, start + 101, span, 24);
            place(address::INPUT, x + 13, start + 142, span - 26, 24);
            place(263, x, start + 186, span, 33);
            place(264, x, start + 222, span, 24);
            place(address::MESSAGE as usize, x, start + 252, span, 54);
            place(address::CANCEL, x + span - 226, start + 318, 80, 42);
            place(address::SAVE, x + span - 134, start + 318, 134, 42);
        }
        Page::QrCode => {
            caption(BACK, "返回连接首页");
            caption(QR, "点击二维码返回连接首页");
            place(BACK, split + 15, 12, 164, 40);
            let n = (height - 136).min(width - split - 52).min(560);
            place(QR, center - n / 2, (height - n) / 2, n, n);
            place(218, x, (height + n) / 2 + 14, span, 25);
        }
        Page::Details => {
            caption(BACK, "返回连接首页");
            place(BACK, split + 15, 12, 164, 40);
            place(232, x, 90, span, 40);
            place(205, x, 152, span, height - 188);
        }
        Page::Confirm(_) => {
            let top = height / 2 - 64;
            place(270, x, top, span, 45);
            place(271, x, top + 61, span, 75);
            place(DISMISS, center - 122, top + 150, 90, 42);
            place(ACCEPT, center - 22, top + 150, 144, 42);
        }
    }
    // 系统外框仍负责最大化、跨屏和拖动。保留原生按钮的辅助名称和键盘操作。
    caption(
        MAXIMIZE,
        if IsZoomed(w.hwnd) != 0 {
            "还原窗口"
        } else {
            "最大化"
        },
    );
    for (i, id) in [MINIMIZE, MAXIMIZE, CLOSE].into_iter().enumerate() {
        place(id, width - 126 + i as i32 * 41, 4, 41, 42);
    }
    let mut child = GetWindow(w.hwnd, GW_CHILD);
    while !child.is_null() {
        if !visible.contains(&child) {
            ShowWindow(child, SW_HIDE);
        }
        child = GetWindow(child, GW_HWNDNEXT);
    }
    if !focused.is_null() && visible.contains(&focused) && IsWindowEnabled(focused) != 0 {
        SetFocus(focused);
    }
    // 子控件的底色取自父窗口，主题和插画切换后也要一起重绘。
    RedrawWindow(w.hwnd, null(), null_mut(), RDW_INVALIDATE | RDW_ALLCHILDREN);
}
