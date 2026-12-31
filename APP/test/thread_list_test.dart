import 'dart:io';
import 'dart:ui' as ui;

import 'package:codex_remote/api.dart';
import 'package:codex_remote/connection_store.dart';
import 'package:codex_remote/main.dart';
import 'package:codex_remote/thread_activity.dart';
import 'package:codex_remote/ui/components/thread_status_icon.dart';
import 'package:codex_remote/ui/theme/remote_theme.dart';
import 'package:codex_remote/workbench.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  Future<Workbench> fixture() async {
    SharedPreferences.setMockInitialValues({});
    final w = Workbench(await SharedPreferences.getInstance())
      ..ready = true
      ..streamConnected = true
      ..status = {'connected': true}
      ..address = 'http://home:3210/'
      ..hosts = const [
        ConnectionCredentials('http://home:3210/', 'secret', name: '家里电脑'),
      ]
      ..projects = [
        {'id': 'project', 'name': '远程工作台'},
      ];
    Json row(
      String id,
      String title,
      String state, {
      String? last,
      String? pending,
    }) => {
      'id': id,
      'title': title,
      'projectId': 'project',
      'status': state,
      'activity': {
        if (last != null) 'lastTurn': {'id': 'turn-$id', 'status': last},
        'pendingRequests': [
          if (pending != null) {'id': 'request-$id', 'kind': pending},
        ],
      },
    };
    w.threads = [
      row('done', '优化主机管理', 'idle', last: 'completed'),
      row('running', '执行任务', 'active'),
      row('approval', '等待命令批准', 'active', pending: 'approval'),
      row('input', '补充部署参数', 'active', pending: 'input'),
      row('failed', '检查构建失败', 'idle', last: 'failed'),
      row('stopped', '已停止的任务', 'idle', last: 'interrupted'),
      row('idle', '准备新的任务', 'idle'),
      row('history', '历史记录', 'notLoaded'),
      row('unknown', '状态暂时无法确认', 'unknown'),
    ];
    ThreadReadStore(w.prefs)
        .observe(w.address, 'done', 'turn-done', event: true);
    addTearDown(w.dispose);
    return w;
  }

  Future<void> mount(
    WidgetTester tester,
    Workbench w, {
    double scale = 1,
    Brightness brightness = Brightness.light,
    GlobalKey? boundary,
  }) async {
    tester.view.physicalSize = Size(390, boundary == null ? 1000 : 844);
    if (boundary != null) {
      // 预览留出手机系统栏，避免用无安全区的测试画布来判断标题和底栏位置。
      tester.view.padding = const FakeViewPadding(top: 30, bottom: 16);
      addTearDown(tester.view.resetPadding);
    }
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      RepaintBoundary(
        key: boundary,
        child: MaterialApp(
          key: ValueKey('list:$scale:$brightness'),
          debugShowCheckedModeBanner: false,
          theme: RemoteTheme.build(brightness),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(
              textScaler: TextScaler.linear(scale),
              disableAnimations: true,
            ),
            child: RemoteBackdrop(child: child!),
          ),
          home: Scaffold(
            body: SafeArea(
              top: false,
              child: ThreadList(w: w, onNew: () {}),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('首页状态图标、未读点和双行会话在大字号下仍可使用', (tester) async {
    final w = await fixture();
    await mount(tester, w);
    expect(find.byType(ThreadUnreadDot), findsOneWidget);
    expect(find.text('远程工作台 · 待审批'), findsOneWidget);
    expect(find.text('远程工作台 · 待补充信息'), findsOneWidget);
    expect(find.text('远程工作台 · 已完成'), findsOneWidget);
    final tile = find.byKey(const ValueKey('thread:running'));
    expect(tester.getSize(tile).height, inInclusiveRange(76, 82));
    final failedIcon = tester.widget<Icon>(
      find.byIcon(Icons.error_outline_rounded),
    );
    final completedIcon = tester.widget<Icon>(
      find.byIcon(Icons.check_circle_outline_rounded),
    );
    expect(failedIcon.color, isNot(completedIcon.color));
    for (final scale in [1.6, 2.4]) {
      await mount(tester, w, scale: scale);
      final icon = tester.widget<Icon>(
        find.byIcon(Icons.check_circle_outline_rounded),
      );
      expect(icon.size, (22 * scale).clamp(16.0, 36.0));
      expect(tester.takeException(), isNull);
      await tester.drag(find.byType(ListView), const Offset(0, -650));
      await tester.pumpAndSettle();
      expect(find.byTooltip('主机管理').hitTestable(), findsOneWidget);
      expect(tester.takeException(), isNull);
    }
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('单页会话不显示尾注，翻页到底后才提示全部显示', (tester) async {
    final w = await fixture();
    w.threads = w.threads.take(1).toList();
    await mount(tester, w);
    expect(find.text('已显示全部会话'), findsNothing);
    w.threadCursor = 'next';
    await mount(tester, w);
    expect(find.text('加载更多会话'), findsOneWidget);
    w.threadCursor = null;
    w.loadedMoreThreads = true;
    await mount(tester, w);
    expect(find.text('已显示全部会话'), findsOneWidget);
    expect(find.text('加载更多会话'), findsNothing);
  });

  testWidgets('浅色、深色和大字号会话首页实际渲染截图', (tester) async {
    await tester.runAsync(() async {
      // 只用于本机检查真实中文与 emoji 渲染，不把系统字体打包进 APP。
      for (final entry in {
        'Roboto': 'C:/Windows/Fonts/msyh.ttc',
        'Segoe UI Emoji': 'C:/Windows/Fonts/seguiemj.ttf',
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
    final w = await fixture();
    // 通过真实时间字段验证列表的相对时间、标题省略和未读角标能同时显示。
    final now = DateTime.now();
    final examples = [
      (1, '优化首页加载速度', 0),
      (2, '升级项目依赖', 3),
      (3, '补充部署参数', 12),
      (0, '完善主机管理和切换流程', 36),
      (4, '检查构建失败', 75),
      (5, '重构登录模块', 125),
      (6, '整理接口文档', 240),
    ];
    w.threads = [
      for (final (index, title, minutes) in examples)
        {
          ...w.threads[index],
          'title': title,
          'updatedAt': now
              .subtract(Duration(minutes: minutes))
              .millisecondsSinceEpoch,
        },
    ];
    for (final variant in [
      (name: 'light', brightness: Brightness.light, scale: 1.0),
      (name: 'dark', brightness: Brightness.dark, scale: 1.0),
      (name: 'large', brightness: Brightness.light, scale: 1.6),
    ]) {
      final boundary = GlobalKey();
      await mount(
        tester,
        w,
        scale: variant.scale,
        brightness: variant.brightness,
        boundary: boundary,
      );
      // 测试时钟不会等待 PNG 解码，截图前显式等待对应主题的天空背景就绪。
      await tester.runAsync(
        () => precacheImage(
          AssetImage(
            variant.brightness == Brightness.light
                ? 'assets/pixel/sky.png'
                : 'assets/pixel/sky_dark.png',
          ),
          tester.element(find.byType(ThreadList)),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await tester.runAsync(() async {
        final image =
            await (boundary.currentContext!.findRenderObject()
                    as RenderRepaintBoundary)
                .toImage();
        final data = await image.toByteData(format: ui.ImageByteFormat.png);
        final file = File(
          'build/verification/thread-status-${variant.name}.png',
        );
        await file.parent.create(recursive: true);
        await file.writeAsBytes(data!.buffer.asUint8List());
        image.dispose();
      });
    }
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
