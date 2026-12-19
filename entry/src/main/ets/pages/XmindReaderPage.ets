import { BusinessError } from '@kit.BasicServicesKit';
import { picker } from '@kit.CoreFileKit';
import { common } from '@kit.AbilityKit';
import { webview } from '@kit.ArkWeb';
import { FileUtil } from '../xmind/FileUtil';
import { XmindDoc } from '../xmind/XmindModel';
import { XmindParser } from '../xmind/XmindParser';
import { XmindHtml } from '../xmind/XmindHtml';

/** 内置样例（位于 entry/src/main/resources/resfile） */
const SAMPLE_PRO = 'xmind_pro.xmind';
const SAMPLE_ZEN = 'xmind_zen.xmind';
const SAMPLE_2026 = 'xmind_2026.xmind';

/**
 * 首页：顶部操作栏 + 文件信息 + Web 思维导图渲染区。
 * 布局参考 DocxApp/entry/src/main/ets/pages/Index.ets。
 */
@Entry
@Component
struct XmindReaderPage {

  @State fileName: string = '';
  @State info: string = '点击按钮打开 XMind 文件';
  @State isLoading: boolean = false;

  private webController: webview.WebviewController = new webview.WebviewController();
  private ctx: common.UIAbilityContext | null = null;
  /** 解包与 HTML 输出的工作目录（可写） */
  private workRoot: string = '';
  private webReady: boolean = false;
  private pendingUrl: string = '';

  aboutToAppear(): void {
    try {
      this.ctx = this.getUIContext().getHostContext() as common.UIAbilityContext;
      if (this.ctx) {
        this.workRoot = this.ctx.cacheDir + '/xmind_work';
        FileUtil.ensureDir(this.workRoot);
        const welcomePath = this.workRoot + '/welcome.html';
        FileUtil.writeText(welcomePath, XmindHtml.welcomeHtml());
        this.pendingUrl = 'file://' + welcomePath;
        console.info('Index.workRoot =', this.workRoot);
      }
    } catch (e) {
      console.info('Index.aboutToAppear failed', String(e));
    }
  }

  // ============================================================
  // 文件选择
  // ============================================================
  private chooseFile(): void {
    if (!this.ctx) {
      return;
    }
    const options = new picker.DocumentSelectOptions();
    options.maxSelectNumber = 1;
    options.fileSuffixFilters = ['.xmind'];
    const viewPicker = new picker.DocumentViewPicker(this.ctx);
    viewPicker.select(options).then((uris: Array<string>) => {
      if (uris.length === 0) {
        console.info('DocumentViewPicker: 未选择文件');
        return;
      }
      const uri = uris[0];
      this.openPath(uri, FileUtil.baseName(uri));
    }).catch((err: BusinessError) => {
      console.info('DocumentViewPicker failed', JSON.stringify(err));
    });
  }

  private openSample(sampleName: string): void {
    if (!this.ctx) {
      return;
    }
    this.openPath(this.ctx.resourceDir + '/' + sampleName, sampleName);
  }

  // ============================================================
  // 解析并展示
  // ============================================================
  private openPath(filePath: string, displayName: string): void {
    if (filePath === '' || this.workRoot === '') {
      return;
    }
    this.fileName = displayName;
    this.info = '正在解析 ' + displayName + ' …';
    this.isLoading = true;

    const workDir = this.workRoot + '/' + this.safeName(displayName);
    FileUtil.ensureDir(workDir);

    this.parseAndRender(filePath, workDir, displayName);
  }

  private async parseAndRender(filePath: string, workDir: string, displayName: string): Promise<void> {
    try {
      const doc: XmindDoc = await XmindParser.parse(filePath, workDir);
      const htmlPath = workDir + '/view.html';
      FileUtil.writeText(htmlPath, XmindHtml.render(doc, displayName));
      this.info = XmindReaderPage.describe(doc, displayName);
      this.loadHtml(htmlPath);
      console.info('XmindApp render ok, html =', htmlPath);
    } catch (e) {
      console.info('XmindApp parse failed', String(e));
      const errorPath = workDir + '/error.html';
      FileUtil.writeText(errorPath, XmindHtml.errorHtml(String(e)));
      this.info = '解析失败：' + String(e);
      this.loadHtml(errorPath);
    } finally {
      this.isLoading = false;
    }
  }

