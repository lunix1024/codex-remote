import { num, obj, str } from '../network/Remote';
import { uiText } from './Typography';
import { Workbench } from '../services/Workbench';
import { accent, action, bad, fill, Glyph, ink, line, MenuItemRow, TabHeading, muted, paper, tint } from './Palette';
import { Quota, quotaPercent, QuotaRefresh, QuotaValue } from './Quota';

// 设置首页只展示当前主机的周额度摘要。展开明细时沿用工作台里的快照和刷新逻辑，
// 避免账户变化、连接失效或刷新失败后，首页和面板分别展示两份不同的数据。
@Component
export struct SettingsTab {
  @ObjectLink w: Workbench;
  @Prop dark: boolean = false;
  onArchive: () => void = () => {};
  @State private showingInfo: boolean = false;
  @State private choosingTheme: boolean = false;
  @State private query: string = '';
  private readonly modes: string[] = ['system', 'light', 'dark'];

  private remaining(): number {
    // 同一账户刷新时工作台保留旧快照。失败状态单独标注，不让数字、圆环和进度条
    // 先退回空白或 0 再重新出现，也不从其他额度或积分推算周余额。
    return quotaPercent(obj(this.w.quota, 'weekly'));
  }

  private resetLabel(): string {
    const seconds = num(obj(this.w.quota, 'weekly'), 'resetsAt');
    if (!Number.isInteger(seconds) || seconds <= 0 || seconds > 8640000000000) return '';
    // 到点后仍以主机的新快照为准，不根据设备时钟猜测已恢复满额。
    if (seconds * 1000 <= Date.now()) return '已到重置时间，等待主机更新';
    const date = new Date(seconds * 1000);
    return '下次重置 ' + date.getFullYear() + '-' + (date.getMonth() + 1).toString().padStart(2, '0') + '-' +
      date.getDate().toString().padStart(2, '0') + ' ' + date.getHours().toString().padStart(2, '0') +
      ':' + date.getMinutes().toString().padStart(2, '0');
  }

  private quotaColor(): string {
    if (this.remaining() <= 10) return bad(this.dark);
    if (this.remaining() <= 20) return this.dark ? '#FFC078' : '#986000';
    return accent(this.dark);
  }

  private themeLabel(mode: string): string {
    return mode === 'dark' ? '深色' : mode === 'light' ? '浅色' : '跟随系统';
  }

  private matchingModes(): string[] {
    const keyword = this.query.trim().toLowerCase();
    return this.modes.filter((mode: string) => mode.includes(keyword) || this.themeLabel(mode).includes(keyword));
  }

  private closePicker(): void {
    this.getUIContext().getFocusController().clearFocus();
    this.choosingTheme = false;
  }

  @Builder
  private heading(text: string) {
    Text(text).fontSize(uiText(14)).lineHeight(uiText(14) * 1.4).letterSpacing(0.25).fontWeight(FontWeight.Medium).fontColor(muted(this.dark))
      .margin({ top: 24, bottom: 10 })
  }

  @Builder
  private quotaRing() {
    Stack() {
      if (this.remaining() >= 0) {
        Progress({ value: this.remaining(), total: 100, type: ProgressType.Ring })
          .width(32).height(32).style({ strokeWidth: 3, enableSmoothEffect: true }).color(this.quotaColor())
          .backgroundColor(line(this.dark))
        QuotaValue({ value: this.remaining(), colorValue: ink(this.dark), ring: true })
      } else {
        Circle().width(29).height(29).fill(Color.Transparent).stroke(line(this.dark)).strokeWidth(3)
        Text('—').fontSize(uiText(13)).maxFontScale(1).fontWeight(600).fontColor(ink(this.dark))
      }
    }.width(48).height(48)
  }

