import 'package:flutter/material.dart';

import '../../thread_activity.dart';
import '../motion/remote_motion.dart';

/// 小图标和文字共同表达状态；语义颜色兼顾深浅色主题，并保留读屏与长按说明。
/// 执行图标缓慢旋转，系统减少动画或侧栏隐藏时停止 ticker。
class ThreadStatusIcon extends StatefulWidget {
  const ThreadStatusIcon({super.key, required this.indicator});
  final ThreadIndicator indicator;
  @override
  State<ThreadStatusIcon> createState() => _ThreadStatusIconState();
}

class _ThreadStatusIconState extends State<ThreadStatusIcon>
    with SingleTickerProviderStateMixin {
  late final rotation = AnimationController(
    vsync: this,
    duration: const Duration(seconds: 2),
  );

  void syncAnimation() {
    final animate =
        widget.indicator.phase == ThreadPhase.running &&
        !MediaQuery.disableAnimationsOf(context) &&
        TickerMode.valuesOf(context).enabled;
    if (animate && !rotation.isAnimating) rotation.repeat();
    if (!animate) rotation.stop();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    syncAnimation();
  }

  @override
  void didUpdateWidget(ThreadStatusIcon oldWidget) {
    super.didUpdateWidget(oldWidget);
    syncAnimation();
  }

  @override
  void dispose() {
    rotation.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final dark = theme.brightness == Brightness.dark;
    final warning = dark ? const Color(0xffedbc71) : const Color(0xff966000);
    final neutral = theme.colorScheme.onSurfaceVariant;
    final (icon, color) = switch (widget.indicator.phase) {
      ThreadPhase.running => (
        Icons.autorenew_rounded,
        theme.colorScheme.primary,
      ),
      ThreadPhase.completed => (
        Icons.check_circle_outline_rounded,
        dark ? const Color(0xff80c9a7) : const Color(0xff28714e),
      ),
      ThreadPhase.stopped => (Icons.stop_circle_outlined, neutral),
      ThreadPhase.failed => (
        Icons.error_outline_rounded,
        theme.colorScheme.error,
      ),
      ThreadPhase.approval => (Icons.gpp_maybe_outlined, warning),
      ThreadPhase.input => (Icons.live_help_outlined, warning),
      ThreadPhase.attention => (Icons.pending_actions_outlined, warning),
      ThreadPhase.uncertain => (Icons.manage_search_rounded, warning),
      ThreadPhase.history => (Icons.history_rounded, neutral),
      ThreadPhase.idle => (Icons.radio_button_unchecked_rounded, neutral),
      ThreadPhase.unknown => (Icons.help_outline_rounded, neutral),
    };
    final size = MediaQuery.textScalerOf(context)
        .scale(theme.textTheme.bodyLarge!.fontSize!);
    final glyph = Icon(icon, size: size, color: color, applyTextScaling: false);
    return Tooltip(
      message: widget.indicator.label,
      child: Semantics(
        label: widget.indicator.label,
        child: ExcludeSemantics(
          child: SizedBox.square(
            dimension: size,
            child: RotationTransition(
              turns: widget.indicator.phase == ThreadPhase.running
                  ? rotation
                  : const AlwaysStoppedAnimation(0),
              child: RemoteSwap(
                child: KeyedSubtree(
                  key: ValueKey(widget.indicator.phase),
                  child: glyph,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 蓝点只承担未读提示，独立于左侧执行状态，也随正文的系统缩放比例调整。
class ThreadUnreadDot extends StatelessWidget {
  const ThreadUnreadDot({super.key});
  @override
  Widget build(BuildContext context) => Tooltip(
    message: '有未读的完成结果',
    child: Semantics(
      label: '有未读的完成结果',
      child: Container(
        width: MediaQuery.textScalerOf(context).scale(6),
        height: MediaQuery.textScalerOf(context).scale(6),
        decoration: BoxDecoration(
          color: Theme.of(context).colorScheme.primary,
          shape: BoxShape.circle,
        ),
      ),
    ),
  );
}
