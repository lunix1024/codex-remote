import 'dart:async';

import 'package:codex_remote/api.dart';
import 'package:codex_remote/codex_info.dart';
import 'package:flutter_test/flutter_test.dart';

/// 用可控 Future 验证身份切换和通知竞态，避免测试访问真实主机或消耗模型额度。
class QuotaApi extends RemoteApi {
  QuotaApi(this.answer) : super(Uri.parse('http://quota-fixture/'));
  Future<Json> Function() answer;
  int calls = 0;

  @override
  Future<Json> json(String path, {Json? body}) {
    expect(path, '/api/codex-info');
    expect(body, isNull);
    calls++;
    return answer();
  }
}

Json quotaFixture({int remaining = 78, int? reset}) => {
  'planType': 'plus',
  'weekly': {
    'limitId': 'codex',
    'remainingPercent': remaining,
    'windowDurationMins': 10080,
    'resetsAt': reset,
  },
  'windows': [],
  'resetCredits': {
    'availableCount': 2,
    'credits': [
      {
        'title': '周额度重置卡',
        'description': '可重置符合条件的额度窗口。',
        'status': 'available',
        'expiresAt': 1900000000,
      },
    ],
  },
  'credits': {'balance': '12.50', 'hasCredits': true, 'unlimited': false},
  'updatedAt': DateTime.now().millisecondsSinceEpoch ~/ 1000,
};

void main() {
  late CodexInfoController info;
  final clients = <QuotaApi>[];
  QuotaApi api(Future<Json> Function() answer) {
    final client = QuotaApi(answer);
    clients.add(client);
    return client;
  }

  setUp(() => info = CodexInfoController(onChanged: () {}));
  tearDown(() {
    info.dispose();
    for (final client in clients) {
      client.close();
    }
    clients.clear();
  });

  test('并发读取共享一个请求，失败保留快照但入口不继续显示旧比例，重试可恢复', () async {
    final pending = Completer<Json>();
    final client = api(() => pending.future);
    info.attach(client);
    info.setConnected(true);
    final first = info.refresh(), second = info.refresh();
    expect(identical(first, second), isTrue);
    expect(client.calls, 1);
    pending.complete(quotaFixture());
    await first;
    expect(info.remaining, 78);
    client.answer = () async => throw ApiException('暂时断网', 503);
    await info.refresh();
    expect(info.remaining, isNull);
    expect(info.snapshot?['weekly']['remainingPercent'], 78);
    expect(info.stale, isTrue);
    expect(info.error, '暂时断网');
    client.answer = () async => quotaFixture(remaining: 20);
    await info.refresh();
    expect(info.remaining, 20);
    expect(info.error, isEmpty);
  });

  test('切换主机或账户时立即撤掉旧数据，延迟响应不能覆盖新身份', () async {
    final old = Completer<Json>();
    info.attach(api(() => old.future));
    info.setConnected(true);
    final oldRead = info.refresh();
    final current = api(() async => quotaFixture(remaining: 42));
    info.attach(current);
    info.setConnected(true);
    await info.refresh();
    old.complete(quotaFixture(remaining: 99));
    await oldRead;
    expect(info.remaining, 42);
    final delayed = Completer<Json>();
    current.answer = () => delayed.future;
    final accountRead = info.refresh();
    info.invalidate(clear: true);
    expect(info.snapshot, isNull);
    current.answer = () async => quotaFixture(remaining: 7);
    await info.refresh();
    delayed.complete(quotaFixture(remaining: 98));
    await accountRead;
    expect(info.remaining, 7);
  });

  test('突发通知合并读取；通知到达时的旧请求不回填，随后读取完整快照', () async {
    final pending = Completer<Json>();
    final client = api(() => pending.future);
    info.attach(client);
    info.setConnected(true);
    final read = info.refresh();
    info.invalidate();
    info.invalidate();
    client.answer = () async => quotaFixture(remaining: 40);
    pending.complete(quotaFixture(remaining: 90));
    await read;
    expect(info.snapshot, isNull);
    await Future<void>.delayed(const Duration(milliseconds: 350));
    expect(client.calls, 2);
    expect(info.remaining, 40);
    expect(info.snapshot?['resetCredits']['availableCount'], 2);
  });

  test('到重置时刻只查询一次，不自行恢复为满额，后台不查询', () async {
    final reset = DateTime.now().millisecondsSinceEpoch ~/ 1000 + 1;
    final client = api(() async => quotaFixture(remaining: 10, reset: reset));
    info.attach(client);
    info.setConnected(true);
    await info.refresh();
    await Future<void>.delayed(const Duration(milliseconds: 1500));
    expect(client.calls, 2);
    expect(info.remaining, 10);
    await Future<void>.delayed(const Duration(milliseconds: 350));
    expect(client.calls, 2);
    info.setForeground(false);
    info.invalidate();
    await info.refresh();
    expect(client.calls, 2);
    info.setForeground(true);
    await Future<void>.delayed(const Duration(milliseconds: 350));
    expect(client.calls, 3);
    info.setConnected(false);
    expect(info.snapshot, isNull);
  });

  test('旧主机不支持接口时给出独立说明，未知周额度不显示为零', () async {
    final client = api(() async => throw ApiException('未知接口', 404));
    info.attach(client);
    info.setConnected(true);
    await info.refresh();
    expect(info.error, contains('更新主机程序'));
    expect(info.remaining, isNull);
    client.answer = () async => {
      ...quotaFixture(),
      'weekly': null,
      'resetCredits': null,
    };
    await info.refresh();
    expect(info.remaining, isNull);
    expect(info.stale, isFalse);
    expect(info.error, isEmpty);
  });
}
