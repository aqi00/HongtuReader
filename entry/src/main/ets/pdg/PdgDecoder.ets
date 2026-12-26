/**
 * PDG 解码核心 —— 由 Python 版 pdg_decoder.py 逐行移植到 ArkTS。
 *
 * 支持超星 SSReader 的 00H（明文）/ 02H（XTEA 变体加密）黑白图像页。
 * 载荷是 CCITT T.6 风格的二维位流，但 mode 码与白/黑 Huffman 表是
 * 该实现专用的（并非标准 fax 表）。
 *
 * 输出为 MSB-first 的 1bpp 位图，行按 32-bit 对齐，bit=1 表示白色。
 */

/** 一页已解码的 PDG。 */
export interface PdgPage {
  width: number;
  height: number;
  rowBytes: number;
  bitmap: Uint8Array;
  format: string;
  /** 每行白色游程的起止像素对 [s0,e0,s1,e1,...]，用于快速重建 RGBA。 */
  spans: number[][];
}

/** 仅含元信息与游程的轻量页，便于跨线程传输（不含 1bpp 位图）。 */
export interface PdgSpans {
  width: number;
  height: number;
  format: string;
  spans: number[][];
}

// ---------------------------------------------------------------------------
// Huffman 码表 (len, code, value)，来源 pdg2pdf-android / pdg2pdf-linux
// ---------------------------------------------------------------------------
const RUN_WHITE_CODES: number[][] = [
  [2, 2, 3], [2, 3, 2], [3, 2, 1], [3, 3, 4], [4, 2, 6], [4, 3, 5],
  [5, 3, 7], [6, 4, 9], [6, 5, 8], [7, 4, 10], [7, 5, 11], [7, 7, 12],
  [8, 4, 13], [8, 7, 14], [9, 1, -2], [9, 24, 15], [10, 1, -2],
  [10, 8, 18], [10, 15, 64], [10, 23, 16], [10, 24, 17], [10, 55, 0],
  [11, 1, -2], [11, 8, 1792], [11, 12, 1856], [11, 13, 1920],
  [11, 23, 24], [11, 24, 25], [11, 40, 23], [11, 55, 22],
  [11, 103, 19], [11, 104, 20], [11, 108, 21], [12, 0, -2],
  [12, 1, -1], [12, 18, 1984], [12, 19, 2048], [12, 20, 2112],
  [12, 21, 2176], [12, 22, 2240], [12, 23, 2304], [12, 28, 2368],
  [12, 29, 2432], [12, 30, 2496], [12, 31, 2560], [12, 36, 52],
  [12, 39, 55], [12, 40, 56], [12, 43, 59], [12, 44, 60],
  [12, 51, 320], [12, 52, 384], [12, 53, 448], [12, 55, 53],
  [12, 56, 54], [12, 82, 50], [12, 83, 51], [12, 84, 44],
  [12, 85, 45], [12, 86, 46], [12, 87, 47], [12, 88, 57],
  [12, 89, 58], [12, 90, 61], [12, 91, 256], [12, 100, 48],
  [12, 101, 49], [12, 102, 62], [12, 103, 63], [12, 104, 30],
  [12, 105, 31], [12, 106, 32], [12, 107, 33], [12, 108, 40],
  [12, 109, 41], [12, 200, 128], [12, 201, 192], [12, 202, 26],
  [12, 203, 27], [12, 204, 28], [12, 205, 29], [12, 210, 34],
  [12, 211, 35], [12, 212, 36], [12, 213, 37], [12, 214, 38],
  [12, 215, 39], [12, 218, 42], [12, 219, 43], [13, 74, 640],
  [13, 75, 704], [13, 76, 768], [13, 77, 832], [13, 82, 1280],
  [13, 83, 1344], [13, 84, 1408], [13, 85, 1472], [13, 90, 1536],
  [13, 91, 1600], [13, 100, 1664], [13, 101, 1728], [13, 108, 512],
  [13, 109, 576], [13, 114, 896], [13, 115, 960], [13, 116, 1024],
  [13, 117, 1088], [13, 118, 1152], [13, 119, 1216],
];

