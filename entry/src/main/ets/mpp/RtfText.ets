import { util } from '@kit.ArkTS';
import { RtfDecoder } from './FieldDefs';

/**
 * MPP 备注（RTF）转纯文本。
 *
 * MS Project 的备注是精简 RTF：字体/颜色表、\par 换行、\'XX 十六进制字节
 * （按字体 charset 编码，中文常见为 GBK）、\uN Unicode 转义。
 */
export class RtfText implements RtfDecoder {
  private decoders: Map<string, util.TextDecoder> = new Map<string, util.TextDecoder>();

  toPlainText(raw: string): string {
    if (raw === '' || raw.indexOf('{\\rtf') !== 0) {
      return raw;
    }
    const length = raw.length;
    let out = '';
    const skipStack: boolean[] = [false];
    const fontCharsets: Map<number, string> = new Map<number, string>();
    let currentFont = -1;
    let encoding = 'windows-1252';
    let pending: number[] = [];
    let ucSkip = 1;
    let skipChars = 0;
    let i = 0;

    while (i < length) {
      const ch = raw.charAt(i);
      if (ch === '{') {
        out += this.flush(pending, encoding, skipStack[skipStack.length - 1]);
        pending = [];
        skipStack.push(skipStack[skipStack.length - 1]);
        i += 1;
      } else if (ch === '}') {
        out += this.flush(pending, encoding, skipStack[skipStack.length - 1]);
        pending = [];
        if (skipStack.length > 1) {
          skipStack.pop();
        }
        i += 1;
      } else if (ch === '\\') {
        if (i + 1 >= length) {
          break;
        }
        const next = raw.charAt(i + 1);
        if (next === '{' || next === '}' || next === '\\') {
          out += this.flush(pending, encoding, skipStack[skipStack.length - 1]);
          pending = [];
          if (!skipStack[skipStack.length - 1]) {
            out += next;
          }
          i += 2;
        } else if (next === '\'') {
          if (i + 3 < length) {
            const byte = parseInt(raw.substring(i + 2, i + 4), 16);
            if (!isNaN(byte)) {
              pending.push(byte);
            }
            i += 4;
          } else {
            i += 2;
          }
        } else if (next === '*') {
          out += this.flush(pending, encoding, skipStack[skipStack.length - 1]);
          pending = [];
          skipStack[skipStack.length - 1] = true;
          i += 2;
        } else if (isAsciiLetter(next)) {
          out += this.flush(pending, encoding, skipStack[skipStack.length - 1]);
          pending = [];
          let k = i + 1;
          while (k < length && isAsciiLetter(raw.charAt(k))) {
            k += 1;
          }
          const word = raw.substring(i + 1, k);
          let hasParam = false;
          let param = 0;
          if (k < length && (raw.charAt(k) === '-' || isDigit(raw.charAt(k)))) {
            const start = k;
            if (raw.charAt(k) === '-') {
              k += 1;
            }
            while (k < length && isDigit(raw.charAt(k))) {
              k += 1;
            }
            param = parseInt(raw.substring(start, k), 10);
            hasParam = !isNaN(param);
          }
          if (k < length && raw.charAt(k) === ' ') {
            k += 1;
          }
          const skipped = skipStack[skipStack.length - 1];
          if (word === 'ansicpg' && hasParam) {
            encoding = RtfText.codePageName(param);
          } else if (word === 'fcharset' && hasParam && currentFont >= 0) {
            fontCharsets.set(currentFont, RtfText.charsetName(param));
          } else if (word === 'f' && hasParam) {
            currentFont = param;
            const charset = fontCharsets.get(currentFont);
            if (charset !== undefined) {
              encoding = charset;
            }
          } else if (word === 'uc' && hasParam) {
            ucSkip = param;
          } else if (word === 'u' && hasParam) {
            if (!skipped) {
              out += String.fromCharCode(param < 0 ? param + 65536 : param);
            }
            skipChars = ucSkip;
          } else if (word === 'par' || word === 'line') {
            if (!skipped) {
              out += '\n';
            }
          } else if (word === 'tab') {
            if (!skipped) {
              out += '\t';
            }
          } else if (RtfText.isSkipGroup(word)) {
            skipStack[skipStack.length - 1] = true;
          }
          i = k;
        } else {
          out += this.flush(pending, encoding, skipStack[skipStack.length - 1]);
          pending = [];
          i += 2;
        }
      } else {
        if (skipChars > 0) {
          skipChars -= 1;
        } else if (ch !== '\r' && ch !== '\n') {
          // 先把此前累积的 \'XX 字节解码输出，保证文本顺序
          out += this.flush(pending, encoding, skipStack[skipStack.length - 1]);
          pending = [];
          if (!skipStack[skipStack.length - 1]) {
            out += ch;
          }
        }
        i += 1;
      }
    }
    out += this.flush(pending, encoding, skipStack[skipStack.length - 1]);
    // 正式 RTF 末尾总是多一个 \par
    if (out.length > 0 && out.charAt(out.length - 1) === '\n') {
      out = out.substring(0, out.length - 1);
    }
    return out;
  }

