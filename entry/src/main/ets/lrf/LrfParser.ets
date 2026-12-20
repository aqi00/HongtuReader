/**
 * LRF 解析器（ArkTS 移植版，参考 calibre 的 lrfparser.py / objects.py / meta.py / tags.py）。
 *
 * 解析流程：
 *   1. 读取文件头（版本、xor_key、对象数量、对象表偏移、元数据区等）
 *   2. 解压元数据 XML（UTF-16LE）
 *   3. 解析对象表（每项 16 字节：objId, offset, size, 0）
 *   4. 由 PageTree(0x01) 找到所有 Page(0x02)
 *   5. 每个 Page 的 obj_list(0xF50B) 指向内容对象：
 *        Text(0x0A/0x1D) → 解压流 → UTF-16LE 文本 → HTML
 *        Image(0x0C) → refstream(0xF54C) → ImageStream(0x11) → 解压 → 图片文件
 *
 * 流的解压/解扰（calibre LRFStream.read_stream）：
 *   - 若 flags & 0x200：按 xor_key 派生的 key 做 XOR 解扰
 *   - 若 flags & 0x100：跳过前 4 字节（解压后大小），zlib 解压剩余部分
 */
import { fileIo } from '@kit.CoreFileKit';
import { util } from '@kit.ArkTS';
import { LrfBytes } from './LrfByteBuffer';
import { LrfZlib } from './LrfZlib';
import {
  LRF_TAG_SIZES, LrfTagId, LrfObjType, tagTotalSize
} from './LrfTags';

/** 解析结果 */
export interface LrfParseResult {
  success: boolean;
  html: string;
  error: string;
  title: string;
  author: string;
  pageCount: number;
}

/** 单个对象条目 */
interface LrfObjectEntry {
  id: number;
  offset: number;
  size: number;
  type: number;
}

/** 文件头信息 */
interface LrfHeader {
  version: number;
  xorKey: number;
  rootObjectId: number;
  numObjects: number;
  objectIndexOffset: number;
  width: number;
  height: number;
  tocObjectId: number;
  compressedInfoSize: number;
  infoStart: number;
}

/** 提取出的图片 */
interface LrfImage {
  id: number;
  ext: string;
  bytes: Uint8Array;
}

/** 元数据 */
interface LrfMeta {
  title: string;
  author: string;
}

export class LrfParser {

  /** 读取整文件为字节 */
  private static readAllBytes(path: string): Uint8Array {
    const file = fileIo.openSync(path, fileIo.OpenMode.READ_ONLY);
    try {
      const size: number = fileIo.statSync(file.fd).size;
      const buf = new ArrayBuffer(size);
      if (size > 0) {
        fileIo.readSync(file.fd, buf);
      }
      return new Uint8Array(buf);
    } finally {
      fileIo.closeSync(file);
    }
  }

  /**
   * 主入口：LRF 文件 → HTML（含图片，图片写到 imagesDir）。
   */
  static async convertToHtml(lrfPath: string, imagesDir: string): Promise<LrfParseResult> {
    const result: LrfParseResult = {
      success: false, html: '', error: '', title: '', author: '', pageCount: 0
    };
    try {
      const data = LrfParser.readAllBytes(lrfPath);
      if (data.length < 0x58) {
        result.error = '文件过小，不是有效的 LRF';
        return result;
      }

      // 校验文件头：'LRF'.encode('utf-16le') = 4C 00 52 00 46 00 00 00
      const magic = [0x4c, 0x00, 0x52, 0x00, 0x46, 0x00];
      for (let i = 0; i < magic.length; i++) {
        if (data[i] !== magic[i]) {
          result.error = '无效的 LRF 文件头';
          return result;
        }
      }

      // 解析文件头
      const header = LrfParser.parseHeader(data);
      console.info(`LrfParser header: ver=${header.version} xor=${header.xorKey} ` +
        `objs=${header.numObjects} objIdx=${header.objectIndexOffset}`);

      // 元数据
      const meta = await LrfParser.parseMeta(data, header);
      result.title = meta.title;
      result.author = meta.author;

      // 对象表
      const objects = LrfParser.parseObjectTable(data, header);
      console.info('LrfParser objects parsed:', objects.size);

      // image id -> 提取出的图片
      const imageCache: Map<number, LrfImage> = new Map();

      // 找 PageTree → Page ids
      const pageIds: number[] = [];
      objects.forEach((entry: LrfObjectEntry) => {
        if (entry.type === LrfObjType.PAGE_TREE) {
          const ids = LrfParser.readTypeOne(data, entry.offset, entry.size, LrfTagId.PAGE_LIST);
          for (const id of ids) pageIds.push(id);
        }
      });
      // 若无 PageTree，兜底用所有 Page 类型
      if (pageIds.length === 0) {
        objects.forEach((entry: LrfObjectEntry) => {
          if (entry.type === LrfObjType.PAGE) pageIds.push(entry.id);
        });
      }
      result.pageCount = pageIds.length;
      console.info('LrfParser page ids:', pageIds.length);

      // 逐个页面组装 HTML
      let bodyHtml = '';
      for (const pageId of pageIds) {
        const page = objects.get(pageId);
        if (!page) continue;
        // 页面的内容对象列表
        const contentIds = LrfParser.readTypeOne(data, page.offset, page.size, LrfTagId.OBJ_LIST);
        let pageHtml = '';
        for (const cid of contentIds) {
          const content = objects.get(cid);
          if (!content) continue;
          if (content.type === LrfObjType.TEXT || content.type === LrfObjType.SIMPLE_TEXT) {
            const stream = await LrfParser.readObjectStream(data, content, header.xorKey);
            if (stream) {
              pageHtml += LrfParser.textStreamToHtml(stream);
            }
          } else if (content.type === LrfObjType.IMAGE) {
            const imgHtml = await LrfParser.resolveImage(data, content, objects, header.xorKey, imagesDir, imageCache);
            pageHtml += imgHtml;
          }
        }
        bodyHtml += '<div class="lrf-page">' + pageHtml + '</div>\n';
      }

      if (bodyHtml.length === 0) {
        result.error = '未能从 LRF 中提取到文本内容';
        return result;
      }

      result.html = bodyHtml;
      result.success = true;
      console.info('LrfParser HTML length =', result.html.length);
    } catch (e) {
      console.info('LrfParser.convertToHtml failed:', String(e));
      result.error = String(e);
    }
    return result;
  }

