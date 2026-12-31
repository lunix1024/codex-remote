import { Remote, Row as Data, str, flag, obj } from '../network/Remote';
import { Workbench } from '../services/Workbench';
import { projectLabel } from '../services/Projects';
import { timeLabel } from '../services/Timeline';
import { paper, ink, muted, fill, line, accent, action, tint, bad, stateIcon, stateColor, Glyph, MenuItemRow, TabHeading } from './Palette';
import { uiText } from './Typography';
import { pageFade } from './Motion';
import { SettingsTab } from './SettingsTab';
import { Access } from './Access';
import { ProjectSelector } from './ProjectSelector';
import { PendingPanel } from './Panel';

// 手机进入对话时 Home 会卸载。只保留当前连接下各筛选最后看到的首行序号，
// 切换主机或重新登录后不再复用，旧连接释放时随之回收。搜索条件不写入磁盘。
const inboxPositions: WeakMap<Remote, Map<string, number>> = new WeakMap<Remote, Map<string, number>>();

@Component
export struct Home {
  @ObjectLink w: Workbench;
  @Prop dark: boolean = false;
  @Prop compact: boolean = false;
  @State refreshing: boolean = false;
  @State private refreshingProjects: boolean = false;
  @State private showingProjects: boolean = false;
  @State private showingHosts: boolean = false;
  @State private showingFilters: boolean = false;
  private projectAfterFilters: boolean = false;
  private filterAddress: string = '';
  private focusSearch: boolean = false;
  private timer: number = -1;
  private readonly filters: string[] = ['全部', '待处理', '执行中', '已完成'];

  aboutToDisappear(): void { clearTimeout(this.timer); }

  private listKey(): string {
    return JSON.stringify([this.w.address(), this.w.project, this.w.archived, this.w.search.trim(), this.w.filter]);
  }

  // 转场只跟随页面身份。搜索词、项目和状态筛选只更新列表，
  // 不能反复让整页淡入，也不能在打字时重建正在输入的搜索框。
  private inboxMode(): string {
    if (this.w.searching || this.w.search) return 'search';
    return this.w.archived ? 'archive' : 'inbox';
  }

  private firstRow(key: string): number {
    const api = this.w.api;
    if (!api) return 0;
    const first = inboxPositions.get(api)?.get(key) ?? 0;
    return Math.max(0, Math.min(first, this.filtered(this.w.filter).length - 1));
  }

  private rememberRow(key: string, start: number): void {
    const api = this.w.api;
    if (!api || start < 0 || key !== this.listKey() || !this.w.threads.length) return;
    let positions = inboxPositions.get(api);
    if (!positions) {
      positions = new Map<string, number>();
      inboxPositions.set(api, positions);
    }
    // 搜索和项目筛选组合可能很多。仅对实际翻过页的最近若干组记录位置。
    positions.delete(key);
    if (start > 0) positions.set(key, start);
    if (positions.size > 24) positions.delete(Array.from(positions.keys())[0]);
  }

  private canCreate(): boolean {
    return this.w.connected() && !this.w.writing && !str(this.w.currentOp('__new__'), 'id');
  }

  private emptyHint(): string {
    if (this.w.cursor) return '当前页暂无匹配的会话';
    if (this.w.search.trim()) return '没有匹配的会话';
    if (this.w.archived) return '暂无归档会话';
    if (this.w.filter === 1) return '暂时没有待处理的会话';
    return this.w.filter ? '暂无' + this.filters[this.w.filter] + '的会话' : '暂无会话，下拉刷新或新建。';
  }

  private filtered(index: number): Data[] {
    const selected = this.w.threads.filter((thread: Data) =>
      this.w.project !== '__none__' || this.w.unassigned(thread));
    if (index === 0 || this.w.archived) return selected;
    return selected.filter((thread: Data) => {
      const state = this.w.indicator(thread);
      return index === 1 ? ['待审批','待补充信息','待回复','结果待确认','需要处理'].includes(state) :
        state === this.filters[index];
    });
  }

