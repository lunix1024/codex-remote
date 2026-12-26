// 这些检查只依赖工程源文件，能在没有 DevEco 的机器上发现漏交的图片、错误路径或
// 预览代码误进生产模块。正式 SDK 仍负责检查 JSON5 的全部字段、Kit、签名与打包。
import test from 'node:test'
import assert from 'node:assert/strict'
import { existsSync, readdirSync, readFileSync } from 'node:fs'
import { stripTypeScriptTypes } from 'node:module'
import { dirname, join, parse, resolve } from 'node:path'
import { fileURLToPath } from 'node:url'

const root = fileURLToPath(new URL('../', import.meta.url))
const main = join(root, 'entry/src/main')
const ets = join(main, 'ets')
const sources = readdirSync(ets, { recursive: true }).filter(name => name.endsWith('.ets'))
const read = file => readFileSync(file, 'utf8')
const config = read(join(main, 'module.json5'))

test('应用和桌面入口共用分层图标，两张高清图层分别为实色背景和透明前景', () => {
  const app = JSON.parse(read(join(root, 'AppScope/app.json5'))).app
  const entry = JSON.parse(config).module
  const ability = entry.abilities.find(item => item.name === entry.mainElement)
  assert.equal(ability.icon, app.icon)
  // 沿实际引用读取，避免只检查资源是否存在，漏掉入口退回旧版单张 mark 图片的情况。
  const media = (ref, ext) => {
    assert.match(ref, /^\$media:\w+$/)
    return join(root, 'AppScope/resources/base/media', ref.slice(7) + ext)
  }
  const layers = JSON.parse(read(media(app.icon, '.json')))['layered-image']
  for (const [name, type] of [['background', 2], ['foreground', 6]]) {
    const png = readFileSync(media(layers[name], '.png'))
    // PNG 的 IHDR 记录宽高和颜色类型。RGB 不带透明通道，RGBA 允许天线外侧透出背景。
    assert.equal(png.subarray(0, 8).toString('hex'), '89504e470d0a1a0a')
    assert.equal(png.readUInt32BE(16), 1024, name)
    assert.equal(png.readUInt32BE(20), 1024, name)
    assert.equal(png[25], type, name)
  }
})

test('全屏转场双向淡化，进入和退出都覆盖大屏所需时长', () => {
  // 直接执行 ArkTS 工厂，记录交给 ArkUI 的动画参数。中间帧和实际手势在模拟器验证。
  const source = read(join(ets, 'components/Motion.ets')).replace('export function', 'function')
  const effect = {
    opacity: value => ({ animation: options => ({ value, ...options }) }),
    asymmetric: (enter, leave) => [enter, leave]
  }
  const fade = new Function('TransitionEffect', 'Curve',
    stripTypeScriptTypes(source) + '\nreturn pageFade'
  )(effect, { EaseIn: 'in', EaseOut: 'out' })
  const [enter, leave] = fade()
  for (const transition of [enter, leave]) {
    assert.equal(transition.value, 0)
    assert.ok(transition.duration >= 300)
  }
  assert.equal(enter.curve, 'in')
  assert.equal(leave.curve, 'out')
})

test('会话、Dot 和问答的多行输入只限制显示高度，不截去后续文字', () => {
  // ArkUI 普通 TextArea 的单参数 maxLines 会裁掉超出的行。只检查编辑框本身，
  // 避免误判建议预览等仍然需要省略号的静态 Text；光标和键盘另在模拟器上验证。
  for (const page of ['Chat', 'DotPanel', 'RequestPanel']) {
    const source = read(join(ets, 'components', page + '.ets'))
    const editors = [...source.matchAll(/\bTextArea\(\{[\s\S]*?\.onChange\(/g)]
    assert.ok(editors.length, page + ' 未找到多行编辑框')
    for (const [editor] of editors) {
      assert.match(editor, /\.constraintSize\(\{[^}]*maxHeight:/, page)
      assert.doesNotMatch(editor, /\.maxLines\(/, page + ' 超出高度应随光标滚动')
    }
  }
})

test('Stage 入口和所有页面都在应用模块中，系统界面支持明暗启动背景', () => {
  const entry = config.match(/"srcEntry"\s*:\s*"([^"]+)"/)?.[1]
  assert.ok(entry)
  const ability = read(join(main, entry))
  const profile = config.match(/"pages"\s*:\s*"\$profile:([^"]+)"/)?.[1]
  const pages = JSON.parse(read(join(main, 'resources/base/profile/' + profile + '.json'))).src
  assert.ok(pages.length)
  assert.ok(ability.includes("loadContent('" + pages[0] + "'"))
  for (const page of pages) assert.match(read(join(ets, page + '.ets')), /@Entry\b/)
  for (const theme of ['base', 'dark']) {
    const palette = JSON.parse(read(join(main, 'resources', theme, 'element/color.json')))
    assert.ok(palette.color.some(c => config.includes('$color:' + c.name)))
  }
})

test('应用入口、品牌插图和所有 ArkUI 图标都能在模块或 AppScope 中找到', () => {
  const keys = new Set()
  for (const dir of [join(root, 'AppScope'), main]) {
    for (const file of readdirSync(join(dir, 'resources/base/media'))) keys.add(parse(file).name)
  }
  for (const file of [join(root, 'AppScope/app.json5'), join(main, 'module.json5'), ...sources.map(f => join(ets, f))]) {
    for (const match of read(file).matchAll(/(?:\$media:|app\.media\.)(\w+)/g)) {
      assert.ok(keys.has(match[1]), file + ' 缺少媒体资源 ' + match[1])
    }
  }
})

test('原生应用导入仅指向系统 Kit 或模块内部，不打入预览数据与测试替身', () => {
  assert.ok(sources.length > 0)
  for (const name of sources) {
    const file = join(ets, name)
    for (const match of read(file).matchAll(/\bfrom\s+['"]([^'"]+)['"]/g)) {
      if (match[1].startsWith('@kit.')) continue
      const target = resolve(dirname(file), match[1] + '.ets')
      assert.ok(target.startsWith(ets + '/') && existsSync(target), name + ' 导入异常 ' + match[1])
    }
  }
})