  private flush(bytes: number[], encoding: string, skipped: boolean): string {
    if (bytes.length === 0 || skipped) {
      return '';
    }
    return this.decodeBytes(bytes, encoding);
  }

  private decodeBytes(bytes: number[], encoding: string): string {
    const data = new Uint8Array(bytes.length);
    for (let i = 0; i < bytes.length; i++) {
      data[i] = bytes[i] & 0xFF;
    }
    try {
      return this.getDecoder(encoding).decodeToString(data);
    } catch (e) {
      try {
        return this.getDecoder('utf-8').decodeToString(data);
      } catch (e2) {
        let out = '';
        for (let i = 0; i < data.length; i++) {
          out += String.fromCharCode(data[i]);
        }
        return out;
      }
    }
  }

  private getDecoder(label: string): util.TextDecoder {
    const cached = this.decoders.get(label);
    if (cached !== undefined) {
      return cached;
    }
    let decoder: util.TextDecoder;
    try {
      decoder = util.TextDecoder.create(label);
    } catch (e) {
      decoder = util.TextDecoder.create('utf-8');
    }
    this.decoders.set(label, decoder);
    return decoder;
  }

  private static isSkipGroup(word: string): boolean {
    return word === 'fonttbl' || word === 'colortbl' || word === 'stylesheet' ||
      word === 'info' || word === 'pict' || word === 'object' ||
      word === 'header' || word === 'footer' || word === 'generator';
  }

  private static codePageName(code: number): string {
    if (code === 936 || code === 54936 || code === 20936) {
      return 'gbk';
    }
    if (code === 950) {
      return 'big5';
    }
    if (code === 65001) {
      return 'utf-8';
    }
    if (code === 1200) {
      return 'utf-16le';
    }
    if (code === 1251) {
      return 'windows-1251';
    }
    if (code === 1252 || code === 0) {
      return 'windows-1252';
    }
    return 'windows-1252';
  }

  private static charsetName(charset: number): string {
    if (charset === 134 || charset === 136) {
      return charset === 136 ? 'big5' : 'gbk';
    }
    if (charset === 161) {
      return 'windows-1253';
    }
    if (charset === 162) {
      return 'windows-1254';
    }
    if (charset === 204) {
      return 'windows-1251';
    }
    if (charset === 238) {
      return 'windows-1250';
    }
    if (charset === 128) {
      return 'shift_jis';
    }
    return 'windows-1252';
  }
}

function isAsciiLetter(ch: string): boolean {
  const c = ch.charCodeAt(0);
  return (c >= 65 && c <= 90) || (c >= 97 && c <= 122);
}

function isDigit(ch: string): boolean {
  const c = ch.charCodeAt(0);
  return c >= 48 && c <= 57;
}
