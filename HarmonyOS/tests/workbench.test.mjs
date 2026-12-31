// 运行客户端实际 Workbench、Timeline 及协议代码。只替换依赖手机系统的边界，不访问真实
// 主机、不发送真实审批。事件、HTTP 返回顺序和计时器由测试控制，用于取证并发与恢复场景。
import test from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { stripTypeScriptTypes } from 'node:module'
import { randomUUID } from 'node:crypto'

const source = ['network/Protocol', 'services/Timeline', 'services/Questions', 'services/Projects', 'services/SessionOptions', 'services/Workbench']
  .map(name => readFileSync(new URL('../entry/src/main/ets/' + name + '.ets', import.meta.url), 'utf8'))
  .join('\n')
  .replace(/^import .* from .*$/gm, '').replace(/^@Observed\s*$/gm, '').replace(/^export /gm, '')
const load = new Function('Remote', 'Vault', 'Attachments', 'util', 'setTimeout', 'clearTimeout',
  stripTypeScriptTypes(source) + '\nreturn { Workbench, Timeline, timeLabel, directoryName, parentDirectory, RemoteError, decisions, finalPlan, settingsOf, changeModel, effortOptions, reviewerLabel, changedSettings, modelChoices, displayModel, sessionPage, previousSessionPage, sessionModel, fastSelected }')
const flush = () => new Promise(resolve => setImmediate(resolve))
function delayed() {
  let resolve, reject
  const promise = new Promise((yes, no) => { resolve = yes; reject = no })
  return { promise, resolve, reject }
}

const A = 'http://a.test:3210'
const B = 'http://b.test:3210'
const thread = id => ({
  id, title: '会话 ' + id, managed: true, controlTarget: 'shared',
  capabilities: { send: true, steer: true, approvals: true, interrupt: true },
  status: 'idle', activeTurnId: null, settings: { mode: 'default' }
})
const turn = (id, items = []) => ({ id, status: 'completed', itemsView: 'timeline', items })
const detail = (id, turns = [turn('initial')], requests = []) => ({ thread: thread(id), turns, requests })
const approval = () => ({
  id: '9:701', threadId: 'one', turnId: 'initial', status: 'pending',
  method: 'item/commandExecution/requestApproval',
  params: { command: ['fixture'], availableDecisions: ['accept', 'cancel'] }
})
const query = { id: 'question', type: 'agentMessage', delivery: 'async', text: '用哪种方式？',
  questions: [{ title: '选择', options: ['甲', '乙'] }] }
const route = '/api/threads/one?view=timeline'
const send = '/api/threads/one/send'
const respond = '/api/requests/9%3A701/respond'

function laboratory() {
  const records = new Map()
  const settings = new Map()
  const tokens = new Map()
  const requests = []
  const clients = []
  const tasks = new Map()
  const hooks = new Map()
  const releases = []
  let sequence = 0
  let now = 0
  function timer(callback, delay) {
    const id = ++sequence
    tasks.set(id, { at: now + delay, callback })
    return id
  }
  async function advance(delay) {
    const end = now + delay
    while (true) {
      const next = [...tasks].filter(([, entry]) => entry.at <= end).sort((a, b) => a[1].at - b[1].at)[0]
      if (!next) break
      now = next[1].at
      tasks.delete(next[0])
      next[1].callback()
      await flush()
    }
    now = end
  }
  const key = (scope, name) => JSON.stringify([scope, name])
  const stored = (scope, name) => structuredClone(records.get(key(scope, name)) ?? {})
  // 异步任务重启时共用“磁盘”，每次读写都复制快照，不能依赖工作台对象引用存活。
  class Vault {
    async open() {}
    setting(name) { return settings.get(name) ?? '' }
    async configure(name, value) {
      if (hooks.has('configure:' + name)) await hooks.get('configure:' + name)(value)
      settings.set(name, value)
    }
    async remember(host, token) { tokens.set(host.id, token) }
    async token(host) { return tokens.get(host.id) ?? '' }
    async forget(host) { tokens.delete(host.id) }
    async read(scope, name) {
      const record = stored(scope, name)
      if (hooks.has('read:' + name)) await hooks.get('read:' + name)(scope)
      return record
    }
    async write(scope, name, value) {
      const copy = structuredClone(value)
      if (hooks.has('save:' + name)) await hooks.get('save:' + name)(scope, copy)
      records.set(key(scope, name), copy)
    }
  }
  class Attachments {
    cancel() {}
    async pick() { return [{ id: 'a'.repeat(32), size: 3, name: 'x.md' }] }
    async release(rows) { releases.push(...rows) }
    async upload(client, id, files) { return files.map(file => file.id) }
  }
  class Remote {
    constructor(address) {
      this.address = address
      clients.push(this)
    }
    events(receive, end) {
      this.receive = receive
      this.end = end
    }
    clearDotPreview() { this.clearedDot = (this.clearedDot || 0) + 1 }
    stopEvents(dot) {
      if (!dot) this.receive = undefined
    }
    close() { this.closed = true; this.stopEvents(false) }
    status(connected = true) { this.receive({ kind: 'status', data: { connected } }) }
    ready() { this.status(); this.receive({ kind: 'resync' }) }
    protocol(method, fields) {
      this.receive({ kind: 'protocol', method, params: { threadId: 'one', ...fields } })
    }
    async json(path, body) {
      const entry = { path, address: this.address, body: structuredClone(body) }
      requests.push(entry)
      if (hooks.has(path)) return hooks.get(path)(entry)
      if (path === '/api/login' || path === '/api/logout') return { ok: true }
      if (path === '/api/status') return { connected: true, hostName: this.address }
      if (path === '/api/projects') return { data: [] }
      if (path === '/api/session-options') return { models: [] }
      if (path.startsWith('/api/threads?')) return { data: [thread('one'), thread('two')] }
      const match = /^\/api\/threads\/([A-Za-z0-9-]+)\?view=timeline$/.exec(path)
      if (match) return detail(match[1])
      if (path === send) return { turnId: 'started' }
      if (path === respond) return { status: 'resolved' }
      if (path.endsWith('/execute-plan')) return { turnId: 'plan-run' }
      throw new Error('未配置的测试请求 ' + path)
    }
  }
  // HarmonyOS 的单参数 encodeInto 直接返回字节数组，Node 的同名函数则要求另传目标缓冲区。
  const app = load(Remote, Vault, Attachments, {
    generateRandomUUID: randomUUID,
    TextEncoder: class { encodeInto(text) { return new TextEncoder().encode(text) } }
  }, timer, id => tasks.delete(id))
  const calls = path => requests.filter(entry => entry.path === path)
  async function connect(expectReady = true) {
    const w = new app.Workbench()
    await w.init({})
    if (!w.api) await w.login(A + '/#token=fake-token', '', '')
    await flush()
    assert.equal(w.address(), A)
    assert.equal(w.connected(), false, '必须等实时流就绪才能发消息')
    w.api.ready()
    await w.openChat(w.threads[0])
    await flush()
    await advance(600)
    assert.equal(w.id(), 'one')
    assert.equal(w.canCompose(), expectReady)
    return w
  }
  return { ...app, connect, advance, clients, hooks, calls, stored, tokens, settings, releases, requests }
}

test('先认证再读取会话，SSE 中文增量不重复，旧轮完成或跨会话事件不覆盖当前轮', async () => {
  const env = laboratory()
  const w = await env.connect()
  assert.deepEqual(env.calls('/api/login')[0].body, { password: 'fake-token' })
  assert.deepEqual(w.threads.map(r => r.id), ['one', 'two'])
  const api = w.api
  const args = { turnId: 'active', itemId: 'assistant' }
  api.protocol('item/agentMessage/delta', { ...args, delta: '先' })
  api.protocol('turn/started', { turn: { id: 'active', status: 'inProgress', items: [] } })
  api.protocol('item/agentMessage/delta', { ...args, delta: '后🙂' })
  api.protocol('item/agentMessage/delta', { ...args, threadId: 'two', delta: '不应显示' })
  assert.equal(w.turns.at(-1).items[0].text, '先后🙂')
  api.protocol('turn/completed', { turn: turn('initial') })
  assert.equal(w.selected.activeTurnId, 'active')
  const item = { id: 'assistant', type: 'agentMessage', text: '先后🙂', status: 'completed' }
  api.protocol('item/completed', { turnId: 'active', item })
  api.protocol('item/agentMessage/delta', { ...args, delta: '迟到' })
  api.protocol('turn/completed', { turn: turn('active', [item]) })
  assert.deepEqual(w.turns.at(-1).items, [item])
  assert.ok(!w.selected.activeTurnId)
})

