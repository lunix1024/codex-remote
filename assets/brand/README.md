# Logo 与主机插画

电脑主机与安卓共用 [B 版像素天线母版](../../APP/design/logo/2026-12-14/icon-b.png)。旧版冰川蓝母版和预览仅作设计归档。

- [readme-logo.png](readme-logo.png) 是中英文 README 使用的透明圆角版本，采用桌面原型的圆角比例。安卓启动器所需的安全留白仅用于启动器图层。
- Windows 使用 `windows.ico`，包含 16–256px 十档图标。macOS 打包时从同一母版生成 ICNS。
- `host-logo.png` 是桌面程序内嵌的品牌图。日景和夜景分别使用 `host-day.png` 与 `host-night.png`，未连接时切换到同名的 `-idle.png`。四张 208×312 像素插画来自 [主机原型](../../docs/prototypes/codex-remote-desktop.html) 的山景和信号图层。
- 安卓登录页和宽屏空会话共用 `APP/assets/brand/mark.png`，启动器使用五档位图。Android 8+ 自适应图标前景四边各留 18%，背景色取自母版四角的平均值。

在项目根目录运行 `./scripts/export-brand.ps1` 重新导出两端图标。加上 `-AppOnly` 可单独更新安卓，`./scripts/export-windows-icon.ps1` 可单独生成 Windows ICO。插画不参与图标导出。
