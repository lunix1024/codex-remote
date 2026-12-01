import { useState } from 'react'
import { SlidersHorizontal, LoaderCircle } from 'lucide-react'
import { Button } from '@/components/ui/button'
import { Dialog, DialogContent, DialogDescription, DialogFooter, DialogHeader, DialogTitle } from '@/components/ui/dialog'
import { Label } from '@/components/ui/label'
import { Select, SelectContent, SelectItem, SelectTrigger, SelectValue } from '@/components/ui/select'
import { actions, connected, isThreadActive, threadCapabilities } from '@/lib/controller'
import type { RecordData, WorkbenchState } from '@/lib/types'

const fallback = '__default__'
export const effortLabel = (value: string) => ({ none: '无', minimal: '最少', low: '低', medium: '中', high: '高', xhigh: '很高', max: '最高', ultra: 'Ultra' } as Record<string, string>)[value] || value
export const reviewerLabel = (value: string) => ({ user: '请求批准', auto_review: '帮我批准', guardian_subagent: '帮我批准' } as Record<string, string>)[value] || '主机设置'

/** 新建与已有会话共用字段，模型和强度使用主机返回的目录。 */
export function SessionSettingsFields({ options, value, onChange, disabled = false }: { options: RecordData; value: RecordData; onChange: (value: RecordData) => void; disabled?: boolean }) {
  const models: RecordData[] = options.models || []
  const model = models.find(item => item.id === value.model)
  const efforts = [...new Set<string>((model?.efforts || []).map((item: RecordData) => item.reasoningEffort))]
  if (value.effort && !efforts.includes(value.effort)) efforts.push(value.effort)
  const changeModel = (id: string) => {
    const next = { ...value }; delete next.effort
    if (id === fallback) delete next.model
    else { next.model = id; const selected = models.find(item => item.id === id); if (selected?.defaultEffort) next.effort = selected.defaultEffort }
    onChange(next)
  }
  return <div className="space-y-4">
    <div className="space-y-2"><Label htmlFor="session-model">模型</Label><Select value={value.model || fallback} onValueChange={changeModel} disabled={disabled}>
      <SelectTrigger id="session-model" className="h-11 w-full"><SelectValue /></SelectTrigger><SelectContent position="popper">
        {!value.model && <SelectItem value={fallback}>主机默认</SelectItem>}
        {value.model && !model && <SelectItem value={value.model}>{value.model}</SelectItem>}
        {models.map(item => <SelectItem key={item.id} value={item.id} className="min-h-11">{item.name || item.id}</SelectItem>)}
      </SelectContent></Select></div>
    <div className="space-y-2"><Label htmlFor="session-effort">思考强度</Label><Select value={value.effort || fallback} disabled={disabled || !efforts.length} onValueChange={effort => { if (effort !== fallback) onChange({ ...value, effort }) }}>
      <SelectTrigger id="session-effort" className="h-11 w-full"><SelectValue /></SelectTrigger><SelectContent position="popper">
        {!value.effort && <SelectItem value={fallback}>模型默认</SelectItem>}
        {efforts.map(effort => <SelectItem key={effort} value={effort} className="min-h-11">{effortLabel(effort)}</SelectItem>)}
      </SelectContent></Select></div>
    <div className="space-y-2"><Label htmlFor="session-reviewer">审核权限</Label><Select value={value.approvalsReviewer === 'guardian_subagent' ? 'auto_review' : value.approvalsReviewer || fallback} onValueChange={approvalsReviewer => onChange({ ...value, approvalsReviewer })} disabled={disabled}>
      <SelectTrigger id="session-reviewer" className="h-11 w-full"><SelectValue /></SelectTrigger><SelectContent position="popper">
        {!value.approvalsReviewer && <SelectItem value={fallback} disabled>请选择审核模式</SelectItem>}
        <SelectItem value="auto_review" className="min-h-11">帮我批准</SelectItem><SelectItem value="user" className="min-h-11">请求批准</SelectItem>
      </SelectContent></Select><p className="text-xs leading-5 text-muted-foreground">“帮我批准”由自动审核判断是否执行，需要时仍会请求你确认。</p></div>
  </div>
}

/** 弹窗草稿与实际设置分离；保存成功才关闭，跨会话的旧弹窗不能写入新会话。 */
export function SessionSettingsControl({ state }: { state: WorkbenchState }) {
  const [editing, setEditing] = useState<{ id: string; draft: RecordData } | null>(null)
  const [saving, setSaving] = useState(false)
  const thread = state.selected
  if (!thread || !threadCapabilities(thread).send) return null
  const actual = thread.settings || {}
  const open = () => {
    const draft: RecordData = {}
    for (const key of ['model', 'effort', 'approvalsReviewer']) if (typeof actual[key] === 'string') draft[key] = actual[key]
    setEditing({ id: thread.id, draft }); void actions.loadSessionOptions()
  }
  return <>
    <Button type="button" variant="ghost" className="mx-auto flex h-11 max-w-full justify-center gap-2 px-2 text-xs text-muted-foreground" disabled={!connected(state) || state.loadingDetail || state.sending} onClick={open}>
      <SlidersHorizontal className="size-3.5 shrink-0" /><span className="truncate">{actual.model || '模型设置'} · {actual.effort ? effortLabel(actual.effort) : '默认强度'} · {reviewerLabel(actual.approvalsReviewer)}</span>
    </Button>
    <Dialog open={editing?.id === thread.id} onOpenChange={open => { if (!open && !saving) setEditing(null) }}><DialogContent showCloseButton={!saving} className="app-dialog flex max-h-[88svh] max-w-[calc(100%_-_32px)] flex-col overflow-hidden sm:max-w-md [&>[data-slot=dialog-close]]:right-2 [&>[data-slot=dialog-close]]:top-2 [&>[data-slot=dialog-close]]:flex [&>[data-slot=dialog-close]]:size-11 [&>[data-slot=dialog-close]]:items-center [&>[data-slot=dialog-close]]:justify-center" onInteractOutside={event => { if (saving) event.preventDefault() }} onEscapeKeyDown={event => { if (saving) event.preventDefault() }}>
      <DialogHeader><DialogTitle>会话设置</DialogTitle><DialogDescription>{isThreadActive(thread) ? '任务正在执行，修改从下一轮生效。当前步骤和已弹出的审批保持原设置。' : '保存后用于本会话后续发送的任务。'}</DialogDescription></DialogHeader>
      <div className="min-h-0 overflow-y-auto overscroll-contain pr-1">{editing && <SessionSettingsFields options={state.sessionOptions} value={editing.draft} disabled={saving || state.loadingOptions} onChange={draft => setEditing({ ...editing, draft })} />}</div>
      <DialogFooter><Button variant="outline" className="h-11" disabled={saving} onClick={() => setEditing(null)}>取消</Button><Button className="h-11" disabled={saving || state.loadingOptions || !connected(state)} onClick={async () => {
        if (!editing) return; setSaving(true)
        try { if (await actions.updateSessionSettings(editing.id, editing.draft)) setEditing(null) } finally { setSaving(false) }
      }}>{saving && <LoaderCircle className="size-4 animate-spin" />}{saving ? '保存中…' : '保存设置'}</Button></DialogFooter>
    </DialogContent></Dialog>
  </>
}
