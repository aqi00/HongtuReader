/**
 * zTXT PDB 解析（identity: zTXTGPlm）。
 * 对应 calibre/ebooks/pdb/ztxt/reader.py。
 *
 * 头记录：
 *   0..1   version（需 >= 0x0140，即 1.40）
 *   2..3   num_records
 *   4..7   uncompressed_size
 *   8..9   record_size
 *   18     flags: bit0 = zlib 随机访问压缩
 *
 * zTXT 的各文本记录是同一条 zlib 流的分段，需先拼接再一次性解压。
 */
import { TextResult } from './PrcTypes';
import { PrcDecoder } from './PrcDecoder';
import { PlainTextConverter } from './PlainTextConverter';

export class ZTxtReader {

  static async parse(records: Array<Uint8Array>): Promise<TextResult> {
    if (records.length < 2) {
      throw new Error('zTXT 文件缺少必要记录');
    }
    const header: Uint8Array = records[0];
    const version: number = PrcDecoder.u16(header, 0);
    const major: number = (version & 0xFF00) >> 8;
    const minor: number = version & 0x00FF;
    if (major < 1 || (major === 1 && minor < 40)) {
      throw new Error(`不支持的 zTXT 版本：${major}.${minor}`);
    }
    const flags: number = header.length > 18 ? header[18] : 0;
    if ((flags & 0x01) === 0) {
      throw new Error('仅支持 zTXT 的 zlib 随机访问压缩模式');
    }
    const count: number = PrcDecoder.u16(header, 2);
    const parts: Array<Uint8Array> = [];
    const end: number = Math.min(records.length, count + 1);
    for (let i: number = 1; i < end; i++) {
      parts.push(records[i]);
    }
    const raw: Uint8Array = await PrcDecoder.inflate(PrcDecoder.concat(parts));
    return PlainTextConverter.convert(PrcDecoder.decodeCp1252(raw));
  }
}
