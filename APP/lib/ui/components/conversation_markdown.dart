import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:markdown/markdown.dart' as md;

import '../theme/remote_theme.dart';

/// Markdown 在使用 IntrinsicColumnWidth 时会为表格单独创建横向滚动区域。
/// 短列按内容取宽，长段落在一列内折行，避免一条路径撑出几千像素的空白。
class _ReadingColumn extends IntrinsicColumnWidth {
  const _ReadingColumn(this.limit);
  final double limit;

  @override
  double maxIntrinsicWidth(Iterable<RenderBox> cells, double containerWidth) =>
      math.min(
        limit,
        super.maxIntrinsicWidth(cells, containerWidth).ceilToDouble(),
      );

  @override
  double minIntrinsicWidth(Iterable<RenderBox> cells, double containerWidth) =>
      math.min(limit, super.minIntrinsicWidth(cells, containerWidth));
}

MarkdownStyleSheet conversationStyle(BuildContext context) {
  final theme = Theme.of(context);
  final colors = theme.colorScheme;
  TextStyle heading(double size) => theme.textTheme.titleMedium!.copyWith(
    fontSize: size,
    height: 1.4,
    fontWeight: RemoteTheme.emphasis,
  );
  final body = theme.textTheme.bodyLarge!.copyWith(height: 1.65);
  final cell = theme.textTheme.bodyMedium!.copyWith(height: 1.45);
  final line = BorderSide(color: colors.outlineVariant);
  return MarkdownStyleSheet.fromTheme(theme).copyWith(
    p: body,
    strong: TextStyle(fontWeight: RemoteTheme.emphasis),
    h1: heading(22),
    h2: heading(19),
    h3: heading(16),
    h4: heading(15),
    h5: heading(15),
    h6: heading(15),
    h1Padding: const EdgeInsets.only(top: 6),
    h2Padding: const EdgeInsets.only(top: 10),
    h3Padding: const EdgeInsets.only(top: 6),
    blockSpacing: 10,
    listIndent: 18,
    tableHead: cell.copyWith(fontWeight: RemoteTheme.emphasis),
    tableBody: cell,
    tableHeadAlign: TextAlign.left,
    tableHeadCellsDecoration: BoxDecoration(color: colors.surfaceContainerLow),
    tableColumnWidth: _ReadingColumn(
      (MediaQuery.sizeOf(context).width * .63).clamp(180, 340),
    ),
    tableBorder: TableBorder(horizontalInside: line, bottom: line),
    tableCellsPadding: const EdgeInsets.symmetric(horizontal: 8, vertical: 10),
    tablePadding: const EdgeInsets.only(bottom: 8),
    tableScrollbarThumbVisibility: true,
    horizontalRuleDecoration: BoxDecoration(border: Border(top: line)),
    blockquote: body.copyWith(color: colors.onSurfaceVariant),
    blockquotePadding: const EdgeInsets.only(left: 12, top: 2, bottom: 2),
    blockquoteDecoration: BoxDecoration(
      border: Border(left: line.copyWith(width: 2)),
    ),
    code: RemoteTheme.code(
      13,
      color: colors.onSurface,
    ).copyWith(backgroundColor: colors.surfaceContainerLow),
    codeblockDecoration: BoxDecoration(
      color: colors.surfaceContainerLow,
      borderRadius: BorderRadius.circular(10),
    ),
  );
}

/// 只替换围栏代码块，行内代码、链接、图片及表格仍由原解析器处理。
class ConversationCodeBuilder extends MarkdownElementBuilder {
  @override
  Widget visitElementAfterWithContext(
    BuildContext context,
    md.Element element,
    TextStyle? preferredStyle,
    TextStyle? parentStyle,
  ) {
    final code = element.children?.whereType<md.Element>().firstOrNull;
    final language =
        code?.attributes['class']?.replaceFirst('language-', '') ?? '';
    // 只移除解析器附加的末尾换行，保留字符图左边的空格和用户输入的空行。
    final text = element.textContent.replaceFirst(RegExp(r'\n$'), '');
    return _CodeBlock(text: text, language: language);
  }
}

class _CodeBlock extends StatefulWidget {
  const _CodeBlock({required this.text, required this.language});
  final String text, language;
  @override
  State<_CodeBlock> createState() => _CodeBlockState();
}

class _CodeBlockState extends State<_CodeBlock> {
  final _scroll = ScrollController();
  Timer? _reset;
  bool _copied = false;

  @override
  void dispose() {
    _reset?.cancel();
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _copy() async {
    final text = widget.text;
    try {
      await Clipboard.setData(ClipboardData(text: text));
    } on PlatformException {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('复制失败，请长按选择代码。')));
      }
      return;
    }
    // 流式生成时内容可能已更新，旧剪贴板回执不能把新代码标为已复制。
    if (!mounted || widget.text != text) return;
    _reset?.cancel();
    setState(() => _copied = true);
    _reset = Timer(
      const Duration(seconds: 2),
      () => setState(() => _copied = false),
    );
  }

  @override
  void didUpdateWidget(_CodeBlock oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.text != oldWidget.text) _copied = false;
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final language = switch (widget.language.toLowerCase()) {
      'text' || 'plaintext' => '文本',
      '' => '代码',
      'ts' || 'typescript' => 'TypeScript',
      'js' || 'javascript' => 'JavaScript',
      'json' => 'JSON',
      'dart' => 'Dart',
      'rust' => 'Rust',
      _ => widget.language,
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.only(left: 14, right: 4),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  language,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.labelMedium
                      ?.copyWith(color: colors.onSurfaceVariant),
                ),
              ),
              IconButton(
                tooltip: _copied ? '已复制' : '复制代码',
                onPressed: _copy,
                iconSize: 17,
                color: _copied
                    ? RemoteTheme.success(context)
                    : colors.onSurfaceVariant,
                icon: Icon(_copied ? Icons.check_rounded : Icons.copy_outlined),
              ),
            ],
          ),
        ),
        Scrollbar(
          controller: _scroll,
          thumbVisibility: true,
          child: SingleChildScrollView(
            controller: _scroll,
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.fromLTRB(14, 0, 14, 16),
            child: SelectableText(
              widget.text,
              style: RemoteTheme.code(13, color: colors.onSurface, height: 1.55)
                  .copyWith(
                    // 手机上等宽字体通常不含中文，沿用当前正文的回退字形。
                    fontFamilyFallback: RemoteTheme.isWindows
                        ? null
                        : [?Theme.of(context).textTheme.bodyLarge?.fontFamily],
                  ),
            ),
          ),
        ),
      ],
    );
  }
}

/// 标题由原解析器排版，链接、行内代码和加粗均保持可选。用解析器生成的
/// Padding 标识实际标题位置，目录无需重扫 Markdown，也不会误收代码中的 #。
class HeadingInset extends EdgeInsets {
  const HeadingInset(this.title, this.level)
    : super.only(top: level == 2 ? 10 : 6);
  final String title;
  final int level;
}

class ConversationHeadingBuilder extends MarkdownPaddingBuilder {
  late HeadingInset _inset;
  @override
  void visitElementBefore(md.Element element) {
    _inset = HeadingInset(
      element.textContent,
      int.parse(element.tag.substring(1)),
    );
  }

  @override
  EdgeInsets getPadding() => _inset;
}
