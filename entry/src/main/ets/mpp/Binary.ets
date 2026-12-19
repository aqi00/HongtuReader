/**
 * 二进制读取工具与 OLE2 / CFBF 复合文档解析。
 *
 * .mpp 文件本质上是 OLE2 复合文档（[MS-CFB]）：内部是一个小型文件系统，
 * 项目数据位于 "   114" 存储下的 TBkndTask / TBkndRsc / TBkndAssn 等流中。
 */

export const FREESECT: number = 0xFFFFFFFF;
export const ENDOFCHAIN: number = 0xFFFFFFFE;
export const NOSTREAM: number = 0xFFFFFFFF;

/** 小端字节读取工具（全部带越界保护）。 */
export class Bytes {
  static u8(b: Uint8Array, o: number): number {
    if (o < 0 || o >= b.length) {
      return 0;
    }
    return b[o];
  }

  static u16(b: Uint8Array, o: number): number {
    if (o < 0 || o + 2 > b.length) {
      return 0;
    }
    return b[o] | (b[o + 1] << 8);
  }

  static u32(b: Uint8Array, o: number): number {
    if (o < 0 || o + 4 > b.length) {
      return 0;
    }
    return (b[o] | (b[o + 1] << 8) | (b[o + 2] << 16) | (b[o + 3] << 24)) >>> 0;
  }

  /** 有符号 32 位小端。 */
  static i32(b: Uint8Array, o: number): number {
    const v = Bytes.u32(b, o);
    return v >= 0x80000000 ? v - 0x100000000 : v;
  }

  /** 64 位无符号（仅用于文件大小，超出安全整数范围时按低 32 位处理）。 */
  static u64(b: Uint8Array, o: number): number {
    const low = Bytes.u32(b, o);
    const high = Bytes.u32(b, o + 4);
    return low + high * 4294967296;
  }

  /** IEEE754 双精度小端。 */
  static f64(b: Uint8Array, o: number): number {
    if (o < 0 || o + 8 > b.length) {
      return 0;
    }
    const view = new DataView(b.buffer, b.byteOffset + o, 8);
    return view.getFloat64(0, true);
  }

  static concat(parts: Uint8Array[]): Uint8Array {
    let total = 0;
    for (let i = 0; i < parts.length; i++) {
      total += parts[i].length;
    }
    const out = new Uint8Array(total);
    let offset = 0;
    for (let i = 0; i < parts.length; i++) {
      out.set(parts[i], offset);
      offset += parts[i].length;
    }
    return out;
  }

  /** UTF-16LE 解码，遇到 NUL 终止（用于 MPP 字符串字段）。 */
  static utf16le(b: Uint8Array): string {
    let out = '';
    let i = 0;
    while (i + 1 < b.length) {
      const code = b[i] | (b[i + 1] << 8);
      if (code === 0) {
        break;
      }
      out += String.fromCharCode(code);
      i += 2;
    }
    return out;
  }

  /** 单字节字符串（Latin-1 映射，遇到 NUL 终止）。 */
  static latin1(b: Uint8Array): string {
    let out = '';
    for (let i = 0; i < b.length; i++) {
      if (b[i] === 0) {
        break;
      }
      out += String.fromCharCode(b[i]);
    }
    return out;
  }

  /** Latin-1 全量映射（不截断 NUL）。 */
  static rawLatin1(b: Uint8Array): string {
    let out = '';
    for (let i = 0; i < b.length; i++) {
      out += String.fromCharCode(b[i]);
    }
    return out;
  }
}

/** 目录项名称解码（按显式长度截取，不按 NUL 终止）。 */
function decodeUtf16Len(b: Uint8Array, len: number): string {
  let out = '';
  let i = 0;
  while (i + 1 < len && i + 1 < b.length) {
    out += String.fromCharCode(b[i] | (b[i + 1] << 8));
    i += 2;
  }
  return out;
}

/** 复合文档目录项（存储 = 文件夹，流 = 文件）。 */
export class CfbfEntry {
  name: string = '';
  type: number = 0;
  left: number = NOSTREAM;
  right: number = NOSTREAM;
  child: number = NOSTREAM;
  startSector: number = 0;
  size: number = 0;
  children: Map<string, CfbfEntry> = new Map<string, CfbfEntry>();

  constructor(record: Uint8Array) {
    let nameLen = Bytes.u16(record, 64);
    if (nameLen > 64) {
      nameLen = 64;
    }
    if (nameLen >= 2) {
      this.name = decodeUtf16Len(record, nameLen - 2);
    }
    this.type = Bytes.u8(record, 66);
    this.left = Bytes.u32(record, 68);
    this.right = Bytes.u32(record, 72);
    this.child = Bytes.u32(record, 76);
    this.startSector = Bytes.u32(record, 116);
    this.size = Bytes.u64(record, 120);
  }

  isStorage(): boolean {
    return this.type === 1 || this.type === 5;
  }

  isStream(): boolean {
    return this.type === 2;
  }
}

