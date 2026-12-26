import { BusinessError } from '@ohos.base';
import { picker } from '@kit.CoreFileKit';
import { webview } from '@kit.ArkWeb';
import { common } from '@kit.AbilityKit';
import { MmapParser, MmapParseResult, MmapDocument } from '../mmap/MmapParser';
import { MmapRenderer } from '../mmap/MmapRenderer';
import { FileUtil } from '../mmap/FileUtil';

/** 内置样例：resfile 目录下的 MindManager 导图 */
const SAMPLE_MMAP: string = 'android.mmap';
/** 视图切换 Radio 组名 */
const VIEW_MODE_GROUP: string = 'viewModeGroup';

/**
 * MMAP 思维导图查看器首页。
 *
 * 布局沿用同目录 DocxApp 的 Index.ets：顶部按钮行 + 信息栏 + 全屏 Web 渲染区。
 * 解析与渲染完全在 ArkTS 侧完成，Web 只负责显示生成好的 HTML（大纲 / 脑图 SVG）。
 */
@Entry
@Component
struct MmapReaderPage {

  // ---------- UI 状态 ----------
  @State fileName: string = '';
  @State infoText: string = '点击「样例MMAP」加载内置样例，或「打开MMAP文件」选择 .mmap';
  @State isLoading: boolean = false;
  /** 视图模式：outline = 大纲，map = 脑图 */
  @State viewMode: string = 'outline';

  // ---------- Web 控制器 ----------
  private webController: webview.WebviewController = new webview.WebviewController();

  // ---------- 上下文与目录 ----------
  private ctx: common.UIAbilityContext | null = null;
  /** resfile 目录（只读，样例文件直接从这里读） */
  private sampleDir: string = '';
  /** 生成的 HTML 输出目录 */
  private outDir: string = '';
  private welcomePath: string = '';

  // ---------- 加载状态 ----------
  private webReady: boolean = false;
  /** 待加载页面的 file:// 地址（始终保留最新一次，引擎就绪后按它加载） */
  private currentUrl: string = '';
  /** 已解析的文档，切换视图时复用 */
  private doc: MmapDocument | null = null;

  aboutToAppear(): void {
    try {
      this.ctx = this.getUIContext().getHostContext() as common.UIAbilityContext;
      if (this.ctx !== null) {
        this.sampleDir = this.ctx.resourceDir;
        this.outDir = this.ctx.filesDir + '/mmap';
        FileUtil.ensureDir(this.outDir);
        this.welcomePath = this.outDir + '/welcome.html';
        FileUtil.writeText(this.welcomePath, MmapRenderer.renderWelcome());
      }
    } catch (e) {
      console.info('Index.aboutToAppear failed', String(e));
    }
  }

  // ============================================================
  // 文件选择
  // ============================================================
  private chooseDocument(): void {
    if (this.ctx === null) {
      return;
    }
    const options = new picker.DocumentSelectOptions();
    options.maxSelectNumber = 1;
    options.fileSuffixFilters = ['.mmap'];
    const pv = new picker.DocumentViewPicker(this.ctx);
    pv.select(options).then((uris: Array<string>) => {
      if (uris.length === 0) {
        console.info('documentPicker.select 未选择文件');
        return;
      }
      console.info('documentPicker.select ok', uris[0]);
      this.openFile(uris[0]);
    }).catch((err: BusinessError) => {
      console.info('documentPicker.select failed', JSON.stringify(err));
    });
  }

  // ============================================================
  // 解析入口
  // ============================================================
  private openFile(path: string): void {
    if (path.length === 0) {
      return;
    }
    this.fileName = FileUtil.baseName(path);
    this.isLoading = true;
    this.infoText = '正在解析 ' + this.fileName + ' ...';

    // 让 UI 先刷新出加载状态，再做同步耗时工作
    setTimeout(async () => {
      try {
        const result: MmapParseResult = await MmapParser.parse(path);
        if (!result.success) {
          this.doc = null;
          this.infoText = '解析失败：' + result.error;
          this.showPage('error.html', MmapRenderer.renderError(result.error));
          return;
        }
        this.doc = result.doc;
        this.infoText = MmapReaderPage.summary(result.doc, this.fileName);
        this.renderCurrent();
      } catch (e) {
        this.doc = null;
        this.infoText = '解析异常：' + String(e);
        this.showPage('error.html', MmapRenderer.renderError(String(e)));
      } finally {
        this.isLoading = false;
      }
    }, 30);
  }

  // ============================================================
  // 渲染与加载
  // ============================================================
  private switchMode(mode: string): void {
    this.viewMode = mode;
    if (this.doc !== null) {
      this.renderCurrent();
    }
  }

  private renderCurrent(): void {
    if (this.doc === null) {
      return;
    }
    const mapView: boolean = this.viewMode === 'map';
    const pageName: string = mapView ? 'map.html' : 'outline.html';
    this.showPage(pageName, MmapRenderer.render(this.doc, mapView, this.fileName));
  }

