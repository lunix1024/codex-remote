import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { cleanup, fireEvent, render, screen } from '@testing-library/react'
import { SessionSettingsFields } from './session-settings'

const originalScrollIntoView = Object.getOwnPropertyDescriptor(HTMLElement.prototype, 'scrollIntoView')

beforeEach(() => {
  // 使用真实 Radix 菜单，仅补齐 JSDOM 缺少的布局接口，不替换选档或提交逻辑。
  vi.stubGlobal('ResizeObserver', class { observe() {} unobserve() {} disconnect() {} })
  Object.defineProperty(HTMLElement.prototype, 'scrollIntoView', { configurable: true, value: vi.fn() })
})

afterEach(() => {
  cleanup()
  vi.unstubAllGlobals()
  if (originalScrollIntoView) Object.defineProperty(HTMLElement.prototype, 'scrollIntoView', originalScrollIntoView)
  else Reflect.deleteProperty(HTMLElement.prototype, 'scrollIntoView')
})

it.each(['high', 'max'])('GPT 6.1 Sol 的 %s 设置展示电脑五档，选择 Ultra 提交原始值', effort => {
  const onChange = vi.fn()
  const value = { model: 'gpt-6.1-sol', effort, approvalsReviewer: 'user' }
  render(<SessionSettingsFields value={value} onChange={onChange} options={{ models: [{
    id: 'gpt-6.1-sol', name: 'GPT 6.1 Sol',
    // 故意乱序并携带旧 max，验证展示顺序和旧会话都不会补出第六档。
    efforts: ['ultra', 'max', 'high', 'low', 'xhigh', 'medium'].map(reasoningEffort => ({ reasoningEffort })),
  }] }} />)
  expect(onChange).not.toHaveBeenCalled()
  if (effort === 'max') {
    expect(screen.getByText('当前会话使用旧版“最高”强度，可重新选择以上档位。')).toBeTruthy()
    expect(screen.getByRole('combobox', { name: '思考强度' }).textContent).toBe('请选择强度')
  }
  fireEvent.keyDown(screen.getByRole('combobox', { name: '思考强度' }), { key: 'ArrowDown' })
  expect(screen.getAllByRole('option').map(option => option.textContent)).toEqual(['轻度', '中', '高', '极高', 'Ultra'])
  fireEvent.click(screen.getByRole('option', { name: 'Ultra' }))
  expect(onChange).toHaveBeenCalledWith({ ...value, effort: 'ultra' })
  expect(value.effort).toBe(effort)
})
