import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'api.dart';
import 'codex_info.dart';
import 'connection_store.dart';
import 'dot_session.dart';
import 'outgoing_attachment.dart';
import 'thread_activity.dart';

/// 只有未指定模型时才查主机默认项。已下架的编号不能借用其他模型的 Fast 能力。
Json? sessionModel(Json options, Json settings) {
  final id = settings['model']?.toString() ?? '';
  return objects(options['models'])
      .where((m) => id.isEmpty ? m['isDefault'] == true : m['id'] == id)
      .firstOrNull;
}

String statusLabel(dynamic value) {
  final type = value is Map ? value['type'] : value;
  return const {
        'idle': '就绪',
        'active': '执行中',
        'inProgress': '执行中',
        'completed': '已完成',
        'interrupted': '已停止',
        'failed': '失败',
        'systemError': '执行异常',
        'notLoaded': '历史会话',
      }[type] ??
      '状态未知';
}

/// 桌面已经生成的下一句建议。保留对象身份，过期按钮即使碰上同名会话也不能采纳新建议。
class PromptSuggestion {
  const PromptSuggestion._(this.threadId, this.sourceTurnId, this.text);
  final String threadId, sourceTurnId, text;
}

/// 原生界面的唯一业务状态源：读请求使用世代号隔离，写请求使用持久化操作编号去重。
/// 登录 Token 保存在系统安全存储；普通本地设置仅记录地址、草稿和待确认操作。
class Workbench extends ChangeNotifier {
  Workbench(this.prefs) {
    address = prefs.getString('server') ?? '';
  }
  final SharedPreferences prefs;

  /// 账户级信息与会话选择无关，沿用工作台通知驱动入口和已打开的信息面板。
  late final codexInfo = CodexInfoController(onChanged: emit);
  late final _readMarks = ThreadReadStore(prefs);

  /// 当前会话的已加载审批可兼容旧主机；其他会话使用新主机提供的轻量摘要。
  ThreadIndicator indicatorFor(Json thread) {
    final op = pending(thread['id']);
    final isSelected = selected?['id'] == thread['id'];
    final effective = isSelected ? {...thread, ...selected!} : thread;
    final useDetail = isSelected && !loadingDetail && detailError.isEmpty;
    // 刷新中或读取失败时，已收到的提问、桌面回复和本地回显仍能确定待答状态。
    // 首次读取失败后，仅一条工具进度也能生成轮次。此时沿用列表摘要，
    // 避免把缺少原题的增量误当成已回答。是否允许提交仍由 canWrite 单独控制。
    final items = turns.lastOrNull?['items'];
    final useQuestion =
        useDetail ||
        (isSelected &&
            items is List &&
            items.reversed.whereType<Json>().any(
              (item) => isAsyncQuestion(item) || closesAsyncQuestion(item),
            ));
    return describeThread(
      effective,
      live:
          ready && foreground && streamConnected && status['connected'] == true,
      uncertain: op != null && !isWriting(op),
      requests: useDetail ? requests : null,
      hasAsyncQuestion: useQuestion ? asyncQuestion != null : null,
    );
  }

  bool unread(Json thread) =>
      _readMarks.unread(address, thread['id'].toString());

  void _observeActivity(Json thread, {bool event = false}) {
    final completion = completedTurnId(thread);
    if (completion != null && thread['id'] is String) {
      _readMarks.observe(address, thread['id'], completion, event: event);
    }
  }

  /// 由对话视口在帧末确认最新结果已展示；点选会话、加载失败或后台刷新都不消除未读。
  void markResultVisible(String id, String completion) {
    if (!ready ||
        !foreground ||
        selected?['id'] != id ||
        loadingDetail ||
        detailError.isNotEmpty) {
      return;
    }
    if (!turns.any(
      (turn) => turn['id'] == completion && turn['status'] == 'completed',
    )) {
      return;
    }
    if (_readMarks.markRead(address, id, completion)) emit();
  }

  final ConnectionStore _connections = const ConnectionStore();
  ConnectionCredentials? _remembered;
  List<ConnectionCredentials> hosts = [];
  bool hostBusy = false;
  String get hostLabel =>
      hosts.where((host) => host.address == address).firstOrNull?.label ??
      (address.isEmpty ? '添加主机' : address);
  bool _initialized = false, _renewing = false, _loggingOut = false;
  bool restoring = false;

  /// 离线但仍记住自动登录身份时，也允许在主机管理中退出。
  bool get canLogout => ready || _remembered != null;
  String get rememberedToken =>
      _remembered?.address == address ? _remembered!.token : '';
  RemoteApi? api;
  String address = '', error = '', notice = '', detailError = '';
  bool ready = false,
      loginBusy = false,
      streamConnected = false,
      foreground = true;
  bool loadingThreads = false, loadingDetail = false, loadingOlder = false;

  /// 仅缓存当前打开会话中由用户主动展开的轮次；切换会话时释放，避免工具日志长期占用内存。
  final Map<String, Json> turnHistory = {};

  /// 单条工具正文只在用户点击后进入内存；与当前会话同生命周期，绝不写入偏好或磁盘。
  final Map<String, Json> itemDetails = {};

  /// 仅在内存保留追加消息的即时回显；持久台账仍负责未知结果，绝不据此自动重发。
  final Map<String, Json> _steerEchoes = {};
  int _historyGeneration = 0;
  bool _hasOlderHistory = false;
  Json _status = {};
  int _statusRevision = 0;
  String? _submittingTicket;

  // 手机与主机的实时连接必须仍然有效。断网、切换主机或恢复前台时，
  // 缓存中的旧诊断不能成为启动桌面的依据。旧版主机没有 recovery，沿用旧提示。
  Json get recovery =>
      ready && foreground && streamConnected && status['connected'] == false
      ? object(status['recovery'])
      : {};
  bool get repairBusy => _submittingTicket != null;

  Future<void> repairDesktop(
    String action,
    String ticket, {
    bool confirmRestart = false,
  }) async {
    final current = recovery;
    final client = api;
    if (client == null ||
        repairBusy ||
        ticket.isEmpty ||
        current['phase'] != 'available' ||
        current['action'] != action ||
        current['ticket'] != ticket ||
        !(action == 'start' || action == 'restart' && confirmRestart)) {
      return;
    }
    final session = _session;
    _submittingTicket = ticket;
    emit();
    try {
      // 只上传诊断票据和既定操作。回执未知时只读状态，绝不重发修复。
      await client.json(
        '/api/recovery',
        body: {
          'ticket': ticket,
          'action': action,
          if (action == 'restart') 'confirmRestart': true,
        },
      );
    } catch (e) {
      if (session == _session) {
        notice = e is ApiException ? e.message : '未收到修复回执，请查看主机最新状态。';
      }
    } finally {
      if (session == _session) {
        await refreshStatus();
        if (session == _session) {
          _submittingTicket = null;
          emit();
        }
      }
    }
  }

  Json get status => _status;
  set status(Json value) {
    final couldSend = object(_status['dot'])['canSend'];
    _statusRevision++;
    _status = value;
    if (value['connected'] != true) _clearSuggestion();
    // 桌面连接中断后可能遗漏账号切换。此时只清除历史预览，独立的 Dot 实时流
    // 仍可继续读取。授权改变时也不复用旧权限下的内容。
    if (!connected || couldSend != object(value['dot'])['canSend']) {
      _dotCache.clear();
    }
    // 开关更新和旧主机缺失能力时都立即回收，之后再开启也须由用户重新点选。
    if (!dotAvailable) _releaseDot();
  }

  // Dot 走独立终端，只依赖主机授权和自身能力，不受普通线程的桌面连接状态影响。
  final _dotCache = DotSnapshotCache();
  DotSession? _dot;
  DotSession? get dot => _dot;
  bool get dotAvailable {
    final flags = status['dot'];
    return ready &&
        !loginBusy &&
        api != null &&
        flags is Map &&
        flags['enabled'] == true &&
        flags['available'] == true;
  }

  void openDot() {
    if (!dotAvailable || _dot != null) return;
    // 仅在主机登录和账号事件流连续有效时跨页面共享。单独打开 Dot 仍可实时查看。
    _dot = DotSession(api!, cache: connected ? _dotCache : null);
    emit();
  }

  void closeDot() {
    if (_dot == null) return;
    _releaseDot(keepPreview: true);
    emit();
  }

  void _releaseDot({bool keepPreview = false}) {
    _dot?.dispose();
    _dot = null;
    // 仅正常离开详情、切换到普通会话时保留上次消息。即便当前未打开 Dot，
    // 登录失效、切换主机、账号变更或撤销访问也必须清理尚未展示的预览。
    if (!keepPreview || !connected) _dotCache.clear();
  }

