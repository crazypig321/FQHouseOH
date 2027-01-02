/**
 * 书架页（对齐 fqapp LibraryPage 形态，一级 Tab 页）：
 * 标题栏「书架/浏览历史」胶囊 + 添加/搜索/更多菜单；
 * 菜单承载预览方式（网格/双列/列表，两 tab 共享）+ 离线缓存 + 清空（按 tab 区分）；
 * LazyForEach 懒加载；长按进入多选（musicfreeOH 批量底栏样式）。
 * 批量多选以 appState.isBatchMode 为单一数据源（Index 返回手势退出多选、主 TabBar 显隐共享）。
 */

import { ROUTE_READER2, ROUTE_CACHE_MANAGE, ROUTE_DETAIL, DetailNavParams, fqPushBookOrDetail, ReaderNavParams } from '../model/FqNavModels';
import { fqDockAutoHide } from '../utils/FqDockAutoHide';
import { CommonNav, titleBarOf } from '../view/CommonNav';
import { CommonSearch } from '../view/CommonCom';
import { FqBatchBar, FqBatchBarAction } from '../view/FqBatchBar';
import { CommonSheet, FqSheetOptions } from '../view/sheet/CommonSheet';
import { FqGroupPickSheet } from '../view/sheet/FqGroupPickSheet';
import { FqMenu, FqMenuItem } from '../view/CommonMenu';
import { FqShelfStore, FqShelfItem } from '../core/FqShelfStore';
import { FqShelfGroupStore, FqShelfGroup } from '../core/FqShelfGroupStore';
import { FqGroupLockStore } from '../core/FqGroupLockStore';
import { FqGroupLock } from '../utils/FqGroupLock';
import { FqBrowseItem, FqBrowseStore } from '../core/FqBrowseStore';
import { FqReaderStore, FqReaderProgress } from '../core/FqReaderStore';
import { FqWatchedProgress, FqWatchedStore } from '../core/FqWatchedStore';
import { FqAudioHistory, FqListenRecord } from '../core/FqAudioHistory';
import { fqStoreBus, FqStoreBus } from '../core/FqStoreBus';
import { DialogManager } from '../utils/DialogUtils';
import { FqReadStatsStore } from '../core/FqReadStatsStore';
import { FqLocalBookStore } from '../core/FqLocalBookStore';
import { FqShareKit } from '../utils/share/FqShareKit';
import { FqBackend } from '../core/FqBackend';
import { FqMediaItem, FqSearchTab, fqKindLabel, fqKindToTab, FqBookDetail } from '../model/FqModels';
import { fqIsMainTabActive } from '../model/FqTabsModels';
import { FqShuqiBook, fqShuqiBookToDetail } from '../model/FqShuqiModels';
import { FqQimaoBook, fqQimaoBookToDetail } from '../model/FqQimaoModels';
import { FQ_DIRECT_READ_GLOBAL, FQ_DIRECT_READ_SHELF } from '../core/FqAppSettingsStore';
import { FqDetailCacheEntry, fqDetailCacheGet } from '../core/FqDetailCache';
import { FqSerialStatusStore } from '../core/FqSerialStatusStore';
import { FqShelfUpdateStore } from '../core/FqShelfUpdateStore';
import { fqLegadoShelf, fqIsLegadoShelfId, FqLegadoShelfRecord } from '../core/FqLegadoShelf';
import { fqLegadoSources } from '../core/FqLegadoSources';
import { fqLegadoSourceKind, fqLegadoCoverFromRaw, fqLegadoAbsoluteUrl } from '../model/FqLegadoModels';
import { FqMediaCard, fqSerialStatusLabel, fqSerialStatusColor } from '../view/FqMediaCard';
import { FqHoloBookshelf, FqShelfFxItem } from '../view/FqHoloShelf';
import { NavPathUtils } from '../utils/NavPathUtils';
import { appState, AppState } from '../entryability/AppState';
import { rowImmersiveModifier, stackImmersiveModifier } from '../utils/ModifierUtils';
import { shelfColumns, useSidebarLayout } from '../utils/BreakpointUtils';
import { HdsNavigationMenuItemOptions, TitleBarContentOptions } from '@kit.UIDesignKit';
import preferences from '@ohos.data.preferences';
import { BusinessError } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { FqColorUtils } from '../utils/FqColorUtils';
import { fqStableTopInset } from '../utils/FqImmersiveBar';

/** 书架页「更多」菜单锚点 id */
const SHELF_MORE_ANCHOR_ID: string = 'shelf_more_anchor';
/** 书架页搜索框焦点 id（须与 SearchBar 中 CommonSearch focusId 一致） */
const SHELF_SEARCH_FOCUS_ID: string = 'shelf_page_search';
/** 版式偏好存储。 */
const SHELF_PREF_NAME: string = 'fq_shelf_prefs';
const SHELF_PREF_LAYOUT: string = 'layout';
/** 书架排序偏好（0..7，见 sortMode）。 */
const SHELF_PREF_SORT: string = 'sort';
/** 书架筛选偏好：阅读状态（0=全部 1=未看完 2=已看完）。 */
const SHELF_PREF_FILTER_STATUS: string = 'filter_status';
/** 书架筛选偏好：连载状态（0=全部 1=连载中 2=已完结）。 */
const SHELF_PREF_FILTER_SERIAL: string = 'filter_serial';
/** 连载状态筛选项文案（下标即 filterSerial 值；状态由持久缓存/详情缓存/后台联网补全，见 serialStatusOf）。 */
const SHELF_FILTER_SERIAL_LABELS: string[] = ['全部', '连载中', '已完结', '停更'];
/** 书旗详情缓存虚拟 kind（对齐 DetailPage FQ_SHUQI_CACHE_KIND：raw id 防与番茄纯数字 bookId 撞号）。 */
const SHELF_SHUQI_CACHE_KIND: string = 'shuqi_book';
/** 七猫详情缓存虚拟 kind（对齐 DetailPage FQ_QIMAO_CACHE_KIND：raw id 防与番茄纯数字 bookId 撞号）。 */
const SHELF_QIMAO_CACHE_KIND: string = 'qimao_book';
/** 更新检测日志 tag。 */
const SHELF_LOG_TAG: string = 'FqShelfPage';

/** 两份分组快照内容是否一致（id/name/locked 全等）：用于避免 @Local 无变化重赋值触发重渲染。 */
function fqShelfGroupsEqual(a: FqShelfGroup[], b: FqShelfGroup[]): boolean {
  if (a.length !== b.length) {
    return false;
  }
  for (let i = 0; i < a.length; i++) {
    if (a[i].id !== b[i].id || a[i].name !== b[i].name || a[i].locked !== b[i].locked) {
      return false;
    }
  }
  return true;
}

/** 带签名的封面地址（fqnovelpic 的 x-expires 等）是否已过期/即将过期（60s 内）：
 *  过期后 CDN 返回 403，Image 加载失败只能显示占位图标，需重新拉详情换新签名地址。 */
function fqSignedCoverExpired(url: string): boolean {
  const marker: string = 'x-expires=';
  const idx: number = url.indexOf(marker);
  if (idx < 0) {
    return false;
  }
  let end: number = url.indexOf('&', idx);
  if (end < 0) {
    end = url.length;
  }
  const value: number = Number(url.substring(idx + marker.length, end));
  if (!isFinite(value) || value <= 0) {
    return false;
  }
  return value * 1000 <= Date.now() + 60000;
}
/** 书架筛选偏好：来源（0=全部 1=本地 2=在线）。 */
const SHELF_PREF_FILTER_SOURCE: string = 'filter_source';
/** 书架筛选偏好：类目（0=全部 1=小说 2=短剧 3=漫剧 4=漫画 5=听书）。 */
const SHELF_PREF_FILTER_KIND: string = 'filter_kind';
/** 类目筛选项文案（下标即 filterKind 值；小说 = 其余 kind 归小说，见 fqKindLabel）。 */
const SHELF_FILTER_KIND_LABELS: string[] = ['全部', '小说', '短剧', '漫剧', '漫画', '听书'];
/** 书架筛选偏好：分组（''=全部，其余分组 id）。 */
const SHELF_PREF_FILTER_GROUP: string = 'filter_group';
/** 分组标签行固定「未分组」哨兵 id（不属于分组库；仅作筛选值，不参与分组管理）。 */
const SHELF_FILTER_GROUP_UNGROUPED: string = '__ungrouped__';
/** 书架筛选 pill 锚点 id。 */
const SHELF_FILTER_ANCHOR_ID: string = 'shelf_filter_anchor';
/** 分组管理 sheet 内分组行菜单锚点 id 前缀。 */
const SHELF_GROUP_ROW_ANCHOR_PREFIX: string = 'shelf_group_row_';
/** 分组标签行长按菜单锚点 id 前缀（区别于管理 sheet 行锚点，避免重复 id）。 */
const SHELF_GROUP_TAG_ANCHOR_PREFIX: string = 'shelf_group_tag_';
/** 立体书架分组标题菜单按钮锚点前缀（点击菜单按钮定位）。 */
const SHELF_HOLO_HEADER_ANCHOR_PREFIX: string = 'shelf_holo_header_';
/** 分组标签行高度（标题栏避让与滚动补偿共用）。 */
const SHELF_GROUP_TAGS_HEIGHT: number = 36;
/** 分组管理 sheet 批量底栏高度（List contentEndOffset 避让用）。 */
const SHELF_GROUP_BATCH_BAR_HEIGHT: number = 130;
/** 胶囊行高：margin 4 + 滑块 30 + margin 10（插槽声明高必须与实际内容一致）。 */
const SHELF_CAPSULE_ROW_HEIGHT: number = 44;
/** 搜索行高：CommonSearch（Search 默认高 40）+ 底部留白 10。 */
const SHELF_SEARCH_ROW_HEIGHT: number = 50;
/** HdsTitleBar MINI 模式标题行高。 */
const SHELF_TITLE_BAR_HEIGHT: number = 56;
/** 本次启动是否已自动检测过书架更新（首次进书架页静默检测一次）。 */
let shelfAutoUpdateChecked: boolean = false;

/** 书架/浏览历史统一展示行（勾选态由 batchSelected 实时派生，不随行快照，避免批量操作整表重载闪烁）。 */
class ShelfRow {
  readonly id: string;
  readonly kind: string;
  readonly title: string;
  readonly cover: string;
  /** 列表版式副标题（kind 标签或相对时间）。 */
  readonly sub: string;
  /** 整书阅读百分比 0..100（封面右上角角标）；-1 = 无进度。 */
  readonly percent: number;
  /** 连载状态（0 完结 / 1 连载 / 4 停更；-1 未知）：封面右下角角标与连载筛选共用。 */
  readonly serial: number;
  /** 检测到新章节（封面左下角半透红「有更新」角标）。 */
  readonly hasUpdate: boolean;
  /** 浏览历史最近访问时间戳（ms；仅浏览历史 tab 使用，0 = 未知）。 */
  readonly visitedAt: number;

  constructor(id: string, kind: string, title: string, cover: string, sub: string,
    percent: number = -1, serial: number = -1, hasUpdate: boolean = false,
    visitedAt: number = 0) {
    this.id = id;
    this.kind = kind;
    this.title = title;
    this.cover = cover;
    this.sub = sub;
    this.percent = percent;
    this.serial = serial;
    this.hasUpdate = hasUpdate;
    this.visitedAt = visitedAt;
  }
}

/** 书架排序辅助行：行数据随行携带加入顺序与最近浏览时间，排序后仅取 row。 */
class ShelfSortEntry {
  readonly row: ShelfRow;
  /** 加入顺序（书架 store 插入序，0 最早）。 */
  readonly addedIndex: number;
  /** 最近使用时间戳（毫秒；0 = 未使用过）：浏览/阅读/观看/听书取最新。 */
  readonly visitedAt: number;

  constructor(row: ShelfRow, addedIndex: number, visitedAt: number) {
    this.row = row;
    this.addedIndex = addedIndex;
    this.visitedAt = visitedAt;
  }
}

/** 立体书架视图分组段：一个分组（或未分组）对应一条横向悬浮书架。 */
class FqHoloShelfSection {
  /** 分组 id（未分组为 ''）。 */
  readonly groupId: string;
  /** 展示标题（分组名 / 未分组 / 全部书籍）。 */
  readonly title: string;
  /** 是否加锁（加锁分组仅展示占位提示，不渲染书籍）。 */
  readonly locked: boolean;
  /** 分组对象（未分组为 null；长按菜单用）。 */
  readonly group: FqShelfGroup | null;
  /** 书架条目。 */
  readonly items: FqShelfFxItem[];
  /** 内容指纹（ForEach key 用，条目/标题变化时刷新节点）。 */
  readonly stamp: string;

  constructor(groupId: string, title: string, locked: boolean, group: FqShelfGroup | null,
    items: FqShelfFxItem[]) {
    this.groupId = groupId;
    this.title = title;
    this.locked = locked;
    this.group = group;
    this.items = items;
    let stamp: string = `${groupId}_${title}_${locked ? '1' : '0'}`;
    for (const item of items) {
      stamp += `_${item.id}:${item.subtitle}:${item.badge}:${item.cover.length}`;
    }
    this.stamp = stamp;
  }
}

/** 立体书架分组段懒加载数据源（LazyForEach 用，避免分组多时一次性建全部节点）。 */
class FqHoloSectionDataSource implements IDataSource {
  private sections: FqHoloShelfSection[] = [];
  private listeners: DataChangeListener[] = [];

  totalCount(): number {
    return this.sections.length;
  }

  getData(index: number): FqHoloShelfSection {
    return this.sections[index];
  }

  registerDataChangeListener(listener: DataChangeListener): void {
    if (this.listeners.indexOf(listener) === -1) {
      this.listeners.push(listener);
    }
  }

  unregisterDataChangeListener(listener: DataChangeListener): void {
    const index: number = this.listeners.indexOf(listener);
    if (index >= 0) {
      this.listeners.splice(index, 1);
    }
  }

  reload(sections: FqHoloShelfSection[]): void {
    this.sections = sections;
    for (const listener of this.listeners) {
      listener.onDataReloaded();
    }
  }
}

/** 书架页懒加载数据源（IDataSource + onDataReloaded 整体通知）。 */
class ShelfDataSource implements IDataSource {
  private rows: ShelfRow[] = [];
  private listeners: DataChangeListener[] = [];

  totalCount(): number {
    return this.rows.length;
  }

  getData(index: number): ShelfRow {
    return this.rows[index];
  }

  registerDataChangeListener(listener: DataChangeListener): void {
    if (this.listeners.indexOf(listener) === -1) {
      this.listeners.push(listener);
    }
  }

  unregisterDataChangeListener(listener: DataChangeListener): void {
    const index: number = this.listeners.indexOf(listener);
    if (index >= 0) {
      this.listeners.splice(index, 1);
    }
  }

  reload(rows: ShelfRow[]): void {
    this.rows = rows;
    for (const listener of this.listeners) {
      listener.onDataReloaded();
    }
  }

  /** 按条目 id 查找行下标，未找到返回 -1。 */
  indexOf(id: string): number {
    for (let i = 0; i < this.rows.length; i++) {
      if (this.rows[i].id === id) {
        return i;
      }
    }
    return -1;
  }

  /** 按下标取行，越界返回 null。 */
  rowAt(index: number): ShelfRow | null {
    if (index < 0 || index >= this.rows.length) {
      return null;
    }
    return this.rows[index];
  }

  /** 定向更新单行进度百分比：ShelfRow 字段 readonly，只能按原字段重建替换，
   *  并只通知该下标变化（onDataChange），避免整表重载。 */
  patchPercent(index: number, percent: number): void {
    if (index < 0 || index >= this.rows.length) {
      return;
    }
    const old: ShelfRow = this.rows[index];
    this.rows[index] = new ShelfRow(old.id, old.kind, old.title, old.cover, old.sub,
      percent, old.serial, old.hasUpdate, old.visitedAt);
    for (const listener of this.listeners) {
      listener.onDataChange(index);
    }
  }
}

@ComponentV2
export struct ShelfPage {
  /** 0=书架 1=浏览历史 */
  @Local currentTab: number = 0;
  /** 滑块位置专用状态：与 currentTab 解耦，切 tab 后延迟到 HDS 重建 bottomBuilder 完成再更新，
   *  让新滑块节点先以旧位置挂载，再由 .animation 补间到新位置（否则节点被重建时直接落终点无动画）。 */
  @Local sliderTab: number = 0;
  /** 切 tab 时列表整体的纵向过渡偏移（vp）：先抵消标题扩展区高度变化造成的瞬时位移，再动画归零。 */
  @Local listSlideVp: number = 0;
  @Local showSearchBox: boolean = false;
  @Local searchInput: string = '';
  @Local searchKeyword: string = '';
  /** 0=网格 1=双列卡片 2=列表 3=立体书架（两 tab 共享，持久化）。 */
  @Local layout: number = 0;
  /** 立体书架视图分组段（一个分组一条书架，由 rebuildRows 同步生成）。 */
  @Local holoSections: FqHoloShelfSection[] = [];
  /** 立体书架条目 id → 行数据映射（点击打开详情用）。 */
  private holoRowMap: Map<string, ShelfRow> = new Map<string, ShelfRow>();
  /** 立体书架会话内已验证解锁的加锁分组 id 列表（@Local 驱动锁/解锁过渡动画；离页重置）。 */
  @Local holoUnlockedIds: string[] = [];
  /** 立体书架分组段懒加载数据源。 */
  private holoSectionSource: FqHoloSectionDataSource = new FqHoloSectionDataSource();
  /** 书架排序：0/1=名称正/倒序 2/3=进度正/倒序 4/5=最近观看正/倒序 6/7=加入时间正/倒序（持久化，默认 6 保持加入顺序）。 */
  @Local sortMode: number = 6;
  @Local importing: boolean = false;
  @Local visibleCount: number = 0;
  /** 书架筛选：阅读状态（0=全部 1=未看完 2=已看完，持久化，仅书架 tab）。 */
  @Local filterStatus: number = 0;
  /** 书架筛选：连载状态（0=全部 1=连载中 2=已完结 3=停更，持久化，仅书架 tab；
   *  状态由持久缓存/详情缓存/后台联网补全，见 serialStatusOf）。 */
  @Local filterSerial: number = 0;
  /** 连载状态会话缓存（kind:id → creationStatus，含未知 -1 负缓存）。 */
  private serialStatusMemo: Map<string, number> = new Map<string, number>();
  /** 连载状态后台补全进行中（防重入）。 */
  private serialFetching: boolean = false;
  /** 会话内已尝试联网补状态的条目（成功失败都记，避免反复重试）。 */
  private serialFetchTried: Set<string> = new Set<string>();
  /** 书架更新检测进行中（防重入）。 */
  private updateChecking: boolean = false;
  /** 书架筛选：来源（0=全部 1=本地 2=在线，持久化，仅书架 tab）。 */
  @Local filterSource: number = 0;
  /** 书架筛选：类目（0=全部 1=小说 2=短剧 3=漫剧 4=漫画 5=听书，持久化，仅书架 tab）。 */
  @Local filterKind: number = 0;
  /** 书架筛选：分组（''=全部，其余分组 id，持久化，仅书架 tab）。 */
  @Local filterGroupId: string = '';
  /** 分组 sheet 是否可见（assign=多选归组 / manage=分组管理）。 */
  @Local groupSheetVisible: boolean = false;
  /** 分组 sheet 模式：'assign' 归组 / 'manage' 管理。 */
  @Local groupSheetMode: string = 'manage';
  /** 分组 sheet 展示的分组快照（store 变化时刷新）。 */
  @Local sheetGroups: FqShelfGroup[] = [];
  /** 分组管理 sheet 是否处于排序模式（保存前不影响 store）。 */
  @Local groupSortMode: boolean = false;
  /** 排序模式编辑中的分组快照（进入排序时从 store 快照，保存时整体落盘）。 */
  @Local sortGroups: FqShelfGroup[] = [];
  /** 分组管理 sheet 是否处于批量模式（长按分组行进入，底栏批量操作）。 */
  @Local groupBatchMode: boolean = false;
  /** 分组管理 sheet 批量勾选的分组 id。 */
  @Local groupBatchIds: string[] = [];
  /** 筛选 pill 右侧可用区域实测宽度（vp，onAreaChange 捕获，用于长分组名省略号截断）。 */
  @Local filterAreaWidth: number = 0;
  /** store 版本总线（监听 shelf/browse 数据变化实时刷新列表）。 */
  @Local storeBus: FqStoreBus = fqStoreBus;
  /** 全局状态引用（监听批量多选被外部退出，如 Index 返回手势）。 */
  @Local appStateUse: AppState = appState;
  /** 稳定状态栏避让高：进阅读器（隐藏状态栏，topRect 塌 0）期间冻结旧值——
   *  列表顶部避让与更多菜单锚点若跟随塌陷值，退出阅读器回显时会在转场里下移/上移一截；
   *  仅页面可见且 topRect > 0 时跟进（折叠屏展开/折叠等）。 */
  @Local stableTopInset: number = 0;
  private scroller: Scroller = new Scroller();
  private dataSource: ShelfDataSource = new ShelfDataSource();
  private layoutPref: preferences.Preferences | null = null;
  /** 上一帧分组标签行是否可见（出现/消失翻转检测，驱动滚动补偿）。 */
  private tagsVisibleBefore: boolean = false;
  /** 去抖刷新排程句柄（-1 = 无排程）。 */
  private refreshTimer: number = -1;
  /** 列表滑动中（滑动期间挂起 store 刷新，滑停后补一次）：
   *  后台听书/阅读进度总线每几十秒 bump 一次，滑动中全量 reload 会与滚动手势同帧竞争掉帧。 */
  private scrolling: boolean = false;
  /** 滑动期间收到过刷新请求（滑停后补做）。 */
  private refreshPending: boolean = false;
  /** 页面当前是否可见（被路由页覆盖时 onHidden 置 false）。
   *  覆盖期间的 store 变化若立即 reload，LazyForEach 全量失效的重建会被推迟到
   *  回显（pop 转场中）执行，与转场动画同帧竞争掉帧；改为挂起，
   *  等 onShown（转场结束）后 scheduleRefresh 统一重建。 */
  private pageVisible: boolean = true;
  /** 标题栏 op 缓存：内容未变时复用同一对象，避免页面重渲染换 content 致 HDS 重建
   *  bottomBuilder（书架/浏览历史滑块与筛选 pill 的沉浸材质会闪一下）。 */
  private cachedTitleBarOp: TitleBarContentOptions | undefined = undefined;
  private cachedTitleSub: string = '';
  private cachedTitleExtraHeight: number = -1;
  /** 已尝试封面匹配的本地书（会话内去重，避免重复搜索）。 */
  private coverMatchTried: Set<string> = new Set<string>();
  /** 签名封面过期后的刷新去重（每会话每条书目最多刷新一次）。 */
  private coverRefreshTried: Set<string> = new Set<string>();

