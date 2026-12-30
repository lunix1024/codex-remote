import { common } from '@kit.AbilityKit';
import { FrameCallback } from '@kit.ArkUI';
import { Row as Data, str, obj, flag } from '../network/Remote';
import { displayModel, effortLabel, reviewerLabel } from '../services/SessionOptions';
import { capable } from '../services/Timeline';
import { MessagePosition } from '../services/MessagePosition';
import { Workbench } from '../services/Workbench';
import { ThumbnailCache } from '../files/Thumbnails';
import { TurnCard } from '../messages/TurnCard';
import { ExecutionStatus } from '../messages/ExecutionStatus';
import { PendingPanel } from './Panel';
import { uiText } from './Typography';
import { accent, action, muted, paper, ink, line, tint, good, bad, Glyph, MenuItemRow, stateColor } from './Palette';

// 工作台修改草稿后，TextArea 要到下一次布局才拿到全文。直接在点击回调里移动
// 光标会被旧的空文本截断到 0，等该帧布局结束再操作，避免依赖固定延时。
class ComposerCaret extends FrameCallback {
  private afterLayout: () => void;

  constructor(afterLayout: () => void) {
    super();
    this.afterLayout = afterLayout;
  }

  onIdle(_remaining: number): void { this.afterLayout(); }
}

@Component
export struct Chat {
  @ObjectLink w: Workbench;
  @Prop dark: boolean = false;
  private readingPosition: MessagePosition = new MessagePosition();
  @State private positioned: boolean = false;
  @State private away: boolean = false;
  @Prop wide: boolean = false;
  @State private more: boolean = false;
  @State private pickingSource: boolean = false;
  @State private refreshing: boolean = false;
  @State private availableHeight: number = 680;
  private input: TextAreaController = new TextAreaController();
  @State private composing: boolean = false;
  private editorFocused: boolean = false;
  private originalHost: string = '';
  private originalThread: string = '';
  private thumbnails?: ThumbnailCache;

  aboutToAppear(): void {
    this.originalHost = this.w.address();
    this.originalThread = this.w.id();
    // 会话组件按主机和会话编号独立创建。切换会话时不复用旧连接和缓存文件。
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
    if (this.w.api) this.thumbnails = new ThumbnailCache(this.w.api, context?.cacheDir ?? '');
  }

  aboutToDisappear(): void {
    this.thumbnails?.close();
  }

  // 弹层显示期间也可能被动断开、切换主机或会话。点击时重新确认身份，
  // 防止对旧界面点下的操作落到刚进入的会话。
  private current(): boolean {
    return this.w.address() === this.originalHost && this.w.id() === this.originalThread && this.w.page === 'chat';
  }

  private compact(): boolean { return this.availableHeight < 520; }

  // 键盘弹起后，常规竖屏仍能看见约四行，极矮窗口给消息和发送键留出空间。
  // 这里只约束视口高度，文字超过视口时由原生编辑器跟随插入点滚动。
  private composerHeightLimit(): number {
    if (!this.compact()) return 150;
    return this.availableHeight >= 380 ? 106 : 75;
  }

  private inputHint(): string {
    if (str(this.w.selected, 'activeTurnId')) {
      return capable(this.w.selected, 'steer') ? '追加要求…' : '任务完成后发送…';
    }
    return str(obj(this.w.selected, 'settings'), 'mode') === 'plan' ? '描述需求，先制定计划…' : '给 Codex 发送消息…';
  }

  private refreshChat(): void {
    if (this.refreshing || !this.current()) return;
    this.refreshing = true;
    this.w.detail().finally(() => { this.refreshing = false; });
  }

  private canCreate(): boolean {
    return this.w.connected() && !this.w.writing && !str(this.w.currentOp('__new__'), 'id');
  }

  private menuAction(page: string): void {
    this.more = false;
    if (!this.current()) return;
    if (page === 'refresh') this.refreshChat();
    else if (page !== 'new' || this.canCreate()) this.w.page = page;
  }

