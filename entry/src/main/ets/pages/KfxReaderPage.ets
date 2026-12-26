import { BusinessError } from '@ohos.base';
import { picker } from '@kit.CoreFileKit';
import { webview } from '@kit.ArkWeb';
import { common } from '@kit.AbilityKit';
import { KfxReader, KfxParseResult, KfxNavPoint } from '../kfx/KfxReader';
import { KfxFileUtil } from '../kfx/KfxFileUtil';

/** 内置样例：resfile/alice.kfx（Amazon Ion 容器） */
const SAMPLE_KFX: string = 'alice.kfx';
/** 内置样例：resfile/simplified.kfx（简化非 Ion 容器） */
const SAMPLE_SIMPLIFIED_KFX: string = 'simplified.kfx';

/**
 * ArkUI 主页面 —— 布局参考 DocxApp/entry/src/main/ets/pages/Index.ets。
 * 支持打开 .kfx / .azw8 文件，解析 Amazon KFX (Ion/CONT) 容器并渲染图文正文与目录。
 */
@Entry
@Component
struct KfxReaderPage {

  // ---------- UI 状态 ----------
  @State filePath: string = '';
  @State bookTitle: string = '';
  @State isLoading: boolean = false;
  @State htmlContent: string = KfxApp.buildWelcomeHtml();

  // ---------- Web 控制器 ----------
  private webController: webview.WebviewController = new webview.WebviewController();

  // ---------- 上下文与目录 ----------
  private ctx: common.UIAbilityContext | null = null;
  /** resfile 目录在 resourceDir 下，只读，可直接 fileIo 读取 */
  private sampleDir: string = '';
  /** 解析产物（HTML + 图片）输出目录 */
  private outDir: string = '';
  /** 最近一次解析结果 */
  private bookResult: KfxParseResult | null = null;
  private tocHtml: string = '';

  aboutToAppear(): void {
    try {
      this.ctx = this.getUIContext().getHostContext() as common.UIAbilityContext;
      if (this.ctx) {
        this.sampleDir = this.ctx.resourceDir;
        this.outDir = this.ctx.filesDir + '/kfx';
        KfxFileUtil.ensureDir(this.outDir);
        KfxFileUtil.ensureDir(this.outDir + '/images');
      }
    } catch (e) {
      console.info('Index.aboutToAppear failed', String(e));
    }
  }

  // ============================================================
  // 文件选择（替代 Android ActivityResultLauncher）
  // ============================================================
  private chooseDocument(): void {
    if (!this.ctx) return;
    const options = new picker.DocumentSelectOptions();
    options.maxSelectNumber = 1;
    options.fileSuffixFilters = ['.kfx', '.azw8'];
    const pv = new picker.DocumentViewPicker(this.ctx);
    pv.select(options).then((uris: Array<string>) => {
      if (uris.length === 0) {
        console.info('documentPicker.select 请选择文件');
        return;
      }
      console.info('documentPicker.select ok', uris);
      this.openSample(uris[0]);
    }).catch((err: BusinessError) => {
      console.info('documentPicker.select failed', JSON.stringify(err));
    });
  }

  /**
   * 渲染 HTML：写入沙箱文件后用 file:// 加载。
   * 不用 loadData：其内部拼 data: URL 时不编码 '#'，HTML 中的 CSS 颜色(#222)会被
   * 当成 URL fragment 截断，真机上表现为白屏。
   */
  private renderHtml(html: string): void {
    const target: string = this.outDir + '/preview.html';
    KfxFileUtil.writeText(target, html);
    this.webController.loadUrl('file://' + target);
  }

