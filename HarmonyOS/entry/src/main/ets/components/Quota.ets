import { Row as Data, str, rows, obj, num, flag } from '../network/Remote';
import { uiText } from './Typography';
import { Workbench } from '../services/Workbench';
import { muted, accent, ink, bad, tint, fill, Glyph } from './Palette';

// 未提供百分比与额度耗尽是两个不同状态。首页数字、进度环、明细使用同一判断，
// 只展示来自主机的整数，不用四舍五入或裁剪把异常数据变成貌似有效的读数。
export function quotaPercent(item: Data): number {
  const value = num(item, 'remainingPercent', -1);
  return Number.isInteger(value) && value >= 0 && value <= 100 ? value : -1;
}

// 两个入口共享工作台的请求状态。固定点击区域，只在按钮内部切换文字和转圈，
// 从首页切到明细也不能启动第二次刷新，更不能清空已经显示的额度。
@Component
export struct QuotaRefresh {
  @ObjectLink w: Workbench;
  @Prop dark: boolean = false;

  build() {
    Button({ type: ButtonType.Normal }) {
      // 内层与分组标签居中，给下方额度卡保留间距。外层透明按钮承担触摸区域，
      // 因而收紧外观并不会降低刷新操作的命中率。
      Stack() {
        if (this.w.quotaBusy) {
          LoadingProgress().width(18).height(18).color(accent(this.dark))
        } else {
          Text('刷新').fontSize(uiText(14)).letterSpacing(0.1).fontWeight(FontWeight.Medium).fontColor(accent(this.dark))
            .maxFontScale(1.6).maxLines(1)
        }
      }.width(64).height(34).borderRadius(12).backgroundColor(tint(this.dark))
    }.width(64).height(44).padding(0).borderRadius(12).backgroundColor(Color.Transparent)
      .accessibilityText(this.w.quotaBusy ? '正在刷新额度' : '刷新额度')
      .enabled(this.w.connected() && !this.w.quotaBusy)
      .onClick(() => { this.w.readQuota(); })
  }
}

// 只在真实百分比变化时替换数字；动画期间直接展示新值，不生成介于两次回执
// 之间的虚构读数。旧值立即离场，避免两个百分比交叠或读屏重复播报。
@Component
export struct QuotaValue {
  @Prop value: number;
  @Prop prefix: string = '';
  @Prop colorValue: string;
  @Prop ring: boolean = false;

  build() {
    Stack() {
      ForEach([this.value], (amount: number) => {
        Text(this.ring ? amount.toString() : this.prefix + amount + '%')
          .fontSize(uiText(this.ring ? 13 : 14)).fontWeight(600).letterSpacing(this.ring ? 0 : 0.25)
          .lineHeight(this.ring ? uiText(13) * 1.2 : uiText(14) * 1.4)
          .maxFontScale(this.ring ? 1 : 2).fontColor(this.colorValue)
          .transition(TransitionEffect.asymmetric(TransitionEffect.opacity(0.55), TransitionEffect.IDENTITY)
            .animation({ duration: 180, curve: Curve.EaseOut }))
      }, (amount: number) => amount.toString())
    }
  }
}

// 不依赖预览器或设备的英语地区设置，所有额度时间与聊天页统一为本地时区。
function localDate(seconds: number): string {
  const date = new Date(seconds * 1000);
  const year = date.getFullYear() === new Date().getFullYear() ? '' : date.getFullYear() + ' 年 ';
  return year + (date.getMonth() + 1) + ' 月 ' + date.getDate() + ' 日 ' +
    date.getHours().toString().padStart(2, '0') + ':' + date.getMinutes().toString().padStart(2, '0');
}

// 条目身份与剩余量分开，成功刷新时沿用原进度条，让系统在前后读数之间平滑过渡。
@Component
struct QuotaWindow {
  @Prop item: Data;
  @Prop dark: boolean = false;

  private name(): string {
    const minutes = num(this.item,'windowDurationMins');
    const duration = minutes === 10080 ? '每周' : minutes > 0 && minutes % 60 === 0 ?
      (minutes / 60) + ' 小时' : minutes > 0 ? minutes + ' 分钟' : '';
    return (str(this.item, 'limitName') || str(this.item, 'limitId') || 'Codex') + (duration ? ' · ' + duration : '');
  }

  build() {
    Column({ space: 7 }) {
      Row({ space: 12 }) {
        Text(this.name()).fontSize(uiText(14)).lineHeight(uiText(14) * 1.4).letterSpacing(0.25).fontColor(ink(this.dark)).layoutWeight(1)
          .maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
        if (quotaPercent(this.item) >= 0) {
          QuotaValue({ value: quotaPercent(this.item), prefix: '剩余 ',
            colorValue: quotaPercent(this.item) <= 10 ? bad(this.dark) : ink(this.dark) })
        } else { Text('暂不可用').fontSize(uiText(13)).lineHeight(uiText(13) * 1.4).letterSpacing(0.25).fontColor(muted(this.dark)) }
      }.width('100%')
      if (quotaPercent(this.item) >= 0) {
        Progress({ value: quotaPercent(this.item), total: 100, type: ProgressType.Linear })
          .style({ enableSmoothEffect: true }).width('100%')
          .color(quotaPercent(this.item) <= 10 ? bad(this.dark) : accent(this.dark))
          .backgroundColor(tint(this.dark))
      }
      if (num(this.item, 'resetsAt') > 0 && num(this.item, 'resetsAt') <= 8640000000000) {
        Text(num(this.item, 'resetsAt') * 1000 <= Date.now() ? '已到重置时间，等待主机更新' :
          localDate(num(this.item, 'resetsAt')) + ' 重置').fontSize(uiText(12)).lineHeight(uiText(12) * 1.4).letterSpacing(0.25).fontColor(muted(this.dark))
      }
    }.width('100%').alignItems(HorizontalAlign.Start).padding({ top: 6, bottom: 9 })
  }
}

