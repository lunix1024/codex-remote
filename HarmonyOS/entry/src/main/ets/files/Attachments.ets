import { common } from '@kit.AbilityKit'
import { BusinessError } from '@kit.BasicServicesKit'
import { fileIo as fs, fileUri, picker } from '@kit.CoreFileKit'
import { util } from '@kit.ArkTS'
import { photoAccessHelper } from '@kit.MediaLibraryKit'
import { scanBarcode, scanCore } from '@kit.ScanKit'
import { Remote, RemoteError, Row, str } from '../network/Remote'
import { MAX_ATTACHMENTS, rasterMime, validId, uploadPath } from './Sources'
import { discard, Transfer } from './Transfer'

// 生成主机认可的 32 个小写十六进制字符。编号挑选时创建，在重试和恢复草稿时不变。
// 传输中断后，主机会按同一个编号、会话、名称与内容摘要判断是否已完成。
export function cacheId(): string {
  try {
    return util.generateRandomUUID(true).replace(new RegExp('-', 'g'), '').toLowerCase()
  } catch (_) {
    throw new RemoteError('暂时无法分配文件编号，请稍后重试。')
  }
}

export class Attachments {
  private context: common.UIAbilityContext
  private current?: Transfer

  constructor(context: common.UIAbilityContext) {
    this.context = context
  }

  async scan(): Promise<string> {
    try {
      // 使用系统界面扫描和相册识别，不持有相机权限。不要将原文写入日志或错误信息。
      const options: scanBarcode.ScanOptions = {
        scanTypes: [scanCore.ScanType.QR_CODE], enableMultiMode: false, enableAlbum: true
      }
      const result = await scanBarcode.startScanForResult(this.context, options)
      return result.originalValue.trim()
    } catch (error) {
      if ((error as BusinessError).code === 1000500002) {
        return ''
      }
      throw new RemoteError('无法启动扫码，请粘贴主机连接链接。')
    }
  }

  private draftPath(id: string): string {
    if (!validId(id)) {
      throw new Error('附件编号无效，请重新选择。')
    }
    return this.context.cacheDir + '/draft-' + id + '.bin'
  }

  private async stash(uri: string, images: boolean): Promise<Row> {
    // 沙箱目录由应用指定，文件名只用于展示及主机上传参数，绝不用于拼接手机文件路径。
    const name = new fileUri.FileUri(uri).name
    const imageType = rasterMime(name)
    if (images && !imageType) {
      throw new RemoteError('相册支持 PNG、JPEG、GIF 和 WebP。其他格式请从“文件”添加。')
    }
    const file: Row = {
      'id': cacheId(), 'name': name, 'image': !!imageType, 'mime': imageType || 'application/octet-stream'
    }
    const path = this.draftPath(str(file, 'id'))
    // 在读取用户文件前检查 Rust 主机的文件名限制，避免白白复制无法发送的大文件。
    uploadPath('check', file)
    try {
      const input = await fs.open(uri, fs.OpenMode.READ_ONLY)
      try {
        const stat = await fs.stat(input.fd)
        if (!stat.isFile()) {
          throw new Error('请选择文件。')
        }
        // 选择器授予临时 URI 访问权。草稿只记私有副本的编号，因此重启无需持久化 URI 授权。
        await fs.copyFile(input.fd, path)
        const copy = await fs.stat(path)
        if (stat.size >= 0 && copy.size !== stat.size) {
          throw new Error('文件在复制期间已改变。')
        }
        file['size'] = copy.size
        return file
      } finally {
        await fs.close(input)
      }
    } catch (_) {
      await discard(path)
      throw new RemoteError('附件读取失败，请检查文件是否可用以及本机剩余空间。')
    }
  }

  async pick(images: boolean, room: number): Promise<Row[]> {
    const count = Math.min(MAX_ATTACHMENTS, Math.floor(room))
    if (count < 1) {
      throw new RemoteError('每条消息最多添加 8 个附件。')
    }
    let uris: string[] = []
    try {
      if (images) {
        const options = new photoAccessHelper.PhotoSelectOptions()
        options.MIMEType = photoAccessHelper.PhotoViewMIMETypes.IMAGE_TYPE
        options.maxSelectNumber = count
        const chosen = await new photoAccessHelper.PhotoViewPicker().select(options)
        uris = chosen.photoUris
      } else {
        const options = new picker.DocumentSelectOptions()
        options.maxSelectNumber = count
        uris = await new picker.DocumentViewPicker(this.context).select(options)
      }
    } catch (_) {
      throw new RemoteError('无法打开系统选择器，请稍后重试。')
    }
    const result: Row[] = []
    try {
      // 一批选择要么全部加入，要么释放本批已复制的文件。不可影响上次选择成功的附件。
      for (const uri of uris.slice(0, count)) {
        result.push(await this.stash(uri, images))
      }
      return result
    } catch (error) {
      await this.release(result)
      if (error instanceof RemoteError) throw error
      throw new RemoteError('无法读取所选文件，请重新选择。')
    }
  }

  async release(files: Row[]): Promise<void> {
    for (const file of files) {
      const id = str(file, 'id')
      if (validId(id)) {
        await discard(this.draftPath(id))
      }
    }
  }

  cancel(): void {
    this.current?.cancel()
  }

  async upload(api: Remote, threadId: string, files: Row[], onProgress: (label: string) => void): Promise<string[]> {
    if (this.current) {
      throw new RemoteError('上一批附件仍在处理中。')
    }
    if (files.length > MAX_ATTACHMENTS) {
      throw new RemoteError('每条消息最多添加 8 个附件。')
    }
    const task = new Transfer()
    this.current = task
    const ids: string[] = []
    try {
      // 避免同时发起多笔大文件传输。仅当全部回执核对成功后才把 ID 交给消息发送逻辑。
      for (const file of files) {
        task.check()
        const id = str(file, 'id')
        const message = '正在上传 ' + (ids.length + 1) + '/' + files.length + ' · ' + str(file, 'name')
        onProgress(message)
        await task.upload(api, threadId, file, this.draftPath(id), (progress: string) => {
          onProgress(message + ' ' + progress)
        })
        task.check()
        ids.push(id)
      }
      return ids
    } finally {
      // 不在这里清理。发送消息还有可能失败或结果未知，只有明确回执或手动移除才释放草稿。
      this.current = undefined
    }
  }
}
