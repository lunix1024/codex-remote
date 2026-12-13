import 'package:flutter/material.dart';

import '../../projects.dart';
import '../../workbench.dart';
import '../theme/remote_theme.dart';
import 'thread_details_sheet.dart';

enum _ChatAction { details, refresh, create }

/// 主导航由外层工作台掌握，标题行只负责当前会话的上下文。
/// 手机使用返回键，宽屏左侧保留同等宽度的空位，让标题始终相对阅读区居中。
class WorkspaceHeader extends StatelessWidget {
  const WorkspaceHeader({
    super.key,
    required this.w,
    required this.wide,
    required this.onNew,
    this.onBack,
  });
  final Workbench w;
  final bool wide;
  final VoidCallback onNew;
  final VoidCallback? onBack;

  /// 把低频的刷新和同项目新建收进更多菜单。打开菜单期间仍同步连接和操作状态，
  /// 避免用户在主机已断开、或上一条创建结果尚未确认时重复提交。
  Future<void> _actions(BuildContext context) async {
    final host = w.address, thread = w.selected?['id'];
    final action = await showRemoteSheet<_ChatAction>(
      context: context,
      builder: (sheetContext) => SafeArea(
        top: false,
        child: ListenableBuilder(
          listenable: w,
          builder: (context, _) {
            final refreshing = w.loadingDetail || w.loadingThreads;
            Widget option(
              _ChatAction action,
              IconData icon,
              String name, {
              bool enabled = true,
            }) => ListTile(
              leading: Icon(icon),
              title: Text(name),
              enabled: enabled,
              onTap: enabled ? () => Navigator.pop(sheetContext, action) : null,
            );
            return SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(8, 0, 8, 12),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (thread != null)
                    option(_ChatAction.details, Icons.info_outline, '会话详情'),
                  option(
                    _ChatAction.refresh,
                    Icons.refresh,
                    thread == null ? '刷新工作台' : '刷新会话',
                    enabled: !refreshing,
                  ),
                  option(
                    _ChatAction.create,
                    Icons.edit_square,
                    '新建会话',
                    enabled: w.connected && w.pending('__new__') == null,
                  ),
                ],
              ),
            );
          },
        ),
      ),
    );
    // 菜单打开后可能通过桌面事件切走原会话，不能把旧选择执行到另一个项目。
    if (!context.mounted || w.address != host || w.selected?['id'] != thread) {
      return;
    }
    switch (action) {
      case _ChatAction.details:
        showThreadDetails(context, w);
      case _ChatAction.refresh:
        if (w.loadingDetail || w.loadingThreads) return;
        if (thread == null) {
          await w.refreshAll();
        } else {
          await w.refreshDetail();
        }
      case _ChatAction.create:
        if (w.connected && w.pending('__new__') == null) onNew();
      case null:
        break;
    }
  }

  @override
  Widget build(BuildContext context) {
    final selected = w.selected;
    final scheme = Theme.of(context).colorScheme;
    final status = !w.streamConnected
        ? '连接断开 · 正在重连'
        : w.status['connected'] != true
        ? '等待 Codex 桌面连接'
        : selected == null
        ? '已连接主机'
        : w.capable('send')
        ? statusLabel(selected['status'])
        : '当前会话仅供查看';
    return Material(
      color: scheme.surface,
      child: SafeArea(
        bottom: false,
        child: DecoratedBox(
          decoration: BoxDecoration(
            border: Border(
              bottom: BorderSide(color: scheme.outlineVariant, width: .7),
            ),
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
            child: Row(
              children: [
                if (wide)
                  const SizedBox(width: 48)
                else
                  IconButton(
                    tooltip: '返回会话列表',
                    icon: const Icon(Icons.arrow_back_rounded),
                    onPressed: onBack ?? () => Navigator.maybePop(context),
                  ),
                Expanded(
                  child: InkWell(
                    key: const ValueKey('workspace-title'),
                    borderRadius: BorderRadius.circular(12),
                    onTap: selected == null
                        ? null
                        : () => showThreadDetails(context, w),
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(minHeight: 52),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Text(
                            selected?['title'] ?? 'Codex Remote',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 17,
                              height: 1.35,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Row(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              Tooltip(
                                message: status,
                                child: Icon(
                                  Icons.circle,
                                  size: 6,
                                  color: w.connected
                                      ? const Color(0xff3b8066)
                                      : scheme.error,
                                ),
                              ),
                              const SizedBox(width: 5),
                              Flexible(
                                child: Text(
                                  selected == null
                                      ? status
                                      : threadProjectName(selected, w.projects),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 13,
                                    height: 1.3,
                                    color: scheme.onSurfaceVariant,
                                  ),
                                ),
                              ),
                              if (selected != null)
                                Icon(
                                  Icons.keyboard_arrow_down_rounded,
                                  size: 16,
                                  color: scheme.onSurfaceVariant,
                                ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
                IconButton(
                  tooltip: '更多操作',
                  onPressed: () => _actions(context),
                  icon: const Icon(Icons.more_horiz),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
