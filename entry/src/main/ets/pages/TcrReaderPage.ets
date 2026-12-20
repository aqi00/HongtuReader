import { BusinessError } from '@ohos.base';
import { fileIo } from '@kit.CoreFileKit';
import { picker } from '@kit.CoreFileKit';
import { webview } from '@kit.ArkWeb';
import { common } from '@kit.AbilityKit';
import { TcrParser } from '../tcr/TcrParser';
import { TcrParseResult } from '../tcr/TcrTypes';
import { TcrFileUtil } from '../tcr/TcrFileUtil';

/** 内置样例：resfile/ricetea.tcr */
const SAMPLE_TCR1 = 'ricetea.tcr';
const SAMPLE_TCR2 = 'magicdown.tcr';

/**
 * ArkUI 主页面 —— 布局参考 DocxApp/entry/src/main/ets/pages/Index.ets。
 */
@Entry
@Component
struct TcrReaderPage {

  // ---------- UI 状态 ----------
  @State filePath: string = '';
  @State fileInfo: string = '请选择 TCR 文件或内置样例';
  @State isLoading: boolean = false;
  @State htmlContent: string = TcrApp.buildWelcomeHtml();

  // ---------- Web 控制器 ----------
  private webController: webview.WebviewController = new webview.WebviewController();

  // ---------- 上下文与目录 ----------
  private ctx: common.UIAbilityContext | null = null;
  private sampleDir: string = '';
  private pickerDir: string = '';
  private outDir: string = '';

  aboutToAppear(): void {
    try {
      this.ctx = this.getUIContext().getHostContext() as common.UIAbilityContext;
      if (this.ctx) {
        // resfile 位于 resourceDir 下，只读，可直接 fileIo 打开
        this.sampleDir = this.ctx.resourceDir;
        this.pickerDir = this.ctx.cacheDir + '/tcr_picker';
        this.outDir = this.ctx.filesDir + '/tcr';
        TcrFileUtil.ensureDir(this.pickerDir);
        TcrFileUtil.ensureDir(this.outDir);
      }
    } catch (e) {
      console.info('Index.aboutToAppear failed', String(e));
    }
  }

  /**
   * 渲染 HTML：写入沙箱文件后用 file:// 加载。
   * 与 DocxApp 一致，避免 loadData 拼接 data: URL 时 '#' 被当作 fragment 截断。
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
  // 文件选择
  // ============================================================
  private chooseDocument(): void {
    if (!this.ctx) {
      return;
    }
    const options = new picker.DocumentSelectOptions();
    options.maxSelectNumber = 1;
    options.fileSuffixFilters = ['.tcr'];
    const pv = new picker.DocumentViewPicker(this.ctx);
    pv.select(options).then((uris: Array<string>) => {
      if (uris.length === 0) {
        return;
      }
      const uri: string = uris[0];
      try {
        // picker 返回的 URI 先复制到沙箱，避免 Web/文件接口权限差异
        const name: string = TcrFileUtil.fileName(uri);
        const target: string = this.pickerDir + '/' + TcrApp.safeName(name);
        TcrFileUtil.writeBytes(target, TcrFileUtil.readBytes(uri));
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
    this.filePath = TcrFileUtil.fileName(pathOrUri);
    this.fileInfo = '正在解析 TCR…';
    this.isLoading = true;
    this.htmlContent = '<html><body style="padding:24px">正在解析 TCR，请稍候…</body></html>';

    setTimeout(async () => {
      let html: string = this.htmlContent;
      try {
        const result: TcrParseResult = await TcrParser.parseFile(pathOrUri);
        if (result.success) {
          this.fileInfo = result.encoding + ' · ' + result.textSize + ' 字节正文'
            + (result.title.length > 0 ? ' · ' + result.title : '');
          html = result.html;
        } else {
          this.fileInfo = '解析失败';
          html = TcrApp.errorHtml(result.error);
        }
      } catch (e) {
        this.fileInfo = '解析异常';
        html = TcrApp.errorHtml(String(e));
      } finally {
        this.htmlContent = html;
        this.renderHtml(this.htmlContent);
        this.isLoading = false;
      }
    }, 50);
  }

  // ============================================================
  // UI 布局
  // ============================================================
  build() {
    Column() {
      Row({ space: 4 }) {
        Button('打开TCR文件')
          .fontSize(17)
          .type(ButtonType.Normal)
          .enabled(!this.isLoading)
          .onClick(() => this.chooseDocument())

        Button('米茶')
          .fontSize(17)
          .type(ButtonType.Normal)
          .enabled(!this.isLoading)
          .layoutWeight(1)
          .onClick(() => this.openSample(this.sampleDir + '/' + SAMPLE_TCR1))

        Button('魔境沉沦')
          .fontSize(17)
          .type(ButtonType.Normal)
          .enabled(!this.isLoading)
          .layoutWeight(1)
          .onClick(() => this.openSample(this.sampleDir + '/' + SAMPLE_TCR2))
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

/** 页面辅助方法。 */
class TcrApp {

  static buildWelcomeHtml(): string {
    return '<!DOCTYPE html><html><head>'
      + '<meta name="viewport" content="width=device-width,initial-scale=1,maximum-scale=3">'
      + '<style>'
      + 'html{-webkit-text-size-adjust:100%}'
      + 'body{margin:0;padding:clamp(12px,4vw,28px);font-family:sans-serif;'
      + 'color:#555;font-size:clamp(18px,4.6vw,30px);line-height:1.55}'
      + 'h2{font-size:clamp(24px,6.5vw,42px);color:#222;margin:0 0 .6em}'
      + 'p{margin:.5em 0}'
      + 'ul{margin:.6em 0;padding-left:1.4em}'
      + 'li{margin:.35em 0}'
      + 'b{color:#222}'
      + '.tip{margin-top:1.4em;font-size:clamp(13px,3.2vw,18px);color:#888}'
      + '</style></head><body>'
      + '<h2>TcrApp</h2>'
      + '<p>点击上方按钮打开 .tcr 文件。</p>'
      + '<ul>'
      + '<li><b>打开文件</b> - 从存储选择 .tcr 文件</li>'
      + '<li><b>内置样例</b> - ricetea.tcr（8-Bit 文本压缩）</li>'
      + '</ul>'
      + '<p class="tip">ArkTS native port from calibre TCR decompressor</p>'
      + '</body></html>';
  }

  static errorHtml(message: string): string {
    return '<!DOCTYPE html><html><head><meta charset="utf-8"></head>'
      + '<body style="padding:24px;font-family:sans-serif;">'
      + '<h2 style="color:#c62828">解析失败</h2>'
      + '<pre style="white-space:pre-wrap;color:#c62828">'
      + TcrApp.escape(message)
      + '</pre></body></html>';
  }

  static escape(text: string): string {
    return text.replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;');
  }

  static safeName(name: string): string {
    return name.replace(/[^A-Za-z0-9._-]/g, '_');
  }
}
