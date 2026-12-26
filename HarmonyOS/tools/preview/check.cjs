#!/usr/bin/env node
// 检查入口仅解析项目 .ets 源文件。默认保留 SDK 缺包错误，任何辅助类型都需要显式开启。
const fs = require('node:fs')
const path = require('node:path')
const { project, ets } = require('./config.cjs')

try {
  const args = process.argv.slice(2)
  if (args.some(value => value !== '--with-hms-types')) throw new Error('可选参数为 --with-hms-types。')
  const { files, work, config, checker } = project()
  const count = files.length
  if (args.includes('--with-hms-types')) {
    const extra = path.join(work, 'hms-approx.d.ts')
    fs.copyFileSync(path.join(__dirname, 'hms-approx.d.ts.txt'), extra)
    files.push(extra)
    console.warn('RemoteCommunicationKit、ScanKit 使用本地近似声明，未验证这两个包的真实 SDK 接口。')
  }
  // 使用 SDK 的独立检查入口，转发所有错误和警告。错误不可仅写日志而返回成功。
  let errors = 0
  let warnings = 0
  const trim = message => String(message).replaceAll(ets + '/', '').replace(/\x1b\[\d+m/g, '').trim()
  const logger = {
    error(message) { errors++; console.error(trim(message)) },
    warn(message) { warnings++; console.warn(trim(message)) },
    info(message) { console.log(trim(message)) },
    debug() {}
  }
  checker.etsStandaloneChecker(files, logger, config)
  console.log('OpenHarmony API 20 / ArkTS 1.1，已检查 ' + count + ' 个源文件，错误 ' + errors + '，警告 ' + warnings)
  if (errors > 0) process.exitCode = 1
} catch (error) {
  console.error(error)
  process.exitCode = 2
}
