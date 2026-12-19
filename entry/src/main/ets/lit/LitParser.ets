/**
 * Microsoft LIT container reader.
 * ArkTS port of calibre 9.20.0 calibre/ebooks/lit/reader.py (LitFile + LitContainer).
 * Supports the classic ITOLITLS v1 container used by Microsoft Reader .lit files,
 * including the DES + LZX transforms found in the bundled tagore.lit sample.
 *
 * Pure computation only (no IO / ArkUI dependency), so it can be unit-tested in Node.
 */
import { LitBytes, IntResult } from './LitBytes';
import { MsDes, MsSha1 } from './LitCrypto';
import { LzxDecoder } from './LzxDecoder';
import { UnBinary, LitMap, Atoms } from './UnBinary';
import type { PathItem } from './UnBinary';
import {
  HTML_TAGS, HTML_ATTRS0, HTML_TAGS_ATTRS,
  OPF_TAGS, OPF_ATTRS, OPF_TAGS_ATTRS
} from './LitMaps';

const DESENCRYPT_GUID: string = '{67F6E4A2-60BF-11D3-8540-00C04F58C3CF}';
const LZXCOMPRESS_GUID: string = '{0A9007C6-4076-11D3-8789-0000F8105754}';
const CONTROL_TAG: number = 4;
const CONTROL_WINDOW_SIZE: number = 12;
const RESET_HDRLEN: number = 12;
const RESET_UCLENGTH: number = 16;
const RESET_INTERVAL: number = 32;

const HTML_MAP: LitMap = new LitMap(HTML_TAGS, HTML_ATTRS0, HTML_TAGS_ATTRS);
const OPF_MAP: LitMap = new LitMap(OPF_TAGS, OPF_ATTRS, OPF_TAGS_ATTRS);
const EMPTY_ATOMS: Atoms = new Atoms(new Map<number, string>(), new Map<number, string>());

export class DirectoryEntry {
  name: string;
  section: number;
  offset: number;
  size: number;
  constructor(name: string, section: number, offset: number, size: number) {
    this.name = name;
    this.section = section;
    this.offset = offset;
    this.size = size;
  }
}

export class ManifestItem implements PathItem {
  original: string;
  internal: string;
  mimeType: string;
  offset: number;
  root: string;
  state: string;
  path: string;
  constructor(original: string, internal: string, mimeType: string, offset: number,
    root: string, state: string) {
    this.original = original;
    this.internal = internal;
    this.mimeType = mimeType.toLowerCase();
    this.offset = offset;
    this.root = root;
    this.state = state;
    let p = original.replace(/\\/g, '/');
    if (p.length > 2 && p[1] === ':') {
      p = p.substring(2);
    }
    p = LitParser.normalizePath(p);
    while (p.startsWith('../')) {
      p = p.substring(3);
    }
    this.path = p;
  }
}

export class LitChapter {
  title: string;
  href: string;
  html: string;
  constructor(title: string, href: string, html: string) {
    this.title = title;
    this.href = href;
    this.html = html;
  }
}

export class LitBook {
  title: string = '';
  author: string = '';
  language: string = '';
  opfXml: string = '';
  chapters: LitChapter[] = [];
  images: Map<string, Uint8Array> = new Map<string, Uint8Array>();
}

export class LitParseResult {
  success: boolean = false;
  error: string = '';
  book: LitBook | null = null;
}

/** One-shot high-level API used by the ArkUI page. */
export class LitParser {
  static parse(data: Uint8Array): LitParseResult {
    const result = new LitParseResult();
    try {
      const reader = new LitContainer(data);
      const book = reader.toBook();
      result.success = true;
      result.book = book;
    } catch (e) {
      result.error = e instanceof Error ? e.message : String(e);
    }
    return result;
  }

  static normalizePath(path: string): string {
    const parts = path.split('/');
    const stack: string[] = [];
    for (let i = 0; i < parts.length; i++) {
      const p = parts[i];
      if (p === '' || p === '.') {
        continue;
      }
      if (p === '..') {
        if (stack.length > 0 && stack[stack.length - 1] !== '..') {
          stack.pop();
        } else {
          stack.push(p);
        }
      } else {
        stack.push(p);
      }
    }
    return stack.join('/');
  }

