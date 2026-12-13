import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../api.dart';
import '../../requests.dart';
import '../../workbench.dart';
import '../motion/remote_motion.dart';
import '../theme/remote_theme.dart';

enum _Phase {
  hidden,
  running,
  input,
  approval,
  uncertain,
  offline,
  completed,
  stopped,
  failed,
}

/// 只从主机状态和当前轮次提取轻量显示数据，不解析工具正文、不请求工具详情。
class _Activity {
  const _Activity(
    this.identity,
    this.phase,
    this.title, {
    this.turn = const {},
    this.request,
    this.operation,
    this.tool,
  });
  final String identity, title;
  final _Phase phase;
  final Json turn;
  final Json? request, operation, tool;
  bool get terminal => phase == _Phase.completed || phase == _Phase.stopped;
  bool get working => phase == _Phase.running;
  bool get visible => phase != _Phase.hidden;
}

num? _number(Json value, String key) =>
    value[key] is num ? value[key] as num : null;
int? _timestamp(Json turn, String milliseconds, String seconds) {
  final value =
      _number(turn, milliseconds) ?? ((_number(turn, seconds) ?? 0) * 1000);
  return value > 0 ? value.toInt() : null;
}

_Activity _describe(Workbench w) {
  final thread = w.selected;
  if (thread == null) return const _Activity('', _Phase.hidden, '');
  final active = thread['activeTurnId'];
  // POST 回执可能早于轮次事件，不能把上一轮的工具和用时当作新任务的状态。
  final turn = active != null
      ? w.turns.where((row) => row['id'] == active).firstOrNull ??
            <String, dynamic>{'id': active, 'status': 'inProgress', 'items': []}
      : w.turns.lastOrNull ?? object(object(thread['activity'])['lastTurn']);
  final identity = '${w.address}/${thread['id']}/${turn['id'] ?? active ?? ''}';
  final pending = w.requests
      .where(
        (row) => row['threadId'] == thread['id'] && row['status'] != 'resolved',
      )
      .firstOrNull;
  final operation = w.pending(thread['id']);
  final running = active != null || turn['status'] == 'inProgress';
  if (!w.connected) {
    return _Activity(
      identity,
      running || pending != null || operation != null
          ? _Phase.offline
          : _Phase.hidden,
      '连接中断，状态待确认',
      turn: turn,
    );
  }
  if (operation != null && !w.isWriting(operation)) {
    return _Activity(
      identity,
      _Phase.uncertain,
      '操作结果待确认',
      turn: turn,
      operation: operation,
    );
  }
  if (pending != null) {
    final input = pending['method'] == 'item/tool/requestUserInput';
    // 非阻塞问题允许任务继续处理，保留回答入口但不把执行动画错误地暂停。
    final nonBlocking =
        input && object(pending['params'])['isBlocking'] == false && running;
    final submitting = ['submitting', 'responding'].contains(pending['status']);
    return _Activity(
      identity,
      submitting || nonBlocking
          ? _Phase.running
          : input
          ? _Phase.input
          : _Phase.approval,
      submitting
          ? '正在提交${input ? '回答' : '决定'}'
          : nonBlocking
          ? '正在处理，可补充回答'
          : input
          ? '等待你的回答'
          : '等待你的确认',
      turn: turn,
      request: submitting ? null : pending,
    );
  }
  if (running) {
    final items = objects(turn['items']);
    final latest = items.reversed
        .where(
          (row) => !['reasoning', 'contextCompaction'].contains(row['type']),
        )
        .firstOrNull;
    if (latest?['type'] == 'userMessage') {
      final delivery = latest?['localDelivery'];
      if (delivery == 'sent') {
        return _Activity(identity, _Phase.running, '已追加，等待响应', turn: turn);
      }
      if (delivery == 'sending') {
        return _Activity(identity, _Phase.running, '正在追加指令', turn: turn);
      }
    }
    final tool = items.reversed
        .where(
          (row) =>
              ![
                'userMessage',
                'agentMessage',
                'plan',
                'reasoning',
                'contextCompaction',
              ].contains(row['type']) &&
              row['status'] == 'inProgress',
        )
        .firstOrNull;
    final title = tool?['title'];
    if (title is String && title.trim().isNotEmpty) {
      return _Activity(
        identity,
        _Phase.running,
        title.startsWith('正在') ? title : '正在$title',
        turn: turn,
        tool: tool,
      );
    }
    return _Activity(
      identity,
      _Phase.running,
      latest?['type'] == 'agentMessage' && latest?['status'] == 'inProgress'
          ? '正在生成回复'
          : '正在处理',
      turn: turn,
    );
  }
  final status = turn['status'];
  if (status == 'failed' || thread['status'] == 'systemError') {
    return _Activity(identity, _Phase.failed, '执行失败', turn: turn);
  }
  if (status == 'completed') {
    return _Activity(identity, _Phase.completed, '执行完成', turn: turn);
  }
  if (status == 'interrupted') {
    return _Activity(identity, _Phase.stopped, '已停止', turn: turn);
  }
  return _Activity(identity, _Phase.hidden, '', turn: turn);
}

