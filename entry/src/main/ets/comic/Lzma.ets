/**
 * LZMA / LZMA2 解码器（纯 TS，移植自 LZMA SDK 官方参考实现）。
 * 仅需 Uint8Array，可直接用于 ArkTS。
 *
 * 针对移动端做了两点优化：
 *   1. decodeLoop 将 range coder 与概率表全部内联到局部变量，消除热点路径上的
 *      成员访问和函数调用；
 *   2. decodeLzma2Until 支持断点续解：固实 7z 首屏只需解到第一页结束位置，
 *      无需一次性解码整个 Solid folder。
 *
 * 使用方式：
 *   const dec = new LzmaDecoder();
 *   dec.setProps(lc, lp, pb, dictSize);
 *   dec.decodeLzma(stream, out);          // 完整 LZMA 流（自带 5 字节 range 初始化）
 *   dec.decodeLzma2Until(input, out, endOffset);  // 按需 LZMA2
 */

const NUM_STATES = 12;
const NUM_POS_BITS_MAX = 4;
const NUM_LEN_TO_POS_STATES = 4;
const NUM_ALIGN_BITS = 4;
const MATCH_MIN_LEN = 2;
const PROB_INIT = 1024;

export class LzmaDecoder {
  lc: number = 3;
  lp: number = 0;
  pb: number = 2;

  private isMatch: Uint16Array = new Uint16Array(NUM_STATES << NUM_POS_BITS_MAX);
  private isRep: Uint16Array = new Uint16Array(NUM_STATES);
  private isRepG0: Uint16Array = new Uint16Array(NUM_STATES);
  private isRepG1: Uint16Array = new Uint16Array(NUM_STATES);
  private isRepG2: Uint16Array = new Uint16Array(NUM_STATES);
  private isRep0Long: Uint16Array = new Uint16Array(NUM_STATES << NUM_POS_BITS_MAX);
  private posSlot: Uint16Array = new Uint16Array(NUM_LEN_TO_POS_STATES * 64);
  private specPos: Uint16Array = new Uint16Array(115);
  private align: Uint16Array = new Uint16Array(1 << NUM_ALIGN_BITS);
  private lenChoice: Uint16Array = new Uint16Array(2);
  private lenLow: Uint16Array = new Uint16Array(16 * 8);
  private lenMid: Uint16Array = new Uint16Array(16 * 8);
  private lenHigh: Uint16Array = new Uint16Array(256);
  private repLenChoice: Uint16Array = new Uint16Array(2);
  private repLenLow: Uint16Array = new Uint16Array(16 * 8);
  private repLenMid: Uint16Array = new Uint16Array(16 * 8);
  private repLenHigh: Uint16Array = new Uint16Array(256);
  private literals: Uint16Array = new Uint16Array(0x300 << 4);

  // range decoder 状态
  private range: number = 0;
  private code: number = 0;
  private inBuf: Uint8Array = new Uint8Array(0);
  private inPos: number = 0;
  private inEnd: number = 0;

  private state: number = 0;
  private rep0: number = 0;
  private rep1: number = 0;
  private rep2: number = 0;
  private rep3: number = 0;

  // LZMA2 按需解码断点状态
  private lzma2Pos: number = 0;
  private lzma2InputPos: number = 0;
  private lzma2InChunk: boolean = false;
  private lzma2PackEnd: number = 0;
  private lzma2ChunkEnd: number = 0;
  private lzma2StoreRemain: number = 0;
  private lzma2Ended: boolean = false;

  setProps(lc: number, lp: number, pb: number, dictSize: number): void {
    this.lc = lc;
    this.lp = lp;
    this.pb = pb;
    const litSize = 0x300 << (lc + lp);
    if (this.literals.length < litSize) {
      this.literals = new Uint16Array(litSize);
    }
  }

  /** 用 LZMA 属性字节（1 字节：lc/lp/pb 打包）设置 */
  setPropsByte(props: number): void {
    const d = props;
    const lc = d % 9;
    const rem = Math.floor(d / 9);
    const lp = rem % 5;
    const pb = Math.floor(rem / 5);
    this.setProps(lc, lp, pb, 0);
  }

  resetState(): void {
    this.state = 0;
    this.rep0 = 0;
    this.rep1 = 0;
    this.rep2 = 0;
    this.rep3 = 0;
    this.fill(this.isMatch);
    this.fill(this.isRep);
    this.fill(this.isRepG0);
    this.fill(this.isRepG1);
    this.fill(this.isRepG2);
    this.fill(this.isRep0Long);
    this.fill(this.posSlot);
    this.fill(this.specPos);
    this.fill(this.align);
    this.fill(this.lenChoice);
    this.fill(this.lenLow);
    this.fill(this.lenMid);
    this.fill(this.lenHigh);
    this.fill(this.repLenChoice);
    this.fill(this.repLenLow);
    this.fill(this.repLenMid);
    this.fill(this.repLenHigh);
    const litSize = 0x300 << (this.lc + this.lp);
    for (let i = 0; i < litSize; i++) {
      this.literals[i] = PROB_INIT;
    }
  }

  private fill(a: Uint16Array): void {
    for (let i = 0; i < a.length; i++) {
      a[i] = PROB_INIT;
    }
  }

  /** 解码完整 LZMA 流（含 range 初始化）到 out */
  decodeLzma(input: Uint8Array, out: Uint8Array): number {
    this.inBuf = input;
    this.inPos = 0;
    this.inEnd = input.length;
    this.resetState();
    this.rangeInit();
    return this.decodeLoop(out, 0, out.length);
  }

  private rangeInit(): void {
    const buf = this.inBuf;
    if (this.inPos >= this.inEnd) {
      throw new Error('lzma: empty stream');
    }
    if (buf[this.inPos++] !== 0) {
      throw new Error('lzma: first byte must be 0');
    }
    this.range = 0xFFFFFFFF;
    this.code = 0;
    for (let i = 0; i < 4; i++) {
      this.code = ((this.code << 8) | buf[this.inPos++]) >>> 0;
    }
    if (this.code === this.range) {
      throw new Error('lzma: bad range init');
    }
  }

