/*
 * MsgParser.ets
 *
 * Pure ArkTS Outlook MSG (.msg) parser.
 *
 * References:
 *  - [MS-CFB]  Compound File Binary Format (OLE2 container)
 *  - [MS-OXMSG] Outlook Message File Format (__substg1.0_<propId><propType> streams)
 *  - [MS-OXRTFCP] RTF compression algorithm (LZFu) for PidTagRtfCompressed
 *  - [MS-OXRTFEX] Encapsulated HTML in RTF (\fromhtml1 / \htmltag / \htmlrtf)
 *
 * No native deps, no WASM, no network IO.
 */

import { fileIo } from '@kit.CoreFileKit';
import { AttachmentInfo, MailHeader, ParseResult } from './MailParser';
import {
  base64FromBytes,
  buildEmailBodyHtml,
  bytesToString,
  readAllBytes,
  replaceUnresolvedCidImages,
  resolveCid,
  safeFileName,
  textToHtml,
  writeBytesToFile
} from './MailParser';

const CFB_HEADER_LEN = 512;
const ENDOFCHAIN = 0xFFFFFFFE;
const FREESECT = 0xFFFFFFFF;
const NOSTREAM = 0xFFFFFFFF;
const NO_LIMIT = 0x7FFFFFFF;
const MINI_STREAM_CUTOFF = 4096;
const SUBSTG_PREFIX = '__substg1.0_';

/* ============================================================
 * Binary helpers
 * ============================================================ */

function readU16(b: Uint8Array, off: number): number {
  if (off < 0 || off + 1 >= b.length) return 0;
  return b[off] | (b[off + 1] << 8);
}

function readU32(b: Uint8Array, off: number): number {
  if (off < 0 || off + 3 >= b.length) return 0;
  return ((b[off] | (b[off + 1] << 8) | (b[off + 2] << 16) | (b[off + 3] << 24)) >>> 0);
}

function readU64(b: Uint8Array, off: number): number {
  const lo = readU32(b, off);
  const hi = readU32(b, off + 4);
  return hi * 4294967296 + lo;
}

function asciiBytes(s: string): Uint8Array {
  const out = new Uint8Array(s.length);
  for (let i = 0; i < s.length; i++) {
    out[i] = s.charCodeAt(i) & 0xFF;
  }
  return out;
}

function isAsciiLetter(c: string): boolean {
  if (!c) return false;
  const code = c.charCodeAt(0);
  return (code >= 65 && code <= 90) || (code >= 97 && code <= 122);
}

function latin1ToString(bytes: Uint8Array): string {
  const chunks: string[] = [];
  let buf = '';
  for (let i = 0; i < bytes.length; i++) {
    buf += String.fromCharCode(bytes[i]);
    if (buf.length >= 4096) {
      chunks.push(buf);
      buf = '';
    }
  }
  if (buf.length > 0) chunks.push(buf);
  return chunks.join('');
}

function decodeUtf16LE(bytes: Uint8Array, start: number, end: number): string {
  const chunks: string[] = [];
  let buf = '';
  let i = start;
  while (i + 1 < end) {
    buf += String.fromCharCode(bytes[i] | (bytes[i + 1] << 8));
    if (buf.length >= 4096) {
      chunks.push(buf);
      buf = '';
    }
    i += 2;
  }
  if (buf.length > 0) chunks.push(buf);
  return chunks.join('');
}

function cleanString(v: string): string {
  return v.replace(/\u0000/g, '');
}

/* ============================================================
 * CFB (Compound File Binary) reader
 * ============================================================ */

interface CfbEntry {
  index: number;
  name: string;
  type: number;      // 1 = storage, 2 = stream, 5 = root
  left: number;
  right: number;
  child: number;
  start: number;
  size: number;
  path: string;
}

class CfbReader {
  private data: Uint8Array;
  private version: number = 3;
  private sectorSize: number = 512;
  private miniSectorSize: number = 64;
  private miniCutoff: number = MINI_STREAM_CUTOFF;
  private fat: number[] = [];
  private miniFat: number[] = [];
  private miniStream: Uint8Array = new Uint8Array(0);
  private entries: CfbEntry[] = [];
  private pathMap: Map<string, CfbEntry> = new Map();
  private childrenMap: Map<string, CfbEntry[]> = new Map();

  constructor(data: Uint8Array) {
    this.data = data;
    if (data.length < CFB_HEADER_LEN) throw new Error('MSG 文件过短');
    if (!CfbReader.hasCfbMagic(data)) throw new Error('不是有效的 Outlook MSG（OLE2）文件');
    this.version = readU16(data, 0x1A);
    const secShift = readU16(data, 0x1E);
    const miniShift = readU16(data, 0x20);
    if (secShift < 7 || secShift > 16) throw new Error('非法的扇区大小');
    this.sectorSize = 1 << secShift;
    this.miniSectorSize = 1 << miniShift;
    this.miniCutoff = readU32(data, 0x38);
    if (this.miniCutoff === 0) this.miniCutoff = MINI_STREAM_CUTOFF;
    this.buildFat();
    this.parseDirectory(readU32(data, 0x30));
    this.buildMiniFatAndStream(readU32(data, 0x3C), readU32(data, 0x40));
    this.buildTree();
  }

