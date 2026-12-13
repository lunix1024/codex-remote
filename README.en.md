<p align="center">
  <a href="README.md">简体中文</a> · <b>English</b>
</p>

<p align="center">
  <img src="assets/brand/icon-preview.png" width="96" height="96" alt="Codex Remote logo">
</p>

<h1 align="center">Codex Remote</h1>

<h3 align="center">Step away from your computer. Keep working.</h3>

<p align="center">
  Continue using Codex App on your Windows computer from your Android phone.<br>
  Read replies, add instructions, and handle approvals in the same conversation.
</p>

<p align="center">
  <img alt="Android 7.0 or later" src="https://img.shields.io/badge/Android-7.0%2B-6485AB?style=flat-square&logo=android&logoColor=white&labelColor=29394D">
  <img alt="Windows host" src="https://img.shields.io/badge/Host-Windows-6485AB?style=flat-square&labelColor=29394D">
  <img alt="Rust and Flutter" src="https://img.shields.io/badge/Rust%20%2B%20Flutter-6485AB?style=flat-square&labelColor=29394D">
  <a href="LICENSE"><img alt="MIT License" src="https://img.shields.io/badge/License-MIT-6485AB?style=flat-square&labelColor=29394D"></a>
</p>

<p align="center">
  <a href="https://github.com/lunix1024/codex-remote/releases">Download</a> · <a href="#getting-started">Get started</a> · <a href="#desktop-controls">Desktop controls</a> · <a href="#features">Features</a> · <a href="#faq">FAQ</a>
</p>

<p align="center">
  <sub>An unofficial, community-developed tool for personal use, with no affiliation with OpenAI. Currently supports Android clients and Windows hosts.</sub>
</p>

<h3 align="center">Manage connections on your computer. Keep working on your phone.</h3>

<p align="center">
  <img src="docs/assets/screenshots/host-connection.png" width="900" alt="Windows desktop: service ready, connection QR code, address selection, and system tray controls">
</p>

<p align="center">Double-click to start, scan to connect, and keep the service running in the system tray.</p>

<p align="center">
  <img src="docs/assets/screenshots/conversation.png" width="32%" alt="Android conversation with replies, code, and expandable execution details">
  &ensp;
  <img src="docs/assets/screenshots/hosts.png" width="32%" alt="Android host management with the current host, Add host, and Scan to add">
</p>

<p align="center">
  <sub>Actual application rendering with isolated demo data. QR codes, hosts, and conversation content are examples; the interface is shown in Chinese. <a href="docs/assets/screenshots/README.md">Screenshot versions and capture notes</a></sub>
</p>

## Getting started

