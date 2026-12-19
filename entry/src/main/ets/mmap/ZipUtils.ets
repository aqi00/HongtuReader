import { fileIo } from '@kit.CoreFileKit';
import { zlib } from '@kit.BasicServicesKit';
import { util } from '@kit.ArkTS';

/**
 * 鸿蒙原生 ZIP 读取器（MMAP 本质是 ZIP 容器，需要取出其中的 Document.xml）。
 *
 * ohpm 仓库没有 jszip，@ohos.zlib 的 uncompress2 只处理带 zlib 头的流，
 * 而 ZIP 内是 raw deflate，因此这里手动解析 Local File Header，
 * 再用 inflateInit2(strm, -15) 解压。
 */
export class ZipUtils {

  /** 把整个文件读成 Uint8Array（支持沙箱路径与 picker 返回的 URI）。 */
  static readAllBytes(path: string): Uint8Array {
    const file = fileIo.openSync(path, fileIo.OpenMode.READ_ONLY);
    try {
      const size: number = fileIo.statSync(file.fd).size;
      const buf = new ArrayBuffer(size);
      if (size > 0) {
        fileIo.readSync(file.fd, buf);
      }
      return new Uint8Array(buf);
    } finally {
      fileIo.closeSync(file);
    }
  }

  /** 直接获取 zip 内某条目为 Uint8Array。 */
  static async getEntryBytes(zipPath: string, targetEntry: string): Promise<Uint8Array | null> {
    const fileData: Uint8Array = ZipUtils.readAllBytes(zipPath);
    let offset: number = 0;

    while (offset + 30 <= fileData.length) {
      const sig: number = ZipUtils.readUint32(fileData, offset);
      if (sig !== 0x04034b50) {
        break;
      }

      const flags: number = ZipUtils.readUint16(fileData, offset + 6);
      const method: number = ZipUtils.readUint16(fileData, offset + 8);
      const compressedSize: number = ZipUtils.readUint32(fileData, offset + 18);
      const uncompressedSize: number = ZipUtils.readUint32(fileData, offset + 22);
      const nameLen: number = ZipUtils.readUint16(fileData, offset + 26);
      const extraLen: number = ZipUtils.readUint16(fileData, offset + 28);

      const dataStart: number = offset + 30 + nameLen + extraLen;
      let dataLen: number = compressedSize;
      if (compressedSize === 0 && (flags & 0x08) !== 0) {
        // 数据描述符模式：local header 里尺寸为 0，只能向后找下一个签名
        let no: number = dataStart;
        while (no + 4 <= fileData.length) {
          const s: number = ZipUtils.readUint32(fileData, no);
          if (s === 0x04034b50 || s === 0x02014b50 || s === 0x06054b50) {
            break;
          }
          no++;
        }
        dataLen = no - dataStart;
      }

      const nameBytes: Uint8Array = fileData.subarray(offset + 30, offset + 30 + nameLen);
      const entryName: string = ZipUtils.bytesToString(nameBytes);

      if (entryName === targetEntry) {
        const rawBytes: Uint8Array = fileData.subarray(dataStart, dataStart + dataLen);
        if (method === 0) {
          return rawBytes;
        }
        if (method === 8) {
          return await ZipUtils.inflateRaw(rawBytes, uncompressedSize);
        }
        console.info('ZipUtils unsupported compress method', method, entryName);
        return null;
      }

      offset = dataStart + dataLen;
    }
    return null;
  }

  /** 直接获取 zip 内某条目内容为 UTF-8 文本。 */
  static async getEntryText(zipPath: string, targetEntry: string): Promise<string> {
    const bytes: Uint8Array | null = await ZipUtils.getEntryBytes(zipPath, targetEntry);
    if (bytes === null) {
      return '';
    }
    return ZipUtils.bytesToString(bytes);
  }

  /**
   * 解压 raw deflate（windowBits = -15）。
   * ZIP 里没有 zlib header/adler32，若用 zlib 格式解压会报 17800005。
   */
  private static async inflateRaw(raw: Uint8Array, expectedSize: number): Promise<Uint8Array | null> {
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

      const initResult: number = await zip.inflateInit2(strm, -15);
      if (initResult !== zlib.ReturnStatus.OK) {
        console.info('ZipUtils.inflateInit2 failed:', initResult);
        return null;
      }

      const inflateResult: number = await zip.inflate(strm, zlib.CompressFlushMode.FINISH);
      await zip.inflateEnd(strm);

      if (inflateResult !== zlib.ReturnStatus.STREAM_END && inflateResult !== zlib.ReturnStatus.OK) {
        console.info('ZipUtils.inflate failed:', inflateResult);
        return null;
      }

      // ArkTS 绑定不回写 strm.totalOut，优先用 ZIP header 里的精确尺寸
      let outLen: number = expectedSize > 0 ? expectedSize : 0;
      if (outLen === 0) {
        const u8 = new Uint8Array(destBuf);
        for (let i = destBuf.byteLength - 1; i >= 0; i--) {
          if (u8[i] !== 0) {
            outLen = i + 1;
            break;
          }
        }
      }
      if (outLen === 0) {
        console.info('ZipUtils.inflate produced 0 bytes');
        return null;
      }
      return new Uint8Array(destBuf).subarray(0, outLen);
    } catch (e) {
      console.info('ZipUtils.inflateRaw failed', String(e));
      return null;
    }
  }

  /** 字节数组转 UTF-8 字符串。 */
  static bytesToString(bytes: Uint8Array): string {
    const decoder = util.TextDecoder.create('utf-8');
    try {
      return decoder.decodeToString(bytes);
    } catch (e) {
      return decoder.decode(bytes);
    }
  }

  // ---------- 字节工具 ----------

  private static readUint32(buf: Uint8Array, offset: number): number {
    return (buf[offset] | (buf[offset + 1] << 8) |
      (buf[offset + 2] << 16) | (buf[offset + 3] << 24)) >>> 0;
  }

  private static readUint16(buf: Uint8Array, offset: number): number {
    return (buf[offset] | (buf[offset + 1] << 8)) & 0xffff;
  }
}
