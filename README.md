<p align="center">
  <b>简体中文</b> · <a href="README.en.md">English</a>
</p>

<p align="center">
  <img src="assets/brand/icon-preview.png" width="96" height="96" alt="Codex Remote 标识">
</p>

<h1 align="center">Codex Remote</h1>

<h3 align="center">离开电脑，工作继续</h3>

<p align="center">
  在安卓手机上接着用 Windows 电脑或 Mac 上的 Codex App。<br>
  同一个会话，查看回复、追加要求、处理审批，随时接回手里的工作。
</p>

<p align="center">
  <img alt="Android 7.0 及以上" src="https://img.shields.io/badge/Android-7.0%2B-6485AB?style=flat-square&logo=android&logoColor=white&labelColor=29394D">
  <img alt="Windows 主机" src="https://img.shields.io/badge/Host-Windows-6485AB?style=flat-square&labelColor=29394D">
  <img alt="macOS 13 及以上主机" src="https://img.shields.io/badge/Host-macOS%2013%2B-6485AB?style=flat-square&labelColor=29394D">
  <img alt="Rust 与 Flutter" src="https://img.shields.io/badge/Rust%20%2B%20Flutter-6485AB?style=flat-square&labelColor=29394D">
  <a href="LICENSE"><img alt="许可证 MIT" src="https://img.shields.io/badge/License-MIT-6485AB?style=flat-square&labelColor=29394D"></a>
</p>

<p align="center">
  <a href="https://github.com/lunix1024/codex-remote/releases">下载安装</a> · <a href="#开始使用">开始使用</a> · <a href="#桌面端使用">桌面端使用</a> · <a href="#功能一览">功能一览</a> · <a href="#常见问题">常见问题</a>
</p>

<p align="center">
  <sub>社区开发的非官方个人工具，与 OpenAI 无隶属关系。支持 Android 客户端及 Windows、macOS 主机。</sub>
</p>

<h3 align="center">电脑上管理连接，手机上继续工作</h3>

<p align="center">
  <img src="docs/assets/screenshots/host-connection.png" width="900" alt="Windows 桌面端：服务已就绪、连接二维码、地址选择与托盘入口">
</p>

<p align="center">双击启动，扫码连接。收起到 Windows 托盘或 Mac 菜单栏后，服务继续运行。</p>

<p align="center">
  <img src="docs/assets/screenshots/mobile-inbox.png" width="31%" alt="安卓会话首页，按待处理、执行中和已完成筛选">
  &ensp;
  <img src="docs/assets/screenshots/mobile-chat.png" width="31%" alt="安卓实时对话，查看文件差异和执行状态，追加要求">
  &ensp;
  <img src="docs/assets/screenshots/mobile-approval.png" width="31%" alt="安卓命令审批，核对命令、原因与工作目录">
</p>

<p align="center">
  <sub>程序实际渲染的界面，使用独立演示数据；二维码、主机与会话内容均为示例。<a href="docs/assets/screenshots/README.md">截图版本与采集说明</a></sub>
</p>

## 开始使用

