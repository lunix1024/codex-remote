<#
.SYNOPSIS
按资源管理器双击方式启动指定 EXE，验证主窗口能够显示。
.DESCRIPTION
可以验收首次启动，也可以验收已有托盘进程的单实例唤回。
只启动指定的主机程序，不结束现有进程、不读取连接口令、不重启 Codex App。
成功时返回窗口句柄和进程 ID，供 verify-running-window.rs 继续验收托盘行为。
.EXAMPLE
./verification/windows-gui/check-exe-launch.ps1 -ExePath './target/release/codex-remote.exe'
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [ValidateNotNullOrEmpty()]
    [string]$ExePath,

    [ValidateRange(1, 30)]
    [int]$TimeoutSeconds = 5
)

[Console]::InputEncoding = [Console]::OutputEncoding = [System.Text.UTF8Encoding]::new($false); $OutputEncoding = [Console]::OutputEncoding
$ErrorActionPreference = 'Stop'

# 精确解析调用者指定的文件，避免同名开发版与安装版相互干扰。
$launchExe = (Resolve-Path -LiteralPath $ExePath).ProviderPath
if (-not (Test-Path -LiteralPath $launchExe -PathType Leaf) -or [System.IO.Path]::GetExtension($launchExe) -ne '.exe') {
    throw '请提供实际存在的 Windows EXE 文件。'
}
$processName = [System.IO.Path]::GetFileNameWithoutExtension($launchExe)
$existingIds = @(Get-Process -Name $processName -ErrorAction SilentlyContinue |
    Where-Object { $_.Path -eq $launchExe } | ForEach-Object { $_.Id })
if ($existingIds.Count -gt 1) {
    throw '指定 EXE 已有多个进程，请先检查单实例状态。'
}

# 现场验收需要看到窗口，因此使用正常窗口；不经过命令框或后台启动脚本。
$launchStart = [System.Diagnostics.ProcessStartInfo]::new()
$launchStart.FileName = $launchExe
$launchStart.WorkingDirectory = [System.IO.Path]::GetDirectoryName($launchExe)
$launchStart.UseShellExecute = $true
$launchStart.WindowStyle = [System.Diagnostics.ProcessWindowStyle]::Normal
$launched = [System.Diagnostics.Process]::Start($launchStart)
$launchDeadline = [DateTime]::UtcNow.AddSeconds($TimeoutSeconds)
$visibleWindows = @()

# 单实例唤回时，新启动的进程会退出；应检查原进程的可见窗口，而非等待新进程常驻。
do {
    $visibleWindows = @(Get-Process -Name $processName -ErrorAction SilentlyContinue |
        Where-Object { $_.Path -eq $launchExe } | ForEach-Object {
            $_.Refresh()
            if ($_.MainWindowHandle -ne [IntPtr]::Zero) {
                [pscustomobject]@{
                    HostProcessId = $_.Id
                    WindowTitle = $_.MainWindowTitle
                    WindowHandle = $_.MainWindowHandle.ToInt64()
                }
            }
        })
    if ($visibleWindows.Count -gt 0) { break }
    Start-Sleep -Milliseconds 100
} while ([DateTime]::UtcNow -lt $launchDeadline)

if ($visibleWindows.Count -ne 1) {
    throw "启动后应有一个可见主窗口，实际检测到 $($visibleWindows.Count) 个。"
}
$hostWindow = $visibleWindows[0]
if ($existingIds.Count -eq 1 -and $hostWindow.HostProcessId -ne $existingIds[0]) {
    throw '已有主机进程未被唤回，窗口所属的进程 ID 发生了变化。'
}

# 输出结构化结果，便于后续脚本读取；不输出服务配置或令牌。
[pscustomobject]@{
    Executable = $launchExe
    LaunchedProcessId = $(if ($null -ne $launched) { $launched.Id } else { $null })
    HostProcessId = $hostWindow.HostProcessId
    WindowTitle = $hostWindow.WindowTitle
    WindowHandle = $hostWindow.WindowHandle
    RestoredExistingProcess = ($existingIds.Count -eq 1)
}