test('历史请求后返回时保留在途期间的新文字，历史翻页按编号去重', async () => {
  const env = laboratory()
  const w = await env.connect()
  const wait = delayed()
  env.hooks.set(route, () => wait.promise)
  const fetch = w.detail()
  w.api.protocol('item/agentMessage/delta', { turnId: 'live', itemId: 'a', delta: '收到新事件' })
  wait.resolve({ ...detail('one'), nextCursor: 'before+token' })
  await fetch
  assert.equal(w.turns.at(-1).items[0].text, '收到新事件')
  env.hooks.set('/api/threads/one/turns?view=timeline&cursor=before%2Btoken',
    () => ({ data: [turn('first'), turn('initial')], nextCursor: null }))
  await w.older()
  assert.deepEqual(w.turns.map(t => t.id), ['first', 'initial', 'live'])
})

test('迟到的详情和旧主机事件不会跨会话展示，切换失败保留原主机', async () => {
  const env = laboratory()
  const w = await env.connect()
  const wait = delayed()
  env.hooks.set(route, () => wait.promise)
  const late = w.detail()
  await w.openChat(thread('two'))
  await flush()
  wait.resolve(detail('one', [turn('from-one')]))
  await late
  assert.equal(w.id(), 'two')
  assert.equal(w.turns[0].id, 'initial')
  const original = w.api
  const stale = original.receive
  env.hooks.set('/api/login', () => { throw new env.RemoteError('拒绝', 401) })
  await w.login(B, 'not-ok', '乙')
  assert.equal(w.api, original)
  assert.equal(w.id(), 'two')
  env.hooks.delete('/api/login')
  await w.login(B, 'good', '乙')
  assert.ok(original.closed)
  assert.equal(w.address(), B)
  assert.equal(w.id(), '')
  stale({ kind: 'status', data: { connected: true } })
  assert.equal(w.connected(), false)
})

test('冷启动读取已保存主机时切后台，只在重回前台后恢复登录一次', async () => {
  const env = laboratory()
  await env.connect()
  const restarted = new env.Workbench()
  const waiting = delayed()
  env.hooks.set('read:hosts', () => waiting.promise)
  const loading = restarted.init({})
  await flush()
  restarted.foreground(false)
  waiting.resolve()
  await loading
  assert.equal(env.calls('/api/login').length, 1)
  assert.equal(restarted.api, undefined)
  assert.equal(restarted.starting, true)
  restarted.foreground(true)
  restarted.foreground(true)
  await flush()
  assert.equal(env.calls('/api/login').length, 2)
  assert.equal(restarted.address(), A)
  assert.equal(restarted.starting, false)
})

test('撤回同意立即断网，不发注销、不再自动登录，保留本机主机、口令和草稿', async () => {
  const env = laboratory()
  const w = await env.connect()
  const client = w.api
  const host = w.host
  const calls = env.requests.length
  w.changeText('撤回前尚未发送的内容')
  const saved = w.withdrawPrivacy()
  assert.equal(client.closed, true)
  assert.equal(client.receive, undefined)
  assert.equal(w.api, undefined)
  assert.equal(w.visible, false)
  await saved
  w.foreground(true)
  await w.switchHost(host)
  await env.advance(10000)
  assert.equal(env.settings.get('last'), '')
  assert.equal(env.stored(A, 'draft/one').text, '撤回前尚未发送的内容')
  assert.equal(env.tokens.get(host.id), 'fake-token')
  const next = new env.Workbench()
  await next.init({})
  assert.deepEqual(next.hosts, [host])
  assert.equal(next.api, undefined)
  assert.equal(env.requests.length, calls)
})

test('撤回时关闭在途登录，关闭自动连接写入失败仍保持断网并可重试', async () => {
  const env = laboratory()
  const w = await env.connect()
  const client = w.api
  const deferred = delayed()
  env.hooks.set('/api/login', () => deferred.promise)
  const pending = w.login(B, 'token-B', '测试主机')
  const candidate = env.clients.at(-1)
  const calls = env.requests.length
  env.hooks.set('configure:last', () => { throw new Error('存储失败') })
  await assert.rejects(w.withdrawPrivacy(), /存储失败/)
  assert.equal(client.closed, true)
  assert.equal(candidate.closed, true)
  w.foreground(true)
  deferred.resolve({ ok: true })
  await pending
  env.hooks.delete('configure:last')
  await w.withdrawPrivacy()
  await env.advance(10000)
  assert.equal(w.api, undefined)
  assert.equal(env.settings.get('last'), '')
  assert.equal(env.requests.length, calls)
})

test('草稿按主机与会话隔离，退出禁用自动登录但保留主机，删除仅清除对应凭据', async () => {
  const env = laboratory()
  const w = await env.connect()
  w.changeText('甲的草稿')
  await w.pick(false)
  await w.openChat(thread('two'))
  await flush()
  assert.equal(w.draft, '')
  await w.login(B, 'token-B', '乙')
  w.api.ready()
  await w.openChat(thread('one'))
  await flush()
  assert.equal(w.draft, '')
  assert.equal(w.attachments.length, 0)
  const a = w.hosts.find(host => host.address === A)
  const b = w.hosts.find(host => host.address === B)
  await w.switchHost(a)
  w.api.ready()
  await w.openChat(thread('one'))
  assert.equal(w.draft, '甲的草稿')
  assert.equal(w.attachments[0].name, 'x.md')
  assert.ok(!JSON.stringify(env.stored('device', 'hosts')).includes('fake-token'))
  await w.logout()
  assert.equal(env.settings.get('last'), '')
  assert.equal(env.tokens.size, 2)
  await w.remove(b)
  assert.equal(env.tokens.get(a.id), 'fake-token')
  assert.equal(env.tokens.has(b.id), false)
  assert.deepEqual(env.stored('device', 'hosts').data, [a])
})

test('消息写入先持久化操作编号，双击只发送一次，确认成功才释放附件', async () => {
  const env = laboratory()
  const w = await env.connect()
  const wait = delayed()
  env.hooks.set(send, () => wait.promise)
  w.changeText('发送一条')
  await w.pick(false)
  const first = w.send()
  await w.send()
  await flush()
  assert.equal(env.calls(send).length, 1)
  const body = env.calls(send)[0].body
  assert.equal(body.text, '发送一条')
  assert.equal(body.expectedControlTarget, 'shared')
  assert.deepEqual(body.attachments, ['a'.repeat(32)])
  assert.equal(env.stored(A, 'operations').data[0].id, body.operationId)
  assert.equal(env.releases.length, 0)
  wait.resolve({ turnId: 'started' })
  await first
  assert.equal(w.draft, '')
  assert.deepEqual(w.attachments, [])
  assert.equal(env.releases[0].id, body.attachments[0])
  w.changeText('追加要求')
  await w.send()
  assert.equal(env.calls(send)[1].body.expectedTurnId, 'started')
})

test('台账写盘失败不发请求，明确拒绝不丢草稿', async () => {
  const env = laboratory()
  const w = await env.connect()
  w.changeText('还未发送')
  env.hooks.set('save:operations', () => { throw new Error('磁盘已满') })
  await w.send()
  assert.equal(env.calls(send).length, 0)
  assert.deepEqual(w.pending, [])
  env.hooks.delete('save:operations')
  env.hooks.set(send, () => { throw new env.RemoteError('当前轮次已更新', 409) })
  await w.send()
  assert.equal(w.draft, '还未发送')
  assert.equal(env.calls(send).length, 1)
  assert.equal(w.pending.length, 0)
})

test('写请求回执丢失，应用重启只允许查原编号，不自动重发', async () => {
  const env = laboratory()
  const w = await env.connect()
  w.changeText('结果待确认')
  env.hooks.set(send, () => { throw new env.RemoteError('超时') })
  await w.send()
  const operation = env.calls(send)[0].body.operationId
  assert.equal(w.canCompose(), false)
  w.foreground(false)
  const restored = await env.connect(false)
  assert.equal(restored.pending[0].id, operation)
  assert.equal(restored.draft, '结果待确认')
  assert.equal(restored.canCompose(), false)
  await restored.send()
  env.hooks.set('/api/operations/' + operation, () => ({ status: 'succeeded' }))
  await restored.check(restored.pending[0])
  assert.equal(restored.draft, '')
  assert.deepEqual(restored.pending, [])
  assert.equal(env.calls(send).length, 1)
})

