import { Row as Data, str } from '../network/Remote';
import { uiText } from './Typography';
import { Workbench } from '../services/Workbench';
import { accent, muted, tint, bad, Glyph } from './Palette';

// 主机可能已执行操作，但回执在途中丢失。查询只会读取原 operationId；用户
// 亲自核对后也可放弃本地占位，关闭不会触发任何写请求。
@Component
export struct PendingPanel {
  @ObjectLink w: Workbench;
  @Prop dark: boolean = false;
  @Prop op: Data = {};

  build() {
    Row({ space: 4 }) {
      Text('操作结果待确认').fontSize(uiText(14)).lineHeight(uiText(14) * 1.4).letterSpacing(0.25).fontColor(accent(this.dark)).layoutWeight(1)
      Button('查询结果').fontSize(uiText(14)).height(44).backgroundColor(Color.Transparent).fontColor(accent(this.dark))
        .onClick(() => { this.w.check(this.op); })
      Button({ type: ButtonType.Circle }) {
        Glyph({ icon: $r('app.media.ic_close'), side: 18, colorValue: muted(this.dark) })
      }.backgroundColor(Color.Transparent).width(44).height(44).accessibilityText('核对后移除记录').onClick(() => {
        const op = this.op;
        this.getUIContext().showAlertDialog({
          title: '已在电脑上核对结果？', message: '清除后可再次操作，若电脑已经执行，重复发送可能造成重复任务。',
          primaryButton: { value: '返回', action: () => {} },
          secondaryButton: { value: '已核对，移除', fontColor: bad(this.dark), action: () => {
            if (str(this.op, 'id') === str(op, 'id')) this.w.check(op, true);
          } }
        });
      })
    }.backgroundColor(tint(this.dark)).padding({ left: 14, right: 6 }).constraintSize({ minHeight: 48 }).borderRadius(14)
      .width('100%').enabled(!this.w.writing)
  }
}
