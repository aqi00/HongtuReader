/**
 * Amazon KFX (.kfx / .azw8) 阅读器核心解析器。
 * 移植自 ebook-rs: src/kfx/reader.rs，参考 Amazon KFX / Ion 公开格式规范。
 *
 * 支持：
 *  - CONT 容器（Ion 容器 + 传统简化容器）
 *  - ENTY 实体 Ion 解码、文档局部符号表
 *  - 书目元数据、阅读顺序、正文段落/图片/表格/列表/内联样式/超链接
 *  - 内嵌图片与目录（TOC）
 */
import { KfxContainer, KfxIndexEntry } from './KfxContainer';
import { IonValue, decodeStream, utf8Decode, xmlEscape } from './KfxIon';
import { KfxSymbols } from './KfxSymbols';

export interface KfxMetadata {
  title: string;
  authors: string[];
  publishers: string[];
  languages: string[];
  identifier: string;
  description: string;
  direction: string; // 'ltr' | 'rtl'
  coverPath: string;
}

export interface KfxNavPoint {
  label: string;
  sectionIndex: number;
  subitems: KfxNavPoint[];
}

export interface KfxSection {
  index: number;
  html: string;
  plainText: string;
}

export interface KfxResource {
  path: string;       // 相对路径，如 images/img_0000.jpg
  data: Uint8Array;
}

export interface KfxParseResult {
  metadata: KfxMetadata;
  sections: KfxSection[];
  toc: KfxNavPoint[];
  resources: KfxResource[];
  isIonContainer: boolean;
}

class InlineSpan {
  start: number = 0;
  end: number = 0;
  href: string | null = null;
  dir: string | null = null;
  tag: string | null = null;
  fontFamily: string | null = null;
}

class MutableString {
  value: string | null = null;
}

class LegacyChapter {
  heading: string = '';
  body: string = '';
}

class RenderCtx {
  contentMap: Map<number, string[]> = new Map();
  storylinesMap: Map<number, IonValue> = new Map();
  anchorsMap: Map<number, IonValue> = new Map();
  imgSrcMap: Map<number, string> = new Map();
  stylesMap: Map<number, IonValue> = new Map();
  eidToSecIdx: Map<number, number> = new Map();
  targetEidsNeeded: Set<number> = new Set();
}

function makeDefaultMetadata(): KfxMetadata {
  return {
    title: 'Amazon KFX Publication',
    authors: [],
    publishers: [],
    languages: [],
    identifier: '',
    description: '',
    direction: 'ltr',
    coverPath: ''
  };
}

function stripEntyHeader(payload: Uint8Array): Uint8Array {
  if (payload.length >= 12 && payload[0] === 0x45 && payload[1] === 0x4E &&
    payload[2] === 0x54 && payload[3] === 0x59) { // "ENTY"
    const hdrLen = payload[6] | (payload[7] << 8);
    if (hdrLen <= payload.length) {
      return payload.subarray(hdrLen);
    }
    return new Uint8Array(0);
  }
  return payload;
}

function decodeEntyIonValue(payload: Uint8Array): IonValue | null {
  const ionSlice = stripEntyHeader(payload);
  if (ionSlice.length < 4) {
    return null;
  }
  try {
    const values = decodeStream(ionSlice);
    for (let i = 0; i < values.length; i++) {
      if (values[i].hasAnnotation(KfxSymbols.SYM_LOCAL_SYMBOL_TABLE)) {
        continue;
      }
      return values[i];
    }
  } catch (e) {
    // 某些 ENTY 负载并非合法 Ion，忽略
  }
  return null;
}

function resolveLocalSymbol(container: KfxContainer, symId: number): string | null {
  const idx = symId - KfxSymbols.LOCAL_SYMBOL_BASE;
  if (idx >= 0 && idx < container.docSymbols.length) {
    return container.docSymbols[idx];
  }
  return null;
}

function imageExtFromMeta(mime: string, fmtSym: number | null, data: Uint8Array): string {
  const isPng = data.length >= 8 && data[0] === 0x89 && data[1] === 0x50 &&
    data[2] === 0x4E && data[3] === 0x47 && data[4] === 0x0D &&
    data[5] === 0x0A && data[6] === 0x1A && data[7] === 0x0A;
  const isJpg = data.length >= 3 && data[0] === 0xFF && data[1] === 0xD8 && data[2] === 0xFF;
  const isGif = data.length >= 4 && data[0] === 0x47 && data[1] === 0x49 &&
    data[2] === 0x46 && data[3] === 0x38;
  const isBmp = data.length >= 2 && data[0] === 0x42 && data[1] === 0x4D;
  if (isPng || fmtSym === KfxSymbols.SYM_FMT_PNG || mime === 'image/png') {
    return 'png';
  }
  if (isJpg || fmtSym === KfxSymbols.SYM_FMT_JPEG || mime === 'image/jpeg') {
    return 'jpg';
  }
  if (isGif || fmtSym === KfxSymbols.SYM_FMT_GIF || mime === 'image/gif') {
    return 'gif';
  }
  if (isBmp || fmtSym === KfxSymbols.SYM_FMT_BMP || mime === 'image/bmp') {
    return 'bmp';
  }
  if (mime === 'image/svg+xml') {
    return 'svg';
  }
  if (mime === 'image/webp') {
    return 'webp';
  }
  return 'bin';
}

function extractReadingOrderSections(val: IonValue, out: number[]): void {
  const orders = val.field(KfxSymbols.F_ORDER)?.asList() ?? null;
  if (orders === null) {
    return;
  }
  for (let i = 0; i < orders.length; i++) {
    const secs = orders[i].field(KfxSymbols.F_ORDER_ELEMENTS)?.asList() ?? null;
    if (secs !== null) {
      for (let j = 0; j < secs.length; j++) {
        const symId = secs[j].asSymbol();
        if (symId !== null && symId >= 0) {
          out.push(symId);
        }
      }
      if (out.length > 0) {
        return;
      }
    }
  }
}

