import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import type { RequestItem, Thread } from './types';

/**
 * 只替换 React 订阅入口以读取业务快照，不模拟控制层内部函数。
 * fetch 与 EventSource 是边界夹具；断线、乱序和重复提交均通过公开动作触发。
 * 这些测试不会访问真实网关、桌面进程或模型。
 */
vi.mock('react', () => ({ useSyncExternalStore: (_subscribe: unknown, snapshot: () => unknown) => snapshot() }));

type Controller = typeof import('./controller');
type Route = (url: URL, body: Record<string, any> | undefined) => Response | Promise<Response>;
let controller: Controller;
let cleanups: (() => void)[];
let routes: Map<string, Route>;
let calls: { path: string; method: string; body?: Record<string, any> }[];
let streams: FakeEvents[];

class FakeEvents {
  onopen: (() => void) | null = null;
  onerror: (() => void) | null = null;
  onmessage: ((event: { data: string }) => void) | null = null;
  closed = false;
  constructor(readonly url: string) { streams.push(this); }
  close() { this.closed = true; }
  open() { this.onopen?.(); }
  fail() { this.onerror?.(); }
  message(value: unknown) { this.onmessage?.({ data: JSON.stringify(value) }); }
}

const writable: Thread = {
  id: 'thread-one', title: '测试会话', managed: true, controlTarget: 'shared', status: 'idle', activeTurnId: null,
  capabilities: { send: true, steer: true, interrupt: true, approvals: true },
};
function json(value: unknown, status = 200): Response {
  return new Response(JSON.stringify(value), { status, headers: { 'Content-Type': 'application/json' } });
}
function deferred<T>() {
  let resolve!: (value: T) => void;
  let reject!: (error: Error) => void;
  const promise = new Promise<T>((yes, no) => { resolve = yes; reject = no; });
  return { promise, resolve, reject };
}
async function flush(): Promise<void> {
  // fetch.json、Promise.allSettled 和启动后详情请求都有独立微任务，避免依赖墙钟时间。
  for (let index = 0; index < 60; index++) await Promise.resolve();
}
async function start(): Promise<void> {
  controller = await import('./controller');
  cleanups.push(controller.actions.initialize());
  await flush();
  streams.at(-1)?.open();
  await flush();
}
async function select(thread = writable): Promise<void> {
  routes.set(`/api/threads/${thread.id}`, () => json({ thread, turns: [], requests: [], nextCursor: null }));
  await controller.actions.selectThread(thread.id);
}

beforeEach(() => {
  vi.resetModules(); vi.useFakeTimers();
  sessionStorage.clear(); window.history.replaceState({}, '', '/');
  cleanups = []; calls = []; streams = []; routes = new Map();
  routes.set('/api/session', () => json({ authenticated: true }));
  routes.set('/api/login', () => json({ ok: true }));
  routes.set('/api/logout', () => json({ ok: true }));
  routes.set('/api/status', () => json({ connected: true, executionMode: 'desktop-shared', pendingCount: 0 }));
  routes.set('/api/projects', () => json({ data: [{ id: 'project-one', name: '测试项目', path: 'D:/fixture' }] }));
  routes.set('/api/session-options', () => json({ models: [], defaults: { approvalsReviewer: 'auto_review' } }));
  routes.set('/api/threads', () => json({ data: [writable], nextCursor: null }));
  vi.stubGlobal('EventSource', FakeEvents);
  vi.stubGlobal('fetch', vi.fn(async (input: string, options: RequestInit = {}) => {
    const url = new URL(input, window.location.origin);
    const body = typeof options.body === 'string' ? JSON.parse(options.body) : undefined;
    calls.push({ path: url.pathname, method: options.method || 'GET', body });
    const handler = routes.get(url.pathname);
    if (!handler) return json({ error: `缺少夹具：${url.pathname}` }, 500);
    return handler(url, body);
  }));
});

afterEach(async () => {
  for (const cleanup of cleanups) cleanup();
  await flush();
  vi.clearAllTimers(); vi.useRealTimers(); vi.unstubAllGlobals();
});

