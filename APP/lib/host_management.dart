import 'package:flutter/material.dart';

import 'api.dart';
import 'connection_store.dart';
import 'scan_connection.dart';
import 'ui/components/selection_controls.dart';
import 'ui/theme/remote_theme.dart';
import 'workbench.dart';
import 'ui/motion/remote_motion.dart';

/// 登录页和快捷切换仍使用面板。即使当前主机离线，也能管理本机保存的列表。
Future<void> showHostManagement(BuildContext context, Workbench w) =>
    showRemoteSheet<void>(
      context: context,
      builder: (_) => _HostManagement(w: w),
    );

/// 主机标签页由工作台提供安全区域与底部导航。连接成功时交还导航控制权，
/// 不能沿用底部面板的 pop，否则会把承载整个应用的根路由一起关闭。
class HostPage extends StatelessWidget {
  const HostPage({super.key, required this.w, required this.onConnected});
  final Workbench w;
  final VoidCallback onConnected;

  @override
  Widget build(BuildContext context) =>
      _HostManagement(w: w, onConnected: onConnected);
}

/// 列表展示简短地址，保留 IPv6 方括号和显式端口。确认切换时再展示完整协议。
String hostDisplayAddress(String address) {
  final uri = Uri.tryParse(address);
  if (uri == null || uri.host.isEmpty) return address;
  final host = uri.host.contains(':') ? '[${uri.host}]' : uri.host;
  return uri.hasPort ? '$host:${uri.port}' : host;
}

class _HostManagement extends StatefulWidget {
  const _HostManagement({required this.w, this.onConnected});
  final Workbench w;
  final VoidCallback? onConnected;
  @override
  State<_HostManagement> createState() => _HostManagementState();
}

class _HostManagementState extends State<_HostManagement> {
  String error = '';
  Workbench get w => widget.w;

  /// 只有通过校验的连接才离开主机管理。取消、失败和主动退出均不跳去会话。
  void _connected() {
    if (!mounted) return;
    final callback = widget.onConnected;
    if (callback == null) {
      Navigator.pop(context);
    } else {
      callback();
    }
  }

  /// 直接退出当前登录，保留列表与口令；成功后返回连接页，失败时面板内保留重试提示。
  Future<void> logout() async {
    setState(() => error = '');
    await w.logout();
    if (!mounted) return;
    if (!w.canLogout) {
      if (widget.onConnected == null) Navigator.pop(context);
    } else {
      setState(() => error = w.notice);
    }
  }

  Future<void> edit([ConnectionCredentials? host]) async {
    final connected = await showRemoteSheet<bool>(
      context: context,
      builder: (_) => _HostEditor(w: w, host: host),
    );
    if (connected == true) _connected();
  }

  /// 直接进入扫码，成功后收起管理面板；取消或失败保持当前主机与列表上下文。
  Future<void> scan([ConnectionCredentials? host]) async {
    final connected = await showScanConnection(
      context,
      w,
      replacingAddress: host?.address,
    );
    if (connected == true) _connected();
  }

  Future<void> connect(ConnectionCredentials host) async {
    if (host.token.isEmpty) return edit(host);
    // 当前主机直接返回，避免无意义地重连并打断正在阅读的会话。
    if (w.ready && w.address == host.address) {
      _connected();
      return;
    }
    setState(() => error = '');
    try {
      await w.connectHost(host);
      _connected();
    } catch (e) {
      if (mounted) setState(() => error = _connectionError(e));
    }
  }

