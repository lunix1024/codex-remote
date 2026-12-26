import { Row as Data, str } from '../network/Remote';
import { Workbench } from '../services/Workbench';
import { projectLabel } from '../services/Projects';
import { accent, action, fill, Glyph, ink, line, muted, tint } from './Palette';
import { uiText } from './Typography';

// 筛选会话和新建会话共用项目选择页。筛选的空值表示「全部」，而新建的
// 空值表示「无项目」，前者的本地占位符绝不能作为项目编号交给主机。
@Component
export struct ProjectSelector {
  @ObjectLink w: Workbench;
  @Prop dark: boolean = false;
  @Prop selected: string = '';
  @Prop creating: boolean = false;
  onChoose: (id: string) => void = () => {};
  onClose: () => void = () => {};
  @State private query: string = '';
  private host: string = '';

  aboutToAppear(): void {
    this.host = this.w.address();
  }

  private options(): Data[] {
    const result: Data[] = [];
    if (!this.creating) result.push({ 'id': '', 'name': '全部项目' } as Data);
    for (const p of this.w.projects) {
      if (str(p, 'id')) result.push(p);
    }
    result.push({ 'id': this.creating ? '' : '__none__', 'name': '无项目' } as Data);
    // 只在本地主机目录中筛选，避免与会话搜索共用状态、意外清空底层查询。
    const key = this.query.trim().toLowerCase();
    return result.filter((p: Data) => !key || (projectLabel(p) + ' ' + str(p, 'path') + ' ' +
      str(p, 'id')).toLowerCase().includes(key));
  }

  private choose(id: string): void {
    this.getUIContext().getFocusController().clearFocus();
    // 面板显示期间若切换了主机，不能把旧主机的项目带到当前工作台。
    if (this.w.address() !== this.host) this.onClose();
    else this.onChoose(id);
  }

  @Builder
  private option(project: Data, active: boolean) {
    // 与模型选择页共用相同的字号、行距和卡片内边距。路径是区分同名项目的依据，
    // 宽度不足时让它完整折行，右侧单选标记保留原尺寸，不能挤占文字区。
    Row({ space: 12 }) {
      Column({ space: 4 }) {
        Text(projectLabel(project)).fontSize(uiText(16)).lineHeight(uiText(16) * 1.5).letterSpacing(0.25)
          .fontColor(ink(this.dark)).fontWeight(active ? 600 : 400).wordBreak(WordBreak.BREAK_ALL)
        if (str(project, 'path') && str(project, 'path') !== projectLabel(project)) {
          Text(str(project, 'path')).fontSize(uiText(12)).lineHeight(uiText(12) * 1.33).letterSpacing(0.25)
            .fontColor(muted(this.dark)).wordBreak(WordBreak.BREAK_ALL)
        }
      }.alignItems(HorizontalAlign.Start).layoutWeight(1)
      if (active) {
        Stack() {
          Text('✓').fontSize(uiText(16)).fontWeight(FontWeight.Bold).fontColor(Color.White).maxFontScale(1)
        }.width(21).height(21).borderRadius(11).backgroundColor(action(this.dark))
      } else {
        Circle().width(19).height(19).stroke(muted(this.dark)).strokeWidth(1.5).fill(Color.Transparent)
      }
    }.width('100%').constraintSize({ minHeight: 56 }).padding({ left: 16, right: 16, top: 14, bottom: 14 })
      .backgroundColor(active ? tint(this.dark) : fill(this.dark))
      .border({ radius: 16, width: 1, color: active ? (this.dark ? '#8774EA' : '#B7A9FF') : line(this.dark) })
      .accessibilityGroup(true).accessibilitySelected(active).onClick(() => this.choose(str(project, 'id')))
  }

  build() {
    Column() {
      Row({ space: 4 }) {
        Button({ type: ButtonType.Circle }) {
          Glyph({ icon: $r('app.media.ic_back'), side: 21, colorValue: ink(this.dark) })
        }.width(48).height(48).backgroundColor(Color.Transparent).accessibilityText('返回').onClick(() => {
          this.getUIContext().getFocusController().clearFocus();
          this.onClose();
        })
        Text('选择项目').fontColor(ink(this.dark)).fontSize(uiText(22)).fontWeight(600)
          .letterSpacing(0.25).lineHeight(uiText(22) * 1.27).layoutWeight(1)
          .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
      }.width('100%').padding({ left: 8, right: 16, bottom: 8 })
      List({ space: 8 }) {
        ListItem() {
          Row({ space: 6 }) {
            Glyph({ icon: $r('app.media.ic_search'), side: 19, colorValue: muted(this.dark) })
            TextInput({ text: this.query, placeholder: '搜索项目' }).fontSize(uiText(16)).layoutWeight(1).height(48)
              .letterSpacing(0.25).fontColor(ink(this.dark)).backgroundColor(Color.Transparent)
              .placeholderColor(muted(this.dark)).placeholderFont({ size: uiText(16) })
              .padding({ left: 4, right: 0 }).cancelButton({ style: CancelButtonStyle.INPUT })
              .enterKeyType(EnterKeyType.Search).onChange((value: string) => { this.query = value; })
          }.width('100%').padding({ left: 15, right: 12 }).borderRadius(14).backgroundColor(fill(this.dark))
            .margin({ bottom: 8 })
        }
        if (!this.options().length) {
          ListItem() {
            Text('没有匹配的选项，试试其他关键词。').width('100%').textAlign(TextAlign.Center)
              .fontSize(uiText(14)).lineHeight(uiText(14) * 1.43).letterSpacing(0.25)
              .fontColor(muted(this.dark)).padding(20)
          }
        }
        ForEach(this.options(), (project: Data) => {
          ListItem() { this.option(project, str(project, 'id') === this.selected) }
        }, (project: Data) => JSON.stringify([str(project, 'id'), projectLabel(project), str(project, 'path')]))
      }.width('100%').layoutWeight(1).padding({ left: 16, right: 16, bottom: 24 }).scrollBar(BarState.Auto)
        .edgeEffect(EdgeEffect.Spring, { alwaysEnabled: true })
    }.width('100%').height('100%')
  }
}
