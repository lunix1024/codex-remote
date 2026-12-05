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
  <a href="#getting-started">Getting started</a> · <a href="#features">Features</a> · <a href="APP/README.md">Android client</a> · <a href="#building-from-source">Build from source</a> · <a href="#faq">FAQ</a>
</p>

<p align="center">
  <sub>An unofficial, community-developed tool for personal use, with no affiliation with OpenAI. Currently supports Android clients and Windows hosts.</sub>
</p>

<br>

<h3 align="center">Pick up your desktop conversation on your phone</h3>

<p align="center">Read replies and code, then add your next instruction. Commands, tool calls, and file changes are grouped into expandable execution details.</p>

<p align="center">
  <img src="docs/assets/screenshots/conversation.png" width="32%" alt="Android conversation with Markdown replies, code blocks, and collapsed execution details">
  &ensp;
  <img src="docs/assets/screenshots/conversation-dark.png" width="32%" alt="The same conversation in system dark mode">
</p>

<br>

<h3 align="center">Switch projects, conversations, and hosts</h3>

<p align="center">Filter by project, search history, and check task status. Save connection details for multiple hosts and connect to one at a time.</p>

<p align="center">
  <img src="docs/assets/screenshots/threads.png" width="32%" alt="Conversation drawer with project filtering, search, task status, and host management">
  &ensp;
  <img src="docs/assets/screenshots/hosts.png" width="32%" alt="Host management with the current host, add host, and sign out controls">
</p>

<br>

<h3 align="center">Choose models and handle approvals in the conversation</h3>

<p align="center">Choose a model, reasoning effort, and review mode for the task. Handle supported command approvals, file changes, and follow-up questions from your phone.</p>

<p align="center">
  <img src="docs/assets/screenshots/settings.png" width="32%" alt="Conversation settings for model, reasoning effort, and review mode">
  &ensp;
  <img src="docs/assets/screenshots/approval.png" width="32%" alt="Command approval with operation details and allow once, decline, and cancel options">
</p>

<br>

<h3 align="center">See attachments and check conversation details</h3>

<p align="center">Send images and files, view thumbnails, and open previews or originals. Tap the conversation title to check its full name, project, working directory, and status.</p>

<p align="center">
  <img src="docs/assets/screenshots/attachments.png" width="32%" alt="Image attachments and file cards in a conversation">
  &ensp;
  <img src="docs/assets/screenshots/thread-details.png" width="32%" alt="Conversation details showing the full name, project, working directory, and status">
</p>

<p align="center">
  <sub>Actual APP screenshots captured in the Android Studio emulator using isolated demo data. The interface shown is in Chinese; model names, tasks, and approvals are examples. <a href="docs/assets/screenshots/README.md">Screenshot notes (Chinese)</a></sub>
</p>

<br>

## What you can do

Codex Remote connects the Android APP and the desktop Codex App to the same backend, so you can continue the same conversation on either device. The host program is written in Rust; everyday use does not require Node.js or a separate Codex CLI installation. Enable the embedded web interface with `--web` when you need browser access.

<a id="features"></a>

| Scenario | Features |
| --- | --- |
| Continue desktop work | Browse projects, history, and archived conversations; filter by project, search, open existing conversations, or create one with or without a project |
| Follow task progress | Stream replies and tool activity, add instructions during execution, or stop a task; expand grouped tool activity for details |
| Check conversation status | Distinguish running, completed, awaiting approval, and awaiting input states; unread completion results are stored locally per host and conversation |
| Adjust conversation preferences | Select a model, reasoning effort, and review mode when creating or editing a conversation; see the values saved by the host, with changes during execution taking effect next turn |
| Confirm actions on your phone | Handle supported command, file, and permission approvals, plus single-choice, multiple-choice, free-text, and private answers |
| Send and view attachments | Up to 8 attachments per message; image thumbnails, file cards, UTF-8 text previews, and original downloads through Android's system save dialog |
| Manage multiple hosts | Add, edit, delete, and switch hosts; connection details use system secure storage, and startup restores the last successfully used host |
| Use different screens | Follow system light or dark mode; drawer navigation on phones and two columns on wide screens; tap a title to view conversation details |

