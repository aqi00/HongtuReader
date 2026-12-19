import { fileIo } from '@kit.CoreFileKit';
import { util } from '@kit.ArkTS';
import { ZipUtils } from './ZipUtils';
import { FileUtil } from './FileUtil';
import { XmlParser, XNode } from './XmlParser';
import { KoZhTranslator } from './KoZhTranslator';

/** HWPX 解析结果。 */
export interface HwpxParseResult {
  success: boolean;
  html: string;
  error: string;
  /** 文档语言（content.hpf 的 opf:language，如 ko / zh-CN）。 */
  language: string;
  /** 文档标题（content.hpf 的 opf:title）。 */
  title: string;
  /** 成功拷贝到图片目录的图片数量。 */
  imageCount: number;
}

/** 从 header.xml 的 <charPr> 提取出的字符样式。 */
class CharStyle {
  bold: boolean = false;
  italic: boolean = false;
  underline: boolean = false;
  color: string = '';
  sizePt: number = 0;
  font: string = '';

  toCss(): string {
    const parts: string[] = [];
    if (this.bold) parts.push('font-weight:bold');
    if (this.italic) parts.push('font-style:italic');
    if (this.underline) parts.push('text-decoration:underline');
    const c: string = this.color.toLowerCase();
    if (c.length > 0 && c !== '#000000' && c !== 'none' && c !== 'auto') {
      parts.push('color:' + this.color);
    }
    if (this.sizePt > 0) parts.push('font-size:' + this.sizePt + 'pt');
    if (this.font.length > 0) parts.push("font-family:'" + this.font + "'");
    return parts.join(';');
  }
}

/** 从 header.xml 的 <paraPr> 提取出的段落样式。 */
class ParaStyle {
  align: string = ''; // left / center / right / justify
}

/**
 * ArkTS 版 HWPX 解析器 —— HWPX → HTML（带样式与图片）。
 *
 * 解析流程完全参照 sumatrapdf 内置 MuPDF 引擎 (mupdf/source/html/office.c) 对 HWPX 的处理路径：
 *   1) 读 META-INF/container.xml，找 media-type="application/hwpml-package+xml" 的 rootfile；
 *   2) 读该 rootfile（Contents/content.hpf），从 spine/itemref 拿到正文 section XML 列表；
 *   3) 逐个解析 section XML，深度遍历 DOM：<t> 输出文本、<p> 输出段落、
 *      <lineBreak>/<br> 输出换行、<tbl>/<tr>/<tc> 输出表格、<pic> 输出图片；
 *   4) 图片通过 <hc:img binaryItemIDRef="..."> 关联 content.hpf manifest 中的 href
 *      （BinData/imageN.xxx），拷贝图片到可写目录后用 file:// 引用。
 *
 * 在 MuPDF 基础上额外做了增强：解析 header.xml 的 charPr/paraPr 样式表，
 * 把加粗/斜体/下划线/颜色/字号/字体/对齐映射到 HTML/CSS，还原文档的排版观感。
 *
 * ArkTS 没有流式 XML Pull API，故使用自研 XmlParser 构建 DOM 后遍历（见 XmlParser.ets）。
 */
export class HwpxParser {

