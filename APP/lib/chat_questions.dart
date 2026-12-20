import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/material.dart';

import 'api.dart';
import 'ui/theme/remote_theme.dart';
import 'workbench.dart';

/// 只识别“问句 + 2～6 个短选项”的普通文字问题；代码块、长说明和普通任务清单不生成表单。
/// 这只是普通聊天的回复助手，绝不伪造原生审批请求或把选择视作权限授权。
List<Json> chatQuestions(String text) {
  final result = <Json>[];
  String? question;
  var options = <String>[];
  var fenced = false;
  void finish() {
    if (question != null && options.length >= 2 && options.length <= 6) {
      result.add({
        'question': question,
        'options': <String>[...options],
      });
    }
    question = null;
    options = [];
  }

  for (final raw in text.split('\n')) {
    final line = raw.trim();
    if (line.startsWith('```') || line.startsWith('~~~')) {
      finish();
      fenced = !fenced;
      continue;
    }
    if (fenced || line.isEmpty) continue;
    final option = RegExp(r'^[-*+]\s+(.+)$')
        .firstMatch(line)
        ?.group(1)
        ?.replaceAll(RegExp(r'^`|`$'), '');
    if (option != null &&
        question != null &&
        option.length <= 80 &&
        !option.contains('](')) {
      options.add(option);
      continue;
    }
    finish();
    if (line.length <= 280 && (line.contains('？') || line.contains('?'))) {
      question = line.replaceFirst(RegExp(r'^#+\s*'), '');
    }
  }
  finish();
  return result.take(4).toList();
}

/// 异步提问由主机显式标记，题目与选项直接取自协议。无选项代表自由输入，
/// 普通聊天继续按原有的短选项列表识别，不能仅凭问号把一般说明变成待办。
List<Json> _questions(Json item) {
  if (item['delivery'] != 'async') return chatQuestions(readable(item['text']));
  final questions = <Json>[];
  for (final row in objects(item['questions'])) {
    // Workbench.asyncQuestion 已校验整组题干，这里只转换表单所需的字段。
    final options = row['options'];
    questions.add({
      'question': row['title'],
      'options': <String>[
        if (options is List)
          for (final option in options.whereType<String>())
            if (option.trim().isNotEmpty) option,
      ],
    });
  }
  return questions;
}

/// 普通列表只允许回复最后一条助手消息，原生请求和明确的异步问题优先。
Json? _latestChatMessage(Workbench w, Object id) {
  final latest = w.turns.reversed
      .expand((turn) => objects(turn['items']).reversed)
      .where((row) => ['userMessage', 'agentMessage'].contains(row['type']))
      .firstOrNull;
  if (latest?['id'] != id ||
      latest?['type'] != 'agentMessage' ||
      latest?['delivery'] == 'async' ||
      !w.capable('send') ||
      w.requests.any(
        (r) => r['threadId'] == w.selected?['id'] && r['status'] != 'resolved',
      ) ||
      w.asyncQuestion != null) {
    return null;
  }
  return latest;
}

