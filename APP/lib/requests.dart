import 'package:flutter/material.dart';

import 'api.dart';
import 'workbench.dart';
import 'ui/theme/remote_theme.dart';
import 'ui/motion/remote_motion.dart';

/// 聊天中保留简短提示，完整表单放到独立面板，避免审批挤压消息与输入区。
/// 面板持续监听工作台：桌面处理或切换会话后，旧请求不会继续显示可提交表单。
class RequestLauncher extends StatelessWidget {
  const RequestLauncher({super.key, required this.w, required this.request});
  final Workbench w;
  final Json request;

  @override
  Widget build(BuildContext context) {
    final question = request['method'] == 'item/tool/requestUserInput';
    return Card(
      child: ListTile(
        leading: Icon(
          question ? Icons.chat_outlined : Icons.shield_outlined,
          color: Theme.of(context).colorScheme.primary,
        ),
        title: Text(question ? '需要你的回答' : '等待你的审批'),
        subtitle: const Text('点击查看详情并处理'),
        trailing: const Icon(Icons.chevron_right),
        onTap: () => showRemoteSheet<void>(
          context: context,
          builder: (context) => ListenableBuilder(
            listenable: w,
            builder: (context, _) {
              final current = w.requests.where(
                (r) =>
                    r['id'] == request['id'] &&
                    r['threadId'] == request['threadId'] &&
                    r['status'] != 'resolved',
              );
              if (current.isEmpty || w.selected?['id'] != request['threadId']) {
                return const Padding(
                  padding: EdgeInsets.all(24),
                  child: Text('此请求已处理或会话已切换，请返回查看最新状态。'),
                );
              }
              return SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 20),
                child: RequestCard(
                  key: ValueKey(request['id']),
                  w: w,
                  request: current.first,
                ),
              );
            },
          ),
        ),
      ),
    );
  }
}

/// 审批只展示后端支持的决定；会话级授权和未知请求均不擅自扩展为允许按钮。
class RequestCard extends StatefulWidget {
  const RequestCard({super.key, required this.w, required this.request});
  final Workbench w;
  final Json request;
  @override
  State<RequestCard> createState() => _RequestCardState();
}

class _RequestCardState extends State<RequestCard> {
  final Map<String, Set<String>> selections = {};
  final Map<String, TextEditingController> texts = {};
  final Set<String> others = {};
  String error = '';
  bool busy = false;
  @override
  void dispose() {
    for (final controller in texts.values) {
      controller.dispose();
    }
    super.dispose();
  }