  static hasCfbMagic(b: Uint8Array): boolean {
    return b.length >= 8 && b[0] === 0xD0 && b[1] === 0xCF && b[2] === 0x11 && b[3] === 0xE0 &&
      b[4] === 0xA1 && b[5] === 0xB1 && b[6] === 0x1A && b[7] === 0xE1;
  }

  private readSector(sid: number): Uint8Array {
    const off = (sid + 1) * this.sectorSize;
    if (off < 0 || off >= this.data.length) return new Uint8Array(0);
    const end = Math.min(off + this.sectorSize, this.data.length);
    return this.data.subarray(off, end);
  }

  private buildFat(): void {
    const data = this.data;
    const fatSectorIds: number[] = [];
    for (let i = 0; i < 109; i++) {
      const sid = readU32(data, 0x4C + i * 4);
      if (sid !== FREESECT && sid !== ENDOFCHAIN && sid < 0xFFFFFFFC) fatSectorIds.push(sid);
    }
    const numFatSectors = readU32(data, 0x2C);
    const entriesPerSector = Math.floor(this.sectorSize / 4);
    let difatSector = readU32(data, 0x44);
    let guard = 0;
    while (difatSector !== ENDOFCHAIN && difatSector !== FREESECT &&
      difatSector < 0xFFFFFFFC && guard < 4096 && fatSectorIds.length < numFatSectors) {
      guard++;
      const sec = this.readSector(difatSector);
      if (sec.length < entriesPerSector * 4) break;
      for (let i = 0; i < entriesPerSector - 1; i++) {
        const sid = readU32(sec, i * 4);
        if (sid !== FREESECT && sid !== ENDOFCHAIN && sid < 0xFFFFFFFC) fatSectorIds.push(sid);
      }
      difatSector = readU32(sec, (entriesPerSector - 1) * 4);
    }
    const fatCount = numFatSectors > 0 ? Math.min(numFatSectors, fatSectorIds.length) : fatSectorIds.length;
    const fat: number[] = [];
    for (let i = 0; i < fatCount; i++) {
      const sec = this.readSector(fatSectorIds[i]);
      const n = Math.min(entriesPerSector, Math.floor(sec.length / 4));
      for (let j = 0; j < n; j++) {
        fat.push(readU32(sec, j * 4));
      }
    }
    this.fat = fat;
  }

  private readChain(start: number, size: number): Uint8Array {
    if (start >= 0xFFFFFFFC || size <= 0) return new Uint8Array(0);
    const chunks: Uint8Array[] = [];
    let total = 0;
    let sid = start;
    const seen = new Set<number>();
    while (sid < 0xFFFFFFFC && sid < this.fat.length && !seen.has(sid) && total < size) {
      seen.add(sid);
      const sec = this.readSector(sid);
      if (sec.length === 0) break;
      chunks.push(sec);
      total += sec.length;
      sid = this.fat[sid];
    }
    const outLen = Math.min(total, size);
    const out = new Uint8Array(outLen);
    let pos = 0;
    for (let i = 0; i < chunks.length && pos < outLen; i++) {
      const take = Math.min(chunks[i].length, outLen - pos);
      out.set(chunks[i].subarray(0, take), pos);
      pos += take;
    }
    return out;
  }

  private parseDirectory(firstDir: number): void {
    const dirBytes = this.readChain(firstDir, NO_LIMIT);
    const count = Math.floor(dirBytes.length / 128);
    const entries: CfbEntry[] = [];
    for (let i = 0; i < count; i++) {
      const base = i * 128;
      const nameLen = readU16(dirBytes, base + 0x40);
      const type = dirBytes[base + 0x42];
      let name = '';
      if (nameLen >= 2) {
        const charEnd = Math.min(base + nameLen - 2, base + 64);
        name = decodeUtf16LE(dirBytes, base, charEnd);
      }
      const size = this.version === 3 ? readU32(dirBytes, base + 0x78) : readU64(dirBytes, base + 0x78);
      const entry: CfbEntry = {
        index: i,
        name: name,
        type: type,
        left: readU32(dirBytes, base + 0x44),
        right: readU32(dirBytes, base + 0x48),
        child: readU32(dirBytes, base + 0x4C),
        start: readU32(dirBytes, base + 0x74),
        size: size,
        path: ''
      };
      entries.push(entry);
    }
    this.entries = entries;
  }