/** OLE2 复合文档读取器。 */
export class CompoundFile {
  private data: Uint8Array;
  private sectorSize: number = 512;
  private miniSectorSize: number = 64;
  private miniStreamCutoff: number = 4096;
  private fat: number[] = [];
  private miniFat: number[] = [];
  private miniStream: Uint8Array = new Uint8Array(0);
  private entries: Array<CfbfEntry | null> = [];
  private rootEntry: CfbfEntry = new CfbfEntry(new Uint8Array(128));

  constructor(data: Uint8Array) {
    this.data = data;
    if (data.length < 512) {
      throw new Error('文件过小，不是 OLE2 复合文档');
    }
    const signature: number[] = [0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1];
    for (let i = 0; i < signature.length; i++) {
      if (data[i] !== signature[i]) {
        throw new Error('不是 OLE2 复合文档（文件签名不匹配）');
      }
    }
    const sectorShift = Bytes.u16(data, 30);
    const miniShift = Bytes.u16(data, 32);
    if (sectorShift !== 9 && sectorShift !== 12) {
      throw new Error('复合文档扇区大小非法: ' + sectorShift);
    }
    if (miniShift !== 6) {
      throw new Error('复合文档迷你扇区大小非法: ' + miniShift);
    }
    this.sectorSize = 1 << sectorShift;
    this.miniSectorSize = 1 << miniShift;
    this.miniStreamCutoff = Bytes.u32(data, 56);
    this.fat = this.buildFat();
    this.loadDirectory();
    this.loadMiniStream();
  }

  /** 按 "/" 分隔、大小写不敏感地定位目录项。 */
  entry(path: string): CfbfEntry | null {
    let current: CfbfEntry | null = this.rootEntry;
    const parts = path.split('/');
    for (let i = 0; i < parts.length; i++) {
      if (current === null) {
        return null;
      }
      const key = parts[i].toUpperCase();
      const next = current.children.get(key);
      current = next === undefined ? null : next;
    }
    return current;
  }

  /** 读取路径对应的流，不存在返回 null。 */
  stream(path: string): Uint8Array | null {
    const e = this.entry(path);
    if (e === null || !e.isStream()) {
      return null;
    }
    return this.readStream(e);
  }

  private sectorBytes(sector: number): Uint8Array {
    const offset = (sector + 1) * this.sectorSize;
    if (offset >= this.data.length) {
      throw new Error('扇区 ' + sector + ' 超出文件末尾');
    }
    const end = Math.min(offset + this.sectorSize, this.data.length);
    return this.data.subarray(offset, end);
  }

  private readChain(start: number): Uint8Array {
    const sectors: number[] = [];
    const seen = new Set<number>();
    let sector = start;
    let total = 0;
    while (sector !== ENDOFCHAIN) {
      if (seen.has(sector)) {
        throw new Error('FAT 链存在环: ' + sector);
      }
      if (sector >= this.fat.length) {
        throw new Error('FAT 链引用了非法扇区: ' + sector);
      }
      seen.add(sector);
      sectors.push(sector);
      total += this.sectorSize;
      sector = this.fat[sector];
    }
    const out = new Uint8Array(total);
    let offset = 0;
    for (let i = 0; i < sectors.length; i++) {
      const chunk = this.sectorBytes(sectors[i]);
      out.set(chunk, offset);
      offset += chunk.length;
    }
    return out;
  }

  private buildFat(): number[] {
    const fatSectors: number[] = [];
    for (let i = 0; i < 109; i++) {
      const s = Bytes.u32(this.data, 76 + i * 4);
      if (s !== FREESECT && s !== ENDOFCHAIN) {
        fatSectors.push(s);
      }
    }
    let difat = Bytes.u32(this.data, 68);
    const seen = new Set<number>();
    while (difat !== ENDOFCHAIN && difat !== FREESECT) {
      if (seen.has(difat)) {
        throw new Error('DIFAT 链存在环: ' + difat);
      }
      seen.add(difat);
      const sec = this.sectorBytes(difat);
      const count = Math.floor(sec.length / 4);
      if (count === 0) {
        break;
      }
      const next = Bytes.u32(sec, (count - 1) * 4);
      for (let i = 0; i < count - 1; i++) {
        const s = Bytes.u32(sec, i * 4);
        if (s !== FREESECT) {
          fatSectors.push(s);
        }
      }
      difat = next;
    }
    const fat: number[] = [];
    for (let i = 0; i < fatSectors.length; i++) {
      const sec = this.sectorBytes(fatSectors[i]);
      const count = Math.floor(sec.length / 4);
      for (let j = 0; j < count; j++) {
        fat.push(Bytes.u32(sec, j * 4));
      }
    }
    return fat;
  }

