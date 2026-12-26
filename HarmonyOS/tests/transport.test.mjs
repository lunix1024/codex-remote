// 纯 ArkTS 协议代码直读自应用。仅在测试进程用可控的 RCP 回调替代系统服务，
// 这样不需要连接真实 Codex 主机，也能断言请求内容、数据分块及停止后回调行为。
import test from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { stripTypeScriptTypes } from 'node:module'

const source = name => readFileSync(new URL('../entry/src/main/ets/network/' + name + '.ets', import.meta.url), 'utf8')
const remote = ['Remote', 'DotSession'].map(name =>
  source(name).replace(/^(?:import|export) .* from .*$/gm, '')).join('\n')
const stubs = [
  'export const rcp = { Request: class Request { constructor(url, method) { this.url = url; this.method = method } } }',
  'const util = { generateRandomUUID: () => crypto.randomUUID(), TextDecoder: { create: () => { const decoder = new TextDecoder();',
  'return { decodeToString: (chunk, options) => decoder.decode(chunk, options) } } } }'
].join('\n')
const body = stubs + '\n' + stripTypeScriptTypes(source('Protocol') + '\n' + remote)
const { parseConnection, parseRow, flag, str, num, obj, rows, EventParser, Remote, RemoteError, rcp, DotSession, validateDot } =
  await import('data:text/javascript;base64,' + Buffer.from(body).toString('base64'))

// 直接执行登录组件中处理输入、粘贴和提交的方法，保留控件每次 onChange 回写后的值。
// 只移除 ArkUI 的声明和渲染部分，以免仅测 parseConnection 时遗漏逐字输入被提前截断。
const access = source('../components/Access').split('  @Builder')[0]
  .replace(/^import .*$/gm, '').replace('@Component', '').replace('export struct Access', 'class Access')
  .replace(/@(State|ObjectLink|Prop) /g, '') + '}'
const Access = Function('parseConnection', 'str', stripTypeScriptTypes(access) + '\nreturn Access')(parseConnection, str)

test('编辑主机可留空口令只改名，换地址不复用凭据，显式输入新口令仍需登录', async () => {
  const form = new Access()
  const host = { id: 'one', address: 'https://mac.test', name: '电脑' }
  const saves = [], logins = [], warnings = []
  form.w = { hosts: [host], show: msg => warnings.push(msg), error: assert.fail,
    renameHost: async (...args) => { saves.push(args); return true },
    login: (...args) => logins.push(args) }
  form.edit(host)
  assert.equal(form.password, '')
  form.change('https://MAC.test:443/')
  form.remark = '工作室'
  form.submit()
  await Promise.resolve()
  assert.deepEqual(saves, [['one', host.address, '工作室']])
  assert.equal(form.editing, false)
  form.edit(host)
  form.change('https://mac.test:7777')
  form.submit()
  assert.match(warnings[0], /地址已更改/)
  assert.equal(logins.length, 0)
  form.edit(host)
  form.password = ' 新的口令 '
  form.submit()
  assert.deepEqual(logins, [[host.address, ' 新的口令 ', '电脑']])
  form.edit(host)
  form.change('https://mac.test/#token=updated')
  form.submit()
  assert.deepEqual(logins.at(-1), [host.address, 'updated', '电脑'])
  assert.equal(saves.length, 1)
  form.edit({})
  assert.equal(form.renameOnly(), false)
})

test('逐字符输入完整链接时先保留参数，提交时拆分并确认 HTTP 地址', () => {
  for (const separator of ['?', '#']) {
    const form = new Access()
    const login = []
    let dialog
    form.w = { hosts: [], login: (...args) => login.push(args), show: assert.fail, error: assert.fail }
    form.getUIContext = () => ({ showAlertDialog: options => { dialog = options } })
    const root = 'http://127.0.0.1:3210'
    const link = root + '/' + separator + 'token=123%2B%E4%B8%AD%252B'
    for (const ch of link) form.change(form.address + ch)
    assert.equal(form.address, link)
    assert.equal(form.hasParams(), true)
    form.submit()
    assert.equal(form.address, root)
    assert.equal(form.hasParams(), false)
    assert.equal(form.password, '123+中%2B')
    assert.equal(login.length, 0)
    assert.ok(dialog.message.startsWith(root + '\n'))
    assert.doesNotMatch(dialog.message, /token|123/)
    dialog.secondaryButton.action()
    assert.deepEqual(login, [[root, '123+中%2B', '']])
  }
})

