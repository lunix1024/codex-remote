import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'api.dart';
import 'workbench.dart';
import 'ui/components/thread_details_sheet.dart';
import 'ui/theme/remote_theme.dart';
import 'ui/motion/remote_motion.dart';

const _questionMethod = 'item/tool/requestUserInput';

/// 聊天中只留一个紧凑入口。审批需要核对完整命令和目录，因此进入独立页面；
/// 补充回答仍以底部表单呈现，以便随时退回原问题。两者都不复用聊天草稿。
class RequestLauncher extends StatelessWidget {
  const RequestLauncher({super.key, required this.w, required this.request});
  final Workbench w;
  final Json request;

  @override
  Widget build(BuildContext context) {
    final question = request['method'] == _questionMethod;
    final scheme = Theme.of(context).colorScheme;
    final dark = scheme.brightness == Brightness.dark;
    final ink = question ? scheme.primary : RemoteTheme.warning(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: ListTile(
        tileColor: question
            ? scheme.secondaryContainer
            : dark
            ? const Color(0xff49331e)
            : const Color(0xfffff1dc),
        iconColor: ink,
        textColor: ink,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        leading: Icon(question ? Icons.chat_outlined : Icons.shield_outlined),
        title: Text(question ? '需要你的回答' : '等待你的审批'),
        trailing: const Icon(Icons.chevron_right),
        onTap: () => open(context),
      ),
    );
  }

  /// 状态条和聊天卡片共用入口。固定本次打开时的主机和业务身份，避免同名的
  /// 另一台电脑、会话或新请求在原弹层内取得上一个请求的确认和私密回答。
  void open(BuildContext context) {
    final host = w.address;
    final question = request['method'] == _questionMethod;
    Widget content(BuildContext context) => ListenableBuilder(
      listenable: w,
      builder: (context, _) {
        final current = _currentRequest(w, host, request);
        final body = current == null
            ? const Padding(
                padding: EdgeInsets.all(24),
                child: Text('此请求已处理或会话已切换，请返回查看最新状态。'),
              )
            : RequestCard(key: ValueKey(request['id']), w: w, request: current);
        if (question) {
          return SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(22, 0, 22, 24),
            child: body,
          );
        }
        return Scaffold(
          backgroundColor: Theme.of(context).colorScheme.surface,
          appBar: AppBar(
            centerTitle: true,
            title: Text(
              '操作审批',
              style: Theme.of(context).textTheme.titleMedium
                  ?.copyWith(fontSize: 18, fontWeight: FontWeight.w600),
            ),
            actions: [
              if (current != null)
                IconButton(
                  tooltip: '查看会话详情',
                  icon: const Icon(Icons.info_outline_rounded),
                  onPressed: () => showThreadDetails(context, w),
                ),
            ],
            bottom: const PreferredSize(
              preferredSize: Size.fromHeight(1),
              child: Divider(height: 1),
            ),
          ),
          body: SafeArea(
            top: false,
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(
                  maxWidth: RemoteTheme.readingWidth,
                ),
                child: body,
              ),
            ),
          ),
        );
      },
    );
    if (question) {
      showRemoteSheet<void>(context: context, builder: content);
    } else {
      Navigator.of(context).push(MaterialPageRoute<void>(builder: content));
    }
  }
}

