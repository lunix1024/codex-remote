import { Row as Data, str, obj, flag } from '../network/Remote';
import { Workbench } from '../services/Workbench';
import { find, patch, settingsOf } from '../services/Timeline';
import { projectAt, projectFor, projectLabel, directoryName, parentDirectory } from '../services/Projects';
import { accent, fill, muted, paper, ink, Glyph, MenuItemRow, Bar, Primary } from './Palette';
import { displayModel, effortLabel, fastSelected, reviewerLabel, sessionModel } from '../services/SessionOptions';
import { PreferenceSheet } from './PreferenceSheet';
import { PendingPanel } from './Panel';
import { ProjectSelector } from './ProjectSelector';
import { Directory } from './Directory';
import { Access } from './Access';
import { uiText } from './Typography';
import { pageFade } from './Motion';

// 新建和编辑复用同一个设置面板。主机、项目、设置均只展示摘要，展开选择后再回填。
// 从目录选择器返回前不登记任何项目，退出表单不改变项目筛选或下次新建的默认偏好。
@Component
export struct Session {
  @ObjectLink w: Workbench;
  @Prop dark: boolean = false;
  @State private value: Data = {};
  @State private project: string = '';
  @State private path: string = '';
  @State private name: string = '';
  @State private projectsOpen: boolean = false;
  @State private hostsOpen: boolean = false;
  @State private creating: boolean = false;
  private connection: number = 0;

  aboutToAppear(): void {
    this.connection = this.w.connectionVersion;
    this.creating = this.w.page.startsWith('new') || this.w.page === 'directory';
    const defaults = patch({ 'approvalsReviewer': 'auto_review' }, obj(this.w.options, 'defaults'));
    const initial = this.creating ? patch(defaults, this.w.newSettings) : obj(this.w.selected, 'settings');
    // 旧主机或模型目录变更后，不能重新提交失效的本地 Fast 偏好。
    this.value = settingsOf(initial, this.creating,
      !this.creating || flag(sessionModel(this.w.options, initial), 'supportsFast'));
    // 从会话菜单创建默认沿用当前项目，从首页创建默认沿用列表筛选。
    this.project = this.w.id() ? str(projectFor(this.w.selected, this.w.projects), 'id') :
      (this.w.project === '__none__' ? '' : this.w.project);
  }

  private close(): void {
    if (!this.w.writing) this.w.page = this.w.id() ? 'chat' : 'home';
  }

  private selected(): Data {
    return this.path ? projectAt(this.path, this.w.projects, false) : find(this.w.projects, this.project);
  }

  private adding(): boolean {
    return !!this.path && !str(this.selected(), 'id');
  }

  private title(): string {
    const project = this.selected();
    if (str(project, 'id')) return projectLabel(project);
    if (this.path) return directoryName(this.path);
    return this.project ? '项目不可用，请重新选择' : '无项目';
  }

  private canSubmit(): boolean {
    if (!this.w.connected() || this.w.writing || this.w.busy || this.connection !== this.w.connectionVersion ||
      str(this.w.currentOp('__new__'), 'id')) return false;
    if (this.adding()) return flag(this.w.options, 'projectCreation') && !!this.name.trim();
    return !!this.path || !this.project || !!str(this.selected(), 'id');
  }

  private choosePath(path: string): void {
    if (this.connection !== this.w.connectionVersion || this.w.page !== 'directory') return;
    // 重新挑选目录时只替换自动生成的名字，用户已经编辑过的名称要保留。
    if (!this.name.trim() || this.name === directoryName(this.path)) this.name = directoryName(path);
    this.path = path;
    this.w.page = 'new';
  }

