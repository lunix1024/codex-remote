# README 功能截图

本目录保存根目录 [README](../../../README.md) 使用的真实 APP 截屏，便于随仓库一起展示，不依赖本机构建目录或外部图床。

- 采集日期：2026-12-01。
- APP：0.3.1，安卓构建号 11；使用当前 release 构建的独立调试签名副本，保留模拟器原有应用数据，正式 APK 未修改。
- 设备：Android Studio 的 `Medium_Phone_API_36.0`，Android 16 / API 36，x86_64，1080 × 2400。
- 数据：独立本地 HTTP/SSE 演示服务中的固定项目、会话、模型选项、附件和待审批请求；没有连接个人 Codex 会话，也没有请求模型或执行截图中的命令。
- 采集方式：通过 ADB 操作页面，等待页面稳定后使用 `screencap -p` 截取完整屏幕；未重绘界面或拼入功能控件。模拟器启动 APP 时使用 `--ez enable-impeller false` 兼容渲染选项，避免虚拟 GPU 伪影，APP 源码未改动。

| 文件 | 展示内容 |
| --- | --- |
| [conversation.png](conversation.png) | 浅色聊天、Markdown、代码与折叠的执行过程 |
| [conversation-dark.png](conversation-dark.png) | 同一会话随系统切换的深色模式 |
| [threads.png](threads.png) | 项目筛选、搜索、归档开关与会话状态 |
| [hosts.png](hosts.png) | 多主机列表、当前主机标识、添加与退出入口 |
| [settings.png](settings.png) | 会话模型、思考强度与审核模式 |
| [approval.png](approval.png) | 命令审批及展开的操作详情 |
| [attachments.png](attachments.png) | 图片缩略图、文件卡片与用户消息 |
| [thread-details.png](thread-details.png) | 会话完整名称、项目、工作目录、状态与时间 |

截图中的模型名称和任务内容仅为演示。主机地址为模拟器反向映射到本机演示服务的回环地址，不是手机连接电脑时应填写的地址；实际连接请按根目录的[开始使用](../../../README.md#开始使用)配置。

更新截图时应使用对应版本的 APP 和固定演示数据，避免放入真实访问口令、带 Token 的链接或私人会话。深色截图采集完成后恢复原来的系统浅色模式。