// 额度只读。主机可能仅提供重置卡数量，也可能返回完整列表；缺失项不当作零。
// 支持多个独立额度桶，避免把周额度和五小时额度错误合并为同一个百分比。
@Component
export struct Quota {
  @ObjectLink w: Workbench;
  @Prop dark: boolean = false;
  @State private showCards: boolean = false;

  private windows(): Data[] {
    const weekly = obj(this.w.quota, 'weekly');
    const all = rows(this.w.quota, 'windows');
    if (quotaPercent(weekly) < 0) return all;
    return [weekly].concat(all.filter((item: Data) => str(item,'limitId') !== str(weekly,'limitId') ||
      num(item,'windowDurationMins') !== num(weekly,'windowDurationMins')));
  }

  private cards(): Data { return obj(this.w.quota,'resetCredits'); }
  private credits(): string {
    const value = obj(this.w.quota, 'credits');
    return flag(value, 'unlimited') ? '不限量' : str(value, 'balance');
  }

  build() {
    Column({ space: 8 }) {
      Row({ space: 8 }) {
        Text('账户额度').fontColor(ink(this.dark)).fontSize(uiText(17)).lineHeight(uiText(17) * 1.4).letterSpacing(0.25).fontWeight(FontWeight.Bold)
        if (str(this.w.quota, 'planType')) {
          Text(str(this.w.quota, 'planType')).fontSize(uiText(12)).lineHeight(uiText(12) * 1.4).letterSpacing(0.25).fontColor(accent(this.dark))
            .flexShrink(1).maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
            .padding({ left: 8, right: 8, top: 3, bottom: 3 }).backgroundColor(tint(this.dark)).borderRadius(7)
        }
        // 状态只出现在原有标题行。重试前后各额度窗口及重置卡不会上下跳动。
        if (this.w.quotaStale) {
          Blank()
          Text('暂未更新').fontSize(uiText(13)).lineHeight(uiText(13) * 1.4).letterSpacing(0.25).fontColor(bad(this.dark)).accessibilityText('刷新失败，显示上次读数')
        }
      }.width('100%')
      // 主机能返回带有空数组的合法响应。没有任何可展示数值时给出说明，
      // 避免标题下面一片空白，也不能把未提供额度误报成已耗尽。
      if (!this.windows().length && num(this.cards(), 'availableCount', -1) < 0 && !this.credits()) {
        Text(this.w.quotaError || (this.w.quotaBusy ? '正在读取额度…' :
          (this.w.connected() ? '主机暂未提供额度信息。' : '连接 Codex 后可查看可用额度。')))
          .fontSize(uiText(13)).lineHeight(uiText(13) * 1.4).letterSpacing(0.25).fontColor(muted(this.dark))
      }
      ForEach(this.windows(), (entry: Data, index: number) => {
        QuotaWindow({ item: this.windows()[index], dark: this.dark })
      }, (item: Data, index: number) => str(item, 'limitId') + '/' + num(item, 'windowDurationMins') + '/' + index)
      if (num(this.cards(), 'availableCount', -1) >= 0) {
        Row({ space: 8 }) {
          Text('重置卡').fontSize(uiText(14)).lineHeight(uiText(14) * 1.4).letterSpacing(0.25).fontColor(ink(this.dark))
          Blank()
          Text('可用 ' + num(this.cards(),'availableCount') + ' 张').fontSize(uiText(14)).lineHeight(uiText(14) * 1.4).letterSpacing(0.25).fontColor(muted(this.dark))
          if (rows(this.cards(),'credits').length) {
            Glyph({ icon: this.showCards ? $r('app.media.ic_up') : $r('app.media.ic_down'),
              colorValue: muted(this.dark), side: 15 })
          }
        }.width('100%').constraintSize({ minHeight: 44 }).onClick(() => { this.showCards = !this.showCards; })
        if (this.showCards) {
          ForEach(rows(this.cards(), 'credits'), (card: Data) => {
            Column({ space: 5 }) {
              Text(str(card,'title') || '额度重置卡').fontSize(uiText(14)).lineHeight(uiText(14) * 1.4).letterSpacing(0.25).fontColor(ink(this.dark))
              Text(str(card,'status') === 'available' ? '可用' : str(card,'status') === 'redeeming' ?
                '使用中' : str(card,'status') === 'redeemed' ? '已使用' : '状态未知')
                .fontSize(uiText(13)).lineHeight(uiText(13) * 1.4).letterSpacing(0.25).fontColor(accent(this.dark))
              if (str(card,'description')) {
                Text(str(card,'description')).fontSize(uiText(13)).lineHeight(uiText(13) * 1.4).letterSpacing(0.25).fontColor(muted(this.dark))
              }
              if (num(card,'expiresAt')) {
                Text(localDate(num(card,'expiresAt')) + ' 到期')
                  .fontSize(uiText(12)).lineHeight(uiText(12) * 1.4).letterSpacing(0.25).fontColor(muted(this.dark))
              }
            }.padding(12).alignItems(HorizontalAlign.Start).width('100%').backgroundColor(fill(this.dark)).borderRadius(12)
          }, (card: Data, index: number) => JSON.stringify(card) + index)
        }
      }
      if (this.credits()) {
        Text('额外积分  ·  ' + this.credits()).fontSize(uiText(14)).lineHeight(uiText(14) * 1.4).letterSpacing(0.25).fontColor(muted(this.dark))
      }
    }.alignItems(HorizontalAlign.Start).width('100%')
  }
}
