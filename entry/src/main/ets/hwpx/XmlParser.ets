/**
 * 轻量 XML 解析器（ArkTS 原生实现，不依赖第三方库）。
 *
 * 设计思路参考 MuPDF(sumatrapdf 内置引擎) mupdf/source/html/office.c 的处理方式：
 *   - 解析时"剥离命名空间前缀"（hp:t -> t、hh:charPr -> charPr、hc:img -> img），
 *     这样后续遍历只需判断本地标签名，逻辑与语言无关。
 *   - 采用 DOM 树 + 深度遍历，而非简单正则，能够正确处理 HWPX 中
 *     "段落 <hp:p> 内嵌表格 <hp:tbl>，表格单元格 <hp:tc> 内又嵌段落" 的多层嵌套结构。
 *
 * HWPX 的 section/header XML 规模在几十 KB 级别，一次性读入内存构建 DOM 完全可行。
 */

/** 一个 XML 节点：本地标签名 + 属性表 + 子节点 + 直接文本内容。 */
export interface XNode {
  /** 本地标签名（已去掉命名空间前缀，如 t / p / run / tbl / charPr）。 */
  name: string;
  /** 属性表（键已去掉命名空间前缀）。 */
  attrs: Map<string, string>;
  /** 子节点。 */
  children: XNode[];
  /** 该节点下的直接文本（子元素文本不含在内）。 */
  text: string;
}

export class XmlParser {

  /** 构造一个空节点。 */
  private static newNode(name: string): XNode {
    const node: XNode = {
      name: name,
      attrs: new Map<string, string>(),
      children: [],
      text: ''
    };
    return node;
  }

  /**
   * 把 XML 字符串解析成 DOM 树，返回虚拟根节点（其 children 为文档顶层节点）。
   */
  static parse(xml: string): XNode {
    const root: XNode = XmlParser.newNode('#document');
    const stack: XNode[] = [root];
    const n: number = xml.length;
    let i: number = 0;

    while (i < n) {
      // XML 声明 / 处理指令：<? ... ?>
      if (xml.startsWith('<?', i)) {
        const end: number = xml.indexOf('?>', i + 2);
        i = end >= 0 ? end + 2 : n;
        continue;
      }

      // 注释：<!-- ... -->
      if (xml.startsWith('<!--', i)) {
        const end: number = xml.indexOf('-->', i + 4);
        i = end >= 0 ? end + 3 : n;
        continue;
      }

      // CDATA：<![CDATA[ ... ]]>，内容作为纯文本追加
      if (xml.startsWith('<![CDATA[', i)) {
        const end: number = xml.indexOf(']]>', i + 9);
        const content: string = end >= 0 ? xml.substring(i + 9, end) : xml.substring(i + 9);
        stack[stack.length - 1].text += content;
        i = end >= 0 ? end + 3 : n;
        continue;
      }

      // DOCTYPE 等其他声明：跳到下一个 '>'
      if (xml.startsWith('<!', i)) {
        const end: number = xml.indexOf('>', i + 2);
        i = end >= 0 ? end + 1 : n;
        continue;
      }

      // 结束标签：</name>
      if (xml.startsWith('</', i)) {
        const end: number = xml.indexOf('>', i + 2);
        if (end < 0) break;
        const closeName: string = XmlParser.localName(xml.substring(i + 2, end).trim());
        // 向上找到最近的同名节点出栈（容错：允许标签不完全规范）
        for (let k: number = stack.length - 1; k >= 1; k--) {
          if (stack[k].name === closeName) {
            stack.length = k;
            break;
          }
        }
        i = end + 1;
        continue;
      }

      // 开始标签：<name attr="value" ...> 或 <name .../>
      if (xml.charAt(i) === '<') {
        const end: number = XmlParser.findTagEnd(xml, i + 1);
        if (end < 0) break;
        let raw: string = xml.substring(i + 1, end); // 去掉 '<' 和 '>'
        let selfClosing: boolean = false;
        if (raw.endsWith('/')) {
          selfClosing = true;
          raw = raw.substring(0, raw.length - 1);
        }
        raw = XmlParser.rtrim(raw);

        let p: number = 0;
        while (p < raw.length && !XmlParser.isSpace(raw.charAt(p))) {
          p++;
        }
        const name: string = XmlParser.localName(raw.substring(0, p));
        if (name.length === 0) {
          i = end + 1;
          continue;
        }
        const node: XNode = XmlParser.newNode(name);
        XmlParser.parseAttrs(raw.substring(p), node.attrs);
        stack[stack.length - 1].children.push(node);
        if (!selfClosing) {
          stack.push(node);
        }
        i = end + 1;
        continue;
      }

      // 普通文本：累计到当前节点的 text
      const nextLt: number = xml.indexOf('<', i);
      const stop: number = nextLt < 0 ? n : nextLt;
      const rawText: string = xml.substring(i, stop);
      if (rawText.length > 0) {
        stack[stack.length - 1].text += XmlParser.decode(rawText);
      }
      i = stop;
    }

    return root;
  }

