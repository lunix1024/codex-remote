import 'dart:convert';

import 'package:codex_remote/connection_store.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const store = ConnectionStore();
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  test('旧版单主机记录可迁移，增加新主机后保留原口令', () async {
    FlutterSecureStorage.setMockInitialValues({
      'last-connection': jsonEncode({
        'address': 'http://old:3210',
        'token': 'old-secret',
      }),
    });
    expect((await store.readAll()).single.address, 'http://old:3210/');
    await store.save(
      const ConnectionCredentials(
        'http://new:3210/',
        'new-secret',
        name: '公司电脑',
      ),
    );
    final hosts = await store.readAll();
    expect(hosts.map((host) => host.token), ['old-secret', 'new-secret']);
    expect((await store.read())!.name, '公司电脑');
  });

  test('编辑地址替换原记录，同地址更新不产生重复主机', () async {
    await store.save(
      const ConnectionCredentials('http://a/', 'a', name: '家里电脑'),
    );
    await store.save(
      const ConnectionCredentials('http://b/', 'b', name: '公司电脑'),
    );
    await store.save(
      const ConnectionCredentials('http://b/', 'new', name: '新名称'),
      replacingAddress: 'http://a/',
    );
    final hosts = await store.readAll();
    expect(hosts, hasLength(1));
    expect(hosts.single.name, '新名称');
    expect(hosts.single.token, 'new');
  });

  test('失效仅清理指定口令；删除不会让旧记录重新出现', () async {
    await store.save(
      const ConnectionCredentials('http://a/', 'a', name: '家里电脑'),
    );
    await store.save(const ConnectionCredentials('http://b/', 'b'));
    await store.remove('http://b/', keepAddress: true);
    expect(await store.read(), isNull);
    var hosts = await store.readAll();
    expect(hosts.first.token, 'a');
    expect(hosts.last.token, isEmpty);
    await store.remove('http://a/');
    hosts = await store.readAll();
    expect(hosts.single.address, 'http://b/');
    await store.remove('http://b/');
    expect(await store.readAll(), isEmpty);
  });

  test('旧版单条连接退出时先迁移，保留名称地址口令但停止自动登录', () async {
    FlutterSecureStorage.setMockInitialValues({
      'last-connection': jsonEncode({
        'address': 'http://home:3210/',
        'token': 'secret',
        'name': '家里电脑',
      }),
    });
    final hosts = await store.stopAutoLogin();
    expect(await store.read(), isNull);
    expect(hosts.single.name, '家里电脑');
    expect((await store.readAll()).single.address, 'http://home:3210/');
    expect((await store.readAll()).single.token, 'secret');
  });
}
