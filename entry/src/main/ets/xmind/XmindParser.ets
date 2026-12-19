/**
 * XMind 解析器。
 *
 * 解析流程（参考 xmindparser 的实现口径）：
 *  1. XMind 文件是 ZIP，先解包到工作目录；
 *  2. 包内存在 content.json → XMind Zen / XMind 2026（JSON 格式），
 *     否则使用 content.xml（XMind 8 及更早版本）；
 *  3. 逐画布（sheet）解析根主题、子主题（attached）、浮动主题（detached）、
 *     备注（notes/plain）、标签（labels）、标记（markers）、超链接（href）、
 *     图片（xap:resources / xap:attachments）、标注（callout）、摘要（summary）、
 *     关联线（relationships）与评论（comments.xml）。
 */
import { FileUtil } from './FileUtil';
import { ZipUtil } from './ZipUtil';
import { XmlNode, XmlParser } from './XmlDom';
import { XComment, XRelation, XSheet, XTopic, XmindDoc } from './XmindModel';

/** XMind Zen / 2026 content.json 结构（只声明用到的字段）。 */
interface ZenImage {
  src?: string;
}

interface ZenNotePlain {
  content?: string;
}

interface ZenNotes {
  plain?: ZenNotePlain;
}

interface ZenMarker {
  markerId?: string;
}

interface ZenChildren {
  attached?: ZenTopic[];
  detached?: ZenTopic[];
  callout?: ZenTopic[];
  summary?: ZenTopic[];
}

interface ZenTopic {
  id?: string;
  title?: string;
  href?: string;
  branch?: string;
  labels?: string[];
  markers?: ZenMarker[];
  notes?: ZenNotes;
  image?: ZenImage;
  children?: ZenChildren;
}

interface ZenRelationship {
  end1Id?: string;
  end2Id?: string;
}

interface ZenSheet {
  id?: string;
  title?: string;
  rootTopic?: ZenTopic;
  relationships?: ZenRelationship[];
}

/** Zen 解析上下文：收集浮动主题与 id→标题映射。 */
class ZenContext {
  detached: XTopic[] = [];
  titles: Map<string, string> = new Map<string, string>();
}

/** XMind 8 解析上下文。 */
class LegacyContext {
  detached: XTopic[] = [];
  titles: Map<string, string> = new Map<string, string>();
  comments: Map<string, XComment[]> = new Map<string, XComment[]>();
}

export class XmindParser {

  /**
   * 解析一份 XMind 文件。
   * @param filePath xmind 文件路径（支持 file:// / datashare:// 等 picker URI）
   * @param workDir  解包与 HTML 输出目录（需可写）
   */
  static async parse(filePath: string, workDir: string): Promise<XmindDoc> {
    FileUtil.ensureDir(workDir);
    const entries: string[] = await ZipUtil.unzip(filePath, workDir);

    const hasJson = entries.indexOf('content.json') >= 0;
    const hasXml = entries.indexOf('content.xml') >= 0;

    if (hasJson) {
      const text = FileUtil.readText(workDir + '/content.json');
      try {
        return XmindParser.parseZen(text);
      } catch (e) {
        console.info('XmindParser.parseZen failed, fallback to xml:', String(e));
        if (!hasXml) {
          throw new Error('content.json 解析失败：' + String(e));
        }
      }
    }

    if (hasXml) {
      const xml = FileUtil.readText(workDir + '/content.xml');
      let comments = '';
      if (entries.indexOf('comments.xml') >= 0) {
        comments = FileUtil.readText(workDir + '/comments.xml');
      }
      return XmindParser.parseLegacy(xml, comments);
    }

    throw new Error('不是有效的 XMind 文件：包内缺少 content.json / content.xml');
  }

  // ============================================================
  // XMind Zen / 2026（content.json）
  // ============================================================

  private static parseZen(text: string): XmindDoc {
    const parsed: Object = JSON.parse(text);
    if (!Array.isArray(parsed)) {
      throw new Error('content.json 根节点不是数组');
    }
    const zenSheets = parsed as ZenSheet[];

    const doc = new XmindDoc();
    doc.format = 'XMind Zen/2026 (JSON)';

    for (const zenSheet of zenSheets) {
      const sheet = new XSheet();
      sheet.title = zenSheet.title === undefined ? '' : zenSheet.title;

      const ctx = new ZenContext();
      if (zenSheet.rootTopic !== undefined) {
        sheet.root = XmindParser.buildZenTopic(zenSheet.rootTopic, ctx);
      }
      sheet.detached = ctx.detached;

      // 统计主题数（含浮动主题）
      sheet.topicCount = XmindParser.countTopic(sheet.root);
      for (const d of sheet.detached) {
        sheet.topicCount += XmindParser.countTopic(d);
      }

      // 关联线
      const rels = zenSheet.relationships;
      if (rels !== undefined) {
        for (const r of rels) {
          const rel = new XRelation();
          rel.from = XmindParser.titleOfId(ctx.titles, r.end1Id);
          rel.to = XmindParser.titleOfId(ctx.titles, r.end2Id);
          sheet.relationships.push(rel);
        }
      }

      doc.sheets.push(sheet);
      doc.topicCount += sheet.topicCount;
    }

    return doc;
  }

