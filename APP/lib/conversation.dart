import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show ScrollDirection;
import 'package:flutter/services.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:url_launcher/url_launcher.dart';

import 'api.dart';
import 'workbench.dart';
import 'requests.dart';
import 'chat_questions.dart';
import 'attachments.dart';
import 'outgoing_attachment.dart';
import 'user_message.dart';
import 'image_preview.dart';
import 'session_settings.dart';
import 'ui/theme/remote_theme.dart';
import 'ui/components/file_change_preview.dart';
import 'ui/components/conversation_markdown.dart';
import 'ui/components/composer_send_button.dart';
import 'ui/components/attachment_tile.dart';
import 'ui/components/execution_status_bar.dart';
import 'ui/motion/remote_motion.dart';
export 'attachments.dart' show hostPath;

part 'conversation_reading.dart';

/// 保留 EditableText 的粘贴动作，普通文本仍沿用系统的选区和撤销处理。
class _ComposerPasteAction extends Action<PasteTextIntent> {
  _ComposerPasteAction(this.paste);
  final Future<void> Function(VoidCallback pasteText) paste;

  @override
  void invoke(PasteTextIntent intent) {
    final original = callingAction;
    unawaited(paste(() => original?.invoke(intent)));
  }
}

/// 对话列表保存滚动位置；只有用户接近底部时才跟随流式回复，阅读历史不会被抢走。
class Conversation extends StatefulWidget {
  const Conversation({super.key, required this.w});
  final Workbench w;
  @override
  State<Conversation> createState() => _ConversationState();
}

class _ConversationState extends State<Conversation> {
  final scroll = ScrollController();
  final input = TextEditingController();
  final _inputFocus = FocusNode();
  String? threadId;
  String? _host;
  final _seenMessages = <String>{};
  final _seenTurns = <String>{};
  final _enteringMessages = <String>{};
  bool _baselineReady = false;
  bool follow = true;
  bool _userScrolling = false;
  ({RenderBox box, double dy})? _disclosureAnchor;
  int _threadGeneration = 0;
  bool _scrollSyncPending = false;
  bool _readCheckPending = false;
  final _showLatest = ValueNotifier(false);
  final _longReply = ValueNotifier(false);
  _ReadingPoint? _restoring;
  bool _resumeScheduled = false;
  final _timelineKey = GlobalKey();
  @override
  void initState() {
    super.initState();
    scroll.addListener(() {
      if (!scroll.hasClients) return;
      // 此处只更新“回到最新”入口。跟随意图由下方的真实手势通知控制，
      // 不能在离底不足 120dp 时继续自动跳转，否则小步拖动永远离不开底部。
      _showLatest.value = scroll.position.extentAfter >= 120;
      _scheduleReadCheck();
    });
  }

  @override
  void dispose() {
    _longReply.dispose();
    _showLatest.dispose();
    scroll.dispose();
    input.dispose();
    _inputFocus.dispose();
    super.dispose();
  }

