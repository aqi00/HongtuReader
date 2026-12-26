/*
 * MailParser.ets
 *
 * Pure ArkTS EML (RFC 5322 + MIME RFC 2045/2046/2047/2049) parser.
 *
 * Covers:
 *  - Header folding (RFC 5322)
 *  - RFC 2047 Q / B encoded-words (Subject / From / To / ...)
 *  - multipart/related + multipart/alternative nesting
 *  - Content-Transfer-Encoding: 7bit / 8bit / quoted-printable / base64
 *  - Common charsets: UTF-8 / GB18030 / ISO-8859-1 / US-ASCII / GBK ...
 *  - Content-ID inline image resolution (cid:xxx -> <xxx>)
 *  - Attachment extraction to sandbox
 *
 * No native deps, no WASM, no network IO.
 */

import { fileIo } from '@kit.CoreFileKit';
import { util } from '@kit.ArkTS';

/* ============================================================
 * Public data model
 * ============================================================ */

export interface MailHeader {
  name: string;
  value: string;
}

export interface AttachmentInfo {
  fileName: string;
  contentType: string;
  size: number;
  savedPath: string;
  contentId: string;
  isInline: boolean;
  /** 解码后的字节内容，供落盘使用（不参与 UI 展示） */
  data?: Uint8Array;
}

export interface ParseResult {
  success: boolean;
  error: string;
  from: string;
  to: string;
  cc: string;
  bcc: string;
  subject: string;
  date: string;
  messageId: string;
  headers: MailHeader[];
  html: string;
  attachments: AttachmentInfo[];
}

interface MailPart {
  headers: Record<string, string>;   // lower-case name -> raw value
  contentType: string;               // e.g. "multipart/related"
  charset: string;                   // lower-case, default ""
  transferEncoding: string;          // 7bit / 8bit / quoted-printable / base64 / ""
  boundary: string;                  // for multipart only
  isMultipart: boolean;
  contentDisposition: string;        // attachment / inline / ""
  fileName: string;
  contentId: string;                 // angle-stripped
  rawBody: Uint8Array;               // undecoded bytes between headers & boundary
  textContent: string;               // decoded text
  htmlContent: string;               // decoded html
  children: MailPart[];
}

/** 一组解析后的头部（列表 + 小写名索引） */
interface HeaderBlock {
  list: MailHeader[];
  map: Record<string, string>;
}

/** ASCII 字符串转字节（boundary 均为 ASCII，无需依赖 TextEncoder） */
function asciiBytes(s: string): Uint8Array {
  const out = new Uint8Array(s.length);
  for (let i = 0; i < s.length; i++) {
    out[i] = s.charCodeAt(i) & 0xFF;
  }
  return out;
}

/* ============================================================
 * Base64 decoder (no ArkTS util.Base64 needed — tiny)
 * ============================================================ */

const B64_MAP: number[] = ((): number[] => {
  const m: number[] = new Array(128).fill(-1);
  for (let i = 'A'.charCodeAt(0); i <= 'Z'.charCodeAt(0); i++) m[i] = i - 65;
  for (let i = 'a'.charCodeAt(0); i <= 'z'.charCodeAt(0); i++) m[i] = i - 71;
  for (let i = '0'.charCodeAt(0); i <= '9'.charCodeAt(0); i++) m[i] = i + 4;
  m['+'.charCodeAt(0)] = 62;
  m['/'.charCodeAt(0)] = 63;
  return m;
})();

function decodeBase64(input: string): Uint8Array {
  // Strip whitespace and trailing '=' padding
  const s = input.replace(/\s+/g, '').replace(/=+$/, '');
  const out = new Uint8Array(Math.floor((s.length * 3) / 4));
  let bi = 0;
  let buf = 0;
  let bits = 0;
  for (let i = 0; i < s.length; i++) {
    const v = B64_MAP[s.charCodeAt(i)];
    if (!(v >= 0)) continue;
    buf = (buf << 6) | v;
    bits += 6;
    if (bits >= 8) {
      bits -= 8;
      out[bi++] = (buf >> bits) & 0xFF;
    }
  }
  return out.slice(0, bi);
}

/* ============================================================
 * Quoted-printable decoder
 * ============================================================ */

