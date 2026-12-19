import { Fb3Package } from './Fb3Package';
import { Fb3XmlNode } from './Fb3Xml';

/**
 * FB3 正文 -> HTML 渲染器。
 *
 * 元素语义参考 FictionBook3 fb3_body.xsd，并参考 crengine-ng fb3fmt.cpp
 * 的标签映射思路：fb3-body -> body，notes -> 脚注 body，notebody -> section，
 * note -> 链接；图片通过 .rels 中的 Id 解析为包内部件。
 */
export class Fb3ToHtml {

  /** 把 fb3-body 转换为 HTML 片段。 */
  static convertBody(pkg: Fb3Package, body: Fb3XmlNode | null): string {
    if (body === null) {
      return '<p style="color:red">未找到 FB3 正文（fb3/body.xml）</p>';
    }
    const bodyPart: string = pkg.bodyPartName();
    let html: string = '<div class="fb3-body">';
    html += Fb3ToHtml.renderChildren(body, 1, pkg, bodyPart);
    html += '</div>';
    return html;
  }

  /** 包装成完整 HTML 文档。coverPart 为包内相对路径，可为空。 */
  static wrapFullHtml(bodyHtml: string, title: string, coverPart: string): string {
    let coverHtml: string = '';
    if (coverPart.length > 0) {
      coverHtml = '<div class="fb3-cover"><img src="' + Fb3ToHtml.escapeHtml(coverPart) +
        '" alt="cover"/></div>';
    }
    return '<!DOCTYPE html><html><head>' +
      '<meta charset="utf-8">' +
      '<meta name="viewport" content="width=device-width,initial-scale=1">' +
      '<title>' + Fb3ToHtml.escapeHtml(title) + '</title>' +
      Fb3ToHtml.getCss() +
      '</head><body>' + coverHtml + bodyHtml + '</body></html>';
  }

  private static renderChildren(node: Fb3XmlNode, depth: number, pkg: Fb3Package,
    bodyPart: string): string {
    let html: string = '';
    for (const child of node.children) {
      html += Fb3ToHtml.renderNode(child, depth, pkg, bodyPart);
    }
    return html;
  }

  /** 渲染节点文本 + 子节点（行内容器）。 */
  private static renderInner(node: Fb3XmlNode, depth: number, pkg: Fb3Package,
    bodyPart: string): string {
    let html: string = Fb3ToHtml.escapeHtml(Fb3ToHtml.cleanText(node.text));
    for (const child of node.children) {
      html += Fb3ToHtml.renderNode(child, depth, pkg, bodyPart);
    }
    return html;
  }

