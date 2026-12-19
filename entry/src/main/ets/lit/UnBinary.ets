/**
 * UnBinary: converts Microsoft LIT's tokenized binary markup into XHTML text.
 * Ported from calibre 9.20.0 calibre/ebooks/lit/reader.py.
 */
import { LitBytes } from './LitBytes';

export class LitMap {
  tags: (string | null)[];
  globalAttrs: Map<number, string>;
  tagAttrs: (Map<number, string> | null)[];
  constructor(tags: (string | null)[], globalAttrs: Map<number, string>,
    tagAttrs: (Map<number, string> | null)[]) {
    this.tags = tags;
    this.globalAttrs = globalAttrs;
    this.tagAttrs = tagAttrs;
  }
}

export class Atoms {
  tagAtoms: Map<number, string>;
  attrAtoms: Map<number, string>;
  constructor(tagAtoms: Map<number, string>, attrAtoms: Map<number, string>) {
    this.tagAtoms = tagAtoms;
    this.attrAtoms = attrAtoms;
  }
}

export class ParseFrame {
  depth: number;
  tagName: string | null;
  currentMap: Map<number, string> | null;
  dynamicTag: number;
  errors: number;
  inCensorship: boolean;
  isGoingDown: boolean;
  state: string;
  flags: number;
  constructor(depth: number, tagName: string | null, currentMap: Map<number, string> | null,
    dynamicTag: number, errors: number, inCensorship: boolean, isGoingDown: boolean,
    state: string, flags: number) {
    this.depth = depth;
    this.tagName = tagName;
    this.currentMap = currentMap;
    this.dynamicTag = dynamicTag;
    this.errors = errors;
    this.inCensorship = inCensorship;
    this.isGoingDown = isGoingDown;
    this.state = state;
    this.flags = flags;
  }
}

const FLAG_OPENING: number = 1 << 0;
const FLAG_CLOSING: number = 1 << 1;
const FLAG_ATOM: number = 1 << 4;

/** Minimal stand-in for a manifest item, used for href path resolution. */
export interface PathItem {
  path: string;
}

export class UnBinary {
  private manifest: Map<string, PathItem | null>;
  private tagMap: (string | null)[];
  private attrMap: Map<number, string>;
  private tagToAttrMap: (Map<number, string> | null)[];
  private tagAtoms: Map<number, string>;
  private attrAtoms: Map<number, string>;
  private dir: string;
  private cpos: number = 0;
  private out: string = '';
  private stack: ParseFrame[] = [];

  constructor(bin: Uint8Array, path: string, manifest: Map<string, PathItem | null>,
    map: LitMap, atoms: Atoms) {
    this.manifest = manifest;
    this.tagMap = map.tags;
    this.attrMap = map.globalAttrs;
    this.tagToAttrMap = map.tagAttrs;
    this.tagAtoms = atoms.tagAtoms;
    this.attrAtoms = atoms.attrAtoms;
    const slash = path.lastIndexOf('/');
    this.dir = slash >= 0 ? path.substring(0, slash) : '';
    this.binaryToText(bin);
    this.out = this.out.replace(/^\s+/, '');
    this.out = this.escapeReserved(this.out);
  }

  get unicodeRepresentation(): string {
    return this.out;
  }

  private static encodeChar(cp: number): string {
    if (cp < 128) {
      return String.fromCharCode(cp);
    }
    return '&#' + cp + ';';
  }

  private static encodeString(s: string): string {
    let out = '';
    for (let i = 0; i < s.length; i++) {
      const cp = s.codePointAt(i) as number;
      out += UnBinary.encodeChar(cp);
      if (cp > 0xFFFF) {
        i++;
      }
    }
    return out;
  }

