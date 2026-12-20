/**
 * PRC / Palm Database 文件解析统一入口。
 *
 * 根据 PDB 头的 type+creator（identity）分发到对应 reader，与
 * calibre/ebooks/pdb/__init__.py 的 FORMAT_READERS 表保持一致，并额外
 * 支持 MobiPocket（BOOKMOBI/TEXTREAD，calibre 中由 mobi 插件处理）。
 *
 * 支持的 identity：
 *   TEXtREAd -> PalmDOC（样例 mount.prc）
 *   BOOKMOBI / TEXTREAD -> MobiPocket
 *   PNRdPPrs / PNPdPPrs -> eReader
 *   zTXTGPlm -> zTXT
 */
import { PrcParseResult, TextResult, PrcImage, emptyResult } from './PrcTypes';
import { PrcContainerParser } from './PrcContainer';
import { PrcFileUtil } from './PrcFileUtil';
import { PalmDocReader } from './PalmDocReader';
import { MobiReader } from './MobiReader';
import { EreaderReader } from './EreaderReader';
import { ZTxtReader } from './ZTxtReader';
import { PrcHtml } from './PrcHtml';

/** calibre 可识别但本移植暂未实现的格式名称。 */
const FORMAT_NAMES: Map<string, string> = new Map<string, string>([
  ['.pdfADBE', 'Adobe Reader (PDF)'],
  ['DataPlkr', 'Plucker'],
  ['BOOKMTIT', 'Haodoo'],
  ['BOOKMTIU', 'Haodoo'],
  ['ToGoToGo', 'iSilo'],
  ['SDocSilX', 'iSilo 3']
]);

export class PrcParser {

  /** 从路径或 URI 读取并解析 PRC 文件。 */
  static async parseFile(pathOrUri: string): Promise<PrcParseResult> {
    try {
      const data: Uint8Array = PrcFileUtil.readBytes(pathOrUri);
      return await PrcParser.parseBytes(data, PrcFileUtil.fileName(pathOrUri));
    } catch (e) {
      const result: PrcParseResult = emptyResult();
      result.error = '读取文件失败：' + String(e);
      return result;
    }
  }

  /** 解析若干 PDB 字节。 */
  static async parseBytes(data: Uint8Array, fileName: string): Promise<PrcParseResult> {
    const result: PrcParseResult = emptyResult();
    try {
      const container = PrcContainerParser.parse(data);
      const records: Array<Uint8Array> = PrcContainerParser.allRecords(data, container);
      result.identity = container.identity;
      result.recordCount = container.recordCount;
      result.title = container.title.length > 0 ? container.title : fileName;

      let text: TextResult;
      let images: Array<PrcImage> = [];
      let formatName: string = '';

      if (container.identity === 'TEXtREAd') {
        // PalmDOC：calibre/ebooks/pdb/palmdoc/reader.py
        text = PalmDocReader.parse(records);
        formatName = 'PalmDOC';
      } else if (MobiReader.IDENTITIES.indexOf(container.identity) >= 0) {
        const mobi = await MobiReader.parse(records);
        text = mobi;
        images = mobi.images;
        formatName = mobi.formatName + (mobi.mobiVersion >= 8 ? ' (KF8)' : '');
      } else if (container.identity === 'PNRdPPrs' || container.identity === 'PNPdPPrs') {
        const ereader = await EreaderReader.parse(records);
        text = ereader;
        images = ereader.images;
        formatName = ereader.formatName;
      } else if (container.identity === 'zTXTGPlm') {
        text = await ZTxtReader.parse(records);
        formatName = 'zTXT';
      } else {
        const known: string | undefined = FORMAT_NAMES.get(container.identity);
        if (known !== undefined) {
          throw new Error(`暂不支持 ${known} 格式（标识 ${container.identity}）`);
        }
        throw new Error(`未知或不支持的 PRC/PDB 格式：${container.identity}`);
      }

      if (text.meta.title.length > 0) {
        result.title = text.meta.title;
      }
      result.author = text.meta.author;
      result.formatName = formatName;
      result.toc = text.toc;
      result.images = images;
      result.success = true;
      result.html = PrcParser.wrapHtml(result, text);
    } catch (e) {
      result.success = false;
      result.error = String(e);
    }
    return result;
  }

  /** 生成完整 HTML（含样式、书名信息、目录）。 */
  static wrapHtml(result: PrcParseResult, text: TextResult): string {
    let head: string = '<div class="book-header">';
    head += `<div class="book-title">${PrcHtml.escapeText(result.title || '')}</div>`;
    if (result.author.length > 0) {
      head += `<div class="book-author">作者：${PrcHtml.escapeText(result.author)}</div>`;
    }
    head += `<div class="book-meta">格式：${PrcHtml.escapeText(result.formatName)} · `
      + `标识：${PrcHtml.escapeText(result.identity)} · 记录数：${result.recordCount}</div>`;
    head += '</div>';

    const body: string = head + PrcHtml.buildTocHtml(text.toc)
      + '<article>' + text.html + '</article>';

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
