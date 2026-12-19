import { BusinessError } from '@ohos.base';
import { fileIo, picker } from '@kit.CoreFileKit';
import { webview } from '@kit.ArkWeb';
import { common } from '@kit.AbilityKit';
import { DocxParser, ParseResult } from '../docx/DocxParser';
import { DocxExtractor } from '../docx/DocxExtractor';
import { TxtUtils } from '../docx/TxtUtils';
import { FileUtil } from '../docx/FileUtil';

/** 内置样例：文本 DOCX（纯文本） */
//const SAMPLE_TEXT_DOCX = 'xinguan.docx';
const SAMPLE_TEXT_DOCX = 'kunming.docx';
/** 内置样例：图文 DOCX（带图片） */
const SAMPLE_IMAGE_DOCX = 'jiaju.docx';

/**
 * ArkUI 主页面 —— 替代 Android MainActivity + activity_main.xml。
 */
@Entry
@Component
struct DocxReaderPage {

  // ---------- UI 状态 ----------
  @State filePath: string = '';
  @State lang: string = '';
  @State isLoading: boolean = false;
  @State baseUrl: string = '';
  @State htmlContent: string = DocxApp.buildWelcomeHtml();

  // ---------- Web 控制器 ----------
  private webController: webview.WebviewController = new webview.WebviewController();

  // ---------- 上下文（aboutToAppear 里拿到后设置） ----------
  private ctx: common.UIAbilityContext | null = null;
  /** 样例 docx 所在目录（resfile 只读，直接用 fileIo 读，无需拷贝到沙箱） */
  private sampleDir: string = '';
  /** picker 选中文档的存放目录（可写） */
  private pickerDir: string = '';
  /** 解析产物（HTML + 图片）输出目录 */
  private outDir: string = '';
  private imagesDir: string = '';

  aboutToAppear(): void {
    try {
      this.ctx = this.getUIContext().getHostContext() as common.UIAbilityContext;
      if (this.ctx) {
        // resfile 目录在 resourceDir 下，只读，可直接 fileIo.openSync 读取
        this.sampleDir = this.ctx.resourceDir;
        this.pickerDir = this.ctx.cacheDir + '/picker';
        this.outDir = this.ctx.filesDir + '/docx';
        this.imagesDir = this.ctx.cacheDir + '/docx_images';
        FileUtil.ensureDir(this.pickerDir);
        FileUtil.ensureDir(this.outDir);
        FileUtil.ensureDir(this.imagesDir);
        console.info('Index.sampleDir =', this.sampleDir);
        fileIo.copyFileSync(`${this.sampleDir}/${SAMPLE_TEXT_DOCX}`, `${this.outDir}/${SAMPLE_TEXT_DOCX}`);
        fileIo.copyFileSync(`${this.sampleDir}/${SAMPLE_IMAGE_DOCX}`, `${this.outDir}/${SAMPLE_IMAGE_DOCX}`);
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
    options.fileSuffixFilters = ['.docx'];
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
    const file = fileIo.openSync(target,
      fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC);
    try {
      fileIo.writeSync(file.fd, html);
    } finally {
      fileIo.closeSync(file);
    }
    this.webController.loadUrl('file://' + target);
  }

  // ============================================================
  // 核心解析入口
  // ============================================================
  private openSample(pathOrUri: string): void {
    if (!pathOrUri) return;

    this.filePath = DocxApp.fileNameFromPath(pathOrUri);
    this.baseUrl = 'file://' + this.imagesDir
    this.isLoading = true;
    this.htmlContent = '<html><body style="padding:24px">Parsing docx, please wait...</body></html>';

    setTimeout(async () => {
      try {
        // 如果是 picker 返回的 content:// URI，先用 FileUtil 读成字节存到可写沙箱路径
        let docxPath = pathOrUri;

        const langCode = await DocxExtractor.getLang(docxPath);
        const result: ParseResult = await DocxParser.convertToHtml(docxPath, this.imagesDir);

        this.lang = TxtUtils.isEmpty(langCode) ? 'not detected' : langCode;

        if (!result.success) {
          this.htmlContent = '<html><body style="padding:24px;color:red">Parse failed: ' +
            result.error + '</body></html>';
        } else {
          this.htmlContent = DocxApp.wrapHtml(result.html);
        }
      } catch (e) {
        console.info('openSample failed', String(e));
        this.htmlContent = '<html><body style="padding:24px;color:red">Error: ' + String(e) + '</body></html>';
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

  // ============================================================
  // UI 布局
  // ============================================================

  build() {
    Column() {
      // 三按钮行
      Row({ space: 0 }) {
        Button('打开DOCX文件')
          .fontSize(15)
          //.enabled(!this.isLoading)
          .onClick(() => this.chooseDocument())

        Button('文本DOCX')
          .fontSize(15)
          //.enabled(!this.isLoading)
          .layoutWeight(1)
          .onClick(() => this.openSample(this.outDir + '/' + SAMPLE_TEXT_DOCX))

        Button('图文DOCX')
          .fontSize(15)
          //.enabled(!this.isLoading)
          .layoutWeight(1)
          .onClick(() => this.openSample(this.outDir + '/' + SAMPLE_IMAGE_DOCX))
      }
      .padding({left:0,right:0,top:4,bottom:4}) // 如果设置了.width('100%')，那么水平方向的margin就不会奏效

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

/** 工具辅助类。 */
class DocxApp {
  static buildWelcomeHtml(): string {
    // 字号随 Web 视口宽度自动缩放：小屏不至于太小，大屏也不会过大。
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
      '<h2>DocxApp</h2>' +
      '<p>点击上方按钮加载 .docx 文件。</p>' +
      '<ul>' +
      '<li><b>打开文件</b> - 从存储选择任意 .docx</li>' +
      '<li><b>文本WORD</b> - 样例: kunming.docx (text only)</li>' +
      '<li><b>图文WORD</b> - 样例: jiaju.docx (with images)</li>' +
      '</ul>' +
      '<p class="tip">ArkTS native port from Android docxtest</p>' +
      '</body></html>';
  }

  static wrapHtml(bodyHtml: string): string {
    return '<!DOCTYPE html><html><head>' +
      '<meta charset="utf-8">' +
      '<meta name="viewport" content="width=device-width,initial-scale=1">' +
      '<style>' +
      'body{font-family:sans-serif;line-height:1.7;padding:16px;color:#222;background:#fff}' +
      'img{max-width:100%;height:auto}' +
      'p{margin:0 0 1em 0}' +
      'h1,h2,h3,h4,h5,h6{margin:0.5em 0}' +
      '</style></head><body>' +
      bodyHtml +
      '</body></html>';
  }

  static fileNameFromPath(p: string): string {
    const idx = Math.max(p.lastIndexOf('/'), p.lastIndexOf('\\'));
    return idx >= 0 ? p.substring(idx + 1) : p;
  }
}
