import { accent, bad, Bar, Glyph, ink, muted, paper, Primary, tint } from './Palette';
import { uiText } from './Typography';
import { pageFade } from './Motion';

// 首次告知、登录页和设置页共用同一份随包政策。这里只展示已读入的本地文本，
// 不创建工作台、发起网络请求或写入同意记录。阅读、返回与明确同意是独立操作。
@Component
export struct PrivacyPanel {
  @Prop dark: boolean = false;
  @Prop firstUse: boolean = true;
  @Prop fullText: boolean = false;
  @Prop policy: string = '';
  @Prop busy: boolean = false;
  @Prop error: string = '';
  onOpen: () => void = () => {};
  onBack: () => void = () => {};
  onAccept: () => void = () => {};
  onDecline: () => void = () => {};
  onWithdraw: () => void = () => {};

  private paragraphs(): string[] {
    // 只按空行拆段。段内的换行、列表和联系方式按原文保留，方便逐段选择复制。
    return this.policy.trim().replace(new RegExp('\\r\\n?', 'g'), '\n')
      .split(new RegExp('\\n[ \\t]*\\n+')).filter((part: string) => part.trim().length > 0);
  }

  private heading(part: string): boolean {
    return part.length <= 32 && !new RegExp('[\\n。！？：，；@]').test(part);
  }

  @Builder
  private errorMessage() {
    if (this.error || (!this.busy && !this.policy.trim())) {
      Text(this.error || '未能读取隐私政策，请重新打开应用。')
        .fontSize(uiText(14)).lineHeight(uiText(14) * 1.5).letterSpacing(0.25)
        .fontColor(bad(this.dark)).margin({ top: 12 })
    }
  }

  @Builder
  private reader() {
    Bar({ dark: this.dark, caption: '隐私政策', onBack: this.onBack }).enabled(!this.busy)
    Scroll() {
      Column() {
        ForEach(this.paragraphs(), (part: string) => {
          if (this.heading(part)) {
            Text(part).fontSize(uiText(18)).lineHeight(uiText(18) * 1.45).fontWeight(600)
              .fontColor(ink(this.dark)).margin({ top: 12, bottom: 10 }).copyOption(CopyOptions.LocalDevice)
          } else {
            Text(part).fontSize(uiText(16)).lineHeight(uiText(16) * 1.65).letterSpacing(0.25)
              .fontColor(ink(this.dark)).wordBreak(WordBreak.BREAK_WORD)
              .margin({ bottom: 12 }).copyOption(CopyOptions.LocalDevice)
          }
        }, (part: string, index: number) => index.toString() + '/' + part)
        this.errorMessage()
        if (!this.firstUse) {
          // 撤回按钮只发出意图，由上层确认后执行，误触不会直接断开会话。
          Button('撤回对隐私政策的同意', { type: ButtonType.Normal }).borderRadius(14)
            .fontSize(uiText(15)).fontColor(bad(this.dark)).backgroundColor(Color.Transparent)
            .width('100%').constraintSize({ minHeight: 48 }).margin({ top: 10 })
            .enabled(!this.busy).onClick(this.onWithdraw)
        }
      }.width('100%').constraintSize({ maxWidth: 700 }).alignItems(HorizontalAlign.Start)
        .padding({ left: 22, right: 22, top: 10, bottom: 28 })
    }.width('100%').layoutWeight(1).align(Alignment.Top).scrollBar(BarState.Auto)
      .edgeEffect(EdgeEffect.Spring, { alwaysEnabled: true })
  }

  @Builder
  private point(title: string, detail: string) {
    Column({ space: 4 }) {
      Text(title).fontSize(uiText(16)).lineHeight(uiText(16) * 1.4).fontWeight(600).fontColor(ink(this.dark))
      Text(detail).fontSize(uiText(15)).lineHeight(uiText(15) * 1.55).letterSpacing(0.25).fontColor(muted(this.dark))
    }.width('100%').alignItems(HorizontalAlign.Start).margin({ top: 18 }).accessibilityGroup(true)
  }

  @Builder
  private welcome() {
    // 折叠屏展开后整页可能不足一屏，也要让拖动得到原生回弹反馈。
    // 手势结束后由 ArkUI 复位，不改初始居中布局和按钮的命中区域。
    Scroll() {
      Column() {
        Image(this.dark ? $r('app.media.shield_dark') : $r('app.media.shield'))
          .width(112).height(60).interpolation(ImageInterpolation.None).accessibilityLevel('no')
        Text('使用前的隐私说明').fontSize(uiText(24)).lineHeight(uiText(24) * 1.35)
          .fontWeight(FontWeight.Bold).fontColor(ink(this.dark)).margin({ top: 14 })
        Text('在你同意前，Codex Remote 不会连接电脑。').textAlign(TextAlign.Center)
          .fontSize(uiText(14)).lineHeight(uiText(14) * 1.5).fontColor(muted(this.dark)).margin({ top: 6 })
        this.point('连接你的电脑', '应用向你指定的电脑发送口令以验证身份。连接成功后，本机会保存主机地址和口令，供下次自动连接。')
        this.point('查看和继续会话', '消息、附件和审批决定会发送到指定电脑。开发者不提供会话中转服务。桌面软件可能将内容发送给你配置的模型或工具服务，处理地点可能在境外。')
        this.point('由你选择的功能', '扫码、选择照片和文件均为可选操作。你可以手动输入主机地址和口令，也可以只发送文字。')
        Row({ space: 10 }) {
          Glyph({ icon: $r('app.media.ic_file'), side: 19, colorValue: accent(this.dark) })
          Text('阅读《隐私政策》').layoutWeight(1).fontSize(uiText(15)).fontWeight(600)
            .lineHeight(uiText(15) * 1.4).fontColor(accent(this.dark))
          Glyph({ icon: $r('app.media.ic_chevron'), side: 17, colorValue: accent(this.dark) })
        }.width('100%').constraintSize({ minHeight: 48 }).padding({ left: 14, right: 14, top: 10, bottom: 10 })
          .backgroundColor(tint(this.dark)).borderRadius(14).margin({ top: 20 }).accessibilityGroup(true)
          .enabled(!this.busy && !!this.policy.trim()).onClick(this.onOpen)
        this.errorMessage()
        // 正文不可用时不能同意，仍允许退出。按钮随正文滚动，横屏和大字号时不会压住说明。
        Row({ space: 12 }) {
          Column() {
            Primary({ caption: '不同意并退出', dark: this.dark, ghost: true, ready: !this.busy,
              onTap: this.onDecline })
          }.layoutWeight(1)
          Column() {
            Primary({ caption: '同意并继续', dark: this.dark, ready: !this.busy && !!this.policy.trim(),
              onTap: this.onAccept })
          }.layoutWeight(1)
        }.width('100%').margin({ top: 20 })
      }.width('100%').constraintSize({ maxWidth: 496 }).padding({ left: 24, right: 24, top: 24, bottom: 28 })
    }.width('100%').height('100%').align(Alignment.Center).scrollBar(BarState.Auto)
      .edgeEffect(EdgeEffect.Spring, { alwaysEnabled: true })
  }

  build() {
    Column() {
      // 首次告知和全文属于同一个面板，转场要放在真正发生切换的子页面。
      if (this.fullText) {
        Column() { this.reader() }.width('100%').height('100%').transition(pageFade())
      } else {
        Column() { this.welcome() }.width('100%').height('100%').transition(pageFade())
      }
    }.width('100%').height('100%').backgroundColor(paper(this.dark))
  }
}
