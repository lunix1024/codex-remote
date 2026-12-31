// 只解析对话里需要的 Markdown 子集。结果交给 ArkUI Text/Span，永不执行 HTML、
// 脚本或隐式下载外部图片。流式增量可能停在任何标记中间，未闭合内容必须仍然可读。
export class TextRun {
  kind: string
  text: string
  href: string
  // 链接的点击行为由 kind 和 href 决定，外层强调只改变文字样式。
  emphasis: string = ''

  constructor(kind: string, text: string, href: string = '') {
    this.kind = kind
    this.text = text
    this.href = href
  }
}

export class MarkdownBlock {
  kind: string
  text: string
  label: string
  renderId: number = 0
  // 表头固定放第一行，列数由分隔行确认。空单元格必须保留，否则数据会错列。
  table: string[][] = []
  columnWidths: number[] = []
  level: number = 0

  constructor(kind: string, text: string, label: string = '') {
    this.kind = kind
    this.text = text
    this.label = label
  }
}

// 输入里不受信任的 HTML、非 http(s) 协议链接均作为普通文字；主机路径交给附件层校验，
// Windows 盘符需要单独识别，不能当成 URL scheme。data 仅允许用户主动打开内联图片。
function safeTarget(href: string, picture: boolean): boolean {
  if (!href || new RegExp('[\\x00-\\x1f\\x7f]').test(href)) return false
  return !new RegExp('^[a-z][a-z0-9+.\\-]*:', 'i').test(href) ||
    new RegExp('^(?:https?://|file://|[a-z]:[\\\\/])', 'i').test(href) ||
    (picture && new RegExp('^data:image/(?:png|jpe?g|webp|gif);base64,', 'i').test(href))
}

// 带空格、转义圆括号、函数名的路径在代码仓库里很常见。逐字符寻找匹配右括号，
// 避免用一个贪婪正则把一行里的两个独立链接并成一个，也不允许链接跨行吞掉后文。
function linkEnd(source: string, start: number): number {
  let level = 1
  const limit = Math.min(source.length, start + 32768)
  for (let i = start; i < limit; i++) {
    const ch = source.charAt(i)
    if (ch === '\n') break
    if (ch === '\\' && new RegExp('[()]').test(source.charAt(i + 1))) {
      i++
      continue
    }
    if (ch === '(') level++
    if (ch === ')') {
      level--
      if (level === 0) return i
    }
  }
  return -1
}

// 外层段落和强调内容共享限制，避免每段加粗文字都重新获得完整的链接和 Span 额度。
class InlineContext {
  runs: TextRun[] = []
  linksLeft: number = 128
}

export function inlineText(source: string): TextRun[] {
  const context = new InlineContext()
  scanInline(source, context, '')
  return context.runs
}

