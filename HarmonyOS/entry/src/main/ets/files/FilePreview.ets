import { common } from '@kit.AbilityKit'
import { util } from '@kit.ArkTS'
import { fileIo as fs, fileUri, picker } from '@kit.CoreFileKit'
import { Remote, RemoteError, Row, str, num, flag } from '../network/Remote'
import { bytesText, LARGE_BYTES, saveName } from './Sources'
import { cacheId } from './Attachments'
import { uiText } from '../components/Typography'
import { accent, action, fill, Glyph, ink, line, muted, paper, tint } from '../components/Palette'
import { discard, Transfer } from './Transfer'

/**
 * 在前台按需显示一个附件，不在列表滚动时预取外网资源。临时文件由本组件独占，
 * 页面离开、用户关闭、任务取消或报错均删除；保存位置完全由系统文件选择器决定。
 */
@Component
export struct FilePreview {
  @Prop dark: boolean = false
  api?: Remote
  source: Row = {}
  onClose: () => void = () => {}

  @State private picture: string = ''
  @State private text: string = ''
  @State private notice: string = ''
  @State private progress: string = ''
  @State private busy: boolean = false
  @State private saving: boolean = false
  @State private showingOriginal: boolean = false
  @State private originalSize: number = -1
  @State private previewSize: number = -1
  @State private waiting: number = -1
  @State private scaleValue: number = 1
  @State private x: number = 0
  @State private y: number = 0
  private scaleStart: number = 1
  private xStart: number = 0
  private yStart: number = 0
  private previewFile: string = ''
  private originalFile: string = ''
  private widthVp: number = 0
  private heightVp: number = 0
  private active?: Transfer
  private disposed: boolean = false

  aboutToAppear(): void {
    if (str(this.source, 'kind') === 'unavailable') {
      this.notice = str(this.source, 'reason', '该附件不可读取。')
    } else if (str(this.source, 'kind') === 'remote') {
      this.notice = '这是外部图片。查看或下载时会连接图片来源网站。'
    } else {
      this.open(false)
    }
  }

  aboutToDisappear(): void {
    this.disposed = true
    this.active?.cancel()
    discard(this.previewFile)
    discard(this.originalFile)
  }

  private clearZoom(): void {
    this.scaleValue = 1
    this.x = 0
    this.y = 0
  }

  // 缩放基于可视区中心，平移的最大距离由当前缩放倍数决定，避免放大后把图片完全拖走。
  private move(x: number, y: number): void {
    const dx = this.widthVp * (this.scaleValue - 1) / 2
    const dy = this.heightVp * (this.scaleValue - 1) / 2
    this.x = Math.min(dx, Math.max(-dx, x))
    this.y = Math.min(dy, Math.max(-dy, y))
  }

  private displayImage(original: boolean): void {
    const path = original ? this.originalFile : this.previewFile
    if (!path || this.disposed) return
    try {
      // URI 转换可能因文件系统异常失败。先获得可展示地址再提交状态，
      // 否则原图无法读取时会把旧预览错标成原图。
      const uri = fileUri.getUriFromPath(path)
      this.clearZoom()
      this.notice = ''
      this.showingOriginal = original
      this.picture = uri
    } catch (_) {
      this.notice = '无法读取图片缓存，请关闭后重新打开。'
    }
  }

  private canViewOriginal(): boolean {
    // 当前传输接口不暴露压缩标头，以大小有差异为切换依据。外部图片与内联图
    // 已经按原件读取；超限文件只能走经过确认的下载流程，不能当大图直接解码。
    return str(this.source, 'kind') === 'local' && this.originalSize > 0 &&
      this.originalSize <= LARGE_BYTES && this.previewSize !== this.originalSize &&
      (this.previewSize >= 0 || flag(this.source, 'image'))
  }

  private toggleOriginal(): void {
    if (this.busy || this.disposed || !this.canViewOriginal()) return
    if (this.showingOriginal && this.previewFile) this.displayImage(false)
    else if (this.originalFile) this.displayImage(true)
    else this.open(false, -1, true)
  }

