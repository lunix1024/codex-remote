// 本文件只由离线预览脚本使用。虚拟入口直接加载编译后的 ArkUI 组件，
// 对网络、凭据库、附件和系统 Kit 不提供运行能力，虚拟输入不会写入 entry。
const { readFileSync } = require('node:fs')
const { join } = require('node:path')

const pages = {
  login: 'Access', privacy: 'Index', home: 'Home', projects: 'Home', hosts: 'Home', settings: 'Home',
  chat: 'Chat', prediction: 'Chat', dot: 'DotPanel', approval: 'RequestPanel', question: 'RequestPanel',
  new: 'Session', preferences: 'Index', plan: 'Chat', attachments: 'Chat', photos: 'Chat', tablet: 'Index', 'dot-preview': 'DotPanel'
}

// 此函数在预览器里运行。只构造内存工作台和虚拟事件，不能调用登录、恢复或持久化流程。
function mount(load, page, name, dark, photos) {
  const Workbench = load('services/Workbench').Workbench
  const w = new Workbench()
  const now = Date.now()
  w.host = { id: 'home', name: '家里电脑', address: 'https://home.example.invalid' }
  w.hosts = [w.host, { id: 'office', name: '测试主机', address: 'https://work.example.invalid' }]
  w.status = { connected: true, dot: { enabled: true, available: true, canSend: true } }
  w.visible = true
  w.live = true
  w.starting = false
  w.projects = [{ id: 'a', name: 'atlas-web', path: '/workspace/atlas-web' },
    { id: 'b', name: 'notes-app', path: '/workspace/notes-app' }]
  // 离线演示只展示主机的默认选项，不把某个桌面产品或模型写成手机端内置服务。
  // 正式连接时，模型名称仍由用户自己的主机提供，界面不会替换真实名称。
  const defaultModel = '主机默认'
  w.options = { projectCreation: true, defaults: { model: defaultModel, effort: 'high', approvalsReviewer: 'user' } }
  w.theme = dark ? 'dark' : 'light'
  // 限额、模型、项目均为虚拟主机的响应。保持字段与 Rust 公开接口一致，
  // 以便通过截图核对长标签、七天窗口、零余额和审批方式的可读性。
  w.options.models = [defaultModel, '示例模型'].map(id => ({
    // 默认模型模拟支持 Fast 的主机，开关保持关闭。第二个模型沿用不支持时的展示。
    id, name: id, defaultEffort: 'medium', supportsFast: id === defaultModel,
    efforts: ['low', 'medium', 'high', 'xhigh', 'ultra'].map(reasoningEffort => ({ reasoningEffort }))
  }))
  w.quota = { planType: 'Plus', resetCredits: { availableCount: 1, credits: null }, windows: [
    { limitId: 'codex', limitName: 'Codex', windowDurationMins: 300, remainingPercent: 84, resetsAt: 1810033200 },
    { limitId: 'codex', limitName: 'Codex', windowDurationMins: 10080, remainingPercent: 52, resetsAt: 1810443600 }
  ] }
  w.quota.weekly = w.quota.windows[1]
  if (name === 'new') {
    w.page = 'new'
    w.project = 'a'
  }
  w.tab = name === 'projects' ? 1 : name === 'hosts' ? 2 : name === 'settings' ? 3 : 0
  w.threads = [
    { id: 'one', title: '优化首页加载速度', projectId: 'a', status: 'active', updatedAt: now - 60000 },
    { id: 'two', title: '升级项目依赖', projectId: 'a', activity: { pendingRequests: [{ kind: 'approval' }] }, updatedAt: now - 900000 },
    { id: 'three', title: '导出笔记时保留图片', projectId: 'b', status: 'completed', updatedAt: now - 3600000 },
    { id: 'four', title: '给笔记加个搜索框', projectId: 'b', activity: { pendingRequests: [{ kind: 'input' }] }, updatedAt: now - 5400000 },
    { id: 'five', title: '修复夜间模式下的标题颜色', projectId: 'b', status: 'failed', updatedAt: now - 7000000 }
  ]
  if (name === 'login' || name === 'privacy') {
    w.hosts = []
    w.host = {}
  } else {
    w.api = {
      // 预览进程不接入真实主机或私聊缓存。
      dotPreview() {
        return name === 'dot-preview' ? [
          { speaker: 'Dot', time: '09:14', mine: false, text: '早上好。今天的工作想从哪里开始？' }
        ] : []
      },
      saveDotPreview() {},
      clearDotPreview() {},
      events(frame) {
        frame({ kind: 'loading', lease: 'preview', canSend: true })
        // 停在获取新快照前，便于检查只读提示以及输入框尚未解锁的状态。
        if (name === 'dot-preview') return
        frame({ kind: 'snapshot', messages: [
          { speaker: 'Dot', time: '09:14', mine: false, text: '早上好。今天的工作想从哪里开始？' },
          { speaker: '我', time: '09:15', mine: true, text: '我想重新整理一下项目目录，有没有建议？' },
          { speaker: 'Dot', time: '09:16', mine: false, text: '先把项目按用途分开，再为每个项目保留一份简短的说明。以后打开目录，就能快速找回上次的思路。' }
        ] })
      },
      stopEvents() {}
    }
  }

  if (['chat', 'prediction', 'tablet', 'preferences', 'plan', 'attachments', 'photos'].includes(name)) {
    w.page = 'chat'
    w.selected = {
      id: 'one', title: '优化首页加载速度', projectId: 'a', status: 'completed', managed: true, controlTarget: 'shared',
      capabilities: { send: true, steer: true, interrupt: true }, settings: { model: defaultModel, effort: 'high' }
    }
    w.detailReady = true
    w.turns = [{
      id: 't1', startedAt: Math.floor(now / 1000) - 103, completedAt: Math.floor(now / 1000) - 61,
      status: 'completed', items: [
        { id: 'i1', type: 'userMessage', content: [{ type: 'text', text: '首页打开要等好几秒，帮我看看怎么优化。' }] },
        { id: 'i2', type: 'agentMessage', phase: 'commentary', text: '先检查一下资源体积和加载顺序。' },
        { id: 'i3', type: 'commandExecution', command: 'pnpm build', status: 'completed' },
        { id: 'i4', type: 'agentMessage', phase: 'final_answer',
          text: '首页最慢的是首屏图片。原图有 **4.2 MB**，而手机上只需要 780 像素宽。\n\n### 已完成的调整\n\n- 把首屏图片转换为 WebP\n- 延后加载屏幕以外的图片\n- 给首页脚本开启缓存\n\n本地测试的首屏加载时间从 **3.6 秒** 缩短到 **1.4 秒**。' }
      ]
    }]
  }
  if (name === 'prediction') {
    // 只预置当前会话的建议，输入框保持为空，便于核对长建议的省略和填入按钮。
    w.suggestion = { threadId: 'one', sourceTurnId: 't1',
      text: '换成手机网络再测一次，看看首页要等多久。' }
  } else if (name === 'preferences') {
    w.page = 'settings'
    w.selected.cwd = '/workspace/atlas-web'
    w.selected.settings = { model: defaultModel, effort: 'high', mode: 'plan', approvalsReviewer: 'user' }
  } else if (name === 'plan') {
    w.selected.settings.mode = 'plan'
    w.turns[0].items = [w.turns[0].items[0], {
      id: 'plan', type: 'plan', status: 'completed',
      text: '### 首页加载优化\n\n1. 记录当前首屏加载时间，作为对照。\n2. 按照显示尺寸压缩首屏图片，保留原始素材。\n3. 延迟加载首屏以外的图片。\n\n**验收方式**\n\n用相同设备对比耗时，并检查两种主题的截图。'
    }]
  } else if (name === 'photos') {
    // 前两张模拟已上传的主机文件，第三张随消息内联，均由真实的消息组件渲染。
    const content = photos.map((photo, index) => index < 2 ?
      { type: 'localImage', path: photo.path } : { type: 'image', name: photo.name, url: photo.url })
    w.turns[0].items = [{
      id: 'i1', type: 'userMessage', content: content.concat([{ type: 'text', text: '帮我看看这三张图。' }])
    }]
  } else if (name === 'attachments') {
    w.draft = '按这份标注同步调整深色模式。'
    w.attachments = [{ id: 'photo', image: true, name: '首页标注.png' }, { id: 'doc', name: '测试数据.csv' }]
  }
  const request = name === 'approval' ? {
    id: 'r1', threadId: 'one', method: 'item/commandExecution/requestApproval',
    params: { command: 'pnpm build', cwd: '/workspace/atlas-web', reason: '检查首页优化后的构建产物。' }
  } : {
    id: 'r2', threadId: 'one', method: 'item/tool/requestUserInput',
    params: { questions: [{
      id: 'format', question: '希望优先采用哪种图片格式？', isOther: true,
      options: [{ label: 'WebP', description: '适合大多数浏览器' }, { label: 'AVIF', description: '图片体积更小' }]
    }] }
  }
  const props = { w, dark, compact: false, api: w.api, allowed: true, host: w.host.name,
    title: '优化首页加载速度', request, canAnswer: true, cwd: '/workspace/atlas-web' }
  if (page === 'Index') {
    // 设置面板需要真实的对话背景，平板布局需要实际测量宽度，两者都走 @Entry。
    // 只在入口实例装载前注入内存工作台，停用磁盘恢复与联网生命周期。
    // 并排展示时，左侧列表与右侧详情必须描述同一时刻的任务状态。
    const current = w.threads.find(item => item.id === w.selected?.id)
    if (current) current.status = w.selected.status
    w.init = () => {}
    w.foreground = () => {}
    // 离线入口没有 UIAbility 生命周期，只在预览器中提供前台状态。
    AppStorage.setOrCreate('remoteForeground', true)
    load('pages/Index', index => {
      index.w = w
      loadDocument(index)
    })
    return
  }
  const Screen = load('components/' + page)[page]
  ViewStackProcessor.StartGetAccessRecordingFor(ViewStackProcessor.AllocateNewElmetIdForNextComponent())
  loadDocument(new Screen(undefined, props))
  ViewStackProcessor.StopGetAccessRecording()
}

