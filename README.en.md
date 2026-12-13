<p align="center">
  <a href="README.md">简体中文</a> · <b>English</b>
</p>

<p align="center">
  <img src="assets/brand/icon-preview.png" width="96" height="96" alt="Codex Remote logo">
</p>

<h1 align="center">Codex Remote</h1>

<h3 align="center">Step away from your computer. Keep working.</h3>

<p align="center">
  Use Codex App on your Windows PC or Mac from your Android phone.<br>
  Read replies, add instructions, and handle approvals in the same conversation.
</p>

<p align="center">
  <img alt="Android 7.0 or later" src="https://img.shields.io/badge/Android-7.0%2B-6485AB?style=flat-square&logo=android&logoColor=white&labelColor=29394D">
  <img alt="Windows host" src="https://img.shields.io/badge/Host-Windows-6485AB?style=flat-square&labelColor=29394D">
  <img alt="macOS 13 or later host" src="https://img.shields.io/badge/Host-macOS%2013%2B-6485AB?style=flat-square&labelColor=29394D">
  <img alt="Rust and Flutter" src="https://img.shields.io/badge/Rust%20%2B%20Flutter-6485AB?style=flat-square&labelColor=29394D">
  <a href="LICENSE"><img alt="MIT License" src="https://img.shields.io/badge/License-MIT-6485AB?style=flat-square&labelColor=29394D"></a>
</p>

<p align="center">
  <a href="https://github.com/lunix1024/codex-remote/releases">Download</a> · <a href="#getting-started">Get started</a> · <a href="#desktop-controls">Desktop controls</a> · <a href="#features">Features</a> · <a href="#faq">FAQ</a>
</p>

<p align="center">
  <sub>An unofficial, community-developed tool for personal use, with no affiliation with OpenAI. Supports Android clients and Windows or macOS hosts.</sub>
</p>

<h3 align="center">Manage connections on your computer. Keep working on your phone.</h3>

<p align="center">
  <img src="docs/assets/screenshots/host-connection.png" width="900" alt="Windows desktop: service ready, connection QR code, address selection, and system tray controls">
</p>

<p align="center">Double-click to start, scan to connect, and keep the service running in the Windows system tray or Mac menu bar.</p>

<p align="center">
  <img src="docs/assets/screenshots/mobile-inbox.png" width="31%" alt="Android conversation list with task status filters">
  &ensp;
  <img src="docs/assets/screenshots/mobile-chat.png" width="31%" alt="Live conversation with a file diff, test progress, and follow-up input">
  &ensp;
  <img src="docs/assets/screenshots/mobile-approval.png" width="31%" alt="Review a command, its purpose, and the working directory on Android">
</p>

<p align="center">
  <sub>Actual application rendering with isolated demo data. QR codes, hosts, and conversation content are examples; the interface is shown in Chinese. <a href="docs/assets/screenshots/README.md">Screenshot versions and capture notes</a></sub>
</p>

## Getting started

