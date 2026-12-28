import { fileUri } from '@kit.CoreFileKit'
import { Remote, Row, flag, str } from '../network/Remote'
import { cacheId } from './Attachments'
import { discard, Transfer } from './Transfer'

// 每份主机预览独占一个随机命名的沙箱文件。主机路径只进入已认证的文件接口，
// 不交给手机的 Image 组件，也不与全屏预览、下载原件或待发送草稿共用文件。
export class Thumbnail {
  readonly path: string
  readonly ready: Promise<string>
  readers: number = 1
  loaded: boolean = false
  private cache: string = ''
  private task: Transfer = new Transfer()

  constructor(api: Remote, directory: string, path: string) {
    this.path = path
    this.ready = this.read(api, directory)
  }

  private async read(api: Remote, directory: string): Promise<string> {
    let target = ''
    try {
      target = directory + '/thumb-' + cacheId() + '.bin'
      // 主机的 preview=image 已执行自动预览大小限制。失败时保持可点击的占位，
      // 不自动回退到 download=1，以免在滑动消息时下载大图或普通文件。
      const source: Row = { 'kind': 'local', 'path': this.path }
      const mime = await this.task.download(api, source, target, true, -1, () => {})
      this.task.check()
      if (!mime.startsWith('image/')) return ''
      const uri = fileUri.getUriFromPath(target)
      this.cache = target
      this.loaded = true
      return uri
    } catch (_) {
      return ''
    } finally {
      // 取消可能与文件写完同时发生。只有成功交给卡片的文件才留到缓存回收时删除。
      if (!this.loaded) await discard(target)
    }
  }

  dispose(): void {
    this.task.cancel()
    discard(this.cache)
    this.cache = ''
  }
}

// 缓存与一次聊天页面同寿命。已显示的图片共享同一请求，滑回历史时最多复用
// 最近的 24 个预览。仍在屏幕上的图片不能被淘汰，否则解码器可能读到已删文件。
export class ThumbnailCache {
  private api: Remote
  private directory: string
  private entries: Thumbnail[] = []
  private closed: boolean = false

  constructor(api: Remote, directory: string) {
    this.api = api
    this.directory = directory
  }

  acquire(file: Row): Thumbnail | undefined {
    const path = str(file, 'path')
    if (this.closed || !this.directory || !path || !flag(file, 'image') || str(file, 'kind') !== 'local') {
      return undefined
    }
    const index = this.entries.findIndex((entry: Thumbnail) => entry.path === path)
    const entry = index < 0 ? new Thumbnail(this.api, this.directory, path) : this.entries.splice(index, 1)[0]
    if (index >= 0) entry.readers++
    this.entries.push(entry)
    this.trim()
    return entry
  }

  release(entry: Thumbnail): void {
    if (this.closed) return
    entry.readers--
    this.trim()
  }

  private trim(): void {
    // 未加载完成的图离屏后立即取消；失败项同样移除，以便下次可见时重新尝试。
    for (let i = 0; i < this.entries.length;) {
      const entry = this.entries[i]
      if (!entry.readers && (!entry.loaded || this.entries.length > 24)) {
        this.entries.splice(i, 1)
        entry.dispose()
      } else {
        i++
      }
    }
  }

  close(): void {
    this.closed = true
    for (const entry of this.entries) entry.dispose()
    this.entries = []
  }
}