从 [GitHub Releases](https://github.com/lunix1024/codex-remote/releases) 下载对应系统的主机程序和同版本 Android APK。开发版可从 [GitHub Actions](https://github.com/lunix1024/codex-remote/actions) 获取，也可以[从源码构建](#源码构建)。

电脑需要安装并登录兼容的 Codex App，手机需要 **Android 7.0（API 24）及以上**。日常运行无需 Node.js 或独立 Codex CLI。

| 主机 | 安装方式 | 配置与数据目录 |
| --- | --- | --- |
| Windows x64 | 将 `codex-remote.exe` 放在固定、可写的目录 | EXE 所在目录 |
| macOS 13 及以上 | 解压 `codex-remote-macos-universal.zip`，将 `Codex Remote.app` 拖到“应用程序” | `~/Library/Application Support/Codex Remote/` |

Mac 通用包包含 Apple Silicon 和 Intel 两种架构，已在 Apple Silicon 上验证。应用使用本地临时签名（ad hoc），未经 Apple 公证。若系统阻止打开下载的应用，可[在本机从源码构建](#macos)。

1. **准备电脑。** 首次连接时可能需要重启 Codex App。**如果 Mac 上的 Codex 集成在 ChatGPT 中，确认重启会关闭整个 ChatGPT 应用。** 请先完成或停止正在执行的任务。
2. **启动主机。** 双击 `codex-remote.exe` 或 `Codex Remote.app`，等待“服务已就绪”。若需要重启桌面，程序会先征求确认，见[连接状态](#连接状态)。
3. **选择地址。** 选择手机可访问的局域网或 VPN 地址。使用内网映射或端口转发时，点击“自定义地址”填写对外地址。二维码会随选择更新，点击可放大。
4. **手机扫码。** 安装并打开 APK，点击“扫码连接”；已有主机时，在“主机管理”中点击“扫码添加”。连接成功后记住主机，下次自动恢复。

也可点击电脑上的“复制连接链接”，粘贴到 APP 的“主机地址”，自动提取地址和访问口令；手动填写口令时可查看上表目录中的 `.runtime/access.txt`。

默认监听所有 IPv4 网卡，端口 `3210`；默认只提供 APP 接口。需要浏览器访问时，在[连接配置](#修改连接配置)中开启“网页访问”。

## 桌面端使用

**Windows** 的“连接”页集中显示主机状态、连接二维码和地址。“偏好设置”提供开机启动、连接配置和退出入口。

**Mac** 的主窗口提供相同的扫码、复制链接、地址选择及服务启停操作。关闭窗口或点击“收起到菜单栏”后，在菜单栏的蓝色双环图标中选择“显示连接窗口”即可恢复。要完整退出主机，选择“退出 Codex Remote”或按 `⌘Q`。

| 操作 | 结果 | 对电脑任务的影响 |
| --- | --- | --- |
| Windows 关闭窗口、最小化或“收起到托盘” | 窗口隐藏，主机服务继续运行 | 任务继续 |
| Windows 点击托盘图标，或再次打开同一份 EXE | 恢复已有窗口 | 任务继续 |
| “停止服务” | 断开手机连接，桌面窗口保留，可再次启动服务 | Codex App 与任务继续 |
| “退出程序”或“退出 Codex Remote” | 退出主机程序，托盘或菜单栏图标消失 | Codex App 与任务继续 |
| “保存并重启服务” | 保存配置并重新启动主机服务，手机短暂断开 | Codex App 与任务继续 |
| 修复或更新时“确认重启” | 关闭并重新打开 Codex App | **可能中断任务，请在空闲时确认** |

### 开机启动

Windows 在“偏好设置”中开启“开机启动”，当前用户登录 Windows 后自动运行并收起到托盘，无需管理员权限。关闭同一开关即可取消。请保留 EXE 的固定路径，移动程序后重新开启此设置。

Mac 在 `Codex Remote.app` 的主窗口勾选“登录时打开”。若显示“待批准”，按提示在系统设置中允许该登录项。独立二进制不显示这个选项。

自启动读取对应系统的配置目录，不保存本次启动的临时命令行参数或口令。

### 修改连接配置

1. Windows 打开“偏好设置 → 编辑连接配置”。Mac 点击“连接设置…”或按 `⌘,`。
2. 修改监听地址、端口、固定访问口令、网页访问或启动时打开网页。
3. 点击“保存并重启服务”，等待配置生效。

口令留空时，每次启动主机服务生成新口令，旧链接失效，需要重新扫码或更新手机保存的口令。固定口令未变时，APP 会尝试使用已保存的口令自动重新认证。

由启动参数或环境变量覆盖的项目会标为只读。输入校验或保存失败会保留输入；文件被其他程序修改时，Windows 点击“重新加载”，Mac 取消后重新打开设置。需要手工编辑文件或使用终端时，见[高级配置](#高级配置)。

<details>
<summary>查看连接配置界面</summary>

<p align="center">
  <img src="docs/assets/screenshots/host-configuration.png" width="900" alt="Windows 连接配置：监听地址、端口、遮挡的口令与保存并重启服务">
</p>

</details>

<a id="可以做什么"></a>

## 功能一览

Codex Remote 让安卓 APP 与电脑上的 Codex App 使用同一个后端，在两端继续同一个会话。

| 场景 | 功能 |
| --- | --- |
| 管理电脑连接 | 原生窗口、托盘或菜单栏、登录自启动、连接配置与保存后重启服务 |
| 连接手机 | 扫码连接、扫码添加或重新扫码；也支持粘贴完整链接和手动输入 |
| 继续已有工作 | 浏览、筛选和搜索历史及归档会话。可在已有项目中或无项目时新建会话，也可在手机上选择电脑文件夹来新建项目 |
| 跟进任务 | 实时回复与工具进展，执行中追加要求或停止，展开查看执行过程 |
| 查看会话状态 | 执行中、完成、待审批、待补充信息等状态；完成结果未读标记按主机和会话保存在本机 |
| 调整会话偏好 | 模型、思考强度和审核模式以主机实际支持与保存值为准 |
| 先规划再执行 | 单次 Plan 模式、结构化计划卡片，确认后在同一会话开始执行或继续调整 |
| 在手机确认操作 | 处理后端支持的命令、文件、权限审批，以及单选、多选、自由和私密补充回答 |
| 发送与查看附件 | 每条消息最多 8 个附件，图片预览、文件卡片、文本预览和原件另存为 |
| 切换多台主机 | 添加、编辑、删除和切换主机，使用系统安全存储，一次连接一台 |
| 查看账户额度 | 周剩余额度、重置时间与账户信息，具体字段以 Codex App 后端实际返回为准 |
| 适应不同屏幕 | 手机底部导航、宽屏双栏，可跟随系统或手动选择深浅色，查看并复制会话详情 |

<details>
<summary>查看更多手机界面</summary>

<p align="center">
  <img src="docs/assets/screenshots/conversation-dark.png" width="32%" alt="深色聊天界面">
  &ensp;
  <img src="docs/assets/screenshots/threads.png" width="32%" alt="项目筛选与会话列表">
</p>

<p align="center">
  <img src="docs/assets/screenshots/settings.png" width="32%" alt="会话设置：普通与 Plan 模式、模型、五档思考强度和审核权限">
  &ensp;
  <img src="docs/assets/screenshots/approval.png" width="32%" alt="手机处理命令审批">
</p>

<p align="center">
  <img src="docs/assets/screenshots/attachments.png" width="32%" alt="图片附件与文件卡片">
  &ensp;
  <img src="docs/assets/screenshots/thread-details.png" width="32%" alt="会话名称、项目与工作目录详情">
</p>

</details>

本项目依赖 Codex App 实验性的 app-server 能力，桌面更新后可能需要适配。Plan 需要主机与 APP 同步更新，且后端支持相应协议；额度未提供时显示暂不可用。详细操作见[安卓客户端](APP/README.md)，支持边界见[使用限制](#使用限制)。

## 更新与排障

### 更新程序

1. 在 Windows 的偏好设置或托盘菜单中选择“退出程序”，在 Mac 菜单栏中选择“退出 Codex Remote”。**关闭窗口后主机仍在运行。**
2. Windows 替换 `codex-remote.exe`，保留同目录的 `codex-remote.json` 和 `.runtime/`。Mac 解压新版 ZIP，替换“应用程序”中的 `Codex Remote.app`，保留用户目录下的配置和运行数据。
3. 打开新版主机，等待服务就绪。手机按当前口令自动认证，或重新扫码。

桥接兼容指纹相同时直接复用共享连接。健康的旧桥接也可以继续使用。Windows 在顶部卡片提供“更新连接”，Mac 在提示框中可选择“继续使用原连接”。确认更新会重启桌面应用，请在空闲时操作。单独修改界面、主机接口或版本号不会要求桥接更新。

从仍占用主 EXE 的早期版本迁移时，需要先退出旧主机程序和 Codex 一次。缓存、指纹与迁移细节见[更新 EXE 时保留 Codex 运行](docs/EXE更新不退出Codex.md)。

### 连接状态

**Mac** 自动查找 `/Applications` 和 `~/Applications` 中的 `Codex.app` 或集成 Codex 的 `ChatGPT.app`。桌面包标识须为 `com.openai.codex`，且包含内置后端。找不到安装时，可用下方的[终端命令](#命令行参数)检查路径。使用其他安装位置时，把 `CODEX_REMOTE_DESKTOP_EXE` 设为对应应用的绝对路径。

若现有桌面需要重启，Mac 会弹出确认框。默认保留当前桌面。确认后仅请求目标应用正常退出。若无响应，请在任务结束后手动退出桌面，再点击“启动服务”。

**Windows** 在“连接”页顶部处理连接准备、异常与修复，启动时不弹重启确认。

| 顶部状态或提示 | 如何处理 |
| --- | --- |
| 正在准备连接 | 等待安装与共享连接检查完成 |
| 服务已就绪 | 选择地址并扫码；有“更新连接”时表示可选更新，当前连接仍可用 |
| 连接需要修复 | 查看原因，点击“一键修复”；监听配置错误可进入“连接设置” |
| 修复前请确认 | 确认任务可以中断后点击“确认重启”，或“取消”保留当前桌面 |
| 正在修复连接 | 等待检查或重启完成，避免反复点击 |
| 服务已停止 | 点击“启动服务”恢复手机连接 |

无法核验进程路径或权限时，程序会提示手动处理。安装发现问题可用 `codex-remote.exe --check --no-pause` 排查；该命令不验证完整共享连接。旧版启动冲突的原因与处理见[启动兼容修复记录](docs/Codex更新后启动失败修复.md)。

## 常见问题

**双击后没有新窗口，手机却还能连接？**

主机可能仍在后台运行。Windows 点击托盘图标或再次打开同一份 EXE。Mac 在菜单栏蓝色双环图标中选择“显示连接窗口”。更新文件前请完整退出主机。

**二维码能显示，手机却连不上？**

二维码按选中的地址生成，不判断网络可达性，`127.0.0.1`、`localhost` 和 IPv6 回环地址也会显示。手机上的回环地址指向手机自身。直接连接电脑时应选择手机可达的局域网或 VPN 地址，并检查防火墙。Mac 用户还可检查是否允许 Codex Remote 访问本地网络。转发场景使用实际对外地址，见[手机与远程访问](#手机与远程访问)。

**保存后配置或口令没有变化？**

检查表单是否标记被命令行或环境变量覆盖，并确认点击了“保存并重启服务”。手工编辑时使用[主机配置目录](#开始使用)中的 `codex-remote.json`；`.runtime/access.txt` 只记录当前口令，修改它不会改变服务配置。

**重启服务后还要重新扫码吗？**

随机口令变化后需要重新扫码或更新口令；固定口令未变时，APP 会先尝试自动认证。地址改变、口令被拒绝或网络不可达时，按连接页面提示处理。重启主机服务与重启 Codex App 的影响见[桌面端使用](#桌面端使用)。

**为什么浏览器打开地址看不到网页？**

默认仅开启 APP 接口。到[连接配置](#修改连接配置)开启“网页访问”，保存并重启服务。需要自动打开本机网页时，再开启“启动时打开网页”。也支持 `--web` / `--open` 参数。

**直接打开的 Codex App 无法共享？**

共享连接由本程序准备。请通过 Codex Remote 启动或修复连接；若需要重启已有独立桌面，程序会说明影响并等待确认。

## 手机与远程访问

默认监听 `0.0.0.0:3210`。“连接手机”的地址下拉框提供本机、局域网、VPN 和虚拟网卡等候选地址；选择后同步更新二维码与复制链接。候选地址不代表手机一定可访问，连通性取决于路由、主机防火墙和 VPN。

内网映射、端口转发或 HTTPS 反向代理可点击“自定义地址”，填写手机实际访问的完整地址，例如 `http://203.0.113.8:18080` 或 `https://remote.example.com:8443`，再点击“保存并使用”（Mac 上为“保存”）。对外端口可以与本机监听端口不同；保存后立即更新二维码与复制链接，无需重启服务。本机候选地址仍保留在下拉框中，可随时切换。

自定义地址保存在[主机配置目录](#开始使用)的 `.runtime/connection-address.json`，只记录服务根地址，不保存访问口令。下次打开主机默认选用该地址。服务重启后自动使用本轮口令重建链接；粘贴已有登录链接时会移除其中的旧口令。APP 与网页目前使用根路径 `/`，反向代理需将域名根路径转发到本机服务，不支持 `/codex/` 等子路径。

仅本机访问可将监听地址设为 `127.0.0.1`；手机直接连接需要可达的网卡地址。公网映射地址需按转发配置使用，程序不会自动配置防火墙、VPN 或公网穿透。使用 FRP 等 TCP 转发工具时，可转发到本机 `127.0.0.1:3210`，并放行对应端口。

访问口令用于鉴权，HTTP 本身不加密。跨公网访问请使用 HTTPS 或加密 VPN；单纯转发 TCP 不会自动变成 HTTPS。HTTPS 证书设置见[高级配置](#高级配置)。请勿分享带访问口令的二维码或链接。

### 公网访问示例：Nginx + FRP

希望通过手机流量或其他外部网络访问自己的 Windows 主机时，可以采用下面的链路。需要一台公网服务器、解析到该服务器的域名，以及保持运行的 Codex App 主机：Nginx 与 `frps` 运行在同一台公网服务器，`frpc`、Codex Remote 与 Codex App 运行在同一台 Windows 主机。

```text
手机 APP（外部网络）
  │ HTTPS：remote.example.com:443
  ▼
公网服务器：Nginx
  │ 服务器本机 HTTP：127.0.0.1:13210
  ▼
公网服务器：frps
  │ TLS 加密隧道（frpc 连接服务器的 7000 端口）
  ▼
Codex App 主机（Windows）：frpc
  │ Codex App 主机内 HTTP：127.0.0.1:3210
  ▼
Codex Remote
```

`remote.example.com`、`7000` 和 `13210` 都是示例，请按实际部署替换。图中两处 `127.0.0.1` 分别指公网服务器自身和 Codex App 所在的 Windows 主机自身；这两段 HTTP 均在各自机器内部通过回环地址通信，跨机器转发时也需要加密。

1. **准备主机与域名。** 将域名解析到公网服务器。在 Codex App 所在的 Windows 主机上，将 Codex Remote 的监听地址设为 `127.0.0.1`、端口设为 `3210`，由同机 `frpc` 连接；仍需保留访问口令。
2. **配置 FRP 的 TCP 映射和 TLS。** 将 `localIP = "127.0.0.1"`、`localPort = 3210` 映射到 `remotePort = 13210`。在 `frpc.toml` 顶层显式设置 `transport.tls.enable = true`，在 `frps.toml` 顶层设置 `transport.tls.force = true`，并配置 FRP 自身的客户端认证；服务端证书校验方式见 [FRP TLS 文档](https://gofrp.org/en/docs/features/common/network/network-tls/)。
3. **配置 Nginx HTTPS 入口。** 为域名签发受手机信任的证书，例如使用 Let’s Encrypt + Certbot，并启用自动续期；续期成功后先执行 `nginx -t`，再平滑重载 Nginx。将 HTTPS 站点的根路径 `/` 转发到 `http://127.0.0.1:13210`，保留 `Host`，关闭 SSE 响应缓冲（`proxy_buffering off`）和流式上传缓冲（`proxy_request_buffering off`），并配置上传大小与长连接超时。证书签发与续期参考 [Certbot 文档](https://eff-certbot.readthedocs.io/en/stable/using.html#automated-renewals)。
4. **切换 APP 并验证。** 在桌面“自定义地址”填写 `https://remote.example.com`，重新扫码或更新 APP 保存的主机地址，使用当前访问口令登录。APP 不自动跟随 HTTP 重定向，需直接填写 HTTPS 地址。先从外部网络确认登录、会话读取与实时回复正常；无 Cookie 请求 `/api/session` 应返回 `authenticated: false`，读取 `/api/projects` 等业务接口应返回 `401`。
5. **收紧明文入口。** HTTPS 验证通过后，使用公网服务器的主机防火墙或云安全组阻止公网直连 `13210`，保留 Nginx 从服务器本机访问该端口，并确保限制在服务器重启后仍生效。只限制本服务的映射端口，避免影响同一 FRP 实例上的其他业务。

| 示例端口 | 用途 | 访问范围 |
| --- | --- | --- |
| `443/TCP` | Nginx HTTPS，供 APP 连接 | 对外放行 |
| `80/TCP` | 使用 HTTP-01 签发／续期证书 | 按证书方案放行；该域名其余请求跳转 HTTPS |
| `7000/TCP` | `frpc` 连接 `frps` 的隧道入口 | 按需允许 Codex App 主机连接 |
| `13210/TCP` | Nginx 访问 FRP 映射端口 | 仅服务器本机访问 |
| `3210/TCP` | `frpc` 访问 Codex Remote | 仅 Codex App 主机内部访问 |

**TLS 的作用范围：** Nginx 的 HTTPS 保护手机 APP 到公网服务器的通信，FRP 的 TLS 保护公网服务器到 Codex App 主机的隧道，两者分别配置。`transport.tls.force` 对同一 `frps` 实例的所有客户端生效，不会自动把其他映射端口变成 HTTPS。仅配置 Nginx HTTPS 不需要重启 FRP；修改 FRP 配置时需按所用版本要求重载或重启，切换前先确认其他映射的客户端兼容。

**网页访问：** 上述示例面向安卓 APP。当前后端不读取 `X-Forwarded-Proto`，直接在 Nginx 终止 HTTPS 后使用网页版，带 HTTPS `Origin` 的请求可能返回 `403`；需要另行适配可信反向代理，或让后端自身提供 HTTPS 并通过 FRP 透传。不要删除来源校验来绕过该检查。

<a id="配置"></a>

## 高级配置

日常设置优先使用[桌面配置表单](#修改连接配置)。命令行、环境变量、配置文件与 HTTPS 参考如下。

<details>
<summary>展开配置文件、命令行、环境变量与 HTTPS 说明</summary>

### 启动配置文件

将 [codex-remote.json.example](codex-remote.json.example) 复制到[主机配置目录](#开始使用)，改名为 `codex-remote.json`。替换示例口令后再启动。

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
| `pause` | 终端模式退出后等待回车，`false` 对应 `--no-pause` | Windows `true`，macOS `false` |
| `check` | `true` 对应 `--check`，只检查安装后退出 | `false` |
| `help` | `true` 对应 `--help` / `-h`，只显示帮助后退出 | `false` |

`open: true` 且省略 `web` 时会同时启用网页；若显式设置 `web: false`，请同时保持 `open: false`。`check`、`help` 适合临时排查，日常运行保持 `false`。显式 `--help` 始终可用，即使配置文件损坏也可以查看帮助。

固定口令支持 12–512 个 UTF-16 字符单位，空格和特殊字符原样保留；以 `--` 开头的口令需通过配置文件或环境变量设置。

统一优先级：**命令行 > 环境变量 > `codex-remote.json` > 默认值**。`HOST`、`PORT`、`CODEX_REMOTE_PASSWORD` 分别覆盖文件中的地址、端口和口令；命令行再覆盖相应设置。配置文件存在时必须格式和字段类型正确，即使使用更高优先级的选项也会检查。所有配置修改后需重启主机服务生效。

### 命令行参数

在 Mac 的“终端”中，可先用 `--check` 检查安装路径。此命令不会启动桌面，也不会验证完整共享连接。若需用终端运行主机，可在退出图形控制台后使用第二条命令。

```bash
"/Applications/Codex Remote.app/Contents/MacOS/codex-remote" --check
"/Applications/Codex Remote.app/Contents/MacOS/codex-remote" --console --host 0.0.0.0 --port 3210
```

在 Windows 的程序目录打开命令提示符后运行以下命令。

```cmd
codex-remote.exe --host 0.0.0.0 --port 3210 --no-open
```

| 参数 | 用途 / 默认行为 |
| --- | --- |
| `--console` | 使用传统命令行模式；默认打开桌面界面 |
| `--tray` | 启动时收起到 Windows 托盘或 Mac 菜单栏 |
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
| `CODEX_REMOTE_DESKTOP_EXE` | Windows 默认查询当前用户的安装信息，可指定桌面 EXE。Mac 可指定 `.app` 或其中 `Contents/MacOS/` 下主程序的绝对路径 |
| `TLS_CERT` | HTTPS 的 PEM 证书路径，必须与 `TLS_KEY` 同时设置；默认使用 HTTP |
| `TLS_KEY` | HTTPS 的 PEM 私钥路径 |
| `CODEX_REMOTE_RUNTIME_DIR` | 运行数据目录，默认为[主机配置目录](#开始使用)中的 `.runtime`，`cargo run` 时位于项目根目录 |

完整变量示例见 [.env.example](.env.example)。**程序不会自动读取 `.env` 文件**，请在启动终端或 Windows 环境变量中设置。在 Mac 终端中设置的变量只对从该终端启动的程序生效。通过访达打开时，建议使用连接设置或配置文件。

`codex-remote.json` 和 `.runtime/` 含口令、连接令牌及运行记录，已加入 `.gitignore`，请勿分享或提交。`.runtime/access.txt` 仅记录当前口令，修改它不会改变登录口令。

### HTTPS

同时设置 `TLS_CERT` 和 `TLS_KEY`，证书需匹配实际访问地址，并受访问设备信任。例如在 Windows 命令提示符中：

```cmd
set "TLS_CERT=C:\certs\server.crt"
set "TLS_KEY=C:\certs\server.key"
codex-remote.exe --host 192.168.1.100 --port 3210
```

启用后使用 `https://` 访问。程序不会自动签发证书。

</details>

## 使用限制

- 从 APP 或网页打开历史会话时，主机会自动尝试恢复原会话，确认共享实例已加载后即可继续发送。浏览列表不会批量恢复历史。若其他 Codex 实例正占用会话，仍可查看历史，待原实例释放后点击刷新重试。若恢复失败，也可在共享的 Codex 桌面打开该会话后再刷新。
- 未支持的工具及 MCP 表单需回到 Codex 桌面处理，并非所有桌面能力都已在网页提供。
- 网页与安卓 APP 均支持添加图片和文件、仅附件发送、预览及下载，展示等高横向图片缩略图和文件卡片。每条消息最多 8 个附件，上传、下载不设单个文件大小硬限制；超过 20 MiB 会提示，下载需二次确认。图片自动预览预算为 20 MiB，UTF-8 文本预览最多 1 MiB，其他格式下载后用对应应用查看。网页未上传的文件刷新后需重新选择；主机上传缓存在 `.runtime/uploads`，历史消息依赖该目录，请随运行数据保留。
- 文件预览读取的是主机当前文件。已删除的临时文件、失效链接和仅有云端文件编号的附件无法恢复。
- 当前面向个人使用，不提供多用户隔离，也暂不支持自动化管理。模型、思考强度和审核模式以主机提供的目录与实际保存值为准。拥有网页登录权限的人可以使用该共享连接提供的任务与文件能力。
- Windows 原生窗口与 Flutter 布局已有自动化验收。macOS 在 Apple Silicon 上通过了[隔离桌面连接](verification/macos-desktop-readonly.json)和[共享后端、登录及附件读取](verification/macos-shared-readonly.json)验证，未在 Intel Mac 上实测。两种架构均需兼容的 Codex App。
- 真机软键盘、长时间运行及桌面升级后的兼容性仍需持续验证。

## 源码构建

GitHub Actions 可同时打包 Windows EXE、macOS 通用 ZIP 和正式签名 APK。推送到 `main` 或手动触发后，可在 Actions 下载产物；推送 `v` 开头的版本标签会自动发布到 Release。配置和签名说明见 [GitHub 自动打包](docs/GitHub自动打包.md)。

各端版本统一由根目录 `VERSION` 管理。更新版本时使用 Python 3.11+ 执行 `python scripts/version.py <新版本号>`（将占位符替换为目标版本），脚本会同步主机、安卓、网页及锁文件，并自动维护安卓内部构建编号；发布前执行 `python scripts/version.py --check`。

### macOS

安装 Xcode Command Line Tools 和 Rust 1.89+（含 rustup）。项目已包含 `public/`，可直接在仓库根目录测试和打包。若修改了 `web/`，请先执行下方 Windows 步骤中的三条 npm 命令以更新网页。

```bash
rustup target add aarch64-apple-darwin x86_64-apple-darwin
cargo test --all-targets --locked
bash scripts/package-macos.sh
```

生成 `dist/Codex Remote.app` 和 `dist/codex-remote-macos-universal.zip`。仅本机开发可用 `cargo run --locked -- --check` 检查桌面安装，再用 `cargo run --locked` 打开控制台。开发版读取项目根目录的配置。打包的应用与独立分发的 Mac 二进制共用 `~/Library/Application Support/Codex Remote/`。

### Windows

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

### 项目目录

| 目录 | 内容 |
| --- | --- |
| `src/` | Rust 主机与共享桥接、HTTP 接口、鉴权、Win32 和 AppKit 界面 |
| `APP/` | Flutter 安卓客户端、构建说明与协议测试 |
| `web/` | React + TypeScript 网页源码、组件与测试 |
| `public/` | 网页构建产物，供 Rust 内嵌，不应直接手改 |
| `tests/`、`examples/` | 集成测试、共享后端与桌面连接验证 |
| `verification/windows-gui/` | Windows 启动、单实例唤回和托盘现场验收工具 |
| `docs/` | 流程、实现与验收记录 |

网页开发与测试替身见[网页工作台](web/README.md)，安卓构建与签名见[安卓客户端](APP/README.md)。Windows 现场验收步骤见[GUI 验收工具](verification/windows-gui/README.md)。

## 反馈与参与

提交问题时，请说明 Windows 或 macOS 版本、Codex App 版本、使用的构建版本或提交、复现步骤及预期结果。日志和截图请移除登录口令、URL token、连接令牌、会话正文及私人文件路径。

修改代码时，请说明行为变化并运行相关测试；修改网页后验证类型检查、生产构建及手机布局，修改桌面 GUI 后检查启动、托盘或菜单栏和窗口恢复。验收记录说明已覆盖和仍待验证的边界。

## 相关文档

- [安卓客户端](APP/README.md)：扫码、多主机、Plan、额度、附件及 APK 构建。
- [更新 EXE 时保留 Codex 运行](docs/EXE更新不退出Codex.md)：升级步骤、桥接缓存与兼容指纹。
- [整体流程图](docs/整体流程图.md)：GUI 启动、进程、共享连接和数据归属。
- [Windows GUI 验收](verification/windows-gui/README.md)：启动、单实例唤回与托盘工具。
- [验收记录](docs/首版验收记录.md)：自动回归、真实联调及未覆盖的边界。
- [GitHub 自动打包](docs/GitHub自动打包.md)：Windows EXE、macOS 通用包、正式签名 APK 与发布配置。
- [开源接入参考](docs/开源接入参考.md)：连接设计来源和固定提交记录。
- [网页工作台](web/README.md)：前端开发与页面验证。

## 许可证

本项目采用 [MIT License](LICENSE)。第三方组件和素材保留各自的许可证与版权声明，界面设计来源及相关许可见 [第三方声明](APP/THIRD_PARTY_NOTICES.md)。