  /** 书架/浏览历史/已看剧集/听书记录/分组数据变化（详情页收藏、阅读/观看/听书记录、批量移除、归组等）实时刷新列表。 */
  @Monitor('storeBus.shelfVersion', 'storeBus.browseVersion', 'storeBus.watchedVersion',
    'storeBus.listenVersion', 'storeBus.shelfGroupVersion')
  onStoreDataChange(): void {
    this.scheduleRefresh();
  }

  /** 阅读进度变化（saveProgress 整书百分比变化 / 阅读·漫画页退出强制 +1）：
   *  优先定向更新单行进度角标，覆盖不了的场景回退全量刷新。 */
  @Monitor('storeBus.readerProgressVersion')
  onReaderProgressChange(): void {
    this.applyReaderProgressPatch();
  }

  /** 阅读进度定向更新：只 patch 对应书目的 percent 角标，排序不变时零整表重建；
   *  任一覆盖不了的场景回退 scheduleRefresh 全量刷新。 */
  private applyReaderProgressPatch(): void {
    const bookId: string = fqStoreBus.readerProgressBookId;
    // 无载荷：来源未带书籍 id（旧调用点/外部写入），无法定位目标行，回退全量
    if (bookId.length === 0) {
      this.scheduleRefresh();
      return;
    }
    // 页面不可见或滑动中：沿用既有挂起/去抖机制（refreshData 在不可见时自挂起，滑停后补刷），
    // 不直接 patch 以免与转场/滚动手势同帧竞争
    if (!this.pageVisible || this.scrolling) {
      this.scheduleRefresh();
      return;
    }
    // 浏览历史 tab：相对时间副标题与 visitedAt 排序涉及整行重建，定向 patch 覆盖不了
    if (this.currentTab !== 0) {
      this.scheduleRefresh();
      return;
    }
    // 立体书架：分组段与 fxItem 指纹需整体重建才能刷新角标
    if (this.layout === 3) {
      this.scheduleRefresh();
      return;
    }
    // 搜索关键词生效：匹配列表与排序结果可能变化（关键词命中的是标题，但整表构建路径不同）
    if (this.searchKeyword.length > 0) {
      this.scheduleRefresh();
      return;
    }
    // 阅读状态筛选：进度跨过 100% 会改变条目是否可见（已看完/未看完），需重算筛选
    if (this.filterStatus !== 0) {
      this.scheduleRefresh();
      return;
    }
    // 连载筛选：筛选路径统一走全量构建，避免与定向补丁状态不一致
    if (this.filterSerial !== 0) {
      this.scheduleRefresh();
      return;
    }
    // 分组筛选激活（非「全部」）：可见集合依赖分组匹配，整表构建更稳妥
    if (this.filterGroupId.length > 0) {
      this.scheduleRefresh();
      return;
    }
    const idx: number = this.dataSource.indexOf(bookId);
    const row: ShelfRow | null = idx >= 0 ? this.dataSource.rowAt(idx) : null;
    // 该书不在当前可见列表（可能已被移除/被筛选隐藏）：无法定位，回退全量
    if (row === null) {
      this.scheduleRefresh();
      return;
    }
    const newPercent: number = this.entryPercent(bookId, row.kind);
    // 最近观看排序（正/倒序）：刚读的书 lastUsedAt 已刷新，位置可能前移，需整表重排
    if ((this.sortMode === 4 || this.sortMode === 5) && idx > 0) {
      this.scheduleRefresh();
      return;
    }
    // 进度排序（正/倒序）：percent 变化可能改变排序位置，需整表重排
    if ((this.sortMode === 2 || this.sortMode === 3) && newPercent !== row.percent && idx > 0) {
      this.scheduleRefresh();
      return;
    }
    // 其余排序（名称/加入时间）不受阅读进度影响，可安全定向更新
    if (newPercent !== row.percent) {
      this.dataSource.patchPercent(idx, newPercent);
      return;
    }
    // 进度未变（短读常见路径）：排序与角标都不变，零 UI 工作，替代旧的全量重建
  }

  /** 主 Tab 切离书架页（embedded 页不触发 CommonNav onHidden）：立体书架加锁分组重新上锁隐藏。 */
  @Monitor('appStateUse.currTabsIndex')
  onMainTabIndexChange(): void {
    if (!fqIsMainTabActive(2)) {
      this.resetHoloUnlocked();
    }
  }

  /** 总线/onShown 触发刷新的去抖合并：连发事件（退出阅读页时 onShown 与延迟进度总线
   *  撞车、转场期间的进度连发）重置排程合并为动画结束后的一次重建，避免全量重排
   *  与 pop 转场同帧竞争掉帧；本页内用户操作仍走 rebuildRows 即时刷新。 */
  private scheduleRefresh(): void {
    // 滑动中挂起：滑动期间不重建列表（避免 reload 与滚动手势同帧竞争掉帧），滑停后补做
    if (this.scrolling) {
      this.refreshPending = true;
      return;
    }
    if (this.refreshTimer >= 0) {
      clearTimeout(this.refreshTimer);
    }
    this.refreshTimer = setTimeout((): void => {
      this.refreshTimer = -1;
      this.refreshData();
      // 分组快照常驻刷新：标签行与管理/归组 sheet 共用；
      // 内容未变时不重赋值（@Local 数组每次新引用会触发整页重渲染，退出阅读页回显时滑块/筛选重绘闪一下）。
      const groupsNow: FqShelfGroup[] = FqShelfGroupStore.all().slice();
      if (!fqShelfGroupsEqual(this.sheetGroups, groupsNow)) {
        this.sheetGroups = groupsNow;
      }
      this.compensateTagRowChange();
    }, 120);
  }

  /** 分组标签行从无到有（首个分组创建）时顶部避让突增，滚动补偿避免标签行压住列表内容；
   * 消失（末组删除）时 ArkUI 自动把滚动位置钳回新上限，无需补偿。 */
  private compensateTagRowChange(): void {
    const tagsNow: boolean = this.groupTagsVisible();
    if (tagsNow && !this.tagsVisibleBefore
      && this.currentTab === 0
      && (this.scroller.currentOffset()?.yOffset ?? 0) < 0) {
      this.scroller.scrollBy(0, -SHELF_GROUP_TAGS_HEIGHT);
    }
    this.tagsVisibleBefore = tagsNow;
  }

  /** 多选模式被外部退出（Index 返回手势）时清空勾选。 */
  @Monitor('appStateUse.isBatchMode')
  onBatchModeChange(): void {
    if (!this.appStateUse.isBatchMode) {
      appState.batchSelectedIds = [];
    }
  }

  /** 状态栏避让变化：仅页面可见期间跟进（折叠屏展开/折叠等）；不可见期间
   *  （阅读器隐藏状态栏 topRect 塌 0）冻结旧值，避免顶部避让跟随塌陷在转场里跳动。 */
  @Monitor('appStateUse.topRect')
  onTopRectChange(): void {
    if (this.pageVisible && appState.topRect > 0) {
      this.stableTopInset = appState.topRect;
    }
  }

  aboutToAppear(): void {
    FqShelfStore.init(getContext(this));
    FqBrowseStore.init(getContext(this));
    FqReadStatsStore.init(getContext(this));
    FqLocalBookStore.init(getContext(this));
    FqSerialStatusStore.init(getContext(this));
    FqShelfUpdateStore.init(getContext(this));
    try {
      this.layoutPref = preferences.getPreferencesSync(getContext(this), { name: SHELF_PREF_NAME });
      const raw: preferences.ValueType = this.layoutPref.getSync(SHELF_PREF_LAYOUT, 0);
      if (typeof raw === 'number' && raw >= 0 && raw <= 3) {
        this.layout = raw;
      }
      const rawSort: preferences.ValueType = this.layoutPref.getSync(SHELF_PREF_SORT, 6);
      if (typeof rawSort === 'number' && rawSort >= 0 && rawSort <= 7) {
        this.sortMode = rawSort;
      }
      const rawStatus: preferences.ValueType = this.layoutPref.getSync(SHELF_PREF_FILTER_STATUS, 0);
      if (typeof rawStatus === 'number' && rawStatus >= 0 && rawStatus <= 2) {
        this.filterStatus = rawStatus;
      }
      const rawSerial: preferences.ValueType = this.layoutPref.getSync(SHELF_PREF_FILTER_SERIAL, 0);
      if (typeof rawSerial === 'number' && rawSerial >= 0 && rawSerial <= 3) {
        this.filterSerial = rawSerial;
      }
      const rawSource: preferences.ValueType = this.layoutPref.getSync(SHELF_PREF_FILTER_SOURCE, 0);
      if (typeof rawSource === 'number' && rawSource >= 0 && rawSource <= 2) {
        this.filterSource = rawSource;
      }
      const rawKind: preferences.ValueType = this.layoutPref.getSync(SHELF_PREF_FILTER_KIND, 0);
      if (typeof rawKind === 'number' && rawKind >= 0 && rawKind <= 5) {
        this.filterKind = rawKind;
      }
      const rawGroup: preferences.ValueType = this.layoutPref.getSync(SHELF_PREF_FILTER_GROUP, '');
      // 加锁分组不随偏好恢复（每次进入都需重新验证），保持「全部」；未分组为固定哨兵
      if (typeof rawGroup === 'string' && rawGroup.length > 0
        && (rawGroup === SHELF_FILTER_GROUP_UNGROUPED
          || (FqShelfGroupStore.groupById(rawGroup) !== null
            && !FqShelfGroupStore.isLocked(rawGroup)))) {
        this.filterGroupId = rawGroup;
      }
    } catch (error) {
      this.layoutPref = null;
    }
    this.sheetGroups = FqShelfGroupStore.all().slice();
    this.stableTopInset = fqStableTopInset(this.stableTopInset);
    this.tagsVisibleBefore = this.groupTagsVisible();
    this.holoUnlockedIds = [];
    this.refreshData();
    this.matchUncoveredLocalBooks();
    // 首次进书架页静默检测一次书架更新（每次启动仅一次）
    if (!shelfAutoUpdateChecked) {
      shelfAutoUpdateChecked = true;
      this.checkShelfUpdates(false);
    }
  }

  aboutToDisappear(): void {
    // 兜底：页面销毁时退出批量模式，恢复主 TabBar
    if (appState.isBatchMode) {
      appState.isBatchMode = false;
    }
    if (this.refreshTimer >= 0) {
      clearTimeout(this.refreshTimer);
      this.refreshTimer = -1;
    }
  }

  build() {
    CommonNav({
      titleBarOp: this.titleBarOpNow(),
      embedded: true,
      isHideBackButton: true,
      scroller: this.scroller,
      // 胶囊常驻标题栏下方，不随滚动隐藏
      isSearchBarScroller: false,
      doubleTapToTop: true,
      scrollToTopYOffset: -this.listTopInset(),
      onShown: (): void => {
        // 被路由页覆盖期间挂起的刷新在此（转场结束后）统一重建；
        // 去抖合并：退出阅读页时 onShown 与延迟进度总线（ReaderPage 离页 +1）撞车，
        // 直接重建会连续全量重排两次；排程合并为一次
        this.pageVisible = true;
        // 从其他页面返回书架：立体书架加锁分组重新上锁隐藏，需再次验证
        this.resetHoloUnlocked();
        if (appState.topRect > 0) {
          this.stableTopInset = appState.topRect;
        }
        this.scheduleRefresh();
      },
      onHidden: (): void => {
        this.pageVisible = false;
        // 离页后加锁分组的本会话解锁态失效：回来需重新验证
        this.resetHoloUnlocked();
      },
    }) {
      Stack({ alignContent: Alignment.Top }) {
        if (this.layout === 3) {
          this.HoloShelfView()
        } else {
        List({ space: 14, scroller: this.scroller }) {
          LazyForEach(this.dataSource, (row: ShelfRow, index: number) => {
            ListItem() {
              if (this.layout === 2) {
                this.ListRowBuilder(row)
              } else {
                FqMediaCard({
                  item: this.rowToMediaItem(row),
                  chipText: this.rowChip(row),
                  badgePercent: row.percent,
                  serialStatus: row.serial,
                  hasUpdate: row.hasUpdate,
                  onItemClick: (clicked: FqMediaItem): void => {
                    this.onRowTap(row);
                  },
                  batchMode: appState.isBatchMode,
                  selected: appState.isBatchMode && this.isSelectedId(row.id),
                  onCoverError: (): void => {
                    this.scheduleShelfCoverRefresh(row.id, row.kind);
                  },
                })
              }
            }
            .gesture(LongPressGesture()
              .onAction((): void => {
                this.onRowLongPress(row);
              }))
          }, (row: ShelfRow, index: number): string =>
            `${row.id}_${row.cover.length > 0 ? row.cover : 'n'}_${this.layout}_${row.percent}_${row.serial}_${row.hasUpdate}`,
          { memoryOptimizationStrategy: LazyForEachMemOptStrategy.ENABLE_AUTO_CACHE_OPTIMIZATION })
        // 保留自动缓存优化（退后台/低内存裁剪预载节点省内存）。hilog 实测：停用与否
        // 退出回显的封面重解码数量完全一致（~39 张，逐出发生在系统图片缓存层，与本策略
        // 无关）；退出掉帧已由阅读/漫画页「转场内容收起」方案根治，与本页无涉。
        }
        .width('100%')
        .height('100%')
        .scrollBar(BarState.Off)
        // 预渲染视口上下各一批卡片：快速滑动时免临时建卡掉帧
        .cachedCount(8)
        .lanes(shelfColumns(appState.WidthBp, appState.windowWidthVp, appState.displayWidthVp, this.layout), 20)
        .onScrollStart((): void => {
          this.scrolling = true;
        })
        .onScrollStop((): void => {
          this.scrolling = false;
          if (this.refreshPending) {
            this.refreshPending = false;
            this.scheduleRefresh();
          }
        })
        .onDidScroll(() => {
          if (fqIsMainTabActive(2)) {
            fqDockAutoHide.onVerticalOffset(this.scroller.currentOffset()?.yOffset ?? 0, this.scroller.isAtEnd());
          }
        })
        .onReachEnd(() => {
          fqDockAutoHide.suppressExpand(800);
        })
        .padding({
          left: this.layout === 2 ? 16 : 20,
          right: this.layout === 2 ? 16 : 20
        })
        .contentStartOffset(this.listTopInset())
        .contentEndOffset(appState.bottomRect + 60 + (appState.isBatchMode ? 130 : 0))
        // 切 tab 过渡补偿：抵消分组标签行显隐带来的瞬时位移，再平滑归零（见 switchTab）
        .translate({ y: this.listSlideVp })
        }

        if (this.visibleCount === 0 && (this.layout !== 3 || this.holoSections.length === 0)) {
          this.EmptyHint()
        }

        // 多选模式底部操作栏（公共组件 FqBatchBar：按钮 ForEach，超过 4 个自动多排）
        if (appState.isBatchMode) {
          FqBatchBar({
            countText: `已选 ${appState.batchSelectedIds.length} 本`,
            actions: this.batchBarActions(),
            onCancel: (): void => {
              this.exitBatchMode();
            },
          })
        }


        // 「更多」菜单锚点（对齐标题栏更多按钮：右缘 16、垂直居中于 56 高标题栏）
        Row() {
          Column()
            .id(SHELF_MORE_ANCHOR_ID)
            .width(24)
            .height(24)
        }
        .width('100%')
        .justifyContent(FlexAlign.End)
        .padding({ right: 16 })
        .margin({ top: this.stableTopInset + 16 })
      }
      .width('100%')
      .height('100%')
      // 分组 sheet：assign=多选归组 / manage=分组管理（共用单 bindSheet）
      // 批量模式中返回/下拉先退批量模式，再次返回才关闭 sheet
      .bindSheet(this.groupSheetVisible, this.GroupSheetBuilder(),
        FqSheetOptions((): void => {
          this.exitGroupSortMode();
          this.exitGroupBatchMode();
          this.groupSheetVisible = false;
        }, 480, true, (): boolean => {
          if (this.groupBatchMode) {
            this.exitGroupBatchMode();
            return true;
          }
          return false;
        }))
    }
  }

  /** 分组标签行是否可见：书架 tab、非立体书架视图且存在分组。 */
  private groupTagsVisible(): boolean {
    return this.currentTab === 0 && this.layout !== 3 && this.sheetGroups.length > 0;
  }

  /** 标题栏 op：副标题（书架总本数）或扩展区高度变化时才重建；
   *  其余状态（当前 tab/筛选/分组/搜索框）由 bottomBuilder 内部 @Local 自刷新，
   *  不换 content 对象以免 HDS 重建 bottomBuilder 致滑块/筛选组件闪一下。
   *  副标题用静态总本数（而非今日已读分钟）：分钟数阅读期间持续增长，
   *  每次变化都重建 HDS 标题栏（换 content 对象），从阅读页返回转场中易掉帧。 */
  private titleBarOpNow(): TitleBarContentOptions {
    const sub: string = `共${FqShelfStore.all().length}本`;
    const extraHeight: number = this.titleExtraHeight();
    if (this.cachedTitleBarOp === undefined || this.cachedTitleSub !== sub
      || this.cachedTitleExtraHeight !== extraHeight) {
      this.cachedTitleSub = sub;
      this.cachedTitleExtraHeight = extraHeight;
      this.cachedTitleBarOp = titleBarOf('书架', sub, this.titleMenus(), {
        builder: (): void => {
          this.TitleExtraBuilder();
        },
        height: extraHeight,
      });
    }
    return this.cachedTitleBarOp;
  }

