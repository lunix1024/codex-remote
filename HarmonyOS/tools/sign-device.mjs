// 对已打包的 Debug HAP 做设备签名。调试材料留在本机，工程和构建日志不记录
// 口令、证书内容和设备标识。此脚本不会注册开发者账号、改包名或操作连接的手机。
import { execFileSync } from 'node:child_process'
import { createHash, X509Certificate } from 'node:crypto'
import { copyFileSync, mkdirSync, mkdtempSync, readFileSync, renameSync, rmSync, writeFileSync } from 'node:fs'
import { homedir } from 'node:os'
import { basename, join, resolve } from 'node:path'
import { fileURLToPath } from 'node:url'

process.umask(0o077)
const root = fileURLToPath(new URL('../', import.meta.url))
const { app } = JSON.parse(readFileSync(join(root, 'AppScope/app.json5'), 'utf8'))
const bundle = 'dev.codexremote.client'
const alias = 'codexremote_debug'
const home = join(homedir(), '.local/share/harmonyos')
const dir = join(home, 'signing', bundle)
const sdk = process.env.DEVECO_SDK_HOME || join(process.env.DEVECO_HOME || join(home, 'command-line-tools'), 'sdk')
const jar = join(sdk, 'default/openharmony/toolchains/lib/hap-sign-tool.jar')
const cert = join(dir, 'debug.cer')
const profile = join(dir, 'debug.p7b')
const key = join(dir, 'debug.p12')
const work = mkdtempSync(join(dir, 'verify-'))

function requireThat(condition, message) {
  if (!condition) throw new Error(message)
}

// JDK 17 支持从标准输入解析参数文件，避免把口令放进进程列表、临时文件或异常。
// 签名工具可能在错误输出中附带参数或 Profile，只向终端报告具体失败阶段。
function runTool(action, ...args) {
  const lines = ['-XX:-UsePerfData', '-jar', jar, action, ...args].map(arg => JSON.stringify(arg))
  try {
    execFileSync('java', ['@/dev/stdin'], {
      input: lines.join('\n') + '\n', cwd: work, stdio: ['pipe', 'pipe', 'pipe']
    })
  } catch {
    throw new Error('华为签名工具 ' + action + ' 失败，请核对 SDK、证书、描述文件及本机密钥是否匹配。')
  }
}

function member(hap, name) {
  return execFileSync('unzip', ['-p', hap, name], { maxBuffer: 64 * 1024 * 1024 })
}

// 开发者中心下载的 .cer 是一整条 PEM 证书链，第一张可能是根证书。
// 只选择唯一的非 CA 证书，以原始 DER 比较，避免链顺序和换行差异误判。
function signingCertificate(bytes) {
  const blocks = bytes.toString('utf8').match(/-----BEGIN CERTIFICATE-----[\s\S]*?-----END CERTIFICATE-----/g)
  const leaves = (blocks ?? [bytes]).map(block => new X509Certificate(block)).filter(item => !item.ca)
  requireThat(leaves.length === 1, '证书链中未找到唯一的应用调试证书。')
  return leaves[0]
}

// 不同工具版本的 verify-profile 可能直接输出 Profile，也可能放在结果对象的
// 字符串字段中。只接收同时具有应用信息和设备信息的对象，不猜测设备列表。
function profileBody(data) {
  if (typeof data === 'string' && data.trim().startsWith('{')) return profileBody(JSON.parse(data))
  if (!data || typeof data !== 'object') return undefined
  if (data['bundle-info'] && data['debug-info']) return data
  for (const value of Object.values(data)) {
    const result = profileBody(value)
    if (result) return result
  }
}

