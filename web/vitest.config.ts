import { defineConfig } from 'vitest/config'
import { fileURLToPath, URL } from 'node:url'

/** 网络和事件流由测试替身注入，回归验证不调用模型或真实桌面。 */
export default defineConfig({
  resolve: { alias: { '@': fileURLToPath(new URL('./src', import.meta.url)) } },
  test: { environment: 'jsdom', restoreMocks: true },
})
