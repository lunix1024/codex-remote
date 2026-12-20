import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';

import 'api.dart';

/// 只保留显示所需的纯文本。屏幕重排时没有稳定消息 ID，整屏替换才能避免重复或串行。
typedef DotMessage = ({String time, String speaker, String text, bool mine});

/// echoed 只说明电脑端看到了本人消息，不推断对方已收到。聊天记录始终完全来自快照。
enum DotSendState { idle, sending, echoed, rejected, unknown }

/// 工作台只保留最近一屏已经解析成功的纯文本，和正在同步的页面共用不可变列表。
/// 客户端实例对应一次主机登录，同一地址重新登录也不能拿到上次登录的消息。
/// 不缓存草稿、租约或发送状态，不向偏好设置、磁盘或普通会话写入内容。
class DotSnapshotCache {
  RemoteApi? _owner;
  List<DotMessage>? _last;

  List<DotMessage>? _read(RemoteApi api) =>
      identical(api, _owner) ? _last : null;

  void _save(RemoteApi api, List<DotMessage> snapshot) {
    // 空快照同样有意义。用户清空历史后，不能在下一次进入时复现旧内容。
    if (snapshot.isEmpty) {
      clear();
      return;
    }
    _owner = api;
    _last = snapshot;
  }

  void clear() {
    _owner = null;
    _last = null;
  }
}

/// 一次主动打开的 Dot 页面独占一条流。和普通线程的分页、草稿、未读标志完全分开，
/// 不把消息、租约或异常原文写入偏好存储，也不经过工作台的全局通知。
class DotSession extends ChangeNotifier {
  DotSession(this.api, {DotSnapshotCache? cache})
    : _cache = cache ?? DotSnapshotCache();

  final RemoteApi api;
  final DotSnapshotCache _cache;
  List<DotMessage>? _live;
  String? error;
  StreamSubscription<Json>? _subscription;
  Timer? _keepalive;
  String? _lease;
  bool _canSend = false;
  DotSendState _sendState = DotSendState.idle;
  String? _pendingRequestId;
  String? _rejection;
  bool _visible = false, _disposed = false;
  int _generation = 0;

  // 老主机不下发 canSend 时仍能阅读。输入框以连接代次为键，切换租约即丢弃草稿，
  // 不用租约本身做控件键，避免调试信息中出现访问凭据。
  int get connectionGeneration => _generation;
  bool get hasLease => _lease != null;
  bool get syncing => _visible && !_disposed && error == null && _live == null;

  // 预览只参与展示。旧消息既不能证明本次输入框已就绪，也不能确认上一条发送结果。
  List<DotMessage>? get messages =>
      _live ?? (syncing ? _cache._read(api) : null);
  bool get showingCached => syncing && messages != null;
  bool get canSend => _visible && _canSend && _lease != null;
  DotSendState get sendState => _sendState;
  String? get rejection => _rejection;
  bool get _unconfirmed =>
      _sendState == DotSendState.sending || _sendState == DotSendState.unknown;
  bool get readyToSend => canSend && _live != null && !_unconfirmed;
  bool get canAcknowledgeUnknown =>
      canSend && _live != null && _sendState == DotSendState.unknown;

  /// 可见性由详情视口和应用焦点共同决定。后台立即清屏，正常回到前台才恢复读取；
  /// 已经失败的连接只接受用户主动刷新，切换焦点不触发自动重试。
  void setVisible(bool visible) {
    if (_disposed || visible == _visible) return;
    _visible = visible;
    if (!visible) {
      // 失焦或页面被遮住时无法保证持续收到账号变更通知，返回前台后重新同步。
      _cache.clear();
      _stop();
    } else if (error == null) {
      _start();
    }
  }

  void refresh() {
    if (!_visible || _disposed || _sendState == DotSendState.sending) return;
    // 刷新仅关闭连接并撤销旧租约，预览在下一帧到来前仍可滚动阅读。
    _stop();
    error = null;
    _start();
    notifyListeners();
  }

