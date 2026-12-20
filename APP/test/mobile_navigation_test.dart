import 'package:codex_remote/api.dart';
import 'package:codex_remote/main.dart';
import 'package:codex_remote/ui/components/inbox.dart';
import 'package:codex_remote/workbench.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 仅替换 HTTP 取数。真实的选择、返回、筛选防抖、草稿持久化和页面路由均由应用处理。
class _MobileWorkbench extends Workbench {
  _MobileWorkbench(super.prefs) {
    ready = streamConnected = true;
    address = 'http://fixture:3210';
    status = {'connected': true};
    projects = [
      {'id': 'atlas', 'name': 'atlas-web', 'path': '/work/atlas'},
    ];
    threads = List.of(rows);
    threadCursor = 'next';
  }

  final rows = <Json>[
    {'id': 'a', 'projectId': 'atlas', 'title': '优化首页加载速度', 'status': 'active'},
    {
      'id': 'b',
      'projectId': 'atlas',
      'title': '升级项目依赖',
      'status': 'active',
      'activity': {
        'pendingRequests': [
          {'id': 'r', 'kind': 'approval'},
        ],
      },
    },
    {'id': 'c', 'title': '整理接口文档', 'status': 'completed'},
  ];

  @override
  Future<void> loadThreads({bool more = false}) async {
    threads = archived
        ? [
            {'id': 'd', 'title': '旧会话', 'status': 'notLoaded'},
          ]
        : [
            for (final row in rows)
              if ((projectId.isEmpty || projectId == row['projectId']) &&
                  row['title'].toString().contains(search))
                row,
            if (more)
              {
                'id': 'e',
                'title': '继续任务',
                'status': 'active',
                'activity': {
                  'pendingRequests': [
                    {'id': 'q', 'kind': 'input'},
                  ],
                },
              },
          ];
    threadCursor = more || archived ? null : 'next';
    loadingThreads = false;
    emit();
  }

  @override
  Future<void> refreshDetail() async {
    requests = objects(object(selected?['activity'])['pendingRequests']);
    final questionId = object(
      object(selected?['activity'])['lastTurn'],
    )['asyncQuestionId'];
    turns = [
      {
        'id': 't',
        'status': 'completed',
        'items': [
          {'id': 'msg', 'type': 'agentMessage', 'text': '已读取会话内容。'},
          if (questionId != null)
            {
              'id': questionId,
              'type': 'agentMessage',
              'delivery': 'async',
              'text': '请补充信息',
              'questions': [
                {'title': '输入了什么？', 'options': null},
              ],
            },
        ],
      },
    ];
    emit();
  }
}

