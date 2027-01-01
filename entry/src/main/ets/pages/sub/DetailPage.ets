/**
 * 详情页（NavDestination）：按原版小说详情布局复刻。
 *
 * 对齐 fqapp lib/pages/detail_page.dart 与 widgets/detail/*（M1 子集）：
 * Hero（封面+标题+元信息+原创标）/作者卡/数据卡/书籍简介展开/标签/
 * 作品 ID（可复制）/查看目录 + 章节试读预览/底部悬浮操作栏（听书/下载/开始阅读）。
 * 阅读器、听书动作已接入；下载占位提示。
 */

import pasteboard from '@ohos.pasteboard';
import { promptAction } from '@kit.ArkUI';
import { FqBackend, FQ_COMMENT_SORT_HOT, FQ_SHORT_TIMEOUT_MS, fqErrorMessage } from '../../core/FqBackend';
import { fqAudioSession } from '../../core/FqAudioSession';
import {
  FqBookComment,
  FqBookCommentPage,
  FqBookDetail,
  FqChapter,
  FqCommentReplyPage,
  FqEpisodeCommentPage,
  FqRelatedSeries,
  FqSeriesRelateBook,
  fqEmptyBookDetail,
  fqFormatCountInt,
  fqKindToTab,
  fqKindLabel,
} from '../../model/FqModels';
import { FqShelfStore, FqShelfItem } from '../../core/FqShelfStore';
import { FqShelfAdd } from '../../utils/FqShelfAdd';
import { FqBrowseStore, FqBrowseItem } from '../../core/FqBrowseStore';
import { FqDetailCacheEntry, fqDetailCacheGet, fqDetailCacheInit, fqDetailCachePut,
  fqDetailCacheRemove } from '../../core/FqDetailCache';
import { FqChapterCacheStore } from '../../core/FqChapterCacheStore';
import { FqReaderProgress, FqReaderStore } from '../../core/FqReaderStore';
import { FqAudioHistory, FqListenRecord } from '../../core/FqAudioHistory';
import { FqWatchedProgress, FqWatchedStore } from '../../core/FqWatchedStore';
import { DialogManager } from '../../utils/DialogUtils';
import { AuthorNavParams, BookRoleNavParams, ComicNavParams, DetailNavParams, fqPushBookOrDetail, FqTitleBarOptions, ListenNavParams, PlayerNavParams, ReaderNavParams, ROUTE_AUTHOR, ROUTE_BOOK_ROLES, ROUTE_COMIC, ROUTE_LISTEN, ROUTE_DETAIL, ROUTE_PLAYER, ROUTE_READER2, ROUTE_SEARCH, SearchNavParams } from '../../model/FqNavModels';
import { FqShuqiBook, FqShuqiCommentPage, FqShuqiToc, fqShuqiBookToDetail } from '../../model/FqShuqiModels';
import { FqQimaoBook, FqQimaoToc, fqQimaoBookToDetail } from '../../model/FqQimaoModels';
import { FqLegadoBook, FqLegadoChapter, FqLegadoToc, FqLegadoRawExtras, FqLegadoSwitchBook,
  fqLegadoRawExtrasOf, fqLegadoAbsoluteUrl, fqLegadoBookToDetail, fqLegadoChaptersToReaderChapters,
  fqLegadoCoverFromRaw, fqLegadoShouldSniff, fqLegadoSniffMedia, fqLegadoSourceKind } from '../../model/FqLegadoModels';
import { FQ_LEGADO_MAX_SHELF_BOOKS, FqLegadoShelfRecord, fqLegadoShelf, fqLegadoShelfId,
  fqIsLegadoShelfId } from '../../core/FqLegadoShelf';
import { FqLegadoSourceEntry, fqLegadoSources } from '../../core/FqLegadoSources';
import { FqLegadoAudioContext, FqLegadoComicContext, FqLegadoReaderContext,
  FqLegadoVideoContext } from '../../core/FqLegadoReader';
import { fqAsArray, fqAsInt, fqBool, fqParseObject, fqStr } from '../../core/FqJson';
import { NavPathUtils } from '../../utils/NavPathUtils';
import { CommonNav } from '../../view/CommonNav';
import { CommonLoading } from '../../view/CommonCom';
import { FqSheetOptions } from '../../view/sheet/CommonSheet';
import { FqLegadoSwitchSheet, FqLegadoSwitchState } from '../../view/sheet/FqLegadoSwitchSheet';
import { FqCommentSheet, FqCommentTile, fqCommentSheetHeightVp } from '../../view/sheet/FqCommentSheet';
import { FqCatalogSheet } from '../../view/sheet/FqCatalogSheet';
import { appState, AppState } from '../../entryability/AppState';
import { FqColorUtils } from '../../utils/FqColorUtils';
import { fqStableTopInset } from '../../utils/FqImmersiveBar';
import { hilog } from '@kit.PerformanceAnalysisKit';

/** 目录预览行数（对齐 fqapp _previewChapterCount）。 */
const FQ_PREVIEW_CHAPTER_COUNT: number = 3;

/** 书评预览条数（超出走书评半模态查看全部）。 */
const FQ_PREVIEW_COMMENT_COUNT: number = 3;

/** 简介超过该长度才展示展开/收起。 */
const FQ_DESC_TOGGLE_THRESHOLD: number = 60;

/** 滚动内容起始偏移：标题栏 56（对齐首页 List 避让） */
const FQ_DETAIL_TOP_INSET: number = 56;

/** 滚动内容末尾偏移：悬浮阅读栏 72 + 底部间距 24 */
const FQ_DETAIL_BOTTOM_INSET: number = 96;

/** 书旗详情缓存虚拟 kind：与番茄 book 缓存隔离（书旗 bookId 纯数字，可能与番茄撞号）。 */
const FQ_SHUQI_CACHE_KIND: string = 'shuqi_book';

/** 七猫详情缓存虚拟 kind：与番茄 book 缓存隔离（七猫 bookId 纯数字，可能与番茄撞号）。 */
const FQ_QIMAO_CACHE_KIND: string = 'qimao_book';

/** 书源书详情缓存虚拟 kind：与番茄 book 缓存隔离（itemId 为 legado:{hash} 书架 id）。 */
const FQ_LEGADO_CACHE_KIND: string = 'legado_book';

@ComponentV2
export struct DetailPage {
  @Local loadingState: boolean = true;
  @Local errorMsg: string = '';
  @Local detail: FqBookDetail = fqEmptyBookDetail();
  @Local headerTitle: string = '详情';
  @Local chapters: FqChapter[] = [];
  @Local previews: Map<string, string> = new Map();
  @Local descExpanded: boolean = false;
  @Local inShelf: boolean = false;
  /** 书评预览（前 3 条）与总数；点击「查看全部」打开公共书评半模态。 */
  @Local previewComments: FqBookComment[] = [];
  @Local commentTotal: number = 0;
  @Local commentSheetVisible: boolean = false;
  /** 目录半模态（查看目录行呼出，复用阅读页公共 FqCatalogSheet）。 */
  @Local catalogSheetVisible: boolean = false;
  @Local catalogOpenToken: number = 0;
  /** 关联原著（/api/v1/series/{id} 的 video_relate_book；仅剧 kind 拉取，无关联为 null）。 */
  @Local originalBook: FqSeriesRelateBook | null = null;
  /** 同系列其他季（/api/v1/series/{id}/related；仅剧 kind 拉取，失败静默隐藏版块）。 */
  @Local relatedSeries: FqRelatedSeries[] = [];
  private itemId: string = '';
  private itemKind: string = 'book';
  private itemCover: string = '';
  /** 书旗来源（只读第三方源）：详情/目录/正文走书旗端点，旁路书评；
   *  详情缓存以虚拟 kind shuqi_book 持久化（防纯数字 bookId 与番茄撞号），
   *  书架/浏览历史用 shuqi: 前缀 id 照常写入。 */
  private shuqiMode: boolean = false;
  /** 七猫来源（只读第三方源）：详情/目录/正文走七猫端点，旁路书评；
   *  详情缓存以虚拟 kind qimao_book 持久化（防纯数字 bookId 与番茄撞号），
   *  书架/浏览历史用 qimao: 前缀 id 照常写入。 */
  private qimaoMode: boolean = false;
  /** Legado 书源来源（书源聚合搜索/单书源页/书架入口共用）：详情/目录走书源端点，
   *  旁路书评；itemId 即 legado:{hash} 书架 id，详情缓存以虚拟 kind legado_book 持久化。 */
  private legadoMode: boolean = false;
  private legadoSourceUrl: string = '';
  private legadoBookJson: string = '';
  /** 详情返回的 Book 原始 JSON（加入书架记录用，字段最全）。 */
  private legadoBookRawJson: string = '';
  /** 来源书源名（来源行展示）。 */
  private legadoSourceName: string = '';
  /** 来源书源 JSON（漫画/听书/视频上下文构建用）。 */
  private legadoSourceJson: string = '';
  /** 目录原始章节（带 rawJson，漫画/听书/视频上下文随行注入免重拉目录用）。 */
  private legadoTocChapters: FqLegadoChapter[] = [];
  /** 目录原始章节 JSON（详情缓存持久化；书架书命中缓存时恢复阅读/播放上下文）。 */
  private legadoTocJsonForCache: string = '';
  /** 书源子类型（book/audio/manga/video）：按来源书源 JSON 的 bookSourceType 推导，
   *  详情页标题/底部操作条/章节单位/目录定位按此分化（对齐番茄源）。 */
  @Local legadoKind: string = 'book';
  /** 书源书阅读上下文（详情拉取成功后构建，进阅读页注入；目录随行登记）。 */
  private legadoReaderCtx: FqLegadoReaderContext | null = null;
  /** 换源半模态（书源详情点来源行触发；与阅读页共用 FqLegadoSwitchSheet）。 */
  @Local switchSheetVisible: boolean = false;
  @Local switchState: FqLegadoSwitchState = new FqLegadoSwitchState();
  private switchApplying: boolean = false;
  private loadToken: number = 0;
  private scroller: Scroller = new Scroller();
  /** 剧评游标（/api/v1/series/{id}/comments 不透明续拉串；重开由加载器重置）。 */
  private seriesCommentCursor: string = '';
  /** 书旗书评当前页（H5 页码，从 1 起；重开由加载器复位）。 */
  private shuqiCommentPage: number = 1;
  /** 书旗书评 authorId（首拉由后端补，后续翻页回传省一次书页抓取）。 */
  private shuqiCommentAuthorId: string = '';
  /** 进入页面时捕获的顶部避让：阅读页隐藏状态栏期间 topRect 变小，
   * 用捕获值保持 List 顶部内边稳定（返回详情页内容位置与首进一致）。
   * 仅页面可见且 topRect > 0 时跟进（折叠屏展开/折叠等）。 */
  @Local stableTopInset: number = 0;
  /** 全局状态引用（监听状态栏避让高变化）。 */
  @Local appStateUse: AppState = appState;

  /** 详情页「识别角色」用的书 id（与听书/整本缓存一致的书标识）。 */
  private roleBookId(): string {
    if (this.shuqiMode) {
      return `shuqi:${this.itemId}`;
    }
    if (this.qimaoMode) {
      return `qimao:${this.itemId}`;
    }
    if (this.legadoMode) {
      return this.itemId;
    }
    return this.detail.bookId.length > 0 ? this.detail.bookId : this.itemId;
  }

  /** 详情页右上角「识别角色」：进入本书角色页；无画像时角色页自动开始识别。 */
  private openBookRolesPage(): void {
    if (this.effKind() !== 'book') {
      promptAction.showToast({ message: '仅文本书支持识别角色', duration: 1500 });
      return;
    }
    const legadoCtx: FqLegadoReaderContext | null = this.legadoMode ? this.legadoReaderCtx : null;
    if (this.chapters.length === 0 || (this.legadoMode && legadoCtx === null)) {
      promptAction.showToast({ message: '目录加载中，请稍后再试', duration: 1500 });
      return;
    }
    BookRoleNavParams.bookId = this.roleBookId();
    BookRoleNavParams.bookTitle = this.detail.title;
    BookRoleNavParams.chapters = this.chapters.slice();
    BookRoleNavParams.legadoTextCtx = legadoCtx;
    BookRoleNavParams.sourceKind = this.legadoMode ? 'legado'
      : (this.shuqiMode ? 'shuqi' : (this.qimaoMode ? 'qimao' : ''));
    BookRoleNavParams.bookIntro = this.detail.abstractText;
    BookRoleNavParams.autoScan = true;
    NavPathUtils.push(ROUTE_BOOK_ROLES);
  }

