import { EffortSlider } from './EffortSlider';
import { Row as Data, obj, str, flag } from '../network/Protocol';
import { Workbench } from '../services/Workbench';
import { capable, patch, settingsOf } from '../services/Timeline';
import { changedSettings, changeModel, displayModel, effortOptions, modelChoices, previousSessionPage,
  fastSelected, reviewerLabel, sessionModel } from '../services/SessionOptions';
import { accent, action, fill, Glyph, ink, line, muted, paper, tint } from './Palette';
import { PendingPanel } from './Panel';
import { uiText } from './Typography';
import { pageFade } from './Motion';

// 对话内和新建页共用一个底部表单。选择器只是表单的下一层，不直接写主机。
// 只有保存时才分流：已有会话提交给主机，新建会话只回填本地草稿。
@Component
export struct PreferenceSheet {
  @ObjectLink w: Workbench;
  @Prop dark: boolean = false;
  @Prop creating: boolean = false;
  @Prop initial: Data = {};
  onSaved: (value: Data) => void = () => {};
  @State private draft: Data = {};
  @State private query: string = '';
  @State private fieldsHeight: number = 0;
  private original: Data = {};
  private host: string = '';
  private thread: string = '';

  aboutToAppear(): void {
    this.host = this.w.address();
    this.thread = this.w.id();
    this.original = settingsOf(this.creating ? this.initial : obj(this.w.selected, 'settings'), this.creating);
    this.draft = settingsOf(this.original, this.creating);
  }

  private picking(): boolean {
    return this.w.page === 'models' || this.w.page === 'new-models';
  }

  private back(): void {
    if (!this.w.writing) this.w.page = previousSessionPage(this.w.page);
  }

  private canSave(): boolean {
    if (this.w.writing || this.w.address() !== this.host || this.thread !== this.w.id()) return false;
    return this.creating || (this.w.canWrite() && capable(this.w.selected, 'send') && Object.keys(this.draft).length > 0);
  }

  private save(): void {
    if (!this.canSave() || this.picking()) return;
    if (this.creating) {
      this.onSaved(settingsOf(this.draft, true));
      this.back();
      return;
    }
    // 编辑中主机可能开始了新一轮。此时保留主机模式，仍允许为下一轮设置模型与审核方式。
    const value = changedSettings(this.original, this.draft, this.modeLocked());
    if (!Object.keys(value).length) {
      // 直接打开又保存时不向主机发送空请求。若刚进入执行状态则提示用户模式未切换。
      if (str(this.original, 'mode') !== str(this.draft, 'mode')) this.w.show(this.modeNote());
      this.back();
      return;
    }
    this.w.command('settings', { 'settings': value });
  }

  private modeLocked(): boolean {
    return !!str(this.w.selected, 'activeTurnId') || !str(obj(this.w.selected, 'settings'), 'mode');
  }

  private modeNote(): string {
    if (!str(obj(this.w.selected, 'settings'), 'mode')) return '当前主机暂不支持切换模式。';
    if (str(this.w.selected, 'activeTurnId')) return '本轮结束后可切换模式，其他设置从下一轮生效。';
    return 'Plan 模式先制定计划，确认后再执行。';
  }

  private sheetHeight(): number {
    if (this.picking()) return 628;
    // 表单实际高度由主机提供的强度档位、系统字体和可用宽度决定。不能根据
    // 模拟器的一行高度截断真机上的第二行。把手 21、标题 54、操作区 75 vp，
    // 再给底部留 6 vp 余量。外层 95% 限高保证键盘弹出或横屏时仍能滚动。
    const pending = !this.creating && !this.w.writing && !!str(this.w.currentOp(this.w.id()), 'id');
    return Math.max(this.creating ? 520 : 618, this.fieldsHeight + 21 + 54 + 75 + 6) + (pending ? 48 : 0);
  }

  private model(): Data {
    return sessionModel(this.w.options, this.draft);
  }

  private fast(): boolean {
    return fastSelected(this.draft, this.model(), this.creating);
  }

  // 对下架模型保留关闭入口。清除后必须重新选中支持加速的模型才可开启。
  private canToggleFast(): boolean {
    return this.fast() || flag(this.model(), 'supportsFast');
  }

