import { BusinessError } from '@ohos.base';
import { picker } from '@kit.CoreFileKit';
import { webview } from '@kit.ArkWeb';
import { common } from '@kit.AbilityKit';
import { LitParser, LitParseResult, LitBook } from '../lit/LitParser';
import { FileUtil } from '../lit/FileUtil';

/** Built-in sample stored in entry/src/main/resources/resfile. */
const SAMPLE_LIT1: string = 'tagore.lit';
const SAMPLE_LIT2: string = 'asimov.lit';
const SAMPLE_LIT3: string = 'butcher.lit';

/**
 * LitApp main page. Layout follows DocxApp/entry/src/main/ets/pages/Index.ets:
 * a button row on top and a Web component rendering the parsed book below.
 */
@Entry
@Component
struct LitReaderPage {
  // ---------- UI state ----------
  @State filePath: string = '';
  @State status: string = '';
  @State isLoading: boolean = false;
  @State baseUrl: string = '';
  @State htmlContent: string = LitApp.buildWelcomeHtml();

  private webController: webview.WebviewController = new webview.WebviewController();
  private ctx: common.UIAbilityContext | null = null;
  private sampleDir: string = '';
  private imagesDir: string = '';

  aboutToAppear(): void {
    try {
      this.ctx = this.getUIContext().getHostContext() as common.UIAbilityContext;
      if (this.ctx !== null) {
        // resfile is read-only; bytes are read directly from resourceDir.
        this.sampleDir = this.ctx.resourceDir;
        this.imagesDir = this.ctx.cacheDir + '/lit_images';
        this.baseUrl = 'file://' + this.imagesDir;
        FileUtil.ensureDir(this.imagesDir);
      }
    } catch (e) {
      console.info('Index.aboutToAppear failed ' + String(e));
    }
  }

  /** 统一加载 HTML，避免 Web 控制器回调与解析完成时的加载时机冲突。 */
  private loadHtml(html: string): void {
    try {
      this.webController.loadData(html, 'text/html', 'utf-8', this.baseUrl);
    } catch (e) {
      console.info('loadData failed ' + String(e));
    }
  }

  // ---------- pick a .lit file ----------
  private chooseDocument(): void {
    if (this.ctx === null) {
      return;
    }
    const options = new picker.DocumentSelectOptions();
    options.maxSelectNumber = 1;
    options.fileSuffixFilters = ['.lit'];
    const view = new picker.DocumentViewPicker(this.ctx);
    view.select(options).then((uris: Array<string>) => {
      if (uris.length === 0) {
        return;
      }
      this.openSample(uris[0]);
    }).catch((err: BusinessError) => {
      this.status = '文件选择失败: ' + JSON.stringify(err);
    });
  }

  // ---------- parse and render ----------
  private openSample(pathOrUri: string): void {
    if (pathOrUri.length === 0) {
      return;
    }
    this.filePath = LitApp.fileNameFromPath(pathOrUri);
    this.status = '正在解析…';
    this.isLoading = true;
    this.htmlContent = LitApp.buildMessageHtml('正在解析 LIT 文件…', false);

    setTimeout(async () => {
      try {
        const bytes: Uint8Array = FileUtil.readBytes(pathOrUri);
        const result: LitParseResult = LitParser.parse(bytes);
        if (!result.success || result.book === null) {
          this.status = '解析失败: ' + result.error;
          this.htmlContent = LitApp.buildMessageHtml('解析失败：<br/>' + LitApp.escapeHtml(result.error), true);
        } else {
          const book: LitBook = result.book;
          // Extract images into the sandbox so the Web component can load them.
          book.images.forEach((data: Uint8Array, name: string) => {
            try {
              FileUtil.writeBytes(this.imagesDir + '/' + LitApp.safeName(name), data);
            } catch (e) {
              console.info('write image failed: ' + name + ' ' + String(e));
            }
          });
          this.status = book.title + ' | ' + book.author + ' | ' +
            book.chapters.length + ' sections | ' + book.images.size + ' images';
          this.htmlContent = LitApp.buildBookHtml(book, this.imagesDir);
        }
      } catch (e) {
        this.status = '错误: ' + String(e);
        this.htmlContent = LitApp.buildMessageHtml('错误：<br/>' + LitApp.escapeHtml(String(e)), true);
      } finally {
        this.loadHtml(this.htmlContent);
        this.isLoading = false;
      }
    }, 50);
  }