  Json sessionOptions = {};
  Json newSettings = {'approvalsReviewer': 'auto_review'};
  bool loadingOptions = false;
  List<Json> projects = [],
      threads = [],
      turns = [],
      requests = [],
      operations = [];
  Json? selected;
  String projectId = '', search = '', draft = '';
  List<OutgoingAttachment> draftAttachments = [];
  bool pickingAttachments = false, preparingSend = false;
  String uploadLabel = '';
  double uploadProgress = 0;
  int _preparation = 0;
  bool archived = false;
  String? threadCursor, turnCursor;
  // 仅记录当前查询是否成功追加过分页，不能凭 cursor 为空区分单页和多页结束。
  bool loadedMoreThreads = false;
  int _session = 0, _list = 0, _detail = 0, _stream = 0;
  int _projectRevision = 0;
  int _liveRevision = 0;
  int _turnRevision = 0;
  int _settingsRevision = 0;
  int _sidebarRevision = 0;
  int _olderRequest = 0;
  bool _disposed = false, _detailQueued = false;
  Timer? _searchTimer, _detailTimer, _listTimer, _reconnect;
  final Set<String> _writing = {}, _querying = {};
  String get _scope => 'host:${api?.base.toString() ?? address}:';
  String get _draftKey => '${_scope}draft:${selected?['id']}';
  String get _draftAttachmentKey =>
      '${_scope}draft-attachments:${selected?['id']}';
  bool get connected =>
      ready && foreground && streamConnected && status['connected'] == true;
  bool get active => selected?['activeTurnId'] != null;
  bool get planning => object(selected?['settings'])['mode'] == 'plan';

  /// 异步题目按聊天回复发送，不能放进 requests 走审批接口。真实请求优先显示。
  /// POST 回执可能早于新轮次正文，不能将旧问题的答案追加到另一轮。
  Json? get asyncQuestion {
    if (!capable('send') ||
        requests.any(
          (r) => r['threadId'] == selected?['id'] && r['status'] != 'resolved',
        )) {
      return null;
    }
    final latest = turns.lastOrNull;
    if (latest == null || active && latest['id'] != selected?['activeTurnId']) {
      return null;
    }
    return pendingAsyncQuestion(latest);
  }

  /// 只有最新完成轮次中的最后一个最终计划可以执行，历史计划始终保留阅读能力。
  bool canExecutePlan(Json turn, Json item) =>
      canWrite &&
      capable('send') &&
      !active &&
      requests.isEmpty &&
      !preparingSend &&
      !pickingAttachments &&
      object(selected?['settings']).containsKey('mode') &&
      turns.lastOrNull?['id'] == turn['id'] &&
      turn['status'] == 'completed' &&
      planItems(turn)
              .where((entry) => entry['type'] == 'plan')
              .lastOrNull?['id'] ==
          item['id'] &&
      readable(item['text']).trim().isNotEmpty;

  /// 只有执行过程完整分页结束后，历史计划才能判断“最后一个最终计划”，防止误执行旧草稿。
  List<Json> planItems(Json turn) {
    final history = turnHistory[turn['id']];
    // 面板会传入“当前已加载的一页”构造出的轮次，未读完时必须回到工作台的正文快照，
    // 不能把该页末尾的中间计划误认成整轮最终计划；完整实时计划仍可正常执行。
    final canonical =
        turns.where((value) => value['id'] == turn['id']).firstOrNull ?? turn;
    return history?['loaded'] == true && history?['nextCursor'] == null
        ? _merge([
            ...objects(history?['items']),
            ...objects(canonical['items']),
          ])
        : objects(canonical['items']);
  }

  bool capable(String name) =>
      selected?['managed'] == true &&
      selected?['controlTarget'] == 'shared' &&
      object(selected?['capabilities'])[name] == true;
  Json? pending(String id) =>
      operations.where((op) => op['threadId'] == id).firstOrNull;
  bool get canWrite =>
      connected &&
      !loadingDetail &&
      detailError.isEmpty &&
      selected != null &&
      pending(selected!['id']) == null;
  bool get canCompose =>
      canWrite &&
      capable('send') &&
      (!active || capable('steer')) &&
      !pickingAttachments &&
      !preparingSend;
  bool get canSend =>
      canCompose && (draft.trim().isNotEmpty || draftAttachments.isNotEmpty);

  PromptSuggestion? _suggestion;
  int _suggestionRevision = 0;
  Timer? _suggestionExpiry;
  // 仅记住当前登录期间各会话最近采纳的轮次。切回会话、清空草稿或重连后，
  // 同一轮的缓存不再打扰用户，未采纳的建议正文从不写入偏好。
  final _acceptedSuggestions = <String, String>{};

  PromptSuggestion? get promptSuggestion {
    final suggestion = _suggestion;
    final last = turns.lastOrNull;
    // 桌面可能先通知线程已活跃，稍后才发带轮次编号的 turn/started。
    final status = selected?['status'];
    if (suggestion == null ||
        suggestion.threadId != selected?['id'] ||
        suggestion.sourceTurnId != last?['id'] ||
        last?['status'] != 'completed' ||
        !canCompose ||
        active ||
        (status is Map ? status['type'] : status) == 'active' ||
        draft.isNotEmpty ||
        draftAttachments.isNotEmpty ||
        requests.any((request) => request['status'] != 'resolved') ||
        asyncQuestion != null) {
      return null;
    }
    return suggestion;
  }

  void _clearSuggestion({bool clearAccepted = false}) {
    // 即便此刻没有建议，也必须让断线或换号前发出的详情读取失效。
    _suggestionRevision++;
    _suggestionExpiry?.cancel();
    _suggestion = null;
    if (clearAccepted) _acceptedSuggestions.clear();
  }

  void _readSuggestion(dynamic data, {bool live = false}) {
    final row = object(data);
    final threadId = row['threadId'];
    final source = row['sourceTurnId'];
    final text = row['text'];
    final latest = selected?['activeTurnId'] ?? turns.lastOrNull?['id'];
    // 初次打开时 SSE 可能比历史先到，此时只暂存当前会话的建议，展示时仍核验完成轮次。
    // 其他会话、旧轮次或异常事件不能冲掉已经收到的有效建议。旧版主机详情缺字段即无建议。
    if (threadId is! String ||
        threadId.isEmpty ||
        threadId != selected?['id'] ||
        source is! String ||
        source.isEmpty ||
        (source != latest && !(live && loadingDetail && latest == null)) ||
        _acceptedSuggestions[threadId] == source ||
        text is! String ||
        // 与桌面适配器的 UTF-8 上限一致，先排除超长输入，避免为异常消息分配大缓冲区。
        text.length > 8192 ||
        utf8.encode(text).length > 8192 ||
        text.trim().isEmpty) {
      if (!live) _clearSuggestion();
      return;
    }
    if (live) _suggestionRevision++;
    // 相同快照不续期，用户按住按钮时也不替换其对应的对象。
    if (_suggestion?.threadId == threadId &&
        _suggestion?.sourceTurnId == source &&
        _suggestion?.text == text) {
      return;
    }
    _suggestion = PromptSuggestion._(threadId, source, text);
    _suggestionExpiry?.cancel();
    _suggestionExpiry = Timer(const Duration(minutes: 10), () {
      _clearSuggestion();
      emit();
    });
  }

  bool acceptPromptSuggestion(PromptSuggestion expected) {
    // 点击与键盘快捷键共用最后一次检查。任何手写字符（包括空格）都优先于建议。
    if (!identical(expected, promptSuggestion)) return false;
    // 长时间运行也只保留最近使用的编号，不随历史会话数量无限增长。
    _acceptedSuggestions.remove(expected.threadId);
    _acceptedSuggestions[expected.threadId] = expected.sourceTurnId;
    if (_acceptedSuggestions.length > 128) {
      _acceptedSuggestions.remove(_acceptedSuggestions.keys.first);
    }
    _clearSuggestion();
    setDraft(expected.text);
    return true;
  }

  void emit() {
    if (!_disposed) notifyListeners();
  }

  /// 启动只恢复最后一次成功连接；读取安全存储期间显示连接进度，避免闪过登录表单。
  Future<void> initialize() async {
    if (_initialized || ready || _disposed) return;
    _initialized = true;
    restoring = true;
    emit();
    final generation = _session;
    try {
      hosts = await _connections.readAll();
      final saved = await _connections.read();
      if (generation != _session || _disposed) return;
      _remembered = saved;
      if (saved != null) {
        await login(saved.address, saved.token, automatic: true);
        return;
      }
    } catch (_) {
      if (generation == _session) error = '无法读取上次连接，请重新输入主机地址和 Token。';
    }
    if (generation == _session && !_disposed) {
      restoring = false;
      emit();
    }
  }

  Future<void> login(
    String input,
    String password, {
    bool automatic = false,
    String? resumeThread,
  }) =>
      _login(input, password, automatic: automatic, resumeThread: resumeThread);

