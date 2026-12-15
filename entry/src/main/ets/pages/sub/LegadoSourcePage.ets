/**
 * Legado 单书源页（书源管理页点击书源进入）：
 * - 搜索 tab：CommonSearch 输入关键字 → 后端 legadoSearch，分页加载更多；
 * - 发现 tab：legadoExploreKinds 分类列表 → 点击分类 legadoExplore 分页浏览，
 *   顶部「‹ 返回分类」回到分类列表；
 * - 条目点击 → 统一详情页（书源链路，DetailNavParams.legado）。
 */

import { CommonNav } from '../../view/CommonNav';
import { DetailNavParams, FqTitleBarOptions, LegadoSourceNavParams,
  ROUTE_DETAIL } from '../../model/FqNavModels';
import { FqLegadoSearchBook, FqLegadoExploreKind } from '../../model/FqLegadoModels';
import { fqLegadoSources, FqLegadoSourceEntry } from '../../core/FqLegadoSources';
import { fqLegadoShelfId } from '../../core/FqLegadoShelf';
import { FqBackend } from '../../core/FqBackend';
import { NavPathUtils } from '../../utils/NavPathUtils';
import { CommonLoading, CommonSearch } from '../../view/CommonCom';
import { FqCacheEmptyView } from '../../view/FqCacheCommon';
import { appState } from '../../entryability/AppState';

/** 标题栏下方内容起始偏移（书源页含 tab 条 + 搜索框）。 */
const FQ_LEGADO_SOURCE_TOP_INSET: number = 56;
/** 搜索框稳定焦点 id。 */
const LEGADO_SOURCE_SEARCH_FOCUS_ID: string = 'legado_source_search';

@ComponentV2
export struct LegadoSourcePage {
  private scroller: Scroller = new Scroller();
  /** 书源上下文。 */
  @Local sourceName: string = '';
  @Local sourceUrl: string = '';
  private sourceJson: string = '';
  /** 0 搜索 / 1 发现。 */
  @Local activeTab: number = 0;
  // 搜索
  @Local searchKey: string = '';
  @Local searching: boolean = false;
  @Local searched: boolean = false;
  @Local searchResults: FqLegadoSearchBook[] = [];
  private searchPage: number = 1;
  private searchHasMore: boolean = false;
  private searchToken: number = 0;
  // 发现
  @Local kindsLoading: boolean = false;
  @Local kindsLoaded: boolean = false;
  @Local kinds: FqLegadoExploreKind[] = [];
  @Local activeKind: FqLegadoExploreKind | null = null;
  @Local exploreResults: FqLegadoSearchBook[] = [];
  @Local exploring: boolean = false;
  private explorePage: number = 1;
  private exploreHasMore: boolean = false;
  private exploreToken: number = 0;

  aboutToAppear(): void {
    this.sourceUrl = LegadoSourceNavParams.sourceUrl;
    this.sourceName = LegadoSourceNavParams.sourceName;
    LegadoSourceNavParams.sourceUrl = '';
    LegadoSourceNavParams.sourceName = '';
    const entry: FqLegadoSourceEntry | null = fqLegadoSources().bySourceUrl(this.sourceUrl);
    if (entry === null) {
      this.getUIContext().getPromptAction().showToast({ message: '书源不存在或已删除', duration: 1500 });
      NavPathUtils.pop();
      return;
    }
    this.sourceJson = entry.sourceJson;
    this.sourceName = entry.name;
  }

