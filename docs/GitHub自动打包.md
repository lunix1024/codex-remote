# GitHub 自动打包

主工作流 [build.yml](../.github/workflows/build.yml) 并行构建 Windows 主机、macOS 主机、Windows 便携客户端、安卓客户端和鸿蒙原生客户端。无需 OpenAI API Key，也不会连接个人 Codex 会话。

## 触发和下载

- 推送到 `main` 或其他分支不会自动构建。
- 在 GitHub 中选择 Actions → 构建 Windows、macOS、Android 和 HarmonyOS → Run workflow，手动打包所选分支。只需要鸿蒙包时，可单独运行「构建鸿蒙未签名 HAP」。两种手动构建都不会发布 Release。
- 推送以 `v` 开头的版本标签后，工作流等待五项构建全部成功，再创建或更新同名 GitHub Release，上传安装包和 SHA-256 校验文件。

构建完成后，可在对应运行的 Artifacts 中下载各平台产物，保留 30 天。Windows 主机选择 `codex-remote-windows-x64`，Windows 便携客户端选择 `codex-remote-client-windows-x64`。M 系列和 Intel Mac 选择同一个 `codex-remote-macos-universal`。

### 发布文件

| 文件 | 用途 |
| --- | --- |
| `codex-remote.exe` | Windows x64 主机程序，含原生界面和 App 接口服务 |
| `codex-remote-macos-universal.zip` | macOS 13 及以上通用包，解压得到 `Codex Remote.app`，包含 arm64 和 x86_64 |
| `codex-remote-client-windows-x64.zip` | Windows x64 便携客户端，完整解压后运行 `codex_remote_client.exe` |
| `codex-remote-client.apk` | 仅支持 ARM64（arm64-v8a）的安卓安装包 |
| `codex-remote-client-harmonyos-unsigned.hap` | HarmonyOS 5.0.5+ 手机和平板客户端，真机安装前需[自行签名](../HarmonyOS/README.md#安装和签名) |
| `SHA256SUMS.txt` | Release 附件的完整性校验值 |

[发布脚本](../scripts/publish_release.py)用同一份清单生成下载表、校验文件和上传列表。下载表位于 Release 顶部，链接指向当前标签的五个程序包。可在 `scripts/release-notes/` 中按标签添加中文说明，例如 [v1.1.0.md](../scripts/release-notes/v1.1.0.md)。首次发布时，说明位于下载表下方，并保留 GitHub 自动生成的更新记录。重跑时只替换下载表标记内的内容，保留其他说明。MSI 仅供本地按需构建。

## 统一版本与发布

根目录 `VERSION` 是用户可见版本的唯一来源，五个程序包和 Release 保持相同版本。安卓和鸿蒙各自维护内部编号，升级时分别沿用各自的编号序列。

在项目根目录使用 Python 3.11+ 更新版本。以下以发布 `1.0.5` 为例，操作时请换成目标版本。

```powershell
[Console]::InputEncoding = [Console]::OutputEncoding = [System.Text.UTF8Encoding]::new($false); $OutputEncoding = [Console]::OutputEncoding
python scripts/version.py 1.0.5
python scripts/version.py --check
```

同步脚本更新 `VERSION`、`Cargo.toml`、`Cargo.lock`、`APP/pubspec.yaml`、`HarmonyOS/AppScope/app.json5` 及鸿蒙工程与 entry 模块的两份 `oh-package.json5`。安卓版本变化时自动递增 Flutter 的构建编号，鸿蒙版本变化时自动递增 `versionCode`。重复同步同一版本不会再次递增。也可先修改 `VERSION`，再执行 `python scripts/version.py` 同步。

如果同一版本需要重新分发，请为对应平台指定更大的内部编号。例如，安卓上次用 `23` 时可执行 `python scripts/version.py --build-number 24`，鸿蒙上次用 `10003` 时可执行 `python scripts/version.py --harmony-build-number 10004`。两者可单独调整。

发布前提交并推送版本修改，再创建与 `VERSION` 一致的 Git 标签。

```powershell
[Console]::InputEncoding = [Console]::OutputEncoding = [System.Text.UTF8Encoding]::new($false); $OutputEncoding = [Console]::OutputEncoding
python scripts/version.py --check --tag v1.0.5
git tag -a v1.0.5 -m '发布 1.0.5 版本'
git push origin v1.0.5
```

GitHub 先运行版本脚本测试与只读检查。任意清单、锁文件或发布标签与 `VERSION` 不一致时，所有平台的构建均停止，不会进入签名和发布步骤。已发布的标签与安装包应保持不变，修复后使用新版本重新发布。

## Windows 便携客户端

`windows_client` 作业使用 Flutter 3.47.0 运行 Windows 相关测试并构建 Release。[打包脚本](../APP/windows/package_portable.py)把程序、引擎、插件、资源目录和 Visual C++ 运行库装入 ZIP，并检查压缩包完整性。可在本地进入 `APP` 目录运行 `build-windows.cmd zip` 复现。

## 鸿蒙未签名 HAP

[harmonyos.yml](../.github/workflows/harmonyos.yml) 在 Ubuntu 24.04 上运行，使用 Node.js 24 执行单测，使用 Java 17 和 HarmonyOS SDK 6.0.0.47（API 20）编译。Linux 工具链来自 [ErBWs 的 6.0.0.858 社区镜像](https://github.com/ErBWs/ohos-sdk/releases/tag/6.0.0.858)。工作流在解压前逐卷核对固定的 SHA-256，更新工具链时应一并核对版本、摘要和实际 SDK 版本。

鸿蒙作业只需要读取仓库，无需华为账号、证书或签名密钥。它只归档 entry 的未签名 Release HAP，Actions 产物名为 `codex-remote-harmonyos`。构建后和发布前均使用[校验脚本](../scripts/verify_hap.py)检查包名、版本、构建模式、签名块和文件清单。GitHub 发布不会向华为应用市场提交任何包。

已配置[本机鸿蒙工具链](../HarmonyOS/README.md#构建)后，在仓库根目录执行以下命令可复现编译与检查。

```bash
./HarmonyOS/build.sh check
./HarmonyOS/build.sh release
python3 scripts/verify_hap.py HarmonyOS/entry/build/default/outputs/default/entry-default-unsigned.hap HarmonyOS/AppScope/app.json5
```

## macOS 打包与签名

`macos` 作业在 `macos-15` 上运行 Rust 测试，并执行 [package-macos.sh](../scripts/package-macos.sh)。脚本分别编译两个架构的主机，通过 `lipo` 合并并检查架构。应用版本写入 `Info.plist`，图标来自 `assets/brand/`。

GitHub 托管环境没有本机私钥，工作流显式传入 `--ad-hoc` 使用临时签名，通过双架构严格验签后压缩整个应用包。工作流不使用 Developer ID，未提交 Apple 公证。临时签名的身份与具体构建绑定，更新后可能再次弹出文件访问请求。详见 [Apple 关于代码签名要求的说明](https://developer.apple.com/documentation/technotes/tn3127-inside-code-signing-requirements)。

[本机打包](../README.md#macos)默认使用固定证书，并验证应用标识 `dev.codexremote.host` 和签名证书指纹。证书不可用时不会回退到临时签名。本机自签名证书仅供本地使用，无需向 GitHub 上传证书或私钥。

## 安卓正式签名

工作流使用 `flutter build apk --release --no-pub --target-platform android-arm64 --split-per-abi`，仅构建 `app-arm64-v8a-release.apk`，发布时统一命名为 `codex-remote-client.apk`。当前 Flutter 工具链为 ARM64 分包的内部构建编号加 2000，例如 `+14` 对应 APK 版本码 `2014`。为保证覆盖升级，请沿用同一签名和分包方式，并使用更大的内部编号。

仓库 Settings → Secrets and variables → Actions 中配置以下四个 Repository secrets：

| 名称 | 内容 |
| --- | --- |
| `ANDROID_KEYSTORE_BASE64` | 正式 JKS 密钥文件的 Base64 内容 |
| `ANDROID_STORE_PASSWORD` | 密钥库密码 |
| `ANDROID_KEY_ALIAS` | 签名密钥别名，本项目为 `codex-remote` |
| `ANDROID_KEY_PASSWORD` | 该密钥的密码 |

工作流先检查代码，再由 `.github/scripts/prepare_android_signing.py` 还原忽略文件 `APP/android/codex-remote-release.jks` 和 `APP/android/key.properties`，使用正式密钥构建 APK。签名文件不会加入缓存或构建产物，作业结束时清理。

本机也使用相同的两个文件。`key.properties` 中 `storeFile` 的相对路径以 `APP/android/` 为基准：

```properties
storeFile=codex-remote-release.jks
storePassword=填写密钥库密码
keyAlias=codex-remote
keyPassword=填写密钥密码
```

密钥和密码需单独备份，不提交到仓库。调试构建无需正式签名文件；release 构建缺少配置时明确失败，不回退到 debug 签名。旧 debug 签名安装包切换到正式签名时，需要先卸载旧版，再安装新版；以后保持同一密钥即可持续更新。

## 检查范围

Windows 主机作业执行 `cargo test --all-targets --locked` 和 release 编译。macOS 作业运行相同的 Rust 测试，打包时验证双架构和应用签名，打包后检查主程序可执行权限和 ZIP 完整性。安卓作业固定 Flutter 3.47.0 与 Java 17，执行依赖锁文件校验、静态分析、测试、release 构建、APK 原生库架构检查及验签。

安装包构建成功表示代码检查与打包通过。实际连接仍需要 Windows 电脑或 Mac 已安装并登录兼容的 Codex App，且客户端可以访问主机服务。Mac 的隔离桌面联调目前仅在 Apple Silicon 上完成。
