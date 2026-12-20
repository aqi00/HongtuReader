/**
 * 纯文本 -> HTML 转换。
 *
 * 对应 calibre 的 TXT 输入插件：按空行分段（block 段落模式），
 * 并对全大写短行做标题识别，提升阅读体验。
 */
import { TocItem, TcrTextResult } from './TcrTypes';

export class TcrTextConverter {

  /** 把文本转换为 HTML 正文，并提取目录。 */
  static convert(text: string): TcrTextResult {
    const normalized: string = text.replace(/\r\n/g, '\n').replace(/\r/g, '\n');
    const lines: Array<string> = normalized.split('\n');
    const parts: Array<string> = [];
    const toc: Array<TocItem> = [];
    let title: string = '';
    let paragraph: Array<string> = [];

    const flush = (): void => {
      if (paragraph.length === 0) {
        return;
      }
      const raw: string = paragraph.join(' ').trim();
      paragraph = [];
      if (raw.length === 0) {
        return;
      }
      if (TcrTextConverter.isHeading(raw)) {
        const level: number = TcrTextConverter.headingLevel(raw);
        const id: string = 'toc-' + toc.length;
        const item: TocItem = { id: id, text: raw, level: level - 1 };
        toc.push(item);
        if (title.length === 0) {
          title = raw;
        }
        parts.push(`<h${level} id="${id}">${TcrTextConverter.escape(raw)}</h${level}>`);
      } else {
        parts.push(`<p>${TcrTextConverter.escape(raw)}</p>`);
      }
    };

    for (let i: number = 0; i < lines.length; i++) {
      const line: string = lines[i];
      if (line.trim().length === 0) {
        flush();
        continue;
      }
      // 去掉常见的行首缩进空格，保留内部排版
      paragraph.push(line.replace(/^\s+/, ''));
    }
    flush();

    const result: TcrTextResult = {
      html: parts.join('\n'),
      toc: toc,
      title: title
    };
    return result;
  }

  /** 判断是否为标题行：短行、以大写字母为主、无句末标点。 */
  private static isHeading(line: string): boolean {
    if (line.length === 0 || line.length > 60) {
      return false;
    }
    let letters: number = 0;
    let upper: number = 0;
    for (let i: number = 0; i < line.length; i++) {
      const ch: string = line.charAt(i);
      if (ch >= 'A' && ch <= 'Z') {
        letters++;
        upper++;
      } else if (ch >= 'a' && ch <= 'z') {
        letters++;
      }
    }
    if (letters < 2) {
      return false;
    }
    // 全大写且不含句末标点 -> 视为章标题
    return upper === letters && !/[.!?,;:]$/.test(line);
  }

  /** 标题层级：含 "CHAPTER"/"PART" 等为 h2，其余为 h3。 */
  private static headingLevel(line: string): number {
    const upper: string = line.toUpperCase();
    if (upper.startsWith('CHAPTER') || upper.startsWith('PART ') || upper.startsWith('BOOK ')) {
      return 2;
    }
    return 3;
  }

  static escape(text: string): string {
    return text.replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;');
  }
}