// CommonJS 仅用于保留编译生成的独立模块作用域和导入别名。限定可加载文件，
// 遇到新依赖直接报错，不会回退到 Node、设备原生模块或主机服务。
function start(factories, boot, page, name, dark, photos) {
  const loaded = {
    'storage/Vault': { Vault: class Vault {} },
    // 仅预览器会装载这个内存替身，不访问正式包的用户记录或系统存储。
    'storage/PrivacyConsent': { PrivacyConsent: class PrivacyConsent {
      constructor() { this.policy = '隐私政策预览' }
      async load() { return name !== 'privacy' }
      async setAccepted() {}
    } },
    'files/Attachments': {},
    'files/FilePreview': {},
    'files/Thumbnails': { ThumbnailCache: class ThumbnailCache {
      acquire(file) {
        const photo = photos.find(item => item.path === file.path)
        if (photo) return { path: file.path, ready: Promise.resolve(photo.url) }
      }
      release() {}
      close() {}
    } },
    // 仅模拟换行布局用的 vp 长度（LengthUnit.VP = 1），预览器不操作真实系统栏。
    '@kit.ArkUI': { LengthMetrics: { vp: value => ({ value, unit: 1 }) }, FrameCallback: class FrameCallback {} },
    '@kit.ArkTS': {},
    '@kit.BasicServicesKit': {}
  }
  function load(id, mountIndex) {
    if (id === 'network/Remote') return load('network/Protocol')
    if (loaded[id]) return loaded[id]
    if (!factories[id]) throw new Error('离线预览未启用模块 ' + id)
    const exports = {}
    loaded[id] = exports
    factories[id](dep => {
      if (!dep.startsWith('.')) return load(dep)
      const path = id.split('/').slice(0, -1)
      for (const part of dep.split('/')) {
        if (part === '..') path.pop()
        else if (part !== '.') path.push(part)
      }
      return load(path.join('/'))
    }, exports, mountIndex)
    return exports
  }
  boot(load, page, name, dark, photos)
}

