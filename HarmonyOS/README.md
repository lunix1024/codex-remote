# 会话接力 · HarmonyOS

「会话接力」是[本开源项目](https://github.com/lunix1024/codex-remote)的鸿蒙客户端，需配合 Windows 或 Mac 上的主机程序使用。在[下载页](https://github.com/lunix1024/codex-remote/releases/latest)选择「主机」一栏，按[首次连接说明](../README.md#开始使用)准备电脑。手机连接页底部的「开源项目」也能直接打开仓库。

客户端用 ArkTS 和 ArkUI 实现，面向手机和平板，直接连接仓库中的 Rust 主机。运行和构建均不依赖 Flutter、Dart 或 WebView。

版本号跟随仓库根目录的 [VERSION](../VERSION)。本分支用于华为应用市场送审。[GitHub Releases](https://github.com/lunix1024/codex-remote/releases) 提供的是主干的 Codex Remote 未签名 HAP，真机安装请先阅读[安装和签名](#安装和签名)。

已用华为 HarmonyOS 6.0.0 Release SDK 编译 Debug HAP、Release HAP 和发布用 APP。在 API 20 手机模拟器内运行 Debug HAP，使用 RemoteCommunicationKit 连接本机 Rust 主机，验证了中文消息推送、自动重连和覆盖安装后的草稿恢复。Debug HAP 已通过华为调试签名，在 API 26 鸿蒙手机上完成首次安装和覆盖升级，已验证会话列表、会话设置、Dot 和进入设置时自动读取额度。扫码识别和其他系统服务仍待真机联调。

<p>
  <img src="docs/preview/home.jpg" width="30%" alt="原生预览中的浅色会话列表">
  <img src="docs/preview/chat-dark.jpg" width="30%" alt="原生预览中的深色消息与输入框">
  <img src="docs/preview/approval.jpg" width="30%" alt="原生预览中的命令审批">
</p>

[31 张界面预览](docs/preview/README.md) · [离线预览方法](tools/preview/README.md) · [生成手机和平板截图](tools/preview/README.md#应用市场候选素材)

上方是当前版本的 SDK 离线预览，由 OpenHarmony Previewer 加载应用的 ArkUI 组件生成。主机、对话与额度均为测试样例。像素天线、山景、机器人和盾牌沿用原客户端素材，界面使用原生布局，窗口可用宽度达到 840 vp 时显示双栏。

## 功能路线和实现范围

| 阶段 | 功能 | 验证重点 |
| --- | --- | --- |
| 0.1 | 连接电脑、会话列表、历史、发送、追加、停止与 SSE | 中文分块、旧事件隔离、重连后恢复写权限 |
| 0.2 | 项目、新建会话、模型、思考强度、审批、问答和 Plan | 以主机能力为准，已在桌面处理的问题不可重复提交 |
| 0.3 | 多主机、扫码、文件与照片、草稿、凭据和操作记录 | 登录切换、文件回执、查询未知结果、私密输入不落盘 |
| 0.4 | Markdown、代码与文件改动、执行过程、浅色与深色、宽屏 | 历史分页、详情复用、滚动位置和两种主题 |
| 1.0 | Dot、额度、桌面恢复、构建脚本和集成测试 | 正式 SDK 编译、调试签名和手机冷启动已通过 |

## 连接与使用

1. 在电脑上运行本仓库的 Codex Remote 主机，确认手机能访问主机地址。主机使用说明见[仓库首页](../README.md)。
2. 在手机选择「扫码连接」，或粘贴带口令的完整链接。支持 `#token=`、`?token=`，也可以分别填写地址和口令。首次使用 HTTP 会要求确认目标地址。HTTP 只应用于可信局域网或 VPN，外部访问请直接填写 HTTPS 服务根地址。应用关闭自动重定向。
3. 在会话页顶部点主机名可以快速切换主机，点项目名可以搜索项目。归档会话中也可以搜索，按返回键先退出搜索。点击「＋」选择项目和会话偏好。主机支持时可浏览电脑上的文件夹，点「添加项目并开始」才登记。在对话中点输入框下方的模型摘要，或选右上角「… → 会话设置」打开[会话设置](docs/preview/README.md#会话选项)。点会话标题查看工作目录等详情，在「更多信息」中查看主机与编号。
   - 在会话设置里左右拖动「思考强度」滑块，或点按轨道和档位名称，选择当前模型支持的任一档位。窄屏或大字号下仅标注两端，标题旁会显示当前档位。
   - 支持的模型可开启「Fast 模式」加快响应，可能消耗更多额度。任务执行时修改强度或 Fast 模式从下一轮生效。
4. 在输入框左侧选择文件或照片，每条消息最多 8 个附件。发送后，照片显示为方形缩略图，多张可左右滑动，点图查看大图。普通文件显示文件名卡片。点「用时」展开过程，点具体工具查看输出或改动。审批和问答从输入框上方进入，返回不会提交。
   - 上翻长回复时，点「回复目录」可以跳到章节。没有标题时直接回到回复开头。点「最新消息」恢复跟随。应用运行期间，切换会话会记住阅读位置，关闭进程后清空。
   - 连续完成的同类操作会合并显示，点分组查看单条记录。失败、文件修改和进行中的操作单独展示。
   - 附件页顶部显示文件名、类型和已知大小，正文区可看图片和文本。点底部「下载原件」后，原位显示进度条、百分比和已下载量 / 总大小。总大小未知时只显示已下载量。校验完成后再选择保存位置。
   - 打开 HTML 附件后，点「在浏览器中预览」即可查看 20 MiB 以内的 UTF-8 单文件网页和内嵌资源。浏览器刷新会续期并显示原来的快照，查看修改后的网页请从客户端重新打开。点「下载原件」可另存文件，1 MiB 以内还可查看源码。
5. 遇到「结果待确认」先查询原操作。若电脑已经执行，重复发送可能造成重复任务。仅在自行核对后移除本地记录。
6. 在「主机」中点已保存的电脑，选「编辑主机」。地址不变时留空访问口令即可「保存名称」，只更新本机备注。更改地址时需提供相应的口令。
7. 主机允许远程查看 Dot 时，可在会话页顶部的主机名旁点击 Dot。打开可能使桌面消息变为已读。发送还需主机单独许可，并等待新快照。退到后台、断线或切换身份时清理私聊预览。
8. 「设置」的当前账户卡显示本周剩余额度，点击卡片查看各时间段、重置卡和积分。进入设置时自动读取。若主机恰好更新用量，应用会在这次读取内最多补试两次。停留时不轮询，手动刷新期间保留同一账户的读数。下方可切换外观和查看归档会话。退出登录请在「主机」中点当前主机。

### 点按填入桌面预测

当桌面 Codex 为当前会话最新完成的一轮生成建议时，空输入框上方会出现[建议条](docs/preview/README.md#桌面预测)。点文字或右侧「填入」就能编辑完整内容，点发送才会提交。键盘弹起时预览会收为一行，填入时保留换行和表情。采纳后即使清空草稿，同一轮建议也不会反复出现。

主机和桌面桥接都需要支持预测。旧桥接可在桌面空闲时通过主机的「连接组件可更新」升级。手机不会主动请求预测，桌面没有生成建议、已有输入或附件、任务仍在执行或正在等待审批和回答时，建议条会隐藏。未采纳的建议只保存在内存中。

## 构建

日常开发和 GitHub 发版使用 `main`。从主干打 `v*` 版本标签，工作流会构建并发布未签名 HAP。普通分支推送不会发布 Release。

更新华为应用市场版本时，在 `harmony-store` 上合并最新的 `origin/main`，保留该分支的应用名称、界面文案和截图样例。核对 `versionCode` 高于上次送审的构建号，再构建和签名。审核链接指向 `main` 的[公开隐私政策](https://github.com/lunix1024/codex-remote/blob/main/HarmonyOS/entry/src/main/resources/rawfile/privacy.md)，更新时请核对随包正文与网页一致。

在 DevEco Studio 中打开本目录。工程使用 ArkTS 1.1，目标为 HarmonyOS 6.0.0（API 20），最低配置为 5.0.5（API 17）。已登记包名 `dev.codexremote.client`，版本与图标在 [app.json5](AppScope/app.json5)。签名前核对包名、证书和团队的应用标识。

macOS 可用已安装的 DevEco Studio 或[华为命令行工具](https://developer.huawei.com/consumer/cn/download/command-line-tools-for-hmos)。已在 Apple Silicon 上使用 Command Line Tools 6.0.0.878、Hvigor 6.20.2、ohpm 5.3.2 与 JDK 17 验证。脚本优先读取 `DEVECO_HOME`，随后查找 `~/.local/share/harmonyos/command-line-tools` 与常见 Studio 安装位置。手动配置时，将 `DEVECO_HOME` 设为 Studio 的 Contents 或解压后同时包含 bin、sdk 的工具目录。

```sh
./build.sh all         # 依次生成并校验三种产物，输出到 ../dist/HarmonyOS-<版本号>/
./build.sh debug       # entry 调试 HAP
./build.sh release     # entry 发布 HAP
./build.sh app         # 应用级 APP 包
```

脚本调用 `ohpm install --all` 和 `hvigorw`。单独构建 debug 与 release 会复用 Hvigor 的默认 HAP 输出路径。推荐在本目录执行 `./build.sh all`，自动区分构建模式、保留签名标记、检查入口与资源、比较 APP 内嵌模块和独立 Release 包的字节码，再生成 `SHA256SUMS`。在产物目录运行 `shasum -a 256 -c SHA256SUMS` 校验文件完整性。参见[华为命令行构建说明](https://developer.huawei.com/consumer/cn/doc/harmonyOS-guides/ide-command-line-building-app/)。

### 安装和签名

1. 在对应版本的 Releases 下载 `codex-remote-client-harmonyos-unsigned.hap`，核对同一页面 `SHA256SUMS.txt` 中的 SHA-256。也可从 [鸿蒙构建任务](https://github.com/lunix1024/codex-remote/actions/workflows/harmonyos.yml) 下载并解压 `codex-remote-harmonyos`。
2. 真机安装前，请使用自己的开发者账号为 `dev.codexremote.client` 配置调试证书和包含目标设备的[调试 Profile](https://developer.huawei.com/consumer/cn/doc/app/agc-help-add-debugprofile-0000001914423102/)，签名后再安装。覆盖升级应沿用原有签名密钥。
3. 启动电脑上的同版本主机程序，打开客户端扫码或手动连接。GitHub 自动构建不会签名，也不会自动提交华为应用市场。

本地开发可选择下列产物。

- 模拟器可用 `debug-unsigned.hap`。使用 `hdc list targets` 确认目标，多个设备同时在线时须用 `hdc -t` 指定模拟器。
- 真机调试可在 DevEco Studio 的 Signing Configs 中配置后重新构建。请勿提交证书、密钥、口令以及本机签名配置。
- `release-unsigned.app` 是应用发布归档，不能直接安装。发布时需要匹配的发布签名。详见[华为调试说明](https://developer.huawei.com/consumer/cn/doc/app/agc-help-debug-overview-0000001955332054/)和[打包发布常见问题](https://developer.huawei.com/consumer/cn/doc/app/agc-help-releasefaq-0000001110342644/)。

### 在本机为已登记的手机重新签名

使用 macOS 钥匙串和现有华为调试材料时，在本目录运行 `./build.sh all`，再运行 `node tools/sign-device.mjs`。脚本只处理本地构建的 Debug HAP，会检查应用版本、证书、Profile 时限及目标手机的设备标识。通过签名校验后，文件位于 `../dist/HarmonyOS-<版本号>/device/`，并附单独的 SHA-256 校验文件。该调试包内含设备白名单，请勿公开分发。

签名材料保存在工程外的 `~/.local/share/harmonyos/signing/dev.codexremote.client/`，包括密钥库 `debug.p12`、华为证书链 `debug.cer`、调试 Profile `debug.p7b` 和目标设备标识 `device.udid`。口令保存在当前用户的 macOS 钥匙串。更换手机后，需要在华为开发者中心登记设备并更新调试 Profile。脚本不会替换开发者账号中的证书或修改设备列表。

## 本地检查

使用 Node.js 22.13 或更新版本，推荐 24 LTS。脚本不安装 npm 依赖。主机联调要求处于完整仓库内，并已缓存 Cargo.lock 对应的依赖。首次可在仓库根目录运行 `cargo fetch --locked`。

```sh
./build.sh check
./tests/run-real-host.sh

# 以下两条使用 OpenHarmony API 20 的 macOS 工具
node tools/preview/check.cjs --with-hms-types
node tools/preview/run.cjs --compile-only home tablet
```

| 检查 | 真实执行的部分 | 仍需设备或正式 SDK 验证 |
| --- | --- | --- |
| Node 测试 | 读取应用 ArkTS 源码验证协议、消息、存储和状态逻辑 | 系统服务使用测试替身 |
| Rust 回环联调 | 本仓库 HTTP/SSE 网关、真实 TCP、客户端操作与附件协议 | 桌面后端用测试夹具，手机 RCP 用 Node 适配器 |
| 离线编译和预览 | OpenHarmony 的 ArkTS 检查器、资源工具、ArkUI 转换器、es2abc 与 Previewer | 此模式不包含两个华为 Kit 的真实接口 |
| 正式构建 | 华为 SDK 编译、链接、打包，核对 APP 内嵌 Release 字节码 | 设备签名和实际系统服务 |

`--with-hms-types` 只为独立检查临时加载 RemoteCommunicationKit 和 ScanKit 的近似声明。去掉参数可查看当前 SDK 的实际缺包报告。辅助声明与虚拟主机位于工具目录，不进入应用。离线编译生成的 ABC 不能直接安装。

## 代码与数据

```text
entry/src/main/ets/
├── entryability/  窗口、键盘、应用前后台
├── pages/         手机导航、宽屏布局、系统返回
├── components/    登录、会话、审批、项目、额度和 Dot
├── messages/      时间线展示、Markdown、命令与改动
├── services/      工作台、项目归属、会话偏好与同步
├── network/       登录、HTTP、SSE 与 Dot 租约
├── storage/       系统关键资产、加密数据库和偏好
└── files/         系统选择器、传输、预览和保存
```

- 口令按主机绑定到系统关键资产，会话 Cookie 只保存在当前连接内。切换电脑时先验证新地址，连接失败保留当前工作台。
- 主机列表、文本草稿、已读标记和待确认操作保存在加密数据库。附件副本使用应用私有缓存，系统清理后需重新选择。退出登录停止自动连接，删除主机移除连接与口令。按地址保存的草稿和待确认记录仍可在重新添加时恢复。
- 先保存操作编号再发送。断线、回执丢失或登录过期时，只恢复读取与订阅，写入通过原操作编号核对。新快照到达前禁用审批和发送。
- 仅声明联网权限。扫码和选择文件使用系统界面。为兼容用户指定的局域网地址，[网络配置](entry/src/main/resources/base/profile/network_config.json)允许 RCP 使用 HTTP，参见[华为明文访问配置说明](https://developer.huawei.com/consumer/cn/doc/doccenter-capabilities/http-request/)。
