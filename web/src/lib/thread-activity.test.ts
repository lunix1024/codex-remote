import { beforeEach, expect, it } from 'vitest';
import { completedTurnId, describeThread, hasUnread, markCompletionRead, observeCompletion } from './thread-activity';
import type { WorkbenchState } from './types';

beforeEach(() => localStorage.clear());
const live = { status: { connected: true }, streamConnected: true, operations: [], requests: [], selected: null } as unknown as WorkbenchState;

it('状态优先级与 App 一致，审批和补充信息覆盖执行，离线和未知结果不会假报完成', () => {
  const thread = { id: 'states', status: 'active', activity: { pendingRequests: [{ kind: 'input' }], lastTurn: { id: 'one', status: 'completed' } } };
  expect(describeThread(thread, live).phase).toBe('input');
  expect(describeThread({ ...thread, activity: { ...thread.activity, pendingRequests: [{ kind: 'approval' }] } }, live).phase).toBe('approval');
  expect(describeThread(thread, { ...live, streamConnected: false }).phase).toBe('unknown');
  expect(describeThread(thread, { ...live, streamConnected: false, operations: [{ id: 'op', kind: 'send', threadId: thread.id }] }).phase).toBe('uncertain');
  expect(describeThread({ ...thread, status: 'idle', activity: { lastTurn: { id: 'one', status: 'completed' } } }, live).phase).toBe('completed');
  expect(describeThread({ id: 'read-only', status: 'notLoaded' }, live).phase).toBe('history');
});

it('历史首次读取已读，新完成编号产生未读，旧轮次不能清除新结果', () => {
  const thread = { id: 'unread-case', activity: { lastTurn: { id: 'first', status: 'completed' } } };
  observeCompletion(thread); expect(hasUnread(thread.id)).toBe(false);
  observeCompletion({ ...thread, title: '重命名', updatedAt: 100 }); expect(hasUnread(thread.id)).toBe(false);
  const next = { ...thread, activity: { lastTurn: { id: 'second', status: 'completed' } } };
  observeCompletion(next); expect(hasUnread(thread.id)).toBe(true);
  expect(markCompletionRead(thread.id, 'first')).toBe(false);
  expect(hasUnread(thread.id)).toBe(true);
  expect(markCompletionRead(thread.id, 'second')).toBe(true);
  expect(hasUnread(thread.id)).toBe(false);
  expect(completedTurnId({ ...thread, activity: { lastTurn: { id: 'failed', status: 'failed' } } })).toBeNull();
});
