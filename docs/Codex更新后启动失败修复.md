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
