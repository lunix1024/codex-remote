<p align="center">
  <b>简体中文</b> · <a href="README.en.md">English</a>
</p>

<p align="center">
  <img src="assets/brand/icon-preview.png" width="96" height="96" alt="Codex Remote 标识">
</p>

<h1 align="center">Codex Remote</h1>

<h3 align="center">离开电脑，工作继续</h3>

<p align="center">
  在安卓手机上接着用 Windows 电脑里的 Codex App。<br>
  同一个会话，查看回复、追加要求、处理审批，随时接回手里的工作。
</p>

<p align="center">
  <img alt="Android 7.0 及以上" src="https://img.shields.io/badge/Android-7.0%2B-6485AB?style=flat-square&logo=android&logoColor=white&labelColor=29394D">
  <img alt="Windows 主机" src="https://img.shields.io/badge/Host-Windows-6485AB?style=flat-square&labelColor=29394D">
  <img alt="Rust 与 Flutter" src="https://img.shields.io/badge/Rust%20%2B%20Flutter-6485AB?style=flat-square&labelColor=29394D">
  <a href="LICENSE"><img alt="许可证 MIT" src="https://img.shields.io/badge/License-MIT-6485AB?style=flat-square&labelColor=29394D"></a>
</p>

<p align="center">
  <a href="#开始使用">开始使用</a> · <a href="#功能一览">功能一览</a> · <a href="APP/README.md">安卓客户端</a> · <a href="#源码构建">源码构建</a> · <a href="#常见问题">常见问题</a>
</p>

<p align="center">
  <sub>社区开发的非官方个人工具，与 OpenAI 无隶属关系。当前支持 Android 客户端与 Windows 主机。</sub>
</p>

<br>

<h3 align="center">电脑上的任务，手机接着聊</h3>

<p align="center">查看回复、阅读代码，继续追加要求。命令、工具调用和文件修改收进可展开的「执行过程」。</p>

<p align="center">
  <img src="docs/assets/screenshots/conversation.png" width="32%" alt="安卓聊天界面：Markdown 回复、代码块与折叠的执行过程">
  &ensp;
  <img src="docs/assets/screenshots/conversation-dark.png" width="32%" alt="同一会话的系统深色模式">
</p>

<br>

<h3 align="center">项目、会话和主机，随手切换</h3>

<p align="center">按项目筛选、搜索历史、查看任务状态。保存多台主机的连接信息，一次连接一台，切换后继续工作。</p>

<p align="center">
  <img src="docs/assets/screenshots/threads.png" width="32%" alt="会话侧栏：项目筛选、搜索、会话状态与主机入口">
  &ensp;
  <img src="docs/assets/screenshots/hosts.png" width="32%" alt="主机管理：当前主机、添加主机与退出登录">
</p>

<br>

<h3 align="center">模型和审批，都在当前对话里</h3>

<p align="center">按任务选择模型、思考强度与审核模式。遇到需要确认的命令、文件修改或补充问题，直接在手机处理。</p>

<p align="center">
  <img src="docs/assets/screenshots/settings.png" width="32%" alt="会话设置：模型、思考强度与审核模式">
  &ensp;
  <img src="docs/assets/screenshots/approval.png" width="32%" alt="命令审批：查看操作说明并选择本次允许、拒绝或取消">
</p>

<br>

<h3 align="center">附件看得清，会话信息随时查</h3>

<p align="center">发送图片与文件，查看缩略图、预览和原件。点击会话标题，核对完整名称、所属项目、工作目录与当前状态。</p>

<p align="center">
  <img src="docs/assets/screenshots/attachments.png" width="32%" alt="对话中的图片附件与文件卡片">
  &ensp;
  <img src="docs/assets/screenshots/thread-details.png" width="32%" alt="会话详情：完整名称、所属项目、工作目录与状态">
</p>

<p align="center">
  <sub>以上为 Android Studio 模拟器中运行当前 APP 的实际截图，使用独立演示数据；模型名称、任务和审批均为示例。<a href="docs/assets/screenshots/README.md">截图说明</a></sub>
</p>

<br>

## 可以做什么

