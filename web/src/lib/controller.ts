import { useSyncExternalStore } from 'react';
import type { Operation, RecordData, RequestItem, Thread, Turn, WorkbenchState } from './types';
import { threadProject } from './projects';
import { completedTurnId, markCompletionRead, observeCompletion } from './thread-activity';
import { maxAttachments, uploadAttachment, type OutgoingAttachment } from './outgoing-attachments';

/**
 * 工作台的唯一业务状态源。React 组件只渲染快照和收集输入；所有网络、会话归属、
 * 去重编号和恢复规则留在这里，避免换界面时把同一次用户操作发送两遍。
 * 快照及其数组始终以新对象发布，符合 useSyncExternalStore 的引用比较要求。
 */
let state: WorkbenchState = {
  phase: 'loading', loginBusy: false, loginError: '', status: { connected: false }, streamConnected: false,
  projects: [], threads: [], selected: null, turns: [], requests: [], projectId: '', search: '', archived: false,
  threadCursor: null, turnCursor: null, loadingThreads: false, loadingDetail: false, loadingOlder: false,
  detailError: '', draft: '', sending: false, stopping: false, operations: [], notice: null,
  newDialogOpen: false, newProjectId: '', newError: '', creating: false, sidebarOpen: false,
  sessionOptions: {}, newSettings: { approvalsReviewer: 'auto_review' }, loadingOptions: false,
};
const subscribers = new Set<() => void>();
const inflight = new Map<string, Operation>();
const prefix = 'codex-remote:';
const disconnectNotice = '实时连接已断开，正在重新连接。草稿已保留。';
let source: EventSource | null = null;
let sessionGeneration = 0;
let detailGeneration = 0;
let listGeneration = 0;
let olderGeneration = 0;
let historyGeneration = 0;
let liveRevision = 0;
let hasOlderHistory = false;
let detailController: AbortController | null = null;
let detailRefreshQueued = false;
let detailTimer: ReturnType<typeof setTimeout> | undefined;
let listTimer: ReturnType<typeof setTimeout> | undefined;
let searchTimer: ReturnType<typeof setTimeout> | undefined;
let queryingOperation: { id: string; generation: number } | null = null;
let lastAuthCheck = 0;
let mountCount = 0;
let active = false;
let initializedOnce = false;
let cleanupGeneration = 0;
let unbindEvents: (() => void) | null = null;
// File 对象仅保留在本标签页内存；上传回执可随草稿恢复，不把文件字节写入 Web Storage。
const attachmentDrafts = new Map<string, OutgoingAttachment[]>();
let uploadController: AbortController | null = null;

/** sessionStorage 被隐私模式禁用时，当前页内存草稿和操作台账仍能正常工作。 */
const memoryStorage = new Map<string, string>();
const storage = {
  get(key: string): string | null {
    try { return sessionStorage.getItem(prefix + key) ?? memoryStorage.get(key) ?? null; }
    catch { return memoryStorage.get(key) ?? null; }
  },
  set(key: string, value: string): void {
    memoryStorage.set(key, value);
    try { sessionStorage.setItem(prefix + key, value); } catch { /* 继续使用内存副本。 */ }
  },
  remove(key: string): void {
    memoryStorage.delete(key);
    try { sessionStorage.removeItem(prefix + key); } catch { /* 不因持久化受限中断页面操作。 */ }
  },
};

function update(patch: Partial<WorkbenchState>): void {
  const next = { ...state, ...patch };
  // 正在提交的标记绑定会话；切换会话后不能沿用上一会话的提交按钮状态。
  const current = [...inflight.values()].filter(operation => operation.threadId === next.selected?.id);
  next.sending = current.some(operation => operation.kind !== 'interrupt') || Boolean(next.upload && next.upload.threadId === next.selected?.id);
  next.stopping = current.some(operation => operation.kind === 'interrupt');
  next.creating = [...inflight.values()].some(operation => operation.kind === 'create');
  state = next;
  for (const listener of subscribers) listener();
}
function subscribe(listener: () => void): () => void {
  subscribers.add(listener);
  return () => { subscribers.delete(listener); };
}
export function useWorkbench(): WorkbenchState {
  return useSyncExternalStore(subscribe, () => state, () => state);
}

function statusType(value: unknown): string {
  return typeof value === 'string' ? value : String((value as RecordData | undefined)?.type || 'unknown');
}
export function statusLabel(value: unknown): string {
  return ({ idle: '就绪', active: '执行中', inProgress: '执行中', completed: '已完成', interrupted: '已停止', failed: '失败', systemError: '执行异常', notLoaded: '历史会话', unknown: '状态待确认', waiting: '等待处理' } as Record<string, string>)[statusType(value)] || '状态待确认';
}
export function isThreadActive(thread?: Thread | null): boolean {
  return Boolean(thread?.activeTurnId) || ['active', 'inProgress'].includes(statusType(thread?.status));
}
/** 缺失能力即只读；历史会话或其他实例的活动会话不能靠 UI 状态变成可写。 */
export function threadCapabilities(thread?: Thread | null): Record<'send' | 'steer' | 'interrupt' | 'approvals', boolean> {
  const managed = Boolean(thread?.managed) && thread?.controlTarget === 'shared';
  return {
    send: managed && thread?.capabilities?.send === true,
    steer: managed && thread?.capabilities?.steer === true,
    interrupt: managed && thread?.capabilities?.interrupt === true,
    approvals: managed && thread?.capabilities?.approvals === true,
  };
}
export function connected(snapshot: WorkbenchState): boolean {
  return snapshot.phase === 'ready' && snapshot.status.connected === true && snapshot.streamConnected;
}
export function requestBlocked(snapshot: WorkbenchState, request: RequestItem): boolean {
  return !connected(snapshot) || request.threadId !== snapshot.selected?.id
    || !threadCapabilities(snapshot.selected).approvals || snapshot.loadingDetail || Boolean(snapshot.detailError)
    || ['submitting', 'responding', 'resolved'].includes(request.status || '')
    || snapshot.operations.some(operation => operation.threadId === request.threadId);
}
export function relativeTime(value: string | number | null | undefined): string {
  if (!value) return '';
  const date = new Date(typeof value === 'number' && value < 1e12 ? value * 1000 : value);
  if (Number.isNaN(date.getTime())) return '';
  const minutes = Math.floor((Date.now() - date.getTime()) / 60000);
  if (minutes < 1) return '刚刚';
  if (minutes < 60) return `${minutes} 分钟前`;
  if (minutes < 1440) return `${Math.floor(minutes / 60)} 小时前`;
  return date.toLocaleDateString('zh-CN', { month: 'short', day: 'numeric' });
}

