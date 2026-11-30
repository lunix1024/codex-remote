import type { Project, Thread } from './types';

/**
 * 这里只比较协议提供的绝对路径，不访问本机文件系统，也不猜测父目录或符号链接。
 * Windows 支持盘符、UNC 和常见长路径前缀；POSIX 路径的大小写、反斜杠都是原文。
 * 路径前后空格可能是目录名的一部分，不能使用 trim 将不同目录合并。
 */
function pathIdentity(value: unknown): string | undefined {
  if (typeof value !== 'string' || !value.length) return undefined;
  let slashed = value.replace(/\\/g, '/');
  if (/^\/\/\?\/UNC\//i.test(slashed)) slashed = '//' + slashed.slice(8);
  else if (/^\/\/\?\/[a-z]:\//i.test(slashed)) slashed = slashed.slice(4);

  const windows = /^[a-z]:\//i.test(slashed) || /^\/\/[^/]+\/[^/]+(?:\/|$)/.test(slashed);
  if (windows) {
    // 统一 Windows 分隔符和大小写；不解析 ..，避免替前端无法确认的路径做身份推断。
    const normalized = slashed.replace(/\/+$/, '').toLowerCase();
    return 'windows:' + normalized;
  }
  if (!value.startsWith('/')) return undefined;
  const normalized = value.replace(/\/+$/, '') || '/';
  return 'posix:' + normalized;
}

/**
 * 显式项目 ID 是归属的唯一优先依据：即使目录碰巧相同，也不能把未知 ID 改贴到别的项目。
 * 桌面历史会话经常返回 projectId:null，因此 null 只表示没有原生项目 ID，不能跳过目录匹配。
 * 无原生 ID 时比较 cwd 与全部项目根目录；多项目命中时隐藏标签，不猜测归属。
 * 目录匹配仅提供页面展示上下文，不修改会话、补写 projectId 或改变用户新建时的项目选择。
 */
export function threadProject(thread: Thread | null | undefined, projects: Project[]): Project | undefined {
  if (!thread) return undefined;
  const projectId: unknown = thread.projectId;
  if (typeof projectId === 'string' && projectId.length > 0) {
    return projects.find(project => project.id === projectId);
  }
  // 上游意外返回非字符串 ID 时保守地不标注，不能把格式错误当成无 ID 的历史记录。
  if (projectId !== undefined && projectId !== null && projectId !== '') return undefined;
  const cwd = pathIdentity(thread.cwd);
  if (!cwd) return undefined;

  let match: Project | undefined;
  for (const project of projects) {
    const roots: unknown[] = [project.path];
    if (Array.isArray(project.roots)) {
      for (const root of project.roots) {
        if (root && typeof root === 'object') roots.push(root.path);
      }
    }
    if (!roots.some(root => pathIdentity(root) === cwd)) continue;
    // 同一项目的 path 与首个 root 通常重复，不能因此误判；不同项目 ID 才构成归属歧义。
    if (match && match.id !== project.id) return undefined;
    match ??= project;
  }
  return match;
}