  /// 键盘动画只会重排 Scaffold 内部，不一定触发本 State 的 build。
  /// 布局尺寸通知与消息更新共用一个帧末同步，既跟随最新，也避免在布局中跳转。
  void _scheduleScrollSync() {
    if (_scrollSyncPending) return;
    _scrollSyncPending = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scrollSyncPending = false;
      if (!mounted || !scroll.hasClients) return;
      // 用户主动展开内容时暂停跟底，并逐帧保留按钮坐标；同一锚点也覆盖详情异步返回。
      // 只保存已挂载的 RenderBox，不为长会话的全部工具分配 GlobalKey。
      final anchor = _disclosureAnchor;
      if (anchor != null &&
          anchor.box.attached &&
          anchor.box.hasSize &&
          !_userScrolling) {
        final delta = anchor.box.localToGlobal(Offset.zero).dy - anchor.dy;
        if (delta.abs() > .5) {
          scroll.jumpTo(
            (scroll.offset + delta).clamp(
              scroll.position.minScrollExtent,
              scroll.position.maxScrollExtent,
            ),
          );
        }
      } else if (follow &&
          !scroll.position.isScrollingNotifier.value &&
          scroll.position.extentAfter > .5) {
        scroll.jumpTo(scroll.position.maxScrollExtent);
      }
      _showLatest.value = scroll.position.extentAfter >= 120;
      _markLatestVisible();
    });
    // 尺寸通知本身也可能在帧末送达，显式安排下一帧以保证回调不会悬空。
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  /// 点击披露按钮代表开始阅读历史；实际拖动、切换会话或回到最新后释放锚点。
  void _beginDisclosure(BuildContext source) {
    _restoring = null;
    follow = false;
    final box = source.findRenderObject();
    _disclosureAnchor = box is RenderBox && box.attached && box.hasSize
        ? (box: box, dy: box.localToGlobal(Offset.zero).dy)
        : null;
    _scheduleScrollSync();
  }

  /// 仅在真实视口到达末尾、内容读取成功、且没有其他路由或弹层遮挡时确认已读。
  /// 阅读旧消息、应用后台和滚动动画途中都不会提前清除侧栏的未读蓝点。
  void _markLatestVisible() {
    if (_restoring != null) return;
    if (!mounted ||
        !scroll.hasClients ||
        scroll.position.extentAfter > 1 ||
        scroll.position.isScrollingNotifier.value ||
        ModalRoute.of(context)?.isCurrent != true ||
        !TickerMode.valuesOf(context).enabled) {
      return;
    }
    if (!RemoteEntrance.settledOf(_timelineKey.currentContext ?? context)) {
      return;
    }
    final w = widget.w;
    final last = w.turns.lastOrNull;
    if (last?['status'] == 'completed' &&
        threadId != null &&
        last?['id'] is String) {
      w.markResultVisible(threadId!, last!['id']);
    }
  }

  void _scheduleReadCheck() {
    if (_readCheckPending) return;
    _readCheckPending = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _readCheckPending = false;
      _markLatestVisible();
      _rememberReading();
    });
    // 入场完成通知可能发生在帧末；主动安排下一帧，避免未读确认悬空到下一次操作。
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  /// 手指开始拖动即暂停跟随，等拖动和惯性结束后再判断是否回到了底部。
  /// 只处理消息列表的通知，键盘重排、分页补偿及 Markdown 横向滚动不改变用户意图。
  bool _onTimelineScroll(ScrollNotification notification) {
    if (notification.depth != 0) return false;
    if ((notification is ScrollStartNotification &&
            notification.dragDetails != null) ||
        (notification is UserScrollNotification &&
            notification.direction != ScrollDirection.idle)) {
      _userScrolling = true;
      _restoring = null;
      _disclosureAnchor = null;
      follow = false;
    }
    if (notification is ScrollEndNotification && _userScrolling) {
      _userScrolling = false;
      // 消息只比视口高几十像素时，顶部也是“距离底部很近”。用户将计划拖到顶部后
      // 仍需点击复制、展开等操作，所以只有实际抵达底部才重新跟随。
      follow = scroll.hasClients && scroll.position.extentAfter < 1;
    }
    if (notification is ScrollEndNotification) _scheduleReadCheck();
    return false;
  }

  /// 分页只在需要时遍历当前已布局的消息，不为整段历史分配 GlobalKey。
  /// 总滚动高度包含惰性列表的估算值，必须用可见消息的真实位置作最后校正。
  ({Key key, double dy})? _visibleAnchor() {
    ({Key key, double dy})? anchor;
    final viewport = _timelineKey.currentContext?.findRenderObject();
    if (viewport is! RenderBox || !viewport.attached) return null;
    final top = viewport.localToGlobal(Offset.zero).dy;
    final bottom =
        viewport.localToGlobal(Offset.zero).dy + viewport.size.height;
    void visit(Element element) {
      final child = element.widget;
      if ((child is Message ||
              child is ToolGroup ||
              child is TurnProcessPanel) &&
          child.key != null) {
        final box = element.findRenderObject();
        if (box is RenderBox && box.attached && box.hasSize) {
          final dy = box.localToGlobal(Offset.zero).dy;
          if (dy + box.size.height > top &&
              dy < bottom &&
              (anchor == null || dy - top < anchor!.dy)) {
            anchor = (key: child.key!, dy: dy - top);
          }
        }
        return;
      }
      element.visitChildElements(visit);
    }

    _timelineKey.currentContext?.visitChildElements(visit);
    return anchor;
  }

  /// 先用高度差把旧消息带回缓存区域，再用同一消息校正像素位置。
  /// 每帧校正前重新检查世代和用户意图，切会话或回到最新会立即撤销旧补偿。
  void _restoreAnchor(
    ({Key key, double dy}) anchor,
    int generation,
    ScrollPosition position, [
    int attempts = 3,
  ]) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted ||
          generation != _threadGeneration ||
          !scroll.hasClients ||
          scroll.position != position ||
          _userScrolling ||
          follow) {
        return;
      }
      RenderBox? box;
      void visit(Element element) {
        if (element.widget.key == anchor.key) {
          final render = element.findRenderObject();
          if (render is RenderBox && render.attached && render.hasSize) {
            box = render;
          }
        } else {
          element.visitChildElements(visit);
        }
      }

      _timelineKey.currentContext?.visitChildElements(visit);
      final viewport = _timelineKey.currentContext?.findRenderObject();
      if (box == null || viewport == null) return;
      final delta =
          box!.localToGlobal(Offset.zero, ancestor: viewport).dy - anchor.dy;
      if (delta.abs() <= .5) return;
      position.jumpTo(
        (position.pixels + delta).clamp(
          position.minScrollExtent,
          position.maxScrollExtent,
        ),
      );
      if (attempts > 1) {
        _restoreAnchor(anchor, generation, position, attempts - 1);
      }
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  @override
  Widget build(BuildContext context) {
    final w = widget.w;
    final changed = threadId != w.selected?['id'] || _host != w.address;
    if (changed) {
      threadId = w.selected?['id'];
      _host = w.address;
      _seenMessages.clear();
      _seenTurns.clear();
      _enteringMessages.clear();
      _baselineReady = false;
      _threadGeneration++;
      _userScrolling = false;
      _disclosureAnchor = null;
      _restoring = _bookmarks[(_host, threadId)];
      _resumeScheduled = false;
      follow = _restoring == null;
    }
    final point = _restoring;
    if (point != null &&
        !_resumeScheduled &&
        !w.loadingDetail &&
        w.detailError.isEmpty &&
        w.turns.isNotEmpty) {
      _resumeScheduled = true;
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => _resumeReading(point),
      );
    }
    _trackMessageEntrances(w);
    if (input.text != w.draft) {
      input.value = TextEditingValue(
        text: w.draft,
        selection: TextSelection.collapsed(offset: w.draft.length),
      );
    }
    if (follow || _disclosureAnchor != null) {
      _scheduleScrollSync();
    } else {
      _scheduleReadCheck();
    }
    final children = <Widget>[
      if (w.turnCursor != null)
        Center(
          child: TextButton(
            onPressed: w.loadingOlder
                ? null
                : () async {
                    if (!scroll.hasClients) return;
                    _disclosureAnchor = null;
                    follow = false;
                    final generation = _threadGeneration;
                    final position = scroll.position;
                    await w.older();
                    if (!mounted ||
                        generation != _threadGeneration ||
                        !scroll.hasClients ||
                        scroll.position != position ||
                        follow) {
                      return;
                    }
                    // 请求等待期间允许继续滚动；在新数据布局前捕获当前阅读位置。
                    final before = position.maxScrollExtent;
                    final offset = position.pixels;
                    final anchor = _visibleAnchor();
                    WidgetsBinding.instance.addPostFrameCallback((_) {
                      // A→B→A 也视为不同界面世代，旧分页不能覆盖新位置；
                      // 等待中主动回到最新时，也不再执行原历史位置补偿。
                      if (mounted &&
                          generation == _threadGeneration &&
                          scroll.hasClients &&
                          scroll.position == position &&
                          !follow) {
                        scroll.jumpTo(
                          (offset + scroll.position.maxScrollExtent - before)
                              .clamp(0, scroll.position.maxScrollExtent),
                        );
                        if (anchor != null) {
                          _restoreAnchor(anchor, generation, position);
                        }
                      }
                    });
                  },
            child: Text(w.loadingOlder ? '正在读取…' : '加载更早的消息'),
          ),
        ),
      for (final turn in w.turns) ...[?_timestamp(turn), ..._turn(turn, w)],
      if (w.turns.isEmpty && !w.loadingDetail && w.detailError.isEmpty)
        const Padding(
          padding: EdgeInsets.all(32),
          child: Text('会话已准备好，发送消息开始工作。', textAlign: TextAlign.center),
        ),
    ];
    return LayoutBuilder(
      builder: (context, constraints) {
        // Scaffold 已按键盘高度压缩正文，并清除了传给子树的底部 viewInsets。
        // 约束变化时从当前窗口判断是否切换紧凑布局，避免首次弹出时仍保留常规间距。
        // 这里只判断可见性，实际避让仍由 Scaffold 统一处理，防止重复抬高输入栏。
        final compact =
            constraints.maxHeight < 520 ||
            View.of(context).viewInsets.bottom > 0;
        final pending = w.requests
            .where((r) => r['status'] != 'resolved')
            .toList();
        // 顶栏、消息区和输入区按自然高度排列，键盘出现或切换大字号时无需测量悬浮层。
        // 历史阅读工具条与输入区一起参与布局，避免覆盖 Markdown 最后一行。
        return Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(
              maxWidth: RemoteTheme.readingWidth,
            ),
            child: Column(
              children: [
                Expanded(
                  child: RepaintBoundary(
                    child: NotificationListener<ScrollMetricsNotification>(
                      onNotification: (notification) {
                        // 只对消息列表本身的尺寸变化同步跟随，排除图文和代码块的内部滚动。
                        if (notification.depth == 0) {
                          _scheduleScrollSync();
                        }
                        return false;
                      },
                      child: NotificationListener<ScrollNotification>(
                        onNotification: _onTimelineScroll,
                        child: RefreshIndicator(
                          onRefresh: w.refreshDetail,
                          child: RemoteEntrance(
                            identity: (w.address, threadId),
                            offset: 6,
                            onComplete: _scheduleReadCheck,
                            child: KeyedSubtree(
                              key: _timelineKey,
                              child: ListView(
                                key: const ValueKey('chat-timeline'),
                                controller: scroll,
                                physics: const AlwaysScrollableScrollPhysics(),
                                keyboardDismissBehavior:
                                    ScrollViewKeyboardDismissBehavior.onDrag,
                                padding: const EdgeInsets.fromLTRB(
                                  20,
                                  16,
                                  20,
                                  8,
                                ),
                                children: [
                                  if (w.loadingDetail && w.turns.isEmpty)
                                    const LinearProgressIndicator(minHeight: 2),
                                  if (w.detailError.isNotEmpty)
                                    ListTile(
                                      title: Text(w.detailError),
                                      trailing: TextButton(
                                        onPressed: w.refreshDetail,
                                        child: const Text('重试'),
                                      ),
                                    ),
                                  ...children,
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
                ConstrainedBox(
                  // 小屏、软键盘、大字号叠加时，操作区可以独立滚动；起始位置优先保留发送键。
                  constraints: BoxConstraints(
                    maxHeight: math.max(0, constraints.maxHeight - 32),
                  ),
                  child: SingleChildScrollView(
                    reverse: true,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        _readingBar(w),
                        RemoteVisibility(
                          key: ValueKey(('requests', w.address, threadId)),
                          visible: pending.isNotEmpty,
                          child: ConstrainedBox(
                            constraints: BoxConstraints(
                              maxHeight: constraints.maxHeight * .35,
                            ),
                            child: SingleChildScrollView(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 16,
                              ),
                              child: RemoteItemGroup(
                                children: [
                                  for (final r in pending)
                                    RequestLauncher(
                                      key: ValueKey('${threadId}_${r['id']}'),
                                      w: w,
                                      request: r,
                                    ),
                                ],
                              ),
                            ),
                          ),
                        ),
                        // 异步提问后任务仍会继续，提问正文可能已经滚出屏幕或收进执行过程。
                        // 入口和输入框放在同一操作区，不随消息列表滚走，也不占用审批入口。
                        if (w.asyncQuestion case final question?)
                          ChatQuestionReply(
                            w: w,
                            item: question,
                            onSubmitted: _followReply,
                          ),
                        ExecutionStatusBar(
                          key: ValueKey(('activity', w.address, threadId)),
                          w: w,
                          compact: compact,
                          // 同一条审批只呈现一个入口；断线、未知回执和停止仍由状态栏负责。
                          hasRequestCards: pending.isNotEmpty,
                          onShowTool: (turn, item) => _showTool(w, turn, item),
                        ),
                        if (w.capable('send'))
                          _composer(w, compact)
                        else
                          Padding(
                            padding: const EdgeInsets.all(16),
                            child: Text(
                              w.loadingDetail
                                  ? '正在确认会话状态…'
                                  : w.selected?['controlReason'] ??
                                        '当前会话仅供查看。请在共享 Codex 桌面打开，或新建会话。',
                              style: TextStyle(
                                color: Theme.of(context)
                                    .colorScheme
                                    .onSurfaceVariant,
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  void _followReply() {
    _restoring = null;
    _bookmarks.remove((_host, threadId));
    _disclosureAnchor = null;
    follow = true;
  }

  /// 点状态条时才加载具体工具。面板与会话内的记录共享缓存、错误重试与文件预览入口。
  /// 只跟踪点开时的工具，避免任务进入下一条命令后把用户正在阅读的输出替换掉。
  void _showTool(Workbench w, Json turn, Json item) {
    final address = w.address;
    final threadId = w.selected?['id'];
    final turnId = turn['id'];
    showRemoteSheet<void>(
      context: context,
      builder: (sheet) => SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 0, 12, 12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      '执行详情',
                      style: Theme.of(sheet).textTheme.titleLarge,
                    ),
                  ),
                  IconButton(
                    tooltip: '关闭',
                    onPressed: () => Navigator.pop(sheet),
                    icon: const Icon(Icons.close),
                  ),
                ],
              ),
              Flexible(
                child: SingleChildScrollView(
                  child: ListenableBuilder(
                    listenable: w,
                    builder: (_, _) {
                      if (address != w.address ||
                          threadId != w.selected?['id']) {
                        return const Text('已切换会话');
                      }
                      final current = w.turns
                          .where((row) => row['id'] == turnId)
                          .firstOrNull;
                      final tool = objects(current?['items'])
                          .where((row) => row['id'] == item['id'])
                          .firstOrNull;
                      if (tool == null) return const Text('该操作已结束');
                      return ToolRecord(
                        item: tool,
                        turnId: turnId?.toString(),
                        w: w,
                        initiallyOpen: true,
                      );
                    },
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// 不猜测消息时间。旧主机和刚创建、尚未同步开始时间的轮次不显示分隔符。
  Widget? _timestamp(Json turn) {
    final ms = turn['startedAtMs'];
    final seconds = turn['startedAt'];
    final time = ms is num
        ? ms
        : seconds is num
        ? seconds * 1000
        : 0;
    if (!time.isFinite || time <= 0 || time > 8640000000000000) {
      return null;
    }
    final start = DateTime.fromMillisecondsSinceEpoch(time.toInt());
    final now = DateTime.now();
    String two(int n) => n.toString().padLeft(2, '0');
    final day = DateUtils.isSameDay(start, now)
        ? '今天'
        : DateUtils.isSameDay(start, DateTime(now.year, now.month, now.day - 1))
        ? '昨天'
        : '${start.year}/${two(start.month)}/${two(start.day)}';
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: Text(
        '$day ${two(start.hour)}:${two(start.minute)}',
        textAlign: TextAlign.center,
        style: TextStyle(
          fontSize: 13,
          color: Theme.of(context).colorScheme.onSurfaceVariant,
        ),
      ),
    );
  }

  Future<void> _paste(VoidCallback pasteText) async {
    final generation = _threadGeneration;
    final w = widget.w;
    final thread = w.selected?['id'];
    final host = w.address;
    bool current() =>
        mounted &&
        generation == _threadGeneration &&
        host == w.address &&
        thread == w.selected?['id'] &&
        _inputFocus.hasFocus;
    try {
      final paths = await AttachmentPicker.clipboardFiles();
      if (!current()) return;
      if (paths.isEmpty) {
        pasteText();
      } else {
        await w.pickAttachments(images: false, pastedPaths: paths);
      }
    } on PlatformException {
      if (!current()) return;
      w.notice = '暂时无法读取剪贴板，请重试。';
      w.emit();
    }
  }

  Widget _composerMenu(BuildContext context, EditableTextState state) {
    if (!AttachmentPicker.windows) {
      return AdaptiveTextSelectionToolbar.editableText(
        editableTextState: state,
      );
    }
    // 仅复制了文件时 Flutter 默认不提供“粘贴”。
    final buttons = state.contextMenuButtonItems.toList();
    final index = buttons.indexWhere(
      (item) => item.type == ContextMenuButtonType.paste,
    );
    final paste = ContextMenuButtonItem(
      type: ContextMenuButtonType.paste,
      label: '粘贴',
      onPressed: () {
        state.hideToolbar();
        unawaited(_paste(() => state.pasteText(SelectionChangedCause.toolbar)));
      },
    );
    if (index < 0) {
      buttons.insert(0, paste);
    } else {
      buttons[index] = paste;
    }
    return AdaptiveTextSelectionToolbar.buttonItems(
      anchors: state.contextMenuAnchors,
      buttonItems: buttons,
    );
  }

  /// 编辑区先给文字与附件一整行，模型和发送按钮共享下一行，窄屏也不挤占输入宽度。
  Widget _composer(Workbench w, bool compact) {
    final scheme = Theme.of(context).colorScheme;
    final settings = object(w.selected?['settings']);
    final effort = effortLabel(settings['effort']?.toString() ?? '默认');
    final reviewer = reviewerLabel(settings['approvalsReviewer']);
    final suggestion = w.promptSuggestion;
    void fillSuggestion() {
      // 手指按下到松开之间可能已有输入法更新或会话切换。控制器和工作台都仍为空
      // 才允许填入，之后沿用普通草稿的编辑与发送流程，绝不触发发送按钮。
      if (suggestion != null &&
          input.text.isEmpty &&
          w.acceptPromptSuggestion(suggestion)) {
        _inputFocus.requestFocus();
      }
    }

    return Container(
      margin: EdgeInsets.fromLTRB(15, 4, 15, compact ? 6 : 12),
      padding: const EdgeInsets.fromLTRB(6, 6, 6, 4),
      decoration: BoxDecoration(
        color: scheme.surface,
        borderRadius: BorderRadius.circular(21),
        border: Border.all(color: scheme.outlineVariant),
        boxShadow: const [
          BoxShadow(
            color: Color(0x0d33216e),
            blurRadius: 12,
            offset: Offset(0, 3),
          ),
        ],
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          RemoteVisibility(
            key: ValueKey(('drafts', w.address, threadId)),
            visible: w.draftAttachments.isNotEmpty,
            child: DraftAttachmentStrip(w: w),
          ),
          RemoteVisibility(
            key: ValueKey(('upload', w.address, threadId)),
            visible: w.uploadLabel.isNotEmpty,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    w.uploadLabel,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                  const SizedBox(height: 4),
                  LinearProgressIndicator(value: w.uploadProgress),
                ],
              ),
            ),
          ),
          // 建议只做预览，不放入 TextEditingController，避免光标、复制和撤销把它当成草稿。
          // 整行都可点，键盘弹出时收为一行；省略号只影响预览，采纳始终使用完整原文。
          if (suggestion != null)
            TextButton(
              // 按住时若有新建议替换旧文本，销毁旧按钮，避免松手采纳尚未读过的内容。
              key: ObjectKey(suggestion),
              onPressed: fillSuggestion,
              style: TextButton.styleFrom(
                backgroundColor: scheme.surfaceContainerLow,
                minimumSize: const Size(48, 48),
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 8,
                ),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
              ),
              child: Row(
                children: [
                  // 来源随建议一起截断，窄屏和大字号下仍为右侧操作保留空间。
                  // 填入时只采纳原文，标签不会出现在草稿中。
                  Expanded(
                    child: Text.rich(
                      TextSpan(
                        children: [
                          TextSpan(
                            text: 'AI 建议  ',
                            style: TextStyle(color: scheme.onSurfaceVariant),
                          ),
                          TextSpan(text: suggestion.text),
                        ],
                      ),
                      maxLines: compact ? 1 : 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: scheme.onSurface),
                    ),
                  ),
                  const SizedBox(width: 8),
                  const Text('填入'),
                ],
              ),
            ),
          // 快捷键仅作用于已聚焦且当前有建议的输入框，其他时候保留原有 Tab 焦点导航。
          CallbackShortcuts(
            bindings: {
              if (suggestion != null)
                const SingleActivator(LogicalKeyboardKey.tab): fillSuggestion,
            },
            child: Actions(
              actions: {
                if (AttachmentPicker.windows)
                  PasteTextIntent: _ComposerPasteAction(_paste),
              },
              child: TextField(
                contextMenuBuilder: _composerMenu,
                controller: input,
                focusNode: _inputFocus,
                minLines: 1,
                maxLines: compact ? 2 : 5,
                maxLength: 50000,
                onChanged: w.setDraft,
                decoration: InputDecoration(
                  counterText: '',
                  hintText: w.active
                      ? w.capable('steer')
                            ? '追加要求…'
                            : '任务完成后发送…'
                      : w.planning
                      ? '描述需求，先制定计划…'
                      : '给 Codex 发送消息…',
                  hintMaxLines: 1,
                  filled: false,
                  isDense: true,
                  border: InputBorder.none,
                  enabledBorder: InputBorder.none,
                  focusedBorder: InputBorder.none,
                  contentPadding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 9,
                  ),
                ),
              ),
            ),
          ),
          Row(
            children: [
              IconButton(
                tooltip: AttachmentPicker.windows
                    ? '选择文件（也可按 Ctrl+V 粘贴文件）'
                    : '选择附件',
                onPressed:
                    w.canWrite && !w.preparingSend && !w.pickingAttachments
                    ? () => _chooseAttachment(context, w)
                    : null,
                icon: w.pickingAttachments
                    ? const SizedBox.square(
                        dimension: 20,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.add_rounded, size: 25),
              ),
              Expanded(
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: Tooltip(
                    message: '会话设置',
                    child: TextButton(
                      onPressed: w.canWrite && !w.loadingDetail
                          ? () => editSessionSettings(context, w)
                          : null,
                      style: TextButton.styleFrom(
                        foregroundColor: scheme.onSurface,
                        minimumSize: const Size(48, 48),
                        padding: const EdgeInsets.symmetric(horizontal: 4),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          // 保留真实审核策略和独立的 Plan 标志，不允许长模型名遮蔽本轮模式。
                          if (w.planning) ...[
                            Text(
                              'Plan',
                              style: TextStyle(
                                color: scheme.primary,
                                fontWeight: RemoteTheme.emphasis,
                              ),
                            ),
                            const SizedBox(width: 6),
                          ],
                          Flexible(
                            child: Text(
                              '${settings['fastMode'] == true ? 'Fast · ' : ''}${modelDisplayName(w)} · $effort · $reviewer',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(fontSize: 13),
                            ),
                          ),
                          Icon(
                            Icons.keyboard_arrow_down_rounded,
                            size: 17,
                            color: scheme.onSurfaceVariant,
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
              ComposerSendButton(
                // 切换主机或会话后，旧请求的完成事件不能污染新输入框的按钮反馈。
                key: ValueKey((
                  'composer-send',
                  w.address,
                  threadId,
                  _threadGeneration,
                )),
                enabled: w.canSend,
                appending: w.active,
                uploading: w.uploadLabel.isNotEmpty,
                onSend: () async {
                  _followReply();
                  await w.send();
                },
              ),
            ],
          ),
        ],
      ),
    );
  }

  /// 只把当前会话末尾的真实新增消息标为入场候选。首屏历史、上翻分页、后台更新
  /// 都直接展示；记录内容首次可见的 ID，空的流式占位不会提前消耗入场机会。
  void _trackMessageEntrances(Workbench w) {
    if (!follow || !w.foreground) _enteringMessages.clear();
    final lastKnown = w.turns.lastIndexWhere(
      (turn) => _seenTurns.contains(turn['id']?.toString()),
    );
    for (var index = 0; index < w.turns.length; index++) {
      final turn = w.turns[index];
      final turnId = turn['id']?.toString();
      final atTail = index >= lastKnown;
      for (final item in objects(turn['items'])) {
        final id = item['id']?.toString();
        final type = item['type'];
        if (id == null || !['userMessage', 'agentMessage'].contains(type)) {
          continue;
        }
        if (type == 'agentMessage' && readable(item['text']).isEmpty) continue;
        if (_seenMessages.add(id) &&
            _baselineReady &&
            atTail &&
            !w.loadingDetail &&
            !w.loadingOlder &&
            follow &&
            w.foreground) {
          _enteringMessages.add(id);
        }
      }
      if (turnId != null) _seenTurns.add(turnId);
    }
    if (!w.loadingDetail) _baselineReady = true;
  }

  Future<void> _chooseAttachment(BuildContext context, Workbench w) async {
    if (AttachmentPicker.windows) {
      await w.pickAttachments(images: false);
      return;
    }
    final images = await showRemoteSheet<bool>(
      context: context,
      builder: (context) => SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.photo_library_outlined),
              title: const Text('相册'),
              subtitle: const Text('选择图片'),
              onTap: () => Navigator.pop(context, true),
            ),
            ListTile(
              leading: const Icon(Icons.insert_drive_file_outlined),
              title: const Text('文件'),
              subtitle: const Text('选择文档或其他附件'),
              onTap: () => Navigator.pop(context, false),
            ),
            const SizedBox(height: 12),
          ],
        ),
      ),
    );
    if (images != null && mounted) await w.pickAttachments(images: images);
  }

  List<Widget> _turn(Json turn, Workbench w, {bool includeHistory = true}) {
    if (turn['itemsView'] == 'timeline') return _timelineTurn(turn, w);
    final result = <Widget>[];
    var historyAdded = false;
    // 摘要正文始终可读，执行过程放在问题与回答之间；展开后才构建详情子树。
    void addHistory() {
      if (!includeHistory || historyAdded || turn['itemsView'] != 'summary') {
        return;
      }
      historyAdded = true;
      result.add(
        TurnHistoryPanel(
          key: ValueKey(('turn-history', threadId, turn['id'])),
          w: w,
          turn: turn,
          builder: (items) => Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: _turn(
              {...turn, 'items': items},
              w,
              includeHistory: false,
            ),
          ),
        ),
      );
    }

    var tools = <Json>[];
    void flush() {
      if (tools.isNotEmpty) {
        result.add(
          ToolGroup(
            key: ValueKey('${threadId}_${turn['id']}_${tools.first['id']}'),
            items: List.of(tools),
            w: w,
          ),
        );
        tools = [];
      }
    }

    for (final item in objects(turn['items'])) {
      final type = item['type'];
      if (['reasoning', 'contextCompaction'].contains(type)) continue;
      if (type != 'userMessage') addHistory();
      if (type == 'plan') {
        flush();
        result.add(_plan(turn, item, w));
      } else if (['userMessage', 'agentMessage'].contains(type)) {
        flush();
        result.add(
          RemoteEntrance(
            key: ValueKey(('message-motion', threadId, item['id'])),
            identity: item['id'],
            enabled: _enteringMessages.contains(item['id']?.toString()),
            onComplete: () {
              _enteringMessages.remove(item['id']?.toString());
              _scheduleReadCheck();
            },
            child: Message(
              key: ValueKey('${threadId}_${item['id']}'),
              item: item,
              w: w,
              onSendReply: _followReply,
            ),
          ),
        );
      } else {
        tools.add(item);
      }
    }
    flush();
    addHistory();
    if (turn['error'] != null) {
      result.add(
        Text(
          readable(turn['error']),
          style: const TextStyle(color: Colors.red),
        ),
      );
    }
    return result;
  }

  /// 用时折叠区仅控制可见性，内容已在首次会话响应中准备好；工具行自身负责单条详情请求。
  List<Widget> _timelineTurn(Json turn, Workbench w) {
    // 追加属于用户新的发言边界。每段分别折叠过程，不能把后续问题、回复重新排列到旧答案前。
    final segments = <List<Json>>[];
    var hasResponse = false;
    for (final item in objects(turn['items'])) {
      if (segments.isEmpty || item['type'] == 'userMessage' && hasResponse) {
        segments.add([]);
        hasResponse = false;
      }
      segments.last.add(item);
      if (item['type'] != 'userMessage') hasResponse = true;
    }
    return [
      for (var index = 0; index < segments.length; index++)
        ..._timelineSegment(
          {
            ...turn,
            'items': segments[index],
            if (index > 0) 'processLabel': '执行过程',
          },
          w,
          index,
        ),
    ];
  }

  List<Widget> _timelineSegment(Json turn, Workbench w, int segment) {
    final items = objects(turn['items']);
    final leading = items
        .takeWhile((item) => item['type'] == 'userMessage')
        .toList();
    final rest = items.skip(leading.length).toList();
    final results = rest
        .where(
          (item) =>
              item['type'] == 'plan' ||
              (item['type'] == 'agentMessage' &&
                  item['phase'] == 'final_answer'),
        )
        .toList();
    final process = rest
        .where(
          (item) =>
              !results.contains(item) &&
              !['reasoning', 'contextCompaction'].contains(item['type']),
        )
        .toList();
    return [
      ..._turn(
        {...turn, 'itemsView': 'full', 'items': leading},
        w,
        includeHistory: false,
      ),
      if (process.isNotEmpty)
        TurnProcessPanel(
          key: ValueKey(('process', threadId, turn['id'], segment)),
          turn: turn,
          onDisclosure: _beginDisclosure,
          builder: () => Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [..._processRows(process, turn, w)],
          ),
        ),
      ..._turn(
        {...turn, 'itemsView': 'full', 'items': results},
        w,
        includeHistory: false,
      ),
    ];
  }

  /// 说明、失败、文件变动和进行中的操作都是时间线边界。仅把两个边界之间
  /// 已完成的常规工具折成一行，保持原始顺序，展开分组也不预取工具详情。
  Iterable<Widget> _processRows(
    List<Json> process,
    Json turn,
    Workbench w,
  ) sync* {
    Widget tool(Json item) => ToolRecord(
      key: ValueKey(('tool', threadId, turn['id'], item['id'])),
      item: item,
      w: w,
      turnId: turn['id'].toString(),
      onDisclosure: _beginDisclosure,
      initiallyOpen:
          turn['status'] == 'inProgress' &&
          item['type'] == 'fileChange' &&
          item['detailsDeferred'] != true,
    );

    for (var i = 0; i < process.length;) {
      final item = process[i];
      if (item['type'] == 'agentMessage') {
        // 阶段说明沿用正文的链接和提问交互，头像留给本段的最终答复。
        yield Message(
          key: ValueKey('${threadId}_${item['id']}'),
          item: item,
          w: w,
          progress: true,
          onSendReply: _followReply,
        );
        i++;
        continue;
      }
      final start = i;
      while (i < process.length && _routineTool(process[i])) {
        i++;
      }
      if (i - start < 2) {
        yield tool(item);
        i = start + 1;
        continue;
      }
      final batch = process.sublist(start, i);
      yield _ToolBatch(
        key: ValueKey(('batch', threadId, turn['id'], item['id'])),
        items: batch,
        buildTool: tool,
        onDisclosure: _beginDisclosure,
      );
    }
  }

  /// 结构化最终计划单独呈现，避免混入可折叠的工具日志而导致手机看不到方案。
  /// 正文保持完整；执行入口只属于最新完成方案，按钮提交不消耗输入框草稿。
  Widget _plan(Json turn, Json item, Workbench w) {
    final text = readable(item['text']);
    final complete = turn['status'] == 'completed';
    final current =
        w.turns.lastOrNull?['id'] == turn['id'] &&
        w
                .planItems(turn)
                .where((entry) => entry['type'] == 'plan')
                .lastOrNull?['id'] ==
            item['id'];
    return Padding(
      key: ValueKey('${threadId}_${item['id']}'),
      padding: const EdgeInsets.only(bottom: 20),
      child: Card(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  const Icon(Icons.assignment_outlined),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      complete
                          ? '计划'
                          : turn['status'] == 'inProgress'
                          ? '正在制定计划…'
                          : '未完成的计划',
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                  ),
                  IconButton(
                    tooltip: '复制计划',
                    onPressed: text.isEmpty
                        ? null
                        : () async {
                            await Clipboard.setData(ClipboardData(text: text));
                            if (mounted) {
                              ScaffoldMessenger.of(context).showSnackBar(
                                const SnackBar(content: Text('计划已复制')),
                              );
                            }
                          },
                    icon: const Icon(Icons.copy_outlined),
                  ),
                ],
              ),
              if (text.isNotEmpty)
                MarkdownBody(
                  data: text,
                  selectable: true,
                  styleSheet: conversationStyle(context),
                  builders: {'pre': ConversationCodeBuilder()},
                  onTapLink: (_, href, _) {
                    if (href != null) openReference(context, w, href);
                  },
                ),
              TextButton.icon(
                onPressed: text.isEmpty
                    ? null
                    : () => showDialog<void>(
                        context: context,
                        builder: (context) => Dialog.fullscreen(
                          child: Scaffold(
                            appBar: AppBar(
                              title: const Text('计划全文'),
                              leading: IconButton(
                                tooltip: '关闭',
                                icon: const Icon(Icons.close),
                                onPressed: () => Navigator.pop(context),
                              ),
                            ),
                            body: SafeArea(
                              child: Markdown(
                                styleSheet: conversationStyle(context),
                                builders: {'pre': ConversationCodeBuilder()},
                                data: text,
                                selectable: true,
                                onTapLink: (_, href, _) {
                                  if (href != null) {
                                    openReference(context, w, href);
                                  }
                                },
                              ),
                            ),
                          ),
                        ),
                      ),
                icon: const Icon(Icons.open_in_full, size: 18),
                label: const Text('展开查看'),
              ),
              if (current && complete && w.capable('send')) ...[
                const SizedBox(height: 16),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    FilledButton.icon(
                      style: FilledButton.styleFrom(
                        minimumSize: const Size(48, 48),
                      ),
                      onPressed: w.canExecutePlan(turn, item)
                          ? () => w.executePlan(turn, item)
                          : null,
                      icon: const Icon(Icons.play_arrow),
                      label: Text(
                        w.pending(w.selected!['id'])?['kind'] == 'execute-plan'
                            ? '正在确认执行…'
                            : '开始执行',
                      ),
                    ),
                    TextButton(
                      onPressed: w.canWrite && !w.active && w.planning
                          ? () {
                              // 使用现有输入框承载修改意见，保留已经输入的草稿，不自动发送。
                              FocusScope.of(context).requestFocus(_inputFocus);
                            }
                          : null,
                      child: const Text('继续调整'),
                    ),
                  ],
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class Message extends StatelessWidget {
  const Message({
    super.key,
    required this.item,
    required this.w,
    this.onSendReply,
    this.progress = false,
  });
  final bool progress;
  final Json item;
  final Workbench w;
  final VoidCallback? onSendReply;
  @override
  Widget build(BuildContext context) {
    final user = item['type'] == 'userMessage';
    final cwd = w.selected?['cwd']?.toString();
    final parts = user
        ? userMessageParts(objects(item['content']), cwd)
        : <Json>[];
    if (user) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          _userContent(context, parts, cwd),
          if (item['localDelivery'] != null)
            Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: Text(
                const {
                      'sending': '正在追加…',
                      'sent': '已追加',
                      'unknown': '追加结果待确认',
                      'delivered': '已追加',
                    }[item['localDelivery']] ??
                    '',
                style: TextStyle(
                  fontSize: 12,
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
            ),
        ],
      );
    }
    final text = readable(item['text']);
    if (text.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: progress
          ? const EdgeInsets.only(top: 8, bottom: 4)
          : const EdgeInsets.only(bottom: 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (!progress) ...[
            Row(
              children: [
                Image.asset(
                  'assets/pixel/bot.png',
                  width: 30,
                  height: 27,
                  fit: BoxFit.contain,
                  filterQuality: FilterQuality.none,
                  excludeFromSemantics: true,
                ),
                const SizedBox(width: 9),
                Text(
                  'Codex',
                  style: TextStyle(
                    fontSize: 17,
                    fontWeight: RemoteTheme.emphasis,
                    letterSpacing: -.35,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 9),
          ],
          _markdown(context, text, cwd),
          // 异步问题统一从输入区回答，即使正文另含 Markdown 列表，也只提供一个入口。
          if (item['delivery'] != 'async')
            ChatQuestionReply(w: w, item: item, onSubmitted: onSendReply),
        ],
      ),
    );
  }

  Widget _userContent(BuildContext context, List<Json> parts, String? cwd) {
    final attachments = [
      for (final part in parts)
        if (userAttachment(part, cwd) case final AttachmentSource source)
          source,
    ];
    // 全消息只保留一条附件栏；图片始终在左边，不随文本穿插而拆成几组或换行。
    final ordered = [
      ...attachments.where((source) => source.image),
      ...attachments.where((source) => !source.image),
    ];
    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: Align(
        alignment: Alignment.centerRight,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: RemoteTheme.readingWidth),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              if (ordered.isNotEmpty) ...[
                AttachmentStrip(
                  children: [
                    for (final attachment in ordered)
                      AttachmentButton.resolved(
                        w: w,
                        attachment: attachment,
                        inStrip: true,
                      ),
                  ],
                ),
                const SizedBox(height: 8),
              ],
              for (final part in parts)
                if (part['type'] == 'text' && readable(part['text']).isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 6),
                    child: Container(
                      // 限制文字气泡宽度，附件栏仍能使用整行空间。
                      constraints: BoxConstraints(
                        maxWidth: math.min(
                          RemoteTheme.readingWidth * .86,
                          MediaQuery.sizeOf(context).width * .78,
                        ),
                      ),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 15,
                        vertical: 12,
                      ),
                      decoration: BoxDecoration(
                        color: Theme.of(context).colorScheme.secondaryContainer,
                        borderRadius: const BorderRadius.only(
                          topLeft: Radius.circular(18),
                          topRight: Radius.circular(18),
                          bottomLeft: Radius.circular(18),
                          bottomRight: Radius.circular(5),
                        ),
                      ),
                      child: _markdown(context, readable(part['text']), cwd),
                    ),
                  ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _markdown(BuildContext context, String text, String? cwd) =>
      MarkdownBody(
        styleSheet: conversationStyle(context),
        builders: {'pre': ConversationCodeBuilder()},
        paddingBuilders: {
          for (final tag in ['h1', 'h2', 'h3'])
            tag: ConversationHeadingBuilder(),
        },
        data: text,
        selectable: true,
        onTapLink: (_, href, _) {
          if (href != null) openReference(context, w, href);
        },
        imageBuilder: (uri, title, alt) => AttachmentButton.resolved(
          w: w,
          attachment: imageSource(
            uri.toString(),
            cwd,
            name: alt?.isNotEmpty == true ? alt! : title ?? '图片',
          ),
        ),
      );
}

/// 一轮详情的展开状态留在界面，数据和游标由工作台管理，切换会话后旧请求不能回填。
/// 已完成轮次默认收起，执行中的轮次默认展示公开进展；用户的展开选择不随刷新重置。
class TurnProcessPanel extends StatefulWidget {
  const TurnProcessPanel({
    super.key,
    required this.turn,
    required this.builder,
    this.onDisclosure,
  });
  final Json turn;
  final Widget Function() builder;
  final ValueChanged<BuildContext>? onDisclosure;
  @override
  State<TurnProcessPanel> createState() => _TurnProcessPanelState();
}

class _TurnProcessPanelState extends State<TurnProcessPanel> {
  bool open = false;
  @override
  Widget build(BuildContext context) {
    // 正在处理的公开说明和各条活动直接进入时间线，避免与输入区的实时状态重复。
    if (widget.turn['status'] == 'inProgress') return widget.builder();
    final failures = objects(widget.turn['items']).where(_toolFailed).length;
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: ExpansionTile(
        initiallyExpanded: open,
        tilePadding: const EdgeInsets.symmetric(horizontal: 4),
        title: Wrap(
          spacing: 12,
          children: [
            Text(
              widget.turn['processLabel'] ?? turnDurationLabel(widget.turn),
              style: TextStyle(
                fontSize: 13,
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
            if (failures > 0)
              Text(
                '$failures 次操作失败',
                style: TextStyle(
                  fontSize: 13,
                  color: Theme.of(context).colorScheme.error,
                ),
              ),
          ],
        ),
        expansionAnimationStyle: RemoteMotion.style(context),
        onExpansionChanged: (value) {
          widget.onDisclosure?.call(context);
          setState(() => open = value);
        },
        children: [if (open) widget.builder()],
      ),
    );
  }
}

/// 上游优先提供毫秒时长；旧协议缺少时长时从轮次时间戳计算，不从消息文字猜测用时。
String turnDurationLabel(Json turn) {
  if (turn['status'] == 'inProgress') return '执行中';
  num? milliseconds = turn['durationMs'] is num ? turn['durationMs'] : null;
  if (milliseconds == null &&
      turn['startedAt'] is num &&
      turn['completedAt'] is num) {
    milliseconds = (turn['completedAt'] - turn['startedAt']) * 1000;
  }
  if (milliseconds == null) return '用时';
  final seconds = (milliseconds / 1000).floor().clamp(0, 1000000000);
  final hours = seconds ~/ 3600,
      minutes = (seconds % 3600) ~/ 60,
      remainder = seconds % 60;
  return '用时 ${hours > 0 ? '$hours小时 ' : ''}${minutes > 0 ? '$minutes分钟 ' : ''}$remainder秒';
}

class TurnHistoryPanel extends StatefulWidget {
  const TurnHistoryPanel({
    super.key,
    required this.w,
    required this.turn,
    required this.builder,
  });
  final Workbench w;
  final Json turn;
  final Widget Function(List<Json>) builder;
  @override
  State<TurnHistoryPanel> createState() => _TurnHistoryPanelState();
}

class _TurnHistoryPanelState extends State<TurnHistoryPanel> {
  bool open = false;
  @override
  Widget build(BuildContext context) {
    final id = widget.turn['id'].toString();
    final history = widget.w.turnHistory[id] ?? {};
    // 完成事件使旧缓存失效时，仅为仍展开的轮次重新读取，不自动预取其他轮次。
    if (open && history.isEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && open) widget.w.loadTurnHistory(id);
      });
    }
    final visibleIds = objects(widget.turn['items'])
        .map((item) => item['id'])
        .whereType<String>()
        .toSet();
    final extra = objects(history['items'])
        .where((item) => !visibleIds.contains(item['id']))
        .toList();
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: ExpansionTile(
        title: const Text('查看执行过程', style: TextStyle(fontSize: 13)),
        leading: const Icon(Icons.history, size: 18),
        expansionAnimationStyle: RemoteMotion.style(context),
        onExpansionChanged: (value) {
          setState(() => open = value);
          if (value && history.isEmpty) widget.w.loadTurnHistory(id);
        },
        children: [
          if (open)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  widget.builder(extra),
                  if (history['loading'] == true)
                    const Padding(
                      padding: EdgeInsets.all(12),
                      child: Row(
                        children: [
                          SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          ),
                          SizedBox(width: 12),
                          Text('正在读取执行过程…'),
                        ],
                      ),
                    ),
                  if (history['error'] is String && history['error'] != '') ...[
                    Text(
                      history['error'],
                      style: TextStyle(
                        color: Theme.of(context).colorScheme.error,
                      ),
                    ),
                    TextButton(
                      onPressed: () => widget.w.loadTurnHistory(id),
                      child: const Text('重试读取执行过程'),
                    ),
                  ] else if (history['loading'] != true &&
                      history['nextCursor'] != null)
                    TextButton(
                      onPressed: () => widget.w.loadTurnHistory(id),
                      child: const Text('加载更多过程'),
                    )
                  else if (history['loaded'] == true &&
                      extra.isEmpty &&
                      history['loading'] != true)
                    const Padding(
                      padding: EdgeInsets.all(12),
                      child: Text('本轮没有额外的执行过程。'),
                    ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

class ToolGroup extends StatefulWidget {
  const ToolGroup({super.key, required this.items, required this.w});
  final List<Json> items;
  final Workbench w;
  @override
  State<ToolGroup> createState() => _ToolGroupState();
}

class _ToolGroupState extends State<ToolGroup> {
  bool opened = false;
  List<Json> get items => widget.items;
  Workbench get w => widget.w;
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 12),
    child: Material(
      type: MaterialType.transparency,
      child: ExpansionTile(
        // 收起的工具组不创建单项控件，也不序列化大型输出；首次展开后保留内部阅读状态。
        maintainState: true,
        onExpansionChanged: (value) {
          if (value && !opened) setState(() => opened = true);
        },
        tilePadding: const EdgeInsets.symmetric(horizontal: 4),
        dense: true,
        visualDensity: VisualDensity.compact,
        iconColor: Theme.of(context).colorScheme.onSurfaceVariant,
        collapsedIconColor: Theme.of(context).colorScheme.onSurfaceVariant,
        expansionAnimationStyle: RemoteMotion.style(context),
        title: Text(
          '执行过程 · ${items.length} 项',
          style: TextStyle(
            fontSize: 13,
            color: Theme.of(context).colorScheme.onSurfaceVariant,
          ),
        ),
        subtitle:
            items.any(
              (i) =>
                  i['status'] == 'failed' ||
                  (i['exitCode'] is num && i['exitCode'] != 0),
            )
            ? const Text('包含失败操作', style: TextStyle(color: Colors.red))
            : null,
        leading: Icon(
          items.every((item) => item['status'] == 'completed')
              ? Icons.check_circle_outline
              : Icons.terminal,
          size: 18,
        ),
        children: [
          if (opened)
            for (final item in items) _tool(context, item),
        ],
      ),
    ),
  );
  Widget _tool(BuildContext context, Json item) =>
      ToolRecord(key: ValueKey(item['id']), item: item, w: w);
}

bool _toolFailed(Json item) =>
    item['status'] == 'failed' ||
    (item['exitCode'] is num && item['exitCode'] != 0);

bool _routineTool(Json item) =>
    item['status'] == 'completed' &&
    !_toolFailed(item) &&
    const {
      'commandExecution',
      'imageView',
      'webSearch',
      'collabAgentToolCall',
    }.contains(item['type']);

/// 摘要只使用公开标题，避免解析或展示可能很长的原始命令参数。
String _actionName(Json item) {
  if (item['type'] != 'commandExecution') {
    return _toolNames[item['type']] ?? '工具';
  }
  final title = item['title']?.toString() ?? '';
  if (title.startsWith('读取')) return '读取文件';
  if (title.startsWith('搜索')) return '搜索代码';
  if (title.startsWith('查找') || title.startsWith('列出')) return '查找文件';
  return '运行命令';
}

class _ToolBatch extends StatefulWidget {
  const _ToolBatch({
    super.key,
    required this.items,
    required this.buildTool,
    required this.onDisclosure,
  });
  final List<Json> items;
  final Widget Function(Json) buildTool;
  final ValueChanged<BuildContext> onDisclosure;
  @override
  State<_ToolBatch> createState() => _ToolBatchState();
}

class _ToolBatchState extends State<_ToolBatch> {
  bool open = false;
  @override
  Widget build(BuildContext context) {
    final actions = widget.items.map(_actionName).toSet();
    final title = actions.length == 1
        ? '${actions.first} · ${widget.items.length} 次'
        : '${actions.take(2).join('、')}${actions.length > 2 ? '等' : ''} · ${widget.items.length} 项';
    final color = Theme.of(context).colorScheme.onSurfaceVariant;
    return ExpansionTile(
      initiallyExpanded: open,
      dense: true,
      minTileHeight: 44,
      tilePadding: EdgeInsets.zero,
      showTrailingIcon: false,
      expansionAnimationStyle: RemoteMotion.style(context),
      title: Row(
        children: [
          Icon(
            open
                ? Icons.keyboard_arrow_down_rounded
                : Icons.chevron_right_rounded,
            color: color,
            size: 18,
          ),
          const SizedBox(width: 6),
          Flexible(
            child: Text(title, style: TextStyle(fontSize: 14, color: color)),
          ),
        ],
      ),
      onExpansionChanged: (value) {
        widget.onDisclosure(context);
        setState(() => open = value);
      },
      childrenPadding: const EdgeInsets.only(left: 12),
      children: [
        if (open)
          for (final item in widget.items) widget.buildTool(item),
      ],
    );
  }
}

const _toolNames = {
  'commandExecution': '运行命令',
  'fileChange': '修改文件',
  'webSearch': '检索网页',
  'imageView': '查看图片',
  'imageGeneration': '生成图片',
  'mcpToolCall': '调用工具',
  'dynamicToolCall': '调用工具',
  'functionCallOutput': '工具结果',
  'autoApprovalReview': '自动审核',
  'collabAgentToolCall': '协作任务',
};

/// 收起时只使用轻量标题和文件统计，不为获取数量预取工具详情。
class ToolRecord extends StatefulWidget {
  const ToolRecord({
    super.key,
    required this.item,
    required this.w,
    this.turnId,
    this.onDisclosure,
    this.initiallyOpen = false,
  });
  final bool initiallyOpen;
  final Json item;
  final Workbench w;
  final String? turnId;
  final ValueChanged<BuildContext>? onDisclosure;
  @override
  State<ToolRecord> createState() => _ToolRecordState();
}

class _ToolRecordState extends State<ToolRecord> {
  late bool open = widget.initiallyOpen;
  // 同一份已加载详情仅解析一次；消息流式增量不能反复切分大型补丁。
  Object? _previousChanges;
  List<FilePatch> _patches = const [];
  Workbench get w => widget.w;
  @override
  Widget build(BuildContext context) {
    final item = widget.item;
    final deferred = item['detailsDeferred'] == true && widget.turnId != null;
    final detail = w.itemDetails['${widget.turnId}/${item['id']}'];
    if (open && deferred && detail == null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && open) {
          w.loadItemDetail(widget.turnId!, item['id'].toString());
        }
      });
    }
    final resolved = deferred ? object(detail?['item']) : item;
    final changes = resolved['changes'];
    if (!identical(changes, _previousChanges)) {
      _previousChanges = changes;
      _patches = objects(changes).map(FilePatch.fromJson).toList();
    }
    final fileChange = item['type'] == 'fileChange';
    final count = item['fileCount'] ?? _patches.length;
    final stats = item['added'] is int && item['removed'] is int
        ? (added: item['added'] as int, removed: item['removed'] as int)
        : FilePatch.aggregate(_patches);
    final failed = _toolFailed(item);
    final done = item['status'] == 'completed' && !failed;
    final scheme = Theme.of(context).colorScheme;
    final name = fileChange && count is int && count > 0 && done
        ? '已修改 $count 个文件'
        : item['title'] ??
              item['tool'] ??
              item['name'] ??
              _toolNames[item['type']] ??
              item['type'] ??
              '工具活动';
    return ExpansionTile(
      initiallyExpanded: open,
      tilePadding: EdgeInsets.zero,
      minTileHeight: 46,
      dense: true,
      showTrailingIcon: false,
      title: Row(
        children: [
          if (failed || !done || fileChange) ...[
            Icon(
              failed
                  ? Icons.error_outline_rounded
                  : fileChange
                  ? Icons.difference_outlined
                  : Icons.terminal_rounded,
              size: 18,
              color: failed ? scheme.error : scheme.primary,
            ),
            const SizedBox(width: 6),
          ] else ...[
            Icon(
              open
                  ? Icons.keyboard_arrow_down_rounded
                  : Icons.chevron_right_rounded,
              size: 18,
              color: scheme.onSurfaceVariant,
            ),
            const SizedBox(width: 6),
          ],
          Flexible(
            child: Text(
              name,
              maxLines: open ? null : 2,
              overflow: open ? null : TextOverflow.ellipsis,
              semanticsLabel: failed ? '执行失败，$name' : null,
              style: TextStyle(
                fontSize: 14,
                color: failed
                    ? scheme.error
                    : done && !fileChange
                    ? scheme.onSurfaceVariant
                    : scheme.onSurface,
              ),
            ),
          ),
          if (fileChange && stats != null) ...[
            const SizedBox(width: 8),
            Flexible(
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: ChangeTotals(count: stats),
              ),
            ),
          ],
          if (failed || !done || fileChange)
            Icon(
              open
                  ? Icons.keyboard_arrow_down_rounded
                  : Icons.chevron_right_rounded,
              size: 18,
              color: scheme.onSurfaceVariant,
            ),
        ],
      ),
      expansionAnimationStyle: RemoteMotion.style(context),
      onExpansionChanged: (value) {
        widget.onDisclosure?.call(context);
        setState(() => open = value);
        if (value && deferred && detail == null) {
          w.loadItemDetail(widget.turnId!, item['id'].toString());
        }
      },
      childrenPadding: const EdgeInsets.only(left: 28, bottom: 10),
      expandedCrossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (open)
          if (!deferred || detail?['loaded'] == true)
            _body(context, resolved)
          else if (detail?['error'] is String && detail?['error'] != '')
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  detail!['error'],
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
                TextButton(
                  onPressed: () =>
                      w.loadItemDetail(widget.turnId!, item['id'].toString()),
                  child: const Text('重试读取工具详情'),
                ),
              ],
            )
          else
            const Padding(
              padding: EdgeInsets.all(12),
              child: Row(
                children: [
                  SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                  SizedBox(width: 12),
                  Text('正在读取工具详情…'),
                ],
              ),
            ),
      ],
    );
  }

  Widget _body(BuildContext context, Json item) {
    var output =
        item['aggregatedOutput'] ??
        item['output'] ??
        item['result'] ??
        item['error'];
    if (item['type'] == 'imageGeneration') output = item['error'];
    if (['dynamicToolCall', 'functionCallOutput'].contains(item['type'])) {
      final parts = item['type'] == 'dynamicToolCall'
          ? item['contentItems']
          : item['output'];
      if (parts is List) {
        output = objects(parts)
            .where(
              (part) => !['inputImage', 'input_image'].contains(part['type']),
            )
            .map((part) => part['text'] ?? readable(part))
            .join('\n');
      }
    }
    final text = readable(output);
    // 详情面板可以比原记录存活更久。点击某个文件时必须沿用该记录的主机、会话和目录。
    final cwd = item['cwd']?.toString() ?? w.selected?['cwd']?.toString();
    final threadId = w.selected?['id'];
    final address = w.address;
    final workbench = w;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_patches.isNotEmpty)
          FileChangePreview(
            patches: _patches,
            onOpen: (sheet, path) {
              if (address != workbench.address ||
                  threadId != workbench.selected?['id']) {
                Navigator.pop(sheet);
                return;
              }
              final source = fileSource(path, cwd, rawPath: true);
              showAttachment(
                sheet,
                workbench,
                '',
                source.name,
                attachment: source,
              );
            },
          ),
        if ((_patches.isEmpty && item['status'] != null) ||
            item['status'] == 'failed' ||
            item['exitCode'] != null)
          Text(
            '${statusLabel(item['status'])}${item['exitCode'] != null ? ' · 退出码 ${item['exitCode']}' : ''}',
            style: TextStyle(
              fontSize: 12,
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
          ),
        if (item['command'] != null)
          SelectableText(
            readable(item['command']),
            style: RemoteTheme.code(12),
          ),
        if (text.isNotEmpty)
          ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 360),
            child: SingleChildScrollView(
              child: SelectableText(
                text.length > 80000
                    ? '仅显示最后 80,000 字符\n${text.substring(text.length - 80000)}'
                    : text,
                style: RemoteTheme.code(12),
              ),
            ),
          ),
        for (final attachment in toolAttachments(
          item,
          w.selected?['cwd']?.toString(),
        ))
          AttachmentButton.resolved(w: w, attachment: attachment),
      ],
    );
  }
}

