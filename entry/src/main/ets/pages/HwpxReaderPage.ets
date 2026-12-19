import { BusinessError } from '@ohos.base';
import { fileIo, picker } from '@kit.CoreFileKit';
import { webview } from '@kit.ArkWeb';
import { common } from '@kit.AbilityKit';
import { HwpxParser, HwpxParseResult } from '../hwpx/HwpxParser';
import { FileUtil } from '../hwpx/FileUtil';
import { KoZhTranslator } from '../hwpx/KoZhTranslator';

/** 内置样例：韩文 HWPX 文档 */
const SAMPLE_HWPX = 'korea.hwpx';

/**
 * ArkUI 主页面 —— 布局参考 DocxApp/entry/src/main/ets/pages/Index.ets。
 * 顶部按钮行（打开文件 / 内置样例）+ 下方 Web 渲染区。
 */
@Entry
@Component
struct HwpxReaderPage {

  // ---------- UI 状态 ----------
  @State filePath: string = '';
  @State language: string = '';
  @State titleText: string = '';
  @State imageCount: number = 0;
  @State isLoading: boolean = false;
  @State baseUrl: string = '';
  @State htmlContent: string = HwpxApp.buildWelcomeHtml();
  /** Web 组件初始加载地址（欢迎页 file://），在 aboutToAppear 中生成。 */
  @State webSrc: string = '';
  /** "中文"复选框：默认不勾选（显示韩语原文）；勾选后正文翻译为中文。 */
  @State translateZh: boolean = false;

  /** 当前已打开的文档路径/URI，供切换"中文"复选框时重新解析使用。 */
  private currentPath: string = '';
  /** 欢迎页落盘路径（file:// 加载，避免 data: 页面初始化阶段空白）。 */
  private welcomePath: string = '';

  // ---------- Web 控制器 ----------
  private webController: webview.WebviewController = new webview.WebviewController();

  // ---------- 上下文（aboutToAppear 里拿到后设置） ----------
  private ctx: common.UIAbilityContext | null = null;
  /** 样例 hwpx 所在目录（resfile 只读，直接用 fileIo 读，无需拷贝到沙箱） */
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
        this.outDir = this.ctx.filesDir + '/hwpx';
        this.imagesDir = this.ctx.cacheDir + '/hwpx_images';
        FileUtil.ensureDir(this.pickerDir);
        FileUtil.ensureDir(this.outDir);
        FileUtil.ensureDir(this.imagesDir);
        console.info('Index.sampleDir =', this.sampleDir);

        // 欢迎页写成真实文件，Web 用 file:// 加载。
        // 之前用 loadData(data:) 加载欢迎页，模拟器初始化阶段 data: 页面会显示空白。
        try {
          this.welcomePath = this.outDir + '/welcome.html';
          FileUtil.writeText(this.welcomePath, HwpxApp.buildWelcomeHtml());
          this.webSrc = 'file://' + this.welcomePath;
          console.info('Index.welcome ready', this.webSrc);
        } catch (e) {
          console.info('Index.welcome write failed', String(e));
        }

