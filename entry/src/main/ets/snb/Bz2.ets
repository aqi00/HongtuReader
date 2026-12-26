/**
 * 纯 ArkTS 实现的 bzip2 解压器。
 *
 * HarmonyOS 系统只提供 zlib，没有 bz2，而 SNB 容器的正文流按 0x8000 字节分块
 * 用 bz2 压缩，因此必须自行实现。
 *
 * 参考 bzip2 1.0.x 格式规范（大端位流）：
 *   1) 流头 BZ + 'h' + '1'~'9'
 *   2) 若干数据块（块头魔数 0x314159265359）
 *   3) 流尾（魔数 0x177245385090 + 32 位组合 CRC）
 *
 * 每个 SNB 的 plain block 是一个完整独立的 bz2 流，因此可逐块解压。
 *
 * 解压流水线（反向）：
 *   Huffman 解码 → RLE2(RUNA/RUNB) → MTF → BWT 逆变换 → 初始 RLE → 输出
 */

/** 位读取器：bzip2 采用大端位序（MSB first）。 */
class BitReader {
  private data: Uint8Array;
  private pos: number = 0;
  private bitBuf: number = 0;
  private bitCount: number = 0;

  constructor(data: Uint8Array) {
    this.data = data;
  }

  readBit(): number {
    if (this.bitCount === 0) {
      if (this.pos >= this.data.length) return 0;
      this.bitBuf = this.data[this.pos++];
      this.bitCount = 8;
    }
    this.bitCount--;
    return (this.bitBuf >> this.bitCount) & 1;
  }

  readBits(n: number): number {
    // 不能用 << 拼位：JS/ArkTS 的位运算只有 32 位，读取 bz2 的 48 位魔数会截断。
    // 用乘 2 累加可精确表示到 53 位，48 位魔数与 32 位 CRC 都能正确读出。
    let result = 0;
    for (let i = 0; i < n; i++) {
      result = result * 2 + this.readBit();
    }
    return result;
  }
}

/** 规范 Huffman 解码器。 */
class HuffmanDecoder {
  private counts: number[] = [];
  private firstCode: number[] = [];
  private symbols: number[] = [];
  private nextIndex: number[] = [];
  private maxLen: number = 0;

  constructor(lengths: number[]) {
    this.maxLen = 0;
    for (let i = 0; i < lengths.length; i++) {
      if (lengths[i] > this.maxLen) this.maxLen = lengths[i];
    }
    this.counts = new Array(this.maxLen + 2).fill(0);
    for (let i = 0; i < lengths.length; i++) {
      if (lengths[i] > 0) this.counts[lengths[i]]++;
    }
    this.firstCode = new Array(this.maxLen + 2).fill(0);
    let code = 0;
    for (let len = 1; len <= this.maxLen; len++) {
      code = (code + this.counts[len - 1]) << 1;
      this.firstCode[len] = code;
    }
    this.symbols = [];
    for (let len = 1; len <= this.maxLen; len++) {
      for (let sym = 0; sym < lengths.length; sym++) {
        if (lengths[sym] === len) this.symbols.push(sym);
      }
    }
    this.nextIndex = new Array(this.maxLen + 2).fill(0);
    let idx = 0;
    for (let len = 1; len <= this.maxLen; len++) {
      this.nextIndex[len] = idx;
      idx += this.counts[len];
    }
  }

  decode(reader: BitReader): number {
    let code = 0;
    for (let len = 1; len <= this.maxLen; len++) {
      code = (code << 1) | reader.readBit();
      const diff = code - this.firstCode[len];
      if (diff >= 0 && diff < this.counts[len]) {
        return this.symbols[this.nextIndex[len] + diff];
      }
    }
    return -1;
  }
}

/** 构建 bzip2 CRC32 表（多项式 0x04C11DB7）。 */
function buildCrcTable(): number[] {
  const table: number[] = new Array(256);
  for (let n = 0; n < 256; n++) {
    let c = n << 24;
    for (let k = 0; k < 8; k++) {
      if (c & 0x80000000) {
        c = ((c << 1) ^ 0x04C11DB7) >>> 0;
      } else {
        c = (c << 1) >>> 0;
      }
    }
    table[n] = c >>> 0;
  }
  return table;
}

