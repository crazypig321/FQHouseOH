/**
 * Legado 书源管理页（设置-服务-Legado 书源）：
 * - 书源列表：Legado（开源阅读）书源 JSON 导入（粘贴/本地文件/网络订阅），
 *   长按弹菜单启停/查看 JSON/删除；大列表 LazyForEach 懒加载，
 *   显示条目 ≥30 时右缘出 AlphabetIndexer 首字索引条（选块滚动到块起点，
 *   列表滚动反向同步选中块；首字分组超上限退化为等距块，标签取块起点首字）；
 * - 搜索：标题栏下方常驻搜索行，按名称/分组/地址过滤书源；
 * - 标题副标题实时显示书源总数；
 * - 分组条：搜索行下方常驻分组横向条（全部 + 各分组，可横滑；⋯ 入口常驻条尾
 *   开分组弹窗筛选），无分组书源时隐藏；
 * - 导入：右上角 + 按钮打开菜单——粘贴/手动输入、导入本地 JSON 文件、
 *   网络导入（输入书源订阅网址自动下载）；
 * - 批量管理：右上角批量按钮进入批量模式（标题显已选数），行点选勾选，
 *   底部操作栏全选/转移分组（分组弹窗）/导出/启用/停用/删除；
 * - 点击书源行：「书源发现页签」开启时预选该书源并切换到「发现」页签，
 *   未开启时路由直达发现页（ROUTE_LEGADO_EXPLORE）；
 * - 首次进入弹「书源使用说明」弹窗（legadoSourcesIntroShown 首启簿记，之后不再弹）。
 */

import http from '@ohos.net.http';
import { BusinessError, pasteboard } from '@kit.BasicServicesKit';
import { picker, fileIo } from '@kit.CoreFileKit';
import { util } from '@kit.ArkTS';
import { CommonNav } from '../../view/CommonNav';
import { FqLegadoSourceEntry, fqLegadoSources } from '../../core/FqLegadoSources';
import { FqTitleBarTwoMenusOptions, LegadoExploreTabParams, ROUTE_LEGADO_EXPLORE } from '../../model/FqNavModels';
import { EXPLORE_TAB_INDEX } from '../../model/FqTabsModels';
import { NavPathUtils } from '../../utils/NavPathUtils';
import { fqStoreBus, FqStoreBus } from '../../core/FqStoreBus';
import { DialogManager } from '../../utils/DialogUtils';
import { FqMenu, FqMenuItem } from '../../view/CommonMenu';
import { FqCacheEmptyView } from '../../view/FqCacheCommon';
import { CommonBlur, CommonSearch } from '../../view/CommonCom';
import { fqExportTextFile } from '../../core/FqCacheExport';
import { FqAppSettingsStore } from '../../core/FqAppSettingsStore';
import { CommonSheet, FqSheetOptions } from '../../view/sheet/CommonSheet';
import { appState } from '../../entryability/AppState';
import { FqColorUtils } from '../../utils/FqColorUtils';

/** 标题栏下方内容起始偏移。 */
const FQ_LEGADO_TOP_INSET: number = 56;
/** 标题栏搜索行高：CommonSearch 36 + 底部留白 10（与插槽声明高一致）。 */
const FQ_LEGADO_SEARCH_ROW_HEIGHT: number = 58;
/** 标题栏分组横向条高（有分组书源时常驻搜索行下方）。 */
const FQ_LEGADO_GROUP_ROW_HEIGHT: number = 44;
/** 导入菜单锚点（标题栏右上角 + 按钮，菜单位置跟随按钮）。 */
const LEGADO_IMPORT_TITLE_ANCHOR_ID: string = 'legado_import_title_anchor';
/** 粘贴导入文本域长度上限（大书源包走文件/网络导入）。 */
const FQ_LEGADO_PASTE_MAX_CHARS: number = 200000;
/** 首字索引条显示门槛（显示条目不足不显示）。 */
const FQ_LEGADO_INDEXER_MIN_ROWS: number = 30;
/** 首字索引条块数上限（itemSize 24，18 块 432vp，常规屏高放得下）。 */
const FQ_LEGADO_INDEXER_MAX_BLOCKS: number = 18;
/** 批量模式底部操作栏高度（contentEndOffset 避让增量）。 */
const FQ_LEGADO_BATCH_BAR_HEIGHT: number = 130;

/** 书源行排序键：名称（空回退地址）小写归一，保证同首字相邻。 */
function fqLegadoSortKey(entry: FqLegadoSourceEntry): string {
  const base: string = entry.name.trim();
  const key: string = base.length > 0 ? base : entry.sourceUrl;
  return key.toLowerCase();
}

/** 书源行排序比较（按排序键升序）。 */
function fqLegadoCompareEntry(a: FqLegadoSourceEntry, b: FqLegadoSourceEntry): number {
  const ka: string = fqLegadoSortKey(a);
  const kb: string = fqLegadoSortKey(b);
  if (ka === kb) {
    return 0;
  }
  return ka < kb ? -1 : 1;
}

/** 书源行索引首字：名称首字符小写归一（空回退「书」）。 */
function fqLegadoFirstChar(entry: FqLegadoSourceEntry): string {
  const base: string = entry.name.trim();
  const key: string = base.length > 0 ? base : entry.sourceUrl;
  if (key.length === 0) {
    return '书';
  }
  return key.substring(0, 1).toLowerCase();
}

