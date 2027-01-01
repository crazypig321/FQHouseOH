/**
 * 「选择书源」弹窗内容（发现页筛选行「书源」入口 → DialogManager.ShowExploreSourcePicker
 * 打开，由宿主页 Index 的 CustomContentDialog 装配）。
 * 结构：顶部搜索行（CommonSearch，按名称/分组/地址过滤）+ 一级书源分组横向 tab +
 * 二级组内书源列表（右侧 AlphabetIndexer 首字索引条快速定位，同书源管理页样式）。
 * 搜索命中时退化为跨分组扁平列表（无索引条）；点书源行即选并关弹窗。
 */

import { DialogManager, FQ_EXPLORE_AGGREGATE_SOURCE } from '../../utils/DialogUtils';
import { appState } from '../../entryability/AppState';
import { CommonSearch } from '../CommonCom';
import { FqMenu, FqMenuItem } from '../CommonMenu';
import { FqColorUtils } from '../../utils/FqColorUtils';
import { FqLegadoSourceEntry } from '../../core/FqLegadoSources';

/** 分组条右侧固定「书源分组」菜单锚点 id。 */
const FQ_PICKER_GROUP_MENU_ANCHOR: string = 'legado_picker_group_menu_anchor';

/** 组内列表/索引条区固定高度。 */
const FQ_PICKER_PANE_HEIGHT: number = 380;
/** 首字索引条显示门槛（显示条目不足不显示）。 */
const FQ_PICKER_INDEXER_MIN_ROWS: number = 20;
/** 首字索引条块数上限（itemSize 18，18 块 324vp，pane 380 内放得下）。 */
const FQ_PICKER_INDEXER_MAX_BLOCKS: number = 18;

/** 书源行排序键：名称（空回退地址）小写归一，保证同首字相邻。 */
function fqPickerSortKey(entry: FqLegadoSourceEntry): string {
  const base: string = entry.name.trim();
  const key: string = base.length > 0 ? base : entry.sourceUrl;
  return key.toLowerCase();
}

/** 书源行索引首字：名称首字符小写归一（空回退「书」）。 */
function fqPickerFirstChar(entry: FqLegadoSourceEntry): string {
  const base: string = entry.name.trim();
  const key: string = base.length > 0 ? base : entry.sourceUrl;
  if (key.length === 0) {
    return '书';
  }
  return key.substring(0, 1).toLowerCase();
}

/** 书源分组：标题 + 组内书源（按名称排序）。 */
class PickerGroup {
  title: string;
  entries: FqLegadoSourceEntry[] = [];

  constructor(title: string) {
    this.title = title;
  }
}

/** 弹窗书源列表懒加载数据源（LazyForEach 用，仿 LegadoSourcesPage 的 FqLegadoSourceListSource）。 */
class PickerListSource implements IDataSource {
  private items: FqLegadoSourceEntry[] = [];
  private listeners: DataChangeListener[] = [];

  setItems(items: FqLegadoSourceEntry[]): void {
    this.items = items;
    for (const listener of this.listeners) {
      listener.onDataReloaded();
    }
  }

  totalCount(): number {
    return this.items.length;
  }

  getData(index: number): Object {
    return this.items[index];
  }

  registerDataChangeListener(listener: DataChangeListener): void {
    if (this.listeners.indexOf(listener) < 0) {
      this.listeners.push(listener);
    }
  }

  unregisterDataChangeListener(listener: DataChangeListener): void {
    const pos: number = this.listeners.indexOf(listener);
    if (pos >= 0) {
      this.listeners.splice(pos, 1);
    }
  }
}

@ComponentV2
export struct LegadoExploreSourceContent {
  /** 分组列表（首现顺序，空分组名归「未分组」）。 */
  private groups: PickerGroup[] = [];
  /** 全部书源（跨组合并、按名称排序；「全部书源」分组展示用）。 */
  private allEntries: FqLegadoSourceEntry[] = [];
  /** 当前分组下标：-2 = 聚合搜索；-1 = 全部书源；>=0 = groups 下标。 */
  @Local groupIndex: number = -1;
  /** 分组条横向滚动器（菜单选中后滚到对应 chip）。 */
  private chipScroller: Scroller = new Scroller();
  /** 搜索关键字（非空时跨分组扁平过滤）。 */
  @Local keyword: string = '';
  /** 搜索命中的扁平书源列表。 */
  private filtered: FqLegadoSourceEntry[] = [];
  /** 首字索引条标签（空数组隐藏索引条）。 */
  @Local indexerLabels: string[] = [];
  /** 索引条当前选中块。 */
  @Local indexerSelected: number = 0;
  /** 索引块起点位置（与 indexerLabels 同长）。 */
  private indexerPositions: number[] = [];
  private listSource: PickerListSource = new PickerListSource();
  private scroller: Scroller = new Scroller();