        // 样例是 resfile 只读资源，读取字节后写入可写沙箱，再交给解析器（解压写临时目录）。
        // 注意：不能用 fileIo.copyFileSync(resourceDir + '/' + name)，
        // resourceDir 指向 el1/bundle 下的只读挂载，copyFileSync 在模拟器上会静默失败。
        this.prepareSample();
      }
    } catch (e) {
      console.info('Index.aboutToAppear failed', String(e));
    }
  }

  /**
   * 把 resfile 中的样例写入可写沙箱 filesDir。
   * 优先用 resourceManager.getRawFileContentSync（官方 resfile API），
   * 失败时回退到 resourceDir + copyFileSync。
   */
  private prepareSample(): void {
    if (!this.ctx) return;
    const dst: string = this.outDir + '/' + SAMPLE_HWPX;
    try {
      if (FileUtil.exists(dst) && fileIo.statSync(dst).size > 0) {
        console.info('Index.prepareSample already exists, size=', fileIo.statSync(dst).size);
        return;
      }
    } catch (e) {
      console.info('Index.prepareSample stat failed', String(e));
    }

    try {
      // 官方 resfile API：直接按资源名读取字节
      const bytes: Uint8Array = this.ctx.resourceManager.getRawFileContentSync(SAMPLE_HWPX);
      console.info('Index.prepareSample rawFile bytes =', bytes.length);
      if (bytes.length > 0) {
        FileUtil.writeBytes(dst, bytes);
        console.info('Index.prepareSample write ok, dst exists =', FileUtil.exists(dst),
          ' size=', fileIo.statSync(dst).size);
        return;
      }
    } catch (e) {
      console.info('Index.getRawFileContentSync failed', String(e));
    }

    // 兜底：从 resourceDir 直接拷贝
    try {
      const src: string = this.sampleDir + '/' + SAMPLE_HWPX;
      console.info('Index.copy from resourceDir src=', src, ' exists=', FileUtil.exists(src));
      fileIo.copyFileSync(src, dst);
      console.info('Index.copy done size=', fileIo.statSync(dst).size);
    } catch (e) {
      console.info('Index.copySample failed', String(e));
    }
  }

  // ============================================================
  // 文件选择（替代 Android ActivityResultLauncher）
  // ============================================================
  private chooseDocument(): void {
    if (!this.ctx) return;
    const options = new picker.DocumentSelectOptions();
    options.maxSelectNumber = 1;
    options.fileSuffixFilters = ['.hwpx'];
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

  // ============================================================
  // 核心解析入口
  // ============================================================
  private openSample(pathOrUri: string): void {
    if (!pathOrUri) return;

    // 记录当前文档，切换"中文"复选框时据此重新解析
    this.currentPath = pathOrUri;
    this.filePath = HwpxApp.fileNameFromPath(pathOrUri);
    this.baseUrl = 'file://' + this.imagesDir;
    this.isLoading = true;
    this.htmlContent = '<html><body style="padding:24px">Parsing hwpx, please wait...</body></html>';

    setTimeout(async () => {
      try {
        let hwpxPath: string = pathOrUri;

        // 内置样例：若沙箱副本缺失则即时重建（自愈），避免 aboutToAppear 时序/拷贝失败导致解析失败
        if (pathOrUri === this.outDir + '/' + SAMPLE_HWPX) {
          this.prepareSample();
        }

        // picker 返回的是 content:// URI，fileIo 直接打开经常失败，
        // 统一读成字节再落盘到可写沙箱，确保 ZipUtils 能稳定读取
        if (pathOrUri.startsWith('content://') || !FileUtil.exists(hwpxPath)) {
          try {
            const data: Uint8Array = FileUtil.readBytesByUri(pathOrUri);
            FileUtil.ensureDir(this.pickerDir);
            const saved: string = this.pickerDir + '/' +
              (HwpxApp.fileNameFromPath(pathOrUri) || 'picked.hwpx');
            FileUtil.writeBytes(saved, data);
            hwpxPath = saved;
            console.info('openSample saved picked file to', hwpxPath, ' size=', data.length);
          } catch (e) {
            console.info('openSample read uri failed', String(e));
          }
        }

        console.info('openSample hwpxPath =', hwpxPath, ' exists=', FileUtil.exists(hwpxPath));
        const result: HwpxParseResult = await HwpxParser.convertToHtml(
          hwpxPath, this.imagesDir, this.translateZh);
        console.info('openSample result success =', result.success, ' error =', result.error,
          ' htmlLen =', result.html.length);
        this.language = result.language;
        // 标题跟随"中文"复选框：勾选时翻译为中文，取消时恢复韩文原文。
        this.titleText = this.translateZh && result.title.length > 0
          ? KoZhTranslator.translate(result.title)
          : result.title;
        this.imageCount = result.imageCount;

        if (!result.success) {
          this.htmlContent = '<html><body style="padding:24px;color:red">Parse failed: ' +
            HwpxParser.escapeHtml(result.error) + '</body></html>';
        } else {
          // 标题/语言/图片数量已从 Web 中移出，改由 Web 上方的原生 Text 组件显示。
          this.htmlContent = HwpxApp.wrapHtml(result.html);
        }
      } catch (e) {
        console.info('openSample failed', String(e));
        this.htmlContent = '<html><body style="padding:24px;color:red">Error: ' +
          String(e) + '</body></html>';
      } finally {
        // 把 HTML 写到可写沙箱后用 file:// 加载：
        // loadData() 生成的 data: 页面无法加载 data: 内嵌图片，改用真实文件 URL 更可靠。
        try {
          FileUtil.ensureDir(this.outDir);
          const htmlPath: string = this.outDir + '/preview.html';
          FileUtil.writeText(htmlPath, this.htmlContent);
          // 同步更新 webSrc，避免 Web 组件因 @State 刷新重建时回退到欢迎页
          this.webSrc = 'file://' + htmlPath;
          this.webController.loadUrl('file://' + htmlPath);
          console.info('loadUrl ok, htmlPath=', htmlPath, ' htmlLen=', this.htmlContent.length);
        } catch (_e) {
          console.info('loadUrl failed, fallback loadData', String(_e));
          try {
            this.webController.loadData(this.htmlContent, 'text/html', 'utf-8', this.baseUrl);
          } catch (__e) {
            console.info('loadData failed', String(__e));
          }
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
      // 按钮行
      Row({space:4}) {
        Button('打开文件')
          .fontSize(17)
          .type(ButtonType.Normal)
          .enabled(!this.isLoading)
          .layoutWeight(1)
          .onClick(() => this.chooseDocument())

        Button('HWPX样例')
          .fontSize(17)
          .type(ButtonType.Normal)
          .enabled(!this.isLoading)
          .layoutWeight(1)
          .onClick(() => this.openSample(this.outDir + '/' + SAMPLE_HWPX))

        // "中文"复选框：默认不勾选（韩语原文）；勾选后正文翻译为中文
        Row() {
          Toggle({ type: ToggleType.Checkbox, isOn: this.translateZh })
            .selectedColor('#0A59F7')
            .width(22)
            .height(22)
            .onChange((isOn: boolean) => {
              this.translateZh = isOn;
              // 若已打开文档，按新的翻译状态重新解析展示
              if (this.currentPath.length > 0) {
                this.openSample(this.currentPath);
              }
            })
          Text('中文')
            .fontSize(17)
            .margin({ left: 4 })
        }
        .margin({ left: 4, right: 4 })
      }
      .padding({ left: 4, right: 4, top: 4, bottom: 4 })

      // 文档信息行（原生 Text，不放入 Web）：标题 / 语言 / 图片数量
      if (this.filePath.length > 0 && !this.isLoading) {
        Column() {
          if (this.titleText.length > 0) {
            Text('标题: ' + this.titleText)
              .fontSize(14)
              .fontColor('#666666')
              .width('100%')
              .textAlign(TextAlign.Start)
          }
          if (this.language.length > 0) {
            Text('语言: ' + this.language + ' · 图片: ' + this.imageCount)
              .fontSize(14)
              .fontColor('#666666')
              .width('100%')
              .textAlign(TextAlign.Start)
          }
        }
        .width('100%')
        .padding({ left: 12, right: 12, top: 2, bottom: 2 })
      }

      // Web 渲染区
      // src 直接绑定欢迎页的 file:// 地址；不再用 onControllerAttached + loadData(data:)，
      // 后者的 data: 页面在模拟器初始化阶段会显示空白。
      Web({ src: this.webSrc, controller: this.webController })
        .width('100%')
        .layoutWeight(1)
        .margin({ bottom: 10 })
        .javaScriptAccess(true)
        .domStorageAccess(true)
        .zoomAccess(true)
        .fileAccess(true)
        .cacheMode(CacheMode.None)
    }
    .width('100%')
    .height('100%')
  }
}

/** 工具辅助类。 */
class HwpxApp {
  static buildWelcomeHtml(): string {
    // 必须有 viewport meta：否则 WebView 用默认 ~980px 视口再缩放到屏幕，文字会被缩小。
    return '<!DOCTYPE html><html><head>' +
      '<meta charset="utf-8">' +
      '<meta name="viewport" content="width=device-width,initial-scale=1">' +
      '</head>' +
      '<body style="padding:16px;font-family:sans-serif;color:#888;max-width:100%;box-sizing:border-box">' +
      '<h2 style="color:#333">HwpxApp</h2>' +
      '<p>Click a button above to load a .hwpx file.</p>' +
      '<ul>' +
      '<li><b>打开文件</b> - 从存储选择任意 .hwpx</li>' +
      '<li><b>HWPX样例</b> - 样例: korea.hwpx（含表格与图片）</li>' +
      '<li><b>中文</b> - 勾选后将韩文正文翻译为中文，取消勾选恢复韩语原文</li>' +
      '</ul>' +
      '<p style="margin-top:24px;font-size:12px">ArkTS native HWPX parser (reference: sumatrapdf/mupdf + HWPX spec)</p>' +
      '</body></html>';
  }

  static wrapHtml(bodyHtml: string): string {
    return '<!DOCTYPE html><html><head>' +
      '<meta charset="utf-8">' +
      '<meta name="viewport" content="width=device-width,initial-scale=1">' +
      '<style>' +
      'body{font-family:sans-serif;line-height:1.7;padding:16px;color:#222;background:#fff;max-width:100%;box-sizing:border-box}' +
      'img{max-width:100%;height:auto}' +
      'p{margin:0 0 1em 0}' +
      'table{font-size:14px;max-width:100%;box-sizing:border-box}' +
      'td{vertical-align:top;word-break:break-word;overflow-wrap:anywhere}' +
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
