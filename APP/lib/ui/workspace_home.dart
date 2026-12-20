import 'dart:async';

import 'package:flutter/material.dart';

import '../host_management.dart';
import '../projects.dart';
import '../workbench.dart';
import 'components/home_sections.dart';
import 'components/inbox.dart';
import 'components/selection_controls.dart';
import 'motion/remote_motion.dart';
import 'theme/remote_theme.dart';

enum _Tab { threads, projects, hosts, settings }

/// 首页只持有导航信息。消息、草稿、主机身份与项目筛选均从同一工作台读取，
/// 横竖屏切换或返回时保留标签和搜索条件，主机变更则由上层的 key 清空。
class ThreadList extends StatefulWidget {
  const ThreadList({
    super.key,
    required this.w,
    required this.onNew,
    this.onOpen,
    this.onAddProject,
    this.visible = true,
    this.wide = false,
    this.notices,
    this.themeMode = ThemeMode.system,
    this.onTheme,
  });
  final Workbench w;
  final VoidCallback onNew;
  final ValueChanged<String>? onOpen;
  final VoidCallback? onAddProject;
  final bool visible, wide;
  final Widget? notices;
  final ThemeMode themeMode;
  final ValueChanged<ThemeMode>? onTheme;

  @override
  State<ThreadList> createState() => _ThreadListState();
}

class _ThreadListState extends State<ThreadList> {
  Workbench get w => widget.w;
  _Tab tab = _Tab.threads;
  InboxFilter filter = InboxFilter.all;
  bool searching = false, unassigned = false;

  void _select(_Tab target) {
    if (target == tab) return;
    FocusManager.instance.primaryFocus?.unfocus();
    // 宽屏切到主机或设置等其他标签时，不能让已隐藏入口的 Dot 还在读消息。
    w.closeDot();
    setState(() => tab = target);
    if (target == _Tab.settings) unawaited(w.codexInfo.refresh());
  }

  // 空字符串在接口中意为不限制项目。「无项目」只在已加载的无归属会话中筛选，
  // 不能把本地占位值作为项目 ID 发送给电脑。
  void _project(String? id) {
    setState(() {
      tab = _Tab.threads;
      filter = InboxFilter.all;
      unassigned = id == null;
      searching = false;
    });
    w.filter(
      project: id ?? '',
      archive: false,
      query: w.search.isEmpty ? null : '',
    );
  }

  Future<void> _chooseProject() async {
    final host = w.address;
    final value = await showSelectionSheet(
      context,
      title: '项目',
      selected: unassigned
          ? 'unassigned'
          : w.projectId.isEmpty
          ? ''
          : 'p:${w.projectId}',
      options: [
        const SelectionOption('', '全部项目'),
        for (final p in w.projects)
          SelectionOption(
            'p:${p['id']}',
            projectName(p),
            description: p['path']?.toString(),
          ),
        const SelectionOption('unassigned', '无项目'),
      ],
    );
    if (!mounted || host != w.address || value == null) return;
    _project(
      value == 'unassigned'
          ? null
          : value.isEmpty
          ? ''
          : value.substring(2),
    );
  }

  void _archive(bool value) {
    setState(() {
      tab = _Tab.threads;
      filter = InboxFilter.all;
      searching = false;
      unassigned = false;
    });
    w.filter(archive: value, project: '', query: w.search.isEmpty ? null : '');
  }

  /// 系统返回先退出当前次级页面，再关闭搜索或归档。隐藏的首页不拦截聊天页的返回动作。
  void _back() {
    if (tab != _Tab.threads) return _select(_Tab.threads);
    if (searching) {
      setState(() => searching = false);
      if (w.search.isNotEmpty) w.filter(query: '');
    } else if (w.archived) {
      _archive(false);
    }
  }

