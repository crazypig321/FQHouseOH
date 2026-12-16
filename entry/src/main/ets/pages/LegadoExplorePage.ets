/**
 * 发现 Tab 页（书源发现页签，设置「开启书源发现页签」后在首页与短剧之间挂载）：
 * - 右上角三按钮：分类（当前书源分类弹窗，分组头 tab + 词网格，「:」层级兜底）、搜索
 *   （当前书源搜书，书架式动画展开标题栏搜索行）、布局（结果网格/列表样式切换，toast 反馈）；
 * - 标题栏 bottomBuilder 插槽（TitleStrips）：搜索行（展开时）+ 筛选行（搜索页同款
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
 * - 书源管理页点击书源行（页签开启时）经 LegadoExploreTabParams 预选并切换到本页签；
 * - 点击书籍 → 统一详情页（书源链路，DetailNavParams.legado）。
 */

import { HdsNavigationMenuItemOptions } from '@kit.UIDesignKit';
import { CommonNav, titleBarOf } from '../view/CommonNav';
import { DetailNavParams, LegadoExploreTabParams, ROUTE_DETAIL } from '../model/FqNavModels';
import { EXPLORE_TAB_INDEX, fqPhysicalIndexOf } from '../model/FqTabsModels';
import { FqLegadoSearchBook, FqLegadoExploreKind } from '../model/FqLegadoModels';
import { fqLegadoSources, FqLegadoSourceEntry } from '../core/FqLegadoSources';
import { fqLegadoShelfId } from '../core/FqLegadoShelf';
import { feedColumns } from '../utils/BreakpointUtils';
import { FqBackend } from '../core/FqBackend';
import { fqStoreBus, FqStoreBus } from '../core/FqStoreBus';
import { FqMediaItem } from '../model/FqModels';
import { FqMediaCard } from '../view/FqMediaCard';
import { FqItemCard } from '../view/FqItemCard';
import { CommonLoading, CommonSearch } from '../view/CommonCom';
import { FqCacheEmptyView } from '../view/FqCacheCommon';
import { selectImmersiveModifier } from '../utils/ModifierUtils';
import { NavPathUtils } from '../utils/NavPathUtils';
import { DialogManager } from '../utils/DialogUtils';
import { appState, AppState } from '../entryability/AppState';

/** 标题栏高度。 */
const FQ_LEGADO_EXPLORE_TITLE_BAR: number = 56;
/** 标题栏搜索行高：CommonSearch 36 + 底部留白 10（与插槽声明高一致）。 */
const FQ_LEGADO_EXPLORE_SEARCH_ROW_HEIGHT: number = 46;
/** 标题栏筛选行高：Select 36 + 上留白 2 + 下留白 8（与 FilterBar 声明一致）。 */
const FQ_LEGADO_EXPLORE_FILTER_ROW_HEIGHT: number = 46;
/** 搜索行稳定焦点 id。 */
const LEGADO_EXPLORE_SEARCH_FOCUS_ID: string = 'legado_explore_search';
/** 完结状态筛选选项（对齐搜索页）。 */
const FQ_EXPLORE_STATUS_LABELS: string[] = ['默认', '未完结', '已完结'];
/** 评分筛选选项（对齐搜索页）。 */
const FQ_EXPLORE_SCORE_LABELS: string[] = ['默认', '高分排序', '8分以上', '9分以上'];
/** 高分排序链式拉取条数上限（防无限翻页，对齐搜索页）。 */
const FQ_EXPLORE_SCORE_SORT_MAX: number = 300;
/** 搜索展开/双击回顶保留平滑滚动的最大离顶距离（vp）：超过直达不动画
 *  （远距离平滑滚动逐行扫过中间结果卡片掉帧；仅近距离保留平滑）。 */
const FQ_EXPLORE_TOP_SMOOTH_MAX: number = 1200;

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
}