This project relies on Codex App's experimental app-server capabilities and may need adjustments after desktop updates. See [Limitations](#limitations) for supported behavior and the [acceptance record](docs/首版验收记录.md) for verification coverage.

## Getting started

### Get the packages

Download published Windows EXE and Android APK packages from [GitHub Releases](https://github.com/lunix1024/codex-remote/releases). You can also download build artifacts from [GitHub Actions](https://github.com/lunix1024/codex-remote/actions) or [build from source](#building-from-source). Using the same version for the host and APP is recommended.

The Android client requires **Android 7.0 (API 24) or later**. Installing the APK alone cannot run tasks: you also need a Windows computer with Codex App installed and signed in.

### Requirements

- A Windows host with Codex App installed and signed in.
- A built copy of `codex-remote.exe`. The source repository does not include this binary; follow [Building from source](#building-from-source) if needed.
- A writable program directory for configuration and `.runtime` data.

### Start and connect

1. Finish or stop any existing tasks before the first setup.
2. Double-click `codex-remote.exe` to open the graphical host console and start the service, without a command window. It starts a shared desktop connection or reuses one previously started by this project. By default, it serves only the APP. Connection preparation, faults, and recovery appear in the top status card without a startup restart dialog. When a Codex restart is required, select “一键修复” and confirm within the card.
3. The default listener uses all IPv4 interfaces on port `3210`. Choose a reachable LAN or VPN address under **连接手机** and scan its QR code using **扫码连接** on the APP connection page or **扫码添加** beside the **主机管理** title. Click the desktop QR code to enlarge it. The APP remembers successful connections; switching from another connected host requires confirmation. You can also paste a complete login link into **主机地址**, or find the access password in `.runtime/access.txt` for manual login. The root URL does not serve a web page by default. Use `--web` to enable it, or `--open` to also open a browser.

Without a fixed password, each startup generates a new one and invalidates old login links. Use the configuration file below to keep a fixed password. Do not share links containing login tokens.

The graphical console shares the phone app’s mist blue gradient theme, with connection status and phone access under “连接” and preferences on a separate page. Status and errors appear where they are relevant, without a separate activity log page. Buttons combine consistent Lucide vector icons with text. Select an accessible LAN or VPN address and use “复制连接链接” to copy the complete login link to the phone. Minimizing or closing the window keeps the service in the system tray. Click the tray icon to restore it, or right-click to start, stop, or exit. Enable “开机启动” under “偏好设置” to start minimized to the tray when the current Windows user signs in, without administrator rights. Keep the EXE at a stable path and re-enable the option after moving it. Login startup reads the configuration beside the EXE and does not save temporary command-line arguments or passwords.

Use “停止服务” or “退出程序” to stop the service; the desktop and running tasks continue. Open “偏好设置 → 编辑连接配置” to edit the listen address, port, fixed password, web access, and automatic browser opening as individual controls. Select “保存并重启服务” to save and apply them in one step. Use `codex-remote.exe --console` for terminal mode, where `Ctrl+C` stops the service. Start future sessions through this program as well: launching Codex App independently from the Start menu does not automatically share its connection. Restarting the host service requires logging in again, even with a fixed password.

Confirming a Codex App restart closes existing windows and interrupts running tasks. The program first attempts a normal shutdown. If the desktop has not exited after 8 seconds, it terminates desktop processes whose installation paths have been verified, reopens the APP, and checks the shared connection. It retries only once. The GUI explains the impact and offers “确认重启” or “取消” within the status card. Non-interactive startup, `--check`, and the internal attach entry point never restart the desktop automatically. Connection QR codes follow the selected address, including `127.0.0.1`, `localhost`, and IPv6 loopback addresses, without a reachability check.

If Codex fails during startup after an update with “本次桌面已有启动记录”, use the fixed EXE. When switching, exit the old host service and Codex once before running the new EXE to clear the routing override inherited by the old processes. The fix preserves Codex's native cloud routing so its durable backend no longer competes with the local shared connection for the adapter lock. This issue does not require signing in to Codex again. See the [startup compatibility fix record](docs/Codex更新后启动失败修复.md) for the cause and validation scope.

## Configuration

The GUI form shows effective settings and masks the password, with an option to reveal it temporarily. Persistent top navigation provides two primary pages, “连接” and “偏好设置”, without back buttons. The connection configuration editor has “返回偏好设置”; `Esc` or `Alt+Left` also returns to preferences, preserving unsaved input and masking the password again. When the address dropdown is open, `Esc` closes it first. Leave the password blank for a new random one on each startup. Validation errors focus the relevant control without clearing your input. Address checks and saving happen before the current service is stopped. Settings overridden by launch arguments or environment variables are read-only. Saving preserves other settings and description fields; if another program edits the file, select “重新加载” before editing again.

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
| `--console` | Use terminal mode instead of the default graphical host console |
| `--tray` | Start the graphical console in the system tray; used for login startup |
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

## Phone and remote access

By default, the program listens on `0.0.0.0` and accepts connections from any source IP, with an access password still required. The startup window lists complete login links for the listening IPv4 interfaces, including loopback, LAN, VPN, and virtual adapters. When the phone and host share a LAN or can reach each other over a VPN, choose a reachable address. Pasting a complete login link into the APP separates the host address and Token automatically.

Double-click the EXE or run the following to listen on all IPv4 interfaces:

```cmd
codex-remote.exe --host 0.0.0.0 --port 3210
```

Allow the relevant port through Windows Firewall. Listed interfaces are not a guarantee of reachability: routing, firewall rules, and VPN configuration still apply. For public port forwarding, use the address configured by your forwarding setup; the program cannot infer it from local interfaces. An explicit `--host` or `HOST` restricts listening and listed links to that address. Use `127.0.0.1` for local access only.

The program does not configure firewalls, VPNs, or public tunnels automatically. With a TCP forwarding tool such as FRP, forward traffic to local `127.0.0.1:3210`. The public server must allow both the forwarding client connection port and the mapped port.

The access password authenticates login; HTTP traffic itself is unencrypted. Use HTTPS or an encrypted VPN for access over the public internet. Forwarding a TCP port does not turn the browser connection into HTTPS. The program can load an existing PEM certificate and private key, for example from Windows Command Prompt:

```cmd
set "TLS_CERT=C:\certs\server.crt"
set "TLS_KEY=C:\certs\server.key"
codex-remote.exe --host 192.168.1.100 --port 3210
```

Set both variables. The certificate must match the address you use and be trusted by the browser. Connect using `https://` after enabling TLS.

## Limitations

- Being able to view history does not mean a conversation can be controlled. If it has not been loaded, first open it in the shared Codex desktop, or create a new conversation from the APP or web interface. Conversations held by other independent instances are read-only.
- Unsupported tools and MCP forms must be handled in the Codex desktop. The web interface does not expose every desktop capability.
- Both the web client and Android APP support attaching images and files, sending attachment-only messages, previews, and downloads, with image thumbnails and file cards in a horizontal strip. Each message supports up to 8 attachments, with no hard per-file upload or download size limit. Files over 20 MiB trigger a notice, and downloading them requires additional confirmation. Automatic image previews have a 20 MiB budget; UTF-8 text previews are limited to 1 MiB. Download other formats and open them with an appropriate application. In the web client, files that have not yet been uploaded must be selected again after a page refresh. Host uploads are cached in `.runtime/uploads`; keep that directory with the runtime data because conversation history depends on it.
- File previews read the host's current files. Deleted temporary files, expired links, and attachments containing only a cloud file ID cannot be recovered.
- The project targets personal use, with no multi-user isolation or automation management. Available models and reasoning efforts come from the host. Anyone with login access can use the task and file capabilities exposed by the shared connection.
- Phone layouts have been checked in simulated browser viewports. Physical-device keyboards, long-running sessions, and compatibility after desktop updates still need ongoing verification.

## Building from source

GitHub Actions can package both the EXE and a formally signed APK. Push to `main` or trigger a workflow manually to download artifacts from Actions; pushing a version tag beginning with `v` publishes a Release automatically. See [GitHub build automation](docs/GitHub自动打包.md) for configuration and signing instructions.

The root `VERSION` file manages versions across all components. With Python 3.11+, run `python scripts/version.py 0.3.1` to update the EXE, Android APP, web client, and lockfiles while maintaining Android's internal build number. Run `python scripts/version.py --check` before a release.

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

To update an existing deployment, use “退出程序” in the window or tray menu, replace `codex-remote.exe`, then launch the new EXE. Matching adapter compatibility fingerprints reuse the connection immediately. Healthy older adapters also keep working; the top card offers “更新连接” as an optional action, with confirmation inside the card. Terminal mode still accepts `y` to confirm. Restarting interrupts active tasks; cancelling keeps the current connection. The phone must log in to the host service again.

The desktop adapter runs from a separate copy in `.runtime/desktop-adapters/`, addressed by the executable's contents, so it no longer locks the main EXE. Identical builds reuse the cache; updates preserve copies still in use. Compatibility fingerprints cover adapter sources, shared foundations, and dependencies; UI, host API, or release-version changes alone do not trigger an update prompt. Legacy records without a fingerprint also offer an optional update. Non-interactive startup keeps using a healthy existing connection. Keep `.runtime/` while the desktop is running. Adapter changes take effect after the confirmed restart or the next normal Codex restart. Switching from early versions that still lock the main EXE requires exiting the old host service and Codex once. After changing the web client, build the web assets first, then rebuild the Rust program to embed the new pages in the EXE.

| Directory | Contents |
| --- | --- |
| `src/` | Rust startup, desktop adapter, web gateway, and authentication |
| `web/` | React + TypeScript source, components, and tests |
| `APP/` | Flutter Android client, build instructions, and protocol tests |
| `public/` | Built frontend assets embedded by Rust; do not edit directly |
| `tests/` | HTTP and other integration tests |
| `examples/` | Shared backend and desktop connection verification programs |
| `docs/` | Implementation flows, design references, and acceptance records |

The web client uses shadcn/ui (Radix) and Tailwind CSS. Fonts and components are bundled with the application, without third-party CDN dependencies. See the [web workbench](web/README.md) for frontend development, proxy configuration, and browser test fixtures that do not connect to real Codex sessions.

## FAQ

**The program says Codex App needs to reconnect**

The top card shows the fault and “一键修复”. Select it to recheck the connection. If a desktop restart is needed, the card explains the impact; select “确认重启” when tasks can be interrupted, or “取消” to keep the desktop. Listener configuration errors also have a direct “连接设置” action. Terminal mode still accepts `y`, while Enter or `n` preserves the desktop. If process paths or permissions cannot be verified, the program asks for manual action instead of terminating applications by process name.

**The host address is unavailable**

Check whether another host service is using the port and whether the address passed to `--host` belongs to this computer. Stop the old service or choose a different port with `--port`.

**The password did not change after editing the configuration**

Make sure you edited `codex-remote.json` beside the EXE, rather than `.runtime/access.txt`. Check for command-line options or `CODEX_REMOTE_PASSWORD` overriding the file, then restart the host service.

**Local access works, but the phone or public address cannot connect**

Check the listen address, host firewall, VPN or forwarding route, and cloud server inbound rules. The default listens on all IPv4 interfaces. If an older startup option or `HOST` still specifies `127.0.0.1`, remove that override or change it to `0.0.0.0`. TCP forwarding can still target local `127.0.0.1:3210`.

**The connection broke after a desktop update**

Run `codex-remote.exe --check --no-pause` to inspect installation discovery. This does not verify the full shared connection. For further investigation, record the Codex App version, startup error, and steps to reproduce.

## Feedback and contributing

When reporting an issue, include your Windows version, Codex App version, build version or commit, reproduction steps, and expected behavior. Remove access passwords, URL tokens, connection tokens, conversation content, and private file paths from logs and screenshots.

For code changes, describe the behavior change and run relevant tests. Frontend changes should pass type checking and production builds, with phone layouts verified. The documents below describe shared-backend testing and known coverage limits.

## Related documentation

The linked guides are currently in Chinese.

- [System flow](docs/整体流程图.md): startup, processes, and shared connection structure.
- [Acceptance record](docs/首版验收记录.md): automated regression checks, integration checks, and uncovered cases.
- [Open-source integration references](docs/开源接入参考.md): connection design references and pinned commits.
- [Web workbench](web/README.md): frontend development and page verification.

## License

This project is licensed under the [MIT License](LICENSE). Third-party components and assets retain their respective licenses and copyright notices. See [Third-party notices](APP/THIRD_PARTY_NOTICES.md) for UI design sources and the corresponding license text.