Codex Remote 让安卓 APP 与电脑上的 Codex App 使用同一个后端，在两端继续同一个会话。主机程序使用 Rust，日常运行无需安装 Node.js 或独立 Codex CLI；需要浏览器入口时，也能通过 `--web` 开启内嵌网页。

<a id="功能一览"></a>

| 场景 | 功能 |
| --- | --- |
| 继续电脑上的工作 | 浏览项目、历史和归档会话；按项目筛选、搜索，打开已有对话或新建项目／无项目会话 |
| 跟进任务进展 | 实时查看回复与工具进展，执行中追加要求或停止；连续工具活动折叠展示，详情随时展开 |
| 查看会话状态 | 区分执行中、完成、待审批和待补充信息等状态；未读完成结果在本机按主机与会话保存 |
| 调整本轮偏好 | 新建及对话内选择模型、思考强度和审核模式；展示主机实际保存值，执行中修改从下一轮生效 |
| 在手机确认操作 | 处理后端支持的命令、文件和权限审批，以及单选、多选、自由和私密补充回答 |
| 发送与查看附件 | 每条消息最多 8 个附件；图片缩略图、文件卡片、UTF-8 文本预览，原件可通过安卓系统另存为 |
| 管理多台主机 | 添加、编辑、删除和切换主机；连接信息存入系统安全存储，启动自动恢复最后成功使用的主机 |
| 适应不同屏幕 | 跟随系统深浅色；手机抽屉导航，宽屏双栏；点击标题查看会话名称、项目、目录与状态 |

