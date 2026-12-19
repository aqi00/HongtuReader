/**
 * LZX decompressor for Microsoft LIT / CHM streams.
 * Direct ArkTS port of libmspack's lzxd.c as shipped with calibre 9.20.0
 * (calibre/utils/lzx/lzxd.c, LGPL 2.1), using the exact invocation pattern of
 * calibre_extensions.lzx: every decompress() call creates a fresh stream.
 *
 * Pure computation only: no IO / ArkUI dependency, unit-testable in Node.
 */

const FRAME_SIZE: number = 32768;
const NUM_CHARS: number = 256;
const MIN_MATCH: number = 2;
const NUM_PRIMARY_LENGTHS: number = 7;
const NUM_SECONDARY_LENGTHS: number = 249;
const BLOCK_INVALID: number = 0;
const BLOCK_VERBATIM: number = 1;
const BLOCK_ALIGNED: number = 2;
const BLOCK_UNCOMPRESSED: number = 3;

const PRETREE_MAX: number = 20;
const PRETREE_BITS: number = 6;
const MAINTREE_MAX: number = NUM_CHARS + 50 * 8;   // 656
const MAINTREE_BITS: number = 12;
const LENGTH_MAX: number = NUM_SECONDARY_LENGTHS + 1; // 250
const LENGTH_BITS: number = 12;
const ALIGNED_MAX: number = 8;
const ALIGNED_BITS: number = 7;

const INBUF_SIZE: number = 4096;

export class LzxDecoder {
  private input: Uint8Array;
  private inputPos: number = 0;
  private windowBits: number;
  private windowSize: number;
  private window: Uint8Array;
  private windowPosn: number = 0;
  private framePosn: number = 0;
  private frame: number = 0;

  private length: number;          // total decompressed length
  private offset: number = 0;      // bytes written so far
  private output: Uint8Array;
  private outPos: number = 0;

  private inbuf: Uint8Array = new Uint8Array(INBUF_SIZE + 4);
  private iPtr: number = 0;
  private iEnd: number = 0;
  private inputEnd: boolean = false;

  private bitBuffer: number = 0;
  private bitsLeft: number = 0;
  private error: boolean = false;

  private r0: number = 1;
  private r1: number = 1;
  private r2: number = 1;
  private headerRead: boolean = false;
  private blockRemaining: number = 0;
  private blockLength: number = 0;
  private blockType: number = BLOCK_INVALID;
  private intelStarted: boolean = false;
  private intelFilesize: number = 0;
  private intelCurpos: number = 0;
  private posnSlots: number = 0;

  private pretreeLen: Uint8Array = new Uint8Array(PRETREE_MAX + 64);
  private maintreeLen: Uint8Array = new Uint8Array(MAINTREE_MAX + 64);
  private lengthLen: Uint8Array = new Uint8Array(LENGTH_MAX + 64);
  private alignedLen: Uint8Array = new Uint8Array(ALIGNED_MAX + 64);
  private pretreeTable: Uint16Array = new Uint16Array((1 << PRETREE_BITS) + PRETREE_MAX * 2);
  private maintreeTable: Uint16Array = new Uint16Array((1 << MAINTREE_BITS) + MAINTREE_MAX * 2);
  private lengthTable: Uint16Array = new Uint16Array((1 << LENGTH_BITS) + LENGTH_MAX * 2);
  private alignedTable: Uint16Array = new Uint16Array((1 << ALIGNED_BITS) + ALIGNED_MAX * 2);
  private e8Buf: Uint8Array = new Uint8Array(FRAME_SIZE);

  private static positionBase: number[] = new Array<number>(51).fill(0);
  private static extraBits: number[] = new Array<number>(51).fill(0);
  private static staticsReady: boolean = false;

  private constructor(data: Uint8Array, outLen: number, windowBits: number) {
    if (windowBits < 15 || windowBits > 21) {
      throw new Error('Invalid LZX window size: ' + windowBits);
    }
    LzxDecoder.initStatics();
    this.input = data;
    this.windowBits = windowBits;
    this.windowSize = 1 << windowBits;
    this.window = new Uint8Array(this.windowSize);
    this.length = outLen;
    this.output = new Uint8Array(outLen);
    this.posnSlots = windowBits === 21 ? 50 : (windowBits === 20 ? 42 : (windowBits << 1));
    this.resetState();
  }

