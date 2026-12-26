/**
 * KFX 沙箱文件工具（参考 DocxApp 的 FileUtil）。
 */
import { fileIo } from '@kit.CoreFileKit';

export class KfxFileUtil {
  /** 递归创建目录（已存在则跳过）。 */
  static ensureDir(path: string): void {
    try {
      if (fileIo.accessSync(path)) {
        return;
      }
    } catch (e) {
      // 目录不存在，继续创建
    }
    const idx = path.lastIndexOf('/');
    const parent = idx > 0 ? path.substring(0, idx) : '';
    if (parent !== '' && parent !== path) {
      KfxFileUtil.ensureDir(parent);
    }
    try {
      fileIo.mkdirSync(path);
    } catch (e) {
      // 并发创建时忽略
    }
  }

  static exists(path: string): boolean {
    try {
      fileIo.accessSync(path);
      return true;
    } catch (e) {
      return false;
    }
  }

  /** 覆盖写入字节。 */
  static writeBytes(path: string, data: Uint8Array): void {
    const file = fileIo.openSync(path,
      fileIo.OpenMode.CREATE | fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.TRUNC);
    try {
      if (data.length > 0) {
        // data 可能是大缓冲区上的 subarray 视图，必须按 byteOffset/byteLength 截取，
        // 否则会把整块底层 ArrayBuffer 写出，导致图片损坏。
        const raw = data.buffer as ArrayBuffer;
        const buf = (data.byteOffset === 0 && data.byteLength === raw.byteLength)
          ? raw
          : raw.slice(data.byteOffset, data.byteOffset + data.byteLength);
        fileIo.writeSync(file.fd, buf);
      }
    } finally {
      fileIo.closeSync(file);
    }
  }

  /** 覆盖写入 UTF-8 文本。 */
  static writeText(path: string, text: string): void {
    const file = fileIo.openSync(path,
      fileIo.OpenMode.CREATE | fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.TRUNC);
    try {
      fileIo.writeSync(file.fd, text);
    } finally {
      fileIo.closeSync(file);
    }
  }

  /** 读取整个文件或 picker URI 为字节数组。 */
  static readBytes(pathOrUri: string): Uint8Array {
    const file = fileIo.openSync(pathOrUri, fileIo.OpenMode.READ_ONLY);
    try {
      const size: number = fileIo.statSync(file.fd).size;
      const data = new Uint8Array(size);
      if (size > 0) {
        fileIo.readSync(file.fd, data.buffer as ArrayBuffer);
      }
      return data;
    } finally {
      fileIo.closeSync(file);
    }
  }

  static baseName(path: string): string {
    const idx = Math.max(path.lastIndexOf('/'), path.lastIndexOf('\\'));
    return idx >= 0 ? path.substring(idx + 1) : path;
  }
}