  private static buildZenTopic(zen: ZenTopic, ctx: ZenContext): XTopic {
    const topic = new XTopic();
    topic.id = zen.id === undefined ? '' : zen.id;
    topic.title = zen.title === undefined ? '' : zen.title;
    topic.link = zen.href === undefined ? '' : zen.href;
    topic.folded = zen.branch === 'folded';

    if (zen.notes !== undefined && zen.notes.plain !== undefined) {
      const content = zen.notes.plain.content;
      if (content !== undefined) {
        topic.note = content.replace(/\r/g, '').trim();
      }
    }

    if (zen.labels !== undefined) {
      for (const label of zen.labels) {
        if (label !== '') {
          topic.labels.push(label);
        }
      }
    }

    if (zen.markers !== undefined) {
      for (const marker of zen.markers) {
        const id = marker.markerId;
        if (id !== undefined && id !== '') {
          topic.markers.push(id);
        }
      }
    }

    if (zen.image !== undefined && zen.image.src !== undefined) {
      topic.image = XmindParser.normalizeResource(zen.image.src);
    }

    const children = zen.children;
    if (children !== undefined) {
      if (children.attached !== undefined) {
        for (const c of children.attached) {
          topic.children.push(XmindParser.buildZenTopic(c, ctx));
        }
      }
      if (children.summary !== undefined) {
        for (const s of children.summary) {
          topic.summary.push(XmindParser.buildZenTopic(s, ctx));
        }
      }
      if (children.callout !== undefined) {
        for (const co of children.callout) {
          if (co.title !== undefined && co.title !== '') {
            topic.callout.push(co.title);
          }
        }
      }
      if (children.detached !== undefined) {
        for (const d of children.detached) {
          ctx.detached.push(XmindParser.buildZenTopic(d, ctx));
        }
      }
    }

    if (topic.id !== '') {
      ctx.titles.set(topic.id, topic.title);
    }
    return topic;
  }

  // ============================================================
  // XMind 8（content.xml）
  // ============================================================

  private static parseLegacy(xmlText: string, commentsXml: string): XmindDoc {
    const root = XmlParser.parse(XmindParser.stripBom(xmlText));
    if (root === null) {
      throw new Error('content.xml 解析失败');
    }

    const doc = new XmindDoc();
    doc.format = 'XMind 8 (XML)';
    const comments = XmindParser.parseComments(commentsXml);

    for (const sheetNode of root.all('sheet')) {
      const sheet = new XSheet();
      sheet.title = XmindParser.childText(sheetNode, 'title');

      const ctx = new LegacyContext();
      ctx.comments = comments;

      const rootTopicNode = sheetNode.first('topic');
      if (rootTopicNode !== null) {
        sheet.root = XmindParser.buildLegacyTopic(rootTopicNode, ctx);
      }
      sheet.detached = ctx.detached;
      sheet.topicCount = XmindParser.countTopic(sheet.root);
      for (const d of sheet.detached) {
        sheet.topicCount += XmindParser.countTopic(d);
      }

      // 关联线：end1 / end2 是主题 id
      const relsNode = sheetNode.first('relationships');
      if (relsNode !== null) {
        for (const relNode of relsNode.all('relationship')) {
          const rel = new XRelation();
          rel.from = XmindParser.titleOfId(ctx.titles, relNode.attr('end1'));
          rel.to = XmindParser.titleOfId(ctx.titles, relNode.attr('end2'));
          sheet.relationships.push(rel);
        }
      }

      doc.sheets.push(sheet);
      doc.topicCount += sheet.topicCount;
    }

    return doc;
  }

