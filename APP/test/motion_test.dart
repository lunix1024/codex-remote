import 'package:codex_remote/ui/motion/remote_motion.dart';
import 'package:codex_remote/ui/theme/remote_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// 检验用户可见的交互约束：退出入口立刻失效、快速反向仍可用、减少动画立即显示。
void main() {
  Widget app(Widget child, {bool reduce = false}) => MaterialApp(
    theme: RemoteTheme.build(Brightness.light),
    builder: (context, body) => MediaQuery(
      data: MediaQuery.of(context).copyWith(disableAnimations: reduce),
      child: RemoteMotionHost(child: body!),
    ),
    home: Scaffold(body: Center(child: child)),
  );

  testWidgets('收起开始即撤销点击、焦点与读屏，快速展开衔接当前尺寸', (tester) async {
    final visible = ValueNotifier(true);
    final focus = FocusNode();
    addTearDown(visible.dispose);
    addTearDown(focus.dispose);
    final semantics = tester.ensureSemantics();
    var taps = 0;
    await tester.pumpWidget(
      app(
        ValueListenableBuilder<bool>(
          valueListenable: visible,
          builder: (context, value, _) => RemoteVisibility(
            key: const ValueKey('visibility'),
            visible: value,
            child: SizedBox(
              width: 240,
              height: 100,
              child: TextButton(
                focusNode: focus,
                onPressed: () => taps++,
                child: const Text('可处理请求'),
              ),
            ),
          ),
        ),
      ),
    );
    focus.requestFocus();
    await tester.pumpAndSettle();
    expect(focus.hasFocus, isTrue);
    final point = tester.getCenter(find.text('可处理请求'));
    visible.value = false;
    await tester.pump();
    await tester.tapAt(point);
    expect(taps, 0);
    // 检查实际读屏树；退出副本仍挂载时，按元素查 label 可能读到已脱离树的缓存节点。
    expect(
      tester.getSemantics(find.byType(Scaffold)).toStringDeep(),
      isNot(contains('可处理请求')),
    );
    await tester.pump(const Duration(milliseconds: 50));
    expect(focus.hasFocus, isFalse);
    final partial = tester
        .getSize(find.byKey(const ValueKey('visibility')))
        .height;
    expect(partial, inExclusiveRange(0, 100));
    visible.value = true;
    await tester.pump();
    expect(
      tester.getSize(find.byKey(const ValueKey('visibility'))).height,
      closeTo(partial, .01),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('可处理请求'));
    expect(taps, 1);
    expect(tester.takeException(), isNull);
    semantics.dispose();
  });

  testWidgets('列表连续删除再添加同一项没有重复入口，减少动画不残留占位', (tester) async {
    final entries = ValueNotifier(<String>['甲', '乙']);
    final reduce = ValueNotifier(false);
    addTearDown(entries.dispose);
    addTearDown(reduce.dispose);
    var taps = 0;
    await tester.pumpWidget(
      ValueListenableBuilder<bool>(
        valueListenable: reduce,
        builder: (context, value, _) => app(
          ValueListenableBuilder<List<String>>(
            valueListenable: entries,
            builder: (context, values, _) => RemoteItemGroup(
              children: [
                for (final item in values)
                  TextButton(
                    key: ValueKey(item),
                    onPressed: () => taps++,
                    child: Text(item),
                  ),
              ],
            ),
          ),
          reduce: value,
        ),
      ),
    );
    final point = tester.getCenter(find.text('甲'));
    entries.value = ['乙'];
    await tester.pump();
    await tester.tapAt(point);
    expect(taps, 0);
    await tester.pump(const Duration(milliseconds: 50));
    entries.value = ['甲', '乙'];
    await tester.pumpAndSettle();
    expect(find.text('甲'), findsOneWidget);
    await tester.tap(find.text('甲'));
    expect(taps, 1);
    reduce.value = true;
    await tester.pumpAndSettle();
    entries.value = ['乙'];
    await tester.pump();
    await tester.pump();
    expect(find.text('甲'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('状态替换的旧内容不能继续接收点击', (tester) async {
    final state = ValueNotifier(false);
    addTearDown(state.dispose);
    var oldTaps = 0, newTaps = 0;
    await tester.pumpWidget(
      app(
        ValueListenableBuilder<bool>(
          valueListenable: state,
          builder: (context, value, _) => RemoteSwap(
            child: TextButton(
              key: ValueKey(value),
              onPressed: value ? () => newTaps++ : () => oldTaps++,
              child: Text(value ? '新操作' : '旧操作'),
            ),
          ),
        ),
      ),
    );
    state.value = true;
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    await tester.tap(find.text('新操作'));
    expect(oldTaps, 0);
    expect(newTaps, 1);
    await tester.pumpAndSettle();
    expect(find.text('旧操作'), findsNothing);
  });

  testWidgets('减少动画时入场立即可见，身份变化保留输入状态', (tester) async {
    final identity = ValueNotifier(0);
    addTearDown(identity.dispose);
    await tester.pumpWidget(
      app(
        ValueListenableBuilder<int>(
          valueListenable: identity,
          builder: (context, value, _) =>
              RemoteEntrance(identity: value, child: const TextField()),
        ),
        reduce: true,
      ),
    );
    await tester.pump();
    await tester.enterText(find.byType(TextField), '输入中的草稿');
    identity.value = 1;
    await tester.pump();
    expect(find.text('输入中的草稿'), findsOneWidget);
    final opacity = tester.widget<FadeTransition>(
      find
          .descendant(
            of: find.byType(RemoteEntrance),
            matching: find.byType(FadeTransition),
          )
          .first,
    );
    expect(opacity.opacity.value, 1);
    expect(tester.takeException(), isNull);
  });
}
