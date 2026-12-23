import 'dart:async';
import 'dart:io' show PathAccessException, Platform;

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';

import 'api.dart';
import 'host_management.dart';
import 'scan_connection.dart';
import 'workbench.dart';
import 'conversation.dart';
import 'projects.dart';
import 'ui/theme/remote_theme.dart';
import 'ui/dot_conversation.dart';
import 'ui/components/new_thread_sheet.dart';
import 'ui/components/workspace_header.dart';
import 'ui/components/brand_mark.dart';
import 'ui/components/desktop_recovery.dart';
import 'ui/workspace_home.dart';
import 'ui/motion/remote_motion.dart';
import 'ui/components/selection_controls.dart';

export 'ui/workspace_home.dart' show ThreadList;

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(await createRemoteApp());
}

Future<RemoteApp> createRemoteApp() async {
  try {
    final prefs = await SharedPreferences.getInstance();
    return RemoteApp(workbench: Workbench(prefs));
  } on PathAccessException {
    if (!Platform.isWindows) rethrow;
    // 受限账户可能无法创建 Roaming 目录。仅普通偏好降级，凭据仍由安全存储管理。
    SharedPreferencesStorePlatform.instance =
        InMemorySharedPreferencesStore.empty();
    final prefs = await SharedPreferences.getInstance();
    return RemoteApp(workbench: Workbench(prefs), temporaryPreferences: true);
  }
}

/// 主题偏好按设备保存，不随主机切换。没有记录时沿用 Android 的系统设置。
class RemoteApp extends StatefulWidget {
  const RemoteApp({
    super.key,
    required this.workbench,
    this.temporaryPreferences = false,
  });
  final Workbench workbench;
  final bool temporaryPreferences;
  @override
  State<RemoteApp> createState() => _RemoteAppState();
}

class _RemoteAppState extends State<RemoteApp> {
  static const _key = 'appearance.theme';
  late ThemeMode mode =
      ThemeMode.values
          .where(
            (value) => value.name == widget.workbench.prefs.getString(_key),
          )
          .firstOrNull ??
      ThemeMode.system;
  Future<void> _change(ThemeMode value) async {
    if (mode == value) return;
    setState(() => mode = value);
    try {
      if (await widget.workbench.prefs.setString(_key, value.name)) return;
    } catch (_) {
      // 本次选择仍可用，只有下次启动无法恢复。不要因偏好写入失败中断会话。
    }
    if (!mounted) return;
    widget.workbench.notice = '外观已切换，无法保存到下次启动。';
    widget.workbench.emit();
  }

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'Codex Remote',
    debugShowCheckedModeBanner: false,
    themeMode: mode,
    theme: RemoteTheme.build(Brightness.light),
    darkTheme: RemoteTheme.build(Brightness.dark),
    builder: (context, child) {
      final content = RemoteMotionHost(child: RemoteBackdrop(child: child!));
      if (!widget.temporaryPreferences) return content;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Material(
            color: Theme.of(context).colorScheme.secondaryContainer,
            child: const Padding(
              padding: EdgeInsets.all(8),
              child: Text(
                '无法访问配置目录。关闭窗口后，草稿、已读记录和偏好设置将丢失。',
                textAlign: TextAlign.center,
              ),
            ),
          ),
          Expanded(child: content),
        ],
      );
    },
    home: Workspace(
      workbench: widget.workbench,
      themeMode: mode,
      onTheme: _change,
    ),
  );
}

class Workspace extends StatefulWidget {
  const Workspace({
    super.key,
    required this.workbench,
    required this.themeMode,
    required this.onTheme,
  });
  final ThemeMode themeMode;
  final ValueChanged<ThemeMode> onTheme;
  final Workbench workbench;
  @override
  State<Workspace> createState() => _WorkspaceState();
}