  private buildMiniFatAndStream(firstMiniFat: number, numMiniFat: number): void {
    const entriesPerSector = Math.floor(this.sectorSize / 4);
    if (firstMiniFat < 0xFFFFFFFC && numMiniFat > 0) {
      const bytes = this.readChain(firstMiniFat, numMiniFat * entriesPerSector * 4);
      const n = Math.floor(bytes.length / 4);
      const miniFat: number[] = [];
      for (let i = 0; i < n; i++) {
        miniFat.push(readU32(bytes, i * 4));
      }
      this.miniFat = miniFat;
    }
    if (this.entries.length > 0) {
      const root = this.entries[0];
      if (root.size > 0 && root.start < 0xFFFFFFFC) {
        this.miniStream = this.readChain(root.start, root.size);
      }
    }
  }

  private readEntryData(entry: CfbEntry): Uint8Array {
    if (entry.type !== 2 || entry.size <= 0) return new Uint8Array(0);
    if (entry.size < this.miniCutoff) {
      const chunks: Uint8Array[] = [];
      let total = 0;
      let sid = entry.start;
      const seen = new Set<number>();
      while (sid < this.miniFat.length && sid < 0xFFFFFFFC && !seen.has(sid) && total < entry.size) {
        seen.add(sid);
        const off = sid * this.miniSectorSize;
        if (off >= this.miniStream.length) break;
        const sec = this.miniStream.subarray(off, Math.min(off + this.miniSectorSize, this.miniStream.length));
        chunks.push(sec);
        total += sec.length;
        sid = this.miniFat[sid];
      }
      const outLen = Math.min(total, entry.size);
      const out = new Uint8Array(outLen);
      let pos = 0;
      for (let i = 0; i < chunks.length && pos < outLen; i++) {
        const take = Math.min(chunks[i].length, outLen - pos);
        out.set(chunks[i].subarray(0, take), pos);
        pos += take;
      }
      return out;
    }
    return this.readChain(entry.start, entry.size);
  }

  private buildTree(): void {
    if (this.entries.length === 0) return;
    const root = this.entries[0];
    if (root.type !== 5) return;
    const visited: boolean[] = new Array<boolean>(this.entries.length).fill(false);
    visited[0] = true;
    this.walkSiblings(root.child, '', visited, 0);
  }

  private walkSiblings(idx: number, parentPath: string, visited: boolean[], depth: number): void {
    if (idx === NOSTREAM || idx >= this.entries.length || depth > 4096) return;
    if (visited[idx]) return;
    visited[idx] = true;
    const e = this.entries[idx];
    if (e.type === 1 || e.type === 2) {
      e.path = parentPath === '' ? e.name.toLowerCase() : parentPath + '/' + e.name.toLowerCase();
      this.pathMap.set(e.path, e);
      let list = this.childrenMap.get(parentPath);
      if (!list) {
        list = [];
        this.childrenMap.set(parentPath, list);
      }
      list.push(e);
      if (e.type === 1) {
        this.walkSiblings(e.child, e.path, visited, depth + 1);
      }
    }
    this.walkSiblings(e.left, parentPath, visited, depth);
    this.walkSiblings(e.right, parentPath, visited, depth);
  }

  getStream(path: string): Uint8Array {
    const e = this.pathMap.get(path.toLowerCase());
    if (!e) return new Uint8Array(0);
    return this.readEntryData(e);
  }

  getChildren(storagePath: string): CfbEntry[] {
    const list = this.childrenMap.get(storagePath.toLowerCase());
    if (!list) return [];
    return list;
  }
}

/* ============================================================
 * MSG property access
 * ============================================================ */

interface MsgPropEntry {
  id: number;
  type: number;
  value: Uint8Array;
}

function substgPath(parent: string, propId: string, typeHex: string): string {
  const name = SUBSTG_PREFIX + propId.toLowerCase() + typeHex.toLowerCase();
  return parent === '' ? name : parent + '/' + name;
}

function propIdHex(id: number): string {
  let s = id.toString(16);
  while (s.length < 4) s = '0' + s;
  return s;
}

function propLong(props: Map<number, MsgPropEntry>, id: number): number {
  const p = props.get(id);
  if (!p) return -1;
  return readU32(p.value, 0);
}

function propFiletime(props: Map<number, MsgPropEntry>, id: number): number {
  const p = props.get(id);
  if (!p) return 0;
  return readU64(p.value, 0);
}

class MsgAccessor {
  private cfb: CfbReader;

  constructor(cfb: CfbReader) {
    this.cfb = cfb;
  }

  getString(parent: string, propId: string): string {
    let bytes = this.cfb.getStream(substgPath(parent, propId, '001f'));
    if (bytes.length > 0) {
      const end = bytes.length - (bytes.length % 2);
      return cleanString(decodeUtf16LE(bytes, 0, end));
    }
    bytes = this.cfb.getStream(substgPath(parent, propId, '001e'));
    if (bytes.length > 0) {
      return cleanString(bytesToString(bytes, 'utf-8'));
    }
    return '';
  }

