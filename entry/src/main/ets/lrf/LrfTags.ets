/**
 * LRF Tag 长度表（移植自 calibre 的 tags.py）。
 * 索引 = tag 的低字节（tag 形如 low, 0xF5，即 0xF500 + low）。
 * 值含义：
 *   >=0  : 固定内容长度（tag 总长度 = 2 + 值）
 *   -1   : string 类型（2 字节长度 + 数据，内容用 UTF-16）
 *   -2   : type_one 类型（2 字节 count + count*4 字节 id 列表）
 *   -3   : tag_78 复合类型
 *   -99  : unknown / 未定义
 *   0    : 未定义（按 2 字节跳过，保守处理）
 */
export const LRF_TAG_SIZES: number[] = [
  6, 0, 4, 4, 4, 0, 0, 4, 4, 4, 4, -2, 0, 2, 2, 0,
  0, 2, 2, 2, 2, 2, -1, 4, 4, 2, 2, 2, 2, 2, 2, 0,
  0, 2, 2, 2, 2, 2, 2, 2, 2, 2, 6, 2, 2, 2, 4, 2,
  2, 2, 2, 2, 2, 2, 4, 4, 4, 2, 0, 12, 2, 2, 4, 2,
  0, 0, 2, 2, 2, -99, 2, 2, 0, 0, 0, 0, 0, 0, 0, 0,
  0, 0, 2, 0, 0, 0, 0, 0, 0, 2, 8, 2, 0, 0, 0, 0,
  4, 0, 2, 2, 2, 2, 2, 2, -3, 2, 2, 4, 4, 0, 0, 0,
  0, 0, 4, 0, -99, 0, 4, 0, 0, 0, 0, 0, 0, 0, 0, 0,
  0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
  0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
  0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
  0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
  2, 2, 2, 2, 2, 0, 2, 2, 0, 0, 0, 0, 0, 0, 0, 0,
  0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
  0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
  0, 2, 4, 4, 2, 4, 4, 4, 4, 6, 0, 0, 0, 0, 0, 0,
];

/** 常见 tag 低字节常量 */
export class LrfTagId {
  static readonly OBJECT_START: number = 0x00;   // 0xF500
  static readonly OBJECT_END: number = 0x01;     // 0xF501
  static readonly LINK: number = 0x03;           // 0xF503
  static readonly STREAM_SIZE: number = 0x04;    // 0xF504
  static readonly OBJ_LIST: number = 0x0B;       // 0xF50B type_one
  static readonly REF_OBJ_ID: number = 0x4C;     // 0xF54C Image.refstream (DWORD)
  static readonly STREAM_FLAGS: number = 0x54;   // 0xF554
  static readonly STREAM_DATA: number = 0x05;    // 0xF505
  static readonly STREAM_END: number = 0x06;     // 0xF506
  static readonly FONT_FILENAME: number = 0x59;  // 0xF559 string
  static readonly FONT_FACENAME: number = 0x5A;  // 0xF55A string
  static readonly PAGE_LIST: number = 0x5C;      // 0xF55C type_one (PageTree)
  static readonly TEXT_STRING: number = 0xCC;    // 0xF5CC textstring
  static readonly CR: number = 0xD2;             // 0xF5D2 换行
}

/** 对象类型（ObjectStart 中的 obj_type） */
export class LrfObjType {
  static readonly PAGE_TREE: number = 0x01;
  static readonly PAGE: number = 0x02;
  static readonly HEADER: number = 0x03;
  static readonly FOOTER: number = 0x04;
  static readonly PAGE_ATTR: number = 0x05;
  static readonly BLOCK: number = 0x06;
  static readonly BLOCK_ATTR: number = 0x07;
  static readonly MINI_PAGE: number = 0x08;
  static readonly TEXT: number = 0x0A;
  static readonly TEXT_ATTR: number = 0x0B;
  static readonly IMAGE: number = 0x0C;
  static readonly CANVAS: number = 0x0D;
  static readonly IMAGE_STREAM: number = 0x11;
  static readonly SOUND_STREAM: number = 0x17;
  static readonly FONT: number = 0x19;
  static readonly BOOK_ATTR: number = 0x1C;
  static readonly SIMPLE_TEXT: number = 0x1D;
  static readonly TOC: number = 0x1E;
}

/**
 * 根据 tag 低字节计算「标签头 + 内容」需要跳过的总字节数。
 * 输入 buf 与 tag 起始位置 pos（buf[pos]=low, buf[pos+1]=0xF5）。
 */
export function tagTotalSize(buf: Uint8Array, pos: number): number {
  const low = buf[pos];
  const size = low < LRF_TAG_SIZES.length ? LRF_TAG_SIZES[low] : 0;
  if (size >= 0) {
    return 2 + size;
  } else if (size === -1) {
    // string: 2(header) + 2(length) + length
    if (pos + 4 <= buf.length) {
      return 4 + LrfBytesU16(buf, pos + 2);
    }
    return 2;
  } else if (size === -2) {
    // type_one: 2(header) + 2(count) + count*4
    if (pos + 4 <= buf.length) {
      return 4 + 4 * LrfBytesU16(buf, pos + 2);
    }
    return 2;
  } else if (size === -3) {
    // tag_78: 4 + 2(F516 string) + 2
    if (pos + 4 <= buf.length) {
      const strLen = LrfBytesU16(buf, pos + 2 + 4 + 2 - 2); // 尽力而为
      return 2 + 4 + 2 + Math.min(strLen, 512) + 2;
    }
    return 2;
  }
  return 2;
}

function LrfBytesU16(buf: Uint8Array, off: number): number {
  return (buf[off] | (buf[off + 1] << 8)) & 0xffff;
}
