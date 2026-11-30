import { useId, useRef, useState, type FormEvent } from 'react';
import { Check, ChevronDown, CircleHelp, FilePenLine, LoaderCircle, ShieldCheck, SquareTerminal, TriangleAlert, X } from 'lucide-react';
import { Badge } from '@/components/ui/badge';
import { Button } from '@/components/ui/button';
import { Card, CardContent, CardHeader, CardTitle } from '@/components/ui/card';
import { Checkbox } from '@/components/ui/checkbox';
import { Collapsible, CollapsibleContent, CollapsibleTrigger } from '@/components/ui/collapsible';
import { Input } from '@/components/ui/input';
import { Label } from '@/components/ui/label';
import { RadioGroup, RadioGroupItem } from '@/components/ui/radio-group';
import { Textarea } from '@/components/ui/textarea';
import { actions, requestBlocked, threadCapabilities } from '@/lib/controller';
import type { RecordData, RequestItem, WorkbenchState } from '@/lib/types';

function readable(value: unknown): string {
  if (typeof value === 'string') return value;
  if (value === undefined || value === null) return '';
  try { return JSON.stringify(value, null, 2); } catch { return String(value); }
}

type Question = RecordData & { id: string; question?: string; header?: string; isMultiple?: boolean; isOther?: boolean; isSecret?: boolean; options?: { label: string; description?: string }[] };
type AnswerDraft = { selected: string[]; text: string; other: boolean };
const emptyDraft: AnswerDraft = { selected: [], text: '', other: false };

function questionOptions(question: Question) {
  return Array.isArray(question.options) ? question.options.filter(option => typeof option?.label === 'string') : [];
}

/** 自由回答与预设选项互斥，与原入口的“填写文本优先”保持一致。
 * 密文只保存在组件内存，保留用户输入的首尾空格；判断必填时仍拒绝纯空白答案。 */
function answerValues(question: Question, draft: AnswerDraft): string[] {
  const options = questionOptions(question);
  if (!options.length || (question.isOther && draft.other)) {
    if (!draft.text.trim()) return [];
    return [question.isSecret ? draft.text : draft.text.trim()];
  }
  const allowed = new Set(options.map(option => option.label));
  const selected = [...new Set(draft.selected)].filter(value => allowed.has(value));
  return question.isMultiple ? selected : selected.slice(0, 1);
}

