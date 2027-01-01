/**
 * 发现 Tab 页（书源发现页签，设置「开启书源发现页签」后在首页与短剧之间挂载）：
 * - 右上角按钮：分类（当前书源分类弹窗，分组头 tab + 词网格，「:」层级兜底）、布局
 *   （结果网格/列表样式切换，toast 反馈）；
 * - 标题栏 bottomBuilder 插槽（TitleStrips）：搜索行（常驻置顶，当前书源内搜书）
 *   + 筛选行（常驻，搜索页同款
 *   自绘 Select，弃用系统 Filter——其内部选中数组仅 aboutToAppear 按当时 multiFilters
 *   构建一次，异步数据场景必崩）：书源 Select（多书源时）+ 状态 Select
 *   （默认/未完结/已完结）+ 评分 Select（默认/高分排序/8分以上/9分以上）；
 *   发现流筛选走服务端：应用把 fq_over/fq_sort 追加到分类请求 URL，书源 JS 识别后
 *   映射为源站参数（七猫源 over=完结状态 / sort=2=按评分排序；需导入新版书源），
 *   筛选变化整流重拉；搜索流仅客户端重投影（完结状态未知放行，只剔除已知不符；
 *   评分阈值严格过滤），高分排序自动链式拉完全部分页再全局降序（上限
 *   FQ_EXPLORE_SCORE_SORT_MAX）；
 * - 内容：网格 = lanes 列 FqMediaCard 封面（列数/边距/间距对齐首页）/ 列表 = FqItemCard 行
 *   （搜索页结果样式）；LazyForEach 直接挂 List 懒加载（严禁嵌套内层 List——嵌套会让
 *   LazyForEach 失去视口约束全量建卡，滑动严重卡顿），选中分类/搜索提交即时刷新，触底翻页；
 * - 分类项识别：url 为空的 kind 是分组头（出版图书/男生/女生等，不可请求），
 *   select/text 等为控件；只把 url 非空的普通 kind 当可加载分类；
 * - 书源管理页点击书源行：「发现页签」开启时经 LegadoExploreTabParams 预选并切换到本页签；
 *   未开启时经 ROUTE_LEGADO_EXPLORE 路由直达本页（fromRoute 模式）；
 * - 顶部避让用稳定状态栏避让高（stableTopInset）：进阅读器隐藏状态栏（topRect 塌 0）
 *   期间冻结，回显时直读窗口避让区校正——contentStartOffset 跟随塌陷值变化后不回正，
 *   会造成列表内容与筛选行重合；
 * - 点击书籍 → 统一详情页（书源链路，DetailNavParams.legado）。
 */

import { HdsNavigationMenuItemOptions } from '@kit.UIDesignKit';
import { window } from '@kit.ArkUI';
import preferences from '@ohos.data.preferences';
import { BusinessError } from '@kit.BasicServicesKit';
import { CommonNav, titleBarOf } from '../view/CommonNav';
import { DetailNavParams, LegadoExploreTabParams, ROUTE_DETAIL, ROUTE_LEGADO_SOURCES } from '../model/FqNavModels';
import { fqDockAutoHide } from '../utils/FqDockAutoHide';
import { EXPLORE_TAB_INDEX, fqPhysicalIndexOf, fqIsMainTabActive } from '../model/FqTabsModels';
import { FqLegadoSearchBook, FqLegadoExploreKind } from '../model/FqLegadoModels';
import { fqLegadoSources, FqLegadoSourceEntry } from '../core/FqLegadoSources';
import { fqLegadoShelfId } from '../core/FqLegadoShelf';
import { feedColumns } from '../utils/BreakpointUtils';
import { FqBackend, FQ_LEGADO_SEARCH_TIMEOUT_MS } from '../core/FqBackend';
import { fqStoreBus, FqStoreBus } from '../core/FqStoreBus';
import { FqMediaItem } from '../model/FqModels';
import { FqMediaCard } from '../view/FqMediaCard';
import { FqItemCard } from '../view/FqItemCard';
import { CommonLoading, CommonSearch } from '../view/CommonCom';
import { FqCacheEmptyView } from '../view/FqCacheCommon';
import { selectImmersiveModifier } from '../utils/ModifierUtils';
import { NavPathUtils } from '../utils/NavPathUtils';
import { DialogManager, FQ_EXPLORE_AGGREGATE_SOURCE } from '../utils/DialogUtils';
import { FqLegadoPrefs } from '../core/FqLegadoPrefs';
import { appState, AppState } from '../entryability/AppState';

/** 标题栏高度。 */
const FQ_LEGADO_EXPLORE_TITLE_BAR: number = 56;
/** 标题栏搜索行高：CommonSearch 36 + 底部留白 10（与插槽声明高一致）。 */
const FQ_LEGADO_EXPLORE_SEARCH_ROW_HEIGHT: number = 58;
/** 标题栏筛选行高：Select 36 + 上留白 2 + 下留白 8（与 FilterBar 声明一致）。 */
const FQ_LEGADO_EXPLORE_FILTER_ROW_HEIGHT: number = 46;
/** 完结状态筛选选项（对齐搜索页）。 */
const FQ_EXPLORE_STATUS_LABELS: string[] = ['默认', '未完结', '已完结'];
/** 评分筛选选项（对齐搜索页）。 */
const FQ_EXPLORE_SCORE_LABELS: string[] = ['默认', '高分排序', '8分以上', '9分以上'];
/** 高分排序链式拉取条数上限（防无限翻页，对齐搜索页）。 */
const FQ_EXPLORE_SCORE_SORT_MAX: number = 300;
/** 搜索结果分批上屏批量（对齐搜索页）：首批 20 条，触底补一批；全部上屏后才发网络翻页。 */
const FQ_EXPLORE_SEARCH_REVEAL_BATCH: number = 20;
/** 分批上屏补批最小间隔（防快速惯性滑动时 onReachEnd 连发多次批量建卡掉帧）。 */
const FQ_EXPLORE_REVEAL_COOLDOWN_MS: number = 200;

/** 条目类型（按书源返回的 kind 文案归类：manga/audio/video/book；未知归书籍）。 */
function fqLegadoKindType(kindRaw: string): string {
  const kind: string = kindRaw.toLowerCase();
  if (kind.indexOf('漫画') >= 0 || kind.indexOf('漫畫') >= 0 || kind.indexOf('comic') >= 0
    || kind.indexOf('manga') >= 0) {
    return 'manga';
  }
  if (kind.indexOf('听书') >= 0 || kind.indexOf('有声') >= 0 || kind.indexOf('音频') >= 0
    || kind.indexOf('audio') >= 0) {
    return 'audio';
  }
  if (kind.indexOf('视频') >= 0 || kind.indexOf('短剧') >= 0 || kind.indexOf('影视') >= 0
    || kind.indexOf('video') >= 0) {
    return 'video';
  }
  return 'book';
}

/** 发现页封面右下角角标：从最新章节名提取数字并按类型显示（书籍共N章 / 漫画共N话 / 听书视频共N集），
 *  不显示章节名，避免长名盖住左下角角标。 */
function fqLegadoEpisodeBadge(lastChapter: string, kind: string): string {
  const text: string = lastChapter.trim();
  if (text.length === 0) {
    return '';
  }
  let match: RegExpMatchArray | null = text.match(/(\d+)\s*[话話集章回节]/);
  if (match === null) {
    match = text.match(/(\d+)/);
  }
  if (match === null) {
    return '';
  }
  const num: number = Math.trunc(Number(match[1]));
  if (!Number.isFinite(num) || num <= 0) {
    return '';
  }
  const typeKind: string = fqLegadoKindType(kind);
  const unit: string = typeKind === 'manga' ? '话' : (typeKind === 'book' ? '章' : '集');
  return `共${num}${unit}`;
}
/** 聚合搜索 loopback HTTP 取消 tag（离页/切页时中止在途请求）。 */
const FQ_AGG_SEARCH_TAG: string = 'fq-agg-search';

/** 发现页 UI 偏好 KV（书源/分类/筛选/布局；与书源管理页共用 fq_legado_prefs，
 *  「清除所有数据」已由 FqDataCleaner 的 fq_legado_prefs 条目覆盖）。 */
const FQ_LEGADO_PREF_NAME: string = 'fq_legado_prefs';
/** 上次选中的书源地址（重启/切页签后恢复；书源被删/停用时回退首个）。 */
const FQ_LEGADO_PREF_EXPLORE_SOURCE: string = 'explore_source';
/** 上次选中的分类标题（分类加载完成后按标题匹配恢复；不存在回退首个可加载分类）。 */
const FQ_LEGADO_PREF_EXPLORE_KIND: string = 'explore_kind';
/** 结果布局（true=列表；状态/评分筛选按需求不持久化，每次进入回默认）。 */
const FQ_LEGADO_PREF_EXPLORE_LAYOUT: string = 'explore_layout';

/** 是否可加载的分类项（url 非空且非控件类 kind；url 为空 = 分组头，select/text 等为控件）。 */
function isLeafKind(kind: FqLegadoExploreKind): boolean {
  if (kind.url.length === 0) {
    return false;
  }
  return kind.kindType === '' || kind.kindType === 'url';
}

/** 首个可加载分类下标（跳过分组头与控件）；无则 -1。 */
function firstLeafKindIndex(kinds: FqLegadoExploreKind[]): number {
  for (let index: number = 0; index < kinds.length; index++) {
    if (isLeafKind(kinds[index])) {
      return index;
    }
  }
  return -1;
}

/** 已加载条目里是否含该 bookUrl（翻页去重，对全量 master 数组查重）。 */
function containsBookUrl(books: FqLegadoSearchBook[], bookUrl: string): boolean {
  for (const book of books) {
    if (book.bookUrl === bookUrl) {
      return true;
    }
  }
  return false;
}

