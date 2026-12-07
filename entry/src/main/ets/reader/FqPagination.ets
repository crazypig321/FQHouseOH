/**
 * 自定义阅读页分页排版引擎（ReaderPage 专用，不依赖 Reader Kit）：
 *
 * 输入：段落数组（首段章题；非标题段已带 '\u3000\u3000' 缩进前缀）+
 *       排版几何（FqReaderLayoutMetrics，px 基准）+ 每段段评数。
 * 流程：逐段逐字符测量断行（字符宽度缓存 + 行首/行尾禁则回退）→
 *       按页高装页（行高/段前距/章题上下距计入；段评气泡优先行内化拼在末行后，
 *       放不下时窄列重排末行或回退独立气泡行）→
 *       输出 FqReaderPageData[]（片段 + 行集合 + 气泡命中区 + 页首位置）。
 * 渲染约定：引擎切好的行逐行入片段（lines/lineSpaceFp），渲染端逐行 Text 呈现，
 * 行数与装页记账零分歧（章中页填满，页底不裁不空）；满行行尾空隙由渲染端按
 * lineSpaceFp 以 letterSpacing 补齐右边（段末末行/章题行不拉伸，同上下滚动 JUSTIFY 视觉）；
 * 行预算留 1/4 全角字宽安全余量，保证每行实渲染不超一行宽。
 * measureText 仅支持 HarmonyOS Sans（自定义字体名会被忽略），
 * 自定义阅读字体时测量回调由 ReaderPage 以「全角 1em 步进 + 半角系统测量」合成。
 */

import { FqChapterLayout, FqPageBubble, FqPageFragment, FqReaderLayoutMetrics,
  FqReaderPageData } from './ReaderTypes';

/** 文本宽度测量回调：(文本, 字号fp, 字重) → 宽度 px（UIContext.getMeasureUtils().measureText 包装）。 */
export type FqMeasureFn = (text: string, fontSizeFp: number, fontWeight: string) => number;

/** 节流排版选项：逐段累计字符预算，耗尽让出 UI 线程一帧（进出阅读页转场/翻页满帧）；
 *  让出后 shouldContinue 为假（换章/重排/离页等 token 失配）时中止排版返回 null。
 *  分页算法与结果和同步排版逐位一致，纯调度改动。 */
export interface FqLayoutYieldOptions {
  /** 每个排版分片的字符预算（累计处理字符数超过即让出一次）。 */
  budgetChars: number;
  /** 让出后的继续校验：false = 排版已过期，中止。 */
  shouldContinue: () => boolean;
  /** 让出实现（ReaderPage 注入 setTimeout 0）。 */
  yieldFn: () => Promise<void>;
}

/** 行首禁则字符（收尾标点不可居行首）。 */
const FQ_LINE_HEAD_BAN: string = '，。！？；：、…—～·”’』」）］｝》〉';

/** 行尾禁则字符（起始标点不可居行尾）。 */
const FQ_LINE_TAIL_BAN: string = '‘“『「（［｛《〈';

export class FqPaginationEngine {
  private readonly measureFn: FqMeasureFn;
  /** 单字符宽度缓存（key: char|size|weight）。 */
  private readonly widthCache: Map<string, number> = new Map<string, number>();

  constructor(measureFn: FqMeasureFn) {
    this.measureFn = measureFn;
  }

  /** 单字符宽度（缓存）。 */
  private charWidth(ch: string, fontFp: number, weight: string): number {
    const key: string = `${ch}|${fontFp}|${weight}`;
    const cached: number | undefined = this.widthCache.get(key);
    if (cached !== undefined) {
      return cached;
    }
    const width: number = this.measureFn(ch, fontFp, weight);
    this.widthCache.set(key, width);
    return width;
  }