  /**
   * 将 hwpx 文件转换为 HTML（带图片）。
   * @param translateZh 是否把韩文正文翻译成中文（"中文"复选框勾选时为 true）
   */
  static async convertToHtml(hwpxPath: string, imagesDir: string,
    translateZh: boolean = false): Promise<HwpxParseResult> {
    // 用时间戳做唯一目录名，避免 rmdirSync 删非空目录失败
    const tempDir: string = imagesDir + '_unzipped_' + Date.now();
    try {
      ZipUtils.mkdirs(tempDir);
      const entries: string[] = await ZipUtils.unzipToDir(hwpxPath, tempDir);
      if (entries.length === 0) {
        return HwpxParser.fail('解压失败或空 zip');
      }

      // ---- 1) 校验 HWPX：container.xml 中必须声明 hwpml-package ----
      const containerPath: string = tempDir + '/META-INF/container.xml';
      if (!FileUtil.exists(containerPath)) {
        return HwpxParser.fail('缺少 META-INF/container.xml，不是有效的 HWPX 文件');
      }
      const containerText: string = HwpxParser.readText(containerPath);
      if (containerText.indexOf('application/hwpml-package+xml') < 0) {
        return HwpxParser.fail('container.xml 未声明 application/hwpml-package+xml，不是有效的 HWPX 文件');
      }

      const containerRoot: XNode = XmlParser.parse(containerText);
      const rootfiles: XNode[] = XmlParser.findAll(containerRoot, 'rootfile', []);
      let hpfPath: string = 'Contents/content.hpf';
      for (const rf of rootfiles) {
        const mediaType: string = rf.attrs.get('media-type') ?? '';
        const fullPath: string = rf.attrs.get('full-path') ?? '';
        if (mediaType === 'application/hwpml-package+xml' && fullPath.length > 0) {
          hpfPath = fullPath;
          break;
        }
      }

      // ---- 2) 解析 content.hpf：元数据 + manifest + spine ----
      const hpfFullPath: string = tempDir + '/' + hpfPath;
      if (!FileUtil.exists(hpfFullPath)) {
        return HwpxParser.fail('缺少 package 描述文件: ' + hpfPath);
      }
      const hpfRoot: XNode = XmlParser.parse(HwpxParser.readText(hpfFullPath));

      const languages: XNode[] = XmlParser.findAll(hpfRoot, 'language', []);
      const titles: XNode[] = XmlParser.findAll(hpfRoot, 'title', []);
      const language: string = languages.length > 0 ? languages[0].text.trim() : '';
      const title: string = titles.length > 0 ? titles[0].text.trim() : '';

      // manifest: id -> href
      const manifest: Map<string, string> = new Map<string, string>();
      const items: XNode[] = XmlParser.findAll(hpfRoot, 'item', []);
      for (const item of items) {
        const id: string = item.attrs.get('id') ?? '';
        const href: string = item.attrs.get('href') ?? '';
        if (id.length > 0 && href.length > 0) {
          manifest.set(id, href);
        }
      }

      // spine: 按 itemref 顺序取 section XML
      const sectionFiles: string[] = [];
      const itemrefs: XNode[] = XmlParser.findAll(hpfRoot, 'itemref', []);
      for (const ir of itemrefs) {
        const idref: string = ir.attrs.get('idref') ?? '';
        const href: string = manifest.get(idref) ?? '';
        if (HwpxParser.isSectionXml(href)) {
          sectionFiles.push(href);
        }
      }
      // 兜底：spine 没写全时，从 manifest 里按 sectionN.xml 规则收集
      if (sectionFiles.length === 0) {
        for (const item of items) {
          const href: string = item.attrs.get('href') ?? '';
          if (HwpxParser.isSectionXml(href)) {
            sectionFiles.push(href);
          }
        }
      }
      if (sectionFiles.length === 0) {
        return HwpxParser.fail('content.hpf 中未找到正文 section XML');
      }

      // ---- 3) 解析 header.xml 的样式表（charPr / paraPr / fontface）----
      const charStyles: Map<string, CharStyle> = new Map<string, CharStyle>();
      const paraStyles: Map<string, ParaStyle> = new Map<string, ParaStyle>();
      const headerHref: string = manifest.get('header') ?? 'Contents/header.xml';
      const headerPath: string = tempDir + '/' + headerHref;
      if (FileUtil.exists(headerPath)) {
        const headRoot: XNode = XmlParser.parse(HwpxParser.readText(headerPath));

        // 字体表：id -> face，HANGUL 优先
        const fontMap: Map<string, string> = new Map<string, string>();
        const fontfaces: XNode[] = XmlParser.findAll(headRoot, 'fontface', []);
        for (const ff of fontfaces) {
          if ((ff.attrs.get('lang') ?? '') !== 'HANGUL') continue;
          const fonts: XNode[] = XmlParser.findAll(ff, 'font', []);
          for (const f of fonts) {
            fontMap.set(f.attrs.get('id') ?? '', f.attrs.get('face') ?? '');
          }
        }
        for (const ff of fontfaces) {
          const fonts: XNode[] = XmlParser.findAll(ff, 'font', []);
          for (const f of fonts) {
            const id: string = f.attrs.get('id') ?? '';
            if (!fontMap.has(id)) {
              fontMap.set(id, f.attrs.get('face') ?? '');
            }
          }
        }

        // charPr
        const charPrList: XNode[] = XmlParser.findAll(headRoot, 'charPr', []);
        for (const cp of charPrList) {
          const id: string = cp.attrs.get('id') ?? '';
          const cs: CharStyle = new CharStyle();
          const height: number = parseInt(cp.attrs.get('height') ?? '0', 10);
          // HWP 中 1pt = 100 HWPUNIT
          cs.sizePt = height > 0 ? height / 100 : 0;
          cs.color = cp.attrs.get('textColor') ?? '';
          for (const ch of cp.children) {
            if (ch.name === 'bold') {
              cs.bold = true;
            } else if (ch.name === 'italic') {
              cs.italic = true;
            } else if (ch.name === 'underline') {
              cs.underline = (ch.attrs.get('type') ?? 'NONE') !== 'NONE';
            } else if (ch.name === 'fontRef') {
              const fontId: string = ch.attrs.get('hangul') ?? ch.attrs.get('latin') ?? '';
              cs.font = fontMap.get(fontId) ?? '';
            }
          }
          charStyles.set(id, cs);
        }

        // paraPr
        const paraPrList: XNode[] = XmlParser.findAll(headRoot, 'paraPr', []);
        for (const pp of paraPrList) {
          const id: string = pp.attrs.get('id') ?? '';
          const ps: ParaStyle = new ParaStyle();
          const aligns: XNode[] = XmlParser.findAll(pp, 'align', []);
          if (aligns.length > 0) {
            const h: string = (aligns[0].attrs.get('horizontal') ?? '').toUpperCase();
            if (h === 'CENTER') {
              ps.align = 'center';
            } else if (h === 'RIGHT') {
              ps.align = 'right';
            } else if (h === 'JUSTIFY') {
              ps.align = 'justify';
            } else {
              ps.align = 'left';
            }
          }
          paraStyles.set(id, ps);
        }
      }

      // ---- 4) 渲染每个 section ----
      let html: string = '';
      let imageCount: number = 0;
      for (const section of sectionFiles) {
        const sectionPath: string = tempDir + '/' + section;
        if (!FileUtil.exists(sectionPath)) continue;
        const sectionRoot: XNode = XmlParser.parse(HwpxParser.readText(sectionPath));
        const renderer: HwpxRenderer = new HwpxRenderer(
          charStyles, paraStyles, manifest, tempDir, imagesDir, translateZh
        );
        html += renderer.render(sectionRoot);
        imageCount += renderer.imageCount;
      }

      // ---- 5) 兜底：正文为空时用 Preview/PrvText.txt 纯文本预览 ----
      if (!HwpxParser.hasVisibleText(html)) {
        const prvPath: string = tempDir + '/Preview/PrvText.txt';
        if (FileUtil.exists(prvPath)) {
          html = HwpxParser.previewToHtml(HwpxParser.readText(prvPath), translateZh);
        }
      }
      if (!HwpxParser.hasVisibleText(html)) {
        return HwpxParser.fail('解析结果为空');
      }

      return {
        success: true,
        html: html,
        error: '',
        language: language,
        title: title,
        imageCount: imageCount
      };
    } catch (e) {
      return HwpxParser.fail(String(e));
    } finally {
      HwpxParser.deleteDirRecursive(tempDir);
    }
  }