  /** 列表顶部避让：稳定状态栏避让高 + 标题行 56 + 标题栏扩展区（与插槽声明高同源，避免两处手算漂移）。 */
  private listTopInset(): number {
    return this.stableTopInset + SHELF_TITLE_BAR_HEIGHT + this.titleExtraHeight();
  }
  /** 标题栏扩展区高度：胶囊行 + 分组标签行 + 搜索行。
   *  必须与 TitleExtraBuilder 实际内容高严格一致：插槽声明高与内容不符时，
   *  切换 tab 重建插槽会让底部组件（滑块/标签行）瞬时错位上下跳。 */
  private titleExtraHeight(): number {
    return this.titleExtraHeightFor(this.currentTab);
  }

  /** 指定 tab 下的标题扩展区高度（切 tab 过渡补偿时用于预测新避让高度，与 titleExtraHeight 同源）。 */
  private titleExtraHeightFor(tab: number): number {
    const tags: boolean = tab === 0 && this.layout !== 3 && this.sheetGroups.length > 0;
    return SHELF_CAPSULE_ROW_HEIGHT + (tags ? SHELF_GROUP_TAGS_HEIGHT : 0)
      + (this.showSearchBox ? SHELF_SEARCH_ROW_HEIGHT : 0) + 10;
  }

  /** 重新读取 store 并重建懒加载数据。
   *  被路由页覆盖期间挂起：立即 reload 会让 LazyForEach 全量失效，
   *  重建推迟到回显（pop 转场中）执行导致掉帧；由 onShown 转场结束后统一重建。 */
  private refreshData(): void {
    if (!this.pageVisible) {
      return;
    }
    this.rebuildRows();
  }

  /** 书架条目封面解析：条目 cover 为空时从本地记录（Legado 收藏/bookJson、浏览/听书记录、
   *  详情缓存）回退原封面，并统一补全协议相对/相对路径为可加载地址。 */
  private resolveShelfCover(id: string, kind: string, cover: string): string {
    let raw: string = cover.trim();
    if (raw.length === 0) {
      const fallback: string = this.fallbackShelfCover(id, kind);
      hilog.debug(0x0001, SHELF_LOG_TAG,
        'cover-missing id=%{public}s kind=%{public}s fallback=%{public}s', id, kind, fallback);
      raw = fallback;
    }
    if (raw.length === 0) {
      hilog.debug(0x0001, SHELF_LOG_TAG, 'cover-empty id=%{public}s kind=%{public}s', id, kind);
      return '';
    }
    if (fqIsLegadoShelfId(id)) {
      const record: FqLegadoShelfRecord | null = fqLegadoShelf().byId(id);
      if (record !== null) {
        raw = fqLegadoAbsoluteUrl(raw, record.sourceUrl);
      }
    } else if (raw.startsWith('//')) {
      raw = `https:${raw}`;
    }
    hilog.debug(0x0001, SHELF_LOG_TAG,
      'cover-resolved id=%{public}s kind=%{public}s raw=%{public}s resolved=%{public}s',
      id, kind, cover, raw);
    if (fqSignedCoverExpired(raw) && !fqIsLegadoShelfId(id)) {
      hilog.debug(0x0001, SHELF_LOG_TAG,
        'cover-expired id=%{public}s kind=%{public}s url=%{public}s', id, kind, raw);
      this.scheduleShelfCoverRefresh(id, kind);
    }
    return raw;
  }

  /** 签名封面已过期（或加载失败）时申请刷新：每会话每条只试一次，异步拉详情换新签名封面地址。 */
  private scheduleShelfCoverRefresh(id: string, kind: string): void {
    if (this.coverRefreshTried.has(id) || fqIsLegadoShelfId(id)) {
      return;
    }
    this.coverRefreshTried.add(id);
    this.refreshShelfCover(id, kind);
  }

  /** 拉取详情刷新书架条目的签名封面地址（fqnovelpic 的 x-expires 过期后原地址 403）。 */
  private async refreshShelfCover(id: string, kind: string): Promise<void> {
    try {
      await FqBackend.get().start(getContext(this));
      let fresh: string = '';
      if (id.startsWith('shuqi:')) {
        const book: FqShuqiBook = await FqBackend.get().shuqiBook(id.substring('shuqi:'.length));
        fresh = fqShuqiBookToDetail(book).cover.trim();
      } else if (id.startsWith('qimao:')) {
        const book: FqQimaoBook = await FqBackend.get().qimaoBook(id.substring('qimao:'.length));
        fresh = fqQimaoBookToDetail(book).cover.trim();
      } else {
        const detail: FqBookDetail = await FqBackend.get().bookDetail(id, fqKindToTab(kind));
        fresh = detail.cover.trim();
      }
      hilog.info(0x0001, SHELF_LOG_TAG,
        'cover-refresh id=%{public}s kind=%{public}s fresh=%{public}s', id, kind, fresh);
      if (fresh.length > 0 && !fqSignedCoverExpired(fresh) && FqShelfStore.updateCover(id, fresh)) {
        this.rebuildRows();
      }
    } catch (error) {
      hilog.warn(0x0001, SHELF_LOG_TAG, 'cover-refresh-fail id=%{public}s kind=%{public}s', id, kind);
    }
  }

  /** 条目封面缺失时的本地回退来源（不触发网络，不修改 store）。 */
  private fallbackShelfCover(id: string, kind: string): string {
    if (fqIsLegadoShelfId(id)) {
      const record: FqLegadoShelfRecord | null = fqLegadoShelf().byId(id);
      if (record !== null) {
        const recCover: string = record.cover.trim();
        if (recCover.length > 0) {
          return recCover;
        }
        return fqLegadoCoverFromRaw(record.bookJson).trim();
      }
    }
    const browse = FqBrowseStore.byId(id);
    if (browse !== null && browse.cover.trim().length > 0) {
      return browse.cover.trim();
    }
    const listen: FqListenRecord | null = FqAudioHistory.get(id);
    if (listen !== null && listen.cover.trim().length > 0) {
      return listen.cover.trim();
    }
    let rawId: string = id;
    let cacheKind: string = kind;
    if (id.startsWith('shuqi:')) {
      rawId = id.substring('shuqi:'.length);
      cacheKind = SHELF_SHUQI_CACHE_KIND;
    } else if (id.startsWith('qimao:')) {
      rawId = id.substring('qimao:'.length);
      cacheKind = SHELF_QIMAO_CACHE_KIND;
    }
    const cached: FqDetailCacheEntry | null = fqDetailCacheGet(cacheKind, rawId);
    if (cached !== null && cached.detail.cover.trim().length > 0) {
      return cached.detail.cover.trim();
    }
    return '';
  }

  /** 当前 tab 应用搜索关键词后的展示行。 */
  private rebuildRows(): void {
    const keyword: string = this.searchKeyword;
    const rows: ShelfRow[] = [];
    const serialUnknowns: ShelfRow[] = [];
    let holoBookCount: number = 0;
    if (this.currentTab === 0) {
      // 最近观看排序依据：浏览记录 + 阅读/观看/听书真实使用时间取最新（见 lastUsedAt）
      const visitedAtMap: Map<string, number> = new Map<string, number>();
      for (const browse of FqBrowseStore.all()) {
        visitedAtMap.set(browse.id, browse.visitedAt);
      }
      // 观看历史 updatedAt（video/manju；内存缓存，容量 100）
      const watchAtMap: Map<string, number> = new Map<string, number>();
      for (const record of FqWatchedStore.historyAll()) {
        const prev: number = watchAtMap.get(record.id) ?? 0;
        if (record.updatedAt > prev) {
          watchAtMap.set(record.id, record.updatedAt);
        }
      }
      const entries: ShelfSortEntry[] = [];
      const holoEntries: ShelfSortEntry[] = [];
      let addedIndex: number = 0;
      for (const entry of FqShelfStore.all()) {
        if (keyword.length === 0 || entry.title.includes(keyword)) {
          const percent: number = this.entryPercent(entry.id, entry.kind);
          // 连载状态：会话缓存 → 持久缓存（内存级，零读盘开销）；角标与筛选共用
          const creationStatus: number = this.serialStatusOf(entry.kind, entry.id);
          // 无本地状态的在线条目进后台补全队列（本地书无连载概念，跳过；
          // 书旗走 shuqiBook 链路；Legado 书源书无番茄连载状态，跳过）
          if (creationStatus === -1 && !FqLocalBookStore.isLocalBookId(entry.id)
            && !fqIsLegadoShelfId(entry.id)) {
            serialUnknowns.push(new ShelfRow(entry.id, entry.kind, entry.title,
              this.resolveShelfCover(entry.id, entry.kind, entry.cover), '', percent, -1));
          }
          if (this.rowMatchesBaseFilter(entry.id, entry.kind, percent, creationStatus)) {
            const shelfRow: ShelfRow = new ShelfRow(entry.id, entry.kind, entry.title,
              this.resolveShelfCover(entry.id, entry.kind, entry.cover),
              FqLocalBookStore.isLocalBookId(entry.id) ? '本地书籍' : fqKindLabel(entry.kind),
              percent, creationStatus, FqShelfUpdateStore.hasUpdate(entry.kind, entry.id));
            const sortEntry: ShelfSortEntry = new ShelfSortEntry(shelfRow, addedIndex,
              this.lastUsedAt(entry.id, entry.kind, visitedAtMap.get(entry.id) ?? 0, watchAtMap));
            // 立体书架：按分组分条展示（忽略分组筛选；加锁分组条目预先备好，验证解锁后再显示）
            holoEntries.push(sortEntry);
            if (this.rowMatchesGroupFilter(entry.id)) {
              entries.push(sortEntry);
            }
          }
        }
        addedIndex++;
      }
      entries.sort((a: ShelfSortEntry, b: ShelfSortEntry): number => this.compareShelfEntries(a, b));
      for (const entry of entries) {
        rows.push(entry.row);
      }
      holoEntries.sort((a: ShelfSortEntry, b: ShelfSortEntry): number => this.compareShelfEntries(a, b));
      const holoRows: ShelfRow[] = [];
      for (const entry of holoEntries) {
        holoRows.push(entry.row);
      }
      holoBookCount = holoRows.length;
      this.holoRowMap.clear();
      for (const row of holoRows) {
        this.holoRowMap.set(row.id, row);
      }
      this.applyHoloSections(this.buildHoloSections(holoRows));
    } else {
      for (const entry of FqBrowseStore.all()) {
        if (keyword.length === 0 || entry.title.includes(keyword)) {
          // 加锁分组的作品在浏览历史中隐藏（隐私保护，与书架/搜索一致）
          const groupId: string = FqShelfGroupStore.groupOf(entry.id);
          if (groupId.length > 0 && FqShelfGroupStore.isLocked(groupId)) {
            continue;
          }
          rows.push(new ShelfRow(entry.id, entry.kind, entry.title,
            this.resolveShelfCover(entry.id, entry.kind, entry.cover),
            this.relativeTime(entry.visitedAt),
            this.entryPercent(entry.id, entry.kind), -1, false, entry.visitedAt));
        }
      }
    }
    if (this.currentTab === 1) {
      // 浏览历史：立体书架按最近访问日期分条（最近 4 天各一条，更早的合并为一条「更早」，最多 5 条）
      this.holoRowMap.clear();
      for (const row of rows) {
        this.holoRowMap.set(row.id, row);
      }
      this.applyHoloSections(this.buildHistoryHoloSections(rows));
      holoBookCount = rows.length;
    }
    this.visibleCount = this.layout === 3 ? holoBookCount : rows.length;
    this.dataSource.reload(rows);
    if (this.currentTab === 0) {
      this.scheduleSerialFetch(serialUnknowns);
    }
  }

  /** 同步立体书架分组段（@Local 快照 + LazyForEach 数据源）。 */
  private applyHoloSections(sections: FqHoloShelfSection[]): void {
    this.holoSections = sections;
    this.holoSectionSource.reload(sections);
  }

  /** 浏览历史立体书架：按最近访问日期分条；最多显示 5 条（最近 4 天 + 「更早」合并）。 */
  private buildHistoryHoloSections(rows: ShelfRow[]): FqHoloShelfSection[] {
    const dayMap: Map<string, ShelfRow[]> = new Map<string, ShelfRow[]>();
    const dayOrder: string[] = [];
    for (const row of rows) {
      const dayKey: string = this.historyDayKey(row.visitedAt);
      const list: ShelfRow[] | undefined = dayMap.get(dayKey);
      if (list !== undefined) {
        list.push(row);
      } else {
        dayMap.set(dayKey, [row]);
        dayOrder.push(dayKey);
      }
    }
    const sections: FqHoloShelfSection[] = [];
    const recentDayLimit: number = 4;
    const recentCount: number = Math.min(recentDayLimit, dayOrder.length);
    for (let index: number = 0; index < recentCount; index++) {
      const key: string = dayOrder[index];
      const dayRows: ShelfRow[] = dayMap.get(key) ?? [];
      if (dayRows.length === 0) {
        continue;
      }
      sections.push(new FqHoloShelfSection(`day_${key}`, this.historyDayLabel(key), false, null,
        this.rowsToFxItems(dayRows)));
    }
    if (dayOrder.length > recentDayLimit) {
      const olderRows: ShelfRow[] = [];
      for (let index: number = recentDayLimit; index < dayOrder.length; index++) {
        const list: ShelfRow[] = dayMap.get(dayOrder[index]) ?? [];
        for (const row of list) {
          olderRows.push(row);
        }
      }
      if (olderRows.length > 0) {
        sections.push(new FqHoloShelfSection('older', '更早', false, null,
          this.rowsToFxItems(olderRows)));
      }
    }
    return sections;
  }

  /** 浏览历史日期分组 key（YYYY-M-D；时间戳缺失归 'unknown'）。 */
  private historyDayKey(ts: number): string {
    if (!Number.isFinite(ts) || ts <= 0) {
      return 'unknown';
    }
    const date: Date = new Date(ts);
    return `${date.getFullYear()}-${date.getMonth() + 1}-${date.getDate()}`;
  }

  /** 浏览历史日期分组展示名（当年「M月D日」，跨年「YYYY年M月D日」）。 */
  private historyDayLabel(key: string): string {
    if (key === 'unknown') {
      return '更早';
    }
    const parts: string[] = key.split('-');
    if (parts.length !== 3) {
      return key;
    }
    const year: number = Number(parts[0]);
    const month: number = Number(parts[1]);
    const day: number = Number(parts[2]);
    const nowYear: number = new Date().getFullYear();
    return year === nowYear ? `${month}月${day}日` : `${year}年${month}月${day}日`;
  }

  /** 立体书架分组段构建：具名分组按序各一条（加锁组仅占位），未分组的书归入「未分组 / 全部书籍」。 */
  private buildHoloSections(holoRows: ShelfRow[]): FqHoloShelfSection[] {
    const sections: FqHoloShelfSection[] = [];
    const groups: FqShelfGroup[] = FqShelfGroupStore.all();
    const grouped: Map<string, ShelfRow[]> = new Map<string, ShelfRow[]>();
    const ungrouped: ShelfRow[] = [];
    for (const row of holoRows) {
      const groupId: string = FqShelfGroupStore.groupOf(row.id);
      if (groupId.length === 0) {
        ungrouped.push(row);
        continue;
      }
      const list: ShelfRow[] | undefined = grouped.get(groupId);
      if (list !== undefined) {
        list.push(row);
      } else {
        grouped.set(groupId, [row]);
      }
    }
    // 未分组固定排在最上方
    if (ungrouped.length > 0) {
      const title: string = groups.length > 0 ? '未分组' : '全部书籍';
      sections.push(new FqHoloShelfSection('', title, false, null, this.rowsToFxItems(ungrouped)));
    }
    for (const group of groups) {
      const groupRows: ShelfRow[] = grouped.get(group.id) ?? [];
      if (group.locked) {
        // 加锁分组：条目预置（验证解锁后直接过渡展示，不重建分组节点）
        sections.push(new FqHoloShelfSection(group.id, group.name, true, group,
          this.rowsToFxItems(groupRows)));
        continue;
      }
      if (groupRows.length > 0) {
        sections.push(new FqHoloShelfSection(group.id, group.name, false, group,
          this.rowsToFxItems(groupRows)));
      }
    }
    return sections;
  }

  /** 最近使用时间（ms）：浏览时间、阅读进度 updatedAt、观看历史 updatedAt、听书记录 updatedAt
   *  取最新（直读模式跳过详情页不记浏览，靠真实使用时间兜底「最近观看」排序；
   *  watchAtMap 为 rebuildRows 预构建的剧→观看历史时间表）。 */
  private lastUsedAt(id: string, kind: string, browseAt: number,
    watchAtMap: Map<string, number>): number {
    let latest: number = browseAt;
    if (kind === 'video' || kind === 'manju') {
      const watchedAt: number = watchAtMap.get(id) ?? 0;
      if (watchedAt > latest) {
        latest = watchedAt;
      }
    } else {
      const readAt: number = FqReaderStore.getProgress(id).updatedAt;
      if (readAt > latest) {
        latest = readAt;
      }
    }
    const listened: FqListenRecord | null = FqAudioHistory.get(id);
    if (listened !== null && listened.updatedAt > latest) {
      latest = listened.updatedAt;
    }
    return latest;
  }

  /** 封面角标百分比 0..100（-1 无进度不显示）：
   *  小说/漫画走阅读进度（整书百分比）；短剧/漫剧走续播记录内保存的整剧百分比
   *  （(集下标 + 集内比例)/总集数，播放页保存时计算；旧记录未存则不显示，下次播放后补上）。 */
  private entryPercent(id: string, kind: string): number {
    if (kind === 'video' || kind === 'manju') {
      const progress: FqWatchedProgress | null = FqWatchedStore.progress(id);
      if (progress === null || progress.percent < 0) {
        return -1;
      }
      return progress.percent;
    }
    return FqReaderStore.getProgress(id).percent;
  }

  /** 相对时间文案（浏览历史副标题）。 */
  private relativeTime(ts: number): string {
    if (ts <= 0) {
      return fqKindLabel('book');
    }
    const diff: number = Date.now() - ts;
    if (diff < 60000) {
      return '刚刚';
    }
    if (diff < 3600000) {
      return `${Math.floor(diff / 60000)}分钟前`;
    }
    if (diff < 86400000) {
      return `${Math.floor(diff / 3600000)}小时前`;
    }
    if (diff < 7 * 86400000) {
      return `${Math.floor(diff / 86400000)}天前`;
    }
    const date: Date = new Date(ts);
    return `${date.getMonth() + 1}月${date.getDate()}日`;
  }

  private rowToMediaItem(row: ShelfRow): FqMediaItem {
    return new FqMediaItem(row.id, row.title, row.cover, '', '', '', row.kind, 0, '', '', '', 0);
  }

  /** 书架行 → 立体书架条目（封面走 backend 资源锚定；角标优先「有更新」，其次阅读进度）。 */
  private rowsToFxItems(rows: ShelfRow[]): FqShelfFxItem[] {
    const items: FqShelfFxItem[] = [];
    for (const row of rows) {
      const fx: FqShelfFxItem = new FqShelfFxItem();
      fx.id = row.id;
      fx.title = row.title;
      let subtitle: string = row.sub;
      if (row.percent >= 0) {
        subtitle = subtitle.length > 0 ? `${subtitle} · 已读${row.percent}%` : `已读${row.percent}%`;
      }
      fx.subtitle = subtitle;
      fx.cover = row.cover.length > 0 ? FqBackend.get().resourceUrl(row.cover) : '';
      if (row.hasUpdate) {
        fx.badge = '有更新';
      } else if (row.percent >= 0) {
        fx.badge = `${row.percent}%`;
      }
      items.push(fx);
    }
    return items;
  }

