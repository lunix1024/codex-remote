# GitHub 自动打包

工作流位于 `.github/workflows/build.yml`，并行构建 Windows 主机程序和安卓客户端。无需 OpenAI API Key，也不会连接个人 Codex 会话。

## 触发和下载

- 推送到 `main`：运行检查并生成 EXE、APK，可在 Actions 对应运行的 Artifacts 中下载，保留 30 天。
- GitHub 的 Actions → 构建 EXE 和 APK → Run workflow：手动打包当前所选分支。
- 推送以 `v` 开头的版本标签：两端构建成功后，自动创建或更新同名 GitHub Release，上传两端安装包、主机配置示例和 SHA-256 校验文件。

产物：

| 文件 | 用途 |
| --- | --- |
| `codex-remote.exe` | Windows x64 主机程序，已内嵌本次构建的网页 |
| `codex-remote.apk` | 安卓通用安装包，包含 ARMv7、ARM64 和 x86_64 |
| `codex-remote.json.example` | 主机固定口令配置示例 |
| `SHA256SUMS.txt` | Release 附件的完整性校验值 |

版本号继续取自 `Cargo.toml` 和 `APP/pubspec.yaml`。标签用于标识整套代码，EXE 与 APK 可以各自保留独立版本号；更新 APK 时需递增 `pubspec.yaml` 的构建编号。

## 正式签名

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

Windows 作业先执行网页测试和构建，再执行 `cargo test --all-targets --locked` 和 release 编译。安卓作业固定 Flutter 3.47.0 与 Java 17，执行依赖锁文件校验、静态分析、测试、release 构建及 APK 验签。

安装包构建成功表示代码检查与打包通过，实际连接仍需要 Windows 主机已安装并登录 Codex App，以及手机能访问主机服务。