type ApiError = Error & { status?: number; code?: string; data?: RecordData };
function asError(error: unknown): ApiError {
  return error instanceof Error ? error as ApiError : new Error('请求未完成，请稍后重试。');
}
function notice(message: string, kind: 'info' | 'error' = 'info', operationId?: string, canRelease = false): void {
  update({ notice: { message, kind, operationId, canRelease } });
}
function pendingOperation(threadId = state.selected?.id): Operation | undefined {
  return state.operations.find(operation => operation.threadId === threadId);
}
function saveOperations(operations: Operation[]): void {
  // 只持久化原始操作编号及用户草稿；审批答案、访问口令和 Cookie 从不写入存储。
  storage.set('pending-operations', JSON.stringify(operations));
  update({ operations });
}
function removeOperation(id: string): void {
  saveOperations(state.operations.filter(operation => operation.id !== id));
}
function operationId(): string {
  if (typeof globalThis.crypto.randomUUID === 'function') return crypto.randomUUID();
  const bytes = crypto.getRandomValues(new Uint8Array(16));
  bytes[6] = (bytes[6] & 15) | 64; bytes[8] = (bytes[8] & 63) | 128;
  const hex = [...bytes].map(byte => byte.toString(16).padStart(2, '0')).join('');
  return `${hex.slice(0, 8)}-${hex.slice(8, 12)}-${hex.slice(12, 16)}-${hex.slice(16, 20)}-${hex.slice(20)}`;
}
function saveDraft(): void {
  if (state.selected) storage.set(`draft:${state.selected.id}`, state.draft);
}
function savedAttachments(id: string): OutgoingAttachment[] {
  if (attachmentDrafts.has(id)) return attachmentDrafts.get(id)!;
  try {
    const saved = JSON.parse(storage.get(`attachments:${id}`) || '[]');
    const items = Array.isArray(saved) ? saved.filter(item => typeof item?.id === 'string' && item.uploaded?.id === item.id && item.uploaded?.threadId === id && typeof item.uploaded.path === 'string').slice(0, maxAttachments) : [];
    attachmentDrafts.set(id, items); return items;
  } catch { return []; }
}
function saveAttachments(id: string, items: OutgoingAttachment[]): void {
  attachmentDrafts.set(id, items);
  // 未上传的 File 无法在刷新后恢复；页面提示这一限制，已上传的回执则可以继续使用。
  storage.set(`attachments:${id}`, JSON.stringify(items.filter(item => item.uploaded).map(({ file: _file, ...item }) => item)));
  if (state.selected?.id === id) update({ attachments: items });
}

interface ApiOptions { method?: string; body?: RecordData; signal?: AbortSignal }
/** 读取请求可以取消；写请求不能因组件卸载而重试，超时统一进入未知结果台账。 */
async function api(path: string, options: ApiOptions = {}): Promise<RecordData> {
  const generation = sessionGeneration;
  const abort = new AbortController();
  const cancel = () => abort.abort();
  options.signal?.addEventListener('abort', cancel, { once: true });
  if (options.signal?.aborted) cancel();
  const timer = setTimeout(cancel, options.method ? 60000 : 25000);
  try {
    const response = await fetch(path, {
      credentials: 'same-origin', method: options.method, signal: abort.signal,
      headers: options.body ? { 'Content-Type': 'application/json' } : undefined,
      body: options.body ? JSON.stringify(options.body) : undefined,
    });
    let body: RecordData;
    try { body = await response.json(); } catch { body = {}; }
    if (!response.ok) {
      const detail = typeof body.error === 'string' ? body.error : body.error?.message;
      const error: ApiError = new Error(detail || body.message || `请求未成功（${response.status}）`);
      error.status = response.status; error.code = body.code; error.data = body;
      if (response.status === 401 && path !== '/api/login' && generation === sessionGeneration) showLogin();
      throw error;
    }
    return body;
  } catch (caught) {
    const error = asError(caught);
    if (error.name === 'AbortError' && !options.signal?.aborted) {
      const timedOut: ApiError = new Error('连接超时，操作结果需要确认'); timedOut.code = 'timeout'; throw timedOut;
    }
    throw error;
  } finally {
    clearTimeout(timer); options.signal?.removeEventListener('abort', cancel);
  }
}
function cancelDetail(): void {
  historyGeneration++;
  hasOlderHistory = false;
  clearTimeout(detailTimer); detailGeneration++; olderGeneration++;
  detailController?.abort(); detailController = null; detailRefreshQueued = false;
  update({ loadingDetail: false, loadingOlder: false, turnHistory: {}, itemDetails: {} });
}
function showLogin(): void {
  uploadController?.abort(); uploadController = null;
  saveDraft(); sessionGeneration++; listGeneration++; cancelDetail();
  // 旧 HTTP 请求可能仍在网络中。解除的是页面提交标记，操作编号继续保留，
  // 重新登录后只能主动查询；旧请求完成时不能再清草稿、切换会话或覆盖提示。
  inflight.clear(); queryingOperation = null;
  clearTimeout(listTimer); clearTimeout(searchTimer);
  source?.close(); source = null;
  update({ phase: 'login', streamConnected: false, loginBusy: false, newDialogOpen: false, sidebarOpen: false, loadingThreads: false,
    sessionOptions: {}, newSettings: { approvalsReviewer: 'auto_review' }, loadingOptions: false, upload: null });
}

/**
 * token 参数立即从地址移除，既兼容旧 query 链接，也支持不进入 HTTP 请求的 fragment。
 * 按原始参数段删除，保留其他参数和锚点的编码；重复、空 token 也先清除再拒绝。
 */
