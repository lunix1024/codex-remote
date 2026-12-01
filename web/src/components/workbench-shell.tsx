import { useEffect, useLayoutEffect, useRef, useState, type FormEvent, type KeyboardEvent } from 'react'
import { AlertCircle, ArrowUp, ArrowUpRight, Check, Clock3, Eye, FolderClosed, Keyboard, LoaderCircle, Menu, MessageSquare, Monitor, Plus, RefreshCw, Search, Square, WifiOff, X } from 'lucide-react'
import { BrandMark } from '@/components/brand-mark'
import { Timeline } from '@/components/timeline'
import { RequestPrompt } from '@/components/request-prompt'
import { SessionSettingsControl, SessionSettingsFields } from '@/components/session-settings'
import { Badge } from '@/components/ui/badge'
import { Button } from '@/components/ui/button'
import { Dialog, DialogContent, DialogDescription, DialogFooter, DialogHeader, DialogTitle } from '@/components/ui/dialog'
import { Input } from '@/components/ui/input'
import { Label } from '@/components/ui/label'
import { ScrollArea } from '@/components/ui/scroll-area'
import { Select, SelectContent, SelectItem, SelectTrigger, SelectValue } from '@/components/ui/select'
import { Separator } from '@/components/ui/separator'
import { Sheet, SheetContent, SheetDescription, SheetHeader, SheetTitle } from '@/components/ui/sheet'
import { Skeleton } from '@/components/ui/skeleton'
import { Tabs, TabsList, TabsTrigger } from '@/components/ui/tabs'
import { Textarea } from '@/components/ui/textarea'
import { Tooltip, TooltipContent, TooltipTrigger } from '@/components/ui/tooltip'
import { actions, connected, isThreadActive, relativeTime, threadCapabilities } from '@/lib/controller'
import type { Thread, WorkbenchState } from '@/lib/types'
import { threadProject } from '@/lib/projects'
import { cn } from '@/lib/utils'
import { describeThread, hasUnread } from '@/lib/thread-activity'
import { ThreadStatusIcon } from './thread-status'
import { ThreadDetails } from './thread-details'
import { OutgoingAttachments } from './outgoing-attachments'
import { HostInfo } from './host-info'

const allProjects = '__all_projects__'
// Radix Select 不接受空字符串选项；占位值只用于界面，控制层仍以空字符串表示无项目。
const noProject = '__no_project__'

function ThreadStatus({ thread, state }: { thread: Thread; state: WorkbenchState }) {
  const indicator = describeThread(thread, state)
  return (
    <span className="inline-flex min-w-0 items-center gap-1.5 text-xs text-muted-foreground">
      {indicator.label}{!threadCapabilities(thread).send && ' · 仅查看'}
    </span>
  )
}

