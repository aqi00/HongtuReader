import { fileIo } from '@kit.CoreFileKit';

/** 沙箱文件读写小工具（对应 Android 的 FileOutputStream / getFilesDir 等）。 */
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
    const idx: number = path.lastIndexOf('/');
    const parent: string = idx > 0 ? path.substring(0, idx) : '';
    if (parent !== '' && parent !== path) {
      FileUtil.ensureDir(parent);
    }
    try {
      fileIo.mkdirSync(path);
    } catch (e) {
      console.info('mkdirSync error: ' + path);
    }
  }

  /** 覆盖写入 UTF-8 文本（用于生成待 Web 加载的 HTML）。 */
  static writeText(path: string, text: string): void {
    const file = fileIo.openSync(path,
      fileIo.OpenMode.CREATE | fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.TRUNC);
    try {
      fileIo.writeSync(file.fd, text);
    } finally {
      fileIo.closeSync(file);
    }
  }

  /** 取路径中的文件名部分。 */
  static baseName(path: string): string {
    const idx: number = path.lastIndexOf('/');
    return idx >= 0 ? path.substring(idx + 1) : path;
  }
}
