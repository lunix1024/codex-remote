#!/usr/bin/env node
// 一次转换、多页独立执行。每次使用全新目录，旧截图不会被误判为本次编译成功。
const { project } = require('./config.cjs')
const { compile } = require('./build.cjs')
const { sample, pages } = require('./samples.cjs')
const { capture } = require('./capture.cjs')

async function main() {
  const args = process.argv.slice(2)
  const compileOnly = args.includes('--compile-only')
  const labels = args.filter(value => value !== '--compile-only')
  if (labels.length === 0) labels.push('login', 'home', 'home-dark', 'chat', 'dot', 'approval', 'question', 'new', 'tablet')
  if (!labels.every(label => Object.hasOwn(pages, label.replace(/-dark$/, '')))) {
    throw new Error('可选页面为 ' + Object.keys(pages).join('、') + '，加 -dark 可预览深色。')
  }
  if (process.platform !== 'darwin' || typeof WebSocket !== 'function') {
    throw new Error('当前工具适配 macOS 和 Node.js 22.13 及以上。')
  }
  const context = project()
  console.log('离线预览输出目录 ' + context.work)
  const { modules, render, asset, compileModules } = compile(context)
  if (compileOnly) compileModules()
  for (const label of labels) {
    render(sample(modules, label))
    if (!compileOnly) await capture(context.sdk, context.work, asset, label)
  }
  if (compileOnly) console.log('预览入口 ABC 编译完成，未启动预览器。')
}
main().catch(error => { console.error(error); process.exitCode = 1 })
