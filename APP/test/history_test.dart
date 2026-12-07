import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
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

  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
    reads = [];
    delay = null;
    failItems = false;
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((request) async {
      reads.add(request.uri);
      Json result;
      if (request.uri.path.endsWith('/items')) {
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
          'turns': [summary],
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
    expect(reads.single.queryParameters['view'], 'summary');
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
    expect(reads.last.queryParameters['view'], 'summary');
    await w.refreshDetail();
    expect(w.turns.map((turn) => turn['id']), ['older-turn', 'turn']);
    expect(w.turnCursor, isNull);
  });

  // 同一交互在窄屏、横屏、深色和大字号下都保留可触达的展开入口与加载后的正文。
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