test('掉线期间暂停发送，回到前台并取得最新快照后才能继续', async () => {
  const env = laboratory()
  const w = await env.connect()
  const stale = w.api.receive
  w.changeText('离线草稿')
  w.api.end(new Error('断开'))
  assert.equal(w.canCompose(), false)
  stale({ kind: 'status', data: { connected: true } })
  assert.equal(w.connected(), false)
  await w.send()
  assert.equal(env.calls(send).length, 0)
  await env.advance(4000)
  const wait = delayed()
  env.hooks.set(route, () => wait.promise)
  w.api.ready()
  await env.advance(200)
  assert.equal(w.canCompose(), false)
  wait.resolve(detail('one', [turn('desktop')]))
  await flush()
  assert.equal(w.canCompose(), true)
  assert.equal(w.turns[0].id, 'desktop')
  w.foreground(false)
  assert.equal(w.connected(), false)
  assert.equal(env.stored(A, 'draft/one').text, '离线草稿')
  w.foreground(true)
  w.api.ready()
  await flush()
  await env.advance(700)
  assert.equal(w.canCompose(), true)
  assert.equal(env.calls(send).length, 0)
})

test('审批只处理当前请求，用户连点和桌面已处理事件不引起重复提交', async () => {
  const env = laboratory()
  env.hooks.set(route, () => detail('one', [turn('initial')], [approval()]))
  const w = await env.connect()
  w.page = 'request'
  w.activeRequest = structuredClone(w.question())
  assert.equal(w.mayRespond(), true)
  assert.deepEqual(env.decisions(w.activeRequest), ['accept', 'cancel'])
  const wait = delayed()
  env.hooks.set(respond, () => wait.promise)
  const first = w.answer({ decision: 'cancel' })
  await w.answer({ decision: 'cancel' })
  await flush()
  assert.equal(env.calls(respond).length, 1)
  assert.deepEqual(env.calls(respond)[0].body.response, { decision: 'cancel' })
  assert.ok(!JSON.stringify(env.stored(A, 'operations')).includes('cancel'))
  w.api.receive({ kind: 'request-resolved', id: w.activeRequest.id })
  env.hooks.delete(route)
  wait.resolve({ status: 'resolved' })
  await first
  await w.answer({ decision: 'accept' })
  await env.advance(600)
  assert.equal(env.calls(respond).length, 1)
  assert.equal(w.page, 'chat')
  assert.equal(w.mayRespond(), false)
})

test('审批内容更改、未知状态和越权请求均不能提交', async () => {
  const env = laboratory()
  const w = await env.connect()
  w.activeRequest = approval()
  const replaced = approval()
  replaced.params.command = ['other']
  const wrong = { ...approval(), threadId: 'two' }
  for (const request of [replaced, wrong, ...['responding', 'resolved', 'unsupported'].map(status =>
    ({ ...approval(), status }))]) {
    w.requests = [request]
    assert.equal(w.mayRespond(), false, request.status)
    await w.answer({ decision: 'accept' })
  }
  assert.equal(env.calls(respond).length, 0)
})

test('异步答题走文本消息，保留普通草稿，回执先于下一轮时旧题不再可提交', async () => {
  const env = laboratory()
  env.hooks.set(route, () => detail('one', [turn('initial', [query])]))
  const w = await env.connect()
  w.activeRequest = w.question()
  w.changeText('草稿仍要保留')
  await w.answer({ text: '甲' })
  assert.equal(env.calls(send)[0].body.text, '甲')
  assert.equal(w.draft, '草稿仍要保留')
  assert.equal(w.mayRespond(), false)
  await w.answer({ text: '甲' })
  assert.equal(env.calls(send).length, 1)
})

test('只执行最新已完成轮次中的最终计划，分页未读完或计划已更新时拒绝', async () => {
  const env = laboratory()
  const plans = [turn('plan-source', [{ type: 'plan', id: 'old', text: '草案' },
    { type: 'plan', id: 'last', text: '最终方案' }])]
  env.hooks.set(route, () => detail('one', plans))
  const w = await env.connect()
  assert.equal(w.plan(), 'last')
  assert.equal(env.finalPlan([{ ...plans[0], historyMore: true }]), '')
  assert.equal(env.finalPlan([{ ...plans[0], status: 'inProgress' }]), '')
  assert.equal(env.finalPlan([...plans, turn('more')]), '')
  assert.deepEqual(env.settingsOf({ mode: 'plan', model: 'model', approvalsReviewer: 'guardian_subagent' }, true),
    { model: 'model', approvalsReviewer: 'auto_review' })
  const execute = (sourceTurnId, planItemId) => w.command('execute-plan', { sourceTurnId, planItemId })
  const path = '/api/threads/one/execute-plan'
  await execute('plan-source', 'old')
  await execute('wrong', 'last')
  assert.equal(env.calls(path).length, 0)
  await execute('plan-source', 'last')
  assert.equal(env.calls(path)[0].body.planItemId, 'last')
  assert.equal(w.canWrite(), false)
})

test('桌面断线后重新上线，新快照返回前不能用旧状态审批', async () => {
  const env = laboratory()
  env.hooks.set(route, () => detail('one', [turn('initial')], [approval()]))
  const w = await env.connect()
  w.activeRequest = w.question()
  assert.equal(w.mayRespond(), true)
  w.api.status(false)
  assert.equal(w.mayRespond(), false)
  env.hooks.delete(route)
  w.api.status(true)
  assert.equal(w.mayRespond(), false, '等待桌面最新状态时需禁用审批')
  await w.answer({ decision: 'cancel' })
  await env.advance(600)
  assert.equal(w.mayRespond(), false)
  assert.equal(env.calls(respond).length, 0)
})

test('查证已提交的审批请求后立即锁住旧面板，等待新详情返回', async () => {
  const env = laboratory()
  env.hooks.set(route, () => detail('one', [turn('initial')], [approval()]))
  const w = await env.connect()
  w.activeRequest = w.question()
  w.page = 'request'
  env.hooks.set(respond, () => { throw new env.RemoteError('请求超时') })
  await w.answer({ decision: 'cancel' })
  const pending = w.pending[0]
  assert.ok(pending?.id)
  assert.equal(w.mayRespond(), false)
  const wait = delayed()
  env.hooks.set(route, () => wait.promise)
  env.hooks.set('/api/operations/' + pending.id, () => ({ status: 'succeeded' }))
  await w.check(pending)
  assert.equal(w.mayRespond(), false, '操作提交成功后不能短暂开放重复提交')
  await w.answer({ decision: 'cancel' })
  assert.equal(env.calls(respond).length, 1)
  wait.resolve(detail('one'))
  await flush()
  assert.equal(w.mayRespond(), false)
})

test('在草稿读取结束前立即离开，会保留原始已保存的文字与附件', async () => {
  const env = laboratory()
  const w = await env.connect()
  w.changeText('重新打开之前的草稿')
  await w.pick(false)
  w.leaveChat()
  const before = env.stored(A, 'draft/one')
  const wait = delayed()
  env.hooks.set('read:draft/one', () => wait.promise)
  const opening = w.openChat(thread('one'))
  w.leaveChat()
  wait.resolve()
  await opening
  assert.deepEqual(env.stored(A, 'draft/one'), before)
  assert.equal(w.id(), '')
})

test('401 仅重新认证并恢复只读请求，失败的写操作不自动重发', async () => {
  const env = laboratory()
  const w = await env.connect()
  env.hooks.set(send, () => { throw new env.RemoteError('Cookie 过期', 401) })
  w.changeText('请核对后发送')
  await w.send()
  await flush()
  assert.equal(env.calls('/api/login').length, 2)
  assert.equal(w.connected(), false)
  w.api.ready()
  await env.advance(600)
  assert.equal(w.canCompose(), true)
  assert.equal(w.draft, '请核对后发送')
  assert.equal(env.calls(send).length, 1)
})