  private escapeReserved(raw: string): string {
    raw = raw.replace(/&(?!(?:#[0-9]+|#x[0-9a-fA-F]+|[a-zA-Z_:][a-zA-Z0-9.\-_:]+);)/g, '&amp;');
    raw = raw.replace(/<<(?!!--)/g, '&lt;');
    raw = raw.replace(/>>(?=>>|[^>])/g, '&gt;');
    raw = raw.replace(/([<>])\1/g, '$1');
    return raw;
  }

  private itemPath(internalId: string): string {
    let target = internalId;
    const item = this.manifest.get(internalId);
    if (item !== undefined && item !== null) {
      target = item.path;
    }
    if (this.dir.length === 0) {
      return target;
    }
    const targetParts = target.split('/');
    const baseParts = this.dir.split('/');
    const minLen = Math.min(baseParts.length, targetParts.length);
    let idx = 0;
    for (; idx < minLen; idx++) {
      if (baseParts[idx] !== targetParts[idx]) {
        break;
      }
    }
    const parts: string[] = [];
    for (let i = idx; i < baseParts.length; i++) {
      parts.push('..');
    }
    for (let i = idx; i < targetParts.length; i++) {
      parts.push(targetParts[i]);
    }
    return parts.join('/');
  }

  private static urlNormalize(path: string): string {
    const hasSlash = path.indexOf('/') >= 0;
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
    let result = stack.join('/');
    if (hasSlash && path.startsWith('/')) {
      result = '/' + result;
    }
    return result;
  }

  private binaryToText(bin: Uint8Array): void {
    this.stack.push(new ParseFrame(0, null, null, 0, 0, false, false, 'text', 0));
    this.cpos = 0;
    while (this.stack.length > 0) {
      this.binaryToTextInner(bin);
    }
  }

  private binaryToTextInner(bin: Uint8Array): void {
    const frame = this.stack.pop() as ParseFrame;
    let depth = frame.depth;
    let tagName = frame.tagName;
    let currentMap = frame.currentMap;
    let dynamicTag = frame.dynamicTag;
    let errors = frame.errors;
    let inCensorship = frame.inCensorship;
    let isGoingDown = frame.isGoingDown;
    let state = frame.state;
    let flags = frame.flags;

    if (state === 'close tag') {
      if (tagName === null || tagName.length === 0) {
        throw new Error('Tag ends before it begins.');
      }
      this.out += UnBinary.encodeString('</' + tagName + '>');
      dynamicTag = 0;
      tagName = null;
      state = 'text';
    }

    let count = 0;
    let href = '';

    while (this.cpos < bin.length) {
      const cr = LitBytes.readUtf8Char(bin, this.cpos);
      const c = String.fromCodePoint(cr.value);
      const oc = cr.value;
      this.cpos = cr.pos;

      if (state === 'text') {
        if (oc === 0) {
          state = 'get flags';
          continue;
        } else if (c === '\u000B') {
          this.out += UnBinary.encodeString('\n');
        } else if (c === '>') {
          this.out += UnBinary.encodeString('>>');
        } else if (c === '<') {
          this.out += UnBinary.encodeString('<<');
        } else {
          this.out += UnBinary.encodeString(c);
        }
      } else if (state === 'get flags') {
        if (oc === 0) {
          state = 'text';
          continue;
        }
        flags = oc;
        state = 'get tag';
      } else if (state === 'get tag') {
        state = oc === 0 ? 'text' : 'get attr';
        if ((flags & FLAG_OPENING) !== 0) {
          const tag = oc;
          this.out += '<';
          if ((flags & FLAG_CLOSING) === 0) {
            isGoingDown = true;
          }
          if (tag === 0x8000) {
            state = 'get custom length';
            continue;
          }
          if ((flags & FLAG_ATOM) !== 0) {
            const atom = this.tagAtoms.get(tag);
            if (atom === undefined) {
              throw new Error('atom tag ' + tag + ' not in atom tag list');
            }
            tagName = atom;
            currentMap = this.attrAtoms;
          } else if (tag < this.tagMap.length && this.tagMap[tag] !== null) {
            tagName = this.tagMap[tag];
            const m = this.tagToAttrMap[tag];
            currentMap = m !== undefined && m !== null ? m : this.attrMap;
          } else {
            dynamicTag++;
            errors++;
            tagName = '?' + c + '?';
            currentMap = tag < this.tagToAttrMap.length ? this.tagToAttrMap[tag] : null;
          }
          this.out += UnBinary.encodeString(tagName as string);
        } else if ((flags & FLAG_CLOSING) !== 0) {
          if (depth === 0) {
            throw new Error('Extra closing tag at ' + this.cpos);
          }
          break;
        }
      } else if (state === 'get attr') {
        inCensorship = false;
        if (oc === 0) {
          state = 'text';
          if (!isGoingDown) {
            tagName = null;
            dynamicTag = 0;
            this.out += ' />';
          } else {
            this.out += '>';
            this.stack.push(new ParseFrame(depth, tagName, currentMap, dynamicTag, errors,
              inCensorship, false, 'close tag', flags));
            this.stack.push(new ParseFrame(depth + 1, null, null, 0, 0, false, false, 'text', 0));
            break;
          }
        } else {
          if (oc === 0x8000) {
            state = 'get attr length';
            continue;
          }
          let attr: string | undefined = undefined;
          if (currentMap !== null && currentMap.has(oc)) {
            attr = currentMap.get(oc);
          }
          if (attr === undefined || attr.length === 0) {
            attr = this.attrMap.get(oc);
          }
          if (attr === undefined || attr.length === 0) {
            throw new Error('Unknown attribute ' + oc + ' in tag ' + tagName);
          }
          if (attr.startsWith('%')) {
            inCensorship = true;
            state = 'get value length';
            continue;
          }
          this.out += ' ' + UnBinary.encodeString(attr) + '=';
          state = (attr === 'href' || attr === 'src') ? 'get href length' : 'get value length';
        }
      } else if (state === 'get value length') {
        if (!inCensorship) {
          this.out += '"';
        }
        count = oc - 1;
        if (count === 0) {
          if (!inCensorship) {
            this.out += '"';
          }
          inCensorship = false;
          state = 'get attr';
          continue;
        }
        state = 'get value';
        if (oc === 0xFFFF) {
          continue;
        }
        if (count < 0 || count > (bin.length - this.cpos)) {
          throw new Error('Invalid character count ' + count);
        }
      } else if (state === 'get value') {
        if (count === 0xFFFE) {
          if (!inCensorship) {
            this.out += UnBinary.encodeString(String(oc - 1)) + '"';
          }
          inCensorship = false;
          state = 'get attr';
        } else if (count > 0) {
          if (!inCensorship) {
            let v = c;
            if (v === '"') {
              v = '&quot;';
            } else if (v === '<') {
              v = '&lt;';
            }
            this.out += UnBinary.encodeString(v);
          }
          count--;
        }
        if (count === 0) {
          if (!inCensorship) {
            this.out += '"';
          }
          inCensorship = false;
          state = 'get attr';
        }
      } else if (state === 'get custom length') {
        count = oc - 1;
        if (count <= 0 || count > (bin.length - this.cpos)) {
          throw new Error('Invalid character count ' + count);
        }
        dynamicTag++;
        state = 'get custom';
        tagName = '';
      } else if (state === 'get custom') {
        tagName = (tagName as string) + c;
        count--;
        if (count === 0) {
          this.out += UnBinary.encodeString(tagName as string);
          state = 'get attr';
        }
      } else if (state === 'get attr length') {
        count = oc - 1;
        if (count <= 0 || count > (bin.length - this.cpos)) {
          throw new Error('Invalid character count ' + count);
        }
        this.out += ' ';
        state = 'get custom attr';
      } else if (state === 'get custom attr') {
        this.out += UnBinary.encodeString(c);
        count--;
        if (count === 0) {
          this.out += '=';
          state = 'get value length';
        }
      } else if (state === 'get href length') {
        count = oc - 1;
        if (count <= 0 || count > (bin.length - this.cpos)) {
          throw new Error('Invalid character count ' + count);
        }
        href = '';
        state = 'get href';
      } else if (state === 'get href') {
        href += c;
        count--;
        if (count === 0) {
          const hash = href.indexOf('#');
          let doc = href;
          let frag = '';
          if (hash >= 0) {
            doc = href.substring(0, hash);
            frag = href.substring(hash + 1);
          }
          let path = this.itemPath(doc.length > 0 ? doc.substring(1) : doc);
          if (frag.length > 0) {
            path += '#' + frag;
          }
          path = UnBinary.urlNormalize(path);
          this.out += '"' + UnBinary.encodeString(path) + '"';
          state = 'get attr';
        }
      }
    }
  }
}
