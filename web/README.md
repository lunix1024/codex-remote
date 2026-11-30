# 网页工作台

React 19、TypeScript、Tailwind CSS 4 与 shadcn/ui Radix 组件构成浏览器界面。组件由官方 shadcn CLI 生成并纳入源码；运行时不依赖组件 CDN 或 Node 服务。

界面遵循[官方 Vite 安装方式](https://ui.shadcn.com/docs/installation/vite)，组件使用 [shadcn/ui Radix 文档](https://ui.shadcn.com/docs/components/radix/button)。语义色、圆角与自托管 Geist 字体集中在 `src/styles.css`。

在本目录执行 `npm ci`、`npm test`、`npm run build`。`npm run dev` 使用端口 4173，把 `/api` 代理到本机 Rust 网关 3210；开发界面仍需要正常登录。发布构建输出到根目录 `public/`，随后运行 `cargo build --release` 才会更新 EXE 内的页面。

`src/lib/controller.ts` 是会话业务状态源，保留 Cookie 登录、URL token 消耗、SSE、草稿、轮次绑定和写操作去重。页面通过 `useSyncExternalStore` 订阅快照；附件组件独立请求同源的只读文件接口，预览关闭或卸载时清理读取和临时资源。审批只提供后端允许的本次决策，历史只读会话不会因更换界面而获得控制权。

对话中的本机图片及文件链接经 `/api/files` 读取，仍使用登录 Cookie；浏览器不直接打开主机的 `C:/`、`D:/` 或 `file:` 路径。Markdown 不接收原始 HTML，本机 HTML/SVG 文件作为纯文本预览；外部网址图片必须主动点击加载。仅提供预览，不提供下载接口或附件上传。单文件上限 20 MiB，文本预览上限 1 MiB；显示的是主机当前版本，不是历史快照。仅有 `fileId` 或文件已不存在时显示不可用提示，不发起新的模型任务来恢复文件。

`tests/fixture-server.mjs` 是独立浏览器验收替身，固定监听 `127.0.0.1:4174`。它只服务构建后的页面和内存数据，测试口令为 `shadcn-local-fixture-2026`；不读取真实口令、不连接 Codex、不调用模型。脚本不进入生产构建。
