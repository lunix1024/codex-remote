import { useEffect, useState } from 'react';
import { FileText, X } from 'lucide-react';
import { Button } from '@/components/ui/button';
import { actions } from '@/lib/controller';
import { fileSize, largeFileThreshold, type OutgoingAttachment } from '@/lib/outgoing-attachments';

function DraftTile({ item, disabled }: { item: OutgoingAttachment; disabled: boolean }) {
  const [thumbnail, setThumbnail] = useState('');
  useEffect(() => {
    // 仅解码浏览器明确支持的栅格图，不将普通文档或 SVG 作为可执行预览。
    if (!item.image || !item.file) return;
    const url = URL.createObjectURL(item.file); setThumbnail(url);
    return () => URL.revokeObjectURL(url);
  }, [item.file, item.image]);
  return <div className="relative flex h-[88px] w-48 shrink-0 items-center gap-3 rounded-2xl border bg-card p-3 pr-9">
    {thumbnail ? <img src={thumbnail} alt="" className="size-14 shrink-0 rounded-xl object-cover" /> : <FileText className="size-7 shrink-0 text-primary" />}
    <div className="min-w-0"><p className="truncate text-xs font-medium" title={item.name}>{item.name}</p><p className="mt-1 text-[11px] text-muted-foreground">{fileSize(item.size)}</p><p className="mt-1 text-[10px] text-muted-foreground">{item.size > largeFileThreshold ? '大文件，上传可能较慢' : item.uploaded ? '已上传，等待发送' : '等待上传'}</p></div>
    <Button type="button" variant="ghost" size="icon" className="absolute right-0 top-0 size-9 rounded-full" aria-label={`移除附件：${item.name}`} disabled={disabled} onClick={() => actions.removeAttachment(item.id)}><X className="size-3.5" /></Button>
  </div>;
}
/** 与 App 一致采用 88px 等高横向附件条，图片优先，保留各类附件内部顺序。 */
export function OutgoingAttachments({ items, disabled }: { items: OutgoingAttachment[]; disabled: boolean }) {
  if (!items.length) return null;
  const ordered = [...items.filter(item => item.image), ...items.filter(item => !item.image)];
  return <div className="px-3 pt-3"><div aria-label={`待发送附件，共 ${items.length} 个`} className="flex gap-2 overflow-x-auto overscroll-contain pb-2">{ordered.map(item => <DraftTile key={item.id} item={item} disabled={disabled} />)}</div><p className="px-1 pb-2 text-[10px] text-muted-foreground">{items.length} / 8 个附件 · 未上传的文件刷新后需重新选择</p></div>;
}
