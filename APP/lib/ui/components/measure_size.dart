import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

/// 浮动输入区高度由实际排版决定，包含多行草稿、设置摘要和审批入口。
/// 将尺寸回报延迟到帧结束，避免在布局期间 setState；尺寸未变化时不通知。
class MeasureSize extends SingleChildRenderObjectWidget {
  const MeasureSize({super.key, required this.onChange, required super.child});
  final ValueChanged<Size> onChange;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _MeasureSize(onChange);

  @override
  void updateRenderObject(BuildContext context, RenderObject renderObject) {
    (renderObject as _MeasureSize).onChange = onChange;
  }
}

class _MeasureSize extends RenderProxyBox {
  _MeasureSize(this.onChange);
  ValueChanged<Size> onChange;
  Size? _last;

  @override
  void performLayout() {
    super.performLayout();
    if (_last == size) return;
    _last = size;
    final measured = size;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (attached && _last == measured) onChange(measured);
    });
  }
}
