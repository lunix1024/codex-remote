import { RemoteError, Row, str, rows, flag, num } from '../network/Protocol'

// 此文件只处理主机协议，不读取手机文件。主机路径永远是 /api/files 的参数，
// 即便路径长得像本机沙箱地址，也绝不交给 fileIo、Image 或系统 URI 打开。
export const MAX_ATTACHMENTS: number = 8
export const LARGE_BYTES: number = 20 * 1024 * 1024

function drive(value: string): boolean {
  return new RegExp('^[a-z]:[\\\\/]', 'i').test(value)
}

function unsupported(value: string): boolean {
  return new RegExp('[\\x00-\\x1f\\x7f]').test(value) || new RegExp('^[\\\\/]{2}').test(value) ||
    (!drive(value) && new RegExp('^[a-z][a-z\\d+.-]*:', 'i').test(value))
}

function decoded(value: string): string {
  try {
    return decodeURIComponent(value)
  } catch {
    // 旧版桌面产生的 Markdown 有时包含字面百分号；不将其误认成表单编码。
    return value
  }
}

// Markdown 相对路径以桌面当前项目目录为基准。将分隔符和点段转为主机形式，
// 结构化路径中的“%20”“+”“#L3”均为文件名的一部分，不做二次解码。
export function hostPath(source: string, cwd: string, raw: boolean = false): string {
  let value = source.trim()
  if (!value || value.startsWith('#') || value.startsWith('?')) {
    return ''
  }
  if (new RegExp('^file:', 'i').test(value)) {
    if (new RegExp('^file://(?!localhost/|/)', 'i').test(value)) {
      return ''
    }
    value = decoded(value.replace(new RegExp('^file:(?://(?:localhost)?)?', 'i'), '').split(new RegExp('[?#]'))[0])
  } else if (!raw) {
    value = decoded(value)
  }
  if (new RegExp('^/[a-z]:[\\\\/]', 'i').test(value)) {
    value = value.slice(1)
  }
  if (unsupported(value)) {
    return ''
  }
  if (!raw) {
    value = value.replace(new RegExp('#L\\d+(?:C\\d+)?(?:-L?\\d+(?:C\\d+)?)?$', 'i'), '').replace(new RegExp(':\\d+(?::\\d+)?$'), '')
  }
  if (!value) {
    return ''
  }
  if (!drive(value) && !value.startsWith('/')) {
    if (unsupported(cwd) || (!drive(cwd) && !cwd.startsWith('/'))) {
      return ''
    }
    value = cwd + '/' + value
  }
  const windows = drive(value)
  const separator = windows ? '\\' : '/'
  const root = windows ? value.slice(0, 2) + separator : '/'
  const parts = windows ? value.slice(3).split(new RegExp('[\\\\/]')) : value.slice(1).split('/')
  const path: string[] = []
  for (const part of parts) {
    if (part === '..') {
      path.pop()
    } else if (part && part !== '.') {
      path.push(part)
    }
  }
  return root + path.join(separator)
}

function basename(path: string): string {
  const parts = path.replace(new RegExp('\\\\', 'g'), '/').split('/')
  return parts[parts.length - 1] || '附件'
}

export function rasterMime(name: string): string {
  if (new RegExp('\\.png$', 'i').test(name)) {
    return 'image/png'
  }
  if (new RegExp('\\.jpe?g$', 'i').test(name)) {
    return 'image/jpeg'
  }
  if (new RegExp('\\.gif$', 'i').test(name)) {
    return 'image/gif'
  }
  return new RegExp('\\.webp$', 'i').test(name) ? 'image/webp' : ''
}

// 从最多 16 个 Base64 字符判断图片格式。不能只看 data: 声明，否则可把脚本或
// 非图片输入交给解码器；也不在聊天列表中把每张图片完整转换为二进制。
function dataMime(encoded: string): string {
  const alphabet = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/'
  const head: number[] = []
  let accumulator = 0
  let bits = 0
  for (let i = 0; i < Math.min(16, encoded.length); i++) {
    const n = alphabet.indexOf(encoded.charAt(i))
    if (n < 0) {
      break
    }
    accumulator = (accumulator << 6) | n
    bits += 6
    if (bits >= 8) {
      bits -= 8
      head.push((accumulator >>> bits) & 255)
    }
  }
  const header = head.map((code: number) => String.fromCharCode(code)).join('')
  if (header.startsWith('\x89PNG\r\n\x1a\n')) {
    return 'image/png'
  }
  if (header.startsWith('\xff\xd8\xff')) {
    return 'image/jpeg'
  }
  if (header.startsWith('GIF87a') || header.startsWith('GIF89a')) {
    return 'image/gif'
  }
  if (header.startsWith('RIFF') && header.slice(8, 12) === 'WEBP') {
    return 'image/webp'
  }
  return ''
}

