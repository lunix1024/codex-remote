import { Children, createContext, isValidElement, useContext, useEffect, useLayoutEffect, useMemo, useRef, useState, type ReactNode } from 'react';
import Markdown, { type Components } from 'react-markdown';
import remarkGfm from 'remark-gfm';
import { ArrowDown, Check, ChevronDown, Clipboard, FileCode2, History, LoaderCircle, MessageSquare, RotateCcw, SquareTerminal, StopCircle, TriangleAlert, Wrench } from 'lucide-react';
import { Button } from '@/components/ui/button';
import { Badge } from '@/components/ui/badge';
import { Collapsible, CollapsibleContent, CollapsibleTrigger } from '@/components/ui/collapsible';
import { Skeleton } from '@/components/ui/skeleton';
import { Attachment } from '@/components/attachments';
import { fileSource, imageSource, resolveLocalPath, toolAttachments, userAttachment } from '@/lib/attachments';
import { userMessageParts } from '@/lib/user-message';
import { actions, isThreadActive, threadCapabilities } from '@/lib/controller';
import { completedTurnId } from '@/lib/thread-activity';
import { copyText } from '@/lib/clipboard';
import type { RecordData, Turn, WorkbenchState } from '@/lib/types';

/** 披露操作由视口统一保存按钮坐标，子组件不用感知滚动容器或网络加载的时序。 */
const DisclosureContext = createContext<(element: HTMLElement | null) => void>(() => {});

/** 协议内容始终作为数据渲染：未知工具仅展示文本，禁止把后端返回值拼入 HTML。 */
function readable(value: unknown): string {
  if (typeof value === 'string') return value;
  if (value === undefined || value === null) return '';
  try { return JSON.stringify(value, null, 2); } catch { return String(value); }
}

/** 外链只允许普通网页、邮箱及页内锚点；本机文件另走鉴权读取，自定义协议保持纯文本。 */
function safeLink(value: string | undefined): string | undefined {
  if (!value) return undefined;
  if (value.startsWith('#')) return value;
  try {
    const url = new URL(value);
    return ['http:', 'https:', 'mailto:'].includes(url.protocol) ? url.href : undefined;
  } catch { return undefined; }
}

/** 链接中的图片会渲染成交互式附件，不能再套外层 a，否则点击放大会同时跳转。 */
function containsMarkdownImage(node: RecordData | undefined): boolean {
  return node?.tagName === 'img' || Boolean(node?.children?.some((child: RecordData) => containsMarkdownImage(child)));
}

function CodeBlock({ children }: { children: ReactNode }) {
  const child = Children.toArray(children).find(isValidElement);
  const props = child && isValidElement<{ children?: ReactNode; className?: string }>(child) ? child.props : null;
  const code = String(props?.children ?? children ?? '').replace(/\n$/, '');
  const language = props?.className?.match(/language-([^\s]+)/)?.[1] || '代码';
  const [copyStatus, setCopyStatus] = useState<'idle' | 'copied' | 'failed'>('idle');
  useEffect(() => {
    if (copyStatus === 'idle') return;
    const timer = window.setTimeout(() => setCopyStatus('idle'), 2000);
    return () => window.clearTimeout(timer);
  }, [copyStatus]);
  return <div className="my-4 min-w-0 overflow-hidden rounded-xl border bg-muted/35">
    <div className="flex items-center justify-between gap-3 border-b px-4 py-1.5">
      <span className="truncate font-mono text-xs text-muted-foreground">{language}</span>
      <Button variant="ghost" size="sm" className="h-9 gap-1.5 text-xs" onClick={async () => {
        try { await copyText(code); setCopyStatus('copied'); } catch { setCopyStatus('failed'); }
      }} aria-label={copyStatus === 'copied' ? '代码已复制' : '复制代码'}>
        {copyStatus === 'copied' ? <Check className="size-3.5" /> : <Clipboard className="size-3.5" />}
        {copyStatus === 'copied' ? '已复制' : copyStatus === 'failed' ? '请手动复制' : '复制'}
      </Button>
    </div>
    <pre className="m-0 max-w-full overflow-x-auto p-4 text-[13px] leading-6"><code>{code}</code></pre>
  </div>;
}