  private static renderNode(node: Fb3XmlNode, depth: number, pkg: Fb3Package,
    bodyPart: string): string {
    const name: string = node.name;

    if (name === 'section') {
      const id: string = node.getAttr('id');
      const idAttr: string = id.length > 0 ? ' id="' + Fb3ToHtml.escapeHtml(id) + '"' : '';
      return '<section class="fb3-section"' + idAttr + '>' +
        Fb3ToHtml.renderChildren(node, depth + 1, pkg, bodyPart) + '</section>';
    }

    if (name === 'title') {
      const level: number = Math.min(6, Math.max(2, depth));
      const text: string = node.normalizedText();
      const id: string = node.getAttr('id');
      const idAttr: string = id.length > 0 ? ' id="' + Fb3ToHtml.escapeHtml(id) + '"' : '';
      return '<h' + level + ' class="fb3-title"' + idAttr + '>' +
        Fb3ToHtml.escapeHtml(text) + '</h' + level + '>';
    }

    if (name === 'subTitle') {
      return '<h3 class="fb3-subtitle">' +
        Fb3ToHtml.escapeHtml(node.normalizedText()) + '</h3>';
    }

    if (name === 'p') {
      return '<p>' + Fb3ToHtml.renderInner(node, depth, pkg, bodyPart) + '</p>';
    }

    if (name === 'br') {
      if (node.getAttr('clear') === 'page') {
        return '<div class="fb3-page-break"></div>';
      }
      return '<br/>';
    }

    if (name === 'strong') {
      return '<strong>' + Fb3ToHtml.renderInner(node, depth, pkg, bodyPart) + '</strong>';
    }
    if (name === 'emphasis') {
      return '<em>' + Fb3ToHtml.renderInner(node, depth, pkg, bodyPart) + '</em>';
    }
    if (name === 'strikethrough') {
      return '<s>' + Fb3ToHtml.renderInner(node, depth, pkg, bodyPart) + '</s>';
    }
    if (name === 'underline') {
      return '<u>' + Fb3ToHtml.renderInner(node, depth, pkg, bodyPart) + '</u>';
    }
    if (name === 'sub') {
      return '<sub>' + Fb3ToHtml.renderInner(node, depth, pkg, bodyPart) + '</sub>';
    }
    if (name === 'sup') {
      return '<sup>' + Fb3ToHtml.renderInner(node, depth, pkg, bodyPart) + '</sup>';
    }
    if (name === 'code') {
      return '<code>' + Fb3ToHtml.renderInner(node, depth, pkg, bodyPart) + '</code>';
    }
    if (name === 'upsized') {
      return '<span class="fb3-upsized">' +
        Fb3ToHtml.renderInner(node, depth, pkg, bodyPart) + '</span>';
    }
    if (name === 'downsized') {
      return '<span class="fb3-downsized">' +
        Fb3ToHtml.renderInner(node, depth, pkg, bodyPart) + '</span>';
    }
    if (name === 'spaced') {
      return '<span class="fb3-spaced">' +
        Fb3ToHtml.renderInner(node, depth, pkg, bodyPart) + '</span>';
    }
    if (name === 'smallcaps') {
      return '<span class="fb3-smallcaps">' +
        Fb3ToHtml.renderInner(node, depth, pkg, bodyPart) + '</span>';
    }

    if (name === 'a') {
      let href: string = node.getAttr('href');
      if (href.length > 0 && href.indexOf(':') < 0 && !href.startsWith('#')) {
        href = '#' + href;
      }
      const hrefAttr: string = href.length > 0
        ? ' href="' + Fb3ToHtml.escapeHtml(href) + '"' : '';
      const id: string = node.getAttr('id');
      const idAttr: string = id.length > 0 ? ' id="' + Fb3ToHtml.escapeHtml(id) + '"' : '';
      return '<a class="fb3-link"' + hrefAttr + idAttr + '>' +
        Fb3ToHtml.renderInner(node, depth, pkg, bodyPart) + '</a>';
    }

    if (name === 'note') {
      const id: string = node.getAttr('id');
      const target: string = id.length > 0 ? '#fb3-note-' + Fb3ToHtml.escapeHtml(id) : '';
      const hrefAttr: string = target.length > 0 ? ' href="' + target + '"' : '';
      return '<sup class="fb3-note-ref"><a class="fb3-note-link"' + hrefAttr + '>[注]</a></sup>';
    }

    if (name === 'notes') {
      return '<section class="fb3-notes"><h2 class="fb3-notes-title">注释</h2>' +
        Fb3ToHtml.renderChildren(node, depth + 1, pkg, bodyPart) + '</section>';
    }

    if (name === 'notebody') {
      const id: string = node.getAttr('id');
      const idAttr: string = id.length > 0
        ? ' id="fb3-note-' + Fb3ToHtml.escapeHtml(id) + '"' : '';
      return '<div class="fb3-notebody"' + idAttr + '>' +
        Fb3ToHtml.renderChildren(node, depth, pkg, bodyPart) + '</div>';
    }

    if (name === 'image') {
      let src: string = node.getAttr('src');
      if (src.length === 0) {
        src = node.getAttr('href');
      }
      const part: string = pkg.imagePartName(src, bodyPart);
      if (part.length === 0) {
        return '<div class="fb3-image-missing">[图片: ' +
          Fb3ToHtml.escapeHtml(src) + ']</div>';
      }
      const alt: string = node.getAttr('alt');
      const altAttr: string = alt.length > 0
        ? ' alt="' + Fb3ToHtml.escapeHtml(alt) + '"' : ' alt=""';
      return '<figure class="fb3-image"><img src="' +
        Fb3ToHtml.escapeHtml(pkg.relativePath(part)) + '"' + altAttr + '/></figure>';
    }

    if (name === 'clipped') {
      return '<div class="fb3-clipped">（此章节为试读片段，原文已被裁剪）</div>';
    }

    if (name === 'poem') {
      return '<div class="fb3-poem">' +
        Fb3ToHtml.renderChildren(node, depth, pkg, bodyPart) + '</div>';
    }
    if (name === 'stanza') {
      return '<div class="fb3-stanza">' +
        Fb3ToHtml.renderChildren(node, depth, pkg, bodyPart) + '</div>';
    }
    if (name === 'v') {
      return '<div class="fb3-v">' +
        Fb3ToHtml.renderInner(node, depth, pkg, bodyPart) + '</div>';
    }

    if (name === 'cite') {
      return '<blockquote class="fb3-cite">' +
        Fb3ToHtml.renderChildren(node, depth, pkg, bodyPart) + '</blockquote>';
    }
    if (name === 'epigraph') {
      return '<div class="fb3-epigraph">' +
        Fb3ToHtml.renderChildren(node, depth, pkg, bodyPart) + '</div>';
    }
    if (name === 'subscribe' || name === 'text-author') {
      return '<div class="fb3-subscribe">' +
        Fb3ToHtml.renderInner(node, depth, pkg, bodyPart) + '</div>';
    }

    if (name === 'div') {
      return '<div class="fb3-div">' +
        Fb3ToHtml.renderChildren(node, depth, pkg, bodyPart) + '</div>';
    }
    if (name === 'table') {
      return '<table class="fb3-table">' +
        Fb3ToHtml.renderChildren(node, depth, pkg, bodyPart) + '</table>';
    }
    if (name === 'tr') {
      return '<tr>' + Fb3ToHtml.renderChildren(node, depth, pkg, bodyPart) + '</tr>';
    }
    if (name === 'td' || name === 'th') {
      return '<' + name + '>' +
        Fb3ToHtml.renderInner(node, depth, pkg, bodyPart) + '</' + name + '>';
    }
    if (name === 'ul' || name === 'ol') {
      return '<' + name + ' class="fb3-list">' +
        Fb3ToHtml.renderChildren(node, depth, pkg, bodyPart) + '</' + name + '>';
    }
    if (name === 'li') {
      return '<li>' + Fb3ToHtml.renderInner(node, depth, pkg, bodyPart) + '</li>';
    }

    if (name === 'date' || name === 'stylesheet' || name === 'fb3-body') {
      return '';
    }

    // 未知标签：只渲染其文本内容，保证不丢字。
    return Fb3ToHtml.renderInner(node, depth, pkg, bodyPart);
  }

