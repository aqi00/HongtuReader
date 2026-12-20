/**
 * PML（Palm Markup Language）-> HTML 转换器。
 *
 * 行为对齐 calibre/ebooks/pml/pmlconverter.py 的 PML_HTMLizer：
 * 支持 \v 注释、\x / \X0-4 标题、\i \b \u \o \l \k 行内样式、
 * \q \Fn \Sd 链接、\FN \SB 脚注/侧栏、\c \r \t \T 段落缩进、
 * \m 图片、\p 分页、\aNNN / \UNNNN 实体等标记。
 */

import { BookMeta, TextResult, TocItem, emptyMeta } from './PrcTypes';

/** 读取 PML 带值代码（\q="..." 形式）的结果。 */
interface ValueResult {
  value: string;
  pos: number;
}

/** 一个尚未闭合的 HTML 标记。 */
class OpenTag {
  code: string;
  open: string;
  close: string;

  constructor(code: string, open: string, close: string) {
    this.code = code;
    this.open = open;
    this.close = close;
  }
}

export class PmlConverter {

  /** 把完整 PML 文本转换为 HTML，并提取元数据与目录。 */
  static convert(pml: string): TextResult {
    const meta: BookMeta = PmlConverter.extractMeta(pml);
    const toc: Array<TocItem> = [];
    // 去掉 \v ... \v 注释（其中包含元数据块）
    let body: string = pml.replace(/\\v[\s\S]*?\\v/g, '');
    // 去掉元数据行，避免正文重复显示
    body = body.replace(/^(TITLE|AUTHOR|PUBLISHER|EISBN|COPYRIGHT)="[^"]*"\s*$/gm, '');

    const lines: Array<string> = body.split(/\r\n|\n|\r/);
    const parts: Array<string> = [];
    const stack: Array<OpenTag> = [];
    let emptyCount: number = 0;

    for (let i: number = 0; i < lines.length; i++) {
      const line: string = lines[i].trim();
      if (line.length === 0) {
        // 上一行结尾已经闭合所有标记；空行只需重置继承的行内样式
        stack.splice(0, stack.length);
        emptyCount++;
        if (emptyCount === 2) {
          parts.push('<p>&nbsp;</p>');
        }
        continue;
      }
      emptyCount = 0;
      let html: string = '<p>';
      for (let s: number = 0; s < stack.length; s++) {
        html += stack[s].open;
      }
      html += PmlConverter.processLine(line, stack, toc);
      html += PmlConverter.closeAll(stack);
      html += '</p>';
      parts.push(html);
    }

    const result: TextResult = {
      html: parts.join('\n'),
      meta: meta,
      toc: toc
    };
    return result;
  }

