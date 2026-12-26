import { util } from '@kit.ArkTS'
import { BusinessError } from '@kit.BasicServicesKit'
import { rcp } from '@kit.RemoteCommunicationKit'
import { EventParser, obj, parseConnection, parseRow, RemoteError, Row, str } from './Protocol'

export { flag, num, obj, parseConnection, RemoteError, Row, rows, str } from './Protocol'

const SESSION_NAME = 'codex_remote_session'
const SESSION_VALUE = new RegExp('^[A-Za-z0-9_-]{43}$')

// HTTP 头名不区分大小写，同一字段在不同系统版本上可能为单个字符串或数组。
// 不将数组用逗号拼起来，尤其 Set-Cookie 的 Expires 值中允许出现逗号。
function headerValues(headers: rcp.ResponseHeaders, name: string): string[] {
  for (const key of Object.keys(headers)) {
    if (key.toLowerCase() !== name) continue
    const raw = headers[key]
    return typeof raw === 'string' ? [raw] : (raw ?? [])
  }
  return []
}

/**
 * Rust 主机只颁发一种凭据。只接受与 src/auth.rs 一致的会话令牌，其他 Cookie 包括
 * 网关设置的追踪标识均不回传。账号切换时直接释放 Remote，不使用系统持久化 Cookie 仓库。
 */
function loginCookie(response: rcp.Response, secure: boolean): string {
  const lines = headerValues(response.headers, 'set-cookie')
  for (const line of lines) {
    const pairs = line.split(';')
    const first = pairs[0].trim()
    if (!first.startsWith(SESSION_NAME + '=')) continue
    for (const attribute of pairs) {
      const setting = attribute.trim().toLowerCase()
      if (setting === 'secure' && !secure) {
        throw new RemoteError('此主机要求安全连接，请改用 HTTPS 地址。')
      }
      if (setting === 'max-age=0') return ''
    }
    if (SESSION_VALUE.test(first.substring(SESSION_NAME.length + 1))) return first
  }
  // 某些系统版本已将 Set-Cookie 从响应头移入独立数组。
  for (const cookie of response.cookies ?? []) {
    const token = cookie.value ?? ''
    if (cookie.name === SESSION_NAME && cookie.maxAge !== 0 &&
      (!cookie.isSecure || secure) && SESSION_VALUE.test(token)) {
      return SESSION_NAME + '=' + token
    }
  }
  return ''
}

function checkStatus(status: number, text: string): void {
  if (status >= 200 && status < 300) return
  // 不能将网关返回的原始 HTML、网络库异常或登录链接当作提示文本。
  let data: Row = {}
  try {
    data = parseRow(text)
  } catch (_) {
    // 非 JSON 的错误响应按 HTTP 状态码处理，特别是 401 不能误判为网络异常。
  }
  const detail = str(data, 'error', str(obj(data, 'error'), 'message'))
  const message = detail || '主机请求失败（' + status.toString() + '）'
  throw new RemoteError(message, status, str(data, 'code'))
}

/** 先取消再释放。某些系统在原生连接已结束时调用 cancel 会抛错，仍然必须调用 close。 */
function release(session: rcp.Session): void {
  try {
    session.cancel()
  } catch (_) {
    // 请求可能已经结束。
  }
  try {
    session.close()
  } catch (_) {
    // 重入的生命周期事件不应中断本机注销。
  }
}

/**
 * 每个 SSE 实例仅拥有一个原生 Session。Dot 有独立的读取权限及已读语义，不能绑在
 * 时间线的重连上。onEnd 只回报意外断线，主动停止时先撤销回调资格再取消网络请求。
 */
class EventStream {
  private active: boolean = true
  private readonly session: rcp.Session = rcp.createSession()
  private readonly decoder: util.TextDecoder = util.TextDecoder.create('utf-8')
  private readonly parser: EventParser
  private readonly onEnd: (error: Error) => void
  private streaming: boolean = false
  private headersReceived: boolean = false
  private failureBody: string = ''
  private timer: number = -1

  constructor(dot: boolean, onEvent: (event: Row) => void, onEnd: (error: Error) => void) {
    this.onEnd = onEnd
    this.parser = new EventParser(dot, (event: Row) => {
      // 处理第一帧时视图可能已被销毁，同一分块内其余帧不能再进入旧工作台。
      if (this.active) onEvent(event)
    })
  }

  stop(): void {
    if (!this.active) return
    this.active = false
    clearTimeout(this.timer)
    release(this.session)
  }

  private fail(error: RemoteError): void {
    if (!this.active) return
    this.stop()
    this.onEnd(error as Error)
  }

