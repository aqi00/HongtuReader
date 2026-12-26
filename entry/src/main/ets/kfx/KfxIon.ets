/**
 * Amazon Ion 1.0 二进制解码器（KFX 容器与 ENTY 实体使用）。
 * 移植自 ebook-rs: src/kfx/ion.rs
 */

export class IonKind {
  static readonly NULL: number = 0;
  static readonly BOOL: number = 1;
  static readonly INT: number = 2;
  static readonly DECIMAL: number = 3;
  static readonly SYMBOL: number = 4;
  static readonly STRING: number = 5;
  static readonly BLOB: number = 6;
  static readonly LIST: number = 7;
  static readonly STRUCT: number = 8;
  static readonly ANNOTATED: number = 9;
}

export interface IonField {
  sid: number;
  value: IonValue;
}

export class IonValue {
  kind: number = IonKind.NULL;
  boolVal: boolean = false;
  intVal: number = 0;
  strVal: string = '';
  blobVal: Uint8Array = new Uint8Array(0);
  listVal: IonValue[] = [];
  structVal: IonField[] = [];
  annots: number[] = [];
  inner: IonValue | null = null;

  /** 去掉注释包装，取得实际值。 */
  unwrap(): IonValue {
    let cur: IonValue = this;
    let guard: number = 0;
    while (cur.kind === IonKind.ANNOTATED && cur.inner !== null && guard < 32) {
      cur = cur.inner;
      guard++;
    }
    return cur;
  }

  static makeNull(): IonValue {
    return new IonValue();
  }

  static makeBool(v: boolean): IonValue {
    const val = new IonValue();
    val.kind = IonKind.BOOL;
    val.boolVal = v;
    return val;
  }

  static makeInt(v: number): IonValue {
    const val = new IonValue();
    val.kind = IonKind.INT;
    val.intVal = v;
    return val;
  }

  static makeDecimal(blob: Uint8Array): IonValue {
    const val = new IonValue();
    val.kind = IonKind.DECIMAL;
    val.blobVal = blob;
    return val;
  }

  static makeSymbol(sid: number): IonValue {
    const val = new IonValue();
    val.kind = IonKind.SYMBOL;
    val.intVal = sid;
    return val;
  }

  static makeString(s: string): IonValue {
    const val = new IonValue();
    val.kind = IonKind.STRING;
    val.strVal = s;
    return val;
  }

  static makeBlob(blob: Uint8Array): IonValue {
    const val = new IonValue();
    val.kind = IonKind.BLOB;
    val.blobVal = blob;
    return val;
  }

  static makeList(items: IonValue[]): IonValue {
    const val = new IonValue();
    val.kind = IonKind.LIST;
    val.listVal = items;
    return val;
  }

  static makeStruct(fields: IonField[]): IonValue {
    const val = new IonValue();
    val.kind = IonKind.STRUCT;
    val.structVal = fields;
    return val;
  }

  static makeAnnotated(annots: number[], inner: IonValue): IonValue {
    const val = new IonValue();
    val.kind = IonKind.ANNOTATED;
    val.annots = annots;
    val.inner = inner;
    return val;
  }

  asString(): string | null {
    const v = this.unwrap();
    return v.kind === IonKind.STRING ? v.strVal : null;
  }

  asInt(): number | null {
    const v = this.unwrap();
    return v.kind === IonKind.INT ? v.intVal : null;
  }

  asSymbol(): number | null {
    const v = this.unwrap();
    return v.kind === IonKind.SYMBOL ? v.intVal : null;
  }

  asList(): IonValue[] | null {
    const v = this.unwrap();
    return v.kind === IonKind.LIST ? v.listVal : null;
  }

  asStruct(): IonField[] | null {
    const v = this.unwrap();
    return v.kind === IonKind.STRUCT ? v.structVal : null;
  }

  field(sid: number): IonValue | null {
    const fields = this.asStruct();
    if (fields === null) {
      return null;
    }
    for (let i = 0; i < fields.length; i++) {
      if (fields[i].sid === sid) {
        return fields[i].value;
      }
    }
    return null;
  }

  hasAnnotation(sid: number): boolean {
    return this.kind === IonKind.ANNOTATED && this.annots.indexOf(sid) >= 0;
  }
}

export interface VarUIntResult {
  value: number;
  nextPos: number;
}

export interface IonDecoded {
  value: IonValue;
  consumed: number;
}

