import { util } from '@kit.ArkTS'
import { flag, Remote, RemoteError, Row, rows, str } from './Remote'

// 与 src/dot/outbound.rs 一致，终端只接收普通文本。先检查原始字符再做 trim，
// 避免换行外的控制字符被系统自动裁去后误认为合法输入。
export function validateDot(draft: string): string {
  const normalized = draft.replace(new RegExp('\\r\\n', 'g'), '\n')
  const text = normalized.trim()
  if (text.length === 0) return '请输入消息。'
  if (text.startsWith('/') || text.startsWith('!')) return 'Dot 消息不能以 / 或 ! 开头。'
  if (new RegExp('[\\x00-\\x09\\x0b-\\x1f\\x7f-\\x9f]').test(normalized)) {
    return '请去掉消息中的控制字符。'
  }
  if (new RegExp('(^|\\s)[@$]\\S*$').test(text)) return '最后一个词不能以 @ 或 $ 开头。'
  // 一个补充平面字符占两个 UTF-16 码元，长度限制按 Rust chars() 的 Unicode 标量计数。
  if (text.length > 2000 || Array.from(text).length > 1000) return '消息过长，请缩短至 1000 个字符以内。'
  return ''
}

/** 只向视图交付可见文本与状态。租约和请求编号绝不进入页面属性、组件键或普通会话记录。 */
export class DotView {
  messages: Row[] = []
  revision: number = 0
  leased: boolean = false
  live: boolean = false
  writable: boolean = false
  sending: boolean = false
  unknown: boolean = false
  rejection: string = ''
  error: string = ''
}

/**
 * 单次可见的 Dot 页面独占一条主机事件流。refresh 不自动重发、续租不轮询正文。
 * 普通返回时只在当前登录实例保留上一屏文本。应用失焦、身份变化或出错即清除，
 * 预览不写入应用草稿、通知或系统偏好，也不能解锁发送和确认操作。
 */
export class DotSession {
  private readonly api: Remote
  private readonly notify: (view: DotView) => void
  private state: DotView = new DotView()
  private generation: number = 0
  private revision: number = 0
  private lease: string = ''
  private pending: string = ''
  private timer: number = -1
  private failures: number = 0
  private disposed: boolean = false

  constructor(api: Remote, notify: (view: DotView) => void) {
    this.api = api
    this.notify = notify
  }

  private publish(): void {
    if (this.disposed) return
    // 使用新的值对象，避免 ArkUI V1 对类的深层属性不观察，或上一个页面继续持有可变状态。
    const copy = new DotView()
    copy.messages = this.state.messages
    copy.revision = this.state.revision
    copy.leased = this.state.leased
    copy.live = this.state.live
    copy.writable = this.state.writable
    copy.sending = this.state.sending
    copy.unknown = this.state.unknown
    copy.rejection = this.state.rejection
    copy.error = this.state.error
    this.notify(copy)
  }

  refresh(): void {
    if (this.disposed || this.state.sending) return
    this.stop()
    const current = this.generation
    // 预览只作为连接期间的只读占位，live、writable 和租约仍由新一代事件流决定。
    this.state.messages = this.api.dotPreview()
    if (this.state.messages.length > 0) this.state.revision = ++this.revision
    this.publish()
    this.api.events((event: Row) => {
      if (this.generation !== current) return
      const kind = str(event, 'kind')
      if (kind === 'loading') {
        const lease = str(event, 'lease')
        if (this.lease || !lease) return
        this.lease = lease
        this.state.leased = true
        this.state.writable = flag(event, 'canSend')
        this.timer = setInterval(() => {
          this.renew(current)
        }, 20000)
        this.publish()
      } else if (kind === 'snapshot') {
        const raw = event['messages']
        const messages = rows(event, 'messages')
        if (!Array.isArray(raw) || messages.length !== raw.length || !messages.every((message: Row) =>
          typeof message['text'] === 'string' && typeof message['time'] === 'string' &&
          typeof message['speaker'] === 'string' && typeof message['mine'] === 'boolean')) {
          this.fail('无法识别 Dot 消息，请刷新重试。')
          return
        }
        // 终端重排时无稳定消息编号，每帧都是完整的新快照。空帧也必须覆盖上一屏。
        this.api.saveDotPreview(messages)
        this.state.messages = messages
        this.state.revision = ++this.revision
        this.state.live = true
        this.publish()
      } else if (kind === 'error') {
        // 只有同一次请求的明确拒绝事件能消除发送结果待核对提示。
        const rejected = !!this.pending && this.pending === str(event, 'notSubmittedRequestId')
        const uncertain = (this.state.unknown || this.state.sending) && !rejected
        this.fail(uncertain ? 'Dot 连接已中断，请刷新后查看。' :
          str(event, 'message', '暂时无法打开 Dot 对话。'), rejected)
      }
    }, (error: Error) => {
      if (this.generation === current) this.fail(error.message)
    }, true)
  }

