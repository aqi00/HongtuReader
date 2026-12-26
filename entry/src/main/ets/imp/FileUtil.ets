/**
 * 沙箱文件工具（对应 DocxApp 中的 docx/FileUtil.ets）。
 */
import { fileIo } from '@kit.CoreFileKit';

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
      console.info('FileUtil.ensureDir failed: ' + path + ' ' + String(e));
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

  /** 清空目录中的普通文件（用于切换书籍时清理旧图片）。 */
  static clearFiles(dir: string): void {
    try {
      if (!fileIo.accessSync(dir)) return;
      const names: string[] = fileIo.listFileSync(dir);
      for (let i: number = 0; i < names.length; i++) {
        try {
          const full: string = dir + '/' + names[i];
          if (!fileIo.statSync(full).isDirectory()) {
            fileIo.unlinkSync(full);
          }
        } catch (e) {
          // 忽略单个文件删除失败
        }
      }
    } catch (e) {
      console.info('FileUtil.clearFiles failed: ' + dir + ' ' + String(e));
    }
  }

  /** 覆盖写入字节。 */
  static writeBytes(path: string, data: Uint8Array): void {
    try {
      const file = fileIo.openSync(path,
        fileIo.OpenMode.CREATE | fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.TRUNC);
      try {
        if (data.length > 0) {
          // subarray 的 buffer 可能带有 byteOffset，复制成独立 buffer 再写
          const copy: Uint8Array = new Uint8Array(data);
          fileIo.writeSync(file.fd, copy.buffer as ArrayBuffer);
        }
      } finally {
        fileIo.closeSync(file);
      }
    } catch (e) {
      console.error('FileUtil.writeBytes failed: ' + path + ' ' + String(e));
    }
  }

  /** 覆盖写入文本（UTF-8）。 */
  static writeText(path: string, text: string): void {
    try {
      const file = fileIo.openSync(path,
        fileIo.OpenMode.CREATE | fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.TRUNC);
      try {
        fileIo.writeSync(file.fd, text);
      } finally {
        fileIo.closeSync(file);
      }
    } catch (e) {
      console.error('FileUtil.writeText failed: ' + path + ' ' + String(e));
    }
  }

  /** 读取整个文件为字节数组。 */
  static readBytes(path: string): Uint8Array {
    try {
      const file = fileIo.openSync(path, fileIo.OpenMode.READ_ONLY);
      try {
        const size: number = fileIo.statSync(file.fd).size;
        const data: Uint8Array = new Uint8Array(size);
        if (size > 0) {
          fileIo.readSync(file.fd, data.buffer as ArrayBuffer);
        }
        return data;
      } finally {
        fileIo.closeSync(file);
      }
    } catch (e) {
      throw new Error('读取文件失败: ' + String(e));
    }
  }

  /** 取路径中的文件名部分。 */
  static baseName(path: string): string {
    const idx: number = Math.max(path.lastIndexOf('/'), path.lastIndexOf('\\'));
    return idx >= 0 ? path.substring(idx + 1) : path;
  }
}