  /// 主机管理已验证的客户端直接移交给工作台，复用 Cookie，避免重复登录。
  Future<void> _login(
    String input,
    String password, {
    bool automatic = false,
    String? resumeThread,
    String? name,
    String? replacingAddress,
    RemoteApi? authenticatedClient,
  }) async {
    if (loginBusy) return;
    _initialized = true;
    restoring = automatic;
    loginBusy = true;
    _releaseDot();
    _clearSuggestion(clearAccepted: true);
    error = '';
    notice = '';
    emit();
    final generation = ++_session;
    itemDetails.clear();
    _steerEchoes.clear();
    try {
      // 所有登录入口统一拆分链接；链接中明确携带的 Token 优先于已记住或手填的旧口令。
      final connection = connectionInput(input);
      final base = connection.address;
      password = connection.token ?? password;
      api?.close();
      final client = authenticatedClient ?? RemoteApi(base);
      api = client;
      codexInfo.attach(client);
      client.onUnauthorized = () {
        if (identical(api, client)) _unauthorized();
      };
      address = base.toString();
      if (authenticatedClient == null) {
        await client.json('/api/login', body: {'password': password});
      }
      if (generation != _session) return;
      final saved = ConnectionCredentials(
        address,
        password,
        name:
            name ??
            hosts.where((host) => host.address == address).firstOrNull?.name ??
            '',
      );
      _remembered = saved;
      // 只记忆服务端已接受的凭据。输入错误的新地址或 Token 不覆盖此前成功的连接。
      try {
        hosts = await _connections.save(
          saved,
          replacingAddress: replacingAddress,
        );
      } catch (_) {
        notice = '已连接，但无法保存登录信息，下次启动可能需要重新输入。';
      }
      if (generation != _session) return;
      await prefs.setString('server', address);
      operations = objects(
        jsonDecode(prefs.getString('${_scope}operations') ?? '[]'),
      );
      ready = true;
      _submittingTicket = null;
      // 新主机有可能仅能登录，不能把上台电脑的会话留在离线首页。
      threads = [];
      projects = [];
      threadCursor = null;
      loadedMoreThreads = false;
      status = {};
      selected = null;
      turns = [];
      requests = [];
      projectId = '';
      search = '';
      archived = false;
      await refreshAll();
      if (generation != _session) return;
      _openEvents();
      if (resumeThread != null) await select(resumeThread);
    } catch (e) {
      if (generation == _session) {
        error = e is ApiException ? e.message : '连接失败，请检查主机地址、网络和访问口令。';
        // 会话 Cookie 失效不代表 Token 失效；仅登录接口明确拒绝相同 Token 后才清除记忆。
        if (e is ApiException &&
            e.status == 401 &&
            _remembered?.address == address &&
            _remembered?.token == password) {
          _remembered = null;
          try {
            hosts = await _connections.remove(address, keepAddress: true);
          } catch (_) {
            /* 当前页面仍保持未登录，允许手动更新。 */
          }
          if (generation != _session) return;
          error = 'Token 已失效，请输入新的 Token。';
        }
        ready = false;
      }
    } finally {
      if (generation == _session) {
        loginBusy = false;
        restoring = false;
        emit();
      }
    }
  }

  void _expire() {
    _releaseDot();
    _clearSuggestion(clearAccepted: true);
    codexInfo.attach(null);
    // 主机或认证会话变更时清理目录和偏好；下一次按新的主机地址恢复独立设置。
    sessionOptions = {};
    newSettings = {'approvalsReviewer': 'auto_review'};
    loadingOptions = false;
    _olderRequest++;
    _session++;
    itemDetails.clear();
    _steerEchoes.clear();
    _list++;
    _detail++;
    _stopEvents();
    _detailTimer?.cancel();
    _listTimer?.cancel();
    _searchTimer?.cancel();
    ready = false;
    streamConnected = false;
    loginBusy = false;
    restoring = false;
    loadingDetail = false;
    loadingThreads = false;
    selected = null;
    threads = [];
    turns = [];
    requests = [];
    projects = [];
    draft = '';
    draftAttachments = [];
    _preparation++;
    preparingSend = false;
    uploadLabel = '';
    error = '登录已过期，请重新输入主机访问口令。';
    emit();
  }

  /// 后端重启或 Cookie 到期时先复用 Token 换取新会话，一次事件最多自动认证一次。
  /// 同时废弃所有旧读请求；未知结果的写操作仍只查询，绝不在登录恢复时重发。
  void _unauthorized() {
    if (_disposed || _loggingOut) return;
    final saved = _remembered;
    final thread = selected?['id']?.toString();
    final retry =
        !_renewing && saved != null && saved.address == api?.base.toString();
    _expire();
    if (!retry) return;
    _renewing = true;
    unawaited(() async {
      try {
        await login(
          saved.address,
          saved.token,
          automatic: true,
          resumeThread: thread,
        );
      } finally {
        _renewing = false;
      }
    }());
  }

  /// 手动切换不依赖旧主机响应；保留最后成功的凭据，直到新连接验证通过才替换它。
  void changeConnection() {
    _expire();
    api?.close();
    api = null;
    error = '';
    emit();
  }

  /// 管理面板先用独立客户端验证目标主机，错误地址或口令不会中断当前会话。
  /// 验证成功后沿用正式登录流程；旧 SSE、草稿和操作台账仍按主机隔离。
  Future<void> connectHost(
    ConnectionCredentials host, {
    String? replacingAddress,
    bool useHostName = false,
  }) async {
    if (hostBusy || loginBusy) throw ApiException('正在连接，请稍候。');
    hostBusy = true;
    emit();
    final generation = _session;
    RemoteApi? probe;
    try {
      final input = connectionInput(host.address);
      final token = input.token ?? host.token;
      if (token.isEmpty) throw ApiException('请输入 Token（访问口令）。');
      probe = RemoteApi(input.address);
      await probe.json('/api/login', body: {'password': token});
      // 扫码时从已认证的主机读取真实电脑名，避免让用户再次填写。
      // 已有备注优先保留；探测完成前不切断当前主机，也不保存尚未验证的凭据。
      var name = host.name.trim();
      if (useHostName) {
        final targetStatus = await probe.json('/api/status');
        if (name.isEmpty) {
          name = targetStatus['hostName']?.toString().trim() ?? '';
        }
      }
      if (_disposed || generation != _session) {
        throw ApiException('连接状态已变化，请重试。');
      }
      changeConnection();
      // 认证客户端由正式工作台接管后不再由探测 finally 关闭。
      final authenticated = probe;
      probe = null;
      await _login(
        input.address.toString(),
        token,
        name: name,
        replacingAddress: replacingAddress,
        authenticatedClient: authenticated,
      );
      if (!ready) throw ApiException(error);
      if (notice.isNotEmpty) throw ApiException(notice);
    } finally {
      probe?.close();
      hostBusy = false;
      emit();
    }
  }

  /// 删除当前主机仅断开该连接；其他主机仍可在管理面板中选择。
  Future<void> deleteHost(ConnectionCredentials host) async {
    if (hostBusy || loginBusy) throw ApiException('正在连接，请稍候。');
    hostBusy = true;
    emit();
    try {
      hosts = await _connections.remove(host.address);
      if (_remembered?.address == host.address) _remembered = null;
      if (address == host.address) {
        changeConnection();
        address = '';
        await prefs.remove('server');
      }
    } finally {
      hostBusy = false;
      emit();
    }
  }

  Future<void> logout() async {
    if (hostBusy || loginBusy) return;
    hostBusy = true;
    _loggingOut = true;
    emit();
    final client = api;
    try {
      try {
        hosts = await _connections.stopAutoLogin();
      } catch (_) {
        notice = '无法停止自动登录，请稍后重试。';
        return;
      }
      _remembered = null;
      if (_disposed) return;
      if (client != null) client.onUnauthorized = null;
      _expire();
      api = null;
      error = '';
      // 本机退出完成后立即返回。旧主机离线也不能阻塞退出；旧 Cookie 独立注销并关闭。
      if (client != null) unawaited(_revokeLoggedOutClient(client));
    } finally {
      hostBusy = false;
      _loggingOut = false;
      emit();
    }
  }

  Future<void> _revokeLoggedOutClient(RemoteApi client) async {
    try {
      await client
          .json('/api/logout', body: {})
          .timeout(const Duration(seconds: 5));
    } catch (_) {
      /* 旧 Cookie 已不再被客户端使用。 */
    } finally {
      client.close();
    }
  }

  Future<void> guard(Future<void> Function() action) async {
    final session = _session;
    try {
      await action();
    } catch (e) {
      if (session == _session) {
        notice = e is ApiException ? e.message : '网络请求未完成，请检查主机连接后重试。';
        emit();
      }
    }
  }

  /// 离线登录先拿诊断状态，不让失败的会话读取盖住修复入口。
  /// SSE 更新优先于在途的 HTTP 快照，防止旧票据在状态改变后重新显示。
  Future<void> refreshStatus({bool refreshWorkspace = true}) async {
    if (!ready) return;
    final generation = _session, revision = ++_statusRevision;
    await guard(() async {
      final result = await api!.json('/api/status');
      if (generation != _session || revision != _statusRevision) return;
      final recovered =
          status['connected'] == false && result['connected'] == true;
      status = result;
      codexInfo.setConnected(result['connected'] == true);
      if (recovered && streamConnected) {
        unawaited(refreshDetail());
        if (refreshWorkspace) unawaited(_refreshWorkspace());
      }
      emit();
    });
  }

  Future<void> refreshAll() async {
    final session = _session;
    await refreshStatus(refreshWorkspace: false);
    if (session == _session && ready && status['connected'] != false) {
      await _refreshWorkspace();
    }
  }

  Future<void> _refreshWorkspace() async {
    final generation = _session;
    await Future.wait([
      guard(() async {
        final revision = ++_projectRevision;
        final result = await api!.json('/api/projects');
        if (generation == _session && revision == _projectRevision) {
          projects = objects(result['data']);
          emit();
        }
      }),
      loadThreads(),
    ]);
  }

