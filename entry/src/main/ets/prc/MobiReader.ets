/**
 * MobiPocket PRC 解析（identity: BOOKMOBI / TEXTREAD）。
 *
 * 大量 .prc 电子书并非纯 PalmDOC，而是 MobiPocket 格式。其记录 0 既是
 * PalmDOC 头（compression/records），又是 MOBI 头。参考：
 *   - calibre/ebooks/mobi/reader/headers.py （BookHeader / EXTHHeader）
 *   - calibre/ebooks/mobi/reader/mobi6.py  （extract_text / sizeof_trailing_entries）
 *
 * 支持范围：MOBI6（version <= 6）文本，compression 1(无压缩)/2(PalmDOC)，
 * UTF-8 与 cp1252 代码页，EXTH 元数据（标题/作者/语言）。KF8 会尽量按
 * MOBI6 的第一个文本流读取。HUFF/CDIC (compression 174) 暂不支持。
 */
import { MobiResult, PrcImage, BookMeta, TocItem, emptyMeta } from './PrcTypes';
import { PrcDecoder } from './PrcDecoder';
import { PrcHtml } from './PrcHtml';

/** 从 MOBI 头解析出的关键字段。 */
class MobiHeader {
  compression: number = 1;       // 1=原始, 2=PalmDOC, 174=HUFF/CDIC
  textRecords: number = 0;       // 正文记录数
  codepage: number = 1252;       // 65001=UTF-8
  mobiVersion: number = 6;
  extraFlags: number = 0;        // 0xF2 处的 extra data flags
  exthFlag: number = 0;
  firstImageIndex: number = 0xFFFFFFFF;
  title: string = '';
  headerLength: number = 0;
  exthOffset: number = 0;        // 相对记录 0 的绝对偏移
}

export class MobiReader {

  /** 供分发器判断某 identity 是否可解析。 */
  static readonly IDENTITIES: Array<string> = ['BOOKMOBI', 'TEXTREAD'];

  static async parse(records: Array<Uint8Array>): Promise<MobiResult> {
    if (records.length === 0) {
      throw new Error('MobiPocket 文件缺少头记录');
    }
    const r0: Uint8Array = records[0];
    const header: MobiHeader = MobiReader.parseHeader(r0);

    if (header.compression === 174) {
      throw new Error('暂不支持 HUFF/CDIC 压缩的 MOBI 文件（compression=174）');
    }
    if (header.compression !== 1 && header.compression !== 2) {
      throw new Error(`不支持的 MOBI 压缩方式：${header.compression}`);
    }

    // 1) 拼接并解压正文记录（含尾部 multibyte 重叠处理）
    const textParts: Array<Uint8Array> = [];
    const end: number = Math.min(records.length, header.textRecords + 1);
    for (let i: number = 1; i < end; i++) {
      let section: Uint8Array = records[i];
      const trail: number = MobiReader.sizeofTrailingEntries(section, header.extraFlags);
      if (trail > 0 && trail < section.length) {
        section = section.subarray(0, section.length - trail);
      }
      if (header.compression === 2) {
        textParts.push(PrcDecoder.palmDocDecompress(section));
      } else {
        textParts.push(section);
      }
    }
    let raw: Uint8Array = PrcDecoder.concat(textParts);
    raw = MobiReader.stripControlBytes(raw);

    // 2) 解码为字符串
    const codec: string = header.codepage === 65001 ? 'utf-8' : 'cp1252';
    let text: string = header.codepage === 65001
      ? PrcDecoder.decodeUtf8(raw)
      : PrcDecoder.decodeCp1252(raw);

    // 3) 解析 EXTH 元数据（标题、作者、语言）
    const meta: BookMeta = emptyMeta();
    meta.title = header.title;
    if (header.exthFlag !== 0 && header.exthOffset > 0 && header.exthOffset < r0.length) {
      MobiReader.parseExth(r0.subarray(header.exthOffset), meta);
    }

    // 4) MOBI 正文通常是 XHTML：做轻量清洗后直接作为 HTML 使用
    const html: string = MobiReader.toHtml(text);
    const toc: Array<TocItem> = [];

    const result: MobiResult = {
      html: html,
      meta: meta,
      toc: toc,
      images: new Array<PrcImage>(),
      formatName: 'MobiPocket',
      mobiVersion: header.mobiVersion,
      codec: codec
    };
    return result;
  }

  /** 解析记录 0 中的 PalmDOC + MOBI 头。 */
  private static parseHeader(r0: Uint8Array): MobiHeader {
    const h: MobiHeader = new MobiHeader();
    h.compression = PrcDecoder.u16(r0, 0);
    h.textRecords = PrcDecoder.u16(r0, 8);

    // Ancient PRC（Baen 等）只有 16 字节 PalmDOC 头
    if (r0.length <= 16) {
      h.mobiVersion = 1;
      return h;
    }

    h.headerLength = PrcDecoder.u32(r0, 20);
    // MOBI 头标识在 16..20，应为 'MOBI'
    const mobiMagic: string = PrcDecoder.sliceText(r0, 16, 20);
    if (mobiMagic !== 'MOBI') {
      // 仍可能是变体：按 PalmDOC 处理，其余字段保持默认
      h.mobiVersion = 1;
      return h;
    }

    h.codepage = PrcDecoder.u32(r0, 28);
    h.mobiVersion = PrcDecoder.u32(r0, 0x68);
    h.firstImageIndex = PrcDecoder.u32(r0, 0x6C);

    // 标题：偏移 0x54，长度 0x58（相对记录 0 起点）
    const titleOff: number = PrcDecoder.u32(r0, 0x54);
    const titleLen: number = PrcDecoder.u32(r0, 0x58);
    if (titleOff > 0 && titleLen > 0 && titleOff + titleLen <= r0.length) {
      const titleBytes: Uint8Array = r0.subarray(titleOff, titleOff + titleLen);
      h.title = h.codepage === 65001
        ? PrcDecoder.decodeUtf8(titleBytes)
        : PrcDecoder.decodeCp1252(titleBytes);
    }

    // extra data flags 与 EXTH 标志仅对长度足够的 MOBI 头有效
    if (h.headerLength >= 0xE4 && h.headerLength <= 500) {
      h.extraFlags = PrcDecoder.u16(r0, 0xF2);
    }
    h.exthFlag = PrcDecoder.u32(r0, 0x80);
    if ((h.exthFlag & 0x40) !== 0) {
      // EXTH 紧跟在 MOBI 头之后：MOBI 数据从记录 0 的 16 字节处开始
      h.exthOffset = 16 + h.headerLength;
    }
    return h;
  }

