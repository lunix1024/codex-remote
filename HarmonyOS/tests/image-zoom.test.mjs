// 直接运行附件页的手势计算。坐标与 ArkUI 一致，以固定视口左上角为原点。
import test from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { stripTypeScriptTypes } from 'node:module'

const source = readFileSync(new URL('../entry/src/main/ets/files/ImageZoom.ets', import.meta.url), 'utf8')
const { ImageZoom } = await import('data:text/javascript;base64,' +
  Buffer.from(stripTypeScriptTypes(source)).toString('base64'))

function viewer() {
  const view = new ImageZoom()
  view.resize(360, 600)
  view.image(720, 360)
  return view
}

const point = (id, x, y = 300) => ({ id, x, y })
const transform = view => [view.scale, view.x, view.y]

test('双指放大保持偏左焦点，交换手指顺序和移动中点不跳动', () => {
  const view = viewer()
  view.update([point(0, 60), point(1, 120)])
  view.update([point(1, 150), point(0, 30)])
  assert.deepEqual(transform(view), [2, 90, 0])
  assert.equal(180 + (90 - 180) * view.scale + view.x, 90)
  view.update([point(0, 50), point(1, 170)])
  assert.deepEqual(transform(view), [2, 110, 0])
  view.update([point(0, 100), point(1, 120)])
  assert.deepEqual(transform(view), [1, 0, 0])
})

test('两指交替上报单个触点时，另一指的位置保持不动，倍率连续变化', () => {
  const view = viewer()
  view.update([point(0, 60)])
  view.update([point(1, 120)])
  for (let step = 1; step <= 10; step++) {
    view.update([point(0, 60 - 3 * step)])
    assert.ok(Math.abs(view.scale - (1 + step / 10 - 0.05)) < 1e-6)
    view.update([point(1, 120 + 3 * step)])
    assert.ok(Math.abs(view.scale - (1 + step / 10)) < 1e-6)
  }
  assert.ok(Math.abs(view.x - 90) < 1e-6)
  view.update([point(0, 30)], true)
  view.update([point(1, 150)], true)
  assert.ok(Math.abs(view.scale - 2) < 1e-6)
})

test('增减手指、取消或插入第三指只重建基准，余下一指可接着拖', () => {
  const view = viewer()
  view.update([point(0, 120)])
  view.update([point(0, 120), point(1, 240)])
  view.update([point(0, 60), point(1, 300)])
  view.update([point(0, 60)], true)
  assert.deepEqual(transform(view), [2, 0, 0])
  view.update([point(1, 260, 400)])
  assert.deepEqual(transform(view), [2, -40, 0])
  view.update([point(2, 50), point(1, 260), point(3, 180)])
  view.update([point(2, 50), point(3, 180)], true)
  view.end()
  view.update([point(1, 320)])
  assert.deepEqual(transform(view), [2, -40, 0])
})

test('按真实图像限制拖动，双击切换适屏，原图切换沿用已有视口', () => {
  const view = viewer()
  view.doubleTap(90, 250)
  assert.deepEqual(transform(view), [2.5, 135, 0])
  view.update([point(0, 0, 0)])
  view.update([point(0, 360, 600)])
  assert.deepEqual(transform(view), [2.5, 270, 0])
  view.doubleTap(60, 100)
  assert.deepEqual(transform(view), [1, 0, 0])
  view.reset()
  view.image(300, 1800)
  view.doubleTap(80, 200)
  assert.deepEqual(transform(view), [2.5, 0, 150])
  view.resize(600, 360)
  view.update([point(0, 200, 0)])
  view.update([point(0, 200, 360)])
  assert.deepEqual(transform(view), [2.5, 0, 270])
})

test('只在松开两指时消除适屏附近的残余倍率和偏移', () => {
  const view = viewer()
  view.update([point(0, 50), point(1, 150)])
  view.update([point(0, 0), point(1, 200)])
  view.update([point(0, 45), point(1, 150)])
  assert.equal(view.scale, 1.05)
  view.update([point(1, 150)], true)
  assert.deepEqual(transform(view), [1, 0, 0])
})

test('两指重合时不除零，最大六倍，反向收拢立即生效', () => {
  const view = viewer()
  view.update([point(0, 180), point(1, 180)])
  view.update([point(0, 170), point(1, 190)])
  view.update([point(0, 30), point(1, 330)])
  assert.deepEqual(transform(view), [6, 0, 0])
  view.update([point(0, 105), point(1, 255)])
  assert.deepEqual(transform(view), [3, 0, 0])
})
