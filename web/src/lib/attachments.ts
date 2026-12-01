import type { RecordData } from './types';

/** 附件来源先分类再渲染，防止把自定义协议、外网地址或文件引用误当成本机路径。 */
export type AttachmentSource =
  | { kind: 'local'; path: string; name: string; image: boolean }
  | { kind: 'remote'; url: string; name: string; image: true }
  | { kind: 'data'; url: string; name: string; image: true }
  | { kind: 'unavailable'; name: string; reason: string; image: boolean };

const rasterTypes = new Set(['image/png', 'image/jpeg', 'image/gif', 'image/webp']);
const rasterExtension = /\.(?:png|jpe?g|gif|webp)$/i;
const drivePath = /^[a-z]:[\\/]/i;
const scheme = /^[a-z][a-z\d+.-]*:/i;

function decodePath(value: string): string {
  // 仅解码一次；加号是合法文件名的一部分，不能使用表单参数的“+ 变空格”规则。
  try { return decodeURIComponent(value); } catch { return value; }
}

function normalizeAbsolute(value: string): string | null {
  const normalized = value.replace(/\\/g, '/');
  if (normalized.startsWith('//')) return null;
  const drive = /^[a-z]:\//i.test(normalized) ? normalized.slice(0, 2) : '';
  if (!drive && !normalized.startsWith('/')) return null;
  const parts: string[] = [];
  for (const part of normalized.slice(drive ? 3 : 1).split('/')) {
    if (!part || part === '.') continue;
    if (part === '..') parts.pop();
    else parts.push(part);
  }
  return (drive ? drive + '/' : '/') + parts.join('/');
}

