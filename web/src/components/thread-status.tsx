import { Circle, CircleCheck, CircleHelp, CirclePause, Clock3, History, LoaderCircle, ShieldCheck, TriangleAlert } from 'lucide-react';
import type { ThreadIndicator } from '@/lib/thread-activity';
import { cn } from '@/lib/utils';

/** 图标与文字共同表示状态，减少动画时停止旋转，未读蓝点由列表独立表达。 */
export function ThreadStatusIcon({ indicator, className }: { indicator: ThreadIndicator; className?: string }) {
  const Icon = ({ idle: Circle, running: LoaderCircle, completed: CircleCheck, stopped: CirclePause, failed: TriangleAlert,
    approval: ShieldCheck, input: CircleHelp, attention: TriangleAlert, uncertain: Clock3, history: History, unknown: CircleHelp })[indicator.phase];
  return <Icon aria-hidden="true" className={cn('size-4 shrink-0', indicator.phase === 'running' && 'animate-spin motion-reduce:animate-none',
    ['running', 'completed'].includes(indicator.phase) ? 'text-primary' : indicator.phase === 'failed' ? 'text-destructive'
      : ['approval', 'input', 'attention', 'uncertain'].includes(indicator.phase) ? 'text-amber-700 dark:text-amber-300' : 'text-muted-foreground', className)} />;
}
