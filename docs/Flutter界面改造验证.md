# Flutter 界面改造验证

日期：2026-12-01。界面采用现有 Flutter 与 Workbench，实现雾蓝主题、玻璃材质顶栏和输入区、会话抽屉、新建与设置底部面板，以及审批详情面板。通信、权限判断、草稿、未知操作结果查询及附件处理继续使用原有业务逻辑。

## 自动检查

| 检查 | 结果 |
| --- | --- |
| Flutter 静态分析 | `flutter analyze --no-pub` 通过 |
| Flutter 回归 | `flutter test --no-pub`，85 项通过（含主屏精修及键盘、分页、刷新、慢拖回归） |
| 主机回归 | `cargo test --locked`，68 项通过；2 项供隔离进程启动使用的夹具按原设置忽略 |
| 安卓构建 | release APK 输出到下方安装包位置 |

新增审批面板测试验证仅展示主机允许的决定、保留 `scope: turn` 和原权限对象、桌面解决请求后撤掉旧表单；现有布局测试增加深色、宽屏、抽屉、大字号和打开审批面板。关闭面板不产生审批响应，原有设置取消行为与模型强度联动检查继续保留。

## 视觉检查

以下为真实 Flutter 控件在本地夹具数据下生成的截图，已检查代表性页面布局；截图不是安卓真机截屏。

- [浅色聊天](/D:/work/my/remote-codex/APP/build/verification/conversation.png)
- [深色聊天](/D:/work/my/remote-codex/APP/build/verification/conversation-dark.png)
- [会话抽屉](/D:/work/my/remote-codex/APP/build/verification/thread-drawer.png)
- [宽屏工作台](/D:/work/my/remote-codex/APP/build/verification/workspace-wide.png)
- [大字号](/D:/work/my/remote-codex/APP/build/verification/conversation-large-text.png)
- [会话设置](/D:/work/my/remote-codex/APP/build/verification/session-settings-dialog.png)
- [审批面板](/D:/work/my/remote-codex/APP/build/verification/approval-sheet.png)
- [连接页](/D:/work/my/remote-codex/APP/build/verification/login.png)

截图输出在忽略的构建目录中，再次运行测试可重新生成。中文使用系统字体；代码使用系统等宽回退。参考设计来源和许可说明见 [第三方声明](/D:/work/my/remote-codex/APP/THIRD_PARTY_NOTICES.md)。

## 安装包与设备验收

安装包：[app-release.apk](/D:/work/my/remote-codex/APP/build/app/outputs/flutter-apk/app-release.apk)。沿用当前应用编号与本机签名配置。

初次检查时模拟器尚未启动。随后启动已有的 `Medium_Phone_API_36.0`（Android API 36，x86_64，1080×2400，设备编号 `emulator-5554`），使用 `adb install -r` 成功安装上述 release APK，并在安卓环境实际操作。

## 安卓模拟器实测

模拟器通过 ADB 端口反向映射连接独立的本地 HTTP/SSE 夹具。所有会话、审批和设置均为测试数据，没有连接个人 Codex 会话或发送真实模型任务。

| 场景 | 实测结果 |
| --- | --- |
| 启动与登录 | release APK 启动正常，登录后显示已连接主机；重开可自动恢复连接 |
| 会话抽屉与长对话 | 项目、搜索、会话列表可见，切换会话正常；正文、Markdown、代码与工具组可滚动阅读 |
| 模型与强度设置 | 打开设置面板，将质量优先切换为快速响应后，强度联动为低；保存后界面显示夹具返回值和保存提示 |
| 输入与发送 | 输入英文测试文本并发送，显示用户消息及夹具回复；未产生真实模型请求 |
| 审批弹层 | 命令审批可打开，展示详情入口与本次允许／拒绝／取消；点击遮罩关闭后待处理请求仍保留 |
| 深色模式 | 切换安卓系统深色模式后，背景、卡片、文字与输入条随系统更新；检查后已恢复原来的浅色模式 |
| 运行错误 | 本轮查看 Flutter 和 AndroidRuntime 错误级别日志，未发现输出 |