  @Builder
  private account() {
    Column() {
      Row() {
        Text(str(this.w.quota, 'planType') ? 'Codex · ' + str(this.w.quota, 'planType') : 'Codex 信息')
          .fontSize(uiText(17)).lineHeight(uiText(17) * 1.4).letterSpacing(0.25).fontWeight(FontWeight.Bold)
          .fontColor(ink(this.dark)).layoutWeight(1).wordBreak(WordBreak.BREAK_ALL)
        this.quotaRing()
      }.width('100%')
      if (this.remaining() >= 0) {
        Progress({ value: this.remaining(), total: 100, type: ProgressType.Linear })
          .style({ strokeWidth: 7, enableSmoothEffect: true }).height(7).width('100%').borderRadius(8)
          .color(this.quotaColor()).backgroundColor(paper(this.dark)).margin({ top: 8 })
        QuotaValue({ value: this.remaining(), prefix: '本周剩余额度 ', colorValue: ink(this.dark) }).margin({ top: 12 })
      } else {
        Text(this.w.quotaError || (this.w.quotaBusy ? '正在读取周额度…' : '周剩余额度暂不可用'))
          .fontColor(ink(this.dark)).fontSize(uiText(14)).lineHeight(uiText(14) * 1.4).letterSpacing(0.25)
          .fontWeight(600).margin({ top: 12 })
      }
      if (this.remaining() >= 0 && this.resetLabel()) {
        Text(this.resetLabel()).fontSize(uiText(13)).lineHeight(uiText(13) * 1.4).letterSpacing(0.25).fontColor(muted(this.dark))
      }
    }.width('100%').alignItems(HorizontalAlign.Start).padding(18).borderRadius(18)
      .backgroundColor(tint(this.dark)).accessibilityGroup(true)
      .accessibilityText('Codex 信息，' + (this.remaining() >= 0 ? '本周剩余额度 ' + this.remaining() + '%' : '周额度暂不可用') +
        (this.w.quotaStale ? '，暂未更新，点刷新重试' : ''))
      // 进入明细只展开当前快照。读取动作只在用户明确点刷新时触发。
      .onClick(() => { this.showingInfo = true; })
      .bindSheet(this.showingInfo, this.infoPanel(), {
        // 系统返回、遮罩或下滑都可以独立关闭面板，同步重置开关以便再次打开。
        onWillDisappear: () => { this.showingInfo = false; },
        // 常规两档额度先显示半屏。多账户窗口或展开重置卡后，可上拉放大并滚动明细。
        height: 414, detents: [414, '88%'], preferType: SheetType.BOTTOM,
        backgroundColor: paper(this.dark), showClose: false
      })
  }

  @Builder
  private infoPanel() {
    Column() {
      Text('Codex 信息').fontSize(uiText(22)).lineHeight(uiText(22) * 1.3).fontWeight(600).fontColor(ink(this.dark))
        .margin({ top: 8, bottom: 14 })
      Scroll() {
        Quota({ w: this.w, dark: this.dark })
      }.width('100%').layoutWeight(1).align(Alignment.Top).scrollBar(BarState.Auto)
        .edgeEffect(EdgeEffect.Spring, { alwaysEnabled: true })
      Row({ space: 12 }) {
        Button('关闭', { type: ButtonType.Normal }).height(44).borderRadius(14)
          .fontSize(uiText(14)).fontColor(accent(this.dark)).backgroundColor(Color.Transparent)
          .onClick(() => { this.showingInfo = false; })
        QuotaRefresh({ w: this.w, dark: this.dark })
      }.width('100%').justifyContent(FlexAlign.End).padding({ top: 12, bottom: 26 })
    }.width('100%').height('100%').padding({ left: 22, right: 22 }).alignItems(HorizontalAlign.Start)
  }

  @Builder
  private themeOption(mode: string) {
    Row({ space: 12 }) {
      Text(this.themeLabel(mode)).fontSize(uiText(16)).lineHeight(uiText(16) * 1.5).letterSpacing(0.5).fontColor(ink(this.dark)).layoutWeight(1)
        .fontWeight(this.w.theme === mode ? 600 : FontWeight.Regular)
      if (this.w.theme === mode) {
        Stack() {
          Text('✓').fontSize(uiText(14)).fontWeight(FontWeight.Bold).fontColor(Color.White).maxFontScale(1)
        }.width(21).height(21).borderRadius(11).backgroundColor(action(this.dark))
      } else {
        Circle().width(19).height(19).stroke(muted(this.dark)).strokeWidth(1.5).fill(Color.Transparent)
      }
    }.width('100%').constraintSize({ minHeight: 56 }).padding({ left: 16, right: 16, top: 14, bottom: 14 })
      .backgroundColor(this.w.theme === mode ? tint(this.dark) : fill(this.dark))
      .border({ radius: 16, width: 1, color: this.w.theme === mode ?
        (this.dark ? '#8774EA' : '#B7A9FF') : line(this.dark) })
      .accessibilityGroup(true).accessibilitySelected(this.w.theme === mode)
      .onClick(() => {
        this.closePicker();
        if (this.w.theme !== mode) this.w.setTheme(mode);
      })
  }