/** Markdown 不启用 raw HTML；附件组件验证所有图片来源，远端图片仅在用户点击后加载。 */
function MessageBody({ text, cwd }: { text: string; cwd?: string }) {
  // ReactMarkdown 把这些函数当作组件类型。父级滚动或流式更新时不能重新创建类型，
  // 否则图片会卸载、重读并关闭已打开的预览；只有解析相对路径的目录变化才需要重建。
  const components = useMemo<Components>(() => ({
      p: ({ children }) => <p className="my-3 first:mt-0 last:mb-0">{children}</p>,
      a: ({ children, href, node }) => {
        // urlTransform 保留本机路径，由此处分类；未经安全分类的原始 href 永不直接放入 DOM。
        if (containsMarkdownImage(node)) {
          const target = safeLink(href);
          return <span className="inline-flex w-full min-w-0 flex-col">{children}{target && <a href={target} target="_blank" rel="noopener noreferrer" referrerPolicy="no-referrer" className="inline-flex min-h-11 w-fit items-center text-xs underline underline-offset-4">打开图片链接</a>}</span>;
        }
        if (resolveLocalPath(href, cwd)) return <Attachment source={fileSource(href, cwd, typeof children === 'string' ? children : undefined)} />;
        const target = safeLink(href);
        return target ? <a href={target} target={target.startsWith('#') ? undefined : '_blank'} rel="noopener noreferrer" referrerPolicy="no-referrer" className="underline decoration-primary/45 underline-offset-4 hover:decoration-primary">{children}</a> : <span>{children}</span>;
      },
      img: ({ alt, src }) => <Attachment source={imageSource(typeof src === 'string' ? src : '', cwd, alt || '图片')} />,
      pre: ({ children }) => <CodeBlock>{children}</CodeBlock>,
      code: ({ children, className }) => <code className={className || 'rounded bg-muted px-1.5 py-0.5 font-mono text-[0.9em]'}>{children}</code>,
      h1: ({ children }) => <h2 className="mb-3 mt-6 text-xl font-semibold tracking-tight">{children}</h2>,
      h2: ({ children }) => <h3 className="mb-3 mt-6 text-lg font-semibold tracking-tight">{children}</h3>,
      h3: ({ children }) => <h4 className="mb-2 mt-5 font-semibold">{children}</h4>,
      ul: ({ children }) => <ul className="my-3 list-disc space-y-1 pl-5">{children}</ul>,
      ol: ({ children }) => <ol className="my-3 list-decimal space-y-1 pl-5">{children}</ol>,
      blockquote: ({ children }) => <blockquote className="my-4 border-l-2 border-primary/35 pl-4 text-muted-foreground">{children}</blockquote>,
      table: ({ children }) => <div className="my-4 max-w-full overflow-x-auto rounded-lg border"><table className="w-full border-collapse text-left text-sm">{children}</table></div>,
      th: ({ children }) => <th className="border-b bg-muted/60 px-3 py-2 font-medium">{children}</th>,
      td: ({ children }) => <td className="border-b px-3 py-2 last:border-b-0">{children}</td>,
      hr: () => <hr className="my-6 border-border" />,
  }), [cwd]);
  return <div className="min-w-0 text-sm leading-7 [overflow-wrap:anywhere] sm:text-[15px]">
    <Markdown remarkPlugins={[remarkGfm]} skipHtml urlTransform={value => value} components={components}>{text}</Markdown>
  </div>;
}

const toolNames: Record<string, string> = { commandExecution: '运行命令', fileChange: '修改文件', mcpToolCall: '调用工具', dynamicToolCall: '调用工具', webSearch: '检索网页', imageView: '查看图片', imageGeneration: '生成图片', autoApprovalReview: '自动审核', collabAgentToolCall: '协作任务' };
const toolStates: Record<string, string> = { completed: '完成', inProgress: '执行中', failed: '失败', declined: '已拒绝', interrupted: '已停止' };

/** 命令已退出不等于执行成功：非零退出码也必须在收起后的摘要中可见。 */
function activityFailed(item: RecordData): boolean {
  return item.status === 'failed' || (item.type === 'commandExecution' && item.status !== 'inProgress' && typeof item.exitCode === 'number' && item.exitCode !== 0);
}

/** 只有单条展开才读取工具正文，收起和用时展开均不产生详情请求。 */
function ToolItem({ item, cwd, turnId, state }: { item: RecordData; cwd?: string; turnId?: string; state?: WorkbenchState }) {
  const root = useRef<HTMLDivElement>(null);
  const beginDisclosure = useContext(DisclosureContext);
  const [open, setOpen] = useState(false);
  const deferred = Boolean(item.detailsDeferred && turnId && state);
  const detail = state?.itemDetails?.[`${turnId}/${item.id}`];
  useEffect(() => { if (open && deferred && !detail) void actions.loadItemDetail(turnId!, item.id); }, [open, deferred, detail, turnId, item.id]);
  const active = item.status === 'inProgress';
  return <Collapsible ref={root} open={open} onOpenChange={next => { beginDisclosure(root.current); setOpen(next); }} className={deferred ? 'min-w-0' : 'min-w-0 rounded-xl border bg-card/60'}>
    <CollapsibleTrigger className="flex min-h-11 w-full min-w-0 items-center gap-2.5 rounded-xl px-3 py-2 text-left text-sm transition-colors hover:bg-muted/60 focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-ring sm:px-4">
      {active ? <LoaderCircle className="size-4 shrink-0 animate-spin text-primary motion-reduce:animate-none" /> : item.type === 'fileChange' ? <FileCode2 className="size-4 shrink-0 text-muted-foreground" /> : <Wrench className="size-4 shrink-0 text-muted-foreground" />}
      <span className="min-w-0 flex-1 truncate">{item.title || item.tool || item.name || toolNames[item.type] || '工具活动'}</span>
      <ChevronDown className={'size-4 shrink-0 text-muted-foreground transition-transform ' + (open ? 'rotate-180' : '')} />
    </CollapsibleTrigger>
    <CollapsibleContent>
      {open && (!deferred || detail?.loaded ? <ToolBody item={deferred ? detail!.item! : item} cwd={cwd} />
        : detail?.error ? <div role="alert" className="space-y-2 p-3 text-sm text-destructive"><p>{detail.error}</p><Button variant="ghost" className="min-h-12" onClick={() => void actions.loadItemDetail(turnId!, item.id)}>重试读取工具详情</Button></div>
        : <p role="status" className="flex items-center gap-2 p-3 text-sm"><LoaderCircle className="size-4 animate-spin motion-reduce:animate-none" />正在读取工具详情…</p>)}
    </CollapsibleContent>
  </Collapsible>;
}