  /** Decompress `data` into exactly `outLen` bytes using an LZX window of `windowBits`. */
  static decompress(data: Uint8Array, outLen: number, windowBits: number): Uint8Array {
    if (outLen <= 0) {
      return new Uint8Array(0);
    }
    const decoder = new LzxDecoder(data, outLen, windowBits);
    return decoder.run();
  }

  private static initStatics(): void {
    if (LzxDecoder.staticsReady) {
      return;
    }
    let j = 0;
    for (let i = 0; i < 50; i += 2) {
      LzxDecoder.extraBits[i] = j;
      LzxDecoder.extraBits[i + 1] = j;
      if (i !== 0 && j < 17) {
        j++;
      }
    }
    LzxDecoder.extraBits[50] = 17;
    j = 0;
    for (let i = 0; i < 51; i++) {
      LzxDecoder.positionBase[i] = j;
      j += 1 << LzxDecoder.extraBits[i];
    }
    LzxDecoder.staticsReady = true;
  }

  private resetState(): void {
    this.r0 = 1;
    this.r1 = 1;
    this.r2 = 1;
    this.headerRead = false;
    this.blockRemaining = 0;
    this.blockType = BLOCK_INVALID;
    this.maintreeLen.fill(0);
    this.lengthLen.fill(0);
  }

  // ---------- bitstream ----------

  private readInput(): boolean {
    if (this.inputPos >= this.input.length) {
      if (this.inputEnd) {
        return true;
      }
      this.inputEnd = true;
      this.inbuf[0] = 0;
      this.inbuf[1] = 0;
      this.iPtr = 0;
      this.iEnd = 2;
      return false;
    }
    const n = Math.min(INBUF_SIZE, this.input.length - this.inputPos);
    for (let i = 0; i < n; i++) {
      this.inbuf[i] = this.input[this.inputPos + i];
    }
    this.inputPos += n;
    this.iPtr = 0;
    this.iEnd = n;
    return false;
  }

  private ensureBits(nbits: number): void {
    while (this.bitsLeft < nbits) {
      if (this.iPtr >= this.iEnd) {
        if (this.readInput()) {
          this.error = true;
          return;
        }
      }
      const word = ((this.inbuf[this.iPtr + 1] << 8) | this.inbuf[this.iPtr]) & 0xFFFF;
      this.bitBuffer = (this.bitBuffer | (word << (32 - 16 - this.bitsLeft))) >>> 0;
      this.bitsLeft += 16;
      this.iPtr += 2;
    }
  }

  private peekBits(nbits: number): number {
    if (nbits === 0) {
      return 0;
    }
    return (this.bitBuffer >>> (32 - nbits)) & ((1 << nbits) - 1);
  }

  private removeBits(nbits: number): void {
    this.bitBuffer = (this.bitBuffer << nbits) >>> 0;
    this.bitsLeft -= nbits;
  }

  private readBits(nbits: number): number {
    this.ensureBits(nbits);
    if (this.error) {
      return 0;
    }
    const val = this.peekBits(nbits);
    this.removeBits(nbits);
    return val;
  }

  // ---------- huffman ----------

  private makeDecodeTable(nsyms: number, nbits: number,
    length: Uint8Array, table: Uint16Array): boolean {
    let pos = 0;
    let tableMask = 1 << nbits;
    let bitMask = tableMask >> 1;
    let nextSymbol = bitMask;

    for (let bitNum = 1; bitNum <= nbits; bitNum++) {
      for (let sym = 0; sym < nsyms; sym++) {
        if (length[sym] !== bitNum) {
          continue;
        }
        const leaf = pos;
        pos += bitMask;
        if (pos > tableMask) {
          return true;
        }
        for (let fill = bitMask; fill-- > 0;) {
          table[leaf + fill] = sym;
        }
      }
      bitMask >>= 1;
    }
    if (pos === tableMask) {
      return false;
    }
    for (let sym = pos; sym < tableMask; sym++) {
      table[sym] = 0xFFFF;
    }

    pos <<= 16;
    tableMask <<= 16;
    bitMask = 1 << 15;
    for (let bitNum = nbits + 1; bitNum <= 16; bitNum++) {
      for (let sym = 0; sym < nsyms; sym++) {
        if (length[sym] !== bitNum) {
          continue;
        }
        let leaf = pos >> 16;
        for (let fill = 0; fill < bitNum - nbits; fill++) {
          if (table[leaf] === 0xFFFF) {
            table[nextSymbol << 1] = 0xFFFF;
            table[(nextSymbol << 1) + 1] = 0xFFFF;
            table[leaf] = nextSymbol++;
          }
          leaf = table[leaf] << 1;
          if (((pos >> (15 - fill)) & 1) !== 0) {
            leaf++;
          }
        }
        table[leaf] = sym;
        pos += bitMask;
        if (pos > tableMask) {
          return true;
        }
      }
      bitMask >>= 1;
    }
    if (pos === tableMask) {
      return false;
    }
    for (let sym = 0; sym < nsyms; sym++) {
      if (length[sym] !== 0) {
        return true;
      }
    }
    return false;
  }

