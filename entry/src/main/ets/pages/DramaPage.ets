/**
 * 短剧页（主 Tab 第 2 位，对齐 fqapp drama_page.dart 五频道结构）：
 * - 顶部走 CommonNav 标题栏：标题行整行搜索框（stackBuilder，无标题文本/返回键，
 *   漫剧频道进搜索漫剧类目，其余进短剧类目）+ bottomBuilder 频道条
 *   （推荐 / 看剧 / 漫剧 / 最近 / 收藏，tab 16→24sp 动画 + 底部指示条，
 *   选中主题色；双击已选标签回顶——近距离平滑、远距离直接跳顶对齐目录 sheet）；
 *   最近/收藏频道 bottomBuilder 追加筛选行（全部/短剧/漫剧，未选中沉浸材质）；
 *   推荐频道标题栏常驻模糊（BlurStrategy.ENABLE，Swiper 不触发自适应模糊），
 *   其余频道随列表滚动自适应；非推荐频道列表经 contentStartOffset/contentEndOffset
 *   避让顶部标题栏与底部手势条，网格用 LazyForEach 按需加载；
 * - 推荐：竖向 Swiper 逐卡切换（mpv surface 静态铺底 contain 居中，
 *   活动卡封面隐藏露出画面，触底预取；频道切走整体隐藏并暂停存档、
 *   切回续播，surface 不销毁保活）；
 *   信息层（官方 cjc.xml）：药丸行（观看全集 / 选集）+ 剧名行（进详情）+
 *   类型 chips + 「第N集丨」简介展开 + AI 声明；选集走 FqStoryPanel 半模态；
 * - 看剧 / 漫剧：t8 / t24 海报网格（3 列深色卡片，点击直进播放页）；
 * - 最近：观看历史（FqWatchedStore historyAll，全部/短剧/漫剧筛选，
 *   「已看到第N集」副标题）；收藏：书架短剧/漫剧（同款筛选与卡片）；
 * - 已看/续播直接写 FqWatchedStore，播放位置同时记入观看历史
 *   （recordHistory upsert，最近频道数据源，与播放页/听书视频页同链路）；
 * - 自动播放仅限「短剧主 Tab + 推荐频道 + 页面可见 + 应用前台」：
 *   主 Tab 切走经 @Monitor(currTabsIndex) 暂停（tabPaused 复位续播）；
 *   切频道 / 路由压顶分别经 channelPaused / visibilityPaused 暂停复位；
 *   条件不满足时加载完成只 open 不起播（open(media, false)）；
 *   切后台走 backgroundPauseHandlers（不自动恢复）；常亮跟随可见性。
 */

import { hilog } from '@kit.PerformanceAnalysisKit';
import { TitleBarContentOptions, BlurStrategy } from '@kit.UIDesignKit';
import { CommonNav } from '../view/CommonNav';
import { CommonSearch, CommonLoading } from '../view/CommonCom';
import { FqMediaItem, FqChapter, FqEpisodeSource, FqRelatedSeries, fqKindToTab } from '../model/FqModels';
import { fqDockAutoHide } from '../utils/FqDockAutoHide';
import { fqIsDramaTabActive } from '../model/FqTabsModels';
import { PlayerNavParams, SearchNavParams, fqPushBookOrDetail, ROUTE_PLAYER, ROUTE_SEARCH } from '../model/FqNavModels';
import { FqHomeFeed, FqHomeSource, FQ_SOURCE_SEARCH_PAGED, FQ_SOURCE_SEARCH } from '../core/FqHomeFeed';
import { FqHomeCache } from '../core/FqHomeCache';
import { FqBackend, FqRequestError, fqErrorMessage } from '../core/FqBackend';
import { FqWatchedStore, FqWatchedProgress, FqWatchHistoryRecord } from '../core/FqWatchedStore';
import { FqShelfStore, FqShelfItem } from '../core/FqShelfStore';
import { FqShelfAdd } from '../utils/FqShelfAdd';
import { FQ_AUTO_CACHE_LOG_TAG, FQ_HONGGUO_STREAM_FALLBACK_MAX } from '../core/FqHongguoConst';
import { FqAppSettingsStore } from '../core/FqAppSettingsStore';
import { fqHongguoQualityHeight } from '../core/FqParser';
import { fqPersonalRecommendMode } from '../core/FqPersonalRecommend';
import { FqDramaCacheStore } from '../core/FqDramaCacheStore';
import { fqAudioSession } from '../core/FqAudioSession';
import { NavPathUtils } from '../utils/NavPathUtils';
import { FqWindowManager } from '../utils/FqWindowManager';
import { textImmersiveModifier } from '../utils/ModifierUtils';
import { appState, AppState } from '../entryability/AppState';
import { FqMediaCard } from '../view/FqMediaCard';
import { feedColumns } from '../utils/BreakpointUtils';
import { FqStoryPanel } from '../view/FqStoryPanel';
import { FqRelatedSheet } from '../view/sheet/FqRelatedSheet';
import { FqSheetOptions } from '../view/sheet/CommonSheet';
import { Player, PlayerSurface, Media, PlayerConfig } from '@mpv-ohos/mpv-arkts';

/** 频道名（下标即频道：0 推荐 / 1 看剧 / 2 漫剧 / 3 最近 / 4 收藏）。 */
const FQ_DRAMA_CHANNELS: string[] = ['推荐', '看剧', '漫剧', '最近', '收藏'];

/** 最近频道筛选（0 全部 / 1 短剧 / 2 漫剧）。 */
const FQ_RECENT_FILTERS: string[] = ['全部', '短剧', '漫剧'];

/** 频道条高（fqapp _dramaStripBaseHeight）。 */
const FQ_DRAMA_STRIP_HEIGHT: number = 38;

/** HDS 标题栏标题行高（MINI 模式）。 */
const FQ_DRAMA_TITLE_ROW_HEIGHT: number = 56;

/** 最近/收藏筛选行高。 */
const FQ_DRAMA_FILTER_ROW_HEIGHT: number = 30;

/** bottomBuilder 行间距与底部留白。 */
const FQ_DRAMA_CHROME_GAP: number = 4;

/** 搜索框与频道条的间隔。 */
const FQ_DRAMA_CHROME_TOP_GAP: number = 10;

/** 标题栏 bottomBuilder 高（频道条）。 */
const FQ_DRAMA_CHROME_HEIGHT: number =
  FQ_DRAMA_CHROME_TOP_GAP + FQ_DRAMA_STRIP_HEIGHT + FQ_DRAMA_CHROME_GAP;

/** 标题栏 bottomBuilder 高（频道条 + 最近/收藏筛选行）。 */
const FQ_DRAMA_CHROME_FILTER_HEIGHT: number =
  FQ_DRAMA_CHROME_HEIGHT + FQ_DRAMA_CHROME_GAP + FQ_DRAMA_FILTER_ROW_HEIGHT;

/** 双击标签回顶：滚动距离不超过该值平滑回顶，超过直接跳顶
 *  （对齐目录 sheet 双击标题栏：远距离平滑滚动会逐行扫过中间条目，LazyForEach 反复建/销毁掉帧）。 */
const FQ_DRAMA_TOP_SMOOTH_MAX: number = 1200;

/** 横屏片源 contain 居中后的上移比例（占剩余黑边高度；竖屏片源居中不动）。 */
const FQ_DRAMA_LANDSCAPE_LIFT: number = 0.15;

/** 最近/收藏卡片数据（历史记录与书架条目统一成卡片模型）。 */
class FqDramaHistoryCardData {
  readonly id: string;
  readonly kind: string;
  readonly title: string;
  readonly cover: string;
  readonly subtitle: string;

  constructor(id: string, kind: string, title: string, cover: string, subtitle: string) {
    this.id = id;
    this.kind = kind;
    this.title = title;
    this.cover = cover;
    this.subtitle = subtitle;
  }
}

/** 看剧/漫剧网格频道状态（@Trace 供子组件观察；feed/token 等非渲染字段不追踪）。 */
@ObservedV2
class FqDramaGridState {
  @Trace items: FqMediaItem[] = [];
  @Trace loading: boolean = false;
  @Trace errorMsg: string = '';
  @Trace hasMore: boolean = false;
  feed: FqHomeFeed | null = null;
  token: number = 0;
  moreInFlight: boolean = false;
  loaded: boolean = false;
  /** 建源时的「视频播放源」档位（与当前设置不一致时重建 feed）。 */
  fanqieOnly: boolean = false;
}

/** 看剧/漫剧网格 LazyForEach 数据源：纯追加按索引增量通知（onDataAdd），
 *  前缀失配（换源/清空/筛选）才整体 reload，避免条目多时整网格重建闪烁卡顿。 */
class FqDramaItemsDataSource implements IDataSource {
  private items: FqMediaItem[] = [];
  private listeners: DataChangeListener[] = [];

  totalCount(): number {
    return this.items.length;
  }

  getData(index: number): FqMediaItem {
    return this.items[index];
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

  setItems(items: FqMediaItem[]): void {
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
      for (let index: number = prefix; index < items.length; index++) {
        for (const listener of this.listeners) {
          listener.onDataAdd(index);
        }
      }
      return;
    }
    for (const listener of this.listeners) {
      listener.onDataReloaded();
    }
  }
}

/** 最近/收藏网格 LazyForEach 数据源（同款增量通知策略）。 */
class FqDramaCardsDataSource implements IDataSource {
  private cards: FqDramaHistoryCardData[] = [];
  private listeners: DataChangeListener[] = [];

  totalCount(): number {
    return this.cards.length;
  }

  getData(index: number): FqDramaHistoryCardData {
    return this.cards[index];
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

  setCards(cards: FqDramaHistoryCardData[]): void {
    if (this.cards.length === cards.length) {
      let same: boolean = true;
      for (let index: number = 0; index < cards.length; index++) {
        if (this.cards[index] !== cards[index]) {
          same = false;
          break;
        }
      }
      if (same) {
        return;
      }
    }
    this.cards = cards;
    for (const listener of this.listeners) {
      listener.onDataReloaded();
    }
  }
}

/** 海报卡副标题（首页卡片同款排版后集数由封面右下角角标承载，副行只留分类）。 */
function fqDramaGridSubLabel(item: FqMediaItem): string {
  const parts: string[] = [];
  const max: number = Math.min(item.categories.length, 2);
  for (let index: number = 0; index < max; index++) {
    if (item.categories[index].length > 0) {
      parts.push(item.categories[index]);
    }
  }
  return parts.join('·');
}

/** 看剧/漫剧海报网格（首页「发现更多好故事」同款 FqMediaCard：
 *  评分角标 + 热门/上新渐变角标 + 分类副行；点击直进播放页）。 */
@ComponentV2
struct FqDramaPosterGrid {
  @Param grid: FqDramaGridState = new FqDramaGridState();
  @Param itemsSource: FqDramaItemsDataSource = new FqDramaItemsDataSource();
  @Param scroller: Scroller = new Scroller();
  @Param lanes: number = 2;
  @Param emptyText: string = '暂无内容';
  @Param topInset: number = 0;
  @Param bottomInset: number = 0;
  @Param retryClick: () => void = (): void => {};
  @Param loadMoreClick: () => void = (): void => {};
  @Param itemClick: (item: FqMediaItem) => void = (_item: FqMediaItem): void => {};

