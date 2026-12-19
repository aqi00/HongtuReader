/**
 * 轻量 XML DOM 解析器（纯 ArkTS 实现，不依赖 ohos.xml 的回调式 API）。
 *
 * MMAP 的 Document.xml 是 MindManager 私有命名空间的大型 XML（本项目样例约 100KB），
 * 这里只需要「元素 / 属性 / 文本 / 子节点」四样东西，所以自己按字符流扫描即可，
 * 同时避开 @ohos.xml XmlPullParser 只能回调、无法直接构造树的问题。
 *
 * 支持：XML 声明、注释、CDATA、DOCTYPE、自闭合标签、单双引号属性、实体解码。
 */

/** 一个 XML 属性。 */
export class XmlAttr {
  /** 原始名，例如 ap:PlainText。 */
  name: string = '';
  /** 去掉命名空间前缀后的名字，例如 PlainText。 */
  local: string = '';
  /** 已解码实体后的属性值。 */
  value: string = '';

  constructor(name: string, value: string) {
    this.name = name;
    this.value = value;
    const idx = name.indexOf(':');
    this.local = idx >= 0 ? name.substring(idx + 1) : name;
  }
}

/** 一个 XML 元素节点。 */
export class XmlNode {
  /** 原始标签名，例如 ap:Topic。 */
  name: string = '';
  /** 去掉前缀的标签名，例如 Topic。 */
  local: string = '';
  attrs: XmlAttr[] = [];
  children: XmlNode[] = [];
  /** 直接文本（已解码），MMAP 里一般只有空白。 */
  text: string = '';
  parent: XmlNode | null = null;

  constructor(name: string) {
    this.name = name;
    const idx = name.indexOf(':');
    this.local = idx >= 0 ? name.substring(idx + 1) : name;
  }

  /** 按属性名（或去前缀名）取属性值，取不到返回空串。 */
  get(attrName: string): string {
    for (let i = 0; i < this.attrs.length; i++) {
      const a = this.attrs[i];
      if (a.name === attrName || a.local === attrName) {
        return a.value;
      }
    }
    return '';
  }

  /** 取第一个同名直接子元素。 */
  child(localName: string): XmlNode | null {
    for (let i = 0; i < this.children.length; i++) {
      const c = this.children[i];
      if (c.local === localName) {
        return c;
      }
    }
    return null;
  }

  /** 取所有同名直接子元素。 */
  childList(localName: string): XmlNode[] {
    const list: XmlNode[] = [];
    for (let i = 0; i < this.children.length; i++) {
      const c = this.children[i];
      if (c.local === localName) {
        list.push(c);
      }
    }
    return list;
  }

  /** 深度优先查找第一个同名后代元素。 */
  find(localName: string): XmlNode | null {
    for (let i = 0; i < this.children.length; i++) {
      const c = this.children[i];
      if (c.local === localName) {
        return c;
      }
      const deep = c.find(localName);
      if (deep !== null) {
        return deep;
      }
    }
    return null;
  }

  /** 深度优先收集所有同名后代元素。 */
  findAll(localName: string, out: XmlNode[]): void {
    for (let i = 0; i < this.children.length; i++) {
      const c = this.children[i];
      if (c.local === localName) {
        out.push(c);
      }
      c.findAll(localName, out);
    }
  }
}

export class XmlParser {
  private static isSpace(ch: string): boolean {
    return ch === ' ' || ch === '\t' || ch === '\r' || ch === '\n';
  }

  /** 解析 XML 文本，返回根元素（失败返回 null）。 */
  static parse(xml: string): XmlNode | null {
    const virtualRoot: XmlNode = new XmlNode('');
    let cur: XmlNode = virtualRoot;
    let i: number = 0;
    const n: number = xml.length;

    while (i < n) {
      const lt: number = xml.indexOf('<', i);
      if (lt < 0) {
        XmlParser.addText(cur, xml.substring(i));
        break;
      }
      if (lt > i) {
        XmlParser.addText(cur, xml.substring(i, lt));
      }

      // 注释
      if (xml.startsWith('<!--', lt)) {
        const e: number = xml.indexOf('-->', lt + 4);
        i = e < 0 ? n : e + 3;
        continue;
      }
      // CDATA
      if (xml.startsWith('<![CDATA[', lt)) {
        const e: number = xml.indexOf(']]>', lt + 9);
        const cdata: string = xml.substring(lt + 9, e < 0 ? n : e);
        if (cdata.length > 0) {
          cur.text += cdata;
        }
        i = e < 0 ? n : e + 3;
        continue;
      }
      // XML 声明
      if (xml.startsWith('<?', lt)) {
        const e: number = xml.indexOf('?>', lt + 2);
        i = e < 0 ? n : e + 2;
        continue;
      }
      // DOCTYPE / 其它 <! 开头的声明
      if (xml.startsWith('<!', lt)) {
        let e: number = lt + 2;
        let inBracket: boolean = false;
        while (e < n) {
          const ch: string = xml.charAt(e);
          if (ch === '[') {
            inBracket = true;
          } else if (ch === ']') {
            inBracket = false;
          } else if (ch === '>' && !inBracket) {
            break;
          }
          e++;
        }
        i = e < 0 ? n : e + 1;
        continue;
      }
      // 结束标签
      if (xml.startsWith('</', lt)) {
        const e: number = xml.indexOf('>', lt + 2);
        if (cur.parent !== null) {
          cur = cur.parent;
        }
        i = e < 0 ? n : e + 1;
        continue;
      }

      // 起始标签：先定位真正的 '>'（跳过引号里的 '>'）
      let j: number = lt + 1;
      let quote: number = 0; // 0 无引号 1 双引号 2 单引号
      while (j < n) {
        const ch: string = xml.charAt(j);
        if (quote === 0) {
          if (ch === '"') {
            quote = 1;
          } else if (ch === "'") {
            quote = 2;
          } else if (ch === '>') {
            break;
          }
        } else if (quote === 1 && ch === '"') {
          quote = 0;
        } else if (quote === 2 && ch === "'") {
          quote = 0;
        }
        j++;
      }

      const body: string = xml.substring(lt + 1, j).trim();
      const selfClose: boolean = body.endsWith('/');
      const content: string = selfClose ? body.substring(0, body.length - 1) : body;
      const node: XmlNode | null = XmlParser.parseTag(content);
      if (node !== null) {
        node.parent = cur;
        cur.children.push(node);
        if (!selfClose) {
          cur = node;
        }
      }
      i = j + 1;
    }

    for (let k = 0; k < virtualRoot.children.length; k++) {
      return virtualRoot.children[k];
    }
    return null;
  }