  void _start() {
    final generation = ++_generation;
    _subscription = api.dotEvents().listen(
      (event) {
        if (generation != _generation) return;
        switch (event['kind']) {
          case 'loading':
            final lease = event['lease'];
            if (lease is String && lease.isNotEmpty && _keepalive == null) {
              _lease = lease;
              _canSend = event['canSend'] == true;
              _renewWhileVisible(generation, lease);
              notifyListeners();
            }
          case 'snapshot':
            final rows = event['messages'];
            if (rows is List) {
              final parsed = <DotMessage>[
                for (final row in rows)
                  if (row case {
                    'time': String time,
                    'speaker': String speaker,
                    'text': String text,
                    'mine': bool mine,
                  })
                    (time: time, speaker: speaker, text: text, mine: mine),
              ];
              if (parsed.length == rows.length) {
                final snapshot = List<DotMessage>.unmodifiable(parsed);
                _live = snapshot;
                _cache._save(api, snapshot);
                notifyListeners();
                return;
              }
            }
            _fail(generation, '无法识别 Dot 消息，请刷新重试。');
          case 'error':
            // 终端取消发送时，独立事件流可能先于 HTTP 409 结束。只认本次租约和
            // 本次请求编号，不能凭错误文案推断未发送。旧主机和错号仍须人工核对。
            final notSubmitted =
                _pendingRequestId != null &&
                event['notSubmittedRequestId'] == _pendingRequestId;
            final reason = _unconfirmed && !notSubmitted
                ? 'Dot 连接已中断，请刷新后查看。'
                : event['message'];
            _fail(
              generation,
              reason is String && reason.isNotEmpty ? reason : '暂时无法打开 Dot 对话。',
              notSubmitted: notSubmitted,
            );
        }
      },
      onError: (Object cause) => _fail(
        generation,
        cause is ApiException ? cause.message : 'Dot 连接已中断，请刷新重试。',
      ),
      onDone: () => _fail(generation, 'Dot 连接已结束，请刷新重试。'),
    );
  }

  static String _normalize(String text) => text.replaceAll('\r\n', '\n');

  /// 终端只能接收纯文本。换行可以保留，不能把命令前缀、Tab 或转义序列带给终端。
  /// 按 Unicode 标量与终端的大段粘贴阈值对齐，避免常见表情按 UTF-16 计为两个。
  static String? validate(String draft) {
    final normalized = _normalize(draft);
    final text = normalized.trim();
    if (text.isEmpty) return '请输入消息。';
    if (text.startsWith('/') || text.startsWith('!')) {
      return 'Dot 消息不能以 / 或 ! 开头。';
    }
    // 只合并 CRLF，其他单独的回车也属控制字符。先检查原始头尾再允许裁剪空白。
    if (RegExp(r'[\x00-\x09\x0b-\x1f\x7f-\x9f]').hasMatch(normalized)) {
      return '请去掉消息中的控制字符。';
    }
    // 末词可能让电脑上的文件或技能补全菜单截获提交键，普通正文和邮箱仍可输入。
    if (RegExp(r'(^|\s)[@$]\S*$').hasMatch(text)) {
      return r'最后一个词不能以 @ 或 $ 开头。';
    }
    if (text.runes.length > 1000) return '消息过长，请缩短至 1000 个字符以内。';
    return null;
  }

  // 请求标识只属于一次手动点击。按 UUID v4 固定版本和变体位，和普通任务的
  // operationId 分开，不把这次输入写入可跨重启恢复的操作队列。
  static String _requestId() {
    final random = Random.secure();
    final bytes = List.generate(16, (_) => random.nextInt(256));
    bytes[6] = (bytes[6] & 0x0f) | 0x40;
    bytes[8] = (bytes[8] & 0x3f) | 0x80;
    final hex = bytes
        .map((byte) => byte.toRadixString(16).padLeft(2, '0'))
        .join();
    return '${hex.substring(0, 8)}-${hex.substring(8, 12)}-${hex.substring(12, 16)}-'
        '${hex.substring(16, 20)}-${hex.substring(20)}';
  }

