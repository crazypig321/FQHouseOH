/**
 * 首页：fqapp 原版 6 频道多源推荐流
 * （推荐 = 首页流多 tab 交错 + 漫画搜索分页；单频道 = 单源）。
 * 各 homepage 源推荐游标停走后转入 search 兜底续页
 * （小说/短剧/听书 = 旧版 /api/search 页码；漫剧 = v1 搜索游标，
 * 对齐 fqapp home_provider.dart `_loadInitial`/`_loadNext`）。
 * 分类：右上角「分类」按钮弹窗（对齐官方分类页三栏：一级横向 tab +
 * 左侧二级栏 + 右侧三级词网格；官方词表静态转写，见 FqCategoryStore）。
 * 树按频道区分：推荐/小说 = 男生/女生/出版；短剧/漫剧/漫画/听书 = 男生/女生。
 * 选词直搜对应类目：推荐 = 页码搜索不限类目；小说 = book；短剧 = t11 video；
 * 漫剧 = t11 manju；漫画 = t8 manga；听书 = t2 audio；
 * 点「全部」回频道默认推荐流（缓存/持久化复用）。
 * 布局：标题栏 bottomBuilder 搜索框 + 药丸频道条 + 今日焦点轮播 + 分区头 + 3 列封面网格。
 */

import { FqBackend, fqErrorMessage } from '../core/FqBackend';
import { fqDockAutoHide } from '../utils/FqDockAutoHide';
import { fqIsMainTabActive } from '../model/FqTabsModels';
import { FqHomeFeed, FqHomeRowDataSource, FqHomeSource,
  FQ_SOURCE_HOMEPAGE,
  FQ_SOURCE_SEARCH, FQ_SOURCE_SEARCH_PAGED } from '../core/FqHomeFeed';
import { FqHomeCache } from '../core/FqHomeCache';
import { fqDetailCacheGet, fqDetailCacheInit } from '../core/FqDetailCache';
import { FqCategoryGroup, FqCategoryLevel1, FQ_CHANNEL_TREES,
  fqHgGenderId, fqHgGroupParams, fqHgPanelTree, fqHgWordId } from '../core/FqCategoryStore';
import { FqCategoryFrontStore } from '../core/FqCategoryFrontStore';
import { FqMediaItem, fqKindToTab, FqBookDetail } from '../model/FqModels';
import { BusinessError } from '@kit.BasicServicesKit';
import { FqMediaCard } from '../view/FqMediaCard';
import { FqSpotlight } from '../view/FqSpotlight';
import { FqHomeRank } from '../view/FqHomeRank';
import { FQ_HOME_STYLE_RANK, FQ_HOME_STYLE_BOTH } from '../core/FqAppSettingsStore';
import { CommonSearch, CommonLoading, RefreshOverlay } from '../view/CommonCom';
import { DialogManager } from '../utils/DialogUtils';
import { fqPushBookOrDetail, ROUTE_SEARCH, FqTitleBarOptions } from '../model/FqNavModels';
import { NavPathUtils } from '../utils/NavPathUtils';
import { CommonNav } from '../view/CommonNav';
import { appState, AppState } from '../entryability/AppState';
import { fqPersonalRecommendMode } from '../core/FqPersonalRecommend';
import { FqLog } from '../core/FqLogStore';
import { rowImmersiveModifier } from '../utils/ModifierUtils';
import { feedColumns } from '../utils/BreakpointUtils';
import { LengthMetrics } from '@kit.ArkUI';

/** 频道定义：label 频道名 + buildSources 默认推荐流源。 */
class FqChannelDef {
  readonly label: string;
  readonly buildSources: () => FqHomeSource[];

  constructor(label: string, buildSources: () => FqHomeSource[]) {
    this.label = label;
    this.buildSources = buildSources;
  }
}

/** 短剧/漫剧频道是否改用红果子源（landpage 维度分类，红果账号个性化推荐生效时）。 */
function fqHomeUsesHongguoAccount(): boolean {
  const context = appState.abilityContext;
  return context !== null && fqPersonalRecommendMode(context) === 'hongguo';
}

const FQ_CHANNELS: FqChannelDef[] = [
  new FqChannelDef('推荐', (): FqHomeSource[] => [
    FqHomeSource.homepageFallback(2, 'book', FQ_SOURCE_SEARCH_PAGED, '小说', 0),
    FqHomeSource.homepageFallback(8, 'video', FQ_SOURCE_SEARCH_PAGED, '短剧', 0),
    FqHomeSource.homepageFallback(24, 'manju', FQ_SOURCE_SEARCH, '漫剧', 11),
    FqHomeSource.search('漫画', 8, 'manga'),
    FqHomeSource.homepageFallback(5, 'audio', FQ_SOURCE_SEARCH_PAGED, '听书', 0),
  ]),
  new FqChannelDef('小说', (): FqHomeSource[] => [
    FqHomeSource.homepageFallback(2, 'book', FQ_SOURCE_SEARCH_PAGED, '小说', 0),
  ]),
  new FqChannelDef('短剧', (): FqHomeSource[] => fqHomeUsesHongguoAccount()
    ? [FqHomeSource.hongguoDiscoveryFallback('short_play', '', 'video', FQ_SOURCE_HOMEPAGE, '', 8)]
    : [FqHomeSource.homepageFallback(8, 'video', FQ_SOURCE_SEARCH_PAGED, '短剧', 0)]),
  // 漫剧默认「推荐」池上游仅 ~96 条；sort=online_time（最新上架）为深池
  //（40 页 900+ 仍 hasMore），翻完再接番茄 t24 兜底续刷。
  new FqChannelDef('漫剧', (): FqHomeSource[] => fqHomeUsesHongguoAccount()
    ? [FqHomeSource.hongguoDiscoveryFallback('comic_series', 'sort=online_time', 'manju',
      FQ_SOURCE_HOMEPAGE, '', 24)]
    : [FqHomeSource.homepageFallback(24, 'manju', FQ_SOURCE_SEARCH, '漫剧', 11)]),
  new FqChannelDef('漫画', (): FqHomeSource[] => [FqHomeSource.search('漫画', 8, 'manga')]),
  new FqChannelDef('听书', (): FqHomeSource[] => [
    FqHomeSource.homepageFallback(5, 'audio', FQ_SOURCE_SEARCH_PAGED, '听书', 0),
  ]),
];

