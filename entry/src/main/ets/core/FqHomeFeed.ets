/**
 * 主页多源频道流控制器。
 *
 * 对齐 fqapp lib/features/home/home_provider.dart 的 6 频道语义：
 * - homepage 源：/api/v1/recommend/homepage（tab_type 频道，next_offset/session_id 游标）。
 *   听书（t5）/短剧（t8）的 tab 游标是装饰性的，内容分页走官方第二段
 *   /api/v1/recommend/series-feed（cell/change，fqapp `homepagePage` 两段语义）。
 *   游标停走（fqapp recommendExhausted）或请求失败时转入 search 兜底续页
 *   （fqapp `_loadInitial`/`_loadNext` 的 `_searchByType` 语义）。
 * - v1 search 源：/api/v1/search 分栏（漫画/漫剧，next_offset 游标）。
 * - 旧版 paged search 兜底：/api/search 页码分页（小说/短剧/听书），
 *   hasMore = 本页有匹配条目（fqapp `_searchProgress` 非 漫画/漫剧 分支）。
 * - forceKind 对齐 fqapp `_forceKind`：homepage 阶段剔除异类并强制 kind；
 *   search 阶段按 fqapp `_searchItems` 过滤 kind。
 */

import { FqBackend, FqRequestError, fqErrorMessage } from './FqBackend';
import { FqLog } from './FqLogStore';
import { fqUpdateHgPanel } from './FqCategoryStore';
import { FqHomePage, FqHongguoDiscoveryPage, FqHongguoGridPage, FqMediaItem, FqSearchTab } from '../model/FqModels';
import { appState } from '../entryability/AppState';
import {
  fqFetchHongguoFeedHomepage,
  fqFetchHongguoFeedSeriesFeed,
  fqFetchPersonalHomepage,
  fqFetchPersonalSeriesFeed,
  fqPersonalRecommendMode,
} from './FqPersonalRecommend';

export const FQ_SOURCE_HOMEPAGE: number = 0;
export const FQ_SOURCE_SEARCH: number = 1;
export const FQ_SOURCE_SEARCH_PAGED: number = 2;
/** 红果原生 catalog 源（query 字段承载 category，page 字段翻页）。 */
export const FQ_SOURCE_HONGGUO_CATALOG: number = 3;
/** hg源 landpage 维度分类源（短剧/漫剧分类流）：hgChannel 承载 landpage
 * genre（short_play/comic_series），query 承载维度参数串。 */
export const FQ_SOURCE_HONGGUO_DISCOVERY: number = 5;

/**
 * 走官方第二段（series-feed/cell/change）分页的 homepage 频道（fqapp
 * `_seriesFlowTabs = {8, 16, 24}` 语义，另含本项目的听书 t5）：第一段只开
 * cell（cell_id_str + session），真实分页由 cell 内容接口承载。短剧页推荐
 * 频道（t16 视频流）第一段只回两张 407 模板卡且没有翻页游标，内容全靠第二
 * 段补齐。
 */
const FQ_SERIES_FLOW_TABS: number[] = [5, 8, 16, 24];

/** 单个推荐源及其游标状态（含 search 兜底阶段配置）。 */
export class FqHomeSource {
  /** 初始阶段（reset 回退目标）。 */
  readonly primaryMode: number;
  readonly primaryTabType: number;
  readonly primaryQuery: string;
  /** 目标内容类型：homepage 阶段强制映射，search 阶段按此过滤。 */
  readonly forcedKind: string;
  /** 兜底阶段模式；-1 表示无兜底。 */
  readonly fallbackMode: number;
  readonly fallbackQuery: string;
  readonly fallbackTabType: number;
  /** v1 search 阶段单页拉取条数（上游 count 参数）：分类流用 30 减少翻页往返。 */
  readonly searchCount: number;
  /** 当前阶段。 */
  mode: number;
  tabType: number;
  query: string;
  offset: number;
  /** paged 兜底阶段：下一次请求页码。 */
  page: number;
  sessionId: string;
  /** 官方第二段 cell（cell_id_str）；跨刷新缓存（fqapp `_seriesCellIds` 语义）。 */
  cellId: string;
  /** hg源源：landpage genre（'short_play'/'comic_series'），其余源为空串。 */
  hgChannel: string = '';
  /** 兜底已用过（enterFallback 只转一次；红果内容池翻完接番茄流后番茄流
   *  游标停走/失败直接收尾，防止 readonly 兜底配置被循环重置）。 */
  fallbackUsed: boolean = false;
  hasMore: boolean;
  loaded: boolean;