interface LoginAccess { present: boolean; password?: string; error?: string }
function consumeLoginUrl(): LoginAccess {
  const url = new URL(window.location.href);
  const tokens: string[] = [];
  const removeToken = (component: string) => component.split('&').filter(part => {
    const params = new URLSearchParams(part);
    if (!params.has('token')) return true;
    tokens.push(...params.getAll('token')); return false;
  }).join('&');
  const query = removeToken(url.search.slice(1));
  const fragment = removeToken(url.hash.slice(1));
  if (!tokens.length) return { present: false };
  url.search = query; url.hash = fragment;
  try { window.history.replaceState(window.history.state, '', `${url.pathname}${url.search}${url.hash}`); }
  catch { return { present: true, error: '无法清理登录链接，请手动输入访问口令。' }; }
  if (tokens.length !== 1) return { present: true, error: '登录链接包含多个访问口令，请使用主机生成的新链接或手动登录。' };
  if (tokens[0] === '') return { present: true, error: '登录链接中的访问口令为空，请手动输入访问口令。' };
  return { present: true, password: tokens[0] };
}
async function bootstrap(access: LoginAccess): Promise<void> {
  let password = access.password;
  delete access.password;
  const generation = sessionGeneration;
  update({ phase: 'loading', loginBusy: access.present, loginError: '' });
  try {
    if (access.error) throw new Error(access.error);
    if (access.present) {
      await api('/api/login', { method: 'POST', body: { password } });
      password = undefined;
      if (generation === sessionGeneration && active) await enterWorkspace();
    } else {
      const result = await api('/api/session');
      if (generation !== sessionGeneration || !active) return;
      if (result.authenticated) await enterWorkspace(); else showLogin();
    }
  } catch (caught) {
    if (generation !== sessionGeneration || !active) return;
    const error = asError(caught);
    showLogin();
    // 自动登录不显示服务端原文，防止错误返回意外回显 URL 中的一次性凭据。
    update({ loginError: access.present
      ? access.error || (error.status === 401 ? '登录链接中的访问口令无效，请手动输入主机上的访问口令。'
        : error.status === 429 ? '登录尝试过多，请稍后再试。' : '自动登录未完成，请手动输入访问口令重试。')
      : error.message || '暂时无法连接主机。' });
  } finally {
    password = undefined;
    if (active && generation === sessionGeneration) update({ loginBusy: false });
  }
}
async function enterWorkspace(): Promise<void> {
  const generation = ++sessionGeneration;
  update({ phase: 'ready', loginBusy: false, loginError: '', notice: null });
  await refreshAll();
  if (generation !== sessionGeneration || state.phase !== 'ready' || !active) return;
  openEvents();
  const selected = storage.get('selected-thread');
  if (selected) await selectThread(selected);
}
async function loadStatus(): Promise<void> {
  const generation = sessionGeneration;
  const status = await api('/api/status');
  if (generation === sessionGeneration && state.phase === 'ready') update({ status });
}
async function loadProjects(): Promise<void> {
  const generation = sessionGeneration;
  const result = await api('/api/projects');
  if (generation !== sessionGeneration || state.phase !== 'ready') return;
  const projects = result.data || [];
  // 空字符串现在表示用户明确选择“无项目”，刷新不能把它替换为第一个项目。
  // 已选项目若被移除，保留原选择交给创建时校验，避免悄悄改成另一种创建方式。
  update({ projects });
}
async function refreshAll(): Promise<void> {
  const generation = sessionGeneration;
  const results = await Promise.allSettled([loadStatus(), loadProjects(), loadThreads()]);
  if (generation !== sessionGeneration || state.phase !== 'ready') return;
  for (const result of results) if (result.status === 'rejected') notice(asError(result.reason).message, 'error');
}

/** 列表查询使用世代号；旧项目、旧搜索和旧分页结果都不能覆盖当前筛选。 */
async function loadThreads(append = false): Promise<void> {
  if (state.phase !== 'ready' || (append && (state.loadingThreads || !state.threadCursor))) return;
  const generation = ++listGeneration;
  const session = sessionGeneration;
  const params = new URLSearchParams();
  params.set('activity', '1');
  if (state.projectId) params.set('projectId', state.projectId);
  if (state.search.trim()) params.set('search', state.search.trim());
  if (state.archived) params.set('archived', 'true');
  if (append && state.threadCursor) params.set('cursor', state.threadCursor);
  update({ loadingThreads: true });
  try {
    const result = await api(`/api/threads?${params}`);
    if (generation !== listGeneration || session !== sessionGeneration) return;
    const items: Thread[] = result.data || [];
    items.forEach(thread => observeCompletion(thread));
    update({ threads: append ? mergeById([...state.threads, ...items]) : items, threadCursor: result.nextCursor || null });
  } catch (error) {
    if (generation === listGeneration && session === sessionGeneration) throw error;
  } finally {
    if (generation === listGeneration && session === sessionGeneration) update({ loadingThreads: false });
  }
}
function mergeById<T extends { id: string }>(items: T[]): T[] {
  return [...new Map(items.map(item => [String(item.id), item])).values()];
}
async function selectThread(threadId: string): Promise<void> {
  if (state.phase !== 'ready') return;
  const session = sessionGeneration;
  saveDraft(); cancelDetail();
  update({ selected: { ...(state.threads.find(thread => thread.id === threadId) || {}), id: threadId },
    turns: [], turnCursor: null, detailError: '', draft: storage.get(`draft:${threadId}`) || '', attachments: savedAttachments(threadId), sidebarOpen: false, notice: null });
  storage.set('selected-thread', threadId);
  await refreshDetail();
  if (session !== sessionGeneration || state.selected?.id !== threadId) return;
  const pending = pendingOperation(threadId);
  if (pending && !state.detailError) notice('上一次操作的结果待确认，请查询后继续。草稿已保留。', 'info', pending.id);
}
/** 详情刷新串行合并；切换会话、退出登录会取消只读请求并废弃旧响应。 */
async function refreshDetail(): Promise<void> {
  if (!state.selected || state.phase !== 'ready') return;
  if (state.loadingDetail) { detailRefreshQueued = true; return; }
  const threadId = state.selected.id;
  const generation = ++detailGeneration;
  const revision = liveRevision;
  const controller = new AbortController(); detailController = controller;
  update({ loadingDetail: true });
  try {
    const result = await api(`/api/threads/${encodeURIComponent(threadId)}?view=timeline`, { signal: controller.signal });
    if (generation !== detailGeneration || state.selected?.id !== threadId) return;
    const requests: RequestItem[] = (result.requests || []).map((request: RequestItem) => ({ ...request, id: String(request.id) }));
    const previousError = state.detailError;
    const latest = result.turns?.at(-1);
    const selected = { ...state.selected, ...result.thread } as Thread;
    // 兼容没有增强摘要的旧主机，仅用实际读到的最新轮次补齐，绝不从更新时间猜测完成。
    if (!selected.activity?.lastTurn && latest?.id) selected.activity = { ...selected.activity, lastTurn: { id: latest.id, status: latest.status } };
    observeCompletion(selected);
    update({
      selected,
      threads: state.threads.map(thread => thread.id === threadId ? { ...thread, ...selected } : thread),
      turns: mergeHistorySnapshot(result.turns || [], revision !== liveRevision), turnCursor: hasOlderHistory ? state.turnCursor : result.nextCursor || null, detailError: '',
      requests: [...state.requests.filter(request => request.threadId !== threadId), ...requests],
      notice: previousError && state.notice?.message === previousError ? null : state.notice,
    });
  } catch (caught) {
    if (controller.signal.aborted || generation !== detailGeneration || state.selected?.id !== threadId) return;
    const error = asError(caught);
    const detailError = error.status || error.code === 'timeout'
      ? error.message || '暂时无法读取对话，请稍后重试。' : '暂时无法读取对话，请检查主机连接后重试。';
    update({ detailError }); notice(detailError, 'error');
  } finally {
    if (generation === detailGeneration && state.selected?.id === threadId) {
      detailController = null; update({ loadingDetail: false });
      if (detailRefreshQueued) { detailRefreshQueued = false; void refreshDetail(); }
    }
  }
}
function scheduleDetailRefresh(): void {
  clearTimeout(detailTimer); detailTimer = setTimeout(() => { void refreshDetail(); }, 300);
}
function scheduleListRefresh(): void {
  clearTimeout(listTimer); listTimer = setTimeout(() => { void safe(() => loadThreads()); }, 600);
}
async function loadOlderTurns(): Promise<void> {
  if (!state.selected || !state.turnCursor || state.loadingOlder || state.loadingDetail || state.phase !== 'ready') return;
  const threadId = state.selected.id; const cursor = state.turnCursor;
  const generation = ++olderGeneration; const detail = detailGeneration;
  update({ loadingOlder: true });
  try {
    const result = await api(`/api/threads/${encodeURIComponent(threadId)}/turns?view=timeline&cursor=${encodeURIComponent(cursor)}`);
    if (state.selected?.id !== threadId || generation !== olderGeneration || detail !== detailGeneration) return;
    hasOlderHistory = true;
    update({ turns: mergeById<Turn>([...(result.data || []), ...state.turns]), turnCursor: result.nextCursor || null });
  } catch (error) {
    if (generation === olderGeneration && state.selected?.id === threadId) throw error;
  } finally {
    if (generation === olderGeneration && state.selected?.id === threadId) update({ loadingOlder: false });
  }
}

