import 'dart:async';

import 'api.dart';

/// 独立的只读额度状态。读取失败不进入聊天错误通道，也不阻塞项目和会话加载。
/// 连接、账户和请求各自有世代校验；过期响应只能结束自己的 Future，不能写回界面。
class CodexInfoController {
  CodexInfoController({required this.onChanged});

  final void Function() onChanged;
  RemoteApi? _client;
  Json? snapshot;
  String error = '';
  bool loading = false, stale = true;
  bool _connected = false, _foreground = true, _disposed = false;
  int _revision = 0;
  Future<void>? _pending;
  bool _queued = false;
  Timer? _debounce, _resetTimer;
  final Set<int> _attemptedResets = {};

  bool get _available =>
      !_disposed && _client != null && _connected && _foreground;

  /// 入口只展示可信的当前比例；同账户刷新失败时，面板仍可查看标记过期的旧快照。
  int? get remaining {
    final value = object(snapshot?['weekly'])['remainingPercent'];
    return !stale && value is int && value >= 0 && value <= 100 ? value : null;
  }

  void _emit() {
    if (!_disposed) onChanged();
  }

  /// 更换客户端时立即撤销旧身份的数据和等待项；新主机无需等待旧请求超时。
  void attach(RemoteApi? client) {
    if (identical(_client, client)) return;
    _client = client;
    _connected = false;
    _clear();
  }

  void _clear() {
    _revision++;
    _pending = null;
    _queued = false;
    loading = false;
    stale = true;
    snapshot = null;
    error = '';
    _debounce?.cancel();
    _resetTimer?.cancel();
    _attemptedResets.clear();
    _emit();
  }

  void setConnected(bool value) {
    if (_connected == value) return;
    _connected = value;
    if (!value) {
      _clear();
    } else {
      invalidate();
    }
  }

  void setForeground(bool value) {
    if (_foreground == value) return;
    _foreground = value;
    if (!value) {
      // 后台不继续轮询；已有快照仅供稍后显示过期内容，恢复时重新读取。
      _revision++;
      _pending = null;
      _queued = false;
      loading = false;
      stale = true;
      _debounce?.cancel();
      _resetTimer?.cancel();
    } else {
      invalidate();
    }
    _emit();
  }

  /// 稀疏通知统一重新取完整快照。150ms 合并突发通知，不按每条协议事件重复读取。
  void invalidate({bool clear = false}) {
    if (_disposed) return;
    if (clear) {
      _clear();
    } else {
      _revision++;
      _resetTimer?.cancel();
    }
    if (!_available) return;
    if (_pending != null) {
      _queued = true;
    } else {
      _debounce?.cancel();
      _debounce = Timer(const Duration(milliseconds: 150), refresh);
    }
  }

  /// 手动刷新、面板打开和自动刷新共享在途读取，不产生同一身份下的并发查询。
  Future<void> refresh() {
    if (!_available) return Future.value();
    if (_pending != null) return _pending!;
    _debounce?.cancel();
    final client = _client!;
    final revision = _revision;
    final done = Completer<void>();
    final future = done.future;
    _pending = future;
    loading = true;
    error = '';
    _emit();
    unawaited(() async {
      bool current() =>
          _available &&
          identical(_client, client) &&
          revision == _revision &&
          identical(_pending, future);
      try {
        final result = await client.json('/api/codex-info');
        if (!current()) return;
        if (result['updatedAt'] is! num || result['windows'] is! List) {
          throw ApiException('主机返回的 Codex 信息无法识别。');
        }
        snapshot = result;
        stale = false;
        _scheduleReset();
      } catch (e) {
        if (!current()) return;
        stale = true;
        if (e is ApiException && e.code == 'CODEX_INFO_CHANGED') {
          // 上游变更可能先于 SSE 到达；只重试读取，不恢复任何旧身份的值。
          snapshot = null;
          _queued = true;
        } else {
          error = e is ApiException && e.status == 404
              ? '当前主机暂不支持 Codex 信息，请更新主机程序。'
              : e is ApiException
              ? e.message
              : '无法读取 Codex 信息，请稍后重试。';
        }
      } finally {
        if (identical(_pending, future)) {
          _pending = null;
          loading = false;
          _emit();
          if (_queued && _available) {
            _queued = false;
            _debounce?.cancel();
            _debounce = Timer(const Duration(milliseconds: 150), refresh);
          }
        }
        done.complete();
      }
    }());
    return future;
  }

  /// 每个重置时间只主动查询一次；服务端仍返回旧时间时，不循环请求或猜测恢复为 100%。
  void _scheduleReset() {
    _resetTimer?.cancel();
    final seconds = object(snapshot?['weekly'])['resetsAt'];
    if (seconds is! int ||
        seconds <= 0 ||
        seconds > 8640000000000 ||
        _attemptedResets.contains(seconds)) {
      return;
    }
    final reset = DateTime.fromMillisecondsSinceEpoch(seconds * 1000);
    final delay = reset.difference(DateTime.now());
    _resetTimer = Timer(delay.isNegative ? Duration.zero : delay, () {
      if (!_available) return;
      _attemptedResets.add(seconds);
      // 限制长期运行时的历史时间集合，不缓存任何账户或消息正文。
      if (_attemptedResets.length > 32) {
        _attemptedResets.remove(_attemptedResets.first);
      }
      invalidate();
    });
  }

  void dispose() {
    _disposed = true;
    _revision++;
    _pending = null;
    _debounce?.cancel();
    _resetTimer?.cancel();
  }
}
