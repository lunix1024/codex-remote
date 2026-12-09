import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:codex_remote/api.dart';
import 'package:codex_remote/main.dart';
import 'package:codex_remote/outgoing_attachment.dart';
import 'package:codex_remote/workbench.dart';

/// 使用真实 HTTP 验证文件字节和发送台账，原生选择器仅替换用户交互，不替换上传协议。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  HttpOverrides.global = null;
  late HttpServer server;
  late Directory cache;
  late _Workbench w;
  late List<Json> picked;
  final uploads = <Json>[], sends = <Json>[], releases = <String>[];
  var failUpload = false, unknown = false;
  var ownedByApp = false;
  Completer<void>? uploadGate;

  setUp(() async {
    HttpOverrides.global = null;
    SharedPreferences.setMockInitialValues({});
    cache = await Directory.systemTemp.createTemp('remote-attachments-');
    final file = await File('${cache.path}/说明.pdf')
        .writeAsBytes(utf8.encode('%PDF-测试'));
    picked = [
      {
        'path': file.path,
        'name': '说明.pdf',
        'size': await file.length(),
        'image': false,
        'mime': 'application/pdf',
      },
    ];
    uploads.clear();
    sends.clear();
    releases.clear();
    failUpload = false;
    unknown = false;
    ownedByApp = false;
    uploadGate = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(AttachmentPicker.channel, (call) async {
          if (call.method == 'pick') return picked;
          if (call.method == 'releasePicked') {
            releases.addAll((call.arguments['paths'] as List).cast<String>());
          }
          return null;
        });
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((request) async {
      final path = request.uri.path;
      Json result = {};
      if (path.contains('/attachments/')) {
        final bytes = await request.fold<List<int>>(
          [],
          (all, chunk) => all..addAll(chunk),
        );
        uploads.add({
          'path': path,
          'bytes': bytes,
          'cookie': request.headers.value('cookie'),
        });
        if (uploadGate != null) await uploadGate!.future;
        if (failUpload) {
          request.response.statusCode = 503;
          result = {'error': '测试上传失败'};
        } else {
          result = {
            'attachment': {
              'id': path.split('/').last,
              'threadId': path.split('/')[3],
              'name': request.uri.queryParameters['name'],
              'path': 'D:/runtime/uploads/说明.pdf',
              'image': false,
            },
          };
        }
      } else if (path.endsWith('/send')) {
        final body = object(
          jsonDecode(await utf8.decoder.bind(request).join()),
        );
        sends.add(body);
        result = unknown ? {'status': 'unknown'} : {'turnId': 'turn-result'};
      } else if (path == '/api/login') {
        await request.drain<void>();
        request.response.cookies.add(Cookie('session', 'upload-fixture'));
      } else if (path.startsWith('/api/operations/')) {
        result = {'status': 'completed'};
      }
      request.response.headers.contentType = ContentType.json;
      request.response.write(jsonEncode(result));
      await request.response.close();
    });
    w = _Workbench(await SharedPreferences.getInstance())
      ..api = RemoteApi(Uri.parse('http://127.0.0.1:${server.port}/'))
      ..ready = true
      ..streamConnected = true
      ..status = {'connected': true}
      ..threads = [_thread('a'), _thread('b')];
    await w.api!.json('/api/login', body: {});
    await w.select('a');
  });
  tearDown(() async {
    uploadGate?.complete();
    if (!ownedByApp) w.dispose();
    await server.close(force: true);
    await cache.delete(recursive: true);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(AttachmentPicker.channel, null);
  });

  test('仅附件可发送，失败保留草稿并使用同一编号重试，字节与 Cookie 正确', () async {
    await w.pickAttachments(images: false);
    expect(w.canSend, isTrue);
    failUpload = true;
    await w.send();
    expect(sends, isEmpty);
    expect(w.draftAttachments, hasLength(1));
    expect(w.notice, contains('草稿已保留'));
    failUpload = false;
    await w.send();
    expect(uploads[0]['path'], uploads[1]['path']);
    expect(uploads[1]['bytes'], utf8.encode('%PDF-测试'));
    expect(uploads[1]['cookie'], contains('session=upload-fixture'));
    expect(sends.single['text'], '');
    expect(sends.single['attachments'], hasLength(1));
    expect(w.draftAttachments, isEmpty);
    expect(releases, [picked.single['path']]);
  });

  test('发送结果未知时不能重发，查询确认后才清理附件', () async {
    await w.pickAttachments(images: false);
    w.setDraft('查看这个文件');
    unknown = true;
    await w.send();
    final op = w.operations.single;
    expect(w.draftAttachments, hasLength(1));
    expect(w.draftAttachments.single.uploaded, isNotNull);
    await w.send();
    expect(sends, hasLength(1));
    expect(uploads, hasLength(1));
    await w.query(op);
    expect(w.operations, isEmpty);
    expect(w.draftAttachments, isEmpty);
    expect(w.draft, '');
  });

  test('上传期间切换会话并修改旧草稿，完成回执不会覆盖新附件或自动发送', () async {
    await w.pickAttachments(images: false);
    uploadGate = Completer<void>();
    final sending = w.send();
    for (var i = 0; uploads.isEmpty && i < 100; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(uploads, hasLength(1));
    await w.select('b');
    expect(w.draftAttachments, isEmpty);
    await w.select('a');
    w.removeDraftAttachment(w.draftAttachments.single.id);
    await w.pickAttachments(images: false);
    final replacement = w.draftAttachments.single.id;
    uploadGate!.complete();
    uploadGate = null;
    await sending;
    expect(sends, isEmpty);
    expect(w.draftAttachments.single.id, replacement);
    expect(w.draftAttachments.single.uploaded, isNull);
    await w.select('b');
    await w.select('a');
    expect(w.draftAttachments.single.id, replacement);
  });

  testWidgets('加号菜单可选择文件，卡片可移除，短屏仍能发送', (tester) async {
    tester.view.physicalSize = const Size(360, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    ownedByApp = true;
    await tester.pumpWidget(RemoteApp(workbench: w));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('选择附件'));
    await tester.pumpAndSettle();
    expect(find.text('相册'), findsOneWidget);
    await tester.tap(find.text('文件'));
    await tester.pumpAndSettle();
    expect(find.text('说明.pdf'), findsOneWidget);
    expect(find.textContaining('PDF ·'), findsOneWidget);
    expect(w.canSend, isTrue);
    tester.view.viewInsets = const FakeViewPadding(bottom: 250);
    await tester.pumpAndSettle();
    expect(tester.getBottomRight(find.byTooltip('发送消息')).dy, lessThan(390));
    await tester.tap(find.byTooltip('移除说明.pdf'));
    await tester.pumpAndSettle();
    expect(w.draftAttachments, isEmpty);
    expect(w.canSend, isFalse);
    expect(tester.takeException(), isNull);
    tester.view.resetViewInsets();
    await tester.pumpWidget(const SizedBox.shrink());
  });
}

Json _thread(String id) => {
  'id': id,
  'title': '附件测试',
  'managed': true,
  'controlTarget': 'shared',
  'capabilities': {'send': true, 'steer': true, 'interrupt': true},
};

/// 本测试只关心发送链路，主动忽略列表刷新，避免定时刷新与断网错误干扰断言。
class _Workbench extends Workbench {
  _Workbench(super.prefs);
  @override
  Future<void> refreshDetail() async {}
  @override
  Future<void> loadThreads({bool more = false}) async {}
}
