import { BusinessError } from '@ohos.base';
import { fileIo, picker } from '@kit.CoreFileKit';
import { common } from '@kit.AbilityKit';
import { image } from '@kit.ImageKit';
import { PdgPage, decodePdg } from '../pdg/PdgDecoder';
import { PdgImage } from '../pdg/PdgImage';
import { PdgZip, PdgEntry } from '../pdg/PdgZip';

/** 内置样例：单页 PDG */
const SAMPLE_PDG = 'yiminshi001.pdg';
/** 内置样例：多页 PDZ（zip 内含多个 PDG） */
const SAMPLE_PDZ = 'yiminshimulu.pdz';

/**
 * ArkUI 主页面 —— 参考 DocxApp 的 Index.ets 布局。
 */
@Entry
@Component
struct PdgReaderPage {
  // ---------- UI 状态 ----------
  @State status: string = '点击上方按钮打开 PDG 文件';
  @State pageInfo: string = '';
  @State isLoading: boolean = false;
  @State currentPixel: image.PixelMap | null = null;
  @State pageIndex: number = 0;

  // ---------- 上下文与目录 ----------
  private ctx: common.UIAbilityContext | null = null;
  /** resfile 只读目录，可直接 fileIo 读取 */
  private sampleDir: string = '';
  /** picker 选中文件 / 解码产物的可写目录 */
  private cacheDir: string = '';

  /** 当前文档解码前的各页原始字节 */
  private docPages: Uint8Array[] = [];

  // ---------- 缓存与预加载 ----------
  /** 已渲染的页 PixelMap 缓存（key=页索引）。命中即可直接渲染，避免重复解码。 */
  private pixelCache: Map<number, image.PixelMap> = new Map<number, image.PixelMap>();
  /** 已渲染页的宽×高信息，供缓存命中时更新信息栏。 */
  private pageMetaCache: Map<number, string> = new Map<number, string>();
  /** 正在后台预加载的页索引集合，避免重复任务。 */
  private preloading: Set<number> = new Set<number>();
  /** 预加载任务代次：切换文档时自增，使旧任务的回调失效。 */
  private prefetchEpoch: number = 0;
  /** PixelMap 缓存上限，超过则淘汰最久未用页（防止多页 PDZ 内存暴涨）。 */
  private static readonly CACHE_LIMIT: number = 6;
  /** 淘汰顺序（最近使用在尾部）。 */
  private lruOrder: number[] = [];

  aboutToAppear(): void {
    try {
      this.ctx = this.getUIContext().getHostContext() as common.UIAbilityContext;
      if (this.ctx) {
        this.sampleDir = this.ctx.resourceDir;
        this.cacheDir = this.ctx.cacheDir + '/pdg';
        PdgApp.ensureDir(this.cacheDir);
        console.info('Index.sampleDir =', this.sampleDir);
      }
    } catch (e) {
      console.info('Index.aboutToAppear failed', String(e));
    }
  }

  // ============================================================
  // 文件选择（picker）
  // ============================================================
  private chooseDocument(): void {
    if (!this.ctx) return;
    const options = new picker.DocumentSelectOptions();
    options.maxSelectNumber = 1;
    options.fileSuffixFilters = ['.pdg', '.pdz'];
    const pv = new picker.DocumentViewPicker(this.ctx);
    pv.select(options).then((uris: Array<string>) => {
      if (uris.length === 0) {
        console.info('documentPicker.select 请选择文件');
        return;
      }
      let path: string = uris[0];
      // content:// URI 先拷贝到可写沙箱再解析
      if (path.startsWith('content://')) {
        try {
          const name: string = PdgApp.fileNameFromPath(path);
          const target: string = this.cacheDir + '/' + name;
          fileIo.copyFileSync(uris[0], target);
          path = target;
        } catch (e) {
          console.info('copy picked file failed', String(e));
        }
      }
      this.openSample(path);
    }).catch((err: BusinessError) => {
      console.info('documentPicker.select failed', JSON.stringify(err));
    });
  }

