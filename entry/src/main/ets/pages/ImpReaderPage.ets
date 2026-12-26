import { BusinessError } from '@ohos.base';
import { fileIo, picker } from '@kit.CoreFileKit';
import { webview } from '@kit.ArkWeb';
import { common } from '@kit.AbilityKit';
import { ImpParser, ImpBook } from '../imp/ImpParser';
import { ImpHtmlRenderer, ImpRenderResult } from '../imp/ImpHtmlRenderer';
import { FileUtil } from '../imp/FileUtil';

/** 内置样例：纯文本 IMP（无插图） */
const SAMPLE_TEXT_IMP = 'eastern_standard_tribe.imp';
/** 内置样例：图文 IMP（含封面与装饰插图） */
const SAMPLE_IMAGE_IMP = 'magic_kingdom_down.imp';

/**
 * ArkUI 主页面 —— 布局参照 DocxApp/entry/src/main/ets/pages/Index.ets。
 */
@Entry
@Component
struct ImpReaderPage {

  // ---------- UI 状态 ----------
  @State filePath: string = '';
  @State bookTitle: string = '';
  @State authorName: string = '';
  @State chapterCount: number = 0;
  @State pageCount: number = 0;
  @State isLoading: boolean = false;
  @State htmlContent: string = ImpApp.buildWelcomeHtml();

  // ---------- Web 控制器 ----------
  private webController: webview.WebviewController = new webview.WebviewController();

  // ---------- 上下文 ----------
  private ctx: common.UIAbilityContext | null = null;
  /** resfile 只读目录，可直接用 fileIo 读取 */
  private sampleDir: string = '';
  /** picker 选中文件的存放目录（可写） */
  private pickerDir: string = '';
  /** 解析产物（HTML + 图片）输出目录 */
  private outDir: string = '';
  private imagesDir: string = '';

