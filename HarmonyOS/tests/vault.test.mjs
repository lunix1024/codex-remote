// 测试实际 Vault 和绑定 SQL。SQLite 运行在内存中，系统 ASSET / Preferences
// 以可控的异步替身模拟；不会触碰真机配置、真实主机列表或任何已有凭据。
import test from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { stripTypeScriptTypes } from 'node:module'
import { DatabaseSync } from 'node:sqlite'

const read = name => readFileSync(new URL('../entry/src/main/ets/' + name + '.ets', import.meta.url),
  'utf8').replace(/^import .* from .*$/gm, '')
const services = [
  'export const relationalStore = { SecurityLevel: { S3: 3 } }, preferences = {}',
  'export const asset = {',
  '  Tag: { ALIAS: 1, SECRET: 2, CONFLICT_RESOLUTION: 3, RETURN_TYPE: 4, REQUIRE_ATTR_ENCRYPTED: 5, DATA_LABEL_CRITICAL_1: 6 },',
  '  ErrorCode: { NOT_FOUND: 24000002 }, ConflictResolution: { OVERWRITE: 0 }, ReturnType: { ALL: 0 }',
  '}',
  'const util = {',
  '  TextEncoder: class {',
  '    encodeInto(s) { return new TextEncoder().encode(s) }',
  '    static create(enc) { return { encodeInto: s => Uint8Array.from(Buffer.from(s, enc)) } }',
  '  },',
  '  TextDecoder: { create: (enc, options) => ({ decodeToString: bytes => new TextDecoder(enc, options).decode(bytes) }) }',
  '}'
].join('\n')
const body = services + '\n' + stripTypeScriptTypes(read('network/Protocol') + '\n' + read('storage/Vault'))
const { Vault, asset, preferences, relationalStore } =
  await import('data:text/javascript;base64,' + Buffer.from(body).toString('base64'))

const host = { id: 'random-a', address: 'https://a.example' }
const other = { id: 'random-b', address: 'https://b.example' }

function storage(t) {
  const db = new DatabaseSync(':memory:')
  t.after(() => db.close())
  const config = new Map()
  const secrets = new Map()
  const rdb = {
    closed: 0,
    async executeSql(sql, args = []) { db.prepare(sql).run(...args) },
    async querySql(sql, args) {
      const row = db.prepare(sql).get(...args)
      return {
        goToFirstRow: () => !!row,
        getString: index => { assert.equal(index, 0); return row.value },
        close: () => { rdb.closed++ }
      }
    }
  }
  relationalStore.getRdbStore = async (_, options) => {
    assert.equal(options.securityLevel, relationalStore.SecurityLevel.S3)
    assert.equal(options.encrypt, true)
    return rdb
  }
  preferences.getPreferences = async () => ({
    getSync: (key, fallback) => config.get(key) ?? fallback,
    putSync: (key, value) => config.set(key, value),
    flush: async () => {}
  })
  const tag = asset.Tag
  function key(data) {
    assert.equal(data.get(tag.REQUIRE_ATTR_ENCRYPTED), true)
    return new TextDecoder().decode(data.get(tag.ALIAS))
  }
  asset.add = async data => {
    const bytes = data.get(tag.SECRET)
    assert.ok(bytes.byteLength <= 1024)
    assert.equal(data.get(tag.CONFLICT_RESOLUTION), asset.ConflictResolution.OVERWRITE)
    secrets.set(key(data), structuredClone(data))
  }
  asset.query = async data => {
    assert.equal(data.get(tag.RETURN_TYPE), asset.ReturnType.ALL)
    const found = secrets.get(key(data))
    if (!found) throw { code: asset.ErrorCode.NOT_FOUND }
    return [structuredClone(found)]
  }
  asset.remove = async data => {
    if (!secrets.delete(key(data))) throw { code: asset.ErrorCode.NOT_FOUND }
  }
  return { db, rdb, config, secrets }
}