  build() {
    CommonNav({
      titleBarOp: FqTitleBarOptions(this.sourceName.length > 0 ? this.sourceName : '书源', false),
      scroller: this.scroller,
    }) {
      List({ space: 0 }) {
        ListItem() {
          this.TabControl()
        }
        if (this.activeTab === 0) {
          ListItem() {
            this.SearchPanel()
          }
          ForEach(this.searchResults, (book: FqLegadoSearchBook) => {
            ListItem() {
              this.BookRow(book)
            }
          }, (book: FqLegadoSearchBook) => `legado_search_${book.bookUrl}_${this.activeTab}`)
          if (this.searching) {
            ListItem() {
              this.BusyRow('正在搜索…')
            }
          } else if (this.searched && this.searchResults.length === 0) {
            ListItem() {
              FqCacheEmptyView({
                icon: $r('sys.symbol.magnifyingglass'),
                tint: '#FF3B82F6',
                title: '没有找到相关书籍',
                subtitle: '换个关键字试试',
              })
            }
          }
        } else {
          if (this.activeKind === null) {
            if (this.kindsLoading) {
              ListItem() {
                this.BusyRow('正在加载分类…')
              }
            } else if (this.kindsLoaded && this.kinds.length === 0) {
              ListItem() {
                FqCacheEmptyView({
                  icon: $r('sys.symbol.rectangle_stack'),
                  tint: '#FF3B82F6',
                  title: '该书源未配置发现页',
                  subtitle: '可在「搜索」页签直接搜索书籍',
                })
              }
            } else {
              ForEach(this.kinds, (kind: FqLegadoExploreKind) => {
                ListItem() {
                  this.KindRow(kind)
                }
              }, (kind: FqLegadoExploreKind) => `legado_kind_${kind.title}_${kind.url}`)
            }
          } else {
            ListItem() {
              this.ExploreHeader()
            }
            ForEach(this.exploreResults, (book: FqLegadoSearchBook) => {
              ListItem() {
                this.BookRow(book)
              }
            }, (book: FqLegadoSearchBook) => `legado_explore_${book.bookUrl}`)
            if (this.exploring) {
              ListItem() {
                this.BusyRow('正在加载…')
              }
            } else if (this.exploreResults.length === 0) {
              ListItem() {
                FqCacheEmptyView({
                  icon: $r('sys.symbol.rectangle_stack'),
                  tint: '#FF3B82F6',
                  title: '该分类暂无内容',
                  subtitle: '',
                })
              }
            }
          }
        }
      }
      .width('100%')
      .height('100%')
      .padding({ left: 16, right: 16 })
      .scrollBar(BarState.Off)
      .edgeEffect(EdgeEffect.Spring)
      .contentStartOffset(appState.topRect + FQ_LEGADO_SOURCE_TOP_INSET)
      .contentEndOffset(appState.bottomRect + 24)
      .onReachEnd((): void => {
        this.loadMore();
      })
    }
  }

  /** 搜索/发现页签条。 */
  @Builder
  private TabControl() {
    Row({ space: 10 }) {
      this.TabPill('搜索', 0)
      this.TabPill('发现', 1)
    }
    .width('100%')
    .padding({ top: 8, bottom: 10 })
  }

  @Builder
  private TabPill(label: string, index: number) {
    Text(label)
      .fontSize(13)
      .fontWeight(this.activeTab === index ? FontWeight.Bold : FontWeight.Normal)
      .fontColor(this.activeTab === index ? Color.White : $r('sys.color.font_secondary'))
      .backgroundColor(this.activeTab === index ? appState.accentColor : Color.Transparent)
      .padding({ left: 16, right: 16, top: 6, bottom: 6 })
      .borderRadius(14)
      .onClick((): void => {
        this.switchTab(index);
      })
  }

  /** 搜索框 + 热度说明区。 */
  @Builder
  private SearchPanel() {
    Column() {
      CommonSearch({
        focusId: LEGADO_SOURCE_SEARCH_FOCUS_ID,
        placeholderValue: `在「${this.sourceName}」中搜索`,
        submit: (content: string, _event: SubmitEvent): void => {
          this.startSearch(content);
        },
        change: (value: string): void => {
          this.searchKey = value;
        },
        click: (): void => {
        },
        didDelete: (): void => {
          this.searchKey = '';
        },
      })
    }
    .width('100%')
    .padding({ bottom: 8 })
  }

