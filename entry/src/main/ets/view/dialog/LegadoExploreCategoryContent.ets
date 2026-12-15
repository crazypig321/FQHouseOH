/**
 * 「发现分类」弹窗内容（发现页右上角「分类」按钮 → DialogManager.ShowExploreCategory
 * 打开，由宿主页 Index 的 CustomContentDialog 装配）。
 * 两种展示模式（aboutToAppear 按 kinds 结构自动选择）：
 * - 分组头模式（主流）：url 为空的 kind 是分组头（如出版图书/男生/女生），
 *   分组头 → 一级横向 tab，其后带 url 的分类 → 三列词网格（同名头合并，
 *   头之前的散分类归隐式「分类」组）；
 * - 冒号层级兜底：无分组头时按 title 的「:」层级展示（Legado 惯例，如「男生:玄幻:完本」）
 *   —— 一级 tab + 左侧二级竖栏 + 右侧词网格，浅层自动退化。
 * select/text 等控件类 kind 一律不展示。点词即选并关弹窗（回调携带原始分类下标）。
 */

import { DialogManager } from '../../utils/DialogUtils';
import { appState } from '../../entryability/AppState';
import { FqLegadoExploreKind } from '../../model/FqLegadoModels';

/** 左侧二级栏宽度（对齐首页分类弹窗）。 */
const FQ_EXPLORE_RAIL_WIDTH: number = 75;
/** 词网格区固定高度（左右各自独立滚动）。 */
const FQ_EXPLORE_PANE_HEIGHT: number = 380;

/** 是否可点选的分类项（url 非空且非控件类 kind；url 为空 = 分组头，select/text 等为控件）。 */
function isSelectableKind(kind: FqLegadoExploreKind): boolean {
  if (kind.url.length === 0) {
    return false;
  }
  return kind.kindType === '' || kind.kindType === 'url';
}

/** 分组头模式的分组：标题 + 组内分类词。 */
class KindSection {
  title: string;
  words: WordEntry[] = [];

  constructor(title: string) {
    this.title = title;
  }
}

/** 词网格条目：显示文案 + 原始分类下标。 */
class WordEntry {
  label: string;
  kindIndex: number;

  constructor(label: string, kindIndex: number) {
    this.label = label;
    this.kindIndex = kindIndex;
  }
}

/** 冒号层级节点：kind 原始下标 + title 按「:」拆出的层级段。 */
class KindSegNode {
  kindIndex: number;
  segs: string[];

  constructor(kind: FqLegadoExploreKind, kindIndex: number) {
    this.kindIndex = kindIndex;
    const raw: string = kind.title.length > 0 ? kind.title : '分类';
    const parts: string[] = raw.replace(/：/g, ':').split(':');
    const segs: string[] = [];
    for (const part of parts) {
      const seg: string = part.trim();
      if (seg.length > 0) {
        segs.push(seg);
      }
    }
    if (segs.length === 0) {
      segs.push('分类');
    }
    this.segs = segs;
  }
}

@ComponentV2
export struct LegadoExploreCategoryContent {
  /** 分组头模式的分组列表。 */
  private sections: KindSection[] = [];
  /** 是否启用分组头模式（有分组头时）。 */
  @Local useSections: boolean = false;
  /** 当前分组 tab 下标。 */
  @Local sectionIndex: number = 0;
  /** 冒号兜底层级节点。 */
  private nodes: KindSegNode[] = [];
  /** 冒号兜底：当前一级 tab 下标。 */
  @Local l1Index: number = 0;
  /** 冒号兜底：当前二级栏下标。 */
  @Local l2Index: number = 0;

  aboutToAppear(): void {
    const kinds: FqLegadoExploreKind[] = DialogManager.exploreCategoryKinds;
    const current: number = DialogManager.exploreCategoryIndex;
    this.buildSections(kinds);
    if (this.sections.length > 0) {
      // 分组头模式：由当前选中分类定位所在分组
      this.useSections = true;
      const located: number = this.locateSection(current);
      this.sectionIndex = located >= 0 ? located : 0;
      return;
    }
    // 冒号层级兜底：无分组头，按「:」拆层（控件跳过）
    this.nodes = [];
    for (let index: number = 0; index < kinds.length; index++) {
      if (!isSelectableKind(kinds[index])) {
        continue;
      }
      this.nodes.push(new KindSegNode(kinds[index], index));
    }
    if (current >= 0 && current < this.nodes.length) {
      const segs: string[] = this.nodes[current].segs;
      const l1: number = this.l1Values().indexOf(segs[0]);
      this.l1Index = l1 >= 0 ? l1 : 0;
      const l2: number = segs.length >= 2 ? this.l2Values().indexOf(segs[1]) : -1;
      this.l2Index = l2 >= 0 ? l2 : 0;
    }
  }

