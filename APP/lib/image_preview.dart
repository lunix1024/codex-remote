import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image/image.dart' as img;

import 'api.dart';
import 'attachments.dart';
import 'attachment_download.dart';
import 'workbench.dart';

const imagePreviewThreshold = 500 * 1024;

/// 大图在后台 isolate 生成 JPEG 预览，避免聊天主线程在解码、缩放时停顿。
/// 这里只处理已到达手机的内联/网络图片或旧后端响应，主机文件优先由新版服务端压缩。
Future<FilePayload> compressedPreview(FilePayload original) async {
  if (original.bytes.length <= imagePreviewThreshold) return original;
  final bytes = await compute(_compressImage, original.bytes);
  return FilePayload(
    bytes: bytes,
    mime: 'image/jpeg',
    originalSize: original.originalSize,
    compressed: true,
  );
}

Uint8List _compressImage(Uint8List bytes) {
  final decoded = img.decodeImage(bytes, frame: 0);
  if (decoded == null) throw const FormatException('图片格式无法识别');
  final oriented = img.bakeOrientation(decoded);
  final ratio =
      (1600 /
              (oriented.width > oriented.height
                  ? oriented.width
                  : oriented.height))
          .clamp(0.0, 1.0);
  var thumb = ratio < 1
      ? img.copyResize(
          oriented,
          width: (oriented.width * ratio).round().clamp(1, 1600),
          height: (oriented.height * ratio).round().clamp(1, 1600),
        )
      : oriented;
  // JPEG 预览使用白底承接透明区域；原始文件始终保留原格式、透明度与动画。
  final background = img.Image(width: thumb.width, height: thumb.height)
    ..clear(img.ColorRgb8(255, 255, 255));
  thumb = img.compositeImage(background, thumb);
  var result = img.encodeJpg(thumb, quality: 80);
  while (result.length > imagePreviewThreshold &&
      (thumb.width > 320 || thumb.height > 320)) {
    thumb = img.copyResize(
      thumb,
      width: (thumb.width * .75).round().clamp(1, 1600),
      height: (thumb.height * .75).round().clamp(1, 1600),
    );
    result = img.encodeJpg(thumb, quality: 70);
  }
  return result;
}

String imageSize(int size) => size < 1024 * 1024
    ? '${(size / 1024).ceil()} KB'
    : '${(size / (1024 * 1024)).toStringAsFixed(1)} MB';

/// 请求在弹窗组件挂载后启动并由 FutureBuilder 接管，错误不会先于监听器泄漏为未处理异常。
class AttachmentPreview extends StatefulWidget {
  const AttachmentPreview({super.key, required this.w, required this.source});
  final Workbench w;
  final AttachmentSource source;
  @override
  State<AttachmentPreview> createState() => _AttachmentPreviewState();
}

class _AttachmentPreviewState extends State<AttachmentPreview> {
  Future<FilePayload>? _future;
  FilePayload? _preview, _original;
  bool _showOriginal = false;
  bool _downloading = false;
  @override
  void initState() {
    super.initState();
    if (widget.source.kind != AttachmentKind.unavailable) {
      _future = _watch(_loadPreview());
    }
  }

  Future<FilePayload> _loadOriginal() async {
    if (_original != null) return _original!;
    final source = widget.source;
    if (source.kind == AttachmentKind.local) {
      final api = widget.w.api;
      if (api == null) throw ApiException('主机连接不可用，请关闭预览后重新连接。');
      _original = await api.file(source.path!);
    } else if (source.kind == AttachmentKind.data) {
      final bytes = base64Decode(
        source.url!.substring(source.url!.indexOf(',') + 1),
      );
      _original = FilePayload(
        bytes: bytes,
        mime: source.url!.substring(5, source.url!.indexOf(';')),
        originalSize: bytes.length,
      );
    } else if (source.kind == AttachmentKind.remote) {
      _original = await RemoteApi.remoteImage(source.url!);
    } else {
      throw ApiException(source.reason ?? '附件不可用');
    }
    return _original!;
  }

  Future<FilePayload> _loadPreview() async {
    FilePayload file;
    if (widget.source.kind == AttachmentKind.local) {
      final api = widget.w.api;
      if (api == null) throw ApiException('主机连接不可用，请关闭预览后重新连接。');
      // 原图仅在明确点击后请求；文本仍经相同只读接口，服务端不会改变文本正文。
      file = await api.file(widget.source.path!, preview: true);
    } else {
      file = await _loadOriginal();
    }
    if (file.mime.startsWith('image/') && !file.compressed) {
      _original = file;
      file = await compressedPreview(file);
    }
    _preview = file;
    return file;
  }

  // 在点击回调到下一帧构建之间也监听错误；FutureBuilder 仍会收到同一个错误并展示恢复入口。
  Future<FilePayload> _watch(Future<FilePayload> future) {
    future.ignore();
    return future;
  }

  void _originalView() {
    setState(() {
      _showOriginal = true;
      _future = _watch(_loadOriginal());
    });
  }

  void _previewView() {
    setState(() {
      _showOriginal = false;
      _future = _watch(
        _preview != null ? Future.value(_preview!) : _loadPreview(),
      );
    });
  }

