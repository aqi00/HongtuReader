/**
 * LRF 二进制读取工具（移植自 calibre 的 struct.unpack 逻辑）。
 * LRF 文件所有多字节整数均为小端（little-endian）。
 */
export class LrfByteBuffer {
  private data: Uint8Array;
  private pos: number;

  constructor(data: Uint8Array, pos: number = 0) {
    this.data = data;
    this.pos = pos;
  }

  get position(): number {
    return this.pos;
  }

  set position(p: number) {
    this.pos = p;
  }

  get length(): number {
    return this.data.length;
  }

  /** 是否已到末尾 */
  eof(): boolean {
    return this.pos >= this.data.length;
  }

  /** 读取 1 字节无符号 */
  readU8(): number {
    const v = this.data[this.pos] & 0xff;
    this.pos += 1;
    return v;
  }

  /** 读取 2 字节无符号小端 */
  readU16(): number {
    const v = (this.data[this.pos] | (this.data[this.pos + 1] << 8)) & 0xffff;
    this.pos += 2;
    return v;
  }

  /** 读取 2 字节有符号小端 */
  readI16(): number {
    let v = this.readU16();
    if (v > 0x8000) v -= 0x10000;
    return v;
  }

  /** 读取 4 字节无符号小端 */
  readU32(): number {
    const d = this.data;
    const p = this.pos;
    const v = ((d[p] | (d[p + 1] << 8) | (d[p + 2] << 16) | (d[p + 3] << 24)) >>> 0);
    this.pos += 4;
    return v;
  }

  /** 从指定绝对偏移读取 2 字节无符号小端（不改变当前位置） */
  peekU16(off: number): number {
    return (this.data[off] | (this.data[off + 1] << 8)) & 0xffff;
  }

  /** 从指定绝对偏移读取 4 字节无符号小端（不改变当前位置） */
  peekU32(off: number): number {
    const d = this.data;
    return ((d[off] | (d[off + 1] << 8) | (d[off + 2] << 16) | (d[off + 3] << 24)) >>> 0);
  }

  /** 读取 8 字节无符号小端（LRF 中数值较小，用 number 足够安全） */
  readU64(): number {
    const lo = this.readU32();
    const hi = this.readU32();
    return hi * 0x100000000 + lo;
  }

  /** 读取 n 字节，返回子数组（共享底层 buffer，注意不要在原 buffer 上改） */
  readBytes(n: number): Uint8Array {
    const out = this.data.subarray(this.pos, this.pos + n);
    this.pos += n;
    return out;
  }

  /** 跳过 n 字节 */
  skip(n: number): void {
    this.pos += n;
  }

  /** 获取当前位置的原始字节数组引用 */
  raw(): Uint8Array {
    return this.data;
  }
}

/** 静态字节工具（基于完整 Uint8Array + 偏移）。 */
export class LrfBytes {
  static u16(buf: Uint8Array, off: number): number {
    return (buf[off] | (buf[off + 1] << 8)) & 0xffff;
  }

  static u32(buf: Uint8Array, off: number): number {
    return ((buf[off] | (buf[off + 1] << 8) | (buf[off + 2] << 16) | (buf[off + 3] << 24)) >>> 0);
  }

  static u64(buf: Uint8Array, off: number): number {
    const lo = LrfBytes.u32(buf, off);
    const hi = LrfBytes.u32(buf, off + 4);
    return hi * 0x100000000 + lo;
  }

  /** UTF-16LE 字节解码为字符串（含 surrogate 对处理）。 */
  static utf16le(buf: Uint8Array, off: number, byteLen: number): string {
    let result = '';
    const end = off + byteLen;
    let i = off;
    // 跳过 BOM
    if (byteLen >= 2 && buf[off] === 0xff && buf[off + 1] === 0xfe) {
      i = off + 2;
    }
    for (; i + 1 < end; i += 2) {
      const code = buf[i] | (buf[i + 1] << 8);
      result += String.fromCharCode(code);
    }
    return result;
  }

  /** XOR 解扰（calibre 的 descramble_buffer）。 */
  static descramble(buf: Uint8Array, length: number, xorKey: number): Uint8Array {
    if (xorKey === 0) return buf;
    const out = new Uint8Array(buf.length);
    out.set(buf);
    const n = Math.min(length, out.length);
    for (let i = 0; i < n; i++) {
      out[i] = out[i] ^ xorKey;
    }
    return out;
  }
}