function sample(modules, label, useWorkspace = false) {
  const name = label.replace(/-dark$/, '')
  if (!Object.hasOwn(pages, name)) throw new Error('未知页面 ' + label)
  const factories = []
  for (const [id, source] of modules) {
    if (!/^(components|services|messages)\//.test(id) &&
      !['network/DotSession', 'network/Protocol', 'files/Sources', 'pages/Index'].includes(id)) continue
    factories.push(JSON.stringify(id) + ': function(require, exports, loadDocument) {\n' + source + '\n}')
  }
  // 仅在预览此场景时嵌入仓库已有的三张 PNG，不访问真实主机或用户相册。
  const photos = name === 'photos' ? ['host-day', 'host-night', 'host-logo'].map(id => ({
    path: '/images/' + id + '.png', name: id + '.png',
    url: 'data:image/png;base64,' + readFileSync(join(__dirname, '../../../assets/brand', id + '.png')).toString('base64')
  })) : []
  // 同一份会话在手机和大屏显示的内容相同。大屏必须挂载完整工作台，
  // 让真实的窗口宽度判断决定是否并排展示会话列表，不能放大单独的 Chat 组件。
  const params = [useWorkspace ? 'Index' : pages[name], name, label.endsWith('-dark'), photos].map(value => JSON.stringify(value))
  return '(' + start + ')({' + factories.join(',\n') + '},' + mount + ',' + params.join(',') + ');'
}
module.exports = { sample, pages }
