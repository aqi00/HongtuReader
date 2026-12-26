/**
 * Amazon KFX (Kindle Format 10 / YJ) 标准符号表 ID。
 * 移植自 ebook-rs: src/kfx/symbols.rs
 */
export class KfxSymbols {
  /** 标准符号最大 ID，超过此值的符号属于文档局部符号表（doc_symbols） */
  static readonly YJ_MAX_ID: number = 851;
  static readonly LOCAL_SYMBOL_BASE: number = 852;

  static readonly CONTENT_BODY: number = 145;
  static readonly METADATA_RECORD: number = 258;
  static readonly STORYLINE_FRAGMENT: number = 259;
  static readonly SECTION_BLOCK: number = 260;
  static readonly NAVIGATION_TOC: number = 389;
  static readonly BOOK_METADATA: number = 490;
  static readonly RAW_MEDIA_RESOURCE: number = 412;
  static readonly RAW_MEDIA_TYPE: number = 417;
  static readonly RAW_FONT_TYPE: number = 418;
  static readonly INDEX_TABLE_OFFSET: number = 413;
  static readonly INDEX_TABLE_LENGTH: number = 414;
  static readonly DOC_SYMBOL_OFFSET: number = 415;
  static readonly DOC_SYMBOL_LENGTH: number = 416;
  static readonly DOCUMENT_DATA: number = 538;
  static readonly CONTENT_FEATURES: number = 585;

  // 结构内的字段符号 ID
  static readonly F_CONTENT: number = 145;                 // content (content reference / inline text)
  static readonly F_CONTENT_LIST: number = 146;            // content_list / children / blocks
  static readonly F_COLSPAN: number = 148;
  static readonly F_ROWSPAN: number = 149;
  static readonly F_PAGE_STYLE: number = 141;
  static readonly F_STYLE_EVENTS: number = 142;
  static readonly F_EVENT_OFFSET: number = 143;
  static readonly F_EVENT_LENGTH: number = 144;
  static readonly F_BLOCK_TYPE: number = 159;
  static readonly F_EID: number = 155;                     // element id
  static readonly F_STYLE: number = 157;                   // style symbol
  static readonly F_FONT_FAMILY: number = 11;
  static readonly F_FORMAT: number = 161;
  static readonly F_MIME: number = 162;
  static readonly F_EXT_RES: number = 164;
  static readonly F_LOCATION: number = 165;
  static readonly F_ORDER: number = 169;                   // reading order
  static readonly F_ORDER_ELEMENTS: number = 170;
  static readonly F_STORY: number = 176;                   // content_chunks / story symbol
  static readonly F_ANCHOR_HREF: number = 179;
  static readonly F_RESOURCE: number = 175;                // image resource symbol
  static readonly F_ANCHOR_URI: number = 186;
  static readonly F_ANCHOR_POS: number = 183;
  static readonly F_FONTS: number = 262;
  static readonly F_ANCHORS: number = 266;
  static readonly F_ALT_TEXT: number = 584;
  static readonly F_CATEGORISED_METADATA: number = 491;
  static readonly F_METADATA_ENTRIES: number = 258;
  static readonly F_META_KEY: number = 492;
  static readonly F_META_VALUE: number = 307;
  static readonly F_META_KEY_ALT: number = 493;
  static readonly F_META_VALUE_ALT: number = 494;
  static readonly F_DIRECTION: number = 192;
  static readonly F_BIDI: number = 674;
  static readonly F_DIR: number = 682;
  static readonly F_CONTENT_REF_ID: number = 4;
  static readonly F_CONTENT_REF_INDEX: number = 403;
  static readonly F_NAV_CONTAINERS: number = 392;
  static readonly F_NAV_TYPE: number = 235;
  static readonly F_NAV_UNITS: number = 247;
  static readonly F_NAV_LABEL: number = 241;
  static readonly F_NAV_LABEL_TEXT: number = 244;
  static readonly F_NAV_TARGET: number = 246;
  static readonly F_LEGACY_TITLE: number = 153;
  static readonly F_LEGACY_ID: number = 224;
  static readonly F_LEGACY_AUTHOR: number = 222;
  static readonly F_LEGACY_PUBLISHER: number = 232;
  static readonly F_LEGACY_LANGUAGE: number = 161;

  // 常见枚举符号
  static readonly SYM_LIST: number = 276;
  static readonly SYM_IMAGE: number = 271;
  static readonly SYM_TABLE: number = 278;
  static readonly SYM_RTL: number = 375;
  static readonly SYM_LTR: number = 376;
  static readonly SYM_NAV_TOC_CONTAINER: number = 212;
  static readonly SYM_FMT_PNG: number = 284;
  static readonly SYM_FMT_JPEG: number = 285;
  static readonly SYM_FMT_GIF: number = 286;
  static readonly SYM_FMT_BMP: number = 599;
  static readonly SYM_BIDI_BDI: number = 676;
  static readonly SYM_BIDI_BDO: number = 677;
  static readonly SYM_LOCAL_SYMBOL_TABLE: number = 3;
  static readonly SYM_ION_SYMBOL_TABLE_FIELD: number = 7;
}
