import 'package:codex_remote/api.dart';
import 'package:codex_remote/ui/components/new_thread_sheet.dart';
import 'package:codex_remote/ui/components/selection_controls.dart';
import 'package:codex_remote/ui/theme/remote_theme.dart';
import 'package:codex_remote/workbench.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 只替换传输层，使用真实工作台的操作编号、项目更新和会话选择逻辑。
class _Host extends RemoteApi {
  _Host() : super(Uri.parse('http://localhost/'));
  final writes = <Json>[];
  final visits = <String>[];
  bool failThread = false, unknown = false;
  Json? registered;

  @override
  Future<Json> json(String path, {Json? body}) async {
    final url = Uri.parse(path);
    if (body != null) writes.add(body);
    if (url.path == '/api/project-directories') {
      final folder = url.queryParameters['path']!;
      visits.add(folder);
      if (folder == r'D:\拒绝') throw ApiException('没有权限', 403);
      return switch (folder) {
        '' => {
          'path': '',
          'directories': ['D:\\'],
        },
        'D:\\' => {
          'path': folder,
          'parent': '',
          'directories': ['代码'],
        },
        r'D:\代码' => {
          'path': folder,
          'parent': 'D:\\',
          'directories': ['已有', '示例 + 项目'],
        },
        '/Users/开发' => {
          'path': folder,
          'parent': '/Users',
          'directories': ['新项目', '新项目 '],
        },
        _ => {'path': folder, 'parent': r'D:\代码', 'directories': []},
      };
    }
    if (path == '/api/projects' && body != null) {
      registered = {
        'project': {'id': 'native', 'name': body['name'], 'path': body['path']},
      };
      if (unknown) throw ApiException('回执丢失', 502, 'RESULT_UNKNOWN');
      return registered!;
    }
    if (path.startsWith('/api/operations/')) {
      return {'status': 'succeeded', 'result': registered};
    }
    if (path == '/api/threads' && body != null) {
      if (failThread) throw ApiException('会话创建失败', 409);
      return {
        'thread': {'id': 'new', 'projectId': body['projectId']},
      };
    }
    return {};
  }
}

