import { LengthMetrics } from '@kit.ArkUI'
import { Glyph, ink, muted, paper, tint, accent, line, fill, action, bad } from './Palette'
import { uiText } from './Typography'
import { Row as Json, str, obj, flag } from '../network/Protocol'
import { decisions } from '../services/Timeline'
import { CopyAction } from '../messages/RichMessage'
import { readable } from '../messages/TurnModel'
import { Answer, Question, approvalFor, asyncQuestion, questionRequest, questionsFor, responseFor } from './AnswerForm'

function actionTitle(method: string): string {
  switch (method) {
    case 'item/commandExecution/requestApproval': return '允许运行这条命令吗？'
    case 'item/fileChange/requestApproval': return '允许修改这些文件吗？'
    case 'item/permissions/requestApproval': return '允许本轮使用这些权限吗？'
    default: return '请在桌面处理请求'
  }
}

function decisionLabel(key: string): string {
  switch (key) {
    case 'accept': return '本次允许'
    case 'decline': return '拒绝'
    case 'cancel': return '取消'
    case 'permissions': return '允许本轮权限'
    case 'reject': return '拒绝权限'
    default: return ''
  }
}

@Component
export struct RequestPanel {
  @Prop @Watch('updateRequest') request: Json = {}
  @Prop dark: boolean = false
  @Prop canAnswer: boolean = false
  @Prop title: string = ''
  @Prop cwd: string = ''
  onClose: () => void = () => {}
  onInfo?: () => void
  onAnswer: (response: Json) => Promise<void> = () => Promise.resolve()

  @State private questions: Question[] = []
  @State private values: Answer[] = []
  @State private error: string = ''
  @State private submitting: boolean = false
  @State private inspect: boolean = false
  @State private compact: boolean = false
  @State private shortPortrait: boolean = false
  @State private version: number = 0
  private identity: string = ''

  aboutToAppear(): void {
    this.updateRequest()
  }

  aboutToDisappear(): void {
    // 密码等本次回答既不写入草稿，也不进入下一次打开的表单。
    this.values = []
    this.identity = ''
  }

  private params(): Json {
    return obj(this.request, 'params')
  }

  private fingerprint(): string {
    // 快照刷新不丢失填写中的内容。同一 id 换题、授权范围改变时清空输入并重新展示。
    return JSON.stringify([str(this.request, 'threadId'), str(this.request, 'id'), str(this.request, 'method'),
      str(this.request, 'delivery'), flag(this.request, 'suggested'), this.request['questions'], this.params()])
  }

  private updateRequest(): void {
    const now = this.fingerprint()
    if (now === this.identity) return
    this.identity = now
    this.version++
    this.questions = questionsFor(this.request)
    this.values = this.questions.map((_q: Question) => new Answer())
    this.inspect = false
    this.error = ''
    this.submitting = false
  }

  private writeAllowed(): boolean {
    return this.canAnswer && !this.submitting && !!str(this.request, 'id') &&
      !['submitting', 'responding', 'unknown', 'resolved'].includes(str(this.request, 'status'))
  }

  private async submit(key: string): Promise<void> {
    if (!this.writeAllowed() || this.fingerprint() !== this.identity) return
    const version = this.version
    try {
      const result = questionRequest(this.request) ? responseFor(this.request, this.values) : approvalFor(this.request, key)
      if (!result) return
      // 立即禁用，连点和网络请求之间没有第二个可提交窗口。工作台还会再次检查当前主机与请求。
      this.submitting = true
      this.error = ''
      // 本地写盘失败也可能在一帧内完成，不保证 canAnswer 的中间状态送达组件。
      // 回调结束后释放本地锁，若结果待确认，canAnswer 仍然会阻止再次提交。
      await this.onAnswer(result)
    } catch (error) {
      if (!this.identity || version !== this.version) return
      this.error = error instanceof Error ? error.message : '请核对后再提交。'
    } finally {
      if (this.identity && version === this.version) this.submitting = false
    }
  }

  private feedback(): string {
    const state = str(this.request, 'status')
    if (state === 'unknown') return '提交结果待确认，请返回会话查询结果。'
    if (state === 'resolved') return '此请求已处理，请返回会话查看最新状态。'
    if (this.submitting || state === 'responding' || state === 'submitting') return '正在等待主机确认…'
    if (!this.canAnswer) return '当前暂不可提交，请确认连接和会话状态。'
    return this.error
  }

