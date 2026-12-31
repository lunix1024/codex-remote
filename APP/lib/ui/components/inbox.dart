import 'package:flutter/material.dart';

import '../../api.dart';
import '../../host_management.dart';
import '../../projects.dart';
import '../../thread_activity.dart';
import '../../workbench.dart';
import '../theme/remote_theme.dart';
import 'thread_details_sheet.dart';
import 'thread_status_icon.dart';

/// 复用工作台的优先级。等待确认的执行轮只算一次待处理，断线前的旧状态不参与统计。
enum InboxFilter {
  all('全部'),
  pending('待处理'),
  active('执行中'),
  done('已完成');

  const InboxFilter(this.label);
  final String label;
  bool matches(ThreadPhase phase) => switch (this) {
    all => true,
    pending => switch (phase) {
      ThreadPhase.approval ||
      ThreadPhase.input ||
      ThreadPhase.attention ||
      ThreadPhase.uncertain => true,
      _ => false,
    },
    active => phase == ThreadPhase.running,
    done => phase == ThreadPhase.completed,
  };
}

class Inbox extends StatelessWidget {
  const Inbox({
    super.key,
    required this.w,
    required this.filter,
    required this.searching,
    required this.unassigned,
    required this.wide,
    required this.onProject,
    required this.onSearch,
    required this.onBack,
    required this.onFilters,
    required this.onFilter,
    required this.onOpen,
  });
  final Workbench w;
  final InboxFilter filter;
  final bool searching, unassigned, wide;
  final VoidCallback onProject, onSearch, onBack, onFilters;
  final ValueChanged<InboxFilter> onFilter;
  final ValueChanged<String> onOpen;