class _WorkspaceState extends State<Workspace> with WidgetsBindingObserver {
  Workbench get w => widget.workbench;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(w.initialize());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    w.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // 返回前台时重新读取服务端快照，不依赖安卓后台常驻进程。
    if (state == AppLifecycleState.resumed) w.setForeground(true);
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden) {
      w.setForeground(false);
    }
  }

  // 「返回」只改变当前可见页面，保留 SSE、草稿和仍在执行的工作。
  // 键中包含主机地址，避免在另一台电脑上碰到相同会话 ID 时沿用旧界面。
  (String, String)? _returnedFrom;
  int _homeRevision = 0;
  bool _opening = false;
  void _back() {
    FocusManager.instance.primaryFocus?.unfocus();
    // Dot 可能是首次打开的详情，此时没有选中过任何普通会话。
    w.closeDot();
    final selected = w.selected;
    if (selected != null) {
      setState(() => _returnedFrom = (w.address, selected['id'].toString()));
    }
  }

  Future<void> _open(String id) async {
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() => _returnedFrom = null);
    final api = w.api;
    await w.select(id);
    if (mounted &&
        w.api == api &&
        w.selected?['id'] == id &&
        w.capable('send')) {
      unawaited(w.guard(w.loadSessionOptions));
    }
  }

  Future<void> _newThread({
    bool fromChat = false,
    bool addProject = false,
  }) async {
    if (_opening || !w.connected || w.pending('__new__') != null) return;
    _opening = true;
    final api = w.api;
    try {
      await w.guard(w.loadSessionOptions);
      if (!mounted || w.api != api || !w.connected) return;
      if (addProject && w.sessionOptions['projectCreation'] != true) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('当前主机暂不支持添加项目。')));
        return;
      }
      // 从对话的更多菜单进入时继承原会话的真实项目；从首页进入时尊重当前筛选。
      final project = fromChat
          ? (threadProject(w.selected, w.projects)?['id']?.toString() ?? '')
          : w.projects.any((p) => p['id'] == w.projectId)
          ? w.projectId
          : '';
      final created = await Navigator.of(context).push<bool>(
        MaterialPageRoute(
          builder: (_) => SelectionHost(
            child: NewThreadSheet(
              w: w,
              initialProject: project,
              fullPage: true,
              startWithProject: addProject,
            ),
          ),
        ),
      );
      if (!mounted || created != true || w.selected == null) return;
      setState(() {
        _returnedFrom = null;
        // 新建后工作台会选中目标项目和新会话，清除上次的搜索与局部状态标签。
        _homeRevision++;
      });
    } finally {
      _opening = false;
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: w,
    builder: (context, _) => RemoteEntrance(
      identity: (w.restoring, w.ready, w.address),
      offset: 6,
      onComplete: w.emit,
      child: _buildWorkspace(context),
    ),
  );

  Widget _buildWorkspace(BuildContext context) {
    if (w.restoring) {
      return Scaffold(
        body: SafeArea(
          child: Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const CircularProgressIndicator(),
                const SizedBox(height: 24),
                const Text('正在使用上次的连接…'),
                const SizedBox(height: 8),
                TextButton(
                  onPressed: () {
                    w.changeConnection();
                    showHostManagement(context, w);
                  },
                  child: const Text('主机管理'),
                ),
              ],
            ),
          ),
        ),
      );
    }
    if (!w.ready) return LoginPage(w: w);
    final selected = w.selected;
    final dot = w.dot;
    final wide = MediaQuery.sizeOf(context).width >= 840;
    final showing =
        dot != null ||
        (selected != null &&
            (wide || _returnedFrom != (w.address, selected['id'].toString())));
    final showHome = wide || !showing;
    final sidebar = ThreadList(
      key: ValueKey((w.address, _homeRevision)),
      w: w,
      visible: showHome,
      wide: wide,
      onOpen: _open,
      onNew: _newThread,
      onAddProject: () => _newThread(addProject: true),
      themeMode: widget.themeMode,
      onTheme: widget.onTheme,
      notices: wide ? null : _notices(false),
    );
    // 仅对话层挂载可见的阅读视口。离开对话后，后台完成的轮次不会被自动标为已读。
    return PopScope(
      canPop: dot == null && (wide || !showing),
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && (dot != null || (!wide && showing))) _back();
      },
      child: Scaffold(
        body: SafeArea(
          top: false,
          child: Row(
            children: [
              Expanded(
                flex: wide
                    ? 0
                    : showHome
                    ? 1
                    : 0,
                child: SizedBox(
                  width: wide
                      ? 356
                      : showHome
                      ? null
                      : 0,
                  child: sidebar,
                ),
              ),
              if (wide) const VerticalDivider(width: 1),
              // Dot 拥有独立视口，隐藏普通详情的审批、编辑器和连接提示。
              // 窄屏只隐藏首页，避免返回时丢失搜索、筛选和列表滚动位置。
              if (dot != null)
                Expanded(
                  child: DotConversation(
                    key: ObjectKey(dot),
                    session: dot,
                    host: w.hostLabel,
                    foreground: w.foreground,
                    wide: wide,
                    onBack: _back,
                  ),
                )
              else if (wide || showing)
                Expanded(
                  child: Column(
                    children: [
                      WorkspaceHeader(
                        w: w,
                        wide: wide,
                        onBack: _back,
                        onNew: () => _newThread(fromChat: true),
                      ),
                      _notices(showing),
                      Expanded(
                        child: showing
                            ? Conversation(w: w)
                            : Center(
                                child: SingleChildScrollView(
                                  padding: const EdgeInsets.all(24),
                                  child: Column(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      const BrandMark(),
                                      const SizedBox(height: 18),
                                      Text(
                                        '选择一个会话查看进展',
                                        style: Theme.of(context)
                                            .textTheme
                                            .titleLarge,
                                      ),
                                      const SizedBox(height: 24),
                                      FilledButton.icon(
                                        onPressed:
                                            w.connected &&
                                                w.pending('__new__') == null
                                            ? _newThread
                                            : null,
                                        icon: const Icon(Icons.add),
                                        label: const Text('新建会话'),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                      ),
                    ],
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  /// 首页保留连接、创建结果提示，对话内再补充本次会话的待核对操作。
  /// 提示较长或键盘弹出时允许其独立滚动，不挤走所有消息和编辑区。
  Widget _notices(bool detail) {
    final operations = w.operations.where(
      (op) =>
          op['threadId'] == '__new__' ||
          (detail && op['threadId'] == w.selected?['id']),
    );
    if (w.notice.isEmpty && w.connected && operations.isEmpty) {
      return const SizedBox.shrink();
    }
    return ConstrainedBox(
      constraints: BoxConstraints(
        maxHeight:
            (MediaQuery.sizeOf(context).height -
                MediaQuery.viewInsetsOf(context).bottom) *
            .24,
      ),
      child: SingleChildScrollView(
        primary: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (w.notice.isNotEmpty)
              Material(
                color: Theme.of(context).colorScheme.secondaryContainer,
                child: ListTile(
                  dense: true,
                  title: Text(w.notice),
                  trailing: IconButton(
                    tooltip: '关闭提示',
                    icon: const Icon(Icons.close),
                    onPressed: w.dismissNotice,
                  ),
                ),
              ),
            if (w.recovery.isNotEmpty)
              DesktopRecovery(w: w)
            else if (!w.connected)
              Padding(
                padding: const EdgeInsets.all(10),
                child: Text(
                  !w.streamConnected
                      ? '实时连接断开，正在重连。草稿已保留。'
                      : '主机尚未连接 Codex 桌面，暂时无法发送。',
                ),
              ),
            for (final op in operations)
              PendingOperation(key: ValueKey(op['id']), w: w, op: op),
          ],
        ),
      ),
    );
  }
}

class LoginPage extends StatefulWidget {
  const LoginPage({super.key, required this.w});
  final Workbench w;
  @override
  State<LoginPage> createState() => _LoginPageState();
}

class _LoginPageState extends State<LoginPage> {
  late final TextEditingController server = TextEditingController(
    text: widget.w.address,
  );
  late final password = TextEditingController(text: widget.w.rememberedToken);
  bool hidden = true;
  @override
  void dispose() {
    server.dispose();
    password.dispose();
    super.dispose();
  }

  /// 粘贴完整链接后立即填好两个字段；新链接的口令覆盖旧值，避免切换主机时用错 Token。
  /// 普通地址和编辑中的不完整链接不改写，最终错误由登录流程统一展示。
  void extractLoginLink() {
    try {
      final connection = connectionInput(server.text);
      if (connection.token == null) return;
      password.text = connection.token!;
      final address = connection.address.toString();
      server.value = TextEditingValue(
        text: address,
        selection: TextSelection.collapsed(offset: address.length),
      );
    } on ApiException {
      // 输入过程中允许尚未完成的 URL，避免逐字输入时弹出错误或打断光标。
    }
  }

  Future<void> submit() async {
    if (widget.w.loginBusy || widget.w.hostBusy) return;
    extractLoginLink();
    await widget.w.login(server.text, password.text);
    if (mounted && widget.w.ready) password.clear();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    body: SafeArea(
      child: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(28),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 440),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const BrandMark(size: 44),
                const SizedBox(height: 24),
                Text(
                  'Codex Remote',
                  style: Theme.of(context).textTheme.headlineLarge
                      ?.copyWith(fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 10),
                const Text('连接你的主机，让工作继续。'),
                const SizedBox(height: 24),
                if (supportsConnectionScan) ...[
                  SizedBox(
                    width: double.infinity,
                    child: FilledButton.icon(
                      onPressed: widget.w.loginBusy || widget.w.hostBusy
                          ? null
                          : () => showScanConnection(context, widget.w),
                      icon: const Icon(Icons.qr_code_scanner),
                      label: const Text('扫码连接'),
                    ),
                  ),
                  const SizedBox(height: 16),
                  const Text('或手动输入／粘贴连接链接'),
                ] else
                  const Text('手动输入／粘贴连接链接'),
                const SizedBox(height: 36),
                // 手动登录与扫码共享同一个验证入口，键盘弹出时整页可滚动。
                Container(
                  decoration: BoxDecoration(
                    border: Border.all(
                      color: Theme.of(context).colorScheme.outlineVariant,
                    ),
                    borderRadius: BorderRadius.circular(20),
                  ),
                  padding: const EdgeInsets.all(18),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      TextField(
                        controller: server,
                        enabled: !widget.w.loginBusy,
                        keyboardType: TextInputType.url,
                        autocorrect: false,
                        onChanged: (_) => extractLoginLink(),
                        decoration: const InputDecoration(
                          labelText: '主机地址',
                          hintText: 'http://192.168.1.100:3210',
                          helperText: '粘贴登录链接，自动填写 Token',
                        ),
                      ),
                      const SizedBox(height: 20),
                      TextField(
                        controller: password,
                        enabled: !widget.w.loginBusy,
                        obscureText: hidden,
                        autocorrect: false,
                        enableSuggestions: false,
                        decoration: InputDecoration(
                          labelText: 'Token（访问口令）',
                          helperText: '连接成功后自动记住，下次打开无需再次输入',
                          suffixIcon: IconButton(
                            tooltip: hidden ? '显示口令' : '隐藏口令',
                            onPressed: () => setState(() => hidden = !hidden),
                            icon: RemoteSwap(
                              child: Icon(
                                key: ValueKey(hidden),
                                hidden
                                    ? Icons.visibility_outlined
                                    : Icons.visibility_off_outlined,
                              ),
                            ),
                          ),
                        ),
                        onSubmitted: (_) => submit(),
                      ),
                      RemoteVisibility(
                        visible: widget.w.error.isNotEmpty,
                        child: Padding(
                          padding: const EdgeInsets.only(top: 16),
                          child: Text(
                            widget.w.error,
                            style: TextStyle(
                              color: Theme.of(context).colorScheme.error,
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(height: 24),
                      SizedBox(
                        width: double.infinity,
                        height: 52,
                        child: FilledButton(
                          onPressed: widget.w.loginBusy || widget.w.hostBusy
                              ? null
                              : submit,
                          child: RemoteSwap(
                            child: Text(
                              widget.w.loginBusy ? '正在连接…' : '连接主机',
                              key: ValueKey(widget.w.loginBusy),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 24),
                TextButton(
                  onPressed: widget.w.loginBusy || widget.w.hostBusy
                      ? null
                      : () => showHostManagement(context, widget.w),
                  child: const Text('主机管理'),
                ),
                Text(
                  '主机先运行 codex-remote.exe。口令见主机的 .runtime/access.txt。公网连接请使用 HTTPS 或加密 VPN。',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ],
            ),
          ),
        ),
      ),
    ),
  );
}

class PendingOperation extends StatelessWidget {
  const PendingOperation({super.key, required this.w, required this.op});
  final Workbench w;
  final Json op;
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
    child: Card(
      child: Padding(
        padding: const EdgeInsets.all(10),
        child: Wrap(
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 8,
          children: [
            Text(w.isWriting(op) ? '操作提交中…' : '上次操作结果待确认'),
            TextButton(
              onPressed: w.isWriting(op) ? null : () => w.query(op),
              child: const Text('查询结果'),
            ),
            TextButton(
              onPressed: w.isWriting(op)
                  ? null
                  : () async {
                      final confirmed = await showRemoteDialog<bool>(
                        context: context,
                        builder: (context) => AlertDialog(
                          title: const Text('已核对操作结果？'),
                          content: const Text(
                            '请先核对会话历史，确认上次操作是否已经执行。解除等待后不会自动重新发送。',
                          ),
                          actions: [
                            TextButton(
                              onPressed: () => Navigator.pop(context, false),
                              child: const Text('继续核对'),
                            ),
                            FilledButton(
                              onPressed: () => Navigator.pop(context, true),
                              child: const Text('已核对，解除等待'),
                            ),
                          ],
                        ),
                      );
                      if (confirmed == true) await w.release(op);
                    },
              child: const Text('核对后解除等待'),
            ),
          ],
        ),
      ),
    ),
  );
}
