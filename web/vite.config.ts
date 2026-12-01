import { defineConfig } from 'vite'
import react from '@vitejs/plugin-react'
import tailwindcss from '@tailwindcss/vite'
import { fileURLToPath, URL } from 'node:url'
import { readFileSync } from 'node:fs'

/** 网页构建成三个固定文件，由 Rust 原有白名单内嵌；日常启动不依赖 Node 服务。 */
export default defineConfig({
  plugins: [
    react(), tailwindcss(),
    {
      name: 'inline-brand-favicon',
      // HTML 的图标链接默认会被 Vite 导出成单独资源，不能只依赖 assetsInlineLimit。
      // 在开发和构建时显式注入 data URI，确保现有 Rust 三文件白名单也能显示图标。
      transformIndexHtml: () => [{
        tag: 'link',
        attrs: {
          rel: 'icon', type: 'image/png',
          href: `data:image/png;base64,${readFileSync(new URL('./src/assets/favicon.png', import.meta.url)).toString('base64')}`,
        },
        injectTo: 'head',
      }],
    },
  ],
  resolve: { alias: { '@': fileURLToPath(new URL('./src', import.meta.url)) } },
  server: { proxy: { '/api': 'http://127.0.0.1:3210' } },
  build: {
    outDir: '../public', emptyOutDir: true, assetsInlineLimit: 100000,
    // 单个内嵌入口适配 Rust 的严格资源白名单，避免运行时额外下载 chunk 或字体。
    chunkSizeWarningLimit: 750,
    rolldownOptions: {
      output: { entryFileNames: 'app.js', codeSplitting: false, assetFileNames: asset => asset.names.some(name => name.endsWith('.css')) ? 'styles.css' : '[name][extname]' },
    },
  },
})
