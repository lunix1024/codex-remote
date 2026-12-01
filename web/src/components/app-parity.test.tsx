import { afterEach, beforeEach, expect, it, vi } from 'vitest';
import { cleanup, fireEvent, render, screen } from '@testing-library/react';
import { ThreadDetails, threadDetailsTime } from './thread-details';
import { RequestPrompt } from './request-prompt';
import { Timeline } from './timeline';
import type { WorkbenchState } from '@/lib/types';

const calls = vi.hoisted(() => ({ copy: vi.fn(), respond: vi.fn(), read: vi.fn() }));
vi.mock('@/lib/clipboard', () => ({ copyText: calls.copy }));
vi.mock('@/lib/controller', async original => {
  const module = await original<typeof import('@/lib/controller')>();
  return { ...module, actions: { ...module.actions, respondToRequest: calls.respond, markRead: calls.read } };
});
function snapshot(patch: Partial<WorkbenchState> = {}): WorkbenchState {
  return {
    phase: 'ready', loginBusy: false, loginError: '', status: { connected: true }, streamConnected: true,
    projects: [], threads: [], selected: { id: 'parity', title: '完整会话名称', cwd: 'D:/long-project/path', status: 'idle', projectId: 'unknown-project', managed: true, controlTarget: 'shared', capabilities: { send: true, approvals: true } },
    turns: [], requests: [], projectId: '', search: '', archived: false, threadCursor: null, turnCursor: null,
    loadingThreads: false, loadingDetail: false, loadingOlder: false, detailError: '', draft: '', sending: false, stopping: false, operations: [], notice: null,
    newDialogOpen: false, newProjectId: '', newError: '', creating: false, sidebarOpen: false,
    sessionOptions: {}, newSettings: {}, loadingOptions: false, ...patch,
  };
}
beforeEach(() => { calls.copy.mockReset().mockResolvedValue(undefined); calls.respond.mockReset(); calls.read.mockReset(); });
afterEach(() => cleanup());

it('详情日期兼容秒、毫秒、数字字符串与缺失值', () => {
  expect(threadDetailsTime(1700000000)).toBe(threadDetailsTime(1700000000000));
  expect(threadDetailsTime('1700000000')).toBe(threadDetailsTime(1700000000));
  for (const value of [null, undefined, '', 0, -1, Infinity, 'invalid-date']) expect(threadDetailsTime(value)).toBe('暂无记录');
});

it('会话详情展示完整路径、真实项目归属、只读原因，复制后反馈且切换会话撤掉旧面板', async () => {
  const initial = snapshot(); initial.selected = { ...initial.selected!, capabilities: {}, controlReason: '由其他实例占用' };
  const { rerender } = render(<ThreadDetails state={initial} id="parity" onClose={() => {}} />);
  expect(screen.getByText('归属未确认')).toBeTruthy(); expect(screen.getByText('由其他实例占用')).toBeTruthy();
  fireEvent.click(screen.getByRole('button', { name: '复制工作目录' }));
  expect(await screen.findByText('已复制')).toBeTruthy(); expect(calls.copy).toHaveBeenCalledWith('D:/long-project/path');
  rerender(<ThreadDetails state={{ ...initial, selected: { ...initial.selected!, id: 'other' } }} id="parity" onClose={() => {}} />);
  expect(screen.queryByRole('dialog')).toBeNull();
});

it('审批先显示提示，关闭面板不做决定；桌面已解决或切换会话时撤掉可提交表单', () => {
  const initial = snapshot({ requests: [{ id: 'approval', threadId: 'parity', method: 'item/commandExecution/requestApproval', params: { command: 'test', availableDecisions: ['accept', 'decline'] } }] });
  const { rerender } = render(<RequestPrompt state={initial} />);
  expect(screen.queryByRole('button', { name: '本次允许' })).toBeNull();
  fireEvent.click(screen.getByRole('button', { name: /有请求需要你处理/ }));
  expect(screen.getByRole('button', { name: '本次允许' })).toBeTruthy();
  fireEvent.keyDown(screen.getByRole('dialog'), { key: 'Escape' }); expect(calls.respond).not.toHaveBeenCalled();
  fireEvent.click(screen.getByRole('button', { name: /有请求需要你处理/ }));
  rerender(<RequestPrompt state={{ ...initial, requests: [] }} />);
  expect(screen.queryByRole('dialog')).toBeNull(); expect(calls.respond).not.toHaveBeenCalled();
});

it('最新完成结果真正可见时才标记已读，抽屉遮挡或读取失败时保留未读', () => {
  const initial = snapshot(); initial.selected = { ...initial.selected!, activity: { lastTurn: { id: 'done', status: 'completed' } } };
  initial.turns = [{ id: 'done', status: 'completed', items: [{ id: 'answer', type: 'agentMessage', text: '实际完成结果' }] }];
  const { container, rerender } = render(<Timeline state={initial} />);
  const viewport = container.querySelector<HTMLElement>('[tabindex="0"]')!;
  const result = container.querySelector<HTMLElement>('[data-turn-id]')!;
  Object.defineProperties(viewport, { scrollHeight: { configurable: true, value: 600 }, clientHeight: { configurable: true, value: 600 } });
  vi.spyOn(viewport, 'getBoundingClientRect').mockReturnValue({ top: 0, bottom: 600 } as DOMRect);
  vi.spyOn(result, 'getBoundingClientRect').mockReturnValue({ top: 0, bottom: 580 } as DOMRect);
  fireEvent.scroll(viewport); expect(calls.read).toHaveBeenCalledWith('parity', 'done'); calls.read.mockClear();
  rerender(<Timeline state={{ ...initial, sidebarOpen: true }} />); fireEvent.scroll(viewport); expect(calls.read).not.toHaveBeenCalled();
  rerender(<Timeline state={{ ...initial, detailError: '读取失败' }} />); fireEvent.scroll(viewport); expect(calls.read).not.toHaveBeenCalled();
});
