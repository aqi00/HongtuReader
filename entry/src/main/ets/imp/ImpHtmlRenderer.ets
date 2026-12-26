/**
 * IMP 正文 -> HTML 渲染器。
 *
 * 参照 EBook::Tools::IMP::parse_text 的控制字符映射表，
 * 将 DATA.FRK 解压后的字节流转换为可在 Web 组件中显示的 HTML，
 * 并按 ImRn 索引在 0x0F 处插入图片。
 */
import { ImpBook, ImpImage } from './ImpParser';
import { FileUtil } from './FileUtil';

export interface ImpRenderResult {
  html: string;
  imageCount: number;
  textLength: number;
}

export class ImpHtmlRenderer {
  /** 将解析后的书渲染为完整 HTML，并把图片写入 imagesDir。 */
  static render(book: ImpBook, imagesDir: string): ImpRenderResult {
    FileUtil.ensureDir(imagesDir);
    FileUtil.clearFiles(imagesDir);

    const text: Uint8Array = book.text;
    let body: string = '';
    let run: string = '';
    let imageCount: number = 0;

    for (let i: number = 0; i < text.length; i++) {
      const b: number = text[i];

      // 0x0F：图片插入点，位置为解压后正文的绝对字节偏移
      if (b === 0x0f) {
        body += ImpHtmlRenderer.escapeHtml(run);
        run = '';
        const key: string | undefined = book.imageRefs.get(i);
        if (key !== undefined) {
          const image: ImpImage | undefined = book.images.get(key);
          if (image !== undefined) {
            const dest: string = imagesDir + '/' + image.fileName;
            FileUtil.writeBytes(dest, image.data);
            body += '<img src="file://' + dest + '" alt="' + image.fileName +
              '" style="max-width:100%;height:auto;display:block;margin:10px auto" />';
            imageCount++;
          }
        }
        continue;
      }

      // 段落 / 换行 / 分隔符等标签：先输出已积累的普通文本
      if (b === 0x0a || b === 0x0b || b === 0x0d || b === 0x14) {
        body += ImpHtmlRenderer.escapeHtml(run);
        run = '';
        if (b === 0x0a || b === 0x0d) {
          body += '<br/>';
        } else if (b === 0x0b) {
          body += '<p>';
        } else {
          body += '<p class="sep">* * *</p>';
        }
        continue;
      }

      const ch: string = ImpHtmlRenderer.mapChar(b);
      run += ch;
    }
    body += ImpHtmlRenderer.escapeHtml(run);

    // 去除页眉/页脚控制区间（0x15 ... 0x15 与 0x16 ... 0x16）
    body = body.replace(/\x15[\s\S]*?\x15/g, '');
    body = body.replace(/\x16[\s\S]*?\x16/g, '');

    // IMP 原文用多个 \t 表示首行缩进，在 white-space:pre-wrap 下会形成很大空白；
    // 统一将段首 / 行首缩进规范为四个空格宽度。
    body = body.replace(/^[ \t]+/, '    ');
    body = body.replace(/(<p>|<br\/>|<\/p>)[ \t]+/g, '$1    ');

    const result: ImpRenderResult = {
      html: ImpHtmlRenderer.wrapHtml(book, body),
      imageCount: imageCount,
      textLength: text.length
    };
    return result;
  }

  /** IMP 单字节到 Unicode 字符的映射（EBook::Tools::IMP ccharmap）。 */
  private static mapChar(b: number): string {
    if (b === 0x09) return '\t';
    if (b === 0x0e || b === 0x13 || b === 0x15 || b === 0x16) return '';
    if (b < 0x20) return '';
    if (b === 0x8e) return 'é';
    if (b === 0xa0) return ' ';
    if (b === 0xa5) return '•';
    if (b === 0xa8) return '®';
    if (b === 0xa9) return '©';
    if (b === 0xaa) return '™';
    if (b === 0xae) return 'Æ';
    if (b === 0xc7) return '«';
    if (b === 0xc8) return '»';
    if (b === 0xc9) return '…';
    if (b === 0xd0) return '–';
    if (b === 0xd1) return '—';
    if (b === 0xd2) return '“';
    if (b === 0xd3) return '”';
    if (b === 0xd4) return '‘';
    if (b === 0xd5) return '’';
    if (b === 0xe1) return '·';
    return String.fromCharCode(b);
  }

  private static escapeHtml(s: string): string {
    if (s.length === 0) return '';
    return s
      .replace(/&/g, '&amp;')
      .replace(/</g, '&lt;')
      .replace(/>/g, '&gt;')
      .replace(/"/g, '&quot;');
  }

  private static wrapHtml(book: ImpBook, body: string): string {
    let info: string = '';
    if (book.title.length > 0 || book.author.length > 0) {
      info = '<div class="bookinfo">' +
        ImpHtmlRenderer.escapeHtml(book.title) +
        (book.author.length > 0 ? ' — ' + ImpHtmlRenderer.escapeHtml(book.author) : '') +
        '</div>';
    }
    return '<!DOCTYPE html><html><head>' +
      '<meta charset="utf-8">' +
      '<meta name="viewport" content="width=device-width,initial-scale=1,maximum-scale=3">' +
      '<style>' +
      'html{-webkit-text-size-adjust:100%}' +
      'body{margin:0;padding:clamp(12px,4vw,28px);font-family:sans-serif;' +
      'color:#222;background:#fff;font-size:clamp(16px,4.2vw,22px);line-height:1.7;' +
      'white-space:pre-wrap;tab-size:4;word-break:break-word}' +
      '.bookinfo{font-size:clamp(12px,3vw,16px);color:#888;border-bottom:1px solid #eee;' +
      'padding-bottom:10px;margin-bottom:16px}' +
      '.sep{text-align:center;color:#888;margin:1.2em 0}' +
      'img{max-width:100%;height:auto}' +
      'p{margin:.4em 0}' +
      '</style></head><body>' +
      info + body +
      '</body></html>';
  }
}
