import { Fb2Meta, Fb2Title } from '../fb2/Fb2Meta';
import { Fb3Package } from './Fb3Package';
import { Fb3XmlNode } from './Fb3Xml';

const DIVIDER: string = '~@~';

/**
 * FB3 元数据 / 目录提取器。
 *
 * 字段映射参考 crengine-ng fb3fmt.cpp：
 * - FB3 description.xml + core.xml 提供书目信息；
 * - body.xml 提供章节（section）结构；
 * - 包根 .rels 的 thumbnail 关系提供封面。
 */
export class Fb3Extractor {

  /** 读取正文根节点 fb3-body。 */
  static bodyRoot(pkg: Fb3Package): Fb3XmlNode | null {
    const root: Fb3XmlNode | null = pkg.readXml(pkg.bodyPartName());
    if (root === null) {
      return null;
    }
    const body: Fb3XmlNode | null = root.child('fb3-body');
    return body === null ? root : body;
  }

  /** 读取描述根节点 fb3-description。 */
  private static descriptionRoot(pkg: Fb3Package): Fb3XmlNode | null {
    const root: Fb3XmlNode | null = pkg.readXml(pkg.descriptionPartName());
    if (root === null) {
      return null;
    }
    const description: Fb3XmlNode | null = root.child('fb3-description');
    return description === null ? root : description;
  }

  /** 读取 core.xml 根节点。 */
  private static coreRoot(pkg: Fb3Package): Fb3XmlNode | null {
    const root: Fb3XmlNode | null = pkg.readXml(pkg.corePartName());
    if (root === null) {
      return null;
    }
    const core: Fb3XmlNode | null = root.child('coreProperties');
    return core === null ? root : core;
  }