  private decodeLoop(out: Uint8Array, outStart: number, outEnd: number): number {
    const posMask = (1 << this.pb) - 1;
    const lpMask = (1 << this.lp) - 1;
    const lc = this.lc;
    const litProbs = this.literals;
    const isMatch = this.isMatch;
    const isRep = this.isRep;
    const isRepG0 = this.isRepG0;
    const isRepG1 = this.isRepG1;
    const isRepG2 = this.isRepG2;
    const isRep0Long = this.isRep0Long;
    const posSlotProbs = this.posSlot;
    const specPosProbs = this.specPos;
    const alignProbs = this.align;
    const lenChoice = this.lenChoice;
    const lenLow = this.lenLow;
    const lenMid = this.lenMid;
    const lenHigh = this.lenHigh;
    const repLenChoice = this.repLenChoice;
    const repLenLow = this.repLenLow;
    const repLenMid = this.repLenMid;
    const repLenHigh = this.repLenHigh;
    const buf = this.inBuf;
    const inEnd = this.inEnd;
    let range = this.range;
    let code = this.code;
    let inPos = this.inPos;
    let state = this.state;
    let rep0 = this.rep0;
    let rep1 = this.rep1;
    let rep2 = this.rep2;
    let rep3 = this.rep3;
    let pos = outStart;

    while (pos < outEnd) {
      const posState = pos & posMask;
      let bim = 0;
      {
        const pim = isMatch[(state << NUM_POS_BITS_MAX) + posState];
        const boundim = ((range >>> 11) * pim) >>> 0;
        if (code < boundim) {
          range = boundim;
          isMatch[(state << NUM_POS_BITS_MAX) + posState] = pim + ((2048 - pim) >> 5);
          bim = 0;
        } else {
          range = (range - boundim) >>> 0;
          code = (code - boundim) >>> 0;
          isMatch[(state << NUM_POS_BITS_MAX) + posState] = pim - (pim >> 5);
          bim = 1;
        }
        if (range < 0x01000000) {
          range = (range << 8) >>> 0;
          code = ((code << 8) | (inPos < inEnd ? buf[inPos++] : 0)) >>> 0;
        }
      }

      if (bim === 0) {
        // literal
        const prevByte = pos > 0 ? out[pos - 1] : 0;
        const litState = (((pos & lpMask) << lc) + (prevByte >>> (8 - lc))) * 0x300;
        let symbol = 1;
        if (state >= 7) {
          let matchByte = out[pos - rep0 - 1];
          while (symbol < 0x100) {
            const matchBit = (matchByte >>> 7) & 1;
            matchByte = (matchByte << 1) & 0xFF;
            let bml = 0;
            {
              const pml = litProbs[litState + ((1 + matchBit) << 8) + symbol];
              const boundml = ((range >>> 11) * pml) >>> 0;
              if (code < boundml) {
                range = boundml;
                litProbs[litState + ((1 + matchBit) << 8) + symbol] = pml + ((2048 - pml) >> 5);
                bml = 0;
              } else {
                range = (range - boundml) >>> 0;
                code = (code - boundml) >>> 0;
                litProbs[litState + ((1 + matchBit) << 8) + symbol] = pml - (pml >> 5);
                bml = 1;
              }
              if (range < 0x01000000) {
                range = (range << 8) >>> 0;
                code = ((code << 8) | (inPos < inEnd ? buf[inPos++] : 0)) >>> 0;
              }
            }

            symbol = (symbol << 1) | bml;
            if (matchBit !== bml) {
              break;
            }
          }
        }
        while (symbol < 0x100) {
          let blit = 0;
          {
            const plit = litProbs[litState + symbol];
            const boundlit = ((range >>> 11) * plit) >>> 0;
            if (code < boundlit) {
              range = boundlit;
              litProbs[litState + symbol] = plit + ((2048 - plit) >> 5);
              blit = 0;
            } else {
              range = (range - boundlit) >>> 0;
              code = (code - boundlit) >>> 0;
              litProbs[litState + symbol] = plit - (plit >> 5);
              blit = 1;
            }
            if (range < 0x01000000) {
              range = (range << 8) >>> 0;
              code = ((code << 8) | (inPos < inEnd ? buf[inPos++] : 0)) >>> 0;
            }
          }

          symbol = (symbol << 1) | blit;
        }
        out[pos++] = symbol & 0xFF;
        state = state < 4 ? 0 : (state < 10 ? state - 3 : state - 6);
        continue;
      }

      // match
      let len = 0;
      let brep = 0;
      {
        const prep = isRep[state];
        const boundrep = ((range >>> 11) * prep) >>> 0;
        if (code < boundrep) {
          range = boundrep;
          isRep[state] = prep + ((2048 - prep) >> 5);
          brep = 0;
        } else {
          range = (range - boundrep) >>> 0;
          code = (code - boundrep) >>> 0;
          isRep[state] = prep - (prep >> 5);
          brep = 1;
        }
        if (range < 0x01000000) {
          range = (range << 8) >>> 0;
          code = ((code << 8) | (inPos < inEnd ? buf[inPos++] : 0)) >>> 0;
        }
      }

      if (brep !== 0) {
        if (pos === 0) {
          throw new Error('lzma: rep match at start');
        }
        let brg0 = 0;
        {
          const prg0 = isRepG0[state];
          const boundrg0 = ((range >>> 11) * prg0) >>> 0;
          if (code < boundrg0) {
            range = boundrg0;
            isRepG0[state] = prg0 + ((2048 - prg0) >> 5);
            brg0 = 0;
          } else {
            range = (range - boundrg0) >>> 0;
            code = (code - boundrg0) >>> 0;
            isRepG0[state] = prg0 - (prg0 >> 5);
            brg0 = 1;
          }
          if (range < 0x01000000) {
            range = (range << 8) >>> 0;
            code = ((code << 8) | (inPos < inEnd ? buf[inPos++] : 0)) >>> 0;
          }
        }

        if (brg0 === 0) {
          let brl = 0;
          {
            const prl = isRep0Long[(state << NUM_POS_BITS_MAX) + posState];
            const boundrl = ((range >>> 11) * prl) >>> 0;
            if (code < boundrl) {
              range = boundrl;
              isRep0Long[(state << NUM_POS_BITS_MAX) + posState] = prl + ((2048 - prl) >> 5);
              brl = 0;
            } else {
              range = (range - boundrl) >>> 0;
              code = (code - boundrl) >>> 0;
              isRep0Long[(state << NUM_POS_BITS_MAX) + posState] = prl - (prl >> 5);
              brl = 1;
            }
            if (range < 0x01000000) {
              range = (range << 8) >>> 0;
              code = ((code << 8) | (inPos < inEnd ? buf[inPos++] : 0)) >>> 0;
            }
          }

          if (brl === 0) {
            state = state < 7 ? 9 : 11;
            out[pos] = out[pos - rep0 - 1];
            pos++;
            continue;
          }
        } else {
          let dist = 0;
          let brg1 = 0;
          {
            const prg1 = isRepG1[state];
            const boundrg1 = ((range >>> 11) * prg1) >>> 0;
            if (code < boundrg1) {
              range = boundrg1;
              isRepG1[state] = prg1 + ((2048 - prg1) >> 5);
              brg1 = 0;
            } else {
              range = (range - boundrg1) >>> 0;
              code = (code - boundrg1) >>> 0;
              isRepG1[state] = prg1 - (prg1 >> 5);
              brg1 = 1;
            }
            if (range < 0x01000000) {
              range = (range << 8) >>> 0;
              code = ((code << 8) | (inPos < inEnd ? buf[inPos++] : 0)) >>> 0;
            }
          }

          if (brg1 === 0) {
            dist = rep1;
          } else {
            let brg2 = 0;
            {
              const prg2 = isRepG2[state];
              const boundrg2 = ((range >>> 11) * prg2) >>> 0;
              if (code < boundrg2) {
                range = boundrg2;
                isRepG2[state] = prg2 + ((2048 - prg2) >> 5);
                brg2 = 0;
              } else {
                range = (range - boundrg2) >>> 0;
                code = (code - boundrg2) >>> 0;
                isRepG2[state] = prg2 - (prg2 >> 5);
                brg2 = 1;
              }
              if (range < 0x01000000) {
                range = (range << 8) >>> 0;
                code = ((code << 8) | (inPos < inEnd ? buf[inPos++] : 0)) >>> 0;
              }
            }

            if (brg2 === 0) {
              dist = rep2;
            } else {
              dist = rep3;
              rep3 = rep2;
            }
            rep2 = rep1;
          }
          rep1 = rep0;
          rep0 = dist;
        }
        let lenrlen = 0;
        let brlen_c0 = 0;
        {
          const prlen_c0 = repLenChoice[0];
          const boundrlen_c0 = ((range >>> 11) * prlen_c0) >>> 0;
          if (code < boundrlen_c0) {
            range = boundrlen_c0;
            repLenChoice[0] = prlen_c0 + ((2048 - prlen_c0) >> 5);
            brlen_c0 = 0;
          } else {
            range = (range - boundrlen_c0) >>> 0;
            code = (code - boundrlen_c0) >>> 0;
            repLenChoice[0] = prlen_c0 - (prlen_c0 >> 5);
            brlen_c0 = 1;
          }
          if (range < 0x01000000) {
            range = (range << 8) >>> 0;
            code = ((code << 8) | (inPos < inEnd ? buf[inPos++] : 0)) >>> 0;
          }
        }

        if (brlen_c0 === 0) {
        let mrlen_low = 1;
        let brlen_low_0 = 0;
        {
          const prlen_low_0 = repLenLow[posState * 8 + mrlen_low];
          const boundrlen_low_0 = ((range >>> 11) * prlen_low_0) >>> 0;
          if (code < boundrlen_low_0) {
            range = boundrlen_low_0;
            repLenLow[posState * 8 + mrlen_low] = prlen_low_0 + ((2048 - prlen_low_0) >> 5);
            brlen_low_0 = 0;
          } else {
            range = (range - boundrlen_low_0) >>> 0;
            code = (code - boundrlen_low_0) >>> 0;
            repLenLow[posState * 8 + mrlen_low] = prlen_low_0 - (prlen_low_0 >> 5);
            brlen_low_0 = 1;
          }
          if (range < 0x01000000) {
            range = (range << 8) >>> 0;
            code = ((code << 8) | (inPos < inEnd ? buf[inPos++] : 0)) >>> 0;
          }
        }

        mrlen_low = (mrlen_low << 1) | brlen_low_0;
        let brlen_low_1 = 0;
        {
          const prlen_low_1 = repLenLow[posState * 8 + mrlen_low];
          const boundrlen_low_1 = ((range >>> 11) * prlen_low_1) >>> 0;
          if (code < boundrlen_low_1) {
            range = boundrlen_low_1;
            repLenLow[posState * 8 + mrlen_low] = prlen_low_1 + ((2048 - prlen_low_1) >> 5);
            brlen_low_1 = 0;
          } else {
            range = (range - boundrlen_low_1) >>> 0;
            code = (code - boundrlen_low_1) >>> 0;
            repLenLow[posState * 8 + mrlen_low] = prlen_low_1 - (prlen_low_1 >> 5);
            brlen_low_1 = 1;
          }
          if (range < 0x01000000) {
            range = (range << 8) >>> 0;
            code = ((code << 8) | (inPos < inEnd ? buf[inPos++] : 0)) >>> 0;
          }
        }

        mrlen_low = (mrlen_low << 1) | brlen_low_1;
        let brlen_low_2 = 0;
        {
          const prlen_low_2 = repLenLow[posState * 8 + mrlen_low];
          const boundrlen_low_2 = ((range >>> 11) * prlen_low_2) >>> 0;
          if (code < boundrlen_low_2) {
            range = boundrlen_low_2;
            repLenLow[posState * 8 + mrlen_low] = prlen_low_2 + ((2048 - prlen_low_2) >> 5);
            brlen_low_2 = 0;
          } else {
            range = (range - boundrlen_low_2) >>> 0;
            code = (code - boundrlen_low_2) >>> 0;
            repLenLow[posState * 8 + mrlen_low] = prlen_low_2 - (prlen_low_2 >> 5);
            brlen_low_2 = 1;
          }
          if (range < 0x01000000) {
            range = (range << 8) >>> 0;
            code = ((code << 8) | (inPos < inEnd ? buf[inPos++] : 0)) >>> 0;
          }
        }

        mrlen_low = (mrlen_low << 1) | brlen_low_2;
          lenrlen = (mrlen_low - 8);
        } else {
        let brlen_c1 = 0;
        {
          const prlen_c1 = repLenChoice[1];
          const boundrlen_c1 = ((range >>> 11) * prlen_c1) >>> 0;
          if (code < boundrlen_c1) {
            range = boundrlen_c1;
            repLenChoice[1] = prlen_c1 + ((2048 - prlen_c1) >> 5);
            brlen_c1 = 0;
          } else {
            range = (range - boundrlen_c1) >>> 0;
            code = (code - boundrlen_c1) >>> 0;
            repLenChoice[1] = prlen_c1 - (prlen_c1 >> 5);
            brlen_c1 = 1;
          }
          if (range < 0x01000000) {
            range = (range << 8) >>> 0;
            code = ((code << 8) | (inPos < inEnd ? buf[inPos++] : 0)) >>> 0;
          }
        }

          if (brlen_c1 === 0) {
        let mrlen_mid = 1;
        let brlen_mid_0 = 0;
        {
          const prlen_mid_0 = repLenMid[posState * 8 + mrlen_mid];
          const boundrlen_mid_0 = ((range >>> 11) * prlen_mid_0) >>> 0;
          if (code < boundrlen_mid_0) {
            range = boundrlen_mid_0;
            repLenMid[posState * 8 + mrlen_mid] = prlen_mid_0 + ((2048 - prlen_mid_0) >> 5);
            brlen_mid_0 = 0;
          } else {
            range = (range - boundrlen_mid_0) >>> 0;
            code = (code - boundrlen_mid_0) >>> 0;
            repLenMid[posState * 8 + mrlen_mid] = prlen_mid_0 - (prlen_mid_0 >> 5);
            brlen_mid_0 = 1;
          }
          if (range < 0x01000000) {
            range = (range << 8) >>> 0;
            code = ((code << 8) | (inPos < inEnd ? buf[inPos++] : 0)) >>> 0;
          }
        }

        mrlen_mid = (mrlen_mid << 1) | brlen_mid_0;
        let brlen_mid_1 = 0;
        {
          const prlen_mid_1 = repLenMid[posState * 8 + mrlen_mid];
          const boundrlen_mid_1 = ((range >>> 11) * prlen_mid_1) >>> 0;
          if (code < boundrlen_mid_1) {
            range = boundrlen_mid_1;
            repLenMid[posState * 8 + mrlen_mid] = prlen_mid_1 + ((2048 - prlen_mid_1) >> 5);
            brlen_mid_1 = 0;
          } else {
            range = (range - boundrlen_mid_1) >>> 0;
            code = (code - boundrlen_mid_1) >>> 0;
            repLenMid[posState * 8 + mrlen_mid] = prlen_mid_1 - (prlen_mid_1 >> 5);
            brlen_mid_1 = 1;
          }
          if (range < 0x01000000) {
            range = (range << 8) >>> 0;
            code = ((code << 8) | (inPos < inEnd ? buf[inPos++] : 0)) >>> 0;
          }
        }

        mrlen_mid = (mrlen_mid << 1) | brlen_mid_1;
        let brlen_mid_2 = 0;
        {
          const prlen_mid_2 = repLenMid[posState * 8 + mrlen_mid];
          const boundrlen_mid_2 = ((range >>> 11) * prlen_mid_2) >>> 0;
          if (code < boundrlen_mid_2) {
            range = boundrlen_mid_2;
            repLenMid[posState * 8 + mrlen_mid] = prlen_mid_2 + ((2048 - prlen_mid_2) >> 5);
            brlen_mid_2 = 0;
          } else {
            range = (range - boundrlen_mid_2) >>> 0;
            code = (code - boundrlen_mid_2) >>> 0;
            repLenMid[posState * 8 + mrlen_mid] = prlen_mid_2 - (prlen_mid_2 >> 5);
            brlen_mid_2 = 1;
          }
          if (range < 0x01000000) {
            range = (range << 8) >>> 0;
            code = ((code << 8) | (inPos < inEnd ? buf[inPos++] : 0)) >>> 0;
          }
        }

        mrlen_mid = (mrlen_mid << 1) | brlen_mid_2;
            lenrlen = 8 + (mrlen_mid - 8);
          } else {
        let mrlen_high = 1;
        let brlen_high_0 = 0;
        {
          const prlen_high_0 = repLenHigh[0 + mrlen_high];
          const boundrlen_high_0 = ((range >>> 11) * prlen_high_0) >>> 0;
          if (code < boundrlen_high_0) {
            range = boundrlen_high_0;
            repLenHigh[0 + mrlen_high] = prlen_high_0 + ((2048 - prlen_high_0) >> 5);
            brlen_high_0 = 0;
          } else {
            range = (range - boundrlen_high_0) >>> 0;
            code = (code - boundrlen_high_0) >>> 0;
            repLenHigh[0 + mrlen_high] = prlen_high_0 - (prlen_high_0 >> 5);
            brlen_high_0 = 1;
          }
          if (range < 0x01000000) {
            range = (range << 8) >>> 0;
            code = ((code << 8) | (inPos < inEnd ? buf[inPos++] : 0)) >>> 0;
          }
        }

        mrlen_high = (mrlen_high << 1) | brlen_high_0;
        let brlen_high_1 = 0;
        {
          const prlen_high_1 = repLenHigh[0 + mrlen_high];
          const boundrlen_high_1 = ((range >>> 11) * prlen_high_1) >>> 0;
          if (code < boundrlen_high_1) {
            range = boundrlen_high_1;
            repLenHigh[0 + mrlen_high] = prlen_high_1 + ((2048 - prlen_high_1) >> 5);
            brlen_high_1 = 0;
          } else {
            range = (range - boundrlen_high_1) >>> 0;
            code = (code - boundrlen_high_1) >>> 0;
            repLenHigh[0 + mrlen_high] = prlen_high_1 - (prlen_high_1 >> 5);
            brlen_high_1 = 1;
          }
          if (range < 0x01000000) {
            range = (range << 8) >>> 0;
            code = ((code << 8) | (inPos < inEnd ? buf[inPos++] : 0)) >>> 0;
          }
        }

        mrlen_high = (mrlen_high << 1) | brlen_high_1;
        let brlen_high_2 = 0;
        {
          const prlen_high_2 = repLenHigh[0 + mrlen_high];
          const boundrlen_high_2 = ((range >>> 11) * prlen_high_2) >>> 0;
          if (code < boundrlen_high_2) {
            range = boundrlen_high_2;
            repLenHigh[0 + mrlen_high] = prlen_high_2 + ((2048 - prlen_high_2) >> 5);
            brlen_high_2 = 0;
          } else {
            range = (range - boundrlen_high_2) >>> 0;
            code = (code - boundrlen_high_2) >>> 0;
            repLenHigh[0 + mrlen_high] = prlen_high_2 - (prlen_high_2 >> 5);
            brlen_high_2 = 1;
          }
          if (range < 0x01000000) {
            range = (range << 8) >>> 0;
            code = ((code << 8) | (inPos < inEnd ? buf[inPos++] : 0)) >>> 0;
          }
        }

        mrlen_high = (mrlen_high << 1) | brlen_high_2;
        let brlen_high_3 = 0;
        {
          const prlen_high_3 = repLenHigh[0 + mrlen_high];
          const boundrlen_high_3 = ((range >>> 11) * prlen_high_3) >>> 0;
          if (code < boundrlen_high_3) {
            range = boundrlen_high_3;
            repLenHigh[0 + mrlen_high] = prlen_high_3 + ((2048 - prlen_high_3) >> 5);
            brlen_high_3 = 0;
          } else {
            range = (range - boundrlen_high_3) >>> 0;
            code = (code - boundrlen_high_3) >>> 0;
            repLenHigh[0 + mrlen_high] = prlen_high_3 - (prlen_high_3 >> 5);
            brlen_high_3 = 1;
          }
          if (range < 0x01000000) {
            range = (range << 8) >>> 0;
            code = ((code << 8) | (inPos < inEnd ? buf[inPos++] : 0)) >>> 0;
          }
        }

        mrlen_high = (mrlen_high << 1) | brlen_high_3;
        let brlen_high_4 = 0;
        {
          const prlen_high_4 = repLenHigh[0 + mrlen_high];
          const boundrlen_high_4 = ((range >>> 11) * prlen_high_4) >>> 0;
          if (code < boundrlen_high_4) {
            range = boundrlen_high_4;
            repLenHigh[0 + mrlen_high] = prlen_high_4 + ((2048 - prlen_high_4) >> 5);
            brlen_high_4 = 0;
          } else {
            range = (range - boundrlen_high_4) >>> 0;
            code = (code - boundrlen_high_4) >>> 0;
            repLenHigh[0 + mrlen_high] = prlen_high_4 - (prlen_high_4 >> 5);
            brlen_high_4 = 1;
          }
          if (range < 0x01000000) {
            range = (range << 8) >>> 0;
            code = ((code << 8) | (inPos < inEnd ? buf[inPos++] : 0)) >>> 0;
          }
        }

        mrlen_high = (mrlen_high << 1) | brlen_high_4;
        let brlen_high_5 = 0;
        {
          const prlen_high_5 = repLenHigh[0 + mrlen_high];
          const boundrlen_high_5 = ((range >>> 11) * prlen_high_5) >>> 0;
          if (code < boundrlen_high_5) {
            range = boundrlen_high_5;
            repLenHigh[0 + mrlen_high] = prlen_high_5 + ((2048 - prlen_high_5) >> 5);
            brlen_high_5 = 0;
          } else {
            range = (range - boundrlen_high_5) >>> 0;
            code = (code - boundrlen_high_5) >>> 0;
            repLenHigh[0 + mrlen_high] = prlen_high_5 - (prlen_high_5 >> 5);
            brlen_high_5 = 1;
          }
          if (range < 0x01000000) {
            range = (range << 8) >>> 0;
            code = ((code << 8) | (inPos < inEnd ? buf[inPos++] : 0)) >>> 0;
          }
        }

        mrlen_high = (mrlen_high << 1) | brlen_high_5;
        let brlen_high_6 = 0;
        {
          const prlen_high_6 = repLenHigh[0 + mrlen_high];
          const boundrlen_high_6 = ((range >>> 11) * prlen_high_6) >>> 0;
          if (code < boundrlen_high_6) {
            range = boundrlen_high_6;
            repLenHigh[0 + mrlen_high] = prlen_high_6 + ((2048 - prlen_high_6) >> 5);
            brlen_high_6 = 0;
          } else {
            range = (range - boundrlen_high_6) >>> 0;
            code = (code - boundrlen_high_6) >>> 0;
            repLenHigh[0 + mrlen_high] = prlen_high_6 - (prlen_high_6 >> 5);
            brlen_high_6 = 1;
          }
          if (range < 0x01000000) {
            range = (range << 8) >>> 0;
            code = ((code << 8) | (inPos < inEnd ? buf[inPos++] : 0)) >>> 0;
          }
        }

        mrlen_high = (mrlen_high << 1) | brlen_high_6;
        let brlen_high_7 = 0;
        {
          const prlen_high_7 = repLenHigh[0 + mrlen_high];
          const boundrlen_high_7 = ((range >>> 11) * prlen_high_7) >>> 0;
          if (code < boundrlen_high_7) {
            range = boundrlen_high_7;
            repLenHigh[0 + mrlen_high] = prlen_high_7 + ((2048 - prlen_high_7) >> 5);
            brlen_high_7 = 0;
          } else {
            range = (range - boundrlen_high_7) >>> 0;
            code = (code - boundrlen_high_7) >>> 0;
            repLenHigh[0 + mrlen_high] = prlen_high_7 - (prlen_high_7 >> 5);
            brlen_high_7 = 1;
          }
          if (range < 0x01000000) {
            range = (range << 8) >>> 0;
            code = ((code << 8) | (inPos < inEnd ? buf[inPos++] : 0)) >>> 0;
          }
        }

        mrlen_high = (mrlen_high << 1) | brlen_high_7;
            lenrlen = 16 + (mrlen_high - 256);
          }
        }
        len = lenrlen + MATCH_MIN_LEN;
        state = state < 7 ? 8 : 11;
      } else {
        rep3 = rep2;
        rep2 = rep1;
        rep1 = rep0;
        let lennlen = 0;
        let bnlen_c0 = 0;
        {
          const pnlen_c0 = lenChoice[0];
          const boundnlen_c0 = ((range >>> 11) * pnlen_c0) >>> 0;
          if (code < boundnlen_c0) {
            range = boundnlen_c0;
            lenChoice[0] = pnlen_c0 + ((2048 - pnlen_c0) >> 5);
            bnlen_c0 = 0;
          } else {
            range = (range - boundnlen_c0) >>> 0;
            code = (code - boundnlen_c0) >>> 0;
            lenChoice[0] = pnlen_c0 - (pnlen_c0 >> 5);
            bnlen_c0 = 1;
          }
          if (range < 0x01000000) {
            range = (range << 8) >>> 0;
            code = ((code << 8) | (inPos < inEnd ? buf[inPos++] : 0)) >>> 0;
          }
        }

        if (bnlen_c0 === 0) {
        let mnlen_low = 1;
        let bnlen_low_0 = 0;
        {
          const pnlen_low_0 = lenLow[posState * 8 + mnlen_low];
          const boundnlen_low_0 = ((range >>> 11) * pnlen_low_0) >>> 0;
          if (code < boundnlen_low_0) {
            range = boundnlen_low_0;
            lenLow[posState * 8 + mnlen_low] = pnlen_low_0 + ((2048 - pnlen_low_0) >> 5);
            bnlen_low_0 = 0;
          } else {
            range = (range - boundnlen_low_0) >>> 0;
            code = (code - boundnlen_low_0) >>> 0;
            lenLow[posState * 8 + mnlen_low] = pnlen_low_0 - (pnlen_low_0 >> 5);
            bnlen_low_0 = 1;
          }
          if (range < 0x01000000) {
            range = (range << 8) >>> 0;
            code = ((code << 8) | (inPos < inEnd ? buf[inPos++] : 0)) >>> 0;
          }
        }

        mnlen_low = (mnlen_low << 1) | bnlen_low_0;
        let bnlen_low_1 = 0;
        {
          const pnlen_low_1 = lenLow[posState * 8 + mnlen_low];
          const boundnlen_low_1 = ((range >>> 11) * pnlen_low_1) >>> 0;
          if (code < boundnlen_low_1) {
            range = boundnlen_low_1;
            lenLow[posState * 8 + mnlen_low] = pnlen_low_1 + ((2048 - pnlen_low_1) >> 5);
            bnlen_low_1 = 0;
          } else {
            range = (range - boundnlen_low_1) >>> 0;
            code = (code - boundnlen_low_1) >>> 0;
            lenLow[posState * 8 + mnlen_low] = pnlen_low_1 - (pnlen_low_1 >> 5);
            bnlen_low_1 = 1;
          }
          if (range < 0x01000000) {
            range = (range << 8) >>> 0;
            code = ((code << 8) | (inPos < inEnd ? buf[inPos++] : 0)) >>> 0;
          }
        }

        mnlen_low = (mnlen_low << 1) | bnlen_low_1;
        let bnlen_low_2 = 0;
        {
          const pnlen_low_2 = lenLow[posState * 8 + mnlen_low];
          const boundnlen_low_2 = ((range >>> 11) * pnlen_low_2) >>> 0;
          if (code < boundnlen_low_2) {
            range = boundnlen_low_2;
            lenLow[posState * 8 + mnlen_low] = pnlen_low_2 + ((2048 - pnlen_low_2) >> 5);
            bnlen_low_2 = 0;
          } else {
            range = (range - boundnlen_low_2) >>> 0;
            code = (code - boundnlen_low_2) >>> 0;
            lenLow[posState * 8 + mnlen_low] = pnlen_low_2 - (pnlen_low_2 >> 5);
            bnlen_low_2 = 1;
          }
          if (range < 0x01000000) {
            range = (range << 8) >>> 0;
            code = ((code << 8) | (inPos < inEnd ? buf[inPos++] : 0)) >>> 0;
          }
        }

        mnlen_low = (mnlen_low << 1) | bnlen_low_2;
          lennlen = (mnlen_low - 8);
        } else {
        let bnlen_c1 = 0;
        {
          const pnlen_c1 = lenChoice[1];
          const boundnlen_c1 = ((range >>> 11) * pnlen_c1) >>> 0;
          if (code < boundnlen_c1) {
            range = boundnlen_c1;
            lenChoice[1] = pnlen_c1 + ((2048 - pnlen_c1) >> 5);
            bnlen_c1 = 0;
          } else {
            range = (range - boundnlen_c1) >>> 0;
            code = (code - boundnlen_c1) >>> 0;
            lenChoice[1] = pnlen_c1 - (pnlen_c1 >> 5);
            bnlen_c1 = 1;
          }
          if (range < 0x01000000) {
            range = (range << 8) >>> 0;
            code = ((code << 8) | (inPos < inEnd ? buf[inPos++] : 0)) >>> 0;
          }
        }

          if (bnlen_c1 === 0) {
        let mnlen_mid = 1;
        let bnlen_mid_0 = 0;
        {
          const pnlen_mid_0 = lenMid[posState * 8 + mnlen_mid];
          const boundnlen_mid_0 = ((range >>> 11) * pnlen_mid_0) >>> 0;
          if (code < boundnlen_mid_0) {
            range = boundnlen_mid_0;
            lenMid[posState * 8 + mnlen_mid] = pnlen_mid_0 + ((2048 - pnlen_mid_0) >> 5);
            bnlen_mid_0 = 0;
          } else {
            range = (range - boundnlen_mid_0) >>> 0;
            code = (code - boundnlen_mid_0) >>> 0;
            lenMid[posState * 8 + mnlen_mid] = pnlen_mid_0 - (pnlen_mid_0 >> 5);
            bnlen_mid_0 = 1;
          }
          if (range < 0x01000000) {
            range = (range << 8) >>> 0;
            code = ((code << 8) | (inPos < inEnd ? buf[inPos++] : 0)) >>> 0;
          }
        }

        mnlen_mid = (mnlen_mid << 1) | bnlen_mid_0;
        let bnlen_mid_1 = 0;
        {
          const pnlen_mid_1 = lenMid[posState * 8 + mnlen_mid];
          const boundnlen_mid_1 = ((range >>> 11) * pnlen_mid_1) >>> 0;
          if (code < boundnlen_mid_1) {
            range = boundnlen_mid_1;
            lenMid[posState * 8 + mnlen_mid] = pnlen_mid_1 + ((2048 - pnlen_mid_1) >> 5);
            bnlen_mid_1 = 0;
          } else {
            range = (range - boundnlen_mid_1) >>> 0;
            code = (code - boundnlen_mid_1) >>> 0;
            lenMid[posState * 8 + mnlen_mid] = pnlen_mid_1 - (pnlen_mid_1 >> 5);
            bnlen_mid_1 = 1;
          }
          if (range < 0x01000000) {
            range = (range << 8) >>> 0;
            code = ((code << 8) | (inPos < inEnd ? buf[inPos++] : 0)) >>> 0;
          }
        }

        mnlen_mid = (mnlen_mid << 1) | bnlen_mid_1;
        let bnlen_mid_2 = 0;
        {
          const pnlen_mid_2 = lenMid[posState * 8 + mnlen_mid];
          const boundnlen_mid_2 = ((range >>> 11) * pnlen_mid_2) >>> 0;
          if (code < boundnlen_mid_2) {
            range = boundnlen_mid_2;
            lenMid[posState * 8 + mnlen_mid] = pnlen_mid_2 + ((2048 - pnlen_mid_2) >> 5);
            bnlen_mid_2 = 0;
          } else {
            range = (range - boundnlen_mid_2) >>> 0;
            code = (code - boundnlen_mid_2) >>> 0;
            lenMid[posState * 8 + mnlen_mid] = pnlen_mid_2 - (pnlen_mid_2 >> 5);
            bnlen_mid_2 = 1;
          }
          if (range < 0x01000000) {
            range = (range << 8) >>> 0;
            code = ((code << 8) | (inPos < inEnd ? buf[inPos++] : 0)) >>> 0;
          }
        }

        mnlen_mid = (mnlen_mid << 1) | bnlen_mid_2;
            lennlen = 8 + (mnlen_mid - 8);
          } else {
        let mnlen_high = 1;
        let bnlen_high_0 = 0;
        {
          const pnlen_high_0 = lenHigh[0 + mnlen_high];
          const boundnlen_high_0 = ((range >>> 11) * pnlen_high_0) >>> 0;
          if (code < boundnlen_high_0) {
            range = boundnlen_high_0;
            lenHigh[0 + mnlen_high] = pnlen_high_0 + ((2048 - pnlen_high_0) >> 5);
            bnlen_high_0 = 0;
          } else {
            range = (range - boundnlen_high_0) >>> 0;
            code = (code - boundnlen_high_0) >>> 0;
            lenHigh[0 + mnlen_high] = pnlen_high_0 - (pnlen_high_0 >> 5);
            bnlen_high_0 = 1;
          }
          if (range < 0x01000000) {
            range = (range << 8) >>> 0;
            code = ((code << 8) | (inPos < inEnd ? buf[inPos++] : 0)) >>> 0;
          }
        }

        mnlen_high = (mnlen_high << 1) | bnlen_high_0;
        let bnlen_high_1 = 0;
        {
          const pnlen_high_1 = lenHigh[0 + mnlen_high];
          const boundnlen_high_1 = ((range >>> 11) * pnlen_high_1) >>> 0;
          if (code < boundnlen_high_1) {
            range = boundnlen_high_1;
            lenHigh[0 + mnlen_high] = pnlen_high_1 + ((2048 - pnlen_high_1) >> 5);
            bnlen_high_1 = 0;
          } else {
            range = (range - boundnlen_high_1) >>> 0;
            code = (code - boundnlen_high_1) >>> 0;
            lenHigh[0 + mnlen_high] = pnlen_high_1 - (pnlen_high_1 >> 5);
            bnlen_high_1 = 1;
          }
          if (range < 0x01000000) {
            range = (range << 8) >>> 0;
            code = ((code << 8) | (inPos < inEnd ? buf[inPos++] : 0)) >>> 0;
          }
        }

        mnlen_high = (mnlen_high << 1) | bnlen_high_1;
        let bnlen_high_2 = 0;
        {
          const pnlen_high_2 = lenHigh[0 + mnlen_high];
          const boundnlen_high_2 = ((range >>> 11) * pnlen_high_2) >>> 0;
          if (code < boundnlen_high_2) {
            range = boundnlen_high_2;
            lenHigh[0 + mnlen_high] = pnlen_high_2 + ((2048 - pnlen_high_2) >> 5);
            bnlen_high_2 = 0;
          } else {
            range = (range - boundnlen_high_2) >>> 0;
            code = (code - boundnlen_high_2) >>> 0;
            lenHigh[0 + mnlen_high] = pnlen_high_2 - (pnlen_high_2 >> 5);
            bnlen_high_2 = 1;
          }
          if (range < 0x01000000) {
            range = (range << 8) >>> 0;
            code = ((code << 8) | (inPos < inEnd ? buf[inPos++] : 0)) >>> 0;
          }
        }

        mnlen_high = (mnlen_high << 1) | bnlen_high_2;
        let bnlen_high_3 = 0;
        {
          const pnlen_high_3 = lenHigh[0 + mnlen_high];
          const boundnlen_high_3 = ((range >>> 11) * pnlen_high_3) >>> 0;
          if (code < boundnlen_high_3) {
            range = boundnlen_high_3;
            lenHigh[0 + mnlen_high] = pnlen_high_3 + ((2048 - pnlen_high_3) >> 5);
            bnlen_high_3 = 0;
          } else {
            range = (range - boundnlen_high_3) >>> 0;
            code = (code - boundnlen_high_3) >>> 0;
            lenHigh[0 + mnlen_high] = pnlen_high_3 - (pnlen_high_3 >> 5);
            bnlen_high_3 = 1;
          }
          if (range < 0x01000000) {
            range = (range << 8) >>> 0;
            code = ((code << 8) | (inPos < inEnd ? buf[inPos++] : 0)) >>> 0;
          }
        }

        mnlen_high = (mnlen_high << 1) | bnlen_high_3;
        let bnlen_high_4 = 0;
        {
          const pnlen_high_4 = lenHigh[0 + mnlen_high];
          const boundnlen_high_4 = ((range >>> 11) * pnlen_high_4) >>> 0;
          if (code < boundnlen_high_4) {
            range = boundnlen_high_4;
            lenHigh[0 + mnlen_high] = pnlen_high_4 + ((2048 - pnlen_high_4) >> 5);
            bnlen_high_4 = 0;
          } else {
            range = (range - boundnlen_high_4) >>> 0;
            code = (code - boundnlen_high_4) >>> 0;
            lenHigh[0 + mnlen_high] = pnlen_high_4 - (pnlen_high_4 >> 5);
            bnlen_high_4 = 1;
          }
          if (range < 0x01000000) {
            range = (range << 8) >>> 0;
            code = ((code << 8) | (inPos < inEnd ? buf[inPos++] : 0)) >>> 0;
          }
        }

        mnlen_high = (mnlen_high << 1) | bnlen_high_4;
        let bnlen_high_5 = 0;
        {
          const pnlen_high_5 = lenHigh[0 + mnlen_high];
          const boundnlen_high_5 = ((range >>> 11) * pnlen_high_5) >>> 0;
          if (code < boundnlen_high_5) {
            range = boundnlen_high_5;
            lenHigh[0 + mnlen_high] = pnlen_high_5 + ((2048 - pnlen_high_5) >> 5);
            bnlen_high_5 = 0;
          } else {
            range = (range - boundnlen_high_5) >>> 0;
            code = (code - boundnlen_high_5) >>> 0;
            lenHigh[0 + mnlen_high] = pnlen_high_5 - (pnlen_high_5 >> 5);
            bnlen_high_5 = 1;
          }
          if (range < 0x01000000) {
            range = (range << 8) >>> 0;
            code = ((code << 8) | (inPos < inEnd ? buf[inPos++] : 0)) >>> 0;
          }
        }

        mnlen_high = (mnlen_high << 1) | bnlen_high_5;
        let bnlen_high_6 = 0;
        {
          const pnlen_high_6 = lenHigh[0 + mnlen_high];
          const boundnlen_high_6 = ((range >>> 11) * pnlen_high_6) >>> 0;
          if (code < boundnlen_high_6) {
            range = boundnlen_high_6;
            lenHigh[0 + mnlen_high] = pnlen_high_6 + ((2048 - pnlen_high_6) >> 5);
            bnlen_high_6 = 0;
          } else {
            range = (range - boundnlen_high_6) >>> 0;
            code = (code - boundnlen_high_6) >>> 0;
            lenHigh[0 + mnlen_high] = pnlen_high_6 - (pnlen_high_6 >> 5);
            bnlen_high_6 = 1;
          }
          if (range < 0x01000000) {
            range = (range << 8) >>> 0;
            code = ((code << 8) | (inPos < inEnd ? buf[inPos++] : 0)) >>> 0;
          }
        }

        mnlen_high = (mnlen_high << 1) | bnlen_high_6;
        let bnlen_high_7 = 0;
        {
          const pnlen_high_7 = lenHigh[0 + mnlen_high];
          const boundnlen_high_7 = ((range >>> 11) * pnlen_high_7) >>> 0;
          if (code < boundnlen_high_7) {
            range = boundnlen_high_7;
            lenHigh[0 + mnlen_high] = pnlen_high_7 + ((2048 - pnlen_high_7) >> 5);
            bnlen_high_7 = 0;
          } else {
            range = (range - boundnlen_high_7) >>> 0;
            code = (code - boundnlen_high_7) >>> 0;
            lenHigh[0 + mnlen_high] = pnlen_high_7 - (pnlen_high_7 >> 5);
            bnlen_high_7 = 1;
          }
          if (range < 0x01000000) {
            range = (range << 8) >>> 0;
            code = ((code << 8) | (inPos < inEnd ? buf[inPos++] : 0)) >>> 0;
          }
        }

        mnlen_high = (mnlen_high << 1) | bnlen_high_7;
            lennlen = 16 + (mnlen_high - 256);
          }
        }
        len = lennlen + MATCH_MIN_LEN;
        state = state < 7 ? 7 : 10;
        const lenState = len - MATCH_MIN_LEN < NUM_LEN_TO_POS_STATES
          ? len - MATCH_MIN_LEN : NUM_LEN_TO_POS_STATES - 1;
        let mslot = 1;
        let bslot_0 = 0;
        {
          const pslot_0 = posSlotProbs[lenState * 64 + mslot];
          const boundslot_0 = ((range >>> 11) * pslot_0) >>> 0;
          if (code < boundslot_0) {
            range = boundslot_0;
            posSlotProbs[lenState * 64 + mslot] = pslot_0 + ((2048 - pslot_0) >> 5);
            bslot_0 = 0;
          } else {
            range = (range - boundslot_0) >>> 0;
            code = (code - boundslot_0) >>> 0;
            posSlotProbs[lenState * 64 + mslot] = pslot_0 - (pslot_0 >> 5);
            bslot_0 = 1;
          }
          if (range < 0x01000000) {
            range = (range << 8) >>> 0;
            code = ((code << 8) | (inPos < inEnd ? buf[inPos++] : 0)) >>> 0;
          }
        }

        mslot = (mslot << 1) | bslot_0;
        let bslot_1 = 0;
        {
          const pslot_1 = posSlotProbs[lenState * 64 + mslot];
          const boundslot_1 = ((range >>> 11) * pslot_1) >>> 0;
          if (code < boundslot_1) {
            range = boundslot_1;
            posSlotProbs[lenState * 64 + mslot] = pslot_1 + ((2048 - pslot_1) >> 5);
            bslot_1 = 0;
          } else {
            range = (range - boundslot_1) >>> 0;
            code = (code - boundslot_1) >>> 0;
            posSlotProbs[lenState * 64 + mslot] = pslot_1 - (pslot_1 >> 5);
            bslot_1 = 1;
          }
          if (range < 0x01000000) {
            range = (range << 8) >>> 0;
            code = ((code << 8) | (inPos < inEnd ? buf[inPos++] : 0)) >>> 0;
          }
        }

        mslot = (mslot << 1) | bslot_1;
        let bslot_2 = 0;
        {
          const pslot_2 = posSlotProbs[lenState * 64 + mslot];
          const boundslot_2 = ((range >>> 11) * pslot_2) >>> 0;
          if (code < boundslot_2) {
            range = boundslot_2;
            posSlotProbs[lenState * 64 + mslot] = pslot_2 + ((2048 - pslot_2) >> 5);
            bslot_2 = 0;
          } else {
            range = (range - boundslot_2) >>> 0;
            code = (code - boundslot_2) >>> 0;
            posSlotProbs[lenState * 64 + mslot] = pslot_2 - (pslot_2 >> 5);
            bslot_2 = 1;
          }
          if (range < 0x01000000) {
            range = (range << 8) >>> 0;
            code = ((code << 8) | (inPos < inEnd ? buf[inPos++] : 0)) >>> 0;
          }
        }

        mslot = (mslot << 1) | bslot_2;
        let bslot_3 = 0;
        {
          const pslot_3 = posSlotProbs[lenState * 64 + mslot];
          const boundslot_3 = ((range >>> 11) * pslot_3) >>> 0;
          if (code < boundslot_3) {
            range = boundslot_3;
            posSlotProbs[lenState * 64 + mslot] = pslot_3 + ((2048 - pslot_3) >> 5);
            bslot_3 = 0;
          } else {
            range = (range - boundslot_3) >>> 0;
            code = (code - boundslot_3) >>> 0;
            posSlotProbs[lenState * 64 + mslot] = pslot_3 - (pslot_3 >> 5);
            bslot_3 = 1;
          }
          if (range < 0x01000000) {
            range = (range << 8) >>> 0;
            code = ((code << 8) | (inPos < inEnd ? buf[inPos++] : 0)) >>> 0;
          }
        }

        mslot = (mslot << 1) | bslot_3;
        let bslot_4 = 0;
        {
          const pslot_4 = posSlotProbs[lenState * 64 + mslot];
          const boundslot_4 = ((range >>> 11) * pslot_4) >>> 0;
          if (code < boundslot_4) {
            range = boundslot_4;
            posSlotProbs[lenState * 64 + mslot] = pslot_4 + ((2048 - pslot_4) >> 5);
            bslot_4 = 0;
          } else {
            range = (range - boundslot_4) >>> 0;
            code = (code - boundslot_4) >>> 0;
            posSlotProbs[lenState * 64 + mslot] = pslot_4 - (pslot_4 >> 5);
            bslot_4 = 1;
          }
          if (range < 0x01000000) {
            range = (range << 8) >>> 0;
            code = ((code << 8) | (inPos < inEnd ? buf[inPos++] : 0)) >>> 0;
          }
        }

        mslot = (mslot << 1) | bslot_4;
        let bslot_5 = 0;
        {
          const pslot_5 = posSlotProbs[lenState * 64 + mslot];
          const boundslot_5 = ((range >>> 11) * pslot_5) >>> 0;
          if (code < boundslot_5) {
            range = boundslot_5;
            posSlotProbs[lenState * 64 + mslot] = pslot_5 + ((2048 - pslot_5) >> 5);
            bslot_5 = 0;
          } else {
            range = (range - boundslot_5) >>> 0;
            code = (code - boundslot_5) >>> 0;
            posSlotProbs[lenState * 64 + mslot] = pslot_5 - (pslot_5 >> 5);
            bslot_5 = 1;
          }
          if (range < 0x01000000) {
            range = (range << 8) >>> 0;
            code = ((code << 8) | (inPos < inEnd ? buf[inPos++] : 0)) >>> 0;
          }
        }

        mslot = (mslot << 1) | bslot_5;
        const posSlot = (mslot - 64);
        if (posSlot < 4) {
          rep0 = posSlot;
        } else {
          const numDirectBits = (posSlot >>> 1) - 1;
          rep0 = ((2 | (posSlot & 1)) << numDirectBits) >>> 0;
          if (posSlot < 14) {
          let mspec = 1;
          let symspec = 0;
          const cntspec = numDirectBits;
          for (let ispec = 0; ispec < cntspec; ispec++) {
            let bspec_dyn = 0;
            {
              const pspec_dyn = specPosProbs[rep0 - posSlot - 1 + mspec];
              const boundspec_dyn = ((range >>> 11) * pspec_dyn) >>> 0;
              if (code < boundspec_dyn) {
                range = boundspec_dyn;
                specPosProbs[rep0 - posSlot - 1 + mspec] = pspec_dyn + ((2048 - pspec_dyn) >> 5);
                bspec_dyn = 0;
              } else {
                range = (range - boundspec_dyn) >>> 0;
                code = (code - boundspec_dyn) >>> 0;
                specPosProbs[rep0 - posSlot - 1 + mspec] = pspec_dyn - (pspec_dyn >> 5);
                bspec_dyn = 1;
              }
              if (range < 0x01000000) {
                range = (range << 8) >>> 0;
                code = ((code << 8) | (inPos < inEnd ? buf[inPos++] : 0)) >>> 0;
              }
            }

            mspec = (mspec << 1) | bspec_dyn;
            symspec |= bspec_dyn << ispec;
          }
            rep0 += symspec;
          } else {
            let resal = 0;
            const cntal = numDirectBits - NUM_ALIGN_BITS;
            for (let ial = 0; ial < cntal; ial++) {
              range = range >>> 1;
              let dbal = 0;
              if (code >= range) {
                code = (code - range) >>> 0;
                dbal = 1;
              }
              resal = (resal << 1) | dbal;
              if (range < 0x01000000) {
                range = (range << 8) >>> 0;
                code = ((code << 8) | (inPos < inEnd ? buf[inPos++] : 0)) >>> 0;
              }
            }
            rep0 += resal << NUM_ALIGN_BITS;
            let malign = 1;
            let symalign = 0;
            const cntalign = NUM_ALIGN_BITS;
            for (let ialign = 0; ialign < cntalign; ialign++) {
              let balign_dyn = 0;
              {
                const palign_dyn = alignProbs[0 + malign];
                const boundalign_dyn = ((range >>> 11) * palign_dyn) >>> 0;
                if (code < boundalign_dyn) {
                  range = boundalign_dyn;
                  alignProbs[0 + malign] = palign_dyn + ((2048 - palign_dyn) >> 5);
                  balign_dyn = 0;
                } else {
                  range = (range - boundalign_dyn) >>> 0;
                  code = (code - boundalign_dyn) >>> 0;
                  alignProbs[0 + malign] = palign_dyn - (palign_dyn >> 5);
                  balign_dyn = 1;
                }
                if (range < 0x01000000) {
                  range = (range << 8) >>> 0;
                  code = ((code << 8) | (inPos < inEnd ? buf[inPos++] : 0)) >>> 0;
                }
              }

              malign = (malign << 1) | balign_dyn;
              symalign |= balign_dyn << ialign;
            }
            rep0 += symalign;
            if (rep0 === 0xFFFFFFFF) {
              this.range = range;
              this.code = code;
              this.inPos = inPos;
              this.state = state;
              this.rep0 = rep0;
              this.rep1 = rep1;
              this.rep2 = rep2;
              this.rep3 = rep3;
              return pos - outStart;
            }
          }
        }
      }

      if (rep0 >= pos) {
        throw new Error('lzma: distance out of range');
      }
      // 一次性写完整个匹配，不能按 outEnd 截断：range coder 已消费整个符号，
      // 截断会导致断点续解时丢失匹配尾部字节（out 已按 folder 总大小分配）
      const n = Math.min(len, out.length - pos);
      let from = pos - rep0 - 1;
      for (let i = 0; i < n; i++) {
        out[pos++] = out[from++];
      }
    }

    this.range = range;
    this.code = code;
    this.inPos = inPos;
    this.state = state;
    this.rep0 = rep0;
    this.rep1 = rep1;
    this.rep2 = rep2;
    this.rep3 = rep3;
    return pos - outStart;
  }
  /** LZMA2 完整解码：把 input 中的 LZMA2 流解到 out（从 outStart 起连续写） */
  decodeLzma2(input: Uint8Array, out: Uint8Array, outStart: number): number {
    this.resetLzma2State();
    this.decodeLzma2Until(input, out, out.length, outStart);
    return this.lzma2Pos - outStart;
  }

