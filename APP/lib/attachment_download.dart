import 'package:flutter/services.dart';

import 'api.dart';
import 'attachments.dart';

/// 系统文档选择器负责选择保存目录和处理同名文件，无需申请整盘存储权限。
/// 返回 false 表示用户取消；只有系统实际写完后才返回 true。
abstract final class AttachmentDownload {
  static const channel = MethodChannel('dev.codexremote/attachments');

  /// 先向当前平台申请临时文件。主机原件分块写入后，只把路径传回原生层，
  /// 由原生层核实路径归属。用户选定的最终位置始终留在系统保存对话框一侧。
  static Future<String> createCache() async =>
      (await channel.invokeMethod<String>('createDownload'))!;
  static Future<void> releaseCache(String path) async {
    try {
      await channel.invokeMethod<void>('releaseDownload', {'path': path});
    } on PlatformException {
      /* 清理失败不改变下载结果，系统仍可回收私有缓存。 */
    } on MissingPluginException {
      /* 没有注册平台通道的测试环境不持有原生缓存。 */
    }
  }

  static Future<bool> saveFile(AttachmentSource source, String path) async {
    final name = fileName(source, 'application/octet-stream');
    return await channel.invokeMethod<bool>('save', {
          'name': name,
          'mime': mimeForName(name, 'application/octet-stream'),
          'path': path,
        }) ??
        false;
  }

  static Future<bool> save(
    AttachmentSource source,
    FilePayload original,
  ) async {
    if (original.compressed) throw const FormatException('不能将压缩预览当成原文件下载');
    final name = fileName(source, original.mime);
    return await channel.invokeMethod<bool>('save', {
          'name': name,
          'mime': mimeForName(name, original.mime),
          'bytes': original.bytes,
        }) ??
        false;
  }

  /// 主机附件使用真实路径的 basename，防止“架构示意”这类展示标签丢失文件扩展名。
  /// 路径分隔符、控制字符和保留标点仅替换为下划线，不参与客户端路径拼接。
  static String fileName(AttachmentSource source, String mime) {
    var name = source.kind == AttachmentKind.local
        ? attachmentName(source.path!)
        : source.name;
    if (source.kind == AttachmentKind.remote) {
      final uri = Uri.tryParse(source.url!);
      if (uri != null &&
          uri.pathSegments.isNotEmpty &&
          uri.pathSegments.last.contains('.')) {
        name = uri.pathSegments.last;
      }
    }
    name = name.replaceAll(RegExp(r'[\x00-\x1f\x7f\\/:*?"<>|]'), '_').trim();
    name = String.fromCharCodes(name.runes.take(150));
    if (name.isEmpty || name == '.' || name == '..') name = '附件';
    if (!RegExp(r'\.[a-zA-Z0-9]{1,12}$').hasMatch(name)) {
      name +=
          const {
            'image/png': '.png',
            'image/jpeg': '.jpg',
            'image/gif': '.gif',
            'image/webp': '.webp',
            'application/pdf': '.pdf',
            'text/plain': '.txt',
          }[mime] ??
          '';
    }
    return name;
  }

  /// 下载接口使用二进制 MIME，文档选择器按文件名提供合适的保存类型。
  /// 这只影响手机文档元数据，主机响应仍保持 attachment 与 nosniff。
  static String mimeForName(String name, String fallback) {
    final extension = name.split('.').last.toLowerCase();
    return const {
          'png': 'image/png',
          'jpg': 'image/jpeg',
          'jpeg': 'image/jpeg',
          'gif': 'image/gif',
          'webp': 'image/webp',
          'pdf': 'application/pdf',
          'txt': 'text/plain',
          'md': 'text/plain',
          'json': 'application/json',
          'zip': 'application/zip',
          'docx': 'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
          'xlsx': 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
          'pptx': 'application/vnd.openxmlformats-officedocument.presentationml.presentation',
        }[extension] ??
        fallback;
  }
}
