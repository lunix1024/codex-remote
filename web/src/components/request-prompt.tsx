import { useState } from 'react';
import { ChevronRight, ShieldCheck } from 'lucide-react';
import { Button } from '@/components/ui/button';
import { Dialog, DialogContent, DialogDescription, DialogHeader, DialogTitle } from '@/components/ui/dialog';
import { Requests } from './requests';
import type { WorkbenchState } from '@/lib/types';

/** 与 App 一致，聊天区只放紧凑提示，点击后再展示完整表单。
 * 打开状态绑定会话，桌面已处理后即时撤掉表单；关闭仅收起，不提交任何决定。 */
export function RequestPrompt({ state }: { state: WorkbenchState }) {
  const [opened, setOpened] = useState<string | null>(null);
  const pending = state.requests.filter(item => item.threadId === state.selected?.id && item.status !== 'resolved');
  if (!pending.length) return null;
  const questions = pending.every(item => item.method === 'item/tool/requestUserInput');
  return <section className="shrink-0 px-3 pt-2 sm:px-6" aria-label="待处理请求">
    <Button variant="outline" className="remote-reading glass-panel mx-auto flex h-auto min-h-12 w-full justify-start gap-3 rounded-2xl px-4 py-3 text-sm" onClick={() => setOpened(state.selected!.id)}>
      <ShieldCheck className="size-4 shrink-0 text-primary" /><span className="min-w-0 flex-1 text-left">{questions ? 'Codex 需要你的回答' : '有请求需要你处理'}<span className="ml-2 text-xs text-muted-foreground">{pending.length} 项</span></span><ChevronRight className="size-4 shrink-0 text-muted-foreground" />
    </Button>
    <Dialog open={opened === state.selected?.id} onOpenChange={open => { if (!open) setOpened(null); }}><DialogContent className="app-dialog flex max-h-[88svh] flex-col sm:max-w-xl">
      <DialogHeader className="shrink-0"><DialogTitle>待处理请求</DialogTitle><DialogDescription>核对具体内容后处理，关闭面板可稍后继续。</DialogDescription></DialogHeader>
      <div className="min-h-0 overflow-y-auto overscroll-contain"><Requests state={state} /></div>
    </DialogContent></Dialog>
  </section>;
}
