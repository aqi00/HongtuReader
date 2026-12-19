import { XmlNode, XmlParser } from './XmlDom';
import { ZipUtils } from './ZipUtils';

/**
 * MMAP（MindManager 思维导图）解析器。
 *
 * 格式要点（参考 mmap2md.py 与 MindManager 2003 公开 XSD）：
 *   - .mmap 本质是 ZIP 容器，正文在压缩包根目录的 Document.xml；
 *   - 根元素 ap:Map，其下 ap:OneTopic/ap:Topic 是中心主题；
 *   - 每个 ap:Topic 下 ap:SubTopics/ap:Topic 递归表示下级主题；
 *   - 主题文字在 ap:Text 的 PlainText 属性里，样式在 ap:Text/ap:Font 属性里；
 *   - ap:TopicViewGroup/ap:Collapsed 表示该主题在导图里是否折叠。
 *
 * 与 mmap2md 的差异：这里保留完整的树结构与字体样式，供 UI 渲染大纲 / 脑图，
 * 而不是直接拍平成 Markdown 文本。
 */

/** 主题字体样式（来自 ap:Text/ap:Font）。 */
export class MmapStyle {
  /** 文字颜色 #rrggbb，空串表示未指定。 */
  color: string = '';
  /** 字号（pt），0 表示未指定。 */
  fontSize: number = 0;
  bold: boolean = false;
  italic: boolean = false;
  underline: boolean = false;
  strike: boolean = false;
}

/** 一个主题节点。 */
export class MmapNode {
  /** 主题文字。 */
  text: string = '';
  /** 超链接（ap:Hyperlink/@Url）。 */
  hyperlink: string = '';
  /** 图标（ap:OneStockIcon/@IconType，已去掉 urn:mindjet: 前缀）。 */
  icons: string[] = [];
  /** 任务优先级（1~9），0 表示无。 */
  priority: number = 0;
  /** 任务进度百分比（0~100），-1 表示无。 */
  progress: number = -1;
  /** 是否折叠。 */
  collapsed: boolean = false;
  style: MmapStyle = new MmapStyle();
  children: MmapNode[] = [];
  /** 层级：0 = 中心主题。 */
  depth: number = 0;

  // ---------- 以下字段由 MmapLayout 在渲染前填充 ----------
  lines: string[] = [];
  fontSizePx: number = 13;
  x: number = 0;
  y: number = 0;
  w: number = 0;
  h: number = 0;
  subH: number = 0;
}

/** 整份导图。 */
export class MmapDocument {
  title: string = '';
  root: MmapNode | null = null;
  /** 从中心主题可达的主题总数。 */
  topicCount: number = 0;
  /** 最大层级（0 = 只有根节点）。 */
  maxDepth: number = 0;
  /** 文档内声明的主题总数（ap:Statistics），仅供参考。 */
  declaredTopicCount: number = 0;
  wordCount: number = 0;
  language: string = '';
  author: string = '';
  created: string = '';
  modified: string = '';
  version: string = '';
  /** 是否有折叠主题。 */
  hasCollapsed: boolean = false;
}

export class MmapParseResult {
  success: boolean = false;
  error: string = '';
  doc: MmapDocument = new MmapDocument();
}

export class MmapParser {