  build() {
    Column() {
      if (this.useSections) {
        if (this.sections.length > 1) {
          this.SectionTabs()
          Divider()
            .strokeWidth(0.5)
            .color($r('sys.color.comp_divider'))
            .margin({ top: 8, bottom: 14 })
        }
        this.SectionWordPane()
      } else {
        if (this.l1Values().length > 1) {
          this.LevelTabs()
          Divider()
            .strokeWidth(0.5)
            .color($r('sys.color.comp_divider'))
            .margin({ top: 8, bottom: 14 })
        }
        Row({ space: 10 }) {
          if (this.railVisible()) {
            this.GroupRail()
          }
          this.WordPane()
        }
        .width('100%')
        .height(FQ_EXPLORE_PANE_HEIGHT)
        .alignItems(VerticalAlign.Top)
      }
    }
    .width('100%')
  }

  /** 分组头模式：一级横向 tab（样式对齐首页分类弹窗）。 */
  @Builder
  private SectionTabs() {
    List({ space: 22 }) {
      ForEach(this.sections, (section: KindSection, index: number) => {
        ListItem() {
          Column({ space: 4 }) {
            Text(section.title)
              .fontSize(15)
              .fontWeight(this.sectionIndex === index ? 700 : 400)
              .fontColor(this.sectionIndex === index
                ? $r('sys.color.font_primary') : $r('sys.color.font_tertiary'))
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
            Column()
              .width(16)
              .height(3)
              .borderRadius(2)
              .backgroundColor(this.sectionIndex === index ? appState.accentColor : Color.Transparent)
          }
          .alignItems(HorizontalAlign.Center)
          .onClick((): void => {
            this.sectionIndex = index;
          })
        }
      }, (section: KindSection): string => section.title)
    }
    .listDirection(Axis.Horizontal)
    .scrollBar(BarState.Off)
    .edgeEffect(EdgeEffect.None)
    .width('100%')
    .height(38)
    .alignListItem(ListItemAlign.Center)
    .fadingEdge(true)
    .padding({ left: 4, right: 4 })
  }

  /** 分组头模式：当前分组词三列网格（点词即选并关弹窗）。 */
  @Builder
  private SectionWordPane() {
    Grid() {
      ForEach(this.currentSectionWords(), (entry: WordEntry) => {
        GridItem() {
          this.WordChip(entry)
        }
      }, (entry: WordEntry): string => `${entry.kindIndex}`)
    }
    .columnsTemplate('1fr 1fr 1fr')
    .width('100%')
    .height(FQ_EXPLORE_PANE_HEIGHT)
    .columnsGap(10)
    .rowsGap(10)
    .scrollBar(BarState.Off)
    .edgeEffect(EdgeEffect.Spring)
    .padding({ left: 4, right: 4, top: 4, bottom: 4 })
  }

  /** 冒号兜底：一级横向 tab（样式对齐首页分类弹窗 LevelTabs）。 */
  @Builder
  private LevelTabs() {
    List({ space: 22 }) {
      ForEach(this.l1Values(), (label: string, index: number) => {
        ListItem() {
          Column({ space: 4 }) {
            Text(label)
              .fontSize(15)
              .fontWeight(this.l1Index === index ? 700 : 400)
              .fontColor(this.l1Index === index
                ? $r('sys.color.font_primary') : $r('sys.color.font_tertiary'))
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
            Column()
              .width(16)
              .height(3)
              .borderRadius(2)
              .backgroundColor(this.l1Index === index ? appState.accentColor : Color.Transparent)
          }
          .alignItems(HorizontalAlign.Center)
          .onClick((): void => {
            this.selectL1(index);
          })
        }
      }, (label: string): string => label)
    }
    .listDirection(Axis.Horizontal)
    .scrollBar(BarState.Off)
    .edgeEffect(EdgeEffect.None)
    .width('100%')
    .height(38)
    .alignListItem(ListItemAlign.Center)
    .fadingEdge(true)
    .padding({ left: 4, right: 4 })
  }