  void _retry() {
    setState(() {
      _original = null;
      _future = _watch(_showOriginal ? _loadOriginal() : _loadPreview());
    });
  }

  /// 下载始终重新读取主机原文件；PDF 等不支持预览时，下载按钮依然可用。
  /// 保存选择器的取消是正常退出，不重发请求，也不伪报“下载成功”。
  Future<void> _download() async {
    if (_downloading) return;
    setState(() => _downloading = true);
    try {
      final source = widget.source;
      FilePayload original;
      if (source.kind == AttachmentKind.local) {
        final api = widget.w.api;
        if (api == null) throw ApiException('主机连接不可用，请重新连接后下载。');
        original = await api.file(source.path!, download: true);
      } else {
        original = await _loadOriginal();
      }
      if (!mounted) return;
      final saved = await AttachmentDownload.save(source, original);
      if (!mounted || !saved) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('已保存到所选位置')));
    } catch (error) {
      if (!mounted) return;
      final message =
          error is ApiException &&
              error.status == 400 &&
              error.message.contains('仅支持预览')
          ? '主机版本不支持下载，请更新主机程序后重试。'
          : error is PlatformException
          ? '下载失败：${error.message ?? '无法保存，请重试。'}'
          : error is MissingPluginException
          ? '当前平台暂不支持保存附件。'
          : '下载失败：$error';
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(message)));
    } finally {
      if (mounted) setState(() => _downloading = false);
    }
  }

  @override
  Widget build(BuildContext context) => Dialog.fullscreen(
    child: Scaffold(
      appBar: AppBar(
        title: Text(
          // Markdown 展示标签可能仍带 URL 编码；主机附件用已解析路径的真实文件名。
          widget.source.kind == AttachmentKind.local
              ? attachmentName(widget.source.path!)
              : widget.source.name,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        actions: [
          if (widget.source.kind != AttachmentKind.unavailable)
            TextButton.icon(
              onPressed: _downloading ? null : _download,
              icon: _downloading
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.download_outlined),
              label: Text(_downloading ? '正在下载…' : '下载'),
            ),
          const SizedBox(width: 8),
        ],
      ),
      body: widget.source.kind == AttachmentKind.unavailable
          ? Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Text(widget.source.reason ?? '附件不可用'),
              ),
            )
          : FutureBuilder<FilePayload>(
              future: _future,
              builder: (context, snapshot) {
                // FutureBuilder 在新请求等待期间保留旧结果，不能显示旧错误或将旧预览标成原图。
                if (snapshot.connectionState != ConnectionState.done) {
                  return _loading();
                }
                if (snapshot.hasError) {
                  return Center(
                    child: Padding(
                      padding: const EdgeInsets.all(24),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text('无法预览：${snapshot.error}'),
                          const SizedBox(height: 16),
                          Wrap(
                            spacing: 8,
                            children: [
                              OutlinedButton(
                                onPressed: _retry,
                                child: const Text('重试'),
                              ),
                              if (_preview?.compressed == true && _showOriginal)
                                TextButton(
                                  onPressed: _previewView,
                                  child: const Text('返回压缩图'),
                                )
                              else if (widget.source.image && !_showOriginal)
                                TextButton(
                                  onPressed: _originalView,
                                  child: const Text('查看原图'),
                                ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  );
                }
                if (!snapshot.hasData) return _loading();
                final file = snapshot.data!;
                if (file.mime.startsWith('image/')) {
                  return Column(
                    children: [
                      Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 16,
                          vertical: 8,
                        ),
                        child: Row(
                          children: [
                            Expanded(
                              child: Text(
                                '${file.compressed && !_showOriginal ? '压缩预览' : '原图'} · ${imageSize(file.bytes.length)}',
                                style: Theme.of(context).textTheme.bodySmall,
                              ),
                            ),
                            if (!_showOriginal && file.compressed)
                              TextButton(
                                onPressed: _originalView,
                                child: Text(
                                  '查看原图（${imageSize(file.originalSize)}）',
                                ),
                              ),
                            if (_showOriginal && _preview?.compressed == true)
                              TextButton(
                                onPressed: _previewView,
                                child: const Text('返回压缩图'),
                              ),
                          ],
                        ),
                      ),
                      Expanded(
                        child: Center(
                          child: InteractiveViewer(
                            key: ValueKey(_showOriginal),
                            maxScale: 6,
                            child: Image.memory(
                              file.bytes,
                              errorBuilder: (_, _, _) => const Text('图片格式无法识别'),
                            ),
                          ),
                        ),
                      ),
                    ],
                  );
                }
                if (file.mime.startsWith('text/')) {
                  return SingleChildScrollView(
                    padding: const EdgeInsets.all(20),
                    child: SelectableText(
                      utf8.decode(file.bytes),
                      style: const TextStyle(
                        fontFamily: 'monospace',
                        fontSize: 13,
                      ),
                    ),
                  );
                }
                return const Center(child: Text('此文件格式暂不支持预览。'));
              },
            ),
    ),
  );

  Widget _loading() => Center(
    child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        const CircularProgressIndicator(),
        const SizedBox(height: 16),
        Text(_showOriginal ? '正在读取原图…' : '正在读取附件…'),
      ],
    ),
  );
}
