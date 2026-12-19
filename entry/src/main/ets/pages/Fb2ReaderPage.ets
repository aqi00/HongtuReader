import { BusinessError } from '@kit.BasicServicesKit';
import { fileIo, picker } from '@kit.CoreFileKit';
import { webview } from '@kit.ArkWeb';
import { common } from '@kit.AbilityKit';
import { Fb2Extractor } from '../fb2/Fb2Extractor';
import { Fb2ToHtml } from '../fb2/Fb2ToHtml';
import { Fb2Title } from '../fb2/Fb2Meta';
import { FileUtil } from '../fb2/FileUtil';
import { Fb3Package, FileUtil as Fb3FileUtil } from '../fb3/Fb3Package';
import { Fb3Extractor } from '../fb3/Fb3Extractor';
import { Fb3ToHtml } from '../fb3/Fb3ToHtml';

/** 内置样例 FB2 / FB3（位于 entry/src/main/resources/resfile 下） */
const SAMPLE_FB2: string = 'example.fb2';
//const SAMPLE_FB2 = 'help_template_en.fb2';
const SAMPLE_FB3: string = 'cvetkova.fb3';

/**
 * ArkUI 主页面 —— FB2 / FB3 阅读器。
 * 布局沿用原 FB2 阅读器：按钮行 + 信息栏 + Web 渲染区。
 */
@Entry
@Component
struct Fb2ReaderPage {

  // ---------- UI 状态 ----------
  @State filePath: string = '';
  @State metaTitle: string = '';
  @State metaAuthor: string = '';
  @State metaGenre: string = '';
  @State isLoading: boolean = false;
  @State showToc: boolean = false;
  @State tocItems: Fb2Title[] = [];
  @State htmlContent: string = Fb2App.buildWelcomeHtml();

  // ---------- Web 控制器 ----------
  private webController: webview.WebviewController = new webview.WebviewController();

  // ---------- 上下文 ----------
  private ctx: common.UIAbilityContext | null = null;
  /** resfile 目录在 resourceDir 下（只读） */
  private sampleDir: string = '';
  /** 解析产物输出目录（可写） */
  private outDir: string = '';

  aboutToAppear(): void {
    try {
      this.ctx = this.getUIContext().getHostContext() as common.UIAbilityContext;
      if (this.ctx) {
        this.sampleDir = this.ctx.resourceDir;
        this.outDir = this.ctx.filesDir + '/fb2';
        FileUtil.ensureDir(this.outDir);
        console.info('Index.sampleDir = ' + this.sampleDir);
        // 样例文件只读，复制一份到沙箱目录后再解析
        this.copySampleFile(SAMPLE_FB2);
        this.copySampleFile(SAMPLE_FB3);
      }
    } catch (e) {
      const err = e as BusinessError;
      console.info('Index.aboutToAppear failed: ' + err.message);
    }
  }

  /** 复制 resfile 样例到沙箱；已存在时先删除，保证复现首次打开行为。 */
  private copySampleFile(name: string): void {
    const src: string = this.sampleDir + '/' + name;
    const dst: string = this.outDir + '/' + name;
    try {
      try {
        fileIo.statSync(dst);
        fileIo.unlinkSync(dst);
      } catch (e) {
        // 目标不存在，直接复制
      }
      fileIo.copyFileSync(src, dst);
    } catch (e) {
      const err = e as BusinessError;
      console.info('Index.copySampleFile failed: ' + name + ' -> ' + err.message);
    }
  }

  /** 文件选择：同时支持 FB2 / FB3。 */
  private chooseDocument(): void {
    const ctx = this.ctx;
    if (ctx === null) {
      return;
    }
    const options = new picker.DocumentSelectOptions();
    options.maxSelectNumber = 1;
    options.fileSuffixFilters = ['.fb2', '.fb3'];
    const documentPicker = new picker.DocumentViewPicker(ctx);
    documentPicker.select(options).then((uris: Array<string>) => {
      if (uris.length === 0) {
        console.info('documentPicker.select: no file selected');
        return;
      }
      const path: string = Fb3FileUtil.plainPath(uris[0]);
      if (path.toLowerCase().endsWith('.fb3')) {
        this.openFb3(path);
      } else {
        this.openFb2(path);
      }
    }).catch((err: BusinessError) => {
      console.info('documentPicker.select failed: ' + err.message);
    });
  }