  private replace(index: number, answer: Answer): void {
    if (!this.writeAllowed()) return
    const next = this.values.slice()
    next[index] = answer
    this.values = next
    this.error = ''
  }

  private answered(): number {
    return this.questions.filter((q: Question, i: number) => this.values[i].values(q).length > 0).length
  }

  private heading(): string {
    if (flag(this.request, 'suggested')) return '回复这些问题'
    if (asyncQuestion(this.request)) return '回答问题'
    return questionRequest(this.request) ? '补充信息' : '操作审批'
  }

  private showContext(): void {
    if (this.onInfo) {
      this.onInfo()
      return
    }
    // 不离开正在填写的表单，避免核对来源时丢掉输入。只展示会话标识与路径，
    // 命令声明的实际执行目录仍以审批正文为准。
    const lines: string[] = []
    if (this.title) lines.push(this.title)
    if (this.cwd) lines.push('会话目录\n' + this.cwd)
    if (str(this.request, 'threadId')) lines.push('会话编号\n' + str(this.request, 'threadId'))
    this.getUIContext().showAlertDialog({
      title: '会话详情', message: lines.join('\n\n'),
      confirm: { value: '知道了', action: () => {} }
    })
  }

  @Builder
  private header() {
    Row() {
      Button({ type: ButtonType.Circle }) {
        Glyph({ icon: $r('app.media.ic_back'), side: 19, colorValue: ink(this.dark) })
      }.backgroundColor(Color.Transparent)
        .width(52).height(48).padding(0).accessibilityText('返回会话').onClick(() => this.onClose())
      Text(this.heading()).fontSize(uiText(18)).fontWeight(600).fontColor(ink(this.dark))
        .layoutWeight(1).textAlign(TextAlign.Center)
      if (this.onInfo || this.title || this.cwd || str(this.request, 'threadId')) {
        Button({ type: ButtonType.Circle }) {
          SymbolGlyph($r('sys.symbol.info_circle')).fontSize(19).fontColor([muted(this.dark)])
        }.width(52).height(48).padding(0).backgroundColor(Color.Transparent)
          .accessibilityText('查看会话详情').onClick(() => this.showContext())
      } else {
        Blank().width(52)
      }
    }.width('100%').constraintSize({ minHeight: 56 })
    Divider().color(line(this.dark))
  }

  @Builder
  private terminal(command: string) {
    Column() {
      Row({ space: 8 }) {
        Text('›_').fontColor('#DADBE6').fontSize(10).maxFontScale(1).fontWeight(FontWeight.Bold)
          .textAlign(TextAlign.Center).width(16).height(13)
          .border({ width: 1.5, color: '#DADBE6', radius: 2 })
        Text('终端命令').fontColor('#DADBE6').fontSize(uiText(14)).letterSpacing(0.25).layoutWeight(1)
        CopyAction({ value: command, color: '#DADBE6', label: '复制命令' })
      }
      .constraintSize({ minHeight: 48 }).width('100%').backgroundColor(this.dark ? '#262632' : '#2A2B39')
      .padding({ left: 16, right: 4 })
      Row({ space: 10 }) {
        // 命令独立等宽显示，首行提示符与内容共用行高且不进入剪贴板。
        // 路径和参数允许长串断行，不得以省略号代替用户需要核对的部分。
        Text('$').fontColor('#B6A2FF').fontSize(uiText(14)).lineHeight(20)
        Text(command).fontFamily('monospace').fontColor('#F9F9FF').fontSize(13).lineHeight(20)
          .layoutWeight(1).copyOption(CopyOptions.LocalDevice).wordBreak(WordBreak.BREAK_ALL)
      }.alignItems(VerticalAlign.Top).padding(17).width('100%')
    }.backgroundColor(this.dark ? '#101019' : '#20212F').borderRadius(16).clip(true).width('100%')
  }