/** 桌面和手机复用完整导航内容，Sheet 负责手机焦点约束与 Escape 关闭。 */
function Sidebar({ state, mobile = false }: { state: WorkbenchState; mobile?: boolean }) {
  const online = connected(state)
  // status 的待处理数量覆盖整个主机，不能因当前会话没有审批而隐藏其他会话的等待。
  // 旧服务缺少该字段时才使用当前已读取的请求数；拒绝负数、NaN 和非整数。
  const pendingCount = state.status.pendingCount
  const pendingRequests = typeof pendingCount === 'number' && Number.isSafeInteger(pendingCount) && pendingCount >= 0
    ? pendingCount
    : state.requests.filter(request => request.status !== 'resolved').length

  return (
    <div className="flex h-full min-h-0 flex-col bg-sidebar/60 text-sidebar-foreground">
      <div className="flex h-[76px] shrink-0 items-center justify-between gap-2 px-5">
        <div className="flex min-w-0 items-center gap-2.5">
          <BrandMark className="size-8" />
          <span className="truncate text-[15px] font-semibold tracking-tight">Codex <span className="font-normal text-muted-foreground">Remote</span></span>
        </div>
        {mobile && <Button size="icon" variant="ghost" className="size-11 shrink-0" aria-label="关闭会话列表" onClick={() => actions.setSidebar(false)}><X className="size-5" /></Button>}
      </div>

      <div className="shrink-0 space-y-4 px-4 pb-4">
        <div className="space-y-2">
          <Label className="px-1 text-[11px] font-medium tracking-wide text-muted-foreground" htmlFor={mobile ? 'mobile-project-select' : 'project-select'}>工作空间</Label>
          <Select value={state.projectId || allProjects} onValueChange={value => actions.setProject(value === allProjects ? '' : value)}>
            <SelectTrigger id={mobile ? 'mobile-project-select' : 'project-select'} className="h-11 w-full gap-2 border-border/80 bg-background/75 text-sm shadow-none lg:h-10" aria-label="选择项目">
              <FolderClosed className="size-4 shrink-0 text-muted-foreground" aria-hidden="true" />
              <span className="min-w-0 flex-1 truncate text-left"><SelectValue placeholder="选择项目" /></span>
            </SelectTrigger>
            <SelectContent position="popper" className="max-h-[min(60svh,360px)]">
              <SelectItem value={allProjects} className="min-h-11 lg:min-h-9">全部项目</SelectItem>
              {state.projects.map(project => <SelectItem key={project.id} value={project.id} className="min-h-11 lg:min-h-9">{project.name || project.path || '未命名项目'}</SelectItem>)}
            </SelectContent>
          </Select>
        </div>
        <Button className="h-11 w-full justify-start gap-2.5 px-3 text-sm lg:h-10" onClick={() => actions.openNewDialog()} disabled={!online}>
          <Plus className="size-4" aria-hidden="true" />新建会话
        </Button>
        <div className="relative">
          <Search className="pointer-events-none absolute left-3 top-3.5 size-4 text-muted-foreground lg:top-2.5" aria-hidden="true" />
          <Input aria-label="搜索会话标题" placeholder="搜索会话" value={state.search} onChange={event => actions.setSearch(event.target.value)} className="h-11 border-border/70 bg-background/60 pl-9 pr-10 text-base shadow-none placeholder:text-muted-foreground/80 lg:h-9 lg:text-[13px]" />
          {state.search && <Button variant="ghost" size="icon" className="absolute right-0 top-0 size-11 text-muted-foreground lg:size-9" aria-label="清除搜索" onClick={() => actions.setSearch('')}><X className="size-3.5" /></Button>}
        </div>
      </div>

      <div className="flex shrink-0 items-center gap-1 px-4 pb-2">
        <Tabs value={state.archived ? 'archived' : 'current'} onValueChange={value => actions.setArchived(value === 'archived')} className="min-w-0 flex-1">
          <TabsList className="grid h-11 w-full grid-cols-2 bg-muted/70 p-1 lg:h-9">
            <TabsTrigger value="current" className="h-full text-xs">会话</TabsTrigger>
            <TabsTrigger value="archived" className="h-full text-xs">已归档</TabsTrigger>
          </TabsList>
        </Tabs>
        <Tooltip><TooltipTrigger asChild><Button variant="ghost" size="icon" className="size-11 shrink-0 text-muted-foreground lg:size-9" aria-label="刷新会话列表" disabled={state.loadingThreads} onClick={() => void actions.refresh()}><RefreshCw className={cn('size-3.5', state.loadingThreads && 'animate-spin')} /></Button></TooltipTrigger><TooltipContent side="right">刷新会话</TooltipContent></Tooltip>
      </div>

      <ScrollArea className="min-h-0 flex-1 px-2.5">
        <nav aria-label="会话列表" className="space-y-1 pb-4">
          {state.loadingThreads && !state.threads.length ? (
            <div className="space-y-2 px-1.5 py-2" aria-label="正在加载会话" role="status">
              {[0, 1, 2, 3].map(index => <div key={index} className="space-y-3 rounded-lg p-3"><Skeleton className="h-3.5 w-5/6" /><Skeleton className="h-3 w-1/2" /></div>)}
            </div>
          ) : !state.threads.length ? (
            <div className="px-6 py-10 text-center">
              <MessageSquare className="mx-auto mb-3 size-5 text-muted-foreground/60" aria-hidden="true" />
              <p className="text-sm text-muted-foreground">{state.search ? '没有匹配的会话' : state.archived ? '暂无已归档会话' : '还没有会话'}</p>
              <p className="mt-1.5 text-xs leading-5 text-muted-foreground/80">{state.search ? '试试其他关键词。' : state.archived ? '归档后的会话会显示在这里。' : '选择项目，开始你的第一项任务。'}</p>
            </div>
          ) : state.threads.map(thread => {
            // 归属取自会话信息，不能把当前筛选的项目误当成列表中每条会话的项目。
            const project = threadProject(thread, state.projects)
            return (
            <Button key={thread.id} variant="ghost" onClick={() => void actions.selectThread(thread.id)} aria-current={state.selected?.id === thread.id ? 'page' : undefined}
              className={cn('group h-auto min-h-[66px] w-full items-start justify-start gap-3 rounded-2xl border border-transparent px-3 py-3 text-left whitespace-normal transition-colors', state.selected?.id === thread.id ? 'border-primary/10 bg-secondary/80 text-foreground hover:bg-secondary' : 'text-foreground/85 hover:bg-card/70')}>
              <ThreadStatusIcon indicator={describeThread(thread, state)} className="mt-1" />
              <span className="min-w-0 flex-1 space-y-1">
                <span className="flex items-start gap-1.5"><span className="line-clamp-2 min-w-0 flex-1 text-[13px] font-medium leading-5 [overflow-wrap:anywhere]">{thread.title || thread.preview || '新会话'}</span>{hasUnread(thread.id) && <span className="mt-1.5 size-2 shrink-0 rounded-full bg-primary" role="img" aria-label="有未读完成结果" />}</span>
                <span className="flex min-w-0 items-center gap-1.5 font-normal"><ThreadStatus thread={thread} state={state} />{project && <span className="min-w-0 truncate text-[11px] text-muted-foreground" title={project.path || project.name}>· {project.name || project.path}</span>}<span className="ml-auto shrink-0 text-[10px] text-muted-foreground">{relativeTime(thread.updatedAt || thread.createdAt)}</span></span>
              </span>
            </Button>
            )
          })}
          {state.threadCursor && <Button variant="ghost" className="mt-2 min-h-11 w-full text-xs text-muted-foreground" disabled={state.loadingThreads} onClick={() => void actions.loadMoreThreads()}>{state.loadingThreads ? <LoaderCircle className="size-3.5 animate-spin" /> : null}加载更多会话</Button>}
        </nav>
      </ScrollArea>

      <div className="shrink-0 px-4 pb-4 pt-2">
        <Separator className="mb-4" />
        <HostInfo state={state} pending={pendingRequests} />
      </div>
    </div>
  )
}

