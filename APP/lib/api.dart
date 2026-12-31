import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'outgoing_attachment.dart';

typedef Json = Map<String, dynamic>;

/// 预览响应保留原始字节数和压缩标记；原图与缩略内容不会被界面误认为同一份文件。
class FilePayload {
  const FilePayload({
    required this.bytes,
    required this.mime,
    required this.originalSize,
    this.compressed = false,
  });
  final Uint8List bytes;
  final String mime;
  final int originalSize;
  final bool compressed;
}

/// 将协议中的扩展字段留给具体界面处理，公共入口只接受 JSON 对象。
Json object(dynamic value) =>
    value is Map ? Map<String, dynamic>.from(value) : {};
List<Json> objects(dynamic value) =>
    value is List ? value.map(object).toList() : [];
String readable(dynamic value) => value == null
    ? ''
    : value is String
    ? value
    : const JsonEncoder.withIndent('  ').convert(value);

class ApiException implements Exception {
  ApiException(this.message, [this.status, this.code]);
  final String message;
  final int? status;
  final String? code;
  @override
  String toString() => message;
}

/// 只接收服务根地址；粘贴历史连接链接时剥离 token，防止口令进入持久化设置。
Uri serverAddress(String input) {
  final uri = Uri.tryParse(input.trim());
  if (uri == null ||
      !['http', 'https'].contains(uri.scheme) ||
      uri.host.isEmpty ||
      uri.userInfo.isNotEmpty) {
    throw ApiException('请输入完整的 HTTP 或 HTTPS 主机地址。');
  }
  if (uri.path.isNotEmpty && uri.path != '/' && uri.path != '/index.html') {
    throw ApiException('请输入服务根地址，例如 http://192.168.1.100:3210');
  }
  return Uri(
    scheme: uri.scheme,
    host: uri.host,
    port: uri.hasPort ? uri.port : null,
    path: '/',
  );
}

/// 登录页与实际请求共用解析规则，兼容终端的 #token= 和旧式 ?token= 链接。
/// 只解码一次，保留口令中的中文、空格和加号；多个 token 含义不明确，不能静默猜选。
/// 地址始终使用去掉查询和片段的根地址，避免口令进入普通设置或后续 API URL。
({Uri address, String? token}) connectionInput(String input) {
  try {
    final address = serverAddress(input);
    final uri = Uri.parse(input.trim());
    final tokens = [
      ...?uri.queryParametersAll['token'],
      if (uri.fragment.isNotEmpty)
        ...?Uri(query: uri.fragment).queryParametersAll['token'],
    ];
    if (tokens.length > 1) {
      throw ApiException('登录链接包含多个 Token，请只保留一个。');
    }
    if (tokens.length == 1 && tokens.single.isEmpty) {
      throw ApiException('登录链接中的 Token 为空，请重新复制完整链接。');
    }
    return (address: address, token: tokens.isEmpty ? null : tokens.single);
  } on FormatException {
    throw ApiException('登录链接格式无效，请重新复制完整链接。');
  }
}

/// Cookie 仅保存在当前进程内存中。地址切换会创建新实例，不向另一台主机泄露登录态。
/// 普通请求与 SSE 使用独立连接池，避免长连接占用普通接口的连接名额。
class RemoteApi {
  RemoteApi(this.base);
  final Uri base;
  final HttpClient _http = HttpClient()
    ..connectionTimeout = const Duration(seconds: 15);
  HttpClient? _events;
  // 普通会话一直监听主机事件，Dot 只在详情可见时占用单独的连接。
  // 两条流共用当前登录 Cookie，但取消任意一条都不影响另一条。
  HttpClient? _dotEvents;
  final Map<String, Cookie> _cookies = {};
  void Function()? onUnauthorized;