function scanInline(source: string, context: InlineContext, emphasis: string): void {
  const result = context.runs
  // 标记扫描器只在可能的起点做匹配；闭合标记使用有界前瞻。巨量格式碎片降级为
  // 可选择的原文，不让模型回复构造出数千个 Span 使滚动阻塞。
  const marker = new RegExp('\\\\[\\\\`*_~\\[\\]!|]|!?\\[|\\*\\*|__|~~|\\*|_|`+|<https?://', 'gi')
  let start = 0
  let match = marker.exec(source)
  while (match !== null && result.length < 512) {
    const token = match[0]
    const at = match.index
    const after = at + token.length
    let end = -1
    let run = new TextRun('text', '')
    if (token.startsWith('\\')) {
      end = after
      run.text = token.substring(1)
    } else if (token.endsWith('[') && context.linksLeft > 0) {
      const labelEnd = source.slice(after, after + 512).indexOf('](')
      if (labelEnd >= 0) {
        context.linksLeft--
        const target = after + labelEnd + 2
        const close = linkEnd(source, target)
        if (close > target) {
          end = close + 1
          const image = token === '!['
          const label = source.slice(after, after + labelEnd).replace(new RegExp('^`([^`]+)`$'), '$1')
          const href = source.slice(target, close).trim().replace(new RegExp('\\s+"[^"]*"$'), '')
            .replace(new RegExp('^<(.+)>$'), '$1').replace(new RegExp('\\\\([()])', 'g'), '$1')
          run = safeTarget(href, image) ?
            new TextRun(image ? 'image' : 'link', label || (image ? '查看图片' : href), href) :
            new TextRun('text', source.slice(at, end))
        }
      }
    } else if (token.startsWith('<')) {
      const length = source.slice(after, after + 8192).indexOf('>')
      if (length > 0) {
        const url = source.slice(at + 1, after + length)
        if (!new RegExp('\\s').test(url) && safeTarget(url, false)) {
          end = after + length + 1
          run = new TextRun('link', url, url)
        }
      }
    } else if (!token.endsWith('[')) {
      const code = token.startsWith('`')
      const identifier = token.startsWith('_') && at > 0 && new RegExp('[a-zA-Z0-9]').test(source.charAt(at - 1))
      const distance = identifier ? -1 : source.slice(after, after + 8192).indexOf(token)
      if (distance > 0) {
        const text = source.slice(after, after + distance)
        if (code || (text === text.trim() && !text.includes('\n'))) {
          end = after + distance + token.length
          const kind = code ? 'code' : token === '~~' ? 'strike' : token.length === 2 ? 'bold' : 'italic'
          run = new TextRun(kind, text)
        }
      }
    }
    if (end > 0) {
      if (at > start) result.push(new TextRun(emphasis || 'text', source.slice(start, at)))
      // **[下载](<路径>)** 的外层标记先匹配。只对可能含链接的强调内容再扫描一层，
      // 复用普通链接的路径、转义与协议检查。行内代码始终按原文展示，不能触发下载。
      if (!emphasis && (run.kind === 'bold' || run.kind === 'italic' || run.kind === 'strike') &&
        (run.text.includes('](') || new RegExp('<https?://', 'i').test(run.text))) {
        scanInline(run.text, context, run.kind)
      } else {
        if (run.href) run.emphasis = emphasis
        if (emphasis && run.kind === 'text') run.kind = emphasis
        result.push(run)
      }
      marker.lastIndex = end
      start = end
    }
    match = marker.exec(source)
  }
  if (start < source.length) result.push(new TextRun(emphasis || 'text', source.substring(start)))
}

// 表格中的转义竖线和行内代码 a|b 属于单元格正文；只有完整表头 + 对齐行才认作表格。
function cells(line: string): string[] {
  const text = line.trim()
  const result: string[] = []
  let literal = false
  let cell = ''
  for (let i = text.startsWith('|') ? 1 : 0; i < text.length; i++) {
    const c = text.charAt(i)
    if (c === '\\' && text.charAt(i + 1) === '|') {
      cell += '|'
      i++
    } else if (c === '|' && !literal) {
      result.push(cell.trim())
      cell = ''
    } else {
      if (c === '`') literal = !literal
      cell += c
    }
  }
  if (cell || !text.endsWith('|')) result.push(cell.trim())
  return result
}

function tableColumns(line: string, divider: string): number {
  if (!line.includes('|') || !divider.includes('|')) return 0
  const row = cells(divider)
  if (row.length === 0 || row.length > 16 || !row.every((v: string) => new RegExp('^:?-{3,}:?$').test(v))) return 0
  return cells(line).length === row.length ? row.length : 0
}

function flushParagraph(blocks: MarkdownBlock[], paragraph: string[]): void {
  if (paragraph.length > 0) {
    blocks.push(new MarkdownBlock('text', paragraph.join('\n')))
    paragraph.length = 0
  }
}