/** 延迟挂载正文渲染器，避免工具收起时拼接大型输出或解析附件。 */
function ToolBody({ item, cwd }: { item: RecordData; cwd?: string }) {
  const active = item.status === 'inProgress';
  const command = Array.isArray(item.command) ? item.command.join(' ') : readable(item.command);
  const directory = typeof item.cwd === 'string' ? item.cwd : cwd;
  const attachments = toolAttachments(item, directory);
  let output = item.aggregatedOutput ?? item.output ?? item.result ?? item.error;
  // 生成图片的 result 可能有数百万个 base64 字符，交给附件组件而不是再显示一份文本输出。
  if (item.type === 'imageGeneration') output = item.error;
  if (item.type === 'dynamicToolCall' || item.type === 'functionCallOutput') {
    const parts = item.type === 'dynamicToolCall' ? item.contentItems : item.output;
    if (Array.isArray(parts)) output = parts.filter(part => !['inputImage', 'input_image'].includes(part?.type)).map(part => part.text || readable(part)).join('\n');
  }
  if (item.type === 'fileChange') output = (item.changes || []).map((change: RecordData) => readable(change.path) + '\n' + (change.diff || readable(change.kind))).join('\n\n');
  if (item.type === 'webSearch') output = item.query || item.action?.query || output;
  const text = readable(output);
  return (
      <div className="min-w-0 space-y-3 border-t p-3 sm:p-4">
        {(toolStates[item.status] || item.exitCode !== undefined && item.exitCode !== null) && <p className="text-xs text-muted-foreground">{toolStates[item.status]}{item.exitCode !== undefined && item.exitCode !== null ? ` · 退出码 ${item.exitCode}` : ''}</p>}
        {command && <pre className="max-w-full overflow-x-auto rounded-lg bg-muted/60 p-3 font-mono text-xs leading-6">{command}</pre>}
        {item.cwd && <p className="text-xs text-muted-foreground [overflow-wrap:anywhere]">目录：{readable(item.cwd)}</p>}
        {text.length > 80000 && <p className="text-xs text-muted-foreground">输出较长，仅显示最后 80,000 字符。</p>}
        {output !== undefined && output !== null && <pre className="max-h-96 max-w-full overflow-auto whitespace-pre-wrap font-mono text-xs leading-6 [overflow-wrap:anywhere]">{text.slice(-80000)}</pre>}
        {attachments.map((source, index) => <Attachment key={index} source={source} />)}
        {item.type === 'fileChange' && Array.isArray(item.changes) && item.changes.map((change: RecordData, index: number) => typeof change.path === 'string' ? <Attachment key={change.path + ':' + index} source={fileSource(change.path, directory, undefined, true)} /> : null)}
        {!command && !item.cwd && !text && !attachments.length && <p className="text-xs text-muted-foreground">{active ? '正在执行，等待结果。' : '该活动没有可显示的额外输出。'}</p>}
      </div>
  );
}

function contentText(item: RecordData) {
  if (item.type !== 'userMessage') return readable(item.text);
  return (Array.isArray(item.content) ? item.content : []).map((part: RecordData) => part.text || '').join('\n');
}
function visibleItem(item: RecordData) {
  return !['reasoning', 'contextCompaction'].includes(item.type) && (item.type !== 'agentMessage' || Boolean(contentText(item)));
}

type ActivityEntry = { key: string; item: RecordData };
type TimelineBlock =
  | { kind: 'message'; key: string; item: RecordData }
  | { kind: 'activities'; key: string; entries: ActivityEntry[] };

/**
 * 每轮单独分组，保持协议原始顺序。正文始终是边界，即使助手正文还在等待首个流式字符，
 * 也不把它前后的工具先合并再拆开；这样正文开始显示时不会重置后续活动的展开状态。
 * 隐藏的推理与上下文压缩直接跳过，不渲染、也不进入活动计数或摘要。
 */
function timelineBlocks(items: RecordData[]): TimelineBlock[] {
  const blocks: TimelineBlock[] = [];
  let activities: Extract<TimelineBlock, { kind: 'activities' }> | null = null;
  items.forEach((item, index) => {
    // 缺少协议 ID 时用原始位置，不能用过滤后的序号，避免隐藏条目改变后续实例身份。
    const key = item.id ? 'id:' + item.id : 'index:' + index;
    if (item.type === 'userMessage' || item.type === 'agentMessage') {
      activities = null;
      if (visibleItem(item)) blocks.push({ kind: 'message', key: 'message:' + key, item });
      return;
    }
    if (!visibleItem(item)) return;
    if (!activities) {
      // 首个活动提供稳定 key；后续追加活动、状态完成或正文到达都不重建整个容器。
      activities = { kind: 'activities', key: 'activities:' + key, entries: [] };
      blocks.push(activities);
    }
    activities.entries.push({ key, item });
  });
  return blocks;
}