  build() {
    if (this.grid.loading && this.grid.items.length === 0) {
      Column({ space: 12 }) {
        CommonLoading({ loadColor: appState.accentColor })
        Text('正在加载…')
          .fontSize(14)
          .fontColor($r('sys.color.font_secondary'))
      }
      .width('100%')
      .height('100%')
      .padding({ top: this.topInset })
      .justifyContent(FlexAlign.Center)
      .alignItems(HorizontalAlign.Center)
    } else if (this.grid.errorMsg.length > 0) {
      // 首屏或翻页失败都整页报错 + 重试（fqapp `_browseGrid`：state.error
      // 直接换错误页，失败页不能静默谎称已到底）。
      Column({ space: 16 }) {
        Text(this.grid.errorMsg)
          .fontSize(14)
          .fontColor($r('sys.color.font_secondary'))
          .textAlign(TextAlign.Center)
          .padding({ left: 24, right: 24 })
        Button('重试')
          .fontSize(14)
          .fontColor(Color.White)
          .backgroundColor(appState.accentColor)
          .borderRadius(18)
          .padding({ left: 24, right: 24, top: 7, bottom: 7 })
          .onClick((): void => {
            this.retryClick();
          })
      }
      .width('100%')
      .height('100%')
      .padding({ top: this.topInset })
      .justifyContent(FlexAlign.Center)
      .alignItems(HorizontalAlign.Center)
    } else if (this.grid.items.length === 0) {
      Column() {
        Text(this.emptyText)
          .fontSize(14)
          .fontColor($r('sys.color.font_secondary'))
      }
      .width('100%')
      .height('100%')
      .padding({ top: this.topInset })
      .justifyContent(FlexAlign.Center)
      .alignItems(HorizontalAlign.Center)
    } else {
      List({ space: 14, scroller: this.scroller }) {
        LazyForEach(this.itemsSource, (item: FqMediaItem) => {
          ListItem() {
            FqMediaCard({
              item: item,
              subLabelText: fqDramaGridSubLabel(item),
              onItemClick: (clicked: FqMediaItem): void => {
                this.itemClick(clicked);
              },
            })
          }
        }, (item: FqMediaItem) => `${item.kind}:${item.id}`, { memoryOptimizationStrategy: LazyForEachMemOptStrategy.ENABLE_AUTO_CACHE_OPTIMIZATION })
        if (this.grid.hasMore) {
          ListItem() {
            Column() {
              CommonLoading({ sizeValue: 20, loadColor: appState.accentColor })
            }
            .height(48)
            .width('100%')
            .justifyContent(FlexAlign.Center)
          }
        }
      }
      .width('100%')
      .height('100%')
      .cachedCount(3)
      .lanes(this.lanes, 20)
      .padding({ left: 20, right: 20 })
      .contentStartOffset(this.topInset)
      .contentEndOffset(this.bottomInset)
      .scrollBar(BarState.Off)
      .edgeEffect(EdgeEffect.Spring)
      .onDidScroll(() => {
        if (fqIsDramaTabActive()) {
          fqDockAutoHide.onVerticalOffset(this.scroller.currentOffset()?.yOffset ?? 0, this.scroller.isAtEnd());
        }
      })
      .onReachEnd((): void => {
        fqDockAutoHide.suppressExpand(800);
        this.loadMoreClick();
      })
    }
  }
}

/** 最近/收藏网格（首页卡片同款排版：封面 + 中央播放 + 漫剧角标 + 「已看到第N集」；
 *  本地历史/书架无评分数据，不显示评分角标）。 */
@ComponentV2
struct FqDramaHistoryGrid {
  @Param cards: FqDramaHistoryCardData[] = [];
  @Param cardsSource: FqDramaCardsDataSource = new FqDramaCardsDataSource();
  @Param scroller: Scroller = new Scroller();
  @Param lanes: number = 3;
  @Param emptyText: string = '暂无内容';
  @Param topInset: number = 0;
  @Param bottomInset: number = 0;
  @Param cardClick: (card: FqDramaHistoryCardData) => void =
    (_card: FqDramaHistoryCardData): void => {};

  build() {
    if (this.cards.length === 0) {
      Column() {
        Text(this.emptyText)
          .fontSize(14)
          .fontColor($r('sys.color.font_secondary'))
      }
      .width('100%')
      .height('100%')
      .padding({ top: this.topInset })
      .justifyContent(FlexAlign.Center)
      .alignItems(HorizontalAlign.Center)
    } else {
      List({ space: 14, scroller: this.scroller }) {
        LazyForEach(this.cardsSource, (card: FqDramaHistoryCardData) => {
          ListItem() {
            Column({ space: 6 }) {
              Stack() {
                Image(FqBackend.get().resourceUrl(card.cover))
                  .width('100%')
                  .aspectRatio(5 / 7)
                  .objectFit(ImageFit.Cover)
                  .draggable(false)
                  .backgroundColor($r('sys.color.comp_background_secondary'))
                Row() {
                  SymbolGlyph($r('sys.symbol.play_fill'))
                    .fontSize(18)
                    .fontColor([Color.White])
                }
                .width(36)
                .height(36)
                .borderRadius(18)
                .backgroundColor('#66000000')
                .justifyContent(FlexAlign.Center)
                .alignItems(VerticalAlign.Center)
                .layoutGravity(LocalizedAlignment.CENTER)
                if (card.kind === 'manju') {
                  Text('漫剧')
                    .fontSize(10)
                    .fontColor(Color.White)
                    .padding({ left: 6, right: 6, top: 2, bottom: 2 })
                    .borderRadius(4)
                    .backgroundColor('#99000000')
                    .layoutGravity(LocalizedAlignment.TOP_START)
                    .margin(6)
                }
              }
              .width('100%')
              .borderRadius(12)
              .clip(true)
              .border({ width: 0.5, color: $r('sys.color.comp_divider') })
              Text(card.title)
                .fontSize(14)
                .fontWeight(FontWeight.Bold)
                .fontColor($r('sys.color.font_primary'))
                .maxLines(2)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
                .textAlign(TextAlign.Start)
                .width('100%')
              if (card.subtitle.length > 0) {
                Text(card.subtitle)
                  .fontSize(11)
                  .fontColor($r('sys.color.font_secondary'))
                  .maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                  .textAlign(TextAlign.Start)
                  .width('100%')
              }
            }
            .width('100%')
            .alignItems(HorizontalAlign.Start)
            .onClick((): void => {
              this.cardClick(card);
            })
          }
        }, (card: FqDramaHistoryCardData) => `${card.kind}:${card.id}`, { memoryOptimizationStrategy: LazyForEachMemOptStrategy.ENABLE_AUTO_CACHE_OPTIMIZATION })
      }
      .width('100%')
      .height('100%')
      .cachedCount(3)
      .lanes(this.lanes, 20)
      .padding({ left: 20, right: 20 })
      .contentStartOffset(this.topInset)
      .contentEndOffset(this.bottomInset)
      .scrollBar(BarState.Off)
      .edgeEffect(EdgeEffect.Spring)
      .onDidScroll(() => {
        if (fqIsDramaTabActive()) {
          fqDockAutoHide.onVerticalOffset(this.scroller.currentOffset()?.yOffset ?? 0, this.scroller.isAtEnd());
        }
      })
      .onReachEnd((): void => {
        fqDockAutoHide.suppressExpand(800);
      })
    }
  }
}

@ComponentV2
export struct DramaPage {
  /** mpv 播放器（@ObservedV2；state 经 @Trace 驱动本页渲染）。 */
  @Local player: Player = new Player(new PlayerConfig({
    onReady: (): void => this.onSurfaceReady(),
    hwdec: FqAppSettingsStore.isVideoHwdec(),
  }));
  /** surface 是否已挂载（PlayerSurface 首帧构建后为 true）。 */
  private surfaceReady: boolean = false;
  /** surface 未就绪时暂存的起播媒体（onReady 回调补 open）。 */
  private pendingOpenMedia: Media | null = null;
  /** 当前频道（0 推荐 / 1 看剧 / 2 漫剧 / 3 最近 / 4 收藏）。 */
  @Local channelIndex: number = 0;
  /** 看剧频道网格状态（t8 短剧，2 列）。 */
  @Local watchGrid: FqDramaGridState = new FqDramaGridState();
  /** 漫剧频道网格状态（t24 漫剧，3 列）。 */
  @Local manjuGrid: FqDramaGridState = new FqDramaGridState();
  /** 最近频道卡片（FqWatchedStore 观看历史）。 */
  @Local recentCards: FqDramaHistoryCardData[] = [];
  /** 最近频道筛选下标（FQ_RECENT_FILTERS 序）。 */
  @Local recentFilterIndex: number = 0;
  /** 收藏频道卡片（书架短剧/漫剧 + 观看历史副标题）。 */
  @Local favoriteCards: FqDramaHistoryCardData[] = [];
  /** 收藏频道筛选下标（FQ_RECENT_FILTERS 序）。 */
  @Local favoriteFilterIndex: number = 0;
  /** 标题栏 op 缓存（同筛选行档位复用，避免换 content 对象致 HDS 重建 bottomBuilder 打断动画）。 */
  private cachedTitleBarOp: TitleBarContentOptions | undefined = undefined;
  /** 缓存 op 对应的「最近/收藏筛选行」档位。 */
  private cachedChromeFilterRow: boolean = false;
  /** 看剧/漫剧网格 LazyForEach 数据源（与 grid.items 同步）。 */
  private watchSource: FqDramaItemsDataSource = new FqDramaItemsDataSource();
  private manjuSource: FqDramaItemsDataSource = new FqDramaItemsDataSource();
  /** 最近/收藏网格 LazyForEach 数据源（与 recentCards/favoriteCards 同步）。 */
  private recentSource: FqDramaCardsDataSource = new FqDramaCardsDataSource();
  private favoriteSource: FqDramaCardsDataSource = new FqDramaCardsDataSource();
  /** 各频道列表滚动器（双击已选标签回顶）。 */
  private watchScroller: Scroller = new Scroller();
  private manjuScroller: Scroller = new Scroller();
  private recentScroller: Scroller = new Scroller();
  private favoriteScroller: Scroller = new Scroller();
  /** 上一次已选标签单击时间（300ms 内两次单击视为双击，对齐 CommonNav/CommonSheet）。 */
  private lastChannelTabTapTime: number = 0;
  /** 选集半模态显隐（推荐频道信息层「选集」药丸）。 */
  @Local catalogSheetVisible: boolean = false;
  /** 书架状态刷新令牌（toggle 后 +1 驱动 activeInShelf 重算）。 */
  @Local shelfRefresh: number = 0;
  /** 同系列半模态显隐（选集面板「同系列」呼出）。 */
  @Local relatedSheetVisible: boolean = false;
  /** 同系列列表（/api/v1/series/{id}/related）。 */
  @Local relatedList: FqRelatedSeries[] = [];
  /** 同系列加载中。 */
  @Local relatedLoading: boolean = false;
  /** 同系列错误文案（空 = 无错）。 */
  @Local relatedErrorMsg: string = '';
  /** 同系列加载令牌（切卡/重试作废旧请求）。 */
  private relatedLoadToken: number = 0;
  /** 切离推荐频道时的自暂停（切回自动续播；用户手动暂停不置位）。 */
  private channelPaused: boolean = false;
  /** 主 Tab 切走时的自暂停（切回短剧主 Tab 自动续播）。 */
  private tabPaused: boolean = false;
  /** 页面当前可见（onVisibleAreaChange 维护；起播 guard 用）。 */
  private pageVisible: boolean = true;
  /** surface 未就绪时暂存媒体的起播方式（onReady 补播用）。 */
  private pendingOpenAutoplay: boolean = true;
  /** 全局状态引用（@Monitor 监听 currTabsIndex 路径用）。 */
  @Local appStateUse: AppState = appState;
  /** feed 流条目（FqHomeFeed 聚合，触底翻页整体替换）。 */
  @Local feedItems: FqMediaItem[] = [];
  /** feed 首屏加载中。 */
  @Local feedLoading: boolean = true;
  /** feed 首屏已发起加载（未进入推荐频道时不发起，进入时 maybeActivatePending 补拉）。 */
  private feedLoadStarted: boolean = false;
  /** feed 首屏错误文案（空 = 无错）。 */
  @Local feedErrorMsg: string = '';
  /** feed 控制器（推荐频道单源：homepage t16 官方视频流 + 搜索兜底；
   * fqapp dramaChannels「推荐」= 视频 t16，t8 是看剧频道的小卡网格）。 */
  private feed: FqHomeFeed = new FqHomeFeed([
    FqHomeSource.homepageFallback(16, 'video', FQ_SOURCE_SEARCH_PAGED, '短剧', 0),
  ]);
  /** 建流时的「账号个性化推荐」生效模式（开关/推荐账号/登录态任一变化
   *  回页后自动重拉推荐流；红果账号下推荐 t16 走「随心看」流）。 */
  private feedPersonalFlag: string = '';
  /** feed 首屏加载令牌（销毁后旧请求作废）。 */
  private feedToken: number = 0;
  /** 翻页进行中（触底预取防重入）。 */
  private loadMoreInFlight: boolean = false;
  /** 竖向滑动控制器。 */
  private swiperController: SwiperController = new SwiperController();
  /** 活动卡下标（feedItems 序；-1 未激活）。 */
  @Local activeIndex: number = -1;
  /** 活动剧内容 id（已看/续播持久化键，= feed 条目 id）。 */
  private activeContentId: string = '';
  /** 活动剧目录加载中。 */
  @Local directoryLoading: boolean = false;
  /** 活动剧集目录（空 = 未拉到/拉取失败）。 */
  @Local activeEpisodes: FqChapter[] = [];
  /** 当前集下标（-1 未起播）。 */
  @Local activeEpisodeIndex: number = -1;
  /** 集流取流中（/api/content）。 */
  @Local episodeLoading: boolean = false;
  /** 集流/目录错误文案（空 = 无错；重试按钮按层分派）。 */
  @Local episodeErrorMsg: string = '';
  /** 当前集已实际播放（position > 0；已看/续播 guard）。 */
  private hasDisplayed: boolean = false;
  /** 当前集已出画面（position > 0；封面隐藏时机，fqapp firstFrame 语义）。 */
  @Local videoStarted: boolean = false;
  /** 异步加载令牌（activate/loadActiveEpisode 共用，切卡/切集/销毁作废旧请求）。 */
  private loadToken: number = 0;
  /** 进度条拖动预览（-1 未拖动）。 */
  @Local seekPreview: number = -1;
  /** 中央播放/暂停反馈图标显隐。 */
  @Local feedbackVisible: boolean = false;
  /** 反馈图标对应的新播放态。 */
  @Local feedbackPlaying: boolean = false;
  /** 反馈图标自动隐藏定时器（0 无任务）。 */
  private feedbackTimer: number = 0;
  /** 当前起播的流式 CENC key（空 = 本地缓存/后端代理流，无需客户端解密）。 */
  private streamKeyInUse: string = '';
  /** 流式直连未起播后是否已回退过后端代理（每次加载重置，只回退一次）。 */
  private streamProxyFallbackTried: boolean = false;
  /** 本次加载的起播偏移（流式起播失败回退代理时沿用）。 */
  private currentLoadStartSec: number = -1;
  /** 红果内联取流连续降级计数（达上限本场不再尝试红果；成功清零，切卡重置）。 */
  private hongguoStreamFailCount: number = 0;
  /** 已展开简介的条目 id（点击「展开/收起」增删）。 */
  @Local expandedIntroIds: string[] = [];
  /** 可见性自暂停（切 Tab/路由压顶）：回到可见自动续播；用户手动暂停不置位。 */
  private visibilityPaused: boolean = false;
  /** 切后台主动暂停回调（EntryAbility onBackground 调用）。 */
  private backgroundPause: () => void = (): void => {};
  /** 播放中常亮重申时间戳（20s 一次，抵御系统媒体中断后自动回收常亮锁）。 */
  private lastKeepScreenReassertAt: number = 0;
  /** 页面布局宽（vp；视频 contain 矩形用）。 */
  @Local layoutW: number = 0;
  /** 页面布局高（vp）。 */
  @Local layoutH: number = 0;