  @Builder
  private field(label: string, value: string, code: boolean) {
    if (value) {
      Column({ space: 7 }) {
        Text(label).fontSize(uiText(14)).letterSpacing(0.25).fontColor(ink(this.dark)).fontWeight(600)
        if (code) {
          Text(value).fontSize(13).lineHeight(20).fontColor(ink(this.dark))
            .fontFamily('monospace').wordBreak(WordBreak.BREAK_ALL).copyOption(CopyOptions.LocalDevice)
        } else {
          Text(value).fontSize(uiText(15)).letterSpacing(0.25).lineHeight(uiText(15) * 1.65)
            .fontColor(ink(this.dark)).wordBreak(WordBreak.BREAK_WORD).copyOption(CopyOptions.LocalDevice)
        }
      }.width('100%').alignItems(HorizontalAlign.Start).margin({ top: code ? 16 : 20 })
    }
  }

  @Builder
  private approval() {
    if (!this.compact) {
      Image(this.dark ? $r('app.media.shield_dark') : $r('app.media.shield'))
        // 三个决定按钮占用的空间较多。优先保留命令与目录，在常见短竖屏
        // 使用像素插图原始的 112 × 60 尺寸，避免压缩正文字号和触控区域。
        .width(this.shortPortrait ? 112 : 224).height(this.shortPortrait ? 60 : 120)
        .objectFit(ImageFit.Contain).interpolation(ImageInterpolation.None)
        .margin({ top: this.shortPortrait ? 12 : 18, bottom: this.shortPortrait ? 10 : 16 }).accessibilityLevel('no')
    } else { Row().height(14) }
    Text(actionTitle(str(this.request, 'method'))).fontSize(uiText(22)).fontWeight(FontWeight.Bold)
      .fontColor(ink(this.dark)).textAlign(TextAlign.Center)
    Row({ space: 6 }) {
      Glyph({ icon: $r('app.media.ic_chat'), colorValue: muted(this.dark), side: 16 })
      Text(this.title || '返回会话').maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
        .fontSize(uiText(14)).fontColor(muted(this.dark)).fontWeight(FontWeight.Medium).flexShrink(1)
      Glyph({ icon: $r('app.media.ic_chevron'), colorValue: muted(this.dark), side: 15 })
    }.constraintSize({ minHeight: 48 }).margin({ bottom: 8 }).onClick(() => this.onClose())
    if (readable(this.params()['command'])) {
      this.terminal(readable(this.params()['command']))
    }
    this.field('申请原因', readable(this.params()['reason'] ?? this.params()['message']), false)
    // 权限、改动及授权根路径直接铺开，全部按原始结构展示，不截取字符串或隐藏子路径。
    this.field('申请权限', readable(this.params()['permissions']), true)
    this.field('文件修改', readable(this.params()['changes']), true)
    this.field('申请目录', readable(this.params()['grantRoot']), true)
    if (str(this.params(), 'cwd') || this.cwd) {
      Divider().color(line(this.dark)).margin({ top: 16, bottom: 14 })
      Row({ space: 8 }) {
        Glyph({ icon: $r('app.media.ic_folder'), colorValue: muted(this.dark), side: 20 })
        Text(str(this.params(), 'cwd') || '会话目录  ' + this.cwd)
          .fontSize(13).lineHeight(20).fontFamily('monospace').wordBreak(WordBreak.BREAK_ALL)
          .fontColor(muted(this.dark)).layoutWeight(1)
          .copyOption(CopyOptions.LocalDevice)
      }.width('100%')
    }
    Row() {
      Text('查看操作详情').layoutWeight(1).fontColor(muted(this.dark)).fontSize(uiText(13))
      Glyph({ icon: $r('app.media.ic_down'), colorValue: muted(this.dark), side: 17 }).rotate({ angle: this.inspect ? 180 : 0 })
    }.width('100%').constraintSize({ minHeight: 48 }).accessibilityGroup(true)
      .accessibilityText(this.inspect ? '收起操作详情' : '查看操作详情').onClick(() => { this.inspect = !this.inspect })
    if (this.inspect) {
      Text(readable(this.params())).width('100%').fontSize(13).lineHeight(20).fontFamily('monospace')
        .wordBreak(WordBreak.BREAK_ALL)
        .fontColor(ink(this.dark)).copyOption(CopyOptions.LocalDevice)
    }
  }

  private checked(index: number, label: string): boolean {
    return label ? this.values[index].selected.includes(label) : this.values[index].free
  }

