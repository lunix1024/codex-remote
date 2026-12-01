import 'dart:convert';

import 'package:path/path.dart' as p;

import 'api.dart';

enum AttachmentKind { local, remote, data, unavailable }

/// 先判定附件来源再交给界面，路径、图片数据和不可恢复的云端编号不再混为一个字符串。
class AttachmentSource {
  const AttachmentSource(
    this.kind,
    this.name, {
    this.path,
    this.url,
    this.image = false,
    this.reason,
  });
  final AttachmentKind kind;
  final String name;
  final String? path, url, reason;
  final bool image;
}

final _drive = RegExp(r'^[a-z]:[\\/]', caseSensitive: false);
final _scheme = RegExp(r'^[a-z][a-z\d+.-]*:', caseSensitive: false);
final _raster = RegExp(r'\.(?:png|jpe?g|gif|webp)$', caseSensitive: false);

/// Dart 的 URI 解码器要求输入中的非 ASCII 字符已转义；先编码原生中文，保留已有百分号段。
/// 整段只解码一次，因此真实的“%20”文件名仍可通过“%2520”链接表达。
String _decodePath(String value) {
  try {
    final encoded = value.runes
        .map(
          (rune) => rune > 127
              ? Uri.encodeComponent(String.fromCharCode(rune))
              : String.fromCharCode(rune),
        )
        .join();
    return Uri.decodeComponent(encoded);
  } catch (_) {
    return value;
  }
}

/// Markdown 链接解码一次并去掉行号；结构化附件 path 则保留百分号、加号和真实文件名。
/// 最终只返回本机绝对路径，网络共享路径与其他协议均交给明确的来源分类处理。
String? hostPath(String source, String? cwd, {bool rawPath = false}) {
  var value = source.trim();
  if (value.isEmpty ||
      value.startsWith('#') ||
      value.startsWith('?') ||
      RegExp(r'[\x00-\x1f\x7f]').hasMatch(value)) {
    return null;
  }
  if (value.toLowerCase().startsWith('file:')) {
    try {
      final uri = Uri.parse(value);
      if (uri.host.isNotEmpty && uri.host != 'localhost') return null;
      value = _decodePath(uri.path);
    } catch (_) {
      return null;
    }
  } else if (!rawPath) {
    value = _decodePath(value);
  }
  if (RegExp(r'^/[a-z]:[\\/]', caseSensitive: false).hasMatch(value)) {
    value = value.substring(1);
  }
  if (RegExp(r'[\x00-\x1f\x7f]').hasMatch(value) ||
      value.startsWith('//') ||
      value.startsWith('\\\\')) {
    return null;
  }
  if (_scheme.hasMatch(value) && !_drive.hasMatch(value)) return null;
  if (!rawPath) {
    value = value
        .replaceFirst(
          RegExp(r'#L\d+(?:C\d+)?(?:-L?\d+(?:C\d+)?)?$', caseSensitive: false),
          '',
        )
        .replaceFirst(RegExp(r':\d+(?::\d+)?$'), '');
  }
  if (_drive.hasMatch(value)) return p.windows.normalize(value);
  if (value.startsWith('/')) return p.posix.normalize(value);
  if (cwd == null ||
      cwd.isEmpty ||
      cwd.startsWith('//') ||
      cwd.startsWith('\\\\')) {
    return null;
  }
  if (_drive.hasMatch(cwd)) {
    return p.windows.normalize(p.windows.join(cwd, value));
  }
  if (cwd.startsWith('/')) return p.posix.normalize(p.posix.join(cwd, value));
  return null;
}

String attachmentName(String path) =>
    path
        .replaceAll('\\', '/')
        .split('/')
        .where((part) => part.isNotEmpty)
        .lastOrNull ??
    '附件';

/// 只检查前缀即可判断已支持的栅格格式，不提前解码整张大图，避免消息渲染时分配大量内存。
String? safeImageData(String value, {bool allowBare = false}) {
  final match = RegExp(
    r'^data:(image/(?:png|jpeg|gif|webp));base64,([a-z\d+/]*={0,2})$',
    caseSensitive: false,
  ).firstMatch(value);
  final encoded = match?.group(2) ?? (allowBare ? value : '');
  if (encoded.isEmpty ||
      !RegExp(r'^[a-z\d+/]*={0,2}$', caseSensitive: false).hasMatch(encoded) ||
      encoded.length % 4 == 1 ||
      (encoded.contains('=') && encoded.length % 4 != 0)) {
    return null;
  }
  try {
    final prefix = base64Decode(
      base64.normalize(encoded.substring(0, encoded.length.clamp(0, 64))),
    );
    String? mime;
    bool starts(List<int> bytes) =>
        prefix.length >= bytes.length &&
        List.generate(
          bytes.length,
          (i) => prefix[i] == bytes[i],
        ).every((v) => v);
    if (starts([137, 80, 78, 71, 13, 10, 26, 10])) {
      mime = 'image/png';
    } else if (starts([255, 216, 255])) {
      mime = 'image/jpeg';
    } else if (starts(ascii.encode('GIF87a')) ||
        starts(ascii.encode('GIF89a'))) {
      mime = 'image/gif';
    } else if (starts(ascii.encode('RIFF')) &&
        prefix.length >= 12 &&
        ascii.decode(prefix.sublist(8, 12), allowInvalid: true) == 'WEBP') {
      mime = 'image/webp';
    }
    if (mime == null ||
        (match != null && match.group(1)!.toLowerCase() != mime)) {
      return null;
    }
    return 'data:$mime;base64,$encoded';
  } on FormatException {
    return null;
  }
}

