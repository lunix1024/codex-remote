import 'package:flutter/material.dart';

import 'api.dart';
import 'workbench.dart';
import 'ui/theme/remote_theme.dart';
import 'ui/motion/remote_motion.dart';

/// 显示名只用于界面；保存、创建和请求始终使用主机返回的原始模型编号。
/// 目录尚未加载或模型已下架时保留编号，避免用臆测的名称替换真实设置。
String modelDisplayName(Workbench w) {
  final id = object(w.selected?['settings'])['model']?.toString();
  if (id == null || id.isEmpty) return '模型设置';
  final model = objects(w.sessionOptions['models'])
      .where((model) => model['id'] == id)
      .firstOrNull;
  return model?['name']?.toString() ?? id;
}

/// 标签只负责翻译，协议值始终使用主机返回的原值，避免模型和强度被显示名替换。
String effortLabel(String value) =>
    const {
      'none': '无',
      'minimal': '最少',
      'low': '低',
      'medium': '中',
      'high': '高',
      'xhigh': '很高',
      'max': '最高',
      'ultra': 'Ultra',
    }[value] ??
    value;
String reviewerLabel(dynamic value) =>
    const {
      'auto_review': '帮我批准',
      'user': '请求批准',
      'guardian_subagent': '帮我批准',
    }[value] ??
    '主机设置';

/// 新建与对话编辑共用字段；模型选项和支持的强度都来自主机，不硬编码模型目录。
class SessionSettingsFields extends StatelessWidget {
  const SessionSettingsFields({
    super.key,
    required this.options,
    required this.value,
    required this.onChanged,
    this.showMode = false,
    this.modeEnabled = true,
    this.modeUnavailable = '',
  });
  final Json options, value;
  final ValueChanged<Json> onChanged;
  final bool showMode, modeEnabled;
  final String modeUnavailable;

  @override
  Widget build(BuildContext context) {
    final models = objects(options['models']);
    final model = value['model']?.toString() ?? '';
    final current = models.where((item) => item['id'] == model).firstOrNull;
    final efforts = objects(current?['efforts'])
        .map((item) => item['reasoningEffort'].toString())
        .toSet();
    final effort = value['effort']?.toString() ?? '';
    if (effort.isNotEmpty) efforts.add(effort);
    final reviewer = value['approvalsReviewer'] == 'guardian_subagent'
        ? 'auto_review'
        : value['approvalsReviewer']?.toString() ?? '';
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (showMode) ...[
          // 模式与模型共用入口，只编辑本会话；新建偏好中不记忆 Plan。
          DropdownButtonFormField<String>(
            key: ValueKey('mode-${value['mode'] ?? 'default'}'),
            initialValue: value['mode']?.toString() ?? 'default',
            isExpanded: true,
            decoration: const InputDecoration(labelText: '模式'),
            items: const [
              DropdownMenuItem(value: 'default', child: Text('普通')),
              DropdownMenuItem(value: 'plan', child: Text('Plan')),
            ],
            onChanged: modeEnabled
                ? (mode) {
                    if (mode != null) onChanged({...value, 'mode': mode});
                  }
                : null,
          ),
          const SizedBox(height: 8),
          Text(
            modeUnavailable.isNotEmpty
                ? modeUnavailable
                : '先讨论并制定计划，点击“开始执行”后恢复普通模式。',
            style: Theme.of(context).textTheme.bodySmall,
          ),
          const SizedBox(height: 16),
        ],
        DropdownButtonFormField<String>(
          key: ValueKey('model-$model'),
          initialValue: model,
          isExpanded: true,
          decoration: const InputDecoration(labelText: '模型'),
          items: [
            if (model.isEmpty)
              const DropdownMenuItem(value: '', child: Text('主机默认')),
            if (model.isNotEmpty && current == null)
              DropdownMenuItem(
                value: model,
                child: Text(model, overflow: TextOverflow.ellipsis),
              ),
            for (final item in models)
              DropdownMenuItem(
                value: item['id'].toString(),
                child: Text(
                  item['name']?.toString() ?? item['id'].toString(),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
          ],
          onChanged: (id) {
            final next = {...value}..remove('effort');
            if (id == null || id.isEmpty) {
              next.remove('model');
            } else {
              next['model'] = id;
              final selected = models
                  .where((item) => item['id'] == id)
                  .firstOrNull;
              if (selected?['defaultEffort'] != null) {
                next['effort'] = selected!['defaultEffort'];
              }
            }
            onChanged(next);
          },
        ),
        const SizedBox(height: 16),
        RemoteEntrance(
          identity: model,
          offset: 4,
          child: DropdownButtonFormField<String>(
            key: ValueKey('effort-$model-$effort'),
            initialValue: effort,
            isExpanded: true,
            decoration: const InputDecoration(labelText: '思考强度'),
            items: [
              if (effort.isEmpty)
                const DropdownMenuItem(value: '', child: Text('模型默认')),
              for (final item in efforts)
                DropdownMenuItem(value: item, child: Text(effortLabel(item))),
            ],
            onChanged: (item) {
              final next = {...value};
              if (item == null || item.isEmpty) {
                next.remove('effort');
              } else {
                next['effort'] = item;
              }
              onChanged(next);
            },
          ),
        ),
        const SizedBox(height: 16),
        DropdownButtonFormField<String>(
          key: ValueKey('reviewer-$reviewer'),
          initialValue: reviewer,
          isExpanded: true,
          decoration: const InputDecoration(labelText: '审核权限'),
          items: [
            if (reviewer.isEmpty)
              const DropdownMenuItem(
                value: '',
                enabled: false,
                child: Text('请选择审核模式'),
              ),
            const DropdownMenuItem(value: 'auto_review', child: Text('帮我批准')),
            const DropdownMenuItem(value: 'user', child: Text('请求批准')),
          ],
          onChanged: (item) {
            final next = {...value};
            if (item == null || item.isEmpty) {
              next.remove('approvalsReviewer');
            } else {
              next['approvalsReviewer'] = item;
            }
            onChanged(next);
          },
        ),
        const SizedBox(height: 12),
        const Text(
          '“帮我批准”由自动审核判断是否执行，需要时仍会请求你确认。',
          style: TextStyle(fontSize: 12),
        ),
      ],
    );
  }
}

