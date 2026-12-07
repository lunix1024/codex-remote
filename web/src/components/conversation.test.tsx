import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { cleanup, fireEvent, render, screen, waitFor, within } from '@testing-library/react';
import { Timeline } from './timeline';
import { Requests } from './requests';
import type { RequestItem, WorkbenchState } from '@/lib/types';

const calls = vi.hoisted(() => ({ respond: vi.fn(), older: vi.fn(), retry: vi.fn(), history: vi.fn(), item: vi.fn() }));
vi.mock('@/lib/controller', async importOriginal => {
  const original = await importOriginal<typeof import('@/lib/controller')>();
  return { ...original, actions: { ...original.actions, respondToRequest: calls.respond, loadOlderTurns: calls.older, retryDetail: calls.retry, loadTurnHistory: calls.history, loadItemDetail: calls.item } };
});

/** 使用真实 shadcn/Radix 与控制层的纯能力判断，只替换网络动作，不接触桌面或模型。 */
function snapshot(patch: Partial<WorkbenchState> = {}): WorkbenchState {
  return {
    sessionOptions: {}, newSettings: { approvalsReviewer: 'auto_review' }, loadingOptions: false,
    phase: 'ready', loginBusy: false, loginError: '', status: { connected: true }, streamConnected: true,
    projects: [], threads: [], selected: { id: 'chat', managed: true, controlTarget: 'shared', status: 'idle', capabilities: { send: true, approvals: true } },
    turns: [], requests: [], projectId: 'project', search: '', archived: false, threadCursor: null, turnCursor: null,
    loadingThreads: false, loadingDetail: false, loadingOlder: false, detailError: '', draft: '', sending: false, stopping: false,
    operations: [], notice: null, newDialogOpen: false, newProjectId: '', newError: '', creating: false, sidebarOpen: false, ...patch,
  };
}
function request(method: string, params: Record<string, unknown> = {}): RequestItem {
  return { id: 'request', threadId: 'chat', method, params, status: 'pending' };
}

beforeEach(() => {
  calls.respond.mockReset().mockResolvedValue(undefined);
  calls.older.mockReset().mockResolvedValue(undefined);
  calls.retry.mockReset().mockResolvedValue(undefined);
  calls.history.mockReset().mockResolvedValue(undefined);
  calls.item.mockReset().mockResolvedValue(undefined);
  vi.stubGlobal('ResizeObserver', class { observe() {} unobserve() {} disconnect() {} });
});
afterEach(() => { cleanup(); vi.unstubAllGlobals(); });

