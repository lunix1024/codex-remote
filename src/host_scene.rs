//! 插画与输入框共用离屏背景。整帧完成后才替换旧缓存，不读取屏幕或其他窗口的内容。
use super::*;
use connection::Phase;
use icons::Icon;

/// 以最近邻渲染像素插画。额外高度只延长上方天空，宽屏下保持天线纵横比。
unsafe fn landscape(w: &Window, dc: HDC, g: &Grid, night: bool) {
    let width = w.px(g.split);
    let height = w.px(g.height);
    let live = !g.side && w.connection_ready();
    let index = 2 * night as usize + live as usize;
    let pixels = &w.visual.scenery[index];
    let info = BITMAPINFO {
        bmiHeader: BITMAPINFOHEADER {
            biSize: std::mem::size_of::<BITMAPINFOHEADER>() as u32,
            biWidth: 208,
            biHeight: -312,
            biPlanes: 1,
            biBitCount: 32,
            biCompression: BI_RGB,
            ..std::mem::zeroed()
        },
        ..std::mem::zeroed()
    };
    let sky = if night { 0x191934 } else { 0xe3e8ff };
    fill(
        dc,
        &RECT {
            left: 0,
            top: 0,
            right: width,
            bottom: height,
        },
        sky,
    );
    // 布局以插画的宽高比限制左栏宽度。只在天顶留白，不裁切天线、信号波纹和底座。
    let art_height = (width * 3 / 2).min(height);
    let bottom = height - art_height;
    SetStretchBltMode(dc, COLORONCOLOR);
    StretchDIBits(
        dc,
        0,
        bottom,
        width,
        art_height,
        0,
        0,
        208,
        312,
        pixels.as_ptr().cast(),
        &info,
        DIB_RGB_COLORS,
        SRCCOPY,
    );
    if g.side || bottom > w.px(36) {
        // 侧栏的上半部只留纯色底，向下逐渐融入天空，避免导航文字压住星星。
        let fade = if g.side { w.px(164) } else { w.px(64) };
        let mut blend = Vec::with_capacity(4 * fade as usize);
        for line in 0..fade {
            let a = (255 * (fade - line) / fade) as u32;
            for c in [sky & 255, (sky >> 8) & 255, (sky >> 16) & 255] {
                blend.push((c * a / 255) as u8);
            }
            blend.push(a as u8);
        }
        let canvas = Canvas::new(dc, 1.);
        let mut layer = null_mut();
        // 32 位 PARGB 小条带只用于天空最上方，像素地形不参与平滑插值。
        const PIXEL_FORMAT_32BPP_PARGB: i32 = 0x000e200b;
        if GdipCreateBitmapFromScan0(
            1,
            fade,
            4,
            PIXEL_FORMAT_32BPP_PARGB,
            blend.as_mut_ptr(),
            &mut layer,
        ) == 0
        {
            GdipSetInterpolationMode(canvas.graphics, InterpolationModeNearestNeighbor);
            GdipSetPixelOffsetMode(canvas.graphics, PixelOffsetModeHalf);
            GdipDrawImageRectI(canvas.graphics, layer.cast(), 0, bottom, width, fade);
            GdipDisposeImage(layer.cast());
        }
    }
}