  // ============================================================
  // 核心解析入口：按扩展名区分 PDG / PDZ
  // ============================================================
  private openSample(path: string): void {
    if (!path) return;
    const lower: string = path.toLowerCase();
    this.isLoading = true;
    this.currentPixel = null;
    this.pageInfo = '';
    this.status = '正在解析: ' + PdgApp.fileNameFromPath(path);

    setTimeout(async () => {
      try {
        let list: Uint8Array[] = [];
        if (lower.endsWith('.pdz')) {
          // PDZ = zip，内含多个 PDG
          const entries: PdgEntry[] = await PdgZip.readPdgEntries(path);
          list = entries.map((e: PdgEntry): Uint8Array => e.data);
        } else if (lower.endsWith('.pdg')) {
          // 单页 PDG
          list = [PdgZip.readAllBytes(path)];
        } else {
          throw new Error('不支持的文件格式（仅 .pdg / .pdz）');
        }
        if (list.length === 0) {
          throw new Error('文件中没有可显示的 PDG 页');
        }
        // 切换文档：清空上一份文档的缓存并释放 PixelMap 资源
        this.prefetchEpoch++;
        this.clearCache();
        this.docPages = list;
        await this.showPage(0);
        this.status = PdgApp.fileNameFromPath(path) + '  ·  共 ' + list.length + ' 页';
      } catch (e) {
        this.status = '打开失败: ' + String(e);
        console.info('openSample failed', String(e));
      } finally {
        this.isLoading = false;
      }
    }, 50);
  }

  /** 解码并显示指定页（命中缓存则直接渲染） */
  private async showPage(idx: number): Promise<void> {
    if (idx < 0 || idx >= this.docPages.length) {
      return;
    }
    this.pageIndex = idx;
    const cached: image.PixelMap | undefined = this.pixelCache.get(idx);
    if (cached !== undefined) {
      // 缓存命中：免去解码与像素重建，直接渲染
      this.currentPixel = cached;
      this.touchLru(idx);
      const meta: string | undefined = this.pageMetaCache.get(idx);
      this.pageInfo = (meta ?? '') + '  ·  第 ' + (idx + 1) + '/' + this.docPages.length + ' 页';
      // 命中后继续向后预热，保持"下一页"随时可用
      this.prefetchAround(idx);
      return;
    }

    // 未命中：解码 + 重建，结果写入缓存
    const page: PdgPage = decodePdg(this.docPages[idx]);
    const pm: image.PixelMap = await PdgImage.toPixelMap(page, false);
    const meta: string = page.width + '×' + page.height + '  ' + page.format;
    this.putCache(idx, pm, meta);
    this.currentPixel = pm;
    this.pageInfo = meta + '  ·  第 ' + (idx + 1) + '/' + this.docPages.length + ' 页';
    this.prefetchAround(idx);
  }

  /**
   * 后台预热当前页的相邻页（优先下一页）。
   * 用 setTimeout 把解码放到下一个事件循环，避免阻塞点击当帧。
   */
  private prefetchAround(idx: number): void {
    const epoch: number = this.prefetchEpoch;
    // 下一页优先，其次上一页
    const order: number[] = [idx + 1, idx - 1];
    for (const target of order) {
      if (target < 0 || target >= this.docPages.length) continue;
      if (this.pixelCache.has(target) || this.preloading.has(target)) continue;
      this.preloading.add(target);
      setTimeout(async () => {
        try {
          if (epoch !== this.prefetchEpoch) return; // 文档已切换，丢弃旧任务
          if (this.pixelCache.has(target)) return;
          const page: PdgPage = decodePdg(this.docPages[target]);
          const pm: image.PixelMap = await PdgImage.toPixelMap(page, false);
          if (epoch !== this.prefetchEpoch) {
            // 文档已切换，及时释放，防止资源泄漏
            pm.release();
            return;
          }
          this.putCache(target, pm, page.width + '×' + page.height + '  ' + page.format);
          console.info('[PdgApp] prefetched page', target);
        } catch (e) {
          console.info('[PdgApp] prefetch failed', target, String(e));
        } finally {
          this.preloading.delete(target);
        }
      }, 0);
    }
  }

  /** 写入缓存并维护 LRU；超过上限则淘汰最久未使用的页。 */
  private putCache(idx: number, pm: image.PixelMap, meta: string): void {
    this.pixelCache.set(idx, pm);
    this.pageMetaCache.set(idx, meta);
    this.touchLru(idx);
    while (this.lruOrder.length > PdgReaderPage.CACHE_LIMIT) {
      const old: number | undefined = this.lruOrder.shift();
      if (old === undefined) break;
      const victim: image.PixelMap | undefined = this.pixelCache.get(old);
      if (victim !== undefined) {
        victim.release();
        this.pixelCache.delete(old);
        this.pageMetaCache.delete(old);
      }
    }
  }

