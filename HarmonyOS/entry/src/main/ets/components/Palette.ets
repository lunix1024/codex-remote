import { uiText } from './Typography';

// 与旧客户端同一套明暗色值。文字用浅紫，实心按钮单独使用深紫配白字，
// 避免深色模式直接反色后主按钮失去对比度。
export function ink(dark: boolean): string { return dark ? '#F5F4FE' : '#1A1A28'; }
export function muted(dark: boolean): string { return dark ? '#AAAABC' : '#6C6E80'; }
export function paper(dark: boolean): string { return dark ? '#1A1A23' : '#FFFFFF'; }
export function tint(dark: boolean): string { return dark ? '#302A50' : '#F0EDFF'; }
export function accent(dark: boolean): string { return dark ? '#B2A1FF' : '#6047E7'; }
export function action(dark: boolean): string { return dark ? '#7255ED' : '#6651EF'; }
export function line(dark: boolean): string { return dark ? '#414150' : '#DEDEE9'; }
export function fill(dark: boolean): string { return dark ? '#242530' : '#F6F6FA'; }
export function good(dark: boolean): string { return dark ? '#68E3B4' : '#087856'; }
export function bad(dark: boolean): string { return dark ? '#FF9CA9' : '#BB3A50'; }
export function stateColor(label: string, dark: boolean): string {
  if (label === '待审批' || label === '结果待确认') return dark ? '#FFC57F' : '#AF5909';
  if (label === '执行失败') return bad(dark);
  if (label === '执行中') return accent(dark);
  if (label === '已完成' || label === '已连接') return good(dark);
  if (label.startsWith('待') || label === '需要处理') return dark ? '#91C3FF' : '#2760BC';
  return muted(dark);
}

export function stateIcon(label: string): Resource {
  if (label === '待审批') return $r('app.media.ic_approval');
  if (label === '执行失败' || label === '结果待确认') return $r('app.media.ic_warn');
  if (label === '执行中') return $r('app.media.ic_run');
  if (label === '已完成') return $r('app.media.ic_done');
  if (label === '已停止') return $r('app.media.ic_stop');
  if (label.startsWith('待') || label === '需要处理') return $r('app.media.ic_chat');
  return $r('app.media.ic_idle');
}

@Component
export struct Glyph {
  @Prop icon: Resource;
  @Prop colorValue: string = '#6C6E80';
  @Prop side: number = 22;
  // SVG 的描边不会随 fillColor 着色。保留像素原有透明度，只替换 RGB，
  // 保证深色模式的线条对比度、按钮白色图标和状态色与文字一致。
  private glyphFilter(): ColorFilter {
    const value = Number.parseInt(this.colorValue.slice(-6), 16);
    return new ColorFilter([0, 0, 0, 0, ((value >> 16) & 255) / 255,
      0, 0, 0, 0, ((value >> 8) & 255) / 255, 0, 0, 0, 0, (value & 255) / 255, 0, 0, 0, 1, 0]);
  }
  build() {
    Image(this.icon).width(this.side).height(this.side).colorFilter(this.glyphFilter())
      .objectFit(ImageFit.Contain).draggable(false)
  }
}

// 这三个一级页面切换时标题的基线不随页面内容改变。会话页有单独的插画头图。
@Component
export struct TabHeading {
  @Prop title: string;
  @Prop dark: boolean = false;

  build() {
    Text(this.title).fontSize(uiText(30)).lineHeight(uiText(30) * 1.3)
      .letterSpacing(0.25).fontWeight(FontWeight.Bold).fontColor(ink(this.dark))
  }
}

@Component
export struct Bar {
  @Prop dark: boolean = false;
  @Prop caption: string = '';
  onBack: () => void = () => {};
  build() {
    Stack() {
      Text(this.caption).fontSize(uiText(18)).fontWeight(600).letterSpacing(0.25).fontColor(ink(this.dark))
        .maxLines(2).textAlign(TextAlign.Center).textOverflow({ overflow: TextOverflow.Ellipsis })
        .margin({ left: 56, right: 56, top: 6, bottom: 6 })
      Row() {
        Button({ type: ButtonType.Circle }) {
          Glyph({ icon: $r('app.media.ic_back'), side: 19, colorValue: muted(this.dark) })
        }.width(48).height(48).backgroundColor(Color.Transparent).accessibilityText('返回').onClick(this.onBack)
      }.width('100%').padding({ left: 8 })
    }.constraintSize({ minHeight: 56 }).width('100%').border({ width: { bottom: 0.6 }, color: line(this.dark) })
  }
}

