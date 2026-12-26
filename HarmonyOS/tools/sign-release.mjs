// 只签本机已经构建好的发布归档。发布材料与设备调试材料完全分开，
// 本工具不申请证书，不上传应用，也不把证书、口令或 Profile 写入工程。
import { execFileSync } from 'node:child_process'
import { createHash, X509Certificate } from 'node:crypto'
import { copyFileSync, lstatSync, mkdirSync, mkdtempSync, readFileSync, renameSync, rmSync, writeFileSync } from 'node:fs'
import { homedir } from 'node:os'
import { basename, join, resolve } from 'node:path'
import { fileURLToPath } from 'node:url'

process.umask(0o077)
const root = fileURLToPath(new URL('../', import.meta.url))
const bundle = 'dev.codexremote.client'
const alias = 'codex-remote-release'
const home = join(homedir(), '.local/share/harmonyos')
const dir = join(home, 'signing', bundle)
const sdk = process.env.DEVECO_SDK_HOME || join(process.env.DEVECO_HOME || join(home, 'command-line-tools'), 'sdk')
const jar = join(sdk, 'default/openharmony/toolchains/lib/hap-sign-tool.jar')
const key = join(dir, 'release.p12')
const cert = join(dir, 'release.cer')
const profile = join(dir, 'release.p7b')

// 只显示由本工具提供的错误文案，系统异常和 SDK 输出可能含口令、路径或证书正文。
class ReleaseError extends Error {}
function requireThat(condition, message) {
  if (!condition) throw new ReleaseError(message)
}

function runTool(work, action, ...args) {
  // JDK 17 从标准输入读取参数文件，口令不经过 shell、进程参数列表或磁盘。
  const lines = ['-XX:-UsePerfData', '-jar', jar, action, ...args].map(arg => JSON.stringify(arg))
  try {
    execFileSync('java', ['@/dev/stdin'], {
      input: lines.join('\n') + '\n', cwd: work, stdio: ['pipe', 'pipe', 'pipe']
    })
  } catch {
    throw new ReleaseError('华为签名工具 ' + action + ' 失败，请核对 SDK、发布证书、Profile 和密钥。')
  }
}

function passwordFromKeychain() {
  try {
    // 只查当前发布别名。仅去掉命令附加的换行，保留口令首尾可能存在的空格。
    const password = execFileSync('/usr/bin/security', ['find-generic-password',
      '-a', alias, '-s', bundle + '.release', '-w'], {
      encoding: 'utf8', stdio: ['ignore', 'pipe', 'pipe']
    }).replace(/\r?\n$/, '')
    if (password && !/[\r\n\0]/.test(password)) return password
  } catch {
    // 取消钥匙串授权、找不到条目或口令格式错误时均停止，不回退到调试密钥。
  }
  throw new ReleaseError('无法从 macOS 钥匙串取得有效的发布密钥口令。')
}

function unzip(file, ...args) {
  try {
    return execFileSync('/usr/bin/unzip', args.length ? ['-p', file, ...args] : ['-Z1', file],
      { maxBuffer: 128 * 1024 * 1024, stdio: ['ignore', 'pipe', 'pipe'] })
  } catch {
    throw new ReleaseError('发布归档损坏、缺少必要条目或超出工具容量限制，请重新构建。')
  }
}

function inspectApp(file, app, work) {
  // 当前工程只有一个 entry 模块。额外模块、重复条目或新增元数据都需要先核对，
  // 防止仅检查第一个 HAP 就给未知内容签名。签名后也按相同清单逐项比对。
  const names = unzip(file).toString('utf8').trimEnd().split(/\r?\n/).sort()
  requireThat(names.join('\n') === 'entry-default.hap\npac.json\npack.info', '发布 APP 的归档结构与当前工程不符。')
  const pack = JSON.parse(unzip(file, 'pack.info').toString('utf8'))
  const summary = pack.summary?.app
  requireThat(summary?.bundleName === bundle && summary.version?.name === app.versionName &&
    summary.version.code === app.versionCode && pack.packages?.length === 1 &&
    pack.packages[0].name === 'entry-default', '发布 APP 的包名、版本或模块清单不匹配。')
  const hap = join(work, 'entry-default.hap')
  writeFileSync(hap, unzip(file, 'entry-default.hap'))
  const { app: meta, module } = JSON.parse(unzip(hap, 'module.json').toString('utf8'))
  requireThat(meta.bundleName === bundle && meta.versionName === app.versionName && meta.versionCode === app.versionCode &&
    meta.compileSdkType === 'HarmonyOS' && meta.buildMode === 'release' && meta.debug === false &&
    module.name === 'entry' && module.type === 'entry' && module.mainElement === 'EntryAbility' &&
    unzip(hap, 'ets/modules.abc').length > 0 && unzip(hap, 'resources.index').length > 0,
    '内嵌 HAP 不是当前工程的正式版，请先运行 ./build.sh all。')
  return names.map(name => createHash('sha256').update(unzip(file, name)).digest('hex'))
}

function signingCertificate(data) {
  // 华为证书链可能先列根证书。只比较唯一的应用叶证书，以 DER 内容为准。
  const blocks = data.toString('utf8').match(/-----BEGIN CERTIFICATE-----[\s\S]*?-----END CERTIFICATE-----/g)
  const leaves = (blocks ?? [data]).map(block => new X509Certificate(block)).filter(item => !item.ca)
  requireThat(leaves.length === 1, '未找到唯一的应用发布证书。')
  return leaves[0]
}