@ComponentV2
export struct LegadoExplorePage {
  /** 已启用书源（书源库过滤；store 版本变化时重载）。 */
  @Local sources: FqLegadoSourceEntry[] = [];
  /** 当前书源下标。 */
  @Local sourceIndex: number = 0;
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
  /** 搜索行是否展开（右上角搜索按钮切换）。 */
  @Local searchVisible: boolean = false;
  /** 搜索关键字（当前书源内搜索）。 */
  @Local searchKey: string = '';
  /** 已提交搜索（内容区展示搜索结果流）。 */
  @Local searched: boolean = false;
  @Local searching: boolean = false;
  /** 搜索结果全量（master，翻页累积；筛选/排序作用于它）。 */
  private searchBooks: FqLegadoSearchBook[] = [];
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
  /** 高分排序链式拉取进行中（防重入）。 */
  private scoreChainRunning: boolean = false;
  private scroller: Scroller = new Scroller();
  /** store 版本总线（书源库增删/启停实时刷新）。 */
  @Local storeBusUse: FqStoreBus = fqStoreBus;
  /** 全局状态引用（主 Tab 切换消费预选书源用）。 */
  @Local appStateUse: AppState = appState;

  aboutToAppear(): void {
    this.reloadSources();
    this.consumePending();
  }

  /** 书源库版本变化：重载书源列表，保持当前选中（被删/停用时重选，预选优先）。 */
  @Monitor('storeBusUse.legadoSourceVersion')
  onLegadoSourceVersionChange(): void {
    this.reloadSources();
    this.consumePending();
  }

