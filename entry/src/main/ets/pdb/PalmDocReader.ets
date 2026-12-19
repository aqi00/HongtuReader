/**
 * PalmDOC PDB 解析（identity: TEXtREAd）。
 * 对应 calibre/ebooks/pdb/palmdoc/reader.py。
 *
 * 头记录：
 *   0..1   compression: 1=未压缩, 2/258=PalmDOC LZ77
 *   8..9   num_records（正文记录数）
 */
import { TextResult } from './PdbTypes';
import { PdbDecoder } from './PdbDecoder';
import { PlainTextConverter } from './PlainTextConverter';

export class PalmDocReader {

  static parse(records: Array<Uint8Array>): TextResult {
    if (records.length === 0) {
      throw new Error('PalmDOC 文件缺少头记录');
    }
    const header: Uint8Array = records[0];
    const compression: number = PdbDecoder.u16(header, 0);
    const count: number = PdbDecoder.u16(header, 8);
    const parts: Array<Uint8Array> = [];
    const end: number = Math.min(records.length, count + 1);
    for (let i: number = 1; i < end; i++) {
      if (compression === 1) {
        parts.push(records[i]);
      } else if (compression === 2 || compression === 258) {
        parts.push(PdbDecoder.palmDocDecompress(records[i]));
      } else {
        throw new Error(`不支持的 PalmDOC 压缩方式：${compression}`);
      }
    }
    const text: string = PdbDecoder.decodeCp1252(PdbDecoder.concat(parts));
    return PlainTextConverter.convert(text);
  }
}