  Future<void> submit(Json answer) async {
    if (busy || !widget.w.requestEnabled(widget.request)) return;
    setState(() {
      busy = true;
      error = '';
    });
    try {
      await widget.w.respond(widget.request, answer);
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final request = widget.request, params = object(widget.request['params']);
    final method = request['method'];
    final questions = method == 'item/tool/requestUserInput';
    final permissions = method == 'item/permissions/requestApproval';
    final command = method == 'item/commandExecution/requestApproval';
    final file = method == 'item/fileChange/requestApproval';
    final enabled = !busy && widget.w.requestEnabled(request);
    final allowed = params['availableDecisions'] is List
        ? params['availableDecisions'] as List
        : ['accept', 'decline', 'cancel'];
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              questions
                  ? '需要你的回答'
                  : permissions
                  ? '需要本轮权限'
                  : command
                  ? '确认执行命令'
                  : file
                  ? '确认文件修改'
                  : '请在桌面处理请求',
              style: Theme.of(context).textTheme.titleMedium,
            ),
            if (params['reason'] != null || params['message'] != null)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 10),
                child: Text(readable(params['reason'] ?? params['message'])),
              ),
            if (questions && params['isBlocking'] == false)
              const Text('任务会继续进行，可以稍后回答。'),
            if (questions)
              ..._questions(params, enabled)
            else ...[
              ExpansionTile(
                title: const Text('查看操作详情', style: TextStyle(fontSize: 13)),
                tilePadding: EdgeInsets.zero,
                children: [
                  SelectableText(
                    readable(params),
                    style: const TextStyle(
                      fontFamily: 'monospace',
                      fontSize: 12,
                    ),
                  ),
                ],
              ),
              if (command || file)
                Wrap(
                  spacing: 8,
                  children: [
                    for (final decision in ['accept', 'decline', 'cancel'])
                      if (allowed.contains(decision))
                        OutlinedButton(
                          onPressed: enabled
                              ? () => submit({'decision': decision})
                              : null,
                          child: Text(
                            const {
                              'accept': '本次允许',
                              'decline': '拒绝',
                              'cancel': '取消',
                            }[decision]!,
                          ),
                        ),
                  ],
                ),
              if (permissions)
                Wrap(
                  spacing: 8,
                  children: [
                    FilledButton(
                      onPressed: enabled
                          ? () => submit({
                              'permissions': params['permissions'] ?? {},
                              'scope': 'turn',
                            })
                          : null,
                      child: const Text('允许本轮权限'),
                    ),
                    OutlinedButton(
                      onPressed: enabled
                          ? () => submit({'permissions': {}, 'scope': 'turn'})
                          : null,
                      child: const Text('拒绝权限'),
                    ),
                  ],
                ),
              if ((!command && !file && !permissions) ||
                  ((command || file) &&
                      !allowed.any(
                        (v) => ['accept', 'decline', 'cancel'].contains(v),
                      )))
                const Text('此请求需要在 Codex 桌面处理，结果会自动同步。'),
            ],
            if (!widget.w.capable('approvals'))
              const Text('当前会话仅供查看，请在 Codex 桌面处理请求。'),
            RemoteVisibility(visible: busy, child: const Text('正在提交…')),
            RemoteVisibility(
              visible: error.isNotEmpty,
              child: Text(
                error,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            ),
          ],
        ),
      ),
    );
  }

  List<Widget> _questions(Json params, bool enabled) {
    final questions = objects(params['questions']);
    final ids = questions.map((q) => q['id']).toSet();
    if (questions.isEmpty ||
        ids.length != questions.length ||
        questions.any(
          (q) => q['id'] is! String || (q['id'] as String).isEmpty,
        )) {
      return [const Text('问题格式暂不支持，请在 Codex 桌面回答。')];
    }
    return [
      for (final question in questions) _question(question, enabled),
      const SizedBox(height: 12),
      FilledButton(
        onPressed: enabled
            ? () {
                final answers = <String, dynamic>{};
                for (final question in questions) {
                  final id = question['id'] as String;
                  final options = objects(question['options']);
                  final free =
                      options.isEmpty ||
                      (question['isOther'] == true && others.contains(id));
                  final text = texts[id]?.text ?? '';
                  final values = free
                      ? (text.trim().isEmpty
                            ? <String>[]
                            : [
                                question['isSecret'] == true
                                    ? text
                                    : text.trim(),
                              ])
                      : (selections[id] ?? <String>{})
                            .where(
                              (label) =>
                                  options.any((o) => o['label'] == label),
                            )
                            .toList();
                  if (values.isEmpty) {
                    setState(() => error = '请回答每个问题后再提交。');
                    return;
                  }
                  answers[id] = {
                    'answers': question['isMultiple'] == true || free
                        ? values
                        : values.take(1).toList(),
                  };
                }
                submit({'answers': answers});
              }
            : null,
        child: const Text('提交回答'),
      ),
    ];
  }

  Widget _question(Json question, bool enabled) {
    final id = question['id'] as String;
    final options = objects(question['options'])
        .where((o) => o['label'] is String)
        .toList();
    final selected = selections.putIfAbsent(id, () => <String>{});
    final free = options.isEmpty || others.contains(id);
    final controller = texts.putIfAbsent(id, TextEditingController.new);
    return Padding(
      padding: const EdgeInsets.only(top: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            question['question'] ?? question['header'] ?? '补充问题',
            style: const TextStyle(fontWeight: FontWeight.w600),
          ),
          for (final option in options)
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              controlAffinity: ListTileControlAffinity.leading,
              title: Text(option['label']),
              subtitle: option['description'] != null
                  ? Text(option['description'])
                  : null,
              value: !others.contains(id) && selected.contains(option['label']),
              onChanged: enabled
                  ? (checked) => setState(() {
                      others.remove(id);
                      if (question['isMultiple'] != true) selected.clear();
                      if (checked == true) {
                        selected.add(option['label']);
                      } else {
                        selected.remove(option['label']);
                      }
                    })
                  : null,
            ),
          if (options.isNotEmpty && question['isOther'] == true)
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              controlAffinity: ListTileControlAffinity.leading,
              title: const Text('其他回答'),
              value: others.contains(id),
              onChanged: enabled
                  ? (checked) => setState(() {
                      selected.clear();
                      if (checked == true) {
                        others.add(id);
                      } else {
                        others.remove(id);
                      }
                    })
                  : null,
            ),
          RemoteVisibility(
            visible: free,
            child: TextField(
              controller: controller,
              enabled: enabled,
              obscureText: question['isSecret'] == true,
              autocorrect: question['isSecret'] != true,
              enableSuggestions: question['isSecret'] != true,
              maxLines: question['isSecret'] == true ? 1 : 3,
              decoration: const InputDecoration(labelText: '你的回答'),
            ),
          ),
        ],
      ),
    );
  }
}
