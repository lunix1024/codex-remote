import { uiText } from '../components/Typography'
import { pasteboard } from '@kit.BasicServicesKit'
import { ink, accent, muted, fill, line } from '../components/Palette'
import { MarkdownBlock, TextRun, inlineText, markdown, codeRuns, tableWidths, fittedWidths } from './Markdown'

// 正文和列表使用相同的基线间距，避免同一个段落从纯文本解析成富文本后
// 改变行数。名称和工具摘要沿用独立字距，等宽代码块继续保留整列对齐。
function proseLine(size: number): number {
  return uiText(size) * (size === 16 ? 1.65 : 1.45)
}

function syntaxColor(kind: string, dark: boolean): string {
  // 浅色下保留语法高亮，避免深色终端背景割裂正常段落。
  if (!dark) {
    switch (kind) {
      case 'comment': return '#686B7E'
      case 'literal': return '#116A50'
      case 'keyword': return '#5942B5'
      case 'constant': return '#955000'
      case 'add': return '#087856'
      case 'remove': return '#B52A47'
      default: return ink(false)
    }
  }
  switch (kind) {
    case 'comment': return '#A5A8C6'
    case 'literal': return '#A9E7C6'
    case 'keyword': return '#C0ABFF'
    case 'constant': return '#FFCD8A'
    case 'add': return '#68E3B4'
    case 'remove': return '#FF9CA9'
    default: return '#F5F4FE'
  }
}

// 复制的是消息或代码的原文，避免将 UI 上的状态、提示及行号拼进代码。
// 仅在用户主动点击时写剪贴板，绝不尝试读取剪贴板或在日志中输出内容。
@Component
export struct CopyAction {
  @Prop value: string = ''
  @Prop color: string = '#6047E7'
  @Prop label: string = '复制'
  @Prop iconOnly: boolean = true

  private async copy(): Promise<void> {
    let message = '已复制'
    try {
      const data = pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, this.value)
      const property = data.getProperty()
      property.shareOption = pasteboard.ShareOption.LOCALDEVICE
      data.setProperty(property)
      await pasteboard.getSystemPasteboard().setData(data)
    } catch (_) {
      message = '复制失败，请长按选取文字'
    }
    try {
      this.getUIContext().getPromptAction().showToast({ message: message, duration: 1400 })
    } catch (_) {
      // 复制操作完成时会话可能已关闭，不再向新窗口弹出消息。
    }
  }

  build() {
    Button({ type: ButtonType.Capsule }) {
      if (this.iconOnly) {
        SymbolGlyph($r('sys.symbol.doc_text_on_doc_text')).fontSize(17).fontColor([this.color])
      } else {
        Text(this.label).fontColor(this.color).fontSize(uiText(13))
      }
    }
    .backgroundColor(Color.Transparent).accessibilityText(this.label)
    .padding({ left: 8, right: 8 }).height(32)
    .enabled(this.value.length > 0).onClick(() => this.copy())
  }
}

@Component
export struct RichMessage {
  @Prop @Watch('rebuild') source: string = ''
  @Prop dark: boolean = false
  onLink: (url: string) => void = () => {}
  onImage?: (url: string, title: string) => void
  @State private blocks: MarkdownBlock[] = []
  private revision: number = 0
  @State private tableSpace: number = 0
  @Prop anchor: string = ''

  aboutToAppear(): void {
    this.rebuild()
  }

  private rebuild(): void {
    const next = markdown(this.source)
    // 避免把正文、代码或 Data URL 填进 ForEach 键。只比较同位置区块的显示数据，
    // 未变化的区块复用编号，用户横向滚动到的代码列不会随新字到达而回到起点。
    for (let i = 0; i < next.length; i++) {
      const before = this.blocks[i]
      const block = next[i]
      if (before && before.kind === block.kind && before.level === block.level &&
        before.label === block.label && before.text === block.text) {
        block.renderId = before.renderId
        block.columnWidths = before.columnWidths
      } else {
        block.renderId = ++this.revision
        if (block.kind === 'table') {
          // 只在表格内容改变时调用原生文字测量。流式追加后续段落时复用已有列宽。
          const ui = this.getUIContext()
          block.columnWidths = tableWidths(block.table, (text: string, header: boolean) =>
            ui.px2vp(ui.getMeasureUtils().measureText({ textContent: text, fontSize: uiText(14),
              fontWeight: header ? FontWeight.Bold : FontWeight.Regular, letterSpacing: 0.5 })))
        }
      }
    }
    this.blocks = next
  }

  private open(run: TextRun): void {
    if (run.kind === 'image' && this.onImage !== undefined) {
      this.onImage(run.href, run.text)
    } else if (run.href) {
      this.onLink(run.href)
    }
  }

  // Span 仅在链接上注册点击动作，其他段落保留系统的长按选词和文本复制手势。
  @Builder
  private inline(source: string, size: number, strong: boolean, subtle: boolean) {
    Text() {
      ForEach(inlineText(source), (run: TextRun) => {
        if (run.href) {
          Span((run.kind === 'image' ? '▧ ' : '') + run.text)
            .fontColor(accent(this.dark))
            .fontWeight(strong || run.emphasis === 'bold' ? FontWeight.Bold : FontWeight.Medium)
            .fontStyle(run.emphasis === 'italic' ? FontStyle.Italic : FontStyle.Normal)
            .decoration({ type: run.emphasis === 'strike' ? TextDecorationType.LineThrough :
              TextDecorationType.Underline, color: accent(this.dark) })
            .onClick(() => this.open(run))
        } else if (run.kind === 'code') {
          Span(run.text)
            .fontFamily('monospace').fontSize(uiText(size - 1)).letterSpacing(0)
            .fontColor(this.dark ? '#D0C5FF' : '#4C39BA')
            .textBackgroundStyle({ color: this.dark ? '#38344D' : '#E9E5FA', radius: 4 })
        } else {
          Span(run.text)
            .fontWeight(strong || run.kind === 'bold' ? FontWeight.Bold : FontWeight.Regular)
            .fontStyle(run.kind === 'italic' ? FontStyle.Italic : FontStyle.Normal)
            .decoration({ type: run.kind === 'strike' ? TextDecorationType.LineThrough : TextDecorationType.None })
        }
      }, (_run: TextRun, index: number) => index.toString())
    }
    .fontSize(uiText(size)).lineHeight(proseLine(size)).letterSpacing(0.5).wordBreak(WordBreak.BREAK_WORD)
    .fontColor(subtle ? (muted(this.dark)) : ink(this.dark))
    .copyOption(CopyOptions.LocalDevice)
  }

