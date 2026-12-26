/**
 * IMP (SoftBook / REB 1200 / eBookWise-1150) 电子书解析器 —— ArkTS 移植版。
 *
 * 解析规范参考：
 *   - EBook::Tools::IMP / EBook::Tools::LZSS (Zed Pobre, GPLv2)
 *   - Droid IMP Reader (Michael Scott)
 *
 * 文件结构：
 *   48 字节头（0x02 处魔数 "BOOKDOUG"）
 *   + book properties（resdiroffset - 24 字节，NUL 分隔字符串）
 *   + .RES 目录名（resdirlength 字节）
 *   + 连续的 TOC 表（v1 每条 10 字节，v2 每条 20 字节）
 *   + 连续的资源块（每块 = TOC 头 + 资源数据）
 *     其中 '    ' 为 DATA.FRK（LZSS 压缩正文），'!!cm' 给出 LZSS 位宽，
 *     ImRn 给出正文 0x0F 处的插图引用，GIF / JPEG / PNG / PICT / PIC2 为图片库。
 */
import { LzssDecoder } from './LzssDecoder';

/** 单个资源块。 */
export class ImpResource {
  name: string = '';
  type: string = '';
  size: number = 0;
  data: Uint8Array = new Uint8Array(0);
}

/** 从图片资源库中解出的一张图片。 */
export class ImpImage {
  /** 查找键，形如 "PNG :128" */
  key: string = '';
  /** 原始四位类型标识，如 "PNG " */
  type: string = '';
  /** 图片 ID */
  id: number = 0;
  /** 导出用扩展名：gif / jpg / png / pic */
  ext: string = 'png';
  /** 导出文件名，如 PNG_0080.png */
  fileName: string = '';
  data: Uint8Array = new Uint8Array(0);
}

/** 解析后的整本书。 */
export class ImpBook {
  version: number = 0;
  device: number = 0;
  compression: number = 0;
  encryption: number = 0;
  fileCount: number = 0;
  resDirName: string = '';
  identifier: string = '';
  category: string = '';
  title: string = '';
  author: string = '';
  outPages: number = 0;
  /** 从正文标题段落统计出的章节数 */
  chapterCount: number = 0;
  /** DATA.FRK 解压后的原始正文（含控制字符） */
  text: Uint8Array = new Uint8Array(0);
  /** 按查找键索引的图片 */
  images: Map<string, ImpImage> = new Map<string, ImpImage>();
  /** 正文偏移 -> 图片查找键（对应正文中的 0x0F 图片标记） */
  imageRefs: Map<number, string> = new Map<number, string>();
  /** 非致命提示信息（如部分图片索引异常） */
  warnings: string[] = [];
}

export class ImpParser {
  private static readonly IMAGE_TYPES: string[] = ['GIF ', 'JPEG', 'PICT', 'PIC2', 'PNG '];
  private static readonly DEVICE_EBW1150: number = 2;