function Questions({ request, disabled, busy, submit }: { request: RequestItem; disabled: boolean; busy: boolean; submit: (response: RecordData) => Promise<void> }) {
  const formId = useId();
  const questions: Question[] = Array.isArray(request.params?.questions) ? request.params.questions : [];
  const [drafts, setDrafts] = useState<Record<string, AnswerDraft>>({});
  const [attempted, setAttempted] = useState(false);
  // 字段只按请求和问题的稳定身份维护；状态事件与模型流式输出不会重置草稿。
  // 同一请求若收到更严格的新选项，提交前再按最新选项过滤，禁止发送已撤回的答案。
  const validQuestions = questions.length > 0 && questions.every(question => typeof question?.id === 'string' && question.id.length > 0) && new Set(questions.map(question => question.id)).size === questions.length;
  if (!validQuestions) return <p className="text-sm leading-6 text-muted-foreground">问题格式暂不支持，请在 Codex 桌面中回答。处理结果会自动同步。</p>;

  function change(key: string, update: Partial<AnswerDraft>) {
    setDrafts(current => ({ ...current, [key]: { ...(current[key] || emptyDraft), ...update } }));
  }
  async function onSubmit(event: FormEvent) {
    event.preventDefault();
    if (disabled) return;
    setAttempted(true);
    const answers: Record<string, { answers: string[] }> = {};
    for (const [index, question] of questions.entries()) {
      const values = answerValues(question, drafts[question.id + ':' + index] || emptyDraft);
      if (!values.length) return;
      answers[question.id] = { answers: values };
    }
    // 不预先清空表单；只有上游确认请求已解决并移除卡片时，答案才随组件卸载。
    await submit({ answers });
  }

  const incomplete = attempted && questions.some((question, index) => !answerValues(question, drafts[question.id + ':' + index] || emptyDraft).length);
  return <form onSubmit={event => void onSubmit(event)} className="space-y-5">
    {questions.map((question, index) => {
      const key = question.id + ':' + index;
      const draft = drafts[key] || emptyDraft;
      const options = questionOptions(question);
      const groupId = formId + '-' + index;
      const invalid = attempted && !answerValues(question, draft).length;
      const textVisible = !options.length || (question.isOther && draft.other);
      const answerInputId = groupId + '-text';
      const selectedIndex = options.findIndex(option => draft.selected.includes(option.label));
      const optionContent = (option: { label: string; description?: string }) => <span className="min-w-0 space-y-1 [overflow-wrap:anywhere]"><span className="block text-sm font-medium leading-5">{option.label}</span>{option.description && <span className="block text-xs font-normal leading-5 text-muted-foreground">{option.description}</span>}</span>;
      return <fieldset key={key} disabled={disabled} className="min-w-0 space-y-3">
        <legend id={groupId + '-legend'} className="mb-3 text-sm font-medium leading-6 [overflow-wrap:anywhere]">{question.question || question.header || '问题 ' + (index + 1)}{question.isMultiple && options.length > 0 && <span className="ml-2 text-xs font-normal text-muted-foreground">可多选</span>}</legend>
        {options.length > 0 && !question.isMultiple && <RadioGroup aria-labelledby={groupId + '-legend'} value={draft.other ? 'other' : selectedIndex >= 0 ? String(selectedIndex) : ''} disabled={disabled} onValueChange={value => {
          if (value === 'other') change(key, { other: true, selected: [] });
          else if (options[Number(value)]) change(key, { selected: [options[Number(value)].label], other: false });
        }} className="gap-2">
          {options.map((option, optionIndex) => <Label key={optionIndex} htmlFor={groupId + '-option-' + optionIndex} className={'flex min-h-11 cursor-pointer items-start gap-3 rounded-lg border px-3 py-3 transition-colors ' + (draft.selected.includes(option.label) && !draft.other ? 'border-primary/50 bg-primary/5' : 'hover:bg-muted/50') + (disabled ? ' cursor-default opacity-60' : '')}>
            <RadioGroupItem id={groupId + '-option-' + optionIndex} value={String(optionIndex)} disabled={disabled} className="mt-0.5 shrink-0" />{optionContent(option)}
          </Label>)}
          {question.isOther && <Label htmlFor={groupId + '-other'} className={'flex min-h-11 cursor-pointer items-center gap-3 rounded-lg border px-3 py-3 text-sm ' + (draft.other ? 'border-primary/50 bg-primary/5' : 'hover:bg-muted/50') + (disabled ? ' cursor-default opacity-60' : '')}>
            <RadioGroupItem id={groupId + '-other'} value="other" disabled={disabled} /><span>其他回答</span>
          </Label>}
        </RadioGroup>}
        {options.length > 0 && question.isMultiple && <div role="group" aria-labelledby={groupId + '-legend'} className="space-y-2">
          {options.map((option, optionIndex) => <Label key={optionIndex} htmlFor={groupId + '-option-' + optionIndex} className={'flex min-h-11 cursor-pointer items-start gap-3 rounded-lg border px-3 py-3 transition-colors ' + (draft.selected.includes(option.label) && !draft.other ? 'border-primary/50 bg-primary/5' : 'hover:bg-muted/50') + (disabled ? ' cursor-default opacity-60' : '')}>
            <Checkbox id={groupId + '-option-' + optionIndex} disabled={disabled} checked={!draft.other && draft.selected.includes(option.label)} className="mt-0.5 shrink-0" onCheckedChange={checked => change(key, { other: false, selected: checked === true ? [...new Set([...draft.selected, option.label])] : draft.selected.filter(value => value !== option.label) })} />{optionContent(option)}
          </Label>)}
          {question.isOther && <Label htmlFor={groupId + '-other'} className={'flex min-h-11 cursor-pointer items-center gap-3 rounded-lg border px-3 py-3 text-sm ' + (draft.other ? 'border-primary/50 bg-primary/5' : 'hover:bg-muted/50') + (disabled ? ' cursor-default opacity-60' : '')}>
            <Checkbox id={groupId + '-other'} checked={draft.other} disabled={disabled} onCheckedChange={checked => change(key, { other: checked === true, selected: [] })} /><span>其他回答</span>
          </Label>}
        </div>}
        {textVisible && <div className="space-y-2">
          <Label htmlFor={answerInputId} className="text-xs text-muted-foreground">{options.length ? '填写你的回答' : question.isSecret ? '私密回答' : '你的回答'}</Label>
          {question.isSecret ? <Input id={answerInputId} type="password" autoComplete="off" spellCheck={false} value={draft.text} disabled={disabled} aria-invalid={invalid} aria-describedby={invalid ? groupId + '-error' : undefined} onChange={event => change(key, { text: event.target.value })} className="h-11" /> : <Textarea id={answerInputId} rows={2} autoComplete="off" value={draft.text} disabled={disabled} aria-invalid={invalid} aria-describedby={invalid ? groupId + '-error' : undefined} onChange={event => change(key, { text: event.target.value })} placeholder="写下你的回答…" className="min-h-20 resize-y" />}
        </div>}
        {invalid && <p id={groupId + '-error'} className="text-xs text-destructive">请回答这个问题。</p>}
      </fieldset>;
    })}
    {incomplete && <p role="alert" className="text-sm text-destructive">请回答每个问题后再提交。</p>}
    <Button type="submit" disabled={disabled} className="min-h-11 gap-2">{busy ? <LoaderCircle className="size-4 animate-spin motion-reduce:animate-none" /> : <Check className="size-4" />}提交回答</Button>
  </form>;
}