  static ascii(data: Uint8Array, pos: number, len: number): string {
    let s = '';
    for (let i = 0; i < len; i++) {
      s += String.fromCharCode(data[pos + i]);
    }
    return s;
  }
}

class SizedString {
  value: string;
  pos: number;
  constructor(value: string, pos: number) {
    this.value = value;
    this.pos = pos;
  }
}

class LitContainer {
  private data: Uint8Array;
  private hdrLen: number = 0;
  private numPieces: number = 0;
  private secHdrLen: number = 0;
  private contentOffset: number = 0;
  private languageId: number = 0;
  private entryChunkLen: number = 0;
  private entryUnknown: number = 0;
  private countChunkLen: number = 0;
  private countUnknown: number = 0;

  private entries: Map<string, DirectoryEntry> = new Map<string, DirectoryEntry>();
  private sectionNames: string[] = [];
  private sectionData: (Uint8Array | null)[] = [];
  private manifest: Map<string, ManifestItem> = new Map<string, ManifestItem>();
  private paths: Map<string, PathItem | null> = new Map<string, PathItem | null>();
  private opfPath: string = 'content.opf';

  private drmLevel: number = 0;
  private bookkey: Uint8Array = new Uint8Array(0);

  constructor(data: Uint8Array) {
    this.data = data;
    if (data.length < 40) {
      throw new Error('Not a valid LIT file (too short)');
    }
    if (LitParser.ascii(data, 0, 8) !== 'ITOLITLS') {
      throw new Error('Not a valid LIT file (bad magic)');
    }
    const version = LitBytes.u32(data, 8);
    if (version !== 1) {
      throw new Error('Unknown LIT version ' + version);
    }
    this.hdrLen = LitBytes.i32(data, 12);
    this.numPieces = LitBytes.i32(data, 16);
    this.secHdrLen = LitBytes.i32(data, 20);
    this.readSecondaryHeader();
    this.readHeaderPieces();
    this.readSectionNames();
    this.readManifest();
    this.readDrm();
  }

  // ---------- container structure ----------

  private readRaw(offset: number, size: number): Uint8Array {
    return this.data.subarray(offset, offset + size);
  }

  private readContent(offset: number, size: number): Uint8Array {
    return this.readRaw(this.contentOffset + offset, size);
  }

  private getFile(name: string): Uint8Array {
    const entry = this.entries.get(name);
    if (entry === undefined) {
      throw new Error('Missing LIT directory entry: ' + name);
    }
    if (entry.section === 0) {
      return this.readContent(entry.offset, entry.size);
    }
    const section = this.getSection(entry.section);
    return section.subarray(entry.offset, entry.offset + entry.size);
  }

  private readSecondaryHeader(): void {
    const offset = this.hdrLen + this.numPieces * 16;
    const b = this.readRaw(offset, this.secHdrLen);
    let p = LitBytes.i32(b, 4);
    while (p < b.length) {
      const tag = LitParser.ascii(b, p, 4);
      const ver = LitBytes.u32(b, p + 4);
      if (tag === 'CAOL') {
        if (ver !== 2) {
          throw new Error('Unknown CAOL block format ' + ver);
        }
        this.entryChunkLen = LitBytes.u32(b, p + 20);
        this.countChunkLen = LitBytes.u32(b, p + 24);
        this.entryUnknown = LitBytes.u32(b, p + 28);
        this.countUnknown = LitBytes.u32(b, p + 32);
        p += 48;
      } else if (tag === 'ITSF') {
        if (ver !== 4) {
          throw new Error('Unknown ITSF block format ' + ver);
        }
        if (LitBytes.u32(b, p + 20) !== 0) {
          throw new Error('This file has a 64bit content offset');
        }
        this.contentOffset = LitBytes.u32(b, p + 16);
        this.languageId = LitBytes.u32(b, p + 28);
        p += 48;
      } else {
        break;
      }
    }
  }

