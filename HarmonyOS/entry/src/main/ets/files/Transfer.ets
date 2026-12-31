import { rcp } from '@kit.RemoteCommunicationKit'
import { fileIo as fs } from '@kit.CoreFileKit'
import { Remote, RemoteError, Row, obj, num, str } from '../network/Remote'
import { checkReceipt, uploadPath, bytesText, downloadPath, LARGE_BYTES } from './Sources'

// 只用于我们自己拼出的缓存文件。调用方不接受来自消息或未经校验的用户路径。
export async function discard(path: string): Promise<void> {
  if (path.length === 0) {
    return
  }
  try {
    await fs.unlink(path)
  } catch (_) {
    // 已被系统清理或文件正由预览占用。清理失败不得使已成功提交的消息进入重试。
  }
}

function ensureOk(code: number, operation: 'upload' | 'preview' | 'download', size: number = -1): void {
  if (code === 200) {
    return
  }
  let message = '附件请求失败（' + code + '），请稍后重试。'
  switch (code) {
    case 401:
      message = '登录已过期，请重新连接主机。'
      break
    case 403:
      message = '当前会话没有权限访问此文件。'
      break
    case 404:
      message = '文件不存在或主机不支持该功能。'
      break
    case 409:
      message = '附件已更改或过期，请重新选择。'
      break
    case 413:
      // RCP 将错误正文也写入临时文件。按请求方向和已查到的大小给出提示，
      // 避免读取任意网关返回的正文，或把只读预览的限制误报为上传缓存已满。
      if (operation === 'preview') {
        message = size > 1024 * 1024 && size <= LARGE_BYTES ?
          '文件大小为 ' + bytesText(size) + '，文本预览上限为 1 MiB。请下载原件后查看。' :
          '附件超过预览限制，请下载原件后查看。'
      } else if (operation === 'upload') {
        message = '上传受限，请检查主机上传缓存和网关大小限制。'
      } else {
        message = '原件超过下载限制，请在主机上查看。'
      }
      break
    case 415:
      message = operation === 'preview' ? '此格式暂不支持预览，下载原件后可用其他应用打开。' :
        '不支持该图片格式，请改用 PNG、JPEG、GIF 或 WebP。'
      break
  }
  throw new RemoteError(message, code)
}

/**
 * 只处理一个方向的一次传输。RCP 直接以沙箱文件为源或目标在原生层分块读写，
 * 协议仍是一个二进制请求，不能把每个数据块都 POST 给同一幂等附件编号。
 * 每笔传输单独建会话，让预览、下载和上传互不取消，也不会动到主界面的实时消息流。
 */
export class Transfer {
  private active?: rcp.Session
  private canceled: boolean = false
  private progressTimer: number = -1

  private clearProgressTimer(): void {
    if (this.progressTimer >= 0) clearTimeout(this.progressTimer)
    this.progressTimer = -1
  }

  cancel(): void {
    this.canceled = true
    this.clearProgressTimer()
    try {
      this.active?.cancel()
    } catch (_) {
      // 与请求完成同时取消时仍以 canceled 标志为准，禁止返回旧主机的回执。
    }
  }

  check(): void {
    if (this.canceled) {
      throw new RemoteError('已取消传输。')
    }
  }

  private session(headers: rcp.RequestHeaders, upload: boolean,
    report: (current: number, total: number) => void): rcp.Session {
    this.check()
    let updated = 0
    let received = 0
    let total = -1
    // 高频回调只保留最新值。若随后网络停顿，也要把最后一块计入界面，
    // 不能依赖下一块到达才更新，更不能在取消或结束后继续刷新。
    const flush = (): void => {
      this.clearProgressTimer()
      if (this.canceled || !this.active) return
      updated = Date.now()
      report(received, total)
    }
    const progress = (size: number, current: number): void => {
      if (this.canceled || !this.active || !Number.isSafeInteger(current) || current < 0) return
      received = current
      total = Number.isSafeInteger(size) && size > 0 ? size : -1
      const remaining = 150 - (Date.now() - updated)
      if (remaining <= 0 || current === total) {
        flush()
      } else if (this.progressTimer < 0) {
        this.progressTimer = setTimeout(flush, remaining)
      }
    }
    try {
      // 绝不跟随带 Cookie 的重定向，不启用明文网络日志。外网图片单独使用空请求头。
      // 仅订阅实际传输方向。GET 请求头的上传进度、POST 回执的下载进度不代表文件正文。
      const events: rcp.HttpEventsHandler = upload ? { onUploadProgress: progress } : { onDownloadProgress: progress }
      const session = rcp.createSession({
        headers: headers,
        requestConfiguration: {
          transfer: { autoRedirect: false, timeout: { connectMs: 15000, transferMs: 3600000 } },
          tracing: { httpEventsHandler: events }
        }
      })
      this.active = session
      return session
    } catch (_) {
      // 系统连接资源不足时，创建会话本身就可能同步抛错，此时还没有发送请求。
      // 不回显可能包含请求头的底层异常，也不清除尚未上传的本机草稿。
      throw new RemoteError('无法创建附件传输连接，请稍后重试。')
    }
  }

