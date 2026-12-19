import { MmapNode } from './MmapParser';

/**
 * 脑图布局：MindManager 默认的「平衡导图」布局。
 *
 * 步骤：
 *   1. measure：按字号逐字估算文字宽度并折行，得到每个节点盒子尺寸；
 *   2. calcHeight：自底向上算每棵子树占用的纵向高度；
 *   3. 根主题居中，其下级按子树高度贪心分配到左右两侧，再自顶向下摆放；
 *   4. 归一化坐标到 (0,0) 起始，返回画布尺寸。
 *
 * 之所以左右分置：单侧树在 200+ 节点的导图里会被拉成上万像素的长条，
 * 手机上几乎无法浏览；左右平衡后宽高比接近方形。
 */

const PAD_X: number = 12;
const PAD_Y: number = 8;
const GAP_X: number = 46;
const GAP_Y: number = 14;
const MAX_TEXT_W: number = 240;
const MIN_W: number = 44;
const LINE_RATE: number = 1.35;

/** 画布尺寸。 */
export class MmapSize {
  width: number = 0;
  height: number = 0;

  constructor(width: number, height: number) {
    this.width = width;
    this.height = height;
  }
}

/** 坐标包围盒（内部使用）。 */
class MmapBounds {
  minX: number = 0;
  minY: number = 0;
  maxX: number = 0;
  maxY: number = 0;
  inited: boolean = false;
}

export class MmapLayout {

  /** 计算整棵树布局（会改写节点坐标），返回画布尺寸（像素）。 */
  static run(root: MmapNode): MmapSize {
    MmapLayout.measure(root);
    root.subH = MmapLayout.calcHeight(root);

    // 根的下级按子树高度贪心分到左右两侧
    const right: MmapNode[] = [];
    const left: MmapNode[] = [];
    let rightH: number = 0;
    let leftH: number = 0;
    for (let i = 0; i < root.children.length; i++) {
      const child: MmapNode = root.children[i];
      if (rightH <= leftH) {
        right.push(child);
        rightH += child.subH + GAP_Y;
      } else {
        left.push(child);
        leftH += child.subH + GAP_Y;
      }
    }
    rightH = right.length > 0 ? rightH - GAP_Y : 0;
    leftH = left.length > 0 ? leftH - GAP_Y : 0;

    const centerY: number = Math.max(rightH, leftH) / 2;
    root.x = 0;
    root.y = centerY - root.h / 2;

    let ty: number = centerY - rightH / 2;
    for (let i = 0; i < right.length; i++) {
      const child: MmapNode = right[i];
      child.x = root.x + root.w + GAP_X;
      MmapLayout.placeSide(child, ty, 1);
      ty += child.subH + GAP_Y;
    }

    ty = centerY - leftH / 2;
    for (let i = 0; i < left.length; i++) {
      const child: MmapNode = left[i];
      child.x = root.x - GAP_X - child.w;
      MmapLayout.placeSide(child, ty, -1);
      ty += child.subH + GAP_Y;
    }

    // 归一化：把左上角移到 (0,0)，渲染侧只需加边距
    const bounds: MmapBounds = new MmapBounds();
    MmapLayout.collectBounds(root, bounds);
    const dx: number = -bounds.minX;
    const dy: number = -bounds.minY;
    MmapLayout.shift(root, dx, dy);
    return new MmapSize(bounds.maxX - bounds.minX, bounds.maxY - bounds.minY);
  }

  /** 节点字号（px）：优先用文档里的字号（pt），否则按层级给默认值。 */
  static fontSizeOf(node: MmapNode): number {
    let px: number = 0;
    if (node.style.fontSize > 0) {
      px = node.style.fontSize * 96 / 72;
    }
    if (px <= 0) {
      if (node.depth === 0) {
        px = 20;
      } else if (node.depth === 1) {
        px = 15;
      } else {
        px = 13;
      }
    }
    if (px < 11) {
      px = 11;
    }
    if (px > 26) {
      px = 26;
    }
    return Math.round(px);
  }

  private static measure(node: MmapNode): void {
    const px: number = MmapLayout.fontSizeOf(node);
    node.fontSizePx = px;
    const text: string = node.text.length > 0 ? node.text : '(未命名)';
    node.lines = MmapLayout.wrap(text, px, MAX_TEXT_W);

    let maxLineW: number = 0;
    for (let i = 0; i < node.lines.length; i++) {
      const lw: number = MmapLayout.textWidth(node.lines[i], px);
      if (lw > maxLineW) {
        maxLineW = lw;
      }
    }
    node.w = Math.max(MIN_W, Math.round(maxLineW + PAD_X * 2));
    node.h = Math.round(node.lines.length * px * LINE_RATE + PAD_Y * 2);

    for (let i = 0; i < node.children.length; i++) {
      MmapLayout.measure(node.children[i]);
    }
  }

