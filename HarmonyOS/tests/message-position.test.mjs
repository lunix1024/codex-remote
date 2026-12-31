// 直接运行手机的定位逻辑，只替换 ArkUI 的滚动执行器。记录每一次定位，
// 确保长会话进入时不会按中间位置逐帧滚动，也没有默认动画或等待计时器。
import test from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { stripTypeScriptTypes } from 'node:module'

const source = readFileSync(new URL('../entry/src/main/ets/services/MessagePosition.ets', import.meta.url), 'utf8')
class Scroller {
  offset = 0
  calls = []
  currentOffset() { return { xOffset: 0, yOffset: this.offset } }
  scrollTo(options) {
    assert.equal(options.animation, false)
    assert.equal(options.xOffset, 0)
    this.offset = options.yOffset
    this.calls.push(options.yOffset)
  }
}
const MessagePosition = new Function('Scroller', 'ScrollState', 'ScrollSource',
  stripTypeScriptTypes(source.replace('export class', 'class')) + '\nreturn MessagePosition'
)(Scroller, { Idle: 'idle' }, { SCROLLER: 'program', EDGE_EFFECT: 'edge' })

test('长会话首屏直接跳过历史，内容与视口的测量顺序不影响结果', () => {
  for (const contentFirst of [true, false]) {
    const view = new MessagePosition()
    assert.equal(view.measure(0, false), false)
    assert.equal(view.measure(contentFirst ? 36000 : 620, contentFirst), false)
    assert.deepEqual(view.scroll.calls, [])
    assert.equal(view.measure(contentFirst ? 620 : 36000, !contentFirst), true)
    assert.deepEqual(view.scroll.calls, [35380])
    view.measure(340, false)
    assert.equal(view.scroll.offset, 35660)
    view.measure(240, true)
    assert.equal(view.scroll.offset, 0)
  }
})

test('主动上翻后消息增量和键盘伸缩不带动阅读位置，回到末尾才继续跟随', () => {
  const view = new MessagePosition()
  view.measure(500, false)
  view.measure(3200, true)
  assert.equal(view.reading(-50, 'scroll', 'program'), false)
  assert.equal(view.reading(-50, 'scroll', 'edge'), false)
  assert.equal(view.reading(-0.5, 'scroll', 'drag'), true)
  view.measure(3500, true)
  view.measure(390, false)
  assert.deepEqual(view.scroll.calls, [2700])
  view.latest()
  assert.equal(view.scroll.offset, 3110)
  view.reading(-10, 'scroll', 'drag')
  view.reachedEnd()
  view.measure(3610, true)
  assert.equal(view.scroll.offset, 3220)
})

test('短对话拖动回弹、长对话从越界位置回拉时，只有翻入历史才暂停跟随', () => {
  const view = new MessagePosition()
  view.measure(500, false)
  view.measure(200, true)
  // 短对话虽无历史可翻，原生弹簧仍会先收到手指拖动事件，再收到回弹动画事件。
  assert.equal(view.reading(-24, 'scroll', 'drag'), false)
  assert.equal(view.reading(-6, 'fling', 'edge'), false)
  view.measure(650, true)
  assert.equal(view.scroll.offset, 150)

  // 从底部多拖出 20vp，再手动往回拉。回到末尾之前不应亮起「回到最新消息」。
  view.scroll.offset = 170
  assert.equal(view.reading(-20, 'scroll', 'drag'), false)
  view.measure(700, true)
  assert.equal(view.scroll.offset, 200)
  view.scroll.offset = 210
  assert.equal(view.reading(-12, 'scroll', 'drag'), true)
  view.measure(730, true)
  assert.equal(view.scroll.offset, 210)
})

test('只有加载更早的消息并实际插到头部才补偿高度，失败时不扰动后续阅读', () => {
  const view = new MessagePosition()
  view.measure(500, false)
  view.measure(900, true, 'first')
  view.scroll.offset = 8
  view.beforeHistory('first')
  view.measure(980, true, 'first')
  view.afterHistory('old')
  assert.equal(view.scroll.offset, 8)
  view.measure(1980, true, 'old')
  assert.equal(view.scroll.offset, 1008)
  view.beforeHistory('old')
  view.afterHistory('old')
  view.measure(2090, true, 'other')
  assert.equal(view.scroll.offset, 1008)
})

test('目录跳转和恢复会限制偏移，最新消息到来时仍留在目标位置', () => {
  const view = new MessagePosition()
  view.measure(500, false)
  view.measure(2400, true)
  view.seek(-20)
  assert.equal(view.scroll.offset, 0)
  view.seek(3200)
  assert.equal(view.scroll.offset, 1900)
  view.seek(750)
  view.measure(2900, true)
  view.measure(420, false)
  assert.equal(view.scroll.offset, 750)
  view.latest()
  assert.equal(view.scroll.offset, 2480)
})
