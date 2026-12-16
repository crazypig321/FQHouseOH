/**
 * Legado 书源管理页（设置-服务-Legado 书源）：
 * - 书源列表：Legado（开源阅读）书源 JSON 导入（粘贴/本地文件/网络订阅），
 *   长按弹菜单启停/查看 JSON/删除；大列表 LazyForEach 懒加载，
 *   显示条目 ≥30 时右缘出 AlphabetIndexer 首字索引条（选块滚动到块起点，
 *   列表滚动反向同步选中块；首字分组超上限退化为等距块，标签取块起点首字）；
 * - 搜索：右上角搜索按钮书架式动画展开标题栏搜索行，按名称/分组/地址过滤书源；
 * - 导入：右上角 + 按钮打开菜单——粘贴/手动输入、导入本地 JSON 文件、
 *   网络导入（输入书源订阅网址自动下载）；
 * - 点击书源行：「书源发现页签」开启时预选该书源并切换到「发现」页签，
 *   未开启时进入单书源搜索/发现页；
 * - 说明：书源格式与去重规则说明。
 */

import http from '@ohos.net.http';
import { BusinessError, pasteboard } from '@kit.BasicServicesKit';
import { picker, fileIo } from '@kit.CoreFileKit';
import { util } from '@kit.ArkTS';
import { CommonNav } from '../../view/CommonNav';
import { FqTitleBarTwoMenusOptions } from '../../model/FqNavModels';
import { FqLegadoSourceEntry, fqLegadoSources } from '../../core/FqLegadoSources';
import { LegadoExploreTabParams, LegadoSourceNavParams, ROUTE_LEGADO_SOURCE } from '../../model/FqNavModels';
import { EXPLORE_TAB_INDEX } from '../../model/FqTabsModels';
import { NavPathUtils } from '../../utils/NavPathUtils';
import { fqStoreBus, FqStoreBus } from '../../core/FqStoreBus';
import { DialogManager } from '../../utils/DialogUtils';
import { FqMenu, FqMenuItem } from '../../view/CommonMenu';
import { FqCacheEmptyView } from '../../view/FqCacheCommon';
import { CommonSearch } from '../../view/CommonCom';
import { CommonSheet, FqSheetOptions } from '../../view/sheet/CommonSheet';
import { appState } from '../../entryability/AppState';
import { FqColorUtils } from '../../utils/FqColorUtils';

/** 标题栏下方内容起始偏移。 */
const FQ_LEGADO_TOP_INSET: number = 56;
/** 标题栏搜索行高：CommonSearch 36 + 底部留白 10（与插槽声明高一致）。 */
const FQ_LEGADO_SEARCH_ROW_HEIGHT: number = 46;
/** 导入菜单锚点（标题栏右上角按钮，菜单位置跟随按钮）。 */
const LEGADO_IMPORT_TITLE_ANCHOR_ID: string = 'legado_import_title_anchor';
/** 粘贴导入文本域长度上限（大书源包走文件/网络导入）。 */
const FQ_LEGADO_PASTE_MAX_CHARS: number = 200000;
/** 搜索展开/双击回顶保留平滑滚动的最大离顶距离（vp）：超过直达不动画
 *  （远距离平滑滚动逐行扫过中间书源行，LazyForEach 反复建/销毁行掉帧；仅近距离保留平滑）。 */