  private headers(headers: rcp.ResponseHeaders): void {
    if (!this.active || this.streaming) return
    this.headersReceived = true
    const types = headerValues(headers, 'content-type')
    if (!types.some((type: string) => type.split(';')[0].trim().toLowerCase() === 'text/event-stream')) {
      // 例如 401、403。短错误响应会由 fetch 返回并保留状态码，异常长连接仍由握手定时器兜底。
      this.failureBody = this.failureBody.substring(0, 16384)
      return
    }
    clearTimeout(this.timer)
    this.streaming = true
    // RCP 的头回调和数据回调来自不同的原生事件。先到达的首帧也可能包含唯一一次全量快照。
    const pending = this.failureBody
    this.failureBody = ''
    try {
      this.parser.feed(pending)
    } catch (error) {
      this.fail(error instanceof RemoteError ? error : new RemoteError('实时消息解析失败，请重新连接。'))
    }
  }

  private receive(data: ArrayBuffer): void {
    if (!this.active) return
    try {
      // 一个汉字可能跨多个 TCP 分块。每条流只初始化一次解码器，断线时丢弃未完成帧，
      // 新连接重新从主机完整快照校准。空行与 CRLF 分块交由 EventParser 处理。
      const text = this.decoder.decodeToString(new Uint8Array(data), { stream: true })
      if (this.streaming) {
        this.parser.feed(text)
      } else if (!this.headersReceived) {
        // 头回调未到时暂存首帧，容量限制与 EventParser 一致，超限后不能静默截断。
        if (this.failureBody.length + text.length > 8 * 1024 * 1024) {
          throw new RemoteError('实时消息过大，请重新连接。')
        }
        this.failureBody += text
      } else if (this.failureBody.length < 16384) {
        // 未登录或 Dot 被禁用时主机返回的是普通 HTTP 错误对象，不会升级为事件流。
        this.failureBody += text.substring(0, 16384 - this.failureBody.length)
      }
    } catch (error) {
      this.fail(error instanceof RemoteError ? error : new RemoteError('实时消息解析失败，请重新连接。'))
    }
  }

  async start(url: string, cookie: string): Promise<void> {
    try {
      const request = new rcp.Request(url, 'GET')
      request.headers = { 'Accept': 'text/event-stream', 'Cookie': cookie, 'Cache-Control': 'no-cache' }
      request.configuration = {
        transfer: {
          autoRedirect: false,
          // 主机每 15 秒发送一次注释心跳，会话最多存活 12 小时。空闲上限应独立于总时长。
          timeout: { connectMs: 15000, inactivityMs: 45000, transferMs: 43200000 }
        },
        tracing: {
          httpEventsHandler: {
            onHeaderReceive: (headers: rcp.ResponseHeaders) => this.headers(headers)
          }
        }
      }
      request.destination = (buffer: ArrayBuffer): void => {
        this.receive(buffer)
      }
      // RCP 的 fetch 在整个流结束后才完成。不能等待 Promise 再开始消费实时消息。
      this.timer = setTimeout(() => this.fail(new RemoteError('主机实时连接超时。')), 25000)
      const response = await this.session.fetch(request)
      if (!this.active) return
      checkStatus(response.statusCode, this.failureBody)
      this.fail(new RemoteError(this.streaming ? '实时连接已断开。' : '主机未返回实时消息流。'))
    } catch (error) {
      this.fail(error instanceof RemoteError ? error : new RemoteError('无法连接主机实时消息流。'))
    }
  }
}

/**
 * 一台主机对应一个 Remote。GET / POST、主事件流、Dot 事件流分别占用独立连接池；
 * 仅通过内存里的会话 Cookie 共享登录态。任何请求均禁止自动重定向及应用层自动重发。
 */
export class Remote {
  readonly address: string
  private cookie: string = ''
  private closed: boolean = false
  private readonly http: rcp.Session
  private mainStream?: EventStream
  private dotStream?: EventStream
  // 预览的所有者是本次登录实例。即便主机地址相同，也不能从新连接读到上一次的私聊。
  private lastDotMessages: Row[] = []

  constructor(address: string) {
    this.address = str(parseConnection(address), 'address')
    this.http = rcp.createSession()
  }

  /** 仅供同一主机的附件请求使用；外部图片绝不能复用本接口。 */
  cookieHeader(): string {
    if (this.closed) throw new RemoteError('连接已关闭。')
    if (!this.cookie) throw new RemoteError('请先登录主机。', 401)
    return this.cookie
  }

