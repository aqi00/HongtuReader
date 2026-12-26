import { ArchiveEntry, ArchiveReader } from './Archive';
import { ByteReader } from './ByteReader';
import { Utf8 } from './Utf8';
import { Rar5Decoder } from './Rar5Decoder';

/**
 * RAR5(CBR) 读取器。
 * 支持 RAR5 容器解析与 m0（存储）/ m1~m5（Huffman + LZSS）条目解压。
 */
export class RarReader implements ArchiveReader {
  private data: Uint8Array;
  private entries: ArchiveEntry[] = [];

  constructor(data: Uint8Array) {
    this.data = data;
    this.parse();
  }

  getEntries(): ArchiveEntry[] {
    return this.entries;
  }

  read(entry: ArchiveEntry): Uint8Array {
    const packed = this.data.subarray(entry.offset, entry.offset + entry.packedSize);
    if (entry.method === 0) {
      const out = packed.slice(0, entry.size);
      if (out.length !== entry.size) {
        throw new Error('rar5: 存储条目数据不完整');
      }
      return out;
    }
    if (entry.method < 1 || entry.method > 5) {
      throw new Error('rar5: 不支持的压缩方法 m' + entry.method);
    }
    const decoder = new Rar5Decoder(this.data);
    return decoder.decodeEntry(packed, entry.size, entry.windowSize, entry.crc, entry.method);
  }

  private parse(): void {
    const d = this.data;
    if (d.length < 8) {
      throw new Error('rar: file too small');
    }
    const isRar5 = d[0] === 0x52 && d[1] === 0x61 && d[2] === 0x72 && d[3] === 0x21
      && d[4] === 0x1A && d[5] === 0x07 && d[6] === 0x01 && d[7] === 0x00;
    if (!isRar5) {
      throw new Error('暂不支持 RAR4 及更早版本的 CBR，请使用 RAR5 格式');
    }

    const r = new ByteReader(d, 8);
    while (!r.eof()) {
      if (r.pos + 5 > d.length) {
        break;
      }
      r.skip(4); // header CRC
      const headerSize = r.readVint();
      const headerStart = r.pos;
      const headerType = r.readVint();
      const headerFlags = r.readVint();
      let extraSize = 0;
      let dataSize = 0;
      if ((headerFlags & 0x0001) !== 0) {
        extraSize = r.readVint();
      }
      if ((headerFlags & 0x0002) !== 0) {
        dataSize = r.readVint();
      }
      const dataStart = headerStart + headerSize;

      if (headerType === 2) { // 文件头
        const fileFlags = r.readVint();
        let unpackedSize = r.readVint();
        r.readVint(); // attributes
        if ((fileFlags & 0x0002) !== 0) {
          r.skip(4); // mtime
        }
        let crc = 0;
        if ((fileFlags & 0x0004) !== 0) {
          crc = r.readU32();
        }
        const compInfo = r.readVint();
        r.readVint(); // host OS
        const nameLen = r.readVint();
        const name = Utf8.decode(d, r.pos, r.pos + nameLen);
        r.pos += nameLen;

        const method = Math.floor(compInfo / 128) % 8;
        const isDir = (fileFlags & 0x0001) !== 0;
        if (!isDir) {
          if ((fileFlags & 0x0008) !== 0) {
            unpackedSize = dataSize;
          }
          const e = new ArchiveEntry(name, unpackedSize, dataSize, method, dataStart);
          e.crc = crc;
          e.windowSize = 0x20000 * Math.pow(2, Math.floor(compInfo / 1024) & 15);
          this.entries.push(e);
        }
      } else if (headerType === 4) { // 加密头
        throw new Error('该 CBR 已加密，暂不支持');
      } else if (headerType === 5) { // 结束
        break;
      }
      // 跳过头部剩余 + 数据区
      const next = dataStart + dataSize;
      if (next <= r.pos || next > d.length) {
        break;
      }
      r.pos = next;
    }
  }
}
