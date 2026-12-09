import 'dart:async';
import 'dart:io';
import 'dart:ui' as image_ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:codex_remote/main.dart';
import 'package:codex_remote/workbench.dart';
import 'package:codex_remote/chat_questions.dart';

/// 使用实际聊天页面验证文字问题的选择回复与同轮追加消息，不连接真实任务。
class ReplyWorkbench extends Workbench {
  ReplyWorkbench(super.prefs);
  String? sent;
  final completion = Completer<void>();
  @override
  Future<void> send({String? message}) async {
    sent = message ?? draft;
    await completion.future;
  }
}

void main() {
  final boundary = GlobalKey();
  Future<void> capture(WidgetTester tester, String name) async {
    // 点击后的状态先完成绘制，避免验收图仍截到选项切换前的上一帧。
    await tester.pumpAndSettle();
    await tester.runAsync(() async {
      final image =
          await (boundary.currentContext!.findRenderObject()
                  as RenderRepaintBoundary)
              .toImage();
      final bytes = await image.toByteData(
        format: image_ui.ImageByteFormat.png,
      );
      final file = File('build/verification/$name.png');
      await file.parent.create(recursive: true);
      await file.writeAsBytes(bytes!.buffer.asUint8List());
      image.dispose();
    });
  }

  Future<ReplyWorkbench> mount(
    WidgetTester tester,
    List<Map<String, dynamic>> items, {
    String status = 'inProgress',
  }) async {
    // 只为验收图加载本机字体，应用产物仍使用原来的系统字体。
    await tester.runAsync(() async {
      for (final entry in {
        'Roboto': 'C:/Windows/Fonts/msyh.ttc',
        'MaterialIcons': 'D:/Program Files/flutter/bin/cache/artifacts/material_fonts/materialicons-regular.otf',
      }.entries) {
        final file = File(entry.value);
        if (await file.exists()) {
          await (FontLoader(entry.key)..addFont(
                Future.value(ByteData.sublistView(await file.readAsBytes())),
              ))
              .load();
        }
      }
    });
    SharedPreferences.setMockInitialValues({});
    final w = ReplyWorkbench(await SharedPreferences.getInstance())
      ..ready = true
      ..streamConnected = true
      ..status = {'connected': true}
      ..selected = {
        'id': 'thread',
        'title': '测试会话',
        'managed': true,
        'controlTarget': 'shared',
        'activeTurnId': status == 'inProgress' ? 'turn' : null,
        'capabilities': {'send': true, 'steer': true},
      }
      ..turns = [
        {
          'id': 'turn',
          'status': status,
          'itemsView': 'timeline',
          'durationMs': 67000,
          'items': items,
        },
      ];
    tester.view.physicalSize = const Size(375, 812);
    tester.view.devicePixelRatio = 1;
    // 本组验证回复流程，连续律动由 execution_status_bar_test 单独按帧验证。
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      RepaintBoundary(
        key: boundary,
        child: RemoteApp(workbench: w),
      ),
    );
    await tester.pumpAndSettle();
    return w;
  }

  testWidgets('普通文字问题可以选择并提交回复，保留原有草稿和附件', (tester) async {
    final w = await mount(tester, [
      {
        'id': 'question',
        'type': 'agentMessage',
        'phase': 'final_answer',
        'text': 'APP 中的地址以什么开头？\n\n- http://\n- https://\n- 不确定\n\nFRP 转发哪个端口？\n\n- 默认 3210\n- 其他端口\n- 不确定',
      },
    ]);
    w.setDraft('未发送的草稿');
    await tester.pumpAndSettle();
    await tester.tap(find.text('回复这些问题'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(ChoiceChip, 'http://'));
    await tester.tap(find.widgetWithText(ChoiceChip, '默认 3210'));
    await tester.ensureVisible(find.text('提交回复'));
    await capture(tester, 'chat-question-options');
    await tester.tap(find.text('提交回复'));
    await tester.pump();
    expect(w.sent, contains('http://'));
    expect(w.sent, contains('默认 3210'));
    expect(w.draft, '未发送的草稿');
    w.completion.complete();
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('同轮追加消息在用时收起时仍可见且保持消息顺序', (tester) async {
    await mount(tester, [
      {
        'id': 'first',
        'type': 'userMessage',
        'content': [
          {'type': 'text', 'text': '最初请求'},
        ],
      },
      {
        'id': 'question',
        'type': 'agentMessage',
        'phase': 'final_answer',
        'text': '请确认参数。',
      },
      {
        'id': 'reply',
        'type': 'userMessage',
        'content': [
          {'type': 'text', 'text': '我的追加回复'},
        ],
      },
      {
        'id': 'answer',
        'type': 'agentMessage',
        'phase': 'final_answer',
        'text': '按追加参数处理完成。',
      },
    ], status: 'completed');
    expect(find.text('我的追加回复'), findsOneWidget);
    expect(
      tester.getTopLeft(find.text('请确认参数。')).dy,
      lessThan(tester.getTopLeft(find.text('我的追加回复')).dy),
    );
    expect(
      tester.getTopLeft(find.text('我的追加回复')).dy,
      lessThan(tester.getTopLeft(find.text('按追加参数处理完成。')).dy),
    );
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('追加尚未由主机回显时仍展示用户消息和等待响应反馈', (tester) async {
    await mount(tester, [
      {
        'id': 'question',
        'type': 'agentMessage',
        'phase': 'final_answer',
        'text': '请确认连接协议和端口。',
      },
      {
        'id': 'local',
        'type': 'userMessage',
        'localDelivery': 'sent',
        'content': [
          {'type': 'text', 'text': 'http://，默认端口 3210'},
        ],
      },
    ]);
    expect(find.text('已追加，等待响应'), findsWidgets);
    expect(find.text('http://，默认端口 3210'), findsOneWidget);
    await capture(tester, 'chat-steer-sent');
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('执行状态条在真实聊天布局展示活动和用时', (tester) async {
    final w = await mount(tester, [
      {
        'id': 'user',
        'type': 'userMessage',
        'content': [
          {'type': 'text', 'text': '检查接口并运行测试'},
        ],
      },
      {
        'id': 'progress',
        'type': 'agentMessage',
        'phase': 'commentary',
        'text': '正在核对接口和测试用例。',
      },
      {
        'id': 'tool',
        'type': 'commandExecution',
        'title': '搜索代码',
        'status': 'inProgress',
        'detailsDeferred': true,
      },
    ]);
    w.turns.single['startedAtMs'] =
        DateTime.now().millisecondsSinceEpoch - 130000;
    w.emit();
    await tester.pumpAndSettle();
    expect(find.text('正在搜索代码'), findsOneWidget);
    await capture(tester, 'chat-execution-active');
    tester.view.physicalSize = const Size(360, 640);
    tester.view.viewInsets = const FakeViewPadding(bottom: 320);
    addTearDown(tester.view.resetViewInsets);
    await tester.pumpAndSettle();
    expect(find.text('正在搜索代码').hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  test('普通任务清单、链接和代码不变成可点击的问题', () {
    expect(chatQuestions('实施方案：\n- 修改接口\n- 运行测试'), isEmpty);
    expect(chatQuestions('选择？\n- [链接](https://example.com)\n- 其他'), isEmpty);
    expect(chatQuestions('```text\n选择？\n- 是\n- 否\n```'), isEmpty);
  });
}
