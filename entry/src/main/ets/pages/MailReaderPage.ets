import { BusinessError } from '@ohos.base';
import { fileIo, picker } from '@kit.CoreFileKit';
import { webview } from '@kit.ArkWeb';
import { common } from '@kit.AbilityKit';
import { createEmptyParseResult, MailParser, ParseResult } from '../mail/MailParser';
import { MsgParser } from '../mail/MsgParser';
import { EmlxParser } from '../mail/EmlxParser';
import { MboxParser } from '../mail/MboxParser';

const SAMPLE_TEXT_EML = 'text.eml';
const SAMPLE_HTML_EML = 'html.eml';
const SAMPLE_MULTI_EML = 'sample.eml';
const SAMPLE_MSG = 'sample.msg';
const SAMPLE_EMLX = 'sample.emlx';
const SAMPLE_MBOX = 'sample.mbox';

/**
 * MailApp 主页面 —— 参考 DocxApp 布局
 */
@Entry
@Component
struct MailReaderPage {

  @State filePath: string = '';
  @State subject: string = '';
  @State from: string = '';
  @State to: string = '';
  @State date: string = '';
  @State attachmentCount: number = 0;
  @State attachmentNames: string = '';
  @State isLoading: boolean = false;
  @State htmlContent: string = MailApp.buildWelcomeHtml();
  /** MBOX 可能包含多封邮件，这里保存全部结果并用 mboxIndex 翻页 */
  @State mboxMessages: ParseResult[] = [];
  @State mboxIndex: number = 0;

  private webController: webview.WebviewController = new webview.WebviewController();
  private ctx: common.UIAbilityContext | null = null;
  private sampleDir: string = '';      // resourceDir（只读）
  private pickerDir: string = '';
  private outDir: string = '';         // 附件输出目录
  private sandboxHtmlPath: string = '';
  private pendingHtml: string = '';
  /** 是否有加载任务正在进行 */
  private loadingPage: boolean = false;
  /** 加载序号，用于校验页面是否真的换成了本次内容 */
  private loadSeq: number = 0;

  aboutToAppear(): void {
    try {
      this.ctx = this.getUIContext().getHostContext() as common.UIAbilityContext;
      if (this.ctx) {
        this.sampleDir = this.ctx.resourceDir;
        this.pickerDir = this.ctx.cacheDir + '/picker';
        this.outDir = this.ctx.filesDir + '/mail_attachments';
        MailApp.ensureDir(this.pickerDir);
        MailApp.ensureDir(this.outDir);
        // 复制样例到可写沙箱，后续 openSample 统一读沙箱路径
        fileIo.copyFileSync(`${this.sampleDir}/${SAMPLE_TEXT_EML}`, `${this.outDir}/${SAMPLE_TEXT_EML}`);
        fileIo.copyFileSync(`${this.sampleDir}/${SAMPLE_HTML_EML}`, `${this.outDir}/${SAMPLE_HTML_EML}`);
        fileIo.copyFileSync(`${this.sampleDir}/${SAMPLE_MULTI_EML}`, `${this.outDir}/${SAMPLE_MULTI_EML}`);
        fileIo.copyFileSync(`${this.sampleDir}/${SAMPLE_MSG}`, `${this.outDir}/${SAMPLE_MSG}`);
        fileIo.copyFileSync(`${this.sampleDir}/${SAMPLE_EMLX}`, `${this.outDir}/${SAMPLE_EMLX}`);
        fileIo.copyFileSync(`${this.sampleDir}/${SAMPLE_MBOX}`, `${this.outDir}/${SAMPLE_MBOX}`);
        console.info('MailApp.sampleDir =', this.sampleDir);
        console.info('MailApp.outDir =', this.outDir);
        // 启动即准备欢迎页，等 Web 控制器 attached 后加载
        this.pendingHtml = this.htmlContent;
      }
    } catch (e) {
      console.info('Index.aboutToAppear failed', String(e));
    }
  }

