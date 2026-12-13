import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:codex_remote/main.dart';
import 'package:codex_remote/workbench.dart';
import 'package:codex_remote/thread_activity.dart';
import 'package:codex_remote/ui/motion/remote_motion.dart';
import 'package:codex_remote/ui/components/selection_controls.dart';

/// 使用实际工作台与页面验证分区布局，避免只检查控件颜色而遗漏交互回归。
void main() {
  Future<Workbench> mount(
    WidgetTester tester, {
    Workbench Function(SharedPreferences)? create,
  }) async {
    SharedPreferences.setMockInitialValues({});
    final w = (create ?? Workbench.new)(await SharedPreferences.getInstance())
      ..ready = true
      ..streamConnected = true
      ..status = {'connected': true}
      ..sessionOptions = {
        'models': [
          {
            'id': 'provider/long-model-id',
            'name': '常用模型',
            'efforts': [
              {'reasoningEffort': 'high'},
            ],
          },
        ],
      }
      ..selected = {
        'id': 'chat',
        'title': '一个很长的中文会话标题用于检查窄屏布局',
        'managed': true,
        'controlTarget': 'shared',
        'capabilities': {'send': true, 'interrupt': true},
        'settings': {
          'model': 'provider/long-model-id',
          'effort': 'high',
          'approvalsReviewer': 'user',
        },
      }
      ..turns = [
        for (var i = 0; i < 24; i++)
          {
            'id': 'turn-$i',
            'items': [
              {
                'id': 'reply-$i',
                'type': 'agentMessage',
                'text': '第 $i 段回复。\n\n这里是可阅读的历史内容，用于验证滚动锚点。',
              },
            ],
          },
      ];
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(RemoteApp(workbench: w));
    await tester.pumpAndSettle();
    return w;
  }

  testWidgets('顶部更多入口可刷新和新建，返回不修改当前会话', (tester) async {
    final w = await mount(tester);
    // 顶部只显示标题与项目，刷新、新建移入更多菜单。
    expect(find.text('常用模型'), findsNothing);
    expect(find.textContaining('常用模型 · 高 · 请求批准'), findsOneWidget);
    await tester.tap(find.byTooltip('更多操作'));
    await tester.pumpAndSettle();
    expect(find.text('刷新会话'), findsOneWidget);
    expect(find.textContaining('provider/long-model-id'), findsNothing);
    await tester.tap(find.text('新建会话'));
    await tester.pumpAndSettle();
    expect(find.text('开始会话'), findsOneWidget);
    await tester.tap(find.byTooltip('返回'));
    await tester.pumpAndSettle();
    expect(w.selected?['id'], 'chat');
    expect(w.selected?['settings']['model'], 'provider/long-model-id');
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('顶栏新建继承当前项目，目录匹配优先于侧栏筛选', (tester) async {
    final w = await mount(tester);
    w.projects = [
      {'id': 'current', 'name': '当前项目', 'path': r'D:\repo'},
      {'id': 'filter', 'name': '侧栏项目', 'path': r'D:\another'},
    ];
    w.projectId = 'filter';
    for (final thread in [
      {...w.selected!, 'projectId': 'current', 'cwd': r'D:\unmatched'},
      {...w.selected!, 'projectId': null, 'cwd': r'd:\repo'},
      {...w.selected!, 'projectId': null, 'cwd': r'D:\unmatched'},
    ]) {
      w.selected = thread;
      w.emit();
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('更多操作'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('新建会话'));
      await tester.pumpAndSettle();
      final field = tester.widget<SelectionSummary>(
        find.byWidgetPredicate(
          (widget) =>
              widget is SelectionSummary &&
              widget.icon == Icons.folder_outlined,
        ),
      );
      expect(
        field.title,
        thread['cwd'] == r'D:\unmatched' && thread['projectId'] == null
            ? '无项目'
            : '当前项目',
      );
      await tester.tap(find.byTooltip('返回'));
      await tester.pumpAndSettle();
      expect(w.projectId, 'filter');
    }
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('消息视口在顶栏和输入框之间，上翻后新回复不抢走阅读位置', (tester) async {
    final w = await mount(tester);
    final timeline = find.byKey(const ValueKey('chat-timeline'));
    expect(
      tester.getTopLeft(timeline).dy,
      greaterThanOrEqualTo(
        tester.getBottomLeft(find.byKey(const ValueKey('workspace-title'))).dy,
      ),
    );
    expect(
      tester.getBottomLeft(timeline).dy,
      lessThanOrEqualTo(tester.getTopLeft(find.byType(TextField).last).dy),
    );
    final scrollable = tester.state<ScrollableState>(
      find.descendant(of: timeline, matching: find.byType(Scrollable)).first,
    );
    expect(scrollable.position.extentAfter, lessThan(1));
    await tester.drag(timeline, const Offset(0, 550));
    await tester.pumpAndSettle();
    final before = scrollable.position.pixels;
    w.turns = [
      ...w.turns,
      {
        'id': 'new',
        'items': [
          {
            'id': 'new-text',
            'type': 'agentMessage',
            'text': '新收到的流式回复，不应该抢走历史阅读位置。',
          },
        ],
      },
    ];
    w.emit();
    await tester.pumpAndSettle();
    expect(scrollable.position.pixels, closeTo(before, 1));
    expect(find.byTooltip('回到最新消息'), findsOneWidget);
    // 减少动画模式也必须能回到底部，不能向 animateTo 传入零时长。
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('回到最新消息'));
    await tester.pumpAndSettle();
    expect(scrollable.position.extentAfter, lessThan(1));
    expect(find.byTooltip('回到最新消息'), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('手指小步拖动可以离开底部，不被布局同步拉回', (tester) async {
    await mount(tester);
    final timeline = find.byKey(const ValueKey('chat-timeline'));
    final position = tester
        .state<ScrollableState>(
          find
              .descendant(of: timeline, matching: find.byType(Scrollable))
              .first,
        )
        .position;
    final before = position.pixels;
    // 模拟真实手指逐帧移动，避免一次大位移直接跨过 120dp 阈值而漏掉抢滚动问题。
    final gesture = await tester.startGesture(tester.getCenter(timeline));
    for (var i = 0; i < 35; i++) {
      await gesture.moveBy(const Offset(0, 8));
      await tester.pump(const Duration(milliseconds: 32));
    }
    await gesture.up();
    await tester.pumpAndSettle();
    expect(position.pixels, lessThan(before - 200));
    expect(find.byTooltip('回到最新消息'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('阅读历史时新完成结果保持未读，回到最新并展示后才清除', (tester) async {
    final w = await mount(tester);
    final read = ThreadReadStore(w.prefs);
    final timeline = find.byKey(const ValueKey('chat-timeline'));
    await tester.drag(timeline, const Offset(0, 420));
    await tester.pumpAndSettle();
    expect(find.byTooltip('回到最新消息'), findsOneWidget);
    read.observe(w.address, 'chat', 'new-completion', event: true);
    w.turns = [
      ...w.turns,
      {
        'id': 'new-completion',
        'status': 'completed',
        'items': [
          {'id': 'new-reply', 'type': 'agentMessage', 'text': '这是刚完成的新回复。'},
        ],
      },
    ];
    w.emit();
    await tester.pumpAndSettle();
    expect(w.unread({'id': 'chat'}), isTrue);
    await tester.tap(find.byTooltip('回到最新消息'));
    await tester.pumpAndSettle();
    expect(w.unread({'id': 'chat'}), isFalse);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('新增回复只入场一次，文字增量不重播，入场完成才清除未读', (tester) async {
    final w = await mount(tester);
    final read = ThreadReadStore(w.prefs);
    read.observe(w.address, 'chat', 'animated-completion', event: true);
    w.turns = [
      ...w.turns,
      {
        'id': 'animated-completion',
        'status': 'completed',
        'items': [
          {'id': 'animated-reply', 'type': 'agentMessage', 'text': '新回复'},
        ],
      },
    ];
    w.emit();
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 70));
    final entrance = find.byWidgetPredicate(
      (widget) =>
          widget is RemoteEntrance && widget.identity == 'animated-reply',
    );
    final fade = find
        .descendant(of: entrance, matching: find.byType(FadeTransition))
        .first;
    double opacity() => tester.widget<FadeTransition>(fade).opacity.value;
    expect(opacity(), inExclusiveRange(0, 1));
    expect(w.unread({'id': 'chat'}), isTrue);
    final before = opacity();
    // 同一消息追加文本时保持当前动画进度，不能每个 SSE 增量都从透明开始。
    (w.turns.last['items'] as List).first['text'] = '新回复，继续输出中的文字。';
    w.emit();
    await tester.pump();
    expect(opacity(), closeTo(before, .001));
    await tester.pumpAndSettle();
    expect(opacity(), 1);
    expect(w.unread({'id': 'chat'}), isFalse);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('慢拖过程中收到更新不抢手势，历史可连续向两个方向滚动', (tester) async {
    final w = await mount(tester);
    final timeline = find.byKey(const ValueKey('chat-timeline'));
    final position = tester
        .state<ScrollableState>(
          find
              .descendant(of: timeline, matching: find.byType(Scrollable))
              .first,
        )
        .position;
    final before = position.pixels;
    final gesture = await tester.startGesture(tester.getCenter(timeline));
    for (var i = 0; i < 35; i++) {
      await gesture.moveBy(const Offset(0, 8));
      // SSE 状态或流式正文会引发重建；每次手指移动之间都覆盖一次通知。
      w.emit();
      await tester.pump(const Duration(milliseconds: 32));
    }
    await gesture.up();
    await tester.pumpAndSettle();
    expect(position.pixels, lessThan(before - 200));
    final readingOlder = position.pixels;
    final reverseGesture = await tester.startGesture(
      tester.getCenter(timeline),
    );
    for (var i = 0; i < 20; i++) {
      await reverseGesture.moveBy(const Offset(0, -8));
      w.emit();
      await tester.pump(const Duration(milliseconds: 32));
    }
    await reverseGesture.up();
    await tester.pumpAndSettle();
    expect(position.pixels, greaterThan(readingOlder + 100));
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('执行中不支持追加时不作错误承诺，短屏键盘下停止仍可达', (tester) async {
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    final w = await mount(tester);
    w.selected = {...w.selected!, 'activeTurnId': 'active'};
    w.setDraft('保留的草稿');
    w.emit();
    await tester.pumpAndSettle();
    expect(find.text('请等待任务完成'), findsOneWidget);
    expect(find.text('可以继续追加指令'), findsNothing);
    expect(w.canSend, isFalse);
    tester.view.physicalSize = const Size(360, 640);
    tester.view.viewInsets = const FakeViewPadding(bottom: 320);
    addTearDown(tester.view.resetViewInsets);
    await tester.pumpAndSettle();
    expect(find.byTooltip('停止任务').hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
    expect(w.draft, '保留的草稿');
    await tester.pumpWidget(const SizedBox.shrink());
  });

  for (final appending in [false, true]) {
    testWidgets('${appending ? '追加' : '发送'}点击后明确显示处理中，等待期间禁止重复提交', (
      tester,
    ) async {
      final w = await mount(
        tester,
        create: _SendingWorkbench.new,
      ) as _SendingWorkbench;
      if (appending) {
        w.selected = {
          ...w.selected!,
          'activeTurnId': 'active',
          'capabilities': {'send': true, 'steer': true, 'interrupt': true},
        };
      }
      w.setDraft('测试按钮反馈');
      // 追加状态条本身持续律动，本测试只等待按钮的有限入场动画结束。
      await tester.pump(const Duration(milliseconds: 400));
      final label = appending ? '追加' : '发送';
      final arrow = find.byKey(const ValueKey('composer-send-arrow'));
      final before = tester.getCenter(arrow);
      await tester.tap(find.byTooltip(appending ? '追加指令' : '发送消息'));
      await tester.pump();
      expect(w.sendCalls, 1);
      expect(find.byTooltip('$label中'), findsOneWidget);
      await tester.pump(const Duration(milliseconds: 150));
      expect(tester.getCenter(arrow).dy, lessThan(before.dy - 2));
      expect(tester.getSize(find.byTooltip('$label中')), const Size(48, 48));
      // 起飞完成后才展示进度环；请求未完成时应持续可见，不能只闪过一帧。
      await tester.pump(const Duration(milliseconds: 150));
      final button = find.descendant(
        of: find.byTooltip('$label中'),
        matching: find.byType(FilledButton),
      );
      expect(
        find.descendant(
          of: button,
          matching: find.byType(CircularProgressIndicator),
        ),
        findsOneWidget,
      );
      expect(tester.widget<FilledButton>(button).onPressed, isNull);
      await tester.tapAt(tester.getCenter(button));
      await tester.pump(const Duration(seconds: 1));
      expect(w.sendCalls, 1);
      expect(find.byTooltip('$label中'), findsOneWidget);
      w.finishSend.complete();
      await tester.pump(const Duration(milliseconds: 400));
      // 回执让消息重新进入可见区，推进一帧以完成入场动画的零延时初始化。
      await tester.pump(const Duration(milliseconds: 16));
      expect(find.byTooltip('$label中'), findsNothing);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets('快速回执也保留可感知的点击反馈，不延迟实际发送', (tester) async {
    final w =
        await mount(tester, create: _SendingWorkbench.new) as _SendingWorkbench;
    w.finishSend.complete();
    w.setDraft('立即返回的请求');
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('发送消息'));
    await tester.pump();
    expect(w.sendCalls, 1);
    expect(w.draft, isEmpty);
    expect(find.byTooltip('发送中'), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.byTooltip('发送中'), findsOneWidget);
    await tester.pumpAndSettle();
    expect(find.byTooltip('发送中'), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('减少动画时静态提示提交状态，保留读屏语义和原生禁用状态', (tester) async {
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    final semantics = tester.ensureSemantics();
    // 句柄必须在测试体返回前释放；addTearDown 晚于框架对读屏句柄的泄漏检查。
    final w =
        await mount(tester, create: _SendingWorkbench.new) as _SendingWorkbench;
    w.setDraft('减少动画仍可发送');
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('发送消息'));
    await tester.pump();
    final progress = tester.widget<CircularProgressIndicator>(
      find.byKey(const ValueKey('composer-send-progress')),
    );
    expect(progress.value, isNotNull);
    expect(find.byKey(const ValueKey('composer-send-arrow')), findsNothing);
    expect(
      tester.getSemantics(find.byType(Scaffold)).toStringDeep(),
      contains('发送中'),
    );
    // 静态反馈不会持续请求动画帧，主机慢回执时依然能稳定读取界面。
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    expect(w.sendCalls, 1);
    w.finishSend.complete();
    await tester.pumpAndSettle();
    expect(find.byTooltip('发送消息'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    semantics.dispose();
  });

  testWidgets('切换会话立即移除旧发送反馈，旧回执不会改动新会话按钮和草稿', (tester) async {
    final w =
        await mount(tester, create: _SendingWorkbench.new) as _SendingWorkbench;
    w.setDraft('旧会话消息');
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('发送消息'));
    await tester.pump();
    w.selected = {...w.selected!, 'id': 'other'};
    w.setDraft('新会话草稿');
    await tester.pumpAndSettle();
    final button = find.descendant(
      of: find.byTooltip('发送消息'),
      matching: find.byType(FilledButton),
    );
    expect(tester.widget<FilledButton>(button).onPressed, isNotNull);
    expect(find.byTooltip('发送中'), findsNothing);
    w.finishSend.complete();
    await tester.pumpAndSettle();
    expect(w.draft, '新会话草稿');
    expect(tester.widget<FilledButton>(button).onPressed, isNotNull);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('顶部刷新仅读取会话，加载时禁用重复点击，底部设置入口保留', (tester) async {
    final w = await mount(
      tester,
      create: _RefreshingWorkbench.new,
    ) as _RefreshingWorkbench;
    w.setDraft('刷新时保留的草稿');
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('更多操作'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('刷新会话'));
    await tester.pump();
    expect(w.readCalls, 1);
    expect(w.loadingDetail, isTrue);
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('更多操作'));
    await tester.pumpAndSettle();
    expect(
      tester.widget<ListTile>(find.widgetWithText(ListTile, '刷新会话')).enabled,
      isFalse,
    );
    await tester.tap(find.text('刷新会话'));
    await tester.pump();
    expect(w.readCalls, 1);
    w.finishRefresh.complete();
    await tester.pumpAndSettle();
    expect(
      tester.widget<ListTile>(find.widgetWithText(ListTile, '刷新会话')).enabled,
      isTrue,
    );
    Navigator.pop(tester.element(find.text('刷新会话')));
    await tester.pumpAndSettle();
    expect(w.draft, '刷新时保留的草稿');
    expect(w.selected?['settings']['model'], 'provider/long-model-id');
    await tester.tap(find.byTooltip('会话设置'));
    await tester.pumpAndSettle();
    expect(find.text('会话设置'), findsOneWidget);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('全宽键盘逐帧顶起消息时仍跟随末条，阅读历史时保持原位', (tester) async {
    final w = await mount(tester);
    w.setDraft('键盘检查草稿');
    await tester.pumpAndSettle();
    final timeline = find.byKey(const ValueKey('chat-timeline'));
    final position = tester
        .state<ScrollableState>(
          find
              .descendant(of: timeline, matching: find.byType(Scrollable))
              .first,
        )
        .position;
    // 键盘动画主要改变 Scaffold 的内部约束，不应依赖外部工作台发出通知。
    await tester.showKeyboard(find.byType(TextField).last);
    addTearDown(tester.view.resetViewInsets);
    for (final inset in [80.0, 160.0, 240.0, 320.0]) {
      tester.view.viewInsets = FakeViewPadding(bottom: inset);
      await tester.pump(const Duration(milliseconds: 40));
    }
    await tester.pumpAndSettle();
    expect(position.extentAfter, lessThan(1));
    expect(find.byTooltip('回到最新消息'), findsNothing);
    await tester.drag(timeline, const Offset(0, 500));
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<EditableText>(find.byType(EditableText).last)
          .focusNode
          .hasFocus,
      isFalse,
    );
    expect(w.draft, '键盘检查草稿');
    final before = position.pixels;
    tester.view.viewInsets = const FakeViewPadding(bottom: 220);
    await tester.pumpAndSettle();
    expect(position.pixels, closeTo(before, 1));
    expect(find.byTooltip('回到最新消息'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('当前会话插入更早消息后保持原消息的阅读锚点', (tester) async {
    final w = await mount(
      tester,
      create: _DelayedHistoryWorkbench.new,
    ) as _DelayedHistoryWorkbench;
    w.turnCursor = 'older';
    w.olderTurns = [
      for (var i = 0; i < 4; i++)
        {
          'id': 'older-$i',
          'items': [
            {
              'id': 'older-reply-$i',
              'type': 'agentMessage',
              'text': '更早的测试消息 $i',
            },
          ],
        },
    ];
    w.emit();
    await tester.pumpAndSettle();
    final timeline = find.byKey(const ValueKey('chat-timeline'));
    final position = tester
        .state<ScrollableState>(
          find
              .descendant(of: timeline, matching: find.byType(Scrollable))
              .first,
        )
        .position;
    await tester.drag(timeline, const Offset(0, 300));
    await tester.pumpAndSettle();
    position.jumpTo(0);
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('加载更早的消息'));
    await tester.pumpAndSettle();
    expect(find.text('加载更早的消息').hitTestable(), findsOneWidget);
    final anchor = find.byKey(const ValueKey('chat_reply-0'));
    final beforeY = tester.getTopLeft(anchor).dy;
    await tester.tap(find.text('加载更早的消息'));
    await tester.pump();
    w.finishHistory.complete();
    await tester.pumpAndSettle();
    expect(position.pixels, greaterThan(0));
    expect(tester.getTopLeft(anchor).dy, closeTo(beforeY, 1));
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('旧会话分页完成后不能改变新会话的历史阅读位置', (tester) async {
    final w = await mount(
      tester,
      create: _DelayedHistoryWorkbench.new,
    ) as _DelayedHistoryWorkbench;
    w.turnCursor = 'older';
    w.emit();
    await tester.pumpAndSettle();
    final timeline = find.byKey(const ValueKey('chat-timeline'));
    final position = tester
        .state<ScrollableState>(
          find
              .descendant(of: timeline, matching: find.byType(Scrollable))
              .first,
        )
        .position;
    // 先通过真实手势退出自动跟随，再定位分页入口。
    await tester.drag(timeline, const Offset(0, 300));
    await tester.pumpAndSettle();
    position.jumpTo(0);
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('加载更早的消息'));
    await tester.pumpAndSettle();
    expect(find.text('加载更早的消息').hitTestable(), findsOneWidget);
    await tester.tap(find.text('加载更早的消息'));
    await tester.pump();
    expect(w.loadingOlder, isTrue);
    // 模拟用户在请求等待期间切到另一个会话，然后上翻阅读。
    w.selected = {...w.selected!, 'id': 'another-chat'};
    w.turnCursor = null;
    w.emit();
    await tester.pumpAndSettle();
    await tester.drag(timeline, const Offset(0, 500));
    await tester.pumpAndSettle();
    final before = position.pixels;
    expect(before, greaterThan(0));
    w.finishHistory.complete();
    await tester.pumpAndSettle();
    expect(position.pixels, closeTo(before, 1));
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}

/// 只延迟分页结束时机，复现切换会话时旧界面回调晚到的场景，不发真实请求。
class _DelayedHistoryWorkbench extends Workbench {
  _DelayedHistoryWorkbench(super.prefs);
  final finishHistory = Completer<void>();
  List<Map<String, dynamic>> olderTurns = [];

  @override
  Future<void> older() async {
    final id = selected?['id'];
    loadingOlder = true;
    emit();
    await finishHistory.future;
    if (id == selected?['id'] && olderTurns.isNotEmpty) {
      turns = [...olderTurns, ...turns];
      turnCursor = null;
    }
    loadingOlder = false;
    emit();
  }
}

/// 顶部刷新沿用真实工作台状态字段，用延迟回执检查重复点击与草稿隔离。
class _RefreshingWorkbench extends Workbench {
  _RefreshingWorkbench(super.prefs);
  final finishRefresh = Completer<void>();
  int readCalls = 0;

  @override
  Future<void> refreshDetail() async {
    readCalls++;
    loadingDetail = true;
    emit();
    await finishRefresh.future;
    loadingDetail = false;
    emit();
  }
}

/// 只控制主机回执时机，沿用真实操作台账的禁用条件，避免把按钮反馈误测成网络行为。
class _SendingWorkbench extends Workbench {
  _SendingWorkbench(super.prefs);
  final finishSend = Completer<void>();
  int sendCalls = 0;

  @override
  Future<void> send({String? message}) async {
    if (!canSend) return;
    final id = selected!['id'];
    sendCalls++;
    operations = [
      {'id': 'send-$sendCalls', 'threadId': id, 'kind': 'send'},
    ];
    emit();
    await finishSend.future;
    operations = [];
    if (selected?['id'] == id) draft = '';
    emit();
  }
}
