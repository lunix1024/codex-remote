# Windows GUI 现场验收

从本地临时工具整理而来，用于安装版或开发版的启动、单实例唤回和托盘验收。仅在 Windows 上手动运行；验收过程中窗口会显示、收起，再恢复显示。

先编译托盘验收工具，产物放入已忽略的 `.tmp/`：

```powershell
New-Item -ItemType Directory -Path '.tmp/windows-gui' -Force | Out-Null
rustc --edition=2021 'verification/windows-gui/verify-running-window.rs' -o '.tmp/windows-gui/verify-running-window.exe'
```

将 `-ExePath` 换成待验收程序的实际路径。可以首次启动，也可以对已在托盘运行的程序执行，后者会核对是否恢复原进程：

```powershell
$hostWindow = & './verification/windows-gui/check-exe-launch.ps1' -ExePath './target/release/codex-remote.exe'
$hostWindow | Format-List
```

服务连接正常后，使用上一步取得的窗口句柄、进程 ID 和实际 HTTP 端口继续验收。下面以端口 `3210` 为例：

```powershell
& './.tmp/windows-gui/verify-running-window.exe' $hostWindow.WindowHandle $hostWindow.HostProcessId 3210 $hostWindow.Executable
if ($LASTEXITCODE -ne 0) { throw '托盘验收失败，请检查上方输出。' }
```

工具会分别检查关闭按钮和最小化按钮能否收起窗口、`/api/session` 是否仍返回 HTTP 200，以及再次打开 EXE 能否恢复相同 PID 的原窗口。它们不会停止主机服务、重启 Codex App 或提交模型任务。

这组工具只验证现场行为。原生控件、导航、连接故障和二维码逻辑的自动化测试仍使用项目现有的 `cargo test`。
