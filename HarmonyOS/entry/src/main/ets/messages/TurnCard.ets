import { inlineText } from './Markdown'
import { uiText } from '../components/Typography'
import { Row as Json, str, flag, rows, num } from '../network/Protocol'
import { attachment, toolAttachments } from '../files/Sources'
import { ThumbnailCache } from '../files/Thumbnails'
import { PhotoTile } from './PhotoTile'
import { CopyAction, RichMessage } from './RichMessage'
import { replyAnchor, ActivityGroup, MessagePart, PatchLine, failed, messageParts, outputText, patchLines, readable, toolDetailKey, toolStatus, toolTitle, turnStart } from './TurnModel'
import { Glyph, ink, muted, accent, line as stroke, fill, good as green, bad as red, tint, action } from '../components/Palette'

function delivery(item: Json): string {
  switch (str(item, 'localDelivery')) {
    case 'sending': return '正在追加…'
    case 'sent': return '已追加'
    case 'unknown': return '追加结果待确认'
    case 'delivered': return '已追加'
    default: return ''
  }
}

@Component
struct FileChip {
  @Prop file: Json = {}
  @Prop dark: boolean = false
  @Prop inStrip: boolean = false
  onOpen: (file: Json) => void = () => {}

  build() {
    Row({ space: 9 }) {
      Stack() {
        Glyph({ icon: flag(this.file, 'image') ? $r('app.media.ic_photo') : $r('app.media.ic_file'),
          side: 21, colorValue: accent(this.dark) })
      }.width(33).height(33).backgroundColor(fill(this.dark)).borderRadius(9)
      Column({ space: 3 }) {
        Text(str(this.file, 'name', '附件')).fontSize(uiText(14)).fontColor(ink(this.dark))
          .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
        Text(str(this.file, 'kind') === 'unavailable' ? '暂不可用' : (flag(this.file, 'image') ? '查看图片' : '查看文件'))
          .fontSize(uiText(12)).fontColor(muted(this.dark))
      }.alignItems(HorizontalAlign.Start).layoutWeight(1)
      Glyph({ icon: $r('app.media.ic_chevron'), side: 17, colorValue: muted(this.dark) })
    }
    .width(this.inStrip ? 218 : '82%').height(this.inStrip ? 88 : undefined)
    .constraintSize({ maxWidth: 330 }).padding(10)
    .borderRadius(13).border({ width: 1, color: stroke(this.dark) })
    .onClick(() => this.onOpen(this.file))
  }
}

@Component
struct PatchPanel {
  @Prop @Watch('prepare') change: Json = {}
  @Prop dark: boolean = false
  @Prop cwd: string = ''
  onOpen: (file: Json) => void = () => {}
  @State private lines: PatchLine[] = []
  @State private count: number = 5
  @State private first: number = 0
  @State private additions: number = 0
  @State private deletions: number = 0
  private lastText: string = ''
  private lastKind: string = ''
  private version: number = 0

  aboutToAppear(): void {
    this.prepare()
  }

  private prepare(): void {
    const text = str(this.change, 'diff')
    const kind = readable(this.change['kind'])
    // 同一轮的其他消息可能逐字到达，不要随之反复分割和统计已经展开的大补丁。
    if (this.version > 0 && this.lastText === text && this.lastKind === kind) return
    this.version++
    this.lastText = text
    this.lastKind = kind
    this.lines = patchLines(this.change)
    this.additions = this.lines.filter((line: PatchLine) => line.mark === '+').length
    this.deletions = this.lines.filter((line: PatchLine) => line.mark === '-').length
    // 缩略图优先露出第一处变化及其上下文，展开时才从第一个文件头开始。
    const index = this.lines.findIndex((line: PatchLine) => !!line.mark)
    this.first = Math.max(0, Math.min(index - 1, this.lines.length - 5))
  }