Json? _currentRequest(Workbench w, String host, Json request) {
  if (w.address != host || w.selected?['id'] != request['threadId']) {
    return null;
  }
  return w.requests
      .where(
        (r) =>
            r['id'] == request['id'] &&
            r['threadId'] == request['threadId'] &&
            r['method'] == request['method'] &&
            r['status'] != 'resolved',
      )
      .firstOrNull;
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
  late final String host;

  @override
  void initState() {
    super.initState();
    host = widget.w.address;
  }

  @override
  void dispose() {
    for (final controller in texts.values) {
      controller.dispose();
    }
    super.dispose();
  }

  /// 在手指按下与松开之间，桌面也可能已经处理请求。重新读取当前请求并检查
  /// 身份、能力和在途状态，防止过期点击写入另一台主机或替换后的请求。
  Future<void> submit(Json answer) async {
    final w = widget.w;
    final current = _currentRequest(w, host, widget.request);
    if (busy || current == null || !w.requestEnabled(current)) return;
    setState(() {
      busy = true;
      error = '';
    });
    try {
      await w.respond(current, answer);
      if (!mounted ||
          w.address != host ||
          w.selected?['id'] != current['threadId']) {
        return;
      }
      // 只在本机得到接受回执时返回会话。其它设备先处理时保留失效说明，
      // 未知回执仍走操作台账，不主动重发或宣称命令已经执行成功。
      if (current['status'] == 'responding' ||
          current['status'] == 'resolved') {
        if (ModalRoute.of(context)?.isCurrent == true) Navigator.pop(context);
      } else if (current['status'] == 'pending') {
        error = w.notice.isEmpty ? '提交未成功，请核对后重试。' : w.notice;
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final w = widget.w, request = widget.request;
    final params = object(request['params']);
    final enabled = !busy && w.requestEnabled(request);
    final hint = switch (request['status']) {
      'submitting' || 'responding' => '已提交，正在等待主机确认…',
      'unknown' => '提交结果待确认，请返回会话查询结果，避免重复提交。',
      _ when busy => '正在提交…',
      _ when !w.capable('approvals') => '当前会话仅供查看，请在 Codex 桌面处理请求。',
      _ when !w.connected => '主机连接中断，请等待恢复连接。',
      _ when !enabled => '请返回会话核对最新状态后再处理。',
      _ => error,
    };
    final feedback = hint.isEmpty
        ? const SizedBox.shrink()
        : Semantics(
            liveRegion: true,
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 10),
              child: Text(
                hint,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            ),
          );
    if (request['method'] == _questionMethod) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  '补充信息',
                  style: Theme.of(context).textTheme.titleLarge,
                ),
              ),
              IconButton(
                tooltip: '关闭',
                icon: const Icon(Icons.close),
                onPressed: () => Navigator.pop(context),
              ),
            ],
          ),
          if (params['reason'] != null || params['message'] != null)
            Text(readable(params['reason'] ?? params['message'])),
          if (params['isBlocking'] == false) const Text('任务会继续进行，可以稍后回答。'),
          ..._questions(params, enabled),
          feedback,
        ],
      );
    }

    final method = request['method'];
    final permissions = method == 'item/permissions/requestApproval';
    final command = method == 'item/commandExecution/requestApproval';
    final file = method == 'item/fileChange/requestApproval';
    // 与主机的默认决定集合一致。上游显式给出空列表或未知类型时，不猜测
    // 任何额外权限，尤其不能把“允许整个会话”映射为“本次允许”。
    const decisions = {'accept': '本次允许', 'decline': '拒绝', 'cancel': '取消'};
    final available = params.containsKey('availableDecisions')
        ? params['availableDecisions']
        : decisions.keys.toList();
    final actions = <Widget>[
      if ((command || file) && available is List)
        for (final entry in decisions.entries)
          if (available.contains(entry.key))
            _decision(
              entry.value,
              {'decision': entry.key},
              primary: entry.key == 'accept',
              enabled: enabled,
            ),
      if (permissions) ...[
        _decision(
          '允许本轮权限',
          {'permissions': params['permissions'] ?? {}, 'scope': 'turn'},
          primary: true,
          enabled: enabled,
        ),
        _decision(
          '拒绝权限',
          {'permissions': <String, dynamic>{}, 'scope': 'turn'},
          primary: false,
          enabled: enabled,
        ),
      ],
    ];
    final footer = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (actions.isEmpty) const Text('此请求需要在 Codex 桌面处理，结果会自动同步。'),
        feedback,
        for (final action in actions)
          Padding(padding: const EdgeInsets.only(top: 10), child: action),
        if (actions.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 12, bottom: 8),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(
                  Icons.lock_outline,
                  size: 14,
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
                const SizedBox(width: 6),
                Flexible(
                  child: Text(
                    permissions ? '授权仅在本轮生效' : '仅对本次请求生效',
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
              ],
            ),
          ),
      ],
    );
    return LayoutBuilder(
      builder: (context, constraints) {
        final short =
            constraints.maxHeight < 560 ||
            MediaQuery.textScalerOf(context).scale(16) > 21;
        final body = _ApprovalDetails(
          w: w,
          params: params,
          compact: short,
          title: command
              ? '允许运行这条命令吗？'
              : file
              ? '允许修改这些文件吗？'
              : permissions
              ? '允许本轮使用这些权限吗？'
              : '请在桌面处理请求',
        );
        // 常规竖屏固定审批按钮，长命令独立滚动。横屏、大字号以及较长错误
        // 提示需要更多垂直空间，改为整页滚动以保证决定入口可达。
        return Padding(
          padding: const EdgeInsets.symmetric(horizontal: 24),
          child: short || hint.isNotEmpty
              ? SingleChildScrollView(child: Column(children: [body, footer]))
              : Column(
                  children: [
                    Expanded(child: SingleChildScrollView(child: body)),
                    footer,
                  ],
                ),
        );
      },
    );
  }

  Widget _decision(
    String label,
    Json response, {
    required bool primary,
    required bool enabled,
  }) {
    final callback = enabled ? () => submit(response) : null;
    return ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 52),
      child: primary
          ? FilledButton.icon(
              onPressed: callback,
              icon: const Icon(Icons.check_rounded, size: 20),
              label: Text(label),
            )
          : OutlinedButton(
              onPressed: callback,
              style: OutlinedButton.styleFrom(
                foregroundColor: Theme.of(context).colorScheme.onSurface,
              ),
              child: Text(label),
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
            _answerChoice(
              option['label'],
              readable(option['description']),
              !others.contains(id) && selected.contains(option['label']),
              question['isMultiple'] == true,
              enabled
                  ? () => setState(() {
                      error = '';
                      others.remove(id);
                      final checked = selected.contains(option['label']);
                      if (question['isMultiple'] != true) selected.clear();
                      if (!checked) {
                        selected.add(option['label']);
                      } else {
                        selected.remove(option['label']);
                      }
                    })
                  : null,
            ),
          if (options.isNotEmpty && question['isOther'] == true)
            _answerChoice(
              '其他回答',
              '',
              others.contains(id),
              false,
              enabled
                  ? () => setState(() {
                      error = '';
                      selected.clear();
                      if (!others.contains(id)) {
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
              enableIMEPersonalizedLearning: question['isSecret'] != true,
              onChanged: (_) {
                if (error.isNotEmpty) setState(() => error = '');
              },
              maxLines: question['isSecret'] == true ? 1 : 3,
              decoration: InputDecoration(
                labelText: question['isSecret'] == true ? '私密回答' : '你的回答',
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// 单选使用圆形标记，多选使用方框。整行都能点击，图标和读屏状态均
  /// 随选择同步更新，不靠颜色区分答案，也不会把私密文本传给外层会话。
  Widget _answerChoice(
    String label,
    String description,
    bool checked,
    bool multiple,
    VoidCallback? onTap,
  ) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Semantics(
        checked: checked,
        inMutuallyExclusiveGroup: !multiple,
        child: ListTile(
          onTap: onTap,
          enabled: onTap != null,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
            side: BorderSide(
              color: checked ? scheme.primary : scheme.outlineVariant,
            ),
          ),
          tileColor: checked ? scheme.secondaryContainer : scheme.surface,
          title: Text(label),
          subtitle: description.isEmpty ? null : Text(description),
          trailing: Icon(
            multiple
                ? checked
                      ? Icons.check_box_rounded
                      : Icons.check_box_outline_blank_rounded
                : checked
                ? Icons.check_circle_rounded
                : Icons.circle_outlined,
            color: checked ? scheme.primary : scheme.onSurfaceVariant,
          ),
        ),
      ),
    );
  }
}

/// 只按请求实际携带的数据展示上下文。命令的运行目录可能与项目目录不同，
/// 所以不以项目根路径补全；只有会话目录时明确标记来源，避免误导用户。
class _ApprovalDetails extends StatelessWidget {
  const _ApprovalDetails({
    required this.w,
    required this.params,
    required this.title,
    required this.compact,
  });
  final Workbench w;
  final Json params;
  final String title;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final dark = scheme.brightness == Brightness.dark;
    final thread = w.selected;
    final threadName = readable(thread?['title']);
    final command = readable(params['command']);
    final reason = readable(params['reason'] ?? params['message']);
    final cwd = readable(params['cwd']);
    final threadCwd = readable(thread?['cwd']);
    final details = <String, dynamic>{
      if (params['permissions'] != null) '申请权限': params['permissions'],
      if (params['changes'] != null) '文件修改': params['changes'],
      if (params['grantRoot'] != null) '申请目录': params['grantRoot'],
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (!compact)
          Padding(
            padding: const EdgeInsets.only(top: 18, bottom: 16),
            child: Image.asset(
              dark ? 'assets/pixel/shield_dark.png' : 'assets/pixel/shield.png',
              width: 224,
              height: 120,
              // 像素网格的原图为 112×60，必须显式放大才能与原型的双倍显示一致。
              fit: BoxFit.contain,
              filterQuality: FilterQuality.none,
              excludeFromSemantics: true,
            ),
          )
        else
          const SizedBox(height: 14),
        Text(
          title,
          textAlign: TextAlign.center,
          style: theme.textTheme.titleLarge?.copyWith(
            fontWeight: FontWeight.bold,
          ),
        ),
        TextButton(
          style: TextButton.styleFrom(foregroundColor: scheme.onSurfaceVariant),
          onPressed: () => Navigator.pop(context),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.chat_bubble_outline_rounded, size: 16),
              const SizedBox(width: 6),
              Flexible(
                child: Text(
                  threadName.isEmpty ? '返回会话' : threadName,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              const Icon(Icons.chevron_right_rounded, size: 18),
            ],
          ),
        ),
        if (command.isNotEmpty) ...[
          const SizedBox(height: 10),
          _Terminal(command: command),
        ],
        if (reason.isNotEmpty) ...[
          const SizedBox(height: 20),
          const Text('申请原因', style: TextStyle(fontWeight: FontWeight.w600)),
          const SizedBox(height: 7),
          SelectableText(
            reason,
            style: const TextStyle(fontSize: 15, height: 1.65),
          ),
        ],
        for (final detail in details.entries) ...[
          const SizedBox(height: 16),
          Text(detail.key, style: const TextStyle(fontWeight: FontWeight.w600)),
          const SizedBox(height: 6),
          SelectableText(
            readable(detail.value),
            style: const TextStyle(fontFamily: 'monospace', fontSize: 14),
          ),
        ],
        if (cwd.isNotEmpty || threadCwd.isNotEmpty) ...[
          const Divider(height: 32),
          Row(
            children: [
              Icon(
                Icons.folder_outlined,
                color: scheme.onSurfaceVariant,
                size: 20,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: SelectableText(
                  cwd.isEmpty ? '会话目录  $threadCwd' : cwd,
                  style: TextStyle(
                    fontSize: 14,
                    color: scheme.onSurfaceVariant,
                    fontFamily: 'monospace',
                  ),
                ),
              ),
            ],
          ),
        ],
        // 保留原始参数供核对，例如扩展的网络限制和授权范围，避免只看摘要。
        ExpansionTile(
          tilePadding: EdgeInsets.zero,
          title: Text(
            '查看操作详情',
            style: TextStyle(fontSize: 13, color: scheme.onSurfaceVariant),
          ),
          expandedAlignment: Alignment.centerLeft,
          children: [
            SelectableText(
              readable(params),
              style: const TextStyle(fontFamily: 'monospace', fontSize: 13),
            ),
          ],
        ),
      ],
    );
  }
}