  /** 段落断行：单字符宽度缓存累加（O(N) 快，调字号重排不卡顿），累加超宽时整行实测验证
   * （含标点压缩），使断行行数与 Text 自然换行一致（减少页底留空）；禁则回退。
   * 安全余量：行预算扣 1/4 全角字宽——渲染端逐行 Text（maxLines(1)）恒单行呈现，
   * 行宽不超一行宽（防末字被裁），行数与装页记账零分歧。 */
  private splitLines(text: string, firstMaxW: number, restMaxW: number,
    fontFp: number, weight: string): string[] {
    // 码点切字符（代理对合并，emoji 安全）
    const chars: string[] = [];
    for (let pos: number = 0; pos < text.length; pos++) {
      const code: number = text.charCodeAt(pos);
      if (code >= 0xd800 && code <= 0xdbff && pos + 1 < text.length) {
        const low: number = text.charCodeAt(pos + 1);
        if (low >= 0xdc00 && low <= 0xdfff) {
          chars.push(text.substring(pos, pos + 2));
          pos += 1;
          continue;
        }
      }
      chars.push(text.charAt(pos));
    }
    const lines: string[] = [];
    // 行预算 = 内容宽 - 1/4 全角字宽（防测量误差致逐行 Text 末字被裁）
    const safetyPx: number = this.measureFn('汉', fontFp, weight) / 4;
    let cur: string = '';
    let curW: number = 0;
    let maxW: number = firstMaxW - safetyPx;
    for (let index: number = 0; index < chars.length; index++) {
      const ch: string = chars[index];
      const w: number = this.charWidth(ch, fontFp, weight);
      if (cur.length > 0 && curW + w > maxW) {
        // 累加超宽：整行实测验证（含标点压缩），若整行仍 <= 预算则继续放（标点压缩省空间）
        if (this.measureFn(cur + ch, fontFp, weight) <= maxW) {
          cur += ch;
          curW += w;
          continue;
        }
        let cut: number = cur.length;
        // 行尾禁则：切点前字符为起始标点 → 一并下移
        if (cut > 1 && FQ_LINE_TAIL_BAN.indexOf(cur.charAt(cut - 1)) >= 0) {
          cut -= 1;
        }
        // 行首禁则：下行首字符为收尾标点 → 行尾再下移一个字符（至多回退 2 次）
        let nextFirst: string = cut < cur.length ? cur.charAt(cut) : ch;
        let retreat: number = 0;
        while (retreat < 2 && cut > 1 && FQ_LINE_HEAD_BAN.indexOf(nextFirst) >= 0) {
          cut -= 1;
          retreat += 1;
          nextFirst = cut < cur.length ? cur.charAt(cut) : ch;
        }
        lines.push(cur.substring(0, cut));
        cur = cur.substring(cut) + ch;
        curW = this.measureFn(cur, fontFp, weight);
        maxW = restMaxW - safetyPx;
      } else {
        cur += ch;
        curW += w;
      }
    }
    if (cur.length > 0) {
      lines.push(cur);
    }
    return lines;
  }

  /** 行尾拉伸（fp）：满行（非段末末行）按「栏宽 - 6px 防裁切余量」补齐行尾空隙，
   *  上限两个全角字宽（禁则回退至多 2 字，防拉伸过疏）；段末末行/超宽行返回 0。 */
  private lineStretchFp(metrics: FqReaderLayoutMetrics, line: string,
    fontFp: number, weight: string, stretch: boolean): number {
    if (!stretch) {
      return 0;
    }
    const charW: number = this.measureFn('汉', fontFp, weight);
    const lineWidth: number = metrics.columnWidthPx > 0
      ? metrics.columnWidthPx : metrics.contentWidthPx;
    const slack: number = Math.min(lineWidth - 6
      - this.measureFn(line, fontFp, weight), charW * 2);
    if (slack <= 0) {
      return 0;
    }
    const count: number = FqPaginationEngine.codePointCount(line);
    if (count <= 1) {
      return 0;
    }
    // px → fp（letterSpacing 单位 fp）；按码点数均摊（letterSpacing 作用于每个字符后）
    return slack / count / metrics.textDensity;
  }

  /** 码点数（代理对计 1）。 */
  private static codePointCount(text: string): number {
    let count: number = 0;
    for (let pos: number = 0; pos < text.length; pos++) {
      const code: number = text.charCodeAt(pos);
      if (code >= 0xdc00 && code <= 0xdfff) {
        continue;
      }
      count += 1;
    }
    return count;
  }

  /** 气泡宽度（px）：行内渲染仅一枚图标（FqPageCanvas ImageSpan，计数 Span 已移除），
   *  估算 = 图标宽（vp→px）+ 安全余量；与实际渲染宽一致，inline 判定不虚报
   *  （虚报会每段多记一行幻影行高，多段累积成页底大片空白）。 */
  private bubbleWidthPx(metrics: FqReaderLayoutMetrics): number {
    return metrics.bubbleIconFp * metrics.density + 2 * metrics.density;
  }

