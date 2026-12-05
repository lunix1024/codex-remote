import mark from '@/assets/brand-mark.png'
import { cn } from '@/lib/utils'

/** 保留用户选定的冰川蓝浅底与玻璃连接环；圆角适配界面，相邻产品名称负责读屏播报。 */
export function BrandMark({ className }: { className?: string }) {
  return <img src={mark} alt="" aria-hidden="true" width={128} height={128} className={cn('shrink-0 rounded-lg object-contain', className)} />
}
