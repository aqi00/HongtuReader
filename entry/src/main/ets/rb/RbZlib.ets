/**
 * RB 压缩流解压工具。
 * RB 格式中 flags==8 的文本条目包含多个 zlib 压缩块，
 * 每个块是标准 zlib 格式数据（windowBits=15，带 zlib 头）。
 * 参考 calibre reader.py 的 get_text()：
 *   for size in chunck_sizes:
 *       cm_chunk = self.stream.read(size)
 *       output += zlib.decompress(cm_chunk)
 */
import { zlib } from '@kit.BasicServicesKit';

export class RbZlib {
  /**
   * 标准 zlib 解压（windowBits=15）。
   * @param src zlib 压缩数据（含 2 字节头）
   * @param expectedSize 可选，期望解压后大小
   * @returns 解压后的字节数组，失败返回 null
   */
  static async inflate(src: Uint8Array, expectedSize: number = 0): Promise<Uint8Array | null> {
    try {
      if (src.length < 2) return null;
      const sourceBuf: ArrayBuffer = src.buffer.slice(src.byteOffset, src.byteOffset + src.byteLength);
      // expectedSize 是整篇文章的「平均每块解压大小」（uncompressedSize / count），
      // 而 RB 的压缩块实际通常固定解压为 4096 字节，往往大于该平均值。
      // 目标缓冲区必须留足余量；若仍不足则倍增重试，避免丢块导致正文截断/图片丢失。
      let destSize = Math.max(expectedSize * 2, src.length * 16, 16384);
      for (let attempt = 0; attempt < 5; attempt++) {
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

        try {
          // windowBits=15 → 标准 zlib 格式
          const initResult = await zip.inflateInit2(strm, 15);
          if (initResult !== zlib.ReturnStatus.OK) {
            console.info('RbZlib.inflateInit2 failed:', initResult);
            return null;
          }

          const inflateResult = await zip.inflate(strm, zlib.CompressFlushMode.FINISH);
          await zip.inflateEnd(strm);

          if (inflateResult === zlib.ReturnStatus.STREAM_END ||
            inflateResult === zlib.ReturnStatus.OK) {
            // ArkTS native 绑定不回写 strm.totalOut，扫描末尾非零字节得到实际长度
            const u8 = new Uint8Array(destBuf);
            let outLen = destBuf.byteLength;
            while (outLen > 0 && u8[outLen - 1] === 0) {
              outLen--;
            }
            return outLen > 0 ? u8.subarray(0, outLen) : new Uint8Array(0);
          }
          console.info('RbZlib.inflate retry:', inflateResult, 'destSize=', destSize);
        } catch (e) {
          // 输出缓冲区不足时 native 层会抛 17800004，扩大缓冲区重试
          console.info('RbZlib.inflate attempt failed:', String(e), 'destSize=', destSize);
        }
        destSize *= 2;
      }
      console.info('RbZlib.inflate failed after retries');
      return null;
    } catch (e) {
      console.info('RbZlib.inflate exception:', String(e));
      return null;
    }
  }
}