  /** 判断是否为正文 section XML（Contents/section0.xml / section1.xml ...）。 */
  private static isSectionXml(href: string): boolean {
    const lower: string = href.toLowerCase();
    return lower.indexOf('section') >= 0 && lower.endsWith('.xml') && lower.indexOf('header') < 0;
  }

  private static fail(error: string): HwpxParseResult {
    return {
      success: false,
      html: '',
      error: error,
      language: '',
      title: '',
      imageCount: 0
    };
  }

  /** 读文件为 UTF-8 字符串。 */
  private static readText(path: string): string {
    const file = fileIo.openSync(path, fileIo.OpenMode.READ_ONLY);
    try {
      const size: number = fileIo.statSync(file.fd).size;
      const buf = new ArrayBuffer(size);
      if (size > 0) {
        fileIo.readSync(file.fd, buf);
      }
      const decoder = util.TextDecoder.create('utf-8');
      const bytes: Uint8Array = new Uint8Array(buf);
      try {
        return decoder.decodeToString(bytes);
      } catch (e) {
        return decoder.decode(bytes);
      }
    } finally {
      fileIo.closeSync(file);
    }
  }

  /** 递归删除目录（rmdirSync 只删空目录）。 */
  private static deleteDirRecursive(dir: string): void {
    try {
      if (!FileUtil.exists(dir)) return;
      const items: string[] = fileIo.listFileSync(dir);
      for (const item of items) {
        const full: string = dir + '/' + item;
        try {
          if (fileIo.statSync(full).isDirectory()) {
            HwpxParser.deleteDirRecursive(full);
          } else {
            fileIo.unlinkSync(full);
          }
        } catch (_e) {
          // ignore
        }
      }
      fileIo.rmdirSync(dir);
    } catch (_e) {
      // ignore
    }
  }