  /** 发现分类行。 */
  @Builder
  private KindRow(kind: FqLegadoExploreKind) {
    Row({ space: 10 }) {
      SymbolGlyph($r('sys.symbol.rectangle_stack'))
        .fontSize(18)
        .fontColor([appState.accentColor])
      Text(kind.title)
        .fontSize(14.5)
        .fontColor($r('sys.color.font_primary'))
        .layoutWeight(1)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
      SymbolGlyph($r('sys.symbol.chevron_right'))
        .fontSize(13)
        .fontColor([$r('sys.color.font_tertiary')])
    }
    .width('100%')
    .padding({ left: 14, right: 14, top: 13, bottom: 13 })
    .borderRadius(14)
    .backgroundColor($r('sys.color.comp_background_list_card'))
    .margin({ top: 8 })
    .onClick((): void => {
      this.openKind(kind);
    })
  }

  /** 发现分类浏览头部：「‹ 返回分类」+ 分类标题。 */
  @Builder
  private ExploreHeader() {
    Row({ space: 10 }) {
      SymbolGlyph($r('sys.symbol.chevron_left'))
        .fontSize(15)
        .fontColor([appState.accentColor])
      Text(this.activeKind !== null ? this.activeKind.title : '')
        .fontSize(14)
        .fontWeight(FontWeight.Medium)
        .fontColor(appState.accentColor)
        .layoutWeight(1)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
    }
    .width('100%')
    .padding({ top: 8, bottom: 6 })
    .onClick((): void => {
      this.backToKinds();
    })
  }