/// 弹窗记录进入时的会话编号；用户切换会话后，不把旧弹窗的设置写进新会话。
Future<void> editSessionSettings(BuildContext context, Workbench w) async {
  final id = w.selected?['id']?.toString();
  if (id == null) return;
  await w.guard(w.loadSessionOptions);
  if (!context.mounted || w.selected?['id'] != id) return;
  final actual = object(w.selected?['settings']);
  var draft = <String, dynamic>{
    for (final key in ['model', 'effort', 'approvalsReviewer', 'mode'])
      if (actual[key] is String) key: actual[key],
  };
  var saving = false;
  var saveError = '';
  await showRemoteSheet<void>(
    context: context,
    builder: (context) => StatefulBuilder(
      builder: (context, update) => RemoteFormSheet(
        title: const Text('会话设置'),
        content: SingleChildScrollView(
          child: SizedBox(
            width: 360,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                SessionSettingsFields(
                  options: w.sessionOptions,
                  value: draft,
                  showMode: true,
                  modeEnabled:
                      !saving && !w.active && actual.containsKey('mode'),
                  modeUnavailable: !actual.containsKey('mode')
                      ? '当前主机未提供模式能力，请更新主机与 Codex 桌面。'
                      : w.active
                      ? '本轮结束后可切换模式。'
                      : '',
                  onChanged: saving
                      ? (_) {}
                      : (value) => update(() => draft = value),
                ),
                RemoteVisibility(
                  visible: saveError.isNotEmpty,
                  child: Padding(
                    padding: const EdgeInsets.only(top: 12),
                    child: Text(
                      saveError,
                      style: TextStyle(
                        color: Theme.of(context).colorScheme.error,
                      ),
                    ),
                  ),
                ),
                if (w.active)
                  const Padding(
                    padding: EdgeInsets.only(top: 12),
                    child: Text('任务正在执行，修改从下一轮生效。当前步骤和已弹出的审批保持原设置。'),
                  ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: saving ? null : () => Navigator.pop(context),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: saving
                ? null
                : () async {
                    update(() {
                      saving = true;
                      saveError = '';
                    });
                    final saved = await w.updateSessionSettings(id, draft);
                    if (!context.mounted) {
                      return;
                    }
                    if (saved) {
                      Navigator.pop(context);
                    } else {
                      update(() {
                        saving = false;
                        saveError = w.notice.isEmpty
                            ? '设置尚未保存，请检查会话状态后重试。'
                            : w.notice;
                      });
                    }
                  },
            child: RemoteSwap(
              child: Text(saving ? '保存中…' : '保存设置', key: ValueKey(saving)),
            ),
          ),
        ],
      ),
    ),
  );
}