  private loadDirectory(): void {
    const dirBytes = this.readChain(Bytes.u32(this.data, 48));
    const count = Math.floor(dirBytes.length / 128);
    for (let i = 0; i < count; i++) {
      const record = dirBytes.subarray(i * 128, (i + 1) * 128);
      if (Bytes.u8(record, 66) === 0) {
        this.entries.push(null);
      } else {
        this.entries.push(new CfbfEntry(record));
      }
    }
    const root = this.entries.length > 0 ? this.entries[0] : null;
    if (root === null || root.type !== 5) {
      throw new Error('复合文档缺少根目录项');
    }
    this.rootEntry = root;

    const queue: LinkItem[] = [];
    if (root.child !== NOSTREAM) {
      queue.push(new LinkItem(root, root.child));
    }
    const visited = new Set<number>();
    while (queue.length > 0) {
      const item = queue.shift() as LinkItem;
      if (item.index === NOSTREAM) {
        continue;
      }
      if (visited.has(item.index)) {
        throw new Error('目录项存在环: ' + item.index);
      }
      visited.add(item.index);
      const child = item.index < this.entries.length ? this.entries[item.index] : null;
      if (child === null) {
        throw new Error('目录引用了不存在的项: ' + item.index);
      }
      item.parent.children.set(child.name.toUpperCase(), child);
      if (child.left !== NOSTREAM) {
        queue.push(new LinkItem(item.parent, child.left));
      }
      if (child.right !== NOSTREAM) {
        queue.push(new LinkItem(item.parent, child.right));
      }
      if (child.isStorage() && child.child !== NOSTREAM) {
        queue.push(new LinkItem(child, child.child));
      }
    }
  }

  private loadMiniStream(): void {
    const root = this.rootEntry;
    if (root.size === 0) {
      this.miniStream = new Uint8Array(0);
    } else {
      const chainBytes = this.readChain(root.startSector);
      this.miniStream = chainBytes.length > root.size ? chainBytes.subarray(0, root.size) : chainBytes;
    }
    this.miniFat = [];
    const numMiniFat = Bytes.u32(this.data, 64);
    const firstMiniFat = Bytes.u32(this.data, 60);
    if (numMiniFat > 0 && firstMiniFat !== ENDOFCHAIN) {
      const bytes = this.readChain(firstMiniFat);
      const count = Math.floor(bytes.length / 4);
      for (let i = 0; i < count; i++) {
        this.miniFat.push(Bytes.u32(bytes, i * 4));
      }
    }
  }

  private readStream(entry: CfbfEntry): Uint8Array {
    if (entry.size === 0) {
      return new Uint8Array(0);
    }
    if (entry.size < this.miniStreamCutoff) {
      const out = new Uint8Array(entry.size);
      let filled = 0;
      let sector = entry.startSector;
      const seen = new Set<number>();
      while (sector !== ENDOFCHAIN && filled < entry.size) {
        if (seen.has(sector) || sector >= this.miniFat.length) {
          throw new Error('miniFAT 链损坏: ' + sector);
        }
        seen.add(sector);
        const offset = sector * this.miniSectorSize;
        const available = Math.min(this.miniSectorSize, this.miniStream.length - offset);
        if (available <= 0) {
          break;
        }
        const n = Math.min(available, entry.size - filled);
        out.set(this.miniStream.subarray(offset, offset + n), filled);
        filled += n;
        sector = this.miniFat[sector];
      }
      return filled === entry.size ? out : out.subarray(0, filled);
    }
    const bytes = this.readChain(entry.startSector);
    return bytes.length > entry.size ? bytes.subarray(0, entry.size) : bytes;
  }
}

class LinkItem {
  parent: CfbfEntry;
  index: number;

  constructor(parent: CfbfEntry, index: number) {
    this.parent = parent;
    this.index = index;
  }
}

/** \x01CompObj 流解析结果：写入文件的应用程序与格式标识。 */
export class CompObjInfo {
  applicationName: string = '';
  fileFormat: string = '';
  applicationId: string = '';

  static parse(data: Uint8Array): CompObjInfo {
    const info = new CompObjInfo();
    let pos = 28;
    const first = CompObjInfo.readString(data, pos);
    info.applicationName = first.value;
    pos = first.next;
    if (first.value === 'Microsoft Project 4.0') {
      info.fileFormat = 'MSProject.MPP4';
      info.applicationId = 'MSProject.Project.4';
      return info;
    }
    const second = CompObjInfo.readString(data, pos);
    info.fileFormat = second.value;
    pos = second.next;
    const third = CompObjInfo.readString(data, pos);
    info.applicationId = third.value;
    return info;
  }

  private static readString(data: Uint8Array, pos: number): CompObjString {
    if (pos + 4 > data.length) {
      return new CompObjString('', pos);
    }
    const len = Bytes.u32(data, pos);
    if (len <= 0 || pos + 4 + len > data.length) {
      return new CompObjString('', pos + 4);
    }
    const raw = data.subarray(pos + 4, pos + 4 + len - 1);
    return new CompObjString(Bytes.rawLatin1(raw), pos + 4 + len);
  }
}

class CompObjString {
  value: string;
  next: number;

  constructor(value: string, next: number) {
    this.value = value;
    this.next = next;
  }
}