  private context(): common.UIAbilityContext {
    return this.getUIContext().getHostContext() as common.UIAbilityContext
  }

  private async chooseDestination(path: string, task: Transfer): Promise<void> {
    task.check()
    const choose = new picker.DocumentViewPicker(this.context())
    const options = new picker.DocumentSaveOptions()
    options.newFileNames = [saveName(this.source)]
    const selected = await choose.save(options)
    task.check()
    if (selected.length === 0) {
      this.notice = '已取消保存。'
      return
    }
    // 只打开选择器授予的目标。取消、清理路径仅针对私有缓存，绝不删除用户选定的文件。
    this.progress = '正在保存…'
    try {
      const destination = await fs.open(selected[0], fs.OpenMode.WRITE_ONLY | fs.OpenMode.TRUNC)
      try {
        await fs.copyFile(path, destination.fd)
      } finally {
        await fs.close(destination)
      }
    } catch (_) {
      throw new RemoteError('保存未完成。请检查目标位置和可用空间后重试。')
    }
    task.check()
    this.notice = '已保存原件。'
  }

  private async writeInline(cache: string, task: Transfer): Promise<void> {
    const data = str(this.source, 'url')
    const decoder = new util.Base64Helper()
    try {
      const output = await fs.open(cache, fs.OpenMode.CREATE | fs.OpenMode.WRITE_ONLY | fs.OpenMode.TRUNC)
      try {
        // 内联数据已驻留内存。按 4 字符对齐的窗口解码，避免为整幅原图再分配一个等长副本。
        const block = 128 * 1024
        for (let i = data.indexOf(',') + 1; i < data.length; i += block) {
          task.check()
          const slice = await decoder.decode(data.slice(i, i + block))
          const bytes = slice.buffer.slice(slice.byteOffset, slice.byteOffset + slice.byteLength) as ArrayBuffer
          let offset = 0
          while (offset < bytes.byteLength) {
            const n = await fs.write(output.fd, bytes.slice(offset))
            if (n <= 0) {
              throw new Error('写入失败。')
            }
            offset += n
          }
        }
      } finally {
        await fs.close(output)
      }
    } catch (_) {
      throw new RemoteError('图片数据不完整或本机空间不足。')
    }
  }

