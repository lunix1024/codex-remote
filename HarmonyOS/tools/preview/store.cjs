#!/usr/bin/env node
// 用现有 ArkUI 离线样例生成华为应用市场候选截图。只连接本机 SDK 的预览端口，
// 不连接已登记的手机或主机，也不从开发机的实际会话取材。
const assert = require('node:assert/strict')
const { execFileSync } = require('node:child_process')
const { copyFileSync, mkdirSync, statSync } = require('node:fs')
const { join } = require('node:path')
const { project } = require('./config.cjs')
const { compile } = require('./build.cjs')
const { sample } = require('./samples.cjs')
const { capture } = require('./capture.cjs')

// 使用与应用市场一致的物理分辨率。平板逻辑宽度超过 840vp，触发工作台分栏。
// 每种设备单独排列截图顺序，便于从目录中逐张选择，不混入调试用图片和日志。
const devices = [
  { name: 'phone', tablet: false, size: ['1080', '1920'], density: '420',
    scenes: ['home', 'plan', 'approval', 'preferences', 'prediction-dark', 'question', 'login'] },
  { name: 'tablet', tablet: true, size: ['1920', '1280'], density: '280',
    scenes: ['attachments', 'preferences', 'plan-dark', 'prediction'] }
]

function verifyImage(file, size, format, maxMB) {
  // macOS 自带的 sips 在这里仅读取文件属性，不缩放或裁剪预览结果。
  const details = execFileSync('sips', ['-g', 'pixelWidth', '-g', 'pixelHeight', '-g', 'format', file],
    { encoding: 'utf8' })
  assert.deepEqual([/pixelWidth: (\d+)/.exec(details)?.[1], /pixelHeight: (\d+)/.exec(details)?.[1]],
    size, '图片尺寸和目标设备不符 ' + file)
  assert.equal(/format: (\w+)/.exec(details)?.[1], format, '图片格式不符 ' + file)
  assert.ok(statSync(file).size <= maxMB * 1000000, '图片文件过大 ' + file)
}

async function main() {
  const icon = process.argv[2]
  if (icon) verifyImage(icon, ['1024', '1024'], 'png', 3)
  const ctx = project()
  const { modules, render, asset } = compile(ctx)
  const out = join(ctx.work, 'store')
  for (const device of devices) {
    const dir = join(out, device.name)
    mkdirSync(dir, { recursive: true })
    for (const [index, scene] of device.scenes.entries()) {
      const label = device.name + '-' + scene
      render(sample(modules, scene, device.tablet))
      await capture(ctx.sdk, ctx.work, asset, label, device)
      const file = join(ctx.work, label + '.jpg')
      verifyImage(file, device.size, 'jpeg', 5)
      copyFileSync(file, join(dir, String(index + 1).padStart(2, '0') + '-' + scene + '.jpg'))
    }
  }
  // 可传入项目既有的 1024px 品牌图标。仅复制显式指定的单个文件，
  // 不扫描构建目录，以免把证书、调试包或设备信息带进交付目录。
  if (icon) copyFileSync(icon, join(out, 'icon.png'))
  console.log('已校验应用市场候选素材 ' + out)
}

main().catch(error => { console.error(error); process.exitCode = 1 })
