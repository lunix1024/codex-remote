import 'package:flutter/foundation.dart';
import 'package:image/image.dart' as img;

import 'api.dart';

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

/// 每个连接最多缓存 24 个轻量预览，缩略图和全屏预览共享，避免重复读取原主机文件。
/// 外网图片不进入自动缩略图读取流程；失败条目可显式重试，切换主机会换用独立缓存。
final _localPreviews = Expando<Map<String, Future<FilePayload>>>();
Future<FilePayload> localImagePreview(
  RemoteApi api,
  String path, {
  bool reload = false,
}) {
  final cache = _localPreviews[api] ??= {};
  if (reload) cache.remove(path);
  if (cache.containsKey(path)) return cache[path]!;
  if (cache.length >= 24) cache.remove(cache.keys.first);
  final future = () async {
    final file = await api.file(path, preview: true);
    return file.mime.startsWith('image/') && !file.compressed
        ? await compressedPreview(file)
        : file;
  }();
  future.ignore();
  cache[path] = future;
  return future;
}

void forgetLocalImagePreview(RemoteApi api, String path) =>
    _localPreviews[api]?.remove(path);
