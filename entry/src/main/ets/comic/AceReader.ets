/*
 * ACE container and LZ77 decompression adapted from acefile 0.6.14.
 * Copyright (C) 2017-2026, Daniel Roethlisberger <daniel@roe.ch>
 * All rights reserved.
 *
 * Redistribution and use in source and binary forms, with or without
 * modification, are permitted provided that the following conditions
 * are met:
 * 1. Redistributions of source code must retain the above copyright
 *    notice, this list of conditions, and the following disclaimer.
 * 2. Redistributions in binary form must reproduce the above copyright
 *    notice, this list of conditions and the following disclaimer in the
 *    documentation and/or other materials provided with the distribution.
 *
 * THIS SOFTWARE IS PROVIDED BY THE AUTHOR ``AS IS'' AND ANY EXPRESS OR
 * IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE IMPLIED WARRANTIES
 * OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE ARE DISCLAIMED.
 * IN NO EVENT SHALL THE AUTHOR BE LIABLE FOR ANY DIRECT, INDIRECT,
 * INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT
 * NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE,
 * DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY
 * THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT
 * (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE OF
 * THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
 */

import { ArchiveEntry, ArchiveReader } from './Archive';
import { Crc32 } from './Crc32';
import { Utf8 } from './Utf8';

class AceEntry extends ArchiveEntry {
  index: number = 0;
  params: number = 0;
  attributes: number = 0;
  flags: number = 0;

  constructor(index: number, name: string, size: number, packedSize: number, method: number,
    offset: number, params: number, attributes: number, flags: number) {
    super(name, size, packedSize, method, offset);
    this.index = index;
    this.params = params;
    this.attributes = attributes;
    this.flags = flags;
  }
}

/** ACE 使用 32 位小端字节交换、字内高位先读的位流。 */
class AceBitStream {
  private words: Uint32Array;
  private bitPos: number = 0;
  private totalBits: number;

  constructor(data: Uint8Array) {
    if (data.length % 4 !== 0) {
      throw new Error('ACE 压缩数据未按 32 位对齐');
    }
    this.words = new Uint32Array(data.length / 4);
    for (let i = 0; i < this.words.length; i++) {
      const p = i * 4;
      this.words[i] = (data[p] | (data[p + 1] << 8) | (data[p + 2] << 16)
        | (data[p + 3] << 24)) >>> 0;
    }
    this.totalBits = this.words.length * 32;
  }

  peekBits(count: number): number {
    if (count < 0 || count > 32) {
      throw new Error('ACE 位流读取宽度无效');
    }
    if (this.bitPos + count > this.totalBits + 31) {
      throw new Error('ACE 压缩数据意外结束');
    }
    let value = 0;
    for (let i = 0; i < count; i++) {
      const p = this.bitPos + i;
      let bit = 0;
      if (p < this.totalBits) {
        const word = this.words[Math.floor(p / 32)];
        bit = (word >>> (31 - (p % 32))) & 1;
      }
      value = value * 2 + bit;
    }
    return value;
  }

  skipBits(count: number): void {
    if (count < 0 || this.bitPos + count > this.totalBits + 31) {
      throw new Error('ACE 压缩数据意外结束');
    }
    this.bitPos += count;
  }

  readBits(count: number): number {
    const value = this.peekBits(count);
    this.skipBits(count);
    return value;
  }

  readKnownWidthUint(bits: number): number {
    if (bits < 2) {
      return bits;
    }
    const remaining = bits - 1;
    return this.readBits(remaining) + Math.pow(2, remaining);
  }
}

class AceHuffmanTree {
  codes: number[];
  widths: number[];
  maxWidth: number;

  constructor(codes: number[], widths: number[], maxWidth: number) {
    this.codes = codes;
    this.widths = widths;
    this.maxWidth = maxWidth;
  }

  readSymbol(bs: AceBitStream): number {
    const code = bs.peekBits(this.maxWidth);
    if (code >= this.codes.length) {
      throw new Error('ACE Huffman 编码越界');
    }
    const symbol = this.codes[code];
    const width = this.widths[symbol];
    if (width <= 0) {
      throw new Error('ACE Huffman 编码无效');
    }
    bs.skipBits(width);
    return symbol;
  }
}

class AceHuffman {
  private static swap(list: number[], a: number, b: number): void {
    const value = list[a];
    list[a] = list[b];
    list[b] = value;
  }

