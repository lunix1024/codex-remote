import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'api.dart';
import 'attachment_content.dart';
export 'attachment_content.dart' show compressedPreview, imagePreviewThreshold;
import 'attachments.dart';
import 'attachment_download.dart';

import 'package:url_launcher/url_launcher.dart';

import 'attachment_actions.dart';
import 'outgoing_attachment.dart' show largeAttachmentThreshold;
import 'workbench.dart';
import 'ui/motion/remote_motion.dart';
import 'ui/theme/remote_theme.dart';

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
  bool _opening = false;
  bool _sourceVisible = false;
  int? _size;
  int _received = 0;
  int? _total;
  bool _choosing = false;
  String get _name => widget.source.kind == AttachmentKind.local
      ? attachmentName(widget.source.path!)
      : widget.source.name;

  // 只认主机文件真实后缀。外部链接和聊天展示名不能触发浏览器预览授权。
  bool get _html =>
      widget.source.kind == AttachmentKind.local &&
      RegExp(r'\.html?$', caseSensitive: false).hasMatch(widget.source.path!);
  @override
  void initState() {
    super.initState();
    if (_html) {
      _readSize();
    } else if (widget.source.kind != AttachmentKind.unavailable) {
      _future = _watch(_loadPreview());
    }
  }

  Future<void> _readSize() async {
    final api = widget.w.api;
    if (api == null) return;
    try {
      final info = await api.json(
        '/api/files/info?${Uri(queryParameters: {'path': widget.source.path!}).query}',
      );
      final size = info['size'];
      if (mounted && widget.w.api == api && size is int && size >= 0) {
        setState(() => _size = size);
      }
    } catch (_) {
      // 元数据失败不阻塞手动操作。打开和下载时，主机仍会重新检查权限和大小。
    }
  }

  Future<void> _openBrowser() async {
    if (_opening || _downloading || !_html) return;
    setState(() {
      _opening = true;
    });
    final api = widget.w.api;
    try {
      if (api == null) throw ApiException('主机连接不可用，请重新连接。');
      final data = await api.json(
        '/api/files/preview',
        body: {'path': widget.source.path!},
      );
      if (!mounted || widget.w.api != api) return;
      final ticket = data['ticket'];
      // 只允许主机返回固定长度的随机票据，绝不打开响应中指定的任意网址或携带登录 Cookie。
      if (ticket is! String ||
          ticket.length != 43 ||
          !RegExp(r'^[A-Za-z0-9_-]+$').hasMatch(ticket)) {
        throw ApiException('主机没有返回有效的预览凭据，请更新主机后重试。');
      }
      final uri = api.base
          .resolve('/api/files/preview')
          .replace(fragment: ticket);
      if (!await launchUrl(uri, mode: LaunchMode.externalApplication)) {
        throw ApiException('无法打开浏览器，请检查默认浏览器设置。');
      }
    } catch (error) {
      if (!mounted) return;
      // 启动器异常可能包含带票据的 URL，不能直接回显。
      final message = error is ApiException
          ? error.status == 404
                ? '请确认文件仍存在，并将主机更新到支持网页预览的版本。'
                : error.message
          : '无法打开网页，请检查网络和默认浏览器。';
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(message)));
    } finally {
      if (mounted) setState(() => _opening = false);
    }
  }

  // HTML 源码在同一个附件页内切换，底部浏览器预览和下载入口不随内容变化。
  void _toggleSource() {
    setState(() {
      _sourceVisible = !_sourceVisible;
      _future = _sourceVisible
          ? _watch(_preview == null ? _loadPreview() : Future.value(_preview!))
          : null;
    });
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
      try {
        file = widget.source.image
            ? await localImagePreview(api, widget.source.path!)
            : await api.file(widget.source.path!, preview: true);
      } on ApiException catch (error) {
        // 不支持的文档没有正文回执，仅补取大小，不自动请求原件。
        if (mounted && !_html && (error.status == 413 || error.status == 415)) {
          _readSize();
        }
        rethrow;
      }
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
    if (widget.source.kind == AttachmentKind.local && widget.w.api != null) {
      forgetLocalImagePreview(widget.w.api!, widget.source.path!);
    }
    setState(() {
      _original = null;
      _future = _watch(_showOriginal ? _loadOriginal() : _loadPreview());
    });
  }

  /// 下载始终重新读取主机原文件；PDF 等不支持预览时，下载按钮依然可用。
  /// 保存选择器的取消是正常退出，不重发请求，也不伪报“下载成功”。
  Future<bool> _confirmDownload(int size) async {
    if (size <= largeAttachmentThreshold) return true;
    if (!mounted) return false;
    return await showRemoteDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
            title: const Text('下载大文件？'),
            content: Text(
              '文件大小为 ${attachmentBytes(size)}，超过 20 MiB。下载会占用流量和设备存储空间，是否继续？',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: const Text('取消'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(context, true),
                child: const Text('继续下载'),
              ),
            ],
          ),
        ) ??
        false;
  }

  void _report(int received, int? total) {
    if (!mounted || !_downloading || _choosing) return;
    setState(() {
      _received = received;
      _total = total;
    });
  }

  // 系统另存为是独立阶段。已接收全部字节并不代表用户选了位置或保存成功。
  void _choose(int bytes) {
    setState(() {
      _choosing = true;
      _received = bytes;
      _total = bytes;
    });
  }

  Future<void> _download() async {
    if (_downloading || _opening) return;
    setState(() {
      _downloading = true;
      _choosing = false;
      _received = 0;
      _total = _size ?? _preview?.originalSize;
    });
    String? cached;
    try {
      final source = widget.source;
      bool saved;
      if (source.kind == AttachmentKind.local) {
        final api = widget.w.api;
        if (api == null) throw ApiException('主机连接不可用，请重新连接后下载。');
        // 先只查询大小；用户取消时不请求正文、不创建临时文件、不打开保存选择器。
        final info = await api.json(
          '/api/files/info?${Uri(queryParameters: {'path': source.path!}).query}',
        );
        final size = info['size'];
        if (size is! int || size < 0) {
          throw ApiException('主机未返回有效文件大小，请更新主机后重试。');
        }
        if (!mounted || !await _confirmDownload(size)) return;
        if (!mounted) return;
        _report(0, size);
        cached = await AttachmentDownload.createCache();
        await api.downloadFile(
          source.path!,
          cached,
          confirmedSize: size > largeAttachmentThreshold ? size : null,
          expectedSize: size,
          onProgress: _report,
        );
        if (!mounted) return;
        _choose(size);
        saved = await AttachmentDownload.saveFile(source, cached);
      } else {
        // 内联/外网图片可能已经为预览读到内存，保存前仍按真实原件大小二次确认。
        final original = await _loadOriginal();
        if (!mounted || !await _confirmDownload(original.bytes.length)) return;
        if (!mounted) return;
        _choose(original.bytes.length);
        saved = await AttachmentDownload.save(source, original);
      }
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
      if (cached != null) await AttachmentDownload.releaseCache(cached);
    }
  }

  /// 名称取真实文件名，大小以原件为准。等待原图期间不把旧的预览标记成原图。
  String _metadata(FilePayload? file) {
    final suffix = RegExp(r'\.([a-zA-Z0-9]{1,12})$')
        .firstMatch(_name)
        ?.group(1)
        ?.toUpperCase();
    final size = _preview?.originalSize ?? file?.originalSize ?? _size;
    return [
      if (_html)
        'HTML 网页'
      else if (file?.mime.startsWith('image/') == true)
        file!.compressed ? '压缩预览' : '原图'
      else
        suffix ?? (widget.source.image ? '图片' : '文件'),
      if (size != null) attachmentBytes(size),
    ].join(' · ');
  }

  @override
  Widget build(BuildContext context) => Dialog.fullscreen(
    child: FutureBuilder<FilePayload>(
      future: _future,
      builder: (context, snapshot) {
        final ready = snapshot.connectionState == ConnectionState.done;
        final file = ready ? snapshot.data : null;
        final error = ready ? snapshot.error : null;
        final unavailable = widget.source.kind == AttachmentKind.unavailable;
        final status = error is ApiException ? error.status : null;
        final fixedLimit = status == 413 || status == 415;
        final busy =
            _opening ||
            _downloading ||
            snapshot.connectionState == ConnectionState.waiting;
        // 预览、切换与重试互斥。无论哪种文件，只有一个原件下载按钮。
        final web = _html && (_size ?? 0) <= largeAttachmentThreshold;
        final original =
            !_html &&
            !_showOriginal &&
            !fixedLimit &&
            (file?.compressed == true ||
                (error != null && widget.source.image));
        final back = _showOriginal && _preview?.compressed == true;
        final retry = error != null && !fixedLimit && !_html;
        return Scaffold(
          appBar: AppBar(
            centerTitle: true,
            toolbarHeight: 68,
            title: Column(
              children: [
                Text(_name, maxLines: 1, overflow: TextOverflow.ellipsis),
                Text(
                  _metadata(file),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
          body: RemoteEntrance(
            identity: (ready, snapshot.hasError, _showOriginal, _sourceVisible),
            offset: 4,
            child: _previewContent(file, error, status),
          ),
          bottomNavigationBar: unavailable
              ? null
              : AttachmentActions(
                  busy: busy,
                  downloading: _downloading,
                  choosing: _choosing,
                  received: _received,
                  total: _total,
                  download: _download,
                  primary: web
                      ? (_opening ? '正在准备网页…' : '在浏览器中预览')
                      : original
                      ? '查看原图'
                      : back
                      ? '返回压缩图'
                      : retry
                      ? '重试'
                      : null,
                  primaryIcon: web
                      ? Icons.open_in_new_rounded
                      : retry && !original && !back
                      ? Icons.refresh
                      : Icons.image_outlined,
                  onPrimary: web
                      ? _openBrowser
                      : original
                      ? _originalView
                      : back
                      ? _previewView
                      : _retry,
                  extra: web && _size != null && _size! <= 1024 * 1024
                      ? (_sourceVisible ? '收起源码' : '查看源码')
                      : retry && (original || back)
                      ? '重试'
                      : null,
                  onExtra: web ? _toggleSource : _retry,
                ),
        );
      },
    ),
  );

  Widget _previewContent(FilePayload? file, Object? error, int? status) {
    if (widget.source.kind == AttachmentKind.unavailable) {
      return AttachmentMessage(
        title: '附件不可用',
        message: widget.source.reason ?? '无法读取此附件。',
      );
    }
    if (_html && !_sourceVisible) {
      final tooLarge = (_size ?? 0) > largeAttachmentThreshold;
      return AttachmentMessage(
        icon: Icons.code_rounded,
        title: tooLarge ? '网页超过预览限制' : '网页预览',
        message: tooLarge
            ? '网页超过 20 MiB，请下载后查看。'
            : '在系统浏览器中打开此网页，无需保存文件。仅加载网页内嵌的资源。',
      );
    }
    if (error != null) {
      if (status == 415) {
        final pdf = _name.toLowerCase().endsWith('.pdf');
        return AttachmentMessage(
          icon: pdf
              ? Icons.picture_as_pdf_outlined
              : Icons.insert_drive_file_outlined,
          title: pdf ? 'PDF 暂不支持预览' : '此格式暂不支持预览',
          message: '下载原件后，可用设备上的其他应用打开。',
        );
      }
      if (status == 413) {
        return const AttachmentMessage(
          title: '文件超过预览限制',
          message: '文本最多预览 1 MiB，图片最多预览 20 MiB。请下载原件后查看。',
        );
      }
      return AttachmentMessage(
        icon: Icons.error_outline,
        title: '无法预览',
        message: error.toString(),
      );
    }
    if (file == null) {
      return Center(
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const CircularProgressIndicator(),
              const SizedBox(height: 16),
              Text(_showOriginal ? '正在读取原图…' : '正在读取附件…'),
            ],
          ),
        ),
      );
    }
    if (file.mime.startsWith('image/')) {
      return Center(
        child: InteractiveViewer(
          key: ValueKey(_showOriginal),
          maxScale: 6,
          child: Image.memory(
            file.bytes,
            errorBuilder: (_, _, _) => const AttachmentMessage(
              title: '图片格式无法识别',
              message: '可下载原件后查看。',
            ),
          ),
        ),
      );
    }
    if (file.mime.startsWith('text/')) {
      if (file.bytes.isEmpty) {
        return const AttachmentMessage(title: '文件为空', message: '此文件没有文本内容。');
      }
      return SingleChildScrollView(
        padding: const EdgeInsets.all(20),
        child: SelectableText(
          utf8.decode(file.bytes),
          style: RemoteTheme.code(13),
        ),
      );
    }
    return const AttachmentMessage(
      title: '此格式暂不支持预览',
      message: '下载原件后，可用设备上的其他应用打开。',
    );
  }
}
