# Codex 更新后启动失败修复

修复日期：2026-12-05。

## 现象与原因

通过 Codex Remote 启动桌面时，Codex 自己报主程序启动失败。2026-12-05 的桌面日志包含：

> 桌面连接适配失败：本次桌面已有启动记录，请正常退出桌面后重新统一启动。

同一次启动中，桌面先后为 `durable` 与 `local` 创建本地 app-server。第一份适配器取得 `adapter.lock`，第二份被拒绝，随后桌面 bootstrap 失败。该错误发生在后端初始化阶段。

Codex Remote 原先同时设置 `CODEX_CLI_PATH` 和 `CODEX_APP_SERVER_FORCE_CLI=1`。对本机已安装的 Codex App `26.1123.13983.0` 的只读检查显示：后一个开关会使桌面跳过 `durable` 的原生云端 WebSocket 路由，也将它改为本地 CLI 调用。旧实现只允许一个共享适配器，因此出现冲突。

## 修改

桌面启动命令保留 `CODEX_CLI_PATH`，继续共享日常 `local` 会话；移除 `CODEX_APP_SERVER_FORCE_CLI`，包括从旧桌面环境继承的值，让 `durable` 等其他 host 使用 Codex 自己的路由。现有启动锁和连接鉴权继续生效。

首次换用时先退出旧主机程序和 Codex，再运行修复后的 EXE，才能清除旧进程继承的强制路由。若旧共享连接仍健康，启动器会直接复用它，不会自动弹出重启确认；此问题无需重新登录 Codex。

## 验证方法与范围

- 最小复现：空 CODEX_HOME、同一个运行目录中启动两份真实适配器，第二份初始化被拒绝，报错与桌面日志一致。
- 调用端回归：正式 `desktop_command` 必须清除强制路由，同时保留本地共享入口。修复前该测试失败，实际环境设置为 `1`；修复后必须通过。
- 真实内置后端：隔离目录中完成本地初始化、并行运行期间的版本与帮助探测、退出清理和再次初始化；辅助调用不能覆盖共享连接。
- 真实桌面：使用独立 Electron 数据目录与空 CODEX_HOME，通过正式命令构造启动 GUI，并完成第二客户端初始化和空 loaded 列表读取。证据保存于 `verification/rust-desktop-startup-readonly.json`。

```powershell
cargo test --locked --lib desktop_startup_preserves_native_durable_routing
cargo test --locked --test desktop_adapter -- --ignored
cargo build --locked
cargo run --locked --example verify_desktop
```

这些验证不访问个人会话、不发送模型请求，也不停止当前桌面。空账号测试不会验证真实账号的云端登录或安装更新全过程；本次修复针对已从真实日志确认的启动路由冲突。

本次结果：完整 Rust 测试 107 项通过；另行执行的真实内置后端测试 1 项通过；隔离桌面 GUI 初始化、共享握手和测试进程清理通过。继承 `CODEX_APP_SERVER_FORCE_CLI=1` 的启动场景也通过验证。

## 2026-12-16 Windows 包身份与登录初始化复查