  Future<void> send(String draft) async {
    if (!readyToSend || validate(draft) != null) return;
    final generation = _generation;
    final requestId = _requestId();
    final lease = _lease!;
    // 在第一个 await 前锁住发送和刷新。只等这次 POST，任何路径都不能自动重发。
    _sendState = DotSendState.sending;
    _pendingRequestId = requestId;
    _rejection = null;
    notifyListeners();
    if (generation != _generation) return;
    var outcome = DotSendState.unknown;
    String? rejection;
    try {
      final response = await api
          .json(
            '/api/dot/send',
            body: {
              'lease': lease,
              'requestId': requestId,
              'text': _normalize(draft).trim(),
            },
          )
          .timeout(const Duration(seconds: 25));
      if (response['ok'] == true &&
          response['requestId'] == requestId &&
          response['status'] == 'echoed') {
        outcome = DotSendState.echoed;
      }
    } catch (cause) {
      // 仅明确的客户端错误能证明未执行。5xx、断线、超时、回执 ID 不匹配等
      // 都可能发生在终端已收下消息之后，不能让原草稿再次一键提交。
      if (cause case ApiException(:final message, status: final int status)
          when status >= 400 && status < 500) {
        outcome = DotSendState.rejected;
        rejection = message;
      }
    }
    if (generation != _generation) return;
    _sendState = outcome;
    // HTTP 409 可能比终端的取消通知更早到达。保留编号直到收到同一请求的
    // 终态错误、手动再发或离开，确保两种顺序都能给出明确的未提交结果。
    if (outcome == DotSendState.echoed) _pendingRequestId = null;
    _rejection = rejection;
    notifyListeners();
  }

  /// 仅在新快照可供核对后解除拦截。确认动作不触发任何发送，也不恢复旧草稿。
  void acknowledgeUnknown() {
    if (!canAcknowledgeUnknown) return;
    _sendState = DotSendState.idle;
    _pendingRequestId = null;
    notifyListeners();
  }

  /// 主机在 60 秒没有续期后回收终端。每 20 秒只传租约，不轮询消息。
  /// 单次超时短于周期，容忍一次临时网络波动；刷新前发出的旧请求不能关掉新连接。
  void _renewWhileVisible(int generation, String lease) {
    var failures = 0;
    _keepalive = Timer.periodic(const Duration(seconds: 20), (_) async {
      try {
        final result = await api
            .json('/api/dot/keepalive', body: {'lease': lease})
            .timeout(const Duration(seconds: 12));
        if (result['ok'] != true) {
          _fail(generation, 'Dot 会话已失效，请刷新重试。');
        }
        failures = 0;
      } catch (cause) {
        final status = cause is ApiException ? cause.status : null;
        if ((status != null && status >= 400 && status < 500) ||
            ++failures >= 2) {
          _fail(generation, 'Dot 连接已中断，请刷新重试。');
        }
      }
    });
  }

  void _fail(int generation, String reason, {bool notSubmitted = false}) {
    if (generation != _generation) return;
    // 流可能因账号切换、权限撤销而先于主机状态通知断开，不能继续显示旧正文。
    _cache.clear();
    _stop();
    if (notSubmitted) _sendState = DotSendState.rejected;
    error = reason;
    notifyListeners();
  }

  void _stop() {
    _generation++;
    // 失焦时可能刚发完 POST。清掉旧连接的全部内容，保留不含正文的核对提示，
    // 避免恢复页面后把尚未确认的输入当成未发。离开本次会话时连提示一起清掉。
    _sendState = !_disposed && _unconfirmed
        ? DotSendState.unknown
        : DotSendState.idle;
    _pendingRequestId = null;
    _lease = null;
    _canSend = false;
    _rejection = null;
    _keepalive?.cancel();
    _keepalive = null;
    _live = null;
    if (_subscription != null) {
      // async* 可能正在等待下一条心跳，显式关闭套接字才能及时释放电脑端伪终端。
      unawaited(_subscription!.cancel());
      _subscription = null;
      api.closeDotEvents();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _stop();
    super.dispose();
  }
}