  /** ACE 的树重建依赖该非稳定快排的具体交换顺序。 */
  private static sortRange(keys: number[], values: number[], left: number, right: number): void {
    let newLeft = left;
    let newRight = right;
    const pivot = keys[right];
    for (;;) {
      while (keys[newLeft] > pivot) {
        newLeft++;
      }
      while (keys[newRight] < pivot) {
        newRight--;
      }
      if (newLeft <= newRight) {
        AceHuffman.swap(keys, newLeft, newRight);
        AceHuffman.swap(values, newLeft, newRight);
        newLeft++;
        newRight--;
      }
      if (newLeft >= newRight) {
        break;
      }
    }
    if (left < newRight) {
      if (left < newRight - 1) {
        AceHuffman.sortRange(keys, values, left, newRight);
      } else if (keys[left] < keys[newRight]) {
        AceHuffman.swap(keys, left, newRight);
        AceHuffman.swap(values, left, newRight);
      }
    }
    if (right > newLeft) {
      if (newLeft < right - 1) {
        AceHuffman.sortRange(keys, values, newLeft, right);
      } else if (keys[newLeft] < keys[right]) {
        AceHuffman.swap(keys, newLeft, right);
        AceHuffman.swap(values, newLeft, right);
      }
    }
  }

  static makeTree(widths: number[], maxWidth: number): AceHuffmanTree {
    if (widths.length === 0) {
      throw new Error('ACE Huffman 树为空');
    }
    const sortedSymbols: number[] = [];
    const sortedWidths: number[] = [];
    for (let i = 0; i < widths.length; i++) {
      sortedSymbols.push(i);
      sortedWidths.push(widths[i]);
    }
    if (widths.length > 1) {
      AceHuffman.sortRange(sortedWidths, sortedSymbols, 0, widths.length - 1);
    }

    let used = 0;
    while (used < sortedWidths.length && sortedWidths[used] !== 0) {
      used++;
    }
    if (used < 2) {
      widths[sortedSymbols[0]] = 1;
      if (used === 0) {
        used++;
      }
    }
    sortedSymbols.splice(used);
    sortedWidths.splice(used);

    const codes: number[] = [];
    const maxCodes = Math.pow(2, maxWidth);
    for (let i = sortedSymbols.length - 1; i >= 0; i--) {
      const symbol = sortedSymbols[i];
      const width = sortedWidths[i];
      if (width > maxWidth) {
        throw new Error('ACE Huffman 码宽超过限制');
      }
      const repeat = Math.pow(2, maxWidth - width);
      for (let j = 0; j < repeat; j++) {
        codes.push(symbol);
      }
      if (codes.length > maxCodes) {
        throw new Error('ACE Huffman 树过大');
      }
    }
    return new AceHuffmanTree(codes, widths, maxWidth);
  }

  static readTree(bs: AceBitStream, maxWidth: number, numCodes: number): AceHuffmanTree {
    let numWidths = bs.readBits(9) + 1;
    if (numWidths > numCodes + 1) {
      numWidths = numCodes + 1;
    }
    const lowerWidth = bs.readBits(4);
    const upperWidth = bs.readBits(4);
    const widthWidths: number[] = [];
    for (let i = 0; i <= upperWidth; i++) {
      widthWidths.push(bs.readBits(3));
    }
    const widthTree = AceHuffman.makeTree(widthWidths, 7);

    const widths: number[] = [];
    while (widths.length < numWidths) {
      const symbol = widthTree.readSymbol(bs);
      if (symbol < upperWidth) {
        widths.push(symbol);
      } else {
        let length = bs.readBits(4) + 4;
        length = Math.min(length, numWidths - widths.length);
        for (let i = 0; i < length; i++) {
          widths.push(0);
        }
      }
    }
    if (upperWidth > 0) {
      for (let i = 1; i < widths.length; i++) {
        widths[i] = (widths[i] + widths[i - 1]) % upperWidth;
      }
    }
    for (let i = 0; i < widths.length; i++) {
      if (widths[i] > 0) {
        widths[i] += lowerWidth;
      }
    }
    return AceHuffman.makeTree(widths, maxWidth);
  }
}

/** 固实归档需要跨文件保留字典，因此使用环形缓冲区保存历史字节。 */
class AceDictionary {
  private data: Uint8Array;
  private pos: number = 0;
  private size: number = 0;

  constructor(capacity: number) {
    this.data = new Uint8Array(capacity);
  }

  reset(): void {
    this.pos = 0;
    this.size = 0;
  }

