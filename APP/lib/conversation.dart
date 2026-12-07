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
import 'user_message.dart';
import 'image_preview.dart';
import 'session_settings.dart';
import 'ui/theme/remote_theme.dart';
import 'ui/components/measure_size.dart';
import 'ui/components/press_feedback.dart';
import 'ui/components/attachment_tile.dart';
import 'ui/motion/remote_motion.dart';
export 'attachments.dart' show hostPath;

/// 对话列表保存滚动位置；只有用户接近底部时才跟随流式回复，阅读历史不会被抢走。
class Conversation extends StatefulWidget {
  const Conversation({super.key, required this.w, this.topInset = 0});
  final double topInset;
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
  double _dockHeight = 0;
  final _showLatest = ValueNotifier(false);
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
    follow = false;
    final box = source.findRenderObject();
    _disclosureAnchor = box is RenderBox && box.attached && box.hasSize
        ? (box: box, dy: box.localToGlobal(Offset.zero).dy)
        : null;
    _scheduleScrollSync();
  }

  /// 仅在真实视口到达末尾、内容读取成功、且没有抽屉或弹层遮挡时确认已读。
  /// 阅读旧消息、应用后台和滚动动画途中都不会提前清除侧栏的未读蓝点。
  void _markLatestVisible() {
    if (!mounted ||
        !scroll.hasClients ||
        scroll.position.extentAfter > 1 ||
        scroll.position.isScrollingNotifier.value ||
        ModalRoute.of(context)?.isCurrent != true ||
        Scaffold.maybeOf(context)?.isDrawerOpen == true) {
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
      _disclosureAnchor = null;
      follow = false;
    }
    if (notification is ScrollEndNotification && _userScrolling) {
      _userScrolling = false;
      follow = scroll.hasClients && scroll.position.extentAfter < 120;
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
    final top = viewport.localToGlobal(Offset.zero).dy + widget.topInset;
    final bottom =
        viewport.localToGlobal(Offset.zero).dy +
        viewport.size.height -
        _dockHeight;
    void visit(Element element) {
      final child = element.widget;
      if ((child is Message || child is ToolGroup) && child.key != null) {
        final box = element.findRenderObject();
        if (box is RenderBox && box.attached && box.hasSize) {
          final dy = box.localToGlobal(Offset.zero).dy;
          if (dy + box.size.height > top &&
              dy < bottom &&
              (anchor == null || dy < anchor!.dy)) {
            anchor = (key: child.key!, dy: dy);
          }
        }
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
      if (box == null) return;
      final delta = box!.localToGlobal(Offset.zero).dy - anchor.dy;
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
      follow = true;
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
      for (final turn in w.turns) ..._turn(turn, w),
      if (w.turns.isEmpty && !w.loadingDetail && w.detailError.isEmpty)
        const Padding(
          padding: EdgeInsets.all(32),
          child: Text('会话已准备好，发送消息开始工作。', textAlign: TextAlign.center),
        ),
    ];
    return LayoutBuilder(
      builder: (context, constraints) => Stack(
        children: [
          // 消息始终拥有完整视口，顶部和底部使用真实覆盖区尺寸留白。
          // 留白属于可滚动内容，因此上翻时文字会真实经过玻璃下方。
          Positioned.fill(
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(
                  maxWidth: RemoteTheme.readingWidth,
                ),
                child: RepaintBoundary(
                  child: NotificationListener<ScrollMetricsNotification>(
                    onNotification: (notification) {
                      // 只处理消息列表的尺寸变化，忽略 Markdown 内嵌滚动区。
                      if (notification.depth == 0) _scheduleScrollSync();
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
                              // 上翻正文时收起键盘，草稿保留在工作台中。
                              keyboardDismissBehavior:
                                  ScrollViewKeyboardDismissBehavior.onDrag,
                              padding: EdgeInsets.fromLTRB(
                                RemoteTheme.gutter,
                                widget.topInset + 16,
                                RemoteTheme.gutter,
                                _dockHeight + 24,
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
            ),
          ),
          // 底部设置摘要没有独立卡片，需要同样的渐隐保护，防止历史正文与摘要叠字。
          // 24dp 的过渡在输入区上方结束，按钮与输入框本身仍由后绘制的玻璃层接收事件。
          Positioned(
            bottom: 0,
            left: 0,
            right: 0,
            height: _dockHeight + 24,
            child: IgnorePointer(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [
                      Theme.of(context).colorScheme.surface
                          .withValues(alpha: 0),
                      Theme.of(context).colorScheme.surface
                          .withValues(alpha: .98),
                      Theme.of(context).colorScheme.surface
                          .withValues(alpha: .98),
                    ],
                    stops: [0, 24 / (_dockHeight + 24), 1],
                  ),
                ),
              ),
            ),
          ),
          Positioned(
            bottom: _dockHeight + 8,
            right: 16,
            child: ValueListenableBuilder<bool>(
              valueListenable: _showLatest,
              builder: (context, visible, _) => RemoteVisibility(
                visible: visible,
                child: PressFeedback(
                  child: GlassPanel(
                    radius: 24,
                    padding: EdgeInsets.zero,
                    child: IconButton(
                      tooltip: '回到最新消息',
                      onPressed: () {
                        _disclosureAnchor = null;
                        follow = true;
                        // 系统要求减少动态效果时直接定位；animateTo 不接受零时长。
                        if (MediaQuery.disableAnimationsOf(context)) {
                          scroll.jumpTo(scroll.position.maxScrollExtent);
                          return;
                        }
                        scroll.animateTo(
                          scroll.position.maxScrollExtent,
                          duration: RemoteTheme.motion(
                            context,
                            RemoteTheme.structural,
                          ),
                          curve: Curves.easeOutCubic,
                        );
                      },
                      icon: const Icon(Icons.arrow_downward),
                    ),
                  ),
                ),
              ),
            ),
          ),
          Align(
            alignment: Alignment.bottomCenter,
            child: MeasureSize(
              onChange: (size) {
                if (mounted && (_dockHeight - size.height).abs() > .5) {
                  setState(() => _dockHeight = size.height);
                }
              },
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  maxWidth: RemoteTheme.readingWidth,
                  maxHeight: math.max(
                    0,
                    constraints.maxHeight - widget.topInset - 16,
                  ),
                ),
                // 极短视口优先露出底部输入和发送，额外审批可在自己的区域滚动。
                child: SingleChildScrollView(
                  reverse: true,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      RemoteVisibility(
                        key: ValueKey(('requests', w.address, threadId)),
                        visible: w.requests.any(
                          (r) => r['status'] != 'resolved',
                        ),
                        child: ConstrainedBox(
                          constraints: BoxConstraints(
                            // 按键盘弹出后的实际可用高度分配审批区，短屏也留出消息输入空间。
                            maxHeight: constraints.maxHeight * .35,
                          ),
                          child: SingleChildScrollView(
                            padding: const EdgeInsets.symmetric(horizontal: 12),
                            child: RemoteItemGroup(
                              children: [
                                for (final r in w.requests.where(
                                  (r) => r['status'] != 'resolved',
                                ))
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
                      // 活动条仅显示真实任务状态，停止动作仍由原工作台判断能力。
                      RemoteVisibility(
                        key: ValueKey(('activity', w.address, threadId)),
                        visible: w.active && constraints.maxHeight >= 400,
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 16,
                            vertical: 4,
                          ),
                          child: GlassPanel(
                            blur: false,
                            radius: 20,
                            padding: const EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 8,
                            ),
                            child: Row(
                              children: [
                                Icon(
                                  Icons.auto_awesome,
                                  size: 16,
                                  color: Theme.of(context).colorScheme.primary,
                                ),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: Text(
                                    w.capable('steer')
                                        ? '正在执行 · 可以继续追加指令'
                                        : '正在执行 · 请等待任务完成',
                                    style: TextStyle(fontSize: 12),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                      if (w.capable('send'))
                        Align(
                          alignment: Alignment.centerLeft,
                          child: Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 12),
                            child: TextButton.icon(
                              onPressed: w.canWrite && !w.loadingDetail
                                  ? () => editSessionSettings(context, w)
                                  : null,
                              style: TextButton.styleFrom(
                                minimumSize: const Size(48, 48),
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 8,
                                ),
                              ),
                              icon: const Icon(Icons.tune, size: 15),
                              // Plan 独立保留空间，大字号下不能随模型名称一起被省略。
                              label: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Flexible(
                                    child: Text(
                                      '${modelDisplayName(w)} · ${effortLabel(object(w.selected?['settings'])['effort']?.toString() ?? '默认')} · ${reviewerLabel(object(w.selected?['settings'])['approvalsReviewer'])}',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                  ),
                                  if (w.planning) ...[
                                    const SizedBox(width: 8),
                                    const Text(
                                      'Plan',
                                      style: TextStyle(
                                        fontWeight: FontWeight.w700,
                                      ),
                                    ),
                                  ],
                                ],
                              ),
                            ),
                          ),
                        ),
                      Padding(
                        padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
                        child: !w.capable('send')
                            ? Card(
                                child: Padding(
                                  padding: const EdgeInsets.all(16),
                                  child: Text(
                                    w.loadingDetail
                                        ? '正在确认会话状态…'
                                        : w.selected?['controlReason'] ??
                                              '当前会话仅供查看。请在共享 Codex 桌面打开，或新建会话。',
                                  ),
                                ),
                              )
                            : Center(
                                child: ConstrainedBox(
                                  constraints: const BoxConstraints(
                                    maxWidth: RemoteTheme.readingWidth,
                                  ),
                                  child: GlassPanel(
                                    child: Column(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        RemoteVisibility(
                                          key: ValueKey((
                                            'drafts',
                                            w.address,
                                            threadId,
                                          )),
                                          visible:
                                              w.draftAttachments.isNotEmpty,
                                          child: DraftAttachmentStrip(w: w),
                                        ),
                                        RemoteVisibility(
                                          key: ValueKey((
                                            'upload',
                                            w.address,
                                            threadId,
                                          )),
                                          visible: w.uploadLabel.isNotEmpty,
                                          child: Padding(
                                            padding: const EdgeInsets.symmetric(
                                              horizontal: 12,
                                              vertical: 6,
                                            ),
                                            child: Column(
                                              crossAxisAlignment:
                                                  CrossAxisAlignment.start,
                                              children: [
                                                Text(
                                                  w.uploadLabel,
                                                  maxLines: 1,
                                                  overflow:
                                                      TextOverflow.ellipsis,
                                                  style: Theme.of(context)
                                                      .textTheme
                                                      .bodySmall,
                                                ),
                                                const SizedBox(height: 4),
                                                LinearProgressIndicator(
                                                  value: w.uploadProgress,
                                                ),
                                              ],
                                            ),
                                          ),
                                        ),
                                        Row(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.end,
                                          children: [
                                            IconButton(
                                              tooltip: '选择附件',
                                              onPressed:
                                                  w.canWrite &&
                                                      !w.preparingSend &&
                                                      !w.pickingAttachments
                                                  ? () => _chooseAttachment(
                                                      context,
                                                      w,
                                                    )
                                                  : null,
                                              icon: w.pickingAttachments
                                                  ? const SizedBox(
                                                      width: 20,
                                                      height: 20,
                                                      child:
                                                          CircularProgressIndicator(
                                                            strokeWidth: 2,
                                                          ),
                                                    )
                                                  : const Icon(
                                                      Icons.add_rounded,
                                                      size: 28,
                                                    ),
                                            ),
                                            Expanded(
                                              child: TextField(
                                                controller: input,
                                                focusNode: _inputFocus,
                                                minLines: 1,
                                                maxLines:
                                                    constraints.maxHeight < 400
                                                    ? 2
                                                    : 6,
                                                maxLength: 50000,
                                                onChanged: w.setDraft,
                                                decoration: InputDecoration(
                                                  counterText: '',
                                                  hintText: w.active
                                                      ? '补充指令…'
                                                      : w.planning
                                                      ? '描述需求，先制定计划…'
                                                      : '描述你的任务…',
                                                  filled: false,
                                                  border: InputBorder.none,
                                                  enabledBorder:
                                                      InputBorder.none,
                                                  focusedBorder:
                                                      InputBorder.none,
                                                  contentPadding:
                                                      const EdgeInsets.symmetric(
                                                        horizontal: 14,
                                                        vertical: 12,
                                                      ),
                                                ),
                                              ),
                                            ),
                                            if (w.active &&
                                                w.capable('interrupt'))
                                              IconButton.filledTonal(
                                                tooltip: '停止任务',
                                                onPressed: w.canWrite
                                                    ? w.stop
                                                    : null,
                                                icon: const Icon(
                                                  Icons.stop_rounded,
                                                ),
                                              ),
                                            const SizedBox(width: 4),
                                            PressFeedback(
                                              enabled: w.canSend,
                                              child: FilledButton(
                                                style: FilledButton.styleFrom(
                                                  padding:
                                                      const EdgeInsets.symmetric(
                                                        horizontal: 14,
                                                      ),
                                                ),
                                                onPressed: w.canSend
                                                    ? () {
                                                        _disclosureAnchor =
                                                            null;
                                                        follow = true;
                                                        w.send();
                                                      }
                                                    : null,
                                                child: RemoteSwap(
                                                  child: Text(
                                                    w.preparingSend
                                                        ? '上传中…'
                                                        : w.active
                                                        ? '追加'
                                                        : '发送',
                                                    key: ValueKey((
                                                      w.preparingSend,
                                                      w.active,
                                                    )),
                                                  ),
                                                ),
                                              ),
                                            ),
                                          ],
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                              ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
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
              onSendReply: () {
                _disclosureAnchor = null;
                follow = true;
              },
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
            children: [
              for (final item in process)
                if ([
                  'userMessage',
                  'agentMessage',
                  'plan',
                ].contains(item['type']))
                  ..._turn(
                    {
                      ...turn,
                      'itemsView': 'full',
                      'items': [item],
                    },
                    w,
                    includeHistory: false,
                  )
                else
                  ToolRecord(
                    key: ValueKey(('tool', threadId, turn['id'], item['id'])),
                    item: item,
                    w: w,
                    turnId: turn['id'].toString(),
                    onDisclosure: _beginDisclosure,
                  ),
            ],
          ),
        ),
      ..._turn(
        {...turn, 'itemsView': 'full', 'items': results},
        w,
        includeHistory: false,
      ),
    ];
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
                  styleSheet: MarkdownStyleSheet.fromTheme(Theme.of(context))
                      .copyWith(
                        p: Theme.of(context).textTheme.bodyLarge
                            ?.copyWith(height: 1.65),
                        code: TextStyle(
                          fontFamily: 'monospace',
                          fontSize: 13,
                          color: Theme.of(context).colorScheme.onSurface,
                        ),
                        codeblockDecoration: BoxDecoration(
                          color: Theme.of(context)
                              .colorScheme
                              .surfaceContainerHighest,
                          borderRadius: BorderRadius.circular(12),
                        ),
                      ),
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
  });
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
                      'sent': '已追加，等待响应',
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
    if (!user && text.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(bottom: 24),
      child: Align(
        alignment: user ? Alignment.centerRight : Alignment.centerLeft,
        child: Container(
          constraints: const BoxConstraints(maxWidth: RemoteTheme.readingWidth),
          padding: EdgeInsets.all(user ? 16 : 4),
          decoration: user
              ? BoxDecoration(
                  color: Theme.of(context).colorScheme.secondaryContainer,
                  borderRadius: BorderRadius.circular(20),
                )
              : null,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (!user)
                Text(
                  'Codex',
                  style: Theme.of(context).textTheme.labelMedium
                      ?.copyWith(color: Theme.of(context).colorScheme.primary),
                ),
              if (!user) const SizedBox(height: 6),
              if (text.isNotEmpty) _markdown(context, text, cwd),
              ChatQuestionReply(w: w, item: item, onSubmitted: onSendReply),
              for (final part in parts) ...[
                if (part['type'] == 'text' && readable(part['text']).isNotEmpty)
                  _markdown(context, readable(part['text']), cwd),
                if (userAttachment(part, cwd)
                    case final AttachmentSource attachment)
                  AttachmentButton.resolved(w: w, attachment: attachment),
              ],
            ],
          ),
        ),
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
      padding: const EdgeInsets.only(bottom: 24),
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
                      constraints: const BoxConstraints(
                        maxWidth: RemoteTheme.readingWidth,
                      ),
                      padding: const EdgeInsets.all(16),
                      decoration: BoxDecoration(
                        color: Theme.of(context).colorScheme.secondaryContainer,
                        borderRadius: BorderRadius.circular(20),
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
        styleSheet: MarkdownStyleSheet.fromTheme(Theme.of(context)).copyWith(
          p: Theme.of(context).textTheme.bodyLarge?.copyWith(height: 1.65),
          code: TextStyle(
            fontFamily: 'monospace',
            fontSize: 13,
            color: Theme.of(context).colorScheme.onSurface,
          ),
          codeblockDecoration: BoxDecoration(
            color: Theme.of(context).colorScheme.surfaceContainerHighest
                .withValues(alpha: .6),
            borderRadius: BorderRadius.circular(14),
          ),
        ),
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
  late bool open = widget.turn['status'] == 'inProgress';
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 12),
    child: ExpansionTile(
      initiallyExpanded: open,
      tilePadding: const EdgeInsets.symmetric(horizontal: 4),
      title: Text(
        widget.turn['processLabel'] ?? turnDurationLabel(widget.turn),
        style: TextStyle(
          fontSize: 13,
          color: Theme.of(context).colorScheme.onSurfaceVariant,
        ),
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

/// 收起时仅展示活动名称；状态、退出码和正文都在点击单条后展示。
class ToolRecord extends StatefulWidget {
  const ToolRecord({
    super.key,
    required this.item,
    required this.w,
    this.turnId,
    this.onDisclosure,
  });
  final Json item;
  final Workbench w;
  final String? turnId;
  final ValueChanged<BuildContext>? onDisclosure;
  @override
  State<ToolRecord> createState() => _ToolRecordState();
}

class _ToolRecordState extends State<ToolRecord> {
  bool open = false;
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
    return ExpansionTile(
      title: Text(
        item['title'] ??
            item['tool'] ??
            item['name'] ??
            _toolNames[item['type']] ??
            item['type'] ??
            '工具活动',
        style: const TextStyle(fontSize: 13),
      ),
      expansionAnimationStyle: RemoteMotion.style(context),
      onExpansionChanged: (value) {
        widget.onDisclosure?.call(context);
        setState(() => open = value);
        if (value && deferred && detail == null) {
          w.loadItemDetail(widget.turnId!, item['id'].toString());
        }
      },
      childrenPadding: const EdgeInsets.all(12),
      expandedCrossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (open)
          if (!deferred || detail?['loaded'] == true)
            _body(context, deferred ? object(detail?['item']) : item)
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
    if (item['type'] == 'fileChange') {
      output = objects(item['changes'])
          .map(
            (change) =>
                '${change['path']}\n${change['diff'] ?? readable(change['kind'])}',
          )
          .join('\n\n');
    }
    final text = readable(output);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (item['status'] != null || item['exitCode'] != null)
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
            style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
          ),
        if (text.isNotEmpty)
          ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 360),
            child: SingleChildScrollView(
              child: SelectableText(
                text.length > 80000
                    ? '仅显示最后 80,000 字符\n${text.substring(text.length - 80000)}'
                    : text,
                style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
              ),
            ),
          ),
        for (final attachment in toolAttachments(
          item,
          w.selected?['cwd']?.toString(),
        ))
          AttachmentButton.resolved(w: w, attachment: attachment),
        for (final change in objects(item['changes']))
          if (change['path'] != null)
            AttachmentButton.resolved(
              w: w,
              attachment: fileSource(
                change['path'],
                item['cwd']?.toString() ?? w.selected?['cwd']?.toString(),
                rawPath: true,
              ),
            ),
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