  /** 搜索结果/发现条目行：封面 + 书名/作者/简介/分类。 */
  @Builder
  private BookRow(book: FqLegadoSearchBook) {
    Row({ space: 12 }) {
      if (book.coverUrl.length > 0) {
        Image(book.coverUrl)
          .draggable(false)
          .autoResize(true)
          .width(64)
          .height(88)
          .borderRadius(8)
          .backgroundColor($r('sys.color.comp_background_tertiary'))
          .alt($r('sys.symbol.book'))
      } else {
        Stack() {
          SymbolGlyph($r('sys.symbol.book'))
            .fontSize(24)
            .fontColor([$r('sys.color.font_tertiary')])
        }
        .width(64)
        .height(88)
        .borderRadius(8)
        .backgroundColor($r('sys.color.comp_background_tertiary'))
      }

      Column({ space: 4 }) {
        Text(book.name)
          .fontSize(15)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('sys.color.font_primary'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Text(book.author.length > 0 ? book.author : '佚名')
          .fontSize(12)
          .fontColor($r('sys.color.font_secondary'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Text(this.bookMeta(book))
          .fontSize(11)
          .fontColor($r('sys.color.font_tertiary'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        if (book.intro.length > 0) {
          Text(book.intro)
            .fontSize(11.5)
            .fontColor($r('sys.color.font_secondary'))
            .maxLines(2)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)
    }
    .width('100%')
    .alignItems(VerticalAlign.Top)
    .padding({ left: 12, right: 12, top: 10, bottom: 10 })
    .borderRadius(14)
    .backgroundColor($r('sys.color.comp_background_list_card'))
    .margin({ top: 8 })
    .onClick((): void => {
      this.openBook(book);
    })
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

  /** 条目副信息（分类 · 最新章节）。 */
  private bookMeta(book: FqLegadoSearchBook): string {
    const parts: string[] = [];
    if (book.kind.length > 0) {
      parts.push(book.kind);
    }
    if (book.lastChapter.length > 0) {
      parts.push(book.lastChapter);
    }
    return parts.join(' · ');
  }

  /** 切换页签（发现首次进入拉分类）。 */
  private switchTab(index: number): void {
    if (this.activeTab === index) {
      return;
    }
    this.activeTab = index;
    if (index === 1 && !this.kindsLoaded && !this.kindsLoading) {
      this.loadKinds();
    }
  }

  /** 发起搜索（页码重置为 1）。 */
  private startSearch(key: string): void {
    const keyword: string = key.trim();
    if (keyword.length === 0) {
      this.getUIContext().getPromptAction().showToast({ message: '请输入搜索关键字', duration: 1200 });
      return;
    }
    this.searchKey = keyword;
    this.searchPage = 1;
    this.searchHasMore = false;
    this.searchResults = [];
    this.searched = true;
    this.runSearch(this.searchPage);
  }

  /** 执行搜索请求（token 防过期结果回填）。 */
  private async runSearch(page: number): Promise<void> {
    if (this.searching || this.sourceJson.length === 0) {
      return;
    }
    this.searching = true;
    const token: number = ++this.searchToken;
    try {
      await FqBackend.get().start(getContext(this));
      const books: FqLegadoSearchBook[] =
        await FqBackend.get().legadoSearch(this.sourceJson, this.searchKey, page);
      if (token !== this.searchToken) {
        return;
      }
      this.searchResults = page === 1 ? books : this.searchResults.concat(books);
      this.searchHasMore = books.length > 0;
      this.searchPage = page;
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
  }

  /** 拉取发现页分类。 */
  private async loadKinds(): Promise<void> {
    if (this.kindsLoading || this.sourceJson.length === 0) {
      return;
    }
    this.kindsLoading = true;
    try {
      await FqBackend.get().start(getContext(this));
      this.kinds = await FqBackend.get().legadoExploreKinds(this.sourceJson);
      this.kindsLoaded = true;
    } catch (error) {
      this.getUIContext().getPromptAction().showToast({
        message: '分类加载失败，请稍后重试',
        duration: 1800,
      });
    } finally {
      this.kindsLoading = false;
    }
  }

  /** 打开发现分类（重置分页拉第一页）。 */
  private openKind(kind: FqLegadoExploreKind): void {
    this.activeKind = kind;
    this.explorePage = 1;
    this.exploreHasMore = false;
    this.exploreResults = [];
    this.runExplore(1);
  }

  /** 返回发现分类列表。 */
  private backToKinds(): void {
    this.activeKind = null;
    this.exploreResults = [];
    this.exploreToken++;
  }

  /** 执行发现页请求（token 防过期结果回填）。 */
  private async runExplore(page: number): Promise<void> {
    const kind: FqLegadoExploreKind | null = this.activeKind;
    if (this.exploring || kind === null || this.sourceJson.length === 0) {
      return;
    }
    this.exploring = true;
    const token: number = ++this.exploreToken;
    try {
      await FqBackend.get().start(getContext(this));
      const books: FqLegadoSearchBook[] =
        await FqBackend.get().legadoExplore(this.sourceJson, kind.url, page);
      if (token !== this.exploreToken) {
        return;
      }
      this.exploreResults = page === 1 ? books : this.exploreResults.concat(books);
      this.exploreHasMore = books.length > 0;
      this.explorePage = page;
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
  }

  /** 滚动触底加载下一页。 */
  private loadMore(): void {
    if (this.activeTab === 0) {
      if (this.searched && this.searchHasMore && !this.searching) {
        this.runSearch(this.searchPage + 1);
      }
      return;
    }
    if (this.activeKind !== null && this.exploreHasMore && !this.exploring) {
      this.runExplore(this.explorePage + 1);
    }
  }

  /** 打开统一详情页（书源链路）：带来源地址 + 搜索结果 JSON 上下文。 */
  private openBook(book: FqLegadoSearchBook): void {
    if (book.bookUrl.length === 0) {
      this.getUIContext().getPromptAction().showToast({ message: '书籍信息异常', duration: 1500 });
      return;
    }
    DetailNavParams.id = fqLegadoShelfId(this.sourceUrl, book.bookUrl);
    DetailNavParams.kind = 'book';
    DetailNavParams.title = book.name;
    DetailNavParams.cover = book.coverUrl;
    DetailNavParams.legado = true;
    DetailNavParams.legadoSourceUrl = this.sourceUrl;
    DetailNavParams.legadoBookJson = book.rawJson;
    NavPathUtils.push(ROUTE_DETAIL);
  }
}