  /** 立体书架点击已选中书：按 id 找行并走统一打开逻辑（批量模式为切换勾选）。 */
  private onFxBookTap(item: FqShelfFxItem): void {
    const row: ShelfRow | undefined = this.holoRowMap.get(item.id);
    if (row !== undefined) {
      this.onRowTap(row);
    }
  }

  /** 立体书架长按条目：按 id 找行并进入批量多选。 */
  private onFxBookLongPress(item: FqShelfFxItem): void {
    const row: ShelfRow | undefined = this.holoRowMap.get(item.id);
    if (row !== undefined) {
      this.onRowLongPress(row);
    }
  }

  /** 封面角标文案：本地导入书 / 书旗 / 七猫 / Legado 书源来源；其余空。 */
  private rowChip(row: ShelfRow): string {
    if (FqLocalBookStore.isLocalBookId(row.id)) {
      return '本地书籍';
    }
    if (row.id.startsWith('shuqi:')) {
      return '书旗';
    }
    if (row.id.startsWith('qimao:')) {
      return '七猫';
    }
    if (fqIsLegadoShelfId(row.id)) {
      return '书源';
    }
    return '';
  }

  /** 筛选是否生效（类目/阅读状态/连载状态/来源任一非「全部」；分组选择由标签行表达，不计入筛选 pill）。 */
  private hasActiveFilter(): boolean {
    return this.currentTab === 0
      && (this.filterStatus !== 0 || this.filterSerial !== 0 || this.filterSource !== 0
        || this.filterKind !== 0);
  }

  /** 非分组维度筛选（类目/阅读状态/连载状态/来源 AND；creationStatus 为条目连载状态 0/1/4/-1）。 */
  private rowMatchesBaseFilter(id: string, kind: string, percent: number, creationStatus: number): boolean {
    // 类目：小说 = 其余 kind 归小说（fqKindLabel 同映射）
    if (this.filterKind !== 0 && fqKindLabel(kind) !== SHELF_FILTER_KIND_LABELS[this.filterKind]) {
      return false;
    }
    // 已看完 = 进度 ≥ 100；未看完 = 除已看完外全部（含无进度）
    if (this.filterStatus === 2 && percent < 100) {
      return false;
    }
    if (this.filterStatus === 1 && percent >= 100) {
      return false;
    }
    // 连载状态：取详情缓存 creationStatus；未知条目仅出现在「全部」
    if (this.filterSerial === 1 && creationStatus !== 1) {
      return false;
    }
    if (this.filterSerial === 2 && creationStatus !== 0) {
      return false;
    }
    if (this.filterSerial === 3 && creationStatus !== 4) {
      return false;
    }
    const isLocal: boolean = FqLocalBookStore.isLocalBookId(id);
    if (this.filterSource === 1 && !isLocal) {
      return false;
    }
    if (this.filterSource === 2 && isLocal) {
      return false;
    }
    return true;
  }

  /** 分组维度筛选（与 filterGroupId 联动；加锁分组仅在已通过验证进入该分组时可见）。 */
  private rowMatchesGroupFilter(id: string): boolean {
    const groupId: string = FqShelfGroupStore.groupOf(id);
    // 加锁分组的作品：仅在通过验证进入该分组（filterGroupId 命中）时可见，
    // 「全部」/其他分组/搜索结果中一律隐藏。
    if (groupId.length > 0 && groupId !== this.filterGroupId && FqShelfGroupStore.isLocked(groupId)) {
      return false;
    }
    // 未分组固定标签：只显示不属于任何分组的作品
    if (this.filterGroupId === SHELF_FILTER_GROUP_UNGROUPED) {
      if (groupId.length > 0) {
        return false;
      }
    } else if (this.filterGroupId.length > 0 && groupId !== this.filterGroupId) {
      return false;
    }
    return true;
  }

  /** 书架行是否通过当前组合筛选（基础筛选 + 分组筛选）。 */
  private rowMatchesFilter(id: string, kind: string, percent: number, creationStatus: number): boolean {
    return this.rowMatchesBaseFilter(id, kind, percent, creationStatus) && this.rowMatchesGroupFilter(id);
  }

  /** 筛选 pill 标签：默认「筛选」，生效时组合类目/阅读状态/连载状态/来源维度（分组选择由分组标签行表达，不进 pill 文案）。 */
  private filterPillLabel(): string {
    if (!this.hasActiveFilter()) {
      return '筛选';
    }
    const parts: string[] = [];
    if (this.filterKind !== 0) {
      parts.push(SHELF_FILTER_KIND_LABELS[this.filterKind]);
    }
    if (this.filterStatus === 1) {
      parts.push('未看完');
    }
    if (this.filterStatus === 2) {
      parts.push('已看完');
    }
    if (this.filterSerial === 1) {
      parts.push('连载中');
    }
    if (this.filterSerial === 2) {
      parts.push('已完结');
    }
    if (this.filterSource === 1) {
      parts.push('本地');
    }
    if (this.filterSource === 2) {
      parts.push('在线');
    }
    return parts.length > 0 ? parts.join(' · ') : '筛选';
  }

  /** 筛选 pill 文案最大宽度（vp）：实测区域宽 - 箭头/间距/内边距占用；未测量前给保守小值。 */
  private filterLabelMaxWidth(): number {
    if (this.filterAreaWidth <= 0) {
      return 60;
    }
    return Math.max(this.filterAreaWidth - 34, 40);
  }

  /** 筛选偏好持久化。 */
  private persistFilterPref(key: string, value: number | string): void {
    const pref: preferences.Preferences | null = this.layoutPref;
    if (pref === null) {
      return;
    }
    try {
      pref.putSync(key, value);
      pref.flush().catch((_error: BusinessError): void => {
        // 落盘失败不阻断
      });
    } catch (error) {
      // 忽略写入失败
    }
  }

  /** 筛选菜单：类目/阅读状态/连载状态/来源级联 + 清除筛选（分组选择走胶囊下方的分组标签行）。 */
  private openFilterMenu(): void {
    const items: Array<FqMenuItem> = [];

    const kindItem = new FqMenuItem();
    kindItem.label = this.filterKind === 0 ? '类目' : `类目 · ${SHELF_FILTER_KIND_LABELS[this.filterKind]}`;
    kindItem.subItems = this.buildFilterEnumSubItems(SHELF_FILTER_KIND_LABELS, this.filterKind,
      (mode: number): void => {
        this.setFilterKind(mode);
      });
    items.push(kindItem);

    const statusLabels: string[] = ['全部', '未看完', '已看完'];
    const statusItem = new FqMenuItem();
    statusItem.label = this.filterStatus === 0 ? '阅读状态'
      : `阅读状态 · ${statusLabels[this.filterStatus]}`;
    statusItem.subItems = this.buildFilterEnumSubItems(statusLabels, this.filterStatus,
      (mode: number): void => {
        this.setFilterStatus(mode);
      });
    items.push(statusItem);

    const serialItem = new FqMenuItem();
    serialItem.label = this.filterSerial === 0 ? '连载状态'
      : `连载状态 · ${SHELF_FILTER_SERIAL_LABELS[this.filterSerial]}`;
    serialItem.subItems = this.buildFilterEnumSubItems(SHELF_FILTER_SERIAL_LABELS, this.filterSerial,
      (mode: number): void => {
        this.setFilterSerial(mode);
      });
    items.push(serialItem);

    const sourceLabels: string[] = ['全部', '本地', '在线'];
    const sourceItem = new FqMenuItem();
    sourceItem.label = this.filterSource === 0 ? '来源' : `来源 · ${sourceLabels[this.filterSource]}`;
    sourceItem.subItems = this.buildFilterEnumSubItems(sourceLabels, this.filterSource,
      (mode: number): void => {
        this.setFilterSource(mode);
      });
    items.push(sourceItem);

    const clearItem = new FqMenuItem();
    clearItem.icon = $r('sys.symbol.xmark');
    clearItem.label = '清除筛选';
    clearItem.onAction = (): void => {
      FqMenu.dismiss();
      this.clearAllFilters();
    };
    items.push(clearItem);

    FqMenu.open(this.getUIContext(), SHELF_FILTER_ANCHOR_ID, items);
  }

  /** 清除全部筛选：类目/阅读状态/连载状态/来源还原默认值（含持久化）；分组选择由标签行表达，不受影响。 */
  private clearAllFilters(): void {
    let changed: boolean = false;
    if (this.filterKind !== 0) {
      this.filterKind = 0;
      this.persistFilterPref(SHELF_PREF_FILTER_KIND, 0);
      changed = true;
    }
    if (this.filterStatus !== 0) {
      this.filterStatus = 0;
      this.persistFilterPref(SHELF_PREF_FILTER_STATUS, 0);
      changed = true;
    }
    if (this.filterSerial !== 0) {
      this.filterSerial = 0;
      this.persistFilterPref(SHELF_PREF_FILTER_SERIAL, 0);
      changed = true;
    }
    if (this.filterSource !== 0) {
      this.filterSource = 0;
      this.persistFilterPref(SHELF_PREF_FILTER_SOURCE, 0);
      changed = true;
    }
    if (changed) {
      this.rebuildRows();
      this.showToast('已清除筛选');
    }
  }

  /** 状态/来源二级菜单（当前项打勾）。 */
  private buildFilterEnumSubItems(labels: string[], current: number,
    onPick: (mode: number) => void): Array<FqMenuItem> {
    const subItems: Array<FqMenuItem> = [];
    for (let mode: number = 0; mode < labels.length; mode++) {
      const sub = new FqMenuItem();
      sub.label = labels[mode];
      sub.endIcon = current === mode ? $r('sys.symbol.checkmark') : '';
      sub.onAction = (): void => {
        FqMenu.dismiss();
        onPick(mode);
      };
      subItems.push(sub);
    }
    return subItems;
  }

  private setFilterStatus(mode: number): void {
    if (this.filterStatus === mode) {
      return;
    }
    this.filterStatus = mode;
    this.persistFilterPref(SHELF_PREF_FILTER_STATUS, mode);
    this.rebuildRows();
  }

  private setFilterSerial(mode: number): void {
    if (this.filterSerial === mode) {
      return;
    }
    this.filterSerial = mode;
    // 显式切换连载档位时清会话缓存重读持久缓存（后台补全完成/详情刷新后状态可能变化）
    this.serialStatusMemo.clear();
    this.persistFilterPref(SHELF_PREF_FILTER_SERIAL, mode);
    this.rebuildRows();
  }

  /** 条目连载状态（0 完结 / 1 连载中 / 4 停更；-1 未知）：
   *  会话缓存 → 持久缓存（联网补全后落盘，内存级查询零读盘）。
   *  详情缓存与联网拉详情由后台队列 fetchSerialStatuses 补全，不在主线程同步读盘。 */
  private serialStatusOf(kind: string, id: string): number {
    const key: string = `${kind}:${id}`;
    const memo: number | undefined = this.serialStatusMemo.get(key);
    if (memo !== undefined) {
      return memo;
    }
    const status: number = FqSerialStatusStore.get(kind, id);
    this.serialStatusMemo.set(key, status);
    return status;
  }

  /** 无本地连载状态的在线条目：后台逐条补状态（详情缓存 → 联网拉详情）写入持久缓存并刷新列表；
   *  会话内每条只试一次（成功失败都记），书架 tab 专属、进行中防重入。 */
  private scheduleSerialFetch(unknowns: ShelfRow[]): void {
    if (this.currentTab !== 0 || this.serialFetching || unknowns.length === 0) {
      return;
    }
    const queue: ShelfRow[] = [];
    for (const row of unknowns) {
      const key: string = `${row.kind}:${row.id}`;
      if (this.serialFetchTried.has(key)) {
        continue;
      }
      this.serialFetchTried.add(key);
      queue.push(row);
    }
    if (queue.length === 0) {
      return;
    }
    this.serialFetching = true;
    this.fetchSerialStatuses(queue)
      .then((): void => {
        this.serialFetching = false;
        this.refreshData();
      });
  }

  /** 逐条补连载状态：先查详情缓存（曾打开过详情页的免请求；书旗/七猫走各自虚拟 kind + raw id），
   *  无缓存再联网拉详情（书旗走 shuqiBook，七猫走 qimaoBook，番茄走 bookDetail）。 */
  private async fetchSerialStatuses(queue: ShelfRow[]): Promise<void> {
    for (const row of queue) {
      if (this.currentTab !== 0) {
        return;
      }
      const shuqi: boolean = row.id.startsWith('shuqi:');
      const qimao: boolean = row.id.startsWith('qimao:');
      const rawId: string = shuqi
        ? row.id.substring('shuqi:'.length)
        : qimao ? row.id.substring('qimao:'.length) : row.id;
      const cacheKind: string = shuqi ? SHELF_SHUQI_CACHE_KIND
        : qimao ? SHELF_QIMAO_CACHE_KIND : row.kind;
      const cached: FqDetailCacheEntry | null = fqDetailCacheGet(cacheKind, rawId);
      if (cached !== null
        && (cached.detail.creationStatus === 0
          || cached.detail.creationStatus === 1
          || cached.detail.creationStatus === 4)) {
        this.applySerialStatus(row.kind, row.id, cached.detail.creationStatus);
        continue;
      }
      try {
        await FqBackend.get().start(getContext(this));
        if (shuqi) {
          const book: FqShuqiBook = await FqBackend.get().shuqiBook(rawId);
          const shuqiStatus: number = fqShuqiBookToDetail(book).creationStatus;
          if (shuqiStatus >= 0) {
            this.applySerialStatus(row.kind, row.id, shuqiStatus);
          }
        } else if (qimao) {
          const book: FqQimaoBook = await FqBackend.get().qimaoBook(rawId);
          const qimaoStatus: number = fqQimaoBookToDetail(book).creationStatus;
          if (qimaoStatus >= 0) {
            this.applySerialStatus(row.kind, row.id, qimaoStatus);
          }
        } else {
          const detail: FqBookDetail = await FqBackend.get().bookDetail(row.id, fqKindToTab(row.kind));
          if (detail.creationStatus === 0 || detail.creationStatus === 1 || detail.creationStatus === 4) {
            this.applySerialStatus(row.kind, row.id, detail.creationStatus);
          }
        }
      } catch (error) {
        // 单条失败跳过，不阻断队列（本轮已记 tried，不再重试）
      }
    }
  }

  /** 状态落盘持久缓存 + 更新会话缓存 + 重建列表（角标渐进出现）。 */
  private applySerialStatus(kind: string, id: string, status: number): void {
    FqSerialStatusStore.put(kind, id, status);
    this.serialStatusMemo.set(`${kind}:${id}`, status);
    this.rebuildRows();
  }

  /** 是否参与更新检测：章节类在线作品（番茄小说/漫画 + 书旗/七猫书籍）；
   *  本地导入书与剧集类（短剧/漫剧，集为单位）无章节更新概念，跳过。 */
  private isUpdateCheckable(entry: FqShelfItem): boolean {
    if (FqLocalBookStore.isLocalBookId(entry.id)) {
      return false;
    }
    return entry.id.startsWith('shuqi:') || entry.id.startsWith('qimao:')
      || entry.kind === 'book' || entry.kind === 'manga';
  }

  /** 检测书架更新：逐条拉最新章节总数，与上次检测基线比较，有增长打「有更新」角标
   *  （粘性：打开作品前不消失）；总数变化时进度角标按新总数重算。
   *  manual=菜单手动入口（带提示）；首次进书架页静默跑一次。 */
  private checkShelfUpdates(manual: boolean): void {
    if (this.updateChecking) {
      if (manual) {
        this.showToast('正在检测更新，请稍候');
      }
      return;
    }
    const targets: FqShelfItem[] = [];
    for (const entry of FqShelfStore.all()) {
      if (this.isUpdateCheckable(entry)) {
        targets.push(entry);
      }
    }
    if (targets.length === 0) {
      if (manual) {
        this.showToast('书架暂无可检测的作品');
      }
      return;
    }
    this.updateChecking = true;
    if (manual) {
      this.showToast('正在检测更新…');
    }
    this.runUpdateCheck(targets)
      .then((flagged: number): void => {
        this.updateChecking = false;
        if (manual) {
          this.showToast(flagged > 0 ? `检测完成：${flagged} 个作品有更新` : '检测完成：暂无更新');
          this.refreshData();
        }
      })
      .catch((_error: BusinessError): void => {
        this.updateChecking = false;
      });
  }

  /** 逐条检测（返回检测后仍有更新角标的作品数）。 */
  private async runUpdateCheck(targets: FqShelfItem[]): Promise<number> {
    let flagged: number = 0;
    for (const entry of targets) {
      const count: number = await this.fetchChapterCount(entry);
      if (count <= 0) {
        hilog.warn(0x0001, SHELF_LOG_TAG, `update check fetch empty: ${entry.kind}:${entry.id}`);
        continue;
      }
      const known: number = FqShelfUpdateStore.getCount(entry.kind, entry.id);
      const sticky: boolean = FqShelfUpdateStore.hasUpdate(entry.kind, entry.id);
      // 首次检测无基线时，用详情缓存（上次打开详情页时的章节数）作种子：
      // 书在功能上线前就更新过的场景也能比出增长打角标，而不是把新章节直接吞进基线
      const seed: number = known > 0 ? known : this.cachedChapterCountSeed(entry);
      const hasUpdate: boolean = sticky || (seed > 0 && count > seed);
      FqShelfUpdateStore.put(entry.kind, entry.id, count, hasUpdate);
      if (hasUpdate) {
        flagged++;
      }
      hilog.info(0x0001, SHELF_LOG_TAG,
        `update check ${entry.kind}:${entry.id} count=${count} seed=${seed} update=${hasUpdate}`);
      if (seed > 0 && count !== seed) {
        // 总章数变化：封面右上角进度角标按新总数重算
        this.refreshProgressPercent(entry.id, count);
        this.refreshData();
      }
    }
    hilog.info(0x0001, SHELF_LOG_TAG,
      `update check done: targets=${targets.length} flagged=${flagged}`);
    return flagged;
  }

  /** 首次检测的基线种子：详情缓存里的章节数（上次打开详情页时见到的总数；无缓存返回 0）。 */
  private cachedChapterCountSeed(entry: FqShelfItem): number {
    const shuqi: boolean = entry.id.startsWith('shuqi:');
    const qimao: boolean = entry.id.startsWith('qimao:');
    const rawId: string = shuqi ? entry.id.substring('shuqi:'.length)
      : qimao ? entry.id.substring('qimao:'.length) : entry.id;
    const cacheKind: string = shuqi ? SHELF_SHUQI_CACHE_KIND
      : qimao ? SHELF_QIMAO_CACHE_KIND : entry.kind;
    const cached: FqDetailCacheEntry | null = fqDetailCacheGet(cacheKind, rawId);
    return cached !== null ? cached.detail.serialCount : 0;
  }

  /** 拉取作品当前章节总数（失败返回 0）：书旗/七猫走各自书籍接口，
   *  番茄小说/漫画走 bookDetail（serial_count 即章节数）。 */
  private async fetchChapterCount(entry: FqShelfItem): Promise<number> {
    try {
      await FqBackend.get().start(getContext(this));
      if (entry.id.startsWith('shuqi:')) {
        const book: FqShuqiBook = await FqBackend.get().shuqiBook(entry.id.substring('shuqi:'.length));
        return book.chapterTotalNum;
      }
      if (entry.id.startsWith('qimao:')) {
        const book: FqQimaoBook = await FqBackend.get().qimaoBook(entry.id.substring('qimao:'.length));
        return book.chapterTotalNum;
      }
      const detail: FqBookDetail = await FqBackend.get().bookDetail(entry.id, fqKindToTab(entry.kind));
      return detail.serialCount;
    } catch (error) {
      // 单条失败跳过，不阻断队列
      return 0;
    }
  }