  /** 解析一个 .mmap 文件。 */
  static async parse(path: string): Promise<MmapParseResult> {
    const result: MmapParseResult = new MmapParseResult();
    try {
      const bytes: Uint8Array = ZipUtils.readAllBytes(path);
      if (bytes.length === 0) {
        result.error = '文件为空';
        return result;
      }

      let xmlText: string = '';
      if (MmapParser.isZip(bytes)) {
        xmlText = await ZipUtils.getEntryText(path, 'Document.xml');
        if (xmlText.length === 0) {
          result.error = '不是有效的 MMAP 文件：压缩包内缺少 Document.xml';
          return result;
        }
      } else {
        // 少数导出工具直接输出未压缩的 XML
        xmlText = ZipUtils.bytesToString(bytes);
        if (xmlText.indexOf('<ap:Map') < 0 && xmlText.indexOf(':Map') < 0) {
          result.error = '不是有效的 MMAP 文件';
          return result;
        }
      }

      const rootEl: XmlNode | null = XmlParser.parse(xmlText);
      if (rootEl === null) {
        result.error = 'Document.xml 解析失败';
        return result;
      }
      const mapEl: XmlNode | null = rootEl.local === 'Map' ? rootEl : rootEl.find('Map');
      if (mapEl === null) {
        result.error = 'Document.xml 中缺少 ap:Map 根元素';
        return result;
      }

      const oneTopic: XmlNode | null = mapEl.child('OneTopic');
      let rootTopicEl: XmlNode | null = oneTopic !== null ? oneTopic.child('Topic') : null;
      if (rootTopicEl === null) {
        rootTopicEl = mapEl.find('Topic');
      }
      if (rootTopicEl === null) {
        result.error = 'Document.xml 中没有主题节点';
        return result;
      }

      const doc: MmapDocument = new MmapDocument();
      doc.root = MmapParser.parseTopic(rootTopicEl, 0);
      doc.title = doc.root.text;
      MmapParser.readMeta(mapEl, doc);

      doc.topicCount = MmapParser.count(doc.root);
      doc.maxDepth = MmapParser.depthOf(doc.root, 0);
      doc.hasCollapsed = MmapParser.hasCollapsed(doc.root);

      result.doc = doc;
      result.success = true;
      return result;
    } catch (e) {
      result.error = '解析异常：' + String(e);
      console.info('MmapParser.parse failed', String(e));
      return result;
    }
  }

  // ============================================================
  // 节点解析
  // ============================================================

  private static parseTopic(el: XmlNode, depth: number): MmapNode {
    const node: MmapNode = new MmapNode();
    node.depth = depth;

    // 主题文字与字体样式
    const textEl: XmlNode | null = el.child('Text');
    if (textEl !== null) {
      node.text = textEl.get('PlainText');
      if (node.text.length === 0) {
        node.text = textEl.text.trim();
      }
      const fontEl: XmlNode | null = textEl.child('Font');
      if (fontEl !== null) {
        node.style = MmapParser.parseStyle(fontEl);
      }
    }
    node.text = node.text.replace(/\r\n/g, '\n').trim();

    // 超链接
    const linkEl: XmlNode | null = el.child('Hyperlink');
    if (linkEl !== null) {
      node.hyperlink = linkEl.get('Url');
    }

    // 折叠状态
    const viewGroup: XmlNode | null = el.child('TopicViewGroup');
    if (viewGroup !== null) {
      const collapsedEl: XmlNode | null = viewGroup.child('Collapsed');
      if (collapsedEl !== null) {
        node.collapsed = collapsedEl.get('Collapsed') === 'true';
      }
    }

    // 图标
    const iconsGroup: XmlNode | null = el.child('IconsGroup');
    if (iconsGroup !== null) {
      const iconEls: XmlNode[] = [];
      iconsGroup.findAll('OneStockIcon', iconEls);
      for (let i = 0; i < iconEls.length; i++) {
        let type: string = iconEls[i].get('IconType');
        const idx: number = type.lastIndexOf(':');
        if (idx >= 0) {
          type = type.substring(idx + 1);
        }
        if (type.length > 0) {
          node.icons.push(type);
        }
      }
    }

    // 任务优先级 / 进度
    const prioEl: XmlNode | null = el.child('TaskPriority');
    if (prioEl !== null) {
      node.priority = MmapParser.trailingNumber(prioEl.get('TaskPriority'));
    }
    const pctEl: XmlNode | null = el.child('TaskPercentage');
    if (pctEl !== null) {
      const v: number = MmapParser.trailingNumber(pctEl.get('TaskPercentage'));
      if (v >= 0 && v <= 100) {
        node.progress = v;
      }
    }

    // 下级主题
    const subTopics: XmlNode | null = el.child('SubTopics');
    if (subTopics !== null) {
      const subs: XmlNode[] = subTopics.childList('Topic');
      for (let i = 0; i < subs.length; i++) {
        node.children.push(MmapParser.parseTopic(subs[i], depth + 1));
      }
    }
    return node;
  }