模拟器默认 Gboard 使用物理键盘工具条与浮动键盘；本轮验证了该模式下的输入及发送，常规全宽键盘顶起布局仍由已有 Widget 测试覆盖。未将模拟器表现当成实体手机的 GPU、输入法和系统返回手势验收，也未完成真实 Codex 主机端到端联调。

实际模拟器截屏：

- [登录页](/D:/work/my/remote-codex/verification/android-emulator/01-launch.png)
- [会话抽屉](/D:/work/my/remote-codex/verification/android-emulator/02-drawer.png)
- [聊天页](/D:/work/my/remote-codex/verification/android-emulator/08-final.png)
- [设置面板](/D:/work/my/remote-codex/verification/android-emulator/04-settings.png)
- [发送结果](/D:/work/my/remote-codex/verification/android-emulator/05-send-result.png)
- [审批弹层](/D:/work/my/remote-codex/verification/android-emulator/06-approval.png)
- [深色页面](/D:/work/my/remote-codex/verification/android-emulator/07-dark.png)

模拟器与测试服务保持运行，便于继续查看；测试服务源码位于忽略目录 `verification/android-emulator/fixture.mjs`，不随生产应用发布。系统夜间模式和显示软键盘偏好已恢复到检查前的值。

## 聊天主屏视觉还原与交互精修

本次继续保留 Flutter、Workbench 与现有协议，进一步对照 dsh-Go 的聊天顶栏与输入区：

- 顶栏改为覆盖消息视口的独立玻璃胶囊，左侧会话列表与右侧新建按钮保持 44dp 对称尺寸；点击标题可查看完整标题、项目、真实状态及连接管理。
- 标题优先使用剩余宽度，顶部模型胶囊替换为 44dp 刷新按钮，底部保留唯一的模型、强度与审核设置入口。同尺寸下标题较原先多约 68dp。刷新只读取快照，加载时显示进度并禁用重复点击；无选中会话时刷新工作台。
- 消息上、下留白与顶部栏及实际输入区高度对应；正文可从玻璃下经过，上下渐隐避免状态栏和设置摘要与正文叠字。输入区高度包含多行草稿、任务状态和待审批入口。
- 上翻历史时不跟随新回复，回到最新按钮恢复跟随；历史分页继续补偿滚动位置。减少动态效果时直接定位，避免零时长动画异常。
- 用户消息移除重复的身份标签，执行过程改为紧凑可展开行；主操作增加轻微按压反馈。执行中是否允许追加由实际能力判断。
- 短屏或键盘弹出时压缩输入行数、隐藏次级执行提示，保留停止操作和草稿。

新增 `chat_chrome_test.dart` 覆盖显示名与协议编号隔离、新建取消、覆盖式消息视口、历史阅读时新回复不抢位置、减少动画时回到最新，以及短屏键盘下停止按钮可点击。后续又补充逐帧键盘动画、正常分页的真实消息锚点、跨会话分页隔离、顶部刷新与底部设置入口回归。最终静态分析通过，83 项 Flutter 测试通过；主机端最近一次复查为 68 项通过、2 项既有夹具忽略。

最终 release APK 约 55.5 MiB，已覆盖安装到同一 API 36 模拟器。实际检查了长对话覆盖层、历史滚动与回到最新、顶部新建入口、标题详情、模型入口和深色切换；发送 `Refined chat check` 后，界面与独立夹具均确认收到消息并显示模拟回复。错误级别 Flutter 与 AndroidRuntime 日志未见输出。系统已恢复浅色，模拟器停留在聊天页。

- [精修后浅色聊天](/D:/work/my/remote-codex/verification/android-emulator/09-chat-refined.png)
- [历史滚动与回到最新入口](/D:/work/my/remote-codex/verification/android-emulator/10-chat-history.png)
- [精修后深色聊天](/D:/work/my/remote-codex/verification/android-emulator/11-chat-refined-dark.png)
- [本轮发送与模拟回复](/D:/work/my/remote-codex/verification/android-emulator/12-chat-send-refined.png)

