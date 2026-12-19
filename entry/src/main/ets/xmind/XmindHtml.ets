/**
 * XMind 思维导图 HTML 渲染器。
 *
 * 把解析后的 XmindDoc 渲染成可在 ArkWeb 中展示的思维导图页面：
 *  - 横向树形布局（根节点在左，子主题往右展开），分支线按层级配色；
 *  - 主题卡片内展示备注、标签、标记、图片、标注、评论、链接与摘要；
 *  - 顶部支持多画布切换、全部收起/展开、字号缩放；
 *  - 点击主题可折叠/展开其子主题。
 */
import { XmindDoc, XRelation, XSheet, XTopic } from './XmindModel';

export class XmindHtml {

  /** 分支配色（按层级循环）。 */
  private static readonly PALETTE: string[] = [
    '#3d6fe0', '#ef8a3c', '#22b07d', '#a05ad6', '#e05a7a', '#2fa3c8', '#8a9b2f'
  ];

  /** 生成完整的思维导图 HTML。 */
  static render(doc: XmindDoc, fileName: string): string {
    const out: string[] = [];
    out.push('<!DOCTYPE html>');
    out.push('<html lang="zh-CN">');
    out.push('<head>');
    out.push('<meta charset="utf-8">');
    out.push('<meta name="viewport" content="width=device-width,initial-scale=1">');
    out.push('<title>' + XmindHtml.esc(fileName) + '</title>');
    out.push('<style>' + XmindHtml.CSS + '</style>');
    out.push('</head>');
    out.push('<body>');
    out.push(XmindHtml.renderTopbar(doc));
    out.push(XmindHtml.renderMeta(doc, fileName));

    if (doc.sheets.length === 0) {
      out.push('<div class="empty">该文件没有可展示的画布</div>');
    } else {
      for (let i = 0; i < doc.sheets.length; i++) {
        out.push(XmindHtml.renderSheet(doc.sheets[i], i === 0));
      }
    }

    out.push('<script>' + XmindHtml.SCRIPT + '</script>');
    out.push('</body>');
    out.push('</html>');
    return out.join('\n');
  }

  /** 欢迎页。 */
  static welcomeHtml(): string {
    return '<!DOCTYPE html><html lang="zh-CN"><head><meta charset="utf-8">' +
      '<meta name="viewport" content="width=device-width,initial-scale=1">' +
      '<style>' + XmindHtml.CSS + '</style></head><body>' +
      '<div class="welcome">' +
      '<div class="w-logo"></div>' +
      '<div class="w-title">XMind 阅读器</div>' +
      '<div class="w-sub">打开 .xmind 文件，或点击上方样例开始浏览</div>' +
      '<div class="w-tip">支持 XMind 8（content.xml）与 XMind Zen / 2026（content.json）两种格式</div>' +
      '</div></body></html>';
  }

  /** 错误页。 */
  static errorHtml(message: string): string {
    return '<!DOCTYPE html><html lang="zh-CN"><head><meta charset="utf-8">' +
      '<meta name="viewport" content="width=device-width,initial-scale=1">' +
      '<style>' + XmindHtml.CSS + '</style></head><body>' +
      '<div class="welcome">' +
      '<div class="w-title err">解析失败</div>' +
      '<div class="w-sub">' + XmindHtml.esc(message) + '</div>' +
      '<div class="w-tip">请确认文件是有效的 .xmind 文件（ZIP 容器，包含 content.json 或 content.xml）</div>' +
      '</div></body></html>';
  }

  // ============================================================
  // 页面骨架
  // ============================================================

  private static renderTopbar(doc: XmindDoc): string {
    const out: string[] = [];
    out.push('<div class="topbar">');
    out.push('<div class="brand"><span class="dot"></span>XMind 阅读器</div>');

    if (doc.sheets.length > 1) {
      out.push('<div class="tabs">');
      for (let i = 0; i < doc.sheets.length; i++) {
        const sheet = doc.sheets[i];
        const name = sheet.title.trim() === '' ? '画布 ' + (i + 1) : sheet.title;
        out.push('<button class="tab' + (i === 0 ? ' active' : '') + '" onclick="showSheet(' + i + ')">' +
          XmindHtml.esc(name) + '</button>');
      }
      out.push('</div>');
    }

    out.push('<div class="tools">');
    out.push('<button class="tool" onclick="collapseAll()">收起</button>');
    out.push('<button class="tool" onclick="expandAll()">展开</button>');
    out.push('<button class="tool" onclick="zoomBy(-2)">A-</button>');
    out.push('<button class="tool" onclick="zoomBy(2)">A+</button>');
    out.push('</div>');
    out.push('</div>');
    return out.join('');
  }

