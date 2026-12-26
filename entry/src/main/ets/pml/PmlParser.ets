/**
 * PML 解析入口（门面）。
 *
 * 职责：
 *   1. 读取文件字节并按 cp1252 / UTF-8 解码（PML 规范使用 Latin-1/cp1252）；
 *   2. 调用 PmlHtmlizer 完成 PML → HTML 转换；
 *   3. 输出可直接交给 ArkWeb 渲染的完整 HTML，以及元数据与目录。
 */
import { PmlHtmlizer } from './PmlHtmlizer';
import { PmlMetadata, PmlParseResult } from './PmlTypes';
import { PmlTextDecoder } from './PmlTextDecoder';

export class PmlParser {

  /** 解析 PML 字节流。 */
  static parseBytes(bytes: Uint8Array): PmlParseResult {
    return PmlParser.parseText(PmlTextDecoder.decode(bytes));
  }

  /** 解析 PML 文本。 */
  static parseText(pml: string): PmlParseResult {
    const result: PmlParseResult = new PmlParseResult();
    try {
      const hizer: PmlHtmlizer = new PmlHtmlizer();
      const metadata: PmlMetadata = hizer.extractMetadata(pml);
      const html: string = hizer.parse(pml);
      result.html = html;
      result.metadata = metadata;
      result.toc = hizer.getToc();
      result.success = true;
    } catch (e) {
      result.success = false;
      result.error = String(e);
      result.html = '';
    }
    return result;
  }

  // ============================================================
  // HTML 包装
  // ============================================================

  /**
   * 把正文片段包装成完整 HTML。
   * 注意：不使用 <base href>，因为带 base 后页内 "#锚点" 链接会被解析成另一份文档
   * （目录页、章节跳转全部失效）。图片的相对路径改为在包装阶段直接补全为绝对路径。
   * @param bodyHtml PmlHtmlizer 输出的正文片段
   * @param baseHref 图片所在目录，形如 file:///data/.../，为空则不处理
   */
  static wrapHtml(bodyHtml: string, baseHref: string): string {
    const body: string = baseHref.length > 0 ? PmlParser.prefixImageSrc(bodyHtml, baseHref) : bodyHtml;
    const head: string = '<!DOCTYPE html><html><head><meta charset="utf-8">' +
      '<meta name="viewport" content="width=device-width,initial-scale=1,maximum-scale=3">' +
      '<style>' + PmlParser.readerCss() + '</style></head><body>';
    return head + body + '</body></html>';
  }

  /** 给 \m 生成的 <img> 相对路径补上基准目录。 */
  private static prefixImageSrc(html: string, baseHref: string): string {
    const token: string = '<img class="pml-img" src="';
    const out: string[] = [];
    let i: number = 0;
    while (true) {
      const s: number = html.indexOf(token, i);
      if (s < 0) {
        out.push(html.substring(i));
        break;
      }
      const e: number = html.indexOf('"', s + token.length);
      if (e < 0) {
        out.push(html.substring(i));
        break;
      }
      const src: string = html.substring(s + token.length, e);
      const absolute: boolean = src.indexOf('http://') === 0 || src.indexOf('https://') === 0 ||
        src.indexOf('file://') === 0 || src.indexOf('/') === 0;
      out.push(html.substring(i, s + token.length));
      out.push(absolute ? src : baseHref + src);
      i = e;
    }
    return out.join('');
  }

  /** 阅读区样式。 */
  private static readerCss(): string {
    return [
      'html{-webkit-text-size-adjust:100%}',
      'body{margin:0;padding:14px 16px 40px;background:#fff;color:#222;',
      'font-family:Georgia,"Noto Serif","Songti SC",serif;font-size:18px;line-height:1.75}',
      '.ln{margin:0 0 .62em}',
      '.pml-head{font-family:"Noto Serif","Songti SC",serif;font-size:1.32em;font-weight:700;',
      'line-height:1.4;margin:1.15em 0 .55em}',
      'h1.pml-head{font-size:1.45em}',
      '.pml-center{text-align:center}',
      '.pml-right{text-align:right}',
      '.pml-left{margin-left:5%}',
      'a.pml-link{color:#0a58ca;text-decoration:none}',
      '.pml-b{font-weight:700}',
      '.pml-i{font-style:italic}',
      '.pml-u{text-decoration:underline}',
      '.pml-d{text-decoration:line-through}',
      '.pml-l{font-size:150%}',
      '.pml-k{font-size:75%;font-variant:small-caps}',
      '.pml-hr{border:0;border-top:1px solid #ccc;margin:1em auto}',
      '.pml-pb{height:1.1em;border-top:1px dashed #e2e2e2;margin:1.1em 0}',
      '.pml-empty{height:.55em;margin:0}',
      '.pml-note{border-left:3px solid #d9d9d9;padding:.15em 0 .15em .7em;margin:.9em 0;',
      'font-size:.92em;color:#444}',
      '.pml-note small{color:#888}',
      '.pml-img{max-width:100%;height:auto}',
      'img{max-width:100%}'
    ].join('');
  }

  /** 初始欢迎页。 */
  static buildWelcomeHtml(): string {
    return '<!DOCTYPE html><html><head><meta charset="utf-8">' +
      '<meta name="viewport" content="width=device-width,initial-scale=1,maximum-scale=3">' +
      '<style>' +
      'html{-webkit-text-size-adjust:100%}' +
      'body{margin:0;padding:clamp(12px,4vw,28px);font-family:sans-serif;' +
      'color:#555;font-size:clamp(18px,4.6vw,30px);line-height:1.55}' +
      'h2{font-size:clamp(24px,6.5vw,42px);color:#222;margin:0 0 .6em}' +
      'p{margin:.5em 0}ul{margin:.6em 0;padding-left:1.4em}li{margin:.35em 0}' +
      'b{color:#222}' +
      '.tip{margin-top:1.4em;font-size:clamp(13px,3.2vw,18px);color:#888}' +
      '</style></head><body>' +
      '<h2>PmlApp</h2>' +
      '<p>Palm Markup Language 阅读器，解析器基于 calibre 的 PML_HTMLizer 改写。</p>' +
      '<ul>' +
      '<li><b>打开PML文件</b> - 从存储选择任意 .pml 文件</li>' +
      '<li><b>爱丽丝梦游仙境</b> - 内置样例 alice_in_wonderland.pml</li>' +
      '<li><b>时间机器</b> - 内置样例 the_time_machine.pml</li>' +
      '</ul>' +
      '<p class="tip">ArkTS native port of calibre PML parser</p>' +
      '</body></html>';
  }
}