function checkReleaseProfile(work, localCert) {
  const reportPath = join(work, 'profile.json')
  runTool(work, 'verify-profile', '-inFile', profile, '-outFile', reportPath)
  // 部分 SDK 直接导出 Profile，另一些输出带有校验标志的结果对象。
  // 只接受直接正文或明确通过校验的包装结果，防止把错误详情误作有效材料。
  const report = JSON.parse(readFileSync(reportPath, 'utf8'))
  const passed = report.verifiedPassed ?? report.isVerifiedPassed
  requireThat(passed === true || (passed === undefined && report['bundle-info']),
    '华为工具未能确认发布 Profile 的签名。')
  const data = report['bundle-info'] ? report : report.content
  const body = typeof data === 'string' ? JSON.parse(data) : data
  const info = body?.['bundle-info']
  requireThat(body?.type === 'release' && body['app-distribution-type'] === 'app_gallery' &&
    info?.['bundle-name'] === bundle && !body['debug-info']?.['device-ids']?.length,
    '该 Profile 不适用于本应用的应用市场发布。')
  const now = Date.now()
  requireThat(body.validity?.['not-before'] <= now / 1000 && body.validity?.['not-after'] > now / 1000 &&
    Date.parse(localCert.validFrom) <= now && Date.parse(localCert.validTo) > now, '发布证书或 Profile 不在有效期内。')
  const pem = info['distribution-certificate']
  requireThat(typeof pem === 'string' && pem.length > 0, 'Profile 缺少绑定的发布证书。')
  const bound = signingCertificate(Buffer.from(pem, pem.includes('BEGIN CERTIFICATE') ? 'utf8' : 'base64'))
  requireThat(bound.raw.equals(localCert.raw), 'Profile 绑定的发布证书与本机证书不一致。')
}

function signRelease(work) {
  const { app } = JSON.parse(readFileSync(join(root, 'AppScope/app.json5'), 'utf8'))
  requireThat(app.bundleName === bundle && /^[0-9][0-9a-zA-Z.+_-]*$/.test(app.versionName) &&
    Number.isSafeInteger(app.versionCode) && app.versionCode > 0, '工程包名或版本与发布配置不符。')
  const out = resolve(root, '../dist/HarmonyOS-' + app.versionName)
  const name = 'codex-remote-' + app.versionName + '-release-'
  const input = join(work, 'unsigned.app')
  // 使用同一份临时副本做检查和签名，避免并行构建替换待签文件。
  copyFileSync(join(out, name + 'unsigned.app'), input)
  const before = inspectApp(input, app, work)
  for (const path of [jar, cert, profile, key]) {
    const stat = lstatSync(path)
    requireThat(stat.isFile() && stat.size > 0, '发布所需文件无效或为空，文件名 ' + basename(path))
  }
  const localCert = signingCertificate(readFileSync(cert))
  const provision = readFileSync(profile)
  checkReleaseProfile(work, localCert)

  // 与 Hvigor 的 PackageApp → SignApp 一致，签的是整个 .app 外层。
  // 内嵌 HAP 应保持构建时的字节内容，不使用设备调试签名或 HAP 专用参数。
  const signed = join(work, 'signed.app')
  const password = passwordFromKeychain()
  runTool(work, 'sign-app', '-mode', 'localSign', '-keyAlias', alias, '-signAlg', 'SHA256withECDSA',
    '-keystoreFile', key, '-keyPwd', password, '-keystorePwd', password,
    '-appCertFile', cert, '-profileFile', profile, '-inFile', input, '-outFile', signed)
  const chain = join(work, 'verified.cer')
  const verified = join(work, 'verified.p7b')
  runTool(work, 'verify-app', '-inFile', signed, '-outCertChain', chain, '-outProfile', verified)
  requireThat(signingCertificate(readFileSync(chain)).raw.equals(localCert.raw) &&
    readFileSync(verified).equals(provision), '发布包内的证书或 Profile 与预期不符。')
  const after = inspectApp(signed, app, work)
  requireThat(before.every((digest, i) => digest === after[i]), '签名前后的归档条目内容不一致。')

  // 包与摘要先在目标目录内暂存，避免跨卷移动或中途复制失败留下不完整的 APP。
  const dest = join(out, 'release')
  mkdirSync(dest, { recursive: true, mode: 0o700 })
  const stage = mkdtempSync(join(dest, '.staging-'))
  const target = join(dest, name + 'signed.app')
  try {
    const pending = join(stage, basename(target))
    copyFileSync(signed, pending)
    const digest = createHash('sha256').update(readFileSync(pending)).digest('hex')
    writeFileSync(pending + '.sha256', digest + '  ' + basename(target) + '\n')
    renameSync(pending, target)
    renameSync(pending + '.sha256', target + '.sha256')
  } finally {
    rmSync(stage, { recursive: true, force: true })
  }
  console.log('发布签名与归档校验通过', target)
}

let work
try {
  work = mkdtempSync(join(dir, 'verify-release-'))
  signRelease(work)
} catch (error) {
  console.error(error instanceof ReleaseError ? error.message :
    error.code === 'ENOENT' ? '缺少本地文件或目录 ' + basename(error.path || '') :
    '发布签名失败，请检查工程配置、归档、文件权限及发布材料格式。')
  process.exitCode = 1
} finally {
  if (work) rmSync(work, { recursive: true, force: true })
}