describe('会话内容与本机输出的安全展示', () => {
  it('收起执行过程时仍显示同轮追加回复，问题和答案保持原始顺序', () => {
    const {container} = render(<Timeline state={snapshot({turns:[{id:'turn',status:'completed',itemsView:'timeline',items:[
      {id:'question',type:'agentMessage',phase:'final_answer',text:'请确认参数。'},
      {id:'reply',type:'userMessage',content:[{type:'text',text:'我的追加回复'}]},
      {id:'progress',type:'agentMessage',phase:'commentary',text:'隐含过程'},
      {id:'answer',type:'agentMessage',phase:'final_answer',text:'处理完成。'},
    ]}]})}/>);
    expect(screen.getByText('我的追加回复')).toBeTruthy();
    expect(screen.queryByText('隐含过程')).toBeNull();
    expect(container.textContent!.indexOf('请确认参数。')).toBeLessThan(container.textContent!.indexOf('我的追加回复'));
    expect(container.textContent!.indexOf('我的追加回复')).toBeLessThan(container.textContent!.indexOf('处理完成。'));
  });
  it('默认收起用时且结果可见，用时展开不发请求，单条点击才请求正文并展示重试', async () => {
    const value=snapshot({turns:[{id:'turn',status:'completed',itemsView:'timeline',durationMs:67000,items:[
      {id:'progress',type:'agentMessage',phase:'commentary',text:'过程说明完整可读'},
      {id:'tool',type:'commandExecution',title:'验证 Android 构建',status:'completed',exitCode:0,detailsDeferred:true},
      {id:'answer',type:'agentMessage',phase:'final_answer',text:'最终回复'},
    ]}]});
    const {rerender}=render(<Timeline state={value}/>);
    expect(screen.getByText('最终回复')).toBeTruthy();
    expect(screen.queryByText('过程说明完整可读')).toBeNull();
    fireEvent.click(screen.getByRole('button',{name:'用时 1分钟 7秒'}));
    expect(screen.getByText('过程说明完整可读')).toBeTruthy();
    expect(calls.history).not.toHaveBeenCalled();expect(calls.item).not.toHaveBeenCalled();
    expect(screen.queryByText('完成')).toBeNull();
    expect(screen.queryByText(/退出码/)).toBeNull();
    fireEvent.click(screen.getByRole('button',{name:'验证 Android 构建'}));
    await waitFor(()=>expect(calls.item).toHaveBeenCalledWith('turn','tool'));
    rerender(<Timeline state={{...value,itemDetails:{'turn/tool':{loaded:false,loading:false,error:'读取工具详情失败，请重试。'}}}}/>);
    fireEvent.click(screen.getByRole('button',{name:'重试读取工具详情'}));
    expect(calls.item).toHaveBeenCalledTimes(2);
    rerender(<Timeline state={{...value,itemDetails:{'turn/tool':{loaded:true,loading:false,error:'',item:{id:'tool',command:'点击才读取的命令',aggregatedOutput:'完整正文'}}}}}/>);
    expect(screen.getByText('点击才读取的命令')).toBeTruthy();
    fireEvent.click(screen.getByRole('button',{name:'验证 Android 构建'}));fireEvent.click(screen.getByRole('button',{name:'验证 Android 构建'}));
    expect(calls.item).toHaveBeenCalledTimes(2);
  });
  it('摘要只有主动展开才读取详情，已显示的回答不重复，分页和重试都有可触达入口', async () => {
    const value = snapshot({ turns: [{ id: 'turn', itemsView: 'summary', items: [{ id: 'answer', type: 'agentMessage', text: '最终回复' }] }] });
    const { rerender } = render(<Timeline state={value} />);
    expect(calls.history).not.toHaveBeenCalled();
    fireEvent.click(screen.getByRole('button', { name: '查看执行过程' }));
    await waitFor(() => expect(calls.history).toHaveBeenCalledWith('turn'));
    const history = { items: [{ id: 'answer', type: 'agentMessage', text: '最终回复' }, { id: 'tool', type: 'commandExecution', status: 'completed', aggregatedOutput: '工具结果' }], loaded: true, loading: false, nextCursor: 'second', error: '' };
    rerender(<Timeline state={{ ...value, turnHistory: { turn: history } }} />);
    expect(screen.getAllByText('最终回复')).toHaveLength(1);
    fireEvent.click(screen.getByRole('button', { name: '加载更多过程' }));
    expect(calls.history).toHaveBeenCalledTimes(2);
    rerender(<Timeline state={{ ...value, turnHistory: { turn: { ...history, error: '读取执行过程失败，请重试。' } } }} />);
    fireEvent.click(screen.getByRole('button', { name: '重试读取执行过程' }));
    expect(calls.history).toHaveBeenCalledTimes(3);
  });
  it('渲染 Markdown 但不执行 HTML、不加载外部图片，也不创建危险协议链接', () => {
    const text = '**重点** [网页](https://example.com/help) [危险](javascript:alert(1)) ![远程图](https://example.com/track.png)\n<script>alert(1)</script>\n```js\nconst value = 1;\n```';
    const { container } = render(<Timeline state={snapshot({ turns: [{ id: 'turn', items: [{ id: 'answer', type: 'agentMessage', text }, { id: 'hidden', type: 'reasoning', text: '不应该展示的推理' }] }] })} />);
    expect(container.querySelector('strong')?.textContent).toBe('重点');
    expect(container.querySelectorAll('img,script')).toHaveLength(0);
    expect(container.querySelector('a[href^="javascript:"]')).toBeNull();
    expect(screen.getByRole('link', { name: '网页' }).getAttribute('rel')).toBe('noopener noreferrer');
    expect(screen.getByText('远程图')).toBeTruthy();
    expect(screen.getByRole('button', { name: '加载图片' })).toBeTruthy();
    expect(screen.queryByText('不应该展示的推理')).toBeNull();
    expect(screen.getByRole('button', { name: '复制代码' })).toBeTruthy();
  });

  it('结构化用户附件与 Markdown 本机链接正确使用会话目录，图片和文件都能预览', async () => {
    const NativeURL = URL;
    vi.stubGlobal('URL', class extends NativeURL { static createObjectURL() { return 'blob:timeline-image'; } static revokeObjectURL() {} });
    const fetchFile = vi.fn(async (url: string) => new Response(new URL(url, 'http://localhost').searchParams.get('path')?.endsWith('.txt') ? '说明文件正文' : 'image', {
      headers: { 'Content-Type': new URL(url, 'http://localhost').searchParams.get('path')?.endsWith('.txt') ? 'text/plain' : 'image/png' },
    }));
    vi.stubGlobal('fetch', fetchFile);
    const value = snapshot();
    render(<Timeline state={{ ...value, selected: { ...value.selected!, cwd: 'D:/project' }, turns: [{ id: 'turn', items: [
      { id: 'user', type: 'userMessage', content: [
        { type: 'text', text: '查看附件' },
        { type: 'localImage', path: 'D:/project/图%20片.png' },
        { type: 'mention', name: '原始文件名', path: './资料%20.txt' },
        { type: 'image', fileId: 'unavailable-reference' },
      ] },
      { id: 'reply', type: 'agentMessage', text: '![预览](./图%20片.png)\n\n[说明文件](./资料%20文件.txt:3:2)' },
    ] }] }} />);
    expect(await screen.findByRole('button', { name: '放大图片：预览' })).toBeTruthy();
    expect(screen.getByRole('button', { name: '放大图片：图%20片.png' })).toBeTruthy();
    expect(fetchFile.mock.calls.map(([url]) => new URL(url, 'http://localhost').searchParams.get('path'))).toEqual(['D:/project/图%20片.png', 'D:/project/图 片.png']);
    expect(screen.getByText(/仅保留了文件引用/)).toBeTruthy();
    fireEvent.click(screen.getByRole('button', { name: '预览文件：说明文件' }));
    expect(await screen.findByText('说明文件正文')).toBeTruthy();
    expect(new URL(fetchFile.mock.calls.at(-1)![0], 'http://localhost').searchParams.get('path')).toBe('D:/project/资料 文件.txt');
  });

  it('Timeline 同内容重绘及滚动状态更新不重读 Markdown 图片，也不关闭已打开的预览', async () => {
    const NativeURL = URL;
    vi.stubGlobal('URL', class extends NativeURL { static createObjectURL() { return 'blob:stable-timeline-image'; } static revokeObjectURL() {} });
    const fetchFile = vi.fn(async () => new Response('image', { headers: { 'Content-Type': 'image/png' } }));
    vi.stubGlobal('fetch', fetchFile);
    const value = snapshot();
    const state = { ...value, selected: { ...value.selected!, cwd: 'D:/project' }, turns: [{ id: 'turn', items: [{ id: 'image', type: 'agentMessage', text: '![稳定图片](./image.png)' }] }] };
    const { container, rerender } = render(<Timeline state={state} />);
    const thumbnail = await screen.findByRole('button', { name: '放大图片：稳定图片' });
    const image = screen.getByRole('img');
    expect(fetchFile).toHaveBeenCalledTimes(1);

    // 同一会话的状态快照会频繁换对象；不能因为 renderers 函数引用变化重建附件子树。
    rerender(<Timeline state={{ ...state, turns: state.turns.map(turn => ({ ...turn, items: turn.items.map(item => ({ ...item })) })) }} />);
    expect(fetchFile).toHaveBeenCalledTimes(1);
    expect(screen.getByRole('img')).toBe(image);
    const viewport = container.querySelector<HTMLDivElement>('[tabindex="0"]')!;
    Object.defineProperties(viewport, { scrollHeight: { configurable: true, value: 1000 }, clientHeight: { configurable: true, value: 400 } });
    viewport.scrollTop = 100; fireEvent.scroll(viewport);
    expect(screen.getByRole('button', { name: '回到最新' })).toBeTruthy();
    expect(screen.getByRole('img')).toBe(image);
    expect(fetchFile).toHaveBeenCalledTimes(1);

    fireEvent.click(thumbnail);
    const dialog = screen.getByRole('dialog');
    rerender(<Timeline state={{ ...state, draft: '无关的页面状态更新' }} />);
    expect(screen.getByRole('dialog')).toBe(dialog);
    // 回到底部会再次切换父组件的 showJump 状态，也不能影响附件的 open 状态。
    viewport.scrollTop = 600; fireEvent.scroll(viewport);
    expect(screen.getByRole('dialog')).toBe(dialog);
    expect(fetchFile).toHaveBeenCalledTimes(1);
  });

  it('工具图片保留在两层折叠详情内，内联生成图不回显 base64 文本', () => {
    const png = 'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+aE1sAAAAASUVORK5CYII=';
    const { container } = render(<Timeline state={snapshot({ turns: [{ id: 'turn', items: [{ id: 'generated', type: 'imageGeneration', status: 'completed', result: png }] }] })} />);
    expect(container.querySelector('img')).toBeNull();
    fireEvent.click(screen.getByRole('button', { name: /执行过程/ }));
    expect(container.querySelector('img')).toBeNull();
    fireEvent.click(screen.getByRole('button', { name: /生成图片/ }));
    expect(screen.getByRole('img').getAttribute('src')).toBe(`data:image/png;base64,${png}`);
    expect(container.textContent).not.toContain(png);
    expect(container.querySelector('pre')).toBeNull();
  });

  it('Markdown 图片链接不会把附件按钮嵌进外链，点击加载仅加载图片', () => {
    const { container } = render(<Timeline state={snapshot({ turns: [{ id: 'turn', items: [{ id: 'answer', type: 'agentMessage', text: '[![链接里的图](https://example.com/image.png)](https://example.com/page)' }] }] })} />);
    const load = screen.getByRole('button', { name: '加载图片' });
    expect(load.closest('a')).toBeNull();
    expect(container.querySelector('a button')).toBeNull();
    expect(screen.getByRole('link', { name: '打开图片链接' }).getAttribute('href')).toBe('https://example.com/page');
    fireEvent.click(load);
    expect(screen.getByRole('button', { name: '放大图片：链接里的图' }).closest('a')).toBeNull();
  });

  it('工具默认折叠，打开后只保留末尾 80,000 字符并跨流式更新保持展开', () => {
    const tool = { id: 'tool', type: 'commandExecution', status: 'inProgress', aggregatedOutput: '不得保留的开头' + 'x'.repeat(80000) };
    const value = snapshot({ turns: [{ id: 'turn', items: [tool] }] });
    const { rerender } = render(<Timeline state={value} />);
    expect(screen.queryByRole('button', { name: /运行命令/ })).toBeNull();
    fireEvent.click(screen.getByRole('button', { name: /执行过程/ }));
    expect(screen.getByRole('button', { name: /运行命令/ }).getAttribute('aria-expanded')).toBe('false');
    fireEvent.click(screen.getByRole('button', { name: /运行命令/ }));
    expect(screen.getByText('输出较长，仅显示最后 80,000 字符。')).toBeTruthy();
    expect(screen.queryByText(/不得保留的开头/)).toBeNull();
    rerender(<Timeline state={{ ...value, turns: [{ id: 'turn', items: [{ ...tool, status: 'completed', aggregatedOutput: '新结果' }] }] }} />);
    expect(screen.getByText('新结果')).toBeTruthy();
    expect(screen.getByRole('button', { name: /运行命令/ }).getAttribute('aria-expanded')).toBe('true');
  });

  it('连续活动按正文和轮次分组，Markdown 独立展示且隐藏推理不进入内容或计数', () => {
    const { container } = render(<Timeline state={snapshot({ turns: [
      { id: 'one', items: [
        { id: 'user', type: 'userMessage', content: [{ type: 'text', text: '开始修改' }] },
        { id: 'command', type: 'commandExecution', status: 'completed', command: '检查源码' },
        { id: 'reasoning', type: 'reasoning', text: '不能泄露的内部推理' },
        { id: 'compaction', type: 'contextCompaction', text: '不能泄露的压缩内容' },
        { id: 'files', type: 'fileChange', status: 'completed', changes: [{ path: 'src/example.ts', diff: '+ 修复结果' }] },
        { id: 'answer', type: 'agentMessage', text: '**修改说明**\n\n已更新 `example.ts`。' },
        { id: 'mcp', type: 'mcpToolCall', status: 'completed', result: '工具结果' },
        { id: 'followup', type: 'userMessage', content: [{ type: 'text', text: '再查一下文档' }] },
        { id: 'search', type: 'webSearch', query: '文档关键词' },
      ] },
      { id: 'two', items: [
        { id: 'other-command', type: 'commandExecution', status: 'completed', command: '下一轮检查' },
        { id: 'final', type: 'agentMessage', text: '最后的回答' },
      ] },
    ] })} />);

    const groups = screen.getAllByRole('button', { name: /执行过程/ });
    expect(groups).toHaveLength(4);
    expect(groups.map(group => group.getAttribute('aria-expanded'))).toEqual(['false', 'false', 'false', 'false']);
    expect(groups[0].textContent).toContain('2 项');
    expect(groups.slice(1).every(group => group.textContent?.includes('1 项'))).toBe(true);
    // 同时断言 DOM 顺序，防止把正文移到所有工具之前、吞进折叠容器或跨轮次合并。
    const blocks = Array.from(container.querySelectorAll('[data-timeline-item]'));
    expect(blocks.map(block => Boolean(within(block as HTMLElement).queryByRole('button', { name: /执行过程/ })))).toEqual([false, true, false, true, false, true, true, false]);
    expect(container.querySelector('strong')?.textContent).toBe('修改说明');
    expect(container.querySelector('code')?.textContent).toBe('example.ts');
    expect(screen.getByText('最后的回答')).toBeTruthy();

    for (const group of groups) fireEvent.click(group);
    expect(screen.queryByText('不能泄露的内部推理')).toBeNull();
    expect(screen.queryByText('不能泄露的压缩内容')).toBeNull();
    expect(screen.getAllByRole('button', { name: /运行命令/ })).toHaveLength(2);
    fireEvent.click(screen.getByRole('button', { name: /修改文件/ }));
    expect(screen.getByText(/src\/example.ts/).textContent).toContain('+ 修复结果');
  });

  it('活动追加、完成及新正文不会重置外层和单项状态，新活动组仍默认收起', () => {
    const tool = { id: 'command', type: 'commandExecution', status: 'inProgress', aggregatedOutput: '执行输出' };
    const value = snapshot({ turns: [{ id: 'turn', items: [tool] }] });
    const { rerender } = render(<Timeline state={value} />);
    const group = screen.getByRole('button', { name: /执行过程/ });
    fireEvent.click(group);
    const detail = screen.getByRole('button', { name: /运行命令/ });
    fireEvent.click(detail);

    const completed = { ...tool, status: 'completed', aggregatedOutput: '执行已完成' };
    const files = { id: 'files', type: 'fileChange', status: 'inProgress' };
    rerender(<Timeline state={{ ...value, turns: [{ id: 'turn', items: [completed, files] }] }} />);
    expect(screen.getByRole('button', { name: /执行过程/ })).toBe(group);
    expect(group.textContent).toContain('2 项');
    expect(group.getAttribute('aria-expanded')).toBe('true');
    expect(screen.getByRole('button', { name: /运行命令/ })).toBe(detail);
    expect(detail.getAttribute('aria-expanded')).toBe('true');
    expect(screen.getByText('执行已完成')).toBeTruthy();

    const answer = { id: 'answer', type: 'agentMessage', text: '**阶段结果**' };
    const search = { id: 'search', type: 'webSearch', query: '新的检索', status: 'inProgress' };
    const items = [completed, { ...files, status: 'completed' }, answer, search];
    rerender(<Timeline state={{ ...value, turns: [{ id: 'turn', items }] }} />);
    const groups = screen.getAllByRole('button', { name: /执行过程/ });
    expect(groups[0]).toBe(group);
    expect(groups[0].getAttribute('aria-expanded')).toBe('true');
    expect(groups[1].getAttribute('aria-expanded')).toBe('false');
    expect(screen.getByText('阶段结果').tagName).toBe('STRONG');

    fireEvent.click(group);
    // 收起后继续接收协议更新，不能擅自展开；重新查看时保留单项详情的展开状态。
    rerender(<Timeline state={{ ...value, turns: [{ id: 'turn', status: 'completed', items: [
      { ...completed, aggregatedOutput: '最终输出' }, items[1], answer, { ...search, status: 'completed' },
      { id: 'final', type: 'agentMessage', text: '全部完成' },
    ] }] }} />);
    expect(screen.getAllByRole('button', { name: /执行过程/ }).map(button => button.getAttribute('aria-expanded'))).toEqual(['false', 'false']);
    expect(screen.queryByRole('button', { name: /运行命令/ })).toBeNull();
    expect(screen.getByText('全部完成')).toBeTruthy();
    fireEvent.click(group);
    expect(screen.getByRole('button', { name: /运行命令/ })).toBe(detail);
    expect(detail.getAttribute('aria-expanded')).toBe('true');
    expect(screen.getByText('最终输出')).toBeTruthy();
  });

  it('空的流式助手正文先占据分组边界，首个正文字符到来不重建后续活动组', () => {
    const items = [
      { id: 'before', type: 'commandExecution', status: 'completed' },
      { id: 'streaming', type: 'agentMessage', text: '' },
      { id: 'after', type: 'fileChange', status: 'inProgress' },
    ];
    const value = snapshot({ turns: [{ id: 'turn', items }] });
    const { rerender } = render(<Timeline state={value} />);
    const groups = screen.getAllByRole('button', { name: /执行过程/ });
    expect(groups).toHaveLength(2);
    fireEvent.click(groups[1]);
    fireEvent.click(screen.getByRole('button', { name: /修改文件/ }));
    rerender(<Timeline state={{ ...value, turns: [{ id: 'turn', items: [items[0], { ...items[1], text: '正在继续修改' }, items[2]] }] }} />);
    expect(screen.getAllByRole('button', { name: /执行过程/ })[1]).toBe(groups[1]);
    expect(groups[1].getAttribute('aria-expanded')).toBe('true');
    expect(screen.getByRole('button', { name: /修改文件/ }).getAttribute('aria-expanded')).toBe('true');
    expect(screen.getByText('正在继续修改')).toBeTruthy();
  });

  it('活动组收起时仍显示失败和执行中，不因命令已结束或其他活动继续而掩盖错误', () => {
    render(<Timeline state={snapshot({ turns: [{ id: 'turn', items: [
      { id: 'command', type: 'commandExecution', status: 'completed', exitCode: 2, aggregatedOutput: '命令错误详情' },
      { id: 'mcp', type: 'mcpToolCall', status: 'failed', error: '调用错误详情' },
      { id: 'files', type: 'fileChange', status: 'inProgress' },
    ] }] })} />);
    const group = screen.getByRole('button', { name: /执行过程/ });
    expect(group.getAttribute('aria-expanded')).toBe('false');
    expect(group.textContent).toContain('3 项');
    expect(group.textContent).toContain('执行中');
    expect(group.textContent).toContain('2 项失败');
    expect(screen.queryByText('命令错误详情')).toBeNull();
    expect(screen.queryByText('调用错误详情')).toBeNull();
    fireEvent.click(group);
    // 单项入口只显示名称；失败信息和退出码在单项详情中仍然可查。
    fireEvent.click(screen.getByRole('button', { name: '运行命令' }));
    expect(screen.getByText('完成 · 退出码 2')).toBeTruthy();
    expect(screen.getByText('命令错误详情')).toBeTruthy();
    fireEvent.click(screen.getByRole('button', { name: '调用工具' }));
    expect(screen.getByText('调用错误详情')).toBeTruthy();
  });

  it('缺少工具状态时不虚报完成，轮次失败结论保持在收起容器外', () => {
    render(<Timeline state={snapshot({ turns: [{ id: 'turn', status: 'failed', error: { message: '无法继续' }, items: [
      { id: 'unknown', type: 'futureTool', result: '未知工具结果' },
    ] }] })} />);
    const group = screen.getByRole('button', { name: /执行过程/ });
    expect(group.textContent).not.toContain('已完成');
    expect(group.getAttribute('aria-expanded')).toBe('false');
    expect(screen.getByText('本轮执行失败：无法继续')).toBeTruthy();
  });

  it('首次读取失败仍展示重试，不被误报为空会话；失败和中断轮次分别展示', () => {
    const { rerender } = render(<Timeline state={snapshot({ detailError: '暂时无法读取' })} />);
    expect(screen.queryByText('会话已就绪')).toBeNull();
    fireEvent.click(screen.getByRole('button', { name: '重新读取' }));
    expect(calls.retry).toHaveBeenCalledTimes(1);
    rerender(<Timeline state={snapshot({ turns: [{ id: 'one', status: 'failed', error: { message: '工具失败' } }, { id: 'two', status: 'interrupted' }] })} />);
    expect(screen.getByText('本轮执行失败：工具失败')).toBeTruthy();
    expect(screen.getByText('本轮已停止')).toBeTruthy();
  });

  it('用户翻阅旧消息时不抢滚动，回到底部后才跟随新内容', () => {
    const value = snapshot({ turns: [{ id: 'one', items: [{ id: 'a', type: 'agentMessage', text: '初始回复' }] }] });
    const { container, rerender } = render(<Timeline state={value} />);
    const viewport = container.querySelector<HTMLDivElement>('[tabindex="0"]')!;
    let height = 1000;
    Object.defineProperties(viewport, { scrollHeight: { configurable: true, get: () => height }, clientHeight: { configurable: true, value: 400 } });
    rerender(<Timeline state={{ ...value }} />);
    expect(viewport.scrollTop).toBe(1000);
    viewport.scrollTop = 100; fireEvent.scroll(viewport);
    height = 1200; rerender(<Timeline state={{ ...value, draft: '无关表单更新' }} />);
    expect(viewport.scrollTop).toBe(100);
    expect(screen.getByRole('button', { name: '回到最新' })).toBeTruthy();
    viewport.scrollTop = 800; fireEvent.scroll(viewport);
    height = 1400; rerender(<Timeline state={{ ...value }} />);
    expect(viewport.scrollTop).toBe(1400);
  });

  it('更早的记录插入后保持原来可见消息的位置，不跳回页面顶部', () => {
    const value = snapshot({ turnCursor: 'older', turns: [{ id: 'one', items: [{ id: 'a', type: 'agentMessage', text: '正在阅读的消息' }] }] });
    const { container, rerender } = render(<Timeline state={value} />);
    const viewport = container.querySelector<HTMLDivElement>('[tabindex="0"]')!;
    const message = container.querySelector<HTMLElement>('[data-timeline-item]')!;
    let height = 1000; let offset = 200;
    Object.defineProperties(viewport, { scrollHeight: { configurable: true, get: () => height }, clientHeight: { configurable: true, value: 400 } });
    // JSDOM 没有布局引擎，边界几何只模拟“上方新增 400px”的真实滚动场景。
    message.getBoundingClientRect = () => ({ top: offset - viewport.scrollTop, bottom: offset - viewport.scrollTop + 100, left: 0, right: 600, width: 600, height: 100, x: 0, y: offset - viewport.scrollTop, toJSON: () => ({}) });
    viewport.scrollTop = 120; fireEvent.scroll(viewport);
    fireEvent.click(screen.getByRole('button', { name: '加载更早的记录' }));
    expect(calls.older).toHaveBeenCalledTimes(1);
    rerender(<Timeline state={{ ...value, loadingOlder: true }} />);
    height = 1400; offset = 600;
    rerender(<Timeline state={{ ...value, loadingOlder: false, turnCursor: null }} />);
    expect(viewport.scrollTop).toBe(520);
    expect(message.getBoundingClientRect().top).toBe(80);
  });
});

