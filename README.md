<p align="center">
  <b>简体中文</b> · <a href="README.en.md">English</a>
</p>

<p align="center">
  <img src="assets/brand/readme-logo.png" width="104" height="104" alt="Codex Remote 像素天线">
</p>

<h1 align="center">Codex Remote</h1>

<p align="center">
  <strong>用鸿蒙、安卓设备或另一台 Windows 电脑继续 Codex 会话</strong><br>
  连接运行 Codex 的 Windows 电脑或 Mac，随时查看进度、追加要求、核对改动和处理审批。
</p>

<p align="center">
  <img alt="Android 7.0+ ARM64" src="https://img.shields.io/badge/Android_7.0%2B-ARM64-6552ED?style=flat&logo=android&logoColor=white&labelColor=302B4A">
  <img alt="Windows x64" src="https://img.shields.io/badge/Windows-x64-6552ED?style=flat&labelColor=302B4A">
  <img alt="macOS 13+" src="https://img.shields.io/badge/macOS-13%2B-6552ED?style=flat&logo=apple&logoColor=white&labelColor=302B4A">
  <a href="LICENSE"><img alt="MIT License" src="https://img.shields.io/badge/License-MIT-6552ED?style=flat&labelColor=302B4A"></a>
</p>

<p align="center">
  <a href="https://github.com/lunix1024/codex-remote/releases">下载安装</a> · <a href="#开始使用">开始使用</a> · <a href="#功能一览">手机功能</a> · <a href="#桌面端使用">桌面端使用</a> · <a href="#常见问题">常见问题</a>
</p>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/assets/screenshots/overview-dark.png">
    <img src="docs/assets/screenshots/overview-light.png" width="100%" alt="Mac 主机显示连接二维码，安卓手机按状态展示同一台电脑上的会话">
  </picture>
</p>

<p align="center">
  <sub>电脑端与手机端原型预览。图中二维码仅作演示，连接时请扫描自己电脑上的二维码。 <a href="docs/assets/screenshots/README.md">图片来源</a></sub><br>
  <sub>社区开发的个人工具，与 OpenAI 无隶属关系。</sub>
</p>

## 开始使用

