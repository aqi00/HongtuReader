/** PDB 阅读器用到的文件工具。 */
import { fileIo } from '@kit.CoreFileKit';

export class PdbFileUtil {

  static ensureDir(path: string): void {
    try {
      if (fileIo.accessSync(path)) {
        return;
      }
    } catch (e) {
      // 不存在则继续创建
    }
    const idx: number = path.lastIndexOf('/');
    const parent: string = idx > 0 ? path.substring(0, idx) : '';
    if (parent.length > 0 && parent !== path) {
      PdbFileUtil.ensureDir(parent);
    }
    try {
      fileIo.mkdirSync(path);
    } catch (e) {
      console.info('PdbFileUtil.mkdirSync failed', path);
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

  static readBytes(pathOrUri: string): Uint8Array {
    const file = fileIo.openSync(pathOrUri, fileIo.OpenMode.READ_ONLY);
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
  }

  static writeBytes(path: string, data: Uint8Array): void {
    const file = fileIo.openSync(path,
      fileIo.OpenMode.CREATE | fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.TRUNC);
    try {
      if (data.length > 0) {
        fileIo.writeSync(file.fd, data.buffer as ArrayBuffer);
      }
    } finally {
      fileIo.closeSync(file);
    }
  }

  static writeText(path: string, text: string): void {
    const file = fileIo.openSync(path,
      fileIo.OpenMode.CREATE | fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.TRUNC);
    try {
      fileIo.writeSync(file.fd, text);
    } finally {
      fileIo.closeSync(file);
    }
  }

  static fileName(pathOrUri: string): string {
    let name: string = pathOrUri;
    const slash: number = Math.max(name.lastIndexOf('/'), name.lastIndexOf('\\'));
    if (slash >= 0) {
      name = name.substring(slash + 1);
    }
    const q: number = name.indexOf('?');
    if (q >= 0) {
      name = name.substring(0, q);
    }
    return name;
  }
}