  Future<HttpClientResponse> _open(
    HttpClient client,
    String path, {
    Json? body,
    bool eventStream = false,
  }) async {
    final request = await client.openUrl(
      body == null ? 'GET' : 'POST',
      base.resolve(path),
    );
    // 不跟随重定向，避免网关把登录口令或带 Cookie 的请求转发到其他来源。
    request.followRedirects = false;
    request.headers.set(
      HttpHeaders.acceptHeader,
      eventStream ? 'text/event-stream' : 'application/json',
    );
    request.cookies.addAll(_cookies.values);
    if (body != null) {
      request.headers.contentType = ContentType.json;
      request.write(jsonEncode(body));
    }
    final response = await request.close();
    for (final cookie in response.cookies) {
      if (cookie.maxAge == 0) {
        _cookies.remove(cookie.name);
      } else {
        _cookies[cookie.name] = cookie;
      }
    }
    return response;
  }

  Future<Json> json(String path, {Json? body}) async {
    // 超时不会重试 POST；调用方通过 operationId 查询是否已经执行。
    return (() async {
      final response = await _open(_http, path, body: body);
      final text = await utf8.decoder.bind(response).join();
      Json result = {};
      try {
        result = object(jsonDecode(text));
      } on FormatException {
        if (response.statusCode >= 200 && response.statusCode < 300) {
          throw ApiException('主机响应格式无法识别，请检查服务地址。');
        }
        /* 网关可能返回 HTML 错误。 */
      }
      _check(response.statusCode, result, path);
      return result;
    })().timeout(Duration(seconds: body == null ? 25 : 60));
  }

  void _check(int status, Json data, String path) {
    if (status >= 200 && status < 300) return;
    if (status == 401 && path != '/api/login') onUnauthorized?.call();
    final error = data['error'];
    throw ApiException(
      error is String
          ? error
          : object(error)['message']?.toString() ?? '请求失败（$status）',
      status,
      data['code']?.toString(),
    );
  }

