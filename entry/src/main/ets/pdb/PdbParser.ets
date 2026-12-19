/**
 * PDB 文件解析统一入口。
 *
 * 根据 PDB 头的 type+creator（identity）分发到对应 reader，
 * 与 calibre/ebooks/pdb/__init__.py 的 FORMAT_READERS 表一致。
 */
import { PdbParseResult, TextResult, PdbImage, TocItem, emptyResult } from './PdbTypes';
import { PdbContainerParser } from './PdbContainer';
import { PdbDecoder } from './PdbDecoder';
import { EreaderReader } from './EreaderReader';
import { PalmDocReader } from './PalmDocReader';
import { ZTxtReader } from './ZTxtReader';
import { PmlConverter } from './PmlConverter';
import { PdbFileUtil } from './PdbFileUtil';

/** calibre FORMAT_READERS 中可识别的格式名称。 */
const FORMAT_NAMES: Map<string, string> = new Map<string, string>([
  ['PNRdPPrs', 'eReader'],
  ['PNPdPPrs', 'eReader'],
  ['TEXtREAd', 'PalmDOC'],
  ['zTXTGPlm', 'zTXT'],
  ['.pdfADBE', 'Adobe Reader (PDF)'],
  ['DataPlkr', 'Plucker'],
  ['BOOKMTIT', 'Haodoo'],
  ['BOOKMTIU', 'Haodoo'],
  ['BOOKMOBI', 'MobiPocket'],
  ['ToGoToGo', 'iSilo'],
  ['SDocSilX', 'iSilo 3']
]);

export class PdbParser {

  /** 从路径或 URI 读取并解析 PDB 文件。 */
  static async parseFile(pathOrUri: string): Promise<PdbParseResult> {
    try {
      const data: Uint8Array = PdbFileUtil.readBytes(pathOrUri);
      return await PdbParser.parseBytes(data, PdbFileUtil.fileName(pathOrUri));
    } catch (e) {
      const result: PdbParseResult = emptyResult();
      result.error = '读取文件失败：' + String(e);
      return result;
    }
  }

  /** 解析若干 PDB 字节。 */
  static async parseBytes(data: Uint8Array, fileName: string): Promise<PdbParseResult> {
    const result: PdbParseResult = emptyResult();
    try {
      const container = PdbContainerParser.parse(data);
      const records: Array<Uint8Array> = PdbContainerParser.allRecords(data, container);
      result.identity = container.identity;
      result.recordCount = container.recordCount;
      result.title = container.title;

      let text: TextResult;
      let images: Array<PdbImage> = [];
      let formatName: string = '';

      if (container.identity === 'PNRdPPrs' || container.identity === 'PNPdPPrs') {
        const ereader = await EreaderReader.parse(records);
        text = ereader;
        images = ereader.images;
        formatName = ereader.formatName;
      } else if (container.identity === 'TEXtREAd') {
        text = PalmDocReader.parse(records);
        formatName = 'PalmDOC';
      } else if (container.identity === 'zTXTGPlm') {
        text = await ZTxtReader.parse(records);
        formatName = 'zTXT';
      } else {
        const known: string | undefined = FORMAT_NAMES.get(container.identity);
        if (known !== undefined) {
          throw new Error(`暂不支持 ${known} 格式（标识 ${container.identity}）`);
        }
        throw new Error(`未知的 PDB 格式：${container.identity}`);
      }

      if (text.meta.title.length > 0) {
        result.title = text.meta.title;
      }
      result.author = text.meta.author;
      result.formatName = formatName;
      result.toc = text.toc;
      result.images = images;
      result.success = true;
      result.html = PdbParser.wrapHtml(result, text, fileName);
    } catch (e) {
      result.success = false;
      result.error = String(e);
    }
    return result;
  }

  /** 生成完整 HTML（含样式、书名信息、目录）。 */
  static wrapHtml(result: PdbParseResult, text: TextResult, fileName: string): string {
    let head: string = '<div class="book-header">';
    head += `<div class="book-title">${PmlConverter.escapeText(result.title || fileName)}</div>`;
    if (result.author.length > 0) {
      head += `<div class="book-author">作者：${PmlConverter.escapeText(result.author)}</div>`;
    }
    head += `<div class="book-meta">格式：${PmlConverter.escapeText(result.formatName)} · `
      + `标识：${PmlConverter.escapeText(result.identity)} · 记录数：${result.recordCount}</div>`;
    head += '</div>';

    let body: string = head + PmlConverter.buildTocHtml(text.toc) + '<article>' + text.html + '</article>';
    if (result.images.length > 0) {
      body += `<div class="book-meta">共 ${result.images.length} 张图片</div>`;
    }

    return '<!DOCTYPE html><html><head><meta charset="utf-8">'
      + '<meta name="viewport" content="width=device-width,initial-scale=1">'
      + '<style>'
      + 'body{font-family:-apple-system,"Noto Sans CJK SC",sans-serif;line-height:1.75;'
      + 'color:#222;background:#fff;margin:0;padding:16px;font-size:17px;overflow-wrap:break-word}'
      + '.book-header{border-bottom:1px solid #e5e5e5;padding-bottom:12px;margin-bottom:16px}'
      + '.book-title{font-size:24px;font-weight:bold;color:#1a1a1a}'
      + '.book-author{color:#555;margin-top:6px}'
      + '.book-meta{color:#999;font-size:12px;margin-top:6px}'
      + '.toc{background:#f7f7f7;border:1px solid #e5e5e5;border-radius:6px;'
      + 'padding:10px 14px;margin-bottom:18px}'
      + '.toc summary{cursor:pointer;font-weight:bold;color:#333}'
      + '.toc ol{margin:8px 0 0 0;padding-left:22px}'
      + '.toc li{margin:4px 0}'
      + '.toc a{color:#2468a2;text-decoration:none}'
      + 'p{margin:0 0 0.9em 0}'
      + 'a{color:#2468a2}'
      + 'img.book-image{max-width:100%;height:auto;display:block;margin:12px auto}'
      + '.notes{border-top:1px solid #e5e5e5;margin-top:24px;padding-top:12px;color:#555}'
      + '.note{margin:10px 0;font-size:15px}'
      + 'hr{border:0;border-top:1px solid #ddd}'
      + '</style></head><body>' + body + '</body></html>';
  }
}