test('桌面在线或票据已改变时不发修复操作，只有当前票据和动作匹配才发送', async () => {
  const env = laboratory()
  const w = await env.connect()
  const repair = { ticket: 'current', phase: 'available', action: 'start' }
  const path = '/api/recovery'
  env.hooks.set(path, () => ({ accepted: true }))
  await w.repair(repair)
  assert.equal(env.calls(path).length, 0)
  w.api.receive({ kind: 'status', data: { connected: false, recovery: repair } })
  await w.repair({ ...repair, ticket: 'stale' })
  await w.repair({ ...repair, action: 'restart' })
  assert.equal(env.calls(path).length, 0)
  await w.repair(repair)
  assert.deepEqual(env.calls(path)[0].body, { action: 'start', ticket: 'current', confirmRestart: false })
})


test('异步通知保留更早的问题，已失败、已停止或无状态的轮次不可答', async () => {
  const env = laboratory()
  const w = await env.connect()
  const notification = { id: 'news', type: 'agentMessage', delivery: 'async', phase: 'final_answer', text: '进展通知' }
  const invalid = { ...notification, id: 'bad', questions: [{ title: '问题' }, { title: ' ' }] }
  const latest = turn('initial', [query, notification, invalid])
  w.activeRequest = query
  for (const status of ['inProgress', 'completed']) {
    w.turns = [{ ...latest, status }]
    assert.deepEqual(w.question(), query)
    assert.ok(w.mayRespond())
  }
  for (const status of ['failed', 'interrupted', '', undefined]) {
    w.turns = [{ ...latest, status }]
    assert.deepEqual(w.question(), {})
    assert.equal(w.mayRespond(), false)
    await w.answer({ text: '甲' })
  }
  for (const closing of [{ type: 'userMessage' }, { type: 'agentMessage', phase: 'final_answer' }]) {
    w.turns = [turn('initial', [query, closing])]
    assert.equal(w.mayRespond(), false)
  }
  assert.equal(env.calls(send).length, 0)
})

test('审批和显式问答优先于普通选项；同编号换题不可提交，发送只带普通文本并保留草稿附件', async () => {
  const env = laboratory()
  const w = await env.connect()
  const prompt = { id: 'prompt', type: 'agentMessage', text: '选哪个？\n- 甲\n- 乙' }
  w.turns = [turn('initial', [prompt])]
  const selected = w.question()
  assert.equal(selected.suggested, true)
  w.activeRequest = selected
  w.turns = [turn('initial', [prompt, query])]
  assert.equal(w.question().id, query.id)
  assert.equal(w.mayRespond(), false)
  w.requests = [approval()]
  assert.equal(w.question().id, approval().id)
  assert.equal(w.mayRespond(), false)
  w.requests = []
  w.turns = [turn('initial', [{ ...prompt, text: '选哪个？\n- 丙\n- 丁' }])]
  await w.answer({ text: '选哪个？\n甲' })
  assert.equal(env.calls(send).length, 0)
  w.turns = [turn('initial', [prompt])]
  w.changeText('稍后发送')
  await w.pick(false)
  assert.equal(w.mayRespond(), true)
  await w.answer({ text: '选哪个？\n甲' })
  assert.equal(env.calls(send).length, 1)
  assert.equal(env.calls(send)[0].body.text, '选哪个？\n甲')
  assert.equal(env.calls(send)[0].body.attachments, undefined)
  assert.equal(env.calls(respond).length, 0)
  assert.equal(w.draft, '稍后发送')
  assert.equal(w.attachments[0].name, 'x.md')
  assert.equal(env.releases.length, 0)
})

test('按锚点读取工具详情后保留摘要标题和改动统计，详情不得覆盖其他记录', async () => {
  const env = laboratory()
  const item = { id: 'item-2', type: 'fileChange', title: '修改主页', fileCount: 1, added: 2, removed: 1,
    status: 'completed', detailsDeferred: true, detailBeforeId: 'item-1' }
  const source = turn('initial', [{ id: 'item-1', type: 'userMessage' }, item])
  env.hooks.set(route, () => detail('one', [source]))
  const w = await env.connect()
  const path = '/api/threads/one/turns/initial/items/item-2?before=item-1'
  const changes = [{ diff: '-a\n+b\n+c\n', path: 'Home.ets' }]
  env.hooks.set(path, () => ({ item: { id: 'unexpected', changes } }))
  await w.expand(source, item)
  assert.deepEqual(w.turns[0].items, source.items)
  env.hooks.set(path, () => ({ item: { id: item.id, type: item.type, changes } }))
  await w.expand(source, item)
  assert.equal(env.calls(path).length, 2)
  assert.deepEqual(w.turns[0].items, [source.items[0], { ...item, changes, detailsDeferred: false }])
})

test('等待本地操作编号写入时桌面已回答，不把旧答案当作新消息发出', async () => {
  const env = laboratory()
  env.hooks.set(route, () => detail('one', [turn('initial', [query])]))
  const w = await env.connect()
  w.activeRequest = w.question()
  const disk = delayed()
  env.hooks.set('save:operations', (_host, data) => data.data.length ? disk.promise : undefined)
  const attempt = w.answer({ text: '甲' })
  await flush()
  assert.equal(w.writing, true)
  assert.equal(env.calls(send).length, 0)
  w.api.protocol('item/completed', { turnId: 'initial', item: { id: 'answered', type: 'userMessage' } })
  assert.deepEqual(w.question(), {})
  disk.resolve()
  await attempt
  assert.equal(env.calls(send).length, 0)
  assert.equal(w.pending.length, 0)
})

test('完成事件先于 HTTP 回执时，不能复活已经结束的任务', async () => {
  const env = laboratory()
  const w = await env.connect()
  const receipt = delayed()
  env.hooks.set(send, () => receipt.promise)
  w.changeText('快速操作')
  const result = w.send()
  await flush()
  w.api.protocol('turn/started', { turn: { id: 'short', status: 'inProgress' } })
  w.api.protocol('turn/completed', { turn: turn('short') })
  receipt.resolve({ turnId: 'short' })
  await result
  assert.equal(w.selected.activeTurnId, '')
  assert.equal(w.selected.status, 'idle')
  assert.equal(w.draft, '')
  assert.equal(env.calls(send).length, 1)
})

test('写入编号时桌面已启动另一轮，原始消息不会变成追加指令', async () => {
  const env = laboratory()
  const w = await env.connect()
  const disk = delayed()
  env.hooks.set('save:operations', (_host, data) => data.data.length ? disk.promise : undefined)
  w.changeText('请新建任务')
  const attempt = w.send()
  await flush()
  w.api.protocol('turn/started', { turn: { id: 'desktop', status: 'inProgress' } })
  disk.resolve()
  await attempt
  assert.equal(env.calls(send).length, 0)
  assert.equal(w.draft, '请新建任务')
  assert.deepEqual(w.pending, [])
})

test('翻页后刷新首屏保留尾页和游标，切换筛选时清空旧内容和内部项目标记', async () => {
  const env = laboratory()
  const w = await env.connect()
  const url = '/api/threads?activity=1'
  env.hooks.set(url, () => ({ data: [thread('one'), thread('two')], nextCursor: 'page2' }))
  env.hooks.set(url + '&cursor=page2', () => ({ data: [thread('two'), thread('three')], nextCursor: 'page3' }))
  await w.loadThreads()
  await w.loadThreads(true)
  env.hooks.set(url, () => ({ data: [thread('four'), thread('one')], nextCursor: 'page2' }))
  await w.loadThreads()
  assert.deepEqual(w.threads.map(t => t.id), ['four', 'one', 'two', 'three'])
  assert.equal(w.cursor, 'page3')
  w.project = '__none__'
  const loading = w.loadThreads()
  assert.equal(w.cursor, '')
  assert.deepEqual(w.threads, [])
  await loading
  assert.equal(env.requests.at(-1).path, url)
  assert.deepEqual(w.threads.map(t => t.id), ['four', 'one'])
})

// 详情与 SSE 使用相同的三个字段，只有实时事件带 kind。每次返回新对象，避免引用
// 恰好相同而掩盖重复快照重建按钮、延长有效期或错误接受旧手势的问题。
const prediction = (overrides = {}) => ({
  threadId: 'one', sourceTurnId: 'initial', text: '请补充一下测试。', ...overrides
})
const suggest = (w, overrides) => w.api.receive({ kind: 'prompt-suggestion', ...prediction(overrides) })

