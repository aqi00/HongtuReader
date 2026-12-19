/**
 * 纯 ArkTS 的 ZIP 解包工具（XMind 文件本质就是 ZIP 容器）。
 *
 * 实现方式：
 *  1. 读取文件末尾的 EOCD（End of Central Directory），从中央目录拿到每个条目的
 *     准确压缩大小、原始大小和本地头偏移；
 *  2. 按本地头定位数据区，Deflate（method=8）用 zlib.inflateInit2(-15) 解 raw deflate，
 *     Stored（method=0）直接拷贝；
 *  3. 解包到目标目录，供 content.json / content.xml / resources 图片读取。
 *
 * 不依赖任何第三方库。
 */
import { zlib } from '@kit.BasicServicesKit';
import { FileUtil } from './FileUtil';

export class ZipEntry {
  name: string = '';
  method: number = 0;
  compressedSize: number = 0;
  uncompressedSize: number = 0;
  localOffset: number = 0;
}

export class ZipUtil {

  /** 解压 ZIP 到指定目录，返回包内文件条目名列表。 */
  static async unzip(zipPath: string, targetDir: string): Promise<string[]> {
    FileUtil.ensureDir(targetDir);
    const data: Uint8Array = FileUtil.readBytes(zipPath);
    const entries: ZipEntry[] = ZipUtil.readCentralDirectory(data);
    if (entries.length === 0) {
      throw new Error('不是有效的 ZIP/XMind 文件（未找到中央目录）');
    }

    const names: string[] = [];
    for (const entry of entries) {
      const name = entry.name;
      if (name.endsWith('/')) {
        continue;
      }
      if (name.indexOf('..') >= 0 || name.startsWith('/')) {
        continue;
      }

      const dataStart = ZipUtil.locateDataStart(data, entry.localOffset);
      if (dataStart < 0 || dataStart + entry.compressedSize > data.length) {
        continue;
      }

      const raw = data.subarray(dataStart, dataStart + entry.compressedSize);
      let outBytes: Uint8Array | null = null;
      if (entry.method === 0) {
        outBytes = raw;
      } else if (entry.method === 8) {
        outBytes = await ZipUtil.inflateRaw(raw, entry.uncompressedSize);
      } else {
        console.info('ZipUtil skip unsupported method', entry.method, name);
        continue;
      }
      if (outBytes === null || outBytes.length === 0) {
        continue;
      }

      const outPath = targetDir + '/' + name;
      const lastSlash = outPath.lastIndexOf('/');
      if (lastSlash > 0) {
        FileUtil.ensureDir(outPath.substring(0, lastSlash));
      }
      try {
        FileUtil.writeBytes(outPath, outBytes);
        names.push(name);
      } catch (e) {
        console.info('ZipUtil write failed', outPath, String(e));
      }
    }

    console.info('ZipUtil.unzip entries =', entries.length, ' written =', names.length);
    return names;
  }

  /** 解析中央目录，得到条目列表。 */
  private static readCentralDirectory(data: Uint8Array): ZipEntry[] {
    const result: ZipEntry[] = [];
    if (data.length < 22) {
      return result;
    }

    // 从尾部向前找 EOCD 签名 0x06054b50（最多回退 64KB 以覆盖注释）
    let eocd = -1;
    const minPos = Math.max(0, data.length - 22 - 65535);
    for (let i = data.length - 22; i >= minPos; i--) {
      if (ZipUtil.u32(data, i) === 0x06054b50) {
        eocd = i;
        break;
      }
    }
    if (eocd < 0) {
      return result;
    }

    const count = ZipUtil.u16(data, eocd + 10);
    const cdOffset = ZipUtil.u32(data, eocd + 16);
    let p = cdOffset;

    for (let i = 0; i < count; i++) {
      if (p + 46 > data.length || ZipUtil.u32(data, p) !== 0x02014b50) {
        break;
      }
      const method = ZipUtil.u16(data, p + 10);
      const compressedSize = ZipUtil.u32(data, p + 20);
      const uncompressedSize = ZipUtil.u32(data, p + 24);
      const nameLen = ZipUtil.u16(data, p + 28);
      const extraLen = ZipUtil.u16(data, p + 30);
      const commentLen = ZipUtil.u16(data, p + 32);
      const localOffset = ZipUtil.u32(data, p + 42);
      if (p + 46 + nameLen > data.length) {
        break;
      }

      const nameBytes = data.subarray(p + 46, p + 46 + nameLen);
      const entry = new ZipEntry();
      entry.name = ZipUtil.normalizeName(FileUtil.decodeUtf8(nameBytes));
      entry.method = method;
      entry.compressedSize = compressedSize;
      entry.uncompressedSize = uncompressedSize;
      entry.localOffset = localOffset;
      result.push(entry);

      p += 46 + nameLen + extraLen + commentLen;
    }
    return result;
  }

  /** 从本地头计算数据区起始位置。 */
  private static locateDataStart(data: Uint8Array, localOffset: number): number {
    if (localOffset + 30 > data.length || ZipUtil.u32(data, localOffset) !== 0x04034b50) {
      return -1;
    }
    const nameLen = ZipUtil.u16(data, localOffset + 26);
    const extraLen = ZipUtil.u16(data, localOffset + 28);
    return localOffset + 30 + nameLen + extraLen;
  }

  /** raw deflate 解压（windowBits = -15，即没有 zlib 头的裸 deflate）。 */
  private static async inflateRaw(raw: Uint8Array, expectedSize: number): Promise<Uint8Array | null> {
    try {
      const sourceBuf: ArrayBuffer = raw.buffer.slice(raw.byteOffset, raw.byteOffset + raw.byteLength);
      const destSize = expectedSize > 0 ? expectedSize : raw.length * 10 + 4096;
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
        adler: 0
      };

      const initResult = await zip.inflateInit2(strm, -15);
      if (initResult !== zlib.ReturnStatus.OK) {
        console.info('ZipUtil.inflateInit2 failed:', initResult);
        return null;
      }

      const inflateResult = await zip.inflate(strm, zlib.CompressFlushMode.FINISH);
      await zip.inflateEnd(strm);
      if (inflateResult !== zlib.ReturnStatus.STREAM_END && inflateResult !== zlib.ReturnStatus.OK) {
        console.info('ZipUtil.inflate failed:', inflateResult);
        return null;
      }

      let outLen = expectedSize > 0 ? expectedSize : (strm.totalOut ?? 0);
      if (outLen <= 0) {
        const view = new Uint8Array(destBuf);
        for (let i = destBuf.byteLength - 1; i >= 0; i--) {
          if (view[i] !== 0) {
            outLen = i + 1;
            break;
          }
        }
      }
      if (outLen <= 0) {
        return null;
      }
      return new Uint8Array(destBuf).subarray(0, Math.min(outLen, destSize));
    } catch (e) {
      console.info('ZipUtil.inflateRaw failed', String(e));
      return null;
    }
  }

  /** 统一分隔符并去掉 Windows 风格前缀。 */
  private static normalizeName(name: string): string {
    let n = name.replace(/\\/g, '/');
    while (n.startsWith('./')) {
      n = n.substring(2);
    }
    return n;
  }

  private static u16(buf: Uint8Array, offset: number): number {
    return (buf[offset] | (buf[offset + 1] << 8)) & 0xffff;
  }

  private static u32(buf: Uint8Array, offset: number): number {
    return (buf[offset] | (buf[offset + 1] << 8) |
      (buf[offset + 2] << 16) | (buf[offset + 3] << 24)) >>> 0;
  }
}
