import 'package:codex_remote/api.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('完整登录链接拆分根地址并只解码一次特殊口令', () {
    const token = '  中文口令 &+?#%= /2026  ';
    final encoded = Uri(queryParameters: {'token': token}).query;
    for (final link in [
      'http://192.168.1.10:3210/#$encoded',
      'http://192.168.1.10:3210/index.html?$encoded',
      'http://192.168.1.10:3210/?other=1#$encoded',
    ]) {
      final result = connectionInput(link);
      expect(result.address.toString(), 'http://192.168.1.10:3210/');
      expect(result.token, token);
    }
    expect(
      connectionInput('https://[2001:db8::1]:3210/#token=%252B').token,
      '%2B',
    );
  });

  test('普通地址没有口令，空口令和冲突链接给出明确错误', () {
    expect(connectionInput('http://host:3210/').token, isNull);
    for (final link in [
      'http://host:3210/#token=',
      'http://host:3210/?token=a&token=b',
      'http://host:3210/?token=a#token=b',
      'http://host:3210/path#token=a',
      'ftp://host/#token=a',
      'http://user:pass@host/#token=a',
    ]) {
      expect(() => connectionInput(link), throwsA(isA<ApiException>()));
    }
  });
}