  /** 播放器播放/缓冲状态变化时同步屏幕常亮（播放恢复或缓冲结束重申常亮，暂停释放）。 */
  @Monitor('player.state.playing', 'player.state.buffering')
  onPlayerStateChange(): void {
    const resuming: boolean = this.player.state.playing && !this.player.state.buffering;
    this.syncKeepScreenOn(resuming);
  }

  aboutToAppear(): void {
    appState.dramaChannelIndex = this.channelIndex;
    this.feedPersonalFlag = this.currentPersonalRecommendMode();
    FqHomeCache.init(getContext(this));
    FqWatchedStore.init(getContext(this));
    FqShelfStore.init(getContext(this));
    this.player.stream.eof.listen((eof: boolean): void => {
      if (eof) {
        this.onEpisodeEnd();
      }
    });
    this.player.stream.position.listen((pos: number): void => {
      if (pos > 0 && !this.episodeLoading) {
        this.hasDisplayed = true;
        this.videoStarted = true;
        const now: number = Date.now();
        if (now - this.lastKeepScreenReassertAt >= 20000) {
          this.lastKeepScreenReassertAt = now;
          this.syncKeepScreenOn(true);
        }
      }
    });
    // 切后台主动暂停（图标/状态一致，回前台不自动恢复）
    this.backgroundPause = (): void => {
      this.player.pause();
      this.saveCurrentProgress();
      FqWindowManager.setKeepScreenOn('drama_feed', false);
    };
    appState.backgroundPauseHandlers.push(this.backgroundPause);
    // 冷启动优先读本地首屏缓存：秒出上次海报与信息层并立即起播，不再空等纯黑加载页。
    // 未进入推荐频道（非短剧主 Tab / 页面不可见）只铺缓存卡不取流——
    // 目录/集流/翻页预取全部延迟到真正进入推荐频道（maybeActivatePending 补激活）。
    const cachedItems: FqMediaItem[] = FqHomeCache.loadDramaFeedItems();
    if (cachedItems.length > 0) {
      this.feed.continueFrom(cachedItems);
      this.feedItems = cachedItems;
      this.feedLoading = false;
      this.feedErrorMsg = '';
      if (this.shouldAutoPlay()) {
        this.activate(0);
        if (cachedItems.length <= 2) {
          void this.loadMoreFeed();
        }
      }
    } else if (this.shouldAutoPlay()) {
      this.loadFeed();
    }
  }

  aboutToDisappear(): void {
    const bgHandlerIdx: number = appState.backgroundPauseHandlers.indexOf(this.backgroundPause);
    if (bgHandlerIdx >= 0) {
      appState.backgroundPauseHandlers.splice(bgHandlerIdx, 1);
    }
    this.loadToken += 1;
    this.feedToken += 1;
    this.watchGrid.token += 1;
    this.manjuGrid.token += 1;
    if (this.feedbackTimer !== 0) {
      clearTimeout(this.feedbackTimer);
      this.feedbackTimer = 0;
    }
    this.markCurrentWatched();
    this.saveCurrentProgress();
    FqWindowManager.setKeepScreenOn('drama_feed', false);
    this.player.stop();
    this.player.destroy();
  }

  /** feed 首屏：加载第一页并激活首卡（未进入推荐频道只存条目不激活，进入时补激活）。 */
  private async loadFeed(): Promise<void> {
    const token: number = ++this.feedToken;
    this.feedLoadStarted = true;
    this.feedLoading = true;
    this.feedErrorMsg = '';
    try {
      await FqBackend.get().start(getContext(this));
      await this.feed.loadFirst();
      if (token !== this.feedToken) {
        return;
      }
      this.feedItems = this.feed.items();
      this.feedLoading = false;
      if (this.feedItems.length > 0) {
        FqHomeCache.saveDramaFeedItems(this.feedItems);
        if (this.shouldAutoPlay()) {
          this.activate(0);
        }
      }
    } catch (error) {
      if (token !== this.feedToken) {
        return;
      }
      this.feedLoading = false;
      this.feedErrorMsg = fqErrorMessage(error);
    }
  }

  /** 推荐频道可见补激活：未进入前只铺缓存卡，真正进入推荐频道
   *  （短剧主 Tab + 页面可见 + 推荐频道）才拉目录与取流，杜绝未进入就主动获取播放数据。 */
  private maybeActivatePending(): void {
    if (this.channelIndex !== 0 || this.activeIndex >= 0 || this.feedErrorMsg.length > 0) {
      return;
    }
    if (!fqIsDramaTabActive() || !this.pageVisible || appState.appInBackground) {
      return;
    }
    if (this.feedItems.length === 0) {
      if (!this.feedLoadStarted) {
        this.loadFeed();
      }
      return;
    }
    this.activate(0);
    if (this.feedItems.length <= 2 && this.feed.hasMore) {
      void this.loadMoreFeed();
    }
  }

  /** 保存当前起点的推荐流缓存（优先从当前播放卡往后保存，下次冷启直接衔接新鲜剧目）。 */
  private persistFeedCache(): void {
    if (this.feedItems.length === 0) {
      return;
    }
    const start: number = this.activeIndex > 0 && this.activeIndex < this.feedItems.length
      ? this.activeIndex : 0;
    const tail: FqMediaItem[] = this.feedItems.slice(start);
    FqHomeCache.saveDramaFeedItems(tail.length > 0 ? tail : this.feedItems);
  }

  /** feed 翻页预取（邻卡触发）。失败不静默：fqapp 翻页失败整页报错 + 点击重试。 */
  private async loadMoreFeed(): Promise<void> {
    if (this.loadMoreInFlight || !this.feed.hasMore) {
      return;
    }
    this.loadMoreInFlight = true;
    fqDockAutoHide.suppressExpand(1500);
    const token: number = this.feedToken;
    try {
      await FqBackend.get().start(getContext(this));
      let added: number = await this.feed.loadMore();
      let scan: number = 0;
      while (added === 0 && this.feed.hasMore && token === this.feedToken && scan < 3) {
        scan += 1;
        added = await this.feed.loadMore();
      }
      if (token !== this.feedToken) {
        return;
      }
      const items: FqMediaItem[] = this.feed.items();
      if (items.length > this.feedItems.length) {
        this.feedItems = items;
        this.persistFeedCache();
      }
      // 翻页失败可见（fqapp：state.error 换错误页，不能静默谎称已到底）。
      if (this.feed.moreError.length > 0 && !this.feed.hasMore) {
        this.feedErrorMsg = this.feed.moreError;
      }
    } catch (error) {
      if (token === this.feedToken) {
        this.feedErrorMsg = fqErrorMessage(error);
      }
    } finally {
      this.loadMoreInFlight = false;
      fqDockAutoHide.suppressExpand(400);
    }
  }

  /** 看剧/漫剧网格频道：首次进入或「视频播放源」档位变化时建源并拉首屏。 */
  private ensureGrid(grid: FqDramaGridState, sources: FqHomeSource[]): void {
    const fanqieOnly: boolean = FqAppSettingsStore.getVideoFanqieOnly();
    if (grid.loaded && grid.fanqieOnly === fanqieOnly) {
      return;
    }
    grid.loaded = true;
    grid.fanqieOnly = fanqieOnly;
    grid.feed = new FqHomeFeed(sources);
    this.loadGridFirst(grid);
  }

  /** 看剧/漫剧网格首屏（重试复用）。 */
  private async loadGridFirst(grid: FqDramaGridState): Promise<void> {
    const feed: FqHomeFeed | null = grid.feed;
    if (feed === null) {
      return;
    }
    const token: number = ++grid.token;
    grid.loading = true;
    grid.errorMsg = '';
    try {
      await FqBackend.get().start(getContext(this));
      await feed.loadFirst();
      if (token !== grid.token) {
        return;
      }
      grid.items = feed.items();
      this.gridSource(grid).setItems(grid.items);
      grid.hasMore = feed.hasMore;
    } catch (error) {
      if (token !== grid.token) {
        return;
      }
      grid.errorMsg = fqErrorMessage(error);
    } finally {
      if (token === grid.token) {
        grid.loading = false;
      }
    }
  }

  /** 看剧/漫剧网格触底翻页（静默失败）。 */
  private async loadGridMore(grid: FqDramaGridState): Promise<void> {
    const feed: FqHomeFeed | null = grid.feed;
    if (feed === null || grid.moreInFlight || !grid.hasMore) {
      return;
    }
    grid.moreInFlight = true;
    const token: number = grid.token;
    try {
      await feed.loadMore();
      if (token !== grid.token) {
        return;
      }
      grid.items = feed.items();
      this.gridSource(grid).setItems(grid.items);
      grid.hasMore = feed.hasMore;
      // 翻页失败可见（fqapp：失败页不能静默谎称已到底），整页错误 + 重试。
      if (feed.moreError.length > 0 && !feed.hasMore) {
        grid.errorMsg = feed.moreError;
      }
    } catch (error) {
      if (token === grid.token) {
        grid.errorMsg = fqErrorMessage(error);
      }
    } finally {
      grid.moreInFlight = false;
    }
  }

  /** 看剧/漫剧网格 → 对应 LazyForEach 数据源。 */
  private gridSource(grid: FqDramaGridState): FqDramaItemsDataSource {
    return grid === this.watchGrid ? this.watchSource : this.manjuSource;
  }

  /** 当前频道列表滚动器（推荐频道无列表返回 null）。 */
  private channelScroller(): Scroller | null {
    if (this.channelIndex === 1) {
      return this.watchScroller;
    }
    if (this.channelIndex === 2) {
      return this.manjuScroller;
    }
    if (this.channelIndex === 3) {
      return this.recentScroller;
    }
    if (this.channelIndex === 4) {
      return this.favoriteScroller;
    }
    return null;
  }