  private readHeaderPieces(): void {
    for (let i = 0; i < this.numPieces; i++) {
      const p = this.hdrLen + i * 16;
      if (LitBytes.u32(this.data, p + 4) !== 0 || LitBytes.u32(this.data, p + 12) !== 0) {
        throw new Error('Piece ' + i + ' has 64bit value');
      }
      const offset = LitBytes.u32(this.data, p);
      const size = LitBytes.i32(this.data, p + 8);
      const piece = this.readRaw(offset, size);
      if (i === 0) {
        continue;
      } else if (i === 1) {
        if (LitBytes.u32(piece, 8) !== this.entryChunkLen ||
            LitBytes.u32(piece, 12) !== this.entryUnknown) {
          throw new Error('Secondary header does not match piece');
        }
        this.readDirectory(piece);
      } else if (i === 2) {
        if (LitBytes.u32(piece, 8) !== this.countChunkLen ||
            LitBytes.u32(piece, 12) !== this.countUnknown) {
          throw new Error('Secondary header does not match piece');
        }
      }
    }
  }

  private readDirectory(piece: Uint8Array): void {
    if (LitParser.ascii(piece, 0, 4) !== 'IFCM') {
      throw new Error('Header piece #1 is not main directory.');
    }
    const chunkSize = LitBytes.i32(piece, 8);
    const numChunks = LitBytes.i32(piece, 24);
    if (32 + numChunks * chunkSize !== piece.length) {
      throw new Error('IFCM header has incorrect length');
    }
    for (let i = 0; i < numChunks; i++) {
      const chunk = piece.subarray(32 + i * chunkSize, 32 + (i + 1) * chunkSize);
      if (LitParser.ascii(chunk, 0, 4) !== 'AOLL') {
        continue;
      }
      let remaining = LitBytes.i32(chunk, 4);
      if (remaining >= chunkSize) {
        throw new Error('AOLL remaining count is negative');
      }
      remaining = chunkSize - (remaining + 48);
      let entryCount = LitBytes.u16(chunk, chunk.length - 2);
      if (entryCount === 0) {
        entryCount = 65535;
      }
      let pos = 48;
      for (let j = 0; j < entryCount; j++) {
        if (remaining <= 0) {
          break;
        }
        let r: IntResult = LitBytes.encint(chunk, pos);
        const namelen = r.value;
        remaining -= (r.pos - pos);
        pos = r.pos;
        if (namelen > remaining - 3) {
          break;
        }
        const name = LitBytes.utf8Decode(chunk, pos, namelen);
        pos += namelen;
        remaining -= namelen;
        r = LitBytes.encint(chunk, pos);
        const section = r.value;
        remaining -= (r.pos - pos);
        pos = r.pos;
        r = LitBytes.encint(chunk, pos);
        const entryOffset = r.value;
        remaining -= (r.pos - pos);
        pos = r.pos;
        r = LitBytes.encint(chunk, pos);
        const size = r.value;
        remaining -= (r.pos - pos);
        pos = r.pos;
        this.entries.set(name, new DirectoryEntry(name, section, entryOffset, size));
      }
    }
  }

  private readSectionNames(): void {
    const raw = this.getFile('::DataSpace/NameList');
    if (raw.length < 4) {
      throw new Error('Invalid NameList section');
    }
    const num = LitBytes.u16(raw, 2);
    this.sectionNames = new Array<string>(num).fill('');
    this.sectionData = new Array<Uint8Array | null>(num).fill(null);
    let pos = 4;
    for (let s = 0; s < num; s++) {
      let size = LitBytes.u16(raw, pos);
      pos += 2;
      size = size * 2 + 2;
      if (pos + size > raw.length) {
        throw new Error('Invalid NameList section');
      }
      this.sectionNames[s] = LitBytes.utf16leDecode(raw, pos, size).replace(/\0+$/, '');
      pos += size;
    }
  }

  private consumeSizedUtf8(data: Uint8Array, pos: number, zpad: boolean): SizedString {
    const len = LitBytes.readUtf8Char(data, pos);
    pos = len.pos;
    let value = '';
    for (let i = 0; i < len.value; i++) {
      const r = LitBytes.readUtf8Char(data, pos);
      value += String.fromCodePoint(r.value);
      pos = r.pos;
    }
    if (zpad && pos < data.length && data[pos] === 0) {
      pos++;
    }
    return new SizedString(value, pos);
  }