/** 书源分组 token 拆分：按 , ， ; ； 拆分去空去重（Legado 一源可属多分组）。 */
function fqLegadoGroupTokens(group: string): string[] {
  const tokens: string[] = [];
  const parts: string[] = group.split(/[,，;；]/);
  for (const part of parts) {
    const token: string = part.trim();
    if (token.length > 0 && tokens.indexOf(token) < 0) {
      tokens.push(token);
    }
  }
  return tokens;
}

/** 书源列表懒加载数据源（LazyForEach 用，仿 FqCatalogNodeSource）。 */
class FqLegadoSourceListSource implements IDataSource {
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
    const index: number = this.listeners.indexOf(listener);
    if (index >= 0) {
      this.listeners.splice(index, 1);
    }
  }
}

@ComponentV2
export struct LegadoSourcesPage {
  private scroller: Scroller = new Scroller();
  /** store 版本总线（导入/启停/删除实时刷新）。 */
  @Local storeBus: FqStoreBus = fqStoreBus;
  /** 书源列表快照（store 版本变化时刷新）。 */
  @Local sources: FqLegadoSourceEntry[] = [];
  /** 显示中书源（分组 + 关键字过滤 + 按名称排序；索引条映射与定位用）。 */
  private displayed: FqLegadoSourceEntry[] = [];
  /** 懒加载列表数据源。 */
  private listSource: FqLegadoSourceListSource = new FqLegadoSourceListSource();
  /** 搜索关键字（按名称/分组/地址过滤，搜索行常驻标题栏）。 */
  @Local keyword: string = '';
  /** 分组筛选（空串 = 全部；分组条 chips + 分组弹窗共用）。 */
  @Local groupFilter: string = '';
  /** 全部分组 token（首现顺序去重；空数组隐藏分组条）。 */
  @Local allGroups: string[] = [];
  /** 批量模式（右上角批量按钮切换；标题显示已选数）。 */
  @Local batchMode: boolean = false;
  /** 批量模式已勾选书源地址。 */
  @Local selectedUrls: string[] = [];
  /** 网络导入进行中（防重复触发）。 */
  @Local netImporting: boolean = false;
  /** 「查看 JSON」半模态 sheet。 */
  @Local jsonSheetVisible: boolean = false;
  @Local jsonSheetTitle: string = '';
  @Local jsonSheetText: string = '';
  /** 首字索引条标签（空数组隐藏索引条）。 */
  @Local indexerLabels: string[] = [];
  /** 索引块起点在 displayed 中的位置（与 indexerLabels 同长）。 */
  private indexerPositions: number[] = [];
  /** 索引条当前选中块。 */
  @Local indexerSelected: number = 0;
  /** 分组条横向 List 滚动器（弹窗选中分组后滚到该 chip 可见）。 */
  private groupBarScroller: Scroller = new Scroller();

  aboutToAppear(): void {
    this.refresh();
    // 首次进入弹「书源使用说明」（首启簿记，之后不再弹）
    if (!FqAppSettingsStore.isLegadoSourcesIntroShown()) {
      FqAppSettingsStore.setLegadoSourcesIntroShown(true);
      setTimeout((): void => {
        DialogManager.OpenDialog('书源说明');
      }, 400);
    }
  }

  @Monitor('storeBus.legadoSourceVersion')
  onSourceStoreChange(): void {
    this.refresh();
  }

  build() {
    CommonNav({
      titleBarOp: FqTitleBarTwoMenusOptions(
        // 批量模式标题显示已选数（标题文本可实时刷新；菜单图标静态，规避 HDS 挂载期冻结）
        this.batchMode ? `已选 ${this.selectedUrls.length} 项` : 'Legado 书源',
        $r('sys.symbol.plus'), 'import', (): void => {
          this.openImportMenu(LEGADO_IMPORT_TITLE_ANCHOR_ID);
        },
        $r('sys.symbol.list_bullet'), 'batch', (): void => {
          this.toggleBatchMode();
        },
        // 副标题实时显示书源总数（标题文本可实时刷新）
        `共 ${this.sources.length} 个书源`, {
          builder: (): void => {
            this.TitleBottomArea();
          },
          height: this.titleBottomHeight(),
        }),
      scroller: this.scroller,
      doubleTapToTop: true,
      scrollToTopYOffset: - this.listTopInset(),
      // 搜索行 + 分组条常驻标题栏下方，不随滚动隐藏
      isSearchBarScroller: false,
      // 批量模式中返回先退出批量，再次返回才退出页面
      backPressed: (): boolean => {
        if (this.batchMode) {
          this.exitBatchMode();
          return true;
        }
        return false;
      },
    }) {
      Stack({ alignContent: Alignment.Top }) {
        // Row 布局：索引条与列表/滚动条互不重叠（间隔由 space 保证）
        Row({ space: 4 }) {
          List({ space: 10, scroller: this.scroller }) {
            LazyForEach(this.listSource, (entry: FqLegadoSourceEntry) => {
              ListItem() {
                this.SourceRow(entry)
              }
            }, (entry: FqLegadoSourceEntry): string =>
              `legado_src_${entry.sourceUrl}_${entry.enabled}`
              + `_${this.batchMode ? 1 : 0}_${this.isSourceChecked(entry.sourceUrl) ? 1 : 0}`)
            if (this.displayed.length === 0) {
              ListItem() {
                this.EmptyRow()
              }
            }
          }
          .layoutWeight(1)
          .height('100%')
          .padding({ left: 16, right: 16 })
          .cachedCount(12)
          .scrollBar(BarState.Auto)
          .edgeEffect(EdgeEffect.Spring)
          .contentStartOffset(this.listTopInset())
          // 底部避让统一走 contentEndOffset，沉浸模式底部无内容色块；批量模式避让底部操作栏
          .contentEndOffset(appState.bottomRect + 24
            + (this.batchMode ? FQ_LEGADO_BATCH_BAR_HEIGHT : 0))
          .onScrollIndex((topIndex: number, _endIndex: number): void => {
            // 滚动反向同步索引条选中块（起点块就近回退；列表无固定前导条目）
            const rowIndex: number = topIndex;
            if (rowIndex >= 0 && rowIndex < this.displayed.length) {
              const block: number = this.indexerBlockAt(rowIndex);
              if (block !== this.indexerSelected) {
                this.indexerSelected = block;
              }
            }
          })

          if (this.indexerLabels.length > 0) {
            AlphabetIndexer({ arrayValue: this.indexerLabels, selected: this.indexerSelected })
              .usingPopup(true)
              .selectedColor(appState.accentColor)
              .itemSize(24)
              .font({ size: 10 })
              .selectedFont({ size: 10, weight: FontWeight.Medium })
              .onSelect((block: number): void => {
                this.indexerSelect(block);
              })
              .margin({ right: 10, top: this.listTopInset() })
          }
        }
        .width('100%')
        .height('100%')
        .alignItems(VerticalAlign.Center)

        if (this.batchMode) {
          this.BatchBottomBar()
        }

        // 导入菜单锚点（对齐标题栏右上角 + 按钮：+ 在批量按钮左侧，右缘偏移一个菜单位 48 + 16）
        Row() {
          Column()
            .id(LEGADO_IMPORT_TITLE_ANCHOR_ID)
            .width(24)
            .height(24)
        }
        .width('100%')
        .justifyContent(FlexAlign.End)
        .padding({ right: 64 })
        .margin({ top: appState.topRect + 16 })
      }
      .bindSheet(this.jsonSheetVisible, this.JsonSheetBuilder(),
        FqSheetOptions((): void => {
          this.closeJsonSheet();
        }, 600))
    }
  }