  private chooseModel(item: Data): void {
    // 重新点当前项等同于返回，避免把已有强度重置为模型默认值。
    if (str(item, 'id') !== str(this.draft, 'model')) this.draft = changeModel(this.draft, item, this.creating);
    this.back();
  }

  @Builder
  private label(title: string) {
    Text(title).fontSize(uiText(14)).lineHeight(uiText(14) * 1.43).letterSpacing(0.25)
      .fontWeight(FontWeight.Medium).fontColor(ink(this.dark))
      .width('100%').margin({ bottom: 8 })
  }

  @Builder
  private mark(selected: boolean) {
    if (selected) {
      Stack() {
        Text('✓').fontSize(uiText(16)).fontWeight(FontWeight.Bold).fontColor(Color.White).maxFontScale(1)
      }.width(21).height(21).borderRadius(11).backgroundColor(action(this.dark))
    } else {
      Circle().width(19).height(19).fill(Color.Transparent).stroke(muted(this.dark)).strokeWidth(1.5)
    }
  }

  @Builder
  private option(title: string, note: string, selected: boolean, tap: () => void) {
    // 长模型名和审核说明均按可用宽度自然换行，避免缩放后只看到相同的名称前缀。
    // 组件只设置最小点按高度，额外行数计入外层实测高度，保存按钮保持在滚动区外。
    Row({ space: 12 }) {
      Column({ space: 4 }) {
        Text(title).fontSize(uiText(16)).lineHeight(uiText(16) * 1.5).letterSpacing(0.25)
          .fontWeight(selected ? 600 : 400).fontColor(ink(this.dark)).wordBreak(WordBreak.BREAK_ALL)
        if (note) {
          Text(note).fontSize(uiText(12)).lineHeight(uiText(12) * 1.33).letterSpacing(0.25)
            .fontColor(muted(this.dark)).wordBreak(WordBreak.BREAK_ALL)
        }
      }.layoutWeight(1).alignItems(HorizontalAlign.Start)
      this.mark(selected)
    }.width('100%').constraintSize({ minHeight: 56 })
    .padding({ left: 16, right: 16, top: 14, bottom: 14 })
    .backgroundColor(selected ? tint(this.dark) : fill(this.dark))
    .border({ width: 1, color: selected ? (this.dark ? '#8774EA' : '#B7A9FF') : line(this.dark), radius: 16 })
    .accessibilityGroup(true).accessibilityText((selected ? '已选择，' : '') + title + '，' + note)
    .onClick(tap)
  }

  @Builder
  private modeButton(text: string, value: string) {
    Button(text, { type: ButtonType.Normal }).layoutWeight(1).height(46).borderRadius(0).fontSize(uiText(14))
      .fontWeight(FontWeight.Medium)
      .fontColor(str(this.draft, 'mode', 'default') === value ? accent(this.dark) : ink(this.dark))
      .backgroundColor(str(this.draft, 'mode', 'default') === value ? tint(this.dark) : paper(this.dark))
      .onClick(() => { this.draft = patch(this.draft, { 'mode': value }); })
  }

  @Builder
  private approval(value: string, note: string) {
    this.option(reviewerLabel(value), note, str(this.draft, 'approvalsReviewer') === value, () => {
      this.draft = patch(this.draft, { 'approvalsReviewer': value });
    })
  }

