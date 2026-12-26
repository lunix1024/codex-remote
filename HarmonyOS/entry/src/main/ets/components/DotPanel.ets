import { flag, Remote, Row as DataRow, str } from '../network/Remote'
import { accent, action, bad, fill, Glyph, ink, line, muted, paper, tint } from './Palette'
import { MessagePosition } from '../services/MessagePosition'
import { DotSession, DotView, validateDot } from '../network/DotSession'
import { uiText } from './Typography'

/**
 * 只有用户主动进入时才订阅 Dot。父页面在失焦、退到后台、主机或权限变化时移除本组件。
 * 不复用普通会话输入框，避免无意间打开附件、命令、历史草稿或自动保存。
 */
@Component
export struct DotPanel {
  api?: Remote
  @Prop dark: boolean = false
  @Prop host: string = ''
  @Prop @Watch('permissionChanged') allowed: boolean = false
  onClose: () => void = () => {}
  @State private view: DotView = new DotView()
  @State private draft: string = ''
  @State private warning: string = ''
  private session?: DotSession
  private readingPosition: MessagePosition = new MessagePosition()
  @State private positioned: boolean = false
  @State private compact: boolean = false
  private input: TextAreaController = new TextAreaController()

  aboutToAppear(): void {
    if (!this.api) {
      this.view.error = '请先连接主机。'
      return
    }
    this.session = new DotSession(this.api, (next: DotView) => {
      // 发送期间不可编辑。明确遭拒才保留草稿，结果不明时清空以免误点重发。
      if (!next.live || (this.view.sending && !next.sending && !next.rejection)) {
        this.draft = ''
        this.warning = ''
      }
      if (next.rejection) this.warning = next.rejection
      this.view = next
      if (!next.messages.length) this.positioned = false
    })
    this.session.refresh()
  }

  aboutToDisappear(): void {
    this.dispose()
  }

  private dispose(): void {
    this.session?.dispose()
    this.session = undefined
    this.draft = ''
    this.warning = ''
    this.view = new DotView()
  }

  private permissionChanged(): void {
    if (!this.allowed) {
      this.draft = ''
      this.warning = ''
    }
  }

  private refresh(): void {
    if (this.view.sending) return
    this.readingPosition.latest()
    this.session?.refresh()
  }

  // 旧预览、首批快照和键盘改变窗口大小时都以实际布局定位，去掉定时跟滚。
  private measure(size: SizeOptions, content: boolean): void {
    if (this.readingPosition.measure(Number(size.height), content)) this.positioned = true
  }

  private writable(): boolean {
    return this.allowed && this.view.writable && this.view.live
  }

  private canSubmit(): boolean {
    return this.writable() && !this.view.sending && !this.view.unknown && !validateDot(this.draft)
  }