  aboutToAppear(): void {
    this.buildGroups();
    // 定位当前状态所在分组（聚合搜索 / 当前书源所在分组；找不到默认「全部书源」）
    const currentUrl: string = DialogManager.exploreSourceCurrentUrl;
    if (currentUrl === FQ_EXPLORE_AGGREGATE_SOURCE) {
      this.groupIndex = -2;
    } else {
      this.groupIndex = -1;
      for (let index: number = 0; index < this.groups.length; index++) {
        for (const entry of this.groups[index].entries) {
          if (entry.sourceUrl === currentUrl) {
            this.groupIndex = index;
            break;
          }
        }
        if (this.groupIndex >= 0) {
          break;
        }
      }
    }
    this.refreshList();
  }

  /** 当前选中项对应的芯片下标（0 = 聚合搜索；1 = 全部书源；>=2 = groups[chip-2]）。 */
  private selectedChipIndex(): number {
    if (this.groupIndex === -2) {
      return 0;
    }
    if (this.groupIndex === -1) {
      return 1;
    }
    return this.groupIndex + 2;
  }

  build() {
    Column() {
      this.SearchRow()
      if (this.isSearching()) {
        this.SourceList()
      } else {
        if (this.groups.length > 0) {
          this.GroupTabs()
          Divider()
            .strokeWidth(0.5)
            .color($r('sys.color.comp_divider'))
            .margin({ top: 8, bottom: 10 })
        }
        Row({ space: 4 }) {
          this.SourceList()
          if (this.indexerLabels.length > 0) {
            AlphabetIndexer({ arrayValue: this.indexerLabels, selected: this.indexerSelected })
              .usingPopup(true)
              .selectedColor(appState.accentColor)
              .popupColor(appState.accentColor)
              .itemSize(18)
              .font({ size: 9 })
              .selectedFont({ size: 9, weight: FontWeight.Medium })
              .onSelect((block: number): void => {
                this.indexerSelect(block);
              })
          }
        }
        .width('100%')
        .height(FQ_PICKER_PANE_HEIGHT)
        .alignItems(VerticalAlign.Center)
      }
    }
    .width('100%')
  }

  /** 顶部搜索行（按名称/分组/地址过滤；不自动聚焦，防键盘弹盖弹窗）。 */
  @Builder
  private SearchRow() {
    CommonSearch({
      searchValue: this.keyword,
      placeholderValue: '搜索书源 / 分组 / 地址',
      focusId: 'legado_explore_source_picker_search',
      isDefaultFocus: false,
      submit: (_searchContent: string, _event: SubmitEvent): void => {
      },
      change: (value: string): void => {
        this.keyword = value;
        this.refreshList();
      },
      didDelete: (): void => {
        this.keyword = '';
        this.refreshList();
      },
      click: (): void => {
      },
      bgColor: $r('sys.color.comp_background_tertiary')
    })
      .width('100%')
  }

