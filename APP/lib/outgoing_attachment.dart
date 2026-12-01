import 'package:flutter/services.dart';

const maxOutgoingAttachments = 8;

/// 大小只用于提示和下载确认，不作为上传或下载的拒绝条件。
const largeAttachmentThreshold = 20 * 1024 * 1024;

/// 草稿只记录手机缓存文件和上传回执，不把文件字节、相册 URI 或主机凭据放进偏好设置。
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

/// 原生选择器将所选内容复制到私有缓存后返回路径；取消返回空列表，不创建模型任务。
abstract final class AttachmentPicker {
  static const channel = MethodChannel('dev.codexremote/attachments');
  static Future<List<Map<String, dynamic>>> pick({required bool images}) async {
    final result = await channel.invokeMethod<List<Object?>>('pick', {
      'images': images,
    });
    return [
      for (final value in result ?? [])
        if (value is Map) Map<String, dynamic>.from(value),
    ];
  }

  static Future<void> release(List<String> paths) async {
    if (paths.isEmpty) return;
    try {
      await channel.invokeMethod<void>('releasePicked', {'paths': paths});
    } on MissingPluginException {
      /* 非安卓测试环境不持有原生缓存。 */
    } on PlatformException {
      /* 清理失败不改变已经确认的发送结果。 */
    }
  }
}
