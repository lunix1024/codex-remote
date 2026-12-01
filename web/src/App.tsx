import { useEffect } from 'react'
import { LoginView } from '@/components/login-view'
import { WorkbenchShell } from '@/components/workbench-shell'
import { TooltipProvider } from '@/components/ui/tooltip'
import { actions, useWorkbench } from '@/lib/controller'

/** 页面只负责呈现与交互；登录、实时连接及任务状态统一由 controller 管理。 */
export default function App() {
  const state = useWorkbench()

  // initialize 自行处理 URL 口令和已有 Cookie，卸载时释放订阅，避免页面重复建立连接。
  useEffect(() => actions.initialize(), [])
  // 跟随系统主题，与 App 的深浅色一致；监听变化，无需刷新页面或另存一份偏好。
  useEffect(() => {
    const media = window.matchMedia('(prefers-color-scheme: dark)')
    const sync = () => document.documentElement.classList.toggle('dark', media.matches)
    sync(); media.addEventListener('change', sync)
    return () => media.removeEventListener('change', sync)
  }, [])

  return (
    <TooltipProvider delayDuration={350}>
      {state.phase === 'ready' ? <WorkbenchShell state={state} /> : <LoginView state={state} />}
    </TooltipProvider>
  )
}
