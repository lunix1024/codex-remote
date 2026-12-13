import 'dart:convert';

import 'package:flutter/material.dart';

import '../../api.dart';
import '../theme/remote_theme.dart';

/// 仅当所有文件都具有明确的差异时才汇总，避免把缺失信息显示成零改动。
typedef ChangeCount = ({int added, int removed});

class FilePatch {
  FilePatch._(this.path, this.lines, this.total);
  final String path;
  final List<String> lines;
  final ChangeCount? total;
  String get name => path.isEmpty ? '未知文件' : path.split(RegExp(r'[/\\]')).last;

  /// 统一差异补丁头中的 ---、+++ 描述的是路径。进入 @@ 后即使代码恰好
  /// 以 --- 或 +++ 开头也仍然算改动；新增或删除整份文件时内容没有差异前缀。
  factory FilePatch.fromJson(Json change) {
    final path = change['path']?.toString() ?? '';
    final kind = change['kind'];
    final type = kind is Map ? kind['type'] : kind;
    final diff = change['diff'];
    if (diff is! String || diff.isEmpty) {
      return FilePatch._(path, [
        kind == null ? '未提供文本差异' : readable(kind),
      ], null);
    }
    final raw = const LineSplitter().convert(diff);
    final hunk = raw.indexWhere((line) => line.startsWith('@@'));
    // 要求两个文件头相邻，避免把开头独立的一行 --- 误当成补丁头。
    var header = -1;
    if (hunk < 0) {
      for (var i = 0; i + 1 < raw.length; i++) {
        if (raw[i].startsWith('--- ') && raw[i + 1].startsWith('+++ ')) {
          header = i;
          break;
        }
      }
    }
    final paths = header >= 0;
    if (!paths && hunk < 0 && (type == 'add' || type == 'delete')) {
      final added = type == 'add';
      return FilePatch._(
        path,
        [for (final line in raw) '${added ? '+' : '-'}$line'],
        (added: added ? raw.length : 0, removed: added ? 0 : raw.length),
      );
    }
    final start = hunk >= 0
        ? hunk + 1
        : paths
        ? header + 2
        : 0;
    final lines = raw.sublist(start);
    final added = lines.where((line) => line.startsWith('+')).length;
    final removed = lines.where((line) => line.startsWith('-')).length;
    return FilePatch._(
      path,
      lines.isEmpty ? raw : lines,
      added + removed == 0 ? null : (added: added, removed: removed),
    );
  }

  static ChangeCount? aggregate(List<FilePatch> patches) {
    if (patches.isEmpty) return null;
    int added = 0, removed = 0;
    for (final patch in patches) {
      final stats = patch.total;
      if (stats == null) return null;
      added += stats.added;
      removed += stats.removed;
    }
    return (added: added, removed: removed);
  }
}

/// 加减号同时标识方向，避免仅靠红绿区分。深色模式使用不同的前景色和底色。
Color _ink(BuildContext context, bool plus) {
  return plus
      ? RemoteTheme.success(context)
      : Theme.of(context).colorScheme.error;
}

class ChangeTotals extends StatelessWidget {
  const ChangeTotals({super.key, required this.count});
  final ChangeCount count;
  @override
  Widget build(BuildContext context) => Semantics(
    label: '新增 ${count.added} 行，删除 ${count.removed} 行',
    excludeSemantics: true,
    child: Text.rich(
      TextSpan(
        children: [
          TextSpan(
            text: '+${count.added}',
            style: TextStyle(color: _ink(context, true)),
          ),
          TextSpan(
            text: '  −${count.removed}',
            style: TextStyle(color: _ink(context, false)),
          ),
        ],
      ),
      style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
    ),
  );
}

/// 在完整差异页按需打开对应文件，避免多文件修改让对话页额外堆叠一长列附件。
typedef OpenChangedFile = void Function(BuildContext context, String path);