  constructor(mode: number, tabType: number, query: string, forcedKind: string,
    fallbackMode: number, fallbackQuery: string, fallbackTabType: number,
    searchCount: number = 10) {
    this.primaryMode = mode;
    this.primaryTabType = tabType;
    this.primaryQuery = query;
    this.forcedKind = forcedKind;
    this.fallbackMode = fallbackMode;
    this.fallbackQuery = fallbackQuery;
    this.fallbackTabType = fallbackTabType;
    this.searchCount = searchCount;
    this.mode = mode;
    this.tabType = tabType;
    this.query = query;
    this.offset = 0;
    this.page = 1;
    this.sessionId = '';
    this.cellId = '';
    this.hasMore = true;
    this.loaded = false;
  }

  public static homepage(tabType: number, forcedKind: string): FqHomeSource {
    return new FqHomeSource(FQ_SOURCE_HOMEPAGE, tabType, '', forcedKind, -1, '', 0);
  }

  /** homepage 推荐 + search 兜底：推荐游标停走后由 search 续页。 */
  public static homepageFallback(tabType: number, forcedKind: string,
    fallbackMode: number, fallbackQuery: string, fallbackTabType: number): FqHomeSource {
    return new FqHomeSource(FQ_SOURCE_HOMEPAGE, tabType, '', forcedKind,
      fallbackMode, fallbackQuery, fallbackTabType);
  }

  public static search(query: string, tabType: number, forcedKind: string,
    count: number = 10): FqHomeSource {
    return new FqHomeSource(FQ_SOURCE_SEARCH, tabType, query, forcedKind, -1, '', 0, count);
  }

  /** 纯旧版页码搜索源（首页频道分类模式：分类关键词直搜，无推荐阶段）。 */
  public static pagedSearch(query: string, forcedKind: string): FqHomeSource {
    return new FqHomeSource(FQ_SOURCE_SEARCH_PAGED, 0, query, forcedKind, -1, '', 0);
  }

  /** 红果原生 catalog 源（短剧页看剧/漫剧网格频道）：query 承载红果
   * category（short_play/comic_series），page 递增 + hasMore 翻页；
   * 红果失败/熔断时同一次调用内转入 fallbackMode 番茄兜底链路。 */
  public static hongguoCatalog(category: string, forcedKind: string,
    fallbackMode: number, fallbackQuery: string, fallbackTabType: number): FqHomeSource {
    return new FqHomeSource(FQ_SOURCE_HONGGUO_CATALOG, 0, category, forcedKind,
      fallbackMode, fallbackQuery, fallbackTabType);
  }

  /** hg源 landpage 维度分类源（短剧/漫剧分类流）：genre 为 landpage 频道
   *  （'short_play'/'comic_series'），query 为维度参数串（gender/theme/role/
   *  epoch/sort/online_time），page 递增 + hasMore 翻页；结果服务端按维度
   *  精确过滤，无番茄兜底（失败显错可重试）。 */
  public static hongguoDiscovery(genre: string, query: string,
    forcedKind: string): FqHomeSource {
    const source: FqHomeSource =
      new FqHomeSource(FQ_SOURCE_HONGGUO_DISCOVERY, 0, query, forcedKind, -1, '', 0);
    source.hgChannel = genre;
    return source;
  }

  /** hg源 landpage 维度分类源 + 番茄兜底续刷（首页账号个性化频道）：红果
   *  内容池翻完（漫剧池有限）自动接 fallbackMode 番茄流继续翻页，失败亦同，
   *  对齐番茄源「一直刷新更多」；分类果子源（无兜底）仍用 hongguoDiscovery。 */
  public static hongguoDiscoveryFallback(genre: string, query: string, forcedKind: string,
    fallbackMode: number, fallbackQuery: string, fallbackTabType: number): FqHomeSource {
    const source: FqHomeSource = new FqHomeSource(FQ_SOURCE_HONGGUO_DISCOVERY, 0, query,
      forcedKind, fallbackMode, fallbackQuery, fallbackTabType);
    source.hgChannel = genre;
    return source;
  }