export function markdown(source: string): MarkdownBlock[] {
  const blocks: MarkdownBlock[] = []
  const paragraph: string[] = []
  const lines = source.replace(new RegExp('\\r\\n?', 'g'), '\n').split('\n')
  for (let i = 0; i < lines.length; i++) {
    const line = lines[i]
    if (blocks.length >= 300) {
      flushParagraph(blocks, paragraph)
      blocks.push(new MarkdownBlock('plain', lines.slice(i).join('\n')))
      break
    }
    if (!line.trim()) {
      flushParagraph(blocks, paragraph)
      continue
    }
    const fence = new RegExp('^ {0,3}(`{3,}|~{3,})(.*)$').exec(line)
    const heading = new RegExp('^ {0,3}(#{1,6})\\s+(.+)$').exec(line)
    const bullet = new RegExp('^(\\s*)([-*+]|\\d+[.)])\\s+(?:\\[([ xX])\\]\\s+)?(.+)$').exec(line)
    const quote = new RegExp('^ {0,3}>\\s?(.*)$').exec(line)
    const rule = new RegExp('^ {0,3}(?:\\*{3,}|_{3,}|-{3,})\\s*$').test(line)
    const columns = tableColumns(line, lines[i + 1] || '')
    if (!fence && !heading && !bullet && !quote && !rule && !columns) {
      paragraph.push(line)
      continue
    }
    flushParagraph(blocks, paragraph)
    if (fence) {
      const first = i + 1
      while (i + 1 < lines.length) {
        const close = lines[i + 1].trim()
        if (close.startsWith(fence[1]) && new RegExp('^(`+|~+)$').test(close)) break
        i++
      }
      blocks.push(new MarkdownBlock('code', lines.slice(first, i + 1).join('\n'), fence[2].trim().split(new RegExp('\\s'))[0]))
      if (i + 1 < lines.length) i++
    } else if (columns) {
      const first = i
      const table: string[][] = [cells(line)]
      i++
      while (i + 1 < lines.length && lines[i + 1].includes('|') && table.length < 100) {
        const row = cells(lines[i + 1])
        if (row.length !== columns) break
        table.push(row)
        i++
      }
      const block = new MarkdownBlock('table', lines.slice(first, i + 1).join('\n'))
      block.table = table
      blocks.push(block)
    } else if (heading) {
      const block = new MarkdownBlock('heading', heading[2].replace(new RegExp('\\s+#+$'), ''))
      block.level = heading[1].length
      blocks.push(block)
    } else if (bullet) {
      const prefix = bullet[3] ? (bullet[3] === ' ' ? '☐' : '☑') :
        (bullet[2].length === 1 ? '•' : bullet[2])
      const block = new MarkdownBlock('bullet', bullet[4], prefix)
      block.level = Math.min(4, Math.floor(bullet[1].length / 2))
      blocks.push(block)
    } else if (quote) {
      blocks.push(new MarkdownBlock('quote', quote[1]))
    } else if (rule) {
      blocks.push(new MarkdownBlock('rule', ''))
    }
  }
  flushParagraph(blocks, paragraph)
  return blocks
}

// 有限词法着色仅改变颜色，不改字符或执行代码。常见脚本、JSON 和编程语言走同一套
// 轻量分词器；未知语言、超长代码、过多的 token 统一保留可横向滚动的等宽原文。
const codeLanguages = ['ts', 'tsx', 'js', 'jsx', 'typescript', 'javascript', 'arkts', 'ets', 'json', 'jsonc',
  'java', 'kt', 'kotlin', 'rust', 'rs', 'go', 'cpp', 'c', 'cs', 'swift', 'dart', 'python', 'py', 'sh',
  'zsh', 'shell', 'bash', 'powershell', 'yaml', 'yml', 'toml', 'sql', 'diff', 'patch']
const keywords = ['if', 'else', 'let', 'var', 'const', 'return', 'import', 'export', 'async', 'await', 'from',
  'function', 'class', 'struct', 'interface', 'type', 'enum', 'void', 'throws', 'throw', 'try', 'new', 'do',
  'catch', 'finally', 'for', 'break', 'continue', 'while', 'switch', 'case', 'default', 'extends', 'implements',
  'public', 'private', 'static', 'readonly', 'final', 'fn', 'use', 'mut', 'pub', 'impl', 'match', 'in', 'of',
  'def', 'pass', 'as', 'with', 'yield', 'except', 'raise', 'elif', 'package', 'func', 'val',
  'select', 'distinct', 'where', 'group', 'by', 'order', 'desc', 'asc', 'limit', 'join', 'on', 'insert',
  'into', 'values', 'create', 'table', 'alter', 'update', 'set', 'delete', 'drop', 'and', 'or', 'not']

