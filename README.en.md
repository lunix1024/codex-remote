<p align="center">
  <a href="README.md">简体中文</a> · <b>English</b>
</p>

<p align="center">
  <img src="assets/brand/readme-logo.png" width="104" height="104" alt="Codex Remote pixel art antenna">
</p>

<h1 align="center">Codex Remote</h1>

<p align="center">
  <strong>Continue a Codex conversation on HarmonyOS, Android, or another Windows PC.</strong><br>
  Connect to the PC or Mac running Codex to follow progress, review file changes, and approve commands.
</p>

<p align="center">
  <img alt="Android 7.0+ ARM64" src="https://img.shields.io/badge/Android_7.0%2B-ARM64-6552ED?style=flat&logo=android&logoColor=white&labelColor=302B4A">
  <img alt="Windows x64" src="https://img.shields.io/badge/Windows-x64-6552ED?style=flat&labelColor=302B4A">
  <img alt="macOS 13+" src="https://img.shields.io/badge/macOS-13%2B-6552ED?style=flat&logo=apple&logoColor=white&labelColor=302B4A">
  <a href="LICENSE"><img alt="MIT License" src="https://img.shields.io/badge/License-MIT-6552ED?style=flat&labelColor=302B4A"></a>
</p>

<p align="center">
  <a href="https://github.com/lunix1024/codex-remote/releases">Download</a> · <a href="#getting-started">Get started</a> · <a href="#features">Android features</a> · <a href="#desktop-controls">Desktop controls</a> · <a href="#faq">FAQ</a>
</p>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/assets/screenshots/overview-dark.png">
    <img src="docs/assets/screenshots/overview-light.png" width="100%" alt="The macOS host prototype with a pairing code beside the Android conversation list">
  </picture>
</p>

<p align="center">
  <sub>Desktop and mobile prototypes with example data. Scan the code on your own computer to connect. <a href="docs/assets/screenshots/README.md">Image sources</a></sub><br>
  <sub>An unofficial community project for personal use. Not affiliated with OpenAI.</sub>
</p>

## Getting started