  /** 刷新书源快照：重建分组表、清理失效勾选并重建显示列表。 */
  private refresh(): void {
    this.sources = fqLegadoSources().all().slice();
    this.rebuildGroups();
    if (this.selectedUrls.length > 0) {
      const alive: string[] = [];
      const urlSet: Set<string> = new Set<string>();
      for (const entry of this.sources) {
        urlSet.add(entry.sourceUrl);
      }
      for (const url of this.selectedUrls) {
        if (urlSet.has(url)) {
          alive.push(url);
        }
      }
      this.selectedUrls = alive;
    }
    this.refreshDisplayed();
  }

  /** 重建全部分组 token（首现顺序去重 + 排序）；筛选分组被删时回退「全部」。 */
  private rebuildGroups(): void {
    const groups: string[] = [];
    const seen: Set<string> = new Set<string>();
    for (const entry of this.sources) {
      for (const token of fqLegadoGroupTokens(entry.group)) {
        if (!seen.has(token)) {
          seen.add(token);
          groups.push(token);
        }
      }
    }
    groups.sort();
    this.allGroups = groups;
    if (this.groupFilter.length > 0 && !groups.includes(this.groupFilter)) {
      this.groupFilter = '';
    }
  }

  /** 重建显示列表：分组 + 关键字过滤（名称/分组/地址）+ 名称排序 + 索引条。 */
  private refreshDisplayed(): void {
    const search: string = this.keyword.trim().toLowerCase();
    const group: string = this.groupFilter;
    const filtered: FqLegadoSourceEntry[] = [];
    for (const entry of this.sources) {
      if (group.length > 0 && !fqLegadoGroupTokens(entry.group).includes(group)) {
        continue;
      }
      if (search.length === 0
        || entry.name.toLowerCase().includes(search)
        || entry.group.toLowerCase().includes(search)
        || entry.sourceUrl.toLowerCase().includes(search)) {
        filtered.push(entry);
      }
    }
    filtered.sort(fqLegadoCompareEntry);
    this.displayed = filtered;
    this.listSource.setItems(filtered);
    this.refreshIndexer();
  }

  /** 重建首字索引条：显示条目 ≥30 时按首字分组（同首字相邻）；
   *  首字分组数超上限退化为等距块（块数 ≤18，标签取块起点首字）。 */
  private refreshIndexer(): void {
    this.indexerLabels = [];
    this.indexerPositions = [];
    this.indexerSelected = 0;
    const total: number = this.displayed.length;
    if (total < FQ_LEGADO_INDEXER_MIN_ROWS) {
      return;
    }
    const groupLabels: string[] = [];
    const groupPositions: number[] = [];
    let lastChar: string = '';
    for (let i: number = 0; i < total; i++) {
      const ch: string = fqLegadoFirstChar(this.displayed[i]);
      if (ch !== lastChar) {
        groupLabels.push(ch);
        groupPositions.push(i);
        lastChar = ch;
      }
    }
    if (groupLabels.length <= FQ_LEGADO_INDEXER_MAX_BLOCKS) {
      this.indexerLabels = groupLabels;
      this.indexerPositions = groupPositions;
      return;
    }
    const labels: string[] = [];
    const positions: number[] = [];
    const step: number = Math.ceil(total / FQ_LEGADO_INDEXER_MAX_BLOCKS);
    for (let pos: number = 0; pos < total; pos += step) {
      positions.push(pos);
      labels.push(fqLegadoFirstChar(this.displayed[pos]));
    }
    this.indexerLabels = labels;
    this.indexerPositions = positions;
  }

  /** 标题栏底部插槽高度：搜索行 + 分组条（无分组书源时只有搜索行）。 */
  private titleBottomHeight(): number {
    return FQ_LEGADO_SEARCH_ROW_HEIGHT
      + (this.allGroups.length > 0 ? FQ_LEGADO_GROUP_ROW_HEIGHT : 0);
  }