  /// 目录按当前主机读取，普通设置只记住公开字段，不保存主机 config 或凭据。
  Future<void> loadSessionOptions() async {
    if (!ready || loadingOptions || sessionOptions.isNotEmpty) return;
    final session = _session;
    loadingOptions = true;
    emit();
    try {
      final result = await api!.json('/api/session-options');
      if (session != _session) return;
      sessionOptions = result;
      Json saved = {};
      try {
        saved = object(
          jsonDecode(prefs.getString('${_scope}session-settings') ?? '{}'),
        );
      } catch (_) {
        /* 损坏的偏好回退到主机默认。 */
      }
      newSettings = {...object(result['defaults']), ...saved};
      // 主机降级或目录变化后，不能把旧的加速偏好带给不再支持它的模型。
      if (sessionModel(result, newSettings)?['supportsFast'] != true) {
        newSettings.remove('fastMode');
      }
    } finally {
      if (session == _session) {
        loadingOptions = false;
        emit();
      }
    }
  }

  /// 保存必须等待上游实际设置回执；不把弹窗里尚未保存的选择当成已生效状态。
  Future<bool> updateSessionSettings(String id, Json settings) async {
    if (selected?['id'] != id || !canWrite || !capable('send')) return false;
    final session = _session;
    final result = await _write(
      '/api/threads/$id/settings',
      {'settings': settings},
      {'id': _id(), 'threadId': id, 'kind': 'settings'},
    );
    if (result == null || session != _session) return false;
    if (selected?['id'] == id) {
      selected = {...selected!, 'settings': object(result['settings'])};
      _settingsRevision++;
      final actual = object(result['settings']);
      notice =
          settings.containsKey('fastMode') &&
              settings['fastMode'] != actual['fastMode']
          ? '主机未确认所选的 Fast 模式，请查看会话设置。'
          : settings['approvalsReviewer'] != null &&
                actual['approvalsReviewer'] != null &&
                settings['approvalsReviewer'] != actual['approvalsReviewer']
          ? '主机限制了所选审核模式，当前仍使用${actual['approvalsReviewer'] == 'user' ? '请求批准' : '主机返回的审核模式'}。'
          : active
          ? '设置已保存，从下一轮对话生效；当前审批保持原设置。'
          : '';
      emit();
    }
    return true;
  }

  void filter({String? project, String? query, bool? archive}) {
    // 切换条件后不能在新项目或归档标题下继续展示可点击的旧结果。
    // 清空列表不改变已打开的会话；新一代查询仍由下方的防抖和世代校验接管。
    if ((project != null && project != projectId) ||
        (query != null && query != search) ||
        (archive != null && archive != archived)) {
      threads = [];
      loadingThreads = true;
    }
    if (project != null) projectId = project;
    if (query != null) search = query;
    if (archive != null) archived = archive;
    _list++;
    threadCursor = null;
    loadedMoreThreads = false;
    _searchTimer?.cancel();
    _searchTimer = Timer(
      Duration(milliseconds: query != null ? 350 : 0),
      () => unawaited(loadThreads()),
    );
    emit();
  }

  Future<void> loadThreads({bool more = false}) async {
    if (!ready ||
        status['connected'] == false ||
        (more && (loadingThreads || threadCursor == null))) {
      return;
    }
    final generation = ++_list, session = _session;
    final revision = _sidebarRevision;
    loadingThreads = true;
    emit();
    final params = <String, String>{
      'activity': '1',
      if (projectId.isNotEmpty) 'projectId': projectId,
      if (search.trim().isNotEmpty) 'search': search.trim(),
      if (archived) 'archived': 'true',
      if (more) 'cursor': threadCursor!,
    };
    await guard(() async {
      try {
        final result = await api!.json(
          '/api/threads?${Uri(queryParameters: params).query}',
        );
        if (generation != _list || session != _session) return;
        // 请求途中已有真实状态事件到达时，旧列表不能把完成版本、未读或审批恢复成旧值。
        if (revision != _sidebarRevision) {
          _scheduleList();
          return;
        }
        threads = _merge([if (more) ...threads, ...objects(result['data'])]);
        for (final thread in threads) {
          _observeActivity(thread);
        }
        threadCursor = result['nextCursor'];
        loadedMoreThreads = more;
      } finally {
        if (generation == _list && session == _session) {
          loadingThreads = false;
          emit();
        }
      }
    });
  }

  Future<void> select(String id) async {
    _releaseDot(keepPreview: true);
    _clearSuggestion();
    _historyGeneration++;
    _hasOlderHistory = false;
    turnHistory.clear();
    itemDetails.clear();
    _preparation++;
    preparingSend = false;
    uploadLabel = '';
    _olderRequest++;
    _detail++;
    loadingDetail = false;
    _detailQueued = false;
    loadingOlder = false;
    selected = {...?threads.where((t) => t['id'] == id).firstOrNull, 'id': id};
    draft = prefs.getString(_draftKey) ?? '';
    draftAttachments = _readDraftAttachments(_draftAttachmentKey);
    turns = [];
    requests = [];
    turnCursor = null;
    detailError = '';
    notice = '';
    emit();
    await refreshDetail();
  }

  Future<void> refreshDetail() async {
    if (!ready || selected == null || status['connected'] == false) return;
    if (loadingDetail) {
      _detailQueued = true;
      return;
    }
    final id = selected!['id'], session = _session, generation = ++_detail;
    final revision = _liveRevision;
    final turnRevision = _turnRevision;
    final settingsRevision = _settingsRevision;
    final suggestionRevision = _suggestionRevision;
    loadingDetail = true;
    emit();
    try {
      final result = await api!.json(
        '/api/threads/${Uri.encodeComponent(id)}?view=timeline',
      );
      if (session != _session || generation != _detail) return;
      // 模式通知或执行回执若晚于详情请求，旧快照不能把普通模式恢复成 Plan。
      final liveSettings = selected?['settings'];
      // HTTP 快照发出后若收到增量，不能用较旧的快照抹掉刚显示的流式文字。
      if (revision == _liveRevision || turns.isEmpty) {
        selected = {...selected!, ...object(result['thread'])};
        turns = _historySnapshot(objects(result['turns']));
      } else {
        // 首次打开会话时也可能已经收到新文字；补齐历史轮次，同时保留本地较新的项目输出。
        turns = _historySnapshot(objects(result['turns']), preserveLive: true);
        selected = {
          ...selected!,
          ...object(result['thread']),
          // 提问事件先到时，列表可能还没有执行轮次编号。只有明确的轮次切换
          // 才能覆盖详情中的编号，否则首次回答会被误送为新任务。
          if (turnRevision != _turnRevision)
            'activeTurnId': selected!['activeTurnId'],
          if (selected!['status'] != null) 'status': selected!['status'],
        };
      }
      requests = objects(result['requests']);
      // 在途详情可能早于桌面预测返回。建议独立校验，不能让旧快照覆盖 SSE，
      // 也不能反过来让一条建议阻断正常的历史同步。
      // 若首屏暂存的事件属于旧轮次，仍以当前快照的最新轮次为准。
      final staleEvent =
          _suggestion != null &&
          _suggestion!.sourceTurnId != turns.lastOrNull?['id'];
      if ((suggestionRevision == _suggestionRevision || staleEvent) &&
          selected?['id'] == id &&
          connected) {
        _readSuggestion(result['promptSuggestion']);
      }
      if (settingsRevision != _settingsRevision) {
        selected = {...selected!, 'settings': liveSettings};
      }
      // 旧主机没有 activity 字段时，从实际读到的最新轮次建立同样的完成基线。
      if (turns.isNotEmpty) {
        selected = {
          ...selected!,
          'activity': {
            ...object(selected?['activity']),
            'lastTurn': {
              'id': turns.last['id'],
              'status': turns.last['status'],
            },
          },
        };
        _observeActivity(selected!);
      }
      // 后台校准只刷新最近轮次，不能撤掉用户已翻出的历史或回退其分页游标。
      if (!_hasOlderHistory) turnCursor = result['nextCursor'];
      detailError = '';
    } catch (e) {
      if (session == _session && generation == _detail) {
        detailError = '读取会话失败，请刷新后重试。';
      }
    } finally {
      if (session == _session && generation == _detail) {
        loadingDetail = false;
        emit();
        if (_detailQueued) {
          _detailQueued = false;
          _scheduleDetail();
        }
      }
    }
  }

  Future<void> older() async {
    if (turnCursor == null ||
        loadingOlder ||
        loadingDetail ||
        selected == null) {
      return;
    }
    final id = selected!['id'], generation = _detail;
    final request = ++_olderRequest;
    loadingOlder = true;
    emit();
    await guard(() async {
      try {
        final result = await api!.json(
          '/api/threads/$id/turns?${Uri(queryParameters: {'cursor': turnCursor!, 'view': 'timeline'}).query}',
        );
        if (generation != _detail || selected?['id'] != id) return;
        turns = _merge([...objects(result['data']), ...turns]);
        _hasOlderHistory = true;
        turnCursor = result['nextCursor'];
      } finally {
        // 同步快照会使分页结果过期，但不能让“正在读取”标记永远停留在界面上。
        if (request == _olderRequest) {
          loadingOlder = false;
          emit();
        }
      }
    });
  }

