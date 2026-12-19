/**
 * RTF 阅读界面（对应 Android MainActivity + activity_main.xml）。
 *
 * 布局：标题栏 + 【打开文件】【文本RTF】【图文RTF】按钮栏 + ArkWeb 内容区。
 * 解析链路由 RtfExtract（RTF → HTML，图片内联 base64）驱动，渲染交给 ArkWeb。
 */
import common from '@ohos.app.ability.common';
import { fileIo, picker } from '@kit.CoreFileKit';
import { webview } from '@kit.ArkWeb';

import { FileUtil } from '../rtf/FileUtil';
import { RtfExtract } from '../rtf/RtfExtract';

const TAG = 'RtfIndex';

/** 内置样例：文本 RTF */
const SAMPLE_TEXT_RTF = 'QQLicense.rtf';
/** 内置样例：图文 RTF */
const SAMPLE_IMAGE_RTF = 'kuaipan.rtf';
const SAMPLE_FILES: string[] = [SAMPLE_TEXT_RTF, SAMPLE_IMAGE_RTF];

/** 生成的 HTML 文件名（对齐 Android RtfExtract.extract 的 "index.html"）。 */
const HTML_NAME = 'index.html';

@Entry
@Component
struct RtfReaderPage {
  @State title: string = 'RtfReader';
  @State htmlContent: string = RtfApp.buildWelcomeHtml();
  private controller: webview.WebviewController = new webview.WebviewController();
  private context: common.UIAbilityContext = this.getUIContext().getHostContext() as common.UIAbilityContext;
  /** 样例 RTF 所在的沙箱目录 */
  private sampleDir: string = '';
  /** 解析产物（HTML + 图片）输出目录 */
  private outDir: string = '';

  aboutToAppear(): void {
    this.sampleDir = this.context.resourceDir;
    this.outDir = `${this.context.filesDir}/rtf`;
    FileUtil.ensureDir(this.outDir);
  }

  /**
   * 渲染 HTML：写入沙箱文件后用 file:// 加载。
   * 不用 loadData：其内部拼 data: URL 时不编码 '#'，HTML 中的 CSS 颜色(#222)会被
   * 当成 URL fragment 截断，真机上表现为白屏。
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
    this.controller.loadUrl('file://' + target);
  }

  /** 点击【文本RTF】/【图文RTF】：解析沙箱目录下的样例文件。 */
  private openSample(name: string): void {
    const path = `${this.sampleDir}/${name}`;
    console.info(`${TAG} openSample path: ${path}`);
    if (!FileUtil.exists(path)) {
      this.toast(`${name} 不存在`);
      return;
    }
    this.title = name;
    try {
      const result = RtfExtract.extract(path, this.outDir, HTML_NAME);
      this.htmlContent = result.html;
      this.renderHtml(this.htmlContent);
    } catch (e) {
      console.error(`${TAG} openSample fail: ${e}`);
      this.toast(`解析失败: ${e}`);
    }
  }

  /** 点击【打开文件】：从外部选择 RTF 并解析。 */
  private async openFile(): Promise<void> {
    try {
      const options = new picker.DocumentSelectOptions();
      options.maxSelectNumber = 1;
      options.fileSuffixFilters = ['.rtf'];
      const documentPicker = new picker.DocumentViewPicker(this.context);
      const uris: string[] = await documentPicker.select(options);
      if (uris.length === 0) {
        return;
      }
      const uri = uris[0];
      this.title = FileUtil.baseName(uri);
      const result = RtfExtract.extractBytes(FileUtil.readBytesByUri(uri), this.outDir, HTML_NAME);
      this.htmlContent = result.html;
      this.renderHtml(this.htmlContent);
      console.info(`${TAG} html path: ${result.htmlPath}`);
    } catch (e) {
      console.error(`${TAG} openFile fail: ${e}`);
      this.toast(`打开文件失败: ${e}`);
    }
  }

  private toast(msg: string): void {
    try {
      this.getUIContext().getPromptAction().showToast({ message: msg, duration: 2000 });
    } catch (e) {
      console.error(`${TAG} toast fail: ${e}`);
    }
  }

  build() {
    Column() {
      // 按钮栏（对应 activity_main.xml 的 buttonOpen / buttonTextRtf / buttonImageRtf）
      Row({ space: 5 }) {
        Button('打开RTF文件')
          .fontSize(17)
          .onClick(() => {
            this.openFile();
          });
        Button('文本RTF')
          .layoutWeight(1)
          .fontSize(17)
          .onClick(() => this.openSample(SAMPLE_TEXT_RTF));
        Button('图文RTF')
          .layoutWeight(1)
          .fontSize(17)
          .onClick(() => this.openSample(SAMPLE_IMAGE_RTF));
      }
      .margin(5) // 如果设置了.width('100%')，那么水平方向的margin就不会奏效
      .backgroundColor('#FFF5F5F5');

      // 内容区（对应 Android WebView）
      Web({ src: '', controller: this.controller })
        .width('100%')
        .layoutWeight(1)
        .javaScriptAccess(true)
        .domStorageAccess(true)
        .zoomAccess(true)
        .fileAccess(true)
        .cacheMode(CacheMode.None)
        .backgroundColor(Color.White)
        .onControllerAttached(() => {
          // Web 首帧 attach 时立即 loadUrl 会被丢弃，延迟到首帧之后再加载欢迎页
          setTimeout(() => {
            this.renderHtml(this.htmlContent);
          }, 200);
        });
    }
    .width('100%')
    .height('100%')
    .backgroundColor(Color.White);
  }
}

/** 欢迎页工具：字号随 Web 视口宽度自动缩放。 */
class RtfApp {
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
      '</style></head><body>' +
      '<h2>RtfApp</h2>' +
      '<p>点击上方按钮加载 .rtf 文件。</p>' +
      '<ul>' +
      '<li><b>打开RTF文件</b> - 从存储选择任意 .rtf</li>' +
      '<li><b>文本RTF</b> - 内置样例: QQLicense.rtf</li>' +
      '<li><b>图文RTF</b> - 内置样例: kuaipan.rtf</li>' +
      '</ul>' +
      '</body></html>';
  }
}