  write(value: number): void {
    this.data[this.pos] = value;
    this.pos = (this.pos + 1) % this.data.length;
    if (this.size < this.data.length) {
      this.size++;
    }
  }

  register(data: Uint8Array): void {
    for (let i = 0; i < data.length; i++) {
      this.write(data[i]);
    }
  }

  copy(distance: number, length: number, out: Uint8Array, outPos: number): void {
    if (distance <= 0 || distance > this.size) {
      throw new Error('ACE LZ77 回溯距离越界');
    }
    for (let i = 0; i < length; i++) {
      let source = this.pos - distance;
      if (source < 0) {
        source += this.data.length;
      }
      const value = this.data[source];
      this.write(value);
      out[outPos + i] = value;
    }
  }
}

class AceDistanceHistory {
  private history: number[] = [0, 0, 0, 0];

  append(distance: number): void {
    for (let i = 0; i < 3; i++) {
      this.history[i] = this.history[i + 1];
    }
    this.history[3] = distance;
  }

  retrieve(offset: number): number {
    if (offset < 0 || offset >= 4) {
      throw new Error('ACE LZ77 距离历史索引无效');
    }
    const index = 3 - offset;
    const distance = this.history[index];
    for (let i = index; i < 3; i++) {
      this.history[i] = this.history[i + 1];
    }
    this.history[3] = distance;
    return distance;
  }
}

class AceSymbolReader {
  private mainTree: AceHuffmanTree | null = null;
  private lenTree: AceHuffmanTree | null = null;
  private symbolsToRead: number = 0;

  private readTrees(bs: AceBitStream): void {
    this.mainTree = AceHuffman.readTree(bs, 11, 284);
    this.lenTree = AceHuffman.readTree(bs, 11, 255);
    this.symbolsToRead = bs.readBits(15);
  }

  readMainSymbol(bs: AceBitStream): number {
    if (this.symbolsToRead === 0) {
      this.readTrees(bs);
    }
    this.symbolsToRead--;
    if (this.mainTree === null) {
      throw new Error('ACE LZ77 主 Huffman 树缺失');
    }
    return this.mainTree.readSymbol(bs);
  }

  readLenSymbol(bs: AceBitStream): number {
    if (this.lenTree === null) {
      throw new Error('ACE LZ77 长度 Huffman 树缺失');
    }
    return this.lenTree.readSymbol(bs);
  }
}

class AceLz77 {
  private static readonly TYPE_CODE: number = 283;

  static decode(input: Uint8Array, expectedSize: number, dictionary: AceDictionary,
    blocked: boolean): Uint8Array {
    const bs = new AceBitStream(input);
    const symbols = new AceSymbolReader();
    const distances = new AceDistanceHistory();
    const out = new Uint8Array(expectedSize);
    let outPos = 0;

    while (outPos < expectedSize) {
      const symbol = symbols.readMainSymbol(bs);
      if (symbol <= 255) {
        out[outPos++] = symbol;
        dictionary.write(symbol);
        continue;
      }
      if (symbol < AceLz77.TYPE_CODE) {
        let copyDistance: number;
        let copyLength: number;
        if (symbol <= 259) {
          copyLength = symbols.readLenSymbol(bs);
          const offset = symbol & 0x03;
          copyDistance = distances.retrieve(offset);
          copyLength += offset > 1 ? 3 : 2;
        } else {
          copyDistance = bs.readKnownWidthUint(symbol - 260);
          copyLength = symbols.readLenSymbol(bs);
          distances.append(copyDistance);
          if (copyDistance <= 255) {
            copyLength += 2;
          } else if (copyDistance <= 8191) {
            copyLength += 3;
          } else {
            copyLength += 4;
          }
        }
        copyDistance++;
        if (outPos + copyLength > expectedSize) {
          throw new Error('ACE LZ77 复制长度超过文件大小');
        }
        dictionary.copy(copyDistance, copyLength, out, outPos);
        outPos += copyLength;
        continue;
      }
      if (symbol !== AceLz77.TYPE_CODE || !blocked) {
        throw new Error('ACE 1.0 LZ77 数据包含非法模式指令');
      }

      const mode = bs.readBits(8);
      if (mode === 1) {
        bs.readBits(8);
        bs.readBits(17);
      } else if (mode === 2) {
        bs.readBits(8);
      }
      if (outPos >= expectedSize) {
        break;
      }
      if (mode !== 0) {
        throw new Error('暂不支持 ACE 2.0 特殊压缩子模式 mode=' + mode);
      }
    }
    return out;
  }
}