  private async submit(): Promise<void> {
    if (!this.canSubmit() || this.w.page !== 'new') return;
    this.getUIContext().getFocusController().clearFocus();
    if (this.path) {
      const existing = str(this.selected(), 'id');
      const id = existing || await this.w.register(this.name.trim(), this.path);
      // 只有主机确认的项目才能用于创建。登记回执丢失时由待确认卡片接管，
      // 禁止回退到无项目；若仅第二步失败，已完成的第一步也不会重发。
      if (!id || this.connection !== this.w.connectionVersion || this.w.page !== 'new') return;
      this.project = id;
      this.path = '';
    }
    if (this.canSubmit()) await this.w.create(this.project, this.value);
  }

  private modelLabel(): string {
    const effort = str(this.value, 'effort');
    const fast = fastSelected(this.value, sessionModel(this.w.options, this.value), true);
    return (fast ? 'Fast · ' : '') + displayModel(this.w.options, str(this.value, 'model')) +
      (effort ? ' · ' + effortLabel(effort) : '');
  }

  @Builder
  private label(text: string) {
    // 分组标题和摘要行使用同一套字距。只换算字面大小，保留组间留白和整行点按范围。
    Text(text).fontSize(uiText(14)).lineHeight(uiText(14) * 1.43).letterSpacing(0.25)
      .fontColor(muted(this.dark)).fontWeight(600)
      .margin({ top: 24, bottom: 8, left: 3 }).width('100%')
  }

  @Builder
  private hostSheet() {
    Access({ w: this.w, dark: this.dark, managing: true, quick: true, onClose: () => { this.hostsOpen = false; } })
  }

  @Builder
  private projectSheet() {
    ProjectSelector({ w: this.w, dark: this.dark, selected: this.project, creating: true,
      onChoose: (id: string) => {
        this.project = id;
        this.path = '';
        this.name = '';
        this.projectsOpen = false;
      }, onClose: () => { this.projectsOpen = false; } })
  }

  @Builder
  private form() {
    this.label('当前主机')
    MenuItemRow({ caption: this.w.label().replace(new RegExp('^https?://'), ''), dark: this.dark,
      icon: $r('app.media.ic_computer'), selectedFlag: this.w.connected(), disclosure: true,
      sub: this.w.label() === this.w.address() ? '' : this.w.address().replace(new RegExp('^https?://'), ''),
      onTap: () => { this.hostsOpen = true; } })
      .bindSheet(this.hostsOpen, this.hostSheet(), {
        height: 470, detents: [470, '88%'], preferType: SheetType.BOTTOM, showClose: false,
        keyboardAvoidMode: SheetKeyboardAvoidMode.TRANSLATE_AND_RESIZE,
        backgroundColor: paper(this.dark), onWillDisappear: () => { this.hostsOpen = false; }
      })
    this.label('项目')
    MenuItemRow({ caption: this.title(), dark: this.dark, dropdown: true,
      sub: this.path || str(this.selected(), 'path') || (this.project ? '' : '工作目录由主机分配'),
      onTap: () => {
        if (this.path) this.w.page = 'directory';
        else this.projectsOpen = true;
      } })
      .bindSheet(this.projectsOpen, this.projectSheet(), {
        height: '78%', preferType: SheetType.BOTTOM, showClose: false, backgroundColor: paper(this.dark),
        keyboardAvoidMode: SheetKeyboardAvoidMode.TRANSLATE_AND_RESIZE,
        onWillDisappear: () => { this.projectsOpen = false; }
      })
    if (this.adding()) {
      Text('项目名称').fontSize(uiText(12)).lineHeight(uiText(12) * 1.33).letterSpacing(0.25)
        .fontColor(muted(this.dark)).margin({ top: 16, bottom: 6 })
      TextInput({ text: this.name, placeholder: '默认使用文件夹名称' }).height(48).borderRadius(14)
        .placeholderColor(muted(this.dark)).placeholderFont({ size: uiText(16) })
        .backgroundColor(fill(this.dark)).fontSize(uiText(16)).letterSpacing(0.25).fontColor(ink(this.dark))
        .onChange((name: string) => { this.name = name; })
      Text('使用已有目录，电脑上的文件夹保持原样。').fontSize(uiText(12)).letterSpacing(0.25)
        .lineHeight(uiText(12) * 1.33).fontColor(muted(this.dark)).margin({ top: 6 })
    } else if (this.path) {
      Text('该目录已属于「' + this.title() + '」，将直接使用已有项目。')
        .fontSize(uiText(14)).lineHeight(uiText(14) * 1.43).letterSpacing(0.25)
        .fontColor(muted(this.dark)).margin({ top: 8 }).wordBreak(WordBreak.BREAK_ALL)
    }
    if (flag(this.w.options, 'projectCreation') || this.path) {
      Row({ space: 7 }) {
        Glyph({ icon: this.path ? $r('app.media.ic_folder') : $r('app.media.ic_add_folder'),
          side: 18, colorValue: accent(this.dark) })
        Text(this.path ? '改选已有项目' : '从电脑文件夹添加项目').fontSize(uiText(14))
          .fontWeight(FontWeight.Medium).lineHeight(uiText(14) * 1.43).letterSpacing(0.25)
          .fontColor(accent(this.dark)).flexShrink(1)
      }.constraintSize({ minHeight: 48 }).accessibilityGroup(true).onClick(() => {
        if (this.path) this.projectsOpen = true;
        else this.w.page = 'directory';
      })
    }
    this.label('会话偏好')
    MenuItemRow({ caption: this.modelLabel(), neutral: true, icon: $r('app.media.ic_sliders'), dark: this.dark,
      sub: reviewerLabel(str(this.value, 'approvalsReviewer')), onTap: () => { this.w.page = 'new-settings'; } })
  }