/** 摘要刷新不能覆盖请求期间或此前已显示的流式工具与正文；旧主机的完整快照仍可直接显示。 */
function mergeHistorySnapshot(snapshot: Turn[], preserveLive: boolean): Turn[] {
  const merged = snapshot.map(turn => {
    const previous = state.turns.find(value => value.id === turn.id);
    if (!previous || (!['summary', 'timeline'].includes(turn.itemsView) && !preserveLive)) return turn;
    return { ...turn, items: mergeById((preserveLive ? [...(turn.items || []), ...(previous.items || [])]
      : [...(previous.items || []), ...(turn.items || [])]) as (RecordData & { id: string })[]) };
  });
  // 摘要后台刷新不撤掉已翻出的历史；分页游标仍指向用户读到的最早一页。
  if (hasOlderHistory) return mergeById([...state.turns, ...merged]);
  return preserveLive ? [...merged, ...state.turns.filter(turn => !snapshot.some(value => value.id === turn.id))] : merged;
}

/** 用户展开才请求该轮；分页、重试和在途去重共用状态，世代与对象身份阻止旧会话响应回填。 */
async function loadTurnHistory(turnId: string): Promise<void> {
  if (!state.selected || state.phase !== 'ready') return;
  const previous = state.turnHistory?.[turnId] || { items: [], loaded: false, loading: false, nextCursor: null, error: '' };
  if (previous.loading || (previous.loaded && !previous.nextCursor)) return;
  const threadId = state.selected.id; const session = sessionGeneration; const generation = historyGeneration;
  const pending = { ...previous, loading: true, error: '' };
  update({ turnHistory: { ...state.turnHistory, [turnId]: pending } });
  const current = () => session === sessionGeneration && generation === historyGeneration
    && state.selected?.id === threadId && state.turnHistory?.[turnId] === pending;
  try {
    const query = previous.nextCursor ? `?cursor=${encodeURIComponent(previous.nextCursor)}` : '';
    const result = await api(`/api/threads/${encodeURIComponent(threadId)}/turns/${encodeURIComponent(turnId)}/items${query}`);
    if (!current()) return;
    update({ turnHistory: { ...state.turnHistory, [turnId]: { items: mergeById([...(previous.items || []), ...(result.data || [])]), loaded: true, loading: false, nextCursor: result.nextCursor || null, error: '' } } });
  } catch {
    if (current()) update({ turnHistory: { ...state.turnHistory, [turnId]: { ...previous, loading: false, error: '读取执行过程失败，请重试。' } } });
  }
}

/** 单条点击触发读取；在途去重和对象身份校验覆盖 A→B→A、退出登录与条目状态变化。 */
async function loadItemDetail(turnId: string, itemId: string): Promise<void> {
  if (!state.selected || state.phase !== 'ready') return;
  const key = `${turnId}/${itemId}`; const previous = state.itemDetails?.[key];
  if (previous?.loading || previous?.loaded) return;
  const threadId = state.selected.id; const session = sessionGeneration; const generation = historyGeneration;
  const pending = { loading: true, loaded: false, error: '' };
  update({ itemDetails: { ...state.itemDetails, [key]: pending } });
  const current = () => session === sessionGeneration && generation === historyGeneration
    && state.selected?.id === threadId && state.itemDetails?.[key] === pending;
  try {
    const record = state.turns.find(turn => turn.id === turnId)?.items?.find(item => item.id === itemId);
    const query = record && Object.hasOwn(record, 'detailBeforeId') ? `?before=${encodeURIComponent(record.detailBeforeId || '')}` : '';
    const result = await api(`/api/threads/${encodeURIComponent(threadId)}/turns/${encodeURIComponent(turnId)}/items/${encodeURIComponent(itemId)}${query}`);
    if (!current()) return;
    if (result.item?.id !== itemId) throw new Error('执行记录不匹配');
    update({ itemDetails: { ...state.itemDetails, [key]: { loading: false, loaded: true, item: result.item, error: '' } } });
  } catch {
    if (current()) update({ itemDetails: { ...state.itemDetails, [key]: { loading: false, loaded: false, error: '读取工具详情失败，请重试。' } } });
  }
}

/**
 * 每次写入先记录 operationId；HTTP 失败不等于后端没有执行。
 * 只有明确的 4xx 拒绝才解除等待，超时、断线及 unknown 一律保留编号，后续只 GET 查询。
 */
