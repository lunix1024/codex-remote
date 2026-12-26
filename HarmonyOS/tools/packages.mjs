// 从工程目录构建三种产物，分别保存并检查实际打包的元数据。
// 使用系统 unzip 按需读取归档，既不修改签名区，也不把未签名包改名为已签名。
import { execFileSync } from 'node:child_process'
import { createHash } from 'node:crypto'
import { copyFileSync, mkdirSync, mkdtempSync, readFileSync, readdirSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { basename, join, resolve } from 'node:path'
import { fileURLToPath } from 'node:url'
import assert from 'node:assert/strict'

const root = fileURLToPath(new URL('../', import.meta.url))
const work = mkdtempSync(join(tmpdir(), 'codex-remote-hap-'))
const output = []
let bundle = ''
let version = ''
let releaseCode

function readMember(file, entry) {
  return execFileSync('unzip', ['-p', file, entry], { maxBuffer: 64 * 1024 * 1024 })
}

function inspectLauncher(file, app, ability) {
  // 入口可覆盖应用图标。检查实际 HAP 的两处引用，防止桌面仍使用启动页的单张 mark。
  assert.equal(app.icon, '$media:app_layered_image')
  assert.equal(ability.icon, app.icon)
  assert.equal(ability.iconId, app.iconId)
  const media = 'resources/base/media/'
  const layers = JSON.parse(readMember(file, media + 'app_layered_image.json'))['layered-image']
  // restool 将源文件名替换成数字资源 ID。用本次编译的映射核对，避免前背景指到同一张图。
  const table = readFileSync(join(root, 'entry/build/default/intermediates/res/default/ResourceTable.txt'), 'utf8')
  const ids = new Map(Array.from(table.matchAll(/^media\s+(\w+)\s+(0x[\da-f]+)/gim), m => [m[1], Number(m[2])]))
  assert.equal(app.iconId, ids.get('app_layered_image'))
  let side
  for (const role of ['background', 'foreground']) {
    const key = 'launcher_' + role
    assert.equal(layers[role], '$media:' + ids.get(key))
    // 工程原稿由 project.test.mjs 检查为 1024²。HarmonyOS 6 的资源编译器会把
    // 桌面图标缩放到 512²，两层必须等大，其他图片或非正方形资源不能混进来。
    const png = readMember(file, media + key + '.png')
    assert.equal(png.subarray(0, 8).toString('hex'), '89504e470d0a1a0a')
    side ??= png.readUInt32BE(16)
    assert.ok(side === 512 || side === 1024, '桌面图标尺寸异常')
    assert.equal(png.readUInt32BE(16), side)
    assert.equal(png.readUInt32BE(20), side)
    if (role === 'foreground') assert.equal(png[25], 6, '桌面图标前景丢失透明通道')
  }
}

function inspectHap(file, mode) {
  const { app, module } = JSON.parse(readMember(file, 'module.json').toString('utf8'))
  assert.equal(app.compileSdkType, 'HarmonyOS')
  assert.equal(app.buildMode, mode)
  assert.equal(app.debug, mode === 'debug')
  assert.equal(module.type, 'entry')
  assert.equal(module.mainElement, 'EntryAbility')
  const entry = module.abilities.find(a => a.name === module.mainElement)
  assert.ok(entry)
  inspectLauncher(file, app, entry)
  assert.ok(readMember(file, 'resources.index').length > 0, '缺少资源索引')
  const code = readMember(file, 'ets/modules.abc')
  assert.ok(code.length > 0, '缺少 ArkTS 字节码')
  if (!bundle) {
    bundle = app.bundleName
    version = app.versionName
    assert.match(version, /^[0-9][0-9a-zA-Z.+_-]*$/)
  }
  assert.equal(app.bundleName, bundle)
  assert.equal(app.versionName, version)
  if (mode === 'release') {
    // APP 封装时允许重新格式化 pack.info，但必须交付同一份 Release 字节码。
    const digest = createHash('sha256').update(code).digest('hex')
    if (releaseCode) assert.equal(digest, releaseCode, 'APP 里的主模块与独立发布包不一致')
    releaseCode = digest
  }
}

try {
  for (const task of ['debug', 'release', 'app']) {
    execFileSync(join(root, 'build.sh'), [task], { cwd: root, stdio: 'inherit' })
    const isApp = task === 'app'
    const dir = join(root, isApp ? 'build/outputs/default' : 'entry/build/default/outputs/default')
    const ext = isApp ? '.app' : '.hap'
    const mode = isApp ? 'release' : task
    const files = readdirSync(dir).filter(f => f.endsWith(ext))
    assert.ok(files.length, '构建成功但没有找到产物 ' + dir)
    for (const name of files) {
      const artifact = join(dir, name)
      execFileSync('unzip', ['-tq', artifact])
      if (isApp) {
        const inner = join(work, 'entry.hap')
        writeFileSync(inner, readMember(artifact, 'entry-default.hap'))
        inspectHap(inner, 'release')
      } else {
        inspectHap(artifact, mode)
      }
      const suffix = name.match(/-(unsigned|signed)\.(?:hap|app)$/)?.[1]
      assert.ok(suffix, '未知签名标记，保留原始文件 ' + name)
      const staged = join(work, 'codex-remote-' + version + '-' + mode + '-' + suffix + ext)
      assert.ok(!output.includes(staged), '同名产物 ' + name)
      copyFileSync(artifact, staged)
      output.push(staged)
    }
  }
  // 所有检查通过后再复制到持久目录，单次失败不会污染上次通过检查的包。
  const dest = resolve(root, '../dist/HarmonyOS-' + version)
  mkdirSync(dest, { recursive: true })
  const checksums = []
  for (const staged of output) {
    const file = join(dest, basename(staged))
    copyFileSync(staged, file)
    checksums.push(createHash('sha256').update(readFileSync(file)).digest('hex') + '  ' + basename(file))
    console.log(file)
  }
  writeFileSync(join(dest, 'SHA256SUMS'), checksums.join('\n') + '\n')
} finally {
  // 仅回收 mkdtemp 本次新建的目录，保留 Hvigor 原始输出与用户自有签名材料。
  rmSync(work, { recursive: true, force: true })
}