  private chooseSource(image: boolean): void {
    this.pickingSource = false;
    if (this.current() && this.w.canCompose()) this.w.pick(image);
  }

  @Builder
  private menu() {
    Scroll() {
      Column() {
        MenuItemRow({ caption: '会话设置', icon: $r('app.media.ic_sliders'), dark: this.dark,
          onTap: () => this.menuAction('settings') })
        MenuItemRow({ caption: '会话详情', icon: $r('app.media.ic_chat'), dark: this.dark,
          onTap: () => this.menuAction('details') })
        MenuItemRow({ caption: '刷新会话', icon: $r('app.media.ic_run'), dark: this.dark,
          onTap: () => this.menuAction('refresh') }).enabled(!this.refreshing)
        MenuItemRow({ caption: '新建会话', icon: $r('app.media.ic_plus'), dark: this.dark,
          onTap: () => this.menuAction('new') }).enabled(this.canCreate())
      }.width('100%').padding({ left: 20, right: 20, bottom: 24 })
    }.width('100%').height('100%').align(Alignment.Top)
      .edgeEffect(EdgeEffect.Spring, { alwaysEnabled: true })
  }

  @Builder
  private sources() {
    Scroll() {
      Column() {
        MenuItemRow({ caption: '相册', sub: '选择图片', icon: $r('app.media.ic_photo'),
          dark: this.dark, onTap: () => this.chooseSource(true) })
        MenuItemRow({ caption: '文件', sub: '选择文档或其他附件', icon: $r('app.media.ic_file'),
          dark: this.dark, onTap: () => this.chooseSource(false) })
      }.width('100%').padding({ left: 20, right: 20, bottom: 24 })
    }.width('100%').height('100%').align(Alignment.Top)
      .edgeEffect(EdgeEffect.Spring, { alwaysEnabled: true })
  }

  private firstTurn(): string {
    return this.w.turns.length ? str(this.w.turns[0], 'id') : '';
  }

  private measure(size: SizeOptions, content: boolean): void {
    if (this.readingPosition.measure(Number(size.height), content, this.firstTurn())) this.positioned = true;
  }

  private loadPrevious(): void {
    this.readingPosition.beforeHistory(this.firstTurn());
    this.w.older().finally(() => { this.readingPosition.afterHistory(this.firstTurn()); });
  }

  private link(url: string): void {
    if (!new RegExp('^https?://', 'i').test(url)) return;
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
    this.getUIContext().showAlertDialog({
      title: '在浏览器打开链接？', message: url,
      primaryButton: { value: '取消', action: () => {} },
      secondaryButton: { value: '打开', action: () => {
        context.openLink(url).catch(() => this.w.show('无法打开链接。'));
      } }
    });
  }

  private execute(turn: Data, item: Data): void {
    const body: Data = { 'sourceTurnId': str(turn,'id'), 'planItemId': str(item,'id') };
    this.getUIContext().showAlertDialog({
      title: '开始执行此计划？', message: '将按上方计划开始执行，并恢复普通模式。',
      primaryButton: { value: '取消', action: () => {} },
      secondaryButton: { value: '开始执行', action: () => { if (this.current()) this.w.command('execute-plan', body); } }
    });
  }

  private stopTask(): void {
    const turn = str(this.w.selected, 'activeTurnId');
    this.getUIContext().showAlertDialog({
      title: '停止当前任务？', message: '已完成的改动会保留，你可以稍后继续发送消息。',
      primaryButton: { value: '继续执行', action: () => {} },
      secondaryButton: { value: '停止任务', fontColor: bad(this.dark), action: () => {
        if (this.current()) this.w.command('interrupt', { 'turnId': turn });
      } }
    });
  }

  private caption(): string {
    const mode = obj(this.w.selected, 'settings');
    const effort = str(mode, 'effort');
    const model = str(mode, 'model');
    return (flag(mode, 'fastMode') ? 'Fast · ' : '') + (model ? displayModel(this.w.options, model) : '模型设置') +
      ' · ' + (effort ? effortLabel(effort) : '默认') + ' · ' + reviewerLabel(str(mode, 'approvalsReviewer'));
  }

