/** HTTPS 使用 Clipboard API，内网 HTTP 继续使用选区复制；完成后还原焦点和滚动位置。 */
export async function copyText(value: string): Promise<void> {
  if (navigator.clipboard?.writeText) {
    try { await navigator.clipboard.writeText(value); return; } catch { /* 内网或权限受限时使用兼容复制。 */ }
  }
  const previous = document.activeElement;
  const field = document.createElement('textarea');
  field.value = value; field.style.position = 'fixed'; field.style.opacity = '0'; field.setAttribute('aria-hidden', 'true');
  document.body.append(field); field.select();
  try { if (!document.execCommand('copy')) throw new Error('复制失败'); }
  finally { field.remove(); if (previous instanceof HTMLElement) previous.focus({ preventScroll: true }); }
}
