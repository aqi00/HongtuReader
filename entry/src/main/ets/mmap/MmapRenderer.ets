import { MmapDocument, MmapNode } from './MmapParser';
import { MmapLayout, MmapSize } from './MmapLayout';

/**
 * 把解析好的 MMAP 数据渲染成 HTML（两个视图）：
 *   - 大纲视图：可展开/折叠的树形列表，保留主题字体颜色、字号、加粗等样式；
 *   - 脑图视图：自绘 SVG 逻辑结构图（可缩放、可平移）。
 *
 * 生成的 HTML 写入沙箱文件后由 ArkWeb 以 file:// 加载。
 * 之所以不用 loadData：data: URL 不编码 '#'，会被 CSS 颜色值里的 '#' 截断导致白屏。
 */

const FONT_STACK: string = "-apple-system,'HarmonyOS Sans','Noto Sans SC',Roboto,sans-serif";
const MAP_MARGIN: number = 24;

export class MmapRenderer {

  /** 渲染主视图。mapView=true 输出脑图，否则输出大纲。 */
  static render(doc: MmapDocument, mapView: boolean, fileName: string): string {
    const root: MmapNode | null = doc.root;
    if (root === null) {
      return MmapRenderer.renderError('文档中没有主题节点');
    }
    const title: string = doc.title.length > 0 ? doc.title : fileName;
    const subtitle: string = doc.topicCount + ' 个主题 · ' + (doc.maxDepth + 1) + ' 层';
    if (mapView) {
      return MmapRenderer.renderMapPage(root, title, subtitle);
    }
    return MmapRenderer.renderOutlinePage(root, title, subtitle);
  }

  // ============================================================
  // 大纲视图
  // ============================================================

  private static renderOutlinePage(root: MmapNode, title: string, subtitle: string): string {
    const parts: string[] = [];
    parts.push(MmapRenderer.pageHead(title, MmapRenderer.outlineCss()));
    parts.push('<div class="bar">');
    parts.push('<div class="ttl">' + MmapRenderer.esc(title) + '</div>');
    parts.push('<div class="sub">' + MmapRenderer.esc(subtitle) + '</div>');
    parts.push('<div class="ops"><button onclick="expandAll()">全部展开</button>' +
      '<button onclick="collapseAll()">全部折叠</button></div>');
    parts.push('</div>');
    parts.push('<div class="tree">');
    MmapRenderer.buildOutline(root, parts);
    parts.push('</div>');
    parts.push('<script>');
    parts.push('function toggleNode(row){var n=row.parentNode;' +
      'if(n.className.indexOf("leaf")>=0)return;' +
      'if(n.className.indexOf("collapsed")>=0){n.className=n.className.replace(" collapsed","");}' +
      'else{n.className=n.className+" collapsed";}}');
    parts.push('function expandAll(){var a=document.querySelectorAll(".node");' +
      'for(var i=0;i<a.length;i++){a[i].className=a[i].className.replace(" collapsed","");}}');
    parts.push('function collapseAll(){var a=document.querySelectorAll(".node");' +
      'for(var i=0;i<a.length;i++){if(a[i].className.indexOf("leaf")<0&&a[i].className.indexOf("collapsed")<0)' +
      '{a[i].className=a[i].className+" collapsed";}}}');
    parts.push('</script>');
    parts.push('</body></html>');
    return parts.join('');
  }

  private static buildOutline(node: MmapNode, out: string[]): void {
    const leaf: boolean = node.children.length === 0;
    let cls: string = 'node d' + Math.min(node.depth, 4);
    if (leaf) {
      cls += ' leaf';
    } else if (node.collapsed) {
      cls += ' collapsed';
    }
    out.push('<div class="' + cls + '">');
    out.push('<div class="row" onclick="toggleNode(this)">');
    out.push('<span class="tw"></span>');
    out.push('<span class="tx" style="' + MmapRenderer.inlineStyle(node) + '">' +
      MmapRenderer.esc(node.text.length > 0 ? node.text : '(未命名)') + '</span>');
    if (node.priority > 0) {
      out.push('<span class="bd prio">P' + node.priority + '</span>');
    }
    if (node.progress >= 0) {
      out.push('<span class="bd prog">' + node.progress + '%</span>');
    }
    for (let i = 0; i < node.icons.length; i++) {
      out.push('<span class="bd icon">' + MmapRenderer.esc(node.icons[i]) + '</span>');
    }
    if (node.hyperlink.length > 0) {
      out.push('<span class="bd link" title="' + MmapRenderer.escAttr(node.hyperlink) + '">链接</span>');
    }
    out.push('</div>');
    if (!leaf) {
      out.push('<div class="kids">');
      for (let i = 0; i < node.children.length; i++) {
        MmapRenderer.buildOutline(node.children[i], out);
      }
      out.push('</div>');
    }
    out.push('</div>');
  }

