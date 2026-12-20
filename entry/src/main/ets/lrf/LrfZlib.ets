/**
 * LRF 流解压工具。
 * LRF 的压缩流格式：前 4 字节为解压后大小（DWORD），其后是标准 zlib 数据（windowBits=15，带 zlib 头）。
 * 参考 calibre objects.py 的 LRFStream.read_stream：
 *   decomp_size = struct.unpack('<I', stream[:4])[0]
 *   stream = zlib.decompress(stream[4:])
 */
import { zlib } from '@kit.BasicServicesKit';

export class LrfZlib {
  /**
   * 解压 LRF 压缩流。
   * @param src 完整流（含 4 字节大小前缀）
   * @param expectedSize 可选，解压后期望大小（默认取流内前缀）
   */
  static async inflateLrfStream(src: Uint8Array, expectedSize: number = 0): Promise<Uint8Array | null> {
    if (src.length < 5) return null;
    // 前 4 字节 = 解压后大小
    const declared = ((src[0] | (src[1] << 8) | (src[2] << 16) | (src[3] << 24)) >>> 0);
    const zlibData = src.subarray(4);
    const size = expectedSize > 0 ? expectedSize : declared;
    const result = await LrfZlib.inflate(zlibData, size);
    return result;
  }

  /**
   * 标准 zlib 解压（windowBits=15）。
   * 鸿蒙 zlib.uncompress2 默认处理 zlib 格式，这里用 inflateInit2(strm, 15) 明确指定。
   */
  static async inflate(src: Uint8Array, expectedSize: number): Promise<Uint8Array | null> {
    try {
      const sourceBuf: ArrayBuffer = src.buffer.slice(src.byteOffset, src.byteOffset + src.byteLength);
      // 目标缓冲区：优先用期望大小，否则保守估计
      const destSize = expectedSize > 0 ? expectedSize : src.length * 8 + 4096;
      const destBuf = new ArrayBuffer(destSize);

      const zip = zlib.createZipSync();
      const strm: zlib.ZStream = {
        nextIn: sourceBuf,
        availableIn: src.byteLength,
        totalIn: 0,
        nextOut: destBuf,
        availableOut: destSize,
        totalOut: 0,
        dataType: 0,
        adler: 0,
      };

      // windowBits=15 → 标准 zlib 格式
      const initResult = await zip.inflateInit2(strm, 15);
      if (initResult !== zlib.ReturnStatus.OK) {
        console.info('LrfZlib.inflateInit2 failed:', initResult);
        return null;
      }

      const inflateResult = await zip.inflate(strm, zlib.CompressFlushMode.FINISH);
      await zip.inflateEnd(strm);

      if (inflateResult !== zlib.ReturnStatus.STREAM_END && inflateResult !== zlib.ReturnStatus.OK) {
        console.info('LrfZlib.inflate failed:', inflateResult);
        // 有时输出已满但仍是 OK 状态，尝试接受已有输出
        if (inflateResult !== zlib.ReturnStatus.BUF_ERROR) {
          return null;
        }
      }

      // ArkTS native 绑定不回写 strm.totalOut，用期望大小或扫描末尾非零字节
      let outLen = expectedSize > 0 ? expectedSize : 0;
      if (outLen <= 0) {
        const u8 = new Uint8Array(destBuf);
        for (let i = destBuf.byteLength - 1; i >= 0; i--) {
          if (u8[i] !== 0) {
            outLen = i + 1;
            break;
          }
        }
      }
      if (outLen <= 0) return null;
      return new Uint8Array(destBuf).subarray(0, outLen);
    } catch (e) {
      console.info('LrfZlib.inflate exception:', String(e));
      return null;
    }
  }
}
