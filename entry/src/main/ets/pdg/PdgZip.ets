/**
 * PDZ(zip) 解压工具 —— 从 DocxApp/ZipUtils.ets 移植并针对 PDG 列表优化。
 *
 * PDZ 是标准 ZIP 容器（deflate / stored），内部是多个 .pdg 文件。
 * 不依赖第三方库，直接用 @ohos.zlib 的 inflateInit2(-15) 解 raw deflate。
 */
import { fileIo } from '@kit.CoreFileKit';
import { zlib } from '@kit.BasicServicesKit';
import { util } from '@kit.ArkTS';

/** ZIP 内的一个 PDG 条目。 */
export interface PdgEntry {
  name: string;
  data: Uint8Array;
}

export class PdgZip {
  /** 用 openSync + readSync 把整个文件读成 Uint8Array。 */
  static readAllBytes(path: string): Uint8Array {
    const file = fileIo.openSync(path, fileIo.OpenMode.READ_ONLY);
    try {
      const size: number = fileIo.statSync(file.fd).size;
      const buf = new ArrayBuffer(size);
      fileIo.readSync(file.fd, buf);
      return new Uint8Array(buf);
    } finally {
      fileIo.closeSync(file);
    }
  }

  /**
   * 解析 PDZ，返回其中所有 .pdg 条目的字节（按文件名自然排序）。
   */
  static async readPdgEntries(pdzPath: string): Promise<PdgEntry[]> {
    const fileData: Uint8Array = PdgZip.readAllBytes(pdzPath);
    const entries: PdgEntry[] = [];

    let offset: number = 0;
    while (offset + 30 <= fileData.length) {
      const sig: number = PdgZip.readUint32(fileData, offset);
      if (sig !== 0x04034b50) {
        break;
      }

      const flags: number = PdgZip.readUint16(fileData, offset + 6);
      const method: number = PdgZip.readUint16(fileData, offset + 8);
      const compressedSize: number = PdgZip.readUint32(fileData, offset + 18);
      const uncompressedSize: number = PdgZip.readUint32(fileData, offset + 22);
      const nameLen: number = PdgZip.readUint16(fileData, offset + 26);
      const extraLen: number = PdgZip.readUint16(fileData, offset + 28);

      const dataStart: number = offset + 30 + nameLen + extraLen;
      let dataLen: number = compressedSize;
      if (compressedSize === 0 && (flags & 0x08) !== 0) {
        // data descriptor 情况：向前扫描到下一个签名
        let no: number = dataStart;
        while (no + 4 <= fileData.length) {
          const s: number = PdgZip.readUint32(fileData, no);
          if (s === 0x04034b50 || s === 0x02014b50 || s === 0x06054b50) {
            break;
          }
          no++;
        }
        dataLen = no - dataStart;
      }

      const nameBytes: Uint8Array = fileData.subarray(offset + 30, offset + 30 + nameLen);
      const entryName: string = PdgZip.bytesToString(nameBytes);
      offset = dataStart + dataLen;

      if (entryName.endsWith('/') || !entryName.toLowerCase().endsWith('.pdg')) {
        continue;
      }

      const rawBytes: Uint8Array = fileData.subarray(dataStart, dataStart + dataLen);
      let outBytes: Uint8Array | null = null;
      if (method === 0) {
        outBytes = rawBytes;
      } else if (method === 8) {
        outBytes = await PdgZip.doInflate(rawBytes, uncompressedSize);
      } else {
        console.info('PdgZip skip unsupported method', method, entryName);
        continue;
      }
      if (outBytes === null) {
        continue;
      }
      entries.push({ name: entryName, data: outBytes } as PdgEntry);
    }

    entries.sort((a: PdgEntry, b: PdgEntry) => PdgZip.naturalCompare(a.name, b.name));
    console.info('PdgZip.readPdgEntries count =', entries.length);
    return entries;
  }

  /** 解压 raw deflate（windowBits=-15）。 */
  private static async doInflate(raw: Uint8Array, expectedSize: number): Promise<Uint8Array | null> {
    try {
      const sourceBuf: ArrayBuffer = raw.buffer.slice(raw.byteOffset, raw.byteOffset + raw.byteLength);
      const destSize: number = expectedSize > 0 ? expectedSize : raw.length * 10 + 4096;
      const destBuf = new ArrayBuffer(destSize);

      const zip = zlib.createZipSync();
      const strm: zlib.ZStream = {
        nextIn: sourceBuf,
        availableIn: raw.byteLength,
        totalIn: 0,
        nextOut: destBuf,
        availableOut: destSize,
        totalOut: 0,
        dataType: 0,
        adler: 0,
      };

      const initResult = await zip.inflateInit2(strm, -15);
      if (initResult !== zlib.ReturnStatus.OK) {
        console.info('PdgZip.inflateInit2 failed:', initResult);
        return null;
      }
      const inflateResult = await zip.inflate(strm, zlib.CompressFlushMode.FINISH);
      await zip.inflateEnd(strm);

      if (inflateResult !== zlib.ReturnStatus.STREAM_END && inflateResult !== zlib.ReturnStatus.OK) {
        console.info('PdgZip.inflate failed:', inflateResult);
        return null;
      }

      let outLen: number = expectedSize > 0 ? expectedSize : (strm.totalOut ?? 0);
      if (outLen === 0 || outLen > destSize) {
        outLen = destSize;
      }
      return new Uint8Array(destBuf).subarray(0, outLen);
    } catch (e) {
      console.info('PdgZip.doInflate failed', String(e));
      return null;
    }
  }

  private static naturalCompare(a: string, b: string): number {
    const re = /(\d+)/;
    const aa: string[] = a.split(re);
    const bb: string[] = b.split(re);
    const n: number = Math.min(aa.length, bb.length);
    for (let i = 0; i < n; i++) {
      if (aa[i] === bb[i]) {
        continue;
      }
      const an: number = Number(aa[i]);
      const bn: number = Number(bb[i]);
      if (!isNaN(an) && !isNaN(bn)) {
        return an - bn;
      }
      return aa[i] < bb[i] ? -1 : 1;
    }
    return aa.length - bb.length;
  }

  private static readUint32(buf: Uint8Array, offset: number): number {
    return (buf[offset] | (buf[offset + 1] << 8) |
            (buf[offset + 2] << 16) | (buf[offset + 3] << 24)) >>> 0;
  }

  private static readUint16(buf: Uint8Array, offset: number): number {
    return (buf[offset] | (buf[offset + 1] << 8)) & 0xffff;
  }

  private static bytesToString(bytes: Uint8Array): string {
    const decoder = util.TextDecoder.create('utf-8');
    return decoder.decodeToString(bytes);
  }
}
