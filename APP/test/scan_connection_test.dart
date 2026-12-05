import 'dart:async';

import 'package:codex_remote/api.dart';
import 'package:codex_remote/connection_store.dart';
import 'package:codex_remote/scan_connection.dart';
import 'package:codex_remote/ui/theme/remote_theme.dart';
import 'package:codex_remote/workbench.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 替换工作台的网络边界，验证真实扫码页面的导航、防重复和切换决策。
/// 相机仅输出识别结果，不把平台纹理或测试机的摄像头当成业务成功证据。
class ScanWorkbench extends Workbench {
  ScanWorkbench(super.prefs);
  final attempts = <ConnectionCredentials>[];
  String? replacement;
  bool readHostName = false;
  Object? failure;
  Completer<void>? wait;
  String remembered = '';
  @override
  String get rememberedToken => remembered;

  @override
  Future<void> connectHost(
    ConnectionCredentials host, {
    String? replacingAddress,
    bool useHostName = false,
  }) async {
    attempts.add(host);
    replacement = replacingAddress;
    readHostName = useHostName;
    if (wait != null) await wait!.future;
    if (failure != null) throw failure!;
    address = host.address;
    ready = true;
  }
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  Future<ScanWorkbench> create() async {
    final w = ScanWorkbench(await SharedPreferences.getInstance());
    addTearDown(w.dispose);
    return w;
  }

  Future<void> open(
    WidgetTester tester,
    ScanWorkbench w,
    String link, {
    String? replacingAddress,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        key: UniqueKey(),
        theme: RemoteTheme.build(Brightness.light),
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () => Navigator.of(context).push<bool>(
                MaterialPageRoute(
                  builder: (_) => ConnectionScanPage(
                    workbench: w,
                    replacingAddress: replacingAddress,
                    cameraBuilder: (onDetect) => TextButton(
                      // 模拟同一帧/连续帧多次识别，仍然只允许提交一次。
                      onPressed: () {
                        onDetect(link);
                        onDetect(link);
                      },
                      child: const Text('识别测试二维码'),
                    ),
                  ),
                ),
              ),
              child: const Text('打开扫码'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开扫码'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('识别测试二维码'));
    await tester.pump();
  }

  testWidgets('首次扫码自动连接，只解码一次特殊口令且重复帧仅提交一次', (tester) async {
    final w = await create();
    const token = '  中文口令 &+?#%= /2026  ';
    final fragment = Uri(queryParameters: {'token': token}).query;
    await open(tester, w, 'http://new-host:3210/#$fragment');
    await tester.pumpAndSettle();
    expect(w.attempts, hasLength(1));
    expect(w.attempts.single.address, 'http://new-host:3210/');
    expect(w.attempts.single.token, token);
    expect(w.readHostName, isTrue);
    expect(find.text('扫码添加'), findsNothing);
    expect(find.textContaining(token), findsNothing);
  });

  testWidgets('已连接其他主机时先显示目标，确认后连接，等待中不重复提交', (tester) async {
    final w = await create()
      ..ready = true
      ..address = 'http://old-host:3210/'
      ..wait = Completer<void>();
    await open(tester, w, 'http://new-host:3210/#token=new-secret');
    expect(w.attempts, isEmpty);
    expect(w.address, 'http://old-host:3210/');
    expect(find.text('http://new-host:3210/'), findsOneWidget);
    await tester.tap(find.text('连接并切换'));
    await tester.pump();
    expect(w.attempts, hasLength(1));
    expect(find.text('正在连接主机…'), findsOneWidget);
    expect(
      tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
      isNull,
    );
    w.wait!.complete();
    await tester.pumpAndSettle();
    expect(w.address, 'http://new-host:3210/');
  });

  testWidgets('无效二维码不发请求，可重新扫码或返回手动连接', (tester) async {
    final w = await create();
    await open(tester, w, 'https://example.com/');
    expect(w.attempts, isEmpty);
    expect(find.textContaining('连接二维码'), findsOneWidget);
    await tester.tap(find.text('重新扫码'));
    await tester.pumpAndSettle();
    expect(find.text('识别测试二维码'), findsOneWidget);
    await tester.tap(find.text('返回手动连接'));
    await tester.pumpAndSettle();
    expect(w.attempts, isEmpty);
    expect(find.text('扫码添加'), findsNothing);
  });

  testWidgets('重扫当前相同凭据直接返回，不重新连接；已登录时无效码仍可恢复', (tester) async {
    final w = await create()
      ..ready = true
      ..address = 'http://current-host:3210/'
      ..remembered = 'same-secret';
    await open(tester, w, 'http://current-host:3210/#token=same-secret');
    await tester.pumpAndSettle();
    expect(w.attempts, isEmpty);
    expect(find.text('扫码添加'), findsNothing);
    await open(tester, w, 'https://example.com/');
    await tester.pumpAndSettle();
    expect(w.attempts, isEmpty);
    expect(find.text('重新扫码'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('更新原主机保留备注，失败不改当前连接，可重试', (tester) async {
    final w = await create()
      ..ready = true
      ..address = 'http://old-host:3210/'
      ..hosts = const [
        ConnectionCredentials('http://old-host:3210/', 'old', name: '家里电脑'),
      ]
      ..failure = ApiException('Token 已失效，请重新扫码。', 401);
    await open(
      tester,
      w,
      'http://new-host:3210/#token=new-secret',
      replacingAddress: 'http://old-host:3210/',
    );
    await tester.tap(find.text('连接并切换'));
    await tester.pumpAndSettle();
    expect(w.address, 'http://old-host:3210/');
    expect(w.attempts.single.name, '家里电脑');
    expect(w.replacement, 'http://old-host:3210/');
    expect(find.textContaining('Token 已失效'), findsOneWidget);
    w.failure = null;
    await tester.tap(find.text('重试连接'));
    await tester.pumpAndSettle();
    expect(w.attempts, hasLength(2));
    expect(w.address, 'http://new-host:3210/');
    expect(tester.takeException(), isNull);
  });
}