/** 连续活动只占一行；用户主动展开后，才挂载原有逐项详情。 */
function ActivityGroup({ entries, cwd }: { entries: ActivityEntry[]; cwd?: string }) {
  const [open, setOpen] = useState(false);
  const [hasOpened, setHasOpened] = useState(false);
  const active = entries.some(({ item }) => item.status === 'inProgress');
  const failures = entries.filter(({ item }) => activityFailed(item)).length;
  const declined = entries.some(({ item }) => item.status === 'declined');
  const interrupted = entries.some(({ item }) => item.status === 'interrupted');
  const summary = failures ? `${failures} 项失败` : declined ? '有活动被拒绝' : !active && interrupted ? '已停止'
    : entries.every(({ item }) => item.status === 'completed') ? '已完成' : '';

  return <Collapsible open={open} onOpenChange={next => { setOpen(next); if (next) setHasOpened(true); }} className="min-w-0 rounded-xl border border-border/75 bg-muted/20">
    <CollapsibleTrigger className="flex min-h-11 w-full min-w-0 flex-wrap items-center gap-x-2 gap-y-1 rounded-xl px-3 py-2.5 text-left text-sm transition-colors hover:bg-muted/50 focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-ring sm:px-4">
      {failures ? <TriangleAlert className="size-4 shrink-0 text-destructive" aria-hidden="true" /> : active ? <LoaderCircle className="size-4 shrink-0 animate-spin text-primary motion-reduce:animate-none" aria-hidden="true" /> : <Wrench className="size-4 shrink-0 text-muted-foreground" aria-hidden="true" />}
      <span className="font-medium">执行过程</span>
      <span className="text-xs text-muted-foreground">{entries.length} 项</span>
      <span className="ml-auto flex items-center gap-2 text-xs">
        {active && <span className="text-primary">执行中</span>}
        {summary && <span className={failures || declined ? 'text-destructive' : 'text-muted-foreground'}>{summary}</span>}
        <ChevronDown className={'size-4 shrink-0 text-muted-foreground transition-transform ' + (open ? 'rotate-180' : '')} aria-hidden="true" />
      </span>
    </CollapsibleTrigger>
    {/* 展开过的条目保持挂载，重新收起仅隐藏；保留用户正在看的单项详情与流式更新状态。 */}
    <CollapsibleContent forceMount={hasOpened ? true : undefined} hidden={!open}>
      <div className="min-w-0 space-y-2 border-t border-border/70 p-2 sm:p-3">
        {entries.map(({ key, item }) => <ToolItem key={key} item={item} cwd={cwd} />)}
      </div>
    </CollapsibleContent>
  </Collapsible>;
}

/** 摘要与执行过程分别读取；折叠时不请求网络、不挂载完整历史或解析工具输出。 */
function TurnHistoryPanel({ turn, state }: { turn: Turn; state: WorkbenchState }) {
  const [open, setOpen] = useState(false);
  const history = state.turnHistory?.[turn.id];
  useEffect(() => {
    if (open && !history) void actions.loadTurnHistory(turn.id);
  }, [open, history, turn.id]);
  const visibleIds = new Set((turn.items || []).map(item => item.id));
  const extra = (history?.items || []).filter(item => !visibleIds.has(item.id));
  return <Collapsible open={open} onOpenChange={setOpen} className="min-w-0 rounded-xl border border-border/75 bg-muted/20">
    <CollapsibleTrigger className="flex min-h-12 w-full items-center gap-2 rounded-xl px-3 py-2.5 text-left text-sm hover:bg-muted/50 focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-ring">
      <History className="size-4 shrink-0" aria-hidden="true" /><span className="flex-1">查看执行过程</span><ChevronDown className={'size-4 transition-transform ' + (open ? 'rotate-180' : '')} aria-hidden="true" />
    </CollapsibleTrigger>
    <CollapsibleContent>
      {open && <div className="min-w-0 space-y-3 border-t p-3">
        {timelineBlocks(extra).map(block => renderTimelineBlock(block, state.selected?.cwd, turn.id + ':history'))}
        {history?.loading && <p role="status" className="flex items-center gap-2 text-sm"><LoaderCircle className="size-4 animate-spin motion-reduce:animate-none" />正在读取执行过程…</p>}
        {history?.error && <div role="alert" className="text-sm text-destructive"><p>{history.error}</p><Button variant="ghost" className="min-h-12" onClick={() => void actions.loadTurnHistory(turn.id)}>重试读取执行过程</Button></div>}
        {!history?.loading && !history?.error && history?.nextCursor && <Button variant="ghost" className="min-h-12" onClick={() => void actions.loadTurnHistory(turn.id)}>加载更多过程</Button>}
        {history?.loaded && !history.loading && !history.error && !history.nextCursor && !extra.length && <p className="text-sm text-muted-foreground">本轮没有额外的执行过程。</p>}
      </div>}
    </CollapsibleContent>
  </Collapsible>;
}

