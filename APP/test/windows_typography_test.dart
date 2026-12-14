import 'package:codex_remote/conversation.dart';
import 'package:codex_remote/ui/theme/remote_theme.dart';
import 'package:codex_remote/workbench.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  // 用原问题里的词组验证最终传给 Markdown 的样式，避免局部样式绕过全局主题。
  // 测试不依赖系统安装的字体，Linux 上的 Flutter 测试也能检查回退顺序。
  for (final brightness in Brightness.values) {
    testWidgets('Windows $brightness 聊天标题、表格和正文使用相同的中文字体', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final w = Workbench(await SharedPreferences.getInstance());
      addTearDown(w.dispose);
      await tester.pumpWidget(
        MaterialApp(
          theme: RemoteTheme.build(brightness),
          home: Scaffold(
            body: Message(
              w: w,
              item: const {
                'type': 'agentMessage',
                'text':
                    '## 你的电脑配置\n\n**实际能跑多快**\n\n'
                    '| 实际配置 | 评价 |\n| --- | --- |\n| 16 GB | 足够 |\n\n'
                    '`flutter --version`',
              },
            ),
          ),
        ),
      );
      final style = tester
          .widget<MarkdownBody>(find.byType(MarkdownBody))
          .styleSheet!;
      for (final text in [
        style.p,
        style.tableBody,
        style.tableHead,
        style.h2,
        style.h4,
      ]) {
        expect(text!.fontFamily, 'Segoe UI');
        expect(text.fontFamilyFallback!.first, 'Microsoft YaHei UI');
        expect(text.letterSpacing, 0);
      }
      expect(style.p!.fontWeight, FontWeight.w400);
      expect(style.tableBody!.fontWeight, FontWeight.w400);
      for (final text in [style.h2, style.h4, style.strong, style.tableHead]) {
        expect(text!.fontWeight, FontWeight.w600);
      }
      expect(style.code!.fontFamily, 'Cascadia Mono');
      expect(style.code!.fontFamilyFallback, [
        'Consolas',
        'Microsoft YaHei UI',
        'Microsoft YaHei',
      ]);
    }, variant: TargetPlatformVariant.only(TargetPlatform.windows));
  }

  test('Android 保留原有字重和等宽字体', () {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    expect(RemoteTheme.emphasis, FontWeight.w700);
    expect(RemoteTheme.code(13).fontFamily, 'monospace');
    expect(
      RemoteTheme.build(Brightness.light).textTheme.bodyLarge!.fontFamily,
      ThemeData().textTheme.bodyLarge!.fontFamily,
    );
  });
}
