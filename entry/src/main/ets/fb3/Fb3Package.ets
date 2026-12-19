import { zlib, BusinessError } from '@kit.BasicServicesKit';
import { fileIo } from '@kit.CoreFileKit';
import { Fb3Xml, Fb3XmlNode } from './Fb3Xml';

/**
 * FB3 使用 OPC（Open Packaging Conventions）容器，本质上是一个 ZIP 包。
 * 该模块只负责“包层”：解压、Content_Types、Relationships、部件定位与读取。
 * 内容层（元数据 / 正文）由 Fb3Extractor、Fb3ToHtml 处理。
 *
 * 参考：crengine-ng 0.9.15 中 lvopc.cpp / fb3fmt.cpp 的实现。
 */

export const FB3_BODY_CONTENT_TYPE: string = 'application/fb3-body+xml';
export const FB3_DESCRIPTION_CONTENT_TYPE: string = 'application/fb3-description+xml';
export const FB3_CORE_CONTENT_TYPE: string = 'application/vnd.openxmlformats-package.core-properties+xml';
export const FB3_COVER_RELATION: string =
  'http://schemas.openxmlformats.org/package/2006/relationships/metadata/thumbnail';
export const FB3_IMAGE_RELATION: string =
  'http://www.fictionbook.org/FictionBook3/relationships/image';
export const FB3_BODY_RELATION: string =
  'http://www.fictionbook.org/FictionBook3/relationships/body';
export const FB3_BOOK_RELATION: string =
  'http://www.fictionbook.org/FictionBook3/relationships/Book';

const CONTENT_TYPES_PART: string = '[Content_Types].xml';
const ROOT_RELS_PART: string = '_rels/.rels';

/** .rels 中的一条 Relationship。 */
export class Fb3Relation {
  id: string = '';
  type: string = '';
  target: string = '';
  targetMode: string = '';

  isExternal(): boolean {
    return this.targetMode === 'External' || this.target.indexOf(':') >= 0;
  }
}

export class Fb3Package {
  /** 解压后的根目录（沙箱路径）。 */
  rootDir: string = '';
  /** ContentType -> 部件名（不带前导斜杠）。 */
  private contentTypes: Map<string, string> = new Map<string, string>();
  /** 部件名 -> 该部件的 Relationship 列表。 */
  private relationCache: Map<string, Fb3Relation[]> = new Map<string, Fb3Relation[]>();

  constructor(rootDir: string) {
    this.rootDir = rootDir;
    this.readContentTypes();
  }

  /**
   * 把 FB3（ZIP 容器）解压到沙箱目录并打开。
   * 注意：zlib.decompressFile 要求输入文件路径以 .zip 结尾，且输出目录必须已存在；
   * 因此上层需要先把 resfile / 用户选择的 .fb3 复制成沙箱中的 .zip 文件。
   */
  static async unpack(zipPath: string, outDir: string): Promise<Fb3Package> {
    FileUtil.ensureDir(outDir);
    const options: zlib.Options = { level: zlib.CompressLevel.COMPRESS_LEVEL_DEFAULT_COMPRESSION };
    await zlib.decompressFile(zipPath, outDir, options);
    return new Fb3Package(outDir);
  }

  /** 读取 [Content_Types].xml，建立 ContentType -> PartName 映射。 */
  private readContentTypes(): void {
    const path: string = this.fullPath(CONTENT_TYPES_PART);
    const root: Fb3XmlNode | null = Fb3Xml.parseFile(path);
    if (root === null) {
      return;
    }
    const types: Fb3XmlNode | null = root.child('Types');
    if (types === null) {
      return;
    }
    for (const node of types.childrenNamed('Override')) {
      const part: string = Fb3Package.normalizePart(node.getAttr('PartName'));
      const contentType: string = node.getAttr('ContentType');
      if (part.length > 0 && contentType.length > 0) {
        this.contentTypes.set(contentType, part);
      }
    }
  }

  /** 统一部件名：去掉前导 '/' 与 '\'，反斜杠转正斜杠。 */
  static normalizePart(part: string): string {
    let result: string = part.trim().replace(/\\/g, '/');
    while (result.startsWith('/')) {
      result = result.substring(1);
    }
    return result;
  }