  /** 频道标签点击：未选中切换频道；已选中 300ms 内再点回顶。 */
  private handleChannelTabClick(index: number): void {
    if (index !== this.channelIndex) {
      this.selectChannel(index);
      return;
    }
    const now: number = Date.now();
    if (this.lastChannelTabTapTime > 0 && now - this.lastChannelTabTapTime <= 300) {
      this.lastChannelTabTapTime = 0;
      this.scrollChannelToTop();
    } else {
      this.lastChannelTabTapTime = now;
    }
  }

  /** 双击已选标签回顶：回到列表避让位（首行完整露在标题栏/频道条之下），
   *  对齐 CommonNav 双击标题栏回顶的负偏移写法——scrollTo(0) 会把
   *  contentStartOffset 避让吞掉、首行顶到 List 顶边被标题栏遮住；
   *  近距离平滑回滚，远距离直接跳（远距离平滑滚动逐行扫过中间条目，
   *  LazyForEach 反复建/销毁掉帧）。 */
  private scrollChannelToTop(): void {
    const scroller: Scroller | null = this.channelScroller();
    if (scroller === null) {
      return;
    }
    const offset: OffsetResult = scroller.currentOffset();
    scroller.scrollTo({
      xOffset: 0,
      yOffset: -this.channelTopAvoid(),
      animation: offset.yOffset <= FQ_DRAMA_TOP_SMOOTH_MAX
        ? { duration: 300, curve: Curve.EaseOut } : undefined,
    });
  }

  /** 当前频道列表顶部避让（与该频道网格 topInset 同源：看剧/漫剧走标题行
    *  + 频道条，最近/收藏多一行筛选 chips）。 */
  private channelTopAvoid(): number {
    return this.channelIndex === 3 || this.channelIndex === 4
      ? this.filterTopAvoid() : this.gridTopAvoid();
  }

  /** 看剧/漫剧频道列表顶部避让：状态栏 + 标题行 + bottomBuilder 频道条 + 间隙。 */
  private gridTopAvoid(): number {
    return appState.topRect + FQ_DRAMA_TITLE_ROW_HEIGHT + FQ_DRAMA_CHROME_HEIGHT + FQ_DRAMA_CHROME_GAP;
  }

  /** 最近/收藏频道列表顶部避让：状态栏 + 标题行 + bottomBuilder 频道条与筛选行 + 间隙。 */
  private filterTopAvoid(): number {
    return appState.topRect + FQ_DRAMA_TITLE_ROW_HEIGHT + FQ_DRAMA_CHROME_FILTER_HEIGHT + FQ_DRAMA_CHROME_GAP;
  }

  /** 看剧网格源：「自动切换」= 红果 landpage 优先（封面带评分/上新角标）+ 番茄 t8 兜底；
   *  「默认源」= 原番茄链路（homepage t8 推荐流 + 搜索兜底）。 */
  private watchGridSources(): FqHomeSource[] {
    return [FqAppSettingsStore.getVideoFanqieOnly()
      ? FqHomeSource.homepageFallback(8, 'video', FQ_SOURCE_SEARCH_PAGED, '短剧', 0)
      : FqHomeSource.hongguoDiscoveryFallback('short_play', '', 'video', FQ_SOURCE_SEARCH_PAGED, '短剧', 0)];
  }

  /** 漫剧网格源：「自动切换」= 红果 landpage 优先（按最新上线，封面带评分/上新角标）
   *  + 番茄 t24 兜底；「默认源」= 原番茄链路（homepage t24 推荐流 + 搜索兜底）。 */
  private manjuGridSources(): FqHomeSource[] {
    return [FqAppSettingsStore.getVideoFanqieOnly()
      ? FqHomeSource.homepageFallback(24, 'manju', FQ_SOURCE_SEARCH, '漫剧', 11)
      : FqHomeSource.hongguoDiscoveryFallback('comic_series', 'sort=online_time', 'manju',
        FQ_SOURCE_SEARCH, '漫剧', 11)];
  }

  /** 当前「账号个性化推荐」生效模式（'off'/'none'/'fanqie'/'hongguo'）。 */
  private currentPersonalRecommendMode(): string {
    const context = appState.abilityContext;
    return context !== null ? fqPersonalRecommendMode(context) : 'off';
  }

  /** 检查「账号个性化推荐」生效模式变化（开关/推荐账号/登录态）：
   *  仅在短剧页重新可见时刷新推荐流与网格，避免后台偷播。 */
  private syncPersonalRecommendChange(): void {
    const mode: string = this.currentPersonalRecommendMode();
    if (this.feedPersonalFlag === mode) {
      return;
    }
    this.feedPersonalFlag = mode;
    this.watchGrid.loaded = false;
    this.manjuGrid.loaded = false;
    this.loadToken += 1;
    this.player.stop();
    this.feedItems = [];
    this.activeIndex = -1;
    this.activeContentId = '';
    this.videoStarted = false;
    this.tabPaused = false;
    this.channelPaused = false;
    this.loadFeed();
  }

  /** 主 Tab 切换：切走暂停存档（tabPaused），切回短剧主 Tab 自动续播。 */
  @Monitor('appStateUse.currTabsIndex')
  onMainTabChange(): void {
    if (fqIsDramaTabActive()) {
      this.syncPersonalRecommendChange();
      this.maybeActivatePending();
      // 切回短剧 Tab：设置里「视频播放源」档位变化时重建当前网格频道数据
      if (this.channelIndex === 1) {
        this.ensureGrid(this.watchGrid, this.watchGridSources());
      } else if (this.channelIndex === 2) {
        this.ensureGrid(this.manjuGrid, this.manjuGridSources());
      }
      if (this.tabPaused) {
        this.tabPaused = false;
        if (this.channelIndex === 0) {
          this.player.play();
          FqWindowManager.setKeepScreenOn('drama_feed', this.pageVisible && !appState.appInBackground, true);
          return;
        }
      }
      this.syncKeepScreenOn(true);
      return;
    }
    FqWindowManager.setKeepScreenOn('drama_feed', false);
    if (this.player.state.playing) {
      this.tabPaused = true;
      this.player.pause();
      this.saveCurrentProgress();
    } else {
      this.tabPaused = false;
    }
  }

  /** 切换频道：离开推荐暂停存档、切回续播；目标频道懒加载数据。 */
  private selectChannel(index: number): void {
    if (index === this.channelIndex) {
      return;
    }
    const wasFeed: boolean = this.channelIndex === 0;
    this.channelIndex = index;
    appState.dramaChannelIndex = index;
    if (wasFeed) {
      FqWindowManager.setKeepScreenOn('drama_feed', false);
      if (this.player.state.playing) {
        this.channelPaused = true;
        this.player.pause();
        this.saveCurrentProgress();
      } else {
        this.channelPaused = false;
      }
    } else if (index === 0) {
      if (this.channelPaused || this.visibilityPaused) {
        this.channelPaused = false;
        this.visibilityPaused = false;
        this.player.play();
        FqWindowManager.setKeepScreenOn('drama_feed', this.shouldAutoPlay(), true);
      } else {
        this.syncKeepScreenOn(true);
      }
      // 未进入时铺的缓存卡：切回推荐频道此刻才拉目录与取流
      this.maybeActivatePending();
    } else {
      this.syncKeepScreenOn(index === 0);
    }
    if (index === 1) {
      // 看剧网格：「自动切换」红果 landpage 优先（封面带评分/上新角标，ID 与番茄互通），
      // 失败/翻完回退番茄 t8；「默认源」直接走番茄 t8 链路
      this.ensureGrid(this.watchGrid, this.watchGridSources());
    } else if (index === 2) {
      // 漫剧网格：「自动切换」红果 landpage 优先（按最新上线），回退番茄 t24；「默认源」直接走番茄 t24
      this.ensureGrid(this.manjuGrid, this.manjuGridSources());
    } else if (index === 3) {
      this.refreshRecentCards();
    } else if (index === 4) {
      this.refreshFavoriteCards();
    }
  }

  /** 最近频道：观看历史 → 卡片（按筛选过滤，「已看到第N集」副标题）。 */
  private refreshRecentCards(): void {
    const kindFilters: string[] = ['', 'video', 'manju'];
    const kindFilter: string = kindFilters[this.recentFilterIndex];
    const cards: FqDramaHistoryCardData[] = [];
    for (const record of FqWatchedStore.historyAll()) {
      if (kindFilter.length > 0 && record.kind !== kindFilter) {
        continue;
      }
      cards.push(new FqDramaHistoryCardData(record.id, record.kind, record.title, record.cover,
        record.episodeIndex >= 0 ? `已看到第${record.episodeIndex + 1}集` : ''));
    }
    this.recentCards = cards;
    this.recentSource.setCards(cards);
  }

  /** 收藏频道：书架短剧/漫剧 → 卡片（按筛选过滤；观看历史补「已看到第N集」副标题）。 */
  private refreshFavoriteCards(): void {
    const kindFilters: string[] = ['', 'video', 'manju'];
    const kindFilter: string = kindFilters[this.favoriteFilterIndex];
    const historyById: Map<string, FqWatchHistoryRecord> = new Map<string, FqWatchHistoryRecord>();
    for (const record of FqWatchedStore.historyAll()) {
      historyById.set(record.id, record);
    }
    const cards: FqDramaHistoryCardData[] = [];
    for (const entry of FqShelfStore.all()) {
      if (entry.kind !== 'video' && entry.kind !== 'manju') {
        continue;
      }
      if (kindFilter.length > 0 && entry.kind !== kindFilter) {
        continue;
      }
      const record: FqWatchHistoryRecord | undefined = historyById.get(entry.id);
      const subtitle: string = record !== undefined && record.episodeIndex >= 0
        ? `已看到第${record.episodeIndex + 1}集` : '';
      cards.push(new FqDramaHistoryCardData(entry.id, entry.kind, entry.title, entry.cover, subtitle));
    }
    this.favoriteCards = cards;
    this.favoriteSource.setCards(cards);
  }

  /** 收藏频道筛选切换。 */
  private selectFavoriteFilter(index: number): void {
    if (index === this.favoriteFilterIndex) {
      return;
    }
    this.favoriteFilterIndex = index;
    this.refreshFavoriteCards();
  }

  /** 收藏频道空态文案（按筛选类目）。 */
  private favoriteEmptyText(): string {
    if (this.favoriteFilterIndex === 1) {
      return '暂无收藏的短剧';
    }
    if (this.favoriteFilterIndex === 2) {
      return '暂无收藏的漫剧';
    }
    return '暂无收藏';
  }

  /** 最近频道筛选切换。 */
  private selectRecentFilter(index: number): void {
    if (index === this.recentFilterIndex) {
      return;
    }
    this.recentFilterIndex = index;
    this.refreshRecentCards();
  }

  /** 顶部搜索行：进搜索页（漫剧频道初始漫剧类目，其余初始短剧类目）。 */
  private openSearch(): void {
    SearchNavParams.initialCategoryIndex = this.channelIndex === 2 ? 3 : 2;
    NavPathUtils.push(ROUTE_SEARCH);
  }

  /** 网格卡 → 播放页（目录由播放页自拉，进度续播同 contentId 键）。 */
  private openGridPlayer(item: FqMediaItem): void {
    PlayerNavParams.contentId = item.id;
    PlayerNavParams.kind = item.kind;
    PlayerNavParams.title = item.title;
    PlayerNavParams.cover = item.cover;
    PlayerNavParams.chapters = [];
    PlayerNavParams.startIndex = -1;
    PlayerNavParams.startPositionSec = -1;
    PlayerNavParams.creationStatus = -1;
    PlayerNavParams.intro = item.intro;
    PlayerNavParams.previewNoSave = false;
    NavPathUtils.push(ROUTE_PLAYER);
  }

  /** 最近/收藏卡 → 播放页（同 contentId 续播）。 */
  private openHistoryCard(card: FqDramaHistoryCardData): void {
    PlayerNavParams.contentId = card.id;
    PlayerNavParams.kind = card.kind;
    PlayerNavParams.title = card.title;
    PlayerNavParams.cover = card.cover;
    PlayerNavParams.chapters = [];
    PlayerNavParams.startIndex = -1;
    PlayerNavParams.startPositionSec = -1;
    PlayerNavParams.creationStatus = -1;
    PlayerNavParams.intro = '';
    PlayerNavParams.previewNoSave = false;
    NavPathUtils.push(ROUTE_PLAYER);
  }

  /** Swiper 卡片切换：激活新卡 + 倒数第 2 卡预取下一页。 */
  private onSwiperChange(index: number): void {
    if (index === this.activeIndex) {
      return;
    }
    if (index >= this.feedItems.length - 2 && this.feed.hasMore) {
      this.loadMoreFeed();
    }
    this.activate(index);
    this.persistFeedCache();
  }