/// 两种问题共用独立回复表单，均由用户明确提交，原输入框的草稿和附件保持不变。
class ChatQuestionReply extends StatelessWidget {
  const ChatQuestionReply({
    super.key,
    required this.w,
    required this.item,
    this.onSubmitted,
  });
  final Workbench w;
  final Json item;
  final VoidCallback? onSubmitted;
  @override
  Widget build(BuildContext context) {
    final structured = item['delivery'] == 'async';
    final id = item['id'];
    if (id == null || (!structured && _latestChatMessage(w, id) == null)) {
      return const SizedBox.shrink();
    }
    final questions = _questions(item);
    if (questions.isEmpty) return const SizedBox.shrink();
    final host = w.address;
    final threadId = w.selected?['id'];

    // 固定打开时的主机、会话和问题内容。快照刷新后同一问题会变成新的 Map，
    // 因此比较题干和选项值，既保留填写中的内容，也防止同 ID 换题时误提交。
    bool isCurrent() {
      if (w.address != host || w.selected?['id'] != threadId) return false;
      final current = structured ? w.asyncQuestion : _latestChatMessage(w, id);
      if (current == null || current['id'] != id) return false;
      final latest = _questions(current);
      if (latest.length != questions.length) return false;
      for (var i = 0; i < latest.length; i++) {
        if (latest[i]['question'] != questions[i]['question'] ||
            !listEquals<String>(
              latest[i]['options'],
              questions[i]['options'],
            )) {
          return false;
        }
      }
      return true;
    }

    return Padding(
      padding: structured
          ? const EdgeInsets.symmetric(horizontal: 16, vertical: 4)
          : const EdgeInsets.only(top: 12),
      child: OutlinedButton.icon(
        style: OutlinedButton.styleFrom(
          minimumSize: Size(structured ? double.infinity : 48, 48),
        ),
        icon: const Icon(Icons.question_answer_outlined),
        label: Text(structured ? '回答问题' : '回复这些问题'),
        onPressed: !w.canCompose
            ? null
            : () => showRemoteSheet<void>(
                context: context,
                builder: (_) => _QuestionReplySheet(
                  w: w,
                  questions: questions,
                  structured: structured,
                  isCurrent: isCurrent,
                  onSubmitted: onSubmitted,
                ),
              ),
      ),
    );
  }
}

class _QuestionReplySheet extends StatefulWidget {
  const _QuestionReplySheet({
    required this.w,
    required this.questions,
    required this.structured,
    required this.isCurrent,
    this.onSubmitted,
  });
  final Workbench w;
  final List<Json> questions;
  final bool structured;
  final bool Function() isCurrent;
  final VoidCallback? onSubmitted;
  @override
  State<_QuestionReplySheet> createState() => _QuestionReplySheetState();
}

class _QuestionReplySheetState extends State<_QuestionReplySheet> {
  final selections = <int, String>{};
  late final inputs = List.generate(
    widget.questions.length,
    (_) => TextEditingController(),
  );
  bool busy = false;
  bool _showMissing = false;
  String error = '';

  bool get _multiple => widget.questions.length > 1;

  // 题号只用于面板展示。进度和提交共用同一份答案，切换选项、自填或清空时
  // 都只计算当前题一次，只有空格的输入也不会被误计为已答。
  List<String> get _answers => List.generate(
    inputs.length,
    (index) => selections[index] ?? inputs[index].text.trim(),
  );

  @override
  void dispose() {
    for (final input in inputs) {
      input.dispose();
    }
    super.dispose();
  }

  Future<void> _submit() async {
    // 回调触发时再校验一次，避免点击与桌面回显、断线或切换会话落在同一帧。
    final w = widget.w;
    if (busy || !w.canCompose || !widget.isCurrent()) return;
    final answers = _answers;
    if (answers.contains('')) {
      setState(() {
        _showMissing = true;
        if (!_multiple) error = '请回答每个问题后再提交。';
      });
      return;
    }
    setState(() {
      busy = true;
      error = '';
    });
    // 单个异步问题按原话回复，多题及普通列表保留题干以便区分各个答案。
    final message = widget.structured && answers.length == 1
        ? answers.single
        : [
            for (var i = 0; i < answers.length; i++)
              '${widget.questions[i]['question']}\n${answers[i]}',
          ].join('\n\n');
    final threadId = w.selected!['id'];
    try {
      widget.onSubmitted?.call();
      await w.send(message: message);
      if (!mounted || ModalRoute.of(context)?.isCurrent != true) return;
      // 明确失败允许用户修正后再试。结果未知时交回会话里的查询入口，不能重发。
      if (w.notice.isNotEmpty &&
          w.pending(threadId) == null &&
          widget.isCurrent()) {
        setState(() => error = w.notice);
      } else {
        Navigator.of(context).pop();
      }
    } finally {
      // 面板已关闭时不在退出动画中短暂显示“已回答”，也不再恢复提交按钮。
      if (mounted && ModalRoute.of(context)?.isCurrent == true) {
        setState(() => busy = false);
      }
    }
  }