/** Ion 1.0 Binary Version Marker */
export const ION_BVM: number[] = [0xE0, 0x01, 0x00, 0xEA];

export function isIonBvm(data: Uint8Array, pos: number): boolean {
  return data.length - pos >= 4 &&
    data[pos] === ION_BVM[0] && data[pos + 1] === ION_BVM[1] &&
    data[pos + 2] === ION_BVM[2] && data[pos + 3] === ION_BVM[3];
}

/** 7-bit 大端 VarUInt，最高位 0x80 为结束标记。 */
export function readVarUInt(data: Uint8Array, pos: number, limit: number): VarUIntResult {
  let value: number = 0;
  const end = limit < data.length ? limit : data.length;
  for (let i = 0; i < 9; i++) {
    const p = pos + i;
    if (p >= end) {
      throw new Error('Truncated Ion VarUInt');
    }
    const b = data[p];
    value = value * 128 + (b & 0x7F);
    if (value > Number.MAX_SAFE_INTEGER) {
      throw new Error('Ion VarUInt overflow');
    }
    if ((b & 0x80) !== 0) {
      return { value: value, nextPos: p + 1 };
    }
  }
  throw new Error('Ion VarUInt overflow');
}

function readUintBe(data: Uint8Array, start: number, end: number): number {
  let v: number = 0;
  for (let i = start; i < end; i++) {
    v = v * 256 + data[i];
    if (v > Number.MAX_SAFE_INTEGER) {
      throw new Error('Ion UInt overflow');
    }
  }
  return v;
}

/**
 * 轻量 UTF-8 解码（避免依赖平台 kit，便于独立测试）。
 * 非法字节序列替换为 U+FFFD，与 Rust String::from_utf8_lossy 行为一致。
 */
export function utf8Decode(data: Uint8Array, start: number, length: number): string {
  const end = Math.min(data.length, start + length);
  let out: string = '';
  let i = start;
  const REPLACEMENT: string = '\uFFFD';
  while (i < end) {
    const b0 = data[i];
    if (b0 < 0x80) {
      out += String.fromCharCode(b0);
      i++;
    } else if ((b0 & 0xE0) === 0xC0 && i + 1 < end) {
      const b1 = data[i + 1];
      if ((b1 & 0xC0) === 0x80) {
        const cp = ((b0 & 0x1F) << 6) | (b1 & 0x3F);
        out += cp >= 0x80 ? String.fromCharCode(cp) : REPLACEMENT;
        i += 2;
      } else {
        out += REPLACEMENT;
        i++;
      }
    } else if ((b0 & 0xF0) === 0xE0 && i + 2 < end) {
      const b1 = data[i + 1];
      const b2 = data[i + 2];
      if ((b1 & 0xC0) === 0x80 && (b2 & 0xC0) === 0x80) {
        const cp = ((b0 & 0x0F) << 12) | ((b1 & 0x3F) << 6) | (b2 & 0x3F);
        out += (cp >= 0x800 && !(cp >= 0xD800 && cp <= 0xDFFF)) ? String.fromCharCode(cp) : REPLACEMENT;
        i += 3;
      } else {
        out += REPLACEMENT;
        i++;
      }
    } else if ((b0 & 0xF8) === 0xF0 && i + 3 < end) {
      const b1 = data[i + 1];
      const b2 = data[i + 2];
      const b3 = data[i + 3];
      if ((b1 & 0xC0) === 0x80 && (b2 & 0xC0) === 0x80 && (b3 & 0xC0) === 0x80) {
        const cp = ((b0 & 0x07) << 18) | ((b1 & 0x3F) << 12) | ((b2 & 0x3F) << 6) | (b3 & 0x3F);
        if (cp >= 0x10000 && cp <= 0x10FFFF) {
          const adj = cp - 0x10000;
          out += String.fromCharCode(0xD800 + (adj >> 10), 0xDC00 + (adj & 0x3FF));
        } else {
          out += REPLACEMENT;
        }
        i += 4;
      } else {
        out += REPLACEMENT;
        i++;
      }
    } else {
      out += REPLACEMENT;
      i++;
    }
  }
  return out;
}

