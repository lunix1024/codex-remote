# Logo 资源

当前使用用户确认的「A · 冰川蓝」Logo：冰蓝浅底，青蓝与靛蓝双环连接标识，保留玻璃质感。直接采用选定的 PNG 原图，不重新生成图形，不调整配色。

- `icon.png`：用户选定的原始母版，与 `concepts/2026-12-05/light-palettes/icon-a-glacier.png` 完全一致。
- `icon-preview.png`：128px 预览。
- `windows.ico`：Windows 任务栏、EXE 和快捷方式使用的 16–256px 十档原生图标，构建时嵌入程序；可单独运行 `scripts/export-windows-icon.ps1` 从母版更新。
- 网页：登录页、侧栏、欢迎页共用 `web/src/assets/brand-mark.png`，浏览器图标使用 `web/src/assets/favicon.png`；构建时内联资源，兼容主机的三文件资源白名单。
- 安卓：登录页与空会话使用 `APP/assets/brand/mark.png`，深浅色模式均保留原图颜色；五档启动器位图位于安卓 mipmap 资源目录。
- Android 8+ 自适应图标继续沿用前景四边各 18% 的安全留白，抵消系统外扩与外圈裁切，使桌面上的连接环占比接近原图；不能因更换母版而取消留白。外圈背景色为母版四角平均色 `#DCEDFC`，由导出脚本同步更新。

在项目根目录使用 PowerShell 运行 `./scripts/export-brand.ps1`，可从母版重新导出所有使用尺寸。脚本只缩放与复制，不重绘或重新着色。界面圆角由组件负责。