  @override
  Widget build(BuildContext context) {
    final c = Theme.of(context).colorScheme;
    final project = w.projects.where((p) => p['id'] == w.projectId).firstOrNull;
    final title = unassigned
        ? '无项目'
        : project == null
        ? '全部项目'
        : projectName(project);
    final rows = <({Json thread, ThreadIndicator status})>[];
    var pending = 0;
    for (final thread in w.threads) {
      // 明确的未知项目 ID 不等于无项目，防止项目尚未同步时误归类。
      if (unassigned &&
          ((thread['projectId'] ?? '') != '' ||
              threadProject(thread, w.projects) != null)) {
        continue;
      }
      final status = w.indicatorFor(thread);
      if (InboxFilter.pending.matches(status.phase)) pending++;
      if (w.archived || filter.matches(status.phase)) {
        rows.add((thread: thread, status: status));
      }
    }
    final more = w.threadCursor != null;
    return LayoutBuilder(
      builder: (context, box) {
        final short = box.maxHeight < 420;
        final heading = searching
            ? _search()
            : w.archived
            ? _archiveHeader()
            : _Banner(
                w: w,
                title: title,
                onProject: onProject,
                onSearch: onSearch,
                compact: short,
              );
        return Column(
          children: [
            heading,
            if (!w.archived)
              _Filters(
                selected: filter,
                onFilter: onFilter,
                onFilters: onFilters,
                count: pending,
                partial: more,
              ),
            SizedBox(
              height: 2,
              child: w.loadingThreads
                  ? const LinearProgressIndicator(minHeight: 2)
                  : Divider(height: 1, thickness: .6, color: c.outlineVariant),
            ),
            Expanded(
              child: RefreshIndicator(
                onRefresh: w.loadThreads,
                child: ListView.builder(
                  // 返回对话前的列表复用阅读位置。不同查询与标签不能共享偏移。
                  key: PageStorageKey((
                    w.address,
                    w.projectId,
                    w.archived,
                    w.search,
                    unassigned,
                    filter,
                  )),
                  physics: const AlwaysScrollableScrollPhysics(),
                  padding: EdgeInsets.zero,
                  // 未翻页的短列表无需尾注和空白占位，加载更多和空结果仍有独立入口。
                  itemCount:
                      rows.length +
                      (rows.isEmpty || more || w.loadedMoreThreads ? 1 : 0),
                  itemBuilder: (context, i) {
                    if (i == rows.length) {
                      return Padding(
                        padding: const EdgeInsets.all(18),
                        child: Column(
                          children: [
                            if (rows.isEmpty && !w.loadingThreads)
                              Text(
                                more
                                    ? '当前页暂无匹配的会话'
                                    : w.search.isNotEmpty
                                    ? '没有匹配的会话'
                                    : w.archived
                                    ? '暂无归档会话'
                                    : filter == InboxFilter.pending
                                    ? '暂时没有待处理的会话'
                                    : filter == InboxFilter.all
                                    ? '暂无会话，下拉刷新或新建。'
                                    : '暂无${filter.label}的会话',
                                style: TextStyle(color: c.onSurfaceVariant),
                                textAlign: TextAlign.center,
                              ),
                            if (more)
                              TextButton(
                                onPressed: w.loadingThreads
                                    ? null
                                    : () => w.loadThreads(more: true),
                                child: const Text('加载更多会话'),
                              ),
                            if (!more &&
                                w.loadedMoreThreads &&
                                rows.isNotEmpty &&
                                !w.loadingThreads)
                              Text(
                                '已显示全部会话',
                                style: TextStyle(
                                  color: c.onSurfaceVariant,
                                  fontSize: 13,
                                ),
                              ),
                          ],
                        ),
                      );
                    }
                    final (:thread, :status) = rows[i];
                    final id = thread['id'].toString();
                    return _ThreadRow(
                      key: ValueKey('thread:$id'),
                      thread: thread,
                      status: status,
                      project: threadProjectName(thread, w.projects),
                      unread: w.unread(thread),
                      selected:
                          wide && w.dot == null && id == w.selected?['id'],
                      onOpen: () => onOpen(id),
                    );
                  },
                ),
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _search() => SafeArea(
    bottom: false,
    child: Padding(
      padding: const EdgeInsets.fromLTRB(4, 6, 16, 4),
      child: Row(
        children: [
          IconButton(
            tooltip: '结束搜索',
            onPressed: onBack,
            icon: const Icon(Icons.arrow_back_rounded),
          ),
          Expanded(
            child: TextFormField(
              autofocus: true,
              initialValue: w.search,
              textInputAction: TextInputAction.search,
              decoration: const InputDecoration(
                hintText: '搜索会话',
                prefixIcon: Icon(Icons.search),
                isDense: true,
              ),
              onChanged: (value) => w.filter(query: value),
            ),
          ),
        ],
      ),
    ),
  );

  Widget _archiveHeader() => SafeArea(
    bottom: false,
    child: Row(
      children: [
        IconButton(
          tooltip: '返回会话列表',
          icon: const Icon(Icons.arrow_back_rounded),
          onPressed: onBack,
        ),
        const Expanded(
          child: Center(
            child: Text(
              '归档会话',
              style: TextStyle(fontSize: 18, fontWeight: FontWeight.w600),
            ),
          ),
        ),
        IconButton(
          tooltip: '搜索会话',
          icon: const Icon(Icons.search),
          onPressed: onSearch,
        ),
      ],
    ),
  );
}

/// 顶部山景延伸至状态栏，下方白色列表用一条圆弧衔接。横屏与软键盘占据高度时，
/// 收起装饰和大标题，保留当前电脑、项目选择与搜索三个实际操作。
class _Banner extends StatelessWidget {
  const _Banner({
    required this.w,
    required this.title,
    required this.onProject,
    required this.onSearch,
    required this.compact,
  });
  final Workbench w;
  final String title;
  final VoidCallback onProject, onSearch;
  final bool compact;
  @override
  Widget build(BuildContext context) {
    final c = Theme.of(context).colorScheme;
    final dark = RemoteTheme.isDark(context);
    final top = MediaQuery.paddingOf(context).top;
    final host = Tooltip(
      message: '主机管理',
      child: InkWell(
        onTap: () => showHostManagement(context, w),
        borderRadius: BorderRadius.circular(12),
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 48),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Stack(
                clipBehavior: Clip.none,
                children: [
                  const Icon(Icons.laptop_mac_outlined, size: 21),
                  Positioned(
                    bottom: 0,
                    right: -2,
                    child: Container(
                      width: 10,
                      height: 10,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: w.connected ? const Color(0xff1cba86) : c.error,
                        border: Border.all(color: c.surface, width: 1.5),
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(width: 8),
              Flexible(
                child: Text(
                  w.hostLabel,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              const Icon(Icons.keyboard_arrow_down_rounded, size: 18),
            ],
          ),
        ),
      ),
    );
    final project = InkWell(
      onTap: onProject,
      borderRadius: BorderRadius.circular(10),
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 44),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Flexible(
              child: Text(
                title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ),
            const Icon(Icons.keyboard_arrow_down_rounded, size: 16),
          ],
        ),
      ),
    );
    final search = IconButton(
      tooltip: '搜索会话',
      onPressed: onSearch,
      icon: const Icon(Icons.search_rounded, size: 25),
    );
    final dot = w.dotAvailable ? _DotEntry(w: w) : null;
    if (compact) {
      return SafeArea(
        bottom: false,
        child: Padding(
          padding: const EdgeInsets.only(left: 16),
          child: Row(
            children: [
              Expanded(child: host),
              const SizedBox(width: 8),
              Flexible(child: project),
              ?dot,
              search,
            ],
          ),
        ),
      );
    }
    return Stack(
      children: [
        Positioned.fill(
          child: Image.asset(
            dark ? 'assets/pixel/sky_dark.png' : 'assets/pixel/sky.png',
            fit: BoxFit.fill,
            filterQuality: FilterQuality.none,
            excludeFromSemantics: true,
            gaplessPlayback: true,
          ),
        ),
        Padding(
          padding: EdgeInsets.fromLTRB(22, top + 3, 10, 22),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  // Dot 挨着主机而非项目。长名称在按钮前省略，短名称后面的宽度
                  // 留给空白和插画，搜索始终在最右侧。
                  Expanded(
                    flex: 3,
                    child: Row(
                      children: [
                        Flexible(child: host),
                        if (dot != null) ...[const SizedBox(width: 8), dot],
                      ],
                    ),
                  ),
                  const Spacer(),
                  search,
                ],
              ),
              const SizedBox(height: 8),
              Text(
                '会话',
                style: TextStyle(
                  fontSize: 32,
                  height: 1.32,
                  fontWeight: RemoteTheme.emphasis,
                ),
              ),
              FractionallySizedBox(
                widthFactor: .5,
                child: Align(alignment: Alignment.centerLeft, child: project),
              ),
            ],
          ),
        ),
        Positioned(
          left: 0,
          right: 0,
          bottom: 0,
          child: Container(
            height: 17,
            decoration: BoxDecoration(
              color: c.surface,
              borderRadius: const BorderRadius.vertical(
                top: Radius.circular(22),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// 48dp 点按区包住视觉上更轻的小胶囊。限制宽度以兼容横屏单行及系统大字号，
/// 图标与文字一起缩放，读屏仍报出完整操作名称和选中状态。
class _DotEntry extends StatelessWidget {
  const _DotEntry({required this.w});
  final Workbench w;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final selected = w.dot != null;
    final foreground = selected ? colors.onPrimary : colors.primary;
    return Tooltip(
      message: '打开 Dot 对话',
      child: Semantics(
        button: true,
        selected: selected,
        child: InkWell(
          borderRadius: BorderRadius.circular(16),
          onTap: () {
            FocusManager.instance.primaryFocus?.unfocus();
            w.openDot();
          },
          child: SizedBox(
            height: 48,
            width: 76,
            child: Center(
              child: Material(
                elevation: 1,
                shadowColor: const Color(0x33272261),
                color: selected ? colors.primary : colors.surface,
                borderRadius: BorderRadius.circular(24),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 11,
                    vertical: 6,
                  ),
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.chat_bubble_outline_rounded,
                          size: 16,
                          color: foreground,
                        ),
                        const SizedBox(width: 5),
                        Text(
                          'Dot',
                          style: TextStyle(
                            color: foreground,
                            fontSize: 14,
                            fontWeight: RemoteTheme.emphasis,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _Filters extends StatelessWidget {
  const _Filters({
    required this.selected,
    required this.count,
    required this.partial,
    required this.onFilter,
    required this.onFilters,
  });
  final InboxFilter selected;
  final int count;
  final bool partial;
  final ValueChanged<InboxFilter> onFilter;
  final VoidCallback onFilters;
  @override
  Widget build(BuildContext context) {
    final c = Theme.of(context).colorScheme;
    Widget option(InboxFilter value) {
      final active = value == selected;
      return Semantics(
        button: true,
        selected: active,
        child: InkWell(
          onTap: () => onFilter(value),
          child: Container(
            alignment: Alignment.center,
            constraints: const BoxConstraints(minHeight: 48, minWidth: 48),
            padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 7),
            decoration: BoxDecoration(
              border: Border(
                bottom: BorderSide(
                  color: active ? c.primary : Colors.transparent,
                  width: 3,
                ),
              ),
            ),
            child: Row(
              children: [
                Text(
                  value.label,
                  style: TextStyle(
                    fontSize: 14.5,
                    fontWeight: active ? RemoteTheme.emphasis : FontWeight.w500,
                    color: active ? c.primary : c.onSurfaceVariant,
                  ),
                ),
                if (value == InboxFilter.pending && count > 0) ...[
                  const SizedBox(width: 4),
                  Tooltip(
                    message: partial ? '已加载的会话中有 $count 项待处理' : '$count 项待处理',
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 5,
                        vertical: 1,
                      ),
                      decoration: BoxDecoration(
                        color: c.secondaryContainer,
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: Text(
                        '$count${partial ? '+' : ''}',
                        style: TextStyle(
                          fontSize: 12,
                          color: c.primary,
                          fontWeight: RemoteTheme.emphasis,
                        ),
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      );
    }

    return Row(
      children: [
        Expanded(
          child: LayoutBuilder(
            builder: (context, box) => SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: ConstrainedBox(
                constraints: BoxConstraints(minWidth: box.maxWidth),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                  children: [
                    for (final value in InboxFilter.values) option(value),
                  ],
                ),
              ),
            ),
          ),
        ),
        IconButton(
          tooltip: '项目筛选与归档',
          onPressed: onFilters,
          icon: const Icon(Icons.tune_rounded, size: 20),
        ),
        const SizedBox(width: 4),
      ],
    );
  }
}

/// 时间与状态分列；长标题允许两行，项目与状态行始终独立。未读点不会覆盖文字。
class _ThreadRow extends StatelessWidget {
  const _ThreadRow({
    super.key,
    required this.thread,
    required this.status,
    required this.project,
    required this.unread,
    required this.selected,
    required this.onOpen,
  });
  final Json thread;
  final ThreadIndicator status;
  final String project;
  final bool unread, selected;
  final VoidCallback onOpen;
  @override
  Widget build(BuildContext context) {
    final c = Theme.of(context).colorScheme;
    final changed = threadDate(thread['updatedAt']);
    final title = thread['title'] ?? thread['preview'] ?? '新会话';
    return Material(
      color: selected ? c.secondaryContainer : Colors.transparent,
      child: InkWell(
        onTap: onOpen,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 20),
          child: Row(
            children: [
              ThreadStatusIcon(indicator: status, tile: true),
              const SizedBox(width: 12),
              Expanded(
                child: Container(
                  constraints: const BoxConstraints(minHeight: 78),
                  padding: const EdgeInsets.symmetric(vertical: 12),
                  decoration: BoxDecoration(
                    border: Border(
                      bottom: BorderSide(color: c.outlineVariant, width: .55),
                    ),
                  ),
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Row(
                              children: [
                                Flexible(
                                  child: Text(
                                    title.toString(),
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      fontSize: 16,
                                      height: 1.4,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ),
                                if (unread)
                                  const Padding(
                                    padding: EdgeInsets.only(left: 7),
                                    child: ThreadUnreadDot(),
                                  ),
                              ],
                            ),
                          ),
                          if (changed != null) ...[
                            const SizedBox(width: 6),
                            // 给日期留出上限，长日期和大字号时仍为标题保留可用宽度。
                            ConstrainedBox(
                              constraints: const BoxConstraints(maxWidth: 104),
                              child: Text(
                                relativeTime(changed, DateTime.now()),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 12,
                                  color: c.onSurfaceVariant,
                                ),
                              ),
                            ),
                          ],
                        ],
                      ),
                      const SizedBox(height: 5),
                      Text.rich(
                        TextSpan(
                          children: [
                            TextSpan(text: '$project · '),
                            TextSpan(
                              text: status.label,
                              style: TextStyle(
                                color: status.phase == ThreadPhase.completed
                                    ? c.onSurfaceVariant
                                    : phaseColor(context, status.phase),
                              ),
                            ),
                          ],
                        ),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 13.5,
                          height: 1.4,
                          color: c.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 用本地日历区分昨天与日期，跨年显示年份；异常的未来时间不产生负分钟数。
String relativeTime(DateTime date, DateTime now) {
  final elapsed = now.difference(date);
  if (elapsed.inMinutes < 1 && !elapsed.isNegative) return '刚刚';
  if (elapsed.inMinutes < 60 && !elapsed.isNegative) {
    return '${elapsed.inMinutes} 分钟前';
  }
  if (DateUtils.isSameDay(date, now) && !elapsed.isNegative) {
    return '${elapsed.inHours} 小时前';
  }
  if (DateUtils.isSameDay(date, DateTime(now.year, now.month, now.day - 1))) {
    return '昨天';
  }
  return '${date.year == now.year ? '' : '${date.year}/'}${date.month}/${date.day}';
}