  private readManifest(): void {
    let raw = this.getFile('/manifest');
    let pos = 0;
    this.paths.set(this.opfPath, null);
    const states: string[] = ['spine', 'not spine', 'css', 'images'];
    while (pos < raw.length) {
      const slen = raw[pos++];
      if (slen === 0) {
        break;
      }
      const root = LitBytes.utf8Decode(raw, pos, slen);
      pos += slen;
      for (let s = 0; s < states.length; s++) {
        const state = states[s];
        const numFiles = LitBytes.i32(raw, pos);
        pos += 4;
        if (numFiles === 0) {
          continue;
        }
        for (let i = 0; i < numFiles; i++) {
          if (raw.length - pos < 5) {
            throw new Error('Truncated manifest');
          }
          const offset = LitBytes.u32(raw, pos);
          pos += 4;
          const internal = this.consumeSizedUtf8(raw, pos, false);
          pos = internal.pos;
          const original = this.consumeSizedUtf8(raw, pos, false);
          pos = original.pos;
          const mime = this.consumeSizedUtf8(raw, pos, true);
          pos = mime.pos;
          const item = new ManifestItem(LitBytes.urlUnquote(original.value), internal.value,
            mime.value, offset, root, state);
          this.manifest.set(internal.value, item);
        }
      }
    }

    // Remove any common path prefix from manifest paths.
    const items: ManifestItem[] = Array.from(this.manifest.values());
    if (items.length > 1) {
      let shared = items[0].path;
      for (let i = 1; i < items.length; i++) {
        const path = items[i].path;
        while (shared.length > 0 && !path.startsWith(shared)) {
          const slash = shared.lastIndexOf('/', shared.length - 2);
          if (slash < 0) {
            shared = '';
            break;
          }
          shared = shared.substring(0, slash + 1);
        }
        if (shared.length === 0) {
          break;
        }
      }
      if (shared.length > 0) {
        for (let i = 0; i < items.length; i++) {
          items[i].path = items[i].path.substring(shared.length);
        }
      }
    }
    for (let i = 0; i < items.length; i++) {
      if (items[i].path.startsWith('/')) {
        const slash = items[i].path.lastIndexOf('/');
        items[i].path = items[i].path.substring(slash + 1);
      }
      this.paths.set(items[i].path, items[i]);
    }
  }

  // ---------- crypto / compression ----------

  private readDrm(): void {
    if (this.entries.has('/DRMStorage/Licenses/EUL')) {
      this.drmLevel = 5;
    } else if (this.entries.has('/DRMStorage/DRMBookplate')) {
      this.drmLevel = 3;
    } else if (this.entries.has('/DRMStorage/DRMSealed')) {
      this.drmLevel = 1;
    } else {
      return;
    }
    if (this.drmLevel >= 5) {
      throw new Error('Cannot access DRM-protected book (level 5)');
    }
    const des = new MsDes();
    des.deskey(this.calculateDeskey(), MsDes.DE1);
    const bookkeyBuf = des.des(this.getFile('/DRMStorage/DRMSealed'));
    if (bookkeyBuf.length === 0 || bookkeyBuf[0] !== 0) {
      throw new Error('Unable to decrypt title key!');
    }
    this.bookkey = bookkeyBuf.subarray(1, 9);
  }

  private calculateDeskey(): Uint8Array {
    const hashfiles: string[] = ['/meta', '/DRMStorage/DRMSource'];
    if (this.drmLevel === 3) {
      hashfiles.push('/DRMStorage/DRMBookplate');
    }
    const parts: Uint8Array[] = [];
    let prepad = 2;
    for (let i = 0; i < hashfiles.length; i++) {
      let data = this.getFile(hashfiles[i]);
      if (prepad > 0) {
        const padded = new Uint8Array(data.length + 2);
        padded.set(data, 2);
        data = padded;
        prepad = 0;
      }
      const postpad = 64 - (data.length % 64);
      if (postpad < 64) {
        const padded = new Uint8Array(data.length + postpad);
        padded.set(data, 0);
        data = padded;
      }
      parts.push(data);
    }
    const digest = new MsSha1().digest(parts);
    const key = new Uint8Array(8);
    for (let i = 0; i < digest.length; i++) {
      key[i % 8] = key[i % 8] ^ digest[i];
    }
    return key;
  }

  private decrypt(content: Uint8Array): Uint8Array {
    let data = content;
    const extra = data.length & 7;
    if (extra > 0) {
      const padded = new Uint8Array(data.length + (8 - extra));
      padded.set(data, 0);
      data = padded;
    }
    const des = new MsDes();
    des.deskey(this.bookkey, MsDes.DE1);
    return des.des(data);
  }

