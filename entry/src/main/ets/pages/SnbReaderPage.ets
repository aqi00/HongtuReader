import { BusinessError } from '@ohos.base';
import { fileIo, picker } from '@kit.CoreFileKit';
import { webview } from '@kit.ArkWeb';
import { common } from '@kit.AbilityKit';
import { SnbParser, SnbParseResult } from '../snb/SnbParser';
import { FileUtil } from '../snb/FileUtil';

/** 内置样例 1：爱丽丝梦游仙境 */
const SAMPLE_ALICE = 'alice_in_wonderland.snb';
/** 内置样例 2：时间机器 */
const SAMPLE_TIMEMACHINE = 'the_time_machine.snb';

/**
 * ArkUI 主页面 —— SNB 文件阅读器。
 */
@Entry
@Component
struct SnbReaderPage {

  // ---------- UI 状态 ----------
  @State filePath: string = '';
  @State bookTitle: string = '';
  @State bookAuthor: string = '';
  @State chapterCount: number = 0;
  @State statusText: string = '点击上方按钮加载 .snb 文件';
  @State hasError: boolean = false;
  @State isLoading: boolean = false;
  @State htmlContent: string = SnbApp.buildWelcomeHtml();

  // ---------- Web 控制器 ----------
  private webController: webview.WebviewController = new webview.WebviewController();

  // ---------- 上下文 ----------
  private ctx: common.UIAbilityContext | null = null;
  /** picker 选中文档的存放目录（可写） */
  private pickerDir: string = '';
  /** 解析产物输出目录 */
  private outDir: string = '';

  aboutToAppear(): void {
    try {
      this.ctx = this.getUIContext().getHostContext() as common.UIAbilityContext;
      if (this.ctx) {
        this.pickerDir = this.ctx.cacheDir + '/picker';
        this.outDir = this.ctx.filesDir + '/snb';
        FileUtil.ensureDir(this.pickerDir);
        FileUtil.ensureDir(this.outDir);
        // 将内置样例从 HAP 的 resfile 提取到可写目录
        const ok1 = this.prepareSample(SAMPLE_ALICE);
        const ok2 = this.prepareSample(SAMPLE_TIMEMACHINE);
        if (!ok1 || !ok2) {
          this.hasError = true;
          this.statusText = '内置样例文件准备失败，请检查应用资源';
        }
      }
    } catch (e) {
      console.info('Index.aboutToAppear failed', String(e));
      this.hasError = true;
      this.statusText = '初始化失败: ' + String(e);
    }
  }

  /**
   * 将内置样例从只读资源目录拷贝到可写目录。
   * 优先使用 resourceDir（resfile 资源在此只读挂载），
   * 失败时再尝试 resourceManager 读取原始文件，避免不同系统版本路径差异导致找不到文件。
   */
  private prepareSample(fileName: string): boolean {
    if (!this.ctx) return false;
    const target: string = this.outDir + '/' + fileName;
    try {
      const src: string = this.ctx.resourceDir + '/' + fileName;
      if (FileUtil.exists(src)) {
        fileIo.copyFileSync(src, target);
        console.info('Index.prepareSample ok', fileName, 'from resourceDir');
        return true;
      }
      console.info('Index.prepareSample not found in resourceDir:', src);
    } catch (e) {
      console.info('Index.prepareSample copyFile failed', fileName, String(e));
    }
    for (const rawPath of ['resfile/' + fileName, fileName]) {
      try {
        const raw: Uint8Array = this.ctx.resourceManager.getRawFileContentSync(rawPath);
        FileUtil.writeBytes(target, raw);
        console.info('Index.prepareSample ok', fileName, 'from resourceManager', rawPath, raw.length);
        return true;
      } catch (e) {
        console.info('Index.prepareSample getRawFileContent failed', rawPath, String(e));
      }
    }
    return false;
  }

