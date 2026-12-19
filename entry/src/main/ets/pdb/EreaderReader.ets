/**
 * eReader PDB 解析（identity: PNRdPPrs / PNPdPPrs），
 * 对应 calibre 的 ereader/reader132.py 与 ereader/reader202.py。
 *
 * 132 字节头（Dropbook 生成）：
 *   0..1    compression: 2=PalmDOC, 10=zlib, 260/272=DRM
 *   12..13  non_text_offset，正文页数 = non_text_offset - 1
 *   20..21  image_count
 *   28..29  footnote_count
 *   30..31  sidebar_count
 *   40..41  image_data_offset
 *   48..49  footnote_offset
 *   50..51  sidebar_offset
 *
 * 116/202 字节头（Makebook 生成）：
 *   0..1    version: 2 或 4
 *   8..9    non_text_offset
 *   文本记录先与 0xA5 异或，再用 PalmDOC 解压。
 */
import { EreaderResult, PdbImage, PdbRecordRef } from './PdbTypes';
import { PdbDecoder } from './PdbDecoder';
import { PmlConverter } from './PmlConverter';

/** eReader 记录头字段。 */
class EreaderHeader {
  compression: number = 0;
  version: number = 0;
  nonTextOffset: number = 0;
  numTextPages: number = 0;
  imageCount: number = 0;
  footnoteCount: number = 0;
  sidebarCount: number = 0;
  imageDataOffset: number = 0;
  footnoteOffset: number = 0;
  sidebarOffset: number = 0;
  useXor: boolean = false;
  variant132: boolean = true;
}

export class EreaderReader {

  static async parse(records: Array<Uint8Array>): Promise<EreaderResult> {
    if (records.length === 0) {
      throw new Error('eReader 文件缺少头记录');
    }
    const headerRecord: Uint8Array = records[0];
    const header: EreaderHeader = EreaderReader.parseHeader(headerRecord);

    let pml: string = '';
    for (let i: number = 1; i <= header.numTextPages; i++) {
      if (i >= records.length) {
        break;
      }
      let data: Uint8Array = records[i];
      if (header.useXor) {
        data = PdbDecoder.xorBytes(data, 0xA5);
      }
      let raw: Uint8Array;
      if (header.compression === 2) {
        raw = PdbDecoder.palmDocDecompress(data);
      } else if (header.compression === 10) {
        raw = await PdbDecoder.inflate(data);
      } else {
        throw new Error(`不支持的 eReader 压缩方式：${header.compression}`);
      }
      pml += PdbDecoder.decodeCp1252(raw);
    }

    const converted = PmlConverter.convert(pml);
    const images: Array<PdbImage> = EreaderReader.extractImages(records, header);

    let html: string = converted.html;
    if (header.footnoteCount > 0 && header.footnoteOffset > 0) {
      html += '<div class="notes"><h2>脚注</h2>';
      html += await EreaderReader.extractNotes(records, header, header.footnoteOffset,
        header.footnoteCount, 'fn');
      html += '</div>';
    }
    if (header.sidebarCount > 0 && header.sidebarOffset > 0) {
      html += '<div class="notes"><h2>侧栏</h2>';
      html += await EreaderReader.extractNotes(records, header, header.sidebarOffset,
        header.sidebarCount, 'sb');
      html += '</div>';
    }

    const result: EreaderResult = {
      html: html,
      meta: converted.meta,
      toc: converted.toc,
      images: images,
      formatName: header.variant132 ? 'eReader (132B)' : 'eReader (202B)'
    };
    return result;
  }