function WorkspaceHeader({ state, onDetails }: { state: WorkbenchState; onDetails: () => void }) {
  const thread = state.selected
  const project = thread ? threadProject(thread, state.projects) : state.projects.find(item => item.id === state.projectId)
  const capabilities = threadCapabilities(thread)
  const active = isThreadActive(thread)
  const label = !thread ? '' : state.loadingDetail ? '正在同步' : state.detailError ? '读取失败' : describeThread(thread, state).label
  const stopDisabled = !connected(state) || state.stopping || state.loadingDetail || Boolean(state.detailError) || state.sending
    || state.operations.some(operation => operation.threadId === thread?.id)

  return (
    <header className="workspace-header glass-panel flex min-h-16 shrink-0 items-center gap-2 px-2 py-2 sm:gap-3 sm:px-4">
      <Button variant="ghost" size="icon" className="size-11 shrink-0 rounded-full text-muted-foreground lg:hidden" aria-label="打开项目与会话" onClick={() => actions.setSidebar(true)}><Menu className="size-5" /></Button>
      <span className={cn('ml-1 size-2 shrink-0 rounded-full', connected(state) ? 'bg-primary' : 'bg-muted-foreground')} aria-label={connected(state) ? '已连接主机' : '主机未连接'} role="img" />
      <button type="button" disabled={!thread} onClick={onDetails} aria-label={thread ? '查看会话详情' : '工作台'} className="min-w-0 flex-1 rounded-xl px-1 text-left disabled:cursor-default">
        <div className="mb-1 flex min-w-0 items-center gap-1.5 text-[11px] text-muted-foreground">
          <FolderClosed className="size-3 shrink-0" aria-hidden="true" />
          <span className="truncate" title={project?.path || undefined}>{project ? project.name || project.path || '未命名项目' : thread ? thread.projectId ? '归属未确认' : '无项目' : '你的工作空间'}</span>
        </div>
        <h1 className="truncate text-[15px] font-semibold leading-6 tracking-tight" title={thread?.title || undefined}>{thread?.title || (thread ? '新会话' : '工作台')}</h1>
      </button>
      {thread && <div className="hidden shrink-0 items-center gap-2 sm:flex">
        <Badge variant="outline" className={cn('hidden h-6 gap-1.5 rounded-md px-2 text-[11px] font-normal sm:inline-flex', active && capabilities.send && !state.detailError ? 'border-primary/15 bg-primary/5 text-primary' : 'text-muted-foreground')}>
          {state.loadingDetail ? <LoaderCircle className="size-3 animate-spin" /> : !capabilities.send ? <Eye className="size-3" /> : <span className={cn('size-1 rounded-full', active ? 'bg-primary' : 'bg-muted-foreground')} />}{label}
        </Badge>
        {capabilities.interrupt && thread.activeTurnId && <Button variant="outline" className="h-11 gap-2 border-destructive/20 text-xs text-destructive hover:bg-destructive/5 hover:text-destructive sm:h-9" disabled={stopDisabled} onClick={() => void actions.stopTask()}>{state.stopping ? <LoaderCircle className="size-3.5 animate-spin" /> : <Square className="size-3 fill-current" />}停止</Button>}
      </div>}
      <Button variant="ghost" size="icon" className="size-11 shrink-0 rounded-full text-muted-foreground" aria-label="刷新当前会话" disabled={state.loadingDetail} onClick={() => void actions.retryDetail()}><RefreshCw className={cn('size-4', state.loadingDetail && 'animate-spin')} /></Button>
      <Button variant="ghost" size="icon" className="size-11 shrink-0 rounded-full text-primary" aria-label="在当前项目新建会话" disabled={!connected(state)} onClick={() => actions.openNewDialog()}><Plus className="size-5" /></Button>
    </header>
  )
}