  // ============================================================
  // 文件选择
  // ============================================================
  private chooseDocument(): void {
    if (!this.ctx) return;
    const options = new picker.DocumentSelectOptions();
    options.maxSelectNumber = 1;
    options.fileSuffixFilters = ['.snb'];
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
   * 不用 loadData：其内部拼 data: URL 时不编码 '#'，含 CSS 颜色或锚点的 HTML
   * 会在第一个 # 处被截断导致白屏。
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

    this.filePath = SnbApp.fileNameFromPath(pathOrUri);
    this.bookTitle = '';
    this.bookAuthor = '';
    this.chapterCount = 0;
    this.hasError = false;
    this.statusText = '正在解析，请稍候...';
    this.isLoading = true;
    this.htmlContent = '<html><body style="padding:24px">正在解析 SNB 文件，请稍候...</body></html>';

    setTimeout(async () => {
      try {
        const result: SnbParseResult = await SnbParser.parseToHtml(pathOrUri);

        if (!result.success) {
          const errMsg = result.error ?? '未知错误';
          this.hasError = true;
          this.statusText = '解析失败: ' + errMsg;
          this.htmlContent = '<html><body style="padding:24px;color:red">解析失败: ' +
            errMsg + '</body></html>';
        } else {
          this.bookTitle = result.title;
          this.bookAuthor = result.author;
          this.chapterCount = result.chapterCount;
          this.statusText = '解析完成';
          this.htmlContent = SnbApp.wrapHtml(result.html);
        }
      } catch (e) {
        console.info('openSample failed', String(e));
        this.hasError = true;
        this.statusText = 'Error: ' + String(e);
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
      Row({ space: 4 }) {
        Button('打开SNB文件')
          .fontSize(16).padding({ left: 12, right: 12 })
          .type(ButtonType.Normal)
          .enabled(!this.isLoading)
          .onClick(() => this.chooseDocument())

        Button('爱丽丝梦游仙境')
          .fontSize(16).padding({ left: 12, right: 12 })
          .type(ButtonType.Normal)
          .enabled(!this.isLoading)
          .onClick(() => this.openSample(this.outDir + '/' + SAMPLE_ALICE))

        Button('时间机器')
          .fontSize(16).padding({ left: 12, right: 12 })
          .type(ButtonType.Normal)
          .enabled(!this.isLoading)
          .layoutWeight(1)
          .onClick(() => this.openSample(this.outDir + '/' + SAMPLE_TIMEMACHINE))
      }
      .padding({ left: 4, right: 4, top: 4, bottom: 4 })

      // 信息栏：显示文件名、书籍标题、章节数量等
      Column({ space: 2 }) {
        Text('文件名：' + (this.filePath || '-') +
          '　书籍标题：' + (this.bookTitle || '-') +
          '　章节数量：' + (this.chapterCount > 0 ? this.chapterCount.toString() : '-'))
          .fontSize(14)
          .fontColor('#222222')
          .maxLines(2)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%')
        Text((this.bookAuthor ? '作者：' + this.bookAuthor + '　' : '') + this.statusText)
          .fontSize(12)
          .fontColor(this.hasError ? '#D00000' : '#666666')
          .maxLines(2)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%')
      }
      .padding({ left: 10, right: 10, top: 6, bottom: 6 })
      .backgroundColor('#F2F4F7')
      .border({ width: { bottom: 1 }, color: '#DCDFE6' })
      .alignItems(HorizontalAlign.Start)
      .width('100%')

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
class SnbApp {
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
      '<h2>SnbApp</h2>' +
      '<p>点击上方按钮加载 .snb 文件。</p>' +
      '<ul>' +
      '<li><b>打开SNB文件</b> - 从存储选择任意 .snb</li>' +
      '<li><b>爱丽丝梦游仙境</b> - 样例: alice_in_wonderland.snb</li>' +
      '<li><b>时间机器</b> - 样例: the_time_machine.snb</li>' +
      '</ul>' +
      '<p class="tip">ArkTS native SNB reader (SNBP000B container + bz2)</p>' +
      '</body></html>';
  }

  static wrapHtml(bodyHtml: string): string {
    return '<!DOCTYPE html><html><head>' +
      '<meta charset="utf-8">' +
      '<meta name="viewport" content="width=device-width,initial-scale=1">' +
      '<style>' +
      'body{font-family:sans-serif;line-height:1.8;padding:16px;color:#222;background:#fff}' +
      '.snb-title{font-size:1.6em;color:#111;margin-bottom:.3em}' +
      '.snb-author{color:#666;margin:.2em 0;font-size:.95em}' +
      '.snb-publisher{color:#888;margin:.2em 0;font-size:.9em}' +
      '.snb-chapter{margin-top:1.5em}' +
      '.snb-chapter-title{font-size:1.3em;color:#333;border-bottom:1px solid #eee;padding-bottom:.3em}' +
      '.snb-chapter p{margin:.6em 0;text-align:justify;text-indent:2em}' +
      'img{max-width:100%;height:auto}' +
      '</style></head><body>' +
      bodyHtml +
      '</body></html>';
  }

  static fileNameFromPath(p: string): string {
    const idx = Math.max(p.lastIndexOf('/'), p.lastIndexOf('\\'));
    return idx >= 0 ? p.substring(idx + 1) : p;
  }
}