  /** 合并行内文本里的多余空白，但保留单词本身。 */
  private static cleanText(text: string): string {
    if (text.length === 0) {
      return '';
    }
    return text.replace(/\s+/g, ' ');
  }

  /** HTML 转义。 */
  static escapeHtml(text: string): string {
    if (text.length === 0) {
      return '';
    }
    return text
      .replace(/&/g, '&amp;')
      .replace(/</g, '&lt;')
      .replace(/>/g, '&gt;')
      .replace(/"/g, '&quot;')
      .replace(/'/g, '&#39;');
  }

  /** FB3 专用样式。 */
  static getCss(): string {
    return '<style>' +
      'body{font-family:Georgia,"Times New Roman",serif;line-height:1.75;' +
      'padding:16px 20px;color:#222;background:#fff;max-width:760px;margin:0 auto}' +
      '.fb3-cover{text-align:center;margin:0 0 24px}' +
      '.fb3-cover img{max-width:100%;max-height:70vh;box-shadow:0 2px 12px rgba(0,0,0,.2)}' +
      '.fb3-section{margin:0 0 1.2em}' +
      'h1.fb3-title,h2.fb3-title{font-size:1.55em;margin:1.1em 0 0.5em;' +
      'border-bottom:2px solid #333;padding-bottom:.25em;color:#1a1a1a}' +
      'h3.fb3-title{font-size:1.25em;margin:.9em 0 .4em;color:#2a2a2a}' +
      'h4.fb3-title,h5.fb3-title,h6.fb3-title{font-size:1.05em;margin:.7em 0 .3em;color:#333}' +
      '.fb3-subtitle{font-size:1.1em;font-weight:normal;color:#666;margin:.3em 0 .8em}' +
      'p{margin:.4em 0;text-align:justify;text-indent:1.5em}' +
      '.fb3-poem p,.fb3-stanza p{text-align:center;text-indent:0;margin:.15em 0}' +
      '.fb3-poem{margin:1em 2em}' +
      '.fb3-stanza{margin:.5em 0}' +
      '.fb3-v{text-align:center;text-indent:0}' +
      'blockquote.fb3-cite{border-left:3px solid #999;margin:.8em 1em;padding:.4em 1em;' +
      'color:#555;background:#f8f8f8}' +
      '.fb3-epigraph{margin:1em 2em;font-style:italic;color:#666}' +
      '.fb3-subscribe{text-align:right;font-style:italic;margin:.5em 2em;color:#666}' +
      '.fb3-div{margin:.6em 0}' +
      '.fb3-table{border-collapse:collapse;width:100%;margin:.8em 0}' +
      '.fb3-table td,.fb3-table th{border:1px solid #ccc;padding:4px 8px}' +
      '.fb3-list{margin:.5em 0 .5em 1.5em}' +
      'a.fb3-link{color:#0066cc;text-decoration:none;border-bottom:1px dotted #0066cc}' +
      '.fb3-note-ref{font-size:.75em;margin-left:2px}' +
      'a.fb3-note-link{color:#b22222;text-decoration:none;font-weight:bold}' +
      '.fb3-notes{border-top:1px solid #ddd;margin-top:2em;padding-top:.5em}' +
      '.fb3-notes-title{font-size:1.1em;color:#555}' +
      '.fb3-notebody{font-size:.9em;color:#444;margin:.4em 0}' +
      '.fb3-clipped{text-align:center;color:#999;font-style:italic;margin:.6em 0;' +
      'padding:.4em;border:1px dashed #ddd}' +
      '.fb3-page-break{page-break-after:always;margin:1em 0}' +
      '.fb3-image{text-align:center;margin:1em 0}' +
      '.fb3-image img{max-width:100%}' +
      '.fb3-image-missing{text-align:center;color:#999;font-style:italic;margin:1em}' +
      '.fb3-upsized{font-size:1.2em}' +
      '.fb3-downsized{font-size:.85em}' +
      '.fb3-spaced{letter-spacing:.2em}' +
      '.fb3-smallcaps{font-variant:small-caps}' +
      'strong{font-weight:bold}em{font-style:italic}' +
      'code{background:#f0f0f0;padding:0 4px;border-radius:3px;font-family:monospace}' +
      'sub{font-size:.7em;vertical-align:sub}sup{font-size:.7em;vertical-align:super}' +
      '</style>';
  }
}
