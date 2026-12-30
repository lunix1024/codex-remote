import 'package:flutter/material.dart';

import '../../api.dart';
import '../../host_management.dart';
import '../../projects.dart';
import '../../session_settings.dart';
import '../../workbench.dart';
import '../theme/remote_theme.dart';
import 'project_directory_picker.dart';
import 'selection_controls.dart';

/// 两种项目来源共用同一份会话设置，切换只变更项目区域，关闭前不保存表单草稿。
class NewThreadSheet extends StatefulWidget {
  const NewThreadSheet({
    super.key,
    required this.w,
    required this.initialProject,
    this.fullPage = false,
    this.startWithProject = false,
  });
  final Workbench w;
  final String initialProject;

  /// 手机从底部导航进入独立页面；保留面板模式，供已有弹层入口使用。
  final bool fullPage;

  /// 项目页的添加按钮直达目录选择，返回后仍可使用已有项目创建会话。
  final bool startWithProject;

  @override
  State<NewThreadSheet> createState() => _NewThreadSheetState();
}

class _NewThreadSheetState extends State<NewThreadSheet> {
  Workbench get w => widget.w;
  late RemoteApi? _host;
  late String _project = widget.initialProject;
  late Json _settings = {...w.newSettings};
  final _name = TextEditingController();
  String _path = '', _error = '';
  bool _new = false, _saving = false, _loadingOptions = false;