  /** 解析 IMP 文件字节内容。 */
  static parse(data: Uint8Array): ImpBook {
    if (data.length < 48) {
      throw new Error('文件过短，不是有效的 IMP 电子书');
    }
    if (ImpParser.ascii(data, 2, 8) !== 'BOOKDOUG') {
      throw new Error('缺少 BOOKDOUG 魔数，不是有效的 IMP 电子书');
    }

    const book: ImpBook = new ImpBook();
    book.version = ImpParser.u16be(data, 0);
    if (book.version < 1 || book.version > 2) {
      throw new Error('不支持的 IMP 版本: ' + book.version);
    }
    const fileCount: number = ImpParser.u16be(data, 0x12);
    const resDirLength: number = ImpParser.u16be(data, 0x14);
    const resDirOffset: number = ImpParser.u16be(data, 0x16);
    book.fileCount = fileCount;
    book.compression = ImpParser.u32be(data, 0x20);
    book.encryption = ImpParser.u32be(data, 0x24);
    book.device = (data[0x2b] >> 4) & 0x0f;

    // 头部剩余 24 字节，因此 book properties 长度为 resdiroffset - 24
    const propLength: number = resDirOffset - 24;
    let pos: number = 48;
    if (propLength < 0 || pos + propLength + resDirLength > data.length) {
      throw new Error('IMP 头部 book properties 长度非法');
    }
    const props: string[] = ImpParser.splitCstrings(data.subarray(pos, pos + propLength));
    pos += propLength;
    book.resDirName = ImpParser.ascii(data, pos, resDirLength);
    pos += resDirLength;

    // 书籍属性：identifier, category, subcategory, title, lastname, middlename, firstname
    if (props.length > 0) book.identifier = props[0];
    if (props.length > 1) book.category = props[1];
    if (props.length > 2) {
      const sub: string = props[2];
      const m: RegExpExecArray | null = /outPages=(\d+)/.exec(sub);
      if (m !== null) {
        book.outPages = parseInt(m[1], 10);
      }
    }
    if (props.length > 3) book.title = props[3];
    const nameParts: string[] = [];
    if (props.length > 6 && props[6].length > 0) nameParts.push(props[6]);
    if (props.length > 5 && props[5].length > 0) nameParts.push(props[5]);
    if (props.length > 4 && props[4].length > 0) nameParts.push(props[4]);
    book.author = nameParts.join(' ').trim();
    if (book.title.length === 0) book.title = book.resDirName.replace(/\.RES$/i, '').replace(/_/g, ' ');

    // 1) 读取完整的 TOC（v1: 10 字节/条，v2: 20 字节/条）
    const entrySize: number = book.version === 1 ? 10 : 20;
    const tocEnd: number = pos + fileCount * entrySize;
    if (tocEnd > data.length) {
      throw new Error('IMP TOC 超出文件长度');
    }
    const toc: ImpResource[] = [];
    for (let i: number = 0; i < fileCount; i++) {
      const off: number = pos + i * entrySize;
      const res: ImpResource = new ImpResource();
      res.name = ImpParser.ascii(data, off, 4);
      if (book.version === 1) {
        res.size = ImpParser.u32be(data, off + 6);
        res.type = '    ';
      } else {
        res.size = ImpParser.u32be(data, off + 8);
        res.type = ImpParser.ascii(data, off + 12, 4);
      }
      toc.push(res);
    }
    pos = tocEnd;

    // 2) 读取各资源块（每块前仍重复一次 TOC 头，随后为 size 字节数据）
    const byType: Map<string, ImpResource[]> = new Map<string, ImpResource[]>();
    for (let i: number = 0; i < toc.length; i++) {
      const res: ImpResource = toc[i];
      if (res.size < 0 || pos + entrySize + res.size > data.length) {
        throw new Error('资源块 #' + i + ' (' + res.name + ') 超出文件长度');
      }
      const start: number = pos + entrySize;
      res.data = data.subarray(start, start + res.size);
      let list: ImpResource[] | undefined = byType.get(res.type);
      if (list === undefined) {
        list = [];
        byType.set(res.type, list);
      }
      list.push(res);
      pos = start + res.size;
    }

    // 3) 从 !!cm 读取 LZSS 位宽（缺省 offsetBits=14, lengthBits=3）
    let offsetBits: number = 14;
    let lengthBits: number = 3;
    const cmList: ImpResource[] | undefined = byType.get('!!cm');
    if (cmList !== undefined && cmList.length > 0) {
      const cm: Uint8Array = cmList[0].data;
      if (cm.length >= 14 && ImpParser.ascii(cm, 2, 4) === '!!cm') {
        const indexOffset: number = ImpParser.u32be(cm, 10);
        if (indexOffset >= 4 && indexOffset + 2 <= cm.length) {
          const ob: number = ImpParser.u16be(cm, indexOffset - 4);
          const lb: number = ImpParser.u16be(cm, indexOffset - 2);
          if (ob + lb <= 32 && ob >= 2 && lb >= 1) {
            offsetBits = ob;
            lengthBits = lb;
          }
        }
      }
    }

    // 4) 解析图片资源库（GIF / JPEG / PNG / PICT / PIC2）
    for (let t: number = 0; t < ImpParser.IMAGE_TYPES.length; t++) {
      const imgType: string = ImpParser.IMAGE_TYPES[t];
      const list: ImpResource[] | undefined = byType.get(imgType);
      if (list === undefined) continue;
      for (let i: number = 0; i < list.length; i++) {
        ImpParser.parseImageResource(book, list[i].data, imgType);
      }
    }

    // 5) 解析 ImRn：正文 0x0F 位置 -> 图片资源 ID
    const imrnList: ImpResource[] | undefined = byType.get('ImRn');
    if (imrnList !== undefined && imrnList.length > 0) {
      ImpParser.parseImRn(book, imrnList[0].data);
    }

    // 6) 解压 DATA.FRK 正文
    const dataList: ImpResource[] | undefined = byType.get('    ');
    if (dataList === undefined || dataList.length === 0) {
      throw new Error('未找到 DATA.FRK 正文资源');
    }
    if (book.encryption !== 0) {
      throw new Error('该 IMP 文件正文已加密（DES），开源解析器不支持解密正文');
    }
    const rawText: Uint8Array = dataList[0].data;
    if (book.compression === 1) {
      book.text = LzssDecoder.uncompress(rawText, lengthBits, offsetBits, 1);
    } else if (book.compression === 0) {
      book.text = rawText;
    } else {
      throw new Error('不支持的 IMP 压缩类型: ' + book.compression);
    }
    if (book.text.length === 0) {
      throw new Error('DATA.FRK 解压结果为空');
    }
    book.chapterCount = ImpParser.countChapters(book.text);
    return book;
  }

