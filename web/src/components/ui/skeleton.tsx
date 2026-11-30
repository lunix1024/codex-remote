/** shadcn/ui 官方 Radix 组件：skeleton。统一使用项目语义色与类名合并，键盘、焦点和 ARIA 行为交给底层原语维护。 */
import { cn } from "@/lib/utils"

function Skeleton({ className, ...props }: React.ComponentProps<"div">) {
  return (
    <div
      data-slot="skeleton"
      className={cn("animate-pulse rounded-md bg-accent", className)}
      {...props}
    />
  )
}

export { Skeleton }
