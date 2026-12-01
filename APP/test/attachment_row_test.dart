import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:codex_remote/conversation.dart';
import 'package:codex_remote/outgoing_attachment.dart';
import 'package:codex_remote/ui/components/attachment_tile.dart';
import 'package:codex_remote/workbench.dart';

/// 测量真实消息和输入草稿的渲染位置，锁住附件混排、换行和单图居中的回归。
void main() {
  late Workbench w;
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    w = Workbench(await SharedPreferences.getInstance())
      ..selected = {'id': 'row-test', 'cwd': r'D:\repo'};
  });
  tearDown(() => w.dispose());

  Future<void> mount(WidgetTester tester, Widget child) async {
    tester.view.physicalSize = const Size(360, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: SizedBox(width: 360, child: child)),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('已发送图片和文件等高单排，图片优先，溢出数量随滚动消失', (tester) async {
    await mount(
      tester,
      Message(
        w: w,
        item: {
          'type': 'userMessage',
          'content': [
            {'type': 'mention', 'name': '第一份.pdf', 'path': r'D:\repo\第一份.pdf'},
            {'type': 'localImage', 'name': '截图.png', 'path': r'D:\repo\截图.png'},
            {
              'type': 'mention',
              'name': '第二份.docx',
              'path': r'D:\repo\第二份.docx',
            },
          ],
        },
      ),
    );
    final tiles = find.byType(AttachmentTile);
    expect(tiles, findsNWidgets(3));
    final image = find.byWidgetPredicate(
      (widget) => widget is AttachmentTile && widget.source.image,
    );
    final imageRect = tester.getRect(image);
    expect(imageRect.height, 88);
    expect(imageRect.width, 88);
    for (final tile in tiles.evaluate()) {
      final rect = tester.getRect(find.byWidget(tile.widget));
      expect(rect.top, imageRect.top);
      expect(rect.height, imageRect.height);
      if (tile.widget != tester.widget(image)) {
        expect(rect.left, greaterThan(imageRect.left));
      }
    }
    expect(find.byTooltip('共 3 个附件，向左滑动查看'), findsOneWidget);
    await tester.drag(
      find.byType(SingleChildScrollView).first,
      const Offset(-600, 0),
    );
    await tester.pumpAndSettle();
    expect(find.byTooltip('共 3 个附件，向左滑动查看'), findsNothing);
    final last = find.byWidgetPredicate(
      (widget) => widget is AttachmentTile && widget.source.name == '第二份.docx',
    );
    expect(tester.getRect(last).right, lessThanOrEqualTo(360));
    expect(tester.takeException(), isNull);
  });

  testWidgets('单张草稿图片紧贴输入框左侧，不因父列默认居中而偏移', (tester) async {
    w.draftAttachments = [
      const OutgoingAttachment(
        id: 'one',
        path: '/missing-test.png',
        name: '截图.png',
        size: 1,
        image: true,
        mime: 'image/png',
      ),
    ];
    await mount(
      tester,
      Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          DraftAttachmentStrip(w: w),
          const SizedBox(width: 360, height: 48),
        ],
      ),
    );
    final image = find.byType(Image);
    expect(tester.getRect(image).left, lessThanOrEqualTo(8));
    expect(tester.getSize(image), const Size(88, 88));
    expect(find.byTooltip('共 1 个附件，向左滑动查看'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('草稿按图片再文件排列，溢出附件可横向查看并移除', (tester) async {
    w.draftAttachments = [
      const OutgoingAttachment(
        id: 'pdf',
        path: '/one.pdf',
        name: '第一份.pdf',
        size: 1,
        image: false,
        mime: 'application/pdf',
      ),
      const OutgoingAttachment(
        id: 'image',
        path: '/missing-test.png',
        name: '截图.png',
        size: 1,
        image: true,
        mime: 'image/png',
      ),
      const OutgoingAttachment(
        id: 'doc',
        path: '/two.docx',
        name: '第二份.docx',
        size: 1,
        image: false,
        mime: 'application/octet-stream',
      ),
    ];
    await mount(
      tester,
      Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          DraftAttachmentStrip(w: w),
          const SizedBox(width: 360, height: 48),
        ],
      ),
    );
    expect(
      tester.getRect(find.byType(Image)).left,
      lessThan(tester.getRect(find.text('第一份.pdf')).left),
    );
    expect(find.byTooltip('共 3 个附件，向左滑动查看'), findsOneWidget);
    await tester.drag(
      find.byType(SingleChildScrollView),
      const Offset(-600, 0),
    );
    await tester.pumpAndSettle();
    expect(find.byTooltip('共 3 个附件，向左滑动查看'), findsNothing);
    await tester.tap(find.byTooltip('移除第二份.docx'));
    expect(w.draftAttachments.map((file) => file.id), ['pdf', 'image']);
    expect(tester.takeException(), isNull);
  });
}
