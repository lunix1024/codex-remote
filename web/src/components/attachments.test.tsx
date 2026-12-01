import { afterEach, beforeEach, expect, it, vi } from 'vitest';
import { act, cleanup, fireEvent, render, screen, waitFor, within } from '@testing-library/react';
import { Attachment } from './attachments';
import { fileSource, imageSource, type AttachmentSource } from '@/lib/attachments';

const png = 'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+aE1sAAAAASUVORK5CYII=';
const request = vi.fn();
const createObjectURL = vi.fn();
const revokeObjectURL = vi.fn();
const originalCreate = Object.getOwnPropertyDescriptor(URL, 'createObjectURL');
const originalRevoke = Object.getOwnPropertyDescriptor(URL, 'revokeObjectURL');
const localImage = { kind: 'local', path: 'D:/图片/设计%20图.png', name: '设计图.png', image: true } satisfies AttachmentSource;

beforeEach(() => {
  request.mockReset(); createObjectURL.mockReset().mockReturnValue('blob:fixture-image'); revokeObjectURL.mockReset();
  vi.stubGlobal('fetch', request);
  Object.defineProperty(URL, 'createObjectURL', { configurable: true, value: createObjectURL });
  Object.defineProperty(URL, 'revokeObjectURL', { configurable: true, value: revokeObjectURL });
});
afterEach(() => {
  cleanup(); vi.unstubAllGlobals(); vi.restoreAllMocks();
  if (originalCreate) Object.defineProperty(URL, 'createObjectURL', originalCreate); else Reflect.deleteProperty(URL, 'createObjectURL');
  if (originalRevoke) Object.defineProperty(URL, 'revokeObjectURL', originalRevoke); else Reflect.deleteProperty(URL, 'revokeObjectURL');
});

it('本机图片使用鉴权请求和 Blob 缩略图，流式同源更新不重读，弹窗关闭归还焦点并释放 URL', async () => {
  request.mockResolvedValue(new Response('image bytes', { headers: { 'Content-Type': 'image/png' } }));
  const { rerender, unmount } = render(<Attachment source={localImage} />);
  const thumbnail = await screen.findByRole('button', { name: '放大图片：设计图.png' });
  expect(request).toHaveBeenCalledTimes(1);
  expect(request.mock.calls[0][1].credentials).toBe('same-origin');
  expect(new URL(request.mock.calls[0][0], 'http://localhost').searchParams.get('path')).toBe(localImage.path);
  expect(screen.getByRole('img').getAttribute('src')).toBe('blob:fixture-image');
  rerender(<Attachment source={{ ...localImage }} />);
  expect(request).toHaveBeenCalledTimes(1);
  fireEvent.click(thumbnail);
  expect(within(screen.getByRole('dialog')).getByRole('img')).toBeTruthy();
  fireEvent.click(screen.getByRole('button', { name: '关闭附件预览' }));
  await waitFor(() => expect(document.activeElement).toBe(thumbnail));
  unmount();
  expect(revokeObjectURL).toHaveBeenCalledWith('blob:fixture-image');
  expect(request.mock.calls[0][1].signal.aborted).toBe(true);
});

it('远端图片默认不外联，用户点击后才生成无 referrer 图片并可放大', () => {
  const { container } = render(<Attachment source={imageSource('https://example.com/image.png', undefined, '远端图')} />);
  expect(container.querySelector('img')).toBeNull();
  expect(request).not.toHaveBeenCalled();
  fireEvent.click(screen.getByRole('button', { name: '加载图片' }));
  expect(screen.getByRole('img').getAttribute('src')).toBe('https://example.com/image.png');
  expect(screen.getByRole('img').getAttribute('referrerpolicy')).toBe('no-referrer');
  fireEvent.click(screen.getByRole('button', { name: '放大图片：远端图' }));
  expect(within(screen.getByRole('dialog')).getByRole('img').getAttribute('src')).toBe('https://example.com/image.png');
  expect(request).not.toHaveBeenCalled();
});

it('安全 data 图片直接显示，SVG 数据只提示不可用且不创建图片或请求', () => {
  const { rerender, container } = render(<Attachment source={imageSource(`data:image/png;base64,${png}`)} />);
  expect(screen.getByRole('img').getAttribute('src')).toContain('data:image/png;base64,');
  rerender(<Attachment source={imageSource('data:image/svg+xml;base64,PHN2Zz48L3N2Zz4=')} />);
  expect(container.querySelector('img')).toBeNull();
  expect(screen.getByText(/仅支持 PNG/)).toBeTruthy();
  expect(request).not.toHaveBeenCalled();
});

it('文本文件只在点击后读取，HTML 内容作为纯文本预览', async () => {
  request.mockResolvedValue(new Response('<script>不执行</script>\n中文内容', { headers: { 'Content-Type': 'text/plain; charset=utf-8' } }));
  render(<Attachment source={fileSource('D:/资料/说明.html')} />);
  expect(request).not.toHaveBeenCalled();
  fireEvent.click(screen.getByRole('button', { name: '预览文件：说明.html' }));
  expect(await screen.findByText(/<script>不执行<\/script>/)).toBeTruthy();
  expect(document.querySelector('script')).toBeNull();
});

