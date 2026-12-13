import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../motion/remote_motion.dart';
import '../theme/remote_theme.dart';

/// 展示与协议值分离，搜索可匹配名称、路径和模型编号，不改写提交给主机的值。
class SelectionOption {
  const SelectionOption(
    this.value,
    this.label, {
    this.description,
    this.searchText = '',
  });
  final String value, label, searchText;
  final String? description;
}

/// 供首页筛选、新建会话的图文行等自定义入口使用，复用统一的搜索与长列表。
/// 返回 null 表示用户取消，空字符串可能是合法的「全部项目」或「无项目」选项。
Future<String?> showSelectionSheet(
  BuildContext context, {
  required String title,
  required List<SelectionOption> options,
  required String selected,
}) => showRemoteSheet<String>(
  context: context,
  builder: (context) => _SelectionPage(
    title: title,
    options: options,
    selected: selected,
    onBack: () => Navigator.pop(context),
    onSelected: (value) => Navigator.pop(context, value),
  ),
);

/// 主机、项目与偏好共用的摘要行。整行都可点击，图标和箭头不抢占独立焦点。
/// 允许内容自然换行，让窄屏或放大文字时仍能核对完整目录与主机地址。
class SelectionSummary extends StatelessWidget {
  const SelectionSummary({
    super.key,
    required this.icon,
    required this.title,
    required this.onTap,
    this.subtitle = '',
    this.iconColor,
    this.iconBackground,
    this.trailing,
  });

