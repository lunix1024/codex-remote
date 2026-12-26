import { common } from '@kit.AbilityKit';
import { window } from '@kit.ArkUI';
import { Row as Data, str, flag, obj } from '../network/Remote';
import { uiText } from '../components/Typography';
import { Workbench } from '../services/Workbench';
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
import { paper, ink, muted, accent } from '../components/Palette';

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
  @StorageProp('remoteForeground') @Watch('visibilityChanged') inForeground: boolean = true;
  private pageVisible: boolean = true;

  aboutToAppear(): void {
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
    this.w.init(context);
  }

  private visibilityChanged(): void { this.w.foreground(this.pageVisible && this.inForeground); }
  onPageShow(): void { this.pageVisible = true; this.visibilityChanged(); }
  onPageHide(): void { this.pageVisible = false; this.visibilityChanged(); }

  private dark(): boolean {
    return this.w.theme === 'system' ? this.systemDark : this.w.theme === 'dark';
  }

  private back(): boolean {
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
  emptyChat() {
    Column({ space: 14 }) {
      Image($r('app.media.bot')).width(52).height(46).interpolation(ImageInterpolation.None)
      Text('Codex Remote').fontSize(uiText(24)).fontWeight(FontWeight.Bold).fontColor(ink(this.dark()))
      Text('选择一个会话，或点击 ＋ 新建').fontSize(uiText(15)).letterSpacing(0.25).fontColor(muted(this.dark()))
    }.width('100%').height('100%').justifyContent(FlexAlign.Center)
  }

  @Builder
  workspace() {
    Row() {
      if (this.wide || !this.w.id()) {
        Home({ w: this.w, dark: this.dark(), compact: this.compact })
          .width(this.wide ? 370 : '100%')
      }
      if (this.wide) {
        Divider().vertical(true).height('100%').strokeWidth(0.5).color(this.dark() ? '#414150' : '#DEDEE9')
      }
      if (this.w.id()) {
        // 宽屏切换会话时工作区一直存在。每个会话独立持有滚动位置、首次定位状态
        // 和翻页锚点，上一条会话的异步回调不能改变新会话的可见内容。
        ForEach([JSON.stringify([this.w.address(), this.w.id()])], (_key: string) => {
          Chat({ w: this.w, dark: this.dark(), wide: this.wide }).layoutWeight(1)
        }, (key: string) => key)
      } else if (this.wide) {
        Column() { this.emptyChat() }.layoutWeight(1)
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
        Session({ w: this.w, dark: this.dark() })
      }, (version: number) => version.toString())
    } else if ((this.w.page === 'request' || this.w.page === 'request-details') &&
      !questionRequest(this.w.activeRequest)) {
      // 核对会话详情时保留下面的审批页。关闭详情后只回到该请求，不能自动提交。
      this.answerPanel()
    } else if (this.w.page === 'file') {
      FilePreview({ dark: this.dark(), api: this.w.api, source: this.w.preview, onClose: () => { this.back(); } })
    } else if (this.w.page === 'dot' && this.w.dotAllowed()) {
      DotPanel({ api: this.w.api, host: this.w.label(), dark: this.dark(),
        allowed: flag(obj(this.w.status,'dot'), 'canSend'), onClose: () => { this.back(); } })
    }
  }

  build() {
    Stack({ alignContent: Alignment.Top }) {
      WindowSurface({ dark: this.dark(), banner: !!this.w.api && !this.wide && !this.compact && this.w.page === 'home' &&
        this.w.tab === 0 && !this.w.id() && !this.w.searching && !this.w.archived && !this.w.search })
      if (this.w.starting && !this.w.api) {
        Column({ space: 18 }) {
          Image($r('app.media.mark')).width(70).height(70).borderRadius(18)
          LoadingProgress().width(24).height(24).color(accent(this.dark()))
          if (this.w.busy) {
            Button('取消自动连接').fontSize(uiText(14)).backgroundColor(Color.Transparent).fontColor(accent(this.dark()))
              .onClick(() => this.w.cancelLogin())
          }
        }.width('100%').height('100%').justifyContent(FlexAlign.Center)
      } else if (!this.w.api) {
        Access({ w: this.w, dark: this.dark() })
      } else {
        Stack() {
          this.workspace()
          this.overlays()
        }.width('100%').height('100%')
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
      if (this.w.notice) {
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
