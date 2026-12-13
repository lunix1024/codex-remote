import 'api.dart';

/// 与网页版采用相同的目录身份规则：Windows 统一分隔符与大小写，POSIX 保留原文。
/// 不解析父目录、符号链接或 ..，防止把不同工作目录误标成同一个项目。
String? _pathIdentity(dynamic value) {
  if (value is! String || value.isEmpty) return null;
  var slashed = value.replaceAll('\\', '/');
  if (slashed.toLowerCase().startsWith('//?/unc/')) {
    slashed = '//${slashed.substring(8)}';
  } else if (RegExp(r'^//\?/[a-z]:/', caseSensitive: false).hasMatch(slashed)) {
    slashed = slashed.substring(4);
  }
  if (RegExp(r'^[a-z]:/', caseSensitive: false).hasMatch(slashed) ||
      RegExp(r'^//[^/]+/[^/]+(?:/|$)').hasMatch(slashed)) {
    return 'windows:${slashed.replaceFirst(RegExp(r'/+$'), '').toLowerCase()}';
  }
  if (!value.startsWith('/')) return null;
  final normalized = value.replaceFirst(RegExp(r'/+$'), '');
  return 'posix:${normalized.isEmpty ? '/' : normalized}';
}

/// 登记项目只复用唯一匹配的主目录。多个同目录项目或工作树交由主机核对，
/// 防止在用户未确认时自动选中其中一个项目，或把任务切到另一个工作目录。
Json? projectAtMainPath(String path, List<Json> projects) {
  final key = _pathIdentity(path);
  if (key == null) return null;
  final matches = projects.where((p) => _pathIdentity(p['path']) == key);
  return matches.singleOrNull;
}

/// 显式项目 ID 优先；桌面历史缺少 ID 时才按全部项目根目录精确匹配。
/// 多个项目共享根目录时保留未知归属，展示推导结果不改写后端 projectId。
Json? threadProject(Json? thread, List<Json> projects) {
  if (thread == null) return null;
  final id = thread['projectId'];
  if (id is String && id.isNotEmpty) {
    return projects.where((p) => p['id'] == id).firstOrNull;
  }
  if (id != null && id != '') return null;
  final cwd = _pathIdentity(thread['cwd']);
  if (cwd == null) return null;
  Json? match;
  for (final project in projects) {
    final roots = [
      project['path'],
      ...objects(project['roots']).map((root) => root['path']),
    ];
    if (!roots.any((root) => _pathIdentity(root) == cwd)) continue;
    if (match != null && match['id'] != project['id']) return null;
    match ??= project;
  }
  return match;
}

String projectName(Json project) {
  for (final key in ['name', 'path']) {
    final value = project[key];
    if (value is String && value.isNotEmpty) return value;
  }
  return '未命名项目';
}

/// 未归属项目的会话仍展示目录简称，使手机用户可以确认当前工作位置。
String threadProjectName(Json thread, List<Json> projects) {
  final project = threadProject(thread, projects);
  if (project != null) return projectName(project);
  final cwd = thread['cwd'];
  if (cwd is String && cwd.isNotEmpty) {
    return cwd
            .split(RegExp(r'[/\\]'))
            .where((part) => part.isNotEmpty)
            .lastOrNull ??
        cwd;
  }
  return thread['projectId'] == null || thread['projectId'] == ''
      ? '无项目'
      : '未知项目';
}