  Widget _question(int index) {
    final question = widget.questions[index];
    final options = question['options'] as List<String>;
    final theme = Theme.of(context);
    final number = '第 ${index + 1} 题';
    final label = options.isEmpty ? '你的回答' : '自行填写回答';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // 题间才加分隔线。选项和自填框属于同一道题，保持紧邻，避免看成两题。
        if (_multiple) ...[
          if (index > 0) const Divider(height: 32),
          Wrap(
            spacing: 10,
            runSpacing: 4,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
                decoration: BoxDecoration(
                  color: theme.colorScheme.secondaryContainer,
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  number,
                  style: theme.textTheme.labelLarge?.copyWith(
                    color: theme.colorScheme.primary,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              Text(
                options.isEmpty ? '自由填写' : '单选或自填',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
        ],
        Text(
          question['question'],
          style: const TextStyle(fontWeight: FontWeight.w600),
        ),
        if (options.isNotEmpty)
          Wrap(
            spacing: 8,
            runSpacing: 4,
            children: [
              for (final option in options)
                ChoiceChip(
                  label: Text(option),
                  selected: selections[index] == option,
                  onSelected: busy
                      ? null
                      : (selected) => setState(() {
                          error = '';
                          if (selected) {
                            selections[index] = option;
                            inputs[index].clear();
                          } else {
                            selections.remove(index);
                          }
                        }),
                ),
            ],
          ),
        const SizedBox(height: 8),
        TextField(
          controller: inputs[index],
          enabled: !busy,
          minLines: options.isEmpty ? 2 : 1,
          maxLines: 5,
          // 小屏弹出键盘后，题干可能已经滚出视口，浮动标签仍能确认回答归属。
          decoration: InputDecoration(
            labelText: _multiple ? '$number · $label' : label,
          ),
          onChanged: (_) => setState(() {
            error = '';
            selections.remove(index);
          }),
        ),
      ],
    );
  }

  Widget _title(BuildContext context) {
    const title = Text('回复问题');
    if (!_multiple) return title;
    final theme = Theme.of(context);
    final answers = _answers;
    final answered = answers.where((answer) => answer.isNotEmpty).length;
    // 漏答提示复用固定标题栏，键盘弹起时仍可见。补答后自动指向下一道空题。
    final missing = _showMissing ? answers.indexOf('') : -1;
    return Wrap(
      alignment: WrapAlignment.spaceBetween,
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: 8,
      children: [
        title,
        Text(
          missing < 0
              ? '已答 $answered/${answers.length}'
              : '第 ${missing + 1} 题未答',
          style: theme.textTheme.bodyMedium?.copyWith(
            color: missing < 0
                ? theme.colorScheme.primary
                : theme.colorScheme.error,
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.w,
    builder: (context, _) {
      // 正在提交时本地消息会先行回显，不应把这次回显误报成问题失效。
      if (!busy && !widget.isCurrent()) {
        return const Padding(
          padding: EdgeInsets.all(24),
          child: Text('问题已更新、已回答或会话已切换，请返回查看最新消息。'),
        );
      }
      final w = widget.w;
      final hint = !w.connected ? '连接已中断，恢复后可以提交。' : error;
      return RemoteFormSheet(
        title: _title(context),
        content: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Padding(
                padding: EdgeInsets.only(bottom: 14),
                child: Text('回答将作为普通聊天消息发送。'),
              ),
              for (var i = 0; i < widget.questions.length; i++) _question(i),
              const SizedBox(height: 16),
              if (hint.isNotEmpty)
                Text(
                  hint,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
            ],
          ),
        ),
        actions: [
          SizedBox(
            width: double.infinity,
            child: FilledButton(
              style: FilledButton.styleFrom(minimumSize: const Size(48, 48)),
              onPressed: busy || !w.canCompose ? null : _submit,
              child: Text(busy ? '正在提交…' : '提交回复'),
            ),
          ),
        ],
      );
    },
  );
}