  private static calcHeight(node: MmapNode): number {
    if (node.children.length === 0) {
      return node.h;
    }
    let total: number = 0;
    for (let i = 0; i < node.children.length; i++) {
      const child: MmapNode = node.children[i];
      child.subH = MmapLayout.calcHeight(child);
      total += child.subH;
    }
    total += GAP_Y * (node.children.length - 1);
    return Math.max(node.h, total);
  }

  /**
   * 摆放一棵子树。
   * dir = 1：向右展开（子节点在父节点右侧）；dir = -1：向左展开（镜像）。
   */
  private static placeSide(node: MmapNode, top: number, dir: number): void {
    node.y = top + (node.subH - node.h) / 2;
    let cy: number = top;
    for (let i = 0; i < node.children.length; i++) {
      const child: MmapNode = node.children[i];
      child.x = dir > 0 ? node.x + node.w + GAP_X : node.x - GAP_X - child.w;
      MmapLayout.placeSide(child, cy, dir);
      cy += child.subH + GAP_Y;
    }
  }

  private static collectBounds(node: MmapNode, b: MmapBounds): void {
    if (!b.inited) {
      b.minX = node.x;
      b.minY = node.y;
      b.maxX = node.x + node.w;
      b.maxY = node.y + node.h;
      b.inited = true;
    } else {
      if (node.x < b.minX) {
        b.minX = node.x;
      }
      if (node.y < b.minY) {
        b.minY = node.y;
      }
      if (node.x + node.w > b.maxX) {
        b.maxX = node.x + node.w;
      }
      if (node.y + node.h > b.maxY) {
        b.maxY = node.y + node.h;
      }
    }
    for (let i = 0; i < node.children.length; i++) {
      MmapLayout.collectBounds(node.children[i], b);
    }
  }

  private static shift(node: MmapNode, dx: number, dy: number): void {
    node.x += dx;
    node.y += dy;
    for (let i = 0; i < node.children.length; i++) {
      MmapLayout.shift(node.children[i], dx, dy);
    }
  }

  // ============================================================
  // 文字宽度估算与折行
  // ============================================================

  /** 单字宽度估算：中日韩等全角字符按 1 em，西文按经验比例。 */
  private static charWidth(ch: string, px: number): number {
    const code: number = ch.charCodeAt(0);
    if (code === 32) {
      return px * 0.3;
    }
    if (code >= 0x2e80) {
      return px;
    }
    if (code >= 65 && code <= 90) {
      return px * 0.64;
    }
    if (code >= 97 && code <= 122) {
      return px * 0.55;
    }
    if (code >= 48 && code <= 57) {
      return px * 0.56;
    }
    return px * 0.5;
  }

  private static textWidth(text: string, px: number): number {
    let w: number = 0;
    for (let i = 0; i < text.length; i++) {
      const code: number = text.charCodeAt(i);
      if (code >= 0xd800 && code <= 0xdbff && i + 1 < text.length) {
        w += px;
        i++;
        continue;
      }
      w += MmapLayout.charWidth(text.charAt(i), px);
    }
    return w;
  }

  /** 按最大像素宽度折行；显式换行符也分段。 */
  private static wrap(text: string, px: number, maxW: number): string[] {
    const lines: string[] = [];
    const paragraphs: string[] = text.split('\n');
    for (let p = 0; p < paragraphs.length; p++) {
      const para: string = paragraphs[p];
      if (para.length === 0) {
        lines.push('');
        continue;
      }
      let cur: string = '';
      let curW: number = 0;
      for (let i = 0; i < para.length; i++) {
        const code: number = para.charCodeAt(i);
        let ch: string = para.charAt(i);
        let step: number = 1;
        if (code >= 0xd800 && code <= 0xdbff && i + 1 < para.length) {
          ch = para.substring(i, i + 2);
          step = 2;
        }
        const cw: number = code >= 0x2e80 ? px : MmapLayout.charWidth(ch, px);
        if (curW + cw > maxW && cur.length > 0) {
          lines.push(cur);
          cur = '';
          curW = 0;
        }
        cur += ch;
        curW += cw;
        i += step - 1;
      }
      lines.push(cur);
    }
    if (lines.length === 0) {
      lines.push('');
    }
    return lines;
  }
}
