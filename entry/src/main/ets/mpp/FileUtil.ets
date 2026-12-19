import { fileIo } from '@kit.CoreFileKit';

/**
 * 文件工具（对应 Android 侧的 FileInputStream / getFilesDir 等）。
 */
export class FileUtil {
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
      FileUtil.ensureDir(parent);
    }
    try {
      fileIo.mkdirSync(path);
    } catch (e) {
      console.info('mkdirSync error: ' + path);
    }
  }

  /** 读取整个文件为字节数组（路径或 URI）。 */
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

  /** 覆盖写入文本（UTF-8）。 */
  static writeText(path: string, text: string): void {
    const file = fileIo.openSync(path,
      fileIo.OpenMode.CREATE | fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.TRUNC);
    try {
      fileIo.writeSync(file.fd, text);
    } finally {
      fileIo.closeSync(file);
    }
  }

  /** 取路径或 URI 中的文件名部分。 */
  static baseName(path: string): string {
    let p = path;
    const query = p.indexOf('?');
    if (query >= 0) {
      p = p.substring(0, query);
    }
    const idx = Math.max(p.lastIndexOf('/'), p.lastIndexOf('\\'));
    return idx >= 0 ? p.substring(idx + 1) : p;
  }
}