  Stream<Json> events({bool timeline = false}) async* {
    closeEvents();
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 15);
    _events = client;
    yield* _readEvents(
      client,
      timeline ? '/api/events?view=timeline' : '/api/events',
    );
  }

  /// 打开前同步登记连接，方便在响应头尚未到达时也能立刻关闭。由 Dot 页面决定何时
  /// 重开，避免把主事件流的定时重连策略带入可能改变已读状态的 Dot 对话。
  Stream<Json> dotEvents() {
    closeDotEvents();
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 15);
    _dotEvents = client;
    return _readEvents(client, '/api/dot/events', dot: true);
  }

  /// 按 SSE 空行边界组装事件，支持分块、多行 data、注释心跳与 UTF-8 跨块字符。
  Stream<Json> _readEvents(
    HttpClient client,
    String path, {
    bool dot = false,
  }) async* {
    try {
      final response = await _open(
        client,
        path,
        eventStream: true,
      ).timeout(const Duration(seconds: 25));
      if (dot && !identical(_dotEvents, client)) return;
      if (dot && response.statusCode != 200) {
        // 主机可能在升级为流之前拒绝请求。只展示协议中明确声明的错误消息，
        // 代理返回的 HTML、未经解析的事件和网络层异常都不展示给用户。
        Json error = {};
        try {
          error = object(
            jsonDecode(
              await utf8.decoder
                  .bind(response)
                  .join()
                  .timeout(const Duration(seconds: 15)),
            ),
          );
        } on FormatException {
          // 使用统一的 HTTP 状态提示。
        }
        if (!identical(_dotEvents, client)) return;
        _check(response.statusCode, error, path);
        throw ApiException('主机没有返回 Dot 对话。');
      }
      _check(response.statusCode, {}, path);
      final data = <String>[];
      await for (final line
          in response
              .timeout(const Duration(seconds: 45))
              .transform(utf8.decoder)
              .transform(const LineSplitter())) {
        if (line.isEmpty) {
          if (data.isNotEmpty) {
            try {
              yield object(jsonDecode(data.join('\n')));
            } on FormatException {
              if (dot) throw ApiException('无法识别 Dot 消息，请刷新重试。');
              /* 单条坏事件不影响后续同步。 */
            }
            data.clear();
          }
        } else if (line.startsWith('data:')) {
          data.add(line.substring(5).replaceFirst(RegExp(r'^ '), ''));
        }
      }
    } catch (_) {
      // 关闭正在等待心跳的 HTTP 流会让 async* 的取消 Future 收到连接中止异常。
      // 只有本机主动释放的旧连接可以吞掉该异常，当前连接的故障仍须报告给视口。
      if (!dot || identical(_dotEvents, client)) rethrow;
    } finally {
      client.close(force: true);
      if (identical(_events, client)) _events = null;
      if (identical(_dotEvents, client)) _dotEvents = null;
    }
  }

  Future<FilePayload> file(
    String path, {
    bool preview = false,
    bool download = false,
  }) async {
    if (preview && download) throw ArgumentError('下载不能使用压缩预览');
    return (() async {
      final response = await _open(
        _http,
        '/api/files?${Uri(queryParameters: {'path': path, if (preview) 'preview': 'image', if (download) 'download': '1'}).query}',
      );
      final bytes = await response.fold<List<int>>(
        [],
        (all, chunk) => all..addAll(chunk),
      );
      if (response.statusCode != 200) {
        Json error = {};
        try {
          error = object(jsonDecode(utf8.decode(bytes)));
        } catch (_) {
          /* 使用通用错误。 */
        }
        _check(response.statusCode, error, '/api/files');
      }
      return FilePayload(
        bytes: Uint8List.fromList(bytes),
        mime:
            response.headers.contentType?.mimeType ??
            'application/octet-stream',
        originalSize:
            int.tryParse(
              response.headers.value('x-image-original-bytes') ?? '',
            ) ??
            bytes.length,
        compressed: response.headers.value('x-image-preview') == 'compressed',
      );
    })().timeout(const Duration(seconds: 30));
  }

  /// 上传使用独立的幂等编号和二进制流，避免把大文件 base64 写入发送台账。
  Future<Json> upload(
    String threadId,
    OutgoingAttachment file, {
    void Function(double)? onProgress,
  }) async {
    HttpClientRequest? request;
    try {
      return await (() async {
        final local = File(file.path);
        final size = await local.length();
        if (size != file.size) {
          throw ApiException('附件已变化，请重新选择。');
        }
        final query = Uri(
          queryParameters: {'name': file.name, if (file.image) 'image': '1'},
        ).query;
        request = await _http.postUrl(
          base.resolve(
            '/api/threads/${Uri.encodeComponent(threadId)}/attachments/${file.id}?$query',
          ),
        );
        request!.followRedirects = false;
        request!.cookies.addAll(_cookies.values);
        request!.headers.contentType = ContentType.binary;
        request!.contentLength = size;
        var sent = 0;
        final progressClock = Stopwatch()..start();
        var progressUpdated = -100;
        await request!.addStream(
          local.openRead().map((chunk) {
            sent += chunk.length;
            // 大文件不随每个磁盘块重建聊天页面，最多每 100ms 更新一次上传进度。
            if (progressClock.elapsedMilliseconds - progressUpdated >= 100 ||
                sent == size) {
              progressUpdated = progressClock.elapsedMilliseconds;
              onProgress?.call(size == 0 ? 1 : sent / size);
            }
            return chunk;
          }),
        );
        final response = await request!.close();
        final text = await utf8.decoder.bind(response).join();
        Json value = {};
        try {
          value = object(jsonDecode(text));
        } catch (_) {
          /* 交给统一状态检查。 */
        }
        _check(response.statusCode, value, '/api/attachments');
        final attachment = object(value['attachment']);
        if (attachment['id'] != file.id ||
            attachment['threadId'] != threadId ||
            attachment['path'] is! String) {
          throw ApiException('附件上传回执无效，请重试。');
        }
        return attachment;
      })();
    } catch (_) {
      request?.abort();
      rethrow;
    }
  }

  /// 原件直接写入客户端的下载缓存，不构建整文件字节数组，也不通过平台通道重复拷贝正文。
  /// 90 秒是相邻数据块的空闲超时，与文件总大小、传输总时长无关。
  Future<void> downloadFile(
    String path,
    String destination, {
    int? confirmedSize,
    int? expectedSize,
    void Function(int received, int? total)? onProgress,
  }) async {
    final local = File(destination);
    try {
      final query = Uri(
        queryParameters: {
          'path': path,
          'download': '1',
          if (confirmedSize != null) 'confirmedSize': '$confirmedSize',
        },
      ).query;
      final response = await _open(
        _http,
        '/api/files?$query',
      ).timeout(const Duration(seconds: 25));
      if (response.statusCode != 200) {
        Json error = {};
        try {
          error = object(jsonDecode(await utf8.decoder.bind(response).join()));
        } catch (_) {
          /* 使用统一错误。 */
        }
        _check(response.statusCode, error, '/api/files');
      }
      // 代理分块响应可能省略 Content-Length。界面传入刚查询的文件大小用于展示和校验，
      // 只有经用户明确确认的大文件才把 confirmedSize 发给主机。
      final total = response.contentLength >= 0
          ? response.contentLength
          : expectedSize ?? confirmedSize;
      if (expectedSize != null && total != expectedSize) {
        await response.listen(null).cancel();
        throw ApiException('文件大小已变化，请重新下载。');
      }
      final sink = local.openWrite();
      var received = 0;
      final watch = Stopwatch()..start();
      var updated = -100;
      Timer? pending;
      // 合并同一时间段的网络回调，同时在停顿时补报最后收到的字节数。
      void report() {
        pending?.cancel();
        pending = null;
        updated = watch.elapsedMilliseconds;
        onProgress?.call(received, total);
      }

      try {
        await sink.addStream(
          response.timeout(const Duration(seconds: 90)).map((chunk) {
            received += chunk.length;
            final remaining = 100 - (watch.elapsedMilliseconds - updated);
            if (remaining <= 0) {
              report();
            } else {
              pending ??= Timer(Duration(milliseconds: remaining), report);
            }
            return chunk;
          }),
        );
        await sink.flush();
      } finally {
        pending?.cancel();
        await sink.close();
      }
      if (total != null && received != total) {
        throw ApiException('下载未完成，请重试。');
      }
      onProgress?.call(received, received);
    } catch (_) {
      if (await local.exists()) await local.delete();
      rethrow;
    }
  }

  /// 网络图片使用独立连接池，不携带主机 Cookie。
  static Future<FilePayload> remoteImage(String url) async {
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 15);
    try {
      return await (() async {
        final request = await client.getUrl(Uri.parse(url));
        final response = await request.close();
        if (response.statusCode != 200) {
          throw ApiException('图片加载失败（${response.statusCode}）');
        }
        final bytes = await response.fold<List<int>>(
          [],
          (all, chunk) => all..addAll(chunk),
        );
        return FilePayload(
          bytes: Uint8List.fromList(bytes),
          // 部分图片站点返回通用二进制 MIME；仍交由图片解码器识别，与原有网络图片能力一致。
          mime:
              response.headers.contentType?.mimeType.startsWith('image/') ==
                  true
              ? response.headers.contentType!.mimeType
              : 'image/png',
          originalSize: bytes.length,
        );
      })().timeout(const Duration(seconds: 30));
    } finally {
      client.close(force: true);
    }
  }

  void closeEvents() {
    _events?.close(force: true);
    _events = null;
  }

  void closeDotEvents() {
    final client = _dotEvents;
    _dotEvents = null;
    client?.close(force: true);
  }

  void close() {
    closeEvents();
    closeDotEvents();
    _http.close(force: true);
    _cookies.clear();
  }
}