describe('React 控制层迁移后的网络与恢复合同', () => {
  it('工具详情按条去重、缓存和重试，切换会话拒绝旧响应',async()=>{
    await start();await select();
    const path='/api/threads/thread-one/turns/turn/items/tool';
    routes.set(path,()=>json({error:'暂时不可用'},503));
    await controller.actions.loadItemDetail('turn','tool');
    expect(controller.useWorkbench().itemDetails?.['turn/tool'].error).toContain('重试');
    const pending=deferred<Response>();routes.set(path,()=>pending.promise);
    const reading=controller.actions.loadItemDetail('turn','tool');await controller.actions.loadItemDetail('turn','tool');
    pending.resolve(json({item:{id:'tool',aggregatedOutput:'完整正文'}}));await reading;
    await controller.actions.loadItemDetail('turn','tool');
    expect(calls.filter(call=>call.path===path)).toHaveLength(2);
    expect(controller.useWorkbench().itemDetails?.['turn/tool'].item?.aggregatedOutput).toBe('完整正文');
    await select();const old=deferred<Response>();routes.set(path,()=>old.promise);
    const previous=controller.actions.loadItemDetail('turn','tool');
    await select({...writable,id:'other'});await select();
    old.resolve(json({item:{id:'tool',aggregatedOutput:'旧响应'}}));await previous;
    expect(controller.useWorkbench().itemDetails).toEqual({});
  });
  it('摘要首屏不读取工具详情，主动展开按轮分页并发去重，失败保留游标可重试', async () => {
    await start();
    routes.set('/api/threads/thread-one', url => {
      expect(url.searchParams.get('view')).toBe('timeline');
      return json({ thread: writable, turns: [{ id: 'turn', itemsView: 'summary', items: [{ id: 'answer', type: 'agentMessage', text: '最终回复' }] }], requests: [] });
    });
    await controller.actions.selectThread(writable.id);
    expect(calls.some(call => call.path.endsWith('/items'))).toBe(false);
    const pending = deferred<Response>();
    const path = '/api/threads/thread-one/turns/turn/items';
    routes.set(path, () => pending.promise);
    const reading = controller.actions.loadTurnHistory('turn');
    await controller.actions.loadTurnHistory('turn');
    pending.resolve(json({ data: [{ id: 'tool', type: 'commandExecution', aggregatedOutput: 'x'.repeat(100000) }], nextCursor: 'second' }));
    await reading;
    expect(calls.filter(call => call.path === path)).toHaveLength(1);
    routes.set(path, () => json({ error: '暂时不可用' }, 503));
    await controller.actions.loadTurnHistory('turn');
    expect(controller.useWorkbench().turnHistory?.turn.nextCursor).toBe('second');
    routes.set(path, url => { expect(url.searchParams.get('cursor')).toBe('second'); return json({ data: [{ id: 'next', type: 'agentMessage', text: '中间说明' }], nextCursor: null }); });
    await controller.actions.loadTurnHistory('turn');
    expect(controller.useWorkbench().turnHistory?.turn.items).toHaveLength(2);
    expect(controller.useWorkbench().turnHistory?.turn.items[0].aggregatedOutput).toHaveLength(100000);
    expect(controller.useWorkbench().turns[0].items?.[0].text).toBe('最终回复');
  });

  it('切换会话 A→B→A 后丢弃旧详情，摘要刷新不会覆盖在途流式文字', async () => {
    await start(); await select();
    const pending = deferred<Response>();
    routes.set('/api/threads/thread-one/turns/turn/items', () => pending.promise);
    const reading = controller.actions.loadTurnHistory('turn');
    await select({ ...writable, id: 'other' }); await select();
    pending.resolve(json({ data: [{ id: 'old-tool' }] })); await reading;
    expect(controller.useWorkbench().turnHistory).toEqual({});
    const detail = deferred<Response>();
    routes.set('/api/threads/thread-one', () => detail.promise);
    const refreshing = controller.actions.retryDetail();
    streams.at(-1)!.message({ kind: 'protocol', method: 'item/agentMessage/delta', params: { threadId: writable.id, turnId: 'turn', itemId: 'answer', delta: '较新的文字' } });
    detail.resolve(json({ thread: writable, turns: [{ id: 'turn', itemsView: 'summary', items: [{ id: 'answer', type: 'agentMessage', text: '较旧的文字' }] }] }));
    await refreshing;
    expect(controller.useWorkbench().turns[0].items?.[0].text).toBe('较新的文字');
  });

  it('加载旧摘要后后台校准保留旧页与分页位置', async () => {
    await start();
    routes.set('/api/threads/thread-one', () => json({ thread: writable, turns: [{ id: 'recent', itemsView: 'summary', items: [] }], nextCursor: 'older' }));
    routes.set('/api/threads/thread-one/turns', url => {
      expect(url.searchParams.get('view')).toBe('timeline');
      return json({ data: [{ id: 'old', itemsView: 'summary', items: [] }], nextCursor: null });
    });
    await controller.actions.selectThread(writable.id);
    await controller.actions.loadOlderTurns();
    await controller.actions.retryDetail();
    expect(controller.useWorkbench().turns.map(turn => turn.id)).toEqual(['old', 'recent']);
    expect(controller.useWorkbench().turnCursor).toBeNull();
  });
  it('仅附件消息先上传再发送，重复点击不会多传，成功后清除本次附件', async () => {
    await start(); await select();
    controller.actions.addAttachments([new File(['中文正文'], '说明.txt', { type: 'text/plain' })]);
    const item = controller.useWorkbench().attachments![0];
    const upload = deferred<Response>();
    routes.set(`/api/threads/thread-one/attachments/${item.id}`, () => upload.promise);
    routes.set('/api/threads/thread-one/send', (_url, body) => { expect(body?.attachments).toEqual([item.id]); expect(body?.text).toBe(''); return json({ turnId: 'sent' }); });
    const sending = controller.actions.sendMessage(); await flush();
    expect(controller.useWorkbench().sending).toBe(true);
    await controller.actions.sendMessage();
    expect(calls.filter(call => call.path.includes('/attachments/'))).toHaveLength(1);
    upload.resolve(json({ attachment: { id: item.id, threadId: writable.id, path: 'D:/uploaded/说明.txt', image: false } }));
    await sending;
    expect(calls.filter(call => call.path.endsWith('/send'))).toHaveLength(1);
    expect(controller.useWorkbench().attachments).toEqual([]);
    const uploadCall = vi.mocked(fetch).mock.calls.find(([url]) => String(url).includes('/attachments/'))!;
    expect(uploadCall[1]?.body).toBeInstanceOf(File);
  });

  it('上传失败保留草稿，重试复用编号；发送结果未知时只查询并按回执清理附件', async () => {
    await start(); await select(); controller.actions.setDraft('检查附件');
    controller.actions.addAttachments([new File(['file'], 'test.txt')]);
    const item = controller.useWorkbench().attachments![0];
    const route = `/api/threads/thread-one/attachments/${item.id}`;
    routes.set(route, () => json({ error: '上传暂时失败' }, 503));
    await controller.actions.sendMessage();
    expect(controller.useWorkbench().draft).toBe('检查附件');
    expect(controller.useWorkbench().attachments![0].id).toBe(item.id);
    expect(calls.some(call => call.path.endsWith('/send'))).toBe(false);
    routes.set(route, () => json({ attachment: { id: item.id, threadId: writable.id, path: 'D:/uploaded/test.txt', image: false } }));
    routes.set('/api/threads/thread-one/send', () => json({ status: 'unknown' }));
    await controller.actions.sendMessage();
    const operation = controller.useWorkbench().operations[0];
    expect(operation.attachments).toEqual([item.id]);
    await controller.actions.sendMessage();
    expect(calls.filter(call => call.path === route)).toHaveLength(2);
    expect(calls.filter(call => call.path.endsWith('/send'))).toHaveLength(1);
    routes.set(`/api/operations/${operation.id}`, () => json({ status: 'completed' }));
    await controller.actions.queryOperation(operation.id);
    expect(controller.useWorkbench().attachments).toEqual([]);
    expect(controller.useWorkbench().draft).toBe('');
  });

  it('上传时切换会话不会误发送，返回后保留上传回执；附件草稿按会话隔离', async () => {
    await start(); await select();
    controller.actions.addAttachments([new File(['file'], 'scope.txt')]);
    const item = controller.useWorkbench().attachments![0];
    const upload = deferred<Response>();
    routes.set(`/api/threads/thread-one/attachments/${item.id}`, () => upload.promise);
    const sending = controller.actions.sendMessage(); await flush();
    await select({ ...writable, id: 'second' });
    expect(controller.useWorkbench().attachments).toEqual([]);
    upload.resolve(json({ attachment: { id: item.id, threadId: writable.id, path: 'D:/uploaded/scope.txt' } }));
    await sending;
    expect(calls.some(call => call.path.endsWith('/send'))).toBe(false);
    await select();
    expect(controller.useWorkbench().attachments![0].uploaded?.id).toBe(item.id);
  });

  it('顶栏新建继承当前会话项目，完成事件更新未打开会话的增强摘要', async () => {
    await start(); await select({ ...writable, projectId: 'project-one' });
    controller.actions.openNewDialog();
    expect(controller.useWorkbench().newProjectId).toBe('project-one');
    streams.at(-1)!.message({ kind: 'protocol', method: 'turn/completed', params: { threadId: writable.id, turn: { id: 'completion', status: 'completed' } } });
    expect(controller.useWorkbench().threads[0].activity.lastTurn).toEqual({ id: 'completion', status: 'completed' });
  });
  it('新建会话显式传递三项设置，保存后显示主机实际审核人并接收桌面更新', async () => {
    await start();
    const created = { ...writable, id: 'configured', settings: { model: 'fixture', effort: 'high', approvalsReviewer: 'user' } };
    routes.set('/api/threads', (_url, body) => body ? json({ thread: created }) : json({ data: [created] }));
    routes.set('/api/threads/configured', () => json({ thread: created, turns: [], requests: [] }));
    controller.actions.setNewSettings({ model: 'fixture', effort: 'high', approvalsReviewer: 'auto_review' });
    await controller.actions.createThread();
    expect(calls.find(call => call.path === '/api/threads' && call.method === 'POST')?.body?.settings)
      .toEqual({ model: 'fixture', effort: 'high', approvalsReviewer: 'auto_review' });
    expect(controller.useWorkbench().selected?.settings.approvalsReviewer).toBe('user');
    routes.set('/api/threads/configured/settings', () => json({ settings: { model: 'fixture', effort: 'low', approvalsReviewer: 'user' } }));
    expect(await controller.actions.updateSessionSettings('configured', { effort: 'low', approvalsReviewer: 'auto_review' })).toBe(true);
    expect(controller.useWorkbench().selected?.settings).toEqual({ model: 'fixture', effort: 'low', approvalsReviewer: 'user' });
    expect(controller.useWorkbench().notice?.message).toContain('主机限制');
    streams.at(-1)?.message({ kind: 'protocol', method: 'thread/settings/updated', params: { threadId: 'configured', threadSettings: { model: 'desktop', effort: 'high', approvalsReviewer: 'auto_review' } } });
    expect(controller.useWorkbench().selected?.settings.model).toBe('desktop');
  });

  it('设置更新超时保留原操作编号，切换会话后不能提交旧弹窗', async () => {
    await start(); await select();
    routes.set('/api/threads/thread-one/settings', () => json({ status: 'unknown' }));
    expect(await controller.actions.updateSessionSettings('thread-one', { approvalsReviewer: 'auto_review' })).toBe(false);
    const original = controller.useWorkbench().operations[0];
    await controller.actions.updateSessionSettings('thread-one', { approvalsReviewer: 'auto_review' });
    expect(calls.filter(call => call.path.endsWith('/settings'))).toHaveLength(1);
    expect(controller.useWorkbench().operations[0].id).toBe(original.id);
    await select({ ...writable, id: 'another' });
    expect(await controller.actions.updateSessionSettings('thread-one', { approvalsReviewer: 'auto_review' })).toBe(false);
    expect(calls.filter(call => call.path.endsWith('/settings'))).toHaveLength(1);
  });
  it.each([false, true])('项目列表为空=%s 时均能创建无项目会话，刷新不会改选项目', async empty => {
    if (empty) routes.set('/api/projects', () => json({ data: [] }));
    await start();
    const created = { ...writable, id: 'unassigned', projectId: null, cwd: 'D:/default' };
    routes.set('/api/threads', (url, body) => {
      if (body) {
        expect(body).not.toHaveProperty('projectId');
        expect(body.operationId).toBeTruthy();
        return json({ thread: created });
      }
      expect(url.searchParams.has('projectId')).toBe(false);
      return json({ data: [created] });
    });
    routes.set('/api/threads/unassigned', () => json({ thread: created, turns: [], requests: [] }));
    controller.actions.openNewDialog();
    expect(controller.useWorkbench().newDialogOpen).toBe(true);
    expect(controller.useWorkbench().newProjectId).toBe('');
    await controller.actions.refresh();
    expect(controller.useWorkbench().newProjectId).toBe('');
    await controller.actions.createThread();
    expect(controller.useWorkbench().newDialogOpen).toBe(false);
    expect(controller.useWorkbench().selected?.id).toBe('unassigned');
    expect(controller.useWorkbench().projectId).toBe('');
    expect(calls.filter(call => call.path === '/api/threads' && call.method === 'POST')).toHaveLength(1);
  });

  it('项目内新建默认沿用项目，手动选择无项目后创建会清除旧项目筛选', async () => {
    await start();
    controller.actions.setProject('project-one'); await flush();
    controller.actions.openNewDialog();
    expect(controller.useWorkbench().newProjectId).toBe('project-one');
    controller.actions.setNewProject('');
    await controller.actions.refresh();
    expect(controller.useWorkbench().newProjectId).toBe('');
    const created = { ...writable, id: 'unassigned', projectId: null };
    routes.set('/api/threads', (_url, body) => body ? json({ thread: created }) : json({ data: [created] }));
    routes.set('/api/threads/unassigned', () => json({ thread: created, turns: [], requests: [] }));
    await controller.actions.createThread();
    expect(controller.useWorkbench().projectId).toBe('');
    expect(controller.useWorkbench().selected?.id).toBe('unassigned');
    expect(calls.find(call => call.path === '/api/threads' && call.method === 'POST')?.body).not.toHaveProperty('projectId');
  });

  it('项目被移除时明确拒绝，不会悄悄创建无项目会话；重新选择无项目后可继续', async () => {
    await start();
    controller.actions.openNewDialog();
    controller.actions.setNewProject('project-one');
    routes.set('/api/projects', () => json({ data: [] }));
    await controller.actions.refresh();
    await controller.actions.createThread();
    expect(controller.useWorkbench().newProjectId).toBe('project-one');
    expect(controller.useWorkbench().newError).toContain('所选项目已不可用');
    expect(calls.filter(call => call.method === 'POST')).toHaveLength(0);
    controller.actions.setNewProject('');
    expect(controller.useWorkbench().newError).toBe('');
  });

  it('无项目创建结果待确认时不会重发，查询成功后清除原项目筛选', async () => {
    await start();
    const created = { ...writable, id: 'unassigned', projectId: null };
    const listQueries: string[] = [];
    routes.set('/api/threads', (url, body) => {
      if (body) return json({ status: 'unknown' });
      listQueries.push(url.search);
      return json({ data: [created], nextCursor: url.searchParams.has('projectId') ? 'old-project-cursor' : null });
    });
    controller.actions.setProject('project-one'); await flush();
    expect(controller.useWorkbench().threadCursor).toBe('old-project-cursor');
    controller.actions.openNewDialog(); controller.actions.setNewProject('');
    await controller.actions.createThread();
    const operation = controller.useWorkbench().operations[0];
    controller.actions.openNewDialog(); await controller.actions.createThread();
    expect(calls.filter(call => call.method === 'POST')).toHaveLength(1);
    routes.set(`/api/operations/${operation.id}`, () => json({ status: 'succeeded', result: { thread: created } }));
    routes.set('/api/threads/unassigned', () => json({ thread: created, turns: [], requests: [] }));
    await controller.actions.queryOperation(operation.id);
    expect(controller.useWorkbench().projectId).toBe('');
    expect(controller.useWorkbench().threadCursor).toBeNull();
    expect(listQueries.at(-1)).toBe('?activity=1');
    expect(controller.useWorkbench().selected?.id).toBe('unassigned');
    expect(controller.useWorkbench().operations).toHaveLength(0);
  });

  it('StrictMode 重绑只登录一次，先清 URL，并原样使用带空格和特殊字符的口令', async () => {
    const password = ' 前后空格 中文&+?#%= /固定口令 ';
    const fragment = new URLSearchParams({ token: password });
    window.history.replaceState({}, '', `/?keep=a%20b#${fragment}&anchor=stay%2Bput`);
    routes.set('/api/login', (_url, body) => {
      expect(window.location.href).not.toContain('token=');
      expect(window.location.search).toBe('?keep=a%20b');
      expect(window.location.hash).toBe('#anchor=stay%2Bput');
      expect(body?.password).toBe(password);
      return json({ ok: true });
    });
    controller = await import('./controller');
    const firstCleanup = controller.actions.initialize();
    firstCleanup();
    cleanups.push(controller.actions.initialize());
    await flush();
    expect(calls.filter(call => call.path === '/api/login')).toHaveLength(1);
    expect(streams).toHaveLength(1);
    expect(controller.useWorkbench().phase).toBe('ready');
    expect(JSON.stringify(sessionStorage)).not.toContain(password);
  });

  it('重复或空 token 都先清理，不发送自动登录请求，也不泄露服务端错误', async () => {
    window.history.replaceState({}, '', '/?keep=1&token=first#token=second&view=work');
    await start();
    expect(window.location.search).toBe('?keep=1');
    expect(window.location.hash).toBe('#view=work');
    expect(calls).toHaveLength(0);
    expect(controller.useWorkbench().phase).toBe('login');
    expect(controller.useWorkbench().loginError).toContain('多个访问口令');
  });

  it('过期详情请求即使晚到也不能覆盖新会话、草稿或错误状态', async () => {
    await start();
    const old = deferred<Response>();
    routes.set('/api/threads/thread-one', () => old.promise);
    sessionStorage.setItem('codex-remote:draft:thread-two', '第二个会话的草稿');
    const firstSelection = controller.actions.selectThread('thread-one');
    const second: Thread = { ...writable, id: 'thread-two', title: '第二个会话' };
    routes.set('/api/threads/thread-two', () => json({ thread: second, turns: [{ id: 'turn-two', items: [] }], requests: [] }));
    await controller.actions.selectThread('thread-two');
    old.resolve(json({ thread: writable, turns: [{ id: 'old-turn', items: [] }], requests: [] }));
    await firstSelection;
    const snapshot = controller.useWorkbench();
    expect(snapshot.selected?.id).toBe('thread-two');
    expect(snapshot.turns.map(turn => turn.id)).toEqual(['turn-two']);
    expect(snapshot.draft).toBe('第二个会话的草稿');
    expect(snapshot.detailError).toBe('');
    expect(snapshot.loadingDetail).toBe(false);
  });

  it('重复点击只发送一次；断线未知结果保留草稿，重连后只查询原编号', async () => {
    await start(); await select();
    const sending = deferred<Response>();
    routes.set('/api/threads/thread-one/send', () => sending.promise);
    controller.actions.setDraft('需要执行的测试任务');
    const first = controller.actions.sendMessage();
    await controller.actions.sendMessage();
    expect(calls.filter(call => call.path.endsWith('/send'))).toHaveLength(1);
    const operation = controller.useWorkbench().operations[0];
    expect(operation.kind).toBe('send');
    sending.reject(new TypeError('模拟断线'));
    await first;
    expect(controller.useWorkbench().operations[0].id).toBe(operation.id);
    expect(controller.useWorkbench().draft).toBe('需要执行的测试任务');
    streams[0].fail();
    controller.actions.setDraft('等待期间改过的草稿');
    await controller.actions.sendMessage();
    streams[0].open(); await flush();
    routes.set(`/api/operations/${operation.id}`, () => json({ status: 'unknown' }));
    await controller.actions.queryOperation(operation.id);
    expect(controller.useWorkbench().notice?.canRelease).toBe(true);
    routes.set(`/api/operations/${operation.id}`, () => json({ status: 'succeeded', result: { turnId: 'turn-one' } }));
    await controller.actions.queryOperation(operation.id);
    expect(controller.useWorkbench().operations).toHaveLength(0);
    expect(controller.useWorkbench().draft).toBe('等待期间改过的草稿');
    expect(calls.filter(call => call.path.endsWith('/send'))).toHaveLength(1);
    expect(calls.filter(call => call.path.includes('/operations/')).every(call => call.method === 'GET')).toBe(true);
  });

  it('执行中追加绑定原轮次；停止绑定当前轮次，不由 UI 猜测可写能力', async () => {
    await start(); await select({ ...writable, activeTurnId: 'turn-running', status: 'active' });
    routes.set('/api/threads/thread-one/send', () => json({ turnId: 'turn-running' }));
    routes.set('/api/threads/thread-one/interrupt', () => json({ ok: true }));
    controller.actions.setDraft('追加指令');
    await controller.actions.sendMessage();
    const send = calls.find(call => call.path.endsWith('/send'))!;
    expect(send.body).toMatchObject({ text: '追加指令', expectedControlTarget: 'shared', expectedTurnId: 'turn-running' });
    expect(send.body?.operationId).toMatch(/^[a-f0-9-]{36}$/);
    await controller.actions.stopTask();
    expect(calls.find(call => call.path.endsWith('/interrupt'))?.body?.turnId).toBe('turn-running');
  });

  it('只读会话禁止发送、停止、审批；审批闭包必须重新检查当前归属', async () => {
    await start();
    const request: RequestItem = { id: 'request-one', threadId: writable.id, method: 'item/commandExecution/requestApproval', params: {}, status: 'pending' };
    const readOnly = { ...writable, managed: false, activeTurnId: 'external-turn' };
    routes.set('/api/threads/thread-one', () => json({ thread: readOnly, turns: [], requests: [request] }));
    await controller.actions.selectThread(writable.id);
    controller.actions.setDraft('不可提交');
    expect(controller.requestBlocked(controller.useWorkbench(), request)).toBe(true);
    await controller.actions.sendMessage(); await controller.actions.stopTask();
    await controller.actions.respondToRequest(request, { decision: 'accept' });
    expect(calls.filter(call => call.method === 'POST')).toHaveLength(0);
    await select();
    streams[0].message({ kind: 'request', request });
    expect(controller.requestBlocked(controller.useWorkbench(), request)).toBe(false);
    streams[0].message({ kind: 'request-resolved', id: request.id });
    await controller.actions.respondToRequest(request, { decision: 'accept' });
    expect(calls.filter(call => call.path.endsWith('/respond'))).toHaveLength(0);
  });

  it('Cookie 401 退出工作台并关闭 SSE，当前草稿仍保留', async () => {
    await start(); await select();
    controller.actions.setDraft('身份失效时保留的草稿');
    routes.set('/api/status', () => json({ error: '请重新登录' }, 401));
    await controller.actions.refresh();
    expect(controller.useWorkbench().phase).toBe('login');
    expect(controller.connected(controller.useWorkbench())).toBe(false);
    expect(streams[0].closed).toBe(true);
    expect(sessionStorage.getItem('codex-remote:draft:thread-one')).toBe('身份失效时保留的草稿');
  });

  it('筛选世代丢弃旧分页，断线不会接受写入', async () => {
    await start(); await select();
    const old = deferred<Response>();
    routes.set('/api/threads', url => url.searchParams.get('projectId') === 'old' ? old.promise
      : json({ data: [{ ...writable, id: 'new-filter-thread' }], nextCursor: 'next' }));
    controller.actions.setProject('old');
    controller.actions.setProject('new'); await flush();
    old.resolve(json({ data: [{ ...writable, id: 'old-filter-thread' }], nextCursor: null }));
    await flush();
    expect(controller.useWorkbench().threads.map(thread => thread.id)).toEqual(['new-filter-thread']);
    expect(controller.useWorkbench().threadCursor).toBe('next');
    streams[0].fail(); controller.actions.setDraft('断线草稿'); await controller.actions.sendMessage();
    expect(calls.filter(call => call.path.endsWith('/send'))).toHaveLength(0);
    expect(controller.useWorkbench().draft).toBe('断线草稿');
  });

  it('退出重登后旧操作查询不能切回旧会话，也不能解锁新查询', async () => {
    await start(); await select();
    routes.set('/api/threads', (_url, body) => body ? Promise.reject(new TypeError('模拟创建结果未知'))
      : json({ data: [writable], nextCursor: null }));
    controller.actions.openNewDialog();
    await controller.actions.createThread();
    const operation = controller.useWorkbench().operations[0];
    const previous = deferred<Response>();
    routes.set(`/api/operations/${operation.id}`, () => previous.promise);
    const previousQuery = controller.actions.queryOperation(operation.id);
    await controller.actions.logout();
    await controller.actions.login('fixture-password');
    streams.at(-1)!.open(); await flush();
    await select({ ...writable, id: 'thread-two', title: '新登录中选择的会话' });
    controller.actions.setDraft('新登录的草稿');
    const current = deferred<Response>();
    routes.set(`/api/operations/${operation.id}`, () => current.promise);
    const currentQuery = controller.actions.queryOperation(operation.id);
    previous.resolve(json({ status: 'succeeded', result: { thread: { ...writable, id: 'old-created-thread' } } }));
    await previousQuery;
    expect(controller.useWorkbench().selected?.id).toBe('thread-two');
    expect(controller.useWorkbench().draft).toBe('新登录的草稿');
    expect(controller.useWorkbench().notice).toBeNull();
    expect(controller.useWorkbench().operations[0].id).toBe(operation.id);
    await controller.actions.queryOperation(operation.id);
    expect(calls.filter(call => call.path.includes('/operations/'))).toHaveLength(2);
    current.resolve(json({ status: 'unknown' })); await currentQuery;
    expect(controller.useWorkbench().notice?.operationId).toBe(operation.id);
  });

  it('旧创建响应不会关闭重登后的新建对话框，编号保留以便重新查询', async () => {
    await start(); await select();
    const oldCreate = deferred<Response>();
    routes.set('/api/threads', (_url, body) => body ? oldCreate.promise : json({ data: [writable] }));
    controller.actions.openNewDialog();
    const creation = controller.actions.createThread();
    const operation = controller.useWorkbench().operations[0];
    await controller.actions.logout();
    await controller.actions.login('fixture-password');
    streams.at(-1)!.open(); await flush();
    await select({ ...writable, id: 'thread-two' });
    controller.actions.openNewDialog();
    expect(controller.useWorkbench().newDialogOpen).toBe(true);
    oldCreate.resolve(json({ thread: { ...writable, id: 'old-created-thread' } })); await creation;
    expect(controller.useWorkbench().newDialogOpen).toBe(true);
    expect(controller.useWorkbench().selected?.id).toBe('thread-two');
    expect(controller.useWorkbench().operations[0].id).toBe(operation.id);
    expect(controller.useWorkbench().creating).toBe(false);
  });

  it('旧登录发起的后台读取失败不能覆盖新登录的提示', async () => {
    await start(); await select();
    const oldStatus = deferred<Response>();
    routes.set('/api/status', () => oldStatus.promise);
    window.dispatchEvent(new Event('online'));
    await controller.actions.logout();
    routes.set('/api/status', () => json({ connected: true, executionMode: 'desktop-shared' }));
    await controller.actions.login('fixture-password');
    streams.at(-1)!.open(); await flush();
    oldStatus.reject(new Error('旧登录的网络错误')); await flush();
    expect(controller.useWorkbench().phase).toBe('ready');
    expect(controller.useWorkbench().notice).toBeNull();
  });

  it('重命名事件通过生产详情 title 同步主标题和侧栏，不猜上游名称字段', async () => {
    await start(); await select();
    routes.set('/api/threads/thread-one', () => json({ thread: { ...writable, title: '桌面重命名后的标准标题' }, turns: [], requests: [] }));
    streams[0].message({ kind: 'protocol', method: 'thread/name/updated', params: { threadId: writable.id, threadName: '上游名称' } });
    await vi.advanceTimersByTimeAsync(301); await flush();
    expect(controller.useWorkbench().selected?.title).toBe('桌面重命名后的标准标题');
    expect(controller.useWorkbench().threads.find(thread => thread.id === writable.id)?.title).toBe('桌面重命名后的标准标题');
    expect(calls.filter(call => call.method === 'POST')).toHaveLength(0);
  });
});