function decodeQuotedPrintable(input: string): string {
  // Normalize CRLF -> LF
  const s = input.replace(/\r\n/g, '\n');
  // 分块拼接，避免长正文逐字符 += 造成 O(n²)
  const chunks: string[] = [];
  let buf = '';
  let i = 0;
  while (i < s.length) {
    const ch = s.charAt(i);
    if (ch === '=' && i + 1 < s.length) {
      const n1 = s.charAt(i + 1);
      const n2 = s.charAt(i + 2);
      // soft line break: "=\n" or "=\r\n"
      if (n1 === '\n') { i += 2; continue; }
      if (n1 === '\r' && i + 2 < s.length && s.charAt(i + 2) === '\n') { i += 3; continue; }
      // hex encoded byte
      if (isHex(n1) && isHex(n2)) {
        buf += String.fromCharCode(parseInt(n1 + n2, 16));
        if (buf.length >= 4096) {
          chunks.push(buf);
          buf = '';
        }
        i += 3;
        continue;
      }
    }
    buf += ch;
    if (buf.length >= 4096) {
      chunks.push(buf);
      buf = '';
    }
    i++;
  }
  if (buf.length > 0) chunks.push(buf);
  return chunks.join('');
}

function isHex(c: string): boolean {
  return (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f') || (c >= 'A' && c <= 'F');
}

/* ============================================================
 * Charset decoder: bytes -> string using ArkTS TextDecoder
 * ============================================================ */

export function bytesToString(bytes: Uint8Array, charset: string): string {
  const cs = normalizeCharset(charset);
  try {
    const dec = util.TextDecoder.create(cs, { fatal: false });
    return dec.decodeToString(bytes);
  } catch (_e) {
    // fallback: UTF-8
    try {
      const dec = util.TextDecoder.create('utf-8', { fatal: false });
      return dec.decodeToString(bytes);
    } catch (_e2) {
      // last resort（分块拼接，避免大文件逐字符 += 导致 O(n²) 卡死）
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
  }
}

function normalizeCharset(cs: string): string {
  const c = (cs || '').toLowerCase().trim();
  if (c === '' || c === 'ascii' || c === 'us-ascii') return 'utf-8';
  if (c === 'gbk') return 'gb18030';
  // ArkTS TextDecoder 不支持 iso-8859-1 名称，用 us-ascii 做 header 解析是够用的
  if (c === 'iso-8859-1' || c === 'latin1' || c === 'latin-1') return 'us-ascii';
  if (c === 'big5') return 'big5';
  return c;
}

/* ============================================================
 * RFC 2047 Q/B encoded-word decoder
 * ============================================================ */

const ENCWORD_RE = /=\?([^?]+)\?([QqBb])\?([^?]*)\?=/g;

function decodeRfc2047(value: string): string {
  if (!value) return value;
  // 相邻 encoded-word 之间的空白按规范应忽略（含折行展开后的单个空格）
  let merged = value.replace(/\?=\s+=\?/g, '?==?');
  let out = '';
  let lastIndex = 0;
  let m: RegExpExecArray | null;
  ENCWORD_RE.lastIndex = 0;
  while ((m = ENCWORD_RE.exec(merged)) !== null) {
    out += merged.substring(lastIndex, m.index);
    const charset = m[1];
    const enc = m[2].toUpperCase();
    const payload = m[3];
    let decoded: string;
    if (enc === 'B') {
      const bytes = decodeBase64(payload);
      decoded = bytesToString(bytes, charset);
    } else {
      // Q: '_' -> ' ', '=' + hex
      const q = payload.replace(/_/g, '=20');
      const bytes = qpStringToBytes(q);
      decoded = bytesToString(bytes, charset);
    }
    out += decoded;
    lastIndex = ENCWORD_RE.lastIndex;
  }
  out += merged.substring(lastIndex);
  return out.trim();
}

function qpStringToBytes(input: string): Uint8Array {
  const out = new Uint8Array(input.length);
  let bi = 0;
  let i = 0;
  while (i < input.length) {
    const c = input.charAt(i);
    if (c === '=' && i + 2 < input.length && isHex(input.charAt(i + 1)) && isHex(input.charAt(i + 2))) {
      out[bi++] = parseInt(input.substr(i + 1, 2), 16);
      i += 3;
    } else {
      out[bi++] = c.charCodeAt(0) & 0xFF;
      i++;
    }
  }
  return out.slice(0, bi);
}

/* ============================================================
 * File I/O
 * ============================================================ */

export function readAllBytes(path: string): Uint8Array {
  const file = fileIo.openSync(path, fileIo.OpenMode.READ_ONLY);
  try {
    const stat = fileIo.statSync(path);
    const len = stat.size;
    // 注意：本 SDK 的 readSync 只接受 ArrayBuffer（传 Uint8Array 会报 Invalid argument），
    // 且文件指针会自动前移，故使用固定块缓冲循环读取，不再传 offset。
    const chunkSize = 64 * 1024;
    const chunk = new Uint8Array(chunkSize);
    const out = new Uint8Array(len);
    let total = 0;
    while (total < len) {
      const read = fileIo.readSync(file.fd, chunk.buffer);
      if (read <= 0) break;
      const n = Math.min(read, len - total);
      out.set(chunk.subarray(0, n), total);
      total += n;
    }
    return out.slice(0, total);
  } finally {
    fileIo.closeSync(file);
  }
}

/** 在字节层面定位 header 与 body 的分隔（返回分隔符起始下标，未找到返回 -1） */
function findHeaderBodySplitBytes(bytes: Uint8Array): number {
  // 优先 \r\n\r\n
  for (let i = 0; i + 3 < bytes.length; i++) {
    if (bytes[i] === 0x0D && bytes[i + 1] === 0x0A && bytes[i + 2] === 0x0D && bytes[i + 3] === 0x0A) {
      return i;
    }
  }
  // 兼容 \n\n
  for (let i = 0; i + 1 < bytes.length; i++) {
    if (bytes[i] === 0x0A && bytes[i + 1] === 0x0A) {
      return i;
    }
  }
  return -1;
}

/** 分隔符长度：\r\n\r\n -> 4，\n\n -> 2 */
function headerBodySepLen(bytes: Uint8Array, idx: number): number {
  if (bytes[idx] === 0x0D) return 4;
  return 2;
}

/** 只读取文件头部若干字节，用于格式探测（避免为探测而读取整个邮箱文件） */
export function readFirstBytes(path: string, count: number): Uint8Array {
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

/* ============================================================
 * EML header parsing
 * ============================================================ */

/**
 * Split raw text (after header/body separation) into individual header lines,
 * unwrapping continuation lines (folding per RFC 5322).
 */
function unfoldHeaders(rawText: string): string[] {
  // Line may end with CRLF or LF; continuation line starts with SP or HTAB
  const normalized = rawText.replace(/\r\n/g, '\n').replace(/\r/g, '\n');
  // Fold: replace newline + (SP|HT) with single SP
  const unfolded = normalized.replace(/\n([ \t])/g, ' ');
  const lines: string[] = [];
  const parts = unfolded.split('\n');
  for (const p of parts) {
    const t = p.trim();
    if (t.length > 0) lines.push(t);
  }
  return lines;
}

function parseHeaderBlock(headerText: string): HeaderBlock {
  const lines = unfoldHeaders(headerText);
  const list: MailHeader[] = [];
  const map: Record<string, string> = {};
  for (const line of lines) {
    const colon = line.indexOf(':');
    if (colon <= 0) continue;
    const name = line.substring(0, colon).trim();
    const value = decodeRfc2047(line.substring(colon + 1).trim());
    list.push({ name: name, value: value });
    map[name.toLowerCase()] = value;
  }
  const block: HeaderBlock = { list: list, map: map };
  return block;
}

/** Extract a parameter from a Content-Type / Content-Disposition header.
 *  e.g. "multipart/related; boundary=\"abc\"" with param "boundary" -> "abc"
 *       "text/plain; charset=UTF-8"            with param "charset"  -> "utf-8"
 *       "attachment; filename=\"report.pdf\""   with param "filename" -> "report.pdf"
 */
function extractParam(headerValue: string, param: string): string {
  if (!headerValue) return '';
  const lname = param.toLowerCase();
  // walk through header parts separated by ';'
  const parts = headerValue.split(';');
  for (let i = 1; i < parts.length; i++) {
    const seg = parts[i].trim();
    const eq = seg.indexOf('=');
    if (eq <= 0) continue;
    const k = seg.substring(0, eq).trim().toLowerCase();
    if (k !== lname) continue;
    let v = seg.substring(eq + 1).trim();
    if (v.length >= 2 && v.startsWith('"') && v.endsWith('"')) {
      v = v.substring(1, v.length - 1);
    } else if (v.length >= 2 && v.startsWith("'") && v.endsWith("'")) {
      v = v.substring(1, v.length - 1);
    }
    // Strip possible RFC2231 charset prefix like "GB18030''%xx%xx..." — not required for samples
    return v;
  }
  return '';
}

function stripAngle(s: string): string {
  if (!s) return s;
  let v = s.trim();
  if (v.startsWith('<')) v = v.substring(1);
  if (v.endsWith('>')) v = v.substring(0, v.length - 1);
  return v.trim();
}

/** 百分号编码转字节（RFC 2231 参数值） */
function percentToBytes(v: string): Uint8Array {
  const out = new Uint8Array(v.length);
  let bi = 0;
  let i = 0;
  while (i < v.length) {
    if (v.charAt(i) === '%' && i + 2 < v.length &&
      isHex(v.charAt(i + 1)) && isHex(v.charAt(i + 2))) {
      out[bi++] = parseInt(v.substring(i + 1, i + 3), 16);
      i += 3;
    } else {
      out[bi++] = v.charCodeAt(i) & 0xFF;
      i++;
    }
  }
  return out.slice(0, bi);
}

/** 去掉参数值两侧的引号 */
function unquoteParam(v: string): string {
  if (v.length >= 2 && v.startsWith('"') && v.endsWith('"')) return v.substring(1, v.length - 1);
  if (v.length >= 2 && v.startsWith("'") && v.endsWith("'")) return v.substring(1, v.length - 1);
  return v;
}

/** 取 RFC 2231 参数：优先 xxx*（含 xxx*0* 连续段），否则返回 '' */
function extractRfc2231Param(headerValue: string, base: string): string {
  if (!headerValue || headerValue.indexOf('*') < 0) return '';
  const parts = headerValue.split(';');
  let charset = 'utf-8';

  // 单段形式：filename*=UTF-8''%E4%BA%92...
  for (let i = 1; i < parts.length; i++) {
    const seg = parts[i].trim();
    const eq = seg.indexOf('=');
    if (eq <= 0) continue;
    const k = seg.substring(0, eq).trim().toLowerCase();
    if (k !== base + '*') continue;
    let v = unquoteParam(seg.substring(eq + 1).trim());
    const q = v.indexOf("''");
    if (q >= 0) {
      charset = v.substring(0, q);
      v = v.substring(q + 2);
    }
    return bytesToString(percentToBytes(v), charset);
  }

  // 连续段形式：filename*0*=UTF-8''%E4%BA%92; filename*1*=%E8%81%94
  let data = '';
  let found = false;
  for (let idx = 0; idx < 20; idx++) {
    const keyEnc = base + '*' + idx + '*';
    const keyRaw = base + '*' + idx;
    let piece = '';
    for (let i = 1; i < parts.length; i++) {
      const seg = parts[i].trim();
      const eq = seg.indexOf('=');
      if (eq <= 0) continue;
      const k = seg.substring(0, eq).trim().toLowerCase();
      if (k === keyEnc || k === keyRaw) {
        piece = unquoteParam(seg.substring(eq + 1).trim());
        break;
      }
    }
    if (!piece) break;
    if (idx === 0) {
      const q = piece.indexOf("''");
      if (q >= 0) {
        charset = piece.substring(0, q);
        piece = piece.substring(q + 2);
      }
    }
    data += piece;
    found = true;
  }
  if (!found) return '';
  return bytesToString(percentToBytes(data), charset);
}

/* ============================================================
 * MIME part parsing
 * ============================================================ */

function buildPart(headers: Record<string, string>, rawBody: Uint8Array): MailPart {
  const ct = headers['content-type'] || '';
  const cd = headers['content-disposition'] || '';
  const cte = headers['content-transfer-encoding'] || '';

  const part: MailPart = {
    headers: headers,
    contentType: ct.split(';')[0].trim().toLowerCase(),
    charset: extractParam(ct, 'charset').toLowerCase(),
    transferEncoding: cte.trim().toLowerCase(),
    boundary: extractParam(ct, 'boundary'),
    isMultipart: ct.split(';')[0].trim().toLowerCase().startsWith('multipart/'),
    contentDisposition: cd.split(';')[0].trim().toLowerCase(),
    fileName: '',
    contentId: stripAngle(headers['content-id'] || ''),
    rawBody: rawBody,
    textContent: '',
    htmlContent: '',
    children: []
  };
  // filename — 优先 RFC2231 扩展参数，其次 RFC2047 编码词，最后裸值
  const rfc2231 = extractRfc2231Param(cd, 'filename');
  if (rfc2231) {
    part.fileName = rfc2231;
  } else {
    const rfc2231n = extractRfc2231Param(ct, 'name');
    if (rfc2231n) {
      part.fileName = rfc2231n;
    } else {
      let fn = extractParam(cd, 'filename');
      if (!fn) fn = extractParam(ct, 'name');
      if (fn) part.fileName = decodeRfc2047(fn);
    }
  }
  return part;
}

/**
 * Split a byte buffer into sub-parts by the given boundary.
 * Boundary lines come in the form "\r\n--boundary" (or leading "--boundary" at top).
 * The closing delimiter is "--boundary--".
 * Each raw chunk between boundaries is returned as Uint8Array (without boundary markers).
 */
function splitByBoundary(bytes: Uint8Array, boundary: string): Uint8Array[] {
  const result: Uint8Array[] = [];
  const delimBytes = asciiBytes('--' + boundary);
  const closeBytes = asciiBytes('--' + boundary + '--');

  // Scan for occurrences
  const markers: number[] = [];
  let i = 0;
  while (i <= bytes.length - delimBytes.length) {
    let found = true;
    for (let j = 0; j < delimBytes.length; j++) {
      if (bytes[i + j] !== delimBytes[j]) { found = false; break; }
    }
    if (!found) { i++; continue; }
    // Check that boundary is at line start (preceded by CRLF or start)
    if (i !== 0 && bytes[i - 1] !== 0x0A && bytes[i - 1] !== 0x0D) { i++; continue; }
    markers.push(i);
    // Is it closing?
    if (i + closeBytes.length <= bytes.length) {
      let isClose = true;
      for (let j = 0; j < closeBytes.length; j++) {
        if (bytes[i + j] !== closeBytes[j]) { isClose = false; break; }
      }
      if (isClose) break;
    }
    i += delimBytes.length;
  }

  // Each segment between markers[0]...markers[n] is a part;
  // the very first content chunk (bytes[0..markers[0]]) is skipped — it's usually preamble.
  for (let k = 0; k < markers.length - 1; k++) {
    const startOfNext = markers[k + 1];
    let segStart = markers[k] + delimBytes.length;
    let segEnd = startOfNext;
    // Skip leading CRLF after boundary
    if (segStart < segEnd && bytes[segStart] === 0x0D) segStart++;
    if (segStart < segEnd && bytes[segStart] === 0x0A) segStart++;
    // Skip trailing CRLF before next boundary
    if (segEnd > segStart && bytes[segEnd - 1] === 0x0A) segEnd--;
    if (segEnd > segStart && bytes[segEnd - 1] === 0x0D) segEnd--;
    if (segEnd > segStart) {
      result.push(bytes.slice(segStart, segEnd));
    } else {
      result.push(new Uint8Array(0));
    }
  }
  return result;
}

/** Parse a single part's raw bytes: split header/body, build MailPart, recurse multiparts. */
function parsePart(bytes: Uint8Array, defaultCharset: string): MailPart {
  // Find \r\n\r\n or \n\n that separates headers from body（按字节定位，避免字符/字节下标错位）
  const headerBodyIdx = findHeaderBodySplitBytes(bytes);
  let headers: Record<string, string> = {};
  let bodyBytes: Uint8Array = new Uint8Array(0);
  if (headerBodyIdx >= 0) {
    const headerText = bytesToString(bytes.slice(0, headerBodyIdx), 'utf-8');
    const block = parseHeaderBlock(headerText);
    headers = block.map;
    bodyBytes = bytes.slice(headerBodyIdx + headerBodySepLen(bytes, headerBodyIdx));
  }
  const part = buildPart(headers, bodyBytes);
  completePart(part, defaultCharset);
  return part;
}

/** 用已解析的 headers + 原始 body 完成一个 part（顶层正文走这里，不再二次切 header） */
function buildTopPart(headers: Record<string, string>, bodyBytes: Uint8Array): MailPart {
  const part = buildPart(headers, bodyBytes);
  completePart(part, 'utf-8');
  return part;
}

/** 多部件递归拆分 / 叶子内容解码 */
function completePart(part: MailPart, defaultCharset: string): void {
  if (part.charset === '') part.charset = defaultCharset;

  if (part.isMultipart && part.boundary !== '') {
    const subChunks = splitByBoundary(part.rawBody, part.boundary);
    for (const chunk of subChunks) {
      const child = parsePart(chunk, part.charset);
      part.children.push(child);
    }
  } else {
    decodePartContent(part);
  }
}

function decodePartContent(part: MailPart): void {
  const ct = part.contentType;
  const cte = part.transferEncoding;
  const charset = part.charset || 'utf-8';
  const raw = part.rawBody;

  if (ct === 'text/plain' || ct === 'text/html' || ct.startsWith('text/')) {
    let text = '';
    if (cte === 'base64') {
      // raw is already bytes — need string form of base64 payload first
      const ascii = bytesToString(raw, 'us-ascii');
      const decoded = decodeBase64(ascii);
      text = bytesToString(decoded, charset);
    } else if (cte === 'quoted-printable') {
      const qp = bytesToString(raw, 'us-ascii');
      const str = decodeQuotedPrintable(qp);
      // after qp decode we have latin-1 bytes as JS string chars; re-encode with actual charset
      // quoted-printable's =XX bytes are raw bytes, decode them back and apply charset
      const bytes = new Uint8Array(str.length);
      for (let i = 0; i < str.length; i++) bytes[i] = str.charCodeAt(i) & 0xFF;
      text = bytesToString(bytes, charset);
    } else {
      // 7bit / 8bit / binary / empty — directly apply charset
      text = bytesToString(raw, charset);
    }

    if (ct === 'text/plain') part.textContent = text;
    else if (ct === 'text/html') part.htmlContent = text;
    else part.textContent = text; // fallback text/...
  }
  // Non-text parts (image/*, application/*) leave rawBody as-is — caller handles attachments
}

/* ============================================================
 * HTML assembly from part tree
 * ============================================================ */

function pickHtml(part: MailPart, inlineMap: Map<string, string>, attachments: AttachmentInfo[]): string {
  // Leaves first
  if (!part.isMultipart) {
    // non-text leaves -> inline image or attachment
    if (!part.contentType.startsWith('text/')) {
      saveNonTextPart(part, inlineMap, attachments);
      return '';
    }
    if (part.contentType === 'text/html') return part.htmlContent;
    if (part.contentType === 'text/plain') return textToHtml(part.textContent);
    return '';
  }
  // multipart/alternative -> prefer html over plain
  if (part.contentType === 'multipart/alternative') {
    let plain = '';
    let rich = '';
    for (const c of part.children) {
      const rendered = pickHtml(c, inlineMap, attachments);
      if (c.contentType === 'text/plain') {
        if (!plain) plain = rendered;
      } else if (c.contentType === 'text/html' || c.contentType === 'multipart/related') {
        // 有的邮件结构是 alternative[plain, related[html, images]]
        if (rendered) rich = rendered;
      }
    }
    return rich || plain;
  }
  // multipart/related -> 正文通常是首个 text/html 或 multipart/alternative 子节点，其余为内联资源
  if (part.contentType === 'multipart/related') {
    let primary = '';
    let primaryPlain = '';
    for (const c of part.children) {
      const rendered = pickHtml(c, inlineMap, attachments);
      const isRich = c.contentType === 'text/html' || c.contentType === 'multipart/alternative';
      if (isRich && !primary && rendered) primary = rendered;
      else if (c.contentType === 'text/plain' && !primaryPlain) primaryPlain = rendered;
    }
    return primary || primaryPlain;
  }
  // multipart/mixed / multipart/* -> concatenate all visible parts
  let acc = '';
  for (const c of part.children) {
    const rendered = pickHtml(c, inlineMap, attachments);
    if (rendered) acc += '<div style="margin:1em 0">' + rendered + '</div>';
  }
  return acc;
}

export function textToHtml(text: string): string {
  let escaped = text
    .replace(/&/g, '&amp;')
    .replace(/</g, '&lt;')
    .replace(/>/g, '&gt;')
    .replace(/"/g, '&quot;');
  escaped = escaped.replace(/\n/g, '<br>');
  return '<div style="white-space:pre-wrap;word-break:break-word">' + escaped + '</div>';
}

/* ============================================================
 * Attachment saving
 * ============================================================ */

function saveNonTextPart(part: MailPart, inlineMap: Map<string, string>, attachments: AttachmentInfo[]): void {
  if (part.contentType.startsWith('multipart/')) return;
  const raw = part.rawBody;
  let decodedBytes: Uint8Array = raw;
  if (part.transferEncoding === 'base64') {
    decodedBytes = decodeBase64(bytesToString(raw, 'us-ascii'));
  } else if (part.transferEncoding === 'quoted-printable') {
    const qp = bytesToString(raw, 'us-ascii');
    const str = decodeQuotedPrintable(qp);
    const bytes = new Uint8Array(str.length);
    for (let i = 0; i < str.length; i++) bytes[i] = str.charCodeAt(i) & 0xFF;
    decodedBytes = bytes;
  }

  // Determine filename
  const base = part.fileName || guessExtFromType(part.contentType);

  // Write to a temp location — caller provides outDir when using extractAttachments();
  // here we only record info for attachments() API.
  attachments.push({
    fileName: base,
    contentType: part.contentType,
    size: decodedBytes.length,
    savedPath: '',
    contentId: part.contentId,
    isInline: part.contentDisposition === 'inline' || !!part.contentId,
    data: decodedBytes
  });

  // If it has a CID, record for inline resolution
  if (part.contentId) {
    const ext = guessExtFromType(part.contentType);
    inlineMap.set(part.contentId, 'data:' + part.contentType + ';base64,' + base64FromBytes(decodedBytes));
    // also store for writing later — use placeholder path; real path filled by extractAttachments
    inlineMap.set(part.contentId + '_path', base);
  }
}

export function base64FromBytes(bytes: Uint8Array): string {
  // 分块拼接：大图片（上百 KB）逐字符 += 会退化为 O(n²) 直接卡死界面
  const chunks: string[] = [];
  let s = '';
  const chars = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/';
  let buf = 0;
  let bits = 0;
  for (let i = 0; i < bytes.length; i++) {
    buf = (buf << 8) | bytes[i];
    bits += 8;
    while (bits >= 6) {
      bits -= 6;
      s += chars.charAt((buf >> bits) & 0x3F);
      if (s.length >= 4096) {
        chunks.push(s);
        s = '';
      }
    }
  }
  if (bits > 0) {
    buf = buf << (6 - bits);
    s += chars.charAt(buf & 0x3F);
  }
  chunks.push(s);
  let out = chunks.join('');
  while (out.length % 4 !== 0) out += '=';
  return out;
}

function guessExtFromType(ct: string): string {
  const map: Record<string, string> = {
    'image/png': 'image.png',
    'image/jpeg': 'image.jpg',
    'image/gif': 'image.gif',
    'image/webp': 'image.webp',
    'image/bmp': 'image.bmp',
    'application/pdf': 'file.pdf',
    'application/octet-stream': 'attachment.bin'
  };
  return map[ct] || 'attachment.bin';
}

/* ============================================================
 * HTML post-processing
 * ============================================================ */

/** 无法解析的 cid 图片用可见占位替换，避免出现破图 */
export function replaceUnresolvedCidImages(html: string, inlineMap: Map<string, string>): string {
  return html.replace(/<img\b[^>]*>/gi, (tag: string) => {
    const m = tag.match(/src\s*=\s*["']?\s*cid:([^"'\s>]+)/i);
    if (!m) return tag;
    if (inlineMap.get(m[1])) return tag;
    const alt = tag.match(/alt\s*=\s*["']([^"']*)["']/i);
    const label = alt ? alt[1] : '图片';
    return '<span style="display:inline-block;padding:6px 10px;border:1px dashed #c0c0c0;' +
      'border-radius:4px;color:#999;font-size:13px">[图片未包含：' + label + ']</span>';
  });
}

export function resolveCid(html: string, inlineMap: Map<string, string>): string {
  return html.replace(/cid:([^"'\s>]+)/g, (_, cid: string) => {
    const v = inlineMap.get(cid);
    return v ? v : 'cid:' + cid;
  });
}

export function buildEmailBodyHtml(body: string): string {
  if (!body) body = '<p style="color:#888">(邮件正文为空)</p>';
  // 超宽块（固定像素宽的签名表格等）按比例缩放到正文可用宽度，避免整页被缩成 980px 概览或横向溢出
  const fitScript = '<script>(function(){' +
    'function fitWide(){' +
    'var d=document.documentElement;var vw=d.clientWidth;if(!vw)return;' +
    'var cs=getComputedStyle(document.body);' +
    'var avail=vw-(parseFloat(cs.paddingLeft)||0)-(parseFloat(cs.paddingRight)||0);' +
    'if(avail<=0)return;' +
    'var all=document.querySelectorAll("body *");' +
    'for(var i=0;i<all.length;i++){' +
    'var el=all[i];var tag=el.tagName;' +
    'if(tag==="SCRIPT"||tag==="STYLE")continue;' +
    'var w=el.getBoundingClientRect().width;' +
    'if(w>avail+1){' +
    'var p=el.parentElement;var pw=p?p.getBoundingClientRect().width:0;' +
    'if(pw<=avail+1){el.style.zoom=(avail/w);}' +
    '}' +
    '}' +
    '}' +
    'fitWide();' +
    'window.addEventListener("load",fitWide);' +
    'window.addEventListener("resize",fitWide);' +
    '})();</script>';
  return '<!DOCTYPE html><html><head>' +
    '<meta charset="utf-8">' +
    '<meta name="viewport" content="width=device-width,initial-scale=1">' +
    '<style>' +
    'html,body{margin:0;padding:0;width:100%;max-width:100%;overflow-x:hidden}' +
    'body{font-family:sans-serif;line-height:1.6;padding:8px;box-sizing:border-box;color:#222;background:#fff;' +
    'word-wrap:break-word;overflow-wrap:break-word}' +
    'img{max-width:100%!important;height:auto!important}' +
    'p{margin:0 0 0.6em 0}' +
    'blockquote{border-left:3px solid #ccc;margin:0.5em 0;padding:0 12px;color:#555}' +
    'a{color:#0366d6}' +
    '</style></head><body>' +
    body +
    fitScript +
    '</body></html>';
}

/* ============================================================
 * Top-level parse
 * ============================================================ */

/** 构造一个空的解析结果，供错误分支与各封装格式复用 */
export function createEmptyParseResult(): ParseResult {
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
  return result;
}

export class MailParser {

  /**
   * Parse an .eml file into a structured email representation and render HTML body.
   * @param emlPath  Path to the .eml file (readable, e.g. sandbox or resource dir)
   * @param outDir   Directory where attachments are saved. Pass '' to skip saving —
   *                 inline images are still embedded as data URLs.
   */
  static parse(emlPath: string, outDir: string = ''): ParseResult {
    let bytes: Uint8Array;
    try {
      bytes = readAllBytes(emlPath);
    } catch (e) {
      const result = createEmptyParseResult();
      result.error = '无法读取文件: ' + String(e);
      return result;
    }
    return parseBytes(bytes, outDir);
  }
}

/**
 * 解析已读入内存的 RFC822/MIME 邮件字节。
 * EMLX / MBOX 等封装格式剥离外层包装后复用此入口。
 */
export function parseBytes(bytes: Uint8Array, outDir: string = ''): ParseResult {
    const result = createEmptyParseResult();
    if (!bytes || bytes.length === 0) {
      result.error = '文件为空';
      return result;
    }

    // 在字节层面定位顶层 header/body 分隔
    const splitIdx = findHeaderBodySplitBytes(bytes);
    if (splitIdx < 0) {
      result.error = 'EML 缺少 header/body 分隔符';
      return result;
    }
    const topBlock = parseHeaderBlock(bytesToString(bytes.slice(0, splitIdx), 'utf-8'));
    const map = topBlock.map;
    result.headers = topBlock.list;
    result.from = map['from'] || '';
    result.to = map['to'] || '';
    result.cc = map['cc'] || '';
    result.bcc = map['bcc'] || '';
    result.subject = map['subject'] || '(无主题)';
    result.date = map['date'] || '';
    result.messageId = map['message-id'] || '';

    // 顶层 body 直接按顶层 headers 构建，避免把正文里的空行误判为 header/body 分隔
    const bodyBytes = bytes.slice(splitIdx + headerBodySepLen(bytes, splitIdx));

    const topPart = buildTopPart(map, bodyBytes);

    const inlineMap = new Map<string, string>();
    let htmlBody = pickHtml(topPart, inlineMap, result.attachments);
    htmlBody = replaceUnresolvedCidImages(htmlBody, inlineMap);
    htmlBody = resolveCid(htmlBody, inlineMap);

    // 附件落盘：直接使用解析阶段已解码好的字节，避免再次按 cid 反查（cid 为空时会误取整个相关体）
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

    result.html = buildEmailBodyHtml(htmlBody);
    result.success = true;
    return result;
}

/* ---- helpers for attachment saving ---- */

export function safeFileName(name: string, idx: number): string {
  let n = name || ('attachment_' + idx);
  n = n.replace(/[\\/:*?"<>|]/g, '_');
  if (n.length > 80) n = n.substring(0, 80);
  return n;
}

export function writeBytesToFile(path: string, bytes: Uint8Array): void {
  const file = fileIo.openSync(path, fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC);
  try {
    // writeSync 只接受 ArrayBuffer；确保 buffer 精确等于待写内容
    const exact = new Uint8Array(bytes);
    fileIo.writeSync(file.fd, exact.buffer);
  } catch (e) {
    console.info('error: ' + e);
  } finally {
    fileIo.closeSync(file);
  }
}
