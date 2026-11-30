import 'package:flutter_test/flutter_test.dart';
import 'package:codex_remote/projects.dart';
import 'package:codex_remote/api.dart';

void main() {
  const project = {
    'id': 'main',
    'name': '主项目',
    'path': r'D:\Work\Main',
    'roots': [
      {'path': r'D:\Work\Main'},
      {'path': r'E:\linked'},
    ],
  };
  const other = {'id': 'other', 'name': '另一项目', 'path': r'D:\Elsewhere'};
  final cases = <(String, Json, String?)>[
    ('显式 ID 优先', {'projectId': 'other', 'cwd': project['path']}, 'other'),
    ('未知 ID 不猜测', {'projectId': 'missing', 'cwd': project['path']}, null),
    ('ID 区分大小写', {'projectId': 'MAIN', 'cwd': project['path']}, null),
    ('历史 null ID 按目录匹配', {'projectId': null, 'cwd': project['path']}, 'main'),
    ('缺少 ID 按目录匹配', {'cwd': 'd:/work/MAIN/'}, 'main'),
    ('Windows 长路径', {'cwd': r'\\?\D:\Work\Main\'}, 'main'),
    ('非主根目录', {'cwd': 'e:/LINKED/'}, 'main'),
    ('不猜父目录', {'cwd': r'D:\Work\Main\child'}, null),
    ('无效 ID', {'projectId': 123, 'cwd': project['path']}, null),
  ];
  for (final (name, thread, expected) in cases) {
    test(
      name,
      () => expect(threadProject(thread, [project, other])?['id'], expected),
    );
  }
  test('共享目录不误标项目，POSIX 大小写与反斜杠保留', () {
    expect(
      threadProject(
        {'cwd': project['path']},
        [
          project,
          {...other, 'path': project['path']},
        ],
      ),
      isNull,
    );
    expect(
      threadProject(
        {'cwd': '/home/User'},
        [
          {'id': 'p', 'path': '/home/user'},
        ],
      ),
      isNull,
    );
    expect(
      threadProject(
        {'cwd': r'/home/a\b'},
        [
          {'id': 'p', 'path': '/home/a/b'},
        ],
      ),
      isNull,
    );
    expect(
      threadProject(
        {'cwd': r'\\?\UNC\SERVER\SHARE\repo'},
        [
          {'id': 'p', 'path': '//server/share/repo/'},
        ],
      )?['id'],
      'p',
    );
  });
  test('目录匹配仅供显示，项目名为空时使用项目路径', () {
    final thread = <String, dynamic>{'projectId': null, 'cwd': project['path']};
    expect(threadProjectName(thread, [project]), '主项目');
    expect(thread['projectId'], isNull);
    expect(projectName({'name': '', 'path': 'D:/repo'}), 'D:/repo');
    expect(
      threadProjectName({'cwd': 'D:/unassigned'}, [project]),
      'unassigned',
    );
  });
}