  private name(): string {
    const names = str(this.change, 'path').replace(new RegExp('\\\\', 'g'), '/').split('/')
    return names[names.length - 1] || '未知文件'
  }

  private visibleLines(): PatchLine[] {
    return this.count === 5 ? this.lines.slice(this.first, this.first + 5) : this.lines.slice(0, this.count)
  }

  private lineFill(mark: string): string {
    if (mark === '+') return this.dark ? '#202E31' : '#E5F2EE'
    if (mark === '-') return this.dark ? '#33262F' : '#FAECEF'
    return 'transparent'
  }

  build() {
    Column() {
      Row({ space: 8 }) {
        Text('‹ ›').fontSize(uiText(15)).fontWeight(FontWeight.Bold).fontColor(accent(this.dark))
        Text(this.name()).fontSize(uiText(14)).fontWeight(FontWeight.Medium).fontColor(ink(this.dark))
          .layoutWeight(1).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
        if (this.additions + this.deletions > 0) {
          Text('+' + this.additions.toString()).fontSize(uiText(13)).fontColor(green(this.dark))
          Text('−' + this.deletions.toString()).fontSize(uiText(13)).fontColor(red(this.dark))
        }
        SymbolGlyph($r('sys.symbol.arrow_up_right')).fontSize(15).fontColor([muted(this.dark)])
      }
      .height(39).padding({ left: 12, right: 12 }).backgroundColor(fill(this.dark)).width('100%')
      .accessibilityText('打开文件 ' + str(this.change, 'path'))
      .onClick(() => this.onOpen(attachment(str(this.change, 'path'), this.cwd, '', false, true)))
      ForEach(this.visibleLines(), (line: PatchLine) => {
        Text(line.text || ' ').fontSize(12).fontFamily('monospace').lineHeight(21).width('100%')
          .fontColor(line.mark === '+' ? green(this.dark) : line.mark === '-' ? red(this.dark) : ink(this.dark))
          .padding({ left: 11, right: 11 }).backgroundColor(this.lineFill(line.mark))
          .copyOption(CopyOptions.LocalDevice)
      }, (_line: PatchLine, i: number) =>
        this.version.toString() + ':' + (i + (this.count === 5 ? this.first : 0)).toString())
      if (this.lines.length > 5) {
        Row() {
          if (this.count < this.lines.length) {
            Button(this.count === 5 ? '查看改动 · ' + this.lines.length.toString() + ' 行' : '继续展开')
              .height(36).fontSize(uiText(13)).fontColor(accent(this.dark)).backgroundColor(Color.Transparent)
              .onClick(() => { this.count = this.count === 5 ? 100 : this.count + 100 })
          }
          if (this.count > 5) {
            Button('收起').height(36).fontSize(uiText(13)).fontColor(muted(this.dark)).backgroundColor(Color.Transparent)
              .onClick(() => { this.count = 5 })
          }
        }
      }
    }
    .width('100%').border({ width: 1, color: stroke(this.dark) }).borderRadius(13).clip(true)
  }
}

@Component
export struct ToolRecord {
  @Prop @Watch('readDetails') item: Json = {}
  @Prop dark: boolean = false
  @Prop @Watch('readDetails') cwd: string = ''
  @Prop active: boolean = false
  @Prop startExpanded: boolean = false
  onOpen: (file: Json) => void = () => {}
  onBrowse: () => void = () => {}
  onDetail: (item: Json) => void = () => {}
  @State private open: boolean = false
  @State private pending: boolean = false
  @State private changes: Json[] = []
  @State private files: Json[] = []
  @State private output: string = ''
  @State private command: string = ''
  @State private directory: string = ''
  @State private loaded: boolean = false
  private cachedKey: string = ''

  aboutToAppear(): void {
    this.open = this.startExpanded ||
      (this.active && str(this.item, 'type') === 'fileChange' && !flag(this.item, 'detailsDeferred'))
    this.readDetails()
    // 从执行栏点开的详情已经得到用户授权，与手动展开共用同一个忙碌态和重试入口。
    if (this.startExpanded && flag(this.item, 'detailsDeferred')) this.load()
  }

