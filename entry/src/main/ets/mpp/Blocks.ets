import { Bytes } from './Binary';

/**
 * MPP 数据块解析（移植自 mpp-reader-ruby 的 blocks / MPXJ 的
 * Props14 / VarMeta12 / Var2Data / FixedMeta / FixedData）。
 */

/** Props 块：整数键 → 原始字节值，用于项目级配置与字段映射定义。 */
export class Props {
  private map: Map<number, Uint8Array> = new Map<number, Uint8Array>();

  constructor(data: Uint8Array) {
    const count = Bytes.u16(data, 12);
    let pos = 16;
    for (let i = 0; i < count; i++) {
      if (pos + 12 > data.length) {
        break;
      }
      const size = Bytes.u32(data, pos);
      const key = Bytes.u32(data, pos + 4);
      pos += 12;
      if (size < 1 || pos + size > data.length) {
        break;
      }
      this.map.set(key, data.subarray(pos, pos + size));
      pos += size + (size % 2 === 1 ? 1 : 0);
    }
  }

  bytes(key: number): Uint8Array | null {
    const value = this.map.get(key);
    return value === undefined ? null : value;
  }

  has(key: number): boolean {
    return this.map.has(key);
  }

  int(key: number): number {
    const value = this.map.get(key);
    if (value === undefined || value.length < 4) {
      return 0;
    }
    return Bytes.u32(value, 0);
  }

  short(key: number): number {
    const value = this.map.get(key);
    if (value === undefined || value.length < 2) {
      return 0;
    }
    return Bytes.u16(value, 0);
  }

  unicodeString(key: number): string {
    const value = this.map.get(key);
    if (value === undefined) {
      return '';
    }
    return Bytes.utf16le(value);
  }
}

/** VarMeta：Var2Data 的索引，记录 (unique_id, type) → 偏移。 */
export class VarMeta {
  private table: Map<number, Map<number, number>> = new Map<number, Map<number, number>>();

  constructor(data: Uint8Array) {
    const magic = Bytes.u32(data, 0);
    if (magic !== 0 && magic !== 0xFADFADBA) {
      throw new Error('VarMeta 魔数非法: 0x' + magic.toString(16));
    }
    const itemCount = Bytes.u32(data, 8);
    let pos = 24;
    for (let i = 0; i < itemCount; i++) {
      if (pos + 12 > data.length) {
        break;
      }
      const uniqueId = Bytes.u32(data, pos);
      const offset = Bytes.u32(data, pos + 4);
      const type = Bytes.u16(data, pos + 8);
      let entry = this.table.get(uniqueId);
      if (entry === undefined) {
        entry = new Map<number, number>();
        this.table.set(uniqueId, entry);
      }
      entry.set(type, offset);
      pos += 12;
    }
  }

  uniqueIds(): number[] {
    const ids: number[] = [];
    this.table.forEach((value: Map<number, number>, key: number) => {
      ids.push(key);
    });
    ids.sort((a: number, b: number) => a - b);
    return ids;
  }

  has(uniqueId: number): boolean {
    return this.table.has(uniqueId);
  }

  offset(uniqueId: number, type: number): number {
    const entry = this.table.get(uniqueId);
    if (entry === undefined) {
      return -1;
    }
    const offset = entry.get(type);
    return offset === undefined ? -1 : offset;
  }
}

/** Var2Data：变长字段值，每项为 u32 长度 + 负载。 */
export class Var2Data {
  private meta: VarMeta;
  private data: Uint8Array;

  constructor(meta: VarMeta, data: Uint8Array) {
    this.meta = meta;
    this.data = data;
  }

  bytes(uniqueId: number, type: number): Uint8Array | null {
    const offset = this.meta.offset(uniqueId, type);
    if (offset < 0 || offset + 4 > this.data.length) {
      return null;
    }
    const size = Bytes.u32(this.data, offset);
    if (offset + 4 + size > this.data.length) {
      return null;
    }
    return this.data.subarray(offset + 4, offset + 4 + size);
  }

  /** 单字节 NUL 终止字符串（备注字段），以 Latin-1 字符形式保留原始字节。 */
  byteString(uniqueId: number, type: number): string {
    const value = this.bytes(uniqueId, type);
    if (value === null) {
      return '';
    }
    return Bytes.latin1(value);
  }

  /** UTF-16LE 字符串。 */
  string(uniqueId: number, type: number): string {
    const value = this.bytes(uniqueId, type);
    if (value === null) {
      return '';
    }
    return Bytes.utf16le(value);
  }
}

/** FixedMeta：FixedData 的索引。 */
export class FixedMeta {
  static readonly MAGIC: number = 0xFADFADBA;
  static readonly HEADER_SIZE: number = 16;

  headerItemCount: number = 0;
  itemCount: number = 0;
  private items: Uint8Array[] = [];

  constructor(data: Uint8Array, itemSize: number) {
    const magic = Bytes.u32(data, 0);
    if (magic !== FixedMeta.MAGIC) {
      throw new Error('FixedMeta 魔数非法: 0x' + magic.toString(16));
    }
    this.headerItemCount = Bytes.u32(data, 8);
    this.itemCount = Math.floor((data.length - FixedMeta.HEADER_SIZE) / itemSize);
    for (let i = 0; i < this.itemCount; i++) {
      const start = FixedMeta.HEADER_SIZE + i * itemSize;
      this.items.push(data.subarray(start, start + itemSize));
    }
  }

