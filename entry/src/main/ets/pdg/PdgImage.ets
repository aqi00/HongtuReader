/**
 * 位图渲染：把 PDG 解码得到的 1bpp 位图转换成鸿蒙 PixelMap。
 *
 * 1bpp 位图为 MSB-first、行 32-bit 对齐、bit=1 表示白色。
 *
 * 性能要点（相比逐字节展开初版）：
 *  - 用 Uint32Array 视图一次写一个 RGBA 像素，而非 4 次单字节写；
 *  - 优先走 spans 白色游程，用 TypedArray.fill 整段填充，
 *    每行的游程数量远小于像素数量（典型 10~100 vs 1666）；
 *  - 背景一次性 fill，避免逐像素判断黑白。
 *
 * 颜色值：RGBA_8888 小端写入 uint32 时：
 *  0xFF000000 -> 字节 00 00 00 FF（黑，不透明）；0xFFFFFFFF -> 白，不透明。
 */
import { image } from '@kit.ImageKit';
import { PdgPage } from './PdgDecoder';

const OPAQUE_BLACK: number = 0xFF000000;
const OPAQUE_WHITE: number = 0xFFFFFFFF;

export class PdgImage {
  /** 是否允许走 spans 快速路径（关闭即可做逐像素方案对照测试）。 */
  static useSpansFastPath: boolean = true;

  /** 把解码页转换成 RGBA_8888 PixelMap。 */
  static async toPixelMap(page: PdgPage, invert: boolean = false): Promise<image.PixelMap> {
    const w: number = page.width;
    const h: number = page.height;
    const bgVal: number = invert ? OPAQUE_WHITE : OPAQUE_BLACK;
    const fgVal: number = invert ? OPAQUE_BLACK : OPAQUE_WHITE;

    const buffer: ArrayBuffer = new ArrayBuffer(w * h * 4);
    const px32: Uint32Array = new Uint32Array(buffer);
    px32.fill(bgVal); // 背景整段填充一次

    const spans: number[][] = page.spans;
    if (PdgImage.useSpansFastPath && spans !== undefined && spans.length === h) {
      // 快速路径：每个白色游程一次 Uint32Array.fill
      for (let y = 0; y < h; y++) {
        const rowSpan: number[] = spans[y];
        const rowOff: number = y * w;
        for (let i = 0; i + 1 < rowSpan.length; i += 2) {
          const s: number = rowSpan[i];
          const e: number = rowSpan[i + 1];
          if (e > s) {
            px32.fill(fgVal, rowOff + s, rowOff + e);
          }
        }
      }
    } else {
      // 回退路径：从 1bpp 位图逐像素展开（兼容旧调用 / 对照测试）
      const bitmap: Uint8Array = page.bitmap;
      const rowBytes: number = page.rowBytes;
      for (let y = 0; y < h; y++) {
        const rowBase: number = y * rowBytes;
        const rowOff: number = y * w;
        for (let x = 0; x < w; x++) {
          const white: boolean = ((bitmap[rowBase + (x >> 3)] >> (7 - (x & 7))) & 1) === 1;
          px32[rowOff + x] = (white !== invert) ? OPAQUE_WHITE : OPAQUE_BLACK;
        }
      }
    }

    const opts: image.InitializationOptions = {
      size: { width: w, height: h },
      pixelFormat: image.PixelMapFormat.RGBA_8888,
      alphaType: image.AlphaType.OPAQUE,
    };
    return await image.createPixelMap(buffer, opts);
  }

  /** 从已解码页构造纯 RGBA 缓冲（供格式转换基准测试用）。 */
  static buildRgba(page: PdgPage, invert: boolean = false): ArrayBuffer {
    const w: number = page.width;
    const h: number = page.height;
    const fgVal: number = invert ? OPAQUE_BLACK : OPAQUE_WHITE;
    const bgVal: number = invert ? OPAQUE_WHITE : OPAQUE_BLACK;
    const buffer: ArrayBuffer = new ArrayBuffer(w * h * 4);
    const px32: Uint32Array = new Uint32Array(buffer);
    px32.fill(bgVal);
    const spans: number[][] = page.spans;
    for (let y = 0; y < h; y++) {
      const rowSpan: number[] = spans[y];
      const rowOff: number = y * w;
      for (let i = 0; i + 1 < rowSpan.length; i += 2) {
        if (rowSpan[i + 1] > rowSpan[i]) {
          px32.fill(fgVal, rowOff + rowSpan[i], rowOff + rowSpan[i + 1]);
        }
      }
    }
    return buffer;
  }
}