/// 终端块不执行任何操作。保留多行、空格及参数原文，复制时不附加装饰用提示符。
class _Terminal extends StatelessWidget {
  const _Terminal({required this.command});
  final String command;

  @override
  Widget build(BuildContext context) => Material(
    clipBehavior: Clip.antiAlias,
    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
    color: Theme.of(context).brightness == Brightness.dark
        ? const Color(0xff101019)
        : const Color(0xff20212f),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ColoredBox(
          color: const Color(0x0cffffff),
          child: Padding(
            padding: const EdgeInsets.only(left: 16, right: 4),
            child: Row(
              children: [
                const Icon(
                  Icons.terminal_rounded,
                  size: 19,
                  color: Color(0xffdadbe6),
                ),
                const SizedBox(width: 8),
                const Expanded(
                  child: Text(
                    '终端命令',
                    style: TextStyle(fontSize: 14, color: Color(0xffdadbe6)),
                  ),
                ),
                IconButton(
                  tooltip: '复制命令',
                  icon: const Icon(
                    Icons.copy_rounded,
                    size: 18,
                    color: Color(0xffdadbe6),
                  ),
                  onPressed: () async {
                    await Clipboard.setData(ClipboardData(text: command));
                    if (context.mounted) {
                      ScaffoldMessenger.of(context)
                          .showSnackBar(const SnackBar(content: Text('命令已复制')));
                    }
                  },
                ),
              ],
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.all(17),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const ExcludeSemantics(
                child: Text(r'$', style: TextStyle(color: Color(0xffb6a2ff))),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: SelectableText(
                  command,
                  style: const TextStyle(
                    fontFamily: 'monospace',
                    fontSize: 15,
                    height: 1.45,
                    color: Color(0xfff9f9ff),
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    ),
  );
}