function inlineImage(text: string, bare: boolean): string {
  const match = new RegExp('^data:(image/(?:png|jpeg|gif|webp));base64,', 'i').exec(text)
  if (!match && !bare) {
    return ''
  }
  const body = match ? text.slice(match[0].length) : text
  const remainder = body.length % 4
  if (!body || remainder === 1 || (remainder !== 0 && body.includes('=')) ||
    !new RegExp('^[A-Za-z0-9+/]+={0,2}$').test(body)) {
    return ''
  }
  const mime = dataMime(body)
  if (!mime || (match && mime !== match[1].toLowerCase())) {
    return ''
  }
  return 'data:' + mime + ';base64,' + body + (remainder ? '='.repeat(4 - remainder) : '')
}

function unavailable(name: string, image: boolean, reason: string): Row {
  return { 'kind': 'unavailable', 'name': name || (image ? '图片' : '附件'), 'image': image, 'reason': reason }
}

export function attachment(value: string, cwd: string, name: string = '', image: boolean = false,
  raw: boolean = false, allowBare: boolean = false): Row {
  const text = value.trim()
  const data = inlineImage(text, allowBare)
  if (data) {
    return { 'kind': 'data', 'name': name || '图片', 'image': true, 'url': data }
  }
  if (new RegExp('^data:', 'i').test(text)) {
    return unavailable(name, true, '仅支持有效的 PNG、JPEG、GIF 或 WebP 图片数据。')
  }
  // 外网图片始终使用不带主机 Cookie 的独立请求，禁止用户名和口令形式的 URL。
  if (new RegExp('^https?://[^@\\\\\\s/?#]+(?:[/?#][^\\\\\\s]*)?$', 'i').test(text)) {
    const remoteName = decoded(basename(text.split(new RegExp('[?#]'))[0]))
    return { 'kind': 'remote', 'name': name || remoteName, 'url': text, 'image': image || !!rasterMime(remoteName) }
  }
  const cloudId = allowBare && !drive(text) && !new RegExp('^(?:file:|/|\\.\\.?[\\\\/])', 'i').test(text) && !rasterMime(text)
  const path = cloudId ? '' : hostPath(text, cwd, raw)
  if (!path) {
    return unavailable(name, image, '缺少可读取的主机路径或有效图片数据，请在桌面查看。')
  }
  return { 'kind': 'local', 'name': name || basename(path), 'path': path, 'image': image || !!rasterMime(path) }
}

export function userAttachment(part: Row, cwd: string): Row {
  switch (str(part, 'type')) {
    case 'localImage':
      return attachment(str(part, 'path'), cwd, str(part, 'name'), true, true)
    case 'image':
      return attachment(str(part, 'url'), cwd, str(part, 'name'), true)
    case 'mention':
      return attachment(str(part, 'path'), cwd, str(part, 'name'), false, true)
    default:
      return {}
  }
}

export function toolAttachments(item: Row, cwd: string): Row[] {
  const directory = str(item, 'cwd') || cwd
  const kind = str(item, 'type')
  if (kind === 'imageView') {
    return [attachment(str(item, 'path'), directory, '', true, true)]
  }
  if (kind === 'imageGeneration') {
    const value = str(item, 'result')
    const saved = str(item, 'savedPath')
    const src = attachment(value, directory, '生成的图片', true, true, true)
    if (str(src, 'kind') === 'data') {
      return [src]
    }
    if (saved) {
      return [attachment(saved, directory, '生成的图片', true, true)]
    }
    return !value && str(item, 'status') === 'inProgress' ? [] : [src]
  }
  const result: Row[] = []
  for (const part of rows(item, kind === 'functionCallOutput' ? 'output' : 'contentItems')) {
    if (str(part, 'type') === 'inputImage' || str(part, 'type') === 'input_image') {
      result.push(attachment(str(part, 'imageUrl') || str(part, 'image_url'), directory, '工具图片', true))
    }
  }
  return result
}

