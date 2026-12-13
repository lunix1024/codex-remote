import 'dart:io';
import 'dart:ui' as ui;

import 'package:codex_remote/conversation.dart';
import 'package:codex_remote/ui/components/file_change_preview.dart';
import 'package:codex_remote/ui/components/workspace_header.dart';
import 'package:codex_remote/ui/theme/remote_theme.dart';
import 'package:codex_remote/workbench.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 只替代工具详情和中断两条网络请求，其余使用实际会话、控制器和组件树。
class _ChatFixture extends Workbench {
  _ChatFixture(super.prefs);
  int reads = 0, stops = 0;
  @override
  Future<void> stop() async {
    stops++;
  }

  @override
  Future<void> loadItemDetail(String turnId, String itemId) async {
    reads++;
    itemDetails['$turnId/$itemId'] = {
      'loaded': true,
      'item': itemId == 'test'
          ? {
              'id': itemId,
              'type': 'commandExecution',
              'status': 'inProgress',
              'command': 'pnpm test',
            }
          : {
              'id': itemId,
              'type': 'fileChange',
              'status': 'completed',
              'changes': [
                {
                  'path': 'src/pages/Home.tsx',
                  'diff': '@@ -1,3 +1,4 @@\n <ProductImage\n-  loading="eager"\n+  loading="lazy"\n+  decoding="async"\n />\n',
                },
                {
                  'path': r'src\ui\Cover.tsx',
                  'diff': '-  loading="lazy"\n+  fetchPriority="high"',
                },
              ],
            },
    };
    emit();
  }
}

