import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'api.dart';

/// 地址和 Token 作为一条记录保存，避免分别写入时把新地址与旧主机 Token 拼在一起。
/// 仅保存登录成功的一组凭据；不将 Token 放进 SharedPreferences、URL 或日志。
class ConnectionCredentials {
  const ConnectionCredentials(this.address, this.token);
  final String address;
  final String token;
}

class ConnectionStore {
  const ConnectionStore();
  static const _storage = FlutterSecureStorage();
  static const _key = 'last-connection';

  Future<ConnectionCredentials?> read() async {
    final value = await _storage.read(key: _key);
    if (value == null) return null;
    final data = object(jsonDecode(value));
    if (data['address'] is! String ||
        data['token'] is! String ||
        (data['token'] as String).isEmpty) {
      return null;
    }
    return ConnectionCredentials(
      serverAddress(data['address']).toString(),
      data['token'],
    );
  }

  Future<void> save(ConnectionCredentials value) => _storage.write(
    key: _key,
    value: jsonEncode({'address': value.address, 'token': value.token}),
  );
  Future<void> clear() => _storage.delete(key: _key);
}