  /** 章节总数变化后重算整书百分比（进度角标同步刷新）：
   *  （章序 / 总章数）×100 取整，保留 updatedAt 不扰动「最近观看」排序；
   *  章内比例部分下次真实阅读时由阅读页补正。 */
  private refreshProgressPercent(id: string, totalChapters: number): void {
    if (totalChapters <= 0) {
      return;
    }
    const progress: FqReaderProgress = FqReaderStore.getProgress(id);
    if (progress.chapterIndex < 0) {
      return;
    }
    const percent: number = Math.min(100, Math.max(0,
      Math.round((progress.chapterIndex / totalChapters) * 100)));
    FqReaderStore.saveProgress(id, progress.chapterIndex, progress.domPos, percent,
      progress.updatedAt > 0 ? progress.updatedAt : 0);
  }

  private setFilterKind(mode: number): void {
    if (this.filterKind === mode) {
      return;
    }
    this.filterKind = mode;
    this.persistFilterPref(SHELF_PREF_FILTER_KIND, mode);
    this.rebuildRows();
  }

  private setFilterSource(mode: number): void {
    if (this.filterSource === mode) {
      return;
    }
    this.filterSource = mode;
    this.persistFilterPref(SHELF_PREF_FILTER_SOURCE, mode);
    this.rebuildRows();
  }

  private setFilterGroupId(groupId: string): void {
    if (this.filterGroupId === groupId) {
      return;
    }
    this.filterGroupId = groupId;
    this.persistFilterPref(SHELF_PREF_FILTER_GROUP, groupId);
    this.rebuildRows();
  }

  /** 新建分组（筛选菜单 / sheet 内共用）：命名弹窗内可选是否加锁。 */
  private promptCreateGroup(): void {
    DialogManager.InputShelfGroupName('新建分组', '', (name: string, locked: boolean): void => {
      const group: FqShelfGroup | null = FqShelfGroupStore.addGroup(name);
      if (group === null) {
        this.showToast('创建失败：名称重复或已达 50 组上限');
        return;
      }
      if (locked) {
        this.ensurePasswordAndLock(group);
      }
      if (this.groupSheetVisible && this.groupSheetMode === 'assign') {
        this.assignSelectedTo(group.id, group.name);
        return;
      }
      if (!locked) {
        this.showToast(`已创建分组「${group.name}」`);
      }
    }, true);
  }

  /** 打开分组管理 sheet。 */
  private openManageSheet(): void {
    this.exitGroupSortMode();
    this.exitGroupBatchMode();
    this.groupSheetMode = 'manage';
    this.sheetGroups = FqShelfGroupStore.all().slice();
    this.groupSheetVisible = true;
  }

  /** 打开多选归组 sheet。 */
  private openAssignSheet(): void {
    if (appState.batchSelectedIds.length === 0) {
      this.showToast('请先选择条目');
      return;
    }
    this.exitGroupSortMode();
    this.exitGroupBatchMode();
    this.groupSheetMode = 'assign';
    this.sheetGroups = FqShelfGroupStore.all().slice();
    this.groupSheetVisible = true;
  }

  /** 进入分组排序模式（排序操作即时持久化）。 */
  private enterGroupSortMode(): void {
    if (this.sheetGroups.length < 2) {
      this.showToast('至少需要 2 个分组才能排序');
      return;
    }
    this.exitGroupBatchMode();
    this.sortGroups = this.sheetGroups.slice();
    this.groupSortMode = true;
  }

  /** 退出分组排序模式（排序已即时落盘，直接退出）。 */
  private exitGroupSortMode(): void {
    this.groupSortMode = false;
    this.sortGroups = [];
  }

  /** 长按分组行进入批量模式（批量中长按切换勾选；进入/退出带淡入淡出动画）。 */
  private onGroupRowLongPress(group: FqShelfGroup): void {
    if (!this.groupBatchMode) {
      this.exitGroupSortMode();
      this.getUIContext().animateTo({ duration: 250, curve: Curve.EaseInOut }, (): void => {
        this.groupBatchMode = true;
        this.groupBatchIds = [group.id];
      });
      return;
    }
    this.toggleGroupBatch(group.id);
  }

  /** 批量勾选切换。 */
  private toggleGroupBatch(groupId: string): void {
    const next: string[] = this.groupBatchIds.slice();
    const idx: number = next.indexOf(groupId);
    if (idx === -1) {
      next.push(groupId);
    } else {
      next.splice(idx, 1);
    }
    this.groupBatchIds = next;
  }

  /** 退出分组批量模式（带淡出动画；非批量态直接返回）。 */
  private exitGroupBatchMode(): void {
    if (!this.groupBatchMode) {
      this.groupBatchIds = [];
      return;
    }
    this.getUIContext().animateTo({ duration: 250, curve: Curve.EaseInOut }, (): void => {
      this.groupBatchMode = false;
    });
    this.groupBatchIds = [];
  }

  /** 分组是否已全选（批量模式全选按钮文案/行为用）。 */
  private allGroupsBatchSelected(): boolean {
    return this.sheetGroups.length > 0 && this.groupBatchIds.length === this.sheetGroups.length;
  }

  /** 批量全选/取消全选。 */
  private toggleGroupBatchSelectAll(): void {
    if (this.allGroupsBatchSelected()) {
      this.groupBatchIds = [];
      return;
    }
    const ids: string[] = [];
    for (const group of this.sheetGroups) {
      ids.push(group.id);
    }
    this.groupBatchIds = ids;
  }

  /** 批量加锁所选分组（未锁的才加锁）。 */
  private batchLockSelectedGroups(): void {
    const ids: string[] = this.groupBatchIds.slice();
    if (ids.length === 0) {
      this.showToast('请先选择分组');
      return;
    }
    const targets: FqShelfGroup[] = [];
    for (const group of this.sheetGroups) {
      if (!group.locked && ids.indexOf(group.id) !== -1) {
        targets.push(group);
      }
    }
    if (targets.length === 0) {
      this.showToast('所选分组均已加锁');
      return;
    }
    DialogManager.ShowConfirm('加锁分组',
      `加锁后，进入分组需验证身份，组内作品将在书架、搜索和浏览历史中隐藏。确定为选中的 ${targets.length} 个分组加锁吗？`,
      '加锁', (): void => {
        this.ensurePasswordAndBatchLock(targets);
      });
  }

  /** 确保验证手段后批量加锁：系统凭据可用或已有应用内密码时直接加锁，
   *  否则等当前弹窗（确认/命名）关闭后再弹设置密码（避免弹窗键冲突）。 */
  private ensurePasswordAndBatchLock(targets: FqShelfGroup[]): void {
    if (FqGroupLock.systemAuthAvailable() || FqGroupLockStore.hasPassword()) {
      this.applyBatchLock(targets);
      return;
    }
    DialogManager.onDialogClosed = (): void => {
      DialogManager.ShowGroupPassword('设置分组密码', (pwd: string): void => {
        FqGroupLockStore.setPassword(pwd).then((ok: boolean): void => {
          if (!ok) {
            this.showToast('设置密码失败，分组暂未加锁');
            return;
          }
          this.applyBatchLock(targets);
        });
      });
    };
  }

  /** 执行批量加锁：正在查看的分组随加锁即刻退出（作品随加锁即刻隐藏）。 */
  private applyBatchLock(targets: FqShelfGroup[]): void {
    for (const group of targets) {
      FqShelfGroupStore.setLocked(group.id, true);
      if (this.filterGroupId === group.id) {
        this.setFilterGroupId('');
      }
    }
    this.exitGroupBatchMode();
    this.showToast(`已加锁 ${targets.length} 个分组`);
  }

  /** 批量取消加锁所选分组（已锁的才解锁；验证一次覆盖全部）。 */
  private batchUnlockSelectedGroups(): void {
    const ids: string[] = this.groupBatchIds.slice();
    if (ids.length === 0) {
      this.showToast('请先选择分组');
      return;
    }
    const targets: FqShelfGroup[] = [];
    for (const group of this.sheetGroups) {
      if (group.locked && ids.indexOf(group.id) !== -1) {
        targets.push(group);
      }
    }
    if (targets.length === 0) {
      this.showToast('所选分组均未加锁');
      return;
    }
    DialogManager.ShowConfirm('取消加锁',
      `取消加锁选中的 ${targets.length} 个分组后，组内作品将恢复在书架、搜索和浏览历史中显示。`,
      '取消加锁', (): void => {
        FqGroupLock.verifyGroupAccess((): void => {
          for (const group of targets) {
            FqShelfGroupStore.setLocked(group.id, false);
          }
          this.exitGroupBatchMode();
          this.showToast(`已取消 ${targets.length} 个分组的加锁`);
        }, (): void => {
          this.showToast('验证未通过');
        });
      }, '暂不');
  }

  /** 批量删除所选分组（含加锁分组时先验证，验证一次覆盖全部）。 */
  private batchDeleteSelectedGroups(): void {
    const ids: string[] = this.groupBatchIds.slice();
    if (ids.length === 0) {
      this.showToast('请先选择分组');
      return;
    }
    const targets: FqShelfGroup[] = [];
    let hasLocked: boolean = false;
    for (const group of this.sheetGroups) {
      if (ids.indexOf(group.id) !== -1) {
        targets.push(group);
        if (group.locked) {
          hasLocked = true;
        }
      }
    }
    if (hasLocked) {
      // 加锁分组删除需先验证（删除即解锁，未验证删除会绕过隐私保护）
      FqGroupLock.verifyGroupAccess((): void => {
        this.confirmBatchDeleteGroups(targets);
      }, (): void => {
        this.showToast('验证未通过');
      });
      return;
    }
    this.confirmBatchDeleteGroups(targets);
  }

  /** 批量删除分组确认弹窗。 */
  private confirmBatchDeleteGroups(targets: FqShelfGroup[]): void {
    DialogManager.ShowConfirm('删除分组', `删除选中的 ${targets.length} 个分组后，组内作品将回到未分组。`, '删除',
      (): void => {
        for (const group of targets) {
          FqShelfGroupStore.removeGroup(group.id);
          if (this.filterGroupId === group.id) {
            this.setFilterGroupId('');
          }
        }
        this.exitGroupBatchMode();
        this.showToast(`已删除 ${targets.length} 个分组`);
      });
  }

  /** 排序行上移/下移（越界忽略，即时落盘）。 */
  private moveSortGroup(index: number, delta: number): void {
    const target: number = index + delta;
    if (index < 0 || index >= this.sortGroups.length || target < 0 || target >= this.sortGroups.length) {
      return;
    }
    const next: FqShelfGroup[] = this.sortGroups.slice();
    const tmp: FqShelfGroup = next[index];
    next[index] = next[target];
    next[target] = tmp;
    this.applySortGroups(next);
  }

  /** 排序行跳转：弹「跳转排序」弹窗，确认后移到目标位。 */
  private openSortGroupJump(index: number): void {
    DialogManager.InputSortJump(index, this.sortGroups.length, (target: number): void => {
      this.moveSortGroupTo(index, target);
    });
  }

  /** 排序条目从 from 移到 to（0 基索引，即时落盘）。 */
  private moveSortGroupTo(from: number, to: number): void {
    if (from === to || from < 0 || from >= this.sortGroups.length
      || to < 0 || to >= this.sortGroups.length) {
      return;
    }
    const next: FqShelfGroup[] = this.sortGroups.slice();
    const item: FqShelfGroup = next.splice(from, 1)[0];
    next.splice(to, 0, item);
    this.applySortGroups(next);
    this.showToast(`已移动到第 ${to + 1} 位`);
  }

  /** 应用排序结果：同步排序/列表副本并立即落盘（排序即时持久化）。 */
  private applySortGroups(next: FqShelfGroup[]): void {
    this.sortGroups = next;
    this.sheetGroups = next.slice();
    const ids: string[] = [];
    for (const group of next) {
      ids.push(group.id);
    }
    FqShelfGroupStore.reorder(ids);
  }

  /** 多选所选移入指定分组（关闭 sheet + 退出多选）。 */
  private assignSelectedTo(groupId: string, groupName: string): void {
    const ids: string[] = appState.batchSelectedIds.slice();
    if (ids.length === 0) {
      this.groupSheetVisible = false;
      return;
    }
    const changed: number = FqShelfGroupStore.assign(ids, groupId);
    this.groupSheetVisible = false;
    this.exitBatchMode();
    this.showToast(changed > 0 ? `已将 ${changed} 本移入「${groupName}」` : '所选作品已在分组中');
    this.refreshData();
  }

  /** 多选所选移出分组。 */
  private removeSelectedFromGroup(): void {
    const ids: string[] = appState.batchSelectedIds.slice();
    if (ids.length === 0) {
      this.groupSheetVisible = false;
      return;
    }
    const changed: number = FqShelfGroupStore.assign(ids, '');
    this.groupSheetVisible = false;
    this.exitBatchMode();
    this.showToast(changed > 0 ? `已将 ${changed} 本移出分组` : '所选作品均未分组');
    this.refreshData();
  }

  /** 分组内仍在书架的书数（展示计数用）。 */
  private groupShelfCount(groupId: string): number {
    let count: number = 0;
    for (const entry of FqShelfStore.all()) {
      if (FqShelfGroupStore.groupOf(entry.id) === groupId) {
        count++;
      }
    }
    return count;
  }

  /** 分组标签排序：输入序号（1-N）把该分组移到目标位置。 */
  private openGroupTagSortDialog(group: FqShelfGroup): void {
    const groups: FqShelfGroup[] = FqShelfGroupStore.all();
    if (groups.length < 2) {
      this.showToast('至少需要 2 个分组才能排序');
      return;
    }
    let index: number = -1;
    for (let i: number = 0; i < groups.length; i++) {
      if (groups[i].id === group.id) {
        index = i;
        break;
      }
    }
    if (index < 0) {
      return;
    }
    DialogManager.InputSortJump(index, groups.length, (target: number): void => {
      this.moveGroupTagTo(group.id, target);
    });
  }

  /** 把分组移到目标序号（0 基索引，即时落盘）。 */
  private moveGroupTagTo(groupId: string, target: number): void {
    const groups: FqShelfGroup[] = FqShelfGroupStore.all().slice();
    let from: number = -1;
    for (let i: number = 0; i < groups.length; i++) {
      if (groups[i].id === groupId) {
        from = i;
        break;
      }
    }
    if (from < 0 || target < 0 || target >= groups.length || from === target) {
      return;
    }
    const next: FqShelfGroup[] = groups.slice();
    const moved: FqShelfGroup = next.splice(from, 1)[0];
    next.splice(target, 0, moved);
    const ids: string[] = [];
    for (const item of next) {
      ids.push(item.id);
    }
    FqShelfGroupStore.reorder(ids);
    this.sheetGroups = next.slice();
    this.showToast(`已移动到第 ${target + 1} 位`);
  }

  /** 分组菜单：重命名 / 排序（标签长按另带，紧接重命名下方）/ 加锁（取消加锁）/ 删除（管理 sheet 行点击、分组标签长按共用）。 */
  private openGroupManageMenu(group: FqShelfGroup, anchorId: string, withSort: boolean = false): void {
    const items: Array<FqMenuItem> = [];
    const renameItem = new FqMenuItem();
    renameItem.label = '重命名';
    renameItem.onAction = (): void => {
      FqMenu.dismiss();
      this.promptRenameGroup(group.id, group.name);
    };
    items.push(renameItem);
    if (withSort) {
      const sortItem = new FqMenuItem();
      sortItem.icon = $r('sys.symbol.text_and_arrow_down');
      sortItem.label = '排序';
      sortItem.onAction = (): void => {
        FqMenu.dismiss();
        this.openGroupTagSortDialog(group);
      };
      items.push(sortItem);
    }
    const lockItem = new FqMenuItem();
    lockItem.icon = group.locked ? $r('sys.symbol.lock_open') : $r('sys.symbol.lock');
    lockItem.label = group.locked ? '取消加锁' : '加锁';
    lockItem.onAction = (): void => {
      FqMenu.dismiss();
      if (group.locked) {
        this.unlockGroup(group);
      } else {
        this.lockGroup(group);
      }
    };
    items.push(lockItem);
    const deleteItem = new FqMenuItem();
    deleteItem.label = '删除分组';
    deleteItem.onAction = (): void => {
      FqMenu.dismiss();
      if (group.locked) {
        // 加锁分组删除需先验证（删除即解锁，未验证删除会绕过隐私保护）
        FqGroupLock.verifyGroupAccess((): void => {
          this.confirmDeleteGroup(group);
        }, (): void => {
          this.showToast('验证未通过');
        });
        return;
      }
      this.confirmDeleteGroup(group);
    };
    items.push(deleteItem);
    FqMenu.open(this.getUIContext(), anchorId, items);
  }

  /** 删除分组确认弹窗。 */
  private confirmDeleteGroup(group: FqShelfGroup): void {
    DialogManager.ShowConfirm('删除分组', `删除「${group.name}」后，组内作品将回到未分组。`, '删除',
      (): void => {
        FqShelfGroupStore.removeGroup(group.id);
        this.clearHoloGroupUnlocked(group.id);
        if (this.filterGroupId === group.id) {
          this.setFilterGroupId('');
        }
        this.showToast('已删除分组');
      });
  }

  /** 分组加锁：先弹确认弹窗，确认后确保验证手段再加锁。 */
  private lockGroup(group: FqShelfGroup): void {
    DialogManager.ShowConfirm('加锁分组',
      `加锁「${group.name}」后，进入分组需验证身份，组内作品将在书架、搜索和浏览历史中隐藏。需要解锁时长按分组标签，选「取消加锁」并验证即可。`,
      '加锁', (): void => {
        this.ensurePasswordAndLock(group);
      });
  }

  /** 确保验证手段后加锁：系统凭据可用或已有应用内密码时直接加锁，
   *  否则等当前弹窗（确认/命名）关闭后再弹设置密码（避免弹窗键冲突）。 */
  private ensurePasswordAndLock(group: FqShelfGroup): void {
    if (FqGroupLock.systemAuthAvailable() || FqGroupLockStore.hasPassword()) {
      // 加锁前先验证身份（与取消加锁一致，避免未验证直接上锁）
      FqGroupLock.verifyGroupAccess((): void => {
        this.applyGroupLock(group);
      }, (): void => {
        this.showToast('验证未通过');
      });
      return;
    }
    DialogManager.onDialogClosed = (): void => {
      DialogManager.ShowGroupPassword('设置分组密码', (pwd: string): void => {
        FqGroupLockStore.setPassword(pwd).then((ok: boolean): void => {
          if (!ok) {
            this.showToast('设置密码失败，分组暂未加锁');
            return;
          }
          this.applyGroupLock(group);
        });
      });
    };
  }

  /** 执行加锁：正在查看该分组时立即退出（作品随加锁即刻隐藏）。 */
  private applyGroupLock(group: FqShelfGroup): void {
    FqShelfGroupStore.setLocked(group.id, true);
    this.clearHoloGroupUnlocked(group.id);
    if (this.filterGroupId === group.id) {
      this.setFilterGroupId('');
    }
    if (this.layout === 3) {
      this.rebuildRows();
    }
    this.showToast(`已加锁「${group.name}」`);
  }

  /** 取消分组加锁：先弹确认弹窗，确认后验证（系统凭据优先，应用内密码兜底）。 */
  private unlockGroup(group: FqShelfGroup): void {
    DialogManager.ShowConfirm('取消加锁',
      `取消加锁「${group.name}」后，组内作品将恢复在书架、搜索和浏览历史中显示。`,
      '取消加锁', (): void => {
        FqGroupLock.verifyGroupAccess((): void => {
          FqShelfGroupStore.setLocked(group.id, false);
          this.clearHoloGroupUnlocked(group.id);
          if (this.layout === 3) {
            this.rebuildRows();
          }
          this.showToast(`已取消「${group.name}」的加锁`);
        }, (): void => {
          this.showToast('验证未通过');
        });
      }, '暂不');
  }