it('415、文件丢失与过期登录都有清楚反馈，错误 JSON 不被当作预览正文', async () => {
  request.mockResolvedValueOnce(new Response(JSON.stringify({ error: '不支持预览' }), { status: 415 }));
  const { rerender } = render(<Attachment source={fileSource('D:/资料/未知格式.bin')} />);
  fireEvent.click(screen.getByRole('button', { name: '预览文件：未知格式.bin' }));
  expect(await screen.findByText(/此文件暂不支持预览/)).toBeTruthy();
  request.mockResolvedValueOnce(new Response(JSON.stringify({ error: '文件已不存在' }), { status: 404 }));
  rerender(<Attachment source={fileSource('D:/资料/已删除.txt')} />);
  fireEvent.click(screen.getByRole('button', { name: '预览文件：已删除.txt' }));
  expect(await screen.findByText('文件已不存在')).toBeTruthy();
  expect(createObjectURL).not.toHaveBeenCalled();
  request.mockResolvedValueOnce(new Response(JSON.stringify({ error: '未登录' }), { status: 401 }));
  rerender(<Attachment source={localImage} />);
  expect(await screen.findByText('登录已过期，请刷新页面后重试。')).toBeTruthy();
});

it('预览中切换附件取消旧请求，SVG 文件由后端以纯文本展示源码', async () => {
  request.mockImplementationOnce(() => new Promise(() => {}));
  const { rerender } = render(<Attachment source={fileSource('D:/一.txt')} />);
  fireEvent.click(screen.getByRole('button', { name: '预览文件：一.txt' }));
  const signal = request.mock.calls[0][1].signal;
  request.mockResolvedValue(new Response('<svg><script>不执行</script></svg>', { headers: { 'Content-Type': 'text/plain; charset=utf-8' } }));
  rerender(<Attachment source={fileSource('D:/二.svg')} />);
  expect(signal.aborted).toBe(true);
  fireEvent.click(screen.getByRole('button', { name: '预览文件：二.svg' }));
  expect(await screen.findByText('<svg><script>不执行</script></svg>')).toBeTruthy();
  expect(document.querySelector('script')).toBeNull();
  expect(document.querySelector('a[download]')).toBeNull();
  expect(screen.getByRole('button', { name: '下载原文件' })).toBeTruthy();
  expect(request.mock.calls.every(([url]) => !new URL(url, 'http://localhost').searchParams.has('download'))).toBe(true);
});

it('图片读取在卸载后完成也不会创建或遗留 Blob URL', async () => {
  let finish!: (response: Response) => void;
  request.mockImplementation(() => new Promise<Response>(resolve => { finish = resolve; }));
  const { unmount } = render(<Attachment source={localImage} />);
  const signal = request.mock.calls[0][1].signal;
  unmount();
  await act(async () => { finish(new Response('late image', { headers: { 'Content-Type': 'image/png' } })); });
  expect(signal.aborted).toBe(true);
  expect(createObjectURL).not.toHaveBeenCalled();
});

it('压缩图先显示，主动查看原图才读取原始文件，返回后重新使用预览接口', async () => {
  request.mockImplementation(async (url: string) => new Response('image', { headers: {
    'Content-Type': 'image/png', 'X-Image-Preview': new URL(url, 'http://localhost').searchParams.has('preview') ? 'compressed' : 'original',
  } }));
  render(<Attachment source={localImage} />);
  fireEvent.click(await screen.findByRole('button', { name: '放大图片：设计图.png' }));
  expect(new URL(request.mock.calls[0][0], 'http://localhost').searchParams.get('preview')).toBe('image');
  fireEvent.click(screen.getByRole('button', { name: '查看原图' }));
  await screen.findByText('正在查看原图');
  await waitFor(() => expect(request).toHaveBeenCalledTimes(2));
  expect(new URL(request.mock.calls[1][0], 'http://localhost').searchParams.has('preview')).toBe(false);
  await waitFor(() => expect((screen.getByRole('button', { name: '返回压缩图' }) as HTMLButtonElement).disabled).toBe(false));
  fireEvent.click(screen.getByRole('button', { name: '返回压缩图' }));
  await waitFor(() => expect(request).toHaveBeenCalledTimes(3));
  expect(new URL(request.mock.calls[2][0], 'http://localhost').searchParams.get('preview')).toBe('image');
});

it('大文件下载先查大小，取消不读正文，大小变化时重新确认，浏览器下载使用原件地址', async () => {
  let size = 30 * 1024 * 1024;
  request.mockImplementation(async (url: string) => String(url).includes('/info?')
    ? new Response(JSON.stringify({ size }), { headers: { 'Content-Type': 'application/json' } })
    : new Response('unsupported', { status: 415 }));
  const clicks: { href: string; download: string }[] = [];
  vi.spyOn(HTMLAnchorElement.prototype, 'click').mockImplementation(function (this: HTMLAnchorElement) { clicks.push({ href: this.href, download: this.download }); });
  render(<Attachment source={fileSource('D:/资料/report.pdf')} />);
  fireEvent.click(screen.getByRole('button', { name: '预览文件：report.pdf' }));
  await screen.findByText('此文件暂不支持预览。');
  fireEvent.click(screen.getByRole('button', { name: '下载原文件' }));
  await screen.findByText(/30.0 MiB/);
  fireEvent.click(screen.getByRole('button', { name: '取消下载' }));
  expect(clicks).toEqual([]);
  fireEvent.click(screen.getByRole('button', { name: '下载原文件' }));
  await screen.findByText(/30.0 MiB/);
  size = 32 * 1024 * 1024;
  fireEvent.click(screen.getByRole('button', { name: '确认下载' }));
  await screen.findByText(/32.0 MiB/); expect(clicks).toEqual([]);
  await waitFor(() => expect((screen.getByRole('button', { name: '确认下载' }) as HTMLButtonElement).disabled).toBe(false));
  fireEvent.click(screen.getByRole('button', { name: '确认下载' }));
  await waitFor(() => expect(clicks).toHaveLength(1));
  const url = new URL(clicks[0].href);
  expect(url.searchParams.get('download')).toBe('1');
  expect(url.searchParams.get('confirmedSize')).toBe(String(size));
  expect(url.searchParams.has('preview')).toBe(false);
  expect(clicks[0].download).toBe('report.pdf');
});
