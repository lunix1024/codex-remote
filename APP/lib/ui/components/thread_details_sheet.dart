import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../api.dart';
import '../../projects.dart';
import '../../workbench.dart';
import '../theme/remote_theme.dart';
import 'thread_status_icon.dart';

/// 顶部标题只打开当前会话的信息。面板绑定会话编号，切换主机或会话后不展示旧上下文。
Future<void> showThreadDetails(BuildContext context, Workbench w) async {
  final id = w.selected?['id']?.toString();
  if (id == null || id.isEmpty) return;
  final host = w.address;
  await showRemoteSheet<void>(
    context: context,
    builder: (_) => _ThreadDetailsSheet(w: w, threadId: id, host: host),
  );
}

/// 兼容主机的 Unix 秒、毫秒和 ISO 时间，统一按手机本地时区显示到分钟。
/// 缺失或异常值明确显示“暂无记录”，不猜测时间，也不把空值转换成 1970 年。
DateTime? threadDate(dynamic value) {
  DateTime? date;
  final number = value is num
      ? value
      : value is String
      ? num.tryParse(value)
      : null;
  if (number != null) {
    if (!number.isFinite || number <= 0) return null;
    final milliseconds = number < 100000000000 ? number * 1000 : number;
    if (milliseconds > 8640000000000000) return null;
    date = DateTime.fromMillisecondsSinceEpoch(milliseconds.round()).toLocal();
  } else if (value is String) {
    date = DateTime.tryParse(value)?.toLocal();
  }
  return date;
}

String threadDetailsTime(dynamic value) {
  final date = threadDate(value);
  if (date == null) return '暂无记录';
  String two(int part) => part.toString().padLeft(2, '0');
  return '${date.year.toString().padLeft(4, '0')}-${two(date.month)}-${two(date.day)} '
      '${two(date.hour)}:${two(date.minute)}';
}

String _text(dynamic value, String fallback) =>
    value is String && value.trim().isNotEmpty ? value : fallback;

class _ThreadDetailsSheet extends StatelessWidget {
  const _ThreadDetailsSheet({
    required this.w,
    required this.threadId,
    required this.host,
  });
  final Workbench w;
  final String threadId;
  final String host;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: w,
    builder: (context, _) {
      final thread =
          w.address == host && w.selected?['id']?.toString() == threadId
          ? w.selected
          : null;
      final project = threadProject(thread, w.projects);
      final explicitProjectId = _text(thread?['projectId'], '');
      // 项目名只来自真实项目记录；不能把工作目录简称误当成项目名称。
      final projectLabel = project != null
          ? projectName(project)
          : explicitProjectId.isEmpty
          ? '无项目'
          : '归属未确认';
      final projectId = explicitProjectId.isNotEmpty
          ? explicitProjectId
          : _text(project?['id'], '');
      return RemoteFormSheet(
        title: const Text('会话详情'),
        content: SingleChildScrollView(
          child: thread == null
              ? const Text('会话已切换，请关闭后重新查看。')
              : Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _DetailField(
                      label: '会话名称',
                      value: _text(thread['title'], '未命名会话'),
                      copy: _text(thread['title'], '').isNotEmpty,
                    ),
                    _DetailField(
                      label: '所属项目',
                      value: projectLabel,
                      hint: project != null && explicitProjectId.isEmpty
                          ? '按工作目录匹配'
                          : null,
                    ),
                    _DetailField(
                      label: '工作目录',
                      value: _text(thread['cwd'], '暂无记录'),
                      copy: _text(thread['cwd'], '').isNotEmpty,
                    ),
                    Padding(
                      padding: const EdgeInsets.only(bottom: 20),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '当前状态',
                            style: Theme.of(context).textTheme.bodySmall
                                ?.copyWith(
                                  color: Theme.of(context)
                                      .colorScheme
                                      .onSurfaceVariant,
                                ),
                          ),
                          const SizedBox(height: 6),
                          Row(
                            children: [
                              ThreadStatusIcon(
                                indicator: w.indicatorFor(thread),
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(w.indicatorFor(thread).label),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                    if (object(thread['capabilities'])['send'] != true)
                      _DetailField(
                        label: '只读说明',
                        value: _text(
                          thread['controlReason'],
                          '当前会话仅供查看，暂不支持发送消息。',
                        ),
                      ),
                    _DetailField(
                      label: '创建时间',
                      value: threadDetailsTime(thread['createdAt']),
                    ),
                    _DetailField(
                      label: '最近更新',
                      value: threadDetailsTime(thread['updatedAt']),
                    ),
                    ExpansionTile(
                      tilePadding: EdgeInsets.zero,
                      childrenPadding: EdgeInsets.zero,
                      title: const Text('更多信息'),
                      children: [
                        _DetailField(
                          label: '会话 ID',
                          value: threadId,
                          copy: true,
                        ),
                        _DetailField(
                          label: '项目 ID',
                          value: projectId.isEmpty ? '无项目' : projectId,
                          copy: projectId.isNotEmpty,
                        ),
                      ],
                    ),
                  ],
                ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('关闭'),
          ),
        ],
      );
    },
  );
}

/// 标签与值分行排列，完整标题和路径允许换行；复制按钮随文字缩放，长内容不会挤出面板。
class _DetailField extends StatelessWidget {
  const _DetailField({
    required this.label,
    required this.value,
    this.copy = false,
    this.hint,
  });
  final String label, value;
  final bool copy;
  final String? hint;

  Future<void> _copy(BuildContext context) async {
    try {
      await Clipboard.setData(ClipboardData(text: value));
      if (!context.mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('已复制$label')));
    } catch (_) {
      if (!context.mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('复制失败，请重试。')));
    }
  }

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 20),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                label,
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 6),
              SelectableText(value),
              if (hint != null) ...[
                const SizedBox(height: 4),
                Text(hint!, style: Theme.of(context).textTheme.bodySmall),
              ],
            ],
          ),
        ),
        if (copy)
          IconButton(
            tooltip: '复制$label',
            onPressed: () => _copy(context),
            icon: Icon(
              Icons.copy_outlined,
              applyTextScaling: false,
              size: MediaQuery.textScalerOf(context)
                  .scale(Theme.of(context).textTheme.bodyLarge!.fontSize!),
            ),
          ),
      ],
    ),
  );
}
