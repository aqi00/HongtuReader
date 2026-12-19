/**
 * Microsoft LIT crypto helpers: modified SHA-1 (mssha1) + D3DES key schedule.
 * Ported from calibre 9.20.0:
 *   calibre/ebooks/lit/mssha1.py
 *   calibre/utils/msdes/des.c + spr.h
 * Pure computation only (no IO / ArkUI dependency).
 */
import {
  SP1, SP2, SP3, SP4, SP5, SP6, SP7, SP8,
  BYTEBIT, BIGBYTE, PC1, TOTROT, PC2
} from './MsDesTables';

const MASK: number = 0xFFFFFFFF;

/** Microsoft's deliberately modified SHA-1. One-shot digest of concatenated parts. */
export class MsSha1 {
  private h0: number = 0x32107654;
  private h1: number = 0x23016745;
  private h2: number = 0xC4E680A2;
  private h3: number = 0xDC679823;
  private h4: number = 0xD0857A34;

  private static rotl(x: number, n: number): number {
    return (((x << n) | (x >>> (32 - n))) >>> 0);
  }

  private static f(t: number, b: number, c: number, d: number): number {
    // Microsoft replaced several rounds of the standard SHA-1 f() function.
    if (t === 6 || t === 42) {
      return (((b + c) >>> 0) ^ c) >>> 0;   // f6_42
    }
    if (t === 3 || t === 10 || t === 15 || t === 51) {
      return (b ^ c ^ d) >>> 0;             // f20_39
    }
    if (t === 26 || t === 68) {
      return ((b & (c ^ d)) ^ d) >>> 0;     // f0_19
    }
    if (t === 31) {
      return (((b | c) & d) | (b & c)) >>> 0; // f40_59
    }
    if (t < 20) {
      return ((b & (c ^ d)) ^ d) >>> 0;     // f0_19
    } else if (t < 40) {
      return (b ^ c ^ d) >>> 0;             // f20_39
    } else if (t < 60) {
      return (((b | c) & d) | (b & c)) >>> 0; // f40_59
    }
    return (b ^ c ^ d) >>> 0;               // f60_79
  }

  private static k(t: number): number {
    const q = Math.floor(t / 20);
    if (q === 0) return 0x5A827999;
    if (q === 1) return 0x6ED9EBA1;
    if (q === 2) return 0x8F1BBCDC;
    return 0xCA62C1D6;
  }

  private transform(w: number[]): void {
    for (let t = 16; t < 80; t++) {
      w[t] = MsSha1.rotl(w[t - 3] ^ w[t - 8] ^ w[t - 14] ^ w[t - 16], 1);
    }
    let a = this.h0;
    let b = this.h1;
    let c = this.h2;
    let d = this.h3;
    let e = this.h4;
    for (let t = 0; t < 80; t++) {
      const temp = (MsSha1.rotl(a, 5) + MsSha1.f(t, b, c, d) + e + w[t] + MsSha1.k(t)) >>> 0;
      e = d;
      d = c;
      c = MsSha1.rotl(b, 30);
      b = a;
      a = temp;
    }
    this.h0 = (this.h0 + a) >>> 0;
    this.h1 = (this.h1 + b) >>> 0;
    this.h2 = (this.h2 + c) >>> 0;
    this.h3 = (this.h3 + d) >>> 0;
    this.h4 = (this.h4 + e) >>> 0;
  }