  @Builder
  header() {
    // 两侧各保留 48 vp 的点击区，宽屏隐藏返回键时也不改变标题的中心。
    // 最小高度由双行文字与上下留白决定，系统大字号下允许顶栏自然增高。
    Row() {
      if (this.wide) {
        Blank().width(48).height(48)
      } else {
        Button({ type: ButtonType.Circle }) {
          Glyph({ icon: $r('app.media.ic_back'), colorValue: muted(this.dark), side: 19 })
        }.width(48).height(48).backgroundColor(Color.Transparent).accessibilityText('返回会话列表')
          .onClick(() => { this.w.leaveChat(); })
      }
      Column({ space: 2 }) {
        Text(str(this.w.selected, 'title') || '新会话').fontSize(uiText(17)).fontWeight(600)
          .lineHeight(uiText(17) * 1.35).letterSpacing(0.25)
          .fontColor(ink(this.dark)).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
        Row() {
          Circle().width(5).height(5).margin({ right: 5 })
            .fill(this.w.connected() ? (this.dark ? good(true) : '#3B8066') : bad(this.dark))
          Text(this.w.connected() ? this.w.threadLabel(this.w.selected) : '连接中…')
            .fontSize(uiText(13)).lineHeight(uiText(13) * 1.3).letterSpacing(0.25)
            .fontColor(muted(this.dark)).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
            .constraintSize({ maxWidth: '84%' })
          Glyph({ icon: $r('app.media.ic_down'), side: 13, colorValue: muted(this.dark) }).margin({ left: 2 })
        }
      }.layoutWeight(1).constraintSize({ minHeight: 52 }).justifyContent(FlexAlign.Center)
        .accessibilityGroup(true).accessibilityText('会话详情')
        .onClick(() => { this.w.page = 'details'; })
      Button({ type: ButtonType.Circle }) {
        Glyph({ icon: $r('app.media.ic_more'), colorValue: muted(this.dark), side: 19 })
      }.width(48).height(48).backgroundColor(Color.Transparent).accessibilityText('更多操作')
        .onClick(() => { this.input.stopEditing(); this.more = true; })
        .bindSheet(this.more, this.menu(), { height: 320, preferType: SheetType.BOTTOM,
          showClose: false, backgroundColor: paper(this.dark), onWillDisappear: () => { this.more = false; } })
    }.padding({ left: 8, right: 8, top: 6, bottom: 6 }).width('100%')
      .border({ width: { bottom: 0.7 }, color: line(this.dark) })
  }

  @Builder
  content() {
    Stack({ alignContent: Alignment.BottomEnd }) {
      if (!this.w.turns.length && !this.w.olderCursor) {
        // 最新一页若只有过滤掉的内部事件，仍应保留进入更早消息的按钮。
        // 加载占位与消息滚动区分别挂载，避免把转圈占位的高度当成首屏消息高度。
        Column({ space: 10 }) {
          if (!this.w.detailFailed) {
            if (this.w.detailReady) {
              Image($r('app.media.bot')).width(44).height(40).interpolation(ImageInterpolation.None).margin({ top: 84 })
              Text('会话已准备好，发送消息开始工作。').fontSize(uiText(15)).fontColor(muted(this.dark)).textAlign(TextAlign.Center)
            } else {
              LoadingProgress().width(26).height(26).color(accent(this.dark)).margin({ top: 42 })
            }
          }
        }.height('100%').width('100%').padding({ top: 18 })
      } else {
        Refresh({ refreshing: this.refreshing }) {
          this.messages()
        }.width('100%').height('100%').onRefreshing(() => this.refreshChat())
      }
      if (this.away) {
        Button({ type: ButtonType.Circle }) {
          Glyph({ icon: $r('app.media.ic_up'), colorValue: accent(this.dark), side: 21 }).rotate({ angle: 180 })
        }.backgroundColor(paper(this.dark)).width(48).height(48).margin({ right: 16, bottom: 8 })
          .border({ radius: 24, width: 1, color: line(this.dark) })
          .accessibilityText('回到最新消息').onClick(() => { this.away = false; this.readingPosition.latest(); })
      }
    }.width('100%').layoutWeight(1)
  }

