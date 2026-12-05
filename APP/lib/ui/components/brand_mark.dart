import 'package:flutter/material.dart';

/// 登录和空会话共用品牌标识，与网页资源由同一母版导出。
/// 深浅色模式均保留用户选定的冰川蓝浅底与玻璃连接环，不额外叠加主题着色。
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
