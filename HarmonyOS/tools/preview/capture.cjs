// 官方 Previewer 使用本地命令管道和回环 WebSocket。每页随机生成新会话，
// 不使用调试端口，也不读取用户真实的屏幕、剪贴板或其他程序数据。
const fs = require('node:fs')
const net = require('node:net')
const path = require('node:path')
const { spawn } = require('node:child_process')
const { randomBytes } = require('node:crypto')
const { once } = require('node:events')

async function capture(sdk, work, asset, label, device) {
  const bin = path.join(sdk, 'previewer/common/bin')
  const sid = randomBytes(16).toString('hex')
  const image = path.join(work, label + '.jpg')
  const log = path.join(work, label + '.log')
  // 常规预览保留原来的分辨率。商店截图交给 SDK 在目标设备尺寸下重新排版，
  // 避免把长屏截图拉伸到 9:16，或裁掉底部导航和输入框。
  const tablet = device?.tablet ?? (label === 'tablet' || label === 'tablet-dark')
  const size = device?.size ?? (tablet ? ['2160', '1440'] : ['780', '1688'])
  // Previewer 自身负责监听 WebSocket。先让操作系统选择空闲端口，再立即交给子进程。
  const reserve = net.createServer().listen(0, '127.0.0.1')
  await once(reserve, 'listening')
  const port = reserve.address().port
  reserve.close()
  const pipe = net.createServer(socket => socket.resume())
  pipe.listen('/tmp/' + sid + '_commandPipe')
  await once(pipe, 'listening')

  const args = [
    '-refresh', 'full', '-projectID', String(process.pid), '-j', asset + '/ets', '-device', tablet ? 'tablet' : 'phone',
    '-shape', 'rect', '-sd', device?.density ?? '320', '-ljPath', asset + '/loader.json', '-or', ...size,
    '-cr', ...size, '-f', asset + '/config.json', '-n', 'entry', '-av', 'ACE_2_0',
    '-url', 'pages/Index', '-pages', 'main_pages', '-arp', asset, '-pm', 'Stage', '-l', 'zh_CN',
    '-cm', label.endsWith('-dark') ? 'dark' : 'light', '-o', tablet ? 'landscape' : 'portrait', '-lws', String(port),
    '-sm', 'dynamic', '-card', 'false', '-cpm', 'false', '-sid', sid, '-s', sid
  ]
  let child, ws, retry, settled, timeout, last
  const chunks = []
  let bytes = 0
  try {
    child = spawn(path.join(bin, 'Previewer'), args, { cwd: bin, stdio: ['ignore', 'pipe', 'pipe'] })
    await new Promise((resolve, reject) => {
      // 限制诊断日志和启动总时长，防止 SDK 异常时持续写盘或遗留预览进程。
      function collect(chunk) {
        bytes += chunk.length
        if (bytes <= 2000000) chunks.push(chunk)
        if (bytes > 10000000) reject(new Error('预览器输出异常。'))
      }
      child.stdout.on('data', collect)
      child.stderr.on('data', collect)
      child.once('error', reject)
      child.once('exit', () => reject(new Error('预览器提前退出。')))
      timeout = setTimeout(() => reject(new Error('等待预览帧超时，详情见 ' + log)), 45000)

      function connect() {
        ws = new WebSocket('ws://127.0.0.1:' + port + '/' + sid, 'ws')
        ws.binaryType = 'arraybuffer'
        // SDK 启动异步，先于端口就绪的连接失败时只在本次超时窗口内重试。
        ws.onerror = () => {}
        ws.onclose = () => { retry = setTimeout(connect, 160) }
        ws.onmessage = event => {
          const data = Buffer.from(event.data)
          const start = data.indexOf(Buffer.from([0xff, 0xd8, 0xff]))
          const end = data.lastIndexOf(Buffer.from([0xff, 0xd9]))
          if (start < 0 || end <= start) return
          // WebSocket 数据前带有预览器专用头。只保存 JPEG 区间，等字体与图片加载后采用最新一帧。
          last = data.subarray(start, end + 2)
          if (!settled) settled = setTimeout(resolve, 1800)
        }
      }
      retry = setTimeout(connect, 180)
    })
  } finally {
    clearTimeout(retry)
    clearTimeout(settled)
    clearTimeout(timeout)
    if (ws) {
      ws.onclose = null
      ws.close()
    }
    pipe.close()
    if (child?.pid && child.exitCode === null && child.signalCode === null) {
      // 只关闭本工具创建的当前子进程，不能影响用户另开的 DevEco Studio 或预览窗口。
      const closed = once(child, 'close')
      child.kill('SIGTERM')
      const force = setTimeout(() => child.kill('SIGKILL'), 900)
      await closed
      clearTimeout(force)
    }
    fs.writeFileSync(log, Buffer.concat(chunks))
  }
  // 入口模块加载失败时 SDK 也会输出一张空白 JPEG，不能将其当成有效预览。
  if (/\b(TypeError|ReferenceError|SyntaxError):|JsEngine Crash|\[Engine Log\]Error message:/.test(Buffer.concat(chunks).toString())) {
    throw new Error('预览器报告脚本异常，详情见 ' + log)
  }
  fs.writeFileSync(image, last)
  console.log(image)
}

module.exports = { capture }