  /** 激活一卡：结算旧剧进度 → 拉目录 → 定位续播集 → 起播。 */
  private async activate(index: number): Promise<void> {
    const item: FqMediaItem | undefined = this.feedItems[index];
    if (item === undefined) {
      return;
    }
    // 离开的旧剧：实际播放过才标已看/存续播（activeContentId 尚未切换）
    this.markCurrentWatched();
    this.saveCurrentProgress();
    this.player.stop();
    const token: number = ++this.loadToken;
    this.activeIndex = index;
    this.activeContentId = item.id;
    this.activeEpisodes = [];
    this.activeEpisodeIndex = -1;
    this.hasDisplayed = false;
    this.videoStarted = false;
    this.seekPreview = -1;
    this.episodeErrorMsg = '';
    this.hongguoStreamFailCount = 0;
    this.directoryLoading = true;
    try {
      await FqBackend.get().start(getContext(this));
      // fqapp loadVideoCatalogue：目录失败/为空回退 feed 条目自带首集（episodeId）单集目录
      let chapters: FqChapter[] = [];
      let directoryErrorMsg: string = '';
      try {
        chapters = await FqBackend.get().directoryChapters(item.id, fqKindToTab(item.kind));
      } catch (error) {
        directoryErrorMsg = fqErrorMessage(error);
      }
      if (token !== this.loadToken) {
        return;
      }
      this.directoryLoading = false;
      if (chapters.length === 0 && item.episodeId.length > 0) {
        chapters = [new FqChapter(item.episodeId, item.title)];
      }
      if (chapters.length === 0) {
        this.episodeErrorMsg = directoryErrorMsg.length > 0 ? directoryErrorMsg : '暂无剧集';
        return;
      }
      this.activeEpisodes = chapters;
      // 续播定位：FqWatchedStore 续播记录命中集 itemId → 该集 + 记录位置；否则第 1 集
      let startIdx: number = 0;
      let startSec: number = -1;
      const progress: FqWatchedProgress | null = FqWatchedStore.progress(item.id);
      if (progress !== null) {
        for (let i: number = 0; i < chapters.length; i++) {
          if (chapters[i].itemId === progress.episodeId) {
            startIdx = i;
            startSec = progress.position > 0 ? progress.position : -1;
            break;
          }
        }
      }
      this.loadActiveEpisode(startIdx, startSec);
    } catch (error) {
      if (token !== this.loadToken) {
        return;
      }
      this.directoryLoading = false;
      this.episodeErrorMsg = fqErrorMessage(error);
    }
  }

  /**
    * 加载并起播一集（本地缓存 → 红果内联取流 → 番茄流式直连 → 失败回退
    * 后端代理整集下载）：番茄流式直连对齐 fqapp mode=stream（CDN 直链 +
    * mpv decryption_key 边下边解密），不等后端整集下载即可秒开；startSec > 0
    * 偏移起播。
    */
  private async loadActiveEpisode(index: number, startSec: number): Promise<void> {
    const item: FqMediaItem | undefined = this.feedItems[this.activeIndex];
    const episode: FqChapter | undefined = this.activeEpisodes[index];
    if (item === undefined || episode === undefined) {
      return;
    }
    // 离开的旧集：实际播放过才标已看/存续播（activeEpisodeIndex 尚未切换）
    this.markCurrentWatched();
    this.saveCurrentProgress();
    this.player.stop();
    const token: number = ++this.loadToken;
    this.activeEpisodeIndex = index;
    this.episodeLoading = true;
    this.episodeErrorMsg = '';
    this.hasDisplayed = false;
    this.videoStarted = false;
    this.seekPreview = -1;
    this.streamKeyInUse = '';
    this.streamProxyFallbackTried = false;
    this.currentLoadStartSec = startSec;
    // 离线缓存命中：直接播本地文件，免取流秒开（播放页/fqapp _offlineSource 同款）
    if (FqDramaCacheStore.has(episode.itemId)) {
      this.beginPlayback(FqDramaCacheStore.filePath(episode.itemId), startSec, '');
      return;
    }
    try {
      await FqBackend.get().start(getContext(this));
      // 红果内联取流（对齐播放页 fetchEpisodeSource 的红果链，上游 fqapp
      // 无此逻辑，同步时严禁丢弃）：番茄流式被身份级控空时（2026-12-03
      // 真机实测 fq 链 74 连空、hg 链 SDK 兜底持续可用，vid 跨源一致）
      // 推荐页内联先走红果；跳过 hongguoDramaChapters 可用性探测省滑动
      // 延迟，连败计数器控重试预算，失败降级番茄流。熔断（503）不重试。
      if (!FqAppSettingsStore.getVideoFanqieOnly()
        && this.hongguoStreamFailCount < FQ_HONGGUO_STREAM_FALLBACK_MAX
        && /^[0-9]+$/.test(episode.itemId)) {
        const chapterTitle: string = episode.title.length > 0 ? episode.title : `第${index + 1}集`;
        const chapterJson: string = `{"id":"hongguo:${item.id}:${episode.itemId}"`
          + `,"title":${JSON.stringify(chapterTitle)},"videoUrl":"hongguo-cenc://${episode.itemId}"}`;
        for (let attempt: number = 0; attempt < 2; attempt++) {
          try {
            const hgSource: FqEpisodeSource = await FqBackend.get().hongguoEpisodeSource(
              item.id, chapterJson, index,
              fqHongguoQualityHeight(FqAppSettingsStore.getVideoQualityPref()),
              item.title, attempt > 0);
            if (token !== this.loadToken) {
              return;
            }
            this.hongguoStreamFailCount = 0;
            this.beginPlayback(hgSource.url, startSec, hgSource.keyHex);
            return;
          } catch (error) {
            if (token !== this.loadToken) {
              return;
            }
            if (attempt === 0 && !(error instanceof FqRequestError && error.statusCode === 503)) {
              await new Promise<void>((resolve: () => void): void => {
                setTimeout(resolve, 600);
              });
              continue;
            }
            break;
          }
        }
        this.hongguoStreamFailCount++;
        hilog.warn(0x0001, FQ_AUTO_CACHE_LOG_TAG,
          'hongguo inline stream fallback to fanqie, item %{public}s', item.id);
      }
      const source = await FqBackend.get().episodeSourceStream(episode.itemId,
        fqKindToTab(item.kind), FqAppSettingsStore.getVideoQualityPref());
      if (token !== this.loadToken) {
        return;
      }
      this.beginPlayback(source.url, startSec, source.keyHex);
    } catch (error) {
      if (token !== this.loadToken) {
        return;
      }
      // 流式取流失败：回退后端代理整集下载（老链路，自带下载重试）
      this.loadEpisodeViaProxy(episode, item, token);
    }
  }

  /** 起播准备公共段：清加载态、关听书、转 startPlayback（open/暂存）。 */
  private beginPlayback(url: string, startSec: number, keyHex: string): void {
    this.episodeLoading = false;
    // 播放视频即停止听书（fqAudioSession 完整关闭链路）
    if (fqAudioSession.hasSession) {
      fqAudioSession.close();
    }
    this.startPlayback(url, startSec, keyHex);
  }

  /** 流式直连失败的后端代理回退（整集下载 + /src/ 供流，mpv 拉明文无需 key）。 */
  private async loadEpisodeViaProxy(episode: FqChapter, item: FqMediaItem, token: number): Promise<void> {
    hilog.info(0x0001, FQ_AUTO_CACHE_LOG_TAG, 'stream play fallback to backend proxy');
    this.episodeLoading = true;
    this.episodeErrorMsg = '';
    try {
      const source = await FqBackend.get().episodeSource(episode.itemId,
        fqKindToTab(item.kind), FqAppSettingsStore.getVideoQualityPref());
      if (token !== this.loadToken) {
        return;
      }
      this.beginPlayback(source.url, this.currentLoadStartSec, '');
    } catch (error) {
      if (token !== this.loadToken) {
        return;
      }
      this.episodeLoading = false;
      this.episodeErrorMsg = fqErrorMessage(error);
    }
  }

  /** 自动起播上下文：短剧主 Tab + 推荐频道 + 页面可见 + 应用前台；
    * 条件不满足时加载完成只 open 不起播（避免切页/切频道后仍有声音）。 */
  private shouldAutoPlay(): boolean {
    return this.channelIndex === 0
      && fqIsDramaTabActive()
      && this.pageVisible
      && !appState.appInBackground;
  }

  /** 起播公共尾段：surface 就绪立即 open，未就绪暂存待 onReady 补播；
    * 流式直连带 CENC key（mpv mov demuxer decryption_key 边下边解密）；
    * 非自动播放上下文 open(media, false) 并按拦截源置恢复标记。 */
  private startPlayback(url: string, startSec: number, keyHex: string): void {
    this.streamKeyInUse = keyHex;
    const media: Media = startSec > 0
      ? new Media(url, { start: startSec, decryptionKey: keyHex })
      : new Media(url, { decryptionKey: keyHex });
    const autoplay: boolean = this.shouldAutoPlay();
    if (this.surfaceReady) {
      this.player.open(media, autoplay);
      if (autoplay) {
        FqWindowManager.setKeepScreenOn('drama_feed', true, true);
      }
    } else {
      this.pendingOpenMedia = media;
      this.pendingOpenAutoplay = autoplay;
    }
    if (!autoplay) {
      if (this.channelIndex !== 0) {
        this.channelPaused = true;
      } else if (!fqIsDramaTabActive()) {
        this.tabPaused = true;
      } else if (!this.pageVisible) {
        this.visibilityPaused = true;
      }
      // 后台拦截不置标记：回前台不自动恢复，用户手动续播
    }
    // 不排边看边缓存：推荐流停留短、跳集频繁，进播放页（观看全集）后再由
    // 播放页排缓存，避免推荐流产生多余沙箱缓存
  }

  /** surface 挂载回调（PlayerConfig.onReady）：标记就绪并补播暂存媒体。 */
  private onSurfaceReady(): void {
    this.surfaceReady = true;
    const pending: Media | null = this.pendingOpenMedia;
    if (pending !== null) {
      this.pendingOpenMedia = null;
      const autoplay: boolean = this.pendingOpenAutoplay && this.shouldAutoPlay();
      this.player.open(pending, autoplay);
      if (autoplay) {
        FqWindowManager.setKeepScreenOn('drama_feed', true, true);
      }
    }
  }

  /** 播放/暂停切换（手势层单击）：eof 态重播，暂停即存续播。 */
  private togglePlay(): void {
    if (this.episodeErrorMsg.length > 0 || this.directoryLoading || this.episodeLoading) {
      return;
    }
    const wasPlaying: boolean = this.player.state.playing;
    if (this.player.state.eof) {
      this.player.play();
    } else {
      this.player.playOrPause();
    }
    const nowPlaying: boolean = !wasPlaying;
    this.showFeedback(nowPlaying);
    FqWindowManager.setKeepScreenOn('drama_feed', nowPlaying && this.shouldAutoPlay(), nowPlaying);
    if (wasPlaying) {
      this.saveCurrentProgress();
    }
  }

  /** 中央播放/暂停反馈图标（600ms 自动隐藏）。 */
  private showFeedback(playing: boolean): void {
    this.feedbackPlaying = playing;
    this.feedbackVisible = true;
    if (this.feedbackTimer !== 0) {
      clearTimeout(this.feedbackTimer);
    }
    this.feedbackTimer = setTimeout((): void => {
      this.feedbackVisible = false;
      this.feedbackTimer = 0;
    }, 600);
  }

  /**
    * 播完回调：取流中忽略（stop 后旧流残余事件）；未起播的 eof（mpv 打不开流
    * 同样触发）出错误态；同剧下一集连播，末集切下一卡，末卡停在末尾。
    */
  private onEpisodeEnd(): void {
    if (this.episodeLoading || this.directoryLoading) {
      return;
    }
    if (!this.hasDisplayed) {
      // 流式直连未起播（CDN 边缘 403 / 解密失败等）：回退后端代理整集下载一次
      if (this.streamKeyInUse.length > 0 && !this.streamProxyFallbackTried) {
        const fallbackItem: FqMediaItem | undefined = this.feedItems[this.activeIndex];
        const fallbackEpisode: FqChapter | undefined = this.activeEpisodes[this.activeEpisodeIndex];
        if (fallbackItem !== undefined && fallbackEpisode !== undefined) {
          this.streamProxyFallbackTried = true;
          this.loadEpisodeViaProxy(fallbackEpisode, fallbackItem, this.loadToken);
          return;
        }
      }
      if (this.episodeErrorMsg.length === 0) {
        this.episodeErrorMsg = '视频加载失败，请重试';
      }
      return;
    }
    this.markCurrentWatched();
    this.saveCurrentProgress();
    if (this.activeEpisodeIndex + 1 < this.activeEpisodes.length) {
      this.loadActiveEpisode(this.activeEpisodeIndex + 1, -1);
      return;
    }
    if (this.activeIndex + 1 < this.feedItems.length) {
      this.swiperController.changeIndex(this.activeIndex + 1, true);
    }
  }

