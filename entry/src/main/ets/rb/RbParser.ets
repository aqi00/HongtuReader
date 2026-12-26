/**
 * RB (Rocket eBook) 解析器 —— ArkTS 移植版。
 *
 * 参考 calibre 的 rb/reader.py 和 metadata/rb.py。
 *
 * RB 文件格式：
 *   文件头 (14 字节): \xb0\x0c\xb0\x0c\x02\x00NUVO\x00\x00\x00\x00
 *   offset 24: TOC 偏移 (i32 LE)
 *   offset 28: 文件大小 (i32 LE，应与实际大小一致)
 *
 * TOC 结构：
 *   在 toc_offset 处：pages (i32 LE)
 *   每个条目 48 字节：
 *     name: 32 字节 (null 填充，URL 编码)
 *     size: i32 LE
 *     offset: i32 LE
 *     flags: i32 LE
 *
 * flags 含义：
 *   0: 普通文本或图片
 *   1, 2: 元数据 (.info)，flags==2 时提取 TITLE/AUTHOR
 *   8: zlib 压缩文本（多块压缩）
 *
 * 压缩文本 (flags==8) 结构：
 *   count: i32 LE (块数)
 *   uncompressed_size: i32 LE
 *   chunk_sizes: count * i32 LE
 *   然后逐块读取并 zlib 解压，拼接为完整文本
 */
import { fileIo } from '@kit.CoreFileKit';
import { image } from '@kit.ImageKit';
import { util } from '@kit.ArkTS';
import { RbZlib } from './RbZlib';

/** 解析结果 */
export interface RbParseResult {
  success: boolean;
  html: string;
  error: string;
  title: string;
  author: string;
  pageCount: number;
  imageCount: number;
}

/** TOC 条目 */
interface RbTocItem {
  name: string;
  size: number;
  offset: number;
  flags: number;
}

/** 元数据 */
interface RbMetadata {
  title: string;
  author: string;
}

/** 从偏移读取 i32 (小端) */
function readI32(data: Uint8Array, pos: number): number {
  return (data[pos] | (data[pos + 1] << 8) | (data[pos + 2] << 16) | (data[pos + 3] << 24)) >>> 0;
}

/** URL decode（Python unquote 对应） */
function urlDecode(s: string): string {
  try {
    return decodeURIComponent(s);
  } catch (e) {
    return s;
  }
}

/** 读取 32 字节 name（null 截断 + URL decode） */
function readName(data: Uint8Array, pos: number): string {
  let end = pos;
  while (end < pos + 32 && data[end] !== 0) {
    end++;
  }
  const bytes = data.subarray(pos, end);
  const decoder = util.TextDecoder.create('utf-8');
  let name: string;
  try {
    name = decoder.decodeToString(bytes);
  } catch (e) {
    try {
      name = decoder.decode(bytes);
    } catch (e2) {
      name = '';
    }
  }
  return urlDecode(name);
}

/** cp1252 解码（RB 默认编码） */
function decodeCp1252(bytes: Uint8Array): string {
  try {
    const decoder = util.TextDecoder.create('cp1252');
    try {
      return decoder.decodeToString(bytes);
    } catch (e) {
      return decoder.decode(bytes);
    }
  } catch (e) {
    // 回退到 latin-1
    let s = '';
    for (let i = 0; i < bytes.length; i++) {
      s += String.fromCharCode(bytes[i]);
    }
    return s;
  }
}

/** UTF-8 解码 */
function decodeUtf8(bytes: Uint8Array): string {
  try {
    const decoder = util.TextDecoder.create('utf-8');
    try {
      return decoder.decodeToString(bytes);
    } catch (e) {
      return decoder.decode(bytes);
    }
  } catch (e) {
    return '';
  }
}

export class RbParser {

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