  private decompressSection(content: Uint8Array, control: Uint8Array,
    resetTable: Uint8Array): Uint8Array {
    if (control.length < 32 || LitParser.ascii(control, CONTROL_TAG, 4) !== 'LZXC') {
      throw new Error('Invalid ControlData tag value');
    }
    if (resetTable.length < (RESET_INTERVAL + 8)) {
      throw new Error('Reset table is too short');
    }
    if (LitBytes.u32(resetTable, RESET_UCLENGTH + 4) !== 0) {
      throw new Error('Reset table has 64bit value for UCLENGTH');
    }

    let windowSize = 14;
    let u = LitBytes.u32(control, CONTROL_WINDOW_SIZE);
    while (u > 0) {
      u >>>= 1;
      windowSize++;
    }
    if (windowSize < 15 || windowSize > 21) {
      throw new Error('Invalid window in ControlData');
    }

    let ofsEntry = LitBytes.i32(resetTable, RESET_HDRLEN) + 8;
    const uclength = LitBytes.i32(resetTable, RESET_UCLENGTH);
    let accum = LitBytes.i32(resetTable, RESET_INTERVAL);
    let bytesRemaining = uclength;
    const windowBytes = 1 << windowSize;
    let base = 0;
    const chunks: Uint8Array[] = [];

    while (ofsEntry < resetTable.length) {
      if (accum >= windowBytes) {
        accum = 0;
        const size = LitBytes.i32(resetTable, ofsEntry);
        const high = LitBytes.i32(resetTable, ofsEntry + 4);
        if (high !== 0) {
          throw new Error('Reset table entry greater than 32 bits');
        }
        if (bytesRemaining >= windowBytes) {
          const end = Math.min(size, content.length);
          chunks.push(LzxDecoder.decompress(content.subarray(base, end), windowBytes, windowSize));
          bytesRemaining -= windowBytes;
          base = size;
        }
      }
      accum += LitBytes.i32(resetTable, RESET_INTERVAL);
      ofsEntry += 8;
    }
    if (bytesRemaining < windowBytes && bytesRemaining > 0) {
      chunks.push(LzxDecoder.decompress(content.subarray(base), bytesRemaining, windowSize));
      bytesRemaining = 0;
    }
    if (bytesRemaining > 0) {
      throw new Error('Failed to completely decompress section');
    }
    let total = 0;
    for (let i = 0; i < chunks.length; i++) {
      total += chunks[i].length;
    }
    const joined = new Uint8Array(total);
    let pos = 0;
    for (let i = 0; i < chunks.length; i++) {
      joined.set(chunks[i], pos);
      pos += chunks[i].length;
    }
    return joined;
  }

  private getSection(section: number): Uint8Array {
    let data = this.sectionData[section];
    if (data === null || data === undefined) {
      data = this.getSectionUncached(section);
      this.sectionData[section] = data;
    }
    return data;
  }

  private getSectionUncached(section: number): Uint8Array {
    const name = this.sectionNames[section];
    const path = '::DataSpace/Storage/' + name;
    let transform = this.getFile(path + '/Transform/List');
    let content = this.getFile(path + '/Content');
    let control = this.getFile(path + '/ControlData');
    while (transform.length >= 16) {
      const csize = (LitBytes.i32(control, 0) + 1) * 4;
      if (csize > control.length || csize <= 0) {
        throw new Error('ControlData is too short');
      }
      const guid = LitBytes.formatGuid(transform, 0);
      if (guid === DESENCRYPT_GUID) {
        content = this.decrypt(content);
        control = control.subarray(csize);
      } else if (guid === LZXCOMPRESS_GUID) {
        const resetPath = path + '/Transform/' + LZXCOMPRESS_GUID + '/InstanceData/ResetTable';
        const resetTable = this.getFile(resetPath);
        content = this.decompressSection(content, control, resetTable);
        control = control.subarray(csize);
      } else {
        throw new Error('Unrecognized transform: ' + guid);
      }
      transform = transform.subarray(16);
    }
    return content;
  }

  // ---------- high level extraction ----------