/// 会话状态条独立监听工作台。完成提示只在亲历执行→完成时显示，翻看历史不会重播。
/// 周期动画与计时器分别放在子组件中，不让每一帧或每一秒触发整段聊天重建。
class ExecutionStatusBar extends StatefulWidget {
  const ExecutionStatusBar({
    super.key,
    required this.w,
    this.compact = false,
    this.hasRequestCards = false,
    this.onShowTool,
  });
  final Workbench w;
  final bool compact;
  final bool hasRequestCards;
  final void Function(Json turn, Json item)? onShowTool;
  @override
  State<ExecutionStatusBar> createState() => _ExecutionStatusBarState();
}

class _ExecutionStatusBarState extends State<ExecutionStatusBar> {
  late _Activity activity;
  Timer? completion;
  bool sawWorking = false, showTerminal = false;
  @override
  void initState() {
    super.initState();
    activity = _describe(widget.w);
    sawWorking = activity.working || activity.request != null;
    widget.w.addListener(changed);
  }

  void changed() {
    if (mounted) setState(refresh);
  }

  void refresh() {
    final next = _describe(widget.w);
    if (next.identity != activity.identity) {
      completion?.cancel();
      showTerminal = false;
      sawWorking = false;
    }
    if (next.working || next.request != null) {
      sawWorking = true;
      showTerminal = false;
      completion?.cancel();
    }
    if (next.terminal && !activity.terminal && sawWorking) {
      showTerminal = true;
      completion?.cancel();
      completion = Timer(const Duration(seconds: 2), () {
        if (mounted) setState(() => showTerminal = false);
      });
    }
    activity = next;
  }

  @override
  void didUpdateWidget(covariant ExecutionStatusBar old) {
    super.didUpdateWidget(old);
    if (old.w != widget.w) {
      old.w.removeListener(changed);
      widget.w.addListener(changed);
    }
    refresh();
  }