  @Builder
  private option(index: number, label: string, description: string) {
    // 正式问题允许附带说明和多选。让选项与题干左侧对齐，右侧标记始终可见；
    // 私密答案只保留在密码框内部，不拼入读屏提示或者选项文字。
    Row({ space: 12 }) {
      Column({ space: 4 }) {
        Text(label || '其他回答').fontSize(uiText(16)).lineHeight(uiText(16) * 1.5)
          .letterSpacing(0.15).fontColor(ink(this.dark)).wordBreak(WordBreak.BREAK_WORD)
        if (description) {
          Text(description).fontSize(uiText(14)).lineHeight(uiText(14) * 1.43)
            .letterSpacing(0.25).fontColor(muted(this.dark)).wordBreak(WordBreak.BREAK_WORD)
        }
      }.layoutWeight(1).alignItems(HorizontalAlign.Start)
      Text(this.checked(index, label) ? '✓' : '').fontSize(13).maxFontScale(1)
        .width(19).height(19).textAlign(TextAlign.Center)
        .borderRadius(this.questions[index].multiple && label ? 4 : 10)
        .fontColor(Color.White).backgroundColor(this.checked(index, label) ? action(this.dark) : Color.Transparent)
        .border({ width: 1.5, color: this.checked(index, label) ? action(this.dark) : muted(this.dark) })
    }.padding({ left: 16, right: 16, top: 12, bottom: 12 }).width('100%')
      .constraintSize({ minHeight: description ? 72 : 56 })
      .border({ width: 1, radius: 14, color: this.checked(index, label) ? accent(this.dark) : line(this.dark) })
      .backgroundColor(this.checked(index, label) ? tint(this.dark) : paper(this.dark))
      .accessibilityGroup(true).accessibilitySelected(this.checked(index, label))
      .enabled(this.writeAllowed()).onClick(() => this.replace(index, this.values[index].choose(this.questions[index], label)))
  }

  @Builder
  private choices(q: Question, i: number) {
    // 对话中的异步提问与正式问题分开排版。短选项可以并排，长选项按可用宽度
    // 换行。外层统一保留触控高度，不改变 option 与自由输入之间互斥的提交规则。
    Flex({ wrap: FlexWrap.Wrap, space: { main: LengthMetrics.vp(8), cross: LengthMetrics.vp(4) } }) {
      ForEach(q.labels, (label: string, j: number) => {
        Row({ space: 6 }) {
          if (this.checked(i, label)) {
            SymbolGlyph($r('sys.symbol.checkmark')).fontSize(15).fontColor([accent(this.dark)])
          }
          Text(label).fontSize(uiText(14)).lineHeight(uiText(14) * 1.43).fontWeight(FontWeight.Medium)
            .letterSpacing(0.1).fontColor(this.checked(i, label) ? accent(this.dark) : ink(this.dark))
            .wordBreak(WordBreak.BREAK_WORD).flexShrink(1)
        }.constraintSize({ minHeight: 44, maxWidth: '100%' }).padding({ top: 8, bottom: 8, left: 12, right: 12 })
          .border({ radius: 10, width: 1, color: this.checked(i, label) ? accent(this.dark) : line(this.dark) })
          .backgroundColor(this.checked(i, label) ? tint(this.dark) : paper(this.dark))
          .accessibilityGroup(true).accessibilitySelected(this.checked(i, label))
          .enabled(this.writeAllowed()).onClick(() => this.replace(i, this.values[i].choose(q, label)))
      }, (_label: string, j: number) => j.toString())
    }.width('100%')
  }

  private inputLabel(q: Question, i: number): string {
    // 多题时键盘可能遮住题干，提示词保留当前题号，避免把两个回答框混淆。
    const prefix = this.questions.length > 1 ? '第 ' + (i + 1).toString() + ' 题 · ' : ''
    return prefix + (q.secret ? '私密回答' : q.labels.length ? '自行填写回答' : '你的回答')
  }