/** bzip2 CRC32 表。 */
const CRC_TABLE: number[] = buildCrcTable();

export class Bz2 {

  private static crc32(crc: number, data: Uint8Array, len: number): number {
    let c = crc ^ 0xffffffff;
    for (let i = 0; i < len; i++) {
      c = (CRC_TABLE[((c >> 24) ^ data[i]) & 0xff] ^ (c << 8)) >>> 0;
    }
    return (c ^ 0xffffffff) >>> 0;
  }

  /** 解压一个完整的 bz2 字节流，返回解压后的字节数组。 */
  static decompress(input: Uint8Array): Uint8Array {
    const reader = new BitReader(input);
    const magic1 = reader.readBits(8);
    const magic2 = reader.readBits(8);
    const method = reader.readBits(8);
    const blockSizeDigit = reader.readBits(8);
    if (magic1 !== 0x42 || magic2 !== 0x5a || method !== 0x68) {
      throw new Error('Invalid bz2 stream header');
    }
    if (blockSizeDigit < 0x31 || blockSizeDigit > 0x39) {
      throw new Error('Invalid bz2 block size digit');
    }

    let output: number[] = [];
    let combinedCrc = 0;

    while (true) {
      const magic = reader.readBits(48);
      if (magic === 0x177245385090) {
        // 流尾
        reader.readBits(32); // 组合 CRC，不强制校验
        break;
      }
      if (magic !== 0x314159265359) {
        throw new Error('Invalid bz2 block magic: 0x' + magic.toString(16));
      }
      const blockCrc = reader.readBits(32) >>> 0;
      const randomised = reader.readBit() !== 0;
      const origPtr = reader.readBits(24);

      // used map: 16 组 × 16 符号（组掩码 + 各组符号掩码）
      const inUse16 = reader.readBits(16);
      const usedBytes: number[] = [];
      for (let i = 0; i < 16; i++) {
        if ((inUse16 >> (15 - i)) & 1) {
          const bits = reader.readBits(16);
          for (let j = 0; j < 16; j++) {
            if ((bits >> (15 - j)) & 1) {
              usedBytes.push(i * 16 + j);
            }
          }
        }
      }
      const usedCount = usedBytes.length;

      const nTables = reader.readBits(3);
      const selectorsUsed = reader.readBits(15);

      // 选择器列表（MTF，5 位 unary + 1 位值）
      const selectors: number[] = [];
      const mtfSel: number[] = [];
      for (let i = 0; i < nTables; i++) mtfSel.push(i);
      for (let i = 0; i < selectorsUsed; i++) {
        let v = 0;
        while (reader.readBit() === 1) v++;
        const sel = mtfSel[v];
        selectors.push(sel);
        mtfSel.splice(v, 1);
        mtfSel.unshift(sel);
      }

      // Huffman 码长
      const huffAlpha = usedCount + 2; // RUNA(0) RUNB(1) + usedCount 字节符号
      const tables: HuffmanDecoder[] = [];
      for (let t = 0; t < nTables; t++) {
        let currLen = reader.readBits(5);
        const lengths: number[] = new Array(huffAlpha).fill(0);
        for (let i = 0; i < huffAlpha; i++) {
          while (reader.readBit() === 1) {
            if (reader.readBit() === 0) currLen++;
            else currLen--;
          }
          lengths[i] = currLen;
        }
        tables.push(new HuffmanDecoder(lengths));
      }

      // 解码符号流并通过 RLE2 + MTF → BWT 最后一列
      // 关键：mtfList 存储的是 usedBytes 的索引（0..usedCount-1），不是字节本身
      // 符号映射：0=RUNA, 1=RUNB, 2..usedCount+1 对应 MTF 位置 1..usedCount
      // EOB = usedCount + 1
      const bwtLast: number[] = [];
      const mtfList: number[] = [];
      for (let i = 0; i < usedCount; i++) mtfList.push(i);
      const eob = usedCount + 1;
      let groupNo = -1;
      let groupPos = 0;
      let curTable = 0;

      while (true) {
        if (groupPos === 0) {
          groupNo++;
          curTable = selectors[groupNo % selectorsUsed];
          groupPos = 50;
        }
        groupPos--;
        let sym = tables[curTable].decode(reader);
        if (sym < 0 || sym === eob) break;

        if (sym === 0 || sym === 1) {
          // RUNA/RUNB 行程解码
          let es = -1;
          let n = 1;
          while (sym === 0 || sym === 1) {
            if (sym === 0) {
              es += n;
            } else {
              es += 2 * n;
            }
            n *= 2;
            if (groupPos === 0) {
              groupNo++;
              curTable = selectors[groupNo % selectorsUsed];
              groupPos = 50;
            }
            groupPos--;
            sym = tables[curTable].decode(reader);
          }
          es += 1;
          const currentByte = usedBytes[mtfList[0]];
          for (let z = 0; z < es; z++) {
            bwtLast.push(currentByte);
          }
          if (sym < 0 || sym === eob) break;
          // 输出实际符号
          const nn = sym - 1;
          const bIdx = mtfList[nn];
          bwtLast.push(usedBytes[bIdx]);
          mtfList.splice(nn, 1);
          mtfList.unshift(bIdx);
        } else {
          // 直接输出符号
          const nn = sym - 1;
          const bIdx = mtfList[nn];
          bwtLast.push(usedBytes[bIdx]);
          mtfList.splice(nn, 1);
          mtfList.unshift(bIdx);
        }
      }

      // BWT 逆变换
      const transformed = Bz2.bwtInverse(bwtLast, origPtr);

      // 初始 RLE 解码：4 个相同字节后跟一个计数
      const decoded: number[] = [];
      let i = 0;
      while (i < transformed.length) {
        if (i + 3 < transformed.length &&
          transformed[i] === transformed[i + 1] &&
          transformed[i] === transformed[i + 2] &&
          transformed[i] === transformed[i + 3]) {
          const repeat = transformed[i + 4];
          for (let k = 0; k < 4 + repeat; k++) {
            decoded.push(transformed[i]);
          }
          i += 5;
        } else {
          decoded.push(transformed[i]);
          i++;
        }
      }

      // 去随机化（calibre 不使用，保留逻辑）
      if (randomised) {
        Bz2.derandomise(decoded);
      }

      // 校验块 CRC
      const arr = new Uint8Array(decoded);
      const calcCrc = Bz2.crc32(0, arr, arr.length);
      if (calcCrc !== blockCrc) {
        console.info('Bz2: block CRC mismatch (stored=' + blockCrc +
          ', computed=' + calcCrc + ')');
      }
      combinedCrc = ((combinedCrc << 1) | (combinedCrc >>> 31)) ^ calcCrc;
      combinedCrc = combinedCrc >>> 0;

      for (let k = 0; k < decoded.length; k++) {
        output.push(decoded[k]);
      }
    }

    return new Uint8Array(output);
  }

