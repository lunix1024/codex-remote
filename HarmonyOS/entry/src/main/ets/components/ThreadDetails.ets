import { Row as Data, str } from '../network/Protocol';
import { Workbench } from '../services/Workbench';
import { projectFor, projectLabel } from '../services/Projects';
import { capable } from '../services/Timeline';
import { CopyAction } from '../messages/RichMessage';
import { accent, Glyph, ink, muted, line, paper, stateColor, stateIcon } from './Palette';
import { uiText } from './Typography';

// 与桌面主机和旧客户端兼容，时间可能是 Unix 秒、毫秒、数字字符串或 ISO 日期。
// 缺失、越界和占位用的零值都不显示成 1970 年，按手机的本地时区展示到分钟。
function detailTime(raw: string): string {
  const value = raw.trim();
  if (!value) return '暂无记录';
  const number = Number(value);
  const millis = Number.isFinite(number) ? (number < 100000000000 ? number * 1000 : number) : Date.parse(value);
  if (!Number.isFinite(millis) || millis <= 0 || millis > 8640000000000000) return '暂无记录';
  const date = new Date(millis);
  return date.getFullYear().toString() + '-' + (date.getMonth() + 1).toString().padStart(2, '0') + '-' +
    date.getDate().toString().padStart(2, '0') + ' ' + date.getHours().toString().padStart(2, '0') + ':' +
    date.getMinutes().toString().padStart(2, '0');
}

@Component
export struct ThreadDetails {
  @ObjectLink w: Workbench;
  @Prop dark: boolean = false;
  onClose: () => void = () => {};
  @State private expanded: boolean = false;
  private host: string = '';
  private threadId: string = '';

  aboutToAppear(): void {
    // 只绑定身份，不快照整条会话。实时状态仍可刷新，切换主机时不会把同名会话
    // 或新会话的信息带入旧详情页，旧入口也不能打开新会话的设置。
    this.host = this.w.address();
    this.threadId = this.w.id();
  }

  private current(): boolean {
    return !!this.threadId && this.host === this.w.address() && this.threadId === this.w.id();
  }

  private project(): Data {
    return projectFor(this.w.selected, this.w.projects);
  }

  private projectName(): string {
    // 项目归属只认主机记录或唯一匹配的工作目录，不能直接拿目录末段当项目名。
    const project = this.project();
    if (str(project, 'id')) return projectLabel(project);
    return str(this.w.selected, 'projectId') ? '归属未确认' : '无项目';
  }

  @Builder
  private caption(label: string) {
    Text(label).fontSize(uiText(12)).lineHeight(uiText(12) * 1.33).letterSpacing(0.4).fontColor(muted(this.dark))
  }

  @Builder
  private field(label: string, value: string, fallback: string, copy: boolean) {
    Row({ space: 8 }) {
      Column({ space: 6 }) {
        this.caption(label)
        // 与 Flutter 详情保持同一列对齐。复制入口始终跟随字段顶部，路径
        // 和长标题可继续向下换行，不在源字符串中插入空格或换行符。
        Text(value.trim() ? value : fallback).fontSize(uiText(16)).lineHeight(uiText(16) * 1.5)
          .letterSpacing(0.25).fontColor(ink(this.dark)).wordBreak(WordBreak.BREAK_ALL)
          .copyOption(CopyOptions.LocalDevice)
      }.alignItems(HorizontalAlign.Start).layoutWeight(1)
      if (copy && value.trim()) {
        CopyAction({ value: value, label: '复制' + label, color: muted(this.dark) })
      }
    }.width('100%').alignItems(VerticalAlign.Top).margin({ top: 20 })
  }

  @Builder
  private statusRow(status: string) {
    Column({ space: 6 }) {
      this.caption('当前状态')
      Row({ space: 8 }) {
        Glyph({ icon: stateIcon(status), colorValue: stateColor(status, this.dark), side: 16 })
        Text(status).fontSize(uiText(14)).letterSpacing(0.25).fontColor(ink(this.dark)).layoutWeight(1)
      }.width('100%')
    }.margin({ top: 20 }).alignItems(HorizontalAlign.Start)
  }

  @Builder
  private details() {
    this.field('会话名称', str(this.w.selected, 'title'), '未命名会话', true)
    this.field('所属项目', this.projectName(), '无项目', false)
    if (!str(this.w.selected, 'projectId') && str(this.project(), 'id')) {
      Text('按工作目录匹配').fontSize(uiText(12)).fontColor(muted(this.dark)).margin({ top: 4 })
    }
    this.field('工作目录', str(this.w.selected, 'cwd'), '暂无记录', true)
    this.statusRow(this.w.indicator(this.w.selected))
    if (!capable(this.w.selected, 'send')) {
      this.field('只读说明', str(this.w.selected, 'controlReason'), '当前会话仅供查看，暂不支持发送消息。', false)
    }
    this.field('创建时间', detailTime(str(this.w.selected, 'createdAt')), '暂无记录', false)
    this.field('最近更新', detailTime(str(this.w.selected, 'updatedAt')), '暂无记录', false)
    Divider().color(line(this.dark)).margin({ top: 20 })
    Row({ space: 8 }) {
      Text('更多信息').fontSize(uiText(16)).letterSpacing(0.15)
        .fontColor(this.expanded ? accent(this.dark) : ink(this.dark)).layoutWeight(1)
      Glyph({ icon: $r('app.media.ic_down'), colorValue: this.expanded ? accent(this.dark) : muted(this.dark),
        side: 18 }).rotate({ angle: this.expanded ? 180 : 0 })
    }.width('100%').constraintSize({ minHeight: 56 }).padding({ top: 10, bottom: 10 })
      .accessibilityGroup(true).accessibilityText(this.expanded ? '收起更多信息' : '展开更多信息')
      .onClick(() => { this.expanded = !this.expanded; })
    if (this.expanded) {
      this.field('主机', this.w.label(), '暂无记录', false)
      this.field('会话 ID', this.threadId, '暂无记录', true)
      this.field('项目 ID', str(this.w.selected, 'projectId') || str(this.project(), 'id'), '无项目', true)
    }
  }

  build() {
    Column() {
      Text('会话详情').fontColor(ink(this.dark)).fontSize(uiText(22)).fontWeight(600)
        .width('100%').constraintSize({ maxWidth: 640 }).padding({ left: 24, top: 6, bottom: 4 })
      Scroll() {
        Column() {
          if (this.current()) {
            this.details()
          } else {
            Text('会话已切换，请返回后重新查看。').fontColor(muted(this.dark)).fontSize(uiText(14)).margin({ top: 20 })
          }
        }.alignItems(HorizontalAlign.Start).width('100%').constraintSize({ maxWidth: 640 })
          .padding({ left: 24, right: 24, bottom: 16 })
      }.width('100%').layoutWeight(1).align(Alignment.Top).scrollBar(BarState.Auto)
        .edgeEffect(EdgeEffect.Spring, { alwaysEnabled: true })
      Row() {
        Button('关闭').height(48).fontSize(uiText(14)).fontColor(accent(this.dark)).backgroundColor(Color.Transparent)
          .onClick(this.onClose)
      }.width('100%').constraintSize({ maxWidth: 640 }).justifyContent(FlexAlign.End)
        .padding({ left: 24, right: 24, top: 8, bottom: 16 })
    }.width('100%').height('100%').backgroundColor(paper(this.dark))
  }
}
