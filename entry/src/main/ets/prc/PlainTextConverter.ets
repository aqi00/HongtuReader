/** 纯文本 PDB（PalmDOC / zTXT）正文转 HTML。 */
import { TextResult, TocItem, BookMeta, emptyMeta } from './PrcTypes';
import { PrcHtml } from './PrcHtml';

export class PlainTextConverter {

  static convert(text: string): TextResult {
    const normalized: string = text.replace(/\r\n/g, '\n').replace(/\r/g, '\n');
    const lines: Array<string> = normalized.split('\n');
    const parts: Array<string> = [];
    let paragraph: string = '';

    for (let i: number = 0; i < lines.length; i++) {
      const line: string = lines[i].trim();
      if (line.length === 0) {
        if (paragraph.length > 0) {
          parts.push(`<p>${PrcHtml.escapeText(paragraph)}</p>`);
          paragraph = '';
        }
      } else {
        if (paragraph.length > 0) {
          paragraph += ' ';
        }
        paragraph += line;
      }
    }
    if (paragraph.length > 0) {
      parts.push(`<p>${PrcHtml.escapeText(paragraph)}</p>`);
    }

    const toc: Array<TocItem> = [];
    const meta: BookMeta = emptyMeta();
    const result: TextResult = {
      html: parts.join('\n'),
      meta: meta,
      toc: toc
    };
    return result;
  }
}