const RUN_BLACK_CODES: number[][] = [
  [4, 7, 2], [4, 8, 3], [4, 11, 4], [4, 12, 5], [4, 14, 6], [4, 15, 7],
  [5, 7, 10], [5, 8, 11], [5, 18, 128], [5, 19, 8], [5, 20, 9],
  [5, 27, 64], [6, 3, 13], [6, 7, 1], [6, 8, 12], [6, 23, 192],
  [6, 24, 1664], [6, 42, 16], [6, 43, 17], [6, 52, 14], [6, 53, 15],
  [7, 3, 22], [7, 4, 23], [7, 8, 20], [7, 12, 19], [7, 19, 26],
  [7, 23, 21], [7, 24, 28], [7, 36, 27], [7, 39, 18], [7, 40, 24],
  [7, 43, 25], [7, 55, 256], [8, 2, 29], [8, 3, 30], [8, 4, 45],
  [8, 5, 46], [8, 10, 47], [8, 11, 48], [8, 18, 33], [8, 19, 34],
  [8, 20, 35], [8, 21, 36], [8, 22, 37], [8, 23, 38], [8, 26, 31],
  [8, 27, 32], [8, 36, 53], [8, 37, 54], [8, 40, 39], [8, 41, 40],
  [8, 42, 41], [8, 43, 42], [8, 44, 43], [8, 45, 44], [8, 50, 61],
  [8, 51, 62], [8, 52, 63], [8, 53, 0], [8, 54, 320], [8, 55, 384],
  [8, 74, 59], [8, 75, 60], [8, 82, 49], [8, 83, 50], [8, 84, 51],
  [8, 85, 52], [8, 88, 55], [8, 89, 56], [8, 90, 57], [8, 91, 58],
  [8, 100, 448], [8, 101, 512], [8, 103, 640], [8, 104, 576],
  [9, 1, -2], [9, 152, 1472], [9, 153, 1536], [9, 154, 1600],
  [9, 155, 1728], [9, 204, 704], [9, 205, 768], [9, 210, 832],
  [9, 211, 896], [9, 212, 960], [9, 213, 1024], [9, 214, 1088],
  [9, 215, 1152], [9, 216, 1216], [9, 217, 1280], [9, 218, 1344],
  [9, 219, 1408], [10, 1, -2], [11, 1, -2], [11, 8, 1792],
  [11, 12, 1856], [11, 13, 1920], [12, 0, -2], [12, 1, -1],
  [12, 18, 1984], [12, 19, 2048], [12, 20, 2112], [12, 21, 2176],
  [12, 22, 2240], [12, 23, 2304], [12, 28, 2368], [12, 29, 2432],
  [12, 30, 2496], [12, 31, 2560],
];

const MODE_CODES: number[][] = [
  [1, 1, 3], [3, 1, 2], [3, 2, 7], [3, 3, 4], [4, 1, 1], [6, 2, 8],
  [6, 3, 5], [7, 0, 12], [7, 2, 9], [7, 3, 6], [8, 2, 11],
  [9, 6, 11], [10, 14, 11], [10, 15, 10],
];

/** 查表哨兵：表示该 (len,code) 组合不是合法码字。合法值域为 -2..2560。 */
const NO_CODE: number = -999999;
/** 码字最长 14 位，用 (len<<14)|code 直接索引定长数组，避免 Map 哈希。 */
const CODE_SHIFT: number = 14;
const TABLE_CAP: number = 15 << CODE_SHIFT;

function buildTable(codes: number[][]): Int32Array {
  const t: Int32Array = new Int32Array(TABLE_CAP);
  t.fill(NO_CODE);
  for (let i = 0; i < codes.length; i++) {
    const row: number[] = codes[i];
    t[(row[0] << CODE_SHIFT) | row[1]] = row[2];
  }
  return t;
}

const WT: Int32Array = buildTable(RUN_WHITE_CODES);
const BT: Int32Array = buildTable(RUN_BLACK_CODES);
const MT: Int32Array = buildTable(MODE_CODES);