  @Builder
  private code(block: MarkdownBlock) {
    Column() {
      Row() {
        Text(block.label || '代码').fontSize(uiText(12)).fontWeight(FontWeight.Medium)
          .fontColor(muted(this.dark)).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).layoutWeight(1)
        CopyAction({ value: block.text, color: muted(this.dark), label: '复制代码' })
      }
      .width('100%').constraintSize({ minHeight: 42 }).padding({ left: 14, right: 5 })
      // 代码和字符图保留缩进与换行，窄屏允许左右滚动，不将关键列强制折行。
      Scroll() {
        Text() {
          ForEach(codeRuns(block.text, block.label), (run: TextRun) => {
            Span(run.text).fontColor(syntaxColor(run.kind, this.dark))
          }, (_run: TextRun, index: number) => index.toString())
        }
          .fontFamily('monospace').fontSize(13).lineHeight(21)
          .fontColor(ink(this.dark)).copyOption(CopyOptions.LocalDevice)
          .padding({ top: 0, bottom: 16, left: 14, right: 14 })
      }
      .width('100%').align(Alignment.Start).scrollable(ScrollDirection.Horizontal).scrollBar(BarState.Auto)
      .edgeEffect(EdgeEffect.Spring, { alwaysEnabled: false })
    }
    .width('100%').backgroundColor(fill(this.dark)).borderRadius(10).clip(true)
  }

  @Builder
  private grid(block: MarkdownBlock) {
    // ArkUI 嵌套滚动只使用横向轴，长表仍由外层会话列表负责纵向滚动。
    Scroll() {
      Column() {
        ForEach(block.table, (cells: string[], rowIndex: number) => {
          Row() {
            ForEach(cells, (cell: string, colIndex: number) => {
              Column() {
                this.inline(cell, 14, rowIndex === 0, false)
              }.width(fittedWidths(block.columnWidths, this.tableSpace)[colIndex])
              .alignItems(HorizontalAlign.Start).padding({ top: 10, bottom: 10, left: 8, right: 8 })
            }, (_cell: string, i: number) => i.toString())
          }
          .alignItems(VerticalAlign.Top)
          .backgroundColor(rowIndex === 0 ? fill(this.dark) : Color.Transparent)
          .border({ width: { bottom: 0.6 }, color: line(this.dark) })
        }, (_cells: string[], i: number) => i.toString())
      }
    }
    .align(Alignment.Start).scrollable(ScrollDirection.Horizontal).scrollBar(BarState.Auto)
    .edgeEffect(EdgeEffect.Spring, { alwaysEnabled: false })
    .width('100%').padding({ bottom: 6 })
    .onSizeChange((_old: SizeOptions, now: SizeOptions) => {
      const space = Math.floor(Number(now.width))
      if (space > 0 && this.tableSpace !== space) this.tableSpace = space
    })
  }

  @Builder
  private blockContent(block: MarkdownBlock, index: number) {
    if (block.kind === 'code') {
      this.code(block)
    } else if (block.kind === 'table') {
      this.grid(block)
    } else if (block.kind === 'heading') {
      Column() {
        this.inline(block.text, block.level === 1 ? 22 : (block.level === 2 ? 19 : 16), true, false)
      }.alignItems(HorizontalAlign.Start).padding({ top: block.level === 2 ? 10 : 6 })
        .id(this.anchor ? this.anchor + ':' + index.toString() : '')
    } else if (block.kind === 'bullet' || block.kind === 'quote') {
      Row({ space: 8 }) {
        if (block.kind === 'bullet') {
          Text(block.label).fontSize(uiText(16)).fontColor(ink(this.dark)).lineHeight(proseLine(16)).fontWeight(FontWeight.Medium)
        }
        Column() {
          this.inline(block.text, 16, false, block.kind === 'quote')
        }.alignItems(HorizontalAlign.Start).layoutWeight(1)
      }.alignItems(VerticalAlign.Top).padding({ left: block.kind === 'quote' ? 12 : block.level * 10 })
        .border({ width: { left: block.kind === 'quote' ? 2 : 0 }, color: line(this.dark) })
    } else if (block.kind === 'rule') {
      Divider().color(this.dark ? '#414150' : '#DEDEE9').margin({ top: 5, bottom: 5 })
    } else if (block.kind === 'plain') {
      Text(block.text).fontSize(uiText(16)).letterSpacing(0.5).lineHeight(proseLine(16)).fontColor(ink(this.dark)).copyOption(CopyOptions.LocalDevice)
    } else {
      this.inline(block.text, 16, false, false)
    }
  }

  build() {
    Column({ space: 10 }) {
      ForEach(this.blocks, (block: MarkdownBlock, index: number) => {
        this.blockContent(block, index)
      }, (block: MarkdownBlock) => block.renderId.toString())
    }
    .alignItems(HorizontalAlign.Start).constraintSize({ maxWidth: '100%' })
  }
}
