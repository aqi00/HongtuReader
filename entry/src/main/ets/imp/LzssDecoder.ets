/**
 * IMP 电子书正文 LZSS 解压器。
 *
 * 移植自 EBook::Tools::LZSS (Zed Pobre, GPLv2)，其设计源自
 * Michael Dipperstein 的 LZSS C 参考实现。
 *
 * 位流格式（MSB first）：
 *   每个编码单元以 1 bit 标志位开头：
 *     1 = 未编码字面量，后跟 8 bit 原始字节；
 *     0 = 编码匹配，后跟 offsetBits 位窗口偏移 + lengthBits 位长度，
 *         实际匹配长度 = length + 3 (MAX_UNCODED + 1)。
 *   滑动窗口大小 1 << offsetBits，初始全部填空格 0x20，写入起点 windowStart = 1。
 */
export class LzssDecoder {
  private static readonly MAX_UNCODED: number = 2;

  /** 解压 DATA.FRK 资源；失败时抛出异常。 */
  static uncompress(data: Uint8Array, lengthBits: number, offsetBits: number, windowStart: number = 1): Uint8Array {
    if (offsetBits < 2 || lengthBits < 1 || offsetBits + lengthBits > 32) {
      throw new Error('invalid LZSS bit lengths: offset=' + offsetBits + ', length=' + lengthBits);
    }
    if (data.length === 0) {
      return new Uint8Array(0);
    }

    const windowSize: number = 1 << offsetBits;
    const window: Uint8Array = new Uint8Array(windowSize);
    window.fill(0x20);
    let windowPos: number = windowStart % windowSize;
    const totalBits: number = data.length * 8;
    let bitPos: number = 0;
    const maxMatchLen: number = (1 << lengthBits) + LzssDecoder.MAX_UNCODED;

    // 最坏情况：每个编码单元 1+offsetBits+lengthBits 位输出最多 maxMatchLen 字节，
    // 展开倍率 < 5，预留 8 倍足够；同时支持动态扩容以防异常位宽。
    let out: Uint8Array = new Uint8Array(data.length * 8 + 64);
    let outLen: number = 0;

    const ensureCapacity = (need: number): void => {
      if (outLen + need <= out.length) {
        return;
      }
      let newSize: number = out.length * 2;
      while (newSize < outLen + need) {
        newSize *= 2;
      }
      const bigger: Uint8Array = new Uint8Array(newSize);
      bigger.set(out.subarray(0, outLen));
      out = bigger;
    };

    const readBits = (n: number): number => {
      let v: number = 0;
      for (let i: number = 0; i < n; i++) {
        if (bitPos >= totalBits) {
          return -1;
        }
        const byte: number = data[bitPos >> 3];
        v = (v << 1) | ((byte >> (7 - (bitPos & 7))) & 1);
        bitPos++;
      }
      return v;
    };

    // 与 EBook::Tools::LZSS 一致，不足 8 bit 时停止解码
    while (bitPos + 8 <= totalBits) {
      const flag: number = readBits(1);
      if (flag === 1) {
        const b: number = readBits(8);
        if (b < 0) {
          break;
        }
        const ch: number = b & 0xff;
        ensureCapacity(1);
        out[outLen++] = ch;
        window[windowPos] = ch;
        windowPos = (windowPos + 1) % windowSize;
      } else {
        const off: number = readBits(offsetBits);
        const ln: number = readBits(lengthBits);
        if (off < 0 || ln < 0) {
          break;
        }
        if (off === 0 && ln === 0) {
          break;
        }
        if (off >= windowSize) {
          break;
        }
        const count: number = ln + LzssDecoder.MAX_UNCODED + 1;
        if (count > maxMatchLen) {
          break;
        }
        ensureCapacity(count);
        for (let k: number = 0; k < count; k++) {
          const ch: number = window[(off + k) % windowSize];
          out[outLen++] = ch;
          window[windowPos] = ch;
          windowPos = (windowPos + 1) % windowSize;
        }
      }
    }

    return out.subarray(0, outLen);
  }
}