  // 展示缩略图与下载原件是两个独立操作。即使已有本地预览缓存，也只保存 download=1
  // 得到的完整原件，防止把压缩过的 JPEG 误写成原始 PNG、GIF 或其他文件。
  private async open(save: boolean, confirmed: number = -1, original: boolean = false): Promise<void> {
    const api = this.api
    if (this.busy || this.disposed || str(this.source, 'kind') === 'unavailable') return
    if (!api) {
      this.notice = '主机连接不可用，请重新连接后重试。'
      return
    }
    if (original && (save || !this.canViewOriginal())) return
    const task = new Transfer()
    this.active = task
    this.busy = true
    this.saving = save
    this.waiting = -1
    this.notice = ''
    this.progress = save ? '正在准备原件…' : original ? '正在读取原图…' : '正在读取附件…'
    let cache = ''
    try {
      const kind = str(this.source, 'kind')
      let size = confirmed
      if (kind === 'local' && size < 0) {
        const info = await api.json('/api/files/info?path=' + encodeURIComponent(str(this.source, 'path')))
        task.check()
        size = num(info, 'size', -1)
        if (!Number.isSafeInteger(size) || size < 0) {
          throw new RemoteError('主机没有提供有效的文件大小，请检查主机版本。')
        }
        // 原图切换前再次查询大小，避免将已被替换的另一份文件视作同一张图。
        // 下载任务始终重新查询原件，不能用下载时的大小覆盖预览的身份信息。
        if (original && size !== this.originalSize) {
          throw new RemoteError('图片大小已变化，请关闭后重新打开。')
        }
        if (!save && !original) this.originalSize = size
        if (size > LARGE_BYTES) {
          if (save) {
            this.waiting = size
          } else {
            this.notice = '附件大小为 ' + bytesText(size) + '，超过预览限制。可选择下载原件。'
          }
          return
        }
      }
      cache = this.context().cacheDir + '/view-' + cacheId() + '.bin'
      let mime = ''
      if (kind === 'data') {
        await this.writeInline(cache, task)
      } else {
        mime = await task.download(api, this.source, cache, !save && !original, size, (label: string) => {
          if (!this.disposed) {
            this.progress = (save ? '正在下载原件 ' : '正在加载 ') + label
          }
        })
      }
      task.check()
      if (save) {
        this.progress = '请选择保存位置'
        await this.chooseDestination(cache, task)
        return
      }
      const length = (await fs.stat(cache)).size
      task.check()
      if (!original && kind === 'local' && (mime.startsWith('text/') || (!mime && !flag(this.source, 'image')))) {
        // 只读经主机验证过的 UTF-8 文本。文本和图片使用独立渲染路径，不执行 HTML 或脚本。
        if (length > 1024 * 1024) {
          throw new RemoteError('文本超过 1 MiB，请下载后查看。')
        }
        const body = await fs.readText(cache)
        task.check()
        this.text = body
        this.notice = body ? '' : '此文件为空。'
      } else if (!original && kind === 'local' && mime && !mime.startsWith('image/')) {
        // 对不支持的文档不尝试交给图片解码器。右上角的原件下载仍然可用。
        this.notice = '此文件格式暂不支持预览。'
      } else {
        // 原件与预览仅在当前窗口中共存。切换不重复请求，保存仍由上面的独立
        // 分支重新下载。原件下载失败时，已显示的预览和当前手势状态保持不变。
        const previous = original ? this.originalFile : this.previewFile
        if (original) {
          this.originalFile = cache
        } else {
          this.previewFile = cache
          this.previewSize = length
        }
        this.displayImage(original)
        cache = ''
        await discard(previous)
      }
    } catch (error) {
      if (!this.disposed) {
        this.notice = error instanceof RemoteError ? error.message :
          (save ? '保存未完成，请检查网络与剩余空间后重试。' : '无法预览，可以尝试下载原件。')
      }
    } finally {
      await discard(cache)
      if (!this.disposed) {
        this.busy = false
        this.saving = false
        this.progress = ''
        this.active = undefined
      }
    }
  }

  @Builder
  private imageView(uri: string) {
    Image(uri)
      .width('100%').height('100%').objectFit(ImageFit.Contain)
      .scale({ x: this.scaleValue, y: this.scaleValue }).translate({ x: this.x, y: this.y })
      .onError(() => {
        // 已切换图片的迟到回调不能清空新的画面。解码失败只回收对应的私有副本。
        if (this.disposed || uri !== this.picture) return
        if (this.showingOriginal) {
          discard(this.originalFile)
          this.originalFile = ''
          if (this.previewFile) this.displayImage(false)
          else {
            this.showingOriginal = false
            this.picture = ''
          }
        } else {
          discard(this.previewFile)
          this.previewFile = ''
          this.previewSize = -1
          this.picture = ''
        }
        this.notice = '图片格式无法识别，可尝试下载原件。'
      })
      .gesture(
        GestureGroup(GestureMode.Parallel,
          TapGesture({ count: 2 })
            .onAction(() => {
              if (this.scaleValue === 1) {
                this.scaleValue = 2.5
              } else {
                this.clearZoom()
              }
            }),
          PinchGesture()
            .onActionStart(() => { this.scaleStart = this.scaleValue })
            .onActionUpdate((event: GestureEvent) => {
              this.scaleValue = Math.max(1, Math.min(6, this.scaleStart * event.scale))
              this.move(this.x, this.y)
            }),
          PanGesture()
            .onActionStart(() => {
              this.xStart = this.x
              this.yStart = this.y
            })
            .onActionUpdate((event: GestureEvent) => {
              if (this.scaleValue > 1) {
                this.move(this.xStart + event.offsetX, this.yStart + event.offsetY)
              }
            })
        )
      )
  }