  // 只拷贝经 DotSession 校验的四个简单字段。不保留原始事件、附加字段、租约或待发草稿。
  // 读写都隔离对象引用，防止 ArkUI 的可观察对象或旧页面意外修改下一次预览。
  private copyDotMessages(messages: Row[]): Row[] {
    return messages.map((item: Row): Row => {
      return { 'speaker': item['speaker'], 'time': item['time'], 'text': item['text'], 'mine': item['mine'] }
    })
  }

  dotPreview(): Row[] {
    if (this.closed || !this.cookie) return []
    return this.copyDotMessages(this.lastDotMessages)
  }

  saveDotPreview(messages: Row[]): void {
    if (this.closed || !this.cookie) return
    // 空快照也必须覆盖旧消息。此处不能停流，用户仍可能收到下一屏内容。
    this.lastDotMessages = this.copyDotMessages(messages)
  }

  clearDotPreview(): void {
    // 身份失效或失焦时先让旧流的回调失效。页面销毁可能延迟到下一帧，期间不得重新填充缓存。
    this.stopEvents(true)
    this.lastDotMessages = []
  }

  async json(path: string, body?: Row): Promise<Row> {
    if (this.closed) throw new RemoteError('连接已关闭。')
    if (!path.startsWith('/api/') || path.includes('\\') || path.includes('#') ||
      new RegExp('[\\x00-\\x20\\x7f]').test(path)) {
      throw new RemoteError('无效的主机接口地址。')
    }
    const login = path === '/api/login'
    // 切换身份时即使请求失败，也不可继续预览旧账号内容。
    if (login || path === '/api/logout') this.clearDotPreview()
    const writing = body !== undefined
    try {
      const request = new rcp.Request(this.address + path, writing ? 'POST' : 'GET')
      const headers: rcp.RequestHeaders = { 'Accept': 'application/json' }
      if (!login) headers['Cookie'] = this.cookieHeader()
      if (body !== undefined) {
        headers['Content-Type'] = 'application/json'
        request.content = JSON.stringify(body)
      }
      request.headers = headers
      // Dot 的续租请求必须在下一轮 20 秒心跳之前结束，避免应用切入后台后积压请求。
      const timeout = path === '/api/dot/keepalive' ? 12000 :
        (path === '/api/dot/send' || !writing ? 25000 : 60000)
      request.configuration = {
        transfer: {
          autoRedirect: false,
          timeout: { connectMs: Math.min(timeout, 15000), transferMs: timeout }
        }
      }
      const response = await this.http.fetch(request)
      if (this.closed) throw new RemoteError('连接已关闭。')
      const text = response.toString() ?? ''
      checkStatus(response.statusCode, text)
      const value = parseRow(text)
      if (login) {
        const next = loginCookie(response, this.address.startsWith('https:'))
        if (!next || value['ok'] !== true) throw new RemoteError('主机未返回有效登录凭据。')
        this.cookie = next
      } else if (path === '/api/logout') {
        this.cookie = ''
      }
      return value
    } catch (error) {
      if (error instanceof RemoteError) throw error
      // 不把底层库的原始 URL 或异常透传给 UI。系统拒绝明文和网络超时的
      // 处理方法不同，前者应换用 HTTPS，重试同一地址不会解决问题。
      if (error && (error as BusinessError).code === 1007900201) {
        throw new RemoteError('系统限制了明文 HTTP 连接，请改用 HTTPS 地址。')
      }
      // 网络超时仅表示结果未知。由调用方按 operationId 查证，绝不自动重发写操作。
      throw new RemoteError('主机连接失败或超时，请检查网络和服务地址。')
    }
  }

  events(onEvent: (event: Row) => void, onEnd: (error: Error) => void, dot: boolean = false): void {
    this.stopEvents(dot)
    try {
      const cookie = this.cookieHeader()
      const stream = new EventStream(dot, onEvent, onEnd)
      if (dot) this.dotStream = stream
      else this.mainStream = stream
      const path = dot ? '/api/dot/events' : '/api/events?view=timeline'
      stream.start(this.address + path, cookie)
    } catch (error) {
      const reason = error instanceof RemoteError ? error : new RemoteError('无法建立实时连接。')
      onEnd(reason as Error)
    }
  }

  stopEvents(dot: boolean = false): void {
    if (dot) {
      this.dotStream?.stop()
      this.dotStream = undefined
    } else {
      this.mainStream?.stop()
      this.mainStream = undefined
    }
  }

  close(): void {
    if (this.closed) return
    this.closed = true
    this.cookie = ''
    this.stopEvents()
    this.clearDotPreview()
    release(this.http)
  }
}
