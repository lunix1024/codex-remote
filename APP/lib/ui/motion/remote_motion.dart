import 'package:flutter/material.dart';
import 'package:flutter_animate/flutter_animate.dart';

/// 全 App 共用的动效节奏。业务请求不等待动画完成；减少动画时直接到最终状态。
abstract final class RemoteMotion {
  static const press = Duration(milliseconds: 90);
  static const quick = Duration(milliseconds: 160);
  static const content = Duration(milliseconds: 220);
  static const structural = Duration(milliseconds: 280);
  static const exit = Duration(milliseconds: 180);
  static const curve = Cubic(.16, 1, .3, 1);

  static Duration duration(BuildContext context, Duration value) =>
      MediaQuery.disableAnimationsOf(context) ? Duration.zero : value;

  static AnimationStyle style(BuildContext context) => AnimationStyle(
    duration: duration(context, structural),
    reverseDuration: duration(context, exit),
    curve: curve,
    reverseCurve: Curves.easeInCubic,
  );

  /// 使用按钮自身的状态，键盘、触摸和禁用反馈保持一致，不额外抢占手势。
  static Widget buttonFeedback(
    BuildContext context,
    Set<WidgetState> states,
    Widget? child,
  ) => AnimatedScale(
    scale:
        states.contains(WidgetState.pressed) &&
            !states.contains(WidgetState.disabled) &&
            !MediaQuery.disableAnimationsOf(context)
        ? .97
        : 1,
    duration: duration(context, press),
    curve: curve,
    child: child,
  );
}

/// 只重播视觉效果，不替换子树，避免切会话或刷新时重建输入框、滚动控制器。
/// identity 只传业务身份或状态批次，禁止使用流式文字、进度数值或 build 次数。
class RemoteEntrance extends StatefulWidget {
  const RemoteEntrance({
    super.key,
    required this.child,
    this.identity,
    this.enabled = true,
    this.offset = 8,
    this.onComplete,
  });
  final Widget child;
  final Object? identity;
  final bool enabled;
  final double offset;
  final VoidCallback? onComplete;

  /// 未读判断需等视口入场完成，不能把透明或仍在位移的消息提前当作已读。
  static bool settledOf(BuildContext context) {
    var settled = true;
    bool check(Element element) {
      if (element is StatefulElement && element.state is _RemoteEntranceState) {
        settled =
            settled &&
            (element.state as _RemoteEntranceState)._controller.isCompleted;
      }
      return settled;
    }

    context.visitAncestorElements(check);
    void visit(Element element) {
      if (check(element)) element.visitChildElements(visit);
    }

    context.visitChildElements(visit);
    return settled;
  }

  @override
  State<RemoteEntrance> createState() => _RemoteEntranceState();
}

class _RemoteEntranceState extends State<RemoteEntrance>
    with SingleTickerProviderStateMixin {
  late final _controller =
      AnimationController(vsync: this, duration: RemoteMotion.content, value: 1)
        ..addStatusListener((status) {
          if (status == AnimationStatus.completed) {
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (mounted) widget.onComplete?.call();
            });
          }
        });
  bool _initialized = false;

  void _play() {
    if (!widget.enabled || MediaQuery.disableAnimationsOf(context)) {
      _controller.value = 1;
    } else {
      _controller.forward(from: 0);
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_initialized) {
      _initialized = true;
      _play();
    } else if (MediaQuery.disableAnimationsOf(context)) {
      _controller.value = 1;
    }
  }

  @override
  void didUpdateWidget(RemoteEntrance oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.identity != oldWidget.identity ||
        (widget.enabled && !oldWidget.enabled)) {
      _play();
    }
    if (!widget.enabled) _controller.value = 1;
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Animate(
    controller: _controller,
    autoPlay: false,
    effects: [
      const FadeEffect(
        duration: RemoteMotion.content,
        curve: RemoteMotion.curve,
      ),
      MoveEffect(
        begin: Offset(0, widget.offset),
        end: Offset.zero,
        duration: RemoteMotion.content,
        curve: RemoteMotion.curve,
      ),
    ],
    child: widget.child,
  );
}

/// 仅用于图标、标签和短反馈。退出副本立即排除触摸、焦点和读屏，防止重复操作。
/// 表单和 Conversation 等持有业务状态的子树应使用 RemoteEntrance，不能放进替换器。
class RemoteSwap extends StatelessWidget {
  const RemoteSwap({
    super.key,
    required this.child,
    this.alignment = Alignment.center,
  });
  final Widget child;
  final Alignment alignment;

  @override
  Widget build(BuildContext context) => AnimatedSwitcher(
    duration: RemoteMotion.duration(context, RemoteMotion.quick),
    reverseDuration: RemoteMotion.duration(context, RemoteMotion.quick),
    switchInCurve: RemoteMotion.curve,
    switchOutCurve: Curves.easeIn,
    layoutBuilder: (current, previous) => Stack(
      alignment: alignment,
      children: [
        for (final old in previous)
          IgnorePointer(
            child: ExcludeFocus(child: ExcludeSemantics(child: old)),
          ),
        ?current,
      ],
    ),
    child: child,
  );
}

