import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../api.dart';
import '../../workbench.dart';
import '../theme/remote_theme.dart';
import '../motion/remote_motion.dart';

/// 会话栏入口不依赖当前会话；圆环始终表示当前主机账户的周剩余额度。
class CodexInfoButton extends StatelessWidget {
  const CodexInfoButton({super.key, required this.w});
  final Workbench w;

  @override
  Widget build(BuildContext context) => CodexQuotaRing(
    remaining: w.codexInfo.remaining,
    onPressed: () => showCodexInfo(context, w),
  );
}

/// 数字转为简短中文读法，保证读屏读出的是剩余百分比，而不是孤立数字。
String quotaSpokenNumber(int value) {
  const digits = ['零', '一', '二', '三', '四', '五', '六', '七', '八', '九'];
  if (value == 100) return '一百';
  if (value < 10) return digits[value];
  final tens = value ~/ 10, units = value % 10;
  return '${tens == 1 ? '' : digits[tens]}十${units == 0 ? '' : digits[units]}';
}

/// 颜色仅作为辅助提示；入口数字和读屏描述同时表达真实比例。
Color quotaColor(BuildContext context, int? remaining) {
  final scheme = Theme.of(context).colorScheme;
  if (remaining != null && remaining <= 10) return scheme.error;
  if (remaining != null && remaining <= 20) {
    return Theme.of(context).brightness == Brightness.dark
        ? const Color(0xffffc078)
        : const Color(0xff986000);
  }
  return scheme.primary;
}

