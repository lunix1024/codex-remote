import 'package:flutter/material.dart';

import 'api.dart';
import 'attachment_actions.dart';

/// 手势始终由整个预览区接收。图片单独按比例适配，不能让横图或长截图的
/// 初始尺寸同时成为手势命中区和放大后的裁剪框。
class AttachmentImage extends StatefulWidget {
  const AttachmentImage({super.key, required this.file});
  final FilePayload file;

  @override
  State<AttachmentImage> createState() => _AttachmentImageState();
}

class _AttachmentImageState extends State<AttachmentImage> {
  final _controller = _ImageController();
  Offset _tap = Offset.zero;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final size = constraints.biggest;
      if (_controller.viewport != size) {
        _controller.viewport = size;
        // 横竖屏和桌面窗口变化时，等待图片重新布局后再校正边界。
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && !_controller.value.isIdentity()) {
            _controller.value = _controller.value.clone();
          }
        });
      }
      return SizedBox.expand(
        child: GestureDetector(
          onDoubleTapDown: (details) => _tap = details.localPosition,
          onDoubleTap: () {
            const zoom = 2.5;
            _controller.value = _controller.value.getMaxScaleOnAxis() > 1
                ? Matrix4.identity()
                : (Matrix4.identity()
                    ..translateByDouble(
                      _tap.dx * (1 - zoom),
                      _tap.dy * (1 - zoom),
                      0,
                      1,
                    )
                    ..scaleByDouble(zoom, zoom, 1, 1));
          },
          child: InteractiveViewer(
            transformationController: _controller,
            minScale: 1,
            maxScale: 6,
            child: FittedBox(
              fit: BoxFit.contain,
              child: Image.memory(
                widget.file.bytes,
                key: _controller.imageKey,
                errorBuilder: (_, _, _) => SizedBox.fromSize(
                  size: size,
                  child: const AttachmentMessage(
                    title: '图片格式无法识别',
                    message: '可下载原件后查看。',
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    },
  );
}

/// InteractiveViewer 自带的边界包含了适屏留白。统一在提交变换时校正，
/// 使捏合、拖动、鼠标滚轮、惯性滑动和双击都不能把图片移出可视区。
class _ImageController extends TransformationController {
  final imageKey = GlobalKey();
  Size viewport = Size.zero;

  @override
  set value(Matrix4 next) {
    // FittedBox 内部的布局尺寸是未缩放的原图尺寸，无需再解码一份图片。
    final natural = imageKey.currentContext?.size;
    if (natural == null || natural.isEmpty || viewport.isEmpty) {
      super.value = next;
      return;
    }
    final fit = applyBoxFit(BoxFit.contain, natural, viewport).destination;
    final scale = next.getMaxScaleOnAxis();
    double bound(double offset, double extent, double length) {
      // 矩阵以左上角为原点。短边不足一屏时居中，超出一屏才有可拖动的余量。
      final centered = extent * (1 - scale) / 2;
      final limit = (length * scale - extent).clamp(0.0, double.infinity) / 2;
      return offset.clamp(centered - limit, centered + limit);
    }

    final x = bound(next.storage[12], viewport.width, fit.width);
    final y = bound(next.storage[13], viewport.height, fit.height);
    super.value = next.clone()..setTranslationRaw(x, y, 0);
  }
}