@Component
export struct Primary {
  @Prop caption: string;
  @Prop dark: boolean = false;
  @Prop ghost: boolean = false;
  @Prop ready: boolean = true;
  @Prop scan: boolean = false;
  onTap: () => void = () => {};
  build() {
    Button({ type: ButtonType.Normal }) {
      Row({ space: 8 }) {
        if (this.scan) {
          Glyph({ icon: $r('app.media.ic_qr'), colorValue: this.ghost ? ink(this.dark) : '#FFFFFF', side: 20 })
        }
        Text(this.caption).fontColor(this.ghost ? ink(this.dark) : '#FFFFFF').fontSize(uiText(14))
          .letterSpacing(0.1).fontWeight(FontWeight.Medium).textAlign(TextAlign.Center).flexShrink(1)
      }
    }.width('100%').constraintSize({ minHeight: this.ghost ? 48 : 50 }).padding({ left: 12, right: 12, top: 10, bottom: 10 })
    .borderRadius(15).enabled(this.ready).opacity(this.ready ? 1 : 0.56)
    .backgroundColor(this.ghost ? paper(this.dark) : action(this.dark))
    .border({ width: this.ghost ? 1 : 0, color: line(this.dark), radius: 15 }).onClick(this.onTap)
  }
}

@Component
export struct MenuItemRow {
  @Prop dark: boolean = false;
  @Prop caption: string;
  @Prop sub: string = '';
  @Prop trailing: string = '';
  @Prop icon: Resource = $r('app.media.ic_folder');
  // 项目目录自带的主题色只影响图标，避免浅色项目名在明色主题下难以阅读。
  @Prop iconColor: string = '';
  @Prop selectedFlag: boolean = false;
  @Prop disclosure: boolean = false;
  @Prop neutral: boolean = false;
  @Prop dropdown: boolean = false;
  onTap: () => void = () => {};
  build() {
    // 项目、主机和会话设置的摘要共用同一行。用实际内容撑开行高，保留
    // 文件夹图标和整行点按区域。长项目名、模型名及路径分别允许换行。
    Row({ space: 10 }) {
      Stack() {
        Glyph({ icon: this.icon, side: 20, colorValue: this.iconColor || (this.neutral ? muted(this.dark) :
          this.selectedFlag ? good(this.dark) : accent(this.dark)) })
      }.height(38).width(38).margin({ right: 3 }).borderRadius(12).backgroundColor(this.iconColor.length === 7 ?
        '#1C' + this.iconColor.slice(1) : this.neutral ? fill(this.dark) :
        this.selectedFlag ? (this.dark ? '#153C36' : '#E3F8F0') : tint(this.dark))
      Column({ space: 3 }) {
        Text(this.caption).fontSize(uiText(15.5)).lineHeight(uiText(15.5) * 1.35).letterSpacing(0.25)
          .fontWeight(600).fontColor(ink(this.dark)).maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
        if (this.sub) {
          Text(this.sub).fontSize(uiText(13)).lineHeight(uiText(13) * 1.35).letterSpacing(0.25)
            .fontColor(muted(this.dark)).maxLines(3).wordBreak(WordBreak.BREAK_WORD)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
      }.alignItems(HorizontalAlign.Start).layoutWeight(1)
      if (this.trailing) {
        Text(this.trailing).fontSize(uiText(13)).letterSpacing(0.25)
          .fontColor(this.selectedFlag ? good(this.dark) : muted(this.dark))
      }
      Glyph({ icon: this.dropdown ? $r('app.media.ic_down') :
        this.selectedFlag && !this.disclosure ? $r('app.media.ic_done') : $r('app.media.ic_chevron'),
        colorValue: this.selectedFlag && !this.disclosure ? good(this.dark) : muted(this.dark), side: 19 })
    }.width('100%').constraintSize({ minHeight: 62 }).padding({ left: 3, right: 3, top: 14, bottom: 14 })
    .border({ width: { bottom: 0.6 }, color: line(this.dark) }).onClick(this.onTap)
  }
}