describe('审批与补充问题的行为边界', () => {
  it('只显示协议允许的单次决策，不替代持久授权；双击期间只提交一次', async () => {
    const approval = request('item/commandExecution/requestApproval', { availableDecisions: ['accept', 'acceptForSession', 'cancel'] });
    calls.respond.mockReturnValue(new Promise(() => {}));
    render(<Requests state={snapshot({ requests: [approval] })} />);
    expect(screen.queryByRole('button', { name: '拒绝' })).toBeNull();
    expect(screen.queryByText(/允许本会话/)).toBeNull();
    const allow = screen.getByRole('button', { name: '本次允许' });
    fireEvent.click(allow); fireEvent.click(allow);
    expect(calls.respond).toHaveBeenCalledTimes(1);
    expect(calls.respond).toHaveBeenCalledWith(approval, { decision: 'accept' });
  });

  it('权限只允许原请求范围且限定本轮，拒绝时发送空权限', async () => {
    const permissions = { fileSystem: { read: ['D:/fixture'] }, network: null };
    const approval = request('item/permissions/requestApproval', { permissions });
    render(<Requests state={snapshot({ requests: [approval] })} />);
    fireEvent.click(screen.getByRole('button', { name: '允许本轮权限' }));
    expect(calls.respond).toHaveBeenLastCalledWith(approval, { permissions, scope: 'turn' });
    await waitFor(() => expect((screen.getByRole('button', { name: '拒绝权限' }) as HTMLButtonElement).disabled).toBe(false));
    fireEvent.click(screen.getByRole('button', { name: '拒绝权限' }));
    expect(calls.respond).toHaveBeenLastCalledWith(approval, { permissions: {}, scope: 'turn' });
  });

  it('每题必填，支持多选与私密输入，流式更新和临时失去能力不清草稿', async () => {
    const questions = request('item/tool/requestUserInput', { questions: [
      { id: 'choices', question: '选择目标', isMultiple: true, options: [{ label: '目标一' }, { label: '目标二' }] },
      { id: 'secret', question: '输入私密答案', isSecret: true },
    ] });
    const value = snapshot({ requests: [questions] });
    const { rerender } = render(<Requests state={value} />);
    fireEvent.click(screen.getByRole('button', { name: '提交回答' }));
    expect(calls.respond).not.toHaveBeenCalled();
    expect(screen.getByRole('alert').textContent).toContain('请回答每个问题');
    fireEvent.click(screen.getByLabelText('目标一')); fireEvent.click(screen.getByLabelText('目标二'));
    fireEvent.change(screen.getByLabelText('私密回答'), { target: { value: '  保留空格的答案  ' } });
    rerender(<Requests state={{ ...value, streamConnected: false, requests: [{ ...questions, params: { ...questions.params } }] }} />);
    expect((screen.getByLabelText('私密回答') as HTMLInputElement).value).toBe('  保留空格的答案  ');
    expect((screen.getByRole('button', { name: '提交回答' }) as HTMLButtonElement).disabled).toBe(true);
    rerender(<Requests state={{ ...value }} />);
    fireEvent.click(screen.getByRole('button', { name: '提交回答' }));
    expect(calls.respond).toHaveBeenCalledWith(questions, { answers: { choices: { answers: ['目标一', '目标二'] }, secret: { answers: ['  保留空格的答案  '] } } });
    expect(sessionStorage.length).toBe(0);
  });

  it('其他回答覆盖预设选择，未知请求引导桌面且没有审批按钮', () => {
    const question = request('item/tool/requestUserInput', { questions: [{ id: 'one', question: '选择方案', isOther: true, options: [{ label: '默认方案' }] }] });
    const { rerender } = render(<Requests state={snapshot({ requests: [question] })} />);
    fireEvent.click(screen.getByLabelText('默认方案')); fireEvent.click(screen.getByLabelText('其他回答'));
    fireEvent.change(screen.getByLabelText('填写你的回答'), { target: { value: '自己的方案' } });
    fireEvent.click(screen.getByRole('button', { name: '提交回答' }));
    expect(calls.respond).toHaveBeenCalledWith(question, { answers: { one: { answers: ['自己的方案'] } } });
    rerender(<Requests state={snapshot({ requests: [request('mcp/unknown', {})] })} />);
    expect(screen.getByText(/此请求需要在 Codex 桌面处理/)).toBeTruthy();
    expect(screen.queryByRole('button', { name: /本次允许|提交回答|允许本轮/ })).toBeNull();
  });
});
