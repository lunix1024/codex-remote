import 'dart:ui' as image_ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:codex_remote/workbench.dart';
import 'package:codex_remote/ui/theme/remote_theme.dart';
import 'package:codex_remote/ui/components/execution_status_bar.dart';

/// 通过真实状态条、像素绘制和原生请求面板验证动效，不修改模型任务或主机连接。
void main() {
  Future<Workbench> mount(
    WidgetTester tester, {
    bool reduced = false,
    bool compact = false,
    bool historical = false,
  }) async {
    SharedPreferences.setMockInitialValues({});
    final w = Workbench(await SharedPreferences.getInstance())
      ..ready = true
      ..streamConnected = true
      ..status = {'connected': true}
      ..selected = {
        'id': 'chat',
        'managed': true,
        'controlTarget': 'shared',
        'activeTurnId': historical ? null : 'turn',
        'capabilities': {'send': true, 'steer': true, 'approvals': true},
      }
      ..turns = [
        {
          'id': 'turn',
          'status': historical ? 'completed' : 'inProgress',
          'startedAtMs': DateTime.now().millisecondsSinceEpoch - 130000,
          'durationMs': 130000,
          'items': [
            {
              'id': 'tool',
              'type': 'commandExecution',
              'title': '搜索代码',
              'status': 'inProgress',
              'detailsDeferred': true,
            },
          ],
        },
      ];
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        FakeAccessibilityFeatures(disableAnimations: reduced);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      w.dispose();
    });
    await tester.pumpWidget(
      MaterialApp(
        theme: RemoteTheme.build(Brightness.light),
        darkTheme: RemoteTheme.build(Brightness.dark),
        home: Scaffold(
          body: ExecutionStatusBar(w: w, compact: compact),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 300));
    return w;
  }

  Future<List<int>> dots(WidgetTester tester) async {
    final finder = find.descendant(
      of: find.byType(ExecutionDots),
      matching: find.byType(RepaintBoundary),
    );
    final boundary = tester.renderObject<RenderRepaintBoundary>(finder);
    return (await tester.runAsync(() async {
      final image = await boundary.toImage();
      final data = await image.toByteData(
        format: image_ui.ImageByteFormat.rawRgba,
      );
      final pixels = data!.buffer.asUint8List().toList();
      image.dispose();
      return pixels;
    }))!;
  }

  testWidgets('真实活动名称和上游用时可见，执行波形持续改变像素', (tester) async {
    await mount(tester);
    expect(find.text('正在搜索代码'), findsOneWidget);
    expect(find.byTooltip('可以继续追加指令'), findsOneWidget);
    expect(find.text('请等待任务完成'), findsNothing);
    expect(find.textContaining(RegExp(r'^02:\d\d$')), findsOneWidget);
    final before = await dots(tester);
    await tester.pump(const Duration(milliseconds: 300));
    expect(await dots(tester), isNot(orderedEquals(before)));
  });
  testWidgets('减少动画时执行波形保持静止，切到后台停止执行动画', (tester) async {
    final w = await mount(tester, reduced: true);
    final before = await dots(tester);
    await tester.pump(const Duration(milliseconds: 600));
    expect(await dots(tester), orderedEquals(before));
    w.foreground = false;
    w.emit();
    await tester.pump();
    expect(find.text('连接中断，状态待确认'), findsOneWidget);
    expect(find.byType(ExecutionDots), findsNothing);
  });
  testWidgets('等待回答暂停律动，点击处理打开同一原生问题表单', (tester) async {
    final w = await mount(tester);
    w.requests = [
      {
        'id': 'q',
        'threadId': 'chat',
        'status': 'pending',
        'method': 'item/tool/requestUserInput',
        'params': {
          'questions': [
            {
              'id': 'protocol',
              'question': '选择协议？',
              'options': [
                {'label': 'HTTP'},
                {'label': 'HTTPS'},
              ],
            },
          ],
        },
      },
    ];
    w.emit();
    await tester.pumpAndSettle();
    expect(find.text('等待你的回答'), findsOneWidget);
    expect(find.byType(ExecutionDots), findsNothing);
    await tester.tap(find.text('处理'));
    await tester.pumpAndSettle();
    expect(find.text('选择协议？'), findsOneWidget);
    w.requests = [];
    w.emit();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.textContaining('此请求已处理'), findsOneWidget);
  });
  testWidgets('追加回显与断线状态覆盖旧的执行活动', (tester) async {
    final w = await mount(tester);
    (w.turns.single['items'] as List).add({
      'id': 'reply',
      'type': 'userMessage',
      'localDelivery': 'sent',
      'content': [],
    });
    w.emit();
    await tester.pump();
    expect(find.text('已追加，等待响应'), findsOneWidget);
    w.streamConnected = false;
    w.emit();
    await tester.pump();
    expect(find.text('连接中断，状态待确认'), findsOneWidget);
    expect(find.byType(ExecutionDots), findsNothing);
  });
  testWidgets('只有刚结束的执行显示短暂完成，历史完成会话不重播', (tester) async {
    final w = await mount(tester);
    w.selected = {...w.selected!, 'activeTurnId': null};
    w.turns.single['status'] = 'completed';
    w.emit();
    await tester.pump();
    expect(find.text('执行完成'), findsOneWidget);
    await tester.pump(const Duration(seconds: 3));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('执行完成'), findsNothing);
  });
  testWidgets('打开历史完成会话不显示过期完成反馈', (tester) async {
    await mount(tester, historical: true);
    expect(find.text('执行完成'), findsNothing);
  });

  testWidgets('新轮次尚未回传时不会沿用旧任务的活动和用时', (tester) async {
    final w = await mount(tester, reduced: true);
    w.selected = {...w.selected!, 'activeTurnId': 'new'};
    w.emit();
    await tester.pump();
    expect(find.text('正在处理'), findsOneWidget);
    expect(find.text('正在搜索代码'), findsNothing);
    expect(find.textContaining(RegExp(r'^\d\d:\d\d$')), findsNothing);
  });

  testWidgets('非阻塞问题保留执行律动和回答入口', (tester) async {
    final w = await mount(tester, reduced: true);
    w.requests = [
      {
        'id': 'async',
        'threadId': 'chat',
        'status': 'pending',
        'method': 'item/tool/requestUserInput',
        'params': {'isBlocking': false, 'questions': []},
      },
    ];
    w.emit();
    await tester.pump();
    expect(find.text('正在处理，可补充回答'), findsOneWidget);
    expect(find.byType(ExecutionDots), findsOneWidget);
    expect(find.text('处理'), findsOneWidget);
  });
  testWidgets('切换会话后旧完成计时器不会隐藏新任务', (tester) async {
    final w = await mount(tester);
    w.selected = {...w.selected!, 'activeTurnId': null};
    w.turns.single['status'] = 'completed';
    w.emit();
    await tester.pump();
    w.selected = {...w.selected!, 'id': 'other', 'activeTurnId': 'new'};
    w.turns = [
      {'id': 'new', 'status': 'inProgress', 'items': []},
    ];
    w.emit();
    await tester.pump(const Duration(seconds: 3));
    expect(find.text('正在处理'), findsOneWidget);
    expect(find.byType(ExecutionDots), findsOneWidget);
    expect(find.textContaining(RegExp(r'^\d\d:\d\d$')), findsNothing);
  });
  testWidgets('紧凑布局在大字号下保留活动与操作入口', (tester) async {
    final w = await mount(tester, reduced: true, compact: true);
    tester.view.physicalSize = const Size(320, 380);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = 1.5;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    w.requests = [
      {
        'id': 'p',
        'threadId': 'chat',
        'method': 'item/commandExecution/requestApproval',
        'status': 'pending',
        'params': {},
      },
    ];
    w.emit();
    await tester.pumpAndSettle();
    expect(find.text('等待你的确认'), findsOneWidget);
    expect(find.text('处理'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
  testWidgets('失败入口可查看已有错误，不发起额外工具请求', (tester) async {
    final w = await mount(tester, reduced: true);
    w.selected = {...w.selected!, 'activeTurnId': null};
    w.turns.single['status'] = 'failed';
    w.turns.single['error'] = {'message': '构建失败，请查看日志'};
    w.emit();
    await tester.pumpAndSettle();
    expect(find.text('执行失败'), findsOneWidget);
    await tester.tap(find.text('查看详情'));
    await tester.pumpAndSettle();
    expect(find.textContaining('构建失败'), findsOneWidget);
  });
}