function Welcome({ state }: { state: WorkbenchState }) {
  return (
    <section id="conversation" tabIndex={-1} className="flex min-h-0 flex-1 items-center justify-center overflow-y-auto px-6 py-10 outline-none sm:px-10" aria-labelledby="welcome-title">
      <div className="w-full max-w-xl pb-8">
        <BrandMark className="mb-7 size-12" />
        <p className="mb-3 text-xs font-medium tracking-wider text-muted-foreground">你的远程工作台</p>
        <h2 id="welcome-title" className="text-3xl font-semibold tracking-tight sm:text-4xl">继续手头的事。</h2>
        <p className="mt-4 max-w-md text-sm leading-7 text-muted-foreground">选择一个会话，查看 Codex 的执行进展。<br className="hidden sm:block" />或者开始一项新任务，让工作继续向前。</p>
        <div className="mt-7 flex flex-wrap gap-3">
          <Button className="h-11 gap-2 px-4 text-sm" disabled={!connected(state)} onClick={() => actions.openNewDialog()}><Plus className="size-4" />新建会话<ArrowUpRight className="ml-3 size-4 opacity-70" /></Button>
          <Button variant="outline" className="h-11 gap-2 text-sm lg:hidden" onClick={() => actions.setSidebar(true)}><MessageSquare className="size-4" />浏览会话</Button>
        </div>
        {!state.projects.length && <p className="mt-4 text-xs leading-5 text-muted-foreground">可以直接创建无项目会话，开始你的任务。</p>}
        <div className="mt-10 flex items-center gap-2 border-t pt-5 text-xs text-muted-foreground"><Monitor className="size-3.5 shrink-0" />网页和桌面同步工作，任务在你的主机上执行。</div>
      </div>
    </section>
  )
}

