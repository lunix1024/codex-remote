import 'package:flutter/material.dart';

import '../theme/remote_theme.dart';

/// 仅提供轻微按压缩放，不接管点击、焦点与语义，实际操作仍由子按钮处理。
/// Listener 不参与手势竞争，因此不会破坏抽屉拖动或按钮原生点击反馈。
class PressFeedback extends StatefulWidget {
  const PressFeedback({super.key, required this.child, this.enabled = true});
  final Widget child;
  final bool enabled;

  @override
  State<PressFeedback> createState() => _PressFeedbackState();
}

class _PressFeedbackState extends State<PressFeedback> {
  bool _pressed = false;
  void _set(bool value) {
    if (_pressed != value) setState(() => _pressed = value);
  }

  @override
  Widget build(BuildContext context) => Listener(
    onPointerDown: (_) => _set(widget.enabled),
    onPointerUp: (_) => _set(false),
    onPointerCancel: (_) => _set(false),
    child: AnimatedScale(
      scale:
          _pressed && widget.enabled && !MediaQuery.disableAnimationsOf(context)
          ? .98
          : 1,
      duration: RemoteTheme.motion(context, RemoteTheme.press),
      curve: Curves.easeOutCubic,
      child: widget.child,
    ),
  );
}