test('桌面预测只接受当前会话最新成功轮次，异常事件不能替换预览或写入草稿', async () => {
  const env = laboratory()
  const w = await env.connect()
  for (const status of ['failed', 'interrupted', 'inProgress']) {
    env.hooks.set(route, () => ({
      ...detail('one', [{ ...turn('initial'), status }]), promptSuggestion: prediction()
    }))
    await w.detail()
    assert.equal(w.suggestionText(), '')
  }
  env.hooks.delete(route)
  await w.detail()
  assert.equal(w.suggestionText(), '', '旧主机没有预测字段时应撤掉缓存')
  const before = env.requests.length
  // 2048 个非 BMP 表情正好占 8192 个 UTF-8 字节。按 UTF-16 长度判断会放过多出的一个字节。
  const text = '🚀'.repeat(2048)
  suggest(w, { text })
  const current = w.suggestion
  assert.equal(w.suggestionText(), text)
  for (const invalid of [
    { threadId: 'two' }, { sourceTurnId: 'earlier' }, { sourceTurnId: '' },
    { text: false }, { text: 42 }, { text: '  \n' }, { text: text + '!' }, { text: '长'.repeat(3000) }
  ]) {
    suggest(w, invalid)
    assert.equal(w.suggestion, current)
  }
  await env.advance(500)
  assert.equal(w.draft, '')
  assert.deepEqual(env.stored(A, 'draft/one'), {})
  assert.equal(env.requests.length, before, '被动接收建议不应产生网络请求')
})

test('首次打开时先到的桌面预测由详情核实，同轮保留实时更新，旧轮让位给快照', async () => {
  for (const sourceTurnId of ['initial', 'earlier']) {
    const env = laboratory()
    const w = await env.connect()
    const pending = delayed()
    env.hooks.set(route, () => pending.promise)
    await w.openChat(thread('one'))
    suggest(w, { sourceTurnId, text: '更新后的预测' })
    assert.equal(w.suggestionText(), '', '还没有完成轮次证据，不能提前展示')
    pending.resolve({ ...detail('one'), promptSuggestion: prediction() })
    await flush()
    assert.equal(w.suggestionText(), sourceTurnId === 'initial' ? '更新后的预测' : prediction().text)
    assert.equal(w.turns.at(-1).id, 'initial', '收到建议不能取消正常历史同步')
  }
})

test('重复预测不替换按下时的按钮，不延长十分钟有效期，过期后迟到的详情也不能重新点选', async () => {
  const env = laboratory()
  env.hooks.set(route, () => ({ ...detail('one'), promptSuggestion: prediction() }))
  const w = await env.connect()
  const seen = w.suggestion
  const version = w.hintRevision
  assert.equal(w.suggestionText(), prediction().text)
  await env.advance(9 * 60000)
  await w.detail()
  // 重复的事件仍比发出请求时的空快照更新。应让空快照失效，但不更换当前按钮和倒计时。
  const earlier = delayed()
  env.hooks.set(route, () => earlier.promise)
  const repeated = w.detail()
  suggest(w)
  earlier.resolve({ ...detail('one'), promptSuggestion: null })
  await repeated
  w.api.receive({ kind: 'codex-info-invalidated', clear: false })
  assert.equal(w.suggestion, seen)
  assert.equal(w.hintRevision, version)
  const pending = delayed()
  env.hooks.set(route, () => pending.promise)
  const loading = w.detail()
  await env.advance(60000)
  assert.equal(w.suggestionText(), '')
  pending.resolve({ ...detail('one'), promptSuggestion: prediction() })
  await loading
  assert.equal(w.suggestionText(), '')
  assert.equal(w.acceptHint(seen), false)
})

test('在途详情不能撤销实时更新，换号、断连和重建订阅后不能复活旧预测', async () => {
  for (const invalidate of [
    w => w.api.receive({ kind: 'codex-info-invalidated', clear: true }),
    w => w.api.status(false),
    w => w.api.receive({ kind: 'resync' }),
    w => w.api.end(new Error('模拟订阅断开')),
    w => w.foreground(false)
  ]) {
    const env = laboratory()
    const w = await env.connect()
    const first = delayed()
    env.hooks.set(route, () => first.promise)
    const loading = w.detail()
    suggest(w)
    const seen = w.suggestion
    first.resolve({ ...detail('one'), promptSuggestion: null })
    await loading
    assert.equal(w.suggestionText(), prediction().text)
    const second = delayed()
    env.hooks.set(route, () => second.promise)
    const refresh = w.detail()
    invalidate(w)
    second.resolve({ ...detail('one'), promptSuggestion: prediction() })
    await refresh
    assert.deepEqual(w.suggestion, {}, '即使暂时没有发送权限，也要清除旧身份的预览正文')
    assert.equal(w.acceptHint(seen), false)
  }
})

test('首屏换号后先到新轮预测，旧账号的详情不能借轮次不一致重新显示', async () => {
  const env = laboratory()
  const w = await env.connect()
  const old = delayed()
  env.hooks.set(route, () => old.promise)
  await w.openChat(thread('one'))
  w.api.receive({ kind: 'codex-info-invalidated', clear: true })
  const next = { sourceTurnId: 'new-turn', text: '新账号的建议' }
  suggest(w, next)
  // 此时首屏仍不知道最新轮次，不能把换号前的 HTTP 结果误判为比新账号的事件更可靠。
  old.resolve({ ...detail('one'), promptSuggestion: prediction() })
  await flush()
  assert.equal(w.suggestionText(), '')
  env.hooks.set(route, () => ({
    ...detail('one', [turn(next.sourceTurnId)]), promptSuggestion: prediction(next)
  }))
  await w.detail()
  assert.equal(w.suggestionText(), next.text)
})

test('审批、异步问题、手写空格、附件或会话活跃期间均不能填入预测', async () => {
  const env = laboratory()
  const w = await env.connect()
  suggest(w)
  const seen = w.suggestion
  const blocked = () => {
    assert.equal(w.suggestionText(), '')
    assert.equal(w.acceptHint(seen), false)
  }
  w.changeText(' ')
  blocked()
  assert.equal(w.draft, ' ')
  w.changeText('')
  await w.pick(false)
  blocked()
  w.removeFile(w.attachments[0])
  for (const status of ['active', { type: 'active' }]) {
    w.api.protocol('thread/status/changed', { status })
    blocked()
  }
  w.api.protocol('thread/status/changed', { status: 'idle' })
  assert.equal(w.suggestionText(), prediction().text)
  for (const state of [
    detail('one', [turn('initial')], [approval()]),
    detail('one', [turn('initial', [query])]),
    { ...detail('one'), thread: { ...thread('one'), managed: false } }
  ]) {
    env.hooks.set(route, () => ({ ...state, promptSuggestion: prediction() }))
    await w.detail()
    blocked()
  }
  assert.equal(w.draft, '')
  assert.equal(env.calls(send).length, 0)
})

test('同轮替换预测后旧手势失效，只填入完整可编辑草稿，清空后跨会话仍去重', async () => {
  const env = laboratory()
  const w = await env.connect()
  suggest(w)
  const old = w.suggestion
  const version = w.hintRevision
  const text = '第一行\n请检查这段修改 🚀。'.repeat(20)
  suggest(w, { text })
  assert.notEqual(w.hintRevision, version)
  assert.equal(w.acceptHint(old), false)
  assert.equal(w.draft, '')
  const current = w.suggestion
  assert.equal(w.acceptHint(current), true)
  assert.equal(w.acceptHint(current), false)
  assert.equal(w.draft, text)
  await env.advance(250)
  assert.equal(env.stored(A, 'draft/one').text, text)
  env.hooks.set(route, () => ({ ...detail('one'), promptSuggestion: prediction() }))
  w.changeText('手动改写')
  await w.detail()
  assert.equal(w.draft, '手动改写')
  w.changeText('')
  await w.openChat(thread('two'))
  await w.openChat(thread('one'))
  await flush()
  suggest(w)
  assert.equal(w.suggestionText(), '')
  w.api.receive({ kind: 'codex-info-invalidated', clear: true })
  await w.detail()
  assert.equal(w.suggestionText(), prediction().text, '换号后不得沿用上个账号的采纳记录')
  assert.equal(env.calls(send).length, 0)
})

