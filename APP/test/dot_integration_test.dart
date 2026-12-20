import 'dart:async';
import 'dart:io';

import 'package:codex_remote/api.dart';
import 'package:codex_remote/dot_session.dart';
import 'package:flutter_test/flutter_test.dart';

/// 由 Rust 联调夹具注入本次随机端口和临时口令。拒绝非本机、未指定端口和带
/// 登录参数的地址，不读取 APP 已保存的主机、系统钥匙串或真实 Codex 登录。
void main() {
  final address = Platform.environment['CODEX_REMOTE_DOT_FIXTURE_URL'];
  final token = Platform.environment['CODEX_REMOTE_DOT_FIXTURE_TOKEN'];
  test(
    '本地 Rust 模拟主机经现有登录和独立 Dot SSE 更新消息，发送测试文字并接收回复',
    () async {
      final base = Uri.tryParse(address ?? '');
      if (base == null ||
          base.scheme != 'http' ||
          base.host != '127.0.0.1' ||
          !base.hasPort ||
          base.port <= 0 ||
          base.userInfo.isNotEmpty ||
          base.hasQuery ||
          base.hasFragment ||
          (base.path.isNotEmpty && base.path != '/') ||
          token == null ||
          token.isEmpty) {
        fail('仅允许带有临时口令的本机 Dot 模拟主机。');
      }
      // 只有确认指向本机测试进程后，才把 Flutter 的 HTTP 替身恢复为真实网络。
      TestWidgetsFlutterBinding.ensureInitialized();
      HttpOverrides.global = null;
      final api = RemoteApi(base);
      final session = DotSession(api);
      try {
        await api.json('/api/login', body: {'password': token});
        final status = await api.json('/api/status');
        expect(object(status['dot'])['enabled'], isTrue);
        expect(object(status['dot'])['available'], isTrue);
        const question = (
          time: '09:41',
          speaker: 'you',
          text: '你好',
          mine: true,
        );
        const answer = (
          time: '09:42',
          speaker: 'dot',
          text: '收到消息',
          mine: false,
        );
        const followup = (
          time: '09:43',
          speaker: 'you',
          text: '123',
          mine: true,
        );
        const reply = (
          time: '09:44',
          speaker: 'dot',
          text: '测试回复',
          mine: false,
        );
        final initial = Completer<void>();
        final replied = Completer<void>();
        var sawFirst = false;
        session.addListener(() {
          final pending = initial.isCompleted ? replied : initial;
          if (pending.isCompleted) return;
          if (session.error != null) {
            // 不把任何未知的主机响应或正文带到联调日志中。
            pending.complete();
          } else if (session.messages case final messages?) {
            // loading、发送状态和消息都会触发通知。按实际快照进度等待，不按通知数量计数。
            if (messages.length == 1 && messages.single == question) {
              sawFirst = true;
            }
            if (!initial.isCompleted && messages.length == 2) {
              initial.complete();
            }
            if (messages.length == 4 && !replied.isCompleted) {
              replied.complete();
            }
          }
        });
        session.setVisible(true);
        await initial.future.timeout(const Duration(seconds: 20));
        // 只输出比对结果，夹具配置错误时也不把未知的屏幕正文输出到联调日志。
        expect(session.error == null && sawFirst, isTrue);
        final before = session.messages!;
        expect(before.length, 2);
        expect(before.first == question && before.last == answer, isTrue);
        expect(session.readyToSend, isTrue);

        // 刷新会重开模拟终端。必须立刻可看上一屏，但拿到新租约也不能
        // 提前发送。若旧快照被误当作新鲜数据，模拟终端将收到错误文字。
        final refreshed = Completer<void>();
        var cachedAfterLease = false;
        void checkRefresh() {
          if (refreshed.isCompleted) return;
          if (session.hasLease && session.showingCached) {
            cachedAfterLease = !session.readyToSend;
          }
          if (session.error != null ||
              (!session.syncing && session.messages?.length == 2)) {
            refreshed.complete();
          }
        }

        session.addListener(checkRefresh);
        session.refresh();
        expect(session.showingCached, isTrue);
        expect(session.messages, same(before));
        expect(session.readyToSend, isFalse);
        await session.send('不应送出');
        await refreshed.future.timeout(const Duration(seconds: 20));
        session.removeListener(checkRefresh);
        expect(cachedAfterLease, isTrue);
        expect(session.showingCached, isFalse);
        expect(session.readyToSend, isTrue);
        await session.send(followup.text);
        expect(session.sendState, DotSendState.echoed);
        // 主机可能将本人回显与对方回复合并成一帧，最终快照需完整且只出现一次本人消息。
        await replied.future.timeout(const Duration(seconds: 20));
        expect(session.error == null, isTrue);
        final after = session.messages!;
        expect(after.length, 4);
        expect(after[0] == question && after[1] == answer, isTrue);
        expect(after[2] == followup && after[3] == reply, isTrue);

        // 第二次粘贴时模拟终端故意显示不一致的数字。无论 HTTP 409 还是
        // SSE 取消通知先到，都要明确提示未提交，不能同时要求用户去核对。
        final cancelled = Completer<void>();
        session.addListener(() {
          if (!cancelled.isCompleted && session.error != null) {
            cancelled.complete();
          }
        });
        await session.send('987');
        await cancelled.future.timeout(const Duration(seconds: 10));
        expect(session.sendState, DotSendState.rejected);
        expect(session.error, contains('已取消发送'));
      } finally {
        session.dispose();
        api.close();
      }
    },
    skip: address == null && token == null,
    timeout: const Timeout(Duration(seconds: 75)),
  );
}
