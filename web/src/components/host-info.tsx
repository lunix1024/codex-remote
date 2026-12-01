import { useState } from 'react';
import { Monitor, Settings2, LogOut } from 'lucide-react';
import { Button } from '@/components/ui/button';
import { Dialog, DialogContent, DialogDescription, DialogHeader, DialogTitle } from '@/components/ui/dialog';
import { actions, connected } from '@/lib/controller';
import type { WorkbenchState } from '@/lib/types';

/** 浏览器沿用当前同源 Cookie 连接；主机入口只展示当前来源，不复制 App 的安全凭据库。
 * 主机详情与退出集中在同一面板，避免导航底部堆叠低频操作。 */
export function HostInfo({ state, pending }: { state: WorkbenchState; pending: number }) {
  const [open, setOpen] = useState(false);
  const online = connected(state);
  return <>
    <Button variant="ghost" className="h-auto min-h-14 w-full justify-start gap-3 rounded-2xl px-2 py-2" onClick={() => setOpen(true)} aria-label="查看主机信息">
      <Monitor className="size-5 shrink-0 text-primary" /><span className="min-w-0 flex-1 text-left"><span className="block truncate text-[13px] font-medium">{state.status.hostName || '当前主机'}</span><span className="mt-1 flex items-center gap-1.5 text-[11px] font-normal text-muted-foreground"><span className={online ? 'size-1.5 rounded-full bg-primary' : 'size-1.5 rounded-full bg-muted-foreground'} />{online ? '已连接桌面' : '连接待恢复'}{pending > 0 && ` · ${pending} 项待处理`}</span></span><Settings2 className="size-4 shrink-0 text-muted-foreground" />
    </Button>
    <Dialog open={open} onOpenChange={setOpen}><DialogContent className="app-dialog sm:max-w-md"><DialogHeader><DialogTitle>主机信息</DialogTitle><DialogDescription>当前网页连接的主机与服务状态。</DialogDescription></DialogHeader>
      <dl className="space-y-4 text-sm"><div><dt className="mb-1 text-xs text-muted-foreground">主机名称</dt><dd>{state.status.hostName || '暂无记录'}</dd></div><div><dt className="mb-1 text-xs text-muted-foreground">主机地址</dt><dd className="select-text break-all">{window.location.origin}</dd></div><div><dt className="mb-1 text-xs text-muted-foreground">连接状态</dt><dd>{online ? '已连接桌面' : state.status.connected ? '正在恢复实时连接' : '主机连接已断开'}</dd></div><div><dt className="mb-1 text-xs text-muted-foreground">主机版本</dt><dd>{state.status.version || '暂无记录'}</dd></div></dl>
      <Button variant="outline" className="mt-2 h-11" onClick={() => void actions.logout()}><LogOut className="size-4" />退出登录</Button>
    </DialogContent></Dialog>
  </>;
}
