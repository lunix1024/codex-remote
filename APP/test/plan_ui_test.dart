import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:codex_remote/conversation.dart';
import 'package:codex_remote/session_settings.dart';
import 'package:codex_remote/workbench.dart';
import 'package:codex_remote/ui/theme/remote_theme.dart';

/// 用真实 Flutter 控件检查方案可读性与操作，不向个人主机发送任何任务。
void main() {
  Future<Workbench> fixture() async {
    SharedPreferences.setMockInitialValues({});
    final w = Workbench(await SharedPreferences.getInstance());
    w.ready = true;
    w.streamConnected = true;
    w.status = {'connected': true};
    w.selected = {
      'id': 'plan-ui',
      'title': '计划模式预览',
      'managed': true,
      'controlTarget': 'shared',
      'capabilities': {'send': true},
      'settings': {
        'model': 'fixture',
        'effort': 'high',
        'mode': 'plan',
        'approvalsReviewer': 'user',
      },
    };
    w.turns = [
      {
        'id': 'source',
        'status': 'completed',
        'items': [
          {
            'id': 'final',
            'type': 'plan',
            'text': '# 安卓计划模式\n\n1. 在模型设置中选择 Plan。\n2. 确认方案后开始执行。\n\n```dart\nfinal mode = "default";\n```',
          },
        ],
      },
    ];
    return w;
  }

  for (final (name, brightness, size, scale) in [
    ('light', Brightness.light, const Size(390, 844), 1.0),
    ('dark', Brightness.dark, const Size(390, 844), 1.0),
    ('large-text', Brightness.light, const Size(375, 844), 2.4),
    ('landscape', Brightness.dark, const Size(844, 390), 1.0),
  ]) {
    testWidgets('计划卡片 $name 支持全文查看、复制且布局无溢出', (tester) async {
      final w = await fixture();
      addTearDown(w.dispose);
      String? copied;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.setData') {
            copied = (call.arguments as Map)['text'] as String;
          }
          return null;
        },
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        ),
      );
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      // Windows 测试环境显式装载中文与图标字体，使检查图与手机实际布局接近。
      await tester.runAsync(() async {
        for (final (family, path) in [
          ('Roboto', 'C:/Windows/Fonts/msyh.ttc'),
          (
            'MaterialIcons',
            'D:/Program Files/flutter/bin/cache/artifacts/material_fonts/materialicons-regular.otf',
          ),
          ('monospace', 'C:/Windows/Fonts/consola.ttf'),
        ]) {
          final file = File(path);
          if (await file.exists()) {
            await (FontLoader(family)..addFont(
                  Future.value(ByteData.sublistView(await file.readAsBytes())),
                ))
                .load();
          }
        }
      });
      final boundary = GlobalKey();
      await tester.pumpWidget(
        RepaintBoundary(
          key: boundary,
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: RemoteTheme.build(Brightness.light),
            darkTheme: RemoteTheme.build(Brightness.dark),
            themeMode: brightness == Brightness.dark
                ? ThemeMode.dark
                : ThemeMode.light,
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(textScaler: TextScaler.linear(scale)),
              child: child!,
            ),
            home: RemoteBackdrop(
              child: Scaffold(body: Conversation(w: w)),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('开始执行'), findsOneWidget);
      expect(find.textContaining('fixture · 高 · 请求批准'), findsOneWidget);
      expect(find.text('Plan'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.ensureVisible(find.text('展开查看'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('展开查看'));
      await tester.pumpAndSettle();
      expect(find.text('计划全文'), findsOneWidget);
      expect(find.text('安卓计划模式'), findsWidgets);
      expect(tester.takeException(), isNull);
      await tester.tap(find.byTooltip('关闭'));
      await tester.pumpAndSettle();
      // 长方案默认跟随到底部；用真实拖动进入阅读状态，随后定位不能被自动跟随拉回。
      await tester.drag(
        find.byKey(const ValueKey('chat-timeline')),
        const Offset(0, 1000),
      );
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.byTooltip('复制计划'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('复制计划'));
      await tester.pumpAndSettle();
      expect(copied, contains('安卓计划模式'));
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
      await tester.runAsync(() async {
        final image =
            await (boundary.currentContext!.findRenderObject()
                    as RenderRepaintBoundary)
                .toImage();
        final data = await image.toByteData(format: ui.ImageByteFormat.png);
        final output = File('build/verification/plan-$name.png');
        await output.parent.create(recursive: true);
        await output.writeAsBytes(data!.buffer.asUint8List());
        image.dispose();
      });
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets('模式位于模型设置中，运行时不可切换，新建偏好不出现 Plan', (tester) async {
    final w = await fixture();
    addTearDown(w.dispose);
    var value = {'model': 'fixture', 'mode': 'plan'};
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: StatefulBuilder(
            builder: (context, update) => SingleChildScrollView(
              child: SessionSettingsFields(
                options: const {'models': []},
                value: value,
                showMode: true,
                onChanged: (next) =>
                    update(() => value = next.cast<String, String>()),
              ),
            ),
          ),
        ),
      ),
    );
    expect(find.text('模式'), findsOneWidget);
    expect(find.text('模型'), findsOneWidget);
    await tester.tap(find.text('Plan'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('普通').last);
    await tester.pumpAndSettle();
    expect(value['mode'], 'default');
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SessionSettingsFields(
            options: const {'models': []},
            value: value,
            showMode: true,
            modeEnabled: false,
            onChanged: (_) => fail('禁用模式不能触发修改'),
          ),
        ),
      ),
    );
    final mode = tester.widget<DropdownButtonFormField<String>>(
      find.byType(DropdownButtonFormField<String>).first,
    );
    expect(mode.onChanged, isNull);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SessionSettingsFields(
            options: const {'models': []},
            value: const {},
            onChanged: (_) {},
          ),
        ),
      ),
    );
    expect(find.text('模式'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
  });
}
