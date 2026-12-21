import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../dot_session.dart';
import 'components/composer_send_button.dart';
import 'theme/remote_theme.dart';

/// 复用工作台左右分栏，Dot 不生成虚拟线程 ID。视口销毁时销毁读屏订阅，
/// 刷新只替换本页内容，永远不能把 Dot 文本送入普通会话的命令或审批组件。
class DotConversation extends StatefulWidget {
  const DotConversation({
    super.key,
    required this.session,
    required this.host,
    required this.foreground,
    required this.wide,
    required this.onBack,
  });
  final DotSession session;
  final String host;
  final bool foreground, wide;
  final VoidCallback onBack;

  @override
  State<DotConversation> createState() => _DotConversationState();
}

class _DotConversationState extends State<DotConversation>
    with WidgetsBindingObserver {
  final _scroll = ScrollController(keepScrollOffset: false);
  bool _current = false;
  bool _focused =
      WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    // 外层使用会话实例作为 ObjectKey，切换主机或重新打开时不会复用阅读位置。
    widget.session.addListener(_changed);
  }

  void _syncVisibility() {
    widget.session.setVisible(widget.foreground && _current && _focused);
    // 刚进入页面时缓存可能已同步交给视口，不会再发一次通知。首次布局也要
    // 定位到末条，不能等远端 loading 到达才开始滚动。
    if (!_scroll.hasClients && widget.session.showingCached) _followLatest();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // 宽屏左栏也能打开主机管理等独立路由。详情被遮挡期间停止接收及续期。
    _current = ModalRoute.isCurrentOf(context) ?? true;
    _syncVisibility();
  }

  @override
  void didUpdateWidget(DotConversation oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.foreground != widget.foreground) _syncVisibility();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // inactive 比 paused 更早发生，桌面窗口失焦也必须回收，不能只看手机后台状态。
    final focused = state == AppLifecycleState.resumed;
    if (focused == _focused) return;
    setState(() {
      _focused = focused;
      _syncVisibility();
    });
  }

  void _changed() {
    if (!mounted) return;
    setState(() {});
    _followLatest();
  }

  @override
  void didChangeMetrics() => _followLatest();

  void _followLatest() {
    // 键盘弹出和多行草稿都会缩小消息区。布局前记录用户是否在末尾，布局后
    // 才能定位到新的末尾。用户向上阅读时保持原位置，不打断核对历史记录。
    if (widget.session.messages == null ||
        (_scroll.hasClients && _scroll.position.extentAfter >= 40)) {
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _scroll.hasClients) {
        _scroll.jumpTo(_scroll.position.maxScrollExtent);
      }
    });
  }

  @override
  void dispose() {
    widget.session.removeListener(_changed);
    widget.session.setVisible(false);
    WidgetsBinding.instance.removeObserver(this);
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      SafeArea(bottom: false, child: LayoutBuilder(builder: _body));

  Widget _body(BuildContext context, BoxConstraints constraints) {
    final scheme = Theme.of(context).colorScheme;
    final session = widget.session;
    final messages = session.messages;
    final error = session.error;
    final compact = constraints.maxHeight < 280;
    final unknown = session.sendState == DotSendState.unknown;
    final sending = session.sendState == DotSendState.sending;
    return Column(
      children: [
        Row(
          children: [
            // Windows 的紧凑图标按钮只有 40 高，缓存提示需要 48。
            // 矮窗口始终保留相同的最小标题高度，避免刷新前后正文上下跳动。
            if (compact) const SizedBox(height: kMinInteractiveDimension),
            IconButton(
              tooltip: widget.wide ? '关闭 Dot 对话' : '返回会话列表',
              icon: Icon(widget.wide ? Icons.close : Icons.arrow_back_rounded),
              onPressed: widget.onBack,
            ),
            Expanded(
              child: compact
                  ? Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Flexible(
                          child: Text(
                            'Dot · ${widget.host}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        // 极短横屏直接利用单行标题的空间，避免刷新时增减一行，
                        // 把正在阅读的正文推到视口外，或挤掉键盘上方的操作按钮。
                        if (session.showingCached)
                          Flexible(
                            flex: 2,
                            child: SizedBox(
                              height: kMinInteractiveDimension,
                              child: FittedBox(
                                fit: BoxFit.scaleDown,
                                child: _DotStatus(session: session),
                              ),
                            ),
                          ),
                      ],
                    )
                  : Padding(
                      padding: const EdgeInsets.symmetric(vertical: 9),
                      child: Column(
                        children: [
                          Text(
                            'Dot',
                            style: TextStyle(
                              fontSize: 18,
                              fontWeight: RemoteTheme.emphasis,
                            ),
                          ),
                          Row(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              Flexible(
                                child: Text(
                                  widget.host,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    color: scheme.onSurfaceVariant,
                                    fontSize: 13,
                                  ),
                                ),
                              ),
                              if (!session.syncing &&
                                  !session.canSend &&
                                  messages != null)
                                Text(
                                  ' · 只读',
                                  style: TextStyle(
                                    color: scheme.onSurfaceVariant,
                                    fontSize: 13,
                                  ),
                                ),
                            ],
                          ),
                        ],
                      ),
                    ),
            ),
            IconButton(
              tooltip: '刷新 Dot 对话',
              onPressed:
                  sending ||
                      session.syncing ||
                      (messages == null && error == null)
                  ? null
                  : session.refresh,
              icon: const Icon(Icons.refresh_rounded),
            ),
          ],
        ),
        const Divider(height: 1),
        // 缓存提示固定在消息区上方，不覆盖文字。首帧到达后在同一位置换回可见
        // 范围说明，用户向上阅读时消息列表的起点和滚动偏移都保持不变。
        if (messages != null && messages.isNotEmpty && !compact)
          _DotStatus(session: session),
        Expanded(
          child: Align(
            alignment: messages == null || messages.isEmpty
                ? Alignment.center
                : Alignment.topCenter,
            child: ConstrainedBox(
              constraints: const BoxConstraints(
                maxWidth: RemoteTheme.readingWidth,
              ),
              child: session.syncing && !session.showingCached
                  ? _DotLoading(connected: session.hasLease)
                  : messages == null || messages.isEmpty
                  ? SingleChildScrollView(
                      padding: const EdgeInsets.all(20),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            error ?? (messages == null ? '' : '暂无可见消息'),
                            textAlign: TextAlign.center,
                          ),
                          if (error != null)
                            TextButton(
                              onPressed: session.refresh,
                              child: const Text('重试'),
                            ),
                        ],
                      ),
                    )
                  : SelectionArea(
                      // 主机只返回当前终端可见的一屏。一次布局这段有限内容，避免
                      // 懒加载按前几条估算总高度，首次定位停在实际末尾上方。
                      child: SingleChildScrollView(
                        controller: _scroll,
                        keyboardDismissBehavior:
                            ScrollViewKeyboardDismissBehavior.onDrag,
                        padding: const EdgeInsets.fromLTRB(20, 8, 20, 8),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            for (final message in messages)
                              _message(message, scheme),
                          ],
                        ),
                      ),
                    ),
            ),
          ),
        ),
        if (unknown || (session.canSend && !session.syncing))
          ConstrainedBox(
            constraints: BoxConstraints(
              maxWidth: RemoteTheme.readingWidth,
              maxHeight: (constraints.maxHeight - (compact ? 50 : 120)).clamp(
                0,
                240,
              ),
            ),
            // 横屏软键盘、大字号和校验提示同时出现时，确保按钮留在可见范围内。
            child: SingleChildScrollView(
              reverse: true,
              primary: false,
              padding: EdgeInsets.symmetric(
                horizontal: 14,
                vertical: compact ? 2 : 10,
              ),
              child: unknown
                  ? Row(
                      children: [
                        Expanded(
                          child: Text(
                            '发送结果不确定，请先核对聊天记录，避免重复发送。',
                            style: TextStyle(
                              color: RemoteTheme.warning(context),
                            ),
                          ),
                        ),
                        TextButton(
                          onPressed: session.canAcknowledgeUnknown
                              ? session.acknowledgeUnknown
                              : null,
                          child: const Text('已核对'),
                        ),
                      ],
                    )
                  : _DotComposer(
                      key: ValueKey(session.connectionGeneration),
                      session: session,
                      compact: compact,
                      onEditing: _followLatest,
                    ),
            ),
          ),
      ],
    );
  }

  Widget _message(DotMessage message, ColorScheme scheme) {
    final body = Text(
      message.text,
      style: const TextStyle(fontSize: 16, height: 1.65),
    );
    return Padding(
      padding: const EdgeInsets.only(bottom: 22),
      child: message.mine
          ? Align(
              alignment: Alignment.centerRight,
              child: LayoutBuilder(
                builder: (context, bounds) => Container(
                  constraints: BoxConstraints(maxWidth: bounds.maxWidth * .86),
                  decoration: BoxDecoration(
                    color: scheme.secondaryContainer,
                    borderRadius: const BorderRadius.only(
                      topLeft: Radius.circular(18),
                      topRight: Radius.circular(18),
                      bottomLeft: Radius.circular(18),
                      bottomRight: Radius.circular(5),
                    ),
                  ),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 15,
                    vertical: 11,
                  ),
                  child: body,
                ),
              ),
            )
          : Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(
                      Icons.chat_bubble_outline_rounded,
                      color: scheme.primary,
                      size: 20,
                    ),
                    const SizedBox(width: 8),
                    Flexible(
                      child: Text(
                        message.speaker.isEmpty || message.speaker == 'dot'
                            ? 'Dot'
                            : message.speaker,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 17,
                          fontWeight: RemoteTheme.emphasis,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Text(
                      message.time,
                      style: TextStyle(
                        color: scheme.onSurfaceVariant,
                        fontSize: 13,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                body,
              ],
            ),
    );
  }
}

