/**
 * SNB（盛大 Bambook）容器解析器 —— 纯 ArkTS 实现。
 *
 * SNB 容器结构（参考 calibre snbfile.py）：
 *   1) 44 字节大端文件头：
 *      magic(8B "SNBP000B") rev80(i32=0x00008000) revA3(i32=0x00A3A3A3)
 *      revZ1(i32=0) fileCount(i32) vfatSize(i32) vfatCompressed(i32)
 *      binStreamSize(i32) plainStreamSizeUncompressed(i32) revZ2(i32=0)
 *   2) VFAT（zlib 压缩）：fileCount 个 12 字节记录 + 以 \0 分隔的文件名表
 *      每条记录：attr(i32) fileNameOffset(i32) fileSize(i32)
 *      attr & 0x41000000 = 0x41000000 → plain（bz2 压缩）
 *      attr & 0x01000000 = 0x01000000 → binary（原样存储）
 *   3) Binary Stream（原样，紧跟 VFAT 压缩数据后）
 *   4) Plain Stream（bz2 分块压缩，每块 0x8000 字节）
 *   5) Tail（zlib 压缩）：
 *      binBlock 个块偏移(i32) + plainBlock 个块偏移(i32)
 *      + fileCount 个(blockIndex, contentOffset)记录(各 i32)
 *   6) 16 字节尾部指针：tailSize(i32) tailOffset(i32) magic(8B "SNBP000B")
 *
 * 内部文件：
 *   snbf/book.snbf  —— 元数据（书名/作者/语言/出版社/封面）
 *   snbf/toc.snbf   —— 目录（章节列表，每章带 src 属性指向 snbc/xxx.snbc）
 *   snbc/<chap>.snbc—— 章节内容（<snbc><head><title>...</title></head><body><text>...</text>...</body></snbc>）
 */

import { Bz2 } from './Bz2';
import { zlib } from '@kit.BasicServicesKit';
import { util } from '@kit.ArkTS';
import { fileIo } from '@kit.CoreFileKit';

/** SNB 内部单条文件流。 */
interface SnbFileEntry {
  attr: number;
  fileName: string;
  fileSize: number;
  fileBody: Uint8Array;
}

/** 书籍元数据。 */
interface BookMeta {
  title: string;
  author: string;
  language: string;
  publisher: string;
}

/** 目录项。 */
interface ChapterInfo {
  src: string;
  title: string;
}

/** 解析结果。 */
export interface SnbParseResult {
  html: string;
  title: string;
  author: string;
  language: string;
  publisher: string;
  chapterCount: number;
  success: boolean;
  error?: string;
}

/**
 * SNB 容器解析器。
 */
export class SnbParser {

  private static readonly MAGIC = 'SNBP000B';
  private static readonly REV80 = 0x00008000;
  private static readonly REVZ1 = 0x00000000;
  private static readonly REVZ2 = 0x00000000;
  private static readonly BLOCK_SIZE = 0x8000; // 32768

  /** 将 SNB 文件解析为 HTML。 */
  static async parseToHtml(snbPath: string): Promise<SnbParseResult> {
    try {
      const fileData = SnbParser.readAllBytes(snbPath);
      const entries = await SnbParser.parseContainer(fileData);

      // 读取元数据
      const bookXml = SnbParser.getEntryText(entries, 'snbf/book.snbf');
      const meta = SnbParser.parseBookMeta(bookXml);

      // 读取目录
      const tocXml = SnbParser.getEntryText(entries, 'snbf/toc.snbf');
      const chapters = SnbParser.parseToc(tocXml);

      // 逐章解析并拼接 HTML
      let html = '';
      html += '<div class="snb-meta">';
      html += '<h1 class="snb-title">' + SnbParser.escapeHtml(meta.title) + '</h1>';
      if (meta.author) {
        html += '<p class="snb-author">作者：' + SnbParser.escapeHtml(meta.author) + '</p>';
      }
      if (meta.publisher) {
        html += '<p class="snb-publisher">出版社：' + SnbParser.escapeHtml(meta.publisher) + '</p>';
      }
      html += '</div>\n';

      let chapterCount = 0;
      for (const chap of chapters) {
        const chapXml = SnbParser.getEntryText(entries, 'snbc/' + chap.src);
        if (chapXml === '') continue;
        chapterCount++;
        html += SnbParser.parseChapter(chapXml);
      }

      return {
        html,
        title: meta.title,
        author: meta.author,
        language: meta.language,
        publisher: meta.publisher,
        chapterCount,
        success: true,
      };
    } catch (e) {
      console.info('SnbParser.parseToHtml failed', String(e));
      return {
        html: '',
        title: '',
        author: '',
        language: '',
        publisher: '',
        chapterCount: 0,
        success: false,
        error: String(e),
      };
    }
  }