/// 保持一个可反向的控制器，连续开合从当前进度衔接，不排队播放。
/// 收起期间冻结最后一份展示内容并立即移除交互；结束后卸载，避免隐藏控件继续工作。
class RemoteVisibility extends StatefulWidget {
  const RemoteVisibility({
    super.key,
    required this.visible,
    required this.child,
    this.axis = Axis.vertical,
    this.animateOnMount = false,
    this.onHidden,
  });
  final bool visible;
  final Widget child;
  final Axis axis;
  final bool animateOnMount;
  final VoidCallback? onHidden;

  @override
  State<RemoteVisibility> createState() => _RemoteVisibilityState();
}

class _RemoteVisibilityState extends State<RemoteVisibility>
    with SingleTickerProviderStateMixin {
  late final _controller =
      AnimationController(
        vsync: this,
        duration: RemoteMotion.content,
        reverseDuration: RemoteMotion.exit,
        value: widget.visible && !widget.animateOnMount ? 1 : 0,
      )..addStatusListener((status) {
        if (status == AnimationStatus.dismissed && !widget.visible) {
          setState(() => _content = null);
          // 减少动画时也可能在父级构建中同步结束，推迟清理，不能在此重建父列表。
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted && !widget.visible) widget.onHidden?.call();
          });
        }
      });
  late final _animation = CurvedAnimation(
    parent: _controller,
    curve: RemoteMotion.curve,
  );
  Widget? _content;

  void _sync() {
    final target = widget.visible ? 1.0 : 0.0;
    if (MediaQuery.disableAnimationsOf(context)) {
      _controller.value = target;
    } else if (widget.visible) {
      _controller.forward();
    } else {
      _controller.reverse();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (widget.visible) _content = widget.child;
    _sync();
  }

  @override
  void didUpdateWidget(RemoteVisibility oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.visible) _content = widget.child;
    if (widget.visible != oldWidget.visible) _sync();
  }

  @override
  void dispose() {
    _animation.dispose();
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => SizeTransition(
    sizeFactor: _animation,
    axis: widget.axis,
    alignment: widget.axis == Axis.vertical
        ? Alignment.topCenter
        : Alignment.centerLeft,
    child: FadeTransition(
      opacity: _animation,
      child: IgnorePointer(
        ignoring: !widget.visible,
        child: ExcludeFocus(
          excluding: !widget.visible,
          child: ExcludeSemantics(
            excluding: !widget.visible,
            child: _content ?? const SizedBox.shrink(),
          ),
        ),
      ),
    ),
  );
}

/// Navigator 内的弹层也共享无障碍节奏；后台统一静音 ticker，前台恢复原状态。
class RemoteMotionHost extends StatefulWidget {
  const RemoteMotionHost({super.key, required this.child});
  final Widget child;
  @override
  State<RemoteMotionHost> createState() => _RemoteMotionHostState();
}

class _RemoteMotionHostState extends State<RemoteMotionHost>
    with WidgetsBindingObserver {
  bool _active = true;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final active =
        state == AppLifecycleState.resumed ||
        state == AppLifecycleState.inactive;
    if (_active != active) setState(() => _active = active);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return TickerMode(
      enabled: _active,
      child: Theme(
        data: theme.copyWith(
          expansionTileTheme: theme.expansionTileTheme.copyWith(
            expansionAnimationStyle: RemoteMotion.style(context),
          ),
        ),
        child: widget.child,
      ),
    );
  }
}

/// 小型操作列表的增删动画。每项必须有稳定 key；只用于附件、主机和审批等有限集合，
/// 不用于长消息列表，避免影响惰性布局和历史分页的阅读锚点。
class RemoteItemGroup extends StatefulWidget {
  const RemoteItemGroup({
    super.key,
    required this.children,
    this.axis = Axis.vertical,
  });
  final List<Widget> children;
  final Axis axis;

  @override
  State<RemoteItemGroup> createState() => _RemoteItemGroupState();
}

class _RemoteItemGroupState extends State<RemoteItemGroup> {
  late List<Widget> _items = List.of(widget.children);
  Set<Key?> _added = {};

  @override
  void didUpdateWidget(RemoteItemGroup oldWidget) {
    super.didUpdateWidget(oldWidget);
    final oldKeys = _items.map((item) => item.key).toSet();
    final live = widget.children.map((item) => item.key).toSet();
    assert(live.length == widget.children.length && !live.contains(null));
    _added = live.difference(oldKeys);
    final next = List<Widget>.of(widget.children);
    // 暂留退出项的原位置，缩小其占位时相邻项目自然补位，不复制可操作入口。
    for (var index = 0; index < _items.length; index++) {
      final item = _items[index];
      if (!live.contains(item.key)) {
        next.insert(index.clamp(0, next.length), item);
      }
    }
    _items = next;
  }

  @override
  Widget build(BuildContext context) {
    final live = widget.children.map((item) => item.key).toSet();
    return Flex(
      direction: widget.axis,
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: widget.axis == Axis.vertical
          ? CrossAxisAlignment.stretch
          : CrossAxisAlignment.center,
      children: [
        for (final item in _items)
          RemoteVisibility(
            key: item.key,
            visible: live.contains(item.key),
            animateOnMount: _added.contains(item.key),
            axis: widget.axis,
            onHidden: () {
              if (mounted &&
                  !widget.children.any((child) => child.key == item.key)) {
                setState(
                  () => _items.removeWhere((child) => child.key == item.key),
                );
              }
            },
            child: item,
          ),
      ],
    );
  }
}
