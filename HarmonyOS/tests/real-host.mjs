// 由 run-real-host.sh 启动，不接收外部服务器参数。会话、Cookie、SSE 解析、附件和
// 操作台账直接执行应用的 ArkTS 源码。Node 只提供设备上才有的存储、网络和文件 API。
import assert from 'node:assert/strict'
import { randomUUID } from 'node:crypto'
import { existsSync, readFileSync } from 'node:fs'
import * as fs from 'node:fs/promises'
import { stripTypeScriptTypes } from 'node:module'
import { setTimeout as sleep } from 'node:timers/promises'
import { pathToFileURL } from 'node:url'

const fixture = JSON.parse(readFileSync(0, 'utf8'))
assert.match(fixture.link, /^http:\/\/127\.0\.0\.1:\d+\/#token=/)
const base = new URL(fixture.link).origin
const calls = []
let stream, progress = '', loseReceipt = true

// 每个 RCP Session 独立取消。逐字节交付真实 SSE 数据以覆盖多字节字符切分。
// 任何 URL 跨出本次随机端口都会在请求前失败，HTTP 重定向也不会交给其他服务。
class Session {
  abort = new AbortController()
  constructor(options) { this.options = options }
  cancel() { this.abort.abort() }
  close() { this.cancel() }

  async fetch(request) {
    const url = new URL(request.url)
    assert.equal(url.origin, base)
    assert.ok(url.pathname.startsWith('/api/'))
    const config = request.configuration ?? this.options.requestConfiguration
    assert.equal(config.transfer.autoRedirect, false)
    const response = await fetch(url, {
      method: request.method, headers: request.headers ?? this.options.headers, body: request.content,
      signal: this.abort.signal, redirect: 'error'
    })
    const headers = Object.fromEntries(response.headers)
    calls.push({ path: url.pathname, status: response.status })
    if (request.destination) {
      stream = this
      config.tracing.httpEventsHandler.onHeaderReceive(headers)
      for await (const bytes of response.body) {
        for (const byte of bytes) request.destination(Uint8Array.of(byte).buffer)
        // 增量只在 SSE 中存在，后续详情刷新会将其覆盖。直接记录交付后的工作台状态。
        const reply = w.turns.at(-1)?.items.find(item => item.id === 'reply')
        if (reply) progress = reply.text
      }
    }
    const bytes = request.destination ? Buffer.alloc(0) : Buffer.from(await response.arrayBuffer())
    if (request.file && response.ok) await fs.writeFile(request.file, bytes)
    // 故意在主机已完成首笔发送后丢失一次回执。仍须用真实的操作编号查询台账。
    if (loseReceipt && url.pathname.endsWith('/send') && response.ok) {
      loseReceipt = false
      throw new Error('模拟发送回执丢失')
    }
    return { statusCode: response.status, headers, toString: () => bytes.toString(),
      toJSON: () => JSON.parse(bytes.toString()) }
  }
  async post(url, upload) { return this.fetch({ url, method: 'POST', content: await fs.readFile(upload.file) }) }
  get(url, target) { return this.fetch({ url, method: 'GET', file: target.file }) }
}

const rcp = {
  createSession: options => new Session(options),
  Request: class { constructor(url, method) { this.url = url; this.method = method } },
  UploadFromFile: class { constructor(file) { this.file = file } }
}
const util = {
  // ArkTS 接收布尔参数控制随机数缓存，Node 则通过选项对象配置。
  generateRandomUUID: () => randomUUID(),
  // 鸿蒙 encodeInto 直接返回 UTF-8 字节数组，供工作台检查建议大小。
  TextEncoder: class { encodeInto(text) { return new TextEncoder().encode(text) } },
  TextDecoder: { create() {
    const decoder = new TextDecoder()
    return { decodeToString: (data, options) => decoder.decode(data, options) }
  } }
}

// 只在进程内保留数据，每次读写都复制值。加密数据库和安全资产另由 vault.test.mjs 覆盖。
class Vault {
  records = new Map()
  async open() {}
  setting() { return '' }
  async configure() {}
  async remember() {}
  async write(scope, key, value) { this.records.set([scope, key].join('/'), structuredClone(value)) }
  async read(scope, key) { return structuredClone(this.records.get([scope, key].join('/')) ?? {}) }
}

const source = ['network/Protocol', 'network/Remote', 'files/Sources', 'files/Transfer', 'files/Attachments',
  'files/Thumbnails', 'messages/TurnModel',
  'services/Timeline', 'services/Questions', 'services/Projects', 'services/SessionOptions', 'services/Workbench']
  .map(path => readFileSync(new URL('../entry/src/main/ets/' + path + '.ets', import.meta.url), 'utf8'))
  .join('\n').replace(/^(?:import|export) .* from .*$/gm, '').replace(/^@Observed\s*$/gm, '').replace(/^export /gm, '')
// 保留真实的重连、合并刷新和草稿计时。所有断言结束后，提示条的倒计时不应阻塞退出。
const timer = (callback, delay) => setTimeout(callback, delay).unref()
const load = new Function('rcp', 'util', 'fs', 'Vault', 'setTimeout', 'fileUri',
  stripTypeScriptTypes(source) + '\nreturn { Workbench, Transfer, decisions, cacheId, messageParts, ThumbnailCache }')
const { Workbench, Transfer, decisions, cacheId, messageParts, ThumbnailCache } =
  load(rcp, util, fs, Vault, timer, { getUriFromPath: path => pathToFileURL(path).href })
const w = new Workbench()
const count = path => calls.filter(call => call.path === path).length

// 不使用固定等待猜测 Rust/Node 的调度顺序。超时时只输出接口路径与状态，不打印凭据。
async function until(ready, label) {
  const end = Date.now() + 8000
  while (!ready()) {
    if (Date.now() > end) assert.fail(label + '超时 ' + w.notice + ' ' + JSON.stringify(calls.slice(-8)))
    await sleep(10)
  }
}

try {
  const cacheDir = fixture.cacheDir
  await fs.mkdir(cacheDir)
  await w.init({ cacheDir })
  await w.login(fixture.link, '', '本机测试')
  assert.equal(w.address(), base, w.notice)
  // 初次登录先取一页，SSE 的 status/resync 还会再校准一遍，随后再追加第二页。
  await until(() => w.connected() && count('/api/threads') >= 2 && !w.loading &&
    w.threads.length && w.projects.length && w.options.models, '实时登录')
  assert.equal(w.projects[0].id, 'project')
  assert.equal(w.threads.length, 40)
  await w.loadThreads(true)
  assert.equal(new Set(w.threads.map(row => row.id)).size, 45)
  await w.openChat(w.threads.find(row => row.id === 'history-00'))
  await until(() => w.detailReady, '只读历史')
  assert.equal(w.canCompose(), false)
  assert.equal(w.turns[0].items[0].text, '已有历史可读')
  await w.openChat(w.threads.find(row => row.id === 'history-01'))
  await until(() => w.canCompose(), '恢复可写历史')
  console.log('通过登录、实时握手、项目和会话翻页、只读及可写历史恢复')

  // 先等首屏详情读完，再通知父进程模拟桌面预测。此后没有新详情请求，建议只能
  // 来自真正的 SSE。逐字节交付也验证了中文、表情和换行不会因网络分片受损。
  const history = '/api/threads/history-01'
  const before = count(history)
  const suggestion = '请补充测试🙂\n再检查第二行。'
  assert.equal(w.suggestionText(), '')
  await fs.writeFile(cacheDir + '/prediction-ready', '')
  await until(() => w.suggestionText() === suggestion, '桌面预测实时送达')
  assert.equal(count(history), before)
  assert.equal(w.draft, '')
  const oldHint = w.suggestion

  // 人为关闭一条已经建立的流，等待工作台自动重订阅，并在新快照回来后才解除写入限制。
  const previous = stream
  previous.cancel()
  await until(() => !w.connected(), '连接丢失')
  assert.equal(w.canCompose(), false)
  assert.equal(w.suggestionText(), '')
  await until(() => stream !== previous && w.canCompose(), '重连后校准历史')
  assert.equal(w.id(), 'history-01')

  // 桌面不会重发旧预测。重连时只能通过主机详情恢复；即使内容相同，断线前按下的
  // 旧按钮也不再有效。采纳只填本地草稿，清空后再读相同快照不应重复提示。
  assert.ok(count(history) > before)
  assert.equal(w.suggestionText(), suggestion)
  assert.equal(w.acceptHint(oldHint), false)
  assert.equal(w.acceptHint(w.suggestion), true)
  assert.equal(w.draft, suggestion)
  w.changeText('')
  await w.detail()
  assert.ok(w.canCompose())
  assert.equal(w.suggestionText(), '')
  assert.equal(count(history + '/send'), 0)
  console.log('通过桌面预测提取、SSE 接收、详情恢复、填入草稿与去重，未触发发送')

  await w.create('project', {})
  await until(() => w.id() === 'created-1' && w.canCompose(), '创建会话')
  console.log('通过 SSE 断流、自动重连、恢复可写状态和新建会话')

  // 下载经过真实 HTTP 和模拟桌面 RPC。将同一私有副本用作发送附件，避免依赖设备选择器。
  const file = { id: cacheId(), name: '含 空格+中文.txt', image: false }
  const path = cacheDir + '/draft-' + file.id + '.bin'
  const expected = Buffer.from('仅供联调的中文文件🙂')
  const local = { kind: 'local', path: fixture.file }
  const info = await w.api.json('/api/files/info?path=' + encodeURIComponent(local.path))
  assert.equal(info.size, expected.byteLength)
  file.size = info.size
  const mime = await new Transfer().download(w.api, local, path, false, file.size, () => {})
  assert.equal(mime, 'application/octet-stream')
  assert.deepEqual(await fs.readFile(path), expected)
  const photoBytes = readFileSync(new URL('../../assets/brand/host-night.png', import.meta.url))
  const photo = { id: cacheId(), name: '夜景 + 1.png', image: true, size: photoBytes.length }
  const photoDraft = cacheDir + '/draft-' + photo.id + '.bin'
  await fs.writeFile(photoDraft, photoBytes)
  w.attachments = [file, photo]
  w.changeText('联调任务')
  await Promise.all([w.send(), w.send()])
  assert.equal(loseReceipt, false, w.notice)
  assert.equal(w.pending.length, 1)
  assert.equal(w.draft, '联调任务')
  assert.equal(w.canCompose(), false)
  assert.deepEqual(await fs.readFile(path), expected, '待确认时必须保留草稿副本')
  const operation = w.pending[0]
  await w.check(operation)
  assert.equal(count('/api/operations/' + operation.id), 1)
  assert.equal(w.pending.length, 0, w.notice)
  assert.equal(w.draft, '')
  await until(() => !existsSync(path), '查账后释放草稿副本')
  await until(() => w.selected.activeTurnId === 'turn-1' && w.canCompose(), '确认已发送')
  assert.equal(count('/api/threads/created-1/send'), 1)
  const input = w.turns.at(-1).items.find(row => row.type === 'userMessage').content
  assert.ok(JSON.stringify(input).includes(file.name))
  assert.ok(JSON.stringify(input).includes('联调任务'))
  console.log('通过附件下载与上传、双击发送、回执丢失和原操作查询')

  // 按真实聊天页的解析顺序取图，验证主机回传的图片排在文档之前，且压缩预览
  // 只保存在会话自己的目录中。退出页面时即使卡片仍然可见也要清除缓存。
  await until(() => !existsSync(photoDraft), '发送后清理图片草稿')
  const user = messageParts(w.turns.at(-1), w.selected.cwd).find(part => part.kind === 'user')
  assert.deepEqual(user.files.map(source => source.name), [photo.name, file.name])
  const thumbnails = new ThumbnailCache(w.api, cacheDir)
  const picture = new URL(await thumbnails.acquire(user.files[0]).ready)
  assert.equal(picture.protocol, 'file:')
  assert.deepEqual(await fs.readFile(picture), photoBytes)
  thumbnails.close()
  await until(() => !existsSync(picture), '退出会话后清理缩略图')
  console.log('通过图片与文档混合发送、历史消息解析、主机缩略图读取及缓存清理')

  w.changeText('追加说明')
  await w.send()
  await until(() => progress === '进度🙂' && w.question().id && w.canWrite(), '增量与审批')
  assert.deepEqual(decisions(w.question()), ['accept', 'cancel'])
  w.activeRequest = w.question()
  w.page = 'request'
  assert.ok(w.mayRespond())
  await Promise.all([w.answer({ decision: 'cancel' }), w.answer({ decision: 'cancel' })])
  await until(() => !w.question().id && w.canWrite(), '审批解决')
  await w.command('interrupt', { turnId: 'turn-1' })
  await until(() => w.turns.at(-1)?.status === 'interrupted' && w.canCompose(), '停止执行')
  assert.equal(count('/api/threads/created-1/send'), 2)
  await w.logout()
  await until(() => count('/api/logout') === 1, '注销')
  assert.equal(w.connected(), false)
  assert.deepEqual(calls.filter(row => row.status !== 200), [])
  console.log('通过同轮追加、中文增量、审批去重、停止和注销')
} finally {
  w.foreground(false)
  w.api?.close()
}