function collectSectionStoriesAndEids(
  val: IonValue, stories: number[], eidToSecIdx: Map<number, number>, secIdx: number
): void {
  const kind = val.unwrap().kind;
  if (kind === 8) { // STRUCT
    const fields = val.asStruct() ?? [];
    for (let i = 0; i < fields.length; i++) {
      const k = fields[i].sid;
      const v = fields[i].value;
      if (k === KfxSymbols.F_EID) {
        const eid = v.asInt();
        if (eid !== null) {
          eidToSecIdx.set(eid, secIdx);
        }
      } else if (k === KfxSymbols.F_STORY) {
        const sym = v.asSymbol();
        if (sym !== null && sym >= 0 && stories.indexOf(sym) < 0) {
          stories.push(sym);
        }
      } else {
        collectSectionStoriesAndEids(v, stories, eidToSecIdx, secIdx);
      }
    }
  } else if (kind === 7) { // LIST
    const items = val.asList() ?? [];
    for (let i = 0; i < items.length; i++) {
      collectSectionStoriesAndEids(items[i], stories, eidToSecIdx, secIdx);
    }
  } else if (kind === 9) { // ANNOTATED
    if (val.inner !== null) {
      collectSectionStoriesAndEids(val.inner, stories, eidToSecIdx, secIdx);
    }
  }
}

function collectStorylineEids(val: IonValue, eidToSecIdx: Map<number, number>, secIdx: number): void {
  const kind = val.unwrap().kind;
  if (kind === 8) {
    const fields = val.asStruct() ?? [];
    for (let i = 0; i < fields.length; i++) {
      const k = fields[i].sid;
      const v = fields[i].value;
      if (k === KfxSymbols.F_EID) {
        const eid = v.asInt();
        if (eid !== null) {
          eidToSecIdx.set(eid, secIdx);
        }
      } else {
        collectStorylineEids(v, eidToSecIdx, secIdx);
      }
    }
  } else if (kind === 7) {
    const items = val.asList() ?? [];
    for (let i = 0; i < items.length; i++) {
      collectStorylineEids(items[i], eidToSecIdx, secIdx);
    }
  } else if (kind === 9) {
    if (val.inner !== null) {
      collectStorylineEids(val.inner, eidToSecIdx, secIdx);
    }
  }
}

function styleDirInfo(styleSym: number | null, stylesMap: Map<number, IonValue>): string | null {
  if (styleSym === null) {
    return null;
  }
  const styleVal = stylesMap.get(styleSym);
  if (styleVal === undefined) {
    return null;
  }
  const dirSym = styleVal.field(KfxSymbols.F_DIR)?.asSymbol() ?? null;
  if (dirSym === KfxSymbols.SYM_RTL) {
    return 'rtl';
  }
  if (dirSym === KfxSymbols.SYM_LTR) {
    return 'ltr';
  }
  return null;
}

function styleBidiTag(styleSym: number | null, stylesMap: Map<number, IonValue>): string {
  if (styleSym === null) {
    return 'span';
  }
  const styleVal = stylesMap.get(styleSym);
  if (styleVal === undefined) {
    return 'span';
  }
  const bidiSym = styleVal.field(KfxSymbols.F_BIDI)?.asSymbol() ?? null;
  if (bidiSym === KfxSymbols.SYM_BIDI_BDI) {
    return 'bdi';
  }
  if (bidiSym === 677 || bidiSym === 678) {
    return 'bdo';
  }
  return 'span';
}

function styleFontFamily(styleSym: number | null, stylesMap: Map<number, IonValue>): string | null {
  if (styleSym === null) {
    return null;
  }
  const styleVal = stylesMap.get(styleSym);
  if (styleVal === undefined) {
    return null;
  }
  const ff = styleVal.field(KfxSymbols.F_FONT_FAMILY)?.asString();
  if (ff === null || ff === undefined) {
    return null;
  }
  const trimmed = ff.trim();
  return trimmed.length > 0 ? trimmed : null;
}

function resolveAnchorHref(ancSym: number | null, ctx: RenderCtx): string | null {
  if (ancSym === null) {
    return null;
  }
  const anc = ctx.anchorsMap.get(ancSym);
  if (anc === undefined) {
    return null;
  }
  const uri = anc.field(KfxSymbols.F_ANCHOR_URI)?.asString();
  if (uri !== null && uri !== undefined) {
    return uri;
  }
  const pos = anc.field(KfxSymbols.F_ANCHOR_POS);
  if (pos !== null && pos !== undefined) {
    const eid = pos.field(KfxSymbols.F_EID)?.asInt();
    if (eid !== null && eid !== undefined) {
      const targetSec = ctx.eidToSecIdx.get(eid);
      if (targetSec !== undefined) {
        return 'sec_' + targetSec + '.xhtml#eid_' + eid;
      }
    }
  }
  return null;
}

function pushIdAttr(eid: number | null, ctx: RenderCtx): string {
  if (eid !== null && ctx.targetEidsNeeded.has(eid)) {
    return ' id="eid_' + eid + '"';
  }
  return '';
}

function resolveBlockText(blk: IonValue, ctx: RenderCtx): string {
  const cRef = blk.field(KfxSymbols.F_CONTENT);
  if (cRef === null || cRef === undefined) {
    return '';
  }
  const direct = cRef.asString();
  if (direct !== null) {
    return direct;
  }
  const cSym = cRef.field(KfxSymbols.F_CONTENT_REF_ID)?.asSymbol();
  if (cSym === null || cSym === undefined || cSym < 0) {
    return '';
  }
  const list = ctx.contentMap.get(cSym);
  if (list === undefined) {
    return '';
  }
  const idxVal = cRef.field(KfxSymbols.F_CONTENT_REF_INDEX)?.asInt() ?? 0;
  const idx = idxVal > 0 ? idxVal : 0;
  return idx < list.length ? list[idx] : '';
}

