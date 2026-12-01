import 'package:codex_remote/thread_activity.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('等待用户优先于执行中，未知操作结果和断线不伪装为实时状态', () {
    final thread = {'id': 'a', 'status': 'active', 'activeTurnId': 'running'};
    expect(
      describeThread(
        thread,
        requests: [
          {'kind': 'approval'},
        ],
      ).phase,
      ThreadPhase.approval,
    );
    expect(
      describeThread(
        thread,
        requests: [
          {'kind': 'input'},
        ],
      ).phase,
      ThreadPhase.input,
    );
    expect(
      describeThread(
        thread,
        requests: [
          {'kind': 'other'},
        ],
      ).phase,
      ThreadPhase.attention,
    );
    expect(
      describeThread(thread, uncertain: true).phase,
      ThreadPhase.uncertain,
    );
    expect(
      describeThread(
        thread,
        live: false,
        requests: [
          {'kind': 'approval'},
        ],
      ).phase,
      ThreadPhase.unknown,
    );
    expect(describeThread(thread).phase, ThreadPhase.running);
  });

  test('完成、失败和停止来自真实轮次，不把所有 idle 都当作完成', () {
    expect(describeThread({'status': 'idle'}).phase, ThreadPhase.idle);
    for (final entry in {
      'completed': ThreadPhase.completed,
      'failed': ThreadPhase.failed,
      'interrupted': ThreadPhase.stopped,
    }.entries) {
      expect(
        describeThread({
          'status': 'idle',
          'activity': {
            'lastTurn': {'id': 'turn', 'status': entry.key},
          },
        }).phase,
        entry.value,
      );
    }
    expect(describeThread({'status': 'notLoaded'}).phase, ThreadPhase.history);
    expect(describeThread({'status': 'unexpected'}).label, '状态未知');
  });

  test('历史初次建立已读基线，重命名不产生未读，完成版本变化后跨重启保留', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final store = ThreadReadStore(prefs);
    store.observe('home', 'chat', 'old');
    expect(store.unread('home', 'chat'), isFalse);
    // 同一完成编号的标题、项目或更新时间变化不改变阅读记录。
    store.observe('home', 'chat', 'old');
    expect(store.unread('home', 'chat'), isFalse);
    store.observe('home', 'chat', 'new');
    expect(ThreadReadStore(prefs).unread('home', 'chat'), isTrue);
    expect(store.markRead('home', 'chat', 'old'), isFalse);
    expect(store.unread('home', 'chat'), isTrue);
    expect(store.markRead('home', 'chat', 'new'), isTrue);
    expect(ThreadReadStore(prefs).unread('home', 'chat'), isFalse);
  });

  test('未加载会话收到真实完成事件时标未读，主机之间阅读记录互不影响', () async {
    SharedPreferences.setMockInitialValues({});
    final store = ThreadReadStore(await SharedPreferences.getInstance());
    store.observe('home', 'chat', 'done', event: true);
    store.observe('company', 'chat', 'done');
    expect(store.unread('home', 'chat'), isTrue);
    expect(store.unread('company', 'chat'), isFalse);
    expect(store.markRead('company', 'chat', 'done'), isFalse);
    expect(store.unread('home', 'chat'), isTrue);
  });
}