  @Builder
  private header() {
    Row() {
      Button({ type: ButtonType.Circle }) {
        Glyph({ icon: $r('app.media.ic_back'), colorValue: muted(this.dark), side: 19 })
      }
      .width(48).height(48).backgroundColor(Color.Transparent)
      .accessibilityText('返回会话列表')
      .onClick(() => {
        this.dispose()
        this.onClose()
      })
      if (this.compact) {
        // 极短横屏不再添加第二行信息，缓存提示始终可见，且优先于主机名。
        Row({ space: 6 }) {
          Text('Dot · ' + (this.host || this.api?.address || '')).fontSize(uiText(14)).fontColor(ink(this.dark))
            .fontWeight(FontWeight.Medium).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
            .flexShrink(1)
          if (this.view.messages.length && !this.view.live) {
            this.syncHint()
          } else if (this.view.live && !this.writable()) {
            Text('只读').fontSize(uiText(13)).fontColor(muted(this.dark))
          }
        }.layoutWeight(1).justifyContent(FlexAlign.Center)
      } else {
        Column() {
          Text('Dot').fontSize(uiText(18)).lineHeight(uiText(18) * 1.43)
            .letterSpacing(0.25).fontWeight(FontWeight.Bold).fontColor(ink(this.dark))
          Row() {
            Text(this.host || this.api?.address || '').fontSize(uiText(13)).lineHeight(uiText(13) * 1.43)
              .letterSpacing(0.25).fontColor(muted(this.dark))
              .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).flexShrink(1)
            if (this.view.live && !this.writable()) {
              Text(' · 只读').fontSize(uiText(13)).fontColor(muted(this.dark))
            }
          }.width('100%').justifyContent(FlexAlign.Center)
        }.layoutWeight(1).padding({ top: 9, bottom: 9 })
      }
      Button({ type: ButtonType.Circle }) {
        Glyph({ icon: $r('app.media.ic_run'), colorValue: muted(this.dark), side: 21 })
      }
      .width(48).height(48).backgroundColor(Color.Transparent).accessibilityText('刷新 Dot 对话')
      .enabled(!this.view.sending && (this.view.live || this.view.error.length > 0))
      .onClick(() => this.refresh())
    }
    .width('100%').constraintSize({ minHeight: 48 })
  }

  @Builder
  private message(item: DataRow) {
    if (flag(item, 'mine')) {
      Row() {
        // Dot 是纯文字，长消息按已扣除左右边距的 86% 限宽；两端发言
        // 保持相同的 1.65 倍行高，避免中英文切换时出现突兀的空行。
        Text(str(item, 'text')).fontSize(uiText(16)).letterSpacing(0.25).lineHeight(uiText(16) * 1.65)
          .fontColor(ink(this.dark)).wordBreak(WordBreak.BREAK_WORD)
          .copyOption(CopyOptions.LocalDevice)
          .padding({ left: 15, right: 15, top: 11, bottom: 11 })
          .backgroundColor(tint(this.dark))
          .borderRadius({ topLeft: 18, topRight: 18, bottomLeft: 18, bottomRight: 5 })
          .constraintSize({ maxWidth: '86%' })
      }.justifyContent(FlexAlign.End).width('100%')
    } else {
      Column({ space: 8 }) {
        Row({ space: 8 }) {
          Glyph({ icon: $r('app.media.ic_chat'), colorValue: accent(this.dark), side: 20 })
          Flex({ wrap: FlexWrap.Wrap, alignItems: ItemAlign.Center }) {
            Text(str(item, 'speaker').toLowerCase() === 'dot' ? 'Dot' : (str(item, 'speaker') || 'Dot'))
              .fontSize(uiText(17)).fontWeight(FontWeight.Bold).fontColor(ink(this.dark))
              .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).margin({ right: 8 })
            // 仅在主机明确识别出 Dot 回信时标注。未知发言人不靠消息内容或显示名推断。
            if (str(item, 'speaker').toLowerCase() === 'dot') {
              Text('AI 生成').fontSize(uiText(13)).lineHeight(uiText(13) * 1.45)
                .fontColor(muted(this.dark)).margin({ right: 8 })
            }
            Text(str(item, 'time')).fontSize(uiText(13)).letterSpacing(0.25).fontColor(muted(this.dark))
              .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
          }.layoutWeight(1)
        }.width('100%')
        Text(str(item, 'text')).fontSize(uiText(16)).letterSpacing(0.25).lineHeight(uiText(16) * 1.65)
          .fontColor(ink(this.dark)).wordBreak(WordBreak.BREAK_WORD)
          .copyOption(CopyOptions.LocalDevice)
      }.width('100%').alignItems(HorizontalAlign.Start)
    }
  }

  @Builder
  private syncHint() {
    // 预览与实况使用同一提示行。切到实时快照只换文案，不插入、移除消息区
    // 首行，避免用户上翻时列表内容突然偏移；未取得实时快照前仍禁止发送。
    Row({ space: 8 }) {
      if (!this.view.live) {
        LoadingProgress().width(15).height(15).color(accent(this.dark))
      }
      Text(this.view.live ? '仅显示最近可见的内容' :
        this.view.leased ? '上次对话 · 正在同步' : '上次对话 · 正在连接')
        .fontSize(uiText(13)).lineHeight(uiText(13) * 1.4).letterSpacing(0.25)
        .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
        .fontColor(this.view.live ? muted(this.dark) : accent(this.dark))
        .fontWeight(this.view.live ? FontWeight.Regular : FontWeight.Bold)
    }.padding({ left: 12, right: 12, top: 6, bottom: 6 }).borderRadius(20)
      .backgroundColor(this.view.live ? Color.Transparent : tint(this.dark))
      .margin({ left: this.compact ? 0 : 12, right: this.compact ? 0 : 12,
        top: this.compact ? 0 : 8, bottom: this.compact ? 0 : 8 })
  }

  @Builder
  private transcript() {
    if (!this.compact) {
      this.syncHint()
    }
    Scroll(this.readingPosition.scroll) {
      Column({ space: 22 }) {
        // 索引只能在单次快照内标识行。以快照序号隔离重排，禁止使用消息正文作为组件键。
        ForEach(this.view.messages, (item: DataRow) => {
          this.message(item)
        }, (_item: DataRow, index: number) => this.view.revision.toString() + ':' + index.toString())
      }
      .width('100%').padding({ left: 20, right: 20, top: 8, bottom: 30 })
      .onSizeChange((_before: SizeOptions, now: SizeOptions) => this.measure(now, true))
    }
    .width('100%').layoutWeight(1).align(Alignment.Top).scrollBar(BarState.Auto)
    .edgeEffect(EdgeEffect.Spring, { alwaysEnabled: true })
    .opacity(this.positioned ? 1 : 0)
    .onSizeChange((_before: SizeOptions, now: SizeOptions) => this.measure(now, false))
    .onWillScroll((_x: number, y: number, state: ScrollState, source: ScrollSource) => {
      this.readingPosition.reading(y, state, source)
      if (source === ScrollSource.DRAG && y !== 0 && this.writable()) this.input.stopEditing()
    })
    .onReachEnd(() => this.readingPosition.reachedEnd())
  }

  @Builder
  private placeholder() {
    Column({ space: 12 }) {
      if (this.view.error) {
        Text(this.view.error).fontSize(uiText(14)).lineHeight(uiText(14) * 1.45)
          .fontColor(ink(this.dark)).textAlign(TextAlign.Center)
        Button('重试').height(48).fontSize(uiText(14)).fontColor(accent(this.dark)).backgroundColor(Color.Transparent)
          .onClick(() => this.refresh())
      } else if (!this.view.live) {
        if (!this.compact) {
          Row() {
            LoadingProgress().color(accent(this.dark)).width(24).height(24)
          }.padding({ left: 24, right: 24, top: 17, bottom: 17 }).backgroundColor(tint(this.dark))
            .borderRadius({ topLeft: 21, topRight: 21, bottomLeft: 6, bottomRight: 21 }).margin({ bottom: 8 })
        }
        Text(this.view.leased ? '正在同步 Dot 消息' : '正在连接主机')
          .fontColor(ink(this.dark)).fontWeight(FontWeight.Bold).fontSize(uiText(17))
        Text('稍等片刻，消息会自动显示').fontColor(muted(this.dark)).fontSize(uiText(14))
      } else {
        Text('暂无可见消息').fontSize(uiText(14)).fontColor(muted(this.dark))
      }
    }.width('100%').padding(20).layoutWeight(1).justifyContent(FlexAlign.Center)
  }

  @Builder
  private composer() {
    if (this.view.unknown) {
      Row({ space: 8 }) {
        Text('发送结果不确定，请先核对聊天记录，避免重复发送。')
          .fontSize(uiText(14)).lineHeight(uiText(14) * 1.45)
          .fontColor(this.dark ? '#FFD293' : '#8C4D08').layoutWeight(1)
        Button('已核对').height(48).fontColor(accent(this.dark)).fontSize(uiText(14)).backgroundColor(Color.Transparent)
          .enabled(this.writable()).onClick(() => this.session?.acknowledge())
      }
      .width('100%').padding({ left: 14, right: 14, top: this.compact ? 2 : 10, bottom: this.compact ? 2 : 0 })
    } else if (this.writable()) {
      Column({ space: 6 }) {
        if (this.warning) {
          Text(this.warning).fontSize(uiText(14)).fontColor(bad(this.dark)).width('100%')
        }
        Row({ space: 6 }) {
          // 保留全部行供编辑器滚动，矮窗口只收紧显示高度，不能裁掉光标所在行。
          TextArea({ text: this.draft, placeholder: '给 Dot 发送消息…', controller: this.input })
            .fontSize(uiText(16)).letterSpacing(0.25).lineHeight(uiText(16) * 1.5)
            .placeholderFont({ size: uiText(16) }).fontColor(ink(this.dark))
            .placeholderColor(muted(this.dark))
            .padding({ left: 15, right: 15, top: this.compact ? 8 : 13, bottom: this.compact ? 8 : 13 })
            .constraintSize({ minHeight: 44, maxHeight: this.compact ? 72 : 152 })
            .border({ width: 1, color: line(this.dark), radius: 14 })
            .backgroundColor(fill(this.dark))
            .enabled(!this.view.sending).layoutWeight(1)
            .onChange((value: string) => {
              if (!this.writable() || this.view.sending) return
              // 用户开始编辑即恢复跟随；仅查看旧消息时仍尊重手动滚动位置。
              if (this.view.messages.length) this.readingPosition.latest()
              this.draft = value
              this.warning = value.trim() ? validateDot(value) : ''
            })
          // 与普通会话的发送键共用 40 vp 视觉尺寸和 48 vp 点击区。
          // 禁用只影响原生按钮，避免系统与页面两次降低图标透明度。
          Stack() {
            Circle().width(40).height(40).fill(action(this.dark))
              .opacity(this.canSubmit() || this.view.sending ? 1 : 0.72)
            if (this.view.sending) {
              LoadingProgress().color(Color.White).width(21).height(21)
            } else {
              Glyph({ icon: $r('app.media.ic_up'), colorValue: '#FFFFFF', side: 20 })
            }
            Button({ type: ButtonType.Circle }).width(48).height(48)
              .backgroundColor(Color.Transparent).enabled(this.canSubmit()).accessibilityText('发送 Dot 消息')
              .onClick(() => {
                if (this.canSubmit()) this.session?.send(this.draft, this.allowed)
              })
          }.width(48).height(48)
        }.width('100%').alignItems(VerticalAlign.Bottom)
      }
      .width('100%').padding({ left: 14, right: 14, top: this.compact ? 2 : 10, bottom: this.compact ? 2 : 0 })
    }
  }

  build() {
    Column() {
      this.header()
      Divider().color(line(this.dark)).strokeWidth(0.7)
      Column() {
        if (this.view.messages.length > 0) {
          this.transcript()
        } else {
          this.placeholder()
        }
        this.composer()
      }.width('100%').constraintSize({ maxWidth: 720 }).layoutWeight(1)
    }
    .width('100%').height('100%').backgroundColor(paper(this.dark))
    .onSizeChange((_before: SizeOptions, now: SizeOptions) => {
      if (Number(now.height) > 0) this.compact = Number(now.height) < 280
    })
  }
}