  private finish(): void {
    this.clearProgressTimer()
    try {
      this.active?.close()
    } catch (_) {
      // 若系统已释放会话，不覆盖业务层真正需要处理的文件或网络异常。
    }
    this.active = undefined
  }

  async upload(api: Remote, thread: string, draft: Row, cache: string, report: (label: string) => void): Promise<void> {
    const route = uploadPath(thread, draft)
    try {
      const stat = await fs.stat(cache)
      if (!stat.isFile() || stat.size !== num(draft, 'size', -1)) {
        throw new Error('invalid')
      }
    } catch (_) {
      throw new RemoteError('草稿中的附件已被清理或更改，请移除并重新选择。')
    }
    const headers: rcp.RequestHeaders = {
      'Cookie': api.cookieHeader(),
      'Content-Type': 'application/octet-stream',
      'Accept': 'application/json'
    }
    const session = this.session(headers, true, (current: number, total: number) => {
      report(total > 0 ? Math.min(100, Math.floor(100 * current / total)) + '%' : bytesText(current))
    })
    try {
      // 必须是 POST。主机不接受 multipart/form-data，也不能使用默认方法为 PUT 的快捷上传。
      const response = await session.post(api.address + route, new rcp.UploadFromFile(cache))
      this.check()
      ensureOk(response.statusCode, 'upload')
      const data = response.toJSON()
      if (!data) {
        throw new Error('上传回执缺失。')
      }
      checkReceipt(draft, thread, obj(data as Row, 'attachment'))
    } catch (error) {
      this.check()
      if (error instanceof RemoteError) {
        throw error
      }
      throw new RemoteError('上传未完成，请检查网络后重试。附件仍保留在草稿中。')
    } finally {
      this.finish()
    }
  }

  async download(api: Remote, source: Row, cache: string, preview: boolean, size: number,
    report: (current: number, total: number) => void): Promise<string> {
    const headers: rcp.RequestHeaders = {}
    let url = ''
    if (str(source, 'kind') === 'local') {
      headers['Cookie'] = api.cookieHeader()
      url = api.address + downloadPath(str(source, 'path'), preview, size)
    } else if (str(source, 'kind') === 'remote' && new RegExp('^https?://', 'i').test(str(source, 'url'))) {
      url = str(source, 'url')
    } else {
      throw new Error('未找到可读取的文件。')
    }
    // 原件有元数据可用于分块响应。压缩预览与原件大小不同，不能借用原件的分母。
    const session = this.session(headers, false, (current: number, total: number) => {
      report(current, total > 0 || preview ? total : size)
    })
    try {
      const target: rcp.DownloadToFile = { kind: 'file', file: cache }
      const response = await session.get(url, target)
      this.check()
      ensureOk(response.statusCode, preview ? 'preview' : 'download', size)
      // 预览可能经过压缩，只在请求原件时校验此前查询到的精确字节数。
      const result = await fs.stat(cache)
      if (!result.isFile() || (!preview && size >= 0 && result.size !== size)) {
        throw new Error('实际文件大小与主机提供的大小不一致。')
      }
      this.check()
      // 最后一块回调可能被系统合并或限频，校验文件长度后补齐准确的终值。
      report(result.size, result.size)
      const mime = response.headers['content-type'] ?? response.headers['Content-Type']
      return (typeof mime === 'string' ? mime : mime?.[0] ?? '').toLowerCase()
    } catch (error) {
      await discard(cache)
      this.check()
      if (error instanceof RemoteError) {
        throw error
      }
      throw new RemoteError('下载未完成，文件可能已更改。请检查网络和本机可用空间。')
    } finally {
      this.finish()
    }
  }
}