/** 主正文和分页详情复用相同的安全渲染器；原始工具顺序与稳定实例身份均保留。 */
function renderTimelineBlock(block: TimelineBlock, cwd: string | undefined, prefix: string) {
  return <div key={block.key} data-timeline-item={prefix + ':' + block.key} className="min-w-0">
    {block.kind === 'message' ? <TimelineItem item={block.item} cwd={cwd} /> : <ActivityGroup entries={block.entries} cwd={cwd} />}
  </div>;
}
function TurnContent({ turn, state }: { turn: Turn; state: WorkbenchState }) {
  if (turn.itemsView === 'timeline') return <TimelineTurn turn={turn} state={state} />;
  const blocks = timelineBlocks(turn.items || []);
  const insertion = blocks.findIndex(block => block.kind !== 'message' || block.item.type !== 'userMessage');
  const children: ReactNode[] = [];
  blocks.forEach((block, index) => {
    if (turn.itemsView === 'summary' && index === insertion) children.push(<TurnHistoryPanel key="history" turn={turn} state={state} />);
    children.push(renderTimelineBlock(block, state.selected?.cwd, turn.id));
  });
  if (turn.itemsView === 'summary' && insertion === -1) children.push(<TurnHistoryPanel key="history" turn={turn} state={state} />);
  return children;
}

/** 完成的轮次默认只显示问题、用时和结果；过程文字与工具标题均已包含在首屏数据中。 */
function TimelineTurn({ turn, state }: { turn: Turn; state: WorkbenchState }) {
  // 同一轮里的追加也是用户发言边界，必须保持在折叠区外并保留与问题、答案的顺序。
  const segments: RecordData[][] = []; let response = false;
  for (const item of turn.items || []) {
    if (!segments.length || item.type === 'userMessage' && response) { segments.push([]); response = false; }
    segments[segments.length - 1].push(item);
    if (item.type !== 'userMessage') response = true;
  }
  return <>{segments.map((items,index) => <TimelineSegment key={items[0]?.id || index} turn={{...turn,items,...(index ? {processLabel:'执行过程'} : {})}} state={state} />)}</>;
}

function TimelineSegment({ turn, state }: { turn: Turn; state: WorkbenchState }) {
  const items = turn.items || [];
  let count = 0; while (count < items.length && items[count].type === 'userMessage') count++;
  const leading = items.slice(0, count); const rest = items.slice(count);
  const results = rest.filter(item => item.type === 'plan' || (item.type === 'agentMessage' && item.phase === 'final_answer'));
  const process = rest.filter(item => !results.includes(item) && !['reasoning', 'contextCompaction'].includes(item.type));
  return <>
    {leading.map(item => <TimelineItem key={item.id} item={item} cwd={state.selected?.cwd} />)}
    {process.length > 0 && <TimelineProcess turn={turn} state={state} items={process} />}
    {results.map(item => <TimelineItem key={item.id} item={item} cwd={state.selected?.cwd} />)}
  </>;
}

/** 用时按钮只切换已加载数据的可见性，内部不触发任何历史或工具请求。 */
function TimelineProcess({ turn, state, items }: { turn: Turn; state: WorkbenchState; items: RecordData[] }) {
  const [open, setOpen] = useState(turn.status === 'inProgress');
  const root = useRef<HTMLDivElement>(null);
  const beginDisclosure = useContext(DisclosureContext);
  return <Collapsible ref={root} open={open} onOpenChange={next => { beginDisclosure(root.current); setOpen(next); }} className="min-w-0">
    <CollapsibleTrigger className="flex min-h-12 items-center gap-2 rounded-md px-1 text-left text-sm text-muted-foreground hover:text-foreground focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-ring">
      <span>{turn.processLabel || turnDurationLabel(turn)}</span><ChevronDown className={'size-3.5 transition-transform ' + (open ? 'rotate-180' : '')} aria-hidden="true" />
    </CollapsibleTrigger>
    <CollapsibleContent>
      {open && <div className="min-w-0 space-y-4 py-2">{items.map(item => ['userMessage', 'agentMessage', 'plan'].includes(item.type)
        ? <TimelineItem key={item.id} item={item} cwd={state.selected?.cwd} />
        : <ToolItem key={item.id} item={item} cwd={state.selected?.cwd} turnId={turn.id} state={state} />)}</div>}
    </CollapsibleContent>
  </Collapsible>;
}

/** 优先使用协议时长，兼容只提供秒级轮次时间戳的后端。 */
function turnDurationLabel(turn: Turn): string {
  if (turn.status === 'inProgress') return '执行中';
  const ms = typeof turn.durationMs === 'number' ? turn.durationMs
    : typeof turn.startedAt === 'number' && typeof turn.completedAt === 'number' ? (turn.completedAt - turn.startedAt) * 1000 : null;
  if (ms === null) return '用时';
  const total = Math.max(0, Math.floor(ms / 1000)); const hours = Math.floor(total / 3600); const minutes = Math.floor(total % 3600 / 60);
  return `用时 ${hours ? `${hours}小时 ` : ''}${minutes ? `${minutes}分钟 ` : ''}${total % 60}秒`;
}

