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
    tester.view.physicalSize = const Size(390, 1000);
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
            body: ThreadList(w: w, onNew: () {}),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('彩色状态图标、未读蓝点和紧凑行高在大字号下仍可使用', (tester) async {
    final w = await fixture();
    await mount(tester, w);
    expect(find.byType(ThreadUnreadDot), findsOneWidget);
    expect(find.text('远程工作台 · 待审批'), findsOneWidget);
    expect(find.text('远程工作台 · 待补充信息'), findsOneWidget);
    expect(find.text('远程工作台 · 已完成'), findsOneWidget);
    final tile = find.byKey(const ValueKey('thread:running'));
    expect(tester.getSize(tile).height, inInclusiveRange(64, 68));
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
      final context = tester.element(find.byType(ThreadStatusIcon).first);
      expect(
        icon.size,
        Theme.of(context).textTheme.bodyLarge!.fontSize! * scale,
      );
      expect(tester.takeException(), isNull);
      await tester.drag(find.byType(ListView), const Offset(0, -650));
      await tester.pumpAndSettle();
      expect(find.byTooltip('主机管理').hitTestable(), findsOneWidget);
      expect(tester.takeException(), isNull);
    }
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('浅色、深色和大字号会话侧栏实际渲染截图', (tester) async {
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