  /** 进入分组：加锁分组每次进入都需重新验证。 */
  private requestEnterGroup(group: FqShelfGroup): void {
    if (!group.locked) {
      this.setFilterGroupId(group.id);
      return;
    }
    FqGroupLock.verifyGroupAccess((): void => {
      this.setFilterGroupId(group.id);
    }, (): void => {
      this.showToast('验证未通过');
    });
  }

  private promptRenameGroup(id: string, name: string): void {
    DialogManager.InputShelfGroupName('重命名分组', name, (next: string, _locked: boolean): void => {
      if (!FqShelfGroupStore.renameGroup(id, next)) {
        this.showToast('重命名失败：名称重复或超出长度限制');
        return;
      }
      this.showToast('已重命名');
    });
  }

  /** 分组 sheet（assign 归组 / manage 管理，共用单 bindSheet）。
   *  HDS 标题栏菜单为挂载期静态配置（结构变更不重应用，同 FqCacheSheet）：
   *  按 mode 走 if/else 分支整树重建，右上角按钮组随模式正确挂载——
   *  manage = 新建/排序/关闭，assign = 新建/移出分组/关闭（公共 FqGroupPickSheet）。 */
  @Builder
  private GroupSheetBuilder() {
    if (this.groupSheetMode === 'assign') {
      this.GroupSheetHost()
    } else {
      this.GroupSheetHost()
    }
  }