  /** 从 PML 头部的 KEY="value" 行提取书目信息。 */
  private static extractMeta(pml: string): BookMeta {
    const meta: BookMeta = emptyMeta();
    const lines: Array<string> = pml.split(/\r\n|\n|\r/);
    for (let i: number = 0; i < lines.length && i < 40; i++) {
      const match: RegExpExecArray | null = /^(TITLE|AUTHOR|PUBLISHER|COPYRIGHT)="([^"]*)"/.exec(lines[i].trim());
      if (match === null) {
        continue;
      }
      const key: string = match[1];
      const value: string = match[2];
      if (key === 'TITLE') {
        meta.title = value;
      } else if (key === 'AUTHOR') {
        meta.author = value;
      } else if (key === 'PUBLISHER') {
        meta.publisher = value;
      } else if (key === 'COPYRIGHT') {
        meta.copyright = value;
      }
    }
    return meta;
  }

  /** 生成目录 HTML。 */
  static buildTocHtml(toc: Array<TocItem>): string {
    if (toc.length === 0) {
      return '';
    }
    let html: string = '<details class="toc" open><summary>目录</summary><ol>';
    for (let i: number = 0; i < toc.length; i++) {
      const item: TocItem = toc[i];
      html += `<li><a href="#${PmlConverter.escapeAttr(item.id)}">${PmlConverter.escapeText(item.text)}</a></li>`;
    }
    html += '</ol></details>';
    return html;
  }

  /** 逐字符处理一行 PML。 */
  private static processLine(line: string, stack: Array<OpenTag>, toc: Array<TocItem>): string {
    let html: string = '';
    let i: number = 0;
    while (i < line.length) {
      const ch: string = line.charAt(i);
      if (ch !== '\\') {
        html += PmlConverter.escapeText(ch);
        i++;
        continue;
      }
      i++;
      if (i >= line.length) {
        break;
      }
      const code: string = line.charAt(i);
      i++;

      switch (code) {
        case 'i':
        case 'I':
          html += PmlConverter.toggle(stack, 'i',
            '<span style="font-style:italic;">', '</span>');
          break;
        case 'u':
          html += PmlConverter.toggle(stack, 'u',
            '<span style="text-decoration:underline;">', '</span>');
          break;
        case 'o':
          html += PmlConverter.toggle(stack, 'o',
            '<span style="text-decoration:line-through;">', '</span>');
          break;
        case 'b':
        case 'B':
          html += PmlConverter.toggle(stack, 'b',
            '<span style="font-weight:bold;">', '</span>');
          break;
        case 'l':
          html += PmlConverter.toggle(stack, 'l',
            '<span style="font-size:150%;">', '</span>');
          break;
        case 'k':
          html += PmlConverter.toggle(stack, 'k',
            '<span style="font-size:75%;font-variant:small-caps;">', '</span>');
          break;
        case 'S': {
          const sub: string = i < line.length ? line.charAt(i) : '';
          if (sub === 'p' || sub === 'b') {
            i++;
            const tag: string = sub === 'p' ? 'sup' : 'sub';
            html += PmlConverter.toggle(stack, 'S' + sub,
              `<${tag}>`, `</${tag}>`);
          } else if (sub === 'd') {
            i++;
            const v: ValueResult = PmlConverter.readValue(line, i);
            i = v.pos;
            html += PmlConverter.toggle(stack, 'Sd',
              `<a href="#sb-${PmlConverter.escapeAttr(v.value)}">`, '</a>');
          }
          break;
        }
        case 'F': {
          const sub: string = i < line.length ? line.charAt(i) : '';
          if (sub === 'n') {
            i++;
            const v: ValueResult = PmlConverter.readValue(line, i);
            i = v.pos;
            html += PmlConverter.toggle(stack, 'Fn',
              `<a href="#fn-${PmlConverter.escapeAttr(v.value)}">`, '</a>');
          } else if (sub === 'N') {
            i++;
            const v: ValueResult = PmlConverter.readValue(line, i);
            i = v.pos;
            html += PmlConverter.toggle(stack, 'FN',
              `<div id="fn-${PmlConverter.escapeAttr(v.value)}" class="note">`, '</div>');
          }
          break;
        }
        case 'q': {
          const v: ValueResult = PmlConverter.readValue(line, i);
          i = v.pos;
          let target: string = v.value;
          if (target.startsWith('#')) {
            target = target.substring(1);
          }
          html += PmlConverter.toggle(stack, 'q',
            `<a href="#${PmlConverter.escapeAttr(target)}">`, '</a>');
          break;
        }
        case 'x':
        case 'X': {
          let level: number = 1;
          if (code === 'X') {
            const digit: string = i < line.length ? line.charAt(i) : '0';
            i++;
            level = Number(digit) + 2;
            if (level > 5) {
              level = 5;
            }
          }
          const v: ValueResult = PmlConverter.readValue(line, i);
          i = v.pos;
          const key: string = code === 'x' ? 'h1' : 'h' + level;
          const closeCode: string = code === 'x' ? '\\x' : '\\X' + (level - 2);
          if (PmlConverter.isOpen(stack, key)) {
            html += PmlConverter.toggle(stack, key, '', '');
          } else {
            const id: string = 'pml_toc-' + toc.length;
            const sizes: Array<string> = ['1.6em', '1.5em', '1.3em', '1.15em', '1.05em'];
            const size: string = sizes[level - 1];
            const peeked: string = v.value.length > 0 ? v.value : PmlConverter.peekHeadingText(line, i, closeCode);
            const label: string = peeked.length > 0 ? peeked : '章节 ' + (toc.length + 1);
            const item: TocItem = { id: id, text: label, level: level - 1 };
            toc.push(item);
            html += PmlConverter.toggle(stack, key,
              `<span id="${id}" style="display:block;font-size:${size};font-weight:bold;margin:1em 0 0.5em;">`,
              '</span>');
          }
          break;
        }
        case 'c':
          html += PmlConverter.toggle(stack, 'c',
            '<span style="display:block;text-align:center;">', '</span>');
          break;
        case 'r':
          html += PmlConverter.toggle(stack, 'r',
            '<span style="display:block;text-align:right;">', '</span>');
          break;
        case 't':
          html += PmlConverter.toggle(stack, 't',
            '<span style="display:block;margin-left:5%;">', '</span>');
          break;
        case 'T': {
          const v: ValueResult = PmlConverter.readValue(line, i);
          i = v.pos;
          const indent: string = v.value.length > 0 ? v.value : '5%';
          html += PmlConverter.toggle(stack, 'T',
            `<span style="display:block;text-indent:${PmlConverter.escapeAttr(indent)};">`,
            '</span>');
          break;
        }
        case 'm': {
          const v: ValueResult = PmlConverter.readValue(line, i);
          i = v.pos;
          const name: string = v.value.replace(/^.*[\\/]/, '');
          html += `<img class="book-image" src="images/${PmlConverter.escapeAttr(name)}" alt="">`;
          break;
        }
        case 'Q': {
          const v: ValueResult = PmlConverter.readValue(line, i);
          i = v.pos;
          html += `<span id="${PmlConverter.escapeAttr(v.value)}"></span>`;
          break;
        }
        case 'p':
          html += '<br><br style="page-break-after:always;">';
          break;
        case 'w': {
          const v: ValueResult = PmlConverter.readValue(line, i);
          i = v.pos;
          const width: string = v.value.length > 0 ? v.value : '100%';
          html += `<hr style="width:${PmlConverter.escapeAttr(width)}">`;
          break;
        }
        case 'n':
          break;
        case '-':
          html += '&shy;';
          break;
        case '\\':
          html += '\\';
          break;
        case 'a': {
          const digits: string = line.substr(i, 3);
          if (/^\d{3}$/.test(digits)) {
            i += 3;
            html += PmlConverter.escapeText(String.fromCharCode(Number(digits)));
          }
          break;
        }
        case 'U': {
          const hex: string = line.substr(i, 4);
          if (/^[0-9a-fA-F]{4}$/.test(hex)) {
            i += 4;
            html += PmlConverter.escapeText(String.fromCharCode(parseInt(hex, 16)));
          }
          break;
        }
        default:
          // 未知 PML 代码：按 calibre 行为忽略转义符
          break;
      }
    }
    return html;
  }

  /** 标题没有显式 ="..." 时，从成对结束标记之前提取纯文本作为目录文字。 */
  private static peekHeadingText(line: string, start: number, closeCode: string): string {
    const end: number = line.indexOf(closeCode, start);
    if (end < 0) {
      return '';
    }
    const segment: string = line.substring(start, end);
    const stripped: string = segment
      .replace(/\\[a-zA-Z]\d?/g, '')
      .replace(/\s+/g, ' ')
      .trim();
    return stripped;
  }

  /** 读取 \code="value" 中的 value；格式不符时不消费字符。 */
  private static readValue(line: string, start: number): ValueResult {
    let pos: number = start;
    while (pos < line.length && line.charAt(pos) === ' ') {
      pos++;
    }
    if (pos >= line.length || line.charAt(pos) !== '=') {
      return { value: '', pos: start };
    }
    pos++;
    while (pos < line.length && line.charAt(pos) === ' ') {
      pos++;
    }
    if (pos >= line.length || line.charAt(pos) !== '"') {
      return { value: '', pos: start };
    }
    pos++;
    let value: string = '';
    while (pos < line.length && line.charAt(pos) !== '"') {
      value += line.charAt(pos);
      pos++;
    }
    if (pos >= line.length) {
      return { value: '', pos: start };
    }
    pos++;
    return { value: value, pos: pos };
  }

  private static isOpen(stack: Array<OpenTag>, code: string): boolean {
    for (let i: number = stack.length - 1; i >= 0; i--) {
      if (stack[i].code === code) {
        return true;
      }
    }
    return false;
  }

  /** 打开或闭合一个行内标记。 */
  private static toggle(stack: Array<OpenTag>, code: string, open: string, close: string): string {
    let index: number = -1;
    for (let i: number = stack.length - 1; i >= 0; i--) {
      if (stack[i].code === code) {
        index = i;
        break;
      }
    }
    if (index >= 0) {
      let out: string = '';
      for (let i: number = stack.length - 1; i >= index; i--) {
        out += stack[i].close;
        stack.splice(i, 1);
      }
      return out;
    }
    stack.push(new OpenTag(code, open, close));
    return open;
  }

  /** 闭合当前所有行内标记并清空状态（标记按行闭合，避免跨行串扰）。 */
  private static closeAll(stack: Array<OpenTag>): string {
    let out: string = '';
    for (let i: number = stack.length - 1; i >= 0; i--) {
      out += stack[i].close;
    }
    stack.splice(0, stack.length);
    return out;
  }

  /** 正文转义。 */
  static escapeText(text: string): string {
    return text.replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;');
  }

  /** 属性值转义。 */
  static escapeAttr(text: string): string {
    return PmlConverter.escapeText(text)
      .replace(/"/g, '&quot;')
      .replace(/'/g, '&#39;');
  }
}