  final IconData icon;
  final String title, subtitle;
  final VoidCallback? onTap;
  final Color? iconColor, iconBackground;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Semantics(
      button: true,
      enabled: onTap != null,
      child: InkWell(
        onTap: onTap,
        child: Container(
          constraints: const BoxConstraints(minHeight: 62),
          padding: const EdgeInsets.symmetric(horizontal: 3, vertical: 14),
          decoration: BoxDecoration(
            border: Border(
              bottom: BorderSide(color: colors.outlineVariant, width: .6),
            ),
          ),
          child: Row(
            children: [
              Container(
                width: 38,
                height: 38,
                decoration: BoxDecoration(
                  color: iconBackground ?? colors.surfaceContainerLow,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Icon(
                  icon,
                  size: 20,
                  color: iconColor ?? colors.onSurfaceVariant,
                ),
              ),
              const SizedBox(width: 13),
              Expanded(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: TextStyle(
                        color: colors.onSurface,
                        fontWeight: FontWeight.w600,
                        fontSize: 15.5,
                        height: 1.35,
                      ),
                    ),
                    if (subtitle.isNotEmpty) ...[
                      const SizedBox(height: 3),
                      Text(
                        subtitle,
                        style: TextStyle(
                          color: colors.onSurfaceVariant,
                          fontSize: 13,
                          height: 1.35,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(width: 10),
              trailing ??
                  Icon(
                    Icons.chevron_right_rounded,
                    size: 19,
                    color: colors.onSurfaceVariant,
                  ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 设置面板内部的一层选择页。保留表单子树和滚动位置，系统返回先回到表单，
/// 不再叠第二个底部面板，也不会把取消选择误认为取消整个设置或提交。
class SelectionHost extends StatefulWidget {
  const SelectionHost({super.key, required this.child});
  final Widget child;

  /// 目录选择需要异步下钻，复用搜索列表的返回栈和表单保活机制。
  static Future<String?> openPage(
    BuildContext context,
    Widget Function(ValueChanged<String?> close) builder,
  ) =>
      context.findAncestorStateOfType<_SelectionHostState>()!.openPage(builder);
  @override
  State<SelectionHost> createState() => _SelectionHostState();
}

class _SelectionHostState extends State<SelectionHost> {
  Widget? _page;
  Completer<String?>? _result;
  LocalHistoryEntry? _entry;
  int _revision = 0;
  bool _disposing = false;
  final _bodyKey = GlobalKey();

  Future<String?> open(
    String title,
    List<SelectionOption> options,
    String selected,
  ) => openPage(
    (close) => _SelectionPage(
      title: title,
      options: options,
      selected: selected,
      onBack: () => close(null),
      onSelected: close,
    ),
  );

  Future<String?> openPage(
    Widget Function(ValueChanged<String?> close) builder,
  ) {
    if (_result != null) return _result!.future;
    FocusManager.instance.primaryFocus?.unfocus();
    final result = _result = Completer<String?>();
    void close([String? value]) {
      if (!result.isCompleted) result.complete(value);
      _entry?.remove();
    }

    _entry = LocalHistoryEntry(
      onRemove: () {
        _entry = null;
        if (!result.isCompleted) result.complete(null);
        _result = null;
        if (mounted && !_disposing) {
          setState(() {
            _page = null;
            _revision++;
          });
        }
      },
    );
    ModalRoute.of(context)!.addLocalHistoryEntry(_entry!);
    setState(() => _page = builder(close));
    return result.future;
  }

  @override
  void dispose() {
    _disposing = true;
    // 整个面板被拖走或上层路由移除时，撤销还在等待的选择，不能回写失效表单。
    if (_result case final result? when !result.isCompleted) {
      result.complete(null);
    }
    _entry?.remove();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final body = Stack(
      key: _bodyKey,
      children: [
        ExcludeFocus(
          excluding: _page != null,
          child: Offstage(
            offstage: _page != null,
            child: TickerMode(
              enabled: _page == null,
              child: RemoteEntrance(
                identity: _revision,
                offset: 0,
                enabled: _revision > 0,
                child: widget.child,
              ),
            ),
          ),
        ),
        if (_page != null) RemoteEntrance(offset: 4, child: _page!),
      ],
    );
    // SDK 的零时长 AnimatedSize 会在布局中同步通知自身；减少动画时直接排版。
    // 用稳定 GlobalKey 迁移子树，运行时切换无障碍选项也不丢表单和搜索状态。
    if (MediaQuery.disableAnimationsOf(context)) return body;
    return AnimatedSize(
      duration: RemoteMotion.exit,
      alignment: Alignment.topCenter,
      curve: RemoteMotion.curve,
      child: body,
    );
  }
}

/// 项目、模型共用的设置行：标签独立于边框，当前值可换行，不靠重建 key 同步选择。
/// 手机在面板内换页；侧栏单独打开选择面板；宽屏使用原生锚定菜单与键盘行为。
class SelectionField extends StatefulWidget {
  const SelectionField({
    super.key,
    required this.label,
    required this.value,
    required this.options,
    required this.onChanged,
    this.enabled = true,
  });
  final String label, value;
  final List<SelectionOption> options;
  final ValueChanged<String> onChanged;
  final bool enabled;
  @override
  State<SelectionField> createState() => _SelectionFieldState();
}

class _SelectionFieldState extends State<SelectionField> {
  final _menu = MenuController();
  bool _opening = false;

  void _choose(String value) {
    if (mounted && widget.enabled && value != widget.value) {
      widget.onChanged(value);
    }
  }

  Future<void> _open() async {
    if (_opening || !widget.enabled) return;
    _opening = true;
    try {
      final host = context.findAncestorStateOfType<_SelectionHostState>();
      final result = host != null
          ? await host.open(widget.label, widget.options, widget.value)
          : await showSelectionSheet(
              context,
              title: widget.label,
              options: widget.options,
              selected: widget.value,
            );
      if (mounted && result != null) _choose(result);
    } finally {
      _opening = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final selected = widget.options
        .where((option) => option.value == widget.value)
        .firstOrNull;
    final wide = MediaQuery.sizeOf(context).width >= 840;
    return MenuAnchor(
      controller: _menu,
      consumeOutsideTap: true,
      style: MenuStyle(
        padding: const WidgetStatePropertyAll(EdgeInsets.zero),
        elevation: const WidgetStatePropertyAll(3),
        backgroundColor: WidgetStatePropertyAll(theme.colorScheme.surface),
        shape: WidgetStatePropertyAll(
          RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        ),
      ),
      menuChildren: [
        SizedBox(
          width: 400,
          // MenuAnchor 会测量菜单固有尺寸，先限定高度，避免向惰性列表查询固有高度。
          height: math.max(
            0,
            math.min(
              560,
              MediaQuery.sizeOf(context).height -
                  MediaQuery.viewInsetsOf(context).bottom -
                  MediaQuery.paddingOf(context).vertical -
                  24,
            ),
          ),
          child: _SelectionPage(
            title: widget.label,
            options: widget.options,
            selected: widget.value,
            onBack: _menu.close,
            onSelected: (value) {
              _menu.close();
              _choose(value);
            },
          ),
        ),
      ],
      builder: (context, controller, _) => SelectionSection(
        label: widget.label,
        child: _OptionTile(
          label: selected?.label ?? widget.value,
          semanticLabel: '${widget.label}，${selected?.label ?? widget.value}',
          selected: false,
          enabled: widget.enabled,
          trailing: const Icon(Icons.expand_more_rounded),
          onTap: () => wide
              ? (controller.isOpen ? controller.close() : controller.open())
              : _open(),
        ),
      ),
    );
  }
}

/// 标题和控件的间距固定，底部留白由表单统一安排，避免控件标签挤进描边。
class SelectionSection extends StatelessWidget {
  const SelectionSection({super.key, required this.label, required this.child});
  final String label;
  final Widget child;
  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    mainAxisSize: MainAxisSize.min,
    children: [
      Text(label, style: Theme.of(context).textTheme.labelLarge),
      const SizedBox(height: 8),
      child,
    ],
  );
}

/// 权限等需要解释的少量选项使用卡片单选。颜色与勾选共同表达状态，
/// 保留原生 InkWell 的焦点、水波纹和键盘激活，读屏只读一次完整选项。
class SelectionCard extends StatelessWidget {
  const SelectionCard({
    super.key,
    required this.option,
    required this.selected,
    required this.onTap,
    this.enabled = true,
  });
  final SelectionOption option;
  final bool selected, enabled;
  final VoidCallback onTap;
  @override
  Widget build(BuildContext context) => _OptionTile(
    label: option.label,
    description: option.description,
    selected: selected,
    enabled: enabled,
    onTap: onTap,
  );
}

class _OptionTile extends StatelessWidget {
  const _OptionTile({
    required this.label,
    required this.selected,
    required this.enabled,
    required this.onTap,
    this.description,
    this.trailing,
    this.semanticLabel,
  });
  final String label;
  final String? description;
  final bool selected, enabled;
  final VoidCallback onTap;
  final Widget? trailing;
  final String? semanticLabel;
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context), scheme = theme.colorScheme;
    return Semantics(
      button: true,
      enabled: enabled,
      selected: trailing == null ? selected : null,
      inMutuallyExclusiveGroup: trailing == null,
      label: semanticLabel ?? [label, ?description].join('，'),
      onTap: enabled ? onTap : null,
      child: ExcludeSemantics(
        child: Material(
          color: selected
              ? scheme.secondaryContainer
              : scheme.surfaceContainerLow,
          animationDuration: RemoteMotion.duration(context, RemoteMotion.quick),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
            side: BorderSide(
              color: selected
                  ? scheme.primary.withValues(alpha: .4)
                  : scheme.outlineVariant.withValues(alpha: .45),
            ),
          ),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: enabled ? onTap : null,
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 56),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 14,
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            label,
                            style: theme.textTheme.bodyLarge?.copyWith(
                              color: enabled
                                  ? scheme.onSurface
                                  : scheme.onSurface.withValues(alpha: .38),
                              fontWeight: selected
                                  ? FontWeight.w600
                                  : FontWeight.w400,
                            ),
                          ),
                          if (description != null) ...[
                            const SizedBox(height: 4),
                            Text(
                              description!,
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: scheme.onSurfaceVariant,
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                    const SizedBox(width: 12),
                    trailing ??
                        Icon(
                          selected
                              ? Icons.check_circle_rounded
                              : Icons.radio_button_unchecked_rounded,
                          size: 22,
                          color: selected
                              ? scheme.primary
                              : scheme.onSurfaceVariant,
                        ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 选项一次呈现，不逐项错峰展开。搜索只过滤本地快照，长列表惰性构建，
/// 搜索框跟随列表滚动，短屏或键盘弹出时仍给选项保留可滚动空间。
class _SelectionPage extends StatefulWidget {
  const _SelectionPage({
    required this.title,
    required this.options,
    required this.selected,
    required this.onBack,
    required this.onSelected,
  });
  final String title, selected;
  final List<SelectionOption> options;
  final VoidCallback onBack;
  final ValueChanged<String> onSelected;
  @override
  State<_SelectionPage> createState() => _SelectionPageState();
}

class _SelectionPageState extends State<_SelectionPage> {
  final _search = TextEditingController();
  // 锚定菜单本身已有滚动控制器，选项列表独立持有，避免共享 PrimaryScrollController。
  final _scroll = ScrollController();
  String _query = '';
  @override
  void dispose() {
    _search.dispose();
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final options = widget.options
        .where(
          (option) =>
              '${option.label} ${option.description ?? ''} ${option.value} ${option.searchText}'
                  .toLowerCase()
                  .contains(_query),
        )
        .toList();
    return LayoutBuilder(
      builder: (context, constraints) => SizedBox(
        height: math.min(
          560,
          constraints.hasBoundedHeight
              ? constraints.maxHeight
              : MediaQuery.sizeOf(context).height * .7,
        ),
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(8, 0, 16, 8),
              child: Row(
                children: [
                  IconButton(
                    tooltip: '返回',
                    onPressed: widget.onBack,
                    icon: const Icon(Icons.arrow_back_rounded),
                  ),
                  const SizedBox(width: 4),
                  Expanded(
                    child: Text(
                      '选择${widget.title}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.titleLarge,
                    ),
                  ),
                ],
              ),
            ),
            Expanded(
              child: CustomScrollView(
                controller: _scroll,
                primary: false,
                keyboardDismissBehavior:
                    ScrollViewKeyboardDismissBehavior.onDrag,
                slivers: [
                  SliverPadding(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                    sliver: SliverToBoxAdapter(
                      child: TextField(
                        controller: _search,
                        onChanged: (value) =>
                            setState(() => _query = value.trim().toLowerCase()),
                        textInputAction: TextInputAction.search,
                        decoration: InputDecoration(
                          hintText: '搜索${widget.title}',
                          prefixIcon: const Icon(Icons.search_rounded),
                          suffixIcon: _query.isEmpty
                              ? null
                              : IconButton(
                                  tooltip: '清除搜索',
                                  icon: const Icon(Icons.close_rounded),
                                  onPressed: () {
                                    _search.clear();
                                    setState(() => _query = '');
                                  },
                                ),
                        ),
                      ),
                    ),
                  ),
                  if (options.isEmpty)
                    const SliverToBoxAdapter(
                      child: Padding(
                        padding: EdgeInsets.all(24),
                        child: Text('没有匹配的选项，试试其他关键词。'),
                      ),
                    ),
                  SliverPadding(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
                    sliver: SliverList.builder(
                      itemCount: options.length,
                      itemBuilder: (context, index) {
                        final option = options[index];
                        return Padding(
                          key: ValueKey(option.value),
                          padding: const EdgeInsets.only(bottom: 8),
                          child: SelectionCard(
                            option: option,
                            selected: option.value == widget.selected,
                            onTap: () {
                              FocusManager.instance.primaryFocus?.unfocus();
                              widget.onSelected(option.value);
                            },
                          ),
                        );
                      },
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