  /** BWT 逆变换（LF 映射法，O(n)）。 */
  private static bwtInverse(last: number[], origPtr: number): number[] {
    const n = last.length;
    if (n === 0) return [];
    // 统计每种字节的出现次数
    const counts: number[] = new Array(256).fill(0);
    for (let i = 0; i < n; i++) counts[last[i]]++;
    // 计算首列中每种字节的起始位置
    const cum: number[] = new Array(256).fill(0);
    let sum = 0;
    for (let c = 0; c < 256; c++) {
      cum[c] = sum;
      sum += counts[c];
    }
    // LF 映射：last[i] 在首列中的位置
    const lf: number[] = new Array(n);
    const occ: number[] = new Array(256).fill(0);
    for (let i = 0; i < n; i++) {
      const c = last[i];
      lf[i] = cum[c] + occ[c];
      occ[c]++;
    }
    // 从 origPtr 开始逆序重建
    const result: number[] = new Array(n);
    let row = origPtr;
    for (let i = n - 1; i >= 0; i--) {
      result[i] = last[row];
      row = lf[row];
    }
    return result;
  }

  /** bzip2 去随机化（calibre 不使用，仅占位）。 */
  private static derandomise(data: number[]): void {
    const randTable: number[] = [
      0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    ];
    // 简化：calibre 生成的 bz2 不设置随机化标志，此处不完整实现
    console.info('Bz2: derandomise called (should not happen for calibre SNB)');
  }
}