async function writeOperation(path: string, payload: RecordData, operation: Operation): Promise<RecordData | null> {
  if (pendingOperation(operation.threadId)) return null;
  const generation = sessionGeneration;
  inflight.set(operation.id, operation);
  saveOperations([...state.operations, operation]);
  try {
    const result = await api(path, { method: 'POST', body: { ...payload, operationId: operation.id } });
    if (generation !== sessionGeneration) return null;
    if (result.status === 'unknown' || result.status === 'pending') {
      if (generation === sessionGeneration) notice('请求已提交，结果待确认。请查询结果，避免重复执行。', 'info', operation.id);
      return null;
    }
    removeOperation(operation.id);
    return generation === sessionGeneration ? result : null;
  } catch (caught) {
    if (generation !== sessionGeneration) return null;
    const error = asError(caught);
    if (error.status && error.status >= 400 && error.status < 500 && !['operation_unknown', 'RESULT_UNKNOWN'].includes(error.code || '')) {
      removeOperation(operation.id);
      if (generation === sessionGeneration) {
        notice(error.message, 'error');
        if (error.status === 409) scheduleDetailRefresh();
      }
    } else if (generation === sessionGeneration) notice('操作结果待确认，草稿已保留。请先查询结果。', 'info', operation.id);
    return null;
  } finally {
    inflight.delete(operation.id);
    if (generation === sessionGeneration) update({});
  }
}
function finishSentDraft(operation: Operation): void {
  const key = `draft:${operation.threadId}`;
  if ((storage.get(key) || '').trim() === operation.text) storage.remove(key);
  if (state.selected?.id === operation.threadId && state.draft.trim() === operation.text) update({ draft: '' });
  if (operation.threadId && Array.isArray(operation.attachments)) {
    // 只清除此操作实际发送的附件；发送期间新加入的内容不被旧回执清空。
    saveAttachments(operation.threadId, savedAttachments(operation.threadId).filter(item => !operation.attachments.includes(item.id)));
  }
}
async function sendMessage(): Promise<void> {
  const generation = sessionGeneration;
  const thread = state.selected;
  const capabilities = threadCapabilities(thread);
  const text = state.draft.trim();
  const files = [...(state.attachments || [])];
  if (!thread || (!text && !files.length) || !connected(state) || !capabilities.send || (thread.activeTurnId && !capabilities.steer)
    || state.sending || state.upload || state.loadingDetail || state.detailError || pendingOperation(thread.id)) return;
  saveDraft();
  if (files.length) {
    const controller = new AbortController(); uploadController = controller;
    update({ upload: { threadId: thread.id, label: '正在准备附件…' } });
    try {
      for (const [index, item] of files.entries()) {
        if (!item.uploaded) {
          update({ upload: { threadId: thread.id, label: `正在上传 ${index + 1}/${files.length}：${item.name}` } });
          const uploaded = await uploadAttachment(thread.id, item, controller.signal);
          if (generation !== sessionGeneration) return;
          files[index] = { ...item, uploaded, image: uploaded.image === true };
          saveAttachments(thread.id, files);
        }
      }
    } catch (caught) {
      if (generation === sessionGeneration) notice(asError(caught).message || '上传失败，附件和草稿已保留，请重试。', 'error');
      return;
    } finally {
      if (uploadController === controller) { uploadController = null; update({ upload: null }); }
    }
    // 上传期间切换会话、掉线或开始新轮次时停在草稿阶段，重新发送时复用已上传编号。
    if (generation !== sessionGeneration || state.selected?.id !== thread.id || !connected(state)
      || !threadCapabilities(state.selected).send || state.loadingDetail || state.detailError
      || state.selected.activeTurnId !== thread.activeTurnId || pendingOperation(thread.id)) return;
  }
  const controlTarget = thread.controlTarget || 'shared';
  const attachments = files.map(item => item.id);
  const operation: Operation = { id: operationId(), threadId: thread.id, kind: 'send', text, attachments, controlTarget, createdAt: Date.now() };
  const result = await writeOperation(`/api/threads/${encodeURIComponent(thread.id)}/send`,
    { text, ...(attachments.length ? { attachments } : {}), expectedControlTarget: controlTarget, expectedTurnId: thread.activeTurnId || null }, operation);
  if (!result || generation !== sessionGeneration) return;
  finishSentDraft(operation);
  if (state.selected?.id === thread.id) {
    const activeTurnId = result.turnId || state.selected.activeTurnId;
    update({ selected: { ...state.selected, activeTurnId, status: activeTurnId ? 'active' : state.selected.status }, notice: null });
    scheduleDetailRefresh();
  }
  scheduleListRefresh();
}
async function stopTask(): Promise<void> {
  const generation = sessionGeneration;
  const thread = state.selected;
  if (!thread || !thread.activeTurnId || !threadCapabilities(thread).interrupt || !connected(state)
    || state.loadingDetail || state.detailError || pendingOperation(thread.id)) return;
  const result = await writeOperation(`/api/threads/${encodeURIComponent(thread.id)}/interrupt`, { turnId: thread.activeTurnId },
    { id: operationId(), threadId: thread.id, kind: 'interrupt', createdAt: Date.now() });
  if (result && generation === sessionGeneration) { notice('已请求停止，正在等待任务确认。'); scheduleDetailRefresh(); }
}
async function respondToRequest(stale: RequestItem, response: RecordData): Promise<void> {
  const generation = sessionGeneration;
  // React 表单闭包可能引用旧快照；提交前按 ID 重新检查当前归属及可用状态。
  const request = state.requests.find(item => String(item.id) === String(stale.id));
  if (!request || requestBlocked(state, request)) return;
  update({ requests: state.requests.map(item => item.id === request.id ? { ...item, status: 'submitting' } : item) });
  const result = await writeOperation(`/api/requests/${encodeURIComponent(request.id)}/respond`, { response },
    { id: operationId(), threadId: request.threadId, requestId: request.id, kind: 'response', createdAt: Date.now() });
  if (generation !== sessionGeneration) return;
  if (!result && !pendingOperation(request.threadId)) {
    update({ requests: state.requests.map(item => item.id === request.id ? { ...item, status: 'pending' } : item) });
  }
  scheduleDetailRefresh();
}
async function queryOperation(id?: string): Promise<void> {
  const target = id || state.notice?.operationId || pendingOperation()?.id;
  if (!target || queryingOperation || state.phase !== 'ready') return;
  const generation = sessionGeneration;
  const query = { id: target, generation }; queryingOperation = query;
  try {
    const result = await api(`/api/operations/${encodeURIComponent(target)}`);
    if (generation !== sessionGeneration) return;
    const operation = state.operations.find(item => item.id === target);
    if (['accepted', 'completed', 'succeeded', 'success'].includes(result.status)) {
      removeOperation(target);
      if (operation?.kind === 'send') finishSentDraft(operation);
      notice('已确认：操作已被接受。');
      if (operation?.kind === 'create' && result.result?.thread?.id) {
        // 超时后查询确认的无项目会话也要回到全部列表，避免仍被之前的项目筛选隐藏。
        clearTimeout(searchTimer);
        update({ projectId: result.result.thread.projectId || '', archived: false, search: '', threadCursor: null });
        // 立即换代读取列表，让旧项目请求和分页游标失效；不能等待延迟刷新时再处理。
        await safe(() => loadThreads());
        if (generation === sessionGeneration) await selectThread(result.result.thread.id);
      }
      else await refreshDetail();
      if (generation === sessionGeneration) scheduleListRefresh();
    } else if (['failed', 'rejected'].includes(result.status)) {
      removeOperation(target);
      notice(`已确认操作未成功：${typeof result.error === 'string' ? result.error : result.error?.message || '请检查当前状态后重新操作。'}`, 'error');
      await refreshDetail();
    } else notice('结果仍待确认。请先核对会话历史；这里不会自动重发。', 'info', target, true);
  } catch (caught) {
    if (generation !== sessionGeneration) return;
    const error = asError(caught);
    notice(error.status === 404 ? '没有查到该操作的记录。请核对会话历史后再决定是否重新发送。' : error.message, 'info', target, error.status === 404);
  } finally {
    // 同一个编号在重新登录后可以再次查询，旧查询的 finally 不得解锁新查询。
    if (queryingOperation === query) queryingOperation = null;
  }
}