  /** 找到 '>' 的位置，忽略引号内的 '>'（属性值中可能出现）。 */
  private static findTagEnd(s: string, from: number): number {
    let quote: string = '';
    for (let i: number = from; i < s.length; i++) {
      const c: string = s.charAt(i);
      if (quote !== '') {
        if (c === quote) {
          quote = '';
        }
      } else if (c === '"' || c === "'") {
        quote = c;
      } else if (c === '>') {
        return i;
      }
    }
    return -1;
  }

  /** 解析属性字符串到 attrs（属性名去掉命名空间前缀）。 */
  private static parseAttrs(s: string, attrs: Map<string, string>): void {
    const n: number = s.length;
    let i: number = 0;
    while (i < n) {
      while (i < n && XmlParser.isSpace(s.charAt(i))) {
        i++;
      }
      if (i >= n) break;

      const start: number = i;
      while (i < n && !XmlParser.isSpace(s.charAt(i)) && s.charAt(i) !== '=') {
        i++;
      }
      if (start === i) {
        i++;
        continue;
      }
      const name: string = XmlParser.localName(s.substring(start, i));
      while (i < n && XmlParser.isSpace(s.charAt(i))) {
        i++;
      }
      if (i >= n || s.charAt(i) !== '=') {
        continue;
      }
      i++;
      while (i < n && XmlParser.isSpace(s.charAt(i))) {
        i++;
      }
      if (i >= n) break;

      const q: string = s.charAt(i);
      if (q === '"' || q === "'") {
        i++;
        const vStart: number = i;
        while (i < n && s.charAt(i) !== q) {
          i++;
        }
        attrs.set(name, s.substring(vStart, i));
        if (i < n) {
          i++;
        }
      } else {
        const vStart: number = i;
        while (i < n && !XmlParser.isSpace(s.charAt(i))) {
          i++;
        }
        attrs.set(name, s.substring(vStart, i));
      }
    }
  }

  /** 去掉命名空间前缀：hp:t -> t。 */
  private static localName(name: string): string {
    const idx: number = name.indexOf(':');
    return idx >= 0 ? name.substring(idx + 1) : name;
  }

  private static isSpace(c: string): boolean {
    return c === ' ' || c === '\t' || c === '\n' || c === '\r';
  }

  private static rtrim(s: string): string {
    let end: number = s.length;
    while (end > 0 && XmlParser.isSpace(s.charAt(end - 1))) {
      end--;
    }
    return s.substring(0, end);
  }

  /** 解码 XML 实体（命名实体 + 十进制/十六进制数字实体）。 */
  private static decode(s: string): string {
    if (s.indexOf('&') < 0) return s;
    let out: string = s;
    out = out.replace(/&lt;/g, '<')
      .replace(/&gt;/g, '>')
      .replace(/&quot;/g, '"')
      .replace(/&apos;/g, "'");

    // 数字实体 &#123; / &#x1F600;
    let idx: number = out.indexOf('&#');
    while (idx >= 0) {
      const semi: number = out.indexOf(';', idx + 2);
      if (semi < 0) break;
      const code: string = out.substring(idx + 2, semi);
      let ch: string = '';
      try {
        if (code.length > 1 && (code.charAt(0) === 'x' || code.charAt(0) === 'X')) {
          ch = String.fromCharCode(parseInt(code.substring(1), 16));
        } else {
          ch = String.fromCharCode(parseInt(code, 10));
        }
      } catch (e) {
        ch = '';
      }
      out = out.substring(0, idx) + ch + out.substring(semi + 1);
      idx = out.indexOf('&#', idx + ch.length);
    }

    // &amp; 最后处理，避免二次解码
    out = out.replace(/&amp;/g, '&');
    return out;
  }

  /** 递归查找所有指定本地标签名的节点。 */
  static findAll(node: XNode, name: string, out: XNode[]): XNode[] {
    for (const child of node.children) {
      if (child.name === name) {
        out.push(child);
      }
      XmlParser.findAll(child, name, out);
    }
    return out;
  }

  /** 在直接子节点中找第一个指定标签（找不到再递归查找后代）。 */
  static findChild(node: XNode, name: string): XNode | null {
    for (const child of node.children) {
      if (child.name === name) return child;
    }
    const found: XNode[] = XmlParser.findAll(node, name, []);
    return found.length > 0 ? found[0] : null;
  }
}
