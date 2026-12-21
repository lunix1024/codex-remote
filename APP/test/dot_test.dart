import 'dart:async';

import 'package:codex_remote/api.dart';
import 'package:codex_remote/dot_session.dart';
import 'package:codex_remote/main.dart';
import 'package:codex_remote/ui/dot_conversation.dart';
import 'package:codex_remote/workbench.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _enabled = {
  'connected': true,
  'dot': {'enabled': true, 'available': true},
};

Json _snapshot(String reply) => {
  'kind': 'snapshot',
  'messages': [
    {'time': '09:21', 'speaker': 'You', 'text': '用户提问', 'mine': true},
    {'time': '09:23', 'speaker': '测试助手', 'text': reply, 'mine': false},
  ],
};

/// 手动驱动房间推送和租约结果，不读取任何真实账号。故意保留已取消订阅的
/// controller，可以在旧请求迟到时检查消息是否被混入新视图。
class _Host extends RemoteApi {
  _Host() : super(Uri.parse('http://example.invalid/'));
  final feeds = <StreamController<Json>>[];
  final leases = <String>[];
  final sends = <Json>[];
  bool? canSend;
  bool holdLease = false;
  Future<Json> Function()? renew;
  Future<Json> Function(Json request)? submit;

  @override
  Stream<Json> dotEvents() {
    final feed = StreamController<Json>();
    feeds.add(feed);
    if (!holdLease) grantLease();
    return feed.stream;
  }

  // 可分别观察发起连接、收到 loading 与首个实时快照之间的三个画面。
  void grantLease() {
    feeds.last.add({
      'kind': 'loading',
      'lease': 'lease-${feeds.length}',
      'canSend': ?canSend,
    });
  }

  @override
  Future<Json> json(String path, {Json? body}) async {
    if (path == '/api/dot/send') {
      sends.add(body!);
      if (submit != null) return submit!(body);
      return {'ok': true, 'status': 'echoed', 'requestId': body['requestId']};
    }
    if (path == '/api/dot/keepalive') {
      leases.add(body!['lease'] as String);
      return renew == null ? {'ok': true} : await renew!();
    }
    throw StateError('意外的请求 $path');
  }
}

class _Workspace extends Workbench {
  _Workspace(super.prefs, _Host host) {
    ready = streamConnected = true;
    api = host;
    address = host.base.toString();
    status = _enabled;
    threads = [
      {'id': 'code', 'title': '原有任务', 'status': 'completed'},
      {'id': 'review', 'title': '待审批任务', 'status': 'idle'},
    ];
  }

  // 仅隔离普通会话的网络行为。前后台焦点、路由、Dot 页面及订阅均走实际实现。
  @override
  void setForeground(bool value) {
    foreground = value;
    emit();
  }

  @override
  Future<void> refreshDetail() async => emit();
}