pub(in super::super) unsafe fn paint(w: &Window, target: HDC) {
    let mut rect: RECT = std::mem::zeroed();
    GetClientRect(w.hwnd, &mut rect);
    if rect.right <= 0 || rect.bottom <= 0 || w.visual.scenery.len() != 4 {
        return;
    }
    let dc = CreateCompatibleDC(target);
    let bitmap = CreateCompatibleBitmap(target, rect.right, rect.bottom);
    let old = SelectObject(dc, bitmap);
    let p = current(w.hwnd);
    let g = Grid::new(w);
    let Grid {
        width,
        height,
        center,
        x,
        y,
        span,
        port,
        side,
        ..
    } = g;
    fill(dc, &rect, p.bg);
    landscape(w, dc, &g, p.dark);
    let bx = if side { 26 } else { 30 };
    let saved = SaveDC(dc);
    let clip = CreateRoundRectRgn(
        w.px(bx),
        w.px(24),
        w.px(bx + 28),
        w.px(52),
        w.px(14),
        w.px(14),
    );
    SelectClipRgn(dc, clip);
    DrawIconEx(
        dc,
        w.px(bx),
        w.px(24),
        w.visual.header_icon,
        w.px(28),
        w.px(28),
        0,
        null_mut(),
        DI_NORMAL,
    );
    RestoreDC(dc, saved);
    DeleteObject(clip);
    let c = Canvas::new(dc, w.dpi as f32 / 96.);
    let symbol = |ico, x: i32, y: i32, n: i32, color| {
        icons::draw(
            c.graphics, c.scale, ico, x as f32, y as f32, n as f32, color,
        )
    };
    let rule = |yy: i32| {
        c.line(
            x as f32,
            yy as f32,
            (x + span) as f32,
            yy as f32,
            p.line,
            0.75,
        )
    };
    let field = |id: usize, l: i32, t: i32, n: i32, error: bool| {
        let focus = GetFocus() == GetDlgItem(w.hwnd, id as i32);
        c.rounded(
            l as f32,
            t as f32,
            n as f32,
            45.,
            11.,
            p.field,
            Some(if error {
                p.red
            } else if focus {
                p.accent
            } else {
                p.line
            }),
        );
    };
    if !side {
        let margin = g.margin();
        let top = (height * 15 / 100).clamp(72, 112);
        let dot = match w.connection.phase {
            Phase::Ready | Phase::UpdateAvailable => 0x11b889,
            Phase::Fault | Phase::ConfirmRestart | Phase::WaitingForExit => 0xea972e,
            Phase::Stopped => 0x9193ac,
            _ => p.accent,
        };
        c.ellipse(
            margin as f32,
            (top + 11) as f32,
            24.,
            24.,
            0x34000000 | dot,
            None,
        );
        c.ellipse(
            (margin + 6) as f32,
            (top + 17) as f32,
            12.,
            12.,
            argb(dot),
            None,
        );
        symbol(Icon::Monitor, margin + 1, top + 60, 17, p.muted);
        if w.visual.page == Page::Connection {
            c.line(
                (width - 136) as f32,
                15.,
                (width - 136) as f32,
                35.,
                p.line,
                1.,
            );
        }
    }
    match w.visual.page {
        Page::Preferences => {
            let (start, gap, about) = g.preference_rows();
            let tile = |mid: i32, icon: Icon| {
                c.rounded(x as f32, (mid - 18) as f32, 37., 37., 10., p.soft, None);
                symbol(icon, x + 9, mid - 9, 19, p.accent);
            };
            for (n, ico) in [
                if p.dark { Icon::Moon } else { Icon::Sun },
                Icon::Power,
                Icon::Tray,
                Icon::Eye,
                Icon::Radio,
                Icon::Restart,
            ]
            .into_iter()
            .enumerate()
            {
                tile(start + n as i32 * gap + gap / 2, ico);
                rule(start + (n as i32 + 1) * gap);
            }
            tile(about + 51, Icon::Info);
            rule(about + 80);
            c.rounded(
                (x + span - 184) as f32,
                (start + gap / 2 - 19) as f32,
                188.,
                38.,
                10.,
                p.chip,
                None,
            );
        }
        Page::Attachments => {
            // 占用统计和期限分段的底色与控件共用同一逻辑坐标，跟随窗口缩放。
            c.rounded(
                x as f32,
                (y + 83) as f32,
                span as f32,
                80.,
                14.,
                p.soft,
                None,
            );
            c.rounded(
                (x + span - 298) as f32,
                (y + 195) as f32,
                298.,
                40.,
                10.,
                p.chip,
                None,
            );
            rule(y + 313);
        }
        Page::Configuration => {
            use crate::host_settings::Field;
            let pos = y + 91;
            field(
                form::HOST,
                x,
                pos + 29,
                span - port - 16,
                w.form.error == Some(Field::Host),
            );
            field(
                form::PORT,
                x + span - port,
                pos + 29,
                port,
                w.form.error == Some(Field::Port),
            );
            field(
                form::PASSWORD,
                x,
                pos + 153,
                span,
                w.form.error == Some(Field::Password),
            );
            c.rounded(
                x as f32,
                (pos + 236) as f32,
                span as f32,
                48.,
                10.,
                p.chip,
                None,
            );
            symbol(Icon::Info, x + 13, pos + 252, 16, p.muted);
            rule(height - 89);
        }
        Page::CustomAddress => field(
            address::INPUT,
            x,
            height / 2 - 177 + 131,
            span,
            w.address.error,
        ),
        // 已就绪时放大与显隐都交给真实按钮，避免闭眼后背景还留着放大图标。
        Page::Connection if w.connection_ready() => {}
        Page::Connection | Page::Confirm(_) => {
            let top = height / 2
                - if w.visual.page == Page::Connection {
                    126
                } else {
                    152
                };
            let warning = w.connection.fault()
                || w.connection.warning()
                || matches!(
                    w.visual.page,
                    Page::Confirm(
                        QUIT | STOP | attachments::CLEAR | attachments::WEEK..=attachments::QUARTER
                    )
                );
            let color = if warning { p.amber } else { p.accent };
            let ico = if w.visual.page != Page::Connection {
                Icon::Alert
            } else {
                match w.connection.phase {
                    Phase::Stopped => Icon::Radio,
                    Phase::Fault => Icon::Unplug,
                    Phase::ConfirmRestart | Phase::WaitingForExit => Icon::Alert,
                    _ => Icon::Loading,
                }
            };
            c.rounded(
                (center - 32) as f32,
                top as f32,
                64.,
                64.,
                19.,
                if warning {
                    mix(p.bg, p.amber, 0.14)
                } else {
                    p.soft
                },
                None,
            );
            if matches!(ico, Icon::Loading) && w.visual.motion {
                // 只旋转加载图标，系统禁用动画或进入托盘后不做持续绘制。
                GdipTranslateWorldTransform(
                    c.graphics,
                    center as f32 * c.scale,
                    (top + 32) as f32 * c.scale,
                    MatrixOrderPrepend,
                );
                GdipRotateWorldTransform(
                    c.graphics,
                    (w.visual.started.elapsed().as_millis() % 1200) as f32 * 0.3,
                    MatrixOrderPrepend,
                );
                symbol(ico, -16, -16, 32, color);
                GdipResetWorldTransform(c.graphics);
            } else {
                symbol(ico, center - 16, top + 16, 32, color);
            }
        }
        _ => {}
    }
    drop(c);
    BitBlt(target, 0, 0, rect.right, rect.bottom, dc, 0, 0, SRCCOPY);
    SelectObject(dc, old);
    let previous = GetPropW(w.hwnd, wide("remote-scene").as_ptr());
    SetPropW(w.hwnd, wide("remote-scene").as_ptr(), bitmap);
    if !previous.is_null() {
        DeleteObject(previous);
    }
    DeleteDC(dc);
}