  /** 书源分组条（对齐书源管理页横向分组芯片）：
   *  左侧可横滑芯片（最前固定「全部书源」），右侧固定「书源分组」菜单入口。 */
  @Builder
  private GroupTabs() {
    Row({ space: 8 }) {
      List({ space: 22, scroller: this.chipScroller }) {
        ListItem() {
          this.GroupChip('聚合搜索', 0)
        }
        ListItem() {
          this.GroupChip('全部书源', 1)
        }
        ForEach(this.groups, (group: PickerGroup, index: number) => {
          ListItem() {
            this.GroupChip(group.title, index + 2)
          }
        }, (group: PickerGroup, index: number): string => `picker_group_${index}_${group.title}`)
      }
      .layoutWeight(1)
      .height(38)
      .listDirection(Axis.Horizontal)
      .scrollBar(BarState.Off)
      .edgeEffect(EdgeEffect.None)
      .alignListItem(ListItemAlign.Center)
      .fadingEdge(true)
      .padding({ left: 4, right: 4 })
      .onAppear((): void => {
        // 打开弹窗时把横向分组条滚到当前选中项（聚合搜索/全部书源/所选分组）
        const chip: number = this.selectedChipIndex();
        this.chipScroller.scrollToIndex(chip, false);
        setTimeout((): void => {
          this.chipScroller.scrollToIndex(chip, false);
        }, 60);
      })

      // 右侧固定「书源分组」：分组过多横滑屏外时从这里直接选组
      Row({ space: 2 }) {
        Text('书源分组')
          .fontSize(12.5)
          .fontColor($r('sys.color.font_secondary'))
        SymbolGlyph($r('sys.symbol.chevron_down'))
          .fontSize(12)
          .fontColor([$r('sys.color.icon_tertiary')])
      }
      .id(FQ_PICKER_GROUP_MENU_ANCHOR)
      .padding({ left: 10, right: 10, top: 6, bottom: 6 })
      .borderRadius(14)
      .backgroundColor($r('sys.color.comp_background_tertiary'))
      .onClick((): void => {
        this.openGroupMenu();
      })
    }
    .width('100%')
    .height(38)
    .alignItems(VerticalAlign.Center)
  }

  /** 分组标签（参考首页分类一级 tab：选中加粗+主题色下划横线，无胶囊底色）。 */
  @Builder
  private GroupChip(label: string, chipIndex: number) {
    Column({ space: 4 }) {
      Text(label)
        .fontSize(15)
        .fontWeight(this.chipSelected(chipIndex) ? 700 : 400)
        .fontColor(this.chipSelected(chipIndex)
          ? $r('sys.color.font_primary') : $r('sys.color.font_tertiary'))
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .constraintSize({ maxWidth: 120 })
      Column()
        .width(16)
        .height(3)
        .borderRadius(2)
        .backgroundColor(this.chipSelected(chipIndex) ? appState.accentColor : Color.Transparent)
    }
    .alignItems(HorizontalAlign.Center)
    .padding({ left: 2, right: 2 })
    .onClick((): void => {
      if (chipIndex === 0) {
        // 固定「聚合搜索」：选中即切聚合搜索模式并关闭弹窗
        DialogManager.PickExploreSource(FQ_EXPLORE_AGGREGATE_SOURCE);
        return;
      }
      this.selectChip(chipIndex);
    })
  }

  /** 打开「书源分组」菜单（聚合搜索 + 全部书源 + 各分组，当前项打勾）。 */
  private openGroupMenu(): void {
    const items: FqMenuItem[] = [];
    const aggregate: FqMenuItem = new FqMenuItem();
    aggregate.label = '聚合搜索';
    aggregate.endIcon = this.groupIndex === -2 ? $r('sys.symbol.checkmark') : '';
    aggregate.onAction = (): void => {
      DialogManager.PickExploreSource(FQ_EXPLORE_AGGREGATE_SOURCE);
    };
    items.push(aggregate);
    const all: FqMenuItem = new FqMenuItem();
    all.label = '全部书源';
    all.endIcon = this.groupIndex === -1 ? $r('sys.symbol.checkmark') : '';
    all.onAction = (): void => {
      this.selectChip(1);
    };
    items.push(all);
    for (let index: number = 0; index < this.groups.length; index++) {
      const item: FqMenuItem = new FqMenuItem();
      item.label = this.groups[index].title;
      item.endIcon = this.groupIndex === index ? $r('sys.symbol.checkmark') : '';
      const picked: number = index + 2;
      item.onAction = (): void => {
        this.selectChip(picked);
      };
      items.push(item);
    }
    FqMenu.open(this.getUIContext(), FQ_PICKER_GROUP_MENU_ANCHOR, items);
  }

  /** 书源列表（搜索态跨分组扁平；常态当前分组；右侧索引条由外层装配）。 */
  @Builder
  private SourceList() {
    List({ space: 4, scroller: this.scroller }) {
      LazyForEach(this.listSource, (entry: FqLegadoSourceEntry) => {
        ListItem() {
          this.SourceRow(entry)
        }
      }, (entry: FqLegadoSourceEntry): string => `picker_src_${entry.sourceUrl}`, { memoryOptimizationStrategy: LazyForEachMemOptStrategy.ENABLE_AUTO_CACHE_OPTIMIZATION })
      if (this.displayedCount() === 0) {
        ListItem() {
          Column() {
            Text('没有匹配的书源')
              .fontSize(13)
              .fontColor($r('sys.color.font_tertiary'))
          }
          .width('100%')
          .padding({ top: 32, bottom: 32 })
          .justifyContent(FlexAlign.Center)
        }
      }
    }
    .layoutWeight(1)
    .height('100%')
    .cachedCount(8)
    .scrollBar(BarState.Off)
    .edgeEffect(EdgeEffect.Spring)
    .onScrollIndex((topIndex: number, _endIndex: number): void => {
      // 滚动反向同步索引条选中块
      if (this.isSearching()) {
        return;
      }
      const block: number = this.indexerBlockAt(topIndex);
      if (block !== this.indexerSelected) {
        this.indexerSelected = block;
      }
    })
  }

