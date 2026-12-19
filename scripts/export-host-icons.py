"""将项目现有 Lucide 图标导出为原生窗口使用的矢量路径，不生成低分辨率位图。

仅在维护桌面图标时，把独立的图标包和路径工具安装到临时目录：
  npm install --prefix .tmp/icon-tools --no-save --ignore-scripts lucide-react@1.84.0
  python -m pip install --target .tmp/icon-tools fonttools==4.61.1
  python scripts/export-host-icons.py

正式 Cargo 构建直接包含生成的数据，不依赖 Python、Node 或字体图标。
"""
from pathlib import Path
import json
import shutil
import subprocess
import sys
sys.stdout.reconfigure(encoding="utf-8")

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / ".tmp" / "icon-tools"))
from fontTools.pens.basePen import BasePen
from fontTools.svgLib.path import parse_path

ICONS = {
    "Settings": "settings", "Start": "play",
    "Stop": "square", "Copy": "copy", "Check": "check",
    "Tray": "panel-bottom-close", "Config": "sliders-horizontal", "Quit": "log-out",
    "Back": "arrow-left", "Eye": "eye", "EyeOff": "eye-off", "EyeClosed": "eye-closed",
    "Restart": "refresh-cw", "Reload": "rotate-ccw", "Power": "power",
    "Globe": "globe", "Network": "network",
    "Loading": "loader-circle", "Monitor": "monitor", "Sun": "sun", "Moon": "moon",
    "Wifi": "wifi", "Lock": "lock-keyhole", "Info": "info", "Expand": "maximize-2",
    "Alert": "circle-exclamation-point", "Radio": "radio", "Unplug": "unplug",
    "Attachment": "paperclip", "Folder": "folder-open", "Trash": "trash",
}


class NativePen(BasePen):
    """将 SVG 圆弧和二次曲线统一转换为 GDI+ 原生支持的三次贝塞尔曲线。"""
    def __init__(self):
        super().__init__(None)
        self.operations = []

    def _moveTo(self, point):
        self.operations.append(("Move", point))

    def _lineTo(self, point):
        self.operations.append(("Line", point))

    def _curveToOne(self, p1, p2, p3):
        self.operations.append(("Cubic", (*p1, *p2, *p3)))

    def _closePath(self):
        self.operations.append(("Close", ()))

    def _endPath(self):
        pass


def shape_path(tag, attributes):
    """保留 Lucide 的 24×24 坐标、圆角和路径，不重新设计图标形状。"""
    a = attributes
    if tag == "path":
        return a["d"]
    if tag == "line":
        return f'M{a["x1"]} {a["y1"]}L{a["x2"]} {a["y2"]}'
    if tag in ("polyline", "polygon"):
        return "M" + a["points"] + ("Z" if tag == "polygon" else "")
    if tag == "circle":
        x, y, r = (float(a[key]) for key in ("cx", "cy", "r"))
        return f"M{x+r} {y}A{r} {r} 0 1 0 {x-r} {y}A{r} {r} 0 1 0 {x+r} {y}Z"
    if tag == "rect":
        x, y, w, h = (float(a.get(key, 0)) for key in ("x", "y", "width", "height"))
        rx = min(float(a.get("rx", 0)), w / 2)
        ry = min(float(a.get("ry", rx)), h / 2)
        if rx == 0 or ry == 0:
            return f"M{x} {y}h{w}v{h}h{-w}Z"
        return (f"M{x+rx} {y}H{x+w-rx}A{rx} {ry} 0 0 1 {x+w} {y+ry}"
                f"V{y+h-ry}A{rx} {ry} 0 0 1 {x+w-rx} {y+h}H{x+rx}"
                f"A{rx} {ry} 0 0 1 {x} {y+h-ry}V{y+ry}A{rx} {ry} 0 0 1 {x+rx} {y}Z")
    raise ValueError(f"尚未支持的图标形状：{tag}")


def number(value):
    text = f"{value:.5f}".rstrip("0").rstrip(".")
    return text + ".0" if "." not in text else text


def main():
    package = ROOT / ".tmp" / "icon-tools" / "node_modules" / "lucide-react"
    # 直接导入 npm 包导出的元数据，避免用正则解释 JavaScript，升级时缺少图标会明确失败。
    javascript = """
      const {pathToFileURL}=await import('node:url');const {resolve}=await import('node:path');
      const result={};for(const name of JSON.parse(process.argv[1])){
        const mod=await import(pathToFileURL(resolve(process.argv[2],'dist/esm/icons',name+'.mjs')));
        result[name]=mod.__iconData;
      }process.stdout.write(JSON.stringify(result));
    """
    result = subprocess.run(["node", "--input-type=module", "-e", javascript,
                             json.dumps(list(ICONS.values())), str(package)],
                            capture_output=True, encoding="utf-8", check=True)
    data = json.loads(result.stdout)
    lines = ["//! 由 scripts/export-host-icons.py 生成：Lucide 24×24 原始路径。",
             "//! 授权见 assets/host-icons.LICENSE.txt；运行时只做缩放与描边。",
             "use super::{Icon, Op};", "pub(super) fn operations(icon: Icon) -> &'static [Op] {", "match icon {"]
    for variant, name in ICONS.items():
        assert data[name]["size"] == 24
        pen = NativePen()
        for tag, attributes in data[name]["node"]:
            parse_path(shape_path(tag, attributes), pen)
        lines.append(f"Icon::{variant} => &[")
        for operation, values in pen.operations:
            lines.append("Op::Close," if operation == "Close" else
                         f'Op::{operation}({", ".join(number(v) for v in values)}),')
        lines.append("],")
    lines.extend(["}", "}", ""])
    output = ROOT / "src" / "host_icon_data.rs"
    output.write_text("\n".join(lines), encoding="utf-8", newline="\n")
    shutil.copyfile(package / "LICENSE", ROOT / "assets" / "host-icons.LICENSE.txt")
    subprocess.run(["rustfmt", str(output)], check=True)
    print(f"已导出 {len(ICONS)} 个 Lucide 矢量图标及授权文件。")


if __name__ == "__main__":
    main()