/** 去重过滤新增条目（书源不支持分页时各页相同；页内重复一并去除）。 */
function filterFreshBooks(loaded: FqLegadoSearchBook[], incoming: FqLegadoSearchBook[]): FqLegadoSearchBook[] {
  const seen: Set<string> = new Set<string>();
  const fresh: FqLegadoSearchBook[] = [];
  for (const book of incoming) {
    const url: string = book.bookUrl;
    if (url.length === 0 || seen.has(url) || containsBookUrl(loaded, url)) {
      continue;
    }
    seen.add(url);
    fresh.push(book);
  }
  return fresh;
}

/** 发现/搜索结果视图数据源（List + LazyForEach；变更经 listener 通知即时刷新，
 *  绕开 @Builder 按值传数组参数不随状态更新的坑）。筛选/排序由页面层重投影后整表 reload。 */
class LegadoBookDataSource implements IDataSource {
  private books: FqLegadoSearchBook[] = [];
  private listeners: DataChangeListener[] = [];

  totalCount(): number {
    return this.books.length;
  }

  getData(index: number): FqLegadoSearchBook {
    return this.books[index];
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

  /** 整表替换（筛选/排序重投影、切分类/书源、新搜索、清空）。 */
  reload(books: FqLegadoSearchBook[]): void {
    this.books = books;
    for (const listener of this.listeners) {
      listener.onDataReloaded();
    }
  }

  /** 追加（翻页）：只通知新增区间，不整表失效——整表 onDataReloaded 会让
   *  LazyForEach 全量重建，深滚动时 List 锚点丢失、闪回顶部。 */
  append(books: FqLegadoSearchBook[]): void {
    if (books.length === 0) {
      return;
    }
    const start: number = this.books.length;
    this.books = this.books.concat(books);
    for (let offset: number = 0; offset < books.length; offset++) {
      for (const listener of this.listeners) {
        listener.onDataAdd(start + offset);
      }
    }
  }
}

@ComponentV2
export struct LegadoExplorePage {
  /** 已启用书源（书源库过滤；store 版本变化时重载）。 */
  @Local sources: FqLegadoSourceEntry[] = [];
  /** 当前书源下标。 */
  @Local sourceIndex: number = 0;
  /** 聚合搜索模式（书源选择器「聚合搜索」）：不浏览发现分类，搜索时聚合全部启用书源。 */
  @Local aggregateMode: boolean = false;
  /** 聚合搜索：已枯竭书源（当页空结果/失败，翻页跳过）。 */
  private aggExhausted: Set<string> = new Set<string>();
  /** 聚合搜索：结果书 → 来源书源（点击进详情用）。 */
  private aggSourceOf: Map<FqLegadoSearchBook, FqLegadoSourceEntry> =
    new Map<FqLegadoSearchBook, FqLegadoSourceEntry>();
  /** 聚合搜索：本次查询已见书架 id（去重）。 */
  private aggSeen: Set<string> = new Set<string>();
  /** 当前书源发现页分类。 */
  @Local kinds: FqLegadoExploreKind[] = [];
  @Local kindIndex: number = 0;
  @Local kindsLoading: boolean = false;
  @Local kindsLoaded: boolean = false;
  /** 当前分类发现结果全量（master，翻页累积；筛选/排序作用于它）。 */
  private exploreBooks: FqLegadoSearchBook[] = [];
  /** 发现结果视图（LazyForEach 数据源，筛选/排序重投影）。 */
  private exploreData: LegadoBookDataSource = new LegadoBookDataSource();
  /** 发现结果条数（视图条数，空态判断，@Local 驱动）。 */
  @Local resultCount: number = 0;
  @Local exploring: boolean = false;
  private explorePage: number = 1;
  private exploreHasMore: boolean = false;
  private exploreToken: number = 0;
  private kindsToken: number = 0;
  /** 搜索关键字（当前书源内搜索，搜索行常驻标题栏）。 */
  @Local searchKey: string = '';
  /** 已提交搜索（内容区展示搜索结果流）。 */
  @Local searched: boolean = false;
  @Local searching: boolean = false;
  /** 搜索结果全量（master，翻页累积；筛选/排序作用于它）。 */
  private searchBooks: FqLegadoSearchBook[] = [];
  /** 筛选后匹配总数（分批上屏：可见窗口 = min(searchRevealed, 匹配总数)）。 */
  private searchMatchTotal: number = 0;
  /** 已上屏条数窗口（触底补一批 FQ_EXPLORE_SEARCH_REVEAL_BATCH）。 */
  private searchRevealed: number = FQ_EXPLORE_SEARCH_REVEAL_BATCH;
  /** 上次实际渲染的可见列表（用于前缀一致时增量 append，避免滑动中整表重载掉帧）。 */
  private searchRendered: FqLegadoSearchBook[] = [];
  /** 搜索结果视图（LazyForEach 数据源，筛选/排序重投影）。 */
  private searchData: LegadoBookDataSource = new LegadoBookDataSource();
  /** 搜索结果条数（视图条数，空态判断）。 */
  @Local searchCount: number = 0;
  private searchPage: number = 1;
  private searchHasMore: boolean = false;
  private searchToken: number = 0;
  /** 结果布局：false 3 列封面网格 / true 列表行（搜索页结果样式）。 */
  @Local listLayout: boolean = false;
  /** 完结状态筛选下标（FQ_EXPLORE_STATUS_LABELS）。 */
  @Local statusFilterIndex: number = 0;
  /** 评分筛选下标（FQ_EXPLORE_SCORE_LABELS）。 */
  @Local scoreFilterIndex: number = 0;
  /** 搜索/发现列表滑动中：流式结果暂停上屏刷新，滚动停止后统一投影（防滚动掉帧）。 */
  private searchListScrolling: boolean = false;
  private deferredSearchFlush: boolean = false;
  /** 分批上屏补批节流：上次放出时间与延迟补批定时器。 */
  private lastRevealAt: number = 0;
  private revealRetryTimer: number = -1;
  /** 高分排序链式拉取进行中（防重入）。 */
  private scoreChainRunning: boolean = false;
  private scroller: Scroller = new Scroller();
  /** 在途请求 requestId（离开页签/页面时 cancelRequest 止损，避免后台继续解析回填）。 */
  private kindsRequestId: string = '';
  private exploreRequestId: string = '';
  private searchRequestId: string = '';
  /** 离页时被中断的加载（回到页签时续拉，避免首屏数据被取消后空态）。 */
  private kindsCancelled: boolean = false;
  private exploreCancelled: boolean = false;
  private searchCancelled: boolean = false;
  /** store 版本总线（书源库增删/启停实时刷新）。 */
  @Local storeBusUse: FqStoreBus = fqStoreBus;
  /** 全局状态引用（主 Tab 切换消费预选书源用）。 */
  @Local appStateUse: AppState = appState;
  /** 路由模式（页签未开启时书源管理页点击书源直达本页）：预选消费绕过「发现页签激活」检查。 */
  @Param fromRoute: boolean = false
  /** 稳定状态栏避让高：进阅读器（隐藏状态栏，topRect 塌 0）期间冻结旧值——
   *  List contentStartOffset 若跟随塌陷值在页面不可见时变化，退出阅读器回显后
   *  避让位不回正（列表内容与筛选行重合 38vp）；onShown 直读窗口避让区校正。 */
  @Local stableTopInset: number = 0;
  /** 页面当前可见（CommonNav onShown/onHidden 维护；不可见期间冻结 stableTopInset）。 */
  private pageVisible: boolean = true;
  /** UI 偏好 KV（fq_legado_prefs：书源/分类/筛选/布局；读取失败保持默认）。 */
  private explorePref: preferences.Preferences | null = null;
  /** 首轮恢复用的书源地址（reloadSources 消费后置空，后续刷新不再覆盖当前选择）。 */
  private restoreSourceUrl: string = '';
  /** 恢复用的分类标题（loadKinds 按标题匹配；每次加载分类都可复用）。 */
  private restoreKindTitle: string = '';

  aboutToAppear(): void {
    this.restoreExplorePrefs();
    this.stableTopInset = appState.topRect > 0 ? appState.topRect : appState.maxTopRect;
    this.reloadSources();
    this.consumePending();
  }

  /** 读取发现页 UI 偏好（书源/分类/筛选/布局）：异常时保持默认值。 */
  private restoreExplorePrefs(): void {
    try {
      this.explorePref = preferences.getPreferencesSync(getContext(this), { name: FQ_LEGADO_PREF_NAME });
      const source: preferences.ValueType = this.explorePref.getSync(FQ_LEGADO_PREF_EXPLORE_SOURCE, '');
      if (typeof source === 'string') {
        this.restoreSourceUrl = source;
      }
      const kind: preferences.ValueType = this.explorePref.getSync(FQ_LEGADO_PREF_EXPLORE_KIND, '');
      if (typeof kind === 'string') {
        this.restoreKindTitle = kind;
      }
      const layout: preferences.ValueType = this.explorePref.getSync(FQ_LEGADO_PREF_EXPLORE_LAYOUT, false);
      if (typeof layout === 'boolean') {
        this.listLayout = layout;
      }
    } catch (error) {
      // 读取失败保持默认（首书源/首个分类/网格布局/默认筛选）
    }
  }