  /** 回到初始阶段（loadFirst/restore 前调用）。 */
  public reset(): void {
    this.mode = this.primaryMode;
    this.tabType = this.primaryTabType;
    this.query = this.primaryQuery;
    this.offset = 0;
    this.page = 1;
    this.sessionId = '';
    this.hasMore = true;
    this.loaded = false;
    this.fallbackUsed = false;
  }
}

/** 一个频道的聚合流：多源加载、交错合并、去重。 */
export class FqHomeFeed {
  private readonly sources: FqHomeSource[];
  /** 分类词过滤（fqapp SearchFilters.tag）：非空时按 fqapp 规则过滤已加载
   *  条目——分类标签非空必须命中分类词，无分类标签才回退标题匹配；
   *  上游不支持按分类下推搜索，过滤在客户端加载后进行（翻页新条目同样过滤）。 */
  private readonly tagFilter: string;
  private merged: FqMediaItem[] = [];
  private seen: Set<string> = new Set<string>();
  private exhausted: boolean = false;
  private pendingErrorMessage: string = '';
  private moreErrorMessage: string = '';

  constructor(sources: FqHomeSource[], tagFilter: string = '') {
    this.sources = sources;
    this.tagFilter = tagFilter;
  }

  /** 分类词过滤（fqapp SearchFilters.matches 的 tag 段）。 */
  private applyTagFilter(items: FqMediaItem[]): FqMediaItem[] {
    if (this.tagFilter.length === 0) {
      return items;
    }
    const out: FqMediaItem[] = [];
    for (const item of items) {
      const hit: boolean = item.categories.length > 0
        ? this.categoryHit(item.categories)
        : item.title.includes(this.tagFilter);
      if (hit) {
        out.push(item);
      }
    }
    return out;
  }

  /** 分类 chips 任一包含分类词即命中（fqapp categories.any(contains)）。 */
  private categoryHit(categories: string[]): boolean {
    for (const category of categories) {
      if (category.includes(this.tagFilter)) {
        return true;
      }
    }
    return false;
  }

  /** 冷启动秒显：把持久化条目灌入 merged/seen，翻页源保持未加载态；
   * 触底 loadMore 拉各源首页、按 kind:id 去重后仅追加新条目（前缀不变），
   * 与 fqapp 首页持久化后续拉语义一致。 */
  public continueFrom(items: FqMediaItem[]): void {
    this.merged = items.slice();
    const seen: Set<string> = new Set<string>();
    for (const item of items) {
      seen.add(`${item.kind}:${item.id}`);
    }
    this.seen = seen;
    this.exhausted = false;
    this.pendingErrorMessage = '';
    this.moreErrorMessage = '';
  }

  /** 最近一次翻页失败的用户可读错误（空 = 无失败）；失败页必须可见，不能被
    * hasMore=false 谎称为「已显示全部」（fqapp loadMore catch 语义）。 */
  public get moreError(): string {
    return this.moreErrorMessage;
  }

  /** 当前全量条目（前 3 项供焦点轮播，其余供网格）。
   *  必须返回副本：内部数组翻页时原地 push，调用方若持有同一引用，
   *  @Local/@Trace 同引用再赋值不触发通知，ForEach/Swiper 不重渲染，
   *  造成「数据已增长、界面永远停在第一页」的卡死。 */
  public items(): FqMediaItem[] {
    return this.merged.slice();
  }

  public totalCount(): number {
    return this.merged.length;
  }

  public get hasMore(): boolean {
    if (this.exhausted) {
      return false;
    }
    for (const source of this.sources) {
      if (source.hasMore) {
        return true;
      }
    }
    return false;
  }

