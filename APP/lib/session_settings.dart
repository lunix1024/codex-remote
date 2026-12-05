import 'package:flutter/material.dart';

import 'api.dart';
import 'workbench.dart';
import 'ui/theme/remote_theme.dart';
import 'ui/motion/remote_motion.dart';
import 'ui/components/selection_controls.dart';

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
      'low': '轻度',
      'medium': '中',
      'high': '高',
      'xhigh': '极高',
      'max': '最高',
      'ultra': 'Ultra',
    }[value] ??
    value;

/// 与电脑端统一常用强度的顺序；仍需与主机目录取交集，不能给模型补造能力。
const desktopEffortOrder = ['low', 'medium', 'high', 'xhigh', 'ultra'];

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
    this.enabled = true,
    this.showMode = false,
    this.modeEnabled = true,
    this.modeUnavailable = '',
  });
  final Json options, value;
  final ValueChanged<Json> onChanged;
  final bool enabled, showMode, modeEnabled;
  final String modeUnavailable;

  @override
  Widget build(BuildContext context) {
    final models = objects(options['models']);
    final model = value['model']?.toString() ?? '';
    final current = models.where((item) => item['id'] == model).firstOrNull;
    final availableEfforts = objects(current?['efforts'])
        .map((item) => item['reasoningEffort'].toString())
        .toSet();
    final effort = value['effort']?.toString() ?? '';
    // max 不属于电脑端菜单，即使旧会话仍保存该值，也不能把它重新补成第六档。
    // 原始设置保留在草稿中，只有用户主动选档才改变；其他未知值继续兼容显示。
    if (effort.isNotEmpty) availableEfforts.add(effort);
    availableEfforts.remove('max');
    final efforts = [
      for (final item in desktopEffortOrder)
        if (availableEfforts.contains(item)) item,
      ...availableEfforts.where((item) => !desktopEffortOrder.contains(item)),
    ];
    final reviewer = value['approvalsReviewer'] == 'guardian_subagent'
        ? 'auto_review'
        : value['approvalsReviewer']?.toString() ?? '';
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (showMode) ...[
          SelectionSection(
            label: '模式',
            child: LayoutBuilder(
              builder: (context, constraints) => SegmentedButton<String>(
                // 大字号或短列改为纵向，保留完整名称和 48dp 触摸区域。
                direction:
                    constraints.maxWidth < 300 ||
                        MediaQuery.textScalerOf(context).scale(14) > 22
                    ? Axis.vertical
                    : Axis.horizontal,
                showSelectedIcon: false,
                segments: const [
                  ButtonSegment(value: 'default', label: Text('普通')),
                  ButtonSegment(value: 'plan', label: Text('Plan')),
                ],
                selected: {value['mode']?.toString() ?? 'default'},
                onSelectionChanged: enabled && modeEnabled
                    ? (modes) => onChanged({...value, 'mode': modes.single})
                    : null,
                style: SegmentedButton.styleFrom(
                  minimumSize: const Size(48, 48),
                ),
              ),
            ),
          ),
          const SizedBox(height: 8),
          Text(
            modeUnavailable.isNotEmpty
                ? modeUnavailable
                : '先讨论并制定计划，点击“开始执行”后恢复普通模式。',
            style: Theme.of(context).textTheme.bodySmall,
          ),
          const SizedBox(height: 24),
        ],
        SelectionField(
          label: '模型',
          value: model,
          enabled: enabled,
          options: [
            if (model.isEmpty) const SelectionOption('', '主机默认'),
            if (model.isNotEmpty && current == null)
              SelectionOption(model, model, description: '当前模型，主机暂未提供目录信息'),
            for (final item in models)
              SelectionOption(
                item['id'].toString(),
                item['name']?.toString() ?? item['id'].toString(),
                searchText: item['id'].toString(),
              ),
          ],
          onChanged: (id) {
            // 联动规则沿用主机目录；只更新选项和值，不重新创建或移动强度字段。
            final next = {...value}..remove('effort');
            if (id.isEmpty) {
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
        const SizedBox(height: 24),
        SelectionSection(
          label: '思考强度',
          child: Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final item in [if (effort.isEmpty) '', ...efforts])
                ChoiceChip(
                  label: Text(item.isEmpty ? '模型默认' : effortLabel(item)),
                  selected: item == effort,
                  onSelected: enabled
                      ? (_) {
                          final next = {...value};
                          if (item.isEmpty) {
                            next.remove('effort');
                          } else {
                            next['effort'] = item;
                          }
                          onChanged(next);
                        }
                      : null,
                  visualDensity: VisualDensity.standard,
                  materialTapTargetSize: MaterialTapTargetSize.padded,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 8,
                  ),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                ),
            ],
          ),
        ),
        if (effort == 'max') ...[
          const SizedBox(height: 8),
          Text(
            '当前会话使用旧版“最高”强度，可重新选择以上档位。',
            style: Theme.of(context).textTheme.bodySmall,
          ),
        ],
        const SizedBox(height: 24),
        SelectionSection(
          label: '审核权限',
          child: Column(
            children: [
              for (final option in const [
                SelectionOption(
                  'auto_review',
                  '帮我批准',
                  description: '由自动审核判断，需要时仍会请求你确认。',
                ),
                SelectionOption('user', '请求批准', description: '需要审批时由你确认后继续。'),
              ]) ...[
                SelectionCard(
                  option: option,
                  selected: reviewer == option.value,
                  enabled: enabled,
                  onTap: () =>
                      onChanged({...value, 'approvalsReviewer': option.value}),
                ),
                if (option.value == 'auto_review') const SizedBox(height: 8),
              ],
            ],
          ),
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
    builder: (context) => SelectionHost(
      child: StatefulBuilder(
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
                    enabled: !saving,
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
    ),
  );
}