test('整段粘贴与手动口令分开处理，改地址、删分隔符或粘贴无效链接不残留口令', () => {
  const form = new Access()
  const warnings = []
  const login = []
  form.w = { hosts: [], login: (...args) => login.push(args), show: text => warnings.push(text), error: assert.fail }
  assert.ok(form.splitLink('https://A:443/#token=secret%2B'))
  assert.equal(form.address, 'https://a')
  assert.equal(form.password, 'secret+')
  form.change('https://b')
  assert.equal(form.password, '')
  form.password = ' %2B '
  form.submit()
  assert.deepEqual(login, [['https://b', ' %2B ', '']])
  form.change('https://b?token=secret')
  form.change('https://b:9443?token=secret')
  assert.equal(form.address, 'https://b:9443')
  assert.equal(form.password, '')
  form.change('https://b:9443?token=secret')
  form.change('https://b:9443token=secret')
  assert.equal(form.address, 'https://b:9443')
  form.change('https://b:9443?token=secret#page')
  form.change('https://b:9443token=secret#page')
  assert.equal(form.address, 'https://b:9443')
  assert.equal(form.splitLink('https://b#token=secret%'), false)
  assert.equal(form.address, '')
  assert.equal(form.password, '')
  assert.equal(warnings.length, 1)
  assert.doesNotMatch(warnings[0], /secret/)
})

test('登录链接仅解码一次，规范化主机并剥离秘密', () => {
  const token = '  中文口令 &+?#%= /2026  '
  const query = new URLSearchParams({ token }).toString()
  for (const path of ['/#', '/index.html?', '/?other=1#']) {
    assert.deepEqual(parseConnection('http://Lan.LOCAL:3210' + path + query, '旧口令'),
      { address: 'http://lan.local:3210', token })
  }
  assert.deepEqual(parseConnection('https://[2001:db8::1]:443/#token=%252B'),
    { address: 'https://[2001:db8::1]', token: '%2B' })
  assert.deepEqual(parseConnection(' HTTP://HOST:80/ ', ' 密码 '), { address: 'http://host', token: ' 密码 ' })
})

test('拒绝重复、空、非法编码的口令和具有歧义的主机', () => {
  for (const input of ['http://host/#token=', 'https://host?token=a&token=b', 'http://host?token=a#token=b',
    'ftp://host', 'https://user:pass@host', 'https://host/path', 'https://host#token=%FF', 'http://host:65536',
    'https://host\\@other', 'https://host:0', 'https://%68ost', 'https://host#token=' + 'a'.repeat(513)]) {
    assert.throws(() => parseConnection(input), RemoteError)
  }
})

test('时间线保留长整型编号和原始文本，非布尔权限不启用', () => {
  const message = '示例 "9876543210123456789" \\\\ "abc"'
  const item = parseRow('{"id":9876543210123456789,"min":-9223372036854775808,"safe":9007199254740991,' +
    '"limit":1.0000000000000000e+2,"active":"false","items":[{},null,2],"message":' + JSON.stringify(message) + '}')
  assert.equal(str(item, 'id'), '9876543210123456789')
  assert.equal(str(item, 'min'), '-9223372036854775808')
  assert.equal(num(item, 'safe'), Number.MAX_SAFE_INTEGER)
  assert.equal(num(item, 'limit'), 100)
  assert.equal(flag(item, 'active'), false)
  assert.deepEqual(rows(item, 'items'), [{}])
  assert.deepEqual(obj(item, 'items'), {})
  assert.equal(str(item, 'message'), message)
  for (const raw of ['null', 'true', '[]', '0', '<html>网关</html>']) {
    assert.throws(() => parseRow(raw), RemoteError)
  }
})

test('支持 CR、LF、CRLF、注释心跳、跨行数据和逐字符拆分', () => {
  const events = []
  const parser = new EventParser(false, row => events.push(row))
  const data = ':keep-alive\r\ndata: {"kind":\r\ndata: "status"}\r\n\r\n' +
    'data:bad\n\ndata:{"kind":"resync"}\r\rdata: {"incomplete":true}\n'
  for (const char of data) parser.feed(char)
  assert.deepEqual(events, [{ kind: 'status' }, { kind: 'resync' }])
  assert.throws(() => new EventParser(true, () => {}).feed('data:bad\n\n'), /Dot/)
})

