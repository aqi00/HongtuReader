import { BusinessError } from '@ohos.base';
import { picker } from '@kit.CoreFileKit';
import { webview } from '@kit.ArkWeb';
import { common } from '@kit.AbilityKit';
import { PmlParser } from '../pml/PmlParser';
import { PmlParseResult } from '../pml/PmlTypes';
import { FileUtil } from '../pml/FileUtil';

/** 内置样例一：Lewis Carroll《爱丽丝梦游仙境》 */
const SAMPLE_ALICE = 'alice_in_wonderland.pml';
/** 内置样例二：H. G. Wells《时间机器》 */
const SAMPLE_TIME_MACHINE = 'the_time_machine.pml';

/**
 * ArkUI 主页面 —— 打开并渲染 PML（Palm Markup Language）电子书。
 */
@Entry
@Component
struct PmlReaderPage {

  // ---------- UI 状态 ----------
  @State fileName: string = '';
  @State bookInfo: string = '';
  @State isLoading: boolean = false;
  @State htmlContent: string = PmlParser.buildWelcomeHtml();

  // ---------- Web 控制器 ----------
  private webController: webview.WebviewController = new webview.WebviewController();

  // ---------- 上下文（aboutToAppear 里拿到后设置） ----------
  private ctx: common.UIAbilityContext | null = null;
  /** 样例 pml 所在目录（resfile 只读，可直接读取，无需拷贝到沙箱） */
  private sampleDir: string = '';
  /** 解析产物（HTML）输出目录 */
  private outDir: string = '';

  aboutToAppear(): void {
    try {
      this.ctx = this.getUIContext().getHostContext() as common.UIAbilityContext;
      if (this.ctx) {
        this.sampleDir = this.ctx.resourceDir;
        this.outDir = this.ctx.filesDir + '/pml';
        FileUtil.ensureDir(this.outDir);
        console.info('Index.sampleDir =', this.sampleDir);
      }
    } catch (e) {
      console.info('Index.aboutToAppear failed', String(e));
    }
  }

  // ============================================================
  // 文件选择（替代 Android ActivityResultLauncher）
  // ============================================================
  private chooseDocument(): void {
    if (!this.ctx) {
      return;
    }
    const options = new picker.DocumentSelectOptions();
    options.maxSelectNumber = 1;
    options.fileSuffixFilters = ['.pml'];
    const pv = new picker.DocumentViewPicker(this.ctx);
    pv.select(options).then((uris: Array<string>) => {
      if (uris.length === 0) {
        console.info('documentPicker.select 未选择文件');
        return;
      }
      console.info('documentPicker.select ok', uris);
      this.loadPml(uris[0], true, '');
    }).catch((err: BusinessError) => {
      console.info('documentPicker.select failed', JSON.stringify(err));
    });
  }

  /**
   * 渲染 HTML：写入沙箱文件后用 file:// 加载。
   * 不用 loadData：其内部拼 data: URL 时不编码 '#'，HTML 中的 CSS 颜色(#222)
   * 与锚点 href 会被当成 URL fragment 截断，真机上表现为白屏。
   */
  private renderHtml(html: string): void {
    const target: string = this.outDir + '/preview.html';
    FileUtil.writeText(target, html);
    this.webController.loadUrl('file://' + target);
  }

  // ============================================================
  // 核心解析入口
  // ============================================================
  /**
   * @param source   pml 文件路径，或 picker 返回的 content:// URI
   * @param isUri    是否为 URI
   * @param baseHref 相对资源（图片）基准目录，形如 file:///xxx/
   */
  private loadPml(source: string, isUri: boolean, baseHref: string): void {
    if (!source) {
      return;
    }

    this.fileName = FileUtil.baseName(source);
    this.bookInfo = '';
    this.isLoading = true;
    this.htmlContent = '<html><body style="padding:24px">正在解析 PML，请稍候…</body></html>';

    setTimeout(() => {
      try {
        const bytes: Uint8Array = isUri ? FileUtil.readBytesByUri(source) : FileUtil.readBytes(source);
        const result: PmlParseResult = PmlParser.parseBytes(bytes);

        if (!result.success) {
          this.htmlContent = '<html><body style="padding:24px;color:red">解析失败：' +
            result.error + '</body></html>';
          this.bookInfo = '解析失败';
        } else {
          this.htmlContent = PmlParser.wrapHtml(result.html, baseHref);
          this.bookInfo = buildBookInfo(result);
          console.info('PML parsed, title=', result.metadata.title, 'chapters=', result.toc.length,
            'htmlLen=', result.html.length);
        }
      } catch (e) {
        console.info('loadPml failed', String(e));
        this.htmlContent = '<html><body style="padding:24px;color:red">读取失败：' + String(e) +
          '</body></html>';
        this.bookInfo = '读取失败';
      } finally {
        // 先加载 HTML，再把 isLoading 置 false —— 避免 @State 触发 Web 重建覆盖刚加载的内容
        try {
          this.renderHtml(this.htmlContent);
        } catch (_e) {
          console.info('renderHtml failed', String(_e));
        }
        this.isLoading = false;
      }
    }, 50);
  }

  /** 打开内置样例。 */
  private openSample(sampleName: string): void {
    const base: string = 'file://' + this.sampleDir + '/';
    this.loadPml(this.sampleDir + '/' + sampleName, false, base);
  }

  // ============================================================
  // UI 布局
  // ============================================================

  build() {
    Column() {
      // 三按钮行
      Row({ space: 4 }) {
        Button('打开PML文件')
          .fontSize(16).padding({ left: 12, right: 12 })
          .type(ButtonType.Normal)
          .enabled(!this.isLoading)
          .onClick(() => this.chooseDocument())

        Button('爱丽丝梦游仙境')
          .fontSize(16).padding({ left: 12, right: 12 })
          .type(ButtonType.Normal)
          .enabled(!this.isLoading)
          .onClick(() => this.openSample(SAMPLE_ALICE))

        Button('时间机器')
          .fontSize(16).padding({ left: 12, right: 12 })
          .type(ButtonType.Normal)
          .enabled(!this.isLoading)
          .layoutWeight(1)
          .onClick(() => this.openSample(SAMPLE_TIME_MACHINE))
      }
      .padding({ left: 4, right: 4, top: 4, bottom: 4 })

      // 信息栏
      Text(this.fileName + (this.bookInfo.length > 0 ? '  ·  ' + this.bookInfo : ''))
        .width('100%')
        .fontSize(14)
        .fontColor('#666666')
        .maxLines(2)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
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

/** 组装信息栏文本：书名 · 作者 · 章节数。 */
function buildBookInfo(result: PmlParseResult): string {
  const parts: string[] = [];
  if (result.metadata.title.length > 0) {
    parts.push(result.metadata.title);
  }
  if (result.metadata.author.length > 0) {
    parts.push(result.metadata.author);
  }
  if (result.toc.length > 0) {
    parts.push('章节 ' + result.toc.length);
  }
  return parts.join(' · ');
}