  /** 得到沙箱中的完整路径。 */
  fullPath(part: string): string {
    return this.rootDir + '/' + Fb3Package.normalizePart(part);
  }

  /** 供 HTML 引用的相对路径（相对解压根目录）。 */
  relativePath(part: string): string {
    return Fb3Package.normalizePart(part);
  }

  /** 部件是否存在。 */
  exists(part: string): boolean {
    if (part.length === 0) {
      return false;
    }
    try {
      fileIo.statSync(this.fullPath(part));
      return true;
    } catch (e) {
      return false;
    }
  }

  /** 读取部件为文本（FB3 XML 均为 UTF-8）。 */
  readText(part: string): string {
    if (part.length === 0) {
      return '';
    }
    return Fb3Xml.readText(this.fullPath(part));
  }

  /** 读取部件为 XML 节点树。 */
  readXml(part: string): Fb3XmlNode | null {
    if (part.length === 0) {
      return null;
    }
    return Fb3Xml.parseFile(this.fullPath(part));
  }

  /** 读取图片等二进制部件。 */
  readBytes(part: string): Uint8Array | null {
    if (part.length === 0) {
      return null;
    }
    const buffer: ArrayBuffer | null = Fb3Xml.readArrayBuffer(this.fullPath(part));
    return buffer === null ? null : new Uint8Array(buffer);
  }

  /** 按 ContentType 查找部件名；找不到时用规范默认路径兜底。 */
  partNameFor(contentType: string): string {
    const declared: string | undefined = this.contentTypes.get(contentType);
    if (declared !== undefined && declared.length > 0) {
      return Fb3Package.normalizePart(declared);
    }
    if (contentType === FB3_BODY_CONTENT_TYPE && this.exists('fb3/body.xml')) {
      return 'fb3/body.xml';
    }
    if (contentType === FB3_DESCRIPTION_CONTENT_TYPE && this.exists('fb3/description.xml')) {
      return 'fb3/description.xml';
    }
    if (contentType === FB3_CORE_CONTENT_TYPE && this.exists('fb3/meta/core.xml')) {
      return 'fb3/meta/core.xml';
    }
    return '';
  }

  bodyPartName(): string {
    return this.partNameFor(FB3_BODY_CONTENT_TYPE);
  }

  descriptionPartName(): string {
    return this.partNameFor(FB3_DESCRIPTION_CONTENT_TYPE);
  }

  corePartName(): string {
    return this.partNameFor(FB3_CORE_CONTENT_TYPE);
  }

  /**
   * 读取某个部件的 .rels。
   * 例如 fb3/body.xml -> fb3/_rels/body.xml.rels；包根 -> _rels/.rels。
   */
  private relationsOf(sourcePart: string): Fb3Relation[] {
    const key: string = sourcePart.length === 0 ? '/' : Fb3Package.normalizePart(sourcePart);
    const cached: Fb3Relation[] | undefined = this.relationCache.get(key);
    if (cached !== undefined) {
      return cached;
    }

    const relsPart: string = key.length === 0 || key === '/'
      ? ROOT_RELS_PART
      : Fb3Package.dirOf(key) + '_rels/' + Fb3Package.fileNameOf(key) + '.rels';

    const result: Fb3Relation[] = [];
    const root: Fb3XmlNode | null = this.readXml(relsPart);
    if (root !== null) {
      const list: Fb3XmlNode | null = root.child('Relationships');
      if (list !== null) {
        for (const node of list.childrenNamed('Relationship')) {
          const relation = new Fb3Relation();
          relation.id = node.getAttr('Id');
          relation.type = node.getAttr('Type');
          relation.target = this.resolveTarget(key, node.getAttr('Target'));
          relation.targetMode = node.getAttr('TargetMode');
          result.push(relation);
        }
      }
    }
    this.relationCache.set(key, result);
    return result;
  }

  /** 取第一条指定类型 / Id 的关系。 */
  relation(sourcePart: string, type: string, id: string = ''): Fb3Relation | null {
    for (const rel of this.relationsOf(sourcePart)) {
      if (rel.type !== type) {
        continue;
      }
      if (id.length > 0 && rel.id !== id) {
        continue;
      }
      return rel;
    }
    return null;
  }

