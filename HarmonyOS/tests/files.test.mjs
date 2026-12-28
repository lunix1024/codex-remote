// 对照 src/uploads.rs 与 src/server.rs 的协议。直接加载生产代码，仅在系统边界替换
// RCP、文件管理器和扫码器，不需要手机授权，也不会读写本机真实文件。
import test from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { stripTypeScriptTypes } from 'node:module'

const source = name => readFileSync(new URL('../entry/src/main/ets/' + name + '.ets', import.meta.url),
  'utf8').replace(/^import .* from .*$/gm, '')
const stubs = [
  'export const fs = { OpenMode: { READ_ONLY: 1 } }',
  'export const rcp = { UploadFromFile: class { constructor(path) { this.path = path } } }',
  'export const util = { generateRandomUUID: () => "1B".repeat(16) }',
  'const fileUri = { getUriFromPath: path => "file://" + path, FileUri: class { constructor(uri) { this.name = uri.split("/").pop() } } }',
  'export const picker = {}, scanBarcode = {}, scanCore = { ScanType: { QR_CODE: 9 } }'
].join('\n')
const body = stubs + '\n' + stripTypeScriptTypes(
  ['network/Protocol', 'files/Sources', 'files/Transfer', 'files/Attachments', 'files/Thumbnails'].map(source).join('\n'))
const { attachment, toolAttachments, userAttachment, saveName, hostPath, uploadPath, checkReceipt, downloadPath,
  LARGE_BYTES, Transfer, Attachments, ThumbnailCache, fs, rcp, picker, scanBarcode } =
  await import('data:text/javascript;base64,' + Buffer.from(body).toString('base64'))

test('两种桌面路径、真实文件名、行号、空格和百分号分别处理', () => {
  assert.equal(hostPath('file:///C:/a%20b/中文.md#L4C9', ''), 'C:\\a b\\中文.md')
  assert.equal(hostPath('../t%20x/%2520+z.md#L3-L5', '/a/b'), '/a/t x/%20+z.md')
  assert.equal(hostPath('..\\src\\main.rs:44:10', 'D:\\src\\nested'), 'D:\\src\\src\\main.rs')
  assert.equal(hostPath('file://localhost/源码/文件.md', ''), '/源码/文件.md')
  assert.equal(hostPath('/a/+%20#L3', '', true), '/a/+%20#L3')
  for (const path of ['//share/x', '\\\\share\\x', 'file://remote/文档', 'file:////srv', 'x%0ay',
    'command:run', 'https://host', 'data:x', 'ftp://server', '/path\0file']) {
    assert.equal(hostPath(path, '/src'), '', path)
  }
})

test('用户及工具附件区分主机文件、内联、外网图片和不可恢复的云端编号', () => {
  assert.deepEqual(userAttachment({ type: 'localImage', path: '目录/%20.jpg' }, '/tmp'),
    { kind: 'local', image: true, path: '/tmp/目录/%20.jpg', name: '%20.jpg' })
  assert.deepEqual(userAttachment({ type: 'text' }, ''), {})
  const data = 'data:image/png;base64,iVBORw0KGgo='
  const inline = toolAttachments({ type: 'imageGeneration', result: 'iVBORw0KGgo', savedPath: '/other.png' }, '')[0]
  assert.equal(inline.url, data)
  assert.equal(saveName(inline), '生成的图片.png')
  assert.equal(toolAttachments({ type: 'imageGeneration', result: 'abc123' }, '/code')[0].kind, 'unavailable')
  assert.equal(toolAttachments({ type: 'imageGeneration', result: 'abc123', savedPath: '/img.png' }, '')[0].path,
    '/img.png')
  assert.equal(attachment(data.replace('png', 'jpeg'), '').kind, 'unavailable')
  assert.equal(attachment('https://someone:password@host/image.png', '').kind, 'unavailable')
  assert.equal(attachment('data:image/svg+xml;base64,eA==', '').kind, 'unavailable')
  assert.equal(toolAttachments({ type: 'functionCallOutput', output: [
    { type: 'input_image', image_url: 'https://host/a.jpg' }] }, '')[0].kind, 'remote')
})

test('保存建议名取真实后缀、清理分隔符、保留长中文文件名后缀', () => {
  assert.equal(saveName(attachment('/src/x.png', '', '图示')), 'x.png')
  assert.equal(saveName(attachment('https://x/a%20b%2Fc.jpg?q=1', '')), 'a b_c.jpg')
  const name = saveName(attachment('/资料/' + '文档🚀'.repeat(100) + '.pdf', ''))
  assert.ok(Buffer.byteLength(name) <= 204)
  assert.ok(name.endsWith('.pdf'))
})

const draft = { id: '1b'.repeat(16), name: '中文 &+%.png', size: 3, image: true }
const receipt = { ...draft, threadId: 'abc-1', path: '/tmp/upload.png' }
const api = { address: 'https://host:3210', cookieHeader: () => 'session=private' }