/** SSE 只更新状态；重连后的快照负责校准，任何事件都不会自动补发 POST。 */
function openEvents(): void {
  source?.close();
  const stream = new EventSource('/api/events?view=timeline'); source = stream;
  stream.onopen = () => {
    if (source !== stream || state.phase !== 'ready') return;
    update({ streamConnected: true, notice: state.notice?.message === disconnectNotice ? null : state.notice });
    void safe(() => loadStatus()); void safe(() => loadThreads()); void refreshDetail();
  };
  stream.onerror = () => {
    if (source !== stream || state.phase !== 'ready') return;
    update({ streamConnected: false }); notice(disconnectNotice);
    if (Date.now() - lastAuthCheck > 15000) {
      lastAuthCheck = Date.now();
      const generation = sessionGeneration;
      void api('/api/session').then(session => {
        if (generation === sessionGeneration && !session.authenticated) showLogin();
      }).catch(() => { /* 保留断线提示，EventSource 自行重新建立只读连接。 */ });
    }
  };
  stream.onmessage = event => {
    if (source !== stream || state.phase !== 'ready') return;
    let message: RecordData;
    try { message = JSON.parse(event.data); } catch { return; }
    if (message.kind === 'status') update({ status: message.data || { connected: false } });
    else if (message.kind === 'resync') { void safe(() => loadThreads()); void refreshDetail(); }
    else if (message.kind === 'request' && message.request?.id !== undefined) {
      const request: RequestItem = { ...message.request, id: String(message.request.id) };
      const known = state.requests.some(item => item.id === request.id);
      update({ requests: mergeById([...state.requests, request]), status: { ...state.status, pendingCount: Number(state.status.pendingCount || 0) + (known ? 0 : 1) } });
      scheduleListRefresh();
    } else if (message.kind === 'request-resolved') {
      const id = String(message.id); const known = state.requests.some(request => request.id === id);
      update({ requests: state.requests.filter(request => request.id !== id), status: { ...state.status, pendingCount: Math.max(0, Number(state.status.pendingCount || 0) - (known ? 1 : 0)) } });
      scheduleListRefresh();
    } else if (message.kind === 'protocol') processProtocol(message.method, message.params || {});
  };
}
function mergeTurn(turns: Turn[], id: string, incoming: Partial<Turn> = {}): Turn[] {
  const previous = turns.find(turn => turn.id === id) || { id, status: 'inProgress', itemsView: 'timeline', items: [] };
  const merged: Turn = { ...previous, ...incoming, id, items: mergeById([...(previous.items || []), ...(incoming.items || [])] as (RecordData & { id: string })[]) };
  return turns.some(turn => turn.id === id) ? turns.map(turn => turn.id === id ? merged : turn) : [...turns, merged];
}
function processProtocol(method: string, params: RecordData): void {
  liveRevision++;
  const threadId = params.threadId || params.thread?.id;
  if (['turn/started', 'turn/completed'].includes(method)) {
    const turn = params.turn || { id: params.turnId, status: method === 'turn/started' ? 'inProgress' : undefined };
    if (turn.id) {
      const stamp = (thread: Thread): Thread => ({ ...thread, activity: { ...thread.activity, lastTurn: { id: turn.id, status: turn.status } },
        status: method === 'turn/started' ? 'active' : thread.activeTurnId === turn.id ? turn.status === 'failed' ? 'systemError' : 'idle' : thread.status,
        activeTurnId: method === 'turn/started' ? turn.id : thread.activeTurnId === turn.id ? null : thread.activeTurnId });
      const threads = state.threads.map(thread => thread.id === threadId ? stamp(thread) : thread);
      const summary = threads.find(thread => thread.id === threadId) || { id: threadId, activity: { lastTurn: turn } };
      observeCompletion(summary, true);
      update({ threads, ...(state.selected && state.selected.id === threadId ? { selected: stamp(state.selected) } : {}) });
      scheduleListRefresh();
    }
  }
  if (['thread/started', 'thread/name/updated', 'thread/archived'].includes(method)) scheduleListRefresh();
  if (method === 'thread/name/updated') {
    // 上游名称字段可能随协议演进；以生产 HTTP 详情的标准化 thread.title 为准，
    // 同时刷新 selected 和侧栏，避免只更新列表后主标题永久保留旧名称。
    if (state.selected?.id === threadId) scheduleDetailRefresh();
    return;
  }
  if (method === 'thread/status/changed') update({ threads: state.threads.map(thread => thread.id === threadId ? { ...thread, status: statusType(params.status) } : thread) });
  if (!state.selected || threadId !== state.selected.id) return;
  let selected = { ...state.selected }; let turns = state.turns;
  if (method === 'thread/settings/updated') {
    // 桌面或其他移动端修改后及时同步，仅展示已由主机确认的设置。
    selected.settings = params.threadSettings || {};
  }
  else if (method === 'thread/status/changed') selected.status = statusType(params.status);
  else if (method === 'turn/started' || method === 'turn/completed') {
    const turn: Turn = params.turn || { id: params.turnId };
    if (!turn.id) return;
    // 轮次阶段切换使已读取的详情失效；仍展开的面板会重新读取，其余保持按需。
    const history = { ...state.turnHistory }; delete history[turn.id];
    const details = Object.fromEntries(Object.entries(state.itemDetails || {}).filter(([key]) => !key.startsWith(turn.id + '/')));
    update({ turnHistory: history, itemDetails: details });
    turns = mergeTurn(turns, turn.id, turn);
    if (method === 'turn/started') { selected.activeTurnId = turn.id; selected.status = 'active'; }
    else {
      if (selected.activeTurnId === turn.id) { selected.activeTurnId = null; selected.status = turn.status === 'failed' ? 'systemError' : 'idle'; }
      scheduleDetailRefresh(); scheduleListRefresh();
    }
  } else if (method === 'item/started' || method === 'item/completed') {
    const id = params.turnId || selected.activeTurnId || 'live';
    const details = { ...state.itemDetails }; delete details[`${id}/${params.item?.id}`];
    update({ itemDetails: details });
    const previous = turns.find(turn => turn.id === id)?.items || [];
    const exists = previous.some(item => item.id === params.item?.id);
    const items = exists ? previous.map(item => item.id === params.item?.id ? { ...item, ...params.item } : item)
      : params.item ? [...previous, params.item] : previous;
    turns = mergeTurn(turns, id, { items });
  } else if (method === 'item/agentMessage/delta' || method === 'item/commandExecution/outputDelta') {
    const id = params.turnId || selected.activeTurnId || 'live';
    const previous = turns.find(turn => turn.id === id)?.items || [];
    const existing = previous.find(item => item.id === params.itemId);
    const item = { ...(existing || { id: params.itemId, type: method.includes('agentMessage') ? 'agentMessage' : 'commandExecution', phase: 'commentary', status: 'inProgress' }) };
    const field = item.type === 'agentMessage' ? 'text' : 'aggregatedOutput';
    item[field] = (String(item[field] || '') + String(params.delta || '')).slice(-1_000_000);
    turns = mergeTurn(turns, id, { items: existing ? previous.map(value => value.id === item.id ? item : value) : [...previous, item] });
  } else return;
  update({ selected, turns });
}