class FileChangePreview extends StatelessWidget {
  const FileChangePreview({
    super.key,
    required this.patches,
    required this.onOpen,
  });
  final OpenChangedFile onOpen;
  final List<FilePatch> patches;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final patch = patches.first;
    // 只在会话中展开首个改动附近的五行。完整文件列表和长补丁在独立视口中按需渲染。
    final first = patch.lines.indexWhere(
      (line) => line.startsWith('+') || line.startsWith('-'),
    );
    final start = first > 0 ? first - 1 : 0;
    return Material(
      color: scheme.surface,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(13),
        side: BorderSide(color: scheme.outlineVariant),
      ),
      child: InkWell(
        onTap: () => showRemoteSheet<void>(
          context: context,
          builder: (_) => _PatchViewer(patches: patches, onOpen: onOpen),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Ink(
              color: scheme.surfaceContainerLow,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              child: Row(
                children: [
                  Icon(Icons.code_rounded, size: 18, color: scheme.primary),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      patch.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  if (patch.total case final stats?)
                    ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 90),
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        child: ChangeTotals(count: stats),
                      ),
                    ),
                  const SizedBox(width: 8),
                  Icon(
                    Icons.open_in_full_rounded,
                    size: 16,
                    color: scheme.onSurfaceVariant,
                    semanticLabel: '查看全部文件差异',
                  ),
                ],
              ),
            ),
            const SizedBox(height: 6),
            for (final line in patch.lines.skip(start).take(5))
              _PatchLine(line: line, preview: true),
            if (patches.length > 1 || patch.lines.length > 5)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(
                  '查看全部改动 · ${patches.length} 个文件',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: scheme.primary, fontSize: 13),
                ),
              ),
            const SizedBox(height: 6),
          ],
        ),
      ),
    );
  }
}

class _PatchLine extends StatelessWidget {
  const _PatchLine({required this.line, this.preview = false});
  final String line;
  final bool preview;
  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final added = line.startsWith('+');
    final changed = added || line.startsWith('-');
    final color = changed ? _ink(context, added) : scheme.onSurface;
    return ColoredBox(
      color: changed ? color.withValues(alpha: .10) : Colors.transparent,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12),
        child: Text(
          line,
          style: TextStyle(
            fontSize: 13,
            fontFamily: 'monospace',
            height: 1.65,
            color: color,
          ),
          maxLines: preview ? 1 : null,
          overflow: preview ? TextOverflow.ellipsis : null,
        ),
      ),
    );
  }
}

class _PatchViewer extends StatelessWidget {
  const _PatchViewer({required this.patches, required this.onOpen});
  final OpenChangedFile onOpen;
  final List<FilePatch> patches;
  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return SafeArea(
      top: false,
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.only(left: 20, right: 8),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    '文件改动',
                    style: Theme.of(context).textTheme.titleLarge,
                  ),
                ),
                IconButton(
                  tooltip: '关闭',
                  onPressed: () => Navigator.pop(context),
                  icon: const Icon(Icons.close),
                ),
              ],
            ),
          ),
          Expanded(
            child: SelectionArea(
              child: CustomScrollView(
                slivers: [
                  for (final p in patches) ...[
                    SliverToBoxAdapter(
                      child: ColoredBox(
                        color: scheme.surfaceContainerLow,
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 14,
                            vertical: 10,
                          ),
                          child: Row(
                            children: [
                              Expanded(
                                child: Text(
                                  p.path.isEmpty ? p.name : p.path,
                                  style: const TextStyle(
                                    fontFamily: 'monospace',
                                    fontSize: 14,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 8),
                              if (p.total case final stats?)
                                Flexible(
                                  child: FittedBox(
                                    fit: BoxFit.scaleDown,
                                    child: ChangeTotals(count: stats),
                                  ),
                                ),
                              if (p.path.isNotEmpty)
                                IconButton(
                                  tooltip: '查看文件',
                                  onPressed: () => onOpen(context, p.path),
                                  icon: const Icon(
                                    Icons.open_in_new_rounded,
                                    size: 20,
                                  ),
                                ),
                            ],
                          ),
                        ),
                      ),
                    ),
                    SliverList.builder(
                      itemCount: p.lines.length,
                      itemBuilder: (_, index) =>
                          _PatchLine(line: p.lines[index]),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