void main() {
  test('差异统计剔除路径和块头，但保留内容里与标记相似的行', () {
    final patch = FilePatch.fromJson({
      'path': r'D:\src\Home.tsx',
      'diff': '--- a/Home.tsx\r\n+++ b/Home.tsx\r\n@@ -1 +1 @@\r\n--- 旧\r\n+++ 新\r\n@@ -3 +4 @@\r\n+新增\r\n',
    });
    expect(patch.name, 'Home.tsx');
    expect(patch.total, (added: 2, removed: 1));
    final raw = FilePatch.fromJson({
      'diff': '+foo\n\nbar\n',
      'kind': {'type': 'add'},
    });
    expect(raw.total, (added: 3, removed: 0));
    expect(FilePatch.fromJson({'kind': 'delete', 'diff': 'line'}).total, (
      added: 0,
      removed: 1,
    ));
    expect(FilePatch.aggregate([patch, raw]), (added: 5, removed: 1));
    expect(
      FilePatch.aggregate([
        patch,
        FilePatch.fromJson({'kind': 'update', 'diff': '二进制文件'}),
      ]),
      isNull,
    );
    expect(FilePatch.fromJson({'path': '没有详情'}).total, isNull);
  });

  for (final brightness in Brightness.values) {
    testWidgets('$brightness 延迟差异按需读取、支持多文件与停止确认，切轮不误停', (tester) async {
      // 如本机已安装中文和图标字体，输出便于检查像素插画与代码行对齐的实际渲染图。
      await tester.runAsync(() async {
        for (final (name, path) in [
          ('Roboto', 'C:/Windows/Fonts/msyh.ttc'),
          (
            'MaterialIcons',
            '${Platform.environment['FLUTTER_ROOT']}/bin/cache/artifacts/material_fonts/materialicons-regular.otf',
          ),
          ('monospace', 'C:/Windows/Fonts/consola.ttf'),
        ]) {
          final file = File(path);
          if (await file.exists()) {
            await (FontLoader(name)..addFont(
                  Future.value(ByteData.sublistView(await file.readAsBytes())),
                ))
                .load();
          }
        }
      });
      SharedPreferences.setMockInitialValues({});
      final start = DateTime.now().millisecondsSinceEpoch - 138000;
      final w = _ChatFixture(await SharedPreferences.getInstance())
        ..ready = true
        ..streamConnected = true
        ..status = {'connected': true}
        ..projects = [
          {'id': 'atlas', 'name': 'atlas-web', 'path': '/repo'},
        ]
        ..selected = {
          'id': 'chat',
          'title': '优化首页加载速度',
          'projectId': 'atlas',
          'cwd': '/repo',
          'activeTurnId': 'turn',
          'managed': true,
          'controlTarget': 'shared',
          'capabilities': {'send': true, 'steer': true, 'interrupt': true},
          'settings': {
            'model': 'GPT-5.4',
            'effort': 'high',
            'approvalsReviewer': 'user',
          },
        }
        ..turns = [
          {
            'id': 'turn',
            'status': 'inProgress',
            'startedAtMs': start,
            'itemsView': 'timeline',
            'items': [
              {
                'id': 'prompt',
                'type': 'userMessage',
                'content': [
                  {'type': 'text', 'text': '帮我优化首页的加载速度，重点看一下首屏图片和资源加载。'},
                ],
              },
              {
                'id': 'reply',
                'type': 'agentMessage',
                'phase': 'commentary',
                'text': '已改为优先加载首屏封面，其他图片在接近可视区域时再加载。',
              },
              {
                'id': 'read',
                'type': 'commandExecution',
                'status': 'completed',
                'title': '已查看 3 个文件',
                'detailsDeferred': true,
              },
              {
                'id': 'edit',
                'type': 'fileChange',
                'status': 'completed',
                'title': '修改 Home.tsx、Cover.tsx',
                'fileCount': 2,
                'added': 3,
                'removed': 2,
                'detailsDeferred': true,
              },
              {
                'id': 'test',
                'type': 'commandExecution',
                'status': 'inProgress',
                'title': '运行测试',
                'detailsDeferred': true,
              },
            ],
          },
        ];
      addTearDown(w.dispose);
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 844);
      tester.platformDispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures(disableAnimations: true);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(
        tester.platformDispatcher.clearAccessibilityFeaturesTestValue,
      );
      // AssetBundle 异步解码图片，在真实事件循环中预热，保证首张截图也有像素头像。
      await tester.pumpWidget(const MaterialApp(home: SizedBox.shrink()));
      await tester.runAsync(
        () => precacheImage(
          const AssetImage('assets/pixel/bot.png'),
          tester.element(find.byType(Navigator)),
        ),
      );
      final boundary = GlobalKey();
      await tester.pumpWidget(
        RepaintBoundary(
          key: boundary,
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: RemoteTheme.build(brightness),
            home: Scaffold(
              body: ListenableBuilder(
                listenable: w,
                builder: (context, _) => Column(
                  children: [
                    WorkspaceHeader(w: w, wide: false, onNew: () {}),
                    Expanded(child: Conversation(w: w)),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('已修改 2 个文件'), findsOneWidget);
      expect(find.text('+3  −2'), findsOneWidget);
      expect(w.reads, 0);
      await tester.tap(find.text('已修改 2 个文件'));
      await tester.pumpAndSettle();
      expect(w.reads, 1);
      expect(find.text('+  loading="lazy"'), findsOneWidget);
      expect(find.text('+2  −1'), findsOneWidget);
      expect(find.text('正在运行测试'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.runAsync(() async {
        final image =
            await (boundary.currentContext!.findRenderObject()
                    as RenderRepaintBoundary)
                .toImage();
        final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
        final file = File('build/verification/chat-${brightness.name}.png');
        await file.parent.create(recursive: true);
        await file.writeAsBytes(bytes!.buffer.asUint8List());
        image.dispose();
      });
      await tester.tap(find.text('查看全部改动 · 2 个文件'));
      await tester.pumpAndSettle();
      expect(find.text('文件改动'), findsOneWidget);
      expect(find.byTooltip('查看文件'), findsNWidgets(2));
      expect(find.text('+  fetchPriority="high"'), findsOneWidget);
      expect(w.reads, 1);
      await tester.tap(find.byTooltip('关闭'));
      await tester.pumpAndSettle();
      // 运行中的命令详情从底部状态名进入，详情页与会话里的展开行共用读取结果。
      await tester.tap(find.text('正在运行测试'));
      await tester.pumpAndSettle();
      expect(find.text('执行详情'), findsOneWidget);
      expect(find.text('pnpm test'), findsOneWidget);
      expect(w.reads, 2);
      await tester.tap(find.byTooltip('关闭'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('运行测试'));
      await tester.pumpAndSettle();
      expect(find.text('pnpm test'), findsOneWidget);
      expect(w.reads, 2);
      await tester.tap(find.byTooltip('停止任务'));
      await tester.pumpAndSettle();
      expect(w.stops, 0);
      w.selected = {...w.selected!, 'activeTurnId': 'different'};
      w.emit();
      await tester.pumpAndSettle();
      await tester.tap(find.text('停止任务'));
      await tester.pumpAndSettle();
      expect(w.stops, 0);
      await tester.tap(find.byTooltip('停止任务'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('停止任务'));
      await tester.pumpAndSettle();
      expect(w.stops, 1);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }
}
