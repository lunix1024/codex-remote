import 'dart:io';
import 'dart:ui' as ui;

import 'package:codex_remote/api.dart';
import 'package:codex_remote/main.dart';
import 'package:codex_remote/ui/components/codex_info_sheet.dart';
import 'package:codex_remote/ui/theme/remote_theme.dart';
import 'package:codex_remote/workbench.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'codex_info_test.dart' show QuotaApi, quotaFixture;

void main() {
  Future<Workbench> fixture() async {
    SharedPreferences.setMockInitialValues({});
    final w = Workbench(await SharedPreferences.getInstance())
      ..ready = true
      ..streamConnected = true
      ..status = {'connected': true}
      ..address = 'http://quota-fixture/';
    final client = QuotaApi(
      () async => quotaFixture(
        reset:
            DateTime.now()
                .add(const Duration(days: 3))
                .millisecondsSinceEpoch ~/
            1000,
      ),
    );
    w.codexInfo.attach(client);
    w.codexInfo.setConnected(true);
    await w.codexInfo.refresh();
    addTearDown(() {
      w.dispose();
      client.close();
    });
    return w;
  }

  Future<void> mount(
    WidgetTester tester,
    Widget child, {
    double scale = 1,
    Brightness brightness = Brightness.light,
    Size size = const Size(390, 844),
    bool disableAnimations = true,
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
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(
              textScaler: TextScaler.linear(scale),
              disableAnimations: disableAnimations,
            ),
            child: RemoteBackdrop(child: child!),
          ),
          home: Scaffold(body: child),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  CodexQuotaPainter painter(WidgetTester tester) => tester
      .widgetList<CustomPaint>(find.byType(CustomPaint))
      .map((widget) => widget.painter)
      .whereType<CodexQuotaPainter>()
      .single;

  Future<void> saveShot(
    WidgetTester tester,
    GlobalKey boundary,
    String name,
  ) async {
    // 图像读取属于真实引擎异步任务，不能阻塞在测试的虚拟时钟中。
    await tester.runAsync(() async {
      final render =
          boundary.currentContext!.findRenderObject() as RenderRepaintBoundary;
      final image = await render.toImage(pixelRatio: 2);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      final file = File('../.runtime/quota-research-20261203/$name.png');
      await file.parent.create(recursive: true);
      await file.writeAsBytes(bytes!.buffer.asUint8List());
      image.dispose();
    });
  }

  testWidgets('圆弧与剩余数字一致，颜色边界、未知状态和读屏点击语义正确', (tester) async {
    final semantics = tester.ensureSemantics();
    for (final value in [0, 10, 20, 78, 100]) {
      var tapped = false;
      await mount(
        tester,
        CodexQuotaRing(remaining: value, onPressed: () => tapped = true),
      );
      expect(find.text('$value%'), findsOneWidget);
      expect(painter(tester).fraction, value / 100);
      final context = tester.element(find.byType(CodexQuotaRing));
      expect(painter(tester).color, quotaColor(context, value));
      if (value <= 10) {
        expect(painter(tester).color, Theme.of(context).colorScheme.error);
      } else if (value <= 20) {
        expect(painter(tester).color, const Color(0xff986000));
      } else {
        expect(painter(tester).color, Theme.of(context).colorScheme.primary);
      }
      expect(tester.getSize(find.byType(CodexQuotaRing)), const Size(48, 48));
      expect(
        find.bySemanticsLabel('Codex 信息，周额度剩余百分之${quotaSpokenNumber(value)}'),
        findsOneWidget,
      );
      await tester.tap(find.byType(CodexQuotaRing));
      expect(tapped, isTrue);
    }
    await mount(tester, CodexQuotaRing(remaining: null, onPressed: () {}));
    expect(find.text('—'), findsOneWidget);
    expect(painter(tester).fraction, isNull);
    expect(find.bySemanticsLabel('Codex 信息，周额度暂不可用'), findsOneWidget);
    semantics.dispose();
  });

  testWidgets('圆弧更新有短过渡，减少动画时立即切换', (tester) async {
    final remaining = ValueNotifier(78);
    addTearDown(remaining.dispose);
    final widget = ValueListenableBuilder<int>(
      valueListenable: remaining,
      builder: (_, value, _) =>
          CodexQuotaRing(remaining: value, onPressed: () {}),
    );
    await mount(tester, widget, disableAnimations: false);
    remaining.value = 20;
    await tester.pump();
    expect(find.text('20%'), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 80));
    expect(painter(tester).fraction, allOf(greaterThan(.2), lessThan(.78)));
    await tester.pump(const Duration(milliseconds: 80));
    expect(painter(tester).fraction, .2);
    await mount(tester, widget);
    remaining.value = 100;
    await tester.pump();
    expect(painter(tester).fraction, 1);
  });

  testWidgets('设置页显示额度卡并打开真实信息面板，底部保留新建操作', (tester) async {
    await tester.runAsync(() async {
      // 仅在本机视觉验证中加载系统中文字库，不把系统字体分发进安装包。
      for (final entry in {
        'Roboto': 'C:/Windows/Fonts/msyh.ttc',
        'MaterialIcons':
            '${Platform.environment['FLUTTER_ROOT']}/bin/cache/artifacts/material_fonts/materialicons-regular.otf',
      }.entries) {
        // Linux CI 不提供 Windows 字库，缺失时沿用测试字体，仍执行完整交互断言。
        final font = File(entry.value);
        if (!await font.exists()) continue;
        final loader = FontLoader(entry.key);
        loader.addFont(
          font.readAsBytes().then((bytes) => ByteData.sublistView(bytes)),
        );
        await loader.load();
      }
    });
    final w = await fixture();
    var created = 0;
    final boundary = GlobalKey();
    await mount(
      tester,
      ListenableBuilder(
        listenable: w,
        builder: (_, _) => ThreadList(w: w, onNew: () => created++),
      ),
      boundary: boundary,
    );
    await tester.tap(find.text('设置'));
    await tester.pumpAndSettle();
    expect(find.text('本周剩余额度'), findsOneWidget);
    expect(find.text('78%'), findsOneWidget);
    expect(find.byType(LinearProgressIndicator), findsNothing);
    expect(
      tester.getCenter(find.byType(CodexQuotaRing)).dy,
      lessThan(tester.getCenter(find.byTooltip('新建会话')).dy),
    );
    await tester.tap(find.byTooltip('新建会话'));
    expect(created, 1);
    await saveShot(tester, boundary, 'codex-quota-ring');
    await tester.tap(find.byType(CodexQuotaRing));
    await tester.pumpAndSettle();
    for (final text in [
      'Codex 信息',
      '周剩余额度',
      '78%',
      'plus',
      '下次重置',
      '重置卡',
      '可用 2 张',
      '周额度重置卡',
    ]) {
      expect(
        find.descendant(
          of: find.byType(RemoteFormSheet),
          matching: find.text(text),
        ),
        findsOneWidget,
      );
    }
    // 导出真实 Flutter 绘制结果供人工核对，不使用网页或手绘图冒充 App 截图。
    await saveShot(tester, boundary, 'codex-info-light');
    await tester.tap(find.text('关闭'));
    await tester.pumpAndSettle();
    expect(find.text('Codex 信息'), findsNothing);
    await tester.pumpWidget(const SizedBox());
    w.codexInfo.setConnected(false);
  });

  testWidgets('深浅色、窄屏宽屏和大字号下入口及信息面板不溢出', (tester) async {
    final w = await fixture();
    for (final brightness in Brightness.values) {
      for (final config in [
        (const Size(320, 640), 1.0),
        (const Size(390, 844), 2.4),
        (const Size(900, 850), 1.0),
      ]) {
        final boundary = GlobalKey();
        await mount(
          tester,
          ListenableBuilder(
            listenable: w,
            builder: (_, _) => ThreadList(w: w, onNew: () {}),
          ),
          brightness: brightness,
          size: config.$1,
          scale: config.$2,
          boundary: boundary,
        );
        await tester.tap(find.text('设置'));
        await tester.pumpAndSettle();
        await tester.tap(find.byType(CodexQuotaRing));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(find.text('刷新'), findsOneWidget);
        if (brightness == Brightness.dark && config.$2 == 2.4) {
          await saveShot(tester, boundary, 'codex-info-dark-large');
        }
        await tester.ensureVisible(find.text('更新时间'));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        await tester.tap(find.text('关闭'));
        await tester.pumpAndSettle();
        await tester.pumpWidget(const SizedBox());
      }
    }
    w.codexInfo.setConnected(false);
  });

  testWidgets('面板内切换身份清除旧内容，缺失卡片与零张显示不同', (tester) async {
    final w = await fixture();
    await mount(
      tester,
      ListenableBuilder(
        listenable: w,
        builder: (_, _) => CodexInfoButton(w: w),
      ),
    );
    await tester.tap(find.byType(CodexQuotaRing));
    await tester.pumpAndSettle();
    w.codexInfo.invalidate(clear: true);
    await tester.pump();
    expect(find.text('78%'), findsNothing);
    final newApi = QuotaApi(
      () async => {...quotaFixture(remaining: 42), 'resetCredits': null},
    );
    addTearDown(newApi.close);
    w.codexInfo.attach(newApi);
    w.codexInfo.setConnected(true);
    await w.codexInfo.refresh();
    await tester.pumpAndSettle();
    expect(
      find.descendant(
        of: find.byType(RemoteFormSheet),
        matching: find.text('42%'),
      ),
      findsOneWidget,
    );
    expect(find.text('可用 2 张'), findsNothing);
    newApi.answer = () async => {
      ...quotaFixture(remaining: 42),
      'resetCredits': {'availableCount': 0, 'credits': []},
    };
    await w.codexInfo.refresh();
    await tester.pumpAndSettle();
    expect(find.text('可用 0 张'), findsOneWidget);
    newApi.answer = () async => throw ApiException('额度服务暂不可用', 503);
    await tester.ensureVisible(find.text('刷新'));
    await tester.tap(find.text('刷新'));
    await tester.pumpAndSettle();
    expect(find.text('数据可能已过期，请刷新后查看。'), findsOneWidget);
    expect(find.text('额度服务暂不可用'), findsOneWidget);
    expect(find.text('—'), findsOneWidget);
    newApi.answer = () async => quotaFixture(remaining: 30);
    await tester.tap(find.text('刷新'));
    await tester.pumpAndSettle();
    expect(
      find.descendant(
        of: find.byType(RemoteFormSheet),
        matching: find.text('30%'),
      ),
      findsOneWidget,
    );
    await tester.pumpWidget(const SizedBox());
  });
}
