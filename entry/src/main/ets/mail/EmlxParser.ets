/*
 * EmlxParser.ets
 *
 * Pure ArkTS Apple .emlx parser.
 *
 * .emlx layout (Apple Mail):
 *   <decimal byte count of the RFC822 message>[spaces]<LF>
 *   <RFC822 message, exactly that many bytes>
 *   <optional trailing plist metadata — ignored>
 *
 * The extracted message is handed to MailParser.parseBytes(), so MIME,
 * encoded-words, inline images and attachments behave exactly like .eml.
 */

import { createEmptyParseResult, parseBytes, ParseResult, readAllBytes, readFirstBytes } from './MailParser';

export class EmlxParser {

  /** 轻量探测：首行是否为纯十进制字节数（参考 omnimail 的 detectFormat） */
  static isEmlxFile(path: string): boolean {
    try {
      const head = readFirstBytes(path, 64);
      let digits = 0;
      for (let i = 0; i < head.length; i++) {
        const b = head[i];
        if (b === 0x0A) return digits > 0;
        if (b >= 0x30 && b <= 0x39) {
          digits++;
        } else if (b !== 0x20 && b !== 0x09 && b !== 0x0D) {
          return false;
        }
      }
      return false;
    } catch (_e) {
      return false;
    }
  }

  /** 从文件解析 .emlx */
  static parse(path: string, outDir: string = ''): ParseResult {
    let bytes: Uint8Array;
    try {
      bytes = readAllBytes(path);
    } catch (e) {
      const result = createEmptyParseResult();
      result.error = '无法读取 EMLX 文件: ' + String(e);
      return result;
    }
    return EmlxParser.parseBytes(bytes, outDir);
  }

  /** 从内存字节解析 .emlx（便于复用已读取的内容） */
  static parseBytes(bytes: Uint8Array, outDir: string = ''): ParseResult {
    if (!bytes || bytes.length === 0) {
      const result = createEmptyParseResult();
      result.error = 'EMLX 文件为空';
      return result;
    }

    // 首行形如 "2945      \n"：只允许十进制数字、空白和可选的 CR
    let lineEnd = -1;
    for (let i = 0; i < bytes.length; i++) {
      const b = bytes[i];
      if (b === 0x0A) {
        lineEnd = i;
        break;
      }
      if (b === 0x0D || b === 0x20 || b === 0x09 || (b >= 0x30 && b <= 0x39)) {
        continue;
      }
      const bad = createEmptyParseResult();
      bad.error = 'EMLX 首行不是合法的字节数';
      return bad;
    }
    if (lineEnd <= 0) {
      const bad = createEmptyParseResult();
      bad.error = 'EMLX 缺少字节数首行';
      return bad;
    }

    let count = 0;
    let digits = 0;
    for (let i = 0; i < lineEnd; i++) {
      const b = bytes[i];
      if (b >= 0x30 && b <= 0x39) {
        count = count * 10 + (b - 0x30);
        digits++;
      }
    }
    if (digits === 0 || count <= 0) {
      const bad = createEmptyParseResult();
      bad.error = 'EMLX 首行缺少有效字节数';
      return bad;
    }

    const msgStart = lineEnd + 1;
    if (msgStart + count > bytes.length) {
      const bad = createEmptyParseResult();
      bad.error = 'EMLX 声明的邮件长度超出文件范围';
      return bad;
    }

    // 严格按声明长度截取，尾部 plist 元数据不会被送进 MIME 解析器
    return parseBytes(bytes.slice(msgStart, msgStart + count), outDir);
  }
}