  /** 加载本地 HTML（file:// 方案可避免 loadData 在 # 处截断的问题）。 */
  private loadHtml(htmlPath: string): void {
    const url = 'file://' + htmlPath;
    this.pendingUrl = url;
    if (!this.webReady) {
      return;
    }
    try {
      this.webController.loadUrl(url);
    } catch (e) {
      console.info('loadUrl failed', String(e));
    }
  }

  /** 生成纯 ASCII 的目录名，避免中文/空格/百分号导致 file:// URL 解析异常。 */
  private safeName(name: string): string {
    let cleaned = '';
    for (let i = 0; i < name.length; i++) {
      const ch = name.charAt(i);
      cleaned += (ch >= '0' && ch <= '9') || (ch >= 'a' && ch <= 'z') ||
        (ch >= 'A' && ch <= 'Z') || ch === '.' || ch === '_' || ch === '-'
        ? ch : '_';
    }
    let hash = 0;
    for (let i = 0; i < name.length; i++) {
      hash = (hash * 31 + name.charCodeAt(i)) >>> 0;
    }
    return (cleaned === '' ? 'xmind' : cleaned) + '_' + hash.toString(16);
  }

  private static describe(doc: XmindDoc, name: string): string {
    return name + ' · ' + doc.format + ' · ' + doc.sheets.length + ' 个画布 · ' +
      doc.topicCount + ' 个主题';
  }

  // ============================================================
  // UI
  // ============================================================
  build() {
    Column() {
      // 操作按钮行
      Row({space:4}) {
        Button('打开XMIND文件')
          .fontSize(16).padding({left:5, right:5})
          .type(ButtonType.Normal)
          //.layoutWeight(1)
          .enabled(!this.isLoading)
          .onClick(() => this.chooseFile())

        Button('Pro样例')
          .fontSize(16).padding({left:5, right:5})
          .type(ButtonType.Normal)
          .layoutWeight(1)
          .enabled(!this.isLoading)
          .onClick(() => this.openSample(SAMPLE_PRO))

        Button('Zen样例')
          .fontSize(16).padding({left:5, right:5})
          .type(ButtonType.Normal)
          .layoutWeight(1)
          .enabled(!this.isLoading)
          .onClick(() => this.openSample(SAMPLE_ZEN))

        Button('2026样例')
          .fontSize(16).padding({left:5, right:5})
          .type(ButtonType.Normal)
          .enabled(!this.isLoading)
          .onClick(() => this.openSample(SAMPLE_2026))
      }
      .width('100%')
      .padding({ left: 4, right: 4, top: 4, bottom: 4 })

      // 文件信息栏
      Text(this.info)
        .width('100%')
        .fontSize(14)
        .fontColor('#66707f')
        .padding({ left: 8, right: 8, top: 2, bottom: 4 })
        .maxLines(2)
        .textOverflow({ overflow: TextOverflow.Ellipsis })

      // 思维导图渲染区
      Web({ src: '', controller: this.webController })
        .width('100%')
        .layoutWeight(1)
        .margin({ bottom: 8 })
        .javaScriptAccess(true)
        .domStorageAccess(true)
        .fileAccess(true)
        .zoomAccess(false)
        .cacheMode(CacheMode.None)
        .onControllerAttached(() => {
          this.webReady = true;
          // 首帧立即 loadUrl 会被丢弃，延迟加载
          setTimeout(() => {
            if (this.pendingUrl !== '') {
              try {
                this.webController.loadUrl(this.pendingUrl);
              } catch (e) {
                console.info('initial loadUrl failed', String(e));
              }
            }
          }, 250);
        })
        .onPageEnd(() => {
          console.info('XmindApp page end');
        })
    }
    .width('100%')
    .height('100%')
  }
}