  /** 首屏：各源并发首页；全败抛首个错误，部分失败降级继续。 */
  public async loadFirst(): Promise<void> {
    this.merged = [];
    this.seen.clear();
    this.exhausted = false;
    this.pendingErrorMessage = '';
    this.moreErrorMessage = '';

    const groups: FqMediaItem[][] = [];
    const tasks: Promise<boolean>[] = [];
    for (const source of this.sources) {
      source.reset();
      tasks.push(this.loadSourceSafe(source, groups));
    }
    const results: boolean[] = await Promise.all(tasks);
    this.mergeGroups(groups);

    let succeeded: number = 0;
    for (const ok of results) {
      if (ok) {
        succeeded += 1;
      }
    }
    if (this.sources.length > 0 && succeeded === 0 && this.pendingErrorMessage.length > 0) {
      throw new FqRequestError(this.pendingErrorMessage, 0);
    }
    this.pendingErrorMessage = '';
  }

  /** 翻页：对仍有游标的源并发下一页并追加；未加载过的源（冷启动缓存态）拉首页。
   * 返回本次新增条数。 */
  public async loadMore(): Promise<number> {
    if (this.exhausted) {
      return 0;
    }
    const active: FqHomeSource[] = [];
    for (const source of this.sources) {
      if (source.hasMore) {
        active.push(source);
      }
    }
    if (active.length === 0) {
      this.exhausted = true;
      return 0;
    }
    const groups: FqMediaItem[][] = [];
    const tasks: Promise<boolean>[] = [];
    for (const source of active) {
      tasks.push(this.loadSourceSafe(source, groups));
    }
    const results: boolean[] = await Promise.all(tasks);
    const added: number = this.mergeGroups(groups);
    // fqapp `_applyFetched`：整页重复且各源均无游标时才收尾；
    // 兜底阶段已武装/游标仍在推进时继续等待下次触底。
    // 翻页失败记录错误供频道尾部「点击重试」判断（fqapp：失败页不能
    // 静默谎称已到底；hasMore=false 只是停掉自动重试循环）。
    let failed: boolean = false;
    for (const ok of results) {
      if (!ok) {
        failed = true;
      }
    }
    this.moreErrorMessage = failed ? this.pendingErrorMessage : '';
    if (added === 0 && !this.hasMore) {
      this.exhausted = true;
    }
    return added;
  }

  private async loadSourceSafe(source: FqHomeSource, groups: FqMediaItem[][]): Promise<boolean> {
    try {
      // 过滤放在 stage 返回后：stage 内部 hasMore 判定仍用原始条目，
      // 整页被分类词滤空时游标照常推进（客户端过滤不阻断翻页）。
      const items: FqMediaItem[] = this.applyTagFilter(await this.loadSource(source));
      source.loaded = true;
      if (items.length > 0) {
        groups.push(items);
      }
      return true;
    } catch (error) {
      source.loaded = true;
      source.hasMore = false;
      FqLog.w('home', `首页源加载失败(${source.query.length > 0 ? source.query : `t${source.tabType}`}): ${fqErrorMessage(error)}`);
      if (this.pendingErrorMessage.length === 0) {
        this.pendingErrorMessage = fqErrorMessage(error);
      }
      return false;
    }
  }