  // 同 Flutter 的附件预览，文件名采用 18 号标题，工具栏操作按 14 号按钮换算。
  // 只调整文字，图标、手势区域和下载、返回的触摸范围保持不变。
  @Builder
  private previewHeader() {
    Row({ space: 8 }) {
      Button({ type: ButtonType.Circle }) {
        Glyph({ icon: $r('app.media.ic_back'), side: 22, colorValue: ink(this.dark) })
      }.width(44).height(44).backgroundColor(Color.Transparent).accessibilityText('关闭预览')
        .onClick(() => this.onClose())
      // 主机文件从解析过的路径提取真实名称，不显示 Markdown 链接的编码或整条路径。
      Text(str(this.source, 'kind') === 'local' ? saveName(this.source) : str(this.source, 'name', '附件'))
        .fontSize(uiText(18)).fontWeight(600).lineHeight(uiText(18) * 1.35).letterSpacing(0.25)
        .fontColor(ink(this.dark)).layoutWeight(1)
        .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
      if (str(this.source, 'kind') !== 'unavailable') {
        Button({ type: ButtonType.Normal }) {
          Row({ space: 6 }) {
            if (this.saving) {
              LoadingProgress().width(18).height(18).color(accent(this.dark))
            } else {
              Glyph({ icon: $r('app.media.ic_down'), side: 17, colorValue: accent(this.dark) })
            }
            Text(this.saving ? '正在下载…' : '下载').fontSize(uiText(14)).fontWeight(FontWeight.Medium)
              .lineHeight(uiText(14) * 1.43).letterSpacing(0.25)
              .fontColor(accent(this.dark))
          }
        }.height(44).padding({ left: 8, right: 8 }).borderRadius(14).backgroundColor(Color.Transparent)
          .enabled(!this.busy && this.waiting < 0).onClick(() => { this.open(true) })
      }
    }.width('100%').constraintSize({ minHeight: 56 }).padding({ left: 6, right: 10 })
      .border({ width: { bottom: 0.5 }, color: line(this.dark) })
  }

  @Builder
  private pictureTools() {
    Row({ space: 8 }) {
      Text((this.showingOriginal || str(this.source, 'kind') !== 'local' ? '原图' : '预览图') +
        ' · ' + bytesText(this.showingOriginal ? this.originalSize : this.previewSize))
        .fontColor(muted(this.dark)).fontSize(uiText(12)).letterSpacing(0.25)
        .lineHeight(uiText(12) * 1.4).layoutWeight(1)
      if (this.canViewOriginal() && (!this.showingOriginal || this.previewFile)) {
        Button(this.showingOriginal ? '返回预览图' : '查看原图（' + bytesText(this.originalSize) + '）',
          { type: ButtonType.Normal }).height(44).borderRadius(14).padding({ left: 6, right: 6 })
          .fontSize(uiText(14)).fontWeight(FontWeight.Medium)
          .fontColor(accent(this.dark)).backgroundColor(Color.Transparent)
          .enabled(!this.busy && this.waiting < 0).onClick(() => this.toggleOriginal())
      }
    }.width('100%').constraintSize({ minHeight: 44 }).padding({ left: 18, right: 12 })
  }

