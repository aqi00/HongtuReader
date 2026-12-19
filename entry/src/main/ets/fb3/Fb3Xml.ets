import { util, xml } from '@kit.ArkTS';
import { fileIo } from '@kit.CoreFileKit';
import { BusinessError } from '@kit.BasicServicesKit';

/**
 * FB3 使用的轻量 XML 节点树。
 *
 * 鸿蒙 @ohos.xml 的 XmlPullParser 是回调式解析器，没有 DOM 游标接口，
 * 因此先把 XML 解析成节点树，再由上层做元数据 / 目录 / 正文遍历。
 * 与 FB2 模块保持独立，避免解析 FB3 时依赖 FB2 的实现细节。
 */
export class Fb3XmlNode {
  name: string = '';
  attrs: Map<string, string> = new Map<string, string>();
  children: Fb3XmlNode[] = [];
  text: string = '';

  /** 读取属性；ignoreNameSpace=true 时 xlink:href 会变成 href。 */
  getAttr(key: string): string {
    const value: string | undefined = this.attrs.get(key);
    return value === undefined ? '' : value;
  }

  hasAttr(key: string): boolean {
    return this.attrs.has(key);
  }

  /** 第一个同名直接子节点。 */
  child(name: string): Fb3XmlNode | null {
    for (const c of this.children) {
      if (c.name === name) {
        return c;
      }
    }
    return null;
  }

  /** 所有同名直接子节点。 */
  childrenNamed(name: string): Fb3XmlNode[] {
    const out: Fb3XmlNode[] = [];
    for (const c of this.children) {
      if (c.name === name) {
        out.push(c);
      }
    }
    return out;
  }

  /** 深度优先查找第一个同名后代节点（不含自身）。 */
  find(name: string): Fb3XmlNode | null {
    for (const c of this.children) {
      if (c.name === name) {
        return c;
      }
      const found: Fb3XmlNode | null = c.find(name);
      if (found !== null) {
        return found;
      }
    }
    return null;
  }

  /** 深度优先收集所有同名后代节点。 */
  findAll(name: string, out: Fb3XmlNode[]): void {
    for (const c of this.children) {
      if (c.name === name) {
        out.push(c);
      }
      c.findAll(name, out);
    }
  }

  /**
   * 节点自身及所有后代的文本。
   * separator 默认空串，适合行内文本拼接（避免 Russian 单词中间被插入空格）。
   */
  deepText(separator: string = ''): string {
    const sep: string = separator;
    let result: string = this.text;
    for (const c of this.children) {
      const part: string = c.deepText(sep);
      if (part.length === 0) {
        continue;
      }
      result += (result.length > 0 ? sep : '') + part;
    }
    return result;
  }

  /** 归一化文本：合并空白，用于标题 / 元数据。 */
  normalizedText(): string {
    return this.deepText(' ').replace(/\s+/g, ' ').trim();
  }
}

/** FB3 XML 读取与解析工具。 */
export class Fb3Xml {
  /** 读取整个文件为 ArrayBuffer。 */
  static readArrayBuffer(path: string): ArrayBuffer | null {
    try {
      const size: number = fileIo.statSync(path).size;
      if (size <= 0) {
        return new ArrayBuffer(0);
      }
      const buffer = new ArrayBuffer(size);
      const file = fileIo.openSync(path, fileIo.OpenMode.READ_ONLY);
      try {
        fileIo.readSync(file.fd, buffer, { offset: 0, length: size });
      } finally {
        fileIo.closeSync(file);
      }
      return buffer;
    } catch (e) {
      const err = e as BusinessError;
      console.info('Fb3Xml.readArrayBuffer failed: ' + err.message);
      return null;
    }
  }

  /** 读取 UTF-8 文本文件，并解码 XML 字符实体。 */
  static readText(path: string): string {
    const buffer: ArrayBuffer | null = Fb3Xml.readArrayBuffer(path);
    if (buffer === null || buffer.byteLength === 0) {
      return '';
    }
    return decodeXmlEntities(bufferToUtf8(buffer));
  }

