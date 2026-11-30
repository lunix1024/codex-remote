# Codex Remote 安卓客户端

使用 Flutter 实现的独立安卓界面，直接连接仓库现有的 Rust HTTP / SSE 服务。手机不再需要通过浏览器操作工作台，主机仍运行 `remote-codex.exe`。现有网页保留，后端协议无需修改。

## 使用

可直接安装的个人测试包位于 `build/app/outputs/flutter-apk/app-release.apk`，约 52 MB，包含 ARM64、ARMv7 和 x86_64 架构。

1. 主机启动服务，监听手机可访问的地址，例如：`remote-codex.exe --host 192.168.1.100 --port 3210`。
2. 安装构建生成的 APK，打开 **Codex Remote**。
3. 首次填写 `http://192.168.1.100:3210` 和主机 `.runtime/access.txt` 中的 Token（访问口令）。也可以直接粘贴主机生成的完整登录链接。连接成功后会安全记住这一组地址和 Token，之后启动自动连接。
4. 左上角打开会话列表，选择项目、搜索或查看归档会话。会话顶部和列表中显示所属项目名称；新建会话可选择“无项目”。

普通 Cookie 到期或主机服务重启时，会先使用已保存的 Token 自动重新认证。只有 Token 被拒绝、主机无法访问或手动更换连接时才显示连接页面；网络暂时不可用不会删除仍可能有效的 Token。需要切换时，点击右上角菜单的“更换地址或 Token”；选择“退出并清除登录信息”可停止自动登录。

从 0.1.0 升级后需要成功连接一次，因为旧版本没有保存 Token。新版版本号为 0.1.1，沿用相同应用编号和本机签名，可覆盖安装。

请将示例地址替换成主机实际地址。安卓模拟器访问本机服务可用 `http://10.0.2.2:3210`，手机上的 `127.0.0.1` 指向手机自身。网络连通、防火墙和 HTTPS/VPN 的要求与根目录 README 一致。HTTP 用于已有的内网服务，公网请使用 HTTPS 或加密 VPN；不忽略证书错误。

## 已实现

- 主机地址与 Token 登录；最后成功的地址和 Token 存入系统安全存储，Cookie 只在进程内存保存。
- 项目筛选、会话搜索、归档筛选、会话和历史消息分页。
- 创建项目/无项目会话，发送消息、执行中追加指令、停止任务。
- SSE 实时回复、工具执行详情、Markdown 和代码块、文件及图片预览。
- 命令/文件审批、本轮权限审批、补充问题的单选、多选、自由及私密回答。
- 按主机和会话保存草稿；结果未知时保存操作编号，只查询、不自动重发。
- 断线重连和前后台恢复；手机侧栏、宽屏双栏、系统深浅色模式。

仅在后端明确允许控制的共享会话中提供写入操作。未知工具表单沿用网页规则，提示回 Codex 桌面处理。图片及 UTF-8 文件通过已有 `/api/files` 预览，沿用服务端大小限制，不提供上传和下载。外部图片在点击后加载，外部链接交给系统浏览器。

草稿和待确认操作属于本机应用数据，不作为聊天记录备份；应用禁止 Android 自动备份。Token 由 `flutter_secure_storage` 加密保存，不写入普通设置、草稿、操作台账或日志。私密问题答案不持久化。主动退出会先清除本机记忆，再尝试注销旧服务器会话；主机地址、普通消息草稿和待确认操作保留。

## 构建和检查

需要 Flutter 3.47 / Dart 3.13 或兼容版本、Android SDK 36 和 Android Studio 提供的 JDK 17+。以 `flutter doctor -v` 检查环境，并按本机情况完成 Android SDK 许可配置。

在 `APP` 目录执行：

```powershell
flutter pub get
flutter analyze
flutter test
flutter build apk --debug
```

测试安装包：`build/app/outputs/flutter-apk/app-debug.apk`。

```powershell
flutter devices
flutter run -d <设备编号>
```

Android 设备需开启 USB 调试。当前最低版本为 Android 7.0（API 24），目标版本随 Flutter SDK 配置为 API 36。

```powershell
flutter build apk --release --split-per-abi
```

当前 release 使用本机 debug 签名，适合个人安装验证。正式分发前应配置自己的 Android 签名；不要将签名私钥和密码提交到版本库。签名配置位置：`android/app/build.gradle.kts`。

## 代码

| 文件 | 职责 |
| --- | --- |
| `lib/api.dart` | HTTP、内存 Cookie、SSE 解析、主机文件读取 |
| `lib/workbench.dart` | 会话状态、分页、草稿、操作结果确认、前后台与重连 |
| `lib/main.dart` | 登录、导航、会话列表、新建与连接设置 |
| `lib/connection_store.dart` | 安全保存最后成功的连接地址和 Token |
| `lib/projects.dart` | 与网页版一致的项目归属匹配和名称展示 |
| `lib/conversation.dart` | 消息、执行过程、Markdown、文件和图片预览 |
| `lib/requests.dart` | 后端支持的审批与补充问题 |
| `test/` | 本地 HTTP/SSE 协议回归和手机布局检查 |

自动化检查包括 `flutter analyze`、`flutter test` 和 release APK 构建。测试使用本地假服务，不会向真实 Codex 会话发送任务；覆盖安全保存 Token、重启自动登录、Cookie 过期自动认证、失效 Token、地址不可达、手动切换、项目名称及目录归属，以及原有对话、审批和手机键盘布局。布局图片写入忽略目录 `build/verification/`。安卓真机、真实 Codex 服务联调、长期后台运行及全部上游工具协议尚未完成验收。

网络权限及 Cookie 处理参考 [Flutter 网络说明](https://docs.flutter.dev/data-and-backend/networking) 和 [Dart HTTP Cookie 接口](https://api.dart.dev/dart-io/HttpClientResponse/cookies.html)。
Token 安全存储参考 [flutter_secure_storage 官方说明](https://pub.dev/packages/flutter_secure_storage)。