  /**
   * 部分块（如 Fixed2Meta）的条目大小随版本变化，选择一个能整除块大小、
   * 且条目数与兄弟块一致的候选值。
   */
  static withDerivedItemSize(data: Uint8Array, candidates: number[], siblingItemCount: number): FixedMeta {
    const available = data.length - FixedMeta.HEADER_SIZE;
    const headerCount = Bytes.u32(data, 8);
    let chosen = -1;
    let bestDistance = -1;
    for (let i = 0; i < candidates.length; i++) {
      const size = candidates[i];
      if (available % size !== 0) {
        continue;
      }
      if (Math.floor(available / size) === siblingItemCount) {
        chosen = size;
        break;
      }
      const distance = headerCount * size - available;
      if (distance <= 0 && distance > bestDistance) {
        chosen = size;
        bestDistance = distance;
      }
    }
    const finalSize = chosen < 0 ? candidates[0] : chosen;
    return new FixedMeta(data, finalSize);
  }

  item(index: number): Uint8Array | null {
    if (index < 0 || index >= this.items.length) {
      return null;
    }
    return this.items[index];
  }

  itemOffset(index: number): number {
    const item = this.item(index);
    if (item === null) {
      return -1;
    }
    return Bytes.u32(item, 4);
  }
}

/**
 * FixedData：定长记录。
 * - 由 FixedMeta 偏移定位，记录从本项偏移跨到下一项偏移（最后一项到块尾）；
 * - 或已知固定记录长度；
 * - 或由 Meta 偏移定位但记录长度固定。
 */
export class FixedData {
  itemCount: number = 0;
  private items: Array<Uint8Array | null> = [];
  private offsets: number[] = [];

  constructor(data: Uint8Array, meta: FixedMeta | null, fixedItemSize: number, maxExpectedSize: number) {
    if (meta === null) {
      this.initFixedSize(data, fixedItemSize);
    } else if (fixedItemSize > 0) {
      this.initMetaOffsetsWithSize(meta, data, fixedItemSize);
    } else {
      this.initFromMeta(meta, data, maxExpectedSize);
    }
  }

  static fixedSize(data: Uint8Array, itemSize: number): FixedData {
    return new FixedData(data, null, itemSize, 0);
  }

  static metaOffsetsWithSize(meta: FixedMeta, data: Uint8Array, itemSize: number): FixedData {
    return new FixedData(data, meta, itemSize, 0);
  }

  static fromMeta(meta: FixedMeta, data: Uint8Array, maxExpectedSize: number): FixedData {
    return new FixedData(data, meta, 0, maxExpectedSize);
  }

  item(index: number): Uint8Array | null {
    if (index < 0 || index >= this.items.length) {
      return null;
    }
    return this.items[index];
  }

  indexFromOffset(offset: number): number {
    for (let i = 0; i < this.offsets.length; i++) {
      if (this.offsets[i] === offset) {
        return i;
      }
    }
    return -1;
  }

  private initFixedSize(data: Uint8Array, itemSize: number): void {
    if (itemSize <= 0) {
      this.itemCount = 0;
      return;
    }
    this.itemCount = Math.floor(data.length / itemSize);
    for (let i = 0; i < this.itemCount; i++) {
      this.offsets.push(i * itemSize);
      this.items.push(data.subarray(i * itemSize, (i + 1) * itemSize));
    }
  }

  private initMetaOffsetsWithSize(meta: FixedMeta, data: Uint8Array, itemSize: number): void {
    this.itemCount = meta.itemCount;
    for (let i = 0; i < this.itemCount; i++) {
      this.offsets.push(-1);
      this.items.push(null);
    }
    for (let i = 0; i < this.itemCount; i++) {
      const offset = meta.itemOffset(i);
      if (offset < 0 || offset > data.length) {
        continue;
      }
      const size = Math.min(itemSize, data.length - offset);
      if (size > 0) {
        this.offsets[i] = offset;
        this.items[i] = data.subarray(offset, offset + size);
      }
    }
  }

  private initFromMeta(meta: FixedMeta, data: Uint8Array, maxExpectedSize: number): void {
    this.itemCount = meta.itemCount;
    for (let i = 0; i < this.itemCount; i++) {
      this.offsets.push(-1);
      this.items.push(null);
    }
    for (let i = 0; i < this.itemCount; i++) {
      const offset = meta.itemOffset(i);
      if (offset < 0 || offset > data.length) {
        continue;
      }
      let size: number;
      if (i + 1 === this.itemCount) {
        size = data.length - offset;
      } else {
        const next = meta.itemOffset(i + 1);
        size = next - offset;
      }
      const available = data.length - offset;
      if (size < 0 || size > available) {
        size = maxExpectedSize === 0 ? available : Math.min(maxExpectedSize, available);
      }
      if (maxExpectedSize !== 0 && size > maxExpectedSize) {
        size = maxExpectedSize;
      }
      if (size > 0) {
        this.offsets[i] = offset;
        this.items[i] = data.subarray(offset, offset + size);
      }
    }
  }
}