/** 草稿由 controller 按标签页保存；这里只调整输入高度，不复制或提前清空任务内容。 */
function Composer({ state }: { state: WorkbenchState }) {
  const textarea = useRef<HTMLTextAreaElement>(null)
  const fileInput = useRef<HTMLInputElement>(null)
  const [focused, setFocused] = useState(false)
  // 空白且未聚焦时收为一行；草稿包含空格/换行也保持展开，失焦不会隐藏已输入的内容。
  const expanded = focused || state.draft.length > 0
  const thread = state.selected
  const capabilities = threadCapabilities(thread)
  const pending = state.operations.find(operation => operation.threadId === thread?.id)
  const active = Boolean(thread?.activeTurnId)
  const writable = connected(state) && capabilities.send && (!active || capabilities.steer) && !state.loadingDetail && !state.detailError && !state.sending && !state.stopping && !pending && !state.upload
  const attachments = state.attachments || []
  const canSend = writable && (Boolean(state.draft.trim()) || attachments.length > 0)
  const canStop = connected(state) && capabilities.interrupt && !state.stopping && !state.loadingDetail && !state.detailError && !state.sending && !pending

  useLayoutEffect(() => {
    if (!textarea.current) return
    // 在绘制前同步高度，避免聚焦时先闪过单行。覆盖 Textarea 的自适应最小高度，
    // 保证折叠态固定一行；展开后随内容增高，超过上限则在输入框内滚动。
    textarea.current.style.height = 'auto'
    textarea.current.style.height = expanded ? `${Math.min(220, Math.max(96, textarea.current.scrollHeight))}px` : '48px'
  }, [expanded, state.draft, thread?.id, capabilities.send])

  // 收起快捷键提示节省空间，但断线、读取失败、任务状态等反馈仍需明确可见。
  const statusHint = state.upload && state.upload.threadId !== thread?.id ? '其他会话正在上传附件，完成后可继续发送'
    : !connected(state) ? <span className="flex items-center gap-1.5"><WifiOff className="size-3.5 shrink-0" />连接断开，草稿已保留</span>
    : state.detailError ? '会话读取失败，请重新加载'
      : state.loadingDetail ? '正在确认会话状态…'
        : state.stopping ? '正在停止任务，草稿已保留'
          : active && !capabilities.steer ? '任务执行中，暂不支持追加指令'
            : active ? <span className="flex items-center gap-1.5"><span className="size-1.5 shrink-0 rounded-full bg-primary" />追加到当前执行轮次</span>
              : null

  function submit(event: FormEvent<HTMLFormElement>) { event.preventDefault(); if (canSend) void actions.sendMessage() }
  function keyDown(event: KeyboardEvent<HTMLTextAreaElement>) {
    if (event.key === 'Enter' && (event.ctrlKey || event.metaKey) && !event.nativeEvent.isComposing) {
      event.preventDefault(); if (canSend) void actions.sendMessage()
    }
  }
  if (!thread) return null

  return (
    <section className="safe-bottom shrink-0 px-3 pt-3 sm:px-6 lg:px-8" aria-label="发送消息">
      <div className="remote-reading mx-auto w-full">
        {!capabilities.send ? (
          <div className="flex gap-3 rounded-lg border bg-muted/35 px-4 py-3.5 text-sm leading-6">
            {state.loadingDetail ? <LoaderCircle className="mt-1 size-4 shrink-0 animate-spin text-muted-foreground" /> : <Eye className="mt-1 size-4 shrink-0 text-muted-foreground" />}
            <div className="min-w-0"><p className="font-medium">{state.loadingDetail ? '正在确认会话状态' : '当前会话仅供查看'}</p><p className="mt-0.5 break-words text-xs leading-5 text-muted-foreground">{state.loadingDetail ? '同步完成后显示可用操作。' : thread.controlReason || '请在 Codex 桌面打开此会话，或从本工作台新建会话。'}</p></div>
          </div>
        ) : (
          <form onSubmit={submit} className="composer-panel glass-panel overflow-hidden transition-shadow focus-within:border-primary/45 focus-within:ring-[3px] focus-within:ring-primary/5">
            {pending && <div className="flex flex-wrap items-center justify-between gap-x-2 border-b bg-muted/45 px-3 py-1 text-xs text-muted-foreground"><span className="flex items-center gap-1.5"><Clock3 className="size-3.5" />上次操作结果待确认，草稿已保留</span><Button type="button" variant="ghost" className="h-11 px-2 text-xs sm:h-8" onClick={() => void actions.queryOperation(pending.id)}>查询结果</Button></div>}
            <Label htmlFor="message-draft" className="sr-only">给 Codex 的消息</Label>
            <OutgoingAttachments items={attachments} disabled={state.sending || Boolean(pending)} />
            {state.upload?.threadId === thread.id && <p role="status" className="flex items-center gap-2 px-4 py-2 text-xs text-primary"><LoaderCircle className="size-3.5 animate-spin" />{state.upload.label}</p>}
            <div className={cn('flex', expanded ? 'flex-col' : 'items-center')}>
              <Textarea ref={textarea} id="message-draft" rows={expanded ? 3 : 1} value={state.draft} maxLength={50000} onFocus={() => setFocused(true)} onBlur={() => setFocused(false)} onChange={event => actions.setDraft(event.target.value)} onKeyDown={keyDown} placeholder={active ? '补充指令，继续当前任务…' : '描述你希望 Codex 完成的事…'} className={cn('max-h-[220px] min-h-0 min-w-0 resize-none rounded-none border-0 bg-transparent px-4 py-3 text-base leading-6 shadow-none [field-sizing:fixed] focus-visible:ring-0 dark:bg-transparent sm:text-sm', !expanded && 'flex-1 overflow-hidden whitespace-nowrap')} />
              <div className={cn('flex items-center', expanded ? 'min-h-14 justify-between gap-2 px-2 pb-2' : 'shrink-0 gap-1 pr-2')}>
                <input ref={fileInput} type="file" multiple aria-label="选择消息附件" className="sr-only" tabIndex={-1} onChange={event => { actions.addAttachments(Array.from(event.target.files || [])); event.target.value = ''; }} />
                <Button type="button" variant="ghost" size="icon" className="size-11 shrink-0 rounded-full text-muted-foreground" aria-label="添加图片或文件" disabled={!writable || attachments.length >= 8} onClick={() => fileInput.current?.click()}><Plus className="size-5" /></Button>
                {active && capabilities.interrupt && <Button type="button" variant="ghost" size="icon" className="size-11 shrink-0 rounded-full text-destructive sm:hidden" aria-label="停止任务" disabled={!canStop} onClick={() => void actions.stopTask()}>{state.stopping ? <LoaderCircle className="size-4 animate-spin" /> : <Square className="size-3.5 fill-current" />}</Button>}
                {expanded && <div className="min-w-0 pl-1 text-[11px] text-muted-foreground">
                  {statusHint || <span className="hidden items-center gap-1.5 sm:flex"><Keyboard className="size-3.5" />Ctrl / ⌘ + Enter 发送</span>}
                </div>}
                <Button type="submit" size="sm" className="ml-auto h-11 shrink-0 gap-2 rounded-full px-4 text-xs" disabled={!canSend}>
                  {state.sending ? <LoaderCircle className="size-3.5 animate-spin" /> : null}{state.sending ? '提交中…' : active ? '追加指令' : '发送'}{!state.sending && <ArrowUp className="size-3.5" />}
                </Button>
              </div>
            </div>
            {!expanded && statusHint && <div className="border-t px-4 py-2 text-[11px] text-muted-foreground">{statusHint}</div>}
          </form>
        )}
        <SessionSettingsControl state={state} />
      </div>
    </section>
  )
}