  private getAtoms(item: ManifestItem): Atoms {
    const name = '/data/' + item.internal + '/atom';
    if (!this.entries.has(name)) {
      return EMPTY_ATOMS;
    }
    const data = this.getFile(name);
    const tags = new Map<number, string>();
    const attrs = new Map<number, string>();
    let n = LitBytes.u32(data, 0);
    let pos = 4;
    for (let i = 1; i <= n; i++) {
      if (data.length - pos <= 1) {
        break;
      }
      const size = data[pos++];
      if (size === 0 || data.length - pos < size) {
        break;
      }
      tags.set(i, LitBytes.utf8Decode(data, pos, size));
      pos += size;
    }
    if (data.length - pos < 4) {
      return new Atoms(tags, attrs);
    }
    n = LitBytes.u32(data, pos);
    pos += 4;
    for (let i = 1; i <= n; i++) {
      if (data.length - pos <= 4) {
        break;
      }
      const size = LitBytes.u32(data, pos);
      pos += 4;
      if (size === 0 || data.length - pos < size) {
        break;
      }
      attrs.set(i, LitBytes.utf8Decode(data, pos, size));
      pos += size;
    }
    return new Atoms(tags, attrs);
  }

  private static opfValue(xml: string, tag: string): string {
    const re = new RegExp('<' + tag + '[^>]*>([\\s\\S]*?)</' + tag + '>', 'i');
    const m = re.exec(xml);
    if (m === null) {
      return '';
    }
    return m[1].replace(/<[^>]*>/g, '').trim();
  }

  toBook(): LitBook {
    const book = new LitBook();
    const metaRaw = this.getFile('/meta');
    book.opfXml = new UnBinary(metaRaw, this.opfPath, this.paths, OPF_MAP, EMPTY_ATOMS)
      .unicodeRepresentation;
    book.title = LitContainer.opfValue(book.opfXml, 'dc:Title');
    book.author = LitContainer.opfValue(book.opfXml, 'dc:Creator');
    book.language = LitContainer.opfValue(book.opfXml, 'dc:Language');

    // Resolve spine order from the OPF when possible, otherwise keep manifest order.
    const ordered: ManifestItem[] = [];
    const idToHref: Map<string, string> = new Map<string, string>();
    const itemRe = /<item\b[^>]*>/gi;
    let m: RegExpExecArray | null = itemRe.exec(book.opfXml);
    while (m !== null) {
      const tag = m[0];
      const id = /\bid\s*=\s*["']([^"']+)["']/i.exec(tag);
      const href = /\bhref\s*=\s*["']([^"']+)["']/i.exec(tag);
      if (id !== null && href !== null) {
        idToHref.set(id[1], LitBytes.urlUnquote(href[1]));
      }
      m = itemRe.exec(book.opfXml);
    }
    const refRe = /<itemref\b[^>]*>/gi;
    m = refRe.exec(book.opfXml);
    while (m !== null) {
      const idref = /\bidref\s*=\s*["']([^"']+)["']/i.exec(m[0]);
      if (idref !== null) {
        const href = idToHref.get(idref[1]);
        if (href !== undefined) {
          const item = this.paths.get(LitParser.normalizePath(href));
          if (item instanceof ManifestItem) {
            ordered.push(item);
          }
        }
      }
      m = refRe.exec(book.opfXml);
    }

    const allItems: ManifestItem[] = Array.from(this.manifest.values());
    if (ordered.length === 0) {
      for (let i = 0; i < allItems.length; i++) {
        if (allItems[i].state.indexOf('spine') >= 0) {
          ordered.push(allItems[i]);
        }
      }
    }

    for (let i = 0; i < ordered.length; i++) {
      const item = ordered[i];
      const raw = this.getFile('/data/' + item.internal + '/content');
      const atoms = this.getAtoms(item);
      const html = new UnBinary(raw, item.path, this.paths, HTML_MAP, atoms).unicodeRepresentation;
      let title = LitContainer.opfValue(html, 'title');
      if (title.length === 0) {
        title = book.chapters.length === 0 ? book.title : ('Chapter ' + (book.chapters.length + 1));
      }
      book.chapters.push(new LitChapter(title, item.path, html));
    }

    for (let i = 0; i < allItems.length; i++) {
      const item = allItems[i];
      if (item.state.indexOf('images') >= 0) {
        try {
          book.images.set(item.path, this.getFile('/data/' + item.internal));
        } catch (e) {
          // skip unreadable image
        }
      }
    }
    return book;
  }
}