void main() {
  final entry = find.byTooltip('打开 Dot 对话');
  late _Host host;
  late _Workspace w;

  Future<void> mount(WidgetTester tester, {double width = 390}) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    SharedPreferences.setMockInitialValues({});
    host = _Host();
    w = _Workspace(await SharedPreferences.getInstance(), host);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = Size(width, 820);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    await tester.pumpWidget(RemoteApp(workbench: w));
    await tester.pumpAndSettle();
  }

  // 三点动效会一直等待新快照。只推进页面过渡和租约事件，不等待所有动画结束。
  Future<void> pumpSync(WidgetTester tester) async {
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 420));
    await tester.pump();
  }

  Future<void> open(WidgetTester tester) async {
    await tester.tap(entry);
    await pumpSync(tester);
    expect(find.byType(DotConversation), findsOneWidget);
    expect(host.feeds.last.hasListener, isTrue);
    host.feeds.last.add(_snapshot('模拟快照'));
    await tester.pumpAndSettle();
    expect(find.text('模拟快照'), findsOneWidget);
  }

  testWidgets('同一主机地址重新登录后，旧客户端的缓存不能进入新会话', (tester) async {
    final cache = DotSnapshotCache();
    final oldHost = _Host();
    final newHost = _Host();
    expect(newHost.base, oldHost.base);
    final prior = DotSession(oldHost, cache: cache)..setVisible(true);
    oldHost.feeds.single.add(_snapshot('上一次登录'));
    await tester.pump();
    expect(prior.messages!.last.text, '上一次登录');
    prior.dispose();

    final current = DotSession(newHost, cache: cache)..setVisible(true);
    expect(current.messages, isNull);
    await tester.pump();
    expect(current.hasLease, isTrue);
    expect(current.showingCached, isFalse);
    expect(current.messages, isNull);
    newHost.feeds.single.add(_snapshot('这一次登录'));
    await tester.pump();
    expect(current.messages!.last.text, '这一次登录');
    current.dispose();
    oldHost.close();
    newHost.close();
  });

  testWidgets('刷新期间有旧消息也不能发送，新空快照清除缓存且下次打开不回退', (tester) async {
    await mount(tester);
    host.canSend = true;
    await open(tester);
    await tester.tap(find.byTooltip('刷新 Dot 对话'));
    await pumpSync(tester);
    expect(find.text('上次对话 · 正在同步'), findsOneWidget);
    expect(find.text('模拟快照'), findsOneWidget);
    expect(w.dot!.readyToSend, isFalse);
    await w.dot!.send('缓存不能授权发送');
    expect(host.sends, isEmpty);
    host.feeds.last.add({'kind': 'snapshot', 'messages': []});
    await tester.pumpAndSettle();
    expect(find.text('暂无可见消息'), findsOneWidget);
    expect(find.text('模拟快照'), findsNothing);
    expect(w.dot!.readyToSend, isTrue);
    await tester.tap(find.byTooltip('返回会话列表'));
    await tester.pumpAndSettle();
    await tester.tap(entry);
    await pumpSync(tester);
    expect(find.text('正在同步 Dot 消息'), findsOneWidget);
    expect(find.text('模拟快照'), findsNothing);
    expect(w.dot!.showingCached, isFalse);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('首次进入区分连接主机和同步消息，读屏可感知状态，减弱动画时完全停钟', (tester) async {
    await mount(tester, width: 320);
    host.holdLease = true;
    host.canSend = true;
    tester.platformDispatcher.platformBrightnessTestValue = Brightness.dark;
    tester.platformDispatcher.textScaleFactorTestValue = 1.6;
    addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await tester.tap(entry);
    await pumpSync(tester);
    expect(find.text('正在连接主机'), findsOneWidget);
    expect(find.byType(TextField), findsNothing);
    expect(tester.binding.hasScheduledFrame, isTrue);
    host.grantLease();
    await pumpSync(tester);
    final label = find.text('正在同步 Dot 消息');
    expect(label, findsOneWidget);
    expect(
      find.ancestor(
        of: label,
        matching: find.byWidgetPredicate(
          (widget) =>
              widget is Semantics && widget.properties.liveRegion == true,
        ),
      ),
      findsOneWidget,
    );
    expect(find.byType(TextField), findsNothing);
    expect(find.textContaining('只读'), findsNothing);
    await tester.tap(find.byTooltip('刷新 Dot 对话'));
    await pumpSync(tester);
    expect(host.feeds, hasLength(1));
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    await pumpSync(tester);
    expect(tester.binding.hasScheduledFrame, isFalse);
    expect(label, findsOneWidget);
    host.feeds.single.add(_snapshot('首屏'));
    await tester.pumpAndSettle();
    expect(label, findsNothing);
    expect(find.text('首屏'), findsOneWidget);
    expect(find.byType(TextField), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('重开即显示上次对话，缓存首屏定位到末尾，读到新快照前不能发送', (tester) async {
    await mount(tester);
    host.canSend = true;
    await open(tester);
    final messages = [
      for (var i = 0; i < 32; i++)
        {'time': '09:23', 'speaker': 'dot', 'text': '消息 $i', 'mine': false},
    ];
    host.feeds.single.add({'kind': 'snapshot', 'messages': messages});
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('返回会话列表'));
    await tester.pumpAndSettle();
    host.holdLease = true;
    await tester.tap(entry);
    await pumpSync(tester);
    expect(find.text('上次对话 · 正在连接'), findsOneWidget);
    expect(find.text('消息 31').hitTestable(), findsOneWidget);
    expect(find.textContaining('只读'), findsNothing);
    expect(find.byType(TextField), findsNothing);
    expect(find.text('正在连接主机'), findsNothing);
    final anchor = find.text('消息 2');
    final position = Scrollable.of(tester.element(anchor)).position;
    position.jumpTo(120);
    await pumpSync(tester);
    final point = tester.getTopLeft(anchor);
    host.grantLease();
    await pumpSync(tester);
    expect(find.text('上次对话 · 正在同步'), findsOneWidget);
    expect(find.byType(TextField), findsNothing);
    expect(tester.getTopLeft(anchor), point);
    await tester.tap(find.byTooltip('刷新 Dot 对话'));
    await pumpSync(tester);
    expect(host.feeds, hasLength(2));
    messages.add({
      'time': '09:24',
      'speaker': 'you',
      'text': '最新消息',
      'mine': true,
    });
    host.feeds.last.add({'kind': 'snapshot', 'messages': messages});
    await tester.pumpAndSettle();
    expect(find.textContaining('上次对话'), findsNothing);
    expect(find.text('最新消息'), findsOneWidget);
    expect(find.byType(TextField), findsOneWidget);
    expect(tester.getTopLeft(anchor), point);
    expect(host.sends, isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    '极短横屏同步提示不挤动正在阅读的正文',
    (tester) async {
      await mount(tester);
      await open(tester);
      tester.view.physicalSize = const Size(620, 260);
      final snapshot = {
        'kind': 'snapshot',
        'messages': [
          for (var i = 0; i < 10; i++)
            {
              'time': '10:02',
              'speaker': 'dot',
              'text': '横屏消息 $i',
              'mine': false,
            },
        ],
      };
      host.feeds.single.add(snapshot);
      await tester.pumpAndSettle();
      final anchor = find.text('横屏消息 2');
      Scrollable.of(tester.element(anchor)).position.jumpTo(120);
      await tester.pumpAndSettle();
      final point = tester.getTopLeft(anchor);
      await tester.tap(find.byTooltip('刷新 Dot 对话'));
      await pumpSync(tester);
      expect(find.text('上次对话 · 正在同步'), findsOneWidget);
      expect(tester.getTopLeft(anchor), point);
      host.feeds.last.add(snapshot);
      await tester.pumpAndSettle();
      expect(tester.getTopLeft(anchor), point);
      await tester.pumpWidget(const SizedBox.shrink());
    },
    variant: TargetPlatformVariant({
      TargetPlatform.android,
      TargetPlatform.windows,
    }),
  );

  testWidgets('缓存同步时失焦立即隐藏正文，恢复后或失败时不得再次显示旧记录', (tester) async {
    await mount(tester);
    await open(tester);
    await tester.tap(find.byTooltip('刷新 Dot 对话'));
    await pumpSync(tester);
    expect(find.text('上次对话 · 正在同步'), findsOneWidget);
    expect(find.text('模拟快照'), findsOneWidget);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.pump();
    expect(find.text('模拟快照'), findsNothing);
    expect(find.textContaining('上次对话'), findsNothing);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await pumpSync(tester);
    expect(find.text('模拟快照'), findsNothing);
    expect(find.text('正在同步 Dot 消息'), findsOneWidget);
    host.feeds.last.add(_snapshot('刷新后的快照'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('刷新 Dot 对话'));
    await pumpSync(tester);
    host.feeds.last.add({'kind': 'error', 'message': '主机已关闭查看'});
    await tester.pumpAndSettle();
    expect(find.text('主机已关闭查看'), findsOneWidget);
    expect(find.text('刷新后的快照'), findsNothing);
    expect(find.textContaining('上次对话'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('首页不取消息，手机主动打开仅显示纯文字，快照替换，返回恢复筛选', (tester) async {
    await mount(tester);
    await tester.tap(find.text('已完成'));
    await tester.pumpAndSettle();
    expect(host.feeds, isEmpty);
    expect(find.text('待审批任务'), findsNothing);
    await open(tester);
    expect(find.byType(EditableText), findsNothing);
    expect(find.text('用户提问'), findsOneWidget);
    expect(find.text('测试助手'), findsOneWidget);
    expect(find.text('09:23'), findsOneWidget);
    expect(find.textContaining('只读'), findsOneWidget);
    host.feeds.single.add(_snapshot('新的 **原文**'));
    await tester.pumpAndSettle();
    expect(find.text('模拟快照'), findsNothing);
    expect(find.text('新的 **原文**'), findsOneWidget);
    expect(find.text('用户提问'), findsOneWidget);
    expect(w.selected, isNull);
    expect(w.prefs.getKeys(), isEmpty);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(w.dot, isNull);
    expect(host.feeds.single.hasListener, isFalse);
    expect(find.text('待审批任务'), findsNothing);
    expect(entry, findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('缺少能力、关闭开关和不可用时隐藏入口，搜索和归档不显示 Dot', (tester) async {
    await mount(tester);
    for (final flags in [
      null,
      {'enabled': false, 'available': true},
      {'enabled': true, 'available': false},
    ]) {
      w.status = {'connected': true, 'dot': ?flags};
      w.emit();
      await tester.pumpAndSettle();
      expect(entry, findsNothing);
      w.openDot();
      expect(w.dot, isNull);
    }
    w.status = {..._enabled, 'connected': false};
    w.emit();
    await tester.pumpAndSettle();
    expect(entry, findsOneWidget);
    await tester.tap(find.byTooltip('搜索会话'));
    await tester.pumpAndSettle();
    expect(entry, findsNothing);
    await tester.tap(find.byTooltip('结束搜索'));
    await tester.pumpAndSettle();
    w.archived = true;
    w.emit();
    await tester.pumpAndSettle();
    expect(entry, findsNothing);
    w.archived = false;
    w.emit();
    await tester.pumpAndSettle();
    // 即使普通桌面会话不可用，独立终端仍然可以显示主机授权的 Dot。
    await open(tester);
    w.status = {'connected': true};
    w.emit();
    await tester.pumpAndSettle();
    expect(host.feeds.single.hasListener, isFalse);
    expect(find.text('模拟快照'), findsNothing);
    expect(entry, findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('宽屏右栏只读，手动刷新断旧流，切普通会话保留编辑草稿', (tester) async {
    await mount(tester, width: 920);
    await w.select('code');
    w.setDraft('普通会话草稿');
    await tester.pumpAndSettle();
    await open(tester);
    expect(entry, findsOneWidget);
    expect(find.byType(EditableText), findsNothing);
    expect(w.selected?['id'], 'code');
    expect(w.draft, '普通会话草稿');
    await tester.tap(find.byTooltip('刷新 Dot 对话'));
    await pumpSync(tester);
    expect(host.feeds, hasLength(2));
    expect(host.feeds.first.hasListener, isFalse);
    expect(find.text('上次对话 · 正在同步'), findsOneWidget);
    expect(find.text('模拟快照'), findsOneWidget);
    expect(find.textContaining('只读'), findsNothing);
    host.feeds.first.add(_snapshot('过期消息'));
    host.feeds.last.add(_snapshot('更新后'));
    await tester.pumpAndSettle();
    expect(find.text('过期消息'), findsNothing);
    expect(find.text('更新后'), findsOneWidget);
    await tester.tap(find.text('原有任务'));
    await tester.pumpAndSettle();
    expect(host.feeds.last.hasListener, isFalse);
    expect(w.dot, isNull);
    expect(w.draft, '普通会话草稿');
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('失焦、转后台和切换主机立即清屏，回前台重新取快照，只有可见时续期', (tester) async {
    await mount(tester);
    await open(tester);
    await tester.pump(const Duration(seconds: 20));
    expect(host.leases, ['lease-1']);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    expect(host.feeds.single.hasListener, isFalse);
    expect(w.dot!.messages, isNull);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump(const Duration(seconds: 80));
    expect(host.leases, ['lease-1']);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await pumpSync(tester);
    expect(host.feeds, hasLength(2));
    expect(find.text('模拟快照'), findsNothing);
    host.feeds.last.add(_snapshot('恢复后的消息'));
    await tester.pumpAndSettle();
    expect(find.text('恢复后的消息'), findsOneWidget);
    w.changeConnection();
    await tester.pumpAndSettle();
    expect(host.feeds.last.hasListener, isFalse);
    expect(find.text('恢复后的消息'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('事件流错误和结束都只提示手动恢复，错误后不再续期', (tester) async {
    await mount(tester);
    await open(tester);
    host.feeds.single.add({'kind': 'error', 'message': '主机无法识别 Dot 视图'});
    await tester.pumpAndSettle();
    expect(find.text('主机无法识别 Dot 视图'), findsOneWidget);
    expect(find.text('模拟快照'), findsNothing);
    await tester.pump(const Duration(minutes: 1));
    expect(host.feeds, hasLength(1));
    expect(host.leases, isEmpty);
    await tester.tap(find.text('重试'));
    await pumpSync(tester);
    await host.feeds.last.close();
    await tester.pumpAndSettle();
    expect(find.textContaining('连接已结束'), findsOneWidget);
    await tester.pump(const Duration(minutes: 1));
    expect(host.feeds, hasLength(2));
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('不等高长消息首次打开跟到末尾，向上阅读时新快照保留位置', (tester) async {
    await mount(tester);
    await open(tester);
    final messages = [
      for (var i = 1; i <= 16; i++)
        {
          'time': '09:20',
          'speaker': 'dot',
          'text': '第$i条${'，长短不一的文本' * i}',
          'mine': false,
        },
      {'time': '09:22', 'speaker': 'you', 'text': '最后一条', 'mine': true},
    ];
    host.feeds.single.add({'kind': 'snapshot', 'messages': messages});
    await tester.pumpAndSettle();
    expect(find.text('最后一条').hitTestable(), findsOneWidget);
    final position = Scrollable.of(tester.element(find.text('最后一条'))).position;
    position.jumpTo(160);
    await tester.pumpAndSettle();
    messages.add({
      'time': '09:23',
      'speaker': 'dot',
      'text': '新增',
      'mine': false,
    });
    host.feeds.single.add({'kind': 'snapshot', 'messages': messages});
    await tester.pumpAndSettle();
    expect(position.pixels, 160);
    expect(find.text('新增').hitTestable(), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('宽屏被弹窗遮挡时停止，关闭弹窗重新读取，切换标签退出', (tester) async {
    await mount(tester, width: 840);
    await open(tester);
    final context = tester.element(find.byType(DotConversation));
    unawaited(
      showDialog<void>(
        context: context,
        builder: (_) => const AlertDialog(title: Text('其他页面')),
      ),
    );
    await tester.pumpAndSettle();
    expect(host.feeds.single.hasListener, isFalse);
    expect(w.dot!.messages, isNull);
    await tester.binding.handlePopRoute();
    await pumpSync(tester);
    expect(host.feeds, hasLength(2));
    expect(host.feeds.last.hasListener, isTrue);
    await tester.tap(find.text('项目'));
    await tester.pumpAndSettle();
    expect(host.feeds.last.hasListener, isFalse);
    expect(w.dot, isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('连续两次续期超时才报错，旧连接续期失败不能影响手动刷新后的新流', (tester) async {
    final host = _Host();
    final session = DotSession(host);
    final delayed = Completer<Json>();
    host.renew = () => delayed.future;
    session.setVisible(true);
    await tester.pump();
    await tester.pump(const Duration(seconds: 20));
    session.refresh();
    delayed.complete({'ok': false});
    await tester.pump();
    expect(session.error, isNull);
    host.renew = () => Completer<Json>().future;
    await tester.pump(const Duration(seconds: 20));
    await tester.pump(const Duration(seconds: 12));
    expect(session.error, isNull);
    await tester.pump(const Duration(seconds: 8));
    await tester.pump(const Duration(seconds: 12));
    expect(session.error, isNotNull);
    expect(host.leases, ['lease-1', 'lease-2', 'lease-2']);
    expect(host.feeds.last.hasListener, isFalse);
    await tester.pump(const Duration(seconds: 80));
    expect(host.feeds, hasLength(2));
    session.dispose();
    host.close();
  });

  testWidgets('仅当前租约授权并拿到首帧后允许发送，换行规范化，回显和回复只认快照', (tester) async {
    await mount(tester);
    host.canSend = true;
    final receipt = Completer<Json>();
    host.submit = (_) => receipt.future;
    await tester.tap(entry);
    await pumpSync(tester);
    final session = w.dot!;
    expect(session.readyToSend, isFalse);
    await session.send('尚未进入对话');
    expect(host.sends, isEmpty);
    host.feeds.single.add(_snapshot('模拟快照'));
    await tester.pumpAndSettle();
    expect(find.textContaining('只读'), findsNothing);
    final input = find.byType(TextField);
    await tester.enterText(input, '  第一行\r\n第二行\n第三行  ');
    await tester.pump();
    await tester.tap(find.byTooltip('发送消息'));
    await tester.pump();
    expect(session.sendState, DotSendState.sending);
    // 按钮触发和会话层分别防重，等待本人回显期间不能手动刷新丢掉租约。
    await session.send('重复点击');
    await tester.tap(find.byTooltip('刷新 Dot 对话'));
    await tester.pump();
    expect(host.feeds, hasLength(1));
    const normalized = '第一行\n第二行\n第三行';
    final request = host.sends.single;
    expect(request.keys, unorderedEquals(['lease', 'requestId', 'text']));
    expect(request['lease'], 'lease-1');
    expect(request['text'], normalized);
    expect(
      request['requestId'],
      matches(
        RegExp(
          r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$',
        ),
      ),
    );
    receipt.complete({
      'ok': true,
      'status': 'echoed',
      'requestId': request['requestId'],
    });
    await tester.pumpAndSettle();
    expect(session.sendState, DotSendState.echoed);
    expect(tester.widget<TextField>(input).controller!.text, isEmpty);
    expect(session.messages, hasLength(2));
    expect(find.text(normalized), findsNothing);
    host.feeds.single.add({
      'kind': 'snapshot',
      'messages': [
        ..._snapshot('模拟快照')['messages'] as List,
        {'text': normalized, 'speaker': 'you', 'time': '09:25', 'mine': true},
        {'text': '收到新消息', 'speaker': 'dot', 'time': '09:26', 'mine': false},
      ],
    });
    await tester.pumpAndSettle();
    expect(find.text(normalized), findsOneWidget);
    expect(find.text('收到新消息'), findsOneWidget);
    expect(w.prefs.getKeys(), isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('文本限制按 Unicode 标量计数，空消息、命令和控制字符不会发起请求', (tester) async {
    await mount(tester);
    host.canSend = true;
    await open(tester);
    final session = w.dot!;
    for (final text in [
      '',
      ' \n ',
      '  /dot',
      '\n!shell',
      '正文\t缩进',
      '正文\r换行',
      '末词 @文件名 ',
      r'末词 $技能名',
      '@',
      r'$',
      '正文\x1b[A',
      'a\u0085b',
      '😀' * 1001,
    ]) {
      expect(DotSession.validate(text), isNotNull);
      await session.send(text);
    }
    await tester.enterText(find.byType(TextField), '/不允许');
    await tester.pumpAndSettle();
    expect(find.textContaining('不能以'), findsOneWidget);
    await tester.tap(find.byTooltip('发送消息'));
    await tester.pumpAndSettle();
    expect(host.sends, isEmpty);
    expect(DotSession.validate('请联系 user@example.com'), isNull);
    expect(DotSession.validate('请看 @文件名 的内容'), isNull);
    await session.send('😀' * 1000);
    expect(host.sends, hasLength(1));
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('主机明确拒绝保留草稿，结果不确定则移除草稿，刷新后先核对才能继续', (tester) async {
    await mount(tester, width: 900);
    host.canSend = true;
    host.submit = (_) async => throw ApiException('当前无法发送。', 409);
    await open(tester);
    final input = find.byType(TextField);
    await tester.enterText(input, '保留我');
    await tester.pump();
    await tester.tap(find.byTooltip('发送消息'));
    await tester.pumpAndSettle();
    expect(find.textContaining('当前无法发送'), findsOneWidget);
    expect(tester.widget<TextField>(input).controller!.text, '保留我');
    host.submit = (request) async => {
      'ok': true,
      'requestId': request['requestId'],
      'status': 'unknown',
    };
    await tester.tap(find.byTooltip('发送消息'));
    await tester.pumpAndSettle();
    expect(host.sends, hasLength(2));
    expect(host.sends.first['requestId'], isNot(host.sends.last['requestId']));
    expect(find.textContaining('请先核对'), findsOneWidget);
    expect(input, findsNothing);
    await w.dot!.send('保留我');
    await tester.tap(find.byTooltip('刷新 Dot 对话'));
    await pumpSync(tester);
    expect(find.text('上次对话 · 正在同步'), findsOneWidget);
    await tester.tap(find.text('已核对'));
    await pumpSync(tester);
    expect(w.dot!.sendState, DotSendState.unknown);
    host.feeds.last.add(_snapshot('刷新后'));
    await tester.pumpAndSettle();
    expect(input, findsNothing);
    await tester.tap(find.text('已核对'));
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(input).controller!.text, isEmpty);
    expect(host.sends, hasLength(2));
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('5xx、无效回执、网络异常及超时不能被当成未发送，不重试也不重连', (tester) async {
    final host = _Host()..canSend = true;
    final session = DotSession(host)..setVisible(true);
    host.feeds.single.add(_snapshot('请核对'));
    await tester.pump();
    final lateResponse = Completer<Json>();
    final responses = <Future<Json> Function(Json)>[
      (_) async => throw ApiException('服务器错误', 503),
      (_) async => {'ok': true, 'requestId': '其他请求', 'status': 'echoed'},
      (_) async => throw StateError('网络中断'),
      (_) => lateResponse.future,
    ];
    for (final response in responses) {
      host.submit = response;
      final pending = session.send('手动发送');
      await tester.pump(const Duration(seconds: 26));
      await pending;
      expect(session.sendState, DotSendState.unknown);
      await session.send('手动发送');
      session.acknowledgeUnknown();
    }
    lateResponse.complete({
      'ok': true,
      'requestId': host.sends.last['requestId'],
      'status': 'echoed',
    });
    await tester.pump(const Duration(minutes: 1));
    expect(session.sendState, DotSendState.idle);
    expect(host.sends, hasLength(responses.length));
    expect(host.feeds, hasLength(1));
    session.dispose();
    host.close();
  });

  testWidgets('发送中失焦清除草稿，旧回执不能改变新租约，关闭发送授权退回只读', (tester) async {
    await mount(tester);
    host.canSend = true;
    final pending = Completer<Json>();
    host.submit = (_) => pending.future;
    await open(tester);
    final input = find.byType(TextField);
    await tester.enterText(input, '旧草稿');
    await tester.pump();
    await tester.tap(find.byTooltip('发送消息'));
    await tester.pump();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.pumpAndSettle();
    expect(input, findsNothing);
    expect(host.feeds.single.hasListener, isFalse);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await pumpSync(tester);
    host.feeds.last.add(_snapshot('本次记录'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('已核对'));
    await tester.pumpAndSettle();
    await tester.enterText(input, '新草稿');
    pending.complete({
      'ok': true,
      'requestId': host.sends.first['requestId'],
      'status': 'echoed',
    });
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(input).controller!.text, '新草稿');
    await host.feeds.last.close();
    await tester.pumpAndSettle();
    expect(input, findsNothing);
    host.canSend = false;
    await tester.tap(find.text('重试'));
    await pumpSync(tester);
    host.feeds.last.add(_snapshot('只读快照'));
    await tester.pumpAndSettle();
    expect(input, findsNothing);
    await w.dot!.send('权限关闭');
    expect(host.sends, hasLength(1));
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('同编号未提交事件先于 HTTP 拒绝时，只提示已取消发送，刷新不补发', (tester) async {
    await mount(tester);
    host.canSend = true;
    final receipt = Completer<Json>();
    host.submit = (_) => receipt.future;
    await open(tester);
    await tester.enterText(find.byType(TextField), '输入框核对失败的草稿');
    await tester.pump();
    await tester.tap(find.byTooltip('发送消息'));
    await tester.pump();
    // 模拟截图中的顺序。终端先通过独立事件流报告未按回车，HTTP 409 稍后才到达。
    const message = '无法核对 Dot 输入框，已取消发送。请刷新后重试。';
    host.feeds.single.add({
      'kind': 'error',
      'message': message,
      'notSubmittedRequestId': host.sends.single['requestId'],
    });
    await tester.pumpAndSettle();
    expect(find.text(message), findsOneWidget);
    expect(find.textContaining('发送结果不确定'), findsNothing);
    expect(w.dot!.sendState, DotSendState.rejected);
    expect(host.feeds.single.hasListener, isFalse);
    await tester.tap(find.text('重试'));
    await pumpSync(tester);
    host.feeds.last.add(_snapshot('新租约'));
    receipt.completeError(ApiException('未发送', 409));
    await tester.pumpAndSettle();
    expect(find.textContaining('请先核对'), findsNothing);
    expect(w.dot!.readyToSend, isTrue);
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller!.text,
      isEmpty,
    );
    expect(host.sends, hasLength(1));
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('旧主机未附编号或取消的是其他请求，不能凭错误文字认定本次未发送', (tester) async {
    await mount(tester);
    host.canSend = true;
    await open(tester);
    final session = w.dot!;
    for (final id in [null, '00000000-0000-4000-8000-000000000000']) {
      final receipt = Completer<Json>();
      host.submit = (_) => receipt.future;
      final sending = session.send('本次消息');
      host.feeds.last.add({
        'kind': 'error',
        'message': '无法核对 Dot 输入框，已取消发送。请刷新后重试。',
        'notSubmittedRequestId': ?id,
      });
      await tester.pumpAndSettle();
      expect(find.textContaining('请先核对'), findsOneWidget);
      expect(find.textContaining('已取消发送'), findsNothing);
      receipt.complete({
        'ok': true,
        'requestId': host.sends.last['requestId'],
        'status': 'unknown',
      });
      await sending;
      session.refresh();
      host.feeds.last.add(_snapshot('请核对'));
      await tester.pumpAndSettle();
      expect(session.readyToSend, isFalse);
      session.acknowledgeUnknown();
    }
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('HTTP 先结束时同编号未提交仍有效，已提交但无回显仍需核对', (tester) async {
    final host = _Host()..canSend = true;
    final session = DotSession(host)..setVisible(true);
    host.feeds.single.add(_snapshot('当前记录'));
    await tester.pump();
    for (final status in [409, 503, 200]) {
      host.submit = (body) async {
        if (status != 200) throw ApiException('模拟错误', status);
        return {
          'ok': true,
          'requestId': body['requestId'],
          'status': 'unknown',
        };
      };
      await session.send('本次消息');
      // 回车之前才会有未提交编号。进入提交阶段但没有看到回显时，不得靠文案解除拦截。
      host.feeds.last.add({
        'kind': 'error',
        'message': '终端已退出',
        if (status != 200)
          'notSubmittedRequestId': host.sends.last['requestId'],
      });
      await tester.pump();
      expect(
        session.sendState,
        status == 200 ? DotSendState.unknown : DotSendState.rejected,
      );
      session.refresh();
      host.feeds.last.add(_snapshot('刷新后的记录'));
      await tester.pump();
      expect(session.readyToSend, status != 200);
    }
    session.dispose();
    host.close();
  });

  testWidgets('等待回显时事件流提前结束，重开连接后保留核对提示，忽略迟到回执', (tester) async {
    await mount(tester);
    host.canSend = true;
    final receipt = Completer<Json>();
    host.submit = (_) => receipt.future;
    await open(tester);
    await tester.enterText(find.byType(TextField), '断线前的消息');
    await tester.pump();
    await tester.tap(find.byTooltip('发送消息'));
    await tester.pump();
    await host.feeds.single.close();
    await tester.pumpAndSettle();
    expect(find.textContaining('请先核对'), findsOneWidget);
    expect(find.textContaining('连接已结束'), findsOneWidget);
    expect(find.byType(TextField), findsNothing);
    await tester.tap(find.text('重试'));
    await pumpSync(tester);
    host.feeds.last.add(_snapshot('重开后的快照'));
    receipt.completeError(ApiException('过期请求', 409));
    await tester.pumpAndSettle();
    expect(find.textContaining('请先核对'), findsOneWidget);
    expect(w.dot!.readyToSend, isFalse);
    expect(host.sends, hasLength(1));
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('软键盘和多行输入下按钮可见，返回后不保存也不补发', (tester) async {
    await mount(tester, width: 320);
    host.canSend = true;
    await open(tester);
    tester.platformDispatcher.textScaleFactorTestValue = 1.6;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    addTearDown(tester.view.resetViewInsets);
    final input = find.byType(TextField);
    await tester.enterText(input, '临时草稿\n' * 6);
    for (final size in [const Size(320, 720), const Size(620, 340)]) {
      tester.view.physicalSize = size;
      tester.view.viewInsets = FakeViewPadding(
        bottom: size.height > 400 ? 304 : 202,
      );
      await tester.pumpAndSettle();
      expect(find.byTooltip('发送消息').hitTestable(), findsOneWidget);
      expect(find.byTooltip('返回会话列表').hitTestable(), findsOneWidget);
      expect(tester.takeException(), isNull);
    }
    tester.view.resetViewInsets();
    await tester.tap(find.byTooltip('返回会话列表'));
    await tester.pumpAndSettle();
    await open(tester);
    expect(tester.widget<TextField>(input).controller!.text, isEmpty);
    expect(host.sends, isEmpty);
    expect(w.prefs.getKeys(), isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('短屏与窄屏大字号保留主机、项目、搜索和 Dot 入口，可返回原页', (tester) async {
    await mount(tester);
    tester.platformDispatcher.textScaleFactorTestValue = 1.6;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    for (final size in [const Size(320, 720), const Size(600, 340)]) {
      tester.view.physicalSize = size;
      await tester.pumpAndSettle();
      expect(entry.hitTestable(), findsOneWidget);
      expect(find.byTooltip('主机管理').hitTestable(), findsOneWidget);
      expect(find.byTooltip('搜索会话').hitTestable(), findsOneWidget);
      await open(tester);
      expect(find.byTooltip('刷新 Dot 对话').hitTestable(), findsOneWidget);
      await tester.tap(find.byTooltip('返回会话列表'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    }
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
