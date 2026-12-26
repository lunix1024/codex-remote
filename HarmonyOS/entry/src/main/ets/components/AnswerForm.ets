import { Row as Json, obj, str, flag, rows } from '../network/Protocol'
import { decisions } from '../services/Timeline'

// 两种“问题”的返回协议完全不同。工具问题需按 id 回填 answers；SSE 异步问题为
// 普通聊天文本，永远不能把选项中的“同意”等文字解释为审批决定。
export function asyncQuestion(request: Json): boolean {
  return str(request, 'type') === 'agentMessage' && str(request, 'delivery') === 'async'
}

export function questionRequest(request: Json): boolean {
  return str(request, 'method') === 'item/tool/requestUserInput' || asyncQuestion(request)
}

export class Question {
  id: string
  title: string
  multiple: boolean = false
  secret: boolean = false
  other: boolean = false
  labels: string[] = []
  descriptions: string[] = []

  constructor(id: string, title: string) {
    this.id = id
    this.title = title
  }
}

export function questionsFor(request: Json): Question[] {
  if (!questionRequest(request)) return []
  const chat = asyncQuestion(request)
  const source = chat ? request : obj(request, 'params')
  const raw = rows(source, 'questions')
  if (!Array.isArray(source['questions']) || raw.length !== (source['questions'] as Object[]).length) return []
  const list: Question[] = []
  for (const entry of raw) {
    const id = chat ? list.length.toString() : str(entry, 'id')
    // 旧版工具允许只提供题目 id，使用统一的标题兜底。显式聊天问答缺失题干则不能可靠回复。
    const title = chat ? str(entry, 'title') : str(entry, 'question') || str(entry, 'header') || '补充问题'
    // 畸形或重复的键会把前一题答案覆盖掉，只能请用户回到桌面处理整个请求。
    if ((!chat && typeof entry['id'] !== 'string') || !id || id === '__proto__' ||
      list.some((item: Question) => item.id === id) || !title.trim()) return []
    const q = new Question(id, title)
    q.multiple = !chat && flag(entry, 'isMultiple')
    q.other = chat || flag(entry, 'isOther')
    q.secret = !chat && flag(entry, 'isSecret')
    if (Array.isArray(entry['options'])) {
      for (const option of entry['options'] as Object[]) {
        if (chat && typeof option === 'string' && option.trim()) {
          q.labels.push(option)
          q.descriptions.push('')
        } else if (!chat && option && typeof option === 'object' && typeof (option as Json)['label'] === 'string') {
          const label = str(option as Json, 'label')
          if (!label.trim()) return []
          q.labels.push(label)
          q.descriptions.push(str(option as Json, 'description'))
        } else if (!chat) {
          return []
        }
      }
    }
    list.push(q)
  }
  return list
}

// 单次操作只发送已声明的简单决定。权限是主机给出的整个对象或空对象，保留所有
// 嵌套的子路径等限制字段；不允许按 UI 可见字段重新拼装，更不生成会话级授权。
export function approvalFor(request: Json, key: string): Json | undefined {
  if (!decisions(request).includes(key)) return undefined
  if (key === 'permissions' || key === 'reject') {
    const params = obj(request, 'params')
    const scope: Json = key === 'permissions' ? obj(params, 'permissions') : {}
    if (key === 'permissions' && !Object.keys(scope).length) return undefined
    return { 'permissions': scope, 'scope': 'turn' }
  }
  return { 'decision': key }
}

// 只活在问题面板中，不与输入框、草稿、本地操作记录共享任何对象。每次编辑返回副本，
// 让 ArkUI 只更新当前表单数据，同时避免响应发出后被后续输入改写。
export class Answer {
  selected: string[] = []
  free: boolean = false
  text: string = ''

  choose(q: Question, label: string): Answer {
    const value = new Answer()
    if (!label && q.other) {
      value.free = !this.free
      return value
    }
    if (!q.labels.includes(label)) return this
    if (this.selected.includes(label)) {
      value.selected = this.selected.filter((s: string) => s !== label)
    } else {
      value.selected = q.multiple ? this.selected.concat([label]) : [label]
    }
    return value
  }

  input(raw: string): Answer {
    const value = new Answer()
    value.free = true
    value.text = raw
    return value
  }

  values(q: Question): string[] {
    if (!q.labels.length || (q.other && this.free)) {
      if (!this.text.trim()) return []
      return [q.secret ? this.text : this.text.trim()]
    }
    const valid = this.selected.filter((s: string) => q.labels.includes(s))
    return q.multiple ? valid : valid.slice(0, 1)
  }
}

export function responseFor(request: Json, values: Answer[]): Json {
  const questions = questionsFor(request)
  const chat = asyncQuestion(request)
  if (!questions.length || questions.length !== values.length) throw new Error('问题已变化，请重新打开。')
  const answers: Json = {}
  const messages: string[] = []
  for (let i = 0; i < questions.length; i++) {
    const question = questions[i]
    const selected = values[i].values(question)
    if (!selected.length) throw new Error('请先回答第 ' + (i + 1).toString() + ' 题。')
    if (!chat && (selected.length > 20 || selected.some((s: string) => Array.from(s).length > 20000))) {
      throw new Error('每题最多 20 项，每项最多 20,000 字。')
    }
    if (chat) {
      // 只有协议明确标识的单个异步问题才只发答案。普通列表需保留题干，便于桌面端确认语境。
      messages.push(questions.length === 1 && !flag(request, 'suggested') ?
        selected[0] : question.title + '\n' + selected[0])
    } else {
      const record: Json = { 'answers': selected }
      answers[question.id] = record
    }
  }
  if (chat) return { 'text': messages.join('\n\n') }
  return { 'answers': answers }
}