const FQ_CAPTIONS: string[] = [
  '换个故事，换一种心情',
  '翻开之后，就舍不得合上',
  '好戏开场，下一集更精彩',
  '画中的故事，正在上演',
  '每一格，都藏着一个新世界',
  '让好故事，陪你走过日常',
];

/** 列表内容起始偏移：标题栏 56 + bottomBuilder 插槽（搜索行 + 频道条）。 */
const FQ_HOME_TOP_INSET: number = 176;

/** bottomBuilder（140vp 插槽）完全收起所需滚动距离（hideRatio 默认 2）。 */
const FQ_SEARCH_HIDE_OFFSET: number = 256;

@ComponentV2
export struct HomePage {
  @Local channelIndex: number = 0;
  /** 当前分类三级词下标：0 = 全部（频道默认推荐流），>0 = 当前组 categories 下标 + 1。 */
  @Local categoryIndex: number = 0;
  /** 当前分类内容源（0 = 果子源，1 = 默认源；仅短剧/漫剧有效）。 */
  @Local categorySource: number = 1;
  /** 当前二级组下标（分类弹窗左侧栏）。 */
  @Local groupIndex: number = 0;
  /** 当前频道分类树的一级下标（弹窗顶部横向 tab）。 */
  @Local novelL1: number = 0;
  @Local itemCount: number = 0;
  @Local loading: boolean = false;
  @Local loadingMore: boolean = false;
  @Local refreshing: boolean = false;
  @Local errorMsg: string = '';
  @Local hasMore: boolean = false;
  @Local spotlightItems: FqMediaItem[] = [];
  /** bottomBuilder（搜索条+频道条）已上滑收起：此时标题栏菜单透出搜索入口 */
  @Local searchBarHidden: boolean = false;
  private feed: FqHomeFeed = new FqHomeFeed([]);
  private rowSource: FqHomeRowDataSource = new FqHomeRowDataSource(3);
  private scroller: Scroller = new Scroller();
  private loadToken: number = 0;
  /** 网格无行（条目全进焦点位或被分类词滤空）时的自动补拉已排程：
   *  loadingMore 保持常亮直到补出网格行/拉尽，避免加载条反复闪烁。 */
  private autoMoreScheduled: boolean = false;
  /** 各频道流实例缓存（含翻页游标）；切回频道直接复用，不重新加载。 */
  private channelFeeds: (FqHomeFeed | null)[] = [null, null, null, null, null, null];
  /** 已尝试过高清封面升级的焦点条目（kind:id），会话内不重复请求。 */
  private spotlightCoverTried: Set<string> = new Set<string>();
  /** 全局状态引用（@Monitor 监听推荐账号设置变化路径用）。 */
  @Local appStateUse: AppState = appState;
  /** 当前推荐账号生效模式（'off'/'none'/'fanqie'/'hongguo'；
   *  变化时丢弃短剧/漫剧频道缓存并按需重载）。 */
  private accountMode: string = 'off';

  aboutToAppear(): void {
    this.refreshAccountMode();
    FqHomeCache.init(getContext(this));
    fqDetailCacheInit(getContext(this));
    // 男频分类词表：磁盘缓存秒应用 + 后台活取官方最新（成功原位更新树，
    // 失败保持静态词表；女生/出版/短剧等其余词表本就静态）。
    FqCategoryFrontStore.init(getContext(this));
    FqCategoryFrontStore.refresh(getContext(this));
    const saved: number = FqHomeCache.savedChannelIndex();
    if (saved >= 0 && saved < FQ_CHANNELS.length) {
      this.channelIndex = saved;
    }
    // 冷启动：有持久化列表直接展示（不自动刷新）；触底翻页按源续拉、去重追加。
    const cachedItems: FqMediaItem[] = FqHomeCache.loadFeedItems(this.channelIndex);
    if (cachedItems.length > 0) {
      this.feed = new FqHomeFeed(FQ_CHANNELS[this.channelIndex].buildSources());
      this.feed.continueFrom(cachedItems);
      this.channelFeeds[this.channelIndex] = this.feed;
      this.applyFeed();
      // 缓存太少不够焦点位+一排时主动续拉，网格不留空。
      this.maybeAutoLoadMore(this.loadToken);
    } else {
      this.loadFirst();
    }
  }

