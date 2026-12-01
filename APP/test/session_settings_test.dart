import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:codex_remote/main.dart';
import 'package:codex_remote/workbench.dart';

/// 真实 Flutter 控件验证手机选择流程；不连接主机，不创建模型任务。
void main() {
  testWidgets('手机对话显示实际设置，选择模型后只显示支持的强度，小屏弹窗可滚动', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final w = Workbench(await SharedPreferences.getInstance());
    w.ready = true;
    w.streamConnected = true;
    w.status = {'connected': true};
    w.sessionOptions = {
      'models': [
        {
          'id': 'first-model',
          'name': '常用模型',
          'defaultEffort': 'high',
          'efforts': [
            {'reasoningEffort': 'high'},
          ],
        },
        {
          'id': 'fast-model',
          'name': '快速模型',
          'defaultEffort': 'low',
          'efforts': [
            {'reasoningEffort': 'low'},
          ],
        },
      ],
    };
    w.selected = {
      'id': 'settings-fixture',
      'title': '会话设置预览',
      'status': 'idle',
      'managed': true,
      'controlTarget': 'shared',
      'capabilities': {'send': true},
      'settings': {
        'model': 'first-model',
        'effort': 'high',
        'approvalsReviewer': 'user',
      },
    };
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.runAsync(() async {
      final icons = File(
        'D:/Program Files/flutter/bin/cache/artifacts/material_fonts/materialicons-regular.otf',
      );
      if (await icons.exists()) {
        await (FontLoader('MaterialIcons')..addFont(
              Future.value(ByteData.sublistView(await icons.readAsBytes())),
            ))
            .load();
      }
      final font = File('C:/Windows/Fonts/msyh.ttc');
      if (await font.exists()) {
        await (FontLoader('Roboto')..addFont(
              Future.value(ByteData.sublistView(await font.readAsBytes())),
            ))
            .load();
      }
    });
    final boundary = GlobalKey();
    await tester.pumpWidget(
      RepaintBoundary(
        key: boundary,
        child: RemoteApp(workbench: w),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('first-model · 高 · 请求批准'), findsOneWidget);
    await tester.tap(find.byIcon(Icons.tune));
    await tester.pumpAndSettle();
    expect(find.text('会话设置'), findsOneWidget);
    expect(find.text('审核权限'), findsOneWidget);
    // 先留下真实手机渲染图供交付前检查，再验证选择和短屏布局。
    await tester.runAsync(() async {
      final image =
          await (boundary.currentContext!.findRenderObject()
                  as RenderRepaintBoundary)
              .toImage();
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      final file = File('build/verification/session-settings-dialog.png');
      await file.parent.create(recursive: true);
      await file.writeAsBytes(bytes!.buffer.asUint8List());
      image.dispose();
    });
    await tester.tap(find.text('常用模型').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('快速模型').last);
    await tester.pumpAndSettle();
    expect(find.text('低'), findsOneWidget);
    expect(find.text('高'), findsNothing);
    // 模拟键盘后的短视口；字段区滚动，取消和保存按钮仍可触达。
    tester.view.physicalSize = const Size(390, 390);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(w.selected?['settings'], {
      'model': 'first-model',
      'effort': 'high',
      'approvalsReviewer': 'user',
    });
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