  private readDetails(): void {
    // 只沿用已展开卡片中、同一终态工具的解析结果。拿到新的完整数据总是重新解析。
    // 不保留原始大日志或重新下载，折叠卡片、切换目录、状态变化时立即失效。
    const key = toolDetailKey(this.item, this.cwd)
    const deferred = flag(this.item, 'detailsDeferred')
    if (this.open && deferred && key && key === this.cachedKey) return
    this.loaded = this.open && !deferred
    if (this.loaded) {
      this.cachedKey = key
      this.changes = rows(this.item, 'changes')
      this.output = outputText(this.item)
      this.files = toolAttachments(this.item, this.cwd)
      this.command = readable(this.item['command'])
      this.directory = str(this.item, 'cwd') || this.cwd
    } else {
      this.cachedKey = ''
      this.changes = []
      this.files = []
      this.output = ''
      this.command = ''
      this.directory = ''
    }
  }

  private toggle(): void {
    this.onBrowse()
    this.open = !this.open
    this.readDetails()
    // 仅由用户展开触发延迟读取。详情按 item.id 合并，关闭或离开页面不触发新请求。
    if (this.open && flag(this.item, 'detailsDeferred') && !flag(this.item, 'detailLoading')) {
      this.load()
    }
  }

  private async load(): Promise<void> {
    if (this.pending) return
    this.pending = true
    try {
      await this.onDetail(this.item)
    } finally {
      // 工作台只合并与当前会话相符的详情。读取失败时仍保留折叠项及重试入口。
      this.pending = false
    }
  }

  @Builder
  private statusIcon() {
    if (failed(this.item)) {
      Glyph({ icon: $r('app.media.ic_warn'), side: 18, colorValue: red(this.dark) }).accessibilityText('执行失败')
    } else if (str(this.item, 'status') === 'completed') {
      Glyph({ icon: str(this.item, 'type') === 'fileChange' ? $r('app.media.ic_file') :
        this.open ? $r('app.media.ic_down') : $r('app.media.ic_chevron'),
        side: 16, colorValue: muted(this.dark) }).accessibilityText('已完成')
    } else {
      Text('›_').border({ width: 1.5, color: accent(this.dark) }).borderRadius(2)
        .width(16).height(13).textAlign(TextAlign.Center).fontSize(10).fontColor(accent(this.dark))
        .accessibilityText('工具活动')
    }
  }

  @Builder
  private details() {
    Column({ space: 8 }) {
      if (!this.loaded) {
        if (this.pending || flag(this.item, 'detailLoading')) {
          Text('正在读取工具详情…').fontColor(muted(this.dark)).fontSize(uiText(13))
        } else {
          Button('重新读取详情').height(34).fontSize(uiText(13)).fontColor(accent(this.dark))
            .backgroundColor(fill(this.dark)).onClick(() => this.load())
        }
      } else {
        ForEach(this.changes, (_change: Json, index: number) => {
          PatchPanel({ change: this.changes[index], dark: this.dark, cwd: this.directory, onOpen: this.onOpen })
        }, (change: Json, index: number) => index.toString() + ':' + str(change, 'path'))
        if (!this.changes.length || failed(this.item) || str(this.item, 'exitCode')) {
          Text(toolStatus(this.item)).fontSize(uiText(12))
            .fontColor(failed(this.item) ? red(this.dark) : muted(this.dark))
        }
        if (this.command) {
          Text(this.command).fontFamily('monospace').fontSize(13).lineHeight(21)
            .fontColor(ink(this.dark)).copyOption(CopyOptions.LocalDevice)
        }
        if (this.output) {
          // 工具输出在会话内嵌套。短输出不抢外层的竖向滑动，长输出先滚到自身边界，
          // 再由 SELF_FIRST 把剩余位移交给会话，避免两个滚动区同时位移。
          Scroll() {
            Text(this.output).fontFamily('monospace').fontSize(12).lineHeight(19)
              .fontColor(ink(this.dark)).copyOption(CopyOptions.LocalDevice).padding(10).width('100%')
          }
          .edgeEffect(EdgeEffect.Spring, { alwaysEnabled: false })
          .nestedScroll({ scrollForward: NestedScrollMode.SELF_FIRST, scrollBackward: NestedScrollMode.SELF_FIRST })
          .constraintSize({ maxHeight: 340 }).backgroundColor(fill(this.dark)).borderRadius(11)
        }
        ForEach(this.files, (_file: Json, index: number) => {
          FileChip({ file: this.files[index], dark: this.dark, onOpen: this.onOpen })
        }, (_file: Json, index: number) => index.toString())
      }
    }
    .width('100%').alignItems(HorizontalAlign.Start).padding({ left: 28, bottom: 10 })
  }