  /** 主题文字的内联样式（颜色/字号/加粗/斜体/下划线/删除线）。 */
  private static inlineStyle(node: MmapNode): string {
    const px: number = MmapLayout.fontSizeOf(node);
    let css: string = 'font-size:' + px + 'px;';
    if (node.depth === 0) {
      css += 'color:#ffffff;font-weight:600;';
    } else {
      if (node.style.color.length > 0) {
        css += 'color:' + node.style.color + ';';
      }
      if (node.style.bold) {
        css += 'font-weight:600;';
      }
    }
    if (node.style.italic) {
      css += 'font-style:italic;';
    }
    const deco: string[] = [];
    if (node.style.underline) {
      deco.push('underline');
    }
    if (node.style.strike) {
      deco.push('line-through');
    }
    if (deco.length > 0) {
      css += 'text-decoration:' + deco.join(' ') + ';';
    }
    return css;
  }

  private static outlineCss(): string {
    return 'html,body{margin:0;padding:0}' +
      'body{font-family:' + FONT_STACK + ';background:#f7f8fa;color:#222}' +
      '.bar{position:sticky;top:0;z-index:9;display:flex;flex-wrap:wrap;align-items:center;gap:8px;' +
      'padding:10px 14px;background:#ffffff;border-bottom:1px solid #e3e8ef}' +
      '.ttl{font-size:15px;font-weight:600;color:#1f2d3d;overflow:hidden;text-overflow:ellipsis;white-space:nowrap}' +
      '.sub{font-size:11px;color:#8a94a6;flex:1 1 auto;white-space:nowrap}' +
      '.ops{display:flex;gap:6px}' +
      '.ops button{font-size:11px;padding:4px 8px;border:1px solid #cfd8e3;border-radius:12px;' +
      'background:#fff;color:#3d4a5c}' +
      '.tree{padding:10px 12px 40px 12px}' +
      '.node{margin:1px 0}' +
      '.row{display:flex;align-items:flex-start;gap:6px;padding:4px 8px;border-radius:8px}' +
      '.node.d0>.row{background:#1f5fa8;padding:9px 12px;border-radius:10px;margin-bottom:4px}' +
      '.node.d1>.row{background:#e9f2fc}' +
      '.node.d2>.row{background:#fdf1e3}' +
      '.node.d3>.row{background:#eaf6ee}' +
      '.node.d4>.row{background:#f6edf8}' +
      '.tw{flex:0 0 auto;width:12px;font-size:10px;line-height:18px;color:#7b8794;text-align:center}' +
      '.node.d0>.tw{color:#cfe0f5}' +
      '.node.leaf>.row>.tw::before{content:"·"}' +
      '.node.collapsed>.row>.tw::before{content:"\\25B8"}' +
      '.node:not(.collapsed):not(.leaf)>.row>.tw::before{content:"\\25BE"}' +
      '.tx{flex:1 1 auto;line-height:1.5;word-break:break-word}' +
      '.kids{margin-left:13px;padding-left:9px;border-left:1px dashed #cfd8e3}' +
      '.node.collapsed>.kids{display:none}' +
      '.bd{flex:0 0 auto;font-size:10px;line-height:16px;padding:0 5px;border-radius:8px;' +
      'background:#eef2f7;color:#5a6b82;margin-top:2px}' +
      '.bd.prio{background:#fde8e8;color:#c0392b}' +
      '.bd.prog{background:#e6f6ec;color:#1e8449}' +
      '.bd.link{background:#e8f0fb;color:#1f5fa8}';
  }

  // ============================================================
  // 脑图视图
  // ============================================================

