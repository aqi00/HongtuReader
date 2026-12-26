/**
 * PML（Palm Markup Language）→ HTML 转换器。
 *
 * 依据 calibre 的 calibre/ebooks/pml/pmlconverter.py（PML_HTMLizer 类）改写为 ArkTS，
 * 并按 eReader PML 公开规范补齐 calibre 未覆盖的标签（\Sb、\Sp 上下标等）。
 *
 * 处理流程与 calibre 一致：
 *   1. prepare()：\x/\Xn 标题配对、去注释、空白归一、脚注/边栏 XML 块转换、字符转义、\a/\U 转字符；
 *   2. parse()：逐行状态机，把内联标签转成 HTML（行首状态补开标签，行尾补闭标签）。
 */
import { PmlMetadata, PmlTocItem } from './PmlTypes';
import { PmlTextDecoder } from './PmlTextDecoder';

/** 单行读取器（对应 calibre 中把每行包成 io.StringIO 的写法）。 */
class PmlLineReader {
  private text: string;
  private pos: number = 0;

  constructor(text: string) {
    this.text = text;
  }

  read(): string {
    if (this.pos >= this.text.length) {
      return '';
    }
    const c = this.text.charAt(this.pos);
    this.pos++;
    return c;
  }

  tell(): number {
    return this.pos;
  }

  seek(p: number): void {
    this.pos = p;
  }
}

/** 单个 PML 格式状态。 */
class PmlStateSlot {
  open: boolean = false;
  value: string = '';
}

/** 缩进相关的行级状态（\t / \T）。 */
class PmlIndentState {
  t: boolean = false;
  T: boolean = false;
  st: boolean = false;
  sT: boolean = false;
  et: boolean = false;
}

/** 参与行首/行尾标签补全的状态，顺序与 calibre 的 STATES 保持一致。 */
const STATE_KEYS: string[] = [
  'i', 'u', 'd', 'b', 'sp', 'sb',
  'h1', 'h2', 'h3', 'h4', 'h5', 'h6',
  'a', 'ra', 'c', 'r', 'l', 'k', 'FN', 'SB'
];

/** PML 标签 → 状态码（calibre 的 CODE_STATES）。 */
function buildCodeStates(): Map<string, string> {
  const m: Map<string, string> = new Map<string, string>();
  m.set('q', 'a');
  m.set('x', 'h1');
  m.set('X0', 'h2');
  m.set('X1', 'h3');
  m.set('X2', 'h4');
  m.set('X3', 'h5');
  m.set('X4', 'h6');
  m.set('Sp', 'sp');
  m.set('Sb', 'sb');
  m.set('c', 'c');
  m.set('r', 'r');
  m.set('i', 'i');
  m.set('I', 'i');
  m.set('u', 'u');
  m.set('o', 'd');
  m.set('b', 'b');
  m.set('B', 'b');
  m.set('l', 'l');
  m.set('k', 'k');
  m.set('Fn', 'ra');
  m.set('Sd', 'ra');
  m.set('FN', 'FN');
  m.set('SB', 'SB');
  return m;
}

const CODE_STATES: Map<string, string> = buildCodeStates();

/** 块级（div）状态。 */
const DIV_STATES: string[] = ['c', 'r', 'FN', 'SB'];
/** 行内（span）状态。 */
const SPAN_STATES: string[] = ['l', 'k', 'i', 'u', 'd', 'b'];
/** 独占整行的块状态。 */
const BLOCK_STATES: string[] = ['a', 'ra', 'h1', 'h2', 'h3', 'h4', 'h5', 'h6', 'sb', 'sp'];
/** 链接状态。 */
const LINK_STATES: string[] = ['a', 'ra'];
/** 需要取一个参数的标签。 */
const VALUE_REQ: string[] = ['a', 'FN', 'SB'];
/** 需要取一个参数、但输出两次的状态。 */
const VALUE_REQ_2: string[] = ['ra'];
/** 关闭时需要参数的标签。 */
const CLOSE_VALUE_REQ: string[] = ['FN', 'SB'];

export class PmlHtmlizer {