function RequestDetails({ request, permissions }: { request: RequestItem; permissions: boolean }) {
  const [open, setOpen] = useState(false);
  const params = request.params || {};
  const lines: string[] = [];
  if (params.cwd) lines.push('工作目录：' + readable(params.cwd));
  if (params.command) lines.push('命令：' + (Array.isArray(params.command) ? params.command.join(' ') : readable(params.command)));
  if (params.permissions) lines.push(readable(params.permissions));
  if (params.changes) lines.push(readable(params.changes));
  if (params.grantRoot) lines.push('申请目录：' + readable(params.grantRoot));
  return <Collapsible open={open} onOpenChange={setOpen} className="min-w-0 rounded-lg border bg-background/60">
    <CollapsibleTrigger className="flex min-h-11 w-full items-center justify-between gap-2 rounded-lg px-3 py-2 text-left text-xs text-muted-foreground hover:text-foreground focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-ring">
      {permissions ? '查看请求的权限范围' : '查看操作详情'}<ChevronDown className={'size-4 shrink-0 transition-transform ' + (open ? 'rotate-180' : '')} />
    </CollapsibleTrigger>
    <CollapsibleContent><pre className="max-h-64 max-w-full overflow-auto whitespace-pre-wrap border-t p-3 font-mono text-xs leading-6 [overflow-wrap:anywhere]">{lines.length ? lines.join('\n\n') : '上游未提供更多操作详情，请结合当前对话核对。'}</pre></CollapsibleContent>
  </Collapsible>;
}