  private showPage(pageName: string, html: string): void {
    const path: string = this.outDir + '/' + pageName;
    try {
      FileUtil.writeText(path, html);
      this.loadUrl(path);
    } catch (e) {
      console.info('Index.showPage failed', String(e));
    }
  }

  private loadUrl(path: string): void {
    this.currentUrl = 'file://' + path;
    this.tryLoad();
  }

  /** 真正调用 Web 加载；引擎未就绪时只记录地址，等 onControllerAttached 再补加载。 */
  private tryLoad(): void {
    if (!this.webReady || this.currentUrl.length === 0) {
      return;
    }
    try {
      this.webController.loadUrl(this.currentUrl);
      console.info('Index.loadUrl', this.currentUrl);
    } catch (e) {
      console.info('Index.loadUrl failed', String(e));
    }
  }

  // ============================================================
  // UI
  // ============================================================
  build() {
    Column() {
      Row({space:4}) {
        Button('打开MMAP文件')
          .fontSize(16).padding({left:8, right:8})
          .type(ButtonType.Normal)
          .enabled(!this.isLoading)
          .onClick(() => this.chooseDocument())

        Button('样例MMAP')
          .fontSize(16).padding({left:8, right:8})
          .type(ButtonType.Normal)
          .enabled(!this.isLoading)
          .onClick(() => this.openFile(this.sampleDir + '/' + SAMPLE_MMAP))

        Row({ space: 4 }) {
          Radio({ value: 'outline', group: VIEW_MODE_GROUP })
            .checked(this.viewMode === 'outline')
            .width(18)
            .height(18)
            .radioStyle({
              checkedBackgroundColor: '#3A7BD5',
              uncheckedBorderColor: '#8A94A6'
            })
            .onChange((isChecked: boolean) => {
              if (isChecked) {
                this.switchMode('outline');
              }
            })

          Text('大纲')
            .fontSize(16)
            .fontColor(this.viewMode === 'outline' ? '#3A7BD5' : '#3D4A5C')
        }
        .layoutWeight(1)
        .justifyContent(FlexAlign.Center)
        .padding({ left: 8, right: 8, top: 6, bottom: 6 })
        .borderRadius(6)

        Row({ space: 4 }) {
          Radio({ value: 'map', group: VIEW_MODE_GROUP })
            .checked(this.viewMode === 'map')
            .width(18)
            .height(18)
            .radioStyle({
              checkedBackgroundColor: '#3A7BD5',
              uncheckedBorderColor: '#8A94A6'
            })
            .onChange((isChecked: boolean) => {
              if (isChecked) {
                this.switchMode('map');
              }
            })

          Text('脑图')
            .fontSize(16)
            .fontColor(this.viewMode === 'map' ? '#3A7BD5' : '#3D4A5C')
        }
        .layoutWeight(1)
        .justifyContent(FlexAlign.Center)
        .padding({ left: 8, right: 8, top: 6, bottom: 6 })
        .borderRadius(6)
      }
      .width('100%')
      .padding({ left: 4, right: 4, top: 4, bottom: 4 })

      Text(this.infoText)
        .width('100%')
        .fontSize(14)
        .fontColor('#6B7686')
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .padding({ left: 12, right: 12, top: 2, bottom: 4 })

      Web({ src: '', controller: this.webController })
        .width('100%')
        .layoutWeight(1)
        .margin({ bottom: 6 })
        .javaScriptAccess(true)
        .domStorageAccess(false)
        .zoomAccess(true)
        .fileAccess(true)
        .cacheMode(CacheMode.None)
        .onControllerAttached(() => {
          this.webReady = true;
          // ArkWeb 引擎冷启动有延迟，稍等再加载，避免首帧 loadUrl 被丢弃
          setTimeout(() => {
            if (this.currentUrl.length === 0) {
              this.currentUrl = 'file://' + this.welcomePath;
            }
            this.tryLoad();
            // 兜底：引擎仍未就绪时再补一次，重复加载同一页面无副作用
            setTimeout(() => {
              this.tryLoad();
            }, 1000);
          }, 200);
        })
    }
    .width('100%')
    .height('100%')
  }

  // ============================================================
  // 工具
  // ============================================================
  private static summary(doc: MmapDocument, fileName: string): string {
    const parts: Array<string> = [];
    parts.push('主题 ' + doc.topicCount);
    parts.push('层级 ' + (doc.maxDepth + 1));
    if (doc.language.length > 0) {
      parts.push(doc.language);
    }
    if (doc.author.length > 0) {
      parts.push(doc.author);
    }
    if (doc.modified.length > 0) {
      parts.push('修改于 ' + doc.modified.replace('T', ' '));
    }
    return fileName + ' · ' + parts.join(' · ');
  }
}
