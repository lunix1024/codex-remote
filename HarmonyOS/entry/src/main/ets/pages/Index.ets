import { common } from '@kit.AbilityKit';
import { window } from '@kit.ArkUI';
import { Row as Data, str, flag, obj } from '../network/Remote';
import { uiText } from '../components/Typography';
import { pageFade } from '../components/Motion';
import { Workbench } from '../services/Workbench';
import { PrivacyConsent } from '../storage/PrivacyConsent';
import { PrivacyPanel } from '../components/PrivacyPanel';
import { Access } from '../components/Access';
import { Home } from '../components/Home';
import { Chat } from '../components/Chat';
import { ThreadDetails } from '../components/ThreadDetails';
import { previousSessionPage, sessionPage } from '../services/SessionOptions';
import { Session } from '../components/Session';
import { DotPanel } from '../components/DotPanel';
import { questionRequest } from '../components/AnswerForm';
import { RequestPanel } from '../components/RequestPanel';
import { FilePreview } from '../files/FilePreview';
import { paper, ink, muted, accent, Primary } from '../components/Palette';

// 默认安全区跟随系统亮度，单独切换应用主题时会在屏幕上下留下两条白边。
// 只将底色延伸到状态栏和手势区，输入框、标题和触控目标仍遵守系统避让。
// 独立观察这两个显示属性，避免每个流式消息分片都调用一次窗口服务。
@Component
struct WindowSurface {
  @Prop @Watch('updateBars') dark: boolean = false;
  @Prop @Watch('updateBars') banner: boolean = false;

  private topColor(): string {
    // 取两幅像素天空首行的背景色。会话详情、搜索和宽屏分栏统一用页面底色。
    return this.banner ? (this.dark ? '#171A38' : '#DFE6FF') : paper(this.dark);
  }

  aboutToAppear(): void { this.updateBars(); }

  private updateBars(): void {
    try {
      const name = this.getUIContext().getWindowName();
      if (!name) return;
      const current = window.findWindow(name);
      current.setWindowSystemBarProperties({
        // 会话首页让像素天空延伸到状态栏，切换到其他页时恢复纯色底。
        statusBarColor: this.banner ? '#00000000' : this.topColor(),
        statusBarContentColor: this.dark ? '#FFFFFF' : '#000000',
        navigationBarColor: paper(this.dark),
        navigationBarContentColor: this.dark ? '#FFFFFF' : '#000000'
      }).catch(() => {
        // 窗口已经切到后台或被销毁时无需重试，下次创建会读取当前主题。
      });
    } catch (_) {
      // 预览和窗口切换期间可能拿不到主窗口，此时仍按下方的安全区底色布局。
    }
  }

  build() {
    Column() {
      Row().width('100%').height('50%').backgroundColor(this.topColor())
    }.width('100%').height('100%').backgroundColor(paper(this.dark))
    .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM])
    .hitTestBehavior(HitTestMode.None)
  }
}

// 只有一个工作台持有登录态和事件流。手机在会话与列表之间切换，宽屏并列展示，
// 设置、审批、文件预览是临时覆盖页，关闭后保留原列表位置和输入草稿。
@Entry
@Component
struct Index {
  @State w: Workbench = new Workbench();
  @State wide: boolean = false;
  @State compact: boolean = false;
  @StorageProp('systemDark') systemDark: boolean = false;
  @StorageProp('remoteForeground') @Watch('visibilityChanged') inForeground: boolean = false;
  @State private privacyStage: string = 'loading';
  @State private privacyBusy: boolean = false;
  @State private privacyError: string = '';
  private consent: PrivacyConsent = new PrivacyConsent();
  private pageVisible: boolean = false;
  private started: boolean = false;

  aboutToAppear(): void {
    this.loadConsent();
  }

  private ability(): common.UIAbilityContext {
    return this.getUIContext().getHostContext() as common.UIAbilityContext;
  }

  private async loadConsent(): Promise<void> {
    if (this.privacyBusy) return;
    this.privacyBusy = true;
    this.privacyError = '';
    try {
      const accepted = await this.consent.load(this.ability());
      if (!this.consent.policy.trim()) throw new Error('无法读取隐私政策');
      this.privacyStage = accepted ? 'ready' : 'welcome';
      this.visibilityChanged();
    } catch (_) {
      // 存储异常和首次使用分开处理，无法核实政策正文时不显示可同意的按钮。
      this.privacyStage = 'failed';
      this.privacyError = '无法读取隐私政策或本机记录，请重试。';
    } finally {
      this.privacyBusy = false;
    }
  }

