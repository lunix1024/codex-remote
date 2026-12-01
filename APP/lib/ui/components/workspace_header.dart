import 'package:flutter/material.dart';

import '../../host_management.dart';

import '../../projects.dart';
import '../../workbench.dart';
import '../theme/remote_theme.dart';
import 'press_feedback.dart';

/// 顶栏覆盖在消息上方。只监听调用方传入的工作台，不缓存模型设置或任务状态。
/// 连接操作收进标题详情，右侧留给直接可达的新建按钮，与左侧抽屉按钮镜像。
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
          icon: busy
              ? const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : Icon(icon, size: 22),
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
                      child: GlassPanel(
                        grouped: true,
                        radius: 26,
                        padding: EdgeInsets.zero,
                        child: Material(
                          type: MaterialType.transparency,
                          child: InkWell(
                            borderRadius: BorderRadius.circular(26),
                            onTap: () => _showDetails(context, status),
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

  /// 完整标题、真实状态与连接管理保留在详情面板，避免主屏堆积低频操作。
  void _showDetails(BuildContext context, String status) {
    // 详情面板关闭后仍使用页面上下文打开管理面板，避免访问已销毁的路由。
    final pageContext = context;
    showRemoteSheet<void>(
      context: context,
      builder: (context) => SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(24, 0, 24, 24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SelectableText(
              w.selected?['title'] ?? 'Codex Remote',
              style: Theme.of(context).textTheme.titleLarge,
            ),
            const SizedBox(height: 16),
            if (w.selected != null)
              Text(threadProjectName(w.selected!, w.projects)),
            const SizedBox(height: 8),
            Text(status),
            const SizedBox(height: 8),
            SelectableText(w.address),
            const SizedBox(height: 20),
            ListTile(
              leading: const Icon(Icons.dns_outlined),
              title: const Text('主机管理'),
              onTap: () {
                Navigator.pop(context);
                showHostManagement(pageContext, w);
              },
            ),
            ListTile(
              leading: const Icon(Icons.logout),
              title: const Text('退出并清除全部登录信息'),
              onTap: () {
                Navigator.pop(context);
                w.logout();
              },
            ),
          ],
        ),
      ),
    );
  }
}