从 [GitHub Releases](https://github.com/lunix1024/codex-remote/releases) 下载主机程序和同版本客户端。运行 Codex 的电脑用主机包，远程操作的手机或另一台 Windows 电脑用客户端。开发版可从 [GitHub Actions](https://github.com/lunix1024/codex-remote/actions) 获取，也可以[从源码构建](#源码构建)。

电脑需要安装并登录兼容的 Codex App。安卓客户端需要 **Android 7.0（API 24）及以上，支持 ARM64（arm64-v8a）**。主机使用 Codex App 自带的后端，无需单独安装 Codex CLI。

**鸿蒙手机和平板**可使用 [HarmonyOS 原生客户端](HarmonyOS/README.md)，最低支持 HarmonyOS 5.0.5（API 17）。GitHub 提供未签名的 Release HAP，真机安装前需要自行签名。首次单独发布的 [鸿蒙 1.0.0（10002）](https://github.com/lunix1024/codex-remote/releases/tag/harmonyos-v1.0.0-10002) 仍可下载。

| 主机 | 安装方式 | 配置与数据目录 |
| --- | --- | --- |
| Windows x64 | 将 `codex-remote.exe` 放在固定目录 | `%APPDATA%\Codex Remote\` |
| macOS 13 及以上 | 解压 `codex-remote-macos-universal.zip`，将 `Codex Remote.app` 拖到“应用程序” | `~/Library/Application Support/Codex Remote/` |

| 客户端 | 下载与连接 |
| --- | --- |
| Windows x64 | 完整解压 `codex-remote-client-windows-x64.zip`，运行 `codex_remote_client.exe`，粘贴主机连接链接 |
| Android 7.0+ ARM64 | 安装 `codex-remote-client.apk`，扫码或粘贴主机连接链接 |
| HarmonyOS 5.0.5+ | 下载 `codex-remote-client-harmonyos-unsigned.hap`，[签名并安装](HarmonyOS/README.md#安装和签名)后扫码或手动连接 |

Mac 通用包包含 Apple Silicon 和 Intel 两种架构，已在 Apple Silicon 上验证。GitHub 下载包采用临时签名（ad hoc），未经 Apple 公证，升级后可能再次询问文件访问权限。经常在本机更新时，建议[用固定证书从源码构建](#macos)。

1. **准备电脑。** 首次连接时可能需要重启 Codex App。**如果 Mac 上的 Codex 集成在 ChatGPT 中，确认重启会关闭整个 ChatGPT 应用。** 请先完成或停止正在执行的任务。
2. **启动主机。** 双击 `codex-remote.exe` 或 `Codex Remote.app`，等待“服务已就绪”。若需要重启桌面，程序会先征求确认，见[连接状态](#连接状态)。
3. **选择地址。** 在同一局域网内，选择主机的局域网地址。跨网访问时，[推荐用 Tailscale 或 EasyTier 组网](#手机与远程访问)，然后选择主机的虚拟 IPv4 地址。点击扫码框显示二维码，再点一次可放大。
4. **连接客户端。** 在安卓 App 点击“扫码连接”，扫描主机窗口里的二维码。使用 Windows 客户端时，复制主机的连接链接，粘贴到“主机地址”后点击“连接主机”。连接成功后，客户端会记住这台电脑，下次启动时尝试自动连接。

添加另一台电脑时，进入“主机 → 扫码添加”。如果已连接其他主机，请核对目标后点击“连接并切换”。更新已有连接时，点开已保存的电脑，选择“重新扫码”。

也可点击电脑上的“复制连接链接”，粘贴到 App 的“主机地址”，自动提取地址和访问口令。手动填写时，可在 `.runtime/access.txt` 查看当前口令。全新安装的 `.runtime/` 位于上表的用户目录，升级时会[沿用原有运行目录](#更新程序)。

主机默认监听所有 IPv4 网卡的 `3210` 端口，提供 HarmonyOS、Android 和 Windows 客户端使用的 API。

<a id="可以做什么"></a>

## 功能一览

在手机上打开电脑里正在进行的会话，就能看到最新回复和执行进度。返回列表时，电脑上的任务会继续运行。

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/assets/screenshots/android-dark.png">
    <img src="docs/assets/screenshots/android-light.png" width="100%" alt="手机原型从左到右展示会话筛选、对话里的文件改动和命令审批">
  </picture>
</p>

<p align="center"><sub>安卓交互原型 · 会话筛选 · 实时查看文件改动 · 命令审批</sub></p>

| 手机入口 | 可以做什么 |
| --- | --- |
| **会话** | 按标题搜索，按项目或状态筛选。“待处理”包括待审批、待补充信息和结果待确认等会话。状态筛选只统计已加载的会话 |
| **项目** | 按电脑上的目录查看会话，选择“无项目”，或从电脑已有文件夹添加项目 |
| **＋** | 选择主机、项目和会话偏好，确认后新建会话 |
| **主机** | 扫码或手动添加电脑，编辑、切换或删除连接。凭据保存在系统安全存储中，一次连接一台电脑 |
| **设置** | 查看账户额度和归档会话，选择浅色、深色或跟随系统 |

**进入对话后**

- **跟进任务**　展开执行过程和文件改动，任务运行时可以追加要求或停止任务。完成后的未读标记按主机和会话保存在手机上。
- **填入建议**　桌面 Codex 为当前会话生成下一句建议后，点输入框上方的「填入」或在输入框中按 Tab，编辑后再发送。手机只复用桌面的结果，不额外请求模型。需要同步更新主机、桌面桥接和客户端。
- **回答问题**　在「待处理」里打开标为「待回复」的会话，点输入框上方的「回答问题」，输入文字或选择选项后提交。异步提问需要主机和手机 APP 同步更新。
- **处理审批**　先核对命令、申请原因和工作目录，再决定是否允许。直接返回会保留待审批状态。手机也能处理文件和权限请求，或回答补充问题。
- **调整偏好**　点击输入框旁的模型摘要，选择模型和审核权限。左右滑动或点按刻度可切换该模型支持的全部思考强度。选用 Plan 模式后，可先查看计划，再在同一会话里开始执行。
- **加快响应**　新建或编辑会话时，支持的模型可开启 Fast 模式。Fast 可与 Plan 同时使用，可能消耗更多额度。
- **查看附件**　每条消息最多可附带 8 个文件，支持预览图片和文本、另存原件。宽屏可同时查看会话列表和对话内容。

<details>
<summary>查看安卓 App 实际界面 · 主机管理、新建会话和深色对话</summary>

<p align="center">
  <img src="docs/assets/screenshots/mobile-hosts.png" width="31%" alt="管理已保存的电脑，扫码或手动添加主机">
  &ensp;
  <img src="docs/assets/screenshots/mobile-new.png" width="31%" alt="选择主机、项目和会话偏好，开始新会话">
  &ensp;
  <img src="docs/assets/screenshots/mobile-chat-dark.png" width="31%" alt="深色对话中的文件改动与测试进度">
</p>

</details>

可用选项取决于主机及 Codex App 实验性的 app-server 支持。使用 Fast 或 Plan 模式时，请同步更新主机和 App。详见[安卓客户端指南](APP/README.md)和[使用限制](#使用限制)。

## 桌面端使用

主窗口左侧显示电脑名称、服务状态和启停操作。右侧显示连接二维码、地址下拉框和“复制连接链接”。服务停止后二维码会收起，点击“启动服务”即可重新连接。

每次启动主机程序时，连接二维码默认隐藏。点击扫码框或右上角的眼睛即可显示，点击已显示的二维码可放大。要再次隐藏，点击眼睛。切换地址或重启服务会保留当前的显示或隐藏状态，二维码始终对应最新选择的地址。隐藏时仍可复制连接链接，链接中包含访问口令，请勿分享。

点击右上角“设置”，进入[偏好设置](docs/assets/screenshots/host-preferences.png)可切换浅色、[深色](docs/assets/screenshots/host-connection-dark.png)或跟随系统，管理登录自启动或退出程序。进入“连接配置”可更改监听地址、端口和口令。进入[附件管理](#附件管理)可查看和清理本机上的上传文件。

**Mac** 关闭窗口或点击“收起到菜单栏”后，在菜单栏的 Codex Remote 图标中选择“显示连接窗口”即可恢复。要完整退出主机，选择“退出 Codex Remote”或按 `⌘Q`。

| 操作 | 结果 | 对电脑任务的影响 |
| --- | --- | --- |
| Windows 关闭窗口、最小化或“收起到托盘” | 窗口隐藏，主机服务继续运行 | 任务继续 |
| Windows 点击托盘图标，或再次打开同一份 EXE | 恢复已有窗口 | 任务继续 |
| “停止服务” | 断开手机连接，桌面窗口保留，可再次启动服务 | Codex App 与任务继续 |
| “退出程序”或“退出 Codex Remote” | 退出主机程序，托盘或菜单栏图标消失 | Codex App 与任务继续 |
| “保存并重启服务” | 保存配置并重新启动主机服务，手机短暂断开 | Codex App 与任务继续 |
| 修复或更新时“确认重启” | Windows 立即强制结束并重启桌面应用，Mac 请求正常退出后重启 | **可能中断任务或丢失未保存内容，请先保存工作** |

### 远程收发 Dot 消息（Windows 和 macOS 主机，实验功能）

在 Windows 或 Mac 主机的「偏好设置」开启「允许远程查看 Dot」。需要发消息时，再开启「允许远程发送 Dot 消息」。在客户端「会话」页点主机名旁的 **Dot**，即可查看主对话、发送文字并实时看到回复。修改权限后请重新打开对话。

两个开关默认关闭，**开启发送后，所有能登录主机的客户端都可以代表你向 Dot 发消息**。关闭查看会同时撤销发送。每台主机同时限一个 Dot 页面，打开可能更新已读状态。仅同步终端最近可见的文字，退出或切后台即停止。发送结果不确定时请先核对记录，应用不会自动重发。

需要桌面应用内置的 Codex 支持 `tui_dots`，且当前账号已开通 Dot。无需另装 CLI 或重新登录。[查看使用说明和验证记录](docs/Dot对话接入方案.md)

### 附件管理

Mac 和 Windows 主机服务就绪后，打开 **设置 → 附件管理**，可查看客户端上传到这台电脑的附件数量和文件总大小。点击“刷新”重新统计，点击“打开文件夹”查看本机的 `.runtime/uploads` 目录。

- **永久保留**是默认选项。升级后，已有附件也按此设置保留。
- **自动清理**可选 7 天、30 天或 90 天，从上传时算起。确认后立即清理到期附件，以后每次启动服务时检查一次，运行期间每 24 小时再检查一次。切回永久保留即可关闭，无需重启。
- **手动清理**会在确认后删除本次统计中可清理的全部附件，包括尚未到期的文件，不改变保留期限。

两种清理都会跳过正在执行任务或状态无法确认的会话，以及异常记录。删除前，主机会分块读取文件，核对上传时保存的 SHA-256 摘要。文件无法读取、摘要缺失或内容不匹配时，文件和上传记录都会保留。刷新统计时无需读取文件内容。

清理只影响主机上的上传副本，保留聊天记录、项目文件和客户端原件。**删除无法撤销，历史消息中的附件可能无法再打开。** 需要留存的文件请先另存到上传目录以外。

### 开机启动

Windows 在“偏好设置”中开启“开机启动”，当前用户登录 Windows 后自动运行并收起到托盘，无需管理员权限。关闭同一开关即可取消。请保留 EXE 的固定路径，移动程序后重新开启此设置。

Mac 在 `Codex Remote.app` 的偏好设置中开启“登录时打开”。若显示“待批准”，按提示在系统设置中允许该登录项。独立二进制不显示这个选项。

登录自启动和手动打开主机共用当前用户的连接配置。登录启动项不保存口令。

<a id="配置"></a>

### 修改连接配置

1. 在主窗口点击“设置”，选择“连接配置”。
2. 修改监听地址、端口或固定访问口令。
3. 点击“保存并重启服务”，等待配置生效。

| 连接配置 | 默认值 | 填写说明 |
| --- | --- | --- |
| 监听地址 | `0.0.0.0` | 填写主机名或 IP 地址。默认监听所有 IPv4 网卡。只允许本机连接时填 `127.0.0.1` |
| 端口 | `3210` | 填写 `1–65535` 之间的整数 |
| 固定访问口令 | 留空 | 固定口令长度为 12–512 个 UTF-16 代码单元，保留空格和特殊字符 |

口令留空时，每次启动服务都会生成新口令，需重新扫码或更新手机保存的口令。固定口令未变时，App 会尝试自动认证。

这三项设置只在主机窗口中修改。校验或保存失败时会保留输入。

<details>
<summary>查看 Windows 连接配置原型</summary>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/assets/screenshots/connection-settings-dark.png">
    <img src="docs/assets/screenshots/connection-settings-light.png" width="100%" alt="Windows 连接配置原型，可编辑监听地址、端口和固定访问口令">
  </picture>
</p>

</details>

## 更新与排障

### 更新程序

1. 在 Windows 的偏好设置或托盘菜单中选择“退出程序”，在 Mac 菜单栏中选择“退出 Codex Remote”。**关闭窗口后主机仍在运行。**
2. Windows 在原位置替换 `codex-remote.exe`。Mac 解压新版 ZIP，替换“应用程序”中的 `Codex Remote.app`。保留原有配置和 `.runtime/`。
3. 打开新版主机，等待服务就绪。手机按当前口令自动认证，或重新扫码。

**首次升级**时，主机优先使用[当前用户目录](#开始使用)中的配置。如果这里还没有配置，主机会从旧版 EXE 旁或开发版项目根目录复制有效的监听地址、端口和固定口令，并保留原文件。已有的自定义地址也会复制到用户目录。为保留共享连接和历史附件，主机会继续使用原位置的 `.runtime/`。

如果以前使用启动参数或环境变量指定连接信息，请在[连接配置](#修改连接配置)中重新设置，并移除快捷方式中的旧参数。

旧设置无法导入或新设置损坏时，服务会暂停启动。打开“连接配置”，核对窗口中的默认值，按需重新填写固定口令，再点“保存并重启服务”。取消保存会保留原始数据。

旧版本若设置为仅运行诊断，升级后首次打开主机会显示“服务已停止”。点击“启动服务”即可连接。

桥接兼容指纹相同时直接复用共享连接。若旧桥接可用，主机会提示可选的连接更新，稍后再操作也能继续使用原连接。确认更新会重启桌面应用，请在空闲时操作。单独修改界面、主机接口或版本号不会要求桥接更新。

从仍占用主 EXE 的早期版本迁移时，需要先退出旧主机程序和 Codex 一次。缓存、指纹与迁移细节见[更新 EXE 时保留 Codex 运行](docs/EXE更新不退出Codex.md)。

### 从手机恢复 Codex

在 Mac 或 Windows 主机上打开 **设置 → 偏好设置 → 允许远程修复 Codex**。默认关闭，变更立即生效。开启后，**所有能登录这台主机的客户端**都可以在连接故障时申请修复。请保管好口令和二维码，跨网使用 HTTPS 或加密组网。主机和客户端都需要更新。

- **主机在线、桌面离线**时，手机仍能登录并查看诊断。主机会自动重连并查找可复用的共享连接，找到后无需操作。正常连接、短暂掉线或无法核验程序时都不提供重启按钮。
- 主机连续两次确认故障后，桌面已退出时可点 **启动 Codex**，仍在运行但无法共享时可点 **一键修复**。重启需再次确认。**Windows 会立即强制结束桌面进程**，Mac 会请求正常退出。集成 Codex 的 ChatGPT 会整个退出，可能中断任务或丢失未保存的内容。
- 修复只操作桌面应用，保留手机登录、当前会话和草稿，不重发消息或审批。主机每次执行前都会复检，同时只处理一个请求。
- 电脑关机、休眠、网络不可达或 Codex Remote 服务已停止时无法远程修复。访问口令失效或桌面账号需要登录时，请更新口令或在电脑上登录。

### 连接状态

**Mac** 自动查找 `/Applications` 和 `~/Applications` 中的 `Codex.app` 或集成 Codex 的 `ChatGPT.app`。桌面包标识须为 `com.openai.codex`，且包含内置后端。自定义安装位置见[高级部署](#高级部署)。

需要打开新桌面时，主机会先向 `https://chatgpt.com/` 发送一次不带账号或 Cookie 的 HTTPS HEAD 请求。未连通时短暂等待并重试一次，仍不可用也会通过 macOS 系统启动桌面。复用共享连接时跳过这一步。

服务就绪后，主机会在后台通过现有连接检查一次桌面登录状态。若出现“查看桌面提示”，手机仍可扫码。遇到账号超时或工作区路由异常，请检查网络后尝试在 ChatGPT 中选择“文件 → 新建窗口”。如需完整重启，等任务结束后停止服务，按 `⌘Q` 退出 ChatGPT，再从主机启动服务。单独重启服务会复用已有共享桌面。

未开启远程修复时，若现有桌面需要重启，Mac 会提示在本机确认。默认保留当前桌面。确认后仅请求目标应用正常退出。若无响应，请在任务结束后手动退出桌面，再点击“启动服务”。

**Windows** 在主窗口显示连接进度。打开新桌面时，主机优先使用经核验的 Microsoft Store 包专用执行别名，保留 ChatGPT 的应用包身份和本地共享连接。没有匹配别名时沿用已校验的桌面 EXE。

在本机修复、更新连接或从客户端远程修复时，点击 **确认重启** 会立即强制结束当前 Windows 登录会话中、与已核验安装路径一致的 Codex 或 ChatGPT 桌面进程。请先保存工作。主机只处理本轮核验过的进程，保留其他路径下的同名程序。系统确认退出后，主机会重新打开桌面并恢复共享连接。如果权限不足、仍有进程未退出或出现新实例，主机会停止本轮重启。

冷启动前会使用 Windows 系统代理向 `https://chatgpt.com/` 发送匿名 HEAD 请求。失败时重试一次，最多等待约 5.8 秒，离线仍可启动。复用现有共享连接会跳过网络检查。服务就绪后，主机通过现有连接在后台检查一次账号状态。若二维码上方提示登录、账号超时或工作区路由异常，按提示检查登录、网络和代理，然后在 ChatGPT 中新建窗口。手机仍可扫码连接。

| 状态或提示 | 如何处理 |
| --- | --- |
| 正在准备连接 | 等待安装与共享连接检查完成 |
| 服务已就绪 | 选择地址并扫码；有“更新连接”时表示可选更新，当前连接仍可用 |
| 连接需要修复 | 查看原因，点击“一键修复”；监听配置错误可进入“连接配置” |
| 修复前请确认 | 确认任务可以中断后点击“确认重启”，或“取消”保留当前桌面 |
| 正在修复连接 | 等待检查或重启完成，避免反复点击 |
| 服务已停止 | 点击“启动服务”恢复手机连接 |

无法核验进程路径或权限时，可在主窗口选择“查看问题详情”，按提示检查安装位置和访问权限后重试。旧版启动冲突的原因与处理见[启动兼容修复记录](docs/Codex更新后启动失败修复.md)。

## 常见问题

**手机选了「无项目」，电脑续聊时却提示「选择一个项目以继续」？**

旧版主机可能沿用 macOS 的 `/` 或 Windows 的 `WindowsApps` 安装目录。前者可能触发“选择一个项目以继续”，后者还可能在桌面应用升级后消失。更新电脑上的 Codex Remote 后，新建的无项目会话使用独立的 `Documents/Codex/日期/remote-随机编号` 目录。旧会话不会自动迁移，点会话标题可查看实际工作目录。

**Windows 上的文档目录已重定向到 OneDrive，或给桌面设置了自定义目录怎么办？**

默认安装时，主机使用 `%USERPROFILE%\Documents\Codex`。桌面能通过这个路径格式识别无项目会话。主机不会自动跟随系统文档重定向，也不会改用依赖桌面私有标记的自定义目录。如果路径经过目录联接、符号链接或云盘重解析点，主机会在创建会话前停止。此时可以选择已有的本机项目，无需更改系统权限或移动文档。

**双击后没有新窗口，手机却还能连接？**

主机可能仍在后台运行。Windows 点击托盘图标或再次打开同一份 EXE。Mac 在菜单栏的 Codex Remote 图标中选择“显示连接窗口”。更新文件前请完整退出主机。

**二维码能显示，手机却连不上？**

二维码按选中的地址生成，不判断网络可达性，`127.0.0.1`、`localhost` 和 IPv6 回环地址也会显示。手机上的回环地址指向手机自身。直接连接电脑时应选择手机可达的局域网或 VPN 地址，并检查防火墙。Mac 用户还可检查是否允许 Codex Remote 访问本地网络。转发场景使用实际对外地址，见[手机与远程访问](#手机与远程访问)。

**保存后配置或口令没有变化？**

在“设置 → 连接配置”中确认已点击“保存并重启服务”。等待“服务已就绪”，重新复制连接链接或扫码。`.runtime/access.txt` 只记录当前口令，修改它不会更改设置。

**重启服务后还要重新扫码吗？**

随机口令变化后需要重新扫码或更新口令；固定口令未变时，APP 会先尝试自动认证。地址改变、口令被拒绝或网络不可达时，按连接页面提示处理。重启主机服务与重启 Codex App 的影响见[桌面端使用](#桌面端使用)。

**直接打开的 Codex App 无法共享？**

共享连接由本程序准备。请通过 Codex Remote 启动或修复连接；若需要重启已有独立桌面，程序会说明影响并等待确认。

## 手机与远程访问

**跨网访问首选 Tailscale 或 EasyTier 组网。** 手机使用移动数据或其他 Wi-Fi 时，可以通过主机的虚拟 IP 连接，无需将 Codex Remote 的端口开放到公网。客户端无法加入虚拟网络或需要公网域名时，再考虑 Nginx + FRP。

Codex Remote 不会自动配置组网工具、防火墙或端口转发。访问口令用于鉴权，HTTP 本身不加密。跨公网访问请使用加密的虚拟网络或 HTTPS。单纯转发 TCP 不会自动启用 HTTPS。证书设置见[高级部署](#高级部署)。请勿分享带访问口令的二维码或链接。

### 推荐：使用 Tailscale 或 EasyTier 组网

1. **加入同一虚拟网络。** 在主机和客户端设备上安装同一种组网工具。使用 [Tailscale](https://tailscale.com/docs/how-to/connect-to-devices) 时，两端加入同一个 tailnet。使用 [EasyTier](https://easytier.cn/guide/network/quick-networking.html) 时，两端使用相同的网络名称和网络密码，并保持加密开启。
2. **选择主机的虚拟 IPv4 地址。** 在组网工具中查看主机的虚拟 IP，再从 Codex Remote 主机窗口的地址下拉框中选中它。若列表中没有该地址，可用“自定义地址”填写完整地址，例如 `http://100.101.102.103:3210`。请按实际 IP、端口和协议替换。
3. **连接并验证。** 保持两端组网工具在线，安卓手机扫码连接，Windows 客户端粘贴连接链接。手机可关闭 Wi-Fi，切换到移动数据后打开会话，验证跨网访问。

主机默认监听 `0.0.0.0:3210`，覆盖所有 IPv4 网卡。若之前按 FRP 示例只监听 `127.0.0.1`，请在[连接配置](#修改连接配置)中改为主机的虚拟 IPv4 地址或恢复默认监听。“自定义地址”只更新二维码和连接链接，不会改变监听地址。若仍连不上，检查组网访问规则和主机防火墙是否允许客户端访问主机的 TCP 端口（默认 `3210`）。

### 备选：公网转发

使用内网映射、端口转发或 HTTPS 反向代理时，从地址下拉框选择“自定义地址”，填写客户端实际访问的完整地址，例如 `https://remote.example.com:8443`，再点击“保存并使用”（Mac 上为“保存”）。对外端口可以与本机监听端口不同。保存后立即更新二维码与复制链接，无需重启服务。本机候选地址仍保留在下拉框中，可随时切换。

自定义地址保存在[当前用户目录](#开始使用)，只记录服务根地址，不保存访问口令。下次打开主机默认选用该地址。服务重启后自动使用本轮口令重建链接；粘贴已有登录链接时会移除其中的旧口令。App 从服务根地址访问 `/api/` 下的接口。反向代理需保留接口路径，不支持 `/codex/` 等额外前缀。

#### 公网访问示例：Nginx + FRP

本例需要一台公网服务器、解析到该服务器的域名，以及保持运行的 Windows 主机。Nginx 与 `frps` 运行在同一台公网服务器，`frpc`、Codex Remote 与 Codex App 运行在同一台 Windows 主机。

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

<a id="高级配置"></a>

## 高级部署

监听地址、端口和固定访问口令统一在[连接配置](#修改连接配置)中管理。已有部署可继续使用以下环境变量。

| 环境变量 | 用途 |
| --- | --- |
| `TLS_CERT`、`TLS_KEY` | 同时指定 PEM 证书和私钥路径以启用 HTTPS。证书需匹配访问地址并受手机信任 |
| `CODEX_REMOTE_DESKTOP_EXE` | 指定 Codex 桌面应用的绝对路径。Windows 使用 EXE，Mac 使用 `.app` 或包内主程序 |
| `CODEX_REMOTE_RUNTIME_DIR` | 指定运行数据目录，默认位置见[开始使用](#开始使用) |

主机配置和运行数据可能包含口令、连接令牌及运行记录，请勿分享或提交。

## 使用限制

- 从 App 打开历史会话时，主机会自动尝试恢复原会话，确认共享实例已加载后即可继续发送。浏览列表不会批量恢复历史。若其他 Codex 实例正占用会话，仍可查看历史，待原实例释放后点击刷新重试。若恢复失败，也可在共享的 Codex 桌面打开该会话后再刷新。
- App 未支持的工具及 MCP 表单需回到 Codex 桌面处理。
- 安卓和 Windows 客户端支持添加图片和文件、仅附件发送、预览及下载。Windows 支持从资源管理器复制文件后粘贴到输入框。每条消息最多 8 个附件，上传、下载不设单个文件大小硬限制。超过 20 MiB 会提示，下载需二次确认。图片自动预览预算为 20 MiB，UTF-8 文本预览最多 1 MiB，其他格式下载后用对应应用查看。主机上传缓存在 `.runtime/uploads`，默认永久保留，详见[附件管理](#附件管理)。
- 打开附件后，顶部显示文件名、类型和已知大小，底部提供可用操作。点「下载原件」后，底栏显示进度条、百分比和已下载量 / 总大小。总大小未知时只显示已下载量。下载校验完成后，在系统对话框中选择保存位置。
- 安卓、鸿蒙和 Windows 客户端打开主机上的 `.html` 或 `.htm` 附件后，点击「在浏览器中预览」即可查看网页，无需另存。主机和客户端均需支持此功能。支持不超过 20 MiB 的 UTF-8 单文件网页，可运行内嵌脚本，显示内嵌样式和图片。外部资源和同目录文件不会一起加载。1 MiB 以内还可点「查看源码」。
- 网页预览使用单独的一次性 Token，10 分钟内有效，只能查看点击时的文件快照，请勿转发链接。已打开的标签页可在 30 分钟内刷新续期，每次成功后重新计时。刷新不会读取主机上的新版本。要查看文件更新，或链接失效、快照被回收时，请从客户端重新预览。注销原会话后无法续期。
- 文件预览读取的是主机当前文件。已删除的临时文件、失效链接和仅有云端文件编号的附件无法恢复。
- 当前面向个人使用，不提供多用户隔离，也暂不支持自动化管理。模型、思考强度和审核模式以主机提供的目录与实际保存值为准。能通过主机鉴权的人可以使用该共享连接提供的任务与文件能力。
- Windows 原生窗口与 Flutter 布局已有自动化验收。macOS 在 Apple Silicon 上通过了[隔离桌面连接](verification/macos-desktop-readonly.json)和[共享后端、登录及附件读取](verification/macos-shared-readonly.json)验证，未在 Intel Mac 上实测。两种架构均需兼容的 Codex App。
- 真机软键盘、长时间运行及桌面升级后的兼容性仍需持续验证。

## 源码构建

GitHub Actions 支持手动构建和版本标签发布。手动构建的安装包可在 Actions 下载。推送 `v` 开头的版本标签后，Windows 主机 EXE、macOS 通用主机 ZIP、Windows 便携客户端 ZIP、正式签名 APK 和未签名鸿蒙 HAP 五项构建全部成功才会发布到同一个 GitHub Release。配置和签名说明见 [GitHub 自动打包](docs/GitHub自动打包.md)。

各端版本统一由根目录 `VERSION` 管理。更新版本时使用 Python 3.11+ 执行 `python scripts/version.py <新版本号>`（将占位符替换为目标版本），脚本会同步主机、Flutter、鸿蒙清单及 Cargo 锁文件，分别递增安卓和鸿蒙的内部构建编号。发布前执行 `python scripts/version.py --check`。

### macOS

安装 Xcode Command Line Tools 和 Rust 1.89+（含 rustup），在仓库根目录测试和打包。

```bash
rustup target add aarch64-apple-darwin x86_64-apple-darwin
cargo test --all-targets --locked
# 每台 Mac 只需初始化一次，后续更新直接运行打包脚本。
bash scripts/setup-macos-signing.sh
bash scripts/package-macos.sh
```

初始化脚本在登录钥匙串中创建专用自签名证书和不可导出的私钥，仅将证书指纹写入 `~/.config/codex-remote/macos-signing-identity`。首次签名时，钥匙串可能请求确认 `codesign` 使用该私钥。已有证书可跳过初始化，将 `MACOS_SIGNING_IDENTITY` 设为 `security find-identity -p codesigning` 列出的 40 位指纹。找不到指定身份时停止打包。

打包生成 `dist/Codex Remote.app` 和 `dist/codex-remote-macos-universal.zip`。等任务结束，完全退出 Codex Remote 和正在使用的 ChatGPT 或 Codex，替换「应用程序」中的应用再打开。首次换签时若 macOS 询问访问「文稿」，可在「系统设置 → 隐私与安全 → 文件和文件夹」中允许相应应用访问。

后续更新请沿用同一证书，避免混用 GitHub 下载包。可执行 `bash scripts/test-macos-signing.sh "/Applications/Codex Remote.app" "dist/Codex Remote.app"` 检查新旧两版的签名能否互认。本机开发可用 `cargo run --locked` 打开主机窗口。开发版和发布版共用[当前用户目录](#开始使用)中的连接配置。

### Windows

在 Windows 上安装 Rust 1.89+ 的 MSVC 工具链、Visual Studio Build Tools 的 C++ 构建工具和 Windows SDK，然后在项目根目录执行以下命令。

```cmd
cargo test --all-targets --locked
cargo build --release --locked
copy /Y target\release\codex-remote.exe codex-remote.exe
```

完成后双击根目录的 `codex-remote.exe` 即可运行。构建所用工具无需安装在手机或其他访问设备上。

### 项目目录

| 目录 | 内容 |
| --- | --- |
| `src/` | Rust 主机与共享桥接、HTTP 接口、鉴权、Win32 和 AppKit 界面 |
| `APP/` | Flutter 安卓与 Windows 客户端、构建说明与协议测试 |
| `tests/`、`examples/` | 集成测试、共享后端与桌面连接验证 |
| `verification/windows-gui/` | Windows 启动、单实例唤回和托盘现场验收工具 |
| `docs/` | 流程、实现与验收记录 |

安卓构建与签名见[安卓客户端](APP/README.md)。Windows 现场验收步骤见[GUI 验收工具](verification/windows-gui/README.md)。

## 反馈与参与

提交问题时，请说明 Windows 或 macOS 版本、Codex App 版本、使用的构建版本或提交、复现步骤及预期结果。日志和截图请移除登录口令、URL token、连接令牌、会话正文及私人文件路径。

修改代码时，请说明行为变化并运行相关测试。修改桌面 GUI 后检查启动、托盘或菜单栏和窗口恢复。修改安卓界面后检查手机布局和连接流程。验收记录说明已覆盖和仍待验证的边界。

## 相关文档

- [安卓客户端](APP/README.md)：扫码、多主机、Plan、额度、附件及 APK 构建。
- [更新 EXE 时保留 Codex 运行](docs/EXE更新不退出Codex.md)：升级步骤、桥接缓存与兼容指纹。
- [整体流程图](docs/整体流程图.md)：GUI 启动、进程、共享连接和数据归属。
- [Windows GUI 验收](verification/windows-gui/README.md)：启动、单实例唤回与托盘工具。
- [验收记录](docs/首版验收记录.md)：自动回归、真实联调及未覆盖的边界。
- [GitHub 自动打包](docs/GitHub自动打包.md)：Windows 和 macOS 主机、Windows 和安卓客户端的打包与发布配置。
- [开源接入参考](docs/开源接入参考.md)：连接设计来源和固定提交记录。

## 许可证

本项目采用 [MIT License](LICENSE)。第三方组件和素材保留各自的许可证与版权声明，界面设计来源及相关许可见 [第三方声明](APP/THIRD_PARTY_NOTICES.md)。