  /** Digest the concatenation of `parts`. */
  digest(parts: Uint8Array[]): Uint8Array {
    let total = 0;
    for (let i = 0; i < parts.length; i++) {
      total += parts[i].length;
    }
    const index = total % 64;
    const padLen = index < 56 ? 56 - index : 120 - index;
    const msgLen = total + padLen + 8;
    const msg = new Uint8Array(msgLen);
    let pos = 0;
    for (let i = 0; i < parts.length; i++) {
      msg.set(parts[i], pos);
      pos += parts[i].length;
    }
    msg[pos] = 0x80;

    // calibre's mssha1.digest() snapshots the bit count *before* adding padding,
    // so the length field holds the original message bit length.
    const bitLen = total * 8;
    const high = Math.floor(bitLen / 4294967296) >>> 0;
    const low = bitLen >>> 0;
    msg[msgLen - 8] = (high >>> 24) & 0xFF;
    msg[msgLen - 7] = (high >>> 16) & 0xFF;
    msg[msgLen - 6] = (high >>> 8) & 0xFF;
    msg[msgLen - 5] = high & 0xFF;
    msg[msgLen - 4] = (low >>> 24) & 0xFF;
    msg[msgLen - 3] = (low >>> 16) & 0xFF;
    msg[msgLen - 2] = (low >>> 8) & 0xFF;
    msg[msgLen - 1] = low & 0xFF;

    for (let off = 0; off < msgLen; off += 64) {
      const w: number[] = new Array<number>(80);
      for (let i = 0; i < 16; i++) {
        const p = off + i * 4;
        w[i] = ((msg[p] << 24) | (msg[p + 1] << 16) | (msg[p + 2] << 8) | msg[p + 3]) >>> 0;
      }
      this.transform(w);
    }

    const out = new Uint8Array(20);
    const hs: number[] = [this.h0, this.h1, this.h2, this.h3, this.h4];
    for (let i = 0; i < 5; i++) {
      out[i * 4] = (hs[i] >>> 24) & 0xFF;
      out[i * 4 + 1] = (hs[i] >>> 16) & 0xFF;
      out[i * 4 + 2] = (hs[i] >>> 8) & 0xFF;
      out[i * 4 + 3] = hs[i] & 0xFF;
    }
    return out;
  }
}

/** D3DES V5.09 single-DES with Microsoft's reversed key schedule (DE1). */
export class MsDes {
  static readonly EN0: number = 0;
  static readonly DE1: number = 1;

  private kn: number[] = new Array<number>(32).fill(0);

  deskey(key: Uint8Array, edf: number): void {
    const pc1m: number[] = new Array<number>(56).fill(0);
    const pcr: number[] = new Array<number>(56).fill(0);
    const knRaw: number[] = new Array<number>(32).fill(0);
    for (let j = 0; j < 56; j++) {
      const l = PC1[j];
      const m = l & 7;
      pc1m[j] = (key[l >> 3] & BYTEBIT[m]) !== 0 ? 1 : 0;
    }
    for (let i = 0; i < 16; i++) {
      const m = edf === MsDes.DE1 ? (15 - i) * 2 : i * 2;
      const n = m + 1;
      knRaw[m] = 0;
      knRaw[n] = 0;
      for (let j = 0; j < 28; j++) {
        const l = j + TOTROT[i];
        pcr[j] = l < 28 ? pc1m[l] : pc1m[l - 28];
      }
      for (let j = 28; j < 56; j++) {
        const l = j + TOTROT[i];
        pcr[j] = l < 56 ? pc1m[l] : pc1m[l - 28];
      }
      for (let j = 0; j < 24; j++) {
        if (pcr[PC2[j]] !== 0) knRaw[m] = (knRaw[m] | BIGBYTE[j]) >>> 0;
        if (pcr[PC2[j + 24]] !== 0) knRaw[n] = (knRaw[n] | BIGBYTE[j]) >>> 0;
      }
    }
    // cookey(): convert to the "cooked" key schedule used by desfunc
    const dough: number[] = new Array<number>(32).fill(0);
    let raw1 = 0;
    for (let i = 0; i < 16; i++) {
      const raw0 = knRaw[raw1];
      const raw1v = knRaw[raw1 + 1];
      raw1 += 2;
      let cook = ((raw0 & 0x00FC0000) << 6) >>> 0;
      cook = (cook | ((raw0 & 0x00000FC0) << 10)) >>> 0;
      cook = (cook | ((raw1v & 0x00FC0000) >>> 10)) >>> 0;
      cook = (cook | ((raw1v & 0x00000FC0) >>> 6)) >>> 0;
      dough[i * 2] = cook >>> 0;
      cook = ((raw0 & 0x0003F000) << 12) >>> 0;
      cook = (cook | ((raw0 & 0x0000003F) << 16)) >>> 0;
      cook = (cook | ((raw1v & 0x0003F000) >>> 4)) >>> 0;
      cook = (cook | (raw1v & 0x0000003F)) >>> 0;
      dough[i * 2 + 1] = cook >>> 0;
    }
    this.kn = dough;
  }

