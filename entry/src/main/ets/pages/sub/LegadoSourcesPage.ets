/**
 * Legado 书源管理页（设置-服务-Legado 书源）：
 * - 书源列表：Legado（开源阅读）书源 JSON 导入（粘贴/本地文件/网络订阅），
 *   长按弹菜单调试/编辑/查看 JSON/分享/导出/删除；大列表 LazyForEach 懒加载，
 *   显示条目 ≥30 时右缘出 AlphabetIndexer 首字索引条（选块滚动到块起点，
 *   列表滚动反向同步选中块；首字分组超上限退化为等距块，标签取块起点首字）；
 * - 搜索：标题栏下方常驻搜索行，按名称/分组/地址过滤书源；
 * - 标题副标题实时显示书源总数；
 * - 分组条：搜索行下方常驻分组横向条（全部 + 各分组，可横滑；⋯ 入口常驻条尾
 *   开分组弹窗筛选），无分组书源时隐藏；
 * - 导入：右上角 + 按钮打开菜单——粘贴/手动输入、导入本地 JSON 文件、
 *   网络导入（输入书源订阅网址自动下载）；
 * - 批量管理：右上角批量按钮进入批量模式（标题显已选数），行点选勾选，
 *   底部操作栏全选/转移分组（分组弹窗）/导出/启用/停用/调试/删除；
 * - 更多菜单：右上角更多按钮（对齐书架页模式）——排序方式（8 档级联，
 *   fq_legado_prefs 持久化）+ 分组操作（添加分组 / 分组排序 sheet 上移下移
 *   实时生效并持久化 / 重命名 / 删除（多选删除含全选、全部删除））+ 调试书源
 *   （并发搜索检测可用性，开关前绿点/灰点标记）+ 清空书源（确认弹窗）；
 * - 点击书源行：「书源发现页签」开启时预选该书源并切换到「发现」页签，
 *   未开启时路由直达发现页（ROUTE_LEGADO_EXPLORE）；
 * - 首次进入弹「书源使用说明」弹窗（legadoSourcesIntroShown 首启簿记，之后不再弹）。
 */

import http from '@ohos.net.http';
import preferences from '@ohos.data.preferences';
import { BusinessError, pasteboard } from '@kit.BasicServicesKit';
import { picker, fileIo } from '@kit.CoreFileKit';
import { util } from '@kit.ArkTS';
import { CommonNav } from '../../view/CommonNav';
import { FqLegadoSourceEntry, fqLegadoSources } from '../../core/FqLegadoSources';
import { FqLegadoLogin } from '../../core/FqLegadoLogin';
import { fqAsArray, fqAsRecord, fqParseObject, fqStr } from '../../core/FqJson';
import { FqLegadoSearchBook } from '../../model/FqLegadoModels';
import { FqLegadoSourceEditSheet } from '../../view/sheet/FqLegadoSourceEditSheet';
import { FqTitleBarThreeMenusOptions, LegadoExploreTabParams, LegadoLoginParams,
  ROUTE_LEGADO_EXPLORE, ROUTE_LEGADO_LOGIN } from '../../model/FqNavModels';
import { EXPLORE_TAB_INDEX } from '../../model/FqTabsModels';
import { NavPathUtils } from '../../utils/NavPathUtils';
import { FqShareKit } from '../../utils/share/FqShareKit';
import { fqStoreBus, FqStoreBus } from '../../core/FqStoreBus';
import { DialogManager } from '../../utils/DialogUtils';
import { FqMenu, FqMenuItem } from '../../view/CommonMenu';
import { FqCacheEmptyView } from '../../view/FqCacheCommon';
import { CommonLoading, CommonSearch } from '../../view/CommonCom';
import { FqBatchBar, FqBatchBarAction } from '../../view/FqBatchBar';
import { fqExportTextFileSubdir } from '../../core/FqCacheExport';
import { FqAppSettingsStore } from '../../core/FqAppSettingsStore';
import { FqBackend, FQ_SHORT_TIMEOUT_MS } from '../../core/FqBackend';
import { FqLegadoPrefs } from '../../core/FqLegadoPrefs';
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
/** 「更多」菜单锚点（标题栏右上角更多按钮）。 */
const LEGADO_MORE_TITLE_ANCHOR_ID: string = 'legado_more_title_anchor';
/** 书源管理页 UI 偏好 KV（排序方式；「清除所有数据」走 FqDataCleaner 的 fq_legado_prefs 条目）。 */
const FQ_LEGADO_PREF_NAME: string = 'fq_legado_prefs';
/** 排序方式键（0 名称正序/1 名称倒序/2 分组正序/3 分组倒序/4 启用优先/5 停用优先）。 */
const FQ_LEGADO_PREF_SORT: string = 'sort';
/** 用户分组清单键（JSON 数组串：分组条/弹窗展示顺序，含无源空分组）。 */
const FQ_LEGADO_PREF_GROUPS: string = 'groups';
/** 调试通过书源地址清单键（JSON 数组串；绿点标记）。 */
const FQ_LEGADO_PREF_DEBUG_PASSED: string = 'debugPassed';
/** 调试失败书源地址清单键（JSON 数组串；红点标记）。 */
const FQ_LEGADO_PREF_DEBUG_FAILED: string = 'debugFailed';
/** 书源调试默认搜索关键词（书源自带 ruleSearch.checkKeyWord 时优先用它）。 */
const FQ_LEGADO_DEBUG_KEYWORD: string = '我的';
/** 调试通过小圆点颜色（绿色）。 */
const FQ_LEGADO_DEBUG_PASS_COLOR: string = '#FF22C55E';
/** 调试失败小圆点颜色（红色）。 */
const FQ_LEGADO_DEBUG_FAIL_COLOR: string = '#FFEF4444';
/** 调试失败书源自动归入的分组名（方便集中查看/处理）。 */
const FQ_LEGADO_INVALID_GROUP: string = '失效书源';
/** 分组筛选固定「未分组」哨兵（紧随「全部」；不属于分组库，仅作筛选值）。 */
const FQ_LEGADO_FILTER_UNGROUPED: string = '__ungrouped__';
/** 粘贴导入文本域长度上限（大书源包走文件/网络导入）。 */
const FQ_LEGADO_PASTE_MAX_CHARS: number = 200000;
/** 首字索引条显示门槛（显示条目不足不显示）。 */
const FQ_LEGADO_INDEXER_MIN_ROWS: number = 30;
/** 首字索引条块数上限（itemSize 24，18 块 432vp，常规屏高放得下）。 */
const FQ_LEGADO_INDEXER_MAX_BLOCKS: number = 18;
/** 批量模式底部操作栏高度（contentEndOffset 避让增量）。 */
/** 批量底栏高度（公共 FqBatchBar：六按钮单排，含底部安全区与余量）。 */
const FQ_LEGADO_BATCH_BAR_HEIGHT: number = 140;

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

/** 分组条懒加载数据源（LazyForEach 用；分组清单变化经 onDataReloaded 整体通知）。 */
class FqGroupChipSource implements IDataSource {
  private items: string[] = [];
  private listeners: DataChangeListener[] = [];