  @Builder
  private messages() {
    Scroll(this.readingPosition.scroll) {
      Column({ space: 10 }) {
        if (this.w.olderCursor) {
          Button(this.w.historyLoading ? '正在读取…' : '加载更早的消息').backgroundColor(Color.Transparent)
            .fontSize(uiText(13)).fontColor(accent(this.dark)).enabled(!this.w.historyLoading).onClick(() => this.loadPrevious())
        }
        // ForEach 只通过轮次编号保持已展开组件，正文从实时数组按位置读取；
        // 加载更早的页面会改变位置，此时重建受影响项，不用长段正文作为键。
        ForEach(this.w.turns, (turn: Data, index: number) => {
          TurnCard({ turn: this.w.turns[index], cwd: str(this.w.selected,'cwd'), dark: this.dark,
            thumbnails: this.thumbnails,
            active: str(this.w.selected,'activeTurnId') === str(turn,'id'),
            executableId: index === this.w.turns.length - 1 ? this.w.plan() : '',
            onExecute: (item: Data) => this.execute(turn, item),
            onOpen: (source: Data) => { this.w.preview = source; this.w.page = 'file'; },
            onLink: (url: string) => this.link(url),
            onDetail: (item: Data) => this.w.expand(this.w.turns[index], item),
            onHistory: () => { this.w.expand(this.w.turns[index]); }
          })
        }, (item: Data, index: number) => str(item,'id') + ':' + index)
      }.width('100%').constraintSize({ maxWidth: 720 }).padding({ left: 20, right: 20, top: 16, bottom: 8 })
        .onSizeChange((_before: SizeOptions, now: SizeOptions) => this.measure(now, true))
    }.height('100%').width('100%').align(Alignment.Top).scrollBar(BarState.Auto)
    .edgeEffect(EdgeEffect.Spring, { alwaysEnabled: true })
    .opacity(this.positioned ? 1 : 0)
    .onSizeChange((_before: SizeOptions, now: SizeOptions) => this.measure(now, false))
    .onWillScroll((_x: number, y: number, state: ScrollState, source: ScrollSource) => {
      if (this.readingPosition.reading(y, state, source)) this.away = true;
      if (source === ScrollSource.DRAG && y !== 0) this.input.stopEditing();
    })
    .onReachEnd(() => { this.readingPosition.reachedEnd(); this.away = false; })
  }

  private openRequest(request: Data): void {
    if (!this.current()) return;
    // 同一个请求可能在界面加载后补充了参数。按业务身份取当前值进入只读核对页，
    // 绝不自动沿用旧参数或旧回答；真正提交时工作台会再核对完整内容。
    const current = this.w.requests.find((item: Data) => str(item, 'id') === str(request, 'id')) ??
      this.w.question();
    if (str(request, 'id') !== str(current, 'id') || str(request, 'method') !== str(current, 'method') ||
      str(request, 'threadId') !== str(current, 'threadId') || str(request, 'turnId') !== str(current, 'turnId') ||
      !this.w.sameRequest(current)) return;
    this.input.stopEditing();
    this.w.activeRequest = current;
    this.w.page = 'request';
  }

  private isApproval(request: Data): boolean {
    return !!str(request,'method') && str(request,'method') !== 'item/tool/requestUserInput' &&
      str(request,'delivery') !== 'async';
  }