/** 依据 KFX 的 style_events（字符区间）给文本片段包裹链接与样式标签。 */
function renderTextWithStyleEvents(text: string, blk: IonValue, ctx: RenderCtx, out: string[]): void {
  const events = blk.field(KfxSymbols.F_STYLE_EVENTS)?.asList() ?? null;
  if (events === null) {
    out.push(xmlEscape(text));
    return;
  }
  const chars = Array.from(text);
  const total = chars.length;
  const spans: InlineSpan[] = [];
  for (let i = 0; i < events.length; i++) {
    const ev = events[i];
    const off = ev.field(KfxSymbols.F_EVENT_OFFSET)?.asInt();
    const len = ev.field(KfxSymbols.F_EVENT_LENGTH)?.asInt();
    if (off === null || off === undefined || len === null || len === undefined || off < 0 || len <= 0) {
      continue;
    }
    const start = Math.min(off, total);
    const end = Math.min(start + len, total);
    if (end <= start) {
      continue;
    }
    const href = resolveAnchorHref(ev.field(KfxSymbols.F_ANCHOR_HREF)?.asSymbol() ?? null, ctx);
    const evStyle = ev.field(KfxSymbols.F_STYLE)?.asSymbol() ?? null;
    const dir = styleDirInfo(evStyle, ctx.stylesMap);
    const fontFamily = styleFontFamily(evStyle, ctx.stylesMap);
    if (href !== null || dir !== null || fontFamily !== null) {
      const sp = new InlineSpan();
      sp.start = start;
      sp.end = end;
      sp.href = href;
      sp.dir = dir;
      sp.tag = dir !== null ? styleBidiTag(evStyle, ctx.stylesMap) : (fontFamily !== null ? 'span' : null);
      sp.fontFamily = fontFamily;
      spans.push(sp);
    }
  }
  if (spans.length === 0) {
    out.push(xmlEscape(text));
    return;
  }
  spans.sort((a, b) => a.start !== b.start ? a.start - b.start : a.end - b.end);
  let cursor = 0;
  for (let i = 0; i < spans.length; i++) {
    const sp = spans[i];
    if (sp.start < cursor) {
      continue;
    }
    if (sp.start > cursor) {
      out.push(xmlEscape(chars.slice(cursor, sp.start).join('')));
    }
    const seg = xmlEscape(chars.slice(sp.start, sp.end).join(''));
    const wrapTag = sp.tag;
    if (wrapTag !== null) {
      out.push('<', wrapTag);
      if (sp.dir !== null) {
        out.push(' dir="', sp.dir, '"');
      }
      if (sp.fontFamily !== null) {
        out.push(' style="font-family: ', xmlEscape(sp.fontFamily), ';"');
      }
      out.push('>');
    }
    if (sp.href !== null) {
      out.push('<a href="', xmlEscape(sp.href), '">');
    }
    out.push(seg);
    if (sp.href !== null) {
      out.push('</a>');
    }
    if (wrapTag !== null) {
      out.push('</', wrapTag, '>');
    }
    cursor = sp.end;
  }
  if (cursor < total) {
    out.push(xmlEscape(chars.slice(cursor, total).join('')));
  }
}

function renderKfxBlock(blk: IonValue, ctx: RenderCtx, out: string[], depth: number): void {
  if (depth > 48) {
    return;
  }
  const typeSym = blk.field(KfxSymbols.F_BLOCK_TYPE)?.asSymbol() ?? null;
  const eid = blk.field(KfxSymbols.F_EID)?.asInt() ?? null;

  if (typeSym === KfxSymbols.SYM_IMAGE) {
    out.push('<p', pushIdAttr(eid, ctx), '>');
    const linkHref = resolveAnchorHref(blk.field(KfxSymbols.F_ANCHOR_HREF)?.asSymbol() ?? null, ctx);
    if (linkHref !== null) {
      out.push('<a href="', xmlEscape(linkHref), '">');
    }
    const resSym = blk.field(KfxSymbols.F_RESOURCE)?.asSymbol() ?? null;
    if (resSym !== null) {
      const src = ctx.imgSrcMap.get(resSym);
      if (src !== undefined) {
        const alt = blk.field(KfxSymbols.F_ALT_TEXT)?.asString() ?? '';
        out.push('<img src="', xmlEscape(src), '" alt="', xmlEscape(alt), '" />');
      }
    }
    if (linkHref !== null) {
      out.push('</a>');
    }
    out.push('</p>\n');
    return;
  }

  if (typeSym === KfxSymbols.SYM_TABLE) {
    out.push('<table', pushIdAttr(eid, ctx), '>\n');
    const rows = blk.field(KfxSymbols.F_CONTENT_LIST)?.asList() ?? null;
    if (rows !== null) {
      for (let r = 0; r < rows.length; r++) {
        const row = rows[r];
        const rowEid = row.field(KfxSymbols.F_EID)?.asInt() ?? null;
        out.push('<tr', pushIdAttr(rowEid, ctx), '>');
        const cells = row.field(KfxSymbols.F_CONTENT_LIST)?.asList() ?? null;
        if (cells !== null) {
          for (let c = 0; c < cells.length; c++) {
            const cell = cells[c];
            const cellEid = cell.field(KfxSymbols.F_EID)?.asInt() ?? null;
            out.push('<td', pushIdAttr(cellEid, ctx));
            const cs = cell.field(KfxSymbols.F_COLSPAN)?.asInt() ?? 0;
            if (cs > 1) {
              out.push(' colspan="', String(cs), '"');
            }
            const rs = cell.field(KfxSymbols.F_ROWSPAN)?.asInt() ?? 0;
            if (rs > 1) {
              out.push(' rowspan="', String(rs), '"');
            }
            const cellStyle = cell.field(KfxSymbols.F_STYLE)?.asSymbol() ?? null;
            const cellDir = styleDirInfo(cellStyle, ctx.stylesMap);
            if (cellDir !== null) {
              out.push(' dir="', cellDir, '"');
            }
            const cellFont = styleFontFamily(cellStyle, ctx.stylesMap);
            if (cellFont !== null) {
              out.push(' style="font-family: ', xmlEscape(cellFont), ';"');
            }
            out.push('>');
            renderTextWithStyleEvents(resolveBlockText(cell, ctx), cell, ctx, out);
            out.push('</td>');
          }
        }
        out.push('</tr>\n');
      }
    }
    out.push('</table>\n');
    return;
  }

  const text = resolveBlockText(blk, ctx);
  const children = blk.field(KfxSymbols.F_CONTENT_LIST)?.asList() ?? null;
  const nestedSym = blk.field(KfxSymbols.F_STORY)?.asSymbol() ?? null;
  const nestedStory = nestedSym !== null ? (ctx.storylinesMap.get(nestedSym) ?? null) : null;

  if (text.length > 0) {
    out.push('<p', pushIdAttr(eid, ctx));
    const blkStyle = blk.field(KfxSymbols.F_STYLE)?.asSymbol() ?? null;
    const blkDir = styleDirInfo(blkStyle, ctx.stylesMap);
    if (blkDir !== null) {
      out.push(' dir="', blkDir, '"');
    }
    const blkFont = styleFontFamily(blkStyle, ctx.stylesMap);
    if (blkFont !== null) {
      out.push(' style="font-family: ', xmlEscape(blkFont), ';"');
    }
    out.push('>');
    renderTextWithStyleEvents(text, blk, ctx, out);
    out.push('</p>\n');
  } else if (children !== null || nestedStory !== null) {
    const isList = typeSym === KfxSymbols.SYM_LIST;
    const wrapId = eid !== null && ctx.targetEidsNeeded.has(eid) ? eid : null;
    if (isList) {
      out.push('<ul', pushIdAttr(wrapId, ctx), '>\n');
    } else if (wrapId !== null) {
      out.push('<div id="eid_', String(wrapId), '">\n');
    }
    if (children !== null) {
      for (let i = 0; i < children.length; i++) {
        const child = children[i];
        const s = child.asString();
        if (s !== null) {
          if (s.trim().length > 0) {
            out.push('<p>', xmlEscape(s), '</p>\n');
          }
        } else {
          renderKfxBlock(child, ctx, out, depth + 1);
        }
      }
    }
    if (nestedStory !== null) {
      const nestedBlocks = nestedStory.field(KfxSymbols.F_CONTENT_LIST)?.asList() ?? null;
      if (nestedBlocks !== null) {
        for (let i = 0; i < nestedBlocks.length; i++) {
          renderKfxBlock(nestedBlocks[i], ctx, out, depth + 1);
        }
      }
    }
    if (isList) {
      out.push('</ul>\n');
    } else if (wrapId !== null) {
      out.push('</div>\n');
    }
  }
}