async function createThread(): Promise<void> {
  if (!connected(state) || state.creating) return;
  const generation = sessionGeneration;
  const pending = pendingOperation('__new__');
  if (pending) { update({ newDialogOpen: false }); notice('上一次新建会话的结果待确认，请先查询。', 'info', pending.id); return; }
  const projectId = state.newProjectId;
  if (projectId && !state.projects.some(project => project.id === projectId)) { update({ newError: '所选项目已不可用，请重新选择项目或选择“无项目”。' }); return; }
  // 无项目时省略字段，由共享后端使用其默认工作目录；不传入界面的占位值或其他项目。
  const result = await writeOperation('/api/threads', { ...(projectId ? { projectId } : {}), settings: state.newSettings }, { id: operationId(), threadId: '__new__', kind: 'create', createdAt: Date.now() });
  if (generation !== sessionGeneration) return;
  update({ newDialogOpen: false });
  if (result?.thread?.id) {
    storage.set('session-settings', JSON.stringify(state.newSettings));
    clearTimeout(searchTimer);
    update({ projectId, archived: false, search: '' });
    await safe(() => loadThreads());
    if (generation === sessionGeneration) await selectThread(result.thread.id);
  }
}

/** 按需读取目录，三项选择使用主机的真实模型列表；不把完整主机配置交给浏览器。 */
async function loadSessionOptions(): Promise<void> {
  if (state.loadingOptions || state.sessionOptions.models) return;
  const generation = sessionGeneration;
  update({ loadingOptions: true });
  try {
    const options = await api('/api/session-options');
    if (generation !== sessionGeneration) return;
    let saved: RecordData = {};
    try { saved = JSON.parse(storage.get('session-settings') || '{}'); } catch { /* 损坏的偏好使用默认值。 */ }
    update({ sessionOptions: options, newSettings: { ...options.defaults, ...saved, ...state.newSettings } });
  } finally {
    if (generation === sessionGeneration) update({ loadingOptions: false });
  }
}

/** 设置写入也走操作台账；超时保留原编号查询，不自动重复更新或误报已保存。 */
async function updateSessionSettings(threadId: string, settings: RecordData): Promise<boolean> {
  if (state.selected?.id !== threadId || !connected(state) || !threadCapabilities(state.selected).send || pendingOperation(threadId)) return false;
  const generation = sessionGeneration;
  const result = await writeOperation(`/api/threads/${encodeURIComponent(threadId)}/settings`, { settings }, { id: operationId(), threadId, kind: 'settings', createdAt: Date.now() });
  if (!result || generation !== sessionGeneration || state.selected?.id !== threadId) return false;
  update({ selected: { ...state.selected, settings: result.settings } });
  const actual = result.settings || {};
  notice(settings.approvalsReviewer && actual.approvalsReviewer && settings.approvalsReviewer !== actual.approvalsReviewer
    ? `主机限制了所选审核模式，当前仍使用${actual.approvalsReviewer === 'user' ? '请求批准' : '主机返回的审核模式'}。`
    : isThreadActive(state.selected) ? '设置已保存，从下一轮对话生效；当前审批保持原设置。' : '会话设置已保存。');
  return true;
}
/** UI 事件无需另写 catch；异常在当前工作台反馈，不产生未处理 Promise。 */
async function safe(action: () => Promise<unknown>): Promise<void> {
  const generation = sessionGeneration;
  try { await action(); }
  catch (error) { if (generation === sessionGeneration && state.phase === 'ready') notice(asError(error).message, 'error'); }
}
function bindEvents(): () => void {
  const online = () => { if (state.phase === 'ready') void safe(() => loadStatus()); };
  const offline = () => { update({ streamConnected: false }); };
  const visibility = () => { if (!document.hidden && state.phase === 'ready') { void safe(() => loadStatus()); void safe(() => loadThreads()); void refreshDetail(); } };
  window.addEventListener('beforeunload', saveDraft); window.addEventListener('online', online); window.addEventListener('offline', offline);
  document.addEventListener('visibilitychange', visibility);
  return () => {
    window.removeEventListener('beforeunload', saveDraft); window.removeEventListener('online', online); window.removeEventListener('offline', offline);
    document.removeEventListener('visibilitychange', visibility);
  };
}
function initialize(): () => void {
  mountCount++; cleanupGeneration++;
  if (!active) {
    active = true; unbindEvents = bindEvents();
    let access: LoginAccess = { present: false };
    if (!initializedOnce) {
      initializedOnce = true;
      // 清地址栏先于任何网络请求；存储中只恢复已知操作字段，拒绝意外的任意负载。
      access = consumeLoginUrl();
      try {
        const saved = JSON.parse(storage.get('pending-operations') || '[]');
        const operations: Operation[] = Array.isArray(saved) ? saved.filter(value => value && typeof value.id === 'string' && typeof value.kind === 'string').map(value => ({
          id: value.id, kind: value.kind, threadId: value.threadId, text: value.text,
          requestId: value.requestId, controlTarget: value.controlTarget, createdAt: value.createdAt,
          attachments: Array.isArray(value.attachments) ? value.attachments.filter((id: unknown) => typeof id === 'string') : [],
        })) : [];
        update({ operations });
      } catch { storage.remove('pending-operations'); }
    }
    void bootstrap(access);
  }
  let released = false;
  return () => {
    if (released) return;
    released = true; mountCount--;
    const generation = ++cleanupGeneration;
    // StrictMode 的 effect → cleanup → effect 在同一轮执行；延后一微任务清理，
    // 第二次绑定会取消清理，因而 URL 登录 POST 和 SSE 均只建立一次。
    queueMicrotask(() => {
      if (mountCount || generation !== cleanupGeneration) return;
      saveDraft(); active = false; sessionGeneration++; listGeneration++;
      uploadController?.abort(); uploadController = null;
      inflight.clear(); queryingOperation = null;
      cancelDetail(); clearTimeout(listTimer); clearTimeout(searchTimer);
      source?.close(); source = null; unbindEvents?.(); unbindEvents = null;
      update({ streamConnected: false, loadingThreads: false, upload: null });
    });
  };
}