/**
 * CBA/ACE 读取器。支持存储、ACE 1.0 LZ77 和 ACE 2.0 blocked/LZ77；
 * 固实归档按需从首个未处理条目顺序恢复字典，保证页面可随机访问。
 */
export class AceReader implements ArchiveReader {
  private data: Uint8Array;
  private entries: AceEntry[] = [];
  private cache: Map<number, Uint8Array> = new Map<number, Uint8Array>();
  private dictionary: AceDictionary;
  private solid: boolean = false;
  private nextSolidIndex: number = 0;
  private maxDictionarySize: number = 1024;

  constructor(data: Uint8Array) {
    this.data = data;
    this.parse();
    this.dictionary = new AceDictionary(this.maxDictionarySize);
  }

  getEntries(): ArchiveEntry[] {
    return this.entries;
  }

  read(entry: ArchiveEntry): Uint8Array {
    const aceEntry = entry as AceEntry;
    const cached = this.cache.get(aceEntry.index);
    if (cached !== undefined) {
      return cached;
    }
    if (!this.solid) {
      this.dictionary.reset();
      return this.decodeEntry(aceEntry);
    }

    try {
      while (this.nextSolidIndex <= aceEntry.index) {
        const current = this.entries[this.nextSolidIndex];
        const decoded = this.decodeEntry(current);
        this.cache.set(current.index, decoded);
        this.nextSolidIndex++;
      }
    } catch (e) {
      this.cache.clear();
      this.dictionary.reset();
      this.nextSolidIndex = 0;
      const err = e as Error;
      throw err;
    }
    const result = this.cache.get(aceEntry.index);
    if (result === undefined) {
      throw new Error('ACE 条目读取失败：' + aceEntry.name);
    }
    return result;
  }

  private decodeEntry(entry: AceEntry): Uint8Array {
    let out: Uint8Array;
    if (entry.method === 0) {
      if (entry.offset + entry.size > this.data.length || entry.packedSize < entry.size) {
        throw new Error('ACE 存储条目数据不完整：' + entry.name);
      }
      out = this.data.slice(entry.offset, entry.offset + entry.size);
      this.dictionary.register(out);
    } else if (entry.method === 1 || entry.method === 2) {
      const packed = this.data.subarray(entry.offset, entry.offset + entry.packedSize);
      out = AceLz77.decode(packed, entry.size, this.dictionary, entry.method === 2);
    } else {
      throw new Error('不支持的 ACE 压缩方法：' + entry.method);
    }

    if (entry.size > 0) {
      const crc = (~Crc32.computeAll(out)) >>> 0;
      if (crc !== entry.crc) {
        throw new Error('ACE 条目 CRC 校验失败：' + entry.name);
      }
    }
    return out;
  }

  private u16(pos: number): number {
    if (pos < 0 || pos + 2 > this.data.length) {
      throw new Error('ACE 头部意外结束');
    }
    return this.data[pos] | (this.data[pos + 1] << 8);
  }

  private u32(pos: number): number {
    if (pos < 0 || pos + 4 > this.data.length) {
      throw new Error('ACE 头部意外结束');
    }
    return (this.data[pos] | (this.data[pos + 1] << 8) | (this.data[pos + 2] << 16)
      | (this.data[pos + 3] << 24)) >>> 0;
  }

  private u64(pos: number): number {
    const low = this.u32(pos);
    const high = this.u32(pos + 4);
    const value = high * 4294967296 + low;
    if (!Number.isSafeInteger(value)) {
      throw new Error('ACE 64 位文件大小超出支持范围');
    }
    return value;
  }

  private magicAt(pos: number): boolean {
    if (pos < 0 || pos + 7 > this.data.length) {
      return false;
    }
    return this.data[pos] === 0x2A && this.data[pos + 1] === 0x2A
      && this.data[pos + 2] === 0x41 && this.data[pos + 3] === 0x43
      && this.data[pos + 4] === 0x45 && this.data[pos + 5] === 0x2A
      && this.data[pos + 6] === 0x2A;
  }

  private headerCrc16(start: number, end: number): number {
    return ((~Crc32.compute(this.data, start, end - start)) >>> 0) & 0xFFFF;
  }