  /** 校验文件头 */
  private static verifyHeader(data: Uint8Array): boolean {
    // HEADER = \xb0\x0c\xb0\x0c\x02\x00NUVO\x00\x00\x00\x00
    const magic = [0xb0, 0x0c, 0xb0, 0x0c, 0x02, 0x00, 0x4e, 0x55, 0x56, 0x4f, 0x00, 0x00, 0x00, 0x00];
    if (data.length < 14) return false;
    for (let i = 0; i < magic.length; i++) {
      if (data[i] !== magic[i]) return false;
    }
    // 校验文件大小 (offset 28)
    if (data.length < 32) return false;
    const declaredSize = readI32(data, 28);
    if (declaredSize !== data.length) {
      console.info(`RbParser size mismatch: declared=${declaredSize}, actual=${data.length}`);
      // 不强制返回 false，部分工具生成的文件可能不严格匹配
    }
    return true;
  }

  /** 解析 TOC */
  private static parseToc(data: Uint8Array): RbTocItem[] {
    const tocOffset = readI32(data, 24);
    if (tocOffset < 0 || tocOffset >= data.length) return [];

    const pages = readI32(data, tocOffset);
    const items: RbTocItem[] = [];
    let pos = tocOffset + 4;

    // 每个 TOC 条目 44 字节：name(32) + size(4) + offset(4) + flags(4)
    const ENTRY_SIZE = 44;
    for (let i = 0; i < pages; i++) {
      if (pos + ENTRY_SIZE > data.length) break;
      const name = readName(data, pos);
      const size = readI32(data, pos + 32);
      const offset = readI32(data, pos + 36);
      const flags = readI32(data, pos + 40);
      items.push({ name, size, offset, flags });
      pos += ENTRY_SIZE;
    }
    return items;
  }

  /** 提取元数据 (flags==2 的条目) */
  private static extractMetadata(data: Uint8Array, items: RbTocItem[]): RbMetadata {
    const meta: RbMetadata = { title: 'Unknown', author: 'Unknown' };

    for (const item of items) {
      if (item.flags !== 2) continue;
      if (item.offset + item.size > data.length) continue;
      const infoBytes = data.subarray(item.offset, item.offset + item.size);
      const infoText = decodeUtf8(infoBytes);
      const lines = infoText.split(/\r?\n/);
      for (const line of lines) {
        const eqIdx = line.indexOf('=');
        if (eqIdx < 0) continue;
        const key = line.substring(0, eqIdx).trim();
        const value = line.substring(eqIdx + 1).trim();
        if (key === 'TITLE') meta.title = value;
        else if (key === 'AUTHOR') meta.author = value;
      }
      break;
    }
    return meta;
  }

  /** 提取文本条目内容 */
  private static async extractText(data: Uint8Array, item: RbTocItem): Promise<string> {
    if (item.offset + item.size > data.length) return '';

    if (item.flags === 8) {
      // 压缩文本：count, uncompressed_size, chunk_sizes[], chunks[]
      let pos = item.offset;
      const count = readI32(data, pos);
      pos += 4;
      const uncompressedSize = readI32(data, pos);
      pos += 4;

      const chunkSizes: number[] = [];
      for (let i = 0; i < count; i++) {
        chunkSizes.push(readI32(data, pos));
        pos += 4;
      }

      // 每个 chunk 解压后大小估算：uncompressedSize / count
      const perChunkExpected = count > 0 ? Math.ceil(uncompressedSize / count) : 0;
      let output = '';
      for (const cs of chunkSizes) {
        if (pos + cs > data.length) break;
        const chunk = data.subarray(pos, pos + cs);
        pos += cs;
        const decompressed = await RbZlib.inflate(chunk, perChunkExpected);
        if (decompressed) {
          output += decodeCp1252(decompressed);
        }
      }
      return output;
    } else {
      // 未压缩文本
      const textBytes = data.subarray(item.offset, item.offset + item.size);
      return decodeCp1252(textBytes);
    }
  }