  // ============================================================
  // 核心解析入口
  // ============================================================
  private openSample(pathOrUri: string): void {
    if (!pathOrUri) return;

    this.filePath = KfxApp.fileNameFromPath(pathOrUri);
    this.bookTitle = '';
    this.isLoading = true;
    this.htmlContent = KfxApp.buildLoadingHtml(this.filePath);

    setTimeout(() => {
      try {
        const bytes: Uint8Array = KfxFileUtil.readBytes(pathOrUri);
        if (!KfxReader.isKfx(bytes)) {
          throw new Error('不是有效的 KFX 文件（缺少 CONT 文件头）');
        }
        // res.path 已带 'images/' 前缀，图片文件与 HTML 中的 file:// 前缀都以 outDir 为根
        const result: KfxParseResult = KfxReader.parse(bytes, 'file://' + this.outDir + '/');
        for (let i = 0; i < result.resources.length; i++) {
          const res = result.resources[i];
          KfxFileUtil.ensureDir(this.outDir + '/images');
          KfxFileUtil.writeBytes(this.outDir + '/' + res.path, res.data);
        }
        this.bookResult = result;
        this.bookTitle = result.metadata.title;
        this.tocHtml = KfxApp.buildTocHtml(result, this.filePath,
          'file://' + this.outDir + '/preview.html');
        this.htmlContent = KfxApp.wrapBookHtml(result);
        console.info('KFX parsed: sections=', result.sections.length,
          'images=', result.resources.length, 'toc=', result.toc.length);
      } catch (e) {
        console.info('openSample failed', String(e));
        this.htmlContent = KfxApp.buildErrorHtml(String(e));
      } finally {
        // 先加载 HTML，再把 isLoading 置 false —— 避免 @State 触发 Web 重建覆盖掉刚加载的内容
        try {
          this.renderHtml(this.htmlContent);
          console.info('renderHtml ok, htmlLen=', this.htmlContent.length);
        } catch (_e) {
          console.info('renderHtml failed', String(_e));
        }
        this.isLoading = false;
      }
    }, 50);
  }

  private showToc(): void {
    if (this.bookResult === null) {
      this.htmlContent = KfxApp.buildWelcomeHtml();
    } else {
      this.htmlContent = this.tocHtml;
    }
    this.renderHtml(this.htmlContent);
  }

  // ============================================================
  // UI 布局
  // ============================================================
  build() {
    Column() {
      // 按钮区（两行，布局风格与 DocxApp 保持一致）
      Row({space:4}) {
        Button('打开KFX文件')
          .fontSize(16).padding({left:10,right:10})
          .type(ButtonType.Normal)
          .enabled(!this.isLoading)
          .onClick(() => this.chooseDocument())

        Button('简单KFX')
          .fontSize(16).padding({left:10,right:10})
          .type(ButtonType.Normal)
          .enabled(!this.isLoading)
          .onClick(() => this.openSample(this.sampleDir + '/' + SAMPLE_SIMPLIFIED_KFX))

        Button('样例KFX')
          .fontSize(16).padding({left:10,right:10})
          .type(ButtonType.Normal)
          .enabled(!this.isLoading)
          .onClick(() => this.openSample(this.sampleDir + '/' + SAMPLE_KFX))

        Button('目录')
          .fontSize(16).padding({left:10,right:10})
          .type(ButtonType.Normal)
          .enabled(!this.isLoading)
          .layoutWeight(1)
          .onClick(() => this.showToc())
      }
      .padding({ left: 4, right: 4, top: 4, bottom: 2 })

      // 信息栏
      if (this.bookTitle.length > 0) {
        Text(this.bookTitle)
          .width('100%')
          .fontSize(14)
          .fontColor('#555555')
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .padding({ left: 12, right: 12, top: 2, bottom: 4 })
      }

      // Web 渲染区
      Web({ src: '', controller: this.webController })
        .width('100%')
        .layoutWeight(1)
        .margin({ bottom: 10 })
        .javaScriptAccess(true)
        .domStorageAccess(true)
        .zoomAccess(true)
        .fileAccess(true)
        .cacheMode(CacheMode.None)
        .onControllerAttached(() => {
          // Web 首帧 attach 时立即 loadUrl 会被丢弃，延迟到首帧之后再加载欢迎页
          setTimeout(() => {
            this.renderHtml(this.htmlContent);
          }, 200);
        })
    }
    .width('100%')
    .height('100%')
  }
}