  @Builder
  private newThread() {
    Column() {
      Bar({ dark: this.dark, caption: this.adding() ? '添加项目' : '新建会话', onBack: () => this.close() })
      Scroll() {
        Column() {
          this.form()
        }.alignItems(HorizontalAlign.Start).width('100%').constraintSize({ maxWidth: 640 })
        .padding({ left: 24, right: 24, bottom: 16 })
      }.layoutWeight(1).width('100%').align(Alignment.Top).enabled(!this.w.writing)
        .edgeEffect(EdgeEffect.Spring, { alwaysEnabled: true })
        // 只在主动拖动表单时收起键盘。键盘避让本身带来的滚动不能让输入框失焦。
        .onWillScroll((_x: number, _y: number, _state: ScrollState, source: ScrollSource) => {
          if (source === ScrollSource.DRAG) this.getUIContext().getFocusController().clearFocus();
        })
      Column({ space: 6 }) {
        if (str(this.w.currentOp('__new__'), 'id') && !this.w.writing) {
          PendingPanel({ w: this.w, dark: this.dark, op: this.w.currentOp('__new__') })
        }
        Primary({ caption: this.w.writing ? '创建中…' : this.adding() ? '添加项目并开始' : '开始会话',
          dark: this.dark, ready: this.canSubmit(), onTap: () => { this.submit(); } })
      }.padding({ left: 24, right: 24, top: 12, bottom: 16 }).constraintSize({ maxWidth: 640 }).width('100%')
    }.width('100%').height('100%').backgroundColor(paper(this.dark))
  }

  build() {
    Stack() {
      if (this.creating) { this.newThread() }
      if (this.w.page === 'directory') {
        Directory({ w: this.w, dark: this.dark,
          initial: this.path || parentDirectory(str(this.selected(), 'path')),
          onChoose: (path: string) => { this.choosePath(path); } }).transition(pageFade())
      } else if (this.w.page === 'new-settings' || this.w.page === 'new-models' ||
        this.w.page === 'settings' || this.w.page === 'models') {
        // 离开表单时外层工作区也会重建。只在明确的设置层级挂载，
        // 避免切回会话的同一帧又创建一个已经准备销毁的设置面板。
        PreferenceSheet({ w: this.w, dark: this.dark, creating: this.creating, initial: this.value,
          onSaved: (updated: Data) => { this.value = updated; } }).transition(pageFade())
      }
    }.width('100%').height('100%')
  }
}