  @Builder
  private fields() {
    Column() {
      if (!this.creating) {
        this.label('模式')
        Row() {
          this.modeButton('普通', 'default')
          Divider().vertical(true).height(46).strokeWidth(1).color(line(this.dark))
          this.modeButton('Plan', 'plan')
        }.width('100%').border({ width: 1, color: line(this.dark), radius: 24 })
        .clip(true).enabled(!this.modeLocked()).opacity(this.modeLocked() ? 0.58 : 1)
        Text(this.modeNote()).fontSize(uiText(12)).lineHeight(uiText(12) * 1.33).letterSpacing(0.25)
          .fontColor(muted(this.dark)).margin({ top: 8, bottom: 20 })
      }
      this.label('模型')
      Row({ space: 12 }) {
        Text(displayModel(this.w.options, str(this.draft, 'model'))).fontSize(uiText(16))
          .lineHeight(uiText(16) * 1.5).letterSpacing(0.25).fontColor(ink(this.dark))
          .layoutWeight(1).wordBreak(WordBreak.BREAK_ALL)
        Glyph({ icon: $r('app.media.ic_down'), colorValue: ink(this.dark), side: 17 })
      }.width('100%').constraintSize({ minHeight: 56 }).padding({ left: 16, right: 16, top: 14, bottom: 14 })
      .backgroundColor(fill(this.dark)).border({ width: 1, color: line(this.dark), radius: 16 })
      .accessibilityGroup(true).accessibilityText('选择模型，' + displayModel(this.w.options, str(this.draft, 'model')))
      .onClick(() => {
        this.query = '';
        this.w.page = this.creating ? 'new-models' : 'models';
      }).margin({ bottom: 20 })

      if (typeof this.model()['supportsFast'] === 'boolean' ||
        typeof this.draft['fastMode'] === 'boolean') {
        Row({ space: 12 }) {
          Column({ space: 4 }) {
            Text('Fast 模式').fontSize(uiText(16)).fontColor(ink(this.dark)).fontWeight(FontWeight.Medium)
            Text(this.canToggleFast() ? '加快响应，可能消耗更多额度。' : '当前模型不支持 Fast 模式。')
              .fontSize(uiText(12)).fontColor(muted(this.dark)).lineHeight(uiText(12) * 1.33)
          }.layoutWeight(1).alignItems(HorizontalAlign.Start)
          Toggle({ type: ToggleType.Switch, isOn: this.fast() })
            .selectedColor(action(this.dark)).enabled(this.canToggleFast()).accessibilityText('Fast 模式')
            .onChange((on: boolean) => { this.draft = patch(this.draft, { 'fastMode': on }); })
        }.width('100%').constraintSize({ minHeight: 48 }).margin({ bottom: 20 })
      }
      EffortSlider({ dark: this.dark, levels: effortOptions(this.model()),
        current: str(this.draft, 'effort') || str(this.model(), 'defaultEffort'),
        onSelect: (value: string) => { this.draft = patch(this.draft, { 'effort': value }); } })
      Column() {
        this.label('审核权限')
        this.approval('auto_review', '由自动审核判断，必要时仍会请你确认。')
        Blank().height(8)
        this.approval('user', '需要审批时，由你确认后继续。')
      }.width('100%').margin({ top: 20 })
    }.width('100%').alignItems(HorizontalAlign.Start).padding({ left: 24, right: 24, bottom: 6 })
    .onAreaChange((_before: Area, area: Area) => {
      // 只测量 Scroll 内部的内容，视口本身增高不会反过来改变内容高度。
      const height = Math.ceil(Number(area.height));
      if (height > 0 && height !== this.fieldsHeight) this.fieldsHeight = height;
    })
  }

  @Builder
  private editor() {
    Column() {
      Row() {
        Text('会话设置').fontColor(ink(this.dark)).fontSize(uiText(22)).fontWeight(600)
          .letterSpacing(0.25).lineHeight(uiText(22) * 1.27).layoutWeight(1)
        if (this.creating) {
          Button({ type: ButtonType.Circle }) {
            Glyph({ icon: $r('app.media.ic_close'), side: 19, colorValue: muted(this.dark) })
          }.height(44).width(44).backgroundColor(Color.Transparent).accessibilityText('关闭').onClick(() => this.back())
        }
      }.width('100%').height(46).padding({ left: 24, right: 12 }).margin({ bottom: 8 })
      Scroll() {
        this.fields()
      }.layoutWeight(1).width('100%').align(Alignment.Top).scrollBar(BarState.Off).enabled(!this.w.writing)
        .edgeEffect(EdgeEffect.Spring, { alwaysEnabled: true })
      if (!this.creating && str(this.w.currentOp(this.w.id()), 'id') && !this.w.writing) {
        PendingPanel({ w: this.w, dark: this.dark, op: this.w.currentOp(this.w.id()) })
      }
      Row({ space: 12 }) {
        if (!this.creating) {
          Button('取消').fontColor(accent(this.dark)).fontSize(uiText(14)).fontWeight(FontWeight.Medium).height(48)
            .backgroundColor(Color.Transparent).enabled(!this.w.writing).onClick(() => this.back())
        }
        Button(this.w.writing ? '保存中…' : '保存设置', { type: ButtonType.Normal })
          .fontColor(Color.White).fontSize(uiText(14)).fontWeight(FontWeight.Medium).height(50).borderRadius(15)
          .width(this.creating ? '100%' : 126).backgroundColor(action(this.dark)).enabled(this.canSave())
          .opacity(this.canSave() ? 1 : 0.52).onClick(() => this.save())
      }.width('100%').justifyContent(FlexAlign.End).padding({ left: 24, right: 24, top: 9, bottom: 16 })
    }.width('100%').layoutWeight(1).transition(pageFade())
  }