  private async acceptPrivacy(): Promise<void> {
    if (this.privacyBusy || this.privacyStage !== 'welcome' || !this.consent.policy.trim()) return;
    this.privacyBusy = true;
    this.privacyError = '';
    try {
      await this.consent.setAccepted(true);
      this.privacyStage = 'ready';
      this.visibilityChanged();
    } catch (_) {
      this.privacyError = '无法保存同意记录，请检查本机存储后重试。';
    } finally {
      this.privacyBusy = false;
    }
  }

  private async exitApp(): Promise<void> {
    if (this.privacyBusy) return;
    this.privacyBusy = true;
    try {
      await this.ability().terminateSelf();
    } catch (_) {
      this.privacyError = '未能退出，请再试一次。';
    } finally {
      this.privacyBusy = false;
    }
  }

  private confirmWithdrawal(): void {
    if (this.privacyBusy || this.privacyStage !== 'ready') return;
    this.getUIContext().showAlertDialog({
      title: '撤回同意并退出？',
      message: '将断开主机并关闭自动连接。已保存的主机、访问口令和草稿会保留在本机，下次打开需要重新同意隐私政策。',
      primaryButton: { value: '取消', action: () => {} },
      secondaryButton: { value: '撤回并退出', action: () => { this.withdrawPrivacy(); } }
    });
  }

  private async withdrawPrivacy(): Promise<void> {
    if (this.privacyBusy) return;
    this.privacyBusy = true;
    this.privacyStage = 'withdrawing';
    this.privacyError = '';
    try {
      // 先断开所有连接，即使关闭自动连接的本地写入失败，也要尝试清除同意记录。
      // 任一环节失败都留在离线重试页，不能通过系统返回或切到前台重新接入。
      try {
        await this.w.withdrawPrivacy();
      } finally {
        await this.consent.setAccepted(false);
      }
      await this.ability().terminateSelf();
    } catch (_) {
      this.privacyError = '已断开连接，未能完成撤回并退出。请检查本机存储后重试。';
    } finally {
      this.privacyBusy = false;
    }
  }

  private visibilityChanged(): void {
    // 页面和 Ability 的前台通知可能早于政策读取，也可能先后晚到。
    // 只有三项条件都满足后才允许初始化凭据库、读取上次登录并恢复网络。
    if (this.privacyStage !== 'ready') return;
    const visible = this.pageVisible && this.inForeground;
    if (this.started) this.w.foreground(visible);
    else if (visible) {
      this.started = true;
      this.w.init(this.ability());
    }
  }
  onPageShow(): void { this.pageVisible = true; this.visibilityChanged(); }
  onPageHide(): void { this.pageVisible = false; this.visibilityChanged(); }

  private dark(): boolean {
    return this.w.theme === 'system' ? this.systemDark : this.w.theme === 'dark';
  }

  private back(): boolean {
    if (this.privacyBusy || this.privacyStage === 'withdrawing') return true;
    if (this.w.privacyOpen) {
      this.w.privacyOpen = false;
      return true;
    }
    if (this.privacyStage !== 'ready') {
      this.exitApp();
      return true;
    }
    if (this.w.page === 'file') {
      this.w.preview = {};
      this.w.page = 'chat';
    } else if (sessionPage(this.w.page) && this.w.page !== 'new') {
      // 返回模型列表的上一层时，保留设置草稿。提交期间屏蔽重复退出。
      if (!this.w.writing) this.w.page = previousSessionPage(this.w.page);
    } else if (this.w.page === 'request-details') {
      this.w.page = 'request';
    } else if (this.w.page === 'request' || this.w.page === 'details') {
      this.w.activeRequest = {};
      this.w.page = 'chat';
    } else if (this.w.page === 'new' || this.w.page === 'dot') {
      if (this.w.page === 'new' && this.w.writing) return true;
      this.w.page = this.w.id() ? 'chat' : 'home';
    } else if (this.w.id()) {
      this.w.leaveChat();
    } else if (this.w.tab !== 0) this.w.tab = 0;
    else if (this.w.archived || this.w.searching || this.w.search) {
      this.w.exitInboxMode();
    } else return false;
    return true;
  }

