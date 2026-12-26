import 'dart:async';

import 'package:codex_remote/api.dart';
import 'package:codex_remote/conversation.dart';
import 'package:codex_remote/ui/theme/remote_theme.dart';
import 'package:codex_remote/workbench.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _suggestion = {
  'threadId': 'a',
  'sourceTurnId': 'done',
  'text': '请补充一下测试。',
};

/// 只替换传输层。快照在请求开始时固定，测试可以精确安排 SSE 先到、旧详情后到的顺序。
class _Host extends RemoteApi {
  _Host() : super(Uri.parse('http://localhost/'));

  final stream = StreamController<Json>.broadcast();
  Json? suggestion = _suggestion;
  String turnStatus = 'completed';
  Completer<void>? delay;
  final writes = <String>[];

  @override
  Stream<Json> events({bool timeline = false}) => stream.stream;

  @override
  Future<Json> json(String path, {Json? body}) async {
    if (body != null) writes.add(path);
    if (path == '/api/status') return {'connected': true};
    if (!path.startsWith('/api/threads/')) return {};
    final result = {
      'thread': {
        'id': Uri.parse(path).pathSegments.last,
        'managed': true,
        'controlTarget': 'shared',
        'capabilities': {'send': true},
      },
      'turns': [
        {'id': 'done', 'status': turnStatus, 'items': []},
      ],
      'promptSuggestion': ?suggestion,
    };
    await delay?.future;
    return result;
  }

  Future<void> event(Json value) async {
    stream.add(value);
    await Future<void>.delayed(Duration.zero);
  }

  @override
  void close() {
    unawaited(stream.close());
    super.close();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _Host host;
  late Workbench w;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    host = _Host();
    w = Workbench(await SharedPreferences.getInstance())
      ..api = host
      ..ready = true
      ..setForeground(true);
    await host.event({
      'kind': 'status',
      'data': {'connected': true},
    });
  });
  tearDown(() => w.dispose());

  test('只显示当前会话最后成功轮次的建议，旧主机、异常和过期事件均不影响草稿', () async {
    await w.select('b');
    expect(w.promptSuggestion, isNull);
    for (final status in ['failed', 'interrupted', 'inProgress']) {
      host.turnStatus = status;
      await w.select('a');
      expect(w.promptSuggestion, isNull);
    }
    host.turnStatus = 'completed';
    host.suggestion = null;
    await w.refreshDetail();
    expect(w.promptSuggestion, isNull);
    Future<void> suggest(Json override) =>
        host.event({'kind': 'prompt-suggestion', ..._suggestion, ...override});
    await suggest({});
    final current = w.promptSuggestion!;
    await suggest({'threadId': 'b'});
    await suggest({'sourceTurnId': 'old'});
    await suggest({'text': false});
    await suggest({'text': '  '});
    await suggest({'text': '长' * 3000});
    expect(w.promptSuggestion, same(current));
    expect(w.draft, isEmpty);
    expect(w.prefs.getKeys().where((key) => key.contains('draft:')), isEmpty);
    w.setDraft(' ');
    expect(w.acceptPromptSuggestion(current), isFalse);
    expect(w.draft, ' ');
    w.setDraft('');
    await host.event({
      'kind': 'protocol',
      'method': 'thread/closed',
      'params': {'threadId': 'a'},
    });
    expect(w.promptSuggestion, isNull);
    await suggest({});
    expect(w.promptSuggestion, isNotNull);
    await host.event({
      'kind': 'protocol',
      'method': 'turn/started',
      'params': {
        'threadId': 'a',
        'turn': {'id': 'next', 'status': 'inProgress'},
      },
    });
    await suggest({});
    expect(w.acceptPromptSuggestion(current), isFalse);
    expect(w.promptSuggestion, isNull);
    expect(host.writes, isEmpty);
  });

  test('首次详情验证暂存建议，旧轮次事件不能挤掉当前轮次的建议', () async {
    host.delay = Completer<void>();
    final opening = w.select('a');
    await host.event({
      'kind': 'prompt-suggestion',
      ..._suggestion,
      'sourceTurnId': 'old',
      'text': '上一轮',
    });
    host.delay!.complete();
    await opening;
    expect(w.promptSuggestion!.text, _suggestion['text']);
  });

  test('SSE 先于初次详情时保留更新，换号和断线后迟到快照不能恢复旧建议', () async {
    host.delay = Completer<void>();
    final opening = w.select('a');
    await host.event({
      'kind': 'prompt-suggestion',
      ..._suggestion,
      'text': '新建议',
    });
    expect(w.promptSuggestion, isNull);
    host.delay!.complete();
    await opening;
    expect(w.promptSuggestion!.text, '新建议');
    for (final event in [
      {'kind': 'codex-info-invalidated', 'clear': true},
      {
        'kind': 'status',
        'data': {'connected': false},
      },
    ]) {
      final seen = w.promptSuggestion!;
      host.delay = Completer<void>();
      final pending = w.refreshDetail();
      await host.event(event);
      host.delay!.complete();
      await pending;
      expect(w.promptSuggestion, isNull);
      expect(w.acceptPromptSuggestion(seen), isFalse);
      if (w.connected) await w.refreshDetail();
    }
    expect(host.writes, isEmpty);
  });

  testWidgets('重复详情不延长本地十分钟有效期', (tester) async {
    await w.select('a');
    final initial = w.promptSuggestion!;
    await tester.pump(const Duration(minutes: 9));
    await w.refreshDetail();
    expect(w.promptSuggestion, same(initial));
    await tester.pump(const Duration(minutes: 1));
    expect(w.acceptPromptSuggestion(initial), isFalse);
    expect(w.promptSuggestion, isNull);
  });

  for (final dark in [false, true]) {
    testWidgets(dark ? '深色大字键盘下 Tab 只填入可编辑草稿' : '浅色窄屏点击只填入可编辑草稿', (
      tester,
    ) async {
      final text = '根据刚才的修改，请检查相关功能。' * 10;
      host.suggestion = {..._suggestion, 'text': text};
      await w.select('a');
      final view = tester.view;
      view.devicePixelRatio = 1;
      view.physicalSize = const Size(340, 680);
      if (dark) view.viewInsets = const FakeViewPadding(bottom: 335);
      addTearDown(view.resetDevicePixelRatio);
      addTearDown(view.resetPhysicalSize);
      addTearDown(view.resetViewInsets);
      await tester.pumpWidget(
        MaterialApp(
          theme: RemoteTheme.build(dark ? Brightness.dark : Brightness.light),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(dark ? 2 : 1)),
            child: child!,
          ),
          home: Scaffold(
            body: ListenableBuilder(
              listenable: w,
              builder: (context, _) => Conversation(w: w),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final field = find.byType(TextField);
      final button = find.widgetWithText(TextButton, '填入');
      expect(button, findsOneWidget);
      expect(tester.widget<TextField>(field).controller!.text, isEmpty);
      if (dark) {
        await tester.tap(field);
        await tester.pumpAndSettle();
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      } else {
        await tester.tap(button);
      }
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(tester.widget<TextField>(field).focusNode!.hasFocus, isTrue);
      expect(tester.widget<TextField>(field).controller!.text, text);
      expect(w.draft, text);
      expect(button, findsNothing);
      await tester.enterText(field, '手动改写');
      await w.refreshDetail();
      expect(w.draft, '手动改写');
      await tester.enterText(field, '');
      await w.select('b');
      await w.select('a');
      await tester.pumpAndSettle();
      expect(w.promptSuggestion, isNull);
      expect(host.writes, isEmpty);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }
}
