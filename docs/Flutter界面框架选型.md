# Flutter 界面框架选型

调研日期：2026-12-01。这里只整理候选与官方地址，未安装依赖、改动应用代码或验证构建兼容性。

## 当前项目

`APP/pubspec.yaml` 声明 Dart `^3.13.0`；`APP/README.md` 记载 Flutter 3.47 / Dart 3.13，以安卓为主要使用平台。`APP/lib/main.dart` 使用 `MaterialApp`、Material 3 和统一的深浅色主题，已有手机侧栏与宽屏双栏。

以下接入工作量、风格适合程度属于结合当前代码作出的判断；版本要求及组件能力来自对应官方来源。依赖解析和真机效果仍需在用户选定后验证。

## 优先查看的候选

| 方案 | 适合当前项目的原因 | 成熟度与接入边界 | 查看地址 |
| --- | --- | --- | --- |
| Material 3 + FlexColorScheme | 延用现有组件，通过主题统一按钮、输入框、颜色和圆角；预计接入工作量最小 | Material 是 Flutter 官方设计体系；FlexColorScheme 是社区主题工具，生成标准 `ThemeData`，并非另一套完整组件库。当前 9.0 支持 Flutter 3.47+，涉及 `material_ui` / `cupertino_ui`，选版本时需核对导入方式 | [在线主题体验](https://playground.flexcolorscheme.com/) · [文档](https://docs.flexcolorscheme.com/) · [包与版本](https://pub.dev/packages/flex_color_scheme) · [源码](https://github.com/rydmike/flex_color_scheme) |
| TDesign Flutter | 腾讯设计体系，适合中文移动端工具；按钮、表单、弹层等可逐步替换 | 腾讯维护的移动组件库，当前 1.1.1；官方说明最低 Flutter 3.32 / Dart 3.8，低于项目记载版本。1.0 有破坏性变更，使用时按当前文档接入 | [组件官网](https://tdesign.tencent.com/flutter/overview) · [开始使用](https://tdesign.tencent.com/flutter/getting-started) · [包与版本](https://pub.dev/packages/tdesign_flutter) · [源码及演示 APK 入口](https://github.com/Tencent/tdesign-flutter) |
| shadcn_ui | 简洁、细边框的 shadcn 风格，可用于会话列表、连接表单、审批弹层等；官方提供与 Material 混用方案 | 社区项目持续发布，当前 0.61.2；文档仍标注开发中，组件清单仍有缺项。需要统一两套主题并逐步替换控件。`shadcn_ui` 与 `shadcn_flutter` 是不同项目 | [文档与交互示例](https://mariuti.com/flutter-shadcn-ui/) · [按钮示例](https://mariuti.com/flutter-shadcn-ui/components/button/) · [包与版本](https://pub.dev/packages/shadcn_ui) · [源码](https://github.com/nank1ro/flutter-shadcn-ui) |
| Forui | 简约、平台中性的风格，兼顾触屏和桌面；提供侧栏、表单、弹层等，并能在线设计主题 | 社区项目，官方列出 50 多种控件并说明持续维护；当前仍为 0.x。**0.28.0 要求 Flutter 3.50+，高于项目 README 的 3.47**；需升级 SDK 或另选经过核对的旧版 | [官网](https://forui.dev/) · [侧栏交互示例](https://forui.dev/docs/widgets/navigation/sidebar) · [主题设计器](https://create.forui.dev/) · [接入说明](https://forui.dev/docs/getting-started) · [包与版本](https://pub.dev/packages/forui) · [源码](https://github.com/duobaseio/forui) |

Material 能力参考 [Flutter 官方组件说明](https://docs.flutter.dev/ui/widgets/material)。FlexColorScheme 当前版本要求、主题输出和在线体验入口参考 [包主页](https://pub.dev/packages/flex_color_scheme)。TDesign 的平台定位、最低版本、渐进接入和 APK 入口参考 [官方仓库](https://github.com/Tencent/tdesign-flutter) 与 [包主页](https://pub.dev/packages/tdesign_flutter)。shadcn_ui 的混用方案参考 [接入文档](https://mariuti.com/flutter-shadcn-ui/)，组件缺项参考 [包主页的进度清单](https://pub.dev/packages/shadcn_ui)。Forui 的版本要求、控件及维护说明参考 [包主页](https://pub.dev/packages/forui) 与 [接入文档](https://forui.dev/docs/getting-started)。

## 桌面风格备选

`fluent_ui` 提供 Windows Fluent 风格，支持多个 Flutter 平台，但定位偏桌面。它是社区实现，并非微软官方 Flutter 组件库；维护者在说明中表示主要由自己维护。对于当前安卓客户端，优先级低于上面几项；若以后增加 Windows 工作台，可再评估。[在线演示](https://bdlukaa.github.io/fluent_ui/) · [包与维护说明](https://pub.dev/packages/fluent_ui) · [源码](https://github.com/bdlukaa/fluent_ui)

## 浏览顺序建议

先看 **TDesign** 的移动组件效果、**shadcn_ui** 的简洁风格，再看 **FlexColorScheme** 的主题体验。喜欢 Forui 的风格时，再决定是否接受 SDK 升级或使用兼容旧版。

“接入工作量较小”不代表自动完成整套页面设计。聊天消息、Markdown、工具执行、审批与连接状态仍需沿用项目业务实现；这些库主要帮助统一基础控件和视觉规范。

## 核对范围

已检查上述官方文档、发布包页面及源码入口。TDesign 官网为脚本页面，文本抓取没有展开内容，演示 APK 抓取超时；官网和 APK 地址由官方仓库及包页面提供，未下载安装。其他在线示例只核对入口及文档，未进行浏览器交互验收。

## 更有质感和活力的方向

目标是更鲜明的配色、更有表现力的形状，以及细致的交互反馈。以下同时包含组件库、成品参考和动效工具，接入方式分别说明。

| 方向 | 先看效果 | 可用于本项目的方式与边界 |
| --- | --- | --- |
| Material 3 Expressive | [Flutter 组件在线演示](https://paadevelopments.github.io/material_3_expressive/) · [Google 设计介绍](https://m3.material.io/blog/building-with-m3-expressive) | 优先查看的组件方向：形状变化、弹簧反馈和更有表现力的交互。`material_3_expressive` 是社区实现，不能等同于 Google 官方 Flutter 组件库。当前包主页列出 44 种组件，要求 Flutter 3.47+ / Dart 3.13，涉及 `material_ui` 导入迁移；尚未在本项目验证接入与稳定性。[包主页及接入说明](https://pub.dev/packages/material_3_expressive) |
| Flutter Vignettes | [作者效果展示](https://flutter.gskinner.com/vignettes/) | gskinner 与 Google 合作的 17 个交互实验，适合参考有活力的卡片、导航和转场。属于较早的示例集合，适合作设计与实现思路参考，旧工程需要另行检查 SDK 兼容性。[官方源码](https://github.com/gskinnerTeam/flutter_vignettes) |
| Wonderous | [浏览器体验](https://wonderous.app/) · [作者介绍及截图](https://flutter.gskinner.com/wonderous/) | gskinner 制作的 Flutter 成品展示应用，可以参考其排版、色彩、画面层次和转场。它是完整应用与设计参考，需要提炼到聊天工作台，不能作为通用组件库直接安装。[官方源码](https://github.com/gskinnerTeam/flutter-wonderous-app) |
| Rive | [官方案例与动态效果](https://rive.app/use-cases) | 给连接中、执行中、完成、空状态及图标补充可响应状态的动效；属于互动图形与动画工具，基础表单、导航及聊天布局仍用 Flutter 实现。[Flutter 官方接入文档](https://rive.app/docs/runtimes/flutter/flutter) · [官方 Flutter 示例工程](https://github.com/rive-app/rive-flutter/tree/master/example) |
| Ademin by FlutKit | [在线成品页面](https://ademin.flutkit.com/) · [官网及安卓演示入口](https://flutkit.com/) | 商业 Flutter 仪表盘模板，包含现成页面与组件。偏 SaaS、管理后台和内部工具，可作为宽屏工作台的布局参考；对当前安卓聊天客户端的适合程度需先看手机演示。官网的功能和维护承诺属于作者说明，本次未验证源码及构建，购买前需要核对具体授权和当前版本。[官方文档](https://flutkit.com/docs/flutter-dashboard-ui-kits/) |
| Moon Design | [历史组件演示](https://flutter.moon.io/) | 仅作视觉参考：官方仓库已在 **2026-02-10 归档并只读**；发布包 `moon_design` 最新列出的版本为 **1.1.0**，且已标记 **unlisted**。不作为新项目长期依赖的优先候选。[官方仓库状态](https://github.com/coingaming/moon_flutter) · [发布包状态](https://pub.dev/packages/moon_design) |

建议先看 Material 3 Expressive 的实际组件交互，再看 Flutter Vignettes 与 Wonderous 判断更喜欢怎样的排版、颜色和反馈节奏。Rive 可用于补充局部动效。这里对“质感”和“活力”的适合程度属于设计判断，不代表这些项目已适配当前业务。
