import { BusinessError } from '@ohos.base';
import { fileIo, picker } from '@kit.CoreFileKit';
import { webview } from '@kit.ArkWeb';
import { common } from '@kit.AbilityKit';
import { RbParser, RbParseResult } from '../rb/RbParser';
import { FileUtil } from '../rb/FileUtil';

/** 内置样例：Rocket eBook（位于 resfile 目录，只读） */
const SAMPLE_RB1 = 'eastern_standard_tribe.rb';
const SAMPLE_RB2 = 'magic_kingdom_down.rb';

/**
 * ArkUI 主页面 —— RB (Rocket eBook) 阅读器。
 * 布局参考 DocxApp 的 Index.ets。
 */
@Entry
@Component
struct RbReaderPage {

  // ---------- UI 状态 ----------
  @State filePath: string = '';
  @State bookInfo: string = '';
  @State isLoading: boolean = false;
  @State htmlContent: string = RbApp.buildWelcomeHtml();

  // ---------- Web 控制器 ----------
  private webController: webview.WebviewController = new webview.WebviewController();

  // ---------- 上下文与目录 ----------
  private ctx: common.UIAbilityContext | null = null;
  private sampleDir: string = '';
  private outDir: string = '';
  private imagesDir: string = '';

  aboutToAppear(): void {
    try {
      this.ctx = this.getUIContext().getHostContext() as common.UIAbilityContext;
      if (this.ctx) {
        // resfile 目录在 resourceDir 下，只读，可直接读取
        this.sampleDir = this.ctx.resourceDir;
        this.outDir = this.ctx.filesDir + '/rb';
        // 图片放在 preview.html 的同级 images/ 目录，使用相对路径加载更可靠
        this.imagesDir = this.outDir + '/images';
        FileUtil.ensureDir(this.outDir);
        FileUtil.ensureDir(this.imagesDir);
        console.info('Index.sampleDir =', this.sampleDir);
      }
    } catch (e) {
      console.info('Index.aboutToAppear failed', String(e));
    }
  }

  // ============================================================
  // 文件选择
  // ============================================================
  private chooseDocument(): void {
    if (!this.ctx) return;
    const options = new picker.DocumentSelectOptions();
    options.maxSelectNumber = 1;
    options.fileSuffixFilters = ['.rb'];
    const pv = new picker.DocumentViewPicker(this.ctx);
    pv.select(options).then((uris: Array<string>) => {
      if (uris.length === 0) {
        console.info('documentPicker.select 请选择文件');
        return;
      }
      console.info('documentPicker.select ok', uris);
      this.openRb(uris[0]);
    }).catch((err: BusinessError) => {
      console.info('documentPicker.select failed', JSON.stringify(err));
    });
  }