  /** 提取图片到目录 */
  private static extractImage(data: Uint8Array, item: RbTocItem, imagesDir: string): string {
    if (item.flags !== 0) return '';
    if (item.offset + item.size > data.length) return '';

    const imgBytes = data.subarray(item.offset, item.offset + item.size);
    const fileName = RbParser.safeImageName(item.name);
    if (!fileName) return '';
    const imgPath = imagesDir + '/' + fileName;
    try {
      const file = fileIo.openSync(imgPath,
        fileIo.OpenMode.CREATE | fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.TRUNC);
      try {
        if (imgBytes.length > 0) {
          fileIo.writeSync(file.fd, imgBytes.buffer.slice(imgBytes.byteOffset, imgBytes.byteOffset + imgBytes.byteLength) as ArrayBuffer);
        }
      } finally {
        fileIo.closeSync(file);
      }
      return imgPath;
    } catch (e) {
      console.info('RbParser.extractImage failed', item.name, String(e));
      return '';
    }
  }

  /**
   * 主入口：RB 文件 → HTML（含图片）。
   */
  static async convertToHtml(rbPath: string, imagesDir: string): Promise<RbParseResult> {
    const result: RbParseResult = {
      success: false, html: '', error: '', title: '', author: '', pageCount: 0, imageCount: 0
    };
    try {
      const data = RbParser.readAllBytes(rbPath);
      console.info('RbParser file size =', data.length);

      if (!RbParser.verifyHeader(data)) {
        result.error = '无效的 RB 文件头（缺少 NUVO 魔数）';
        return result;
      }

      const items = RbParser.parseToc(data);
      console.info('RbParser toc items =', items.length);
      if (items.length === 0) {
        result.error = 'TOC 解析失败或为空';
        return result;
      }

      // 元数据
      const meta = RbParser.extractMetadata(data, items);
      result.title = meta.title;
      result.author = meta.author;

      // 第一遍：提取所有图片，构建 name → data URI 映射。
      // RB 中常见 1 位灰度 PNG，ArkWeb 可能按错误尺寸渲染，故先经 ImageKit 规范化为 8 位 PNG，
      // 再以 data URI 内嵌，彻底避免 WebView 的 file:// 跨目录加载限制。
      const imgMap: Map<string, string> = new Map();
      let imgCount = 0;
      for (const item of items) {
        const lowerName = item.name.toLowerCase();
        if (lowerName.endsWith('.png') || lowerName.endsWith('.jpg') ||
          lowerName.endsWith('.jpeg') || lowerName.endsWith('.gif') ||
          lowerName.endsWith('.bmp') || lowerName.endsWith('.wbmp')) {
          if (item.flags !== 0) continue;
          if (item.offset + item.size > data.length) continue;
          const imgPath = RbParser.extractImage(data, item, imagesDir);
          if (imgPath) {
            const imgBytes = data.subarray(item.offset, item.offset + item.size);
            imgMap.set(item.name, await RbParser.imageToDataUri(imgBytes));
            imgCount++;
          }
        }
      }

      // 第二遍：提取 HTML 文本
      let htmlBody = '';
      for (const item of items) {
        const lowerName = item.name.toLowerCase();

        // HTML 文本条目
        if (lowerName.endsWith('.html') || lowerName.endsWith('.htm')) {
          if (item.flags === 1 || item.flags === 2) continue;  // 跳过元数据
          const text = await RbParser.extractText(data, item);
          if (text.length > 0) {
            htmlBody += `<div class="rb-page" data-name="${item.name}">\n`;
            htmlBody += RbParser.postProcessHtml(text, imgMap);
            htmlBody += '\n</div>\n';
            result.pageCount++;
          }
        }
      }

      result.imageCount = imgCount;
      result.html = htmlBody;
      result.success = true;
      console.info('RbParser done: pages=' + result.pageCount + ', images=' + imgCount);
    } catch (e) {
      console.info('RbParser.convertToHtml failed', String(e));
      result.error = String(e);
    }
    return result;
  }

  /** 根据文件魔数判断图片 MIME 类型。 */
  private static imageMime(bytes: Uint8Array): string {
    if (bytes.length >= 8 && bytes[0] === 0x89 && bytes[1] === 0x50 &&
      bytes[2] === 0x4e && bytes[3] === 0x47) {
      return 'image/png';
    }
    if (bytes.length >= 3 && bytes[0] === 0xff && bytes[1] === 0xd8 && bytes[2] === 0xff) {
      return 'image/jpeg';
    }
    if (bytes.length >= 6 && bytes[0] === 0x47 && bytes[1] === 0x49 && bytes[2] === 0x46) {
      return 'image/gif';
    }
    if (bytes.length >= 2 && bytes[0] === 0x42 && bytes[1] === 0x4d) {
      return 'image/bmp';
    }
    return 'image/png';
  }

