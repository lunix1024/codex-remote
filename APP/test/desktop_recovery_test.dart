import 'package:codex_remote/ui/components/desktop_recovery.dart';
import 'package:codex_remote/workbench.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 仅记录点击，不连接用户主机。真实 HTTP 和 SSE 的测试见 workbench_test。
class _Fixture extends Workbench {
  _Fixture(super.prefs);
  final actions = <String>[];

  @override
  Future<void> repairDesktop(
    String action,
    String ticket, {
    bool confirmRestart = false,
  }) async {
    actions.add('$action-$ticket-$confirmRestart');
  }
}

void main() {
  testWidgets('只有主机明确提供修复动作时才有入口，重启必须单独确认', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final w = _Fixture(await SharedPreferences.getInstance())
      ..ready = true
      ..streamConnected = true
      ..address = 'http://example.test';
    addTearDown(w.dispose);
    Future<void> show(String phase, [String? action, bool? forceStop]) async {
      w.status = {
        'connected': false,
        'recovery': {
          'phase': phase,
          'message': '主机在线，正在检查桌面连接。',
          'ticket': 'issued',
          'action': action,
          'forceStop': ?forceStop,
        },
      };
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(width: 320, child: DesktopRecovery(w: w)),
          ),
        ),
      );
    }

    for (final phase in ['disabled', 'manual', 'restarting', 'checking']) {
      await show(phase, 'restart');
      expect(find.text('一键修复'), findsNothing);
    }
    await show('available', 'restart');
    await tester.tap(find.text('一键修复'));
    await tester.pumpAndSettle();
    expect(find.textContaining('整个 ChatGPT'), findsOneWidget);
    expect(find.textContaining('强制结束'), findsNothing);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(w.actions, isEmpty);
    // 同一个客户端切换到新版 Windows 主机后，二次确认必须显示即时结束及数据丢失风险。
    await show('available', 'restart', true);
    await tester.tap(find.text('一键修复'));
    await tester.pumpAndSettle();
    expect(find.textContaining('立即强制结束'), findsOneWidget);
    expect(find.textContaining('未保存的内容可能丢失'), findsOneWidget);
    await tester.tap(find.text('确认重启'));
    await tester.pumpAndSettle();
    await show('available', 'start');
    await tester.tap(find.text('启动 Codex'));
    await tester.pumpAndSettle();
    expect(w.actions, ['restart-issued-true', 'start-issued-false']);
    w.streamConnected = false;
    await show('available', 'restart');
    expect(find.text('一键修复'), findsNothing);
  });
}
