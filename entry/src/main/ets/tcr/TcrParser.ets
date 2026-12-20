/**
 * TCR 文件解析统一入口。
 *
 * 流程（对应 calibre 的 tcr_input.py）：
 *   1. TcrDecoder.decompress 解压 8-Bit 码表压缩
 *   2. TcrDecoder.decode 自动探测编码并解码为文本
 *   3. TcrTextConverter.convert 分段、识别标题并生成 HTML
 */
import { TcrParseResult, TocItem, emptyResult } from './TcrTypes';
import { TcrDecoder, TcrDecoded } from './TcrDecoder';
import { TcrTextConverter } from './TcrTextConverter';
import { TcrFileUtil } from './TcrFileUtil';

export class TcrParser {

  /** 从路径或 URI 读取并解析 TCR 文件。 */
  static async parseFile(pathOrUri: string): Promise<TcrParseResult> {
    try {
      const data: Uint8Array = TcrFileUtil.readBytes(pathOrUri);
      return await TcrParser.parseBytes(data, TcrFileUtil.fileName(pathOrUri));
    } catch (e) {
      const result: TcrParseResult = emptyResult();
      result.error = '读取文件失败：' + String(e);
      return result;
    }
  }

  /** 解析 TCR 字节流。 */
  static async parseBytes(data: Uint8Array, fileName: string): Promise<TcrParseResult> {
    const result: TcrParseResult = emptyResult();
    try {
      // 1) 解压
      const raw: Uint8Array = TcrDecoder.decompress(data);
      if (raw.length === 0) {
        throw new Error('TCR 解压后内容为空');
      }

      // 2) 解码
      const decoded: TcrDecoded = TcrDecoder.decode(raw);

      // 3) 文本 -> HTML
      const converted = TcrTextConverter.convert(decoded.text);

      // 4) 标题：优先使用识别到的章节标题，否则用文件名
      result.title = converted.title.length > 0 ? converted.title : fileName.replace(/\.tcr$/i, '');
      result.encoding = decoded.encoding;
      result.originalSize = data.length;
      result.textSize = raw.length;
      result.success = true;
      result.html = TcrParser.wrapHtml(result, converted.html, converted.toc);
    } catch (e) {
      result.success = false;
      result.error = String(e);
    }
    return result;
  }

  /** 生成完整 HTML（含样式、书名信息、目录）。 */
  static wrapHtml(result: TcrParseResult, bodyHtml: string, toc: Array<TocItem>): string {
    let head: string = '<div class="book-header">';
    head += `<div class="book-title">${TcrTextConverter.escape(result.title)}</div>`;
    head += `<div class="book-meta">编码：${TcrTextConverter.escape(result.encoding)} · `
      + `原文 ${result.textSize} 字节 · TCR ${result.originalSize} 字节</div>`;
    head += '</div>';

    let tocHtml: string = '';
    if (toc.length > 0) {
      tocHtml = '<details class="toc" open><summary>目录</summary><ol>';
      for (let i: number = 0; i < toc.length; i++) {
        const item: TocItem = toc[i];
        tocHtml += `<li><a href="#${item.id}">${TcrTextConverter.escape(item.text)}</a></li>`;
      }
      tocHtml += '</ol></details>';
    }

    const body: string = head + tocHtml + '<article>' + bodyHtml + '</article>';

    return '<!DOCTYPE html><html><head><meta charset="utf-8">'
      + '<meta name="viewport" content="width=device-width,initial-scale=1">'
      + '<style>'
      + 'body{font-family:-apple-system,"Noto Sans CJK SC",sans-serif;line-height:1.75;'
      + 'color:#222;background:#fff;margin:0;padding:16px;font-size:17px;overflow-wrap:break-word}'
      + '.book-header{border-bottom:1px solid #e5e5e5;padding-bottom:12px;margin-bottom:16px}'
      + '.book-title{font-size:24px;font-weight:bold;color:#1a1a1a}'
      + '.book-meta{color:#999;font-size:12px;margin-top:6px}'
      + '.toc{background:#f7f7f7;border:1px solid #e5e5e5;border-radius:6px;'
      + 'padding:10px 14px;margin-bottom:18px}'
      + '.toc summary{cursor:pointer;font-weight:bold;color:#333}'
      + '.toc ol{margin:8px 0 0 0;padding-left:22px}'
      + '.toc li{margin:4px 0}'
      + '.toc a{color:#2468a2;text-decoration:none}'
      + 'p{margin:0 0 0.9em 0}'
      + 'h2,h3{margin:1.1em 0 0.5em;color:#1a1a1a}'
      + 'a{color:#2468a2}'
      + '</style></head><body>' + body + '</body></html>';
  }
}