  /**
   * 从正文中统计章节标题数量，支持两种常见 IMP 排版：
   *   - "1." / "12." 形式的独立编号段落
   *   - "CHAPTER 1" / "PROLOGUE" / "EPILOGUE" 形式的标题段落
   */
  private static countChapters(text: Uint8Array): number {
    let count: number = 0;
    let start: number = 0;
    for (let i: number = 0; i <= text.length; i++) {
      if (i !== text.length && text[i] !== 0x0b) {
        continue;
      }
      // 去掉段落前面的空白与控制字符，只取开头一小段做标题判断
      let p: number = start;
      while (p < i && (text[p] === 0x09 || text[p] === 0x20 || text[p] === 0x0d ||
        text[p] === 0x0a || text[p] === 0x0e || text[p] === 0x13)) {
        p++;
      }
      const end: number = Math.min(i, p + 64);
      let head: string = '';
      for (let k: number = p; k < end; k++) {
        head += String.fromCharCode(text[k]);
      }
      head = head.trim();
      if (/^\d{1,3}\.$/.test(head) ||
        /^(CHAPTER|CHAP\.?)\s+[0-9IVXLC]+\b/i.test(head) ||
        /^(PROLOGUE|EPILOGUE)$/i.test(head)) {
        count++;
      }
      start = i + 1;
    }
    return count;
  }

  /** 解析单个图片资源（如 "PNG "），提取其中的图片条目。 */
  private static parseImageResource(book: ImpBook, data: Uint8Array, imgType: string): void {
    if (data.length <= 32) return;
    if (ImpParser.ascii(data, 2, 4) !== imgType) return;
    const tocOffset: number = ImpParser.u32be(data, 10);
    const entrySize: number = book.device === ImpParser.DEVICE_EBW1150 ? 14 : 12;
    if (tocOffset < 32 || tocOffset > data.length) return;
    const count: number = Math.floor((data.length - tocOffset) / entrySize);
    const ext: string = ImpParser.extOfType(imgType);
    for (let i: number = 0; i < count; i++) {
      const e: number = tocOffset + i * entrySize;
      let id: number;
      let length: number;
      let offset: number;
      if (book.device === ImpParser.DEVICE_EBW1150) {
        // 1150: vvVVv（小端），14 字节
        id = ImpParser.u16le(data, e);
        length = ImpParser.u32le(data, e + 4);
        offset = ImpParser.u32le(data, e + 8);
      } else {
        // 1200: nNNn（大端），12 字节
        id = ImpParser.u16be(data, e);
        length = ImpParser.u32be(data, e + 2);
        offset = ImpParser.u32be(data, e + 6);
      }
      if (length <= 0 || offset < 0 || offset + length > data.length) continue;
      const image: ImpImage = new ImpImage();
      image.key = imgType + ':' + id;
      image.type = imgType;
      image.id = id;
      image.ext = ext;
      image.fileName = ext.toUpperCase() + '_' + ImpParser.hex4(id) + '.' + ext;
      image.data = data.subarray(offset, offset + length);
      book.images.set(image.key, image);
    }
  }