  @Builder
  private question(q: Question, i: number) {
    Column({ space: 8 }) {
      if (i > 0) {
        Divider().color(line(this.dark)).margin({ bottom: 8 })
      }
      Row({ space: 10 }) {
        if (this.questions.length > 1) {
          Text('第 ' + (i + 1).toString() + ' 题').fontSize(uiText(14)).fontWeight(600)
            .fontColor(accent(this.dark)).backgroundColor(tint(this.dark)).borderRadius(8)
            .padding({ left: 9, right: 9, top: 3, bottom: 3 })
        }
        Text((q.labels.length ? (q.multiple ? '多选' : '单选') + (q.other ? '或自填' : '') : '自由输入') +
          (q.secret ? ' · 私密回答' : '')).fontSize(uiText(12)).fontColor(muted(this.dark)).flexShrink(1)
      }
      Text(q.title).fontSize(uiText(16)).fontWeight(600).lineHeight(uiText(16) * 1.45)
        .letterSpacing(0.25).fontColor(ink(this.dark)).copyOption(CopyOptions.LocalDevice)
      if (q.labels.length && asyncQuestion(this.request)) {
        this.choices(q, i)
      } else {
        ForEach(q.labels, (label: string, j: number) => {
          this.option(i, label, q.descriptions[j])
        }, (_label: string, j: number) => j.toString())
      }
      if (q.labels.length && q.other && !asyncQuestion(this.request)) {
        this.option(i, '', '')
      }
      if (!q.labels.length || this.values[i].free || asyncQuestion(this.request)) {
        if (q.secret) {
          TextInput({ text: this.values[i].text, placeholder: this.inputLabel(q, i) })
            .type(InputType.Password).showPasswordIcon(false).enableAutoFill(false)
            .fontSize(uiText(16)).placeholderFont({ size: uiText(16) })
            .width('100%').height(52).border({ width: 1, color: line(this.dark), radius: 14 })
            .placeholderColor(muted(this.dark)).backgroundColor(fill(this.dark)).fontColor(ink(this.dark))
            .copyOption(CopyOptions.None).enabled(this.writeAllowed())
            .onChange((value: string) => this.replace(i, this.values[i].input(value)))
        } else {
          // 长答案需要在输入框内滚动查看和修改，外层题目列表只负责整页滚动。
          TextArea({ text: this.values[i].text, placeholder: this.inputLabel(q, i) })
            .fontSize(uiText(16)).lineHeight(uiText(16) * 1.5).letterSpacing(0.25)
            .fontColor(ink(this.dark)).placeholderFont({ size: uiText(16) }).placeholderColor(muted(this.dark))
            .width('100%')
            .constraintSize({ minHeight: q.labels.length ? 52 : 72, maxHeight: 160 })
            .padding({ left: 16, right: 16, top: 14, bottom: 14 }).border({ width: 1, color: line(this.dark), radius: 14 })
            .backgroundColor(fill(this.dark)).enabled(this.writeAllowed())
            .onChange((value: string) => this.replace(i, this.values[i].input(value)))
        }
      }
    }.alignItems(HorizontalAlign.Start).width('100%').margin({ top: 16 })
  }

  @Builder
  private questionList() {
    if (this.questions.length === 0) {
      Text('暂不支持此问题格式，请在 Codex 桌面回答。').fontSize(uiText(14)).margin({ top: 16 }).fontColor(muted(this.dark))
    } else {
      this.field('补充说明', readable(this.params()['reason'] ?? this.params()['message']), false)
      if (asyncQuestion(this.request)) {
        Text('将以普通消息发送，保留当前草稿和附件。').fontColor(muted(this.dark)).margin({ top: 12 })
          .width('100%').fontSize(uiText(14)).letterSpacing(0.25)
      }
      if (this.params()['isBlocking'] === false) {
        Text('任务会继续进行，可以稍后回答。').fontColor(muted(this.dark)).margin({ top: 8 }).fontSize(uiText(14))
      }
      ForEach(this.questions, (q: Question, i: number) => {
        this.question(q, i)
      }, (q: Question, i: number) => this.version.toString() + ':' + i.toString() + ':' + q.id)
    }
  }

  @Builder
  private action(key: string, label: string, primary: boolean) {
    Button({ type: ButtonType.Normal }) {
      Row({ space: 8 }) {
        if (key === 'accept' || key === 'permissions') {
          SymbolGlyph($r('sys.symbol.checkmark')).fontSize(18).fontColor([Color.White])
        }
        Text(label).fontSize(uiText(14)).fontWeight(FontWeight.Medium).letterSpacing(0.1)
          .fontColor(primary ? Color.White : ink(this.dark))
      }
    }.height(questionRequest(this.request) ? 50 : 52).width('100%').accessibilityText(label)
      .backgroundColor(primary ? (action(this.dark)) : paper(this.dark))
      .border({ width: primary ? 0 : 1, color: line(this.dark), radius: 15 }).enabled(this.writeAllowed())
      .onClick(() => this.submit(key))
  }

