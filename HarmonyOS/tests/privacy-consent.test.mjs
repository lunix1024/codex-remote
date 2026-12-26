// 运行正式的同意记录代码，政策正文、资源管理器和系统偏好全部使用内存样例。
// 测试不依赖随包政策的具体文案，也无需读取手机的主机列表或访问口令。
import test from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { stripTypeScriptTypes } from 'node:module'

const source = readFileSync(new URL('../entry/src/main/ets/storage/PrivacyConsent.ets', import.meta.url), 'utf8')
  .replace(/^import .* from .*$/gm, '').replace(/^export /gm, '')
const loadClass = new Function('preferences', 'util', stripTypeScriptTypes(source) + '\nreturn PrivacyConsent')
const original = '测试政策\n\n仅连接你的电脑。'
const updated = '测试政策\n\n仅连接你授权的电脑。'

function fixture() {
  // 区分 putSync 修改的进程缓存与 flush 成功后的持久化内容。重新创建页面
  // 仍会读到缓存，而重新启动应用只能读到上一次成功落盘的数据。
  let disk = new Map()
  let cache = new Map()
  const store = {
    getSync: (key, fallback) => cache.get(key) ?? fallback,
    putSync: (key, value) => cache.set(key, value),
    deleteSync: key => cache.delete(key),
    async flush() { disk = new Map(cache) }
  }
  const preferences = {
    async getPreferences(_, options) {
      assert.equal(options.name, 'privacy')
      return store
    }
  }
  const PrivacyConsent = loadClass(preferences, {
    TextDecoder: { create: (format, options) => ({
      decodeToString: bytes => new TextDecoder(format, options).decode(bytes)
    }) }
  })
  function context(text) {
    return { resourceManager: {
      async getRawFileContent(name) {
        assert.equal(name, 'privacy.md')
        return typeof text === 'string' ? new TextEncoder().encode(text) : text
      }
    } }
  }
  function restart() {
    cache = new Map(disk)
    return new PrivacyConsent()
  }
  return { PrivacyConsent, context, store, restart }
}

test('首次使用须明确同意，重启和政策相同的功能升级均沿用同意结果', async () => {
  const { restart, context } = fixture()
  const choice = restart()
  await assert.rejects(choice.setAccepted(true), /尚未加载/)
  assert.equal(await choice.load(context(original)), false)
  assert.equal(choice.policy, original)
  assert.equal(await restart().load(context(original)), false, '阅读本身不会记录同意')
  const reader = restart()
  await reader.load(context(original))
  await reader.setAccepted(true)
  assert.equal(await restart().load(context('\n' + original + '\n')), true)
})

test('政策正文改变后重新确认，新记录只适用于本次政策，撤回后新旧版本都不可自动恢复', async () => {
  const { restart, context } = fixture()
  const choice = restart()
  await choice.load(context(original))
  await choice.setAccepted(true)
  const upgrade = restart()
  assert.equal(await upgrade.load(context(updated)), false)
  assert.equal(upgrade.policy, updated)
  await upgrade.setAccepted(true)
  assert.equal(await restart().load(context(original)), false)
  const current = restart()
  assert.equal(await current.load(context(updated)), true)
  await current.setAccepted(false)
  assert.equal(await restart().load(context(updated)), false)
  assert.equal(await restart().load(context(original)), false)
})

test('正文为空、编码损坏或读取偏好失败时，不能沿用上一次加载的正文和存储句柄', async () => {
  const { restart, store, context } = fixture()
  const choice = restart()
  for (const broken of [' \n\t', Uint8Array.of(0xff), updated]) {
    await choice.load(context(original))
    await choice.setAccepted(true)
    const read = store.getSync
    if (broken === updated) store.getSync = () => { throw new Error('无法读取偏好') }
    await assert.rejects(choice.load(context(broken)))
    assert.equal(choice.policy, '')
    await assert.rejects(choice.setAccepted(true), /尚未加载/)
    await assert.rejects(choice.setAccepted(false), /尚未加载/)
    store.getSync = read
  }
})

test('同意写盘失败清除临时缓存，新页面和冷启动都不能误认同意，重试可保存', async () => {
  const { PrivacyConsent, restart, store, context } = fixture()
  const choice = restart()
  await choice.load(context(original))
  const save = store.flush
  store.flush = async () => { throw new Error('存储空间不足') }
  await assert.rejects(choice.setAccepted(true), /无法保存隐私选择/)
  assert.equal(await new PrivacyConsent().load(context(original)), false)
  const retry = restart()
  assert.equal(await retry.load(context(original)), false)
  store.flush = save
  await retry.setAccepted(true)
  assert.equal(await restart().load(context(original)), true)
})

test('撤回写盘失败必须反馈，当前进程不再接受旧记录，重试成功后重启也需重新确认', async () => {
  const { PrivacyConsent, restart, store, context } = fixture()
  const choice = restart()
  await choice.load(context(original))
  await choice.setAccepted(true)
  const save = store.flush
  store.flush = async () => { throw new Error('存储空间不足') }
  await assert.rejects(choice.setAccepted(false), /无法保存隐私选择/)
  assert.equal(await new PrivacyConsent().load(context(original)), false)
  store.flush = save
  await choice.setAccepted(false)
  assert.equal(await restart().load(context(original)), false)
})
