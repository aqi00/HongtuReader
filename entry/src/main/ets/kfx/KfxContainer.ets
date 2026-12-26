/**
 * KFX CONT 容器解析器。
 * 移植自 ebook-rs: src/kfx/container.rs
 */
import { IonValue, decodeStream, isIonBvm } from './KfxIon';
import { KfxSymbols } from './KfxSymbols';

export const KFX_MAGIC_CONT: string = 'CONT';
export const KFX_HEADER_LEN: number = 18;

export class KfxIndexEntry {
  entityId: number = 0;
  typeId: number = 0;
  offset: number = 0;
  length: number = 0;
}

function readU32Le(data: Uint8Array, pos: number): number {
  return data[pos] | (data[pos + 1] << 8) | (data[pos + 2] << 16) | (data[pos + 3] << 24);
}

function readU64LeAsNumber(data: Uint8Array, pos: number): number {
  let v: number = 0;
  for (let i = 7; i >= 0; i--) {
    v = v * 256 + data[pos + i];
    if (v > Number.MAX_SAFE_INTEGER) {
      throw new Error('KFX index offset/length overflow');
    }
  }
  return v;
}

function containsAscii(data: Uint8Array, needle: string): boolean {
  if (needle.length === 0 || data.length < needle.length) {
    return false;
  }
  const first = needle.charCodeAt(0);
  const max = data.length - needle.length;
  for (let i = 0; i <= max; i++) {
    if (data[i] !== first) {
      continue;
    }
    let matched = true;
    for (let j = 1; j < needle.length; j++) {
      if (data[i + j] !== needle.charCodeAt(j)) {
        matched = false;
        break;
      }
    }
    if (matched) {
      return true;
    }
  }
  return false;
}

export class KfxContainer {
  version: number = 0;
  headerLen: number = 0;
  isIonContainer: boolean = false;
  docSymbols: string[] = [];
  indexEntries: KfxIndexEntry[] = [];
  payloadStart: number = 0;
  payload: Uint8Array = new Uint8Array(0);

  static isKfx(bytes: Uint8Array): boolean {
    return bytes.length >= 4 &&
      bytes[0] === 0x43 && bytes[1] === 0x4F &&
      bytes[2] === 0x4E && bytes[3] === 0x54; // "CONT"
  }

  /** 根据索引项取原始字节（兼容绝对偏移与相对 payload 偏移两种布局）。 */
  entryPayload(entry: KfxIndexEntry): Uint8Array | null {
    const off = entry.offset;
    const len = entry.length;
    if (off < 0 || len < 0) {
      return null;
    }
    if (off + len <= this.payload.length) {
      return this.payload.subarray(off, off + len);
    }
    if (off >= this.payloadStart) {
      const relOff = off - this.payloadStart;
      if (relOff + len <= this.payload.length) {
        return this.payload.subarray(relOff, relOff + len);
      }
    }
    return null;
  }

  static parse(bytes: Uint8Array): KfxContainer {
    if (!KfxContainer.isKfx(bytes)) {
      throw new Error('Invalid KFX container magic bytes');
    }
    if (bytes.length < KFX_HEADER_LEN) {
      throw new Error('Truncated KFX container header');
    }
    if (containsAscii(bytes, '$DRM') || containsAscii(bytes, 'DRM_V1') ||
      containsAscii(bytes, 'DRM_V2') || containsAscii(bytes, 'kfx_drm')) {
      throw new Error('Book is protected by Amazon KFX DRM encryption. Please remove DRM to read this book.');
    }

    const container = new KfxContainer();
    container.version = bytes[4] | (bytes[5] << 8);
    container.headerLen = readU32Le(bytes, 6);
    const fieldA = readU32Le(bytes, 10);
    const fieldB = readU32Le(bytes, 14);

    let currOffset = fieldA > 0 ? fieldA : KFX_HEADER_LEN;
    let indexCount = fieldB;

    // Ion 容器：header 中 fieldA..fieldA+fieldB 是 container_info Ion 流
    if (fieldB >= 4 && fieldA + fieldB <= bytes.length && isIonBvm(bytes, fieldA)) {
      const values = decodeStream(bytes.subarray(fieldA, fieldA + fieldB));
      if (values.length > 0) {
        const info: IonValue = values[0];
        container.isIonContainer = true;
        const idxOff = info.field(KfxSymbols.INDEX_TABLE_OFFSET)?.asInt() ?? null;
        const idxLen = info.field(KfxSymbols.INDEX_TABLE_LENGTH)?.asInt() ?? null;
        if (idxOff !== null && idxLen !== null) {
          currOffset = idxOff;
          indexCount = Math.floor(idxLen / 24);
        } else {
          indexCount = 0;
        }
        const symOff = info.field(KfxSymbols.DOC_SYMBOL_OFFSET)?.asInt() ?? null;
        const symLen = info.field(KfxSymbols.DOC_SYMBOL_LENGTH)?.asInt() ?? null;
        if (symOff !== null && symLen !== null && symLen >= 4 &&
          symOff >= 0 && symOff + symLen <= bytes.length) {
          container.docSymbols = KfxContainer.parseDocSymbols(bytes.subarray(symOff, symOff + symLen));
        }
      }
    }

    const maxEntries = bytes.length > KFX_HEADER_LEN ? Math.floor((bytes.length - KFX_HEADER_LEN) / 24) : 0;
    const count = Math.min(Math.max(indexCount, 0), maxEntries);
    for (let i = 0; i < count; i++) {
      if (currOffset + 24 > bytes.length) {
        break;
      }
      const entry = new KfxIndexEntry();
      entry.entityId = readU32Le(bytes, currOffset);
      entry.typeId = readU32Le(bytes, currOffset + 4);
      entry.offset = readU64LeAsNumber(bytes, currOffset + 8);
      entry.length = readU64LeAsNumber(bytes, currOffset + 16);
      container.indexEntries.push(entry);
      currOffset += 24;
    }

    container.payloadStart = container.isIonContainer
      ? container.headerLen
      : Math.max(container.headerLen, currOffset);
    if (container.payloadStart < bytes.length) {
      container.payload = bytes.subarray(container.payloadStart);
    }
    return container;
  }

  private static parseDocSymbols(bytes: Uint8Array): string[] {
    const out: string[] = [];
    const values = decodeStream(bytes);
    for (let i = 0; i < values.length; i++) {
      const list = values[i].field(KfxSymbols.SYM_ION_SYMBOL_TABLE_FIELD)?.asList() ?? null;
      if (list !== null) {
        for (let j = 0; j < list.length; j++) {
          const s = list[j].asString();
          if (s !== null) {
            out.push(s);
          }
        }
      }
    }
    return out;
  }
}
