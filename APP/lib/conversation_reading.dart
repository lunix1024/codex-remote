part of 'conversation.dart';

typedef _ReadingPoint = ({
  double offset,
  ({Key key, double dy})? anchor,
  String? firstTurn,
  int turns,
});

/// 仅在当前工作台生命周期内记住最近阅读的位置。不同主机可能存在同名会话，
/// 不共享游标，也不把聊天正文、命令或渲染对象放进偏好存储。
final _positions = Expando<Map<(String?, String?), _ReadingPoint>>();

extension _ConversationReading on _ConversationState {
  Map<(String?, String?), _ReadingPoint> get _bookmarks =>
      _positions[widget.w] ??= {};

  void _rememberReading() {
    if (!mounted ||
        !scroll.hasClients ||
        _restoring != null ||
        scroll.position.isScrollingNotifier.value ||
        widget.w.turns.isEmpty ||
        widget.w.selected?['id'] != threadId ||
        widget.w.address != _host) {
      return;
    }
    final key = (_host, threadId);
    final cache = _bookmarks;
    cache.remove(key);
    if (follow || scroll.position.extentAfter < 1) {
      _longReply.value = false;
      return;
    }
    // 每次停止滚动后才检查可见消息，不在拖动的每一帧遍历 Markdown 子树。
    final anchor = _visibleAnchor();
    cache[key] = (
      offset: scroll.offset,
      anchor: anchor,
      firstTurn: widget.w.turns.first['id']?.toString(),
      turns: widget.w.turns.length,
    );
    if (cache.length > 64) cache.remove(cache.keys.first);
    _longReply.value = _visibleReply() != null;
  }

  /// 首屏只含最近几轮。原先翻过页时，从最新游标按需补齐，再用消息相对视口
  /// 的位置消除顶部布局差异。用户拖动、改选会话或主动回到底部均会取消恢复。
  Future<void> _resumeReading(_ReadingPoint point) async {
    final w = widget.w;
    final generation = _threadGeneration;
    bool valid() =>
        mounted &&
        generation == _threadGeneration &&
        identical(_restoring, point) &&
        scroll.hasClients &&
        w.address == _host &&
        w.selected?['id'] == threadId &&
        !follow;
    if (!valid()) return;
    // 已删除的历史不能导致无限翻页，最多按上次加载量补齐，额外允许一页新消息。
    final cursors = <String>{};
    while (point.firstTurn != null &&
        w.turnCursor != null &&
        !w.turns.any((t) => t['id'] == point.firstTurn) &&
        w.turns.length < point.turns + 10 &&
        cursors.add(w.turnCursor!)) {
      await w.older();
      if (!valid()) return;
      await WidgetsBinding.instance.endOfFrame;
      if (!valid()) return;
    }
    final position = scroll.position;
    // 短追问后跟着超长回复时，ListView 的首帧只用短消息估算总高度。
    // 先移到已知范围，等待下一帧布局更新上限。到达目标或上限不再增长即停止，
    // 避免历史被删除、分组收起时无限等待一个已经不存在的位置。
    for (var step = 0; step < 12; step++) {
      final limit = position.maxScrollExtent;
      position.jumpTo(point.offset.clamp(0, limit));
      await WidgetsBinding.instance.endOfFrame;
      if (!valid() || scroll.position != position) return;
      if (point.offset <= limit || position.maxScrollExtent <= limit + .5) {
        break;
      }
    }
    _restoring = null;
    if (point.anchor case final anchor?) {
      _restoreAnchor(anchor, generation, position);
    }
    _scheduleReadCheck();
  }

  void _jumpLatest() {
    _followReply();
    if (MediaQuery.disableAnimationsOf(context)) {
      scroll.jumpTo(scroll.position.maxScrollExtent);
    } else {
      scroll.animateTo(
        scroll.position.maxScrollExtent,
        duration: RemoteTheme.motion(context, RemoteTheme.structural),
        curve: Curves.easeOutCubic,
      );
    }
  }

