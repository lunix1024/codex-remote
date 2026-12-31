import 'package:flutter/material.dart';

import '../../thread_activity.dart';
import '../motion/remote_motion.dart';
import '../theme/remote_theme.dart';

/// 标题旁的文字与图标共用语义色，浅底单独计算，确保深色主题也能辨认。
Color phaseColor(BuildContext context, ThreadPhase phase) {
  final scheme = Theme.of(context).colorScheme;
  return switch (phase) {
    ThreadPhase.running => scheme.primary,
    ThreadPhase.completed => RemoteTheme.success(context),
    ThreadPhase.approval ||
    ThreadPhase.uncertain ||
    ThreadPhase.attention => RemoteTheme.warning(context),
    ThreadPhase.input => RemoteTheme.info(context),
    ThreadPhase.failed => scheme.error,
    _ => scheme.onSurfaceVariant,
  };
}

/// 小图标和文字共同表达状态；语义颜色兼顾深浅色主题，并保留读屏与长按说明。
/// 执行图标缓慢旋转，系统减少动画或侧栏隐藏时停止 ticker。
class ThreadStatusIcon extends StatefulWidget {
  const ThreadStatusIcon({
    super.key,
    required this.indicator,
    this.tile = false,
  });
  final bool tile;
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
    // 已完成、停止和空闲等常规状态保留不同图形，只有正在运行或需要处理的行使用色块。
    // 详情页继续沿用完整的状态色，避免削弱单个会话的结果反馈。
    final muted =
        widget.tile &&
        switch (widget.indicator.phase) {
          ThreadPhase.completed ||
          ThreadPhase.stopped ||
          ThreadPhase.idle ||
          ThreadPhase.history ||
          ThreadPhase.unknown => true,
          _ => false,
        };
    final color = muted
        ? theme.colorScheme.onSurfaceVariant
        : phaseColor(context, widget.indicator.phase);
    final icon = switch (widget.indicator.phase) {
      ThreadPhase.running => Icons.autorenew_rounded,
      ThreadPhase.completed => Icons.check_circle_outline_rounded,
      ThreadPhase.stopped => Icons.stop_circle_outlined,
      ThreadPhase.failed => Icons.error_outline_rounded,
      ThreadPhase.approval => Icons.gpp_maybe_outlined,
      ThreadPhase.input => Icons.chat_bubble_outline_rounded,
      ThreadPhase.attention => Icons.pending_actions_outlined,
      ThreadPhase.uncertain => Icons.manage_search_rounded,
      ThreadPhase.history => Icons.history_rounded,
      ThreadPhase.idle => Icons.radio_button_unchecked_rounded,
      ThreadPhase.unknown => Icons.help_outline_rounded,
    };
    final size = MediaQuery.textScalerOf(context)
        .scale(widget.tile ? 22 : theme.textTheme.bodyLarge!.fontSize!)
        .clamp(16.0, 36.0);
    final glyph = Icon(icon, size: size, color: color, applyTextScaling: false);
    final body = RotationTransition(
      turns: widget.indicator.phase == ThreadPhase.running
          ? rotation
          : const AlwaysStoppedAnimation(0),
      child: RemoteSwap(
        child: KeyedSubtree(
          key: ValueKey(widget.indicator.phase),
          child: glyph,
        ),
      ),
    );
    return Tooltip(
      message: widget.indicator.label,
      child: Semantics(
        label: widget.indicator.label,
        child: ExcludeSemantics(
          child: widget.tile
              ? Container(
                  width: size + 20,
                  height: size + 20,
                  decoration: muted
                      ? null
                      : BoxDecoration(
                          color: color.withValues(
                            alpha: RemoteTheme.isDark(context) ? 0.18 : 0.10,
                          ),
                          borderRadius: BorderRadius.circular(12),
                        ),
                  alignment: Alignment.center,
                  child: body,
                )
              : body,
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