本项目依赖 Codex App 实验性的 app-server 能力，桌面更新后可能需要适配。具体支持边界见[使用限制](#使用限制)，验证范围见[验收记录](docs/首版验收记录.md)。

## 开始使用

### 获取安装包

从 [GitHub Releases](https://github.com/lunix1024/codex-remote/releases) 获取已发布版本的 Windows EXE 和 Android APK；也可在 [GitHub Actions](https://github.com/lunix1024/codex-remote/actions) 下载构建产物，或按[源码构建](#源码构建)自行生成。主机程序与 APP 建议使用同一版本。

安卓端要求 **Android 7.0（API 24）及以上**。仅手机安装 APK 无法单独运行任务，还需要一台已安装并登录 Codex App 的 Windows 电脑。

### 运行条件

- Windows 主机已安装并登录 Codex App。
- 已获取本项目构建的 `codex-remote.exe`。源码仓库不包含该文件，首次使用可按[源码构建](#源码构建)生成。
- 程序所在目录可写，用于保存配置和 `.runtime` 运行数据。

### 启动与登录

1. 首次使用前，先完成或停止已有任务。
2. 双击 `codex-remote.exe`，打开主机控制台并自动启动服务，不再弹出命令框。程序会启动共享桌面连接，或复用之前由本项目启动的连接，默认仅供 APP 访问。连接准备、异常和修复都在顶部状态卡片处理，启动时不弹重启确认；确需重启 Codex App 时，点击“一键修复”后在卡片内确认。
3. 等待“服务已就绪”，在“连接手机”中选择手机可访问的局域网或 VPN 地址。APP 首次连接页点击“扫码连接”，或在“主机管理”标题右侧点击“扫码添加”，扫描电脑上的二维码即可连接并记住主机；二维码可点击放大，切换地址后同步更新。也可点击“复制连接链接”，粘贴到 APP 的“主机地址”，自动提取地址和 Token。默认监听所有 IPv4 网卡，端口为 `3210`；手动登录时，口令见程序同目录的 `.runtime/access.txt`。默认访问根地址不会返回网页；需要网页时使用 `--web`，同时打开浏览器可使用 `--open`。
4. 桌面窗口沿用手机端的雾蓝渐变，“连接”页集中显示主机状态和手机连接，偏好设置独立成页；状态和错误直接在相关位置提示，完整口令不常驻展示。按钮使用统一的 Lucide 矢量图标和文字。最小化、关闭窗口或点击“收起到托盘”后，服务继续运行。点击托盘图标可恢复窗口，右键可显示窗口、启动／停止服务或退出程序。在“偏好设置”中勾选“开机启动”，即可在当前用户登录 Windows 后自动启动并收起到托盘，无需管理员权限；取消勾选即可关闭。请将 EXE 保存在固定位置，移动后需重新勾选。

未配置固定口令时，每次启动生成新口令，旧链接随之失效。需要保持口令不变时，使用下方的配置文件；请勿分享带登录口令的链接。

在窗口点击“停止服务”或通过托盘“退出程序”可停止主机服务，桌面和正在执行的任务继续运行。在“偏好设置 → 编辑连接配置”中，可直接修改监听地址、端口、固定访问口令、网页访问和自动打开网页；点击“保存并重启服务”即可应用。开机启动读取 EXE 同目录的配置，不保存临时命令行参数或口令。需要传统终端模式时使用 `codex-remote.exe --console`，在终端按 `Ctrl+C` 停止服务。后续仍通过本程序启动；从开始菜单独立启动的 Codex App 不会自动共享连接。重启主机服务后需要重新登录，即使使用固定口令也一样。

确认重启 Codex App 会关闭现有窗口并中断正在执行的任务。程序先尝试正常关闭，等待 8 秒仍未退出时结束已核验安装路径的桌面进程，然后重新打开并校验共享连接；只重试一次。图形模式在顶部卡片内提示影响并提供“确认重启／取消”；终端非交互启动、`--check` 和内部附加入口不会自动重启桌面。连接二维码按当前选中的地址生成，`127.0.0.1`、`localhost` 和 IPv6 回环地址也支持显示，不根据地址可达性拦截。

如果 Codex 更新后在自己的窗口提示“本次桌面已有启动记录”，请使用修复后的 EXE。首次换用时先退出旧主机程序和 Codex，再运行新 EXE，以清除旧进程继承的强制路由；无需为此重新登录 Codex。新版保留 Codex 的原生云端后端路由，避免与本地共享连接争用启动锁。原因及验证范围见[启动兼容修复记录](docs/Codex更新后启动失败修复.md)。

## 配置

GUI 表单会显示当前生效的各项设置，访问口令默认遮挡并支持临时显示。顶部固定提供“连接／偏好设置”两个一级入口，一级页面无需返回；编辑连接配置时，可点击“返回偏好设置”或按 `Esc`、`Alt+←` 返回，保留未保存输入并重新遮挡口令。地址下拉框展开时，`Esc` 先关闭列表。留空口令恢复每次启动随机生成；端口或口令校验失败会定位到对应字段并保留输入。保存前先检查监听地址和端口，保存失败时保留当前服务。由启动参数或环境变量覆盖的项目标为只读。保存会保留文件中的其他设置和说明字段；如果文件被外部修改，请点击“重新加载”后再编辑。

### 启动配置文件

将 [codex-remote.json.example](codex-remote.json.example) 复制为 `codex-remote.exe` 同目录的 `codex-remote.json`，替换示例口令后双击启动：

```json
{
  "host": "0.0.0.0",
  "port": 3210,
  "password": "替换为你自己的固定口令至少12字符",
  "web": false,
  "open": false,
  "pause": true,
  "check": false,
  "help": false
}
```

配置文件使用 UTF-8 编码，所有字段都可以省略，旧的仅包含 `password` 的文件继续兼容。通过 `cargo run` 启动时读取项目根目录的同名文件。端口使用整数，开关使用 JSON 的 `true` / `false`，不要加引号或填写 `null`；拼错字段或错误类型会明确报错。

[配置示例](codex-remote.json.example) 为每个参数附带一个 `字段名_desc` 字符串，例如 `port_desc` 说明端口的用途、类型、范围和默认值。说明字段可自行修改或删除，程序读取后会忽略说明内容，不影响实际配置；即使删除某个参数、只保留它的说明，该参数仍按原有优先级使用环境变量或默认值。

| 字段 | 对应参数 / 行为 | 默认值 |
| --- | --- | --- |
| `host` | `--host`，监听地址 | `"0.0.0.0"` |
| `port` | `--port`，范围为 1–65535 | `3210` |
| `password` | `--password`，固定访问口令 | 每次启动随机生成 |
| `web` | `true` 对应 `--web`；`false` 关闭网页入口 | `false` |
| `open` | `true` 对应 `--open`；`false` 对应 `--no-open` | `false` |
| `pause` | 仅终端模式退出后等待回车；`false` 对应 `--no-pause` | `true` |
| `check` | `true` 对应 `--check`，只检查安装后退出 | `false` |
| `help` | `true` 对应 `--help` / `-h`，只显示帮助后退出 | `false` |

`open: true` 且省略 `web` 时会同时启用网页；若显式设置 `web: false`，请同时保持 `open: false`。`check`、`help` 适合临时排查，日常运行保持 `false`。显式 `--help` 始终可用，即使配置文件损坏也可以查看帮助。

固定口令支持 12–512 个 UTF-16 字符单位，空格和特殊字符原样保留；以 `--` 开头的口令需通过配置文件或环境变量设置。

统一优先级：**命令行 > 环境变量 > `codex-remote.json` > 默认值**。`HOST`、`PORT`、`CODEX_REMOTE_PASSWORD` 分别覆盖文件中的地址、端口和口令；命令行再覆盖相应设置。配置文件存在时必须格式和字段类型正确，即使使用更高优先级的选项也会检查。所有配置修改后需重启主机服务生效。

### 命令行参数

在程序目录打开终端，例如在 Windows 命令提示符中：

```cmd
codex-remote.exe --host 0.0.0.0 --port 3210 --no-open
```

| 参数 | 用途 / 默认行为 |
| --- | --- |
| `--console` | 使用传统命令行模式；默认打开图形控制台 |
| `--tray` | 启动图形控制台并收起到托盘，用于登录自启动 |
| `--host <地址>` | 监听地址，覆盖 `HOST`；默认 `0.0.0.0`（所有 IPv4 网卡） |
| `--port <端口>` | 监听端口，覆盖 `PORT`；默认 `3210`，范围 `1–65535` |
| `--password <口令>` | 固定访问口令 |
| `--web` | 开启网页页面及静态资源；默认关闭，APP 接口始终保留 |
| `--no-web` | 关闭网页入口及自动打开浏览器，恢复仅 APP 模式（默认） |
| `--open` | 开启网页入口并自动打开浏览器 |
| `--no-open` | 不自动打开浏览器（默认）；不关闭已经显式开启的网页入口 |
| `--no-pause` | 退出时不等待回车，适合终端或脚本启动 |
| `--check` | 在终端检查 Codex App 安装，不启动桌面或网页 |
| `--help` / `-h` | 在终端显示帮助并退出 |

### 环境变量

| 变量 | 用途 / 默认值 |
| --- | --- |
| `HOST` | 覆盖配置文件中的监听地址，均未设置时为 `0.0.0.0`（所有 IPv4 网卡） |
| `PORT` | 覆盖配置文件中的端口，均未设置时为 `3210`，范围 `1–65535` |
| `CODEX_REMOTE_PASSWORD` | 固定访问口令，未设置时读取配置文件或随机生成 |
| `CODEX_REMOTE_DESKTOP_EXE` | Codex App 桌面程序的绝对路径；默认从当前 Windows 用户的安装信息自动发现 |
| `TLS_CERT` | HTTPS 的 PEM 证书路径，必须与 `TLS_KEY` 同时设置；默认使用 HTTP |
| `TLS_KEY` | HTTPS 的 PEM 私钥路径 |
| `CODEX_REMOTE_RUNTIME_DIR` | 运行数据目录，默认程序同目录的 `.runtime`；`cargo run` 时默认项目根目录下的 `.runtime` |

完整变量示例见 [.env.example](.env.example)。**程序不会自动读取 `.env` 文件**，请在启动终端或 Windows 环境变量中设置。

`codex-remote.json` 和 `.runtime/` 含口令、连接令牌及运行记录，已加入 `.gitignore`，请勿分享或提交。`.runtime/access.txt` 仅记录当前口令，修改它不会改变登录口令。

## 手机与远程访问

默认监听 `0.0.0.0`，接受所有来源 IP 的连接，仍需访问口令登录。启动窗口会列出当前监听网卡的完整登录链接，包括本机、局域网、VPN 和虚拟网卡的 IPv4 地址。手机与主机在同一内网，或通过 VPN 互通时，选择能够互通的地址即可；APP 粘贴完整链接后会自动拆分主机地址和 Token。

直接双击 EXE 或运行以下命令即可开放全部 IPv4 网卡：

```cmd
codex-remote.exe --host 0.0.0.0 --port 3210
```

确保 Windows 防火墙允许对应端口。网卡列表不代表所有设备都能访问这些地址，实际连通性取决于网络路由、防火墙和 VPN；公网映射地址需按转发配置使用，程序无法从本机网卡推断。若显式设置 `--host` 或 `HOST`，只会监听指定地址并列出对应链接；仅本机访问可设为 `127.0.0.1`。

程序不会自动配置防火墙、VPN 或公网穿透。使用 FRP 等 TCP 转发工具时，转发到本机 `127.0.0.1:3210` 即可；公网服务器需要放行客户端连接端口及映射端口。

访问口令用于登录鉴权，HTTP 连接本身不加密。跨公网访问时请使用 HTTPS 或加密 VPN；单纯转发 TCP 端口不会自动让浏览器连接变成 HTTPS。程序可直接加载已有的 PEM 证书和私钥，例如在 Windows 命令提示符中：

```cmd
set "TLS_CERT=C:\certs\server.crt"
set "TLS_KEY=C:\certs\server.key"
codex-remote.exe --host 192.168.1.100 --port 3210
```

两项必须同时设置，证书需匹配实际访问的地址并受浏览器信任。启用后使用 `https://` 访问。

## 使用限制

- 历史可见不代表可以控制。会话尚未加载时，需先在共享的 Codex 桌面打开，或从 APP／网页新建；由其他独立实例占用的会话仅支持查看。
- 未支持的工具及 MCP 表单需回到 Codex 桌面处理，并非所有桌面能力都已在网页提供。
- 网页与安卓 APP 均支持添加图片和文件、仅附件发送、预览及下载，展示等高横向图片缩略图和文件卡片。每条消息最多 8 个附件，上传、下载不设单个文件大小硬限制；超过 20 MiB 会提示，下载需二次确认。图片自动预览预算为 20 MiB，UTF-8 文本预览最多 1 MiB，其他格式下载后用对应应用查看。网页未上传的文件刷新后需重新选择；主机上传缓存在 `.runtime/uploads`，历史消息依赖该目录，请随运行数据保留。
- 文件预览读取的是主机当前文件。已删除的临时文件、失效链接和仅有云端文件编号的附件无法恢复。
- 当前面向个人使用，不提供多用户隔离，也暂不支持自动化管理。模型、思考强度和审核模式以主机提供的目录与实际保存值为准。拥有网页登录权限的人可以使用该共享连接提供的任务与文件能力。
- 手机布局已有浏览器模拟视口验证，真机软键盘、长时间运行及桌面升级后的兼容性仍需持续验证。

## 源码构建

GitHub Actions 可同时打包 EXE 和正式签名 APK：推送到 `main` 或手动触发后，可在 Actions 下载产物；推送 `v` 开头的版本标签会自动发布到 Release。配置和签名说明见 [GitHub 自动打包](docs/GitHub自动打包.md)。

各端版本统一由根目录 `VERSION` 管理。更新版本时使用 Python 3.11+ 执行 `python scripts/version.py 0.3.1`，脚本会同步 EXE、安卓、网页及锁文件，并自动维护安卓内部构建编号；发布前执行 `python scripts/version.py --check`。

在 Windows 上准备以下工具：

- Rust 1.89+ 的 MSVC 工具链，以及 Visual Studio Build Tools 的 C++ 构建工具和 Windows SDK。
- Node.js 与 npm，用于网页构建和测试；当前锁定的 Vite/Vitest 支持 Node.js 22.x（22.12+）、24.x 或 26+。

在项目根目录依次执行：

```cmd
npm --prefix web ci
npm --prefix web test
npm --prefix web run build
cargo test --locked
cargo build --release --locked
copy /Y target\release\codex-remote.exe codex-remote.exe
```

完成后双击根目录的 `codex-remote.exe` 即可运行。构建所用工具无需安装在手机或其他访问设备上。

更新已有程序时，通过窗口或托盘“退出程序”，替换 `codex-remote.exe`，再打开新 EXE。桥接兼容指纹一致时直接复用；健康旧桥接也会继续连接，仅在顶部卡片提供“更新连接”入口。需要更新时点击该入口并在卡片内确认；终端模式仍输入 `y` 确认。重启会中断正在执行的任务，取消更新则继续保留当前连接；手机需要重新登录主机服务。

桌面桥接使用 `.runtime/desktop-adapters/` 中按文件内容区分的独立副本，不再占用主 EXE。同一构建自动复用缓存，更新不会覆盖正在使用的旧副本。桥接兼容指纹根据相关源码、共享基础模块和依赖生成；单独修改界面、主机接口或发布版本号不会触发更新提示。旧记录没有指纹时也会给出可选提示，非交互启动默认继续复用。桌面运行期间请保留 `.runtime/`；桥接代码更新会在确认重启或下次正常重启 Codex 时生效。从仍直接占用主 EXE 的早期版本切换时，需要先退出旧主机程序和 Codex 一次。修改网页后需要先构建网页，再构建 Rust 程序，才能将新页面打包进 EXE。

| 目录 | 内容 |
| --- | --- |
| `src/` | Rust 启动入口、桌面适配、网页网关及鉴权等逻辑 |
| `web/` | React + TypeScript 前端源码、组件与测试 |
| `APP/` | Flutter 安卓客户端、构建说明与协议测试 |
| `public/` | 前端构建产物，供 Rust 内嵌，不应直接手改 |
| `tests/` | HTTP 等集成测试 |
| `examples/` | 共享后端和桌面连接验证程序 |
| `docs/` | 实现流程、设计参考和验收记录 |

网页使用 shadcn/ui（Radix）与 Tailwind CSS，字体和组件随应用打包，不依赖第三方 CDN。前端开发、代理配置及不连接真实 Codex 的浏览器测试替身见[网页工作台](web/README.md)。

## 常见问题

**提示 Codex App 需要重新连接**

顶部卡片会显示连接故障及“一键修复”。点击后，若需要重启桌面，会在卡片中说明影响；确认现有任务可以中断后点击“确认重启”，或点“取消”保留当前桌面。一般连接错误会先重新检查连接，监听配置错误可直接点击卡片中的“连接设置”。终端模式仍输入 `y` 确认，直接回车或输入 `n` 保留桌面。无法核验进程路径或权限时会提示手动处理，不按进程名称批量结束应用。

**提示主机地址无法使用**

检查是否已有主机服务占用端口，或 `--host` 指定的地址是否属于本机。可停止旧服务，或通过 `--port` 更换端口。

**修改配置后口令没有变化**

确认修改的是 EXE 同目录的 `codex-remote.json`，而非 `.runtime/access.txt`。检查是否有参数或 `CODEX_REMOTE_PASSWORD` 覆盖配置，然后重启主机服务。

**本机能打开，手机或公网地址无法打开**

依次检查监听地址、主机防火墙、VPN 或转发链路，以及云服务器入站规则。默认已监听所有 IPv4 网卡；若旧的启动参数或 `HOST` 仍指定 `127.0.0.1`，请去掉该覆盖或改成 `0.0.0.0`。TCP 转发仍可连接本机 `127.0.0.1:3210`。

**桌面升级后无法连接**

可先执行 `codex-remote.exe --check --no-pause` 检查安装发现结果。该检查不验证完整共享连接；进一步定位时请记录 Codex App 版本、启动错误和复现步骤。

## 反馈与参与

提交问题时，请说明 Windows 版本、Codex App 版本、使用的构建版本或提交、复现步骤及预期结果。日志和截图请移除登录口令、URL token、连接令牌、会话正文及私人文件路径。

修改代码时，请说明行为变化并运行相关测试；修改前端后需验证类型检查、生产构建及手机布局。涉及共享后端的测试方式和已知覆盖范围见下方文档。

## 相关文档

- [整体流程图](docs/整体流程图.md)：启动、进程与共享连接结构。
- [验收记录](docs/首版验收记录.md)：自动回归、真实联调及尚未覆盖的边界。
- [开源接入参考](docs/开源接入参考.md)：连接设计的参考来源和固定提交记录。
- [网页工作台](web/README.md)：前端开发与页面验证方式。

## 许可证

本项目采用 [MIT License](LICENSE)。第三方组件和素材保留各自的许可证与版权声明，界面设计来源及相关许可见 [第三方声明](APP/THIRD_PARTY_NOTICES.md)。