  private static parseStyle(fontEl: XmlNode): MmapStyle {
    const style: MmapStyle = new MmapStyle();
    style.color = MmapParser.normalizeColor(fontEl.get('Color'));
    const sizeText: string = fontEl.get('Size');
    if (sizeText.length > 0) {
      const v: number = Number.parseFloat(sizeText);
      if (!isNaN(v) && v > 0) {
        style.fontSize = v;
      }
    }
    style.bold = fontEl.get('Bold') === 'true';
    style.italic = fontEl.get('Italic') === 'true';
    style.underline = fontEl.get('Underline') === 'true';
    style.strike = fontEl.get('Strikethrough') === 'true';
    return style;
  }

  /** MindManager 颜色是 aarrggbb（如 ff282828），转成 #rrggbb；全透明返回空串。 */
  private static normalizeColor(raw: string): string {
    let s: string = raw.trim();
    if (s.startsWith('#')) {
      s = s.substring(1);
    }
    if (s.length === 8) {
      if (s.substring(0, 2) === '00') {
        return '';
      }
      s = s.substring(2);
    }
    if (s.length !== 6) {
      return '';
    }
    for (let i = 0; i < 6; i++) {
      const c: string = s.charAt(i).toLowerCase();
      const isHex: boolean = (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f');
      if (!isHex) {
        return '';
      }
    }
    return '#' + s.toLowerCase();
  }

  /** 取字符串结尾的数字，例如 urn:mindjet:Prio1 -> 1。 */
  private static trailingNumber(s: string): number {
    if (s.length === 0) {
      return 0;
    }
    let end: number = s.length;
    let start: number = end;
    while (start > 0) {
      const c: string = s.charAt(start - 1);
      if (c >= '0' && c <= '9') {
        start--;
      } else {
        break;
      }
    }
    if (start === end) {
      return 0;
    }
    return parseInt(s.substring(start, end), 10);
  }

  // ============================================================
  // 元信息与统计
  // ============================================================

  private static readMeta(mapEl: XmlNode, doc: MmapDocument): void {
    const group: XmlNode | null = mapEl.child('DocumentGroup');
    if (group !== null) {
      const langEl: XmlNode | null = group.child('Language');
      if (langEl !== null) {
        doc.language = langEl.get('Language');
      }
      const authorEl: XmlNode | null = group.child('Author');
      if (authorEl !== null) {
        doc.author = authorEl.get('UserName');
      }
      const versionEl: XmlNode | null = group.child('Version');
      if (versionEl !== null) {
        doc.version = versionEl.get('Major');
      }
      const statsEl: XmlNode | null = group.child('Statistics');
      if (statsEl !== null) {
        doc.declaredTopicCount = MmapParser.intAttr(statsEl, 'NumberOfTopics');
        doc.wordCount = MmapParser.intAttr(statsEl, 'NumberOfWords');
      }
      const stampEl: XmlNode | null = group.child('DateTimeStamps');
      if (stampEl !== null) {
        doc.created = stampEl.get('Created');
        doc.modified = stampEl.get('LastModified');
      }
    }
  }

  private static intAttr(el: XmlNode, name: string): number {
    const v: number = parseInt(el.get(name), 10);
    return isNaN(v) ? 0 : v;
  }

  private static count(node: MmapNode): number {
    let c: number = 1;
    for (let i = 0; i < node.children.length; i++) {
      c += MmapParser.count(node.children[i]);
    }
    return c;
  }

  private static depthOf(node: MmapNode, depth: number): number {
    let max: number = depth;
    for (let i = 0; i < node.children.length; i++) {
      const d: number = MmapParser.depthOf(node.children[i], depth + 1);
      if (d > max) {
        max = d;
      }
    }
    return max;
  }

  private static hasCollapsed(node: MmapNode): boolean {
    if (node.collapsed && node.children.length > 0) {
      return true;
    }
    for (let i = 0; i < node.children.length; i++) {
      if (MmapParser.hasCollapsed(node.children[i])) {
        return true;
      }
    }
    return false;
  }

  private static isZip(bytes: Uint8Array): boolean {
    return bytes.length >= 4 && bytes[0] === 0x50 && bytes[1] === 0x4b &&
      (bytes[2] === 0x03 || bytes[2] === 0x05 || bytes[2] === 0x07);
  }
}