/// 第一次打开没有旧内容时才使用居中提示。租约到达后更换文案，不预估等待时长，
/// 也不在屏幕上暴露终端、授权或后台进程细节。
class _DotLoading extends StatelessWidget {
  const _DotLoading({required this.connected});
  final bool connected;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return SingleChildScrollView(
      padding: const EdgeInsets.all(20),
      child: Semantics(
        liveRegion: true,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              decoration: BoxDecoration(
                color: colors.secondaryContainer,
                borderRadius: const BorderRadius.only(
                  topLeft: Radius.circular(21),
                  topRight: Radius.circular(21),
                  bottomLeft: Radius.circular(6),
                  bottomRight: Radius.circular(21),
                ),
              ),
              padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 22),
              child: const _TypingDots(),
            ),
            const SizedBox(height: 20),
            Text(
              connected ? '正在同步 Dot 消息' : '正在连接主机',
              textAlign: TextAlign.center,
              style: TextStyle(fontWeight: RemoteTheme.emphasis, fontSize: 17),
            ),
            const SizedBox(height: 6),
            Text(
              '稍等片刻，消息会自动显示',
              textAlign: TextAlign.center,
              style: TextStyle(color: colors.onSurfaceVariant, fontSize: 14),
            ),
          ],
        ),
      ),
    );
  }
}