Download the host for your operating system and the matching Android APK from [GitHub Releases](https://github.com/lunix1024/codex-remote/releases). Development builds are available from [GitHub Actions](https://github.com/lunix1024/codex-remote/actions), or you can [build from source](#building-from-source).

Sign in to a compatible Codex App on your computer. Your phone needs **Android 7.0 (API 24) or later**. Everyday use requires neither Node.js nor a separate Codex CLI installation.

| Host | Installation | Configuration and data directory |
| --- | --- | --- |
| Windows x64 | Keep `codex-remote.exe` in a stable, writable directory | The directory containing the EXE |
| macOS 13 or later | Unzip `codex-remote-macos-universal.zip` and drag `Codex Remote.app` to Applications | `~/Library/Application Support/Codex Remote/` |

The universal Mac package includes Apple silicon and Intel builds. Testing so far covers Apple silicon. The app has an ad hoc signature and has not been notarized by Apple. If macOS blocks the downloaded app, you can [build it locally](#macos).

1. **Prepare the computer.** Initial sharing may require restarting Codex App. **If Codex is part of ChatGPT on your Mac, confirming a restart closes the entire ChatGPT application.** Finish or stop any running tasks first.
2. **Start the host.** Double-click `codex-remote.exe` or `Codex Remote.app` and wait for **服务已就绪** (Service ready). The host asks for confirmation before restarting the desktop app. See [Connection states](#connection-states).
3. **Choose an address.** Select a LAN or VPN address the phone can reach. For tunnels or port forwarding, use **自定义地址** (Custom address) to enter the external URL. The QR code updates with the address. Click it to enlarge.
4. **Scan on the phone.** Install and open the APK, then select **扫码连接** (Scan to connect). To add another host, select **扫码添加** (Scan to add) in host management. Successful connections are remembered and restored on later launches.

Alternatively, select **复制连接链接** (Copy connection link) on the computer and paste it into **主机地址** (Host address) in the APP. It extracts the address and access password. For manual entry, find `.runtime/access.txt` in the data directory listed above.

The default listener uses all IPv4 interfaces on port `3210` and serves APP APIs only. Enable **网页访问** (Web access) in [connection settings](#edit-connection-settings) for browser access.

## Desktop controls

On **Windows**, the **连接** (Connection) page contains host status, the QR code, and addresses. **偏好设置** (Preferences) provides login startup, connection settings, and Exit.

On **macOS**, use the main window to scan or copy a link, choose an address, and start or stop the service. Closing the window or selecting **收起到菜单栏** (Hide to menu bar) leaves the service running. Click the blue double-ring icon in the menu bar and select **显示连接窗口** (Show connection window) to restore it. Select **退出 Codex Remote** (Quit Codex Remote) or press `⌘Q` to quit.

| Action | Result | Effect on desktop tasks |
| --- | --- | --- |
| On Windows, close, minimize, or select **收起到托盘** (Hide to tray) | Hides the window; the host service keeps running | Tasks continue |
| On Windows, click the tray icon or open the same EXE again | Restores the existing window | Tasks continue |
| **停止服务** (Stop service) | Disconnects the phone; keeps the desktop window so the service can be started again | Codex App and tasks continue |
| **退出程序** (Exit) or **退出 Codex Remote** (Quit Codex Remote) | Quits the host program and removes the tray or menu bar icon | Codex App and tasks continue |
| **保存并重启服务** (Save and restart service) | Saves settings and restarts the host service; the phone disconnects briefly | Codex App and tasks continue |
| **确认重启** (Confirm restart) during repair or update | Closes and reopens Codex App | **May interrupt tasks; confirm when idle** |

### Start at login

Enable **开机启动** in Preferences to launch in the tray when the current user signs in to Windows, without administrator rights. Disable the same switch to cancel. Keep the EXE at a stable path and re-enable the setting after moving it.

On a Mac, select **登录时打开** (Open at login) in the main window of `Codex Remote.app`. If approval is pending, follow the prompt to allow the login item in System Settings. This option appears only in the app bundle.

Login startup reads configuration from the directory for your platform. It does not save temporary command-line arguments or passwords from the current launch.

### Edit connection settings

1. On Windows, open **偏好设置 → 编辑连接配置** (Preferences → Edit connection settings). On macOS, click **连接设置…** (Connection settings) or press `⌘,`.
2. Edit the listen address, port, fixed access password, web access, or automatic browser opening.
3. Select **保存并重启服务** (Save and restart service) and wait for the settings to take effect.

Leaving the password blank generates a new one each time the host service starts. Old links expire, so rescan or update the password saved on the phone. If a fixed password has not changed, the APP first tries to authenticate automatically with its saved credentials.

Values overridden by launch arguments or environment variables are read-only. Validation and save failures preserve your input. If another program edits the configuration file, select **重新加载** (Reload) on Windows, or cancel and reopen settings on macOS. See [Advanced configuration](#advanced-configuration) for file and terminal settings.

<details>
<summary>View the connection settings window</summary>

<p align="center">
  <img src="docs/assets/screenshots/host-configuration.png" width="900" alt="Windows connection settings: listen address, port, masked password, and Save and restart service">
</p>

</details>

<a id="what-you-can-do"></a>

## Features

Codex Remote connects the Android APP and desktop Codex App to the same backend, so you can continue the same conversation on either device.

| Scenario | Features |
| --- | --- |
| Manage desktop connections | Native desktop window, system tray or menu bar, login startup, connection settings, and service restart |
| Connect a phone | Scan to connect, add, or rescan a host; paste complete links or enter details manually |
| Continue existing work | Browse and search past or archived conversations. Filter by project, start a conversation with or without a project, or choose a host folder from Android to create a project |
| Follow tasks | Stream replies and tool activity, add instructions during execution, stop tasks, and expand execution details |
| Check conversation status | Running, completed, awaiting approval or input; unread completion markers stored locally per host and conversation |
| Adjust preferences | Models, reasoning efforts, and review modes follow the host's supported options and actual saved values |
| Plan before execution | Single-use Plan mode and structured plan cards; start execution in the same conversation or keep refining |
| Confirm actions | Handle supported command, file, and permission approvals, plus single-choice, multiple-choice, free-text, and private answers |
| Work with attachments | Up to 8 attachments per message, image previews, file cards, text previews, and original downloads |
| Switch hosts | Add, edit, delete, and switch hosts with system secure storage; connect to one host at a time |
| View account limits | Weekly remaining quota, reset time, and account information, depending on what the Codex App backend returns |
| Use different screens | Bottom navigation on phones, two columns on wide screens, system or manual theme selection, and copyable conversation details |

<details>
<summary>More phone screenshots</summary>

<p align="center">
  <img src="docs/assets/screenshots/conversation-dark.png" width="32%" alt="Conversation in dark mode">
  &ensp;
  <img src="docs/assets/screenshots/threads.png" width="32%" alt="Project filtering and conversation list">
</p>

<p align="center">
  <img src="docs/assets/screenshots/settings.png" width="32%" alt="Conversation settings with normal and Plan modes, model, five reasoning efforts, and review permissions">
  &ensp;
  <img src="docs/assets/screenshots/approval.png" width="32%" alt="Handling a command approval on the phone">
</p>

<p align="center">
  <img src="docs/assets/screenshots/attachments.png" width="32%" alt="Image attachments and file cards">
  &ensp;
  <img src="docs/assets/screenshots/thread-details.png" width="32%" alt="Conversation name, project, and working directory">
</p>

</details>

This project depends on Codex App's experimental app-server capabilities and may need adaptation after desktop updates. Plan requires matching host and APP updates plus backend protocol support. Quota is shown as unavailable when not provided. See the [Android guide](APP/README.md) for detailed controls and [Limitations](#limitations) for supported behavior.

## Updating and troubleshooting

### Update the program

1. Select **退出程序** (Exit) in Windows Preferences or the tray menu, or **退出 Codex Remote** (Quit Codex Remote) in the Mac menu bar. **Closing the window leaves the host running.**
2. On Windows, replace `codex-remote.exe` and keep `codex-remote.json` and `.runtime/` beside it. On macOS, unzip the new archive and replace `Codex Remote.app` in Applications. Keep the configuration and runtime data in your user directory.
3. Open the updated host and wait for the service. The APP authenticates with its saved password if still valid, or you can rescan.

Matching adapter compatibility fingerprints reuse the shared connection. You can also keep using a healthy older adapter. Windows offers **更新连接** (Update connection) on the status card. On macOS, choose **继续使用原连接** (Keep current connection) to defer the update. Confirm updates only when idle, since they restart the desktop app. Changes limited to the UI, host API, or version number do not require an adapter update.

Migrating from early versions that still lock the main EXE requires exiting both the old host and Codex once. See [Updating the EXE while keeping Codex running](docs/EXE更新不退出Codex.md) for cache, fingerprint, and migration details.

### Connection states

**macOS** looks for `Codex.app` or a Codex-enabled `ChatGPT.app` in `/Applications` and `~/Applications`. The app must have the bundle identifier `com.openai.codex` and include the bundled backend. Use the [terminal commands](#command-line-options) below to check installation paths. For a custom location, set `CODEX_REMOTE_DESKTOP_EXE` to the absolute path of the desktop app.

If the desktop app needs a restart, macOS displays a confirmation dialog. The default action keeps the current app running. Confirming requests a normal quit. If the app is unresponsive, wait until tasks finish, quit the desktop app manually, and click **启动服务** (Start service).

**Windows** shows connection preparation, errors, and recovery at the top of the Connection page, without a restart dialog at startup.

| Status or notice | What to do |
| --- | --- |
| 正在准备连接 — Preparing | Wait for installation and shared connection checks |
| 服务已就绪 — Service ready | Select an address and scan. **更新连接** means an optional update; the current connection remains usable |
| 连接需要修复 — Needs repair | Read the reason and select **一键修复** (Repair). Listener errors can be addressed in **连接设置** (Connection settings) |
| 修复前请确认 — Confirm before repair | Select **确认重启** when tasks can be interrupted, or **取消** (Cancel) to keep the desktop |
| 正在修复连接 — Repairing | Wait for checks or restart to finish |
| 服务已停止 — Service stopped | Select **启动服务** (Start service) to reconnect the phone |

If process paths or permissions cannot be verified, the program asks for manual handling. Use `codex-remote.exe --check --no-pause` to inspect installation discovery; it does not validate the full shared connection. See the [startup compatibility fix](docs/Codex更新后启动失败修复.md) for older launch conflicts.

## FAQ

**Double-clicking shows no new window, but the phone still connects.**

The host may still be running in the background. Click the Windows tray icon or open the same EXE again. On a Mac, click the blue double-ring icon in the menu bar and select **显示连接窗口** (Show connection window). Quit the host before replacing it.

**A QR code appears, but the phone cannot connect.**

QR codes use the selected address without a reachability check, including `127.0.0.1`, `localhost`, and IPv6 loopback addresses. On the phone, loopback points to the phone itself. For a direct connection, choose a reachable LAN or VPN address and check the firewall. On macOS, also check whether Codex Remote has permission to access the local network. For forwarding, use the actual public address. See [Phone and remote access](#phone-and-remote-access).

**Settings or the password did not change after saving.**

Check whether a launch argument or environment variable overrides the field, and select **保存并重启服务** (Save and restart service). For manual edits, use `codex-remote.json` in the [configuration directory](#getting-started). `.runtime/access.txt` records the current password; editing it does not change configuration.

**Do I need to scan again after restarting the service?**

Rescan or update the saved password when a random password changes. With an unchanged fixed password, the APP first attempts automatic authentication. If the address changes, credentials are rejected, or the host is unreachable, follow the connection page. See [Desktop controls](#desktop-controls) for the difference between restarting the host service and Codex App.

**Why does the address not open a web page?**

APP APIs are enabled by default. Enable **网页访问** (Web access) in [connection settings](#edit-connection-settings), then save and restart the service. Enable **启动时打开网页** as well to open the local page automatically. The equivalent options are `--web` and `--open`.

**Why does Codex launched directly not share its connection?**

Codex Remote prepares the shared connection. Start or repair it through this program. If an existing independent desktop must restart, Codex Remote explains the impact and waits for confirmation.

## Phone and remote access

For tunnels, port forwarding, or an HTTPS reverse proxy, click **自定义地址 (Custom address)** next to the copy button. Enter the complete external address, such as `http://203.0.113.8:18080` or `https://remote.example.com:8443`, then click **保存并使用 (Save and use)** on Windows or **保存 (Save)** on macOS. The QR code and copied link update immediately with the current access token; no service restart is needed. Local addresses remain available in the dropdown.

The host saves the root address in `.runtime/connection-address.json` under the [configuration directory](#getting-started) and selects it on the next launch. This file does not store tokens. Existing query strings and fragments are removed, and each service restart rebuilds the link with the new token. The app and web client require the service root `/`; configure reverse proxies at the domain root rather than a subpath such as `/codex/`.

The default listener is `0.0.0.0:3210`. The address selector under Connect your phone offers local, LAN, VPN, and virtual-adapter candidates; selecting one updates the QR code and copied link. These candidates do not guarantee reachability, which depends on routing, the host firewall, and the VPN.

For local-only access, listen on `127.0.0.1`; a direct phone connection needs a reachable interface address. Public addresses must follow your forwarding configuration. The program does not configure firewalls, VPNs, or tunnels. TCP tools such as FRP can forward to `127.0.0.1:3210`; allow the corresponding ports.

The access password authenticates requests; HTTP itself is not encrypted. Use HTTPS or an encrypted VPN across public networks. TCP forwarding alone does not enable HTTPS. See [Advanced configuration](#advanced-configuration) for certificates. Do not share QR codes or links containing access passwords.

### Public access example: Nginx + FRP

To reach your Windows host using mobile data or another external network, use the following setup. You need a public server, a domain pointing to it, and a Codex App host that stays running. Nginx and `frps` run on the same public server; `frpc`, Codex Remote, and Codex App run on the same Windows host.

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

**Web access:** This example targets the Android APP. The backend currently does not read `X-Forwarded-Proto`; with HTTPS terminated at Nginx, browser requests carrying an HTTPS `Origin` may return `403`. Web access needs trusted reverse-proxy support, or HTTPS on the backend itself with FRP forwarding the encrypted traffic. Do not remove origin checks to bypass this validation.

<a id="configuration"></a>

## Advanced configuration

Use the [desktop settings form](#edit-connection-settings) for everyday changes. File, command-line, environment, and HTTPS references follow.

<details>
<summary>Expand configuration file, command-line, environment, and HTTPS reference</summary>

### Startup configuration file

Copy [codex-remote.json.example](codex-remote.json.example) to `codex-remote.json` in the [configuration directory](#getting-started). Replace the example password before starting the host.

```json
{
  "host": "0.0.0.0",
  "port": 3210,
  "password": "replace-with-your-own-password-at-least-12-characters",
  "web": false,
  "open": false,
  "pause": true,
  "check": false,
  "help": false
}
```

Use UTF-8 encoding. Every field is optional, and older files containing only `password` remain compatible. When started through `cargo run`, the program reads the file from the project root. Use an integer for the port and JSON `true` / `false` for switches; do not quote them or use `null`. Misspelled fields and incorrect types produce explicit errors.

The [example configuration](codex-remote.json.example) includes a `field_desc` string for each option. For example, `port_desc` describes its purpose, type, range, and default. You can edit or remove these description fields; the program ignores them. Keeping a description without its associated option does not change configuration precedence or defaults.

| Field | Option / behavior | Default |
| --- | --- | --- |
| `host` | `--host`, listen address | `"0.0.0.0"` |
| `port` | `--port`, range 1–65535 | `3210` |
| `password` | `--password`, fixed access password | Randomly generated at each startup |
| `web` | `true` enables `--web`; `false` disables the web interface | `false` |
| `open` | `true` corresponds to `--open`; `false` to `--no-open` | `false` |
| `pause` | Wait for Enter on exit in terminal mode. Use `--no-pause` to disable this | Windows `true`, macOS `false` |
| `check` | `true` corresponds to `--check`, checking the installation and then exiting | `false` |
| `help` | `true` corresponds to `--help` / `-h`, showing help and then exiting | `false` |

Setting `open: true` while omitting `web` also enables the web interface. If you explicitly set `web: false`, keep `open: false` as well. Use `check` and `help` for temporary troubleshooting; leave them `false` for normal use. An explicit `--help` always works, even if the configuration file is invalid.

Fixed passwords must contain 12–512 UTF-16 code units. Spaces and special characters are preserved. Set passwords beginning with `--` through the configuration file or environment variable.

Precedence: **command line > environment variables > `codex-remote.json` > defaults**. `HOST`, `PORT`, and `CODEX_REMOTE_PASSWORD` override the corresponding file values; command-line options override them in turn. An existing configuration file must have valid fields and types even when a higher-priority option is used. Restart the host service after changing configuration.

### Command-line options

In Terminal on a Mac, use `--check` to inspect the detected installation without launching the desktop app. This checks only the installation paths. To run the host in the terminal, quit the graphical host and use the second command.

```bash
"/Applications/Codex Remote.app/Contents/MacOS/codex-remote" --check
"/Applications/Codex Remote.app/Contents/MacOS/codex-remote" --console --host 0.0.0.0 --port 3210
```

On Windows, run the following in Command Prompt from the program directory.

```cmd
codex-remote.exe --host 0.0.0.0 --port 3210 --no-open
```

| Option | Purpose / default behavior |
| --- | --- |
| `--console` | Use terminal mode instead of the default desktop window |
| `--tray` | Start in the Windows system tray or Mac menu bar |
| `--host <address>` | Listen address; overrides `HOST`; defaults to `0.0.0.0` (all IPv4 interfaces) |
| `--port <port>` | Listen port; overrides `PORT`; defaults to `3210`, range 1–65535 |
| `--password <password>` | Fixed access password |
| `--web` | Enable web pages and static assets; disabled by default; APP APIs remain available |
| `--no-web` | Disable the web interface and automatic browser opening, restoring the default APP-only mode |
| `--open` | Enable the web interface and open a browser automatically |
| `--no-open` | Do not open a browser automatically (default); does not disable an explicitly enabled web interface |
| `--no-pause` | Do not wait for Enter on exit; useful for terminal or script launches |
| `--check` | Check the Codex App installation only, without starting the desktop or web interface |
| `--help` / `-h` | Show help and exit |

### Environment variables

| Variable | Purpose / default |
| --- | --- |
| `HOST` | Overrides the listen address in the configuration file; defaults to `0.0.0.0` (all IPv4 interfaces) |
| `PORT` | Overrides the port in the configuration file; defaults to `3210`, range 1–65535 |
| `CODEX_REMOTE_PASSWORD` | Fixed access password; otherwise uses the configuration file or generates one |
| `CODEX_REMOTE_DESKTOP_EXE` | Absolute path to the desktop EXE on Windows, or to the `.app` bundle or its main executable under `Contents/MacOS/` on macOS. Defaults to automatic discovery |
| `TLS_CERT` | Path to a PEM certificate for HTTPS; must be set together with `TLS_KEY`; HTTP is the default |
| `TLS_KEY` | Path to the HTTPS PEM private key |
| `CODEX_REMOTE_RUNTIME_DIR` | Runtime data directory. Defaults to `.runtime` under the [configuration directory](#getting-started), or in the project root with `cargo run` |

See [.env.example](.env.example) for all variable examples. **The program does not load `.env` files automatically.** Set variables in the launch terminal or Windows environment settings. On a Mac, launch the app from the same shell to inherit its environment. For launches from Finder, use connection settings or the configuration file.

`codex-remote.json` and `.runtime/` contain passwords, connection tokens, and runtime records. They are covered by `.gitignore`; do not share or commit them. `.runtime/access.txt` records the current password only; editing it does not change the login password.

### HTTPS

Set both `TLS_CERT` and `TLS_KEY`. The certificate must match the address and be trusted by the accessing device. For example, in Windows Command Prompt:

```cmd
set "TLS_CERT=C:\certs\server.crt"
set "TLS_KEY=C:\certs\server.key"
codex-remote.exe --host 192.168.1.100 --port 3210
```

Use `https://` after enabling it. The program does not issue certificates automatically.

</details>

## Limitations

- Opening a conversation in the APP or web client automatically tries to resume it. You can send messages once the shared instance confirms it has loaded the conversation. Browsing the list does not resume unloaded conversations. If another Codex instance holds the conversation, you can still read it. Refresh after the other instance releases it. If recovery fails, open the conversation in the shared Codex desktop and refresh.
- Unsupported tools and MCP forms must be handled in the Codex desktop. The web interface does not expose every desktop capability.
- Both the web client and Android APP support attaching images and files, sending attachment-only messages, previews, and downloads, with image thumbnails and file cards in a horizontal strip. Each message supports up to 8 attachments, with no hard per-file upload or download size limit. Files over 20 MiB trigger a notice, and downloading them requires additional confirmation. Automatic image previews have a 20 MiB budget; UTF-8 text previews are limited to 1 MiB. Download other formats and open them with an appropriate application. In the web client, files that have not yet been uploaded must be selected again after a page refresh. Host uploads are cached in `.runtime/uploads`; keep that directory with the runtime data because conversation history depends on it.
- File previews read the host's current files. Deleted temporary files, expired links, and attachments containing only a cloud file ID cannot be recovered.
- The project targets personal use, with no multi-user isolation or automation management. Available models and reasoning efforts come from the host. Anyone with login access can use the task and file capabilities exposed by the shared connection.
- Windows native windows and Flutter layouts have automated verification. On macOS, tests on Apple silicon cover an [isolated desktop connection](verification/macos-desktop-readonly.json) and the [shared backend, login, and attachment reads](verification/macos-shared-readonly.json). Intel hardware remains untested. Both architectures require a compatible Codex App.
- Physical-device keyboards, long-running sessions, and compatibility after desktop updates still need ongoing verification.

## Building from source

GitHub Actions packages the Windows EXE, universal macOS ZIP, and signed Android APK. Push to `main` or trigger a workflow manually to download artifacts from Actions. Pushing a version tag beginning with `v` publishes a Release automatically. See [GitHub build automation](docs/GitHub自动打包.md) for configuration and signing instructions.

The root `VERSION` file manages versions across all components. With Python 3.11+, run `python scripts/version.py <new-version>` (replace the placeholder with the intended version) to update the host, Android APP, web client, and lockfiles while maintaining Android's internal build number. Run `python scripts/version.py --check` before a release.

### macOS

Install Xcode Command Line Tools and Rust 1.89+ with rustup. The repository includes built web assets in `public/`. If you changed `web/`, first run the three npm commands in the Windows section to update those assets. Then run these commands from the project root.

```bash
rustup target add aarch64-apple-darwin x86_64-apple-darwin
cargo test --all-targets --locked
bash scripts/package-macos.sh
```

The outputs are `dist/Codex Remote.app` and `dist/codex-remote-macos-universal.zip`. For local development, run `cargo run --locked -- --check` to inspect the desktop installation and `cargo run --locked` to open the host window. Development builds read configuration from the project root. The packaged app and standalone Mac executable share `~/Library/Application Support/Codex Remote/`.

### Windows

Prepare these tools on Windows:

- Rust 1.89+ with the MSVC toolchain, Visual Studio Build Tools with C++ build tools, and the Windows SDK.
- Node.js and npm for web builds and tests. The locked Vite/Vitest versions support Node.js 22.x (22.12+), 24.x, or 26+.

Run these commands in order from the project root:

```cmd
npm --prefix web ci
npm --prefix web test
npm --prefix web run build
cargo test --locked
cargo build --release --locked
copy /Y target\release\codex-remote.exe codex-remote.exe
```

Then double-click `codex-remote.exe` in the project root. Build tools are not needed on the phone or other devices accessing the service.

### Project layout

| Directory | Contents |
| --- | --- |
| `src/` | Rust host, shared adapter, HTTP APIs, authentication, and Win32 and AppKit interfaces |
| `APP/` | Flutter Android client, build instructions, and protocol tests |
| `web/` | React + TypeScript web source, components, and tests |
| `public/` | Built web assets embedded by Rust; do not edit directly |
| `tests/`, `examples/` | Integration tests and shared backend/desktop verification |
| `verification/windows-gui/` | Windows launch, single-instance restore, and tray verification tools |
| `docs/` | Flows, implementation notes, and verification records |

See the [web workbench](web/README.md) for frontend development and test fixtures, the [Android guide](APP/README.md) for APK builds and signing, and [GUI verification tools](verification/windows-gui/README.md) for Windows checks.

## Feedback and contributing

When reporting an issue, include your Windows or macOS version, Codex App version, build version or commit, reproduction steps, and expected behavior. Remove access passwords, URL tokens, connection tokens, conversation content, and private file paths from logs and screenshots.

For code changes, describe behavior changes and run relevant checks. Web changes need type checking, production builds, and phone layout verification. Desktop GUI changes need launch, tray or menu bar, and window-restore checks. Acceptance records document tested and unverified boundaries.

## Related documentation

The linked guides are currently in Chinese.

- [Android client](APP/README.md): scanning, hosts, Plan, quotas, attachments, and APK builds.
- [Updating the EXE while keeping Codex running](docs/EXE更新不退出Codex.md): upgrade steps, adapter caches, and compatibility fingerprints.
- [System flow](docs/整体流程图.md): GUI startup, processes, shared connections, and data ownership.
- [Windows GUI verification](verification/windows-gui/README.md): launch, single-instance restore, and tray tools.
- [Acceptance record](docs/首版验收记录.md): automated checks, integration checks, and uncovered cases.
- [GitHub build automation](docs/GitHub自动打包.md): Windows EXE, universal macOS package, signed APK, and release configuration.
- [Open-source integration references](docs/开源接入参考.md): design sources and pinned commits.
- [Web workbench](web/README.md): frontend development and page verification.

## License

This project is licensed under the [MIT License](LICENSE). Third-party components and assets retain their respective licenses and copyright notices. See [Third-party notices](APP/THIRD_PARTY_NOTICES.md) for UI design sources and corresponding license text.