  @Builder
  private footer() {
    Column({ space: 10 }) {
      if (this.feedback()) {
        Text(this.feedback()).fontSize(uiText(14)).fontColor(bad(this.dark))
      }
      if (questionRequest(this.request)) {
        if (this.questions.length > 0) {
          this.action('answer', flag(this.request, 'suggested') ? '发送回复' : '提交回答', true)
        }
      } else if (decisions(this.request).length === 0) {
        Text('此请求需要在 Codex 桌面处理，结果会自动同步。').fontSize(uiText(14)).fontColor(muted(this.dark))
      } else {
        ForEach(decisions(this.request), (key: string) => {
          if (approvalFor(this.request, key)) {
            this.action(key, decisionLabel(key), key === 'accept' || key === 'permissions')
          }
        }, (key: string) => this.version.toString() + ':' + key)
        Row({ space: 6 }) {
          SymbolGlyph($r('sys.symbol.lock')).fontSize(13).fontColor([muted(this.dark)])
          Text(str(this.request, 'method') === 'item/permissions/requestApproval' ? '授权仅在本轮生效' : '仅对本次请求生效')
            .fontSize(uiText(12)).letterSpacing(0.4).fontColor(muted(this.dark))
        }
      }
    }.width('100%').padding({ top: questionRequest(this.request) ? 16 : 10, bottom: 12 })
  }

  private pinActions(): boolean {
    // 竖屏下聊天问答与审批保留独立操作区。软键盘压缩窗口、横屏、大字与错误说明
    // 都跟随正文滚动，避免占满视口。正式工具问答沿用随内容提交的布局。
    return (!questionRequest(this.request) || asyncQuestion(this.request)) && !this.compact && !this.feedback()
  }

  build() {
    Column() {
      if (questionRequest(this.request)) {
        Row() {
          Text(this.heading()).fontSize(uiText(22)).fontWeight(600).fontColor(ink(this.dark)).layoutWeight(1)
          if (this.questions.length > 1) {
            Text('已答 ' + this.answered().toString() + ' / ' + this.questions.length.toString())
              .fontColor(accent(this.dark)).fontSize(uiText(14)).fontWeight(FontWeight.Medium)
              .margin({ right: 8 })
          }
          Button({ type: ButtonType.Circle }) {
            Glyph({ icon: $r('app.media.ic_close'), side: 20, colorValue: muted(this.dark) })
          }.width(48).height(48).padding(0).backgroundColor(Color.Transparent).accessibilityText('关闭')
            .enabled(!this.submitting).onClick(() => this.onClose())
        }.width('100%').constraintSize({ maxWidth: 720 }).padding({ left: 24, right: 12 })
      } else { this.header() }
      // 短屏和大字号时允许整个表单滚动，避免授权范围或底部决定按钮被系统键盘挡住。
      Scroll() {
        Column() {
          // 命令、路径等按值传给 Builder。请求版本变化时同时重建上下文和按钮，
          // 避免同一 id 的审批参数被替换后，旧命令仍显示在新决定的上方。
          ForEach([this.version], (_version: number) => {
            if (questionRequest(this.request)) {
              this.questionList()
            } else {
              this.approval()
            }
            if (!this.pinActions()) { this.footer() }
          }, (version: number) => version.toString())
        }.width('100%').constraintSize({ maxWidth: 720 })
          .padding({ left: 24, right: 24, bottom: this.pinActions() ? 0 : 12 })
      }.layoutWeight(1).width('100%').align(Alignment.Top).scrollBar(BarState.Auto)
        .edgeEffect(EdgeEffect.Spring, { alwaysEnabled: true })
      if (this.pinActions()) {
        Column() {
          Divider().color(line(this.dark))
          this.footer()
        }.width('100%').constraintSize({ maxWidth: 720 }).padding({ left: 24, right: 24 })
      }
    }
    .width('100%').height('100%').backgroundColor(paper(this.dark))
    .onSizeChange((_before: SizeOptions, size: SizeOptions) => {
      this.shortPortrait = Number(size.height) < 800 && decisions(this.request).length > 2
      this.compact = Number(size.height) < 616 ||
        this.getUIContext().fp2px(16) > this.getUIContext().vp2px(21)
    })
  }
}