  /** 「观看全集」药丸：进播放页全屏续看（同 contentId 续播键，进度无缝衔接）。 */
  private openPlayer(): void {
    const item: FqMediaItem | undefined = this.feedItems[this.activeIndex];
    if (item === undefined) {
      return;
    }
    this.markCurrentWatched();
    this.saveCurrentProgress();
    this.player.pause();
    PlayerNavParams.contentId = this.activeContentId;
    PlayerNavParams.kind = item.kind;
    PlayerNavParams.title = item.title;
    PlayerNavParams.cover = item.cover;
    PlayerNavParams.chapters = this.activeEpisodes;
    PlayerNavParams.startIndex = -1;
    PlayerNavParams.startPositionSec = -1;
    PlayerNavParams.creationStatus = -1;
    PlayerNavParams.intro = item.intro;
    PlayerNavParams.previewNoSave = false;
    NavPathUtils.push(ROUTE_PLAYER);
  }

  /** 剧名行：进剧集详情页。 */
  private openDetail(): void {
    const item: FqMediaItem | undefined = this.feedItems[this.activeIndex];
    if (item === undefined) {
      return;
    }
    this.player.pause();
    this.saveCurrentProgress();
    fqPushBookOrDetail(item.id, item.kind, item.title, item.cover);
  }

  /** 「选集」药丸：打开选集半模态（目录未就绪不响应）。 */
  private openCatalogSheet(): void {
    if (this.activeEpisodes.length === 0) {
      return;
    }
    this.catalogSheetVisible = true;
  }

  /** 关闭选集半模态。 */
  private closeCatalogSheet(): void {
    this.catalogSheetVisible = false;
  }

  /** 活动剧是否在书架（选集面板收藏按钮状态）。 */
  @Computed
  get activeInShelf(): boolean {
    const tick: number = this.shelfRefresh;
    return tick >= 0 && FqShelfStore.contains(this.activeContentId);
  }

  /** 选集面板收藏：一键加入/移出书架（对齐播放页 toggleShelf；
   *  开启「加入书架时可选分组」时先弹分组选择，取消不加书）。 */
  private toggleActiveShelf(): void {
    const item: FqMediaItem | null = this.activeItem();
    if (item === null || this.activeContentId.length === 0) {
      return;
    }
    FqShelfAdd.toggle(
      new FqShelfItem(this.activeContentId, item.kind, item.title, item.cover),
      (added: boolean): void => {
        this.shelfRefresh += 1;
        this.getUIContext().getPromptAction()
          .showToast({ message: added ? '已加入书架' : '已移出书架', duration: 1500 });
      });
  }

  /** 打开同系列半模态（选集面板「同系列」；加载失败落错误态可重试）。 */
  private openActiveRelatedSeries(): void {
    this.loadActiveRelatedSeries();
    this.getUIContext().animateTo({ duration: 200 }, (): void => {
      this.relatedSheetVisible = true;
    });
  }

  /** 关闭同系列半模态。 */
  private closeRelatedSheet(): void {
    this.relatedSheetVisible = false;
  }

  /** 加载活动剧同系列列表（失败落错误态可重试；切卡作废旧请求）。 */
  private async loadActiveRelatedSeries(): Promise<void> {
    const seriesId: string = this.activeContentId;
    if (seriesId.length === 0) {
      return;
    }
    const token: number = ++this.relatedLoadToken;
    this.relatedLoading = true;
    this.relatedErrorMsg = '';
    try {
      await FqBackend.get().start(getContext(this));
      const list: FqRelatedSeries[] = await FqBackend.get().relatedSeries(seriesId);
      if (token !== this.relatedLoadToken) {
        return;
      }
      this.relatedLoading = false;
      this.relatedList = list;
    } catch (error) {
      if (token !== this.relatedLoadToken) {
        return;
      }
      this.relatedLoading = false;
      this.relatedErrorMsg = fqErrorMessage(error);
    }
  }

  /** 选中间系列剧 → 该剧详情页（对齐播放页 switchRelatedSeries 语义：
    * 旧剧暂停、进度已存；不可播条目不响应）。 */
  private openRelatedDetail(entry: FqRelatedSeries): void {
    if (entry.unavailable || entry.id.length === 0) {
      return;
    }
    this.closeRelatedSheet();
    this.player.pause();
    this.saveCurrentProgress();
    fqPushBookOrDetail(entry.id, entry.kind, entry.title, entry.cover);
  }

  /** 重试：feed 失败重拉首屏；目录失败重激活本卡；集流失败重拉本集。 */
  private retryActive(): void {
    if (this.feedItems.length === 0) {
      this.loadFeed();
      return;
    }
    if (this.activeEpisodes.length === 0) {
      this.activate(this.activeIndex >= 0 ? this.activeIndex : 0);
      return;
    }
    this.loadActiveEpisode(this.activeEpisodeIndex >= 0 ? this.activeEpisodeIndex : 0, -1);
  }

  /** 标记当前集已看（实际播放过才标，与播放页同键）。 */
  private markCurrentWatched(): void {
    if (!this.hasDisplayed) {
      return;
    }
    const episode: FqChapter | undefined = this.activeEpisodes[this.activeEpisodeIndex];
    if (episode === undefined || episode.itemId.length === 0) {
      return;
    }
    FqWatchedStore.mark(this.activeContentId, episode.itemId);
  }

  /** 保存当前集续播进度（与播放页同键：FqWatchedStore，按集 itemId 记录）；
    * 同时 upsert 观看历史（最近频道数据源）。 */
  private saveCurrentProgress(): void {
    if (!this.hasDisplayed) {
      return;
    }
    const item: FqMediaItem | undefined = this.feedItems[this.activeIndex];
    const episode: FqChapter | undefined = this.activeEpisodes[this.activeEpisodeIndex];
    if (item === undefined || episode === undefined || episode.itemId.length === 0) {
      return;
    }
    const percent: number = this.seriesPercent(this.episodeFraction());
    FqWatchedStore.saveProgress(this.activeContentId,
      new FqWatchedProgress(episode.itemId,
        this.player.state.position, this.player.state.duration, percent));
    FqWatchedStore.recordHistory(new FqWatchHistoryRecord(
      this.activeContentId, item.kind, item.title, item.cover,
      episode.itemId, this.activeEpisodeIndex,
      this.player.state.position, this.player.state.duration, percent, Date.now()));
  }

  /** 整剧百分比 0..100（书架角标）：(当前集下标 + 集内比例)/总集数；无效返回 -1。 */
  private seriesPercent(fraction: number): number {
    const total: number = this.activeEpisodes.length;
    if (total <= 0 || this.activeEpisodeIndex < 0 || this.activeEpisodeIndex >= total) {
      return -1;
    }
    const value: number = Math.round(((this.activeEpisodeIndex + fraction) / total) * 100);
    return Math.min(100, Math.max(0, value));
  }

  /** 当前集内播放比例 0..1（时长未知 0）。 */
  private episodeFraction(): number {
    const duration: number = this.player.state.duration;
    if (duration <= 0) {
      return 0;
    }
    return Math.min(1, Math.max(0, this.player.state.position / duration));
  }

  /** 简介是否已展开（按条目 id）。 */
  private introExpanded(item: FqMediaItem): boolean {
    return this.expandedIntroIds.indexOf(item.id) >= 0;
  }

  /** 展开/收起简介。 */
  private toggleIntroExpanded(item: FqMediaItem): void {
    const idx: number = this.expandedIntroIds.indexOf(item.id);
    if (idx >= 0) {
      this.expandedIntroIds.splice(idx, 1);
    } else {
      this.expandedIntroIds.push(item.id);
    }
  }

  /** 活动卡简介前缀文案（当前集下标 + 1；未起播按第 1 集）。 */
  private episodeIntroText(): string {
    const idx: number = this.activeEpisodeIndex >= 0 ? this.activeEpisodeIndex + 1 : 1;
    return `第${idx}集丨`;
  }

  /** 活动剧条目（无激活返回 null）。 */
  private activeItem(): FqMediaItem | null {
    const item: FqMediaItem | undefined = this.feedItems[this.activeIndex];
    return item === undefined ? null : item;
  }

  /** 药丸集数文案（fqapp nk3.c.d：episodeCnt > 1 → 「观看全集·N集」，否则「观看全片」）。 */
  private pillLabel(item: FqMediaItem): string {
    const parsed: number = Number.parseInt(item.ep, 10);
    const count: number = Number.isNaN(parsed) ? 0 : parsed;
    return count > 1 ? `观看全集·${count}集` : '观看全片';
  }

  /** 底部避让（悬浮 Tab 栏 28 边距 + 56 高 + 手势区）。 */
  private bottomInset(): number {
    return appState.bottomRect + 84;
  }

  /** 画面 contain 矩形宽（整页区域，比例回退 9:16）。 */
  private videoRectWidth(): number {
    const dw: number = this.player.state.videoParams.dw;
    const dh: number = this.player.state.videoParams.dh;
    const ratioW: number = dw > 0 && dh > 0 ? dw : 9;
    const ratioH: number = dw > 0 && dh > 0 ? dh : 16;
    const byHeight: number = this.layoutH / ratioH * ratioW;
    return Math.max(1, Math.min(this.layoutW, byHeight));
  }

  /** 画面 contain 矩形高（与 videoRectWidth 同一 contain 约束的另一边）。 */
  private videoRectHeight(): number {
    const dw: number = this.player.state.videoParams.dw;
    const dh: number = this.player.state.videoParams.dh;
    const ratioW: number = dw > 0 && dh > 0 ? dw : 9;
    const ratioH: number = dw > 0 && dh > 0 ? dh : 16;
    const byWidth: number = this.layoutW / ratioW * ratioH;
    return Math.max(1, Math.min(this.layoutH, byWidth));
  }

  /** 画面纵向偏移（vp）：横屏片源 contain 居中后往上挪一点（剩黑边高的固定比例），
   *  让画面避开底部信息层；竖屏片源/尺寸未知保持居中不动。 */
  private videoRectLiftY(): number {
    const dw: number = this.player.state.videoParams.dw;
    const dh: number = this.player.state.videoParams.dh;
    if (dw <= 0 || dh <= 0 || dw <= dh) {
      return 0;
    }
    return (this.layoutH - this.videoRectHeight()) * FQ_DRAMA_LANDSCAPE_LIFT;
  }

  /** 按当前前台可见播放态同步屏幕常亮（走 FqWindowManager 按 owner 持锁，避免与播放页互踩）。 */
  private syncKeepScreenOn(forceReassert: boolean = false): void {
    const shouldKeep: boolean = fqIsDramaTabActive()
      && this.channelIndex === 0
      && this.pageVisible
      && !appState.appInBackground
      && this.player.state.playing;
    FqWindowManager.setKeepScreenOn('drama_feed', shouldKeep, forceReassert);
  }

  /** 可见性变化：隐藏时自暂停（visibilityPaused 置位）+ 释放本页常亮；可见时续播 + 同步常亮与状态栏；
    * 最近/收藏频道顺带刷新（从播放页返回进度/历史可能已变）。 */
  private onVisibleAreaChanged(currentRatio: number): void {
    this.pageVisible = currentRatio > 0;
    if (this.pageVisible) {
      this.maybeActivatePending();
      if (this.visibilityPaused && this.channelIndex === 0 && fqIsDramaTabActive()) {
        this.visibilityPaused = false;
        this.player.play();
        FqWindowManager.setKeepScreenOn('drama_feed', !appState.appInBackground, true);
      } else {
        this.syncKeepScreenOn(true);
      }
      if (this.channelIndex === 3) {
        this.refreshRecentCards();
      } else if (this.channelIndex === 4) {
        this.refreshFavoriteCards();
      }
      return;
    }
    FqWindowManager.setKeepScreenOn('drama_feed', false);
    if (this.player.state.playing) {
      this.visibilityPaused = true;
      this.player.pause();
      this.saveCurrentProgress();
    }
  }