上一轮主屏精修未将第四阶段的实体手机、真实 Codex 主机完整联调或性能验收标记为完成；当时全宽键盘避让仅由 Widget 测试覆盖，后续补验记录见下文。

## 全宽键盘与分页交互补验

继续检查时，临时关闭模拟器手写输入并启用硬件键盘下显示软键盘，成功打开 Gboard 全宽键盘。复现键盘顶起后末条回复被遮挡的问题：Scaffold 内部重排并不总会触发 Conversation 的外层 build。现统一监听消息列表的尺寸变化，在帧末根据用户跟随意图同步位置；上翻正文会收起键盘且保留草稿。

分页原先使用估算总高度补偿，固定夹具下同一消息会移动约 111px（测试逻辑像素）。现在先按高度差定位，再比较同一可见消息的真实位置进行校正；请求等待期间继续滚动时使用当前锚点，切换会话或主动回到最新后不执行旧补偿。回归直接断言消息分页前后位置，避免用估算高度代替视觉锚点。

模拟器验收夹具新增 SSE 注释心跳，避免空闲超过客户端超时时间后反复显示连接中断；它仍是独立测试服务，不随应用发布。

最新 release 已覆盖安装到原模拟器。实测顶部刷新仍保留两行草稿，底部设置入口可打开并取消，全宽键盘、多行输入、键盘收起后的草稿保留均正常；末条正文保持在输入区上方。Flutter 与 AndroidRuntime 错误日志没有输出。检查后清理本轮测试草稿，并将模拟器的显示软键盘偏好与手写输入设置恢复原值；未发送真实模型任务。

- [顶部刷新与完整会话名称](/D:/work/my/remote-codex/verification/android-emulator/18-final-refresh.png)
- [全宽键盘与两行草稿](/D:/work/my/remote-codex/verification/android-emulator/15-keyboard-refined.png)
- [刷新后保留草稿](/D:/work/my/remote-codex/verification/android-emulator/16-refresh-draft.png)
- [底部唯一设置入口](/D:/work/my/remote-codex/verification/android-emulator/17-bottom-settings.png)

## 0.1.4 手机对话无法滚动修复

用户反馈实体手机无法上下滚动。新增真实手指节奏的回归：每次移动 8dp、间隔 32ms，连续移动 35 次。旧实现未能离开底部，测试失败；原先一次大位移的滑动测试会直接跨过 120dp 跟随阈值，遗漏了这一问题。

根因是接近底部时仍保持自动跟随，惰性列表布局尺寸变化触发帧末跳转，打断了尚未移动超过 120dp 的拖动。修复后在真实拖动开始时立即暂停跟随，拖动和惯性结束后才判断是否接近底部；自动定位还会检查当前是否已有滚动活动，避免取消拖动或回到底部动画。浮动层的触摸区域未作推测性修改。

新增慢拖回归以及拖动中持续收到状态更新、反向滚动回归。原失败场景与全量 85 项 Flutter 测试通过，静态分析通过。版本更新为 `0.1.4+5`，便于手机端区分修复前后安装包。用户实体手机上的最终复验仍需覆盖安装新包后确认。

release 构建成功，另存 [0.1.4 滚动修复包](/D:/work/my/remote-codex/APP/build/app/outputs/flutter-apk/app-0.1.4-scroll-fix.apk)。已覆盖安装到 API 36 模拟器，实际包信息为 versionName=0.1.4、versionCode=5。在长对话中分别执行持续 2.2 秒的慢速上翻与反向滑动，正文能够切换到更早消息并返回新消息，回到最新入口正常出现和消失。Flutter 与 AndroidRuntime 错误日志无输出。

- [慢速上翻后的历史消息](/D:/work/my/remote-codex/verification/android-emulator/20-scroll-fixed-older.png)
- [反向滑动返回新消息](/D:/work/my/remote-codex/verification/android-emulator/21-scroll-fixed-newer.png)
