import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' show PointerDeviceKind;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:codex_remote/api.dart';
import 'package:codex_remote/attachment_download.dart';
import 'package:codex_remote/attachment_actions.dart';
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
  var previews = 0;
  var sourceReads = 0;
  var oldHost = false;
  final launched = <Uri>[];
  const launcher = MethodChannel('plugins.flutter.io/url_launcher');
  var cookieSeen = false;
  Completer<void>? holdDownload;
  var failDownload = false;
  var failSave = false;
  final pdf = Uint8List.fromList(utf8.encode('%PDF-1.7\n原始文件内容\u0000\u00ff'));
  const document = AttachmentSource(
    AttachmentKind.local,
    '需求文档',
    path: r'D:\repo\中文 需求.pdf',
  );

  late Uint8List original;
  late AttachmentSource source;
  setUp(() async {
    original = pdf;
    source = document;
    downloads = previews = sourceReads = 0;
    oldHost = false;
    launched.clear();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(launcher, (call) async {
          expect(call.method, 'launch');
          launched.add(Uri.parse(call.arguments['url'] as String));
          return true;
        });
    largeSize = null;
    cacheIndex = 0;
    releasedCaches = 0;
    cache = await Directory.systemTemp.createTemp("download-test-");
    cookieSeen = false;
    holdDownload = null;
    failDownload = false;
    failSave = false;
    saves.clear();
    saveReply = Completer<bool>();
    SharedPreferences.setMockInitialValues({});
    w = Workbench(await SharedPreferences.getInstance());
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((request) async {
      final body = await utf8.decoder.bind(request).join();
      if (request.uri.path == '/api/login') {
        request.response.cookies.add(Cookie('session', 'download-fixture'));
        request.response.headers.contentType = ContentType.json;
        request.response.write('{}');
      } else if (request.uri.path == '/api/files/preview') {
        previews++;
        expect(request.method, 'POST');
        expect(request.cookies.single.value, 'download-fixture');
        expect(jsonDecode(body), {'path': source.path});
        request.response.headers.contentType = ContentType.json;
        if (oldHost) request.response.statusCode = 404;
        request.response.write(
          jsonEncode(
            oldHost
                ? {'error': '接口不存在'}
                : {'ticket': 'a' * 43, 'url': 'https://other.invalid'},
          ),
        );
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
            // 故意使用分块响应，不返回 Content-Length，验证能沿用文件信息里的总大小。
            if (holdDownload != null) {
              request.response.bufferOutput = false;
              request.response.add(original.sublist(0, 1024));
              await request.response.flush();
              await holdDownload!.future;
              request.response.add(original.sublist(1024));
            } else {
              request.response.add(original);
            }
          }
        }
      } else if (source.path!.endsWith('.html')) {
        sourceReads++;
        if (original.length > 1024 * 1024) {
          request.response.statusCode = 413;
          request.response.headers.contentType = ContentType.json;
          request.response.write(jsonEncode({'error': '文本超过 1 MiB'}));
        } else {
          request.response.headers.contentType = ContentType.text;
          request.response.add(original);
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
        .setMockMethodCallHandler(launcher, null);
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
    if (source.path!.endsWith('.html')) {
      await until(
        tester,
        () => find.textContaining('HTML 网页 ·').evaluate().isNotEmpty,
      );
    } else {
      await until(
        tester,
        () => find.textContaining('暂不支持预览').evaluate().isNotEmpty,
      );
      expect(find.text('下载原件'), findsOneWidget);
    }
    // 所有文件都只保留底部的下载入口，顶部只展示文件名和信息。
    expect(
      find.descendant(
        of: find.byType(AppBar),
        matching: find.textContaining('下载'),
      ),
      findsNothing,
    );
    expect(
      find.descendant(
        of: find.byType(AttachmentActions),
        matching: find.text('下载原件'),
      ),
      findsOneWidget,
    );
    expect(find.text('重试'), findsNothing);
    expect(find.text(source.path!.split('\\').last), findsOneWidget);
  }

  // 提示在 catch 内显示，清理在 finally 中异步执行。过渡动画还可能保留旧的
  // “下载”标签，因此先等每次申请的缓存都释放，再核对磁盘内容及按钮状态。
  Future<void> expectReleased(WidgetTester tester, int expected) async {
    expect(cacheIndex, expected);
    await until(
      tester,
      () =>
          releasedCaches == expected && find.text('下载原件').evaluate().isNotEmpty,
    );
    expect(await tester.runAsync(() => cache.list().isEmpty), isTrue);
  }

  testWidgets(
    '大网页不自动拉取源码，点击后在主机同源预览，下载独立保存原件',
    (tester) async {
      final desktop = defaultTargetPlatform == TargetPlatform.windows;
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = desktop
          ? const Size(1280, 720)
          : const Size(360, 780);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      source = const AttachmentSource(
        AttachmentKind.local,
        '网页',
        path: r'D:\repo\regulation-walkthrough.html',
      );
      original = Uint8List.fromList(
        utf8.encode('<!doctype html>${'x' * 1048576}'),
      );
      await open(tester);
      expect(downloads, 0);
      expect(find.text('重试'), findsNothing);
      expect(sourceReads, 0);
      expect(previews, 0);
      expect(find.text('查看源码'), findsNothing);
      await tester.tap(
        find.text('在浏览器中预览'),
        kind: desktop ? PointerDeviceKind.mouse : PointerDeviceKind.touch,
      );
      await until(tester, () => launched.isNotEmpty);
      expect(
        launched.single,
        w.api!.base.resolve('/api/files/preview#${'a' * 43}'),
      );
      expect(downloads, 0);
      expect(previews, 1);
      final download = find.text('下载原件');
      if (desktop) {
        // 宽屏用键盘启动，打开系统选择器期间再次点击下载，不应重复申请缓存。
        Focus.of(tester.element(download)).requestFocus();
        await tester.pump();
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      } else {
        await tester.tap(download);
      }
      await until(tester, () => saves.isNotEmpty);
      if (desktop) {
        await tester.tap(find.text('请选择保存位置'), kind: PointerDeviceKind.mouse);
        await tester.pump();
        expect(cacheIndex, 1);
      }
      expect(downloads, 1);
      expect(saves.single['name'], 'regulation-walkthrough.html');
      expect(
        await tester.runAsync(
          () => File(saves.single['path'] as String).length(),
        ),
        original.length,
      );
      saveReply.complete(true);
      await until(tester, () => releasedCaches == 1);
      w.api!.close();
      await tester.pumpWidget(const SizedBox.shrink());
    },
    variant: TargetPlatformVariant({
      TargetPlatform.android,
      TargetPlatform.windows,
    }),
  );

  testWidgets('旧主机不支持网页预览时仍可以下载和查看小文件源码', (tester) async {
    source = const AttachmentSource(
      AttachmentKind.local,
      '网页',
      path: r'D:\repo\page.html',
    );
    oldHost = true;
    original = Uint8List.fromList(utf8.encode('<h1>网页源码</h1>'));
    await open(tester);
    await tester.tap(find.text('在浏览器中预览'));
    await until(tester, () => find.textContaining('更新').evaluate().isNotEmpty);
    expect(launched, isEmpty);
    expect(find.text('下载原件'), findsOneWidget);
    await tester.tap(find.text('查看源码'));
    await until(
      tester,
      () => find.byType(SelectableText).evaluate().isNotEmpty,
    );
    expect(
      tester.widget<SelectableText>(find.byType(SelectableText)).data,
      '<h1>网页源码</h1>',
    );
    expect(sourceReads, 1);
    expect(find.text('在浏览器中预览'), findsOneWidget);
    expect(find.text('下载原件'), findsOneWidget);
    await tester.tap(find.text('收起源码'));
    await tester.pumpAndSettle();
    expect(find.byType(SelectableText), findsNothing);
    expect(launched, isEmpty);
    w.api!.close();
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('超过 20 MiB 的 HTML 仅提示下载，取消确认不传输正文', (tester) async {
    source = const AttachmentSource(
      AttachmentKind.local,
      '网页',
      path: r'D:\repo\large.html',
    );
    largeSize = 20 * 1024 * 1024 + 1;
    await open(tester);
    expect(find.text('在浏览器中预览'), findsNothing);
    expect(find.text('查看源码'), findsNothing);
    await tester.tap(find.text('下载原件'));
    await until(tester, () => find.text('下载大文件？').evaluate().isNotEmpty);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(downloads + previews + sourceReads, 0);
    w.api!.close();
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('分块下载显示实际字节和百分比，保存完成前不提示成功', (tester) async {
    original = Uint8List(4096);
    final gate = holdDownload = Completer<void>();
    addTearDown(() {
      if (!gate.isCompleted) gate.complete();
    });
    await open(tester);
    await tester.tap(find.text('下载原件'));
    await until(tester, () => find.text('25%').evaluate().isNotEmpty);
    expect(find.text('1.0 KiB / 4.0 KiB'), findsOneWidget);
    expect(
      tester
          .widget<LinearProgressIndicator>(find.byType(LinearProgressIndicator))
          .value,
      .25,
    );
    expect(saves, isEmpty);
    gate.complete();
    await until(tester, () => saves.isNotEmpty);
    expect(find.text('100%'), findsOneWidget);
    expect(find.text('4.0 KiB / 4.0 KiB'), findsOneWidget);
    expect(find.text('已保存到所选位置'), findsNothing);
    saveReply.complete(true);
    await expectReleased(tester, 1);
    w.api!.close();
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('不支持预览的 PDF 可下载原始字节，取消不报错且可重试', (tester) async {
    await open(tester);
    await tester.tap(find.text('下载原件'));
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
    await tester.tap(find.text('请选择保存位置'));
    await tester.pump();
    expect(downloads, 1);
    saveReply.complete(false);
    await expectReleased(tester, 1);
    await tester.pumpAndSettle();
    expect(find.text('已保存到所选位置'), findsNothing);
    expect(find.textContaining('下载失败'), findsNothing);
    saveReply = Completer<bool>();
    await tester.tap(find.text('下载原件'));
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
    await tester.tap(find.text('下载原件'));
    await until(
      tester,
      () => find.textContaining('下载失败').evaluate().isNotEmpty,
    );
    expect(saves, isEmpty);
    await expectReleased(tester, 1);
    await tester.pumpAndSettle();
    expect(find.text('下载原件'), findsOneWidget);
    // 清理上一条提示，再验证原生保存失败不会泄漏平台异常的内部编号。
    ScaffoldMessenger.of(tester.element(find.byType(Scaffold)))
        .removeCurrentSnackBar();
    failDownload = false;
    failSave = true;
    await tester.tap(find.text('下载原件'));
    await until(tester, () => find.text('下载失败：文件保存失败').evaluate().isNotEmpty);
    expect(find.textContaining('PlatformException'), findsNothing);
    await expectReleased(tester, 2);
    w.api!.close();
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('大于 20 MiB 先确认，取消不读取正文，再确认才分块下载保存', (tester) async {
    largeSize = 20 * 1024 * 1024 + 123;
    await open(tester);
    await tester.tap(find.text('下载原件'));
    await until(tester, () => find.text('下载大文件？').evaluate().isNotEmpty);
    expect(downloads, 0);
    expect(cacheIndex, 0);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(saves, isEmpty);
    expect(downloads, 0);
    await tester.tap(find.text('下载原件'));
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