  Future<void> _filters() async {
    final host = w.address;
    final choice = await showRemoteSheet<String>(
      context: context,
      builder: (context) => SafeArea(
        top: false,
        child: SingleChildScrollView(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('筛选会话', style: Theme.of(context).textTheme.titleLarge),
                const SizedBox(height: 8),
                SelectionSummary(
                  icon: Icons.folder_outlined,
                  title: '按项目查看',
                  onTap: () => Navigator.pop(context, 'project'),
                ),
                SelectionSummary(
                  icon: Icons.inventory_2_outlined,
                  title: '归档会话',
                  onTap: () => Navigator.pop(context, 'archive'),
                ),
                SelectionSummary(
                  icon: Icons.filter_alt_off_outlined,
                  title: '清除筛选',
                  onTap: () => Navigator.pop(context, 'clear'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    if (!mounted || w.address != host) return;
    if (choice == 'archive') _archive(true);
    if (choice == 'project') await _chooseProject();
    if (choice == 'clear') _project('');
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.visible) return const SizedBox.shrink();
    final canCreate = w.connected && w.pending('__new__') == null;
    final home = tab == _Tab.threads;
    final content = switch (tab) {
      _Tab.threads => Inbox(
        w: w,
        filter: filter,
        searching: searching,
        unassigned: unassigned,
        wide: widget.wide,
        onProject: _chooseProject,
        onSearch: () => setState(() => searching = true),
        onBack: _back,
        onFilters: _filters,
        onFilter: (value) => setState(() => filter = value),
        onOpen: widget.onOpen ?? w.select,
      ),
      _Tab.projects => ProjectsPage(
        w: w,
        onProject: _project,
        onAdd: canCreate ? widget.onAddProject : null,
      ),
      _Tab.hosts => HostPage(
        w: w,
        onConnected: () {
          if (mounted) _select(_Tab.threads);
        },
      ),
      _Tab.settings => SettingsPage(
        w: w,
        mode: widget.themeMode,
        onTheme: widget.onTheme,
        onArchive: () => _archive(true),
      ),
    };
    return PopScope(
      canPop: home && !searching && !w.archived,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _back();
      },
      child: Column(
        children: [
          Expanded(
            child: RemoteEntrance(
              identity: tab,
              offset: 4,
              child: SafeArea(top: !home, bottom: false, child: content),
            ),
          ),
          if (widget.notices != null) widget.notices!,
          if (!home || !searching)
            _Dock(
              tab: tab,
              select: _select,
              onNew: canCreate ? widget.onNew : null,
            ),
        ],
      ),
    );
  }
}

/// 中间的加号是即时动作，不会先切换标签。整格均可点击，系统放大文字时标签可换行。
class _Dock extends StatelessWidget {
  const _Dock({required this.tab, required this.select, required this.onNew});
  final _Tab tab;
  final ValueChanged<_Tab> select;
  final VoidCallback? onNew;

  @override
  Widget build(BuildContext context) {
    final c = Theme.of(context).colorScheme;
    Widget entry(_Tab target, IconData icon, String title) {
      final active = tab == target;
      final color = active ? c.primary : c.onSurfaceVariant;
      return Expanded(
        child: Semantics(
          button: true,
          selected: active,
          child: InkWell(
            onTap: () => select(target),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 9),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(icon, size: 24, color: color),
                  const SizedBox(height: 4),
                  Text(
                    title,
                    style: TextStyle(
                      fontSize: 12,
                      height: 1.3,
                      fontWeight: active
                          ? RemoteTheme.emphasis
                          : FontWeight.w500,
                      color: color,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    }

    return DecoratedBox(
      decoration: BoxDecoration(
        border: Border(top: BorderSide(color: c.outlineVariant, width: .6)),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8),
        child: Row(
          children: [
            entry(_Tab.threads, Icons.forum_outlined, '会话'),
            entry(_Tab.projects, Icons.folder_outlined, '项目'),
            Expanded(
              child: Center(
                child: IconButton.filled(
                  tooltip: '新建会话',
                  onPressed: onNew,
                  icon: const Icon(Icons.add_rounded, size: 29),
                  style: IconButton.styleFrom(
                    backgroundColor: RemoteTheme.action,
                    foregroundColor: Colors.white,
                    minimumSize: const Size.square(48),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(16),
                    ),
                  ),
                ),
              ),
            ),
            entry(_Tab.hosts, Icons.desktop_windows_outlined, '主机'),
            entry(_Tab.settings, Icons.settings_outlined, '设置'),
          ],
        ),
      ),
    );
  }
}
