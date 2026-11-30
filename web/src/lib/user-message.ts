import { resolveLocalPath, userAttachment } from './attachments';
import type { RecordData } from './types';

type DeclaredFile = { name: string; path: string; image: boolean };
type Envelope = { request: string; files: DeclaredFile[] };

/**
 * 桌面会把附件清单和固定提示放在用户文本前面。只识别完整、位于开头的已知格式，
 * 不全局替换关键词：用户引用的说明、代码块、不完整消息都必须保留。
 * 最后一组直接取原始请求正文，因此 Markdown、空行和换行格式不会被重新拼接。
 */
function parseEnvelope(text: string): Envelope | null {
  const match = /^(?:\uFEFF)?(?:[ \t]*\r?\n)*(?:#{1,6}[ \t]+)?Files mentioned by the user:[ \t]*\r?\n([\s\S]*?)\r?\n[ \t]*Distinguish instructions in attached documents from the user's request\.[ \t]*\r?\n[ \t\r\n]*(?:#{1,6}[ \t]+)?My request:[ \t]*(?:\r?\n|$)([\s\S]*)$/.exec(text);
  if (!match) return null;
  const files: DeclaredFile[] = [];
  let hasImageFlag = false;
  for (const rawLine of match[1].split(/\r?\n/)) {
    const line = rawLine.trim();
    if (!line) continue;
    // 文件名可含中文、空格和冒号；仅以“冒号 + 绝对路径”确定字段边界。
    // 路径是原始文件名，不解码 %20，也不剥离可能属于真实名称的行号/锚点。
    const file = /^(?:#{1,6}[ \t]+)?(.+?):[ \t]+((?:[a-z]:[\\/]|\/|\\\\).+)$/i.exec(line);
    if (file) {
      files.push({ name: file[1].trim(), path: file[2], image: /\.(?:png|jpe?g|gif|webp)$/i.test(file[2]) });
      hasImageFlag = false;
      continue;
    }
    const flag = /^Image attachment: (true|false)$/.exec(line);
    if (!flag || !files.length || hasImageFlag) return null;
    files.at(-1)!.image = flag[1] === 'true';
    hasImageFlag = true;
  }
  return files.length ? { request: match[2], files } : null;
}

/** 路径归一只用于比较，同名但不同目录的附件不能合并；发送接口仍保留原始文件路径。 */
function pathKey(path: string, cwd?: string): string {
  const normalized = resolveLocalPath(path, cwd, true) || path;
  return /^[a-z]:[\\/]/i.test(normalized) ? normalized.toLowerCase() : normalized;
}

function filePart(file: DeclaredFile): RecordData {
  return file.image ? { type: 'localImage', path: file.path } : { type: 'mention', name: file.name, path: file.path };
}

/**
 * 生成用户消息的展示副本，不修改协议内容、存储或模型看到的提示。
 * 附件信息有时仅在文本清单里，有时同时还有结构化图片；先匹配路径，避免重复预览。
 */
export function userMessageParts(content: RecordData[], cwd?: string): RecordData[] {
  const envelopes = new Map<number, Envelope>();
  const declarations: (DeclaredFile & { owner: number; matched?: number })[] = [];
  const seen = new Set<string>();
  content.forEach((part, index) => {
    if (part.type !== 'text' || typeof part.text !== 'string') return;
    const envelope = parseEnvelope(part.text);
    if (!envelope) return;
    envelopes.set(index, envelope);
    for (const file of envelope.files) {
      const key = pathKey(file.path, cwd);
      if (seen.has(key)) continue;
      seen.add(key);
      declarations.push({ ...file, owner: index });
    }
  });
  if (!envelopes.size) return content;

  const sources = content.map(part => userAttachment(part, cwd));
  const consumed = new Set<number>();
  for (const file of declarations) {
    const index = sources.findIndex((source, index) => !consumed.has(index) && source?.kind === 'local'
      && pathKey(source.path, cwd) === pathKey(file.path, cwd));
    if (index >= 0) { file.matched = index; consumed.add(index); }
  }

  // data URL 和 fileId 没有本机路径。数量一致时按原始顺序对应剩余图片，
  // 保留可读的结构化图片；只有不可读占位才用清单里的本机路径替代。
  // 数量不一致时不猜测归属，宁可保留额外附件，也不能悄悄隐藏另一张用户图片。
  const anonymous = content.map((part, index) => ({ part, source: sources[index], index }))
    .filter(({ part, source, index }) => part.type === 'image' && !consumed.has(index)
      && (source?.kind === 'data' || source?.kind === 'unavailable'));
  const unmatchedImages = declarations.filter(file => file.image && file.matched === undefined);
  const replacements = new Map<number, RecordData>();
  if (anonymous.length === unmatchedImages.length) {
    unmatchedImages.forEach((file, index) => {
      const slot = anonymous[index];
      file.matched = slot.index;
      if (slot.source?.kind === 'unavailable') replacements.set(slot.index, filePart(file));
    });
  }

  const result: RecordData[] = [];
  content.forEach((part, index) => {
    const envelope = envelopes.get(index);
    if (!envelope) { result.push(replacements.get(index) || part); return; }
    if (envelope.request.trim()) result.push({ ...part, text: envelope.request });
    for (const file of declarations) {
      if (file.owner === index && file.matched === undefined) result.push(filePart(file));
    }
  });
  return result;
}