  // ============================================================
  // 文件选择
  // ============================================================
  private chooseDocument(): void {
    if (!this.ctx) return;
    const options = new picker.DocumentSelectOptions();
    options.maxSelectNumber = 1;
    options.fileSuffixFilters = ['.eml', '.msg', '.emlx', '.mbox'];
    const pv = new picker.DocumentViewPicker(this.ctx);
    pv.select(options).then((uris: Array<string>) => {
      if (uris.length === 0) return;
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
    this.filePath = MailApp.fileNameFromPath(pathOrUri);
    this.isLoading = true;
    this.htmlContent = '<html><head><meta name="viewport" content="width=device-width,initial-scale=1"></head>' +
      '<body style="padding:24px;font-size:18px">Parsing mail, please wait...</body></html>';
    this.pendingHtml = this.htmlContent;

    setTimeout(async () => {
      try {
        console.info('MailApp.openSample path=' + pathOrUri);
        let result: ParseResult;
        // 按文件内容探测格式，逻辑与 omnimail 的 detectFormat 一致
        if (MboxParser.isMboxFile(pathOrUri)) {
          const mbox = MboxParser.parse(pathOrUri, this.outDir);
          if (!mbox.success || mbox.messages.length === 0) {
            this.mboxMessages = [];
            this.mboxIndex = 0;
            result = MailApp.errorResult(mbox.success ? 'MBOX 文件中没有邮件' : mbox.error);
          } else {
            const list: ParseResult[] = [];
            for (let i = 0; i < mbox.messages.length; i++) {
              list.push(mbox.messages[i].result);
            }
            this.mboxMessages = list;
            this.mboxIndex = 0;
            result = list[0];
          }
        } else {
          this.mboxMessages = [];
          this.mboxIndex = 0;
          if (EmlxParser.isEmlxFile(pathOrUri)) {
            result = EmlxParser.parse(pathOrUri, this.outDir);
          } else if (MsgParser.isMsgFile(pathOrUri)) {
            result = MsgParser.parse(pathOrUri, this.outDir);
          } else {
            result = MailParser.parse(pathOrUri, this.outDir);
          }
        }
        console.info('MailApp.parse success=' + result.success + ' subject=' + result.subject);
        this.applyResult(result);
      } catch (e) {
        console.info('openSample failed', String(e));
        this.applyResult(MailApp.errorResult(String(e)));
      } finally {
        this.isLoading = false;
      }
    }, 50);
  }

  /** 把一份解析结果展示到头部信息栏与 Web 预览区 */
  private applyResult(result: ParseResult): void {
    if (!result.success) {
      console.info('MailApp.parse failed, error=' + result.error);
      this.subject = '(解析失败)';
      this.from = this.to = this.date = '';
      this.attachmentCount = 0;
      this.attachmentNames = '';
      const errHtml = '<html><head><meta name="viewport" content="width=device-width,initial-scale=1"></head>' +
        '<body style="padding:24px;color:red;font-size:18px">Parse failed: ' +
        result.error + '</body></html>';
      this.updateWeb(errHtml);
      return;
    }
    this.subject = result.subject;
    this.from = result.from;
    this.to = result.to;
    this.date = result.date;
    this.attachmentCount = result.attachments.length;
    const names: string[] = [];
    for (let i = 0; i < result.attachments.length; i++) {
      names.push(result.attachments[i].fileName);
    }
    this.attachmentNames = names.join('、');
    this.updateWeb(result.html);
  }

  /** MBOX 多封邮件翻页 */
  private switchMbox(offset: number): void {
    const count = this.mboxMessages.length;
    if (count === 0) return;
    let next = this.mboxIndex + offset;
    if (next < 0) next = 0;
    if (next >= count) next = count - 1;
    if (next === this.mboxIndex) return;
    this.mboxIndex = next;
    this.applyResult(this.mboxMessages[next]);
  }

  /** 将 HTML 写入沙箱文件，然后用 loadUrl 加载 —— 规避 loadData 对 '#' 的截断问题 */
  private updateWeb(html: string): void {
    this.pendingHtml = html;
    this.flushPending();
  }

  /** 有待加载内容且当前没有加载任务时，发起加载 */
  private flushPending(): void {
    if (!this.pendingHtml || this.loadingPage) return;
    const html = this.pendingHtml;
    this.pendingHtml = '';
    this.doLoad(html, 0);
  }

  /**
   * 带校验的加载：注入唯一 token，1.5s 后核对页面里的 token 是否等于本次序号。
   * ArkWeb 在上一页 onPageEnd 瞬间会静默丢弃 loadUrl，onPageEnd 事件本身不可信。
   */
  private doLoad(html: string, attempt: number): void {
    if (!this.ctx) return;
    if (!this.sandboxHtmlPath) {
      this.sandboxHtmlPath = this.ctx.cacheDir + '/mail_preview.html';
    }
    const seq = ++this.loadSeq;
    const marked = MailApp.injectToken(html, seq);
    try {
      const file = fileIo.openSync(this.sandboxHtmlPath,
        fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC);
      // 直接用字符串写入（框架按 UTF-8 编码），避免 TextEncoder 处理大正文时的开销
      fileIo.writeSync(file.fd, marked);
      fileIo.closeSync(file);
      this.loadingPage = true;
      this.webController.loadUrl('file://' + this.sandboxHtmlPath);
      console.info('MailApp.load seq=' + seq + ' attempt=' + attempt + ' len=' + html.length);
    } catch (e) {
      console.info('MailApp.load failed: ' + String(e));
      this.loadingPage = false;
      return;
    }
    setTimeout(() => {
      try {
        // 注意：runJavaScript 对字符串结果会做 JSON 编码（返回带引号），故这里返回数字
        this.webController.runJavaScript(
          'parseInt((document.querySelector(\'meta[name="mailapp-token"]\')||{}).content||"0",10)',
          (err: BusinessError, result: string) => {
            if (!err && result === String(seq)) {
              this.loadingPage = false;
              console.info('MailApp.page ok seq=' + seq);
              this.flushPending();
            } else if (attempt < 10) {
              console.info('MailApp.load dropped, retry seq=' + seq);
              this.doLoad(html, attempt + 1);
            } else {
              this.loadingPage = false;
            }
          });
      } catch (e) {
        this.loadingPage = false;
      }
    }, 1500);
  }

  // ============================================================
  // UI 布局
  // ============================================================

  build() {
    Column() {
      // 顶部按钮区（自动换行，避免 5 个按钮溢出屏幕）
      Row({ space:4 }) {
        Button('打开邮件')
          .layoutWeight(1)
          .fontSize(17)
          .type(ButtonType.Normal)
          .enabled(!this.isLoading)
          .onClick(() => this.chooseDocument())

        Button('文本EML')
          .layoutWeight(1)
          .fontSize(17)
          .type(ButtonType.Normal)
          .enabled(!this.isLoading)
          .onClick(() => this.openSample(this.outDir + '/' + SAMPLE_TEXT_EML))

        Button('网页EML')
          .layoutWeight(1)
          .fontSize(17)
          .type(ButtonType.Normal)
          .enabled(!this.isLoading)
          .onClick(() => this.openSample(this.outDir + '/' + SAMPLE_HTML_EML))

      }
      .width('100%')
      .padding({ left: 4, right: 4, top: 4, bottom: 2 })

      Row({ space:4 }) {
        Button('多附件EML')
          .layoutWeight(1)
          .fontSize(17)
          .type(ButtonType.Normal)
          .enabled(!this.isLoading)
          .onClick(() => this.openSample(this.outDir + '/' + SAMPLE_MULTI_EML))

        Button('带图片MSG')
          .layoutWeight(1)
          .fontSize(17)
          .type(ButtonType.Normal)
          .enabled(!this.isLoading)
          .onClick(() => this.openSample(this.outDir + '/' + SAMPLE_MSG))
      }
      .width('100%')
      .padding({ left: 4, right: 4, top: 2, bottom: 2 })

      Row({ space:4 }) {
        Button('解析EMLX')
          .layoutWeight(1)
          .fontSize(17)
          .type(ButtonType.Normal)
          .enabled(!this.isLoading)
          .onClick(() => this.openSample(this.outDir + '/' + SAMPLE_EMLX))

        Button('解析MBOX')
          .layoutWeight(1)
          .fontSize(17)
          .type(ButtonType.Normal)
          .enabled(!this.isLoading)
          .onClick(() => this.openSample(this.outDir + '/' + SAMPLE_MBOX))
      }
      .width('100%')
      .padding({ left: 4, right: 4, top: 2, bottom: 2 })

      // MBOX 多封邮件时显示翻页控件
      if (this.mboxMessages.length > 0) {
        Row({ space: 4 }) {
          Button('上一封')
            .fontSize(16)
            .type(ButtonType.Normal)
            .enabled(this.mboxIndex > 0)
            .onClick(() => this.switchMbox(-1))

          Text('第 ' + (this.mboxIndex + 1) + ' / ' + this.mboxMessages.length + ' 封')
            .fontSize(15)
            .fontColor('#555555')

          Button('下一封')
            .fontSize(16)
            .type(ButtonType.Normal)
            .enabled(this.mboxIndex < this.mboxMessages.length - 1)
            .onClick(() => this.switchMbox(1))
        }
        .width('100%')
        .justifyContent(FlexAlign.Center)
        .padding({ left: 4, right: 4, top: 2, bottom: 4 })
      }

      // 邮件头信息栏
      Column() {
        if (this.filePath) {
          Text(this.subject || '(无主题)')
            .width('100%')
            .fontSize(16)
            .fontWeight(FontWeight.Bold)
            .fontColor('#222222')
            .maxLines(2)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .margin({ top: 6 })

          Text('发件人：' + this.from)
            .width('100%')
            .fontSize(14)
            .fontColor('#555555')
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .margin({ top: 4 })

          Text('收件人：' + this.to)
            .width('100%')
            .fontSize(14)
            .fontColor('#555555')
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .margin({ top: 2 })

          Text(this.date + (this.attachmentCount > 0 ? '  ·  附件 × ' + this.attachmentCount : ''))
            .width('100%')
            .fontSize(14)
            .fontColor('#888888')
            .margin({ top: 2, bottom: 2 })

          if (this.attachmentCount > 0) {
            Text('附件：' + this.attachmentNames)
              .width('100%')
              .fontSize(14)
              .fontColor('#555555')
              .maxLines(3)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .margin({ top: 2, bottom: 4 })
          }
        }
      }
      .width('100%')
      .padding({ left: 8, right: 8, top: 2, bottom: 4 })

      // Web 渲染区
      Web({ src: '', controller: this.webController })
        .width('100%')
        .layoutWeight(1)
        .margin({ bottom: 8 })
        .javaScriptAccess(true)
        .domStorageAccess(true)
        .zoomAccess(true)
        .fileAccess(true)
        .cacheMode(CacheMode.None)
        .metaViewport(true)
        .textAutosizing(false)
        .backgroundColor(0xFFFFFFFF)
        .onControllerAttached(() => {
          console.info('Web.onControllerAttached');
          // 引擎冷启动早期 loadUrl 可能被丢弃，doLoad 内部会校验并重试
          setTimeout(() => {
            this.flushPending();
          }, 300);
        })
        .onPageEnd(() => {
          console.info('Web.onPageEnd');
          this.flushPending();
        })
    }
    .width('100%')
    .height('100%')
    .backgroundColor(0xFFF2F2F2)
  }
}

/** 工具辅助类 */
class MailApp {
  static buildWelcomeHtml(): string {
    return '<!DOCTYPE html><html><head>' +
      '<meta charset="utf-8">' +
      '<meta name="viewport" content="width=device-width,initial-scale=1">' +
      '<style>' +
      'body{margin:0;padding:24px;font-family:sans-serif;color:#666;background:#fff;font-size:16px;line-height:1.5}' +
      'h2{color:#222;font-size:22px;margin:0 0 12px}' +
      'ul{padding-left:24px;margin:8px 0}li{margin:6px 0}' +
      '</style></head><body>' +
      '<h2>MailApp · 邮件阅读器</h2>' +
      '<p>点击上方按钮加载 .eml / .msg / .emlx / .mbox 文件</p>' +
      '<ul>' +
      '<li><b>打开邮件</b> - 从存储选择 .eml / .msg / .emlx / .mbox</li>' +
      '<li><b>文本EML</b> - text.eml（text/plain）</li>' +
      '<li><b>网页EML</b> - html.eml（text/html + quoted-printable）</li>' +
      '<li><b>多附件EML</b> - mobile.eml（multipart/mixed，多附件 + 内嵌图片）</li>' +
      '<li><b>带图片MSG</b> - sample.msg（Outlook MSG，OLE2 复合文档）</li>' +
      '<li><b>解析EMLX</b> - sample.emlx（Apple Mail，按长度前缀剥离 plist）</li>' +
      '<li><b>解析MBOX</b> - sample.mbox（邮箱归档，多封邮件可翻页浏览）</li>' +
      '</ul>' +
      '<p style="margin-top:24px;font-size:16px">ArkTS 原生 MIME / MSG / EMLX / MBOX 解析，无外部依赖</p>' +
      '</body></html>';
  }

  static errorResult(error: string): ParseResult {
    const result = createEmptyParseResult();
    result.error = error;
    return result;
  }

  /** 在 <head> 后注入唯一 token，用于校验 loadUrl 是否真的生效 */
  static injectToken(html: string, seq: number): string {
    const meta = '<meta name="mailapp-token" content="' + seq + '">';
    const idx = html.indexOf('<head>');
    if (idx >= 0) {
      return html.substring(0, idx + 6) + meta + html.substring(idx + 6);
    }
    return meta + html;
  }

  static ensureDir(p: string): void {
    try {
      if (!fileIo.accessSync(p)) {
        fileIo.mkdirSync(p);
      }
    } catch (_e) { /* ignore */ }
  }

  static fileNameFromPath(p: string): string {
    const idx = Math.max(p.lastIndexOf('/'), p.lastIndexOf('\\'));
    return idx >= 0 ? p.substring(idx + 1) : p;
  }
}
