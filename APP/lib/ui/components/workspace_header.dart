import 'package:flutter/material.dart';

import '../../projects.dart';
import '../../workbench.dart';
import '../theme/remote_theme.dart';
import 'press_feedback.dart';
import 'thread_details_sheet.dart';
import '../motion/remote_motion.dart';

/// 顶栏覆盖在消息上方。只监听调用方传入的工作台，不缓存模型设置或任务状态。
/// 标题详情聚焦会话与项目；原有连接小点继续显示，右侧保留刷新和新建入口。
class WorkspaceHeader extends StatelessWidget {
  const WorkspaceHeader({
    super.key,
    required this.w,
    required this.wide,
    required this.onNew,
  });
  final Workbench w;
  final bool wide;
  final VoidCallback onNew;

  Widget _circle({
    required String label,
    required IconData icon,
    required VoidCallback? onPressed,
    bool busy = false,
  }) => PressFeedback(
    enabled: onPressed != null,
    child: GlassPanel(
      grouped: true,
      radius: 24,
      padding: EdgeInsets.zero,
      child: SizedBox(
        width: RemoteTheme.chromeSize,
        height: RemoteTheme.chromeSize,
        child: IconButton(
          tooltip: label,
          onPressed: onPressed,
          icon: RemoteSwap(
            child: busy
                ? const SizedBox(
                    key: ValueKey('busy'),
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : Icon(icon, key: ValueKey(icon), size: 22),
          ),
        ),
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final selected = w.selected;
    final status = !w.streamConnected
        ? '连接断开 · 正在重连'
        : w.status['connected'] != true
        ? '等待 Codex 桌面连接'
        : selected == null
        ? '已连接主机'
        : w.capable('send')
        ? statusLabel(selected['status'])
        : '当前会话仅供查看';
    final chrome = SafeArea(
      bottom: false,
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: RemoteTheme.floatInset,
          vertical: 10,
        ),
        child: LayoutBuilder(
          builder: (context, constraints) {
            return BackdropGroup(
              child: Row(
                children: [
                  if (!wide) ...[
                    _circle(
                      label: '打开会话列表',
                      icon: Icons.menu,
                      onPressed: () => Scaffold.of(context).openDrawer(),
                    ),
                    const SizedBox(width: 8),
                  ],
                  Expanded(
                    child: PressFeedback(
                      enabled: selected != null,
                      child: GlassPanel(
                        grouped: true,
                        radius: 26,
                        padding: EdgeInsets.zero,
                        child: Material(
                          type: MaterialType.transparency,
                          child: InkWell(
                            key: const ValueKey('workspace-title'),
                            borderRadius: BorderRadius.circular(26),
                            onTap: selected == null
                                ? null
                                : () => showThreadDetails(context, w),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 13,
                                vertical: 7,
                              ),
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    selected?['title'] ?? 'Codex Remote',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      fontSize: 15,
                                      height: 1.2,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                  const SizedBox(height: 2),
                                  Row(
                                    children: [
                                      Tooltip(
                                        message: status,
                                        child: Icon(
                                          Icons.circle,
                                          size: 6,
                                          color: w.connected
                                              ? const Color(0xff3b8066)
                                              : Theme.of(context)
                                                    .colorScheme
                                                    .error,
                                        ),
                                      ),
                                      const SizedBox(width: 5),
                                      Expanded(
                                        child: Text(
                                          selected == null
                                              ? status
                                              : threadProjectName(
                                                  selected,
                                                  w.projects,
                                                ),
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: Theme.of(context)
                                              .textTheme
                                              .labelSmall
                                              ?.copyWith(
                                                fontSize: 10,
                                                height: 1.3,
                                              ),
                                        ),
                                      ),
                                    ],
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  // 模型与审核设置只保留输入区入口，顶部使用 44dp 刷新键，腾出标题空间。
                  _circle(
                    label: selected == null ? '刷新工作台' : '刷新会话',
                    icon: Icons.refresh,
                    busy: w.loadingDetail || w.loadingThreads,
                    onPressed: w.loadingDetail || w.loadingThreads
                        ? null
                        : () {
                            // 只读取当前快照，不清空草稿，也不产生新的模型任务。
                            if (w.loadingDetail || w.loadingThreads) return;
                            if (w.selected == null) {
                              w.refreshAll();
                            } else {
                              w.refreshDetail();
                            }
                          },
                  ),
                  const SizedBox(width: 8),
                  _circle(
                    label: '新建会话',
                    icon: Icons.edit_square,
                    onPressed: w.connected && w.pending('__new__') == null
                        ? onNew
                        : null,
                  ),
                ],
              ),
            );
          },
        ),
      ),
    );
    // 顶部渐隐覆盖系统状态栏与胶囊间隙，避免正文从空隙穿过时和标题抢对比度。
    // 渐隐不接管触摸，也不占消息视口；底端透明，保留浮动玻璃的视觉边界。
    final surface = Theme.of(context).colorScheme.surface;
    return Stack(
      clipBehavior: Clip.none,
      children: [
        Positioned(
          top: 0,
          left: 0,
          right: 0,
          bottom: -18,
          child: IgnorePointer(
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [
                    surface,
                    surface.withValues(alpha: .98),
                    surface.withValues(alpha: 0),
                  ],
                  stops: const [0, .8, 1],
                ),
              ),
            ),
          ),
        ),
        chrome,
      ],
    );
  }
}
