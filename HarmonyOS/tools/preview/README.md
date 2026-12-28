# ArkUI 离线检查与预览

在已登录桌面的 macOS 上使用 Node.js 22.13 或更新版本。已在 Apple Silicon 上用 OpenHarmony 6.0 API 20 验证。脚本调用 SDK 内的 `ets-loader`、`restool`、`es2abc` 和 `Previewer`，无需安装额外 npm 包。SDK 的内部编译接口可能随版本变化。

在仓库根目录执行以下命令。如果 SDK 安装在其他位置，将变量改为包含 `ets`、`toolchains` 与 `previewer` 三个子目录的路径。

```sh
export OHOS_SDK_HOME="$HOME/.local/share/openharmony-sdk/20"

# ArkTS 静态检查。OpenHarmony SDK 缺少两个华为系统包时，此命令会报告错误。
node "HarmonyOS/tools/preview/check.cjs"

# 显式加载两份近似接口，继续检查其余代码。
node "HarmonyOS/tools/preview/check.cjs" --with-hms-types

# 转换 ArkUI、处理资源，独立编译各源文件和预览入口的 ABC，跳过预览器。
node "HarmonyOS/tools/preview/run.cjs" --compile-only home

# 渲染指定场景。不指定场景时会依次预览主要页面。
node "HarmonyOS/tools/preview/run.cjs" login home home-dark chat new tablet
```

`check.cjs` 通过 SDK 独立检查器检查 `entry/src/main/ets`。退出码 0 表示当前检查范围内无错误，1 表示检查有错误，2 表示工具执行异常。只有显式使用 `--with-hms-types` 时才会把 `hms-approx.d.ts.txt` 复制到临时目录供检查使用。它只描述项目当前使用的 RemoteCommunicationKit 与 ScanKit 部分接口。两者的真实签名和行为仍需在 HarmonyOS SDK 与真机上验证。

| 场景参数 | 内容 |
| --- | --- |
| `login`、`home`、`chat`、`new` | 登录、会话列表、可写会话、新建会话 |
| `prediction` | 空输入框上方的桌面预测预览，使用内存示例，不请求模型 |
| `preferences`、`plan`、`attachments` | 模型与审批设置、执行计划、附件草稿 |
| `photos` | 已发送的三张图片横向展示，前两张模拟主机预览，第三张使用内联数据 |
| `approval`、`question` | 操作审批、补充信息 |
| `dot`、`dot-preview` | Dot 对话、同步期间的只读预览 |
| `projects`、`hosts`、`settings` | 项目、主机、设置 |
| `tablet` | 2160 × 1440 横屏，实际运行 Index 的宽屏布局 |

所有场景均可附加 `-dark`。手机分辨率为 780 × 1688。每次运行会打印新建的 `HarmonyOS/.preview/run-*` 目录，截图与预览日志按场景命名，最后一次编译得到的预览入口保留在 `asset/ets`。目录已加入忽略规则。

预览使用应用自身的 ArkUI 组件和资源，入口注入虚拟主机和会话，跳过存储恢复与真实网络，图片中的项目、命令和性能数据均为示例。预览器通过本机命令管道和随机端口的 `127.0.0.1` WebSocket 传输画面，拿到画面后自动关闭。若首次启动超时，可检查 SDK 路径、macOS 桌面会话与同目录诊断日志。

这些脚本不会产生可安装的 HAP。扫码、凭据存储、附件传输、消息流与系统权限仍需使用正式工程构建和联调。

## 应用市场候选素材

从仓库根目录运行下列命令。可选参数是项目已有的 1024 × 1024 品牌 PNG。没有该文件时去掉参数，仍可独立生成手机和平板截图。

```sh
node "HarmonyOS/tools/preview/store.cjs" "target/macos/AppIcon.iconset/icon_512x512@2x.png"
```

每次都在新建的 `.preview/run-*/store` 目录内输出七张手机图和四张平板图，保持常规预览的尺寸与目录不变。手机图包含扫码连接页的「开源项目」入口和补充问答页。脚本会核对图片格式、大小及分辨率。预览使用虚拟数据，正式连接后显示电脑提供的真实项目和模型名称。送审前请与发布包逐页比对，确认页面、文案、生成内容标识和已开放功能一致。
