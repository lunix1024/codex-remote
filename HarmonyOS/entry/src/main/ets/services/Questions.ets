import { Row as Json, str, rows } from '../network/Protocol'

// 普通消息中的选项只提供快捷回复，不新增主机请求，也不会改变会话的待办状态。
// 需要完整的问句及 2–6 条短选项；代码块、普通任务清单、超链接、长说明都不生成表单。
function promptChoices(source: string): Json[] {
  const groups: Json[] = []
  let title = ''
  let labels: string[] = []
  let fence = ''
  const option = new RegExp('^[-*+]\\s+(.+)$')
  const marker = new RegExp('^(`{3,}|~{3,})')
  const check = new RegExp('^\\[[ xX]\\]\\s+')
  const finalize = (): void => {
    if (title && labels.length >= 2 && labels.length <= 6 && groups.length < 4) {
      groups.push({ 'title': title, 'options': labels })
    }
    title = ''
    labels = []
  }
  for (const raw of source.split('\n')) {
    const line = raw.trim()
    if (!line) continue
    const block = marker.exec(line)
    if (block) {
      if (!fence) {
        finalize()
        fence = block[1]
      } else if (line.startsWith(fence) && line === block[1]) {
        fence = ''
      }
      continue
    }
    if (fence) continue
    const match = option.exec(line)
    if (match && title) {
      const label = match[1].replace(new RegExp('^`|`$', 'g'), '').trim()
      // 超过六项便立即丢弃当前组，避免对整篇超长的列表重复进行线性去重。
      if (labels.length >= 6 || !label || label.length > 80 || label.includes('](') ||
        labels.includes(label) || check.test(label)) {
        title = ''
        labels = []
      } else {
        labels.push(label)
      }
      continue
    }
    finalize()
    if (groups.length >= 4) break
    if (!match && line.length <= 280 && (line.includes('？') || line.includes('?'))) {
      title = line.replace(new RegExp('^#{1,6}\\s+'), '')
    }
  }
  finalize()
  return groups
}

export function suggestedQuestions(turns: Json[]): Json {
  const latest = turns[turns.length - 1]
  if (!latest || str(latest, 'status') !== 'completed') return {}
  const content = rows(latest, 'items')
  for (let i = content.length - 1; i >= 0; i--) {
    const item = content[i]
    const type = str(item, 'type')
    if (type === 'userMessage' || type === 'plan') return {}
    if (type !== 'agentMessage') continue
    if (str(item, 'delivery') === 'async' || str(item, 'phase') === 'commentary' || !str(item, 'id')) return {}
    const text = str(item, 'text')
    if (!text.includes('？') && !text.includes('?')) return {}
    const groups = promptChoices(text)
    if (!groups.length) return {}
    return { 'id': str(item, 'id'), 'type': 'agentMessage', 'delivery': 'async', 'suggested': true,
      'questions': groups }
  }
  return {}
}
