import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'api.dart';

/// 地址和 Token 作为一条记录保存，避免分别写入时把新地址与旧主机 Token 拼在一起。
/// 多主机均放在系统安全存储中；备注名可为空，此时界面回退显示地址。
class ConnectionCredentials {
  const ConnectionCredentials(this.address, this.token, {this.name = ''});
  final String address;
  final String token;
  final String name;
  String get label => name.isEmpty ? address : name;

  Map<String, String> toJson() => {
    'address': address,
    'token': token,
    'name': name,
  };
}

class ConnectionStore {
  const ConnectionStore();
  static const _storage = FlutterSecureStorage();
  static const _key = 'last-connection';
  static const _hostsKey = 'saved-connections';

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
      name: data['name'] is String ? data['name'] : '',
    );
  }

  /// 兼容旧版的单条记录；以规范化的服务根地址去重，避免同一主机重复出现。
  /// 已失效的口令保留空字符串，仍允许用户找到原备注并重新编辑。
  Future<List<ConnectionCredentials>> readAll() async {
    final raw = await _storage.read(key: _hostsKey);
    final hosts = <String, ConnectionCredentials>{};
    if (raw != null) {
      for (final entry in jsonDecode(raw) as List) {
        final data = object(entry);
        final address = serverAddress(data['address']).toString();
        hosts[address] = ConnectionCredentials(
          address,
          data['token'] as String,
          name: data['name'] is String ? data['name'] : '',
        );
      }
    }
    final last = await read();
    if (last != null) hosts.putIfAbsent(last.address, () => last);
    return hosts.values.toList();
  }

  /// 只有已通过登录验证的凭据才能调用此入口。
  /// 修改地址时替换原记录；目标地址已存在时合并为一项。
  Future<List<ConnectionCredentials>> save(
    ConnectionCredentials value, {
    String? replacingAddress,
  }) async {
    final hosts = await readAll();
    hosts.removeWhere(
      (host) =>
          host.address == value.address || host.address == replacingAddress,
    );
    hosts.add(value);
    await _writeAll(hosts);
    await _storage.write(key: _key, value: jsonEncode(value.toJson()));
    return hosts;
  }

  Future<void> _writeAll(List<ConnectionCredentials> hosts) => _storage.write(
    key: _hostsKey,
    value: jsonEncode(hosts.map((host) => host.toJson()).toList()),
  );

  /// 删除与失效处理仅影响指定主机，不抹掉其他主机的登录信息。
  Future<List<ConnectionCredentials>> remove(
    String address, {
    bool keepAddress = false,
  }) async {
    final hosts = await readAll();
    final updated = <ConnectionCredentials>[
      for (final host in hosts)
        if (host.address != address)
          host
        else if (keepAddress)
          ConnectionCredentials(host.address, '', name: host.name),
    ];
    await _writeAll(updated);
    if ((await read())?.address == address) await _storage.delete(key: _key);
    return updated;
  }

  /// 退出仅撤销自动登录记录。先迁移可能仅存在于旧版单条记录中的主机，
  /// 再删除最后连接，确保名称、地址与 Token 都保留在可手动选择的主机列表中。
  Future<List<ConnectionCredentials>> stopAutoLogin() async {
    final hosts = await readAll();
    await _writeAll(hosts);
    await _storage.delete(key: _key);
    return hosts;
  }
}
