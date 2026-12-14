import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:codex_remote/api.dart';
import 'package:codex_remote/attachment_download.dart';
import 'package:codex_remote/attachments.dart';
import 'package:codex_remote/image_preview.dart';
import 'package:codex_remote/workbench.dart';

/// 用真实 HTTP 与原生保存通道替身验证“预览失败仍能下载”、原字节和用户取消行为。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  HttpOverrides.global = null;
  late HttpServer server;
  late Workbench w;
  late Directory cache;
  var cacheIndex = 0;
  var releasedCaches = 0;
  int? largeSize;
  final saves = <Map<Object?, Object?>>[];
  late Completer<bool> saveReply;
  var downloads = 0;
  var cookieSeen = false;
  var failDownload = false;
  var failSave = false;
  final original = Uint8List.fromList(
    utf8.encode('%PDF-1.7\n原始文件内容\u0000\u00ff'),
  );
  const source = AttachmentSource(
    AttachmentKind.local,
    '需求文档',
    path: r'D:\repo\中文 需求.pdf',
  );

  setUp(() async {
    downloads = 0;
    largeSize = null;
    cacheIndex = 0;
    releasedCaches = 0;
    cache = await Directory.systemTemp.createTemp("download-test-");
    cookieSeen = false;
    failDownload = false;
    failSave = false;
    saves.clear();
    saveReply = Completer<bool>();
    SharedPreferences.setMockInitialValues({});
    w = Workbench(await SharedPreferences.getInstance());
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((request) async {
      await request.drain<void>();
      if (request.uri.path == '/api/login') {
        request.response.cookies.add(Cookie('session', 'download-fixture'));
        request.response.headers.contentType = ContentType.json;
        request.response.write('{}');
      } else if (request.uri.path == '/api/files/info') {
        request.response.headers.contentType = ContentType.json;
        request.response.write(
          jsonEncode({'size': largeSize ?? original.length}),
        );
      } else if (request.uri.queryParameters['download'] == '1') {
        downloads++;
        cookieSeen = request.cookies.any((c) => c.value == 'download-fixture');
        expect(request.uri.queryParameters['preview'], isNull);
        expect(request.uri.queryParameters['path'], source.path);
        if (failDownload) {
          request.response.statusCode = 404;
          request.response.headers.contentType = ContentType.json;
          request.response.write(jsonEncode({'error': '文件不存在'}));
        } else {
          request.response.headers.contentType = ContentType.binary;
          if (largeSize != null) {
            expect(request.uri.queryParameters['confirmedSize'], '$largeSize');
            request.response.contentLength = largeSize!;
            var remaining = largeSize!;
            while (remaining > 0) {
              final n = remaining.clamp(0, 65536);
              request.response.add(List<int>.filled(n, 7));
              await request.response.flush();
              remaining -= n;
            }
          } else {
            request.response.add(original);
          }
        }
      } else {
        request.response.statusCode = 415;
        request.response.headers.contentType = ContentType.json;
        request.response.write(jsonEncode({'error': 'PDF 暂不支持预览'}));
      }
      await request.response.close();
    });
    w.api = RemoteApi(Uri.parse('http://127.0.0.1:${server.port}/'));
    await w.api!.json('/api/login', body: {'password': 'fixture'});
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(AttachmentDownload.channel, (call) async {
          if (call.method == 'createDownload') {
            return '${cache.path}/${cacheIndex++}.part';
          }
          if (call.method == 'releaseDownload') {
            final file = File(call.arguments['path'] as String);
            if (await file.exists()) await file.delete();
            releasedCaches++;
            return null;
          }
          expect(call.method, 'save');
          saves.add(Map<Object?, Object?>.from(call.arguments as Map));
          if (failSave) {
            throw PlatformException(code: 'SAVE_FAILED', message: '文件保存失败');
          }
          return saveReply.future;
        });
  });
  tearDown(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(AttachmentDownload.channel, null);
    w.dispose();
    await server.close(force: true);
    await cache.delete(recursive: true);
  });

  Future<void> until(WidgetTester tester, bool Function() done) async {
    for (var i = 0; i < 500 && !done(); i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(milliseconds: 20));
    }
    expect(done(), isTrue);
  }

  Future<void> open(WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: AttachmentPreview(w: w, source: source),
      ),
    );
    await until(
      tester,
      () => find.textContaining('无法预览').evaluate().isNotEmpty,
    );
    expect(find.text('下载'), findsOneWidget);
    expect(find.text('中文 需求.pdf'), findsOneWidget);
  }

  // 提示在 catch 内显示，清理在 finally 中异步执行。过渡动画还可能保留旧的
  // “下载”标签，因此先等每次申请的缓存都释放，再核对磁盘内容及按钮状态。
  Future<void> expectReleased(WidgetTester tester, int expected) async {
    expect(cacheIndex, expected);
    final download = find.descendant(
      of: find.byType(AppBar),
      matching: find.bySubtype<TextButton>(),
    );
    await until(
      tester,
      () =>
          releasedCaches == expected &&
          tester.widget<TextButton>(download).onPressed != null,
    );
    expect(await tester.runAsync(() => cache.list().isEmpty), isTrue);
  }

  testWidgets('不支持预览的 PDF 可下载原始字节，取消不报错且可重试', (tester) async {
    await open(tester);
    await tester.tap(find.text('下载'));
    await until(tester, () => saves.isNotEmpty);
    expect(downloads, 1);
    expect(cookieSeen, isTrue);
    expect(saves.single['name'], '中文 需求.pdf');
    expect(saves.single['mime'], 'application/pdf');
    expect(saves.single['bytes'], isNull);
    expect(
      await tester.runAsync(
        () => File(saves.single['path'] as String).readAsBytes(),
      ),
      orderedEquals(original),
    );
    await tester.tap(find.text('正在下载…'));
    await tester.pump();
    expect(downloads, 1);
    saveReply.complete(false);
    await expectReleased(tester, 1);
    await tester.pumpAndSettle();
    expect(find.text('已保存到所选位置'), findsNothing);
    expect(find.textContaining('下载失败'), findsNothing);
    saveReply = Completer<bool>();
    await tester.tap(find.text('下载'));
    await until(tester, () => saves.length == 2);
    saveReply.complete(true);
    await until(tester, () => find.text('已保存到所选位置').evaluate().isNotEmpty);
    await expectReleased(tester, 2);
    await tester.pumpAndSettle();
    expect(downloads, 2);
    expect(find.text('已保存到所选位置'), findsOneWidget);
    w.api!.close();
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('网络失败不打开保存器，保存失败给出可读提示并恢复按钮', (tester) async {
    await open(tester);
    failDownload = true;
    await tester.tap(find.text('下载'));
    await until(
      tester,
      () => find.textContaining('下载失败').evaluate().isNotEmpty,
    );
    expect(saves, isEmpty);
    await expectReleased(tester, 1);
    await tester.pumpAndSettle();
    expect(find.text('下载'), findsOneWidget);
    // 清理上一条提示，再验证原生保存失败不会泄漏平台异常的内部编号。
    ScaffoldMessenger.of(tester.element(find.byType(Scaffold)))
        .removeCurrentSnackBar();
    failDownload = false;
    failSave = true;
    await tester.tap(find.text('下载'));
    await until(tester, () => find.text('下载失败：文件保存失败').evaluate().isNotEmpty);
    expect(find.textContaining('PlatformException'), findsNothing);
    await expectReleased(tester, 2);
    w.api!.close();
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('大于 20 MiB 先确认，取消不读取正文，再确认才分块下载保存', (tester) async {
    largeSize = 20 * 1024 * 1024 + 123;
    await open(tester);
    await tester.tap(find.text('下载'));
    await until(tester, () => find.text('下载大文件？').evaluate().isNotEmpty);
    expect(downloads, 0);
    expect(cacheIndex, 0);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(saves, isEmpty);
    expect(downloads, 0);
    await tester.tap(find.text('下载'));
    await until(tester, () => find.text('继续下载').evaluate().isNotEmpty);
    await tester.tap(find.text('继续下载'));
    await until(tester, () => saves.isNotEmpty);
    expect(downloads, 1);
    expect(
      await tester.runAsync(
        () => File(saves.single['path'] as String).length(),
      ),
      largeSize,
    );
    saveReply.complete(true);
    await until(tester, () => find.text('已保存到所选位置').evaluate().isNotEmpty);
    await expectReleased(tester, 1);
    w.api!.close();
    await tester.pumpWidget(const SizedBox.shrink());
  });

  test('内联图片直接传递原件字节，系统另存为无需主机缓存路径', () async {
    // Windows 原生通道有两种输入。主机 PDF 走路径，已在内存中的原图走字节。
    // 包含零字节和高位字节，避免误把二进制内容当成字符串处理。
    const inline = AttachmentSource(AttachmentKind.data, '截图', image: true);
    final bytes = Uint8List.fromList([137, 80, 78, 71, 0, 255]);
    saveReply.complete(true);
    final saved = await AttachmentDownload.save(
      inline,
      FilePayload(bytes: bytes, mime: 'image/png', originalSize: bytes.length),
    );
    expect(saved, isTrue);
    expect(saves.single['name'], '截图.png');
    expect(saves.single['mime'], 'image/png');
    expect(saves.single['bytes'], orderedEquals(bytes));
    expect(saves.single.containsKey('path'), isFalse);
    expect(cacheIndex, 0);
    expect(downloads, 0);
  });

  test('文件名保留真实扩展名，内联图片补后缀，拒绝把压缩图保存为原件', () async {
    expect(
      AttachmentDownload.fileName(source, 'application/octet-stream'),
      '中文 需求.pdf',
    );
    const inline = AttachmentSource(AttachmentKind.data, '../图片', image: true);
    expect(AttachmentDownload.fileName(inline, 'image/png'), '.._图片.png');
    await expectLater(
      AttachmentDownload.save(
        source,
        FilePayload(
          bytes: original,
          mime: 'image/jpeg',
          originalSize: original.length,
          compressed: true,
        ),
      ),
      throwsFormatException,
    );
    expect(saves, isEmpty);
  });
}