  @override
  void initState() {
    super.initState();
    // 固定打开面板时的主机，防止切换连接后把上一台电脑的路径提交给当前主机。
    _host = w.api;
    if (widget.fullPage && widget.startWithProject && _canAddProject) {
      // SelectionHost 与路由在首帧后可用。旧主机不支持目录查询，直接展示常规选项。
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && ModalRoute.of(context)?.isCurrent == true) _pick();
      });
    }
  }

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  Json? get _selected =>
      w.projects.where((p) => p['id'] == _project).firstOrNull;

  bool get _canAddProject => w.sessionOptions['projectCreation'] == true;

  List<SelectionOption> get _projectOptions => [
    const SelectionOption('', '无项目'),
    for (final p in w.projects)
      SelectionOption(
        p['id'].toString(),
        projectName(p),
        description: p['path']?.toString(),
      ),
  ];

  /// 只用主目录匹配，避免用户选择了工作树却把会话开在另一个目录。
  Json? get _existing => projectAtMainPath(_path, w.projects);

  Future<void> _pick() async {
    final current = _selected?['path']?.toString() ?? '';
    final initial = _path.isNotEmpty
        ? _path
        : current.isEmpty
        ? ''
        : hostPaths(current).dirname(current);
    final chosen = await SelectionHost.openPage(context, (close) {
      final picker = ProjectDirectoryPicker(
        initial: initial,
        close: close,
        load: (path) {
          if (_host != w.api) throw ApiException('主机已切换，请重新打开新建会话。');
          return w.directories(path);
        },
      );
      // 换页时选择器与原表单是兄弟节点，独立路由需在此处重新提供 Material 和安全区。
      return widget.fullPage ? Scaffold(body: SafeArea(child: picker)) : picker;
    });
    if (!mounted || chosen == null || _host != w.api) return;
    setState(() {
      _new = true;
      // 只有名称仍为自动填充值时才联动更新，保留用户自定义名称。
      if (_name.text.trim().isEmpty ||
          _name.text == hostPaths(_path).basename(_path)) {
        _name.text = hostPaths(chosen).basename(chosen);
      }
      _path = chosen;
      _error = '';
    });
  }

  Future<void> _submit() async {
    if (_saving) return;
    if (_host != w.api || !w.connected) {
      setState(() => _error = '主机连接已变化，请重新打开面板。');
      return;
    }
    FocusScope.of(context).unfocus();
    setState(() {
      _saving = true;
      _error = '';
    });
    try {
      if (_new) {
        // 项目和会话分别提交。第一步即使成功后断网，重试也只创建会话。
        final id =
            _existing?['id'] as String? ??
            await w.registerProject(_name.text.trim(), _path);
        if (!mounted ||
            _host != w.api ||
            ModalRoute.of(context)?.isCurrent != true) {
          return;
        }
        if (id == null) {
          _failed();
          return;
        }
        setState(() {
          _project = id;
          _new = false;
        });
      }
      final created = await w.create(_project, settings: _settings);
      if (!mounted ||
          _host != w.api ||
          ModalRoute.of(context)?.isCurrent != true) {
        return;
      }
      if (created) {
        // 底部面板沿用 void 结果，独立路由只在会话创建确认后通知上层打开聊天。
        if (widget.fullPage) {
          Navigator.pop(context, true);
        } else {
          Navigator.pop(context);
        }
      } else {
        _failed();
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  void _failed() {
    // 未知结果需要回到工作台查询，不能在表单再次派发写操作。
    if (w.pending('__new__') != null) {
      Navigator.pop(context);
    } else {
      setState(() => _error = w.notice.isEmpty ? '创建未完成，请检查主机连接。' : w.notice);
    }
  }

  /// 只有用户主动从当前主机行切换时才重置表单。旧主机的目录、项目 ID 和偏好
  /// 不能带到新主机，后台自动重登时仍由 _submit 的原主机校验阻止误提交。
  Future<void> _switchHost() async {
    await showHostManagement(context, w);
    if (!mounted || _host == w.api) return;
    if (!w.ready) {
      Navigator.pop(context);
      return;
    }
    final target = w.api;
    setState(() {
      _host = target;
      _project = '';
      _path = '';
      _name.clear();
      _new = false;
      _error = '';
      _settings = {...w.newSettings};
      _loadingOptions = true;
    });
    await w.guard(w.loadSessionOptions);
    if (!mounted) return;
    setState(() {
      _loadingOptions = false;
      if (target == w.api) _settings = {...w.newSettings};
    });
  }

  Future<void> _chooseProject() async {
    final selected = await showSelectionSheet(
      context,
      title: '项目',
      options: _projectOptions,
      selected: _project,
    );
    if (!mounted || selected == null || _host != w.api) return;
    setState(() {
      _new = false;
      _project = selected;
      _error = '';
    });
  }

  /// 新会话的偏好只在创建成功后由 Workbench 保存。关闭弹层时丢弃临时修改，
  /// 不调用已有会话的设置接口，也不把只适用于当前会话的 Plan 模式存入偏好。
  Future<void> _preferences() async {
    var draft = {..._settings};
    final updated = await showRemoteSheet<Json>(
      context: context,
      builder: (sheet) => SelectionHost(
        child: StatefulBuilder(
          builder: (context, refresh) => RemoteFormSheet(
            title: Row(
              children: [
                const Expanded(child: Text('会话设置')),
                IconButton(
                  tooltip: '关闭',
                  onPressed: () => Navigator.pop(sheet),
                  icon: const Icon(Icons.close_rounded),
                ),
              ],
            ),
            content: SingleChildScrollView(
              child: SessionSettingsFields(
                options: w.sessionOptions,
                value: draft,
                onChanged: (value) => refresh(() => draft = value),
              ),
            ),
            actions: [
              SizedBox(
                width: double.infinity,
                child: FilledButton(
                  onPressed: () => Navigator.pop(sheet, draft),
                  child: const Text('保存设置'),
                ),
              ),
            ],
          ),
        ),
      ),
    );
    if (mounted && updated != null && _host == w.api) {
      setState(() => _settings = updated);
    }
  }

  String get _modelSummary {
    final id = _settings['model']?.toString() ?? '';
    final model = sessionModel(w.sessionOptions, _settings);
    final effort = _settings['effort']?.toString() ?? '';
    return [
      if (fastSelected(_settings, model, creating: true)) 'Fast',
      if (id.isEmpty) '主机默认' else model?['name']?.toString() ?? id,
      if (effort.isNotEmpty) effortLabel(effort),
    ].join(' · ');
  }

  /// 当前电脑、项目和偏好均为摘要，点击后再展开对应的编辑或选择层。
  Widget _pageFields(Json? existing) {
    final colors = Theme.of(context).colorScheme;
    final busy = _saving || _loadingOptions;
    final registering = _new && existing == null;
    final project = _new ? existing : _selected;
    final name = registering
        ? hostPaths(_path).basename(_path)
        : project != null
        ? projectName(project)
        : _project.isEmpty
        ? '无项目'
        : '项目不可用，请重新选择';
    final path = _new
        ? _path
        : project?['path']?.toString() ?? (_project.isEmpty ? '工作目录由主机分配' : '');

    Widget heading(String text) => Padding(
      padding: const EdgeInsets.fromLTRB(3, 24, 0, 8),
      child: Text(
        text,
        style: TextStyle(
          fontSize: 14,
          fontWeight: FontWeight.w600,
          color: colors.onSurfaceVariant,
        ),
      ),
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        heading('当前主机'),
        SelectionSummary(
          icon: Icons.desktop_windows_outlined,
          iconColor: RemoteTheme.success(context),
          iconBackground: RemoteTheme.successTint(context),
          title: w.hostLabel == w.address
              ? hostDisplayAddress(w.address)
              : w.hostLabel,
          subtitle: w.hostLabel == w.address
              ? ''
              : hostDisplayAddress(w.address),
          onTap: busy ? null : _switchHost,
        ),
        heading('项目'),
        SelectionSummary(
          icon: Icons.folder_outlined,
          iconColor: colors.primary,
          iconBackground: colors.primary.withValues(alpha: .1),
          title: name,
          subtitle: path,
          trailing: Icon(
            Icons.expand_more_rounded,
            color: colors.onSurfaceVariant,
            size: 20,
          ),
          onTap: busy
              ? null
              : _new
              ? _pick
              : _chooseProject,
        ),
        if (registering) ...[
          const SizedBox(height: 16),
          TextField(
            controller: _name,
            enabled: !busy,
            onChanged: (_) => setState(() {}),
            decoration: const InputDecoration(
              labelText: '项目名称',
              hintText: '默认使用文件夹名称',
              helperText: '使用已有目录，电脑上的文件夹保持原样。',
              helperMaxLines: 3,
            ),
          ),
        ] else if (_new && existing != null)
          Text('该目录已属于「${projectName(existing)}」，将直接使用已有项目。'),
        if (_canAddProject)
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              style: TextButton.styleFrom(padding: EdgeInsets.zero),
              onPressed: busy
                  ? null
                  : _new
                  ? _chooseProject
                  : _pick,
              icon: Icon(
                _new ? Icons.folder_outlined : Icons.create_new_folder_outlined,
                size: 18,
              ),
              label: Text(_new ? '改选已有项目' : '从电脑文件夹添加项目'),
            ),
          ),
        heading('会话偏好'),
        SelectionSummary(
          icon: Icons.tune_rounded,
          title: _modelSummary,
          subtitle: reviewerLabel(_settings['approvalsReviewer']),
          onTap: busy ? null : _preferences,
        ),
        if (_loadingOptions) const LinearProgressIndicator(minHeight: 2),
        const SizedBox(height: 16),
      ],
    );
  }

  Widget _page(BuildContext context, Json? existing, bool canSubmit) {
    final colors = Theme.of(context).colorScheme;
    final busy = _saving || _loadingOptions;
    final registering = _new && existing == null;
    return PopScope(
      canPop: !_saving,
      child: Scaffold(
        backgroundColor: colors.surface,
        appBar: AppBar(
          backgroundColor: colors.surface,
          centerTitle: true,
          leading: IconButton(
            tooltip: '返回',
            onPressed: _saving ? null : () => Navigator.pop(context),
            icon: const Icon(Icons.arrow_back_rounded),
          ),
          title: Text(
            registering ? '添加项目' : '新建会话',
            // 保留平台字体回退，避免自定义顶栏样式替换掉中文字体。
            style: Theme.of(context).textTheme.titleMedium
                ?.copyWith(fontSize: 17, fontWeight: FontWeight.w600),
          ),
          bottom: PreferredSize(
            preferredSize: const Size.fromHeight(1),
            child: Divider(
              height: 1,
              thickness: .6,
              color: colors.outlineVariant,
            ),
          ),
        ),
        body: SafeArea(
          top: false,
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(
                maxWidth: RemoteTheme.readingWidth,
              ),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 24),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Expanded(
                      child: SingleChildScrollView(
                        keyboardDismissBehavior:
                            ScrollViewKeyboardDismissBehavior.onDrag,
                        child: _pageFields(existing),
                      ),
                    ),
                    if (_error.isNotEmpty)
                      Text(_error, style: TextStyle(color: colors.error)),
                    const SizedBox(height: 12),
                    FilledButton(
                      onPressed: canSubmit && !busy ? _submit : null,
                      child: Text(
                        _saving
                            ? '创建中…'
                            : registering
                            ? '添加项目并开始'
                            : '开始会话',
                      ),
                    ),
                    const SizedBox(height: 16),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final existing = _existing;
    final canSubmit =
        !_saving &&
        (!_new ||
            (_path.isNotEmpty &&
                (existing != null || _name.text.trim().isNotEmpty)));
    if (widget.fullPage) return _page(context, existing, canSubmit);
    return RemoteFormSheet(
      title: const Text('开始新会话'),
      content: SingleChildScrollView(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // 旧主机没有能力标志时，完整保留原来的项目选择与无项目入口。
            if (_canAddProject) ...[
              LayoutBuilder(
                builder: (context, constraints) => SegmentedButton<bool>(
                  direction:
                      constraints.maxWidth < 280 ||
                          MediaQuery.textScalerOf(context).scale(14) > 22
                      ? Axis.vertical
                      : Axis.horizontal,
                  showSelectedIcon: false,
                  segments: const [
                    ButtonSegment(value: false, label: Text('已有项目')),
                    ButtonSegment(value: true, label: Text('新建项目')),
                  ],
                  selected: {_new},
                  onSelectionChanged: _saving
                      ? null
                      : (value) => setState(() {
                          _new = value.single;
                          _error = '';
                        }),
                ),
              ),
              const SizedBox(height: 16),
            ],
            if (!_new)
              SelectionField(
                label: '项目',
                value: _project,
                enabled: !_saving,
                options: _projectOptions,
                onChanged: (value) => setState(() => _project = value),
              )
            else ...[
              OutlinedButton.icon(
                onPressed: _saving ? null : _pick,
                icon: const Icon(Icons.folder_open_rounded),
                label: Text(_path.isEmpty ? '选择电脑上的文件夹' : _path),
              ),
              const SizedBox(height: 12),
              if (existing != null)
                Text('该目录已属于「${projectName(existing)}」，将直接使用已有项目。')
              else
                TextField(
                  controller: _name,
                  enabled: !_saving,
                  onChanged: (_) => setState(() {}),
                  decoration: const InputDecoration(
                    labelText: '项目名称',
                    hintText: '默认使用文件夹名称',
                  ),
                ),
            ],
            const SizedBox(height: 16),
            SessionSettingsFields(
              options: w.sessionOptions,
              value: _settings,
              enabled: !_saving,
              onChanged: (value) => setState(() => _settings = value),
            ),
            const SizedBox(height: 16),
            Text(
              _new
                  ? '使用电脑上已存在的文件夹，不会新建或移动文件夹。'
                  : '任务将在主机上执行。选择「无项目」时，工作目录由主机分配。',
            ),
          ],
        ),
      ),
      actions: [
        if (_error.isNotEmpty)
          Text(
            _error,
            style: TextStyle(color: Theme.of(context).colorScheme.error),
          ),
        TextButton(
          onPressed: _saving ? null : () => Navigator.pop(context),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: canSubmit ? _submit : null,
          child: Text(
            _saving
                ? '创建中…'
                : _new && existing == null
                ? '创建项目并开始'
                : '创建会话',
          ),
        ),
      ],
    );
  }
}
