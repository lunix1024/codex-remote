import 'dart:async';
import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import 'api.dart';

/// 会话主状态与未读相互独立：执行图标说明当前进展，蓝点说明是否看过最新完成结果。
enum ThreadPhase {
  idle,
  running,
  completed,
  stopped,
  failed,
  approval,
  input,
  attention,
  uncertain,
  history,
  unknown,
}

class ThreadIndicator {
  const ThreadIndicator(this.phase, this.label);
  final ThreadPhase phase;
  final String label;
}

/// 异步通知也有 delivery，只有带完整题干的异步消息才需要回复。
/// 普通问句、工具活动、异步通知及进度说明都不改变待答状态。
bool isAsyncQuestion(Json item) {
  if (item['type'] != 'agentMessage' || item['delivery'] != 'async') {
    return false;
  }
  final questions = objects(item['questions']);
  return item['id'] is String &&
      (item['id'] as String).isNotEmpty &&
      questions.isNotEmpty &&
      questions.every(
        (q) => q['title'] is String && (q['title'] as String).trim().isNotEmpty,
      );
}

bool closesAsyncQuestion(Json item) =>
    item['type'] == 'userMessage' ||
    (item['type'] == 'agentMessage' &&
        item['phase'] == 'final_answer' &&
        item['delivery'] != 'async');

/// 异步提问不创建原生审批请求。历史回放和实时列表共用相同的失效规则。
Json? pendingAsyncQuestion(Json turn) {
  if (!['inProgress', 'completed'].contains(turn['status'])) return null;
  final items = turn['items'];
  if (items is! List) return null;
  for (final item in items.reversed.whereType<Json>()) {
    if (closesAsyncQuestion(item)) return null;
    if (isAsyncQuestion(item)) return item;
  }
  return null;
}

/// 所有列表统一使用这一处优先级，避免“等待批准”仍被渲染成持续执行。
/// 操作结果未知来自本机台账；网络断开时不继续把旧审批或旧执行快照当作实时状态。
ThreadIndicator describeThread(
  Json thread, {
  bool live = true,
  bool uncertain = false,
  List<Json>? requests,
  bool? hasAsyncQuestion,
}) {
  if (uncertain) return const ThreadIndicator(ThreadPhase.uncertain, '结果待确认');
  if (!live) return const ThreadIndicator(ThreadPhase.unknown, '状态未知');
  final pending =
      requests ?? objects(object(thread['activity'])['pendingRequests']);
  if (pending.any(
    (request) =>
        request['kind'] == 'approval' ||
        request['method']?.toString().endsWith('/requestApproval') == true,
  )) {
    return const ThreadIndicator(ThreadPhase.approval, '待审批');
  }
  if (pending.any(
    (request) =>
        request['kind'] == 'input' ||
        request['method'] == 'item/tool/requestUserInput',
  )) {
    return const ThreadIndicator(ThreadPhase.input, '待补充信息');
  }
  if (pending.isNotEmpty) {
    return const ThreadIndicator(ThreadPhase.attention, '需要处理');
  }
  final raw = thread['status'];
  final status = raw is Map ? raw['type'] : raw;
  if (status == 'unknown') {
    return const ThreadIndicator(ThreadPhase.unknown, '状态未知');
  }
  final last = object(object(thread['activity'])['lastTurn']);
  // 已打开的会话直接看最新正文和本地回显，其他会话只需要主机提供的题目编号。
  if (hasAsyncQuestion ?? (last['asyncQuestionId'] is String)) {
    return const ThreadIndicator(ThreadPhase.input, '待回复');
  }
  if (thread['activeTurnId'] != null ||
      status == 'active' ||
      status == 'inProgress') {
    return const ThreadIndicator(ThreadPhase.running, '执行中');
  }
  if (status == 'systemError' ||
      status == 'failed' ||
      last['status'] == 'failed') {
    return const ThreadIndicator(ThreadPhase.failed, '执行失败');
  }
  final terminal = last['status'] ?? status;
  if (terminal == 'completed') {
    return const ThreadIndicator(ThreadPhase.completed, '已完成');
  }
  if (terminal == 'interrupted') {
    return const ThreadIndicator(ThreadPhase.stopped, '已停止');
  }
  if (terminal == 'inProgress') {
    return const ThreadIndicator(ThreadPhase.running, '执行中');
  }
  if (status == 'idle') return const ThreadIndicator(ThreadPhase.idle, '就绪');
  if (status == 'notLoaded') {
    return const ThreadIndicator(ThreadPhase.history, '历史会话');
  }
  return const ThreadIndicator(ThreadPhase.unknown, '状态未知');
}

/// 只把真正完成的轮次编号作为未读版本；会话重命名、项目变更和工具进度不制造蓝点。
String? completedTurnId(Json thread) {
  final turn = object(object(thread['activity'])['lastTurn']);
  return turn['status'] == 'completed' ? turn['id']?.toString() : null;
}

/// 阅读记录按主机与会话分开保存，只包含轮次编号和布尔值，不保存消息或问题答案。
/// 初次看到已有历史时建立“已读”基线，之后不同的完成编号才变成未读。
class ThreadReadStore {
  ThreadReadStore(this.prefs);
  final SharedPreferences prefs;
  String _key(String host, String thread) => 'host:$host:read:$thread';

  Json _read(String host, String thread) {
    try {
      return object(jsonDecode(prefs.getString(_key(host, thread)) ?? '{}'));
    } on FormatException {
      return {};
    }
  }

  bool unread(String host, String thread) =>
      _read(host, thread)['unread'] == true;

  void observe(
    String host,
    String thread,
    String completion, {
    bool event = false,
  }) {
    if (completion.isEmpty) return;
    final previous = _read(host, thread);
    if (previous['completion'] == completion) return;
    _save(host, thread, {
      'completion': completion,
      'unread': previous.isNotEmpty || event,
    });
  }

  /// 只有界面确认最新结果实际可见时才调用；过期轮次不能清掉更新结果的蓝点。
  bool markRead(String host, String thread, String completion) {
    final previous = _read(host, thread);
    if (previous['completion'] != completion || previous['unread'] != true) {
      return false;
    }
    _save(host, thread, {'completion': completion, 'unread': false});
    return true;
  }

  void _save(String host, String thread, Json value) {
    // SharedPreferences 先同步更新进程缓存；磁盘写失败不影响聊天或产生未处理的异步异常。
    unawaited(
      prefs
          .setString(_key(host, thread), jsonEncode(value))
          .then<void>((_) {}, onError: (Object error, StackTrace stack) {}),
    );
  }
}
