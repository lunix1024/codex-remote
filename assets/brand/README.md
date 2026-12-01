# Logo 资源

当前使用用户确认的绿色底、白色花括号与向右箭头 Logo。直接采用提供的 PNG 原图，不重新生成图形，不调整配色。

- `icon.png`：用户提供的原始母版。
- `icon-preview.png`：128px 预览。
- 网页：登录页、侧栏、欢迎页共用 `web/src/assets/brand-mark.png`，浏览器图标使用 `web/src/assets/favicon.png`；构建时内联资源，兼容主机的三文件资源白名单。
- 安卓：登录页与空会话使用 `APP/assets/brand/mark.png`，深浅色模式均保留原图颜色；五档启动器位图位于安卓 mipmap 资源目录。
- Android 8+ 自适应图标前景四边各留 18%，抵消系统对外圈的裁切，使桌面上的图形占比接近原图；相较之前的 8% 留白，图形宽高约缩小 24%。背景色取自原图边缘。

在项目根目录使用 PowerShell 运行 `./scripts/export-brand.ps1`，可从母版重新导出所有使用尺寸。脚本只缩放与复制，不重绘或重新着色。界面圆角由组件负责。
