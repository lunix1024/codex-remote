import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:codex_remote/api.dart';
import 'package:codex_remote/connection_store.dart';
import 'package:codex_remote/thread_activity.dart';
import 'package:codex_remote/conversation.dart';
import 'package:codex_remote/outgoing_attachment.dart';
import 'package:codex_remote/workbench.dart';

/// 使用真实本地 HTTP 和 SSE 验证移动端协议，不依赖个人 Codex 会话和真实任务。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  // 使用真实本地 HTTP 服务，解除 widget 测试默认返回 400 的网络替身。
  HttpOverrides.global = null;
  late HttpServer server;
  late Workbench w;
  late SharedPreferences prefs;
  final writes = <Json>[];
  final streams = <HttpResponse>[];
  final dotStreams = <HttpResponse>[];
  var dotAuthorized = false;
  var sendUnknown = false;
  Completer<void>? sendGate;
  Json? planSettings;
  List<Json>? planTurns;
  var detailDelay = false;
  var detailFails = false;
  var cookieSeen = false;
  Json? desktopStatus;
  final repairs = <Json>[];
  var operationId = '';
  var loginCount = 0;
  var rejectLogin = false, rejectNextStatus = false;
  var quotaReads = 0, quotaRemaining = 78;
  var quotaFails = false;
  final loginTokens = <String>[];
  const thread = {
    'id': 'thread-a',
    'title': '测试会话',
    'managed': true,
    'controlTarget': 'shared',
    'capabilities': {
      'send': true,
      'steer': true,
      'interrupt': true,
      'approvals': true,
    },
  };

  Future<void> event(Json value) async {
    for (final response in streams) {
      response.write('data: ${jsonEncode(value)}\n\n');
      await response.flush();
    }
  }

  Future<void> waitFor(bool Function() condition) async {
    for (var i = 0; i < 100; i++) {
      if (condition()) return;
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    fail(
      '等待状态超时：ready=${w.ready}, error=${w.error}, status=${w.status}, notice=${w.notice}',
    );
  }

  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
    writes.clear();
    streams.clear();
    dotStreams.clear();
    dotAuthorized = false;
    sendUnknown = false;
    sendGate = null;
    planSettings = null;
    planTurns = null;
    detailDelay = false;
    detailFails = false;
    cookieSeen = false;
    desktopStatus = null;
    repairs.clear();
    loginCount = 0;
    rejectLogin = false;
    rejectNextStatus = false;
    quotaReads = 0;
    quotaRemaining = 78;
    quotaFails = false;
    loginTokens.clear();
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((request) async {
      final path = request.uri.path;
      final body = request.method == 'POST'
          ? object(jsonDecode(await utf8.decoder.bind(request).join()))
          : <String, dynamic>{};
      if (path != '/api/login') {
        cookieSeen = request.cookies.any(
          (c) => c.name == 'session' && c.value == 'test',
        );
      }
      request.response.headers.contentType = ContentType.json;
      Json result = {};
      if (path == '/api/login') {
        loginCount++;
        loginTokens.add(body['password']?.toString() ?? '');
        if (rejectLogin) {
          request.response.statusCode = 401;
          request.response.write(jsonEncode({'error': 'Token 无效'}));
          await request.response.close();
          return;
        }
        request.response.cookies.add(
          Cookie('session', 'test')..httpOnly = true,
        );
        result = {'authenticated': true};
      } else if (path == '/api/dot/events') {
        // 模拟独立 SSE，拆分 JSON 的 data 行，验证普通事件与 Dot 快照互不串流。
        dotAuthorized =
            cookieSeen &&
            request.method == 'GET' &&
            request.headers.value(HttpHeaders.acceptHeader) ==
                'text/event-stream';
        final response = request.response;
        response.bufferOutput = false;
        response.headers.contentType = ContentType(
          'text',
          'event-stream',
          charset: 'utf-8',
        );
        dotStreams.add(response);
        response.write(': 心跳\n\ndata: {"kind":"loading","lease":"模拟租约"}\n\n');
        response.write(
          'data: {"kind":"snapshot",\ndata: "messages":['
          '{"time":"08:36","speaker":"dot","mine":false,"text":"模拟回复"}]}\n\n',
        );
        await response.flush();
        return;
      } else if (path == '/api/events') {
        request.response.bufferOutput = false;
        request.response.headers.contentType = ContentType(
          'text',
          'event-stream',
          charset: 'utf-8',
        );
        streams.add(request.response);
        request.response.write(
          ': 心跳\n\ndata: ${jsonEncode({
            'kind': 'status',
            'data': desktopStatus ?? {'connected': true},
          })}\n\n',
        );
        await request.response.flush();
        return;
      } else if (path == '/api/status') {
        if (rejectNextStatus) {
          rejectNextStatus = false;
          request.response.statusCode = 401;
          request.response.write(jsonEncode({'error': '会话过期'}));
          await request.response.close();
          return;
        }
        result = desktopStatus ?? {'connected': true, 'hostName': '测试电脑'};
      } else if (path == '/api/recovery') {
        expect(cookieSeen, isTrue);
        repairs.add(body);
        desktopStatus = {
          'connected': false,
          'recovery': {'phase': 'restarting'},
        };
        result = {'accepted': true};
      } else if (path == '/api/codex-info') {
        quotaReads++;
        if (quotaFails) {
          request.response.statusCode = 503;
          result = {'error': '额度服务暂不可用'};
        } else {
          result = {
            'weekly': {
              'remainingPercent': quotaRemaining,
              'windowDurationMins': 10080,
            },
            'windows': [],
            'resetCredits': {'availableCount': 2, 'credits': null},
            'updatedAt': 1900000000,
          };
        }
      } else if (path == '/api/projects') {
        result = {
          'data': [
            {'id': 'project', 'name': '测试项目'},
          ],
        };
      } else if (path == '/api/session-options') {
        result = {
          'models': [],
          'defaults': {
            'model': 'fixture',
            'effort': 'high',
            'approvalsReviewer': 'auto_review',
          },
        };
      } else if (path.endsWith('/settings')) {
        writes.add(body);
        result = {
          'settings': {
            ...object(body['settings']),
            'approvalsReviewer': 'user',
          },
        };
      } else if (path.endsWith('/execute-plan')) {
        writes.add(body);
        operationId = body['operationId'];
        // 即使手机没有拿到回执，主机也可能已接受执行；查询只读实际结果。
        planSettings = {...?planSettings, 'mode': 'default'};
        planTurns = [
          {'id': 'execution', 'status': 'inProgress', 'items': <Json>[]},
        ];
        result = {'turnId': 'execution', 'settings': planSettings};
        if (sendUnknown) {
          request.response.statusCode = 502;
          result = {'error': '执行回执丢失'};
        }
      } else if (path == '/api/threads' && request.method == 'GET') {
        result = {
          'data': [thread],
        };
      } else if (path == '/api/threads' && request.method == 'POST') {
        writes.add(body);
        result = {
          'thread': {...thread, 'id': 'created'},
        };
      } else if (path.endsWith('/send')) {
        writes.add(body);
        operationId = body['operationId'];
        await sendGate?.future;
        if (sendUnknown) {
          request.response.statusCode = 502;
          result = {'error': '上游超时'};
        } else {
          result = {
            'turnId': 'turn',
            'userMessageId': 'native-${writes.length}',
          };
        }
      } else if (path.startsWith('/api/operations/')) {
        result = {'status': 'accepted'};
      } else if (path.startsWith('/api/requests/')) {
        writes.add(body);
        result = {'status': 'accepted'};
      } else if (path.startsWith('/api/threads/')) {
        // 只让会话详情暂时不可用，主机和事件流仍正常连接。
        if (detailFails && path.endsWith('thread-a')) {
          request.response.statusCode = 503;
          request.response.write(jsonEncode({'error': '详情暂不可用'}));
          await request.response.close();
          return;
        }
        if (detailDelay && path.endsWith('thread-a')) {
          await Future<void>.delayed(const Duration(milliseconds: 150));
        }
        result = {
          'thread': {
            ...thread,
            'id': path.split('/').last,
            'settings': ?planSettings,
            if (planTurns?.lastOrNull?['status'] == 'inProgress')
              'activeTurnId': planTurns!.last['id'],
          },
          'turns':
              planTurns ??
              [
                {'id': 'turn', 'items': []},
              ],
          'requests': [],
        };
      }
      request.response.write(jsonEncode(result));
      await request.response.close();
    });
    w = Workbench(prefs);
    await w.login('http://127.0.0.1:${server.port}/#token=secret', 'secret');
    await waitFor(() => w.connected);
  });
  tearDown(() async {
    w.dispose();
    for (final response in [...streams, ...dotStreams]) {
      unawaited(response.close().catchError((_) {}));
    }
    await server.close(force: true);
  });

  test('计划执行只提交最终计划身份，恢复普通模式并保留草稿', () async {
    planSettings = {'model': 'fixture', 'effort': 'high', 'mode': 'plan'};
    planTurns = [
      {
        'id': 'source',
        'status': 'completed',
        'items': [
          {'id': 'final', 'type': 'plan', 'text': '# 最终方案\n修改接口并验证。'},
        ],
      },
    ];
    await w.select('thread-a');
    w.setDraft('尚未发送的补充文字');
    final turn = w.turns.last, item = objects(w.turns.last['items']).last;
    expect(w.planning, isTrue);
    expect(w.canExecutePlan(turn, item), isTrue);
    await w.executePlan(turn, item);
    expect(writes.single['sourceTurnId'], 'source');
    expect(writes.single['planItemId'], 'final');
    expect(writes.single.containsKey('text'), isFalse);
    expect(writes.single.containsKey('attachments'), isFalse);
    expect(w.planning, isFalse);
    expect(w.active, isTrue);
    expect(w.draft, '尚未发送的补充文字');
    await w.executePlan(turn, item);
    expect(writes, hasLength(1));
    expect(w.newSettings.containsKey('mode'), isFalse);
  });

  test('执行计划结果未知只查询原操作，不自动重发，也不消耗草稿', () async {
    planSettings = {'model': 'fixture', 'mode': 'plan'};
    planTurns = [
      {
        'id': 'source',
        'status': 'completed',
        'items': [
          {'id': 'final', 'type': 'plan', 'text': '最终方案'},
        ],
      },
    ];
    await w.select('thread-a');
    w.setDraft('保留这条草稿');
    sendUnknown = true;
    final turn = w.turns.last, item = objects(w.turns.last['items']).last;
    await w.executePlan(turn, item);
    expect(w.operations.single['kind'], 'execute-plan');
    await w.executePlan(turn, item);
    expect(writes, hasLength(1));
    await w.query(w.operations.single);
    expect(w.operations, isEmpty);
    expect(w.planning, isFalse);
    expect(w.draft, '保留这条草稿');
    expect(writes, hasLength(1));
  });

  test('计划流式正文可见，完成条目覆盖草稿，迟到增量不能污染最终方案', () async {
    planSettings = {'model': 'fixture', 'mode': 'plan'};
    planTurns = [];
    await w.select('thread-a');
    await event({
      'kind': 'protocol',
      'method': 'turn/started',
      'params': {
        'threadId': 'thread-a',
        'turn': {'id': 'source', 'status': 'inProgress'},
      },
    });
    await event({
      'kind': 'protocol',
      'method': 'item/plan/delta',
      'params': {
        'threadId': 'thread-a',
        'turnId': 'source',
        'itemId': 'final',
        'delta': '草稿内容',
      },
    });
    // SSE 事件异步建立轮次；等待条件本身也必须容忍尚未出现的空列表。
    await waitFor(
      () => objects(w.turns.lastOrNull?['items']).lastOrNull?['text'] == '草稿内容',
    );
    await event({
      'kind': 'protocol',
      'method': 'item/completed',
      'params': {
        'threadId': 'thread-a',
        'turnId': 'source',
        'item': {'id': 'final', 'type': 'plan', 'text': '最终权威内容'},
      },
    });
    await waitFor(
      () =>
          objects(w.turns.lastOrNull?['items']).lastOrNull?['text'] == '最终权威内容',
    );
    await event({
      'kind': 'protocol',
      'method': 'item/plan/delta',
      'params': {
        'threadId': 'thread-a',
        'turnId': 'source',
        'itemId': 'final',
        'delta': '迟到增量',
      },
    });
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(objects(w.turns.last['items']).last['text'], '最终权威内容');
    await event({
      'kind': 'protocol',
      'method': 'thread/settings/updated',
      'params': {
        'threadId': 'thread-a',
        'threadSettings': {'model': 'fixture', 'mode': 'default'},
      },
    });
    await waitFor(() => !w.planning);
  });

  test('迟到详情快照不能把已收到的普通模式通知恢复成 Plan', () async {
    planSettings = {'model': 'fixture', 'mode': 'plan'};
    await w.select('thread-a');
    detailDelay = true;
    final refreshing = w.refreshDetail();
    await Future<void>.delayed(const Duration(milliseconds: 20));
    await event({
      'kind': 'protocol',
      'method': 'thread/settings/updated',
      'params': {
        'threadId': 'thread-a',
        'threadSettings': {'model': 'fixture', 'mode': 'default'},
      },
    });
    await waitFor(() => !w.planning);
    await refreshing;
    expect(w.planning, isFalse);
  });

  test('额度通过真实 HTTP 和 SSE 刷新，失败不影响聊天，断线和账户变更清理旧快照', () async {
    await w.codexInfo.refresh();
    expect(w.codexInfo.remaining, 78);
    final before = quotaReads;
    quotaRemaining = 42;
    await event({'kind': 'codex-info-invalidated', 'clear': false});
    await event({'kind': 'codex-info-invalidated', 'clear': false});
    await waitFor(() => w.codexInfo.remaining == 42);
    expect(quotaReads, before + 1);
    expect(w.codexInfo.snapshot?['resetCredits']['availableCount'], 2);
    await event({'kind': 'codex-info-invalidated', 'clear': true});
    await waitFor(() => w.codexInfo.snapshot == null);
    await waitFor(() => w.codexInfo.remaining == 42);
    quotaFails = true;
    await w.codexInfo.refresh();
    expect(w.codexInfo.remaining, isNull);
    expect(w.codexInfo.stale, isTrue);
    expect(w.ready && w.connected, isTrue);
    expect(w.error, isEmpty);
    await event({
      'kind': 'status',
      'data': {'connected': false},
    });
    await waitFor(() => w.codexInfo.snapshot == null);
    quotaFails = false;
    await event({
      'kind': 'status',
      'data': {'connected': true},
    });
    await waitFor(() => w.codexInfo.remaining == 42);
  });

  test('桌面已经离线时也能登录主机，只展示本轮允许的启动操作', () async {
    // 断开旧会话，模拟手机重新打开时桌面已经退出。
    w.changeConnection();
    desktopStatus = {
      'connected': false,
      'recovery': {'phase': 'available', 'action': 'start', 'ticket': 'cold'},
    };
    await w.login('http://127.0.0.1:${server.port}/', 'secret');
    await waitFor(() => w.streamConnected);
    expect(w.ready, isTrue);
    expect(w.connected, isFalse);
    expect(w.error, isEmpty);
    expect(w.projects, isEmpty);
    expect(w.threads, isEmpty);
    expect(w.recovery['ticket'], 'cold');
    await w.repairDesktop('restart', 'cold', confirmRestart: true);
    expect(repairs, isEmpty);
    await w.repairDesktop('start', 'cold');
    expect(repairs.single, {'ticket': 'cold', 'action': 'start'});
  });

  test('故障票据只提交一次，恢复后自动读回当前对话，保留草稿且不重发消息', () async {
    await w.select('thread-a');
    w.setDraft('断线前草稿');
    desktopStatus = {
      'connected': false,
      'recovery': {
        'phase': 'available',
        'ticket': 'only-once',
        'action': 'restart',
      },
    };
    await event({'kind': 'status', 'data': desktopStatus});
    await waitFor(() => !w.connected);
    expect(w.ready && w.streamConnected, isTrue);
    await w.repairDesktop('restart', 'only-once');
    await w.repairDesktop('restart', 'old', confirmRestart: true);
    await w.repairDesktop('start', 'only-once');
    expect(repairs, isEmpty);
    await Future.wait([
      w.repairDesktop('restart', 'only-once', confirmRestart: true),
      w.repairDesktop('restart', 'only-once', confirmRestart: true),
    ]);
    expect(repairs.single, {
      'ticket': 'only-once',
      'action': 'restart',
      'confirmRestart': true,
    });
    expect(w.recovery['phase'], 'restarting');
    planTurns = [
      {'id': 'after', 'items': []},
    ];
    desktopStatus = {'connected': true};
    await event({'kind': 'status', 'data': desktopStatus});
    await waitFor(() => w.connected && w.turns.lastOrNull?['id'] == 'after');
    expect(w.selected?['id'], 'thread-a');
    expect(w.draft, '断线前草稿');
    expect(writes, isEmpty);
    expect(loginCount, 1);
    expect(w.recovery, isEmpty);
  });

  test('普通设置只保存地址；后续 HTTP 和 SSE 使用登录 Cookie', () async {
    expect(prefs.getString('server'), 'http://127.0.0.1:${server.port}/');
    expect(
      prefs.getKeys().any(
        (key) => prefs.get(key).toString().contains('secret'),
      ),
      isFalse,
    );
    expect(cookieSeen, isTrue);
    expect(w.projects.single['id'], 'project');
  });

  test('Dot 沿用登录 Cookie。普通重同步不影响阅读，账号或能力变更立即释放独立快照', () async {
    const enabled = {
      'kind': 'status',
      'data': {
        'connected': true,
        'dot': {'enabled': true, 'available': true},
      },
    };
    expect(w.dotAvailable, isFalse);
    await event(enabled);
    await waitFor(() => w.dotAvailable);
    expect(dotStreams, isEmpty);
    w.openDot();
    final first = w.dot!..setVisible(true);
    await waitFor(() => first.messages != null);
    expect(dotAuthorized, isTrue);
    expect(first.messages!.single.text, '模拟回复');
    expect(w.turns, isEmpty);
    await event({'kind': 'resync'});
    await event({'kind': 'codex-info-invalidated', 'clear': false});
    await event({
      'kind': 'status',
      'data': {...object(enabled['data']), 'revision': 2},
    });
    await waitFor(() => w.status['revision'] == 2);
    expect(w.dot, same(first));
    expect(dotStreams, hasLength(1));
    await event({'kind': 'codex-info-invalidated', 'clear': true});
    await waitFor(() => w.dot == null);
    expect(first.messages, isNull);
    w.openDot();
    final second = w.dot!..setVisible(true);
    // 本机模拟服务尚未有机会返回第二份快照，此时不能展示旧账号的预览。
    expect(second.messages, isNull);
    await waitFor(() => second.messages != null);
    await event({
      'kind': 'status',
      'data': {
        'connected': true,
        'dot': {'enabled': false, 'available': true},
      },
    });
    await waitFor(() => !w.dotAvailable);
    expect(w.dot, isNull);
    expect(second.messages, isNull);
    await event(enabled);
    await waitFor(() => w.dotAvailable);
    w.openDot();
    w.dot!.setVisible(true);
    expect(w.dot!.messages, isNull);
    expect(streams, hasLength(1));
    expect(w.connected, isTrue);
    expect(loginCount, 1);
    expect(
      prefs.getKeys().any((key) => prefs.get(key).toString().contains('模拟回复')),
      isFalse,
    );
  });

  test('Dot 在同一连接下重开即有预览，刷新等新快照，关闭页面后收到账号变更立即清空', () async {
    const enabled = {
      'kind': 'status',
      'data': {
        'connected': true,
        'dot': {'enabled': true, 'available': true},
      },
    };
    await event(enabled);
    await waitFor(() => w.dotAvailable);
    w.openDot();
    final first = w.dot!..setVisible(true);
    await waitFor(() => !first.syncing);
    expect(first.messages!.single.text, '模拟回复');
    w.closeDot();
    expect(first.messages, isNull);
    expect(dotStreams, hasLength(1));

    // 不让出事件循环，验证在第二条 HTTP 连接尚未到达模拟主机时就能阅读。
    w.openDot();
    final second = w.dot!..setVisible(true);
    expect(second.hasLease, isFalse);
    expect(second.showingCached, isTrue);
    expect(second.messages!.single.text, '模拟回复');
    expect(dotStreams, hasLength(1));
    await waitFor(() => !second.syncing);
    expect(second.showingCached, isFalse);
    second.refresh();
    expect(second.showingCached, isTrue);
    expect(second.messages!.single.text, '模拟回复');
    await waitFor(() => !second.syncing);
    expect(dotStreams, hasLength(3));
    w.closeDot();
    // 用同一主事件流的下一条状态作为屏障，确保先处理完 clear 通知。
    await event({'kind': 'codex-info-invalidated', 'clear': true});
    await event({
      'kind': 'status',
      'data': {...object(enabled['data']), 'revision': 99},
    });
    await waitFor(() => w.status['revision'] == 99);
    w.openDot();
    final third = w.dot!..setVisible(true);
    expect(third.messages, isNull);
    await waitFor(() => !third.syncing);
    expect(third.messages!.single.text, '模拟回复');
    expect(
      prefs.getKeys().any((key) => prefs.get(key).toString().contains('模拟回复')),
      isFalse,
    );
  });

  const asyncItem = {
    'id': 'async-q',
    'type': 'agentMessage',
    'delivery': 'async',
    'phase': 'final_answer',
    'text': '请补充示例',
    'questions': [
      {'title': '输入了什么？', 'options': null},
    ],
  };

  test('异步提问和同轮回复实时更新未打开的会话，不在列表保存题干', () async {
    Future<void> complete(Json item, {String turn = 'turn'}) => event({
      'kind': 'protocol',
      'method': 'item/completed',
      'params': {'threadId': 'thread-a', 'turnId': turn, 'item': item},
    });
    await event({
      'kind': 'protocol',
      'method': 'turn/started',
      'params': {
        'threadId': 'thread-a',
        'turn': {'id': 'turn', 'status': 'inProgress'},
      },
    });
    ThreadPhase phase() => w.indicatorFor(w.threads.single).phase;
    await waitFor(() => phase() == ThreadPhase.running);
    await complete(asyncItem);
    await waitFor(() => phase() == ThreadPhase.input);
    expect(w.threads.toString(), isNot(contains('输入了什么')));
    expect(w.requests, isEmpty);
    const answer = {'id': 'a', 'type': 'userMessage'};
    await complete(answer, turn: 'old');
    await complete({
      'type': 'agentMessage',
      'id': 'progress',
      'phase': 'commentary',
    });
    await Future<void>.delayed(const Duration(milliseconds: 40));
    expect(phase(), ThreadPhase.input);
    await complete(answer);
    await waitFor(() => phase() == ThreadPhase.running);
  });

  test('打开会话期间收到异步题目，仍用详情确认的执行轮次回复', () async {
    planTurns = [
      {'id': 'turn', 'status': 'inProgress', 'items': <Json>[]},
    ];
    detailDelay = true;
    final opening = w.select('thread-a');
    await event({
      'kind': 'protocol',
      'method': 'item/completed',
      'params': {'threadId': 'thread-a', 'turnId': 'turn', 'item': asyncItem},
    });
    await waitFor(() => w.asyncQuestion != null);
    await opening;
    await w.send(message: '示例');
    expect(writes.single['expectedTurnId'], 'turn');
  });

  test('首次读取失败后，工具进度保留列表中的待回复，桌面回答才清除', () async {
    Future<void> complete(Json item) => event({
      'kind': 'protocol',
      'method': 'item/completed',
      'params': {'threadId': 'thread-a', 'turnId': 'turn', 'item': item},
    });
    String label() => w.indicatorFor(w.threads.single).label;

    // 提问发生在打开会话之前，列表只有题目编号。首次加载失败后，正文里没有原题。
    await complete(asyncItem);
    await waitFor(() => label() == '待回复');
    detailFails = true;
    await w.select('thread-a');
    expect(w.detailError, isNotEmpty);
    expect(label(), '待回复');

    // 进度消息可以创建本地轮次，但它只是一条增量，不能证明先前的问题已答。
    await complete({'type': 'commandExecution', 'id': 'tool'});
    await waitFor(() => w.turns.isNotEmpty);
    expect(label(), '待回复');
    await complete({'type': 'userMessage', 'id': 'desktop-answer'});
    await waitFor(() => label() == '执行中');
  });

  test('再次刷新期间和读取失败后保留待回复，收到桌面回复后移除', () async {
    planTurns = [
      {
        'id': 'turn',
        'status': 'inProgress',
        'items': [asyncItem],
      },
    ];
    await w.select('thread-a');
    // 取侧栏实际使用的列表行。保留待办只用于显示，详情读取失败时仍禁止发送。
    String label() => w.indicatorFor(w.threads.single).label;
    expect(label(), '待回复');
    detailFails = true;
    final reading = w.refreshDetail();
    final loadingLabel = label();
    await reading;
    expect(w.detailError, isNotEmpty);
    expect(w.canCompose, isFalse);
    expect(loadingLabel, '待回复');
    expect(label(), '待回复');

    // 详情仍不可用时，同一轮的实时回复也必须清掉旧题，不能一直沿用缓存。
    await event({
      'kind': 'protocol',
      'method': 'item/completed',
      'params': {
        'threadId': 'thread-a',
        'turnId': 'turn',
        'item': {'type': 'userMessage', 'id': 'desktop-answer'},
      },
    });
    await waitFor(() => w.asyncQuestion == null);
    expect(label(), '执行中');
  });

  test('恢复连接后先校准待回复问题，避免再次提交断线时桌面已答的题目', () async {
    planTurns = [
      {
        'id': 'turn',
        'status': 'inProgress',
        'items': [asyncItem],
      },
    ];
    await w.select('thread-a');
    Future<void> connection(bool connected) => event({
      'kind': 'status',
      'data': {'connected': connected},
    });
    await connection(false);
    await waitFor(() => !w.connected);
    detailDelay = true;
    planTurns!.single['items'] = [
      asyncItem,
      {'type': 'userMessage', 'id': 'desktop-answer'},
    ];
    await connection(true);
    await waitFor(() => w.connected);
    expect(w.canCompose, isFalse);
    await waitFor(() => !w.loadingDetail);
    expect(w.asyncQuestion, isNull);
    expect(writes, isEmpty);
  });

  test('详情恢复异步问题，快捷回复沿用同轮发送且保留同文草稿', () async {
    planTurns = [
      {
        'id': 'turn',
        'status': 'inProgress',
        'items': [asyncItem],
      },
    ];
    await w.select('thread-a');
    expect(w.asyncQuestion?['id'], 'async-q');
    expect(w.indicatorFor(w.selected!).phase, ThreadPhase.input);
    w.setDraft('123');
    await w.send(message: '123');
    expect(writes.single['expectedTurnId'], 'turn');
    expect(writes.single['text'], '123');
    expect(w.draft, '123');
    expect(w.asyncQuestion, isNull);
    await w.refreshDetail();
    expect(w.indicatorFor(w.selected!).phase, ThreadPhase.running);
    expect(w.asyncQuestion, isNull);
  });

  test('只写草稿保留待回复，同一会话直接发送普通消息会结束整组待回复', () async {
    planTurns = [
      {
        'id': 'turn',
        'status': 'inProgress',
        'items': [
          {
            ...asyncItem,
            'questions': [
              {'title': '输入了什么？'},
              {'title': '用的什么设备？'},
            ],
          },
        ],
      },
    ];
    await w.select('thread-a');
    w.setDraft('先看看其他页面');
    expect(w.indicatorFor(w.selected!).label, '待回复');
    // 和表单快捷回复不同，这里使用底部输入框，消息内容也没有回答任何一道题。
    await w.send();
    expect(writes.single['text'], '先看看其他页面');
    expect(w.asyncQuestion, isNull);
    await w.refreshDetail();
    expect(w.indicatorFor(w.selected!).phase, ThreadPhase.running);
  });

  test('普通异步通知不产生待办，原生审批优先，新一轮和最终答复不沿用旧题', () async {
    await w.select('thread-a');
    const notification = {
      'type': 'agentMessage',
      'id': 'notice',
      'delivery': 'async',
      'phase': 'final_answer',
      'text': '需要说明的情况',
    };
    final turn = w.turns.single;
    turn['status'] = 'inProgress';
    turn['items'] = [notification];
    expect(w.asyncQuestion, isNull);
    turn['items'] = [asyncItem, notification];
    expect(w.asyncQuestion?['id'], 'async-q');
    w.requests = [
      {
        'threadId': 'thread-a',
        'method': 'item/commandExecution/requestApproval',
      },
    ];
    expect(w.asyncQuestion, isNull);
    expect(w.indicatorFor(w.selected!).phase, ThreadPhase.approval);
    w.requests.clear();
    turn['items'] = [
      asyncItem,
      {'type': 'agentMessage', 'id': 'done', 'phase': 'final_answer'},
    ];
    expect(w.asyncQuestion, isNull);
    turn['items'] = [asyncItem];
    w.selected = {...w.selected!, 'activeTurnId': 'new'};
    expect(w.asyncQuestion, isNull);
  });

  test('未打开会话的完成事件更新侧栏和未读，重新打开不自动清除', () async {
    final record = ThreadReadStore(prefs);
    record.observe(w.address, 'thread-a', 'old-completion');
    await event({
      'kind': 'protocol',
      'method': 'turn/started',
      'params': {
        'threadId': 'thread-a',
        'turn': {'id': 'new-completion', 'status': 'inProgress'},
      },
    });
    await waitFor(() => w.threads.single['activeTurnId'] == 'new-completion');
    expect(w.indicatorFor(w.threads.single).phase, ThreadPhase.running);
    await event({
      'kind': 'protocol',
      'method': 'turn/completed',
      'params': {
        'threadId': 'thread-a',
        'turn': {'id': 'new-completion', 'status': 'completed'},
      },
    });
    await waitFor(() => w.unread({'id': 'thread-a'}));
    expect(w.indicatorFor(w.threads.single).phase, ThreadPhase.completed);
    await w.select('thread-a');
    expect(w.unread({'id': 'thread-a'}), isTrue);
    w.markResultVisible('thread-a', 'new-completion');
    expect(
      w.unread({'id': 'thread-a'}),
      isTrue,
      reason: '尚未读到对应轮次的正文，不能仅凭选中消除蓝点',
    );
    expect(record.unread('another-host', 'thread-a'), isFalse);
  });

  test('旧完成事件不能覆盖新一轮的执行状态', () async {
    await event({
      'kind': 'protocol',
      'method': 'turn/started',
      'params': {
        'threadId': 'thread-a',
        'turn': {'id': 'new-running', 'status': 'inProgress'},
      },
    });
    await waitFor(() => w.threads.single['activeTurnId'] == 'new-running');
    await event({
      'kind': 'protocol',
      'method': 'turn/completed',
      'params': {
        'threadId': 'thread-a',
        'turn': {'id': 'old-finished', 'status': 'completed'},
      },
    });
    await Future<void>.delayed(const Duration(milliseconds: 40));
    expect(w.threads.single['activeTurnId'], 'new-running');
    expect(w.indicatorFor(w.threads.single).phase, ThreadPhase.running);
    expect(w.unread(w.threads.single), isFalse);
  });
  test('带 Token 的链接优先于旧口令，登录与安全存储使用提取结果', () async {
    const token = ' 中文 &+?#%= /2026 ';
    final encoded = Uri(queryParameters: {'token': token}).query;
    final reopened = Workbench(prefs);
    addTearDown(reopened.dispose);
    await reopened.login('http://127.0.0.1:${server.port}/#$encoded', '旧口令');
    expect(reopened.ready, isTrue);
    expect(loginTokens.last, token);
    expect(reopened.address, 'http://127.0.0.1:${server.port}/');
    final saved = object(
      jsonDecode(
        (await const FlutterSecureStorage().read(key: 'last-connection'))!,
      ),
    );
    expect(saved['token'], token);
    expect(saved['address'], reopened.address);
    expect(prefs.getString('server'), reopened.address);
  });
  test('成功登录后在安全存储保留最后一次连接供下次启动使用', () async {
    final saved = await const FlutterSecureStorage().read(
      key: 'last-connection',
    );
    expect(saved, isNotNull, reason: '重新启动前需要持久化上次成功使用的地址和 Token');
    final connection = object(jsonDecode(saved!));
    expect(connection['address'], w.address);
    expect(connection['token'], 'secret');
    expect(
      prefs.getKeys().any(
        (key) => prefs.get(key).toString().contains('secret'),
      ),
      isFalse,
    );
  });
  test('重新启动自动使用上次连接，重复初始化不会再次登录', () async {
    final reopened = Workbench(prefs);
    addTearDown(reopened.dispose);
    await reopened.initialize();
    await waitFor(() => reopened.connected);
    expect(reopened.ready, isTrue);
    expect(reopened.address, w.address);
    expect(loginTokens, ['secret', 'secret']);
    await reopened.initialize();
    expect(loginCount, 2);
    expect(writes, isEmpty);
  });
  test('普通会话过期自动复用 Token，保留当前会话和草稿', () async {
    await w.select('thread-a');
    w.setDraft('保留我的草稿');
    rejectNextStatus = true;
    await w.refreshAll();
    await waitFor(
      () => w.connected && !w.loginBusy && w.selected?['id'] == 'thread-a',
    );
    expect(loginCount, 2);
    expect(loginTokens.last, 'secret');
    expect(w.draft, '保留我的草稿');
    expect(writes, isEmpty);
  });
  test('Token 明确失效才停止自动登录并要求重新输入', () async {
    rejectLogin = true;
    final reopened = Workbench(prefs);
    addTearDown(reopened.dispose);
    await reopened.initialize();
    expect(reopened.ready, isFalse);
    expect(reopened.restoring, isFalse);
    expect(reopened.error, contains('Token 已失效'));
    expect(reopened.rememberedToken, isEmpty);
    expect(
      await const FlutterSecureStorage().read(key: 'last-connection'),
      isNull,
    );
    expect(loginCount, 2);
  });
  test('手动切换可立即打开表单，错误的新 Token 不覆盖上次成功连接', () async {
    w.changeConnection();
    expect(w.ready, isFalse);
    expect(w.restoring, isFalse);
    expect(w.rememberedToken, 'secret');
    rejectLogin = true;
    await w.login(w.address, '输入错误的新 Token');
    final saved = object(
      jsonDecode(
        (await const FlutterSecureStorage().read(key: 'last-connection'))!,
      ),
    );
    expect(saved['token'], 'secret');
  });
  test('地址不可达时显示连接表单但保留 Token，便于网络恢复后重试', () async {
    final offline = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final address = 'http://127.0.0.1:${offline.port}/';
    await offline.close(force: true);
    await const FlutterSecureStorage().write(
      key: 'last-connection',
      value: jsonEncode({'address': address, 'token': 'secret'}),
    );
    final reopened = Workbench(prefs);
    addTearDown(reopened.dispose);
    await reopened.initialize();
    expect(reopened.ready, isFalse);
    expect(reopened.restoring, isFalse);
    expect(reopened.error, isNotEmpty);
    expect(reopened.rememberedToken, 'secret');
    expect(
      await const FlutterSecureStorage().read(key: 'last-connection'),
      isNotNull,
    );
  });
  test('主动退出保留全部主机信息，重启不自动登录，手动选择仍可重连', () async {
    await const ConnectionStore().save(
      const ConnectionCredentials(
        'http://company:3210/',
        'company-token',
        name: '公司电脑',
      ),
    );
    await w.logout();
    expect(w.ready, isFalse);
    expect(w.rememberedToken, isEmpty);
    expect(w.hosts, hasLength(2));
    expect(
      await const FlutterSecureStorage().read(key: 'last-connection'),
      isNull,
    );
    final reopened = Workbench(prefs);
    addTearDown(reopened.dispose);
    await reopened.initialize();
    expect(reopened.ready, isFalse);
    expect(reopened.hosts, hasLength(2));
    expect(reopened.hosts.last.name, '公司电脑');
    expect(reopened.hosts.last.token, 'company-token');
    expect(loginCount, 1);
    await reopened.connectHost(reopened.hosts.first);
    expect(reopened.ready, isTrue);
    expect(reopened.rememberedToken, 'secret');
    expect(loginCount, 2);
  });

  test('主机验证失败保留当前连接、会话与草稿，也不写入错误口令', () async {
    await w.select('thread-a');
    w.setDraft('当前主机的草稿');
    final previousApi = w.api;
    rejectLogin = true;
    await expectLater(
      w.connectHost(ConnectionCredentials(w.address, '错误口令', name: '家里电脑')),
      throwsA(isA<ApiException>()),
    );
    expect(w.ready, isTrue);
    expect(w.api, same(previousApi));
    expect(w.selected?['id'], 'thread-a');
    expect(w.draft, '当前主机的草稿');
    expect(w.hostBusy, isFalse);
    expect((await const ConnectionStore().read())!.token, 'secret');
    expect(writes, isEmpty);
  });

  test('旧主机不返回注销响应时，本机退出立即完成且列表仍保留', () async {
    final received = Completer<void>(),
        release = Completer<void>(),
        finished = Completer<void>();
    final blocked = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    blocked.listen((request) async {
      received.complete();
      await release.future;
      request.response.write('{}');
      await request.response.close();
      finished.complete();
    });
    final exiting = Workbench(prefs)
      ..ready = true
      ..address = w.address
      ..api = RemoteApi(Uri.parse('http://127.0.0.1:${blocked.port}/'));
    addTearDown(() async {
      if (!release.isCompleted) release.complete();
      exiting.dispose();
      await blocked.close(force: true);
    });
    await exiting.logout().timeout(const Duration(seconds: 1));
    await received.future.timeout(const Duration(seconds: 1));
    expect(exiting.ready, isFalse);
    expect(exiting.api, isNull);
    expect(exiting.hosts.single.token, 'secret');
    expect(release.isCompleted, isFalse, reason: '注销尚未响应时，退出操作已经返回');
    release.complete();
    await finished.future.timeout(const Duration(seconds: 1));
  });

  test('保存备注复用验证 Cookie，删除当前主机后不再自动登录', () async {
    final host = ConnectionCredentials(w.address, 'secret', name: '家里电脑');
    await w.connectHost(host);
    await waitFor(() => w.connected);
    expect(loginCount, 2, reason: '一次切换只认证一次，后续请求复用验证得到的 Cookie');
    expect(w.hosts.single.name, '家里电脑');
    expect(w.hostLabel, '家里电脑');
    expect(cookieSeen, isTrue);
    await w.deleteHost(host);
    expect(w.ready, isFalse);
    expect(w.hosts, isEmpty);
    expect(w.address, isEmpty);
    final reopened = Workbench(prefs);
    addTearDown(reopened.dispose);
    await reopened.initialize();
    expect(reopened.ready, isFalse);
    expect(reopened.hosts, isEmpty);
    expect(loginCount, 2);
  });

  test('扫码先读取已认证主机名，已有备注优先，状态验证失败不切断当前会话', () async {
    await w.connectHost(
      ConnectionCredentials(w.address, 'secret'),
      useHostName: true,
    );
    expect(w.hostLabel, '测试电脑');
    await w.connectHost(
      ConnectionCredentials(w.address, 'secret', name: '自定义备注'),
      useHostName: true,
    );
    expect(w.hostLabel, '自定义备注');
    await w.select('thread-a');
    w.setDraft('保留当前草稿');
    final currentApi = w.api;
    rejectNextStatus = true;
    await expectLater(
      w.connectHost(
        ConnectionCredentials('http://localhost:${server.port}/', 'new-secret'),
        useHostName: true,
      ),
      throwsA(isA<ApiException>()),
    );
    expect(w.api, same(currentApi));
    expect(w.hostLabel, '自定义备注');
    expect(w.draft, '保留当前草稿');
    expect(w.hosts, hasLength(1));
  });

  test('多主机切换与重启保留列表，草稿按主机隔离', () async {
    // 同一个测试服务的两种回环地址模拟两台主机，不访问真实个人服务。
    final first = ConnectionCredentials(w.address, 'secret', name: '家里电脑');
    final second = ConnectionCredentials(
      'http://localhost:${server.port}/',
      'company-secret',
      name: '公司电脑',
    );
    await w.connectHost(first);
    await w.select('thread-a');
    w.setDraft('家里的草稿');
    await w.connectHost(second);
    await w.select('thread-a');
    expect(w.draft, isEmpty);
    w.setDraft('公司的草稿');
    expect(w.hosts, hasLength(2));
    expect(w.hostLabel, '公司电脑');
    await w.connectHost(first);
    await w.select('thread-a');
    expect(w.draft, '家里的草稿');
    final reopened = Workbench(prefs);
    addTearDown(reopened.dispose);
    await reopened.initialize();
    expect(reopened.ready, isTrue);
    expect(reopened.hosts, hasLength(2));
    expect(reopened.hostLabel, '家里电脑');
    expect(
      prefs.getKeys().any(
        (key) => prefs.get(key).toString().contains('company-secret'),
      ),
      isFalse,
    );
    await w.deleteHost(second);
    expect(w.ready, isTrue);
    expect(w.hosts.single.name, '家里电脑');
    expect(writes, isEmpty);
  });
  test('未知结果保留草稿和编号，连续点击不会重发；查询确认后清除', () async {
    await w.select('thread-a');
    w.setDraft('修改代码');
    sendUnknown = true;
    await w.send();
    await w.send();
    expect(writes.length, 1);
    expect(w.draft, '修改代码');
    expect(w.pending('thread-a')?['id'], operationId);
    expect(
      prefs.getKeys().any(
        (k) =>
            k.endsWith('operations') &&
            prefs.getString(k)!.contains(operationId),
      ),
      isTrue,
    );
    await w.query(w.operations.single);
    expect(w.operations, isEmpty);
    expect(w.draft, isEmpty);
    expect(writes.length, 1);
  });
  test('旧会话慢响应不会覆盖切换后的会话或草稿', () async {
    detailDelay = true;
    final previous = w.select('thread-a');
    await Future<void>.delayed(const Duration(milliseconds: 20));
    await w.select('thread-b');
    w.setDraft('会话 B 草稿');
    await previous;
    expect(w.selected?['id'], 'thread-b');
    expect(w.draft, '会话 B 草稿');
  });

  test('首次详情返回时保留正在生成的文字并补齐历史', () async {
    detailDelay = true;
    final loading = w.select('thread-a');
    await Future<void>.delayed(const Duration(milliseconds: 20));
    await event({
      'kind': 'protocol',
      'method': 'item/agentMessage/delta',
      'params': {
        'threadId': 'thread-a',
        'turnId': 'live',
        'itemId': 'message',
        'delta': '正在生成',
      },
    });
    await waitFor(() => w.turns.any((t) => t['id'] == 'live'));
    await loading;
    expect(w.turns.map((turn) => turn['id']), containsAll(['turn', 'live']));
    expect(objects(w.turns.last['items']).single['text'], '正在生成');
  });

  test('发送回执先到时，紧接着发送的消息使用当前轮次', () async {
    await w.select('thread-a');
    w.setDraft('开始执行');
    await w.send();
    w.setDraft('补充一条要求');
    await w.send();
    expect(writes.length, 2);
    expect(writes.first['expectedTurnId'], isNull);
    expect(writes.last['expectedTurnId'], 'turn');
  });

  test('追加回答在历史快照尚未回传时立即显示且不会被旧快照清掉', () async {
    await w.select('thread-a');
    w.selected = {...w.selected!, 'activeTurnId': 'turn', 'status': 'active'};
    w.turns = [
      {
        'id': 'turn',
        'status': 'inProgress',
        'itemsView': 'timeline',
        'items': [
          {
            'id': 'question',
            'type': 'agentMessage',
            'phase': 'commentary',
            'text': '请选择连接协议。',
          },
        ],
      },
    ];
    w.setDraft('http://，默认端口 3210');
    await w.send();
    // 模型可能很久才回显 steer 消息；手机必须展示已接受的本地消息，不能只清空输入框。
    final messages = w.turns
        .expand((turn) => objects(turn['items']))
        .where((item) => item['type'] == 'userMessage');
    expect(
      messages.any((item) => readable(item['content']).contains('默认端口 3210')),
      isTrue,
    );
    await w.refreshDetail();
    expect(
      w.turns
          .expand((turn) => objects(turn['items']))
          .any(
            (item) =>
                item['type'] == 'userMessage' &&
                readable(item['content']).contains('默认端口 3210'),
          ),
      isTrue,
    );
  });

  test('追加立即回显发送中，原生事件先于HTTP返回也只显示一份', () async {
    await w.select('thread-a');
    w.selected = {...w.selected!, 'activeTurnId': 'turn', 'status': 'active'};
    sendGate = Completer<void>();
    w.setDraft('立即追加');
    final sending = w.send();
    await waitFor(() => writes.isNotEmpty);
    expect(objects(w.turns.single['items']).single['localDelivery'], 'sending');
    await event({
      'kind': 'protocol',
      'method': 'item/completed',
      'params': {
        'threadId': 'thread-a',
        'turnId': 'turn',
        'item': {
          'id': 'native-1',
          'type': 'userMessage',
          'content': [
            {'type': 'text', 'text': '立即追加'},
          ],
        },
      },
    });
    await waitFor(
      () =>
          objects(w.turns.single['items'])
              .any((item) => item['id'] == 'native-1'),
    );
    sendGate!.complete();
    await sending;
    expect(objects(w.turns.single['items']), hasLength(1));
    expect(objects(w.turns.single['items']).single['localDelivery'], isNull);
  });

  test('追加回执晚于助手回复仍按发送顺序合并，不移动到答案后面', () async {
    await w.select('thread-a');
    w.selected = {...w.selected!, 'activeTurnId': 'turn', 'status': 'active'};
    w.setDraft('确认');
    await w.send();
    await event({
      'kind': 'protocol',
      'method': 'item/agentMessage/delta',
      'params': {
        'threadId': 'thread-a',
        'turnId': 'turn',
        'itemId': 'response',
        'delta': '继续处理',
      },
    });
    await waitFor(
      () =>
          objects(w.turns.single['items'])
              .any((item) => item['id'] == 'response'),
    );
    expect(objects(w.turns.single['items']).map((item) => item['id']), [
      'native-1',
      'response',
    ]);
    await event({
      'kind': 'protocol',
      'method': 'item/completed',
      'params': {
        'threadId': 'thread-a',
        'turnId': 'turn',
        'item': {
          'id': 'native-1',
          'type': 'userMessage',
          'content': [
            {'type': 'text', 'text': '确认'},
          ],
        },
      },
    });
    await waitFor(
      () => objects(w.turns.single['items']).first['localDelivery'] == null,
    );
    expect(objects(w.turns.single['items']).map((item) => item['id']), [
      'native-1',
      'response',
    ]);
  });

  test('快捷回答发送独立文字，不消耗输入草稿和未发送附件', () async {
    await w.select('thread-a');
    w.setDraft('保留的草稿');
    w.draftAttachments = [
      const OutgoingAttachment(
        id: 'draft-file',
        path: 'not-uploaded.txt',
        name: '草稿文件.txt',
        size: 10,
        image: false,
        mime: 'text/plain',
      ),
    ];
    await w.send(message: 'http://，默认 3210');
    expect(writes.single['text'], 'http://，默认 3210');
    expect(writes.single.containsKey('attachments'), isFalse);
    expect(w.draft, '保留的草稿');
    expect(w.draftAttachments.single.id, 'draft-file');
  });

  test('追加结果未知显示待确认，重复点击不会再发', () async {
    await w.select('thread-a');
    w.selected = {...w.selected!, 'activeTurnId': 'turn', 'status': 'active'};
    sendUnknown = true;
    w.setDraft('未知的追加');
    await w.send();
    expect(objects(w.turns.single['items']).single['localDelivery'], 'unknown');
    await w.send();
    expect(writes, hasLength(1));
    expect(w.draft, '未知的追加');
  });

  test('审批确认前重复点击不会再次提交，私密答案不落盘', () async {
    await w.select('thread-a');
    final request = <String, dynamic>{
      'id': 'approval',
      'threadId': 'thread-a',
      'method': 'item/tool/requestUserInput',
    };
    w.requests = [request];
    const answer = {
      'answers': {
        'q': {
          'answers': ['私密测试答案'],
        },
      },
    };
    await w.respond(request, answer);
    await w.respond(request, answer);
    expect(writes.length, 1);
    expect(w.requestEnabled(request), isFalse);
    expect(
      prefs.getKeys().any(
        (key) => prefs.get(key).toString().contains('私密测试答案'),
      ),
      isFalse,
    );
  });

  test('重新打开客户端恢复待确认操作，登录本身不会补发任务', () async {
    await w.select('thread-a');
    w.setDraft('需要确认的任务');
    sendUnknown = true;
    await w.send();
    final previousId = w.operations.single['id'];
    final reopened = Workbench(prefs);
    await reopened.login(w.address, 'secret');
    expect(reopened.operations.single['id'], previousId);
    expect(writes.length, 1);
    reopened.dispose();
  });
  test('无项目创建不发送占位字段；只读会话不可发送或审批', () async {
    await w.create('');
    expect(writes.single.containsKey('projectId'), isFalse);
    expect(
      object(writes.single['settings'])['approvalsReviewer'],
      'auto_review',
    );
    expect(w.selected?['id'], 'created');
    w.selected = {...thread, 'managed': false};
    w.setDraft('不能发送');
    await w.send();
    expect(writes.length, 1);
    expect(w.canSend, isFalse);
    expect(w.requestEnabled({'threadId': 'thread-a'}), isFalse);
  });
  test('模型强度审核设置发送到主机，以回执实际值显示且不跨会话提交', () async {
    await w.loadSessionOptions();
    await w.create(
      '',
      settings: {
        'model': 'fixture',
        'effort': 'low',
        'approvalsReviewer': 'auto_review',
      },
    );
    expect(writes.single['settings'], {
      'model': 'fixture',
      'effort': 'low',
      'approvalsReviewer': 'auto_review',
    });
    await w.select('thread-a');
    expect(
      await w.updateSessionSettings('thread-a', {
        'model': 'fixture',
        'effort': 'high',
        'approvalsReviewer': 'auto_review',
      }),
      isTrue,
    );
    expect(object(w.selected?['settings'])['approvalsReviewer'], 'user');
    expect(w.notice, contains('主机限制'));
    expect(
      await w.updateSessionSettings('other', {
        'approvalsReviewer': 'auto_review',
      }),
      isFalse,
    );
    expect(writes.length, 2);
    await event({
      'kind': 'protocol',
      'method': 'thread/settings/updated',
      'params': {
        'threadId': 'thread-a',
        'threadSettings': {
          'model': 'desktop',
          'fastMode': true,
          'effort': 'low',
          'approvalsReviewer': 'auto_review',
        },
      },
    });
    await waitFor(() => object(w.selected?['settings'])['model'] == 'desktop');
    expect(object(w.selected?['settings'])['fastMode'], isTrue);
  });
  test('实时 SSE 合并多段中文回复，切到后台立即禁用写入', () async {
    await w.select('thread-a');
    await event({
      'kind': 'protocol',
      'method': 'turn/started',
      'params': {
        'threadId': 'thread-a',
        'turn': {'id': 'live'},
      },
    });
    for (final delta in ['你好', '，安卓']) {
      await event({
        'kind': 'protocol',
        'method': 'item/agentMessage/delta',
        'params': {
          'threadId': 'thread-a',
          'turnId': 'live',
          'itemId': 'message',
          'delta': delta,
        },
      });
    }
    await waitFor(
      () => w.turns.any(
        (t) => objects(t['items']).any((i) => i['text'] == '你好，安卓'),
      ),
    );
    expect(w.active, isTrue);
    w.setForeground(false);
    expect(w.connected, isFalse);
  });
  test('摘要校准保留已收到的正文和工具流式条目', () async {
    planTurns = [
      {
        'id': 'live',
        'status': 'inProgress',
        'itemsView': 'summary',
        'items': <Json>[],
      },
    ];
    await w.select('thread-a');
    await event({
      'kind': 'protocol',
      'method': 'item/agentMessage/delta',
      'params': {
        'threadId': 'thread-a',
        'turnId': 'live',
        'itemId': 'message',
        'delta': '实时正文',
      },
    });
    await event({
      'kind': 'protocol',
      'method': 'item/commandExecution/outputDelta',
      'params': {
        'threadId': 'thread-a',
        'turnId': 'live',
        'itemId': 'tool',
        'delta': '实时日志',
      },
    });
    await waitFor(() => objects(w.turns.last['items']).length == 2);
    await w.refreshDetail();
    expect(
      objects(w.turns.last['items']).map((item) => item['id']),
      containsAll(['message', 'tool']),
    );
    expect(objects(w.turns.last['items']).first['text'], '实时正文');
  });
  test('不同主机和不同会话的草稿分开保存', () async {
    await w.select('thread-a');
    w.setDraft('A 草稿');
    await w.select('thread-b');
    w.setDraft('B 草稿');
    await w.select('thread-a');
    expect(w.draft, 'A 草稿');
    final other = Workbench(prefs)
      ..api = RemoteApi(Uri.parse('http://other-host:3210/'));
    other.ready = true;
    other.selected = {'id': 'thread-a'};
    expect(other.draft, isEmpty);
    other.dispose();
  });
  test('主机路径解析保留 Windows 和 POSIX 目录，拒绝任意协议', () {
    expect(
      hostPath('docs/readme.md', r'D:\work\repo'),
      r'D:\work\repo\docs\readme.md',
    );
    expect(hostPath('../a.png', '/home/user/repo'), '/home/user/a.png');
    expect(hostPath('javascript:alert(1)', r'D:\repo'), isNull);
    expect(() => serverAddress('ftp://host/'), throwsA(isA<ApiException>()));
    expect(
      () => serverAddress('http://user:pass@host/'),
      throwsA(isA<ApiException>()),
    );
  });
}