  /** 提取书名、作者、分类、简介、语言、封面等。 */
  static getBookMeta(pkg: Fb3Package): Fb2Meta {
    const meta = new Fb2Meta();
    const description: Fb3XmlNode | null = Fb3Extractor.descriptionRoot(pkg);
    const core: Fb3XmlNode | null = Fb3Extractor.coreRoot(pkg);

    // 书名：description/title/main，缺失时取 core.xml dc:title。
    if (description !== null) {
      const titleNode: Fb3XmlNode | null = description.child('title');
      if (titleNode !== null) {
        const main: Fb3XmlNode | null = titleNode.child('main');
        meta.title = meta.updateString(main !== null ? main.normalizedText() : titleNode.normalizedText());
      }
    }
    if (meta.title.length === 0 && core !== null) {
      const coreTitle: Fb3XmlNode | null = core.child('title');
      if (coreTitle !== null) {
        meta.title = meta.updateString(coreTitle.normalizedText());
      }
    }
    // 实体引用解析异常时，用已解码的原始 XML 回退提取一次，避免出现 "9" 之类的单字符数字。
    if (Fb3Extractor.suspicious(meta.title)) {
      const raw: string = pkg.readText(pkg.descriptionPartName());
      const fallback: string = Fb3Extractor.extractMainAfter(raw, '<title>');
      if (fallback.length > 0) {
        meta.title = meta.updateString(fallback);
      }
    }

    // 作者：description/fb3-relations/subject[@link='author']。
    const authorNames: string[] = [];
    if (description !== null) {
      const relations: Fb3XmlNode | null = description.child('fb3-relations');
      if (relations !== null) {
        for (const subject of relations.childrenNamed('subject')) {
          if (subject.getAttr('link') !== 'author') {
            continue;
          }
          let name: string = '';
          const first: Fb3XmlNode | null = subject.child('first-name');
          const middle: Fb3XmlNode | null = subject.child('middle-name');
          const last: Fb3XmlNode | null = subject.child('last-name');
          if (first !== null) {
            name += first.normalizedText();
          }
          if (middle !== null) {
            const middleText: string = middle.normalizedText();
            if (middleText.length > 0) {
              name += (name.length > 0 ? ' ' : '') + middleText;
            }
          }
          if (last !== null) {
            const lastText: string = last.normalizedText();
            if (lastText.length > 0) {
              name += (name.length > 0 ? ' ' : '') + lastText;
            }
          }
          if (name.length === 0) {
            const titleNode: Fb3XmlNode | null = subject.child('title');
            if (titleNode !== null) {
              name = titleNode.normalizedText();
            }
          }
          if (name.length > 0) {
            authorNames.push(name);
          }
        }
      }
    }
    if (authorNames.length === 0 && core !== null) {
      const creator: Fb3XmlNode | null = core.child('creator');
      if (creator !== null && creator.normalizedText().length > 0) {
        authorNames.push(creator.normalizedText());
      }
    }
    meta.author = meta.updateString(authorNames.join(', '));
    if (Fb3Extractor.suspicious(meta.author)) {
      const raw: string = pkg.readText(pkg.descriptionPartName());
      const fallback: string = Fb3Extractor.extractAuthors(raw);
      if (fallback.length > 0) {
        meta.author = meta.updateString(fallback);
      }
    }
    console.info('Fb3Extractor meta title=' + meta.title + ' author=' + meta.author);

    // 分类 / 关键词。
    if (description !== null) {
      const classification: Fb3XmlNode | null = description.child('fb3-classification');
      if (classification !== null) {
        const subjects: string[] = [];
        for (const subject of classification.childrenNamed('subject')) {
          const value: string = subject.normalizedText();
          if (value.length > 0) {
            subjects.push(value);
          }
        }
        meta.genre = meta.updateString(subjects.join(', '));
      }
      const lang: Fb3XmlNode | null = description.child('lang');
      if (lang !== null) {
        meta.lang = meta.updateString(lang.normalizedText());
      }
      const written: Fb3XmlNode | null = description.child('written');
      if (written !== null) {
        const date: Fb3XmlNode | null = written.child('date');
        if (date !== null) {
          const value: string = date.getAttr('value');
          meta.year = meta.updateString(value.length > 0 ? value : date.normalizedText());
        }
      }
      const annotation: Fb3XmlNode | null = description.child('annotation');
      if (annotation !== null) {
        const paragraphs: string[] = [];
        for (const p of annotation.childrenNamed('p')) {
          const value: string = p.normalizedText();
          if (value.length > 0) {
            paragraphs.push(value);
          }
        }
        meta.annotation = meta.updateString(
          paragraphs.length > 0 ? paragraphs.join(' ') : annotation.normalizedText()
        );
      }
      const relations: Fb3XmlNode | null = description.child('fb3-relations');
      if (relations !== null && meta.publisher.length === 0) {
        for (const subject of relations.childrenNamed('subject')) {
          if (subject.getAttr('link') !== 'publisher') {
            continue;
          }
          const titleNode: Fb3XmlNode | null = subject.child('title');
          if (titleNode !== null) {
            meta.publisher = meta.updateString(titleNode.normalizedText());
            break;
          }
        }
      }
    }

    if (core !== null) {
      if (meta.annotation.length === 0) {
        const subject: Fb3XmlNode | null = core.child('subject');
        const descriptionNode: Fb3XmlNode | null = core.child('description');
        if (descriptionNode !== null) {
          meta.annotation = meta.updateString(descriptionNode.normalizedText());
        } else if (subject !== null) {
          meta.annotation = meta.updateString(subject.normalizedText());
        }
      }
      const keywords: Fb3XmlNode | null = core.child('keywords');
      if (keywords !== null) {
        meta.keywords = meta.updateString(keywords.normalizedText());
      }
      if (meta.lang.length === 0) {
        const language: Fb3XmlNode | null = core.child('language');
        if (language !== null) {
          meta.lang = meta.updateString(language.normalizedText());
        }
      }
      if (meta.year.length === 0) {
        const created: Fb3XmlNode | null = core.child('created');
        if (created !== null) {
          meta.year = meta.updateString(created.normalizedText());
        }
      }
    }

    meta.coverImage = pkg.readBytes(pkg.coverPartName());
    return meta;
  }