test('上传请求严格对齐主机，重试保留编号，非法草稿不得拼成本机路径', () => {
  assert.equal(uploadPath('abc-1', draft),
    '/api/threads/abc-1/attachments/' + draft.id + '?name=' + encodeURIComponent(draft.name) + '&image=1')
  for (const name of ['a/b', 'a\\b', 'a|b', '.', '..', '中'.repeat(67), 'a\0b']) {
    assert.throws(() => uploadPath('abc-1', { ...draft, name }))
  }
  assert.throws(() => uploadPath('abc/1', draft))
  assert.throws(() => uploadPath('abc-1', { ...draft, id: '../something' }))
  checkReceipt(draft, 'abc-1', receipt)
  for (const change of [{ id: '2' }, { path: '' }, { size: 2 }, { threadId: 'other' }]) {
    assert.throws(() => checkReceipt(draft, 'abc-1', { ...receipt, ...change }))
  }
})

test('只给明确确认过的主机原件附带字节数，压缩预览不借用确认', () => {
  const path = 'D:\\项目\\1+2%.txt'
  const prefix = '/api/files?path=' + encodeURIComponent(path)
  assert.equal(downloadPath(path, true, LARGE_BYTES + 1), prefix + '&preview=image')
  assert.equal(downloadPath(path, false, LARGE_BYTES), prefix + '&download=1')
  assert.equal(downloadPath(path, false, LARGE_BYTES + 1), prefix + '&download=1&confirmedSize=20971521')
})

function setup(contentType = 'image/png') {
  const calls = []
  const paths = []
  fs.stat = async () => ({ size: 3, isFile: () => true })
  fs.unlink = async path => paths.push(path)
  rcp.createSession = options => {
    const call = {
      options,
      async post(url, body) {
        Object.assign(call, { url, body })
        return { statusCode: 200, toJSON: () => ({ attachment: receipt }) }
      },
      async get(url, target) {
        Object.assign(call, { url, target })
        return { statusCode: 200, headers: { 'Content-Type': contentType } }
      },
      close() { call.closed = true }
    }
    calls.push(call)
    return call
  }
  return { calls, paths }
}

test('聊天缩略图仅向当前主机请求图片预览，相同路径共享传输，退出会话清理副本', async () => {
  const { calls, paths } = setup()
  const cache = new ThumbnailCache(api, '/cache')
  const image = userAttachment({ type: 'localImage', path: '/照片/1 + 2.jpg' }, '')
  const first = cache.acquire(image)
  const second = cache.acquire({ ...image, name: '照片' })
  assert.equal(first, second)
  assert.equal(await first.ready, 'file:///cache/thumb-' + draft.id + '.bin')
  assert.equal(calls.length, 1)
  assert.equal(calls[0].url, api.address + '/api/files?path=' + encodeURIComponent(image.path) + '&preview=image')
  assert.equal(calls[0].options.headers.Cookie, 'session=private')
  assert.equal(calls[0].options.requestConfiguration.transfer.autoRedirect, false)
  cache.release(first)
  cache.release(second)
  assert.equal(cache.acquire(image), first)
  assert.deepEqual(paths, [])
  cache.close()
  assert.deepEqual(paths, ['/cache/thumb-' + draft.id + '.bin'])
  assert.equal(cache.acquire(image), undefined)
})

test('外网链接、不可用图片、内联图和普通文档不会触发主机缩略图传输', () => {
  const { calls } = setup()
  const cache = new ThumbnailCache(api, '/cache')
  for (const value of ['https://example.org/private.jpg', '', 'data:image/png;base64,iVBORw0KGgo=', '/doc.txt']) {
    assert.equal(cache.acquire(attachment(value, '')), undefined)
  }
  assert.equal(calls.length, 0)
})

test('缩略图在滚出屏幕后取消未完成的传输，迟到的结果不可用，重新进入时可以重试', async () => {
  const { calls, paths } = setup()
  const cache = new ThumbnailCache(api, '/cache')
  const photo = attachment('/1.jpg', '')
  const first = cache.acquire(photo)
  const second = cache.acquire(photo)
  cache.release(first)
  assert.equal(calls[0].closed, undefined)
  cache.release(second)
  assert.equal(await first.ready, '')
  assert.ok(paths.includes('/cache/thumb-' + draft.id + '.bin'))
  assert.ok(await cache.acquire(photo).ready)
  assert.equal(calls.length, 2)
  cache.close()
})

test('主机返回非图片时清理预览，不拿文本解码或自动下载原件', async () => {
  const { calls, paths } = setup('text/plain; charset=utf-8')
  const cache = new ThumbnailCache(api, '/cache')
  const item = cache.acquire(attachment('/example.png', ''))
  assert.equal(await item.ready, '')
  cache.release(item)
  assert.equal(calls.length, 1)
  assert.ok(calls[0].url.endsWith('&preview=image'))
  assert.deepEqual(paths, ['/cache/thumb-' + draft.id + '.bin'])
})

test('超过 24 张图片时只淘汰离屏预览，仍在屏幕上的图片不重复请求', async () => {
  const { calls, paths } = setup()
  const cache = new ThumbnailCache(api, '/cache')
  const photo = attachment('/first.jpg', '')
  const visible = cache.acquire(photo)
  await visible.ready
  for (let i = 0; i < 24; i++) {
    const item = cache.acquire(attachment('/' + i + '.jpg', ''))
    await item.ready
    cache.release(item)
  }
  assert.equal(paths.length, 1)
  assert.equal(cache.acquire(photo), visible)
  assert.equal(calls.length, 25)
  cache.close()
  assert.equal(paths.length, 25)
})