  private readHuffSym(maxSyms: number, tableBits: number,
    table: Uint16Array, lens: Uint8Array): number {
    this.ensureBits(16);
    if (this.error) {
      return 0;
    }
    let sym = table[this.peekBits(tableBits)];
    if (sym >= maxSyms) {
      let idx = 1 << (32 - tableBits);
      do {
        idx >>= 1;
        if (idx === 0) {
          this.error = true;
          return 0;
        }
        sym = (sym << 1) & 0xFFFF;
        if ((this.bitBuffer & idx) !== 0) {
          sym |= 1;
        }
        sym = table[sym];
      } while (sym >= maxSyms);
    }
    this.removeBits(lens[sym]);
    return sym;
  }

  private readLens(lens: Uint8Array, first: number, last: number): boolean {
    for (let x = 0; x < 20; x++) {
      this.pretreeLen[x] = this.readBits(4);
    }
    if (this.makeDecodeTable(PRETREE_MAX, PRETREE_BITS, this.pretreeLen, this.pretreeTable)) {
      return true;
    }
    let x = first;
    while (x < last) {
      let z = this.readHuffSym(PRETREE_MAX, PRETREE_BITS, this.pretreeTable, this.pretreeLen);
      if (this.error) {
        return true;
      }
      if (z === 17) {
        const y = this.readBits(4) + 4;
        for (let k = 0; k < y; k++) lens[x++] = 0;
      } else if (z === 18) {
        const y = this.readBits(5) + 20;
        for (let k = 0; k < y; k++) lens[x++] = 0;
      } else if (z === 19) {
        const y = this.readBits(1) + 4;
        const z2 = this.readHuffSym(PRETREE_MAX, PRETREE_BITS, this.pretreeTable, this.pretreeLen);
        z = lens[x] - z2;
        if (z < 0) z += 17;
        for (let k = 0; k < y; k++) lens[x++] = z;
      } else {
        z = lens[x] - z;
        if (z < 0) z += 17;
        lens[x++] = z;
      }
      if (this.error) {
        return true;
      }
    }
    return false;
  }

  // ---------- main decode ----------