  aboutToAppear(): void {
    this.itemId = DetailNavParams.id;
    this.itemKind = DetailNavParams.kind;
    this.itemCover = DetailNavParams.cover;
    this.shuqiMode = DetailNavParams.shuqi;
    DetailNavParams.shuqi = false;
    this.qimaoMode = DetailNavParams.qimao;
    DetailNavParams.qimao = false;
    this.legadoMode = DetailNavParams.legado;
    DetailNavParams.legado = false;
    this.legadoSourceUrl = DetailNavParams.legadoSourceUrl;
    DetailNavParams.legadoSourceUrl = '';
    this.legadoBookJson = DetailNavParams.legadoBookJson;
    DetailNavParams.legadoBookJson = '';
    this.headerTitle = this.shuqiMode ? '书旗小说详情'
      : this.qimaoMode ? '七猫小说详情'
      : this.legadoMode ? '书源书详情' : `${fqKindLabel(this.itemKind)}详情`;
    // 初始避让高：进详情时状态栏可能仍处于阅读页隐藏期（topRect 塌 0，如从阅读页标题
    // 覆盖进入详情），回退 maxTopRect 取状态栏可见期最大避让高，避免首屏顶到状态栏。
    this.stableTopInset = fqStableTopInset(this.stableTopInset);
    if (this.legadoMode) {
      // 书架入口未随行带上下文：itemId 即 legado:{hash} 书架 id，按记录回填来源与搜索结果 JSON
      if (this.legadoSourceUrl.length === 0 && fqIsLegadoShelfId(this.itemId)) {
        const record: FqLegadoShelfRecord | null = fqLegadoShelf().byId(this.itemId);
        if (record !== null) {
          this.legadoSourceUrl = record.sourceUrl;
          if (this.legadoBookJson.length === 0) {
            this.legadoBookJson = record.bookJson;
          }
          if (this.itemCover.length === 0) {
            this.itemCover = record.cover;
          }
        }
      }
      // 非书架书（发现页/浏览历史复进）：浏览记录携带书源上下文，按 id 回填，
      // 否则详情缓存命中后无法重建列表上下文（漫画/视频/听书二次进入报错，2026-12-19 修复）
      if (this.legadoSourceUrl.length === 0 || this.legadoBookJson.length === 0) {
        FqBrowseStore.init(getContext(this));
        const browse: FqBrowseItem | null = FqBrowseStore.byId(this.itemId);
        if (browse !== null && browse.legadoSourceUrl.length > 0
          && browse.legadoBookJson.length > 0) {
          if (this.legadoSourceUrl.length === 0) {
            this.legadoSourceUrl = browse.legadoSourceUrl;
          }
          if (this.legadoBookJson.length === 0) {
            this.legadoBookJson = browse.legadoBookJson;
          }
          if (this.itemCover.length === 0) {
            this.itemCover = browse.cover;
          }
        }
      }
      // 书源书无阅读/听书进度，不初始化进度 store；浏览历史照常记录（携带书源上下文，
      // 历史点击可回详情继续，非书架书也能重开）
      FqShelfStore.init(getContext(this));
      FqBrowseStore.init(getContext(this));
      fqDetailCacheInit(getContext(this));
      this.refreshShelfState();
      this.load();
      return;
    }
    if (this.shuqiMode) {
      // 书旗只读链路：书架/浏览历史照常（shuqi: 前缀 id 隔离命名空间）；
      // 详情缓存用虚拟 kind shuqi_book 持久化（防与番茄纯数字 bookId 撞号）
      FqShelfStore.init(getContext(this));
      FqBrowseStore.init(getContext(this));
      fqDetailCacheInit(getContext(this));
      this.initProgressStores();
      this.refreshShelfState();
      this.load();
      return;
    }
    if (this.qimaoMode) {
      // 七猫只读链路：书架/浏览历史照常（qimao: 前缀 id 隔离命名空间）；
      // 详情缓存用虚拟 kind qimao_book 持久化（防与番茄纯数字 bookId 撞号）
      FqShelfStore.init(getContext(this));
      FqBrowseStore.init(getContext(this));
      fqDetailCacheInit(getContext(this));
      this.initProgressStores();
      this.refreshShelfState();
      this.load();
      return;
    }
    FqShelfStore.init(getContext(this));
    FqBrowseStore.init(getContext(this));
    fqDetailCacheInit(getContext(this));
    this.initProgressStores();
    this.refreshShelfState();
    this.load();
  }

  /** 目录定位要读本机进度（阅读/听书/观看），进页先初始化对应 store（幂等，各页同款）。 */
  private initProgressStores(): void {
    FqReaderStore.init(getContext(this));
    FqAudioHistory.init(getContext(this));
    FqWatchedStore.init(getContext(this));
  }

  /** 生效内容类型：书源书按书源子类型（听书/漫画/短剧），其余按 itemKind。 */
  private effKind(): string {
    return this.legadoMode ? this.legadoKind : this.itemKind;
  }

  /** 书源书标题文案：文本源保持「书源书详情」，其余按类型「书源XX详情」。 */
  private legadoHeaderTitle(): string {
    return this.legadoKind === 'book' ? '书源书详情' : `书源${fqKindLabel(this.legadoKind)}详情`;
  }

  build() {
    CommonNav({
      titleBarOp: FqTitleBarOptions(this.headerTitle, false, undefined, (): void => {
        this.load(true);
      }, false, (): void => {
        this.toggleShelf();
      }, this.inShelf, undefined, undefined, false, undefined,
        this.effKind() === 'book' ? (): void => {
          this.openBookRolesPage();
        } : undefined),
      scroller: this.scroller,
      doubleTapToTop: true,
      scrollToTopYOffset: -(this.stableTopInset + FQ_DETAIL_TOP_INSET),
      isShowBar: true,
      readBarKind: this.effKind(),
      readerBarClick: (key: string): void => { this.onReadBarAction(key) },
      onShown: (): void => { this.onPageShown() }
    }) {
      Stack({ alignContent: Alignment.Bottom }) {
        if (this.loadingState) {
          Column({ space: 12 }) {
            CommonLoading({ sizeValue: 36, loadColor: appState.accentColor })
            Text('正在加载书籍与目录')
              .fontSize(14)
              .fontColor($r('sys.color.font_secondary'))
          }
          .width('100%')
          .height('100%')
          .justifyContent(FlexAlign.Center)
        } else if (this.errorMsg.length > 0) {
          Column({ space: 12 }) {
            Text(this.errorMsg)
              .fontSize(14)
              .fontColor($r('sys.color.font_tertiary'))
              .textAlign(TextAlign.Center)
              .padding({ left: 32, right: 32 })
            Button('重试')
              .backgroundColor(appState.accentColor)
              .onClick(() => this.load())
          }
          .width('100%')
          .height('100%')
          .justifyContent(FlexAlign.Center)
        } else {
          List({ scroller: this.scroller, space: 16 }) {
            ListItem(){
              this.Hero()
            }

            if (this.detail.author.length > 0) {
              ListItem(){
                this.AuthorCard()
              }
            }
            if (this.readLabel().length > 0 || this.scoreValue() > 0) {
              ListItem(){
                this.StatsCard()
              }
            }

            ListItem(){
              this.DescriptionBlock()
            }

            if (this.detail.tags.length > 0) {
              ListItem(){
                this.TagChips()
              }
            }
            if (this.legadoMode) {
              ListItem(){
                this.SourceRow()
              }
              // 源站条目带 id（如七猫 id 字段）时展示作品 ID 行（点击复制），无则仅来源行
              if (this.detail.bookId.length > 0) {
                ListItem(){
                  this.IdRow()
                }
              }
            } else {
              ListItem(){
                this.IdRow()
              }
            }
            ListItem(){
              this.DirectoryRow()
            }
            ListItem(){
              this.ChapterPreview()
            }
            if (this.relatedSeries.length > 0) {
              ListItem(){
                this.RelatedSeriesBlock()
              }
            }
            if (this.previewComments.length > 0 || this.commentTotal > 0) {
              ListItem(){
                this.ReviewBlock()
              }
            }
            if (this.originalBook !== null) {
              ListItem(){
                this.OriginalBookBanner()
              }
            }
          }
          .padding({ left: 20, right: 20 })
          .scrollBar(BarState.Off)
          .contentStartOffset(this.stableTopInset + FQ_DETAIL_TOP_INSET)
          .contentEndOffset(appState.bottomRect + FQ_DETAIL_BOTTOM_INSET)
          .width('100%')
          .height('100%')
          .align(Alignment.TopStart)
          .bindSheet(this.commentSheetVisible, this.CommentSheetBuilder(),
            FqSheetOptions((): void => {
              this.commentSheetVisible = false;
            }, fqCommentSheetHeightVp()))
        }

        // 换源半模态宿主（来源行触发；关闭即停止后台搜索）
        Column()
          .width(0)
          .height(0)
          .bindSheet(this.switchSheetVisible, this.SwitchSheetHost(), FqSheetOptions((): void => {
            this.closeSwitchSheet();
          }, 560))
      }
      .width('100%')
      .height('100%')
      .bindSheet(this.catalogSheetVisible, this.CatalogSheetBuilder(),
        FqSheetOptions((): void => {
          this.catalogSheetVisible = false;
        }))
    }
  }

  /** 顶部主视觉：封面 + 标题 + 元信息 + 原创标（暖色渐变衬底）。 */
  @Builder
  private Hero() {
    Row({ space: 18 }) {
      if (this.coverUrl().length > 0) {
        Image(this.coverUrl())
          .width(104)
          .height(139)
          .borderRadius(12)
          .objectFit(ImageFit.Cover)
          .backgroundColor($r('sys.color.comp_background_secondary'))
          .autoResize(true)
          .draggable(false)
      } else {
        Column()
          .width(104)
          .height(139)
          .borderRadius(12)
          .backgroundColor($r('sys.color.comp_background_secondary'))
      }
      Column({ space: 8 }) {
        Text(this.detail.title)
          .fontSize(20)
          .fontWeight(FontWeight.Bold)
          .fontColor($r('sys.color.font_primary'))
          .lineHeight(27)
        if (this.metaLine().length > 0) {
          Text(this.metaLine())
            .fontSize(12.5)
            .fontColor($r('sys.color.font_secondary'))
        }
        if (this.detail.original) {
          Row({ space: 4 }) {
            SymbolGlyph($r('sys.symbol.wand_and_stars'))
              .fontSize(11)
              .fontColor([appState.accentColor])
            Text('原创')
              .fontSize(11)
              .fontWeight(FontWeight.Medium)
              .fontColor(appState.accentColor)
          }
          .alignItems(VerticalAlign.Center)
          .padding({ left: 8, right: 8, top: 3.5, bottom: 3.5 })
          .borderRadius(6)
          .backgroundColor(FqColorUtils.withOpacity(appState.accentColor, 0.1))
          .border({ width: 0.6, color: FqColorUtils.withOpacity(appState.accentColor, 0.32) })
        }
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)
    }
    .width('100%')
    .padding({ top: 10, bottom: 12 })
    .alignItems(VerticalAlign.Top)
  }

