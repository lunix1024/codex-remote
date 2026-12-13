import 'package:flutter/material.dart';

import '../../api.dart';
import '../../projects.dart';
import '../../workbench.dart';
import '../theme/remote_theme.dart';
import 'codex_info_sheet.dart';
import 'selection_controls.dart';

/// 项目列表始终来自当前主机的项目目录。会话接口是分页且可能已筛选的，因此这里用
/// 真实目录帮助辨认同名项目，不拿当前页的记录数冒充项目总会话数。
class ProjectsPage extends StatelessWidget {
  const ProjectsPage({
    super.key,
    required this.w,
    required this.onProject,
    required this.onAdd,
  });
  final Workbench w;
  final ValueChanged<String?> onProject;
  final VoidCallback? onAdd;
  @override
  Widget build(BuildContext context) {
    final c = Theme.of(context).colorScheme;
    final colors = [
      c.primary,
      RemoteTheme.info(context),
      RemoteTheme.success(context),
      RemoteTheme.warning(context),
    ];
    return RefreshIndicator(
      onRefresh: w.refreshAll,
      child: ListView.builder(
        key: PageStorageKey(('projects', w.address)),
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.fromLTRB(22, 18, 22, 20),
        itemCount: w.projects.length + 3,
        itemBuilder: (context, i) {
          if (i == 0) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [const _Heading('项目'), _Label(w.hostLabel)],
            );
          }
          if (i == w.projects.length + 1) {
            return SelectionSummary(
              icon: Icons.chat_bubble_outline,
              title: '无项目',
              onTap: () => onProject(null),
            );
          }
          if (i == w.projects.length + 2) {
            return SelectionSummary(
              icon: Icons.create_new_folder_outlined,
              title: '添加项目',
              subtitle: '选择电脑上的已有文件夹',
              onTap: onAdd,
            );
          }
          final project = w.projects[i - 1];
          final color = colors[(i - 1) % colors.length];
          return SelectionSummary(
            icon: Icons.folder_outlined,
            title: projectName(project),
            subtitle: project['path']?.toString() ?? '',
            iconColor: color,
            iconBackground: color.withValues(alpha: .11),
            onTap: () => onProject(project['id'].toString()),
          );
        },
      ),
    );
  }
}

const _appearance = {
  ThemeMode.system: '跟随系统',
  ThemeMode.light: '浅色',
  ThemeMode.dark: '深色',
};

/// 额度入口与原有明细面板共用同一份快照，刷新失败不把未知值显示成已用完。
class SettingsPage extends StatelessWidget {
  const SettingsPage({
    super.key,
    required this.w,
    required this.mode,
    required this.onTheme,
    required this.onArchive,
  });
  final Workbench w;
  final ThemeMode mode;
  final ValueChanged<ThemeMode>? onTheme;
  final VoidCallback onArchive;

  Future<void> _appearancePicker(BuildContext context) async {
    final chosen = await showSelectionSheet(
      context,
      title: '外观',
      selected: mode.name,
      options: [
        for (final pair in _appearance.entries)
          SelectionOption(pair.key.name, pair.value),
      ],
    );
    if (chosen != null && context.mounted) {
      onTheme?.call(ThemeMode.values.byName(chosen));
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = Theme.of(context).colorScheme;
    final info = w.codexInfo;
    final remaining = info.remaining;
    final plan = info.snapshot?['planType'];
    final weekly = object(info.snapshot?['weekly']);
    final reset = codexInfoTime(weekly['resetsAt']);
    return ListView(
      padding: const EdgeInsets.fromLTRB(22, 18, 22, 20),
      children: [
        const _Heading('设置'),
        const _Label('当前账户'),
        Material(
          color: c.secondaryContainer,
          borderRadius: BorderRadius.circular(18),
          child: InkWell(
            onTap: () => showCodexInfo(context, w),
            borderRadius: BorderRadius.circular(18),
            child: Padding(
              padding: const EdgeInsets.all(18),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          plan is String && plan.isNotEmpty
                              ? 'Codex · $plan'
                              : 'Codex 信息',
                          style: const TextStyle(
                            fontWeight: FontWeight.w700,
                            fontSize: 17,
                          ),
                        ),
                      ),
                      CodexInfoButton(w: w),
                    ],
                  ),
                  if (remaining != null) ...[
                    const SizedBox(height: 8),
                    LinearProgressIndicator(
                      value: remaining / 100,
                      minHeight: 7,
                      borderRadius: BorderRadius.circular(8),
                      color: quotaColor(context, remaining),
                      backgroundColor: c.surface,
                    ),
                  ],
                  const SizedBox(height: 12),
                  Text(
                    remaining == null ? '周剩余额度暂不可用' : '本周剩余额度 $remaining%',
                    style: const TextStyle(fontWeight: FontWeight.w600),
                  ),
                  if (remaining != null && reset != '暂不可用')
                    Text(
                      '下次重置 $reset',
                      style: TextStyle(fontSize: 13, color: c.onSurfaceVariant),
                    ),
                ],
              ),
            ),
          ),
        ),
        const _Label('偏好'),
        SelectionSummary(
          icon: Icons.dark_mode_outlined,
          title: '外观',
          subtitle: _appearance[mode]!,
          onTap: () => _appearancePicker(context),
        ),
        SelectionSummary(
          icon: Icons.inventory_2_outlined,
          title: '归档会话',
          onTap: onArchive,
        ),
      ],
    );
  }
}

class _Heading extends StatelessWidget {
  const _Heading(this.text);
  final String text;
  @override
  Widget build(BuildContext context) => Text(
    text,
    style: const TextStyle(fontSize: 30, fontWeight: FontWeight.w700),
  );
}

class _Label extends StatelessWidget {
  const _Label(this.text);
  final String text;
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: 24, bottom: 10),
    child: Text(
      text,
      style: TextStyle(
        color: Theme.of(context).colorScheme.onSurfaceVariant,
        fontSize: 14,
        fontWeight: FontWeight.w500,
      ),
    ),
  );
}