  build() {
    CommonNav({
      titleBarOp: FqTitleBarOptions($r('app.string.app_name'), this.searchBarHidden, {
        builder: (): void => {
          this.SearchBar();
        },
        height: 97
      }, (): void => {
        this.startRefresh();
      }, true, undefined, undefined, this.titleSubTitle(), (): void => {
        this.openCategoryDialog();
      }, this.categoryIndex > 0),
      embedded: true,
      isHideBackButton: true,
      scroller: this.scroller,
      isSearchBarScroller: true,
      doubleTapToTop: true,
      scrollToTopYOffset: - appState.topRect - FQ_HOME_TOP_INSET,
      scrollMaskExtraHeight: undefined
    }) {
      Stack() {
        List({ space: 0, scroller: this.scroller }) {
          if (this.loading && this.itemCount === 0) {
            this.FeedLoading()
          } else if (this.errorMsg.length > 0 && this.itemCount === 0) {
            this.FeedError()
          } else if (this.itemCount === 0 && !this.hasMore) {
            this.FeedEmpty()
          } else if (this.itemCount === 0) {
            this.FeedLoading()
          } else {
            if (appState.homeStyle !== FQ_HOME_STYLE_RANK) {
              ListItem() {
                FqSpotlight({
                  items: this.spotlightItems,
                  onOpen: (item: FqMediaItem): void => {
                    this.openDetail(item);
                  },
                })
              }
            }
            if (appState.homeStyle >= FQ_HOME_STYLE_RANK) {
              ListItem() {
                FqHomeRank({ channelLabel: FQ_CHANNELS[this.channelIndex].label })
                  .margin({ top: appState.homeStyle === FQ_HOME_STYLE_BOTH ? 18 : 0 })
              }
            }
            ListItem() {
              Row({ space: 8 }) {
                Column()
                  .width(4)
                  .height(18)
                  .borderRadius(2)
                  .backgroundColor(appState.accentColor)
                Column({ space: 2 }) {
                  Text('发现更多好故事')
                    .fontSize(20)
                    .fontWeight(800)
                    .fontColor($r('sys.color.font_primary'))
                  Text(this.sectionSubtitle())
                    .fontSize(12)
                    .fontColor($r('sys.color.font_secondary'))
                }
                .alignItems(HorizontalAlign.Start)
                Blank()
                Row({ space: 4 }) {
                  Text(this.caption())
                    .fontSize(12)
                    .fontColor($r('sys.color.font_tertiary'))
                    .maxLines(1)
                  SymbolGlyph($r('sys.symbol.compass'))
                    .fontSize(19)
                    .fontColor([$r('sys.color.icon_tertiary')])
                }
                .alignItems(VerticalAlign.Center)
              }
              .width('100%')
              .padding({ left: 20, right: 20, top: 18, bottom: 12 })
              .alignItems(VerticalAlign.Center)
            }

            ListItem() {
              List({ space: 14 }) {
                LazyForEach(this.rowSource, (row: FqMediaItem, i: number) => {
                  ListItem() {
                    this.GridSlot(row, i)
                  }//.transition(TransitionEffect.scale({ x: 0.8, y: 0.8 }).animation({ duration: 300, curve: Curve.Smooth }))
                }, (row: FqMediaItem, index: number): string => this.rowKey(row, index), { memoryOptimizationStrategy: LazyForEachMemOptStrategy.ENABLE_AUTO_CACHE_OPTIMIZATION })
              }
              .width('100%')
              .lanes(feedColumns(appState.WidthBp), 20)
              .scrollBar(BarState.Off)
              .edgeEffect(EdgeEffect.None)
              .padding({ left: 20, right: 20 })
              .cachedCount(3)
            }

            if (this.loadingMore) {
              ListItem() {
                Row({ space: 8 }) {
                  CommonLoading({ sizeValue: 18, loadColor: appState.accentColor })
                  Text('加载中…')
                    .fontSize(13)
                    .fontColor($r('sys.color.font_secondary'))
                }
                .width('100%')
                .height(48)
                .justifyContent(FlexAlign.Center)
              }
            } else if (!this.hasMore) {
              ListItem() {
                Row({ space: 10 }) {
                  Divider()
                    .strokeWidth(0.5)
                    .color($r('sys.color.comp_divider'))
                    .layoutWeight(1)
                  Text('好故事，未完待续')
                    .fontSize(11)
                    .fontColor($r('sys.color.font_tertiary'))
                  Divider()
                    .strokeWidth(0.5)
                    .color($r('sys.color.comp_divider'))
                    .layoutWeight(1)
                }
                .width('100%')
                .padding({ left: 20, right: 20, top: 14, bottom: 14 })
                .alignItems(VerticalAlign.Center)
              }
            }
          }
        }
        .width('100%')
        .height('100%')
        .scrollBar(BarState.Off)
        .contentStartOffset(appState.topRect + FQ_HOME_TOP_INSET)
        .contentEndOffset(appState.bottomRect + 60)
        .onDidScroll((scrollOffset: number, scrollState: ScrollState): void => {
          if (!fqIsMainTabActive(0)) {
            return;
          }
          this.updateSearchBarHidden();
          // 加载更多上屏/布局重排期间不喂偏移，避免列表追加触发的回弹误展开底栏
          if (!this.loadingMore) {
            fqDockAutoHide.onVerticalOffset(this.scroller.currentOffset()?.yOffset ?? 0, this.scroller.isAtEnd());
          }
        })
        .onReachEnd(() => {
          fqDockAutoHide.suppressExpand(800);
          this.loadMore();
        })
        if (this.refreshing) {
          RefreshOverlay()
        }
      }
      .width('100%')
      .height('100%')
    }
  }