  /// 摘要只包含用于展示的问题和回答；刷新时合并已收到的实时条目，不能抹掉流式输出。
  List<Json> _historySnapshot(
    List<Json> snapshot, {
    bool preserveLive = false,
  }) {
    return _overlaySteerEchoes(
      _historySnapshotRaw(snapshot, preserveLive: preserveLive),
    );
  }

  List<Json> _historySnapshotRaw(
    List<Json> snapshot, {
    bool preserveLive = false,
  }) {
    final previous = {for (final turn in turns) turn['id']: turn};
    final merged = [
      for (final turn in snapshot)
        if (previous[turn['id']] case final Json old
            when ['summary', 'timeline'].contains(turn['itemsView']) ||
                preserveLive)
          {
            ...turn,
            'items': _merge(
              preserveLive
                  ? [...objects(turn['items']), ...objects(old['items'])]
                  : [...objects(old['items']), ...objects(turn['items'])],
            ),
          }
        else
          turn,
    ];
    if (_hasOlderHistory) return _merge([...turns, ...merged]);
    return preserveLive
        ? _merge([
            ...merged,
            for (final turn in turns)
              if (!snapshot.any((t) => t['id'] == turn['id'])) turn,
          ])
        : merged;
  }

  /// 单轮内部仍然分页读取，避免用户展开一次就重新拉回整个长会话的日志。
  /// 请求对象身份与会话世代共同拦截旧响应，覆盖切换主机、A→B→A 及轮次结束后的失效。
  Future<void> loadTurnHistory(String turnId) async {
    if (!ready || selected == null || api == null) return;
    final previous = turnHistory[turnId] ?? <String, dynamic>{};
    if (previous['loading'] == true ||
        (previous['loaded'] == true && previous['nextCursor'] == null)) {
      return;
    }
    final id = selected!['id'],
        session = _session,
        generation = _historyGeneration;
    final pending = {...previous, 'loading': true, 'error': ''};
    turnHistory[turnId] = pending;
    emit();
    try {
      final query = Uri(
        queryParameters: {
          if (previous['nextCursor'] != null)
            'cursor': previous['nextCursor'].toString(),
        },
      ).query;
      final result = await api!.json(
        '/api/threads/${Uri.encodeComponent(id)}/turns/${Uri.encodeComponent(turnId)}/items${query.isEmpty ? '' : '?$query'}',
      );
      if (session != _session ||
          generation != _historyGeneration ||
          selected?['id'] != id ||
          !identical(turnHistory[turnId], pending)) {
        return;
      }
      turnHistory[turnId] = {
        'items': _merge([
          ...objects(previous['items']),
          ...objects(result['data']),
        ]),
        'nextCursor': result['nextCursor'],
        'loaded': true,
        'loading': false,
        'error': '',
      };
    } catch (_) {
      if (session != _session ||
          generation != _historyGeneration ||
          !identical(turnHistory[turnId], pending)) {
        return;
      }
      turnHistory[turnId] = {
        ...previous,
        'loading': false,
        'error': '读取执行过程失败，请重试。',
      };
    }
    emit();
  }

  /// 只读取点击的条目；同一请求去重，身份与世代校验拦截跨会话和过期事件的响应。
  Future<void> loadItemDetail(String turnId, String itemId) async {
    if (!ready || selected == null || api == null) return;
    final key = '$turnId/$itemId', previous = itemDetails['$turnId/$itemId'];
    if (previous?['loading'] == true || previous?['loaded'] == true) return;
    final id = selected!['id'],
        session = _session,
        generation = _historyGeneration;
    final pending = <String, dynamic>{
      'loading': true,
      'loaded': false,
      'error': '',
    };
    itemDetails[key] = pending;
    emit();
    try {
      final record = objects(
        turns.where((turn) => turn['id'] == turnId).firstOrNull?['items'],
      ).where((item) => item['id'] == itemId).firstOrNull;
      final query = record?.containsKey('detailBeforeId') == true
          ? '?before=${Uri.encodeQueryComponent(record?['detailBeforeId']?.toString() ?? '')}'
          : '';
      final result = await api!.json(
        '/api/threads/${Uri.encodeComponent(id)}/turns/${Uri.encodeComponent(turnId)}/items/${Uri.encodeComponent(itemId)}$query',
      );
      if (session != _session ||
          generation != _historyGeneration ||
          selected?['id'] != id ||
          !identical(itemDetails[key], pending)) {
        return;
      }
      final item = object(result['item']);
      if (item['id'] != itemId) {
        throw ApiException('执行记录不匹配，请重试。');
      }
      itemDetails[key] = {
        'loading': false,
        'loaded': true,
        'item': item,
        'error': '',
      };
    } catch (_) {
      if (session != _session ||
          generation != _historyGeneration ||
          !identical(itemDetails[key], pending)) {
        return;
      }
      itemDetails[key] = {
        'loading': false,
        'loaded': false,
        'error': '读取工具详情失败，请重试。',
      };
    }
    emit();
  }

  void setDraft(String value) {
    draft = value;
    unawaited(prefs.setString(_draftKey, value));
    emit();
  }

  List<OutgoingAttachment> _readDraftAttachments(String key) {
    try {
      return objects(jsonDecode(prefs.getString(key) ?? '[]'))
          .map(OutgoingAttachment.fromJson)
          .toList();
    } catch (_) {
      return [];
    }
  }

  Future<void> _saveDraftAttachments(
    String key,
    List<OutgoingAttachment> files,
  ) async {
    await prefs.setString(
      key,
      jsonEncode(files.map((file) => file.toJson()).toList()),
    );
  }

  /// 捕获主机与会话世代，选择器返回时不会把其他会话的附件混进当前草稿。
  Future<void> pickAttachments({
    required bool images,
    List<String>? pastedPaths,
  }) async {
    if (!canWrite || !capable('send') || pickingAttachments || preparingSend) {
      return;
    }
    if (draftAttachments.length >= maxOutgoingAttachments) {
      notice = '一条消息最多附加 8 个文件。';
      emit();
      return;
    }
    final generation = _session, thread = selected?['id'];
    pickingAttachments = true;
    emit();
    try {
      final result = await AttachmentPicker.pick(
        images: images,
        room: maxOutgoingAttachments - draftAttachments.length,
        pastedPaths: pastedPaths,
      );
      final picked = result.files;
      if (picked.isEmpty) return;
      if (_disposed || generation != _session || selected?['id'] != thread) {
        unawaited(
          AttachmentPicker.release(
            picked.map((file) => file['path'].toString()).toList(),
          ),
        );
        return;
      }
      final room = maxOutgoingAttachments - draftAttachments.length;
      final accepted = picked
          .take(room)
          .map((file) => OutgoingAttachment.fromJson({...file, 'id': _id()}))
          .toList();
      draftAttachments = [...draftAttachments, ...accepted];
      await _saveDraftAttachments(_draftAttachmentKey, draftAttachments);
      if (accepted.any((file) => file.size > largeAttachmentThreshold)) {
        notice = '已添加超过 20 MiB 的附件，上传可能需要较长时间，请留意流量和存储空间。';
      }
      if (result.overflow || picked.length > room) {
        notice = '一条消息最多附加 8 个文件，多余文件未添加。';
        unawaited(
          AttachmentPicker.release(
            picked.skip(room).map((file) => file['path'].toString()).toList(),
          ),
        );
      }
    } catch (error) {
      if (generation == _session && selected?['id'] == thread) {
        notice = error is PlatformException
            ? error.message ?? '文件选择失败，请重试。'
            : '文件选择失败，请重试。';
      }
    } finally {
      pickingAttachments = false;
      emit();
    }
  }

  void removeDraftAttachment(String id) {
    if (preparingSend || selected == null || pending(selected!['id']) != null) {
      return;
    }
    final removed = draftAttachments.where((file) => file.id == id).toList();
    draftAttachments = draftAttachments.where((file) => file.id != id).toList();
    unawaited(_saveDraftAttachments(_draftAttachmentKey, draftAttachments));
    unawaited(
      AttachmentPicker.release(removed.map((file) => file.path).toList()),
    );
    emit();
  }

  /// 新主机按消息 ID 精确合并；旧主机只匹配发送后新增的同文消息，避免误吞重复“确认”。
  bool _matchesSteerEcho(Json echo, Json item) {
    if (item['type'] != 'userMessage' || item['localOperationId'] != null) {
      return false;
    }
    if (item['id'] == object(echo['item'])['id']) return true;
    if ((echo['baseline'] as List).contains(item['id'])) return false;
    String text(Json row) =>
        objects(row['content'])
            .map((part) => part['text'] ?? '')
            .join('\n')
            .trim();
    return text(item) == text(object(echo['item']));
  }