  Future<void> remove(ConnectionCredentials host) async {
    final confirmed = await showRemoteDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('删除主机？'),
        content: Text(
          '将删除“${host.label}”的地址和 Token。'
          '${w.address == host.address ? '当前连接会断开。' : ''}',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    try {
      await w.deleteHost(host);
      if (mounted) setState(() => error = '');
    } catch (e) {
      if (mounted) setState(() => error = _connectionError(e));
    }
  }

  /// 主机页只展示名称、地址与连接状态。点击后核对目标电脑，再决定是否切换。
  /// 先关闭本层再打开编辑、扫码或删除确认，避免表单盖住仍可提交的旧面板。
  Future<void> _hostActions(ConnectionCredentials host) async {
    final current = w.address == host.address && w.canLogout;
    final action = await showRemoteSheet<String>(
      context: context,
      builder: (sheet) {
        void choose(String action) => Navigator.pop(sheet, action);
        return RemoteFormSheet(
          title: Text(current ? '当前主机' : '切换主机'),
          content: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (host.name.isNotEmpty)
                  Text(host.name, style: Theme.of(sheet).textTheme.titleMedium),
                Text(host.address, style: Theme.of(sheet).textTheme.bodyMedium),
                if (!current && w.ready) ...[
                  const SizedBox(height: 12),
                  Text('连接成功后将断开与「${w.hostLabel}」的连接。电脑上的任务会继续运行。'),
                ],
                const SizedBox(height: 12),
                for (final option in [
                  ('edit', Icons.edit_outlined, '编辑'),
                  if (supportsConnectionScan)
                    ('scan', Icons.qr_code_scanner, '重新扫码'),
                  if (current) ('logout', Icons.logout_rounded, '退出登录'),
                  ('delete', Icons.delete_outline_rounded, '删除'),
                ])
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: Icon(option.$2),
                    title: Text(option.$3),
                    onTap: () => choose(option.$1),
                  ),
              ],
            ),
          ),
          actions: [
            SizedBox(
              width: double.infinity,
              child: current
                  ? OutlinedButton(
                      onPressed: () => Navigator.pop(sheet),
                      child: const Text('关闭'),
                    )
                  : FilledButton(
                      onPressed: () => choose('connect'),
                      child: Text(host.token.isEmpty ? '更新口令并连接' : '连接并切换'),
                    ),
            ),
          ],
        );
      },
    );
    if (!mounted || action == null || w.hostBusy || w.loginBusy) return;
    // 登录过期或列表在后台重载时，只允许继续操作当前仍有效的那条记录。
    if (!w.hosts.contains(host)) return;
    switch (action) {
      case 'connect':
        await connect(host);
      case 'edit':
        await edit(host);
      case 'scan':
        await scan(host);
      case 'delete':
        await remove(host);
      case 'logout':
        if (w.address == host.address && w.canLogout) await logout();
    }
  }

  Widget _hostRow(ConnectionCredentials host, bool busy) {
    final colors = Theme.of(context).colorScheme;
    final current = w.canLogout && w.address == host.address;
    final online = current && w.connected;
    final statusColor = online
        ? RemoteTheme.success(context)
        : colors.onSurfaceVariant;
    final status = online ? '已连接' : '连接中断';
    // 放大字体时将文字状态移入副标题，给主机名称和网址保留足够宽度。
    final compact =
        MediaQuery.textScalerOf(context).scale(13) > 17 ||
        MediaQuery.sizeOf(context).width < 350;
    return SelectionSummary(
      key: ValueKey(host.address),
      icon: Icons.desktop_windows_outlined,
      iconColor: current ? colors.primary : null,
      iconBackground: current ? colors.primary.withValues(alpha: .1) : null,
      title: host.name.isEmpty ? hostDisplayAddress(host.address) : host.name,
      subtitle: [
        if (host.name.isNotEmpty) hostDisplayAddress(host.address),
        if (host.token.isEmpty) '请更新口令',
        if (current && compact) status,
      ].join('\n'),
      onTap: busy ? null : () => _hostActions(host),
      trailing: !current
          ? null
          : Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (!compact) ...[
                  Text(
                    status,
                    style: TextStyle(color: statusColor, fontSize: 13),
                  ),
                  const SizedBox(width: 10),
                ],
                Icon(
                  online
                      ? Icons.check_circle_outline_rounded
                      : Icons.cloud_off_outlined,
                  size: 19,
                  color: statusColor,
                ),
              ],
            ),
    );
  }

  Widget _page(bool busy) {
    final colors = Theme.of(context).colorScheme;
    return Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: RemoteTheme.readingWidth),
        child: ListView(
          padding: const EdgeInsets.fromLTRB(22, 18, 22, 20),
          children: [
            Semantics(
              header: true,
              child: Text(
                '主机',
                style: TextStyle(
                  fontSize: 30,
                  fontWeight: RemoteTheme.emphasis,
                ),
              ),
            ),
            const SizedBox(height: 24),
            Text(
              w.hosts.isEmpty ? '还没有保存的电脑' : '已保存的电脑',
              style: TextStyle(
                color: colors.onSurfaceVariant,
                fontSize: 14,
                fontWeight: FontWeight.w500,
              ),
            ),
            const SizedBox(height: 10),
            for (final host in w.hosts) _hostRow(host, busy),
            if (busy) const LinearProgressIndicator(minHeight: 2),
            if (error.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 12),
                child: Text(error, style: TextStyle(color: colors.error)),
              ),
            const SizedBox(height: 22),
            if (supportsConnectionScan) ...[
              FilledButton.icon(
                onPressed: busy ? null : scan,
                icon: const Icon(Icons.qr_code_scanner, size: 20),
                label: const Text('扫码添加'),
              ),
              const SizedBox(height: 10),
            ],
            OutlinedButton(
              onPressed: busy ? null : () => edit(),
              style: OutlinedButton.styleFrom(
                foregroundColor: colors.onSurface,
              ),
              child: const Text('手动添加'),
            ),
            // 系统安全存储出错时，当前主机可能没有对应列表项，仍需允许退出。
            if (w.canLogout &&
                !w.hosts.any((host) => host.address == w.address))
              TextButton(
                onPressed: busy ? null : logout,
                child: const Text('退出登录'),
              ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: w,
    builder: (context, _) {
      final busy = w.hostBusy || w.loginBusy;
      if (widget.onConnected != null) return _page(busy);
      final iconSize = MediaQuery.textScalerOf(context)
          .scale(Theme.of(context).textTheme.bodyLarge!.fontSize!);
      return PopScope(
        canPop: !busy,
        child: RemoteFormSheet(
          // 常规字号与标题同行，空间不足时整组操作换到标题下方并保持右对齐。
          // 两个入口都保留图标和完整文字，不缩小点击区或用含义不明的纯图标。
          title: LayoutBuilder(
            builder: (context, constraints) {
              final scale = MediaQuery.textScalerOf(context).scale(14) / 14;
              final add = TextButton.icon(
                onPressed: busy ? null : () => edit(),
                icon: const Icon(Icons.add, size: 18),
                label: const Text('添加主机'),
                style: TextButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 6),
                ),
              );
              final scanButton = TextButton.icon(
                onPressed: busy ? null : scan,
                icon: const Icon(Icons.qr_code_scanner, size: 18),
                label: const Text('扫码添加'),
                style: TextButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 6),
                ),
              );
              final actions = Wrap(
                alignment: WrapAlignment.end,
                spacing: 4,
                children: [add, if (supportsConnectionScan) scanButton],
              );
              if (constraints.maxWidth < 104 * scale + 208 * scale) {
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [const Text('主机管理'), actions],
                );
              }
              return Row(
                children: [const Text('主机管理'), const Spacer(), actions],
              );
            },
          ),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (w.hosts.isEmpty) const Text('还没有保存的主机，添加后即可快速切换。'),
                RemoteItemGroup(
                  children: [
                    for (final host in w.hosts)
                      ListTile(
                        key: ValueKey(host.address),
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 12,
                        ),
                        selected: w.ready && w.address == host.address,
                        selectedTileColor: Theme.of(context).colorScheme.primary
                            .withValues(alpha: .08),
                        title: Text(
                          host.label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        subtitle: Text(
                          [
                            if (host.name.isNotEmpty) host.address,
                            if (host.token.isEmpty) '请更新 Token',
                          ].join('\n'),
                        ),
                        onTap: busy ? null : () => connect(host),
                        trailing: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            RemoteVisibility(
                              visible: w.ready && w.address == host.address,
                              axis: Axis.horizontal,
                              child: Tooltip(
                                message: '当前主机',
                                child: Semantics(
                                  label: '当前主机',
                                  selected: true,
                                  child: Icon(
                                    Icons.check_circle_rounded,
                                    size: iconSize,
                                    color: Theme.of(context)
                                        .colorScheme
                                        .primary,
                                    applyTextScaling: false,
                                  ),
                                ),
                              ),
                            ),
                            PopupMenuButton<String>(
                              tooltip: '管理 ${host.label}',
                              enabled: !busy,
                              icon: Icon(Icons.more_horiz, size: iconSize),
                              onSelected: (action) => switch (action) {
                                'edit' => edit(host),
                                'scan' => scan(host),
                                _ => remove(host),
                              },
                              itemBuilder: (_) => const [
                                PopupMenuItem(value: 'edit', child: Text('编辑')),
                                PopupMenuItem(
                                  value: 'scan',
                                  child: Text('重新扫码'),
                                ),
                                PopupMenuItem(
                                  value: 'delete',
                                  child: Text('删除'),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                  ],
                ),
                RemoteVisibility(
                  visible: busy,
                  child: const Padding(
                    padding: EdgeInsets.symmetric(vertical: 12),
                    child: Text('正在连接…'),
                  ),
                ),
                RemoteVisibility(
                  visible: error.isNotEmpty,
                  child: Text(
                    error,
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
                ),
              ],
            ),
          ),
          actions: [
            // 添加入口已移到标题右侧；底栏仅保留退出和关闭。
            // 超大字号放不下时按组换行，保留完整文字和点击区域，不让操作随列表滚走。
            SizedBox(
              width: double.infinity,
              child: OverflowBar(
                alignment: w.canLogout
                    ? MainAxisAlignment.spaceBetween
                    : MainAxisAlignment.end,
                overflowAlignment: OverflowBarAlignment.start,
                spacing: 8,
                overflowSpacing: 8,
                children: [
                  if (w.canLogout)
                    TextButton.icon(
                      onPressed: busy ? null : logout,
                      style: TextButton.styleFrom(
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                      ),
                      icon: Icon(
                        Icons.logout,
                        size: iconSize,
                        applyTextScaling: false,
                      ),
                      label: const Text('退出登录'),
                    ),
                  Wrap(
                    alignment: WrapAlignment.end,
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      TextButton(
                        onPressed: busy ? null : () => Navigator.pop(context),
                        style: TextButton.styleFrom(
                          padding: const EdgeInsets.symmetric(horizontal: 8),
                        ),
                        child: const Text('关闭'),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      );
    },
  );
}

/// 表单自行持有控制器，登录失败或存储失败都保留输入，方便直接修正重试。
class _HostEditor extends StatefulWidget {
  const _HostEditor({required this.w, this.host});
  final Workbench w;
  final ConnectionCredentials? host;
  @override
  State<_HostEditor> createState() => _HostEditorState();
}

class _HostEditorState extends State<_HostEditor> {
  late final name = TextEditingController(text: widget.host?.name ?? '');
  late final address = TextEditingController(text: widget.host?.address ?? '');
  late final token = TextEditingController(text: widget.host?.token ?? '');
  bool hidden = true, saving = false;
  String error = '';

  @override
  void dispose() {
    name.dispose();
    address.dispose();
    token.dispose();
    super.dispose();
  }

  /// 与登录页保持一致：完整链接中的 Token 优先，未完成的输入暂不报错。
  void extractLink() {
    try {
      final input = connectionInput(address.text);
      if (input.token == null) return;
      token.text = input.token!;
      address.text = input.address.toString();
    } on ApiException {
      // 最终提交时统一验证，输入过程中不打断用户。
    }
  }

  Future<void> save() async {
    setState(() {
      saving = true;
      error = '';
    });
    extractLink();
    try {
      await widget.w.connectHost(
        ConnectionCredentials(address.text, token.text, name: name.text),
        replacingAddress: widget.host?.address,
      );
      if (mounted) {
        setState(() => saving = false);
        Navigator.pop(context, true);
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          saving = false;
          error = _connectionError(e);
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !saving,
    child: RemoteFormSheet(
      title: Text(widget.host == null ? '添加主机' : '编辑主机'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: name,
              enabled: !saving,
              decoration: const InputDecoration(
                labelText: '主机名称（可选）',
                hintText: '例如：家里电脑',
              ),
            ),
            const SizedBox(height: 20),
            TextField(
              controller: address,
              enabled: !saving,
              keyboardType: TextInputType.url,
              autocorrect: false,
              onChanged: (_) => extractLink(),
              decoration: const InputDecoration(
                labelText: '主机地址',
                helperText: '粘贴登录链接，自动填写 Token',
                helperMaxLines: 2,
                hintText: 'http://192.168.1.100:3210',
              ),
            ),
            const SizedBox(height: 20),
            TextField(
              controller: token,
              enabled: !saving,
              obscureText: hidden,
              autocorrect: false,
              enableSuggestions: false,
              decoration: InputDecoration(
                labelText: 'Token（访问口令）',
                suffixIcon: IconButton(
                  tooltip: hidden ? '显示口令' : '隐藏口令',
                  onPressed: saving
                      ? null
                      : () => setState(() => hidden = !hidden),
                  icon: RemoteSwap(
                    child: Icon(
                      key: ValueKey(hidden),
                      hidden
                          ? Icons.visibility_outlined
                          : Icons.visibility_off_outlined,
                      size: MediaQuery.textScalerOf(
                        context,
                      ).scale(Theme.of(context).textTheme.bodyLarge!.fontSize!),
                    ),
                  ),
                ),
              ),
              onSubmitted: saving ? null : (_) => save(),
            ),
            RemoteVisibility(
              visible: error.isNotEmpty,
              child: Padding(
                padding: const EdgeInsets.only(top: 16),
                child: Text(
                  error,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: saving ? null : () => Navigator.pop(context),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: saving ? null : save,
          child: RemoteSwap(
            child: Text(saving ? '正在连接…' : '保存并连接', key: ValueKey(saving)),
          ),
        ),
      ],
    ),
  );
}

/// 仅展示协议层提供的用户提示，存储等内部异常不直接泄露到界面。
String _connectionError(Object error) =>
    error is ApiException ? error.message : '主机操作失败，请检查网络或安全存储后重试。';