// ---------------------------------------------------------------------------
// MSB-first 位流读取器
// ---------------------------------------------------------------------------
class BitStream {
  private data: Uint8Array;
  private pos: number = 0;

  constructor(data: Uint8Array) {
    this.data = data;
  }

  readBit(): number {
    const byteIndex: number = this.pos >> 3;
    if (byteIndex >= this.data.length) {
      return 0;
    }
    const bit: number = (this.data[byteIndex] >> (7 - (this.pos & 7))) & 1;
    this.pos++;
    return bit;
  }

  readCode(table: Int32Array): number {
    let code: number = 0;
    let len: number = 0;
    while (len <= 14) {
      code = (code << 1) | this.readBit();
      len++;
      const value: number = table[(len << CODE_SHIFT) | code];
      if (value !== NO_CODE) {
        return value;
      }
    }
    throw new Error('非法的 Huffman 码（bit 位置 ' + this.pos + '）');
  }

  /** 当前 bit 位置，供解码兜底判断使用。 */
  get bitPos(): number {
    return this.pos;
  }
}

// ---------------------------------------------------------------------------
// MD5（同步纯 TS 实现，仅 02H 派生轮密钥时需要）
// ---------------------------------------------------------------------------
class Md5Helper {
  private static rotl(x: number, n: number): number {
    return (((x << n) | (x >>> (32 - n))) >>> 0);
  }

  static md5(input: Uint8Array): Uint8Array {
    const origLen: number = input.length;
    let paddedLen: number = origLen + 1;
    while (paddedLen % 64 !== 56) {
      paddedLen++;
    }
    const buf: Uint8Array = new Uint8Array(paddedLen + 8);
    buf.set(input, 0);
    buf[origLen] = 0x80;
    const bitLen: number = origLen * 8;
    const low: number = bitLen >>> 0;
    const high: number = Math.floor(bitLen / 4294967296) >>> 0;
    buf[paddedLen] = low & 0xff;
    buf[paddedLen + 1] = (low >>> 8) & 0xff;
    buf[paddedLen + 2] = (low >>> 16) & 0xff;
    buf[paddedLen + 3] = (low >>> 24) & 0xff;
    buf[paddedLen + 4] = high & 0xff;
    buf[paddedLen + 5] = (high >>> 8) & 0xff;
    buf[paddedLen + 6] = (high >>> 16) & 0xff;
    buf[paddedLen + 7] = (high >>> 24) & 0xff;

    const S: number[] = [
      7, 12, 17, 22, 7, 12, 17, 22, 7, 12, 17, 22, 7, 12, 17, 22,
      5, 9, 14, 20, 5, 9, 14, 20, 5, 9, 14, 20, 5, 9, 14, 20,
      4, 11, 16, 23, 4, 11, 16, 23, 4, 11, 16, 23, 4, 11, 16, 23,
      6, 10, 15, 21, 6, 10, 15, 21, 6, 10, 15, 21, 6, 10, 15, 21,
    ];
    const K: number[] = new Array<number>(64);
    for (let i = 0; i < 64; i++) {
      K[i] = (Math.abs(Math.sin(i + 1)) * 4294967296) >>> 0;
    }

    let a0: number = 0x67452301;
    let b0: number = 0xefcdab89;
    let c0: number = 0x98badcfe;
    let d0: number = 0x10325476;

    let off: number = 0;
    while (off < buf.length) {
      const M: number[] = new Array<number>(16);
      for (let j = 0; j < 16; j++) {
        const o: number = off + j * 4;
        M[j] = (buf[o] | (buf[o + 1] << 8) | (buf[o + 2] << 16) | (buf[o + 3] << 24)) >>> 0;
      }
      let A: number = a0;
      let B: number = b0;
      let C: number = c0;
      let D: number = d0;
      for (let i = 0; i < 64; i++) {
        let F: number = 0;
        let g: number = 0;
        if (i < 16) {
          F = (B & C) | (~B & D);
          g = i;
        } else if (i < 32) {
          F = (D & B) | (~D & C);
          g = (5 * i + 1) % 16;
        } else if (i < 48) {
          F = B ^ C ^ D;
          g = (3 * i + 5) % 16;
        } else {
          F = C ^ (B | ~D);
          g = (7 * i) % 16;
        }
        const tmp: number = D;
        D = C;
        C = B;
        const sum: number = (A + F + K[i] + M[g]) >>> 0;
        B = (B + Md5Helper.rotl(sum, S[i])) >>> 0;
        A = tmp;
      }
      a0 = (a0 + A) >>> 0;
      b0 = (b0 + B) >>> 0;
      c0 = (c0 + C) >>> 0;
      d0 = (d0 + D) >>> 0;
      off += 64;
    }

    const out: Uint8Array = new Uint8Array(16);
    const words: number[] = [a0, b0, c0, d0];
    for (let i = 0; i < 4; i++) {
      out[i * 4] = words[i] & 0xff;
      out[i * 4 + 1] = (words[i] >>> 8) & 0xff;
      out[i * 4 + 2] = (words[i] >>> 16) & 0xff;
      out[i * 4 + 3] = (words[i] >>> 24) & 0xff;
    }
    return out;
  }
}