export function saveName(source: Row): string {
  // 仅作为系统保存对话框的建议名称。展示标题可能是“架构图”，应优先从源路径取扩展名。
  let name = str(source, 'name')
  const kind = str(source, 'kind')
  const url = str(source, 'url')
  if (kind === 'local') {
    name = basename(str(source, 'path'))
  } else if (kind === 'remote') {
    const leaf = decoded(basename(url.split(new RegExp('[?#]'))[0]))
    if (leaf.includes('.')) {
      name = leaf
    }
  }
  name = name.replace(new RegExp('[\\x00-\\x1f\\x7f\\\\/:*?"<>|]', 'g'), '_').trim()
  if (!name || name === '.' || name === '..') {
    name = '附件'
  }
  if (kind === 'data' && !rasterMime(name)) {
    const mime = url.slice(11, 16).split(';')[0]
    name += '.' + (mime === 'jpeg' ? 'jpg' : mime)
  }
  const extension = new RegExp('\\.[a-z0-9]{1,12}$', 'i').exec(name)
  const suffix = extension ? extension[0] : ''
  let stem = (suffix ? name.slice(0, -suffix.length) : name).slice(0, 200).replace(new RegExp('[\\ud800-\\udbff]$'), '')
  // 系统文件名上限按字节计算。保留后缀，避免截断代理对。
  while (stem.length > 0 && encodeURIComponent(stem).replace(new RegExp('%[a-f0-9]{2}', 'ig'), 'X').length > 200) {
    stem = stem.slice(0, -1).replace(new RegExp('[\\ud800-\\udbff]$'), '')
  }
  return stem + suffix
}

export function bytesText(size: number): string {
  if (size < 1024) {
    return size + ' B'
  }
  if (size < 1024 * 1024) {
    return (size / 1024).toFixed(1) + ' KiB'
  }
  return (size / (1024 * 1024)).toFixed(1) + ' MiB'
}

// 覆盖挑选后的本地数据和重启后加载的草稿两种来源。只允许上传固定长度 ID
// 的受管副本，不能从外部路径、非法旧缓存或被篡改的路径拼接文件地址。
export function validId(id: string): boolean {
  return new RegExp('^[a-f0-9]{32}$').test(id)
}

export function uploadPath(thread: string, file: Row): string {
  if (!new RegExp('^[A-Za-z0-9-]+$').test(thread) || !validId(str(file, 'id'))) {
    throw new RemoteError('附件或会话编号无效，请重新选择。')
  }
  const name = str(file, 'name')
  if (!name || name === '.' || name === '..' || new RegExp('[\\x00-\\x1f\\x7f-\\x9f\\\\/:*?"<>|]').test(name) ||
    encodeURIComponent(name).replace(new RegExp('%[a-f0-9]{2}', 'ig'), 'X').length > 200) {
    throw new RemoteError('附件名称无效或过长，请重命名后重试。')
  }
  return '/api/threads/' + thread + '/attachments/' + str(file, 'id') + '?name=' + encodeURIComponent(name) +
    (flag(file, 'image') ? '&image=1' : '')
}

export function checkReceipt(file: Row, thread: string, result: Row): void {
  // 主机可能刚好切换了会话，或者返回的是另一上传的旧回执。检查所有标识和实收长度。
  if (str(result, 'id') !== str(file, 'id') || str(result, 'threadId') !== thread ||
    !str(result, 'path') || num(result, 'size', -1) !== num(file, 'size')) {
    throw new RemoteError('附件上传回执不匹配，请重试。')
  }
}

export function downloadPath(path: string, preview: boolean, size: number = -1): string {
  // 大文件确认必须绑定到这次看到的精确大小，避免文件被替换后沿用旧授权。
  return '/api/files?path=' + encodeURIComponent(path) +
    (preview ? '&preview=image' : '&download=1' + (size > LARGE_BYTES ? '&confirmedSize=' + size : ''))
}

// 只有主机路径本身是 HTML 才提供浏览器入口，聊天中的标题和外部链接不能替代真实路径。
export function isHtmlFile(source: Row): boolean {
  return str(source, 'kind') === 'local' && new RegExp('\\.html?$', 'i').test(str(source, 'path'))
}

// 客户端只拼接已登录主机的固定入口。票据放在片段中，既不透传连接凭据，也不接受任意跳转地址。
export function htmlPreviewUrl(address: string, response: Row): string {
  const ticket = str(response, 'ticket')
  if (ticket.length !== 43 || !new RegExp('^[A-Za-z0-9_-]+$').test(ticket)) {
    throw new RemoteError('主机没有返回有效的预览凭据，请更新主机后重试。')
  }
  return address + '/api/files/preview#' + ticket
}

// 没有总量时返回 -1，让界面显示不定进度。传输最后一块之后仍需核对缓存，
// 只有完成校验、进入保存阶段才显示 100%，包括合法的 0 字节文件。
export function downloadPercent(received: number, total: number, verified: boolean): number {
  if (verified) return 100
  if (total <= 0) return -1
  return Math.max(0, Math.min(99, Math.floor(received * 100 / total)))
}