  private run(): Uint8Array {
    // calibre's C extension calls lzxd_decompress(stream, outlen) once, so the
    // frame count is derived from the full requested output length.
    const endFrame = Math.floor((this.offset + this.length) / FRAME_SIZE) + 1;

    while (this.frame < endFrame) {
      if (this.error) {
        throw new Error('LZX decompression failed');
      }
      if (!this.headerRead) {
        const hasSize = this.readBits(1);
        if (hasSize !== 0) {
          const hi = this.readBits(16);
          const lo = this.readBits(16);
          this.intelFilesize = (((hi << 16) | lo) >>> 0) | 0;
        } else {
          this.intelFilesize = 0;
        }
        this.headerRead = true;
      }

      let frameSize = FRAME_SIZE;
      if (this.length > 0 && (this.length - this.offset) < frameSize) {
        frameSize = this.length - this.offset;
      }
      let bytesTodo = this.framePosn + frameSize - this.windowPosn;

      while (bytesTodo > 0) {
        if (this.blockRemaining === 0) {
          if (this.blockType === BLOCK_UNCOMPRESSED && (this.blockLength & 1) !== 0) {
            this.ensureBits(16);
            if (this.bitsLeft > 16) {
              this.iPtr -= 2;
            }
            this.bitsLeft = 0;
            this.bitBuffer = 0;
          }
          this.blockType = this.readBits(3);
          const hi = this.readBits(16);
          const lo = this.readBits(8);
          this.blockLength = ((hi << 8) | lo) >>> 0;
          this.blockRemaining = this.blockLength;

          if (this.blockType === BLOCK_ALIGNED) {
            for (let i = 0; i < 8; i++) {
              this.alignedLen[i] = this.readBits(3);
            }
            if (this.makeDecodeTable(ALIGNED_MAX, ALIGNED_BITS, this.alignedLen, this.alignedTable)) {
              this.error = true;
            }
          }
          if (this.blockType === BLOCK_ALIGNED || this.blockType === BLOCK_VERBATIM) {
            if (this.readLens(this.maintreeLen, 0, 256) ||
              this.readLens(this.maintreeLen, 256, NUM_CHARS + (this.posnSlots << 3))) {
              this.error = true;
            }
            if (this.makeDecodeTable(MAINTREE_MAX, MAINTREE_BITS, this.maintreeLen, this.maintreeTable)) {
              this.error = true;
            }
            if (this.maintreeLen[0xE8] !== 0) {
              this.intelStarted = true;
            }
            if (this.readLens(this.lengthLen, 0, NUM_SECONDARY_LENGTHS) ||
              this.makeDecodeTable(LENGTH_MAX, LENGTH_BITS, this.lengthLen, this.lengthTable)) {
              this.error = true;
            }
          } else if (this.blockType === BLOCK_UNCOMPRESSED) {
            this.intelStarted = true;
            this.ensureBits(16);
            if (this.bitsLeft > 16) {
              this.iPtr -= 2;
            }
            this.bitsLeft = 0;
            this.bitBuffer = 0;
            const buf = new Uint8Array(12);
            for (let i = 0; i < 12; i++) {
              if (this.iPtr === this.iEnd) {
                if (this.readInput()) {
                  this.error = true;
                  break;
                }
              }
              buf[i] = this.inbuf[this.iPtr++];
            }
            this.r0 = LitRead.u32le(buf, 0);
            this.r1 = LitRead.u32le(buf, 4);
            this.r2 = LitRead.u32le(buf, 8);
          } else {
            this.error = true;
          }
          if (this.error) {
            throw new Error('LZX decompression failed (bad block)');
          }
        }

        let thisRun = this.blockRemaining;
        if (thisRun > bytesTodo) {
          thisRun = bytesTodo;
        }
        bytesTodo -= thisRun;
        this.blockRemaining -= thisRun;

        if (this.blockType === BLOCK_VERBATIM || this.blockType === BLOCK_ALIGNED) {
          this.decodeHuffmanRun(thisRun, this.blockType === BLOCK_ALIGNED);
        } else if (this.blockType === BLOCK_UNCOMPRESSED) {
          let dest = this.windowPosn;
          this.windowPosn += thisRun;
          while (thisRun > 0) {
            let available = this.iEnd - this.iPtr;
            if (available === 0) {
              if (this.readInput()) {
                this.error = true;
                break;
              }
              continue;
            }
            if (available > thisRun) {
              available = thisRun;
            }
            for (let i = 0; i < available; i++) {
              this.window[dest++] = this.inbuf[this.iPtr++];
            }
            thisRun -= available;
          }
        } else {
          this.error = true;
        }
        if (this.error) {
          throw new Error('LZX decompression failed (block data)');
        }
        if (thisRun < 0) {
          if (-thisRun > this.blockRemaining) {
            throw new Error('LZX decompression failed (overrun)');
          }
          this.blockRemaining -= -thisRun;
        }
      }

      // Re-align the input bitstream at the frame boundary.
      if (this.bitsLeft > 0) {
        this.ensureBits(16);
      }
      if ((this.bitsLeft & 15) !== 0) {
        this.removeBits(this.bitsLeft & 15);
      }

      let src = this.window;
      let srcOff = this.framePosn;
      if (this.intelStarted && this.intelFilesize !== 0 &&
          this.frame <= 32768 && frameSize > 10) {
        let curpos = this.intelCurpos;
        for (let i = 0; i < frameSize; i++) {
          this.e8Buf[i] = this.window[this.framePosn + i];
        }
        const dataend = frameSize - 10;
        let p = 0;
        while (p < dataend) {
          if (this.e8Buf[p++] !== 0xE8) {
            curpos++;
            continue;
          }
          let absOff = LitRead.u32le(this.e8Buf, p) | 0;
          if (absOff >= -curpos && absOff < this.intelFilesize) {
            const relOff = absOff >= 0 ? absOff - curpos : absOff + this.intelFilesize;
            this.e8Buf[p] = relOff & 0xFF;
            this.e8Buf[p + 1] = (relOff >>> 8) & 0xFF;
            this.e8Buf[p + 2] = (relOff >>> 16) & 0xFF;
            this.e8Buf[p + 3] = (relOff >>> 24) & 0xFF;
          }
          p += 4;
          curpos += 5;
        }
        this.intelCurpos += frameSize;
        src = this.e8Buf;
        srcOff = 0;
      } else {
        if (this.intelFilesize !== 0) {
          this.intelCurpos += frameSize;
        }
      }

      const n = Math.min(this.length - this.outPos, frameSize);
      for (let i = 0; i < n; i++) {
        this.output[this.outPos + i] = src[srcOff + i];
      }
      this.outPos += n;
      this.offset += n;

      this.framePosn += frameSize;
      this.frame++;
      if (this.windowPosn === this.windowSize) {
        this.windowPosn = 0;
      }
      if (this.framePosn === this.windowSize) {
        this.framePosn = 0;
      }
    }
    return this.output;
  }