  @Builder
  private requestCard(request: Data, approval: boolean) {
    Row({ space: 12 }) {
      Glyph({ icon: approval ? $r('app.media.ic_approval') : $r('app.media.ic_chat'), side: 21,
        colorValue: approval ? stateColor('待审批', this.dark) : accent(this.dark) })
      Text(approval ? '等待你的审批' : flag(request,'suggested') ? '回复这些问题' : '需要你的回答')
        .fontColor(approval ? stateColor('待审批', this.dark) : accent(this.dark))
        .fontSize(uiText(15)).fontWeight(FontWeight.Medium).layoutWeight(1)
      Glyph({ icon: $r('app.media.ic_chevron'), side: 17,
        colorValue: approval ? stateColor('待审批', this.dark) : accent(this.dark) })
    }.width('100%').constraintSize({ minHeight: this.compact() ? 42 : 52 }).borderRadius(16)
      .padding({ left: 16, right: 14, top: 8, bottom: 8 }).accessibilityGroup(true)
      .backgroundColor(approval ? (this.dark ? '#49331E' : '#FFF1DC') : tint(this.dark))
      .onClick(() => this.openRequest(request))
  }

  private fillHint(expected: Data): void {
    // 整条预览都可点。中文输入法组词时，已提交文本可能仍然
    // 为空，必须同时保护预编辑内容。采纳只更新草稿，不调用发送接口。
    if (!this.current() || this.more || this.pickingSource || this.composing || this.w.draft ||
      !this.w.acceptHint(expected)) return;
    const text = this.w.draft;
    const context = this.getUIContext();
    try {
      if (!this.editorFocused) context.getFocusController().requestFocus('conversation-composer');
    } catch {
      // 窗口失焦或组件已卸载时仍保留采纳的草稿，不对其他会话重试聚焦。
      return;
    }
    context.postFrameCallback(new ComposerCaret(() => {
      if (this.editorFocused && this.current() && !this.composing && this.w.draft === text) {
        this.input.caretPosition(text.length);
      }
    }));
  }

  @Builder
  private hint() {
    // 闭包捕获用户实际看到的对象。同一轮的建议也可能被替换，用修订号重建
    // 按钮并取消旧手势，不将可能包含私密内容的预测正文用作组件标识。
    ForEach([this.w.suggestion], (expected: Data) => {
      Button({ type: ButtonType.Normal }) {
        Row({ space: 8 }) {
          Glyph({ icon: $r('app.media.ic_sparkles'), side: 17, colorValue: accent(this.dark) })
          // 来源只在预览中展示，填入和编辑仍使用桌面传来的原文。和建议共用一段，
          // 避免键盘弹出时多占一行，右侧「填入」始终有独立空间。
          Text() {
            Span('AI 生成建议  ').fontSize(uiText(13)).fontColor(muted(this.dark))
            Span(str(expected, 'text'))
          }.layoutWeight(1).fontSize(uiText(14)).fontColor(ink(this.dark))
            .lineHeight(uiText(14) * 1.45).letterSpacing(0.1)
            .maxLines(this.compact() ? 1 : 2).textOverflow({ overflow: TextOverflow.Ellipsis })
          Text('填入').fontColor(accent(this.dark)).fontSize(uiText(14)).fontWeight(FontWeight.Medium)
        }.width('100%')
      }.width('100%').constraintSize({ minHeight: 48 }).borderRadius(15)
        .backgroundColor(tint(this.dark)).padding({ left: 12, right: 12, top: 8, bottom: 8 })
        .accessibilityText('填入桌面 AI 生成建议，' + str(expected, 'text'))
        .onClick(() => { this.fillHint(expected); })
    }, (_expected: Data) => this.w.hintRevision.toString())
  }

