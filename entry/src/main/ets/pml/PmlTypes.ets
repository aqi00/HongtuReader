/**
 * PML 解析相关的数据模型。
 */

/** PML 元数据块（\v ... \v）中解析出的书籍信息。 */
export class PmlMetadata {
  title: string = '';
  author: string = '';
  publisher: string = '';
  isbn: string = '';
  copyright: string = '';
  subject: string = '';
  /** 原始键值对（键统一转为大写）。 */
  raw: Map<string, string> = new Map<string, string>();

  /** 取原始字段。 */
  get(key: string): string {
    const v = this.raw.get(key.toUpperCase());
    return v === undefined ? '' : v;
  }
}

/** 目录项，对应 PML 的 \x / \Xn / \Cn 标题标记。 */
export class PmlTocItem {
  /** 层级：0 = \x，1 = \X0，2 = \X1 …… */
  level: number = 0;
  /** 正文中的锚点 id。 */
  id: string = '';
  title: string = '';

  constructor(level: number, id: string, title: string) {
    this.level = level;
    this.id = id;
    this.title = title;
  }
}

/** 解析结果。 */
export class PmlParseResult {
  success: boolean = true;
  error: string = '';
  /** 正文 HTML 片段（未包裹 html/head）。 */
  html: string = '';
  metadata: PmlMetadata = new PmlMetadata();
  toc: PmlTocItem[] = [];
}