try {
  requireThat(app.bundleName === bundle && /^[0-9][0-9a-zA-Z.+_-]*$/.test(app.versionName),
    '工程包名或版本与本机签名配置不符。')
  const out = resolve(root, '../dist/HarmonyOS-' + app.versionName)
  const name = 'codex-remote-' + app.versionName + '-debug-'
  const input = join(out, name + 'unsigned.hap')
  const signed = join(work, 'signed.hap')
  // 调试 HAP 附带设备白名单，单独放置，避免归档通用构建产物时误把它一起分发。
  const deviceOut = join(out, 'device')
  const target = join(deviceOut, name + 'signed.hap')
  const metadata = JSON.parse(member(input, 'module.json')).app
  requireThat(metadata.debug === true && metadata.bundleName === bundle &&
    metadata.versionName === app.versionName && metadata.versionCode === app.versionCode,
    '请先运行 ./build.sh all，生成与当前应用一致的未签名调试包。')
  // HarmonyOS 完整版本值的末三位为 API 级别，例如 50005017 对应 API 17。
  const min = metadata.minAPIVersion % 1000
  requireThat(Number.isInteger(min) && min > 0, '无法读取最低 API 版本。')
  console.log('调试包检查通过', bundle, metadata.versionName, 'API', min)

  const result = join(work, 'profile.json')
  const localCert = signingCertificate(readFileSync(cert))
  console.log('本机调试证书到期时间', localCert.validTo)
  requireThat(readFileSync(profile).length > 0, '调试 Profile 文件为空。')
  runTool('verify-profile', '-inFile', profile, '-outFile', result)
  // 有些工具版本在退出码为零时仍可能通过结果字段报告签名无效，
  // 不能因为报告中保留了可解析的应用元数据就继续签名。
  const report = JSON.parse(readFileSync(result, 'utf8'))
  requireThat(report.verifiedPassed !== false && report.isVerifiedPassed !== false,
    '华为工具报告调试 Profile 的签名无效。')
  const body = profileBody(report)
  requireThat(body?.type === 'debug' && body['bundle-info']['bundle-name'] === bundle,
    '调试 Profile 与本应用不匹配。')
  const now = Date.now() / 1000
  requireThat(body.validity?.['not-before'] <= now && body.validity?.['not-after'] > now &&
    Date.parse(localCert.validFrom) <= Date.now() && Date.parse(localCert.validTo) > Date.now(),
    '证书或 Profile 不在有效期内。')
  const devices = body['debug-info']['device-ids']
  requireThat(Array.isArray(devices) && devices.length > 0, 'Profile 中没有已登记的调试设备。')
  const expected = readFileSync(join(dir, 'device.udid'), 'utf8').trim().toUpperCase()
  requireThat(expected && devices.some(id => id.toUpperCase() === expected), 'Profile 未包含目标手机。')
  const embeddedCert = signingCertificate(Buffer.from(body['bundle-info']['development-certificate']))
  requireThat(embeddedCert.raw.equals(localCert.raw), 'Profile 绑定的调试证书与本机证书不一致。')

  const password = execFileSync('/usr/bin/security', ['find-generic-password', '-a', alias,
    '-s', bundle + '.harmonyos.debug', '-w'], { encoding: 'utf8', stdio: ['ignore', 'pipe', 'pipe'] }).trim()
  requireThat(password.length > 0, '未取得本机签名密钥口令。')
  runTool('sign-app', '-mode', 'localSign', '-keyAlias', alias, '-signAlg', 'SHA256withECDSA',
    '-keystoreFile', key, '-keyPwd', password, '-keystorePwd', password,
    '-appCertFile', cert, '-profileFile', profile, '-inFile', input, '-outFile', signed,
    '-compatibleVersion', String(min), '-signCode', '1')

  // 验签成功后再交付。核对导出的证书、Profile 和应用字节码，保留未签名原件。
  const chain = join(work, 'verified.cer')
  const provision = join(work, 'verified.p7b')
  runTool('verify-app', '-inFile', signed, '-outCertChain', chain, '-outProfile', provision)
  requireThat(signingCertificate(readFileSync(chain)).raw.equals(localCert.raw) &&
    readFileSync(provision).equals(readFileSync(profile)), '包内签名材料与预期不符。')
  for (const file of ['module.json', 'ets/modules.abc', 'resources.index']) {
    requireThat(member(input, file).equals(member(signed, file)), '签名前后应用内容不同。')
  }
  const digest = createHash('sha256').update(readFileSync(signed)).digest('hex')
  mkdirSync(deviceOut, { recursive: true, mode: 0o700 })
  const pending = join(deviceOut, '.' + basename(target) + '.' + process.pid)
  copyFileSync(signed, pending)
  renameSync(pending, target)
  writeFileSync(target + '.sha256', digest + '  ' + basename(target) + '\n')
  console.log('验签通过，已匹配目标设备。', target)
  console.log('Profile 到期时间', new Date(body.validity['not-after'] * 1000).toISOString())
} catch (error) {
  // 不回显系统工具的错误对象，避免其中包含原始参数、账号或设备信息。
  console.error(error.code === 'ENOENT' ? '缺少本地文件 ' + basename(error.path || '') :
    error.code || error instanceof SyntaxError ? '签名资料读取失败，请检查本机配置。' : error.message)
  process.exitCode = 1
} finally {
  rmSync(work, { recursive: true, force: true })
}