  getBytes(parent: string, propId: string): Uint8Array {
    return this.cfb.getStream(substgPath(parent, propId, '0102'));
  }

  getProperties(parent: string, headerLen: number): Map<number, MsgPropEntry> {
    const map = new Map<number, MsgPropEntry>();
    const path = parent === '' ? '__properties_version1.0' : parent + '/__properties_version1.0';
    const bytes = this.cfb.getStream(path);
    let off = headerLen;
    while (off + 16 <= bytes.length) {
      const type = readU16(bytes, off);
      const id = readU16(bytes, off + 2);
      if (type !== 0 && id !== 0) {
        const p: MsgPropEntry = { id: id, type: type, value: bytes.slice(off + 8, off + 16) };
        map.set(id, p);
      }
      off += 16;
    }
    return map;
  }

  getChildren(storagePath: string): CfbEntry[] {
    return this.cfb.getChildren(storagePath);
  }
}

/* ============================================================
 * Small MSG helpers
 * ============================================================ */

function parseRawHeaders(raw: string): MailHeader[] {
  const headers: MailHeader[] = [];
  if (!raw) return headers;
  const normalized = raw.replace(/\r\n/g, '\n').replace(/\r/g, '\n');
  const unfolded = normalized.replace(/\n([ \t])/g, ' ');
  const lines = unfolded.split('\n');
  for (let i = 0; i < lines.length; i++) {
    const line = lines[i].trim();
    if (!line) continue;
    const colon = line.indexOf(':');
    if (colon <= 0) continue;
    headers.push({
      name: line.substring(0, colon).trim(),
      value: line.substring(colon + 1).trim()
    });
  }
  return headers;
}

function formatPerson(name: string, email: string): string {
  if (name && email) return name + ' <' + email + '>';
  if (name) return name;
  return email;
}

function formatFiletime(ft: number): string {
  if (ft <= 0) return '';
  const ms = Math.floor(ft / 10000) - 11644473600000;
  if (ms <= 0) return '';
  const d = new Date(ms);
  if (!(d.getTime() > 0)) return '';
  return d.toISOString().replace('T', ' ').substring(0, 19) + ' UTC';
}

function sortEntriesByName(list: CfbEntry[]): void {
  list.sort((a: CfbEntry, b: CfbEntry): number => {
    const an = a.name.toLowerCase();
    const bn = b.name.toLowerCase();
    if (an < bn) return -1;
    if (an > bn) return 1;
    return 0;
  });
}

function asciiEmailFromEntryId(bytes: Uint8Array): string {
  if (bytes.length === 0) return '';
  const text = latin1ToString(bytes);
  const colon = text.indexOf(':');
  if (colon >= 0) {
    let s = text.substring(colon + 1);
    const nul = s.indexOf('\u0000');
    if (nul >= 0) s = s.substring(0, nul);
    s = s.trim();
    if (s.indexOf('@') > 0) return s;
  }
  return '';
}

function guessMimeFromName(name: string): string {
  const lower = name.toLowerCase();
  const dot = lower.lastIndexOf('.');
  const ext = dot >= 0 ? lower.substring(dot) : '';
  if (ext === '.pdf') return 'application/pdf';
  if (ext === '.png') return 'image/png';
  if (ext === '.jpg' || ext === '.jpeg') return 'image/jpeg';
  if (ext === '.gif') return 'image/gif';
  if (ext === '.bmp') return 'image/bmp';
  if (ext === '.webp') return 'image/webp';
  if (ext === '.txt') return 'text/plain';
  if (ext === '.html' || ext === '.htm') return 'text/html';
  if (ext === '.eml') return 'message/rfc822';
  if (ext === '.msg') return 'application/vnd.ms-outlook';
  if (ext === '.doc') return 'application/msword';
  if (ext === '.docx') return 'application/vnd.openxmlformats-officedocument.wordprocessingml.document';
  if (ext === '.xls') return 'application/vnd.ms-excel';
  if (ext === '.xlsx') return 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet';
  if (ext === '.zip') return 'application/zip';
  return 'application/octet-stream';
}

/* ============================================================
 * Compressed RTF (LZFu) + encapsulated HTML extraction
 * ============================================================ */

// [MS-OXRTFCP] 2.1.3.1 initial 207-byte dictionary
const RTF_INITIAL_DICTIONARY =
  '{\\rtf1\\ansi\\mac\\deff0\\deftab720{\\fonttbl;}{\\f0\\fnil \\froman \\fswiss \\fmodern \\fscript \\fdecor ' +
  'MS Sans SerifSymbolArialTimes New RomanCourier{\\colortbl\\red0\\green0\\blue0\r\n' +
  '\\par \\pard\\plain\\f0\\fs20\\b\\i\\u\\tab\\tx';

