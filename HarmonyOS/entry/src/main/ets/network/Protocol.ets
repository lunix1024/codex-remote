/**
 * 主机上的时间线和工具信息按能力动态扩展，客户端只读取已知且类型匹配的字段。
 * 不把 null 或对象强行转成字符串，尤其不能把 "false" 解释为已获得执行权限。
 */
export type Row = Record<string, Object>

export function str(r: Row, key: string, fallback: string = ''): string {
  const value = r[key]
  if (typeof value === 'string') return value
  if (typeof value === 'number' && Number.isFinite(value)) return value.toString()
  return fallback
}

export function num(r: Row, key: string, fallback: number = 0): number {
  const value = r[key]
  return typeof value === 'number' && Number.isFinite(value) ? value : fallback
}

export function flag(r: Row, key: string): boolean {
  return r[key] === true
}

function isRow(value: Object): boolean {
  return value !== null && typeof value === 'object' && !Array.isArray(value)
}

export function obj(r: Row, key: string): Row {
  const value = r[key]
  if (isRow(value)) return value as Row
  return {}
}

export function rows(r: Row, key: string): Row[] {
  const list = r[key]
  if (!Array.isArray(list)) return []
  return (list as Object[]).filter((item: Object) => isRow(item)) as Row[]
}

/** status 为 0 表示没有可信的 HTTP 结果。上层对写请求只能查询原操作，不能直接重发。 */
export class RemoteError extends Error {
  readonly status: number
  readonly code: string

  constructor(message: string, status: number = 0, code: string = '') {
    super(message)
    this.name = 'RemoteError'
    this.status = status
    this.code = code
  }
}

/**
 * 连接信息允许粘贴主机生成的根地址、/index.html 和两代带 Token 的登录链接。
 * 仅对参数执行一次表单解码，保留 %2B 的字面加号以及用户手填口令的首尾空格。
 * 失败时不要把原始地址拼入异常或日志，链接中可能带有可用的明文口令。
 */
function decodeField(field: string): string {
  try {
    return decodeURIComponent(field.replace(new RegExp('\\+', 'g'), ' '))
  } catch (_) {
    throw new RemoteError('登录链接格式无效，请重新复制完整链接。')
  }
}

function collectTokens(parameters: string, tokens: string[]): void {
  for (const pair of parameters.split('&')) {
    const separator = pair.indexOf('=')
    const key = separator < 0 ? pair : pair.substring(0, separator)
    if (decodeField(key) === 'token') {
      tokens.push(separator < 0 ? '' : decodeField(pair.substring(separator + 1)))
    }
  }
}

export function parseConnection(input: string, password: string = ''): Row {
  // 只允许明确的 HTTP(S) authority。拒绝用户信息、反斜线和百分号转义的主机名，
  // 避免输入层与网络栈对请求目标作出不同解释；IPv6 使用方括号区分端口。
  const pattern = new RegExp('^(https?)://(\\[[a-f0-9:.]+\\]|[a-z0-9_.-]+)(?::([0-9]{1,5}))?([^?#]*)(?:\\?([^#]*))?(?:#(.*))?$', 'i')
  const match = pattern.exec(input.trim())
  if (match === null) {
    throw new RemoteError('请输入完整的 HTTP 或 HTTPS 主机地址。')
  }
  const scheme = match[1].toLowerCase()
  const host = match[2].toLowerCase()
  const path = match[4]
  if (path !== '' && path !== '/' && path !== '/index.html') {
    throw new RemoteError('请输入服务根地址，例如 http://192.168.1.100:3210')
  }
  if (host.startsWith('.') || host.includes('..') || (host.startsWith('[') && !host.includes(':'))) {
    throw new RemoteError('主机地址无效，请检查后重试。')
  }
  const defaultPort = scheme === 'https' ? 443 : 80
  const port = match[3] ? Number(match[3]) : defaultPort
  if (port < 1 || port > 65535) throw new RemoteError('端口需要在 1 到 65535 之间。')
  const address = scheme + '://' + host + (port === defaultPort ? '' : ':' + port.toString())
  const tokens: string[] = []
  collectTokens(match[5] || '', tokens)
  collectTokens(match[6] || '', tokens)
  if (tokens.length > 1) throw new RemoteError('登录链接包含多个 Token，请只保留一个。')
  if (tokens.length === 1 && tokens[0].length === 0) {
    throw new RemoteError('登录链接中的 Token 为空，请重新复制完整链接。')
  }
  const token = tokens.length === 1 ? tokens[0] : password
  if (token.length > 512) throw new RemoteError('访问口令过长，请检查登录信息。')
  return { 'address': address, 'token': token }
}