// ---------------------------------------------------------------------------
// 02H 的 16 轮、16 字节分组 XTEA 变体解密（ECB，无 padding）
// ---------------------------------------------------------------------------
function decrypt(payload: Uint8Array, keyMaterial: Uint8Array): Uint8Array {
  let hasKey: boolean = keyMaterial.length > 0;
  if (hasKey) {
    let any: boolean = false;
    for (let i = 0; i < keyMaterial.length; i++) {
      if (keyMaterial[i] !== 0) {
        any = true;
        break;
      }
    }
    hasKey = any;
  }
  if (!hasKey) {
    return payload;
  }

  const md5: Uint8Array = Md5Helper.md5(keyMaterial);
  const dv: DataView = new DataView(md5.buffer, md5.byteOffset, md5.byteLength);
  const ka: number = dv.getUint32(0, true);
  const kb: number = dv.getUint32(4, true);
  const kc: number = dv.getUint32(8, true);
  const kd: number = dv.getUint32(12, true);

  const delta: number = 0x61C88647;
  const sumInit: number = 0xE3779B90;
  const full: number = Math.floor(payload.length / 16) * 16;
  const out: Uint8Array = new Uint8Array(payload.length);
  const src: DataView = new DataView(payload.buffer, payload.byteOffset, payload.byteLength);
  const dst: DataView = new DataView(out.buffer, out.byteOffset, out.byteLength);

  for (let i = 0; i < full; i += 16) {
    let v0: number = src.getUint32(i, true);
    let v1: number = src.getUint32(i + 4, true);
    let v2: number = src.getUint32(i + 8, true);
    let v3: number = src.getUint32(i + 12, true);
    let s: number = sumInit >>> 0;
    for (let r = 0; r < 16; r++) {
      v3 = (v3 - (((((v0 << 4) + kc) ^ ((s + v0) >>> 0)) ^ ((v0 >>> 5) + kb)) >>> 0)) >>> 0;
      v2 = (v2 - (((((v3 << 4) + ka) ^ ((s + v3) >>> 0)) ^ ((v3 >>> 5) + kd)) >>> 0)) >>> 0;
      v1 = (v1 - (((((v2 << 4) + kc) ^ ((s + v2) >>> 0)) ^ ((v2 >>> 5) + kd)) >>> 0)) >>> 0;
      const tmp: number = (s + v1) >>> 0;
      s = (s + delta) >>> 0;
      v0 = (v0 - (((((v1 << 4) + ka) ^ tmp) ^ ((v1 >>> 5) + kb)) >>> 0)) >>> 0;
    }
    dst.setUint32(i, v0, true);
    dst.setUint32(i + 4, v1, true);
    dst.setUint32(i + 8, v2, true);
    dst.setUint32(i + 12, v3, true);
  }
  if (full < payload.length) {
    out.set(payload.subarray(full), full);
  }
  return out;
}