function NewThreadDialog({ state }: { state: WorkbenchState }) {
  const project = state.projects.find(value => value.id === state.newProjectId)
  return (
    <Dialog open={state.newDialogOpen} onOpenChange={open => { if (!open && !state.creating) actions.closeNewDialog() }}>
      <DialogContent showCloseButton={!state.creating} className="app-dialog flex max-h-[88svh] flex-col overflow-hidden max-w-[calc(100%_-_32px)] gap-6 p-6 sm:max-w-[460px] [&>[data-slot=dialog-close]]:right-2 [&>[data-slot=dialog-close]]:top-2 [&>[data-slot=dialog-close]]:flex [&>[data-slot=dialog-close]]:size-11 [&>[data-slot=dialog-close]]:items-center [&>[data-slot=dialog-close]]:justify-center" onInteractOutside={event => { if (state.creating) event.preventDefault() }} onEscapeKeyDown={event => { if (state.creating) event.preventDefault() }}>
        <DialogHeader><DialogTitle className="text-xl tracking-tight">开始一个新会话</DialogTitle><DialogDescription className="pt-1 text-sm leading-6">选择项目，或直接开始一个无项目会话。</DialogDescription></DialogHeader>
        <form onSubmit={event => { event.preventDefault(); if (!state.creating) void actions.createThread() }} className="flex min-h-0 flex-col gap-6">
          <div className="min-h-0 space-y-6 overflow-y-auto overscroll-contain pr-1">
          <div className="space-y-2.5"><Label htmlFor="new-thread-project">项目</Label><Select value={state.newProjectId || noProject} onValueChange={id => actions.setNewProject(id === noProject ? '' : id)} disabled={state.creating}><SelectTrigger id="new-thread-project" className="h-11 w-full"><SelectValue placeholder="选择一个项目" /></SelectTrigger><SelectContent position="popper"><SelectItem value={noProject} className="min-h-11">无项目</SelectItem>{state.projects.map(value => <SelectItem key={value.id} value={value.id} className="min-h-11">{value.name || value.path || '未命名项目'}</SelectItem>)}</SelectContent></Select>
            {!state.newProjectId && <p className="text-xs leading-5 text-muted-foreground">不关联项目，直接开始对话。</p>}
            {project?.path && <div className="flex gap-2 rounded-md bg-muted/60 p-3 text-xs leading-5 text-muted-foreground"><FolderClosed className="mt-0.5 size-3.5 shrink-0" /><span className="min-w-0 break-all font-mono text-[11px]">{project.path}</span></div>}
          </div>
          {state.newError && <p role="alert" className="flex gap-2 text-sm leading-5 text-destructive"><AlertCircle className="mt-0.5 size-4 shrink-0" /><span>{state.newError}</span></p>}
          <SessionSettingsFields options={state.sessionOptions} value={state.newSettings} onChange={actions.setNewSettings} disabled={state.creating || state.loadingOptions} />
          </div>
          <DialogFooter className="gap-2"><Button type="button" variant="outline" className="h-11 text-sm sm:h-10" disabled={state.creating} onClick={() => actions.closeNewDialog()}>取消</Button><Button type="submit" className="h-11 gap-2 text-sm sm:h-10" disabled={state.creating || state.loadingOptions || !connected(state)}>{state.creating ? <LoaderCircle className="size-4 animate-spin" /> : <Plus className="size-4" />}{state.creating ? '正在创建…' : '创建会话'}</Button></DialogFooter>
        </form>
      </DialogContent>
    </Dialog>
  )
}

