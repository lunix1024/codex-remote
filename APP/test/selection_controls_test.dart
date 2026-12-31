import 'dart:io';
import 'dart:ui' as ui;

import 'package:codex_remote/session_settings.dart';
import 'package:codex_remote/ui/components/selection_controls.dart';
import 'package:codex_remote/ui/motion/remote_motion.dart';
import 'package:codex_remote/ui/theme/remote_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

/// 验证真正的选择、返回和取消流程，避免只检查控件外观而遗漏草稿或协议值丢失。
void main() {
  const options = [
    SelectionOption('quality-model', '常用模型'),
    SelectionOption('fast-model', '快速模型', description: '用于较短的任务'),
  ];

  Future<void> mount(
    WidgetTester tester,
    Widget child, {
    Size size = const Size(390, 844),
    Brightness brightness = Brightness.light,
    double scale = 1,
    bool reduce = false,
    GlobalKey? boundary,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      RepaintBoundary(
        key: boundary,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: RemoteTheme.build(brightness),
          builder: (context, body) => MediaQuery(
            data: MediaQuery.of(context).copyWith(
              textScaler: TextScaler.linear(scale),
              disableAnimations: reduce,
            ),
            child: RemoteMotionHost(child: RemoteBackdrop(child: body!)),
          ),
          home: Scaffold(body: child),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Widget launcher({required ValueChanged<String> onSelected}) => Builder(
    builder: (context) => TextButton(
      onPressed: () => showRemoteSheet<void>(
        context: context,
        builder: (context) => SelectionHost(
          child: StatefulBuilder(
            builder: (context, update) => RemoteFormSheet(
              title: const Text('测试设置'),
              content: SingleChildScrollView(
                child: Column(
                  children: [
                    const TextField(
                      decoration: InputDecoration(labelText: '草稿'),
                    ),
                    const SizedBox(height: 16),
                    SelectionField(
                      label: '模型',
                      value: 'quality-model',
                      options: options,
                      onChanged: onSelected,
                    ),
                  ],
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(context),
                  child: const Text('取消设置'),
                ),
              ],
            ),
          ),
        ),
      ),
      child: const Text('打开设置'),
    ),
  );

  testWidgets('同一面板搜索名称与编号，选中返回且保留草稿', (tester) async {
    String? selected;
    await mount(tester, launcher(onSelected: (value) => selected = value));
    await tester.tap(find.text('打开设置'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), '未保存的草稿');
    await tester.tap(find.text('常用模型'));
    await tester.pumpAndSettle();
    expect(find.text('选择模型'), findsOneWidget);
    expect(find.byType(BottomSheet), findsOneWidget);
    expect(find.text('未保存的草稿'), findsNothing);
    await tester.enterText(find.byType(TextField).last, 'FAST-MODEL');
    await tester.pumpAndSettle();
    expect(find.text('常用模型'), findsNothing);
    await tester.tap(find.text('快速模型'));
    await tester.pumpAndSettle();
    expect(selected, 'fast-model');
    expect(find.text('测试设置'), findsOneWidget);
    expect(find.text('未保存的草稿'), findsOneWidget);
    await tester.tap(find.text('取消设置'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('系统返回先撤销选择，搜索无结果可清除，关闭表单不回写', (tester) async {
    var changes = 0;
    await mount(tester, launcher(onSelected: (_) => changes++));
    await tester.tap(find.text('打开设置'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('常用模型'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).last, '没有这个模型');
    await tester.pumpAndSettle();
    expect(find.textContaining('没有匹配的选项'), findsOneWidget);
    await tester.tap(find.byTooltip('清除搜索'));
    await tester.pumpAndSettle();
    expect(find.text('快速模型'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('测试设置'), findsOneWidget);
    expect(changes, 0);
    await tester.tap(find.text('常用模型'));
    await tester.pumpAndSettle();
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
    expect(changes, 0);
    expect(tester.takeException(), isNull);
  });

  testWidgets('宽屏锚定列表支持搜索和选择，禁用入口没有动作', (tester) async {
    var selected = 'quality-model';
    var enabled = true;
    late StateSetter update;
    await mount(
      tester,
      Align(
        alignment: Alignment.topLeft,
        child: SizedBox(
          width: 320,
          child: StatefulBuilder(
            builder: (context, setState) {
              update = setState;
              return SelectionField(
                label: '模型',
                value: selected,
                options: options,
                enabled: enabled,
                onChanged: (value) => setState(() => selected = value),
              );
            },
          ),
        ),
      ),
      size: const Size(1000, 700),
    );
    await tester.tap(find.text('常用模型'));
    await tester.pumpAndSettle();
    expect(find.byType(BottomSheet), findsNothing);
    expect(find.text('选择模型'), findsOneWidget);
    await tester.enterText(find.byType(TextField), '快速');
    await tester.pumpAndSettle();
    await tester.tap(find.text('快速模型'));
    await tester.pumpAndSettle();
    expect(selected, 'fast-model');
    expect(find.text('选择模型'), findsNothing);
    update(() => enabled = false);
    await tester.pumpAndSettle();
    await tester.tap(find.text('快速模型'));
    await tester.pumpAndSettle();
    expect(find.text('选择模型'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  for (final (name, size, brightness, scale) in [
    ('light', const Size(390, 844), Brightness.light, 1.0),
    ('dark', const Size(390, 844), Brightness.dark, 1.0),
    ('large', const Size(375, 844), Brightness.light, 2.4),
    ('landscape', const Size(844, 390), Brightness.dark, 1.0),
  ]) {
    testWidgets('选择布局 $name 支持长名称、字号缩放与无动画模式', (tester) async {
      // Flutter 测试默认把阴影画成实心轮廓；截图启用真实阴影，避免把测试轮廓误当成样式。
      final previousShadows = debugDisableShadows;
      debugDisableShadows = false;
      addTearDown(() => debugDisableShadows = previousShadows);
      // 本机有中文字体时检查真实字形；CI 没有这些系统字体时仍验证布局和行为。
      await tester.runAsync(() async {
        for (final entry in {
          'Roboto': Platform.isMacOS
              ? '/System/Library/Fonts/STHeiti Light.ttc'
              : 'C:/Windows/Fonts/msyh.ttc',
          'MaterialIcons':
              '${Platform.environment['FLUTTER_ROOT']}/bin/cache/artifacts/material_fonts/materialicons-regular.otf',
        }.entries) {
          final file = File(entry.value);
          if (await file.exists()) {
            await (FontLoader(entry.key)..addFont(
                  Future.value(ByteData.sublistView(await file.readAsBytes())),
                ))
                .load();
          }
        }
      });
      final boundary = GlobalKey();
      var value = <String, dynamic>{
        'model': 'quality-model',
        'effort': 'high',
        'approvalsReviewer': 'user',
        'mode': 'plan',
      };
      await mount(
        tester,
        Builder(
          builder: (context) => TextButton(
            onPressed: () => showRemoteSheet<void>(
              context: context,
              builder: (context) => SelectionHost(
                child: StatefulBuilder(
                  builder: (context, update) => RemoteFormSheet(
                    title: const Text('会话设置'),
                    content: SingleChildScrollView(
                      child: SessionSettingsFields(
                        showMode: true,
                        value: value,
                        options: const {
                          'models': [
                            {
                              'id': 'quality-model',
                              'supportsFast': true,
                              'name': '常用模型',
                              'defaultEffort': 'high',
                              'efforts': [
                                {'reasoningEffort': 'low'},
                                {'reasoningEffort': 'medium'},
                                {'reasoningEffort': 'high'},
                                {'reasoningEffort': 'xhigh'},
                                // 使用真实七档目录，验证滑块在窄屏、大字号和横屏下的布局。
                                {'reasoningEffort': 'max'},
                                {'reasoningEffort': 'ultra'},
                                {'reasoningEffort': 'persistent'},
                              ],
                            },
                            {
                              'id': 'long-model',
                              'name': '一个用于验证长名称完整展示的中文模型名称',
                              'efforts': [],
                            },
                          ],
                        },
                        onChanged: (next) => update(() => value = next),
                      ),
                    ),
                    actions: [
                      TextButton(
                        onPressed: () => Navigator.pop(context),
                        child: const Text('取消'),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            child: const Text('打开设置'),
          ),
        ),
        size: size,
        brightness: brightness,
        scale: scale,
        reduce: true,
        boundary: boundary,
      );
      await tester.tap(find.text('打开设置'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      Future<void> capture(String suffix) async {
        await tester.runAsync(() async {
          final image =
              await (boundary.currentContext!.findRenderObject()
                      as RenderRepaintBoundary)
                  .toImage();
          final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
          final file = File('build/verification/selection-$name-$suffix.png');
          await file.parent.create(recursive: true);
          await file.writeAsBytes(bytes!.buffer.asUint8List());
          image.dispose();
        });
      }

      await capture('form');
      await tester.ensureVisible(find.text('常用模型'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('常用模型'));
      await tester.pumpAndSettle();
      expect(find.text('选择模型'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await capture('options');
      // 手机减少动画与横屏菜单都应立即可选；长名称不丢字，也不依赖横向滚动。
      await tester.tap(find.text('一个用于验证长名称完整展示的中文模型名称'));
      await tester.pumpAndSettle();
      expect(value['model'], 'long-model');
      expect(value['effort'], isNull);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
      // Flutter 在 tearDown 之前检查调试开关，因此正常结束时先恢复一次。
      debugDisableShadows = previousShadows;
    });
  }
}