function TimelineItem({ item, cwd }: { item: RecordData; cwd?: string }) {
  const user = item.type === 'userMessage';
  const parts = user && Array.isArray(item.content) ? userMessageParts(item.content, cwd) : null;
  const attachments = parts?.map(part => userAttachment(part, cwd)).filter(source => source !== null) || [];
  const ordered = [...attachments.filter(source => source.image), ...attachments.filter(source => !source.image)];
  return <article className={'min-w-0 ' + (user ? 'ml-auto max-w-[94%] rounded-[24px] rounded-br-lg border border-primary/5 bg-secondary/65 px-4 py-3 sm:max-w-[88%] sm:px-5' : 'py-1')}>
    <div className={'mb-2 flex items-center gap-2 text-xs font-medium ' + (user ? 'text-muted-foreground' : 'text-foreground')}>
      {!user && <SquareTerminal className="size-4 text-primary" aria-hidden="true" />}<span>{user ? '你' : 'Codex'}</span>
    </div>
    {parts ? parts.map((part: RecordData, index: number) => {
      // 只清理已知的桌面附件包装，正文与原有附件仍按顺序展示；不改写原始 UserInput。
      const source = userAttachment(part, cwd);
      return !source && part.text ? <MessageBody key={index} text={readable(part.text)} cwd={cwd} /> : null;
    }) : <MessageBody text={contentText(item)} cwd={cwd} />}
    {ordered.length > 0 && <div className="mt-3 flex max-w-full gap-2 overflow-x-auto overscroll-contain pb-1" aria-label={`消息附件，共 ${ordered.length} 个`}>{ordered.map((source, index) => <Attachment key={index} source={source} compact />)}</div>}
  </article>;
}

type ScrollAnchor = { threadId: string; key?: string; offset: number; height: number; top: number };