  /** 解析「标签名 + 属性列表」。 */
  private static parseTag(content: string): XmlNode | null {
    const n: number = content.length;
    let i: number = 0;
    while (i < n && !XmlParser.isSpace(content.charAt(i))) {
      i++;
    }
    const name: string = content.substring(0, i);
    if (name.length === 0) {
      return null;
    }
    const node: XmlNode = new XmlNode(name);

    while (i < n) {
      while (i < n && XmlParser.isSpace(content.charAt(i))) {
        i++;
      }
      if (i >= n) {
        break;
      }
      const start: number = i;
      while (i < n && !XmlParser.isSpace(content.charAt(i)) && content.charAt(i) !== '=') {
        i++;
      }
      const attrName: string = content.substring(start, i);
      while (i < n && XmlParser.isSpace(content.charAt(i))) {
        i++;
      }
      let value: string = '';
      if (i < n && content.charAt(i) === '=') {
        i++;
        while (i < n && XmlParser.isSpace(content.charAt(i))) {
          i++;
        }
        if (i < n) {
          const q: string = content.charAt(i);
          if (q === '"' || q === "'") {
            i++;
            const close: number = content.indexOf(q, i);
            const end: number = close < 0 ? n : close;
            value = content.substring(i, end);
            i = close < 0 ? n : close + 1;
          } else {
            const vs: number = i;
            while (i < n && !XmlParser.isSpace(content.charAt(i))) {
              i++;
            }
            value = content.substring(vs, i);
          }
        }
      }
      if (attrName.length > 0) {
        node.attrs.push(new XmlAttr(attrName, XmlParser.decode(value)));
      }
    }
    return node;
  }

  private static addText(node: XmlNode, raw: string): void {
    if (raw.trim().length === 0) {
      return;
    }
    node.text += XmlParser.decode(raw);
  }

  /** 解码 XML 实体（&amp; &lt; &gt; &quot; &apos; &#nn; &#xhh;）。 */
  static decode(s: string): string {
    if (s.indexOf('&') < 0) {
      return s;
    }
    let out: string = '';
    let i: number = 0;
    while (i < s.length) {
      const amp: number = s.indexOf('&', i);
      if (amp < 0) {
        out += s.substring(i);
        break;
      }
      out += s.substring(i, amp);
      const semi: number = s.indexOf(';', amp);
      if (semi < 0) {
        out += s.substring(amp);
        break;
      }
      const ent: string = s.substring(amp + 1, semi);
      let rep: string = '';
      if (ent === 'amp') {
        rep = '&';
      } else if (ent === 'lt') {
        rep = '<';
      } else if (ent === 'gt') {
        rep = '>';
      } else if (ent === 'quot') {
        rep = '"';
      } else if (ent === 'apos') {
        rep = "'";
      } else if (ent.startsWith('#x') || ent.startsWith('#X')) {
        rep = XmlParser.fromCodePoint(parseInt(ent.substring(2), 16));
      } else if (ent.startsWith('#')) {
        rep = XmlParser.fromCodePoint(parseInt(ent.substring(1), 10));
      } else {
        // 未知实体，原样保留
        out += '&' + ent + ';';
        i = semi + 1;
        continue;
      }
      out += rep;
      i = semi + 1;
    }
    return out;
  }

  private static fromCodePoint(code: number): string {
    if (isNaN(code) || code < 0) {
      return '';
    }
    if (code <= 0xffff) {
      return String.fromCharCode(code);
    }
    const v: number = code - 0x10000;
    return String.fromCharCode(0xd800 + (v >> 10), 0xdc00 + (v & 0x3ff));
  }
}
