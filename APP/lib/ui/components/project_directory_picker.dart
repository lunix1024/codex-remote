import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;

import '../../api.dart';

/// 安卓默认按 POSIX 解释路径，这里必须按照主机的分隔符取父目录和末级名称。
p.Context hostPaths(String path) => path.startsWith('/') ? p.posix : p.windows;

/// 一次只读取一层。路径输入是草稿，只有主机确认后的规范路径才能被选中。
class ProjectDirectoryPicker extends StatefulWidget {
  const ProjectDirectoryPicker({
    super.key,
    required this.initial,
    required this.load,
    required this.close,
  });
  final String initial;
  final Future<Json> Function(String) load;
  final ValueChanged<String?> close;

  @override
  State<ProjectDirectoryPicker> createState() => _ProjectDirectoryPickerState();
}

class _ProjectDirectoryPickerState extends State<ProjectDirectoryPicker> {
  final _address = TextEditingController();
  final _search = TextEditingController();
  final _scroll = ScrollController();
  String _path = '', _parent = '', _error = '';
  List<String> _entries = [];
  bool _loading = false;
  int _request = 0;

  @override
  void initState() {
    super.initState();
    _open(widget.initial);
  }

  @override
  void dispose() {
    _address.dispose();
    _search.dispose();
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _open(String input) async {
    final request = ++_request;
    _address.text = input;
    _search.clear();
    setState(() {
      _loading = true;
      _error = '';
    });
    try {
      final result = await widget.load(input);
      // 用户可以在加载过程中返回磁盘列表，旧请求不能覆盖新的选择。
      if (!mounted || request != _request) return;
      _path = result['path'] as String;
      _parent = result['parent'] as String? ?? '';
      _entries = List<String>.from(result['directories']);
      _address.text = _path;
      if (_scroll.hasClients) _scroll.jumpTo(0);
    } catch (error) {
      if (!mounted || request != _request) return;
      _error = error is ApiException ? error.message : '未能读取目录，请检查主机连接。';
    } finally {
      if (mounted && request == _request) setState(() => _loading = false);
    }
  }

  void _go(String path) {
    FocusScope.of(context).unfocus();
    // macOS 文件夹名可以以空格结尾，裁掉它可能打开另一个同名目录。
    _open(path.startsWith('/') ? path : path.trim());
  }

  @override
  Widget build(BuildContext context) {
    final query = _search.text.trim().toLowerCase();
    final entries = query.isEmpty
        ? _entries
        : _entries.where((name) => name.toLowerCase().contains(query)).toList();
    final ready = !_loading && _error.isEmpty;
    final canSelect = ready && _parent.isNotEmpty && _address.text == _path;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
      child: Column(
        children: [
          Row(
            children: [
              IconButton(
                tooltip: '返回',
                onPressed: () => widget.close(null),
                icon: const Icon(Icons.arrow_back_rounded),
              ),
              Expanded(
                child: Text(
                  '选择电脑文件夹',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.titleLarge,
                ),
              ),
              IconButton(
                tooltip: '我的电脑',
                onPressed: () => _go(''),
                icon: const Icon(Icons.computer_rounded),
              ),
            ],
          ),
          Expanded(
            child: CustomScrollView(
              controller: _scroll,
              keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
              slivers: [
                SliverToBoxAdapter(
                  child: Column(
                    children: [
                      const SizedBox(height: 8),
                      TextField(
                        controller: _address,
                        readOnly: _loading,
                        textInputAction: TextInputAction.go,
                        autocorrect: false,
                        enableSuggestions: false,
                        onChanged: (_) => setState(() {}),
                        onSubmitted: _go,
                        decoration: InputDecoration(
                          hintText: '输入或粘贴电脑路径',
                          suffixIcon: IconButton(
                            tooltip: '前往',
                            onPressed: _loading
                                ? null
                                : () => _go(_address.text),
                            icon: const Icon(Icons.arrow_forward_rounded),
                          ),
                        ),
                      ),
                      const SizedBox(height: 10),
                      if (_loading)
                        const LinearProgressIndicator()
                      else if (_error.isNotEmpty) ...[
                        Text(
                          _error,
                          style: TextStyle(
                            color: Theme.of(context).colorScheme.error,
                          ),
                        ),
                        TextButton(
                          onPressed: () => _go(_address.text),
                          child: const Text('重试'),
                        ),
                      ] else if (_path.isEmpty)
                        const ListTile(
                          leading: Icon(Icons.computer_rounded),
                          title: Text('我的电脑'),
                        )
                      else ...[
                        TextField(
                          controller: _search,
                          onChanged: (_) => setState(() {}),
                          decoration: const InputDecoration(
                            hintText: '搜索当前目录',
                            prefixIcon: Icon(Icons.search_rounded),
                          ),
                        ),
                        ListTile(
                          leading: const Icon(
                            Icons.drive_folder_upload_outlined,
                          ),
                          title: const Text('返回上一级'),
                          onTap: () => _go(_parent),
                        ),
                      ],
                      if (ready && entries.isEmpty)
                        Text(
                          query.isNotEmpty
                              ? '没有匹配的文件夹'
                              : _path.isEmpty
                              ? '没有可用磁盘'
                              : '没有子文件夹',
                        ),
                    ],
                  ),
                ),
                if (ready)
                  SliverList.builder(
                    itemCount: entries.length,
                    itemBuilder: (context, index) {
                      final name = entries[index];
                      final path = _path.isEmpty
                          ? name
                          : hostPaths(_path).join(_path, name);
                      return ListTile(
                        leading: Icon(
                          _path.isEmpty
                              ? Icons.storage_rounded
                              : Icons.folder_outlined,
                          color: Theme.of(context).colorScheme.primary,
                        ),
                        title: Text(name),
                        trailing: const Icon(Icons.chevron_right),
                        onTap: () => _go(path),
                      );
                    },
                  ),
              ],
            ),
          ),
          if (ready && _path.isNotEmpty)
            Text(
              _path,
              textDirection: TextDirection.ltr,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.bodySmall,
            ),
          const SizedBox(height: 8),
          SizedBox(
            width: double.infinity,
            child: FilledButton(
              onPressed: canSelect ? () => widget.close(_path) : null,
              child: const Text('选择此文件夹'),
            ),
          ),
        ],
      ),
    );
  }
}