  /** 右上角刷新入口：展示全屏覆盖 loading 并按当前模式重载。 */
  private startRefresh(): void {
    if (this.loading || this.refreshing) {
      return;
    }
    this.refreshing = true;
    if (this.categoryIndex > 0 || this.isHgDiscovery()) {
      this.loadCategoryFirst();
    } else {
      this.loadFirst();
    }
  }

  /** 标题栏 bottomBuilder：搜索框（点击进搜索页，不可聚焦）。 */
  @Builder
  private SearchBar() {
    Column({ space: 10 }){
      CommonSearch({
        searchValue: '',
        placeholderValue: '搜索你想看的故事',
        isFocusable: false,
        click: (): void => {
          NavPathUtils.push(ROUTE_SEARCH);
        },
      }).height(30)
      this.ChannelStrip()
    }.padding({ left: 16, right: 16 })
  }

  /** fqapp 药丸频道条（随内容滚动，横向 List）。 */
  @Builder
  private ChannelStrip() {
    List({ space: 6 }) {
      ForEach(FQ_CHANNELS, (channel: FqChannelDef, index: number) => {
        ListItem() {
          Row({ space: 5 }) {
            SymbolGlyph(this.channelIcon(index))
              .fontSize(14)
              .fontColor([this.channelIconColor(index)])
            Text(channel.label)
              .fontSize(13)
              .fontWeight(this.channelIndex === index ? 700 : 500)
              .fontColor(this.channelIndex === index ? Color.White : $r('sys.color.font_primary'))
          }
          .height(38)
          .padding({ left: 14, right: 14 })
          .borderRadius(19)
          .backgroundColor(this.channelIndex === index ? appState.accentColor : Color.Transparent)
          .alignItems(VerticalAlign.Center)
          .onClick(() => this.selectChannel(index))
          .attributeModifier(this.channelIndex === index ? undefined : rowImmersiveModifier)
        }
      }, (channel: FqChannelDef): string => channel.label)
    }
    .listDirection(Axis.Horizontal)
    .scrollBar(BarState.Off)
    .edgeEffect(EdgeEffect.None)
    .width('100%')
    .height(85)
    .alignListItem(ListItemAlign.Center)
    .fadingEdge(true, { fadingEdgeLength: LengthMetrics.vp(30) })
  }

  /** 首屏加载占位。 */
  @Builder
  private FeedLoading() {
    ListItem() {
      Column({ space: 12 }) {
        CommonLoading({ sizeValue: 24, loadColor: appState.accentColor })
        Text('正在寻找好故事')
          .fontSize(13)
          .fontColor($r('sys.color.font_secondary'))
      }
      .width('100%')
      .borderRadius(24)
      .justifyContent(FlexAlign.Center)
    }.margin({ top: 10 })
  }

  /** 首屏失败占位。 */
  @Builder
  private FeedError() {
    ListItem() {
      Column({ space: 12 }) {
        Text('故事还在路上')
          .fontSize(22)
          .fontWeight(800)
          .fontColor($r('sys.color.font_primary'))
        Text(this.errorMsg)
          .fontSize(13)
          .fontColor($r('sys.color.font_tertiary'))
          .textAlign(TextAlign.Center)
          .padding({ left: 32, right: 32 })
        Button('重试')
          .backgroundColor(appState.accentColor)
          .onClick(() => this.retryLoadFirst())
      }
      .width('100%')
      .padding({ top: 48 })
      .alignItems(HorizontalAlign.Center)
    }
  }

  /** 首屏空态占位。 */
  @Builder
  private FeedEmpty() {
    ListItem() {
      Column({ space: 10 }) {
        Stack({ alignContent: Alignment.Center }) {
          Column()
            .width(64)
            .height(64)
            .borderRadius(32)
            .backgroundColor($r('sys.color.comp_background_tertiary'))
          SymbolGlyph($r('sys.symbol.compass'))
            .fontSize(32)
            .fontColor([appState.accentColor])
        }
        Text('暂无内容')
          .fontSize(16)
          .fontWeight(600)
          .fontColor($r('sys.color.font_primary'))
        Text('换个分类，或刷新发现新故事')
          .fontSize(12)
          .fontColor($r('sys.color.font_secondary'))
        Button('刷新推荐')
          .backgroundColor(Color.Transparent)
          .fontColor(appState.accentColor)
          .borderRadius(18)
          .border({ width: 1, color: appState.accentColor })
          .margin({ top: 6 })
          .onClick(() => this.retryLoadFirst())
      }
      .width('100%')
      .padding({ top: 40 })
      .alignItems(HorizontalAlign.Center)
    }
  }

  /** 网格行：整行渲染 3 列，不足 3 个时用空占位保持等宽。 */
  @Builder
  private GridSlot(row: FqMediaItem, i: number) {
    if (i < this.rowSource.totalCount()) {
      FqMediaCard({
        item: row,
        onItemClick: (clicked: FqMediaItem): void => {
          this.openDetail(clicked);
        },
      })
        .layoutWeight(1)
    } else {
      Column()
        .layoutWeight(1)
    }
  }