  private static renderMeta(doc: XmindDoc, fileName: string): string {
    return '<div class="meta">' +
      '<span class="badge fmt">' + XmindHtml.esc(doc.format) + '</span>' +
      '<span class="badge">' + doc.sheets.length + ' 个画布</span>' +
      '<span class="badge">' + doc.topicCount + ' 个主题</span>' +
      '<span class="fname">' + XmindHtml.esc(fileName) + '</span>' +
      '</div>';
  }

  private static renderSheet(sheet: XSheet, active: boolean): string {
    const out: string[] = [];
    const name = sheet.title.trim() === '' ? '画布' : sheet.title;

    out.push('<section class="sheet' + (active ? ' active' : '') + '">');
    out.push('<div class="sheet-head"><span class="sheet-name">' + XmindHtml.esc(name) + '</span>' +
      '<span class="sheet-stat">' + sheet.topicCount + ' 个主题</span></div>');
    out.push('<div class="canvas">');

    if (sheet.root !== null) {
      out.push('<div class="mind">' + XmindHtml.renderTopic(sheet.root, 0) + '</div>');
    } else {
      out.push('<div class="empty">该画布没有根主题</div>');
    }

    if (sheet.detached.length > 0) {
      out.push('<div class="floats"><div class="flabel">浮动主题</div>');
      for (const detached of sheet.detached) {
        out.push('<div class="mind">' + XmindHtml.renderTopic(detached, 1) + '</div>');
      }
      out.push('</div>');
    }

    if (sheet.relationships.length > 0) {
      out.push('<div class="rels"><span class="rel-label">关联</span>');
      for (const rel of sheet.relationships) {
        out.push('<span class="rel">' + XmindHtml.esc(XmindHtml.relationText(rel)) + '</span>');
      }
      out.push('</div>');
    }

    out.push('</div>');
    out.push('</section>');
    return out.join('');
  }

  // ============================================================
  // 主题渲染
  // ============================================================

  private static renderTopic(topic: XTopic, depth: number): string {
    const color = XmindHtml.PALETTE[depth % XmindHtml.PALETTE.length];
    const folded = topic.folded && topic.children.length > 0;

    const out: string[] = [];
    out.push('<div class="node-wrap' + (folded ? ' closed' : '') + '" style="--c:' + color + '">');

    // ---- 主题卡片 ----
    out.push('<div class="node' + (depth === 0 ? ' root' : '') + '" onclick="toggleNode(this)">');

    if (topic.title.trim() === '') {
      out.push('<div class="tt empty">（空主题）</div>');
    } else {
      out.push('<div class="tt">' + XmindHtml.esc(topic.title) + '</div>');
    }

    // 标记 + 标签 + 摘要
    const chips: string[] = [];
    for (const marker of topic.markers) {
      chips.push('<span class="mk" title="' + XmindHtml.esc(marker) + '">' +
        XmindHtml.esc(XmindHtml.markerIcon(marker)) + '</span>');
    }
    for (const label of topic.labels) {
      chips.push('<span class="chip">' + XmindHtml.esc(label) + '</span>');
    }
    for (const summary of topic.summary) {
      const text = summary.title.trim() === '' ? '摘要' : summary.title;
      chips.push('<span class="chip sum">Σ ' + XmindHtml.esc(text) + '</span>');
    }
    if (chips.length > 0) {
      out.push('<div class="chips">' + chips.join('') + '</div>');
    }

    if (topic.note !== '') {
      out.push('<div class="note">' + XmindHtml.esc(topic.note) + '</div>');
    }

    if (topic.comments.length > 0) {
      out.push('<div class="note cmt">💬 ' + XmindHtml.esc(topic.comments.join('\n')) + '</div>');
    }

    if (topic.callout.length > 0) {
      out.push('<div class="callout">💬 ' + XmindHtml.esc(topic.callout.join(' / ')) + '</div>');
    }

    if (topic.image !== '') {
      out.push('<img class="pic" src="' + XmindHtml.esc(topic.image) + '" loading="lazy" alt="图片">');
    }

    if (topic.link !== '') {
      out.push('<div class="link">🔗 ' + XmindHtml.esc(XmindHtml.shorten(topic.link)) + '</div>');
    }

    out.push('</div>');

    // ---- 子主题 ----
    if (topic.children.length > 0) {
      out.push('<div class="children">');
      for (const child of topic.children) {
        const childColor = XmindHtml.PALETTE[(depth + 1) % XmindHtml.PALETTE.length];
        out.push('<div class="branch" style="--c:' + childColor + '">');
        out.push(XmindHtml.renderTopic(child, depth + 1));
        out.push('</div>');
      }
      out.push('</div>');
    }

    out.push('</div>');
    return out.join('');
  }