  /** 主 Tab 切换到本页签：消费书源管理页带入的预选书源（页面已挂载场景）。 */
  @Monitor('appStateUse.currTabsIndex')
  onMainTabChange(): void {
    this.consumePending();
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
      scrollToTopYOffset: -this.titleExtraHeight(),
    }) {
      if (this.sources.length === 0) {
        FqCacheEmptyView({
          icon: $r('sys.symbol.rectangle_stack'),
          tint: '#FF3B82F6',
          title: '暂无可用书源',
          subtitle: '在「设置 → Legado 书源」导入并启用书源后，可在这里浏览发现页内容',
        })
      } else if (!this.kindsLoaded) {
        this.KindsLoadingView()
      } else if (firstLeafKindIndex(this.kinds) < 0) {
        this.NoKindsView()
      } else {
        this.ContentPane()
      }
    }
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
      if (this.sources.length > 1) {
        this.SourceSelect()
      }
      this.StatusFilterSelect()
      this.ScoreFilterSelect()
    }
    .width('100%')
    .padding({ left: 16, right: 16})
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
      SymbolGlyph($r('sys.symbol.chevron_down'))
        .fontSize(11)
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
    DialogManager.ShowExploreSourcePicker(this.sources, this.currentSourceUrl(),
      (sourceUrl: string): void => {
        const index: number = this.indexOfSourceUrl(sourceUrl);
        if (index >= 0) {
          this.selectSource(index);
        }
      });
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
    .justifyContent(FlexAlign.Center)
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
    .padding({ top: this.listTopInset() })
  }

  /** 发现结果滚动流（单一 List：LazyForEach 列表行 / lanes 网格 + 加载/空态 ListItem，
   *  触底翻页；空态时 lanes 收 1，防整宽空态被网格挤成单格）。 */
  @Builder
  private ExploreFlowList() {
    List({ space: this.listLayout ? 0 : 14, scroller: this.scroller }) {
      if (this.listLayout) {
        this.ExploreListItems()
      } else {
        this.ExploreGridItems()
      }
      if (this.exploring) {
        ListItem() {
          this.BusyRow('正在加载…')
        }
      } else if (this.resultCount === 0) {
        FqCacheEmptyView({
          icon: $r('sys.symbol.rectangle_stack'),
          tint: '#FF3B82F6',
          title: this.exploreEmptyTitle(),
          subtitle: this.exploreEmptySubtitle(),
          heightValue: 340,
        })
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
    .onReachEnd((): void => {
      this.loadMore();
    })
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
    .onReachEnd((): void => {
      this.loadMore();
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
        icon: $r('sys.symbol.magnifyingglass'),
        label: '搜索',
        action: (): void => {
          this.toggleSearch();
        },
      },
    });
    menus.push({
      content: {
        icon: $r('sys.symbol.square_grid_2x2'),
        label: '布局',
        action: (): void => {
          this.toggleLayout();
        },
      },
    });
    return menus;
  }

  /** 标题栏下方插槽：搜索行（展开时，仿搜索页置顶）+ 筛选行（分类就绪后）。 */
  @Builder
  private TitleStrips() {
    Column({space: 8}) {
      if (this.filterBarVisible()) {
        this.FilterBar()
      }
      if (this.searchVisible) {
        this.SearchRow()
      }
    }
    .width('100%')
  }

  /** 标题栏搜索行（CommonSearch，当前书源内搜索；书架式展开动画）。 */
  @Builder
  private SearchRow() {
    if (this.searchVisible) {
      CommonSearch({
        searchValue: this.searchKey,
        isDefaultFocus: true,
        placeholderValue: this.searchPlaceholder(),
        focusId: LEGADO_EXPLORE_SEARCH_FOCUS_ID,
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
        .height(36)
        .padding({ left: 16, right: 16 })
        .width('100%')
        .transition(TransitionEffect.move(TransitionEdge.TOP))
    }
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
        })
      }
    }, (book: FqLegadoSearchBook): string => `legado_item_${book.bookUrl}_${book.name}`)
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
        })
      }
    }, (book: FqLegadoSearchBook): string => `legado_card_${book.bookUrl}_${book.name}`)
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
    }, (book: FqLegadoSearchBook): string => `legado_search_item_${book.bookUrl}_${book.name}`)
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
        })
      }
    }, (book: FqLegadoSearchBook): string => `legado_search_card_${book.bookUrl}_${book.name}`)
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

  /** 筛选行是否展示：有可用书源且分类已就绪（有可加载分类）才出现（插槽高度随动）。 */
  private filterBarVisible(): boolean {
    return this.sources.length > 0 && this.kindsLoaded && firstLeafKindIndex(this.kinds) >= 0;
  }

  /** 标题栏 bottomBuilder 插槽高（与 TitleStrips 实际内容严格一致：筛选行 46 + 搜索行 46）。 */
  private titleExtraHeight(): number {
    let height: number = 0;
    if (this.filterBarVisible()) {
      height += FQ_LEGADO_EXPLORE_FILTER_ROW_HEIGHT;
    }
    if (this.searchVisible) {
      height += FQ_LEGADO_EXPLORE_SEARCH_ROW_HEIGHT;
    }
    return height;
  }

  /** 列表顶部避让（List contentStartOffset / 双击回顶负偏移用）：
   *  状态栏 + 标题栏 + bottomBuilder 插槽（筛选行/搜索行随展开计入）。 */
  private listTopInset(): number {
    return appState.topRect + FQ_LEGADO_EXPLORE_TITLE_BAR + this.titleExtraHeight();
  }

  /** 搜索框占位文案（当前书源名）。 */
  private searchPlaceholder(): string {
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
    this.searchData.reload(this.projectFiltered(this.searchBooks));
    this.searchCount = this.searchData.totalCount();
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
    // contentStartOffset 避让下「顶部」是负偏移（对齐 CommonNav 双击回顶写法）
    if (this.scroller.currentOffset().yOffset !== -this.listTopInset()) {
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
    return this.filtersActive() && this.exploreBooks.length > 0 ? '试试调整状态/评分筛选' : '';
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
          && this.searchBooks.length < FQ_EXPLORE_SCORE_SORT_MAX) {
          const before: number = this.searchBooks.length;
          await this.runSearch(this.searchPage + 1);
          if (this.searchBooks.length === before) {
            break;
          }
        }
      } else {
        while (this.scoreFilterIndex === 1 && this.exploreHasMore
          && this.exploreBooks.length < FQ_EXPLORE_SCORE_SORT_MAX) {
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
    const previousUrl: string = this.currentSourceUrl();
    this.sources = enabled;
    let nextIndex: number = previousUrl.length > 0 ? this.indexOfSourceUrl(previousUrl) : -1;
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
    if (enabled[nextIndex].sourceUrl !== previousUrl) {
      this.resetForSource();
      this.loadKinds();
    }
  }

  /** 当前书源地址。 */
  private currentSourceUrl(): string {
    const source: FqLegadoSourceEntry | null = this.currentSource();
    return source === null ? '' : source.sourceUrl;
  }

  /** 消费书源管理页带入的预选书源（仅本页签激活时生效）。 */
  private consumePending(): void {
    const pending: string = LegadoExploreTabParams.pendingSourceUrl;
    if (pending.length === 0) {
      return;
    }
    if (appState.currTabsIndex !== fqPhysicalIndexOf(EXPLORE_TAB_INDEX, appState.mineSettingsStyle)) {
      return;
    }
    LegadoExploreTabParams.pendingSourceUrl = '';
    const index: number = this.indexOfSourceUrl(pending);
    if (index < 0) {
      return;
    }
    if (index === this.sourceIndex) {
      return;
    }
    this.sourceIndex = index;
    this.resetForSource();
    this.loadKinds();
  }

  /** 切换书源（重置分类与结果，拉新分类）。 */
  private selectSource(index: number): void {
    if (index < 0 || index >= this.sources.length || index === this.sourceIndex) {
      return;
    }
    this.sourceIndex = index;
    this.resetForSource();
    this.loadKinds();
  }

  /** 切换分类（弹窗选词回调）：重置分页拉第一页（搜索态同步清回发现流）。 */
  private selectKind(index: number): void {
    if (index < 0 || index >= this.kinds.length || index === this.kindIndex) {
      return;
    }
    this.kindIndex = index;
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

  /** 右上角搜索按钮：书架式动画展开/收标题栏搜索行（收起时清搜索回发现流）。 */
  private toggleSearch(): void {
    this.getUIContext().animateTo({ duration: 250, curve: Curve.EaseInOut }, (): void => {
      this.searchVisible = !this.searchVisible;
    });
    if (!this.searchVisible) {
      this.clearSearch();
      return;
    }
    // 展开后请求焦点呼出软键盘（延时等待插槽挂载与展开过渡完成）
    const focusController = this.getUIContext().getFocusController();
    setTimeout((): void => {
      try {
        focusController.requestFocus(LEGADO_EXPLORE_SEARCH_FOCUS_ID);
      } catch (e) {
        // 组件未挂载时忽略
      }
    }, 320);
    if (this.scroller.currentOffset().yOffset !== -this.listTopInset()) {
      // 近距离平滑回滚，远距离直接跳（远距离平滑滚动逐行扫过中间结果卡片掉帧）
      const offset: OffsetResult = this.scroller.currentOffset();
      this.scroller.scrollTo({
        xOffset: 0,
        yOffset: -this.listTopInset(),
        animation: offset.yOffset + this.listTopInset() <= FQ_EXPLORE_TOP_SMOOTH_MAX
          ? { duration: 250, curve: Curve.EaseOut } : undefined,
      });
    }
  }

  /** 右上角布局按钮：结果网格/列表样式切换（HDS 菜单图标冻结，状态走 toast）。 */
  private toggleLayout(): void {
    this.listLayout = !this.listLayout;
    this.getUIContext().getPromptAction().showToast({
      message: this.listLayout ? '列表布局' : '网格布局',
      duration: 1000,
    });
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
    this.applySearchFilters();
    this.searchPage = 1;
    this.searchHasMore = false;
    // 在途搜索代数失效并复位标记：连发新词立即重搜，不被在途请求吞掉
    this.searchToken++;
    this.searching = false;
    this.runSearch(1);
  }

  /** 执行搜索请求（当前书源；token 防过期结果回填）。 */
  private async runSearch(page: number): Promise<void> {
    const source: FqLegadoSourceEntry | null = this.currentSource();
    if (source === null || this.searching) {
      return;
    }
    this.searching = true;
    const token: number = ++this.searchToken;
    try {
      await FqBackend.get().start(getContext(this));
      const books: FqLegadoSearchBook[] =
        await FqBackend.get().legadoSearch(source.sourceJson, this.searchKey, page);
      if (token !== this.searchToken) {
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
      this.applySearchFilters();
    } catch (error) {
      if (token === this.searchToken) {
        this.searchHasMore = false;
        this.getUIContext().getPromptAction().showToast({
          message: '搜索失败，请稍后重试',
          duration: 1800,
        });
      }
    } finally {
      if (token === this.searchToken) {
        this.searching = false;
      }
    }
    // 高分排序激活且还有下一页：自动链式拉完全部分页再全局排序（首搜/翻页后兜底触发）
    if (token === this.searchToken && this.scoreFilterIndex === 1 && this.searchHasMore
      && this.searchBooks.length < FQ_EXPLORE_SCORE_SORT_MAX) {
      this.loadAllForScoreSort();
    }
  }

  /** 拉取当前书源发现页分类（token 防过期回填；成功后自动加载首个分类）。 */
  private async loadKinds(): Promise<void> {
    const source: FqLegadoSourceEntry | null = this.currentSource();
    if (source === null || this.kindsLoading) {
      return;
    }
    this.kindsLoading = true;
    this.kindsLoaded = false;
    const token: number = ++this.kindsToken;
    try {
      await FqBackend.get().start(getContext(this));
      const kinds: FqLegadoExploreKind[] =
        await FqBackend.get().legadoExploreKinds(source.sourceJson);
      if (token !== this.kindsToken) {
        return;
      }
      this.kinds = kinds;
      this.kindsLoaded = true;
      // 跳过分组头/控件 kind，选中首个可加载分类（url 为空的 kind 是分组标题，不可请求）
      this.kindIndex = firstLeafKindIndex(kinds);
      if (this.kindIndex >= 0) {
        this.runExplore(1);
      }
    } catch (error) {
      if (token === this.kindsToken) {
        this.kindsLoaded = true;
        this.kinds = [];
        this.getUIContext().getPromptAction().showToast({
          message: '分类加载失败，请稍后重试',
          duration: 1800,
        });
      }
    } finally {
      if (token === this.kindsToken) {
        this.kindsLoading = false;
      }
    }
  }

  /** 执行发现页请求（token 防过期结果回填）。 */
  private async runExplore(page: number): Promise<void> {
    const source: FqLegadoSourceEntry | null = this.currentSource();
    const kind: FqLegadoExploreKind | null = this.currentKind();
    if (source === null || kind === null || this.exploring) {
      return;
    }
    this.exploring = true;
    const token: number = ++this.exploreToken;
    try {
      await FqBackend.get().start(getContext(this));
      const books: FqLegadoSearchBook[] =
        await FqBackend.get().legadoExplore(source.sourceJson, this.exploreRequestUrl(), page);
      if (token !== this.exploreToken) {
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
      this.applyExploreFilters();
    } catch (error) {
      if (token === this.exploreToken) {
        this.exploreHasMore = false;
        this.getUIContext().getPromptAction().showToast({
          message: '加载失败，请稍后重试',
          duration: 1800,
        });
      }
    } finally {
      if (token === this.exploreToken) {
        this.exploring = false;
      }
    }
    // 高分排序激活且还有下一页：自动链式拉完全部分页再全局排序（首拉/翻页后兜底触发）
    if (token === this.exploreToken && this.scoreFilterIndex === 1 && this.exploreHasMore
      && this.exploreBooks.length < FQ_EXPLORE_SCORE_SORT_MAX) {
      this.loadAllForScoreSort();
    }
  }

  /** 滚动触底加载下一页（搜索态翻搜索页，发现态翻发现页）。 */
  private loadMore(): void {
    if (this.searched) {
      if (this.searchHasMore && !this.searching) {
        this.runSearch(this.searchPage + 1);
      }
      return;
    }
    if (this.exploreHasMore && !this.exploring) {
      this.runExplore(this.explorePage + 1);
    }
  }

  /** 发现/搜索条目 → 卡片模型（badge=分类、ep=最新章节、score/creationStatus 供筛选与角标展示）。 */
  private mediaItemOf(book: FqLegadoSearchBook): FqMediaItem {
    return new FqMediaItem(
      book.bookUrl,
      book.name,
      book.coverUrl,
      book.author.length > 0 ? book.author : '佚名',
      book.kind,
      book.lastChapter,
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
    const sourceUrl: string = this.currentSourceUrl();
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
