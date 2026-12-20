/** HTML 转义与目录片段工具。 */
import { TocItem } from './PrcTypes';

export class PrcHtml {

  static escapeText(text: string): string {
    return text.replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;');
  }

  static escapeAttr(text: string): string {
    return PrcHtml.escapeText(text).replace(/"/g, '&quot;').replace(/'/g, '&#39;');
  }

  static buildTocHtml(toc: Array<TocItem>): string {
    if (toc.length === 0) {
      return '';
    }
    let html: string = '<details class="toc" open><summary>目录</summary><ol>';
    for (let i: number = 0; i < toc.length; i++) {
      const item: TocItem = toc[i];
      html += `<li><a href="#${PrcHtml.escapeAttr(item.id)}">${PrcHtml.escapeText(item.text)}</a></li>`;
    }
    html += '</ol></details>';
    return html;
  }
}