  /** 写入发现页 UI 偏好（落盘失败不阻断交互）。 */
  private saveExplorePref(key: string, value: preferences.ValueType): void {
    const pref: preferences.Preferences | null = this.explorePref;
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

  /** 书源库版本变化：重载书源列表，保持当前选中（被删/停用时重选，预选优先）。 */
  @Monitor('storeBusUse.legadoSourceVersion')
  onLegadoSourceVersionChange(): void {
    this.reloadSources();
    this.consumePending();
  }

  /** 主 Tab 切换到本页签：切走即停（取消在途请求、链式拉取中断），回来再续；
   *  同时消费书源管理页带入的预选书源（页面已挂载场景）。 */
  @Monitor('appStateUse.currTabsIndex')
  onMainTabChange(): void {
    this.consumePending();
    this.syncActiveState();
  }

  /** 书源管理页点击书源：立即消费预选书源并切换（主 Tab 被路由页覆盖时 currTabsIndex 不变、onShown 不触发）。 */
  @Monitor('storeBusUse.legadoExploreSelectVersion')
  onExploreSourceSelect(): void {
    this.consumePending();
    this.syncActiveState();
  }

  /** 页面是否处于前台（可见且有焦点）：页签模式看主 Tab 下标 + 路由遮蔽，
   *  路由模式（书源管理页直达）只看路由遮蔽。 */
  private pageActive(): boolean {
    if (!this.pageVisible) {
      return false;
    }
    if (this.fromRoute) {
      return true;
    }
    return appState.currTabsIndex === fqPhysicalIndexOf(EXPLORE_TAB_INDEX, appState.mineSettingsStyle);
  }

  /** 可见性变化统一处理：切走取消在途请求（后端代下载/JS 解析一并止损），
   *  切回补拉被中断的首屏数据。 */
  private syncActiveState(): void {
    if (this.pageActive()) {
      this.resumeInterrupted();
      this.ensureInitialLoad();
    } else {
      this.pauseLoads();
    }
  }

  /** 首次进入页签时兜底拉分类（页面若在主 Tab 之外提前挂载，首次加载会被后台门控跳过）。 */
  private ensureInitialLoad(): void {
    if (this.sources.length === 0 || this.kindsLoaded || this.kindsLoading || this.kindsCancelled) {
      return;
    }
    this.loadKinds();
  }

  /** 暂停后台加载：取消在途请求并记下被中断的流，回到前台按需续拉。
   *  取消后 Promise 以 499 结算，token 未变，catch/finally 会正常复位标记。 */
  private pauseLoads(): void {
    const backend: FqBackend = FqBackend.get();
    if (this.kindsLoading && this.kindsRequestId.length > 0) {
      this.kindsCancelled = true;
      backend.cancelRequest(this.kindsRequestId);
      this.kindsRequestId = '';
    }
    if (this.exploring && this.exploreRequestId.length > 0) {
      this.exploreCancelled = true;
      backend.cancelRequest(this.exploreRequestId);
      this.exploreRequestId = '';
    }
    if (this.searching && this.searchRequestId.length > 0) {
      this.searchCancelled = true;
      backend.cancelRequest(this.searchRequestId);
      this.searchRequestId = '';
    }
    if (this.searching && this.aggregateMode) {
      // 聚合搜索：代数失效 + 中止全部在途 HTTP，并复位 searching 以便回前台立即续拉
      this.searchCancelled = true;
      this.searchToken += 1;
      this.searching = false;
      backend.cancelLegadoHttpTag(FQ_AGG_SEARCH_TAG);
    }
  }

  /** 回到前台：只补拉被中断的流（首屏分类/发现/搜索），已加载内容不受影响。 */
  private resumeInterrupted(): void {
    // 取消尚未结算（标记仍为加载中）：等 finally 复位后再补，避免补拉被吞
    if (this.kindsLoading || this.exploring || this.searching) {
      return;
    }
    if (this.kindsCancelled) {
      this.kindsCancelled = false;
      this.loadKinds();
      return;
    }
    if (this.exploreCancelled) {
      this.exploreCancelled = false;
      this.runExplore(1);
      return;
    }
    if (this.searchCancelled) {
      this.searchCancelled = false;
      this.runSearch(1);
    }
  }

  /** 取消结算后若已回到前台：补拉被中断的流。 */
  private resumeAfterSettled(): void {
    if (!this.pageActive()) {
      return;
    }
    if (!this.kindsCancelled && !this.exploreCancelled && !this.searchCancelled) {
      return;
    }
    this.resumeInterrupted();
  }

  /** 状态栏避让变化：仅页面可见期间跟进（折叠屏展开/折叠等）；不可见期间
   *  （阅读器隐藏状态栏 topRect 塌 0）冻结旧值，避免 contentStartOffset 跟随塌陷。 */
  @Monitor('appStateUse.topRect')
  onTopRectChange(): void {
    if (this.pageVisible && appState.topRect > 0) {
      this.stableTopInset = appState.topRect;
    }
  }

  build() {
    CommonNav({
      titleBarOp: titleBarOf('发现', this.titleSubTitle(), this.buildMenus(), {
        builder: (): void => {
          this.TitleStrips();
        },
        height: this.titleExtraHeight(),
      }),
      embedded: true,
      isHideBackButton: true,
      scroller: this.scroller,
      // 搜索行常驻标题栏下方，不随滚动隐藏
      isSearchBarScroller: false,
      doubleTapToTop: true,
      scrollToTopYOffset: -this.listTopInset(),
      onShown: (): void => {
        this.pageVisible = true;
        this.syncTopInsetFromWindow();
        // 从书源管理页 pop 返回时（未切 Tab）：消费书源页点击选中的预选书源并切换
        this.consumePending();
        this.syncActiveState();
      },
      onHidden: (): void => {
        this.pageVisible = false;
        this.syncActiveState();
      },
    }) {
      if (this.aggregateMode) {
        if (this.searched) {
          this.ContentPane()
        } else {
          this.AggregateHintView()
        }
      } else if (this.sources.length === 0) {
        FqCacheEmptyView({
          icon: $r('sys.symbol.rectangle_stack'),
          tint: '#FF3B82F6',
          title: '暂无可用书源',
          subtitle: '在「设置 → Legado 书源」导入并启用书源后，可在这里浏览发现页内容',
        })
      } else if (!this.kindsLoaded && !this.searched) {
        this.KindsLoadingView()
      } else if (firstLeafKindIndex(this.kinds) < 0 && !this.searched) {
        this.NoKindsView()
      } else {
        this.ContentPane()
      }
    }
  }

  /** 聚合搜索模式提示（未搜索时展示）：搜索行提交后聚合全部启用书源。 */
  @Builder
  private AggregateHintView() {
    Column() {
      FqCacheEmptyView({
        icon: $r('sys.symbol.magnifyingglass'),
        tint: '#FF3B82F6',
        title: '聚合搜索',
        subtitle: '在上方搜索框输入关键字，将同时在全部启用书源中搜索',
        heightValue: '100%',
      })
    }
    .width('100%')
    .height('100%')
  }

  /** 内容区（筛选行在标题栏插槽，内容随搜索/发现流切换；List 全出血，
   *  顶部避让走 List 的 contentStartOffset，滚动时内容滑入标题栏下方）。 */
  @Builder
  private ContentPane() {
    Column() {
      if (this.searched) {
        this.SearchFlowList()
      } else {
        this.ExploreFlowList()
      }
    }
    .width('100%')
    .height('100%')
  }

  /** 顶部筛选行：书源（多书源时）+ 完结状态 + 评分，搜索页同款 Select 样式。 */
  @Builder
  private FilterBar() {
    Row({ space: 6 }) {
      Row({ space: 6 }){
        this.StatusFilterSelect()
        this.ScoreFilterSelect()
      }

      if (this.sources.length > 0 || this.aggregateMode) {
        this.SourceSelect()
      }
    }
    .width('100%')
    .padding({ left: 16, right: 16})
    .justifyContent(FlexAlign.SpaceBetween)
  }

  /** 书源入口（多书源时展示，点开「选择书源」弹窗：搜索 + 分组 + 首字索引条）。 */
  @Builder
  private SourceSelect() {
    Row({ space: 3 }) {
      Text(this.sourceSelectLabel())
        .fontSize(15)
        .fontWeight(FontWeight.Medium)
        .fontColor($r('sys.color.font_primary'))
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .constraintSize({ maxWidth: 180 })
      SymbolGlyph($r('sys.symbol.search_things'))
        .fontSize(15)
        .fontWeight(FontWeight.Medium)
        .fontColor([$r('sys.color.font_secondary')])
    }
    .height(36)
    .alignItems(VerticalAlign.Center)
    .onClick((): void => {
      this.openSourcePicker();
    })
  }

  /** 打开「选择书源」弹窗（搜索 + 分组 tab + 组内列表 + 首字索引条）。 */
  private openSourcePicker(): void {
    const currentUrl: string = this.aggregateMode
      ? FQ_EXPLORE_AGGREGATE_SOURCE : this.currentSourceUrl();
    DialogManager.ShowExploreSourcePicker(this.sources, currentUrl,
      (sourceUrl: string): void => {
        if (sourceUrl === FQ_EXPLORE_AGGREGATE_SOURCE) {
          this.selectAggregate();
          return;
        }
        const index: number = this.indexOfSourceUrl(sourceUrl);
        if (index >= 0) {
          const wasAggregate: boolean = this.aggregateMode;
          this.aggregateMode = false;
          if (wasAggregate) {
            // 聚合模式切回具体书源：直接落选中并重拉分类（sourceIndex 可能已是同一值时也要刷）
            this.sourceIndex = index;
            this.saveExplorePref(FQ_LEGADO_PREF_EXPLORE_SOURCE, this.sources[index].sourceUrl);
            this.resetForSource();
            this.loadKinds();
          } else {
            this.selectSource(index);
          }
        }
      });
  }

  /** 切到聚合搜索模式（不浏览发现分类，搜索聚合全部启用书源；偏好持久化）。 */
  private selectAggregate(): void {
    if (this.aggregateMode) {
      return;
    }
    this.aggregateMode = true;
    this.saveExplorePref(FQ_LEGADO_PREF_EXPLORE_SOURCE, FQ_EXPLORE_AGGREGATE_SOURCE);
    this.resetForSource();
  }

  /** 完结状态筛选 Select（对齐搜索页样式；未选择显示「状态」）。 */
  @Builder
  private StatusFilterSelect() {
    Select(this.statusFilterOptions())
      .value(this.statusFilterIndex === 0 ? '状态' : FQ_EXPLORE_STATUS_LABELS[this.statusFilterIndex])
      .selected(this.statusFilterIndex)
      .font({ size: 15, weight: FontWeight.Medium })
      .fontColor($r('sys.color.font_primary'))
      .selectedOptionFont({ size: 15, weight: FontWeight.Medium })
      .selectedOptionFontColor(appState.accentColor)
      .optionFont({ size: 15 })
      .optionFontColor($r('sys.color.font_primary'))
      .backgroundColor(Color.Transparent)
      .height(36)
      .padding({ left: 0, right: 0 })
      .onSelect((index: number, text: string) => {
        this.selectStatusFilter(index);
      })
      .attributeModifier(selectImmersiveModifier)
  }

  /** 评分筛选 Select（高分排序 + 8/9 分阈值；未选择显示「评分」）。 */
  @Builder
  private ScoreFilterSelect() {
    Select(this.scoreFilterOptions())
      .value(this.scoreFilterIndex === 0 ? '评分' : FQ_EXPLORE_SCORE_LABELS[this.scoreFilterIndex])
      .selected(this.scoreFilterIndex)
      .font({ size: 15, weight: FontWeight.Medium })
      .fontColor($r('sys.color.font_primary'))
      .selectedOptionFont({ size: 15, weight: FontWeight.Medium })
      .selectedOptionFontColor(appState.accentColor)
      .optionFont({ size: 15 })
      .optionFontColor($r('sys.color.font_primary'))
      .backgroundColor(Color.Transparent)
      .height(36)
      .padding({ left: 0, right: 0 })
      .onSelect((index: number, text: string) => {
        this.selectScoreFilter(index);
      })
      .attributeModifier(selectImmersiveModifier)
  }

  /** 书源 Select 展示文案（当前书源名，越界回退「书源」）。 */
  private sourceSelectLabel(): string {
    if (this.aggregateMode) {
      return '聚合搜索';
    }
    const source: FqLegadoSourceEntry | null = this.currentSource();
    return source !== null ? source.name : '书源';
  }

  /** 完结状态筛选选项。 */
  private statusFilterOptions(): SelectOption[] {
    const options: SelectOption[] = [];
    for (const label of FQ_EXPLORE_STATUS_LABELS) {
      const option: SelectOption = { value: label };
      options.push(option);
    }
    return options;
  }

  /** 评分筛选选项。 */
  private scoreFilterOptions(): SelectOption[] {
    const options: SelectOption[] = [];
    for (const label of FQ_EXPLORE_SCORE_LABELS) {
      const option: SelectOption = { value: label };
      options.push(option);
    }
    return options;
  }

  /** 分类加载中占位。 */
  @Builder
  private KindsLoadingView() {
    Column({ space: 12 }) {
      CommonLoading({ sizeValue: 28, loadColor: appState.accentColor })
      Text('正在加载分类')
        .fontSize(13)
        .fontColor($r('sys.color.font_secondary'))
    }
    .width('100%')
    .height('100%')
    .padding({ top: this.listTopInset() })
  }

  /** 该书源未配置发现页空态。 */
  @Builder
  private NoKindsView() {
    Column() {
      FqCacheEmptyView({
        icon: $r('sys.symbol.rectangle_stack'),
        tint: '#FF3B82F6',
        title: '该书源未配置发现页',
        subtitle: '可切换其他书源，或点右上角搜索按钮直接搜索书籍',
      })
    }
    .width('100%')
    .height('100%')
   // .padding({ top: this.listTopInset() })
  }

  /** 发现结果滚动流（单一 List：LazyForEach 列表行 / lanes 网格 + 加载/空态 ListItem，
   *  触底翻页；空态时 lanes 收 1，防整宽空态被网格挤成单格）。 */
  @Builder
  private ExploreFlowList() {
    // 只有首屏加载才整页 loading；翻页时保留 List（否则 List 被卸载重建，
    // 重新挂载后回到顶部——「下滑加载更多闪回顶部」的根因，2026-12-21）
    if (this.exploring && this.resultCount === 0) {
      Column() {
        this.BusyRow('正在加载…')
      }
      .width('100%')
      .padding({ top: this.listTopInset() })
    }else if (this.resultCount === 0) {
      FqCacheEmptyView({
        icon: $r('sys.symbol.rectangle_stack'),
        tint: '#FF3B82F6',
        title: this.exploreEmptyTitle(),
        subtitle: this.exploreEmptySubtitle(),
        heightValue: '100%'
      })
        .width('100%')
        .height('100%')
    }else{
      List({ space: 14, scroller: this.scroller }) {
        if (this.listLayout) {
          this.ExploreListItems()
        } else {
          this.ExploreGridItems()
        }
        // 翻页加载条挂在列表末尾（List 常驻，不再整页替换）
        if (this.exploring) {
          ListItem() {
            this.BusyRow('正在加载…')
          }.width('100%')
        }
      }
      .width('100%')
      .height('100%')
      .layoutWeight(1)
      .lanes(this.resultCount === 0 || this.listLayout ? 1 : feedColumns(appState.WidthBp), 20)
      .scrollBar(BarState.Off)
      .edgeEffect(EdgeEffect.Spring)
      .cachedCount(3)
      .padding(this.flowListPadding())
      .contentStartOffset(this.listTopInset())
      .contentEndOffset(appState.bottomRect + 12)
      .onDidScroll(() => {
        if (!this.fromRoute && fqIsMainTabActive(EXPLORE_TAB_INDEX) && !this.exploring && !this.searching) {
          fqDockAutoHide.onVerticalOffset(this.scroller.currentOffset()?.yOffset ?? 0, this.scroller.isAtEnd());
        }
      })
      .onReachEnd((): void => {
        fqDockAutoHide.suppressExpand(800);
        this.loadMore();
      })
    }
  }

  /** 搜索结果滚动流（同发现结果单一 List 双布局，触底翻页）。 */
  @Builder
  private SearchFlowList() {
    List({ space: this.listLayout ? 0 : 14, scroller: this.scroller }) {
      if (this.listLayout) {
        this.SearchListItems()
      } else {
        this.SearchGridItems()
      }
      if (this.searching) {
        ListItem() {
          this.BusyRow('正在搜索…')
        }
      } else if (this.searchCount === 0) {
        ListItem() {
          FqCacheEmptyView({
            icon: $r('sys.symbol.magnifyingglass'),
            tint: '#FF3B82F6',
            title: this.searchEmptyTitle(),
            subtitle: this.searchEmptySubtitle(),
            heightValue: 340,
          })
        }
      }
    }
    .width('100%')
    .layoutWeight(1)
    .lanes(this.searchCount === 0 || this.listLayout ? 1 : feedColumns(appState.WidthBp), 20)
    .scrollBar(BarState.Off)
    .edgeEffect(EdgeEffect.Spring)
    .cachedCount(3)
    .padding(this.flowListPadding())
    .contentStartOffset(this.listTopInset())
    .contentEndOffset(appState.bottomRect + 12)
    .onDidScroll(() => {
      if (!this.fromRoute && fqIsMainTabActive(EXPLORE_TAB_INDEX)) {
        fqDockAutoHide.onVerticalOffset(this.scroller.currentOffset()?.yOffset ?? 0, this.scroller.isAtEnd());
      }
    })
    .onReachEnd((): void => {
      fqDockAutoHide.suppressExpand(800);
      this.loadMore();
    })
    .onScrollStart((): void => {
      this.searchListScrolling = true;
    })
    .onScrollStop((): void => {
      this.searchListScrolling = false;
      if (this.deferredSearchFlush) {
        this.deferredSearchFlush = false;
        this.applySearchFilters();
      }
    })
  }

  /** 结果 List 内边距：列表行全宽（FqItemCard 自带留白）；网格左右 20/顶 12（对齐首页）。 */
  private flowListPadding(): Padding {
    if (this.listLayout) {
      return { top: 0 };
    }
    return { left: 20, right: 20 };
  }

  /** 标题栏右侧菜单（HDS 挂载期冻结：图标静态，布局切换走 toast 反馈）。 */
  private buildMenus(): Array<HdsNavigationMenuItemOptions> {
    const menus: Array<HdsNavigationMenuItemOptions> = [];
    menus.push({
      content: {
        icon: $r('sys.symbol.rectangle_stack'),
        label: '分类',
        action: (): void => {
          this.openCategoryDialog();
        },
      },
    });
    menus.push({
      content: {
        icon: this.listLayout ? $r('sys.symbol.list_bullet_square') : $r('sys.symbol.square_grid_2x2'),
        label: '布局',
        action: (): void => {
          this.toggleLayout();
        },
      },
    });
    menus.push({
      content: {
        icon: $r('sys.symbol.book_pages'),
        label: '书源管理',
        action: (): void => {
          NavPathUtils.push(ROUTE_LEGADO_SOURCES);
        },
      },
    });
    return menus;
  }

  /** 标题栏下方插槽：搜索行（常驻置顶）+ 筛选行（常驻）。 */
  @Builder
  private TitleStrips() {
    Column() {
      this.SearchRow()
      this.FilterBar()
    }
    .width('100%')
  }

  /** 标题栏搜索行（常驻置顶，CommonSearch，当前书源内搜索）。 */
  @Builder
  private SearchRow() {
    CommonSearch({
      searchValue: this.searchKey,
      isDefaultFocus: false,
      placeholderValue: this.searchPlaceholder(),
      bgColor: $r('sys.color.comp_background_tertiary'),
      change: (value: string): void => {
        this.searchKey = value;
      },
      submit: (value: string, _event: SubmitEvent): void => {
        this.startSearch(value);
      },
      didDelete: (): void => {
        this.clearSearch();
      },
      click: (): void => {
      },
    })
      .padding({ left: 16, right: 16 })
      .width('100%')
  }

  /** 发现结果列表行（LazyForEach 直接挂 List，FqItemCard 行样式）。 */
  @Builder
  private ExploreListItems() {
    LazyForEach(this.exploreData, (book: FqLegadoSearchBook) => {
      ListItem() {
        FqItemCard({
          item: this.mediaItemOf(book),
          onItemClick: (_clicked: FqMediaItem): void => {
            this.openBook(book);
          },
          topPadding: 'auto'
        })
      }
    }, (book: FqLegadoSearchBook): string => `legado_item_${book.bookUrl}_${book.name}`, { memoryOptimizationStrategy: LazyForEachMemOptStrategy.ENABLE_AUTO_CACHE_OPTIMIZATION })
  }

  /** 发现结果网格卡（LazyForEach 直接挂 List + lanes，列数/边距对齐首页）。 */
  @Builder
  private ExploreGridItems() {
    LazyForEach(this.exploreData, (book: FqLegadoSearchBook) => {
      ListItem() {
        FqMediaCard({
          item: this.mediaItemOf(book),
          onItemClick: (_clicked: FqMediaItem): void => {
            this.openBook(book);
          },
          chipText: '书源',
          // 副行显示作者（替代 chipText 的「书源」文案；空作者回退「佚名」）
          subLabelText: book.author.length > 0 ? book.author : '佚名',
        })
      }
    }, (book: FqLegadoSearchBook): string => `legado_card_${book.bookUrl}_${book.name}`, { memoryOptimizationStrategy: LazyForEachMemOptStrategy.ENABLE_AUTO_CACHE_OPTIMIZATION })
  }

  /** 搜索结果列表行（LazyForEach 直接挂 List，FqItemCard 行样式）。 */
  @Builder
  private SearchListItems() {
    LazyForEach(this.searchData, (book: FqLegadoSearchBook) => {
      ListItem() {
        FqItemCard({
          item: this.mediaItemOf(book),
          onItemClick: (_clicked: FqMediaItem): void => {
            this.openBook(book);
          },
        })
      }
    }, (book: FqLegadoSearchBook): string =>
      `legado_search_item_${this.searchSourceUrlOf(book)}_${book.bookUrl}_${book.name}`, { memoryOptimizationStrategy: LazyForEachMemOptStrategy.ENABLE_AUTO_CACHE_OPTIMIZATION })
  }

  /** 搜索结果网格卡（LazyForEach 直接挂 List + lanes，列数/边距对齐首页）。 */
  @Builder
  private SearchGridItems() {
    LazyForEach(this.searchData, (book: FqLegadoSearchBook) => {
      ListItem() {
        FqMediaCard({
          item: this.mediaItemOf(book),
          onItemClick: (_clicked: FqMediaItem): void => {
            this.openBook(book);
          },
          chipText: '书源',
          // 副行显示作者（替代 chipText 的「书源」文案；空作者回退「佚名」）
          subLabelText: book.author.length > 0 ? book.author : '佚名',
        })
      }
    }, (book: FqLegadoSearchBook): string =>
      `legado_search_card_${this.searchSourceUrlOf(book)}_${book.bookUrl}_${book.name}`, { memoryOptimizationStrategy: LazyForEachMemOptStrategy.ENABLE_AUTO_CACHE_OPTIMIZATION })
  }

  /** 搜索条目来源书源地址（聚合搜索跨源同名同址书去重用：确保 LazyForEach key 唯一）。 */
  private searchSourceUrlOf(book: FqLegadoSearchBook): string {
    const entry: FqLegadoSourceEntry | undefined = this.aggSourceOf.get(book);
    return entry !== undefined ? entry.sourceUrl : '';
  }

  /** 加载中行。 */
  @Builder
  private BusyRow(text: string) {
    Row({ space: 10 }) {
      CommonLoading({ sizeValue: 22, loadColor: appState.accentColor })
      Text(text)
        .fontSize(13)
        .fontColor($r('sys.color.font_secondary'))
    }
    .width('100%')
    .justifyContent(FlexAlign.Center)
    .padding({ top: 18, bottom: 18 })
  }

  /** 滚动流 List 是否挂载：无书源 / 分类未就绪且未搜索的空态不挂 List，
   *  此时 scroller 未绑定任何滚动组件，调 currentOffset/scrollTo 会抛异常闪退。 */
  private flowScrollable(): boolean {
    return this.sources.length > 0 && this.kindsLoaded
      && (this.searched || firstLeafKindIndex(this.kinds) >= 0);
  }

  /** 标题栏 bottomBuilder 插槽高（与 TitleStrips 实际内容严格一致：
   *  搜索行 + 筛选行均常驻）。 */
  private titleExtraHeight(): number {
    return FQ_LEGADO_EXPLORE_SEARCH_ROW_HEIGHT + FQ_LEGADO_EXPLORE_FILTER_ROW_HEIGHT
  }

  /** 列表顶部避让（List contentStartOffset / 双击回顶负偏移用）：
   *  稳定状态栏避让高 + 标题栏 + bottomBuilder 插槽（筛选行/搜索行随展开计入）；
   *  未捕获到稳定值前回退实时 topRect（冷启动挂载早于首次避让区同步的场景）。 */
  private listTopInset(): number {
    const topInset: number = this.stableTopInset > 0 ? this.stableTopInset : appState.topRect;
    return topInset + FQ_LEGADO_EXPLORE_TITLE_BAR + this.titleExtraHeight();
  }

  /** 回显时直读窗口系统避让区校正 stableTopInset（真值兜底）：
   *  退出阅读器时状态栏恢复的 avoidAreaChange 回调可能晚于本页回显，
   *  appState.topRect 仍是隐藏期塌陷值时以窗口实测为准。 */
  private syncTopInsetFromWindow(): void {
    window.getLastWindow(getContext(this)).then((win: window.Window): void => {
      const topVp: number = this.getUIContext().px2vp(
        win.getWindowAvoidArea(window.AvoidAreaType.TYPE_SYSTEM).topRect.height);
      if (topVp > 0) {
        this.stableTopInset = topVp;
      }
    }).catch((): void => {
    });
  }

  /** 搜索框占位文案（当前书源名）。 */
  private searchPlaceholder(): string {
    if (this.aggregateMode) {
      return '在全部书源中聚合搜索';
    }
    const source: FqLegadoSourceEntry | null = this.currentSource();
    const name: string = source !== null ? source.name : '当前书源';
    return `在「${name}」中搜索`;
  }

  /** 当前分类标题（越界回退空）。 */
  private currentKindTitle(): string {
    const kind: FqLegadoExploreKind | null = this.currentKind();
    return kind !== null ? kind.title : '';
  }

  /** 标题栏副标题：选中分类显示「当前分类：词」（对齐首页副标题样式）。 */
  private titleSubTitle(): ResourceStr | undefined {
    if (this.searched || this.sources.length === 0) {
      return undefined;
    }
    const word: string = this.currentKindTitle();
    return word.length > 0 ? `当前分类：${word}` : undefined;
  }

  // ----- 筛选/排序（服务端筛选优先：fq_over/fq_sort 透传书源 JS；无能力书源走客户端重投影） -----

  /** 当前书源是否支持服务端筛选（书源 JSON 声明识别 fq_over/fq_sort，
   *  如 docs 下新版七猫源；未声明的书源不追加参数，筛选退回客户端重投影）。 */
  private serverFilterSupported(): boolean {
    const source: FqLegadoSourceEntry | null = this.currentSource();
    return source !== null && source.sourceJson.includes('fq_over');
  }

  /** 筛选是否生效（空态文案切换用）。 */
  private filtersActive(): boolean {
    return this.statusFilterIndex > 0 || this.scoreFilterIndex > 0;
  }

  /** 条目是否匹配当前状态/评分筛选：完结状态未知（源站不给 is_over 等）不剔除——
   *  服务端已滤（fq_over）或源无状态数据时列表不被清空，只剔除已知不符；评分阈值严格。 */
  private matchesFilters(book: FqLegadoSearchBook): boolean {
    if (this.statusFilterIndex === 1 && book.creationStatus === 0) {
      return false;
    }
    if (this.statusFilterIndex === 2 && book.creationStatus === 1) {
      return false;
    }
    if (this.scoreFilterIndex === 2 && book.score < 8) {
      return false;
    }
    if (this.scoreFilterIndex === 3 && book.score < 9) {
      return false;
    }
    return true;
  }

  /** 全量条目按当前筛选/排序重投影（高分排序：分数降序，同分保持原顺序）。 */
  private projectFiltered(books: FqLegadoSearchBook[]): FqLegadoSearchBook[] {
    const view: FqLegadoSearchBook[] = [];
    for (const book of books) {
      if (this.matchesFilters(book)) {
        view.push(book);
      }
    }
    if (this.scoreFilterIndex === 1) {
      view.sort((left: FqLegadoSearchBook, right: FqLegadoSearchBook): number => right.score - left.score);
    }
    return view;
  }

  /** 发现结果视图重投影。 */
  private applyExploreFilters(): void {
    this.exploreData.reload(this.projectFiltered(this.exploreBooks));
    this.resultCount = this.exploreData.totalCount();
  }

  /** 搜索结果视图重投影。 */
  private applySearchFilters(): void {
    const projected: FqLegadoSearchBook[] = this.projectFiltered(this.searchBooks);
    this.searchMatchTotal = projected.length;
    const visible: FqLegadoSearchBook[] = projected.slice(0, this.searchRevealed);
    const prev: FqLegadoSearchBook[] = this.searchRendered;
    let canAppend: boolean = prev.length > 0 && prev.length <= visible.length;
    if (canAppend) {
      for (let i: number = 0; i < prev.length; i++) {
        if (prev[i] !== visible[i]) {
          canAppend = false;
          break;
        }
      }
    }
    if (canAppend && prev.length < visible.length) {
      this.searchData.append(visible.slice(prev.length));
    } else if (!canAppend || prev.length !== visible.length) {
      this.searchData.reload(visible);
    }
    this.searchRendered = visible;
    this.searchCount = visible.length;
  }

  /** 状态筛选选择：服务端筛选书源整流带新参数重拉；其余书源客户端重投影（搜索流始终重投影）。 */
  private selectStatusFilter(index: number): void {
    if (this.statusFilterIndex === index) {
      return;
    }
    this.statusFilterIndex = index;
    this.applySearchFilters();
    if (this.serverFilterSupported()) {
      this.rerunExplore();
    } else {
      this.applyExploreFilters();
    }
  }

  /** 评分筛选选择：服务端筛选书源发现流带 fq_sort=2 重拉（源站按评分排序，无需链式）；
   *  其余书源发现流客户端重投影；搜索流与无能力书源的高分排序走客户端链式拉取。 */
  private selectScoreFilter(index: number): void {
    if (this.scoreFilterIndex === index) {
      return;
    }
    this.scoreFilterIndex = index;
    this.applySearchFilters();
    if (this.serverFilterSupported()) {
      this.rerunExplore();
    } else {
      this.applyExploreFilters();
    }
    if (index === 1 && !this.scoreChainRunning) {
      this.loadAllForScoreSort();
    }
  }

  /** 发现页请求 URL：当前分类 URL + 服务端筛选参数（仅能力书源追加：
   *  fq_over 0=未完结/1=已完结、fq_sort 2=按评分排序，书源 JS 映射为源站参数）。 */
  private exploreRequestUrl(): string {
    const kind: FqLegadoExploreKind | null = this.currentKind();
    if (kind === null) {
      return '';
    }
    if (!this.serverFilterSupported()) {
      return kind.url;
    }
    let url: string = kind.url;
    const joiner: string = url.includes('?') ? '&' : '?';
    if (this.statusFilterIndex === 1) {
      url += `${joiner}fq_over=0`;
    } else if (this.statusFilterIndex === 2) {
      url += `${joiner}fq_over=1`;
    }
    if (this.scoreFilterIndex === 1) {
      url += `${joiner}fq_sort=2`;
    }
    return url;
  }

  /** 服务端筛选变化：清空发现流 master、复位分页、代数失效在途请求，带新参数重拉第一页。 */
  private rerunExplore(): void {
    this.exploreBooks = [];
    this.applyExploreFilters();
    this.explorePage = 1;
    this.exploreHasMore = false;
    this.exploreToken++;
    this.exploring = false;
    // contentStartOffset 避让下「顶部」是负偏移（对齐 CommonNav 双击回顶写法）；
    // 空态未挂滚动流时 scroller 未绑定，跳过回顶
    if (this.flowScrollable() && (this.scroller.currentOffset()?.yOffset ?? 0) !== -this.listTopInset()) {
      this.scroller.scrollTo({ xOffset: 0, yOffset: -this.listTopInset() });
    }
    this.runExplore(1);
  }

  /** 发现空态文案（筛选过滤致空时提示调整筛选）。 */
  private exploreEmptyTitle(): string {
    return this.filtersActive() && this.exploreBooks.length > 0 ? '没有符合筛选的内容' : '该分类暂无内容';
  }

  /** 发现空态副文案。 */
  private exploreEmptySubtitle(): string {
    return this.filtersActive() && this.exploreBooks.length > 0 ? '试试调整状态/评分筛选' : '请选择其他书源再次尝试';
  }

  /** 搜索空态文案（筛选过滤致空时提示调整筛选）。 */
  private searchEmptyTitle(): string {
    return this.filtersActive() && this.searchBooks.length > 0 ? '没有符合筛选的书籍' : '没有找到相关书籍';
  }

  /** 搜索空态副文案。 */
  private searchEmptySubtitle(): string {
    if (this.filtersActive() && this.searchBooks.length > 0) {
      return '试试调整状态/评分筛选';
    }
    return '换个关键字试试';
  }

  /** 高分排序链式拉取：逐页拉完当前流（发现/搜索）直到拉完（或达上限/出错/被切换中断）。
   *  发现流服务端筛选书源已由源站按评分排序（fq_sort=2），不链式。 */
  private async loadAllForScoreSort(): Promise<void> {
    if (this.scoreChainRunning || this.scoreFilterIndex !== 1) {
      return;
    }
    if (!this.searched && this.serverFilterSupported()) {
      return;
    }
    this.scoreChainRunning = true;
    try {
      if (this.searched) {
        while (this.scoreFilterIndex === 1 && this.searchHasMore
          && this.searchBooks.length < FQ_EXPLORE_SCORE_SORT_MAX && this.pageActive()) {
          const before: number = this.searchBooks.length;
          await this.runSearch(this.searchPage + 1);
          if (this.searchBooks.length === before) {
            break;
          }
        }
      } else {
        while (this.scoreFilterIndex === 1 && this.exploreHasMore
          && this.exploreBooks.length < FQ_EXPLORE_SCORE_SORT_MAX && this.pageActive()) {
          const before: number = this.exploreBooks.length;
          await this.runExplore(this.explorePage + 1);
          if (this.exploreBooks.length === before) {
            break;
          }
        }
      }
    } finally {
      this.scoreChainRunning = false;
    }
  }

  /** 当前书源（越界回退 null）。 */
  private currentSource(): FqLegadoSourceEntry | null {
    if (this.sourceIndex >= 0 && this.sourceIndex < this.sources.length) {
      return this.sources[this.sourceIndex];
    }
    return null;
  }

  /** 当前分类（越界回退 null）。 */
  private currentKind(): FqLegadoExploreKind | null {
    if (this.kindIndex >= 0 && this.kindIndex < this.kinds.length) {
      return this.kinds[this.kindIndex];
    }
    return null;
  }

  /** 按书源地址找已启用列表下标；未找到返回 -1。 */
  private indexOfSourceUrl(sourceUrl: string): number {
    for (let index: number = 0; index < this.sources.length; index++) {
      if (this.sources[index].sourceUrl === sourceUrl) {
        return index;
      }
    }
    return -1;
  }

  /** 重载书源列表（只留启用项）：保持当前选中；被删/停用时落到首个书源；无书源清空分类与结果。 */
  private reloadSources(): void {
    const enabled: FqLegadoSourceEntry[] = [];
    const all: FqLegadoSourceEntry[] = fqLegadoSources().all();
    for (const entry of all) {
      if (entry.enabled) {
        enabled.push(entry);
      }
    }
    const currentTag: string = this.aggregateMode
      ? FQ_EXPLORE_AGGREGATE_SOURCE : this.currentSourceUrl();
    // 首轮挂载带偏好恢复地址；之后刷新以当前选择为准
    const targetTag: string = currentTag.length > 0 ? currentTag : this.restoreSourceUrl;
    this.restoreSourceUrl = '';
    this.sources = enabled;
    if (targetTag === FQ_EXPLORE_AGGREGATE_SOURCE) {
      const already: boolean = this.aggregateMode;
      this.aggregateMode = true;
      if (enabled.length > 0) {
        this.sourceIndex = 0;
      }
      if (!already) {
        this.resetForSource();
      }
      return;
    }
    this.aggregateMode = false;
    const targetUrl: string = targetTag;
    let nextIndex: number = targetUrl.length > 0 ? this.indexOfSourceUrl(targetUrl) : -1;
    if (nextIndex < 0 && enabled.length > 0) {
      nextIndex = 0;
    }
    if (nextIndex < 0) {
      // 无可用书源：整体清空
      this.sourceIndex = 0;
      this.resetForSource();
      return;
    }
    this.sourceIndex = nextIndex;
    // 选中书源变化（含首次挂载 previousUrl 为空）才重置并拉分类；书源不变不打断当前浏览
    if (enabled[nextIndex].sourceUrl !== currentTag) {
      this.resetForSource();
      this.loadKinds();
    }
  }

  /** 当前书源地址。 */
  private currentSourceUrl(): string {
    const source: FqLegadoSourceEntry | null = this.currentSource();
    return source === null ? '' : source.sourceUrl;
  }

  /** 消费书源管理页带入的预选书源（页签激活或路由直达时生效）。 */
  private consumePending(): void {
    const pending: string = LegadoExploreTabParams.pendingSourceUrl;
    if (pending.length === 0) {
      return;
    }
    // 路由模式（页签未开启时直达）无页签可查，直接消费预选书源
    if (!this.fromRoute
      && appState.currTabsIndex !== fqPhysicalIndexOf(EXPLORE_TAB_INDEX, appState.mineSettingsStyle)) {
      return;
    }
    LegadoExploreTabParams.pendingSourceUrl = '';
    const index: number = this.indexOfSourceUrl(pending);
    if (index < 0) {
      return;
    }
    if (index === this.sourceIndex && !this.aggregateMode) {
      return;
    }
    this.aggregateMode = false;
    this.sourceIndex = index;
    this.saveExplorePref(FQ_LEGADO_PREF_EXPLORE_SOURCE, pending);
    this.resetForSource();
    this.loadKinds();
  }

  /** 切换书源（重置分类与结果，拉新分类；偏好持久化书源地址）。 */
  private selectSource(index: number): void {
    if (index < 0 || index >= this.sources.length || index === this.sourceIndex) {
      return;
    }
    this.sourceIndex = index;
    this.saveExplorePref(FQ_LEGADO_PREF_EXPLORE_SOURCE, this.sources[index].sourceUrl);
    this.resetForSource();
    this.loadKinds();
  }

  /** 切换分类（弹窗选词回调）：重置分页拉第一页（搜索态同步清回发现流；偏好持久化分类标题）。 */
  private selectKind(index: number): void {
    if (index < 0 || index >= this.kinds.length || index === this.kindIndex) {
      return;
    }
    this.kindIndex = index;
    this.restoreKindTitle = this.kinds[index].title;
    this.saveExplorePref(FQ_LEGADO_PREF_EXPLORE_KIND, this.kinds[index].title);
    this.exploreBooks = [];
    this.applyExploreFilters();
    this.explorePage = 1;
    this.exploreHasMore = false;
    // 在途请求代数失效并复位加载标记：分类切换立即重拉，不被在途请求吞掉
    this.exploreToken++;
    this.exploring = false;
    this.clearSearch();
    this.runExplore(1);
  }

  /** 书源切换/清空时复位分类与结果状态（token 代数失效在途请求）。 */
  private resetForSource(): void {
    this.kinds = [];
    this.kindIndex = 0;
    this.kindsLoaded = false;
    this.kindsLoading = false;
    this.exploreBooks = [];
    this.applyExploreFilters();
    this.explorePage = 1;
    this.exploreHasMore = false;
    this.exploreToken++;
    this.exploring = false;
    this.kindsToken++;
    this.clearSearch();
  }

  /** 清空搜索状态回发现流（收起搜索行/删除输入/切书源/切分类）。 */
  private clearSearch(): void {
    this.searchKey = '';
    this.searched = false;
    this.searching = false;
    this.searchBooks = [];
    this.searchRevealed = FQ_EXPLORE_SEARCH_REVEAL_BATCH;
    this.searchMatchTotal = 0;
    this.searchRendered = [];
    this.aggExhausted.clear();
    this.aggSeen.clear();
    this.aggSourceOf.clear();
    this.applySearchFilters();
    this.searchPage = 1;
    this.searchHasMore = false;
    this.searchToken++;
  }

  /** 打开当前书源分类弹窗（词网格，点词选分类并关弹窗）。 */
  private openCategoryDialog(): void {
    if (this.kinds.length === 0) {
      this.getUIContext().getPromptAction().showToast({
        message: '该书源未配置发现页',
        duration: 1500,
      });
      return;
    }
    DialogManager.ShowExploreCategory(this.kinds, this.kindIndex, (index: number): void => {
      this.selectKind(index);
    });
  }

  /** 右上角布局按钮：结果网格/列表样式切换（HDS 菜单图标冻结，状态走 toast；偏好持久化）。 */
  private toggleLayout(): void {
    this.getUIContext().animateTo({ duration: 200, curve: Curve.Smooth }, (): void => {
      this.listLayout = !this.listLayout;
    });
    this.saveExplorePref(FQ_LEGADO_PREF_EXPLORE_LAYOUT, this.listLayout);
    this.getUIContext().getPromptAction().showToast({
      message: this.listLayout ? '列表布局' : '网格布局',
      duration: 1000,
    });
  }

  /** 按保存的分类标题匹配可加载分类下标（-1 未命中）。 */
  private kindIndexByTitle(kinds: FqLegadoExploreKind[], title: string): number {
    const target: string = title.trim();
    if (target.length === 0) {
      return -1;
    }
    for (let index: number = 0; index < kinds.length; index++) {
      if (isLeafKind(kinds[index]) && kinds[index].title.trim() === target) {
        return index;
      }
    }
    return -1;
  }

  /** 发起搜索（当前书源内搜书，页码重置为 1）。 */
  private startSearch(key: string): void {
    const keyword: string = key.trim();
    if (keyword.length === 0) {
      this.getUIContext().getPromptAction().showToast({ message: '请输入搜索关键字', duration: 1200 });
      return;
    }
    this.searchKey = keyword;
    this.searched = true;
    this.searchBooks = [];
    this.searchRevealed = FQ_EXPLORE_SEARCH_REVEAL_BATCH;
    this.searchMatchTotal = 0;
    this.searchRendered = [];
    this.applySearchFilters();
    this.searchPage = 1;
    this.searchHasMore = false;
    // 在途搜索代数失效并复位标记：连发新词立即重搜，不被在途请求吞掉
    this.searchToken++;
    this.searching = false;
    this.runSearch(1);
  }

  /** 执行搜索请求（当前书源；token 防过期结果回填；离开前台即被 cancelRequest 中断）。 */
  private async runSearch(page: number): Promise<void> {
    if (this.aggregateMode) {
      await this.runAggregateSearch(page);
      return;
    }
    const source: FqLegadoSourceEntry | null = this.currentSource();
    if (source === null || this.searching || !this.pageActive()) {
      return;
    }
    this.searching = true;
    const token: number = ++this.searchToken;
    const requestId: string = `fq-legado-search-${token}`;
    this.searchRequestId = requestId;
    try {
      await FqBackend.get().start(getContext(this));
      const books: FqLegadoSearchBook[] =
        await FqBackend.get().legadoSearch(source.sourceJson, this.searchKey, page, requestId);
      if (token !== this.searchToken) {
        return;
      }
      if (!this.pageActive()) {
        this.searchCancelled = true;
        return;
      }
      const fresh: FqLegadoSearchBook[] = filterFreshBooks(this.searchBooks, books);
      if (page > 1 && fresh.length === 0) {
        // 无新增条目（书源不支持分页时各页相同）：停止翻页，保留已加载内容
        this.searchHasMore = false;
        return;
      }
      if (page === 1) {
        this.searchBooks = fresh;
      } else {
        this.searchBooks = this.searchBooks.concat(fresh);
      }
      this.searchHasMore = fresh.length > 0;
      this.searchPage = page;
      if (page > 1 && this.scoreFilterIndex !== 1) {
        this.searchData.append(this.projectFiltered(fresh));
        this.searchCount = this.searchData.totalCount();
      } else {
        this.applySearchFilters();
      }
    } catch (error) {
      if (token === this.searchToken) {
        this.searchHasMore = false;
        if (this.pageActive()) {
          this.getUIContext().getPromptAction().showToast({
            message: '搜索失败，请稍后重试',
            duration: 1800,
          });
        }
      }
    } finally {
      if (token === this.searchToken) {
        this.searching = false;
        this.searchRequestId = '';
      }
      this.resumeAfterSettled();
    }
    // 高分排序激活且还有下一页：自动链式拉完全部分页再全局排序（首搜/翻页后兜底触发）
    if (token === this.searchToken && this.scoreFilterIndex === 1 && this.searchHasMore
      && this.searchBooks.length < FQ_EXPLORE_SCORE_SORT_MAX && this.pageActive()) {
      this.loadAllForScoreSort();
    }
  }

  /** 聚合搜索（对齐搜索页书源聚合）：全部启用书源滑动窗口并发请求，单源失败/空记为枯竭，
   *  翻页跳过枯竭源；结果按书架 id 去重并按来源书源记录（点击进详情用），
   *  完结/评分筛选与布局沿用现有搜索流客户端投影。 */
  private async runAggregateSearch(page: number): Promise<void> {
    if (this.searching || !this.pageActive()) {
      return;
    }
    if (page === 1) {
      this.aggExhausted.clear();
      this.aggSeen.clear();
      this.aggSourceOf.clear();
      this.searchBooks = [];
      this.applySearchFilters();
    }
    const entries: FqLegadoSourceEntry[] = this.sources.slice();
    if (entries.length === 0) {
      this.getUIContext().getPromptAction().showToast({
        message: '暂无启用的书源，请先在「设置 · 服务 · Legado 书源」导入并启用',
        duration: 2200,
      });
      this.searchHasMore = false;
      return;
    }
    this.searching = true;
    const token: number = ++this.searchToken;
    const keyword: string = this.searchKey;
    let pending: FqLegadoSearchBook[] = [];
    let freshCount: number = 0;
    let lastFlushMs: number = 0;
    // 流式上屏（对齐搜索页聚合）：单源完成先进缓冲，节流窗口到点或轮末并入列表刷新，
    // 不让最快/最慢源互相拖到全部结束才出结果
    const flush = (force: boolean): void => {
      if (pending.length === 0) {
        return;
      }
      const nowMs: number = Date.now();
      if (!force && nowMs - lastFlushMs < 350) {
        return;
      }
      this.searchBooks = this.searchBooks.concat(pending);
      freshCount += pending.length;
      pending = [];
      lastFlushMs = nowMs;
      if (this.searchListScrolling) {
        // 滑动中只累积数据，滚动停止后统一投影上屏（防流式刷新打断滑动掉帧）
        this.deferredSearchFlush = true;
        return;
      }
      this.applySearchFilters();
    };
    const active: FqLegadoSourceEntry[] = [];
    for (const entry of entries) {
      if (!this.aggExhausted.has(entry.sourceUrl)) {
        active.push(entry);
      }
    }
    let cursor: number = 0;
    try {
      await FqBackend.get().start(getContext(this));
      FqBackend.get().resetLegadoHttpTag(FQ_AGG_SEARCH_TAG);
      const searchOne = async (entry: FqLegadoSourceEntry): Promise<void> => {
        let books: FqLegadoSearchBook[] = [];
        try {
          books = await FqBackend.get().legadoSearchHttp(entry.sourceJson, keyword, page,
            FQ_LEGADO_SEARCH_TIMEOUT_MS, FQ_AGG_SEARCH_TAG);
        } catch (error) {
          books = [];
        }
        if (token !== this.searchToken) {
          return;
        }
        if (books.length === 0) {
          this.aggExhausted.add(entry.sourceUrl);
          return;
        }
        for (const book of books) {
          if (book.bookUrl.length === 0) {
            continue;
          }
          const key: string = fqLegadoShelfId(entry.sourceUrl, book.bookUrl);
          if (this.aggSeen.has(key)) {
            continue;
          }
          this.aggSeen.add(key);
          this.aggSourceOf.set(book, entry);
          pending.push(book);
        }
        flush(false);
      };
      const worker = async (): Promise<void> => {
        while (token === this.searchToken && this.pageActive()) {
          while (cursor < active.length && this.aggExhausted.has(active[cursor].sourceUrl)) {
            cursor += 1;
          }
          if (cursor >= active.length) {
            return;
          }
          const entry: FqLegadoSourceEntry = active[cursor];
          cursor += 1;
          await searchOne(entry);
        }
      };
      const concurrency: number = Math.max(1, FqLegadoPrefs.concurrency(getContext(this)));
      const workerCount: number = Math.min(concurrency, active.length);
      const workers: Promise<void>[] = [];
      for (let i: number = 0; i < workerCount; i++) {
        workers.push(worker());
      }
      await Promise.all(workers);
      if (token !== this.searchToken) {
        return;
      }
      if (!this.pageActive()) {
        this.searchCancelled = true;
        return;
      }
      flush(true);
      this.searchPage = page;
      let remaining: number = 0;
      for (const entry of entries) {
        if (!this.aggExhausted.has(entry.sourceUrl)) {
          remaining += 1;
        }
      }
      this.searchHasMore = freshCount > 0 && remaining > 0;
      if (this.searchListScrolling) {
        this.deferredSearchFlush = true;
      } else {
        this.applySearchFilters();
      }
    } catch (error) {
      if (token === this.searchToken) {
        this.searchHasMore = false;
        if (this.pageActive()) {
          this.getUIContext().getPromptAction().showToast({
            message: '搜索失败，请稍后重试',
            duration: 1800,
          });
        }
      }
    } finally {
      if (token === this.searchToken) {
        this.searching = false;
        this.searchRequestId = '';
      }
      this.resumeAfterSettled();
    }
    if (token === this.searchToken && this.scoreFilterIndex === 1 && this.searchHasMore
      && this.searchBooks.length < FQ_EXPLORE_SCORE_SORT_MAX && this.pageActive()) {
      this.loadAllForScoreSort();
    }
  }

  /** 拉取当前书源发现页分类（token 防过期回填；成功后自动加载首个分类；
   *  离开前台即被 cancelRequest 中断）。 */
  private async loadKinds(): Promise<void> {
    if (this.aggregateMode) {
      // 聚合搜索模式不浏览发现分类（无来源分类可言）
      return;
    }
    const source: FqLegadoSourceEntry | null = this.currentSource();
    if (source === null || this.kindsLoading || !this.pageActive()) {
      return;
    }
    this.kindsLoading = true;
    this.kindsLoaded = false;
    const token: number = ++this.kindsToken;
    const requestId: string = `fq-legado-kinds-${token}`;
    this.kindsRequestId = requestId;
    try {
      await FqBackend.get().start(getContext(this));
      const kinds: FqLegadoExploreKind[] =
        await FqBackend.get().legadoExploreKinds(source.sourceJson, requestId);
      if (token !== this.kindsToken) {
        return;
      }
      if (!this.pageActive()) {
        this.kindsCancelled = true;
        return;
      }
      this.kinds = kinds;
      this.kindsLoaded = true;
      // 恢复上次分类（按标题匹配）；不存在/为空回退首个可加载分类
      // （跳过分组头/控件 kind：url 为空的 kind 是分组标题，不可请求）
      const restored: number = this.kindIndexByTitle(kinds, this.restoreKindTitle);
      this.kindIndex = restored >= 0 ? restored : firstLeafKindIndex(kinds);
      if (this.kindIndex >= 0) {
        this.runExplore(1);
      }
    } catch (error) {
      if (token === this.kindsToken) {
        this.kindsLoaded = true;
        this.kinds = [];
        if (this.pageActive()) {
          this.getUIContext().getPromptAction().showToast({
            message: '分类加载失败，请稍后重试',
            duration: 1800,
          });
        }
      }
    } finally {
      if (token === this.kindsToken) {
        this.kindsLoading = false;
        this.kindsRequestId = '';
      }
      this.resumeAfterSettled();
    }
  }

  /** 执行发现页请求（token 防过期结果回填；离开前台即被 cancelRequest 中断）。 */
  private async runExplore(page: number): Promise<void> {
    const source: FqLegadoSourceEntry | null = this.currentSource();
    const kind: FqLegadoExploreKind | null = this.currentKind();
    if (source === null || kind === null || this.exploring || !this.pageActive()) {
      return;
    }
    this.exploring = true;
    const token: number = ++this.exploreToken;
    const requestId: string = `fq-explore-${token}`;
    this.exploreRequestId = requestId;
    try {
      await FqBackend.get().start(getContext(this));
      const books: FqLegadoSearchBook[] =
        await FqBackend.get().legadoExplore(source.sourceJson, this.exploreRequestUrl(), page, requestId);
      if (token !== this.exploreToken) {
        return;
      }
      // 已离开前台：丢弃回填（后端解析成本已随取消止损，这里只防竞态）
      if (!this.pageActive()) {
        this.exploreCancelled = true;
        return;
      }
      const fresh: FqLegadoSearchBook[] = filterFreshBooks(this.exploreBooks, books);
      if (page > 1 && fresh.length === 0) {
        // 无新增条目（书源不支持分页时各页相同）：停止翻页，保留已加载内容
        this.exploreHasMore = false;
        return;
      }
      if (page === 1) {
        this.exploreBooks = fresh;
      } else {
        this.exploreBooks = this.exploreBooks.concat(fresh);
      }
      this.exploreHasMore = fresh.length > 0;
      this.explorePage = page;
      if (page > 1 && this.scoreFilterIndex !== 1) {
        // 翻页只增量追加，避免整表 reload 导致滚动位置回顶
        this.exploreData.append(this.projectFiltered(fresh));
        this.resultCount = this.exploreData.totalCount();
      } else {
        this.applyExploreFilters();
      }
    } catch (error) {
      if (token === this.exploreToken) {
        this.exploreHasMore = false;
        if (this.pageActive()) {
          this.getUIContext().getPromptAction().showToast({
            message: '加载失败，请稍后重试',
            duration: 1800,
          });
        }
      }
    } finally {
      if (token === this.exploreToken) {
        this.exploring = false;
        this.exploreRequestId = '';
      }
      this.resumeAfterSettled();
    }
    // 高分排序激活且还有下一页：自动链式拉完全部分页再全局排序（首拉/翻页后兜底触发）
    if (token === this.exploreToken && this.scoreFilterIndex === 1 && this.exploreHasMore
      && this.exploreBooks.length < FQ_EXPLORE_SCORE_SORT_MAX && this.pageActive()) {
      this.loadAllForScoreSort();
    }
  }

  /** 滚动触底加载下一页（搜索态翻搜索页，发现态翻发现页；后台不翻页）。 */
  private loadMore(): void {
    if (!this.pageActive()) {
      return;
    }
    fqDockAutoHide.suppressExpand(1500);
    if (this.searched) {
      // 分批上屏：先补一批已加载结果（20 条），全部上屏后才发网络翻页请求
      if (this.searchRevealed < this.searchMatchTotal) {
        const wait: number = FQ_EXPLORE_REVEAL_COOLDOWN_MS - (Date.now() - this.lastRevealAt);
        if (wait > 0) {
          // 惯性滑动中 onReachEnd 可能连发：补批节流，到点再放一批防批量建卡掉帧
          if (this.revealRetryTimer === -1) {
            this.revealRetryTimer = setTimeout((): void => {
              this.revealRetryTimer = -1;
              this.loadMore();
            }, wait);
          }
          return;
        }
        this.lastRevealAt = Date.now();
        this.searchRevealed += FQ_EXPLORE_SEARCH_REVEAL_BATCH;
        this.applySearchFilters();
        return;
      }
      if (this.searchHasMore && !this.searching) {
        this.runSearch(this.searchPage + 1);
      }
      return;
    }
    if (this.exploreHasMore && !this.exploring) {
      this.runExplore(this.explorePage + 1);
    }
  }

  /** 发现/搜索条目 → 卡片模型（badge=分类、ep=共N话、score/creationStatus 供筛选与角标展示）。 */
  private mediaItemOf(book: FqLegadoSearchBook): FqMediaItem {
    return new FqMediaItem(
      book.bookUrl,
      book.name,
      book.coverUrl,
      book.author.length > 0 ? book.author : '佚名',
      book.kind,
      fqLegadoEpisodeBadge(book.lastChapter, book.kind),
      'book',
      book.score,
      book.intro,
      '',
      '',
      0,
      null,
      'fanqie',
      book.creationStatus,
    );
  }

  /** 打开统一详情页（书源链路）：带来源地址 + 发现/搜索结果 JSON 上下文。 */
  private openBook(book: FqLegadoSearchBook): void {
    if (book.bookUrl.length === 0) {
      this.getUIContext().getPromptAction().showToast({ message: '书籍信息异常', duration: 1500 });
      return;
    }
    let source: FqLegadoSourceEntry | null = null;
    if (this.aggregateMode) {
      source = this.aggSourceOf.get(book) ?? null;
    } else {
      source = this.currentSource();
    }
    if (source === null) {
      this.getUIContext().getPromptAction().showToast({ message: '书籍信息异常', duration: 1500 });
      return;
    }
    const sourceUrl: string = source.sourceUrl;
    DetailNavParams.id = fqLegadoShelfId(sourceUrl, book.bookUrl);
    DetailNavParams.kind = 'book';
    DetailNavParams.title = book.name;
    DetailNavParams.cover = book.coverUrl;
    DetailNavParams.legado = true;
    DetailNavParams.legadoSourceUrl = sourceUrl;
    DetailNavParams.legadoBookJson = book.rawJson;
    NavPathUtils.push(ROUTE_DETAIL);
  }
}