void main() {
  Future<_MobileWorkbench> mount(WidgetTester tester) async {
    SharedPreferences.setMockInitialValues({});
    final w = _MobileWorkbench(await SharedPreferences.getInstance());
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    // 执行中的状态图标会持续转动。关闭动画后也应完整响应系统返回和页面切换。
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    await tester.pumpWidget(RemoteApp(workbench: w));
    await tester.pumpAndSettle();
    return w;
  }

  testWidgets('外观偏好在重启后保留，系统栏图标也跟随应用主题切换', (tester) async {
    final w = await mount(tester);
    // 自绘标题没有 AppBar。读取真实应用根部的样式，避免只验证设置页的颜色。
    SystemUiOverlayStyle bars() => tester
        .widget<AnnotatedRegion<SystemUiOverlayStyle>>(
          find.ancestor(
            of: find.byType(Navigator),
            matching: find.byType(AnnotatedRegion<SystemUiOverlayStyle>),
          ),
        )
        .value;
    expect(bars().statusBarIconBrightness, Brightness.dark);
    await tester.tap(find.text('设置'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('外观'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('深色'));
    await tester.pumpAndSettle();
    expect(bars().systemNavigationBarIconBrightness, Brightness.light);
    await tester.pumpWidget(const SizedBox.shrink());
    // 使用同一个本机偏好存储重建整个应用，不延用当前页面持有的 ThemeMode。
    await tester.pumpWidget(RemoteApp(workbench: _MobileWorkbench(w.prefs)));
    await tester.pumpAndSettle();
    expect(bars().statusBarIconBrightness, Brightness.light);
    expect(
      Theme.of(tester.element(find.byType(Inbox))).brightness,
      Brightness.dark,
    );
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('首页按状态而非执行标识筛选，分页后更新待处理数，离线时隐藏旧审批状态', (tester) async {
    final w = await mount(tester);
    expect(find.text('1+'), findsOneWidget);
    await tester.tap(find.text('待处理'));
    await tester.pumpAndSettle();
    expect(find.text('优化首页加载速度'), findsNothing);
    expect(find.text('升级项目依赖'), findsOneWidget);
    await tester.tap(find.text('加载更多会话'));
    await tester.pumpAndSettle();
    expect(find.text('2'), findsOneWidget);
    expect(find.text('继续任务'), findsOneWidget);
    w.streamConnected = false;
    w.emit();
    await tester.pumpAndSettle();
    expect(find.text('升级项目依赖'), findsNothing);
    expect(find.textContaining('实时连接断开'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('待处理包含未打开会话的异步问题，打开可填写，桌面回答后返回自动移除', (tester) async {
    final w = await mount(tester);
    w.threads.last.addAll({
      'managed': true,
      'controlTarget': 'shared',
      'capabilities': {'send': true},
      'activity': {
        'lastTurn': {'id': 't', 'status': 'completed', 'asyncQuestionId': 'q'},
      },
    });
    w.emit();
    await tester.pumpAndSettle();
    await tester.tap(find.text('待处理'));
    await tester.pumpAndSettle();
    expect(find.text('2+'), findsOneWidget);
    expect(find.text('整理接口文档'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('thread:c')));
    await tester.pumpAndSettle();
    expect(w.requests, isEmpty);
    await tester.tap(find.text('回答问题'));
    await tester.pumpAndSettle();
    expect(find.text('输入了什么？'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(w.asyncQuestion?['id'], 'q');
    // 模拟另一端已回。列表上仍是打开前的快照，应该优先使用当前详情。
    w.turns.single['items'] = [
      ...objects(w.turns.single['items']),
      {'id': 'answer', 'type': 'userMessage', 'content': []},
    ];
    w.emit();
    await tester.pumpAndSettle();
    expect(find.text('回答问题'), findsNothing);
    await tester.tap(find.byTooltip('返回会话列表'));
    await tester.pumpAndSettle();
    expect(find.text('1+'), findsOneWidget);
    expect(find.text('整理接口文档'), findsNothing);
    expect(find.text('升级项目依赖'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('手机打开对话，系统返回恢复状态标签，再次点同一条可继续阅读', (tester) async {
    await mount(tester);
    await tester.tap(find.text('已完成'));
    await tester.pumpAndSettle();
    for (var pass = 0; pass < 2; pass++) {
      await tester.tap(find.byKey(const ValueKey('thread:c')));
      await tester.pumpAndSettle();
      expect(find.text('已读取会话内容。'), findsOneWidget);
      expect(find.text('项目'), findsNothing);
      if (pass == 0) {
        await tester.binding.handlePopRoute();
      } else {
        await tester.tap(find.byTooltip('返回会话列表'));
      }
      await tester.pumpAndSettle();
      expect(find.text('整理接口文档'), findsOneWidget);
      expect(find.text('升级项目依赖'), findsNothing);
    }
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('首次进入会话弹出键盘时输入栏紧贴键盘，收起再打开位置一致', (tester) async {
    final w = await mount(tester);
    // 让列表中的会话可发送，初次打开时仍走真实的选择、取详情和焦点处理流程。
    w.threads.firstWhere((t) => t['id'] == 'c').addAll({
      'managed': true,
      'controlTarget': 'shared',
      'capabilities': {'send': true},
    });
    w.sessionOptions = {'models': []};
    addTearDown(tester.view.resetViewInsets);
    addTearDown(tester.view.resetViewPadding);
    addTearDown(tester.view.resetPadding);
    tester.view.viewPadding = const FakeViewPadding(top: 36, bottom: 24);
    tester.view.padding = tester.view.viewPadding;
    await tester.tap(find.byKey(const ValueKey('thread:c')));
    await tester.pump();
    final field = find.byType(TextField).last;
    final send = find.byTooltip('发送消息');
    final screen =
        tester.view.physicalSize.height / tester.view.devicePixelRatio;
    final rest = tester.getBottomLeft(send).dy;
    // 首次弹出时输入法可能先报告工具栏高度，面板就绪后才给出完整高度；
    // 再次弹出则可能一步到位。两种路径下输入栏都应紧跟每次上报的位置。
    for (final heights in [
      [64.0, 160.0, 320.0],
      [320.0],
    ]) {
      await tester.tap(field);
      await tester.pump();
      expect(tester.testTextInput.isVisible, isTrue);
      tester.view.padding = const FakeViewPadding(top: 36);
      for (final height in heights) {
        tester.view.viewInsets = FakeViewPadding(bottom: height);
        await tester.pump(const Duration(milliseconds: 32));
        // 测量最下面的发送行。紧凑模式留 6dp 外距、4dp 内距和 1dp 边框。
        expect(
          screen - height - tester.getBottomLeft(send).dy,
          closeTo(11, 1),
          reason: '键盘高度序列 $heights，当前高度 $height',
        );
      }
      tester.testTextInput.hide();
      tester.view.resetViewInsets();
      tester.view.padding = tester.view.viewPadding;
      await tester.pumpAndSettle();
      expect(tester.getBottomLeft(send).dy, closeTo(rest, 1));
    }
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('项目、搜索、归档和外观使用真实底部导航，返回逐级生效', (tester) async {
    final w = await mount(tester);
    await tester.tap(find.text('项目'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('atlas-web'));
    await tester.pumpAndSettle();
    expect(w.projectId, 'atlas');
    expect(find.text('整理接口文档'), findsNothing);
    await tester.tap(find.byTooltip('搜索会话'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), '依赖');
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();
    expect(find.text('升级项目依赖'), findsOneWidget);
    expect(find.text('优化首页加载速度'), findsNothing);
    await tester.tap(find.byTooltip('结束搜索'));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();
    expect(w.search, isEmpty);
    await tester.tap(find.text('设置'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('外观'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('深色'));
    await tester.pumpAndSettle();
    expect(w.prefs.getString('appearance.theme'), 'dark');
    expect(
      // 页标题与底部标签均显示“设置”，使用唯一的外观入口读取当前主题。
      Theme.of(tester.element(find.text('外观'))).brightness,
      Brightness.dark,
    );
    await tester.tap(find.text('归档会话'));
    await tester.pumpAndSettle();
    expect(find.text('旧会话'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(w.archived, isFalse);
    expect(find.text('旧会话'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  test('列表时间与详情使用同一本地日期，跨年和时钟偏差不显示负数', () {
    final now = DateTime(2026, 1, 1, 10);
    expect(
      relativeTime(now.subtract(const Duration(minutes: 3)), now),
      '3 分钟前',
    );
    expect(relativeTime(DateTime(2025, 12, 31), now), '昨天');
    expect(relativeTime(DateTime(2025, 12, 20), now), '2025/12/20');
    expect(relativeTime(now.add(const Duration(hours: 1)), now), '1/1');
  });
}
