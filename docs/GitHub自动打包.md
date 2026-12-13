# GitHub 自动打包

工作流位于 [build.yml](../.github/workflows/build.yml)，并行构建 Windows 主机、macOS 主机和安卓客户端。无需 OpenAI API Key，也不会连接个人 Codex 会话。

## 触发和下载

- 推送到 `main` 后可在 Actions 对应运行的 Artifacts 中下载各平台产物，保留 30 天。Mac 选择 `codex-remote-macos-universal`。
- 在 GitHub 中选择 Actions → 构建 Windows、macOS 和 Android → Run workflow，手动打包当前所选分支。
- 推送以 `v` 开头的版本标签后，工作流等待三项构建全部成功，再创建或更新同名 GitHub Release，上传安装包、主机配置示例和 SHA-256 校验文件。

### 发布文件

| 文件 | 用途 |
| --- | --- |
| `codex-remote.exe` | Windows x64 主机程序，已内嵌本次构建的网页 |
| `codex-remote-macos-universal.zip` | macOS 13 及以上通用包，解压得到 `Codex Remote.app`，包含 arm64 和 x86_64 |
| `codex-remote.apk` | 安卓通用安装包，包含 ARMv7、ARM64 和 x86_64 |
| `codex-remote.json.example` | 主机固定口令配置示例 |
| `SHA256SUMS.txt` | Release 附件的完整性校验值 |

## 统一版本与发布

根目录 `VERSION` 是用户可见版本的唯一来源，采用三段数字，例如 `0.3.0`。Windows EXE、Mac 应用、APK、网页和 Release 保持相同版本。Flutter 配置末尾的 `+10` 是安卓内部构建编号，用户可见版本仍是 `0.3.0`。

在项目根目录使用 Python 3.11+ 执行：

```powershell
[Console]::InputEncoding = [Console]::OutputEncoding = [System.Text.UTF8Encoding]::new($false); $OutputEncoding = [Console]::OutputEncoding
python scripts/version.py 0.3.1
python scripts/version.py --check
```

同步脚本一次更新 `VERSION`、`Cargo.toml`、`Cargo.lock`、`APP/pubspec.yaml`、`web/package.json` 和 `web/package-lock.json`，并在安卓版本变化时自动递增构建编号。重复同步同一版本不会反复递增；也可先修改 `VERSION`，再执行不带版本参数的 `python scripts/version.py` 同步。

如果同一版本需要重新分发 APK，应显式指定更大的内部编号，例如 `python scripts/version.py --build-number 12`。编号必须持续增加，不能因统一版本或重装构建环境而重置。

发布前提交并推送版本修改，再创建与 `VERSION` 一致的 Git 标签，例如 `VERSION` 为 `0.3.0` 时使用 `v0.3.0`：

```powershell
[Console]::InputEncoding = [Console]::OutputEncoding = [System.Text.UTF8Encoding]::new($false); $OutputEncoding = [Console]::OutputEncoding
python scripts/version.py --check --tag v0.3.0
git tag -a v0.3.0 -m '发布 0.3.0 版本'
git push origin v0.3.0
```

GitHub 先运行版本脚本测试与只读检查。任意清单、锁文件或发布标签与 `VERSION` 不一致时，所有平台的构建均停止，不会进入签名和发布步骤。已发布的标签与安装包应保持不变，修复后使用新版本重新发布。

## macOS 打包与签名

`macos` 作业在 `macos-15` 上构建网页、运行 Rust 测试，并执行 [package-macos.sh](../scripts/package-macos.sh)。脚本分别编译两个架构的主机，通过 `lipo` 合并并检查架构。应用版本写入 `Info.plist`，图标来自 `assets/brand/icon.png`。

脚本使用本地临时签名（ad hoc），通过 `codesign --verify --strict` 后压缩整个应用包。工作流不使用 Developer ID，未提交 Apple 公证。若系统阻止打开下载的应用，可在 Mac 上[从源码构建](../README.md#macos)。

## 安卓正式签名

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

Windows 作业先执行网页测试和构建，再执行 `cargo test --all-targets --locked` 和 release 编译。macOS 作业运行相同的 Rust 测试，打包后再用应用内的 `codex-remote --help` 检查命令行入口。安卓作业固定 Flutter 3.47.0 与 Java 17，执行依赖锁文件校验、静态分析、测试、release 构建及 APK 验签。

安装包构建成功表示代码检查与打包通过。实际连接仍需要 Windows 电脑或 Mac 已安装并登录兼容的 Codex App，且手机可以访问主机服务。Mac 的隔离桌面联调目前仅在 Apple Silicon 上完成。