  /** sheet 宿主（靠 if/else 分支互换强制整树重建：assign = 公共选分组 sheet，manage = CommonSheet）。 */
  @Builder
  private GroupSheetHost() {
    if (this.groupSheetMode === 'assign') {
      FqGroupPickSheet({
        sheetTitle: '移入分组',
        showRemove: true,
        pick: (groupId: string, groupName: string): void => {
          this.assignSelectedTo(groupId, groupName);
        },
        removeClick: (): void => {
          this.removeSelectedFromGroup();
        },
        addClick: (): void => {
          this.promptCreateGroup();
        },
        closeClick: (): void => {
          this.exitGroupSortMode();
          this.exitGroupBatchMode();
          this.groupSheetVisible = false;
        },
      })
    } else {
      CommonSheet({
        sheetTitle: '分组管理',
        showAdd: true,
        addClick: (): void => {
          this.promptCreateGroup();
        },
        showOrder: true,
        orderActive: this.groupSortMode,
        orderClick: (): void => {
          if (this.groupSortMode) {
            this.exitGroupSortMode();
          } else {
            this.enterGroupSortMode();
          }
        },
        showClose: true,
        closeClick: (): void => {
          this.exitGroupSortMode();
          this.exitGroupBatchMode();
          this.groupSheetVisible = false;
        },
      }) {
        Stack({ alignContent: Alignment.Bottom }) {
          List() {
            if (this.groupSortMode) {
              ForEach(this.sortGroups, (group: FqShelfGroup, index: number) => {
                ListItem() {
                  Row({ space: 12 }) {
                    Text((index + 1).toString())
                      .fontSize(13)
                      .fontColor($r('sys.color.font_tertiary'))
                      .width(20)
                      .textAlign(TextAlign.Center)
                    Text(group.name)
                      .fontSize(15)
                      .fontColor($r('sys.color.font_primary'))
                      .maxLines(1)
                      .textOverflow({ overflow: TextOverflow.Ellipsis })
                      .layoutWeight(1)
                    SymbolGlyph($r('sys.symbol.chevron_up'))
                      .fontSize(14)
                      .fontColor([$r('sys.color.icon_secondary')])
                      .onClick(() => {
                        this.moveSortGroup(index, -1);
                      })
                    SymbolGlyph($r('sys.symbol.chevron_down'))
                      .fontSize(14)
                      .fontColor([$r('sys.color.icon_secondary')])
                      .onClick(() => {
                        this.moveSortGroup(index, 1);
                      })
                    SymbolGlyph($r('sys.symbol.arrow_left_arrow_right'))
                      .fontSize(14)
                      .fontColor([$r('sys.color.icon_secondary')])
                      .onClick(() => {
                        this.openSortGroupJump(index);
                      })
                  }
                  .width('100%')
                  .height(52)
                  .padding({ left: 20, right: 20 })
                }
              }, (group: FqShelfGroup, index: number): string => group.id + '_' + index.toString())
            } else {
              ForEach(this.sheetGroups, (group: FqShelfGroup) => {
                ListItem() {
                  Row() {
                    if (this.groupBatchMode) {
                      SymbolGlyph(this.groupBatchIds.indexOf(group.id) !== -1
                        ? $r('sys.symbol.checkmark_circle_fill') : $r('sys.symbol.circle'))
                        .fontSize(22)
                        .fontColor([this.groupBatchIds.indexOf(group.id) !== -1
                          ? appState.accentColor : $r('sys.color.icon_tertiary')])
                        .margin({ right: 12 })
                        .transition(TransitionEffect.OPACITY)
                    }
                    Column({ space: 2 }) {
                      Row({ space: 4 }) {
                        Text(group.name)
                          .fontSize(15)
                          .fontColor($r('sys.color.font_primary'))
                          .maxLines(1)
                          .textOverflow({ overflow: TextOverflow.Ellipsis })
                        if (group.locked) {
                          SymbolGlyph($r('sys.symbol.lock'))
                            .fontSize(11)
                            .fontColor([$r('sys.color.icon_tertiary')])
                        }
                      }
                      Text(`${this.groupShelfCount(group.id)} 本`)
                        .fontSize(12)
                        .fontColor($r('sys.color.font_secondary'))
                    }
                    .layoutWeight(1)
                    .alignItems(HorizontalAlign.Start)
                    if (!this.groupBatchMode) {
                      SymbolGlyph($r('sys.symbol.chevron_right'))
                        .fontSize(12)
                        .fontColor([$r('sys.color.icon_tertiary')])
                        .transition(TransitionEffect.OPACITY)
                    }
                  }
                  .width('100%')
                  .constraintSize({ minHeight: 52 })
                  .padding({ top: 6, bottom: 6, left: 20, right: 20 })
                  .id(SHELF_GROUP_ROW_ANCHOR_PREFIX + group.id)
                  .onClick(() => {
                    if (this.groupBatchMode) {
                      this.toggleGroupBatch(group.id);
                    } else {
                      this.openGroupManageMenu(group, SHELF_GROUP_ROW_ANCHOR_PREFIX + group.id);
                    }
                  })
                  .gesture(LongPressGesture()
                    .onAction((): void => {
                      this.onGroupRowLongPress(group);
                    }))
                }
              // key 含名称/加锁位：锁与重命名即时刷新（仅 id 相同会被 ForEach 复用旧行不重渲染）
              }, (group: FqShelfGroup): string => group.id + '_' + group.name + (group.locked ? '_1' : '_0'))

              if (this.sheetGroups.length === 0) {
                ListItem() {
                  Text('还没有分组')
                    .fontSize(13)
                    .fontColor($r('sys.color.font_secondary'))
                    .width('100%')
                    .textAlign(TextAlign.Center)
                    .padding({ top: 24, bottom: 24 })
                }
              }
            }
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
          .contentEndOffset(appState.bottomRect + (this.groupBatchMode ? SHELF_GROUP_BATCH_BAR_HEIGHT : 0))

          // 批量模式底部操作栏（公共 FqBatchBar：按钮 ForEach，超出 4 个自动多排）
          if (this.groupBatchMode) {
            FqBatchBar({
              countText: `已选 ${this.groupBatchIds.length} 个分组`,
              actions: this.groupBatchBarActions(),
              onCancel: (): void => {
                this.exitGroupBatchMode();
              },
            })
          }
        }
        .width('100%')
        .height('100%')
      }
    }
  }

  /** titleBar 菜单按钮：添加（导入本地书籍）+ 搜索 + 更多。 */
  private titleMenus(): Array<HdsNavigationMenuItemOptions> {    const add: HdsNavigationMenuItemOptions = {
      content: {
        icon: $r('sys.symbol.plus'),
        label: '添加',
        action: (): void => {
          this.importLocalBook();
        }
      }
    };
    const search: HdsNavigationMenuItemOptions = {
      content: {
        icon: $r('sys.symbol.magnifyingglass'),
        label: '搜索',
        action: (): void => {
          this.toggleSearchBox();
        }
      }
    };
    const menu: HdsNavigationMenuItemOptions = {
      content: {
        icon: $r('sys.symbol.dot_grid_2x2'),
        label: '更多',
        action: (): void => {
          this.openMoreMenu();
        }
      }
    };
    return [add, search, menu];
  }

  /** 导入本地 TXT 书籍（选择器取消无提示）。 */
  private async importLocalBook(): Promise<void> {
    if (this.importing) {
      return;
    }
    this.importing = true;
    try {
      const item: FqShelfItem | null = await FqLocalBookStore.pickAndImport(getContext(this));
      if (item === null) {
        return;
      }
      // 幂等入架：同文件重复导入复用同一本书（进度/已读保留），不产生重复条目
      const added: boolean = FqShelfStore.addIfAbsent(item);
      if (this.currentTab !== 0) {
        this.switchTab(0);
      }
      this.refreshData();
      this.showToast(added ? `已导入《${item.title}》` : `《${item.title}》已在书架，继续上次进度`);
      if (item.cover.length > 0) {
        // EPUB 内嵌封面：重复导入时补齐旧条目（旧版本导入的本地书无封面）
        if (!added) {
          FqShelfStore.updateCover(item.id, item.cover);
          this.refreshData();
        }
      } else {
        // 导入后按书名网络匹配封面（命中回填书架条目，失败保持图标占位）
        this.matchLocalBookCover(item.id, item.title);
      }
    } catch (error) {
      const err: BusinessError = error as BusinessError;
      this.showToast(`导入失败：${err.message.length > 0 ? err.message : '请重试'}`);
    } finally {
      this.importing = false;
    }
  }

  private showToast(message: string): void {
    this.getUIContext().getPromptAction().showToast({ message: message, duration: 2000 });
  }

  /** 书架内无封面本地书批量匹配（进入页面时补齐历史导入的匹配机会）。 */
  private matchUncoveredLocalBooks(): void {
    for (const entry of FqShelfStore.all()) {
      if (FqLocalBookStore.isLocalBookId(entry.id) && entry.cover.length === 0) {
        this.matchLocalBookCover(entry.id, entry.title);
      }
    }
  }

  /** 本地书封面网络匹配：按书名搜小说源，命中同名作品则取封面回填书架条目。
   *  会话内每本只试一次（coverMatchTried 去重），失败静默保持图标占位。 */
  private async matchLocalBookCover(id: string, title: string): Promise<void> {
    if (title.trim().length === 0 || this.coverMatchTried.has(id)) {
      return;
    }
    this.coverMatchTried.add(id);
    try {
      await FqBackend.get().start(getContext(this));
      const tabs: FqSearchTab[] = await FqBackend.get().searchTabs(title.trim(), 3, 0);
      for (const tab of tabs) {
        for (const media of tab.items) {
          if (media.kind !== 'book' || media.cover.length === 0) {
            continue;
          }
          if (media.title.trim() === title.trim()) {
            if (FqShelfStore.updateCover(id, media.cover)) {
              this.showToast(`已匹配《${title}》封面`);
            }
            return;
          }
        }
      }
    } catch (error) {
      // 匹配失败保持图标占位（本会话不再重试）
    }
  }

  /** 更多菜单：视图方式 + 排序方式（书架 tab）+ 离线缓存 + 清空（按 tab 区分）。 */
  private openMoreMenu(): void {
    const items: Array<FqMenuItem> = [];

    // 视图方式（两 tab 共享）：级联二级菜单
    const viewItem = new FqMenuItem();
    viewItem.label = '视图方式';
    viewItem.subItems = this.buildViewSubItems();
    items.push(viewItem);

    // 排序方式（仅书架 tab）：级联二级菜单
    if (this.currentTab === 0) {
      const sortItem = new FqMenuItem();
      sortItem.label = '排序方式';
      sortItem.subItems = this.buildSortSubItems();
      items.push(sortItem);
    }

    // 分组操作（仅书架 tab）：新建分组 / 管理分组
    if (this.currentTab === 0) {
      const groupOpItem = new FqMenuItem();
      groupOpItem.label = '分组操作';
      groupOpItem.subItems = this.buildGroupOpSubItems();
      items.push(groupOpItem);
    }

    const offlineItem = new FqMenuItem();
    offlineItem.icon = $r('sys.symbol.download');
    offlineItem.label = '离线缓存';
    offlineItem.onAction = (): void => {
      FqMenu.dismiss();
      NavPathUtils.push(ROUTE_CACHE_MANAGE);
    };
    items.push(offlineItem);

    // 检测更新（仅书架 tab）：检测书内/漫画有没有新章节
    if (this.currentTab === 0) {
      const updateItem = new FqMenuItem();
      updateItem.icon = $r('sys.symbol.arrow_2_circlepath');
      updateItem.label = '检测更新';
      updateItem.onAction = (): void => {
        FqMenu.dismiss();
        this.checkShelfUpdates(true);
      };
      items.push(updateItem);
    }

    // 整架分享：当前书架全量作品生成书单链接（目标端打开直接导入书架）
    if (this.currentTab === 0) {
      const shareItem = new FqMenuItem();
      shareItem.icon = $r('sys.symbol.share');
      shareItem.label = '分享书架';
      shareItem.onAction = (): void => {
        FqMenu.dismiss();
        this.shareWholeShelf();
      };
      items.push(shareItem);
    }

    const clearItem = new FqMenuItem();
    clearItem.icon = $r('sys.symbol.trash');
    clearItem.label = this.currentTab === 0 ? '清空书架' : '清空浏览历史';
    clearItem.onAction = (): void => {
      FqMenu.dismiss();
      this.confirmClearCurrentTab();
    };
    items.push(clearItem);

    FqMenu.open(this.getUIContext(), SHELF_MORE_ANCHOR_ID, items);
  }

  /** 分组操作二级菜单：新建分组 + 管理分组。 */
  private buildGroupOpSubItems(): Array<FqMenuItem> {
    const subItems: Array<FqMenuItem> = [];
    const createSub = new FqMenuItem();
    createSub.label = '新建分组';
    createSub.onAction = (): void => {
      FqMenu.dismiss();
      this.promptCreateGroup();
    };
    subItems.push(createSub);
    const manageSub = new FqMenuItem();
    manageSub.label = '管理分组';
    manageSub.onAction = (): void => {
      FqMenu.dismiss();
      this.openManageSheet();
    };
    subItems.push(manageSub);
    return subItems;
  }

  /** 切换预览方式（两 tab 共享，持久化）。 */
  private setLayout(layout: number): void {
    if (this.layout === layout) {
      return;
    }
    if (layout === 3 && appState.isBatchMode) {
      this.exitBatchMode();
    }
    this.getUIContext().animateTo({ duration: 220, curve: Curve.EaseOut }, (): void => {
      this.layout = layout;
    });
    this.rebuildRows();
    const pref: preferences.Preferences | null = this.layoutPref;
    if (pref !== null) {
      try {
        pref.putSync(SHELF_PREF_LAYOUT, layout);
        pref.flush().catch((_error: BusinessError): void => {
          // 落盘失败不阻断
        });
      } catch (error) {
        // 忽略写入失败
      }
    }
  }

  /** 视图方式二级菜单（4 项，当前项打勾）。 */
  private buildViewSubItems(): Array<FqMenuItem> {
    const labels: string[] = ['网格视图', '双列卡片', '列表视图', '立体书架'];
    const subItems: Array<FqMenuItem> = [];
    for (let layout: number = 0; layout < labels.length; layout++) {
      const sub = new FqMenuItem();
      sub.label = labels[layout];
      sub.endIcon = this.layout === layout ? $r('sys.symbol.checkmark') : '';
      sub.onAction = (): void => {
        FqMenu.dismiss();
        this.setLayout(layout);
      };
      subItems.push(sub);
    }
    return subItems;
  }

  /** 排序方式二级菜单（8 项，当前项打勾）。 */
  private buildSortSubItems(): Array<FqMenuItem> {
    const labels: string[] = ['名称（正序）', '名称（倒序）', '进度（正序）', '进度（倒序）',
      '最近观看（正序）', '最近观看（倒序）', '加入时间（正序）', '加入时间（倒序）'];
    const subItems: Array<FqMenuItem> = [];
    for (let mode: number = 0; mode < labels.length; mode++) {
      const sub = new FqMenuItem();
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

  /** 切换书架排序（持久化，浏览历史不排序保持原序）。 */
  private setSortMode(mode: number): void {
    if (this.sortMode === mode) {
      return;
    }
    this.sortMode = mode;
    this.rebuildRows();
    const pref: preferences.Preferences | null = this.layoutPref;
    if (pref !== null) {
      try {
        pref.putSync(SHELF_PREF_SORT, mode);
        pref.flush().catch((_error: BusinessError): void => {
          // 落盘失败不阻断
        });
      } catch (error) {
        // 忽略写入失败
      }
    }
  }

  /** 书架排序比较器：按 sortMode 分发，同值按加入顺序稳定排列。 */
  private compareShelfEntries(a: ShelfSortEntry, b: ShelfSortEntry): number {
    switch (this.sortMode) {
      case 0:
        return this.stableByAdded(a, b, this.compareChineseTitle(a.row.title, b.row.title));
      case 1:
        return this.stableByAdded(a, b, this.compareChineseTitle(b.row.title, a.row.title));
      case 2:
        return this.stableByAdded(a, b, this.sortPercent(a) - this.sortPercent(b));
      case 3:
        return this.stableByAdded(a, b, this.sortPercent(b) - this.sortPercent(a));
      case 4:
        return this.compareByVisited(a, b, a.visitedAt - b.visitedAt);
      case 5:
        return this.compareByVisited(a, b, b.visitedAt - a.visitedAt);
      case 7:
        return b.addedIndex - a.addedIndex;
      default:
        return a.addedIndex - b.addedIndex;
    }
  }

  /** 名称排序按中文拼音序比较（zh 区域规则，非中文字符跟随系统规则）。 */
  private compareChineseTitle(a: string, b: string): number {
    return a.localeCompare(b, 'zh-Hans-CN');
  }

  /** 排序用进度（无进度视作 0）。 */
  private sortPercent(entry: ShelfSortEntry): number {
    return entry.row.percent < 0 ? 0 : entry.row.percent;
  }

  /** 同值按加入顺序稳定排列。 */
  private stableByAdded(a: ShelfSortEntry, b: ShelfSortEntry, cmp: number): number {
    return cmp !== 0 ? cmp : a.addedIndex - b.addedIndex;
  }

  /** 最近观看排序：从未浏览过的条目两种方向都排在末尾，其余按时间。 */
  private compareByVisited(a: ShelfSortEntry, b: ShelfSortEntry, cmp: number): number {
    if (a.visitedAt <= 0 && b.visitedAt <= 0) {
      return a.addedIndex - b.addedIndex;
    }
    if (a.visitedAt <= 0) {
      return 1;
    }
    if (b.visitedAt <= 0) {
      return -1;
    }
    return cmp !== 0 ? cmp : a.addedIndex - b.addedIndex;
  }

  /** 清空确认（按当前 tab：书架 / 浏览历史；共用确认弹窗）。 */
  private confirmClearCurrentTab(): void {
    const isShelf: boolean = this.currentTab === 0;
    let shelfHasLocal: boolean = false;
    if (isShelf) {
      for (const entry of FqShelfStore.all()) {
        if (FqLocalBookStore.isLocalBookId(entry.id)) {
          shelfHasLocal = true;
          break;
        }
      }
    }
    DialogManager.ShowConfirm(
      isShelf ? '清空书架' : '清空浏览历史',
      isShelf
        ? (shelfHasLocal ? '确定要清空书架全部作品吗？本地导入书的文件将一并删除，此操作不可恢复。'
          : '确定要清空书架全部作品吗？此操作不可恢复。')
        : '确定要清空全部浏览历史吗？此操作不可恢复。',
      '清空',
      (): void => {
        if (isShelf) {
          const ids: string[] = [];
          for (const entry of FqShelfStore.all()) {
            ids.push(entry.id);
          }
          FqLocalBookStore.deleteBooks(ids);
          FqShelfStore.removeByIds(ids);
          fqLegadoShelf().removeByIds(ids);
          FqShelfGroupStore.removeAssignments(ids);
        } else {
          FqBrowseStore.clear();
        }
        if (appState.isBatchMode) {
          this.exitBatchMode();
        }
        this.refreshData();
      }
    );
  }

  /** 展开/收起标题栏搜索框（收起时清空关键词恢复全部）。 */
  private toggleSearchBox(): void {
    this.getUIContext().animateTo({ duration: 250, curve: Curve.EaseInOut }, (): void => {
      this.showSearchBox = !this.showSearchBox;
    });
    if (!this.showSearchBox) {
      this.searchKeyword = '';
      this.searchInput = '';
      this.rebuildRows();
      return;
    }
    // 展开后请求焦点呼出软键盘（延时等待插槽挂载与展开过渡完成）
    const focusController = this.getUIContext().getFocusController();
    setTimeout((): void => {
      try {
        focusController.requestFocus(SHELF_SEARCH_FOCUS_ID);
      } catch (e) {
        // 组件未挂载时忽略
      }
    }, 320);
    if ((this.scroller.currentOffset()?.yOffset ?? 0) !== 0) {
      this.scroller.scrollTo({
        xOffset: 0,
        yOffset: -this.listTopInset(),
        animation: { duration: 250, curve: Curve.EaseOut }
      });
    }
  }

  /** 切换「书架/浏览历史」胶囊（滑块位移动画 + 列表回顶 + 退出多选）。 */
  private switchTab(index: number): void {
    if (this.currentTab === index) {
      return;
    }
    this.resetHoloUnlocked();
    if (appState.isBatchMode) {
      this.exitBatchMode();
    }
    // 切到浏览历史时分组标签行（36vp）收起，contentStartOffset 变小会让内容瞬间上跳；
    // 先以反向 translate 抵消这一跳，再随切换动画平滑归零，让内容"平顺移上去"而不是突兀跳变
    const slideDelta: number = this.titleExtraHeight() - this.titleExtraHeightFor(index);
    if (slideDelta > 0) {
      this.listSlideVp = slideDelta;
      setTimeout((): void => {
        if (this.currentTab !== index) {
          this.listSlideVp = 0;
          return;
        }
        this.getUIContext().animateTo({ duration: 250, curve: Curve.EaseInOut }, (): void => {
          this.listSlideVp = 0;
        });
      }, 16);
    }
    this.getUIContext().animateTo({ duration: 250, curve: Curve.EaseInOut }, (): void => {
      this.currentTab = index;
    });
    // 有分组时 titleExtraHeight 随 tab 变化 → HDS 重建 bottomBuilder（滑块节点重建），
    // 等重建完成后再改滑块位置，由 .animation 做补间；无重建时同样正常补间。
    setTimeout((): void => {
      if (this.currentTab !== index) {
        return;
      }
      if (this.sliderTab !== this.currentTab) {
        this.sliderTab = this.currentTab;
      }
      // 回顶必须等扩展区（分组标签行显隐）与 listTopInset 更新后再对齐：
      // 立即 scrollEdge 会按旧避让高度被钳制，切回书架时新分组标签行会压住首行内容
      this.scrollToTopNow();
      setTimeout((): void => {
        if (this.currentTab === index) {
          this.scrollToTopNow();
        }
      }, 120);
    }, 32);
    this.rebuildRows();
  }

  /** 列表对齐真实顶部（与双击回顶/展开搜索框同口径：yOffset = -listTopInset）；已对齐则不重复滚动。 */
  private scrollToTopNow(): void {
    const topOffset: number = -this.listTopInset();
    if (Math.abs((this.scroller.currentOffset()?.yOffset ?? 0) - topOffset) < 0.5) {
      return;
    }
    this.scroller.scrollTo({
      xOffset: 0,
      yOffset: topOffset,
      animation: { duration: 200, curve: Curve.EaseOut },
    });
  }

  private onRowTap(row: ShelfRow): void {
    if (appState.isBatchMode) {
      this.toggleSelected(row.id);
      return;
    }
    // 打开作品即视为已查看更新：清除「有更新」角标（章节基线保留）
    if (FqShelfUpdateStore.hasUpdate(row.kind, row.id)) {
      FqShelfUpdateStore.clearUpdate(row.kind, row.id);
      this.rebuildRows();
    }
    this.openDetail(row);
  }

  /** 长按进入多选（多选中长按切换勾选）。 */
  private onRowLongPress(row: ShelfRow): void {
    if (!appState.isBatchMode) {
      this.enterBatchMode(row.id);
      return;
    }
    this.toggleSelected(row.id);
  }

  /** 进入多选（appState 单源 + key 稳定 + V2 参数绑定：列表原地淡入勾选态，不重载数据源）。 */
  private enterBatchMode(firstId: string): void {
    appState.batchSelectedIds = [firstId];
    this.getUIContext().animateTo({ duration: 250, curve: Curve.EaseInOut }, (): void => {
      appState.isBatchMode = true;
    });
  }

  /** 退出多选（animateTo 包裹：勾选圈/角标淡出，不重载数据源）。 */
  private exitBatchMode(): void {
    this.getUIContext().animateTo({ duration: 250, curve: Curve.EaseInOut }, (): void => {
      appState.isBatchMode = false;
    });
    appState.batchSelectedIds = [];
  }

  private isSelectedId(id: string): boolean {
    return appState.batchSelectedIds.indexOf(id) !== -1;
  }

  /** 勾选切换（batchSelected 整体替换驱动 V2 参数绑定原地刷新，不重载）。 */
  private toggleSelected(id: string): void {
    const next: string[] = appState.batchSelectedIds.slice();
    const idx: number = next.indexOf(id);
    if (idx === -1) {
      next.push(id);
    } else {
      next.splice(idx, 1);
    }
    appState.batchSelectedIds = next;
  }

  private allSelected(): boolean {
    return this.visibleCount > 0 && appState.batchSelectedIds.length === this.visibleCount;
  }

  /** 分组管理批量操作按钮（公共 FqBatchBar：4 个单排均分）。 */
  private groupBatchBarActions(): FqBatchBarAction[] {
    return [
      new FqBatchBarAction('selectAll', this.allGroupsBatchSelected() ? '取消全选' : '全选', false,
        (): void => {
          this.toggleGroupBatchSelectAll();
        }),
      new FqBatchBarAction('lock', '加锁', false,
        (): void => {
          this.batchLockSelectedGroups();
        }),
      new FqBatchBarAction('unlock', '取消加锁', false,
        (): void => {
          this.batchUnlockSelectedGroups();
        }),
      new FqBatchBarAction('delete', '删除', false,
        (): void => {
          this.batchDeleteSelectedGroups();
        }),
    ];
  }

  /** 书架/浏览历史批量操作按钮（公共 FqBatchBar：≤4 单排，超出多排）。 */
  private batchBarActions(): FqBatchBarAction[] {
    const actions: FqBatchBarAction[] = [
      new FqBatchBarAction('selectAll', this.allSelected() ? '取消全选' : '全选', true,
        (): void => {
          this.toggleSelectAll();
        }),
      new FqBatchBarAction('share', '分享', false,
        (): void => {
          this.shareBatchSelected();
        }),
    ];
    if (this.currentTab === 0) {
      actions.push(new FqBatchBarAction('group', '分组', false,
        (): void => {
          this.openAssignSheet();
        }));
    }
    actions.push(new FqBatchBarAction('remove', this.currentTab === 0 ? '移出书架' : '删除', false,
      (): void => {
        this.batchClearSelected();
      }));
    return actions;
  }

  private toggleSelectAll(): void {
    if (this.allSelected()) {
      appState.batchSelectedIds = [];
    } else {
      const ids: string[] = [];
      for (const row of this.currentBatchRows()) {
        ids.push(row.id);
      }
      appState.batchSelectedIds = ids;
    }
  }

  /** 当前视图全部可见行（立体书架视图取分组内全部条目，其余取懒加载数据源）。 */
  private currentBatchRows(): ShelfRow[] {
    const list: ShelfRow[] = [];
    if (this.layout === 3) {
      for (const section of this.holoSections) {
        if (section.locked && !this.isHoloGroupUnlocked(section.groupId)) {
          continue;
        }
        for (const item of section.items) {
          const row: ShelfRow | undefined = this.holoRowMap.get(item.id);
          if (row !== undefined) {
            list.push(row);
          }
        }
      }
      return list;
    }
    const count: number = this.dataSource.totalCount();
    for (let i = 0; i < count; i++) {
      list.push(this.dataSource.getData(i));
    }
    return list;
  }

  /** 多选分享：所选作品生成书单链接拉起系统分享面板（目标端打开直接导入书架）。 */
  private shareBatchSelected(): void {
    if (appState.batchSelectedIds.length === 0) {
      this.showToast('请先选择条目');
      return;
    }
    const items: FqShelfItem[] = [];
    for (const row of this.currentBatchRows()) {
      if (this.isSelectedId(row.id)) {
        items.push(new FqShelfItem(row.id, row.kind, row.title, row.cover));
      }
    }
    if (!FqShareKit.shareShelf(items, '书单分享')) {
      this.showToast('所选作品均不支持分享');
    }
  }

  /** 整架分享：书架全量作品生成书单链接（本地导入/书旗自动过滤）。 */
  private shareWholeShelf(): void {
    const items: FqShelfItem[] = [];
    for (const entry of FqShelfStore.all()) {
      items.push(new FqShelfItem(entry.id, entry.kind, entry.title, entry.cover));
    }
    if (!FqShareKit.shareShelf(items, '我的书架')) {
      this.showToast('书架暂无可分享作品');
    }
  }

  /** 多选清除（先弹共用确认弹窗）：书架 tab 移出书架，历史 tab 删除记录。 */
  private batchClearSelected(): void {    if (appState.batchSelectedIds.length === 0) {
      this.showToast('请先选择条目');
      return;
    }
    const ids: string[] = appState.batchSelectedIds.slice();
    const count: number = ids.length;
    const isShelf: boolean = this.currentTab === 0;
    const hasLocal: boolean = ids.some((id: string): boolean => FqLocalBookStore.isLocalBookId(id));
    DialogManager.ShowConfirm(
      isShelf ? '移出书架' : '删除记录',
      isShelf
        ? (hasLocal ? `确定将选中的 ${count} 本作品移出书架吗？本地导入书的文件将一并删除。`
          : `确定将选中的 ${count} 本作品移出书架吗？`)
        : `确定删除选中的 ${count} 条浏览记录吗？`,
      isShelf ? '移出' : '删除',
      (): void => {
        if (isShelf) {
          FqLocalBookStore.deleteBooks(ids);
          FqShelfStore.removeByIds(ids);
          fqLegadoShelf().removeByIds(ids);
          FqShelfGroupStore.removeAssignments(ids);
          this.showToast(`已移出 ${count} 本`);
        } else {
          FqBrowseStore.removeByIds(ids);
          this.showToast(`已删除 ${count} 条`);
        }
        this.exitBatchMode();
        this.refreshData();
      }
    );
  }

  /** 书源书的真实内容类型（book/manga/audio/video）：按所属书源 bookSourceType 推导。 */
  private legadoShelfKind(record: FqLegadoShelfRecord): string {
    const entry = fqLegadoSources().bySourceUrl(record.sourceUrl);
    if (entry === null) {
      return 'book';
    }
    return fqLegadoSourceKind(entry.sourceJson);
  }

  private openDetail(row: ShelfRow): void {
    // 本地导入书籍直接进阅读页
    if (FqLocalBookStore.isLocalBookId(row.id)) {
      ReaderNavParams.id = row.id;
      ReaderNavParams.kind = 'book';
      ReaderNavParams.title = row.title;
      ReaderNavParams.cover = row.cover;
      ReaderNavParams.chapterIndex = -1;
      ReaderNavParams.listenAlong = false;
      NavPathUtils.push(ROUTE_READER2);
      return;
    }
    // Legado 书源书（legado: 前缀 id）：进统一详情页（书源链路）。
    // 书架条目按收藏记录回填上下文；浏览历史条目无收藏记录时按历史自带的源上下文回填。
    if (fqIsLegadoShelfId(row.id)) {
      const record: FqLegadoShelfRecord | null = fqLegadoShelf().byId(row.id);
      // 「点击书籍直接进入阅读」：书源书籍（有收藏记录）直达阅读页；
      // 阅读页按 shelf 记录重建书源上下文并自拉目录。
      // 注意：书架条目 kind 恒为 'legado'，真实类型要按书源 bookSourceType 推导，
      // 否则漫画会被当成书籍丢进阅读器（看不到图片）
      const legadoKind: string = record !== null ? this.legadoShelfKind(record) : '';
      if (record !== null && legadoKind === 'book'
        && (appState.directReadMode === FQ_DIRECT_READ_GLOBAL
          || appState.directReadMode === FQ_DIRECT_READ_SHELF)) {
        ReaderNavParams.id = row.id;
        ReaderNavParams.kind = 'book';
        ReaderNavParams.title = row.title;
        ReaderNavParams.cover = row.cover;
        ReaderNavParams.chapterIndex = -1;
        ReaderNavParams.listenAlong = false;
        ReaderNavParams.readOnly = false;
        ReaderNavParams.presetChapters = [];
        ReaderNavParams.chapterLoader = null;
        ReaderNavParams.initialDomPos = '';
        ReaderNavParams.previewNoSave = false;
        NavPathUtils.push(ROUTE_READER2);
        return;
      }
      if (record === null) {
        const browse: FqBrowseItem | null = FqBrowseStore.byId(row.id);
        if (browse === null || browse.legadoSourceUrl.length === 0) {
          this.showToast('书源书上下文缺失，无法打开');
          return;
        }
        DetailNavParams.id = row.id;
        DetailNavParams.kind = browse.kind.length > 0 ? browse.kind : 'book';
        DetailNavParams.title = row.title;
        DetailNavParams.cover = row.cover;
        DetailNavParams.legado = true;
        DetailNavParams.legadoSourceUrl = browse.legadoSourceUrl;
        DetailNavParams.legadoBookJson = browse.legadoBookJson;
        NavPathUtils.push(ROUTE_DETAIL);
        return;
      }
      DetailNavParams.id = row.id;
      DetailNavParams.kind = 'book';
      DetailNavParams.title = row.title;
      DetailNavParams.cover = row.cover;
      DetailNavParams.legado = true;
      NavPathUtils.push(ROUTE_DETAIL);
      return;
    }
    // 书旗来源（shuqi: 前缀 id）：「点击书籍直接进入阅读」生效时直达阅读页
    // （阅读页自拉目录 + 注入书旗正文加载器）；否则进书旗只读详情
    if (row.id.startsWith('shuqi:')) {
      if (appState.directReadMode === FQ_DIRECT_READ_GLOBAL
        || appState.directReadMode === FQ_DIRECT_READ_SHELF) {
        fqPushBookOrDetail(row.id, 'book', row.title, row.cover, true);
        return;
      }
      DetailNavParams.id = row.id.substring('shuqi:'.length);
      DetailNavParams.kind = 'book';
      DetailNavParams.title = row.title;
      DetailNavParams.cover = row.cover;
      DetailNavParams.shuqi = true;
      NavPathUtils.push(ROUTE_DETAIL);
      return;
    }
    // 七猫来源（qimao: 前缀 id）：同书旗——直读生效时直达阅读页，否则进七猫只读详情
    if (row.id.startsWith('qimao:')) {
      if (appState.directReadMode === FQ_DIRECT_READ_GLOBAL
        || appState.directReadMode === FQ_DIRECT_READ_SHELF) {
        fqPushBookOrDetail(row.id, 'book', row.title, row.cover, true);
        return;
      }
      DetailNavParams.id = row.id.substring('qimao:'.length);
      DetailNavParams.kind = 'book';
      DetailNavParams.title = row.title;
      DetailNavParams.cover = row.cover;
      DetailNavParams.qimao = true;
      NavPathUtils.push(ROUTE_DETAIL);
      return;
    }
    fqPushBookOrDetail(row.id, row.kind, row.title, row.cover, true);
  }

  /** 标题栏下方扩展区：「书架/浏览历史」胶囊滑块 + 筛选 pill + 可展开搜索框。 */
  @Builder
  private TitleExtraBuilder() {
    Column() {
      // 左滑块（书架/浏览历史胶囊）+ 右筛选 pill：分居两侧
      Row({ space: 10 }) {
        Stack({ alignContent: Alignment.Start }) {
          Row()
            .width('50%')
            .height(26)
            .borderRadius(13)
            .offset({ x: this.sliderTab === 1 ? 81 : 0 })
            .animation({ duration: 250, curve: Curve.EaseInOut })
            .padding({ right: 2, left: 2 })
            .attributeModifier(rowImmersiveModifier)

          Row() {
            Text('书架')
              .fontSize(12)
              .fontWeight(this.currentTab === 0 ? FontWeight.Bold : FontWeight.Normal)
              .fontColor(this.currentTab === 0 ? appState.accentColor : $r('sys.color.font_tertiary'))
              .height(26)
              .layoutWeight(1)
              .textAlign(TextAlign.Center)
              .onClick(() => {
                this.switchTab(0);
              })
            Text('浏览历史')
              .fontSize(12)
              .fontWeight(this.currentTab === 1 ? FontWeight.Bold : FontWeight.Normal)
              .fontColor(this.currentTab === 1 ? appState.accentColor : $r('sys.color.font_tertiary'))
              .height(26)
              .layoutWeight(1)
              .textAlign(TextAlign.Center)
              .onClick(() => {
                this.switchTab(1);
              })
          }
          .width('100%')
        }
        .width(168)
        .padding({ left: 16, right: 16 })
        .borderRadius(15)
        .backgroundColor($r('sys.color.comp_background_tertiary'))
        .padding(3)
        .margin({ top: 4, bottom: 10 })
        .attributeModifier(stackImmersiveModifier)

        // 筛选 pill（仅书架 tab）：状态/来源/分组组合筛选入口。
        // 文案按实测区域宽度封顶走省略号截断，防止长分组名把箭头图标挤出容器。
        if (this.currentTab === 0) {
          Row() {
            Row({ space: 3 }) {
              Text(this.filterPillLabel())
                .fontSize(12)
                .fontWeight(FontWeight.Medium)
                .fontColor(this.hasActiveFilter() ? appState.accentColor : $r('sys.color.font_secondary'))
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
                .constraintSize({ maxWidth: this.filterLabelMaxWidth() })
              SymbolGlyph($r('sys.symbol.chevron_down'))
                .fontSize(10)
                .fontColor([this.hasActiveFilter() ? appState.accentColor : $r('sys.color.icon_tertiary')])
            }
            .constraintSize({ maxWidth: '100%' })
            .height(30)
            .padding({ left: 10, right: 9 })
            .borderRadius(15)
            .backgroundColor($r('sys.color.comp_background_tertiary'))
            .margin({ top: 4, bottom: 10 })
            .attributeModifier(rowImmersiveModifier)
            .id(SHELF_FILTER_ANCHOR_ID)
            .onClick(() => {
              this.openFilterMenu();
            })
          }
          .layoutWeight(1)
          .justifyContent(FlexAlign.End)
          .onAreaChange((_old: Area, newArea: Area): void => {
            if (typeof newArea.width === 'number') {
              this.filterAreaWidth = newArea.width;
            }
          })
        }
      }
      .width('100%')
      .padding({ left: 16, right: 16 })

      // 分组标签行（书架 tab 且有分组）：横向滑动，「全部」+ 各分组 + 固定「未分组」；
      // 点击切换分组筛选，长按分组标签呼出重命名/删除菜单（「未分组」无菜单）。
      // 标签 UI 直接内联（@Builder 值传参不随 filterGroupId 变化重渲染，会选中不变色）
      if (this.groupTagsVisible()) {
        List({ space: 22 }) {
          ListItem() {
            Column() {
              Text('全部')
                .fontSize(this.filterGroupId.length === 0 ? 17 : 15)
                .fontWeight(this.filterGroupId.length === 0 ? FontWeight.Bold : FontWeight.Normal)
                .fontColor(this.filterGroupId.length === 0 ? appState.accentColor : $r('sys.color.font_secondary'))
                .maxLines(1)
                .animation({ duration: 180, curve: Curve.EaseOut })
              Row()
                .width(14)
                .height(3)
                .borderRadius(1.5)
                .backgroundColor(appState.accentColor)
                .margin({ top: 3 })
                .opacity(this.filterGroupId.length === 0 ? 1 : 0)
                .animation({ duration: 180, curve: Curve.EaseOut })
            }
            .justifyContent(FlexAlign.Center)
            .height(36)
            .id(SHELF_GROUP_TAG_ANCHOR_PREFIX + 'all')
            .onClick(() => {
              this.setFilterGroupId('');
            })
          }
          // 固定「未分组」标签（紧随「全部」）：书架里不属于任何分组的作品
          ListItem() {
            Column() {
              Text('未分组')
                .fontSize(this.filterGroupId === SHELF_FILTER_GROUP_UNGROUPED ? 17 : 15)
                .fontWeight(this.filterGroupId === SHELF_FILTER_GROUP_UNGROUPED
                  ? FontWeight.Bold : FontWeight.Normal)
                .fontColor(this.filterGroupId === SHELF_FILTER_GROUP_UNGROUPED
                  ? appState.accentColor : $r('sys.color.font_secondary'))
                .maxLines(1)
                .animation({ duration: 180, curve: Curve.EaseOut })
              Row()
                .width(14)
                .height(3)
                .borderRadius(1.5)
                .backgroundColor(appState.accentColor)
                .margin({ top: 3 })
                .opacity(this.filterGroupId === SHELF_FILTER_GROUP_UNGROUPED ? 1 : 0)
                .animation({ duration: 180, curve: Curve.EaseOut })
            }
            .justifyContent(FlexAlign.Center)
            .height(36)
            .id(SHELF_GROUP_TAG_ANCHOR_PREFIX + 'ungrouped')
            .onClick(() => {
              this.setFilterGroupId(this.filterGroupId === SHELF_FILTER_GROUP_UNGROUPED
                ? '' : SHELF_FILTER_GROUP_UNGROUPED);
            })
          }
          ForEach(this.sheetGroups, (group: FqShelfGroup) => {
            ListItem() {
              Column() {
                Row({ space: 3 }) {
                  Text(group.name)
                    .fontSize(this.filterGroupId === group.id ? 17 : 15)
                    .fontWeight(this.filterGroupId === group.id ? FontWeight.Bold : FontWeight.Normal)
                    .fontColor(this.filterGroupId === group.id ? appState.accentColor : $r('sys.color.font_secondary'))
                    .maxLines(1)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })
                    .constraintSize({ maxWidth: 140 })
                    .animation({ duration: 180, curve: Curve.EaseOut })
                  // 加锁分组标签：锁图标（分组名保持可见）
                  if (group.locked) {
                    SymbolGlyph($r('sys.symbol.lock'))
                      .fontSize(12)
                      .fontColor([this.filterGroupId === group.id ? appState.accentColor
                        : $r('sys.color.icon_tertiary')])
                  }
                }
                // 选中项底部主题色小横条（常驻占位，未选中透明淡出，避免行高跳动）
                Row()
                  .width(14)
                  .height(3)
                  .borderRadius(1.5)
                  .backgroundColor(appState.accentColor)
                  .margin({ top: 3 })
                  .opacity(this.filterGroupId === group.id ? 1 : 0)
                  .animation({ duration: 180, curve: Curve.EaseOut })
              }
              .justifyContent(FlexAlign.Center)
              .height(36)
              .id(SHELF_GROUP_TAG_ANCHOR_PREFIX + group.id)
              .onClick(() => {
                if (this.filterGroupId === group.id) {
                  this.setFilterGroupId('');
                  return;
                }
                this.requestEnterGroup(group);
              })
              .gesture(LongPressGesture()
                .onAction((): void => {
                  this.openGroupManageMenu(group, SHELF_GROUP_TAG_ANCHOR_PREFIX + group.id, true);
                }))
            }
          // key 含名称/加锁位：锁与重命名即时刷新（仅 id 相同会被 ForEach 复用旧行不重渲染）
          }, (group: FqShelfGroup): string => group.id + '_' + group.name + (group.locked ? '_1' : '_0'))
        }
        .listDirection(Axis.Horizontal)
        .width('100%')
        .height(36)
        .scrollBar(BarState.Off)
        .alignListItem(ListItemAlign.Center)
        .onAppear(()=>{
          this.scroller.scrollTo({
            yOffset: -this.listTopInset(),
            xOffset: 0
          })
        })
        .padding({ left: 16, right: 16 })
      }

      if (this.showSearchBox) {
        this.SearchBar()
      }
    }
    .width('100%')
    .height('100%')
    .justifyContent(FlexAlign.Start)
    .alignItems(HorizontalAlign.Center)
  }

  /**
   * 搜索框（固定于标题栏下方；输入不即时过滤，
   * 点搜索按钮/软键盘回车后才应用关键词）。
   */
  @Builder
  private SearchBar() {
    CommonSearch({
      searchValue: this.searchInput,
      placeholderValue: this.currentTab === 0 ? '搜索书架作品' : '搜索浏览记录',
      focusId: SHELF_SEARCH_FOCUS_ID,
      submit: (_value: string, _event: SubmitEvent): void => {
        this.searchKeyword = this.searchInput.trim();
        this.rebuildRows();
      },
      change: (v: string): void => {
        this.searchInput = v;
      },
      didDelete: (): void => {
        this.searchInput = '';
        this.searchKeyword = '';
        this.rebuildRows();
      },
    })
      .width('100%')
      .padding({ left: 16, right: 16 })
      .margin({ bottom: 10 })
      .transition(TransitionEffect.move(TransitionEdge.TOP))
  }

  /** 立体书架视图：按分组逐条书架纵向排列（每屏多条；点击选中浮起，再点已选中的书打开详情）。 */
  @Builder
  private HoloShelfView() {
    List({ scroller: this.scroller, space: 16 }) {
      LazyForEach(this.holoSectionSource, (section: FqHoloShelfSection) => {
        ListItem() {
          Column({ space: 0 }) {
            this.holoSectionHeader(section)
            if (section.locked && !this.isHoloGroupUnlocked(section.groupId)) {
              Column() {
                Row({ space: 8 }) {
                  SymbolGlyph($r('sys.symbol.lock'))
                    .fontSize(18)
                    .fontColor([$r('sys.color.icon_tertiary')])
                  Text('该分组已加锁，点击验证查看')
                    .fontSize(12)
                    .fontColor($r('sys.color.font_tertiary'))
                }
                .width('100%')
                .height(72)
                .justifyContent(FlexAlign.Center)
                .borderRadius(14)
                .backgroundColor($r('sys.color.comp_background_tertiary'))
                .onClick((): void => {
                  this.verifyHoloLockedSection(section);
                })
              }
              .width('100%')
              .padding({ left: 20, right: 20, top: 4 })
              .transition(TransitionEffect.OPACITY.animation({ duration: 240, curve: Curve.EaseInOut })
                .combine(TransitionEffect.scale({ x: 0.96, y: 0.96 })
                  .animation({ duration: 240, curve: Curve.EaseInOut })))
            } else if (section.items.length > 0) {
              Column() {
                FqHoloBookshelf({
                  items: section.items,
                  batchMode: appState.isBatchMode,
                  selectedIds: appState.batchSelectedIds,
                  onBookTap: (item: FqShelfFxItem, index: number): void => {
                    this.onFxBookTap(item);
                  },
                  onBookLongPress: (item: FqShelfFxItem, index: number): void => {
                    this.onFxBookLongPress(item);
                  },
                })
              }
              .width('100%')
              .transition(TransitionEffect.OPACITY.animation({ duration: 280, curve: Curve.EaseOut })
                .combine(TransitionEffect.scale({ x: 0.96, y: 0.96 })
                  .animation({ duration: 280, curve: Curve.EaseOut })))
            }
          }
          .width('100%')
          .padding({ top: 6, bottom: 0 })
        }
      }, (section: FqHoloShelfSection): string => section.stamp,
        { memoryOptimizationStrategy: LazyForEachMemOptStrategy.ENABLE_AUTO_CACHE_OPTIMIZATION })
      // 立体书架段同上：保留自动缓存优化（理由见主列表注释）。
    }
    .width('100%')
    .height('100%')
    .scrollBar(BarState.Off)
    .edgeEffect(EdgeEffect.Spring)
    .cachedCount(2)
    .contentStartOffset(this.holoListTopInset())
    .contentEndOffset(appState.bottomRect + 60 + (appState.isBatchMode ? 130 : 0))
  }

  /** 立体书架列表顶部避让：分组标签行已隐藏，不再计入 SHELF_GROUP_TAGS_HEIGHT。 */
  private holoListTopInset(): number {
    return this.stableTopInset + SHELF_TITLE_BAR_HEIGHT + SHELF_CAPSULE_ROW_HEIGHT
      + (this.showSearchBox ? SHELF_SEARCH_ROW_HEIGHT : 0) + 10;
  }

  /** 立体书架分组标题：主题色竖条 + 分组名 + 数量胶囊（加锁显示锁图标），右侧菜单按钮呼出分组菜单。 */
  @Builder
  private holoSectionHeader(section: FqHoloShelfSection) {
    Row({ space: 8 }) {
      Column()
        .width(4)
        .height(18)
        .borderRadius(2)
        .backgroundColor(appState.accentColor)
      Text(section.title)
        .fontSize(17)
        .fontWeight(800)
        .fontColor($r('sys.color.font_primary'))
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .constraintSize({ maxWidth: 200 })
      if (section.locked) {
        if (this.isHoloGroupUnlocked(section.groupId)) {
          // 本会话已验证解锁：点击锁图标重新上锁隐藏（无需再次验证）
          Stack({ alignContent: Alignment.Center }) {
            SymbolGlyph($r('sys.symbol.lock_open'))
              .fontSize(13)
              .fontColor([$r('sys.color.icon_tertiary')])
          }
          .width(28)
          .height(28)
          .borderRadius(14)
          .hitTestBehavior(HitTestMode.Default)
          .onClick((): void => {
            this.hideHoloUnlockedGroup(section);
          })
        } else {
          SymbolGlyph($r('sys.symbol.lock'))
            .fontSize(13)
            .fontColor([$r('sys.color.icon_tertiary')])
        }
      } else {
        Text(`${section.items.length} 本`)
          .fontSize(11)
          .fontColor($r('sys.color.font_secondary'))
          .padding({ left: 7, right: 7, top: 2, bottom: 2 })
          .borderRadius(8)
          .backgroundColor($r('sys.color.comp_background_secondary'))
      }
      Blank()
      if (section.group !== null) {
        Stack({ alignContent: Alignment.Center }) {
          SymbolGlyph($r('sys.symbol.dot_grid_2x2'))
            .fontSize(16)
            .fontColor([$r('sys.color.icon_secondary')])
        }
        .id(SHELF_HOLO_HEADER_ANCHOR_PREFIX + section.groupId)
        .width(34)
        .height(34)
        .borderRadius(17)
        .hitTestBehavior(HitTestMode.Default)
        .onClick((): void => {
          this.openHoloGroupMenu(section);
        })
      }
    }
    .width('100%')
    .height(30)
    .alignItems(VerticalAlign.Center)
    .padding({ left: 20, right: 16 })
  }

  /** 立体书架分组菜单按钮点击：呼出重命名/排序/加锁/删除分组菜单。 */
  private openHoloGroupMenu(section: FqHoloShelfSection): void {
    const group: FqShelfGroup | null = section.group;
    if (group === null) {
      return;
    }
    this.openGroupManageMenu(group, SHELF_HOLO_HEADER_ANCHOR_PREFIX + section.groupId, true);
  }

  /** 分组是否在立体书架本会话内已验证解锁。 */
  private isHoloGroupUnlocked(groupId: string): boolean {
    return this.holoUnlockedIds.indexOf(groupId) !== -1;
  }

  /** 带动画更新立体书架分组解锁态（锁/解锁内容切换走 transition 过渡）。 */
  private setHoloGroupUnlocked(groupId: string, unlocked: boolean): void {
    const present: boolean = this.isHoloGroupUnlocked(groupId);
    if (present === unlocked) {
      return;
    }
    const next: string[] = this.holoUnlockedIds.slice();
    if (unlocked) {
      next.push(groupId);
    } else {
      const at: number = next.indexOf(groupId);
      if (at >= 0) {
        next.splice(at, 1);
      }
    }
    this.getUIContext().animateTo({ duration: 280, curve: Curve.EaseInOut }, (): void => {
      this.holoUnlockedIds = next;
    });
  }

  /** 离页/切 tab 时重置所有分组解锁态（加锁分组重新隐藏，回来需再次验证）。 */
  private resetHoloUnlocked(): void {
    if (this.holoUnlockedIds.length > 0) {
      this.holoUnlockedIds = [];
    }
  }

  /** 立即清理分组解锁态（分组加锁/取消加锁/删除时）。 */
  private clearHoloGroupUnlocked(groupId: string): void {
    if (this.isHoloGroupUnlocked(groupId)) {
      this.holoUnlockedIds = this.holoUnlockedIds.filter((id: string): boolean => id !== groupId);
    }
  }

  /** 立体书架：已解锁显示的加锁分组点击锁图标，重新隐藏并回到占位（带过渡动画）。 */
  private hideHoloUnlockedGroup(section: FqHoloShelfSection): void {
    const group: FqShelfGroup | null = section.group;
    if (group === null || !group.locked) {
      return;
    }
    this.setHoloGroupUnlocked(group.id, false);
  }

  /** 立体书架加锁分组占位点击：验证身份通过后本会话内展示该分组作品（带过渡动画）。 */
  private verifyHoloLockedSection(section: FqHoloShelfSection): void {
    const group: FqShelfGroup | null = section.group;
    if (group === null || !group.locked) {
      return;
    }
    FqGroupLock.verifyGroupAccess((): void => {
      this.setHoloGroupUnlocked(group.id, true);
    }, (): void => {
      this.showToast('验证未通过');
    });
  }

  /** 列表版式行：勾选圈 + 封面缩略 + 标题/副标题。 */
  @Builder
  private ListRowBuilder(row: ShelfRow) {
    Row({ space: 12 }) {
      if (appState.isBatchMode) {
        SymbolGlyph(this.isSelectedId(row.id) ? $r('sys.symbol.checkmark_circle_fill') : $r('sys.symbol.circle'))
          .fontSize(24)
          .fontColor([this.isSelectedId(row.id) ? appState.accentColor : $r('sys.color.icon_tertiary')])
          .transition(TransitionEffect.OPACITY)
      }
      if (row.cover.length > 0) {
        Stack({ alignContent: Alignment.TopEnd }) {
          Image(FqBackend.get().resourceUrl(row.cover))
            .width(60)
            .height(82)
            .borderRadius(8)
            .objectFit(ImageFit.Cover)
            .autoResize(true)
            .draggable(false)
          if (!appState.isBatchMode && row.percent >= 0) {
            Text(`${row.percent}%`)
              .fontSize(8)
              .fontWeight(FontWeight.Medium)
              .fontColor(Color.White)
              .maxLines(1)
              .padding({ left: 3, right: 3, top: 1, bottom: 1 })
              .borderRadius(3)
              .backgroundColor(appState.accentColor)
              .margin(3)
          }
          if (!appState.isBatchMode && fqSerialStatusLabel(row.serial).length > 0) {
            // 连载状态角标：封面右下角（与 FqMediaCard 同语义配色）
            Column() {
              Text(fqSerialStatusLabel(row.serial))
                .fontSize(8)
                .fontWeight(FontWeight.Medium)
                .fontColor(Color.White)
                .maxLines(1)
                .padding({ left: 3, right: 3, top: 1, bottom: 1 })
                .borderRadius(3)
                .backgroundColor(fqSerialStatusColor(row.serial))
                .margin(2)
            }
            .width('100%')
            .height('100%')
            .justifyContent(FlexAlign.End)
            .alignItems(HorizontalAlign.End)
          }
          if (!appState.isBatchMode && row.hasUpdate) {
            // 更新角标：封面左下角（半透红，检测到新章节）
            Column() {
              Text('有更新')
                .fontSize(8)
                .fontWeight(FontWeight.Medium)
                .fontColor(Color.White)
                .maxLines(1)
                .padding({ left: 3, right: 3, top: 1, bottom: 1 })
                .borderRadius(3)
                .backgroundColor('#B3EF4444')
                .margin(2)
            }
            .width('100%')
            .height('100%')
            .justifyContent(FlexAlign.End)
            .alignItems(HorizontalAlign.Start)
          }
        }
        .width(60)
        .height(82)
      } else {
        Stack({ alignContent: Alignment.Center }) {
          SymbolGlyph($r('sys.symbol.book'))
            .fontSize(22)
            .fontColor([$r('sys.color.icon_tertiary')])
        }
        .width(60)
        .height(82)
        .borderRadius(8)
        .backgroundColor($r('sys.color.comp_background_secondary'))
      }
      Column({ space: 4 }) {
        Text(row.title)
          .fontSize(15)
          .fontWeight(FontWeight.Bold)
          .fontColor($r('sys.color.font_primary'))
          .maxLines(2)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Row({ space: 5 }) {
          Text(row.sub)
            .fontSize(12)
            .fontColor($r('sys.color.font_secondary'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .flexShrink(1)
          if (!appState.isBatchMode && row.hasUpdate) {
            // 更新红点：类目小字后（同设置「关于」条目红点样式）
            Row()
              .width(8)
              .height(8)
              .borderRadius(4)
              .backgroundColor('#FFE5484D')
              .transition(TransitionEffect.OPACITY)
          }
        }
        .width('100%')
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)
    }
    .width('100%')
    .padding({ top: 6, bottom: 6 })
    .onClick(() => {
      this.onRowTap(row);
    })
  }

  /** 空态：按 tab 与关键词区分文案（覆盖层居中，避开 lanes 三列挤压）。 */
  @Builder
  private EmptyHint() {
    Column({ space: 10 }) {
      Stack({ alignContent: Alignment.Center }) {
        Column()
          .width(64)
          .height(64)
          .borderRadius(32)
          .backgroundColor($r('sys.color.comp_background_tertiary'))
        SymbolGlyph(this.currentTab === 0 ? $r('sys.symbol.book') : $r('sys.symbol.clock'))
          .fontSize(32)
          .fontColor([appState.accentColor])
      }
      Text(this.emptyTitle())
        .fontSize(16)
        .fontWeight(600)
        .fontColor($r('sys.color.font_primary'))
      Text(this.emptySub())
        .fontSize(12)
        .fontColor($r('sys.color.font_secondary'))
    }
    .width('100%')
    .height('100%')
    .justifyContent(FlexAlign.Center)
    .alignItems(HorizontalAlign.Center)
  }

  private emptyTitle(): string {
    if (this.searchKeyword.length > 0) {
      return '未找到相关内容';
    }
    if (this.currentTab === 0) {
      if (this.hasActiveFilter()) {
        return '当前筛选无匹配作品';
      }
      return '书架还是空的';
    }
    return '暂无浏览记录';
  }

  private emptySub(): string {
    if (this.searchKeyword.length > 0) {
      return '换个关键词试试';
    }
    if (this.currentTab === 0) {
      if (this.hasActiveFilter()) {
        return '调整筛选条件或恢复「全部」后再试';
      }
      return '去首页发现好故事，加入书架吧';
    }
    return '看过的作品会出现在这里';
  }
}
