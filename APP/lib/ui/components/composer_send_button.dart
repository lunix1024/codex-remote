import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../motion/remote_motion.dart';
import '../theme/remote_theme.dart';

/// 输入区的主要操作：用向上的箭头表示发送，长按和读屏保留发送／追加的完整含义。
/// 本地状态只负责即时反馈与点击防重，真正的提交权限和未知结果仍由工作台管理。
class ComposerSendButton extends StatefulWidget {
  const ComposerSendButton({
    super.key,
    required this.enabled,
    required this.appending,
    required this.uploading,
    required this.onSend,
  });

  final bool enabled;
  final bool appending;
  final bool uploading;
  final Future<void> Function() onSend;

  @override
  State<ComposerSendButton> createState() => _ComposerSendButtonState();
}

class _ComposerSendButtonState extends State<ComposerSendButton>
    with SingleTickerProviderStateMixin {
  // 快速回执也保留一次完整的起飞与进度反馈；网络请求不等待这段视觉停留。
  static const _minimumFeedback = Duration(milliseconds: 600);
  late final _launch = AnimationController(
    vsync: this,
    duration: RemoteMotion.structural,
    value: 1,
  );
  late final _rebound = TweenSequence<double>([
    TweenSequenceItem(
      tween: Tween(
        begin: .94,
        end: 1.04,
      ).chain(CurveTween(curve: Curves.easeOutCubic)),
      weight: 60,
    ),
    TweenSequenceItem(
      tween: Tween(
        begin: 1.04,
        end: 1.0,
      ).chain(CurveTween(curve: Curves.easeInOut)),
      weight: 40,
    ),
  ]).animate(_launch);
  Timer? _feedbackTimer;
  bool _submitting = false;
  bool _requestFinished = false;
  bool _minimumElapsed = false;
  bool _appending = false;

  Future<void> _send() async {
    if (_submitting || !widget.enabled) return;
    setState(() {
      _submitting = true;
      _requestFinished = false;
      _minimumElapsed = false;
      // 回执可能立刻把会话变成执行中，当前这次操作的名称不能随之从发送跳成追加。
      _appending = widget.appending;
    });
    if (MediaQuery.disableAnimationsOf(context)) {
      _launch.value = 1;
    } else {
      _launch.forward(from: 0);
    }
    unawaited(HapticFeedback.lightImpact());
    _feedbackTimer = Timer(_minimumFeedback, () {
      _minimumElapsed = true;
      _finishFeedback();
    });
    try {
      // 先调用真实发送；最低展示时长只锁住按钮，不推迟网络、消息回显或错误提示。
      await widget.onSend();
    } finally {
      _requestFinished = true;
      _finishFeedback();
    }
  }

  void _finishFeedback() {
    if (mounted && _requestFinished && _minimumElapsed) {
      setState(() => _submitting = false);
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // 用户在提交期间打开系统减少动画时，立即停在静态进度状态。
    if (MediaQuery.disableAnimationsOf(context)) _launch.value = 1;
  }

  @override
  void dispose() {
    _feedbackTimer?.cancel();
    _launch.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final reduce = MediaQuery.disableAnimationsOf(context);
    final busy = _submitting || widget.uploading;
    final enabled = widget.enabled && !busy;
    final label = busy
        ? widget.uploading
              ? '上传附件中'
              : '${_appending ? '追加' : '发送'}中'
        : widget.appending
        ? '追加指令'
        : '发送消息';

    return Tooltip(
      message: label,
      excludeFromSemantics: true,
      child: Semantics(
        label: label,
        liveRegion: busy,
        child: AnimatedBuilder(
          animation: _launch,
          builder: (context, _) {
            final progress = _launch.value;
            final scale = reduce
                ? 1.0
                : _submitting
                ? _rebound.value
                : 1.0;
            return Transform.scale(
              scale: scale,
              transformHitTests: false,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  boxShadow: [
                    if (_submitting && !reduce && progress < 1)
                      BoxShadow(
                        color: colors.primary.withValues(
                          alpha: .3 * (1 - progress),
                        ),
                        blurRadius: 12,
                        spreadRadius: 4 * progress,
                      ),
                  ],
                ),
                child: FilledButton(
                  onPressed: enabled ? _send : null,
                  style:
                      FilledButton.styleFrom(
                        // 状态切换只改变绘制，不改变按钮与输入框的布局，也不缩小 48dp 点击区。
                        fixedSize: const Size.square(40),
                        minimumSize: const Size.square(40),
                        tapTargetSize: MaterialTapTargetSize.padded,
                        padding: EdgeInsets.zero,
                        shape: const CircleBorder(),
                        disabledBackgroundColor: busy
                            ? RemoteTheme.action
                            : RemoteTheme.action.withValues(alpha: .72),
                        disabledForegroundColor: Colors.white,
                        disabledIconColor: Colors.white,
                      ).copyWith(
                        // 直接使用原生按钮状态处理触摸与键盘按压；起飞后的整颗按钮回弹独立绘制。
                        foregroundBuilder: (context, states, child) =>
                            AnimatedScale(
                              scale:
                                  !reduce &&
                                      states.contains(WidgetState.pressed)
                                  ? .94
                                  : 1,
                              duration: RemoteMotion.duration(
                                context,
                                RemoteMotion.press,
                              ),
                              curve: Curves.easeOutCubic,
                              child: child,
                            ),
                      ),
                  child: ExcludeSemantics(
                    child: SizedBox.square(
                      dimension: 24,
                      child: ClipRect(
                        child: Stack(
                          alignment: Alignment.center,
                          children: [
                            if (!busy || progress < 1)
                              Opacity(
                                opacity: busy ? 1 - progress : 1,
                                child: Transform.translate(
                                  offset: Offset(
                                    0,
                                    busy
                                        ? -32 *
                                              Curves.easeInCubic.transform(
                                                progress,
                                              )
                                        : 0,
                                  ),
                                  child: const Icon(
                                    Icons.arrow_upward_rounded,
                                    key: ValueKey('composer-send-arrow'),
                                    size: 24,
                                  ),
                                ),
                              ),
                            if (busy && progress > .5)
                              Opacity(
                                opacity: ((progress - .5) * 2).clamp(0, 1),
                                child: SizedBox.square(
                                  dimension: 20,
                                  child: CircularProgressIndicator(
                                    key: const ValueKey(
                                      'composer-send-progress',
                                    ),
                                    // 减少动画时保留清晰的静态进度环，仍通过读屏提示当前状态。
                                    value: reduce ? .75 : null,
                                    strokeWidth: 2.4,
                                    color: Colors.white,
                                    // 保留完整浅色轨道，旋转弧刚出现时也不会只剩一个难辨认的小点。
                                    backgroundColor: Colors.white.withValues(
                                      alpha: .2,
                                    ),
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}