/** 页面 HTML 构建辅助类。 */
class KfxApp {
  static buildWelcomeHtml(): string {
    return '<!DOCTYPE html><html><head>' +
      '<meta name="viewport" content="width=device-width,initial-scale=1,maximum-scale=3">' +
      '<style>' +
      'html{-webkit-text-size-adjust:100%}' +
      'body{margin:0;padding:clamp(12px,4vw,28px);font-family:sans-serif;' +
      'color:#555;font-size:clamp(18px,4.6vw,30px);line-height:1.55}' +
      'h2{font-size:clamp(24px,6.5vw,42px);color:#222;margin:0 0 .6em}' +
      'p{margin:.5em 0}' +
      'ul{margin:.6em 0;padding-left:1.4em}' +
      'li{margin:.35em 0}' +
      'b{color:#222}' +
      '.tip{margin-top:1.4em;font-size:clamp(13px,3.2vw,18px);color:#888}' +
      '</style></head><body>' +
      '<h2>KfxApp</h2>' +
      '<p>点击上方按钮加载 .kfx 文件。</p>' +
      '<ul>' +
      '<li><b>打开文件</b> - 从存储选择任意 .kfx / azw8 </li>' +
      '<li><b>简单KFX</b> - simplified.kfx (简化非 Ion 容器，2 章 / 1 图)</li>' +
      '<li><b>样例KFX</b> - alice.kfx (Amazon Ion 容器，17 章 / 37 图)</li>' +
      '<li><b>目录</b> - 查看章节目录并跳转</li>' +
      '</ul>' +
      '<p class="tip">ArkTS KFX parser ported from ebook-rs</p>' +
      '</body></html>';
  }

  static buildLoadingHtml(fileName: string): string {
    return '<!DOCTYPE html><html><head><meta charset="utf-8">' +
      '<meta name="viewport" content="width=device-width,initial-scale=1">' +
      '</head><body style="padding:24px;font-family:sans-serif;color:#666;font-size:20px">' +
      'Parsing ' + KfxApp.escapeHtml(fileName) + ', please wait...</body></html>';
  }

  static buildErrorHtml(err: string): string {
    return '<!DOCTYPE html><html><head><meta charset="utf-8">' +
      '<meta name="viewport" content="width=device-width,initial-scale=1">' +
      '</head><body style="padding:24px;font-family:sans-serif;color:#c00;font-size:20px">' +
      'Parse failed: ' + KfxApp.escapeHtml(err) + '</body></html>';
  }

  static wrapBookHtml(result: KfxParseResult): string {
    const m = result.metadata;
    const info: string[] = [];
    if (m.authors.length > 0) {
      info.push(m.authors.join(', '));
    }
    if (m.publishers.length > 0) {
      info.push(m.publishers.join(', '));
    }
    if (m.languages.length > 0) {
      info.push(m.languages.join(', '));
    }
    const metaLine = info.length > 0 ? '<p class="meta">' + KfxApp.escapeHtml(info.join(' · ')) + '</p>' : '';

    let body: string = '';
    for (let i = 0; i < result.sections.length; i++) {
      const secHtml = result.sections[i].html
      // KFX 内部锚点 sec_N.xhtml#... 转为当前页面内跳转
        .replace(/href="sec_(\d+)\.xhtml(#[^"]*)?"/g, 'href="#kfx_sec_$1"');
      body += '<section id="kfx_sec_' + i + '" class="chapter">' + secHtml + '</section>\n';
    }

    const tocItems = KfxApp.buildTocItems(result.toc, '');
    const tocBlock = tocItems.length > 0
      ? '<details class="toc"><summary>目录 (' + String(result.toc.length) + ')</summary><ul>' +
        tocItems + '</ul></details>'
      : '';