截至本次排查，[OpenAI 发布说明](https://openai.com/index/meet-skydive/)写明 Skydive 首批面向 macOS，Windows 支持仍在计划中。本机 Store 包版本为 `26.1209.2770.0`，桌面日志应用版本为 `26.1209.22210`。分发的界面资源中没有找到 `codex-app-skydive` 或 `1240807495`。Windows 已有的“计算机使用”另有开关 `1506311413`，还依赖账号、策略和配置。不能用该功能的状态判断 Skydive 是否开放。

### 同版本隔离对照

开始菜单注册的应用为 `OpenAI.Codex_2p2nqsd0c76g0!App`，清单入口为 `app/ChatGPT.exe`。现用桌面由资源管理器启动的 Remote 托盘进程直接创建，未附加 GUI 参数。[GetPackageFullName](https://learn.microsoft.com/en-us/windows/win32/api/appmodel/nf-appmodel-getpackagefullname) 返回 15700，启动日志同时出现 `windows_runtime_framework_identity_unavailable`。安装目录正确也可能丢失进程包身份。

为保护正在运行的任务，对照组使用包自己的执行别名，未重启用户的开始菜单实例。各组使用同一安装、相同的 `app` 工作目录和创建标志。只在隔离验证时指定独立的 `--user-data-dir`、`CODEX_ELECTRON_USER_DATA_PATH` 和空 `CODEX_HOME`。没有测量用户从开始菜单手动冷启动时的父进程、工作目录和登录态。

| 观测项 | 包别名，无桥接 | 直接打开 EXE，有桥接 | 包别名，有桥接 |
| --- | --- | --- | --- |
| GUI 包身份 | 匹配 | 缺失 | 匹配 |
| 运行时身份不可用警告 | 无 | 有 | 无 |
| 本地 app-server 来源 | app-package | override | override |
| app-server 包身份 | 匹配 | 缺失 | 缺失 |
| 本地共享连接 | 未启用 | 可建立 | 可建立 |

原生路径由 ChatGPT 启动内置 `app/resources/codex.exe`，实测参数含 `features.windows_sandbox_service=true`、`--plugin-mcp-launch-cwd` 和 `--mcp-launch-cwd`。设置 `CODEX_CLI_PATH` 会让桌面选用 override，部分原生参数不会生成。桥接继续转发实际收到的参数，清理 CLI 覆盖并指回官方后端，仅给本地常驻调用追加带鉴权的回环监听选项。桌面仍使用 stdio，远程主机以第二客户端连接同一后端，durable 仍由桌面走云端 WebSocket。

未强制补入沙箱服务参数或伪造包身份。当前版本若直接设置 `CODEX_APP_SERVER_WS_URL`，桌面会关闭工作区切换，所以保留 CLI 桥接。GUI 身份恢复不能证明所有原生能力都与独立启动一致。

### 登录及网络证据

- 11 月 28 日的历史日志走 app-package 路径。一次 `account/read` 用时 41,771 毫秒并返回 -32603，另有启动阶段 `getAuthStatus` 超时、Statsig 初始化报错和 `Workspace routing is unavailable`。之后账号读取恢复到毫秒级。没有找到与 macOS 完全相同的 `workspace routing discovery timed out` 文本。
- 12 月 16 日现用 Remote 启动时，首次 `account/read` 和 `getAuthStatus` 分别为 6 和 9 毫秒，均成功。local 能初始化，durable 多次连接失败。另有无桥接历史记录也发生过 durable 断线。没有证据将云端重连归因于缺失包身份，也未取得可比较的同账号 Statsig 配置版本。
- 本机已启用 Windows 系统代理，用户和机器级均未设置 HTTP_PROXY、HTTPS_PROXY、ALL_PROXY。主机不修改代理设置。进程级代理覆盖和历史启动瞬间的网络状况无法从这些设置还原。

### 新启动与恢复

[ActivateApplication](https://learn.microsoft.com/en-us/windows/win32/api/shobjidl_core/nf-shobjidl_core-iapplicationactivationmanager-activateapplication) 没有单次环境块参数。本次利用 [MSIX 应用执行别名](https://devblogs.microsoft.com/insidemsix/activation-via-command-line/) 配合原有子进程环境，仅使用包专用目录下的 `chatgpt-desktop.exe`。启动前核对重解析点、包族、应用 ID 和实际路径。别名缺失或布局无法识别时沿用原 EXE。通过别名启动后再次核对进程包族与真实路径，无法确认时不重复启动。

冷启动通过系统代理做匿名 HEAD 探测，单次上限 2.5 秒，首次失败后等待 0.8 秒再试一次。离线仍可打开桌面。共享连接就绪后后台只读检查一次 `account/read`，不刷新凭据。超时、明确的路由错误、ChatGPT 账号显式返回空路由或需要登录时显示固定提示。旧版缺少路由字段时不误报。该检查无法直接判断 Statsig 或 durable 连通性。

测试时先等任务结束，然后退出旧主机和 ChatGPT，再运行新 EXE。只重启主机可能复用旧桥接。若账号初始化异常，检查登录、网络和代理后在 ChatGPT 新建窗口。实测时还需比较同账号的工作区切换、计算机使用、插件和云端连接，核对手机任务同步、审批与通知。

### 2026-12-16 Windows 更新后，确认重启仍提示“ChatGPT 尚未退出”

本机 Microsoft Store 包从 `26.1209.2770.0` 更新到 `26.1212.4238.0` 后，ChatGPT 由系统重新打开，使用内置后端。旧共享连接对应的进程已经退出。新包在隔离环境下能通过共享握手。此次“暂时无法连接”发生在请求关闭已有桌面后，尚未进入新桌面的登录和握手流程。

Windows 版 ChatGPT 在托盘可用时可以隐藏最后一个窗口并继续运行。此前主机请求正常关闭后等待 8 秒，若进程仍在就结束修复。旧版主机遇到该提示时，请等任务结束，在 ChatGPT 中按 `Ctrl+Q` 或右键单击 ChatGPT 托盘图标选择“退出”，再返回主机点击“重试连接”。

新版主机仍需用户确认重启。8 秒后若桌面仍在运行，窗口会显示“等待 ChatGPT 退出”。等待期间只观察已核验的进程句柄，不重复请求关闭。取消等待保留原连接记录。正常退出后，主机会重新查找当前安装包并检查是否已有新实例，再继续建立共享连接。

以下命令使用合成数据或空账号。最后一项记录包身份、共享握手、空账号提示和清理结果，见 [Windows 隔离验收结果](../verification/rust-desktop-startup-readonly.json)。

```powershell
cargo test --locked
cargo test --locked --lib desktop:: -- --include-ignored
cargo test --locked --test desktop_adapter --test adapter_entry -- --ignored --test-threads=1
cargo test --locked --bin codex-remote -- --ignored --test-threads=1
cargo build --locked --release --bin codex-remote --example verify_desktop
& '.\target\release\examples\verify_desktop.exe'
```
