import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { act, cleanup, fireEvent, render, screen } from '@testing-library/react';
import { Timeline } from './timeline';
import type { WorkbenchState } from '@/lib/types';

const calls = vi.hoisted(() => ({ older: vi.fn() }));
vi.mock('@/lib/controller', async importOriginal => {
  const original = await importOriginal<typeof import('@/lib/controller')>();
  return { ...original, actions: { ...original.actions, loadOlderTurns: calls.older } };
});

/**
 * jsdom 不排版图片，因此以浏览器的真实边界 ResizeObserver 投递高度变化，
 * 同时模拟 scrollTop 的视口钳制；不调用生产文件接口或读取任何主机附件。
 */
class ResizeFixture {
  static instances: ResizeFixture[] = [];
  observed: Element | null = null;
  disconnected = false;
  constructor(private callback: ResizeObserverCallback) { ResizeFixture.instances.push(this); }
  observe(element: Element) { this.observed = element; }
  unobserve() { this.observed = null; }
  disconnect() { this.disconnected = true; }
  // 故意允许断开后投递，模拟浏览器队列中已经形成、晚于卸载到达的旧通知。
  deliver() { this.callback([], this as unknown as ResizeObserver); }
}

function snapshot(patch: Partial<WorkbenchState> = {}): WorkbenchState {
  return {
    sessionOptions: {}, newSettings: { approvalsReviewer: 'auto_review' }, loadingOptions: false,
    phase: 'ready', loginBusy: false, loginError: '', status: { connected: true }, streamConnected: true,
    projects: [], threads: [], selected: { id: 'chat-one', managed: true, controlTarget: 'shared', status: 'idle', capabilities: { send: true } },
    turns: [{ id: 'turn-one', items: [{ id: 'answer-one', type: 'agentMessage', text: '这是附件附近的对话正文。' }] }],
    requests: [], projectId: '', search: '', archived: false, threadCursor: null, turnCursor: null,
    loadingThreads: false, loadingDetail: false, loadingOlder: false, detailError: '', draft: '', sending: false, stopping: false,
    operations: [], notice: null, newDialogOpen: false, newProjectId: '', newError: '', creating: false, sidebarOpen: false, ...patch,
  };
}

function geometry(container: HTMLElement, initialHeight = 600) {
  const viewport = container.querySelector<HTMLDivElement>('section[aria-label="会话内容"] > div[tabindex="0"]')!;
  let height = initialHeight;
  let top = 0;
  Object.defineProperties(viewport, {
    clientHeight: { configurable: true, get: () => 200 },
    scrollHeight: { configurable: true, get: () => height },
    scrollTop: { configurable: true, get: () => top, set: (value: number) => { top = Math.max(0, Math.min(value, height - 200)); } },
  });
  const observer = ResizeFixture.instances.find(instance => instance.observed === viewport.firstElementChild)!;
  expect(observer).toBeTruthy();
  return {
    viewport, observer,
    resize(value: number) { height = value; act(() => observer.deliver()); },
    setHeight(value: number) { height = value; },
    scroll(value: number) { viewport.scrollTop = value; fireEvent.scroll(viewport); },
  };
}

beforeEach(() => {
  calls.older.mockReset().mockResolvedValue(undefined);
  ResizeFixture.instances = [];
  vi.stubGlobal('ResizeObserver', ResizeFixture);
});
afterEach(() => { cleanup(); vi.unstubAllGlobals(); });

