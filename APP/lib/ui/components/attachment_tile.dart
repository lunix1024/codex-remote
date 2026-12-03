import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';

import '../../api.dart';
import '../../attachment_content.dart';
import '../../attachments.dart';
import '../../image_preview.dart' show imageSize;
import '../../outgoing_attachment.dart';
import '../../workbench.dart';
import '../motion/remote_motion.dart';
import '../theme/remote_theme.dart';

/// 图片使用固定大小的轻量缩略图，文件使用名称与类型卡片，点击继续沿用完整预览和下载。
class AttachmentTile extends StatefulWidget {
  const AttachmentTile({
    super.key,
    required this.w,
    required this.source,
    required this.onTap,
  });
  final Workbench w;
  final AttachmentSource source;
  final VoidCallback onTap;
  @override
  State<AttachmentTile> createState() => _AttachmentTileState();
}

class _AttachmentTileState extends State<AttachmentTile> {
  Future<FilePayload>? _thumbnail;
  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(covariant AttachmentTile oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.source.path != widget.source.path ||
        oldWidget.source.url != widget.source.url ||
        oldWidget.w.api != widget.w.api) {
      _load();
    }
  }

  void _load() {
    final source = widget.source;
    _thumbnail = null;
    if (!source.image) return;
    if (source.kind == AttachmentKind.local && widget.w.api != null) {
      _thumbnail = localImagePreview(widget.w.api!, source.path!);
    } else if (source.kind == AttachmentKind.data) {
      _thumbnail = () async {
        final bytes = base64Decode(
          source.url!.substring(source.url!.indexOf(',') + 1),
        );
        return compressedPreview(
          FilePayload(
            bytes: bytes,
            mime: source.url!.substring(5, source.url!.indexOf(';')),
            originalSize: bytes.length,
          ),
        );
      }();
      _thumbnail!.ignore();
    }
    // 外网图片保留按需加载，不因聊天卡片进入视口就向外站发送请求。
  }

  @override
  Widget build(BuildContext context) {
    final source = widget.source;
    final scheme = Theme.of(context).colorScheme;
    return SizedBox(
      width: source.image ? 88 : 218,
      height: 88,
      child: Material(
        color: scheme.surfaceContainerHighest.withValues(alpha: .45),
        borderRadius: BorderRadius.circular(16),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: widget.onTap,
          child: source.image
              ? Stack(
                  fit: StackFit.expand,
                  children: [
                    _thumbnail == null
                        ? Icon(
                            source.kind == AttachmentKind.remote
                                ? Icons.cloud_download_outlined
                                : Icons.broken_image_outlined,
                            size: 28,
                            color: scheme.primary,
                          )
                        : FutureBuilder<FilePayload>(
                            future: _thumbnail,
                            builder: (context, snapshot) {
                              if (snapshot.hasData) {
                                return Image.memory(
                                  snapshot.data!.bytes,
                                  fit: BoxFit.cover,
                                  cacheWidth: 180,
                                  errorBuilder: (_, _, _) => const Center(
                                    child: Icon(Icons.broken_image_outlined),
                                  ),
                                );
                              }
                              if (snapshot.hasError) {
                                return const Center(
                                  child: Icon(Icons.broken_image_outlined),
                                );
                              }
                              return const Center(
                                child: SizedBox(
                                  width: 20,
                                  height: 20,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                  ),
                                ),
                              );
                            },
                          ),
                    // 小图保留可点击名称和完整语义，裁切只影响缩略图，点开仍查看原件。
                    Positioned(
                      left: 0,
                      right: 0,
                      bottom: 0,
                      child: ColoredBox(
                        color: scheme.surface.withValues(alpha: .88),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 5,
                            vertical: 3,
                          ),
                          child: Text(
                            source.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: Theme.of(context).textTheme.labelSmall,
                          ),
                        ),
                      ),
                    ),
                  ],
                )
              : FileAttachmentLabel(name: source.name),
        ),
      ),
    );
  }
}