  @Builder
  private confirmLarge() {
    // 在查询大小后先等待确认，取消时不打开保存选择器，也不请求文件正文。
    Column({ space: 16 }) {
      Text('下载大文件？').fontWeight(600).fontSize(uiText(22)).lineHeight(uiText(22) * 1.3)
        .fontColor(ink(this.dark))
      Text('文件大小为 ' + bytesText(this.waiting) + '，超过 20 MiB。下载会占用流量和设备存储空间，是否继续？')
        .fontSize(uiText(14)).fontColor(ink(this.dark)).lineHeight(uiText(14) * 1.5).letterSpacing(0.25)
      Row({ space: 10 }) {
        Button('取消').fontSize(uiText(14)).fontWeight(FontWeight.Medium).height(44)
          .fontColor(accent(this.dark)).backgroundColor(Color.Transparent)
          .onClick(() => { this.waiting = -1 })
        Button('继续下载', { type: ButtonType.Normal }).height(44).borderRadius(14)
          .fontSize(uiText(14)).fontWeight(FontWeight.Medium).fontColor(Color.White).backgroundColor(action(this.dark))
          .onClick(() => { this.open(true, this.waiting) })
      }.width('100%').justifyContent(FlexAlign.End)
    }.width('100%').constraintSize({ maxWidth: 420 }).padding(22).borderRadius(20)
      .alignItems(HorizontalAlign.Start).backgroundColor(fill(this.dark))
  }

  @Builder
  private status() {
    Column({ space: 14 }) {
      if (this.waiting >= 0) {
        this.confirmLarge()
      } else if (this.busy) {
        if (!this.saving) {
          LoadingProgress().width(30).height(30).color(accent(this.dark))
        }
        Text(this.progress).fontSize(uiText(14)).fontColor(muted(this.dark)).textAlign(TextAlign.Center)
          .letterSpacing(0.25).lineHeight(uiText(14) * 1.43)
      } else {
        if (this.notice) {
          Text(this.notice).fontSize(uiText(14)).fontColor(ink(this.dark)).textAlign(TextAlign.Center)
            .letterSpacing(0.25).lineHeight(uiText(14) * 1.43)
        }
        if (!this.picture && !this.text && str(this.source, 'kind') !== 'unavailable') {
          Row({ space: 10 }) {
            Button(str(this.source, 'kind') === 'remote' ? '查看外部图片' : '重试', { type: ButtonType.Normal })
              .height(44).borderRadius(14).fontSize(uiText(14)).fontWeight(FontWeight.Medium)
              .fontColor(accent(this.dark)).backgroundColor(tint(this.dark))
              .onClick(() => { this.open(false) })
            if (this.canViewOriginal()) {
              Button('查看原图').height(44).fontSize(uiText(14)).fontWeight(FontWeight.Medium).fontColor(accent(this.dark))
                .backgroundColor(Color.Transparent).onClick(() => this.toggleOriginal())
            }
          }
        }
      }
    }.width('100%').padding({ left: 22, right: 22, top: 12, bottom: 16 })
  }

  build() {
    Column() {
      this.previewHeader()
      if (this.waiting >= 0 || (!this.picture && !this.text)) {
        // 短屏与大字体仍然可以滚动到确认按钮，错误文案和重试入口紧邻显示。
        Scroll() { this.status() }.layoutWeight(1).width('100%').align(Alignment.Center)
          .edgeEffect(EdgeEffect.Spring, { alwaysEnabled: true })
      } else {
        if (this.picture) {
          this.pictureTools()
          Stack() {
            ForEach([this.picture], (uri: string) => {
              this.imageView(uri)
            }, (uri: string) => uri)
          }.width('100%').layoutWeight(1).clip(true)
            .onSizeChange((_before: SizeOptions, now: SizeOptions) => {
              this.widthVp = Number(now.width)
              this.heightVp = Number(now.height)
              this.move(this.x, this.y)
            })
        } else {
          Scroll() {
            // 文本原件采用与 Flutter 相同的等宽代码样式，保留原本的空格与缩进对齐。
            Text(this.text).width('100%').padding(20).fontFamily('monospace').fontSize(uiText(13))
              .lineHeight(uiText(13) * 1.5).fontColor(ink(this.dark)).copyOption(CopyOptions.LocalDevice)
          }.align(Alignment.TopStart).width('100%').layoutWeight(1)
            .edgeEffect(EdgeEffect.Spring, { alwaysEnabled: true })
        }
        if (this.busy || this.notice) {
          this.status()
        }
      }
    }.width('100%').height('100%').backgroundColor(paper(this.dark)).hitTestBehavior(HitTestMode.Block)
  }
}