  @Builder
  private themePanel() {
    Column() {
      Row({ space: 4 }) {
        Button({ type: ButtonType.Circle }) {
          Glyph({ icon: $r('app.media.ic_back'), side: 19, colorValue: muted(this.dark) })
        }.width(48).height(48).backgroundColor(Color.Transparent).accessibilityText('返回')
          .onClick(() => this.closePicker())
        Text('选择外观').fontColor(ink(this.dark)).fontSize(uiText(22)).lineHeight(uiText(22) * 1.3).fontWeight(600)
      }.width('100%').padding({ left: 8, bottom: 8 })
      Scroll() {
        Column({ space: 8 }) {
          Row({ space: 6 }) {
            Glyph({ icon: $r('app.media.ic_search'), side: 19, colorValue: muted(this.dark) })
            TextInput({ text: this.query, placeholder: '搜索外观' }).fontSize(uiText(16)).placeholderFont({ size: uiText(16) })
              .layoutWeight(1).height(48).letterSpacing(0.5)
              .fontColor(ink(this.dark)).placeholderColor(muted(this.dark)).backgroundColor(Color.Transparent)
              .padding({ left: 4, right: 0 }).cancelButton({ style: CancelButtonStyle.INPUT })
              .onChange((value: string) => { this.query = value; })
          }.width('100%').padding({ left: 15, right: 12 }).borderRadius(14)
            .backgroundColor(fill(this.dark)).margin({ bottom: 8 })
          if (!this.matchingModes().length) {
            Text('没有匹配的选项，试试其他关键词。').fontSize(uiText(14)).lineHeight(uiText(14) * 1.4).letterSpacing(0.25).fontColor(muted(this.dark)).padding(20)
          }
          ForEach(this.matchingModes(), (mode: string) => {
            this.themeOption(mode)
          }, (mode: string) => mode)
        }.width('100%').padding({ left: 16, right: 16, bottom: 24 })
      }.width('100%').layoutWeight(1).align(Alignment.Top).scrollBar(BarState.Auto)
        .edgeEffect(EdgeEffect.Spring, { alwaysEnabled: true })
    }.width('100%').height('100%')
  }

  build() {
    Scroll() {
      Column() {
        TabHeading({ title: '设置', dark: this.dark })
        // 刷新与打开详情分为两个独立的点击区域，按钮不嵌套在卡片里。
        Row() {
          Text('当前账户').fontSize(uiText(14)).lineHeight(uiText(14) * 1.4).letterSpacing(0.25).fontWeight(FontWeight.Medium).fontColor(muted(this.dark)).layoutWeight(1)
          // 失败时在现有标题行提醒，保留卡片高度，避免下方偏好入口移动。
          if (this.w.quotaStale) {
            Text('暂未更新').fontSize(uiText(13)).lineHeight(uiText(13) * 1.4).letterSpacing(0.25).fontColor(bad(this.dark)).margin({ right: 10 })
          }
          QuotaRefresh({ w: this.w, dark: this.dark })
        // 刷新按钮保留独立点击区。调整上下间距使「当前账户」与项目页
        // 的分组标签对齐，读取期间按钮占位和下方卡片起点保持稳定。
        }.width('100%').margin({ top: 10, bottom: 4 })
        this.account()
        this.heading('偏好')
        // 原生半屏面板会同步手势、遮罩和系统返回的关闭状态。重新打开时清空搜索，
        // 只有点中了选项才写入偏好，返回或下滑关闭不改变当前主题。
        MenuItemRow({ caption: '外观', sub: this.themeLabel(this.w.theme), icon: $r('app.media.ic_moon'),
          dark: this.dark, neutral: true, onTap: () => { this.query = ''; this.choosingTheme = true; } })
          .bindSheet(this.choosingTheme, this.themePanel(), {
            onWillDisappear: () => { this.choosingTheme = false; },
            height: 392, preferType: SheetType.BOTTOM, backgroundColor: paper(this.dark), showClose: false,
            keyboardAvoidMode: SheetKeyboardAvoidMode.TRANSLATE_AND_RESIZE
          })
        MenuItemRow({ caption: '归档会话', icon: $r('app.media.ic_archive'),
          dark: this.dark, neutral: true, onTap: this.onArchive })
        MenuItemRow({ caption: '隐私政策', icon: $r('app.media.ic_file'),
          dark: this.dark, neutral: true, onTap: () => { this.w.privacyOpen = true; } })
      }.width('100%').alignItems(HorizontalAlign.Start).padding({ left: 22, top: 18, right: 22, bottom: 20 })
    }.width('100%').height('100%').align(Alignment.Top).scrollBar(BarState.Auto)
      .edgeEffect(EdgeEffect.Spring, { alwaysEnabled: true })
  }
}