function parseKfxNavUnits(entries: IonValue[], eidToSecIdx: Map<number, number>, depth: number): KfxNavPoint[] {
  if (depth > 16) {
    return [];
  }
  const out: KfxNavPoint[] = [];
  for (let i = 0; i < entries.length; i++) {
    const entry = entries[i];
    const inner = entry.unwrap();
    const rawLabel = inner.field(KfxSymbols.F_NAV_LABEL)
      ?.field(KfxSymbols.F_NAV_LABEL_TEXT)?.asString();
    const label = (rawLabel !== null && rawLabel !== undefined && rawLabel.trim().length > 0)
      ? rawLabel.trim() : 'Section';
    const targetEid = inner.field(KfxSymbols.F_NAV_TARGET)
      ?.field(KfxSymbols.F_EID)?.asInt() ?? null;
    const secIdx = targetEid !== null ? (eidToSecIdx.get(targetEid) ?? 0) : 0;
    const childVals = inner.field(KfxSymbols.F_NAV_UNITS)?.asList() ?? null;
    const subitems = childVals !== null ? parseKfxNavUnits(childVals, eidToSecIdx, depth + 1) : [];
    out.push({ label: label, sectionIndex: secIdx, subitems: subitems });
  }
  return out;
}

function parseKfxToc(
  navVal: IonValue,
  navContainersMap: Map<number, IonValue>,
  eidToSecIdx: Map<number, number>
): KfxNavPoint[] {
  const orders = navVal.asList();
  if (orders === null) {
    return [];
  }
  for (let i = 0; i < orders.length; i++) {
    const containers = orders[i].field(KfxSymbols.F_NAV_CONTAINERS)?.asList() ?? null;
    if (containers === null) {
      continue;
    }
    for (let j = 0; j < containers.length; j++) {
      const item = containers[j];
      let container: IonValue | null = null;
      const sym = item.asSymbol();
      if (sym !== null) {
        container = navContainersMap.get(sym) ?? null;
      } else {
        container = item.unwrap();
      }
      if (container === null) {
        continue;
      }
      if (container.field(KfxSymbols.F_NAV_TYPE)?.asSymbol() !== KfxSymbols.SYM_NAV_TOC_CONTAINER) {
        continue;
      }
      const entries = container.field(KfxSymbols.F_NAV_UNITS)?.asList() ?? null;
      if (entries !== null) {
        return parseKfxNavUnits(entries, eidToSecIdx, 0);
      }
    }
  }
  return [];
}

function extractIonBookMetadata(
  val: IonValue, metadata: KfxMetadata, coverResName: MutableString
): void {
  const cats = val.field(KfxSymbols.F_CATEGORISED_METADATA)?.asList() ?? null;
  if (cats === null) {
    return;
  }
  for (let i = 0; i < cats.length; i++) {
    const cat = cats[i];
    let entries: IonValue[] | null = null;
    let keySym: number = KfxSymbols.F_META_KEY;
    let valSym: number = KfxSymbols.F_META_VALUE;
    const altEntries = cat.field(KfxSymbols.F_METADATA_ENTRIES)?.asList() ?? null;
    if (altEntries !== null) {
      entries = altEntries;
      keySym = KfxSymbols.F_META_KEY;
      valSym = KfxSymbols.F_META_VALUE;
    } else {
      const simplified = cat.field(KfxSymbols.F_META_KEY)?.asList() ?? null;
      if (simplified !== null) {
        entries = simplified;
        keySym = KfxSymbols.F_META_KEY_ALT;
        valSym = KfxSymbols.F_META_VALUE_ALT;
      }
    }
    if (entries === null) {
      continue;
    }
    for (let j = 0; j < entries.length; j++) {
      const key = entries[j].field(keySym)?.asString();
      const rawVal = entries[j].field(valSym)?.asString();
      if (key === null || key === undefined || rawVal === null || rawVal === undefined) {
        continue;
      }
      const trimmed = rawVal.trim();
      if (trimmed.length === 0) {
        continue;
      }
      switch (key) {
        case 'title':
          if (metadata.title === 'Amazon KFX Publication') {
            metadata.title = trimmed;
          }
          break;
        case 'author':
          metadata.authors.push(trimmed);
          break;
        case 'publisher':
          metadata.publishers.push(trimmed);
          break;
        case 'language':
          metadata.languages.push(trimmed);
          break;
        case 'description':
          if (metadata.description.length === 0) {
            metadata.description = trimmed;
          }
          break;
        case 'ASIN':
        case 'book_id':
        case 'content_id':
          if (metadata.identifier.length === 0) {
            metadata.identifier = trimmed;
          }
          break;
        case 'cover_image':
          if (coverResName.value === null) {
            coverResName.value = trimmed;
          }
          break;
        default:
          break;
      }
    }
  }
}