  /** 列表顶部避让：状态栏 + 标题行 56 + 常驻搜索行/分组条（与插槽声明高同源）。 */
  private listTopInset(): number {
    return appState.topRect + FQ_LEGADO_TOP_INSET + this.titleBottomHeight();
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
    const pos: number = this.indexerPositions[block];
    this.scroller.scrollToIndex(pos, false);
  }

  /** 标题栏底部插槽：常驻搜索行 + 分组横向条（有分组书源时）。 */
  @Builder
  private TitleBottomArea() {
    Column() {
      this.SearchRow()
      if (this.allGroups.length > 0) {
        this.GroupBar()
      }
    }
    .width('100%')
  }

  /** 标题栏搜索过滤行（常驻，CommonSearch，按名称/分组/地址过滤书源）。 */
  @Builder
  private SearchRow() {
    CommonSearch({
      searchValue: this.keyword,
      isDefaultFocus: false,
      placeholderValue: '搜索书源名称、分组或地址',
      bgColor: $r('sys.color.comp_background_tertiary'),
      change: (value: string): void => {
        this.keyword = value;
        this.refreshDisplayed();
      },
      submit: (value: string, _event: SubmitEvent): void => {
        this.keyword = value;
        this.refreshDisplayed();
      },
      didDelete: (): void => {
        this.keyword = '';
        this.refreshDisplayed();
      },
      click: (): void => {
      },
    })
      .padding({ right: 16, left: 16 })
      .width('100%')
  }

  /** 分组横向条（常驻搜索行下方）：全部 + 各分组 chips 可横滑，
   *  「⋯」弹窗入口常驻条尾不随横滑（长分组列表里随时可达）。 */
  @Builder
  private GroupBar() {
    Row() {
      List({ space: 8, scroller: this.groupBarScroller }) {
        ListItem() {
          this.GroupChip('全部', '')
        }
        ForEach(this.allGroups, (group: string) => {
          ListItem() {
            this.GroupChip(group, group)
          }
        }, (group: string): string => `legado_grp_${group}`)
      }
      .listDirection(Axis.Horizontal)
      .scrollBar(BarState.Off)
      .edgeEffect(EdgeEffect.None)
      .layoutWeight(1)
      .height('100%')
      .alignListItem(ListItemAlign.Center)
      .fadingEdge(true)
      .padding({ left: 16, right: 8 })

      this.GroupChip('⋯', '__dialog__')
    }
    .width('100%')
    .height(FQ_LEGADO_GROUP_ROW_HEIGHT)
    .padding({ right: 16 })
  }

  /** 分组 chip：点选切换分组筛选（空串 = 全部）；value '__dialog__' 开分组弹窗。 */
  @Builder
  private GroupChip(label: string, value: string) {
    Text(label)
      .fontSize(12.5)
      .fontWeight(this.groupFilter === value && value !== '__dialog__'
        ? FontWeight.Medium : FontWeight.Normal)
      .fontColor(this.groupFilter === value && value !== '__dialog__'
        ? Color.White : $r('sys.color.font_primary'))
      .maxLines(1)
      .textOverflow({ overflow: TextOverflow.Ellipsis })
      .constraintSize({ maxWidth: 120 })
      .padding({ left: 12, right: 12, top: 6, bottom: 6 })
      .borderRadius(14)
      .backgroundColor(this.groupFilter === value && value !== '__dialog__'
        ? appState.accentColor : $r('sys.color.comp_background_tertiary'))
      .onClick((): void => {
        if (value === '__dialog__') {
          this.openGroupFilterDialog();
          return;
        }
        this.groupFilter = value;
        this.refreshDisplayed();
      })
  }

  /** 分组弹窗筛选（分组条 ⋯ 入口：全部 + 各分组词网格）。
   *  选中后横向条滚到该分组 chip 可见（弹窗选中的分组多在条尾屏外）。 */
  private openGroupFilterDialog(): void {
    DialogManager.ShowLegadoSourceGroups(this.allGroups, this.groupFilter, '全部',
      (group: string): void => {
        this.groupFilter = group;
        this.refreshDisplayed();
        this.scrollGroupBarTo(group);
      });
  }

  /** 分组条滚到选中分组 chip（空串 = 全部 chip；分组不在列表中不滚动）。 */
  private scrollGroupBarTo(group: string): void {
    let index: number = 0;
    if (group.length > 0) {
      const groupIndex: number = this.allGroups.indexOf(group);
      if (groupIndex < 0) {
        return;
      }
      index = groupIndex + 1;
    }
    this.groupBarScroller.scrollToIndex(index, true);
  }

  /** 列表空态：无书源引导导入 / 过滤无命中提示换词。 */
  @Builder
  private EmptyRow() {
    if (this.keyword.trim().length > 0 || this.groupFilter.length > 0) {
      FqCacheEmptyView({
        icon: $r('sys.symbol.magnifyingglass'),
        tint: '#FF3B82F6',
        title: '没有匹配的书源',
        subtitle: '换个关键字或分组试试',
      })
    } else {
      FqCacheEmptyView({
        icon: $r('sys.symbol.book'),
        tint: '#FF3B82F6',
        title: '暂无书源',
        subtitle: '点右上角 + 按钮导入 Legado（开源阅读）书源',
      })
    }
  }