class _DotStatus extends StatelessWidget {
  const _DotStatus({required this.session});
  final DotSession session;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final cached = session.showingCached;
    return Semantics(
      liveRegion: cached,
      child: Container(
        margin: const EdgeInsets.symmetric(vertical: 8, horizontal: 12),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        decoration: BoxDecoration(
          color: cached ? colors.secondaryContainer : null,
          borderRadius: BorderRadius.circular(20),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (cached) ...[
              const _TypingDots(small: true),
              const SizedBox(width: 8),
            ],
            Flexible(
              child: Text(
                !cached
                    ? '仅显示最近可见的内容'
                    : session.hasLease
                    ? '上次对话 · 正在同步'
                    : '上次对话 · 正在连接',
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 13,
                  height: 1.4,
                  fontWeight: cached ? RemoteTheme.emphasis : FontWeight.normal,
                  color: cached
                      ? colors.onSecondaryContainer
                      : colors.onSurfaceVariant,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 大小两种状态共用一个三点节奏。动画只重绘圆点，不反复布局聊天内容，也不逐帧
/// 打断读屏。系统要求减弱动态效果时完全停钟，保留静态圆点和可读的状态文字。
class _TypingDots extends StatefulWidget {
  const _TypingDots({this.small = false});
  final bool small;

  @override
  State<_TypingDots> createState() => _TypingDotsState();
}

class _TypingDotsState extends State<_TypingDots>
    with SingleTickerProviderStateMixin {
  late final _clock = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1350),
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.disableAnimationsOf(context)) {
      _clock.reset();
    } else if (!_clock.isAnimating) {
      _clock.repeat();
    }
  }

  @override
  void dispose() {
    _clock.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final color = Theme.of(context).colorScheme.primary;
    final size = widget.small ? 5.0 : 8.0;
    return RepaintBoundary(
      child: AnimatedBuilder(
        animation: _clock,
        builder: (_, _) => Row(
          mainAxisSize: MainAxisSize.min,
          children: List.generate(3, (index) {
            // 错开三个半波，最后留出一小段静止时间，让提示呈现自然的输入节奏。
            final phase = ((_clock.value - index * .15) / .4).clamp(0.0, 1.0);
            final lift = math.sin(phase * math.pi);
            return Transform.translate(
              offset: Offset(0, -size * .55 * lift),
              child: Container(
                width: size,
                height: size,
                margin: EdgeInsets.symmetric(horizontal: size / 3),
                decoration: BoxDecoration(
                  color: color.withValues(alpha: .58 + .42 * lift),
                  shape: BoxShape.circle,
                ),
              ),
            );
          }),
        ),
      ),
    );
  }
}

/// 草稿只在当前可见租约的输入控件中，不走普通会话的持久化、附件和命令处理。
/// 失焦、切换账号、断开或刷新时整个控件销毁，重新连接只能从空白输入开始。
class _DotComposer extends StatefulWidget {
  const _DotComposer({
    super.key,
    required this.session,
    required this.compact,
    required this.onEditing,
  });
  final DotSession session;
  final bool compact;
  final VoidCallback onEditing;

  @override
  State<_DotComposer> createState() => _DotComposerState();
}

class _DotComposerState extends State<_DotComposer> {
  final _input = TextEditingController();
  late final int _generation;
  bool _showRejection = false;

  @override
  void initState() {
    super.initState();
    _generation = widget.session.connectionGeneration;
  }

  @override
  void dispose() {
    _input.dispose();
    super.dispose();
  }

  Future<void> _send() async {
    final session = widget.session;
    // 刷新后、下一次布局前，旧控件可能还有一次排队的点击，不能借用新租约提交。
    if (_generation != session.connectionGeneration || !session.readyToSend) {
      return;
    }
    final draft = _input.text;
    await session.send(draft);
    // 旧 POST 迟到时，既不能清掉新连接正在输入的内容，也不能把旧文字写回来。
    if (!mounted || _generation != session.connectionGeneration) return;
    setState(() {
      _showRejection = session.sendState == DotSendState.rejected;
      if (!_showRejection && _input.text == draft) _input.clear();
    });
  }

  @override
  Widget build(BuildContext context) {
    final session = widget.session;
    final validation = DotSession.validate(_input.text);
    final warning = _showRejection
        ? '未发送。${session.rejection ?? ''}'
        : _input.text.trim().isEmpty
        ? null
        : validation;
    return TextFieldTapRegion(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (warning != null)
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: Text(
                warning,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            ),
          Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Expanded(
                child: TextField(
                  controller: _input,
                  readOnly: !session.readyToSend,
                  minLines: 1,
                  maxLines: widget.compact ? 2 : 5,
                  keyboardType: TextInputType.multiline,
                  textInputAction: TextInputAction.newline,
                  enableIMEPersonalizedLearning: false,
                  onChanged: (_) {
                    setState(() => _showRejection = false);
                    widget.onEditing();
                  },
                  decoration: InputDecoration(
                    hintText: '给 Dot 发送消息…',
                    hintMaxLines: 1,
                    isDense: true,
                    contentPadding: EdgeInsets.symmetric(
                      horizontal: 15,
                      vertical: widget.compact ? 8 : 13,
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 6),
              ComposerSendButton(
                enabled: session.readyToSend && validation == null,
                appending: false,
                uploading: false,
                onSend: _send,
              ),
            ],
          ),
        ],
      ),
    );
  }
}