  private async loadSource(source: FqHomeSource): Promise<FqMediaItem[]> {
    if (source.mode === FQ_SOURCE_HONGGUO_DISCOVERY) {
      try {
        return await this.loadHongguoDiscoveryStage(source);
      } catch (error) {
        if (source.fallbackMode < 0 || source.fallbackUsed) {
          throw new FqRequestError(fqErrorMessage(error), 0);
        }
        // 红果子源失败：转入番茄兜底续刷（首页个性化频道）。
        FqLog.w('home', `红果子源请求失败，转入番茄兜底(t${source.fallbackTabType}): ${fqErrorMessage(error)}`);
        this.enterFallback(source);
      }
    }
    if (source.mode === FQ_SOURCE_HONGGUO_CATALOG) {
      try {
        return await this.loadHongguoCatalogStage(source);
      } catch (error) {
        if (source.fallbackMode < 0 || source.fallbackUsed) {
          throw new FqRequestError(fqErrorMessage(error), 0);
        }
        // 红果失败/熔断：同一次调用内转入番茄兜底（fqapp 推荐故障 fall through 语义）。
        FqLog.w('home', `红果源请求失败，转入番茄兜底(${source.fallbackQuery}): ${fqErrorMessage(error)}`);
        this.enterFallback(source);
      }
    }
    if (source.mode === FQ_SOURCE_HOMEPAGE) {
      let items: FqMediaItem[] = [];
      let failed: boolean = false;
      try {
        items = await this.loadHomepageStage(source);
      } catch (error) {
        if (source.fallbackMode < 0 || source.fallbackUsed) {
          throw new FqRequestError(fqErrorMessage(error), 0);
        }
        // 推荐接口故障不应让整个频道停摆（fqapp：fall through to search）。
        failed = true;
        FqLog.w('home', `推荐流请求失败，转入搜索兜底(${source.fallbackQuery}): ${fqErrorMessage(error)}`);
        this.enterFallback(source);
      }
      if (!failed && (items.length > 0 || source.mode === FQ_SOURCE_HOMEPAGE)) {
        return items;
      }
      // 空页且无游标：立即请求 search 兜底首页（fqapp `_loadInitial` 同语义）。
    }
    if (source.mode === FQ_SOURCE_SEARCH_PAGED) {
      return await this.loadPagedStage(source);
    }
    return await this.loadCursorStage(source);
  }

  private async fetchHomepage(tabType: number, offset: number, sessionId: string): Promise<FqHomePage> {
    const context = appState.abilityContext;
    // 短剧页推荐（t16）红果账号下改走红果「随心看」推荐流；失败回退匿名流。
    if (context !== null && tabType === 16 && fqPersonalRecommendMode(context) === 'hongguo') {
      try {
        const hgFeed: FqHomePage | null =
          await fqFetchHongguoFeedHomepage(context, offset, sessionId);
        if (hgFeed !== null && (hgFeed.items.length > 0 || hgFeed.cellId.length > 0)) {
          return hgFeed;
        }
      } catch (error) {
        FqLog.w('home', `随心看首段失败，回退匿名流(t16): ${fqErrorMessage(error)}`);
      }
      return await FqBackend.get().homepagePage(tabType, offset, sessionId);
    }
    if (appState.personalRecommend && context !== null) {
      try {
        const personal: FqHomePage | null =
          await fqFetchPersonalHomepage(context, tabType, offset, sessionId);
        if (personal !== null && (personal.items.length > 0 || personal.cellId.length > 0)) {
          return personal;
        }
      } catch (error) {
        FqLog.w('home', `账号推荐首段失败，回退匿名流(t${tabType}): ${fqErrorMessage(error)}`);
      }
    }
    return await FqBackend.get().homepagePage(tabType, offset, sessionId);
  }

  private async fetchSeriesFeed(tabType: number, cellId: string, offset: number,
    sessionId: string): Promise<FqHomePage> {
    const context = appState.abilityContext;
    // 短剧页推荐（t16）红果账号下：随心看 cell/change 续刷；失败回退匿名流。
    if (context !== null && tabType === 16 && fqPersonalRecommendMode(context) === 'hongguo') {
      try {
        const hgFeed: FqHomePage | null =
          await fqFetchHongguoFeedSeriesFeed(context, cellId, offset, sessionId);
        if (hgFeed !== null && hgFeed.items.length > 0) {
          return hgFeed;
        }
      } catch (error) {
        FqLog.w('home', `随心看分页失败，回退匿名流(t16): ${fqErrorMessage(error)}`);
      }
      return await FqBackend.get().seriesFeedPage(tabType, cellId, offset, sessionId);
    }
    if (appState.personalRecommend && context !== null) {
      try {
        const personal: FqHomePage | null =
          await fqFetchPersonalSeriesFeed(context, tabType, cellId, offset, sessionId);
        if (personal !== null && personal.items.length > 0) {
          return personal;
        }
      } catch (error) {
        FqLog.w('home', `账号推荐分页失败，回退匿名流(t${tabType}): ${fqErrorMessage(error)}`);
      }
    }
    return await FqBackend.get().seriesFeedPage(tabType, cellId, offset, sessionId);
  }

