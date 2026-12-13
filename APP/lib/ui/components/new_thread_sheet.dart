import 'package:flutter/material.dart';

import '../../api.dart';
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
  });
  final Workbench w;
  final String initialProject;

  @override
  State<NewThreadSheet> createState() => _NewThreadSheetState();
}

class _NewThreadSheetState extends State<NewThreadSheet> {
  Workbench get w => widget.w;
  late final RemoteApi? _host;
  late String _project = widget.initialProject;
  late Json _settings = {...w.newSettings};
  final _name = TextEditingController();
  String _path = '', _error = '';
  bool _new = false, _saving = false;

  @override
  void initState() {
    super.initState();
    // 固定打开面板时的主机，防止切换连接后把上一台电脑的路径提交给当前主机。
    _host = w.api;
  }

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  Json? get _selected =>
      w.projects.where((p) => p['id'] == _project).firstOrNull;

  /// 只用主目录匹配，避免用户选择了工作树却把会话开在另一个目录。
  Json? get _existing => projectAtMainPath(_path, w.projects);

  Future<void> _pick() async {
    final current = _selected?['path']?.toString() ?? '';
    final initial = _path.isNotEmpty
        ? _path
        : current.isEmpty
        ? ''
        : hostPaths(current).dirname(current);
    final chosen = await SelectionHost.openPage(
      context,
      (close) => ProjectDirectoryPicker(
        initial: initial,
        close: close,
        load: (path) {
          if (_host != w.api) throw ApiException('主机已切换，请重新打开面板。');
          return w.directories(path);
        },
      ),
    );
    if (!mounted || chosen == null) return;
    setState(() {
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
        Navigator.pop(context);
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

  @override
  Widget build(BuildContext context) {
    final existing = _existing;
    final canSubmit =
        !_saving &&
        (!_new ||
            (_path.isNotEmpty &&
                (existing != null || _name.text.trim().isNotEmpty)));
    return RemoteFormSheet(
      title: const Text('开始新会话'),
      content: SingleChildScrollView(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // 旧主机没有能力标志时，完整保留原来的项目选择与无项目入口。
            if (w.sessionOptions['projectCreation'] == true) ...[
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
                options: [
                  const SelectionOption('', '无项目'),
                  for (final p in w.projects)
                    SelectionOption(
                      p['id'].toString(),
                      projectName(p),
                      description: p['path']?.toString(),
                    ),
                ],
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
              _new ? '使用电脑上已存在的文件夹，不会新建或移动文件夹。' : '任务将在主机上执行。无项目会话使用后端默认工作目录。',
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