export function Timeline({ state }: { state: WorkbenchState }) {
  const disclosureAnchor = useRef<{ element: HTMLElement; top: number } | null>(null);
  const viewport = useRef<HTMLDivElement>(null);
  const content = useRef<HTMLDivElement>(null);
  const followBottom = useRef(true);
  const gesture = useRef(false);
  const gestureTimer = useRef<ReturnType<typeof setTimeout> | undefined>(undefined);
  const programmaticTop = useRef<number | null>(null);
  const previousThread = useRef<string | undefined>(undefined);
  const initialPending = useRef(true);
  const prependAnchor = useRef<ScrollAnchor | null>(null);
  const [showJump, setShowJump] = useState(false);
  const threadId = state.selected?.id;
  const active = isThreadActive(state.selected);
  const requests = state.requests.filter(request => request.threadId === threadId);
  const blocked = threadCapabilities(state.selected).approvals && requests.some(request => request.params?.isBlocking !== false);
  const hasContent = state.turns.some(turn => (turn.items || []).some(visibleItem) || ['interrupted', 'failed'].includes(turn.status || ''));
  const scrollState = useRef({ threadId, loadingOlder: state.loadingOlder, hasContent });
  const latestState = useRef(state);
  latestState.current = state;
  function pauseFollowing() {
    disclosureAnchor.current = null;
    gesture.current = true; followBottom.current = false; initialPending.current = false;
    programmaticTop.current = null; clearTimeout(gestureTimer.current);
  }
  function finishGesture() {
    clearTimeout(gestureTimer.current);
    // 等待触摸惯性/滚轮连续事件结束，慢速上滑数像素时也不被流式更新拉回底部。
    gestureTimer.current = setTimeout(() => {
      gesture.current = false;
      const element = viewport.current;
      if (element) followBottom.current = element.scrollHeight - element.scrollTop - element.clientHeight < 4;
      confirmVisibleCompletion();
    }, 180);
  }
  useEffect(() => () => clearTimeout(gestureTimer.current), []);

  // 阅读标记必须晚于 DOM 绘制，并检查最新结果确实进入视口。后台、弹窗遮挡、
  // 详情失败或仍在旧消息位置时保留蓝点；关闭面板/切回前台后重新检查。
  function confirmVisibleCompletion() {
    const snapshot = latestState.current;
    const completion = completedTurnId(snapshot.selected);
    const element = viewport.current;
    if (!element || !completion || !snapshot.selected || document.hidden || document.querySelector('[role="dialog"]')
      || snapshot.sidebarOpen || snapshot.newDialogOpen || snapshot.loadingDetail || snapshot.detailError) return;
    const result = Array.from(element.querySelectorAll<HTMLElement>('[data-turn-id]')).find(node => node.dataset.turnId === completion);
    if (!result || !result.textContent?.trim()) return;
    const bounds = result.getBoundingClientRect(); const view = element.getBoundingClientRect();
    if (bounds.bottom > view.top && bounds.bottom <= view.bottom + 1 && element.scrollHeight - element.scrollTop - element.clientHeight < 100) {
      actions.markRead(snapshot.selected.id, completion);
    }
  }
  useEffect(() => {
    const check = () => { requestAnimationFrame(confirmVisibleCompletion); };
    const observer = new MutationObserver(check);
    observer.observe(document.body, { childList: true, subtree: true });
    document.addEventListener('visibilitychange', check);
    return () => { observer.disconnect(); document.removeEventListener('visibilitychange', check); };
  }, []);
  useEffect(() => { const frame = requestAnimationFrame(confirmVisibleCompletion); return () => cancelAnimationFrame(frame); });

  function setViewportTop(element: HTMLDivElement, target: number) {
    const previous = element.scrollTop;
    element.scrollTop = target;
    // scroll 事件异步送达，图片可能先增高；记录浏览器钳制后的实际位置（可能有小数），
    // 不能在事件里再用新的 scrollHeight 猜测这是不是用户主动上滚。
    // 相同位置不会产生新事件，保留上一条尚未送达的程序滚动标记。
    if (element.scrollTop !== previous) programmaticTop.current = element.scrollTop;
  }

  /** 用户点击展开即进入阅读状态，取消尚未结束的点击手势计时，避免其再次开启跟底。
   * 锚点持续到真实滚动、切换会话或回到最新，因此异步正文到达也不会改变按钮位置。 */
  function beginDisclosure(element: HTMLElement | null) {
    clearTimeout(gestureTimer.current);
    gesture.current = false; followBottom.current = false; initialPending.current = false;
    disclosureAnchor.current = element ? { element, top: element.getBoundingClientRect().top } : null;
  }
  function restoreDisclosure(element: HTMLDivElement) {
    const anchor = disclosureAnchor.current;
    if (!anchor?.element.isConnected) return false;
    setViewportTop(element, element.scrollTop + anchor.element.getBoundingClientRect().top - anchor.top);
    return true;
  }

  // React 更新 DOM 之后、浏览器绘制之前校正滚动；只有初次读取和本来在底部时跟随。
  // 翻页时保存可见消息的相对位置，比仅累加 scrollHeight 更能抵抗同时到达的流式输出。
  useLayoutEffect(() => {
    // ResizeObserver 不重新订阅每次流式渲染；在提交阶段更新引用，读取最新翻页/会话状态。
    scrollState.current = { threadId, loadingOlder: state.loadingOlder, hasContent };
    const element = viewport.current;
    if (!element) return;
    if (previousThread.current !== threadId) {
      previousThread.current = threadId;
      initialPending.current = true;
      followBottom.current = true;
      prependAnchor.current = null;
      disclosureAnchor.current = null;
      setShowJump(false);
    }
    const anchor = prependAnchor.current;
    if (anchor && anchor.threadId === threadId && !state.loadingOlder) {
      const node = Array.from(element.querySelectorAll<HTMLElement>('[data-timeline-item]')).find(item => item.dataset.timelineItem === anchor.key);
      setViewportTop(element, node ? element.scrollTop + node.getBoundingClientRect().top - element.getBoundingClientRect().top - anchor.offset : anchor.top + element.scrollHeight - anchor.height);
      prependAnchor.current = null;
    } else if (!state.loadingOlder && restoreDisclosure(element)) {
      // 披露锚点优先于自动跟底；高度变化只修正按钮的视觉位置。
    } else if (!state.loadingOlder && (followBottom.current || initialPending.current)) {
      setViewportTop(element, element.scrollHeight);
      if (!state.loadingDetail) initialPending.current = false;
    }
    const nearBottom = element.scrollHeight - element.scrollTop - element.clientHeight < 100;
    if (!nearBottom) followBottom.current = false;
    setShowJump(!followBottom.current && hasContent);
  });

  useEffect(() => {
    const element = viewport.current;
    const body = content.current;
    if (!element || !body || typeof ResizeObserver === 'undefined') return;
    let disposed = false;
    const observer = new ResizeObserver(() => {
      const current = scrollState.current;
      // 会话切换后浏览器仍可能投递上一轮观察结果；不得操作新会话的滚动位置。
      if (disposed || current.threadId !== threadId || viewport.current !== element) return;
      // 翻页由原有可见消息锚点负责定位，首次 observer 回调也不能越过这条边界。
      if (current.loadingOlder || prependAnchor.current) return;
      // 图片解码、异步预览和工具展开只重绘子组件，不会触发上面的父级 layout effect。
      // 只延续用户原本的跟底意图；已经上滚阅读时，内容长高也不抢走当前位置。
      if (!restoreDisclosure(element) && followBottom.current) setViewportTop(element, element.scrollHeight);
      const nearBottom = element.scrollHeight - element.scrollTop - element.clientHeight < 100;
      if (!nearBottom) followBottom.current = false;
      setShowJump(!followBottom.current && current.hasContent);
    });
    observer.observe(body);
    return () => { disposed = true; observer.disconnect(); };
  }, [threadId]);

  async function loadOlder() {
    const element = viewport.current;
    if (!element || !threadId || state.loadingOlder) return;
    const top = element.getBoundingClientRect().top;
    const node = Array.from(element.querySelectorAll<HTMLElement>('[data-timeline-item]')).find(item => item.getBoundingClientRect().bottom > top);
    prependAnchor.current = { threadId, key: node?.dataset.timelineItem, offset: node ? node.getBoundingClientRect().top - top : 0, height: element.scrollHeight, top: element.scrollTop };
    followBottom.current = false;
    disclosureAnchor.current = null;
    await actions.loadOlderTurns();
  }

  return <DisclosureContext.Provider value={beginDisclosure}><section className="relative flex min-h-0 min-w-0 flex-1 flex-col" aria-label="会话内容">
    <div ref={viewport} tabIndex={0} className="min-h-0 min-w-0 flex-1 overflow-y-auto overscroll-contain px-4 [overflow-anchor:none] focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-inset focus-visible:ring-ring sm:px-8" onPointerDown={pauseFollowing} onPointerUp={finishGesture} onPointerCancel={finishGesture} onWheel={() => { pauseFollowing(); finishGesture(); }} onKeyDown={event => { if (['ArrowUp', 'PageUp', 'Home'].includes(event.key)) { pauseFollowing(); finishGesture(); } }} onScroll={() => {
      const element = viewport.current;
      if (!element) return;
      const expected = programmaticTop.current;
      programmaticTop.current = null;
      // 只忽略仍位于程序目标的事件；用户在事件送达前真正移动了位置时必须立即响应。
      // 这里保留原意图，既不把自动跟底改成上滚，也不把历史分页补偿改成跟底。
      if (expected !== null && Math.abs(element.scrollTop - expected) < 1) return;
      // 非程序滚动表示用户换了阅读位置，旧的披露锚点不能再把视口拉回。
      disclosureAnchor.current = null;
      followBottom.current = !gesture.current && element.scrollHeight - element.scrollTop - element.clientHeight < 4;
      if (!followBottom.current) initialPending.current = false;
      setShowJump(!followBottom.current && hasContent);
      confirmVisibleCompletion();
    }}>
      <div ref={content} className="remote-reading mx-auto w-full min-w-0 space-y-5 py-6 sm:py-8">
        {!state.selected && <div className="flex min-h-64 flex-col items-center justify-center gap-4 text-center">
          <div className="rounded-2xl border bg-card p-4"><SquareTerminal className="size-7 text-primary" /></div>
          <div><h2 className="text-lg font-medium tracking-tight">从一个任务开始</h2><p className="mt-2 text-sm text-muted-foreground">选择左侧会话，或新建会话交给 Codex 处理。</p></div>
        </div>}
        {state.selected && state.loadingDetail && !state.turns.length && <div role="status" aria-label="正在读取对话" className="space-y-6 py-4">
          <Skeleton className="ml-auto h-20 w-3/4 rounded-2xl" /><div className="space-y-3"><Skeleton className="h-4 w-24" /><Skeleton className="h-4 w-full" /><Skeleton className="h-4 w-5/6" /><Skeleton className="h-4 w-3/5" /></div>
        </div>}
        {state.selected && state.detailError && <div role="alert" className="rounded-xl border border-destructive/25 bg-destructive/5 p-4">
          <div className="flex gap-2.5 text-sm text-destructive"><TriangleAlert className="mt-0.5 size-4 shrink-0" /><span className="[overflow-wrap:anywhere]">{state.detailError}</span></div>
          <Button variant="outline" size="sm" className="mt-3 h-10" onClick={() => void actions.retryDetail()} disabled={state.loadingDetail}><RotateCcw className="size-3.5" />重新读取</Button>
        </div>}
        {state.selected && state.turnCursor && <div className="flex justify-center"><Button variant="ghost" size="sm" className="h-10 text-muted-foreground" disabled={state.loadingOlder || state.loadingDetail} onClick={() => void loadOlder()}>
          {state.loadingOlder ? <LoaderCircle className="size-4 animate-spin motion-reduce:animate-none" /> : <History className="size-4" />}{state.loadingOlder ? '正在读取较早记录' : '加载更早的记录'}
        </Button></div>}
        {state.selected && state.turns.map(turn => <div key={threadId + ':' + turn.id} data-turn-id={turn.id} className="min-w-0 space-y-4">
          <TurnContent turn={turn} state={state} />
          {['interrupted', 'failed'].includes(turn.status || '') && <div className={'flex items-start gap-2 text-xs ' + (turn.status === 'failed' ? 'text-destructive' : 'text-muted-foreground')}>
            {turn.status === 'failed' ? <TriangleAlert className="mt-0.5 size-3.5 shrink-0" /> : <StopCircle className="size-3.5 shrink-0" />}<span className="[overflow-wrap:anywhere]">{turn.status === 'failed' ? '本轮执行失败' + (turn.error?.message ? '：' + turn.error.message : '') : '本轮已停止'}</span>
          </div>}
        </div>)}
        {state.selected && !state.loadingDetail && !state.detailError && !hasContent && !active && <div className="flex min-h-56 flex-col items-center justify-center gap-3 text-center">
          <MessageSquare className="size-7 text-muted-foreground/70" /><div><h2 className="font-medium">会话已就绪</h2><p className="mt-2 text-sm text-muted-foreground">{threadCapabilities(state.selected).send ? '在下方描述任务，开始这段对话。' : '当前会话暂无可展示的消息。'}</p></div>
        </div>}
        {state.selected && active && <div role="status" className="flex items-center gap-2.5 py-2 text-sm text-muted-foreground">
          <LoaderCircle className="size-4 animate-spin text-primary motion-reduce:animate-none" />{blocked ? '等待你处理请求' : 'Codex 正在处理'}{blocked && <Badge variant="outline" className="font-normal">需要你</Badge>}
        </div>}
      </div>
    </div>
    {showJump && <Button variant="secondary" size="sm" className="absolute bottom-4 left-1/2 h-10 -translate-x-1/2 rounded-full border shadow-sm" onClick={() => {
      disclosureAnchor.current = null;
      const element = viewport.current; if (element) setViewportTop(element, element.scrollHeight);
      followBottom.current = true; setShowJump(false);
    }}><ArrowDown className="size-4" />回到最新</Button>}
  </section></DisclosureContext.Provider>;
}