  /**
   * homepage 推荐阶段（fqapp `homepagePage` 两段语义）：
   * - series-flow 频道（t5/t8）：第一段只负责开 cell（cell_id_str + session），
   *   内容翻页走官方第二段 series-feed（cell/change）；已知 cell 的翻页直接打第二段。
   * - 其余频道：tab 游标推进，游标停走转入 search 兜底（fqapp recommendExhausted）。
   */
  private async loadHomepageStage(source: FqHomeSource): Promise<FqMediaItem[]> {
    const seriesFlow: boolean = FQ_SERIES_FLOW_TABS.indexOf(source.tabType) >= 0;
    // 已知 cell 的翻页：第二段游标与第一段不是一回事，直接打第二段。
    if (seriesFlow && source.offset > 0 && source.cellId.length > 0) {
      const flow: FqHomePage = await this.fetchSeriesFeed(
        source.tabType, source.cellId, source.offset, source.sessionId);
      if (flow.items.length > 0) {
        this.advanceSeriesCursor(source, flow);
        return this.applyForcedKind(flow.items, source.forcedKind);
      }
      // 第二段空页：退回第一段结果。
    }
    const page: FqHomePage = await this.fetchHomepage(source.tabType, source.offset, source.sessionId);
    const items: FqMediaItem[] = this.applyForcedKind(page.items, source.forcedKind);
    if (!seriesFlow) {
      if (page.nextOffset > 0) {
        source.offset = page.nextOffset;
        if (page.sessionId.length > 0) {
          source.sessionId = page.sessionId;
        }
      } else {
        this.enterFallback(source);
      }
      return items;
    }
    // series-flow：第一段成功且尚未用当前参数试过第二段时，提取 cell 走第二段
    //（fqapp：`flow ?? tab.page`，第二段结果整体替换第一段）。
    if (!(source.offset > 0 && source.cellId.length > 0)) {
      const cellId: string = page.cellId.length > 0 ? page.cellId : source.cellId;
      if (cellId.length > 0) {
        source.cellId = cellId;
        const sessionId: string = source.sessionId.length > 0 ? source.sessionId : page.sessionId;
        const flow: FqHomePage =
          await this.fetchSeriesFeed(source.tabType, cellId, source.offset, sessionId);
        if (flow.items.length > 0) {
          this.advanceSeriesCursor(source, flow);
          return this.applyForcedKind(flow.items, source.forcedKind);
        }
      }
    }
    if (page.nextOffset > 0) {
      source.offset = page.nextOffset;
      if (page.sessionId.length > 0) {
        source.sessionId = page.sessionId;
      }
    } else {
      this.enterFallback(source);
    }
    return items;
  }

  /** 第二段游标推进；游标停走（≤当前 offset）视为推荐流走完，转入 search 兜底。 */
  private advanceSeriesCursor(source: FqHomeSource, flow: FqHomePage): void {
    if (flow.nextOffset > 0 && flow.nextOffset > source.offset) {
      source.offset = flow.nextOffset;
      if (flow.sessionId.length > 0) {
        source.sessionId = flow.sessionId;
      }
    } else {
      this.enterFallback(source);
    }
  }

  /** 红果 catalog 阶段：page 递增 + hasMore 翻页（FqBackend.hongguoGridPage
   *  内置健康熔断：熔断期请求直接抛错，由 loadSource 转入番茄兜底）。 */
  private async loadHongguoCatalogStage(source: FqHomeSource): Promise<FqMediaItem[]> {
    const backend: FqBackend = FqBackend.get();
    const page: FqHongguoGridPage =
      await backend.hongguoGridPage(source.query, source.page, source.forcedKind);
    source.hasMore = page.hasMore;
    source.page += 1;
    return page.items;
  }