export function codeRuns(text: string, label: string): TextRun[] {
  const language = label.toLowerCase()
  if (text.length > 24000 || !codeLanguages.includes(language)) return [new TextRun('plain', text)]
  const diff = language === 'diff' || language === 'patch'
  const comments = ['python', 'py', 'sh', 'shell', 'bash', 'zsh', 'yaml', 'yml', 'toml', 'powershell'].includes(language) ?
    '#.*' : (language === 'sql' ? '--.*' : '//.*')
  const tokenizer = diff ? new RegExp('^[+-].*|^@@.*', 'gm') :
    new RegExp(comments + '|"(?:(?:\\\\.)|[^"\\\\])*"|\'(?:(?:\\\\.)|[^\'\\\\])*\'|[a-z_][a-z_0-9]*|\\b\\d+(?:\\.\\d+)?\\b', 'gi')
  const runs: TextRun[] = []
  let at = 0
  let match = tokenizer.exec(text)
  while (match !== null && runs.length < 300) {
    const token = match[0]
    const first = token.charAt(0)
    let kind = ''
    if (diff) {
      kind = first === '+' ? 'add' : first === '-' ? 'remove' : 'keyword'
    } else if (first === '"' || first === "'") {
      kind = 'literal'
    } else if (first === '#' || first === '/' || first === '-') {
      kind = 'comment'
    } else if (['true', 'false', 'null', 'undefined', 'none'].includes(token.toLowerCase()) ||
      (first >= '0' && first <= '9')) {
      kind = 'constant'
    } else if (keywords.includes(token.toLowerCase())) {
      kind = 'keyword'
    }
    if (kind) {
      if (match.index > at) runs.push(new TextRun('plain', text.slice(at, match.index)))
      runs.push(new TextRun(kind, token))
      at = tokenizer.lastIndex
    }
    match = tokenizer.exec(text)
  }
  if (at < text.length) runs.push(new TextRun('plain', text.slice(at)))
  return runs
}

// 按实际显示文字测量，链接的原始地址、Markdown 标记都不参与列宽计算。
// 只有两三列时优先压缩长描述列，保留编号、状态等短列。列数多时不再均分屏宽。
export function tableWidths(table: string[][], measure: (text: string, header: boolean) => number): number[] {
  if (!table.length) return []
  const widths = table[0].map(() => 48)
  for (let row = 0; row < table.length; row++) {
    for (let col = 0; col < widths.length; col++) {
      if (widths[col] >= 280) continue
      const label = inlineText(table[row][col] || '').map((run: TextRun) => run.text).join('')
      if (!label) continue
      const size = label.length > 120 ? 280 : Math.ceil(measure(label, row === 0)) + 18
      if (Number.isFinite(size)) widths[col] = Math.max(widths[col], Math.min(280, size))
    }
  }
  return widths
}

export function fittedWidths(widths: number[], available: number): number[] {
  if (available <= 0 || widths.length > 3) return widths
  const total = widths.reduce((sum: number, width: number) => sum + width, 0)
  if (!total) return widths
  if (total <= available) return widths.map((width: number) => width + (available - total) / widths.length)
  // 缩窄后至少留出完整短词的位置。若连这个下限也不够，则保留自然宽度和横滑。
  const base = widths.map((width: number) => Math.min(width, 96))
  const min = base.reduce((sum: number, width: number) => sum + width, 0)
  if (available < min || total === min) return widths
  return widths.map((width: number, col: number) => base[col] + (width - base[col]) * (available - min) / (total - min))
}