  private touchLru(idx: number): void {
    const at: number = this.lruOrder.indexOf(idx);
    if (at >= 0) this.lruOrder.splice(at, 1);
    this.lruOrder.push(idx);
  }

  /** 清空全部缓存（切换文档时调用）。 */
  private clearCache(): void {
    this.pixelCache.forEach((pm: image.PixelMap) => {
      try { pm.release(); } catch (e) { /* ignore */ }
    });
    this.pixelCache.clear();
    this.pageMetaCache.clear();
    this.preloading.clear();
    this.lruOrder = [];
  }

  private prevPage(): void {
    this.showPage(this.pageIndex - 1);
  }

  private nextPage(): void {
    this.showPage(this.pageIndex + 1);
  }

  // ============================================================
  // UI 布局
  // ============================================================
  build() {
    Column() {
      // 三按钮行
      Row({space:4}) {
        Button('打开PDG文件')
          .fontSize(17)
          .type(ButtonType.Normal)
          .enabled(!this.isLoading)
          .onClick(() => this.chooseDocument())

        Button('PDG样例')
          .fontSize(17)
          .type(ButtonType.Normal)
          .enabled(!this.isLoading)
          .layoutWeight(1)
          .onClick(() => this.openSample(this.sampleDir + '/' + SAMPLE_PDG))

        Button('PDZ样例')
          .fontSize(17)
          .type(ButtonType.Normal)
          .enabled(!this.isLoading)
          .layoutWeight(1)
          .onClick(() => this.openSample(this.sampleDir + '/' + SAMPLE_PDZ))
      }
      .padding({ left: 4, right: 4, top: 4, bottom: 4 })

      // 信息栏
      Text(this.status)
        .width('100%')
        .fontSize(14)
        .fontColor('#555555')
        .padding({ left: 12, right: 12, top: 2, bottom: 2 })
      Text(this.pageInfo)
        .width('100%')
        .fontSize(14)
        .fontColor('#888888')
        .padding({ left: 12, right: 12, bottom: 2 })

      // 图片显示区（可缩放、可滚动）
      Scroll() {
        Column() {
          if (this.currentPixel !== null) {
            Image(this.currentPixel as image.PixelMap)
              .width('100%')
              .objectFit(ImageFit.Contain)
              .backgroundColor('#FFFFFF')
          } else {
            Column() {
              Text(this.isLoading ? '解析中，请稍候…' : '暂无图像')
                .fontSize(18)
                .fontColor('#999999')
            }
            .width('100%')
            .height('100%')
            .justifyContent(FlexAlign.Center)
          }
        }
        .width('100%')
      }
      .width('100%')
      .layoutWeight(1)
      .align(Alignment.Top)

      // 翻页栏
      Row({space:4}) {
        Button('上一页')
          .fontSize(17)
          .type(ButtonType.Normal)
          .layoutWeight(1)
          .enabled(!this.isLoading && this.pageIndex > 0)
          .onClick(() => this.prevPage())

        Text((this.pageIndex + 1) + ' / ' + this.docPages.length)
          .fontSize(17)
          .fontColor('#333333')
          .padding({ left: 8, right: 8 })

        Button('下一页')
          .fontSize(17)
          .type(ButtonType.Normal)
          .layoutWeight(1)
          .enabled(!this.isLoading && this.pageIndex < this.docPages.length - 1)
          .onClick(() => this.nextPage())
      }
      .padding({ left: 4, right: 4, top: 4, bottom: 8 })
    }
    .width('100%')
    .height('100%')
  }
}

/** 工具辅助类。 */
class PdgApp {
  static ensureDir(dirPath: string): void {
    try {
      const stat = fileIo.statSync(dirPath);
      if (stat.isDirectory()) return;
    } catch (e) { /* not exists */ }
    try { fileIo.mkdirSync(dirPath); } catch (e) { /* exists */ }
  }

  static fileNameFromPath(p: string): string {
    const idx: number = Math.max(p.lastIndexOf('/'), p.lastIndexOf('\\'));
    return idx >= 0 ? p.substring(idx + 1) : p;
  }
}
