import 'package:flutter/material.dart';

import 'api.dart';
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
        'options': [...options],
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

/// 仅最新一条可回复的助手消息提供入口；正常草稿和附件始终留在原输入框中。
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
    final messages = w.turns.reversed
        .expand((turn) => objects(turn['items']).reversed)
        .where((row) => ['userMessage', 'agentMessage'].contains(row['type']));
    if (messages.firstOrNull?['id'] != item['id'] || !w.capable('send')) {
      return const SizedBox.shrink();
    }
    final questions = chatQuestions(readable(item['text']));
    if (questions.isEmpty ||
        w.requests.any((request) => request['threadId'] == w.selected?['id'])) {
      return const SizedBox.shrink();
    }
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: OutlinedButton.icon(
        style: OutlinedButton.styleFrom(minimumSize: const Size(48, 48)),
        icon: const Icon(Icons.question_answer_outlined),
        label: const Text('回复这些问题'),
        onPressed: !w.canCompose
            ? null
            : () => showModalBottomSheet<void>(
                context: context,
                isScrollControlled: true,
                useSafeArea: true,
                builder: (_) => _QuestionReplySheet(
                  w: w,
                  questions: questions,
                  threadId: w.selected!['id'],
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
    required this.threadId,
    this.onSubmitted,
  });
  final Workbench w;
  final List<Json> questions;
  final String threadId;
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
  String error = '';
  @override
  void dispose() {
    for (final input in inputs) {
      input.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: widget.w,
    builder: (context, _) {
      final enabled =
          !busy &&
          widget.w.canCompose &&
          widget.w.selected?['id'] == widget.threadId;
      return ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * .85,
        ),
        child: SingleChildScrollView(
          padding: EdgeInsets.fromLTRB(
            20,
            20,
            20,
            20 + MediaQuery.viewInsetsOf(context).bottom,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('回复问题', style: Theme.of(context).textTheme.titleLarge),
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 10),
                child: Text('选择答案或自行填写，将作为普通聊天回复发送。'),
              ),
              for (var index = 0; index < widget.questions.length; index++) ...[
                Text(
                  widget.questions[index]['question'],
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
                Wrap(
                  spacing: 8,
                  runSpacing: 4,
                  children: [
                    for (final option
                        in widget.questions[index]['options'] as List)
                      ChoiceChip(
                        label: Text(option),
                        selected: selections[index] == option,
                        onSelected: enabled
                            ? (selected) => setState(() {
                                selections[index] = selected ? option : '';
                                inputs[index].clear();
                              })
                            : null,
                      ),
                  ],
                ),
                TextField(
                  controller: inputs[index],
                  enabled: enabled,
                  decoration: const InputDecoration(labelText: '自行填写回答'),
                  onChanged: (_) => setState(() {
                    selections.remove(index);
                  }),
                ),
                const SizedBox(height: 20),
              ],
              if (error.isNotEmpty)
                Text(
                  error,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              SizedBox(
                width: double.infinity,
                child: FilledButton(
                  style: FilledButton.styleFrom(
                    minimumSize: const Size(48, 48),
                  ),
                  onPressed: !enabled
                      ? null
                      : () async {
                          final answers = [
                            for (
                              var index = 0;
                              index < widget.questions.length;
                              index++
                            )
                              inputs[index].text.trim().isNotEmpty
                                  ? inputs[index].text.trim()
                                  : selections[index] ?? '',
                          ];
                          if (answers.any((answer) => answer.isEmpty)) {
                            setState(() => error = '请回答每个问题后再提交。');
                            return;
                          }
                          setState(() {
                            busy = true;
                            error = '';
                          });
                          final navigator = Navigator.of(context);
                          try {
                            widget.onSubmitted?.call();
                            await widget.w.send(
                              message: [
                                for (
                                  var index = 0;
                                  index < answers.length;
                                  index++
                                )
                                  '${widget.questions[index]['question']}\n${answers[index]}',
                              ].join('\n\n'),
                            );
                            if (mounted) navigator.pop();
                          } finally {
                            if (mounted) setState(() => busy = false);
                          }
                        },
                  child: Text(busy ? '正在提交…' : '提交回复'),
                ),
              ),
            ],
          ),
        ),
      );
    },
  );
}
