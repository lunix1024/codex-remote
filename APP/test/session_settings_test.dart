import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:codex_remote/main.dart';
import 'package:codex_remote/session_settings.dart';
import 'package:codex_remote/workbench.dart';

class _SettingsWorkbench extends Workbench {
  _SettingsWorkbench(super.prefs);

  Map<String, dynamic>? submitted;

  @override
  Future<bool> updateSessionSettings(
    String id,
    Map<String, dynamic> settings,
  ) async {
    submitted = settings;
    return true;
  }
}

/// 安卓和 Windows 使用同一套表单，两端分别验证点击、拖动和焦点行为。
/// 测试仅用本地数据，不连接主机，不创建模型任务。
void main() {
  const clients = TargetPlatformVariant({
    TargetPlatform.android,
    TargetPlatform.windows,
  });
  testWidgets('只切换 Fast 不改 Plan、审核或强度，切到不支持的模型会关闭加速', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final w = _SettingsWorkbench(await SharedPreferences.getInstance())
      ..sessionOptions = {
        'models': [
          {'id': 'A', 'supportsFast': true, 'defaultFast': true},
          {'id': 'B', 'supportsFast': false},
        ],
      }
      ..selected = {
        'id': 'one',
        'settings': {
          'model': 'A',
          'effort': 'high',
          'mode': 'plan',
          'approvalsReviewer': 'user',
          'fastMode': false,
        },
      };
    addTearDown(w.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => editSessionSettings(context, w),
              child: const Text('编辑'),
            ),
          ),
        ),
      ),
    );
    Future<void> tap(String label) async {
      await tester.ensureVisible(find.text(label).last);
      await tester.tap(find.text(label).last);
      await tester.pumpAndSettle();
    }

    SwitchListTile tile() => tester.widget(find.byType(SwitchListTile));
    await tap('编辑');
    expect(tile().value, isFalse);
    await tap('Fast 模式');
    expect(tile().value, isTrue);
    await tap('保存设置');
    expect(w.submitted, {'fastMode': true});
    w.selected!['settings']['fastMode'] = true;
    await tap('编辑');
    await tap('A');
    await tap('B');
    expect(tile().value, isFalse);
    expect(tile().onChanged, isNull);
    await tap('保存设置');
    expect(w.submitted, {'model': 'B', 'fastMode': false});
  }, variant: clients);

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
    expect(find.textContaining('常用模型 · 高 · 请求批准'), findsOneWidget);
    await tester.tap(find.byTooltip('会话设置'));
    await tester.pumpAndSettle();
    expect(find.text('会话设置'), findsOneWidget);
    expect(find.text('审核权限'), findsOneWidget);
    expect(find.text('Fast 模式'), findsNothing);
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
    expect(find.text('轻度'), findsOneWidget);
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

  testWidgets('全部强度按目录去重排序，点击、左右滑动和方向键可准确切档', (tester) async {
    const ids = [
      'none',
      'minimal',
      'low',
      'medium',
      'high',
      'xhigh',
      'max',
      'ultra',
      'persistent',
    ];
    var value = <String, dynamic>{
      'effort': 'max',
      'fastMode': true,
      'mode': 'plan',
    };
    var enabled = true;
    late StateSetter change;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: StatefulBuilder(
              builder: (context, update) {
                change = update;
                return SessionSettingsFields(
                  enabled: enabled,
                  options: {
                    'models': [
                      {
                        'id': 'default-model',
                        'isDefault': true,
                        'supportsFast': true,
                        'efforts': [
                          for (final id in [...ids.reversed, 'low'])
                            {'reasoningEffort': id},
                        ],
                      },
                    ],
                  },
                  value: value,
                  onChanged: (next) => update(() => value = next),
                );
              },
            ),
          ),
        ),
      ),
    );
    final slider = find.byType(Slider);
    Slider control() => tester.widget(slider);
    expect(control().divisions, ids.length - 1);
    expect(control().value, 6);
    for (final (i, id) in ids.indexed) {
      expect(
        control().semanticFormatterCallback!(i.toDouble()),
        effortLabel(id),
      );
      await tester.tap(find.text(effortLabel(id)).last);
      await tester.pumpAndSettle();
      expect(value['effort'], id);
    }
    // 从轨道右端拖到左端，再拖回，确保没有吞掉任一端点或改变其他会话设置。
    final bounds = tester.getRect(slider);
    final left = bounds.centerLeft + const Offset(24, 0);
    final right = bounds.centerRight - const Offset(24, 0);
    // 桌面拖动使用真实鼠标事件，避免仅用触摸模拟而遗漏鼠标和焦点回归。
    final pointer = defaultTargetPlatform == TargetPlatform.windows
        ? ui.PointerDeviceKind.mouse
        : ui.PointerDeviceKind.touch;
    await tester.dragFrom(right, left - right, kind: pointer);
    await tester.pumpAndSettle();
    expect(value['effort'], 'none');
    await tester.dragFrom(left, right - left, kind: pointer);
    await tester.pumpAndSettle();
    expect(value, {'effort': 'persistent', 'fastMode': true, 'mode': 'plan'});
    final focus = tester
        .widget<FocusableActionDetector>(
          find.descendant(
            of: slider,
            matching: find.byType(FocusableActionDetector),
          ),
        )
        .focusNode!;
    focus.requestFocus();
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await tester.pumpAndSettle();
    expect(value['effort'], 'ultra');
    change(() => enabled = false);
    await tester.pumpAndSettle();
    expect(control().onChanged, isNull);
    await tester.tap(find.text('轻度'));
    expect(value['effort'], 'ultra');
  }, variant: clients);
}
