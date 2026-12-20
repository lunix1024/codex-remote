# Dot 对话接入调研

**已在 macOS 验证，后台伪终端可以通过内置 Codex 打开真实 Dot 主对话，读取当前可见的历史。** 脚本复用了 CLI 已有登录，没有读取凭据文件或改变认证配置。现有 app-server 没有提供同等的消息接口。后续已通过独立终端接入 Flutter，详见[收发、实时同步和验收记录](Dot对话接入方案.md)。

2026-12-20，仓库提交 `8492334`，macOS ChatGPT `26.1215.41732`（45005），内置 Codex CLI `0.179.0-alpha.5.1`。本次只读调研没有发送聊天消息、运行第三方 Dot 客户端或实测 Windows。

## 后台终端验证

[验证脚本](../scripts/verify-dot-tui.py)启动 ChatGPT.app 内置的 Codex，使用 `--enable tui_dots --no-daemon --sandbox read-only`，以本机独立进程运行。仅在空输入框就绪并识别到 `/dot` 对应的命令菜单后才回车。通过会话切换和关闭提示确认已进入 Dot，再按[时间栏与发言者分隔线](https://github.com/openai/codex/blob/main/codex-rs/tui/src/dot/irc.rs#L418-L465)识别消息首行。检测到的正文仅在内存中比较，脚本不打印或保存正文。

| 窗口大小（列 × 行） | 可见消息头 | 验证结果 |
| --- | --- | --- |
| 140 × 192 | 6 | 对应 6 个非空消息块 |
| 92 × 192 | 2 | 长行折行，可见历史范围缩小 |
| 恢复 140 × 192 | 6 | 按顺序逐块比较，与首次显示一致 |

[脱敏记录](../verification/macos-dot-tui.json)中 CLI 退出码为 0。可见消息块数量会随窗口和内容变化，不能当作房间消息总数。屏幕只能提供渲染文本。该脚本不验证稳定消息 ID、向前翻页、断线补收、发送和实时回复。

在本机已登录、已有 Dot 的情况下，可从可信项目目录运行 `uv run --script scripts/verify-dot-tui.py`。uv 会为脚本准备独立的终端解析依赖。脚本请求终端失焦，但打开 Dot 仍可能[影响已读状态](https://github.com/openai/codex/blob/main/codex-rs/tui/src/app/dots/sync.rs#L339-L401)。CLI 可能保留自己的本地会话记录。检查基于当前版本英文界面，菜单、快捷键或状态栏变化时可能中止。

## Codex 能读到什么

```text
本机 Codex 终端
├─ /dot → Dot 客户端 → 消息房间 → 历史、回复、实时更新
└─ 普通会话 → app-server ← Rust 主机 ← 远程客户端
```

[OpenAI 已合并的 /dot 功能](https://github.com/openai/codex/pull/66228)支持打开主 Dot、搜索历史、收发消息、图片及串内回复。该功能仍处于开发阶段。[入口代码](https://github.com/openai/codex/blob/main/codex-rs/tui/src/app/dots/mod.rs#L178-L270)只接受内嵌或本机守护进程，拒绝远程 app-server。终端在本机核对当前登录，使用[独立的消息客户端](https://github.com/openai/codex/blob/main/codex-rs/tui/src/dot/transport.rs#L654-L690)加载历史并订阅房间。给手机现有的 `turn/start` 发送文本 `/dot` 不会触发终端命令。

[Dot 可以委派本机工作](https://help.openai.com/zh-hans-cn/articles/20001530-getting-started-with-your-dot)，这类任务和 Dot 主对话需分别判断。与本机同版本的 [macOS 社区复现](https://github.com/openai/codex/issues/52197)中，根线程读取和恢复成功，但返回零轮次，向它发送时 `turn/start` 返回 `-32600`。同一报告中，Dot 向本地线程委派工作成功。该复现只代表所测环境。

## 同类产品

| 产品或项目 | 能拿到的消息 | 如何处理登录 |
| --- | --- | --- |
| [Corvelis Dots Bridge Kit](https://github.com/Corvelis/dots-bridge-kit/blob/main/docs/protocols.md#会話順の履歴同期) | 读取已加载页面上的双方消息，最多最近 100 条、240 KiB。以消息 ID 衔接，`gap` 指示缺口 | [浏览器扩展](https://github.com/Corvelis/dots-bridge-kit)操作已登录的 Chrome 页面，本地设备单独配对。可借鉴其有限历史同步 |
| [Inline](https://inline.chat/docs/chatgpt-dots) | 双向同步接入后的消息、回复和附件，断线补收，不导入接入前历史 | 登录由 Codex 管理，但桥接进程在内存持有 ChatGPT 凭据，直接调用非公开接口 |
| [chatgpt-dot-cli](https://github.com/akari-sora/chatgpt-dot-cli) | 可读取消息，提供 JSON 和 MCP，显式命令发送 | 工具直接读取 Codex 登录文件。即使未修改文件，也超出了项目不接触凭据的目标 |
| [Beeper 产品版](https://help.beeper.com/en_US/quick-references/ai-assistants-in-beeper) | 双向收发主 Dot 消息并同步已读，产品帮助明确不导入绑定前历史 | 需单独登录 ChatGPT。[开源实现](https://github.com/beeper/chatgpt-dots/blob/main/docs/architecture.md#messages-and-recovery)另有可选的历史回填，每页 32 条，可借鉴其原生消息 ID 去重 |
| [wechat2dot](https://github.com/AndreLYL/wechat2dot) | 原生模式能将绑定后的主对话回复和云端提醒转到微信。MCP 模式只回复微信来信 | 原生模式需要设备码登录并保管凭据 |
| [AgentsView](https://www.agentsview.io/docs/configuration/#codex-cloud) | 仅导入委派任务，明确排除 Dot 主对话 | 即使连接 Codex Cloud，也无法从空轮次恢复房间消息 |

没有在上述项目中找到依靠普通 `thread/list`、`thread/read`、`thread/turns/list` 三者就能取回 Dot 主对话正文的实现。

## 本机验证

1. **临时开关**。在空 `HOME` 和 `CODEX_HOME` 下运行内置 CLI 的 `features list`，`tui_dots` 为 `under development`，默认关闭。用 `--enable tui_dots features list` 时为开启，下一次普通调用仍关闭。
2. **协议对照**。分别在默认和开启开关时执行 `app-server generate-ts --experimental`。比较导出的方法名集合，均为 199 个客户端请求、90 个服务端通知、10 个服务端请求，差集均为空。未发现 Dot 房间收发接口。`account/workspaceMessages/read` 的消息类型是工作区公告等，不能当作 Dot 历史。可对照[官方 app-server 文档](https://developers.openai.com/codex/app-server/)。
3. **已运行的共享后端**。通过项目原有连接执行 `app/installed`（不刷新）及限定当前会话和服务名的 `mcpServerStatus/list`。只统计工具能力，未调用工具。当前 `codex_apps` 目录可用，未发现 Dot、Orbit 或 Aeon 消息工具。`codex_app` 启动失败，跨会话工具能力未知。`cua_repl` 已连接，仅说明存在界面操作工具。以上不代表其他账号或会话的配置。
4. **隔离线程**。`thread/list` 拒绝 `sourceKinds=["dot"]`。以 `ephemeral=true` 和 `threadSource="dot"` 或 `"aeon"` 调用 `thread/start` 只得到空的本地线程。`ThreadStartParams` 将该字段定义为统计分类。按[测试样例](../tests/desktop_adapter.rs#L185-L210)构造三条 CLI 历史和一条审核子代理历史，项目筛选返回三条，增加子代理来源后返回四条。该测试只说明来源筛选行为。
5. **项目回归**。9 项 Rust 测试覆盖桌面路由、目录列表、恢复失败、写入冲突和已加载线程控制，均通过。未调用真实 `turn/start`。

## 对当前项目的建议

具体入口、手机与宽屏交互、主机开关及分阶段接入顺序见 [Dot 对话入口与接入流程](Dot对话接入方案.md)。[演示原型](prototypes/codex-remote.html#dot)使用独立的只读页面。

- **先做只读显示**。由本机 CLI 负责登录和消息。优先按固定宽度展示最新可见内容，窗口重排时替换快照，避免把重绘误判成新消息。对话切换、回到代码会话或视图识别失败时停止输出，不向远端开放任意终端输入。
- **若必须接入现有 Flutter 消息列表**。优先等待 Codex 公开结构化接口，或参考 Dots Bridge Kit，通过用户已登录的页面读取已显示消息，明确标注历史缺口。用独立数据源接入[现有 HTTP 和 SSE 出口](../src/server.rs#L263-L289)，勿混用房间 ID 与线程 ID。保留现有登录和远程口令管理。
- **委派任务单独验证**。仅对已知测试线程用 `includedThreadIds` 和 `thread/read`（`includeTurns=false`）核对本机可见性。当前[目录查询](../src/catalog.rs#L231-L247)只查本机状态库，[摘要](../src/bridge.rs#L627-L686)未保留 `threadSource`，也未检查 `canAcceptDirectInput`。验收时区分能读与能控制。[增强列表](../src/bridge.rs#L691-L698)和[详情](../src/bridge.rs#L1056-L1077)可能触发恢复，不宜用于纯只读探测。
- **保持桌面启动逻辑**。[现有适配器](../src/desktop.rs#L648-L656)只共享本机后端，保留 `durable` 云端路由。强制所有连接走本地 CLI 会导致[两个实例争抢启动锁](Codex更新后启动失败修复.md#现象与原因)。本机桌面包中 `codex://dots` 带提示文字的路径经 `DotPromptRoute` 追加草稿，不能当作发送和回读接口。证据位于 `webview.asar` 下的 `webview/assets/async/370601.8efb047cc2.js`。

## 回归命令

```sh
cargo test --offline --locked --lib -- \
  desktop_startup_preserves_native_durable_routing catalog::tests:: \
  list_activity_is_cached_private unconfirmed_resume_preserves_history \
  failed_resume_keeps_history writer_conflict_preserves_history \
  shared_active_thread_supports_steer_stop
```
