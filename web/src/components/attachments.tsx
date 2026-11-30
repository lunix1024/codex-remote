import { useEffect, useRef, useState } from 'react';
import { File, FileText, ImageOff, Image as ImageIcon, LoaderCircle, RotateCcw, X } from 'lucide-react';
import { Button } from '@/components/ui/button';
import { Dialog, DialogContent, DialogDescription, DialogHeader, DialogTitle } from '@/components/ui/dialog';
import {
  FileRequestError, requestFile, responseImage,
  type AttachmentSource,
} from '@/lib/attachments';

type Preview = { kind: 'idle' | 'loading' } | { kind: 'image'; url: string } | { kind: 'text'; text: string }
  | { kind: 'unsupported' } | { kind: 'error'; message: string };

function errorMessage(error: unknown): string {
  return error instanceof FileRequestError ? error.message : '暂时无法读取附件，请检查主机连接后重试。';
}

/**
 * 本机图片可直接显示缩略图，文件预览只在点击后读取。远端图片必须再次明确点击加载，
 * 不向远端 fetch、不转发本站 Cookie，也不会在会话初次渲染时产生外部请求。
 */
export function Attachment({ source }: { source: AttachmentSource }) {
  const identity = source.kind + ':' + (source.kind === 'local' ? source.path : source.kind === 'remote' || source.kind === 'data' ? source.url : source.name);
  // 来源变化时先重建预览状态再绘制，不能让旧弹窗或旧的远端加载许可短暂应用于新附件。
  return <AttachmentPreview key={identity} source={source} />;
}