Download the Windows EXE and Android APK from [GitHub Releases](https://github.com/lunix1024/codex-remote/releases), preferably using the same version for both. Development builds are available from [GitHub Actions](https://github.com/lunix1024/codex-remote/actions), or you can [build from source](#building-from-source).

You need a **Windows computer** with Codex App installed and signed in, and a phone running **Android 7.0 (API 24) or later**. Keep the EXE in a stable, writable directory; configuration and `.runtime/` data are stored beside it. Everyday use requires neither Node.js nor a separate Codex CLI installation.

1. **Prepare the computer.** First-time sharing may require reopening Codex App. Finish or stop any running tasks first.
2. **Start the host.** Double-click `codex-remote.exe` and wait for “服务已就绪” (Service ready) on the **连接** (Connection) page. If it shows “连接需要修复” (Connection needs repair), follow the card; see [Connection states](#connection-states).
3. **Choose an address.** Under **连接手机** (Connect your phone), select a LAN or VPN address the phone can reach. For tunnels or port forwarding, use **自定义地址** (Custom address) to enter the external URL. The QR code updates with the address; click it to enlarge.
4. **Scan on the phone.** Install and open the APK, then select **扫码连接** (Scan to connect). To add another host, select **扫码添加** (Scan to add) in host management. Successful connections are remembered and restored on later launches.

Alternatively, select **复制连接链接** (Copy connection link) on the computer and paste it into **主机地址** (Host address) in the APP. It extracts the address and access password. For manual entry, find the current password in `.runtime/access.txt`.

The default listener uses all IPv4 interfaces on port `3210` and serves APP APIs only. Enable **网页访问** (Web access) in [connection settings](#edit-connection-settings) for browser access.

## Desktop controls

The **连接** (Connection) page contains host status, the QR code, and addresses. **偏好设置** (Preferences) provides login startup, connection settings, and Exit.

| Action | Result | Effect on desktop tasks |
| --- | --- | --- |
| Close, minimize, or select **收起到托盘** (Hide to tray) | Hides the window; the host service keeps running | Tasks continue |
| Click the tray icon or open the same EXE again | Restores the existing window | Tasks continue |
| **停止服务** (Stop service) | Disconnects the phone; keeps the desktop window so the service can be started again | Codex App and tasks continue |
| **退出程序** (Exit) | Exits the host program and removes its tray icon | Codex App and tasks continue |
| **保存并重启服务** (Save and restart service) | Saves settings and restarts the host service; the phone disconnects briefly | Codex App and tasks continue |
| **确认重启** (Confirm restart) during repair or update | Closes and reopens Codex App | **May interrupt tasks; confirm when idle** |

### Start at Windows sign-in

Enable **开机启动** in Preferences to launch in the tray when the current user signs in to Windows, without administrator rights. Disable the same switch to cancel. Keep the EXE at a stable path and re-enable the setting after moving it.

Login startup reads configuration beside the EXE; it does not save temporary command-line arguments or passwords from the current launch.

### Edit connection settings

1. Open **偏好设置 → 编辑连接配置** (Preferences → Edit connection settings).
2. Edit the listen address, port, fixed access password, web access, or automatic browser opening.
3. Select **保存并重启服务** (Save and restart service) and wait for the settings to take effect.

Leaving the password blank generates a new one each time the host service starts. Old links expire, so rescan or update the password saved on the phone. If a fixed password has not changed, the APP first tries to authenticate automatically with its saved credentials.

Values overridden by launch arguments or environment variables are read-only. Validation and save failures preserve your input. If another program edits the configuration file, select **重新加载** (Reload) first. See [Advanced configuration](#advanced-configuration) for file and terminal settings.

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
| Manage desktop connections | Desktop GUI, system tray, login startup, settings forms, and service restart; connection recovery appears in the top card |
| Connect a phone | Scan to connect, add, or rescan a host; paste complete links or enter details manually |
| Continue existing work | Browse projects, history, and archived conversations; filter, search, open conversations, or create one with or without a project |
| Follow tasks | Stream replies and tool activity, add instructions during execution, stop tasks, and expand execution details |
| Check conversation status | Running, completed, awaiting approval or input; unread completion markers stored locally per host and conversation |
| Adjust preferences | Models, reasoning efforts, and review modes follow the host's supported options and actual saved values |
| Plan before execution | Single-use Plan mode and structured plan cards; start execution in the same conversation or keep refining |
| Confirm actions | Handle supported command, file, and permission approvals, plus single-choice, multiple-choice, free-text, and private answers |
| Work with attachments | Up to 8 attachments per message, image previews, file cards, text previews, and original downloads |
| Switch hosts | Add, edit, delete, and switch hosts with system secure storage; connect to one host at a time |
| View account limits | Weekly remaining quota, reset time, and account information, depending on what the Codex App backend returns |
| Use different screens | System light/dark modes, a phone drawer, wide-screen columns, and copyable conversation details |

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

1. Select **退出程序** (Exit) in Preferences or the tray context menu. **Closing the window only hides it to the tray; it does not exit the process for EXE replacement.**
2. Replace `codex-remote.exe`, keeping `codex-remote.json` and `.runtime/` beside it.
3. Open the new EXE and wait for the service. The APP authenticates with its saved password if still valid, or you can rescan.

Matching adapter compatibility fingerprints reuse the shared connection. Healthy older adapters also keep working; the top card offers **更新连接** (Update connection) as an optional action. Select it and confirm when idle, since updating restarts Codex App. UI, host API, or version-only changes do not require an adapter update.

Migrating from early versions that still lock the main EXE requires exiting both the old host and Codex once. See [Updating the EXE while keeping Codex running](docs/EXE更新不退出Codex.md) for cache, fingerprint, and migration details.

### Connection states

Connection preparation, errors, and recovery appear at the top of the Connection page, without a restart dialog at startup.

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

The host may still be in the tray. Click its tray icon, open the EXE in the same installation directory again, or use **显示窗口** (Show window) in the tray menu. Use **退出程序** (Exit) before replacing the EXE.

**A QR code appears, but the phone cannot connect.**

QR codes use the selected address without a reachability check, including `127.0.0.1`, `localhost`, and IPv6 loopback addresses. On the phone, loopback points to the phone itself. For a direct connection, choose a reachable LAN or VPN address and check the firewall. For forwarding, use the actual public address; see [Phone and remote access](#phone-and-remote-access).

**Settings or the password did not change after saving.**

Check whether a launch argument or environment variable overrides the field, and select **保存并重启服务** (Save and restart service). For manual edits, use `codex-remote.json` beside the EXE. `.runtime/access.txt` records the current password; editing it does not change configuration.

**Do I need to scan again after restarting the service?**

Rescan or update the saved password when a random password changes. With an unchanged fixed password, the APP first attempts automatic authentication. If the address changes, credentials are rejected, or the host is unreachable, follow the connection page. See [Desktop controls](#desktop-controls) for the difference between restarting the host service and Codex App.

**Why does the address not open a web page?**

APP APIs are enabled by default. Enable **网页访问** (Web access) in Preferences → Edit connection settings, then save and restart the service. Enable **启动时打开网页** as well to open the local page automatically. The equivalent options are `--web` and `--open`.

**Why does Codex launched from the Start menu not share its connection?**

Codex Remote prepares the shared connection. Start or repair it through this program. If an existing independent desktop must restart, the top card explains the impact and waits for confirmation.

## Phone and remote access

For tunnels, port forwarding, or an HTTPS reverse proxy, click **自定义地址 (Custom address)** next to the copy button. Enter the complete external address, such as `http://203.0.113.8:18080` or `https://remote.example.com:8443`, then click **保存并使用 (Save and use)**. The QR code and copied link update immediately with the current access token; no service restart is needed. Local addresses remain available in the dropdown.

The EXE remembers the root address in `.runtime/connection-address.json` beside the executable and selects it on the next launch. This file does not store tokens. Existing query strings and fragments are removed, and each service restart rebuilds the link with the new token. The app and web client require the service root `/`; configure reverse proxies at the domain root rather than a subpath such as `/codex/`.

The default listener is `0.0.0.0:3210`. The address selector under Connect your phone offers local, LAN, VPN, and virtual-adapter candidates; selecting one updates the QR code and copied link. These candidates do not guarantee reachability, which depends on routing, Windows Firewall, and the VPN.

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

Copy [codex-remote.json.example](codex-remote.json.example) to `codex-remote.json` beside `codex-remote.exe`, replace the example password, and double-click the EXE:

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
| `pause` | Wait for Enter on exit in terminal mode; `false` corresponds to `--no-pause` | `true` |
| `check` | `true` corresponds to `--check`, checking the installation and then exiting | `false` |
| `help` | `true` corresponds to `--help` / `-h`, showing help and then exiting | `false` |

Setting `open: true` while omitting `web` also enables the web interface. If you explicitly set `web: false`, keep `open: false` as well. Use `check` and `help` for temporary troubleshooting; leave them `false` for normal use. An explicit `--help` always works, even if the configuration file is invalid.

Fixed passwords must contain 12–512 UTF-16 code units. Spaces and special characters are preserved. Set passwords beginning with `--` through the configuration file or environment variable.

Precedence: **command line > environment variables > `codex-remote.json` > defaults**. `HOST`, `PORT`, and `CODEX_REMOTE_PASSWORD` override the corresponding file values; command-line options override them in turn. An existing configuration file must have valid fields and types even when a higher-priority option is used. Restart the host service after changing configuration.

### Command-line options

Open a terminal in the program directory, for example Windows Command Prompt:

```cmd
codex-remote.exe --host 0.0.0.0 --port 3210 --no-open
```

| Option | Purpose / default behavior |
| --- | --- |
| `--console` | Use terminal mode instead of the default desktop window |
| `--tray` | Start the desktop window in the system tray; used for login startup |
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
| `CODEX_REMOTE_DESKTOP_EXE` | Absolute path to the Codex App desktop executable; otherwise discovered from the current Windows user's installation information |
| `TLS_CERT` | Path to a PEM certificate for HTTPS; must be set together with `TLS_KEY`; HTTP is the default |
| `TLS_KEY` | Path to the HTTPS PEM private key |
| `CODEX_REMOTE_RUNTIME_DIR` | Runtime data directory; defaults to `.runtime` beside the program, or in the project root when using `cargo run` |

See [.env.example](.env.example) for all variable examples. **The program does not load `.env` files automatically.** Set variables in the launch terminal or Windows environment settings.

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
- Windows native windows and Flutter layouts have automated verification. Physical-device keyboards, long-running sessions, and compatibility after desktop updates still need ongoing verification.

## Building from source

GitHub Actions can package both the EXE and a formally signed APK. Push to `main` or trigger a workflow manually to download artifacts from Actions; pushing a version tag beginning with `v` publishes a Release automatically. See [GitHub build automation](docs/GitHub自动打包.md) for configuration and signing instructions.

The root `VERSION` file manages versions across all components. With Python 3.11+, run `python scripts/version.py <new-version>` (replace the placeholder with the intended version) to update the EXE, Android APP, web client, and lockfiles while maintaining Android's internal build number. Run `python scripts/version.py --check` before a release.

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

After changing the web client, build its assets before rebuilding Rust to embed the new pages in the EXE.

| Directory | Contents |
| --- | --- |
| `src/` | Rust desktop UI, startup, shared adapter, HTTP APIs, and authentication |
| `APP/` | Flutter Android client, build instructions, and protocol tests |
| `web/` | React + TypeScript web source, components, and tests |
| `public/` | Built web assets embedded by Rust; do not edit directly |
| `tests/`, `examples/` | Integration tests and shared backend/desktop verification |
| `verification/windows-gui/` | Windows launch, single-instance restore, and tray verification tools |
| `docs/` | Flows, implementation notes, and verification records |

See the [web workbench](web/README.md) for frontend development and test fixtures, the [Android guide](APP/README.md) for APK builds and signing, and [GUI verification tools](verification/windows-gui/README.md) for Windows checks.

## Feedback and contributing

When reporting an issue, include your Windows version, Codex App version, build version or commit, reproduction steps, and expected behavior. Remove access passwords, URL tokens, connection tokens, conversation content, and private file paths from logs and screenshots.

For code changes, describe behavior changes and run relevant checks. Web changes need type checking, production builds, and phone layout verification. Windows GUI changes need launch, tray, and window-restore checks. Acceptance records document tested and unverified boundaries.

## Related documentation

The linked guides are currently in Chinese.

- [Android client](APP/README.md): scanning, hosts, Plan, quotas, attachments, and APK builds.
- [Updating the EXE while keeping Codex running](docs/EXE更新不退出Codex.md): upgrade steps, adapter caches, and compatibility fingerprints.
- [System flow](docs/整体流程图.md): GUI startup, processes, shared connections, and data ownership.
- [Windows GUI verification](verification/windows-gui/README.md): launch, single-instance restore, and tray tools.
- [Acceptance record](docs/首版验收记录.md): automated checks, integration checks, and uncovered cases.
- [GitHub build automation](docs/GitHub自动打包.md): EXE, signed APK, and release configuration.
- [Open-source integration references](docs/开源接入参考.md): design sources and pinned commits.
- [Web workbench](web/README.md): frontend development and page verification.

## License

This project is licensed under the [MIT License](LICENSE). Third-party components and assets retain their respective licenses and copyright notices. See [Third-party notices](APP/THIRD_PARTY_NOTICES.md) for UI design sources and corresponding license text.