function decompressRtf(comp: Uint8Array): Uint8Array | null {
  if (comp.length < 16) return null;
  const compSize = readU32(comp, 0);
  const rawSize = readU32(comp, 4);
  if (comp[8] !== 0x4C || comp[9] !== 0x5A || comp[10] !== 0x46 || comp[11] !== 0x75) return null;
  if (compSize <= 0 || compSize > comp.length) return null;
  if (rawSize <= 0 || rawSize > 64 * 1024 * 1024) return null;
  const dict = new Uint8Array(4096);
  const init = asciiBytes(RTF_INITIAL_DICTIONARY);
  for (let i = 0; i < init.length && i < dict.length; i++) {
    dict[i] = init[i];
  }
  let writePos = init.length;
  const out = new Uint8Array(rawSize);
  let outLen = 0;
  let i = 16;
  const end = comp.length;
  while (i < end && outLen < rawSize) {
    const control = comp[i];
    i++;
    for (let bit = 0; bit < 8 && i < end && outLen < rawSize; bit++) {
      if ((control & (1 << bit)) !== 0) {
        if (i + 1 >= end) break;
        const token = (comp[i] << 8) | comp[i + 1];
        i += 2;
        const offset = token >> 4;
        const len = (token & 0x0F) + 2;
        for (let j = 0; j < len && outLen < rawSize; j++) {
          const b = dict[(offset + j) & 0xFFF];
          out[outLen] = b;
          outLen++;
          dict[writePos] = b;
          writePos = (writePos + 1) & 0xFFF;
        }
      } else {
        const b = comp[i];
        i++;
        out[outLen] = b;
        outLen++;
        dict[writePos] = b;
        writePos = (writePos + 1) & 0xFFF;
      }
    }
  }
  if (outLen <= 0) return null;
  return out.slice(0, outLen);
}

function findRtfGroupEnd(s: string, start: number): number {
  let depth = 0;
  let i = start;
  const n = s.length;
  while (i < n) {
    const c = s.charAt(i);
    if (c === '\\') {
      i += 2;
      continue;
    }
    if (c === '{') {
      depth++;
    } else if (c === '}') {
      depth--;
      if (depth === 0) return i + 1;
    }
    i++;
  }
  return n;
}

function escapeHtmlChar(c: string): string {
  if (c === '&') return '&amp;';
  if (c === '<') return '&lt;';
  if (c === '>') return '&gt;';
  return c;
}

function isRtfSkipDestination(word: string): boolean {
  return word === 'fonttbl' || word === 'colortbl' || word === 'stylesheet' ||
    word === 'info' || word === 'pict' || word === 'object' || word === 'listtable' ||
    word === 'listoverridetable' || word === 'listtext' || word === 'listlevel' ||
    word === 'generator' || word === 'header' || word === 'footer' || word === 'headerl' ||
    word === 'headerr' || word === 'headerf' || word === 'footerl' || word === 'footerr' ||
    word === 'footerf' || word === 'footnote' || word === 'annotation' || word === 'fldinst' ||
    word === 'filetbl' || word === 'revtbl' || word === 'rsidtbl' || word === 'themedata' ||
    word === 'colorschememapping' || word === 'latentstyles' || word === 'datastore' ||
    word === 'xmlnstbl' || word === 'shpinst' || word === 'shprslt' || word === 'pgdsctbl' ||
    word === 'objdata' || word === 'objclass' || word === 'blipuid' || word === 'nonshppict';
}

/** Decode the content of a {\*\htmltagN ...} destination group. */
function decodeRtfContent(text: string, escapeHtml: boolean): string {
  const out: string[] = [];
  const n = text.length;
  let i = 0;
  while (i < n) {
    const c = text.charAt(i);
    if (c !== '\\') {
      out.push(escapeHtml ? escapeHtmlChar(c) : c);
      i++;
      continue;
    }
    if (i + 1 >= n) break;
    const next = text.charAt(i + 1);
    if (next === '\\' || next === '{' || next === '}') {
      out.push(next);
      i += 2;
      continue;
    }
    if (next === "'") {
      const v = parseInt(text.substring(i + 2, i + 4), 16);
      if (!isNaN(v)) {
        const ch = String.fromCharCode(v);
        out.push(escapeHtml ? escapeHtmlChar(ch) : ch);
      }
      i += 4;
      continue;
    }
    let j = i + 1;
    let word = '';
    while (j < n && isAsciiLetter(text.charAt(j))) {
      word += text.charAt(j);
      j++;
    }
    if (word.length === 0) {
      i += 2;
      continue;
    }
    let sign = 1;
    if (j < n && text.charAt(j) === '-') {
      sign = -1;
      j++;
    }
    let num = 0;
    let hasNum = false;
    while (j < n) {
      const d = text.charCodeAt(j);
      if (d >= 48 && d <= 57) {
        num = num * 10 + (d - 48);
        j++;
        hasNum = true;
      } else {
        break;
      }
    }
    if (j < n && text.charAt(j) === ' ') j++;
    if (word === 'par' || word === 'line') {
      out.push('\n');
    } else if (word === 'tab') {
      out.push('\t');
    } else if (word === 'u' && hasNum) {
      let code = sign * num;
      if (code < 0) code += 65536;
      const ch = String.fromCharCode(code);
      out.push(escapeHtml ? escapeHtmlChar(ch) : ch);
      if (j < n && text.charAt(j) === '\\' && text.charAt(j + 1) === "'") {
        j += 4;
      } else if (j < n && text.charAt(j) !== '\\') {
        j += 1;
      }
    }
    i = j;
  }
  return out.join('');
}

