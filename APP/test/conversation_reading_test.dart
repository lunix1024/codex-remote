import 'package:codex_remote/api.dart';
import 'package:codex_remote/conversation.dart';
import 'package:codex_remote/main.dart';
import 'package:codex_remote/workbench.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 回归用例只使用合成短数据，避免把真实项目会话写入仓库。
void main() {
  final timeline = find.byKey(const ValueKey('chat-timeline'));

  Future<Workbench> mount(WidgetTester tester, List<Json> items) async {
    SharedPreferences.setMockInitialValues({});
    final w = Workbench(await SharedPreferences.getInstance())
      ..ready = true
      ..streamConnected = true
      ..status = {'connected': true}
      ..selected = {'id': 'chat', 'title': '阅读测试'}
      ..turns = [
        {
          'id': 'turn',
          'itemsView': 'timeline',
          'status': 'completed',
          'items': items,
        },
      ];
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(RemoteApp(workbench: w));
    await tester.pumpAndSettle();
    return w;
  }

  Json answer(String text) => {
    'id': 'reply',
    'type': 'agentMessage',
    'phase': 'final_answer',
    'text': text,
  };

  testWidgets('七列表格横向滚动，代码保留空格、换行和特殊字符', (tester) async {
    const code = '  if (a < b && b > 0) {\n    print(b);\n  }';
    String? copied;
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') copied = call.arguments['text'];
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );
    await mount(tester, [
      answer(
        '|设备名称|系统|分辨率|延迟|状态|编号|时间|\n'
        '|---|---|---|---|---|---|---|\n'
        '|Android Phone|Android 15|1080×2400|30 ms|在线|001|12:30|\n\n'
        '```dart\n$code\n```',
      ),
    ]);
    final table = find.byType(Table);
    expect(tester.getSize(table).width, greaterThan(350));
    final left = tester.getTopLeft(table).dx;
    await tester.timedDragFrom(
      tester.getTopLeft(table) + const Offset(230, 4),
      const Offset(-156, 0),
      const Duration(milliseconds: 360),
    );
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(table).dx, lessThan(left));
    await tester.tap(find.byTooltip('复制代码'));
    await tester.pumpAndSettle();
    expect(copied, code);
    expect(find.byTooltip('已复制'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('连续成功操作合并，非零退出码独立显示，详情仍能展开', (tester) async {
    await mount(tester, [
      for (var i = 0; i < 4; i++)
        {
          'id': 'tool-$i',
          'type': 'commandExecution',
          'status': 'completed',
          'title': '搜索代码 $i',
          'exitCode': i == 2 ? 1 : 0,
        },
      answer('检查结束'),
    ]);
    await tester.tap(find.text('1 次操作失败'));
    await tester.pumpAndSettle();
    expect(find.text('搜索代码 2'), findsOneWidget);
    expect(find.text('搜索代码 3'), findsOneWidget);
    expect(find.text('搜索代码 0'), findsNothing);
    await tester.tap(find.text('搜索代码 · 2 次'));
    await tester.pumpAndSettle();
    expect(find.byType(ToolRecord), findsNWidgets(4));
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('长回复切换会话再返回保留位置，目录跳转忽略代码里的标题', (tester) async {
    final w = await mount(tester, [
      // 列表首屏被短消息占满时，总高度会被低估；必须继续恢复到后面的超长回复。
      for (var i = 0; i < 14; i++) {...answer('短回复'), 'id': 'short-$i'},
      answer(
        '## 开头\n\n```sh\n## 注释\n```\n\n'
        '${List.filled(35, "前文").join("\n\n")}\n\n## 下一节\n\n'
        '${List.filled(35, "后文").join("\n\n")}',
      ),
    ]);
    ScrollController controller() =>
        tester.widget<ListView>(timeline).controller!;
    await tester.drag(timeline, const Offset(0, 440));
    await tester.pumpAndSettle();
    final y = controller().offset;
    for (final id in ['other', 'chat']) {
      w.selected = {'id': id, 'title': '阅读测试'};
      w.emit();
      await tester.pumpAndSettle();
      if (id == 'other') expect(controller().position.extentAfter, lessThan(1));
    }
    expect(controller().offset, closeTo(y, 1));
    expect(
      tester.getBottomLeft(timeline).dy,
      lessThan(tester.getTopLeft(find.text('回复目录')).dy),
    );
    await tester.tap(find.text('回复目录'));
    await tester.pumpAndSettle();
    expect(find.widgetWithText(ListTile, '注释'), findsNothing);
    await tester.tap(find.widgetWithText(ListTile, '下一节'));
    await tester.pumpAndSettle();
    expect(
      tester.getTopLeft(find.text('下一节')).dy,
      closeTo(tester.getTopLeft(timeline).dy + 10, 2),
    );
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