function extractIonLegacyMetadata(val: IonValue, metadata: KfxMetadata): void {
  if (metadata.title === 'Amazon KFX Publication') {
    const t = val.field(KfxSymbols.F_LEGACY_TITLE)?.asString();
    if (t !== null && t !== undefined && t.trim().length > 0) {
      metadata.title = t.trim();
    }
  }
  if (metadata.identifier.length === 0) {
    const id = val.field(KfxSymbols.F_LEGACY_ID)?.asString();
    if (id !== null && id !== undefined && id.trim().length > 0) {
      metadata.identifier = id.trim();
    }
  }
  const author = val.field(KfxSymbols.F_LEGACY_AUTHOR)?.asString();
  if (author !== null && author !== undefined && author.trim().length > 0) {
    metadata.authors.push(author.trim());
  }
  const publisher = val.field(KfxSymbols.F_LEGACY_PUBLISHER)?.asString();
  if (publisher !== null && publisher !== undefined && publisher.trim().length > 0) {
    metadata.publishers.push(publisher.trim());
  }
  const language = val.field(KfxSymbols.F_LEGACY_LANGUAGE)?.asString();
  if (language !== null && language !== undefined && language.trim().length > 0) {
    metadata.languages.push(language.trim());
  }
}

function extractFirstHeading(rawHtml: string): string | null {
  const tags: string[] = ['<p>chapter ', '<p>chapter', '<h1>', '<h2>', '<h3>'];
  const lower = rawHtml.toLowerCase();
  for (let i = 0; i < tags.length; i++) {
    const tag = tags[i];
    const idx = lower.indexOf(tag);
    if (idx >= 0) {
      const start = idx + tag.length;
      const end = rawHtml.indexOf('<', start);
      if (end > start) {
        const txt = rawHtml.substring(start, end).trim();
        if (txt.length > 0 && txt.length < 100) {
          return tag.startsWith('<p>') ? ('CHAPTER ' + txt).replace('CHAPTER CHAPTER', 'CHAPTER') : txt;
        }
      }
    }
  }
  return null;
}

function isKfxTextParagraph(text: string): boolean {
  const lower = text.toLowerCase();
  const badPrefixes: string[] = [
    'resource:', 'cont', 'enty', 'cr!', '!$', '{key:',
    'font-', 'margin-', 'padding-', 'border-', 'style',
    'width', 'height', 'text-align', 'line-height', 'background-',
    '@font-face', '@page'
  ];
  for (let i = 0; i < badPrefixes.length; i++) {
    if (lower.startsWith(badPrefixes[i])) {
      return false;
    }
  }
  const badContains: string[] = [
    'kfxgen_package', 'times new roman', 'generator', 'calibre_pb',
    'oebps/images/', 'com.amazon', 'font_family', 'kfx_style'
  ];
  for (let i = 0; i < badContains.length; i++) {
    if (lower.indexOf(badContains[i]) >= 0) {
      return false;
    }
  }
  return text.trim().length >= 4;
}

function isLegacyMetadataLine(text: string): boolean {
  const lower = text.toLowerCase();
  const keys: string[] = [
    'title:', 'author:', 'creator:', 'publisher:', 'language:',
    'description:', 'isbn:', 'asin:', 'subject:', 'date:', 'rights:'
  ];
  for (let i = 0; i < keys.length; i++) {
    if (lower.startsWith(keys[i])) {
      return true;
    }
  }
  return false;
}

function isLegacyHeading(text: string): boolean {
  return text.length > 0 && text.length < 120 &&
    (text.startsWith('CHAPTER ') || text.startsWith('Chapter ') ||
    text.startsWith('# ') || text.startsWith('## '));
}

/** 将简化 KFX 的纯文本按行/段落切分，过滤元数据行并识别章节标题。 */
function splitLegacyText(text: string, out: string[]): void {
  const lines = text.split(/\r?\n/);
  let current: string = '';
  for (let i = 0; i < lines.length; i++) {
    const line = lines[i].trim();
    if (line.length === 0 || isLegacyMetadataLine(line)) {
      if (current.length >= 4 && isKfxTextParagraph(current)) {
        out.push(xmlEscape(current));
      }
      current = '';
      continue;
    }
    if (isLegacyHeading(line)) {
      if (current.length >= 4 && isKfxTextParagraph(current)) {
        out.push(xmlEscape(current));
      }
      current = '';
      out.push(xmlEscape(line));
      continue;
    }
    if (current.length > 0) {
      current += ' ';
    }
    current += line;
    if (current.length >= 1200) {
      if (isKfxTextParagraph(current)) {
        out.push(xmlEscape(current));
      }
      current = '';
    }
  }
  if (current.length >= 4 && isKfxTextParagraph(current)) {
    out.push(xmlEscape(current));
  }
}

function findSubBytes(data: Uint8Array, start: number, needle: number[]): number {
  const max = data.length - needle.length;
  for (let i = start; i <= max; i++) {
    let matched = true;
    for (let j = 0; j < needle.length; j++) {
      if (data[i + j] !== needle[j]) {
        matched = false;
        break;
      }
    }
    if (matched) {
      return i;
    }
  }
  return -1;
}

