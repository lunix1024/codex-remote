import { afterEach, beforeEach, expect, it, vi } from 'vitest';
import { act, cleanup, fireEvent, render, screen, within } from '@testing-library/react';
import { WorkbenchShell } from './workbench-shell';
import { TooltipProvider } from '@/components/ui/tooltip';
import type { WorkbenchState } from '@/lib/types';

const calls = vi.hoisted(() => ({ sidebar: vi.fn(), project: vi.fn(), newProject: vi.fn() }));
vi.mock('@/lib/controller', async importOriginal => {
  const original = await importOriginal<typeof import('@/lib/controller')>();
  return { ...original, actions: { ...original.actions, setSidebar: calls.sidebar, setProject: calls.project, setNewProject: calls.newProject } };
});

/** 挂载真实工作台及 Radix 门户，只替换网络入口；测试不会启动桌面或创建真实会话。 */
function snapshot(newDialog = false): WorkbenchState {
  return {
    sessionOptions: {}, newSettings: { approvalsReviewer: 'auto_review' }, loadingOptions: false,
    phase: 'ready', loginBusy: false, loginError: '', status: { connected: true }, streamConnected: true,
    projects: [{ id: 'one', name: '测试项目一' }, { id: 'two', name: '测试项目二' }], threads: [], selected: null,
    turns: [], requests: [], projectId: '', search: '', archived: false, threadCursor: null, turnCursor: null,
    loadingThreads: false, loadingDetail: false, loadingOlder: false, detailError: '', draft: '', sending: false, stopping: false,
    operations: [], notice: null, newDialogOpen: newDialog, newProjectId: '', newError: '', creating: false, sidebarOpen: !newDialog,
  };
}

const originalScrollIntoView = Object.getOwnPropertyDescriptor(HTMLElement.prototype, 'scrollIntoView');
beforeEach(() => {
  calls.sidebar.mockReset(); calls.project.mockReset(); calls.newProject.mockReset();
  vi.stubGlobal('innerWidth', 390);
  vi.stubGlobal('innerHeight', 844);
  vi.stubGlobal('matchMedia', vi.fn(query => ({ media: query, matches: false, addEventListener: vi.fn(), removeEventListener: vi.fn() })));
  vi.stubGlobal('ResizeObserver', class { observe() {} unobserve() {} disconnect() {} });
  // JSDOM 没有布局，补齐 Radix 的滚动方法即可；不 mock Select 的打开/关闭实现。
  Object.defineProperty(HTMLElement.prototype, 'scrollIntoView', { configurable: true, value: vi.fn() });
});
afterEach(() => {
  cleanup(); vi.unstubAllGlobals();
  if (originalScrollIntoView) Object.defineProperty(HTMLElement.prototype, 'scrollIntoView', originalScrollIntoView);
  else Reflect.deleteProperty(HTMLElement.prototype, 'scrollIntoView');
});

async function mount(newDialog = false) {
  const state = snapshot(newDialog);
  const renderShell = (value: WorkbenchState) => <TooltipProvider><WorkbenchShell state={value} /></TooltipProvider>;
  const result = render(renderShell(state));
  const dialog = screen.getByRole('dialog', { name: newDialog ? '开始一个新会话' : '项目与会话' });
  // 页面同时存在桌面与手机导航，必须在当前模态层内取触发器，避免误测隐藏的桌面实例。
  const trigger = within(dialog).getByRole('combobox', { name: newDialog ? '项目' : '选择项目' });
  fireEvent.keyDown(trigger, { key: 'ArrowDown' });
  expect(screen.getByRole('listbox')).toBeTruthy();
  // 让 Radix 的外部点击监听完成注册；实际浏览器事件也发生在后续任务中。
  await act(async () => { await new Promise(resolve => setTimeout(resolve, 0)); });
  return { state, trigger, dialog, ...result, renderShell };
}

async function resize(width: number, height: number) {
  // 对应浏览器已复现的移动视口 390×844 → 390×780，只改变窗口数据和真实 resize 事件。
  vi.stubGlobal('innerWidth', width);
  vi.stubGlobal('innerHeight', height);
  await act(async () => { fireEvent(window, new Event('resize')); });
}

it.each([
  { label: '手机侧栏', newDialog: false },
  { label: '新建会话对话框', newDialog: true },
])('$label 的项目菜单在同宽高度变化、重复 resize 和父状态更新后保持打开', async ({ newDialog }) => {
  const { state, trigger, rerender, renderShell } = await mount(newDialog);
  const listbox = screen.getByRole('listbox');
  rerender(renderShell({ ...state, status: { ...state.status, pendingCount: 1 }, projects: state.projects.map(project => ({ ...project })) }));
  expect(screen.getByRole('listbox')).toBe(listbox);

  for (const height of [780, 780, 844]) {
    await resize(390, height);
    expect(trigger.getAttribute('aria-expanded')).toBe('true');
    expect(screen.getByRole('listbox')).toBe(listbox);
  }

  // 忽略高度变化不能留下“永久打开”状态：后续主动操作仍应关闭。
  if (newDialog) {
    fireEvent.click(screen.getByRole('option', { name: '测试项目二' }));
    expect(calls.newProject).toHaveBeenCalledWith('two');
  } else {
    fireEvent.keyDown(listbox, { key: 'Escape' });
  }
  expect(screen.queryByRole('listbox')).toBeNull();
  expect(trigger.getAttribute('aria-expanded')).toBe('false');
  expect(calls.sidebar).not.toHaveBeenCalled();
});

it.each(['选择选项', 'Escape', '点击菜单外部'] as const)('%s 仍正常关闭手机项目菜单，不误关侧栏', async method => {
  const { dialog, trigger } = await mount();
  if (method === '选择选项') {
    fireEvent.click(screen.getByRole('option', { name: '测试项目二' }));
    expect(calls.project).toHaveBeenCalledWith('two');
  } else if (method === 'Escape') {
    fireEvent.keyDown(screen.getByRole('listbox'), { key: 'Escape' });
  } else {
    // 触摸设备的外部点击经过 pointerdown 和 click；目标位于 Sheet 内、Select 外。
    // Select 会把底层 Sheet 临时标为 aria-hidden，按原有标签取元素而非可访问角色。
    const outside = within(dialog).getByLabelText('搜索会话标题');
    fireEvent.pointerDown(outside, { pointerType: 'touch', pointerId: 1, button: 0 });
    fireEvent.pointerUp(outside, { pointerType: 'touch', pointerId: 1, button: 0 });
    fireEvent.click(outside);
  }
  expect(screen.queryByRole('listbox')).toBeNull();
  expect(trigger.getAttribute('aria-expanded')).toBe('false');
  expect(screen.getByRole('dialog', { name: '项目与会话' })).toBe(dialog);
  expect(calls.sidebar).not.toHaveBeenCalled();
});

it.each(['窗口宽度变化', 'window blur'] as const)('%s 保留原有关闭行为', async event => {
  const { trigger } = await mount();
  if (event === '窗口宽度变化') await resize(430, 844);
  else fireEvent(window, new Event('blur'));
  expect(screen.queryByRole('listbox')).toBeNull();
  expect(trigger.getAttribute('aria-expanded')).toBe('false');
  expect(calls.sidebar).not.toHaveBeenCalled();
});
