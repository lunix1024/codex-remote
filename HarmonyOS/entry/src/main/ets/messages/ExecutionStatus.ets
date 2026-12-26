import { Row as Data, str, num, obj, rows } from '../network/Remote';
import { Workbench } from '../services/Workbench';
import { capable } from '../services/Timeline';
import { toolTitle } from './TurnModel';
import { ToolRecord } from './TurnCard';
import { Glyph, accent, ink, muted, paper, stateColor } from '../components/Palette';
import { uiText } from '../components/Typography';

// 进度图标与计时组件隔离。只让渲染线程缩放固定尺寸的五根竖条，横向占位不变，
// 不用定时器反复刷新状态文本或消息列表。切到后台时由父节点移除此组件。
@Component
struct ExecutionPulse {
  @Prop dark: boolean = false;
  @State private contracted: boolean = false;
  private readonly heights: number[] = [8.6, 13.6, 18.6, 13.6, 8.6];

  build() {
    Row({ space: 1.9 }) {
      ForEach(this.heights, (height: number, i: number) => {
        Rect().width(2.6).height(height).radius(1.3).fill(accent(this.dark))
          .scale({ x: 1, y: this.contracted ? 0.52 : 1 })
          .opacity(this.contracted ? 0.73 : 1)
          .animation({ duration: 600, delay: i * 216, curve: Curve.EaseInOut,
            iterations: -1, playMode: PlayMode.Alternate })
      }, (_height: number, i: number) => i.toString())
    }.width(22).height(22).justifyContent(FlexAlign.Center)
      .accessibilityLevel('no').onAppear(() => { this.contracted = true; })
  }
}

// 时钟独立更新，不让每秒一次的计时触发长对话重排。缺少开始时间时不猜测，
// 手机与电脑的时钟暂时不一致时也不显示负数。
@Component
struct ElapsedTime {
  @Prop started: number = 0;
  @Prop dark: boolean = false;
  @State private now: number = Date.now();
  private timer: number = -1;

  aboutToAppear(): void {
    this.timer = setInterval(() => { this.now = Date.now(); }, 1000);
  }
  aboutToDisappear(): void { clearInterval(this.timer); }

  private digits(n: number): string { return Math.floor(n).toString().padStart(2, '0'); }
  private elapsed(): string {
    const elapsed = Math.floor((this.now - this.started) / 1000);
    if (elapsed < 0) return '';
    return (elapsed >= 3600 ? this.digits(elapsed / 3600) + ':' : '') +
      this.digits(elapsed % 3600 / 60) + ':' + this.digits(elapsed % 60);
  }

  build() {
    // 常规数字与状态栏文字共用字体，等宽数字特性防止秒数跳变时右侧按钮移动。
    Text(this.elapsed()).fontColor(muted(this.dark)).fontSize(uiText(12)).fontFeature('"tnum" 1')
      .maxFontScale(1.25).maxLines(1).accessibilityText('已用时间 ' + this.elapsed())
  }
}

// 状态条只读本轮公开的工具标题。执行中的日志按需打开，避免自动读取命令正文；
// 即使用户展开后另一条命令开始，面板仍只跟随点开时的那条记录。
@Component
export struct ExecutionStatus {
  @ObjectLink w: Workbench;
  @Prop dark: boolean = false;
  @Prop compact: boolean = false;
  onStop: () => void = () => {};
  @State private inspecting: boolean = false;
  @State private turnId: string = '';
  @State private itemId: string = '';

  private turn(): Data {
    const active = str(this.w.selected, 'activeTurnId');
    // POST 回执可能早于轮次事件，不能用上一轮的工具和时间填补空白。
    return this.w.turns.find((t: Data) => str(t,'id') === active) ?? {};
  }

  private started(): number {
    const turn = this.turn();
    return num(turn, 'startedAtMs') || num(turn, 'startedAt') * 1000;
  }

  private tool(): Data {
    if (!this.w.connected() || this.w.requests.length) return {};
    const items = rows(this.turn(), 'items');
    for (let i = items.length - 1; i >= 0; i--) {
      const type = str(items[i], 'type');
      if (type && !['userMessage','agentMessage','plan','reasoning','contextCompaction'].includes(type) &&
        str(items[i], 'status') === 'inProgress') return items[i];
    }
    return {};
  }

  private waiting(): boolean {
    const request = this.w.requests[0];
    if (!request || str(request, 'status') !== 'pending') return false;
    return str(request, 'method') !== 'item/tool/requestUserInput' || obj(request, 'params')['isBlocking'] !== false;
  }