/** 从简化 KFX 原始字节中按魔数提取 PNG / JPEG 图片（对应 ebook-rs carve_kfx_images）。 */
function carveKfxImages(
  bytes: Uint8Array, result: KfxParseResult, imageUrlPrefix: string
): string[] {
  const srcs: string[] = [];
  const pngMagic: number[] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A];
  const pngIend: number[] = [0x49, 0x45, 0x4E, 0x44];
  const jpgMagic: number[] = [0xFF, 0xD8, 0xFF];
  const jpgEoi: number[] = [0xFF, 0xD9];
  let i = 0;
  while (i + 8 < bytes.length) {
    if (findSubBytes(bytes, i, pngMagic) === i) {
      const iend = findSubBytes(bytes, i + 8, pngIend);
      if (iend >= 0) {
        const end = Math.min(iend + 8, bytes.length);
        const rel = 'images/img_' + KfxReader.pad4(result.resources.length) + '.png';
        result.resources.push({ path: rel, data: bytes.subarray(i, end) });
        srcs.push(imageUrlPrefix + rel);
        i = end;
        continue;
      }
    }
    if (i + 3 < bytes.length && findSubBytes(bytes, i, jpgMagic) === i) {
      const eoi = findSubBytes(bytes, i + 3, jpgEoi);
      if (eoi >= 0) {
        const end = eoi + 2;
        const len = end - i;
        if (len > 500 && len < 20 * 1024 * 1024) {
          const rel = 'images/img_' + KfxReader.pad4(result.resources.length) + '.jpg';
          result.resources.push({ path: rel, data: bytes.subarray(i, end) });
          srcs.push(imageUrlPrefix + rel);
          i = end;
          continue;
        }
      }
    }
    i++;
  }
  return srcs;
}

function carveKfxTextFragments(bytes: Uint8Array): string[] {
  const fragments: string[] = [];
  const text = utf8Decode(bytes, 0, bytes.length);
  let current: string = '';
  for (let i = 0; i < text.length; i++) {
    const ch = text.charAt(i);
    const code = ch.charCodeAt(0);
    const isControl = code < 0x20 && ch !== '\n' && ch !== '\r' && ch !== '\t';
    if (ch !== '\uFFFD' && !isControl) {
      current += ch;
    } else {
      const trim = current.trim();
      if (trim.length >= 4 && isKfxTextParagraph(trim)) {
        fragments.push(trim);
      }
      current = '';
    }
  }
  const tail = current.trim();
  if (tail.length >= 4 && isKfxTextParagraph(tail)) {
    fragments.push(tail);
  }
  return fragments;
}

