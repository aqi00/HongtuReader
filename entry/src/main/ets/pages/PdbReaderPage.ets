import { BusinessError } from '@ohos.base';
import { picker } from '@kit.CoreFileKit';
import { webview } from '@kit.ArkWeb';
import { common } from '@kit.AbilityKit';
import { PdbParser } from '../pdb/PdbParser';
import { PdbParseResult, PdbImage } from '../pdb/PdbTypes';
import { PdbFileUtil } from '../pdb/PdbFileUtil';

/** 内置样例：resfile/tagore.pdb（eReader 格式，zlib 压缩，PML 文本） */
const SAMPLE_PDB1 = 'tagore.pdb';
const SAMPLE_PDB2 = 'asimov.pdb';
const SAMPLE_PDB3 = 'butcher.pdb';

/**
 * ArkUI 主页面 —— 布局参考 DocxApp/entry/src/main/ets/pages/Index.ets。
 */
@Entry
@Component
struct PdbReaderPage {

  // ---------- UI 状态 ----------
  @State filePath: string = '';
  @State fileInfo: string = '请选择 PDB 文件或内置样例';
  @State isLoading: boolean = false;
  @State htmlContent: string = PdbApp.buildWelcomeHtml();

  // ---------- Web 控制器 ----------
  private webController: webview.WebviewController = new webview.WebviewController();

  // ---------- 上下文与目录 ----------
  private ctx: common.UIAbilityContext | null = null;
  private sampleDir: string = '';
  private pickerDir: string = '';
  private imagesDir: string = '';
  private baseUrl: string = '';

  aboutToAppear(): void {
    try {
      this.ctx = this.getUIContext().getHostContext() as common.UIAbilityContext;
      if (this.ctx) {
        this.sampleDir = this.ctx.resourceDir;
        this.pickerDir = this.ctx.cacheDir + '/pdb_picker';
        this.imagesDir = this.ctx.cacheDir + '/pdb_images';
        PdbFileUtil.ensureDir(this.pickerDir);
        PdbFileUtil.ensureDir(this.imagesDir);
        this.baseUrl = 'file://' + this.imagesDir;
      }
    } catch (e) {
      console.info('Index.aboutToAppear failed', String(e));
    }
  }

  /** 统一加载 HTML，避免 Web 控制器回调与解析完成时的加载时机冲突。 */
  private loadHtml(html: string): void {
    try {
      this.webController.loadData(html, 'text/html', 'utf-8', this.baseUrl);
    } catch (e) {
      console.info('Index.loadData failed ' + String(e));
    }
  }

  // ============================================================
  // 文件选择
  // ============================================================
  private chooseDocument(): void {
    if (!this.ctx) {
      return;
    }
    const options = new picker.DocumentSelectOptions();
    options.maxSelectNumber = 1;
    options.fileSuffixFilters = ['.pdb'];
    const pv = new picker.DocumentViewPicker(this.ctx);
    pv.select(options).then((uris: Array<string>) => {
      if (uris.length === 0) {
        return;
      }
      const uri: string = uris[0];
      try {
        // picker 返回的 URI 先复制到沙箱，避免 Web/文件接口权限差异
        const name: string = PdbFileUtil.fileName(uri);
        const target: string = this.pickerDir + '/' + PdbApp.safeName(name);
        PdbFileUtil.writeBytes(target, PdbFileUtil.readBytes(uri));
        this.openSample(target);
      } catch (e) {
        console.info('Index.copy picked file failed', String(e));
        this.openSample(uri);
      }
    }).catch((err: BusinessError) => {
      console.info('documentPicker.select failed', JSON.stringify(err));
    });
  }

  // ============================================================
  // 核心解析入口
  // ============================================================
  private openSample(pathOrUri: string): void {
    if (!pathOrUri) {
      return;
    }
    this.filePath = PdbFileUtil.fileName(pathOrUri);
    this.fileInfo = '正在解析…';
    this.isLoading = true;
    this.htmlContent = '<html><body style="padding:24px">正在解析 PDB，请稍候…</body></html>';

    setTimeout(async () => {
      let html: string = this.htmlContent;
      try {
        const result: PdbParseResult = await PdbParser.parseFile(pathOrUri);
        if (result.success) {
          this.writeImages(result.images);
          this.fileInfo = result.formatName + ' · ' + result.recordCount + ' 条记录'
            + (result.title.length > 0 ? ' · ' + result.title : '');
          html = result.html;
        } else {
          this.fileInfo = '解析失败';
          html = PdbApp.errorHtml(result.error);
        }
      } catch (e) {
        this.fileInfo = '解析异常';
        html = PdbApp.errorHtml(String(e));
      } finally {
        this.htmlContent = html;
        this.loadHtml(html);
        this.isLoading = false;
      }
    }, 50);
  }

