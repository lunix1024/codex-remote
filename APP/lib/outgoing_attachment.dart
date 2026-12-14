import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

const maxOutgoingAttachments = 8;

/// 大小只用于提示和下载确认，不作为上传或下载的拒绝条件。
const largeAttachmentThreshold = 20 * 1024 * 1024;

/// 草稿只记录本地缓存文件和上传回执，不把文件字节、相册 URI 或主机凭据放进偏好设置。
class OutgoingAttachment {
  const OutgoingAttachment({
    required this.id,
    required this.path,
    required this.name,
    required this.size,
    required this.image,
    required this.mime,
    this.uploaded,
  });
  final String id, path, name, mime;
  final int size;
  final bool image;
  final Map<String, dynamic>? uploaded;

  factory OutgoingAttachment.fromJson(Map<String, dynamic> value) =>
      OutgoingAttachment(
        id: value['id'] as String,
        path: value['path'] as String,
        name: value['name'] as String,
        size: (value['size'] as num).toInt(),
        image: value['image'] == true,
        mime: value['mime']?.toString() ?? 'application/octet-stream',
        uploaded: value['uploaded'] is Map
            ? Map<String, dynamic>.from(value['uploaded'] as Map)
            : null,
      );
  Map<String, dynamic> toJson() => {
    'id': id,
    'path': path,
    'name': name,
    'size': size,
    'image': image,
    'mime': mime,
    if (uploaded != null) 'uploaded': uploaded,
  };
  OutgoingAttachment withUpload(Map<String, dynamic> result) =>
      OutgoingAttachment(
        id: id,
        path: path,
        name: name,
        size: size,
        image: result['image'] == true,
        mime: mime,
        uploaded: result,
      );
}

/// 只把副本交给草稿。发送或移除时不可删除用户选中的源文件。
abstract final class AttachmentPicker {
  static const channel = MethodChannel('dev.codexremote/attachments');
  static bool get windows => defaultTargetPlatform == TargetPlatform.windows;
  static const _prefix = 'codex-remote-attachment-';

  static Future<List<String>> clipboardFiles() async =>
      await channel.invokeListMethod<String>('clipboardFiles') ?? const [];

  static Future<({List<Map<String, dynamic>> files, bool overflow})> pick({
    required bool images,
    required int room,
    List<String>? pastedPaths,
  }) async {
    if (windows) {
      final paths =
          pastedPaths ??
          await channel.invokeListMethod<String>('pickFiles') ??
          const <String>[];
      final files = <Map<String, dynamic>>[];
      try {
        for (final path in paths.take(room)) {
          files.add(await _cacheFile(path));
        }
      } catch (_) {
        await _releaseCopies(files.map((file) => file['path'] as String));
        rethrow;
      }
      return (files: files, overflow: paths.length > room);
    }
    final result = await channel.invokeMethod<List<Object?>>('pick', {
      'images': images,
    });
    final files = [
      for (final value in result ?? [])
        if (value is Map) Map<String, dynamic>.from(value),
    ];
    return (files: files, overflow: files.length > room);
  }

  static Future<Map<String, dynamic>> _cacheFile(String path) async {
    final source = File(path);
    if (!p.isAbsolute(path) || !await source.exists()) {
      throw PlatformException(code: 'file', message: '请只选择可读取的文件，不支持文件夹。');
    }
    final name = p.basename(path);
    if (utf8.encode(name).length > 200) {
      throw PlatformException(code: 'name', message: '附件文件名过长，请重命名后选择。');
    }
    final mime = switch (p.extension(name).toLowerCase()) {
      '.png' => 'image/png',
      '.jpg' || '.jpeg' => 'image/jpeg',
      '.gif' => 'image/gif',
      '.webp' => 'image/webp',
      '.pdf' => 'application/pdf',
      _ => 'application/octet-stream',
    };
    final dir = await Directory.systemTemp.createTemp(_prefix);
    final target = p.join(dir.path, 'data.bin');
    try {
      // 异步复制，避免大文件占用界面线程或把整个文件读进内存。
      final copy = await source.copy(target);
      return {
        'path': copy.path,
        'name': name,
        'size': await copy.length(),
        'image': mime.startsWith('image/'),
        'mime': mime,
      };
    } catch (_) {
      await _releaseCopies([target]);
      rethrow;
    }
  }

  static Future<void> _releaseCopies(Iterable<String> paths) async {
    for (final path in paths) {
      final dir = p.dirname(path);
      if (p.basename(path) != 'data.bin' ||
          !p.basename(dir).startsWith(_prefix) ||
          !p.equals(p.dirname(dir), Directory.systemTemp.path)) {
        continue;
      }
      try {
        if (await FileSystemEntity.isLink(dir)) continue;
        final copy = File(path);
        if (await copy.exists()) await copy.delete();
        await Directory(dir).delete();
      } on FileSystemException {
        // 预览尚未释放文件时，由系统回收临时缓存。
      }
    }
  }

  static Future<void> release(List<String> paths) async {
    if (paths.isEmpty) return;
    if (windows) return _releaseCopies(paths);
    try {
      await channel.invokeMethod<void>('releasePicked', {'paths': paths});
    } on MissingPluginException {
      /* 非安卓测试环境不持有原生缓存。 */
    } on PlatformException {
      /* 清理失败不改变已经确认的发送结果。 */
    }
  }
}
