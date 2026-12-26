/*
 * MboxParser.ets
 *
 * Pure ArkTS mbox mailbox parser (mboxo / mboxrd).
 *
 *  - Messages are separated by a line starting with "From " (envelope line).
 *  - Body lines escaped as ">From " by mboxrd are restored to "From ".
 *  - Each message is handed to MailParser.parseBytes(), so headers, MIME,
 *    inline images and attachments are handled exactly as for .eml.
 *
 * No native deps, no WASM, no network IO.
 */

import { fileIo } from '@kit.CoreFileKit';
import { parseBytes, ParseResult, readAllBytes, readFirstBytes } from './MailParser';

export interface MboxMessage {
  /** mbox 信封行 "From <sender> ..." 中的发件人 */
  envelopeFrom: string;
  result: ParseResult;
}

export interface MboxParseResult {
  success: boolean;
  error: string;
  messages: MboxMessage[];
}

interface MessageRange {
  start: number;
  end: number;
  envelopeFrom: string;
}

function failed(error: string): MboxParseResult {
  const out: MboxParseResult = { success: false, error: error, messages: [] };
  return out;
}

export class MboxParser {

  /** 轻量探测：文件是否以 mbox 信封行 "From " 开头（参考 omnimail 的 detectFormat） */
  static isMboxFile(path: string): boolean {
    try {
      const head = readFirstBytes(path, 5);
      return head.length === 5 && head[0] === 0x46 && head[1] === 0x72 &&
        head[2] === 0x6F && head[3] === 0x6D && head[4] === 0x20;
    } catch (_e) {
      return false;
    }
  }

  static parse(path: string, outDir: string = ''): MboxParseResult {
    let bytes: Uint8Array;
    try {
      bytes = readAllBytes(path);
    } catch (e) {
      return failed('无法读取 MBOX 文件: ' + String(e));
    }
    if (!bytes || bytes.length === 0) {
      return failed('MBOX 文件为空');
    }

    const ranges = MboxParser.splitMessages(bytes);
    if (ranges.length === 0) {
      return failed('MBOX 文件中未找到邮件');
    }

    const messages: MboxMessage[] = [];
    for (let i = 0; i < ranges.length; i++) {
      const range = ranges[i];
      const messageBytes = MboxParser.unescapeFromLines(bytes.slice(range.start, range.end));
      // 多封邮件可能带同名附件，按序号分目录落盘，避免互相覆盖
      let messageDir = '';
      if (outDir) {
        messageDir = outDir + '/mbox_' + (i + 1);
        MboxParser.ensureDir(messageDir);
      }
      const result = parseBytes(messageBytes, messageDir);
      const message: MboxMessage = { envelopeFrom: range.envelopeFrom, result: result };
      messages.push(message);
    }

    const out: MboxParseResult = { success: true, error: '', messages: messages };
    return out;
  }

  /** 按行首 "From " 切分邮件；若无信封行则整封处理 */
  private static splitMessages(bytes: Uint8Array): MessageRange[] {
    const ranges: MessageRange[] = [];
    let atLineStart = true;
    let i = 0;
    while (i < bytes.length) {
      if (atLineStart && MboxParser.isFromLine(bytes, i)) {
        const lineEnd = MboxParser.lineEnd(bytes, i + 5);
        let msgStart = lineEnd;
        if (msgStart < bytes.length && bytes[msgStart] === 0x0D) msgStart++;
        if (msgStart < bytes.length && bytes[msgStart] === 0x0A) msgStart++;
        if (ranges.length > 0) {
          ranges[ranges.length - 1].end = MboxParser.trimTrailingNewlines(bytes, ranges[ranges.length - 1].start, i);
        }
        const range: MessageRange = {
          start: msgStart,
          end: bytes.length,
          envelopeFrom: MboxParser.envelopeFrom(bytes, i + 5, lineEnd)
        };
        ranges.push(range);
        // 从邮件首字节继续扫描，但不要把当前字节误判为新的行首
        atLineStart = false;
        i = msgStart;
        continue;
      }
      if (bytes[i] === 0x0A) {
        atLineStart = true;
      } else if (bytes[i] !== 0x0D) {
        atLineStart = false;
      }
      i++;
    }

    if (ranges.length === 0) {
      const whole: MessageRange = { start: 0, end: bytes.length, envelopeFrom: '' };
      ranges.push(whole);
    } else {
      const last = ranges[ranges.length - 1];
      last.end = MboxParser.trimTrailingNewlines(bytes, last.start, last.end);
    }
    return ranges;
  }

  /** 判断 offset 处是否是行首 "From "（5 字节） */
  private static isFromLine(bytes: Uint8Array, offset: number): boolean {
    if (offset < 0 || offset + 5 > bytes.length) return false;
    return bytes[offset] === 0x46 && bytes[offset + 1] === 0x72 &&
      bytes[offset + 2] === 0x6F && bytes[offset + 3] === 0x6D &&
      bytes[offset + 4] === 0x20;
  }

  private static lineEnd(bytes: Uint8Array, from: number): number {
    let i = from;
    while (i < bytes.length && bytes[i] !== 0x0D && bytes[i] !== 0x0A) i++;
    return i;
  }

  private static trimTrailingNewlines(bytes: Uint8Array, start: number, end: number): number {
    let e = end;
    while (e > start && (bytes[e - 1] === 0x0A || bytes[e - 1] === 0x0D)) e--;
    return e;
  }

  private static envelopeFrom(bytes: Uint8Array, from: number, to: number): string {
    let i = from;
    while (i < to && bytes[i] === 0x20) i++;
    const begin = i;
    while (i < to && bytes[i] !== 0x20 && bytes[i] !== 0x09) i++;
    let s = '';
    for (let k = begin; k < i; k++) s += String.fromCharCode(bytes[k] & 0x7F);
    return s;
  }

  /**
   * 还原 mboxrd 行转义：行首 ">+From " 去掉一个 '>'。
   * 与 omnimail 的 mboxrdUnquote 一致，保留其余 '>'（引用层级）。
   */
  private static unescapeFromLines(raw: Uint8Array): Uint8Array {
    const out = new Uint8Array(raw.length);
    let r = 0;
    let w = 0;
    let atLineStart = true;
    while (r < raw.length) {
      if (atLineStart && raw[r] === 0x3E) {
        let k = r;
        while (k < raw.length && raw[k] === 0x3E) k++;
        if (MboxParser.isFromLine(raw, k)) {
          r++; // 只丢掉一个 '>'，"From " 及其余引用符原样保留
          atLineStart = false;
        }
      }
      out[w] = raw[r];
      w++;
      if (raw[r] === 0x0A) {
        atLineStart = true;
      } else if (raw[r] !== 0x0D) {
        atLineStart = false;
      }
      r++;
    }
    return out.slice(0, w);
  }

  private static ensureDir(path: string): void {
    try {
      if (!fileIo.accessSync(path)) {
        fileIo.mkdirSync(path);
      }
    } catch (_e) {
      // 目录已存在或创建失败均不影响邮件正文展示
    }
  }
}
