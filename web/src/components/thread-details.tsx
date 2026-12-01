import { useState } from 'react';
import { Check, Copy } from 'lucide-react';
import { Button } from '@/components/ui/button';
import { Dialog, DialogContent, DialogDescription, DialogHeader, DialogTitle } from '@/components/ui/dialog';
import { ThreadStatusIcon } from './thread-status';
import { describeThread } from '@/lib/thread-activity';
import { threadProject } from '@/lib/projects';
import { threadCapabilities } from '@/lib/controller';
import { copyText } from '@/lib/clipboard';
import type { WorkbenchState } from '@/lib/types';

/** 日期兼容 Unix 秒、毫秒、数字字符串与 ISO 格式；异常值不显示为 1970 年。 */
export function threadDetailsTime(value: unknown): string {
  if (value === null || value === undefined || value === '') return '暂无记录';
  const numeric = typeof value === 'number' || typeof value === 'string' && /^\d+(\.\d+)?$/.test(value) ? Number(value) : null;
  if (numeric !== null && (!Number.isFinite(numeric) || numeric <= 0)) return '暂无记录';
  const date = new Date(numeric === null ? String(value) : numeric < 1e11 ? numeric * 1000 : numeric);
  return Number.isNaN(date.getTime()) ? '暂无记录' : date.toLocaleString('zh-CN', { year: 'numeric', month: '2-digit', day: '2-digit', hour: '2-digit', minute: '2-digit', hour12: false });
}
function DetailField({ label, value, copy = false }: { label: string; value: string; copy?: boolean }) {
  const [result, setResult] = useState('');
  return <div className="flex items-start gap-3 py-3"><div className="min-w-0 flex-1"><dt className="mb-1.5 text-xs text-muted-foreground">{label}</dt><dd className="select-text text-sm leading-6 [overflow-wrap:anywhere]">{value}</dd>{result && <p role="status" className="mt-1 text-xs text-muted-foreground">{result}</p>}</div>
    {copy && <Button variant="ghost" size="icon" className="size-11 shrink-0" aria-label={`复制${label}`} onClick={async () => { try { await copyText(value); setResult('已复制'); } catch { setResult('复制失败，请手动选择文字复制。'); } }}>{result === '已复制' ? <Check className="size-4" /> : <Copy className="size-4" />}</Button>}</div>;
}

/** 面板绑定打开时的会话；切换会话后直接撤掉，防止旧名称或路径误用于新会话。 */
export function ThreadDetails({ state, id, onClose }: { state: WorkbenchState; id: string | null; onClose: () => void }) {
  const thread = state.selected;
  const project = thread && threadProject(thread, state.projects);
  const indicator = thread && describeThread(thread, state);
  return <Dialog open={Boolean(id && thread?.id === id)} onOpenChange={open => { if (!open) onClose(); }}><DialogContent className="app-dialog flex max-h-[88svh] flex-col gap-0 sm:max-w-lg">
    <DialogHeader className="shrink-0 pb-4"><DialogTitle>会话详情</DialogTitle><DialogDescription>查看当前会话的信息与控制状态。</DialogDescription></DialogHeader>
    {thread && <dl className="min-h-0 overflow-y-auto overscroll-contain pr-1">
      <DetailField label="会话名称" value={thread.title || '未命名会话'} copy={Boolean(thread.title)} />
      <DetailField label="所属项目" value={project ? project.name || project.path || '未命名项目' : thread.projectId ? '归属未确认' : '无项目'} />
      <DetailField label="工作目录" value={thread.cwd || '暂无记录'} copy={Boolean(thread.cwd)} />
      {indicator && <div className="py-3"><dt className="mb-2 text-xs text-muted-foreground">当前状态</dt><dd className="flex items-center gap-2 text-sm"><ThreadStatusIcon indicator={indicator} />{indicator.label}</dd></div>}
      {!threadCapabilities(thread).send && <DetailField label="只读说明" value={thread.controlReason || '当前会话仅供查看，暂不支持发送消息。'} />}
      <DetailField label="创建时间" value={threadDetailsTime(thread.createdAt)} /><DetailField label="最近更新" value={threadDetailsTime(thread.updatedAt)} />
      <details className="border-t py-3"><summary className="cursor-pointer py-2 text-sm text-muted-foreground">更多信息</summary><DetailField label="会话 ID" value={thread.id} copy />{(project?.id || thread.projectId) && <DetailField label="项目 ID" value={thread.projectId || project?.id} copy />}</details>
    </dl>}
    <div className="flex shrink-0 justify-end border-t pt-4"><Button variant="outline" className="h-11" onClick={onClose}>关闭</Button></div>
  </DialogContent></Dialog>;
}
