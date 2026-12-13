import 'package:flutter/material.dart';

/// 登录页与宽屏空会话使用和安卓桌面图标相同的像素天线。
/// 两种主题均保留原图的紫色背景和明黄色接收器，避免主题着色降低小尺寸下的辨识度。
/// 相邻文字已包含产品名称，因此不重复向读屏提供装饰图的名称。
class BrandMark extends StatelessWidget {
  const BrandMark({super.key, this.size = 48});

  final double size;

  @override
  Widget build(BuildContext context) => ClipRRect(
    borderRadius: BorderRadius.circular(8),
    child: Image.asset(
      'assets/brand/mark.png',
      width: size,
      height: size,
      fit: BoxFit.contain,
      excludeFromSemantics: true,
    ),
  );
}
