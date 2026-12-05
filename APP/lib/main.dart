import 'dart:async';

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'api.dart';
import 'host_management.dart';
import 'scan_connection.dart';
import 'workbench.dart';
import 'session_settings.dart';
import 'conversation.dart';
import 'projects.dart';
import 'ui/theme/remote_theme.dart';
import 'ui/components/workspace_header.dart';
import 'ui/components/brand_mark.dart';
import 'ui/components/thread_status_icon.dart';
import 'ui/components/codex_info_sheet.dart';
import 'ui/motion/remote_motion.dart';
import 'ui/components/selection_controls.dart';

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
  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'Codex Remote',
    debugShowCheckedModeBanner: false,
    theme: RemoteTheme.build(Brightness.light),
    darkTheme: RemoteTheme.build(Brightness.dark),
    builder: (context, child) =>
        RemoteMotionHost(child: RemoteBackdrop(child: child!)),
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
    // 顶栏新建优先继承当前会话归属；桌面历史缺少 ID 时按工作目录匹配。
    // 侧栏“全部项目”只影响筛选，不能覆盖正在查看的项目上下文。
    final currentProject = threadProject(
      w.selected,
      w.projects,
    )?['id']?.toString();
    var project = w.selected != null
        ? currentProject ?? ''
        : (w.projects.any((p) => p['id'] == w.projectId) ? w.projectId : '');
    var settings = {...w.newSettings};
    final chosen = await showRemoteSheet<({String project, Json settings})>(
      context: context,
      builder: (context) => SelectionHost(
        child: StatefulBuilder(
          builder: (context, update) => RemoteFormSheet(
            title: const Text('开始新会话'),
            content: SingleChildScrollView(
              child: SizedBox(
                width: 360,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    SelectionField(
                      label: '项目',
                      value: project,
                      options: [
                        const SelectionOption('', '无项目'),
                        for (final p in w.projects)
                          SelectionOption(
                            p['id'].toString(),
                            projectName(p),
                            description: p['path']?.toString(),
                          ),
                      ],
                      onChanged: (value) => update(() => project = value),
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
      ),
    );
    if (chosen != null) {
      await w.create(chosen.project, settings: chosen.settings);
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
    final wide = MediaQuery.sizeOf(context).width >= 840;
    final sidebar = ThreadList(w: w, onNew: _newThread);
    final content = selected == null
        ? Center(
            child: Padding(
              padding: const EdgeInsets.all(28),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const BrandMark(),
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
        : Conversation(
            w: w,
            topInset:
                (w.notice.isNotEmpty || !w.connected || w.operations.isNotEmpty
                ? 0
                : RemoteTheme.headerHeight(context)),
          );
    return Scaffold(
      drawer: wide ? null : Drawer(child: RemoteBackdrop(child: sidebar)),
      // 抽屉收起后重新检查聊天视口，只有此时实际露出的最新结果才可清除未读。
      onDrawerChanged: (_) => w.emit(),
      body: SafeArea(
        top: false,
        child: Row(
          children: [
            if (wide) SizedBox(width: 300, child: sidebar),
            if (wide) const VerticalDivider(width: 1),
            Expanded(
              child: Stack(
                children: [
                  Padding(
                    padding: EdgeInsets.only(
                      top:
                          selected == null ||
                              w.notice.isNotEmpty ||
                              !w.connected ||
                              w.operations.isNotEmpty
                          ? RemoteTheme.headerHeight(context)
                          : 0,
                    ),
                    child: Column(
                      children: [
                        RemoteVisibility(
                          visible: w.notice.isNotEmpty,
                          child: Material(
                            color: Theme.of(context)
                                .colorScheme
                                .secondaryContainer,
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
                        ),
                        RemoteVisibility(
                          visible: !w.connected,
                          child: Padding(
                            padding: const EdgeInsets.all(10),
                            child: Text(
                              !w.streamConnected
                                  ? '实时连接断开，正在重连。草稿已保留。'
                                  : '主机尚未连接 Codex 桌面，暂时无法发送。',
                            ),
                          ),
                        ),
                        RemoteItemGroup(
                          key: ValueKey((w.address, selected?['id'])),
                          children: [
                            for (final op in w.operations.where(
                              (op) =>
                                  op['threadId'] == '__new__' ||
                                  op['threadId'] == selected?['id'],
                            ))
                              PendingOperation(
                                key: ValueKey(op['id']),
                                w: w,
                                op: op,
                              ),
                          ],
                        ),
                        Expanded(child: content),
                      ],
                    ),
                  ),
                  Positioned(
                    top: 0,
                    left: 0,
                    right: 0,
                    child: WorkspaceHeader(w: w, wide: wide, onNew: _newThread),
                  ),
                ],
              ),
            ),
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
                const SizedBox(height: 36),
                // 连接字段共用轻量材质，长文和键盘由外层滚动区处理。
                GlassPanel(
                  blur: false,
                  padding: const EdgeInsets.all(20),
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
              CodexInfoButton(w: w),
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
          child: SelectionField(
            key: ValueKey(('project-picker', w.address)),
            label: '项目',
            value: w.projects.any((p) => p['id'] == w.projectId)
                ? w.projectId
                : '',
            options: [
              const SelectionOption('', '全部项目'),
              for (final p in w.projects)
                SelectionOption(
                  p['id'].toString(),
                  projectName(p),
                  description: p['path']?.toString(),
                ),
            ],
            onChanged: (value) => w.filter(project: value),
          ),
        ),
        SwitchListTile(
          title: const Text('显示归档会话'),
          dense: true,
          value: w.archived,
          onChanged: (value) => w.filter(archive: value),
        ),
        RemoteVisibility(
          visible: w.loadingThreads,
          child: const LinearProgressIndicator(minHeight: 2),
        ),
        Expanded(
          child: RemoteEntrance(
            // 只在返回的结果变化后入场，逐字输入搜索和追加分页不反复淡出整张旧列表。
            identity: (w.address, w.threads.firstOrNull?['id']),
            offset: 4,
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
                  final indicator = w.indicatorFor(thread);
                  return Padding(
                    key: ValueKey(thread['id']),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 1,
                    ),
                    child: Material(
                      animationDuration: RemoteMotion.duration(
                        context,
                        RemoteMotion.quick,
                      ),
                      color: thread['id'] == w.selected?['id']
                          ? Theme.of(context).colorScheme.secondaryContainer
                          : Colors.transparent,
                      borderRadius: BorderRadius.circular(14),
                      // 保留原列表的最小行高；状态文字过渡不能改变点击区域和排版密度。
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(minHeight: 64),
                        child: ListTile(
                          key: ValueKey('thread:${thread['id']}'),
                          // 仅收紧列表留白，不缩小字体；两行标题和系统大字号仍能自然增高。
                          contentPadding: const EdgeInsets.symmetric(
                            horizontal: 12,
                          ),
                          minTileHeight: 64,
                          visualDensity: VisualDensity.standard,
                          minVerticalPadding: 6,
                          minLeadingWidth: 16,
                          horizontalTitleGap: 10,
                          selected: thread['id'] == w.selected?['id'],
                          selectedTileColor: Colors.transparent,
                          leading: ThreadStatusIcon(indicator: indicator),
                          title: Row(
                            children: [
                              Expanded(
                                child: Text(
                                  thread['title'] ?? thread['preview'] ?? '新会话',
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                              RemoteVisibility(
                                visible: w.unread(thread),
                                axis: Axis.horizontal,
                                child: const Padding(
                                  padding: EdgeInsets.only(left: 8),
                                  child: ThreadUnreadDot(),
                                ),
                              ),
                            ],
                          ),
                          subtitle: RemoteSwap(
                            alignment: Alignment.centerLeft,
                            child: Text(
                              key: ValueKey((
                                threadProjectName(thread, w.projects),
                                indicator.label,
                              )),
                              '${threadProjectName(thread, w.projects)} · ${indicator.label}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          onTap: () {
                            if (Scaffold.maybeOf(context)?.isDrawerOpen ==
                                true) {
                              Navigator.pop(context);
                            }
                            // 选择成功后预取只读模型目录，顶栏才能显示名称而非协议编号。
                            w.select(thread['id']).then((_) {
                              if (w.capable('send')) {
                                unawaited(w.guard(w.loadSessionOptions));
                              }
                            });
                          },
                        ),
                      ),
                    ),
                  );
                },
              ),
            ),
          ),
        ),
        HostManagementEntry(w: w),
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