  // ============================================================
  // 容器解析
  // ============================================================

  private static readAllBytes(path: string): Uint8Array {
    let file: fileIo.File;
    try {
      file = fileIo.openSync(path, fileIo.OpenMode.READ_ONLY);
    } catch (e) {
      throw new Error('无法打开文件 ' + path + ': ' + String(e));
    }
    try {
      const size: number = fileIo.statSync(file.fd).size;
      const buf = new ArrayBuffer(size);
      fileIo.readSync(file.fd, buf);
      return new Uint8Array(buf);
    } finally {
      fileIo.closeSync(file);
    }
  }

  /** 解析 SNB 容器，返回所有内部文件条目。 */
  private static async parseContainer(data: Uint8Array): Promise<SnbFileEntry[]> {
    // 1) 文件头
    if (data.length < 44) throw new Error('SNB file too small');
    const magicBytes = data.subarray(0, 8);
    const magic = SnbParser.bytesToAscii(magicBytes);
    if (magic !== SnbParser.MAGIC) {
      throw new Error('Invalid SNB magic: ' + magic);
    }
    const rev80 = SnbParser.readInt32BE(data, 8);
    const fileCount = SnbParser.readInt32BE(data, 20);
    const vfatSize = SnbParser.readInt32BE(data, 24);
    const vfatCompressed = SnbParser.readInt32BE(data, 28);
    const binStreamSize = SnbParser.readInt32BE(data, 32);
    const plainStreamSizeUncompressed = SnbParser.readInt32BE(data, 36);

    // 2) VFAT
    const vfatOffset = 44;
    const vfatCompData = data.subarray(vfatOffset, vfatOffset + vfatCompressed);
    const vfat = await SnbParser.zlibDecompress(vfatCompData, vfatSize);

    // 解析文件表
    const entries: SnbFileEntry[] = [];
    const nameTableStart = fileCount * 12;
    const nameTableBytes = vfat.subarray(nameTableStart);
    const names = SnbParser.splitNullTerminated(nameTableBytes);

    for (let i = 0; i < fileCount; i++) {
      const recOff = i * 12;
      const attr = SnbParser.readInt32BE(vfat, recOff);
      const fileNameOffset = SnbParser.readInt32BE(vfat, recOff + 4);
      const fileSize = SnbParser.readInt32BE(vfat, recOff + 8);
      // fileNameOffset 是名字在 nameTable 中的偏移，但 names 数组已按顺序切好
      const fileName = names[i] ?? '';
      entries.push({ attr, fileName, fileSize, fileBody: new Uint8Array(0) });
    }

    // 3) 尾部指针（文件末尾 16 字节）
    const tailPtrOff = data.length - 16;
    const tailSize = SnbParser.readInt32BE(data, tailPtrOff);
    const tailOffset = SnbParser.readInt32BE(data, tailPtrOff + 4);
    const tailMagic = SnbParser.bytesToAscii(data.subarray(tailPtrOff + 8, tailPtrOff + 16));
    if (tailMagic !== SnbParser.MAGIC) {
      throw new Error('Invalid SNB tail magic: ' + tailMagic);
    }

    // 4) 解压 Tail
    // tail 未压缩大小 = (binBlock + plainBlock) * 4 + fileCount * 8
    const binBlock0 = Math.floor((binStreamSize + SnbParser.BLOCK_SIZE - 1) / SnbParser.BLOCK_SIZE);
    const plainBlock0 = Math.floor(
      (plainStreamSizeUncompressed + SnbParser.BLOCK_SIZE - 1) / SnbParser.BLOCK_SIZE);
    const tailExpectedSize = (binBlock0 + plainBlock0) * 4 + fileCount * 8;
    const tailCompData = data.subarray(tailOffset, tailOffset + tailSize);
    const tail = await SnbParser.zlibDecompress(tailCompData, tailExpectedSize);

    const binBlock = Math.floor((binStreamSize + SnbParser.BLOCK_SIZE - 1) / SnbParser.BLOCK_SIZE);
    const plainBlock = Math.floor(
      (plainStreamSizeUncompressed + SnbParser.BLOCK_SIZE - 1) / SnbParser.BLOCK_SIZE);

    // 5) 块偏移表
    const blockOffsets: number[] = [];
    for (let i = 0; i < binBlock + plainBlock; i++) {
      blockOffsets.push(SnbParser.readInt32BE(tail, i * 4));
    }
    // 文件记录：blockIndex, contentOffset
    const recOff = (binBlock + plainBlock) * 4;
    const fileBlockIndex: number[] = [];
    const fileContentOffset: number[] = [];
    for (let i = 0; i < fileCount; i++) {
      fileBlockIndex.push(SnbParser.readInt32BE(tail, recOff + i * 8));
      fileContentOffset.push(SnbParser.readInt32BE(tail, recOff + i * 8 + 4));
    }

    // 6) 解压 binary stream（原样）
    const binStreamOffset = vfatOffset + vfatCompressed;
    // binary 文件内容按 fileContentOffset 定位在 binary stream 中

    // 7) 解压 plain stream（bz2 分块）
    let plainStream: Uint8Array = new Uint8Array(0);
    if (plainBlock > 0) {
      let plainBytes: number[] = [];
      for (let i = 0; i < plainBlock; i++) {
        const blockIdx = binBlock + i;
        const blockStart = blockOffsets[blockIdx];
        let blockEnd: number;
        if (i < plainBlock - 1) {
          blockEnd = blockOffsets[blockIdx + 1];
        } else {
          blockEnd = tailOffset;
        }
        const blockData = data.subarray(blockStart, blockEnd);
        // calibre 规则：压缩后 < 32768 字节则为 bz2，否则原样
        let dec: Uint8Array;
        if (blockData.length < SnbParser.BLOCK_SIZE) {
          dec = Bz2.decompress(blockData);
        } else {
          dec = blockData;
        }
        for (let k = 0; k < dec.length; k++) plainBytes.push(dec[k]);
      }
      plainStream = new Uint8Array(plainBytes);
    }

    // 8) 为每个文件填充 fileBody
    let binPos = 0;
    let plainPos = 0;
    for (let i = 0; i < fileCount; i++) {
      const entry = entries[i];
      const size = entry.fileSize;
      if ((entry.attr & 0x41000000) === 0x41000000) {
        // plain（bz2 解压后的流）
        entry.fileBody = plainStream.subarray(plainPos, plainPos + size);
        plainPos += size;
      } else if ((entry.attr & 0x01000000) === 0x01000000) {
        // binary
        entry.fileBody = data.subarray(binStreamOffset + binPos, binStreamOffset + binPos + size);
        binPos += size;
      } else {
        throw new Error('Unknown SNB file attr: 0x' + entry.attr.toString(16) +
          ' for ' + entry.fileName);
      }
    }

    return entries;
  }

