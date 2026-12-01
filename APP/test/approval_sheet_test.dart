import 'package:flutter/material.dart';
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
  Future<RecordingWorkbench> open(WidgetTester tester, Json request) async {
    SharedPreferences.setMockInitialValues({});
    final w = RecordingWorkbench(await SharedPreferences.getInstance())
      ..ready = true
      ..streamConnected = true
      ..status = {'connected': true}
      ..selected = {
        'id': 'thread',
        'managed': true,
        'controlTarget': 'shared',
        'capabilities': {'approvals': true},
      }
      ..requests = [request];
    addTearDown(w.dispose);
    await tester.pumpWidget(
      MaterialApp(
        theme: RemoteTheme.build(Brightness.light),
        home: Scaffold(
          body: RequestLauncher(w: w, request: request),
        ),
      ),
    );
    await tester.tap(find.text('等待你的审批'));
    await tester.pumpAndSettle();
    return w;
  }

  testWidgets('命令面板只提交主机支持的决定', (tester) async {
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
    expect(find.textContaining('此请求已处理'), findsOneWidget);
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