  /** 冒号兜底：左侧二级竖栏（样式对齐首页分类弹窗 GroupRail：选中主题色白字）。 */
  @Builder
  private GroupRail() {
    List() {
      ForEach(this.l2Values(), (label: string, index: number) => {
        ListItem() {
          Text(label)
            .fontSize(13)
            .fontWeight(this.l2Index === index ? 600 : 400)
            .fontColor(this.l2Index === index ? Color.White : $r('sys.color.font_primary'))
            .width('100%')
            .textAlign(TextAlign.Center)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
        .width('100%')
        .height(44)
        .borderRadius(10)
        .backgroundColor(this.l2Index === index ? appState.accentColor : Color.Transparent)
        .onClick((): void => {
          this.l2Index = index;
        })
      }, (label: string): string => label)
    }
    .width(FQ_EXPLORE_RAIL_WIDTH)
    .height('100%')
    .scrollBar(BarState.Off)
    .edgeEffect(EdgeEffect.None)
  }

  /** 冒号兜底：右侧词三列网格（点词即选并关弹窗）。 */
  @Builder
  private WordPane() {
    Grid() {
      ForEach(this.wordEntries(), (entry: WordEntry) => {
        GridItem() {
          this.WordChip(entry)
        }
      }, (entry: WordEntry): string => `${entry.kindIndex}`)
    }
    .columnsTemplate('1fr 1fr 1fr')
    .layoutWeight(1)
    .height('100%')
    .columnsGap(10)
    .rowsGap(10)
    .scrollBar(BarState.Off)
    .edgeEffect(EdgeEffect.Spring)
    .padding({ left: 4, right: 4, top: 4, bottom: 4 })
  }

  /** 词 chip（选中主题色白字，未选三级底；点选回调原始分类下标并关弹窗）。 */
  @Builder
  private WordChip(entry: WordEntry) {
    Text(entry.label)
      .fontSize(13)
      .fontWeight(DialogManager.exploreCategoryIndex === entry.kindIndex ? 600 : 400)
      .fontColor(DialogManager.exploreCategoryIndex === entry.kindIndex
        ? Color.White : $r('sys.color.font_primary'))
      .textAlign(TextAlign.Center)
      .maxLines(1)
      .width('100%')
      .constraintSize({ minHeight: 34 })
      .padding({ left: 4, right: 4, top: 8, bottom: 8 })
      .borderRadius(10)
      .backgroundColor(DialogManager.exploreCategoryIndex === entry.kindIndex
        ? appState.accentColor : $r('sys.color.comp_background_tertiary'))
      .onClick((): void => {
        DialogManager.PickExploreCategory(entry.kindIndex);
      })
  }

  /** 解析分组头结构：url 为空的 kind 开新组（同名合并），其后可点分类归组；
   *  头之前的散分类归隐式「分类」组；控件类跳过；无词空组剔除。 */
  private buildSections(kinds: FqLegadoExploreKind[]): void {
    this.sections = [];
    const byTitle: Map<string, KindSection> = new Map<string, KindSection>();
    let current: KindSection | null = null;
    for (let index: number = 0; index < kinds.length; index++) {
      const kind: FqLegadoExploreKind = kinds[index];
      if (kind.url.length === 0) {
        const title: string = kind.title.length > 0 ? kind.title : '分类';
        let section: KindSection | null = byTitle.get(title) ?? null;
        if (section === null) {
          section = new KindSection(title);
          byTitle.set(title, section);
          this.sections.push(section);
        }
        current = section;
        continue;
      }
      if (!isSelectableKind(kind)) {
        continue;
      }
      if (current === null) {
        let section: KindSection | null = byTitle.get('分类') ?? null;
        if (section === null) {
          section = new KindSection('分类');
          byTitle.set('分类', section);
          this.sections.push(section);
        }
        current = section;
      }
      const label: string = kind.title.length > 0 ? kind.title : '分类';
      current.words.push(new WordEntry(label, index));
    }
    const filled: KindSection[] = [];
    for (const section of this.sections) {
      if (section.words.length > 0) {
        filled.push(section);
      }
    }
    this.sections = filled;
  }

  /** 当前选中分类所在分组下标；不在任何分组返回 -1。 */
  private locateSection(kindIndex: number): number {
    for (let index: number = 0; index < this.sections.length; index++) {
      for (const word of this.sections[index].words) {
        if (word.kindIndex === kindIndex) {
          return index;
        }
      }
    }
    return -1;
  }

  /** 当前分组内词列表（越界回退空）。 */
  private currentSectionWords(): WordEntry[] {
    if (this.sectionIndex >= 0 && this.sectionIndex < this.sections.length) {
      return this.sections[this.sectionIndex].words;
    }
    return [];
  }

  /** 冒号兜底：一级值（首现顺序去重）。 */
  private l1Values(): string[] {
    const values: string[] = [];
    for (const node of this.nodes) {
      const value: string = node.segs[0];
      if (!values.includes(value)) {
        values.push(value);
      }
    }
    return values;
  }

  /** 冒号兜底：当前一级值（越界回退首项）。 */
  private currentL1(): string {
    const values: string[] = this.l1Values();
    if (this.l1Index >= 0 && this.l1Index < values.length) {
      return values[this.l1Index];
    }
    return values.length > 0 ? values[0] : '';
  }

  /** 冒号兜底：当前一级下的最大层级深度。 */
  private maxDepthUnderL1(): number {
    const l1: string = this.currentL1();
    let max: number = 0;
    for (const node of this.nodes) {
      if (node.segs[0] === l1 && node.segs.length > max) {
        max = node.segs.length;
      }
    }
    return max;
  }

  /** 冒号兜底：二级值（当前一级下，首现顺序去重）。 */
  private l2Values(): string[] {
    const l1: string = this.currentL1();
    const values: string[] = [];
    for (const node of this.nodes) {
      if (node.segs[0] !== l1 || node.segs.length < 2) {
        continue;
      }
      const value: string = node.segs[1];
      if (!values.includes(value)) {
        values.push(value);
      }
    }
    return values;
  }

  /** 冒号兜底：当前二级值（越界回退首项）。 */
  private currentL2(): string {
    const values: string[] = this.l2Values();
    if (this.l2Index >= 0 && this.l2Index < values.length) {
      return values[this.l2Index];
    }
    return values.length > 0 ? values[0] : '';
  }

  /** 冒号兜底：二级栏是否显示（当前一级下存在三级及以上层级）。 */
  private railVisible(): boolean {
    return this.maxDepthUnderL1() >= 3 && this.l2Values().length > 0;
  }

  /** 冒号兜底：一级 tab 切换：二级回首项。 */
  private selectL1(index: number): void {
    if (this.l1Index === index) {
      return;
    }
    this.l1Index = index;
    this.l2Index = 0;
  }

  /** 冒号兜底：当前视图词条目：
   *  深层（≥3 级）→ 当前二级下词（剩余层级以「:」拼接；二级本身分类显示「全部」；
   *   罕见混深的一级直挂分类也归入词网格，保证可达）；
   *  浅层 → 直接展示二级词（无二级的分类原样展示）。 */
  private wordEntries(): WordEntry[] {
    const l1: string = this.currentL1();
    const entries: WordEntry[] = [];
    if (this.railVisible()) {
      const l2: string = this.currentL2();
      for (const node of this.nodes) {
        if (node.segs[0] !== l1) {
          continue;
        }
        if (node.segs.length === 1) {
          entries.push(new WordEntry(node.segs[0], node.kindIndex));
          continue;
        }
        if (node.segs[1] !== l2) {
          continue;
        }
        if (node.segs.length === 2) {
          entries.push(new WordEntry('全部', node.kindIndex));
        } else {
          entries.push(new WordEntry(node.segs.slice(2).join(':'), node.kindIndex));
        }
      }
      return entries;
    }
    for (const node of this.nodes) {
      if (node.segs[0] !== l1) {
        continue;
      }
      entries.push(new WordEntry(node.segs.length >= 2 ? node.segs[1] : node.segs[0], node.kindIndex));
    }
    return entries;
  }
}