  /** 作者卡：头像 + 笔名 + 头衔徽标 + 引导文案。 */
  @Builder
  private AuthorCard() {
    Row({ space: 12 }) {
      if (this.authorAvatarUrl().length > 0) {
        Image(this.authorAvatarUrl())
          .width(38)
          .height(38)
          .borderRadius(19)
          .objectFit(ImageFit.Cover)
          .backgroundColor($r('sys.color.comp_background_tertiary'))
          .autoResize(true)
          .draggable(false)
      } else {
        Stack({ alignContent: Alignment.Center }) {
          Column()
            .width(38)
            .height(38)
            .borderRadius(19)
            .backgroundColor($r('sys.color.comp_background_tertiary'))
          SymbolGlyph($r('sys.symbol.person_fill'))
            .fontSize(18)
            .fontColor([$r('sys.color.icon_tertiary')])
        }
      }
      Column({ space: 3 }) {
        Row({ space: 6 }) {
          Text(this.detail.author)
            .fontSize(14.5)
            .fontWeight(FontWeight.Medium)
            .fontColor($r('sys.color.font_primary'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
          if (this.detail.authorTitle.length > 0) {
            Text(this.detail.authorTitle)
              .fontSize(10)
              .fontWeight(FontWeight.Medium)
              .fontColor('#E9A23B')
              .padding({ left: 5, right: 5, top: 1, bottom: 1 })
              .borderRadius(4)
              .backgroundColor('#24E9A23B')
          }
        }
        .alignItems(VerticalAlign.Center)
        Text(this.legadoMode ? '点按用书源聚合搜索该作者' : '查看作者主页和全部作品')
          .fontSize(11.5)
          .fontColor($r('sys.color.font_tertiary'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .visibility(this.legadoMode || this.shuqiMode || this.qimaoMode || this.detail.authorId.length > 0 ? Visibility.Visible : Visibility.None)
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)
    }
    .width('100%')
    .padding({ left: 14, right: 14, top: 12, bottom: 12 })
    .borderRadius(16)
    .backgroundColor($r('sys.color.comp_background_primary'))
    .alignItems(VerticalAlign.Center)
    .onClick(() => this.openAuthor())
  }

  /** 打开作者主页；书旗/七猫来源走作者名搜索聚合主页；书源书覆盖进入搜索页
   *  用书源聚合搜该作者（详情页常经搜索/书架覆盖进入，push 会层层叠页）；
   *  无作者 ID（漫画/漫剧 1_ 前缀等）时不响应。 */
  private openAuthor(): void {
    if (this.legadoMode) {
      const author: string = this.detail.author.trim();
      if (author.length === 0) {
        return;
      }
      SearchNavParams.initialKeyword = author;
      SearchNavParams.initialSourceKind = 'legado';
      NavPathUtils.replace(ROUTE_SEARCH);
      return;
    }
    if (this.shuqiMode) {
      if (this.detail.author.length === 0) {
        return;
      }
      AuthorNavParams.authorId = '';
      AuthorNavParams.fallbackName = this.detail.author;
      AuthorNavParams.avatar = '';
      AuthorNavParams.shuqi = true;
      NavPathUtils.push(ROUTE_AUTHOR);
      return;
    }
    if (this.qimaoMode) {
      if (this.detail.author.length === 0) {
        return;
      }
      AuthorNavParams.authorId = '';
      AuthorNavParams.fallbackName = this.detail.author;
      AuthorNavParams.avatar = '';
      AuthorNavParams.qimao = true;
      NavPathUtils.push(ROUTE_AUTHOR);
      return;
    }
    if (this.detail.authorId.length === 0) {
      return;
    }
    AuthorNavParams.authorId = this.detail.authorId;
    AuthorNavParams.fallbackName = this.detail.author;
    AuthorNavParams.avatar = this.detail.authorAvatar;
    AuthorNavParams.shuqi = false;
    AuthorNavParams.qimao = false;
    NavPathUtils.push(ROUTE_AUTHOR);
  }

  /** 数据卡：正在阅读 | 评分 + 星级。 */
  @Builder
  private StatsCard() {
    Row() {
      if (this.readLabel().length > 0) {
        Column({ space: 3 }) {
          Text(this.readLabel())
            .fontSize(16)
            .fontWeight(FontWeight.Bold)
            .fontColor($r('sys.color.font_primary'))
          Text('正在阅读')
            .fontSize(11)
            .fontColor($r('sys.color.font_tertiary'))
        }
        .layoutWeight(1)
        .alignItems(HorizontalAlign.Center)
        if (this.scoreValue() > 0) {
          Divider()
            .vertical(true)
            .strokeWidth(0.6)
            .height(36)
            .color($r('sys.color.comp_divider'))
        }
      }
      if (this.scoreValue() > 0) {
        Column({ space: 3 }) {
          Text(this.detail.scoreText)
            .fontSize(16)
            .fontWeight(FontWeight.Bold)
            .fontColor('#FFA000')
          Row({ space: 2 }) {
            ForEach([1, 2, 3, 4, 5], (star: number) => {
              SymbolGlyph(star <= Math.floor(this.scoreValue() / 2) ? $r('sys.symbol.star_fill') : $r('sys.symbol.star'))
                .fontSize(11)
                .fontColor([star <= Math.floor(this.scoreValue() / 2) ? appState.accentColor : $r('sys.color.comp_divider')])
            }, (star: number): string => `${star}`)
          }
          .alignItems(VerticalAlign.Center)
          Text('读者评分')
            .fontSize(11)
            .fontColor($r('sys.color.font_tertiary'))
        }
        .layoutWeight(1)
        .alignItems(HorizontalAlign.Center)
      }
    }
    .width('100%')
    .padding({ top: 16, bottom: 16, left: 8, right: 8 })
    .borderRadius(16)
    .backgroundColor($r('sys.color.comp_background_primary'))
  }

  /** 书籍简介：标题条 + 三行截断 + 展开/收起。 */
  @Builder
  private DescriptionBlock() {
    Column({ space: 12 }) {
      Row({ space: 8 }) {
        Column()
          .width(3.5)
          .height(14)
          .borderRadius(2)
          .backgroundColor(appState.accentColor)
        Text('书籍简介')
          .fontSize(16.5)
          .fontWeight(FontWeight.Bold)
          .fontColor($r('sys.color.font_primary'))
      }
      .alignItems(VerticalAlign.Center)
      Text(this.detail.abstractText.length > 0 ? this.detail.abstractText : '暂无简介')
        .fontSize(13.5)
        .fontColor(this.detail.abstractText.length > 0 ? $r('sys.color.font_primary') : $r('sys.color.font_tertiary'))
        .lineHeight(25)
        .maxLines(this.descExpanded ? 999 : 3)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
      if (this.detail.abstractText.length > FQ_DESC_TOGGLE_THRESHOLD) {
        Row({ space: 3 }) {
          Text(this.descExpanded ? '收起' : '展开')
            .fontSize(12.5)
            .fontColor(appState.accentColor)
          SymbolGlyph($r('sys.symbol.chevron_down'))
            .fontSize(14)
            .fontColor([appState.accentColor])
            .rotate({ angle: this.descExpanded ? 180 : 0 })
        }
        .alignItems(VerticalAlign.Center)
        .width('100%')
        .justifyContent(FlexAlign.End)
        .onClick(() => {
          this.descExpanded = !this.descExpanded;
        })
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }

  /** 分类标签药丸。 */
  @Builder
  private TagChips() {
    Flex({ wrap: FlexWrap.Wrap, alignItems: ItemAlign.Start }) {
      ForEach(this.detail.tags, (tag: string) => {
        Text(tag)
          .fontSize(12)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('sys.color.font_secondary'))
          .padding({ left: 13, right: 13, top: 6.5, bottom: 6.5 })
          .borderRadius(20)
          .backgroundColor($r('sys.color.comp_background_primary'))
          .border({ width: 0.6, color: $r('sys.color.comp_divider') })
          .margin({ right: 8, bottom: 8 })
      }, (tag: string): string => tag)
    }
    .width('100%')
  }

  /** 作品 ID 行：点击复制，便于 `id:` 搜索找回。 */
  @Builder
  private IdRow() {
    Row({ space: 8 }) {
      Text('#')
        .fontSize(14)
        .fontColor($r('sys.color.font_tertiary'))
      Text(this.detail.bookId.length > 0 ? this.detail.bookId : this.itemId)
        .fontSize(13)
        .fontColor($r('sys.color.font_secondary'))
        .layoutWeight(1)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
      SymbolGlyph($r('sys.symbol.doc_filled_on_doc'))
        .fontSize(16)
        .fontColor([$r('sys.color.icon_tertiary')])
    }
    .width('100%')
    .padding({ left: 14, right: 14, top: 14, bottom: 14 })
    .borderRadius(14)
    .backgroundColor($r('sys.color.comp_background_primary'))
    .alignItems(VerticalAlign.Center)
    .onClick(() => this.copyId())
  }

  /** 书源书来源行：标注来源书源名（源站条目带 id 时另配作品 ID 行）。 */
  @Builder
  private SourceRow() {
    Row({ space: 8 }) {
      SymbolGlyph($r('sys.symbol.scope'))
        .fontSize(14)
        .fontColor([$r('sys.color.icon_tertiary')])
      Text('来源书源')
        .fontSize(13)
        .fontColor($r('sys.color.font_tertiary'))
      Text(this.legadoSourceName.length > 0 ? this.legadoSourceName : '未知')
        .fontSize(13)
        .fontColor($r('sys.color.font_secondary'))
        .layoutWeight(1)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
      Text('换源')
        .fontSize(12)
        .fontColor(appState.accentColor)
      SymbolGlyph($r('sys.symbol.chevron_right'))
        .fontSize(13)
        .fontColor([$r('sys.color.font_tertiary')])
    }
    .width('100%')
    .padding({ left: 14, right: 14, top: 14, bottom: 14 })
    .borderRadius(14)
    .backgroundColor($r('sys.color.comp_background_primary'))
    .alignItems(VerticalAlign.Center)
    .onClick((): void => {
      this.openSwitchSource();
    })
  }

  /** 查看目录行：章节单元按 kind 区分 章/集/话。 */
  @Builder
  private DirectoryRow() {
    Row() {
      Column()
        .width(3.5)
        .height(14)
        .borderRadius(2)
        .backgroundColor(appState.accentColor)
        .margin({ right: 8 })
      Text('查看目录')
        .fontSize(16)
        .fontWeight(FontWeight.Bold)
        .fontColor($r('sys.color.font_primary'))
      Blank()
      if (this.directoryTrailing().length > 0) {
        Text(this.directoryTrailing())
          .fontSize(12)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('sys.color.font_tertiary'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }
      SymbolGlyph($r('sys.symbol.chevron_right'))
        .fontSize(15)
        .fontColor([$r('sys.color.icon_tertiary')])
        .margin({ left: 4 })
    }
    .width('100%')
    .padding({ left: 14, right: 14, top: 14, bottom: 14 })
    .borderRadius(14)
    .backgroundColor($r('sys.color.comp_background_primary'))
    .alignItems(VerticalAlign.Center)
    .onClick(() => this.openCatalogSheet())
  }

  /** 章节试读预览：章节名 + 正文开头摘录。 */
  @Builder
  private ChapterPreview() {
    List() {
      ForEach(this.previewChapters(), (chapter: FqChapter, index: number) => {
        ListItem(){
          Column({ space: 10 }) {
            Row({ space: 10 }) {
              Text(chapter.title)
                .fontSize(14)
                .fontColor($r('sys.color.font_primary'))
                .lineHeight(22)
                .maxLines(1)
                .layoutWeight(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
              SymbolGlyph($r('sys.symbol.chevron_right'))
                .fontSize(15)
                .fontColor([$r('sys.color.icon_tertiary')])
            }
            .width('100%')
            .alignItems(VerticalAlign.Center)
            .justifyContent(FlexAlign.SpaceBetween)

            if (this.previewOf(chapter.itemId).length > 0) {
              Text(this.previewOf(chapter.itemId))
                .fontSize(12)
                .fontColor($r('sys.color.font_tertiary'))
                .lineHeight(20)
                .maxLines(3)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
            }
          }
          .width('100%')
          .alignItems(HorizontalAlign.Start)
          .padding(14)
          .onClick(() => this.openCatalogChapter(index))
        }
      }, (chapter: FqChapter): string => chapter.itemId)
      if (this.previewChapters().length === 0) {
        ListItem(){
          Text('暂未获取到章节，可以稍后刷新重试')
            .fontSize(12)
            .fontColor($r('sys.color.font_tertiary'))
            .width('100%')
            .textAlign(TextAlign.Center)
            .padding(16)
        }
      }
    }
    .width('100%')
    .clip(true)
    .borderRadius(16)
    .backgroundColor($r('sys.color.comp_background_primary'))
    .divider({
      strokeWidth: 0.5,
      startMargin: 14,
      endMargin: 14,
      color: $r('sys.color.comp_divider')
    })
  }

  /** 书评预览：小标题（书评 · 共N条）+ 前 3 条书评卡片（复用公共 FqCommentTile）+ 查看全部。 */
  @Builder
  private ReviewBlock() {
    Column({ space: 12 }) {
      Row({ space: 8 }) {
        Column()
          .width(3.5)
          .height(14)
          .borderRadius(2)
          .backgroundColor(appState.accentColor)
        Text(`${this.commentLabel()} · 共${this.commentTotal}条`)
          .fontSize(16.5)
          .fontWeight(FontWeight.Bold)
          .fontColor($r('sys.color.font_primary'))
      }
      .alignItems(VerticalAlign.Center)
      .width('100%')

      Column() {
        ForEach(this.previewComments, (comment: FqBookComment) => {
          Column() {
            FqCommentTile({
              comment: comment,
              textMaxLines: 4,
              paddingValue: 14
            })
            Divider()
              .strokeWidth(0.5)
              .color($r('sys.color.comp_divider'))
              .margin({ left: 14, right: 14 })
          }
          .width('100%')
          .alignItems(HorizontalAlign.Start)
        }, (comment: FqBookComment): string =>
          comment.id.length > 0 ? comment.id : `c${comment.createdAtMs}_${comment.text.length}`)
        Row({ space: 2 }) {
          Text(`查看全部 ${fqFormatCountInt(this.commentTotal)} 条${this.commentLabel()}`)
            .fontSize(13)
            .fontWeight(FontWeight.Medium)
            .fontColor(appState.accentColor)
          SymbolGlyph($r('sys.symbol.chevron_right'))
            .fontSize(14)
            .fontColor([appState.accentColor])
        }
        .alignItems(VerticalAlign.Center)
        .justifyContent(FlexAlign.Center)
        .width('100%')
        .padding({ top: 13, bottom: 13 })
        .onClick(() => {
          this.commentSheetVisible = true;
        })
      }
      .width('100%')
      .borderRadius(16)
      .backgroundColor($r('sys.color.comp_background_primary'))
      .clip(true)
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }

  /** 书评/剧评半模态：公共 FqCommentSheet（懒加载分页，文案随作品类型）；
   *  剧 kind 走剧评 cursorLoader + 剧评回复 loader（series 端点），
   *  其余走内置书评配方 + 书评回复（replyBookId）；
   *  顶部右上角「热门 / 最新」切换（sort 透传 series / 书评 commentapi 端点）。 */
  @Builder
  private CommentSheetBuilder() {
    FqCommentSheet({
      bookId: this.detail.bookId.length > 0 ? this.detail.bookId : this.itemId,
      fontColor: $r('sys.color.font_primary'),
      commentLabel: this.commentLabel(),
      cursorLoader: this.shuqiMode ? this.makeShuqiCommentLoader() : this.makeSeriesCommentLoader(),
      replyCursorLoader: this.shuqiMode ? undefined : this.makeSeriesReplyLoader(),
      replyBookId: (this.isDramaKind() || this.shuqiMode) ? ''
        : (this.detail.bookId.length > 0 ? this.detail.bookId : this.itemId),
      showSortTabs: !this.shuqiMode,
    })
  }

  /** 剧 kind（短剧/漫剧，含书源短剧）：评论走 series 剧评端点；书籍/漫画走书评端点。 */
  private isDramaKind(): boolean {
    const kind: string = this.effKind();
    return kind === 'video' || kind === 'manju';
  }

  /** 关联原著横幅（详情列表最底部，仅剧有原著关联时显示；点击进原著详情页）。 */
  @Builder
  private OriginalBookBanner() {
    Row({ space: 8 }) {
      Row() {
        SymbolGlyph($r('sys.symbol.book_open_fill'))
          .fontSize(13)
          .fontColor([appState.accentColor])
      }
      .width(20)
      .height(20)
      .borderRadius(5)
      .backgroundColor(FqColorUtils.withOpacity(appState.accentColor, 0.12))
      .justifyContent(FlexAlign.Center)
      .alignItems(VerticalAlign.Center)

      Text(`原著《${this.originalBookTitle()}》`)
        .fontSize(14)
        .fontWeight(FontWeight.Bold)
        .fontColor($r('sys.color.font_primary'))
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .layoutWeight(1)

      SymbolGlyph($r('sys.symbol.chevron_right'))
        .fontSize(14)
        .fontColor([$r('sys.color.font_tertiary')])
    }
    .width('100%')
    .height(44)
    .padding({ left: 12, right: 12 })
    .borderRadius(16)
    .backgroundColor($r('sys.color.comp_background_primary'))
    .alignItems(VerticalAlign.Center)
    .onClick((): void => {
      this.openOriginalBook();
    })
  }

  /** 原著书名（横幅文案；无原著为空）。 */
  private originalBookTitle(): string {
    return this.originalBook !== null ? this.originalBook.title : '';
  }

  /** 原著横幅点击 → 原著详情页（kind=book 跳转链路）。 */
  private openOriginalBook(): void {
    const book: FqSeriesRelateBook | null = this.originalBook;
    if (book === null || book.id.length === 0) {
      return;
    }
    fqPushBookOrDetail(book.id, 'book', book.title, book.cover);
  }

  /** 同系列其他季版块（横滑卡片；点击进该季详情页，不可播置灰不响应）。 */
  @Builder
  private RelatedSeriesBlock() {
    Column({ space: 12 }) {
      Row({ space: 8 }) {
        Column()
          .width(3.5)
          .height(14)
          .borderRadius(2)
          .backgroundColor(appState.accentColor)
        Text('同系列')
          .fontSize(16.5)
          .fontWeight(FontWeight.Bold)
          .fontColor($r('sys.color.font_primary'))
      }
      .alignItems(VerticalAlign.Center)

      List({ space: 12 }) {
        ForEach(this.relatedSeries, (entry: FqRelatedSeries) => {
          ListItem() {
            this.RelatedSeriesCard(entry)
          }
        }, (entry: FqRelatedSeries): string => entry.id)
      }
      .listDirection(Axis.Horizontal)
      .scrollBar(BarState.Off)
      .edgeEffect(EdgeEffect.Spring)
      .width('100%')
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }

  /** 同系列卡片：封面 3:4 + 标题（最多 2 行）+ 集数/状态。 */
  @Builder
  private RelatedSeriesCard(entry: FqRelatedSeries) {
    Column({ space: 6 }) {
      if (this.relatedCover(entry).length > 0) {
        Image(this.relatedCover(entry))
          .width(102)
          .aspectRatio(3 / 4)
          .borderRadius(8)
          .objectFit(ImageFit.Cover)
          .autoResize(true)
          .draggable(false)
      } else {
        Column() {
          SymbolGlyph($r('sys.symbol.film'))
            .fontSize(22)
            .fontColor(['#FF9499A0'])
        }
        .width(102)
        .aspectRatio(3 / 4)
        .borderRadius(8)
        .backgroundColor('#FFEDEDF0')
        .justifyContent(FlexAlign.Center)
      }
      Text(entry.title)
        .fontSize(12.5)
        .fontColor($r('sys.color.font_primary'))
        .maxLines(2)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .width(102)
      Text(this.relatedCountLabel(entry))
        .fontSize(11)
        .fontColor($r('sys.color.font_secondary'))
        .maxLines(1)
        .width(102)
    }
    .width(102)
    .alignItems(HorizontalAlign.Start)
    .opacity(entry.unavailable ? 0.55 : 1)
    .onClick((): void => {
      if (!entry.unavailable && entry.id.length > 0) {
        fqPushBookOrDetail(entry.id, entry.kind, entry.title, entry.cover);
      }
    })
  }

  /** 封面绝对地址（后端资源锚定；无封面走占位块）。 */
  private relatedCover(entry: FqRelatedSeries): string {
    return entry.cover.length > 0 ? FqBackend.get().resourceUrl(entry.cover) : '';
  }

  /** 集数/状态文案（官方：共 N 集 / 查看剧集 / 暂不可播放）。 */
  private relatedCountLabel(entry: FqRelatedSeries): string {
    if (entry.unavailable) {
      return '暂不可播放';
    }
    return entry.episodeCount > 0 ? `共 ${entry.episodeCount} 集` : '查看剧集';
  }

  /** 剧评加载器工厂：剧 kind 返回 cursor 分页加载器（cursor 本页自理），
   *  其余返回 undefined 走 FqCommentSheet 内置书评配方。 */
  private makeSeriesCommentLoader(): ((refresh: boolean, sort: number) => Promise<FqBookCommentPage>) | undefined {
    if (!this.isDramaKind()) {
      return undefined;
    }
    return (refresh: boolean, sort: number): Promise<FqBookCommentPage> => this.loadSeriesComments(refresh, sort);
  }

  /** 剧评一页（/api/v1/series/{id}/comments，sort 1=热门 3=最新 cursor 分页）：
   *  refresh=true 重置游标拉首页，false 触底续拉；失败向上抛由 FqCommentSheet 落错误态。 */
  private async loadSeriesComments(refresh: boolean, sort: number): Promise<FqBookCommentPage> {
    const contentId: string = this.detail.bookId.length > 0 ? this.detail.bookId : this.itemId;
    if (contentId.length === 0) {
      return new FqBookCommentPage([], 0, 0, '', false, 0);
    }
    if (refresh) {
      this.seriesCommentCursor = '';
    }
    const cursorIn: string = this.seriesCommentCursor;
    const page: FqEpisodeCommentPage = await FqBackend.get().seriesComments(contentId, cursorIn, sort);
    this.seriesCommentCursor = page.cursor;
    return new FqBookCommentPage(page.comments, page.totalCount, 0, '', page.hasMore, 0);
  }

  /** 剧评回复加载器工厂：剧 kind 返回 series 剧评回复 cursor 加载器，其余返回 undefined。 */
  private makeSeriesReplyLoader():
    ((commentId: string, cursor: string) => Promise<FqCommentReplyPage>) | undefined {
    if (!this.isDramaKind()) {
      return undefined;
    }
    return (commentId: string, cursor: string): Promise<FqCommentReplyPage> =>
      this.loadSeriesCommentReplies(commentId, cursor);
  }

  /** 剧评回复一页（/api/v1/series/{id}/comments/{cid}/replies，cursor 续拉；
   *  游标由 FqReplySection 记账，本方法无状态直通）。 */
  private async loadSeriesCommentReplies(commentId: string, cursor: string): Promise<FqCommentReplyPage> {
    const contentId: string = this.detail.bookId.length > 0 ? this.detail.bookId : this.itemId;
    if (contentId.length === 0) {
      return new FqCommentReplyPage([], 0, false);
    }
    return FqBackend.get().seriesCommentReplies(contentId, commentId, cursor);
  }

  /** 书旗书评加载器：页码分页（H5 每页 20 条），refresh 回到第 1 页。 */
  private makeShuqiCommentLoader(): ((refresh: boolean, sort: number) => Promise<FqBookCommentPage>) | undefined {
    if (!this.shuqiMode) {
      return undefined;
    }
    return (refresh: boolean, sort: number): Promise<FqBookCommentPage> =>
      this.loadShuqiComments(refresh);
  }

  private async loadShuqiComments(refresh: boolean): Promise<FqBookCommentPage> {
    if (refresh) {
      this.shuqiCommentPage = 1;
    }
    const page: FqShuqiCommentPage = await FqBackend.get().shuqiComments(
      this.itemId, this.shuqiCommentPage, this.shuqiCommentAuthorId);
    this.shuqiCommentAuthorId = page.authorId;
    this.shuqiCommentPage = page.nextPage > 0 ? page.nextPage : this.shuqiCommentPage + 1;
    return page.toBookCommentPage();
  }

  /** 评论类型文案：小说书评 / 短剧·漫剧剧评 / 漫画漫评。 */
  private commentLabel(): string {
    if (this.isDramaKind()) {
      return '剧评';
    }
    if (this.effKind() === 'manga') {
      return '漫评';
    }
    return '书评';
  }

  /** 目录半模态：公共 FqCatalogSheet（定位按钮按类型读本机进度；点击章节按类型分流进对应页）。 */
  @Builder
  private CatalogSheetBuilder() {
    FqCatalogSheet({
      chapters: this.chapters,
      fontColor: $r('sys.color.font_primary'),
      currentChapterIndex: this.catalogCurrentIndex(),
      openToken: this.catalogOpenToken,
      contentEndExtra: appState.bottomRect,
      chapterClick: (index: number): void => {
        this.catalogSheetVisible = false;
        this.openCatalogChapter(index);
      },
    })
  }

  /** 目录定位下标：阅读/漫画读 FqReaderStore、听书读 FqAudioHistory、短剧/漫剧读
   *  FqWatchedStore，键均为 shelfId()（与各播放/阅读页持久化键一致）；无有效记录返回 -1（隐藏定位按钮）。 */
  private catalogCurrentIndex(): number {
    const id: string = this.shelfId();
    if (id.length === 0 || this.chapters.length === 0) {
      return -1;
    }
    if (this.effKind() === 'video' || this.effKind() === 'manju') {
      const watched: FqWatchedProgress | null = FqWatchedStore.progress(id);
      if (watched !== null && watched.episodeId.length > 0) {
        for (let i = 0; i < this.chapters.length; i++) {
          if (this.chapters[i].itemId === watched.episodeId) {
            return i;
          }
        }
      }
      return -1;
    }
    if (this.effKind() === 'audio') {
      const record: FqListenRecord | null = FqAudioHistory.get(id);
      if (record !== null && record.chapterIndex >= 0 && record.chapterIndex < this.chapters.length) {
        return record.chapterIndex;
      }
      return -1;
    }
    const progress: FqReaderProgress = FqReaderStore.getProgress(id);
    if (progress.chapterIndex >= 0 && progress.chapterIndex < this.chapters.length) {
      return progress.chapterIndex;
    }
    return -1;
  }

  /** 目录点击按类型分流：小说/漫画 → 阅读页对应章；短剧/漫剧 → 播放页播对应集；
   *  听书 → 听书页播对应章；书源书文本源 → 只读阅读页，漫画/听书/视频源待内容管线接入。 */
  private openCatalogChapter(index: number): void {
    if (this.legadoMode) {
      if (this.legadoKind === 'manga') {
        this.openLegadoComic(index);
      } else if (this.legadoKind === 'audio') {
        this.openLegadoListen(index);
      } else if (this.legadoKind === 'video') {
        this.openLegadoVideo(index);
      } else if (this.legadoKind === 'book') {
        this.openLegadoReader(index);
      } else {
        this.legadoKindComingSoon();
      }
      return;
    }
    if (this.itemKind === 'video' || this.itemKind === 'manju') {
      this.openPlayer(index);
      return;
    }
    if (this.itemKind === 'audio') {
      this.openListen(index);
      return;
    }
    this.openReader(index);
  }

  /** 非文本书源（漫画/听书/视频）内容支持未接入时的统一提示。 */
  private legadoKindComingSoon(): void {
    promptAction.showToast({
      message: `${fqKindLabel(this.legadoKind)}书源内容支持开发中，敬请期待`,
      duration: 1800,
    });
  }

  private openCatalogSheet(): void {
    this.catalogOpenToken += 1;
    this.catalogSheetVisible = true;
  }

  /** 书架判定/切换统一使用的内容 ID（与听书页 fqAudioSession.bookId 一致）；
   *  书旗/七猫来源分别加 shuqi: / qimao: 前缀隔离命名空间（bookId 纯数字，与番茄 id 可能撞号）；
   *  书源书 itemId 即 legado:{hash} 书架 id，原样使用。 */
  private shelfId(): string {
    if (this.legadoMode) {
      return this.itemId;
    }
    if (this.shuqiMode) {
      return `shuqi:${this.itemId}`;
    }
    if (this.qimaoMode) {
      return `qimao:${this.itemId}`;
    }
    return this.detail.bookId.length > 0 ? this.detail.bookId : this.itemId;
  }

  /** 书架态刷新（进入/加载完成/页面重新显示时同步，与听书页判定保持一致）。 */
  private refreshShelfState(): void {
    this.inShelf = FqShelfStore.contains(this.shelfId());
  }

  /** 状态栏避让变化：仅 topRect > 0 时跟进（阅读器隐藏状态栏期间 topRect 塌 0 保持冻结值）。 */
  @Monitor('appStateUse.topRect')
  onTopRectChange(): void {
    if (appState.topRect > 0) {
      this.stableTopInset = appState.topRect;
    }
  }

  /** 页面重新显示（从阅读页返回等）：List 回到顶部 + 书架态刷新。 */
  private onPageShown(): void {
    this.scroller.scrollEdge(Edge.Top);
    this.refreshShelfState();
    if (appState.topRect > 0) {
      this.stableTopInset = appState.topRect;
    }
  }

  private coverUrl(): string {
    if (this.legadoMode) {
      // 书源封面：详情/搜索条目缺一取一，协议相对/相对路径按源站补全
      // （听书/漫画源常返回 // 或 /uploads 形态，直接交给后端资源锚定会取不到图）
      const legadoCover: string = this.legadoCover();
      if (legadoCover.length > 0) {
        return legadoCover;
      }
    }
    if (this.detail.cover.length > 0) {
      return FqBackend.get().resourceUrl(this.detail.cover);
    }
    if (this.itemCover.length > 0) {
      return FqBackend.get().resourceUrl(this.itemCover);
    }
    return '';
  }

  /** 书源封面绝对地址（详情封面优先，缺省用随行条目封面，再看条目原始 JSON 的
   *  cover/pic/thumb 等字段；协议相对/相对路径按源站补全；空返回空串）。 */
  private legadoCover(): string {
    let raw: string = this.detail.cover.length > 0 ? this.detail.cover : this.itemCover;
    if (raw.trim().length === 0) {
      raw = fqLegadoCoverFromRaw(this.legadoBookRawJson.length > 0
        ? this.legadoBookRawJson : this.legadoBookJson);
    }
    const trimmed: string = raw.trim();
    if (trimmed.length === 0) {
      return '';
    }
    return fqLegadoAbsoluteUrl(trimmed, this.legadoSourceUrl);
  }

  private authorAvatarUrl(): string {
    if (this.detail.authorAvatar.length > 0) {
      return FqBackend.get().resourceUrl(this.detail.authorAvatar);
    }
    return '';
  }

  private metaLine(): string {
    const parts: string[] = [];
    if (this.detail.category.length > 0) {
      parts.push(this.detail.category);
    }
    if (this.detail.statusLabel.length > 0) {
      parts.push(this.detail.statusLabel);
    }
    if (this.detail.wordLabel.length > 0) {
      parts.push(this.detail.wordLabel);
    }
    return parts.join(' · ');
  }

  private readLabel(): string {
    return this.detail.readLabel;
  }

  private scoreValue(): number {
    const parsed: number = Number.parseFloat(this.detail.scoreText);
    if (Number.isNaN(parsed) || parsed <= 0 || parsed > 10) {
      return 0;
    }
    return parsed;
  }

  /** 目录行尾注：完结/连载状态 + 共 N 章/集/话。 */
  private directoryTrailing(): string {
    const unit: string = this.chapterUnit();
    const parts: string[] = [];
    if (this.detail.statusLabel.length > 0) {
      parts.push(this.detail.statusLabel);
    }
    if (this.chapters.length > 0) {
      parts.push(`共 ${this.chapters.length} ${unit}`);
    } else if (this.detail.serialCount > 0) {
      parts.push(`共 ${this.detail.serialCount} ${unit}`);
    }
    return parts.join(' ');
  }

  private chapterUnit(): string {
    const kind: string = this.effKind();
    if (kind === 'video' || kind === 'manju') {
      return '集';
    }
    if (kind === 'manga') {
      return '话';
    }
    return '章';
  }

  private previewChapters(): FqChapter[] {
    if (this.chapters.length <= FQ_PREVIEW_CHAPTER_COUNT) {
      return this.chapters;
    }
    return this.chapters.slice(0, FQ_PREVIEW_CHAPTER_COUNT);
  }

  private previewOf(itemId: string): string {
    const text: string | undefined = this.previews.get(itemId);
    if (text === undefined) {
      return '';
    }
    return text;
  }

  private copyId(): void {
    const id: string = this.detail.bookId.length > 0 ? this.detail.bookId : this.itemId;
    if (id.length === 0) {
      return;
    }
    try {
      const data: pasteboard.PasteData = pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, id);
      pasteboard.getSystemPasteboard().setData(data)
        .then(() => {
          promptAction.showToast({ message: '已复制作品 ID', duration: 1500 });
        })
        .catch(() => {
          promptAction.showToast({ message: '复制失败', duration: 1500 });
        });
    } catch (error) {
      promptAction.showToast({ message: '复制失败', duration: 1500 });
    }
  }

  private toggleShelf(): void {
    if (this.legadoMode) {
      this.toggleLegadoShelf();
      return;
    }
    FqShelfAdd.toggle(
      new FqShelfItem(this.shelfId(), this.itemKind, this.detail.title, this.detail.cover),
      (added: boolean): void => {
        this.inShelf = added;
        promptAction.showToast({ message: added ? '已加入书架' : '已移出书架', duration: 1500 });
      });
  }

  /** 书源书加架/移架：FqShelfStore 条目 + FqLegadoShelf 记录双写
   *  （上限校验；移出确认弹窗；记录 JSON 以详情返回的 Book 为准，字段最全）。 */
  private toggleLegadoShelf(): void {
    const shelfId: string = this.shelfId();
    if (shelfId.length === 0) {
      return;
    }
    if (FqShelfStore.contains(shelfId)) {
      DialogManager.ShowConfirm('移出书架', `确定将「${this.detail.title}」移出书架吗？`, '移出', (): void => {
        FqShelfStore.removeByIds([shelfId]);
        fqLegadoShelf().removeByIds([shelfId]);
        this.inShelf = false;
        promptAction.showToast({ message: '已移出书架', duration: 1500 });
      });
      return;
    }
    if (fqLegadoShelf().all().length >= FQ_LEGADO_MAX_SHELF_BOOKS
      && fqLegadoShelf().byId(shelfId) === null) {
      promptAction.showToast({
        message: `书源书收藏已达上限（${FQ_LEGADO_MAX_SHELF_BOOKS}）`, duration: 1800 });
      return;
    }
    const recordJson: string = this.legadoBookRawJson.length > 0
      ? this.legadoBookRawJson : this.legadoBookJson;
    const record: FqLegadoShelfRecord | null = fqLegadoShelf().add(this.legadoSourceUrl, recordJson);
    if (record === null) {
      promptAction.showToast({ message: '加入书架失败，请重试', duration: 1500 });
      return;
    }
    FqShelfStore.addIfAbsent(new FqShelfItem(record.id, 'legado',
      this.detail.title, this.legadoCover()));
    this.inShelf = true;
    promptAction.showToast({ message: '已加入书架', duration: 1500 });
  }

  private comingSoon(feature: string): void {
    promptAction.showToast({ message: `${feature}功能即将上线`, duration: 1500 });
  }

  /** 底部操作栏：小说"阅读"进阅读器、"听书"/听书详情"收听"进听书页、
   *  短剧/漫剧"观看"进播放页；小说"下载"整本缓存，其余下载占位。 */
  private onReadBarAction(key: string): void {
    // 书源书：文本源"阅读"进只读阅读器、漫画源"阅读"进漫画页、听书源"收听"进听书页、
    // 视频源"观看"进播放页
    if (this.legadoMode) {
      if (key === '阅读') {
        if (this.legadoKind === 'book') {
          this.openLegadoReader(-1);
          return;
        }
        if (this.legadoKind === 'manga') {
          this.openLegadoComic(-1);
          return;
        }
      }
      if (key === '收听' && this.legadoKind === 'audio') {
        this.openLegadoListen(-1);
        return;
      }
      if (key === '听书' && this.legadoKind === 'book') {
        this.openLegadoListenText(-1);
        return;
      }
      if (key === '下载' && this.legadoKind === 'book') {
        this.confirmDownloadWholeBook();
        return;
      }
      if (key === '观看' && this.legadoKind === 'video') {
        this.openLegadoVideo(-1);
        return;
      }
      if (this.legadoKind !== 'book') {
        this.legadoKindComingSoon();
        return;
      }
      promptAction.showToast({ message: '书源书该功能即将上线，敬请期待', duration: 1500 });
      return;
    }
    // 书旗只读来源：阅读进只读阅读器，听书走离线朗读，下载整本缓存；其余功能toast提示
    if (this.shuqiMode) {
      if (key === '阅读') {
        this.openReader(-1);
        return;
      }
      if (key === '听书') {
        this.openShuqiListen();
        return;
      }
      if (key === '下载') {
        this.confirmDownloadWholeBook();
        return;
      }
      promptAction.showToast({ message: '书旗来源暂不支持该功能', duration: 1500 });
      return;
    }
    // 七猫只读来源：同书旗（阅读/听书/下载），其余功能toast提示
    if (this.qimaoMode) {
      if (key === '阅读') {
        this.openReader(-1);
        return;
      }
      if (key === '听书') {
        this.openQimaoListen();
        return;
      }
      if (key === '下载') {
        this.confirmDownloadWholeBook();
        return;
      }
      promptAction.showToast({ message: '七猫来源暂不支持该功能', duration: 1500 });
      return;
    }
    if (key === '阅读' && (this.itemKind === 'book' || this.itemKind === 'manga')) {
      this.openReader(-1);
      return;
    }
    if (key === '听书' && this.itemKind === 'book') {
      this.openListen();
      return;
    }
    if (key === '收听' && this.itemKind === 'audio') {
      this.openListen();
      return;
    }
    if (key === '观看' && (this.itemKind === 'video' || this.itemKind === 'manju')) {
      this.openPlayer();
      return;
    }
    if (key === '下载' && this.itemKind === 'book') {
      this.confirmDownloadWholeBook();
      return;
    }
    this.comingSoon(key);
  }

  /** 「下载」整本缓存确认（进度 toast 节流汇报，可在"章节缓存"中管理）。 */
  private confirmDownloadWholeBook(): void {
    const countText: string = this.chapters.length > 0 ? `共 ${this.chapters.length} 章` : '全部';
    DialogManager.ShowConfirm('缓存整本', `将缓存${countText}正文，可在“章节缓存”中管理。`, '缓存',
      (): void => {
        this.downloadWholeBook();
      });
  }

  private downloadingBook: boolean = false;

  private async downloadWholeBook(): Promise<void> {
    if (this.downloadingBook) {
      promptAction.showToast({ message: '正在缓存中，请稍候', duration: 1500 });
      return;
    }
    // 书旗/七猫：目录未就绪不启动（整本缓存依赖预载目录 + 来源正文加载器）
    if ((this.shuqiMode || this.qimaoMode) && this.chapters.length === 0) {
      promptAction.showToast({ message: '目录加载中，请稍后再试', duration: 1500 });
      return;
    }
    // 书源小说：整本缓存走书源正文加载器（章节缓存与阅读/听书共享同一 legado 键）
    if (this.legadoMode && (this.chapters.length === 0 || this.legadoReaderCtx === null)) {
      promptAction.showToast({ message: '目录加载中，请稍后再试', duration: 1500 });
      return;
    }
    this.downloadingBook = true;
    // 书旗：'shuqi:' 前缀键缓存（与阅读/听书章节缓存回退共享），注入书旗正文加载器
    const rawBookId: string = this.itemId;
    const shuqiLoader: ((chapter: FqChapter) => Promise<string>) | undefined = this.shuqiMode
      ? (chapter: FqChapter): Promise<string> => {
        return FqBackend.get().shuqiChapterText(rawBookId, chapter.itemId, chapter.title);
      }
      : undefined;
    const qimaoLoader: ((chapter: FqChapter) => Promise<string>) | undefined = this.qimaoMode
      ? (chapter: FqChapter): Promise<string> => {
        return FqBackend.get().qimaoChapterText(rawBookId, chapter.itemId, chapter.title);
      }
      : undefined;
    const legadoCtx: FqLegadoReaderContext | null = this.legadoMode ? this.legadoReaderCtx : null;
    const legadoLoader: ((chapter: FqChapter) => Promise<string>) | undefined = legadoCtx !== null
      ? (chapter: FqChapter): Promise<string> => legadoCtx.loadText(chapter)
      : undefined;
    const bookId: string = this.shuqiMode
      ? `shuqi:${this.itemId}`
      : this.qimaoMode
        ? `qimao:${this.itemId}`
        : this.legadoMode
          ? this.itemId
          : (this.detail.bookId.length > 0 ? this.detail.bookId : this.itemId);
    const presetChapters: FqChapter[] | undefined = (this.shuqiMode || this.qimaoMode
      || this.legadoMode) ? this.chapters : undefined;
    const sourceLoader: ((chapter: FqChapter) => Promise<string>) | undefined =
      this.legadoMode ? legadoLoader : (shuqiLoader !== undefined ? shuqiLoader : qimaoLoader);
    const cacheCover: string = this.legadoMode ? this.legadoCover()
      : (this.itemCover.length > 0 ? this.itemCover : this.detail.cover);
    const cacheKind: string = this.legadoMode ? 'book' : this.itemKind;
    let lastReport: number = 0;
    try {
      await FqChapterCacheStore.downloadBook(getContext(this), bookId, this.detail.title,
        cacheCover, cacheKind,
        fqKindToTab(cacheKind),
        (done: number, total: number): void => {
          if (done - lastReport >= 10) {
            lastReport = done;
            promptAction.showToast({ message: `整本缓存中… ${done}/${total}`, duration: 1500 });
          }
        },
        presetChapters,
        sourceLoader);
      promptAction.showToast({ message: '整本缓存完成', duration: 1500 });
    } catch (error) {
      promptAction.showToast({ message: fqErrorMessage(error), duration: 2000 });
    } finally {
      this.downloadingBook = false;
    }
  }

  /** 短剧/漫剧进播放页：目录预载，单集结果无目录时回退自身 id 为唯一一集；
   *  chapterIndex 显式起播集（目录点击播对应集），-1 未指定走续播。 */
  private openPlayer(chapterIndex: number = -1): void {
    let episodes: FqChapter[] = this.chapters;
    if (episodes.length === 0) {
      episodes = [new FqChapter(this.itemId, this.detail.title, '')];
    }
    PlayerNavParams.contentId = this.detail.bookId.length > 0 ? this.detail.bookId : this.itemId;
    PlayerNavParams.kind = this.itemKind;
    PlayerNavParams.title = this.detail.title;
    PlayerNavParams.cover = this.itemCover.length > 0 ? this.itemCover : this.detail.cover;
    PlayerNavParams.chapters = episodes;
    PlayerNavParams.startIndex = chapterIndex;
    PlayerNavParams.creationStatus = this.detail.creationStatus;
    PlayerNavParams.intro = this.detail.abstractText;
    NavPathUtils.push(ROUTE_PLAYER);
  }

  /** 听书页跳转；chapterIndex 显式定位章节（目录点击播对应章），-1 跟随会话/历史。 */
  private openListen(chapterIndex: number = -1): void {
    ListenNavParams.bookId = this.detail.bookId.length > 0 ? this.detail.bookId : this.itemId;
    ListenNavParams.tab = fqKindToTab(this.itemKind);
    ListenNavParams.title = this.detail.title;
    ListenNavParams.intro = this.detail.abstractText;
    ListenNavParams.cover = this.itemCover.length > 0 ? this.itemCover : this.detail.cover;
    ListenNavParams.chapters = this.chapters;
    ListenNavParams.chapterIndex = chapterIndex;
    ListenNavParams.startCueText = '';
    NavPathUtils.push(ROUTE_LISTEN);
  }

  /** 进阅读页：小说 → ReaderPage；漫画 → ComicPage；书旗/七猫 → 只读 ReaderPage。 */
  private openReader(chapterIndex: number): void {
    if (this.shuqiMode) {
      this.openShuqiReader(chapterIndex);
      return;
    }
    if (this.qimaoMode) {
      this.openQimaoReader(chapterIndex);
      return;
    }
    if (this.itemKind === 'manga') {
      ComicNavParams.id = this.detail.bookId.length > 0 ? this.detail.bookId : this.itemId;
      ComicNavParams.title = this.detail.title;
      ComicNavParams.chapterIndex = chapterIndex;
      ComicNavParams.cover = this.detail.cover;
      NavPathUtils.push(ROUTE_COMIC);
      return;
    }
    ReaderNavParams.id = this.detail.bookId.length > 0 ? this.detail.bookId : this.itemId;
    ReaderNavParams.kind = this.itemKind;
    ReaderNavParams.title = this.detail.title;
    ReaderNavParams.cover = this.detail.cover;
    ReaderNavParams.chapterIndex = chapterIndex;
    NavPathUtils.push(ROUTE_READER2);
  }

  /** 书旗进阅读器（只读模式）：shuqi 前缀 id + 预载目录 + 注入正文加载器，
   *  阅读器旁路番茄网络请求/段评/听书/统计；进度与章节缓存照常落本机（shuqi: 前缀键隔离），
   *  chapterIndex -1 未指定时阅读页按本机进度续读。 */
  private openShuqiReader(chapterIndex: number): void {
    const chapters: FqChapter[] = this.chapters;
    if (chapters.length === 0) {
      return;
    }
    const rawBookId: string = this.itemId;
    ReaderNavParams.id = `shuqi:${rawBookId}`;
    ReaderNavParams.kind = 'book';
    ReaderNavParams.title = this.detail.title;
    ReaderNavParams.cover = this.detail.cover;
    ReaderNavParams.chapterIndex = chapterIndex;
    ReaderNavParams.listenAlong = false;
    ReaderNavParams.readOnly = true;
    ReaderNavParams.presetChapters = chapters;
    ReaderNavParams.chapterLoader = (chapter: FqChapter): Promise<string> => {
      return FqBackend.get().shuqiChapterText(rawBookId, chapter.itemId, chapter.title);
    };
    NavPathUtils.push(ROUTE_READER2);
  }

  /** 书旗进听书页（离线朗读）：shuqi 前缀 id + 预载目录，听书页强制 TTS，
   *  正文 shuqiChapterText + 章节缓存回退（'shuqi:' 键与阅读页共享）。 */
  private openShuqiListen(): void {
    const chapters: FqChapter[] = this.chapters;
    if (chapters.length === 0) {
      promptAction.showToast({ message: '目录加载中，请稍后再试', duration: 1500 });
      return;
    }
    ListenNavParams.bookId = `shuqi:${this.itemId}`;
    ListenNavParams.tab = fqKindToTab(this.itemKind);
    ListenNavParams.title = this.detail.title;
    ListenNavParams.intro = this.detail.abstractText;
    ListenNavParams.cover = this.itemCover.length > 0 ? this.itemCover : this.detail.cover;
    ListenNavParams.chapters = chapters;
    ListenNavParams.chapterIndex = -1;
    ListenNavParams.startCueText = '';
    NavPathUtils.push(ROUTE_LISTEN);
  }

  /** 七猫进阅读器（只读模式）：qimao 前缀 id + 预载目录 + 注入正文加载器，
   *  阅读器旁路番茄网络请求/段评/听书/统计；进度与章节缓存照常落本机（qimao: 前缀键隔离），
   *  chapterIndex -1 未指定时阅读页按本机进度续读。 */
  private openQimaoReader(chapterIndex: number): void {
    const chapters: FqChapter[] = this.chapters;
    if (chapters.length === 0) {
      return;
    }
    const rawBookId: string = this.itemId;
    ReaderNavParams.id = `qimao:${rawBookId}`;
    ReaderNavParams.kind = 'book';
    ReaderNavParams.title = this.detail.title;
    ReaderNavParams.cover = this.detail.cover;
    ReaderNavParams.chapterIndex = chapterIndex;
    ReaderNavParams.listenAlong = false;
    ReaderNavParams.readOnly = true;
    ReaderNavParams.presetChapters = chapters;
    ReaderNavParams.chapterLoader = (chapter: FqChapter): Promise<string> => {
      return FqBackend.get().qimaoChapterText(rawBookId, chapter.itemId, chapter.title);
    };
    NavPathUtils.push(ROUTE_READER2);
  }

  /** 内容嗅探兜底：声明类型缺失且名称/规则无信号时拉首章正文嗅探形态，
   *  识别为图片/音频/视频则就地纠正类型并提示（操作文案即时跟随）。 */
  private async sniffLegadoKind(): Promise<void> {
    if (this.legadoTocChapters.length === 0) {
      return;
    }
    const first: FqLegadoChapter = this.legadoTocChapters[0];
    try {
      const raw: string = await FqBackend.get().legadoContent(this.legadoSourceJson,
        this.legadoBookRawJson.length > 0 ? this.legadoBookRawJson : this.legadoBookJson,
        first.rawJson);
      const shape: string = fqLegadoSniffMedia(raw, first.url);
      const next: string = shape === 'images' ? 'manga'
        : shape === 'audio' ? 'audio' : shape === 'video' ? 'video' : '';
      if (next.length === 0 || next === this.legadoKind) {
        return;
      }
      this.legadoKind = next;
      this.headerTitle = this.legadoHeaderTitle();
      promptAction.showToast({
        message: `已识别为${fqKindLabel(next)}书源，重新进入本书即可使用对应功能`,
        duration: 2500,
      });
    } catch (error) {
      // 嗅探失败保持声明类型
    }
  }

  /** 打开换源半模态（来源行点击）：其他启用书源搜索同名书，结果流式上屏。 */
  private openSwitchSource(): void {
    if (!this.legadoMode) {
      return;
    }
    this.switchSheetVisible = true;
    this.switchState.start(this.itemId, this.detail.title,
      (candidate: FqLegadoSwitchBook): void => {
        this.applySwitchSource(candidate);
      }, this.legadoSourceUrl, this.detail.author);
  }

  /** 关闭换源半模态：状态侧令牌失效，后续源不再搜索、在途结果丢弃。 */
  private closeSwitchSheet(): void {
    this.switchSheetVisible = false;
    this.switchState.stop();
  }

  /** 换源半模态内容（与阅读页共用组件：view/sheet/FqLegadoSwitchSheet）。 */
  @Builder
  private SwitchSheetHost() {
    FqLegadoSwitchSheet({
      state: this.switchState,
      fontColor: $r('sys.color.font_primary'),
    })
  }

  /** 应用换源：旧书在架则迁移书架条目，随后以新源上下文替换当前详情页重新加载。 */
  private async applySwitchSource(candidate: FqLegadoSwitchBook): Promise<void> {
    if (this.switchApplying) {
      return;
    }
    this.switchApplying = true;
    try {
      const entry: FqLegadoSourceEntry | null = fqLegadoSources().bySourceUrl(candidate.sourceUrl);
      if (entry === null) {
        throw new Error('书源不存在或已删除');
      }
      const newId: string = fqLegadoShelfId(entry.sourceUrl, candidate.bookUrl);
      this.closeSwitchSheet();
      if (FqShelfStore.contains(this.itemId)) {
        FqShelfStore.removeByIds([this.itemId]);
        fqLegadoShelf().removeByIds([this.itemId]);
        const record: FqLegadoShelfRecord | null = fqLegadoShelf().add(entry.sourceUrl, candidate.rawJson);
        if (record !== null) {
          FqShelfStore.addIfAbsent(new FqShelfItem(record.id, 'legado',
            this.detail.title, this.legadoCover()));
        }
      }
      // 换源：清掉旧源详情缓存（含目录），新源详情重新加载后回写，
      // 避免下次打开命中旧源内容
      fqDetailCacheRemove(FQ_LEGADO_CACHE_KIND, this.itemId);
      // 旧书的听书会话先释放：否则从新源进阅读页/听书页时可能复用旧会话
      //（旧章节 + 新正文提供者），朗读卡在换源前进度且不出声
      if (fqAudioSession.hasSession && fqAudioSession.bookId === this.itemId) {
        fqAudioSession.close();
      }
      // 以新源上下文替换当前详情页（同书新源详情，来源行显示新书源）
      DetailNavParams.id = newId;
      DetailNavParams.kind = 'book';
      DetailNavParams.title = this.detail.title;
      DetailNavParams.cover = this.legadoCover();
      DetailNavParams.legado = true;
      DetailNavParams.legadoSourceUrl = entry.sourceUrl;
      DetailNavParams.legadoBookJson = candidate.rawJson;
      NavPathUtils.replace(ROUTE_DETAIL);
    } catch (error) {
      promptAction.showToast({ message: `换源失败：${fqErrorMessage(error)}`, duration: 2000 });
    } finally {
      this.switchApplying = false;
    }
  }

  /** 书架书详情命中缓存：用收藏记录 + 缓存目录原始章节恢复书源上下文。
   *  非书架书（发现页/浏览历史复进）回退浏览记录携带的书源上下文。 */
  private restoreLegadoCtxFromCache(cached: FqDetailCacheEntry): void {
    let sourceUrl: string = '';
    let bookJson: string = '';
    const record: FqLegadoShelfRecord | null = fqLegadoShelf().byId(this.itemId);
    if (record !== null) {
      sourceUrl = record.sourceUrl;
      bookJson = record.bookJson;
    } else {
      const browse: FqBrowseItem | null = FqBrowseStore.byId(this.itemId);
      if (browse !== null) {
        sourceUrl = browse.legadoSourceUrl;
        bookJson = browse.legadoBookJson;
      }
    }
    if (sourceUrl.length === 0 || bookJson.length === 0) {
      return;
    }
    const entry: FqLegadoSourceEntry | null = fqLegadoSources().bySourceUrl(sourceUrl);
    if (entry === null) {
      return;
    }
    this.legadoSourceUrl = sourceUrl;
    this.legadoSourceName = entry.name;
    this.legadoSourceJson = entry.sourceJson;
    this.legadoBookJson = bookJson;
    this.legadoBookRawJson = bookJson;
    this.legadoKind = fqLegadoSourceKind(entry.sourceJson);
    this.headerTitle = this.legadoHeaderTitle();
    const chapters: FqLegadoChapter[] = this.parseLegadoChapters(cached.legadoChaptersJson);
    this.legadoTocChapters = chapters;
    this.legadoTocJsonForCache = cached.legadoChaptersJson;
    const ctx: FqLegadoReaderContext = new FqLegadoReaderContext(entry.sourceJson, bookJson);
    ctx.setChapters(chapters);
    this.legadoReaderCtx = ctx;
  }

  /** 缓存里的目录原始章节 JSON → FqLegadoChapter（解析失败返回空）。 */
  private parseLegadoChapters(raw: string): FqLegadoChapter[] {
    const rows: FqLegadoChapter[] = [];
    if (raw.length === 0) {
      return rows;
    }
    let parsed: Object | null = null;
    try {
      parsed = JSON.parse(raw);
    } catch (error) {
      return rows;
    }
    const arr: Object[] | null = fqAsArray(parsed);
    if (arr === null) {
      return rows;
    }
    for (const value of arr) {
      const rec: Record<string, Object> | null = fqParseObject(JSON.stringify(value));
      if (rec === null) {
        continue;
      }
      rows.push(new FqLegadoChapter(fqStr(rec, 'title'), fqStr(rec, 'url'),
        fqAsInt(rec['index'], 0), fqStr(rec, 'tag'), fqBool(rec, 'isVip'),
        fqBool(rec, 'isPay'), fqBool(rec, 'isVolume'), fqStr(rec, 'rawJson')));
    }
    return rows;
  }

  /** 书源书进阅读器（只读模式）：legado:{hash} 书架 id + 预载目录 + 注入阅读上下文，
   *  阅读器旁路番茄网络请求/段评/统计；进度与章节缓存照常落本机（legado: 前缀键隔离），
   *  chapterIndex -1 未指定时阅读页按本机进度续读。 */
  private openLegadoReader(chapterIndex: number): void {
    const ctx: FqLegadoReaderContext | null = this.legadoReaderCtx;
    if (this.chapters.length === 0 || ctx === null) {
      promptAction.showToast({ message: '目录加载中，请稍后再试', duration: 1500 });
      return;
    }
    ReaderNavParams.id = this.itemId;
    ReaderNavParams.kind = 'book';
    ReaderNavParams.title = this.detail.title;
    ReaderNavParams.cover = this.legadoCover();
    ReaderNavParams.chapterIndex = chapterIndex;
    ReaderNavParams.listenAlong = false;
    ReaderNavParams.readOnly = true;
    ReaderNavParams.presetChapters = this.chapters;
    ReaderNavParams.legadoCtx = ctx;
    ReaderNavParams.chapterLoader = (chapter: FqChapter): Promise<string> => {
      return ctx.loadText(chapter);
    };
    NavPathUtils.push(ROUTE_READER2);
  }

  /** 书源漫画进漫画页：legado:{hash} 书架 id + 注入漫画上下文（目录随行、图片走书源正文端点），
   *  进度/已读照常落本机（legado: 前缀键隔离）。 */
  private openLegadoComic(chapterIndex: number): void {
    if (this.chapters.length === 0 || this.legadoSourceJson.length === 0) {
      promptAction.showToast({ message: '目录加载中，请稍后再试', duration: 1500 });
      return;
    }
    const ctx: FqLegadoComicContext =
      new FqLegadoComicContext(this.legadoSourceJson, this.legadoBookRawJson.length > 0
        ? this.legadoBookRawJson : this.legadoBookJson);
    ctx.setChapters(this.legadoTocChapters);
    ComicNavParams.id = this.itemId;
    ComicNavParams.title = this.detail.title;
    ComicNavParams.cover = this.legadoCover();
    ComicNavParams.chapterIndex = chapterIndex;
    ComicNavParams.initialDomPos = '';
    ComicNavParams.previewNoSave = false;
    ComicNavParams.legadoCtx = ctx;
    NavPathUtils.push(ROUTE_COMIC);
  }

  /** 书源听书进听书页：legado:{hash} 书架 id + 注入听书上下文（目录预载、音频直链由
   *  书源正文规则解析），外部音源模式跳过音色/字幕等在线装饰。 */
  private openLegadoListen(chapterIndex: number): void {
    if (this.chapters.length === 0 || this.legadoSourceJson.length === 0) {
      promptAction.showToast({ message: '目录加载中，请稍后再试', duration: 1500 });
      return;
    }
    const ctx: FqLegadoAudioContext =
      new FqLegadoAudioContext(this.legadoSourceJson, this.legadoBookRawJson.length > 0
        ? this.legadoBookRawJson : this.legadoBookJson);
    ctx.setChapters(this.legadoTocChapters);
    ListenNavParams.bookId = this.itemId;
    ListenNavParams.tab = fqKindToTab('audio');
    ListenNavParams.title = this.detail.title;
    ListenNavParams.intro = this.detail.abstractText;
    ListenNavParams.cover = this.legadoCover();
    ListenNavParams.chapters = this.chapters;
    ListenNavParams.chapterIndex = chapterIndex;
    ListenNavParams.startCueText = '';
    ListenNavParams.startPositionSec = -1;
    ListenNavParams.previewNoSave = false;
    ListenNavParams.legadoCtx = ctx;
    NavPathUtils.push(ROUTE_LISTEN);
  }

  /** 书源小说进听书页（离线朗读/TTS）：注入正文上下文 + 预载目录，
   *  系统朗读 / httpTTS 引擎 / 分角色朗读通用（无在线音源，ui 与书旗/七猫同款降级）。 */
  private openLegadoListenText(chapterIndex: number): void {
    const ctx: FqLegadoReaderContext | null = this.legadoReaderCtx;
    if (this.chapters.length === 0 || ctx === null) {
      promptAction.showToast({ message: '目录加载中，请稍后再试', duration: 1500 });
      return;
    }
    ListenNavParams.bookId = this.itemId;
    ListenNavParams.tab = fqKindToTab('book');
    ListenNavParams.title = this.detail.title;
    ListenNavParams.intro = this.detail.abstractText;
    ListenNavParams.cover = this.legadoCover();
    ListenNavParams.chapters = this.chapters;
    ListenNavParams.chapterIndex = chapterIndex;
    ListenNavParams.startCueText = '';
    ListenNavParams.startPositionSec = -1;
    ListenNavParams.previewNoSave = false;
    ListenNavParams.legadoTextCtx = ctx;
    NavPathUtils.push(ROUTE_LISTEN);
  }

  /** 书源视频进播放页：legado:{hash} 内容 id + 注入视频上下文（章节正文规则解析直链），
   *  进度/已看走 FqWatchedStore 同键体系；缓存/弹幕/评论/听剧等番茄链路功能播放页内屏蔽。 */
  private openLegadoVideo(startIndex: number): void {
    if (this.chapters.length === 0 || this.legadoSourceJson.length === 0) {
      promptAction.showToast({ message: '目录加载中，请稍后再试', duration: 1500 });
      return;
    }
    const ctx: FqLegadoVideoContext =
      new FqLegadoVideoContext(this.legadoSourceJson, this.legadoBookRawJson.length > 0
        ? this.legadoBookRawJson : this.legadoBookJson);
    ctx.setChapters(this.legadoTocChapters);
    PlayerNavParams.contentId = this.itemId;
    PlayerNavParams.kind = 'video';
    PlayerNavParams.title = this.detail.title;
    PlayerNavParams.cover = this.legadoCover();
    PlayerNavParams.chapters = this.chapters;
    PlayerNavParams.startIndex = startIndex;
    PlayerNavParams.creationStatus = this.detail.creationStatus;
    PlayerNavParams.intro = this.detail.abstractText;
    PlayerNavParams.startPositionSec = -1;
    PlayerNavParams.previewNoSave = false;
    PlayerNavParams.legadoCtx = ctx;
    NavPathUtils.push(ROUTE_PLAYER);
  }

  /** 七猫进听书页（离线朗读）：qimao 前缀 id + 预载目录，听书页强制 TTS，
   *  正文 qimaoChapterText + 章节缓存回退（'qimao:' 键与阅读页共享）。 */
  private openQimaoListen(): void {
    const chapters: FqChapter[] = this.chapters;
    if (chapters.length === 0) {
      promptAction.showToast({ message: '目录加载中，请稍后再试', duration: 1500 });
      return;
    }
    ListenNavParams.bookId = `qimao:${this.itemId}`;
    ListenNavParams.tab = fqKindToTab(this.itemKind);
    ListenNavParams.title = this.detail.title;
    ListenNavParams.intro = this.detail.abstractText;
    ListenNavParams.cover = this.itemCover.length > 0 ? this.itemCover : this.detail.cover;
    ListenNavParams.chapters = chapters;
    ListenNavParams.chapterIndex = -1;
    ListenNavParams.startCueText = '';
    NavPathUtils.push(ROUTE_LISTEN);
  }

  /** 七猫详情加载（只读来源）：详情 + 目录顺序拉取，目录失败不阻断详情（章节区为空，
   *  可点标题栏刷新重试）；无书评/试读预览；成功回写详情缓存（qimao_book 虚拟 kind），
   *  浏览历史照常记录（qimao: 前缀 id）；silent：静默刷新，不展示 loading/错误，
   *  失败保持缓存画面。 */
  private async loadQimao(silent: boolean): Promise<void> {
    if (this.itemId.length === 0) {
      this.errorMsg = '无效的作品';
      this.loadingState = false;
      return;
    }
    const token: number = ++this.loadToken;
    if (!silent) {
      this.loadingState = true;
      this.errorMsg = '';
    }
    try {
      await FqBackend.get().start(getContext(this));
      const book: FqQimaoBook = await FqBackend.get().qimaoBook(this.itemId);
      if (token !== this.loadToken) {
        return;
      }
      if (book.name.length === 0) {
        if (!silent) {
          this.errorMsg = '没有取到书籍详情';
        }
        return;
      }
      this.detail = fqQimaoBookToDetail(book);
      this.refreshShelfState();
      FqBrowseStore.record(new FqBrowseItem(this.shelfId(), this.itemKind,
        book.name, book.coverUrl, Date.now()));
      let chapters: FqChapter[] = [];
      try {
        const toc: FqQimaoToc = await FqBackend.get().qimaoToc(this.itemId);
        if (token !== this.loadToken) {
          return;
        }
        chapters = toc.toReaderChapters();
      } catch (error) {
        // 目录失败不阻断详情展示
        chapters = [];
      }
      this.chapters = chapters;
      this.previews = new Map<string, string>();
      this.previewComments = [];
      this.commentTotal = 0;
      // 回写详情缓存：下次复进秒开
      fqDetailCachePut(FQ_QIMAO_CACHE_KIND, this.itemId, new FqDetailCacheEntry(
        this.detail, this.chapters, this.previews, [], 0));
    } catch (error) {
      if (token !== this.loadToken) {
        return;
      }
      if (!silent) {
        this.errorMsg = fqErrorMessage(error);
      }
    } finally {
      if (token === this.loadToken && !silent) {
        this.loadingState = false;
      }
    }
  }

  /** 书源书详情加载：详情 + 目录顺序拉取（目录失败不阻断详情，章节区为空，
   *  可点标题栏刷新重试）；无书评/试读预览；成功回写详情缓存（legado_book 虚拟 kind）；
   *  来源书源缺失/被删显式报错；silent：静默刷新，不展示 loading/错误，失败保持缓存画面。 */
  private async loadLegado(silent: boolean): Promise<void> {
    // 目录原始章节缓存随本次加载结果回写（失败为空，不回写过期目录）
    this.legadoTocJsonForCache = '';
    if (this.legadoSourceUrl.length === 0 || this.legadoBookJson.length === 0) {
      if (!silent) {
        this.errorMsg = '书源书记录缺失，请重新从书源搜索进入';
        this.loadingState = false;
      }
      return;
    }
    const entry: FqLegadoSourceEntry | null = fqLegadoSources().bySourceUrl(this.legadoSourceUrl);
    if (entry === null) {
      if (!silent) {
        this.errorMsg = '书源不存在或已删除';
        this.loadingState = false;
      }
      return;
    }
    this.legadoSourceName = entry.name;
    // 来源 JSON 与目录原始章节留存：漫画/听书/视频上下文构建用（免二次拉目录）
    this.legadoSourceJson = entry.sourceJson;
    // 书源子类型（听书/漫画/短剧）：详情标题、底部操作条与章节单位按类型分化
    this.legadoKind = fqLegadoSourceKind(entry.sourceJson);
    this.headerTitle = this.legadoHeaderTitle();
    hilog.info(0x0001, 'FqLegadoDetail', `source=${entry.name} kind=${this.legadoKind}`);
    const token: number = ++this.loadToken;
    if (!silent) {
      this.loadingState = true;
      this.errorMsg = '';
    }
    try {
      await FqBackend.get().start(getContext(this));
      const book: FqLegadoBook =
        await FqBackend.get().legadoBookInfo(entry.sourceJson, this.legadoBookJson);
      if (token !== this.loadToken) {
        return;
      }
      this.legadoBookRawJson = book.rawJson;
      this.legadoReaderCtx = new FqLegadoReaderContext(entry.sourceJson, book.rawJson);
      // 随行条目 JSON（搜索/书架）嵌套 rawJson 里有源站字段：id/标签/评分/连载状态
      const extras: FqLegadoRawExtras | null = fqLegadoRawExtrasOf(this.legadoBookJson);
      this.detail = fqLegadoBookToDetail(book, extras);
      this.refreshShelfState();
      // 浏览历史（书源内容全类型入库：book/manga/audio/video；带来源与书籍 JSON，
      // 历史点击/详情请求可重建上下文；封面取详情/搜索条目并补全为绝对地址）
      FqBrowseStore.record(new FqBrowseItem(this.itemId, this.legadoKind,
        this.detail.title, this.legadoCover(), Date.now(),
        this.legadoSourceUrl, book.rawJson));
      let chapters: FqChapter[] = [];
      try {
        const toc: FqLegadoToc = await FqBackend.get().legadoToc(entry.sourceJson, book.rawJson);
        if (token !== this.loadToken) {
          return;
        }
        this.legadoReaderCtx.setChapters(toc.chapters);
        this.legadoTocChapters = toc.chapters;
        this.legadoTocJsonForCache = JSON.stringify(toc.chapters);
        chapters = fqLegadoChaptersToReaderChapters(toc.chapters);
        // 声明类型缺失且名称/规则无信号：后台嗅探首章内容形态兜底纠正类型
        if (fqLegadoShouldSniff(entry.sourceJson)) {
          this.sniffLegadoKind();
        }
      } catch (error) {
        // 目录失败不阻断详情展示
        chapters = [];
      }
      this.chapters = chapters;
      this.previews = new Map<string, string>();
      this.previewComments = [];
      this.commentTotal = 0;
      // 回写详情缓存：下次复进秒开
      fqDetailCachePut(FQ_LEGADO_CACHE_KIND, this.itemId, new FqDetailCacheEntry(
        this.detail, this.chapters, this.previews, [], 0, this.legadoTocJsonForCache));
    } catch (error) {
      if (token !== this.loadToken) {
        return;
      }
      if (!silent) {
        this.errorMsg = fqErrorMessage(error);
      }
    } finally {
      if (token === this.loadToken && !silent) {
        this.loadingState = false;
      }
    }
  }

  /** 书旗详情加载（只读来源）：详情 + 目录顺序拉取，目录失败不阻断详情（章节区为空，
   *  可点标题栏刷新重试）；无书评/试读预览；成功回写详情缓存（shuqi_book 虚拟 kind），
   *  浏览历史照常记录（shuqi: 前缀 id）；silent：静默刷新，不展示 loading/错误，
   *  失败保持缓存画面。 */
  private async loadShuqi(silent: boolean): Promise<void> {
    if (this.itemId.length === 0) {
      this.errorMsg = '无效的作品';
      this.loadingState = false;
      return;
    }
    const token: number = ++this.loadToken;
    if (!silent) {
      this.loadingState = true;
      this.errorMsg = '';
    }
    try {
      await FqBackend.get().start(getContext(this));
      const book: FqShuqiBook = await FqBackend.get().shuqiBook(this.itemId);
      if (token !== this.loadToken) {
        return;
      }
      if (book.name.length === 0) {
        if (!silent) {
          this.errorMsg = '没有取到书籍详情';
        }
        return;
      }
      this.detail = fqShuqiBookToDetail(book);
      this.refreshShelfState();
      FqBrowseStore.record(new FqBrowseItem(this.shelfId(), this.itemKind,
        book.name, book.coverUrl, Date.now()));
      let chapters: FqChapter[] = [];
      try {
        const toc: FqShuqiToc = await FqBackend.get().shuqiToc(this.itemId);
        if (token !== this.loadToken) {
          return;
        }
        chapters = toc.toReaderChapters();
      } catch (error) {
        // 目录失败不阻断详情展示
        chapters = [];
      }
      this.chapters = chapters;
      this.previews = new Map<string, string>();
      // 书评预览：前 3 条 + 总数（失败不阻断详情，仅隐藏评论区）
      let previewComments: FqBookComment[] = [];
      let commentTotal: number = 0;
      try {
        const page: FqShuqiCommentPage =
          await FqBackend.get().shuqiComments(this.itemId, 1, this.shuqiCommentAuthorId, FQ_SHORT_TIMEOUT_MS);
        if (token !== this.loadToken) {
          return;
        }
        this.shuqiCommentAuthorId = page.authorId;
        previewComments = page.comments.slice(0, FQ_PREVIEW_COMMENT_COUNT);
        commentTotal = page.totalCount;
      } catch (error) {
        previewComments = [];
        commentTotal = 0;
      }
      this.previewComments = previewComments;
      this.commentTotal = commentTotal;
      // 回写详情缓存：下次复进秒开
      fqDetailCachePut(FQ_SHUQI_CACHE_KIND, this.itemId, new FqDetailCacheEntry(
        this.detail, this.chapters, this.previews, this.previewComments, this.commentTotal));
    } catch (error) {
      if (token !== this.loadToken) {
        return;
      }
      if (!silent) {
        this.errorMsg = fqErrorMessage(error);
      }
    } finally {
      if (token === this.loadToken && !silent) {
        this.loadingState = false;
      }
    }
  }

  /** force：绕过缓存重新拉取；silent：静默刷新（秒显缓存后后台拉新，
   *  不展示 loading/错误，失败保持缓存画面）。书旗/七猫来源同款缓存秒开 + 静默刷新。 */
  private async load(force: boolean = false, silent: boolean = false): Promise<void> {
    if (this.legadoMode) {
      // 书源书详情缓存命中：五块状态回填秒开 + 后台静默刷新
      // （legado_book 虚拟 kind 隔离，itemId 即 legado:{hash} 书架 id）
      if (!force && !silent) {
        const cached: FqDetailCacheEntry | null = fqDetailCacheGet(FQ_LEGADO_CACHE_KIND, this.itemId);
        if (cached !== null) {
          this.detail = cached.detail;
          this.chapters = cached.chapters;
          this.previews = cached.previews;
          this.previewComments = cached.previewComments;
          this.commentTotal = cached.commentTotal;
          this.errorMsg = '';
          this.loadingState = false;
          this.refreshShelfState();
          // 书架书：从缓存恢复书源上下文（源 JSON + 目录原始章节），阅读/听书/漫画/视频可直接进入
          this.restoreLegadoCtxFromCache(cached);
          // 书架书：详情与目录已缓存，直接展示不再后台重载（下拉/标题栏刷新可强制更新）
          if (!this.inShelf) {
            this.load(true, true);
          }
          return;
        }
      }
      await this.loadLegado(silent);
      return;
    }
    if (this.shuqiMode) {
      // 书旗详情缓存命中：五块状态回填秒开 + 后台静默刷新
      // （shuqi_book 虚拟 kind 隔离，防纯数字 bookId 与番茄撞号）
      if (!force && !silent) {
        const cached: FqDetailCacheEntry | null = fqDetailCacheGet(FQ_SHUQI_CACHE_KIND, this.itemId);
        if (cached !== null) {
          this.detail = cached.detail;
          this.chapters = cached.chapters;
          this.previews = cached.previews;
          this.previewComments = cached.previewComments;
          this.commentTotal = cached.commentTotal;
          this.errorMsg = '';
          this.loadingState = false;
          this.refreshShelfState();
          FqBrowseStore.record(new FqBrowseItem(this.shelfId(), this.itemKind,
            cached.detail.title, cached.detail.cover, Date.now()));
          this.load(true, true);
          return;
        }
      }
      await this.loadShuqi(silent);
      return;
    }
    if (this.qimaoMode) {
      // 七猫详情缓存命中：五块状态回填秒开 + 后台静默刷新
      // （qimao_book 虚拟 kind 隔离，防纯数字 bookId 与番茄撞号）
      if (!force && !silent) {
        const cached: FqDetailCacheEntry | null = fqDetailCacheGet(FQ_QIMAO_CACHE_KIND, this.itemId);
        if (cached !== null) {
          this.detail = cached.detail;
          this.chapters = cached.chapters;
          this.previews = cached.previews;
          this.previewComments = cached.previewComments;
          this.commentTotal = cached.commentTotal;
          this.errorMsg = '';
          this.loadingState = false;
          this.refreshShelfState();
          FqBrowseStore.record(new FqBrowseItem(this.shelfId(), this.itemKind,
            cached.detail.title, cached.detail.cover, Date.now()));
          this.load(true, true);
          return;
        }
      }
      await this.loadQimao(silent);
      return;
    }
    if (this.itemId.length === 0) {
      this.errorMsg = '无效的作品';
      this.loadingState = false;
      return;
    }
    // 详情缓存命中：五块状态直接回填秒开（标题栏刷新按钮 force 绕过）
    if (!force && !silent) {
      const cached: FqDetailCacheEntry | null = fqDetailCacheGet(this.itemKind, this.itemId);
      if (cached !== null) {
        this.detail = cached.detail;
        this.chapters = cached.chapters;
        this.previews = cached.previews;
        this.previewComments = cached.previewComments;
        this.commentTotal = cached.commentTotal;
        this.errorMsg = '';
        this.loadingState = false;
        this.refreshShelfState();
        FqBrowseStore.record(new FqBrowseItem(this.shelfId(), this.itemKind,
          cached.detail.title, cached.detail.cover, Date.now()));
        this.load(true, true);
        return;
      }
    }
    const token: number = ++this.loadToken;
    if (!silent) {
      this.loadingState = true;
      this.errorMsg = '';
    }
    try {
      await FqBackend.get().start(getContext(this));
      const tab: string = fqKindToTab(this.itemKind);
      const contentId: string = this.detail.bookId.length > 0 ? this.detail.bookId : this.itemId;
      const detail: FqBookDetail = await FqBackend.get().bookDetail(this.itemId, tab);
      if (token !== this.loadToken) {
        return;
      }
      this.detail = detail;
      this.refreshShelfState();
      FqBrowseStore.record(new FqBrowseItem(this.shelfId(), this.itemKind,
        detail.title, detail.cover, Date.now()));
      let chapters: FqChapter[] = [];
      try {
        chapters = await FqBackend.get().directoryChapters(contentId, tab);
      } catch (error) {
        chapters = [];
      }
      if (token !== this.loadToken) {
        return;
      }
      this.chapters = chapters;
      const previewIds: string[] = [];
      for (const chapter of chapters) {
        if (previewIds.length >= FQ_PREVIEW_CHAPTER_COUNT) {
          break;
        }
        if (chapter.itemId.length > 0) {
          previewIds.push(chapter.itemId);
        }
      }
      this.previews = await FqBackend.get().chapterSummaries(contentId, previewIds);
      if (token !== this.loadToken) {
        return;
      }
      // 书评/剧评预览：前 3 条 + 总数（失败不阻断详情，仅隐藏评论区）
      try {
        let commentsPage: FqBookCommentPage;
        if (this.isDramaKind()) {
          // 剧评预览：series 剧评端点首页（短超时，对齐书评预览）
          const seriesPage: FqEpisodeCommentPage =
            await FqBackend.get().seriesComments(contentId, '', FQ_COMMENT_SORT_HOT, FQ_SHORT_TIMEOUT_MS);
          commentsPage =
            new FqBookCommentPage(seriesPage.comments, seriesPage.totalCount, 0, '', seriesPage.hasMore, 0);
        } else {
          commentsPage =
            await FqBackend.get().bookComments(contentId, FQ_PREVIEW_COMMENT_COUNT, 0, FQ_SHORT_TIMEOUT_MS);
        }
        if (token !== this.loadToken) {
          return;
        }
        this.previewComments = commentsPage.comments.slice(0, FQ_PREVIEW_COMMENT_COUNT);
        this.commentTotal = commentsPage.totalCount;
      } catch (error) {
        this.previewComments = [];
        this.commentTotal = 0;
      }
      // 关联原著横幅（仅剧 kind：/api/v1/series/{id}，失败静默不显示横幅）
      if (this.isDramaKind()) {
        try {
          this.originalBook = await FqBackend.get().seriesRelateBook(contentId);
        } catch (error) {
          this.originalBook = null;
        }
        if (token !== this.loadToken) {
          return;
        }
      }
      // 同系列其他季（仅剧 kind；失败静默隐藏版块）
      this.relatedSeries = [];
      if (this.isDramaKind()) {
        try {
          this.relatedSeries = await FqBackend.get().relatedSeries(contentId);
        } catch (error) {
          this.relatedSeries = [];
        }
        if (token !== this.loadToken) {
          return;
        }
      }
      // 回写详情缓存：下次复进秒开
      fqDetailCachePut(this.itemKind, this.itemId, new FqDetailCacheEntry(
        this.detail, this.chapters, this.previews, this.previewComments, this.commentTotal));
    } catch (error) {
      if (token !== this.loadToken) {
        return;
      }
      if (!silent) {
        this.errorMsg = fqErrorMessage(error);
      }
    } finally {
      if (token === this.loadToken && !silent) {
        this.loadingState = false;
      }
    }
  }
}