  onBackPress(): boolean { return this.back(); }

  @Builder
  private privacyPage() {
    if (this.privacyStage === 'failed' || this.privacyStage === 'withdrawing') {
      Column({ space: 16 }) {
        if (this.privacyBusy) {
          LoadingProgress().width(24).height(24).color(accent(this.dark()))
        } else {
          Text(this.privacyError).fontSize(uiText(16)).lineHeight(uiText(16) * 1.5)
            .textAlign(TextAlign.Center).fontColor(ink(this.dark()))
          Primary({ caption: '重试', dark: this.dark(), onTap: () => {
            if (this.privacyStage === 'withdrawing') this.withdrawPrivacy();
            else this.loadConsent();
          } })
          if (this.privacyStage === 'failed') {
            Primary({ caption: '退出', ghost: true, dark: this.dark(), onTap: () => { this.exitApp(); } })
          }
        }
      }.width('100%').constraintSize({ maxWidth: 460 }).height('100%').padding(24).justifyContent(FlexAlign.Center)
        .transition(pageFade())
    } else {
      PrivacyPanel({ dark: this.dark(), firstUse: this.privacyStage === 'welcome',
        fullText: this.w.privacyOpen, policy: this.consent.policy, busy: this.privacyBusy, error: this.privacyError,
        onOpen: () => { this.w.privacyOpen = true; }, onBack: () => { this.back(); },
        onAccept: () => { this.acceptPrivacy(); }, onDecline: () => { this.exitApp(); },
        onWithdraw: () => this.confirmWithdrawal() })
        .transition(pageFade())
    }
  }

  @Builder
  emptyChat() {
    Column({ space: 14 }) {
      Image($r('app.media.bot')).width(52).height(46).interpolation(ImageInterpolation.None)
      Text($r('app.string.app_name')).fontSize(uiText(24)).fontWeight(FontWeight.Bold).fontColor(ink(this.dark()))
      Text('选择一个会话，或点击 ＋ 新建').fontSize(uiText(15)).letterSpacing(0.25).fontColor(muted(this.dark()))
    }.width('100%').height('100%').justifyContent(FlexAlign.Center)
  }

  @Builder
  workspace() {
    Row() {
      if (this.wide || !this.w.id()) {
        Home({ w: this.w, dark: this.dark(), compact: this.compact })
          .width(this.wide ? 370 : '100%').transition(pageFade())
      }
      if (this.wide) {
        Divider().vertical(true).height('100%').strokeWidth(0.5).color(this.dark() ? '#414150' : '#DEDEE9')
      }
      if (this.w.id()) {
        // 宽屏切换会话时工作区一直存在。每个会话独立持有滚动位置、首次定位状态
        // 和翻页锚点，上一条会话的异步回调不能改变新会话的可见内容。
        ForEach([JSON.stringify([this.w.address(), this.w.id()])], (_key: string) => {
          Chat({ w: this.w, dark: this.dark(), wide: this.wide }).layoutWeight(1).transition(pageFade())
        }, (key: string) => key)
      } else if (this.wide) {
        Column() { this.emptyChat() }.layoutWeight(1).transition(pageFade())
      }
    }.width('100%').height('100%')
  }

  @Builder
  private detailPanel() {
    ThreadDetails({ w: this.w, dark: this.dark(), onClose: () => { this.dismissDetails(); } })
  }

  private dismissDetails(): void {
    if (this.w.page === 'details' || this.w.page === 'request-details') this.back();
  }

  private dismissQuestion(): void {
    if (this.w.page === 'request' && questionRequest(this.w.activeRequest) && !this.w.writing) this.back();
  }

  @Builder
  private answerPanel() {
    ForEach([this.w.activeRequest], (req: Data) => {
      RequestPanel({ request: req, dark: this.dark(), canAnswer: this.w.mayRespond(),
        title: str(this.w.selected, 'title'), cwd: str(this.w.selected, 'cwd'),
        onClose: () => { if (!this.w.writing) this.back(); },
        onInfo: () => { this.w.page = 'request-details'; },
        onAnswer: (answer: Data) => this.w.answer(answer) })
    }, (item: Data) => this.w.address() + '/' + this.w.id() + '/' + str(item, 'id'))
  }