AttachmentSource imageSource(
  dynamic value,
  String? cwd, {
  String name = '图片',
  bool allowBare = false,
  bool rawPath = false,
}) {
  const reason = '这张图片缺少可读取的主机路径或有效图片数据，请在 Codex 桌面查看。';
  if (value is! String || value.trim().isEmpty) {
    return AttachmentSource(
      AttachmentKind.unavailable,
      name,
      image: true,
      reason: reason,
    );
  }
  final text = value.trim();
  final data = safeImageData(text, allowBare: allowBare);
  if (data != null) {
    return AttachmentSource(AttachmentKind.data, name, image: true, url: data);
  }
  if (text.toLowerCase().startsWith('data:')) {
    return AttachmentSource(
      AttachmentKind.unavailable,
      name,
      image: true,
      reason: '仅支持有效的 PNG、JPEG、GIF 和 WebP 图片数据。',
    );
  }
  final uri = Uri.tryParse(text);
  if (uri != null &&
      ['http', 'https'].contains(uri.scheme) &&
      uri.host.isNotEmpty &&
      uri.userInfo.isEmpty) {
    return AttachmentSource(
      AttachmentKind.remote,
      name,
      image: true,
      url: text,
    );
  }
  if (allowBare &&
      !_drive.hasMatch(text) &&
      !RegExp(
        r'^(?:file:|/|\.\.?[\\/])',
        caseSensitive: false,
      ).hasMatch(text) &&
      !_raster.hasMatch(text)) {
    return AttachmentSource(
      AttachmentKind.unavailable,
      name,
      image: true,
      reason: reason,
    );
  }
  final path = hostPath(text, cwd, rawPath: rawPath);
  return path == null
      ? AttachmentSource(
          AttachmentKind.unavailable,
          name,
          image: true,
          reason: reason,
        )
      : AttachmentSource(
          AttachmentKind.local,
          name == '图片' ? attachmentName(path) : name,
          path: path,
          image: true,
        );
}

AttachmentSource fileSource(
  dynamic value,
  String? cwd, {
  String? name,
  bool rawPath = false,
}) {
  final path = value is String ? hostPath(value, cwd, rawPath: rawPath) : null;
  return path == null
      ? AttachmentSource(
          AttachmentKind.unavailable,
          name ?? '文件',
          reason: '缺少可读取的主机文件路径，请在 Codex 桌面查看。',
        )
      : AttachmentSource(
          AttachmentKind.local,
          name ?? attachmentName(path),
          path: path,
          image: _raster.hasMatch(path),
        );
}

AttachmentSource? userAttachment(Json part, String? cwd) {
  if (part['type'] == 'localImage') {
    return imageSource(
      part['path'],
      cwd,
      name: part['name'] ?? '图片',
      rawPath: true,
    );
  }
  if (part['type'] == 'image') {
    return imageSource(part['url'], cwd, name: part['name'] ?? '图片');
  }
  if (part['type'] == 'mention') {
    return fileSource(part['path'], cwd, name: part['name'], rawPath: true);
  }
  return null;
}

List<AttachmentSource> toolAttachments(Json item, String? cwd) {
  final directory = item['cwd'] is String ? item['cwd'] as String : cwd;
  if (item['type'] == 'imageView') {
    return [imageSource(item['path'], directory, rawPath: true)];
  }
  if (item['type'] == 'imageGeneration') {
    final result = item['result'];
    if (result is String &&
        safeImageData(result.trim(), allowBare: true) != null) {
      return [imageSource(result, directory, name: '生成的图片', allowBare: true)];
    }
    final saved = item['savedPath'];
    if (saved is String && saved.trim().isNotEmpty) {
      return [imageSource(saved, directory, name: '生成的图片', rawPath: true)];
    }
    if (result is String && result.trim().isNotEmpty) {
      return [
        imageSource(
          result,
          directory,
          name: '生成的图片',
          allowBare: true,
          rawPath: true,
        ),
      ];
    }
    return item['status'] == 'inProgress'
        ? []
        : [imageSource(null, directory, name: '生成的图片')];
  }
  final parts = item['type'] == 'functionCallOutput'
      ? item['output']
      : item['contentItems'];
  return [
    for (final part in objects(parts))
      if (['inputImage', 'input_image'].contains(part['type']))
        imageSource(
          part['imageUrl'] ?? part['image_url'],
          directory,
          name: '工具图片',
        ),
  ];
}