  /** 单个书源行（独立卡片）：头像 + 名称/分组与地址 + 启用勾/批量勾选圈。 */
  @Builder
  private SourceRow(entry: FqLegadoSourceEntry) {
    Row({ space: 12 }) {
      Text(entry.name.length > 0 ? entry.name.substring(0, 1) : '书')
        .fontSize(16)
        .fontWeight(FontWeight.Bold)
        .fontColor(appState.accentColor)
        .width(34)
        .height(34)
        .borderRadius(17)
        .textAlign(TextAlign.Center)
        .backgroundColor(FqColorUtils.withOpacity(appState.accentColor, 0.12))

      Column({ space: 3 }) {
        Text(entry.name)
          .fontSize(14.5)
          .fontWeight(FontWeight.Medium)
          .fontColor(entry.enabled
            ? $r('sys.color.font_primary') : $r('sys.color.font_tertiary'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Text(this.sourceSubtitle(entry))
          .fontSize(11.5)
          .fontColor($r('sys.color.font_secondary'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)

      if (this.batchMode) {
        // 批量模式：勾选圈（分角色朗读页批量样式）；仅进出批量模式带缩放淡入淡出，勾选切换走行 key 重建
        Stack() {
          SymbolGlyph($r('sys.symbol.circle'))
            .fontSize(21)
            .fontColor([$r('sys.color.icon_tertiary')])
          if (this.isSourceChecked(entry.sourceUrl)) {
            SymbolGlyph($r('sys.symbol.checkmark_circle_fill'))
              .fontSize(21)
              .fontColor([appState.accentColor])
          }
        }
        .transition(TransitionEffect.OPACITY
          .combine(TransitionEffect.scale({ x: 0.6, y: 0.6 }))
          .animation({ duration: 180, curve: Curve.EaseOut }))
      } else {
        if (entry.enabled) {
          SymbolGlyph($r('sys.symbol.checkmark'))
            .fontSize(15)
            .fontColor([appState.accentColor])
        }
      }
    }
    .width('100%')
    .padding({ left: 14, right: 14, top: 11, bottom: 11 })
    .alignItems(VerticalAlign.Center)
    .borderRadius(16)
    .backgroundColor($r('sys.color.comp_background_list_card'))
    .border({
      width: 0.6,
      color: appState.isDark ? $r('sys.color.comp_divider') : Color.Transparent,
    })
    .id(`legado_row_${entry.sourceUrl}`)
    .onClick((): void => {
      if (this.batchMode) {
        this.toggleSourceChecked(entry.sourceUrl);
        return;
      }
      this.openSourcePage(entry);
    })
    .gesture(
      LongPressGesture({ repeat: false, duration: 400 })
        .onAction((): void => {
          if (!this.batchMode) {
            this.openSourceMenu(entry);
          }
        })
    )
  }

  /** 点击书源行：「发现页签」开启时预选该书源并切到发现页签（覆盖返回），
   *  未开启时路由直达发现页（停用书源提示先启用）。 */
  private openSourcePage(entry: FqLegadoSourceEntry): void {
    if (!entry.enabled) {
      this.getUIContext().getPromptAction().showToast({
        message: '书源已停用，长按行可启用',
        duration: 1500,
      });
      return;
    }
    LegadoExploreTabParams.pendingSourceUrl = entry.sourceUrl;
    if (appState.legadoExploreTabEnabled) {
      NavPathUtils.pop();
      const switchMainTab: ((index: number) => void) | null = appState.switchMainTab;
      if (switchMainTab !== null) {
        switchMainTab(EXPLORE_TAB_INDEX);
      }
      return;
    }
    NavPathUtils.push(ROUTE_LEGADO_EXPLORE);
  }

  /** 批量模式底部操作栏（分角色朗读页批量底栏样式）：已选数/取消 + 六操作。 */
  @Builder
  private BatchBottomBar() {
    Stack() {
      CommonBlur()

      Column({ space: 10 }) {
        Row() {
          Text(`已选 ${this.selectedUrls.length} 项`)
            .fontSize(13)
            .fontColor($r('sys.color.font_secondary'))
          Blank()
          Text('取消')
            .fontSize(16)
            .fontColor($r('sys.color.font_secondary'))
            .onClick((): void => {
              this.exitBatchMode();
            })
        }
        .width('100%')

        Row({ space: 8 }) {
          Button(this.allSourcesSelected() ? '取消全选' : '全选')
            .layoutWeight(1)
            .height(36)
            .fontSize(13)
            .padding({ left: 4, right: 4 })
            .fontWeight(FontWeight.Medium)
            .borderRadius(10)
            .backgroundColor($r('sys.color.comp_background_tertiary'))
            .fontColor($r('sys.color.font_primary'))
            .onClick((): void => {
              this.toggleSelectAllSources();
            })
          Button('分组')
            .layoutWeight(1)
            .height(36)
            .fontSize(13)
            .padding({ left: 4, right: 4 })
            .fontWeight(FontWeight.Medium)
            .borderRadius(10)
            .backgroundColor($r('sys.color.comp_background_tertiary'))
            .fontColor($r('sys.color.font_primary'))
            .onClick((): void => {
              this.batchMoveGroup();
            })
          Button('导出')
            .layoutWeight(1)
            .height(36)
            .fontSize(13)
            .padding({ left: 4, right: 4 })
            .fontWeight(FontWeight.Medium)
            .borderRadius(10)
            .backgroundColor($r('sys.color.comp_background_tertiary'))
            .fontColor($r('sys.color.font_primary'))
            .onClick((): void => {
              this.batchExportSelected();
            })
          Button('启用')
            .layoutWeight(1)
            .height(36)
            .fontSize(13)
            .padding({ left: 4, right: 4 })
            .fontWeight(FontWeight.Medium)
            .borderRadius(10)
            .backgroundColor($r('sys.color.comp_background_tertiary'))
            .fontColor($r('sys.color.font_primary'))
            .onClick((): void => {
              this.batchSetEnabled(true);
            })
          Button('停用')
            .layoutWeight(1)
            .height(36)
            .fontSize(13)
            .padding({ left: 4, right: 4 })
            .fontWeight(FontWeight.Medium)
            .borderRadius(10)
            .backgroundColor($r('sys.color.comp_background_tertiary'))
            .fontColor($r('sys.color.font_primary'))
            .onClick((): void => {
              this.batchSetEnabled(false);
            })
          Button('删除')
            .layoutWeight(1)
            .height(36)
            .fontSize(13)
            .padding({ left: 4, right: 4 })
            .fontWeight(FontWeight.Medium)
            .borderRadius(10)
            .backgroundColor($r('sys.color.comp_background_tertiary'))
            .fontColor($r('sys.color.font_primary'))
            .onClick((): void => {
              this.batchDeleteSelected();
            })
        }
        .width('100%')
      }
      .width('100%')
      .position({ bottom: 0 })
      .padding({
        top: 14,
        left: 16,
        right: 16,
        bottom: appState.bottomRect,
      })
      .transition(TransitionEffect.OPACITY)
    }
    .width('100%')
    .layoutGravity(LocalizedAlignment.BOTTOM_END)
    .transition(TransitionEffect.move(TransitionEdge.BOTTOM)
      .animation({ duration: 300, curve: Curve.EaseOut }))
  }

  /** 进入/退出批量模式（右上角按钮切换，进入清空勾选并重建行）。 */
  private toggleBatchMode(): void {
    if (this.batchMode) {
      this.exitBatchMode();
      return;
    }
    this.batchMode = true;
    this.selectedUrls = [];
    if (this.jsonSheetVisible) {
      this.closeJsonSheet();
    }
    this.listSource.setItems(this.displayed);
  }

  /** 退出批量模式并清空勾选。 */
  private exitBatchMode(): void {
    this.batchMode = false;
    this.selectedUrls = [];
    this.listSource.setItems(this.displayed);
  }

  /** 书源是否已勾选（批量模式）。 */
  private isSourceChecked(sourceUrl: string): boolean {
    return this.selectedUrls.indexOf(sourceUrl) >= 0;
  }

  /** 勾选/取消勾选书源（批量模式；行 key 含勾选态触发重建）。 */
  private toggleSourceChecked(sourceUrl: string): void {
    const index: number = this.selectedUrls.indexOf(sourceUrl);
    if (index >= 0) {
      this.selectedUrls.splice(index, 1);
    } else {
      this.selectedUrls.push(sourceUrl);
    }
    this.listSource.setItems(this.displayed);
  }

  /** 是否已全选（批量模式，按当前显示列表计）。 */
  private allSourcesSelected(): boolean {
    return this.displayed.length > 0 && this.selectedUrls.length === this.displayed.length;
  }

  /** 全选/取消全选（批量模式，全选当前显示列表）。 */
  private toggleSelectAllSources(): void {
    if (this.allSourcesSelected()) {
      this.selectedUrls = [];
      this.listSource.setItems(this.displayed);
      return;
    }
    this.selectedUrls = this.displayed.map(
      (entry: FqLegadoSourceEntry): string => entry.sourceUrl);
    this.listSource.setItems(this.displayed);
  }

  /** 批量转移分组（分组弹窗选目标分组；空分组项 = 清除分组；完成后清勾选留批量态）。 */
  private batchMoveGroup(): void {
    if (this.selectedUrls.length === 0) {
      this.getUIContext().getPromptAction()
        .showToast({ message: '请先勾选要转移分组的书源', duration: 1500 });
      return;
    }
    const urls: string[] = this.selectedUrls.slice();
    DialogManager.ShowLegadoSourceGroups(this.allGroups, '', '清除分组',
      (group: string): void => {
        const changed: number = fqLegadoSources().setGroupMany(urls, group);
        this.selectedUrls = [];
        this.getUIContext().getPromptAction().showToast({
          message: changed > 0
            ? `已转移 ${changed} 个书源` : '所选书源分组未变化',
          duration: 1500,
        });
      });
  }

  /** 批量启停（完成后清勾选留批量态）。 */
  private batchSetEnabled(enabled: boolean): void {
    if (this.selectedUrls.length === 0) {
      this.getUIContext().getPromptAction().showToast({
        message: enabled ? '请先勾选要启用的书源' : '请先勾选要停用的书源',
        duration: 1500,
      });
      return;
    }
    const urls: string[] = this.selectedUrls.slice();
    const changed: number = fqLegadoSources().setEnabledMany(urls, enabled);
    this.selectedUrls = [];
    this.getUIContext().getPromptAction().showToast({
      message: changed > 0
        ? (enabled ? `已启用 ${changed} 个书源` : `已停用 ${changed} 个书源`)
        : '所选书源状态未变化',
      duration: 1500,
    });
  }

  /** 批量导出勾选的书源（Legado 书源数组 JSON，Download/<包名>/）。 */
  private async batchExportSelected(): Promise<void> {
    if (this.selectedUrls.length === 0) {
      this.getUIContext().getPromptAction()
        .showToast({ message: '请先勾选要导出的书源', duration: 1500 });
      return;
    }
    const byUrl: Map<string, FqLegadoSourceEntry> = new Map<string, FqLegadoSourceEntry>();
    for (const entry of this.sources) {
      byUrl.set(entry.sourceUrl, entry);
    }
    const jsons: string[] = [];
    for (const url of this.selectedUrls) {
      const entry: FqLegadoSourceEntry | undefined = byUrl.get(url);
      if (entry !== undefined) {
        jsons.push(entry.sourceJson);
      }
    }
    if (jsons.length === 0) {
      this.getUIContext().getPromptAction()
        .showToast({ message: '所选书源已失效，请刷新后重试', duration: 1500 });
      return;
    }
    const text: string = `[${jsons.join(',\n')}]`;
    try {
      await fqExportTextFile(getContext(this),
        `fqhouse-legado-sources-${Date.now()}.json`, text);
      this.getUIContext().getPromptAction().showToast({
        message: `已导出 ${jsons.length} 个书源`,
        duration: 1500,
      });
    } catch (error) {
      this.getUIContext().getPromptAction()
        .showToast({ message: '导出失败，请重试', duration: 2000 });
    }
  }

  /** 批量删除勾选的书源（确认弹窗；删除后退出批量模式）。 */
  private batchDeleteSelected(): void {
    if (this.selectedUrls.length === 0) {
      this.getUIContext().getPromptAction()
        .showToast({ message: '请先勾选要删除的书源', duration: 1500 });
      return;
    }
    const urls: string[] = this.selectedUrls.slice();
    const count: number = urls.length;
    DialogManager.ShowConfirm('删除书源', `确定删除选中的 ${count} 个书源？删除后不可恢复。`,
      '删除', (): void => {
        fqLegadoSources().removeMany(urls);
        this.exitBatchMode();
        this.getUIContext().getPromptAction().showToast({
          message: `已删除 ${count} 个书源`,
          duration: 1000,
        });
      });
  }

  /** 「查看 JSON」半模态（CommonSheet 壳：标题 + 复制按钮 + 等宽文本）。 */
  @Builder
  private JsonSheetBuilder() {
    CommonSheet({
      sheetTitle: this.jsonSheetTitle,
      sheetSubtitle: '书源 JSON',
      showManage: true,
      manageIcon: $r('sys.symbol.doc_text'),
      manageClick: (): void => {
        this.copyJson();
      },
    }) {
      Scroll() {
        Text(this.jsonSheetText)
          .fontSize(11.5)
          .fontFamily('monospace')
          .fontColor($r('sys.color.font_secondary'))
          .lineHeight(17)
          .width('100%')
          .textAlign(TextAlign.Start)
      }
      .align(Alignment.TopStart)
      .scrollBar(BarState.Off)
      .edgeEffect(EdgeEffect.Spring)
      .padding({ left: 16, right: 16, bottom: 16 })
      .width('100%')
      .height('100%')
    }
  }

  /** 书源行副标题（分组 · 地址；停用追加「已停用」）。 */
  private sourceSubtitle(entry: FqLegadoSourceEntry): string {
    const base: string = entry.group.length > 0
      ? `${entry.group} · ${entry.sourceUrl}` : entry.sourceUrl;
    return entry.enabled ? base : `${base}（已停用）`;
  }

  /** 长按书源：启停 / 查看 JSON / 删除菜单。 */
  private openSourceMenu(entry: FqLegadoSourceEntry): void {
    const items: FqMenuItem[] = [];
    const toggleItem: FqMenuItem = new FqMenuItem();
    toggleItem.label = entry.enabled ? '停用' : '启用';
    toggleItem.icon = entry.enabled
      ? $r('sys.symbol.pause') : $r('sys.symbol.play');
    toggleItem.onAction = (): void => {
      this.toggleSource(entry);
    };
    items.push(toggleItem);
    const jsonItem: FqMenuItem = new FqMenuItem();
    jsonItem.label = '查看 JSON';
    jsonItem.icon = $r('sys.symbol.doc_text');
    jsonItem.onAction = (): void => {
      this.openJsonSheet(entry);
    };
    items.push(jsonItem);
    const deleteItem: FqMenuItem = new FqMenuItem();
    deleteItem.label = '删除';
    deleteItem.icon = $r('sys.symbol.trash');
    deleteItem.onAction = (): void => {
      this.confirmDeleteSource(entry);
    };
    items.push(deleteItem);
    FqMenu.open(this.getUIContext(), `legado_row_${entry.sourceUrl}`, items);
  }

  /** 启停书源。 */
  private toggleSource(entry: FqLegadoSourceEntry): void {
    const enabled: boolean = !entry.enabled;
    fqLegadoSources().setEnabled(entry.sourceUrl, enabled);
    this.getUIContext().getPromptAction().showToast({
      message: enabled ? '已启用' : '已停用',
      duration: 1000,
    });
  }

  /** 删除书源确认。 */
  private confirmDeleteSource(entry: FqLegadoSourceEntry): void {
    DialogManager.ShowConfirm('删除书源', `确定删除「${entry.name}」？删除后不可恢复。`,
      '删除', (): void => {
        fqLegadoSources().remove(entry.sourceUrl);
        this.getUIContext().getPromptAction()
          .showToast({ message: '已删除', duration: 1000 });
      });
  }

  /** 打开「查看 JSON」半模态。 */
  private openJsonSheet(entry: FqLegadoSourceEntry): void {
    this.jsonSheetTitle = entry.name;
    this.jsonSheetText = entry.sourceJson;
    this.jsonSheetVisible = true;
  }

  /** 关闭「查看 JSON」半模态。 */
  private closeJsonSheet(): void {
    this.jsonSheetVisible = false;
  }

  /** 复制书源 JSON 到剪贴板。 */
  private copyJson(): void {
    const data: pasteboard.PasteData =
      pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, this.jsonSheetText);
    pasteboard.getSystemPasteboard().setData(data).then((): void => {
      this.getUIContext().getPromptAction()
        .showToast({ message: '已复制书源 JSON', duration: 1200 });
    });
  }

  /** 导入菜单（右上角 + 按钮）：粘贴、文件、网络。 */
  private openImportMenu(anchorId: string): void {
    const items: FqMenuItem[] = [];
    const pasteItem: FqMenuItem = new FqMenuItem();
    pasteItem.label = '粘贴 / 手动输入';
    pasteItem.icon = $r('sys.symbol.doc_plaintext');
    pasteItem.onAction = (): void => {
      this.openPasteImportDialog();
    };
    items.push(pasteItem);
    const fileItem: FqMenuItem = new FqMenuItem();
    fileItem.label = '导入 JSON 文件';
    fileItem.icon = $r('sys.symbol.externaldrive');
    fileItem.onAction = (): void => {
      this.pickImportFile();
    };
    items.push(fileItem);
    const netItem: FqMenuItem = new FqMenuItem();
    netItem.label = '网络导入（书源订阅）';
    netItem.icon = $r('sys.symbol.download');
    netItem.onAction = (): void => {
      this.openNetImportDialog();
    };
    items.push(netItem);
    FqMenu.open(this.getUIContext(), anchorId, items);
  }

  /** 粘贴导入弹窗：多行文本输入书源 JSON，确认后解析导入。 */
  private openPasteImportDialog(): void {
    DialogManager.InputMultiTextField('导入书源', '', '粘贴书源 JSON（单对象或数组）',
      '兼容 Legado（开源阅读）书源格式，bookSourceUrl、bookSourceName 必填',
      FQ_LEGADO_PASTE_MAX_CHARS, (text: string): void => {
        this.importFromText(text);
      });
  }

  /** 网络导入弹窗：输入书源订阅网址，确认后下载并解析导入。 */
  private openNetImportDialog(): void {
    DialogManager.InputTextField('网络导入书源', '', 'https://…',
      '输入书源订阅网址，下载后自动导入',
      (url: string): void => {
        this.importFromNet(url);
      }, '下载');
  }

  /** 从本地 JSON 文件导入：系统选择器（json/txt）→ 读取 → 解析导入。 */
  private async pickImportFile(): Promise<void> {
    try {
      const docPicker: picker.DocumentViewPicker = new picker.DocumentViewPicker();
      const uris: string[] = await docPicker.select({
        maxSelectNumber: 1,
        fileSuffixFilters: ['json', 'txt'],
      });
      if (uris.length === 0) {
        return;
      }
      const text: string = this.readImportFile(uris[0]);
      this.importFromText(text);
    } catch (error) {
      const err: BusinessError = error as BusinessError;
      this.getUIContext().getPromptAction().showToast({
        message: err.message.length > 0 ? err.message : '读取文件失败，请重试',
        duration: 2000,
      });
    }
  }

  /** 读取导入文件，UTF-8 解码为文本。 */
  private readImportFile(uri: string): string {
    const file: fileIo.File = fileIo.openSync(uri, fileIo.OpenMode.READ_ONLY);
    try {
      const stat: fileIo.Stat = fileIo.statSync(file.fd);
      if (stat.size <= 0) {
        throw new Error('书源文件不可读');
      }
      const buffer: ArrayBuffer = new ArrayBuffer(stat.size);
      fileIo.readSync(file.fd, buffer);
      const decoder: util.TextDecoder = util.TextDecoder.create('utf-8', { fatal: false });
      return decoder.decodeWithStream(new Uint8Array(buffer), { stream: false });
    } finally {
      try {
        fileIo.closeSync(file);
      } catch (closeError) {
        // 关闭失败忽略
      }
    }
  }

  /** 下载书源订阅并导入（与粘贴导入共用解析与结果提示）。 */
  private async importFromNet(url: string): Promise<void> {
    if (this.netImporting) {
      return;
    }
    this.netImporting = true;
    this.getUIContext().getPromptAction().showToast({ message: '正在下载书源…', duration: 1000 });
    const client: http.HttpRequest = http.createHttp();
    try {
      const response: http.HttpResponse = await client.request(url, {
        method: http.RequestMethod.GET,
        expectDataType: http.HttpDataType.STRING,
        connectTimeout: 10000,
        readTimeout: 15000,
      });
      if (response.responseCode < 200 || response.responseCode >= 300) {
        throw new Error(`下载失败（${response.responseCode}）`);
      }
      const text: string = typeof response.result === 'string' ? response.result : '';
      if (text.trim().length === 0) {
        throw new Error('书源内容为空');
      }
      this.importFromText(text);
    } catch (error) {
      this.getUIContext().getPromptAction().showToast({
        message: error instanceof Error && error.message.length > 0
          ? error.message : '网络导入失败，请检查网址',
        duration: 2000,
      });
    } finally {
      client.destroy();
      this.netImporting = false;
    }
  }

  /** 解析并导入书源配置文本（粘贴/文件/网络共用）。 */
  private importFromText(text: string): void {
    let added: number = 0;
    try {
      added = fqLegadoSources().importText(text);
    } catch (error) {
      this.getUIContext().getPromptAction().showToast({
        message: error instanceof Error ? error.message : '导入内容不是有效的书源 JSON',
        duration: 2500,
      });
      return;
    }
    this.getUIContext().getPromptAction().showToast({
      message: added > 0
        ? `已导入 ${added} 个书源`
        : '书源已存在，配置已更新',
      duration: 1800,
    });
  }
}