test('系统扫码取消静默返回，失败不暴露二维码', async () => {
  const files = new Attachments({ cacheDir: '/cache' })
  scanBarcode.startScanForResult = async (_, options) => {
    assert.deepEqual(options.scanTypes, [9])
    return { originalValue: ' http://host/#token=x ' }
  }
  assert.equal(await files.scan(), 'http://host/#token=x')
  scanBarcode.startScanForResult = async () => { throw { code: 1000500002 } }
  assert.equal(await files.scan(), '')
  scanBarcode.startScanForResult = async () => { throw new Error('private') }
  await assert.rejects(files.scan(), /粘贴主机连接链接/)
})

test('挑选后断开原始 URI，重启仍以相同上传编号发送，清理只删除受管副本', async () => {
  const { calls, paths } = setup()
  const files = new Attachments({ cacheDir: '/cache' })
  const path = '/cache/draft-' + draft.id + '.bin'
  picker.DocumentSelectOptions = class {}
  picker.DocumentViewPicker = class {
    async select(options) {
      assert.equal(options.maxSelectNumber, 1)
      return ['file:///user/' + draft.name]
    }
  }
  fs.open = async () => ({ fd: 1 })
  fs.copyFile = async (from, to) => { assert.equal(from, 1); assert.equal(to, path) }
  fs.close = async () => {}
  const items = await files.pick(false, 1)
  assert.equal(items.length, 1)
  assert.equal(items[0].id, draft.id)
  assert.equal(items[0].size, 3)
  assert.ok(!JSON.stringify(items).includes('/user/'))
  const restored = new Attachments({ cacheDir: '/cache' })
  const serialized = JSON.parse(JSON.stringify(items))
  assert.deepEqual(await restored.upload(api, 'abc-1', serialized, () => {}), [draft.id])
  assert.equal(calls[0].url, api.address + uploadPath('abc-1', draft))
  assert.equal(calls[0].body.path, path)
  assert.equal(calls[0].options.headers['Content-Type'], 'application/octet-stream')
  assert.equal(calls[0].options.requestConfiguration.transfer.autoRedirect, false)
  assert.equal(calls[0].closed, true)
  assert.deepEqual(paths, [])
  await restored.release([...items, { id: '../../user' }])
  assert.deepEqual(paths, [path])
})

test('外网预览不携带主机 Cookie，原件大小有变化只清理临时文件', async () => {
  const { calls, paths } = setup()
  const task = new Transfer()
  const remote = attachment('https://external/photo.png', '')
  await task.download(api, remote, '/tmp/img', true, -1, () => {})
  assert.deepEqual(calls[0].options.headers, {})
  assert.equal(calls[0].options.requestConfiguration.transfer.autoRedirect, false)
  assert.ok(calls[0].closed)
  await assert.rejects(task.download(api, attachment('/home/a', ''), '/tmp/cache', false, 8, () => {}))
  assert.equal(calls[1].options.headers.Cookie, 'session=private')
  assert.equal(calls[1].url, 'https://host:3210/api/files?path=%2Fhome%2Fa&download=1')
  assert.deepEqual(paths, ['/tmp/cache'])
})

test('系统创建附件会话失败时不泄漏请求头、不删草稿，恢复后可重新上传', async () => {
  const { paths } = setup()
  const files = new Attachments({ cacheDir: '/cache' })
  rcp.createSession = options => { throw new Error(JSON.stringify(options.headers)) }
  const safeMessage = error => error.message === '无法创建附件传输连接，请稍后重试。'
  await assert.rejects(files.upload(api, 'abc-1', [draft], () => {}), safeMessage)
  await assert.rejects(new Transfer().download(api, attachment('/home/a', ''), '/tmp/cache', false, 3, () => {}), safeMessage)
  assert.deepEqual(paths, [])
  setup()
  assert.deepEqual(await files.upload(api, 'abc-1', [draft], () => {}), [draft.id])
})

test('取消传输后丢弃迟到的成功回执，保留草稿可再次发送', async () => {
  const { paths } = setup()
  let deliver
  let closed = false
  let cancelled = false
  rcp.createSession = () => ({
    post: () => new Promise(resolve => { deliver = resolve }),
    cancel: () => { cancelled = true },
    close: () => { closed = true }
  })
  const files = new Attachments({ cacheDir: '/cache' })
  const upload = files.upload(api, 'abc-1', [draft], () => {})
  await new Promise(resolve => setImmediate(resolve))
  files.cancel()
  deliver({ statusCode: 200, toJSON: () => ({ attachment: receipt }) })
  await assert.rejects(upload, /已取消/)
  assert.ok(closed && cancelled)
  assert.deepEqual(paths, [])
  setup()
  assert.deepEqual(await files.upload(api, 'abc-1', [draft], () => {}), [draft.id])
})
