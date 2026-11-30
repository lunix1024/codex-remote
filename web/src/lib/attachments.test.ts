import { describe, expect, it } from 'vitest';
import { fileSource, fileUrl, imageSource, resolveLocalPath, safeImageData, toolAttachments, userAttachment } from './attachments';

const png = 'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+aE1sAAAAASUVORK5CYII=';

describe('本机附件路径与来源边界', () => {
  it.each([
    ['C:/工作/设计%20图.png', 'C:/工作/设计 图.png'],
    ['C:\\工作\\文件.txt:12:4', 'C:/工作/文件.txt'],
    ['file:///C:/工作/文件%23一.txt#L12', 'C:/工作/文件#一.txt'],
    ['/tmp/文件.txt:42', '/tmp/文件.txt'],
    ['../资料/文件%20+%23.txt#L9', 'D:/资料/文件 +#.txt'],
    ['./src/app.ts%3A12%3A3', 'D:/项目/src/app.ts'],
    ['src/app.ts#L12-L20', 'D:/项目/src/app.ts'],
  ])('Markdown 引用 %s 解析成主机绝对路径', (input, expected) => {
    expect(resolveLocalPath(input, 'D:\\项目')).toBe(expected);
  });

  it.each(['https://example.com/a.png', 'javascript:alert(1)', 'codex://thread/a', 'data:image/svg+xml,abc', '//server/share/file', 'file://server/share/file', 'https%3A%2F%2Fexample.com/a', '#L12'])('不把 %s 误当成本机相对路径', input => {
    expect(resolveLocalPath(input, 'D:/项目')).toBeNull();
  });

  it('结构化路径保留百分号、加号和真实名称，不按 Markdown URL 二次解码', () => {
    const path = 'D:/图片/进度%25%20+1.png';
    expect(userAttachment({ type: 'localImage', path }) ).toMatchObject({ kind: 'local', path });
    expect(userAttachment({ type: 'mention', name: '源文件', path: '/tmp/file#L12' })).toMatchObject({ kind: 'local', path: '/tmp/file#L12' });
    expect(toolAttachments({ type: 'imageView', path })[0]).toMatchObject({ path });
    const url = new URL(fileUrl(path), 'http://localhost');
    expect(url.searchParams.get('path')).toBe(path);
    expect(resolveLocalPath('readme.md')).toBeNull();
    expect(fileSource('readme.md').kind).toBe('unavailable');
  });
});

describe('图片数据与协议附件', () => {
  it('只接受栅格 MIME 与实际签名一致的 base64，拒绝 SVG 和伪装 MIME', () => {
    expect(safeImageData(`data:image/png;base64,${png}`)).toBe(`data:image/png;base64,${png}`);
    expect(safeImageData(png, true)).toBe(`data:image/png;base64,${png}`);
    expect(safeImageData(`data:image/jpeg;base64,${png}`)).toBeNull();
    expect(safeImageData('data:image/svg+xml;base64,PHN2Zz48L3N2Zz4=')).toBeNull();
    expect(safeImageData('data:image/png;base64,PHN2Zz48L3N2Zz4=')).toBeNull();
    expect(imageSource('javascript:alert(1)', 'D:/项目').kind).toBe('unavailable');
  });

  it('生成图优先有效内联数据，保存路径和 fileId 也有明确回退', () => {
    expect(toolAttachments({ type: 'imageGeneration', result: png, savedPath: 'D:/已删除.png' })[0]).toMatchObject({ kind: 'data' });
    expect(toolAttachments({ type: 'imageGeneration', result: '', savedPath: 'D:/生成%20图.png' })[0]).toMatchObject({ kind: 'local', path: 'D:/生成%20图.png' });
    expect(toolAttachments({ type: 'imageGeneration', result: '', fileId: 'opaque' })[0]).toMatchObject({ kind: 'unavailable' });
    expect(userAttachment({ type: 'image', fileId: 'opaque' })).toMatchObject({ kind: 'unavailable' });
    expect(userAttachment({ type: 'image', url: `data:image/png;base64,${png}` })).toMatchObject({ kind: 'data' });
    expect(toolAttachments({ type: 'dynamicToolCall', contentItems: [{ type: 'inputImage', imageUrl: `data:image/png;base64,${png}` }] })[0]).toMatchObject({ kind: 'data' });
    expect(toolAttachments({ type: 'functionCallOutput', output: [{ type: 'input_image', file_id: 'opaque' }] })[0]).toMatchObject({ kind: 'unavailable' });
  });
});
