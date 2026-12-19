/**
 * PDB 解析器公共类型定义。
 *
 * 参考 calibre 的 calibre.ebooks.pdb 包以及 Palm Database 公开格式规范：
 * 文件头 78 字节 + 每条记录 8 字节的记录列表。
 */

/** 一条 PDB 记录在文件中的位置。 */
export interface PdbRecordRef {
  offset: number;
  length: number;
}

/** PDB 容器头信息。 */
export interface PdbContainer {
  title: string;
  identity: string;
  typeCode: string;
  creatorCode: string;
  recordCount: number;
  records: Array<PdbRecordRef>;
}

/** 从 PML 元数据区提取的书目信息。 */
export interface BookMeta {
  title: string;
  author: string;
  publisher: string;
  copyright: string;
}

/** 目录条目。 */
export interface TocItem {
  id: string;
  text: string;
  level: number;
}

/** 从 PDB 中提取的图片。 */
export interface PdbImage {
  name: string;
  data: Uint8Array;
}

/** PML 转换结果。 */
export interface TextResult {
  html: string;
  meta: BookMeta;
  toc: Array<TocItem>;
}

/** eReader 记录解析结果。 */
export interface EreaderResult extends TextResult {
  images: Array<PdbImage>;
  formatName: string;
}

/** 顶层解析结果，供 UI 直接使用。 */
export interface PdbParseResult {
  success: boolean;
  html: string;
  error: string;
  formatName: string;
  title: string;
  author: string;
  identity: string;
  recordCount: number;
  toc: Array<TocItem>;
  images: Array<PdbImage>;
}

/** 空书目信息工厂方法。 */
export function emptyMeta(): BookMeta {
  const meta: BookMeta = {
    title: '',
    author: '',
    publisher: '',
    copyright: ''
  };
  return meta;
}

/** 空的顶层解析结果工厂方法。 */
export function emptyResult(): PdbParseResult {
  const result: PdbParseResult = {
    success: false,
    html: '',
    error: '',
    formatName: '',
    title: '',
    author: '',
    identity: '',
    recordCount: 0,
    toc: [],
    images: []
  };
  return result;
}