  List<Json> _overlaySteerEchoes(List<Json> snapshot) {
    final thread = selected?['id'];
    final result = [
      for (final turn in snapshot)
        {
          ...turn,
          'items': objects(turn['items'])
              .where((item) => item['localOperationId'] == null)
              .toList(),
        },
    ];
    for (final entry in Map<String, Json>.from(_steerEchoes).entries) {
      final echo = entry.value;
      if (echo['threadId'] != thread) continue;
      final index = result.indexWhere((turn) => turn['id'] == echo['turnId']);
      if (index < 0) {
        result.add({
          'id': echo['turnId'],
          'status': 'inProgress',
          'itemsView': 'timeline',
          'items': [echo['item']],
        });
      } else {
        final items = objects(result[index]['items']);
        final native = items.indexWhere(
          (item) => _matchesSteerEcho(echo, item),
        );
        final item = native < 0 ? object(echo['item']) : items.removeAt(native);
        if (native >= 0) _steerEchoes.remove(entry.key);
        // 回显属于发送时的位置，不能因为助手或原生回执晚到而移动到新答案后面。
        final insertion = items.indexWhere(
          (item) =>
              item['localOperationId'] == null &&
              !(echo['baseline'] as List).contains(item['id']),
        );
        items.insert(insertion < 0 ? items.length : insertion, item);
        result[index] = {...result[index], 'items': items};
      }
    }
    return result;
  }

  void _updateSteerEcho(
    String operation,
    String? delivery, {
    String? nativeId,
  }) {
    final echo = _steerEchoes[operation];
    if (echo == null) return;
    if (delivery == null) {
      _steerEchoes.remove(operation);
    } else {
      echo['item'] = {
        ...object(echo['item']),
        'id': ?nativeId,
        'localDelivery': delivery == 'sent' && echo['responseSeen'] == true
            ? 'delivered'
            : delivery,
      };
    }
    turns = _overlaySteerEchoes(turns);
    emit();
  }

  Future<void> _saveOperations() async {
    await prefs.setString('${_scope}operations', jsonEncode(operations));
    emit();
  }