  private static renderMapPage(root: MmapNode, title: string, subtitle: string): string {
    const size: MmapSize = MmapLayout.run(root);
    const canvasW: number = Math.round(size.width + MAP_MARGIN * 2);
    const canvasH: number = Math.round(size.height + MAP_MARGIN * 2);
    const rootCx: number = Math.round(root.x + root.w / 2 + MAP_MARGIN);
    const rootCy: number = Math.round(root.y + root.h / 2 + MAP_MARGIN);

    const parts: string[] = [];
    parts.push(MmapRenderer.pageHead(title, MmapRenderer.mapCss()));
    parts.push('<div class="bar">');
    parts.push('<div class="ttl">' + MmapRenderer.esc(title) + '</div>');
    parts.push('<div class="sub">' + MmapRenderer.esc(subtitle) + '</div>');
    parts.push('<div class="ops"><button onclick="zoomBy(0.8)">－</button>' +
      '<button onclick="zoomBy(1.25)">＋</button>' +
      '<button onclick="zoomFit()">适应</button>' +
      '<button onclick="zoomReset()">1:1</button></div>');
    parts.push('</div>');
    parts.push('<div id="vp"><svg id="mm" xmlns="http://www.w3.org/2000/svg" viewBox="0 0 ' +
      canvasW + ' ' + canvasH + '" width="' + canvasW + '" height="' + canvasH + '">');
    parts.push('<g transform="translate(' + MAP_MARGIN + ',' + MAP_MARGIN + ')">');

    // 先画连线，再画节点，避免连线压住节点
    parts.push('<g fill="none" stroke-linecap="round">');
    MmapRenderer.buildLinks(root, parts);
    parts.push('</g>');
    MmapRenderer.buildNodes(root, parts);
    parts.push('</g></svg></div>');

    parts.push('<script>');
    parts.push('var W=' + canvasW + ',H=' + canvasH + ',K=1,MINK=0.15,MAXK=6;');
    parts.push('var RX=' + rootCx + ',RY=' + rootCy + ';');
    parts.push('function applyZoom(){var s=document.getElementById("mm");' +
      's.setAttribute("width",Math.round(W*K));s.setAttribute("height",Math.round(H*K));}');
    parts.push('function zoomBy(f){K=Math.min(MAXK,Math.max(MINK,K*f));applyZoom();}');
    parts.push('function zoomReset(){K=1;applyZoom();centerRoot();}');
    parts.push('function zoomFit(){var vp=document.getElementById("vp");' +
      'var kx=(vp.clientWidth-10)/W,ky=(vp.clientHeight-10)/H;' +
      'K=Math.min(kx,ky);if(K>1)K=1;if(K<MINK)K=MINK;' +
      'applyZoom();vp.scrollLeft=0;vp.scrollTop=0;}');
    parts.push('function centerRoot(){var vp=document.getElementById("vp");' +
      'vp.scrollLeft=RX*K-vp.clientWidth/2;vp.scrollTop=RY*K-vp.clientHeight/2;}');
    parts.push('function zoomInitial(){var vp=document.getElementById("vp");' +
      'var k=(vp.clientWidth-10)/W;if(k>1)k=1;if(k<0.5)k=0.5;if(k<MINK)k=MINK;' +
      'K=k;applyZoom();centerRoot();}');
    parts.push('window.addEventListener("load",function(){zoomInitial();});');
    parts.push('zoomInitial();');
    parts.push('</script>');
    parts.push('</body></html>');
    return parts.join('');
  }

  private static buildLinks(node: MmapNode, out: string[]): void {
    for (let i = 0; i < node.children.length; i++) {
      const child: MmapNode = node.children[i];
      // 子节点可能在父节点右侧（常规）或左侧（平衡布局的左半边）
      const toLeft: boolean = child.x + child.w <= node.x + 0.5;
      const sx: number = toLeft ? node.x : node.x + node.w;
      const sy: number = node.y + node.h / 2;
      const ex: number = toLeft ? child.x + child.w : child.x;
      const ey: number = child.y + child.h / 2;
      const dx: number = Math.max(18, Math.abs(ex - sx) * 0.5);
      const c1x: number = toLeft ? sx - dx : sx + dx;
      const c2x: number = toLeft ? ex + dx : ex - dx;
      const d: string = 'M' + MmapRenderer.n2(sx) + ' ' + MmapRenderer.n2(sy) +
        ' C' + MmapRenderer.n2(c1x) + ' ' + MmapRenderer.n2(sy) +
        ' ' + MmapRenderer.n2(c2x) + ' ' + MmapRenderer.n2(ey) +
        ' ' + MmapRenderer.n2(ex) + ' ' + MmapRenderer.n2(ey);
      out.push('<path d="' + d + '" stroke="' + MmapRenderer.linkColor(child.depth) +
        '" stroke-width="' + (child.depth <= 1 ? 2 : 1.4) + '"/>');
      MmapRenderer.buildLinks(child, out);
    }
  }