test('桌面关闭、归档或开启新轮时丢弃旧预测，迟到发送回执保留新轮的建议', async () => {
  const env = laboratory()
  const w = await env.connect()
  for (const method of ['thread/closed', 'thread/archived']) {
    suggest(w)
    const seen = w.suggestion
    w.api.protocol(method, {})
    assert.equal(w.suggestionText(), '')
    assert.equal(w.acceptHint(seen), false)
  }
  const receipt = delayed()
  env.hooks.set(send, () => receipt.promise)
  suggest(w)
  w.changeText('手动发送')
  const sending = w.send()
  await flush()
  w.api.protocol('turn/started', { turn: { id: 'fast', status: 'inProgress' } })
  suggest(w)
  assert.deepEqual(w.suggestion, {})
  w.api.protocol('turn/completed', { turn: turn('fast') })
  suggest(w, { sourceTurnId: 'fast', text: '本轮新建议' })
  // SSE 已经推送了新一轮的结果，但消息发送的 HTTP 回执还没到。此时只暂存，
  // 不能覆盖正在发送的草稿，也不能在写回执抵达后连同上一轮的状态一起清空。
  assert.equal(w.suggestionText(), '')
  assert.equal(w.draft, '手动发送')
  receipt.resolve({ turnId: 'fast' })
  await sending
  assert.equal(w.draft, '')
  assert.equal(w.suggestionText(), '本轮新建议')
  assert.equal(env.calls(send).length, 1)
})

test('新建成功后只记住本机允许的默认项，主机间偏好互相隔离', async () => {
  const env = laboratory()
  const w = await env.connect()
  env.hooks.set('/api/threads', () => ({ thread: thread('another') }))
  const choices = { model: 'test-model', effort: 'high', approvalsReviewer: 'user', fastMode: false }
  await w.create('', { ...choices, mode: 'plan', approvalPolicy: 'never' })
  assert.deepEqual(env.stored(A, 'defaults'), choices)
  assert.deepEqual(w.newSettings, choices)
  await w.login(B, 'fake', '另一台主机')
  assert.deepEqual(w.newSettings, {})
  await w.login(A, 'fake', '原主机')
  assert.deepEqual(w.newSettings, choices)
})

test('历史按主机目录精确匹配项目，保留显式未知 ID，不向服务端补写推断结果', async () => {
  const env = laboratory()
  const w = await env.connect()
  w.projects = [
    { id: 'one', name: '工作区', path: 'C:\\Dev\\Example', roots: [{ path: '\\\\host\\share\\WT' }] },
    { id: 'two', name: '工具', path: '/src/Tools/' }
  ]
  const snapshot = { cwd: '\\\\?\\UNC\\HOST\\share\\wt\\' }
  assert.equal(w.threadLabel(snapshot), '工作区')
  assert.equal(w.unassigned(snapshot), false)
  assert.equal(Object.hasOwn(snapshot, 'projectId'), false)
  assert.equal(w.threadLabel({ cwd: 'c:/dev/example//' }), '工作区')
  assert.equal(w.threadLabel({ cwd: '/src/Tools' }), '工具')
  assert.equal(w.unassigned({ cwd: '/src/tools' }), true)
  assert.equal(w.unassigned({ cwd: '/src/Tools/subfolder' }), true)
  assert.equal(w.threadLabel({ projectId: 'two', cwd: 'c:/dev/example' }), '工具')
  assert.equal(w.unassigned({ projectId: 'removed' }), false)
  assert.equal(w.threadLabel({ projectId: 'removed', cwd: 'C:\\Dev\\Example' }), 'Example')
  w.projects.push({ id: 'three', name: '另一个项目', path: '/src/Tools' })
  assert.equal(w.unassigned({ cwd: '/src/Tools' }), true)
  assert.equal(w.threadLabel({ cwd: '/src/Tools' }), 'Tools')
})

test('添加同名主目录优先复用已登记项目，不重复提交', async () => {
  const env = laboratory()
  const w = await env.connect()
  w.projects = [{ id: 'old', name: '已有项目', path: 'D:\\DEV\\my-app' }]
  w.options = { projectCreation: true }
  w.page = 'new'
  const project = await w.register('新名称', 'd:/dev/my-app/')
  assert.equal(project, 'old')
  assert.equal(w.project, '', '创建成功前不覆盖首页的筛选')
  assert.equal(w.page, 'new')
  assert.equal(env.calls('/api/projects').filter(r => r.body).length, 0)
})

test('仅改本机显示名不重连、不改口令和草稿，重新启动使用新名称和原登录', async () => {
  const env = laboratory()
  const w = await env.connect()
  const original = w.api
  const id = w.host.id
  const calls = env.requests.length
  w.changeText('还未发出的草稿')
  assert.equal(await w.renameHost(id, A, '  我的 Mac  '), true)
  assert.equal(w.label(), '我的 Mac')
  assert.equal(w.api, original)
  assert.equal(w.id(), 'one')
  assert.equal(w.draft, '还未发出的草稿')
  assert.equal(env.requests.length, calls)
  assert.equal(env.tokens.get(id), 'fake-token')
  assert.equal(env.settings.get('last'), id)
  assert.deepEqual(env.stored('device', 'hosts').data, [{ id, name: '我的 Mac', address: A }])
  const restarted = await env.connect()
  assert.equal(restarted.label(), '我的 Mac')
  assert.equal(env.calls('/api/login').at(-1).body.password, 'fake-token')
})

test('改名按编号和原地址核对，编辑非当前主机不切换，存储失败保留旧名', async () => {
  const env = laboratory()
  const w = await env.connect()
  const id = w.host.id
  await w.login(B, 'another', '办公室')
  const current = w.host
  assert.equal(await w.renameHost(id, B, '错误的修改'), false)
  assert.equal(await w.renameHost('removed', A, '过期的主机'), false)
  assert.equal(await w.renameHost(id, A, '家里电脑'), true)
  assert.equal(w.host, current)
  assert.equal(w.address(), B)
  assert.equal(env.settings.get('last'), current.id)
  assert.equal(w.hosts.find(h => h.id === id).name, '家里电脑')
  env.hooks.set('save:hosts', () => { throw new Error('存储失败') })
  assert.equal(await w.renameHost(current.id, B, '不应显示'), false)
  assert.equal(w.label(), '办公室')
  assert.equal(w.busy, false)
  assert.equal(env.tokens.get(current.id), 'another')
  assert.equal(env.tokens.get(id), 'fake-token')
})

test('模型单行摘要及搜索遵循主机目录，不覆盖下架模型和主机默认值', () => {
  const { modelChoices, displayModel } = laboratory()
  const catalog = Array.from({ length: 9 }, (_, i) => ({ id: 'backend-' + i, name: 'Model ' + i }))
  const options = { models: [...catalog, { name: '缺少编号' }] }
  assert.equal(displayModel(options, 'backend-3'), 'Model 3')
  assert.deepEqual(modelChoices(options, 'backend-3', ''), catalog)
  assert.deepEqual(modelChoices(options, 'backend-3', '  moDEL 6 '), [catalog[6]])
  assert.deepEqual(modelChoices(options, 'backend-3', 'BACKEND-8'), [catalog[8]])
  assert.deepEqual(modelChoices(options, 'backend-3', '未提供'), [])
  assert.equal(displayModel(options, 'retired'), 'retired')
  assert.equal(modelChoices(options, 'retired', '')[0].id, 'retired')
  assert.equal(displayModel({}, ''), '主机默认')
  assert.equal(modelChoices({}, '', '')[0].id, '')
  assert.deepEqual(options.models, [...catalog, { name: '缺少编号' }])
})

test('选择模型逐层返回相应表单，新建会话不跳回已有对话', () => {
  const { sessionPage, previousSessionPage } = laboratory()
  for (const [picker, form, parent] of [['models', 'settings', 'chat'], ['new-models', 'new-settings', 'new']]) {
    assert.equal(sessionPage(picker), true)
    assert.equal(sessionPage(form), true)
    assert.equal(previousSessionPage(picker), form)
    assert.equal(previousSessionPage(form), parent)
  }
  assert.equal(sessionPage('new'), true)
  assert.equal(sessionPage('directory'), true)
  assert.equal(previousSessionPage('directory'), 'new')
  assert.equal(sessionPage('chat'), false)
  assert.equal(sessionPage('details'), false)
})

