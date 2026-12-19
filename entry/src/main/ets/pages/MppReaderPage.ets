import { BusinessError } from '@ohos.base';
import { picker } from '@kit.CoreFileKit';
import { webview } from '@kit.ArkWeb';
import { common } from '@kit.AbilityKit';
import { FileUtil } from '../mpp/FileUtil';
import { MppHtml } from '../mpp/MppHtml';
import { MppParser } from '../mpp/Reader14';

/** 内置样例：resfile/mpp14task.mpp */
const SAMPLE_MPP1 = 'mpp14task.mpp';
const SAMPLE_MPP2 = 'mpp14resource.mpp';
const SAMPLE_MPP3 = 'mpp14task-from2013.mpp';

/**
 * ArkUI 主页面 —— 打开并解析 Microsoft Project (.mpp) 文件，用 ArkWeb 渲染结果。
 */
@Entry
@Component
struct MppReaderPage {
  @State filePath: string = '';
  @State status: string = '';
  @State isLoading: boolean = false;

  private webController: webview.WebviewController = new webview.WebviewController();
  private ctx: common.UIAbilityContext | null = null;
  private sampleDir: string = '';
  private outDir: string = '';
  private welcomePath: string = '';
  private pendingPath: string = '';
  private webReady: boolean = false;
  private htmlCounter: number = 0;
  private fallbackScheduled: boolean = false;

  aboutToAppear(): void {
    try {
      this.ctx = this.getUIContext().getHostContext() as common.UIAbilityContext;
      if (this.ctx) {
        // resourceDir 已包含 resources/resfile，样例文件可直接读取
        this.sampleDir = this.ctx.resourceDir;
        this.outDir = this.ctx.filesDir + '/mpp';
        FileUtil.ensureDir(this.outDir);
        this.welcomePath = this.outDir + '/welcome.html';
        FileUtil.writeText(this.welcomePath, MppHtml.welcome());
      }
    } catch (e) {
      console.info('Index.aboutToAppear failed: ' + JSON.stringify(e));
    }
  }

  // ============================================================
  // 文件选择（对应 Android 的 ActivityResultLauncher）
  // ============================================================
  private chooseDocument(): void {
    if (!this.ctx) {
      return;
    }
    const options = new picker.DocumentSelectOptions();
    options.maxSelectNumber = 1;
    options.fileSuffixFilters = ['.mpp'];
    const viewPicker = new picker.DocumentViewPicker(this.ctx);
    viewPicker.select(options).then((uris: Array<string>) => {
      if (uris.length === 0) {
        return;
      }
      this.openMpp(uris[0]);
    }).catch((err: BusinessError) => {
      console.info('documentPicker.select failed: ' + JSON.stringify(err));
      this.status = '选择文件失败';
    });
  }

  private openSample(fileName: string): void {
    this.openMpp(this.sampleDir + '/' + fileName);
  }

  // ============================================================
  // 解析入口
  // ============================================================
  private openMpp(pathOrUri: string): void {
    if (!pathOrUri) {
      return;
    }
    this.filePath = FileUtil.baseName(pathOrUri);
    this.status = '正在解析…';
    this.isLoading = true;
    this.loadHtml(MppHtml.welcome());

    setTimeout(() => {
      try {
        const bytes = FileUtil.readBytes(pathOrUri);
        const project = MppParser.parse(bytes, this.filePath);
        this.status = '任务 ' + project.tasks.length + ' · 资源 ' +
          project.visibleResources().length + ' · 分配 ' + project.assignments.length;
        this.loadHtml(MppHtml.render(project));
      } catch (e) {
        let message = '';
        if (e instanceof Error) {
          message = e.message;
        } else {
          message = String(e);
        }
        this.status = '解析失败';
        this.loadHtml(MppHtml.error(message));
      } finally {
        this.isLoading = false;
      }
    }, 50);
  }

  /** 写入沙箱 HTML 文件后用 file:// 加载（避免 loadData 截断含 # 的样式）。 */
  private loadHtml(html: string): void {
    if (this.outDir === '') {
      return;
    }
    this.htmlCounter += 1;
    const path = this.outDir + '/report_' + this.htmlCounter + '.html';
    try {
      FileUtil.writeText(path, html);
    } catch (e) {
      console.info('writeText failed: ' + JSON.stringify(e));
      return;
    }
    this.pendingPath = path;
    this.tryLoadPending();

    if (!this.webReady && !this.fallbackScheduled) {
      // Web 引擎冷启动较慢，兜底 3 秒后强制尝试一次
      this.fallbackScheduled = true;
      setTimeout(() => {
        if (!this.webReady && this.pendingPath !== '') {
          this.webReady = true;
          this.tryLoadPending();
        }
      }, 3000);
    }
  }

  private tryLoadPending(): void {
    if (!this.webReady || this.pendingPath === '') {
      return;
    }
    const path = this.pendingPath;
    this.pendingPath = '';
    try {
      this.webController.loadUrl('file://' + path);
    } catch (e) {
      console.info('loadUrl failed: ' + JSON.stringify(e));
    }
  }

  build() {
    Column() {
      Row({space:4}) {
        Button('打开文件')
          .fontSize(16).padding({left:8,right:8})
          .type(ButtonType.Normal)
          .enabled(!this.isLoading)
          .onClick(() => this.chooseDocument())

        Button('MPP样例1')
          .fontSize(16).padding({left:5,right:5})
          .type(ButtonType.Normal)
          .enabled(!this.isLoading)
          .layoutWeight(1)
          .onClick(() => this.openSample(SAMPLE_MPP1))

        Button('MPP样例2')
          .fontSize(16).padding({left:5,right:5})
          .type(ButtonType.Normal)
          .enabled(!this.isLoading)
          .layoutWeight(1)
          .onClick(() => this.openSample(SAMPLE_MPP2))

        Button('MPP样例3')
          .fontSize(16).padding({left:5,right:5})
          .type(ButtonType.Normal)
          .enabled(!this.isLoading)
          .layoutWeight(1)
          .onClick(() => this.openSample(SAMPLE_MPP3))
      }
      .padding({ left: 4, right: 4, top: 4, bottom: 4 })

      Text(this.filePath === '' ? 'MppApp · Microsoft Project 阅读器' : this.filePath + '  ' + this.status)
        .width('100%')
        .fontSize(14)
        .fontColor('#6b7788')
        .padding({left:5, right:5})
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .margin({ left: 12, right: 12, top: 2, bottom: 4 })

      Web({ src: '', controller: this.webController })
        .width('100%')
        .layoutWeight(1)
        .margin({ bottom: 8 })
        .javaScriptAccess(true)
        .domStorageAccess(true)
        .zoomAccess(true)
        .fileAccess(true)
        .cacheMode(CacheMode.None)
        .onControllerAttached(() => {
          if (this.welcomePath === '') {
            return;
          }
          // 延迟加载，等待 ArkWeb 引擎初始化
          setTimeout(() => {
            try {
              this.webController.loadUrl('file://' + this.welcomePath);
            } catch (e) {
              console.info('initial loadUrl failed: ' + JSON.stringify(e));
            }
          }, 200);
        })
        .onPageEnd(() => {
          this.webReady = true;
          this.tryLoadPending();
        })
    }
    .width('100%')
    .height('100%')
  }
}