Download the host for the computer running Codex and a matching client for your phone or second Windows PC from [GitHub Releases](https://github.com/lunix1024/codex-remote/releases). Development builds are available from [GitHub Actions](https://github.com/lunix1024/codex-remote/actions), or you can [build from source](#building-from-source).

Sign in to a compatible Codex App on your computer. The Android client requires **Android 7.0 (API 24) or later with ARM64 (arm64-v8a) support**. The host uses the backend included with Codex App, so you can run it without a separate Codex CLI installation.

The [native HarmonyOS client](HarmonyOS/README.md) runs on phones and tablets with HarmonyOS 5.0.5 (API 17) or later. Sign the unsigned Release HAP before installing it on a device. The [initial standalone build, 1.0.0 (10002)](https://github.com/lunix1024/codex-remote/releases/tag/harmonyos-v1.0.0-10002), remains available.

| Host | Installation | Configuration and data directory |
| --- | --- | --- |
| Windows x64 | Keep `codex-remote.exe` in a stable location | `%APPDATA%\Codex Remote\` |
| macOS 13 or later | Unzip `codex-remote-macos-universal.zip` and drag `Codex Remote.app` to Applications | `~/Library/Application Support/Codex Remote/` |

| Client | Download and connect |
| --- | --- |
| Windows x64 | Extract the entire `codex-remote-client-windows-x64.zip` archive, run `codex_remote_client.exe`, and paste the host link. |
| Android 7.0+ ARM64 | Install `codex-remote-client.apk`, then scan the QR code or paste the host link. |
| HarmonyOS 5.0.5+ | Download `codex-remote-client-harmonyos-unsigned.hap`, [sign and install it](HarmonyOS/README.md#安装和签名), then scan the QR code or connect manually. |

The universal Mac package includes Apple silicon and Intel builds. Testing so far covers Apple silicon. GitHub downloads are ad hoc signed and have not been notarized by Apple. macOS may ask for file access again after an update. For frequent local updates, [build with a consistent signing certificate](#macos).

1. **Prepare the computer.** Initial sharing may require restarting Codex App. **If Codex is part of ChatGPT on your Mac, confirming a restart closes the entire ChatGPT application.** Finish or stop any running tasks first.
2. **Start the host.** Double-click `codex-remote.exe` or `Codex Remote.app` and wait for **服务已就绪** (Service ready). The host asks for confirmation before restarting the desktop app. See [Connection states](#connection-states).
3. **Choose an address.** On the same LAN, select the host's LAN address. For access from other networks, [we recommend Tailscale or EasyTier](#phone-and-remote-access). Select the host's virtual IPv4 address once both devices are connected. Click **点击显示二维码** (Show QR code) to reveal the code, then click it again to enlarge.
4. **Connect the client.** On Android, tap **扫码连接** (Scan to connect) and scan the QR code in the host window. On Windows, paste the host link into **主机地址** (Host address) and click **连接主机** (Connect). The client remembers the computer and tries to reconnect on the next launch.

To add another computer, go to **主机 → 扫码添加** (Hosts → Scan to add). If already connected, verify the target and tap **连接并切换** (Connect and switch). To refresh a saved connection, select the host and tap **重新扫码** (Rescan).

Alternatively, select **复制连接链接** (Copy connection link) on the computer and paste it into **主机地址** (Host address) in the app. It extracts the address and access password. For manual entry, find the current password in `.runtime/access.txt`. New installations keep `.runtime/` in the user directory listed above. [Upgrades](#update-the-program) reuse the existing runtime directory.

The host listens on all IPv4 interfaces on port `3210` by default. It serves the API used by HarmonyOS, Android, and Windows clients.

<a id="what-you-can-do"></a>

## Features

Open a conversation on your phone to see what Codex is doing on your computer. You can return to the list without stopping the task.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/assets/screenshots/android-dark.png">
    <img src="docs/assets/screenshots/android-light.png" width="100%" alt="Android prototypes showing status filters, a live code diff, and a command approval">
  </picture>
</p>

<p align="center"><sub>Android prototype · Conversation list · Live file changes · Command approval</sub></p>

| In the app | What you can do |
| --- | --- |
| **会话** (Conversations) | Search by title or filter by project and status. **待处理** (Needs attention) includes approvals, questions, and results that need confirmation. Status filters apply to loaded conversations. |
| **项目** (Projects) | Browse by folder, show conversations without a project, or add an existing folder from the computer. |
| **＋** (New) | Choose the host, project, and conversation preferences before starting. |
| **主机** (Hosts) | Scan, add, edit, switch, or remove computers. The app uses secure storage and connects to one host at a time. |
| **设置** (Settings) | View available account limits and archived conversations. Choose light, dark, or system appearance. |

**Inside a conversation**

- **Follow progress.** Expand tool activity and file changes, add instructions while a task runs, or stop it. Completion markers are stored on your phone for each host and conversation.
- **Use a suggested reply.** When desktop Codex generates a follow-up for this conversation, tap **填入** (Insert) or press Tab in the empty message box. Edit the draft before sending. This reuses the desktop result without another model request. Update the host, desktop adapter, and client together.
- **Answer questions.** In **待处理** (Needs attention), open a conversation marked **待回复** (Awaiting reply). Tap **回答问题** (Answer questions) above the message box to type a reply or choose an option. Update both the host and the mobile app to use this feature.
- **Review requests.** Check the command, reason, and working directory before deciding. Going back leaves the request pending. The app also handles file and permission approvals and follow-up questions.
- **Set preferences.** Tap the model summary by the message box to choose a model and review permissions. Drag the reasoning slider or tap a tick to select any effort level the model supports. Select Plan to review a proposed plan before starting work in the same conversation.
- **Speed up replies.** Turn on Fast when creating or editing a conversation with a supported model. Fast works with Plan and may increase usage.
- **Send attachments.** Attach up to eight files per message, preview images and text, or download originals. Wide screens show the list and conversation side by side.

<details>
<summary>View Android app screenshots of host management, a new conversation, and dark mode</summary>

<p align="center">
  <img src="docs/assets/screenshots/mobile-hosts.png" width="31%" alt="Saved hosts and scan to add">
  &ensp;
  <img src="docs/assets/screenshots/mobile-new.png" width="31%" alt="Choose a host, project, and preferences for a new conversation">
  &ensp;
  <img src="docs/assets/screenshots/mobile-chat-dark.png" width="31%" alt="Follow file edits and test progress in dark mode">
</p>

</details>

Available controls depend on the host and the experimental Codex App server. Update both the host and the client for Fast or Plan support. See the [Android guide](APP/README.md) and [limitations](#limitations).

## Desktop controls

The left pane shows the computer name, service status, and service controls. The right pane shows the QR code, address selector, and **复制连接链接** (Copy link). Stopping the service hides the QR code. Select **启动服务** (Start service) to reconnect.

The QR code starts hidden each time you launch the host app. Click the scan area or the eye at its top right to reveal the code. Click the visible code to enlarge it, or click the eye to hide it again. Changing the address or restarting the service preserves your visibility choice. The code always reflects the selected address. You can still copy the link while the code is hidden. Keep the link private because it contains the access token.

Select **设置** (Settings) in the upper right. In [偏好设置 (Preferences)](docs/assets/screenshots/host-preferences.png), choose light, [dark](docs/assets/screenshots/host-connection-dark.png), or system appearance, manage login startup, or quit. Use **连接配置** (Connection settings) to change the listen address, port, and password. Use [附件管理 (Attachment management)](#attachment-management) to review uploads and free disk space.

On **macOS**, closing the window or selecting **收起到菜单栏** (Hide to menu bar) leaves the service running. Click the Codex Remote menu bar icon and select **显示连接窗口** (Show connection window) to restore it. Select **退出 Codex Remote** (Quit Codex Remote) or press `⌘Q` to quit.

| Action | Result | Effect on desktop tasks |
| --- | --- | --- |
| On Windows, close, minimize, or select **收起到托盘** (Hide to tray) | Hides the window; the host service keeps running | Tasks continue |
| On Windows, click the tray icon or open the same EXE again | Restores the existing window | Tasks continue |
| **停止服务** (Stop service) | Disconnects the phone; keeps the desktop window so the service can be started again | Codex App and tasks continue |
| **退出程序** (Exit) or **退出 Codex Remote** (Quit Codex Remote) | Quits the host program and removes the tray or menu bar icon | Codex App and tasks continue |
| **保存并重启服务** (Save and restart service) | Saves settings and restarts the host service; the phone disconnects briefly | Codex App and tasks continue |
| **确认重启** (Confirm restart) during repair or update | Windows force-quits the desktop app immediately. macOS requests a normal quit. Both reopen the app. | **Save your work first. Restarting can interrupt tasks and discard unsaved changes.** |

### Send and receive Dot messages on Windows and macOS hosts (experimental)

On the Windows or Mac host, open **偏好设置** (Preferences) and turn on **允许远程查看 Dot** (Allow remote viewing of Dot). To send text, also enable **允许远程发送 Dot 消息** (Allow remote sending of Dot messages). Select **Dot** next to the host name on the client's Conversations screen to open the main chat and follow replies live. Reopen the chat after changing permissions.

Both settings are off by default. **Enabling sending lets anyone who can sign in to the host send messages to Dot on your behalf.** Turning off viewing also revokes sending. Only one client can open Dot at a time. Opening the chat may mark messages as read. The app syncs recent text visible in the terminal until you leave the chat or put the app in the background. If the send result is unclear, check the conversation first. The app never resends automatically.

The bundled Codex must support `tui_dots`, and the signed-in account must have access to Dot. No separate CLI installation or login is needed.

### Attachment management

When the Mac or Windows host service is ready, open **设置 → 附件管理** (Settings → Attachment management) to see the number and total size of files uploaded by clients to this computer. Select **刷新** to update the totals or **打开文件夹** to open the host’s `.runtime/uploads` directory.

- **永久保留** (Keep forever) is the default for both new and existing uploads.
- **Automatic cleanup** removes files 7, 30, or 90 days after upload. The host checks for expired files as soon as you confirm, each time the service starts, and every 24 hours while it runs. Select **永久保留** to turn off automatic cleanup without restarting.
- **清理附件** (Manual cleanup) asks for confirmation before removing all eligible files in the displayed totals, including recent uploads. This leaves the retention setting unchanged.

Both modes skip invalid records and conversations with active tasks or uncertain status. Before deleting a file, the host reads it in chunks and compares its SHA-256 digest with the one saved at upload. If the file is unreadable or the digest is missing or mismatched, cleanup keeps both the file and its upload record. Refreshing the totals does not read file contents.

Cleanup removes only uploaded copies on the host. Chat history, project files, and originals on the client remain intact. **Deletion is permanent and attachments in past messages may stop opening.** Save any files you need outside the uploads directory first.

### Start at login

Enable **开机启动** in Preferences to launch in the tray when the current user signs in to Windows, without administrator rights. Disable the same switch to cancel. Keep the EXE at a stable path and re-enable the setting after moving it.

On a Mac, select **登录时打开** (Open at login) in Preferences in `Codex Remote.app`. If approval is pending, follow the prompt to allow the login item in System Settings. This option appears only in the app bundle.

Manual launches and login startup use the same settings for the current user. The login entry does not store the password.

<a id="configuration"></a>

### Edit connection settings

1. Open **设置 → 连接配置** (Settings → Connection settings).
2. Edit the listen address, port, or fixed access password.
3. Select **保存并重启服务** (Save and restart service) and wait for the settings to take effect.

| Connection setting | Default | Details |
| --- | --- | --- |
| Listen address | `0.0.0.0` | Enter a hostname or IP address. The default listens on all IPv4 interfaces. Use `127.0.0.1` for local access only |
| Port | `3210` | An integer from `1` to `65535` |
| Fixed access password | Blank | A fixed password must contain 12–512 UTF-16 code units. Spaces and special characters are preserved |

Leaving the password blank generates a new one each time the service starts. Rescan or update the saved password on your phone. If the fixed password stays the same, the app tries to sign in automatically.

Edit these three settings in the host window only. If validation or saving fails, your input stays in the form.

<details>
<summary>Preview the Windows connection settings prototype</summary>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/assets/screenshots/connection-settings-dark.png">
    <img src="docs/assets/screenshots/connection-settings-light.png" width="100%" alt="Windows prototype with listen address, port, and optional fixed password">
  </picture>
</p>

</details>

## Updating and troubleshooting

### Update the program

1. Select **退出程序** (Exit) in Windows Preferences or the tray menu, or **退出 Codex Remote** (Quit Codex Remote) in the Mac menu bar. **Closing the window leaves the host running.**
2. On Windows, replace `codex-remote.exe` in its original location. On macOS, unzip the new archive and replace `Codex Remote.app` in Applications. Keep the existing configuration and `.runtime/`.
3. Open the updated host and wait for the service. The APP authenticates with its saved password if still valid, or you can rescan.

**On the first upgrade**, the host looks for settings in the [current user's data directory](#getting-started). If none exist there, it copies the listen address, port, and fixed password from a valid old configuration beside the EXE or in the development project root. The original file stays in place. The host also copies any saved custom address to the user directory and continues to use the existing `.runtime/` to preserve shared connections and attachment history.

If you previously supplied your connection details through launch arguments or environment variables, enter them in [Connection settings](#edit-connection-settings) and remove old arguments from your shortcuts.

If the host cannot import the old settings or the saved settings are damaged, the service stays stopped. Open **连接配置** (Connection settings), check the defaults and enter your fixed password if needed. Select **保存并重启服务** (Save and restart service) to apply the settings. Cancel to leave the original data intact.

If the old setup was for diagnostics only, the host leaves the service stopped on the first launch after migration. Select **启动服务** (Start service) to connect.

Matching adapter compatibility fingerprints reuse the shared connection. If an older adapter still works, the host offers an optional connection update. Confirm updates only when idle, since they restart the desktop app. Changes limited to the UI, host API, or version number do not require an adapter update.

Migrating from early versions that still lock the main EXE requires exiting both the old host and Codex once. See [Updating the EXE while keeping Codex running](docs/EXE更新不退出Codex.md) for cache, fingerprint, and migration details.

### Recover Codex from a phone

Update both apps and enable **设置 → 偏好设置 → 允许远程修复 Codex** on the Mac or Windows host. This setting is off by default. It takes effect immediately and applies to **all authenticated clients**. Keep the password and QR code private.

The host accepts logins while the desktop is offline and tries to rediscover the shared connection. After two consistent checks, select **启动 Codex** if the app has exited or **一键修复** if the running app has lost its shared connection. A restart requires confirmation. Windows immediately force-quits the desktop app. macOS requests a normal quit. This can close all of ChatGPT, interrupt tasks, or discard unsaved work.

The host rechecks the fault before acting and handles one repair at a time. The client keeps the login, conversation and draft without resending messages or approvals. Recovery requires an awake, reachable computer and a running Codex Remote service.

### Connection states

**macOS** looks for `Codex.app` or a Codex-enabled `ChatGPT.app` in `/Applications` and `~/Applications`. The app must have the bundle identifier `com.openai.codex` and include the bundled backend. For a custom location, see [Advanced deployment](#advanced-deployment).

Before opening a new desktop app, the host sends an HTTPS HEAD request to `https://chatgpt.com/` without account information or cookies. If the check fails, it waits briefly and retries once. macOS opens the app even if the service remains unavailable. Reusing a shared connection skips this check.

Once the service is ready, the host checks desktop sign-in once in the background over the existing connection. **查看桌面提示** (View desktop notice) leaves pairing available. If account lookup times out or workspace routing fails, check your network and try **File → New Window** in ChatGPT. For a full restart, wait for tasks to finish, stop the service, quit ChatGPT with `⌘Q`, then start the service again. Restarting only the service reuses the shared desktop.

If the desktop app needs a restart, macOS displays a confirmation dialog. The default action keeps the current app running. Confirming requests a normal quit. If the app is unresponsive, wait until tasks finish, quit the desktop app manually, and click **启动服务** (Start service).

**Windows** shows connection progress in the main window. When opening a new desktop, the host prefers the verified Microsoft Store package’s own execution alias to preserve ChatGPT’s package identity and the local shared connection. If no matching alias is available, it uses the verified desktop EXE.

Save your work before selecting **确认重启** (Confirm restart) for a local repair, a bridge update, or a remote repair. Windows immediately terminates the verified Codex or ChatGPT desktop processes in the current sign-in session. The host checks the full executable path and process identity. It reopens the app as soon as Windows confirms those processes have exited. The restart stops if permissions prevent verification, a process remains, or a new instance appears.

Before a cold start, the host sends an anonymous HEAD request to `https://chatgpt.com/` using Windows proxy settings. It retries once on failure and waits up to about 5.8 seconds in total. The app still opens offline. Reusing a shared desktop skips this check. Once ready, the host checks sign-in once in the background over the existing connection. If a sign-in, timeout, or workspace routing notice appears above the QR code, check sign-in, network and proxy settings, then open a new ChatGPT window. Phone pairing stays available.

| Status or notice | What to do |
| --- | --- |
| 正在准备连接 — Preparing | Wait for installation and shared connection checks |
| 服务已就绪 — Service ready | Select an address and scan. **更新连接** means an optional update; the current connection remains usable |
| 连接需要修复 — Needs repair | Read the reason and select **一键修复** (Repair). Listener errors can be addressed in **连接配置** (Connection settings) |
| 修复前请确认 — Confirm before repair | Select **确认重启** when tasks can be interrupted, or **取消** (Cancel) to keep the desktop |
| 正在修复连接 — Repairing | Wait for checks or restart to finish |
| 服务已停止 — Service stopped | Select **启动服务** (Start service) to reconnect the phone |

If the host cannot verify the process path or permissions, select **查看问题详情** (View details) in the main window. Check the installation path and permissions before trying again. See the [startup compatibility fix](docs/Codex更新后启动失败修复.md) for older launch conflicts.

## FAQ

**Why does the desktop ask me to select a project when I chose “No project” on my phone?**

Older hosts could inherit `/` on macOS or the app's installation folder under `WindowsApps` on Windows. The former can trigger the project prompt, and the latter can disappear after a desktop update. Update Codex Remote on the computer. Each new conversation without a project gets its own folder under `Documents/Codex/YYYY-MM-DD/remote-<random ID>`. Existing conversations keep their working directories. Tap the conversation title to check the path.

**What if OneDrive redirects Documents or the desktop uses a custom folder on Windows?**

With a standard installation, the host uses `%USERPROFILE%\Documents\Codex`. The desktop recognizes this path pattern. The host does not automatically follow Documents redirection or use a custom folder that depends on private desktop metadata. If the path contains a junction, symbolic link, or cloud storage reparse point, the host stops before creating the conversation. You can select an existing local project without changing permissions or moving your documents.

**Double-clicking shows no new window, but the phone still connects.**

The host may still be running in the background. Click the Windows tray icon or open the same EXE again. On a Mac, click the Codex Remote menu bar icon and select **显示连接窗口** (Show connection window). Quit the host before replacing it.

**A QR code appears, but the phone cannot connect.**

QR codes use the selected address without a reachability check, including `127.0.0.1`, `localhost`, and IPv6 loopback addresses. On the phone, loopback points to the phone itself. For a direct connection, choose a reachable LAN or VPN address and check the firewall. On macOS, also check whether Codex Remote has permission to access the local network. For forwarding, use the actual public address. See [Phone and remote access](#phone-and-remote-access).

**Settings or the password did not change after saving.**

In **设置 → 连接配置** (Settings → Connection settings), select **保存并重启服务** (Save and restart service). Wait for the service to become ready, then copy a fresh link or rescan. `.runtime/access.txt` records the current password. Editing it has no effect on the settings.

**Do I need to scan again after restarting the service?**

Rescan or update the saved password when a random password changes. With an unchanged fixed password, the APP first attempts automatic authentication. If the address changes, credentials are rejected, or the host is unreachable, follow the connection page. See [Desktop controls](#desktop-controls) for the difference between restarting the host service and Codex App.

**Why does Codex launched directly not share its connection?**

Codex Remote prepares the shared connection. Start or repair it through this program. If an existing independent desktop must restart, Codex Remote explains the impact and waits for confirmation.

## Phone and remote access

**We recommend Tailscale or EasyTier for remote access.** You can connect to the host's virtual IP over mobile data or another Wi-Fi network without exposing the Codex Remote port to the public internet. Consider Nginx + FRP if the client cannot join the virtual network or you need a public domain.

Codex Remote does not configure virtual networks, firewalls, or port forwarding for you. The access password authenticates requests. HTTP itself is unencrypted. Use an encrypted virtual network or HTTPS across public networks. TCP forwarding alone does not enable HTTPS. See [Advanced deployment](#advanced-deployment) for certificates. Do not share QR codes or links containing access passwords.

### Recommended option — Tailscale or EasyTier

1. **Join the same virtual network.** Install the same networking app on the host and on your Android phone or Windows client. With [Tailscale](https://tailscale.com/docs/how-to/connect-to-devices), join both devices to the same tailnet. With [EasyTier](https://easytier.cn/en/guide/network/quick-networking.html), use the same network name and network secret on both devices and keep encryption enabled.
2. **Select the host's virtual IPv4 address.** Find the virtual IP of the computer running Codex in the networking app, then select it from the address dropdown in Codex Remote. If it is missing, choose **自定义地址** (Custom address) and enter the full URL, such as `http://100.101.102.103:3210`. Use the actual IP, port, and protocol.
3. **Connect and verify.** Keep both devices connected to the virtual network. Scan the QR code on Android or paste the connection link on Windows. To test remote access on a phone, turn off Wi-Fi and open a conversation over mobile data.

By default, the host listens on `0.0.0.0:3210` across all IPv4 interfaces. If you previously bound the service to `127.0.0.1` for FRP, switch to the host's virtual IPv4 address or restore the default in [Connection settings](#edit-connection-settings). A custom address updates the QR code and link without changing the listener. If the connection still fails, check that the virtual network's access rules and the host firewall allow the client to reach the host's TCP port (default `3210`).

### Alternative — Public port forwarding

For tunnels, port forwarding, or an HTTPS reverse proxy, select **自定义地址 (Custom address)** from the address dropdown. Enter the complete external URL, such as `https://remote.example.com:8443`, then click **保存并使用 (Save and use)** on Windows or **保存 (Save)** on macOS. The external port can differ from the local listening port. The QR code and copied link update immediately without a service restart. Local addresses remain available in the dropdown.

The host saves the root address in the [current user's data directory](#getting-started) and selects it on the next launch. The saved address contains no tokens. Existing query strings and fragments are removed, and each service restart rebuilds the link with the new token. The app uses `/api/` under the service root. Configure reverse proxies to preserve that path. Additional prefixes such as `/codex/` are unsupported.

#### Public access example: Nginx + FRP

This example requires a public server, a domain pointing to it, and a Windows host that stays running. Nginx and `frps` run on the same public server. Run `frpc`, Codex Remote, and Codex App together on the Windows host.

```text
Android APP (external network)
  | HTTPS: remote.example.com:443
  v
Public server: Nginx
  | HTTP within public server: 127.0.0.1:13210
  v
Public server: frps
  | TLS tunnel (frpc connects to server port 7000)
  v
Codex App host (Windows): frpc
  | HTTP within Codex App host: 127.0.0.1:3210
  v
Codex Remote
```

Replace `remote.example.com`, `7000`, and `13210` with your deployment values. The two `127.0.0.1` addresses refer to the public server itself and the Windows host running Codex App, respectively. Both HTTP hops stay within their respective machines over loopback; encrypt these hops too if they cross machines.

1. **Prepare the host and domain.** Point the domain to the public server. On the Windows host running Codex App, set Codex Remote to listen on `127.0.0.1:3210` so `frpc` on that same host can connect. Keep access-password authentication enabled.
2. **Configure the FRP TCP mapping and TLS.** Map `localIP = "127.0.0.1"` and `localPort = 3210` to `remotePort = 13210`. Explicitly set `transport.tls.enable = true` at the top level of `frpc.toml` and `transport.tls.force = true` at the top level of `frps.toml`. Configure FRP's own client authentication as well; see the [FRP TLS documentation](https://gofrp.org/en/docs/features/common/network/network-tls/) for server certificate verification.
3. **Configure the Nginx HTTPS entry point.** Obtain a certificate trusted by the phone, for example through Let's Encrypt and Certbot, and enable automatic renewal. After a successful renewal, run `nginx -t` before gracefully reloading Nginx. Proxy the HTTPS site's root `/` to `http://127.0.0.1:13210`, preserve `Host`, disable SSE response buffering (`proxy_buffering off`) and streaming upload buffering (`proxy_request_buffering off`), and configure upload size and long-connection timeouts. See the [Certbot documentation](https://eff-certbot.readthedocs.io/en/stable/using.html#automated-renewals) for certificate issuance and renewal.
4. **Switch the APP and verify access.** Set the desktop's custom address to `https://remote.example.com`, then rescan or update the saved APP host address and sign in with the current access password. The APP does not follow HTTP redirects automatically, so enter the HTTPS address directly. Verify login, conversation reads, and live responses from an external network. Without a Cookie, `/api/session` should return `authenticated: false`, while business APIs such as `/api/projects` should return `401`.
5. **Restrict the plain HTTP entry point.** Once HTTPS works, block public access to `13210` with the public server's host firewall or cloud security group while allowing Nginx on that same server to access the port. Make the restriction survive server restarts. Restrict only this service's mapped port to avoid affecting other applications using the same FRP instance.

| Example port | Purpose | Access |
| --- | --- | --- |
| `443/TCP` | Nginx HTTPS for the APP | Allow public access |
| `80/TCP` | HTTP-01 certificate issuance and renewal | Allow as required; redirect other requests for this domain to HTTPS |
| `7000/TCP` | Tunnel entry point from `frpc` to `frps` | Allow the Codex App host to connect as needed |
| `13210/TCP` | FRP mapped port used by Nginx | Public server loopback only |
| `3210/TCP` | Codex Remote accessed by `frpc` | Codex App host loopback only |

**TLS scope:** Nginx HTTPS protects the phone APP's connection to the public server; FRP TLS protects the tunnel between the public server and the Codex App host. Configure both separately. `transport.tls.force` applies to every client of the same `frps` instance and does not turn other mapped ports into HTTPS. Configuring Nginx HTTPS alone does not require an FRP restart. When changing FRP configuration, reload or restart as required by your version and check that clients for other mappings are compatible before switching.

<a id="advanced-configuration"></a>

## Advanced deployment

Manage the listen address, port, and fixed access password in [Connection settings](#edit-connection-settings). Existing deployments can continue to use these environment variables.

| Environment variable | Purpose |
| --- | --- |
| `TLS_CERT`, `TLS_KEY` | Set both PEM certificate and private key paths to enable HTTPS. The certificate must match the address and be trusted by the phone |
| `CODEX_REMOTE_DESKTOP_EXE` | Absolute path to the Codex desktop app. Use the EXE on Windows or the `.app` bundle or its main executable on macOS |
| `CODEX_REMOTE_RUNTIME_DIR` | Custom runtime data directory. See [Getting started](#getting-started) for the default location |

Host settings and runtime data can contain passwords, connection tokens, and logs. Keep them private and out of source control.

## Limitations

- Opening a conversation in the Android app automatically tries to resume it. You can send messages once the shared instance confirms it has loaded the conversation. Browsing the list does not resume unloaded conversations. If another Codex instance holds the conversation, you can still read it. Refresh after the other instance releases it. If recovery fails, open the conversation in the shared Codex desktop and refresh.
- Unsupported tools and MCP forms must be handled in the Codex desktop.
- The Android and Windows clients support attaching images and files, sending attachment-only messages, previews, and downloads. On Windows, you can paste files copied from File Explorer into the message box. Open a received attachment and select **下载** (Download) to choose where to save the original. Each message supports up to 8 attachments, with no hard per-file upload or download size limit. Files over 20 MiB trigger a notice, and downloading them requires additional confirmation. Automatic image previews have a 20 MiB budget. UTF-8 text previews are limited to 1 MiB. Download other formats and open them with an appropriate application. Host uploads are cached in `.runtime/uploads`. The host keeps them indefinitely by default. See [Attachment management](#attachment-management).
- File previews read the host's current files. Deleted temporary files, expired links, and attachments containing only a cloud file ID cannot be recovered.
- The project targets personal use, with no multi-user isolation or automation management. Available models and reasoning efforts come from the host. Anyone with login access can use the task and file capabilities exposed by the shared connection.
- Windows native windows and Flutter layouts have automated verification. On macOS, tests on Apple silicon cover an [isolated desktop connection](verification/macos-desktop-readonly.json) and the [shared backend, login, and attachment reads](verification/macos-shared-readonly.json). Intel hardware remains untested. Both architectures require a compatible Codex App.
- Physical-device keyboards, long-running sessions, and compatibility after desktop updates still need ongoing verification.

## Building from source

Download manual builds from GitHub Actions. Pushing a version tag starting with `v` publishes the Windows host EXE, universal macOS host ZIP, portable Windows client ZIP, signed Android APK and unsigned HarmonyOS HAP in one GitHub Release once all five builds succeed. See [GitHub build automation](docs/GitHub自动打包.md) for configuration and signing instructions.

The root `VERSION` file manages versions across all components. With Python 3.11+, run `python scripts/version.py <new-version>` to update the host, Flutter and HarmonyOS manifests and the Cargo lockfile. This increments the Android and HarmonyOS build numbers independently. Run `python scripts/version.py --check` before a release.

### macOS

Install Xcode Command Line Tools and Rust 1.89+ with rustup. Run these commands from the project root.

```bash
rustup target add aarch64-apple-darwin x86_64-apple-darwin
cargo test --all-targets --locked
# Run setup once per Mac. Subsequent builds only need the packaging script.
bash scripts/setup-macos-signing.sh
bash scripts/package-macos.sh
```

Setup creates a dedicated self-signed certificate and a non-exportable private key in your login keychain. Only the certificate fingerprint is stored in `~/.config/codex-remote/macos-signing-identity`. Keychain may ask you to allow `codesign` to use the private key on first use. To use an existing identity, skip setup and set `MACOS_SIGNING_IDENTITY` to its 40-digit hexadecimal fingerprint from `security find-identity -p codesigning`. Packaging stops if the selected identity is missing.

The outputs are `dist/Codex Remote.app` and `dist/codex-remote-macos-universal.zip`. Let active tasks finish, quit both Codex Remote and the connected ChatGPT or Codex app, replace the app in Applications, then reopen it. If macOS prompts for Documents access after switching identities, you can grant it to the named app under System Settings → Privacy & Security → Files & Folders.

Keep using the same certificate for updates and avoid switching between local builds and GitHub downloads. Run `bash scripts/test-macos-signing.sh "/Applications/Codex Remote.app" "dist/Codex Remote.app"` to check whether the two builds have compatible signing identities. For local development, run `cargo run --locked` to open the host window. Development and release builds share the settings in the [current user's data directory](#getting-started).

### Windows

Install Rust 1.89+ with the MSVC toolchain, Visual Studio Build Tools with C++ build tools, and the Windows SDK. Then run the following commands from the project root.

```cmd
cargo test --all-targets --locked
cargo build --release --locked
copy /Y target\release\codex-remote.exe codex-remote.exe
```

Then double-click `codex-remote.exe` in the project root. Build tools are not needed on the phone or other devices accessing the service.

### Project layout

| Directory | Contents |
| --- | --- |
| `src/` | Rust host, shared adapter, HTTP APIs, authentication, and Win32 and AppKit interfaces |
| `APP/` | Flutter Android and Windows clients, build instructions, and protocol tests |
| `tests/`, `examples/` | Integration tests and shared backend/desktop verification |
| `verification/windows-gui/` | Windows launch, single-instance restore, and tray verification tools |
| `docs/` | Flows, implementation notes, and verification records |

The [Android guide](APP/README.md) covers APK builds and signing. See [GUI verification tools](verification/windows-gui/README.md) for Windows checks.

## Feedback and contributing

When reporting an issue, include your Windows or macOS version, Codex App version, build version or commit, reproduction steps, and expected behavior. Remove access passwords, URL tokens, connection tokens, conversation content, and private file paths from logs and screenshots.

For code changes, describe behavior changes and run relevant checks. For Android changes, verify the phone layout and connection flow. Desktop GUI changes need launch, tray or menu bar, and window-restore checks. Acceptance records document tested and unverified boundaries.

## Related documentation

The linked guides are currently in Chinese.

- [Android client](APP/README.md): scanning, hosts, Plan, quotas, attachments, and APK builds.
- [Updating the EXE while keeping Codex running](docs/EXE更新不退出Codex.md): upgrade steps, adapter caches, and compatibility fingerprints.
- [System flow](docs/整体流程图.md): GUI startup, processes, shared connections, and data ownership.
- [Windows GUI verification](verification/windows-gui/README.md): launch, single-instance restore, and tray tools.
- [Acceptance record](docs/首版验收记录.md): automated checks, integration checks, and uncovered cases.
- [GitHub build automation](docs/GitHub自动打包.md): Windows and macOS hosts, Windows and Android clients, and release configuration.
- [Open-source integration references](docs/开源接入参考.md): design sources and pinned commits.

## License

This project is licensed under the [MIT License](LICENSE). Third-party components and assets retain their respective licenses and copyright notices. See [Third-party notices](APP/THIRD_PARTY_NOTICES.md) for UI design sources and corresponding license text.
