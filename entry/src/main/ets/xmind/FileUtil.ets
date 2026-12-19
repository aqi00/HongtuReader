/**
 * 文件工具：统一封装 fileIo 的读写、目录创建与文本解码。
 */
import { fileIo } from '@kit.CoreFileKit';
import { util } from '@kit.ArkTS';

export class FileUtil {

  /** 递归创建目录（已存在则跳过）。 */
  static ensureDir(path: string): void {
    if (path === '') {
      return;
    }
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
      // 并发创建时忽略
      console.info('FileUtil.mkdirSync failed: ' + path);
    }
  }

  static exists(path: string): boolean {
    try {
      return fileIo.accessSync(path);
    } catch (e) {
      return false;
    }
  }

  /** 覆盖写入字节数组。 */
  static writeBytes(path: string, data: Uint8Array): void {
    const file = fileIo.openSync(path,
      fileIo.OpenMode.CREATE | fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.TRUNC);
    try {
      if (data.length > 0) {
        // Uint8Array 可能是 subarray 视图，必须先复制保证 buffer 从 0 开始
        const copy = new Uint8Array(data.length);
        copy.set(data);
        fileIo.writeSync(file.fd, copy.buffer as ArrayBuffer);
      }
    } finally {
      fileIo.closeSync(file);
    }
  }

  /** 覆盖写入 UTF-8 文本（HTML 等）。 */
  static writeText(path: string, text: string): void {
    const file = fileIo.openSync(path,
      fileIo.OpenMode.CREATE | fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.TRUNC);
    try {
      fileIo.writeSync(file.fd, text);
    } finally {
      fileIo.closeSync(file);
    }
  }

  /** 读取整个文件为字节数组（支持 file:// / datashare:// 等 URI）。 */
  static readBytes(path: string): Uint8Array {
    const file = fileIo.openSync(path, fileIo.OpenMode.READ_ONLY);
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

  /** 读取 UTF-8 文本并去掉 BOM。 */
  static readText(path: string): string {
    const bytes = FileUtil.readBytes(path);
    if (bytes.length === 0) {
      return '';
    }
    return FileUtil.decodeUtf8(bytes);
  }

  /** UTF-8 字节转字符串。 */
  static decodeUtf8(bytes: Uint8Array): string {
    const decoder = util.TextDecoder.create('utf-8');
    let text = '';
    try {
      text = decoder.decodeToString(bytes);
    } catch (e) {
      text = decoder.decode(bytes);
    }
    if (text.length > 0 && text.charCodeAt(0) === 0xFEFF) {
      text = text.substring(1);
    }
    return text;
  }

  /** 取路径中的文件名。 */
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