const token = 'q'.repeat(43)
const cookie = 'codex_remote_session=' + token
const authHeaders = { 'set-cookie': ['third_party=ignored', cookie + '; HttpOnly; SameSite=Strict; Path=/; Max-Age=43200'] }
function reply(data, statusCode = 200, headers = {}) {
  return { statusCode, headers, toString: () => JSON.stringify(data) }
}

// 仅模拟原生 I/O 边界，正文和响应验证、权限分支、SSE 解析、取消逻辑均运行真实代码。
function transport(loginHeaders = authHeaders) {
  const sessions = []
  rcp.createSession = () => {
    const session = {
      calls: [],
      fetch(request) {
        session.calls.push(request)
        if (request.url.endsWith('/api/login')) return Promise.resolve(reply({ ok: true }, 200, loginHeaders))
        return new Promise((resolve, reject) => {
          session.resolve = resolve
          session.reject = reject
        })
      },
      cancel() { session.cancelled = true; session.reject?.(new Error('已取消')) },
      close() { session.closed = true }
    }
    sessions.push(session)
    return session
  }
  return sessions
}

test('只向本主机回传会话 Cookie，禁止重定向，失败后不自动重发', async () => {
  const sessions = transport()
  const client = new Remote('http://host:3210/#token=redacted')
  await client.json('/api/login', { password: 'secret' })
  const session = sessions[0]
  assert.equal(session.calls[0].url, 'http://host:3210/api/login')
  assert.equal(session.calls[0].configuration.transfer.autoRedirect, false)
  assert.deepEqual(JSON.parse(session.calls[0].content), { password: 'secret' })
  assert.equal(client.cookieHeader(), cookie)
  await assert.rejects(client.json('//foreign/api/request'), RemoteError)
  const sending = client.json('/api/threads/a/send', { operationId: 'a', text: '继续' })
  assert.equal(session.calls[1].headers.Cookie, cookie)
  assert.equal(session.calls[1].configuration.transfer.autoRedirect, false)
  session.reject(new Error('不能传递给界面的错误内容'))
  await assert.rejects(sending, e => e.status === 0 && !e.message.includes('错误内容'))
  assert.equal(session.calls.length, 2)
  const pending = client.json('/api/operations/a')
  session.resolve(reply({ error: { message: '还未确认' }, code: 'RESULT_UNKNOWN' }, 409))
  await assert.rejects(pending, e => e.status === 409 && e.code === 'RESULT_UNKNOWN' && e.message === '还未确认')
  const logout = client.json('/api/logout', {})
  session.resolve(reply({ ok: true }))
  await logout
  assert.throws(() => client.cookieHeader(), RemoteError)
  client.close()
  assert.ok(session.closed)
})

test('旧登录请求在关闭后返回时无法恢复原会话，拒绝 HTTP 使用 Secure 会话', async () => {
  const sessions = transport()
  const old = new Remote('http://host')
  const login = old.json('/api/login', { password: 'secret' })
  old.close()
  await assert.rejects(login, RemoteError)
  assert.throws(() => old.cookieHeader(), RemoteError)
  const next = new Remote('http://host')
  sessions[1].fetch = async () => reply({ ok: true }, 200, { 'set-cookie': cookie + '; Secure' })
  await assert.rejects(next.json('/api/login', { password: 'secret' }), /HTTPS/)
  assert.throws(() => next.cookieHeader(), RemoteError)
  next.close()
})

