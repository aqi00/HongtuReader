/**
 * TCR 解码核心 —— calibre/ebooks/compression/tcr.py 的 ArkTS 移植。
 *
 * TCR 文件结构（全部为字节，无大端/小端整数）：
 *   0..8    固定头 "!!8-Bit!!"（9 字节）
 *   9..     256 个码表项：每项 1 字节长度 + 该长度的字节串
 *   之后     编码文本：每个字节 b 表示码表第 b 项，依次替换拼接
 *
 * calibre 的 decompress() 逐字节读取，本实现等价但用数组索引避免频繁 IO。
 */
import { util } from '@kit.ArkTS';

/** 解压结果：原始文本字节 + 使用的编码。 */
export interface TcrDecoded {
  bytes: Uint8Array;
  encoding: string;
  text: string;
}

export class TcrDecoder {

  static readonly MAGIC: string = '!!8-Bit!!';

  /** Windows-1252 中 0x80..0x9F 对应的 Unicode 码点。 */
  private static readonly CP1252_HIGH: Array<number> = [
    0x20AC, 0x0081, 0x201A, 0x0192, 0x201E, 0x2026, 0x2020, 0x2021,
    0x02C6, 0x2030, 0x0160, 0x2039, 0x0152, 0x008D, 0x017D, 0x008F,
    0x0090, 0x2018, 0x2019, 0x201C, 0x201D, 0x2022, 0x2013, 0x2014,
    0x02DC, 0x2122, 0x0161, 0x203A, 0x0153, 0x009D, 0x017E, 0x0178
  ];

  /**
   * 解压 TCR 字节流。
   * 对应 calibre/ebooks/compression/tcr.py 的 decompress(stream)。
   */
  static decompress(data: Uint8Array): Uint8Array {
    // 1) 校验 9 字节头
    if (data.length < 9) {
      throw new Error('文件过小，不是合法的 TCR 文件');
    }
    for (let i: number = 0; i < 9; i++) {
      if (data[i] !== TcrDecoder.MAGIC.charCodeAt(i)) {
        throw new Error('无效的 TCR 文件头（应为 !!8-Bit!!）');
      }
    }

    // 2) 读取 256 个码表项
    let pos: number = 9;
    const entries: Array<Uint8Array> = new Array<Uint8Array>(256);
    for (let i: number = 0; i < 256; i++) {
      if (pos >= data.length) {
        throw new Error('TCR 码表不完整');
      }
      const len: number = data[pos++];
      if (pos + len > data.length) {
        throw new Error(`TCR 码表第 ${i} 项越界`);
      }
      entries[i] = data.subarray(pos, pos + len);
      pos += len;
    }

    // 3) 逐字节替换拼接（先估算总长度预分配，提升性能）
    let total: number = 0;
    for (let i: number = pos; i < data.length; i++) {
      total += entries[data[i]].length;
    }
    const out: Uint8Array = new Uint8Array(total);
    let outPos: number = 0;
    for (let i: number = pos; i < data.length; i++) {
      const entry: Uint8Array = entries[data[i]];
      out.set(entry, outPos);
      outPos += entry.length;
    }
    return out;
  }

  /**
   * 把解压后的字节解码为文本。
   * calibre 通过 chardet 自动探测编码；此处采用稳健策略：
   *   - 有 UTF-8 BOM 或字节序列是合法 UTF-8 且含多字节字符 -> UTF-8
   *   - 否则按 Windows-1252（TCR 8-bit 文本最常见编码）解码
   */
  static decode(bytes: Uint8Array): TcrDecoded {
    const encoding: string = TcrDecoder.detectEncoding(bytes);
    let text: string;
    if (encoding === 'utf-8') {
      text = TcrDecoder.decodeUtf8(bytes);
    } else {
      text = TcrDecoder.decodeCp1252(bytes);
    }
    const result: TcrDecoded = { bytes: bytes, encoding: encoding, text: text };
    return result;
  }

  /** 探测编码：UTF-8 BOM / 合法多字节 UTF-8 / 否则 cp1252。 */
  private static detectEncoding(data: Uint8Array): string {
    if (data.length >= 3 && data[0] === 0xEF && data[1] === 0xBB && data[2] === 0xBF) {
      return 'utf-8';
    }
    let highBytes: number = 0;
    let validUtf8: boolean = true;
    let i: number = 0;
    while (i < data.length) {
      const b: number = data[i];
      if (b < 0x80) {
        i++;
        continue;
      }
      highBytes++;
      let need: number = 0;
      if (b >= 0xC2 && b <= 0xDF) {
        need = 1;
      } else if (b >= 0xE0 && b <= 0xEF) {
        need = 2;
      } else if (b >= 0xF0 && b <= 0xF4) {
        need = 3;
      } else {
        validUtf8 = false;
        break;
      }
      if (i + need >= data.length) {
        validUtf8 = false;
        break;
      }
      for (let j: number = 1; j <= need; j++) {
        if ((data[i + j] & 0xC0) !== 0x80) {
          validUtf8 = false;
          break;
        }
      }
      if (!validUtf8) {
        break;
      }
      i += need + 1;
    }
    // 仅当存在多字节序列且校验通过时才判定为 UTF-8
    if (validUtf8 && highBytes > 0) {
      return 'utf-8';
    }
    return 'windows-1252';
  }

  private static decodeUtf8(data: Uint8Array): string {
    if (data.length === 0) {
      return '';
    }
    try {
      const decoder: util.TextDecoder = util.TextDecoder.create('utf-8', { ignoreBOM: true });
      const buffer: ArrayBuffer = data.buffer.slice(
        data.byteOffset, data.byteOffset + data.byteLength) as ArrayBuffer;
      return decoder.decode(new Uint8Array(buffer));
    } catch (e) {
      console.info('TcrDecoder.decodeUtf8 failed', String(e));
      return TcrDecoder.decodeCp1252(data);
    }
  }

  /** 按 cp1252 解码（分块拼接避免长字符串链）。 */
  static decodeCp1252(data: Uint8Array): string {
    let out: string = '';
    let chunk: string = '';
    for (let i: number = 0; i < data.length; i++) {
      const b: number = data[i];
      let cp: number = b;
      if (b >= 0x80 && b <= 0x9F) {
        cp = TcrDecoder.CP1252_HIGH[b - 0x80];
      }
      chunk += String.fromCharCode(cp);
      if (chunk.length >= 4096) {
        out += chunk;
        chunk = '';
      }
    }
    return out + chunk;
  }
}