  /**
   * 将 RB 内嵌图片规范化为 WebView 可正确显示的 data URI。
   * 通过系统 ImageKit 解码再重新编码为标准 PNG，兼容 1 位灰度 PNG 等老旧格式。
   */
  private static async imageToDataUri(imgBytes: Uint8Array): Promise<string> {
    let outBytes: Uint8Array = imgBytes;
    let mime = RbParser.imageMime(imgBytes);
    try {
      const buf: ArrayBuffer = imgBytes.buffer.slice(
        imgBytes.byteOffset, imgBytes.byteOffset + imgBytes.byteLength);
      const source = image.createImageSource(buf);
      const packer = image.createImagePacker();
      const packed: ArrayBuffer = await packer.packing(source, {
        format: 'image/png', quality: 100
      });
      if (packed.byteLength > 0) {
        outBytes = new Uint8Array(packed);
        mime = 'image/png';
      }
    } catch (e) {
      console.info('RbParser image normalize failed, use original bytes:', String(e));
    }
    const encoded = new util.Base64Helper().encodeToStringSync(outBytes);
    return 'data:' + mime + ';base64,' + encoded;
  }

  /** 取安全的图片文件名，防止 TOC 中的路径穿越。 */
  private static safeImageName(name: string): string {
    const sep = Math.max(name.lastIndexOf('/'), name.lastIndexOf('\\'));
    const fileName = sep >= 0 ? name.substring(sep + 1) : name;
    if (!fileName || fileName === '.' || fileName === '..' || fileName.indexOf(':') >= 0) {
      return '';
    }
    return fileName;
  }

  /**
   * 后处理 RB HTML 内容：
   * 1. 修正 <TITLE> 标签（calibre 会在前面加空格）
   * 2. 移除书末以转义形式内嵌的机器可读元数据（如 &lt;rdf:RDF&gt;），避免在正文显示 <> 标签
   * 3. 将 IMG SRC 中的图片条目名重写为内嵌 data URI
   */
  private static postProcessHtml(html: string, imgMap: Map<string, string>): string {
    let s = html;

    // 修正 <TITLE> 后缺空格的问题
    s = s.replace(/<TITLE>/g, '<TITLE> ');

    // 移除「Machine-readable metadata」标题及其后紧跟的转义 XML 块
    s = s.replace(/(?:<A\b[^>]*>\s*<\/A>)?\s*<H[1-6]\b[^>]*>[^<]*machine-readable metadata[^<]*<\/H[1-6]>\s*<PRE\b[^>]*>[\s\S]*?<\/PRE>/gi, '');
    // 移除其他包含转义 XML/HTML 标签的 <PRE> 块（浏览器会原样显示 <> 文本）
    s = s.replace(/<PRE\b[^>]*>[\s\S]*?<\/PRE>/gi, (block: string) => {
      return /&lt;\s*\/?\s*[A-Za-z_:][\s\S]*?&gt;/.test(block) ? '' : block;
    });

    // 重写 IMG SRC：将相对路径（如 "cover.png"）替换为 images/ 下的相对路径
    const imgRegex = /SRC\s*=\s*["']([^"']+)["']/gi;
    s = s.replace(imgRegex, (match: string, src: string) => {
      if (src.startsWith('http://') || src.startsWith('https://') || src.startsWith('file://')) {
        return match;
      }
      const sep = Math.max(src.lastIndexOf('/'), src.lastIndexOf('\\'));
      const fileName = sep >= 0 ? src.substring(sep + 1) : src;
      const mapped = imgMap.get(fileName);
      if (mapped) {
        return 'SRC="' + mapped + '"';
      }
      return match;
    });

    return s;
  }
}