test('主流和 Dot 独立释放，UTF-8 汉字可切成单字节，主动停止屏蔽旧帧', async () => {
  const sessions = transport()
  const client = new Remote('https://test.local')
  await client.json('/api/login', { password: 'secret' })
  const main = [], dot = [], ends = []
  client.events(event => main.push(event), e => ends.push(e))
  client.events(event => dot.push(event), e => ends.push(e), true)
  const mainRequest = sessions[1].calls[0]
  const dotRequest = sessions[2].calls[0]
  assert.equal(mainRequest.url, 'https://test.local/api/events?view=timeline')
  assert.equal(dotRequest.url, 'https://test.local/api/dot/events')
  for (const request of [mainRequest, dotRequest]) {
    assert.equal(request.headers.Cookie, cookie)
    assert.equal(request.configuration.transfer.autoRedirect, false)
    request.configuration.tracing.httpEventsHandler.onHeaderReceive({ 'content-type': 'text/event-stream; charset=utf-8' })
  }
  const data = new TextEncoder().encode(':ping\r\ndata: {"text":"中文🙂"}\r\n\r\n')
  for (const byte of data) mainRequest.destination(new Uint8Array([byte]).buffer)
  dotRequest.destination(data.buffer)
  client.stopEvents(true)
  dotRequest.destination(data.buffer)
  mainRequest.destination(data.buffer)
  assert.deepEqual(main, [{ text: '中文🙂' }, { text: '中文🙂' }])
  assert.deepEqual(dot, [{ text: '中文🙂' }])
  assert.ok(!sessions[1].closed && sessions[2].closed)
  client.close()
  await Promise.resolve()
  assert.equal(ends.length, 0)
})

test('响应头允许任意大小写和多值，早到的大快照需完整消费且仅消费一次', async () => {
  const sessions = transport({ 'SET-COOKIE': ['other=ignore', cookie] })
  const client = new Remote('https://host')
  await client.json('/api/login', { password: 'secret' })
  assert.equal(client.cookieHeader(), cookie)
  const feed = []
  client.events(event => feed.push(event), () => assert.fail('意外断流'))
  const request = sessions[1].calls[0]
  const snapshot = { text: '中🙂'.repeat(8300) }
  const data = new TextEncoder().encode('data: ' + JSON.stringify(snapshot) + '\n\n')
  request.destination(data.subarray(0, 56013).slice().buffer)
  assert.equal(feed.length, 0)
  const headers = request.configuration.tracing.httpEventsHandler
  headers.onHeaderReceive({ 'CONTENT-TYPE': ['Text/Event-stream; charset=utf-8'] })
  request.destination(data.subarray(56013).slice().buffer)
  headers.onHeaderReceive({ 'content-type': 'text/event-stream' })
  assert.deepEqual(feed, [snapshot])
  client.close()
})

test('Dot 请求被拒绝时只报告受控的 HTTP 错误，重连前释放原生资源', async () => {
  const sessions = transport()
  const client = new Remote('http://host')
  await client.json('/api/login', { password: 'secret' })
  const error = new Promise(resolve => client.events(() => assert.fail('没有事件'), resolve, true))
  const stream = sessions[1]
  const request = stream.calls[0]
  request.configuration.tracing.httpEventsHandler.onHeaderReceive({ 'content-type': 'application/json' })
  request.destination(new TextEncoder().encode('{"error":"Dot 已关闭","code":"DENIED"}').buffer)
  stream.resolve(reply({}, 403))
  const result = await error
  assert.equal(result.status, 403)
  assert.equal(result.message, 'Dot 已关闭')
  assert.ok(stream.closed)
  client.close()
})

test('Dot 与主机按 Unicode 标量计数，拒绝控制字符和终端补全前缀', () => {
  for (const draft of ['', '   ', '\r问', 'hi\t', '\x1B', '\x90', ' !echo', ' /help', '去找 @user',
    '最后一个词 $x', '🙂'.repeat(1001)]) assert.ok(validateDot(draft))
  for (const draft of ['a@b.com', '🙂'.repeat(1000), '  早安\r\n今天如何？  ', '@能在句中 提及', '正文！']) {
    assert.equal(validateDot(draft), '')
  }
})

function fixtureDot(t) {
  const mock = {
    sent: [],
    preview: [],
    dotPreview() { return this.preview },
    saveDotPreview(messages) { this.preview = messages },
    clearDotPreview() { this.preview = [] },
    events(frame, end, dot) {
      assert.equal(dot, true)
      this.frame = frame
      this.end = end
    },
    stopEvents(dot) { assert.equal(dot, true) },
    async json(path, body) {
      this.sent.push({ path, body })
      return new Promise((resolve, reject) => {
        this.resolve = resolve
        this.reject = reject
      })
    }
  }
  const session = new DotSession(mock, next => { mock.view = next })
  t.after(() => session.dispose())
  session.refresh()
  return { session, mock }
}

const ready = { kind: 'loading', lease: 'lease-1', canSend: true }
const snapshot = { kind: 'snapshot', messages: [{ speaker: 'Dot', mine: false, time: '12:34', text: '你好！' }] }

