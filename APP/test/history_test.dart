import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as image_ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:codex_remote/api.dart';
import 'package:codex_remote/main.dart';
import 'package:codex_remote/workbench.dart';

/// 使用独立 HTTP 服务验证真实工作台的摘要、分页和乱序响应，不连接个人后端。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  HttpOverrides.global = null;
  late HttpServer server;
  late Workbench w;
  late List<Uri> reads;
  Completer<void>? delay;
  var failItems = false;
  var timelineMode = false;
  const summary = {
    'id': 'turn',
    'status': 'completed',
    'itemsView': 'summary',
    'items': [
      {
        'id': 'user',
        'type': 'userMessage',
        'content': [
          {'type': 'text', 'text': '测试请求'},
        ],
      },
      {'id': 'answer', 'type': 'agentMessage', 'text': '最终回复'},
    ],
  };
  final timeline = {
    ...summary,
    'itemsView': 'timeline',
    'durationMs': 67000,
    'items': [
      objects(summary['items']).first,
      {
        'id': 'progress',
        'type': 'agentMessage',
        'phase': 'commentary',
        'text': '过程说明完整可读',
      },
      {
        'id': 'tool',
        'type': 'commandExecution',
        'title': '验证 Android 构建',
        'status': 'completed',
        'exitCode': 0,
        'detailsDeferred': true,
      },
      {
        'id': 'answer',
        'type': 'agentMessage',
        'phase': 'final_answer',
        'text': '最终回复',
      },
    ],
  };

  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
    reads = [];
    delay = null;
    failItems = false;
    timelineMode = false;
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((request) async {
      reads.add(request.uri);
      Json result;
      if (request.uri.path.endsWith('/items/tool')) {
        final wait = delay;
        if (wait != null) await wait.future;
        if (failItems) {
          request.response.statusCode = 503;
          result = {'error': '暂时不可用'};
        } else {
          result = {
            'item': {
              'id': 'tool',
              'type': 'commandExecution',
              'command': '点击才读取的命令',
              'aggregatedOutput': '完整工具正文',
            },
          };
        }
      } else if (request.uri.path.endsWith('/items')) {
        final wait = delay;
        if (wait != null) await wait.future;
        if (failItems) {
          request.response.statusCode = 503;
          result = {'error': '暂时不可用'};
        } else if (request.uri.queryParameters['cursor'] == 'second') {
          result = {
            'data': [
              {'id': 'plan', 'type': 'plan', 'text': '完整计划'},
            ],
            'nextCursor': null,
          };
        } else {
          result = {
            'data': [
              objects(summary['items']).first,
              {
                'id': 'tool',
                'type': 'commandExecution',
                'aggregatedOutput': 'x' * 100000,
              },
            ],
            'nextCursor': 'second',
          };
        }
      } else if (request.uri.path.endsWith('/turns')) {
        result = {
          'data': [
            {...summary, 'id': 'older-turn'},
          ],
          'nextCursor': null,
        };
      } else {
        result = {
          'thread': {
            'id': request.uri.path.split('/').last,
            'settings': {'mode': 'plan'},
          },
          'turns': [timelineMode ? timeline : summary],
          'requests': [],
          'nextCursor': 'older',
        };
      }
      request.response.headers.contentType = ContentType.json;
      request.response.write(jsonEncode(result));
      await request.response.close();
    });
    w = Workbench(await SharedPreferences.getInstance())
      ..ready = true
      ..api = RemoteApi(Uri.parse('http://127.0.0.1:${server.port}/'));
  });
  tearDown(() async {
    if (delay != null && !delay!.isCompleted) delay!.complete();
    w.dispose();
    await server.close(force: true);
  });

  test('首屏只取摘要，展开按轮分页并发去重，失败可以重试且正文保持完整', () async {
    await w.select('thread-a');
    expect(reads.single.queryParameters['view'], 'timeline');
    expect(w.turnHistory, isEmpty);
    failItems = true;
    await w.loadTurnHistory('turn');
    expect(w.turnHistory['turn']?['error'], isNotEmpty);
    failItems = false;
    await Future.wait([w.loadTurnHistory('turn'), w.loadTurnHistory('turn')]);
    expect(reads.where((uri) => uri.path.endsWith('/items')), hasLength(2));
    expect(
      objects(w.turnHistory['turn']?['items']).last['aggregatedOutput'].length,
      100000,
    );
    expect(
      w.planItems(w.turns.single).where((item) => item['type'] == 'plan'),
      isEmpty,
    );
    await w.loadTurnHistory('turn');
    expect(reads.last.queryParameters['cursor'], 'second');
    expect(
      w
          .planItems(w.turns.single)
          .where((item) => item['type'] == 'plan')
          .single['text'],
      '完整计划',
    );
    await w.refreshDetail();
    expect(w.turnHistory['turn']?['loaded'], isTrue);
    expect(objects(w.turns.single['items']).last['text'], '最终回复');
  });

  test('A→B→A 后先前会话的详情响应不能进入新界面', () async {
    await w.select('thread-a');
    delay = Completer<void>();
    final reading = w.loadTurnHistory('turn');
    await Future<void>.delayed(const Duration(milliseconds: 20));
    await w.select('thread-b');
    await w.select('thread-a');
    delay!.complete();
    await reading;
    expect(w.turnHistory, isEmpty);
  });

  test('历史详情未读完不能执行中间计划，读完后只开放最终计划', () async {
    await w.select('thread-a');
    w.streamConnected = true;
    w.status = {'connected': true};
    w.selected = {
      ...w.selected!,
      'managed': true,
      'controlTarget': 'shared',
      'capabilities': {'send': true},
    };
    const draftPlan = {'id': 'draft-plan', 'type': 'plan', 'text': '中间草稿'};
    w.turnHistory['turn'] = {
      'loaded': true,
      'loading': false,
      'nextCursor': 'second',
      'items': [draftPlan],
    };
    final partial = {
      ...w.turns.single,
      'items': [draftPlan],
    };
    expect(w.canExecutePlan(partial, draftPlan), isFalse);
    await w.loadTurnHistory('turn');
    final finalPlan = objects(w.turnHistory['turn']?['items']).last;
    expect(
      w.canExecutePlan({
        ...w.turns.single,
        'items': [finalPlan],
      }, finalPlan),
      isTrue,
    );
    expect(w.canExecutePlan(partial, draftPlan), isFalse);
  });

  test('摘要刷新保留用户已经加载的历史轮次和最早游标', () async {
    await w.select('thread-a');
    await w.older();
    expect(reads.last.queryParameters['view'], 'timeline');
    await w.refreshDetail();
    expect(w.turns.map((turn) => turn['id']), ['older-turn', 'turn']);
    expect(w.turnCursor, isNull);
  });

  // 同一交互在窄屏、横屏、深色和大字号下都保留可触达的展开入口与加载后的正文。
  test('单条正文请求去重、缓存和重试，不污染会话时间线', () async {
    timelineMode = true;
    await w.select('thread-a');
    expect(w.itemDetails, isEmpty);
    failItems = true;
    await w.loadItemDetail('turn', 'tool');
    expect(w.itemDetails['turn/tool']?['error'], isNotEmpty);
    failItems = false;
    await Future.wait([
      w.loadItemDetail('turn', 'tool'),
      w.loadItemDetail('turn', 'tool'),
    ]);
    expect(w.itemDetails['turn/tool']?['item']['aggregatedOutput'], '完整工具正文');
    expect(
      reads.where((uri) => uri.path.endsWith('/items/tool')),
      hasLength(2),
    );
    await w.loadItemDetail('turn', 'tool');
    expect(
      reads.where((uri) => uri.path.endsWith('/items/tool')),
      hasLength(2),
    );
    expect(
      objects(w.turns.single['items'])[2].containsKey('aggregatedOutput'),
      isFalse,
    );
  });
  test('单条工具响应在会话 A→B→A 后被丢弃', () async {
    timelineMode = true;
    await w.select('thread-a');
    delay = Completer<void>();
    final reading = w.loadItemDetail('turn', 'tool');
    await Future<void>.delayed(const Duration(milliseconds: 20));
    await w.select('thread-b');
    await w.select('thread-a');
    delay!.complete();
    await reading;
    expect(w.itemDetails, isEmpty);
  });
  testWidgets('用时展开只展示本地说明，点击单条工具才请求，重复展开复用缓存', (tester) async {
    // 显式加载中文和图标字体，输出三个交互状态的真实 Flutter 渲染图供人工核对。
    await tester.runAsync(() async {
      for (final entry in {
        'Roboto': 'C:/Windows/Fonts/msyh.ttc',
        'MaterialIcons': 'D:/Program Files/flutter/bin/cache/artifacts/material_fonts/materialicons-regular.otf',
        'monospace': 'C:/Windows/Fonts/msyh.ttc',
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
    final ui = _TimelineWorkbench(await SharedPreferences.getInstance())
      ..ready = true
      ..streamConnected = true
      ..status = {'connected': true}
      ..selected = {'id': 'thread-a', 'title': '测试会话', 'status': 'idle'}
      ..turns = [timeline];
    tester.view.physicalSize = const Size(375, 812);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    final boundary = GlobalKey();
    Future<void> capture(String name) async {
      await tester.runAsync(() async {
        final image =
            await (boundary.currentContext!.findRenderObject()
                    as RenderRepaintBoundary)
                .toImage();
        final bytes = await image.toByteData(
          format: image_ui.ImageByteFormat.png,
        );
        final file = File('build/verification/timeline-$name.png');
        await file.parent.create(recursive: true);
        await file.writeAsBytes(bytes!.buffer.asUint8List());
        image.dispose();
      });
    }

    await tester.pumpWidget(
      RepaintBoundary(
        key: boundary,
        child: RemoteApp(workbench: ui),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('最终回复'), findsOneWidget);
    expect(find.text('过程说明完整可读'), findsNothing);
    expect(ui.detailReads, 0);
    await capture('closed');
    await tester.tap(find.text('用时 1分钟 7秒'));
    await tester.pumpAndSettle();
    expect(find.text('过程说明完整可读'), findsOneWidget);
    expect(ui.detailReads, 0);
    expect(ui.reads, 0);
    expect(find.text('已完成 · 退出码 0'), findsNothing);
    await capture('process');
    await tester.tap(find.text('验证 Android 构建'));
    await tester.pumpAndSettle();
    expect(ui.detailReads, 1);
    expect(find.text('点击才读取的命令'), findsOneWidget);
    await capture('detail');
    await tester.tap(find.text('验证 Android 构建'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('验证 Android 构建'));
    await tester.pumpAndSettle();
    expect(ui.detailReads, 1);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });
  testWidgets('单条详情异步加载保持名称位置，用户拖动后释放阅读锚点', (tester) async {
    final gate = Completer<void>();
    final ui = _TimelineWorkbench(await SharedPreferences.getInstance())
      ..detailGate = gate
      ..detailOutput = List.filled(100, '较长的工具输出').join('\n')
      ..ready = true
      ..streamConnected = true
      ..status = {'connected': true}
      ..selected = {'id': 'thread-a', 'title': '测试会话', 'status': 'idle'}
      ..turns = [timeline];
    tester.view.physicalSize = const Size(375, 812);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(RemoteApp(workbench: ui));
    await tester.pumpAndSettle();
    await tester.tap(find.text('用时 1分钟 7秒'));
    await tester.pumpAndSettle();
    final name = find.text('验证 Android 构建');
    final top = tester.getTopLeft(name).dy;
    expect(find.text('已完成 · 退出码 0'), findsNothing);
    await tester.tap(name);
    await tester.pump(const Duration(milliseconds: 400));
    expect(tester.getTopLeft(name).dy, closeTo(top, 1));
    expect(ui.detailReads, 1);
    gate.complete();
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(name).dy, closeTo(top, 1));
    expect(find.text('已完成 · 退出码 0'), findsOneWidget);
    // 真实拖动优先于披露锚点。后续状态刷新不能把读者拉回刚刚点击的行。
    await tester.drag(
      find.ancestor(of: name, matching: find.byType(ListView)),
      const Offset(0, -110),
    );
    await tester.pumpAndSettle();
    final afterDrag = tester.getTopLeft(name).dy;
    expect((afterDrag - top).abs(), greaterThan(10));
    ui.emit();
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(name).dy, closeTo(afterDrag, 1));
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });
  for (final reducedMotion in [false, true]) {
    testWidgets('展开和收起长执行过程保持用时位置，减少动画=$reducedMotion', (tester) async {
      final ui = _TimelineWorkbench(await SharedPreferences.getInstance())
        ..ready = true
        ..streamConnected = true
        ..status = {'connected': true}
        ..selected = {'id': 'thread-a', 'title': '测试会话', 'status': 'idle'}
        ..turns = [
          {
            ...timeline,
            'items': [
              objects(timeline['items']).first,
              {
                'id': 'long-progress',
                'type': 'agentMessage',
                'phase': 'commentary',
                'text': List.filled(60, '展开之后应继续在原位置阅读执行说明。').join('\n\n'),
              },
              ...objects(timeline['items']).skip(2),
            ],
          },
        ];
      tester.view.physicalSize = const Size(375, 812);
      tester.view.devicePixelRatio = 1;
      tester.platformDispatcher.accessibilityFeaturesTestValue =
          FakeAccessibilityFeatures(disableAnimations: reducedMotion);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(
        tester.platformDispatcher.clearAccessibilityFeaturesTestValue,
      );
      await tester.pumpWidget(RemoteApp(workbench: ui));
      await tester.pumpAndSettle();
      final header = find.text('用时 1分钟 7秒');
      final top = tester.getTopLeft(header).dy;
      await tester.tap(header);
      await tester.pumpAndSettle();
      // 使用真实滚动容器和展开动画测量坐标，防止内容变高后跟底把按钮推离视口。
      expect(tester.getTopLeft(header).dy, closeTo(top, 1));
      expect(ui.detailReads, 0);
      await tester.tap(header);
      await tester.pumpAndSettle();
      expect(tester.getTopLeft(header).dy, closeTo(top, 1));
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }
  for (final landscape in [false, true]) {
    testWidgets('摘要展开交互，横屏=$landscape', (tester) async {
      final ui = _HistoryWorkbench(await SharedPreferences.getInstance())
        ..ready = true
        ..streamConnected = true
        ..status = {'connected': true}
        ..selected = {'id': 'thread-a', 'title': '测试会话', 'status': 'idle'}
        ..turns = [summary];
      tester.view.physicalSize = landscape
          ? const Size(844, 390)
          : const Size(375, 812);
      tester.view.devicePixelRatio = 1;
      tester.platformDispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures(disableAnimations: true);
      tester.platformDispatcher.platformBrightnessTestValue = Brightness.dark;
      // 分别覆盖窄屏大字号和横屏，避免本面板测试混入既有侧栏的横屏大字号布局问题。
      tester.platformDispatcher.textScaleFactorTestValue = landscape ? 1 : 1.5;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(
        tester.platformDispatcher.clearAccessibilityFeaturesTestValue,
      );
      addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await tester.pumpWidget(RemoteApp(workbench: ui));
      await tester.pumpAndSettle();
      expect(ui.reads, 0);
      await tester.ensureVisible(find.text('查看执行过程'));
      await tester.tap(find.text('查看执行过程'));
      await tester.pumpAndSettle();
      expect(ui.reads, 1);
      expect(find.text('最终回复'), findsOneWidget);
      expect(find.textContaining('执行过程 · 1 项'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }
}

/// UI 测试只替换网络动作，展开、渲染与尺寸适配仍由真实组件完成。
class _HistoryWorkbench extends Workbench {
  _HistoryWorkbench(super.prefs);
  int reads = 0;
  @override
  Future<void> loadTurnHistory(String turnId) async {
    reads++;
    turnHistory[turnId] = {
      'loaded': true,
      'loading': false,
      'nextCursor': null,
      'items': [
        {
          'id': 'tool',
          'type': 'commandExecution',
          'status': 'completed',
          'aggregatedOutput': '仅在展开后读取的输出',
        },
        {'id': 'answer', 'type': 'agentMessage', 'text': '最终回复'},
      ],
    };
    emit();
  }
}

/// 详情读取使用真实缓存语义，UI 测试只替换返回的正文，不接触网络或个人会话。
class _TimelineWorkbench extends _HistoryWorkbench {
  _TimelineWorkbench(super.prefs);
  int detailReads = 0;
  Completer<void>? detailGate;
  String detailOutput = '完整正文';
  @override
  Future<void> loadItemDetail(String turnId, String itemId) async {
    if (itemDetails['$turnId/$itemId']?['loaded'] == true ||
        itemDetails['$turnId/$itemId']?['loading'] == true) {
      return;
    }
    detailReads++;
    itemDetails['$turnId/$itemId'] = {'loading': true};
    emit();
    await detailGate?.future;
    itemDetails['$turnId/$itemId'] = {
      'loaded': true,
      'item': {
        'id': itemId,
        'status': 'completed',
        'exitCode': 0,
        'command': '点击才读取的命令',
        'aggregatedOutput': detailOutput,
      },
    };
    emit();
  }
}