  /** 判断 HTML 中是否有可见内容（文本或图片）。 */
  static hasVisibleText(html: string): boolean {
    if (html.indexOf('<img') >= 0) return true;
    return html.replace(/<[^>]*>/g, '').trim().length > 0;
  }

  /** PrvText.txt -> HTML（纯文本兜底）。 */
  private static previewToHtml(text: string, translateZh: boolean = false): string {
    const lines: string[] = text.split(/\r?\n/);
    let html: string = '';
    for (const line of lines) {
      const trimmed: string = line.trim();
      if (trimmed.length === 0) continue;
      const shown: string = translateZh ? KoZhTranslator.translate(line) : line;
      html += '<p>' + HwpxParser.escapeHtml(shown) + '</p>\n';
    }
    return html;
  }

  static escapeHtml(s: string): string {
    return s
      .replace(/&/g, '&amp;')
      .replace(/</g, '&lt;')
      .replace(/>/g, '&gt;')
      .replace(/"/g, '&quot;')
      .replace(/'/g, '&#39;');
  }
}

/**
 * DOM -> HTML 渲染器。
 *
 * 与 MuPDF process_doc_stream() 对应的标签分派：
 *   t            -> 输出文本（套用 charPrIDRef 对应的字符样式）
 *   p            -> <p>/</p>（套用 paraPrIDRef 对应的对齐）
 *   run          -> 传递 charPrIDRef
 *   lineBreak/br -> <br/>
 *   tbl/tr/tc    -> <table>/<tr>/<td>
 *   pic/img      -> 按 binaryItemIDRef 查 manifest 拷贝图片并输出 <img>
 *   secPr/ctrl/linesegarray 等排版元数据 -> 跳过
 */
class HwpxRenderer {
  private charStyles: Map<string, CharStyle>;
  private paraStyles: Map<string, ParaStyle>;
  private manifest: Map<string, string>;
  private unzipDir: string;
  private imagesDir: string;
  /** "中文"复选框：勾选后把韩文正文翻译成中文。 */
  private translateZh: boolean;

  imageCount: number = 0;

  constructor(
    charStyles: Map<string, CharStyle>,
    paraStyles: Map<string, ParaStyle>,
    manifest: Map<string, string>,
    unzipDir: string,
    imagesDir: string,
    translateZh: boolean = false
  ) {
    this.charStyles = charStyles;
    this.paraStyles = paraStyles;
    this.manifest = manifest;
    this.unzipDir = unzipDir;
    this.imagesDir = imagesDir;
    this.translateZh = translateZh;
  }

  render(root: XNode): string {
    const buf: string[] = [];
    this.walkChildren(root, '', '', buf);
    return buf.join('');
  }

  private walkChildren(node: XNode, charRef: string, paraRef: string, buf: string[]): void {
    for (const child of node.children) {
      this.walk(child, charRef, paraRef, buf);
    }
  }

  private walk(node: XNode, charRef: string, paraRef: string, buf: string[]): void {
    switch (node.name) {
      case 't': {
        const text: string = node.text;
        if (text.length === 0) break;
        // 翻译模式下逐片兜底（用于含图片/表格的段落；纯文本段落走 case 'p' 整段翻译）
        const shown: string = this.translateZh ? KoZhTranslator.translate(text) : text;
        const escaped: string = HwpxParser.escapeHtml(shown);
        const style: CharStyle | undefined = charRef.length > 0 ? this.charStyles.get(charRef) : undefined;
        if (style !== undefined) {
          const css: string = style.toCss();
          buf.push(css.length > 0 ? '<span style="' + css + '">' + escaped + '</span>' : escaped);
        } else {
          buf.push(escaped);
        }
        break;
      }

      case 'run': {
        const nextCharRef: string = node.attrs.get('charPrIDRef') ?? charRef;
        this.walkChildren(node, nextCharRef, paraRef, buf);
        break;
      }

      case 'p': {
        const nextParaRef: string = node.attrs.get('paraPrIDRef') ?? paraRef;
        const pStyle: ParaStyle | undefined =
          nextParaRef.length > 0 ? this.paraStyles.get(nextParaRef) : undefined;
        const alignCss: string = (pStyle !== undefined && pStyle.align.length > 0)
          ? 'text-align:' + pStyle.align : '';
        const alignAttr: string = alignCss.length > 0 ? ' style="' + alignCss + '"' : '';

        // 翻译模式：纯文本段落（无图片、无表格）走样式保持型翻译，
        // 相邻同样式 run 合并后一次翻译，避免整句被切碎产生破碎译文。
        if (this.translateZh &&
            !HwpxRenderer.containsTag(node, 'tbl') &&
            !HwpxRenderer.containsTag(node, 'pic')) {
          const rawText: string = HwpxRenderer.collectText(node);
          if (rawText.trim().length > 0) {
            // 翻译时不能丢掉原来的字符样式：大字号/加粗/颜色等由 <run charPrIDRef>
            // 决定。这里按样式边界把文本分段，每段各自翻译后套回原样式再输出，
            // 保证切到"中文"后字号与字体风格（加粗/斜体/颜色）与韩文原文一致。
            this.renderTranslatedParagraph(node, charRef, alignAttr, buf);
            break;
          }
        }

        const inner: string[] = [];
        this.walkChildren(node, charRef, nextParaRef, inner);
        const innerHtml: string = inner.join('');
        if (!HwpxParser.hasVisibleText(innerHtml)) break;

        // 段落里嵌了表格时不再包 <p>（HTML 不允许 <p> 直接包含 <table>）
        if (HwpxRenderer.containsTag(node, 'tbl')) {
          buf.push(innerHtml);
        } else {
          buf.push('<p' + alignAttr + '>' + innerHtml + '</p>\n');
        }
        break;
      }

      case 'tbl': {
        // 表格宽度用 100%（跟随 WebView 视口），列宽按 HWPX 记录的原始宽度
        // 比例换算成百分比。这样既保留原版图片/文字比例，又能随屏幕缩放，
        // 避免固定 pt 宽度在窄屏上超出屏幕边缘。
        const colWidths: number[] = HwpxRenderer.columnWidthsPt(node);
        const style: string = 'border-collapse:collapse;margin:6px 0;table-layout:fixed;width:100%';
        buf.push('<table border="1" cellspacing="0" cellpadding="2" style="' + style + '">');
        if (colWidths.length > 0) {
          let sum: number = 0;
          for (const cw of colWidths) sum += cw;
          if (sum > 0) {
            buf.push('<colgroup>');
            for (const cw of colWidths) {
              const pct: number = Math.round(cw / sum * 1000) / 10;
              buf.push('<col style="width:' + pct + '%"/>');
            }
            buf.push('</colgroup>');
          }
        }
        this.walkChildren(node, charRef, paraRef, buf);
        buf.push('</table>\n');
        break;
      }

      case 'tr': {
        buf.push('<tr>');
        this.walkChildren(node, charRef, paraRef, buf);
        buf.push('</tr>\n');
        break;
      }

      case 'tc': {
        let colspan: number = 1;
        let rowspan: number = 1;
        const spanNode: XNode | null = XmlParser.findChild(node, 'cellSpan');
        if (spanNode !== null) {
          colspan = parseInt(spanNode.attrs.get('colSpan') ?? '1', 10) || 1;
          rowspan = parseInt(spanNode.attrs.get('rowSpan') ?? '1', 10) || 1;
        }
        let attrs: string = '';
        if (colspan > 1) attrs += ' colspan="' + colspan + '"';
        if (rowspan > 1) attrs += ' rowspan="' + rowspan + '"';
        buf.push('<td' + attrs + '>');
        this.walkChildren(node, charRef, paraRef, buf);
        buf.push('</td>');
        break;
      }

      case 'pic': {
        this.renderPic(node, charRef, paraRef, buf);
        break;
      }

      case 'lineBreak':
      case 'br': {
        buf.push('<br/>');
        break;
      }

      case 'secPr':   // 节属性
      case 'ctrl':    // 控制符（分栏、页码等）
      case 'linesegarray': // 行布局信息
      case 'footNotePr':
      case 'endNotePr':
      case 'pageBorderFill':
      case 'renderingInfo':
      case 'imgRect':
        break;

      default:
        this.walkChildren(node, charRef, paraRef, buf);
        break;
    }
  }

  /** 渲染 <pic>：hc:img 的 binaryItemIDRef -> manifest href -> BinData 图片。 */
  private renderPic(node: XNode, charRef: string, paraRef: string, buf: string[]): void {
    const imgNode: XNode | null = XmlParser.findChild(node, 'img');
    if (imgNode === null) return;

    const itemId: string = imgNode.attrs.get('binaryItemIDRef') ?? '';
    const href: string = itemId.length > 0 ? (this.manifest.get(itemId) ?? '') : '';
    if (href.length === 0) return;

    const fileName: string = href.substring(href.lastIndexOf('/') + 1);
    if (fileName.length === 0) return;

    const srcPath: string = this.unzipDir + '/' + href;
    const dstPath: string = this.imagesDir + '/' + fileName;
    try {
      ZipUtils.mkdirs(this.imagesDir);
      // 先落盘一份（便于调试/复用），失败也不影响展示
      try {
        if (!FileUtil.exists(dstPath)) {
          fileIo.copyFileSync(srcPath, dstPath);
        }
      } catch (_e) {
        console.info('HwpxRenderer.copyImage failed', srcPath, String(_e));
      }

      // WebView 通过 loadData(data:) 加载 HTML，其来源为 data: 协议，
      // 出于安全限制无法加载 file:// 本地图片（会显示成破图）。
      // 因此把图片读成字节并编码为 base64 data URI 内嵌到 HTML，保证稳定显示。
      let imageBytes: Uint8Array;
      if (FileUtil.exists(srcPath)) {
        imageBytes = FileUtil.readBytes(srcPath);
      } else if (FileUtil.exists(dstPath)) {
        imageBytes = FileUtil.readBytes(dstPath);
      } else {
        console.info('HwpxRenderer image not found', srcPath, dstPath);
        return;
      }
      const base64: util.Base64Helper = new util.Base64Helper();
      const encoded: string = base64.encodeToStringSync(imageBytes);
      const dataUri: string = 'data:' + HwpxRenderer.mimeOf(fileName) + ';base64,' + encoded;
      this.imageCount++;

      // 图片宽度填满所在列：列宽已按 HWPX 原始 <sz> 尺寸比例换算成百分比，
      // 图片自身保持像素宽高比（与原版 sz 宽高比一致），因此图片之间的相对
      // 大小、图片与文字的比例都与原版一致，同时能随表格一起缩放适配屏幕。
      buf.push('<img src="' + dataUri +
        '" style="width:100%;height:auto;max-width:100%;margin:0;display:block;vertical-align:middle"/>');
    } catch (e) {
      console.info('HwpxRenderer.renderPic failed', srcPath, String(e));
    }
  }

  /** 根据文件扩展名推断图片 MIME 类型。 */
  private static mimeOf(fileName: string): string {
    const lower: string = fileName.toLowerCase();
    if (lower.endsWith('.png')) return 'image/png';
    if (lower.endsWith('.gif')) return 'image/gif';
    if (lower.endsWith('.webp')) return 'image/webp';
    if (lower.endsWith('.bmp')) return 'image/bmp';
    if (lower.endsWith('.svg')) return 'image/svg+xml';
    return 'image/jpeg';
  }

  /** 判断节点子树中是否含有指定标签（用于避免 <p> 嵌套 <table>）。 */
  private static containsTag(node: XNode, name: string): boolean {
    for (const child of node.children) {
      if (child.name === name) return true;
      if (HwpxRenderer.containsTag(child, name)) return true;
    }
    return false;
  }

  /**
   * 递归收集段落子树内的所有纯文本（<t> 节点），按文档顺序拼接。
   * 用于翻译模式下把被样式 run 切碎的文本合成完整句子后再翻译。
   */
  private static collectText(node: XNode): string {
    let out: string = '';
    if (node.name === 't') {
      return node.text;
    }
    if (node.name === 'lineBreak' || node.name === 'br') {
      out += ' ';
    }
    for (const child of node.children) {
      out += HwpxRenderer.collectText(child);
    }
    return out;
  }

  /**
   * 收集段落内的文本片段（按"视觉样式 CSS"分组，而非原始 charPrIDRef）。
   *
   * HWPX 会把同一个句子按内部needs切成多个 <run>（如"유감"+"스럽게"），
   * 这些 run 的 charPrIDRef 不同，但计算出的 CSS 样式完全相同（都是 14pt 黑字）。
   * 若按 ref 切段翻译会把单词切断，词典无法命中；因此这里改为按 CSS 分组：
   * 相邻、样式视觉一致的 <t> 合并成一段，样式真正不同的（大字号/粗体标题）
   * 才各自成段。三个平行数组 texts/cssList/brs 一一对应。
   */
  private static collectStyledSegments(node: XNode, baseCss: string,
    charStyles: Map<string, CharStyle>, texts: string[], cssList: string[],
    brs: boolean[]): void {
    for (const child of node.children) {
      if (child.name === 't') {
        texts.push(child.text);
        cssList.push(baseCss);
        brs.push(false);
        continue;
      }
      if (child.name === 'lineBreak' || child.name === 'br') {
        texts.push('');
        cssList.push(baseCss);
        brs.push(true);
        continue;
      }
      let css: string = baseCss;
      if (child.name === 'run') {
        const ref: string = child.attrs.get('charPrIDRef') ?? '';
        const style: CharStyle | undefined = ref.length > 0 ? charStyles.get(ref) : undefined;
        css = style !== undefined ? style.toCss() : baseCss;
      }
      HwpxRenderer.collectStyledSegments(child, css, charStyles, texts, cssList, brs);
    }
  }

  /**
   * 翻译纯文本段落但保留原字符样式：字号(font-size)、粗体(font-weight)、
   * 斜体、下划线、颜色、字体等按各 run 计算出的 CSS 输出 <span>。
   * 相邻同样式 run 合并为整句后再翻译，保证词典命中且不切断单词。
   */
  private renderTranslatedParagraph(node: XNode, baseCharRef: string,
    alignAttr: string, buf: string[]): void {
    const baseStyle: CharStyle | undefined =
      baseCharRef.length > 0 ? this.charStyles.get(baseCharRef) : undefined;
    const baseCss: string = baseStyle !== undefined ? baseStyle.toCss() : '';

    const texts: string[] = [];
    const cssList: string[] = [];
    const brs: boolean[] = [];
    HwpxRenderer.collectStyledSegments(node, baseCss, this.charStyles, texts, cssList, brs);

    // 合并相邻且视觉样式相同的文本片段，优先保证整句翻译（词典精确命中）
    const mTexts: string[] = [];
    const mCss: string[] = [];
    const mBrs: boolean[] = [];
    for (let i = 0; i < texts.length; i++) {
      if (brs[i]) {
        mTexts.push('');
        mCss.push(cssList[i]);
        mBrs.push(true);
        continue;
      }
      if (mTexts.length > 0 && !mBrs[mBrs.length - 1] &&
          mCss[mCss.length - 1] === cssList[i]) {
        mTexts[mTexts.length - 1] += texts[i];
        continue;
      }
      mTexts.push(texts[i]);
      mCss.push(cssList[i]);
      mBrs.push(false);
    }

    // 逐段翻译；HWPX 常在词中间按粗体切 run（如 유감[粗]+스럽게[细]），
    // 若逐段翻译后仍有韩文残留，说明词被切断，改用"整段一次翻译"。
    const segShown: string[] = [];
    let hasResidual: boolean = false;
    for (let i = 0; i < mTexts.length; i++) {
      if (mBrs[i] || mTexts[i].length === 0) {
        segShown.push('');
        continue;
      }
      const shown: string = KoZhTranslator.translate(mTexts[i]);
      segShown.push(shown);
      if (HwpxRenderer.containsKorean(shown)) hasResidual = true;
    }

    let inner: string = '';
    if (hasResidual) {
      // 词被样式 run 切断：把整段文本合成一句翻译，整句词典/词序都能命中。
      // 样式取本段"占比最高的 CSS"（通常是正文 14pt），保证字号/颜色一致；
      // 若存在明显更大的字号（标题）则用最大字号那套 CSS，避免标题被缩小。
      const fullText: string = HwpxRenderer.collectText(node);
      const wholeShown: string = KoZhTranslator.translate(fullText);
      const domCss: string = HwpxRenderer.dominantCss(mTexts, mCss, mBrs);
      const escaped: string = HwpxParser.escapeHtml(wholeShown);
      inner = domCss.length > 0
        ? '<span style="' + domCss + '">' + escaped + '</span>'
        : escaped;
    } else {
      for (let i = 0; i < mTexts.length; i++) {
        if (mBrs[i]) {
          inner += '<br/>';
          continue;
        }
        if (segShown[i].length === 0) continue;
        const escaped: string = HwpxParser.escapeHtml(segShown[i]);
        const css: string = mCss[i];
        inner += css.length > 0
          ? '<span style="' + css + '">' + escaped + '</span>'
          : escaped;
      }
    }
    buf.push('<p' + alignAttr + '>' + inner + '</p>\n');
  }

  /** 判断字符串是否含韩文音节（AC00-D7A3）。 */
  private static containsKorean(s: string): boolean {
    for (let i = 0; i < s.length; i++) {
      const code: number = s.charCodeAt(i);
      if (code >= 0xAC00 && code <= 0xD7A3) return true;
    }
    return false;
  }

  /**
   * 取段落中出现字数最多的 CSS（正文字号），但若某 CSS 的字号明显更大
   * （标题，>= 正文 + 4pt），则改用该大字号 CSS，保证标题不被缩小。
   */
  private static dominantCss(texts: string[], cssList: string[], brs: boolean[]): string {
    const weight: Map<string, number> = new Map<string, number>();
    const sizeOf: Map<string, number> = new Map<string, number>();
    for (let i = 0; i < texts.length; i++) {
      if (brs[i] || texts[i].length === 0) continue;
      const css: string = cssList[i];
      weight.set(css, (weight.get(css) ?? 0) + texts[i].length);
      const m: RegExpMatchArray | null = css.match(/font-size:([\d.]+)pt/);
      sizeOf.set(css, m !== null ? parseFloat(m[1]) : 0);
    }
    let bestCss: string = '';
    let bestWeight: number = -1;
    let maxSize: number = 0;
    weight.forEach((w: number, css: string): void => {
      const sz: number = sizeOf.get(css) ?? 0;
      if (sz > maxSize) maxSize = sz;
    });
    weight.forEach((w: number, css: string): void => {
      const sz: number = sizeOf.get(css) ?? 0;
      // 大字号（标题）优先；否则取字数最多的正文样式
      const score: number = sz >= maxSize && maxSize >= 16 ? w + 100000 : w;
      if (score > bestWeight) {
        bestWeight = score;
        bestCss = css;
      }
    });
    return bestCss;
  }

  /** 读取表格直属 <sz> 的总宽度，HWPUNIT/100 = pt；无效返回 0。 */
  private static tableWidthPt(node: XNode): number {
    for (const child of node.children) {
      if (child.name === 'sz') {
        const w: number = parseInt(child.attrs.get('width') ?? '0', 10);
        if (w > 0) return w / 100;
      }
    }
    return 0;
  }

  /**
   * 估算表格各列宽度（pt）：从第一行的每个 <tc> 取其内容里图片/段落 <sz> 的宽度；
   * 无显式宽度的列（如纯标题文字）用剩余宽度或文字长度估算；
   * 最后按比例归一化到表格总宽，保持原版列宽比例。
   */
  private static columnWidthsPt(node: XNode): number[] {
    const firstRow: XNode | null = XmlParser.findChild(node, 'tr');
    if (firstRow === null) return [];
    const cells: XNode[] = [];
    for (const child of firstRow.children) {
      if (child.name === 'tc') cells.push(child);
    }
    if (cells.length === 0) return [];

    const tableW: number = HwpxRenderer.tableWidthPt(node);
    // 先记录每个单元格"已知"宽度（有 <sz> 的图片/对象），无尺寸的记为 0
    const raw: number[] = [];
    let knownSum: number = 0;
    let unknownCount: number = 0;
    for (const tc of cells) {
      const szNode: XNode | null = XmlParser.findChild(tc, 'sz');
      let w: number = 0;
      if (szNode !== null) {
        w = parseInt(szNode.attrs.get('width') ?? '0', 10) / 100;
      }
      raw.push(w);
      if (w > 0) {
        knownSum += w;
      } else {
        unknownCount++;
      }
    }

    const result: number[] = [];
    // 有表格总宽时：已知列用原值，未知列平分剩余宽度 → 最贴近原版比例
    if (tableW > 0) {
      const remaining: number = Math.max(0, tableW - knownSum);
      const each: number = unknownCount > 0 ? remaining / unknownCount : 0;
      let total: number = 0;
      for (const r of raw) {
        const cw: number = r > 0 ? r : each;
        result.push(Math.round(cw * 10) / 10);
        total += cw;
      }
      // 已知列之和超过表格总宽时按比例压缩，避免表格被撑破
      if (total > tableW && total > 0) {
        for (let i = 0; i < result.length; i++) {
          result[i] = Math.round(result[i] * tableW / total * 10) / 10;
        }
      }
      return result;
    }

    // 无总宽：直接返回估算值（未知列给一个最小宽度）
    for (const r of raw) {
      result.push(Math.round((r > 0 ? r : 60) * 10) / 10);
    }
    return result;
  }
}