  /** 把 PDB 中的图片写入可写沙箱，供 WebView 通过 file:// 加载。 */
  private writeImages(images: Array<PdbImage>): void {
    if (images.length === 0) {
      return;
    }
    PdbFileUtil.ensureDir(this.imagesDir);
    for (let i: number = 0; i < images.length; i++) {
      const image: PdbImage = images[i];
      try {
        PdbFileUtil.writeBytes(this.imagesDir + '/' + PdbApp.safeName(image.name), image.data);
      } catch (e) {
        console.info('Index.writeImage failed', image.name, String(e));
      }
    }
  }

  // ============================================================
  // UI 布局
  // ============================================================
  build() {
    Column() {
      Row({space:4}) {
        Button('打开PDB文件')
          .fontSize(16).padding({left:8,right:8})
          .type(ButtonType.Normal)
          .enabled(!this.isLoading)
          .onClick(() => this.chooseDocument())

        Button('泰戈尔')
          .fontSize(16)
          .type(ButtonType.Normal)
          .enabled(!this.isLoading)
          .onClick(() => this.openSample(this.sampleDir + '/' + SAMPLE_PDB1))

        Button('阿西莫夫')
          .fontSize(16)
          .type(ButtonType.Normal)
          .enabled(!this.isLoading)
          .onClick(() => this.openSample(this.sampleDir + '/' +  SAMPLE_PDB2))

        Button('布彻')
          .fontSize(16).padding({left:8,right:8})
          .type(ButtonType.Normal)
          .enabled(!this.isLoading)
          .layoutWeight(1)
          .onClick(() => this.openSample(this.sampleDir + '/' +  SAMPLE_PDB3))
      }
      .padding({ left: 4, right: 4, top: 4, bottom: 4 })

      Text(this.filePath)
        .width('100%')
        .fontSize(14)
        .fontColor('#555555')
        .padding({ left: 12, right: 12, top: 4 })

      Text(this.fileInfo)
        .width('100%')
        .fontSize(14)
        .fontColor('#888888')
        .padding({ left: 12, right: 12, top: 2, bottom: 6 })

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
          // 某些模拟器上控制器回调早于布局完成，延迟一帧确保欢迎页可见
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

/** 页面辅助方法。 */
class PdbApp {

  static buildWelcomeHtml(): string {
    // 根据 WebView 实际宽度自动缩放字号，避免在模拟器上显示过小
    return '<!DOCTYPE html><html><head><meta charset="utf-8">'
      + '<meta name="viewport" content="width=device-width,initial-scale=1">'
      + '<script>(function(){var w=window.innerWidth||360;'
      + 'var s=Math.max(17,Math.min(24,w*0.045));'
      + 'document.documentElement.style.fontSize=s+"px";})();</script>'
      + '<style>'
      + 'body{margin:0;padding:24px;font-family:sans-serif;color:#555;line-height:1.7;font-size:1rem}'
      + 'h2{color:#333;font-size:1.55rem;margin:0 0 0.6rem}'
      + 'p{margin:0.6rem 0}li{margin:0.35rem 0}'
      + '.note{margin-top:1.5rem;font-size:0.82rem;color:#888}'
      + '</style></head><body>'
      + '<h2>PdbApp</h2>'
      + '<p>点击上方按钮打开 PDB 文件。</p>'
      + '<ul>'
      + '<li><b>打开文件</b> - 从存储选择 .pdb 文件</li>'
      + '<li><b>泰戈尔 / 阿西莫夫</b> - 内置样例 PDB</li>'
      + '</ul>'
      + '<p class="note">ArkTS 移植自 calibre 的 PDB 解析实现</p>'
      + '</body></html>';
  }

  static errorHtml(message: string): string {
    return '<!DOCTYPE html><html><head><meta charset="utf-8"></head>'
      + '<body style="padding:24px;font-family:sans-serif;">'
      + '<h2 style="color:#c62828">解析失败</h2>'
      + '<pre style="white-space:pre-wrap;color:#c62828">'
      + PdbApp.escape(message)
      + '</pre></body></html>';
  }

  static escape(text: string): string {
    return text.replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;');
  }

  static safeName(name: string): string {
    return name.replace(/[^A-Za-z0-9._-]/g, '_');
  }
}