// ---------------------------------------------------------------------------
// 小端读取
// ---------------------------------------------------------------------------
function readU16(b: Uint8Array, o: number): number {
  return (b[o] | (b[o + 1] << 8)) & 0xffff;
}

function readU32(b: Uint8Array, o: number): number {
  return (b[o] | (b[o + 1] << 8) | (b[o + 2] << 16) | (b[o + 3] << 24)) >>> 0;
}

/** 解析 PDG 头，返回 [format, width, height, dataOffset, dataSize]。 */
export function parseHeader(raw: Uint8Array): number[] {
  if (raw.length < 0x40 || raw[0] !== 0x48 || raw[1] !== 0x48) {
    throw new Error('不是 HH 格式的 PDG 文件');
  }
  const fmt: number = raw[0x0F];
  if (fmt !== 0x00 && fmt !== 0x02) {
    throw new Error('不支持的 PDG 子格式 0x' + fmt.toString(16));
  }
  const width: number = readU16(raw, 0x10);
  const height: number = readU16(raw, 0x12);
  const offset: number = readU32(raw, 0x18);
  const size: number = readU32(raw, 0x1C);
  if (width === 0 || height === 0 || offset + size > raw.length) {
    throw new Error('PDG 头中的尺寸/数据范围无效');
  }
  return [fmt, width, height, offset, size];
}

/** 8 位掩码：MSB-first，bit k 置 1。用于按字节填充白色游程。 */
const BYTE_MASK: Int32Array = new Int32Array([
  0x80, 0x40, 0x20, 0x10, 0x08, 0x04, 0x02, 0x01,
]);

/**
 * 把 PDG 文件字节解码成 PdgPage。
 *
 * 性能要点（相比初版）：
 *  - ref / cur / lastGood 使用预分配的定长 Int32Array，双缓冲交换，
 *    彻底去掉每行 new Array(300).fill + cur.concat + cur.slice 的分配；
 *  - Huffman 查表改成 Int32Array 直接索引（见 buildTable）；
 *  - 位图填充按字节整段 0xFF 写入，只有首尾两个字节需要逐位处理；
 *  - 同步产出 spans（每行白色游程），渲染层据此用 TypedArray.fill 秒建 RGBA。
 */