  private title(): string {
    if (!this.w.connected()) return '连接中断，状态待确认';
    const request = this.w.requests[0];
    if (request) {
      const input = str(request, 'method') === 'item/tool/requestUserInput';
      if (['responding','submitting'].includes(str(request,'status'))) return input ? '正在提交回答' : '正在提交决定';
      return !this.waiting() ? '正在处理，可补充回答' : input ? '等待你的回答' : '等待你的确认';
    }
    const tool = this.tool();
    if (str(tool, 'type')) {
      const title = toolTitle(tool);
      return title.startsWith('正在') ? title : '正在' + title;
    }
    const items = rows(this.turn(), 'items');
    for (let i = items.length - 1; i >= 0; i--) {
      const type = str(items[i], 'type');
      if (type === 'reasoning' || type === 'contextCompaction') continue;
      if (type === 'agentMessage' && str(items[i], 'status') === 'inProgress') return '正在生成回复';
      if (type === 'userMessage' && str(items[i], 'localDelivery') === 'sent') return '已追加，等待响应';
      if (type === 'userMessage' && str(items[i], 'localDelivery') === 'sending') return '正在追加指令';
      break;
    }
    return '正在处理';
  }

  private inspected(): Data {
    if (this.turnId !== str(this.w.selected, 'activeTurnId')) return {};
    return rows(this.turn(), 'items').find((item: Data) => str(item, 'id') === this.itemId) ?? {};
  }

  private openTool(): void {
    const item = this.tool();
    if (!str(item, 'id')) return;
    this.turnId = str(this.w.selected, 'activeTurnId');
    this.itemId = str(item, 'id');
    this.inspecting = true;
  }

  @Builder
  private toolSheet() {
    Scroll() {
      Column({ space: 8 }) {
        Text('执行详情').fontColor(ink(this.dark)).fontSize(uiText(20)).fontWeight(FontWeight.Bold)
        if (str(this.inspected(), 'id')) {
          ToolRecord({ item: this.inspected(), startExpanded: true, dark: this.dark,
            cwd: str(this.w.selected, 'cwd'), onDetail: (item: Data) => this.w.expand(this.turn(), item),
            onOpen: (file: Data) => {
              this.inspecting = false;
              this.w.preview = file;
              this.w.page = 'file';
            } })
        } else {
          Text('本轮执行已结束，请在对话中查看记录。').fontSize(uiText(14)).fontColor(muted(this.dark))
        }
      }.width('100%').padding({ left: 20, right: 20, top: 12, bottom: 36 }).alignItems(HorizontalAlign.Start)
    }.width('100%').height('100%').align(Alignment.Top)
      .edgeEffect(EdgeEffect.Spring, { alwaysEnabled: true })
  }

  build() {
    Row({ space: 8 }) {
      if (!this.w.connected() || this.waiting()) {
        Glyph({ icon: $r('app.media.ic_warn'), side: 19,
          colorValue: this.w.connected() ? stateColor('待审批',this.dark) : muted(this.dark) })
      } else if (this.w.visible) {
        ExecutionPulse({ dark: this.dark })
      } else {
        Blank().width(22).height(22)
      }
      Row({ space: 3 }) {
        Text(this.title()).fontSize(uiText(14)).fontWeight(600).letterSpacing(0.25)
          .fontColor(!this.w.connected() ? muted(this.dark) :
            this.waiting() ? stateColor('待审批',this.dark) : accent(this.dark))
          .maxLines(this.compact ? 1 : 2).textOverflow({ overflow: TextOverflow.Ellipsis }).flexShrink(1)
        if (str(this.tool(), 'id')) {
          Glyph({ icon: $r('app.media.ic_down'), side: 15, colorValue: accent(this.dark) })
        }
      }.constraintSize({ minHeight: this.compact ? 36 : 48 }).flexShrink(1).onClick(() => this.openTool())
        .bindSheet(this.inspecting, this.toolSheet(), { height: '68%', preferType: SheetType.BOTTOM,
          backgroundColor: paper(this.dark), onWillDisappear: () => { this.inspecting = false; } })
      if (this.w.visible && this.w.connected() && !this.waiting() && this.started() > 0) {
        ElapsedTime({ started: this.started(), dark: this.dark })
      }
      Blank()
      if (this.w.connected() && capable(this.w.selected,'interrupt')) {
        Button({ type: ButtonType.Normal }) {
          Row({ space: 8 }) {
            Rect().width(8.5).height(8.5).radius(1.5).fill(ink(this.dark)).margin({ left: 4, right: 4 })
            Text('停止').fontSize(uiText(14)).fontWeight(FontWeight.Medium).fontColor(ink(this.dark))
          }
        }.height(this.compact ? 36 : 48).padding({ left: 4, right: 4 }).backgroundColor(Color.Transparent)
          .accessibilityText('停止任务').enabled(this.w.canWrite()).onClick(this.onStop)
      }
    }.padding({ left: 5, right: 5 }).width('100%')
  }
}