/// 外部网页仍交给浏览器；本机文件引用统一使用已校验的附件来源。
Future<void> openReference(
  BuildContext context,
  Workbench w,
  String source,
) async {
  final uri = Uri.tryParse(source);
  if (uri != null && ['http', 'https'].contains(uri.scheme)) {
    if (!await launchUrl(uri, mode: LaunchMode.externalApplication) &&
        context.mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('无法打开链接，请长按复制。')));
    }
  } else {
    await showAttachment(context, w, source, attachmentName(source));
  }
}

class AttachmentButton extends StatelessWidget {
  const AttachmentButton({
    super.key,
    required this.w,
    required this.source,
    required this.name,
    this.bareImage = false,
  }) : _attachment = null,
       inStrip = false;
  AttachmentButton.resolved({
    super.key,
    required this.w,
    required AttachmentSource attachment,
    this.inStrip = false,
  }) : _attachment = attachment,
       source = '',
       name = attachment.name,
       bareImage = false;
  final Workbench w;
  final String source, name;
  final bool bareImage;

  /// 横栏自行管理间距，避免独立附件的上下留白挤小固定高度的缩略图。
  final bool inStrip;
  final AttachmentSource? _attachment;
  @override
  Widget build(BuildContext context) {
    final cwd = w.selected?['cwd']?.toString();
    final uri = Uri.tryParse(source);
    final attachment =
        _attachment ??
        (bareImage ||
                source.startsWith('data:') ||
                ['http', 'https'].contains(uri?.scheme)
            ? imageSource(source, cwd, name: name, allowBare: bareImage)
            : fileSource(source, cwd, name: name));
    return Padding(
      padding: EdgeInsets.symmetric(vertical: inStrip ? 0 : 6),
      child: AttachmentTile(
        w: w,
        source: attachment,
        onTap: () =>
            showAttachment(context, w, source, name, attachment: attachment),
      ),
    );
  }
}

Future<void> showAttachment(
  BuildContext context,
  Workbench w,
  String source,
  String name, {
  bool bareImage = false,
  AttachmentSource? attachment,
}) async {
  final cwd = w.selected?['cwd']?.toString();
  final uri = Uri.tryParse(source);
  final resolved =
      attachment ??
      (bareImage ||
              source.startsWith('data:') ||
              ['http', 'https'].contains(uri?.scheme)
          ? imageSource(source, cwd, name: name, allowBare: bareImage)
          : fileSource(source, cwd, name: name));
  await showRemoteDialog<void>(
    context: context,
    builder: (_) => AttachmentPreview(w: w, source: resolved),
  );
}