  /** 解析 ImRn 资源，建立正文偏移到图片查找键的映射。 */
  private static parseImRn(book: ImpBook, data: Uint8Array): void {
    if (data.length <= 44) return;
    if (ImpParser.ascii(data, 2, 4) !== 'ImRn') return;
    const is1150: boolean = book.device === ImpParser.DEVICE_EBW1150;
    const recSize: number = is1150 ? 36 : 32;
    const count: number = Math.floor((data.length - 32 - 12) / recSize);
    for (let i: number = 0; i < count; i++) {
      const s: number = 32 + i * recSize;
      if (s + recSize > data.length) break;
      let offset: number;
      let rawType: string;
      let id: number;
      if (is1150) {
        // 1150: VVvvVvvVVa[4]v，小端；实际字段占 34 字节，末 2 字节为保留位
        offset = ImpParser.u32le(data, s + 20);
        rawType = ImpParser.ascii(data, s + 28, 4);
        id = ImpParser.u16le(data, s + 32);
      } else {
        // 1200: NNnnNnNNa[4]n，大端
        offset = ImpParser.u32be(data, s + 18);
        rawType = ImpParser.ascii(data, s + 26, 4);
        id = ImpParser.u16be(data, s + 30);
      }
      // 1150 书中图片类型标识是反序存放的
      const imgType: string = is1150 ? ImpParser.fixReversedType(rawType) : rawType;
      const key: string = imgType + ':' + id;
      if (book.images.has(key)) {
        book.imageRefs.set(offset, key);
      } else if (book.warnings.length < 5) {
        book.warnings.push('插图引用 ' + key + ' 在图片库中未找到（正文偏移 ' + offset + '）');
      }
    }
  }

  private static fixReversedType(t: string): string {
    if (t === ' FIG') return 'GIF ';
    if (t === 'GEPJ') return 'JPEG';
    if (t === ' GNP') return 'PNG ';
    if (t === '2CIP') return 'PIC2';
    if (t === 'TCIP') return 'PICT';
    return t;
  }

  private static extOfType(t: string): string {
    if (t === 'GIF ') return 'gif';
    if (t === 'JPEG') return 'jpg';
    if (t === 'PICT') return 'pic';
    if (t === 'PIC2') return 'png';
    if (t === 'PNG ') return 'png';
    return 'png';
  }

  private static hex4(v: number): string {
    const s: string = (v & 0xffff).toString(16).toUpperCase();
    return ('0000' + s).substring(s.length);
  }

  /** 将 NUL 分隔的属性区拆成字符串数组。 */
  private static splitCstrings(data: Uint8Array): string[] {
    const result: string[] = [];
    let start: number = 0;
    for (let i: number = 0; i <= data.length; i++) {
      if (i === data.length || data[i] === 0) {
        result.push(ImpParser.ascii(data, start, i - start));
        start = i + 1;
      }
    }
    return result;
  }

  /** 按 Latin-1 读取 ASCII/字节串（IMP 内部字符串均为单字节）。 */
  private static ascii(data: Uint8Array, off: number, len: number): string {
    let s: string = '';
    const end: number = Math.min(off + len, data.length);
    for (let i: number = off; i < end; i++) {
      s += String.fromCharCode(data[i]);
    }
    return s;
  }

  private static u16be(d: Uint8Array, o: number): number {
    return (d[o] << 8) | d[o + 1];
  }

  private static u32be(d: Uint8Array, o: number): number {
    return ((d[o] << 24) | (d[o + 1] << 16) | (d[o + 2] << 8) | d[o + 3]) >>> 0;
  }

  private static u16le(d: Uint8Array, o: number): number {
    return (d[o] | (d[o + 1] << 8)) & 0xffff;
  }

  private static u32le(d: Uint8Array, o: number): number {
    return ((d[o] | (d[o + 1] << 8) | (d[o + 2] << 16) | (d[o + 3] << 24)) >>> 0);
  }
}