// 直接使用真实 Remote、DotSession 和流解析器，只在最外层注入虚拟 HTTP 帧。
function openDot(t, client, sessions) {
  const panel = {}
  panel.session = new DotSession(client, view => { panel.view = view })
  t.after(() => panel.session.dispose())
  panel.refresh = () => {
    panel.session.refresh()
    const request = sessions.at(-1).calls[0]
    request.configuration.tracing.httpEventsHandler.onHeaderReceive({ 'Content-Type': 'text/event-stream' })
    panel.frame = value => request.destination(new TextEncoder().encode('data: ' + JSON.stringify(value) + '\n\n').buffer)
  }
  panel.refresh()
  return panel
}

test('Dot 仅前台重开和刷新时显示上一屏，租约与预览均不能单独解锁发送', async t => {
  const sessions = transport()
  const client = new Remote('https://host')
  t.after(() => client.close())
  await client.json('/api/login', { password: 'secret' })
  const first = openDot(t, client, sessions)
  first.frame(ready)
  first.frame({ kind: 'snapshot', messages: [{ ...snapshot.messages[0], lease: '不缓存', extra: { draft: '不缓存' } }] })
  first.view.messages[0].text = '旧页面不应影响缓存'
  first.session.dispose()
  first.frame({ kind: 'snapshot', messages: [] })
  const next = openDot(t, client, sessions)
  assert.deepEqual(next.view.messages, snapshot.messages)
  assert.equal(next.view.live, false)
  assert.equal(next.view.leased, false)
  next.frame(ready)
  assert.equal(next.view.leased, true)
  await next.session.send('尚未同步', true)
  assert.equal(sessions[0].calls.length, 1)
  const cachedRevision = next.view.revision
  next.frame({ kind: 'snapshot', messages: [{ ...snapshot.messages[0], text: '新内容' }] })
  assert.ok(next.view.live)
  assert.ok(next.view.revision > cachedRevision)
  next.refresh()
  assert.equal(next.view.messages[0].text, '新内容')
  assert.equal(next.view.live, false)
  next.frame({ kind: 'snapshot', messages: [] })
  assert.equal(next.view.live, true)
  assert.equal(next.view.messages.length, 0)
  assert.equal(client.dotPreview().length, 0)
  next.frame(snapshot)
  assert.deepEqual(client.dotPreview(), snapshot.messages)
  next.frame({ kind: 'snapshot', messages: [{ text: '缺字段' }] })
  assert.equal(next.view.messages.length, 0)
  assert.equal(client.dotPreview().length, 0)
})

test('Dot 预览按登录实例隔离，退后台、断线、重登、注销和关闭时失效', async t => {
  const sessions = transport()
  const client = new Remote('https://host')
  t.after(() => client.close())
  await client.json('/api/login', { password: 'secret' })
  const panel = openDot(t, client, sessions)
  panel.frame(snapshot)
  const another = new Remote('https://host')
  await another.json('/api/login', { password: 'secret' })
  assert.deepEqual(another.dotPreview(), [])
  another.close()
  client.clearDotPreview()
  panel.frame(snapshot)
  assert.deepEqual(client.dotPreview(), [])
  panel.refresh()
  panel.frame(snapshot)
  sessions.at(-1).reject(new Error('中断'))
  await Promise.resolve()
  assert.deepEqual(client.dotPreview(), [])
  assert.deepEqual(panel.view.messages, [])
  panel.refresh()
  panel.frame(snapshot)
  await client.json('/api/login', { password: 'new' })
  assert.deepEqual(client.dotPreview(), [])
  panel.refresh()
  panel.frame(snapshot)
  const logout = client.json('/api/logout', {})
  assert.deepEqual(client.dotPreview(), [])
  sessions[0].resolve(reply({ ok: true }))
  await logout
  await client.json('/api/login', { password: 'new' })
  panel.refresh()
  panel.frame(snapshot)
  client.close()
  panel.frame(snapshot)
  assert.deepEqual(client.dotPreview(), [])
})