  private state: Map<string, PmlStateSlot> = new Map<string, PmlStateSlot>();
  private toc: PmlTocItem[] = [];

  // ============================================================
  // 对外接口
  // ============================================================

  /** 解析 PML 文本，返回正文 HTML 片段。 */
  parse(pml: string): string {
    this.toc = [];
    this.resetState();
    const prepared: string = this.prepare(pml);
    const output: string[] = [];
    const indent: PmlIndentState = new PmlIndentState();

    let basicIndent: boolean = false;
    let advIndentVal: string = '';
    let emptyCount: number = 0;

    const lines: string[] = prepared.split('\n');
    for (let li = 0; li < lines.length; li++) {
      const line: string = lines[li];
      const parsed: string[] = [];
      let empty: boolean = true;

      const head: string = PmlHtmlizer.ltrim(line);
      const tail: string = PmlHtmlizer.rtrim(line);

      basicIndent = indent.t;
      indent.T = false;
      if (head.indexOf('\\t') === 0 || basicIndent) {
        basicIndent = true;
        indent.st = true;
      } else {
        indent.st = false;
      }
      indent.sT = head.indexOf('\\T') === 0;
      indent.et = PmlHtmlizer.endsWith(tail, '\\t');

      const reader: PmlLineReader = new PmlLineReader(line);
      parsed.push(this.startLine());

      let c: string = reader.read();
      while (c.length > 0) {
        let text: string = '';

        if (c === '\\') {
          c = reader.read();

          if ('qcriIuobBlk'.indexOf(c) >= 0) {
            text = this.processCode(c, reader, '');
          } else if (c === 'F' || c === 'S') {
            const l: string = reader.read();
            const two: string = c + l;
            if (two === 'Fn') {
              text = this.processCode('Fn', reader, 'fn');
            } else if (two === 'FN') {
              text = this.processCode('FN', reader, '');
            } else if (two === 'SB') {
              text = this.processCode('SB', reader, '');
            } else if (two === 'Sd') {
              text = this.processCode('Sd', reader, 'sb');
            } else if (two === 'Sb') {
              text = this.processCode('Sb', reader, '');
            } else if (two === 'Sp') {
              text = this.processCode('Sp', reader, '');
            }
          } else if (c === 'x' || c === 'X' || c === 'C') {
            empty = false;
            let levelChar: string = '';
            if (c === 'X' || c === 'C') {
              levelChar = reader.read();
            }
            const id: string = 'pml_toc-' + this.toc.length;
            const value: string = this.codeValue(reader);
            let heading: string = '';
            if (c === 'x') {
              heading = this.processCode('x', reader, '');
            } else if (c === 'X') {
              heading = this.processCode('X' + levelChar, reader, '');
            }
            if (value.length === 0) {
              text = heading;
            } else {
              this.toc.push(new PmlTocItem(PmlHtmlizer.tocLevel(c, levelChar), id, value));
              text = heading + '<span id="' + id + '"></span>';
            }
          } else if (c === 'm') {
            empty = false;
            const src: string = this.codeValue(reader);
            text = '<img class="pml-img" src="' + PmlHtmlizer.imageSrc(src) + '" />';
          } else if (c === 'Q') {
            empty = false;
            const id: string = this.codeValue(reader);
            if (id.length > 0) {
              text = '<span id="' + id + '"></span>';
            }
          } else if (c === 'p') {
            empty = false;
            text = '<div class="pml-pb"></div>';
          } else if (c === 'n') {
            // \n 为无输出标记，忽略
          } else if (c === 'w') {
            empty = false;
            let w: string = this.codeValue(reader);
            if (w.length === 0) {
              w = '50%';
            }
            text = '<hr class="pml-hr" style="width: ' + w + '" />';
          } else if (c === 't') {
            indent.t = !indent.t;
          } else if (c === 'T') {
            if (!indent.T) {
              advIndentVal = this.codeValue(reader);
            } else {
              this.codeValue(reader);
            }
            indent.T = true;
          } else if (c === '-') {
            empty = false;
            text = '&shy;';
          } else if (c === '\\') {
            empty = false;
            text = '\\';
          }
        } else {
          if (c !== ' ') {
            empty = false;
          }
          text = c;
        }

        parsed.push(text);
        c = reader.read();
      }

      if (empty) {
        emptyCount++;
        if (emptyCount === 2) {
          output.push('<p class="pml-empty">&nbsp;</p>');
        }
      } else {
        emptyCount = 0;
        parsed.push(this.endLine());

        if (basicIndent) {
          if (indent.st && (indent.et || indent.t)) {
            parsed.unshift('<div class="pml-left">');
            parsed.push('</div>');
          } else {
            parsed.unshift('<div class="pml-indent" style="text-indent: 5%">');
            parsed.push('</div>');
          }
        } else if (indent.T && indent.sT) {
          parsed.unshift('<div class="pml-indent" style="text-indent: ' + advIndentVal + '">');
          parsed.push('</div>');
          indent.T = false;
          advIndentVal = '';
        }

        output.push(parsed.join(''));
      }
    }

    return this.cleanup(output.join('\n'));
  }