  @override
  void dispose() {
    completion?.cancel();
    widget.w.removeListener(changed);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final visible = activity.visible && (!activity.terminal || showTerminal);
    final scheme = Theme.of(context).colorScheme;
    final warning = Theme.of(context).brightness == Brightness.dark
        ? const Color(0xffedbc71)
        : const Color(0xff966000);
    final color = switch (activity.phase) {
      _Phase.failed => scheme.error,
      _Phase.approval || _Phase.input || _Phase.uncertain => warning,
      _Phase.offline || _Phase.stopped => scheme.onSurfaceVariant,
      _Phase.completed =>
        Theme.of(context).brightness == Brightness.dark
            ? const Color(0xff80c9a7)
            : const Color(0xff28714e),
      _ => scheme.primary,
    };
    final icon = switch (activity.phase) {
      _Phase.approval || _Phase.input => Icons.help_outline_rounded,
      _Phase.uncertain => Icons.manage_search_rounded,
      _Phase.offline => Icons.cloud_off_outlined,
      _Phase.failed => Icons.error_outline_rounded,
      _Phase.stopped => Icons.stop_circle_outlined,
      _ => Icons.check_circle_outline_rounded,
    };
    final w = widget.w;
    final stop = w.active && w.capable('interrupt');
    final tool = activity.tool;
    // 仅实际命中正在执行的工具时显示下拉入口，避免“等待响应”等占位状态打开旧任务。
    final canInspect = tool != null && widget.onShowTool != null;
    final title = Semantics(
      liveRegion: true,
      child: Text(
        activity.title,
        maxLines: widget.compact ? 1 : 2,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          fontSize: 14,
          fontWeight: FontWeight.w600,
          color: color,
        ),
      ),
    );
    final alreadyShown = widget.hasRequestCards && activity.request != null;
    // 请求卡片自己能进入审批，状态条仅在仍有执行、停止或异常处理动作时继续占位。
    final show = visible && (!alreadyShown || activity.working || stop);
    final showStop =
        stop && activity.operation == null && activity.phase != _Phase.offline;
    return RemoteVisibility(
      visible: show,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 20),
        child: ConstrainedBox(
          constraints: BoxConstraints(minHeight: widget.compact ? 36 : 44),
          child: Row(
            children: [
              if (activity.working)
                // 状态条为计时和停止按钮预留宽度，长按或读屏仍能获知本轮能否追加。
                Tooltip(
                  message: w.capable('steer') ? '可以继续追加指令' : '请等待任务完成',
                  child: ExecutionDots(
                    enabled: show && w.foreground,
                    color: color,
                  ),
                )
              else
                Icon(icon, size: 19, color: color),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Row(
                      children: [
                        Flexible(
                          flex: 2,
                          child: canInspect
                              ? InkWell(
                                  borderRadius: BorderRadius.circular(8),
                                  onTap: () =>
                                      widget.onShowTool!(activity.turn, tool),
                                  child: ConstrainedBox(
                                    constraints: BoxConstraints(
                                      minHeight: widget.compact ? 36 : 44,
                                    ),
                                    child: Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Flexible(child: title),
                                        Icon(
                                          Icons.keyboard_arrow_down_rounded,
                                          size: 16,
                                          color: color,
                                          semanticLabel: '查看执行详情',
                                        ),
                                      ],
                                    ),
                                  ),
                                )
                              : title,
                        ),
                        const SizedBox(width: 8),
                        // 时间不占据停止按钮的保留位置，窄幅大字号下让时钟随剩余空间缩放。
                        Flexible(
                          child: FittedBox(
                            fit: BoxFit.scaleDown,
                            child: _ExecutionClock(
                              key: ValueKey(activity.identity),
                              turn: activity.turn,
                              running: activity.working,
                              enabled: show && w.foreground,
                            ),
                          ),
                        ),
                      ],
                    ),
                    if (activity.working &&
                        !w.capable('steer') &&
                        !widget.compact)
                      Text(
                        '请等待任务完成',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12,
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                  ],
                ),
              ),
              if (activity.request != null && !alreadyShown)
                TextButton(
                  onPressed: () => RequestLauncher(
                    w: w,
                    request: activity.request!,
                  ).open(context),
                  child: const Text('处理'),
                ),
              if (activity.operation != null)
                TextButton(
                  onPressed: () => w.query(activity.operation!),
                  child: const Text('查询结果'),
                ),
              if (activity.phase == _Phase.failed)
                TextButton(
                  onPressed: () => showRemoteSheet<void>(
                    context: context,
                    builder: (_) => Padding(
                      padding: const EdgeInsets.all(20),
                      child: SelectableText(
                        readable(
                          activity.turn['error'] ?? '本轮执行失败，请查看会话中的错误信息。',
                        ),
                      ),
                    ),
                  ),
                  child: const Text('查看详情'),
                ),
              if (showStop)
                Tooltip(
                  message: '停止任务',
                  child: TextButton.icon(
                    style: TextButton.styleFrom(
                      foregroundColor: scheme.onSurface,
                      minimumSize: const Size(48, 48),
                      padding: const EdgeInsets.symmetric(horizontal: 4),
                    ),
                    onPressed: w.canWrite ? () => _confirmStop(context) : null,
                    icon: const Icon(Icons.stop_rounded, size: 17),
                    label: const Text('停止'),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  /// 停止确认页只对打开时的同一轮生效。用户阅读期间若电脑已完成并启动新一轮，禁止误停。
  Future<void> _confirmStop(BuildContext context) async {
    final w = widget.w;
    final identity = activity.identity;
    final confirm = await showRemoteDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('停止当前任务？'),
        content: const Text('已完成的改动会保留，你可以稍后继续发送消息。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('继续执行'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('停止任务'),
          ),
        ],
      ),
    );
    if (mounted &&
        confirm == true &&
        widget.w == w &&
        _describe(w).identity == identity) {
      await w.stop();
    }
  }
}