const FQ_LEGADO_TOP_SMOOTH_MAX: number = 1200;
/** 首字索引条显示门槛（显示条目不足不显示）。 */
const FQ_LEGADO_INDEXER_MIN_ROWS: number = 30;
/** 首字索引条块数上限（itemSize 24，18 块 432vp，常规屏高放得下）。 */
const FQ_LEGADO_INDEXER_MAX_BLOCKS: number = 18;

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
  /** 显示中书源（关键字过滤 + 按名称排序；索引条映射与定位用）。 */
  private displayed: FqLegadoSourceEntry[] = [];
  /** 懒加载列表数据源。 */
  private listSource: FqLegadoSourceListSource = new FqLegadoSourceListSource();
  /** 搜索过滤行是否展开（标题栏搜索按钮切换）。 */
  @Local searchVisible: boolean = false;
  /** 搜索关键字（按名称/分组/地址过滤）。 */
  @Local keyword: string = '';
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

  aboutToAppear(): void {
    this.refresh();
  }

  @Monitor('storeBus.legadoSourceVersion')
  onSourceStoreChange(): void {
    this.refresh();
  }

  build() {
    CommonNav({
      titleBarOp: FqTitleBarTwoMenusOptions('Legado 书源',
        $r('sys.symbol.plus'), 'import', (): void => {
          this.openImportMenu(LEGADO_IMPORT_TITLE_ANCHOR_ID);
        },
        $r('sys.symbol.magnifyingglass'), '搜索书源', (): void => {
          this.toggleSearch();
        },
        undefined,
        {
          builder: (): void => {
            this.SearchRow();
          },
          height: this.searchVisible ? FQ_LEGADO_SEARCH_ROW_HEIGHT : 0,
        }),
      scroller: this.scroller,
      // 搜索行常驻标题栏下方，不随滚动隐藏
      isSearchBarScroller: false,
    }) {
      Stack({ alignContent: Alignment.Top }) {
        // Row 布局：索引条与列表/滚动条互不重叠（间隔由 space 保证）
        Row({ space: 4 }) {
          List({ space: 10, scroller: this.scroller }) {
            ListItem() {
              this.SectionHeader(this.sourcesHeaderTitle())
            }
            LazyForEach(this.listSource, (entry: FqLegadoSourceEntry) => {
              ListItem() {
                this.SourceRow(entry)
              }
            }, (entry: FqLegadoSourceEntry): string =>
              `legado_src_${entry.sourceUrl}_${entry.enabled}`)
            if (this.displayed.length === 0) {
              ListItem() {
                this.EmptyRow()
              }
            }
            ListItem() {
              this.SectionHeader('说明')
            }
            ListItem() {
              this.NoteCard()
            }
          }
          .layoutWeight(1)
          .height('100%')
          .padding({ left: 16, right: 16 })
          .cachedCount(12)
          .scrollBar(BarState.Auto)
          .edgeEffect(EdgeEffect.Spring)
          .contentStartOffset(this.listTopInset())
          // 底部避让统一走 contentEndOffset，沉浸模式底部无内容色块
          .contentEndOffset(appState.bottomRect + 24)
          .onScrollIndex((topIndex: number, _endIndex: number): void => {
            // 滚动反向同步索引条选中块（起点块就近回退）
            const rowIndex: number = topIndex - this.leadingCount();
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
              .margin({ right: 10 })
          }
        }
        .width('100%')
        .height('100%')
        .alignItems(VerticalAlign.Center)

        // 导入菜单锚点（对齐标题栏右上角 + 按钮：+ 在搜索左侧，右缘偏移 64 = 一个菜单位 48 + 16）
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

  /** 刷新书源快照并重建显示列表。 */
  private refresh(): void {
    this.sources = fqLegadoSources().all().slice();
    this.refreshDisplayed();
  }

  /** 重建显示列表：关键字过滤（名称/分组/地址）+ 名称排序 + 索引条。 */
  private refreshDisplayed(): void {
    const search: string = this.keyword.trim().toLowerCase();
    const filtered: FqLegadoSourceEntry[] = [];
    for (const entry of this.sources) {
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

  /** LazyForEach 前的固定条目数（分节头），滚动定位的行偏移。 */
  private leadingCount(): number {
    return 1;
  }

  /** 列表顶部避让：状态栏 + 标题行 56 + 展开中的标题栏搜索行（与插槽声明高同源）。 */
  private listTopInset(): number {
    return appState.topRect + FQ_LEGADO_TOP_INSET
      + (this.searchVisible ? FQ_LEGADO_SEARCH_ROW_HEIGHT : 0);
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
    this.scroller.scrollToIndex(this.leadingCount() + pos, false);
  }

  /** 标题栏搜索按钮：书架式动画展开/收标题栏搜索行（收起时清关键字恢复全部）。 */
  private toggleSearch(): void {
    this.getUIContext().animateTo({ duration: 250, curve: Curve.EaseInOut }, (): void => {
      this.searchVisible = !this.searchVisible;
    });
    if (!this.searchVisible) {
      if (this.keyword.length > 0) {
        this.keyword = '';
        this.refreshDisplayed();
      }
      return;
    }
    // 展开后请求焦点呼出软键盘（延时等待插槽挂载与展开过渡完成）
    const focusController = this.getUIContext().getFocusController();
    setTimeout((): void => {
      try {
        focusController.requestFocus('legado_sources_search');
      } catch (e) {
        // 组件未挂载时忽略
      }
    }, 320);
    if (this.scroller.currentOffset().yOffset !== 0) {
      // 近距离平滑回滚，远距离直接跳（远距离平滑滚动逐行扫过中间书源行掉帧）
      const offset: OffsetResult = this.scroller.currentOffset();
      this.scroller.scrollTo({
        xOffset: 0,
        yOffset: -this.listTopInset(),
        animation: offset.yOffset + this.listTopInset() <= FQ_LEGADO_TOP_SMOOTH_MAX
          ? { duration: 250, curve: Curve.EaseOut } : undefined,
      });
    }
  }

  /** 分节头标题：过滤中显示命中数/总数。 */
  private sourcesHeaderTitle(): string {
    return this.keyword.trim().length > 0
      ? `书源（${this.displayed.length}/${this.sources.length}）`
      : `书源（${this.sources.length}）`;
  }

  /** 标题栏搜索过滤行（CommonSearch，按名称/分组/地址过滤；书架式展开动画）。 */
  @Builder
  private SearchRow() {
    if (this.searchVisible) {
      CommonSearch({
        searchValue: this.keyword,
        isDefaultFocus: true,
        placeholderValue: '搜索书源名称、分组或地址',
        focusId: 'legado_sources_search',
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
        .height(36)
        .padding({ right: 14, left: 14 })
        .width('100%')
        .margin({ bottom: 10 })
        .transition(TransitionEffect.move(TransitionEdge.TOP))
    }
  }

  /** 列表空态：无书源引导导入 / 过滤无命中提示换词。 */
  @Builder
  private EmptyRow() {
    if (this.keyword.trim().length > 0) {
      FqCacheEmptyView({
        icon: $r('sys.symbol.magnifyingglass'),
        tint: '#FF3B82F6',
        title: '没有匹配的书源',
        subtitle: '换个关键字试试',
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

  /** 单个书源行（独立卡片）：头像 + 名称/分组与地址 + 启用勾。 */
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

      if (entry.enabled) {
        SymbolGlyph($r('sys.symbol.checkmark'))
          .fontSize(15)
          .fontColor([appState.accentColor])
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
      this.openSourcePage(entry);
    })
    .gesture(
      LongPressGesture({ repeat: false, duration: 400 })
        .onAction((): void => {
          this.openSourceMenu(entry);
        })
    )
  }

  /** 点击书源行：「发现页签」开启时预选该书源并切到发现页签（覆盖返回），
   *  未开启时进入单书源搜索/发现页（停用书源提示先启用）。 */
  private openSourcePage(entry: FqLegadoSourceEntry): void {
    if (!entry.enabled) {
      this.getUIContext().getPromptAction().showToast({
        message: '书源已停用，长按行可启用',
        duration: 1500,
      });
      return;
    }
    if (appState.legadoExploreTabEnabled) {
      LegadoExploreTabParams.pendingSourceUrl = entry.sourceUrl;
      NavPathUtils.pop();
      const switchMainTab: ((index: number) => void) | null = appState.switchMainTab;
      if (switchMainTab !== null) {
        switchMainTab(EXPLORE_TAB_INDEX);
      }
      return;
    }
    LegadoSourceNavParams.sourceUrl = entry.sourceUrl;
    LegadoSourceNavParams.sourceName = entry.name;
    NavPathUtils.push(ROUTE_LEGADO_SOURCE);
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

  /** 说明卡片。 */
  @Builder
  private NoteCard() {
    Column({ space: 8 }) {
      this.NoteText('书源兼容 Legado（开源阅读）书源 JSON 格式（bookSourceUrl、bookSourceName 必填），支持单个对象或数组批量导入；相同地址的书源重复导入时覆盖更新，并保留启停状态。')
      this.NoteText('导入方式：右上角 + 菜单支持粘贴/手动输入、导入本地 JSON 文件（json/txt）与网络导入（输入书源订阅网址自动下载）。')
      this.NoteText('点击书源进入搜索/发现页（开启「发现页签」后点击直达发现页签）；右上角搜索按钮可按名称、分组或地址过滤书源；长按书源可启用/停用、查看 JSON 或删除；停用的书源不参与搜索与发现。')
    }
    .alignItems(HorizontalAlign.Start)
    .width('100%')
    .padding(14)
    .borderRadius(16)
    .backgroundColor($r('sys.color.comp_background_list_card'))
    .border({
      width: 0.6,
      color: appState.isDark ? $r('sys.color.comp_divider') : Color.Transparent,
    })
  }

  /** 说明段落文本（统一样式）。 */
  @Builder
  private NoteText(message: string) {
    Text(message)
      .fontSize(12.5)
      .fontColor($r('sys.color.font_secondary'))
      .lineHeight(19)
      .width('100%')
  }

  @Builder
  private SectionHeader(title: string) {
    Row({ space: 8 }) {
      Column()
        .width(3.5)
        .height(15)
        .borderRadius(2)
        .backgroundColor(appState.accentColor)
      Text(title)
        .fontSize(16)
        .fontWeight(FontWeight.Bold)
        .fontColor($r('sys.color.font_primary'))
    }
    .width('100%')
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