  private decodeHuffmanRun(runLength: number, aligned: boolean): void {
    let thisRun = runLength;
    while (thisRun > 0) {
      let mainElement = this.readHuffSym(MAINTREE_MAX, MAINTREE_BITS,
        this.maintreeTable, this.maintreeLen);
      if (this.error) {
        return;
      }
      if (mainElement < NUM_CHARS) {
        this.window[this.windowPosn++] = mainElement;
        thisRun--;
        continue;
      }
      mainElement -= NUM_CHARS;

      let matchLength = mainElement & NUM_PRIMARY_LENGTHS;
      if (matchLength === NUM_PRIMARY_LENGTHS) {
        const footer = this.readHuffSym(LENGTH_MAX, LENGTH_BITS, this.lengthTable, this.lengthLen);
        matchLength += footer;
      }
      matchLength += MIN_MATCH;

      let matchOffset = mainElement >>> 3;
      if (matchOffset === 0) {
        matchOffset = this.r0;
      } else if (matchOffset === 1) {
        matchOffset = this.r1;
        this.r1 = this.r0;
        this.r0 = matchOffset;
      } else if (matchOffset === 2) {
        matchOffset = this.r2;
        this.r2 = this.r0;
        this.r0 = matchOffset;
      } else if (matchOffset === 3) {
        matchOffset = 1;
        this.r2 = this.r1;
        this.r1 = this.r0;
        this.r0 = matchOffset;
      } else {
        const extra = LzxDecoder.extraBits[matchOffset];
        matchOffset = LzxDecoder.positionBase[matchOffset] - 2;
        if (!aligned) {
          const verbatim = this.readBits(extra);
          matchOffset += verbatim;
        } else if (extra > 3) {
          const verbatim = this.readBits(extra - 3);
          matchOffset += (verbatim << 3);
          matchOffset += this.readHuffSym(ALIGNED_MAX, ALIGNED_BITS, this.alignedTable, this.alignedLen);
        } else if (extra === 3) {
          matchOffset += this.readHuffSym(ALIGNED_MAX, ALIGNED_BITS, this.alignedTable, this.alignedLen);
        } else if (extra > 0) {
          matchOffset += this.readBits(extra);
        } else {
          matchOffset = 1;
        }
        this.r2 = this.r1;
        this.r1 = this.r0;
        this.r0 = matchOffset;
      }
      if (this.error) {
        return;
      }
      if (this.windowPosn + matchLength > this.windowSize || matchOffset <= 0) {
        this.error = true;
        return;
      }

      let dest = this.windowPosn;
      let count = matchLength;
      if (matchOffset > this.windowPosn) {
        let j = matchOffset - this.windowPosn;
        if (j > this.windowSize) {
          this.error = true;
          return;
        }
        let src = this.windowSize - j;
        if (j < count) {
          count -= j;
          while (j-- > 0) {
            this.window[dest++] = this.window[src++];
          }
          src = 0;
        }
        while (count-- > 0) {
          this.window[dest++] = this.window[src++];
        }
      } else {
        let src = dest - matchOffset;
        while (count-- > 0) {
          this.window[dest++] = this.window[src++];
        }
      }
      this.windowPosn += matchLength;
      thisRun -= matchLength;
    }
  }
}

/** Tiny little-endian reader shared by the LZX core. */
class LitRead {
  static u32le(b: Uint8Array, p: number): number {
    return ((b[p] | (b[p + 1] << 8) | (b[p + 2] << 16) | (b[p + 3] << 24)) >>> 0);
  }
}