export function decodePdg(raw: Uint8Array): PdgPage {
  const header: number[] = parseHeader(raw);
  const fmt: number = header[0];
  const width: number = header[1];
  const height: number = header[2];
  const offset: number = header[3];
  const size: number = header[4];

  const key: Uint8Array = fmt === 0x02 ? raw.subarray(0x40, 0x70) : new Uint8Array(0);
  const payload: Uint8Array = decrypt(raw.subarray(offset, offset + size), key);
  if (payload.length === 0) {
    throw new Error('解密后的数据为空');
  }

  const bs: BitStream = new BitStream(payload);
  const inf: number = 0x7fffffff;
  const rowWords: number = (width >> 5) + ((width & 31) !== 0 ? 1 : 0);
  const rowBytes: number = rowWords * 4;
  const bitmap: Uint8Array = new Uint8Array(rowBytes * height);
  const spans: number[][] = new Array<number[]>(height);

  // 变化点数量正常约 width+2；按 guardLimit 的最坏情况(width*4+64 次 mode，
  // 每次最多 2 个点)预留上界，确保任何数据都不会越界写入。
  const cap: number = width * 8 + 256;
  let ref: Int32Array = new Int32Array(cap);
  let cur: Int32Array = new Int32Array(cap);
  ref.fill(inf);
  ref[0] = 0;
  ref[1] = width;
  let refLen: number = 2;
  let curLen: number = 0;

  const lastGood: Int32Array = new Int32Array(cap);
  lastGood[0] = 0;
  lastGood[1] = width;
  let lastGoodLen: number = 2;

  let eofReached: boolean = false;

  for (let y = 0; y < height; y++) {
    curLen = 0;
    if (!eofReached) {
      let ri: number = 0;
      let u: number = 0;
      let black: boolean = false;
      let guard: number = 0;
      let aborted: boolean = false;
      const guardLimit: number = width * 4 + 64;
      while (true) {
        guard++;
        if (guard > guardLimit) {
          aborted = true;
          break;
        }
        const mode: number = bs.readCode(MT);
        if (mode >= 10) {
          aborted = true;
          break;
        }
        if (mode === 1) {
          // Pass: b1 = ref[ri+1]（越界即为 inf，交给后续 clamp 处理）
          u = ref[ri + 1];
          ri += 2;
        } else if (mode === 2) {
          // Horizontal：两段游程
          let run: number = 0;
          let v: number;
          while (true) {
            v = bs.readCode(black ? BT : WT);
            run += v;
            if (v <= 63) break;
          }
          u += run;
          cur[curLen++] = u;
          run = 0;
          while (true) {
            v = bs.readCode(black ? WT : BT);
            run += v;
            if (v <= 63) break;
          }
          u += run;
          cur[curLen++] = u;
          while (ri < refLen && ref[ri] <= u) {
            ri += 2;
          }
        } else if (mode <= 6) {
          // V0 / VR1..VR3（mode 3..6）
          let base: number = ref[ri];
          if (base > width) base = width;
          u = base + (mode - 3);
          cur[curLen++] = u;
          ri++;
          black = !black;
        } else {
          // VL1..VL3（mode 7..9）
          let base: number = ref[ri];
          if (base > width) base = width;
          u = base - (mode - 6);
          cur[curLen++] = u;
          ri++;
          black = !black;
        }
        if (u >= width) break;
      }
      if (aborted || curLen === 0) {
        eofReached = true;
        for (let i = 0; i < lastGoodLen; i++) cur[i] = lastGood[i];
        curLen = lastGoodLen;
      } else {
        for (let i = 0; i < curLen; i++) lastGood[i] = cur[i];
        lastGoodLen = curLen;
      }
    } else {
      for (let i = 0; i < lastGoodLen; i++) cur[i] = lastGood[i];
      curLen = lastGoodLen;
    }

    // 变化点两两成对 (start,end) 为白色段：按字节整段填充 + 记录游程
    const rowBase: number = y * rowBytes;
    const rowSpan: number[] = [];
    for (let k = 0; k + 1 < curLen; k += 2) {
      const start: number = Math.max(0, cur[k]);
      const end: number = Math.min(width, cur[k + 1]);
      if (start >= end) continue;
      rowSpan.push(start, end);
      const firstByte: number = start >> 3;
      const lastByte: number = (end - 1) >> 3;
      if (firstByte === lastByte) {
        let mask: number = 0;
        for (let x = start; x < end; x++) mask |= BYTE_MASK[x & 7];
        bitmap[rowBase + firstByte] |= mask;
      } else {
        let m0: number = 0;
        for (let x = start; x < (firstByte + 1) * 8; x++) m0 |= BYTE_MASK[x & 7];
        bitmap[rowBase + firstByte] |= m0;
        if (lastByte > firstByte + 1) {
          bitmap.fill(0xFF, rowBase + firstByte + 1, rowBase + lastByte);
        }
        let m1: number = 0;
        for (let x = lastByte * 8; x < end; x++) m1 |= BYTE_MASK[x & 7];
        bitmap[rowBase + lastByte] |= m1;
      }
    }
    spans[y] = rowSpan;

    // 双缓冲交换：cur 成为下一行的 ref，ref 复用为下一行的 cur
    const tmp: Int32Array = ref;
    ref = cur;
    cur = tmp;
    refLen = curLen;
    // 新 ref 尾部补 inf 哨兵（覆盖整个尾部，供越界读取 / Horizontal 扫描使用）
    ref.fill(inf, refLen);
  }

  return {
    width: width,
    height: height,
    rowBytes: rowBytes,
    bitmap: bitmap,
    format: fmt === 0 ? '00H' : '02H',
    spans: spans,
  } as PdgPage;
}