  /** 获取章节目录。section 层级从 1 开始，支持嵌套 section。 */
  static getTitles(pkg: Fb3Package): Fb2Title[] {
    const result: Fb2Title[] = [];
    const body: Fb3XmlNode | null = Fb3Extractor.bodyRoot(pkg);
    if (body === null) {
      return result;
    }
    Fb3Extractor.collectTitles(body, 0, result);
    return result;
  }

  private static collectTitles(node: Fb3XmlNode, depth: number, out: Fb2Title[]): void {
    for (const child of node.children) {
      if (child.name !== 'section') {
        continue;
      }
      const sectionDepth: number = depth + 1;
      const titleNode: Fb3XmlNode | null = child.child('title');
      if (titleNode !== null) {
        let title: string = titleNode.normalizedText();
        if (title.length > 0) {
          if (child.getAttr('clipped') === 'true' || child.child('clipped') !== null) {
            title += '（试读）';
          }
          const entry = new Fb2Title();
          entry.section = sectionDepth;
          entry.title = title;
          entry.raw = sectionDepth + DIVIDER + '[' + title + ']#' + out.length;
          out.push(entry);
        }
      }
      Fb3Extractor.collectTitles(child, sectionDepth, out);
    }
  }

  /** 获取简介纯文本。 */
  static getOverview(pkg: Fb3Package): string {
    const meta: Fb2Meta = Fb3Extractor.getBookMeta(pkg);
    return meta.annotation.replace(/\s+/g, ' ').trim();
  }

  /** 单字符或纯数字结果视为解析异常。 */
  private static suspicious(value: string): boolean {
    if (value.length <= 1) {
      return true;
    }
    return /^\d+$/.test(value);
  }

  /** 从 marker 之后取第一个 <main> 的文本。 */
  private static extractMainAfter(raw: string, marker: string): string {
    const start: number = raw.indexOf(marker);
    if (start < 0) {
      return '';
    }
    return Fb3Extractor.tagValue(raw.substring(start), 'main');
  }

  /** 从已解码的 description.xml 原始文本中提取作者。 */
  private static extractAuthors(raw: string): string {
    const result: string[] = [];
    let pos: number = 0;
    while (pos < raw.length) {
      const start: number = raw.indexOf('<subject', pos);
      if (start < 0) {
        break;
      }
      const end: number = raw.indexOf('</subject>', start);
      if (end < 0) {
        break;
      }
      pos = end + '</subject>'.length;
      const block: string = raw.substring(start, pos);
      if (block.indexOf('link="author"') < 0 && block.indexOf("link='author'") < 0) {
        continue;
      }
      let name: string = Fb3Extractor.tagValue(block, 'first-name');
      const middle: string = Fb3Extractor.tagValue(block, 'middle-name');
      const last: string = Fb3Extractor.tagValue(block, 'last-name');
      if (middle.length > 0) {
        name += (name.length > 0 ? ' ' : '') + middle;
      }
      if (last.length > 0) {
        name += (name.length > 0 ? ' ' : '') + last;
      }
      if (name.length === 0) {
        name = Fb3Extractor.tagValue(Fb3Extractor.tagValue(block, 'title'), 'main');
      }
      if (name.length > 0) {
        result.push(name);
      }
    }
    return result.join(', ');
  }

  /** 取简单标签的文本，不依赖 XML 解析器事件。 */
  private static tagValue(block: string, tag: string): string {
    const open: string = '<' + tag + '>';
    const close: string = '</' + tag + '>';
    const start: number = block.indexOf(open);
    if (start < 0) {
      return '';
    }
    const end: number = block.indexOf(close, start + open.length);
    if (end < 0) {
      return '';
    }
    return block.substring(start + open.length, end).trim();
  }
}