  /** 章节装页：返回带片段/行/页首位置的完整分页结果（双页模式按栏装页：
   *  一栏装满切同页下一栏，末栏装满才收页；跨栏段落拆多片段，片段记所属栏）。
   *  传 yieldOptions 时逐段节流让出 UI 线程，排版过期（shouldContinue 为假）返回 null；
   *  不传时行为与同步排版完全一致（仅包一层 Promise）。 */
  public async layout(chapterIndex: number, paragraphs: string[], metrics: FqReaderLayoutMetrics,
    commentCounts: number[], yieldOptions?: FqLayoutYieldOptions): Promise<FqChapterLayout | null> {
    const result: FqChapterLayout = new FqChapterLayout(chapterIndex);
    result.paragraphs = paragraphs.slice();
    result.commentCounts = commentCounts.slice();
    const pages: FqReaderPageData[] = [];
    let page: FqReaderPageData = new FqReaderPageData();
    let used: number = 0;
    let column: number = 0;
    let frag: FqPageFragment | null = null;
    const contentH: number = metrics.contentHeightPx;
    const lineWidth: number = metrics.columnWidthPx > 0
      ? metrics.columnWidthPx : metrics.contentWidthPx;
    // 节流记账：剩余字符预算（无 yieldOptions 时恒为 0 跳过让出分支）
    let budget: number = yieldOptions !== undefined ? yieldOptions.budgetChars : 0;
    for (let para: number = 0; para < paragraphs.length; para++) {
      const text: string = paragraphs[para];
      if (text.length === 0) {
        continue;
      }
      const isTitle: boolean = para === 0;
      const fontFp: number = isTitle ? metrics.titleFontFp : metrics.fontSizeFp;
      const weight: string = isTitle ? 'bold' : '400';
      const lineH: number = isTitle ? metrics.titleLinePx : metrics.lineHeightPx;
      // 段落文本已含 '\u3000\u3000' 缩进前缀：首行预算即栏宽。
      // 再扣 indentPx 属双扣缩进，会导致每段首行提前 ~2 字换行、整页文字挤向左侧。
      const lines: string[] = this.splitLines(text, lineWidth, lineWidth,
        fontFp, weight);
      let charIdx: number = 0;
      for (let li: number = 0; li < lines.length; li++) {
        const blockTop: number = li === 0 ? (isTitle ? metrics.titleTopPx : metrics.paraGapPx) : 0;
        const need: number = blockTop + lineH;
        if (used > 0 && used + need > contentH) {
          // 装不下：双页先切同页下一栏，末栏才收页开新页（重置栏位）；
          // used > 0 ≡ 原单栏 page.fragments.length > 0 保护（栏非空才切，防空栏/空页）
          if (column + 1 < metrics.columns) {
            column += 1;
            used = 0;
            frag = null;
          } else {
            pages.push(page);
            page = new FqReaderPageData();
            used = 0;
            column = 0;
            frag = null;
          }
        }
        if (frag === null || frag.paraIndex !== para || frag.column !== column) {
          frag = new FqPageFragment(para, isTitle);
          frag.column = column;
          frag.startChar = charIdx;
          page.fragments.push(frag);
          if (page.startPara < 0) {
            page.startPara = para;
            page.startChar = charIdx;
          }
        }
        // 逐行入片段：渲染端逐行 Text 呈现，断行/行数与装页记账零分歧（章中页填满）
        frag.lines.push(lines[li]);
        // 满行行尾拉伸（fp）：安全余量/禁则回退的行尾空隙由渲染端 letterSpacing 补齐；
        // 段末末行/章题行不拉伸（同上下滚动 JUSTIFY：末行左起自然收尾）
        frag.lineSpaceFp.push(this.lineStretchFp(metrics, lines[li], fontFp, weight,
          !isTitle && li < lines.length - 1));
        frag.text += lines[li];
        charIdx += lines[li].length;
        frag.endChar = charIdx;
        used += need;
      }
      if (frag !== null) {
        frag.isParaEnd = true;
      }
      if (isTitle) {
        used += metrics.titleBottomPx;
      } else if (commentCounts.length > para && commentCounts[para] > 0) {
        // 段评气泡行内渲染在段尾 Text 内（FqPageCanvas：ImageSpan 图标拼在末行后）：
        // 末行剩余宽度放得下 → 0 额外行高；放不下气泡随 Text 换行 → 计一行行高；
        // 连该行也放不下 → 双页先切下一栏，末栏收页，气泡独立片段开新栏/新页（同计一行行高）。
        // bubbleWidthPx 与渲染同为纯图标宽：inline 判定须与实际渲染宽一致，
        // 虚报会每段多记一行幻影行高（页底大片空白的根因）。
        const count: number = commentCounts[para];
        const bubbleW: number = this.bubbleWidthPx(metrics);
        const lastLineW: number = this.measureFn(lines[lines.length - 1], fontFp, weight);
        // inline 判定：末行 + 图标宽 + 小安全余量 ≤ 栏宽（测量与渲染同源，余量只需吸收
        // 字体度量误差，不再扣整字宽）。判「放不下」时图标独立成行渲染（bubbleOwnRow），
        // 收一行行高、渲染一行行高——判定偏差不再产生幻影行高（页底空白）或行溢出。
        const inline: boolean = lastLineW + bubbleW
          <= lineWidth - 4 * metrics.density;
        const charge: number = inline ? 0 : lineH;
        if (!inline && used + charge > contentH && column + 1 < metrics.columns) {
          // 本栏放不下独立气泡行：气泡独立片段开下一栏
          column += 1;
          used = 0;
          const bubbleFrag: FqPageFragment = new FqPageFragment(para, false);
          bubbleFrag.column = column;
          bubbleFrag.startChar = text.length;
          bubbleFrag.endChar = text.length;
          bubbleFrag.isParaEnd = true;
          bubbleFrag.showBubble = true;
          bubbleFrag.lines.push('');
          bubbleFrag.lineSpaceFp.push(0);
          page.fragments.push(bubbleFrag);
          page.startPara = page.startPara < 0 ? para : page.startPara;
          frag = bubbleFrag;
          page.bubbles.push(new FqPageBubble(para,
            metrics.headerZoneVp + metrics.contentTopVp,
            metrics.bubbleRowPx / metrics.density,
            this.bubbleXVp(metrics, column),
            bubbleW / metrics.density));
          used += charge;
        } else if (!inline && page.fragments.length > 0 && used + charge > contentH) {
          pages.push(page);
          page = new FqReaderPageData();
          used = 0;
          column = 0;
          const bubbleFrag: FqPageFragment = new FqPageFragment(para, false);
          bubbleFrag.column = column;
          bubbleFrag.startChar = text.length;
          bubbleFrag.endChar = text.length;
          bubbleFrag.isParaEnd = true;
          bubbleFrag.showBubble = true;
          bubbleFrag.lines.push('');
          bubbleFrag.lineSpaceFp.push(0);
          page.fragments.push(bubbleFrag);
          page.startPara = para;
          page.startChar = text.length;
          frag = bubbleFrag;
          page.bubbles.push(new FqPageBubble(para,
            metrics.headerZoneVp + metrics.contentTopVp,
            metrics.bubbleRowPx / metrics.density,
            this.bubbleXVp(metrics, column),
            bubbleW / metrics.density));
          used += charge;
        } else if (frag !== null) {
          frag.showBubble = true;
          frag.bubbleOwnRow = !inline;
          page.bubbles.push(new FqPageBubble(para,
            metrics.headerZoneVp + metrics.contentTopVp + (used - (inline ? lineH : 0)) / metrics.density,
            metrics.bubbleRowPx / metrics.density,
            this.bubbleXVp(metrics, column),
            bubbleW / metrics.density));
          used += charge;
        }
      }
      // 节流让出：字符预算耗尽时让出 UI 线程一帧；排版过期（token 失配）中止
      if (yieldOptions !== undefined) {
        budget -= text.length;
        if (budget <= 0) {
          await yieldOptions.yieldFn();
          if (!yieldOptions.shouldContinue()) {
            return null;
          }
          budget = yieldOptions.budgetChars;
        }
      }
    }
    if (page.fragments.length > 0) {
      pages.push(page);
    }
    result.pages = pages;
    return result;
  }

  /** 气泡左缘 x（vp，相对页容器）：单栏 = 左右边距；双栏含栏偏移。 */
  private bubbleXVp(metrics: FqReaderLayoutMetrics, column: number): number {
    return metrics.sidePaddingVp
      + column * (metrics.columnWidthPx + metrics.columnGapPx) / metrics.density;
  }
}

/** 页首位置 → 页下标（进度恢复/重排定位）：返回最后一个起始位置 ≤ 目标位置的页。 */
export function fqPageIndexForPosition(pages: FqReaderPageData[], para: number, char: number): number {
  let result: number = 0;
  for (let index: number = 0; index < pages.length; index++) {
    const page: FqReaderPageData = pages[index];
    if (page.startPara < 0) {
      continue;
    }
    if (page.startPara < para || (page.startPara === para && page.startChar <= char)) {
      result = index;
    } else {
      break;
    }
  }
  return result;
}