test('Fast 遵循模型能力与主机默认，已有会话单独提交开关并保留明确关闭', () => {
  const { changedSettings, changeModel, fastSelected, sessionModel, settingsOf } = laboratory()
  const model = { id: 'a', isDefault: true, supportsFast: true, defaultFast: true }
  const other = { id: 'b', supportsFast: false }
  const options = { models: [other, model] }
  assert.equal(sessionModel(options, {}), model)
  assert.deepEqual(sessionModel(options, { model: 'gone' }), {})
  assert.equal(fastSelected({}, model, true), true)
  assert.equal(fastSelected({}, model, false), false)
  assert.equal(fastSelected({ fastMode: false }, model, true), false)
  assert.deepEqual(settingsOf({ fastMode: 'true' }, false), {})
  assert.deepEqual(settingsOf({ fastMode: true }, true, false), {})
  const before = { model: 'a', mode: 'plan', approvalsReviewer: 'user', fastMode: false }
  const enabled = { ...before, fastMode: true }
  assert.deepEqual(changedSettings(before, enabled, true), { fastMode: true })
  assert.deepEqual(changedSettings(enabled, before, true), { fastMode: false })
  assert.deepEqual(changeModel(enabled, other, false), { ...before, model: 'b' })
})

test('只换模型不重复写入审批策略，模式锁定时也不带上未生效的模式选择', () => {
  const { changedSettings } = laboratory()
  const original = { model: 'old', effort: 'high', approvalsReviewer: 'guardian_subagent', mode: 'default' }
  const draft = { ...original, approvalsReviewer: 'auto_review', approvalPolicy: 'on-request' }
  assert.deepEqual(changedSettings(original, draft, false), {})
  assert.deepEqual(changedSettings(original, { ...draft, model: 'next' }, false), { model: 'next' })
  assert.deepEqual(changedSettings(original, { ...draft, mode: 'plan' }, true), {})
  assert.deepEqual(changedSettings(original, { ...draft, mode: 'plan', effort: 'low' }, false),
    { mode: 'plan', effort: 'low' })
  assert.deepEqual(changedSettings(original, { ...draft, mode: 'plan', approvalsReviewer: 'user' }, true),
    { approvalsReviewer: 'user' })
})

test('主机限制审批方式时用实际回执提示，不将用户选择显示为已生效', async () => {
  const env = laboratory()
  const w = await env.connect()
  const path = '/api/threads/one/settings'
  env.hooks.set(path, () => ({ settings: { approvalsReviewer: 'user' } }))
  w.page = 'settings'
  await w.command('settings', { settings: { approvalsReviewer: 'auto_review' } })
  assert.deepEqual(env.calls(path)[0].body.settings, { approvalsReviewer: 'auto_review' })
  assert.match(w.notice, /主机限制.*请求批准/)
  assert.equal(w.page, 'chat')
})

test('会话偏好按主机可选值排序，保留已有强度，包含最高、Ultra 与持续档位', () => {
  const { changeModel, effortOptions, reviewerLabel } = laboratory()
  const model = { id: 'model-a', defaultEffort: 'medium', efforts: ['ultra', 'max', 'xhigh', 'low', 'medium', 'low']
    .map(reasoningEffort => ({ reasoningEffort })) }
  assert.deepEqual(effortOptions(model), ['low', 'medium', 'xhigh', 'max', 'ultra'])
  const all = ['none', 'minimal', 'low', 'medium', 'high', 'xhigh', 'max', 'ultra', 'persistent']
  const complete = { efforts: [...all].reverse().map(reasoningEffort => ({ reasoningEffort })) }
  assert.deepEqual(effortOptions(complete), all)
  assert.deepEqual(effortOptions({}), [])
  assert.deepEqual(changeModel({}, { ...model, defaultEffort: 'max' }, true),
    { model: 'model-a', effort: 'max' })
  assert.deepEqual(changeModel({ effort: 'persistent' }, complete, true), { effort: 'persistent' })
  const prefs = { model: 'old', effort: 'low', mode: 'plan', approvalsReviewer: 'user' }
  assert.deepEqual(changeModel(prefs, model, false), { ...prefs, model: 'model-a' })
  assert.deepEqual(changeModel({ ...prefs, effort: 'max' }, model, true),
    { model: 'model-a', effort: 'max', approvalsReviewer: 'user' })
  assert.deepEqual(changeModel(prefs, { id: 'other' }, false),
    { model: 'other', mode: 'plan', approvalsReviewer: 'user' })
  assert.equal(reviewerLabel('auto_review'), '帮我批准')
  assert.equal(reviewerLabel('guardian_subagent'), '帮我批准')
  assert.equal(reviewerLabel('user'), '请求批准')
  assert.equal(reviewerLabel('unknown'), '主机设置')
})

test('Dot 身份作废、停用和退后台时清除旧预览，单纯的状态刷新不清除', async () => {
  const env = laboratory()
  const w = await env.connect()
  const api = w.api
  const start = api.clearedDot
  api.receive({ kind: 'status', data: { connected: true, dot: { enabled: true, available: true } } })
  w.page = 'dot'
  assert.equal(api.clearedDot, start)
  api.receive({ kind: 'codex-info-invalidated', clear: true })
  assert.equal(api.clearedDot, start + 1)
  assert.equal(w.page, 'home')
  w.page = 'dot'
  api.status()
  assert.equal(api.clearedDot, start + 2)
  assert.equal(w.page, 'home')
  w.foreground(false)
  assert.equal(api.clearedDot, start + 3)
})

test('进入设置只读一次，停留期间的用量通知、重复点击和普通状态同步不会刷新卡片', async () => {
  const env = laboratory()
  const w = await env.connect()
  const url = '/api/codex-info'
  env.hooks.set(url, () => ({ weekly: { remainingPercent: 52 } }))
  w.switchTab(3)
  await flush()
  const snapshot = w.quota
  for (let i = 0; i < 10; i++) {
    w.api.receive({ kind: 'codex-info-invalidated', clear: false })
    w.api.status()
    w.switchTab(3)
  }
  await env.advance(120000)
  assert.equal(env.calls(url).length, 1)
  assert.equal(w.quota, snapshot)
  w.switchTab(2)
  w.api.receive({ kind: 'codex-info-invalidated' })
  assert.equal(env.calls(url).length, 1)
  w.switchTab(3)
  await flush()
  assert.equal(env.calls(url).length, 2)
})

test('手动刷新保留原卡片、合并连点，失败可重试，成功后才切换数字', async () => {
  const env = laboratory()
  const w = await env.connect()
  const url = '/api/codex-info'
  env.hooks.set(url, () => ({ planType: 'Plus', weekly: { remainingPercent: 52 } }))
  w.switchTab(3)
  await flush()
  const original = w.quota
  const loading = delayed()
  env.hooks.set(url, () => loading.promise)
  const pending = w.readQuota()
  await w.readQuota()
  w.api.receive({ kind: 'codex-info-invalidated', clear: false })
  assert.equal(env.calls(url).length, 2)
  assert.equal(w.quota, original)
  assert.equal(w.quotaBusy, true)
  loading.reject(new Error('连接超时'))
  await pending
  assert.equal(w.quota, original)
  assert.equal(w.quotaBusy, false)
  assert.equal(w.quotaStale, true)
  assert.match(w.quotaError, /上次/)
  env.hooks.set(url, () => ({ planType: 'Plus', weekly: { remainingPercent: 0 } }))
  await w.readQuota()
  assert.equal(w.quota.weekly.remainingPercent, 0)
  assert.equal(w.quotaStale, false)
  assert.equal(w.quotaError, '')
})

test('主机先报告身份变化时立即移除旧额度，等待下一次主动读取', async () => {
  const env = laboratory()
  const w = await env.connect()
  const url = '/api/codex-info'
  env.hooks.set(url, () => ({ planType: '旧账户' }))
  await w.readQuota()
  env.hooks.set(url, () => { throw new env.RemoteError('账户变化', 409, 'CODEX_INFO_CHANGED') })
  await w.readQuota()
  assert.deepEqual(w.quota, {})
  assert.equal(w.quotaBusy, false)
  assert.equal(w.quotaStale, false)
  assert.match(w.quotaError, /稍后重试/)
})