  private async renew(current: number): Promise<void> {
    if (this.generation !== current) return
    try {
      // 主机 60 秒无续期即释放，20 秒的节奏容许一次临时网络波动。
      const reply = await this.api.json('/api/dot/keepalive', { 'lease': this.lease })
      if (this.generation !== current) return
      if (!flag(reply, 'ok')) this.fail('Dot 会话已失效，请刷新重试。')
      this.failures = 0
    } catch (error) {
      if (this.generation !== current) return
      this.failures++
      if (this.failures >= 2 || (error instanceof RemoteError && error.status >= 400 && error.status < 500)) {
        this.fail('Dot 连接已中断，请刷新重试。')
      }
    }
  }

  async send(text: string, allowed: boolean): Promise<void> {
    if (!allowed || !this.state.writable || !this.state.live || !this.lease ||
      this.state.sending || this.state.unknown || this.disposed || validateDot(text)) return
    const current = this.generation
    let requestId = ''
    try {
      requestId = util.generateRandomUUID(true)
    } catch (_) {
      // 无法产生独立编号时拒绝本次提交。不能退回时间戳，也不能复用上一条的编号。
      this.state.rejection = '无法生成消息编号，请稍后重试。'
      this.publish()
      return
    }
    this.pending = requestId
    this.state.rejection = ''
    // 在第一个 await 前锁住按钮，防止双击并发。发送成功也只显示电脑端的实际快照。
    this.state.sending = true
    this.publish()
    if (this.generation !== current) return
    try {
      const reply = await this.api.json('/api/dot/send', {
        'lease': this.lease,
        'requestId': requestId,
        'text': text.replace(new RegExp('\\r\\n', 'g'), '\n').trim()
      })
      if (this.generation !== current) return
      if (flag(reply, 'ok') && str(reply, 'requestId') === requestId && str(reply, 'status') === 'echoed') {
        this.pending = ''
      } else {
        this.state.unknown = true
      }
    } catch (error) {
      if (this.generation !== current) return
      // 仅明确的客户端错误允许保留原稿，由用户修正后手动再发。其余情况先核对记录。
      if (error instanceof RemoteError && error.status >= 400 && error.status < 500) {
        this.state.rejection = '未发送。' + error.message
      } else {
        this.state.unknown = true
      }
    }
    this.state.sending = false
    this.publish()
  }

  acknowledge(): void {
    if (!this.state.live || !this.lease || !this.state.writable || !this.state.unknown) return
    this.pending = ''
    this.state.unknown = false
    this.publish()
  }

  private fail(message: string, rejected: boolean = false): void {
    // 断流可能先于账号切换、禁用通知。不能等到下一次主机状态变化才隐藏私聊。
    this.api.clearDotPreview()
    this.stop()
    if (rejected) this.state.unknown = false
    this.state.error = message || 'Dot 连接已中断。'
    this.publish()
  }

  private stop(): void {
    this.generation++
    clearInterval(this.timer)
    this.timer = -1
    this.failures = 0
    this.pending = ''
    this.lease = ''
    const unknown = this.state.unknown || this.state.sending
    this.state = new DotView()
    this.state.unknown = !this.disposed && unknown
    this.api.stopEvents(true)
  }

  dispose(): void {
    if (this.disposed) return
    this.disposed = true
    this.stop()
  }
}