  private channelIcon(index: number): Resource {
    if (index === 0) {
      return $r('sys.symbol.wand_and_stars');
    }
    if (index === 1) {
      return $r('sys.symbol.book');
    }
    if (index === 2) {
      return $r('sys.symbol.video');
    }
    if (index === 3) {
      return $r('sys.symbol.film');
    }
    if (index === 4) {
      return $r('sys.symbol.picture');
    }
    return $r('sys.symbol.headphones');
  }

  private channelIconColor(index: number): ResourceColor {
    return this.channelIndex === index ? Color.White : $r('sys.color.icon_tertiary');
  }

  private caption(): string {
    return FQ_CAPTIONS[this.channelIndex];
  }

  /** 分区头副标题。 */
  private sectionSubtitle(): string {
    const channel: FqChannelDef = FQ_CHANNELS[this.channelIndex];
    return `值得一看的${channel.label}`;
  }

  /** 标题栏副标题：分类态显示「当前分类：源名 － 词」（词缺省显示源/一级）。 */
  private titleSubTitle(): ResourceStr | undefined {
    if (this.categoryIndex <= 0) {
      return this.isHgDiscovery() ? `当前分类：${this.hgSourceLabel()}` : undefined;
    }
    const word: string = this.currentCategoryWord();
    if (word.length === 0) {
      return undefined;
    }
    if (this.isHgDiscovery()) {
      return `当前分类：${this.hgSourceLabel()} － ${word}`;
    }
    return `当前分类：${this.novelLevel1().label} － ${word}`;
  }

  /** 失败/空态重试：按当前模式分派首屏加载。 */
  private retryLoadFirst(): void {
    if (this.categoryIndex > 0 || this.isHgDiscovery()) {
      this.loadCategoryFirst();
    } else {
      this.loadFirst();
    }
  }

  private rowKey(row: FqMediaItem, index: number): string {
    return `${index}:${row.kind}:${row.id}`;
  }

  private selectChannel(index: number): void {
    if (this.channelIndex === index && this.categoryIndex === 0) {
      return;
    }
    this.loadToken += 1;
    this.channelIndex = index;
    this.categoryIndex = 0;
    this.categorySource = 1;
    this.groupIndex = 0;
    this.novelL1 = 0;
    FqHomeCache.saveChannelIndex(index);
    this.activateDefaultFeed();
  }

  /** 当前分类是否走果子源 landpage 维度分类（短剧/漫剧选了果子源）。 */
  private isHgDiscovery(): boolean {
    return this.categorySource === 0 && (this.channelIndex === 2 || this.channelIndex === 3);
  }

  /** 短剧/漫剧 → landpage genre。 */
  private hgGenre(): string {
    return this.channelIndex === 3 ? 'comic_series' : 'short_play';
  }

  /** 分类态标题栏内容源名（果子源 = landpage 面板树；默认源 = 番茄词表搜索）。 */
  private hgSourceLabel(): string {
    return this.isHgDiscovery() ? '果子源' : '默认源';
  }

  /** 当前频道分类树（短剧/漫剧果子源 = landpage 面板树，其余静态树）。 */
  private channelTree(): FqCategoryLevel1[] {
    if (this.isHgDiscovery()) {
      const live: FqCategoryLevel1[] = fqHgPanelTree(this.hgGenre());
      if (live.length > 0) {
        return live;
      }
    }
    if (this.channelIndex > 0 && this.channelIndex < FQ_CHANNEL_TREES.length) {
      return FQ_CHANNEL_TREES[this.channelIndex];
    }
    return FQ_CHANNEL_TREES[0];
  }

  /** 分类树当前一级（越界回退首项）。 */
  private novelLevel1(): FqCategoryLevel1 {
    const tree: FqCategoryLevel1[] = this.channelTree();
    if (this.novelL1 >= 0 && this.novelL1 < tree.length) {
      return tree[this.novelL1];
    }
    return tree[0];
  }

  /** 当前分类词（categoryIndex 1 基；无分类/越界回退空串）。 */
  private currentCategoryWord(): string {
    if (this.categoryIndex <= 0) {
      return '';
    }
    const groups: FqCategoryGroup[] = this.novelLevel1().groups;
    if (this.groupIndex >= 0 && this.groupIndex < groups.length) {
      const categories: string[] = groups[this.groupIndex].categories;
      if (this.categoryIndex <= categories.length) {
        return categories[this.categoryIndex - 1];
      }
    }
    return '';
  }

  /** 分类词搜索源：短剧/漫剧果子源走 landpage 维度分类（服务端过滤，无
   *  tagFilter）；其余按频道映射类目（推荐 = 页码搜索不限类目；小说 = book
   *  页码；短剧/漫剧默认源 = 番茄 t11 游标搜索；漫画/听书 = v1 游标搜索，
   *  t 值与频道 feed 兜底一致）。 */
  private buildCategorySources(category: string): FqHomeSource[] {
    if (this.isHgDiscovery()) {
      return [FqHomeSource.hongguoDiscovery(this.hgGenre(), this.hgDimsQuery(category),
        this.channelIndex === 3 ? 'manju' : 'video')];
    }
    if (this.channelIndex === 1) {
      return [FqHomeSource.pagedSearch(category, 'book')];
    }
    if (this.channelIndex === 2) {
      return [FqHomeSource.search(category, 11, 'video', 30)];
    }
    if (this.channelIndex === 3) {
      return [FqHomeSource.search(category, 11, 'manju', 30)];
    }
    if (this.channelIndex === 4) {
      return [FqHomeSource.search(category, 8, 'manga', 30)];
    }
    if (this.channelIndex === 5) {
      return [FqHomeSource.search(category, 2, 'audio', 30)];
    }
    return [FqHomeSource.pagedSearch(category, '')];
  }