void main() {
  late Workbench w;
  late _Host host;
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    host = _Host();
    w = Workbench(await SharedPreferences.getInstance())
      ..api = host
      ..ready = true
      ..streamConnected = true
      ..status = {'connected': true}
      ..projects = [
        {'id': 'old', 'name': '已有工程', 'path': r'D:\代码\已有'},
      ]
      ..sessionOptions = {'projectCreation': true}
      ..newSettings = {'model': 'fixture'};
  });
  tearDown(() => w.dispose());

  Future<void> tap(WidgetTester tester, String text) async {
    await tester.tap(find.text(text));
    await tester.pumpAndSettle();
  }

  Future<void> mount(
    WidgetTester tester, {
    String project = 'old',
    bool fullPage = false,
    bool startWithProject = false,
    ValueChanged<bool?>? onResult,
    Size size = const Size(390, 844),
    double scale = 1,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        theme: RemoteTheme.build(Brightness.light),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(scale)),
          child: child!,
        ),
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () async {
                Widget form(BuildContext context) => SelectionHost(
                  child: NewThreadSheet(
                    w: w,
                    initialProject: project,
                    fullPage: fullPage,
                    startWithProject: startWithProject,
                  ),
                );
                if (fullPage) {
                  final result = await Navigator.push<bool>(
                    context,
                    MaterialPageRoute<bool>(builder: form),
                  );
                  onResult?.call(result);
                } else {
                  await showRemoteSheet<void>(context: context, builder: form);
                }
              },
              child: const Text('打开'),
            ),
          ),
        ),
      ),
    );
    await tap(tester, '打开');
  }

  testWidgets(
    '新建继承主机 Fast 默认，明确关闭后记住选择',
    (tester) async {
      w.sessionOptions['models'] = [
        {'id': 'fixture', 'supportsFast': true, 'defaultFast': true},
      ];
      await mount(tester, fullPage: true);
      await tap(tester, 'Fast · fixture');
      expect(
        tester.widget<SwitchListTile>(find.byType(SwitchListTile)).value,
        isTrue,
      );
      await tap(tester, 'Fast 模式');
      await tap(tester, '保存设置');
      expect(w.newSettings.containsKey('fastMode'), isFalse);
      await tap(tester, '开始会话');
      expect(host.writes.single['settings']['fastMode'], isFalse);
      expect(w.newSettings['fastMode'], isFalse);
    },
    variant: const TargetPlatformVariant({
      TargetPlatform.android,
      TargetPlatform.windows,
    }),
  );

  testWidgets('独立页面选择无项目、保存偏好并且仅在创建成功后返回 true', (tester) async {
    w.newSettings = {
      'model': 'fixture',
      'effort': 'high',
      'approvalsReviewer': 'user',
    };
    final results = <bool?>[];
    await mount(tester, fullPage: true, onResult: results.add);
    expect(find.text('新建会话'), findsOneWidget);
    expect(find.text(r'D:\代码\已有'), findsOneWidget);
    await tap(tester, '已有工程');
    await tap(tester, '无项目');
    expect(find.text('工作目录由主机分配'), findsOneWidget);
    await tap(tester, 'fixture · 高');
    expect(find.text('Plan'), findsNothing);
    await tap(tester, '帮我批准');
    await tester.tap(find.byTooltip('关闭'));
    await tester.pumpAndSettle();
    expect(find.text('请求批准'), findsOneWidget);
    await tap(tester, 'fixture · 高');
    await tap(tester, '帮我批准');
    await tap(tester, '保存设置');
    expect(w.newSettings['approvalsReviewer'], 'user');
    expect(host.writes, isEmpty);
    await tap(tester, '开始会话');
    expect(results, [true]);
    expect(host.writes.single.containsKey('projectId'), isFalse);
    expect(host.writes.single['settings']['approvalsReviewer'], 'auto_review');
    expect(w.selected?['id'], 'new');
  });

  testWidgets('项目入口直达主机目录，退出目录不提交，选定后先登记再新建', (tester) async {
    final results = <bool?>[];
    await mount(
      tester,
      fullPage: true,
      startWithProject: true,
      onResult: results.add,
    );
    expect(find.text('选择电脑文件夹'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('新建会话'), findsOneWidget);
    expect(host.writes, isEmpty);
    expect(results, isEmpty);
    await tap(tester, '从电脑文件夹添加项目');
    await tap(tester, '示例 + 项目');
    await tap(tester, '选择此文件夹');
    expect(find.text('添加项目'), findsOneWidget);
    await tester.enterText(find.byType(TextField), '新名称');
    await tap(tester, '添加项目并开始');
    expect(host.writes, hasLength(2));
    expect(host.writes.first['name'], '新名称');
    expect(host.writes.last['projectId'], 'native');
    expect(results, [true]);
  });

  testWidgets('无项目创建能力的旧主机可在窄屏大字号下使用全屏页并取消', (tester) async {
    w.sessionOptions = {};
    final results = <bool?>[];
    await mount(
      tester,
      fullPage: true,
      startWithProject: true,
      size: const Size(320, 640),
      scale: 2.4,
      onResult: results.add,
    );
    expect(find.text('从电脑文件夹添加项目'), findsNothing);
    expect(find.text('开始会话').hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.tap(find.byTooltip('返回'));
    await tester.pumpAndSettle();
    expect(results, [null]);
    expect(host.writes, isEmpty);
    expect(host.visits, isEmpty);
  });

  testWidgets('从当前项目上级目录搜索，切换保留名称，会话失败重试不重复登记', (tester) async {
    await mount(tester);
    await tap(tester, '新建项目');
    await tap(tester, '选择电脑上的文件夹');
    expect(host.visits.single, r'D:\代码');
    await tester.enterText(find.byType(TextField).last, '示例');
    await tester.pumpAndSettle();
    expect(find.text('已有'), findsNothing);
    await tap(tester, '示例 + 项目');
    expect(host.visits.last, r'D:\代码\示例 + 项目');
    await tap(tester, '选择此文件夹');
    expect(find.text('示例 + 项目'), findsOneWidget);
    await tester.enterText(find.byType(TextField), '新名称');
    await tap(tester, '已有项目');
    await tap(tester, '新建项目');
    expect(find.text('新名称'), findsOneWidget);
    host.failThread = true;
    await tap(tester, '创建项目并开始');
    expect(find.text('会话创建失败'), findsOneWidget);
    expect(host.writes.first['name'], '新名称');
    expect(host.writes.first['path'], r'D:\代码\示例 + 项目');
    expect(host.writes.last['projectId'], 'native');
    host.failThread = false;
    await tap(tester, '创建会话');
    expect(host.writes.length, 3);
    expect(host.writes.last['settings']['model'], 'fixture');
    expect(w.projectId, 'native');
    expect(w.selected?['id'], 'new');
    expect(find.text('开始新会话'), findsNothing);
  });

  testWidgets('从磁盘进入，粘贴失败后重新定位，已登记目录只创建会话', (tester) async {
    await mount(tester, project: '');
    await tap(tester, '新建项目');
    await tap(tester, '选择电脑上的文件夹');
    await tap(tester, 'D:\\');
    await tap(tester, '代码');
    await tester.enterText(find.byType(TextField).first, r'D:\拒绝');
    await tester.tap(find.byTooltip('前往'));
    await tester.pumpAndSettle();
    expect(find.text('没有权限'), findsOneWidget);
    await tester.enterText(find.byType(TextField).first, r'D:\代码\已有');
    await tester.tap(find.byTooltip('前往'));
    await tester.pumpAndSettle();
    await tap(tester, '选择此文件夹');
    expect(find.textContaining('将直接使用已有项目'), findsOneWidget);
    await tap(tester, '创建会话');
    expect(host.writes.single['projectId'], 'old');
  });

  testWidgets('Mac 项目选择保留 POSIX 路径和文件夹末尾空格', (tester) async {
    w.projects.single['path'] = '/Users/开发/已有';
    await mount(tester);
    await tap(tester, '新建项目');
    await tap(tester, '选择电脑上的文件夹');
    expect(host.visits.single, '/Users/开发');
    await tap(tester, '新项目 ');
    expect(host.visits.last, '/Users/开发/新项目 ');
    await tap(tester, '选择此文件夹');
    await tap(tester, '创建项目并开始');
    expect(host.writes.first['path'], '/Users/开发/新项目 ');
  });

  testWidgets('返回目录页和取消表单均不提交，旧主机保留无项目', (tester) async {
    await mount(tester);
    await tap(tester, '新建项目');
    await tap(tester, '选择电脑上的文件夹');
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await tap(tester, '取消');
    expect(host.writes, isEmpty);
    w.sessionOptions = {};
    await mount(tester, project: '');
    expect(find.text('新建项目'), findsNothing);
    expect(find.text('无项目'), findsOneWidget);
  });

  testWidgets('项目回执丢失时仅查询结果，不自动开会话', (tester) async {
    host.unknown = true;
    await w.registerProject('测试', r'D:\代码\测试');
    final op = w.pending('__new__')!;
    await w.query(op);
    expect(w.projects.last['id'], 'native');
    expect(host.writes.length, 1);
    expect(w.pending('__new__'), isNull);
  });
}