  private static buildLegacyTopic(node: XmlNode, ctx: LegacyContext): XTopic {
    const topic = new XTopic();
    topic.id = node.attr('id');
    topic.title = XmindParser.childText(node, 'title');
    topic.folded = node.attr('branch') === 'folded';

    let href = node.attr('xlink:href');
    if (href === '') {
      href = node.attr('href');
    }
    topic.link = href;

    // 备注
    const notesNode = node.first('notes');
    if (notesNode !== null) {
      const plainNode = notesNode.first('plain');
      if (plainNode !== null) {
        topic.note = plainNode.text.replace(/\r/g, '').trim();
      }
    }

    // 标签
    const labelsNode = node.first('labels');
    if (labelsNode !== null) {
      for (const labelNode of labelsNode.all('label')) {
        const label = labelNode.text.trim();
        if (label !== '') {
          topic.labels.push(label);
        }
      }
    }

    // 标记
    const markersNode = node.first('marker-refs');
    if (markersNode !== null) {
      for (const markerNode of markersNode.all('marker-ref')) {
        const markerId = markerNode.attr('marker-id');
        if (markerId !== '') {
          topic.markers.push(markerId);
        }
      }
    }

    // 图片：<xhtml:img xhtml:src="xap:attachments/xxx.png"/>
    let imgNode = node.first('xhtml:img');
    if (imgNode === null) {
      imgNode = node.first('img');
    }
    if (imgNode !== null) {
      let src = imgNode.attr('xhtml:src');
      if (src === '') {
        src = imgNode.attr('src');
      }
      topic.image = XmindParser.normalizeResource(src);
    }

    // 评论（comments.xml 以 object-id 关联主题 id）
    if (topic.id !== '') {
      const comments = ctx.comments.get(topic.id);
      if (comments !== undefined) {
        for (const c of comments) {
          topic.comments.push(c.author + '：' + c.content);
        }
      }
    }

    // 子主题 / 摘要 / 浮动主题
    const childrenNode = node.first('children');
    if (childrenNode !== null) {
      for (const topicsNode of childrenNode.all('topics')) {
        const type = topicsNode.attr('type');
        const topicNodes = topicsNode.all('topic');
        if (type === 'summary') {
          for (const summaryNode of topicNodes) {
            topic.summary.push(XmindParser.buildLegacyTopic(summaryNode, ctx));
          }
        } else if (type === 'detached') {
          for (const detachedNode of topicNodes) {
            ctx.detached.push(XmindParser.buildLegacyTopic(detachedNode, ctx));
          }
        } else {
          for (const childNode of topicNodes) {
            topic.children.push(XmindParser.buildLegacyTopic(childNode, ctx));
          }
        }
      }
    }

    if (topic.id !== '') {
      ctx.titles.set(topic.id, topic.title);
    }
    return topic;
  }

  /** 解析 comments.xml，按 object-id 分组。 */
  private static parseComments(commentsXml: string): Map<string, XComment[]> {
    const map = new Map<string, XComment[]>();
    if (commentsXml.trim() === '') {
      return map;
    }
    const root = XmlParser.parse(XmindParser.stripBom(commentsXml));
    if (root === null) {
      return map;
    }
    for (const commentNode of root.all('comment')) {
      const objectId = commentNode.attr('object-id');
      if (objectId === '') {
        continue;
      }
      const comment = new XComment();
      comment.author = commentNode.attr('author');
      comment.content = XmindParser.childText(commentNode, 'content');
      let list = map.get(objectId);
      if (list === undefined) {
        list = [];
        map.set(objectId, list);
      }
      list.push(comment);
    }
    return map;
  }

  // ============================================================
  // 通用工具
  // ============================================================

  /** 递归统计主题数量（含子主题与摘要主题）。 */
  private static countTopic(topic: XTopic | null): number {
    if (topic === null) {
      return 0;
    }
    let total = 1;
    for (const child of topic.children) {
      total += XmindParser.countTopic(child);
    }
    for (const summary of topic.summary) {
      total += XmindParser.countTopic(summary);
    }
    return total;
  }

  private static titleOfId(titles: Map<string, string>, id: string | undefined): string {
    if (id === undefined || id === '') {
      return '(未知主题)';
    }
    const title = titles.get(id);
    if (title === undefined) {
      return '(未知主题)';
    }
    return title === '' ? '(空主题)' : title;
  }

  /** 把 xap:resources / xap:attachments 转成解包目录下的相对路径。 */
  private static normalizeResource(src: string): string {
    if (src === '') {
      return '';
    }
    if (src.startsWith('xap:attachments/')) {
      return 'attachments/' + src.substring('xap:attachments/'.length);
    }
    if (src.startsWith('xap:resources/')) {
      return 'resources/' + src.substring('xap:resources/'.length);
    }
    if (src.startsWith('xap:')) {
      return src.substring(4);
    }
    // 外部文件链接不作为图片展示
    if (src.startsWith('file://') || src.startsWith('http://') || src.startsWith('https://')) {
      return '';
    }
    return src;
  }

  private static childText(node: XmlNode, name: string): string {
    const child = node.first(name);
    return child === null ? '' : child.text;
  }

  private static stripBom(text: string): string {
    if (text.length > 0 && text.charCodeAt(0) === 0xFEFF) {
      return text.substring(1);
    }
    return text;
  }
}
