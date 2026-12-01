import 'dart:async';

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'api.dart';
import 'workbench.dart';
import 'session_settings.dart';
import 'conversation.dart';
import 'projects.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(
    RemoteApp(workbench: Workbench(await SharedPreferences.getInstance())),
  );
}

/// 原生组件跟随系统深浅色模式，全部页面由同一个工作台状态驱动。
class RemoteApp extends StatelessWidget {
  const RemoteApp({super.key, required this.workbench});
  final Workbench workbench;
  ThemeData _theme(Brightness brightness) => ThemeData(
    colorScheme: ColorScheme.fromSeed(
      seedColor: const Color(0xff24644b),
      brightness: brightness,
    ),
    useMaterial3: true,
    inputDecorationTheme: const InputDecorationTheme(
      border: OutlineInputBorder(),
      alignLabelWithHint: true,
    ),
    appBarTheme: const AppBarTheme(centerTitle: false),
  );
  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'Codex Remote',
    debugShowCheckedModeBanner: false,
    theme: _theme(Brightness.light),
    darkTheme: _theme(Brightness.dark),
    home: Workspace(workbench: workbench),
  );
}

class Workspace extends StatefulWidget {
  const Workspace({super.key, required this.workbench});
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

  Future<void> _newThread() async {
    await w.guard(w.loadSessionOptions);
    if (!mounted) return;
    var project = w.projectId;
    var settings = {...w.newSettings};
    final chosen = await showDialog<({String project, Json settings})>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, update) => AlertDialog(
          title: const Text('开始新会话'),
          content: SingleChildScrollView(
            child: SizedBox(
              width: 360,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  DropdownButtonFormField<String>(
                    initialValue: project,
                    isExpanded: true,
                    decoration: const InputDecoration(labelText: '项目'),
                    items: [
                      const DropdownMenuItem(value: '', child: Text('无项目')),
                      ...w.projects.map(
                        (p) => DropdownMenuItem(
                          value: p['id'].toString(),
                          child: Text(
                            projectName(p),
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ),
                    ],
                    onChanged: (value) => update(() => project = value ?? ''),
                  ),
                  const SizedBox(height: 16),
                  SessionSettingsFields(
                    options: w.sessionOptions,
                    value: settings,
                    onChanged: (value) => update(() => settings = value),
                  ),
                  const SizedBox(height: 16),
                  const Text('任务将在主机上执行。无项目会话使用后端默认工作目录。'),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, (
                project: project,
                settings: settings,
              )),
              child: const Text('创建会话'),
            ),
          ],
        ),
      ),
    );
    if (chosen != null) {
      await w.create(chosen.project, settings: chosen.settings);
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: w,
    builder: (context, _) {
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
                    onPressed: w.changeConnection,
                    child: const Text('更换地址或 Token'),
                  ),
                ],
              ),
            ),
          ),
        );
      }
      if (!w.ready) return LoginPage(w: w);
      final selected = w.selected;
      final wide = MediaQuery.sizeOf(context).width >= 840;
      final sidebar = ThreadList(w: w, onNew: _newThread);
      final content = selected == null
          ? Center(
              child: Padding(
                padding: const EdgeInsets.all(28),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(Icons.terminal_rounded, size: 48),
                    const SizedBox(height: 24),
                    Text(
                      '继续手头的事。',
                      style: Theme.of(context).textTheme.headlineMedium,
                    ),
                    const SizedBox(height: 12),
                    const Text(
                      '选择一个会话查看进展，\n或开始一项新任务。',
                      textAlign: TextAlign.center,
                    ),
                    const SizedBox(height: 24),
                    FilledButton.icon(
                      onPressed: w.connected && w.pending('__new__') == null
                          ? _newThread
                          : null,
                      icon: const Icon(Icons.add),
                      label: const Text('新建会话'),
                    ),
                  ],
                ),
              ),
            )
          : Conversation(w: w);
      return Scaffold(
        appBar: AppBar(
          toolbarHeight: selected != null ? 80 : kToolbarHeight,
          title: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (selected != null)
                Tooltip(
                  message:
                      selected['cwd']?.toString() ??
                      threadProjectName(selected, w.projects),
                  child: Row(
                    children: [
                      const Icon(Icons.folder_outlined, size: 13),
                      const SizedBox(width: 5),
                      Expanded(
                        child: Text(
                          threadProjectName(selected, w.projects),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: Theme.of(context).textTheme.labelSmall,
                        ),
                      ),
                    ],
                  ),
                ),
              Text(
                selected?['title'] ?? 'Codex Remote',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.w600,
                ),
              ),
              Text(
                !w.streamConnected
                    ? '连接断开 · 正在重连'
                    : w.status['connected'] != true
                    ? '等待 Codex 桌面连接'
                    : selected == null
                    ? '已连接主机'
                    : w.capable('send')
                    ? statusLabel(selected['status'])
                    : '当前会话仅供查看',
                style: Theme.of(context).textTheme.labelSmall,
              ),
            ],
          ),
          actions: [
            if (w.active && w.capable('interrupt'))
              TextButton(
                onPressed: w.canWrite ? w.stop : null,
                child: const Text('停止'),
              ),
            IconButton(
              tooltip: '刷新',
              onPressed: () {
                w.refreshAll();
                w.refreshDetail();
              },
              icon: const Icon(Icons.refresh),
            ),
            PopupMenuButton<String>(
              tooltip: '连接设置',
              onSelected: (value) {
                if (value == 'logout') w.logout();
                if (value == 'change') w.changeConnection();
              },
              itemBuilder: (_) => [
                PopupMenuItem(enabled: false, child: Text(w.address)),
                const PopupMenuItem(
                  value: 'change',
                  child: Text('更换地址或 Token'),
                ),
                const PopupMenuItem(value: 'logout', child: Text('退出并清除登录信息')),
              ],
            ),
          ],
        ),
        drawer: wide ? null : Drawer(child: sidebar),
        body: SafeArea(
          top: false,
          child: Row(
            children: [
              if (wide) SizedBox(width: 300, child: sidebar),
              if (wide) const VerticalDivider(width: 1),
              Expanded(
                child: Column(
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
                    if (!w.connected)
                      Padding(
                        padding: const EdgeInsets.all(10),
                        child: Text(
                          !w.streamConnected
                              ? '实时连接断开，正在重连。草稿已保留。'
                              : '主机尚未连接 Codex 桌面，暂时无法发送。',
                        ),
                      ),
                    for (final op in w.operations.where(
                      (op) =>
                          op['threadId'] == '__new__' ||
                          op['threadId'] == selected?['id'],
                    ))
                      PendingOperation(w: w, op: op),
                    Expanded(child: content),
                  ],
                ),
              ),
            ],
          ),
        ),
      );
    },
  );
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

  Future<void> submit() async {
    // 主机生成的网页登录链接也能粘贴；验证成功后只写入系统安全存储。
    var secret = password.text;
    final uri = Uri.tryParse(server.text.trim());
    final tokens = [...?uri?.queryParametersAll['token']];
    if (uri != null && uri.fragment.isNotEmpty) {
      tokens.addAll(Uri(query: uri.fragment).queryParametersAll['token'] ?? []);
    }
    if (secret.isEmpty && tokens.length == 1) secret = tokens.single;
    await widget.w.login(server.text, secret);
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
                Icon(
                  Icons.terminal_rounded,
                  size: 44,
                  color: Theme.of(context).colorScheme.primary,
                ),
                const SizedBox(height: 24),
                Text(
                  'Codex Remote',
                  style: Theme.of(context).textTheme.headlineLarge
                      ?.copyWith(fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 10),
                const Text('连接你的主机，让工作继续。'),
                const SizedBox(height: 36),
                TextField(
                  controller: server,
                  enabled: !widget.w.loginBusy,
                  keyboardType: TextInputType.url,
                  autocorrect: false,
                  decoration: const InputDecoration(
                    labelText: '主机地址',
                    hintText: 'http://192.168.1.100:3210',
                    helperText: '手机和主机需在同一网络或通过 VPN 互通',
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
                      icon: Icon(
                        hidden
                            ? Icons.visibility_outlined
                            : Icons.visibility_off_outlined,
                      ),
                    ),
                  ),
                  onSubmitted: (_) => submit(),
                ),
                if (widget.w.error.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 16),
                    child: Text(
                      widget.w.error,
                      style: TextStyle(
                        color: Theme.of(context).colorScheme.error,
                      ),
                    ),
                  ),
                const SizedBox(height: 24),
                SizedBox(
                  width: double.infinity,
                  height: 52,
                  child: FilledButton(
                    onPressed: widget.w.loginBusy ? null : submit,
                    child: Text(widget.w.loginBusy ? '正在连接…' : '连接主机'),
                  ),
                ),
                const SizedBox(height: 24),
                Text(
                  '主机先运行 remote-codex.exe。口令见主机的 .runtime/access.txt。公网连接请使用 HTTPS 或加密 VPN。',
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

/// 筛选、搜索与分页均使用现有后端接口，保留移动端侧栏上下文。
class ThreadList extends StatelessWidget {
  const ThreadList({super.key, required this.w, required this.onNew});
  final Workbench w;
  final VoidCallback onNew;
  @override
  Widget build(BuildContext context) => SafeArea(
    child: Column(
      children: [
        Padding(
          padding: const EdgeInsets.all(16),
          child: Row(
            children: [
              const Expanded(
                child: Text(
                  '会话',
                  style: TextStyle(fontSize: 22, fontWeight: FontWeight.w600),
                ),
              ),
              IconButton(
                tooltip: '新建会话',
                onPressed: w.connected && w.pending('__new__') == null
                    ? onNew
                    : null,
                icon: const Icon(Icons.add),
              ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: TextFormField(
            key: ValueKey(w.ready),
            initialValue: w.search,
            decoration: const InputDecoration(
              hintText: '搜索会话',
              prefixIcon: Icon(Icons.search),
              isDense: true,
            ),
            onChanged: (value) => w.filter(query: value),
          ),
        ),
        Padding(
          padding: const EdgeInsets.all(16),
          child: DropdownButtonFormField<String>(
            key: ValueKey(w.projectId),
            initialValue: w.projects.any((p) => p['id'] == w.projectId)
                ? w.projectId
                : '',
            isExpanded: true,
            decoration: const InputDecoration(labelText: '项目', isDense: true),
            items: [
              const DropdownMenuItem(value: '', child: Text('全部项目')),
              ...w.projects.map(
                (p) => DropdownMenuItem(
                  value: p['id'].toString(),
                  child: Text(projectName(p), overflow: TextOverflow.ellipsis),
                ),
              ),
            ],
            onChanged: (value) => w.filter(project: value ?? ''),
          ),
        ),
        SwitchListTile(
          title: const Text('显示归档会话'),
          dense: true,
          value: w.archived,
          onChanged: (value) => w.filter(archive: value),
        ),
        if (w.loadingThreads) const LinearProgressIndicator(minHeight: 2),
        Expanded(
          child: RefreshIndicator(
            onRefresh: w.loadThreads,
            child: ListView.builder(
              physics: const AlwaysScrollableScrollPhysics(),
              itemCount: w.threads.length + 1,
              itemBuilder: (context, i) {
                if (i == w.threads.length) {
                  return Padding(
                    padding: const EdgeInsets.all(20),
                    child: w.threadCursor != null
                        ? TextButton(
                            onPressed: w.loadingThreads
                                ? null
                                : () => w.loadThreads(more: true),
                            child: const Text('加载更多会话'),
                          )
                        : Text(
                            w.threads.isEmpty ? '暂无会话，下拉刷新或新建。' : '已显示全部会话',
                            textAlign: TextAlign.center,
                            style: Theme.of(context).textTheme.bodySmall,
                          ),
                  );
                }
                final thread = w.threads[i];
                return ListTile(
                  selected: thread['id'] == w.selected?['id'],
                  selectedTileColor: Theme.of(context)
                      .colorScheme
                      .secondaryContainer,
                  leading: const Icon(Icons.chat_bubble_outline, size: 20),
                  title: Text(
                    thread['title'] ?? thread['preview'] ?? '新会话',
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                  subtitle: Text(
                    '${threadProjectName(thread, w.projects)} · ${statusLabel(thread['status'])}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  onTap: () {
                    if (Scaffold.maybeOf(context)?.isDrawerOpen == true) {
                      Navigator.pop(context);
                    }
                    w.select(thread['id']);
                  },
                );
              },
            ),
          ),
        ),
        const Padding(
          padding: EdgeInsets.all(16),
          child: Text('与 Codex 桌面共享同一个任务', style: TextStyle(fontSize: 12)),
        ),
      ],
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
                      final confirmed = await showDialog<bool>(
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
