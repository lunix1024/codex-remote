import type { RecordData, Thread, WorkbenchState } from './types';

export type ThreadPhase = 'idle' | 'running' | 'completed' | 'stopped' | 'failed' | 'approval' | 'input' | 'attention' | 'uncertain' | 'history' | 'unknown';
export interface ThreadIndicator { phase: ThreadPhase; label: string }

/** 与 App 共用状态优先级：本机未知结果、离线、待办、执行及最新轮次依次判定。
 * 只读属于控制权限，不覆盖执行状态；这样历史会话也能显示真实完成或待处理信息。 */
export function describeThread(thread: Thread, state: WorkbenchState): ThreadIndicator {
  if (state.operations.some(item => item.threadId === thread.id)) return { phase: 'uncertain', label: '结果待确认' };
  if (!state.status.connected || !state.streamConnected) return { phase: 'unknown', label: '状态未知' };
  const requests = thread.id === state.selected?.id && !state.loadingDetail && !state.detailError
    ? state.requests.filter(item => item.threadId === thread.id && item.status !== 'resolved')
    : (thread.activity?.pendingRequests || []) as RecordData[];
  if (requests.some(item => item.kind === 'approval' || item.method?.endsWith('/requestApproval'))) return { phase: 'approval', label: '待审批' };
  if (requests.some(item => item.kind === 'input' || item.method === 'item/tool/requestUserInput')) return { phase: 'input', label: '待补充信息' };
  if (requests.length) return { phase: 'attention', label: '需要处理' };
  const raw = typeof thread.status === 'string' ? thread.status : thread.status?.type;
  if (raw === 'unknown') return { phase: 'unknown', label: '状态未知' };
  const last = thread.activity?.lastTurn;
  if (thread.activeTurnId || ['active', 'inProgress'].includes(raw)) return { phase: 'running', label: '执行中' };
  if (['failed', 'systemError'].includes(raw) || last?.status === 'failed') return { phase: 'failed', label: '执行失败' };
  const terminal = last?.status || raw;
  if (terminal === 'completed') return { phase: 'completed', label: '已完成' };
  if (terminal === 'interrupted') return { phase: 'stopped', label: '已停止' };
  if (terminal === 'inProgress') return { phase: 'running', label: '执行中' };
  return raw === 'idle' ? { phase: 'idle', label: '就绪' } : raw === 'notLoaded' ? { phase: 'history', label: '历史会话' } : { phase: 'unknown', label: '状态未知' };
}

/** 仅真实完成轮次产生未读版本；更新时间、标题、失败和停止都不制造蓝点。 */
export function completedTurnId(thread: Thread | null): string | null {
  const turn = thread?.activity?.lastTurn;
  return turn?.status === 'completed' && typeof turn.id === 'string' ? turn.id : null;
}

type ReadMark = { completion: string; unread: boolean };
const memory = new Map<string, ReadMark>();
const key = (id: string) => 'codex-remote:read:' + id;
function read(id: string): ReadMark | undefined {
  try { const value = JSON.parse(localStorage.getItem(key(id)) || 'null'); if (typeof value?.completion === 'string') return value; } catch { /* 禁止存储时使用内存阅读记录。 */ }
  return memory.get(id);
}
function save(id: string, value: ReadMark) {
  memory.set(id, value);
  try { localStorage.setItem(key(id), JSON.stringify(value)); } catch { /* 磁盘不可写不影响聊天。 */ }
}
export function observeCompletion(thread: Thread, event = false): void {
  const completion = completedTurnId(thread);
  if (!completion) return;
  const previous = read(thread.id);
  if (previous?.completion !== completion) save(thread.id, { completion, unread: Boolean(previous) || event });
}
export function hasUnread(id: string): boolean { return read(id)?.unread === true; }
export function markCompletionRead(id: string, completion: string): boolean {
  const previous = read(id);
  if (previous?.completion !== completion || !previous.unread) return false;
  save(id, { completion, unread: false }); return true;
}