  /** 渲染 HTML：写入沙箱文件后用 file:// 加载（避免 loadData 的 '#' 截断问题）。 */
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
  private openRb(pathOrUri: string): void {
    if (!pathOrUri) return;

    this.filePath = RbApp.fileNameFromPath(pathOrUri);
    this.bookInfo = '';
    this.isLoading = true;
    this.htmlContent = '<html><body style="padding:24px">Parsing RB, please wait...</body></html>';

    setTimeout(async () => {
      try {
        let rbPath = pathOrUri;

        // picker 返回的 content:// URI 先拷贝到可写沙箱
        if (pathOrUri.startsWith('content://')) {
          const copyPath = this.outDir + '/' + this.filePath;
          try {
            const src = fileIo.openSync(pathOrUri, fileIo.OpenMode.READ_ONLY);
            try {
              const dst = fileIo.openSync(copyPath,
                fileIo.OpenMode.CREATE | fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.TRUNC);
              try {
                const buf = new ArrayBuffer(64 * 1024);
                let len = 0;
                while ((len = fileIo.readSync(src.fd, buf)) > 0) {
                  fileIo.writeSync(dst.fd, buf, { length: len });
                }
              } finally {
                fileIo.closeSync(dst);
              }
            } finally {
              fileIo.closeSync(src);
            }
            rbPath = copyPath;
          } catch (e) {
            console.info('copy uri failed', String(e));
          }
        }

        // 清空旧图片目录
        RbApp.clearDir(this.imagesDir);
        FileUtil.ensureDir(this.imagesDir);

        const result: RbParseResult = await RbParser.convertToHtml(rbPath, this.imagesDir);
        if (!result.success) {
          this.htmlContent = '<html><body style="padding:24px;color:red">Parse failed: ' +
            result.error + '</body></html>';
        } else {
          this.bookInfo = (result.title ? result.title : 'Untitled') +
            (result.author ? ' — ' + result.author : '') +
            '  (' + result.pageCount + ' pages, ' + result.imageCount + ' images)';
          this.htmlContent = RbApp.wrapHtml(result.html);
        }
      } catch (e) {
        console.info('openRb failed', String(e));
        this.htmlContent = '<html><body style="padding:24px;color:red">Error: ' + String(e) + '</body></html>';
      } finally {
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
      Row({space:4}) {
        Button('打开RB文件')
          .fontSize(17)
          .type(ButtonType.Normal)
          .enabled(!this.isLoading)
          .onClick(() => this.chooseDocument())

        Button('东部部落')
          .fontSize(17)
          .type(ButtonType.Normal)
          .enabled(!this.isLoading)
          .layoutWeight(1)
          .onClick(() => this.openRb(this.sampleDir + '/' + SAMPLE_RB1))

        Button('魔法王国')
          .fontSize(17)
          .type(ButtonType.Normal)
          .enabled(!this.isLoading)
          .layoutWeight(1)
          .onClick(() => this.openRb(this.sampleDir + '/' + SAMPLE_RB2))
      }
      .padding({ left: 4, right: 4, top: 4, bottom: 4 })

      // 信息栏
      if (this.bookInfo.length > 0) {
        Text(this.bookInfo)
          .width('100%')
          .fontSize(14)
          .fontColor('#555555')
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .padding({ left: 12, right: 12, top: 4, bottom: 4 })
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
          setTimeout(() => {
            this.renderHtml(this.htmlContent);
          }, 200);
        })
        .onPageEnd(() => {
          // 两本书共用同一个 preview.html 路径，加载新书时重置滚动位置到页首
          try {
            this.webController.scrollTo(0, 0);
          } catch (_e) { /* ignore */ }
        })
    }
    .width('100%')
    .height('100%')
  }
}

/** 工具辅助类。 */
class RbApp {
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
      '<h2>RbApp</h2>' +
      '<p>点击上方按钮打开 .rb 文件（Rocket eBook 格式）。</p>' +
      '<ul>' +
      '<li><b>打开文件</b> - 从存储选择任意 .rb</li>' +
      '<li><b>东部部落</b> - 样例: eastern_standard_tribe.rb</li>' +
      '<li><b>魔法王国</b> - 样例: magic_kingdom_down.rb</li>' +
      '</ul>' +
      '<p class="tip">RB parser ported from calibre · ArkTS native</p>' +
      '</body></html>';
  }

  static wrapHtml(bodyHtml: string): string {
    return '<!DOCTYPE html><html><head>' +
      '<meta charset="utf-8">' +
      '<meta name="viewport" content="width=device-width,initial-scale=1">' +
      '<style>' +
      'body{font-family:sans-serif;line-height:1.8;padding:16px;color:#222;background:#fff;' +
      'font-size:clamp(16px,4vw,22px)}' +
      'img{max-width:100%;height:auto}' +
      'p{margin:0 0 1em 0}' +
      'h1,h2,h3,h4,h5,h6{margin:0.5em 0}' +
      '.rb-page{margin-bottom:2em;padding-bottom:1.5em;border-bottom:1px solid #eee}' +
      '.rb-page:last-child{border-bottom:none}' +
      '</style></head><body>' +
      bodyHtml +
      '</body></html>';
  }

  static fileNameFromPath(p: string): string {
    const idx = Math.max(p.lastIndexOf('/'), p.lastIndexOf('\\'));
    return idx >= 0 ? p.substring(idx + 1) : p;
  }

  /** 清空目录内所有文件（保留目录本身）。 */
  static clearDir(dir: string): void {
    try {
      if (!FileUtil.exists(dir)) return;
      const items: string[] = fileIo.listFileSync(dir);
      for (const item of items) {
        try {
          fileIo.unlinkSync(dir + '/' + item);
        } catch (_e) { /* ignore */ }
      }
    } catch (_e) { /* ignore */ }
  }
}