  aboutToAppear(): void {
    try {
      this.ctx = this.getUIContext().getHostContext() as common.UIAbilityContext;
      if (this.ctx) {
        // context.resourceDir 即 resfile 解压后的只读目录
        this.sampleDir = this.ctx.resourceDir;
        this.pickerDir = this.ctx.cacheDir + '/picker';
        this.outDir = this.ctx.filesDir + '/imp';
        this.imagesDir = this.ctx.cacheDir + '/imp_images';
        FileUtil.ensureDir(this.pickerDir);
        FileUtil.ensureDir(this.outDir);
        FileUtil.ensureDir(this.imagesDir);
        console.info('Index.sampleDir =', this.sampleDir);
        // 将样例拷贝到可写沙箱，统一走同一解析入口
        fileIo.copyFileSync(`${this.sampleDir}/${SAMPLE_TEXT_IMP}`, `${this.outDir}/${SAMPLE_TEXT_IMP}`);
        fileIo.copyFileSync(`${this.sampleDir}/${SAMPLE_IMAGE_IMP}`, `${this.outDir}/${SAMPLE_IMAGE_IMP}`);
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
    options.fileSuffixFilters = ['.imp'];
    const pv = new picker.DocumentViewPicker(this.ctx);
    pv.select(options).then((uris: Array<string>) => {
      if (uris.length === 0) {
        console.info('documentPicker.select 请选择文件');
        return;
      }
      console.info('documentPicker.select ok', uris);
      this.openImp(uris[0]);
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
    try {
      const file = fileIo.openSync(target,
        fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC);
      try {
        fileIo.writeSync(file.fd, html);
      } finally {
        fileIo.closeSync(file);
      }
      this.webController.loadUrl('file://' + target);
    } catch (e) {
      console.error('Index.renderHtml failed', String(e));
    }
  }

  // ============================================================
  // 核心解析入口
  // ============================================================
  private openImp(pathOrUri: string): void {
    if (!pathOrUri) return;

    this.filePath = FileUtil.baseName(pathOrUri);
    this.bookTitle = '';
    this.authorName = '';
    this.chapterCount = 0;
    this.pageCount = 0;
    this.isLoading = true;
    this.htmlContent = '<html><body style="padding:24px">Parsing IMP, please wait...</body></html>';

    setTimeout(async () => {
      try {
        // picker 可能返回 content:// URI，用 fileIo 直接读取字节
        const bytes: Uint8Array = FileUtil.readBytes(pathOrUri);
        const book: ImpBook = ImpParser.parse(bytes);
        const result: ImpRenderResult = ImpHtmlRenderer.render(book, this.imagesDir);
        console.info('ImpParser ok: title =', book.title, ', author =', book.author,
          ', textLen =', result.textLength, ', images =', result.imageCount);
        if (book.warnings.length > 0) {
          console.info('ImpParser warnings:', book.warnings.join('; '));
        }
        this.bookTitle = book.title;
        this.authorName = book.author;
        this.chapterCount = book.chapterCount;
        this.pageCount = book.outPages;
        this.htmlContent = result.html;
      } catch (e) {
        console.info('openImp failed', String(e));
        this.htmlContent = '<html><body style="padding:24px;color:red">Parse failed: ' +
          ImpApp.escapeHtml(String(e)) + '</body></html>';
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

  /** 信息栏第二行：书籍标题、作者、章节数、页数。 */
  private infoSummary(): string {
    if (this.bookTitle.length === 0) {
      return '书名: —  作者: —  章节: —';
    }
    let s: string = '书名: ' + this.bookTitle;
    if (this.authorName.length > 0) {
      s += '  作者: ' + this.authorName;
    }
    s += '  章节: ' + this.chapterCount;
    if (this.pageCount > 0) {
      s += '  页数: ' + this.pageCount;
    }
    return s;
  }

  // ============================================================
  // UI 布局
  // ============================================================

  build() {
    Column() {
      // 三按钮行
      Row({ space: 4 }) {
        Button('打开IMP文件')
          .fontSize(17)
          .type(ButtonType.Normal)
          .enabled(!this.isLoading)
          .onClick(() => this.chooseDocument())

        Button('东部部落')
          .fontSize(17)
          .type(ButtonType.Normal)
          .enabled(!this.isLoading)
          .layoutWeight(1)
          .onClick(() => this.openImp(this.outDir + '/' + SAMPLE_TEXT_IMP))

        Button('魔法王国')
          .fontSize(17)
          .type(ButtonType.Normal)
          .enabled(!this.isLoading)
          .layoutWeight(1)
          .onClick(() => this.openImp(this.outDir + '/' + SAMPLE_IMAGE_IMP))
      }
      .padding({ left: 4, right: 4, top: 4, bottom: 4 })

      // 信息栏
      Text('文件: ' + (this.filePath.length > 0 ? this.filePath : '未打开'))
        .width('100%')
        .fontSize(14)
        .fontColor('#555555')
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .maxLines(1)
        .padding({ left: 12, right: 12, top: 4 })

      Text(this.infoSummary())
        .width('100%')
        .fontSize(14)
        .fontColor('#888888')
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .maxLines(2)
        .padding({ left: 12, right: 12, top: 2, bottom: 4 })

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
class ImpApp {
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
      '<h2>ImpApp</h2>' +
      '<p>点击上方按钮加载 .imp 电子书。</p>' +
      '<ul>' +
      '<li><b>打开IMP文件</b> - 从存储选择任意 .imp</li>' +
      '<li><b>东部部落</b> - 样例: eastern_standard_tribe.imp (纯文本)</li>' +
      '<li><b>魔法王国</b> - 样例: magic_kingdom_down.imp (含插图)</li>' +
      '</ul>' +
      '<p class="tip">ArkTS native port from EBook::Tools::IMP / Droid IMP Reader</p>' +
      '</body></html>';
  }

  static escapeHtml(s: string): string {
    return s
      .replace(/&/g, '&amp;')
      .replace(/</g, '&lt;')
      .replace(/>/g, '&gt;')
      .replace(/"/g, '&quot;');
  }
}
