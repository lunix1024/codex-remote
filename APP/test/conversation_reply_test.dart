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
        'Roboto': Platform.isMacOS
            ? '/System/Library/Fonts/STHeiti Light.ttc'
            : 'C:/Windows/Fonts/msyh.ttc',
        'MaterialIcons':
            '${Platform.environment['FLUTTER_ROOT']}/bin/cache/artifacts/material_fonts/materialicons-regular.otf',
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

  // 真实的异步输入是一条带 questions 的助手消息，选项为字符串，允许省略或为 null。
  const question = {
    'id': 'question',
    'type': 'agentMessage',
    'phase': 'final_answer',
    'text': '当时输入的是哪段文字？',
    'delivery': 'async',
    'questions': [
      {'title': '当时输入的是哪段文字？', 'options': null},
    ],
  };

  testWidgets('异步提问无选项也能填写，后续进展和软键盘不遮挡提交', (tester) async {
    final w = await mount(tester, [
      question,
      {
        'id': 'progress',
        'type': 'agentMessage',
        'phase': 'commentary',
        'text': '正在继续检查。\n' * 60,
      },
    ]);
    w.setDraft('原有草稿');
    await tester.pumpAndSettle();
    expect(find.text('回答问题').hitTestable(), findsOneWidget);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('chat-timeline')),
        matching: find.text('回答问题'),
      ),
      findsNothing,
    );
    await tester.tap(find.text('回答问题'));
    await tester.pumpAndSettle();
    expect(find.byType(ChoiceChip), findsNothing);
    expect(find.text('第 1 题'), findsNothing);
    expect(find.textContaining('已答 '), findsNothing);
    final field = find.byType(TextField).last;
    expect(tester.widget<TextField>(field).decoration?.labelText, '你的回答');
    expect(tester.widget<TextField>(field).maxLines, greaterThan(1));
    await tester.enterText(field, '123\n下一行');
    tester.view.physicalSize = const Size(360, 640);
    tester.view.viewInsets = const FakeViewPadding(bottom: 320);
    addTearDown(tester.view.resetViewInsets);
    await tester.pumpAndSettle();
    expect(w.sent, isNull);
    expect(tester.getBottomLeft(find.text('提交回复')).dy, lessThan(320));
    await tester.tap(find.text('提交回复'));
    await tester.pump();
    expect(w.sent, '123\n下一行');
    expect(w.draft, '原有草稿');
    w.completion.complete();
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('多题分组显示，键盘弹起后输入框仍标明题号，提交时按原题配对', (tester) async {
    const first = '手机上能看到「回答问题」按钮，点开后能选择答案吗？';
    const second = '请在输入框里手动填写 123，测试自由输入。';
    final w = await mount(tester, [
      {
        ...question,
        'text': '$first\n\n$second',
        'questions': [
          {
            'title': first,
            'options': ['能看到，也能选择', '有按钮，但无法选择', '只看到普通文字'],
          },
          {'title': second},
        ],
      },
    ]);
    await tester.tap(find.text('回答问题'));
    await tester.pumpAndSettle();
    final fields = find.descendant(
      of: find.byType(BottomSheet),
      matching: find.byType(TextField),
    );
    expect(find.text('已答 0/2'), findsOneWidget);
    expect(find.text('单选或自填'), findsOneWidget);
    expect(find.text('自由填写'), findsOneWidget);
    expect(
      tester.widget<TextField>(fields.first).decoration?.labelText,
      '第 1 题 · 自行填写回答',
    );
    expect(
      tester.widget<TextField>(fields.last).decoration?.labelText,
      '第 2 题 · 你的回答',
    );
    // 分隔线要在第一题自填框之后，不能把第一题的选项和自填框分开。
    final divider = find.descendant(
      of: find.byType(BottomSheet),
      matching: find.byType(Divider),
    );
    expect(
      tester.getTopLeft(find.text('第 1 题')).dy,
      lessThan(tester.getTopLeft(fields.first).dy),
    );
    expect(
      tester.getBottomLeft(fields.first).dy,
      lessThanOrEqualTo(tester.getTopLeft(divider).dy),
    );
    expect(
      tester.getBottomLeft(divider).dy,
      lessThanOrEqualTo(tester.getTopLeft(find.text('第 2 题')).dy),
    );
    await tester.tap(find.text('能看到，也能选择'));
    await tester.pumpAndSettle();
    expect(find.text('已答 1/2'), findsOneWidget);
    await tester.enterText(fields.first, '123');
    await tester.enterText(fields.last, '   ');
    await tester.pumpAndSettle();
    expect(find.text('已答 1/2'), findsOneWidget);
    expect(
      tester.widget<ChoiceChip>(find.byType(ChoiceChip).first).selected,
      isFalse,
    );
    await tester.enterText(fields.last, '456');
    await capture(tester, 'chat-async-multiple');
    expect(find.text('已答 2/2'), findsOneWidget);

    tester.view.physicalSize = const Size(360, 640);
    tester.view.viewInsets = const FakeViewPadding(bottom: 320);
    addTearDown(tester.view.resetViewInsets);
    await tester.pumpAndSettle();
    await tester.ensureVisible(fields.last);
    await tester.pumpAndSettle();
    expect(find.text('已答 2/2').hitTestable(), findsOneWidget);
    expect(find.text('提交回复').hitTestable(), findsOneWidget);
    expect(tester.getBottomLeft(find.text('提交回复')).dy, lessThan(320));
    await tester.tap(find.text('提交回复'));
    await tester.pump();
    expect(w.sent, '$first\n123\n\n$second\n456');
    w.completion.complete();
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('异步选项以结构化题目为准，选择和自由填写都要明确提交', (tester) async {
    final w = await mount(tester, [
      {
        ...question,
        'text': '能补充一下复现时的配置吗？\n- 运行环境\n- 操作系统\n- 其他信息',
        'questions': [
          {
            'title': '环境',
            'options': ['线上', '本地'],
          },
          {
            'title': '系统',
            'options': ['Windows', 'Linux'],
          },
          {'title': '补充内容'},
        ],
      },
    ]);
    expect(find.text('回答问题'), findsOneWidget);
    await tester.tap(find.text('回答问题'));
    await tester.pumpAndSettle();
    expect(find.byType(ChoiceChip), findsNWidgets(4));
    expect(find.widgetWithText(ChoiceChip, '运行环境'), findsNothing);
    expect(
      tester
          .widgetList<ChoiceChip>(find.byType(ChoiceChip))
          .any((chip) => chip.selected),
      isFalse,
    );
    await tester.tap(find.text('本地'));
    await capture(tester, 'chat-async-options');
    await tester.tap(find.text('Windows'));
    final fields = find.descendant(
      of: find.byType(BottomSheet),
      matching: find.byType(TextField),
    );
    await tester.enterText(fields.at(1), 'macOS');
    await tester.tap(find.text('提交回复'));
    await tester.pumpAndSettle();
    expect(find.text('第 3 题未答').hitTestable(), findsOneWidget);
    expect(w.sent, isNull);
    await tester.enterText(fields.last, '详情');
    await tester.tap(find.text('提交回复'));
    await tester.pump();
    expect(w.sent, '环境\n本地\n\n系统\nmacOS\n\n补充内容\n详情');
    w.completion.complete();
    await tester.pumpAndSettle();
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('离线禁用提交，重连保留填写，桌面回答后旧面板失效', (tester) async {
    final w = await mount(tester, [question]);
    await capture(tester, 'chat-async-entry');
    await tester.tap(find.text('回答问题'));
    await tester.pumpAndSettle();
    await capture(tester, 'chat-async-input');
    await tester.enterText(find.byType(TextField).last, '未提交');
    w.streamConnected = false;
    w.emit();
    await tester.pumpAndSettle();
    await tester.tap(find.text('提交回复'));
    expect(w.sent, isNull);
    w.streamConnected = true;
    w.emit();
    await tester.pumpAndSettle();
    expect(find.text('未提交'), findsOneWidget);
    final submit = tester
        .widget<FilledButton>(find.widgetWithText(FilledButton, '提交回复'))
        .onPressed!;
    w.turns.single['items'] = [
      question,
      {
        'id': 'answer',
        'type': 'userMessage',
        'content': [
          {'type': 'text', 'text': '已在桌面回复'},
        ],
      },
    ];
    // 模拟按钮已按下、下一帧尚未重绘时收到桌面回复。
    submit();
    w.emit();
    await tester.pumpAndSettle();
    expect(w.sent, isNull);
    expect(find.text('提交回复'), findsNothing);
    expect(find.text('回答问题'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  for (final change in ['同 ID 换题', '切换主机', '切换会话']) {
    testWidgets('$change后不能沿用旧面板提交', (tester) async {
      final w = await mount(tester, [question]);
      await tester.tap(find.text('回答问题'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField).last, '旧回答');
      // 特意让新目标仍含同名消息，验证表单同时核对主机、会话和题干。
      switch (change) {
        case '切换主机':
          w.address = 'https://other.example';
        case '切换会话':
          w.selected = {...w.selected!, 'id': 'other'};
        default:
          w.turns.single['items'] = [
            {
              ...question,
              'questions': [
                {'title': '新问题'},
              ],
            },
          ];
      }
      w.emit();
      await tester.pumpAndSettle();
      expect(find.textContaining('请返回查看最新消息'), findsOneWidget);
      expect(find.text('提交回复'), findsNothing);
      expect(find.text('旧回答'), findsNothing);
      expect(w.sent, isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets('普通无选项问句保留为文字', (tester) async {
    await mount(tester, [
      {
        'id': 'ordinary',
        'type': 'agentMessage',
        'phase': 'final_answer',
        'text': question['text'],
      },
    ]);
    expect(find.text('回复这些问题'), findsNothing);
    expect(find.text('回答问题'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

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
    expect(find.text('已追加'), findsOneWidget);
    expect(find.text('等待响应'), findsOneWidget);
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
