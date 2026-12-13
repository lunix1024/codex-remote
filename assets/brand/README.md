# Logo 资源

此目录的「A · 冰川蓝」母版供网页和电脑端使用。安卓使用独立的「B · 像素天线」母版。

- `icon.png`：用户选定的原始母版，与 `concepts/2026-12-05/light-palettes/icon-a-glacier.png` 完全一致。
- `icon-preview.png`：128px 预览。
- `windows.ico`：Windows 任务栏、EXE 和快捷方式使用的 16–256px 十档原生图标，构建时嵌入程序；可单独运行 `scripts/export-windows-icon.ps1` 从母版更新。
- 网页：登录页、侧栏、欢迎页共用 `web/src/assets/brand-mark.png`，浏览器图标使用 `web/src/assets/favicon.png`；构建时内联资源，兼容主机的三文件资源白名单。
- 安卓使用[像素天线原图](../../APP/design/logo/2026-12-14/icon-b.png)。登录页和宽屏空会话共用 `APP/assets/brand/mark.png`，启动器使用五档位图。Android 8+ 自适应图标前景四边各留 18%，外圈背景色取自安卓母版四角的平均值。

在项目根目录使用 PowerShell 运行 `./scripts/export-brand.ps1 -AppOnly` 可单独导出安卓资源。省略 `-AppOnly` 时会从各端对应的母版重新导出全部尺寸。界面圆角由组件负责。