test('旧账户的额度响应晚到时不能覆盖新账户，切后台后不保留额度', async () => {
  const env = laboratory()
  const w = await env.connect()
  w.tab = 3
  const delayedResult = delayed()
  const url = '/api/codex-info'
  env.hooks.set(url, () => delayedResult.promise)
  const old = w.readQuota()
  await w.readQuota()
  assert.equal(env.calls(url).length, 1)
  env.hooks.set(url, () => ({ planType: '新账户' }))
  w.api.receive({ kind: 'codex-info-invalidated', clear: true })
  await flush()
  assert.equal(w.quota.planType, '新账户')
  delayedResult.resolve({ planType: '旧账户' })
  await old
  assert.equal(w.quota.planType, '新账户')
  assert.equal(w.quotaBusy, false)
  w.foreground(false)
  assert.deepEqual(w.quota, {})
})

test('展开已完成工具时合并重复点击，轻量快照不会清掉原文，换会话后清空', async () => {
  const env = laboratory()
  const item = { id: 'i', type: 'commandExecution', status: 'completed', detailsDeferred: true, detailBeforeId: '' }
  const source = turn('initial', [item])
  const path = '/api/threads/one/turns/initial/items/i?before='
  env.hooks.set(route, () => detail('one', [source]))
  const w = await env.connect()
  const pending = delayed()
  env.hooks.set(path, () => pending.promise)
  const loading = w.expand(source, item)
  await w.expand(source, item)
  pending.resolve({ item: { id: 'i', type: item.type, aggregatedOutput: '不丢失的日志' } })
  await loading
  await w.detail()
  await w.expand(source, item)
  assert.equal(env.calls(path).length, 1)
  assert.equal(w.turns[0].items[0].aggregatedOutput, '不丢失的日志')
  await w.openChat(thread('two'))
  await w.openChat(thread('one'))
  await flush()
  assert.equal(w.turns[0].items[0].aggregatedOutput, undefined)
})

test('首次查额度遇到主机修订冲突，自动短暂补读，随后保持静止', async () => {
  const env = laboratory()
  const w = await env.connect()
  const path = '/api/codex-info'
  env.hooks.set(path, () => {
    if (env.calls(path).length === 1) throw new env.RemoteError('变更', 409, 'CODEX_INFO_CHANGED')
    return { weekly: { remainingPercent: 63 } }
  })
  w.switchTab(3)
  await flush()
  assert.equal(w.quotaBusy, true)
  assert.equal(w.quotaError, '')
  await env.advance(179)
  assert.equal(env.calls(path).length, 1)
  await env.advance(1)
  assert.equal(w.quota.weekly.remainingPercent, 63)
  assert.equal(w.quotaBusy, false)
  await env.advance(300000)
  assert.equal(env.calls(path).length, 2)
})

test('连续修订冲突有上限，离开设置、退后台或切换账号后旧补读失效', async () => {
  for (const scenario of ['conflict', 'leave', 'background', 'account']) {
    const env = laboratory()
    const w = await env.connect()
    const path = '/api/codex-info'
    env.hooks.set(path, () => { throw new env.RemoteError('变更', 409, 'CODEX_INFO_CHANGED') })
    w.switchTab(3)
    await flush()
    if (scenario === 'leave') w.switchTab(1)
    if (scenario === 'background') w.foreground(false)
    if (scenario === 'account') {
      env.hooks.set(path, () => ({ planType: '新账号' }))
      w.api.receive({ kind: 'codex-info-invalidated', clear: true })
      await flush()
    }
    await env.advance(90000)
    assert.equal(env.calls(path).length, scenario === 'account' ? 2 : scenario === 'conflict' ? 3 : 1)
    assert.equal(w.quotaBusy, false)
    if (scenario === 'account') assert.equal(w.quota.planType, '新账号')
  }
})

test('同时有两条审批时按打开的编号和轮次核验，重排不改变提交目标', async () => {
  const env = laboratory()
  const first = approval()
  const second = { ...approval(), id: '9:702', params: { command: ['second'] } }
  env.hooks.set(route, () => detail('one', [turn('initial')], [first, second]))
  const target = '/api/requests/9%3A702/respond'
  env.hooks.set(target, () => ({ status: 'resolved' }))
  const w = await env.connect()
  w.activeRequest = structuredClone(second)
  assert.equal(w.mayRespond(), true)
  w.requests = [{ ...second, turnId: 'other' }, first]
  assert.equal(w.mayRespond(), false)
  w.requests = [second, first]
  assert.equal(w.mayRespond(), true)
  w.requests = [first, second]
  await w.answer({ decision: 'cancel' })
  assert.equal(env.calls(target).length, 1)
  assert.equal(env.calls(respond).length, 0)
})

test('归档搜索逐级返回、切换新建表单主机后不沿用前一台的项目', async () => {
  const env = laboratory()
  const w = await env.connect()
  w.archived = true
  w.searching = true
  w.search = '测试'
  w.exitInboxMode()
  assert.equal(w.archived, true)
  assert.equal(w.search, '')
  assert.equal(w.searching, false)
  w.exitInboxMode()
  assert.equal(w.archived, false)
  w.page = 'new'
  w.project = 'old'
  const revision = w.connectionVersion
  await w.login(B, 'second-test-token', '')
  assert.ok(w.connectionVersion > revision)
  assert.equal(w.project, '')
  assert.equal(w.page, 'new')
})

test('列表时间区分跨午夜、跨年和未来时间', () => {
  const env = laboratory()
  const now = new Date(2026, 0, 1, 1, 15)
  const label = when => env.timeLabel({ updatedAt: when.getTime() }, now)
  assert.equal(label(new Date(2026, 0, 1, 1, 14)), '1 分钟前')
  assert.equal(label(new Date(2025, 11, 31, 23, 30)), '昨天')
  assert.equal(label(new Date(2025, 11, 30, 23, 30)), '2025/12/30')
  assert.equal(label(new Date(2026, 0, 2, 12)), '1/2')
})

test('目录选择使用主机路径规则，保留根目录、中文空格及反斜杠', () => {
  const { directoryName, parentDirectory } = laboratory()
  assert.equal(directoryName('/Users/目录\\材料 '), '目录\\材料 ')
  assert.equal(parentDirectory('/Users'), '/')
  assert.equal(parentDirectory('/Users/工作区/示例'), '/Users/工作区')
  assert.equal(directoryName('D:\\开发\\项目'), '项目')
  assert.equal(parentDirectory('D:\\开发'), 'D:\\')
  assert.equal(parentDirectory('\\\\server\\share\\目录'), '\\\\server\\share')
})

test('新建项目与会话分别确认，重试创建时复用已确认的目录', async () => {
  const env = laboratory()
  const w = await env.connect()
  w.page = 'new'
  w.options = { projectCreation: true }
  const path = '/workspace/example'
  env.hooks.set('/api/projects', () => ({ project: { id: 'new-id', name: '示例', path } }))
  const id = await w.register('示例', path)
  assert.equal(id, 'new-id')
  assert.equal(w.project, '')
  assert.equal(env.calls('/api/threads').length, 0)
  env.hooks.set('/api/threads', () => { throw new env.RemoteError('创建失败', 400) })
  await w.create(id, {})
  assert.equal(w.page, 'new')
  assert.equal(await w.register('示例', path), id)
  assert.equal(env.calls('/api/projects').filter(r => r.body).length, 1)
  env.hooks.set('/api/threads', () => ({ thread: thread('two') }))
  await w.create(id, {})
  assert.equal(w.id(), 'two')
  assert.equal(w.project, id)
  assert.equal(env.calls('/api/threads').at(-1).body.projectId, id)
})

test('阅读位置按主机及会话隔离，退出重进后仅在看到最新一轮时确认已读', async () => {
  const env = laboratory()
  const w = await env.connect()
  const mark = { first: 'initial', turn: 'initial', last: 'initial', offset: 440, relative: 200, count: 1 }
  w.rememberReading(mark)
  w.selected = thread('two')
  assert.equal(w.readingMark(), undefined)
  w.selected = thread('one')
  w.host = { address: B }
  assert.equal(w.readingMark(), undefined)
  w.host = { address: A }
  assert.deepEqual(w.readingMark(), mark)
  w.unread = { one: { turn: 'new', unread: true } }
  await w.openChat(thread('one'))
  assert.deepEqual(w.readingMark(), mark)
  w.readLatest()
  assert.equal(w.unread.one.unread, true)
  w.turns = [turn('new')]
  w.rememberReading()
  w.readLatest()
  assert.equal(w.unread.one.unread, false)
  assert.equal(w.readingMark(), undefined)
})