  // ============================================================
  // 工具
  // ============================================================

  private static relationText(rel: XRelation): string {
    return rel.from + ' → ' + rel.to;
  }

  private static shorten(text: string): string {
    return text.length > 52 ? text.substring(0, 52) + '…' : text;
  }

  /** 标记图标映射（未识别的标记显示 ◆，鼠标悬停可看原始 marker-id）。 */
  private static markerIcon(id: string): string {
    if (id.startsWith('priority-')) {
      const n = parseInt(id.substring('priority-'.length), 10);
      if (!Number.isNaN(n) && n >= 1 && n <= 7) {
        return ['①', '②', '③', '④', '⑤', '⑥', '⑦'][n - 1];
      }
      return 'P';
    }
    if (id === 'task-done') {
      return '☑';
    }
    if (id.startsWith('task-')) {
      return '☐';
    }
    if (id.startsWith('flag-')) {
      return '⚑';
    }
    if (id.startsWith('star-')) {
      return '★';
    }
    if (id.startsWith('smiley-')) {
      return '☺';
    }
    if (id.startsWith('people-')) {
      return '👤';
    }
    if (id === 'arrow-up') {
      return '↑';
    }
    if (id === 'arrow-down') {
      return '↓';
    }
    if (id === 'arrow-left') {
      return '←';
    }
    if (id === 'arrow-right') {
      return '→';
    }
    if (id === 'symbol-plus') {
      return '＋';
    }
    if (id.startsWith('c_symbol_')) {
      return '👍';
    }
    if (id.startsWith('month-')) {
      return '📅';
    }
    if (id.startsWith('week-')) {
      return '📅';
    }
    return '◆';
  }