  String _id() {
    final random = Random.secure();
    return List.generate(
      16,
      (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
  }

  /// 发出 POST 前先落盘；结果未知时保留操作编号，恢复网络与重新打开 App 均不会自动重发。
  Future<Json?> _write(String path, Json body, Json op) async {
    if (pending(op['threadId']) != null) return null;
    final generation = _session, client = api!;
    operations = [...operations, op];
    _writing.add(op['id']);
    emit();
    try {
      await _saveOperations();
      if (generation != _session) return null;
      final result = await client.json(
        path,
        body: {...body, 'operationId': op['id']},
      );
      if (generation != _session) return null;
      if (['unknown', 'pending'].contains(result['status'])) {
        notice = '操作结果待确认，请查询结果后继续。';
        return null;
      }
      operations.removeWhere((item) => item['id'] == op['id']);
      await _saveOperations();
      return result;
    } catch (e) {
      if (generation != _session) return null;
      if (e is ApiException &&
          e.status != null &&
          e.status! >= 400 &&
          e.status! < 500 &&
          !['operation_unknown', 'RESULT_UNKNOWN'].contains(e.code)) {
        operations.removeWhere((item) => item['id'] == op['id']);
        await _saveOperations();
        notice = e.message;
      } else {
        notice = '操作结果待确认，草稿已保留。请查询结果，避免重复执行。';
      }
      return null;
    } finally {
      _writing.remove(op['id']);
      if (generation == _session) emit();
    }
  }

  void _finishDraft(Json op) {
    // 独立表单的回答即使和草稿同文也不消耗草稿，查询未知回执时沿用相同规则。
    if (op['quickReply'] == true) return;
    final key = '${_scope}draft:${op['threadId']}';
    if (prefs.getString(key)?.trim() == op['text']) {
      unawaited(prefs.remove(key));
    }
    if (selected?['id'] == op['threadId'] && draft.trim() == op['text']) {
      draft = '';
    }
    final ids = (op['attachmentIds'] as List?)?.cast<String>() ?? <String>[];
    if (ids.isNotEmpty) {
      final attachmentKey = '${_scope}draft-attachments:${op['threadId']}';
      final old = _readDraftAttachments(attachmentKey);
      final kept = old.where((file) => !ids.contains(file.id)).toList();
      unawaited(_saveDraftAttachments(attachmentKey, kept));
      unawaited(
        AttachmentPicker.release(
          old
              .where((file) => ids.contains(file.id))
              .map((file) => file.path)
              .toList(),
        ),
      );
      if (selected?['id'] == op['threadId']) draftAttachments = kept;
    }
  }

  Future<void> send({String? message}) async {
    // 文字问题的快捷回复直接发送选项答案，不能覆盖草稿或夹带尚未提交的附件。
    if (message == null ? !canSend : !canCompose || message.trim().isEmpty) {
      return;
    }
    final thread = selected!, generation = _session;
    final text = (message ?? draft).trim();
    var files = message == null
        ? [...draftAttachments]
        : <OutgoingAttachment>[];
    final attachmentKey = _draftAttachmentKey;
    final preparation = ++_preparation;
    // 上传不进入模型操作台账；每个文件编号固定，可安全重试，正式发送仍只通过 _write。
    preparingSend = true;
    emit();
    try {
      for (var index = 0; index < files.length; index++) {
        if (generation != _session ||
            preparation != _preparation ||
            selected?['id'] != thread['id']) {
          return;
        }
        if (files[index].uploaded != null) continue;
        uploadLabel =
            '正在上传附件 ${index + 1}/${files.length} · ${files[index].name}';
        uploadProgress = 0;
        emit();
        final uploaded = await api!.upload(
          thread['id'],
          files[index],
          onProgress: (progress) {
            if (generation == _session && preparation == _preparation) {
              uploadProgress = progress;
              emit();
            }
          },
        );
        files[index] = files[index].withUpload(uploaded);
        if (generation != _session) return;
        // 返回旧会话后可能已增删附件；只合并本文件的回执，不用旧快照覆盖新的草稿。
        final saved = _readDraftAttachments(attachmentKey)
            .map((file) => file.id == files[index].id ? files[index] : file)
            .toList();
        await _saveDraftAttachments(attachmentKey, saved);
        if (selected?['id'] == thread['id']) {
          draftAttachments = saved;
        }
      }
      if (generation != _session ||
          preparation != _preparation ||
          selected?['id'] != thread['id']) {
        return;
      }
    } catch (error) {
      if (generation == _session && preparation == _preparation) {
        notice = error is ApiException && error.status == 404
            ? '主机暂不支持附件上传或文件已失效，请更新主机并重新选择。'
            : '附件上传失败，草稿已保留：$error';
      }
      return;
    } finally {
      if (preparation == _preparation) {
        preparingSend = false;
        uploadLabel = '';
        emit();
      }
    }
    final op = {
      'id': _id(),
      'threadId': thread['id'],
      'kind': 'send',
      'text': text,
      if (message != null) 'quickReply': true,
      if (files.isNotEmpty)
        'attachmentIds': files.map((file) => file.id).toList(),
    };
    if (thread['activeTurnId'] is String && files.isEmpty) {
      final turnId = thread['activeTurnId'];
      _steerEchoes[op['id'] as String] = {
        'threadId': thread['id'],
        'turnId': turnId,
        'baseline': objects(
          turns.where((row) => row['id'] == turnId).firstOrNull?['items'],
        ).map((row) => row['id']).toList(),
        'item': {
          'id': 'local-${op['id']}',
          'type': 'userMessage',
          'content': [
            {'type': 'text', 'text': text},
          ],
          'localOperationId': op['id'],
          'localDelivery': 'sending',
        },
      };
      turns = _overlaySteerEchoes(turns);
      emit();
    }
    final result = await _write('/api/threads/${thread['id']}/send', {
      'text': op['text'],
      'expectedControlTarget': thread['controlTarget'],
      'expectedTurnId': thread['activeTurnId'],
      if (files.isNotEmpty)
        'attachments': files.map((file) => file.id).toList(),
    }, op);
    if (generation != _session) return;
    _updateSteerEcho(
      op['id'] as String,
      result != null
          ? 'sent'
          : pending(thread['id']) != null
          ? 'unknown'
          : null,
      nativeId: result?['userMessageId'] as String?,
    );
    if (result == null) return;
    _finishDraft(op);
    // POST 回执可能先于 turn/started 到达；立即带入轮次，下一条指令才能正确追加。
    if (selected?['id'] == thread['id'] && result['turnId'] != null) {
      selected = {
        ...selected!,
        if (result['threadName'] is String) 'title': result['threadName'],
        'activeTurnId': result['turnId'],
        'status': 'active',
      };
    }
    notice = '';
    _scheduleDetail();
    _scheduleList();
    emit();
  }

  /// 执行独立于草稿发送：只发送计划身份，不夹带尚未提交的文字或附件。
  /// 仍通过统一台账先落盘；超时后只能查询原操作，不能自动再发一次。
  Future<void> executePlan(Json turn, Json item) async {
    if (!canExecutePlan(turn, item)) return;
    final id = selected!['id'], generation = _session;
    final settingsRevision = _settingsRevision;
    final result = await _write(
      '/api/threads/$id/execute-plan',
      {'sourceTurnId': turn['id'], 'planItemId': item['id']},
      {'id': _id(), 'threadId': id, 'kind': 'execute-plan'},
    );
    if (generation != _session) return;
    if (result != null && selected?['id'] == id) {
      selected = {
        ...selected!,
        if (result['turnId'] != null) 'activeTurnId': result['turnId'],
        if (result['turnId'] != null) 'status': 'active',
        if (result['settings'] is Map && settingsRevision == _settingsRevision)
          'settings': object(result['settings']),
      };
      notice = '计划已开始执行。';
      if (result['settings'] is Map && settingsRevision == _settingsRevision) {
        _settingsRevision++;
      }
      emit();
    }
    _scheduleDetail();
  }

  Future<void> stop() async {
    if (!canWrite || !active || !capable('interrupt')) return;
    final thread = selected!;
    await _write(
      '/api/threads/${thread['id']}/interrupt',
      {'turnId': thread['activeTurnId']},
      {'id': _id(), 'threadId': thread['id'], 'kind': 'interrupt'},
    );
    _scheduleDetail();
  }

  /// 只查询主机当前层目录，手机自己的文件选择器无法访问电脑磁盘。
  Future<Json> directories(String path) async {
    final generation = _session;
    if (!connected) throw ApiException('请先连接主机。');
    final result = await api!.json(
      '/api/project-directories?path=${Uri.encodeQueryComponent(path)}',
    );
    if (generation != _session) throw ApiException('主机已切换，请重新选择。');
    return result;
  }

  /// 立即合并主机确认的项目，旧的列表请求不能再覆盖这条回执。
  String? _rememberProject(Json result) {
    final project = object(result['project']);
    final id = project['id'];
    if (id is! String || id.isEmpty) {
      notice = '项目回执缺少编号，请刷新后核对。';
      emit();
      return null;
    }
    _projectRevision++;
    projects = [...projects.where((p) => p['id'] != id), project];
    emit();
    return id;
  }

  /// 登记项目和创建会话各有独立回执。登记成功就保存真实 ID，
  /// 后续会话失败时只需要重试第二步；网络结果未知时沿用原有查询机制。
  Future<String?> registerProject(String name, String path) async {
    if (!connected || pending('__new__') != null) return null;
    final generation = _session;
    final result = await _write(
      '/api/projects',
      {'name': name, 'path': path},
      {'id': _id(), 'threadId': '__new__', 'kind': 'create-project'},
    );
    if (result == null || generation != _session) return null;
    if (result['reused'] == true) notice = '该文件夹已登记，已使用已有项目。';
    return _rememberProject(result);
  }

  Future<bool> create(String project, {Json? settings}) async {
    if (!connected || pending('__new__') != null) return false;
    if (project.isNotEmpty && !projects.any((p) => p['id'] == project)) {
      notice = '所选项目已不可用，请重新选择。';
      emit();
      return false;
    }
    final generation = _session;
    final chosen = {...newSettings, ...?settings};
    final result = await _write(
      '/api/threads',
      {if (project.isNotEmpty) 'projectId': project, 'settings': chosen},
      {'id': _id(), 'threadId': '__new__', 'kind': 'create'},
    );
    if (result != null && generation == _session) {
      newSettings = chosen;
      await prefs.setString('${_scope}session-settings', jsonEncode(chosen));
      if (generation != _session) return false;
      await _created(object(result['thread']));
      return true;
    }
    return false;
  }

  Future<void> _created(Json thread) async {
    if (thread['id'] == null) return;
    final generation = _session;
    projectId = thread['projectId'] ?? '';
    search = '';
    archived = false;
    _searchTimer?.cancel();
    await loadThreads();
    if (ready && generation == _session) await select(thread['id']);
  }

  bool requestEnabled(Json request) =>
      canWrite &&
      capable('approvals') &&
      request['threadId'] == selected?['id'] &&
      ![
        'submitting',
        'responding',
        'resolved',
        'unknown',
      ].contains(request['status']);
  Future<void> respond(Json stale, Json response) async {
    final current = requests
        .where((r) => r['id'].toString() == stale['id'].toString())
        .firstOrNull;
    if (current == null || !requestEnabled(current)) return;
    final generation = _session;
    current['status'] = 'submitting';
    emit();
    final result = await _write(
      '/api/requests/${Uri.encodeComponent(current['id'].toString())}/respond',
      {'response': response},
      {'id': _id(), 'threadId': current['threadId'], 'kind': 'response'},
    );
    if (generation != _session) return;
    // HTTP 已接受后也要等待请求快照校准，避免审批卡片在确认窗口内再次变为可点击。
    current['status'] = result != null
        ? 'responding'
        : pending(current['threadId']) != null
        ? 'unknown'
        : 'pending';
    _scheduleDetail();
    emit();
  }

  Future<void> query(Json op) async {
    if (_writing.contains(op['id']) || !_querying.add(op['id'])) return;
    final generation = _session;
    await guard(() async {
      try {
        final result = await api!.json('/api/operations/${op['id']}');
        if (generation != _session) return;
        if ([
          'accepted',
          'completed',
          'succeeded',
          'success',
          'failed',
          'rejected',
        ].contains(result['status'])) {
          operations.removeWhere((item) => item['id'] == op['id']);
          await _saveOperations();
          if (generation != _session) return;
          final success = !['failed', 'rejected'].contains(result['status']);
          if (op['kind'] == 'send') {
            _updateSteerEcho(
              op['id'],
              success ? 'sent' : null,
              nativeId: object(result['result'])['userMessageId'] as String?,
            );
          }
          notice = success
              ? '已确认：操作已被接受。'
              : '操作未成功：${readable(result['error'])}';
          if (success && op['kind'] == 'send') _finishDraft(op);
          if (success && op['kind'] == 'create-project') {
            // 查询只恢复项目，不擅自补发一个创建会话的写请求。
            if (_rememberProject(object(result['result'])) != null) {
              notice = '项目已登记，请在“已有项目”中选择并创建会话。';
            }
          } else if (success && op['kind'] == 'create') {
            await _created(object(object(result['result'])['thread']));
          } else {
            await refreshDetail();
          }
        } else {
          notice = '结果仍待确认。请核对历史后决定是否解除等待。';
        }
      } on ApiException catch (e) {
        if (generation == _session) {
          notice = e.status == 404 ? '操作记录不存在，请核对会话历史后再解除等待。' : e.message;
        }
      } finally {
        _querying.remove(op['id']);
        emit();
      }
    });
  }

  Future<void> release(Json op) async {
    if (_writing.contains(op['id'])) return;
    operations.removeWhere((item) => item['id'] == op['id']);
    await _saveOperations();
    notice = '已解除等待，请根据实际历史决定下一步。';
    emit();
  }

  bool isWriting(Json op) => _writing.contains(op['id']);
  void dismissNotice() {
    notice = '';
    emit();
  }

  void _scheduleDetail() {
    // 节流而非防抖：持续的输出也会定期读取，避免一直等到流式回复结束。
    if (_detailTimer?.isActive == true) return;
    _detailTimer = Timer(
      const Duration(milliseconds: 500),
      () => unawaited(refreshDetail()),
    );
  }

  void _scheduleList() {
    if (_listTimer?.isActive == true) return;
    _listTimer = Timer(
      const Duration(milliseconds: 800),
      () => unawaited(loadThreads()),
    );
  }

  void _stopEvents() {
    _dotCache.clear();
    _clearSuggestion();
    _stream++;
    _reconnect?.cancel();
    api?.closeEvents();
    streamConnected = false;
  }

  void setForeground(bool value) {
    foreground = value;
    codexInfo.setForeground(value);
    if (!value) {
      _stopEvents();
    } else if (ready) {
      // 先使后台前的连接世代失效，再发起新详情，避免误丢本次恢复前台的快照。
      _openEvents();
      unawaited(refreshAll());
      unawaited(refreshDetail());
    }
    emit();
  }

  void _openEvents() {
    _stopEvents();
    if (!ready || !foreground) return;
    final generation = _stream, client = api!;
    unawaited(() async {
      try {
        await for (final event in client.events(timeline: true)) {
          if (generation != _stream || !ready) return;
          final wasConnected = connected;
          final desktopOffline = status['connected'] == false;
          streamConnected = true;
          final kind = event['kind'];
          if (kind == 'status') {
            status = object(event['data']);
            codexInfo.setConnected(status['connected'] == true);
          }
          // 断线期间电脑可能已经答题。恢复连接的这一帧即开始读详情，
          // 让 canCompose 在校准前保持禁用，不给旧面板留下可重复提交的窗口。
          if (!wasConnected &&
              connected &&
              (desktopOffline || asyncQuestion != null)) {
            unawaited(refreshDetail());
          }
          if (desktopOffline && connected) {
            // 保留选中会话、筛选条件和草稿，仅重新拉取只读快照。
            unawaited(_refreshWorkspace());
          }
          if (kind == 'resync') {
            // 这是普通线程的刷新通知，无需重开独立的 Dot 连接。
            _clearSuggestion();
            codexInfo.invalidate(clear: true);
            _scheduleDetail();
            _scheduleList();
          }
          if (kind == 'codex-info-invalidated') {
            if (event['clear'] == true) {
              _releaseDot();
              _clearSuggestion(clearAccepted: true);
            }
            codexInfo.invalidate(clear: event['clear'] == true);
          }
          if (kind == 'prompt-suggestion' && connected) {
            _readSuggestion(event, live: true);
          }
          if (kind == 'request' || kind == 'request-resolved') {
            _sidebarRevision++;
            _scheduleDetail();
            _scheduleList();
          }
          if (kind == 'protocol') {
            _protocol(
              event['method']?.toString() ?? '',
              object(event['params']),
            );
            if (event['method'].toString().startsWith('thread/') ||
                event['method'] == 'turn/completed') {
              _scheduleList();
            }
          }
          emit();
        }
      } catch (_) {
        /* 只重连只读事件流，所有写操作必须由用户主动发起。 */
      } finally {
        if (generation == _stream && ready && foreground) {
          streamConnected = false;
          _dotCache.clear();
          _clearSuggestion();
          codexInfo.setConnected(false);
          emit();
          _reconnect = Timer(const Duration(seconds: 3), _openEvents);
        }
      }
    }());
  }

  List<Json> _merge(List<Json> values) =>
      {for (final value in values) value['id']: value}.values.toList();

  /// 同一轮中既可能提问也可能回答，等到轮次结束才刷新会漏掉整段交互。
  /// 未打开的会话只缓存题目编号；旧轮次迟到的消息不改变当前待办。
  void _observeQuestion(Object threadId, Json params) {
    final item = object(params['item']);
    final asked = isAsyncQuestion(item);
    if (!asked && !closesAsyncQuestion(item)) return;
    final index = threads.indexWhere((row) => row['id'] == threadId);
    if (index < 0) {
      if (asked) _scheduleList();
      return;
    }
    final row = threads[index];
    final activity = object(row['activity']);
    final last = object(activity['lastTurn']);
    final turnId = params['turnId'] ?? row['activeTurnId'];
    final current = row['activeTurnId'] ?? last['id'];
    if (turnId == null || (current != null && current != turnId)) return;
    if (last['id'] == turnId && last['status'] != 'inProgress') return;
    if (row['managed'] == false ||
        (!asked && last['asyncQuestionId'] == null)) {
      return;
    }
    _sidebarRevision++;
    final stamp = {
      'id': turnId,
      'status': 'inProgress',
      if (asked) 'asyncQuestionId': item['id'],
    };
    threads = List.of(threads)
      ..[index] = {
        ...row,
        'activity': {...activity, 'lastTurn': stamp},
      };
  }

  /// 流式文字直接在本地合并，完整轮次结束再用 HTTP 快照校准，减少主机 RPC 负担。
  void _protocol(String method, Json params) {
    final threadId = params['threadId'] ?? object(params['thread'])['id'];
    // 会话未打开时也更新侧栏和未读；原有正文合并仍仅作用于当前选中会话。
    if (threadId != null) {
      if (method == 'item/completed') _observeQuestion(threadId, params);
      if (method == 'thread/status/changed' ||
          method == 'turn/started' ||
          method == 'turn/completed') {
        _sidebarRevision++;
      }
      if (method == 'thread/status/changed') {
        threads = [
          for (final thread in threads)
            if (thread['id'] == threadId)
              {...thread, 'status': params['status']}
            else
              thread,
        ];
      }
      if (method == 'turn/started' || method == 'turn/completed') {
        final turn = object(params['turn']);
        final id = turn['id'] ?? params['turnId'];
        final known = selected?['id'] == threadId
            ? selected
            : threads.where((thread) => thread['id'] == threadId).firstOrNull;
        final latest =
            method == 'turn/started' ||
            known?['activeTurnId'] == null ||
            known?['activeTurnId'] == id;
        if (id != null && latest) {
          Json update(Json thread) => {
            ...thread,
            'activeTurnId': method == 'turn/started' ? id : null,
            'status': method == 'turn/started'
                ? 'active'
                : turn['status'] == 'failed'
                ? 'systemError'
                : 'idle',
            'activity': {
              ...object(thread['activity']),
              'lastTurn': {
                'id': id,
                'status': turn['status'] ?? 'inProgress',
                'asyncQuestionId': ?pendingAsyncQuestion(turn)?['id'],
              },
            },
          };
          final summary = update(known ?? {'id': threadId});
          if (selected?['id'] == threadId) {
            selected = {...selected!, 'activity': summary['activity']};
          }
          if (method == 'turn/completed') {
            _observeActivity(summary, event: true);
          }
          threads = [
            for (final thread in threads)
              if (thread['id'] == threadId) update(thread) else thread,
          ];
        }
      }
    }
    if (selected == null || selected!['id'] != threadId) return;
    if (method == 'thread/archived' || method == 'thread/closed') {
      _clearSuggestion();
    }
    if (method == 'thread/settings/updated') {
      _settingsRevision++;
      // 服务端通知也可能来自桌面端的修改，界面持续以实际保存值为准。
      final actual = object(params['threadSettings']);
      selected = {
        ...selected!,
        'settings': {
          for (final key in [
            'model',
            'effort',
            'fastMode',
            'approvalsReviewer',
            'approvalPolicy',
            'mode',
          ])
            if (actual.containsKey(key)) key: actual[key],
        },
      };
      emit();
      return;
    }
    if (method == 'thread/name/updated') {
      _scheduleDetail();
      return;
    }
    if (method == 'thread/status/changed') {
      selected = {...selected!, 'status': params['status']};
      _liveRevision++;
      return;
    }
    if (method == 'turn/started' || method == 'turn/completed') {
      final turn = object(params['turn']);
      final id = turn['id'] ?? params['turnId'];
      if (id == null) return;
      if (method == 'turn/started') _clearSuggestion();
      // 已完成快照与实时执行阶段不能共享旧详情；正在展开的界面会按需重新读取。
      turnHistory.remove(id);
      itemDetails.removeWhere((key, _) => key.startsWith('$id/'));
      final previous =
          turns.where((t) => t['id'] == id).firstOrNull ??
          <String, dynamic>{'id': id, 'items': []};
      turns = _merge([
        ...turns,
        {
          ...previous,
          ...turn,
          'id': id,
          'items': _merge([
            ...objects(previous['items']),
            ...objects(turn['items']),
          ]),
        },
      ]);
      // 旧轮次的延迟完成事件不能清掉刚开始的新轮次。
      if (method == 'turn/started' || selected!['activeTurnId'] == id) {
        _turnRevision++;
        selected = {
          ...selected!,
          'activeTurnId': method == 'turn/started' ? id : null,
          'status': method == 'turn/started'
              ? 'active'
              : turn['status'] == 'failed'
              ? 'systemError'
              : 'idle',
        };
      }
      _liveRevision++;
      if (method == 'turn/completed') _scheduleDetail();
      return;
    }
    final turnId = params['turnId'] ?? selected!['activeTurnId'];
    if (turnId == null) return;
    final turn =
        turns.where((t) => t['id'] == turnId).firstOrNull ??
        <String, dynamic>{'id': turnId, 'items': [], 'status': 'inProgress'};
    final items = objects(turn['items']);
    Json? incoming;
    if (method == 'item/started' || method == 'item/completed') {
      incoming = object(params['item']);
      itemDetails.remove('$turnId/${incoming['id']}');
      if (incoming['type'] == 'plan' && method == 'item/completed') {
        incoming = {...incoming, 'status': 'completed'};
      }
    } else if (method == 'item/agentMessage/delta' ||
        method == 'item/plan/delta' ||
        method == 'item/commandExecution/outputDelta') {
      final id = params['itemId'];
      if (id == null) return;
      final agent = method == 'item/agentMessage/delta';
      final plan = method == 'item/plan/delta';
      final item =
          items.where((i) => i['id'] == id).firstOrNull ??
          {
            'id': id,
            if (agent) 'phase': 'commentary',
            'type': plan
                ? 'plan'
                : agent
                ? 'agentMessage'
                : 'commandExecution',
            'status': 'inProgress',
          };
      // 最终 item/completed 会覆盖流式正文，不能将 delta 拼接结果视为最终计划。
      if (plan &&
          (item['status'] == 'completed' || turn['status'] == 'completed')) {
        return;
      }
      final field = agent || plan ? 'text' : 'aggregatedOutput';
      final text = '${item[field] ?? ''}${params['delta'] ?? ''}';
      incoming = {
        ...item,
        field: text.length > 1000000
            ? text.substring(text.length - 1000000)
            : text,
      };
    }
    if (incoming == null || incoming['id'] == null) return;
    if (incoming['type'] == 'userMessage') {
      // 同 ID 合并时显式清除本地标记，再由统一覆盖层按 ID/发送边界消除副本。
      incoming = {...incoming, 'localOperationId': null, 'localDelivery': null};
    } else if (incoming['type'] == 'agentMessage') {
      for (final echo in _steerEchoes.values.where(
        (echo) => echo['threadId'] == threadId && echo['turnId'] == turnId,
      )) {
        echo['responseSeen'] = true;
        if (object(echo['item'])['localDelivery'] == 'sent') {
          echo['item'] = {
            ...object(echo['item']),
            'localDelivery': 'delivered',
          };
        }
      }
    }
    final previous =
        items.where((i) => i['id'] == incoming!['id']).firstOrNull ?? {};
    turns = _merge([
      ...turns,
      {
        ...turn,
        'items': _merge([
          ...items,
          {...previous, ...incoming},
        ]),
      },
    ]);
    turns = _overlaySteerEchoes(turns);
    _liveRevision++;
  }

  @override
  void dispose() {
    _disposed = true;
    _releaseDot();
    codexInfo.dispose();
    _session++;
    itemDetails.clear();
    _steerEchoes.clear();
    _stopEvents();
    _searchTimer?.cancel();
    _detailTimer?.cancel();
    _listTimer?.cancel();
    api?.close();
    super.dispose();
  }
}