  setItems(items: string[]): void {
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
  /** 首帧数据就绪（书源读取/分组/排序延后到转场首帧之后，未就绪时列表区显示加载态）。 */
  @Local ready: boolean = false;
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
  /** 分组条懒加载数据源（与 allGroups 同步，rebuildGroups 时整体通知）。 */
  private groupBarSource: FqGroupChipSource = new FqGroupChipSource();
  /** 排序方式（0 名称正序/1 名称倒序/2 分组正序/3 分组倒序/4 启用优先/
   *  5 停用优先/6 调试连通优先/7 调试失败优先）。 */
  @Local sortMode: number = 0;
  /** 排序偏好 KV（fq_legado_prefs；加载失败保持默认名称正序）。 */
  private sortPref: preferences.Preferences | null = null;
  /** 用户分组清单（保存序：分组条/弹窗顺序；含无源空分组；空 = 未定制回退字母序）。 */
  @Local savedGroups: string[] = [];
  /** 「分组排序」半模态 sheet。 */
  @Local groupSortSheetVisible: boolean = false;
  /** 「多选删除分组」半模态 sheet。 */
  @Local groupRemoveSheetVisible: boolean = false;
  /** 多选删除分组已勾选分组。 */
  @Local groupRemoveIds: string[] = [];
  /** 调试通过的书源地址清单（开关前绿点；不在清单内显示灰点）。 */
  @Local debugPassed: string[] = [];
  /** 调试通过清单的 O(1) 查找副本（排序/行 key 高频查询用，避免 @Local 数组反复 indexOf）。 */
  private debugPassedLookup: Set<string> = new Set<string>();
  /** 调试失败清单（红点；与通过清单互斥）。 */
  @Local debugFailed: string[] = [];
  /** 调试失败清单的 O(1) 查找副本。 */
  private debugFailedLookup: Set<string> = new Set<string>();
  /** 调试进行中（标题副标题显示进度，防重复触发）。 */
  @Local debugging: boolean = false;
  @Local debugProgress: number = 0;
  @Local debugTotal: number = 0;
  /** 调试并发游标（多 worker 共享取下一个书源）。 */
  private debugCursor: number = 0;
  /** 调试令牌：离开书源页/重新调试时自增，worker 见令牌变化立即停止发起新请求。 */
  private debugToken: number = 0;
  /** 「编辑书源」半模态 sheet（长按书源菜单）。 */
  @Local editSheetVisible: boolean = false;
  /** 编辑中的书源地址（保存定位用）与原始 JSON。 */
  private editSourceUrl: string = '';
  @Local editSourceJson: string = '';

  aboutToAppear(): void {
    // 排序偏好（书架页 fq_shelf_prefs 同款轻量 KV，页面级 UI 偏好不进备份链路）
    try {
      this.sortPref = preferences.getPreferencesSync(getContext(this), { name: FQ_LEGADO_PREF_NAME });
      const rawSort: preferences.ValueType = this.sortPref.getSync(FQ_LEGADO_PREF_SORT, 0);
      if (typeof rawSort === 'number' && rawSort >= 0 && rawSort <= 7) {
        this.sortMode = rawSort;
      }
      // 用户分组清单（JSON 数组串；解析失败按未定制回退字母序）
      const rawGroups: preferences.ValueType = this.sortPref.getSync(FQ_LEGADO_PREF_GROUPS, '');
      if (typeof rawGroups === 'string' && rawGroups.length > 0) {
        const parsed: Object | null = JSON.parse(rawGroups);
        const rows: Object[] | null = Array.isArray(parsed) ? fqAsArray(parsed) : null;
        if (rows !== null) {
          const groups: string[] = [];
          for (const row of rows) {
            if (typeof row === 'string') {
              const token: string = row.trim();
              if (token.length > 0 && groups.indexOf(token) < 0) {
                groups.push(token);
              }
            }
          }
          this.savedGroups = groups;
        }
      }
      // 调试通过书源清单（JSON 数组串；用于开关前绿/灰点，解析失败按全部未通过）
      const rawDebug: preferences.ValueType = this.sortPref.getSync(FQ_LEGADO_PREF_DEBUG_PASSED, '');
      if (typeof rawDebug === 'string' && rawDebug.length > 0) {
        const parsedDebug: Object | null = JSON.parse(rawDebug);
        const debugRows: Object[] | null = Array.isArray(parsedDebug) ? fqAsArray(parsedDebug) : null;
        if (debugRows !== null) {
          const passed: string[] = [];
          for (const row of debugRows) {
            if (typeof row === 'string' && row.length > 0 && passed.indexOf(row) < 0) {
              passed.push(row);
            }
          }
          this.debugPassed = passed;
          this.debugPassedLookup = new Set<string>(passed);
        }
      }
      // 调试失败书源清单（红点；解析失败按未调试处理）
      const rawFailed: preferences.ValueType = this.sortPref.getSync(FQ_LEGADO_PREF_DEBUG_FAILED, '');
      if (typeof rawFailed === 'string' && rawFailed.length > 0) {
        const parsedFailed: Object | null = JSON.parse(rawFailed);
        const failedRows: Object[] | null = Array.isArray(parsedFailed) ? fqAsArray(parsedFailed) : null;
        if (failedRows !== null) {
          const failed: string[] = [];
          for (const row of failedRows) {
            if (typeof row === 'string' && row.length > 0 && failed.indexOf(row) < 0
              && !this.debugPassedLookup.has(row)) {
              failed.push(row);
            }
          }
          this.debugFailed = failed;
          this.debugFailedLookup = new Set<string>(failed);
        }
      }
    } catch (error) {
      this.sortPref = null;
      this.savedGroups = [];
      this.debugPassed = [];
      this.debugPassedLookup = new Set<string>();
      this.debugFailed = [];
      this.debugFailedLookup = new Set<string>();
    }
    this.refresh();
    // 首次进入弹「书源使用说明」（首启簿记，之后不再弹）
    if (!FqAppSettingsStore.isLegadoSourcesIntroShown()) {
      FqAppSettingsStore.setLegadoSourcesIntroShown(true);
      setTimeout((): void => {
        DialogManager.OpenDialog('书源说明');
      }, 400);
    }
  }

  /** 离开书源页立即停止调试：令牌自增后 worker 不再取下一个书源、不再刷新页面状态，
   *  避免后台继续跑调试请求造成掉帧卡顿；已完成的单源结果照常落盘。 */
  aboutToDisappear(): void {
    this.debugToken += 1;
    this.debugging = false;
  }

  @Monitor('storeBus.legadoSourceVersion')
  onSourceStoreChange(): void {
    this.refresh();
    this.ready = true;
  }

  build() {
    CommonNav({
      titleBarOp: FqTitleBarThreeMenusOptions(
        // 批量模式标题显示已选数（标题文本可实时刷新；菜单图标静态，规避 HDS 挂载期冻结）
        this.batchMode ? `已选 ${this.selectedUrls.length} 项` : 'Legado 书源',
        $r('sys.symbol.plus'), 'import', (): void => {
          this.openImportMenu(LEGADO_IMPORT_TITLE_ANCHOR_ID);
        },
        $r('sys.symbol.list_bullet'), 'batch', (): void => {
          this.toggleBatchMode();
        },
        $r('sys.symbol.dot_grid_2x2'), 'more', (): void => {
          this.openMoreMenu();
        },
        // 副标题实时显示书源总数（标题文本可实时刷新）
        this.debugging ? `正在调试 ${this.debugProgress}/${this.debugTotal}`
          : `共 ${this.sources.length} 个书源`, {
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
    + `_${this.sourceDebugState(entry.sourceUrl)}`
    + `_${this.batchMode ? 1 : 0}_${this.isSourceChecked(entry.sourceUrl) ? 1 : 0}`, { memoryOptimizationStrategy: LazyForEachMemOptStrategy.ENABLE_AUTO_CACHE_OPTIMIZATION })
            if (this.displayed.length === 0) {
              ListItem() {
                if (this.ready) {
                  this.EmptyRow()
                } else {
                  Row() {
                    CommonLoading({ sizeValue: 24 })
                  }
                  .width('100%')
                  .height(120)
                  .justifyContent(FlexAlign.Center)
                }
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
              .popupColor(appState.accentColor)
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
        // 「分组排序」sheet（挂 Row 上与 JSON sheet 分离宿主，互不覆盖）
        .bindSheet(this.groupSortSheetVisible, this.GroupSortSheetBuilder(),
          FqSheetOptions((): void => {
            this.groupSortSheetVisible = false;
          }, 520))

        // 「多选删除分组」sheet（独立宿主：勾选分组 + 全选/取消全选 + 批量删除）
        Column()
          .width(0)
          .height(0)
          .bindSheet(this.groupRemoveSheetVisible, this.GroupRemoveSheetBuilder(),
            FqSheetOptions((): void => {
              this.groupRemoveSheetVisible = false;
            }, 520))

        // 「编辑书源」sheet（独立宿主：长按书源菜单进入，可视化编辑常用字段）
        Column()
          .width(0)
          .height(0)
          .bindSheet(this.editSheetVisible, this.EditSheetHost(), FqSheetOptions((): void => {
            this.editSheetVisible = false;
          }, 620))

        if (this.batchMode) {
          FqBatchBar({
            countText: `已选 ${this.selectedUrls.length} 项`,
            actions: this.batchBarActions(),
            // 八个短按钮单排展示（文案短，8 个仍可单排）
            maxPerRow: 8,
            onCancel: (): void => {
              this.exitBatchMode();
            },
          })
        }

        // 导入菜单锚点（对齐标题栏右上角 + 按钮：+ 在批量/更多按钮左侧，右缘偏移两个菜单位 96 + 16）
        Row() {
          Column()
            .id(LEGADO_IMPORT_TITLE_ANCHOR_ID)
            .width(24)
            .height(24)
        }
        .width('100%')
        .justifyContent(FlexAlign.End)
        .padding({ right: 112 })
        .margin({ top: appState.topRect + 16 })

        // 「更多」菜单锚点（对齐标题栏右上角更多按钮：右缘 16，垂直居中于 56 高标题栏）
        Row() {
          Column()
            .id(LEGADO_MORE_TITLE_ANCHOR_ID)
            .width(24)
            .height(24)
        }
        .width('100%')
        .justifyContent(FlexAlign.End)
        .padding({ right: 16 })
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

  /** 重建全部分组：用户分组清单（保存序，含无源空分组）在前 + 源分组 token
   *  字母序去重补齐在后；筛选分组被删时回退「全部」。 */
  private rebuildGroups(): void {
    const derived: string[] = [];
    const seen: Set<string> = new Set<string>();
    for (const entry of this.sources) {
      for (const token of fqLegadoGroupTokens(entry.group)) {
        if (!seen.has(token)) {
          seen.add(token);
          derived.push(token);
        }
      }
    }
    derived.sort();
    const groups: string[] = this.savedGroups.slice();
    for (const token of derived) {
      if (groups.indexOf(token) < 0) {
        groups.push(token);
      }
    }
    this.allGroups = groups;
    // 分组条 LazyForEach 数据源整体刷新（分组清单序/内容变化）
    this.groupBarSource.setItems(groups);
    if (this.groupFilter.length > 0 && this.groupFilter !== FQ_LEGADO_FILTER_UNGROUPED
      && !groups.includes(this.groupFilter)) {
      this.groupFilter = '';
    }
  }

  /** 重建显示列表：分组 + 关键字过滤（名称/分组/地址）+ 排序方式 + 索引条。 */
  private refreshDisplayed(): void {
    const search: string = this.keyword.trim().toLowerCase();
    const group: string = this.groupFilter;
    const filtered: FqLegadoSourceEntry[] = [];
    for (const entry of this.sources) {
      // 「未分组」只显示没有分组词的书源；其余按分组词命中
      if (group === FQ_LEGADO_FILTER_UNGROUPED) {
        if (fqLegadoGroupTokens(entry.group).length > 0) {
          continue;
        }
      } else if (group.length > 0 && !fqLegadoGroupTokens(entry.group).includes(group)) {
        continue;
      }
      if (search.length === 0
        || entry.name.toLowerCase().includes(search)
        || entry.group.toLowerCase().includes(search)
        || entry.sourceUrl.toLowerCase().includes(search)) {
        filtered.push(entry);
      }
    }
    filtered.sort((a: FqLegadoSourceEntry, b: FqLegadoSourceEntry): number =>
      this.compareBySortMode(a, b));
    this.displayed = filtered;
    this.listSource.setItems(filtered);
    this.refreshIndexer();
  }

  /** 重建首字索引条：显示条目 ≥30 时按首字分组（同首字相邻）；
   *  首字分组数超上限退化为等距块（块数 ≤18，标签取块起点首字）。
   *  所有排序的次级键恒为名称正序（主序分段内同首字相邻），索引条全排序可用；
   *  非名称排序在分段边界可能产生重复首字块（如启用优先 = 启用段 + 停用段）。 */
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
        // 固定「未分组」chip（紧随「全部」）：没有分组的书源
        ListItem() {
          this.GroupChip('未分组', FQ_LEGADO_FILTER_UNGROUPED)
        }
        LazyForEach(this.groupBarSource, (group: string) => {
          ListItem() {
            this.GroupChip(group, group)
          }
        }, (group: string): string => group, { memoryOptimizationStrategy: LazyForEachMemOptStrategy.ENABLE_AUTO_CACHE_OPTIMIZATION })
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

  /** 分组弹窗筛选（分组条 ⋯ 入口：全部 + 未分组 + 各分组词网格）。
   *  选中后横向条滚到该分组 chip 可见（弹窗选中的分组多在条尾屏外）。 */
  private openGroupFilterDialog(): void {
    const entries: string[] = [FQ_LEGADO_FILTER_UNGROUPED].concat(this.allGroups);
    DialogManager.ShowLegadoSourceGroups(entries, this.groupFilter, '全部',
      (group: string): void => {
        this.groupFilter = group;
        this.refreshDisplayed();
        this.scrollGroupBarTo(group);
      });
  }

  /** 分组条滚到选中分组 chip（空串 = 全部 chip；「未分组」固定第 2 位；分组不在列表中不滚动）。 */
  private scrollGroupBarTo(group: string): void {
    let index: number = 0;
    if (group === FQ_LEGADO_FILTER_UNGROUPED) {
      index = 1;
    } else if (group.length > 0) {
      const groupIndex: number = this.allGroups.indexOf(group);
      if (groupIndex < 0) {
        return;
      }
      // 「全部」「未分组」两个固定 chip 在前
      index = groupIndex + 2;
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
        // 批量模式：调试绿点保留 + 勾选圈（分角色朗读页批量样式）；仅进出批量模式带缩放淡入淡出，勾选切换走行 key 重建
        Row({ space: 8 }) {
          Circle({ width: 8, height: 8 })
            .fill(this.sourceDebugDotColor(entry.sourceUrl))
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
        }
        .transition(TransitionEffect.OPACITY
          .combine(TransitionEffect.scale({ x: 0.6, y: 0.6 }))
          .animation({ duration: 180, curve: Curve.EaseOut }))
      } else {
        // 调试通过绿点 + 启用/停用开关（右侧；开关自身消费点击，不触发行进入发现页）
        Row({ space: 8 }) {
          Circle({ width: 8, height: 8 })
            .fill(this.sourceDebugDotColor(entry.sourceUrl))
          Toggle({ type: ToggleType.Switch, isOn: entry.enabled })
            .selectedColor(appState.accentColor)
            .onChange((isOn: boolean): void => {
              this.toggleSource(entry, isOn);
            })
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
        message: '书源已停用，可打开右侧开关启用',
        duration: 1500,
      });
      return;
    }
    LegadoExploreTabParams.pendingSourceUrl = entry.sourceUrl;
    fqStoreBus.legadoExploreSelectVersion++;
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

  /** 书源是否调试通过（绿点）。 */
  private isSourceDebugPassed(sourceUrl: string): boolean {
    return this.debugPassedLookup.has(sourceUrl);
  }

  /** 书源是否调试失败（红点；与通过互斥）。 */
  private isSourceDebugFailed(sourceUrl: string): boolean {
    return this.debugFailedLookup.has(sourceUrl);
  }

  /** 调试状态（2 通过 / 1 失败 / 0 未调试；行 key 与圆点共用）。 */
  private sourceDebugState(sourceUrl: string): number {
    if (this.debugPassedLookup.has(sourceUrl)) {
      return 2;
    }
    if (this.debugFailedLookup.has(sourceUrl)) {
      return 1;
    }
    return 0;
  }

  /** 调试状态圆点颜色：通过绿 / 失败红 / 未调试灰。 */
  private sourceDebugDotColor(sourceUrl: string): ResourceColor {
    if (this.debugPassedLookup.has(sourceUrl)) {
      return FQ_LEGADO_DEBUG_PASS_COLOR;
    }
    if (this.debugFailedLookup.has(sourceUrl)) {
      return FQ_LEGADO_DEBUG_FAIL_COLOR;
    }
    return $r('sys.color.icon_tertiary');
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

  /** 批量操作按钮（公共 FqBatchBar：七个短按钮单排显示；「全不选」为短文案适配）。 */
  private batchBarActions(): FqBatchBarAction[] {
    return [
      new FqBatchBarAction('selectAll', this.allSourcesSelected() ? '取消全选' : '全选', false,
        (): void => {
          this.toggleSelectAllSources();
        }),
      new FqBatchBarAction('group', '分组', false,
        (): void => {
          this.batchMoveGroup();
        }),
      new FqBatchBarAction('export', '导出', false,
        (): void => {
          this.batchExportSelected();
        }),
      new FqBatchBarAction('share', '分享', false,
        (): void => {
          this.batchShareSelected();
        }),
      new FqBatchBarAction('enable', '启用', false,
        (): void => {
          this.batchSetEnabled(true);
        }),
      new FqBatchBarAction('disable', '停用', false,
        (): void => {
          this.batchSetEnabled(false);
        }),
      new FqBatchBarAction('debug', '调试', false,
        (): void => {
          this.debugSelectedSources();
        }),
      new FqBatchBarAction('delete', '删除', false,
        (): void => {
          this.batchDeleteSelected();
        }),
    ];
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

  /** 批量操作栏·调试勾选的书源。 */
  private debugSelectedSources(): void {
    if (this.debugging) {
      this.getUIContext().getPromptAction()
        .showToast({ message: '正在调试中，请稍候', duration: 1500 });
      return;
    }
    const entries: FqLegadoSourceEntry[] = [];
    for (const entry of this.sources) {
      if (this.selectedUrls.indexOf(entry.sourceUrl) >= 0) {
        entries.push(entry);
      }
    }
    if (entries.length === 0) {
      this.getUIContext().getPromptAction()
        .showToast({ message: '请先勾选要调试的书源', duration: 1500 });
      return;
    }
    // 先退出批量模式（清勾选/恢复开关列），再开始调试
    this.exitBatchMode();
    this.debugSources(entries);
  }

  /** 调试书源：并发做全链探测（搜索/发现 → 详情 → 目录 → 首章正文），全链有实际数据才算通过（绿点）。 */
  private async debugSources(entries: FqLegadoSourceEntry[]): Promise<void> {
    if (this.debugging) {
      this.getUIContext().getPromptAction()
        .showToast({ message: '正在调试中，请稍候', duration: 1500 });
      return;
    }
    if (entries.length === 0) {
      this.getUIContext().getPromptAction()
        .showToast({ message: '暂无可调试的书源', duration: 1500 });
      return;
    }
    const context = appState.abilityContext;
    if (context !== null) {
      try {
        await FqBackend.get().start(context);
      } catch (error) {
        this.getUIContext().getPromptAction()
          .showToast({ message: '后端未就绪，请稍后重试', duration: 2000 });
        return;
      }
    }
    this.debugging = true;
    this.debugProgress = 0;
    this.debugTotal = entries.length;
    this.debugCursor = 0;
    const token: number = ++this.debugToken;
    const passed: string[] = [];
    const failed: string[] = [];
    let concurrency: number = 4;
    if (context !== null) {
      concurrency = Math.max(1, Math.min(8, FqLegadoPrefs.concurrency(context)));
    }
    const workerCount: number = Math.min(concurrency, entries.length);
    const workers: Promise<void>[] = [];
    for (let i: number = 0; i < workerCount; i++) {
      workers.push(this.debugWorker(entries, token, passed, failed));
    }
    await Promise.all(workers);
    if (token !== this.debugToken) {
      // 调试期间已离开书源页：不再刷新 UI / 弹提示（结果已逐条落盘）
      return;
    }
    this.debugging = false;
    let groupChanged: boolean = false;
    if (failed.length > 0) {
      // 调试不连通的书源自动归入「失效书源」分组，方便集中查看（保留原分组）
      fqLegadoSources().addGroupTokenMany(failed, FQ_LEGADO_INVALID_GROUP);
      groupChanged = true;
    }
    if (passed.length > 0) {
      // 本次调试通过的书源自动移出「失效书源」分组（保留其余分组）
      const removed: number = fqLegadoSources().removeGroupTokenMany(passed, FQ_LEGADO_INVALID_GROUP);
      if (removed > 0) {
        groupChanged = true;
      }
    }
    if (groupChanged) {
      this.refresh();
    } else if (this.sortMode >= 6) {
      // 按调试状态排序时，结果变化后重排列表
      this.refreshDisplayed();
    }
    this.getUIContext().getPromptAction().showToast({
      message: failed.length > 0
        ? `已调试 ${entries.length} 个书源，通过 ${passed.length} 个，${failed.length} 个已归入「${FQ_LEGADO_INVALID_GROUP}」`
        : `已调试 ${entries.length} 个书源，全部通过`,
      duration: 2500,
    });
  }

  /** 调试工作协程：共享游标取下一个书源，单源完成立即补位；令牌变化即停止。 */
  private async debugWorker(entries: FqLegadoSourceEntry[], token: number,
    passed: string[], failed: string[]): Promise<void> {
    while (true) {
      if (token !== this.debugToken) {
        return;
      }
      const index: number = this.debugCursor;
      this.debugCursor += 1;
      if (index >= entries.length) {
        return;
      }
      const entry: FqLegadoSourceEntry = entries[index];
      const ok: boolean = await this.probeSource(entry, token);
      if (token !== this.debugToken) {
        // 调试链中途已离开页面：丢弃结果，不再写状态
        return;
      }
      this.recordDebugResult(entry.sourceUrl, ok);
      if (ok) {
        passed.push(entry.sourceUrl);
      } else {
        failed.push(entry.sourceUrl);
      }
      if (token !== this.debugToken) {
        return;
      }
      this.debugProgress += 1;
    }
  }

  /** 书源调试全链探测（对齐上游 validateSource）：搜索/发现 → 详情 → 目录 → 首章正文，
   *  任一阶段拿不到实际数据即判定失败，避免「接口不报错但返回空」的假通过。 */
  private async probeSource(entry: FqLegadoSourceEntry, token: number): Promise<boolean> {
    if (token !== this.debugToken) {
      return false;
    }
    let book: FqLegadoSearchBook | null = null;
    if (this.sourceSupportsSearch(entry.sourceJson)) {
      try {
        const books: FqLegadoSearchBook[] = await FqBackend.get()
          .legadoSearchHttp(entry.sourceJson, this.debugKeywordOf(entry.sourceJson), 1);
        if (books.length > 0) {
          book = books[0];
        }
      } catch (error) {
        book = null;
      }
    }
    if (token !== this.debugToken) {
      return false;
    }
    if (book === null) {
      // 搜索未配置/无结果：走发现分类 → 首个分类列表
      try {
        const kinds = await FqBackend.get()
          .legadoExploreKinds(entry.sourceJson, '', FQ_SHORT_TIMEOUT_MS);
        if (token !== this.debugToken) {
          return false;
        }
        if (kinds.length > 0) {
          const books: FqLegadoSearchBook[] = await FqBackend.get()
            .legadoExplore(entry.sourceJson, kinds[0].url, 1);
          if (books.length > 0) {
            book = books[0];
          }
        }
      } catch (error) {
        book = null;
      }
    }
    if (token !== this.debugToken) {
      return false;
    }
    if (book === null) {
      return false;
    }
    try {
      const detail = await FqBackend.get()
        .legadoBookInfo(entry.sourceJson, book.rawJson, FQ_SHORT_TIMEOUT_MS);
      if (token !== this.debugToken) {
        return false;
      }
      const toc = await FqBackend.get()
        .legadoToc(entry.sourceJson, detail.rawJson, FQ_SHORT_TIMEOUT_MS);
      if (token !== this.debugToken) {
        return false;
      }
      if (toc.chapters.length === 0) {
        return false;
      }
      const content: string = await FqBackend.get()
        .legadoContent(entry.sourceJson, detail.rawJson, toc.chapters[0].rawJson, FQ_SHORT_TIMEOUT_MS);
      if (token !== this.debugToken) {
        return false;
      }
      return content.trim().length > 0;
    } catch (error) {
      return false;
    }
  }

  /** 书源是否配置了搜索规则（searchUrl + ruleSearch.bookList 非空）。 */
  private sourceSupportsSearch(sourceJson: string): boolean {
    const rec: Record<string, Object> | null = fqParseObject(sourceJson);
    if (rec === null) {
      return false;
    }
    const search: Record<string, Object> | null = fqAsRecord(rec['ruleSearch']);
    if (search === null) {
      return false;
    }
    return fqStr(rec, 'searchUrl').trim().length > 0
      && fqStr(search, 'bookList').trim().length > 0;
  }

  /** 调试搜索关键词：优先书源自带的 ruleSearch.checkKeyWord，未配置用默认词。 */
  private debugKeywordOf(sourceJson: string): string {
    const rec: Record<string, Object> | null = fqParseObject(sourceJson);
    if (rec !== null) {
      const search: Record<string, Object> | null = fqAsRecord(rec['ruleSearch']);
      if (search !== null) {
        const key: string = fqStr(search, 'checkKeyWord').trim();
        if (key.length > 0) {
          return key;
        }
      }
    }
    return FQ_LEGADO_DEBUG_KEYWORD;
  }

  /** 单源结果即时落盘：通过 → 绿点（移出失败清单）；失败 → 红点（移出通过清单）。 */
  private recordDebugResult(sourceUrl: string, passed: boolean): void {
    let changed: boolean = false;
    // 先清理与本次结果相反的清单（通过/失败互斥）
    const opposite: string[] = passed ? this.debugFailed : this.debugPassed;
    const oppositeIndex: number = opposite.indexOf(sourceUrl);
    if (oppositeIndex >= 0) {
      const nextOpposite: string[] = opposite.slice();
      nextOpposite.splice(oppositeIndex, 1);
      if (passed) {
        this.debugFailed = nextOpposite;
        this.debugFailedLookup.delete(sourceUrl);
      } else {
        this.debugPassed = nextOpposite;
        this.debugPassedLookup.delete(sourceUrl);
      }
      changed = true;
    }
    const own: string[] = passed ? this.debugPassed : this.debugFailed;
    if (own.indexOf(sourceUrl) < 0) {
      if (passed) {
        this.debugPassed = this.debugPassed.concat(sourceUrl);
        this.debugPassedLookup.add(sourceUrl);
      } else {
        this.debugFailed = this.debugFailed.concat(sourceUrl);
        this.debugFailedLookup.add(sourceUrl);
      }
      changed = true;
    }
    if (changed) {
      this.saveDebugPrefs();
    }
  }

  /** 调试通过/失败清单落盘（fq_legado_prefs debugPassed / debugFailed 键，JSON 数组串）。 */
  private saveDebugPrefs(): void {
    const pref: preferences.Preferences | null = this.sortPref;
    if (pref === null) {
      return;
    }
    try {
      pref.putSync(FQ_LEGADO_PREF_DEBUG_PASSED, JSON.stringify(this.debugPassed));
      pref.putSync(FQ_LEGADO_PREF_DEBUG_FAILED, JSON.stringify(this.debugFailed));
      pref.flush().catch((_error: BusinessError): void => {
        // 落盘失败不阻断
      });
    } catch (error) {
      // 忽略写入失败
    }
  }

  /** 批量导出勾选的书源（Legado 书源数组 JSON，Download/<包名>/书源/）。 */
  /** 勾选书源的 JSON 串列表（无有效条目返回空数组）。 */
  private selectedSourceJsons(): string[] {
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
    return jsons;
  }

  /** 全部书源 JSON 串列表。 */
  private allSourceJsons(): string[] {
    const jsons: string[] = [];
    for (const entry of this.sources) {
      jsons.push(entry.sourceJson);
    }
    return jsons;
  }

  /** 勾选书源的导出 JSON 文本（无有效条目返回空串，与全部导出同格式）。 */
  private selectedSourcesText(): string {
    const jsons: string[] = this.selectedSourceJsons();
    return jsons.length > 0 ? `[${jsons.join(',\n')}]` : '';
  }

  private async batchExportSelected(): Promise<void> {
    if (this.selectedUrls.length === 0) {
      this.getUIContext().getPromptAction()
        .showToast({ message: '请先勾选要导出的书源', duration: 1500 });
      return;
    }
    const text: string = this.selectedSourcesText();
    if (text.length === 0) {
      this.getUIContext().getPromptAction()
        .showToast({ message: '所选书源已失效，请刷新后重试', duration: 1500 });
      return;
    }
    try {
      await fqExportTextFileSubdir(getContext(this), '书源',
        `fqhouse-legado-sources-${Date.now()}.json`, text);
      this.getUIContext().getPromptAction().showToast({
        message: `已导出 ${this.selectedUrls.length} 个书源`,
        duration: 1500,
      });
    } catch (error) {
      this.getUIContext().getPromptAction()
        .showToast({ message: '导出失败，请重试', duration: 2000 });
    }
  }

  /** 批量分享勾选的书源：优先分享「打开即导入」的链接；体积超限回退文件分享。 */
  private async batchShareSelected(): Promise<void> {
    if (this.selectedUrls.length === 0) {
      this.getUIContext().getPromptAction()
        .showToast({ message: '请先勾选要分享的书源', duration: 1500 });
      return;
    }
    const jsons: string[] = this.selectedSourceJsons();
    if (jsons.length === 0) {
      this.getUIContext().getPromptAction()
        .showToast({ message: '所选书源已失效，请刷新后重试', duration: 1500 });
      return;
    }
    const sent: number = FqShareKit.shareLegadoSources(jsons);
    if (sent > 0) {
      if (sent < jsons.length) {
        this.getUIContext().getPromptAction().showToast({
          message: `书源体积较大，已分享前 ${sent} 个（对方打开链接自动导入）`,
          duration: 2200,
        });
      }
      return;
    }
    this.shareSourcesAsFile(jsons);
  }

  /** 全部书源分享：优先链接（打开即导入），体积超限回退文件分享。 */
  private async shareAllSources(): Promise<void> {
    if (this.sources.length === 0) {
      this.getUIContext().getPromptAction().showToast({ message: '暂无书源可分享', duration: 1500 });
      return;
    }
    const jsons: string[] = this.allSourceJsons();
    const sent: number = FqShareKit.shareLegadoSources(jsons);
    if (sent > 0) {
      if (sent < jsons.length) {
        this.getUIContext().getPromptAction().showToast({
          message: `书源体积较大，已分享前 ${sent} 个（对方打开链接自动导入）`,
          duration: 2200,
        });
      }
      return;
    }
    this.shareSourcesAsFile(jsons);
  }

  /** 回退方案：链接体积超限时导出 JSON 文件分享（对方需手动导入）。 */
  private async shareSourcesAsFile(jsons: string[]): Promise<void> {
    if (jsons.length === 0) {
      return;
    }
    try {
      const path: string = await fqExportTextFileSubdir(getContext(this), '书源',
        `fqhouse-legado-sources-${Date.now()}.json`, `[${jsons.join(',\n')}]`);
      const ok: boolean = FqShareKit.shareExportFile(path,
        `Legado 书源·${jsons.length} 个.json`, '番茄之家·Legado 书源（可在书源页导入）');
      this.getUIContext().getPromptAction().showToast({
        message: ok ? '书源体积较大，已改为文件分享（对方在书源页导入）' : '分享失败，请重试',
        duration: 2200,
      });
    } catch (error) {
      this.getUIContext().getPromptAction()
        .showToast({ message: '分享失败，请重试', duration: 2000 });
    }
  }

  /** 全部书源导出 JSON 文本（与批量导出同格式）。 */
  private allSourcesExportText(): string {
    const jsons: string[] = [];
    for (const entry of this.sources) {
      jsons.push(entry.sourceJson);
    }
    return `[${jsons.join(',\n')}]`;
  }

  /** 更多菜单·导出全部：写入 Download/<包名>/书源/ 并提示。 */
  private async exportAllSources(): Promise<void> {
    if (this.sources.length === 0) {
      this.getUIContext().getPromptAction().showToast({ message: '暂无书源可导出', duration: 1500 });
      return;
    }
    try {
      await fqExportTextFileSubdir(getContext(this), '书源',
        `fqhouse-legado-sources-all-${Date.now()}.json`, this.allSourcesExportText());
      this.getUIContext().getPromptAction().showToast({
        message: `已导出 ${this.sources.length} 个书源到「书源」文件夹`,
        duration: 1500,
      });
    } catch (error) {
      this.getUIContext().getPromptAction().showToast({ message: '导出失败，请重试', duration: 2000 });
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

  /** 更多菜单（右上角更多按钮，对齐书架页模式）：排序方式 + 分组操作 + 清空书源。 */
  private openMoreMenu(): void {
    const items: FqMenuItem[] = [];

    // 排序方式：级联二级菜单（8 档，当前项打勾）
    const sortItem: FqMenuItem = new FqMenuItem();
    sortItem.label = '排序方式';
    sortItem.subItems = this.buildSortSubItems();
    items.push(sortItem);

    // 分组操作：添加分组 / 分组排序 / 重命名分组 / 删除分组
    const groupOpItem: FqMenuItem = new FqMenuItem();
    groupOpItem.label = '分组操作';
    groupOpItem.subItems = this.buildGroupOpSubItems();
    items.push(groupOpItem);

    const debugItem: FqMenuItem = new FqMenuItem();
    debugItem.icon = $r('sys.symbol.checkmark_circle');
    debugItem.label = '调试书源';
    debugItem.onAction = (): void => {
      this.debugSources(this.sources);
    };
    items.push(debugItem);

    const exportAllItem: FqMenuItem = new FqMenuItem();
    exportAllItem.icon = $r('sys.symbol.download');
    exportAllItem.label = '导出书源';
    exportAllItem.onAction = (): void => {
      this.exportAllSources();
    };
    items.push(exportAllItem);
    const shareAllItem: FqMenuItem = new FqMenuItem();
    shareAllItem.icon = $r('sys.symbol.share');
    shareAllItem.label = '分享书源';
    shareAllItem.onAction = (): void => {
      this.shareAllSources();
    };
    items.push(shareAllItem);
    const clearItem: FqMenuItem = new FqMenuItem();
    clearItem.icon = $r('sys.symbol.trash');
    clearItem.label = '清空书源';
    clearItem.onAction = (): void => {
      FqMenu.dismiss();
      this.confirmClearAllSources();
    };
    items.push(clearItem);

    FqMenu.open(this.getUIContext(), LEGADO_MORE_TITLE_ANCHOR_ID, items);
  }

  /** 排序方式二级菜单（8 档，当前项打勾）。 */
  private buildSortSubItems(): FqMenuItem[] {
    const labels: string[] =
      ['名称（正序）', '名称（倒序）', '分组（正序）', '分组（倒序）', '启用优先', '停用优先',
        '调试连通优先', '调试失败优先'];
    const subItems: FqMenuItem[] = [];
    for (let mode: number = 0; mode < labels.length; mode++) {
      const sub: FqMenuItem = new FqMenuItem();
      sub.label = labels[mode];
      sub.endIcon = this.sortMode === mode ? $r('sys.symbol.checkmark') : '';
      sub.onAction = (): void => {
        FqMenu.dismiss();
        this.setSortMode(mode);
      };
      subItems.push(sub);
    }
    return subItems;
  }



  /** 切换排序方式（fq_legado_prefs 持久化；重建列表并回顶）。 */
  private setSortMode(mode: number): void {
    if (this.sortMode === mode) {
      return;
    }
    this.sortMode = mode;
    this.refreshDisplayed();
    this.scroller.scrollToIndex(0, false);
    const pref: preferences.Preferences | null = this.sortPref;
    if (pref !== null) {
      try {
        pref.putSync(FQ_LEGADO_PREF_SORT, mode);
        pref.flush().catch((_error: BusinessError): void => {
          // 落盘失败不阻断
        });
      } catch (error) {
        // 忽略写入失败
      }
    }
  }

  /** 按排序方式比较两书源（sortMode 分发；次级键恒为名称正序保证稳定）。 */
  private compareBySortMode(a: FqLegadoSourceEntry, b: FqLegadoSourceEntry): number {
    switch (this.sortMode) {
      case 1:
        return fqLegadoCompareEntry(b, a);
      case 2:
        return this.compareByGroup(a, b, false);
      case 3:
        return this.compareByGroup(a, b, true);
      case 4:
        return this.compareByEnabled(a, b, true);
      case 5:
        return this.compareByEnabled(a, b, false);
      case 6:
        return this.compareByDebug(a, b, true);
      case 7:
        return this.compareByDebug(a, b, false);
      default:
        return fqLegadoCompareEntry(a, b);
    }
  }

  /** 调试状态比较：调试通过/未通过分组在前，次级键名称正序。 */
  private compareByDebug(a: FqLegadoSourceEntry, b: FqLegadoSourceEntry,
    passedFirst: boolean): number {
    const pa: boolean = this.isSourceDebugPassed(a.sourceUrl);
    const pb: boolean = this.isSourceDebugPassed(b.sourceUrl);
    if (pa !== pb) {
      const aFirst: boolean = passedFirst ? pa : !pa;
      return aFirst ? -1 : 1;
    }
    return fqLegadoCompareEntry(a, b);
  }

  /** 分组比较：空分组排最后，次级键名称正序。 */
  private compareByGroup(a: FqLegadoSourceEntry, b: FqLegadoSourceEntry, desc: boolean): number {
    const ga: string = a.group.trim().toLowerCase();
    const gb: string = b.group.trim().toLowerCase();
    const emptyA: number = ga.length === 0 ? 1 : 0;
    const emptyB: number = gb.length === 0 ? 1 : 0;
    if (emptyA !== emptyB) {
      return emptyA - emptyB;
    }
    if (ga !== gb) {
      if (desc) {
        return gb < ga ? -1 : 1;
      }
      return ga < gb ? -1 : 1;
    }
    return fqLegadoCompareEntry(a, b);
  }

  /** 启停比较：目标态在前，次级键名称正序。 */
  private compareByEnabled(a: FqLegadoSourceEntry, b: FqLegadoSourceEntry,
    enabledFirst: boolean): number {
    if (a.enabled !== b.enabled) {
      const aFirst: boolean = enabledFirst ? a.enabled : !a.enabled;
      return aFirst ? -1 : 1;
    }
    return fqLegadoCompareEntry(a, b);
  }

  /** 分组操作二级菜单：添加分组 / 分组排序 / 重命名分组 / 删除分组
   *  （后三项需已有分组，无分组时仅可添加）。 */
  private buildGroupOpSubItems(): FqMenuItem[] {
    const subItems: FqMenuItem[] = [];
    const addSub: FqMenuItem = new FqMenuItem();
    addSub.label = '添加分组';
    addSub.onAction = (): void => {
      FqMenu.dismiss();
      this.addGroup();
    };
    subItems.push(addSub);
    if (this.allGroups.length === 0) {
      return subItems;
    }
    const sortSub: FqMenuItem = new FqMenuItem();
    sortSub.label = '分组排序';
    sortSub.onAction = (): void => {
      FqMenu.dismiss();
      this.openGroupSortSheet();
    };
    subItems.push(sortSub);
    const renameSub: FqMenuItem = new FqMenuItem();
    renameSub.label = '重命名分组';
    renameSub.onAction = (): void => {
      FqMenu.dismiss();
      this.pickGroupToRename();
    };
    subItems.push(renameSub);
    const removeSub: FqMenuItem = new FqMenuItem();
    removeSub.label = '删除分组';
    removeSub.subItems = this.buildGroupRemoveSubItems();
    subItems.push(removeSub);
    return subItems;
  }

  /** 「删除分组」二级菜单：多选删除（勾选 + 全选）/ 全部删除。 */
  private buildGroupRemoveSubItems(): FqMenuItem[] {
    const subItems: FqMenuItem[] = [];
    const multiRemoveSub: FqMenuItem = new FqMenuItem();
    multiRemoveSub.label = '多选删除';
    multiRemoveSub.onAction = (): void => {
      FqMenu.dismiss();
      this.openGroupRemoveSheet();
    };
    subItems.push(multiRemoveSub);
    const removeAllSub: FqMenuItem = new FqMenuItem();
    removeAllSub.label = '全部删除';
    removeAllSub.onAction = (): void => {
      FqMenu.dismiss();
      this.confirmRemoveAllGroups();
    };
    subItems.push(removeAllSub);
    return subItems;
  }

  /** 添加分组（输入名称入用户分组清单；分组条立即可见，批量「转移分组」可归源）。 */
  private addGroup(): void {
    DialogManager.InputShelfGroupName('添加分组', '',
      (name: string, _locked: boolean): void => {
        const group: string = name.trim();
        if (group.length === 0 || this.allGroups.indexOf(group) >= 0) {
          if (group.length > 0) {
            this.getUIContext().getPromptAction()
              .showToast({ message: '分组已存在', duration: 1500 });
          }
          return;
        }
        this.savedGroups.push(group);
        this.saveGroupsPref();
        this.rebuildGroups();
        this.getUIContext().getPromptAction().showToast({
          message: `已添加分组「${group}」`,
          duration: 1500,
        });
      });
  }

  /** 打开「分组排序」sheet（进入即把当前分组条顺序快照进用户分组清单，
   *  上移/下移实时生效并持久化；恢复字母排序回退源分组字母序）。 */
  private openGroupSortSheet(): void {
    if (this.allGroups.length === 0) {
      this.getUIContext().getPromptAction()
        .showToast({ message: '暂无可排序的分组', duration: 1500 });
      return;
    }
    if (this.savedGroups.length !== this.allGroups.length) {
      this.savedGroups = this.allGroups.slice();
      this.saveGroupsPref();
    }
    this.groupSortSheetVisible = true;
  }

  /** 分组排序行上移/下移（越界忽略；清单序持久化并实时刷新分组条）。 */
  private moveGroupAt(index: number, delta: number): void {
    const target: number = index + delta;
    if (index < 0 || index >= this.savedGroups.length
      || target < 0 || target >= this.savedGroups.length) {
      return;
    }
    const tmp: string = this.savedGroups[index];
    this.savedGroups[index] = this.savedGroups[target];
    this.savedGroups[target] = tmp;
    this.saveGroupsPref();
    this.rebuildGroups();
  }

  /** 排序行跳转：弹「跳转排序」弹窗直接输入目标序号，确认后移到目标位
   *  （对齐书架页分组管理排序行的 arrow_left_arrow_right 跳转）。 */
  private openGroupJump(index: number): void {
    DialogManager.InputSortJump(index, this.savedGroups.length, (target: number): void => {
      this.moveGroupTo(index, target);
    });
  }

  /** 分组清单条目从 from 移到 to（0 基索引，即时落盘并刷新分组条）。 */
  private moveGroupTo(from: number, to: number): void {
    if (from === to || from < 0 || from >= this.savedGroups.length
      || to < 0 || to >= this.savedGroups.length) {
      return;
    }
    const next: string[] = this.savedGroups.slice();
    const item: string = next.splice(from, 1)[0];
    next.splice(to, 0, item);
    this.savedGroups = next;
    this.saveGroupsPref();
    this.rebuildGroups();
    this.getUIContext().getPromptAction().showToast({
      message: `已移动到第 ${to + 1} 位`,
      duration: 1500,
    });
  }

  /** 恢复字母排序（清空用户清单回退源分组字母序，sheet 内立即刷新）。 */
  private resetGroupSort(): void {
    this.savedGroups = [];
    this.rebuildGroups();
    this.savedGroups = this.allGroups.slice();
    this.saveGroupsPref();
    this.rebuildGroups();
  }

  /** 用户分组清单落盘（fq_legado_prefs groups 键，JSON 数组串）。 */
  private saveGroupsPref(): void {
    const pref: preferences.Preferences | null = this.sortPref;
    if (pref === null) {
      return;
    }
    try {
      pref.putSync(FQ_LEGADO_PREF_GROUPS, JSON.stringify(this.savedGroups));
      pref.flush().catch((_error: BusinessError): void => {
        // 落盘失败不阻断
      });
    } catch (error) {
      // 忽略写入失败
    }
  }

  /** 选分组重命名（分组弹窗选组 → 分组命名弹窗输入新名；空名/同名不动作）。
   *  用户分组清单同步改名（空分组无源可改，仅清单改名）。 */
  private pickGroupToRename(): void {
    DialogManager.ShowLegadoSourceGroups(this.allGroups, '', '',
      (group: string): void => {
        DialogManager.InputShelfGroupName('重命名分组', group,
          (name: string, _locked: boolean): void => {
            const target: string = name.trim();
            if (target.length === 0 || target === group) {
              return;
            }
            const savedIndex: number = this.savedGroups.indexOf(group);
            if (savedIndex >= 0) {
              this.savedGroups[savedIndex] = target;
              this.saveGroupsPref();
            }
            fqLegadoSources().renameGroupToken(group, target);
            // 分组条即时刷新（空分组无源时不会触发版本总线）
            this.rebuildGroups();
            this.getUIContext().getPromptAction().showToast({
              message: `已重命名分组「${group}」为「${target}」`,
              duration: 1500,
            });
          });
      });
  }

  /** 打开「多选删除分组」sheet（进入清空勾选；无分组时提示）。 */
  private openGroupRemoveSheet(): void {
    if (this.allGroups.length === 0) {
      this.getUIContext().getPromptAction()
        .showToast({ message: '暂无可删除的分组', duration: 1500 });
      return;
    }
    this.groupRemoveIds = [];
    this.groupRemoveSheetVisible = true;
  }

  /** 分组是否已勾选（多选删除 sheet）。 */
  private isGroupRemoveChecked(group: string): boolean {
    return this.groupRemoveIds.indexOf(group) >= 0;
  }

  /** 勾选/取消勾选分组（多选删除 sheet）。 */
  private toggleGroupRemoveChecked(group: string): void {
    const index: number = this.groupRemoveIds.indexOf(group);
    if (index >= 0) {
      this.groupRemoveIds.splice(index, 1);
    } else {
      this.groupRemoveIds.push(group);
    }
  }

  /** 是否已全选（多选删除 sheet）。 */
  private allGroupRemoveSelected(): boolean {
    return this.allGroups.length > 0 && this.groupRemoveIds.length === this.allGroups.length;
  }

  /** 全选/取消全选（多选删除 sheet）。 */
  private toggleSelectAllGroupRemove(): void {
    if (this.allGroupRemoveSelected()) {
      this.groupRemoveIds = [];
      return;
    }
    this.groupRemoveIds = this.allGroups.slice();
  }

  /** 确认删除勾选的分组（先关 sheet 再弹确认，避免弹层叠加）。 */
  private confirmRemoveSelectedGroups(): void {
    const targets: string[] = this.groupRemoveIds.slice();
    if (targets.length === 0) {
      this.getUIContext().getPromptAction()
        .showToast({ message: '请先勾选要删除的分组', duration: 1500 });
      return;
    }
    this.groupRemoveSheetVisible = false;
    DialogManager.ShowConfirm('删除分组',
      `确定删除选中的 ${targets.length} 个分组？分组内书源将移出该分组，书源本身保留。`,
      '删除', (): void => {
        this.removeGroupTargets(targets);
      });
  }

  /** 全部删除确认（一次清空所有分组）。 */
  private confirmRemoveAllGroups(): void {
    if (this.allGroups.length === 0) {
      this.getUIContext().getPromptAction()
        .showToast({ message: '暂无可删除的分组', duration: 1500 });
      return;
    }
    const targets: string[] = this.allGroups.slice();
    DialogManager.ShowConfirm('删除全部分组',
      `确定删除全部 ${targets.length} 个分组？分组内书源将移出该分组，书源本身保留。`,
      '全部删除', (): void => {
        this.removeGroupTargets(targets);
      });
  }

  /** 批量删除分组：用户分组清单同步移除 + 从所有书源分组中移除（书源保留）。 */
  private removeGroupTargets(targets: string[]): void {
    let removed: number = 0;
    for (const group of targets) {
      const savedIndex: number = this.savedGroups.indexOf(group);
      if (savedIndex >= 0) {
        this.savedGroups.splice(savedIndex, 1);
        this.saveGroupsPref();
      }
      const changed: number = fqLegadoSources().removeGroupToken(group);
      if (changed > 0 || savedIndex >= 0) {
        removed++;
      }
    }
    this.groupRemoveIds = [];
    this.refresh();
    this.getUIContext().getPromptAction().showToast({
      message: removed > 0 ? `已删除 ${removed} 个分组` : '分组未变化',
      duration: 1500,
    });
  }

  /** 清空全部书源（确认弹窗；批量态同步退出，版本总线自动刷新列表）。 */
  private confirmClearAllSources(): void {
    if (this.sources.length === 0) {
      this.getUIContext().getPromptAction()
        .showToast({ message: '暂无可清空的书源', duration: 1500 });
      return;
    }
    const count: number = this.sources.length;
    DialogManager.ShowConfirm('清空书源', `确定清空全部 ${count} 个书源？删除后不可恢复。`,
      '清空', (): void => {
        const urls: string[] = this.sources.map(
          (entry: FqLegadoSourceEntry): string => entry.sourceUrl);
        fqLegadoSources().removeMany(urls);
        if (this.batchMode) {
          this.exitBatchMode();
        }
        this.getUIContext().getPromptAction().showToast({
          message: `已清空 ${count} 个书源`,
          duration: 1000,
        });
      });
  }

  /** 「分组排序」半模态（CommonSheet 壳：序号 + 分组名 + 上移/下移/跳转，
   *  标题栏右上角「恢复」重置字母排序；行样式对齐书架页分组管理 sheet）。 */
  @Builder
  private GroupSortSheetBuilder() {
    CommonSheet({
      sheetTitle: '分组排序',
      sheetSubtitle: '上移/下移/跳转调整分组在分组条中的顺序',
      showReset: true,
      resetClick: (): void => {
        this.resetGroupSort();
      },
    }) {
      List() {
        ForEach(this.savedGroups, (group: string, index: number) => {
          ListItem() {
            Row({ space: 12 }) {
              Text((index + 1).toString())
                .fontSize(13)
                .fontColor($r('sys.color.font_tertiary'))
                .width(20)
                .textAlign(TextAlign.Center)
              Text(group)
                .fontSize(15)
                .fontColor($r('sys.color.font_primary'))
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
                .layoutWeight(1)
              SymbolGlyph($r('sys.symbol.chevron_up'))
                .fontSize(14)
                .fontColor([$r('sys.color.icon_secondary')])
                .onClick(() => {
                  this.moveGroupAt(index, -1);
                })
              SymbolGlyph($r('sys.symbol.chevron_down'))
                .fontSize(14)
                .fontColor([$r('sys.color.icon_secondary')])
                .onClick(() => {
                  this.moveGroupAt(index, 1);
                })
              SymbolGlyph($r('sys.symbol.arrow_left_arrow_right'))
                .fontSize(14)
                .fontColor([$r('sys.color.icon_secondary')])
                .onClick(() => {
                  this.openGroupJump(index);
                })
            }
            .width('100%')
            .height(52)
            .padding({ left: 20, right: 20 })
          }
        }, (group: string, index: number): string => group + '_' + index.toString())
      }
      .width('100%')
      .height('100%')
      .scrollBar(BarState.Off)
      .divider({
        strokeWidth: 0.6,
        color: $r('sys.color.comp_divider'),
        startMargin: 20,
        endMargin: 20
      })
      .contentEndOffset(appState.bottomRect + 12)
    }
  }

  /** 「多选删除分组」半模态（勾选分组 + 全选/取消全选 + 底部批量删除）。 */
  @Builder
  private GroupRemoveSheetBuilder() {
    CommonSheet({
      sheetTitle: '删除分组',
      sheetSubtitle: '分组内书源会移出该分组，书源本身保留',
      showClose: true,
      closeClick: (): void => {
        this.groupRemoveSheetVisible = false;
      },
    }) {
      Column() {
        Row() {
          Text(`已选 ${this.groupRemoveIds.length} 个分组`)
            .fontSize(13)
            .fontColor($r('sys.color.font_secondary'))
            .layoutWeight(1)
          Button(this.allGroupRemoveSelected() ? '取消全选' : '全选', { type: ButtonType.Capsule })
            .fontSize(13)
            .fontColor(appState.accentColor)
            .backgroundColor(Color.Transparent)
            .height(32)
            .padding({ left: 12, right: 12 })
            .onClick((): void => {
              this.toggleSelectAllGroupRemove();
            })
        }
        .width('100%')
        .height(48)
        .padding({ left: 20, right: 10 })

        Grid() {
          ForEach(this.allGroups, (group: string) => {
            GridItem() {
              Text(group)
                .fontSize(13)
                .fontWeight(this.isGroupRemoveChecked(group) ? 600 : 400)
                .fontColor(this.isGroupRemoveChecked(group)
                  ? appState.accentColor : $r('sys.color.font_primary'))
                .textAlign(TextAlign.Center)
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
                .width('100%')
                .constraintSize({ minHeight: 34 })
                .padding({ left: 4, right: 4, top: 8, bottom: 8 })
                .borderRadius(10)
                .backgroundColor(this.isGroupRemoveChecked(group)
                  ? FqColorUtils.withOpacity(appState.accentColor, 0.18)
                  : $r('sys.color.comp_background_tertiary'))
                .onClick((): void => {
                  this.toggleGroupRemoveChecked(group);
                })
            }
          }, (group: string): string => group + '_' + (this.isGroupRemoveChecked(group) ? '1' : '0'))
        }
        .columnsTemplate('1fr 1fr 1fr')
        .width('100%')
        .layoutWeight(1)
        .columnsGap(10)
        .rowsGap(10)
        .scrollBar(BarState.Off)
        .edgeEffect(EdgeEffect.Spring)
        .padding({ left: 16, right: 16, top: 4, bottom: 4 })

        Button(this.groupRemoveIds.length > 0
          ? `删除所选分组（${this.groupRemoveIds.length}）` : '删除所选分组',
          { type: ButtonType.Capsule })
          .fontSize(15)
          .fontWeight(FontWeight.Medium)
          .fontColor(Color.White)
          .backgroundColor(appState.accentColor)
          .width('calc(100% - 40vp)')
          .height(44)
          .margin({ top: 8, bottom: appState.bottomRect + 12 })
          .onClick((): void => {
            this.confirmRemoveSelectedGroups();
          })
      }
      .width('100%')
      .height('100%')
    }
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

  /** 长按书源：登录 / 启停 / 编辑书源 / 查看 JSON / 删除菜单。
   *  仅声明了 loginUrl 的源才显示登录项——不是每个源都有网页登录。 */
  private openSourceMenu(entry: FqLegadoSourceEntry): void {
    const items: FqMenuItem[] = [];
    const loginUrl: string = this.sourceLoginUrl(entry);
    if (loginUrl.length > 0) {
      const loggedIn: boolean = FqLegadoLogin.hasCookie(entry.sourceUrl);
      const loginItem: FqMenuItem = new FqMenuItem();
      loginItem.label = loggedIn ? '退出登录' : '登录';
      loginItem.icon = $r('sys.symbol.person_fill');
      loginItem.onAction = (): void => {
        this.openSourceLogin(entry, loginUrl);
      };
      items.push(loginItem);
    }
    const editItem: FqMenuItem = new FqMenuItem();
    editItem.label = '编辑书源';
    editItem.icon = $r('sys.symbol.gearshape');
    editItem.onAction = (): void => {
      this.openEditSource(entry);
    };
    items.push(editItem);
    const jsonItem: FqMenuItem = new FqMenuItem();
    jsonItem.label = '查看 JSON';
    jsonItem.icon = $r('sys.symbol.doc_text');
    jsonItem.onAction = (): void => {
      this.openJsonSheet(entry);
    };
    items.push(jsonItem);
    const shareItem: FqMenuItem = new FqMenuItem();
    shareItem.label = '分享';
    shareItem.icon = $r('sys.symbol.share');
    shareItem.onAction = (): void => {
      this.shareSingleSource(entry);
    };
    items.push(shareItem);
    const exportItem: FqMenuItem = new FqMenuItem();
    exportItem.label = '导出';
    exportItem.icon = $r('sys.symbol.download');
    exportItem.onAction = (): void => {
      this.exportSingleSource(entry);
    };
    items.push(exportItem);
    const debugItem: FqMenuItem = new FqMenuItem();
    debugItem.label = '调试书源';
    debugItem.icon = $r('sys.symbol.checkmark_circle');
    debugItem.onAction = (): void => {
      this.debugSources([entry]);
    };
    items.push(debugItem);
    const deleteItem: FqMenuItem = new FqMenuItem();
    deleteItem.label = '删除';
    deleteItem.icon = $r('sys.symbol.trash');
    deleteItem.onAction = (): void => {
      this.confirmDeleteSource(entry);
    };
    items.push(deleteItem);
    FqMenu.open(this.getUIContext(), `legado_row_${entry.sourceUrl}`, items);
  }

  /** 长按菜单·分享单个书源：优先链接（对方打开自动导入），体积超限回退文件分享。 */
  private shareSingleSource(entry: FqLegadoSourceEntry): void {
    const sent: number = FqShareKit.shareLegadoSources([entry.sourceJson]);
    if (sent > 0) {
      return;
    }
    this.shareSourcesAsFile([entry.sourceJson]);
  }

  /** 长按菜单·导出单个书源：写入 Download/<包名>/书源/。 */
  private async exportSingleSource(entry: FqLegadoSourceEntry): Promise<void> {
    const baseName: string = entry.name.trim().length > 0 ? entry.name.trim() : entry.sourceUrl;
    try {
      await fqExportTextFileSubdir(getContext(this), '书源',
        `${baseName}-${Date.now()}.json`, entry.sourceJson);
      this.getUIContext().getPromptAction().showToast({
        message: `已导出「${baseName}」`,
        duration: 1500,
      });
    } catch (error) {
      this.getUIContext().getPromptAction()
        .showToast({ message: '导出失败，请重试', duration: 2000 });
    }
  }

  /** 打开可视化编辑 sheet（长按书源菜单）。 */
  private openEditSource(entry: FqLegadoSourceEntry): void {
    this.editSourceUrl = entry.sourceUrl;
    this.editSourceJson = entry.sourceJson;
    this.editSheetVisible = true;
  }

  /** 编辑 sheet 内容（独立组件：view/sheet/FqLegadoSourceEditSheet）。 */
  @Builder
  private EditSheetHost() {
    FqLegadoSourceEditSheet({
      sourceJson: this.editSourceJson,
      onSave: (json: string): void => {
        this.saveEditedSource(json);
      },
      onCancel: (): void => {
        this.editSheetVisible = false;
      },
    })
  }

  /** 保存编辑：回写书源 JSON（名称/分组同步），重建列表并提示。 */
  private saveEditedSource(json: string): void {
    const ok: boolean = fqLegadoSources().updateJson(this.editSourceUrl, json);
    this.editSheetVisible = false;
    if (ok) {
      this.refresh();
      this.getUIContext().getPromptAction().showToast({ message: '书源已保存', duration: 1500 });
    } else {
      this.getUIContext().getPromptAction().showToast({ message: '保存失败，书源 JSON 无效', duration: 1800 });
    }
  }

  /** 长按菜单登录：已登录则退出，未登录进入应用内登录页。 */
  private openSourceLogin(entry: FqLegadoSourceEntry, loginUrl: string): void {
    if (FqLegadoLogin.hasCookie(entry.sourceUrl)) {
      DialogManager.ShowConfirm('退出登录',
        `确定清除「${entry.name}」的登录信息？清除后该书源需要重新登录。`, '退出登录', (): void => {
          FqLegadoLogin.clearCookie(entry.sourceUrl);
          this.getUIContext().getPromptAction()
            .showToast({ message: '已退出登录', duration: 1200 });
        });
      return;
    }
    LegadoLoginParams.loginUrl = loginUrl;
    LegadoLoginParams.sourceUrl = entry.sourceUrl;
    LegadoLoginParams.sourceName = entry.name;
    LegadoLoginParams.userAgent = this.sourceUserAgent(entry);
    NavPathUtils.push(ROUTE_LEGADO_LOGIN);
  }

  /** 书源声明的登录页地址（`loginUrl`；未声明返回空 = 不支持网页登录）。 */
  private sourceLoginUrl(entry: FqLegadoSourceEntry): string {
    const rec: Record<string, Object> | null = fqParseObject(entry.sourceJson);
    return rec !== null ? fqStr(rec, 'loginUrl').trim() : '';
  }

  /** 书源 header 中的 UA（登录页沿用，避免部分站点拦截 WebView 默认 UA）。 */
  private sourceUserAgent(entry: FqLegadoSourceEntry): string {
    const rec: Record<string, Object> | null = fqParseObject(entry.sourceJson);
    if (rec === null) {
      return '';
    }
    const headerText: string = fqStr(rec, 'header').trim();
    if (headerText.length === 0) {
      return '';
    }
    const header: Record<string, Object> | null = fqParseObject(headerText);
    if (header === null) {
      return '';
    }
    const ua: string = fqStr(header, 'User-Agent').trim();
    return ua.length > 0 ? ua : fqStr(header, 'user-agent').trim();
  }

  /** 启停书源。 */
  private toggleSource(entry: FqLegadoSourceEntry, enabled: boolean): void {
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
      FQ_LEGADO_PASTE_MAX_CHARS, (text: string, _name: string): void => {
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