  private static esc(text: string): string {
    return text.replace(/&/g, '&amp;')
      .replace(/</g, '&lt;')
      .replace(/>/g, '&gt;')
      .replace(/"/g, '&quot;')
      .replace(/'/g, '&#39;');
  }

  // ============================================================
  // 静态资源
  // ============================================================

  private static readonly SCRIPT: string =
    'function showSheet(i){' +
    'var s=document.querySelectorAll(".sheet");var t=document.querySelectorAll(".tab");' +
    'for(var k=0;k<s.length;k++){if(k===i){s[k].classList.add("active");}else{s[k].classList.remove("active");}}' +
    'for(var j=0;j<t.length;j++){if(j===i){t[j].classList.add("active");}else{t[j].classList.remove("active");}}}' +
    'function toggleNode(el){var w=el.parentElement;if(!w){return;}' +
    'if(w.querySelector(".children")){w.classList.toggle("closed");}}' +
    'function collapseAll(){var ws=document.querySelectorAll(".node-wrap");' +
    'for(var i=0;i<ws.length;i++){var w=ws[i];' +
    'if(w.parentElement&&w.parentElement.classList.contains("mind")){continue;}' +
    'if(w.querySelector(".children")){w.classList.add("closed");}}}' +
    'function expandAll(){var ws=document.querySelectorAll(".node-wrap");' +
    'for(var i=0;i<ws.length;i++){ws[i].classList.remove("closed");}}' +
    'var fsz=15;function zoomBy(d){fsz=Math.max(9,Math.min(26,fsz+d));' +
    'var ms=document.querySelectorAll(".mind");' +
    'for(var i=0;i<ms.length;i++){ms[i].style.fontSize=fsz+"px";}}';

  private static readonly CSS: string =
    '*{box-sizing:border-box;-webkit-tap-highlight-color:transparent}' +
    'html,body{margin:0;padding:0}' +
    'body{font-family:"HarmonyOS Sans SC","PingFang SC","Microsoft YaHei",system-ui,sans-serif;' +
    'color:#233049;background:#eef2f8;-webkit-text-size-adjust:100%}' +
    '.topbar{position:sticky;top:0;z-index:30;display:flex;align-items:center;gap:8px;flex-wrap:wrap;' +
    'padding:8px 12px;background:rgba(255,255,255,.95);border-bottom:1px solid #e2e8f2}' +
    '.brand{display:flex;align-items:center;gap:6px;font-size:14px;font-weight:700;margin-right:auto}' +
    '.brand .dot{width:9px;height:9px;border-radius:3px;' +
    'background:linear-gradient(135deg,#4c8bf5,#7c5cff);display:inline-block}' +
    '.tabs{display:flex;gap:6px;flex-wrap:wrap}' +
    '.tab,.tool{font:inherit;font-size:12px;padding:7px 12px;border-radius:99px;' +
    'border:1px solid #dbe3f0;background:#fff;color:#43516b}' +
    '.tab.active{background:#24324a;border-color:#24324a;color:#fff;' +
    'box-shadow:0 3px 8px rgba(36,50,74,.25)}' +
    '.tools{display:flex;gap:6px}' +
    '.tool:active,.tab:active{transform:scale(.97)}' +
    '.meta{display:flex;align-items:center;gap:6px;flex-wrap:wrap;padding:9px 14px 2px;' +
    'font-size:11px;color:#7b889d}' +
    '.badge{padding:2px 8px;border-radius:99px;background:#e7edf9;color:#4c6285;font-size:11px}' +
    '.badge.fmt{background:#e8f6ee;color:#22805a}' +
    '.fname{color:#9aa6ba;word-break:break-all}' +
    '.sheet{display:none}.sheet.active{display:block}' +
    '.sheet-head{display:flex;align-items:baseline;gap:8px;padding:10px 16px 0}' +
    '.sheet-name{font-size:15px;font-weight:700}' +
    '.sheet-stat{font-size:11px;color:#8b98ad}' +
    '.canvas{padding:14px 16px 48px;overflow-x:auto;-webkit-overflow-scrolling:touch}' +
    '.mind{display:inline-flex;align-items:center;font-size:15px}' +
    '.node-wrap{display:flex;align-items:center;flex:none}' +
    '.node-wrap.closed>.children{display:none}' +
    '.node-wrap.closed>.node{border-style:dashed}' +
    '.children{display:flex;flex-direction:column;justify-content:center;flex:none}' +
    '.branch{position:relative;padding:5px 0 5px 2.1em;flex:none}' +
    '.branch:before{content:"";position:absolute;left:0;top:50%;width:2.1em;' +
    'border-top:2px solid var(--c,#a9b8d2)}' +
    '.branch:after{content:"";position:absolute;left:0;top:0;bottom:0;' +
    'border-left:2px solid var(--c,#a9b8d2)}' +
    '.branch:first-child:after{top:50%}' +
    '.branch:last-child:after{bottom:50%}' +
    '.branch:only-child:after{display:none}' +
    '.node{position:relative;flex:none;max-width:21em;padding:.46em .78em;border-radius:.72em;' +
    'border:1.5px solid var(--c,#a9b8d2);background:linear-gradient(180deg,#ffffff,#fafcff);' +
    'box-shadow:0 2px 6px rgba(28,45,80,.07);cursor:pointer;transition:box-shadow .15s}' +
    '.node .tt{font-size:1em;font-weight:600;line-height:1.38;color:#1f2b44;' +
    'word-break:break-word;white-space:pre-wrap}' +
    '.node .tt.empty{color:#9aa7bb;font-weight:400;font-style:italic}' +
    '.node.root{background:linear-gradient(150deg,#2d4069,#1d2a45);border-color:#1d2a45;' +
    'padding:.68em 1.05em;box-shadow:0 8px 22px rgba(29,42,69,.28)}' +
    '.node.root .tt{color:#fff;font-size:1.24em;font-weight:700}' +
    '.chips{display:flex;flex-wrap:wrap;gap:.28em;margin-top:.4em;align-items:center}' +
    '.chip{font-size:.72em;line-height:1.6;padding:0 .55em;border-radius:99px;' +
    'background:#eef3fb;border:1px solid #dde7f7;color:#4c6285;white-space:nowrap}' +
    '.chip.sum{background:#fff3e2;border-color:#f5ddba;color:#94601c}' +
    '.mk{font-size:.98em;line-height:1;display:inline-flex;align-items:center;justify-content:center;' +
    'min-width:1.5em;height:1.5em;padding:0 .2em;border-radius:99px;background:#fff6df;' +
    'border:1px solid #f1dfae;color:#c18400}' +
    '.node.root .chip{background:rgba(255,255,255,.16);border-color:rgba(255,255,255,.28);color:#e8eefc}' +
    '.node.root .mk{background:rgba(255,255,255,.16);border-color:rgba(255,255,255,.28);color:#ffe7ad}' +
    '.note{margin-top:.45em;padding:.4em .6em;font-size:.8em;line-height:1.6;color:#5a6880;' +
    'background:#f4f8fd;border-left:3px solid var(--c,#a9b8d2);border-radius:.32em;' +
    'white-space:pre-wrap;word-break:break-word;max-width:18em}' +
    '.note.cmt{background:#fff9f0;border-left-color:#e8b45f}' +
    '.node.root .note{background:rgba(255,255,255,.12);' +
    'border-left-color:rgba(255,255,255,.4);color:#dbe4f5}' +
    '.callout{margin-top:.4em;padding:.32em .55em;font-size:.78em;line-height:1.5;color:#8a6420;' +
    'background:#fff8e8;border:1px dashed #e6c68a;border-radius:.5em;max-width:16em}' +
    '.link{margin-top:.4em;font-size:.75em;color:#3d6fe0;word-break:break-all;max-width:18em}' +
    '.node.root .link{color:#b9cdff}' +
    '.pic{display:block;margin-top:.5em;max-width:11em;max-height:9em;border-radius:.45em;' +
    'border:1px solid #e5ebf5;background:#fff}' +
    '.floats{margin-top:2.4em;padding-top:1.1em;border-top:1px dashed #c6d2e4}' +
    '.flabel{font-size:12px;color:#8b98ad;letter-spacing:.08em;margin:0 0 .7em .2em}' +
    '.rels{display:flex;flex-wrap:wrap;align-items:center;gap:.4em;margin-top:1.4em;' +
    'font-size:12px;color:#5b6880;padding-bottom:.4em}' +
    '.rel-label{font-size:.72rem;color:#8b98ad;letter-spacing:.08em}' +
    '.rel{background:#fff;border:1px solid #e1e8f4;border-radius:99px;padding:3px 10px;font-size:11px}' +
    '.empty{padding:30px 16px;color:#93a0b4;font-size:13px}' +
    '.welcome{padding:64px 26px;text-align:center}' +
    '.w-logo{width:56px;height:56px;margin:0 auto 18px;border-radius:16px;' +
    'background:linear-gradient(135deg,#4c8bf5,#7c5cff);box-shadow:0 10px 26px rgba(76,139,245,.35)}' +
    '.w-title{font-size:21px;font-weight:700;color:#233049}' +
    '.w-title.err{color:#d94848}' +
    '.w-sub{margin-top:10px;font-size:14px;color:#6b778c;line-height:1.7;word-break:break-word}' +
    '.w-tip{margin-top:22px;font-size:12px;color:#9aa6ba;line-height:1.7}';
}