function AttachmentPreview({ source }: { source: AttachmentSource }) {
  const [open, setOpen] = useState(false);
  const [remoteAllowed, setRemoteAllowed] = useState(false);
  const [revision, setRevision] = useState(0);
  const [preview, setPreview] = useState<Preview>({ kind: 'idle' });
  const opener = useRef<HTMLButtonElement | null>(null);
  const localPath = source.kind === 'local' ? source.path : '';
  const inlineUrl = source.kind === 'data' || source.kind === 'remote' ? source.url : '';
  const identity = source.kind + ':' + (localPath || inlineUrl || source.name);
  const shouldRead = source.kind === 'local' && (source.image || open);

  useEffect(() => {
    const abort = new AbortController();
    let objectUrl: string | null = null;
    let disposed = false;
    if (source.kind === 'data') {
      setPreview({ kind: 'image', url: inlineUrl });
    } else if (source.kind === 'remote') {
      setPreview(remoteAllowed ? { kind: 'image', url: inlineUrl } : { kind: 'idle' });
    } else if (shouldRead) {
      setPreview({ kind: 'loading' });
      void (async () => {
        try {
          const response = await requestFile(localPath, abort.signal);
          let result: Preview;
          if (responseImage(response)) {
            const blob = await response.blob();
            if (disposed) return;
            objectUrl = URL.createObjectURL(blob);
            result = { kind: 'image', url: objectUrl };
          } else if ((response.headers.get('Content-Type') || '').toLowerCase().startsWith('text/plain')) {
            result = source.image ? { kind: 'unsupported' } : { kind: 'text', text: await response.text() };
          } else {
            result = { kind: 'unsupported' };
          }
          if (!disposed) setPreview(result);
        } catch (error) {
          if (!disposed && !abort.signal.aborted) setPreview(error instanceof FileRequestError && error.status === 415
            ? { kind: 'unsupported' } : { kind: 'error', message: errorMessage(error) });
        }
      })();
    } else {
      setPreview({ kind: 'idle' });
    }
    return () => {
      disposed = true; abort.abort();
      if (objectUrl) URL.revokeObjectURL(objectUrl);
    };
    // 不依赖新建的 source 对象；同一路径随流式状态更新时保留已有预览、避免反复读取。
  }, [identity, localPath, inlineUrl, shouldRead, remoteAllowed, revision]);

  function retry() { setRevision(value => value + 1); }
  function openPreview(button: HTMLButtonElement) { opener.current = button; setOpen(true); }
  function failedImage() { setPreview({ kind: 'error', message: source.kind === 'remote' ? '远端图片暂时无法加载，请稍后重试。' : '图片无法显示，请尝试重新读取。' }); }

  if (source.kind === 'unavailable') return <span className="my-2 flex min-w-0 items-start gap-2.5 rounded-lg border border-dashed bg-muted/25 p-3 text-xs leading-5 text-muted-foreground">
    {source.image ? <ImageOff className="mt-0.5 size-4 shrink-0" /> : <File className="mt-0.5 size-4 shrink-0" />}
    <span className="min-w-0 [overflow-wrap:anywhere]"><span className="block font-medium text-foreground">{source.name}</span>{source.reason}</span>
  </span>;

  return <Dialog open={open} onOpenChange={setOpen}>
    {/* 使用 span 包装，允许出现在 Markdown 段落内，避免 div 嵌套 p 造成 DOM 自动重排。 */}
    <span className="my-2 inline-flex w-full min-w-0 max-w-full flex-col gap-2 align-top">
      {source.kind === 'remote' && !remoteAllowed ? <span className="flex min-w-0 flex-wrap items-center gap-3 rounded-lg border bg-muted/25 p-3">
        <ImageIcon className="size-5 shrink-0 text-muted-foreground" />
        <span className="min-w-0 flex-1 text-xs leading-5"><span className="block truncate font-medium text-foreground">{source.name}</span><span className="text-muted-foreground">远端图片，点击后加载</span></span>
        <Button type="button" variant="outline" className="h-11 text-xs" onClick={() => setRemoteAllowed(true)}>加载图片</Button>
      </span> : source.image && preview.kind === 'image' ? <button type="button" className="group relative block min-h-11 w-fit max-w-full overflow-hidden rounded-lg border bg-muted/30 text-left focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-ring" onClick={event => openPreview(event.currentTarget)} aria-label={`放大图片：${source.name}`}>
        <img src={preview.url} alt={source.name} referrerPolicy="no-referrer" loading="lazy" className="max-h-60 max-w-full object-contain" onError={failedImage} />
        <span className="block border-t bg-background/80 px-3 py-2 text-xs text-muted-foreground">点击放大 · {source.name}</span>
      </button> : <span className="flex min-w-0 items-center gap-2 rounded-lg border bg-muted/20 p-2">
        <button type="button" className="flex min-h-11 min-w-0 flex-1 items-center gap-3 rounded-md px-2 text-left hover:bg-muted/50 focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-ring" onClick={event => openPreview(event.currentTarget)} aria-label={`${source.image ? '查看图片' : '预览文件'}：${source.name}`}>
          {preview.kind === 'loading' ? <LoaderCircle className="size-5 shrink-0 animate-spin text-muted-foreground" /> : source.image ? <ImageIcon className="size-5 shrink-0 text-muted-foreground" /> : <FileText className="size-5 shrink-0 text-muted-foreground" />}
          <span className="min-w-0 flex-1 text-xs leading-5"><span className="block truncate font-medium">{source.name}</span><span className="block text-muted-foreground">{preview.kind === 'loading' ? '正在读取' : source.image ? '查看图片' : '预览文件'}</span></span>
        </button>
      </span>}
      {preview.kind === 'error' && !open && <span role="alert" className="flex flex-wrap items-center gap-2 text-xs leading-5 text-destructive"><span className="min-w-0 [overflow-wrap:anywhere]">{preview.message}</span><Button variant="ghost" className="h-11 px-2 text-xs" onClick={retry}><RotateCcw className="size-3.5" />重试</Button></span>}
    </span>

    <DialogContent showCloseButton={false} onCloseAutoFocus={event => { event.preventDefault(); opener.current?.focus({ preventScroll: true }); }} className="flex max-h-[90svh] min-w-0 max-w-[calc(100%_-_24px)] flex-col gap-0 overflow-hidden p-0 sm:max-w-4xl">
      <DialogHeader className="min-w-0 shrink-0 border-b px-4 py-3 text-left sm:px-5">
        <div className="flex min-w-0 items-center gap-2"><DialogTitle className="min-w-0 flex-1 truncate text-sm sm:text-base">{source.name}</DialogTitle><Button type="button" variant="ghost" size="icon" className="size-11 shrink-0" aria-label="关闭附件预览" onClick={() => setOpen(false)}><X className="size-4" /></Button></div>
        <DialogDescription className="truncate text-xs">{source.kind === 'local' ? source.path : source.kind === 'remote' ? '远端图片' : '会话图片'}</DialogDescription>
      </DialogHeader>
      <div className="min-h-32 min-w-0 flex-1 overflow-auto overscroll-contain p-4 sm:p-5">
        {preview.kind === 'image' && <img src={preview.url} alt={source.name} referrerPolicy="no-referrer" className="mx-auto max-h-[62svh] max-w-full object-contain" onError={failedImage} />}
        {preview.kind === 'text' && <><pre className="max-w-full whitespace-pre-wrap font-mono text-xs leading-6 [overflow-wrap:anywhere]">{preview.text.slice(0, 200000)}</pre>{preview.text.length > 200000 && <p className="mt-4 text-xs text-muted-foreground">文件较长，当前预览显示前 200,000 字符。</p>}</>}
        {(preview.kind === 'loading' || preview.kind === 'idle') && <p role="status" className="flex min-h-32 items-center justify-center gap-2 text-sm text-muted-foreground"><LoaderCircle className="size-4 animate-spin" />正在读取附件</p>}
        {preview.kind === 'unsupported' && <p className="flex min-h-32 items-center justify-center text-sm text-muted-foreground">此文件暂不支持预览。</p>}
        {preview.kind === 'error' && <div role="alert" className="space-y-3 text-sm text-destructive"><p className="[overflow-wrap:anywhere]">{preview.message}</p><Button variant="outline" className="h-11 text-xs" onClick={retry}><RotateCcw className="size-4" />重新读取</Button></div>}
      </div>
    </DialogContent>
  </Dialog>;
}