describe('附件延迟加载时的会话滚动', () => {
  it('点击用时展开长过程后保持按钮位置，不被高度通知拉回底部', () => {
    const state = snapshot({ turns: [{ id: 'turn-one', status: 'completed', itemsView: 'timeline', durationMs: 67000, items: [
      { id: 'progress', type: 'agentMessage', phase: 'commentary', text: '过程说明'.repeat(500) },
      { id: 'final', type: 'agentMessage', phase: 'final_answer', text: '最终结果' },
    ] }] });
    const { container } = render(<Timeline state={state} />);
    const layout = geometry(container); act(() => layout.observer.deliver());
    expect(layout.viewport.scrollTop).toBe(400);
    fireEvent.click(screen.getByRole('button', { name: '用时 1分钟 7秒' }));
    // 高度由真实子组件展开改变，Timeline 本身没有收到新的 state。
    layout.resize(1600);
    expect(layout.viewport.scrollTop).toBe(400);
    fireEvent.click(screen.getByRole('button', { name: '用时 1分钟 7秒' }));
    layout.resize(600);
    expect(layout.viewport.scrollTop).toBe(400);
  });
  it('手势开始即暂停跟随，小步上滑时流式更新和图片增高都不拉回底部', () => {
    const initial = snapshot(); const { container, rerender } = render(<Timeline state={initial} />);
    const layout = geometry(container, 1200); act(() => layout.observer.deliver());
    expect(layout.viewport.scrollTop).toBe(1000);
    fireEvent.pointerDown(layout.viewport);
    layout.scroll(996);
    rerender(<Timeline state={{ ...initial, turns: [{ ...initial.turns[0], items: [{ id: 'answer-one', type: 'agentMessage', text: '流式新内容' }] }] }} />);
    expect(layout.viewport.scrollTop).toBe(996);
    layout.resize(1260); expect(layout.viewport.scrollTop).toBe(996);
    fireEvent.pointerUp(layout.viewport);
  });
  it('原本位于底部时，图片异步增加内容高度后继续贴底', () => {
    const { container } = render(<Timeline state={snapshot()} />);
    const layout = geometry(container);
    act(() => layout.observer.deliver());
    expect(layout.viewport.scrollTop).toBe(400);
    // 附件子组件自己完成解码，不 rerender Timeline 的 state。
    layout.resize(1000);
    expect(layout.viewport.scrollTop).toBe(800);
    expect(screen.queryByRole('button', { name: '回到最新' })).toBeNull();
  });

  it('图片在程序滚动事件送达前增高，延迟事件不能撤销跟底意图', () => {
    const { container } = render(<Timeline state={snapshot()} />);
    const layout = geometry(container, 1196.6667);
    act(() => layout.observer.deliver());
    expect(layout.viewport.scrollTop).toBeCloseTo(996.6667);
    // scrollTop 赋值已生效，但浏览器的 scroll 事件还在队列中；此时图片先完成解码。
    layout.setHeight(1531);
    fireEvent.scroll(layout.viewport);
    act(() => layout.observer.deliver());
    expect(layout.viewport.scrollTop).toBe(1331);
    expect(screen.queryByRole('button', { name: '回到最新' })).toBeNull();
  });

  it('程序滚动尚未通知时用户真的上滚，以实际位置识别用户操作', () => {
    const { container } = render(<Timeline state={snapshot()} />);
    const layout = geometry(container, 1000);
    act(() => layout.observer.deliver());
    expect(layout.viewport.scrollTop).toBe(800);
    // 不能简单地无条件跳过下一次 scroll；实际位置已离开程序目标，就属于用户移动。
    layout.scroll(260);
    fireEvent.scroll(layout.viewport);
    layout.resize(1400);
    expect(layout.viewport.scrollTop).toBe(260);
    expect(screen.getByRole('button', { name: '回到最新' })).toBeTruthy();
  });

  it('点击回到最新后的延迟滚动事件也不会被随后变高的图片打断', () => {
    const { container } = render(<Timeline state={snapshot()} />);
    const layout = geometry(container);
    act(() => layout.observer.deliver());
    layout.scroll(50);
    fireEvent.click(screen.getByRole('button', { name: '回到最新' }));
    expect(layout.viewport.scrollTop).toBe(400);
    layout.setHeight(1000);
    fireEvent.scroll(layout.viewport);
    act(() => layout.observer.deliver());
    expect(layout.viewport.scrollTop).toBe(800);
  });

  it('用户上滚阅读后，延迟图片长高不改位置，并保留回到最新入口', () => {
    const { container } = render(<Timeline state={snapshot()} />);
    const layout = geometry(container, 1200);
    act(() => layout.observer.deliver());
    layout.scroll(180);
    layout.resize(1600);
    expect(layout.viewport.scrollTop).toBe(180);
    expect(screen.getByRole('button', { name: '回到最新' })).toBeTruthy();
  });

  it('观察器读取最新翻页状态，首次回调和后续图片变化均不抢可见消息锚点', () => {
    const initial = snapshot({ turnCursor: 'older-page' });
    const { container, rerender } = render(<Timeline state={initial} />);
    const layout = geometry(container);
    layout.scroll(150);
    fireEvent.click(screen.getByRole('button', { name: '加载更早的记录' }));
    expect(calls.older).toHaveBeenCalledTimes(1);
    rerender(<Timeline state={{ ...initial, loadingOlder: true }} />);
    // 同一个观察器是在 loadingOlder=false 时创建；闭包不能继续沿用该旧值。
    layout.setHeight(1000);
    act(() => layout.observer.deliver());
    expect(layout.viewport.scrollTop).toBe(150);
    // 翻页完成后仍由既有锚点算法补偿新增高度，而不是滚到末尾 800。
    rerender(<Timeline state={{ ...initial, loadingOlder: false, turns: [
      { id: 'older-turn', items: [{ id: 'older-answer', type: 'agentMessage', text: '较早的消息' }] }, ...initial.turns,
    ] }} />);
    expect(layout.viewport.scrollTop).toBe(550);
    act(() => layout.observer.deliver());
    expect(layout.viewport.scrollTop).toBe(550);
    // 锚点补偿也是程序滚动，但它不能把“阅读历史”的意图改为跟到底部。
    fireEvent.scroll(layout.viewport);
    layout.resize(1200);
    expect(layout.viewport.scrollTop).toBe(550);
  });

  it('切换会话与卸载会断开观察器，迟到的旧通知不能移动新会话', () => {
    const initial = snapshot();
    const { container, rerender, unmount } = render(<Timeline state={initial} />);
    const first = geometry(container);
    act(() => first.observer.deliver());
    rerender(<Timeline state={{ ...initial, selected: { ...initial.selected!, id: 'chat-two' } }} />);
    expect(first.observer.disconnected).toBe(true);
    const current = ResizeFixture.instances.filter(instance => instance.observed === first.viewport.firstElementChild).at(-1)!;
    expect(current).not.toBe(first.observer);
    first.scroll(100); first.setHeight(1000);
    act(() => first.observer.deliver());
    expect(first.viewport.scrollTop).toBe(100);
    act(() => current.deliver());
    expect(first.viewport.scrollTop).toBe(100);
    unmount();
    expect(current.disconnected).toBe(true);
    act(() => current.deliver());
    expect(first.viewport.scrollTop).toBe(100);
  });
});