  build() {
    Column() {
      Row({ space: 8 }) {
        // 单条成功记录用左侧展开箭头标明交互，失败和文件变更保留各自的状态图标。
        Stack() { this.statusIcon() }.width(18).margin({ right: 2 })
        Text(toolTitle(this.item)).fontSize(uiText(14)).lineHeight(uiText(14) * 1.5).letterSpacing(0.25)
          .fontColor(failed(this.item) ? red(this.dark) :
            str(this.item, 'status') === 'completed' && str(this.item, 'type') !== 'fileChange' ? muted(this.dark) : ink(this.dark))
          .maxLines(this.open ? undefined : 2).textOverflow({ overflow: TextOverflow.Ellipsis }).flexShrink(1)
        if (num(this.item, 'added', -1) >= 0 && num(this.item, 'removed', -1) >= 0) {
          Text('+' + str(this.item, 'added')).fontSize(uiText(13)).fontColor(green(this.dark)).fontWeight(FontWeight.Medium)
          Text('−' + str(this.item, 'removed')).fontSize(uiText(13)).fontColor(red(this.dark)).fontWeight(FontWeight.Medium)
        }
        if (failed(this.item) || str(this.item, 'status') !== 'completed' || str(this.item, 'type') === 'fileChange') {
          Glyph({ icon: this.open ? $r('app.media.ic_down') : $r('app.media.ic_chevron'),
            side: 16, colorValue: muted(this.dark) })
        }
      }
      .constraintSize({ minHeight: 46 }).width('100%').onClick(() => this.toggle())
      if (this.open) {
        this.details()
      }
    }
    .width('100%').alignItems(HorizontalAlign.Start)
  }
}

@Component
export struct TurnCard {
  @Prop @Watch('rebuild') turn: Json = {}
  thumbnails?: ThumbnailCache
  @Prop @Watch('rebuild') cwd: string = ''
  @Prop dark: boolean = false
  @Prop active: boolean = false
  @Prop executableId: string = ''
  onExecute: (item: Json) => void = () => {}
  onOpen: (file: Json) => void = () => {}
  onLink: (url: string) => void = () => {}
  onBrowse: () => void = () => {}
  onDetail: (item: Json) => void = () => {}
  onHistory: () => void = () => {}
  @State private parts: MessagePart[] = []
  @State private expanded: string[] = []

  aboutToAppear(): void {
    this.rebuild()
  }

  private rebuild(): void {
    this.parts = messageParts(this.turn, this.cwd)
  }

  private toggle(id: string): void {
    this.onBrowse()
    this.expanded = this.expanded.includes(id) ?
      this.expanded.filter((value: string) => value !== id) : this.expanded.concat([id])
  }

