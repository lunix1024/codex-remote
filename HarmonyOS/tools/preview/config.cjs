// SDK 和缓存均位于业务源目录之外，避免 IDE 将检查辅助声明或临时生成的入口编入应用。
const fs = require('node:fs')
const path = require('node:path')
const os = require('node:os')

const root = path.resolve(__dirname, '../..')
const entry = path.join(root, 'entry')
const main = path.join(entry, 'src/main')
const ets = path.join(main, 'ets')

function project() {
  const sdk = path.resolve(process.env.OHOS_SDK_HOME || path.join(os.homedir(), '.local/share/openharmony-sdk/20'))
  const loader = path.join(sdk, 'ets/build-tools/ets-loader')
  if (!fs.existsSync(path.join(loader, 'lib/ets_checker.js'))) {
    throw new Error('请将 OHOS_SDK_HOME 设置为包含 ets、toolchains 和 previewer 的 OpenHarmony API 20 目录。')
  }
  const base = path.join(root, '.preview')
  fs.mkdirSync(base, { recursive: true })
  const work = fs.mkdtempSync(path.join(base, 'run-'))
  const files = fs.readdirSync(ets, { recursive: true })
    .filter(name => name.endsWith('.ets')).map(name => path.join(ets, name))
  if (!files.length) throw new Error('未找到 ArkTS 源文件。')
  const moduleJson = path.join(main, 'module.json5')
  const config = {
    projectPath: ets, projectRootPath: root, modulePath: entry, aceModuleRoot: entry,
    aceModuleJsonPath: moduleJson, aceManifestPath: moduleJson, etsLoaderPath: loader,
    cachePath: path.join(work, 'cache'), buildPath: path.join(work, 'build'),
    compilerTypes: [], packageManagerType: 'ohpm', compatibleSdkVersion: 17,
    targetSdkVersion: 20, compileSdkVersion: 20, arkTSVersion: '1.1', moduleName: 'entry',
    compileMode: 'esmodule', resolveModulePaths: [entry, root], packageDir: 'oh_modules',
    packageJson: 'oh-package.json5', entryModuleName: 'entry'
  }
  fs.mkdirSync(config.cachePath)
  process.env.compileTool = 'rollup'
  const state = require(path.join(loader, 'main'))
  const checker = require(path.join(loader, 'lib/ets_checker'))
  state.partialUpdateConfig.partialUpdateMode = true
  return { sdk, loader, work, files, config, state, checker }
}
module.exports = { project, root, main, ets }