  private static parseHeader(raw: Uint8Array): EreaderHeader {
    const header: EreaderHeader = new EreaderHeader();
    if (raw.length === 132) {
      header.variant132 = true;
      header.compression = PdbDecoder.u16(raw, 0);
      header.nonTextOffset = PdbDecoder.u16(raw, 12);
      header.imageCount = PdbDecoder.u16(raw, 20);
      header.footnoteCount = PdbDecoder.u16(raw, 28);
      header.sidebarCount = PdbDecoder.u16(raw, 30);
      header.imageDataOffset = PdbDecoder.u16(raw, 40);
      header.footnoteOffset = PdbDecoder.u16(raw, 48);
      header.sidebarOffset = PdbDecoder.u16(raw, 50);
      if (header.compression === 260 || header.compression === 272) {
        throw new Error('eReader DRM 加密文件不受支持');
      }
      if (header.compression !== 2 && header.compression !== 10) {
        throw new Error(`未知的 eReader 压缩方式：${header.compression}`);
      }
    } else if (raw.length === 116 || raw.length === 202) {
      header.variant132 = false;
      header.version = PdbDecoder.u16(raw, 0);
      header.nonTextOffset = PdbDecoder.u16(raw, 8);
      header.compression = 2;
      header.useXor = true;
      if (header.version !== 2 && header.version !== 4) {
        throw new Error(`未知的 eReader 版本：${header.version}`);
      }
    } else {
      throw new Error(`eReader 头记录大小不支持：${raw.length} 字节`);
    }
    header.numTextPages = header.nonTextOffset - 1;
    if (header.numTextPages < 0) {
      header.numTextPages = 0;
    }
    return header;
  }

  /** 提取图片；返回文件名与原始字节，写入沙箱后由 Web 组件加载。 */
  private static extractImages(records: Array<Uint8Array>, header: EreaderHeader): Array<PdbImage> {
    const images: Array<PdbImage> = [];
    if (header.variant132) {
      if (header.imageDataOffset <= 0) {
        return images;
      }
      const end: number = Math.min(records.length, header.imageDataOffset + header.imageCount);
      for (let i: number = header.imageDataOffset; i < end; i++) {
        const img: PdbImage | null = EreaderReader.readImageRecord(records[i], true);
        if (img !== null) {
          images.push(img);
        }
      }
    } else {
      for (let i: number = header.nonTextOffset; i < records.length; i++) {
        const img: PdbImage | null = EreaderReader.readImageRecord(records[i], false);
        if (img !== null) {
          images.push(img);
        }
      }
    }
    return images;
  }

  private static readImageRecord(data: Uint8Array, strict132: boolean): PdbImage | null {
    if (data.length < 62) {
      return null;
    }
    if (!strict132 && !(data[0] === 0x50 && data[1] === 0x4E && data[2] === 0x47)) {
      return null;
    }
    let name: string = PdbDecoder.sliceText(data, 4, 36).replace(/\x00/g, '').trim();
    name = name.replace(/[^A-Za-z0-9._-]/g, '_');
    if (name.length === 0) {
      name = 'image_' + data.length + '.png';
    }
    const image: PdbImage = { name: name, data: data.slice(62) };
    return image;
  }

  /** 解析脚注/侧栏记录。 */
  private static async extractNotes(records: Array<Uint8Array>, header: EreaderHeader,
    offset: number, count: number, prefix: string): Promise<string> {
    let html: string = '';
    const ids: Array<string> = offset < records.length
      ? EreaderReader.parseIds(records[offset])
      : [];
    const end: number = Math.min(records.length, offset + count);
    for (let i: number = offset + 1; i < end; i++) {
      let data: Uint8Array = records[i];
      if (header.useXor) {
        data = PdbDecoder.xorBytes(data, 0xA5);
      }
      let raw: Uint8Array;
      if (header.compression === 2) {
        raw = PdbDecoder.palmDocDecompress(data);
      } else {
        raw = await PdbDecoder.inflate(data);
      }
      const idx: number = i - offset - 1;
      const id: string = idx < ids.length ? ids[idx] : '';
      const body: string = PmlConverter.convert(PdbDecoder.decodeCp1252(raw)).html;
      html += `<div id="${prefix}-${PmlConverter.escapeAttr(id)}" class="note">`
        + body
        + `<small><a href="#r${prefix}-${PmlConverter.escapeAttr(id)}">返回</a></small></div>`;
    }
    return html;
  }

  /** 记录中以 NUL 结尾的标识符，对应 calibre 的 \w+(?=\x00)。 */
  private static parseIds(data: Uint8Array): Array<string> {
    const text: string = PdbDecoder.decodeCp1252(data);
    const parts: Array<string> = text.split('\x00');
    const ids: Array<string> = [];
    for (let i: number = 0; i < parts.length; i++) {
      const match: RegExpExecArray | null = /([A-Za-z0-9_]+)\s*$/.exec(parts[i]);
      if (match !== null) {
        ids.push(match[1]);
      }
    }
    return ids;
  }
}