    return '<!DOCTYPE html><html><head><meta charset="utf-8">' +
      '<meta name="viewport" content="width=device-width,initial-scale=1,maximum-scale=3">' +
      '<style>' +
      'html{-webkit-text-size-adjust:100%}' +
      'body{margin:0;padding:clamp(12px,4vw,28px);font-family:Georgia,serif;' +
      'line-height:1.75;color:#222;background:#fff;font-size:clamp(16px,4vw,20px)}' +
      '.book{max-width:760px;margin:0 auto}' +
      'h1{font-size:clamp(24px,6vw,36px);margin:0 0 .3em;line-height:1.3}' +
      '.meta{color:#777;font-size:.85em;margin:0 0 1em}' +
      '.toc{background:#f7f7f7;border:1px solid #e6e6e6;border-radius:6px;' +
      'padding:.6em 1em;margin:0 0 1.5em;font-family:sans-serif;font-size:.9em}' +
      '.toc summary{cursor:pointer;font-weight:bold;color:#333}' +
      '.toc ul{margin:.5em 0;padding-left:1.4em}' +
      '.chapter{margin:0 0 1.6em}' +
      'p{margin:0 0 .9em}' +
      'img{max-width:100%;height:auto;display:block;margin:1em auto}' +
      'table{border-collapse:collapse;width:100%;margin:1em 0}' +
      'td{border:1px solid #ccc;padding:4px 6px;vertical-align:top}' +
      'a{color:#1a5fb4}' +
      '</style></head><body><div class="book">' +
      '<h1>' + KfxApp.escapeHtml(m.title) + '</h1>' +
      metaLine + tocBlock + body +
      '</div></body></html>';
  }

  static buildTocHtml(result: KfxParseResult, fileName: string, previewUrl: string): string {
    return '<!DOCTYPE html><html><head><meta charset="utf-8">' +
      '<meta name="viewport" content="width=device-width,initial-scale=1">' +
      '<style>' +
      'body{margin:0;padding:clamp(12px,4vw,28px);font-family:sans-serif;line-height:1.7;color:#222}' +
      'h2{font-size:clamp(22px,5.5vw,32px);margin:0 0 .4em}' +
      '.meta{color:#888;font-size:.85em;margin:0 0 1.2em}' +
      'ul{padding-left:1.2em}' +
      'li{margin:.45em 0}' +
      'a{color:#1a5fb4;text-decoration:none}' +
      '</style></head><body>' +
      '<h2>目录</h2>' +
      '<p class="meta">' + KfxApp.escapeHtml(result.metadata.title) + ' · ' +
      KfxApp.escapeHtml(KfxApp.fileNameFromPath(fileName)) + '</p>' +
      '<ul>' + KfxApp.buildTocItems(result.toc, previewUrl) + '</ul>' +
      '</body></html>';
  }

  private static buildTocItems(items: KfxNavPoint[], previewUrl: string): string {
    let out: string = '';
    for (let i = 0; i < items.length; i++) {
      const item = items[i];
      const href = previewUrl.length > 0
        ? (previewUrl + '#kfx_sec_' + item.sectionIndex)
        : ('#kfx_sec_' + item.sectionIndex);
      out += '<li><a href="' + href + '">' + KfxApp.escapeHtml(item.label) + '</a>';
      if (item.subitems.length > 0) {
        out += '<ul>' + KfxApp.buildTocItems(item.subitems, previewUrl) + '</ul>';
      }
      out += '</li>';
    }
    return out;
  }

  static escapeHtml(s: string): string {
    let out: string = '';
    for (let i = 0; i < s.length; i++) {
      const c = s.charAt(i);
      if (c === '&') {
        out += '&amp;';
      } else if (c === '<') {
        out += '&lt;';
      } else if (c === '>') {
        out += '&gt;';
      } else if (c === '"') {
        out += '&quot;';
      } else {
        out += c;
      }
    }
    return out;
  }

  static fileNameFromPath(p: string): string {
    const idx = Math.max(p.lastIndexOf('/'), p.lastIndexOf('\\'));
    return idx >= 0 ? p.substring(idx + 1) : p;
  }
}