  /** hg源 landpage 维度分类阶段：page 递增 + hasMore 翻页（服务端按维度
   *  精确过滤，无客户端二次过滤）；首页顺带回写筛选面板（果子源分类树活取）。
   *  红果内容池翻完（漫剧池有限）：有番茄兜底时接续兜底流继续翻页，
   *  对齐番茄源「一直刷新更多」（分类果子源无兜底，翻完正常收尾）。 */
  private async loadHongguoDiscoveryStage(source: FqHomeSource): Promise<FqMediaItem[]> {
    const backend: FqBackend = FqBackend.get();
    const page: FqHongguoDiscoveryPage =
      await backend.hongguoDiscoveryPage(source.hgChannel, source.query, source.page, source.forcedKind);
    source.hasMore = page.hasMore;
    source.page += 1;
    if (page.rows.length > 0) {
      fqUpdateHgPanel(source.hgChannel, page.rows);
    }
    if (!page.hasMore && source.fallbackMode >= 0 && !source.fallbackUsed) {
      this.enterFallback(source);
      source.hasMore = true;
    }
    return page.items;
  }

  private async loadPagedStage(source: FqHomeSource): Promise<FqMediaItem[]> {
    const backend: FqBackend = FqBackend.get();
    const tabs: FqSearchTab[] = await backend.searchTabsPaged(source.query, source.page);
    const items: FqMediaItem[] = this.searchStageItems(tabs, source.query, source.forcedKind);
    source.hasMore = items.length > 0;
    source.page += 1;
    return items;
  }

  /** v1 /api/v1/search 游标阶段（漫画/漫剧/短剧）。
   * 分栏标题是频道名（短剧/漫画/漫剧）而非检索词，不做标题匹配：
   * 聚合各分栏按 kind 过滤，翻页游标取首个命中分栏。
   * hasMore 对齐 fqapp `_searchProgress`（漫剧/漫画/听书分支）：只看分栏游标
   * 是否推进（tab.hasMore && next > offset），与 kind 过滤后剩多少无关——
   * 漫剧分类词偏视频向时整页 0 条漫剧也不能判死源，游标照常推进继续扫。 */
  private async loadCursorStage(source: FqHomeSource): Promise<FqMediaItem[]> {
    const backend: FqBackend = FqBackend.get();
    const tabs: FqSearchTab[] =
      await backend.searchTabs(source.query, source.tabType, source.offset, source.searchCount);
    const items: FqMediaItem[] = [];
    let hasMore: boolean = false;
    let nextOffset: number = 0;
    for (const tab of tabs) {
      const matched: FqMediaItem[] = this.filterByKind(tab.items, source.forcedKind);
      for (const item of matched) {
        items.push(item);
      }
      if (!hasMore && tab.hasMore) {
        // 漫画搜索源：上游未给游标（next_offset=0）/游标不前进时按页大小递推
        // （对齐 fqapp `_searchProgress` 的 `offset + 10` 兼容分支）；
        // 其他源维持「只认 next_offset」的既有行为不受影响（2026-12-21）
        if (source.forcedKind !== 'manga' && tab.nextOffset <= source.offset) {
          continue;
        }
        const candidate: number = tab.nextOffset > source.offset
          ? tab.nextOffset
          : source.offset + Math.max(1, source.searchCount);
        hasMore = true;
        nextOffset = candidate;
      }
    }
    if (hasMore) {
      source.offset = nextOffset;
    } else {
      source.hasMore = false;
    }
    return items;
  }

  /** 转入 search 兜底阶段；无兜底或兜底已用过则收尾（兜底只转一次：
   *  discovery→homepage 接力后 readonly 兜底配置不能清空，靠 fallbackUsed
   *  防止游标停走时被循环重置回第一页）。 */
  private enterFallback(source: FqHomeSource): void {
    if (source.fallbackMode < 0 || source.fallbackUsed) {
      source.hasMore = false;
      return;
    }
    source.fallbackUsed = true;
    source.mode = source.fallbackMode;
    source.query = source.fallbackQuery;
    source.tabType = source.fallbackTabType;
    source.offset = 0;
    source.page = 1;
  }

  /** fqapp `_searchItems`：标题互含匹配（无匹配取全部分栏），按 kind 过滤
   *  （kind 为空 = 不过滤，首页推荐频道分类不限类目）。 */
  private searchStageItems(tabs: FqSearchTab[], label: string, kind: string): FqMediaItem[] {
    const matching: FqSearchTab[] = [];
    for (const tab of tabs) {
      if (tab.title.length > 0 && (tab.title.includes(label) || label.includes(tab.title))) {
        matching.push(tab);
      }
    }
    const selected: FqSearchTab[] = matching.length > 0 ? matching : tabs;
    const out: FqMediaItem[] = [];
    for (const tab of selected) {
      for (const item of tab.items) {
        if (kind.length === 0 || item.kind === kind) {
          out.push(item);
        }
      }
    }
    return out;
  }

