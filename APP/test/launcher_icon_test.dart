import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('安卓图标四边裁掉 18% 再做圆形遮罩时，五档天线主体均完整', () async {
    const res = 'android/app/src/main/res';
    const crop = .18;
    final adaptive = await File('$res/drawable-v26/ic_launcher.xml')
        .readAsString();
    final layer = await File('$res/drawable/launcher_foreground.xml')
        .readAsString();
    expect(adaptive, contains('@drawable/launcher_foreground'));
    expect(layer, contains('@mipmap/ic_launcher'));
    // 读取真正生效的前景内缩比例。桌面裁切比例固定，不能跟着 XML 一起改变，
    // 否则删除安全留白时测试也会同步把裁切缩小，从而漏报错误。
    final margin = RegExp(r'android:inset="([\d.]+)%"').firstMatch(layer);
    expect(margin, isNotNull);
    final inset = double.parse(margin!.group(1)!) / 100;
    expect(inset, crop);
    final colors = await File('$res/values/brand_colors.xml').readAsString();
    final hex = RegExp(r'launcher_background">#([a-fA-F0-9]{6})<')
        .firstMatch(colors);
    final rgb = int.parse(hex!.group(1)!, radix: 16);
    final background = [rgb >> 16, (rgb >> 8) & 255, rgb & 255];

    for (final (density, side) in const [
      ('mdpi', 48),
      ('hdpi', 72),
      ('xhdpi', 96),
      ('xxhdpi', 144),
      ('xxxhdpi', 192),
    ]) {
      final file = File('$res/mipmap-$density/ic_launcher.png');
      final codec = await ui.instantiateImageCodec(await file.readAsBytes());
      final image = (await codec.getNextFrame()).image;
      codec.dispose();
      try {
        expect((image.width, image.height), (side, side));
        final data = (await image.toByteData(
          format: ui.ImageByteFormat.rawRgba,
        ))!;
        var visiblePixels = 0;
        // 背景带轻微色差。排除底色与重采样噪声后，以各主体像素离中心最远的角
        // 校验，避免低密度下仅像素中心落在圆内、信号波纹的边缘却被切掉。
        const radius = .5 - crop;
        for (var y = 0; y < side; y++) {
          for (var x = 0; x < side; x++) {
            final start = 4 * (y * side + x);
            if (data.getUint8(start + 3) < 32) continue;
            bool contrast(int c) =>
                (data.getUint8(start + c) - background[c]).abs() > 42;
            if (!contrast(0) && !contrast(1) && !contrast(2)) continue;
            visiblePixels++;
            final scale = (1 - 2 * inset) / side;
            final dx = ((x + .5 - side / 2).abs() + .5) * scale;
            final dy = ((y + .5 - side / 2).abs() + .5) * scale;
            if (dx * dx + dy * dy > radius * radius) {
              fail('$density 的主体像素 ($x, $y) 超出圆形图标可见区');
            }
          }
        }
        expect(visiblePixels, greaterThan(0), reason: '$density 缺少可识别的主体');
      } finally {
        image.dispose();
      }
    }
  });
}