/**
 * Scan an RTF body.
 * htmlMode = true: reconstruct encapsulated HTML (\fromhtml1) by emitting
 *   {\*\htmltagN ...} fragments and skipping \htmlrtf ... \htmlrtf0 regions.
 * htmlMode = false: extract plain text from a regular RTF body.
 */
function scanRtf(rtf: string, htmlMode: boolean): string {
  const out: string[] = [];
  const n = rtf.length;
  let i = 0;
  while (i < n) {
    const c = rtf.charAt(i);
    if (c === '{') {
      if (rtf.startsWith('{\\*\\htmltag', i)) {
        const end = findRtfGroupEnd(rtf, i);
        if (htmlMode) {
          let k = i + 11;
          while (k < end && rtf.charAt(k) >= '0' && rtf.charAt(k) <= '9') k++;
          if (k < end && rtf.charAt(k) === ' ') k++;
          const contentEnd = end > i && rtf.charAt(end - 1) === '}' ? end - 1 : end;
          out.push(decodeRtfContent(rtf.substring(k, contentEnd), false));
        }
        i = end;
        continue;
      }
      if (rtf.startsWith('{\\*', i)) {
        i = findRtfGroupEnd(rtf, i);
        continue;
      }
      let k = i + 1;
      if (k < n && rtf.charAt(k) === '\\') {
        let word = '';
        let j = k + 1;
        while (j < n && isAsciiLetter(rtf.charAt(j))) {
          word += rtf.charAt(j);
          j++;
        }
        if (word.length > 0 && isRtfSkipDestination(word)) {
          i = findRtfGroupEnd(rtf, i);
          continue;
        }
      }
      i++;
      continue;
    }
    if (c === '}') {
      i++;
      continue;
    }
    if (c === '\\') {
      if (i + 1 >= n) break;
      const next = rtf.charAt(i + 1);
      if (next === '\\' || next === '{' || next === '}') {
        out.push(htmlMode ? escapeHtmlChar(next) : next);
        i += 2;
        continue;
      }
      if (next === "'") {
        const v = parseInt(rtf.substring(i + 2, i + 4), 16);
        if (!isNaN(v)) {
          const ch = String.fromCharCode(v);
          out.push(htmlMode ? escapeHtmlChar(ch) : ch);
        }
        i += 4;
        continue;
      }
      let j = i + 1;
      let word = '';
      while (j < n && isAsciiLetter(rtf.charAt(j))) {
        word += rtf.charAt(j);
        j++;
      }
      if (word.length === 0) {
        i += 2;
        continue;
      }
      let sign = 1;
      if (j < n && rtf.charAt(j) === '-') {
        sign = -1;
        j++;
      }
      let num = 0;
      let hasNum = false;
      while (j < n) {
        const d = rtf.charCodeAt(j);
        if (d >= 48 && d <= 57) {
          num = num * 10 + (d - 48);
          j++;
          hasNum = true;
        } else {
          break;
        }
      }
      if (j < n && rtf.charAt(j) === ' ') j++;
      if (word === 'htmlrtf') {
        if (hasNum && num === 0) {
          i = j;
          continue;
        }
        const idx = rtf.indexOf('\\htmlrtf0', j);
        if (idx < 0) break;
        i = idx + 9;
        if (i < n && rtf.charAt(i) === ' ') i++;
        continue;
      }
      if (word === 'par' || word === 'line') {
        out.push('\n');
        i = j;
        continue;
      }
      if (word === 'tab') {
        out.push(htmlMode ? ' ' : '\t');
        i = j;
        continue;
      }
      if (word === 'u' && hasNum) {
        let code = sign * num;
        if (code < 0) code += 65536;
        const ch = String.fromCharCode(code);
        out.push(htmlMode ? escapeHtmlChar(ch) : ch);
        if (j < n && rtf.charAt(j) === '\\' && rtf.charAt(j + 1) === "'") {
          j += 4;
        } else if (j < n && rtf.charAt(j) !== '\\') {
          j += 1;
        }
        i = j;
        continue;
      }
      if (word === 'bin' && hasNum) {
        i = j + num;
        continue;
      }
      i = j;
      continue;
    }
    if (c === '\r' || c === '\n') {
      i++;
      continue;
    }
    out.push(htmlMode ? escapeHtmlChar(c) : c);
    i++;
  }
  return out.join('');
}