  /** 解析 XML 文件为节点树。 */
  static parseFile(path: string): Fb3XmlNode | null {
    const buffer: ArrayBuffer | null = Fb3Xml.readArrayBuffer(path);
    if (buffer === null || buffer.byteLength === 0) {
      return null;
    }

    const root = new Fb3XmlNode();
    root.name = '#document';
    const stack: Fb3XmlNode[] = [root];
    let currentAttrs: Map<string, string> = root.attrs;

    const options: xml.ParseOptions = {
      supportDoctype: false,
      ignoreNameSpace: true,
      tokenValueCallbackFunction: (eventType: xml.EventType, value: xml.ParseInfo): boolean => {
        if (eventType === xml.EventType.START_TAG) {
          const node = new Fb3XmlNode();
          node.name = value.getName();
          stack[stack.length - 1].children.push(node);
          stack.push(node);
          currentAttrs = node.attrs;
        } else if (eventType === xml.EventType.END_TAG) {
          if (stack.length > 1) {
            stack.pop();
          }
          currentAttrs = stack[stack.length - 1].attrs;
        } else if (eventType === xml.EventType.TEXT || eventType === xml.EventType.CDSECT) {
          stack[stack.length - 1].text += value.getText();
        }
        return true;
      },
      attributeValueCallbackFunction: (name: string, value: string): boolean => {
        currentAttrs.set(name, value);
        return true;
      }
    };

    try {
      // FB3 的 description.xml 大量使用 &#x410; 形式的字符引用。
      // API 12+ 的 XmlPullParser 会把实体引用单独作为事件抛出，
      // 这里先在文本层解码，保证回调收到的都是真实字符。
      const decoded: string = decodeXmlEntities(bufferToUtf8(buffer));
      const encoder = new util.TextEncoder();
      const encoded: Uint8Array = encoder.encodeInto(decoded);
      const parseBuffer = new ArrayBuffer(encoded.byteLength);
      new Uint8Array(parseBuffer).set(encoded);

      const parser = new xml.XmlPullParser(parseBuffer, 'utf-8');
      parser.parseXml(options);
    } catch (e) {
      const err = e as BusinessError;
      console.info('Fb3Xml.parseFile failed: ' + err.message);
      return null;
    }
    return root;
  }

  /** 深度优先查找 root 下第一个名为 name 的节点；找不到返回 null。 */
  static first(root: Fb3XmlNode | null, name: string): Fb3XmlNode | null {
    if (root === null) {
      return null;
    }
    return root.find(name);
  }
}

/** 用 TextDecoder 把 ArrayBuffer 按 UTF-8 解码。 */
export function bufferToUtf8(buffer: ArrayBuffer): string {
  const decoder = util.TextDecoder.create('utf-8', { ignoreBOM: true });
  return decoder.decodeToString(new Uint8Array(buffer));
}

/**
 * 解码 XML 字符实体，包括：
 * - 数字引用：&#x410; / &#1040;
 * - 五个预定义实体：&lt; &gt; &amp; &apos; &quot;
 *
 * 单次正则替换，避免 &amp;#x410; 被二次解码。
 */
export function decodeXmlEntities(text: string): string {
  if (text.indexOf('&') < 0) {
    return text;
  }
  return text.replace(/&(#x[0-9a-fA-F]+|#[0-9]+|lt|gt|amp|apos|quot);/g,
    (match: string, entity: string): string => {
      if (entity.startsWith('#x') || entity.startsWith('#X')) {
        const code: number = parseInt(entity.substring(2), 16);
        return codePointToString(code, match);
      }
      if (entity.startsWith('#')) {
        const code: number = parseInt(entity.substring(1), 10);
        return codePointToString(code, match);
      }
      if (entity === 'lt') {
        return '<';
      }
      if (entity === 'gt') {
        return '>';
      }
      if (entity === 'apos') {
        return "'";
      }
      if (entity === 'quot') {
        return '"';
      }
      if (entity === 'amp') {
        return '&';
      }
      return match;
    });
}

function codePointToString(code: number, fallback: string): string {
  if (Number.isNaN(code) || code < 0 || code > 0x10FFFF) {
    return fallback;
  }
  try {
    return String.fromCodePoint(code);
  } catch (e) {
    return fallback;
  }
}