  @Builder
  private prose(index: number, activityIndex: number) {
    RichMessage({
      anchor: this.parts[index].kind === 'assistant' ? replyAnchor(this.turn, this.parts[index].item) : '',
      source: activityIndex < 0 ? this.parts[index].text : str(this.parts[index].activity[activityIndex], 'text'),
      dark: this.dark,
      onLink: (url: string) => {
        if (new RegExp('^https?://', 'i').test(url)) this.onLink(url)
        else this.onOpen(attachment(url, this.cwd))
      },
      onImage: (url: string, title: string) => this.onOpen(attachment(url, this.cwd, title, true))
    // 回复末端多留 2 vp 给中英文混排行末标点。用户气泡已经有独立的内边距。
    }).padding({ right: this.parts[index].kind === 'user' ? 0 : 2 })
  }

  // 普通消息自然换行后，ArkUI 默认会按最长的那一行反向收窄气泡，导致
  // 同样的长消息左边界随断词漂移。先取单行宽度，再交给父级的最大宽度裁定。
  // 短句继续按内容贴合。多段、链接和代码各自存在排版规则，不能用原始标记
  // 的长度替代它们的实际宽度，也不为流式回复额外做一次文字测量。
  private bubbleWidth(text: string): number | undefined {
    if (!text || text.includes('\n')) return undefined
    // 阅读区最多 720 vp。测量前一小段就足以判断常规长消息是否需要换行，
    // 避免为粘贴的大段内容再排版整篇。短消息交给原生文本按内容收缩。
    if (text.length < 12) return undefined
    const runs = inlineText(text.slice(0, 256))
    if (runs.length !== 1 || runs[0].kind !== 'text') return undefined
    const ui = this.getUIContext()
    const width = ui.getMeasureUtils().measureText({
      textContent: runs[0].text, fontSize: uiText(16), letterSpacing: 0.5
    })
    return width > 0 ? ui.px2vp(Math.ceil(width)) + 30 : undefined
  }

  @Builder
  private user(index: number) {
    Column({ space: 6 }) {
      // TurnModel 已经把图片稳定排在普通文件前面。只要首项是图，整条消息的
      // 附件就共用一条横栏；纯文件消息和工具详情保留原来的文件名卡片。
      if (this.parts[index].files.length && flag(this.parts[index].files[0], 'image')) {
        Scroll() {
          Row({ space: 8 }) {
            ForEach(this.parts[index].files, (file: Json, i: number) => {
              if (flag(file, 'image')) {
                PhotoTile({ file: this.parts[index].files[i], thumbnails: this.thumbnails,
                  dark: this.dark, onOpen: this.onOpen })
              } else {
                FileChip({ file: this.parts[index].files[i], inStrip: true, dark: this.dark, onOpen: this.onOpen })
              }
            }, (file: Json, i: number) => i.toString() + (flag(file, 'image') ? ':image' : ':file'))
          }
        }.width('100%').height(88).align(Alignment.Start).scrollable(ScrollDirection.Horizontal)
          .scrollBar(BarState.Off).edgeEffect(EdgeEffect.Spring, { alwaysEnabled: false })
      } else {
        ForEach(this.parts[index].files, (_file: Json, i: number) => {
          FileChip({ file: this.parts[index].files[i], dark: this.dark, onOpen: this.onOpen })
        }, (_file: Json, i: number) => i.toString())
      }
      if (this.parts[index].text) {
        Column() {
          this.prose(index, -1)
        }
        // 参考端按整个阅读区的 78% 限宽。父列已扣掉两侧各 20 vp，
        // 补回 40 × 0.78，短消息仍贴合内容，附件继续使用整行空间。
        .width(this.bubbleWidth(this.parts[index].text)).alignItems(HorizontalAlign.Start)
        .constraintSize({ maxWidth: 'calc(78% + 31.2vp)' }).padding({ left: 15, right: 15, top: 12, bottom: 12 })
        .backgroundColor(tint(this.dark))
        .borderRadius({ topLeft: 18, topRight: 18, bottomLeft: 18, bottomRight: 5 })
      }
      if (delivery(this.parts[index].item)) {
        Text(delivery(this.parts[index].item)).fontSize(uiText(12)).fontColor(muted(this.dark))
      }
    }.width('100%').alignItems(HorizontalAlign.End).margin({ bottom: 20 })
  }