/* ============================================================
 * Top-level MSG parser
 * ============================================================ */

function readFirstBytes(path: string, count: number): Uint8Array {
  const file = fileIo.openSync(path, fileIo.OpenMode.READ_ONLY);
  try {
    const buf = new Uint8Array(count);
    const read = fileIo.readSync(file.fd, buf.buffer);
    const n = Math.max(0, Math.min(read, count));
    return buf.slice(0, n);
  } finally {
    fileIo.closeSync(file);
  }
}

export class MsgParser {

  static isMsgFile(path: string): boolean {
    try {
      const head = readFirstBytes(path, 8);
      return CfbReader.hasCfbMagic(head);
    } catch (_e) {
      return false;
    }
  }

  /**
   * Parse an Outlook .msg file into the same ParseResult model as MailParser.
   * @param msgPath Path to the .msg file
   * @param outDir  Directory where attachments are saved. Pass '' to skip saving.
   */
  static parse(msgPath: string, outDir: string = ''): ParseResult {
    const result: ParseResult = {
      success: false,
      error: '',
      from: '',
      to: '',
      cc: '',
      bcc: '',
      subject: '',
      date: '',
      messageId: '',
      headers: [],
      html: '',
      attachments: []
    };

    let bytes: Uint8Array;
    try {
      bytes = readAllBytes(msgPath);
    } catch (e) {
      result.error = '无法读取文件: ' + String(e);
      return result;
    }
    if (!bytes || bytes.length === 0) {
      result.error = '文件为空';
      return result;
    }
    if (!CfbReader.hasCfbMagic(bytes)) {
      result.error = '不是有效的 Outlook MSG（OLE2）文件';
      return result;
    }

    try {
      const cfb = new CfbReader(bytes);
      const acc = new MsgAccessor(cfb);
      const rootProps = acc.getProperties('', 32);
      const rootChildren = acc.getChildren('');

      // ---- Transport headers ----
      const rawHeaders = acc.getString('', '007D');
      const headers = parseRawHeaders(rawHeaders);
      result.headers = headers;
      const headerMap = new Map<string, string>();
      for (let i = 0; i < headers.length; i++) {
        headerMap.set(headers[i].name.toLowerCase(), headers[i].value);
      }
      const hDate = headerMap.get('date') || '';
      const hMsgId = headerMap.get('message-id') || '';
      const hFrom = headerMap.get('from') || '';
      const hSubject = headerMap.get('subject') || '';

      // ---- Subject ----
      result.subject = acc.getString('', '0037');
      if (!result.subject) result.subject = acc.getString('', '0E1D');
      if (!result.subject) result.subject = hSubject;
      if (!result.subject) result.subject = '(无主题)';

      // ---- Sender ----
      let fromName = acc.getString('', '0C1A');
      if (!fromName) fromName = acc.getString('', '0042');
      let fromEmail = acc.getString('', '0C1F');
      if (!fromEmail) fromEmail = acc.getString('', '0065');
      result.from = formatPerson(fromName, fromEmail);
      if (!result.from) result.from = hFrom;

      // ---- Recipients (To / Cc / Bcc) ----
      const recipientStorages: CfbEntry[] = [];
      for (let i = 0; i < rootChildren.length; i++) {
        const c = rootChildren[i];
        if (c.type === 1 && c.name.toLowerCase().startsWith('__recip_version1.0_#')) {
          recipientStorages.push(c);
        }
      }
      sortEntriesByName(recipientStorages);
      const toList: string[] = [];
      const ccList: string[] = [];
      const bccList: string[] = [];
      for (let i = 0; i < recipientStorages.length; i++) {
        const path = recipientStorages[i].path;
        const rprops = acc.getProperties(path, 8);
        let rtype = propLong(rprops, 0x0C15);
        if (rtype < 0) rtype = 1;
        const name = acc.getString(path, '3001');
        let email = acc.getString(path, '3003');
        if (!email) email = acc.getString(path, '39FE');
        if (!email) email = asciiEmailFromEntryId(acc.getBytes(path, '300B'));
        const person = formatPerson(name, email);
        if (!person) continue;
        if (rtype === 2) {
          ccList.push(person);
        } else if (rtype === 3) {
          bccList.push(person);
        } else {
          toList.push(person);
        }
      }
      result.to = toList.join(', ');
      if (!result.to) result.to = acc.getString('', '0E04');
      result.cc = ccList.join(', ');
      if (!result.cc) result.cc = acc.getString('', '0E03');
      result.bcc = bccList.join(', ');
      if (!result.bcc) result.bcc = acc.getString('', '0E02');

      // ---- Date / Message-ID ----
      result.date = hDate;
      if (!result.date) {
        const submit = propFiletime(rootProps, 0x0039);
        if (submit > 0) result.date = formatFiletime(submit);
      }
      result.messageId = hMsgId;
      if (!result.messageId) result.messageId = acc.getString('', '1035');

      // ---- Body: PidTagHtml (0x1013) -> PidTagRtfCompressed (0x1009) -> PidTagBody (0x1000) ----
      let htmlBody = '';
      const htmlBytes = acc.getBytes('', '1013');
      if (htmlBytes.length > 0) {
        htmlBody = cleanString(bytesToString(htmlBytes, 'utf-8'));
      }
      if (!htmlBody) {
        const rtfBytes = acc.getBytes('', '1009');
        if (rtfBytes.length > 0) {
          const decompressed = decompressRtf(rtfBytes);
          if (decompressed) {
            const rtfText = latin1ToString(decompressed);
            if (rtfText.indexOf('\\fromhtml') >= 0) {
              const extracted = scanRtf(rtfText, true);
              if (extracted.indexOf('<') >= 0) htmlBody = extracted;
            } else {
              const plainFromRtf = scanRtf(rtfText, false);
              if (plainFromRtf.trim().length > 0) htmlBody = textToHtml(plainFromRtf);
            }
          }
        }
      }
      if (!htmlBody) {
        const plainBody = acc.getString('', '1000');
        if (plainBody) htmlBody = textToHtml(plainBody);
      }

      // ---- Attachments ----
      const attachStorages: CfbEntry[] = [];
      for (let i = 0; i < rootChildren.length; i++) {
        const c = rootChildren[i];
        if (c.type === 1 && c.name.toLowerCase().startsWith('__attach_version1.0_#')) {
          attachStorages.push(c);
        }
      }
      sortEntriesByName(attachStorages);
      for (let idx = 0; idx < attachStorages.length; idx++) {
        const path = attachStorages[idx].path;
        const aprops = acc.getProperties(path, 8);
        let fileName = acc.getString(path, '3707');
        if (!fileName) fileName = acc.getString(path, '3704');
        if (!fileName) fileName = acc.getString(path, '3001');
        if (!fileName) fileName = 'attachment_' + idx;
        let mime = acc.getString(path, '370E');
        if (!mime) mime = guessMimeFromName(fileName);
        const payload = acc.getBytes(path, '3701');
        let contentId = acc.getString(path, '3712').trim();
        if (contentId.startsWith('<') && contentId.endsWith('>')) {
          contentId = contentId.substring(1, contentId.length - 1).trim();
        }
        const flags = propLong(aprops, 0x3714);
        const isInline = contentId.length > 0 || (flags > 0 && (flags & 4) !== 0);
        const info: AttachmentInfo = {
          fileName: fileName,
          contentType: mime,
          size: payload.length,
          savedPath: '',
          contentId: contentId,
          isInline: isInline,
          data: payload
        };
        result.attachments.push(info);
      }

      // ---- Resolve cid: inline images to data URLs ----
      const inlineMap = new Map<string, string>();
      for (let i = 0; i < result.attachments.length; i++) {
        const att = result.attachments[i];
        const data = att.data;
        if (!data || data.length === 0) continue;
        if (!att.contentId && !att.isInline) continue;
        const dataUrl = 'data:' + att.contentType + ';base64,' + base64FromBytes(data);
        if (att.contentId && !inlineMap.get(att.contentId)) {
          inlineMap.set(att.contentId, dataUrl);
        }
        if (!inlineMap.get(att.fileName)) {
          inlineMap.set(att.fileName, dataUrl);
        }
      }
      if (htmlBody) {
        htmlBody = replaceUnresolvedCidImages(htmlBody, inlineMap);
        htmlBody = resolveCid(htmlBody, inlineMap);
      }
      result.html = buildEmailBodyHtml(htmlBody);

      // ---- Save attachments ----
      if (outDir && result.attachments.length > 0) {
        for (let i = 0; i < result.attachments.length; i++) {
          const att = result.attachments[i];
          const data = att.data;
          if (data && data.length > 0) {
            try {
              const safeName = safeFileName(att.fileName, i);
              const savePath = outDir + '/' + safeName;
              writeBytesToFile(savePath, data);
              att.savedPath = savePath;
              att.fileName = safeName;
            } catch (_e) {
              // 单个附件写失败不影响正文
            }
          }
        }
      }

      result.success = true;
      return result;
    } catch (e) {
      result.error = 'MSG 解析失败: ' + String(e);
      result.success = false;
      return result;
    }
  }
}
