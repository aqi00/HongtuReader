/**
 * 轻量 XML DOM 解析器（纯 ArkTS）。
 *
 * XMind 8 的 content.xml 带命名空间前缀（xhtml:img / xlink:href / xmap-content），
 * 系统 XmlPullParser 只有回调式 API 且不保留前缀信息，因此这里实现一个保留原始标签名的
 * 轻量 DOM：支持 XML 声明、注释、CDATA、自闭合标签、单双引号属性与实体解码。
 */

export class XmlNode {
  name: string = '';
  attrs: Map<string, string> = new Map<string, string>();
  children: XmlNode[] = [];
  text: string = '';

  constructor(name: string) {
    this.name = name;
  }

  /** 取属性值，不存在返回空串。 */
  attr(name: string): string {
    const v = this.attrs.get(name);
    return v === undefined ? '' : v;
  }

  /** 取第一个同名直接子节点。 */
  first(name: string): XmlNode | null {
    for (const child of this.children) {
      if (child.name === name) {
        return child;
      }
    }
    return null;
  }

  /** 取所有同名直接子节点。 */
  all(name: string): XmlNode[] {
    const list: XmlNode[] = [];
    for (const child of this.children) {
      if (child.name === name) {
        list.push(child);
      }
    }
    return list;
  }
}

export class XmlParser {
  private src: string = '';
  private pos: number = 0;
  private len: number = 0;

  /** 解析 XML 文本，返回根节点（失败返回 null）。 */
  static parse(text: string): XmlNode | null {
    const parser = new XmlParser();
    parser.src = text;
    parser.len = text.length;
    return parser.run();
  }

  private run(): XmlNode | null {
    const stack: XmlNode[] = [];
    let root: XmlNode | null = null;

    while (this.pos < this.len) {
      const lt = this.src.indexOf('<', this.pos);
      if (lt < 0) {
        this.appendText(stack, this.src.substring(this.pos));
        break;
      }
      if (lt > this.pos) {
        this.appendText(stack, this.src.substring(this.pos, lt));
      }

      if (this.src.startsWith('<!--', lt)) {
        const end = this.src.indexOf('-->', lt + 4);
        this.pos = end < 0 ? this.len : end + 3;
        continue;
      }
      if (this.src.startsWith('<![CDATA[', lt)) {
        const end = this.src.indexOf(']]>', lt + 9);
        const cdata = this.src.substring(lt + 9, end < 0 ? this.len : end);
        this.appendText(stack, cdata);
        this.pos = end < 0 ? this.len : end + 3;
        continue;
      }
      if (this.src.startsWith('<?', lt)) {
        const end = this.src.indexOf('?>', lt + 2);
        this.pos = end < 0 ? this.len : end + 2;
        continue;
      }
      if (this.src.startsWith('<!', lt)) {
        const end = this.src.indexOf('>', lt + 2);
        this.pos = end < 0 ? this.len : end + 1;
        continue;
      }
      if (this.src.startsWith('</', lt)) {
        const end = this.src.indexOf('>', lt + 2);
        this.pos = end < 0 ? this.len : end + 1;
        if (stack.length > 0) {
          stack.pop();
        }
        continue;
      }

      // 开始标签
      let p = lt + 1;
      while (p < this.len && !XmlParser.isSpace(this.src.charAt(p)) &&
        this.src.charAt(p) !== '>' && this.src.charAt(p) !== '/') {
        p++;
      }
      const node = new XmlNode(this.src.substring(lt + 1, p));

      let selfClose = false;
      while (p < this.len) {
        while (p < this.len && XmlParser.isSpace(this.src.charAt(p))) {
          p++;
        }
        if (p >= this.len) {
          break;
        }
        const ch = this.src.charAt(p);
        if (ch === '>') {
          p++;
          break;
        }
        if (ch === '/') {
          selfClose = true;
          p++;
          continue;
        }

        const attrStart = p;
        while (p < this.len && !XmlParser.isSpace(this.src.charAt(p)) &&
          this.src.charAt(p) !== '=' && this.src.charAt(p) !== '>' && this.src.charAt(p) !== '/') {
          p++;
        }
        const attrName = this.src.substring(attrStart, p);
        while (p < this.len && XmlParser.isSpace(this.src.charAt(p))) {
          p++;
        }

        let attrValue = '';
        if (p < this.len && this.src.charAt(p) === '=') {
          p++;
          while (p < this.len && XmlParser.isSpace(this.src.charAt(p))) {
            p++;
          }
          if (p < this.len) {
            const quote = this.src.charAt(p);
            if (quote === '"' || quote === '\'') {
              p++;
              const endQuote = this.src.indexOf(quote, p);
              attrValue = this.src.substring(p, endQuote < 0 ? this.len : endQuote);
              p = endQuote < 0 ? this.len : endQuote + 1;
            } else {
              const valueStart = p;
              while (p < this.len && !XmlParser.isSpace(this.src.charAt(p)) &&
                this.src.charAt(p) !== '>') {
                p++;
              }
              attrValue = this.src.substring(valueStart, p);
            }
          }
        }
        if (attrName !== '') {
          node.attrs.set(attrName, XmlParser.decodeEntities(attrValue));
        }
      }

      this.pos = p;
      if (stack.length > 0) {
        stack[stack.length - 1].children.push(node);
      } else if (root === null) {
        root = node;
      }
      if (!selfClose) {
        stack.push(node);
      }
    }

    return root;
  }

  private appendText(stack: XmlNode[], text: string): void {
    if (text.length === 0 || stack.length === 0) {
      return;
    }
    stack[stack.length - 1].text += XmlParser.decodeEntities(text);
  }

  private static isSpace(ch: string): boolean {
    return ch === ' ' || ch === '\t' || ch === '\n' || ch === '\r';
  }

  /** 解码 XML 实体（命名实体 + 十进制/十六进制字符引用）。 */
  static decodeEntities(text: string): string {
    if (text.indexOf('&') < 0) {
      return text;
    }
    let out = '';
    let i = 0;
    while (i < text.length) {
      const ch = text.charAt(i);
      if (ch !== '&') {
        out += ch;
        i++;
        continue;
      }
      const semi = text.indexOf(';', i + 1);
      if (semi < 0 || semi - i > 12) {
        out += ch;
        i++;
        continue;
      }
      const entity = text.substring(i + 1, semi);
      let rep = '';
      if (entity === 'lt') {
        rep = '<';
      } else if (entity === 'gt') {
        rep = '>';
      } else if (entity === 'amp') {
        rep = '&';
      } else if (entity === 'quot') {
        rep = '"';
      } else if (entity === 'apos') {
        rep = '\'';
      } else if (entity.startsWith('#x') || entity.startsWith('#X')) {
        const code = parseInt(entity.substring(2), 16);
        rep = Number.isNaN(code) ? '&' + entity + ';' : String.fromCharCode(code);
      } else if (entity.startsWith('#')) {
        const code = parseInt(entity.substring(1), 10);
        rep = Number.isNaN(code) ? '&' + entity + ';' : String.fromCharCode(code);
      } else {
        rep = '&' + entity + ';';
      }
      out += rep;
      i = semi + 1;
    }
    return out;
  }
}