  /** 果子源维度参数串（gender 恒有；选中词按组映射 landpage 维度词 id）。 */
  private hgDimsQuery(word: string): string {
    const parts: string[] = [`gender=${fqHgGenderId(this.novelL1)}`];
    if (word.length > 0) {
      const genre: string = this.hgGenre();
      const params: string[] = fqHgGroupParams(genre);
      if (this.groupIndex >= 0 && this.groupIndex < params.length) {
        const id: string = fqHgWordId(genre, this.groupIndex, word);
        if (id.length > 0) {
          parts.push(`${params[this.groupIndex]}=${encodeURIComponent(id)}`);
        }
      }
    }
    return parts.join('&');
  }

  /** 打开「分类」弹窗（右上角分类按钮）：当前类目/一级/组/词/源传入，选词回本页。 */
  private openCategoryDialog(): void {
    DialogManager.ShowHomeCategory(this.channelIndex, this.novelL1, this.groupIndex, this.categoryIndex,
      this.categorySource, (channel: number, l1: number, group: number, word: number,
        source: number): void => {
        this.applyCategoryPick(channel, l1, group, word, source);
      });
  }

  /** 分类弹窗选词回调：channel/source 可与当前不同（弹窗内切了类目 Select/
   *  内容源），先同步频道条/源再进分类流；word 1 基（0 = 全部）。 */
  private applyCategoryPick(channel: number, l1: number, group: number, word: number,
    source: number): void {
    if (channel === this.channelIndex && this.categorySource === source && this.novelL1 === l1
      && this.groupIndex === group && this.categoryIndex === word) {
      return;
    }
    if (channel !== this.channelIndex) {
      this.loadToken += 1;
      this.channelIndex = channel;
      FqHomeCache.saveChannelIndex(channel);
    }
    this.categorySource = source;
    this.novelL1 = l1;
    this.groupIndex = group;
    this.enterCategory(word);
  }

  /** 推荐账号生效模式变化检测（@Monitor 与 activateDefaultFeed 兜底共用）：
   *  变化时丢弃短剧/漫剧频道缓存（源随账号切换）；返回是否发生变化。 */
  private refreshAccountMode(): boolean {
    const context = appState.abilityContext;
    const mode: string = context !== null ? fqPersonalRecommendMode(context) : 'off';
    if (mode === this.accountMode) {
      return false;
    }
    this.accountMode = mode;
    this.channelFeeds[2] = null;
    this.channelFeeds[3] = null;
    return true;
  }

  /** 「账号个性化推荐」开关/推荐账号变化：默认流短剧/漫剧频道源随账号切换，直接重载。 */
  @Monitor('appStateUse.personalRecommend', 'appStateUse.personalRecommendAccount')
  onPersonalRecommendChange(): void {
    if (!this.refreshAccountMode()) {
      return;
    }
    if (this.categoryIndex === 0 && !this.isHgDiscovery()
      && (this.channelIndex === 2 || this.channelIndex === 3)) {
      this.loadFirst();
    }
  }

  /** 激活当前频道默认推荐流：内存缓存 → 磁盘持久化 → 网络重载。 */
  private activateDefaultFeed(): void {
    const accountChanged: boolean = this.refreshAccountMode();
    const index: number = this.channelIndex;
    this.loading = false;
    this.loadingMore = false;
    this.refreshing = false;
    const cached: FqHomeFeed | null = this.channelFeeds[index];
    if (!accountChanged && cached !== null && cached.totalCount() > 0) {
      this.feed = cached;
      this.errorMsg = '';
      this.applyFeed();
      this.maybeAutoLoadMore(this.loadToken);
      this.scroller.scrollEdge(Edge.Top);
      this.searchBarHidden = false;
      return;
    }
    // 本次会话未访问过：回退磁盘持久化列表（触底续拉/手动刷新拉新）。
    // 账号模式刚变化时跳过缓存（旧源内容），直接按新源网络重载。
    const diskItems: FqMediaItem[] = FqHomeCache.loadFeedItems(index);
    if (!accountChanged && diskItems.length > 0) {
      const diskFeed: FqHomeFeed = new FqHomeFeed(FQ_CHANNELS[index].buildSources());
      diskFeed.continueFrom(diskItems);
      this.channelFeeds[index] = diskFeed;
      this.feed = diskFeed;
      this.errorMsg = '';
      this.applyFeed();
      this.maybeAutoLoadMore(this.loadToken);
      this.scroller.scrollEdge(Edge.Top);
      this.searchBarHidden = false;
      return;
    }
    this.feed = new FqHomeFeed([]);
    this.spotlightItems = [];
    this.rowSource.setItems([]);
    this.itemCount = 0;
    this.errorMsg = '';
    this.hasMore = false;
    this.scroller.scrollEdge(Edge.Top);
    this.searchBarHidden = false;
    this.loadFirst();
  }

