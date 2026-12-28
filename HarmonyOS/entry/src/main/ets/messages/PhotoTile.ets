import { Thumbnail, ThumbnailCache } from '../files/Thumbnails'
import { Row as Json, str } from '../network/Protocol'
import { accent, fill, Glyph, ink } from '../components/Palette'
import { uiText } from '../components/Typography'

@Component
export struct PhotoTile {
  @Prop @Watch('refresh') file: Json = {}
  @Prop dark: boolean = false
  thumbnails?: ThumbnailCache
  onOpen: (file: Json) => void = () => {}
  @State private uri: string = ''
  @State private loading: boolean = false
  private visible: boolean = false
  private current?: Thumbnail

  aboutToDisappear(): void {
    this.visible = false
    this.release()
  }

  private release(): void {
    if (this.current) this.thumbnails?.release(this.current)
    this.current = undefined
  }

  private refresh(): void {
    const kind = str(this.file, 'kind')
    // 流式回复会重新构造整轮的附件对象。同一张图片只更新文件名等展示信息，
    // 不要反复取消仍在下载的预览，也不能让旧图片的请求结果覆盖复用后的卡片。
    if (this.visible && kind === 'local' && this.current?.path === str(this.file, 'path')) return
    this.release()
    // Sources 已校验图片格式、编码和文件头。只允许内联数据直接进入 Image，
    // 外部链接必须经用户点击，在全屏预览页确认后再发起独立请求。
    const data = this.visible && kind === 'data' ? str(this.file, 'url') : ''
    this.uri = data.startsWith('data:image/') ? data : ''
    this.loading = false
    if (!this.visible || kind !== 'local') return
    const entry = this.thumbnails?.acquire(this.file)
    if (!entry) return
    this.current = entry
    this.loading = true
    entry.ready.then((uri: string) => {
      if (this.current !== entry) return
      this.loading = false
      this.uri = uri
    })
  }

  private decodeError(uri: string): () => void {
    return () => {
      if (uri !== this.uri || !this.visible) return
      // 缓存被系统回收或图片无法解码时保留文件名和大图入口，下次进入视口可重试。
      if (this.current) this.current.loaded = false
      this.uri = ''
    }
  }

  build() {
    Stack({ alignContent: Alignment.Bottom }) {
      if (this.uri) {
        Image(this.uri).width('100%').height('100%').objectFit(ImageFit.Cover)
          .autoResize(true).draggable(false).accessibilityLevel('no')
          .onError(this.decodeError(this.uri))
      } else {
        Stack() {
          if (this.loading) {
            LoadingProgress().width(20).height(20).color(accent(this.dark))
          } else {
            Glyph({ icon: $r('app.media.ic_photo'), side: 26, colorValue: accent(this.dark) })
          }
        }.width('100%').height('100%').padding({ bottom: 20 })
      }
      // 相册连拍常用相同的日期前缀。窄卡片优先保留能区分照片的尾号和扩展名。
      Text(str(this.file, 'name', '图片')).fontSize(uiText(12)).fontColor(ink(this.dark))
        .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).ellipsisMode(EllipsisMode.START).width('100%')
        .padding({ left: 5, right: 5, top: 3, bottom: 3 })
        .backgroundColor(this.dark ? '#E0242530' : '#E0FFFFFF')
    }
    .width(88).height(88).borderRadius(16).clip(true).backgroundColor(fill(this.dark))
    .accessibilityGroup(true).accessibilityText('查看图片 ' + str(this.file, 'name'))
    .onClick(() => this.onOpen(this.file))
    .onVisibleAreaChange([0], (visible: boolean) => {
      if (this.visible === visible) return
      this.visible = visible
      this.refresh()
    })
  }
}