test('主机地址与口令绑定，资产不泄漏到普通配置，支持 512 个 UTF-16 单元的中文和表情', async t => {
  const { db, config, secrets } = storage(t)
  const vault = new Vault()
  await vault.open({})
  await vault.configure('last', host.id)
  await vault.write('device', 'hosts', { data: [host, other] })
  const secret = '资料'.repeat(256)
  await vault.remember(host, secret)
  assert.equal(await vault.token(host), secret)
  assert.equal(await vault.token({ ...host, address: 'https://wrong.example' }), '')
  await vault.remember(host, '🚀'.repeat(256))
  assert.equal(await vault.token(host), '🚀'.repeat(256))
  assert.equal(secrets.size, 1)
  assert.equal([...secrets.keys()][0], 'codex.remote.' + host.id)
  await assert.rejects(vault.remember(host, 'x'.repeat(513)))
  await vault.remember(other, '  固定口令  ')
  const another = new Vault()
  await another.open({})
  assert.equal(another.setting('last'), host.id)
  assert.equal(await another.token(other), '  固定口令  ')
  await another.forget(host)
  await another.forget(host)
  assert.equal(await another.token(host), '')
  assert.equal(await another.token(other), '  固定口令  ')
  assert.deepEqual([...config], [['last', host.id]])
  const result = db.prepare('SELECT value FROM records').all()
  assert.equal(result.length, 1)
  assert.deepEqual(JSON.parse(result[0].value), { data: [host, other] })
})

test('延迟完成的旧口令删除操作不会在新登录后覆盖新值，查询与更新使用同一顺序', async t => {
  storage(t)
  const vault = new Vault()
  await vault.open({})
  await vault.remember(host, 'old')
  const clear = asset.remove
  let release
  asset.remove = async data => {
    await new Promise(resolve => { release = resolve })
    await clear(data)
  }
  const deletion = vault.forget(host)
  const login = vault.remember(host, 'new')
  const query = vault.token(host)
  await new Promise(resolve => setImmediate(resolve))
  release()
  await Promise.all([deletion, login])
  assert.equal(await query, 'new')
  assert.equal(await vault.token(host), 'new')
})

test('草稿快照不受调用者后续修改影响，引号和 SQL 片段作为普通值存储，主机隔离', async t => {
  const { rdb } = storage(t)
  const vault = new Vault()
  await vault.open({})
  const name = "draft:'; DROP TABLE records; --"
  const draft = { text: '最初', files: [{ id: 'one' }] }
  const saveFirst = vault.write(host.address, name, draft)
  draft.text = '随后'
  draft.files[0].id = 'two'
  const readFirst = vault.read(host.address, name)
  const saveNext = vault.write(host.address, name, draft)
  await Promise.all([saveFirst, saveNext])
  assert.deepEqual(await readFirst, { text: '最初', files: [{ id: 'one' }] })
  assert.deepEqual(await vault.read(host.address, name), draft)
  assert.deepEqual(await vault.read(other.address, name), {})
  assert.equal(rdb.closed, 3)
})

test('台账写入失败返回给调用者，后续任务仍可继续，损坏的读取仍释放游标', async t => {
  const { db, rdb } = storage(t)
  const vault = new Vault()
  await vault.open({})
  const pending = { data: [{ id: 'send-one', threadId: 'thread' }] }
  const execute = rdb.executeSql
  rdb.executeSql = async () => { throw new Error('磁盘已满') }
  await assert.rejects(vault.write(host.address, 'operations', pending), /磁盘已满/)
  rdb.executeSql = execute
  await vault.write(host.address, 'operations', pending)
  assert.deepEqual(await vault.read(host.address, 'operations'), pending)
  for (const invalid of ['{', 'false', 'null', '[]']) {
    db.prepare('UPDATE records SET value=?').run(invalid)
    await assert.rejects(vault.read(host.address, 'operations'))
  }
  assert.equal(rdb.closed, 5)
})

test('系统错误和凭据不存在分开处理，禁止暴露底层错误明文', async t => {
  storage(t)
  const vault = new Vault()
  await vault.open({})
  assert.equal(await vault.token(host), '')
  asset.query = async () => { throw { code: 24000005, message: 'private' } }
  asset.remove = async () => { throw { code: 24000008, message: 'private' } }
  await assert.rejects(vault.token(host), /^Error: 无法读取保存的口令$/)
  await assert.rejects(vault.forget(host), /^Error: 无法删除保存的口令$/)
  await assert.rejects(vault.forget({}), /^Error: 无法删除保存的口令$/)
})
