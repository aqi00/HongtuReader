/**
 * XMind 数据模型。
 *
 * 统一抽象 XMind 8（content.xml）与 XMind Zen / 2026（content.json）两种格式，
 * 参考 xmindparser 的解析口径：标题、备注、标签、标记、链接、图片、标注、摘要、子主题。
 */

/** 主题备注/评论。 */
export class XComment {
  author: string = '';
  content: string = '';
}

/** 一个思维导图主题（节点）。 */
export class XTopic {
  id: string = '';
  title: string = '';
  note: string = '';
  labels: string[] = [];
  markers: string[] = [];
  link: string = '';
  /** 图片在解包目录中的相对路径（如 resources/xxx.png） */
  image: string = '';
  comments: string[] = [];
  /** 标注（callout）文字 */
  callout: string[] = [];
  /** 摘要主题 */
  summary: XTopic[] = [];
  /** 子主题（attached） */
  children: XTopic[] = [];
  /** 默认是否折叠 */
  folded: boolean = false;
}

/** 两个主题之间的关联线。 */
export class XRelation {
  from: string = '';
  to: string = '';
}

/** 一个画布（Sheet）。 */
export class XSheet {
  title: string = '';
  root: XTopic | null = null;
  /** 浮动主题（detached） */
  detached: XTopic[] = [];
  relationships: XRelation[] = [];
  topicCount: number = 0;
}

/** 一份 XMind 文档。 */
export class XmindDoc {
  /** 格式描述，如 "XMind 8 (XML)" / "XMind Zen·2026 (JSON)" */
  format: string = '';
  sheets: XSheet[] = [];
  topicCount: number = 0;
}