function RequestCard({ request, state }: { request: RequestItem; state: WorkbenchState }) {
  const params = request.params || {};
  const questions = request.method === 'item/tool/requestUserInput';
  const command = request.method === 'item/commandExecution/requestApproval';
  const file = request.method === 'item/fileChange/requestApproval';
  const permissions = request.method === 'item/permissions/requestApproval';
  const supported = questions || command || file || permissions;
  const capable = threadCapabilities(state.selected).approvals;
  const [submitting, setSubmitting] = useState(false);
  const submittingRef = useRef(false);
  const [error, setError] = useState('');
  const busy = submitting || ['submitting', 'responding'].includes(request.status || '');
  const uncertain = request.status === 'unknown';
  const disabled = requestBlocked(state, request) || busy || uncertain;
  const title = questions ? params.isBlocking === false ? 'Codex 有一个补充问题' : '需要你的回答' : permissions ? '需要本轮权限' : command ? '确认执行命令' : file ? '确认文件修改' : '请在桌面处理请求';
  // 只从协议允许的值中提供单次决定。会话级授权、规则修改、未知决定都不映射成按钮。
  const allowed = Array.isArray(params.availableDecisions) ? params.availableDecisions : ['accept', 'decline', 'cancel'];
  const decisions = [
    { value: 'accept', label: '本次允许' },
    { value: 'decline', label: '拒绝' },
    { value: 'cancel', label: '取消' },
  ].filter(decision => allowed.includes(decision.value));
  async function submit(response: RecordData) {
    if (disabled || submittingRef.current) return;
    submittingRef.current = true; setSubmitting(true); setError('');
    try { await actions.respondToRequest(request, response); }
    catch (failure) { setError(failure instanceof Error ? failure.message : '暂时无法提交，请稍后重试。'); }
    finally { submittingRef.current = false; setSubmitting(false); }
  }

  return <Card className="min-w-0 gap-4 border-primary/20 bg-card py-4 shadow-none">
    <CardHeader className="gap-2 px-4 sm:px-5">
      <div className="flex items-start justify-between gap-3">
        <CardTitle className="flex min-w-0 items-center gap-2.5 text-sm font-semibold leading-6">
          {questions ? <CircleHelp className="size-4 shrink-0 text-primary" /> : permissions ? <ShieldCheck className="size-4 shrink-0 text-primary" /> : command ? <SquareTerminal className="size-4 shrink-0 text-primary" /> : file ? <FilePenLine className="size-4 shrink-0 text-primary" /> : <TriangleAlert className="size-4 shrink-0 text-muted-foreground" />}{title}
        </CardTitle>
        <Badge variant="outline" className="shrink-0 text-[10px] font-normal">{busy ? '提交中' : uncertain ? '待确认' : questions && params.isBlocking === false ? '可稍后回答' : '等待处理'}</Badge>
      </div>
      {(params.reason || params.message) && <p className="text-sm leading-6 text-muted-foreground [overflow-wrap:anywhere]">{readable(params.reason || params.message)}</p>}
      {questions && params.isBlocking === false && <p className="text-xs leading-5 text-muted-foreground">任务会继续进行，你可以随时补充回答。</p>}
    </CardHeader>
    <CardContent className="min-w-0 space-y-4 px-4 sm:px-5">
      {!capable && <p className="rounded-lg bg-muted/60 px-3 py-2 text-xs leading-5 text-muted-foreground">当前会话不支持在网页处理请求，请在 Codex 桌面处理。</p>}
      {questions ? <Questions request={request} disabled={disabled} busy={busy} submit={submit} /> : <>
        <RequestDetails request={request} permissions={permissions} />
        {(command || file) && decisions.length > 0 && <div className="flex flex-wrap gap-2">
          {decisions.map(decision => <Button key={decision.value} variant={decision.value === 'accept' ? 'default' : 'outline'} className="min-h-11" disabled={disabled} onClick={() => void submit({ decision: decision.value })}>
            {decision.value === 'accept' ? <Check className="size-4" /> : decision.value === 'decline' ? <X className="size-4" /> : null}{decision.label}
          </Button>)}
        </div>}
        {permissions && <div className="flex flex-wrap gap-2">
          <Button className="min-h-11" disabled={disabled} onClick={() => void submit({ permissions: params.permissions || {}, scope: 'turn' })}><ShieldCheck className="size-4" />允许本轮权限</Button>
          <Button variant="outline" className="min-h-11" disabled={disabled} onClick={() => void submit({ permissions: {}, scope: 'turn' })}>拒绝权限</Button>
        </div>}
        {(!supported || ((command || file) && !decisions.length)) && <p className="text-sm leading-6 text-muted-foreground">此请求需要在 Codex 桌面处理。处理完成后，这里的状态会同步更新。</p>}
      </>}
      {(busy || uncertain || error) && <p role={error ? 'alert' : 'status'} className={'flex items-start gap-2 text-xs leading-5 ' + (error ? 'text-destructive' : 'text-muted-foreground')}>
        {busy && <LoaderCircle className="mt-0.5 size-3.5 shrink-0 animate-spin motion-reduce:animate-none" />}{error || (uncertain ? '提交结果待确认，请先查询操作结果，避免重复处理。' : '正在等待 Codex 确认，完成后此卡片会自动收起。')}
      </p>}
    </CardContent>
  </Card>;
}

export function Requests({ state }: { state: WorkbenchState }) {
  const requests = state.requests.filter(request => request.threadId === state.selected?.id);
  if (!requests.length) return null;
  // 不能使用状态、能力或数组下标作 key，否则每次同步都可能清空表单及私密回答。
  return <section aria-label="等待处理的请求" className="mx-auto w-full min-w-0 max-w-3xl space-y-3">
    {requests.map(request => <RequestCard key={request.threadId + ':' + request.id} request={request} state={state} />)}
  </section>;
}
