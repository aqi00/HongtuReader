/**
 * PDB（Palm Database）通用容器解析。PRC 文件即 PDB 容器。
 *
 * 文件布局（全部 big-endian），对应 calibre/ebooks/pdb/header.py：
 *   0..31   数据库名称
 *   32..59  属性、版本号、创建/修改/备份时间、modificationNumber、appInfoID、sortInfoID
 *   60..67  type + creator（合起来即 calibre 里的 identity）
 *   68..75  uniqueIDseed、nextRecordListID
 *   76..77  记录数
 *   78..    记录信息列表，每条 8 字节：offset(4) + attributes(1) + uniqueID(3)
 *   之后     各记录数据
 */
import { PrcContainer, PrcRecordRef } from './PrcTypes';
import { PrcDecoder } from './PrcDecoder';

export class PrcContainerParser {

  static parse(data: Uint8Array): PrcContainer {
    if (data.length < 78) {
      throw new Error('文件过小，不是合法的 PDB / PRC 文件');
    }

    const rawName: string = PrcDecoder.sliceText(data, 0, 32).replace(/\x00/g, '');
    const title: string = rawName.replace(/[^A-Za-z0-9 \-]/g, '_').trim();
    const typeCode: string = PrcDecoder.sliceText(data, 60, 64);
    const creatorCode: string = PrcDecoder.sliceText(data, 64, 68);
    const identity: string = typeCode + creatorCode;
    const count: number = PrcDecoder.u16(data, 76);
    const listEnd: number = 78 + count * 8;
    if (listEnd > data.length) {
      throw new Error('PDB 记录列表越界，文件可能已损坏');
    }

    const records: Array<PrcRecordRef> = [];
    let previous: number = listEnd;
    for (let i: number = 0; i < count; i++) {
      const offset: number = PrcDecoder.u32(data, 78 + i * 8);
      if (offset < listEnd || offset > data.length || offset < previous) {
        throw new Error(`PDB 第 ${i} 条记录偏移非法：${offset}`);
      }
      if (records.length > 0) {
        records[records.length - 1].length = offset - records[records.length - 1].offset;
      }
      const ref: PrcRecordRef = { offset: offset, length: 0 };
      records.push(ref);
      previous = offset;
    }
    if (records.length > 0) {
      records[records.length - 1].length = data.length - records[records.length - 1].offset;
    }

    const container: PrcContainer = {
      title: title,
      identity: identity,
      typeCode: typeCode,
      creatorCode: creatorCode,
      recordCount: count,
      records: records
    };
    return container;
  }

  /** 取出第 index 条记录的内容副本。 */
  static record(data: Uint8Array, container: PrcContainer, index: number): Uint8Array {
    if (index < 0 || index >= container.records.length) {
      return new Uint8Array(0);
    }
    const ref: PrcRecordRef = container.records[index];
    return data.slice(ref.offset, ref.offset + ref.length);
  }

  /** 取出全部记录。 */
  static allRecords(data: Uint8Array, container: PrcContainer): Array<Uint8Array> {
    const result: Array<Uint8Array> = [];
    for (let i: number = 0; i < container.records.length; i++) {
      result.push(PrcContainerParser.record(data, container, i));
    }
    return result;
  }
}