  private static buildNodes(node: MmapNode, out: string[]): void {
    const rx: number = node.depth === 0 ? 14 : 8;
    out.push('<g class="nd">');
    out.push('<rect x="' + MmapRenderer.n2(node.x) + '" y="' + MmapRenderer.n2(node.y) +
      '" width="' + MmapRenderer.n2(node.w) + '" height="' + MmapRenderer.n2(node.h) +
      '" rx="' + rx + '" fill="' + MmapRenderer.fillColor(node.depth) +
      '" stroke="' + MmapRenderer.strokeColor(node.depth) + '" stroke-width="1.2"/>');

    const lineH: number = node.fontSizePx * 1.35;
    const contentTop: number = node.y + (node.h - node.lines.length * lineH) / 2;
    const cx: number = node.x + node.w / 2;
    let color: string = '#222222';
    if (node.depth === 0) {
      color = '#ffffff';
    } else if (node.style.color.length > 0) {
      color = node.style.color;
    }
    const weight: string = (node.depth === 0 || node.style.bold) ? '600' : '400';
    const italic: string = node.style.italic ? 'italic' : 'normal';
    for (let i = 0; i < node.lines.length; i++) {
      if (node.lines[i].length === 0) {
        continue;
      }
      const baseline: number = contentTop + lineH * i + node.fontSizePx * 0.95;
      let deco: string = '';
      if (node.style.underline && node.style.strike) {
        deco = ' text-decoration="underline line-through"';
      } else if (node.style.underline) {
        deco = ' text-decoration="underline"';
      } else if (node.style.strike) {
        deco = ' text-decoration="line-through"';
      }
      out.push('<text x="' + MmapRenderer.n2(cx) + '" y="' + MmapRenderer.n2(baseline) +
        '" font-family="' + MmapRenderer.escAttr(FONT_STACK) + '" font-size="' + node.fontSizePx +
        '" font-weight="' + weight + '" font-style="' + italic + '"' + deco +
        ' fill="' + color + '" text-anchor="middle">' + MmapRenderer.esc(node.lines[i]) + '</text>');
    }
    out.push('</g>');

    for (let i = 0; i < node.children.length; i++) {
      MmapRenderer.buildNodes(node.children[i], out);
    }
  }

  private static fillColor(depth: number): string {
    if (depth === 0) {
      return '#1f5fa8';
    }
    if (depth === 1) {
      return '#e9f2fc';
    }
    if (depth === 2) {
      return '#fdf1e3';
    }
    if (depth === 3) {
      return '#eaf6ee';
    }
    return '#f6edf8';
  }

  private static strokeColor(depth: number): string {
    if (depth === 0) {
      return '#1f5fa8';
    }
    if (depth === 1) {
      return '#8fb9e3';
    }
    if (depth === 2) {
      return '#e8be8b';
    }
    if (depth === 3) {
      return '#9fd0ae';
    }
    return '#c6a8ce';
  }

  private static linkColor(depth: number): string {
    if (depth <= 1) {
      return '#8fb9e3';
    }
    if (depth === 2) {
      return '#e2b782';
    }
    if (depth === 3) {
      return '#9ccfae';
    }
    return '#c3a6ca';
  }

  private static mapCss(): string {
    return 'html,body{margin:0;padding:0;height:100%}' +
      'body{font-family:' + FONT_STACK + ';display:flex;flex-direction:column;background:#ffffff}' +
      '.bar{flex:0 0 auto;display:flex;flex-wrap:wrap;align-items:center;gap:8px;padding:10px 14px;' +
      'background:#ffffff;border-bottom:1px solid #e3e8ef}' +
      '.ttl{font-size:15px;font-weight:600;color:#1f2d3d;overflow:hidden;text-overflow:ellipsis;white-space:nowrap}' +
      '.sub{font-size:11px;color:#8a94a6;flex:1 1 auto;white-space:nowrap}' +
      '.ops{display:flex;gap:6px}' +
      '.ops button{font-size:11px;padding:4px 8px;border:1px solid #cfd8e3;border-radius:12px;' +
      'background:#fff;color:#3d4a5c}' +
      '#vp{flex:1 1 auto;overflow:auto;-webkit-overflow-scrolling:touch;background:#fbfcfe}';
  }