class CodexQuotaRing extends StatelessWidget {
  const CodexQuotaRing({
    super.key,
    required this.remaining,
    required this.onPressed,
  });
  final int? remaining;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final label = remaining == null
        ? 'Codex 信息，周额度暂不可用'
        : 'Codex 信息，周额度剩余百分之${quotaSpokenNumber(remaining!)}';
    return Semantics(
      button: true,
      label: label,
      onTap: onPressed,
      child: ExcludeSemantics(
        child: Tooltip(
          message: remaining == null
              ? '查看 Codex 信息'
              : '周剩余额度 $remaining%，查看 Codex 信息',
          excludeFromSemantics: true,
          child: SizedBox.square(
            dimension: 48,
            child: InkResponse(
              onTap: onPressed,
              radius: 24,
              child: Center(
                child: TweenAnimationBuilder<double>(
                  tween: Tween(begin: 0, end: (remaining ?? 0) / 100),
                  duration: RemoteTheme.motion(context, RemoteTheme.quick),
                  builder: (context, fraction, _) => CustomPaint(
                    painter: CodexQuotaPainter(
                      fraction: remaining == null ? null : fraction,
                      color: quotaColor(context, remaining),
                      track: scheme.outlineVariant.withValues(alpha: .55),
                    ),
                    child: SizedBox.square(
                      dimension: 44,
                      child: Padding(
                        padding: const EdgeInsets.all(5),
                        child: FittedBox(
                          fit: BoxFit.scaleDown,
                          child: Text(
                            remaining == null ? '—' : '$remaining%',
                            style: TextStyle(
                              color: scheme.onSurface,
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 先绘制完整浅色底环，再覆盖剩余彩弧；满额单独绘制整圆，避免圆角接缝。
class CodexQuotaPainter extends CustomPainter {
  const CodexQuotaPainter({
    required this.fraction,
    required this.color,
    required this.track,
  });
  final double? fraction;
  final Color color, track;

  @override
  void paint(Canvas canvas, Size size) {
    final center = size.center(Offset.zero);
    final radius = math.min(size.width, size.height) / 2 - 1.5;
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 3
      ..strokeCap = StrokeCap.round
      ..color = track;
    canvas.drawCircle(center, radius, paint);
    final value = fraction;
    if (value == null || value <= 0) return;
    paint.color = color;
    if (value >= 1) {
      canvas.drawCircle(center, radius, paint);
    } else {
      canvas.drawArc(
        Rect.fromCircle(center: center, radius: radius),
        -math.pi / 2,
        math.pi * 2 * value,
        false,
        paint,
      );
    }
  }

  @override
  bool shouldRepaint(CodexQuotaPainter oldDelegate) =>
      fraction != oldDelegate.fraction ||
      color != oldDelegate.color ||
      track != oldDelegate.track;
}

Future<void> showCodexInfo(BuildContext context, Workbench w) async {
  unawaited(w.codexInfo.refresh());
  await showRemoteSheet<void>(
    context: context,
    builder: (_) => _CodexInfoSheet(w: w),
  );
}

/// 时间字段严格按协议的秒处理；无值时不展示 1970 年或猜测重置日期。
DateTime? codexInfoDate(dynamic seconds) =>
    seconds is int && seconds > 0 && seconds <= 8640000000000
    ? DateTime.fromMillisecondsSinceEpoch(seconds * 1000).toLocal()
    : null;

String codexInfoTime(dynamic seconds) {
  final date = codexInfoDate(seconds);
  if (date == null) return '暂不可用';
  String two(int n) => n.toString().padLeft(2, '0');
  return '${date.year}-${two(date.month)}-${two(date.day)} ${two(date.hour)}:${two(date.minute)}';
}

String codexResetHint(dynamic seconds, DateTime now) {
  final date = codexInfoDate(seconds);
  if (date == null) return '';
  final duration = date.difference(now);
  if (duration.isNegative || duration == Duration.zero) return '已到重置时间，等待上游更新';
  if (duration.inDays > 0) {
    return '还有 ${duration.inDays} 天 ${duration.inHours % 24} 小时';
  }
  if (duration.inHours > 0) {
    return '还有 ${duration.inHours} 小时 ${duration.inMinutes % 60} 分钟';
  }
  return duration.inMinutes > 0 ? '还有 ${duration.inMinutes} 分钟' : '不到 1 分钟';
}

class _CodexInfoSheet extends StatefulWidget {
  const _CodexInfoSheet({required this.w});
  final Workbench w;

  @override
  State<_CodexInfoSheet> createState() => _CodexInfoSheetState();
}

class _CodexInfoSheetState extends State<_CodexInfoSheet> {
  Timer? _clock;

  @override
  void initState() {
    super.initState();
    // 只在面板打开时更新剩余时长文字；网络重置查询由额度状态统一调度。
    _clock = Timer.periodic(const Duration(minutes: 1), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _clock?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.w,
    builder: (context, _) {
      final info = widget.w.codexInfo;
      final data = info.snapshot;
      final weekly = object(data?['weekly']);
      final reset = object(data?['resetCredits']);
      final cards = objects(reset['credits']);
      final credits = object(data?['credits']);
      final now = DateTime.now();
      // 面板持续绑定当前状态；切换主机或账户后不会持有旧快照的闭包副本。
      return RemoteFormSheet(
        title: const Text('Codex 信息'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              RemoteVisibility(
                visible: info.loading,
                child: const Padding(
                  padding: EdgeInsets.only(bottom: 16),
                  child: LinearProgressIndicator(minHeight: 2),
                ),
              ),
              RemoteVisibility(
                visible: info.error.isNotEmpty,
                child: _InfoField(label: '读取提示', value: info.error),
              ),
              if (data != null && info.stale)
                const _InfoField(label: '数据状态', value: '数据可能已过期，请刷新后查看。'),
              if (data == null && !info.loading && info.error.isEmpty)
                const _InfoField(label: '额度暂不可用', value: '等待主机连接 Codex 后重试。'),
              _InfoField(
                label: '当前套餐',
                value: data?['planType'] is String ? data!['planType'] : '暂不可用',
              ),
              _InfoField(
                label: '周剩余额度',
                value: weekly['remainingPercent'] is int
                    ? '${weekly['remainingPercent']}%'
                    : '暂不可用',
                prominent: true,
              ),
              _InfoField(
                label: '下次重置',
                value: codexInfoTime(weekly['resetsAt']),
                hint: codexResetHint(weekly['resetsAt'], now),
              ),
              _InfoField(
                label: '重置卡',
                value: reset['availableCount'] is int
                    ? '可用 ${reset['availableCount']} 张'
                    : '暂不可用',
                hint: reset.isNotEmpty && reset['credits'] == null
                    ? '上游仅提供数量，暂无卡片明细。'
                    : '',
              ),
              for (final card in cards)
                _InfoField(
                  label: card['title'] is String ? card['title'] : '额度重置卡',
                  value:
                      const {
                        'available': '可用',
                        'redeeming': '使用中',
                        'redeemed': '已使用',
                      }[card['status']] ??
                      '状态未知',
                  hint: [
                    if (card['description'] is String) card['description'],
                    if (card['grantedAt'] != null)
                      '获得时间：${codexInfoTime(card['grantedAt'])}',
                    if (card['expiresAt'] != null)
                      '到期时间：${codexInfoTime(card['expiresAt'])}',
                  ].join('\n'),
                ),
              for (final window in objects(data?['windows']))
                if (window['limitId'] != weekly['limitId'] ||
                    window['windowDurationMins'] !=
                        weekly['windowDurationMins'])
                  _InfoField(
                    label: _windowName(window),
                    value: '剩余 ${window['remainingPercent']}%',
                    hint: '下次重置：${codexInfoTime(window['resetsAt'])}',
                  ),
              if (credits.isNotEmpty)
                _InfoField(
                  label: '额外积分',
                  value: credits['unlimited'] == true
                      ? '不限额'
                      : credits['balance'] is String
                      ? credits['balance']
                      : credits['hasCredits'] == false
                      ? '无可用积分'
                      : '余额暂不可用',
                ),
              _InfoField(
                label: '更新时间',
                value: codexInfoTime(data?['updatedAt']),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('关闭'),
          ),
          FilledButton.tonalIcon(
            onPressed: info.loading ? null : info.refresh,
            icon: const Icon(Icons.refresh),
            label: RemoteSwap(
              child: Text(
                info.loading ? '刷新中…' : '刷新',
                key: ValueKey(info.loading),
              ),
            ),
          ),
        ],
      );
    },
  );

  String _windowName(Json window) {
    final minutes = window['windowDurationMins'];
    final duration = minutes == 10080
        ? '周额度'
        : minutes is int
        ? minutes % 60 == 0
              ? '${minutes ~/ 60} 小时额度'
              : '$minutes 分钟额度'
        : '额度';
    final name = window['limitName'] ?? window['limitId'];
    return name == 'codex' || name == null ? duration : '$name · $duration';
  }
}

/// 信息采用纵向字段布局，长卡片说明和系统大字号不挤压右侧数值。
class _InfoField extends StatelessWidget {
  const _InfoField({
    required this.label,
    required this.value,
    this.hint = '',
    this.prominent = false,
  });
  final String label, value, hint;
  final bool prominent;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 20),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label, style: Theme.of(context).textTheme.labelLarge),
        const SizedBox(height: 4),
        Text(
          value,
          style: prominent
              ? Theme.of(context).textTheme.headlineMedium
              : Theme.of(context).textTheme.bodyLarge,
        ),
        if (hint.isNotEmpty) ...[
          const SizedBox(height: 4),
          Text(hint, style: Theme.of(context).textTheme.bodyMedium),
        ],
      ],
    ),
  );
}