  /** 取指定关系指向的部件名（外部关系返回空串）。 */
  relatedPartName(sourcePart: string, type: string, id: string = ''): string {
    const rel: Fb3Relation | null = this.relation(sourcePart, type, id);
    if (rel === null || rel.isExternal()) {
      return '';
    }
    return Fb3Package.normalizePart(rel.target);
  }

  /** 解析 .rels 的 Target：绝对路径去 '/'，相对路径与源部件目录拼接。 */
  private resolveTarget(sourcePart: string, target: string): string {
    if (target.length === 0 || target.startsWith('#') || target.indexOf(':') >= 0) {
      return target;
    }
    let value: string = target.replace(/\\/g, '/');
    if (value.startsWith('/')) {
      return value.substring(1);
    }
    const baseDir: string = sourcePart.length === 0 || sourcePart === '/'
      ? ''
      : Fb3Package.dirOf(sourcePart);
    const combined: string = baseDir.length === 0 ? value : baseDir + value;

    // 处理 ./ 与 ../，不引入相对路径穿越到解压根目录之外。
    const segments: string[] = combined.split('/');
    const stack: string[] = [];
    for (const seg of segments) {
      if (seg === '' || seg === '.') {
        continue;
      }
      if (seg === '..') {
        if (stack.length > 0) {
          stack.pop();
        }
        continue;
      }
      stack.push(seg);
    }
    return stack.join('/');
  }

  /** 封面部件：优先包根 thumbnail 关系，其次 description 的 thumbnail，最后按文件名猜测。 */
  coverPartName(): string {
    let cover: string = this.relatedPartName('', FB3_COVER_RELATION);
    if (cover.length === 0) {
      cover = this.relatedPartName(this.descriptionPartName(), FB3_COVER_RELATION);
    }
    if (cover.length === 0) {
      const candidates: string[] = ['fb3/img/cover.jpg', 'fb3/img/cover.png', 'fb3/cover.jpg'];
      for (const candidate of candidates) {
        if (this.exists(candidate)) {
          return candidate;
        }
      }
    }
    return cover;
  }

  /**
   * 解析正文 <image src="rIdN"> 或 xlink:href 指向的图片部件。
   * FB3 的图片引用的是 .rels 中的 Id，而不是直接的文件名。
   */
  imagePartName(src: string, bodyPart: string): string {
    let id: string = src.trim();
    if (id.startsWith('#')) {
      id = id.substring(1);
    }
    if (id.length === 0) {
      return '';
    }

    const related: string = this.relatedPartName(bodyPart, FB3_IMAGE_RELATION, id);
    if (related.length > 0) {
      return related;
    }

    // 兜底：某些生成器直接写相对路径 / 绝对部件名。
    const normalized: string = Fb3Package.normalizePart(id);
    if (this.exists(normalized)) {
      return normalized;
    }
    const relative: string = Fb3Package.normalizePart(Fb3Package.dirOf(bodyPart) + id);
    if (this.exists(relative)) {
      return relative;
    }
    return '';
  }

  private static dirOf(part: string): string {
    const normalized: string = Fb3Package.normalizePart(part);
    const idx: number = normalized.lastIndexOf('/');
    return idx >= 0 ? normalized.substring(0, idx + 1) : '';
  }

  private static fileNameOf(part: string): string {
    const normalized: string = Fb3Package.normalizePart(part);
    const idx: number = normalized.lastIndexOf('/');
    return idx >= 0 ? normalized.substring(idx + 1) : normalized;
  }
}

/** 沙箱目录辅助（与 fb2/FileUtil 类似，独立实现避免耦合）。 */
export class FileUtil {
  static ensureDir(path: string): void {
    if (path.length === 0) {
      return;
    }
    try {
      fileIo.mkdirSync(path);
    } catch (e) {
      const err = e as BusinessError;
      // 目录已存在时忽略，其余情况仅记录日志，交由后续文件操作报错。
      console.info('Fb3Package.ensureDir: ' + path + ' -> ' + err.message);
    }
  }

  static fileNameFromPath(path: string): string {
    const idx: number = Math.max(path.lastIndexOf('/'), path.lastIndexOf('\\'));
    return idx >= 0 ? path.substring(idx + 1) : path;
  }

  /** 去掉 file picker 可能返回的 file:// 前缀。 */
  static plainPath(uri: string): string {
    if (uri.startsWith('file://')) {
      return uri.substring('file://'.length);
    }
    return uri;
  }
}