  private static getEntryText(entries: SnbFileEntry[], name: string): string {
    for (const e of entries) {
      if (e.fileName === name) {
        const decoder = util.TextDecoder.create('utf-8');
        try {
          return decoder.decodeToString(e.fileBody);
        } catch (_e) {
          return decoder.decode(e.fileBody);
        }
      }
    }
    return '';
  }

  // ============================================================
  // 内部 XML 解析（正则方式，类似 DocxApp）
  // ============================================================

  private static parseBookMeta(xml: string): BookMeta {
    const title = SnbParser.tagText(xml, 'name') || 'Unknown';
    const author = SnbParser.tagText(xml, 'author') || 'Unknown';
    const language = SnbParser.tagText(xml, 'language') || '';
    const publisher = SnbParser.tagText(xml, 'publisher') || '';
    return { title: title, author: author, language: language, publisher: publisher };
  }

  private static parseToc(xml: string): ChapterInfo[] {
    const chapters: ChapterInfo[] = [];
    const regex = /<chapter\b[^>]*\bsrc="([^"]+)"[^>]*>([\s\S]*?)<\/chapter>/g;
    let m: RegExpExecArray | null;
    while ((m = regex.exec(xml)) !== null) {
      chapters.push({ src: m[1], title: SnbParser.stripTags(m[2]) });
    }
    return chapters;
  }

  private static parseChapter(xml: string): string {
    // 标题
    const title = SnbParser.tagText(xml, 'title') || '';
    let html = '<div class="snb-chapter">';
    if (title) {
      html += '<h2 class="snb-chapter-title">' + SnbParser.escapeHtml(title) + '</h2>\n';
    }
    // 提取 body 内的所有 <text> 和 <img>
    const bodyMatch = xml.match(/<body>([\s\S]*?)<\/body>/);
    const bodyContent = bodyMatch ? bodyMatch[1] : xml;

    // <text><![CDATA[...]]></text> 或 <text>...</text>
    const textRegex = /<text\b[^>]*>([\s\S]*?)<\/text>/g;
    let m: RegExpExecArray | null;
    while ((m = textRegex.exec(bodyContent)) !== null) {
      let content = m[1];
      // 去掉 CDATA 包裹
      const cdataMatch = content.match(/^<!\[CDATA\[([\s\S]*)\]\]>$/);
      if (cdataMatch) content = cdataMatch[1];
      content = content.trim();
      if (content) {
        html += '<p>' + SnbParser.escapeHtml(content) + '</p>\n';
      }
    }
    // <img>xxx.jpg</img>
    const imgRegex = /<img\b[^>]*>([\s\S]*?)<\/img>/g;
    while ((m = imgRegex.exec(bodyContent)) !== null) {
      const imgName = m[1].trim();
      html += '<p><img src="' + SnbParser.escapeHtml(imgName) + '" style="max-width:100%"/></p>\n';
    }
    html += '</div>\n';
    return html;
  }

  // ============================================================
  // 工具方法
  // ============================================================

  private static tagText(xml: string, tag: string): string {
    const regex = new RegExp('<' + tag + '\\b[^>]*>([\\s\\S]*?)<\\/' + tag + '>');
    const m = xml.match(regex);
    if (!m) return '';
    return SnbParser.stripTags(m[1]).trim();
  }

  private static stripTags(s: string): string {
    return s.replace(/<[^>]+>/g, '');
  }

  private static escapeHtml(s: string): string {
    return s
      .replace(/&/g, '&amp;')
      .replace(/</g, '&lt;')
      .replace(/>/g, '&gt;')
      .replace(/"/g, '&quot;')
      .replace(/'/g, '&#39;');
  }

  private static splitNullTerminated(data: Uint8Array): string[] {
    const result: string[] = [];
    let start = 0;
    const decoder = util.TextDecoder.create('utf-8');
    for (let i = 0; i <= data.length; i++) {
      if (i === data.length || data[i] === 0) {
        if (i > start) {
          const part = data.subarray(start, i);
          try {
            result.push(decoder.decodeToString(part));
          } catch (_e) {
            result.push(decoder.decode(part));
          }
        }
        start = i + 1;
      }
    }
    return result;
  }

  private static bytesToAscii(data: Uint8Array): string {
    let s = '';
    for (let i = 0; i < data.length; i++) {
      s += String.fromCharCode(data[i]);
    }
    return s;
  }

  private static readInt32BE(buf: Uint8Array, offset: number): number {
    return ((buf[offset] << 24) |
      (buf[offset + 1] << 16) |
      (buf[offset + 2] << 8) |
      buf[offset + 3]) >>> 0;
  }

  /** zlib 解压（带 zlib 头，windowBits=15）。 */
  private static async zlibDecompress(
    compressed: Uint8Array, expectedSize: number): Promise<Uint8Array> {
    const sourceBuf: ArrayBuffer = compressed.buffer.slice(
      compressed.byteOffset, compressed.byteOffset + compressed.byteLength);
    const destSize = expectedSize > 0 ? expectedSize : compressed.length * 20 + 4096;
    const destBuf = new ArrayBuffer(destSize);

    const zip = zlib.createZipSync();
    const strm: zlib.ZStream = {
      nextIn: sourceBuf,
      availableIn: compressed.byteLength,
      totalIn: 0,
      nextOut: destBuf,
      availableOut: destSize,
      totalOut: 0,
      dataType: 0,
      adler: 0,
    };
    // windowBits=15: zlib 格式（SNB VFAT/Tail 用 zlib.compress 生成）
    const initResult = await zip.inflateInit2(strm, 15);
    if (initResult !== zlib.ReturnStatus.OK) {
      throw new Error('zlib inflateInit2 failed: ' + initResult);
    }
    const inflateResult = await zip.inflate(strm, zlib.CompressFlushMode.FINISH);
    await zip.inflateEnd(strm);
    if (inflateResult !== zlib.ReturnStatus.STREAM_END &&
      inflateResult !== zlib.ReturnStatus.OK) {
      throw new Error('zlib inflate failed: ' + inflateResult);
    }
    // ArkTS 不回写 totalOut，优先用 expectedSize
    let outLen = expectedSize > 0 ? expectedSize : 0;
    if (outLen === 0) {
      outLen = strm.totalOut ?? 0;
    }
    if (outLen === 0) {
      // 兜底扫描非零尾
      const u8 = new Uint8Array(destBuf);
      for (let i = destBuf.byteLength - 1; i >= 0; i--) {
        if (u8[i] !== 0) {
          outLen = i + 1;
          break;
        }
      }
    }
    return new Uint8Array(destBuf).subarray(0, outLen);
  }
}
