//! 主机按钮图标：离线嵌入 Lucide 原始路径，由 GDI+ 按实际 DPI 矢量绘制。
//! 图标颜色跟随按钮文字，保持普通、悬停、选中、禁用和主操作反白状态一致。
#[path = "host_icon_data.rs"]
mod data;

use std::ptr::null_mut;
use windows_sys::Win32::Graphics::GdiPlus::*;

#[derive(Clone, Copy)]
pub(super) enum Icon {
    Settings,
    Start,
    Stop,
    Copy,
    Check,
    Tray,
    Config,
    Quit,
    Back,
    Eye,
    EyeOff,
    EyeClosed,
    Restart,
    Reload,
    Power,
    Globe,
    Network,
    Loading,
    Monitor,
    Sun,
    Moon,
    Wifi,
    Lock,
    Info,
    Expand,
    Alert,
    Radio,
    Unplug,
    Attachment,
    Folder,
    Trash,
}

/// 数据已在导出时展开圆弧；绘制不解析 SVG，也不加载字体或访问磁盘。
enum Op {
    Move(f32, f32),
    Line(f32, f32),
    Cubic(f32, f32, f32, f32, f32, f32),
    Close,
}

pub(super) unsafe fn draw(
    graphics: *mut GpGraphics,
    dpi: f32,
    icon: Icon,
    x: f32,
    y: f32,
    size: f32,
    color: u32,
) {
    let mut path = null_mut();
    if GdipCreatePath(FillModeAlternate, &mut path) != 0 {
        return;
    }
    let point = |px: f32, py: f32| ((x + px * size / 24.0) * dpi, (y + py * size / 24.0) * dpi);
    let mut cursor = (0.0, 0.0);
    for operation in data::operations(icon) {
        match *operation {
            Op::Move(x, y) => {
                GdipStartPathFigure(path);
                cursor = point(x, y);
            }
            Op::Line(x, y) => {
                let end = point(x, y);
                GdipAddPathLine(path, cursor.0, cursor.1, end.0, end.1);
                cursor = end;
            }
            Op::Cubic(x1, y1, x2, y2, x3, y3) => {
                let a = point(x1, y1);
                let b = point(x2, y2);
                let end = point(x3, y3);
                GdipAddPathBezier(path, cursor.0, cursor.1, a.0, a.1, b.0, b.1, end.0, end.1);
                cursor = end;
            }
            Op::Close => {
                GdipClosePathFigure(path);
            }
        }
    }
    let mut pen = null_mut();
    if GdipCreatePen1(
        0xFF000000 | color,
        2.0 * size / 24.0 * dpi,
        UnitPixel,
        &mut pen,
    ) == 0
    {
        // Lucide 采用圆头、圆连接和 2px 描边；所有按钮共用这一视觉规格。
        GdipSetPenStartCap(pen, LineCapRound);
        GdipSetPenEndCap(pen, LineCapRound);
        GdipSetPenLineJoin(pen, LineJoinRound);
        GdipDrawPath(graphics, pen, path);
        GdipDeletePen(pen);
    }
    GdipDeletePath(path);
}