  /** 重置按需解码断点，从第 0 字节开始解码 */
  resetLzma2State(): void {
    this.lzma2Pos = 0;
    this.lzma2InputPos = 0;
    this.lzma2InChunk = false;
    this.lzma2PackEnd = 0;
    this.lzma2ChunkEnd = 0;
    this.lzma2StoreRemain = 0;
    this.lzma2Ended = false;
  }

  /** 当前已解出的字节数（从 0 起） */
  getLzma2OutputPos(): number {
    return this.lzma2Pos;
  }

  /** LZMA2 流是否已经解完 */
  isLzma2Ended(): boolean {
    return this.lzma2Ended;
  }

  /**
   * 按需解码 LZMA2 流，解到 outEnd（绝对输出偏移）即返回。
   * 返回 true 表示整个流已解完；false 表示因到达 outEnd 而暂停，可再次调用继续。
   */
  decodeLzma2Until(input: Uint8Array, out: Uint8Array, outEnd: number, outStart: number = 0): boolean {
    if (this.lzma2Ended) {
      return true;
    }
    if (this.lzma2Pos < outStart) {
      this.lzma2Pos = outStart;
    }
    let pos = this.lzma2Pos;
    let p = this.lzma2InputPos;
    this.inBuf = input;
    const limit = Math.min(outEnd, out.length);

    // 若上次停在未拷贝完的 store chunk 中，先补拷
    if (this.lzma2StoreRemain > 0) {
      const n = Math.min(this.lzma2StoreRemain, limit - pos, input.length - p);
      out.set(input.subarray(p, p + n), pos);
      pos += n;
      p += n;
      this.lzma2StoreRemain -= n;
      this.lzma2InputPos = p;
      this.lzma2Pos = pos;
      if (pos >= limit) {
        return false;
      }
    }

    while (p < input.length && pos < limit) {
      if (!this.lzma2InChunk) {
        const control = input[p++];
        if (control === 0) {
          this.lzma2InputPos = p;
          this.lzma2Pos = pos;
          this.lzma2Ended = true;
          return true;
        }
        if (control === 1 || control === 2) {
          const size = ((input[p] << 8) | input[p + 1]) + 1;
          p += 2;
          if (control === 1) {
            this.rep0 = 0;
            this.rep1 = 0;
            this.rep2 = 0;
            this.rep3 = 0;
          }
          const n = Math.min(size, limit - pos, input.length - p);
          out.set(input.subarray(p, p + n), pos);
          pos += n;
          p += n;
          const remain = size - n;
          this.lzma2InputPos = p;
          this.lzma2Pos = pos;
          this.lzma2StoreRemain = remain;
          if (remain > 0 || pos >= limit) {
            return false;
          }
          continue;
        }

        const unpackSize = ((control & 0x1F) << 16) + (((input[p] << 8) | input[p + 1]) + 1);
        p += 2;
        const packSize = ((input[p] << 8) | input[p + 1]) + 1;
        p += 2;
        const reset = (control >>> 5) & 0x03;
        if (reset >= 2) {
          this.setPropsByte(input[p++]);
        }
        if (reset >= 1) {
          this.resetState();
        }
        if (reset === 3) {
          this.rep0 = 0;
          this.rep1 = 0;
          this.rep2 = 0;
          this.rep3 = 0;
        }
        this.inPos = p;
        this.inEnd = p + packSize;
        this.rangeInit();
        this.lzma2InChunk = true;
        this.lzma2PackEnd = p + packSize;
        this.lzma2ChunkEnd = pos + unpackSize;
      }

      const chunkLimit = Math.min(this.lzma2ChunkEnd, limit);
      const written = this.decodeLoop(out, pos, chunkLimit);
      pos = pos + written;
      if (pos >= this.lzma2ChunkEnd) {
        this.lzma2InChunk = false;
        p = this.lzma2PackEnd;
      }
      this.lzma2InputPos = p;
      this.lzma2Pos = pos;
      if (pos >= limit) {
        return false;
      }
    }
    this.lzma2InputPos = p;
    this.lzma2Pos = pos;
    if (p >= input.length && !this.lzma2InChunk && this.lzma2StoreRemain === 0) {
      this.lzma2Ended = true;
      return true;
    }
    return false;
  }
}

/** 7z 中 LZMA 的属性（5 字节）解析 */
export class LzmaPropsInfo {
  lc: number = 3;
  lp: number = 0;
  pb: number = 2;
  dictSize: number = 0;

  static parse(props: Uint8Array): LzmaPropsInfo {
    const info = new LzmaPropsInfo();
    if (props.length >= 1) {
      const d = props[0];
      info.lc = d % 9;
      info.lp = Math.floor(d / 9) % 5;
      info.pb = Math.floor(d / 45);
    }
    if (props.length >= 5) {
      info.dictSize = (props[1] | (props[2] << 8) | (props[3] << 16) | (props[4] << 24)) >>> 0;
    }
    return info;
  }
}