  @Builder
  private picker() {
    Column() {
      Row({ space: 4 }) {
        Button({ type: ButtonType.Circle }) {
          Glyph({ icon: $r('app.media.ic_back'), side: 21, colorValue: ink(this.dark) })
        }.height(48).width(48).backgroundColor(Color.Transparent).accessibilityText('返回设置').onClick(() => this.back())
        Text('选择模型').fontSize(uiText(22)).fontWeight(600).fontColor(ink(this.dark))
          .letterSpacing(0.25).lineHeight(uiText(22) * 1.27).layoutWeight(1)
          .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
      }.width('100%').padding({ left: 8, right: 16, bottom: 8 })
      List({ space: 8 }) {
        ListItem() {
          Row({ space: 6 }) {
            Glyph({ icon: $r('app.media.ic_search'), colorValue: muted(this.dark), side: 19 })
            TextInput({ text: this.query, placeholder: '搜索模型' }).height(48).layoutWeight(1)
              .fontSize(uiText(16)).letterSpacing(0.25).backgroundColor(Color.Transparent).fontColor(ink(this.dark))
              .placeholderColor(muted(this.dark)).placeholderFont({ size: uiText(16) }).padding({ left: 4, right: 0 })
              .cancelButton({ style: CancelButtonStyle.INPUT }).onChange((value: string) => { this.query = value; })
          }.width('100%').padding({ left: 15, right: 12 }).borderRadius(14).backgroundColor(fill(this.dark))
            .margin({ bottom: 8 })
        }
        if (!modelChoices(this.w.options, str(this.draft, 'model'), this.query).length) {
          ListItem() {
            Text('没有匹配的模型，试试其他关键词。').width('100%').textAlign(TextAlign.Center)
              .fontSize(uiText(14)).lineHeight(uiText(14) * 1.43).letterSpacing(0.25)
              .fontColor(muted(this.dark)).padding(20)
          }
        }
        ForEach(modelChoices(this.w.options, str(this.draft, 'model'), this.query), (item: Data) => {
          ListItem() {
            this.option(str(item, 'name') || str(item, 'id'), str(item, 'hint'),
              str(this.draft, 'model') === str(item, 'id'), () => this.chooseModel(item))
          }
        }, (item: Data) => JSON.stringify(item))
      }.layoutWeight(1).width('100%').scrollBar(BarState.Auto).padding({ left: 16, right: 16, bottom: 24 })
        .edgeEffect(EdgeEffect.Spring, { alwaysEnabled: true })
    }.width('100%').layoutWeight(1).transition(pageFade())
  }

  build() {
    Stack({ alignContent: Alignment.Bottom }) {
      Row().width('100%').height('100%').backgroundColor('#66000000')
        .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP]).onClick(() => this.back())
      Column() {
        Row().width(34).height(4).borderRadius(2).backgroundColor(muted(this.dark)).margin({ top: 12, bottom: 5 })
        if (this.picking()) { this.picker() } else { this.editor() }
      }.width('100%').height('95%').constraintSize({ maxWidth: 520,
        maxHeight: this.sheetHeight() })
      .backgroundColor(paper(this.dark)).borderRadius({ topLeft: 26, topRight: 26 }).clip(true)
      // 面板空白处消耗点击，内部按钮仍可独立命中，只有外侧遮罩负责取消。
      .onClick(() => {})
    }.width('100%').height('100%')
  }
}