/// 五段波形通过画布重绘改变高度和透明度，固定尺寸不会影响文字、输入框或阅读位置。
class ExecutionDots extends StatefulWidget {
  const ExecutionDots({super.key, required this.enabled, required this.color});
  final bool enabled;
  final Color color;
  @override
  State<ExecutionDots> createState() => _ExecutionDotsState();
}

class _ExecutionDotsState extends State<ExecutionDots>
    with SingleTickerProviderStateMixin {
  late final controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1200),
  );
  bool get animate =>
      widget.enabled &&
      !MediaQuery.disableAnimationsOf(context) &&
      TickerMode.valuesOf(context).enabled;
  void sync() {
    if (animate && !controller.isAnimating) controller.repeat();
    if (!animate) controller.stop();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    sync();
  }

  @override
  void didUpdateWidget(covariant ExecutionDots old) {
    super.didUpdateWidget(old);
    sync();
  }

  @override
  void dispose() {
    controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
    child: RepaintBoundary(
      child: CustomPaint(
        size: const Size(22, 22),
        painter: _DotsPainter(controller, widget.color, animate),
      ),
    ),
  );
}

class _DotsPainter extends CustomPainter {
  _DotsPainter(this.progress, this.color, this.animate)
    : super(repaint: progress);
  final Animation<double> progress;
  final Color color;
  final bool animate;
  @override
  void paint(Canvas canvas, Size size) {
    final brush = Paint()
      ..strokeWidth = 2.6
      ..strokeCap = StrokeCap.round;
    for (var i = 0; i < 5; i++) {
      final pulse = animate
          ? .7 + .3 * math.sin((progress.value - i * .18) * math.pi * 2)
          : 1.0;
      final mid = size.height / 2;
      final h = (8 - (i - 2).abs() * 2.5) * pulse;
      final x = 2 + i * 4.5;
      brush.color = color.withValues(alpha: .55 + .45 * pulse);
      canvas.drawLine(Offset(x, mid - h), Offset(x, mid + h), brush);
    }
  }

  @override
  bool shouldRepaint(covariant _DotsPainter old) =>
      old.color != color || old.animate != animate || old.progress != progress;
}

/// 只使用上游开始时间；缺失时留空。计时器只刷新自身，后台与不可见状态停止唤醒。
class _ExecutionClock extends StatefulWidget {
  const _ExecutionClock({
    super.key,
    required this.turn,
    required this.running,
    required this.enabled,
  });
  final Json turn;
  final bool running, enabled;
  @override
  State<_ExecutionClock> createState() => _ExecutionClockState();
}

class _ExecutionClockState extends State<_ExecutionClock> {
  Timer? timer;
  void sync() {
    timer?.cancel();
    if (widget.enabled &&
        widget.running &&
        _timestamp(widget.turn, 'startedAtMs', 'startedAt') != null &&
        TickerMode.valuesOf(context).enabled) {
      timer = Timer.periodic(const Duration(seconds: 1), (_) {
        if (mounted) setState(() {});
      });
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    sync();
  }

  @override
  void didUpdateWidget(covariant _ExecutionClock old) {
    super.didUpdateWidget(old);
    sync();
  }

  @override
  void dispose() {
    timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final start = _timestamp(widget.turn, 'startedAtMs', 'startedAt');
    final end = _timestamp(widget.turn, 'completedAtMs', 'completedAt');
    final elapsed = widget.running && start != null
        ? DateTime.now().millisecondsSinceEpoch - start
        : _number(widget.turn, 'durationMs')?.toInt() ??
              (start != null && end != null ? end - start : null);
    if (elapsed == null || elapsed < 0) return const SizedBox.shrink();
    final seconds = elapsed ~/ 1000;
    String digits(int value) => value.toString().padLeft(2, '0');
    final text = seconds >= 3600
        ? '${digits(seconds ~/ 3600)}:${digits(seconds % 3600 ~/ 60)}:${digits(seconds % 60)}'
        : '${digits(seconds ~/ 60)}:${digits(seconds % 60)}';
    return Text(
      text,
      semanticsLabel: '已用时间 $text',
      style: TextStyle(
        fontSize: 12,
        fontFeatures: const [FontFeature.tabularFigures()],
        color: Theme.of(context).colorScheme.onSurfaceVariant,
      ),
    );
  }
}