  /** Encrypt/decrypt every 8-byte block in-place-equivalent (returns a new buffer). */
  des(data: Uint8Array): Uint8Array {
    const out = new Uint8Array(data.length);
    for (let off = 0; off + 7 < data.length; off += 8) {
      let left = ((data[off] << 24) | (data[off + 1] << 16) |
        (data[off + 2] << 8) | data[off + 3]) >>> 0;
      let right = ((data[off + 4] << 24) | (data[off + 5] << 16) |
        (data[off + 6] << 8) | data[off + 7]) >>> 0;

      // initial permutation
      let work = (((left >>> 4) ^ right) & 0x0F0F0F0F) >>> 0;
      right = (right ^ work) >>> 0;
      left = (left ^ ((work << 4) >>> 0)) >>> 0;
      work = (((left >>> 16) ^ right) & 0x0000FFFF) >>> 0;
      right = (right ^ work) >>> 0;
      left = (left ^ ((work << 16) >>> 0)) >>> 0;
      work = (((right >>> 2) ^ left) & 0x33333333) >>> 0;
      left = (left ^ work) >>> 0;
      right = (right ^ ((work << 2) >>> 0)) >>> 0;
      work = (((right >>> 8) ^ left) & 0x00FF00FF) >>> 0;
      left = (left ^ work) >>> 0;
      right = (right ^ ((work << 8) >>> 0)) >>> 0;
      right = (((right << 1) | (right >>> 31)) & MASK) >>> 0;
      work = ((left ^ right) & 0xAAAAAAAA) >>> 0;
      left = (left ^ work) >>> 0;
      right = (right ^ work) >>> 0;
      left = (((left << 1) | (left >>> 31)) & MASK) >>> 0;

      let ki = 0;
      let fval: number;
      for (let round = 0; round < 8; round++) {
        work = (((right << 28) | (right >>> 4)) ^ this.kn[ki++]) >>> 0;
        fval = SP1[(work >>> 24) & 0x3F] | SP3[(work >>> 16) & 0x3F] |
          SP5[(work >>> 8) & 0x3F] | SP7[work & 0x3F];
        work = (right ^ this.kn[ki++]) >>> 0;
        fval = (fval | SP2[(work >>> 24) & 0x3F] | SP4[(work >>> 16) & 0x3F] |
          SP6[(work >>> 8) & 0x3F] | SP8[work & 0x3F]) >>> 0;
        left = (left ^ fval) >>> 0;

        work = (((left << 28) | (left >>> 4)) ^ this.kn[ki++]) >>> 0;
        fval = SP1[(work >>> 24) & 0x3F] | SP3[(work >>> 16) & 0x3F] |
          SP5[(work >>> 8) & 0x3F] | SP7[work & 0x3F];
        work = (left ^ this.kn[ki++]) >>> 0;
        fval = (fval | SP2[(work >>> 24) & 0x3F] | SP4[(work >>> 16) & 0x3F] |
          SP6[(work >>> 8) & 0x3F] | SP8[work & 0x3F]) >>> 0;
        right = (right ^ fval) >>> 0;
      }

      // final permutation (note: output halves are swapped)
      right = (((right << 31) | (right >>> 1)) & MASK) >>> 0;
      work = ((left ^ right) & 0xAAAAAAAA) >>> 0;
      left = (left ^ work) >>> 0;
      right = (right ^ work) >>> 0;
      left = (((left << 31) | (left >>> 1)) & MASK) >>> 0;
      work = (((left >>> 8) ^ right) & 0x00FF00FF) >>> 0;
      right = (right ^ work) >>> 0;
      left = (left ^ ((work << 8) >>> 0)) >>> 0;
      work = (((left >>> 2) ^ right) & 0x33333333) >>> 0;
      right = (right ^ work) >>> 0;
      left = (left ^ ((work << 2) >>> 0)) >>> 0;
      work = (((right >>> 16) ^ left) & 0x0000FFFF) >>> 0;
      left = (left ^ work) >>> 0;
      right = (right ^ ((work << 16) >>> 0)) >>> 0;
      work = (((right >>> 4) ^ left) & 0x0F0F0F0F) >>> 0;
      left = (left ^ work) >>> 0;
      right = (right ^ ((work << 4) >>> 0)) >>> 0;

      out[off] = (right >>> 24) & 0xFF;
      out[off + 1] = (right >>> 16) & 0xFF;
      out[off + 2] = (right >>> 8) & 0xFF;
      out[off + 3] = right & 0xFF;
      out[off + 4] = (left >>> 24) & 0xFF;
      out[off + 5] = (left >>> 16) & 0xFF;
      out[off + 6] = (left >>> 8) & 0xFF;
      out[off + 7] = left & 0xFF;
    }
    return out;
  }
}
