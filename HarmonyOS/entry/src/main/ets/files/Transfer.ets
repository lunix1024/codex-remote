import { rcp } from '@kit.RemoteCommunicationKit'
import { fileIo as fs } from '@kit.CoreFileKit'
import { Remote, RemoteError, Row, obj, num, str } from '../network/Remote'
import { checkReceipt, uploadPath, bytesText, downloadPath } from './Sources'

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

function ensureOk(code: number): void {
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
      message = '附件过大或主机缓存已满，请查看原件或清理主机缓存。'
      break
    case 415:
      message = '不支持该图片格式，请改用 PNG、JPEG、GIF 或 WebP。'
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

  cancel(): void {
    this.canceled = true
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

  private session(headers: rcp.RequestHeaders, report: (label: string) => void): rcp.Session {
    this.check()
    let updated = 0
    const progress = (size: number, current: number): void => {
      const now = Date.now()
      if (this.canceled || (now - updated < 150 && current !== size)) {
        return
      }
      updated = now
      report(size > 0 ? Math.min(100, Math.floor(100 * current / size)) + '%' : bytesText(current))
    }
    try {
      // 绝不跟随带 Cookie 的重定向，不启用明文网络日志。外网图片单独使用空请求头。
      const session = rcp.createSession({
        headers: headers,
        requestConfiguration: {
          transfer: { autoRedirect: false, timeout: { connectMs: 15000, transferMs: 3600000 } },
          tracing: { httpEventsHandler: { onUploadProgress: progress, onDownloadProgress: progress } }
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
    const session = this.session(headers, report)
    try {
      // 必须是 POST。主机不接受 multipart/form-data，也不能使用默认方法为 PUT 的快捷上传。
      const response = await session.post(api.address + route, new rcp.UploadFromFile(cache))
      this.check()
      ensureOk(response.statusCode)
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
    report: (label: string) => void): Promise<string> {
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
    const session = this.session(headers, report)
    try {
      const target: rcp.DownloadToFile = { kind: 'file', file: cache }
      const response = await session.get(url, target)
      this.check()
      ensureOk(response.statusCode)
      // 预览可能经过压缩，只在请求原件时校验此前查询到的精确字节数。
      const result = await fs.stat(cache)
      if (!result.isFile() || (!preview && size >= 0 && result.size !== size)) {
        throw new Error('实际文件大小与主机提供的大小不一致。')
      }
      this.check()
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