  /**
   * 渲染 HTML。
   * 不用 loadData：其内部拼 data: URL 时不编码 '#'，HTML 中的 CSS 颜色(#222)或锚点 href="#x"
   * 会被当成 URL fragment 截断，导致白屏。改为写沙箱文件后 file:// 加载。
   */
  private renderHtml(html: string, filePath: string = ''): void {
    const target: string = filePath.length > 0 ? filePath : this.outDir + '/preview.html';
    const file = fileIo.openSync(target,
      fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC);
    try {
      fileIo.writeSync(file.fd, html);
    } finally {
      fileIo.closeSync(file);
    }
    this.webController.loadUrl('file://' + target);
  }

  /** 核心入口：解析 FB2 并渲染。 */
  private openFb2(pathOrUri: string): void {
    if (pathOrUri.length === 0) {
      return;
    }

    this.filePath = FileUtil.fileNameFromPath(pathOrUri);
    this.isLoading = true;
    this.showToc = false;
    this.tocItems = [];
    this.htmlContent = '<html><body style="padding:24px">正在解析 FB2 文件，请稍候...</body></html>';

    setTimeout(() => {
      try {
        // 1. 元数据
        const meta = Fb2Extractor.getBookMetaInformation(pathOrUri);
        this.metaTitle = meta.title.length > 0 ? meta.title : '未知标题';
        this.metaAuthor = meta.author;
        this.metaGenre = meta.genre;

        // 2. 目录
        this.tocItems = Fb2Extractor.getFb2Titles(pathOrUri);

        // 3. 正文转 HTML
        const bodyHtml = Fb2ToHtml.convertBodyToHtml(pathOrUri);
        this.htmlContent = Fb2ToHtml.wrapFullHtml(bodyHtml, this.metaTitle);
      } catch (e) {
        const err = e as BusinessError;
        console.info('openFb2 failed: ' + err.message);
        this.htmlContent = '<html><body style="padding:24px;color:red">解析失败: ' +
          Fb2ToHtml.escapeHtml(err.message) + '</body></html>';
      } finally {
        try {
          this.renderHtml(this.htmlContent);
        } catch (e) {
          const err = e as BusinessError;
          console.info('renderHtml failed: ' + err.message);
        }
        this.isLoading = false;
      }
    }, 50);
  }

  /**
   * 核心入口：解析 FB3 并渲染。
   *
   * FB3 是 OPC/ZIP 包。系统 zlib.decompressFile 要求输入路径以 .zip 结尾，
   * 因此先把 .fb3 复制成沙箱中的临时 .zip，再解压到独立目录。
   */
  private async openFb3(pathOrUri: string): Promise<void> {
    const source: string = Fb3FileUtil.plainPath(pathOrUri);
    if (source.length === 0) {
      return;
    }

    this.filePath = Fb3FileUtil.fileNameFromPath(source);
    this.isLoading = true;
    this.showToc = false;
    this.tocItems = [];
    this.metaTitle = '';
    this.metaAuthor = '';
    this.metaGenre = '';
    this.htmlContent = '<html><body style="padding:24px">正在解析 FB3 文件，请稍候...</body></html>';

    const stamp: string = Date.now().toString();
    const zipPath: string = this.outDir + '/fb3_' + stamp + '.zip';
    const unzipDir: string = this.outDir + '/fb3_' + stamp;
    const previewPath: string = unzipDir + '/preview.html';

    try {
      Fb3FileUtil.ensureDir(unzipDir);
      fileIo.copyFileSync(source, zipPath);

      // 1. 解压并解析 OPC 包
      const pkg = await Fb3Package.unpack(zipPath, unzipDir);

      // 2. 元数据（description.xml + core.xml + 封面）
      const meta = Fb3Extractor.getBookMeta(pkg);
      this.metaTitle = meta.title.length > 0 ? meta.title : '未知标题';
      this.metaAuthor = meta.author;
      this.metaGenre = meta.genre;

      // 3. 目录 + 正文
      this.tocItems = Fb3Extractor.getTitles(pkg);
      const body = Fb3Extractor.bodyRoot(pkg);
      const bodyHtml: string = Fb3ToHtml.convertBody(pkg, body);
      this.htmlContent = Fb3ToHtml.wrapFullHtml(bodyHtml, this.metaTitle, pkg.coverPartName());
    } catch (e) {
      const err = e as BusinessError;
      console.info('openFb3 failed: ' + err.message);
      this.metaTitle = 'FB3 解析失败';
      this.htmlContent = '<html><body style="padding:24px;color:red">解析失败: ' +
        Fb3ToHtml.escapeHtml(err.message) + '</body></html>';
    } finally {
      try {
        this.renderHtml(this.htmlContent, previewPath);
      } catch (e) {
        const err = e as BusinessError;
        console.info('renderHtml failed: ' + err.message);
      }
      this.isLoading = false;
    }
  }