test('Dot 需要主机和租约同时允许发送，且必须等待快照', async t => {
  const { mock, session } = fixtureDot(t)
  mock.frame(ready)
  await session.send('问候', true)
  mock.frame(snapshot)
  await session.send('问候', false)
  session.refresh()
  mock.frame({ kind: 'loading', lease: 'lease-2' })
  mock.frame(snapshot)
  await session.send('问候', true)
  assert.equal(mock.sent.length, 0)
  assert.equal(mock.view.messages.length, 1)
  mock.frame({ kind: 'snapshot', messages: [] })
  assert.equal(mock.view.messages.length, 0)
  mock.frame(snapshot)
  mock.frame({ kind: 'snapshot', messages: [{ speaker: 'bad' }] })
  assert.equal(mock.view.live, false)
  assert.equal(mock.view.messages.length, 0)
  assert.match(mock.view.error, /刷新/)
})

test('Dot 双击只提交一次，错号回执拦截重复发送，核对不会重发', async t => {
  const { mock, session } = fixtureDot(t)
  mock.frame(ready)
  mock.frame(snapshot)
  const sending = session.send('  早安\r\n今天如何？  ', true)
  await session.send('重复', true)
  session.refresh()
  assert.ok(mock.view.sending)
  assert.equal(mock.sent.length, 1)
  const request = mock.sent[0]
  assert.equal(request.path, '/api/dot/send')
  assert.equal(request.body.text, '早安\n今天如何？')
  assert.equal(request.body.lease, 'lease-1')
  assert.match(request.body.requestId, /^[a-f0-9-]{36}$/)
  mock.resolve({ ok: true, requestId: '另一次', status: 'echoed' })
  await sending
  assert.ok(mock.view.unknown)
  await session.send('再点', true)
  session.refresh()
  session.acknowledge()
  assert.ok(mock.view.unknown)
  mock.frame({ ...ready, lease: 'lease-2' })
  mock.frame(snapshot)
  session.acknowledge()
  assert.equal(mock.view.unknown, false)
  assert.equal(mock.sent.length, 1)
  const next = session.send('下一条', true)
  assert.notEqual(mock.sent[1].body.requestId, request.body.requestId)
  mock.resolve({ ok: true, requestId: mock.sent[1].body.requestId, status: 'echoed' })
  await next
  assert.equal(mock.view.messages.length, 1)
  assert.equal(mock.view.unknown, false)
})

test('Dot 旧流与迟到 POST 不得污染新租约，未提交证明仅接受同一请求编号', async t => {
  const { mock, session } = fixtureDot(t)
  mock.frame(ready)
  mock.frame(snapshot)
  const stale = mock.frame
  const send = session.send('一条', true)
  mock.frame({ kind: 'error', message: '已取消', notSubmittedRequestId: '无关编号' })
  assert.equal(mock.view.unknown, true)
  assert.equal(mock.view.messages.length, 0)
  session.refresh()
  stale(snapshot)
  assert.equal(mock.view.live, false)
  mock.reject(new RemoteError('对旧连接的回执', 409))
  await send
  assert.equal(mock.view.rejection, '')
  mock.frame({ ...ready, lease: 'lease-2' })
  mock.frame(snapshot)
  session.acknowledge()
  const again = session.send('另一条', true)
  mock.frame({ kind: 'error', message: '确认未提交', notSubmittedRequestId: mock.sent[1].body.requestId })
  mock.reject(new Error())
  await again
  assert.equal(mock.view.unknown, false)
  assert.equal(mock.view.error, '确认未提交')
})

test('Dot 每 20 秒续租，离开后不再访问私有流', async t => {
  t.mock.timers.enable({ apis: ['setInterval'] })
  const { mock, session } = fixtureDot(t)
  mock.frame(ready)
  mock.frame(snapshot)
  t.mock.timers.tick(20000)
  assert.deepEqual(mock.sent, [{ path: '/api/dot/keepalive', body: { lease: 'lease-1' } }])
  mock.resolve({ ok: true })
  await Promise.resolve()
  session.dispose()
  t.mock.timers.tick(60000)
  assert.equal(mock.sent.length, 1)
})

test('系统拒绝明文传输时提示 HTTPS，提示中不能带有原始地址和口令', async () => {
  const sessions = transport()
  const client = new Remote('http://host:3210')
  sessions[0].fetch = async () => { throw Object.assign(new Error('private address'), { code: 1007900201 }) }
  await assert.rejects(client.json('/api/login', { password: 'secret' }),
    error => error.message.includes('HTTPS') && !error.message.includes('private') && !error.message.includes('secret'))
  client.close()
})