  @Builder
  overlays() {
    if (sessionPage(this.w.page)) {
      ForEach([this.w.connectionVersion], (version: number) => {
        Session({ w: this.w, dark: this.dark() }).transition(pageFade())
      }, (version: number) => version.toString())
    } else if ((this.w.page === 'request' || this.w.page === 'request-details') &&
      !questionRequest(this.w.activeRequest)) {
      // 核对会话详情时保留下面的审批页。关闭详情后只回到该请求，不能自动提交。
      // 全屏审批在这里淡入。问答共用同一个 Builder，但由 bindSheet 做原生转场。
      Stack() { this.answerPanel() }.width('100%').height('100%').transition(pageFade())
    } else if (this.w.page === 'file') {
      FilePreview({ dark: this.dark(), api: this.w.api, source: this.w.preview, onClose: () => { this.back(); } })
        .transition(pageFade())
    } else if (this.w.page === 'dot' && this.w.dotAllowed()) {
      DotPanel({ api: this.w.api, host: this.w.label(), dark: this.dark(),
        allowed: flag(obj(this.w.status,'dot'), 'canSend'), onClose: () => { this.back(); } })
        .transition(pageFade())
    }
  }

  build() {
    Stack({ alignContent: Alignment.Top }) {
      WindowSurface({ dark: this.dark(), banner: !!this.w.api && !this.wide && !this.compact && this.w.page === 'home' &&
        this.w.tab === 0 && !this.w.id() && !this.w.searching && !this.w.archived && !this.w.search })
      if (this.privacyStage !== 'loading' && this.privacyStage !== 'ready') {
        this.privacyPage()
      } else if (this.privacyStage === 'loading' || (this.w.starting && !this.w.api)) {
        Column({ space: 18 }) {
          Image($r('app.media.mark')).width(70).height(70).borderRadius(18)
          LoadingProgress().width(24).height(24).color(accent(this.dark()))
          if (this.w.busy) {
            Button('取消自动连接').fontSize(uiText(14)).backgroundColor(Color.Transparent).fontColor(accent(this.dark()))
              .onClick(() => this.w.cancelLogin())
          }
        }.width('100%').height('100%').justifyContent(FlexAlign.Center)
          .transition(pageFade())
      } else if (!this.w.api) {
        Access({ w: this.w, dark: this.dark() }).transition(pageFade())
      } else {
        Stack() {
          this.workspace()
          this.overlays()
        }.width('100%').height('100%')
        .transition(pageFade())
        .bindSheet(this.w.page === 'details' || this.w.page === 'request-details', this.detailPanel(), {
          height: '86%', preferType: SheetType.BOTTOM, showClose: false, backgroundColor: paper(this.dark()),
          onWillDisappear: () => this.dismissDetails()
        })
        // 问答用独立底部面板，审批保留全屏。把面板挂在稳定的工作区上，
        // 避免会话增量更新时反复创建，手势关闭与系统返回同步清理私密输入。
        Row().width(0).height(0)
          .bindSheet(this.w.page === 'request' && questionRequest(this.w.activeRequest), this.answerPanel(), {
            height: '87%', preferType: SheetType.BOTTOM, showClose: false, backgroundColor: paper(this.dark()),
            keyboardAvoidMode: SheetKeyboardAvoidMode.TRANSLATE_AND_RESIZE,
            onWillDismiss: (event: DismissSheetAction) => { if (!this.w.writing) event.dismiss(); },
            onWillDisappear: () => this.dismissQuestion()
          })
      }
      // 阅读页作为覆盖层，不重建登录表单或设置页，也不会触发额度重复刷新。
      if (this.privacyStage === 'ready' && this.w.privacyOpen) {
        this.privacyPage()
      } else if (this.privacyStage === 'ready' && this.w.notice) {
        Text(this.w.notice).fontColor(paper(this.dark())).backgroundColor(ink(this.dark()))
          .fontSize(uiText(14)).lineHeight(uiText(14) * 1.5).letterSpacing(0.25).padding({ top: 12, bottom: 12, left: 17, right: 17 })
          .constraintSize({ maxWidth: '92%' }).borderRadius(15).margin({ top: 12 })
          .onClick(() => { this.w.notice = ''; })
      }
    }.width('100%').height('100%').backgroundColor(paper(this.dark()))
    .onAreaChange((oldArea: Area, area: Area) => {
      this.wide = Number(area.width) >= 840;
      this.compact = Number(area.height) < 535;
    })
  }
}