  /** NavDestination onShown：最近/收藏频道刷新（从播放页返回）。 */
  private onPageShown(): void {
    if (this.channelIndex === 3) {
      this.refreshRecentCards();
    } else if (this.channelIndex === 4) {
      this.refreshFavoriteCards();
    }
  }

  @Builder
  private pageContent() {
    Stack() {
      // 推荐频道（常驻保活：视频/激活态/进度不因切频道丢失）
      this.FeedChannel()
      // 其余频道（覆盖在推荐之上，黑底）
      if (this.channelIndex === 1) {
        this.WatchGridChannel()
      } else if (this.channelIndex === 2) {
        this.ManjuGridChannel()
      } else if (this.channelIndex === 3) {
        this.RecentChannel()
      } else if (this.channelIndex === 4) {
        this.FavoriteChannel()
      }
      // 同系列 sheet 常驻宿主：选集面板「同系列」呼出（对齐播放页 1×1 隐形宿主写法）
      Column()
        .width(1)
        .height(1)
        .hitTestBehavior(HitTestMode.None)
        .bindSheet(this.relatedSheetVisible, this.RelatedSheetBuilder(),
          FqSheetOptions((): void => {
            this.closeRelatedSheet();
          }, 600, false))
    }
    .width('100%')
    .height('100%')
    .backgroundColor(this.channelIndex === 0 ? Color.Black : Color.Transparent)
    .bindSheet(this.catalogSheetVisible, this.CatalogSheetBuilder(),
      FqSheetOptions((): void => {
        this.closeCatalogSheet();
      }, 600, false))
    .onVisibleAreaChange([0.0], (_isVisible: boolean, currentRatio: number) => {
      this.onVisibleAreaChanged(currentRatio)
    })
  }

  /** 推荐频道：加载/错误/视频流三分支（非推荐频道整体隐藏，surface 保活不销毁）。 */
  @Builder
  private FeedChannel() {
    Column() {
      if (this.feedLoading) {
      Column({ space: 12 }) {
        CommonLoading({ loadColor: appState.accentColor })
        Text('正在加载短剧…')
          .fontSize(14)
          .fontColor('#B3FFFFFF')
      }
      .width('100%')
      .height('100%')
      .justifyContent(FlexAlign.Center)
      .alignItems(HorizontalAlign.Center)
    } else if (this.feedErrorMsg.length > 0) {
      Column({ space: 16 }) {
        Text(this.feedErrorMsg)
          .fontSize(14)
          .fontColor('#B3FFFFFF')
          .textAlign(TextAlign.Center)
          .padding({ left: 24, right: 24 })
        Button('重试')
          .fontSize(14)
          .fontColor(Color.White)
          .backgroundColor(appState.accentColor)
          .borderRadius(18)
          .padding({ left: 24, right: 24, top: 7, bottom: 7 })
          .onClick((): void => {
            this.loadFeed();
          })
      }
      .width('100%')
      .height('100%')
      .justifyContent(FlexAlign.Center)
      .alignItems(HorizontalAlign.Center)
    } else {
      Stack() {
        // 视频层（静态铺底）：活动卡封面隐藏后露出画面；contain 矩形整页居中
        if (this.activeIndex >= 0) {
          Stack() {
            PlayerSurface({ player: this.player, ignoreSafeArea: false })
          }
          .width(this.videoRectWidth())
          .height(this.videoRectHeight())
          .offset({ y: -this.videoRectLiftY() })
        }
        Swiper(this.swiperController) {
          ForEach(this.feedItems, (item: FqMediaItem, index: number) => {
            this.DramaCard(item, index)
        }, (item: FqMediaItem) => `${item.kind}:${item.id}`)
        }
        .width('100%')
        .height('100%')
        .index(this.activeIndex >= 0 ? this.activeIndex : 0)
        .vertical(true)
        .loop(false)
        .indicator(false)
        .duration(300)
        .cachedCount(1)
        .onChange((index: number) => {
          this.onSwiperChange(index)
        })
        // 中央播放/暂停反馈图标（不拦截手势）
        if (this.feedbackVisible) {
          Column() {
            SymbolGlyph(this.feedbackPlaying ? $r('sys.symbol.play_fill') : $r('sys.symbol.pause_fill'))
              .fontSize(64)
              .fontColor([Color.White])
          }
          .width(96)
          .height(96)
          .borderRadius(48)
          .backgroundColor('#66000000')
          .justifyContent(FlexAlign.Center)
          .alignItems(HorizontalAlign.Center)
          .layoutGravity(LocalizedAlignment.CENTER)
          .hitTestBehavior(HitTestMode.None)
        }
      }
      .width('100%')
      .height('100%')
      .onAreaChange((_oldArea: Area, newArea: Area) => {
        if (typeof newArea.width === 'number') {
          this.layoutW = newArea.width;
        }
        if (typeof newArea.height === 'number') {
          this.layoutH = newArea.height;
        }
      })
    }
    }
    .width('100%')
    .height('100%')
    .visibility(this.channelIndex === 0 ? Visibility.Visible : Visibility.Hidden)
  }

  /** 看剧频道：t8 短剧海报网格（首页同款卡片，列数随断点）。 */
  @Builder
  private WatchGridChannel() {
    FqDramaPosterGrid({
      grid: this.watchGrid,
      itemsSource: this.watchSource,
      scroller: this.watchScroller,
      lanes: feedColumns(appState.WidthBp),
      emptyText: '暂无短剧',
      topInset: this.gridTopAvoid(),
      bottomInset: this.bottomInset(),
      retryClick: (): void => {
        this.loadGridFirst(this.watchGrid);
      },
      loadMoreClick: (): void => {
        this.loadGridMore(this.watchGrid);
      },
      itemClick: (item: FqMediaItem): void => {
        this.openGridPlayer(item);
      },
    })
  }

  /** 漫剧频道：t24 漫剧海报网格（首页同款卡片，列数随断点）。 */
  @Builder
  private ManjuGridChannel() {
    FqDramaPosterGrid({
      grid: this.manjuGrid,
      itemsSource: this.manjuSource,
      scroller: this.manjuScroller,
      lanes: feedColumns(appState.WidthBp),
      emptyText: '暂无漫剧',
      topInset: this.gridTopAvoid(),
      bottomInset: this.bottomInset(),
      retryClick: (): void => {
        this.loadGridFirst(this.manjuGrid);
      },
      loadMoreClick: (): void => {
        this.loadGridMore(this.manjuGrid);
      },
      itemClick: (item: FqMediaItem): void => {
        this.openGridPlayer(item);
      },
    })
  }

  /** 最近频道：观看历史网格（首页同款卡片排版，列数随断点；筛选行在标题栏 bottomBuilder）。 */
  @Builder
  private RecentChannel() {
    FqDramaHistoryGrid({
      cards: this.recentCards,
      cardsSource: this.recentSource,
      scroller: this.recentScroller,
      lanes: feedColumns(appState.WidthBp),
      emptyText: '暂无观看记录',
      topInset: this.filterTopAvoid(),
      bottomInset: this.bottomInset(),
      cardClick: (card: FqDramaHistoryCardData): void => {
        this.openHistoryCard(card);
      },
    })
  }

  /** 收藏频道：书架短剧/漫剧网格（首页同款卡片排版，列数随断点；筛选行在标题栏 bottomBuilder）。 */
  @Builder
  private FavoriteChannel() {
    FqDramaHistoryGrid({
      cards: this.favoriteCards,
      cardsSource: this.favoriteSource,
      scroller: this.favoriteScroller,
      lanes: feedColumns(appState.WidthBp),
      emptyText: this.favoriteEmptyText(),
      topInset: this.filterTopAvoid(),
      bottomInset: this.bottomInset(),
      cardClick: (card: FqDramaHistoryCardData): void => {
        this.openHistoryCard(card);
      },
    })
  }

  /** 标题栏 stackBuilder：标题行整行搜索框（点击进搜索页，漫剧频道提示语不同）。
   *  推荐频道黑底视频流恒深色样式（浅色字 + 半透明深底搜索框），其余频道跟随系统深浅。 */
  @Builder
  private TitleRowSearch(index: number) {
    Row() {
      CommonSearch({
        searchValue: '',
        placeholderValue: this.channelIndex === 2 ? '搜索漫剧' : '搜索短剧',
        isFocusable: false,
        isShowModifier: index != 0,
        bgColor: index === 0 ? '#1FFFFFFF' : Color.Transparent,
        searchIconColor: index === 0 ? '#E6FFFFFF' : undefined,
        cancelIconColor: index === 0 ? '#8AFFFFFF' : undefined,
        placeholderColor: index === 0 ? '#8AFFFFFF' : undefined,
        isDefaultFocus: false,
        click: (): void => {
          this.openSearch();
        },
      })
        .width('100%')
        .height(36)
    }
    .width('100%')
    .height('100%')
    .padding({ left: 16, right: 16 })
    .alignItems(VerticalAlign.Center)
  }

  /** 标题栏 bottomBuilder：频道条；最近/收藏频道下追加筛选行。 */
  @Builder
  private ChromeBar() {
    Column({ space: FQ_DRAMA_CHROME_GAP }) {
      // 频道条（tab 16→24sp 动画 180ms + 主题色指示条）；
      // tab UI 直接内联（@Builder 值传参不随 channelIndex 变化重渲染，动画/选中不刷新）
      Scroll() {
        Row() {
          ForEach(FQ_DRAMA_CHANNELS, (label: string, index: number) => {
            Column() {
              Text(label)
                .fontSize(this.channelIndex === index ? 24 : 16)
                .fontWeight(this.channelIndex === index ? FontWeight.Bold : FontWeight.Normal)
                .fontColor(this.channelIndex === index
                  ? appState.accentColor
                  : (this.channelIndex === 0 ? '#B3FFFFFF' : $r('sys.color.font_secondary')))
                .maxLines(1)
                .animation({ duration: 180, curve: Curve.EaseOut })
                .height(32)
              Row()
                .width(16)
                .height(3)
                .borderRadius(2)
                .backgroundColor(this.channelIndex === index ? appState.accentColor : Color.Transparent)
                .animation({ duration: 180, curve: Curve.EaseOut })
            }
            .padding({ left: 14, right: 14 })
            .alignItems(HorizontalAlign.Center)
            .onClick((): void => {
              this.handleChannelTabClick(index);
            })
          }, (label: string) => label)
        }
      }
      .width('100%')
      .height(FQ_DRAMA_STRIP_HEIGHT)
      .scrollable(ScrollDirection.Horizontal)
      .scrollBar(BarState.Off)
      .edgeEffect(EdgeEffect.Spring)
      // 最近/收藏频道筛选行（全部/短剧/漫剧）
      if (this.channelIndex === 3 || this.channelIndex === 4) {
        this.FilterChipRow()
      }
    }
    .width('100%')
    .padding({
      top: FQ_DRAMA_CHROME_TOP_GAP,
      left: 16,
      right: 16,
      bottom: FQ_DRAMA_CHROME_GAP,
    })
  }

  /** 最近/收藏频道筛选 chips（全部/短剧/漫剧，随当前频道分派；未选中沉浸材质）。 */
  @Builder
  private FilterChipRow() {
    Row({ space: 8 }) {
      ForEach(FQ_RECENT_FILTERS, (label: string, index: number) => {
        Text(label)
          .fontSize(12)
          .fontWeight(this.channelFilterIndex() === index ? FontWeight.Bold : FontWeight.Normal)
          .fontColor(this.channelFilterIndex() === index ? Color.White : $r('sys.color.font_secondary'))
          .padding({ left: 12, right: 12, top: 5, bottom: 5 })
          .borderRadius(14)
          .backgroundColor(this.channelFilterIndex() === index
            ? appState.accentColor : Color.Transparent)
          .animation({ duration: 180, curve: Curve.EaseOut })
          .attributeModifier(this.channelFilterIndex() === index ? undefined : textImmersiveModifier)
          .onClick((): void => {
            this.selectChannelFilter(index);
          })
      }, (label: string) => label)
    }
    .width('100%')
    .height(FQ_DRAMA_FILTER_ROW_HEIGHT)
    .alignItems(VerticalAlign.Center)
  }

  /** 最近/收藏频道当前筛选下标。 */
  private channelFilterIndex(): number {
    return this.channelIndex === 3 ? this.recentFilterIndex : this.favoriteFilterIndex;
  }

  /** 最近/收藏频道筛选点击分派。 */
  private selectChannelFilter(index: number): void {
    if (this.channelIndex === 3) {
      this.selectRecentFilter(index);
    } else {
      this.selectFavoriteFilter(index);
    }
  }