  /** 切换分类展示：0 = 频道默认推荐流（果子源 0 = landpage 基础流：
   *  genre+gender 无词）；>0 = 当前组第 index 个分类词（跨组强制重载）。 */
  private enterCategory(index: number): void {
    this.loadToken += 1;
    this.categoryIndex = index;
    if (index === 0 && !this.isHgDiscovery()) {
      this.activateDefaultFeed();
      return;
    }
    // 分类搜索流：清空展示后加载；不写内存/磁盘频道缓存。
    this.loading = false;
    this.loadingMore = false;
    this.refreshing = false;
    this.feed = new FqHomeFeed([]);
    this.spotlightItems = [];
    this.rowSource.setItems([]);
    this.itemCount = 0;
    this.errorMsg = '';
    this.hasMore = false;
    this.scroller.scrollEdge(Edge.Top);
    this.searchBarHidden = false;
    this.loadCategoryFirst();
  }

  /** 分类流首屏：短剧/漫剧果子源走 landpage 维度分类（服务端过滤，无
   *  tagFilter）；其余分类关键词直搜 + 客户端 tagFilter。不写 channelFeeds
   *  与磁盘缓存。 */
  private async loadCategoryFirst(): Promise<void> {
    const token: number = ++this.loadToken;
    this.autoMoreScheduled = false;
    const category: string = this.currentCategoryWord();
    const discovery: boolean = this.isHgDiscovery();
    if (category.length === 0 && !discovery) {
      // 词越界（树被换/组错位）：回退频道默认推荐流，避免 refreshing 卡死。
      this.categoryIndex = 0;
      this.activateDefaultFeed();
      return;
    }
    this.loading = true;
    this.loadingMore = false;
    this.errorMsg = '';
    // 果子源：服务端已按维度精确过滤，feed 不带分类词过滤；
    // 其余频道：feed 携带分类词做客户端过滤（fqapp SearchFilters.tag）：
    // 分类标签命中才保留，滤掉标题/简介模糊搜索带进来的噪声。
    this.feed = new FqHomeFeed(this.buildCategorySources(category), discovery ? '' : category);
    try {
      await FqBackend.get().start(getContext(this));
      await this.feed.loadFirst();
      if (token !== this.loadToken) {
        return;
      }
      this.errorMsg = '';
      this.applyFeed();
      this.maybeAutoLoadMore(token);
    } catch (error) {
      if (token !== this.loadToken) {
        return;
      }
      FqLog.w('home', `分类「${category.length > 0 ? category : this.hgSourceLabel()}」加载失败: ${fqErrorMessage(error)}`);
      this.errorMsg = fqErrorMessage(error);
    } finally {
      if (token === this.loadToken) {
        this.loading = false;
        // 自动补拉已排程时保持加载条常亮（finally→回调同帧衔接，不闪烁）。
        if (!this.autoMoreScheduled) {
          this.loadingMore = false;
        }
        this.refreshing = false;
      }
    }
  }

  /** 滚动时同步搜索条隐藏状态：完全收起后在标题栏菜单透出搜索入口。 */
  private updateSearchBarHidden(): void {
    const hidden: boolean = (this.scroller.currentOffset()?.yOffset ?? 0) > FQ_SEARCH_HIDE_OFFSET;
    if (hidden !== this.searchBarHidden) {
      this.searchBarHidden = hidden;
    }
  }

  private openDetail(item: FqMediaItem): void {
    fqPushBookOrDetail(item.id, item.kind, item.title, item.cover);
  }

  private applyFeed(): void {
    const items: FqMediaItem[] = this.feed.items();
    // 焦点前 3 条内容未变不重赋值，避免补拉循环里 Swiper 反复重建闪烁。
    const spot: FqMediaItem[] = items.slice(0, 3);
    if (!this.sameSpotlight(spot)) {
      this.spotlightItems = spot;
      this.upgradeSpotlightCovers();
    }
    this.rowSource.setItems(items);
    this.itemCount = this.feed.totalCount();
    this.hasMore = this.feed.hasMore;
  }

  /** 焦点条目引用级比较（feed 仅追加，条目不可变，引用相同即内容相同）。 */
  private sameSpotlight(next: FqMediaItem[]): boolean {
    if (this.spotlightItems.length !== next.length) {
      return false;
    }
    for (let i: number = 0; i < next.length; i++) {
      if (this.spotlightItems[i] !== next[i]) {
        return false;
      }
    }
    return true;
  }

  /** 今日焦点封面高清化：feed 封面仅 240/400px，/api/detail 回 1080px 大图
   *  （detail_page_thumb_url，实测书/漫/漫剧一致）；先查详情页磁盘缓存，
   *  miss 再后台拉详情，成功替换焦点条目封面（失败/为空保持原封面）。
   *  仅焦点前 3 条、每 kind:id 会话内只试一次，不影响推荐流。 */
  private upgradeSpotlightCovers(): void {
    for (const item of this.spotlightItems) {
      const key: string = `${item.kind}:${item.id}`;
      if (this.spotlightCoverTried.has(key)) {
        continue;
      }
      this.spotlightCoverTried.add(key);
      const cached = fqDetailCacheGet(item.kind, item.id);
      if (cached !== null && cached.detail.cover.length > 0) {
        this.swapSpotlightCover(item, cached.detail.cover);
        continue;
      }
      FqBackend.get().start(getContext(this))
        .then((): Promise<FqBookDetail> => FqBackend.get().bookDetail(item.id, fqKindToTab(item.kind)))
        .then((detail: FqBookDetail): void => {
          if (detail.cover.length > 0) {
            this.swapSpotlightCover(item, detail.cover);
          }
        })
        .catch((_error: BusinessError): void => {
          // 后端未起 / 拉取失败保持原封面
        });
    }
  }

