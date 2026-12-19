/**
 * Low-level byte helpers for the Microsoft LIT container format.
 * Ported from calibre 9.20.0 (calibre/ebooks/lit/reader.py).
 * Pure computation only: no IO / ArkUI dependency, so it can be unit-tested in Node.
 */

export class IntResult {
  value: number;
  pos: number;
  constructor(value: number, pos: number) {
    this.value = value;
    this.pos = pos;
  }
}

export class LitBytes {
  static u8(data: Uint8Array, pos: number): number {
    return data[pos];
  }

  static u16(data: Uint8Array, pos: number): number {
    return (data[pos] | (data[pos + 1] << 8)) & 0xFFFF;
  }

  /** 32-bit little-endian unsigned integer */
  static u32(data: Uint8Array, pos: number): number {
    return ((data[pos] | (data[pos + 1] << 8) | (data[pos + 2] << 16) | (data[pos + 3] << 24)) >>> 0);
  }

  /** 32-bit little-endian signed integer */
  static i32(data: Uint8Array, pos: number): number {
    return (data[pos] | (data[pos + 1] << 8) | (data[pos + 2] << 16) | (data[pos + 3] << 24)) | 0;
  }

  /** Microsoft's 7-bit-per-byte encoded integer (high bit = continuation). */
  static encint(data: Uint8Array, pos: number): IntResult {
    let val = 0;
    while (pos < data.length) {
      const b = data[pos++];
      val = (val * 128) + (b & 0x7F);
      if ((b & 0x80) === 0) {
        break;
      }
    }
    return new IntResult(val >>> 0, pos);
  }

  /** Decode one UTF-8 code point; returns code point and the next position. */
  static readUtf8Char(data: Uint8Array, pos: number): IntResult {
    let c = data[pos];
    let mask = 0x80;
    let elsize = 0;
    if ((c & mask) !== 0) {
      while ((c & mask) !== 0) {
        mask >>= 1;
        elsize += 1;
      }
      if (mask <= 1 || mask === 0x40) {
        throw new Error('Invalid UTF8 character at ' + pos);
      }
    } else {
      elsize = 1;
    }
    if (elsize > 1) {
      if (pos + elsize > data.length) {
        throw new Error('Invalid UTF8 character at ' + pos);
      }
      c &= mask - 1;
      for (let i = 1; i < elsize; i++) {
        const b = data[pos + i];
        if ((b & 0xC0) !== 0x80) {
          throw new Error('Invalid UTF8 character at ' + pos);
        }
        c = (c << 6) | (b & 0x3F);
      }
    }
    return new IntResult(c, pos + elsize);
  }

  static utf8Decode(data: Uint8Array, start: number, len: number): string {
    let out = '';
    let pos = start;
    const end = Math.min(start + len, data.length);
    while (pos < end) {
      const r = LitBytes.readUtf8Char(data, pos);
      out += String.fromCodePoint(r.value);
      pos = r.pos;
    }
    return out;
  }

  static utf16leDecode(data: Uint8Array, start: number, len: number): string {
    let out = '';
    let i = start;
    const end = Math.min(start + len, data.length);
    while (i + 1 < end) {
      const code = LitBytes.u16(data, i);
      i += 2;
      if (code >= 0xD800 && code <= 0xDBFF && i + 1 < end) {
        const lo = LitBytes.u16(data, i);
        if (lo >= 0xDC00 && lo <= 0xDFFF) {
          i += 2;
          out += String.fromCodePoint(0x10000 + ((code - 0xD800) << 10) + (lo - 0xDC00));
          continue;
        }
      }
      out += String.fromCharCode(code);
    }
    return out;
  }

  /** GUID bytes -> "{XXXXXXXX-XXXX-XXXX-XXXXXXXXXXXX}" (uppercase). */
  static formatGuid(data: Uint8Array, pos: number): string {
    const h = (v: number): string =>
      ((v >>> 4) & 0xF).toString(16).toUpperCase() + (v & 0xF).toString(16).toUpperCase();
    return '{' + h(data[pos + 3]) + h(data[pos + 2]) + h(data[pos + 1]) + h(data[pos]) + '-' +
      h(data[pos + 5]) + h(data[pos + 4]) + '-' + h(data[pos + 7]) + h(data[pos + 6]) + '-' +
      h(data[pos + 8]) + h(data[pos + 9]) + '-' +
      h(data[pos + 10]) + h(data[pos + 11]) + h(data[pos + 12]) + h(data[pos + 13]) +
      h(data[pos + 14]) + h(data[pos + 15]) + '}';
  }

  /** URL-style percent decoding, then UTF-8 decode. */
  static urlUnquote(s: string): string {
    if (s.indexOf('%') < 0) {
      return s;
    }
    const bytes: number[] = [];
    for (let i = 0; i < s.length; i++) {
      const ch = s[i];
      if (ch === '%' && i + 2 < s.length) {
        const hi = parseInt(s.substring(i + 1, i + 3), 16);
        if (!isNaN(hi)) {
          bytes.push(hi);
          i += 2;
          continue;
        }
      }
      if (ch.charCodeAt(0) < 128) {
        bytes.push(ch.charCodeAt(0));
      } else {
        const cp = ch.codePointAt(0) as number;
        const tmp = new TextEncoderLite();
        const enc = tmp.encode(cp);
        for (let k = 0; k < enc.length; k++) {
          bytes.push(enc[k]);
        }
      }
    }
    return LitBytes.utf8Decode(new Uint8Array(bytes), 0, bytes.length);
  }
}

/** Minimal UTF-8 encoder for one code point (keeps the parser runtime-independent). */
class TextEncoderLite {
  encode(cp: number): Uint8Array {
    if (cp < 0x80) {
      return new Uint8Array([cp]);
    } else if (cp < 0x800) {
      return new Uint8Array([0xC0 | (cp >> 6), 0x80 | (cp & 0x3F)]);
    } else if (cp < 0x10000) {
      return new Uint8Array([0xE0 | (cp >> 12), 0x80 | ((cp >> 6) & 0x3F), 0x80 | (cp & 0x3F)]);
    }
    return new Uint8Array([0xF0 | (cp >> 18), 0x80 | ((cp >> 12) & 0x3F),
      0x80 | ((cp >> 6) & 0x3F), 0x80 | (cp & 0x3F)]);
  }
}