  @Builder
  private generatedTitle(title: string, asynchronous: boolean) {
    // 只在模型文字和计划的标题中标明来源，不把真实命令、执行结果或用户输入标成生成内容。
    // 留出复制按钮的完整热区，窄屏或大字模式下让整段标识换行，不写入可复制的原文。
    Flex({ wrap: FlexWrap.Wrap, alignItems: ItemAlign.Center }) {
      Text(title).fontSize(uiText(17)).fontWeight(FontWeight.Bold).fontColor(ink(this.dark))
        .letterSpacing(title === 'Codex' ? -0.35 : 0).margin({ right: 9 })
      Text('AI 生成').fontSize(uiText(13)).lineHeight(uiText(13) * 1.45).fontColor(muted(this.dark))
      if (asynchronous) {
        Text('异步消息').fontSize(uiText(12)).fontColor(muted(this.dark)).margin({ left: 9 })
      }
    }.layoutWeight(1)
  }

  @Builder
  private response(index: number) {
    Column({ space: 8 }) {
      Row({ space: 9 }) {
        Image($r('app.media.bot')).width(30).height(27).objectFit(ImageFit.Contain)
          .interpolation(ImageInterpolation.None).accessibilityLevel('no')
        this.generatedTitle('Codex', str(this.parts[index].item, 'delivery') === 'async')
        CopyAction({ value: this.parts[index].text, color: muted(this.dark) })
      }.width('100%')
      this.prose(index, -1)
    }
    .id(replyAnchor(this.turn, this.parts[index].item))
    .width('100%').alignItems(HorizontalAlign.Start).margin({ bottom: 14 })
  }

  @Builder
  private plan(index: number) {
    Column({ space: 10 }) {
      Row() {
        this.generatedTitle(str(this.turn, 'status') === 'completed' ? '计划' :
          this.active ? '正在制定计划…' : '未完成的计划', false)
        CopyAction({ value: this.parts[index].text, color: accent(this.dark), label: '复制计划' })
      }.width('100%')
      this.prose(index, -1)
      if (this.executableId && this.executableId === str(this.parts[index].item, 'id') &&
        str(this.turn, 'status') === 'completed' && !this.active) {
        Button('执行计划').fontSize(uiText(15)).fontColor(Color.White).backgroundColor(action(this.dark)).height(42)
          .onClick(() => this.onExecute(this.parts[index].item))
      }
    }
    .width('100%').padding(15).alignItems(HorizontalAlign.Start).borderRadius(16)
    .border({ width: 1, color: stroke(this.dark) }).margin({ bottom: 18 })
  }

  @Builder
  private activity(index: number, j: number) {
    if (str(this.parts[index].activity[j], 'type') === 'agentMessage') {
      Column() {
        this.prose(index, j)
      }.alignItems(HorizontalAlign.Start).width('100%').margin({ top: 8, bottom: 4 })
    } else {
      ToolRecord({
        item: this.parts[index].activity[j], dark: this.dark, active: this.active, cwd: this.cwd,
        onOpen: this.onOpen, onDetail: this.onDetail, onBrowse: this.onBrowse
      })
    }
  }

  private batchKey(index: number, start: number): string {
    return JSON.stringify([this.parts[index].id, start, str(this.parts[index].activity[start], 'id')])
  }