  private filterByKind(items: FqMediaItem[], kind: string): FqMediaItem[] {
    const out: FqMediaItem[] = [];
    for (const item of items) {
      if (item.kind === kind) {
        out.push(item);
      }
    }
    return out;
  }

  /** fqapp `_forceKind`：目标非 manju 时剔除 manju 项，其余强制 kind。 */
  private applyForcedKind(items: FqMediaItem[], forcedKind: string): FqMediaItem[] {
    if (forcedKind.length === 0) {
      return items;
    }
    const out: FqMediaItem[] = [];
    for (const item of items) {
      if (forcedKind !== 'manju' && item.kind === 'manju') {
        continue;
      }
      if (item.kind === forcedKind) {
        out.push(item);
        continue;
      }
      out.push(new FqMediaItem(
        item.id,
        item.title,
        item.cover,
        item.author,
        item.badge,
        item.ep,
        forcedKind,
        item.score,
        item.intro,
        item.seriesId,
        item.episodeId,
        item.followerCount,
        item.tag,
        'fanqie',
        item.creationStatus,
        item.categories,
        item.aiGenerated,
      ));
    }
    return out;
  }

  /** fqapp `_interleave`：按索引轮询拼接各组。 */
  private interleave(groups: FqMediaItem[][]): FqMediaItem[] {
    const out: FqMediaItem[] = [];
    let index: number = 0;
    let remaining: boolean = true;
    while (remaining) {
      remaining = false;
      for (const group of groups) {
        if (index < group.length) {
          out.push(group[index]);
          remaining = true;
        }
      }
      index += 1;
    }
    return out;
  }

  /** 交错合并并入全量数组（'kind:id' 去重），返回新增条数。 */
  private mergeGroups(groups: FqMediaItem[][]): number {
    const interleaved: FqMediaItem[] = this.interleave(groups);
    let added: number = 0;
    for (const item of interleaved) {
      if (item.id.length === 0) {
        continue;
      }
      const key: string = `${item.kind}:${item.id}`;
      if (this.seen.has(key)) {
        continue;
      }
      this.seen.add(key);
      this.merged.push(item);
      added += 1;
    }
    return added;
  }
}

/** 3 列封面网格的行数据源：一行 = slice(startSkip + row*3, +3)。 */
export class FqHomeRowDataSource implements IDataSource {
  private items: FqMediaItem[] = [];
  private readonly startSkip: number;
  private listeners: DataChangeListener[] = [];

  constructor(startSkip: number) {
    this.startSkip = startSkip;
  }

  totalCount(): number {
    return Math.max(0, this.items.length - this.startSkip);
  }

  getData(index: number): FqMediaItem {
    return this.items[this.startSkip + index];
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

  /** 整体替换（首屏/切换频道）。内容不变不通知、纯追加按索引增量通知
   *  （onDataAdd），避免补拉循环里整网格 onDataReloaded 重建导致封面闪烁；
   *  仅前缀失配（换源/清空）才整体 reload。 */
  setItems(items: FqMediaItem[]): void {
    const oldTotal: number = Math.max(0, this.items.length - this.startSkip);
    let prefix: number = 0;
    const maxPrefix: number = Math.min(this.items.length, items.length);
    while (prefix < maxPrefix && this.items[prefix] === items[prefix]) {
      prefix += 1;
    }
    if (this.items.length === items.length && prefix === items.length) {
      return;
    }
    const appendOnly: boolean = prefix === this.items.length && items.length > this.items.length;
    this.items = items;
    if (appendOnly) {
      const newTotal: number = Math.max(0, items.length - this.startSkip);
      for (let index: number = oldTotal; index < newTotal; index++) {
        for (const listener of this.listeners) {
          listener.onDataAdd(index);
        }
      }
      return;
    }
    this.notifyReload();
  }

  private notifyReload(): void {
    for (const listener of this.listeners) {
      listener.onDataReloaded();
    }
  }
}
