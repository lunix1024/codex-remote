// 离线预览只用 SDK 自带的资源和 ArkUI 编译器。所有输入保留在项目中，临时输出只写本次运行目录。
// ets-loader 的转换接口会随 SDK 版本演进，因此将相关实现集中在这里，便于升级时重新核对。
const fs = require('node:fs')
const path = require('node:path')
const { execFileSync } = require('node:child_process')

const { root, main, ets } = require('./config.cjs')

function resources(sdk, work, loader) {
  const json5 = require(path.join(loader, 'node_modules/json5'))
  const { app } = json5.parse(fs.readFileSync(path.join(root, 'AppScope/app.json5'), 'utf8'))
  const { module } = json5.parse(fs.readFileSync(path.join(main, 'module.json5'), 'utf8'))
  app.minAPIVersion = 17
  app.targetAPIVersion = 20
  module.compileMode = 'esmodule'
  module.virtualMachine = 'ark12.0.3.0'
  // 预览没有联网需求。移除页面以外的应用权限，避免生成的示例意外携带成品权限。
  delete module.requestPermissions
  const manifest = path.join(work, 'module.json')
  fs.writeFileSync(manifest, JSON.stringify({ app, module }))

  // restool 的 -i 接收 resources 的父目录，AppScope 和 entry 分开传入以便正确合并同名描述文件。
  const asset = path.join(work, 'asset')
  fs.mkdirSync(asset)
  execFileSync(path.join(sdk, 'toolchains/restool'), [
    '-i', path.join(root, 'AppScope'), '-i', main, '-o', asset, '-p', app.bundleName, '-m', module.name,
    '-r', path.join(asset, 'ResourceTable.js'), '-j', manifest
  ], { stdio: 'inherit' })
  fs.writeFileSync(path.join(asset, 'config.json'), '{}')
  fs.writeFileSync(path.join(asset, 'loader.json'), JSON.stringify({
    projectRootPath: asset, modulePathMap: { entry: asset }, moduleName: 'entry',
    harNameOhmMap: {}, hspResourcesMap: {}
  }))
  return { asset, bundle: app.bundleName }
}

function compile({ sdk, loader, work, files, config, state, checker }) {
  const { asset, bundle } = resources(sdk, work, loader)
  Object.assign(config, { bundleName: bundle, shouldEmitJs: true })
  process.env.compileMode = 'moduleJson'
  const ts = require(path.join(loader, 'node_modules/typescript'))
  const utils = require(path.join(loader, 'lib/utils'))
  const validate = require(path.join(loader, 'lib/validate_ui_syntax'))
  const transform = require(path.join(loader, 'lib/process_ui_syntax'))
  const map = require(path.join(loader, 'lib/component_map'))
  const ctx = { projectConfig: config, getLogger: () => console }
  Object.assign(state.projectConfig, config)
  state.readAppResource(path.join(asset, 'ResourceTable.txt'))
  const service = checker.createLanguageService(files, config.resolveModulePaths)
  const builder = service.getBuilderProgram(true)
  const program = builder.getProgram()
  Object.assign(state.globalProgram, {
    builderProgram: builder, program, checker: program.getTypeChecker(), strictChecker: program.getLinterTypeChecker()
  })
  // 临时预览入口将 CommonJS 模块装进同一 ABC，避免加载 RCP、扫码、文件选择器等真实系统服务。
  const options = program.getCompilerOptions()
  options.noEmit = false
  options.module = ts.ModuleKind.CommonJS
  const modules = new Map()
  for (const file of files) {
    const source = program.getSourceFile(file)
    const name = path.relative(ets, file)
    const report = d => {
      const desc = name + '(' + d.line + ',' + d.column + ') ' + d.message
      if (d.type === 'ERROR') throw new Error(desc)
      console.warn(desc)
    }
    // 每个文件使用独立的组件注册表，否则同名 Builder 和组件会影响下一文件的代码生成。
    utils.CurrentProcessFile.setIsProcessingFileETS(file)
    utils.storedFileInfo.setCurrentArkTsFile()
    utils.storedFileInfo.addFileCacheInfo(file)
    utils.storedFileInfo.collectTransformedFiles(file)
    validate.componentCollection.customComponents.clear()
    map.CUSTOM_BUILDER_METHOD.clear()
    map.INNER_CUSTOM_LOCALBUILDER_METHOD.clear()
    map.GLOBAL_CUSTOM_BUILDER_METHOD.clear()
    map.INNER_CUSTOM_BUILDER_METHOD.clear()
    const query = name === 'pages/Index.ets' ? '?entry' : ''
    validate.validateUISyntax(source.text, source.text, file, query, source).forEach(report)
    const meta = { checker: program.getTypeChecker() }
    const before = [transform.processUISyntax(null, false, null, file, ctx, meta)]
    const result = program.emit(source, (dest, code) => {
      if (dest.endsWith('.js')) modules.set(name.slice(0, -4), code)
    }, undefined, false, { before })
    if (result.emitSkipped) throw new Error('ArkUI 编译失败 ' + name)
    utils.getTransformLog(transform.transformLog).forEach(report)
    transform.resetLog()
    utils.componentInfo.id = 0
    validate.propertyCollection.clear()
    validate.linkCollection.clear()
    map.EXTEND_ATTRIBUTE.clear()
    validate.resetComponentCollection()
    utils.storedFileInfo.hasLocalBuilderInFile = false
  }
  console.log('ArkUI 转换完成，共 ' + modules.size + ' 个文件')
  const abc = path.join(loader, 'bin/ark/build-mac/bin/es2abc')
  const dir = path.join(asset, 'ets')
  fs.mkdirSync(path.join(dir, 'pages'), { recursive: true })

  // 独立编译覆盖预览不会加载的 UIAbility、网络、资产存储和文件模块。
  // 每个源文件生成独立的字节码做语法验证，不能替代 Hvigor 的模块解析和打包。
  function compileModules() {
    const target = path.join(work, 'modules')
    for (const [name, code] of modules) {
      const input = path.join(target, name + '.js')
      fs.mkdirSync(path.dirname(input), { recursive: true })
      fs.writeFileSync(input, code)
      execFileSync(abc, ['--module', '--target-api-version=20', '--output',
        path.join(target, name + '.abc'), input], { stdio: 'inherit' })
    }
    console.log('已独立编译 ' + modules.size + ' 个 ABC 文件')
  }
  return { modules, asset, compileModules, render(code) {
    const input = path.join(dir, 'pages/Index.js')
    fs.writeFileSync(input, code)
    const args = ['--target-api-version=17', '--module', '--merge-abc', '--record-name',
      bundle + '/entry/ets/pages/Index', '--output', path.join(dir, 'modules.abc'), input]
    execFileSync(abc, args, { stdio: 'inherit' })
  } }
}
module.exports = { compile }