  private selectProject(id: string, archived: boolean = false): void {
    clearTimeout(this.timer);
    this.timer = -1;
    this.getUIContext().getFocusController().clearFocus();
    this.w.project = id;
    this.w.filter = 0;
    this.w.search = '';
    this.w.searching = false;
    this.w.archived = archived;
    this.w.tab = 0;
    this.w.loadThreads();
  }

  private searchChanged(value: string): void {
    this.w.search = value;
    clearTimeout(this.timer);
    const client = this.w.api;
    // 输入中的旧定时器可能跨过系统返回、切换主机或项目选择，不能在新页面
    // 启动一次额外请求，也不能让旧查询覆盖返回时刚恢复的列表。
    this.timer = setTimeout(() => {
      this.timer = -1;
      if (client === this.w.api && this.w.searching && this.w.search === value) this.w.loadThreads();
    }, 300);
  }

  private closeSearch(): void {
    clearTimeout(this.timer);
    this.timer = -1;
    this.getUIContext().getFocusController().clearFocus();
    this.w.exitInboxMode();
  }

  // 完成和空闲仅用形状区分。警告、待处理与执行中的颜色保留，便于快速定位。
  private quiet(state: string): boolean {
    return ['已完成', '已停止', '就绪', '未运行'].includes(state);
  }

  private statusSize(): number {
    // 按字体倍率同步放大状态图标，限制极端字号下图标占用的宽度，给标题留足空间。
    const ui = this.getUIContext();
    return Math.min(36, Math.max(16, ui.fp2px(uiText(22)) / ui.vp2px(1)));
  }

  // 顶部控制行 48、标题前留白 8、项目行 44，上下内边距分别是 3、22。
  // 纵向只让标题的行框随字号变化。系统状态栏已由窗口避让，不能在这里再加一次。
  private headingHeight(): number {
    const ui = this.getUIContext();
    const base = uiText(32) * 1.32;
    return Math.min(base * 1.3, ui.fp2px(base) / ui.vp2px(1));
  }

  private diagnose(): void {
    const record = obj(this.w.status,'recovery');
    if (str(record,'phase') !== 'available') { this.w.refresh(); return; }
    const restart = str(record,'action') === 'restart';
    this.getUIContext().showAlertDialog({
      title: restart ? '重启电脑上的 Codex？' : '启动电脑上的 Codex？',
      message: restart ? '正在执行的任务可能中断，请确认当前可以重启。' : '将在已连接的电脑上打开 Codex。',
      primaryButton: { value: '取消', action: () => {} },
      secondaryButton: { value: restart ? '重启' : '启动', action: () => { this.w.repair(record); } }
    });
  }