  private validMainHeaderAt(pos: number): boolean {
    if (pos < 0 || pos + 30 > this.data.length || this.data[pos + 4] !== 0 || !this.magicAt(pos + 7)) {
      return false;
    }
    const headerSize = this.u16(pos + 2);
    const headerEnd = pos + 4 + headerSize;
    if (headerSize < 26 || headerEnd > this.data.length) {
      return false;
    }
    return this.headerCrc16(pos + 4, headerEnd) === this.u16(pos);
  }

  private findMainHeader(): number {
    const maxStart = Math.min(this.data.length - 14, 524288);
    for (let pos = 0; pos <= maxStart; pos++) {
      if (this.magicAt(pos + 7) && this.validMainHeaderAt(pos)) {
        return pos;
      }
    }
    throw new Error('未找到有效的 ACE 主头部');
  }

  private parse(): void {
    let pos = this.findMainHeader();
    let mainSeen = false;
    while (pos < this.data.length) {
      if (pos + 7 > this.data.length) {
        throw new Error('ACE 头部不完整');
      }
      const headerSize = this.u16(pos + 2);
      const headerEnd = pos + 4 + headerSize;
      if (headerSize < 3 || headerEnd > this.data.length) {
        throw new Error('ACE 头部长度无效');
      }
      if (this.headerCrc16(pos + 4, headerEnd) !== this.u16(pos)) {
        throw new Error('ACE 头部 CRC 校验失败');
      }
      const type = this.data[pos + 4];
      const flags = this.u16(pos + 5);
      if (type === 0) {
        if (mainSeen || !this.magicAt(pos + 7)) {
          throw new Error('ACE 主头部无效');
        }
        mainSeen = true;
        if ((flags & 0x0800) !== 0) {
          throw new Error('暂不支持多卷 CBA/ACE 归档');
        }
        this.solid = this.solid || (flags & 0x8000) !== 0;
        pos = headerEnd;
      } else if (type === 1 || type === 3) {
        pos = this.parseFileHeader(pos, headerEnd, type, flags);
      } else {
        let addSize = 0;
        if ((flags & 0x0001) !== 0) {
          addSize = (flags & 0x0004) !== 0 ? this.u64(pos + 7) : this.u32(pos + 7);
        }
        pos = headerEnd + addSize;
      }
      if (pos > this.data.length) {
        throw new Error('ACE 条目数据超出文件末尾');
      }
    }
    if (!mainSeen) {
      throw new Error('ACE 主头部缺失');
    }
  }

  private parseFileHeader(headerStart: number, headerEnd: number, type: number, flags: number): number {
    if ((flags & 0x0001) === 0) {
      throw new Error('ACE 文件头部缺少数据大小');
    }
    if ((flags & 0x3000) !== 0) {
      throw new Error('暂不支持跨卷 CBA/ACE 文件');
    }
    if ((flags & 0x4000) !== 0) {
      throw new Error('暂不支持加密的 CBA/ACE 文件');
    }
    if ((type === 1) !== ((flags & 0x0004) === 0)) {
      throw new Error('ACE 文件头部 32/64 位标记不一致');
    }

    let p = headerStart + 7;
    let packedSize: number;
    let size: number;
    if (type === 3) {
      packedSize = this.u64(p);
      size = this.u64(p + 8);
      p += 16;
    } else {
      packedSize = this.u32(p);
      size = this.u32(p + 4);
      p += 8;
    }
    if (p + 20 > headerEnd) {
      throw new Error('ACE 文件头部不完整');
    }
    const attributes = this.u32(p + 4);
    const crc = this.u32(p + 8);
    const method = this.data[p + 12];
    const params = this.u16(p + 14);
    const nameLength = this.u16(p + 18);
    p += 20;
    if (p + nameLength > headerEnd) {
      throw new Error('ACE 文件名长度无效');
    }
    let name = Utf8.decode(this.data, p, p + nameLength);
    if (name.length === 0) {
      name = 'file' + this.entries.length;
    }

    const dataOffset = headerEnd;
    if (dataOffset + packedSize > this.data.length) {
      throw new Error('ACE 文件数据不完整：' + name);
    }
    const index = this.entries.length;
    const entry = new AceEntry(index, name, size, packedSize, method, dataOffset,
      params, attributes, flags);
    entry.crc = crc;
    this.entries.push(entry);
    this.solid = this.solid || (flags & 0x8000) !== 0;
    const dictionarySize = Math.pow(2, (params & 0x0F) + 10);
    this.maxDictionarySize = Math.max(this.maxDictionarySize, dictionarySize);
    return dataOffset + packedSize;
  }
}
