import type { RecordData } from './types';

export const maxAttachments = 8;
export const largeFileThreshold = 20 * 1024 * 1024;
export interface OutgoingAttachment {
  id: string; name: string; size: number; image: boolean;
  file?: File; uploaded?: RecordData;
}
export function fileSize(bytes: number): string {
  if (bytes < 1024) return `${bytes} B`;
  if (bytes < 1024 * 1024) return `${(bytes / 1024).toFixed(1)} KiB`;
  return `${(bytes / 1024 / 1024).toFixed(1)} MiB`;
}

/** 上传与正式发送分开：稳定附件编号支持失败重试，文件使用二进制正文，避免 base64 膨胀。
 * 成功回执必须匹配会话和编号，不能把其他会话的路径带入本次发送。 */
export async function uploadAttachment(threadId: string, item: OutgoingAttachment, signal: AbortSignal): Promise<RecordData> {
  if (!item.file) throw new Error(`请重新选择附件：${item.name}`);
  const query = new URLSearchParams({ name: item.name, ...(item.image ? { image: '1' } : {}) });
  const response = await fetch(`/api/threads/${encodeURIComponent(threadId)}/attachments/${encodeURIComponent(item.id)}?${query}`, {
    method: 'POST', credentials: 'same-origin', headers: { 'Content-Type': 'application/octet-stream' }, body: item.file, signal,
  });
  let result: RecordData = {};
  try { result = await response.json(); } catch { /* 无效响应统一作为失败，保留附件草稿以便重试。 */ }
  if (!response.ok) throw new Error(typeof result.error === 'string' ? result.error : result.error?.message || `附件上传失败（${response.status}）`);
  const value = result.attachment;
  if (value?.id !== item.id || value.threadId !== threadId || typeof value.path !== 'string') throw new Error('附件上传回执无效，请重试。');
  return value;
}