  // ============================================================
  // 公共页面片段
  // ============================================================

  private static pageHead(title: string, css: string): string {
    return '<!DOCTYPE html><html lang="zh-CN"><head><meta charset="utf-8">' +
      '<meta name="viewport" content="width=device-width,initial-scale=1,maximum-scale=4">' +
      '<title>' + MmapRenderer.esc(title) + '</title><style>' + css + '</style></head><body>';
  }

  /** 欢迎页（未打开文档时显示）。 */
  static renderWelcome(): string {
    const parts: string[] = [];
    parts.push(MmapRenderer.pageHead('MMAP 查看器',
      'html,body{margin:0;padding:0}body{font-family:' + FONT_STACK +
      ';background:#f7f8fa;color:#334}' +
      '.wrap{padding:26px 20px}' +
      'h1{font-size:20px;margin:0 0 6px 0;color:#1f2d3d}' +
      'p{font-size:13px;line-height:1.7;color:#5a6b82;margin:6px 0}' +
      'ul{font-size:13px;line-height:1.9;color:#3d4a5c;padding-left:20px}' +
      'code{background:#eef2f7;border-radius:4px;padding:1px 4px}' +
      '.tip{margin-top:18px;font-size:12px;color:#8a94a6}'));
    parts.push('<div class="wrap">');
    parts.push('<h1>MMAP 思维导图查看器</h1>');
    parts.push('<p>解析 MindManager 的 .mmap 文件（ZIP + Document.xml），在大纲与脑图两种视图下浏览。</p>');
    parts.push('<ul>');
    parts.push('<li><b>打开文件</b>：从存储中选择任意 .mmap 文件</li>');
    parts.push('<li><b>示例MMAP</b>：加载内置样例 android.mmap</li>');
    parts.push('<li><b>大纲</b>：树形列表，可逐级展开/折叠</li>');
    parts.push('<li><b>脑图</b>：自绘 SVG 导图，可缩放查看</li>');
    parts.push('</ul>');
    parts.push('<p class="tip">ArkTS 原生实现，参考 mmap2md 与 MindManager 公开 XSD 规范。</p>');
    parts.push('</div></body></html>');
    return parts.join('');
  }

  /** 错误页。 */
  static renderError(message: string): string {
    return MmapRenderer.pageHead('解析失败',
      'html,body{margin:0;padding:0}body{font-family:' + FONT_STACK + ';padding:24px}' +
      'h2{font-size:17px;color:#c0392b;margin:0 0 8px 0}' +
      'p{font-size:13px;line-height:1.7;color:#5a6b82;word-break:break-all}') +
      '<h2>无法打开该 MMAP 文件</h2><p>' + MmapRenderer.esc(message) + '</p></body></html>';
  }

  // ============================================================
  // 转义与数值格式化
  // ============================================================

  private static n2(v: number): string {
    return (Math.round(v * 10) / 10).toString();
  }

  private static esc(s: string): string {
    let out: string = '';
    for (let i = 0; i < s.length; i++) {
      const c: string = s.charAt(i);
      if (c === '&') {
        out += '&amp;';
      } else if (c === '<') {
        out += '&lt;';
      } else if (c === '>') {
        out += '&gt;';
      } else if (c === '"') {
        out += '&quot;';
      } else if (c === "'") {
        out += '&#39;';
      } else if (c === '\n') {
        out += '<br/>';
      } else {
        out += c;
      }
    }
    return out;
  }

  /** 属性值转义（不把换行转成 <br/>）。 */
  private static escAttr(s: string): string {
    let out: string = '';
    for (let i = 0; i < s.length; i++) {
      const c: string = s.charAt(i);
      if (c === '&') {
        out += '&amp;';
      } else if (c === '<') {
        out += '&lt;';
      } else if (c === '>') {
        out += '&gt;';
      } else if (c === '"') {
        out += '&quot;';
      } else if (c === "'") {
        out += '&#39;';
      } else {
        out += c;
      }
    }
    return out;
  }
}