  /** 解析文件头（字段偏移见 calibre meta.py） */
  private static parseHeader(data: Uint8Array): LrfHeader {
    const version = LrfBytes.u16(data, 0x08);
    const h: LrfHeader = {
      version: version,
      xorKey: LrfBytes.u16(data, 0x0A),
      rootObjectId: LrfBytes.u32(data, 0x0C),
      numObjects: LrfBytes.u64(data, 0x10),
      objectIndexOffset: LrfBytes.u64(data, 0x18),
      width: LrfBytes.u16(data, 0x2A),
      height: LrfBytes.u16(data, 0x2C),
      tocObjectId: LrfBytes.u32(data, 0x44),
      compressedInfoSize: LrfBytes.u16(data, 0x4C),
      infoStart: version > 800 ? 0x58 : 0x53,
    };
    return h;
  }

  /** 解析元数据 XML（UTF-16LE，zlib 压缩） */
  private static async parseMeta(data: Uint8Array, header: LrfHeader): Promise<LrfMeta> {
    const meta: LrfMeta = { title: '', author: '' };
    try {
      const compSize = header.compressedInfoSize;
      if (compSize <= 4) return meta;
      const raw = data.subarray(header.infoStart, header.infoStart + compSize - 4);
      const xmlBytes = await LrfZlib.inflate(raw, 0);
      if (!xmlBytes) return meta;
      const xml = LrfBytes.utf16le(xmlBytes, 0, xmlBytes.length);
      meta.title = LrfParser.extractXmlValue(xml, 'Title');
      meta.author = LrfParser.extractXmlValue(xml, 'Author');
    } catch (e) {
      console.info('LrfParser.parseMeta failed:', String(e));
    }
    return meta;
  }

  /** 从 XML 中提取 <Tag ...>value</Tag> 的 value */
  private static extractXmlValue(xml: string, tag: string): string {
    const open = '<' + tag;
    const start = xml.indexOf(open);
    if (start < 0) return '';
    const gt = xml.indexOf('>', start);
    if (gt < 0) return '';
    const close = '</' + tag + '>';
    const end = xml.indexOf(close, gt + 1);
    if (end < 0) return '';
    let value = xml.substring(gt + 1, end).trim();
    // 去 CDATA / 实体
    value = value.replace(/&amp;/g, '&').replace(/&lt;/g, '<')
      .replace(/&gt;/g, '>').replace(/&quot;/g, '"').replace(/&apos;/g, "'");
    return value;
  }