export const actions = {
  initialize,
  async login(password: string): Promise<void> {
    if (state.loginBusy) return;
    const generation = sessionGeneration;
    update({ loginBusy: true, loginError: '' });
    try {
      await api('/api/login', { method: 'POST', body: { password } });
      if (generation === sessionGeneration && active) await enterWorkspace();
    }
    catch (error) { if (generation === sessionGeneration) update({ loginError: asError(error).message || '无法连接主机，请稍后重试。' }); }
    finally { if (generation === sessionGeneration) update({ loginBusy: false }); }
  },
  logout: () => safe(async () => {
    const generation = sessionGeneration;
    saveDraft(); await api('/api/logout', { method: 'POST', body: {} });
    if (generation === sessionGeneration) showLogin();
  }),
  setProject(id: string): void { clearTimeout(searchTimer); update({ projectId: id, threadCursor: null }); void safe(() => loadThreads()); },
  setSearch(value: string): void {
    clearTimeout(searchTimer); listGeneration++;
    update({ search: value, threadCursor: null, loadingThreads: false });
    searchTimer = setTimeout(() => { void safe(() => loadThreads()); }, 250);
  },
  setArchived(archived: boolean): void { clearTimeout(searchTimer); update({ archived, threadCursor: null }); void safe(() => loadThreads()); },
  refresh: () => safe(refreshAll),
  loadMoreThreads: () => safe(() => loadThreads(true)),
  selectThread: (id: string) => safe(() => selectThread(id)),
  loadOlderTurns: () => safe(loadOlderTurns),
  loadTurnHistory,
  loadItemDetail,
  setDraft(draft: string): void { update({ draft }); saveDraft(); },
  addAttachments(files: File[]): void {
    const thread = state.selected;
    if (!thread || !threadCapabilities(thread).send || state.sending || state.upload || pendingOperation(thread.id)) return;
    const current = state.attachments || [];
    if (files.length + current.length > maxAttachments) { notice(`每条消息最多添加 ${maxAttachments} 个附件。`, 'error'); return; }
    saveAttachments(thread.id, [...current, ...files.map(file => ({ id: operationId(), name: file.name, size: file.size,
      image: /^image\/(png|jpeg|gif|webp)$/.test(file.type) || /\.(png|jpe?g|gif|webp)$/i.test(file.name), file }))]);
  },
  removeAttachment(id: string): void {
    if (state.selected && !state.sending && !state.upload && !pendingOperation()) saveAttachments(state.selected.id, (state.attachments || []).filter(item => item.id !== id));
  },
  markRead(threadId: string, completion: string): void {
    if (state.selected?.id !== threadId || state.loadingDetail || state.detailError || document.hidden || state.sidebarOpen || state.newDialogOpen
      || completedTurnId(state.selected) !== completion || !state.turns.some(turn => turn.id === completion && turn.status === 'completed')) return;
    if (markCompletionRead(threadId, completion)) update({});
  },
  sendMessage: () => safe(sendMessage),
  stopTask: () => safe(stopTask),
  respondToRequest: (request: RequestItem, response: RecordData) => safe(() => respondToRequest(request, response)),
  queryOperation: (id?: string) => safe(() => queryOperation(id)),
  releaseOperation(id?: string): void {
    const target = id || state.notice?.operationId;
    // UI 先确认“已经核对历史”，此处只允许解除最近查询给出的可释放结果，不发送请求。
    if (!target || state.notice?.operationId !== target || !state.notice.canRelease || inflight.has(target)) return;
    removeOperation(target); update({ notice: null });
    void refreshDetail();
  },
  dismissNotice(): void { update({ notice: null }); },
  openNewDialog(): void {
    if (!connected(state)) return;
    // 顶栏和侧栏都继承当前会话的真实归属；没有选中会话时才沿用项目筛选。
    const projectId = state.selected ? threadProject(state.selected, state.projects)?.id || '' : state.projects.some(project => project.id === state.projectId) ? state.projectId : '';
    update({ newDialogOpen: true, newProjectId: projectId, newError: '' });
    void safe(loadSessionOptions);
  },
  closeNewDialog(): void { update({ newDialogOpen: false }); },
  setNewProject(newProjectId: string): void { update({ newProjectId, newError: '' }); },
  setNewSettings(newSettings: RecordData): void { update({ newSettings }); },
  loadSessionOptions: () => safe(loadSessionOptions),
  updateSessionSettings: async (id: string, settings: RecordData): Promise<boolean> => {
    try { return await updateSessionSettings(id, settings); } catch (error) { notice(asError(error).message, 'error'); return false; }
  },
  createThread: () => safe(createThread),
  setSidebar(sidebarOpen: boolean): void { update({ sidebarOpen }); },
  retryDetail: () => safe(refreshDetail),
};