/** 业务操作仅调用 actions；解除等待是原有操作确认流程，不会自动重发任务。 */
export function WorkbenchShell({ state }: { state: WorkbenchState }) {
  const [releaseTarget, setReleaseTarget] = useState<string | null>(null)
  const [detailsId, setDetailsId] = useState<string | null>(null)
  const requestsVisible = state.requests.some(request => request.threadId === state.selected?.id && request.status !== 'resolved')

  useEffect(() => {
    // 手机侧栏是模态层。窗口放大后立即关闭，避免桌面导航已出现却仍被遮罩困住焦点。
    const desktop = window.matchMedia('(min-width: 1024px)')
    const closeOnDesktop = () => { if (desktop.matches) actions.setSidebar(false) }
    closeOnDesktop()
    desktop.addEventListener('change', closeOnDesktop)
    return () => desktop.removeEventListener('change', closeOnDesktop)
  }, [])

  return (
    <div className="remote-backdrop flex h-svh min-h-0 w-full overflow-hidden text-foreground">
      <a href="#conversation" className="sr-only z-50 rounded-md bg-background px-4 py-3 text-sm shadow focus:not-sr-only focus:absolute focus:left-4 focus:top-4">跳到对话内容</a>
      <aside className="hidden h-full w-[300px] shrink-0 border-r border-border/80 lg:block" aria-label="项目与会话"><Sidebar state={state} /></aside>
      <Sheet open={state.sidebarOpen} onOpenChange={open => actions.setSidebar(open)}>
        <SheetContent side="left" showCloseButton={false} className="w-[min(340px,calc(100vw_-_32px))] max-w-none gap-0 border-r p-0 sm:max-w-none">
          <SheetHeader className="sr-only"><SheetTitle>项目与会话</SheetTitle><SheetDescription>切换项目、选择会话或开始新任务。</SheetDescription></SheetHeader>
          <Sidebar state={state} mobile />
        </SheetContent>
      </Sheet>

      <main className="flex min-h-0 min-w-0 flex-1 flex-col">
        <WorkspaceHeader state={state} onDetails={() => setDetailsId(state.selected?.id || null)} />
        {state.notice && <div className="shrink-0 px-4 pt-3 sm:px-6 lg:px-8"><div role={state.notice.kind === 'error' ? 'alert' : 'status'} className={cn('mx-auto flex max-w-3xl items-start gap-2.5 rounded-lg border px-3 py-2.5 text-xs leading-5', state.notice.kind === 'error' ? 'border-destructive/20 bg-destructive/5 text-destructive' : 'border-border bg-muted/50 text-muted-foreground')}>
          {state.notice.kind === 'error' ? <AlertCircle className="mt-0.5 size-4 shrink-0" /> : <Clock3 className="mt-0.5 size-4 shrink-0" />}
          <div className="min-w-0 flex-1"><p className="break-words">{state.notice.message}</p>{state.notice.operationId && <div className="mt-1 flex flex-wrap gap-x-2"><Button variant="ghost" className="h-11 px-1 text-xs sm:h-7" onClick={() => void actions.queryOperation(state.notice?.operationId)}>查询结果</Button>{state.notice.canRelease && <Button variant="ghost" className="h-11 gap-1.5 px-1 text-xs sm:h-7" onClick={() => setReleaseTarget(state.notice?.operationId || null)}><Check className="size-3.5" />已核对历史</Button>}</div>}</div>
          <Button variant="ghost" size="icon" className="-my-1.5 -mr-1.5 size-11 shrink-0 text-current sm:-my-1 sm:size-7" aria-label="关闭提示" onClick={() => actions.dismissNotice()}><X className="size-3.5" /></Button>
        </div></div>}

        {state.selected ? <div id="conversation" tabIndex={-1} className="flex min-h-0 min-w-0 flex-1 flex-col outline-none"><Timeline state={state} /></div> : <Welcome state={state} />}
        {requestsVisible && <RequestPrompt key={state.selected?.id} state={state} />}
        <Composer state={state} />
      </main>

      <NewThreadDialog state={state} />
      <ThreadDetails state={state} id={detailsId} onClose={() => setDetailsId(null)} />
      <Dialog open={Boolean(releaseTarget)} onOpenChange={open => { if (!open) setReleaseTarget(null) }}><DialogContent showCloseButton={false} className="max-w-[calc(100%_-_32px)] rounded-xl sm:max-w-md"><DialogHeader><DialogTitle>已核对上次操作结果？</DialogTitle><DialogDescription className="pt-2 leading-6">请先查看会话历史，确认上次操作是否已经执行。解除等待只恢复页面操作，不会自动重新发送任务。</DialogDescription></DialogHeader><DialogFooter className="mt-2 gap-2"><Button variant="outline" className="h-11" onClick={() => setReleaseTarget(null)}>返回核对</Button><Button className="h-11" onClick={() => { if (releaseTarget) void actions.releaseOperation(releaseTarget); setReleaseTarget(null) }}>已核对，解除等待</Button></DialogFooter></DialogContent></Dialog>
    </div>
  )
}