  /** 解析对象表 */
  private static parseObjectTable(data: Uint8Array, header: LrfHeader): Map<number, LrfObjectEntry> {
    const map: Map<number, LrfObjectEntry> = new Map();
    const count = header.numObjects;
    for (let i = 0; i < count; i++) {
      const off = header.objectIndexOffset + i * 16;
      if (off + 16 > data.length) break;
      const objId = LrfBytes.u32(data, off);
      const objOff = LrfBytes.u32(data, off + 4);
      const objSize = LrfBytes.u32(data, off + 8);
      // ObjectStart tag: 00 F5, 然后 <IH: objId, objType>，objType 在 objOff+6
      let objType = -1;
      if (objOff + 8 <= data.length && data[objOff] === 0x00 && data[objOff + 1] === 0xF5) {
        objType = LrfBytes.u16(data, objOff + 6);
      }
      map.set(objId, { id: objId, offset: objOff, size: objSize, type: objType });
    }
    return map;
  }

  /**
   * 读取对象的指定 type_one tag（list of DWORD id）。
   * 在对象的原始字节中扫描 low,0xF5 且 low 属于 want 集合。
   */
  private static readTypeOne(data: Uint8Array, objOff: number, objSize: number, wantTag: number): number[] {
    const result: number[] = [];
    const end = Math.min(objOff + objSize, data.length);
    let pos = objOff;
    while (pos + 2 <= end) {
      const low = data[pos];
      if (data[pos + 1] === 0xF5 && low === wantTag) {
        if (pos + 4 <= end) {
          const count = LrfBytes.u16(data, pos + 2);
          for (let i = 0; i < count; i++) {
            const idPos = pos + 4 + i * 4;
            if (idPos + 4 <= end) {
              result.push(LrfBytes.u32(data, idPos));
            }
          }
        }
        return result;
      }
      pos += 1;
    }
    return result;
  }

  /**
   * 读取对象的 stream（解扰 + 解压）。
   * 参考 calibre LRFStream.read_stream。
   */
  private static async readObjectStream(data: Uint8Array, entry: LrfObjectEntry, xorKeyRaw: number): Promise<Uint8Array | null> {
    const end = Math.min(entry.offset + entry.size, data.length);
    let pos = entry.offset;
    let streamFlags = 0;
    let streamSize = 0;
    let streamData: Uint8Array | null = null;

    while (pos + 2 <= end) {
      const low = data[pos];
      if (data[pos + 1] !== 0xF5) {
        pos += 1;
        continue;
      }
      if (low === LrfTagId.STREAM_FLAGS) {          // 0xF554
        if (pos + 4 <= end) {
          streamFlags = LrfBytes.u16(data, pos + 2);
          pos += 4;
        } else break;
      } else if (low === LrfTagId.STREAM_SIZE) {     // 0xF504
        if (pos + 6 <= end) {
          streamSize = LrfBytes.u32(data, pos + 2);
          pos += 6;
        } else break;
      } else if (low === LrfTagId.STREAM_DATA) {     // 0xF505
        if (pos + 2 <= end) {
          const s = Math.min(streamSize, end - (pos + 2));
          streamData = data.subarray(pos + 2, pos + 2 + s);
          pos += 2 + s;
          break;
        }
      } else {
        // 用 tag 表跳过
        const step = tagTotalSize(data, pos);
        pos += step > 0 ? step : 2;
      }
    }

    if (!streamData) return null;

    let stream: Uint8Array = streamData;

    // 解扰（严格对齐 calibre objects.py LRFStream.read_stream）
    if ((streamFlags & 0x200) !== 0) {
      const l = stream.length;
      let key = xorKeyRaw & 0xff;
      if (key !== 0 && key <= 0xf0) {
        key = (l % key) + 0xf;
      } else {
        key = 0;
      }
      // 关键：ImageStream/Font/SoundStream 超过 0x400 字节时，calibre 只解扰前 0x400，
      // 其余字节保持原样。若整段解扰，图片数据在 1024 字节之后会全部损坏，
      // 表现为封面/插图渲染成大片空白。
      let descrambleLen = l;
      if (l > 0x400 && (entry.type === LrfObjType.IMAGE_STREAM ||
          entry.type === LrfObjType.FONT || entry.type === LrfObjType.SOUND_STREAM)) {
        descrambleLen = 0x400;
      }
      stream = LrfBytes.descramble(stream, descrambleLen, key);
    }

    // 解压
    if ((streamFlags & 0x100) !== 0) {
      const inflated = await LrfZlib.inflateLrfStream(stream, 0);
      if (!inflated) return null;
      stream = inflated;
    }

    return stream;
  }