  /** 单个书源行：头像 + 名称/副行 + 选中勾（选中行主题色淡底）。 */
  @Builder
  private SourceRow(entry: FqLegadoSourceEntry) {
    Row({ space: 10 }) {
      Text(entry.name.trim().length > 0 ? entry.name.trim().substring(0, 1) : '书')
        .fontSize(14)
        .fontWeight(FontWeight.Bold)
        .fontColor(appState.accentColor)
        .width(28)
        .height(28)
        .borderRadius(14)
        .textAlign(TextAlign.Center)
        .backgroundColor(FqColorUtils.withOpacity(appState.accentColor, 0.12))

      Column({ space: 2 }) {
        Text(entry.name)
          .fontSize(14)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.isSelected(entry)
            ? appState.accentColor : $r('sys.color.font_primary'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Text(this.rowSubtitle(entry))
          .fontSize(10.5)
          .fontColor($r('sys.color.font_secondary'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)

      if (this.isSelected(entry)) {
        SymbolGlyph($r('sys.symbol.checkmark'))
          .fontSize(15)
          .fontColor([appState.accentColor])
      }
    }
    .width('100%')
    .padding({ left: 10, right: 10, top: 8, bottom: 8 })
    .alignItems(VerticalAlign.Center)
    .borderRadius(12)
    .backgroundColor(this.isSelected(entry)
      ? FqColorUtils.withOpacity(appState.accentColor, 0.08) : Color.Transparent)
    .onClick((): void => {
      DialogManager.PickExploreSource(entry.sourceUrl);
    })
  }

  /** 解析分组：空分组名归「未分组」，组内按名称小写归一排序。 */
  private buildGroups(): void {
    this.groups = [];
    const byTitle: Map<string, PickerGroup> = new Map<string, PickerGroup>();
    for (const entry of DialogManager.exploreSourceEntries) {
      const title: string = entry.group.trim().length > 0 ? entry.group.trim() : '未分组';
      let group: PickerGroup | null = byTitle.get(title) ?? null;
      if (group === null) {
        group = new PickerGroup(title);
        byTitle.set(title, group);
        this.groups.push(group);
      }
      group.entries.push(entry);
    }
    for (const group of this.groups) {
      group.entries.sort((a: FqLegadoSourceEntry, b: FqLegadoSourceEntry): number => {
        const ka: string = fqPickerSortKey(a);
        const kb: string = fqPickerSortKey(b);
        if (ka === kb) {
          return 0;
        }
        return ka < kb ? -1 : 1;
      });
    }
    // 全部书源：跨组合并、按名称排序（「全部书源」芯片展示用）
    this.allEntries = [];
    for (const group of this.groups) {
      for (const entry of group.entries) {
        this.allEntries.push(entry);
      }
    }
  }

  /** 是否搜索态（关键字非空，跨分组扁平过滤）。 */
  private isSearching(): boolean {
    return this.keyword.trim().length > 0;
  }

  /** 当前展示条数（空态判断）。 */
  private displayedCount(): number {
    return this.isSearching() ? this.filtered.length : this.displayedEntries().length;
  }

  /** 当前展示书源：搜索态命中列表；「聚合搜索/全部书源」合并列表；其余当前分组。 */
  private displayedEntries(): FqLegadoSourceEntry[] {
    if (this.isSearching()) {
      return this.filtered;
    }
    if (this.groupIndex <= -1) {
      return this.allEntries;
    }
    if (this.groupIndex < this.groups.length) {
      return this.groups[this.groupIndex].entries;
    }
    return [];
  }

  /** 芯片选中态（chipIndex：0 = 聚合搜索；1 = 全部书源；>=2 = groups[chipIndex-2]）。 */
  private chipSelected(chipIndex: number): boolean {
    if (chipIndex === 0) {
      return this.groupIndex === -2;
    }
    if (chipIndex === 1) {
      return this.groupIndex === -1;
    }
    return this.groupIndex === chipIndex - 2;
  }

  /** 选分组芯片 / 菜单项：更新分组、重建列表并滚到对应芯片。 */
  private selectChip(chipIndex: number): void {
    const next: number = chipIndex === 0 ? -2 : (chipIndex === 1 ? -1 : chipIndex - 2);
    if (next === this.groupIndex) {
      return;
    }
    this.groupIndex = next;
    this.refreshList();
    this.chipScroller.scrollToIndex(chipIndex, true);
  }

  /** 刷新列表：搜索态重建扁平命中列表；否则当前分组；同步索引条并回滚顶部。 */
  private refreshList(): void {
    if (this.isSearching()) {
      const search: string = this.keyword.trim().toLowerCase();
      const hits: FqLegadoSourceEntry[] = [];
      for (const group of this.groups) {
        for (const entry of group.entries) {
          if (entry.name.toLowerCase().includes(search)
            || entry.group.toLowerCase().includes(search)
            || entry.sourceUrl.toLowerCase().includes(search)) {
            hits.push(entry);
          }
        }
      }
      this.filtered = hits;
      this.listSource.setItems(hits);
    } else {
      this.filtered = [];
      this.listSource.setItems(this.displayedEntries());
    }
    this.refreshIndexer();
    this.scroller.scrollToIndex(0, false);
  }

  /** 重建首字索引条：显示条目 ≥20 时按首字分组（同首字相邻）；
   *  首字分组数超上限退化为等距块（块数 ≤18，标签取块起点首字）；搜索态不显示。 */
  private refreshIndexer(): void {
    this.indexerLabels = [];
    this.indexerPositions = [];
    this.indexerSelected = 0;
    if (this.isSearching()) {
      return;
    }
    const displayed: FqLegadoSourceEntry[] = this.displayedEntries();
    const total: number = displayed.length;
    if (total < FQ_PICKER_INDEXER_MIN_ROWS) {
      return;
    }
    const groupLabels: string[] = [];
    const groupPositions: number[] = [];
    let lastChar: string = '';
    for (let i: number = 0; i < total; i++) {
      const ch: string = fqPickerFirstChar(displayed[i]);
      if (ch !== lastChar) {
        groupLabels.push(ch);
        groupPositions.push(i);
        lastChar = ch;
      }
    }
    if (groupLabels.length <= FQ_PICKER_INDEXER_MAX_BLOCKS) {
      this.indexerLabels = groupLabels;
      this.indexerPositions = groupPositions;
      return;
    }
    const labels: string[] = [];
    const positions: number[] = [];
    const step: number = Math.ceil(total / FQ_PICKER_INDEXER_MAX_BLOCKS);
    for (let pos: number = 0; pos < total; pos += step) {
      positions.push(pos);
      labels.push(fqPickerFirstChar(displayed[pos]));
    }
    this.indexerLabels = labels;
    this.indexerPositions = positions;
  }

  /** 显示行位置 → 索引块下标（取起点不超前的最近块；无索引返回 0）。 */
  private indexerBlockAt(pos: number): number {
    let block: number = 0;
    for (let i: number = 0; i < this.indexerPositions.length; i++) {
      if (this.indexerPositions[i] <= pos) {
        block = i;
      } else {
        break;
      }
    }
    return block;
  }

  /** 索引条选块：滚动到块起点书源（首字快速定位）。 */
  private indexerSelect(block: number): void {
    if (block < 0 || block >= this.indexerPositions.length) {
      return;
    }
    this.indexerSelected = block;
    this.scroller.scrollToIndex(this.indexerPositions[block], false);
  }

  /** 切换分组 tab：重建列表与索引条。 */
  /** 行是否为当前选中书源。 */
  private isSelected(entry: FqLegadoSourceEntry): boolean {
    return entry.sourceUrl === DialogManager.exploreSourceCurrentUrl;
  }

  /** 行副标题：分组 · 地址（无分组只显地址）。 */
  private rowSubtitle(entry: FqLegadoSourceEntry): string {
    return entry.group.trim().length > 0
      ? `${entry.group.trim()} · ${entry.sourceUrl}` : entry.sourceUrl;
  }
}
