/**
 * TCR 解析器公共类型定义。
 *
 * TCR（8-Bit Text Compression）格式参考 calibre/ebooks/compression/tcr.py：
 *   header(9) + code_dict(256 entries) + coded_text
 * 解压后的字节流为纯文本，再由 TXT 转换流程生成 HTML。
 */

/** 目录条目。 */
export interface TocItem {
  id: string;
  text: string;
  level: number;
}

/** 文本转 HTML 的结果。 */
export interface TcrTextResult {
  html: string;
  toc: Array<TocItem>;
  title: string;
}

/** 顶层解析结果，供 UI 直接使用。 */
export interface TcrParseResult {
  success: boolean;
  html: string;
  error: string;
  title: string;
  encoding: string;
  originalSize: number;
  textSize: number;
}

/** 空的顶层解析结果工厂方法。 */
export function emptyResult(): TcrParseResult {
  const result: TcrParseResult = {
    success: false,
    html: '',
    error: '',
    title: '',
    encoding: '',
    originalSize: 0,
    textSize: 0
  };
  return result;
}