  /// 只展示当前占据视口最多的长回复，短消息、用户气泡和工具记录不需要目录。
  Element? _visibleReply() {
    final viewport = _timelineKey.currentContext?.findRenderObject();
    if (viewport is! RenderBox || !viewport.attached || !viewport.hasSize) {
      return null;
    }
    Element? reply;
    var best = 0.0;
    void visit(Element element) {
      final child = element.widget;
      if (child is Message) {
        if (child.item['type'] != 'agentMessage' || child.progress) return;
        final box = element.findRenderObject();
        if (box is! RenderBox ||
            !box.attached ||
            !box.hasSize ||
            box.size.height < viewport.size.height * 1.5) {
          return;
        }
        final y = box.localToGlobal(Offset.zero, ancestor: viewport).dy;
        final overlap =
            math.min(y + box.size.height, viewport.size.height) -
            math.max(y, 0.0);
        if (overlap > best) {
          reply = element;
          best = overlap;
        }
        return;
      }
      if (child is! TurnProcessPanel && child is! ToolGroup) {
        element.visitChildElements(visit);
      }
    }

    _timelineKey.currentContext?.visitChildElements(visit);
    return reply;
  }

  Future<void> _openOutline() async {
    final reply = _visibleReply();
    if (reply == null) return;
    final entries = <({String title, int level, Element target})>[
      (title: '回复开头', level: 1, target: reply),
    ];
    void visit(Element element) {
      if (element.widget case Padding(padding: HeadingInset inset)) {
        entries.add((title: inset.title, level: inset.level, target: element));
        return;
      }
      element.visitChildElements(visit);
    }

    reply.visitChildElements(visit);
    final generation = _threadGeneration;
    final target = entries.length == 1
        ? reply
        : await showRemoteSheet<Element>(
            context: context,
            builder: (context) => SafeArea(
              top: false,
              child: ListView(
                shrinkWrap: true,
                padding: const EdgeInsets.symmetric(vertical: 12),
                children: [
                  for (final entry in entries)
                    ListTile(
                      contentPadding: EdgeInsets.symmetric(
                        horizontal: entry.level > 2 ? 36 : 20,
                      ),
                      title: Text(
                        entry.title,
                        style: entry.level > 2
                            ? Theme.of(context).textTheme.bodyMedium
                            : null,
                      ),
                      onTap: () => Navigator.pop(context, entry.target),
                    ),
                ],
              ),
            ),
          );
    if (!mounted ||
        generation != _threadGeneration ||
        target == null ||
        !target.mounted) {
      return;
    }
    _disclosureAnchor = null;
    follow = false;
    await Scrollable.ensureVisible(
      target,
      duration: RemoteTheme.motion(context, RemoteTheme.structural),
    );
  }

  /// 阅读操作独占输入区上方一行，表格最右列和正文最后一行都不会被浮钮遮住。
  Widget _readingBar(Workbench w) => ValueListenableBuilder<bool>(
    valueListenable: _showLatest,
    builder: (context, visible, _) {
      if (!visible) return const SizedBox.shrink();
      final unread = w.selected != null && w.unread(w.selected!);
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12),
        child: Row(
          children: [
            Expanded(
              child: Align(
                alignment: Alignment.centerLeft,
                child: ValueListenableBuilder<bool>(
                  valueListenable: _longReply,
                  builder: (context, available, _) => available
                      ? TextButton.icon(
                          onPressed: _openOutline,
                          icon: const Icon(
                            Icons.format_list_bulleted_rounded,
                            size: 17,
                          ),
                          label: const Text(
                            '回复目录',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          style: TextButton.styleFrom(
                            foregroundColor: Theme.of(context)
                                .colorScheme
                                .onSurfaceVariant,
                          ),
                        )
                      : const SizedBox.shrink(),
                ),
              ),
            ),
            Flexible(
              child: Align(
                alignment: Alignment.centerRight,
                child: Tooltip(
                  message: '回到最新消息',
                  child: TextButton.icon(
                    onPressed: _jumpLatest,
                    icon: const Icon(Icons.arrow_downward_rounded, size: 17),
                    label: Text(
                      unread ? '有新消息' : '最新消息',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      );
    },
  );
}