/**
 * 主机的会话和审批 ID 已经是字符串。扩展字段中若仍有 JSON 长整数，先保留其十进制原文，
 * 避免在 JSON.parse 之后才转成字符串造成精度损失。扫描器只匹配字符串之外的整数，
 * 不触碰正文内的引号、转义反斜杠、浮点数、科学计数法和文件名中的数字。
 */
const longDigits = new RegExp('[0-9]{16}')
const integer = new RegExp('^-?(?:0|[1-9][0-9]{15,})$')

function preserveLongIntegers(text: string): string {
  if (!longDigits.test(text)) return text
  let quoted = false
  let start = 0
  let result = ''
  for (let i = 0; i < text.length; i++) {
    const c = text.charAt(i)
    if (c === '"') {
      quoted = !quoted
    } else if (quoted && c === '\\') {
      i++
    } else if (!quoted && (c === '-' || (c >= '0' && c <= '9'))) {
      let end = i + 1
      while (end < text.length && '0123456789-+.eE'.includes(text.charAt(end))) end++
      if (end - i >= 16) {
        const token = text.substring(i, end)
        if (integer.test(token) && !Number.isSafeInteger(Number(token))) {
          result += text.substring(start, i) + '"' + token + '"'
          start = end
        }
      }
      i = end - 1
    }
  }
  return start === 0 ? text : result + text.substring(start)
}

export function parseRow(text: string): Row {
  try {
    const value: Object = JSON.parse(preserveLongIntegers(text))
    if (isRow(value)) return value as Row
  } catch (_) {
    // 禁止将 JSON 错误中夹带的原文、HTML 或其他敏感信息展示给用户。
  }
  throw new RemoteError('主机响应格式无法识别，请检查服务地址。')
}

/**
 * 每条流各有一个解析器。输入已由流式 UTF-8 解码器保证字符完整，但网络分块仍可能
 * 在行中、CR 与 LF 之间甚至空行中间结束。只在完整的空行边界消费事件，忽略注释心跳。
 */
export class EventParser {
  private partial: string = ''
  private lines: string[] = []
  private length: number = 0
  private skipLF: boolean = false
  private readonly dot: boolean
  private readonly receive: (event: Row) => void

  constructor(dot: boolean, receive: (event: Row) => void) {
    this.dot = dot
    this.receive = receive
  }

  feed(text: string): void {
    let start = 0
    for (let i = 0; i < text.length; i++) {
      const code = text.charCodeAt(i)
      if (this.skipLF) {
        this.skipLF = false
        if (code === 10) {
          start = i + 1
          continue
        }
      }
      if (code !== 10 && code !== 13) continue
      this.append(text.substring(start, i))
      this.consume(this.partial)
      this.partial = ''
      this.skipLF = code === 13
      start = i + 1
    }
    this.append(text.substring(start))
  }

  private append(fragment: string): void {
    // 主机永不结束的异常行不能无限累积。主动结束该流，让调用方重连后按快照校准。
    if (this.length + this.partial.length + fragment.length > 8 * 1024 * 1024) {
      throw new RemoteError('实时消息过大，请重新连接。')
    }
    this.partial += fragment
  }

  private consume(line: string): void {
    if (line === 'data' || line.startsWith('data:')) {
      const data = line.startsWith('data: ') ? line.substring(6) : line.substring(5)
      this.lines.push(data)
      this.length += data.length + 1
      return
    }
    if (line !== '' || this.lines.length === 0) return
    const payload = this.lines.join('\n')
    this.lines = []
    this.length = 0
    let event: Row
    try {
      event = parseRow(payload)
    } catch (_) {
      // 普通时间线的一条坏帧不影响下一条；Dot 私有视图则停流，避免展示不完整快照。
      if (this.dot) throw new RemoteError('无法识别 Dot 消息，请刷新重试。')
      return
    }
    this.receive(event)
  }
}