  /** 替换焦点条目封面（在榜条目重建数组触发刷新；封面相同则不动）。 */
  private swapSpotlightCover(target: FqMediaItem, cover: string): void {
    let changed: boolean = false;
    const next: FqMediaItem[] = [];
    for (const item of this.spotlightItems) {
      if (item.kind === target.kind && item.id === target.id) {
        if (item.cover !== cover) {
          changed = true;
          next.push(item.withCover(cover));
        } else {
          next.push(item);
        }
      } else {
        next.push(item);
      }
    }
    if (changed) {
      this.spotlightItems = next;
    }
  }

  /** 网格仍无行（全量条目 ≤ 焦点位 3 条，或被分类词整页滤空）且仍有游标时
   *  自动补拉下一页：分类过滤后首屏常只剩焦点几张卡，需主动补出至少一排
   *  结果。补拉链期间 loadingMore 保持常亮（autoMoreScheduled），不闪烁。 */
  private maybeAutoLoadMore(token: number): void {
    if (this.autoMoreScheduled || this.feed.totalCount() > 3 || !this.feed.hasMore) {
      return;
    }
    this.autoMoreScheduled = true;
    setTimeout((): void => {
      this.autoMoreScheduled = false;
      if (token !== this.loadToken) {
        return;
      }
      // 与 loadMore 开头的置位同帧执行，加载条不闪断。
      this.loadingMore = false;
      this.loadMore();
    }, 500);
  }

  private async loadFirst(): Promise<void> {
    const token: number = ++this.loadToken;
    this.autoMoreScheduled = false;
    const channel: number = this.channelIndex;
    this.loading = true;
    this.loadingMore = false;
    this.errorMsg = '';
    this.feed = new FqHomeFeed(FQ_CHANNELS[channel].buildSources());
    try {
      await FqBackend.get().start(getContext(this));
      await this.feed.loadFirst();
      if (token !== this.loadToken) {
        return;
      }
      this.errorMsg = '';
      this.channelFeeds[channel] = this.feed;
      FqHomeCache.saveFeedItems(channel, this.feed.items());
      this.applyFeed();
      this.maybeAutoLoadMore(token);
    } catch (error) {
      if (token !== this.loadToken) {
        return;
      }
      FqLog.w('home', `频道「${FQ_CHANNELS[channel].label}」加载失败: ${fqErrorMessage(error)}`);
      this.errorMsg = fqErrorMessage(error);
    } finally {
      if (token === this.loadToken) {
        this.loading = false;
        // 自动补拉已排程时保持加载条常亮（finally→回调同帧衔接，不闪烁）。
        if (!this.autoMoreScheduled) {
          this.loadingMore = false;
        }
        this.refreshing = false;
      }
    }
  }

  private async loadMore(): Promise<void> {
    if (this.loading || this.loadingMore || !this.hasMore) {
      return;
    }
    const token: number = ++this.loadToken;
    const channel: number = this.channelIndex;
    this.loadingMore = true;
    fqDockAutoHide.suppressExpand();
    fqDockAutoHide.holdExpand();
    try {
      // 冷启动缓存态首次触底时 loadFirst 未跑过，需先确保后端就绪。
      await FqBackend.get().start(getContext(this));
      let added: number = await this.feed.loadMore();
      if (token !== this.loadToken) {
        return;
      }
      this.applyFeed();
      if (added > 0 && this.categoryIndex === 0 && !this.isHgDiscovery()) {
        FqHomeCache.saveFeedItems(channel, this.feed.items());
      }
      // 整页被去重/分类词滤空且仍有源可拉：同一次调用内连续拉下一页
      //（单飞行程，加载条不反复开关）；连拉若干页仍空则交给
      // maybeAutoLoadMore 按 500ms 节奏续链或等下次触底。
    let scan: number = 0;
    // 漫画频道：上游对连续深页请求限流（101144），补拉改为节流+限次；
    // 其他频道维持原逻辑不受影响（2026-12-21）
    const mangaChannel: boolean = FQ_CHANNELS[channel].label === '漫画';
    const scanLimit: number = mangaChannel ? 4 : 8;
    while (added === 0 && this.feed.hasMore && token === this.loadToken && scan < scanLimit) {
      scan += 1;
      if (mangaChannel && scan > 1) {
        await new Promise<void>((resolve: () => void): void => {
          setTimeout(resolve, 700);
        });
        if (token !== this.loadToken) {
          return;
        }
      }
      if (mangaChannel) {
        try {
          added = await this.feed.loadMore();
        } catch (error) {
          FqLog.w('home', `漫画分页补拉失败（节流/风控）：${fqErrorMessage(error)}`);
          break;
        }
      } else {
        added = await this.feed.loadMore();
      }
      if (token !== this.loadToken) {
        return;
      }
      this.applyFeed();
      if (added > 0 && this.categoryIndex === 0 && !this.isHgDiscovery()) {
        FqHomeCache.saveFeedItems(channel, this.feed.items());
      }
    }
      this.maybeAutoLoadMore(token);
    } finally {
      if (token === this.loadToken && !this.autoMoreScheduled) {
        this.loadingMore = false;
      }
      fqDockAutoHide.releaseExpand();
      fqDockAutoHide.suppressExpand(400);
    }
  }
}
