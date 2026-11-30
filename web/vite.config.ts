import { defineConfig } from 'vite'
import react from '@vitejs/plugin-react'
import tailwindcss from '@tailwindcss/vite'
import { fileURLToPath, URL } from 'node:url'

/** 网页构建成三个固定文件，由 Rust 原有白名单内嵌；日常启动不依赖 Node 服务。 */
export default defineConfig({
  plugins: [react(), tailwindcss()],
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