class FileAttachmentLabel extends StatelessWidget {
  const FileAttachmentLabel({super.key, required this.name, this.size});
  final String name;
  final int? size;
  @override
  Widget build(BuildContext context) {
    final type = name.contains('.') ? name.split('.').last.toUpperCase() : '文件';
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.all(12),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 42,
            height: 48,
            decoration: BoxDecoration(
              color: scheme.primaryContainer.withValues(alpha: .65),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Icon(
              type == 'PDF'
                  ? Icons.picture_as_pdf_outlined
                  : Icons.insert_drive_file_outlined,
              color: scheme.primary,
            ),
          ),
          const SizedBox(width: 12),
          Flexible(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  name,
                  maxLines: MediaQuery.textScalerOf(context).scale(14) > 18
                      ? 1
                      : 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontWeight: FontWeight.w600,
                    fontSize: 14,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  '$type${size == null ? '' : ' · ${imageSize(size!)}${size! > largeAttachmentThreshold ? ' · 大文件' : ''}'}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.bodySmall
                      ?.copyWith(color: scheme.onSurfaceVariant),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// 待发送附件只读取手机私有缓存；移除按钮不提交消息，上传期间锁住本轮附件集合。
class DraftAttachmentStrip extends StatelessWidget {
  const DraftAttachmentStrip({super.key, required this.w});
  final Workbench w;
  @override
  Widget build(BuildContext context) {
    // 只调整展示顺序，草稿编号和上传顺序保持原样，图片与文件各自顺序稳定。
    final ordered = [
      ...w.draftAttachments.where((file) => file.image),
      ...w.draftAttachments.where((file) => !file.image),
    ];
    return AttachmentStrip(
      animateChanges: true,
      padding: const EdgeInsets.fromLTRB(8, 8, 8, 4),
      children: [
        for (final file in ordered)
          Stack(
            key: ValueKey(file.id),
            children: [
              Material(
                color: Theme.of(context).colorScheme.surfaceContainerHighest
                    .withValues(alpha: .6),
                borderRadius: BorderRadius.circular(16),
                clipBehavior: Clip.antiAlias,
                child: file.image
                    ? InkWell(
                        onTap: () => _preview(context, file),
                        child: SizedBox(
                          width: 88,
                          height: 88,
                          child: Image.file(
                            File(file.path),
                            fit: BoxFit.cover,
                            cacheWidth: 180,
                            errorBuilder: (_, _, _) => const Center(
                              child: Icon(Icons.broken_image_outlined),
                            ),
                          ),
                        ),
                      )
                    : SizedBox(
                        width: 218,
                        height: 88,
                        child: Padding(
                          padding: const EdgeInsets.only(right: 12),
                          child: FileAttachmentLabel(
                            name: file.name,
                            size: file.size,
                          ),
                        ),
                      ),
              ),
              Positioned(
                right: 0,
                top: 0,
                child: SizedBox(
                  width: 30,
                  height: 30,
                  child: IconButton.filledTonal(
                    padding: EdgeInsets.zero,
                    tooltip: '移除${file.name}',
                    onPressed:
                        w.preparingSend ||
                            w.pending(w.selected?['id'] ?? '') != null
                        ? null
                        : () => w.removeDraftAttachment(file.id),
                    icon: const Icon(Icons.close, size: 18),
                  ),
                ),
              ),
            ],
          ),
      ],
    );
  }

  void _preview(BuildContext context, OutgoingAttachment file) {
    showRemoteDialog<void>(
      context: context,
      builder: (_) => Dialog.fullscreen(
        child: Scaffold(
          appBar: AppBar(
            title: Text(
              file.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          body: Center(
            child: InteractiveViewer(
              maxScale: 6,
              child: Image.file(
                File(file.path),
                errorBuilder: (_, _, _) => const Text('附件缓存已失效，请移除后重新选择。'),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 输入草稿与消息复用同一横向附件栏。宽度填满可用区域，单个附件始终从左侧开始。
/// 只有右侧还有隐藏内容时才显示总数量；滚到末尾移除覆盖层，让最后一个文件完整可见。
class AttachmentStrip extends StatefulWidget {
  const AttachmentStrip({
    super.key,
    required this.children,
    this.padding = EdgeInsets.zero,
    this.animateChanges = false,
  });
  final List<Widget> children;
  final EdgeInsets padding;
  final bool animateChanges;
  @override
  State<AttachmentStrip> createState() => _AttachmentStripState();
}

class _AttachmentStripState extends State<AttachmentStrip> {
  final ScrollController _scroll = ScrollController();
  bool _moreRight = false, _scheduled = false;
  @override
  void initState() {
    super.initState();
    _scroll.addListener(_checkAfterLayout);
  }

  void _checkAfterLayout() {
    if (_scheduled || !mounted) return;
    _scheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scheduled = false;
      if (!mounted ||
          !_scroll.hasClients ||
          !_scroll.position.hasContentDimensions) {
        return;
      }
      final more =
          _scroll.position.maxScrollExtent - _scroll.position.pixels > 1;
      if (_moreRight != more) setState(() => _moreRight = more);
    });
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (widget.children.isEmpty) return const SizedBox.shrink();
    _checkAfterLayout();
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.hasBoundedWidth
            ? constraints.maxWidth
            : MediaQuery.sizeOf(context).width;
        final tiles = [
          for (var index = 0; index < widget.children.length; index++)
            Padding(
              key: widget.children[index].key ?? ValueKey(index),
              padding: EdgeInsets.only(
                right: index < widget.children.length - 1 ? 8 : 0,
              ),
              child: widget.children[index],
            ),
        ];
        return SizedBox(
          width: width,
          height: 88 + widget.padding.vertical,
          child: Stack(
            children: [
              NotificationListener<ScrollMetricsNotification>(
                onNotification: (notification) {
                  if (notification.depth == 0) _checkAfterLayout();
                  return false;
                },
                child: SingleChildScrollView(
                  controller: _scroll,
                  scrollDirection: Axis.horizontal,
                  padding: widget.padding,
                  child: widget.animateChanges
                      ? RemoteItemGroup(axis: Axis.horizontal, children: tiles)
                      : Row(mainAxisSize: MainAxisSize.min, children: tiles),
                ),
              ),
              if (_moreRight)
                Positioned(
                  right: 0,
                  top: widget.padding.top,
                  bottom: widget.padding.bottom,
                  child: Center(
                    child: Tooltip(
                      message: '共 ${widget.children.length} 个附件，向左滑动查看',
                      child: Material(
                        color: Theme.of(context).colorScheme.primaryContainer
                            .withValues(alpha: .97),
                        borderRadius: BorderRadius.circular(24),
                        child: InkWell(
                          borderRadius: BorderRadius.circular(24),
                          onTap: () {
                            final offset = (_scroll.offset + width * .75).clamp(
                              0.0,
                              _scroll.position.maxScrollExtent,
                            );
                            if (MediaQuery.disableAnimationsOf(context)) {
                              _scroll.jumpTo(offset);
                            } else {
                              _scroll.animateTo(
                                offset,
                                duration: RemoteMotion.content,
                                curve: RemoteMotion.curve,
                              );
                            }
                          },
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 8,
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text(
                                  '${widget.children.length}',
                                  style: Theme.of(context)
                                      .textTheme
                                      .labelMedium,
                                ),
                                const Icon(Icons.chevron_right, size: 16),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        );
      },
    );
  }
}
