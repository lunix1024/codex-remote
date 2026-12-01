import 'dart:io';
import 'dart:ui' as ui;

import 'package:codex_remote/ui/components/thread_details_sheet.dart';
import 'package:codex_remote/ui/components/workspace_header.dart';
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
      ..address = 'http://private-host:3210/'
      ..projects = [
        {'id': 'project-id', 'name': '远程工作台', 'path': r'D:\work\remote'},
      ]
      ..selected = {
        'id': 'thread-id',
        'title': '完整的会话名称：核对当前会话所属项目和实际工作目录',
        'projectId': 'project-id',
        'cwd': r'D:\work\remote\packages\client',
        'createdAt':
            DateTime(2026, 12, 1, 9, 30).millisecondsSinceEpoch ~/ 1000,
        'updatedAt': DateTime(2026, 12, 1, 11, 45).millisecondsSinceEpoch,
        'status': 'idle',
        'capabilities': {'send': true},
        'activity': {
          'lastTurn': {'id': 'completed', 'status': 'completed'},
        },
      };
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
    tester.view.physicalSize = const Size(390, 844);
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
              disableAnimations: true,
            ),
            child: RemoteBackdrop(child: child!),
          ),
          home: Scaffold(
            body: ListenableBuilder(
              listenable: w,
              builder: (context, _) =>
                  WorkspaceHeader(w: w, wide: false, onNew: () {}),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  test('时间支持 Unix 秒、毫秒和 ISO 格式，异常值明确显示暂无记录', () {
    final date = DateTime(2026, 12, 1, 9, 30);
    for (final input in [
      date.millisecondsSinceEpoch ~/ 1000,
      date.millisecondsSinceEpoch,
      '${date.millisecondsSinceEpoch ~/ 1000}',
      date.toUtc().toIso8601String(),
    ]) {
      expect(threadDetailsTime(input), '2026-12-01 09:30');
    }
    for (final value in [
      null,
      '',
      'invalid',
      double.nan,
      double.infinity,
      -1,
      0,
      1e20,
    ]) {
      expect(threadDetailsTime(value), '暂无记录');
    }
  });

  testWidgets('标题打开会话详情，完整字段、折叠 ID 与复制可用，连接小点保留', (tester) async {
    final w = await fixture();
    String? copied;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          copied = (call.arguments as Map)['text'];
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
    await mount(tester, w);
    final before = tester.widget<Icon>(find.byIcon(Icons.circle));
    expect(before.size, 6);
    expect(before.color, const Color(0xff3b8066));
    await tester.tap(find.byKey(const ValueKey('workspace-title')));
    await tester.pumpAndSettle();
    expect(find.text('会话详情'), findsOneWidget);
    for (final label in ['会话名称', '所属项目', '工作目录', '当前状态', '创建时间', '最近更新']) {
      expect(find.text(label), findsOneWidget);
    }
    expect(find.text(r'D:\work\remote\packages\client'), findsOneWidget);
    expect(find.text('2026-12-01 09:30'), findsOneWidget);
    expect(find.text('2026-12-01 11:45'), findsOneWidget);
    expect(find.text(w.address), findsNothing);
    expect(find.text('主机管理'), findsNothing);
    expect(find.text('退出登录'), findsNothing);
    expect(find.text('thread-id'), findsNothing);
    await tester.tap(find.byTooltip('复制会话名称'));
    await tester.pump();
    expect(copied, w.selected!['title']);
    await tester.ensureVisible(find.text('更多信息'));
    await tester.tap(find.text('更多信息'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byTooltip('复制会话 ID'));
    await tester.tap(find.byTooltip('复制会话 ID'));
    await tester.pump();
    expect(copied, 'thread-id');
    expect(tester.widget<Icon>(find.byIcon(Icons.circle)).color, before.color);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('项目归属不使用目录简称，缺失字段与只读原因如实展示', (tester) async {
    final w = await fixture();
    w.selected = {
      ...w.selected!,
      'projectId': null,
      'cwd': r'D:\unmatched',
      'createdAt': null,
      'updatedAt': 'invalid',
      'capabilities': {},
      'controlReason': '会话由其他实例占用。',
    };
    await mount(tester, w);
    await tester.tap(find.byKey(const ValueKey('workspace-title')));
    await tester.pumpAndSettle();
    expect(find.text('无项目'), findsOneWidget);
    expect(find.text('暂无记录'), findsNWidgets(2));
    expect(find.text('会话由其他实例占用。'), findsOneWidget);
    w.selected = {...w.selected!, 'projectId': 'missing-project'};
    w.emit();
    await tester.pumpAndSettle();
    expect(find.text('归属未确认'), findsOneWidget);
    w.selected = {...w.selected!, 'projectId': null, 'cwd': r'D:\work\remote'};
    w.emit();
    await tester.pumpAndSettle();
    expect(find.text('按工作目录匹配'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('无会话时标题不打开详情，切换会话后面板不继续展示旧信息', (tester) async {
    final w = await fixture();
    final thread = w.selected;
    w.selected = null;
    await mount(tester, w);
    await tester.tap(find.byKey(const ValueKey('workspace-title')));
    await tester.pumpAndSettle();
    expect(find.text('会话详情'), findsNothing);
    expect(find.byIcon(Icons.circle), findsOneWidget);
    w.selected = thread;
    w.emit();
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('workspace-title')));
    await tester.pumpAndSettle();
    w.selected = {'id': 'another', 'title': '另一个会话'};
    w.emit();
    await tester.pumpAndSettle();
    expect(find.text('会话已切换，请关闭后重新查看。'), findsOneWidget);
    expect(find.text(r'D:\work\remote\packages\client'), findsNothing);
    // 即使另一个主机存在同编号会话，窗口重排也不能把旧面板重新绑定到新主机。
    w.selected = thread;
    w.address = 'http://another-host:3210/';
    w.emit();
    tester.view.physicalSize = const Size(400, 844);
    await tester.pumpAndSettle();
    expect(find.text('会话已切换，请关闭后重新查看。'), findsOneWidget);
    expect(find.text(r'D:\work\remote\packages\client'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('会话详情深浅色和大字号截图，长路径可换行且关闭入口始终可达', (tester) async {
    await tester.runAsync(() async {
      for (final entry in {
        'Roboto': 'C:/Windows/Fonts/msyh.ttc',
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
    w.selected = {
      ...w.selected!,
      'cwd': r'D:\work\一个很长的中文项目目录\packages\client\一个没有空格的完整工作目录',
    };
    for (final variant in [
      (name: 'light', brightness: Brightness.light, scale: 1.0),
      (name: 'dark', brightness: Brightness.dark, scale: 1.0),
      (name: 'large', brightness: Brightness.light, scale: 2.4),
    ]) {
      final boundary = GlobalKey();
      await mount(
        tester,
        w,
        scale: variant.scale,
        brightness: variant.brightness,
        boundary: boundary,
      );
      await tester.tap(find.byKey(const ValueKey('workspace-title')));
      await tester.pumpAndSettle();
      expect(find.text('关闭').hitTestable(), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.runAsync(() async {
        final image =
            await (boundary.currentContext!.findRenderObject()
                    as RenderRepaintBoundary)
                .toImage();
        final data = await image.toByteData(format: ui.ImageByteFormat.png);
        final file = File(
          'build/verification/thread-details-${variant.name}.png',
        );
        await file.parent.create(recursive: true);
        await file.writeAsBytes(data!.buffer.asUint8List());
        image.dispose();
      });
      await tester.tap(find.text('关闭'));
      await tester.pumpAndSettle();
    }
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