  @Builder
  private hostButton() {
    Row() {
      Stack({ alignContent: Alignment.BottomEnd }) {
        Glyph({ icon: $r('app.media.ic_computer'), side: 21, colorValue: ink(this.dark) })
        Circle().width(10).height(10).offset({ x: 2 }).fill(this.w.connected() ? '#1CBA86' : bad(this.dark))
          .stroke(paper(this.dark)).strokeWidth(1.5)
      }
      Text(this.w.label()).fontColor(ink(this.dark)).fontWeight(600).fontSize(uiText(15))
        .letterSpacing(0.25).margin({ left: 8 })
        .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).flexShrink(1)
      Glyph({ icon: $r('app.media.ic_down'), side: 15, colorValue: ink(this.dark) })
    }.height(48).flexShrink(1).accessibilityGroup(true).accessibilityText('主机管理，' + this.w.label())
      .onClick(() => { this.showingHosts = true; })
      .bindSheet(this.showingHosts, this.hostSheet(), {
        onWillDisappear: () => { this.showingHosts = false; },
        height: 470, detents: [470, '88%'], preferType: SheetType.BOTTOM,
        keyboardAvoidMode: SheetKeyboardAvoidMode.TRANSLATE_AND_RESIZE,
        backgroundColor: paper(this.dark), showClose: false
      })
  }

  @Builder
  private hostSheet() {
    Access({ w: this.w, dark: this.dark, managing: true, quick: true, onClose: () => { this.showingHosts = false; } })
  }

  @Builder
  private projectButton() {
    Row({ space: 1 }) {
      Text(this.w.project ? this.w.projectName(this.w.project) : '全部项目')
        .fontSize(uiText(14)).letterSpacing(0.25).fontWeight(FontWeight.Medium).fontColor(ink(this.dark))
        .flexShrink(1).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
      Glyph({ icon: $r('app.media.ic_down'), side: 15, colorValue: ink(this.dark) })
    }.height(44).flexShrink(1).accessibilityGroup(true).onClick(() => { this.showingProjects = true; })
  }

  @Builder
  private searchButton() {
    Button({ type: ButtonType.Circle }) {
      Glyph({ icon: $r('app.media.ic_search'), colorValue: muted(this.dark), side: 21 })
    }.width(48).height(48).backgroundColor(Color.Transparent).accessibilityText('搜索会话')
      .onClick(() => { this.focusSearch = true; this.w.searching = true; })
  }

  @Builder
  private searchHeader() {
    Row({ space: 4 }) {
      Button({ type: ButtonType.Circle }) {
        Glyph({ icon: $r('app.media.ic_back'), colorValue: ink(this.dark) })
      }.width(48).height(48).backgroundColor(Color.Transparent).accessibilityText('结束搜索')
        .onClick(() => this.closeSearch())
      Row({ space: 6 }) {
        Glyph({ icon: $r('app.media.ic_search'), side: 19, colorValue: muted(this.dark) })
        TextInput({ text: this.w.search, placeholder: '搜索会话' }).id('inbox-search')
          .layoutWeight(1).height(44).fontSize(uiText(15)).fontColor(ink(this.dark)).backgroundColor(Color.Transparent)
          .placeholderColor(muted(this.dark)).padding({ left: 4, right: 0 }).cancelButton({ style: CancelButtonStyle.INPUT })
          .enterKeyType(EnterKeyType.Search).onChange((v: string) => this.searchChanged(v))
          .onSubmit(() => {
            clearTimeout(this.timer);
            this.timer = -1;
            this.getUIContext().getFocusController().clearFocus();
            this.w.loadThreads();
          })
          .onAppear(() => {
            // 从对话返回时恢复搜索字样、列表位置，不再次弹出键盘。
            if (this.focusSearch) this.getUIContext().getFocusController().requestFocus('inbox-search');
            this.focusSearch = false;
          })
      }.layoutWeight(1).padding({ left: 14, right: 10 }).borderRadius(14).backgroundColor(fill(this.dark))
    }.height(58).padding({ left: 4, right: 16 }).width('100%')
  }

  @Builder
  private archiveHeader() {
    Row() {
      Button({ type: ButtonType.Circle }) {
        Glyph({ icon: $r('app.media.ic_back'), colorValue: ink(this.dark) })
      }.width(48).height(48).backgroundColor(Color.Transparent).accessibilityText('返回会话列表')
        .onClick(() => this.closeSearch())
      Text('归档会话').layoutWeight(1).textAlign(TextAlign.Center)
        .fontSize(uiText(18)).fontWeight(600).fontColor(ink(this.dark))
      this.searchButton()
    }.width('100%').height(54)
  }

  @Builder
  private dotButton() {
    // 胶囊保留轻量外观，外层按钮承担完整的 76 × 48 点击区域。
    // 主机、项目、搜索是独立的相邻控件，点按钮边缘也只打开 Dot。
    Button({ type: ButtonType.Normal }) {
      Row({ space: 5 }) {
        Glyph({ icon: $r('app.media.ic_chat'), side: 16,
          colorValue: this.w.page === 'dot' ? '#FFFFFF' : accent(this.dark) })
        Text('Dot').fontSize(uiText(14)).letterSpacing(0.25).fontWeight(FontWeight.Bold).maxLines(1).maxFontScale(1.15)
          .fontColor(this.w.page === 'dot' ? Color.White : accent(this.dark))
      }.height(29).padding({ left: 11, right: 11 }).borderRadius(16)
        .backgroundColor(this.w.page === 'dot' ? action(this.dark) : paper(this.dark))
        .shadow({ radius: 3, offsetY: 1, color: '#33272261' })
    }.width(76).height(48).padding(0).borderRadius(16).backgroundColor(Color.Transparent)
      .accessibilityText('打开 Dot 对话').accessibilitySelected(this.w.page === 'dot')
      .onClick(() => {
        // 同一帧内主机可能撤回能力。宽屏先收起普通会话的键盘，保留其草稿。
        if (!this.w.dotAllowed() || this.w.page === 'dot') return;
        this.getUIContext().getFocusController().clearFocus();
        this.w.page = 'dot';
      })
  }

  @Builder
  private compactBanner() {
    // 短屏收起山景和标题，主机与项目均可省略文本，右侧两个按钮固定宽度。
    Row() {
      Row() { this.hostButton() }.layoutWeight(1).margin({ right: 8 })
      Row() { this.projectButton() }.layoutWeight(1)
      if (this.w.dotAllowed()) { this.dotButton() }
      this.searchButton()
    }.width('100%').height(48).padding({ left: 16 })
  }

  @Builder
  banner() {
    // 只让天空铺到状态栏下方，实际按钮从安全区开始排列。按背景的完整宽高
    // 绘制，避免缩短头图后按 Cover 居中裁去天线或山脚。像素画保持最近邻采样。
    Stack({ alignContent: Alignment.BottomStart }) {
      Column() {
        Image(this.dark ? $r('app.media.sky_dark') : $r('app.media.sky'))
          .width('100%').height('100%').objectFit(ImageFit.Fill).interpolation(ImageInterpolation.None).draggable(false)
      }.width('100%').height('100%').expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP])
        .hitTestBehavior(HitTestMode.None)
      Column() {
        Row() {
          // Dot 属于当前主机，跟在主机名之后。短名称按内容宽度排列，长名称
          // 在胶囊前省略，剩余空间留给插画；切换项目和筛选都不影响入口。
          Row({ space: 8 }) {
            this.hostButton()
            if (this.w.dotAllowed()) { this.dotButton() }
          }.layoutWeight(3)
          Blank().layoutWeight(1)
          this.searchButton()
        }.width('100%')
        Text('会话').fontSize(uiText(32)).maxFontScale(1.3).fontWeight(FontWeight.Bold).fontColor(ink(this.dark))
          .height(this.headingHeight()).margin({ top: 8 })
        Row() { this.projectButton() }.width('50%')
      }.width('100%').alignItems(HorizontalAlign.Start).padding({ left: 22, right: 10, bottom: 22 })
      Row().width('100%').height(17).backgroundColor(paper(this.dark)).borderRadius({ topLeft: 22, topRight: 22 })
    }.width('100%').height(3 + 48 + 8 + this.headingHeight() + 44 + 22)
  }

  @Builder
  private filterMenu() {
    Scroll() {
      Column() {
        Text('筛选会话').fontSize(uiText(22)).lineHeight(uiText(22) * 1.3).fontWeight(600).fontColor(ink(this.dark))
          .margin({ top: 8, bottom: 8 })
        MenuItemRow({ caption: '按项目查看', icon: $r('app.media.ic_folder'), dark: this.dark, neutral: true,
          onTap: () => {
            // 系统面板退场后再显示下一层，避免两个遮罩同时争用返回键和键盘。
            this.projectAfterFilters = true;
            this.showingFilters = false;
          } })
        MenuItemRow({ caption: '归档会话', icon: $r('app.media.ic_archive'), dark: this.dark, neutral: true,
          onTap: () => {
            this.showingFilters = false;
            if (this.w.address() === this.filterAddress) this.selectProject('', true);
          } })
        MenuItemRow({ caption: '清除筛选', icon: $r('app.media.ic_close'), dark: this.dark, neutral: true,
          onTap: () => {
            this.showingFilters = false;
            if (this.w.address() === this.filterAddress) this.selectProject('');
          } })
      }.width('100%').padding({ left: 20, right: 20, bottom: 24 }).alignItems(HorizontalAlign.Start)
    }.width('100%').height('100%').align(Alignment.Top)
      .edgeEffect(EdgeEffect.Spring, { alwaysEnabled: true })
  }

  @Builder
  private projectMenu() {
    ProjectSelector({ w: this.w, dark: this.dark, selected: this.w.project,
      onChoose: (id: string) => { this.showingProjects = false; this.selectProject(id); },
      onClose: () => { this.showingProjects = false; } })
  }

  @Builder
  filtersBar() {
    Row() {
      // 标签按真实文字宽度分配间距。待处理数量很大或字体放大时允许横向
      // 滚动，右侧入口保持固定，不能挤压状态名称或让它换行截断。
      Scroll() {
        Row() {
          ForEach(this.filters, (title: string, index: number) => {
            Row({ space: 4 }) {
              Text(title).fontSize(uiText(14.5)).letterSpacing(0.25).maxLines(1).fontColor(this.w.filter === index ? accent(this.dark) : muted(this.dark))
                .fontWeight(this.w.filter === index ? FontWeight.Bold : FontWeight.Medium)
              if (index === 1 && this.filtered(1).length > 0) {
                Text(this.filtered(1).length.toString() + (this.w.cursor ? '+' : '')).fontSize(uiText(12)).fontWeight(FontWeight.Bold)
                  .backgroundColor(tint(this.dark)).fontColor(accent(this.dark)).borderRadius(6)
                  .padding({ left: 5, right: 5, top: 1, bottom: 1 })
              }
            }.constraintSize({ minHeight: 48, minWidth: 48 }).padding({ left: 5, right: 5, top: 7, bottom: 7 })
              .justifyContent(FlexAlign.Center).border({ width: { bottom: 3 },
                color: this.w.filter === index ? accent(this.dark) : Color.Transparent })
              .accessibilityGroup(true).accessibilitySelected(this.w.filter === index)
              .onClick(() => { this.w.filter = index; })
          }, (title: string) => title)
        }.constraintSize({ minWidth: '100%' }).justifyContent(FlexAlign.SpaceEvenly)
      }.layoutWeight(1).scrollable(ScrollDirection.Horizontal).scrollBar(BarState.Off)
        .edgeEffect(EdgeEffect.Spring, { alwaysEnabled: false })
      Button({ type: ButtonType.Circle }) {
        Glyph({ icon: $r('app.media.ic_sliders'), side: 18, colorValue: muted(this.dark) })
      }.width(48).height(48).backgroundColor(Color.Transparent).accessibilityText('项目筛选与归档')
        .onClick(() => {
          this.getUIContext().getFocusController().clearFocus();
          this.filterAddress = this.w.address();
          this.showingFilters = true;
        })
        .bindSheet(this.showingFilters, this.filterMenu(), {
          height: 312, preferType: SheetType.BOTTOM, backgroundColor: paper(this.dark), showClose: false,
          onWillDisappear: () => { this.showingFilters = false; },
          onDisappear: () => {
            if (this.projectAfterFilters && this.w.address() === this.filterAddress) this.showingProjects = true;
            this.projectAfterFilters = false;
          }
        })
    }.width('100%').padding({ right: 4, left: 3 })
  }

  @Builder
  conversation(thread: Data, state: string) {
    Row({ space: 13 }) {
      Stack() {
        Glyph({ icon: stateIcon(state), side: this.statusSize(), colorValue: this.quiet(state) ? muted(this.dark) : stateColor(state, this.dark) })
      }.height(this.statusSize() + 20).width(this.statusSize() + 20).borderRadius(14)
        .backgroundColor(this.quiet(state) ? Color.Transparent : (this.dark ? '#2E' : '#1A') +
        stateColor(state, this.dark).slice(1))
      Column({ space: 5 }) {
        Row({ space: 6 }) {
          Row({ space: 7 }) {
            Text(str(thread, 'title') || str(thread, 'preview') || '新会话').fontColor(ink(this.dark)).fontSize(uiText(16))
              .letterSpacing(0.25).lineHeight(uiText(16) * 1.4).fontWeight(600).maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
              .flexShrink(1)
            if (flag(obj(this.w.unread, str(thread, 'id')), 'unread')) {
              Circle().width(uiText(6)).height(uiText(6)).fill(accent(this.dark)).accessibilityText('有未读的完成结果')
            }
          }.layoutWeight(1)
          if (timeLabel(thread)) {
            Text(timeLabel(thread)).fontColor(muted(this.dark)).fontSize(uiText(12)).letterSpacing(0.25).maxLines(1)
              .constraintSize({ maxWidth: 104 }).textOverflow({ overflow: TextOverflow.Ellipsis })
          }
        }.width('100%')
        // 长项目名和状态允许另起一行。外层只限定最小高度，避免两行标题与
        // 系统大字号时，固定高度把日期、未读标记或状态挤出会话单元。
        Text() {
          Span(this.w.threadLabel(thread) + ' · ').fontColor(muted(this.dark))
          Span(state).fontColor(this.quiet(state) ? muted(this.dark) : stateColor(state, this.dark))
        }.fontSize(uiText(13.5)).letterSpacing(0.25).lineHeight(uiText(13.5) * 1.4).maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
      }.alignItems(HorizontalAlign.Start).layoutWeight(1).constraintSize({ minHeight: 78 }).justifyContent(FlexAlign.Center)
        .padding({ top: 12, bottom: 12 }).border({ width: { bottom: 0.55 }, color: line(this.dark) })
    }.padding({ left: 19, right: 19 }).width('100%')
      .backgroundColor(this.w.page !== 'dot' && this.w.id() === str(thread, 'id') ? tint(this.dark) : Color.Transparent)
      .onClick(() => {
        this.getUIContext().getFocusController().clearFocus();
        // 快速输入后立即进入旧列表中仍可见的会话时，手机会卸载首页并取消
        // 定时器。提前发出最后一次搜索，返回时的列表才和保留的查询一致。
        if (this.w.searching && this.timer !== -1) {
          clearTimeout(this.timer);
          this.timer = -1;
          this.w.loadThreads();
        }
        this.w.openChat(thread);
      })
  }

  @Builder
  private threadList(key: string) {
    // List 默认会关闭不足一屏时的回弹。短列表也交给系统处理触边反馈，
    // 顶部的下拉刷新仍由外层 Refresh 接管，避免重复注册拖动手势。
    Refresh({ refreshing: this.refreshing }) {
      List({ initialIndex: this.firstRow(key) }) {
        ForEach(this.filtered(this.w.filter), (item: Data) => {
          ListItem() { this.conversation(item, this.w.indicator(item)) }
        }, (item: Data) => JSON.stringify([str(item, 'id'), str(item, 'updatedAt'), str(item, 'title') || str(item, 'preview'),
          this.w.threadLabel(item), this.w.indicator(item), flag(obj(this.w.unread, str(item, 'id')), 'unread')]))
        ListItem() {
          Column({ space: 8 }) {
            if (!this.w.loading) {
              if (!this.filtered(this.w.filter).length) {
                Text(this.emptyHint()).fontSize(uiText(15)).fontColor(muted(this.dark)).textAlign(TextAlign.Center)
              } else if (!this.w.cursor && this.w.hasMoreThanOnePage()) {
                Text('已显示全部会话').fontSize(uiText(13)).fontColor(muted(this.dark))
              }
            }
            if (this.w.cursor) {
              Button(this.w.loading ? '加载中…' : '加载更多会话').fontSize(uiText(14)).fontColor(accent(this.dark))
                .backgroundColor(Color.Transparent).height(48).enabled(!this.w.loading)
                .onClick(() => { this.w.loadThreads(true); })
            } else if (this.w.loading && !this.w.threads.length) {
              LoadingProgress().height(24).width(24).color(accent(this.dark))
            }
          }.width('100%').padding(this.w.cursor || !this.filtered(this.w.filter).length || this.w.hasMoreThanOnePage() ? 18 : 0)
        }
      }.width('100%').height('100%').scrollBar(BarState.Auto)
        .edgeEffect(EdgeEffect.Spring, { alwaysEnabled: true })
        .onScrollIndex((start: number) => this.rememberRow(key, start))
    }.layoutWeight(1).onRefreshing(() => {
      this.refreshing = true;
      this.w.loadThreads().finally(() => { this.refreshing = false; });
    })
  }

  @Builder
  inbox() {
    Column() {
      if (this.w.searching || this.w.search) { this.searchHeader() }
      else if (this.w.archived) { this.archiveHeader() }
      else if (this.compact) { this.compactBanner() }
      else { this.banner() }
      if (!this.w.archived) { this.filtersBar() }
      Stack() {
        Divider().strokeWidth(0.6).color(line(this.dark))
        if (this.w.loading) {
          Row().width('100%').height(2).backgroundColor(accent(this.dark))
        }
      }.width('100%').height(2)
      if (!this.w.connected()) {
        Text(!this.w.live ? '正在重新连接主机…' : str(obj(this.w.status,'recovery'),'message') || 'Codex 桌面离线，点此刷新')
          .fontSize(uiText(14)).lineHeight(uiText(14) * 1.4).letterSpacing(0.25)
          .fontColor(accent(this.dark)).width('100%').padding(12)
          .backgroundColor(tint(this.dark)).onClick(() => this.diagnose())
      }
      // 仅在查询身份切换时重挂列表。SSE 更新状态和拉取下一页沿用同一滚动位置。
      ForEach([this.listKey()], (key: string) => {
        this.threadList(key)
      }, (key: string) => key)
    }.layoutWeight(1).width('100%').transition(pageFade())
      .bindSheet(this.showingProjects, this.projectMenu(), {
        height: '78%', preferType: SheetType.BOTTOM, showClose: false, backgroundColor: paper(this.dark),
        keyboardAvoidMode: SheetKeyboardAvoidMode.TRANSLATE_AND_RESIZE,
        onWillDisappear: () => { this.showingProjects = false; }
      })
  }

  @Builder
  projects() {
    Refresh({ refreshing: this.refreshingProjects }) {
      List() {
        ListItem() {
          Column() {
            TabHeading({ title: '项目', dark: this.dark })
            Text(this.w.label()).fontSize(uiText(14)).lineHeight(uiText(14) * 1.4).letterSpacing(0.25)
              .fontWeight(FontWeight.Medium).fontColor(muted(this.dark))
              .margin({ top: 24, bottom: 10 })
          }.width('100%').alignItems(HorizontalAlign.Start)
        }
        // 项目来自主机目录；同名项目必须通过真实路径区分，不能由分页会话估算总条数。
        ForEach(this.w.projects, (item: Data) => {
          ListItem() {
            MenuItemRow({ caption: projectLabel(item), sub: str(item, 'path'), dark: this.dark,
              neutral: this.w.project !== str(item, 'id'), onTap: () => this.selectProject(str(item, 'id')) })
          }
        }, (item: Data, index: number) => JSON.stringify([index, this.w.project === str(item, 'id'), str(item, 'id'), projectLabel(item), str(item, 'path')]))
        ListItem() {
          MenuItemRow({ caption: '无项目', dark: this.dark, icon: $r('app.media.ic_chat'), neutral: this.w.project !== '__none__',
            onTap: () => this.selectProject('__none__') })
        }
        ListItem() {
          MenuItemRow({ caption: '添加项目', sub: '选择电脑上的已有文件夹', dark: this.dark,
            icon: $r('app.media.ic_add_folder'), neutral: true, onTap: () => {
              if (this.canCreate() && flag(this.w.options, 'projectCreation')) this.w.page = 'directory';
            } })
            .enabled(this.canCreate() && flag(this.w.options, 'projectCreation'))
            .opacity(this.canCreate() && flag(this.w.options, 'projectCreation') ? 1 : 0.5)
        }
      }.width('100%').height('100%').padding({ top: 18, left: 22, right: 22, bottom: 20 })
        .scrollBar(BarState.Auto)
        .edgeEffect(EdgeEffect.Spring, { alwaysEnabled: true })
    }.layoutWeight(1).transition(pageFade()).onRefreshing(() => {
      this.refreshingProjects = true;
      this.w.refresh().finally(() => { this.refreshingProjects = false; });
    })
  }

  @Builder
  nav(i: number, title: string, icon: Resource) {
    Column({ space: 4 }) {
      Glyph({ icon: icon, side: 24, colorValue: this.w.tab === i ? accent(this.dark) : muted(this.dark) })
      Text(title).fontSize(uiText(12)).lineHeight(uiText(12) * 1.3).letterSpacing(0.25).fontColor(this.w.tab === i ? accent(this.dark) : muted(this.dark))
        .fontWeight(this.w.tab === i ? FontWeight.Bold : FontWeight.Medium)
    // 鸿蒙窗口在底部已保留手势区。在安全区以内给每个入口至少 48 vp，
    // 标签放大或折行时仍允许底栏长高，避免遮住最后一条会话。
    }.layoutWeight(1).constraintSize({ minHeight: 48 }).justifyContent(FlexAlign.Center)
      .padding({ top: 4, bottom: 2 }).accessibilityGroup(true).accessibilitySelected(this.w.tab === i)
      .onClick(() => {
        if (this.w.tab === i) return;
        this.getUIContext().getFocusController().clearFocus();
        this.w.switchTab(i);
      })
  }

  @Builder
  private dock() {
    Row() {
      this.nav(0, '会话', $r('app.media.ic_chat'))
      this.nav(1, '项目', $r('app.media.ic_folder'))
      Stack() {
        Button({ type: ButtonType.Normal }) {
          Glyph({ icon: $r('app.media.ic_plus'), colorValue: '#FFFFFF', side: 29 })
        }.width(48).height(48).borderRadius(16).backgroundColor(action(this.dark)).accessibilityText('新建会话')
          .enabled(this.canCreate()).opacity(this.canCreate() ? 1 : 0.5)
          .onClick(() => { if (this.canCreate()) this.w.page = 'new'; })
      }.layoutWeight(1)
      this.nav(2, '主机', $r('app.media.ic_computer'))
      this.nav(3, '设置', $r('app.media.ic_gear'))
    }.padding({ left: 8, right: 8 }).border({ width: { top: 0.6 }, color: line(this.dark) }).width('100%')
  }

  build() {
    Column() {
      if (this.w.tab === 0) {
        ForEach([this.inboxMode()], (_mode: string) => {
          this.inbox()
        }, (mode: string) => mode)
      } else if (this.w.tab === 1) {
        this.projects()
      } else if (this.w.tab === 2) {
        Access({ w: this.w, dark: this.dark, managing: true }).layoutWeight(1).transition(pageFade())
      } else {
        SettingsTab({ w: this.w, dark: this.dark, onArchive: () => this.selectProject('', true) }).layoutWeight(1)
          .transition(pageFade())
      }
      // 新建会话或添加项目的回执丢失时，新建按钮已禁用，必须保留单独的
      // 核对入口。底部表单本身有同一入口，打开期间不在背后重复展示。
      if ((this.w.page === 'home' || this.w.page === 'chat') && !this.w.writing &&
        str(this.w.currentOp('__new__'), 'id')) {
        PendingPanel({ w: this.w, dark: this.dark, op: this.w.currentOp('__new__') })
      }
      if (this.w.tab !== 0 || (!this.w.searching && !this.w.search)) { this.dock() }
    }.width('100%').height('100%').backgroundColor(paper(this.dark))
  }
}