  @Builder
  contextual() {
    if (this.w.detailFailed) {
      Button('读取会话失败，点击重试').fontSize(uiText(14)).fontColor(bad(this.dark))
        .backgroundColor(Color.Transparent).onClick(() => { this.w.detail(); })
    } else if (str(this.w.currentOp(this.w.id()),'id') && !this.w.writing) {
      PendingPanel({ w: this.w, dark: this.dark, op: this.w.currentOp(this.w.id()) })
    } else if (this.w.requests.length) {
      // 可复用的请求卡按业务编号隔离，重排后按最新下标显示。高度受可见窗口
      // 约束，多个审批排队时只滚动卡片区，不会把输入区推到键盘后面。
      Scroll() {
        Column({ space: 8 }) {
          ForEach(this.w.requests, (request: Data, i: number) => {
            this.requestCard(this.w.requests[i], this.isApproval(this.w.requests[i]))
          }, (request: Data, i: number) => i.toString() + ':' + str(request,'id') + ':' + str(request,'method'))
        }.width('100%')
      }.width('100%').constraintSize({ maxHeight: Math.max(46, this.availableHeight * 0.35) })
        .edgeEffect(EdgeEffect.Spring, { alwaysEnabled: false })
    } else if (str(this.w.question(),'id')) {
      this.requestCard(this.w.question(), false)
    }
    if (str(this.w.selected, 'activeTurnId') && !str(this.w.currentOp(this.w.id()), 'id') &&
      (!this.w.requests.length || capable(this.w.selected,'interrupt') ||
        obj(this.w.requests[0], 'params')['isBlocking'] === false)) {
      ExecutionStatus({ w: this.w, dark: this.dark, compact: this.compact(), onStop: () => this.stopTask() })
    }
    if (this.w.progress) {
      Row() {
        Text(this.w.progress).fontSize(uiText(13)).fontColor(muted(this.dark)).maxLines(1).layoutWeight(1)
        Button('取消').fontSize(uiText(14)).fontColor(bad(this.dark)).backgroundColor(Color.Transparent).onClick(() => this.w.files?.cancel())
      }.height(36)
    }
  }

