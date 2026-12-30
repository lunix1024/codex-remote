import { effortLabel, effortNote } from '../services/SessionOptions';
import { accent, ink, line, muted, paper, tint } from './Palette';
import { uiText } from './Typography';

// 滑块只传递当前目录中的原始档位，保存仍由外层表单统一处理。切换模型时
// 由新目录重新计算索引，避免将旧模型的第六档误认为新模型的第六档。
@Component
export struct EffortSlider {
  @Prop dark: boolean = false;
  @Prop levels: string[] = [];
  @Prop current: string = '';
  onSelect: (level: string) => void = () => {};
  @State private widthVp: number = 0;

  private select(index: number): void {
    const value = this.levels[Math.round(index)];
    if (value && value !== this.current) this.onSelect(value);
  }

  // 大字或窄屏只标注两端，当前档位始终显示在标题旁，滑动仍会经过全部刻度。
  private labels(): string[] {
    const ui = this.getUIContext();
    const needed = this.levels.length * 2.8 * ui.fp2px(uiText(13));
    if (this.widthVp > 0 && ui.vp2px(this.widthVp) < needed) {
      return [this.levels[0], this.levels[this.levels.length - 1]];
    }
    return this.levels;
  }

  @Builder
  private badge() {
    Row({ space: 5 }) {
      if (this.levels.length > 1 && this.levels.includes(this.current)) {
        Row({ space: 2 }) {
          ForEach([0, 1, 2, 3], (i: number) => {
            Row().width(3).height(5 + i * 3).borderRadius(2).backgroundColor(accent(this.dark))
              .opacity(i <= Math.round(3 * this.levels.indexOf(this.current) / (this.levels.length - 1)) ? 1 : 0.22)
              .animation({ duration: 160, curve: Curve.EaseOut })
          }, (i: number) => i.toString())
        }.alignItems(VerticalAlign.Bottom)
      }
      Text(effortLabel(this.current)).fontWeight(600).fontColor(accent(this.dark))
        .fontSize(uiText(13)).flexShrink(1).wordBreak(WordBreak.BREAK_ALL)
    }.padding({ left: 11, right: 11, top: 5, bottom: 5 }).borderRadius(14)
      .backgroundColor(tint(this.dark)).constraintSize({ maxWidth: '60%' })
  }

  build() {
    Column() {
      Row({ space: 8 }) {
        Text('思考强度').fontSize(uiText(14)).fontColor(ink(this.dark)).fontWeight(FontWeight.Medium)
          .layoutWeight(1).letterSpacing(0.25)
        this.badge()
      }.width('100%')
      if (this.levels.length > 1) {
        // 使用系统步进、触觉反馈和手势判定，让表单保留纵向滚动。按协议编号取值，
        // 不把翻译后的名称或滑块数值直接写入会话。
        Slider({ min: 0, max: this.levels.length - 1, step: 1,
          value: Math.max(0, this.levels.indexOf(this.current)), style: SliderStyle.OutSet })
          .width('100%').height(48).trackThickness(8).trackBorderRadius(4)
          .trackColor(line(this.dark)).selectedColor(accent(this.dark))
          .blockSize({ width: 24, height: 24 }).blockColor(paper(this.dark))
          .blockBorderWidth(6).blockBorderColor(accent(this.dark))
          .showSteps(true).stepSize(4).stepColor(paper(this.dark))
          .accessibilityText('思考强度，' + effortLabel(this.current))
          .onChange((index: number) => { this.select(index); })
        Row() {
          ForEach(this.labels(), (id: string) => {
            Text(effortLabel(id)).fontSize(uiText(13)).textAlign(TextAlign.Center)
              .fontWeight(this.current === id ? 600 : 400)
              .fontColor(this.current === id ? accent(this.dark) : muted(this.dark))
              .animation({ duration: 100, curve: Curve.EaseOut })
              .constraintSize({ maxWidth: this.labels().length === 2 ? 96 : 48 })
              .layoutWeight(1).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
              .onClick(() => { this.select(this.levels.indexOf(id)); })
          }, (id: string) => id)
        }.width('100%').justifyContent(FlexAlign.SpaceBetween)
      } else if (this.levels.length === 1 && this.levels[0] !== this.current) {
        Button('使用' + effortLabel(this.levels[0])).height(44).fontColor(accent(this.dark))
          .backgroundColor(tint(this.dark)).onClick(() => { this.select(0); })
      }
      if (effortNote(this.levels, this.current)) {
        Text(effortNote(this.levels, this.current)).fontSize(uiText(12)).fontColor(muted(this.dark))
          .lineHeight(uiText(12) * 1.4).letterSpacing(0.25).margin({ top: 8 })
      }
    }.width('100%').alignItems(HorizontalAlign.Start)
      .onAreaChange((_old: Area, area: Area) => { this.widthVp = Number(area.width); })
  }
}