  /** 选集半模态：FqStoryPanel（剧信息头 + 收藏/同系列/已看标记 + 30 集分页 + 选集切集）。 */
  @Builder
  private CatalogSheetBuilder() {
    FqStoryPanel({
      episodes: this.activeEpisodes,
      currentIndex: this.activeEpisodeIndex >= 0 ? this.activeEpisodeIndex : 0,
      watchedIds: FqWatchedStore.ids(this.activeContentId),
      seriesTitle: this.activeTitle(),
      seriesCover: this.activeCover(),
      seriesIntro: this.activeIntro(),
      episodeLabel: `共${this.activeEpisodes.length}集`,
      showFavorite: true,
      favoriteActive: this.activeInShelf,
      onToggleFavorite: (): void => {
        this.toggleActiveShelf();
      },
      onOpenRelatedSeries: (): void => {
        this.openActiveRelatedSeries();
      },
      onOpenSeries: (): void => {
        this.closeCatalogSheet();
        this.openDetail();
      },
      onSelectEpisode: (index: number): void => {
        this.closeCatalogSheet();
        this.loadActiveEpisode(index, -1);
      },
    })
  }

  /** 同系列半模态（公共 FqRelatedSheet：加载/错误重试/空态/双列卡片）。 */
  @Builder
  private RelatedSheetBuilder() {
    FqRelatedSheet({
      items: this.relatedList,
      loading: this.relatedLoading,
      errorMsg: this.relatedErrorMsg,
      closeClick: (): void => {
        this.closeRelatedSheet();
      },
      retryClick: (): void => {
        this.loadActiveRelatedSeries();
      },
      itemClick: (entry: FqRelatedSeries): void => {
        this.openRelatedDetail(entry);
      },
    })
  }

  /** 活动剧名（选集面板头部）。 */
  private activeTitle(): string {
    const item: FqMediaItem | null = this.activeItem();
    return item === null ? '' : item.title;
  }

  /** 活动剧封面（选集面板头部）。 */
  private activeCover(): string {
    const item: FqMediaItem | null = this.activeItem();
    return item === null ? '' : item.cover;
  }

  /** 活动剧简介（选集面板头部）。 */
  private activeIntro(): string {
    const item: FqMediaItem | null = this.activeItem();
    return item === null ? '' : item.intro;
  }

  /** 单张短剧卡（官方 cjc.xml：封面/渐变/手势层/进度条/信息层/加载/错误）。 */
  @Builder
  private DramaCard(item: FqMediaItem, index: number) {
    Stack() {
      // 封面（活动卡出画面后隐藏露出底层视频画面，fqapp firstFrame 语义）
      Image(FqBackend.get().resourceUrl(item.cover))
        .objectFit(ImageFit.Cover)
        .draggable(false)
        .backgroundColor(Color.Black)
        .visibility(index === this.activeIndex && this.videoStarted
          && this.episodeErrorMsg.length === 0
          ? Visibility.Hidden : Visibility.Visible)
      // 底部渐变遮罩（官方 yp：#01000000 → #80000000）
      Column()
        .width('100%')
        .height(280 + this.bottomInset())
        .linearGradient({
          angle: 180,
          colors: [['#01000000', 0], ['#80000000', 1]],
        })
        .layoutGravity(LocalizedAlignment.BOTTOM)
      // 手势层（活动卡）：单击播放/暂停（信息层/进度条在后，点击优先）
      if (index === this.activeIndex && this.episodeErrorMsg.length === 0) {
        Column()
          .width('100%')
          .height('100%')
          .onClick((): void => {
            this.togglePlay();
          })
      }
      // 细进度条（官方 cjt：活动卡专属，悬浮 Tab 栏之上）
      if (index === this.activeIndex && this.episodeErrorMsg.length === 0
        && this.activeEpisodeIndex >= 0) {
        Slider({
          value: this.seekPreview >= 0 ? this.seekPreview : this.player.state.position,
          min: 0,
          max: this.player.state.duration > 0 ? this.player.state.duration : 1,
          step: 1,
        })
          .width('100%')
          .height(16)
          .padding({ left: 12, right: 12 })
          .trackThickness(2)
          .trackColor('#4DFFFFFF')
          .selectedColor(appState.accentColor)
          .blockColor(Color.White)
          .blockSize({ width: 8, height: 8 })
          .layoutGravity(LocalizedAlignment.BOTTOM)
          .margin({ bottom: this.bottomInset() })
          .onChange((value: number, mode: SliderChangeMode) => {
            if (mode === SliderChangeMode.Begin || mode === SliderChangeMode.Moving) {
              this.seekPreview = value;
            } else {
              if (mode === SliderChangeMode.End || mode === SliderChangeMode.Click) {
                this.player.seek(value);
                this.saveCurrentProgress();
              }
              this.seekPreview = -1;
            }
          })
      }
      // 信息层（官方 cj3：药丸行 + 剧名行 + 类型 chips + 简介行 + AI 声明）
      Column({ space: 10 }) {
        if (index === this.activeIndex) {
          // 药丸行：观看全集 + 选集（同款 _QuickCatalogButton 样式）
          Row({ space: 8 }) {
            Row({ space: 5 }) {
              SymbolGlyph($r('sys.symbol.play_fill'))
                .fontSize(12)
                .fontColor([appState.accentColor])
              Text(this.pillLabel(item))
                .fontSize(13)
                .fontWeight(FontWeight.Bold)
                .fontColor(Color.White)
            }
            .height(32)
            .padding({ left: 12, right: 12 })
            .borderRadius(20)
            .backgroundColor('#2E000000')
            .border({ width: 0.5, color: '#38FFFFFF' })
            .alignItems(VerticalAlign.Center)
            .onClick((): void => {
              this.openPlayer();
            })
            Row({ space: 5 }) {
              SymbolGlyph($r('sys.symbol.square_grid_2x2'))
                .fontSize(12)
                .fontColor([Color.White])
              Text('选集')
                .fontSize(13)
                .fontWeight(FontWeight.Bold)
                .fontColor(Color.White)
            }
            .height(32)
            .padding({ left: 12, right: 12 })
            .borderRadius(20)
            .backgroundColor('#2E000000')
            .border({ width: 0.5, color: '#38FFFFFF' })
            .alignItems(VerticalAlign.Center)
            .onClick((): void => {
              this.openCatalogSheet();
            })
          }
          .justifyContent(FlexAlign.Center)
        }
        Row() {
          Text(item.title)
            .fontSize(16)
            .fontWeight(FontWeight.Bold)
            .fontColor(Color.White)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .textShadow({ radius: 8, color: '#73000000' })
            .layoutWeight(1)
          SymbolGlyph($r('sys.symbol.chevron_right'))
            .fontSize(18)
            .fontColor(['#B3FFFFFF'])
        }
        .width('100%')
        .onClick((): void => {
          this.openDetail();
        })
        // 类型 chips（fqapp：#33FFFFFF 底 + 0.5 #26FFFFFF 边框，最多 3 个）
        if (item.categories.length > 0) {
          Row({ space: 6 }) {
            ForEach(item.categories.slice(0, 3), (category: string) => {
              Text(category)
                .fontSize(11)
                .fontColor(Color.White)
                .padding({ left: 6, right: 6, top: 2.5, bottom: 2.5 })
                .borderRadius(4)
                .backgroundColor('#33FFFFFF')
                .border({ width: 0.5, color: '#26FFFFFF' })
            }, (category: string) => category)
          }
          .width('100%')
        }
        // 简介：活动卡「第N集丨」前缀，展开后纯简介全文；
        // 展开按钮独立一行靠右（用户要求：不与简介同行挤在末尾）
        if (item.intro.length > 0) {
          Column({ space: 2 }) {
            if (this.introExpanded(item)) {
              Text(item.intro)
                .fontSize(14)
                .lineHeight(18)
                .fontColor('#CCFFFFFF')
                .maxLines(20)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
                .width('100%')
            } else {
              Text(index === this.activeIndex
                ? `${this.episodeIntroText()}${item.intro}` : `第1集丨${item.intro}`)
                .fontSize(14)
                .lineHeight(18)
                .fontColor('#CCFFFFFF')
                .maxLines(2)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
                .width('100%')
            }
            Text(this.introExpanded(item) ? '收起' : '展开')
              .fontSize(14)
              .fontWeight(FontWeight.Bold)
              .fontColor(Color.White)
              .width('100%')
              .textAlign(TextAlign.End)
          }
          .width('100%')
          .onClick((): void => {
            this.toggleIntroExpanded(item);
          })
        }
        // AI 声明（fqapp ai_usage_type）
        if (item.aiGenerated) {
          Row({ space: 5 }) {
            SymbolGlyph($r('sys.symbol.exclamationmark_circle'))
              .fontSize(13)
              .fontColor(['#99FFFFFF'])
            Text('作者声明：内容由AI生成')
              .fontSize(12)
              .fontColor('#99FFFFFF')
          }
          .width('100%')
          .alignItems(VerticalAlign.Center)
        }
      }
      .layoutGravity(LocalizedAlignment.BOTTOM)
      .padding({ left: 12, right: 12, bottom: this.bottomInset() + 28 })
      // 加载提示胶囊（目录/集流取流中）：紧凑半透明浮层居中，不整屏压黑遮盖封面海报
      if (index === this.activeIndex && (this.directoryLoading || this.episodeLoading)) {
        Column({ space: 10 }) {
          CommonLoading({ sizeValue: 28, loadColor: appState.accentColor })
          Text('视频加载中，请稍后')
            .fontSize(12)
            .fontColor('#E6FFFFFF')
        }
        .padding({ left: 18, right: 18, top: 14, bottom: 14 })
        .borderRadius(16)
        .backgroundColor('#8C000000')
        .justifyContent(FlexAlign.Center)
        .alignItems(HorizontalAlign.Center)
        .layoutGravity(LocalizedAlignment.CENTER)
        .hitTestBehavior(HitTestMode.None)
      }
      // 错误遮罩（目录/集流失败：重试按层分派）
      if (index === this.activeIndex && this.episodeErrorMsg.length > 0) {
        Column({ space: 16 }) {
          Text(this.episodeErrorMsg)
            .fontSize(14)
            .fontColor('#B3FFFFFF')
            .textAlign(TextAlign.Center)
            .padding({ left: 24, right: 24 })
          Button('重试')
            .fontSize(14)
            .fontColor(Color.White)
            .backgroundColor(appState.accentColor)
            .borderRadius(18)
            .padding({ left: 24, right: 24, top: 7, bottom: 7 })
            .onClick((): void => {
              this.retryActive();
            })
        }
        .width('100%')
        .height('100%')
        .backgroundColor('#8C000000')
        .justifyContent(FlexAlign.Center)
        .alignItems(HorizontalAlign.Center)
      }
    }
    .width('100%')
    .height('100%')
  }

  /** 标题栏 op：无标题文本，标题行整行为搜索框（stackBuilder，无返回键）+
   * bottomBuilder 频道条（最近/收藏追加筛选行）。
   * 按筛选行档位缓存复用同一对象，避免每次渲染换 content 致 HDS 重建 bottomBuilder。 */
  private titleBarOpNow(): TitleBarContentOptions {
    const filterRow: boolean = this.channelIndex === 3 || this.channelIndex === 4;
    if (this.cachedTitleBarOp === undefined || this.cachedChromeFilterRow !== filterRow) {
      this.cachedChromeFilterRow = filterRow;
      const content: TitleBarContentOptions = {};
      content.stackBuilder = (): void => {
        this.TitleRowSearch(this.channelIndex);
      };
      content.bottomBuilder = {
        builder: (): void => {
          this.ChromeBar();
        },
        height: filterRow ? FQ_DRAMA_CHROME_FILTER_HEIGHT : FQ_DRAMA_CHROME_HEIGHT,
      };
      this.cachedTitleBarOp = content;
    }
    return this.cachedTitleBarOp;
  }

  build() {
    CommonNav({
      embedded: true,
      isHideBackButton: true,
      titleBarOp: this.titleBarOpNow(),
      isSearchBarScroller: false,
      // 推荐频道：Swiper 不触发自适应模糊，常驻模糊保证顶栏可读；其余频道随滚动自适应
      blurStrategy: this.channelIndex === 0 ? BlurStrategy.DISABLE : BlurStrategy.ADAPTIVE,
      onShown: (): void => {
        this.onPageShown();
      },
    }) {
      this.pageContent()
    }
  }
}