/** 解析 Markdown 本机文件引用，最终只把绝对路径交给后端；行号只用于定位而不属于文件名。 */
export function resolveLocalPath(value: unknown, cwd?: string, rawPath = false): string | null {
  if (typeof value !== 'string' || !value.trim()) return null;
  let path = value.trim();
  if (path.startsWith('#') || path.startsWith('?') || /[\u0000-\u001f\u007f]/.test(path)) return null;
  if (/^file:/i.test(path)) {
    try {
      const url = new URL(path);
      // 只读本机文件，file://server 与 //server 都不是本机绝对路径。
      if (url.hostname && url.hostname !== 'localhost') return null;
      path = decodePath(url.pathname);
      if (/^\/[a-z]:\//i.test(path)) path = path.slice(1);
    } catch { return null; }
  } else {
    // 协议里的 path 是真实文件名；只有 Markdown URL 才解码，避免把“截图%20.png”改名。
    if (!rawPath) path = decodePath(path);
    if (scheme.test(path) && !drivePath.test(path)) return null;
  }
  if (/[\u0000-\u001f\u007f]/.test(path)) return null;
  if (!rawPath) path = path.replace(/#L\d+(?:C\d+)?(?:-L?\d+(?:C\d+)?)?$/i, '').replace(/:\d+(?::\d+)?$/, '');
  const absolute = normalizeAbsolute(path);
  if (absolute) return absolute;
  if (!cwd || scheme.test(path) || path.startsWith('//') || path.startsWith('\\\\')) return null;
  const base = normalizeAbsolute(cwd);
  return base ? normalizeAbsolute(base + '/' + path) : null;
}

export function attachmentName(path: string): string {
  return path.replace(/\\/g, '/').split('/').filter(Boolean).at(-1) || '附件';
}

/** 栅格 data URL 与生成工具的裸 base64 都必须有正确图片签名，不能只信任 MIME 声明。 */
function base64ImageType(base64: string): string | null {
  if (!base64 || !/^[a-z\d+/]*={0,2}$/i.test(base64) || base64.length % 4 === 1) return null;
  if (base64.includes('=') && base64.length % 4 !== 0) return null;
  try {
    const prefix = base64.slice(0, 64);
    const bytes = atob(prefix.padEnd(Math.ceil(prefix.length / 4) * 4, '='));
    if (bytes.startsWith('\x89PNG\r\n\x1a\n')) return 'image/png';
    if (bytes.startsWith('\xff\xd8\xff')) return 'image/jpeg';
    if (bytes.startsWith('GIF87a') || bytes.startsWith('GIF89a')) return 'image/gif';
    if (bytes.startsWith('RIFF') && bytes.slice(8, 12) === 'WEBP') return 'image/webp';
  } catch { /* 无效 base64 统一回退为不可用，不交给浏览器解释其他内容。 */ }
  return null;
}

export function safeImageData(value: string, allowBare = false): string | null {
  const data = /^data:(image\/(?:png|jpeg|gif|webp));base64,([a-z\d+/]*={0,2})$/i.exec(value);
  if (data) return base64ImageType(data[2]) === data[1].toLowerCase() ? `data:${data[1].toLowerCase()};base64,${data[2]}` : null;
  if (allowBare) {
    const mime = base64ImageType(value);
    if (mime) return `data:${mime};base64,${value}`;
  }
  return null;
}

export function imageSource(value: unknown, cwd?: string, label = '图片', options: { allowBare?: boolean; rawPath?: boolean } = {}): AttachmentSource {
  const unavailable: AttachmentSource = { kind: 'unavailable', image: true, name: label, reason: '这张图片没有可读取的本机路径或受支持的图片数据。' };
  if (typeof value !== 'string' || !value.trim()) return unavailable;
  const text = value.trim();
  const data = safeImageData(text, options.allowBare);
  if (data) return { kind: 'data', image: true, name: label, url: data };
  if (/^data:/i.test(text)) return { ...unavailable, reason: '仅支持 PNG、JPEG、GIF 和 WebP 图片数据。' };
  if (/^https?:/i.test(text)) {
    try {
      const url = new URL(text);
      if (!url.hostname || url.username || url.password) return unavailable;
      return { kind: 'remote', image: true, name: label, url: url.href };
    } catch { return unavailable; }
  }
  // 生成工具的 result 是内联数据，不把无法识别的长 base64 当成相对文件路径请求。
  if (options.allowBare && !drivePath.test(text) && !/^(?:file:|\/|\.\.?[\\/])/i.test(text)) return unavailable;
  const path = resolveLocalPath(text, cwd, options.rawPath);
  return path ? { kind: 'local', image: true, path, name: label === '图片' ? attachmentName(path) : label } : unavailable;
}

export function fileSource(value: unknown, cwd?: string, label?: string, rawPath = false): AttachmentSource {
  const path = resolveLocalPath(value, cwd, rawPath);
  return path ? { kind: 'local', path, name: label || attachmentName(path), image: rasterExtension.test(path) }
    : { kind: 'unavailable', image: false, name: label || '文件', reason: '缺少可解析的本机文件路径，请在 Codex 桌面查看。' };
}

export function userAttachment(part: RecordData, cwd?: string): AttachmentSource | null {
  if (part.type === 'localImage') return imageSource(part.path, cwd, '图片', { rawPath: true });
  if (part.type === 'image') return part.url ? imageSource(part.url, cwd)
    : { kind: 'unavailable', image: true, name: '图片', reason: '这张图片仅保留了文件引用，当前无法直接读取。' };
  if (part.type === 'mention') return fileSource(part.path, cwd, part.name, true);
  return null;
}

export function toolAttachments(item: RecordData, cwd?: string): AttachmentSource[] {
  if (item.type === 'imageView') return [imageSource(item.path, cwd, '图片', { rawPath: true })];
  if (item.type === 'imageGeneration') {
    // 内联有效图片不依赖临时文件仍然存在；否则优先使用保存路径，忽略迁移期间的空 result。
    if (typeof item.result === 'string' && safeImageData(item.result.trim(), true)) return [imageSource(item.result, cwd, '生成的图片', { allowBare: true })];
    if (typeof item.savedPath === 'string' && item.savedPath.trim()) return [imageSource(item.savedPath, cwd, '生成的图片', { rawPath: true })];
    if (typeof item.result === 'string' && item.result.trim()) return [imageSource(item.result, cwd, '生成的图片', { allowBare: true })];
    if (item.fileId) return [{ kind: 'unavailable', image: true, name: '生成的图片', reason: '这张图片仅保留了文件引用，当前无法直接读取。' }];
  }
  const content = item.type === 'dynamicToolCall' ? item.contentItems : item.type === 'functionCallOutput' ? item.output : null;
  if (Array.isArray(content)) return content.filter(part => part?.type === 'inputImage' || part?.type === 'input_image').map(part =>
    part.imageUrl || part.image_url ? imageSource(part.imageUrl || part.image_url, cwd)
      : { kind: 'unavailable', image: true, name: '图片', reason: '这张图片仅保留了文件引用，当前无法直接读取。' });
  return [];
}

export function fileUrl(path: string, options: Record<string, string> = {}): string {
  const params = new URLSearchParams({ path, ...options });
  return '/api/files?' + params.toString();
}

export class FileRequestError extends Error {
  constructor(message: string, public status: number) { super(message); }
}

/** 文件和登录接口共用 Cookie；先判断 HTTP 结果，错误 JSON 不能被当作图片或文件内容。 */
export async function requestFile(path: string, signal?: AbortSignal, options: Record<string, string> = {}): Promise<Response> {
  const response = await fetch(fileUrl(path, options), { credentials: 'same-origin', cache: 'no-store', signal });
  if (!response.ok) {
    let body: RecordData = {};
    try { body = await response.json(); } catch { /* 非 JSON 网关错误保留清楚的回退提示。 */ }
    const detail = typeof body.error === 'string' ? body.error : body.error?.message;
    throw new FileRequestError(response.status === 401 ? '登录已过期，请刷新页面后重试。' : detail || `读取文件失败（${response.status}），请稍后重试。`, response.status);
  }
  return response;
}

export function responseImage(response: Response): boolean {
  return rasterTypes.has((response.headers.get('Content-Type') || '').split(';')[0].trim().toLowerCase());
}

