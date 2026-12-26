import { Row, rows, str } from '../network/Protocol';

// 比较的是主机自己的目录。Windows 支持盘符、UNC 与扩展路径，macOS 和 Linux
// 保留大小写。只裁掉尾部的分隔符，不推断符号链接、父目录或相似前缀的归属。
function directoryKey(path: string): string {
  if (!path) return '';
  let value = path.split('\\').join('/');
  if (value.toLowerCase().startsWith('//?/unc/')) {
    value = '//' + value.slice(8);
  } else if (new RegExp('^//[?]/[a-z]:/', 'i').test(value)) {
    value = value.slice(4);
  }
  if (new RegExp('^[a-z]:/', 'i').test(value) || new RegExp('^//[^/]+/[^/]+(?:/|$)').test(value)) {
    return 'win:' + value.replace(new RegExp('/+$'), '').toLowerCase();
  }
  return path.startsWith('/') ? 'posix:' + (path.replace(new RegExp('/+$'), '') || '/') : '';
}

// 历史会话仅用唯一匹配的根目录补足显示信息。登记项目时严格限定主目录，
// 不能把另一个工作树误当成用户准备新建会话的目录。
export function projectAt(path: string, projects: Row[], includeRoots: boolean): Row {
  const target = directoryKey(path);
  if (!target) return {};
  let match: Row = {};
  for (const project of projects) {
    if (directoryKey(str(project, 'path')) !== target && !(includeRoots &&
      rows(project, 'roots').some((root: Row) => directoryKey(str(root, 'path')) === target))) continue;
    if (str(match, 'id') && str(match, 'id') !== str(project, 'id')) return {};
    match = project;
  }
  return match;
}

export function projectFor(thread: Row, projects: Row[]): Row {
  const id = str(thread, 'projectId');
  if (id) return projects.find((project: Row) => str(project, 'id') === id) ?? {};
  return projectAt(str(thread, 'cwd'), projects, true);
}

export function projectLabel(project: Row): string {
  return str(project, 'name') || str(project, 'path') || '未命名项目';
}

export function workspaceLabel(thread: Row, projects: Row[]): string {
  const project = projectFor(thread, projects);
  if (str(project, 'id')) return projectLabel(project);
  const cwd = str(thread, 'cwd');
  if (cwd) return cwd.split('\\').join('/').split('/').filter((part: string) => !!part).pop() || cwd;
  return str(thread, 'projectId') ? '未知项目' : '无项目';
}

// 目录操作使用电脑的路径规则。保留 macOS 上合法的尾空格和文件名中的反斜杠，
// Windows 则保留盘符根目录的分隔符，避免把 C:\ 处理成相对路径 C:。
export function directoryName(path: string): string {
  const value = path.startsWith('/') ? path : path.split('\\').join('/');
  return value.slice(value.lastIndexOf('/') + 1);
}

export function parentDirectory(path: string): string {
  if (!path) return '';
  const windows = !path.startsWith('/');
  const value = windows ? path.split('/').join('\\') : path;
  const last = value.lastIndexOf(windows ? '\\' : '/');
  if (last < 0) return '';
  if (!windows && last === 0) return '/';
  if (windows && last > 0 && value[last - 1] === ':') return value.slice(0, last + 1);
  return value.slice(0, last);
}
