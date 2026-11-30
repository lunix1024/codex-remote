import { describe, expect, it } from 'vitest';
import { threadProject } from './projects';
import type { Project, Thread } from './types';

const project: Project = { id: 'main', name: '主项目', path: 'D:\\Work\\Main', roots: [{ path: 'D:\\Work\\Main' }, { path: 'E:\\linked' }] };
const other: Project = { id: 'other', name: '另一个项目', path: 'D:\\Elsewhere' };
function thread(fields: Record<string, unknown>): Thread { return { id: 'thread', ...fields }; }

describe('会话项目标签只使用可确认的归属', () => {
  it.each([
    ['显式 ID 优先于目录', { projectId: 'other', cwd: project.path }, 'other'],
    ['未知显式 ID 不按目录猜测', { projectId: 'missing', cwd: project.path }, undefined],
    ['ID 区分大小写', { projectId: 'MAIN', cwd: project.path }, undefined],
    ['无 ID 的旧会话按主目录匹配', { cwd: project.path }, 'main'],
    ['桌面旧会话 null ID 仍按唯一工作目录显示项目', { projectId: null, cwd: project.path }, 'main'],
    ['null ID 且目录没有对应项目时不显示项目', { projectId: null, cwd: 'D:/unassigned' }, undefined],
    ['空 ID 使用旧会话回退', { projectId: '', cwd: project.path }, 'main'],
    ['无效 ID 不误归类', { projectId: 123, cwd: project.path }, undefined],
    ['Windows 大小写和斜杠统一', { cwd: 'd:/work/MAIN/' }, 'main'],
    ['Windows 长路径盘符前缀', { cwd: '\\\\?\\D:\\Work\\Main\\' }, 'main'],
    ['全部根目录均参与匹配', { cwd: 'e:/LINKED/' }, 'main'],
    ['不将子目录猜成项目根', { cwd: 'D:/Work/Main/child' }, undefined],
    ['不将相近前缀猜成同目录', { cwd: 'D:/Work/Main-extra' }, undefined],
    ['缺少目录不标项目', {}, undefined],
    ['相对目录不标项目', { cwd: 'Work/Main' }, undefined],
  ])('%s', (_name, fields, expected) => {
    expect(threadProject(thread(fields), [project, other])?.id).toBe(expected);
  });

  it.each([
    ['\\\\Server\\Share\\Project', '//server/share/project/'],
    ['\\\\Server\\Share\\Project', '\\\\?\\UNC\\SERVER\\SHARE\\PROJECT\\'],
    ['/home/user/project', '/home/user/project/'],
    ['/', '/'],
    ['D:/', 'd:\\'],
  ])('规范化同一个绝对目录 %s / %s', (root, cwd) => {
    expect(threadProject(thread({ cwd }), [{ id: 'matched', name: '项目', path: root }])?.id).toBe('matched');
  });

  it.each([
    ['/home/User/project', '/home/user/project'],
    ['/home/a\\b', '/home/a/b'],
    ['/home/project ', '/home/project'],
  ])('保留 POSIX 大小写和文件名原文 %s / %s', (root, cwd) => {
    expect(threadProject(thread({ cwd }), [{ id: 'matched', name: '项目', path: root }])).toBeUndefined();
  });

  it('重复根目录不算歧义，不同项目共享目录则隐藏；显式 ID 可以消除歧义', () => {
    const shared = { id: 'shared', name: '共享根项目', path: 'd:/work/main/' };
    expect(threadProject(thread({ cwd: project.path }), [project])?.id).toBe('main');
    expect(threadProject(thread({ cwd: project.path }), [project, shared])).toBeUndefined();
    expect(threadProject(thread({ projectId: null, cwd: project.path }), [project, shared])).toBeUndefined();
    expect(threadProject(thread({ projectId: 'shared', cwd: project.path }), [project, shared])?.id).toBe('shared');
    expect(threadProject(null, [project])).toBeUndefined();
    expect(threadProject(undefined, [project])).toBeUndefined();
  });

  it('目录归属只是展示上下文，不给无项目会话补写真实项目 ID', () => {
    const unassigned = thread({ projectId: null, cwd: project.path });
    expect(threadProject(unassigned, [project])).toBe(project);
    expect(unassigned.projectId).toBeNull();
  });
});
