import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:codex_remote/api.dart';
import 'package:codex_remote/requests.dart';
import 'package:codex_remote/workbench.dart';
import 'package:codex_remote/ui/theme/remote_theme.dart';

/// 记录可见表单提交的数据，测试不连接真实主机、不批准真实命令。
class RecordingWorkbench extends Workbench {
  RecordingWorkbench(super.prefs);
  Json? answer;
  @override
  Future<void> respond(Json stale, Json response) async {
    answer = response;
    stale['status'] = 'resolved';
    emit();
  }
}

void main() {
  Future<RecordingWorkbench> open(
    WidgetTester tester,
    Json request, {
    Size size = const Size(390, 844),
    double scale = 1,
    Brightness brightness = Brightness.light,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    SharedPreferences.setMockInitialValues({});
    final w = RecordingWorkbench(await SharedPreferences.getInstance())
      ..ready = true
      ..streamConnected = true
      ..status = {'connected': true}
      ..selected = {
        'id': 'thread',
        'title': '升级项目依赖',
        'cwd': '/workspace',
        'managed': true,
        'controlTarget': 'shared',
        'capabilities': {'approvals': true},
      }
      ..requests = [request];
    addTearDown(w.dispose);
    await tester.pumpWidget(
      MaterialApp(
        theme: RemoteTheme.build(brightness),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(scale)),
          child: child!,
        ),
        home: Scaffold(
          body: RequestLauncher(w: w, request: request),
        ),
      ),
    );
    await tester.tap(
      find.text(
        request['method'] == 'item/tool/requestUserInput' ? '需要你的回答' : '等待你的审批',
      ),
    );
    await tester.pumpAndSettle();
    return w;
  }

  testWidgets('命令审批只提交主机支持的决定，成功后自动返回对话', (tester) async {
    final w = await open(tester, {
      'id': 'request',
      'threadId': 'thread',
      'status': 'pending',
      'method': 'item/commandExecution/requestApproval',
      'params': {
        'availableDecisions': ['decline'],
      },
    });
    expect(find.text('本次允许'), findsNothing);
    expect(find.text('取消'), findsNothing);
    await tester.tap(find.text('拒绝'));
    await tester.pumpAndSettle();
    expect(w.answer, {'decision': 'decline'});
    expect(find.text('操作审批'), findsNothing);
    expect(find.byType(RequestCard), findsNothing);
    expect(w.requests.single['status'], 'resolved');
  });

  testWidgets('独立审批页直接展示命令、理由和执行目录，复制原文和返回均不提交', (tester) async {
    const command = 'pnpm add -D vite@latest';
    // 使用内存剪贴板检查用户真正得到的值，不写入宿主机剪贴板。
    String? copied;
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') copied = call.arguments['text'];
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );
    final w = await open(tester, {
      'id': 'request',
      'threadId': 'thread',
      'status': 'pending',
      'method': 'item/commandExecution/requestApproval',
      'params': {
        'command': command,
        'reason': '需要联网下载开发依赖。',
        'cwd': '/workspace/atlas-web',
        'availableDecisions': ['accept', 'decline'],
      },
    }, brightness: Brightness.dark);
    expect(find.text('操作审批'), findsOneWidget);
    expect(find.text('升级项目依赖'), findsOneWidget);
    expect(find.text(command), findsOneWidget);
    expect(find.text('需要联网下载开发依赖。'), findsOneWidget);
    expect(find.text('/workspace/atlas-web'), findsOneWidget);
    expect(find.text('本次允许').hitTestable(), findsOneWidget);
    expect(find.text('拒绝').hitTestable(), findsOneWidget);
    await tester.tap(find.byTooltip('复制命令'));
    await tester.pumpAndSettle();
    expect(copied, command);
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(w.answer, isNull);
    expect(w.requests.single['status'], 'pending');
  });

  testWidgets('横屏大字号的长命令可以滚动核对再确认', (tester) async {
    final w = await open(
      tester,
      {
        'id': 'request',
        'threadId': 'thread',
        'status': 'pending',
        'method': 'item/commandExecution/requestApproval',
        'params': {'command': 'pnpm test ' * 40},
      },
      size: const Size(812, 375),
      scale: 1.6,
    );
    expect(tester.takeException(), isNull);
    await tester.ensureVisible(find.text('本次允许'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('本次允许'));
    await tester.pumpAndSettle();
    expect(w.answer, {'decision': 'accept'});
    expect(tester.takeException(), isNull);
  });

  testWidgets('断线及未知回执不会再次提交，换主机后同名请求也会失效', (tester) async {
    final w = await open(tester, {
      'id': 'request',
      'threadId': 'thread',
      'status': 'pending',
      'method': 'item/fileChange/requestApproval',
      'params': {
        'changes': ['test.dart'],
      },
    });
    w.streamConnected = false;
    w.emit();
    await tester.pumpAndSettle();
    await tester.tap(find.text('本次允许'));
    expect(w.answer, isNull);
    w.streamConnected = true;
    w.requests.single['status'] = 'unknown';
    w.emit();
    await tester.pumpAndSettle();
    await tester.tap(find.text('本次允许'));
    expect(w.answer, isNull);
    expect(find.textContaining('提交结果待确认'), findsOneWidget);
    w.address = 'http://other.host:3210/';
    w.requests.single['status'] = 'pending';
    w.emit();
    await tester.pumpAndSettle();
    expect(find.text('本次允许'), findsNothing);
    expect(find.textContaining('此请求已处理'), findsOneWidget);
  });

  testWidgets('仅支持整会话放行的请求不会自动映射为本次允许', (tester) async {
    final w = await open(tester, {
      'id': 'request',
      'threadId': 'thread',
      'status': 'pending',
      'method': 'item/commandExecution/requestApproval',
      'params': {
        'availableDecisions': ['acceptForSession'],
      },
    });
    expect(find.text('本次允许'), findsNothing);
    expect(find.text('拒绝'), findsNothing);
    expect(find.textContaining('需要在 Codex 桌面处理'), findsOneWidget);
    expect(w.answer, isNull);
  });

  testWidgets('补充回答验证必填，保留多选、单选和私密原文', (tester) async {
    final w = await open(tester, {
      'id': 'request',
      'threadId': 'thread',
      'status': 'pending',
      'method': 'item/tool/requestUserInput',
      'params': {
        'isBlocking': false,
        'questions': [
          {
            'id': 'mode',
            'question': '模式',
            'options': [
              {'label': '甲'},
              {'label': '乙'},
            ],
          },
          {
            'id': 'color',
            'question': '选择颜色',
            'isMultiple': true,
            'options': [
              {'label': '红色'},
              {'label': '蓝色'},
            ],
          },
          {'id': 'private', 'question': '补充内容', 'isSecret': true},
        ],
      },
    });
    expect(find.textContaining('可以稍后回答'), findsOneWidget);
    await tester.ensureVisible(find.text('提交回答'));
    await tester.tap(find.text('提交回答'));
    await tester.pumpAndSettle();
    expect(w.answer, isNull);
    expect(find.textContaining('请回答每个问题'), findsOneWidget);
    for (final label in ['甲', '乙', '红色', '蓝色']) {
      await tester.ensureVisible(find.text(label));
      await tester.tap(find.text(label));
      await tester.pumpAndSettle();
    }
    final field = find.byType(TextField);
    expect(tester.widget<TextField>(field).obscureText, isTrue);
    await tester.enterText(field, '  示例  ');
    await tester.ensureVisible(find.text('提交回答'));
    await tester.tap(find.text('提交回答'));
    await tester.pumpAndSettle();
    expect(w.answer, {
      'answers': {
        'mode': {
          'answers': ['乙'],
        },
        'color': {
          'answers': ['红色', '蓝色'],
        },
        'private': {
          'answers': ['  示例  '],
        },
      },
    });
    expect(find.text('补充信息'), findsNothing);
  });

  testWidgets('本轮权限面板保留权限对象与作用域', (tester) async {
    final permissions = {
      'network': {'enabled': true},
    };
    final w = await open(tester, {
      'id': 'request',
      'threadId': 'thread',
      'status': 'pending',
      'method': 'item/permissions/requestApproval',
      'params': {'permissions': permissions},
    });
    await tester.tap(find.text('允许本轮权限'));
    await tester.pumpAndSettle();
    expect(w.answer, {'permissions': permissions, 'scope': 'turn'});
  });

  testWidgets('桌面解决请求后旧面板撤掉提交入口', (tester) async {
    final w = await open(tester, {
      'id': 'request',
      'threadId': 'thread',
      'status': 'pending',
      'method': 'item/fileChange/requestApproval',
      'params': {},
    });
    w.requests = [];
    w.emit();
    await tester.pumpAndSettle();
    expect(find.text('本次允许'), findsNothing);
    expect(w.answer, isNull);
    expect(find.textContaining('此请求已处理'), findsOneWidget);
  });
}