  /** 文本流 → HTML（裸 UTF-16LE 文本 + 控制标签） */
  private static textStreamToHtml(stream: Uint8Array): string {
    let out = '';
    let i = 0;
    const knownTextTags = [LrfTagId.CR, LrfTagId.TEXT_STRING, 0xA1, 0xA2, 0x81, 0x82, 0xCA];
    while (i + 1 < stream.length) {
      const low = stream[i];
      if (stream[i + 1] === 0xF5 && knownTextTags.indexOf(low) >= 0) {
        if (low === LrfTagId.CR) {              // 换行
          out += '<br/>';
          i += 2;
        } else if (low === LrfTagId.TEXT_STRING) { // textstring
          const len = LrfBytes.u16(stream, i + 2);
          out += LrfBytes.utf16le(stream, i + 4, len);
          i += 4 + len;
        } else if (low === 0xA1) {              // pstart
          out += '<p>';
          i += 2;
        } else if (low === 0xA2) {              // pend
          out += '</p>';
          i += 2;
        } else {
          i += 2;
        }
      } else {
        // 裸 UTF-16LE 字符
        const code = stream[i] | (stream[i + 1] << 8);
        const ch = String.fromCharCode(code);
        // 过滤 ruby 注音等私用区控制字符（U+E000-U+F8FF）与 NUL
        if (code >= 0xE000 && code <= 0xF8FF) {
          // 跳过
        } else {
          out += ch;
        }
        i += 2;
      }
    }
    return out;
  }

  /** 解析 Image 对象 → 图片文件 → <img> HTML */
  private static async resolveImage(
    data: Uint8Array,
    imageEntry: LrfObjectEntry,
    objects: Map<number, LrfObjectEntry>,
    xorKey: number,
    imagesDir: string,
    cache: Map<number, LrfImage>
  ): Promise<string> {
    // 找 Image 对象的 refstream (0xF54C)
    const end = Math.min(imageEntry.offset + imageEntry.size, data.length);
    let pos = imageEntry.offset;
    let refStreamId = -1;
    while (pos + 6 <= end) {
      if (data[pos] === LrfTagId.REF_OBJ_ID && data[pos + 1] === 0xF5) {
        refStreamId = LrfBytes.u32(data, pos + 2);
        break;
      }
      pos += 1;
    }
    if (refStreamId < 0) return '';

    // 已缓存则直接用
    let img = cache.get(refStreamId);
    if (!img) {
      const streamObj = objects.get(refStreamId);
      if (!streamObj || streamObj.type !== LrfObjType.IMAGE_STREAM) return '';
      const bytes = await LrfParser.readObjectStream(data, streamObj, xorKey);
      if (!bytes || bytes.length === 0) return '';
      // 从 stream flags 推断图片类型：0x11=JPEG 0x12=PNG 0x13=BMP 0x14=GIF
      const ext = LrfParser.detectImageExt(bytes);
      img = { id: refStreamId, ext: ext, bytes: bytes };
      cache.set(refStreamId, img);

      // 写图片文件到沙箱
      try {
        const imgPath = imagesDir + '/lrf_' + refStreamId + '.' + ext;
        const file = fileIo.openSync(imgPath,
          fileIo.OpenMode.CREATE | fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.TRUNC);
        try {
          fileIo.writeSync(file.fd, img.bytes.buffer.slice(img.bytes.byteOffset, img.bytes.byteOffset + img.bytes.byteLength));
        } finally {
          fileIo.closeSync(file);
        }
      } catch (e) {
        console.info('LrfParser write image failed:', String(e));
      }
    }

    // 用 data URI 内嵌图片：ArkWeb 从 file:// 页面跨目录加载 file:// 图片常被拦截，
    // 内嵌可彻底避免路径/权限问题（封面页通常只有图片，失败即整页空白）。
    const raw = img.bytes;
    const compact = new Uint8Array(raw.byteLength);
    compact.set(raw);
    const b64 = new util.Base64Helper().encodeToStringSync(compact);
    const mime = img.ext === 'jpg' ? 'image/jpeg' : 'image/' + img.ext;
    return '<img src="data:' + mime + ';base64,' + b64 +
      '" style="max-width:100%;height:auto;margin:8px 0"/>';
  }

  /** 根据魔数检测图片扩展名 */
  private static detectImageExt(bytes: Uint8Array): string {
    if (bytes.length >= 8 && bytes[0] === 0x89 && bytes[1] === 0x50 && bytes[2] === 0x4e && bytes[3] === 0x47) {
      return 'png';
    }
    if (bytes.length >= 3 && bytes[0] === 0xff && bytes[1] === 0xd8 && bytes[2] === 0xff) {
      return 'jpg';
    }
    if (bytes.length >= 3 && bytes[0] === 0x47 && bytes[1] === 0x49 && bytes[2] === 0x46) {
      return 'gif';
    }
    if (bytes.length >= 2 && bytes[0] === 0x42 && bytes[1] === 0x4d) {
      return 'bmp';
    }
    return 'png';
  }
}