  @Builder
  private batch(index: number, group: number, key: string) {
    Row({ space: 6 }) {
      Glyph({ icon: this.expanded.includes(key) ? $r('app.media.ic_down') : $r('app.media.ic_chevron'),
        side: 16, colorValue: muted(this.dark) })
      Text(this.parts[index].groups[group].title).fontSize(uiText(14)).fontColor(muted(this.dark)).layoutWeight(1)
    }.width('100%').constraintSize({ minHeight: 44 }).accessibilityGroup(true)
      .onClick(() => this.toggle(key))
    if (this.expanded.includes(key)) {
      Column() {
        ForEach(this.parts[index].groups[group].indexes, (j: number) => {
          this.activity(index, j)
        }, (j: number) => j.toString() + ':' + str(this.parts[index].activity[j], 'id'))
      }.width('100%').padding({ left: 12 })
    }
  }

  @Builder
  private process(index: number) {
    // 流式说明与工具共享一次来源标识。历史段落在收起时仍可看到失败次数。
    if (!this.active) {
      Row({ space: 7 }) {
        Text(this.parts[index].processLabel + ' · ' + this.parts[index].activity.length.toString() + ' 项活动')
          .fontSize(uiText(14)).fontColor(muted(this.dark)).flexShrink(1)
        if (this.parts[index].failures > 0) {
          Text(this.parts[index].failures.toString() + ' 次操作失败').fontColor(red(this.dark)).fontSize(uiText(13))
        }
        Blank()
        Glyph({ icon: this.expanded.includes(this.parts[index].id) ? $r('app.media.ic_down') :
          $r('app.media.ic_chevron'), side: 16, colorValue: muted(this.dark) })
      }.width('100%').constraintSize({ minHeight: 44 }).onClick(() => this.toggle(this.parts[index].id))
    }
    if (this.active || this.expanded.includes(this.parts[index].id)) {
      if (this.hasCommentary(index)) {
        Text('Codex · AI 生成').fontColor(muted(this.dark)).fontSize(uiText(13)).margin({ top: 8 })
      }
      ForEach(this.parts[index].groups, (group: ActivityGroup, g: number) => {
        if (this.parts[index].groups[g].title) {
          this.batch(index, g, this.batchKey(index, group.start))
        } else {
          this.activity(index, group.start)
        }
      }, (group: ActivityGroup, g: number) => g.toString() + ':' + this.batchKey(index, group.start))
    }
  }

  private hasCommentary(index: number): boolean {
    return this.parts[index].activity.some((item: Json) => str(item, 'type') === 'agentMessage')
  }

  build() {
    Column() {
      if (turnStart(this.turn) && this.parts.length > 0) {
        Text(turnStart(this.turn)).width('100%').textAlign(TextAlign.Center).fontSize(uiText(13))
          .lineHeight(uiText(13) * 1.35).letterSpacing(0.25).fontColor(muted(this.dark)).margin({ bottom: 15 })
      }
      // 键只确定位置和身份；正文始终从最新 parts 按索引读取，避免 SSE 刷新时销毁工具的展开状态。
      ForEach(this.parts, (part: MessagePart, index: number) => {
        if (part.kind === 'user') {
          this.user(index)
        } else if (part.kind === 'assistant') {
          this.response(index)
        } else if (part.kind === 'plan') {
          this.plan(index)
        } else {
          this.process(index)
        }
      }, (part: MessagePart, i: number) => i.toString() + ':' + part.id)
      if (flag(this.turn, 'historyMore') ||
        (str(this.turn, 'itemsView') === 'summary' && this.turn['historyMore'] !== false)) {
        Button(flag(this.turn, 'historyLoading') ? '正在读取…' : '加载执行过程')
          .fontColor(accent(this.dark)).backgroundColor(fill(this.dark))
          .enabled(!flag(this.turn, 'historyLoading')).onClick(() => this.onHistory())
      }
      if (readable(this.turn['error'])) {
        Text(readable(this.turn['error'])).fontSize(uiText(14)).fontColor(red(this.dark)).copyOption(CopyOptions.LocalDevice)
      }
    }
    .id('turn:' + str(this.turn, 'id'))
    .width('100%').alignItems(HorizontalAlign.Start).margin({ bottom: 8 })
  }
}