  build() {
    Column() {
      Row({space:4}) {
        Button('打开LIT文件')
          .fontSize(16).padding({left:8,right:8})
          .type(ButtonType.Normal)
          .enabled(!this.isLoading)
          .onClick(() => this.chooseDocument())

        Button('泰戈尔')
          .fontSize(16)
          .type(ButtonType.Normal)
          .enabled(!this.isLoading)
          .onClick(() => this.openSample(this.sampleDir + '/' + SAMPLE_LIT1))

        Button('阿西莫夫')
          .fontSize(16)
          .type(ButtonType.Normal)
          .enabled(!this.isLoading)
          .onClick(() => this.openSample(this.sampleDir + '/' + SAMPLE_LIT2))

        Button('布彻')
          .fontSize(16).padding({left:8,right:8})
          .type(ButtonType.Normal)
          .enabled(!this.isLoading)
          .layoutWeight(1)
          .onClick(() => this.openSample(this.sampleDir + '/' + SAMPLE_LIT3))
      }
      .padding({ left: 4, right: 4, top: 4, bottom: 4 })

      Text(this.filePath.length > 0 ? this.filePath + ' · ' + this.status : this.status)
        .width('100%')
        .fontSize(14)
        .fontColor('#666666')
        .padding({ left: 12, right: 12, top: 2, bottom: 2 })

      Web({ src: '', controller: this.webController })
        .width('100%')
        .layoutWeight(1)
        .margin({ bottom: 10 })
        .javaScriptAccess(true)
        .domStorageAccess(true)
        .zoomAccess(true)
        .fileAccess(true)
        .cacheMode(CacheMode.None)
        .onAppear(() => {
          setTimeout(() => this.loadHtml(this.htmlContent), 120);
        })
        .onControllerAttached(() => {
          setTimeout(() => this.loadHtml(this.htmlContent), 80);
        })
    }
    .width('100%')
    .height('100%')
  }
}

/** HTML building helpers (kept outside the component, as in DocxApp). */
class LitApp {
  static buildWelcomeHtml(): string {
    // 根据 WebView 实际宽度自动缩放字号，避免在模拟器上显示过小
    return '<!DOCTYPE html><html><head><meta charset="utf-8">' +
      '<meta name="viewport" content="width=device-width,initial-scale=1">' +
      '<script>(function(){var w=window.innerWidth||360;' +
      'var s=Math.max(17,Math.min(24,w*0.045));' +
      'document.documentElement.style.fontSize=s+"px";})();</script>' +
      '<style>' +
      'body{margin:0;padding:24px;font-family:sans-serif;color:#555;line-height:1.7;font-size:1rem}' +
      'h2{color:#333;font-size:1.55rem;margin:0 0 0.6rem}' +
      'p{margin:0.6rem 0}li{margin:0.35rem 0}' +
      '.note{margin-top:1.5rem;font-size:0.82rem;color:#888}' +
      '</style></head><body>' +
      '<h2>LitApp - LIT Reader</h2>' +
      '<p>点击上方按钮打开 Microsoft Reader .lit 电子书。</p>' +
      '<ul>' +
      '<li><b>打开文件</b> - 从存储中选择任意 .lit 文件</li>' +
      '<li><b>泰戈尔 / 阿西莫夫</b> - 内置样例 LIT 电子书</li>' +
      '</ul>' +
      '<p class="note">ArkTS native port of calibre LIT parser</p>' +
      '</body></html>';
  }

  static buildMessageHtml(message: string, isError: boolean): string {
    const color: string = isError ? '#c62828' : '#555555';
    return '<!DOCTYPE html><html><head><meta charset="utf-8"></head>' +
      '<body style="font-family:sans-serif;padding:24px;color:' + color + ';line-height:1.7">' +
      message + '</body></html>';
  }

  static buildBookHtml(book: LitBook, imagesDir: string): string {
    let body: string = '<div class="meta"><h1>' + LitApp.escapeHtml(book.title) + '</h1>' +
      '<p>作者：' + LitApp.escapeHtml(book.author) + '　语言：' + LitApp.escapeHtml(book.language) + '</p></div>';
    for (let i = 0; i < book.chapters.length; i++) {
      const chapter = book.chapters[i];
      let html = LitApp.rewriteImages(chapter.html, imagesDir, book.images);
      body += '<div class="chapter" id="ch' + i + '">' + html + '</div>';
    }
    return '<!DOCTYPE html><html><head><meta charset="utf-8">' +
      '<meta name="viewport" content="width=device-width,initial-scale=1">' +
      '<style>' +
      'body{font-family:"Times New Roman",sans-serif;line-height:1.7;padding:16px;color:#222;background:#fff}' +
      'img{max-width:100%;height:auto}' +
      'p{margin:0 0 1em 0}' +
      '.meta{border-bottom:1px solid #ddd;margin-bottom:16px;padding-bottom:12px}' +
      '.meta h1{font-size:24px;margin:4px 0}' +
      '.chapter{margin-bottom:32px}' +
      '</style></head><body>' + body + '</body></html>';
  }

  /** Point <img src="..."> at the extracted files in the sandbox. */
  static rewriteImages(html: string, imagesDir: string,
    images: Map<string, Uint8Array>): string {
    return html.replace(/src=(["'])([^"']+)\1/g,
      (full: string, quote: string, src: string): string => {
        const clean: string = src.replace(/\\/g, '/');
        const base: string = LitApp.fileNameFromPath(clean);
        if (images.has(base) || images.has(clean)) {
          return 'src=' + quote + 'file://' + imagesDir + '/' +
            LitApp.safeName(base) + quote;
        }
        return full;
      });
  }

  static escapeHtml(text: string): string {
    return text.replace(/&/g, '&amp;').replace(/</g, '&lt;')
      .replace(/>/g, '&gt;').replace(/"/g, '&quot;');
  }

  static safeName(name: string): string {
    return name.replace(/[^A-Za-z0-9._-]/g, '_');
  }

  static fileNameFromPath(path: string): string {
    const idx: number = Math.max(path.lastIndexOf('/'), path.lastIndexOf('\\'));
    return idx >= 0 ? path.substring(idx + 1) : path;
  }
}