/** 解码单个 Ion 二进制值。 */
export function decodeValue(data: Uint8Array, pos: number, depth: number): IonDecoded {
  if (depth > 64) {
    throw new Error('Ion nesting depth exceeded');
  }
  if (pos >= data.length) {
    throw new Error('Unexpected EOF in Ion value');
  }
  const header = data[pos];
  const typeCode = header >> 4;
  const nibble = header & 0x0F;
  let cur = pos + 1;

  // 任意类型的 null
  if (nibble === 0x0F) {
    return { value: IonValue.makeNull(), consumed: 1 };
  }
  // bool
  if (typeCode === 0x1) {
    return { value: IonValue.makeBool(nibble !== 0), consumed: 1 };
  }

  let len: number;
  if (nibble === 0x0E || (typeCode === 0xD && nibble === 0x01)) {
    const r = readVarUInt(data, cur, data.length);
    len = r.value;
    cur = r.nextPos;
  } else {
    len = nibble;
  }
  if (len < 0 || cur + len > data.length) {
    throw new Error('Truncated Ion value payload');
  }
  const payloadStart = cur;
  const payloadEnd = cur + len;
  const total = payloadEnd - pos;

  let val: IonValue;
  switch (typeCode) {
    case 0x0:
      val = IonValue.makeNull(); // NOP pad
      break;
    case 0x2:
      val = IonValue.makeInt(readUintBe(data, payloadStart, payloadEnd));
      break;
    case 0x3:
      val = IonValue.makeInt(-readUintBe(data, payloadStart, payloadEnd));
      break;
    case 0x5:
      val = IonValue.makeDecimal(data.subarray(payloadStart, payloadEnd));
      break;
    case 0x7:
      val = IonValue.makeSymbol(readUintBe(data, payloadStart, payloadEnd));
      break;
    case 0x8:
      val = IonValue.makeString(utf8Decode(data, payloadStart, len));
      break;
    case 0xA:
      val = IonValue.makeBlob(data.subarray(payloadStart, payloadEnd));
      break;
    case 0xB:
    case 0xC: {
      const items: IonValue[] = [];
      let sub = payloadStart;
      while (sub < payloadEnd) {
        const child = decodeValue(data, sub, depth + 1);
        items.push(child.value);
        sub += child.consumed;
      }
      val = IonValue.makeList(items);
      break;
    }
    case 0xD: {
      const fields: IonField[] = [];
      let sub = payloadStart;
      while (sub < payloadEnd) {
        const key = readVarUInt(data, sub, payloadEnd);
        sub = key.nextPos;
        const child = decodeValue(data, sub, depth + 1);
        fields.push({ sid: key.value, value: child.value });
        sub += child.consumed;
      }
      val = IonValue.makeStruct(fields);
      break;
    }
    case 0xE: {
      const annotLenRes = readVarUInt(data, payloadStart, payloadEnd);
      const annotEnd = annotLenRes.nextPos + annotLenRes.value;
      if (annotEnd > payloadEnd) {
        throw new Error('Truncated Ion annotation');
      }
      const annots: number[] = [];
      let sub = annotLenRes.nextPos;
      while (sub < annotEnd) {
        const a = readVarUInt(data, sub, annotEnd);
        annots.push(a.value);
        sub = a.nextPos;
      }
      const inner = decodeValue(data, annotEnd, depth + 1);
      val = IonValue.makeAnnotated(annots, inner.value);
      break;
    }
    default:
      val = IonValue.makeBlob(data.subarray(payloadStart, payloadEnd));
      break;
  }
  return { value: val, consumed: total };
}

/** 解码以 Ion BVM 开头的完整二进制流。 */
export function decodeStream(data: Uint8Array): IonValue[] {
  if (!isIonBvm(data, 0)) {
    throw new Error('Missing Ion 1.0 BVM');
  }
  const out: IonValue[] = [];
  let pos = 4;
  while (pos < data.length) {
    const decoded = decodeValue(data, pos, 0);
    pos += decoded.consumed;
    if (decoded.value.kind !== IonKind.NULL || decoded.consumed === 1) {
      out.push(decoded.value);
    }
  }
  return out;
}

/** XML/HTML 文本转义。 */
export function xmlEscape(s: string): string {
  let out: string = '';
  for (let i = 0; i < s.length; i++) {
    const c = s.charAt(i);
    if (c === '&') {
      out += '&amp;';
    } else if (c === '<') {
      out += '&lt;';
    } else if (c === '>') {
      out += '&gt;';
    } else if (c === '"') {
      out += '&quot;';
    } else if (c === '\'') {
      out += '&#39;';
    } else {
      out += c;
    }
  }
  return out;
}
