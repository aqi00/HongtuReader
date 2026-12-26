/**
 * PML 文本解码。
 *
 * Palm Markup Language 规定源文件使用 Latin-1 / cp1252 编码（见 eReader PML 规范，
 * calibre 的 pml_input.py 同样默认以 cp1252 解码），因此这里以 cp1252 为主，
 * 同时对带 UTF-8 BOM 或合法 UTF-8 的文本做兼容处理。
 */
export class PmlTextDecoder {

  /** cp1252 中 0x80-0x9F 与 Unicode 的映射（其余字节与 Unicode 码点一致）。 */
  private static readonly CP1252_HIGH: number[] = [
    0x20AC, 0x0081, 0x201A, 0x0192, 0x201E, 0x2026, 0x2020, 0x2021,
    0x02C6, 0x2030, 0x0160, 0x2039, 0x0152, 0x008D, 0x017D, 0x008F,
    0x0090, 0x2018, 0x2019, 0x201C, 0x201D, 0x2022, 0x2013, 0x2014,
    0x02DC, 0x2122, 0x0161, 0x203A, 0x0153, 0x009D, 0x017E, 0x0178
  ];

  /** 按 cp1252 解码单个字节码（供 PML 的 \aNNN 标签使用）。 */
  static fromCp1252Code(code: number): string {
    if (code >= 0x80 && code <= 0x9F) {
      return String.fromCharCode(PmlTextDecoder.CP1252_HIGH[code - 0x80]);
    }
    if (code < 0 || code > 0xFFFF) {
      return '';
    }
    return String.fromCharCode(code);
  }

  /** 按 cp1252 解码整段字节。 */
  static decodeCp1252(bytes: Uint8Array): string {
    const chunks: string[] = [];
    for (let i = 0; i < bytes.length; i++) {
      const b = bytes[i];
      if (b < 0x80) {
        chunks.push(String.fromCharCode(b));
      } else if (b <= 0x9F) {
        chunks.push(String.fromCharCode(PmlTextDecoder.CP1252_HIGH[b - 0x80]));
      } else {
        chunks.push(String.fromCharCode(b));
      }
    }
    return chunks.join('');
  }

  /** 解码 PML 文件内容：优先识别 UTF-8 BOM，其次尝试 UTF-8 合法性，最后回落 cp1252。 */
  static decode(bytes: Uint8Array): string {
    if (bytes.length >= 3 && bytes[0] === 0xEF && bytes[1] === 0xBB && bytes[2] === 0xBF) {
      return PmlTextDecoder.decodeUtf8(bytes, 3);
    }
    if (PmlTextDecoder.looksLikeUtf8(bytes)) {
      return PmlTextDecoder.decodeUtf8(bytes, 0);
    }
    return PmlTextDecoder.decodeCp1252(bytes);
  }

  /** 粗略判断字节流是否为合法 UTF-8（含多字节序列）。 */
  private static looksLikeUtf8(bytes: Uint8Array): boolean {
    let i = 0;
    let multibyte = 0;
    while (i < bytes.length) {
      const b = bytes[i];
      if (b < 0x80) {
        i++;
        continue;
      }
      let len = 0;
      if (b >= 0xC2 && b <= 0xDF) {
        len = 2;
      } else if (b >= 0xE0 && b <= 0xEF) {
        len = 3;
      } else if (b >= 0xF0 && b <= 0xF4) {
        len = 4;
      } else {
        return false;
      }
      if (i + len > bytes.length) {
        return false;
      }
      for (let k = 1; k < len; k++) {
        const nb = bytes[i + k];
        if (nb < 0x80 || nb > 0xBF) {
          return false;
        }
      }
      multibyte++;
      i += len;
    }
    return multibyte > 0;
  }

  private static decodeUtf8(bytes: Uint8Array, start: number): string {
    const chunks: string[] = [];
    let i = start;
    while (i < bytes.length) {
      const b = bytes[i];
      if (b < 0x80) {
        chunks.push(String.fromCharCode(b));
        i++;
        continue;
      }
      let len = 2;
      if (b >= 0xF0) {
        len = 4;
      } else if (b >= 0xE0) {
        len = 3;
      }
      let code = b & (0xFF >> (len + 1));
      if (i + len > bytes.length) {
        chunks.push('\uFFFD');
        break;
      }
      for (let k = 1; k < len; k++) {
        code = (code << 6) | (bytes[i + k] & 0x3F);
      }
      if (code <= 0xFFFF) {
        chunks.push(String.fromCharCode(code));
      } else {
        const v = code - 0x10000;
        chunks.push(String.fromCharCode(0xD800 + (v >> 10), 0xDC00 + (v & 0x3FF)));
      }
      i += len;
    }
    return chunks.join('');
  }
}