  build() {
    Column() {
      // 按钮行
      Row({space:4}) {
        Button('打开文件')
          .fontSize(16)
          .type(ButtonType.Normal)
          .enabled(!this.isLoading)
          .onClick(() => this.chooseDocument())

        Button('FB2样例')
          .fontSize(16)
          .type(ButtonType.Normal)
          .enabled(!this.isLoading)
          .onClick(() => {
            this.openFb2(this.outDir + '/' + SAMPLE_FB2);
          })

        Button('FB3样例')
          .fontSize(16)
          .type(ButtonType.Normal)
          .enabled(!this.isLoading)
          .onClick(() => {
            this.openFb3(this.outDir + '/' + SAMPLE_FB3);
          })

        Button('目录')
          .fontSize(16)
          .type(ButtonType.Normal).padding({left:8,right:8})
          .enabled(!this.isLoading && this.tocItems.length > 0)
          .layoutWeight(1)
          .onClick(() => {
            this.showToc = !this.showToc;
          })
      }
      .padding({ left: 4, right: 4, top: 4, bottom: 4 })

      // 元信息栏
      if (this.metaTitle.length > 0) {
        Column() {
          Text(this.metaTitle)
            .width('100%')
            .fontSize(18)
            .fontWeight(FontWeight.Bold)
            .fontColor('#222222')
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .margin({ left: 12, right: 12, top: 4 })

          if (this.metaAuthor.length > 0) {
            Text(this.metaAuthor)
              .width('100%')
              .fontSize(16)
              .fontColor('#666666')
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .margin({ left: 12, right: 12, top: 2 })
          }

          if (this.metaGenre.length > 0) {
            Text('类型: ' + this.metaGenre)
              .width('100%')
              .fontSize(16)
              .fontColor('#888888')
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .margin({ left: 12, right: 12, top: 2, bottom: 4 })
          }
        }
        .padding({left:5, right:5})
      }

      // 目录面板
      if (this.showToc && this.tocItems.length > 0) {
        Column() {
          Text('目录（共 ' + this.tocItems.length + ' 节）')
            .width('100%')
            .fontSize(16)
            .fontWeight(FontWeight.Bold)
            .fontColor('#333333')
            .margin({ left: 12, right: 12, top: 8, bottom: 4 })

          List() {
            ForEach(this.tocItems, (item: Fb2Title, index: number) => {
              ListItem() {
                Text('　'.repeat(Math.max(0, item.section - 1)) + item.title)
                  .width('100%')
                  .fontSize(14)
                  .fontColor('#333333')
                  .maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                  .padding({ left: 12, right: 12, top: 5, bottom: 5 })
              }
            }, (item: Fb2Title) => item.raw)
          }
          .width('100%')
          .height(200)
          .divider({ strokeWidth: 0.5, color: '#e0e0e0', startMargin: 12, endMargin: 12 })
        }
        .width('100%')
        .backgroundColor('#fafafa')
        .border({ width: { bottom: 1 }, color: '#e0e0e0' })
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
          // Web 首帧 attach 时立即 loadUrl 会被丢弃，延迟到首帧之后再加载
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
class Fb2App {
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
      '</style></head><body>' +
      '<h2>FB2 / FB3</h2>' +
      '<p>点击上方按钮加载 .fb2 或 .fb3 文件。</p>' +
      '<ul>' +
      '<li><b>打开文件</b> - 从存储选择 .fb2 / .fb3</li>' +
      '<li><b>FB2样例</b> - 内置样例: example.fb2</li>' +
      '<li><b>FB3样例</b> - 内置样例: cvetkova.fb3</li>' +
      '<li><b>目录</b> - 查看书籍章节结构</li>' +
      '</ul>' +
      '</body></html>';
  }
}
