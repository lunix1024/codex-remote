import { createRoot } from 'react-dom/client'
import './styles.css'
import App from './App'

// 工作台控制层拥有单个 SSE 生命周期，挂载根节点后由 App effect 启动一次。
createRoot(document.getElementById('root')!).render(<App />)