function extractTagOrKv(text: string, key: string): string | null {
  const patterns: string[] = [key + ':', key + ' :'];
  const lower = text.toLowerCase();
  for (let p = 0; p < patterns.length; p++) {
    const pat = patterns[p].toLowerCase();
    let from = 0;
    while (from < lower.length) {
      const idx = lower.indexOf(pat, from);
      if (idx < 0) {
        break;
      }
      const start = idx + pat.length;
      const rest = text.substring(start);
      const nl = rest.indexOf('\n');
      const line = (nl >= 0 ? rest.substring(0, nl) : rest).trim();
      const val = line
        .replace(/^:+/, '')
        .trim()
        .replace(/^["']+|["']+$/g, '')
        .replace(/,+$/, '')
        .trim();
      if (val.length > 0 && val.length < 120 && val.indexOf('{') < 0 && val.indexOf('$') < 0) {
        return val;
      }
      from = start;
    }
  }
  return null;
}

function plainTextFromHtml(html: string): string {
  const cleaned = html.replace(/<[^>]*>/g, ' ').replace(/&amp;/g, '&')
    .replace(/&lt;/g, '<').replace(/&gt;/g, '>').replace(/&quot;/g, '"')
    .replace(/&#39;/g, '\'').replace(/\s+/g, ' ').trim();
  return cleaned;
}

function downloadToResource(
  container: KfxContainer,
  entry: KfxIndexEntry,
  rawMediaMap: Map<string, Uint8Array>
): void {
  const raw = container.entryPayload(entry);
  if (raw === null) {
    return;
  }
  const name = resolveLocalSymbol(container, entry.entityId);
  if (name !== null) {
    rawMediaMap.set(name, stripEntyHeader(raw));
  }
}

export class KfxReader {
  static isKfx(bytes: Uint8Array): boolean {
    return KfxContainer.isKfx(bytes);
  }

  /** 从 KFX 原始字节解析出元数据、章节 HTML、目录与图片资源。 */
  static parse(bytes: Uint8Array, imageUrlPrefix: string = ''): KfxParseResult {
    const container = KfxContainer.parse(bytes);
    const metadata = makeDefaultMetadata();
    const result: KfxParseResult = {
      metadata: metadata,
      sections: [],
      toc: [],
      resources: [],
      isIonContainer: container.isIonContainer
    };
    const ctx = new RenderCtx();

    if (!container.isIonContainer) {
      KfxReader.parseLegacy(container, bytes, result, imageUrlPrefix);
      return result;
    }

    const sectionsMap: Map<number, IonValue> = new Map();
    const storylinesMap: Map<number, IonValue> = new Map();
    const contentMap: Map<number, string[]> = new Map();
    const anchorsMap: Map<number, IonValue> = new Map();
    const extResMap: Map<number, IonValue> = new Map();
    const rawMediaMap: Map<string, Uint8Array> = new Map();
    const fontsMap: Map<number, IonValue> = new Map();
    const rawFontsMap: Map<string, Uint8Array> = new Map();
    const stylesMap: Map<number, IonValue> = new Map();
    const navContainersMap: Map<number, IonValue> = new Map();
    let navTocVal: IonValue | null = null;
    const readingOrderSecs: number[] = [];
    const coverResName: MutableString = new MutableString();

    for (let i = 0; i < container.indexEntries.length; i++) {
      const entry = container.indexEntries[i];
      const payloadSlice = container.entryPayload(entry);
      if (payloadSlice === null) {
        continue;
      }
      if (entry.typeId === KfxSymbols.RAW_MEDIA_TYPE || entry.typeId === KfxSymbols.RAW_MEDIA_RESOURCE) {
        downloadToResource(container, entry, rawMediaMap);
        continue;
      }
      if (entry.typeId === KfxSymbols.RAW_FONT_TYPE) {
        const raw = container.entryPayload(entry);
        if (raw !== null) {
          const name = resolveLocalSymbol(container, entry.entityId);
          if (name !== null) {
            rawFontsMap.set(name, stripEntyHeader(raw));
          }
        }
        continue;
      }
      const val = decodeEntyIonValue(payloadSlice);
      if (val === null) {
        continue;
      }
      switch (entry.typeId) {
        case KfxSymbols.BOOK_METADATA:
          extractIonBookMetadata(val, metadata, coverResName);
          break;
        case KfxSymbols.METADATA_RECORD:
          extractIonLegacyMetadata(val, metadata);
          if (readingOrderSecs.length === 0) {
            extractReadingOrderSections(val, readingOrderSecs);
          }
          break;
        case KfxSymbols.DOCUMENT_DATA: {
          const dirSym = val.field(KfxSymbols.F_DIRECTION)?.asSymbol();
          if (dirSym === KfxSymbols.SYM_RTL) {
            metadata.direction = 'rtl';
          } else if (dirSym === KfxSymbols.SYM_LTR) {
            metadata.direction = 'ltr';
          }
          const secs: number[] = [];
          extractReadingOrderSections(val, secs);
          if (secs.length > 0) {
            readingOrderSecs.length = 0;
            for (let k = 0; k < secs.length; k++) {
              readingOrderSecs.push(secs[k]);
            }
          }
          break;
        }
        case KfxSymbols.CONTENT_BODY: {
          const list = val.field(KfxSymbols.F_CONTENT_LIST)?.asList() ?? null;
          const strings: string[] = [];
          if (list !== null) {
            for (let k = 0; k < list.length; k++) {
              strings.push(list[k].asString() ?? '');
            }
          }
          contentMap.set(entry.entityId, strings);
          break;
        }
        case KfxSymbols.STORYLINE_FRAGMENT:
          storylinesMap.set(entry.entityId, val);
          break;
        case KfxSymbols.SECTION_BLOCK:
          sectionsMap.set(entry.entityId, val);
          break;
        case KfxSymbols.NAVIGATION_TOC:
          navTocVal = val;
          break;
        case 391:
          navContainersMap.set(entry.entityId, val);
          break;
        case 266:
          anchorsMap.set(entry.entityId, val);
          break;
        case 164:
          extResMap.set(entry.entityId, val);
          break;
        case 157:
          stylesMap.set(entry.entityId, val);
          break;
        case 262:
          fontsMap.set(entry.entityId, val);
          break;
        default:
          break;
      }
    }

    if (metadata.title.length === 0 || metadata.title === 'Amazon KFX Publication') {
      // 元数据可能来自简化结构，尝试从容器负载中提取
      const payloadText = utf8Decode(container.payload, 0, Math.min(container.payload.length, 65536));
      const found = extractTagOrKv(payloadText, 'title');
      metadata.title = found !== null ? found : 'Amazon KFX Publication';
    }
    if (metadata.authors.length === 0) {
      metadata.authors.push('Unknown Author');
    }
    if (metadata.languages.length === 0) {
      metadata.languages.push('en');
    }

    // 结构化正文重建（仅在存在阅读顺序与章节块时）
    if (readingOrderSecs.length > 0 && sectionsMap.size > 0) {
      const extSyms = Array.from(extResMap.keys()).sort((a, b) => a - b);
      let imgCounter = 0;
      const coverSymName = coverResName.value;
      for (let i = 0; i < extSyms.length; i++) {
        const extSym = extSyms[i];
        const extVal = extResMap.get(extSym);
        if (extVal === undefined) {
          continue;
        }
        const loc = extVal.field(KfxSymbols.F_LOCATION)?.asString() ?? null;
        const mime = extVal.field(KfxSymbols.F_MIME)?.asString() ?? '';
        const fmtSym = extVal.field(KfxSymbols.F_FORMAT)?.asSymbol() ?? null;
        const symName = resolveLocalSymbol(container, extSym);
        let data: Uint8Array | undefined = loc !== null ? rawMediaMap.get(loc) : undefined;
        if (data === undefined && symName !== null) {
          data = rawMediaMap.get(symName);
        }
        if (data !== undefined) {
          const ext = imageExtFromMeta(mime, fmtSym, data);
          const rel = 'images/img_' + KfxReader.pad4(imgCounter) + '.' + ext;
          imgCounter++;
          result.resources.push({ path: rel, data: data });
          ctx.imgSrcMap.set(extSym, imageUrlPrefix + rel);
          if (coverSymName !== null && symName !== null && coverSymName === symName) {
            metadata.coverPath = rel;
          }
        }
      }

      // 预扫描每个章节的 storyline 与 EID，供目录/跨章超链接解析
      const orderedStorySyms: number[][] = [];
      for (let sIdx = 0; sIdx < readingOrderSecs.length; sIdx++) {
        const secSym = readingOrderSecs[sIdx];
        const stories: number[] = [];
        const secVal = sectionsMap.get(secSym);
        if (secVal !== undefined) {
          collectSectionStoriesAndEids(secVal, stories, ctx.eidToSecIdx, sIdx);
          for (let k = 0; k < stories.length; k++) {
            const stVal = storylinesMap.get(stories[k]);
            if (stVal !== undefined) {
              collectStorylineEids(stVal, ctx.eidToSecIdx, sIdx);
            }
          }
        }
        orderedStorySyms.push(stories);
      }
      anchorsMap.forEach((ancVal) => {
        const pos = ancVal.field(KfxSymbols.F_ANCHOR_POS);
        if (pos !== null && pos !== undefined) {
          const eid = pos.field(KfxSymbols.F_EID)?.asInt();
          if (eid !== null && eid !== undefined) {
            ctx.targetEidsNeeded.add(eid);
          }
        }
      });

      ctx.contentMap = contentMap;
      ctx.storylinesMap = storylinesMap;
      ctx.anchorsMap = anchorsMap;
      ctx.stylesMap = stylesMap;

      for (let idx = 0; idx < orderedStorySyms.length; idx++) {
        const stories = orderedStorySyms[idx];
        const parts: string[] = [];
        for (let k = 0; k < stories.length; k++) {
          const stVal = storylinesMap.get(stories[k]);
          if (stVal === undefined) {
            continue;
          }
          const blocks = stVal.field(KfxSymbols.F_CONTENT_LIST)?.asList() ?? null;
          if (blocks !== null) {
            for (let b = 0; b < blocks.length; b++) {
              renderKfxBlock(blocks[b], ctx, parts, 0);
            }
          }
        }
        const rawHtml = parts.join('');
        result.sections.push({
          index: idx,
          html: rawHtml,
          plainText: plainTextFromHtml(rawHtml)
        });
      }

      if (navTocVal !== null) {
        result.toc = parseKfxToc(navTocVal, navContainersMap, ctx.eidToSecIdx);
      }
      if (result.toc.length === 0) {
        for (let idx = 0; idx < result.sections.length; idx++) {
          const label = extractFirstHeading(result.sections[idx].html) ?? ('Section ' + String(idx + 1));
          result.toc.push({ label: label, sectionIndex: idx, subitems: [] });
        }
      }
      return result;
    }

    // 兜底：Ion 容器但缺少结构化章节，按内容体/文本片段分组
    const fragments: string[] = [];
    contentMap.forEach((list) => {
      for (let i = 0; i < list.length; i++) {
        if (list[i].trim().length > 0) {
          fragments.push(list[i].trim());
        }
      }
    });
    if (fragments.length === 0) {
      const rawText = utf8Decode(container.payload, 0, container.payload.length);
      // 对大文件直接按行筛选可读文本
      const lines = rawText.split(/\r?\n/);
      for (let i = 0; i < lines.length; i++) {
        const t = lines[i].trim();
        if (t.length >= 4 && isKfxTextParagraph(t)) {
          fragments.push(xmlEscape(t));
        }
      }
    }
    KfxReader.groupFragments(fragments, metadata, result);
    return result;
  }

  static pad4(n: number): string {
    let s = String(n);
    while (s.length < 4) {
      s = '0' + s;
    }
    return s;
  }

  /** 非 Ion 传统/简化 KFX 容器的降级解析。 */
  private static parseLegacy(
    container: KfxContainer, bytes: Uint8Array, result: KfxParseResult, imageUrlPrefix: string
  ): void {
    const fragments: string[] = [];
    for (let i = 0; i < container.indexEntries.length; i++) {
      const entry = container.indexEntries[i];
      if (entry.typeId === KfxSymbols.STORYLINE_FRAGMENT ||
        entry.typeId === KfxSymbols.SECTION_BLOCK ||
        entry.typeId === KfxSymbols.CONTENT_BODY) {
        const raw = container.entryPayload(entry);
        if (raw === null) {
          continue;
        }
        // 简化容器也可能用 ENTY + Ion 承载 $145 内容体
        const ionVal = decodeEntyIonValue(raw);
        if (ionVal !== null) {
          const list = ionVal.field(KfxSymbols.F_CONTENT_LIST)?.asList() ?? null;
          if (list !== null) {
            for (let k = 0; k < list.length; k++) {
              const s = list[k].asString();
              if (s !== null && s.trim().length > 0) {
                splitLegacyText(s, fragments);
              }
            }
            continue;
          }
        }
        splitLegacyText(utf8Decode(raw, 0, raw.length), fragments);
      }
    }
    const payloadScan = utf8Decode(container.payload, 0, Math.min(container.payload.length, 262144));
    const fullScan = utf8Decode(bytes, 0, Math.min(bytes.length, 262144));
    const foundTitle = extractTagOrKv(payloadScan, 'title') ?? extractTagOrKv(fullScan, 'title');
    if (foundTitle !== null) {
      result.metadata.title = foundTitle;
    }
    const foundAuthor = extractTagOrKv(payloadScan, 'author') ?? extractTagOrKv(fullScan, 'author');
    if (foundAuthor !== null) {
      result.metadata.authors = [foundAuthor];
    }
    const foundLang = extractTagOrKv(payloadScan, 'language') ?? extractTagOrKv(fullScan, 'language');
    if (foundLang !== null) {
      result.metadata.languages = [foundLang];
    }
    const foundPublisher = extractTagOrKv(payloadScan, 'publisher') ?? extractTagOrKv(fullScan, 'publisher');
    if (foundPublisher !== null) {
      result.metadata.publishers = [foundPublisher];
    }
    if (result.metadata.authors.length === 0) {
      result.metadata.authors.push('Unknown Author');
    }
    if (result.metadata.languages.length === 0) {
      result.metadata.languages.push('en');
    }
    if (fragments.length === 0) {
      const carved = carveKfxTextFragments(bytes);
      for (let i = 0; i < carved.length; i++) {
        fragments.push(xmlEscape(carved[i]));
      }
    }
    KfxReader.groupFragments(fragments, result.metadata, result);
    // 简化容器中的内嵌图片按 PNG/JPEG 魔数提取
    const imgSrcs = carveKfxImages(bytes, result, imageUrlPrefix);
    if (imgSrcs.length > 0 && result.sections.length > 0) {
      let imgHtml = '';
      for (let i = 0; i < imgSrcs.length; i++) {
        imgHtml += '<p><img src="' + xmlEscape(imgSrcs[i]) + '" alt="" /></p>\n';
      }
      const last = result.sections[result.sections.length - 1];
      last.html += imgHtml;
      last.plainText = plainTextFromHtml(last.html);
    }
  }

  private static groupFragments(
    fragments: string[], metadata: KfxMetadata, result: KfxParseResult
  ): void {
    const chapters: LegacyChapter[] = [];
    let current = new LegacyChapter();
    for (let i = 0; i < fragments.length; i++) {
      const frag = fragments[i];
      const isHeader = isLegacyHeading(frag);
      if (isHeader && current.body.trim().length > 0) {
        chapters.push(current);
        current = new LegacyChapter();
      }
      if (isHeader) {
        current.heading = frag;
      } else {
        current.body += '<p>' + frag + '</p>\n';
      }
      if (current.body.length >= 18000 && !isHeader) {
        chapters.push(current);
        current = new LegacyChapter();
      }
    }
    if (current.body.trim().length > 0 || current.heading.length > 0) {
      chapters.push(current);
    }
    if (chapters.length === 0) {
      const html = '<h1>' + xmlEscape(metadata.title) + '</h1>';
      result.sections.push({ index: 0, html: html, plainText: plainTextFromHtml(html) });
      result.toc.push({ label: metadata.title, sectionIndex: 0, subitems: [] });
      return;
    }
    for (let i = 0; i < chapters.length; i++) {
      const ch = chapters[i];
      const label = ch.heading.length > 0
        ? ch.heading
        : (extractFirstHeading(ch.body) ?? ('Section ' + String(i + 1)));
      const rawHtml = '<div class="kfx-section"><h2>' + xmlEscape(label) + '</h2><div>' +
        ch.body + '</div></div>';
      result.sections.push({
        index: i,
        html: rawHtml,
        plainText: plainTextFromHtml(rawHtml)
      });
      result.toc.push({ label: label, sectionIndex: i, subitems: [] });
    }
  }
}
