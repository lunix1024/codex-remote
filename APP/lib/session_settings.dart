import 'package:flutter/material.dart';

import 'api.dart';
import 'workbench.dart';
import 'ui/theme/remote_theme.dart';
import 'ui/motion/remote_motion.dart';
import 'ui/components/selection_controls.dart';
import 'ui/components/effort_slider.dart';

export 'ui/components/effort_slider.dart' show effortLabel;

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

String reviewerLabel(dynamic value) =>
    const {
      'auto_review': '帮我批准',
      'user': '请求批准',
      'guardian_subagent': '帮我批准',
    }[value] ??
    '主机设置';

/// 新建时显式关闭优先于主机默认。已有会话只显示实际回执，不能套用新建默认值。
bool fastSelected(Json value, Json? model, {required bool creating}) =>
    value['fastMode'] == true ||
    (creating && value['fastMode'] == null && model?['defaultFast'] == true);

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
    final selectedModel = sessionModel(options, value);
    final fast = fastSelected(value, selectedModel, creating: !showMode);
    final supportsFast = selectedModel?['supportsFast'] == true;
    final effort = value['effort']?.toString() ?? '';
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
            if (model.isNotEmpty && selectedModel == null)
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
            // 换到不支持加速的模型时要清除旧会话上的 priority，新建草稿也不沿用它。
            if (id != model &&
                value['fastMode'] == true &&
                sessionModel(options, next)?['supportsFast'] != true) {
              next['fastMode'] = false;
            }
            onChanged(next);
          },
        ),
        if (selectedModel?['supportsFast'] is bool ||
            value['fastMode'] is bool) ...[
          const SizedBox(height: 16),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Fast 模式'),
            subtitle: Text(
              supportsFast || fast ? '加快响应，可能消耗更多额度。' : '当前模型不支持 Fast 模式。',
            ),
            value: fast,
            // 下架的模型仍允许用户关闭已有的 Fast，不能再主动开启。
            onChanged: enabled && (supportsFast || fast)
                ? (on) => onChanged({...value, 'fastMode': on})
                : null,
          ),
          const SizedBox(height: 8),
        ] else
          const SizedBox(height: 24),
        EffortSlider(
          model: selectedModel,
          value: effort,
          onChanged: enabled
              ? (level) => onChanged({...value, 'effort': level})
              : null,
        ),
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
    if (actual['fastMode'] is bool) 'fastMode': actual['fastMode'],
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
                      // 只提交用户改过的字段。单独切换 Fast 不应重设审批策略或
                      // 重新提交 Plan，也不能覆盖弹窗期间电脑端修改的其他设置。
                      final changes = <String, dynamic>{
                        for (final entry in draft.entries)
                          if (entry.value != actual[entry.key])
                            entry.key: entry.value,
                      };
                      final saved =
                          changes.isEmpty ||
                          await w.updateSessionSettings(id, changes);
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
