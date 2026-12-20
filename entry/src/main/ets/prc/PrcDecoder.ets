/**
 * 底层字节解码工具。
 *
 * 全部对应 calibre 的实现：
 *  - 大端 16/32 位读取：calibre/ebooks/pdb/header.py 的 struct.unpack('>H'/'>L')
 *  - PalmDOC LZ77 解压：calibre/ebooks/compression/palmdoc.c 的 cpalmdoc_decompress
 *  - Windows-1252 解码：PalmDOC 规范指定编码
 *  - zlib 解压：eReader / zTXT 使用
 */
import { zlib } from '@kit.BasicServicesKit';
import { util } from '@kit.ArkTS';

export class PrcDecoder {

  /** 读取 big-endian uint16，越界返回 0。 */
  static u16(data: Uint8Array, pos: number): number {
    if (pos < 0 || pos + 1 >= data.length) {
      return 0;
    }
    return (data[pos] << 8) | data[pos + 1];
  }

  /** 读取 big-endian uint32（无符号），越界返回 0。 */
  static u32(data: Uint8Array, pos: number): number {
    if (pos < 0 || pos + 3 >= data.length) {
      return 0;
    }
    return ((data[pos] << 24) | (data[pos + 1] << 16) |
      (data[pos + 2] << 8) | data[pos + 3]) >>> 0;
  }

  /** Windows-1252 中 0x80..0x9F 对应的 Unicode 码点。 */
  private static readonly CP1252_HIGH: Array<number> = [
    0x20AC, 0x0081, 0x201A, 0x0192, 0x201E, 0x2026, 0x2020, 0x2021,
    0x02C6, 0x2030, 0x0160, 0x2039, 0x0152, 0x008D, 0x017D, 0x008F,
    0x0090, 0x2018, 0x2019, 0x201C, 0x201D, 0x2022, 0x2013, 0x2014,
    0x02DC, 0x2122, 0x0161, 0x203A, 0x0153, 0x009D, 0x017E, 0x0178
  ];

  /** 把字节流按 cp1252 解码为字符串（分块拼接避免长字符串链）。 */
  static decodeCp1252(data: Uint8Array): string {
    let out: string = '';
    let chunk: string = '';
    for (let i: number = 0; i < data.length; i++) {
      const b: number = data[i];
      let cp: number = b;
      if (b >= 0x80 && b <= 0x9F) {
        cp = PrcDecoder.CP1252_HIGH[b - 0x80];
      }
      chunk += String.fromCharCode(cp);
      if (chunk.length >= 4096) {
        out += chunk;
        chunk = '';
      }
    }
    return out + chunk;
  }

  /** 把字节流按 UTF-8 解码（MOBI codepage 65001 使用）。 */
  static decodeUtf8(data: Uint8Array): string {
    if (data.length === 0) {
      return '';
    }
    try {
      const decoder: util.TextDecoder = util.TextDecoder.create('utf-8', { ignoreBOM: true });
      const buffer: ArrayBuffer = data.buffer.slice(
        data.byteOffset, data.byteOffset + data.byteLength) as ArrayBuffer;
      return decoder.decode(new Uint8Array(buffer));
    } catch (e) {
      console.info('PrcDecoder.decodeUtf8 failed', String(e));
      return '';
    }
  }

  /** 拼接多个字节数组。 */
  static concat(parts: Array<Uint8Array>): Uint8Array {
    let total: number = 0;
    for (let i: number = 0; i < parts.length; i++) {
      total += parts[i].length;
    }
    const out: Uint8Array = new Uint8Array(total);
    let pos: number = 0;
    for (let i: number = 0; i < parts.length; i++) {
      out.set(parts[i], pos);
      pos += parts[i].length;
    }
    return out;
  }

  /**
   * PalmDOC LZ77 解压。算法与 calibre/ebooks/compression/palmdoc.c 的
   * cpalmdoc_decompress 完全一致：
   *   0x00 / 0x09-0x7F -> 原样
   *   0x01-0x08         -> 后面 n 字节原样复制
   *   0x80-0xBF         -> 与后一字节组成 16 位 LZ77 (距离, 长度) 指针
   *   0xC0-0xFF         -> 空格 + (byte ^ 0x80)
   */
  static palmDocDecompress(input: Uint8Array): Uint8Array {
    const out: Array<number> = [];
    let i: number = 0;
    while (i < input.length) {
      let c: number = input[i++];
      if (c >= 1 && c <= 8) {
        let n: number = c;
        while (n-- > 0 && i < input.length) {
          out.push(input[i++]);
        }
      } else if (c <= 0x7F) {
        out.push(c);
      } else if (c >= 0xC0) {
        out.push(0x20);
        out.push(c ^ 0x80);
      } else if (i < input.length) {
        c = (c << 8) | input[i++];
        const distance: number = (c & 0x3FFF) >> 3;
        if (distance > 0 && distance <= out.length) {
          const count: number = (c & 0x07) + 3;
          for (let n: number = 0; n < count; n++) {
            out.push(out[out.length - distance]);
          }
        }
      }
    }
    return new Uint8Array(out);
  }

  /** 202 字节头版本在解压前需要对每个字节异或 0xA5。 */
  static xorBytes(input: Uint8Array, key: number): Uint8Array {
    const out: Uint8Array = new Uint8Array(input.length);
    for (let i: number = 0; i < input.length; i++) {
      out[i] = input[i] ^ key;
    }
    return out;
  }

  /**
   * zlib 解压。无法从 zlib 流直接得知原始长度，从压缩长度的若干倍开始尝试，
   * 输出缓冲不足时自动倍增重试。
   */
  static async inflate(input: Uint8Array): Promise<Uint8Array> {
    if (input.length === 0) {
      return new Uint8Array(0);
    }
    const source: ArrayBuffer = input.buffer.slice(
      input.byteOffset, input.byteOffset + input.byteLength) as ArrayBuffer;
    const zip = zlib.createZipSync();
    let capacity: number = Math.max(8192, input.length * 4);
    for (let attempt: number = 0; attempt < 10; attempt++) {
      const dest: ArrayBuffer = new ArrayBuffer(capacity);
      try {
        const info = await zip.uncompress2(dest, source, input.length);
        const used: number = info.destLength;
        if (used > 0 && used < capacity) {
          return new Uint8Array(dest, 0, used);
        }
        if (used >= capacity) {
          capacity *= 2;
          continue;
        }
      } catch (e) {
        console.info('PrcDecoder.inflate retry', capacity, String(e));
      }
      capacity *= 2;
    }
    throw new Error('zlib 解压失败：数据损坏或不受支持');
  }

  /** 从字节数组的指定区间取出子串并按 cp1252 解码。 */
  static sliceText(data: Uint8Array, start: number, end: number): string {
    const from: number = Math.max(0, Math.min(start, data.length));
    const to: number = Math.max(from, Math.min(end, data.length));
    return PrcDecoder.decodeCp1252(data.subarray(from, to));
  }
}
