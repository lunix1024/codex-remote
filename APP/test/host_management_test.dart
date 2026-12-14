import 'dart:io';
import 'dart:ui' as ui;

import 'package:codex_remote/api.dart';
import 'package:codex_remote/connection_store.dart';
import 'package:codex_remote/host_management.dart';
import 'package:codex_remote/main.dart';
import 'package:codex_remote/ui/components/new_thread_sheet.dart';
import 'package:codex_remote/ui/components/selection_controls.dart';
import 'package:codex_remote/ui/theme/remote_theme.dart';
import 'package:codex_remote/workbench.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 仅在主机页切换测试中模拟认证结果，不访问任何实际网络或已保存的口令。
class _SwitchingWorkbench extends Workbench {
  _SwitchingWorkbench(super.prefs);
  bool fail = true;
  int attempts = 0;

  @override
  Future<void> connectHost(
    ConnectionCredentials host, {
    String? replacingAddress,
    bool useHostName = false,
  }) async {
    attempts++;
    if (fail) throw ApiException('目标主机无法访问');
    address = host.address;
    emit();
  }
}

void main() {
  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
  });

  Future<Workbench> create({bool simulateSwitch = false}) async {
    final prefs = await SharedPreferences.getInstance();
    final w = (simulateSwitch ? _SwitchingWorkbench(prefs) : Workbench(prefs))
      ..address = 'http://home:3210/'
      ..ready = true
      ..hosts = const [
        ConnectionCredentials('http://home:3210/', 'home-secret', name: '家里电脑'),
        ConnectionCredentials(
          'http://company:3210/',
          'company-secret',
          name: '公司电脑',
        ),
      ];
    addTearDown(w.dispose);
    return w;
  }

  Future<void> mount(
    WidgetTester tester,
    Workbench w, {
    double scale = 1,
    Size size = const Size(390, 844),
    Brightness brightness = Brightness.light,
    GlobalKey? boundary,
    VoidCallback? onConnected,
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
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(scale)),
            child: RemoteBackdrop(child: child!),
          ),
          home: Scaffold(
            body: onConnected == null
                ? ThreadList(w: w, onNew: () {})
                : HostPage(w: w, onConnected: onConnected),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets(
    'Windows 主机页保留手动添加并隐藏扫码入口',
    (tester) async {
      await mount(
        tester,
        await create(),
        size: const Size(1280, 720),
        onConnected: () {},
      );
      expect(find.text('手动添加').hitTestable(), findsOneWidget);
      expect(find.byIcon(Icons.qr_code_scanner), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    },
    variant: TargetPlatformVariant.only(TargetPlatform.windows),
  );

  testWidgets('首页电脑图标与主机管理入口在大字号下保留单行名称', (tester) async {
    final w = await create();
    for (final scale in [1.0, 1.6, 2.4]) {
      await mount(tester, w, scale: scale);
      final text = tester.widget<Text>(find.text('家里电脑'));
      expect(find.byIcon(Icons.laptop_mac_outlined), findsOneWidget);
      expect(find.byTooltip('主机管理').hitTestable(), findsOneWidget);
      expect(text.maxLines, 1);
      expect(find.text('与 Codex 桌面共享同一个任务'), findsNothing);
      expect(tester.takeException(), isNull);
    }
    w.hosts = [
      ConnectionCredentials(
        w.address,
        'secret',
        name: '一个非常长的主机名称用于检查超大字号单行省略',
      ),
    ];
    await mount(tester, w, scale: 2.4);
    expect(tester.widget<Text>(find.text(w.hostLabel)).maxLines, 1);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('标签页确认后再切换，失败保留当前主机，成功仅通知上层导航', (tester) async {
    final w = await create(simulateSwitch: true) as _SwitchingWorkbench;
    w.streamConnected = true;
    w.status = {'connected': true};
    var connected = 0;
    await mount(tester, w, onConnected: () => connected++);
    expect(find.text('已连接'), findsOneWidget);
    expect(find.text('home:3210'), findsOneWidget);
    expect(find.textContaining('secret'), findsNothing);
    expect(find.text('扫码添加').hitTestable(), findsOneWidget);
    expect(find.text('手动添加').hitTestable(), findsOneWidget);
    await tester.tap(find.text('公司电脑'));
    await tester.pumpAndSettle();
    expect(w.attempts, 0);
    expect(find.text('退出登录'), findsNothing);
    expect(find.text('编辑'), findsOneWidget);
    expect(find.text('重新扫码'), findsOneWidget);
    expect(find.text('删除'), findsOneWidget);
    await tester.tap(find.text('连接并切换'));
    await tester.pumpAndSettle();
    expect(find.text('目标主机无法访问'), findsOneWidget);
    expect(w.address, 'http://home:3210/');
    expect(connected, 0);
    w.fail = false;
    await tester.tap(find.text('公司电脑'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('连接并切换'));
    await tester.pumpAndSettle();
    expect(connected, 1);
    expect(w.address, 'http://company:3210/');
    expect(find.byType(HostPage), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('当前主机离线仍可编辑或退出，退出不会删除主机和口令', (tester) async {
    final w = await create();
    for (final host in w.hosts) {
      await const ConnectionStore().save(host);
    }
    await mount(tester, w, onConnected: () => fail('退出不应触发连接成功'));
    expect(find.text('连接中断'), findsOneWidget);
    await tester.tap(find.text('家里电脑'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('编辑'));
    await tester.pumpAndSettle();
    expect(find.text('编辑主机'), findsOneWidget);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('家里电脑'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('退出登录'));
    await tester.pumpAndSettle();
    expect(w.ready, isFalse);
    expect(await const ConnectionStore().read(), isNull);
    expect(
      (await const ConnectionStore().readAll()).first.token,
      'home-secret',
    );
    expect(find.byType(HostPage), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('管理列表不显示口令，编辑可提取链接，失败保留输入，删除当前主机可继续管理其他主机', (tester) async {
    final w = await create();
    // 删除路径使用真实安全存储，避免下一次读列表时只有内存中的假数据。
    for (final host in w.hosts) {
      await const ConnectionStore().save(host);
    }
    await mount(tester, w);
    await tester.tap(find.byTooltip('主机管理'));
    await tester.pumpAndSettle();
    expect(find.textContaining('当前使用'), findsNothing);
    expect(find.byTooltip('当前主机'), findsOneWidget);
    expect(find.byIcon(Icons.check_circle_rounded), findsOneWidget);
    expect(find.textContaining('home-secret'), findsNothing);
    await tester.tap(find.byTooltip('管理 家里电脑'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('编辑'));
    await tester.pumpAndSettle();
    final addressField = find.byWidgetPredicate(
      (widget) => widget is TextField && widget.decoration?.labelText == '主机地址',
    );
    final tokenField = find.byWidgetPredicate(
      (widget) =>
          widget is TextField && widget.decoration?.labelText == 'Token（访问口令）',
    );
    expect(tester.widget<TextField>(tokenField).obscureText, isTrue);
    await tester.enterText(
      addressField,
      'http://new-host:3210/#token=new-secret',
    );
    expect(
      tester.widget<TextField>(addressField).controller!.text,
      'http://new-host:3210/',
    );
    expect(tester.widget<TextField>(tokenField).controller!.text, 'new-secret');
    await tester.enterText(addressField, '错误地址');
    await tester.tap(find.text('保存并连接'));
    await tester.pumpAndSettle();
    expect(find.text('请输入完整的 HTTP 或 HTTPS 主机地址。'), findsOneWidget);
    expect(tester.widget<TextField>(addressField).controller!.text, '错误地址');
    expect(w.ready, isTrue);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('管理 家里电脑'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('删除'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, '删除'));
    await tester.pumpAndSettle();
    expect(w.ready, isFalse);
    expect(w.hosts.single.name, '公司电脑');
    expect(find.text('主机管理'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('大字号管理与键盘表单可滚动，并输出实际 Flutter 渲染截图', (tester) async {
    await tester.runAsync(() async {
      // 仅在测试渲染中加载本机字体，应用仍使用安卓系统字体与 emoji。
      for (final entry in {
        'Roboto': 'C:/Windows/Fonts/msyh.ttc',
        'Segoe UI Emoji': 'C:/Windows/Fonts/seguiemj.ttf',
        'MaterialIcons':
            '${Platform.environment['FLUTTER_ROOT']}/bin/cache/artifacts/material_fonts/materialicons-regular.otf',
      }.entries) {
        final font = File(entry.value);
        if (await font.exists()) {
          await (FontLoader(entry.key)..addFont(
                Future.value(ByteData.sublistView(await font.readAsBytes())),
              ))
              .load();
        }
      }
    });
    final boundary = GlobalKey();
    final w = await create();
    await mount(tester, w, scale: 1.6, boundary: boundary);
    Future<void> capture(String name) async {
      await tester.runAsync(() async {
        final image =
            await (boundary.currentContext!.findRenderObject()
                    as RenderRepaintBoundary)
                .toImage();
        final data = await image.toByteData(format: ui.ImageByteFormat.png);
        final file = File('build/verification/$name.png');
        await file.parent.create(recursive: true);
        await file.writeAsBytes(data!.buffer.asUint8List());
        image.dispose();
      });
    }

    await capture('host-entry-large-text');
    // 比较主机页和新建页所展示的同一台电脑。使用测试数据，不读取开发机上的配置或文件。
    w.streamConnected = true;
    w.status = {'connected': true};
    w.projects = [
      {'id': 'sample', 'name': 'atlas-web', 'path': r'D:\Developer\atlas-web'},
    ];
    w.sessionOptions = {'projectCreation': true};
    w.newSettings = {
      'model': 'GPT-5.4',
      'effort': 'high',
      'approvalsReviewer': 'user',
    };
    await mount(tester, w, boundary: boundary);
    await tester.tap(find.text('主机'));
    await tester.pumpAndSettle();
    await capture('host-page');
    final page = Navigator.of(tester.element(find.byType(HostPage))).push<bool>(
      MaterialPageRoute(
        builder: (_) => SelectionHost(
          child: NewThreadSheet(w: w, initialProject: 'sample', fullPage: true),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await capture('new-thread-page');
    await tester.tap(find.byTooltip('返回'));
    await tester.pumpAndSettle();
    expect(await page, isNull);
    await tester.tap(find.text('会话'));
    await tester.pumpAndSettle();
    // 先记录普通字号下两个入口与标题同行的实际渲染，再继续检查大字号表单。
    await mount(tester, w, boundary: boundary);
    await tester.tap(find.byTooltip('主机管理'));
    await tester.pumpAndSettle();
    await capture('host-management-scan-actions');
    await tester.tap(find.text('关闭'));
    await tester.pumpAndSettle();
    await mount(tester, w, scale: 1.6, boundary: boundary);
    await tester.tap(find.byTooltip('主机管理'));
    await tester.pumpAndSettle();
    await capture('host-management-large-text');
    await tester.tap(find.widgetWithText(TextButton, '添加主机'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('保存并连接'), findsOneWidget);
    await capture('host-editor-large-text');
    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    addTearDown(tester.view.resetViewInsets);
    final nameField = find.byWidgetPredicate(
      (widget) =>
          widget is TextField && widget.decoration?.labelText == '主机名称（可选）',
    );
    await tester.ensureVisible(nameField);
    await tester.tap(nameField);
    await tester.pumpAndSettle();
    await capture('host-editor-large-text-keyboard');
    expect(find.text('保存并连接').hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('主机管理顶部操作在小屏、横屏、深色和超大字号下均可点击', (tester) async {
    final w = await create();
    for (final layout in [
      (size: const Size(375, 812), scale: 1.0, brightness: Brightness.light),
      (size: const Size(375, 812), scale: 1.0, brightness: Brightness.dark),
      (size: const Size(844, 390), scale: 1.0, brightness: Brightness.light),
      (size: const Size(375, 812), scale: 2.4, brightness: Brightness.dark),
    ]) {
      await mount(
        tester,
        w,
        size: layout.size,
        scale: layout.scale,
        brightness: layout.brightness,
      );
      await tester.tap(find.byTooltip('主机管理'));
      await tester.pumpAndSettle();
      expect(find.text('添加主机').hitTestable(), findsOneWidget);
      expect(find.text('扫码添加').hitTestable(), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.tap(find.text('关闭'));
      await tester.pumpAndSettle();
    }
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('主机管理直接退出且保留主机列表，再次打开仍可选择原主机', (tester) async {
    final w = await create();
    for (final host in w.hosts) {
      await const ConnectionStore().save(host);
    }
    await mount(tester, w);
    await tester.tap(find.byTooltip('主机管理'));
    await tester.pumpAndSettle();
    // 添加与扫码位于标题右侧，底栏仅保留退出和关闭，避免操作入口重复。
    final exitRect = tester.getRect(find.widgetWithText(TextButton, '退出登录'));
    final closeRect = tester.getRect(find.widgetWithText(TextButton, '关闭'));
    final addRect = tester.getRect(find.widgetWithText(TextButton, '添加主机'));
    final scanRect = tester.getRect(find.widgetWithText(TextButton, '扫码添加'));
    final titleRect = tester.getRect(find.text('主机管理'));
    expect(exitRect.center.dy, closeTo(closeRect.center.dy, 1));
    expect(addRect.center.dy, closeTo(titleRect.center.dy, 1));
    expect(scanRect.center.dy, closeTo(titleRect.center.dy, 1));
    expect(addRect.left, greaterThan(titleRect.right));
    expect(scanRect.left, greaterThan(addRect.right));
    expect(addRect.bottom, lessThan(exitRect.top));
    expect(find.byIcon(Icons.add), findsWidgets);
    expect(find.byIcon(Icons.qr_code_scanner), findsOneWidget);
    expect(exitRect.left, lessThan(closeRect.left));
    await tester.tap(find.text('退出登录'));
    await tester.pumpAndSettle();
    expect(w.ready, isFalse);
    expect(w.hosts, hasLength(2));
    expect(
      (await const ConnectionStore().readAll()).first.token,
      'home-secret',
    );
    expect(await const ConnectionStore().read(), isNull);
    expect(find.text('主机管理'), findsNothing);
    await tester.tap(find.byTooltip('主机管理'));
    await tester.pumpAndSettle();
    expect(find.text('公司电脑'), findsOneWidget);
    expect(find.text('退出登录'), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
