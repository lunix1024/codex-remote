# README 界面图与来源

[简体中文](../../../README.md)和 [English](../../../README.en.md) 共用下列图片。原型和应用截图均使用演示数据。连接手机时，请扫描自己电脑上生成的二维码。

## 新版原型预览

2026-12-14 使用 ego-browser 打开仓库中的[桌面主机原型](../../prototypes/codex-remote-desktop.html)和[移动端原型](../../prototypes/codex-remote.html)，隐藏演示工具栏后截图。概览图将两个原型的窗口并排展示。示例主机、地址、会话与审批请求均为模拟内容，Mac 窗口为原型预览。

| 内容 | 浅色 | 深色 |
| --- | --- | --- |
| Mac 主机与安卓会话首页 | [浅色概览](overview-light.png) | [深色概览](overview-dark.png) |
| 会话筛选、文件改动与审批 | [浅色手机界面](android-light.png) | [深色手机界面](android-dark.png) |
| Windows 监听地址、端口和口令 | [浅色连接配置](connection-settings-light.png) | [深色连接配置](connection-settings-dark.png) |

README 使用 `<picture>` 根据读者的配色偏好显示对应图片，默认显示浅色图。[圆角 Logo](../../../assets/brand/readme-logo.png) 来自 [B 版像素天线母版](../../../APP/design/logo/2026-12-14/icon-b.png)，沿用桌面原型中的圆角比例。

## Windows 桌面端

2026-12-14 更新。截图来自 Windows 原生主机窗口测试，使用与 App 一致的像素天线图标和配色。

| 文件 | 展示内容 | 来源 |
| --- | --- | --- |
| [host-connection.png](host-connection.png) | 左侧服务状态与托盘入口、右侧二维码与地址选择 | `.tmp/host-gui-ready.png` |
| [host-connection-dark.png](host-connection-dark.png) | 深色模式下的夜景和扫码连接 | `.tmp/host-gui-dark.png` |
| [host-preferences.png](host-preferences.png) | 外观、开机启动与托盘行为 | `.tmp/host-gui-preferences.png` |
| [host-configuration.png](host-configuration.png) | 连接配置表单、遮挡口令与保存并重启服务 | `.tmp/host-gui-configuration.png` |

四张图由[原生窗口验收](../../../src/host_window.rs)的 `native_window_ready_stop_error_and_tray_lifecycle` 生成。窗口使用临时配置、合成的服务就绪状态和演示地址。二维码只含测试口令，没有真实主机凭据。截图中的地址和二维码不能用于连接读者的电脑。

## Android 客户端截图

下列图片由新版 Flutter 客户端实际渲染，画布为 390 × 844。测试通过 `RenderRepaintBoundary` 导出应用画面，图中没有系统栏图标。未连接个人主机，也未提交审批。

| 文件 | 展示内容 | 来源 |
| --- | --- | --- |
| [mobile-hosts.png](mobile-hosts.png) | 已保存的电脑、扫码添加和手动添加 | [host_management_test.dart](../../../APP/test/host_management_test.dart) |
| [mobile-new.png](mobile-new.png) | 新建会话时的主机、项目和会话偏好 | [host_management_test.dart](../../../APP/test/host_management_test.dart) |
| [mobile-chat-dark.png](mobile-chat-dark.png) | 深色对话、文件改动和测试进度 | [chat_file_change_test.dart](../../../APP/test/chat_file_change_test.dart) |
| [mobile-inbox.png](mobile-inbox.png) | 会话首页、待处理数量、筛选与底部导航 | [thread_list_test.dart](../../../APP/test/thread_list_test.dart) |
| [mobile-chat.png](mobile-chat.png) | 实时对话、文件变更与执行状态 | [chat_file_change_test.dart](../../../APP/test/chat_file_change_test.dart) |
| [mobile-approval.png](mobile-approval.png) | 命令、申请原因与单次审批 | 本地测试通过 [RequestLauncher](../../../APP/lib/requests.dart) 打开命令审批页 |

<details>
<summary>历史存档 · Android 0.3.2 和 0.3.1</summary>

### Android 0.3.2 界面

2026-12-06 更新下列两图，复用 2026-12-05 由当前 0.3.2 Flutter 测试生成的实际控件渲染，390 × 844，浅色、普通字号：

| 文件 | 展示内容 | 生成来源 |
| --- | --- | --- |
| [hosts.png](hosts.png) | 当前主机、添加主机、扫码添加与退出登录 | [host_management_test.dart](../../../APP/test/host_management_test.dart)，`build/verification/host-management-scan-actions.png` |
| [settings.png](settings.png) | 普通 / Plan、模型、五档思考强度与审核权限 | [selection_controls_test.dart](../../../APP/test/selection_controls_test.dart)，`build/verification/selection-light-form.png` |

这两图直接捕获 Flutter `RenderRepaintBoundary`，使用项目主题、字体和演示状态，没有连接个人 Codex，也未调用相机或发送模型任务。它们不是模拟器系统截屏，不包含 Android 状态栏、导航栏或真实相机画面；主机名、地址与模型均为测试数据。

### Android 0.3.1 模拟器截图

以下六图保留 2026-12-01 采集的 0.3.1 界面，用于展示聊天、审批和附件等通用流程；不代表新版主机管理或设置界面：

| 文件 | 展示内容 |
| --- | --- |
| [conversation.png](conversation.png) | 浅色聊天、Markdown、代码与折叠的执行过程 |
| [conversation-dark.png](conversation-dark.png) | 同一会话随系统切换的深色模式 |
| [threads.png](threads.png) | 项目筛选、搜索、归档开关与会话状态 |
| [approval.png](approval.png) | 命令审批及展开的操作详情 |
| [attachments.png](attachments.png) | 图片缩略图、文件卡片与用户消息 |
| [thread-details.png](thread-details.png) | 会话完整名称、项目、工作目录、状态与时间 |

- APP：0.3.1，安卓构建号 11，使用独立调试签名副本，保留模拟器原有应用数据，正式 APK 未修改。
- 设备：Android Studio `Medium_Phone_API_36.0`，Android 16 / API 36，x86_64，1080 × 2400。
- 数据：独立本地 HTTP/SSE 演示服务，固定项目、会话、模型、附件和待审批请求；没有连接个人会话或执行演示命令。
- 方式：通过 ADB 导航，等待稳定后使用 `screencap -p`。启动时使用 `--ez enable-impeller false` 兼容虚拟 GPU，APP 源码未改动。

</details>

## 更新约定

更新界面图时，区分交互原型和应用截图，记录来源和采集方式。使用演示主机名、口令和会话。真实二维码可还原访问口令，不得放入公开文档。

实际连接请按根目录的[开始使用](../../../README.md#开始使用)选择地址；测试或模拟器使用的回环地址不应直接填入真实手机。
