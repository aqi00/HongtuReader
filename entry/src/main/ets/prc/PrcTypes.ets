/**
 * PRC / Palm Database 解析器公共类型定义。
 *
 * PRC 文件本质上是 Palm Database（PDB）容器，其数据区按类型/创建者标识
 * （identity，位于文件头 60..67 字节）区分具体格式。参考：
 *   - calibre: src/calibre/ebooks/pdb/{header.py,palmdoc/reader.py}
 *   - Palm Database / PalmDOC 公开格式规范
 */

/** 一条 PDB 记录在文件中的位置与长度。 */
export interface PrcRecordRef {
  offset: number;
  length: number;
}

/** PDB 容器头信息（78 字节头 + 记录列表）。 */
export interface PrcContainer {
  title: string;
  identity: string;
  typeCode: string;
  creatorCode: string;
  recordCount: number;
  records: Array<PrcRecordRef>;
}

/** 书目信息（来自 PML 元数据或 MOBI EXTH 头）。 */
export interface BookMeta {
  title: string;
  author: string;
  publisher: string;
  copyright: string;
  language: string;
}

/** 目录条目。 */
export interface TocItem {
  id: string;
  text: string;
  level: number;
}

/** 从 PDB 中提取的图片。 */
export interface PrcImage {
  name: string;
  data: Uint8Array;
}

/** 单一格式 reader 的文本结果。 */
export interface TextResult {
  html: string;
  meta: BookMeta;
  toc: Array<TocItem>;
}

/** eReader 解析结果（含图片）。 */
export interface EreaderResult extends TextResult {
  images: Array<PrcImage>;
  formatName: string;
}

/** MobiPocket 解析结果（含图片与版本信息）。 */
export interface MobiResult extends TextResult {
  images: Array<PrcImage>;
  formatName: string;
  mobiVersion: number;
  codec: string;
}

/** 顶层解析结果，供 UI 直接使用。 */
export interface PrcParseResult {
  success: boolean;
  html: string;
  error: string;
  formatName: string;
  title: string;
  author: string;
  identity: string;
  recordCount: number;
  toc: Array<TocItem>;
  images: Array<PrcImage>;
}

/** 空书目信息工厂方法。 */
export function emptyMeta(): BookMeta {
  const meta: BookMeta = {
    title: '',
    author: '',
    publisher: '',
    copyright: '',
    language: ''
  };
  return meta;
}

/** 空的顶层解析结果工厂方法。 */
export function emptyResult(): PrcParseResult {
  const result: PrcParseResult = {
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