  /**
   * 计算每条文本记录末尾的 multibyte trailing entries 长度。
   * 对应 calibre mobi6.py 的 sizeof_trailing_entries。
   */
  private static sizeofTrailingEntries(data: Uint8Array, extraFlags: number): number {
    if (extraFlags === 0 || data.length === 0) {
      return 0;
    }
    let num: number = 0;
    const size: number = data.length;
    let flags: number = extraFlags >>> 1;
    while (flags !== 0) {
      if ((flags & 1) !== 0) {
        // sizeof_trailing_entry：从 psize-1 向前读取变长整数
        let psize: number = size - num;
        let result: number = 0;
        let bitpos: number = 0;
        let valid: boolean = true;
        while (true) {
          if (psize <= 0 || psize > data.length) {
            valid = false;
            break;
          }
          const v: number = data[psize - 1];
          result |= (v & 0x7F) << bitpos;
          bitpos += 7;
          if ((v & 0x80) === 0 || bitpos > 28) {
            break;
          }
          psize -= 1;
        }
        if (!valid) {
          return 0;
        }
        num += result;
      }
      flags = flags >>> 1;
    }
    if ((extraFlags & 1) !== 0) {
      const off: number = size - num - 1;
      if (off >= 0 && off < data.length) {
        num += (data[off] & 0x3) + 1;
      }
    }
    return num > size ? 0 : num;
  }

  /** 去掉 MOBI 正文中的控制字符（记录分隔符、文末 # 等）。 */
  private static stripControlBytes(raw: Uint8Array): Uint8Array {
    let end: number = raw.length;
    if (end > 0 && raw[end - 1] === 0x23) { // '#'
      end--;
    }
    const out: Array<number> = [];
    for (let i: number = 0; i < end; i++) {
      const b: number = raw[i];
      if (b === 0x00 || b === 0x1E || b === 0x02) {
        continue;
      }
      out.push(b);
    }
    return new Uint8Array(out);
  }

  /** 解析 EXTH 头，提取作者 / 语言等元数据。 */
  private static parseExth(exth: Uint8Array, meta: BookMeta): void {
    if (exth.length < 12) {
      return;
    }
    const magic: string = PrcDecoder.sliceText(exth, 0, 4);
    if (magic !== 'EXTH') {
      return;
    }
    const length: number = PrcDecoder.u32(exth, 4);
    const count: number = PrcDecoder.u32(exth, 8);
    let pos: number = 12;
    const limit: number = Math.min(exth.length, length);
    for (let i: number = 0; i < count && pos + 8 <= limit; i++) {
      const id: number = PrcDecoder.u32(exth, pos);
      const size: number = PrcDecoder.u32(exth, pos + 4);
      if (size < 8 || pos + size > limit) {
        break;
      }
      const content: Uint8Array = exth.subarray(pos + 8, pos + size);
      if (id === 100 && meta.author.length === 0) {
        meta.author = PrcDecoder.decodeCp1252(content).trim();
      } else if (id === 503 && content.length > 0) {
        // 长标题优先
        meta.title = PrcDecoder.decodeCp1252(content).trim();
      } else if (id === 524 && content.length > 0) {
        meta.language = PrcDecoder.decodeCp1252(content).trim();
      }
      pos += size;
    }
  }

  /** 把 MOBI 的原始（X）HTML 片段整理为可渲染 HTML。 */
  private static toHtml(text: string): string {
    const lower: string = text.toLowerCase();
    if (lower.indexOf('<html') >= 0 || lower.indexOf('<body') >= 0 || lower.indexOf('<div') >= 0) {
      return text;
    }
    // 纯文本 MOBI：按空行分段
    const normalized: string = text.replace(/\r\n/g, '\n').replace(/\r/g, '\n');
    const lines: Array<string> = normalized.split('\n');
    const parts: Array<string> = [];
    let paragraph: string = '';
    for (let i: number = 0; i < lines.length; i++) {
      const line: string = lines[i].trim();
      if (line.length === 0) {
        if (paragraph.length > 0) {
          parts.push('<p>' + PrcHtml.escapeText(paragraph) + '</p>');
          paragraph = '';
        }
      } else {
        paragraph += (paragraph.length > 0 ? ' ' : '') + line;
      }
    }
    if (paragraph.length > 0) {
      parts.push('<p>' + PrcHtml.escapeText(paragraph) + '</p>');
    }
    return parts.join('\n');
  }
}