  @Builder
  composer() {
    Column({ space: this.compact() ? 3 : 4 }) {
      this.contextual()
      if (this.w.detailReady && !capable(this.w.selected, 'send')) {
        Text(str(this.w.selected, 'controlReason') || '此会话仅可查看').fontColor(muted(this.dark)).fontSize(uiText(14)).padding(14)
      } else {
        Column() {
          if (this.w.attachments.length) {
            Scroll() {
              Row({ space: 8 }) {
                ForEach(this.w.attachments, (file: Data) => {
                  Row({ space: 6 }) {
                    Glyph({ icon: flag(file,'image') ? $r('app.media.ic_photo') : $r('app.media.ic_file'),
                      colorValue: accent(this.dark), side: 16 })
                    Text(str(file,'name')).fontSize(uiText(13)).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
                      .fontColor(ink(this.dark)).constraintSize({ maxWidth: 126 })
                    Button({ type: ButtonType.Circle }) {
                      Glyph({ icon: $r('app.media.ic_close'), side: 15, colorValue: muted(this.dark) })
                    }.width(28).height(28).backgroundColor(Color.Transparent).accessibilityText('移除附件')
                    .onClick(() => { this.w.removeFile(file); })
                  }.backgroundColor(tint(this.dark)).padding({ left: 10, right: 3, top: 3, bottom: 3 }).borderRadius(10)
                }, (file: Data) => str(file,'id'))
              }.padding({ top: 8, left: 10, right: 10 })
            }.width('100%').align(Alignment.Start).scrollable(ScrollDirection.Horizontal).scrollBar(BarState.Off)
              .edgeEffect(EdgeEffect.Spring, { alwaysEnabled: false })
          }
          if (!this.composing && this.w.suggestionText()) {
            Column() { this.hint() }.width('100%').padding({ top: 6, left: 6, right: 6 })
          }
          // 普通 TextArea 使用单参数 maxLines 会直接截断后续行。保留完整文本布局，
          // 让手动换行、自动折行和整段填入都能滚动，不在 onChange 中强移用户光标。
          TextArea({ text: this.w.draft, placeholder: this.inputHint(), controller: this.input })
            .id('conversation-composer').maxLength(50000)
            .fontSize(uiText(16)).lineHeight(uiText(16) * 1.5).letterSpacing(0.25)
            .placeholderFont({ size: uiText(16) }).fontColor(ink(this.dark))
            .placeholderColor(muted(this.dark)).backgroundColor(Color.Transparent)
            .padding({ left: 18, right: 18, top: 14, bottom: 8 })
            .constraintSize({ minHeight: 44, maxHeight: this.composerHeightLimit() })
            .enabled(this.w.detailReady && !this.w.writing && !this.w.picking && !str(this.w.currentOp(this.w.id()),'id'))
            .onFocus(() => { this.editorFocused = true; })
            .onBlur(() => { this.editorFocused = false; })
            .onChange((value: string, preview?: PreviewText) => {
              this.composing = !!preview?.value;
              this.w.changeText(value);
            })
          Row() {
            Button({ type: ButtonType.Circle }) {
              if (this.w.picking) {
                LoadingProgress().width(19).height(19).color(accent(this.dark))
              } else {
                Glyph({ icon: $r('app.media.ic_plus'), colorValue: muted(this.dark), side: 20 })
              }
            }.width(48).height(48).backgroundColor(Color.Transparent).accessibilityText('添加附件')
              .enabled(this.w.canCompose() && this.w.attachments.length < 8)
              .onClick(() => { this.input.stopEditing(); this.pickingSource = true; })
              .bindSheet(this.pickingSource, this.sources(), { height: 202, preferType: SheetType.BOTTOM,
                showClose: false, backgroundColor: paper(this.dark), onWillDisappear: () => { this.pickingSource = false; } })
            Row({ space: 2 }) {
              if (str(obj(this.w.selected, 'settings'), 'mode') === 'plan') {
                Text('Plan').fontWeight(FontWeight.Bold).fontSize(uiText(13)).fontColor(accent(this.dark))
              }
              Text(this.caption()).fontSize(uiText(13)).fontWeight(FontWeight.Medium).letterSpacing(0.1)
                .fontColor(ink(this.dark)).maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis }).flexShrink(1)
              Glyph({ icon: $r('app.media.ic_down'), side: 14, colorValue: muted(this.dark) })
            }.layoutWeight(1).height(48).padding({ left: 4, right: 4 })
              .accessibilityGroup(true).accessibilityText('会话设置，' + this.caption())
              .onClick(() => { this.input.stopEditing(); this.w.page = 'settings'; })
            // 视觉圆形为 40 vp，透明原生按钮提供 48 vp 点击区和禁用语义。
            // 背景单独着色，避免禁用状态再叠加一次系统透明度导致发送键近乎消失。
            Stack() {
              Circle().width(40).height(40).fill(action(this.dark))
                .opacity(this.ready() || this.w.writing ? 1 : 0.72)
              if (this.w.writing) {
                LoadingProgress().width(21).height(21).color(Color.White)
              } else {
                Glyph({ icon: $r('app.media.ic_up'), side: 20, colorValue: '#FFFFFF' })
              }
              Button({ type: ButtonType.Circle }).width(48).height(48).backgroundColor(Color.Transparent)
                .accessibilityText(str(this.w.selected,'activeTurnId') ? '追加指令' : '发送消息')
                .enabled(this.ready())
                .onClick(() => { this.away = false; this.readingPosition.latest(); this.w.send(); })
            }.width(48).height(48)
          }.width('100%').padding({ left: 6, right: 6, bottom: 4 })
        }.width('100%').border({ width: 1, radius: 21, color: line(this.dark) }).backgroundColor(paper(this.dark))
          .shadow({ radius: 12, color: '#0D33216E', offsetY: 3 })
      }
    // 原生窗口已避开底部手势区。键盘弹起后只保留少量间隔，不重复预留系统安全区。
    }.width('100%').constraintSize({ maxWidth: 720 }).padding({ left: 15, right: 15, bottom: this.compact() ? 6 : 0, top: 4 })
  }

  private ready(): boolean {
    return this.w.canCompose() && (!!this.w.draft.trim() || this.w.attachments.length > 0);
  }

  build() {
    Column() {
      this.header()
      this.content()
      this.composer()
    }.width('100%').height('100%').backgroundColor(paper(this.dark))
      .onSizeChange((_before: SizeOptions, now: SizeOptions) => {
        // 键盘已由窗口统一避让，依据剩余空间缩减输入行数，不再重复扣除键盘高度。
        if (Number(now.height) > 0) this.availableHeight = Number(now.height);
      })
  }
}
