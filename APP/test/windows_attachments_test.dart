import 'dart:io';

import 'package:codex_remote/main.dart';
import 'package:codex_remote/outgoing_attachment.dart';
import 'package:codex_remote/workbench.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Composer extends Workbench {
  _Composer(super.prefs);
  final picks = <List<String>?>[];

  @override
  Future<void> pickAttachments({
    required bool images,
    List<String>? pastedPaths,
  }) async {
    expect(images, isFalse);
    picks.add(pastedPaths);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  tearDown(() {
    messenger.setMockMethodCallHandler(AttachmentPicker.channel, null);
    messenger.setMockMethodCallHandler(SystemChannels.platform, null);
  });

  test('Windows 多选和粘贴使用文件副本，限制数量，取消与移除不影响原件', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    SharedPreferences.setMockInitialValues({});
    final w = Workbench(await SharedPreferences.getInstance())
      ..ready = true
      ..streamConnected = true
      ..status = {'connected': true}
      ..selected = {
        'id': 'a',
        'managed': true,
        'controlTarget': 'shared',
        'capabilities': {'send': true},
      };
    addTearDown(w.dispose);
    final dir = await Directory.systemTemp.createTemp('windows-picker-test-');
    addTearDown(() => dir.delete(recursive: true));
    final file = await File('${dir.path}/文档 1.pdf').writeAsString('original');
    final image = await File('${dir.path}/图片.PNG').writeAsBytes([1, 2, 3]);
    var paths = <String>[];
    messenger.setMockMethodCallHandler(AttachmentPicker.channel, (call) async {
      expect(call.method, 'pickFiles');
      return paths;
    });
    await w.pickAttachments(images: false);
    expect(w.draftAttachments, isEmpty);
    paths = [file.path, image.path];
    await w.pickAttachments(images: false);
    expect(w.draftAttachments.map((f) => f.name), ['文档 1.pdf', '图片.PNG']);
    expect(w.draftAttachments.last.image, isTrue);
    final copy = File(w.draftAttachments.first.path);
    expect(copy.path, isNot(file.path));
    await file.writeAsString('changed');
    expect(await copy.readAsString(), 'original');
    w.removeDraftAttachment(w.draftAttachments.first.id);
    await w.pickAttachments(images: false, pastedPaths: [dir.path]);
    expect(w.notice, contains('文件夹'));
    expect(w.draftAttachments, hasLength(1));
    await w.pickAttachments(
      images: false,
      pastedPaths: List.filled(8, file.path),
    );
    expect(w.draftAttachments, hasLength(8));
    expect(w.notice, contains('多余文件未添加'));
    expect(w.canSend, isTrue);
    await AttachmentPicker.release([
      file.path,
      ...w.draftAttachments.map((f) => f.path),
    ]);
    expect(await file.readAsString(), 'changed');
    expect(await image.exists(), isTrue);
    expect(await copy.exists(), isFalse);
    for (final item in w.draftAttachments) {
      expect(await File(item.path).exists(), isFalse);
    }
  });

  testWidgets('Windows 加号直接选文件，Ctrl+V 保留草稿，纯文本仍走文本粘贴', (tester) async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    final w = _Composer(await SharedPreferences.getInstance())
      ..ready = true
      ..streamConnected = true
      ..status = {'connected': true}
      ..selected = {
        'id': 'a',
        'title': '会话',
        'managed': true,
        'controlTarget': 'shared',
        'capabilities': {'send': true},
      };
    w.threads = [w.selected!];
    var paths = [r'C:\files\说明.pdf', r'C:\files\图片.png'];
    messenger.setMockMethodCallHandler(AttachmentPicker.channel, (call) async {
      expect(call.method, 'clipboardFiles');
      return paths;
    });
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.getData') return {'text': '文本'};
      if (call.method == 'Clipboard.hasStrings') {
        return {'value': paths.isEmpty};
      }
      return null;
    });
    await tester.pumpWidget(RemoteApp(workbench: w));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip(RegExp('选择文件')));
    await tester.pumpAndSettle();
    expect(w.picks, [null]);
    expect(find.text('相册'), findsNothing);
    final field = find.byType(TextField);
    await tester.enterText(field, '已有');
    await tester.pumpAndSettle();
    Future<void> paste() async {
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyV);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();
    }

    await paste();
    expect(w.picks, [null, paths]);
    expect(w.draft, '已有');
    await tester.tap(
      field,
      buttons: kSecondaryMouseButton,
      kind: PointerDeviceKind.mouse,
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('粘贴'));
    await tester.pumpAndSettle();
    expect(w.picks, [null, paths, paths]);
    expect(w.draft, '已有');
    paths = [];
    await paste();
    expect(w.draft, '已有文本');
    expect(w.picks, hasLength(3));
    await tester.pumpWidget(const SizedBox.shrink());
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));
}