  /** 目录（\x / \Xn / \Cn）。需在 parse() 之后调用。 */
  getToc(): PmlTocItem[] {
    return this.toc;
  }

  /** 解析文件头部 \v ... \v 元数据块。 */
  extractMetadata(pml: string): PmlMetadata {
    const meta: PmlMetadata = new PmlMetadata();
    const re: RegExp = /\\v([\s\S]*?)\\v/g;
    let m: RegExpExecArray | null = re.exec(pml);
    while (m !== null) {
      const body: string = m[1];
      const kv: RegExp = /([A-Za-z][A-Za-z0-9_]*)\s*=\s*"([^"]*)"/g;
      let item: RegExpExecArray | null = kv.exec(body);
      while (item !== null) {
        const key: string = item[1].toUpperCase();
        if (!meta.raw.has(key)) {
          meta.raw.set(key, item[2]);
        }
        item = kv.exec(body);
      }
      m = re.exec(pml);
    }
    meta.title = meta.get('TITLE');
    meta.author = meta.get('AUTHOR');
    meta.publisher = meta.get('PUBLISHER');
    meta.isbn = meta.get('EISBN');
    if (meta.isbn.length === 0) {
      meta.isbn = meta.get('ISBN');
    }
    meta.copyright = meta.get('COPYRIGHT');
    meta.subject = meta.get('SUBJECT');
    return meta;
  }

  // ============================================================
  // 预处理（对应 calibre 的 prepare_pml）
  // ============================================================

  private prepare(pml: string): string {
    let text: string = pml.replace(/\r\n/g, '\n').replace(/\r/g, '\n');

    // 1. 去掉注释 / 元数据块 \v ... \v（元数据由 extractMetadata 单独解析）
    text = text.replace(/\\v[\s\S]*?\\v/g, '');

    // 2. 保护转义反斜杠（\\），避免后续被当成 PML 代码扫描
    text = text.split('\\\\').join('\u0001');

    // 3. \x...\x、\X0...\X4 配对后补上 ="标题"，便于提取目录
    text = this.pairHeading(text, '\\x');
    text = this.pairHeading(text, '\\X0');
    text = this.pairHeading(text, '\\X1');
    text = this.pairHeading(text, '\\X2');
    text = this.pairHeading(text, '\\X3');
    text = this.pairHeading(text, '\\X4');

    // 4. 空白归一（多个空格合并、去掉行首行尾空格）
    const lines: string[] = text.split('\n');
    for (let i = 0; i < lines.length; i++) {
      let line: string = lines[i].replace(/ {2,}/g, ' ');
      line = line.replace(/^ +/, '');
      line = line.replace(/ +$/, '');
      lines[i] = line;
    }
    text = lines.join('\n');

    // 5. 脚注 / 边栏 XML 块 → \FN / \SB 标签
    text = this.replaceBlocks(text, 'footnote', 'FN');
    text = this.replaceBlocks(text, 'sidebar', 'SB');

    // 6. 转义 HTML 特殊字符（先转 & 再转 < >）
    text = text.replace(/&/g, '&amp;');
    text = text.replace(/</g, '&lt;');
    text = text.replace(/>/g, '&gt;');

    // 7. \aNNN（cp1252 码）、\UNNNN（Unicode 码）→ 实际字符
    text = this.convertCharCodes(text);

    // 8. 还原转义反斜杠
    return text.split('\u0001').join('\\\\');
  }

  /** 把成对的标题标记 \x...\x 改写为 \x="标题"标题\x。 */
  private pairHeading(text: string, token: string): string {
    const out: string[] = [];
    let i: number = 0;
    while (true) {
      const s: number = text.indexOf(token, i);
      if (s < 0) {
        out.push(text.substring(i));
        break;
      }
      const e: number = text.indexOf(token, s + token.length);
      if (e < 0) {
        out.push(text.substring(i));
        break;
      }
      const inner: string = text.substring(s + token.length, e);
      out.push(text.substring(i, s));
      out.push(token + '="' + this.stripPml(inner) + '"' + inner + token);
      i = e + token.length;
    }
    return out.join('');
  }

  /** 去掉 PML 标记，得到纯文本标题（calibre 的 strip_pml）。 */
  private stripPml(pml: string): string {
    let t: string = pml;
    t = t.replace(/\\C\d="[^"]*"/g, '');
    t = t.replace(/\\Fn="[^"]*"/g, '');
    t = t.replace(/\\Sd="[^"]*"/g, '');
    t = t.replace(/\\[A-Za-z]="[^"]*"/g, '');
    t = t.replace(/\\X\d/g, '');
    t = t.replace(/\\S[pbd]/g, '');
    t = t.replace(/\\Fn/g, '');
    t = t.replace(/\\a\d\d\d/g, '');
    t = t.replace(/\\U[0-9a-fA-F]{4}/g, '');
    t = t.replace(/\\[\s\S]/g, '');
    t = t.split('\u0001').join('');
    t = t.replace(/[\r\n]+/g, ' ');
    return t.trim();
  }

  /** <footnote id="x">...</footnote> / <sidebar ...> → \FN / \SB。 */
  private replaceBlocks(text: string, tagName: string, code: string): string {
    const re: RegExp = new RegExp('<' + tagName + '\\s+id="(.+?)">([\\s\\S]*?)</' + tagName + '>', 'g');
    const out: string[] = [];
    let last: number = 0;
    let m: RegExpExecArray | null = re.exec(text);
    while (m !== null) {
      out.push(text.substring(last, m.index));
      const target: string = m[1];
      const body: string = m[2].replace(/[\r\n]+/g, ' ').trim();
      if (body.length > 0) {
        out.push('\\' + code + '="' + target + '"' + body + '\\' + code);
      }
      last = m.index + m[0].length;
      m = re.exec(text);
    }
    out.push(text.substring(last));
    return out.join('');
  }

  /** \aNNN / \UNNNN 转换为实际字符。 */
  private convertCharCodes(text: string): string {
    const out: string[] = [];
    let i: number = 0;
    while (i < text.length) {
      const c: string = text.charAt(i);
      if (c === '\\' && i + 2 < text.length) {
        const n: string = text.charAt(i + 1);
        const arg: string = text.substring(i + 2, i + 5);
        if (n === 'a' && /^\d{3}$/.test(arg)) {
          out.push(PmlTextDecoder.fromCp1252Code(parseInt(arg, 10)));
          i += 5;
          continue;
        }
        const arg4: string = text.substring(i + 2, i + 6);
        if (n === 'U' && /^[0-9a-fA-F]{4}$/.test(arg4)) {
          const code: number = parseInt(arg4, 16);
          out.push(String.fromCharCode(code));
          i += 6;
          continue;
        }
      }
      out.push(c);
      i++;
    }
    return out.join('');
  }

  // ============================================================
  // 状态机
  // ============================================================

  private resetState(): void {
    this.state = new Map<string, PmlStateSlot>();
    for (let i = 0; i < STATE_KEYS.length; i++) {
      this.state.set(STATE_KEYS[i], new PmlStateSlot());
    }
  }

  private slot(code: string): PmlStateSlot {
    let s: PmlStateSlot | undefined = this.state.get(code);
    if (s === undefined) {
      s = new PmlStateSlot();
      this.state.set(code, s);
    }
    return s;
  }

  /** 行首补开标签。 */
  private startLine(): string {
    const divs: string[] = [];
    const spans: string[] = [];
    const others: string[] = [];
    for (let i = 0; i < STATE_KEYS.length; i++) {
      const key: string = STATE_KEYS[i];
      if (!this.slot(key).open) {
        continue;
      }
      if (DIV_STATES.indexOf(key) >= 0) {
        divs.push(key);
      } else if (SPAN_STATES.indexOf(key) >= 0) {
        spans.push(key);
      } else {
        others.push(key);
      }
    }
    let start: string = '';
    const ordered: string[] = others.concat(divs).concat(spans);
    for (let i = 0; i < ordered.length; i++) {
      start += this.openTag(ordered[i], this.slot(ordered[i]).value);
    }
    return '<div class="ln">' + start;
  }

  /** 行尾补闭标签。 */
  private endLine(): string {
    const divs: string[] = [];
    const spans: string[] = [];
    const others: string[] = [];
    for (let i = 0; i < STATE_KEYS.length; i++) {
      const key: string = STATE_KEYS[i];
      if (!this.slot(key).open) {
        continue;
      }
      if (DIV_STATES.indexOf(key) >= 0) {
        divs.push(key);
      } else if (SPAN_STATES.indexOf(key) >= 0) {
        spans.push(key);
      } else {
        others.push(key);
      }
    }
    let end: string = '';
    const ordered: string[] = spans.concat(divs).concat(others);
    for (let i = 0; i < ordered.length; i++) {
      end += this.closeTag(ordered[i], this.slot(ordered[i]).value);
    }
    return end + '</div>';
  }

  private processCode(rawCode: string, reader: PmlLineReader, pre: string): string {
    const mapped: string | undefined = CODE_STATES.get(rawCode);
    if (mapped === undefined || mapped.length === 0) {
      return '';
    }
    const code: string = mapped;
    let text: string = '';
    if (DIV_STATES.indexOf(code) >= 0) {
      text = this.processCodeDiv(code, reader);
    } else if (SPAN_STATES.indexOf(code) >= 0) {
      text = this.processCodeSpan(code, reader);
    } else if (BLOCK_STATES.indexOf(code) >= 0) {
      text = this.processCodeBlock(code, reader, pre);
    } else {
      text = this.processCodeSimple(code, reader);
    }
    const s: PmlStateSlot = this.slot(code);
    s.open = !s.open;
    return text;
  }

  private processCodeSimple(code: string, reader: PmlLineReader): string {
    const s: PmlStateSlot = this.slot(code);
    if (s.open) {
      return this.closeTag(code, s.value);
    }
    if (VALUE_REQ.indexOf(code) >= 0 || VALUE_REQ_2.indexOf(code) >= 0) {
      const val: string = this.codeValue(reader);
      s.value = val;
      return this.openTag(code, val);
    }
    return this.openTag(code, '');
  }

  private processCodeDiv(code: string, reader: PmlLineReader): string {
    const s: PmlStateSlot = this.slot(code);
    let text: string = '';
    if (s.open) {
      // 关闭所有行内样式与块级容器，然后按状态重新打开（保持嵌套结构合法）
      for (let i = 0; i < SPAN_STATES.length; i++) {
        const c: string = SPAN_STATES[i];
        const cs: PmlStateSlot = this.slot(c);
        if (cs.open) {
          text += this.closeTag(c, cs.value);
        }
      }
      for (let i = 0; i < DIV_STATES.length; i++) {
        const c: string = DIV_STATES[i];
        const cs: PmlStateSlot = this.slot(c);
        if (cs.open) {
          text += this.closeTag(c, cs.value);
        }
      }
      const reopen: string[] = DIV_STATES.concat(SPAN_STATES);
      for (let i = 0; i < reopen.length; i++) {
        const c: string = reopen[i];
        if (c === code) {
          continue;
        }
        const cs: PmlStateSlot = this.slot(c);
        if (cs.open) {
          text += this.openTag(c, cs.value);
        }
      }
    } else {
      for (let i = 0; i < SPAN_STATES.length; i++) {
        const c: string = SPAN_STATES[i];
        const cs: PmlStateSlot = this.slot(c);
        if (cs.open) {
          text += this.closeTag(c, cs.value);
        }
      }
      if (VALUE_REQ.indexOf(code) >= 0 || VALUE_REQ_2.indexOf(code) >= 0) {
        const val: string = this.codeValue(reader);
        s.value = val;
        text += this.openTag(code, val);
      } else {
        text += this.openTag(code, '');
      }
      for (let i = 0; i < SPAN_STATES.length; i++) {
        const c: string = SPAN_STATES[i];
        const cs: PmlStateSlot = this.slot(c);
        if (cs.open) {
          text += this.openTag(c, cs.value);
        }
      }
    }
    return text;
  }

  private processCodeSpan(code: string, reader: PmlLineReader): string {
    const s: PmlStateSlot = this.slot(code);
    let text: string = '';
    if (s.open) {
      for (let i = 0; i < SPAN_STATES.length; i++) {
        const c: string = SPAN_STATES[i];
        const cs: PmlStateSlot = this.slot(c);
        if (cs.open) {
          text += this.closeTag(c, cs.value);
        }
      }
      for (let i = 0; i < SPAN_STATES.length; i++) {
        const c: string = SPAN_STATES[i];
        if (c === code) {
          continue;
        }
        const cs: PmlStateSlot = this.slot(c);
        if (cs.open) {
          text += this.openTag(c, cs.value);
        }
      }
    } else {
      const val: string = this.codeValue(reader);
      text += this.openTag(code, val);
    }
    return text;
  }

  private processCodeBlock(code: string, reader: PmlLineReader, pre: string): string {
    const s: PmlStateSlot = this.slot(code);
    let text: string = '';
    for (let i = 0; i < SPAN_STATES.length; i++) {
      const c: string = SPAN_STATES[i];
      const cs: PmlStateSlot = this.slot(c);
      if (cs.open) {
        text += this.closeTag(c, cs.value);
      }
    }
    if (s.open) {
      text += this.closeTag(code, s.value);
    } else if (VALUE_REQ.indexOf(code) >= 0 || VALUE_REQ_2.indexOf(code) >= 0) {
      let val: string = this.codeValue(reader);
      if (LINK_STATES.indexOf(code) >= 0) {
        while (val.indexOf('#') === 0) {
          val = val.substring(1);
        }
      }
      if (pre.length > 0) {
        val = pre + '-' + val;
      }
      s.value = val;
      text += this.openTag(code, val);
    } else {
      text += this.openTag(code, '');
    }
    for (let i = 0; i < SPAN_STATES.length; i++) {
      const c: string = SPAN_STATES[i];
      const cs: PmlStateSlot = this.slot(c);
      if (cs.open) {
        text += this.openTag(c, cs.value);
      }
    }
    return text;
  }

  /** 读取标签参数（形如 ="value"），失败时把读取位置回退。 */
  private codeValue(reader: PmlLineReader): string {
    let value: string = '';
    let state: number = 0;
    const loc: number = reader.tell();
    let c: string = reader.read();
    while (c.length > 0) {
      if (state === 0) {
        if (c === '=') {
          state = 1;
        } else if (c !== ' ') {
          break;
        }
      } else if (state === 1) {
        if (c === '"') {
          state = 2;
        } else if (c !== ' ') {
          break;
        }
      } else if (state === 2) {
        if (c === '"') {
          state = 3;
          break;
        }
        value += c;
      }
      c = reader.read();
    }
    if (state !== 3) {
      reader.seek(loc);
      return '';
    }
    return value.trim();
  }

  // ============================================================
  // 标签映射
  // ============================================================

  private openTag(code: string, val: string): string {
    if (code === 'a') {
      return '<a class="pml-link" href="#' + val + '">';
    }
    if (code === 'ra') {
      return '<span id="r' + val + '"></span><a class="pml-link" href="#' + val + '">';
    }
    if (code === 'FN') {
      return '<div class="pml-note" id="fn-' + val + '">';
    }
    if (code === 'SB') {
      return '<div class="pml-note" id="sb-' + val + '">';
    }
    if (code === 'c') {
      return '<div class="pml-center">';
    }
    if (code === 'r') {
      return '<div class="pml-right">';
    }
    if (code === 'i') {
      return '<span class="pml-i">';
    }
    if (code === 'u') {
      return '<span class="pml-u">';
    }
    if (code === 'd') {
      return '<span class="pml-d">';
    }
    if (code === 'b') {
      return '<span class="pml-b">';
    }
    if (code === 'l') {
      return '<span class="pml-l">';
    }
    if (code === 'k') {
      return '<span class="pml-k">';
    }
    if (code === 'sp') {
      return '<sup>';
    }
    if (code === 'sb') {
      return '<sub>';
    }
    // h1 - h6
    if (code.length === 2 && code.charAt(0) === 'h' && BLOCK_STATES.indexOf(code) >= 0) {
      return '<' + code + ' class="pml-head">';
    }
    return '';
  }

  private closeTag(code: string, val: string): string {
    if (code === 'a' || code === 'ra') {
      return '</a>';
    }
    if (code === 'FN') {
      return '</div>';
    }
    if (code === 'SB') {
      return '</div>';
    }
    if (code === 'c' || code === 'r') {
      return '</div>';
    }
    if (code === 'i' || code === 'u' || code === 'd' || code === 'b' || code === 'l' || code === 'k') {
      return '</span>';
    }
    if (code === 'sp') {
      return '</sup>';
    }
    if (code === 'sb') {
      return '</sub>';
    }
    if (code.length === 2 && code.charAt(0) === 'h' && BLOCK_STATES.indexOf(code) >= 0) {
      return '</' + code + '>';
    }
    return '';
  }

  // ============================================================
  // 清理与工具
  // ============================================================

  /** 去掉空行包裹、空样式标签，避免产生多余空白。 */
  private cleanup(html: string): string {
    let out: string = html;
    for (let round = 0; round < 3; round++) {
      const prev: string = out;
      out = out.replace(/<div class="ln"><\/div>/g, '');
      out = out.replace(/<div class="ln">[ \t]*<\/div>/g, '');
      out = out.replace(/<div class="pml-(center|right|left)"[^>]*>[ \t]*<\/div>/g, '');
      out = out.replace(/<div class="pml-indent"[^>]*>[ \t]*<\/div>/g, '');
      out = out.replace(/<span class="pml-[a-z]">[ \t]*<\/span>/g, '');
      out = out.replace(/<h([1-6]) class="pml-head">[ \t]*<\/h\1>/g, '');
      if (out === prev) {
        break;
      }
    }
    return out;
  }

  private static ltrim(s: string): string {
    return s.replace(/^\s+/, '');
  }

  private static rtrim(s: string): string {
    return s.replace(/\s+$/, '');
  }

  private static endsWith(s: string, suffix: string): boolean {
    if (suffix.length > s.length) {
      return false;
    }
    return s.substring(s.length - suffix.length) === suffix;
  }

  /** \x → 0 级；\Xn / \Cn → n+1 级。 */
  private static tocLevel(c: string, levelChar: string): number {
    if (c === 'x') {
      return 0;
    }
    const n: number = parseInt(levelChar, 10);
    if (isNaN(n)) {
      return 0;
    }
    return n + 1;
  }

  /** \m 图片路径：calibre 约定图片位于 images/ 目录下。 */
  private static imageSrc(src: string): string {
    if (src.length === 0) {
      return '';
    }
    if (src.indexOf('http://') === 0 || src.indexOf('https://') === 0 ||
      src.indexOf('file://') === 0 || src.indexOf('/') === 0) {
      return src;
    }
    if (src.indexOf('images/') === 0) {
      return src;
    }
    return 'images/' + src;
  }
}
