/**
 * 自定义小说阅读页（ReaderPage，CommonNav 框架，不依赖 Reader Kit）：
 * 与 ReaderPage（官方 ReadPageComponent 版）UI 保持一致，正文由自研分页排版
 * 引擎渲染（FqPagination）：
 * - 分页：章节段落（fqNormalizeChapterText 产物）+ measure 断行 → 页片段/行，
 *   逐行独立 Text 渲染（断行零分歧）；
 * - 翻页：0 仿真 / 1 横滑（FqReaderFlip 三层 Stack，拖动跟手 + 松手阈值判定，
 *   邻章预载后跨章无缝衔接）/ 2 上下滚动（整章段落连续纵向滚动，眉页/眉脚
 *   固定不随滚，滚到章尾自动追加下一章段落）；
 * - 隔空手势：手机端由系统「隔空滑动」直接向窗口注入定向模拟滑动，由
 *   FqReaderFlip 的竖直滑动手势消费（上滑下一页、下滑上一页），无需接入
 *   SmartGesture API（敲一敲/划一划为穿戴产品能力，手机上不触发）；
 * - 段评：段尾气泡（引擎装页时记录命中区，翻页容器触区代理点击）→ 段评半模态
 *   （气泡计数 /api/v1/chapters/{itemId}/reviews；评论体 /api/v1/books/{bookId}/reviews
 *   段评配方 server_channel=38，item_version 取目录 version）；
 * - 眉页（章节名）/眉脚（时钟/电量/整书页码估算）、目录半模态（搜索/定位/排序）、
 *   书评半模态（懒加载分页）、阅读设置公共弹窗、沉浸状态栏、进度与设置持久化，
 *   均与 ReaderPage 行为对齐。
 * 进度编码：domPos = 'p2:段下标:段内字符'（与 ReaderPage 的 Kit 进度格式互不解析，
 * 无前缀进度回退章首）。
 */

import { common, ConfigurationConstant } from '@kit.AbilityKit';
import { curves, display, LengthMetrics, promptAction, SymbolGlyphModifier, window } from '@kit.ArkUI';
import { fileIo, fileUri, picker } from '@kit.CoreFileKit';
import { batteryInfo } from '@kit.BasicServicesKit';
import { sensor } from '@kit.SensorServiceKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { BottomBuilderParams, HdsAnimationMode, HdsNavigationMenuItemOptions, HdsTabsController, TitleBarContentOptions } from '@kit.UIDesignKit';
import { FqBackend, fqErrorMessage } from '../../core/FqBackend';
import { FqBookComment, FqBookCommentPage, FqChapter, FqCommentReplyPage, fqKindToTab } from '../../model/FqModels';
import { FqReaderProgress, FqReaderSettings, FqReaderStore, FqCustomReaderFont, FqCustomReaderTheme, FqThemeDialogueConfig, fqCustomThemeUseDark, fqCustomThemeBothModesSet, FQ_DIALOGUE_DECORATION_STYLES, fqSemiDialogueColor, FQ_AUTO_PAGE_TURN_MIN_SECONDS, FQ_AUTO_PAGE_TURN_MAX_SECONDS, FQ_AUTO_PAGE_TURN_DEFAULT_SECONDS } from '../../core/FqReaderStore';
import { FqStoreBus, fqStoreBus } from '../../core/FqStoreBus';
import { FQ_REPLACE_RULE_MAX, FqReplaceRule, FqReplaceRules } from '../../core/FqReplaceRules';
import { FqReplaceRuleEditorSheet } from '../../view/sheet/FqReplaceRuleEditorSheet';
import { fqDetailCacheRemove } from '../../core/FqDetailCache';
import { fqEnsureDownloadSubdir } from '../../core/FqCacheExport';
import { fqSystemFontPathOfAsync } from '../../core/FqSystemFonts';
import { FqAppSettingsStore, FQ_THEME_DARK, FQ_THEME_LIGHT } from '../../core/FqAppSettingsStore';
import { FqReadStatsStore } from '../../core/FqReadStatsStore';
import { FqLocalBookStore } from '../../core/FqLocalBookStore';
import { FqShelfItem, FqShelfStore } from '../../core/FqShelfStore';
import { FqShelfAdd } from '../../utils/FqShelfAdd';
import { FqChapterCacheStore, FqCachedCatalog } from '../../core/FqChapterCacheStore';
import { FqShelfUpdateStore } from '../../core/FqShelfUpdateStore';
import { FqAudioHistory, FqListenRecord } from '../../core/FqAudioHistory';
import { ReaderNavParams, ListenNavParams, ROUTE_LISTEN, DetailNavParams, ROUTE_DETAIL,
  ReplaceRulesNavParams, ROUTE_REPLACE_RULES } from '../../model/FqNavModels';
import { FqShuqiCommentPage, FqShuqiToc, fqIsShuqiBookId, fqShuqiRawBookId } from '../../model/FqShuqiModels';
import { FqQimaoToc, fqIsQimaoBookId, fqQimaoRawBookId } from '../../model/FqQimaoModels';
import { FqLegadoReaderContext } from '../../core/FqLegadoReader';
import { fqIsLegadoShelfId, fqLegadoShelf, fqLegadoShelfId, FqLegadoShelfRecord } from '../../core/FqLegadoShelf';
import { FqLegadoSourceEntry, fqLegadoSources } from '../../core/FqLegadoSources';
import { FqLegadoBook, FqLegadoSwitchBook } from '../../model/FqLegadoModels';
import { FqLegadoPrefs } from '../../core/FqLegadoPrefs';
import { FqLegadoSwitchSheet, FqLegadoSwitchState } from '../../view/sheet/FqLegadoSwitchSheet';
import { CommonNav, titleBarOf } from '../../view/CommonNav';
import { FqMenu, FqMenuItem } from '../../view/CommonMenu';
import { FQ_READER_MODE_DARK, FQ_READER_MODE_FOLLOW, FQ_READER_MODE_LIGHT,
  FqReaderMenuSideControls } from '../../view/FqReaderMenuSideControls';
import { useSidebarLayout } from '../../utils/BreakpointUtils';
import { CommonLoading, CommonSearch } from '../../view/CommonCom';
import { FqBookmarkRibbon } from '../../view/FqBookmarkRibbon';
import { CommonSheet, FqSheetOptions } from '../../view/sheet/CommonSheet';
import { FqCommentSheet, FqCommentTile, fqCommentSheetHeightVp } from '../../view/sheet/FqCommentSheet';
import { FqReplySection } from '../../view/sheet/FqReplySheet';
import { FqCatalogSheet } from '../../view/sheet/FqCatalogSheet';
import { FqBookmarkSheet, FQ_BOOKMARK_PULL_THRESHOLD_VP, FQ_BOOKMARK_PULL_DAMPING,
  FQ_BOOKMARK_PULL_MAX_VP } from '../../view/sheet/FqBookmarkSheet';
import { FqReaderBookmark, FqReaderBookmarkStore, FQ_BOOKMARK_EXCERPT_MAX } from '../../core/FqReaderBookmarkStore';
import { FQ_FONT_OPTIONS, FqFontOption } from '../../core/FqOnlineParser';
import { fqAudioSession } from '../../core/FqAudioSession';
import { FqSubtitleCue, FqSubtitleTrack } from '../../model/FqAudioModels';
import { appState } from '../../entryability/AppState';
import { themeUtils } from '../../utils/ThemeUtils';
import { DialogManager } from '../../utils/DialogUtils';
import { FqContinueKit } from '../../utils/continue/FqContinueKit';
import { FqShareKit } from '../../utils/share/FqShareKit';
import { NavPathUtils } from '../../utils/NavPathUtils';
import { FQ_READER_THEMES, FqReaderTheme } from '../../view/dialog/ReaderSettingsDialogContent';
import { fqReaderSettingsBus } from '../../core/FqReaderSettingsBus';
import {
  FQ_BUBBLE_GAP_VP,
  FqChapterLayout,
  FqNormalizedChapter,
  FqPageFragment,
  FqParagraphComment,
  FqParagraphCommentPage,
  FqReaderLayoutMetrics,
  FqReaderPageData,
} from '../../reader/ReaderTypes';
import { FqPageCanvas } from '../../reader/FqPageCanvas';
import { FqDialogueRange, FqDialogueSegment, fqDialogueChapterRanges, fqDialogueSegments } from '../../reader/FqDialogue';
import { FqFindHit, FqFindOutcome, FqFindRange, FqFindSegment, fqFindLineSegments, fqFindParagraphHits } from '../../reader/FqFind';
import { FqReaderFlip } from '../../reader/FqReaderFlip';
import { FqFlipTurnController } from '../../reader/FqFlipTurn';
import { FqMeasureFn, FqPaginationEngine, fqPageIndexForPosition, FqLayoutYieldOptions } from '../../reader/FqPagination';
import { FqColorUtils } from '../../utils/FqColorUtils';
import { FqVolumeKeyPaging } from '../../utils/FqVolumeKeyPaging';
import { FqWindowManager } from '../../utils/FqWindowManager';
import { fqAcquireImmersiveBar, fqApplyImmersiveSystemBar, fqImmersiveBarHeldBy, fqNoteImmersiveExit, fqSchedulePendingShelfRefresh } from '../../utils/FqImmersiveBar';
import { fqBubbleIcon, fqParagraphCommentColorFilter } from '../../utils/FqBubbleIcon';
import { fqAmbientLuxToBrightnessPercent, fqCurrentScreenBrightnessPercent } from '../../utils/FqReaderBrightness';

/** 眉页「第N章」前缀匹配（N 支持数字与中文数字，量词：章节回卷集话篇）。 */
/** 标题栏「更多」菜单锚点（对齐书源页右上角 dot_grid_2x2 按钮：右缘 16，标题栏垂直居中）。 */
const READER_TITLE_MORE_ANCHOR_ID: string = 'reader_title_more_anchor';
/** 长按段落操作菜单锚点（随长按坐标动态定位）。 */
const READER_TEXT_MENU_ANCHOR_ID: string = 'reader_text_menu_anchor';
/** 章内查找搜索框焦点 id（titleBar bottomBuilder 重建后稳定命中）。 */
const READER_FIND_FOCUS_ID: string = 'reader_find_search';
/** 章内查找命中上限（超出截断提示）。 */
const READER_FIND_MAX_HITS: number = 200;
/** 章内查找标题栏扩展区高度：搜索行（CommonSearch 40）+ 命中导航行（30）+ 间距/底部留白（10）。 */
const READER_FIND_SEARCH_ROW_HEIGHT: number = 40;
const READER_FIND_NAV_ROW_HEIGHT: number = 30;
const READER_FIND_EXTRA_PADDING: number = 10;
const FQ_HEADER_PREFIX_RE: RegExp = new RegExp('^第[0-9零一二三四五六七八九十百千万]+[章节回卷集话篇]');

/** 眉页前缀剥离（含其后空白），用于提取纯章节名。 */
const FQ_HEADER_PREFIX_STRIP_RE: RegExp =
  new RegExp('^第[0-9零一二三四五六七八九十百千万]+[章节回卷集话篇]\\s*');

/** 排版节流：每个分片的字符预算（逐段累计，耗尽让出 UI 线程一帧）。
 *  一章约 2000-6000 字 → 3-8 次让出，墙钟多 ~30ms 换转场/动画期间满帧。 */
const FQ_LAYOUT_YIELD_CHARS: number = 800;

/** 排版节流让出（setTimeout 0 = 下一个事件循环，UI 线程可渲染一帧）。 */
function fqYieldToUiFrame(): Promise<void> {
  return new Promise<void>((resolve: () => void): void => {
    setTimeout((): void => {
      resolve();
    }, 0);
  });
}

/** 目录懒加载数据源与目录 Sheet UI 已抽至 view/FqCatalogSheet.ets（与详情页共用）。 */

/** 上下滚动模式单段条目（所属章下标 + 章内段下标 + 章分页结果）。 */
export class FqVerticalTextItem {
  readonly chapterIndex: number;
  readonly paraIndex: number;
  readonly layout: FqChapterLayout;

  constructor(chapterIndex: number, paraIndex: number, layout: FqChapterLayout) {
    this.chapterIndex = chapterIndex;
    this.paraIndex = paraIndex;
    this.layout = layout;
  }
}

/** 上下滚动模式懒加载数据源（List + LazyForEach；追加逐项通知、重置整体通知）。 */
export class FqVerticalPageSource implements IDataSource {
  private items: FqVerticalTextItem[] = [];
  private listeners: DataChangeListener[] = [];

  totalCount(): number {
    return this.items.length;
  }

  getData(index: number): FqVerticalTextItem {
    return this.items[index];
  }

  /** 定位（章,段）在源中的下标（-1 未命中；边听边读跟读定位用）。 */
  indexOf(chapterIndex: number, paraIndex: number): number {
    for (let index: number = 0; index < this.items.length; index++) {
      const item: FqVerticalTextItem = this.items[index];
      if (item.chapterIndex === chapterIndex && item.paraIndex === paraIndex) {
        return index;
      }
    }
    return -1;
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

  /** 追加单条（onDataAdd 逐项通知，滚动位置稳定）。 */
  append(item: FqVerticalTextItem): void {
    this.items.push(item);
    const index: number = this.items.length - 1;
    for (const listener of this.listeners) {
      listener.onDataAdd(index);
    }
  }

  /** 清空重建（onDataReloaded 整体通知）。 */
  reset(): void {
    this.items = [];
    for (const listener of this.listeners) {
      listener.onDataReloaded();
    }
  }

  /** 整批替换（onDataReloaded 单次通知）。重排/换字号须走本方法而非 reset+append：
   *  空表 reload 后紧跟 onDataAdd 风暴时 LazyForEach 按索引命中旧键缓存不重建子组件
   *  （faqs-arkui-683，实测改字号不刷新根因）；整批就位后单次 reload 会重取键值重建。 */
  replaceAll(items: FqVerticalTextItem[]): void {
    this.items = items.slice();
    for (const listener of this.listeners) {
      listener.onDataReloaded();
    }
  }
}

/** 段评懒加载数据源（List + LazyForEach；续拉按 comment_id 去重，重置整体通知）。 */
class FqParaCommentSource implements IDataSource {
  private items: FqParagraphComment[] = [];
  private listeners: DataChangeListener[] = [];

  setItems(items: FqParagraphComment[]): void {
    this.items = items;
    this.notifyReloaded();
  }

  /** 续拉追加：非空 comment_id 与已有条目去重，避免分页交界重复渲染。 */
  appendItems(items: FqParagraphComment[]): void {
    for (const item of items) {
      if (item.id.length > 0 && this.containsId(item.id)) {
        continue;
      }
      this.items.push(item);
    }
    this.notifyReloaded();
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

  private containsId(id: string): boolean {
    for (const known of this.items) {
      if (known.id === id) {
        return true;
      }
    }
    return false;
  }

  private notifyReloaded(): void {
    for (const listener of this.listeners) {
      listener.onDataReloaded();
    }
  }
}

/** 续读解析结果（听书→阅读同步可能改写起始章/段内位置）。 */
class FqReaderResumePos {
  readonly index: number;
  readonly domPos: string;

  constructor(index: number, domPos: string) {
    this.index = index;
    this.domPos = domPos;
  }
}

@ComponentV2
export struct ReaderPage {
  @Local loadingState: boolean = true;
  @Local errorMsg: string = '';
  @Local menuVisible: boolean = false;
  @Local sheetVisible: boolean = false;
  /** 目录打开令牌：每次打开 +1（公共 FqCatalogSheet 据此重置搜索/排序并定位当前章）。 */
  @Local sheetOpenToken: number = 0;
  /** 章评半模态（标题栏评论键呼出；当前章章评，内容为公共 FqCommentSheet）。 */
  @Local commentSheetVisible: boolean = false;
  /** 章评打开令牌：每次打开 +1（公共 FqCommentSheet 据此重拉当前章章评）。 */
  @Local commentOpenToken: number = 0;
  /** 书旗书评当前页（H5 页码，从 1 起；重开由加载器复位）。 */
  private shuqiCommentPage: number = 1;
  /** 书旗书评 authorId（首拉由后端补，后续翻页回传）。 */
  private shuqiCommentAuthorId: string = '';
  /** 段评半模态（段尾气泡呼出）。 */
  @Local paraSheetVisible: boolean = false;
  @Local paraSheetParaIndex: number = -1;
  /** 段评懒加载源（LazyForEach）；已加载数另存 @Local 驱动空态。 */
  private paraSource: FqParaCommentSource = new FqParaCommentSource();
  @Local paraCount: number = 0;
  @Local paraLoading: boolean = false;
  @Local paraError: string = '';
  /** 段评分页：触底续拉（cursor 数字偏移）与底态。 */
  @Local paraHasMore: boolean = false;
  @Local paraLoadingMore: boolean = false;
  @Local paraMoreFailed: boolean = false;
  private paraNextOffset: number = 0;
  /** 段评加载代际：换段/重开作废在途请求的迟到写入。 */
  private paraLoadGen: number = 0;
  /** 书签半模态（标题栏「书签」呼出；条目由本页持有，增删后刷新）。 */
  @Local bookmarkSheetVisible: boolean = false;
  /** 选中正文 → 添加替换规则半模态（预填选中文本，填写替换内容后保存）。 */
  @Local replaceEditorVisible: boolean = false;
  @Local replaceEditorPattern: string = '';
  /** 长按段落菜单锚点坐标（窗口全局 vp，长按时更新）。 */
  @Local textMenuAnchorX: number = 0;
  @Local textMenuAnchorY: number = 0;
  /** 换源半模态（书源书）：状态与搜索执行在 FqLegadoSwitchSheet（view/sheet 独立文件），
   *  页面只持有实例与显隐；关闭即停止后台搜索。 */
  @Local switchSheetVisible: boolean = false;
  @Local switchState: FqLegadoSwitchState = new FqLegadoSwitchState();
  private switchApplying: boolean = false;
  @Local bookmarkItems: FqReaderBookmark[] = [];
  /** 下拉书签跟手位移（阻尼后，vp；0 = 无下拉）。 */
  @Local bookmarkPullVp: number = 0;
  /** 下拉累计原始距离（vp）。 */
  private pullDistanceVp: number = 0;
  /** 下拉已达阈值（松手提交）。 */
  private pullArmed: boolean = false;
  /** 下拉起手时当前页已有书签（下拉变删除）。 */
  private pullRemoving: boolean = false;
  /** 下拉会话中（起手到松手）。 */
  private pullSession: boolean = false;
  /** 眉页/眉脚字体族（随阅读字体档位注册；空串回退系统默认）。 */
  @Local readerFontFamily: string = '';
  /** 阅读时手势条避让高（menuVisible=false 时记录，避免工具栏呼出/关闭导致眉脚跳高）。 */
  @Local readingBottomRect: number = 0;
  @Local chapterIndex: number = 0;
  /** store 版本总线（正文替换规则变更时重排当前章）。 */
  @Local storeBus: FqStoreBus = fqStoreBus;
  @Local totalChapters: number = 0;
  @Local fontSize: number = 19;
  @Local lineHeight: number = 1.9;
  @Local themeIndex: number = 0;
  /** 阅读页深浅模式（仅本页生效，离页恢复系统）：跟随系统 / 深色 / 浅色。 */
  @Local readerColorMode: number = FQ_READER_MODE_FOLLOW;
  /** 阅读页窗口亮度百分比（仅本页生效，离页恢复跟随系统）。 */
  @Local brightnessPercent: number = 100;
  /** 环境光自动亮度开关（激活时图标主题色，订阅环境光实时调亮度）。 */
  @Local autoBrightness: boolean = false;
  /** 跟随系统亮度开关（激活时亮度滑块与自动亮度不可调，窗口亮度跟随系统）。 */
  @Local followSystemBrightness: boolean = false;
  private brightnessApplied: boolean = false;
  private ambientListening: boolean = false;
  private ambientSmoothPercent: number = -1;
  @Local flipIndex: number = 0;
  /** 双页栏布局：0 自动 / 1 单栏（默认）/ 2 双栏；仅分页模式生效（上下滚动恒单栏）。 */
  @Local columnMode: number = 1;
  @Local fontIndex: number = 0;
  @Local showParagraphComment: boolean = true;
  /** 段评气泡颜色（空 = 跟随主题默认图标色；#RRGGBB / #AARRGGBB）。 */
  @Local paragraphCommentColor: string = '';
  /** 段评气泡样式（0 圆角 / 1 方形 / 2 圆形 / 3 胶囊）。 */
  @Local paragraphCommentStyle: number = 0;
  /** 对话高亮色（空 = 关闭；#RRGGBB / #AARRGGBB，引号内文本底色）。 */
  @Local dialogueHighlightColor: string = '';
  /** 对话高亮底色开关（三开关可组合，全关 = 关闭高亮）。 */
  @Local dialogueBgOn: boolean = true;
  /** 对话高亮下划线开关（线型见 dialogueUnderlineStyle）。 */
  @Local dialogueUnderlineOn: boolean = false;
  /** 对话高亮字色开关。 */
  @Local dialogueFontColorOn: boolean = false;
  /** 下划线线型（0-4 对应 TextDecorationStyle 五种线型）。 */
  @Local dialogueUnderlineStyle: number = 0;
  /** 音量键翻页开关（AppState 全局共享：设置页/小说阅读/漫画阅读三处开关实时同步）。 */
  @Computed
  get volumeKeyPaging(): boolean {
    return appState.volumeKeyPaging;
  }
  /** 自动翻页开关与间隔（秒/页；仅阅读页生效，呼出菜单/弹窗/sheet 时自动暂停）。 */
  @Local autoPageTurn: boolean = false;
  @Local autoPageTurnSeconds: number = FQ_AUTO_PAGE_TURN_DEFAULT_SECONDS;
  /** 自动翻页扫描进度（0-1；扫过的段落覆盖半透暗色遮罩，暂停时保留进度）。 */
  @Local autoPageTurnProgress: number = 0;
  private autoTurnTickTimer: number = -1;
  private autoTurnRemainingMs: number = 0;
  private autoTurnDurationMs: number = 0;
  /** 当前书是否在书架（标题栏菜单书架项实时判定；直接查 store，避免 @Computed 在 bookId 就绪前缓存空值）。 */
  private isInShelf(): boolean {
    return this.bookId.length > 0 && FqShelfStore.contains(this.bookId);
  }
  /** 自定义阅读主题列表（themeIndex=3 时经 customThemeId 选定生效条目）。 */
  @Local customThemes: FqCustomReaderTheme[] = [];
  @Local customThemeId: string = '';
  /** 自定义阅读字体列表（fontIndex=3 时经 customFontId 选定生效条目）。 */
  @Local customFonts: FqCustomReaderFont[] = [];
  @Local customFontId: string = '';
  /** 系统字体族名（fontIndex=4 时生效；系统已装载直接引用，无需拷贝注册）。 */
  @Local systemFontFamily: string = '';
  /** 眉页上下偏移（vp，-20~20，默认 0；正值向下；自定义主题可覆盖）。 */
  @Local headerOffsetVp: number = 0;
  /** 眉脚上下偏移（vp，-20~20，默认 0；正值向下；自定义主题可覆盖）。 */
  @Local footerOffsetVp: number = 0;
  /** 正文左右避让距离（vp，0~60，默认 0；叠加在基础边距上；自定义主题可覆盖）。 */
  @Local sideAvoidVp: number = 0;
  /** 当前章分页结果 / 邻章预载缓存（引用替换驱动翻页容器刷新）。 */
  @Local curLayout: FqChapterLayout | null = null;
  @Local prevLayout: FqChapterLayout | null = null;
  @Local nextLayout: FqChapterLayout | null = null;
  /** 当前页（章内页下标）。 */
  @Local pageIndex: number = 0;
  /** 眉脚电量百分比（-1 未知；时钟由 TextClock 自渲染）。 */
  @Local batteryLevel: number = -1;
  /** 当前页章内偏移（整书页码用）。 */
  @Local shownPageOffset: number = 0;
  /** 边听边读：高亮段落下标（-1 无高亮）。 */
  @Local highlightParaIndex: number = -1;
  /** 章内查找：标题栏底部查找框展开/输入值/已应用关键词。 */
  @Local findVisible: boolean = false;
  @Local findInput: string = '';
  @Local findQuery: string = '';
  /** 章内查找命中（本章段落）与当前选中下标（-1 无）。 */
  @Local findHits: FqFindHit[] = [];
  @Local findHitIndex: number = -1;
  @Local findTruncated: boolean = false;
  /** 边听边读模式（进入时消费 ReaderNavParams.listenAlong）。 */
  private listenAlong: boolean = false;
  /** 听书播控样式（'ball' 播控球（默认）/ 'bottom' 底部胶囊；仅阅读页生效，其他页面始终播控球）。 */
  @Local listenControlStyle: string = 'ball';
  /** 本页因播控样式手动隐藏过播控球（onHidden/覆盖跳转前按标记复位，不干扰其他隐藏球页面）。 */
  private ballHidByReader: boolean = false;
  /** 只读来源（书旗）：旁路番茄网络请求/段评/听书/阅读时长统计；进度与章节缓存照常落本机（shuqi: 前缀键隔离）。 */
  private readOnly: boolean = false;
  /** 只读模式正文加载器（章节正文由来源页注入，null 时章节正文为空）。 */
  private chapterLoader: ((chapter: FqChapter) => Promise<string>) | null = null;
  /** 上次已消费的字幕 cue 下标（-2 强制首刷）。 */
  private lastCueIndex: number = -2;
  /** 段落匹配游标（字幕与段落均单调，向前优先）。 */
  private paraCursor: number = 0;
  /** 上次已消费的离线朗读片段（去重，片段变化才重匹配）。 */
  private lastTtsCue: string = '';
  /** 去空白段落数组（字幕文本匹配用，与 curLayout.paragraphs 同步重建）。 */
  private normParas: string[] = [];
  /** 手动翻离朗读章时的锚点 cue 键（首个 cue 只记录，cue 推进后才跳回朗读章）。 */
  private awayAnchorCueKey: string = '';
  /** 上下滚动模式列表窗口全局横向偏移（vp，onAreaChange 捕获；边听边读段落单击转发坐标换算用）。 */
  private verticalListGlobalXVp: number = 0;
  private bookId: string = '';
  private kind: string = 'book';
  private bookTitle: string = '';
  private startChapterIndex: number = -1;
  /** 外部定位章内段（分享链接 dp / 书旗 ci+dp 直达；空 = 不定位）。 */
  private initialDomPos: string = '';
  /** 预览模式（分享「保持我的进度」）：本次退出前不写阅读进度/已读章节。 */
  private previewNoSave: boolean = false;
  private chapters: FqChapter[] = [];
  private filesDir: string = '';
  private loadToken: number = 0;
  private clockTimer: number = -1;
  /** 标题栏菜单（@Local：PC 全屏切换后整体重赋值，驱动右上角全屏按钮图标刷新）。 */
  @Local titleBarOp: TitleBarContentOptions | undefined = undefined;
  /** 进入 PC 沉浸全屏前窗口已是系统全屏（平板全屏形态）：退出时不 recover，保持系统全屏。 */
  private pcFsWasFullScreen: boolean = false;
  /** 排版几何缓存（重排/开章时重建，渲染期间引用稳定）。
   *  @Local：重赋值驱动眉页/眉脚区高、FqPageCanvas metrics、上下滚动条目字号等
   *  读取处即时重渲染（普通字段不建依赖，避让区/字号变化曾不传播）。 */
  @Local cachedMetrics: FqReaderLayoutMetrics = new FqReaderLayoutMetrics();
  /** 各章实测页数与冻结估算（整书页码，对齐 ReaderPage 行为）。 */
  private chapterPages: Map<number, number> = new Map();
  private chapterEstimate: Map<number, number> = new Map();
  /** 已读章节集合（翻过章末/下一章时标记读毕，目录进度用；目录跳转不标记）。 */
  private readChapters: Set<number> = new Set();
  /** 上下滚动模式：章尾追加中。 */
  @Local verticalAppending: boolean = false;
  private verticalSource: FqVerticalPageSource = new FqVerticalPageSource();
  private verticalScroller: Scroller = new Scroller();
  /** 外部动画翻页触发器（音量键）：FqReaderFlip 挂载时注册，走触区点击同款动画。 */
  private flipTurn: FqFlipTurnController = new FqFlipTurnController();
  /** 上下滚动已到最后一章提示去重。 */
  private verticalEndedToastOnce: boolean = false;
  /** 上下滚动定位中（源重建到 scrollToIndex 生效前忽略滚动回调，防进度被首屏覆写）。 */
  private verticalPositioning: boolean = false;
  /** 上下滚动首可见段（章内段下标，重排保位用）。 */
  /** 上下滚动模式当前首可见段（@Local：滚动变化驱动右上角书签丝带重算）。 */
  @Local verticalCurPara: number = 0;
  /** 上下滚动源中已载入的最高章下标（章尾提前追加下一章，防整屏翻页被截成半屏）。 */
  private verticalMaxChapter: number = -1;
  /** 封面（跳转参数透传，阅读页→听书页显示用）。 */
  private readerCover: string = '';
  /** 书源书阅读上下文（legado:{hash} 只读链路：正文加载/目录自拉）。 */
  private legadoCtx: FqLegadoReaderContext | null = null;
  /** 书源小说章节预下载代数（切章/换源/离页作废在途预下载）。 */
  private preloadOfflineToken: number = 0;
  /** 页面当前可见（NavDestination onShown/onHidden 维护；被压栈隐藏时注销音量键拦截）。 */
  private pageShown: boolean = true;
  /** 状态栏隐藏延迟定时器：push/返回转场（~400ms）进行中不隐藏状态栏，
   *  否则窗口避让区在转场中途塌陷，底层书架（实时绑 topRect）在白页下上跳，
   *  直读进入时观感像页面被怼一下/从左侧划入，且随异步时序随机出现。 */
  private systemBarDeferTimer: number = -1;
  /** 沉浸系统栏仲裁令牌（fqAcquireImmersiveBar）：快速退出→再进入时，
   *  旧实例的在途状态栏恢复/延迟书架刷新凭此令牌跳过，不再落进新转场中途。 */
  private immersiveToken: number = 0;
  /** 返回退出已发起（等待状态栏恢复落地后 pop）：防等待期间重复返回触发多次 pop。 */
  private exitingByBack: boolean = false;
  /** 退出转场内容收起（@Local 驱动重渲染）：返回键发起退出时置位，正文/浮层整树
   *  Visibility.None 不再参与绘制，退出转场期间出页只剩纯色背景——主页重组与
   *  封面重解码不再与重内容出页同帧抢渲染（方案 B：带动画退出不掉帧）。 */
  @Local exitContentCollapsed: boolean = false;
  /** 进入阅读页的 push 转场窗口（~450ms）：期间首章排版结果暂存不上屏，
   *  避免内容树搭建（curLayout 赋值）与转场动画抢 UI 线程导致掉帧。 */
  private pushTransitionActive: boolean = true;
  /** push 转场窗口定时器（-1 表示无；aboutToDisappear 配套清理）。 */
  private pushTransitionTimer: number = -1;
  /** 转场窗口期暂存的首次内容上屏回调（窗口结束取出执行后置 null）。 */
  private pendingPushApply: (() => void) | null = null;
  /** 字体注册在途去重（转场期预热与 openChapter 共用同一 promise，完成后复位）；
   *  换字体场景仍直调 prepareReaderFont，强制重新准备不命中去重。 */
  private fontPreparePromise: Promise<void> | null = null;

  aboutToAppear(): void {
    this.bookId = ReaderNavParams.id;
    this.kind = ReaderNavParams.kind;
    this.bookTitle = ReaderNavParams.title;
    this.readerCover = ReaderNavParams.cover;
    this.readOnly = ReaderNavParams.readOnly;
    ReaderNavParams.readOnly = false;
    this.chapters = ReaderNavParams.presetChapters;
    ReaderNavParams.presetChapters = [];
    this.chapterLoader = ReaderNavParams.chapterLoader;
    ReaderNavParams.chapterLoader = null;
    this.legadoCtx = ReaderNavParams.legadoCtx;
    ReaderNavParams.legadoCtx = null;
    // 书旗统一键（shuqi: 前缀）：无论来源一律走只读链路（旁路番茄请求/段评/统计）；
    // 未注入正文加载器的入口（书架/历史/搜索「点击书籍直接进入阅读」）补默认书旗加载器，
    // 目录由 load() 自拉（成功写章节缓存，离线回退缓存目录/正文续读）
    if (fqIsShuqiBookId(this.bookId)) {
      this.readOnly = true;
      if (this.chapterLoader === null) {
        const rawShuqiBookId: string = fqShuqiRawBookId(this.bookId);
        this.chapterLoader = (chapter: FqChapter): Promise<string> => {
          return FqBackend.get().shuqiChapterText(rawShuqiBookId, chapter.itemId, chapter.title);
        };
      }
    }
    // 七猫统一键（qimao: 前缀）：同书旗只读链路，未注入加载器的入口补默认七猫加载器
    if (fqIsQimaoBookId(this.bookId)) {
      this.readOnly = true;
      if (this.chapterLoader === null) {
        const rawQimaoBookId: string = fqQimaoRawBookId(this.bookId);
        this.chapterLoader = (chapter: FqChapter): Promise<string> => {
          return FqBackend.get().qimaoChapterText(rawQimaoBookId, chapter.itemId, chapter.title);
        };
      }
    }
    // 书源书统一键（legado:{hash} 书架 id）：同书旗只读链路（旁路番茄请求/段评/统计）；
    // 未注入上下文/加载器的入口（分享直达等）按书架记录重建上下文并补默认加载器，
    // 目录由 load() 自拉（成功写章节缓存，离线回退缓存目录/正文续读）
    if (fqIsLegadoShelfId(this.bookId)) {
      this.readOnly = true;
      if (this.chapterLoader === null) {
        const ctx: FqLegadoReaderContext | null = this.legadoCtx !== null
          ? this.legadoCtx : FqLegadoReaderContext.fromShelfId(this.bookId);
        if (ctx !== null) {
          this.legadoCtx = ctx;
          this.chapterLoader = (chapter: FqChapter): Promise<string> => {
            return ctx.loadText(chapter);
          };
        }
      }
    }
    // 预载本书书签：右上角色带标识（已收藏页）渲染依赖 bookmarkItems
    this.reloadBookmarkItems();
    // PC 布局：进入阅读页隐藏左侧主导航，内容区铺满（PlayerPage 同款）
    appState.hidePcSideNav = true;
    // 书架状态先就绪（同步 init），标题栏收藏图标按在架状态初建
    FqShelfStore.init(getContext(this));
    this.rebuildTitleBar();
    this.startChapterIndex = ReaderNavParams.chapterIndex;
    ReaderNavParams.chapterIndex = -1;
    this.initialDomPos = ReaderNavParams.initialDomPos;
    ReaderNavParams.initialDomPos = '';
    this.previewNoSave = ReaderNavParams.previewNoSave;
    ReaderNavParams.previewNoSave = false;
    this.listenAlong = ReaderNavParams.listenAlong;
    ReaderNavParams.listenAlong = false;
    // 跟读标记同步全局：播控球据此把进入听书页改为覆盖进入（跟读↔听书 循环不叠栈）
    appState.listenAlongReading = this.listenAlong;
    // 听书播控样式：'bottom' = 阅读页隐藏播控球、底部中间显示播放/暂停键（onShown 应用）
    this.listenControlStyle = FqAppSettingsStore.getListenControlStyle();
    FqReaderStore.init(getContext(this));
    FqLocalBookStore.init(getContext(this));
    FqReadStatsStore.init(getContext(this));
    // 初始避让高度（@Monitor 只在变化时触发，需在此先取一次，否则眉脚区基准少 bottomRect）
    this.readingBottomRect = appState.bottomRect;
    const settings = FqReaderStore.getSettings();
    this.fontSize = settings.fontSize;
    this.lineHeight = settings.lineHeight;
    this.themeIndex = settings.themeIndex;
    this.flipIndex = settings.flipIndex;
    this.columnMode = settings.columnMode;
    this.fontIndex = settings.fontIndex;
    this.showParagraphComment = settings.showParagraphComment;
    this.paragraphCommentColor = settings.paragraphCommentColor;
    this.paragraphCommentStyle = settings.paragraphCommentStyle;
    this.dialogueHighlightColor = settings.dialogueHighlightColor;
    this.dialogueBgOn = settings.dialogueBgOn;
    this.dialogueUnderlineOn = settings.dialogueUnderlineOn;
    this.dialogueFontColorOn = settings.dialogueFontColorOn;
    this.dialogueUnderlineStyle = settings.dialogueUnderlineStyle;
    this.customThemes = settings.customThemes;
    this.customThemeId = settings.customThemeId;
    this.customFonts = settings.customFonts;
    this.customFontId = settings.customFontId;
    this.systemFontFamily = settings.systemFontFamily;
    this.headerOffsetVp = settings.headerOffsetVp;
    this.footerOffsetVp = settings.footerOffsetVp;
    this.sideAvoidVp = settings.sideAvoidVp;
    this.readerColorMode = settings.readerAppearanceMode >= 0
      ? settings.readerAppearanceMode : this.initialReaderMode();
    // 侧边亮度/自动亮度/跟随系统：持久化值优先；未自定义（-1）时滑块对齐当前屏幕实际亮度
    this.followSystemBrightness = settings.readerFollowSystemBrightness;
    this.brightnessPercent = settings.readerBrightness >= 0
      ? settings.readerBrightness : fqCurrentScreenBrightnessPercent();
    this.autoBrightness = settings.readerAutoBrightness && !this.followSystemBrightness;
    this.brightnessApplied = !this.followSystemBrightness
      && (settings.readerBrightness >= 0 || this.autoBrightness);
    this.autoPageTurn = settings.autoPageTurn;
    this.autoPageTurnSeconds = Math.min(FQ_AUTO_PAGE_TURN_MAX_SECONDS,
      Math.max(FQ_AUTO_PAGE_TURN_MIN_SECONDS, Math.round(settings.autoPageTurnSeconds)));
    this.syncReaderColorMode();
    this.filesDir = getContext(this).filesDir;
    // 章页表按 bookId 键隔离（书旗 shuqi: 前缀与番茄互不干扰）
    this.chapterPages = FqReaderStore.getChapterPages(this.bookId);
    this.refreshFooterStatus();
    this.clockTimer = setInterval((): void => {
      this.refreshFooterStatus();
      // 阅读页驻留累计今日已读时长（30s 心跳，按书+全局双层）；只读来源不计入统计
      if (!this.readOnly) {
        FqReadStatsStore.addBookSeconds(this.bookId, 30, this.kind, this.bookTitle, this.readerCover);
      }
    }, 30000);
    this.cachedMetrics = this.buildMetrics();
    // 接管沉浸系统栏仲裁：作废上一阅读实例退出时仍在途的状态栏恢复请求
    this.immersiveToken = fqAcquireImmersiveBar();
    this.deferSystemBarHide();
    this.attachSettingsBus();
    // 字体注册提前预热：与 load()/正文拉取并行，缩小首章排版前的等待窗口
    void this.ensureReaderFont().catch((): void => {});
    this.load();
    // push 转场窗口结束才允许暂存的首章排版结果上屏：窗口内只显示加载骨架，
    // 转场动画全程不抢 UI 线程；窗口期退出由 aboutToDisappear 清理并有 token 校验兜底
    this.pushTransitionTimer = setTimeout((): void => {
      this.pushTransitionTimer = -1;
      this.pushTransitionActive = false;
      const apply: (() => void) | null = this.pendingPushApply;
      this.pendingPushApply = null;
      if (apply !== null) {
        apply();
      }
    }, 450);
  }

  aboutToDisappear(): void {
    this.pageShown = false;
    this.clearAutoPageTurnTimer();
    FqWindowManager.setKeepScreenOn('reader_auto_turn', false);
    this.restoreSystemColorMode();
    this.stopAmbientLight();
    if (this.autoBrightness) {
      FqReaderStore.saveReaderBrightness(this.brightnessPercent, true, false);
    }
    this.restoreWindowBrightness();
    this.cancelSystemBarHide();
    // 转场窗口清理：定时器取消 + 暂存上屏回调作废（闭包内 token 校验双重兜底）
    if (this.pushTransitionTimer >= 0) {
      clearTimeout(this.pushTransitionTimer);
      this.pushTransitionTimer = -1;
    }
    this.pushTransitionActive = false;
    this.pendingPushApply = null;
    // 记录退出时刻（≈pop 转场起点，backpress 未走到的退出路径在此兜底记录）
    fqNoteImmersiveExit();
    // 已被新沉浸实例接管（快速退出→再进入）则不恢复，避免状态栏落进新转场中途
    if (fqImmersiveBarHeldBy(this.immersiveToken)) {
      this.applySystemBar(true);
    }
    // 页面销毁兜底注销音量键拦截（onHidden 被跳过时仍能恢复系统音量）
    FqVolumeKeyPaging.disable();
    this.loadToken += 1;
    this.saveProgressNow();
    // 内嵌书架页无 onShown，短读（整书百分比未变）不会触发总线：
    // 离页强制 +1，保证「最近观看」排序即时刷新；延迟到 pop 转场（~400ms）
    // 后触发，避免书架全量重建与退出动画同帧竞争掉帧。
    // 定时器集中调度 + 令牌守卫：快速退出→再进入阅读时，进书点击（fqPushBookOrDetail）
    // 会在 push 前取消本刷新（否则全量重建落进新转场中途，书架在白色加载页下
    // 整表跳动，即观感「白页怼一下/左划」的元凶）；未被取消但已被新沉浸实例
    // 接管时同样跳过。
    fqSchedulePendingShelfRefresh(400, (): void => {
      if (fqImmersiveBarHeldBy(this.immersiveToken)) {
        fqStoreBus.readerProgressBookId = this.bookId;
        fqStoreBus.readerProgressVersion++;
      }
    });
    fqReaderSettingsBus.handler = null;
    DialogManager.CloseDialog();
    if (this.clockTimer >= 0) {
      clearInterval(this.clockTimer);
      this.clockTimer = -1;
    }
    // 离页退出 PC 沉浸全屏并恢复左侧主导航可见
    this.exitPcFullscreenOnLeave();
    appState.hidePcSideNav = false;
    // 跟读页销毁清全局标记（仅跟读页清，避免普通阅读页销毁误清并存跟读页的标记）
    if (this.listenAlong) {
      appState.listenAlongReading = false;
    }
  }

  /** 重建标题栏菜单（原 HDS 标题栏框架，对齐 Legado 书源页：评论/听书快捷图标 + dot_grid_2x2 更多菜单按钮）。
   *  更多菜单走 FqMenu（锚点见内容层 READER_TITLE_MORE_ANCHOR_ID），每次打开重建条目以实时显示书架状态。 */
  private rebuildTitleBar(_forceRefresh: boolean = false): void {
    const menus: Array<HdsNavigationMenuItemOptions> = [];
    if (this.showReaderCommentQuickEntry()) {
      menus.push({
        content: {
          icon: $r('sys.symbol.message'),
          label: this.readOnly ? '书评' : '段评',
          action: (): void => {
            this.openCommentSheet();
          },
        },
      });
    }
    menus.push({
      content: {
        icon: $r('sys.symbol.waveform_headphones'),
        label: '听书',
        action: (): void => {
          this.openListenFromReader();
        },
      },
    });
    menus.push({
      content: {
        icon: $r('sys.symbol.dot_grid_2x2'),
        label: '更多',
        action: (): void => {
          this.openReaderMoreMenu();
        },
      },
    });
    // 查找栏常驻 bottomBuilder 插槽（高度随 findVisible 0 ↔ 展开高），配合 animateTo 做展开/收起动画
    const bottom: BottomBuilderParams = {
      builder: (): void => {
        this.TitleFindBuilder();
      },
      height: this.findExtraHeight(),
    };
    this.titleBarOp = titleBarOf(this.bookTitle, undefined, menus, bottom);
  }

  /** 标题栏是否显示评论/书评快捷入口（非只读且非本地书=段评；书旗只读=书评）。 */
  private showReaderCommentQuickEntry(): boolean {
    if (this.readOnly) {
      return fqIsShuqiBookId(this.bookId);
    }
    return !FqLocalBookStore.isLocalBookId(this.bookId);
  }

  /** 向阅读页更多菜单追加条目（FqMenu 文本条目）。 */
  private appendReaderMenuItem(items: FqMenuItem[], label: string, onAction: () => void): void {
    const item: FqMenuItem = new FqMenuItem();
    item.label = label;
    item.onAction = onAction;
    items.push(item);
  }

  /** 标题栏「更多」菜单（对齐书源页「更多」）：每次打开按当前在架状态重建条目，书架项文案实时为「加入书架 / 移出书架」。 */
  private openReaderMoreMenu(): void {
    const items: FqMenuItem[] = [];
    const isLocalBook: boolean = FqLocalBookStore.isLocalBookId(this.bookId);
    if (!this.readOnly && !isLocalBook) {
      this.appendReaderMenuItem(items, this.isInShelf() ? '移出书架' : '加入书架', (): void => {
        this.toggleShelf();
      });
    }
    this.appendReaderMenuItem(items, '章内查找', (): void => {
      this.openFind();
    });
    this.appendReaderMenuItem(items, '正文替换', (): void => {
      this.openReplaceRules();
    });
    this.appendReaderMenuItem(items, '书签', (): void => {
      this.openBookmarkSheet();
    });
    if (this.readOnly && fqIsLegadoShelfId(this.bookId)) {
      this.appendReaderMenuItem(items, '换源', (): void => {
        this.openSwitchSource();
      });
    }
    if (useSidebarLayout(appState.WidthBp, appState.windowWidthVp, appState.displayWidthVp)) {
      this.appendReaderMenuItem(items, appState.pcImmersiveFullscreen ? '窗口' : '全屏', (): void => {
        this.togglePcFullscreen();
      });
    }
    this.appendReaderMenuItem(items, '分享', (): void => {
      FqShareKit.shareRead();
    });
    this.appendReaderMenuItem(items, '流转', (): void => {
      FqContinueKit.startInAppContinuation();
    });
    FqMenu.open(this.getUIContext(), READER_TITLE_MORE_ANCHOR_ID, items);
  }

  // ---------------------------------------------------------------------------
  // 章内查找（标题栏底部查找框：CommonSearch + 命中计数导航行；仅查当前章正文）
  // ---------------------------------------------------------------------------

  /** 打开章内查找：展开标题栏底部查找框并请求聚焦（呼出软键盘）。 */
  private openFind(): void {
    this.menuVisible = true;
    this.getUIContext().animateTo({ duration: 260, curve: Curve.EaseOut }, (): void => {
      this.findVisible = true;
      this.rebuildTitleBar();
    });
    const focusController = this.getUIContext().getFocusController();
    setTimeout((): void => {
      try {
        focusController.requestFocus(READER_FIND_FOCUS_ID);
      } catch (e) {
        // 查找框尚未挂载时忽略
      }
    }, 320);
  }

  /** 关闭章内查找：收起查找框并清空命中高亮。 */
  private closeFind(): void {
    if (!this.findVisible) {
      return;
    }
    this.findInput = '';
    this.clearFindResult();
    this.getUIContext().animateTo({ duration: 220, curve: Curve.EaseIn }, (): void => {
      this.findVisible = false;
      this.rebuildTitleBar();
    });
  }

  /** 清空查找命中与当前项（输入清空/切章时；保留输入框文本）。 */
  private clearFindResult(): void {
    this.findQuery = '';
    this.findHits = [];
    this.findHitIndex = -1;
    this.findTruncated = false;
  }

  /** 应用查找关键词：搜索当前章正文并跳到首处命中。 */
  private applyFindQuery(): void {
    const query: string = this.findInput.trim();
    const layout: FqChapterLayout | null = this.curLayout;
    if (query.length === 0 || layout === null) {
      this.clearFindResult();
      return;
    }
    const outcome: FqFindOutcome = fqFindParagraphHits(layout.paragraphs, query, READER_FIND_MAX_HITS);
    this.findQuery = query;
    this.findHits = outcome.hits;
    this.findTruncated = outcome.truncated;
    this.findHitIndex = outcome.hits.length > 0 ? 0 : -1;
    if (outcome.hits.length > 0) {
      this.jumpToFindHit(0);
    }
  }

  /** 上一个/下一个命中（循环切换）。 */
  private stepFindHit(step: number): void {
    const total: number = this.findHits.length;
    if (total === 0) {
      return;
    }
    const cur: number = this.findHitIndex;
    const next: number = cur < 0
      ? (step > 0 ? 0 : total - 1) : (cur + step + total) % total;
    this.jumpToFindHit(next);
  }

  /** 跳到第 index 处命中：翻页/滚到命中段落并刷新当前命中高亮。 */
  private jumpToFindHit(index: number): void {
    const layout: FqChapterLayout | null = this.curLayout;
    if (layout === null || index < 0 || index >= this.findHits.length) {
      return;
    }
    this.findHitIndex = index;
    const para: number = this.findHits[index].paraIndex;
    const pageIdx: number = fqPageIndexForPosition(layout.pages, para, 0);
    if (pageIdx !== this.pageIndex) {
      this.pageIndex = pageIdx;
      this.shownPageOffset = pageIdx;
      this.afterPageShown();
    }
    if (this.flipIndex === 2) {
      const target: number = this.verticalSource.indexOf(this.chapterIndex, para);
      if (target >= 0) {
        this.verticalScroller.scrollToIndex(target, true);
      }
    }
  }

  /** 查找状态文案（初始提示 / 无结果 / 命中计数 / 截断提示）。 */
  private findStatusText(): string {
    if (this.findQuery.length === 0) {
      return '查找本章正文，回车搜索';
    }
    if (this.findHits.length === 0) {
      return '本章没有匹配文字';
    }
    const pos: string = this.findHitIndex >= 0
      ? `第 ${this.findHitIndex + 1} / ${this.findHits.length} 处匹配`
      : `共 ${this.findHits.length} 处匹配`;
    return this.findTruncated ? `${pos} · 仅显示前 ${this.findHits.length} 处` : pos;
  }

  /** 标题栏查找扩展区高度：搜索行 + 命中导航行 + 间距/底部留白（与 TitleFindBuilder 内容高一致）。 */
  private findExtraHeight(): number {
    return this.findVisible
      ? READER_FIND_SEARCH_ROW_HEIGHT + READER_FIND_NAV_ROW_HEIGHT + READER_FIND_EXTRA_PADDING : 0;
  }

  /** 章内查找命中区间（带当前选中标记；非当前章/未查时为空）。 */
  private findRangesForLayout(layout: FqChapterLayout | null): FqFindRange[] {
    const ranges: FqFindRange[] = [];
    if (!this.findVisible || this.findQuery.length === 0 || layout === null) {
      return ranges;
    }
    if (layout.chapterIndex !== this.chapterIndex) {
      return ranges;
    }
    for (let i: number = 0; i < this.findHits.length; i++) {
      const hit: FqFindHit = this.findHits[i];
      ranges.push(new FqFindRange(hit.paraIndex, hit.start, hit.end, i === this.findHitIndex));
    }
    return ranges;
  }

  /** 查找命中底色（主题色派生；当前选中一处更深）。 */
  private findHighlightColor(current: boolean): ResourceColor {
    const night: boolean = this.theme().night;
    if (current) {
      return FqColorUtils.withOpacity(appState.accentColor, night ? 0.55 : 0.42);
    }
    return FqColorUtils.withOpacity(appState.accentColor, night ? 0.3 : 0.2);
  }

  /** 上下滚动模式：段落是否处于章内查找命中所在段（仅当前章，标题段不参与）。 */
  private verticalFindActive(item: FqVerticalTextItem): boolean {
    if (!this.findVisible || this.findQuery.length === 0 || item.chapterIndex !== this.chapterIndex
      || item.paraIndex <= 0) {
      return false;
    }
    for (const hit of this.findHits) {
      if (hit.paraIndex === item.paraIndex) {
        return true;
      }
    }
    return false;
  }

  /** 上下滚动模式段落：对话区间 + 查找命中联合分段（整段，baseOffset=0）。 */
  private verticalFindSegments(item: FqVerticalTextItem): FqFindSegment[] {
    if (item.paraIndex < 0 || item.paraIndex >= item.layout.paragraphs.length) {
      return [];
    }
    const paragraph: string = item.layout.paragraphs[item.paraIndex];
    const dialRanges: FqDialogueRange[] = this.effDialogueHighlightColor().length > 0 && this.effDialogueFormsOn()
      ? this.verticalDialogueRanges(item) : [];
    return fqFindLineSegments(paragraph, 0, item.paraIndex, dialRanges,
      this.findRangesForLayout(item.layout));
  }

  /** 标题栏底部章内查找栏（搜索框 + 命中计数导航行：上一个/下一个/完成）；展开/收起随 animateTo 滑动淡入淡出。 */
  @Builder
  private TitleFindBuilder() {
    Column() {
      if (this.findVisible) {
        Column({ space: 2 }) {
          CommonSearch({
            searchValue: this.findInput,
            placeholderValue: '查找本章正文',
            focusId: READER_FIND_FOCUS_ID,
            submit: (_value: string, _event: SubmitEvent): void => {
              this.applyFindQuery();
            },
            change: (value: string): void => {
              this.findInput = value;
            },
            didDelete: (): void => {
              this.clearFindResult();
            },
          })
            .width('100%')
            .padding({ left: 16, right: 16 })
          Row({ space: 14 }) {
            Text(this.findStatusText())
              .fontSize(12)
              .fontColor($r('sys.color.font_secondary'))
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .layoutWeight(1)
            if (this.findHits.length > 0) {
              SymbolGlyph($r('sys.symbol.chevron_up'))
                .fontSize(18)
                .fontColor([$r('sys.color.font_primary')])
                .onClick((): void => {
                  this.stepFindHit(-1);
                })
              SymbolGlyph($r('sys.symbol.chevron_down'))
                .fontSize(18)
                .fontColor([$r('sys.color.font_primary')])
                .onClick((): void => {
                  this.stepFindHit(1);
                })
            }
            Text('完成')
              .fontSize(13)
              .fontColor(appState.accentColor)
              .onClick((): void => {
                this.closeFind();
              })
          }
          .width('100%')
          .height(READER_FIND_NAV_ROW_HEIGHT)
          .padding({ left: 16, right: 16 })
          .alignItems(VerticalAlign.Center)
        }
        .width('100%')
        .padding({ bottom: READER_FIND_EXTRA_PADDING - 2 })
        .transition(TransitionEffect.move(TransitionEdge.TOP).combine(TransitionEffect.OPACITY))
      }
    }
    .width('100%')
    .height('100%')
    .justifyContent(FlexAlign.Start)
  }

  /** PC 沉浸全屏切换：进入时 maximize(ENTER_IMMERSIVE) 窗口铺满；退出时 recover 还原窗口形态。 */
  private togglePcFullscreen(): void {
    const entering: boolean = !appState.pcImmersiveFullscreen;
    appState.pcImmersiveFullscreen = entering;
    this.rebuildTitleBar();
    window.getLastWindow(getContext(this)).then((win: window.Window): void => {
      if (entering) {
        // 记录进入前形态：已是系统全屏（平板全屏形态）则退出时不 recover
        this.pcFsWasFullScreen = win.getWindowStatus() === window.WindowStatusType.FULL_SCREEN;
        win.maximize(window.MaximizePresentation.ENTER_IMMERSIVE).catch((): void => {
        });
      } else if (!this.pcFsWasFullScreen) {
        win.recover().catch((): void => {
        });
      }
    }).catch((): void => {
    });
  }

  /** 离页退出 PC 沉浸全屏（还原窗口形态与全局标记，避免 PcMainLayout 残留沉浸态）。 */
  private exitPcFullscreenOnLeave(): void {
    if (!appState.pcImmersiveFullscreen) {
      return;
    }
    appState.pcImmersiveFullscreen = false;
    window.getLastWindow(getContext(this)).then((win: window.Window): void => {
      if (!this.pcFsWasFullScreen) {
        win.recover().catch((): void => {
        });
      }
    }).catch((): void => {
    });
  }

  /** 标题栏听书：携当前章进入听书页，从当前正在看的段落开始听（字幕定位失败回退章首）；
   *  覆盖跳转（替换栈顶）：返回不再回到旧阅读页，避免阅读页重建后进度与听书不一致。 */
  /** 打开正文替换规则页（带入当前书，添加规则时默认可选「本书」范围）。 */
  private openReplaceRules(): void {
    ReplaceRulesNavParams.bookId = this.bookId;
    ReplaceRulesNavParams.bookTitle = this.bookTitle;
    NavPathUtils.push(ROUTE_REPLACE_RULES);
  }

  private openListenFromReader(startText: string = ''): void {
    if (this.chapters.length === 0) {
      promptAction.showToast({ message: '目录加载中，请稍后再试', duration: 1500 });
      return;
    }
    ListenNavParams.bookId = this.bookId;
    ListenNavParams.tab = fqKindToTab(this.kind);
    ListenNavParams.title = this.bookTitle;
    ListenNavParams.cover = this.readerCover;
    ListenNavParams.chapters = this.chapters;
    ListenNavParams.chapterIndex = this.chapterIndex;
    ListenNavParams.startCueText = startText.trim().length > 0
      ? startText.trim() : this.currentReadingParaText();
    // 书源小说：注入书源正文上下文（听书页离线朗读/TTS 按章拉正文）
    ListenNavParams.legadoTextCtx = this.legadoCtx;
    // 覆盖跳转前复位本页手动隐藏的播控球（听书页自身经 CommonNav 隐藏球，先复位不冲突）
    if (this.ballHidByReader) {
      this.ballHidByReader = false;
      appState.hidePlaybackBall = false;
    }
    NavPathUtils.replace(ROUTE_LISTEN);
  }

  /** 当前阅读位置段落原文（翻页取页首段、上下滚动取首可见段），供听书页定位起播点。
   *  trim 去掉 buildParagraphs 补的 '\u3000\u3000' 合成缩进：TTS 原文定位是原样 indexOf，
   *  带原文没有的缩进前缀必匹配失败，会退回本章开头朗读。 */
  private currentReadingParaText(): string {
    const layout: FqChapterLayout | null = this.curLayout;
    if (layout === null) {
      return '';
    }
    let para: number = -1;
    if (this.flipIndex === 2) {
      para = this.verticalCurPara;
    } else {
      const page: FqReaderPageData | undefined = layout.pages[this.pageIndex];
      para = page !== undefined && page.startPara >= 0 ? page.startPara : -1;
    }
    if (para >= 0 && para < layout.paragraphs.length) {
      return layout.paragraphs[para].trim();
    }
    return '';
  }

  build() {
    CommonNav({
      hideTitleBar: !this.menuVisible,
      titleBarOp: this.titleBarOp,
      pageBackgroundColor: this.theme().background,
      showBrandGradient: false,
      scrollMaskExtraHeight: 0,
      tabMaskHeight: 0,
      isShowBar: true,
      isShowBarController: this.menuVisible,
      readBarKind: 'reader',
      readerBarClick: (key: string): void => {
        this.onReadBarAction(key);
      },
      onTitleTap: (): void => {
        this.openDetailFromTitle();
      },
      backPressed: (): boolean => this.handleBackPressed(),
      onShown: (): void => {
        this.pageShown = true;
        this.syncVolumeKeyConsumer();
        // PC 布局：页面可见时隐藏左侧主导航（onHidden 时被压栈页面可能已改值）
        appState.hidePcSideNav = true;
        // 上层普通阅读页 pop 回跟读页时恢复全局跟读标记（上层页 aboutToAppear 曾覆盖为 false）
        appState.listenAlongReading = this.listenAlong;
        // 听书播控样式 = 底部胶囊：隐藏播控球（CommonNav onShown 刚按默认参数复位，此处覆盖安全）
        this.listenControlStyle = FqAppSettingsStore.getListenControlStyle();
        this.ballHidByReader = this.listenControlStyle === 'bottom';
        appState.hidePlaybackBall = this.ballHidByReader;
        // 重新接管沉浸系统栏仲裁（onShown 在转场早期即触发，先于上层页销毁）
        this.immersiveToken = fqAcquireImmersiveBar();
        // 返回本页的转场同样不在中途隐藏状态栏（onShown 在转场早期即触发，重挂延迟窗口）
        if (!this.menuVisible) {
          this.deferSystemBarHide();
        }
        // 阅读主题管理页可能新建/编辑/删除过主题：以 store 为准同步（无变更时为空操作）
        void this.syncCustomThemesFromStore();
        // 重新接管本页深浅模式锁定与窗口亮度（被压栈时已还原系统）
        this.syncReaderColorMode();
        this.applyWindowBrightness();
        if (this.autoBrightness) {
          this.startAmbientLight();
        }
        this.syncAutoPageTurnTimer();
      },
      onHidden: (): void => {
        this.pageShown = false;
        this.syncVolumeKeyConsumer();
        this.clearAutoPageTurnTimer();
        this.syncAutoPageTurnKeepScreen();
        // 被压栈隐藏期间不把本页亮度/深浅模式锁定泄漏给覆盖页
        this.stopAmbientLight();
        if (this.autoBrightness) {
          FqReaderStore.saveReaderBrightness(this.brightnessPercent, true, false);
        }
        this.restoreWindowBrightness();
        this.restoreSystemColorMode();
        // 被压栈期间不定时隐藏状态栏，交由覆盖页管理；返回时 onShown 重挂
        this.cancelSystemBarHide();
        // PC 布局：被压栈隐藏时恢复左侧主导航，覆盖页正常展示
        appState.hidePcSideNav = false;
        // 本页因播控样式隐藏的播控球按标记恢复（不影响其他隐藏球页面）
        if (this.ballHidByReader) {
          this.ballHidByReader = false;
          appState.hidePlaybackBall = false;
        }
      },
    }) {
      Stack() {
        // 自定义背景图（主题档 4）：垫底全幅 Cover，正文层背景透明承接（纯色背景主题无图）
        if (this.customBgPathOf().length > 0) {
          Image(`file://${this.customBgPathOf()}`)
            .objectFit(ImageFit.Cover)
            .width('100%')
            .height('100%')
            .draggable(false)
        }
        if (this.flipIndex === 2) {
          this.VerticalBody()
        } else {
          FqReaderFlip({
            flipMode: this.flipIndex,
            hasPrev: this.flipHasPrev(),
            hasNext: this.flipHasNext(),
            turnController: this.flipTurn,
            headerZoneVp: this.cachedMetrics.headerZoneVp,
            footerZoneVp: this.cachedMetrics.footerZoneVp,
            headerOffsetVp: this.effHeaderOffsetVp(),
            footerOffsetVp: this.effFooterOffsetVp(),
            pageBgColor: this.pageBg(),
            bgImage: this.customBgPathOf().length > 0 ? `file://${this.customBgPathOf()}` : '',
            pageRenderer: (slot: number): void => {
              this.pageOf(slot);
            },
            headerRenderer: (slot: number): void => {
              this.slotHeader(slot);
            },
            footerRenderer: (slot: number): void => {
              this.slotFooter(slot);
            },
            ribbonRenderer: (slot: number): void => {
              this.slotRibbon(slot);
            },
            onTurn: (isNext: boolean): void => {
              this.onFlipTurn(isNext);
            },
            onMenuTap: (): void => {
              this.toggleMenu();
            },
            pullEnabled: this.flipPullEnabled(),
            pullDown: (offsetVp: number): void => {
              this.onFlipPullDown(offsetVp);
            },
            pullEnd: (): void => {
              this.onFlipPullEnd();
            },
            pullCancel: (): void => {
              this.onFlipPullCancel();
            },
          })
            .translate({ y: this.bookmarkPullVp })
        }

        // 自动翻页扫描遮罩：覆盖整个阅读页面（含眉页/正文/眉脚），随进度向下推进并保留底部主题色扫描线
        if (this.autoPageTurnScanActive()) {
          Column()
            .width('100%')
            .height(this.autoPageScanHeight())
            .backgroundColor('rgba(0, 0, 0, 0.35)')
            .border({
              width: { bottom: 1 },
              color: { bottom: 'rgba(255, 255, 255, 0.20)' },
            })
            .hitTestBehavior(HitTestMode.None)
            .animation({ duration: 100, curve: Curve.Linear })
        }

        // 当前页书签标识（上下滚动模式页面外右上角；仿真/覆盖在 pageOf 槽位页内）
        if (this.flipIndex === 2 && this.currentPageBookmarked()) {
          FqBookmarkRibbon({ color: appState.accentColor })
        }

        // 听书播控样式 = 底部胶囊：听书会话活跃且菜单收起时，底部中间悬浮胶囊播放/暂停
        // + 右侧封面进度球（尺寸同胶囊高，环形进度参考播控球封面组件）
        if (this.listenControlStyle === 'bottom' && fqAudioSession.hasSession && !this.menuVisible) {
          Row({ space: 5 }) {
            Row({ space: 7 }) {
              SymbolGlyph(fqAudioSession.wantPlay && !fqAudioSession.completed
                ? $r('sys.symbol.pause') : $r('sys.symbol.play_fill'))
                .fontSize(20)
                .fontColor([this.effFontColor()])
              Text(fqAudioSession.wantPlay && !fqAudioSession.completed ? '暂停播放' : '继续播放')
                .fontSize(13.5)
                .fontWeight(FontWeight.Medium)
                .fontColor(this.effFontColor())
                .fontFamily(this.readerFontFamily)
            }
            .padding({ left: 16, right: 18 })
            .height(32)
            .borderRadius(22)
            .backdropBlur(30)
            .borderWidth(1)
            .borderColor($r('sys.color.comp_background_list_card'))
            //.backgroundColor(this.theme().background)
            .shadow({ radius: 12, color: 'rgba(0,0,0,0.25)', offsetY: 3 })
            .onClick((): void => {
              fqAudioSession.togglePlayPause();
            })
            // 封面进度球：外缘环形进度（当前章播放比例）+ 圆形封面/耳机占位
            Stack() {
              Progress({
                value: fqAudioSession.progressFraction * 1000,
                total: 1000,
                type: ProgressType.Ring,
              })
                .style({ strokeWidth: 2 })
                .color(appState.accentColor)
                .backgroundColor(Color.Transparent)
                .width(30)
                .height(30)
              if (fqAudioSession.cover.length > 0) {
                Image(fqAudioSession.cover)
                  .width(24)
                  .height(24)
                  .borderRadius(100)
                  .objectFit(ImageFit.Cover)
                  .draggable(false)
              } else {
                Stack() {
                  SymbolGlyph($r('sys.symbol.headphones'))
                    .fontSize(12)
                    .fontColor([$r('sys.color.icon_primary')])
                }
                .width(24)
                .height(24)
                .borderRadius(100)
                .backgroundColor($r('sys.color.comp_background_tertiary'))
              }
            }
            .width(32)
            .height(32)
            .borderRadius(100)
            .backdropBlur(30)
            .borderWidth(1)
            .borderColor($r('sys.color.comp_background_list_card'))
            .shadow({ radius: 12, color: 'rgba(0,0,0,0.25)', offsetY: 3 })
            .onClick(()=>{
              NavPathUtils.replace(ROUTE_LISTEN)
            })
          }
          .layoutGravity(LocalizedAlignment.BOTTOM)
          .margin({ bottom: this.readingBottomRect > 0 ? this.readingBottomRect + 18 : 18 })
        }

        // 章评半模态宿主（0 尺寸稳定节点，与翻页模式无关）
        Column()
          .width(0)
          .height(0)
          .bindSheet(this.commentSheetVisible, this.CommentSheet(), FqSheetOptions((): void => {
            this.onCommentSheetClose();
          }, fqCommentSheetHeightVp()))

        // 段评半模态宿主（0 尺寸稳定节点）
        Column()
          .width(0)
          .height(0)
          .bindSheet(this.paraSheetVisible, this.ParaSheet(), FqSheetOptions((): void => {
            this.onParaSheetClose();
          }, this.paraSheetHeightVp()))

        // 书签半模态宿主（0 尺寸稳定节点）
        Column()
          .width(0)
          .height(0)
          .bindSheet(this.bookmarkSheetVisible, this.BookmarkSheet(), FqSheetOptions((): void => {
            this.onBookmarkSheetClose();
          }, this.bookmarkSheetHeightVp()))

        // 正文替换编辑半模态宿主（0 尺寸稳定节点；选中文本预填）
        Column()
          .width(0)
          .height(0)
          .bindSheet(this.replaceEditorVisible, this.ReplaceEditorHost(), FqSheetOptions((): void => {
            this.replaceEditorVisible = false;
          }, 620))

        // 换源半模态宿主（0 尺寸稳定节点；关闭即停止后台搜索，避免残留请求拖慢翻页）
        Column()
          .width(0)
          .height(0)
          .bindSheet(this.switchSheetVisible, this.SwitchSheetHost(), FqSheetOptions((): void => {
            this.closeSwitchSheet();
          }, 560))

        if (this.loadingState) {
          Column({ space: 12 }) {
            CommonLoading({ sizeValue: 36, loadColor: appState.accentColor })
            Text('正在加载本章内容')
              .fontSize(14)
              .fontColor(this.theme().fontColor)
          }
          .width('100%')
          .height('100%')
          .justifyContent(FlexAlign.Center)
          .backgroundColor(this.pageBg())
        } else if (this.errorMsg.length > 0) {
          Column({ space: 12 }) {
            Text(this.errorMsg)
              .fontSize(14)
              .fontColor(this.theme().fontColor)
              .textAlign(TextAlign.Center)
              .padding({ left: 32, right: 32 })
            Button('重试')
              .backgroundColor(appState.accentColor)
              .onClick(() => this.retry())
          }
          .width('100%')
          .height('100%')
          .justifyContent(FlexAlign.Center)
          .backgroundColor(this.pageBg())
        }

        // 下拉书签提示条（跟手位移渐显；armed 后文案切「松手…」+ 箭头向上）
        if (this.bookmarkPullVp > 0) {
          Row({ space: 6 }) {
            SymbolGlyph(this.pullArmed ? $r('sys.symbol.arrow_up') : $r('sys.symbol.arrow_down'))
              .fontSize(14)
              .fontColor([this.theme().fontColor])
            Text(this.pullRemoving
              ? (this.pullArmed ? '松手删除书签' : '下拉删除书签')
              : (this.pullArmed ? '松手添加书签' : '下拉添加书签'))
              .fontSize(13)
              .fontColor(this.theme().fontColor)
          }
          .width('100%')
          .justifyContent(FlexAlign.End)
          .padding({ top: appState.topRect + 12, right: 28 })
          .opacity(Math.min(1, this.bookmarkPullVp / 24))
        }

        if (this.menuVisible) {
          Column()
            .width('100%')
            .height('100%')
            .onClick(() => {
              this.menuVisible = false;
              this.sheetVisible = false;
            })
        }
        FqReaderMenuSideControls({
          brightnessValue: this.brightnessPercent,
          colorMode: this.readerColorMode,
          dark: this.readerPageDark,
          visible: this.menuVisible && !this.findVisible && !this.sheetVisible
            && !appState.settingsDialogVisible,
          autoBrightness: this.autoBrightness,
          followSystemBrightness: this.followSystemBrightness,
          onBrightnessChange: (value: number): void => {
            this.onBrightnessSliderChange(value);
          },
          onBrightnessCommit: (value: number): void => {
            this.onBrightnessSliderCommit(value);
          },
          onAutoBrightnessToggle: (): void => {
            this.onToggleAutoBrightness();
          },
          onFollowSystemToggle: (): void => {
            this.onToggleFollowSystemBrightness();
          },
          onFollowSystemBlocked: (): void => {
            this.onFollowSystemBlocked();
          },
          onColorModeChange: (mode: number): void => {
            this.onReaderColorModeChange(mode);
          },
        })
        // 长按段落操作菜单锚点（随长按坐标动态定位）
        Column()
          .id(READER_TEXT_MENU_ANCHOR_ID)
          .width(1)
          .height(1)
          .opacity(0)
          .position({ x: this.textMenuAnchorX, y: this.textMenuAnchorY })
          .hitTestBehavior(HitTestMode.None)
        // 「更多」菜单锚点（对齐标题栏右上角 dot_grid_2x2 按钮：右缘 16，垂直居中于 56 高标题栏）
        Row() {
          Column()
            .id(READER_TITLE_MORE_ANCHOR_ID)
            .width(24)
            .height(24)
        }
        .width('100%')
        .justifyContent(FlexAlign.End)
        .padding({ right: 16 })
        .margin({ top: appState.topRect + 16 })
        .hitTestBehavior(HitTestMode.None)
      }
      .width('100%')
      .height('100%')
      .alignContent(Alignment.Top)
      .backgroundColor(this.theme().background)
      // 退出转场内容收起：整树不参与布局与绘制，出页只剩 CommonNav pageBackgroundColor
      // 纯色底（与主题背景一致），转场渲染开销降到最低；页面随即销毁，不涉恢复。
      .visibility(this.exitContentCollapsed ? Visibility.None : Visibility.Visible)
      .bindSheet(this.sheetVisible, this.CatalogSheet(), FqSheetOptions((): void => {
        this.onSheetClose();
      }))
    }
  }

  // ---------------------------------------------------------------------------
  // 自绘渲染：页数据 / 几何 / 分页 / 翻页
  // ---------------------------------------------------------------------------

  /** 翻页容器槽位页数据（slot：-1 / 0 / +1，章内邻页优先，越界取预载邻章页）。 */
  private pageForSlot(slot: number): FqReaderPageData | null {
    const layout: FqChapterLayout | null = this.curLayout;
    if (layout === null) {
      return null;
    }
    const index: number = this.pageIndex + slot;
    if (index >= 0 && index < layout.pages.length) {
      return layout.pages[index];
    }
    if (index < 0) {
      const prev: FqChapterLayout | null = this.prevLayout;
      if (prev !== null && prev.pages.length > 0) {
        return prev.pages[prev.pages.length - 1];
      }
      return null;
    }
    const next: FqChapterLayout | null = this.nextLayout;
    if (next !== null && next.pages.length > 0) {
      return next.pages[0];
    }
    return null;
  }

  /** 槽位页所属章分页（段评计数随章取，跨章页不串数据）。 */
  private layoutForSlot(slot: number): FqChapterLayout | null {
    const layout: FqChapterLayout | null = this.curLayout;
    if (layout === null) {
      return null;
    }
    if (slot === 0) {
      return layout;
    }
    if (slot < 0) {
      return this.pageIndex > 0 ? layout : this.prevLayout;
    }
    return this.pageIndex + 1 < layout.pages.length ? layout : this.nextLayout;
  }

  private flipHasPrev(): boolean {
    const layout: FqChapterLayout | null = this.curLayout;
    if (layout === null) {
      return false;
    }
    return this.pageIndex > 0 || (this.chapterIndex > 0 && this.prevLayout !== null);
  }

  private flipHasNext(): boolean {
    const layout: FqChapterLayout | null = this.curLayout;
    if (layout === null) {
      return false;
    }
    return this.pageIndex + 1 < layout.pages.length
      || (this.chapterIndex + 1 < this.totalChapters && this.nextLayout !== null);
  }

  /** 翻页容器页渲染（三槽位共用同一 Canvas 组件，样式随主题/字体）。 */
  @Builder
  private pageOf(slot: number) {
    FqPageCanvas({
      page: this.pageForSlot(slot),
      metrics: this.cachedMetrics,
      fontColor: this.effFontColor(),
      pageBgColor: this.pageBg(),
      commentCounts: this.layoutForSlot(slot)?.commentCounts ?? [],
      paragraphs: this.layoutForSlot(slot)?.paragraphs ?? [],
      bubbleColor: this.paragraphCommentColor,
      bubbleStyle: this.paragraphCommentStyle,
      dialogueHighlightColor: this.effDialogueHighlightColor(),
      dialogueBgOn: this.effDialogueBgOn(),
      dialogueUnderlineOn: this.effDialogueUnderlineOn(),
      dialogueFontColorOn: this.effDialogueFontColorOn(),
      dialogueUnderlineStyle: this.effDialogueUnderlineStyle(),
      fontFamily: this.readerFontFamily,
      highlightParaIndex: this.slotHighlightPara(slot),
      highlightColor: this.theme().night ? FqColorUtils.withOpacity(appState.accentColor, 0.2) : FqColorUtils.withOpacity(appState.accentColor, 0.1),
      findRanges: this.findRangesForLayout(this.layoutForSlot(slot)),
      findColor: this.findHighlightColor(false),
      findCurrentColor: this.findHighlightColor(true),
      listenAlongTap: this.listenAlong,
      onBubbleTap: (paraIndex: number): void => {
        this.openParaSheet(paraIndex);
      },
      onParaDoubleTap: (paraIndex: number): void => {
        this.seekListenParaFromTap(paraIndex);
      },
      onParaZoneTap: (globalXVp: number): void => {
        this.onParaZoneTap(globalXVp);
      },
      onParaLongPress: (text: string, globalXVp: number, globalYVp: number): void => {
        this.showParagraphActionMenu(text, globalXVp, globalYVp);
      },
    })
  }

  /** 槽位页整页右上角书签标识（覆盖层：含眉页区，随快照翻页/下拉位移；菜单呼出时隐藏避让标题栏）。 */
  @Builder
  private slotRibbon(slot: number) {
    if (!this.menuVisible && this.slotBookmarked(slot)) {
      FqBookmarkRibbon({ color: appState.accentColor })
    }
  }

  /** 槽位眉页：章节序号 + 章节名（菜单弹出淡出；空槽位不渲染，随仿真截图卷曲）。 */
  @Builder
  private slotHeader(slot: number) {
    if (!this.menuVisible && this.pageForSlot(slot) !== null) {
      Row({ space: 5 }) {
        Text(this.slotHeaderLabel(slot))
          .fontColor(this.effFontColor())
          .fontSize(14)
          .opacity(0.5)
          .fontFamily(this.readerFontFamily)
          .maxLines(1)
        if (this.slotHeaderName(slot).length > 0) {
          Text(this.slotHeaderName(slot))
            .fontColor(this.effFontColor())
            .fontSize(14)
            .opacity(0.5)
            .fontFamily(this.readerFontFamily)
            .maxLines(1)
            .layoutWeight(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
      .padding({
        left: this.cachedMetrics.sidePaddingVp,
        right: this.cachedMetrics.sidePaddingVp,
      })
      .hitTestBehavior(HitTestMode.None)
      .transition(TransitionEffect.OPACITY.animation({ duration: 300 }))
    }
  }

  /** 槽位眉脚：左时钟+电量图标，右槽位页整书页码（菜单弹出淡出，随仿真截图卷曲）。 */
  @Builder
  private slotFooter(slot: number) {
    if (!this.menuVisible && this.pageForSlot(slot) !== null) {
      Row({ space: 5 }) {
        TextClock()
          .format('HH:mm')
          .fontColor(this.effFontColor())
          .fontSize(12)
          .opacity(0.5)
          .fontFamily(this.readerFontFamily)
        SymbolGlyph(this.batteryIcon())
          .fontSize(14)
          .fontColor([this.effFontColor()])
          .opacity(0.5)
        Blank()
        Text(this.slotFooterPages(slot))
          .fontColor(this.effFontColor())
          .fontSize(12)
          .opacity(0.5)
          .fontFamily(this.readerFontFamily)
          .maxLines(1)
      }
      .alignItems(VerticalAlign.Center)
      .width('100%')
      .padding({
        left: this.cachedMetrics.sidePaddingVp,
        right: this.cachedMetrics.sidePaddingVp,
      })
      .hitTestBehavior(HitTestMode.None)
      .transition(TransitionEffect.OPACITY.animation({ duration: 300 }))
    }
  }

  /** 翻页完成：章内翻页或跨章切换（邻章已预载时无缝，未就绪回退整章加载）。 */
  private onFlipTurn(isNext: boolean): void {
    const layout: FqChapterLayout | null = this.curLayout;
    if (layout === null) {
      return;
    }
    if (isNext) {
      if (this.pageIndex + 1 < layout.pages.length) {
        this.pageIndex += 1;
        this.afterPageShown();
      } else if (this.nextLayout !== null) {
        this.markChapterRead(this.chapterIndex);
        this.switchToNeighbor(this.nextLayout, 0);
      } else if (this.chapterIndex + 1 < this.totalChapters) {
        this.markChapterRead(this.chapterIndex);
        this.openChapter(this.chapterIndex + 1, '');
      }
      hilog.info(0x0001, 'FqFlip', `onFlipTurn isNext=${isNext} pageIndex=${this.pageIndex}`);
      this.scheduleAutoPageTurn();
    } else {
      if (this.pageIndex - 1 >= 0) {
        this.pageIndex -= 1;
        this.afterPageShown();
      } else if (this.prevLayout !== null) {
        const lastPage: number = Math.max(0, this.prevLayout.pages.length - 1);
        this.switchToNeighbor(this.prevLayout, lastPage);
      } else if (this.chapterIndex > 0) {
        this.openChapter(this.chapterIndex - 1, '');
      }
      hilog.info(0x0001, 'FqFlip', `onFlipTurn isNext=${isNext} pageIndex=${this.pageIndex}`);
      this.scheduleAutoPageTurn();
    }
  }

  /** 邻章无缝切换（预载就绪后的跨章翻页路径）。 */
  private switchToNeighbor(target: FqChapterLayout, pageIndex: number): void {
    this.refreshChapterEstimate(this.chapterIndex);
    this.curLayout = target;
    this.chapterIndex = target.chapterIndex;
    this.pageIndex = pageIndex;
    this.shownPageOffset = pageIndex;
    this.prevLayout = null;
    this.nextLayout = null;
    this.chapterPages.set(target.chapterIndex, target.pages.length);
    this.persistChapterPages();
    this.saveProgressNow();
    this.resetListenState();
    if (this.listenAlong) {
      this.syncListenHighlight();
    }
    this.preloadNeighbors(this.loadToken);
  }

  /** 页展示后：整书页码实测记录 + 进度保存。 */
  private afterPageShown(): void {
    this.shownPageOffset = this.pageIndex;
    const known: number | undefined = this.chapterPages.get(this.chapterIndex);
    if (known === undefined || this.pageIndex + 1 > known) {
      this.chapterPages.set(this.chapterIndex, this.pageIndex + 1);
      this.persistChapterPages();
    }
    this.saveProgressNow();
  }

  /** 整书页数持久化。 */
  private persistChapterPages(): void {
    FqReaderStore.saveChapterPages(this.bookId, this.chapterPages);
  }

  private saveProgressNow(): void {
    // 预览模式（分享「保持我的进度」）：本次不写阅读进度
    if (this.previewNoSave) {
      return;
    }
    const layout: FqChapterLayout | null = this.curLayout;
    if (layout === null || this.pageIndex < 0 || this.pageIndex >= layout.pages.length) {
      return;
    }
    const page: FqReaderPageData = layout.pages[this.pageIndex];
    if (page.startPara < 0) {
      return;
    }
    FqReaderStore.saveProgress(this.bookId, this.chapterIndex, `p2:${page.startPara}:${page.startChar}`,
      this.bookPercent());
  }

  /** 整书阅读百分比 0..100（章数未知返回 -1）：（章序 + 章内比例）/ 总章数，对齐 fqapp。 */
  private bookPercent(): number {
    const layout: FqChapterLayout | null = this.curLayout;
    if (this.totalChapters <= 0 || layout === null) {
      return -1;
    }
    let fraction: number = 0;
    if (this.flipIndex === 2) {
      fraction = layout.paragraphs.length > 0
        ? Math.min(1, this.verticalCurPara / layout.paragraphs.length) : 0;
    } else {
      fraction = layout.pages.length > 1 ? this.pageIndex / (layout.pages.length - 1) : 0;
    }
    const percent: number = Math.round(((this.chapterIndex + fraction) / this.totalChapters) * 100);
    return Math.min(100, Math.max(0, percent));
  }

  // ---------------------------------------------------------------------------
  // 上下滚动模式（整章段落连续纵向滚动，眉页/眉脚固定不随滚）
  // ---------------------------------------------------------------------------

  /** 上下滚动模式正文：整章段落连续纵向滚动；眉页/眉脚固定上下两端的条目渲染对齐 FqPageCanvas 段落样式）。 */
  @Builder
  private VerticalBody() {
    Column() {
      Column() {
        this.slotHeader(0)
      }
      .width('100%')
      .height(this.cachedMetrics.headerZoneVp)
      .justifyContent(FlexAlign.End)
      .translate({ y: this.effHeaderOffsetVp() })

      Stack({ alignContent: Alignment.TopStart }) {
        List({ scroller: this.verticalScroller }) {
          LazyForEach(this.verticalSource, (item: FqVerticalTextItem) => {
            ListItem() {
              if (this.listenAlong) {
                Column() {
                  this.verticalParaText(item)
                }
                .width('100%')
                .padding({
                  left: this.cachedMetrics.sidePaddingVp,
                  right: this.cachedMetrics.sidePaddingVp,
                })
                .backgroundColor(this.verticalParaHighlighted(item)
                  ? (this.theme().night ? FqColorUtils.withOpacity(appState.accentColor, 0.2) : FqColorUtils.withOpacity(appState.accentColor, 0.1)) : 'transparent')
                .borderRadius(this.verticalParaHighlighted(item) ? 6 : 0)
                .gesture(
                  GestureGroup(GestureMode.Exclusive,
                    TapGesture({ count: 2 })
                      .onAction((): void => {
                        this.seekListenParaFromTap(item.paraIndex);
                      }),
                    TapGesture({ count: 1 })
                      .onAction((event?: GestureEvent): void => {
                        this.onVerticalTap(this.tapGlobalXVp(event) - this.verticalListGlobalXVp);
                      })
                  )
                )
              } else {
                Column() {
                  this.verticalParaText(item)
                }
                .width('100%')
                .padding({
                  left: this.cachedMetrics.sidePaddingVp,
                  right: this.cachedMetrics.sidePaddingVp,
                })
                .backgroundColor(this.verticalParaHighlighted(item)
                  ? (this.theme().night ? FqColorUtils.withOpacity(appState.accentColor, 0.2) : FqColorUtils.withOpacity(appState.accentColor, 0.1)) : 'transparent')
                .borderRadius(this.verticalParaHighlighted(item) ? 6 : 0)
              }
            }
          }, (item: FqVerticalTextItem): string =>
            `${item.chapterIndex}_${item.paraIndex}_${this.effFontSize()}_${this.effLineHeight()}_${this.effFontIndex()}_${this.effCustomFontId()}_${this.effSystemFontFamily()}_${this.paragraphCommentColor}_${this.paragraphCommentStyle}_${this.effDialogueHighlightColor()}_${this.effDialogueBgOn() ? 1 : 0}_${this.effDialogueUnderlineOn() ? 1 : 0}_${this.effDialogueFontColorOn() ? 1 : 0}_${this.effDialogueUnderlineStyle()}_${this.findVisible ? 1 : 0}_${this.findQuery}_${this.findHits.length}_${this.findHitIndex}`, { memoryOptimizationStrategy: LazyForEachMemOptStrategy.ENABLE_AUTO_CACHE_OPTIMIZATION })
        }
        .width('100%')
        .height('100%')
        .scrollBar(BarState.Off)
        .cachedCount(24)
        .fadingEdge(true, { fadingEdgeLength: LengthMetrics.vp(40) })
        .onScrollIndex((first: number, last: number): void => {
          this.onVerticalScrollIndex(first);
        })
        .onReachEnd((): void => {
          this.onVerticalReachEnd();
        })
        .onAreaChange((_oldArea: Area, newArea: Area): void => {
          // 记录列表窗口全局横向偏移（边听边读段落单击转发坐标换算用）
          this.verticalListGlobalXVp = typeof newArea.globalPosition.x === 'number' ? newArea.globalPosition.x : 0;
        })
        .onClick((event: ClickEvent): void => {
          this.onVerticalTap(event.x);
        })
      }
      .width('100%')
      .layoutWeight(1)

      if (this.verticalAppending) {
        Row({ space: 8 }) {
          CommonLoading({ sizeValue: 18, loadColor: this.theme().fontColor })
          Text('正在加载下一章')
            .fontSize(12)
            .fontColor(this.theme().fontColor)
            .opacity(0.6)
        }
        .width('100%')
        .height(44)
        .justifyContent(FlexAlign.Center)
      }

      Column() {
        this.slotFooter(0)
      }
      .width('100%')
      .height(this.cachedMetrics.footerZoneVp)
      .justifyContent(FlexAlign.Start)
      .translate({ y: this.effFooterOffsetVp() })
    }
    .width('100%')
    .height('100%')
    .backgroundColor(this.pageBg())
  }

  /** 上下滚动模式段落文本（VerticalBody 条目内容，普通/边听边读两分支共用）。 */
  @Builder
  private verticalParaText(item: FqVerticalTextItem) {
    Text() {
      if (this.verticalFindActive(item)) {
        ForEach(this.verticalFindSegments(item), (seg: FqFindSegment) => {
          if (seg.find) {
            Span(seg.text)
              .textBackgroundStyle({
                color: seg.current ? this.findHighlightColor(true) : this.findHighlightColor(false),
                radius: 2,
              })
              .fontColor(this.effFontColor())
          } else if (seg.dialogue) {
            Span(seg.text)
              .textBackgroundStyle({
                color: this.effDialogueBgOn() ? fqSemiDialogueColor(this.effDialogueHighlightColor()) : Color.Transparent,
                radius: 4,
              })
              .decoration({
                type: this.effDialogueUnderlineOn() ? TextDecorationType.Underline : TextDecorationType.None,
                color: this.effDialogueHighlightColor(),
                style: FQ_DIALOGUE_DECORATION_STYLES[this.effDialogueUnderlineStyle()],
              })
              .fontColor(this.effDialogueFontColorOn() ? this.effDialogueHighlightColor() : this.effFontColor())
          } else {
            Span(seg.text)
          }
        }, (seg: FqFindSegment): string =>
          `f_${seg.dialogue ? 1 : 0}_${seg.find ? 1 : 0}_${seg.current ? 1 : 0}_${seg.text}`)
      } else if (this.effDialogueHighlightColor().length > 0 && this.effDialogueFormsOn() && item.paraIndex > 0) {
        ForEach(this.verticalSegments(item), (seg: FqDialogueSegment) => {
          if (seg.dialogue) {
            Span(seg.text)
              .textBackgroundStyle({
                color: this.effDialogueBgOn() ? fqSemiDialogueColor(this.effDialogueHighlightColor()) : Color.Transparent,
                radius: 4,
              })
              .decoration({
                type: this.effDialogueUnderlineOn() ? TextDecorationType.Underline : TextDecorationType.None,
                color: this.effDialogueHighlightColor(),
                style: FQ_DIALOGUE_DECORATION_STYLES[this.effDialogueUnderlineStyle()],
              })
              .fontColor(this.effDialogueFontColorOn() ? this.effDialogueHighlightColor() : this.effFontColor())
          } else {
            Span(seg.text)
          }
        }, (seg: FqDialogueSegment): string => `${seg.dialogue ? 1 : 0}_${seg.text}`)
      } else {
        Span(item.layout.paragraphs[item.paraIndex])
      }
      if (this.verticalBubbleCount(item) > 0) {
        ImageSpan(fqBubbleIcon(this.verticalBubbleCount(item), this.paragraphCommentStyle))
          .width(this.cachedMetrics.bubbleIconFp)
          .height(this.cachedMetrics.bubbleIconFp)
          .supportSvg2(true)
          .colorFilter(fqParagraphCommentColorFilter(this.paragraphCommentColor, this.effFontColor()))
          .onClick(() => {
            this.openParaSheet(item.paraIndex);
          })
      /*  Span(` ${this.verticalBubbleCount(item)}`)
         .fontSize(this.cachedMetrics.bubbleTextFp)
         .fontColor($r('sys.color.icon_tertiary'))
         .fontFamily(this.readerFontFamily)*/
      }
    }
    .fontSize(item.paraIndex === 0 ? this.cachedMetrics.titleFontFp
      : this.cachedMetrics.fontSizeFp)
    .fontWeight(item.paraIndex === 0 ? FontWeight.Bold : FontWeight.Normal)
    .lineHeight(item.paraIndex === 0 ? this.cachedMetrics.titleLineFp
      : this.cachedMetrics.lineHeightFp)
    .fontColor(this.effFontColor())
    .fontFamily(this.readerFontFamily)
    .textAlign(TextAlign.JUSTIFY)
    .width('100%')
    // 长按段落 → 呼出段落操作菜单（编辑正文替换规则 / 从此段开始听书）
    .gesture(LongPressGesture({ repeat: false, duration: 400 })
      .onAction((event: GestureEvent): void => {
        let globalXVp: number = 0;
        let globalYVp: number = 0;
        if (event.fingerList.length > 0) {
          globalXVp = event.fingerList[0].globalX;
          globalYVp = event.fingerList[0].globalY;
        }
        this.showParagraphActionMenu(item.layout.paragraphs[item.paraIndex], globalXVp, globalYVp);
      }))
    .margin({
      top: item.paraIndex === 0 ? this.cachedMetrics.titleTopVp
        : this.cachedMetrics.paraGapVp,
      bottom: item.paraIndex === 0 ? this.cachedMetrics.titleBottomVp : 0,
    })
  }

  /** 上下滚动段评气泡计数（本地书全 0；段评开关关闭恒 0）。 */
  private verticalBubbleCount(item: FqVerticalTextItem): number {
    if (!this.showParagraphComment) {
      return 0;
    }
    if (item.paraIndex < item.layout.commentCounts.length) {
      return item.layout.commentCounts[item.paraIndex];
    }
    return 0;
  }

  /** 长按段落呼出操作菜单：编辑正文替换规则 / 从此段开始听书（锚点随长按位置）。 */
  private showParagraphActionMenu(rawText: string, globalXVp: number, globalYVp: number): void {
    const selected: string = rawText.trim();
    if (selected.length === 0) {
      return;
    }
    this.textMenuAnchorX = Math.max(0, globalXVp);
    this.textMenuAnchorY = Math.max(0, globalYVp);
    setTimeout((): void => {
      const items: FqMenuItem[] = [];
      const editItem: FqMenuItem = new FqMenuItem();
      editItem.label = '编辑正文替换规则';
      editItem.onAction = (): void => {
        this.addSelectedTextToReplaceRule(selected);
      };
      items.push(editItem);
      const listenItem: FqMenuItem = new FqMenuItem();
      listenItem.label = '从此段开始听书';
      listenItem.onAction = (): void => {
        this.openListenFromReader(selected);
      };
      items.push(listenItem);
      FqMenu.open(this.getUIContext(), READER_TEXT_MENU_ANCHOR_ID, items);
    }, 16);
  }

  /** 打开正文替换编辑框（预填长按段落文本；用户可编辑/在输入框内选择片段）。 */
  private addSelectedTextToReplaceRule(rawText: string): void {
    const selected: string = rawText.trim();
    if (selected.length === 0) {
      return;
    }
    if (selected.length > 500) {
      this.getUIContext().getPromptAction().showToast({ message: '选中文本过长，请分段添加', duration: 1800 });
      return;
    }
    if (FqReplaceRules.all().length >= FQ_REPLACE_RULE_MAX) {
      this.getUIContext().getPromptAction().showToast({
        message: `最多 ${FQ_REPLACE_RULE_MAX} 条规则`,
        duration: 1800,
      });
      return;
    }
    // 呼出编辑 sheet 预填段落文本，由用户填写替换内容后保存
    this.replaceEditorPattern = selected;
    this.replaceEditorVisible = true;
  }

  /** 选中正文 → 添加正文替换规则半模态（预填选中文本）。 */
  @Builder
  private ReplaceEditorHost() {
    FqReplaceRuleEditorSheet({
      bookId: this.bookId,
      bookTitle: this.bookTitle,
      isEdit: false,
      initPattern: this.replaceEditorPattern,
      initReplacement: '',
      initRegex: false,
      initScopeBook: true,
      onSave: (pattern: string, replacement: string, isRegex: boolean, bookId: string): void => {
        const rule: FqReplaceRule | null =
          FqReplaceRules.add(pattern, replacement, isRegex, bookId);
        this.replaceEditorVisible = false;
        if (rule === null) {
          this.getUIContext().getPromptAction().showToast({
            message: '添加失败：正则无效、内容为空或已达上限',
            duration: 1800,
          });
          return;
        }
        this.getUIContext().getPromptAction().showToast({
          message: '已添加正文替换规则',
          duration: 1500,
        });
      },
      onCancel: (): void => {
        this.replaceEditorVisible = false;
      },
    })
  }

  /** 上下滚动段落对话区间（整章级：支持引号跨段延续；无引号返回空）。 */
  private verticalDialogueRanges(item: FqVerticalTextItem): FqDialogueRange[] {
    if (item.paraIndex < 0 || item.paraIndex >= item.layout.paragraphs.length) {
      return [];
    }
    let box: FqDialogueRange[][] | undefined = this.dialogueChapterCache.get(item.layout);
    if (box === undefined) {
      if (this.dialogueChapterCache.size > 8) {
        this.dialogueChapterCache.clear();
      }
      box = fqDialogueChapterRanges(item.layout.paragraphs);
      this.dialogueChapterCache.set(item.layout, box);
    }
    return item.paraIndex < box.length ? box[item.paraIndex] : [];
  }

  /** 上下滚动段落按对话区间分段（整章级区间：支持引号跨段延续；无引号返回单个普通段）。 */
  private verticalSegments(item: FqVerticalTextItem): FqDialogueSegment[] {
    if (item.paraIndex < 0 || item.paraIndex >= item.layout.paragraphs.length) {
      return [];
    }
    const paragraph: string = item.layout.paragraphs[item.paraIndex];
    return fqDialogueSegments(paragraph, 0, this.verticalDialogueRanges(item));
  }

  /** 整章对话区间缓存（引号跨段；布局对象为键，超 8 章清空）。 */
  private dialogueChapterCache: Map<FqChapterLayout, FqDialogueRange[][]> = new Map<FqChapterLayout, FqDialogueRange[][]>();

  /** 上下滚动跟读段落高亮（仅当前章生效，邻章不串高亮；暂停保留，
   *  手动翻离朗读章时同章守卫隐藏旧高亮，回章恢复）。 */
  private verticalParaHighlighted(item: FqVerticalTextItem): boolean {
    return this.listenAlong && this.highlightParaIndex >= 0 && this.sameChapterAsAudio()
      && item.chapterIndex === this.chapterIndex && item.paraIndex === this.highlightParaIndex;
  }

  /** 上下滚动定位段：'p2:段:字符' 优先（段级精确回原），回退当前页首段。 */
  private verticalStartPara(domPos: string): number {
    const layout: FqChapterLayout | null = this.curLayout;
    if (layout !== null && domPos.startsWith('p2:')) {
      const parts: string[] = domPos.substring(3).split(':');
      if (parts.length === 2) {
        const para: number = parseInt(parts[0], 10);
        if (!Number.isNaN(para) && para >= 0 && para < layout.paragraphs.length) {
          return para;
        }
      }
    }
    if (layout !== null) {
      const page: FqReaderPageData | undefined = layout.pages[this.pageIndex];
      if (page !== undefined && page.startPara >= 0) {
        return page.startPara;
      }
    }
    return 0;
  }

  /** 上下滚动模式重建：当前章段落入源并定位（startPara 章内段下标）。 */
  private buildVertical(startPara: number): void {
    const layout: FqChapterLayout | null = this.curLayout;
    this.verticalEndedToastOnce = false;
    if (layout === null || layout.paragraphs.length === 0) {
      this.verticalSource.reset();
      this.verticalMaxChapter = -1;
      return;
    }
    const items: FqVerticalTextItem[] = [];
    for (let i: number = 0; i < layout.paragraphs.length; i++) {
      items.push(new FqVerticalTextItem(layout.chapterIndex, i, layout));
    }
    this.verticalSource.replaceAll(items);
    this.verticalMaxChapter = layout.chapterIndex;
    this.prefetchNextVerticalChapter();
    hilog.info(0x0001, 'FqM', `buildVertical startPara=${startPara} items=${items.length} fontSize=${this.effFontSize()}`);
    const target: number = Math.min(Math.max(0, startPara), layout.paragraphs.length - 1);
    this.verticalCurPara = target;
    this.verticalPositioning = true;
    setTimeout((): void => {
      this.verticalPositioning = false;
      if (this.verticalSource.totalCount() > target) {
        this.verticalScroller.scrollToIndex(target, false);
      }
    }, 50);
  }

  /** 滚动位置 → 阅读进度（首可见段所属章/段，驱动目录定位与进度持久化）。 */
  private onVerticalScrollIndex(first: number): void {
    if (this.verticalPositioning || first < 0 || first >= this.verticalSource.totalCount()) {
      return;
    }
    const item: FqVerticalTextItem = this.verticalSource.getData(first);
    if (item.chapterIndex !== this.chapterIndex) {
      if (item.chapterIndex > this.chapterIndex) {
        // 滚进后章 = 前章已读毕
        this.markChapterRead(this.chapterIndex);
      }
      this.curLayout = item.layout;
      this.chapterIndex = item.chapterIndex;
      this.prevLayout = null;
      this.nextLayout = null;
      this.resetListenState();
      // 滚进新章 = 源中已含新章，继续提前追加下下章（保持一章预取余量）
      this.prefetchNextVerticalChapter();
    }
    this.verticalCurPara = item.paraIndex;
    const pageIdx: number = fqPageIndexForPosition(item.layout.pages, item.paraIndex, 0);
    if (pageIdx !== this.pageIndex) {
      this.pageIndex = pageIdx;
      this.afterPageShown();
    }
    // 段级精确进度（覆盖页级保存）；预览模式本次不写
    if (!this.previewNoSave) {
      FqReaderStore.saveProgress(this.bookId, this.chapterIndex, `p2:${item.paraIndex}:0`,
        this.bookPercent());
    }
    this.scheduleAutoPageTurn();
  }

  /** 滚到已载内容末尾：兜底重试追加下一章（预取失败/未完成时）；无下章提示一次。 */
  private onVerticalReachEnd(): void {
    if (this.verticalAppending || this.loadingState) {
      return;
    }
    const nextIndex: number = this.verticalMaxChapter + 1;
    if (nextIndex >= this.totalChapters) {
      if (this.autoPageTurn) {
        this.stopAutoPageTurnAtBookEnd();
        return;
      }
      if (!this.verticalEndedToastOnce) {
        this.verticalEndedToastOnce = true;
        promptAction.showToast({ message: '已经是最后一章了', duration: 1500 });
      }
      return;
    }
    this.appendVerticalChapter(nextIndex, false);
  }

  /** 上下滚动提前追加下一章入源（章尾整屏翻页有内容可滚，不因余量不足被截成半屏）。 */
  private prefetchNextVerticalChapter(): void {
    if (this.verticalAppending || this.loadingState) {
      return;
    }
    const nextIndex: number = this.verticalMaxChapter + 1;
    if (nextIndex >= this.totalChapters) {
      return;
    }
    this.appendVerticalChapter(nextIndex, true);
  }

  private async appendVerticalChapter(index: number, silent: boolean): Promise<void> {
    const token: number = this.loadToken;
    this.verticalAppending = true;
    try {
      const normalized: FqNormalizedChapter = await this.fetchChapterText(index);
      if (token !== this.loadToken || normalized.text.trim().length === 0) {
        return;
      }
      const paragraphs: string[] = this.buildParagraphs(normalized.text);
      const paraIdx: number[] = this.alignParaIdx(normalized.paraIdx, paragraphs.length);
      const counts: number[] = await this.fetchIdeaCounts(index, paraIdx);
      if (token !== this.loadToken) {
        return;
      }
      const layout: FqChapterLayout | null = await this.layoutChapter(index, paragraphs, counts, paraIdx, token);
      if (layout === null) {
        return;
      }
      for (let i: number = 0; i < layout.paragraphs.length; i++) {
        this.verticalSource.append(new FqVerticalTextItem(index, i, layout));
      }
      this.verticalMaxChapter = Math.max(this.verticalMaxChapter, index);
      this.chapterPages.set(index, layout.pages.length);
      this.persistChapterPages();
      this.refreshChapterEstimate(index);
    } catch (error) {
      if (!silent) {
        promptAction.showToast({ message: fqErrorMessage(error), duration: 1500 });
      }
    } finally {
      this.verticalAppending = false;
    }
  }

  /** 排版几何（装页 px = 实际渲染 px：vp 元素 × densityPixels，fp 文本 × scaledDensity）。 */
  private buildMetrics(): FqReaderLayoutMetrics {
    const displayData: display.Display = display.getDefaultDisplaySync();
    const density: number = displayData.densityPixels > 0 ? displayData.densityPixels : 1;
    // fp 文本（Text/measureText）实际渲染 px 含系统字体缩放，vp 边距不含：
    // 两者分离换算，否则字体缩放 ≠ 1 时左右边距/页高预留失真。
    const textDensity: number = displayData.scaledDensity > 0 ? displayData.scaledDensity : density;
    const screenW: number = appState.screenWidth > 0 ? appState.screenWidth : displayData.width;
    const screenH: number = appState.screenHeight > 0 ? appState.screenHeight : displayData.height;
    const metrics: FqReaderLayoutMetrics = new FqReaderLayoutMetrics();
    metrics.density = density;
    metrics.pageWidthPx = screenW;
    metrics.pageHeightPx = screenH;
    const sideVp: number = 20 + this.effSideAvoidVp();
    // 眉页/眉脚移入翻页容器槽位三区：区高固定基准值、不含偏移，偏移由浮层 translate 定位
    //（Stack 浮层模型：调整眉页/眉脚位置只移动浮层本身，正文排版与偏移无关）：
    // 眉页区 = 状态栏避让 + 22；眉脚区 = 手势条避让 + 15；正文上下内边距收紧为 10/10。
    const headerZoneVp: number = Math.max(appState.maxTopRect, 32) + 22;
    const footerZoneVp: number = this.readingBottomRect + 15;
    const contentTopVp: number = 10;
    const contentBottomVp: number = 10;
    metrics.sidePaddingVp = sideVp;
    metrics.contentTopVp = contentTopVp;
    metrics.contentBottomVp = contentBottomVp;
    metrics.headerZoneVp = headerZoneVp;
    metrics.footerZoneVp = footerZoneVp;
    metrics.fontSizeFp = this.effFontSize();
    metrics.lineHeightFp = Math.round(this.effFontSize() * this.effLineHeight() * 10) / 10;
    metrics.fontSizePx = this.effFontSize() * textDensity;
    // 渲染 .lineHeight(lineHeightFp)：px 必须由取整后的 fp 值换算，装页与渲染逐行严格一致
    metrics.lineHeightPx = metrics.lineHeightFp * textDensity;
    const gapVp: number = Math.max(6, Math.round(this.effFontSize() * 0.5));
    metrics.paraGapVp = gapVp;
    metrics.paraGapPx = gapVp * density;
    metrics.titleFontFp = Math.round(this.effFontSize() * 1.26);
    metrics.titleLineFp = Math.round(this.effFontSize() * 1.26 * 1.4);
    metrics.titleLinePx = metrics.titleLineFp * textDensity;
    const titleTopVp: number = Math.max(4, Math.round(this.effFontSize() * 0.4));
    metrics.titleTopVp = titleTopVp;
    metrics.titleTopPx = titleTopVp * density;
    const titleBottomVp: number = Math.max(8, Math.round(this.effFontSize() * 0.7));
    metrics.titleBottomVp = titleBottomVp;
    metrics.titleBottomPx = titleBottomVp * density;
    // 段评气泡随正文字号等比缩放（基准 19fp）：
    // 字号缩小/系统字体放大时胶囊不再以固定高度撑破行高（页底切行的根因之一）
    const bubbleScale: number = Math.max(0.55, this.effFontSize() / 19);
    metrics.textDensity = textDensity;
    metrics.bubbleScale = bubbleScale;
    metrics.bubbleIconFp = Math.max(10, Math.round( 24 * bubbleScale));
    metrics.bubbleTextFp = Math.max(7, Math.round(11 * bubbleScale));
    metrics.bubblePadHVp = Math.max(4, Math.round(9 * bubbleScale));
    metrics.bubblePadVVp = Math.max(2, Math.round(3 * bubbleScale));
    metrics.bubbleRadiusVp = Math.max(6, Math.round(11 * bubbleScale));
    metrics.bubbleSpaceVp = Math.max(2, Math.round(4 * bubbleScale));
    metrics.bubbleGapVp = Math.max(3, Math.round(FQ_BUBBLE_GAP_VP * bubbleScale));
    metrics.bubbleMarginTopVp = Math.max(2, Math.round(4 * bubbleScale));
    const capsuleFpPx: number = Math.max(metrics.bubbleIconFp * 1.25,
      metrics.bubbleTextFp * 1.45) * textDensity;
    metrics.bubbleCapsulePx = Math.ceil(capsuleFpPx) + 2 * metrics.bubblePadVVp * density;
    metrics.bubbleRowPx = metrics.bubbleMarginTopVp * density + metrics.bubbleCapsulePx;
    metrics.bubbleRowVp = metrics.bubbleRowPx / density;
    metrics.contentWidthPx = screenW - sideVp * 2 * density;
    metrics.contentHeightPx = screenH
      - (headerZoneVp + contentTopVp + contentBottomVp + footerZoneVp) * density;
    // 双页栏布局（仅分页模式生效，上下滚动恒单栏）
    const columns: number = this.resolvePagedColumns();
    metrics.columns = columns;
    if (columns > 1) {
      // 栏间距（对齐 fqapp）：clamp(24, 边距×2, 内容宽×0.25)；栏宽 = (内容宽 - 间距) / 栏数
      const columnGapVp: number = Math.min(Math.max(24, sideVp * 2),
        metrics.contentWidthPx / density * 0.25);
      metrics.columnGapPx = columnGapVp * density;
      metrics.columnWidthPx = (metrics.contentWidthPx - metrics.columnGapPx) / columns;
    } else {
      metrics.columnGapPx = 0;
      metrics.columnWidthPx = metrics.contentWidthPx;
    }
    hilog.info(0x0001, 'FqM', `buildMetrics footer=${metrics.footerZoneVp} header=${metrics.headerZoneVp} contentH=${metrics.contentHeightPx} lineH=${metrics.lineHeightPx} fontSize=${this.fontSize}`);
    return metrics;
  }

  /** 分页模式栏数解析（无副作用，供 buildMetrics 与 changeFlip 出滚动比对共用）：
   *  0 自动（≥840vp 且横屏双栏）/ 1 单栏 / 2 双栏（≥420vp）；上下滚动恒 1；阈值对齐 fqapp。 */
  private resolvePagedColumns(): number {
    if (this.flipIndex === 2 || this.columnMode === 1) {
      return 1;
    }
    const displayData: display.Display = display.getDefaultDisplaySync();
    const density: number = displayData.densityPixels > 0 ? displayData.densityPixels : 1;
    const screenW: number = appState.screenWidth > 0 ? appState.screenWidth : displayData.width;
    const screenH: number = appState.screenHeight > 0 ? appState.screenHeight : displayData.height;
    const viewportWVp: number = screenW / density;
    if (viewportWVp < 420) {
      return 1;
    }
    if (this.columnMode === 2) {
      return 2;
    }
    return viewportWVp >= 840 && viewportWVp > screenH / density ? 2 : 1;
  }

  /** 章节文本 → 段落数组（首段章题不加缩进，其余段加 '\u3000\u3000' 前缀，幂等）。 */
  private buildParagraphs(text: string): string[] {
    // 正文替换规则（阅读时应用：全局 + 本书，按序执行；无规则原样返回）
    const ruled: string = FqReplaceRules.apply(text, this.bookId);
    const lines: string[] = ruled.split('\n');
    const paragraphs: string[] = [];
    for (const line of lines) {
      const trimmed: string = line.trim();
      if (trimmed.length === 0) {
        continue;
      }
      if (paragraphs.length === 0) {
        paragraphs.push(trimmed);
      } else {
        paragraphs.push(`\u3000\u3000${trimmed}`);
      }
    }
    return paragraphs;
  }

  /** 测量回调（UIContext.getMeasureUtils 包装，返回 px）。
   * 真机实测（API 26）：measureText 传 fontFamily 对已注册的自定义字体
   * （书宋/黑体/导入 fqc_ 族）返回的宽度与 Text 真实渲染宽度完全一致
   * （文档「fontFamily 只支持 HarmonyOS Sans」的描述已过时）；不传
   * fontFamily 测的是系统默认字体（与本机 'HarmonyOS Sans' 也不同）。
   * 故：自定义字体直接带 fontFamily 精确测量——此前解析式合成测量
   * （全角 1em/弯引号 0.5em/canvas 半角）对导入字体偏窄，行预算超支
   * 后尾部字被 maxLines(1) 裁掉即「行尾吞字」；OffscreenCanvas 的
   * measureText 会忽略 fontFamily（恒测默认字体）且单位为 vp，不可用。
   * 系统字体模式测量与渲染同源，维持原样。 */
  private measureFn(): FqMeasureFn {
    const customFont: boolean = this.readerFontFamily.length > 0;
    const utils = this.getUIContext().getMeasureUtils();
    if (!customFont) {
      return (text: string, fontSizeFp: number, fontWeight: string): number => {
        return utils.measureText({
          textContent: text,
          fontSize: fontSizeFp,
          fontWeight: fontWeight,
        });
      };
    }
    const family: string = this.readerFontFamily;
    return (text: string, fontSizeFp: number, fontWeight: string): number => {
      return utils.measureText({
        textContent: text,
        fontSize: fontSizeFp,
        fontWeight: fontWeight,
        fontFamily: family,
      });
    };
  }

  /** 章节分页（同步，~百 ms 级；调用方保证 loading 遮罩或预载时机；counts 为已拉取的段评计数）。 */
  /** paraIdx 对齐展示段落数：正文归一化后无空行，行数天然一致；
   *  缓存/本地书来源 paraIdx 为空数组，补 -1（无上游段 id，段评恒 0）。 */
  private alignParaIdx(paraIdx: number[], paragraphCount: number): number[] {
    const aligned: number[] = [];
    for (let index: number = 0; index < paragraphCount; index++) {
      aligned.push(index < paraIdx.length ? paraIdx[index] : -1);
    }
    return aligned;
  }

  /** 章节排版（节流版）：逐段累计字符预算让出 UI 线程，token 失配（换章/重排/离页）
   *  中止返回 null；分页结果与同步排版逐位一致。 */
  private async layoutChapter(index: number, paragraphs: string[], counts: number[], paraIdx: number[],
    token: number): Promise<FqChapterLayout | null> {
    const metrics: FqReaderLayoutMetrics = this.cachedMetrics;
    const engine: FqPaginationEngine = new FqPaginationEngine(this.measureFn());
    // 段评关闭：分页引擎喂全零计数（气泡不参与装页），布局仍保留真实计数供开关回开复用
    const engineCounts: number[] = this.showParagraphComment ? counts : this.zeroCounts(counts.length);
    const yieldOptions: FqLayoutYieldOptions = {
      budgetChars: FQ_LAYOUT_YIELD_CHARS,
      shouldContinue: (): boolean => token === this.loadToken,
      yieldFn: fqYieldToUiFrame,
    };
    const layout: FqChapterLayout | null =
      await engine.layout(index, paragraphs, metrics, engineCounts, yieldOptions);
    if (layout === null) {
      return null;
    }
    layout.commentCounts = counts.slice();
    layout.paraIdx = paraIdx.slice();
    return layout;
  }

  /** 段评气泡计数：本地书/只读来源（书旗）全 0；联网取 /api/v1/chapters/{itemId}/reviews（装饰性数据，失败全 0）。 */
  private async fetchIdeaCounts(index: number, paraIdx: number[]): Promise<number[]> {
    const chapter: FqChapter | undefined = this.chapters[index];
    if (chapter === undefined || this.readOnly || FqLocalBookStore.isLocalBookId(this.bookId)) {
      return this.zeroCounts(paraIdx.length);
    }
    return FqBackend.get().chapterIdeaCounts(chapter.itemId, paraIdx);
  }

  private zeroCounts(paragraphCount: number): number[] {
    const counts: number[] = [];
    for (let index: number = 0; index < paragraphCount; index++) {
      counts.push(0);
    }
    return counts;
  }

  /** 恢复页下标：'p2:段:字符' 进度解析，非法/缺失回退章首。 */
  private restorePageIndex(layout: FqChapterLayout, domPos: string): number {
    if (domPos.startsWith('p2:')) {
      const parts: string[] = domPos.substring(3).split(':');
      if (parts.length === 2) {
        const para: number = parseInt(parts[0], 10);
        const char: number = parseInt(parts[1], 10);
        if (!Number.isNaN(para) && !Number.isNaN(char)) {
          return fqPageIndexForPosition(layout.pages, para, char);
        }
      }
    }
    return 0;
  }

  /** 邻章预载（后台，token 保护；先 next 后 prev；上下滚动模式按需追加不预载）。 */
  private async preloadNeighbors(token: number): Promise<void> {
    if (this.flipIndex === 2) {
      return;
    }
    const nextIndex: number = this.chapterIndex + 1;
    if (nextIndex < this.totalChapters) {
      try {
        const normalizedNext: FqNormalizedChapter = await this.fetchChapterText(nextIndex);
        if (token !== this.loadToken || normalizedNext.text.trim().length === 0) {
          if (token !== this.loadToken) {
            return;
          }
        } else {
          const paragraphs: string[] = this.buildParagraphs(normalizedNext.text);
          const paraIdx: number[] = this.alignParaIdx(normalizedNext.paraIdx, paragraphs.length);
          const counts: number[] = await this.fetchIdeaCounts(nextIndex, paraIdx);
          if (token !== this.loadToken) {
            return;
          }
          this.nextLayout = await this.layoutChapter(nextIndex, paragraphs, counts, paraIdx, token);
        }
      } catch (error) {
        // 邻章预载失败不阻断（跨章时回退整章加载路径）
      }
    }
    if (token !== this.loadToken) {
      return;
    }
    const prevIndex: number = this.chapterIndex - 1;
    if (prevIndex >= 0) {
      try {
        const normalizedPrev: FqNormalizedChapter = await this.fetchChapterText(prevIndex);
        if (token === this.loadToken && normalizedPrev.text.trim().length > 0) {
          const paragraphs: string[] = this.buildParagraphs(normalizedPrev.text);
          const paraIdx: number[] = this.alignParaIdx(normalizedPrev.paraIdx, paragraphs.length);
          const counts: number[] = await this.fetchIdeaCounts(prevIndex, paraIdx);
          if (token === this.loadToken) {
            this.prevLayout = await this.layoutChapter(prevIndex, paragraphs, counts, paraIdx, token);
          }
        }
      } catch (error) {
        // 邻章预载失败不阻断
      }
    }
  }

  /** 重排串行守卫：排版节流让出后并发重排只有最新一次生效（旧次让出后即作废）。 */
  private relayoutSerial: number = 0;

  /** 配置变化重排：保持当前页首位置（字号/行距/字体/窗口尺寸变化）。 */
  private async relayoutKeepPosition(): Promise<void> {
    const layout: FqChapterLayout | null = this.curLayout;
    hilog.info(0x0001, 'FqM', `relayout triggered family=${this.readerFontFamily} font=${this.effFontSize()} lh=${this.effLineHeight()} curLayout!=null=${layout !== null}`);
    if (layout === null || layout.pages.length === 0) {
      return;
    }
    const currentPage: FqReaderPageData | undefined = layout.pages[this.pageIndex];
    const para: number = currentPage !== undefined && currentPage.startPara >= 0 ? currentPage.startPara : 0;
    const char: number = currentPage !== undefined && currentPage.startPara >= 0 ? currentPage.startChar : 0;
    const serial: number = ++this.relayoutSerial;
    const token: number = this.loadToken;
    this.cachedMetrics = this.buildMetrics();
    const relaid: FqChapterLayout | null = await this.layoutChapter(this.chapterIndex, layout.paragraphs,
      layout.commentCounts, layout.paraIdx, token);
    // 让出期间有更新的一次重排/换章接手：本次作废
    if (serial !== this.relayoutSerial || relaid === null) {
      return;
    }
    this.curLayout = relaid;
    this.pageIndex = fqPageIndexForPosition(relaid.pages, para, char);
    this.shownPageOffset = this.pageIndex;
    this.chapterPages.set(this.chapterIndex, relaid.pages.length);
    this.persistChapterPages();
    this.prevLayout = null;
    this.nextLayout = null;
    this.saveProgressNow();
    if (this.flipIndex === 2) {
      this.buildVertical(this.verticalCurPara);
      return;
    }
    this.preloadNeighbors(this.loadToken);
  }

  // ---------------------------------------------------------------------------
  // 行为（对齐 ReaderPage）
  // ---------------------------------------------------------------------------

  /** 系统深浅色（appState.isDark 的计算映射，供 @Monitor 监听）。 */
  @Computed
  get systemDark(): boolean {
    return appState.isDark;
  }

  /** 正文替换规则变更：重排当前章（新规则即时生效）。 */
  @Monitor('storeBus.replaceRuleVersion')
  onReplaceRulesChanged(): void {
    void this.openChapter(this.chapterIndex, '');
  }

  /** 阅读主题管理页变更：页面可见时同步本地主题列表（PC 双栏等两页同时可见场景）。 */
  @Monitor('storeBus.readerThemeVersion')
  onExternalReaderThemesChanged(): void {
    if (!this.pageShown) {
      return;
    }
    void this.syncCustomThemesFromStore();
  }

  @Monitor('systemDark')
  onSystemDarkChange(): void {
    // 显式选中深色/浅色模式时不再跟随软件设置变化
    if (this.readerColorMode !== FQ_READER_MODE_FOLLOW) {
      return;
    }
    // 软件设置强制深/浅时，系统深浅翻转不影响页面
    const appMode: number = FqAppSettingsStore.getThemeMode();
    if (appMode === FQ_THEME_DARK || appMode === FQ_THEME_LIGHT) {
      return;
    }
    if (this.themeIndex === -1) {
      this.applySettingChange(false);
      return;
    }
    // 双模式自定义主题：系统深浅翻转 → 变体切换（背景/排版参数可能变化，保位重排）
    if (this.themeIndex === 4) {
      const custom: FqCustomReaderTheme | null = this.activeCustomTheme();
      if (custom !== null && fqCustomThemeBothModesSet(custom)) {
        void this.applyThemeSelection((): void => {
        });
        return;
      }
      this.applySettingChange(false);
      return;
    }
    // 预设主题下显式选「跟随软件设置」：系统深浅翻转驱动 chrome 与生效主题刷新
    this.applySettingChange(false);
  }

  /** 窗口宽度/高度（供 @Monitor 监听小窗/全屏切换）。 */
  @Computed
  get windowWidth(): number {
    return appState.screenWidth;
  }

  @Computed
  get windowHeight(): number {
    return appState.screenHeight;
  }

  /** 避让区高度（供 @Monitor 监听状态栏/手势条变化）。 */
  @Computed
  get avoidBottom(): number {
    return appState.bottomRect;
  }

  @Computed
  get avoidTop(): number {
    return appState.maxTopRect;
  }

  /** 窗口尺寸变化：重建几何并保位重排。 */
  @Monitor('windowWidth', 'windowHeight')
  onWindowSizeChange(): void {
    if (this.curLayout === null || this.loadingState) {
      return;
    }
    this.relayoutKeepPosition();
  }

  /** 避让区变化（状态栏/手势条显隐）：记录阅读时避让高（工具栏关闭态），更新几何不重排。 */
  @Monitor('avoidBottom', 'avoidTop')
  onAvoidAreaChange(): void {
    if (!this.menuVisible) {
      this.readingBottomRect = appState.bottomRect;
    }
    this.cachedMetrics = this.buildMetrics();
  }

  // ---------------------------------------------------------------------------
  // 边听边读：跟随 fqAudioSession 章节与字幕，高亮朗读段落并自动翻页
  // ---------------------------------------------------------------------------

  /** 播放会话当前章下标（供 @Monitor 监听音频换章）。 */
  @Computed
  get audioChapterIndex(): number {
    return fqAudioSession.index;
  }

  /** 播放会话当前位置（ms，供 @Monitor 监听字幕推进）。 */
  @Computed
  get audioPositionMs(): number {
    return Math.round(fqAudioSession.positionSec * 1000);
  }

  /** 播放会话起播意图（供 @Monitor 监听播放停止/恢复；停止即清跟读高亮）。 */
  @Computed
  get audioWantPlay(): boolean {
    return fqAudioSession.wantPlay;
  }

  /** 离线朗读当前片段原文（供 @Monitor 监听朗读推进）。 */
  @Computed
  get audioTtsCueText(): string {
    return fqAudioSession.ttsCueText;
  }

  /** 朗读片段推进：刷新段落高亮与跟读翻页（离线朗读无字幕轨，以片段为 cue）。 */
  @Monitor('audioTtsCueText')
  onAudioTtsCueChange(): void {
    this.syncListenHighlight();
  }

  /** 播放停止/恢复：暂停保留跟读高亮（对齐 fqapp：官方暂停时朗读标记仍留在正文上，
   *  据此显示「继续播放」；恢复播放 cue 未变沿用旧高亮，读到下一段自然切换）；
   *  会话关闭（整本停播）才清高亮。 */
  @Monitor('audioWantPlay')
  onAudioWantPlayChange(): void {
    if (!this.listenAlong) {
      return;
    }
    if (!fqAudioSession.wantPlay) {
      if (!fqAudioSession.hasSession) {
        this.highlightParaIndex = -1;
        this.lastCueIndex = -2;
        this.lastTtsCue = '';
        this.awayAnchorCueKey = '';
      }
    } else {
      this.syncListenHighlight();
    }
  }

  /** 音频换章：阅读页跟章（itemId 优先、标题次之、下标兜底）。 */
  @Monitor('audioChapterIndex')
  onAudioChapterChange(): void {
    if (!this.listenAlong || this.chapters.length === 0) {
      return;
    }
    const target: number = this.audioChapterTarget();
    if (target >= 0 && target !== this.chapterIndex) {
      this.openChapter(target, '');
    } else {
      this.syncListenHighlight();
    }
  }

  /** 朗读章在本书目录中的下标（itemId 优先、标题次之、下标兜底；-1 未命中）。 */
  private audioChapterTarget(): number {
    if (this.chapters.length === 0) {
      return -1;
    }
    const chapter: FqChapter | undefined = fqAudioSession.chapters[fqAudioSession.index];
    if (chapter === undefined) {
      return -1;
    }
    let target: number = -1;
    for (let i: number = 0; i < this.chapters.length; i++) {
      if (this.chapters[i].itemId === chapter.itemId) {
        target = i;
        break;
      }
    }
    if (target < 0) {
      for (let i: number = 0; i < this.chapters.length; i++) {
        if (this.chapters[i].title === chapter.title) {
          target = i;
          break;
        }
      }
    }
    if (target < 0 && fqAudioSession.index < this.chapters.length) {
      target = fqAudioSession.index;
    }
    return target;
  }

  /** 当前展示章与朗读章是否同一章（itemId 对齐；任一侧缺失视为同章走原逻辑）。 */
  private sameChapterAsAudio(): boolean {
    const curChapter: FqChapter | undefined = this.chapters[this.chapterIndex];
    const audioChapter: FqChapter | undefined = fqAudioSession.chapters[fqAudioSession.index];
    if (curChapter === undefined || audioChapter === undefined) {
      return true;
    }
    return curChapter.itemId === audioChapter.itemId;
  }

  /** 朗读 cue 键（离线朗读取片段原文、在线听书取字幕行下标，均带朗读章下标）。 */
  private audioCueKey(): string {
    if (fqAudioSession.ttsMode) {
      return `${fqAudioSession.index}:${fqAudioSession.ttsCueText}`;
    }
    const track: FqSubtitleTrack = fqAudioSession.subtitleTrack;
    const cueIndex: number = track.isEmpty ? -1 : track.indexAt(fqAudioSession.positionSec * 1000);
    return `${fqAudioSession.index}:${cueIndex}`;
  }

  /** 播放位置推进：刷新段落高亮与跟读翻页。 */
  @Monitor('audioPositionMs')
  onAudioPositionChange(): void {
    this.syncListenHighlight();
  }

  /** 槽位页高亮段（仅当前章页生效，邻章越界页不串高亮；暂停保留，
   *  手动翻离朗读章时同章守卫隐藏旧高亮，回章恢复）。 */
  private slotHighlightPara(slot: number): number {
    if (!this.listenAlong || this.highlightParaIndex < 0 || !this.sameChapterAsAudio()) {
      return -1;
    }
    const layout: FqChapterLayout | null = this.layoutForSlot(slot);
    const cur: FqChapterLayout | null = this.curLayout;
    if (layout === null || cur === null || layout.chapterIndex !== cur.chapterIndex) {
      return -1;
    }
    return this.highlightParaIndex;
  }

  /** 跟读高亮同步：cue 变化才重算；段落匹配失败保留旧高亮；
   *  暂停保留高亮（对齐 fqapp：官方暂停时朗读标记仍留在正文上），
   *  仅会话关闭（整本停播）清高亮——听书停下阅读页不留高亮段落。 */
  private syncListenHighlight(): void {
    if (!this.listenAlong) {
      return;
    }
    if (!fqAudioSession.wantPlay) {
      // 暂停保留高亮（对齐 fqapp：官方暂停时朗读标记仍留在正文上）；
      // 仅会话关闭（整本停播）清高亮——听书停下阅读页不留高亮段落
      if (!fqAudioSession.hasSession) {
        this.highlightParaIndex = -1;
        this.lastCueIndex = -2;
        this.lastTtsCue = '';
        this.awayAnchorCueKey = '';
      }
      return;
    }
    const layout: FqChapterLayout | null = this.curLayout;
    if (layout === null || this.loadingState) {
      return;
    }
    if (!this.sameChapterAsAudio()) {
      // 手动翻离朗读章：cue 匹配的是朗读章段落、对不上当前章，直接返回会永久断跟；
      // 锚定翻离时的 cue，朗读推进到下一 cue 再跳回朗读章续跟（对齐章内翻页拉回语义）
      const key: string = this.audioCueKey();
      if (key !== this.awayAnchorCueKey) {
        this.awayAnchorCueKey = key;
        const target: number = this.audioChapterTarget();
        if (target >= 0 && target !== this.chapterIndex) {
          this.openChapter(target, '');
        }
      }
      return;
    }
    this.awayAnchorCueKey = '';
    if (fqAudioSession.ttsMode) {
      // 离线朗读：无字幕轨，当前朗读片段原文即 cue
      const cue: string = fqAudioSession.ttsCueText;
      if (cue.length === 0) {
        this.highlightParaIndex = -1;
        return;
      }
      if (cue === this.lastTtsCue) {
        return;
      }
      this.lastTtsCue = cue;
      const para: number = this.matchParaForCue(cue);
      if (para < 0) {
        return;
      }
      this.highlightParaIndex = para;
      this.turnToHighlightPage(layout, para);
      return;
    }
    const track: FqSubtitleTrack = fqAudioSession.subtitleTrack;
    if (track.isEmpty) {
      this.highlightParaIndex = -1;
      return;
    }
    const cueIndex: number = track.indexAt(fqAudioSession.positionSec * 1000);
    if (cueIndex === this.lastCueIndex) {
      return;
    }
    this.lastCueIndex = cueIndex;
    if (cueIndex < 0) {
      this.highlightParaIndex = -1;
      return;
    }
    const cue: FqSubtitleCue | undefined = track.cues[cueIndex];
    if (cue === undefined) {
      return;
    }
    const para: number = this.matchParaForCue(cue.text);
    if (para < 0) {
      return;
    }
    this.highlightParaIndex = para;
    this.turnToHighlightPage(layout, para);
  }

  /** 高亮段翻页跟随（上下滚动模式滚到段、翻页/覆盖模式切页）。 */
  private turnToHighlightPage(layout: FqChapterLayout, para: number): void {
    const pageIdx: number = fqPageIndexForPosition(layout.pages, para, 0);
    if (pageIdx !== this.pageIndex) {
      this.pageIndex = pageIdx;
      this.shownPageOffset = pageIdx;
      if (this.flipIndex === 2) {
        const target: number = this.verticalSource.indexOf(this.chapterIndex, para);
        if (target >= 0) {
          this.verticalScroller.scrollToIndex(target, true);
        }
      }
      this.afterPageShown();
    }
  }

  /** 边听边读：双击段落 → 听书定位到该段（离线朗读按段原文定位，在线听书按字幕行定位；
   *  跨章/未命中/装载失败自然忽略）。 */
  private seekListenParaFromTap(paraIndex: number): void {
    if (!this.listenAlong || paraIndex < 0) {
      return;
    }
    const layout: FqChapterLayout | null = this.curLayout;
    if (layout === null || paraIndex >= layout.paragraphs.length) {
      return;
    }
    const paraText: string = layout.paragraphs[paraIndex].trim();
    if (paraText.length === 0) {
      return;
    }
    // 仅当前播放章生效：朗读文本/字幕轨属于播放章，跨章段落定位会错位
    const curChapter: FqChapter | undefined = this.chapters[this.chapterIndex];
    const audioChapter: FqChapter | undefined = fqAudioSession.chapters[fqAudioSession.index];
    if (curChapter === undefined || audioChapter === undefined || curChapter.itemId !== audioChapter.itemId) {
      return;
    }
    if (fqAudioSession.ttsMode) {
      // 离线朗读：按段原文定位（装载中延后、未命中忽略）
      const accepted: boolean = fqAudioSession.seekTtsByText(paraText);
      if (accepted && !fqAudioSession.wantPlay) {
        promptAction.showToast({ message: '已定位到本段，播放后从这里开始读', duration: 1500 });
      }
      return;
    }
    // 在线听书：段落 → 命中字幕行 → 定位到该行起始（无字幕轨/未命中忽略）
    const track: FqSubtitleTrack = fqAudioSession.subtitleTrack;
    if (track.isEmpty) {
      return;
    }
    const normPara: string = ReaderPage.normText(paraText);
    for (const cue of track.cues) {
      if (ReaderPage.cueMatchesPara(ReaderPage.normText(cue.text), normPara)) {
        fqAudioSession.seekTo(cue.startMs / 1000);
        if (!fqAudioSession.wantPlay) {
          promptAction.showToast({ message: '已定位到本段，播放后从这里开始读', duration: 1500 });
        }
        return;
      }
    }
  }

  /** 边听边读段落单击转发：按当前阅读模式走既有触区分发
   *  （翻页模式 → 翻页容器槽位，上下滚动模式 → 滚动分区）。 */
  private onParaZoneTap(globalXVp: number): void {
    if (this.flipIndex === 2) {
      this.onVerticalTap(globalXVp - this.verticalListGlobalXVp);
      return;
    }
    const zoneTap: ((globalXVp: number) => void) | null = this.flipTurn.zoneTap;
    if (zoneTap !== null) {
      zoneTap(globalXVp);
    }
  }

  /** 手势事件首个触点窗口全局 x（vp；无触点回退 0）。 */
  private tapGlobalXVp(event?: GestureEvent): number {
    if (event !== undefined && event.fingerList.length > 0) {
      return event.fingerList[0].globalX;
    }
    return 0;
  }

  /** 字幕行 → 段落下标（游标向前优先，未中回绕；去空白双向包含匹配）。 */
  private matchParaForCue(text: string): number {
    const normCue: string = ReaderPage.normText(text);
    if (normCue.length === 0) {
      return -1;
    }
    const paras: string[] = this.normParas;
    for (let i: number = this.paraCursor; i < paras.length; i++) {
      if (ReaderPage.cueMatchesPara(normCue, paras[i])) {
        this.paraCursor = i;
        return i;
      }
    }
    for (let i: number = 0; i < this.paraCursor && i < paras.length; i++) {
      if (ReaderPage.cueMatchesPara(normCue, paras[i])) {
        this.paraCursor = i;
        return i;
      }
    }
    return -1;
  }

  /** 章切换/重排后复位跟读匹配态并重建去空白段落缓存。 */
  private resetListenState(): void {
    this.lastCueIndex = -2;
    this.paraCursor = 0;
    this.highlightParaIndex = -1;
    this.lastTtsCue = '';
    this.awayAnchorCueKey = this.listenAlong ? this.audioCueKey() : '';
    const layout: FqChapterLayout | null = this.curLayout;
    this.normParas = layout === null ? [] : layout.paragraphs.map(
      (p: string): string => ReaderPage.normText(p));
  }

  /** 去除全部空白（含全角空格/换行），供字幕与段落文本对齐匹配。 */
  private static normText(text: string): string {
    return text.replace(/\s+/g, '');
  }

  /** 段落匹配：双向包含（字幕行为段落子串，或短段为字幕行子串）。 */
  private static cueMatchesPara(normCue: string, normPara: string): boolean {
    if (normPara.length === 0) {
      return false;
    }
    return normPara.indexOf(normCue) >= 0 || normCue.indexOf(normPara) >= 0;
  }

  /** ReadBar 悬浮工具条分发：目录 / 设置 / 上一章 / 下一章。 */
  private onReadBarAction(key: string): void {
    if (key === '目录') {
      this.openSheet();
    } else if (key === '设置') {
      DialogManager.OpenDialog('阅读设置');
    } else if (key === '上一章') {
      this.openPrev();
    } else if (key === '下一章') {
      this.openNext();
    }
  }

  // ---------------------------------------------------------------------------
  // 书签（标题栏「书签」：当前位置收藏 / 列表跳转 / 删除；仿真/横滑下拉快捷添加删除）
  // ---------------------------------------------------------------------------

  /** 打开书签半模态：重拉列表。 */
  private openBookmarkSheet(): void {
    this.reloadBookmarkItems();
    this.bookmarkSheetVisible = true;
  }

  private onBookmarkSheetClose(): void {
    this.bookmarkSheetVisible = false;
  }

  /** 书签 Sheet 高度：屏高 55%（vp），异常回退 420。 */
  private bookmarkSheetHeightVp(): number {
    const displayData: display.Display = display.getDefaultDisplaySync();
    const density: number = displayData.densityPixels > 0 ? displayData.densityPixels : 1;
    const screenHeight: number = appState.screenHeight > 0 ? appState.screenHeight : displayData.height;
    const height: number = Math.round((screenHeight / density) * 0.55);
    return height > 0 ? height : 420;
  }

  private reloadBookmarkItems(): void {
    this.bookmarkItems = FqReaderBookmarkStore.loadBook(this.bookId);
  }

  /** 当前阅读位置（进度同款编码）：分页取页首段，上下滚动取当前段。 */
  private currentDomPos(): string {
    const layout: FqChapterLayout | null = this.curLayout;
    if (layout === null) {
      return '';
    }
    if (this.flipIndex === 2) {
      return `p2:${Math.max(0, this.verticalCurPara)}:0`;
    }
    const page: FqReaderPageData | undefined = layout.pages[this.pageIndex];
    if (page === undefined || page.startPara < 0) {
      return '';
    }
    return `p2:${page.startPara}:${page.startChar}`;
  }

  /** 添加当前位置书签：正文未就绪提示；同位置已有提示；成功刷新列表。 */
  private addBookmarkAtCurrent(): void {
    const layout: FqChapterLayout | null = this.curLayout;
    const domPos: string = this.currentDomPos();
    if (layout === null || domPos.length === 0) {
      promptAction.showToast({ message: '阅读位置尚未就绪', duration: 1500 });
      return;
    }
    const chapter: FqChapter | undefined = this.chapters[this.chapterIndex];
    // 摘录：书签段前 80 字（去缩进/空白前缀），预览用
    let excerpt: string = '';
    const para: number = this.flipIndex === 2 ? this.verticalCurPara
      : (layout.pages[this.pageIndex]?.startPara ?? -1);
    if (para >= 0 && para < layout.paragraphs.length) {
      excerpt = layout.paragraphs[para].trim().substring(0, FQ_BOOKMARK_EXCERPT_MAX);
    }
    const record: FqReaderBookmark = new FqReaderBookmark(this.bookId, this.chapterIndex,
      chapter !== undefined ? chapter.itemId : '', chapter !== undefined ? chapter.title : '',
      domPos, excerpt, Date.now());
    try {
      if (!FqReaderBookmarkStore.add(record)) {
        promptAction.showToast({ message: '当前位置已有书签', duration: 1500 });
        return;
      }
    } catch (error) {
      promptAction.showToast({ message: `${error}`, duration: 1500 });
      return;
    }
    this.reloadBookmarkItems();
    promptAction.showToast({ message: '已添加书签', duration: 1500 });
  }

  /** 书签跳转：itemId 找回章节（空 itemId 回退章下标），同章只做章内重定位。 */
  private jumpToBookmark(item: FqReaderBookmark): void {
    let index: number = -1;
    if (item.chapterItemId.length > 0) {
      for (let i: number = 0; i < this.chapters.length; i++) {
        const chapter: FqChapter | undefined = this.chapters[i];
        if (chapter !== undefined && chapter.itemId === item.chapterItemId) {
          index = i;
          break;
        }
      }
    } else if (item.chapterIndex >= 0 && item.chapterIndex < this.totalChapters) {
      index = item.chapterIndex;
    }
    if (index < 0) {
      promptAction.showToast({ message: '目录中已找不到这条书签的章节', duration: 1500 });
      return;
    }
    this.onBookmarkSheetClose();
    if (index === this.chapterIndex) {
      this.repositionInsideChapter(item.domPos);
    } else {
      this.openChapter(index, item.domPos);
    }
  }

  /** 同章章内重定位：分页恢复页下标，上下滚动平滑滚到段。 */
  private repositionInsideChapter(domPos: string): void {
    const layout: FqChapterLayout | null = this.curLayout;
    if (layout === null || domPos.length === 0) {
      return;
    }
    if (this.flipIndex === 2) {
      const para: number = this.verticalStartPara(domPos);
      this.verticalCurPara = para;
      if (this.verticalSource.totalCount() > para) {
        this.verticalScroller.scrollToIndex(para, true);
      }
      this.saveProgressNow();
      return;
    }
    const pageIdx: number = this.restorePageIndex(layout, domPos);
    if (pageIdx !== this.pageIndex) {
      this.pageIndex = pageIdx;
      this.shownPageOffset = pageIdx;
      this.afterPageShown();
    }
  }

  /** 删除书签：确认弹窗（对齐 fqapp 不可撤销语义）。 */
  private removeBookmark(item: FqReaderBookmark): void {
    const title: string = item.chapterTitle.length > 0 ? item.chapterTitle
      : `第${item.chapterIndex + 1}章`;
    DialogManager.ShowConfirm('删除书签？', `删除「${title}」的书签？此操作不可撤销。`,
      '删除书签', (): void => {
        FqReaderBookmarkStore.remove(item.key);
        this.reloadBookmarkItems();
        promptAction.showToast({ message: '删除书签成功', duration: 1500 });
      });
  }

  // ---------------------------------------------------------------------------
  // 下拉书签（仿真/横滑翻页：FqReaderFlip 竖直下拉，阈值 80vp、阻尼 0.7、上限 240）
  // ---------------------------------------------------------------------------

  /** 下拉书签启用：翻页容器挂载（仿真/横滑）+ 正文就绪 + 无菜单遮挡。 */
  private flipPullEnabled(): boolean {
    return this.flipIndex !== 2 && this.curLayout !== null && !this.loadingState
      && this.errorMsg.length === 0 && !this.menuVisible;
  }

  /** 下拉跟手：累计距离（clamp 0-240），阻尼 0.7 驱动内容位移与提示条。 */
  private onFlipPullDown(offsetVp: number): void {
    if (!this.pullSession) {
      this.pullSession = true;
      this.pullRemoving = FqReaderBookmarkStore.has(this.currentPageBookmarkKey());
    }
    this.pullDistanceVp = Math.min(FQ_BOOKMARK_PULL_MAX_VP, Math.max(0, offsetVp));
    this.bookmarkPullVp = this.pullDistanceVp * FQ_BOOKMARK_PULL_DAMPING;
    this.pullArmed = this.pullDistanceVp >= FQ_BOOKMARK_PULL_THRESHOLD_VP;
  }

  /** 下拉松手：达阈值且起手态未变 → 添加/删除当前页书签；否则回弹。 */
  private onFlipPullEnd(): void {
    const commit: boolean = this.pullSession && this.pullArmed && this.flipPullEnabled();
    const removing: boolean = this.pullRemoving;
    this.resetPullAnimated();
    if (!commit) {
      return;
    }
    if (removing) {
      this.removeCurrentPageBookmark();
    } else {
      this.addBookmarkAtCurrent();
    }
  }

  /** 下拉取消（系统打断）：回弹复位，不提交。 */
  private onFlipPullCancel(): void {
    this.resetPullAnimated();
  }

  /** 回弹复位（200ms 摩擦曲线），清下拉会话状态。 */
  private resetPullAnimated(): void {
    this.pullSession = false;
    this.pullArmed = false;
    this.pullRemoving = false;
    this.pullDistanceVp = 0;
    if (this.bookmarkPullVp > 0) {
      this.getUIContext().animateTo({ duration: 200, curve: Curve.Friction }, (): void => {
        this.bookmarkPullVp = 0;
      });
    }
  }

  /** 当前页书签 key（bookId|chapterItemId|domPos；空 = 位置未就绪）。 */
  private currentPageBookmarkKey(): string {
    const domPos: string = this.currentDomPos();
    const chapter: FqChapter | undefined = this.chapters[this.chapterIndex];
    if (domPos.length === 0 || chapter === undefined) {
      return '';
    }
    return `${this.bookId}|${chapter.itemId}|${domPos}`;
  }

  /** 当前页是否已收藏书签（上下滚动模式右上角标识）。
   *  从 @Local bookmarkItems 里查而不是查静态 store：
   *  V2 细粒度观察只追踪渲染期读到的可观察状态，静态 store 变化不会触发本条件重算；
   *  bookmarkItems 在每次增删后整体替换，位置状态（curLayout/pageIndex 等）变化亦会触发重算。 */
  private currentPageBookmarked(): boolean {
    const key: string = this.currentPageBookmarkKey();
    if (key.length === 0) {
      return false;
    }
    for (let i = 0; i < this.bookmarkItems.length; i++) {
      if (this.bookmarkItems[i].key === key) {
        return true;
      }
    }
    return false;
  }

  /** 槽位页（slot -1/0/1 = 上一页/当前页/下一页）是否已收藏书签（页面内右上角标识）。
   *  跨章邻页（邻章预载布局）按所属章算 key；页码不越界按本章算。 */
  private slotBookmarked(slot: number): boolean {
    const layout: FqChapterLayout | null = this.curLayout;
    if (layout === null) {
      return false;
    }
    const page: FqReaderPageData | null = this.pageForSlot(slot);
    if (page === null || page.startPara < 0) {
      return false;
    }
    const index: number = this.pageIndex + slot;
    let chapterIndex: number = this.chapterIndex;
    if (index < 0) {
      chapterIndex = this.chapterIndex - 1;
    } else if (index >= layout.pages.length) {
      chapterIndex = this.chapterIndex + 1;
    }
    const chapter: FqChapter | undefined = this.chapters[chapterIndex];
    if (chapter === undefined) {
      return false;
    }
    const key: string = `${this.bookId}|${chapter.itemId}|p2:${page.startPara}:${page.startChar}`;
    for (let i = 0; i < this.bookmarkItems.length; i++) {
      if (this.bookmarkItems[i].key === key) {
        return true;
      }
    }
    return false;
  }

  /** 下拉删除当前页书签（轻交互无确认，对齐 fqapp 下拉删除；toast 提示）。 */
  private removeCurrentPageBookmark(): void {
    const key: string = this.currentPageBookmarkKey();
    if (key.length === 0) {
      return;
    }
    FqReaderBookmarkStore.remove(key);
    this.reloadBookmarkItems();
    promptAction.showToast({ message: '删除书签成功', duration: 1500 });
  }

  /** 系统返回：先关段评/书评/目录半模态，再放行返回上一页。
   *  工具栏不在此拦截：左上角返回按钮点击即退出阅读页（对齐 fqapp 返回书籍），
   *  工具栏关闭走正文点击/菜单键。 */
  private handleBackPressed(): boolean {
    if (this.findVisible) {
      this.closeFind();
      return true;
    }
    if (this.paraSheetVisible) {
      this.onParaSheetClose();
      return true;
    }
    if (this.commentSheetVisible) {
      this.onCommentSheetClose();
      return true;
    }
    if (this.bookmarkSheetVisible) {
      this.onBookmarkSheetClose();
      return true;
    }
    if (this.sheetVisible) {
      this.onSheetClose();
      return true;
    }
    // 返回放行前先恢复系统状态栏，等窗口调用落地后再执行 pop：状态栏显隐会异步
    // 触发 avoidAreaChange（topRect 0→状态栏高），若落在 pop 转场中途，返回页
    // （书架/详情）标题栏与列表会在动画里被突然推下去一截；提前就位后转场全程稳定。
    // （aboutToDisappear 里仍兜底恢复一次，幂等跳过重复写入。）
    this.cancelSystemBarHide();
    if (this.exitingByBack) {
      return true;
    }
    this.exitingByBack = true;
    // 退出转场期间收起重内容（见字段注释）：先置位让本帧重建卸载内容树，pop 转场
    // 全程出页只渲染纯色背景；页面随即销毁，无需复位。
    this.exitContentCollapsed = true;
    fqApplyImmersiveSystemBar(true).then((): void => {
      // 记录退出时刻（≈pop 转场起点）：快速「退出→再进书」时进书点击据此延迟 push，
      // 避免新进动画与仍在进行的退出动画重叠。
      fqNoteImmersiveExit();
      // 退出保留 pop 动画：重内容已在本帧收起（exitContentCollapsed），转场期间出页
      // 只渲染纯色背景，主页重组/封面重解码不再与动画抢渲染掉帧（hilog 实测定位）。
      NavPathUtils.pop();
    });
    return true;
  }

  /** 切章：章内查找命中基于旧章段落坐标，清空命中（保留查找框与输入）。 */
  @Monitor('chapterIndex')
  onReaderChapterChange(): void {
    if (this.findVisible && this.findQuery.length > 0) {
      this.clearFindResult();
    }
  }

  /** 标题栏隐藏（点屏关闭菜单/换章等任何路径）时同步关闭章内查找，避免查找框与命中残留。 */
  @Monitor('menuVisible')
  onReaderMenuVisibilityChange(): void {
    if (!this.menuVisible && this.findVisible) {
      this.closeFind();
    }
  }

  /** 沉浸控制：阅读时隐藏系统状态栏，菜单呼出（标题栏/工具栏出现）时恢复。
   *  同时驱动音量键翻页拦截同步：菜单/半模态/开关任一变化即重算注册态。 */
  @Monitor('menuVisible', 'flipIndex', 'volumeKeyPaging', 'sheetVisible',
    'commentSheetVisible', 'paraSheetVisible', 'bookmarkSheetVisible')
  onReaderOverlayChange(): void {
    // 状态栏隐藏延迟窗口（进场/返回转场）内不动状态栏，由 deferSystemBarHide 定时器统一收口：
    // 一是避免 aboutToAppear 的设置赋值触发本 @Monitor 在转场中途直隐状态栏，
    // 二是保证转场期间避让区稳定、底层书架不跳。
    // 页面不可见（被正文规则页等上层页覆盖）时也不动系统栏：
    // 上层页常驻状态栏，阅读页后台重排版（如替换规则开关触发）不得把状态栏隐藏掉。
    if (this.pageShown && this.systemBarDeferTimer < 0) {
      this.applySystemBar(this.menuVisible);
    }
    this.syncVolumeKeyConsumer();
  }

  /** 音量键翻页拦截同步：仅页面在顶 + 开关开
   *  + 无菜单/半模态遮挡 + 非边听边读时消费音量上/下键（优先于系统音量）。 */
  private syncVolumeKeyConsumer(): void {
    const want: boolean = this.pageShown && this.volumeKeyPaging
      && !this.menuVisible && !this.sheetVisible && !this.commentSheetVisible
      && !this.paraSheetVisible && !this.bookmarkSheetVisible && !this.listenAlong;
    FqVolumeKeyPaging.sync(want, (): void => {
      this.onVolumeKey(false);
    }, (): void => {
      this.onVolumeKey(true);
    });
  }

  /** 自动翻页暂停条件：标题栏菜单、全部 sheet/弹窗、查找、换源、跟读、加载/错误态任一出现即暂停。 */
  @Computed
  get autoPageTurnBlocked(): boolean {
    return this.menuVisible || this.sheetVisible || this.commentSheetVisible
      || this.paraSheetVisible || this.bookmarkSheetVisible || this.findVisible
      || this.replaceEditorVisible || this.switchSheetVisible
      || appState.settingsDialogVisible || this.listenAlong
      || this.loadingState || this.errorMsg.length > 0;
  }

  @Monitor('autoPageTurnBlocked')
  onAutoPageTurnBlockedChange(): void {
    this.syncAutoPageTurnTimer();
  }

  private clampAutoPageTurnSeconds(seconds: number): number {
    return Math.min(FQ_AUTO_PAGE_TURN_MAX_SECONDS,
      Math.max(FQ_AUTO_PAGE_TURN_MIN_SECONDS, Math.round(seconds)));
  }

  private autoPageTurnAllowed(): boolean {
    return this.pageShown && this.autoPageTurn && !this.autoPageTurnBlocked
      && this.chapters.length > 0 && this.curLayout !== null;
  }

  private clearAutoPageTurnTimer(): void {
    this.stopAutoPageTurnTick();
    this.autoTurnRemainingMs = 0;
    this.autoTurnDurationMs = 0;
    this.autoPageTurnProgress = 0;
  }

  private stopAutoPageTurnTick(): void {
    if (this.autoTurnTickTimer >= 0) {
      clearInterval(this.autoTurnTickTimer);
      this.autoTurnTickTimer = -1;
    }
  }

  private syncAutoPageTurnKeepScreen(): void {
    FqWindowManager.setKeepScreenOn('reader_auto_turn', this.autoPageTurn && this.pageShown);
  }

  /** 重排自动翻页计时（翻页/开启/修改间隔后从设定秒数重新开始）。 */
  private scheduleAutoPageTurn(): void {
    this.stopAutoPageTurnTick();
    const seconds: number = this.clampAutoPageTurnSeconds(this.autoPageTurnSeconds);
    this.autoTurnDurationMs = seconds * 1000;
    this.autoTurnRemainingMs = this.autoTurnDurationMs;
    this.autoPageTurnProgress = 0;
    this.syncAutoPageTurnTimer();
  }

  /** 同步自动翻页运行状态：阻塞/隐藏仅暂停并保留剩余时间与扫描进度，恢复后继续。 */
  private syncAutoPageTurnTimer(): void {
    this.syncAutoPageTurnKeepScreen();
    if (!this.autoPageTurn) {
      this.clearAutoPageTurnTimer();
      return;
    }
    if (!this.autoPageTurnAllowed()) {
      this.stopAutoPageTurnTick();
      return;
    }
    if (this.autoTurnDurationMs <= 0 || this.autoTurnRemainingMs <= 0) {
      const seconds: number = this.clampAutoPageTurnSeconds(this.autoPageTurnSeconds);
      this.autoTurnDurationMs = seconds * 1000;
      this.autoTurnRemainingMs = this.autoTurnDurationMs;
      this.autoPageTurnProgress = 0;
    }
    if (this.autoTurnTickTimer >= 0) {
      return;
    }
    this.autoTurnTickTimer = setInterval((): void => {
      if (!this.autoPageTurnAllowed()) {
        this.stopAutoPageTurnTick();
        return;
      }
      this.autoTurnRemainingMs = Math.max(0, this.autoTurnRemainingMs - 100);
      this.autoPageTurnProgress = this.autoTurnDurationMs > 0
        ? Math.min(1, 1 - this.autoTurnRemainingMs / this.autoTurnDurationMs) : 0;
      if (this.autoTurnRemainingMs > 0) {
        return;
      }
      this.stopAutoPageTurnTick();
      this.performAutoPageTurn();
    }, 100);
  }

  private autoPageTurnScanActive(): boolean {
    return this.pageShown && this.autoPageTurn && !this.autoPageTurnBlocked && this.autoPageTurnProgress > 0;
  }

  private autoPageScanHeight(): string {
    const progress: number = Math.min(1, Math.max(0, this.autoPageTurnProgress));
    return `${(progress * 100).toFixed(2)}%`;
  }

  private performAutoPageTurn(): void {
    if (!this.autoPageTurnAllowed()) {
      return;
    }
    const layout: FqChapterLayout | null = this.curLayout;
    if (layout === null) {
      this.scheduleAutoPageTurn();
      return;
    }
    if (this.flipIndex === 2) {
      this.verticalScrollPage(true);
      return;
    }
    const lastPage: boolean = this.pageIndex + 1 >= layout.pages.length;
    if (lastPage && this.chapterIndex + 1 >= this.totalChapters) {
      this.stopAutoPageTurnAtBookEnd();
      return;
    }
    if (lastPage) {
      this.markChapterRead(this.chapterIndex);
      if (this.nextLayout !== null && this.flipTurn.turn !== null) {
        this.flipTurn.turn(true);
      } else {
        this.onFlipTurn(true);
      }
    } else {
      const turn: ((isNext: boolean) => void) | null = this.flipTurn.turn;
      if (turn !== null) {
        turn(true);
      } else {
        this.onFlipTurn(true);
      }
    }
    this.scheduleAutoPageTurn();
  }

  private stopAutoPageTurnAtBookEnd(): void {
    this.clearAutoPageTurnTimer();
    this.syncAutoPageTurnKeepScreen();
    if (!this.autoPageTurn) {
      return;
    }
    this.autoPageTurn = false;
    fqReaderSettingsBus.autoPageTurn = false;
    FqReaderStore.saveAutoPageTurn(false, this.autoPageTurnSeconds);
    promptAction.showToast({ message: '已到全书末尾，自动翻页已停止', duration: 1500 });
  }

  private changeAutoPageTurn(on: boolean): void {
    this.autoPageTurn = on;
    FqReaderStore.saveAutoPageTurn(on, this.autoPageTurnSeconds);
    if (on) {
      this.scheduleAutoPageTurn();
    } else {
      this.clearAutoPageTurnTimer();
      this.syncAutoPageTurnKeepScreen();
    }
  }

  private changeAutoPageTurnSeconds(seconds: number): void {
    const clamped: number = this.clampAutoPageTurnSeconds(seconds);
    this.autoPageTurnSeconds = clamped;
    FqReaderStore.saveAutoPageTurn(this.autoPageTurn, clamped);
    this.scheduleAutoPageTurn();
  }

  /** 音量键/隔空手势动作：分页模式（仿真/横滑/覆盖）走触区点击同款动画翻页，上下滚动模式整屏平滑滚动。 */
  private onVolumeKey(next: boolean): void {
    if (this.flipIndex === 2) {
      this.verticalScrollPage(next);
      return;
    }
    const turn: ((isNext: boolean) => void) | null = this.flipTurn.turn;
    if (turn !== null) {
      turn(next);
      return;
    }
    this.onFlipTurn(next);
  }

  /** 上下滚动模式整屏平滑滚动（音量键 / 左右触区共用）：
   *  滚动量 = 页高 - 眉页 - 眉脚（可视正文区整屏），下限 200vp 防异常小值。 */
  private verticalScrollPage(next: boolean): void {
    const viewportVp: number = this.cachedMetrics.pageHeightPx / this.cachedMetrics.density
      - this.cachedMetrics.headerZoneVp - this.cachedMetrics.footerZoneVp;
    const deltaVp: number = Math.max(200, viewportVp);
    this.getUIContext().animateTo({ duration: 300, curve: Curve.EaseOut }, (): void => {
      this.verticalScroller.scrollBy(0, next ? deltaVp : -deltaVp);
    });
    this.scheduleAutoPageTurn();
  }

  /** 上下滚动模式点击分区：左 1/3 / 右 1/3 滚一屏 / 中区呼出菜单；
   *  屏幕区域点击翻页（appState.tapPagingMode）：0 右翻页 / 1 左翻页 / 2 智感握姿随握持手 / 3 双手翻页左右均下一页，
   *  决定次页滚动方向绑定哪侧触区。 */
  private onVerticalTap(xVp: number): void {
    const w: number = this.screenWidthVp();
    const mode: number = appState.tapPagingMode;
    const bothNext: boolean = mode === 3;
    const nextOnLeft: boolean = mode === 1 || (mode === 2 && appState.holdingHand === 'left');
    if (xVp < w / 3) {
      this.verticalScrollPage(bothNext ? true : nextOnLeft);
      return;
    }
    if (xVp >= w * 2 / 3) {
      this.verticalScrollPage(bothNext ? true : !nextOnLeft);
      return;
    }
    this.toggleMenu();
  }

  /** 窗口宽（vp，含避让区整屏；上下滚动点击分区用）。 */
  private screenWidthVp(): number {
    const displayData: display.Display = display.getDefaultDisplaySync();
    const density: number = displayData.densityPixels > 0 ? displayData.densityPixels : 1;
    return (appState.screenWidth > 0 ? appState.screenWidth : displayData.width) / density;
  }

  /** 延迟隐藏状态栏：转场（~400ms）进行中直隐会让窗口避让区中途塌陷，
   *  底层书架（实时绑 topRect）在白色加载页下上跳，直读进入时观感像页面
   *  被怼一下/从左侧划入且随机出现；推迟到转场结束后再隐。返回/压栈/呼出
   *  菜单时取消定时器走即时恢复。 */
  private deferSystemBarHide(): void {
    this.cancelSystemBarHide();
    this.systemBarDeferTimer = setTimeout((): void => {
      this.systemBarDeferTimer = -1;
      if (!this.menuVisible) {
        this.applySystemBar(false);
      }
    }, 500);
  }

  private cancelSystemBarHide(): void {
    if (this.systemBarDeferTimer >= 0) {
      clearTimeout(this.systemBarDeferTimer);
      this.systemBarDeferTimer = -1;
    }
  }

  private applySystemBar(show: boolean): void {
    fqApplyImmersiveSystemBar(show);
  }

  /** 软件设置档位对应的基础深浅（设置页强制深/浅取对应，跟随系统时取系统深浅）。 */
  private appBaseDark(): boolean {
    const mode: number = FqAppSettingsStore.getThemeMode();
    if (mode === FQ_THEME_DARK) {
      return true;
    }
    if (mode === FQ_THEME_LIGHT) {
      return false;
    }
    // 系统真实深浅：不受本页临时 setColorMode 锁定影响
    return appState.systemDark;
  }

  /** 实际生效的主题下标：-1 跟随应用深浅模式（深 → 夜间，浅 → 纸白）；
   *  4 自定义主题字色同样随深浅；跟随软件设置档随设置页档位。 */
  private effectiveThemeIndex(): number {
    if (this.themeIndex === -1 || this.themeIndex === 4) {
      let dark: boolean;
      if (this.readerColorMode === FQ_READER_MODE_DARK) {
        dark = true;
      } else if (this.readerColorMode === FQ_READER_MODE_LIGHT) {
        dark = false;
      } else {
        dark = this.appBaseDark();
      }
      return dark ? 3 : 0;
    }
    if (this.readerColorMode === FQ_READER_MODE_DARK) {
      return 3;
    }
    if (this.readerColorMode === FQ_READER_MODE_LIGHT) {
      return this.themeIndex === 3 ? 0 : this.themeIndex;
    }
    // 显式跟随软件设置：忽略预设白天/夜间档，按设置档位取夜间/纸白
    return this.appBaseDark() ? 3 : 0;
  }

  /** 根据当前阅读主题推导初始阅读模式（进入页面时保持原有外观，不主动改写）。 */
  private initialReaderMode(): number {
    if (this.themeIndex === 3) {
      return FQ_READER_MODE_DARK;
    }
    if (this.themeIndex >= 0 && this.themeIndex <= 2) {
      return FQ_READER_MODE_LIGHT;
    }
    const appMode: number = FqAppSettingsStore.getThemeMode();
    if (appMode === FQ_THEME_DARK) {
      return FQ_READER_MODE_DARK;
    }
    if (appMode === FQ_THEME_LIGHT) {
      return FQ_READER_MODE_LIGHT;
    }
    return FQ_READER_MODE_FOLLOW;
  }

  /** 右侧阅读模式按钮：仅切换本页深浅模式，不改全局设置，离页恢复。 */
  private onReaderColorModeChange(mode: number): void {
    if (mode === this.readerColorMode) {
      return;
    }
    void this.applyThemeSelection((): void => {
      this.readerColorMode = mode;
    });
  }

  /** 左侧亮度滑块：即时写窗口亮度（仅本页生效，离页/被压栈恢复系统）；手动拖动即退出自动亮度。 */
  private onBrightnessSliderChange(value: number): void {
    if (this.followSystemBrightness) {
      return;
    }
    const next: number = Math.min(100, Math.max(0, Math.round(value)));
    if (this.autoBrightness) {
      this.autoBrightness = false;
      this.stopAmbientLight();
      this.ambientSmoothPercent = -1;
    }
    this.brightnessPercent = next;
    this.brightnessApplied = true;
    this.applyWindowBrightness();
  }

  /** 滑块松手/点击落点：持久化亮度设置。 */
  private onBrightnessSliderCommit(value: number): void {
    if (this.followSystemBrightness) {
      return;
    }
    const next: number = Math.min(100, Math.max(0, Math.round(value)));
    FqReaderStore.saveReaderBrightness(next, this.autoBrightness, false);
  }

  /** 环境光自动亮度球：开关切换（激活主题色图标并订阅环境光实时调亮度）。 */
  private onToggleAutoBrightness(): void {
    if (this.followSystemBrightness) {
      return;
    }
    if (this.autoBrightness) {
      this.autoBrightness = false;
      this.stopAmbientLight();
      this.ambientSmoothPercent = -1;
      FqReaderStore.saveReaderBrightness(this.brightnessPercent, false, false);
      return;
    }
    if (!this.startAmbientLight()) {
      promptAction.showToast({ message: '当前设备不支持环境光自动亮度' });
      return;
    }
    this.autoBrightness = true;
    this.ambientSmoothPercent = -1;
    this.brightnessApplied = true;
    FqReaderStore.saveReaderBrightness(this.brightnessPercent, true, false);
  }

  /** 跟随系统亮度球：开启后撤销窗口亮度覆写并停自动亮度（滑块/自动亮度不可调）；再点关闭回到手动亮度。 */
  private onToggleFollowSystemBrightness(): void {
    if (this.followSystemBrightness) {
      this.followSystemBrightness = false;
      this.brightnessPercent = fqCurrentScreenBrightnessPercent();
      this.brightnessApplied = true;
      this.applyWindowBrightness();
      FqReaderStore.saveReaderBrightness(this.brightnessPercent, false, false);
      return;
    }
    this.followSystemBrightness = true;
    this.autoBrightness = false;
    this.stopAmbientLight();
    this.ambientSmoothPercent = -1;
    this.restoreWindowBrightness();
    this.brightnessApplied = false;
    this.brightnessPercent = fqCurrentScreenBrightnessPercent();
    FqReaderStore.saveReaderBrightness(-1, false, true);
  }

  /** 跟随系统亮度开启期间点击/拖动亮度控件的气泡提示。 */
  private onFollowSystemBlocked(): void {
    if (!this.followSystemBrightness) {
      return;
    }
    promptAction.showToast({ message: '当前跟随系统亮度，请先关闭后再调节' });
  }

  private startAmbientLight(): boolean {
    if (this.ambientListening) {
      return true;
    }
    try {
      sensor.on(sensor.SensorId.AMBIENT_LIGHT, (data: sensor.LightResponse): void => {
        this.onAmbientLightData(data.intensity);
      }, { interval: 200000000 });
      this.ambientListening = true;
      return true;
    } catch (error) {
      this.ambientListening = false;
      return false;
    }
  }

  private stopAmbientLight(): void {
    if (!this.ambientListening) {
      return;
    }
    try {
      sensor.off(sensor.SensorId.AMBIENT_LIGHT);
    } catch (error) {
      // 退订失败忽略
    }
    this.ambientListening = false;
  }

  /** 浅色阅读背景会向环境光传感器贡献屏幕自发光，需按当前亮度扣减估计值，避免浅色模式形成「越暗越亮」正反馈。 */
  private ambientScreenSelfLux(): number {
    return this.brightnessPercent * (this.readerPageDark ? 0.05 : 0.8);
  }

  private onAmbientLightData(intensity: number): void {
    if (!this.autoBrightness || this.followSystemBrightness || !this.pageShown) {
      return;
    }
    const ambientLux: number = Math.max(0, intensity - this.ambientScreenSelfLux());
    const target: number = fqAmbientLuxToBrightnessPercent(ambientLux);
    let next: number = target;
    if (this.ambientSmoothPercent >= 0) {
      next = Math.round(this.ambientSmoothPercent + (target - this.ambientSmoothPercent) * 0.35);
    }
    this.ambientSmoothPercent = next;
    this.brightnessPercent = next;
    this.brightnessApplied = true;
    this.applyWindowBrightness();
  }

  private applyWindowBrightness(): void {
    if (!this.brightnessApplied) {
      return;
    }
    const brightness: number = Math.max(0.01, this.brightnessPercent / 100);
    window.getLastWindow(getContext(this)).then((win: window.Window): void => {
      win.setWindowBrightness(brightness).catch((): void => {
        // 亮度设置失败保持当前亮度
      });
    }).catch((): void => {
      // 窗口未就绪忽略
    });
  }

  private restoreWindowBrightness(): void {
    if (!this.brightnessApplied) {
      return;
    }
    window.getLastWindow(getContext(this)).then((win: window.Window): void => {
      win.setWindowBrightness(-1).catch((): void => {
        // 恢复失败忽略
      });
    }).catch((): void => {
      // 窗口未就绪忽略
    });
  }

  private theme(): FqReaderTheme {
    return FQ_READER_THEMES[this.effectiveThemeIndex()] ?? FQ_READER_THEMES[0];
  }

  /** 当前阅读页是否深色（侧边控件外观随深浅模式切换）。 */
  @Computed
  get readerPageDark(): boolean {
    const custom: FqCustomReaderTheme | null = this.activeCustomTheme();
    if (custom !== null) {
      return this.usingDarkVariant();
    }
    return this.theme().night;
  }

  /** 当前生效的自定义主题条目（主题档 4 且 id 匹配；未选中/未找到返回 null）。 */
  private activeCustomTheme(): FqCustomReaderTheme | null {
    if (this.themeIndex !== 4) {
      return null;
    }
    for (const item of this.customThemes) {
      if (item.id === this.customThemeId) {
        return item;
      }
    }
    return null;
  }

  /** 当前生效自定义主题的背景图路径（按应生效模式取，无返回空串）。 */
  private customBgPathOf(): string {
    const entry: FqCustomReaderTheme | null = this.activeCustomTheme();
    if (entry === null) {
      return '';
    }
    return this.usingDarkVariant() ? entry.darkBgPath : entry.lightBgPath;
  }

  /** 自定义主题背景生效中（主题档 4 且选中条目存在）。 */
  private hasCustomBg(): boolean {
    return this.activeCustomTheme() !== null;
  }

  /** 阅读基础深浅（未计阅读主题锁色）：显式模式取对应，跟随软件设置取设置档位深浅。 */
  private readerBaseDark(): boolean {
    if (this.readerColorMode === FQ_READER_MODE_DARK) {
      return true;
    }
    if (this.readerColorMode === FQ_READER_MODE_LIGHT) {
      return false;
    }
    return this.appBaseDark();
  }

  /** 双模式主题当前应使用的模式：仅设深色图 → 深；仅设浅色图 → 浅；双设 → 阅读基础深浅。 */
  private usingDarkVariant(): boolean {
    const entry: FqCustomReaderTheme | null = this.activeCustomTheme();
    if (entry === null) {
      return false;
    }
    return fqCustomThemeUseDark(entry, this.readerBaseDark());
  }

  /** 正文层背景色：图片背景时透明（由根 Stack 底层背景图承接）；纯色自定义背景返回
   *  当前模式背景色；其余返回主题背景色。 */
  private pageBg(): string {
    const entry: FqCustomReaderTheme | null = this.activeCustomTheme();
    if (entry !== null) {
      if (this.customBgPathOf().length > 0) {
        return 'transparent';
      }
      const color: string = this.usingDarkVariant() ? entry.darkBgColor : entry.lightBgColor;
      if (color.length > 0) {
        return color;
      }
      return this.theme().background;
    }
    return this.theme().background;
  }

  /** 生效正文字号：自定义主题当前模式覆盖（>0）优先，否则全局字号。 */
  private effFontSize(): number {
    const entry: FqCustomReaderTheme | null = this.activeCustomTheme();
    if (entry !== null) {
      const size: number = this.usingDarkVariant() ? entry.darkFontSize : entry.lightFontSize;
      if (size > 0) {
        return size;
      }
    }
    return this.fontSize;
  }

  /** 生效行距：自定义主题当前模式覆盖（>0）优先，否则全局行距。 */
  private effLineHeight(): number {
    const entry: FqCustomReaderTheme | null = this.activeCustomTheme();
    if (entry !== null) {
      const value: number = this.usingDarkVariant() ? entry.darkLineHeight : entry.lightLineHeight;
      if (value > 0) {
        return value;
      }
    }
    return this.lineHeight;
  }

  /** 生效眉页上下偏移：自定义主题当前模式覆盖优先，否则全局默认值。 */
  private effHeaderOffsetVp(): number {
    const entry: FqCustomReaderTheme | null = this.activeCustomTheme();
    if (entry !== null) {
      const dark: boolean = this.usingDarkVariant();
      if (dark ? entry.darkHeaderOffsetOn : entry.lightHeaderOffsetOn) {
        return dark ? entry.darkHeaderOffset : entry.lightHeaderOffset;
      }
    }
    return this.headerOffsetVp;
  }

  /** 生效眉脚上下偏移：自定义主题当前模式覆盖优先，否则全局默认值。 */
  private effFooterOffsetVp(): number {
    const entry: FqCustomReaderTheme | null = this.activeCustomTheme();
    if (entry !== null) {
      const dark: boolean = this.usingDarkVariant();
      if (dark ? entry.darkFooterOffsetOn : entry.lightFooterOffsetOn) {
        return dark ? entry.darkFooterOffset : entry.lightFooterOffset;
      }
    }
    return this.footerOffsetVp;
  }

  /** 生效正文左右避让距离：自定义主题当前模式覆盖优先，否则全局默认值。 */
  private effSideAvoidVp(): number {
    const entry: FqCustomReaderTheme | null = this.activeCustomTheme();
    if (entry !== null) {
      const dark: boolean = this.usingDarkVariant();
      if (dark ? entry.darkSideAvoidOn : entry.lightSideAvoidOn) {
        return dark ? entry.darkSideAvoid : entry.lightSideAvoid;
      }
    }
    return this.sideAvoidVp;
  }

  /** 生效字体档位：自定义主题当前模式覆盖（>=0）优先，否则全局档位。 */
  private effFontIndex(): number {
    const entry: FqCustomReaderTheme | null = this.activeCustomTheme();
    if (entry !== null) {
      const index: number = this.usingDarkVariant() ? entry.darkFontIndex : entry.lightFontIndex;
      if (index >= 0) {
        return index;
      }
    }
    return this.fontIndex;
  }

  /** 生效自定义字体 id：自定义主题当前模式覆盖字体档位（含 3）时取主题对应 id，否则全局 id。 */
  private effCustomFontId(): string {
    const entry: FqCustomReaderTheme | null = this.activeCustomTheme();
    if (entry !== null) {
      const index: number = this.usingDarkVariant() ? entry.darkFontIndex : entry.lightFontIndex;
      if (index >= 0) {
        return this.usingDarkVariant() ? entry.darkCustomFontId : entry.lightCustomFontId;
      }
    }
    return this.customFontId;
  }

  /** 生效系统字体族名（字体档 4）：自定义主题当前模式覆盖时取主题对应族名，否则全局族名；
   *  生效档位非 4 时返回空串（族名不参与排版）。 */
  private effSystemFontFamily(): string {
    const entry: FqCustomReaderTheme | null = this.activeCustomTheme();
    if (entry !== null) {
      const index: number = this.usingDarkVariant() ? entry.darkFontIndex : entry.lightFontIndex;
      if (index >= 0) {
        return index === 4
          ? (this.usingDarkVariant() ? entry.darkSystemFontFamily : entry.lightSystemFontFamily) : '';
      }
    }
    return this.fontIndex === 4 ? this.systemFontFamily : '';
  }

  /** 生效正文字色：自定义主题当前模式覆盖（非空）优先，否则模式预设色（浅墨黑/深夜间灰）。 */
  private effFontColor(): string {
    const entry: FqCustomReaderTheme | null = this.activeCustomTheme();
    if (entry !== null) {
      const color: string = this.usingDarkVariant() ? entry.darkFontColor : entry.lightFontColor;
      if (color.length > 0) {
        return color;
      }
      return this.usingDarkVariant() ? '#9AA0A6' : '#1F2329';
    }
    return this.theme().fontColor;
  }

  /** 生效自定义主题当前模式的对话高亮配置（无自定义主题或该模式未覆盖返回 null = 跟随全局）。 */
  private effThemeDialogue(): FqThemeDialogueConfig | null {
    const entry: FqCustomReaderTheme | null = this.activeCustomTheme();
    if (entry === null) {
      return null;
    }
    const cfg: FqThemeDialogueConfig = this.usingDarkVariant() ? entry.darkDialogue : entry.lightDialogue;
    return cfg.override ? cfg : null;
  }

  /** 生效对话高亮色（自定义主题当前模式覆盖优先）。 */
  private effDialogueHighlightColor(): string {
    const cfg: FqThemeDialogueConfig | null = this.effThemeDialogue();
    return cfg !== null ? cfg.color : this.dialogueHighlightColor;
  }

  /** 生效对话高亮底色开关（自定义主题当前模式覆盖优先）。 */
  private effDialogueBgOn(): boolean {
    const cfg: FqThemeDialogueConfig | null = this.effThemeDialogue();
    return cfg !== null ? cfg.bgOn : this.dialogueBgOn;
  }

  /** 生效对话高亮下划线开关（自定义主题当前模式覆盖优先）。 */
  private effDialogueUnderlineOn(): boolean {
    const cfg: FqThemeDialogueConfig | null = this.effThemeDialogue();
    return cfg !== null ? cfg.underlineOn : this.dialogueUnderlineOn;
  }

  /** 生效对话高亮字色开关（自定义主题当前模式覆盖优先）。 */
  private effDialogueFontColorOn(): boolean {
    const cfg: FqThemeDialogueConfig | null = this.effThemeDialogue();
    return cfg !== null ? cfg.fontColorOn : this.dialogueFontColorOn;
  }

  /** 生效对话高亮下划线线型（自定义主题当前模式覆盖优先）。 */
  private effDialogueUnderlineStyle(): number {
    const cfg: FqThemeDialogueConfig | null = this.effThemeDialogue();
    return cfg !== null ? cfg.underlineStyle : this.dialogueUnderlineStyle;
  }

  /** 生效高亮形式是否有任一开启（含自定义主题覆盖，全关 = 关闭高亮）。 */
  private effDialogueFormsOn(): boolean {
    return this.effDialogueBgOn() || this.effDialogueUnderlineOn() || this.effDialogueFontColorOn();
  }

  /** 上次已锁定的应用色彩模式（去重，避免重复 setColorMode/刷新）。 */
  private appliedColorMode: ConfigurationConstant.ColorMode | null = null;

  /** 应用深浅模式档位（设置页）→ 色彩模式（与 FqAppSettingsStore.applyTheme 一致）。 */
  private appColorMode(): ConfigurationConstant.ColorMode {
    const mode: number = FqAppSettingsStore.getThemeMode();
    if (mode === FQ_THEME_DARK) {
      return ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
    }
    if (mode === FQ_THEME_LIGHT) {
      return ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT;
    }
    return ConfigurationConstant.ColorMode.COLOR_MODE_NOT_SET;
  }

  /**
   * 将应用色彩模式锁定为与生效阅读主题一致：阅读页内系统色 chrome（标题栏/工具栏/
   * 设置弹窗卡片/半模态）随阅读主题渲染，避免系统深色 + 浅色主题时白字不可读
   * （或系统浅色 + 夜间主题时黑字不可读）。「跟随」主题不锁定，沿用设置页深浅模式
   * （应用强制深/浅时随应用，跟随系统时随系统），保证跟随档与全局设置一致；
   * 自定义背景图主题按应生效模式锁定（浅色图 → 浅色工具栏，深色图 → 深色工具栏）；
   * 双模式齐备且应用跟随系统时不锁定（变体随系统切换，chrome 同步跟随）。
   */
  private syncReaderColorMode(): void {
    let mode: ConfigurationConstant.ColorMode;
    if (this.readerColorMode === FQ_READER_MODE_DARK) {
      mode = ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
    } else if (this.readerColorMode === FQ_READER_MODE_LIGHT) {
      mode = ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT;
    } else {
      // 跟随软件设置：软件设置本身为跟随系统时保持 NOT_SET，否则会锁死全局深浅导致系统切换失效
      mode = this.appColorMode();
    }
    appState.readerColorModeLocked = mode !== ConfigurationConstant.ColorMode.COLOR_MODE_NOT_SET;
    if (this.appliedColorMode === mode) {
      return;
    }
    this.appliedColorMode = mode;
    try {
      const context: common.UIAbilityContext =
        this.getUIContext().getHostContext() as common.UIAbilityContext;
      context.getApplicationContext().setColorMode(mode);
      if (mode !== ConfigurationConstant.ColorMode.COLOR_MODE_NOT_SET) {
        themeUtils.colorModeChange(mode);
      }
    } catch (error) {
      // 设置失败保持现状
    }
  }

  /** 退出阅读页：恢复设置页深浅模式档位（跟随系统/浅色/深色），并刷新全局系统色绑定。 */
  private restoreSystemColorMode(): void {
    this.appliedColorMode = null;
    appState.readerColorModeLocked = false;
    try {
      const context: common.UIAbilityContext = appState.abilityContext !== null
        ? appState.abilityContext
        : (this.getUIContext().getHostContext() as common.UIAbilityContext);
      context.getApplicationContext().setColorMode(this.appColorMode());
      themeUtils.colorModeChange(appState.isDark
        ? ConfigurationConstant.ColorMode.COLOR_MODE_DARK
        : ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT);
    } catch (error) {
      // 设置失败保持现状
    }
  }

  /** 槽位页所属章下标（-1 无章）。 */
  private slotChapterIndex(slot: number): number {
    const layout: FqChapterLayout | null = this.layoutForSlot(slot);
    return layout !== null ? layout.chapterIndex : -1;
  }

  /** 槽位页在所属章内的页下标（-1 无页）。 */
  private slotPageInChapter(slot: number): number {
    const layout: FqChapterLayout | null = this.layoutForSlot(slot);
    if (layout === null) {
      return -1;
    }
    const page: FqReaderPageData | null = this.pageForSlot(slot);
    if (page === null) {
      return -1;
    }
    return layout.pages.indexOf(page);
  }

  /** 槽位章标题（空串无章）。 */
  private slotChapterTitle(slot: number): string {
    const index: number = this.slotChapterIndex(slot);
    const chapter: FqChapter | undefined = this.chapters[index];
    return chapter !== undefined ? chapter.title : '';
  }

  /** 槽位眉页序号：标题自带「第N章」前缀取之，否则按章下标生成。 */
  private slotHeaderLabel(slot: number): string {
    const chapterIndex: number = this.slotChapterIndex(slot);
    if (chapterIndex < 0) {
      return '';
    }
    const title: string = this.slotChapterTitle(slot).trim();
    const rest: string = title.replace(FQ_HEADER_PREFIX_RE, '');
    if (title.length > 0 && rest.length < title.length) {
      return title.substring(0, title.length - rest.length);
    }
    return `第${chapterIndex + 1}章`;
  }

  /** 槽位眉页章节名：剥掉「第N章」前缀的标题；无前缀返回完整标题，空标题返回空串。 */
  private slotHeaderName(slot: number): string {
    return this.slotChapterTitle(slot).replace(FQ_HEADER_PREFIX_STRIP_RE, '').trim();
  }

  /** 眉脚电量图标：按系统电量映射到档位图标资源。 */
  private batteryIcon(): Resource {
    const level: number = this.batteryLevel;
    if (level >= 100) {
      return $r('sys.symbol.battery_100percent');
    }
    if (level >= 95) {
      return $r('sys.symbol.battery_95percent');
    }
    if (level >= 90) {
      return $r('sys.symbol.battery_90percent');
    }
    if (level >= 80) {
      return $r('sys.symbol.battery_80percent');
    }
    if (level >= 75) {
      return $r('sys.symbol.battery_75percent');
    }
    if (level >= 70) {
      return $r('sys.symbol.battery_70percent');
    }
    if (level >= 60) {
      return $r('sys.symbol.battery_60percent');
    }
    if (level >= 50) {
      return $r('sys.symbol.battery_50percent');
    }
    if (level >= 40) {
      return $r('sys.symbol.battery_40percent');
    }
    if (level >= 30) {
      return $r('sys.symbol.battery_30percent');
    }
    if (level >= 20) {
      return $r('sys.symbol.battery_20percent');
    }
    if (level >= 15) {
      return $r('sys.symbol.battery_15percent');
    }
    if (level >= 10) {
      return $r('sys.symbol.battery_10percent');
    }
    return $r('sys.symbol.battery_5percent');
  }

  /** 刷新眉脚电量（启动时与 30s 定时器调用；时钟由 TextClock 自渲染）。 */
  private refreshFooterStatus(): void {
    this.batteryLevel = batteryInfo.batterySOC;
  }

  /** 构建整书页数冻结估算：已知章取实测，其余按已知均值（无数据默认 3 页）。 */
  private buildChapterEstimates(): void {
    let knownTotal: number = 0;
    this.chapterPages.forEach((pages: number): void => {
      knownTotal += pages;
    });
    const avg: number = this.chapterPages.size > 0
      ? Math.max(1, Math.round(knownTotal / this.chapterPages.size)) : 3;
    this.chapterEstimate = new Map();
    for (let index: number = 0; index < this.totalChapters; index++) {
      const known: number | undefined = this.chapterPages.get(index);
      this.chapterEstimate.set(index, known !== undefined ? known : avg);
    }
  }

  /** 以实测页数校正某章冻结估算（跨章/跳章时调用，保证整书页码衔接不回跳）。 */
  private refreshChapterEstimate(index: number): void {
    if (index < 0 || index >= this.totalChapters) {
      return;
    }
    const known: number | undefined = this.chapterPages.get(index);
    if (known !== undefined) {
      this.chapterEstimate.set(index, known);
    }
  }

  /** 章节页数（冻结估算值）：会话内稳定，整书页码不随翻页逐页变化。 */
  private estimateChapterPages(index: number): number {
    const estimate: number | undefined = this.chapterEstimate.get(index);
    if (estimate !== undefined) {
      return estimate;
    }
    const known: number | undefined = this.chapterPages.get(index);
    return known !== undefined ? known : 3;
  }

  /** 槽位眉脚整书页码：该槽位页位置（章内页码 + 前序章估算页数）/ 整书估算页数。 */
  private slotFooterPages(slot: number): string {
    if (this.totalChapters <= 0) {
      return '';
    }
    const chapterIndex: number = this.slotChapterIndex(slot);
    const pageInChapter: number = this.slotPageInChapter(slot);
    if (chapterIndex < 0 || pageInChapter < 0) {
      return '';
    }
    let readPages: number = pageInChapter + 1;
    for (let i: number = 0; i < chapterIndex; i++) {
      readPages += this.estimateChapterPages(i);
    }
    let totalPages: number = 0;
    for (let i: number = 0; i < this.totalChapters; i++) {
      totalPages += this.estimateChapterPages(i);
    }
    return `${readPages}/${totalPages}`;
  }

  private openSheet(): void {
    this.sheetOpenToken += 1;
    this.sheetVisible = true;
  }

  private onSheetClose(): void {
    this.sheetVisible = false;
  }

  private hasPrev(): boolean {
    return this.chapterIndex > 0;
  }

  private hasNext(): boolean {
    return this.chapterIndex < this.totalChapters - 1;
  }

  private toggleMenu(): void {
    if (this.sheetVisible) {
      this.onSheetClose();
      return;
    }
   // this.getUIContext().animateTo({ duration: 300 }, ()=>{
      this.menuVisible = !this.menuVisible;
   // })
  }

  /** 打开章评半模态（当前章章末聚合桶，数据加载由公共 FqCommentSheet 自理）。 */
  private openCommentSheet(): void {
    this.commentOpenToken += 1;
    this.commentSheetVisible = true;
  }

  private onCommentSheetClose(): void {
    this.commentSheetVisible = false;
  }

  // ---------------------------------------------------------------------------
  // 段评半模态
  // ---------------------------------------------------------------------------

  private openParaSheet(paraIndex: number): void {
    const layout: FqChapterLayout | null = this.curLayout;
    if (layout === null || paraIndex < 0 || paraIndex >= layout.paragraphs.length) {
      return;
    }
    this.paraSheetParaIndex = paraIndex;
    this.paraLoadGen += 1;
    this.paraSource.setItems([]);
    this.paraCount = 0;
    this.paraHasMore = false;
    this.paraLoading = false;
    this.paraLoadingMore = false;
    this.paraMoreFailed = false;
    this.paraNextOffset = 0;
    this.paraError = '';
    this.paraSheetVisible = true;
    this.loadParaComments(paraIndex, true);
  }

  private onParaSheetClose(): void {
    this.paraSheetVisible = false;
  }

  /** 段评 Sheet 标题：段评 · N。 */
  private paraSheetTitle(): string {
    const layout: FqChapterLayout | null = this.curLayout;
    if (layout === null || this.paraSheetParaIndex < 0
      || this.paraSheetParaIndex >= layout.commentCounts.length) {
      return '段评';
    }
    return `段评 · ${layout.commentCounts[this.paraSheetParaIndex]}`;
  }

  /** 段评 Sheet 高度：屏高 60%（vp），异常回退 400。 */
  private paraSheetHeightVp(): number {
    const displayData: display.Display = display.getDefaultDisplaySync();
    const density: number = displayData.densityPixels > 0 ? displayData.densityPixels : 1;
    const screenHeight: number = appState.screenHeight > 0 ? appState.screenHeight : displayData.height;
    const height: number = Math.round((screenHeight / density) * 0.6);
    return height > 0 ? height : 400;
  }

  /** 所评段落原文（去缩进前缀，截断展示）。 */
  private paraSheetText(): string {
    const layout: FqChapterLayout | null = this.curLayout;
    if (layout === null || this.paraSheetParaIndex < 0
      || this.paraSheetParaIndex >= layout.paragraphs.length) {
      return '';
    }
    return layout.paragraphs[this.paraSheetParaIndex].trim();
  }

  /** 段评一页：refresh 重置拉首页（首开/重试），false 触底续拉（cursor 分页）。 */
  private async loadParaComments(paraIndex: number, refresh: boolean): Promise<void> {
    const layout: FqChapterLayout | null = this.curLayout;
    if (layout === null) {
      return;
    }
    const chapter: FqChapter | undefined = this.chapters[this.chapterIndex];
    if (chapter === undefined || FqLocalBookStore.isLocalBookId(this.bookId)) {
      return;
    }
    // 段评接口按上游段 id（<p idx>）定位：展示序号 → 上游段 id（缓存/旧正文无标记时返回）
    const upstreamIdx: number = paraIndex >= 0 && paraIndex < layout.paraIdx.length
      ? layout.paraIdx[paraIndex] : -1;
    if (upstreamIdx < 0) {
      return;
    }
    if (refresh) {
      if (this.paraLoading) {
        return;
      }
      this.paraLoading = true;
      this.paraError = '';
    } else {
      if (this.paraLoading || this.paraLoadingMore || !this.paraHasMore) {
        return;
      }
      this.paraLoadingMore = true;
      this.paraMoreFailed = false;
    }
    const gen: number = this.paraLoadGen;
    try {
      // 段评接口必传 item_version：旧目录缺 version 时刷新目录按 itemId 找回
      let version: string = chapter.version;
      if (version.length === 0) {
        const refreshed: FqChapter[] =
          await FqBackend.get().directoryChapters(this.bookId, fqKindToTab(this.kind));
        if (gen !== this.paraLoadGen) {
          return;
        }
        for (const item of refreshed) {
          if (item.itemId === chapter.itemId) {
            version = item.version;
            break;
          }
        }
      }
      const cursor: string = refresh ? '' : `${this.paraNextOffset}`;
      const page: FqParagraphCommentPage = await FqBackend.get().paragraphComments(
        this.bookId, chapter.itemId, version, upstreamIdx, 20, cursor);
      if (gen !== this.paraLoadGen) {
        return;
      }
      if (refresh) {
        this.paraSource.setItems(page.comments);
        this.paraCount = page.comments.length;
        this.paraNextOffset = page.nextOffset;
        this.paraHasMore = page.hasMore && page.comments.length > 0;
        this.paraLoading = false;
      } else {
        this.paraSource.appendItems(page.comments);
        this.paraCount = this.paraSource.totalCount();
        const advanced: number = page.nextOffset > this.paraNextOffset
          ? page.nextOffset : this.paraNextOffset + page.comments.length;
        this.paraNextOffset = advanced;
        this.paraHasMore = page.hasMore && page.comments.length > 0;
        this.paraLoadingMore = false;
      }
    } catch (error) {
      if (gen !== this.paraLoadGen) {
        return;
      }
      if (refresh) {
        this.paraError = fqErrorMessage(error);
        this.paraLoading = false;
      } else {
        this.paraLoadingMore = false;
        this.paraMoreFailed = true;
      }
    }
  }

  /** 段评 → 书评模型归一（三种评论统一走 FqCommentTile 公共瓦片）。 */
  private paraToBookComment(comment: FqParagraphComment): FqBookComment {
    return new FqBookComment(
      comment.id,
      comment.text,
      comment.imageUrls,
      0,
      comment.diggCount,
      comment.replyCount,
      0,
      comment.createdAtMs,
      comment.userName,
      comment.userAvatar,
      comment.isAuthor,
    );
  }

  /** 段评回复加载器工厂（group_id=book_id=书 id，对齐 fqapp 段评回复；cursor 游标续拉；本地书不启用）。 */
  private makeParaReplyLoader(): ((commentId: string, cursor: string) => Promise<FqCommentReplyPage>) | undefined {
    if (this.bookId.length === 0 || FqLocalBookStore.isLocalBookId(this.bookId)) {
      return undefined;
    }
    return (commentId: string, cursor: string): Promise<FqCommentReplyPage> =>
      FqBackend.get().commentReplies(commentId, this.bookId, this.bookId, 20, cursor);
  }

  // ---------------------------------------------------------------------------
  // 字体 / 设置
  // ---------------------------------------------------------------------------

  /** 字体就绪探针：区分注册字体与系统默认的宽度（弯引号/省略/半角/全角混排，
   *  各字体步进差异明显；宽度恰与系统一致时无法区分，但此时回落测量=真实
   *  宽度，等待超时亦无害）。 */
  private static readonly FONT_READY_PROBE: string = '“”‘’…—0W8i汉啊吧嗯的';

  /** 字体注册异步生效（实测 ~200-400ms）：未就绪时 measureText/Text 渲染均
   *  静默回落系统字体；若在窗口内排版/翻页会用回落宽度定页界，字体就绪后
   *  重排位置漂移（「切字体跳页」根因之一）。注册后轮询至 fontFamily 可
   *  测量（与系统默认宽度出现差异）再继续，上限 600ms。 */
  private async waitReaderFontUsable(familyName: string): Promise<void> {
    const utils = this.getUIContext().getMeasureUtils();
    const base: number = utils.measureText({
      textContent: ReaderPage.FONT_READY_PROBE, fontSize: 18 });
    const deadline: number = Date.now() + 600;
    while (Date.now() < deadline) {
      const withFam: number = utils.measureText({
        textContent: ReaderPage.FONT_READY_PROBE, fontSize: 18, fontFamily: familyName });
      if (Math.abs(withFam - base) > 0.5) {
        return;
      }
      await new Promise<void>((resolve: (value: void) => void) => setTimeout(resolve, 50));
    }
  }

  /** 阅读字体预热的在途去重入口：转场期预热与 openChapter 共用同一准备过程，
   *  同时调用只发一次注册；完成后复位，后续进章仍可重新准备。 */
  private ensureReaderFont(): Promise<void> {
    if (this.fontPreparePromise === null) {
      this.fontPreparePromise = this.prepareReaderFont().finally((): void => {
        this.fontPreparePromise = null;
      });
    }
    return this.fontPreparePromise;
  }

  /** 阅读字体准备：系统字体拷沙箱副本 + 注册为自定义字体族（幂等，独立于 Reader Kit）。
   *  副本完整性校验（大小与源一致）：拷贝中断/损坏时删除重拷，
   *  避免注册坏文件后渲染静默回退系统字体（书宋回退问题）。 */
  private async prepareReaderFont(): Promise<void> {
    const effIndex: number = this.effFontIndex();
    if (effIndex === 3) {
      await this.prepareCustomReaderFont(this.effCustomFontId());
      return;
    }
    if (effIndex === 4) {
      await this.prepareSystemReaderFont();
      return;
    }
    const option: FqFontOption | undefined = FQ_FONT_OPTIONS[effIndex];
    if (option === undefined) {
      this.readerFontFamily = '';
      return;
    }
    const target: string = `${this.filesDir}/fq_reader2_font_${effIndex}.ttf`;
    try {
      if (!ReaderPage.fontCopyValid(target, option.candidates)) {
        ReaderPage.deleteFileQuietly(target);
        let copied: boolean = false;
        for (const src of option.candidates) {
          if (!ReaderPage.fileExists(src)) {
            continue;
          }
          await fileIo.copyFile(src, target);
          if (ReaderPage.fontCopyValid(target, option.candidates)) {
            copied = true;
            break;
          }
          ReaderPage.deleteFileQuietly(target);
        }
        if (!copied) {
          this.readerFontFamily = '';
          return;
        }
      }
      this.getUIContext().getFont().registerFont({
        familyName: option.name,
        familySrc: `file://${target}`,
      });
      await this.waitReaderFontUsable(option.name);
      this.readerFontFamily = option.name;
    } catch (error) {
      hilog.warn(0x0001, 'ReaderPage', 'prepareReaderFont failed');
      this.readerFontFamily = '';
    }
  }

  /** 自定义字体准备（字体档 3，字体 id 可来自全局或自定义主题）：注册 Download/包名/fonts/
   *  下选中字体文件；文件缺失/目录不可用时清空字体族（渲染回退系统字体，同书宋缺失行为）。 */
  private async prepareCustomReaderFont(fontId: string): Promise<void> {
    const font: FqCustomReaderFont | null = FqReaderStore.fontById(fontId);
    if (font === null) {
      this.readerFontFamily = '';
      return;
    }
    let path: string = '';
    try {
      const dir: string = await fqEnsureDownloadSubdir(getContext(this), 'fonts');
      path = `${dir}/${font.fileName}`;
    } catch (error) {
      this.readerFontFamily = '';
      return;
    }
    if (!ReaderPage.fileExists(path)) {
      hilog.warn(0x0001, 'ReaderPage', 'custom font file missing: %{public}s', font.fileName);
      this.readerFontFamily = '';
      return;
    }
    const familyName: string = `fqc_${font.id}`;
    this.getUIContext().getFont().registerFont({
      familyName: familyName,
      familySrc: `file://${path}`,
    });
    await this.waitReaderFontUsable(familyName);
    this.readerFontFamily = familyName;
  }

  /** 系统字体档准备（档 4）：字体服务枚举定位族名对应字体文件，拷沙箱副本后注册
   *  （对齐档 1/2 拷贝注册模式，绕开 font_config 未收录字体如汉仪旗黑）；
   *  无文件（不可读的主题字体/仅配置名）时回退直引族名。 */
  private async prepareSystemReaderFont(): Promise<void> {
    const family: string = this.effSystemFontFamily();
    if (family.length === 0) {
      this.readerFontFamily = '';
      return;
    }
    const src: string = await fqSystemFontPathOfAsync(family);
    if (src.length === 0) {
      this.readerFontFamily = family;
      return;
    }
    const dot: number = src.lastIndexOf('.');
    const ext: string = dot >= 0 ? src.substring(dot) : '.ttf';
    const safeName: string = family.replace(/\//g, '_');
    const target: string = `${this.filesDir}/fq_sysfont_${safeName}${ext}`;
    this.cleanupStaleSysFontCopies(target);
    try {
      if (!ReaderPage.fontCopyValid(target, [src])) {
        ReaderPage.deleteFileQuietly(target);
        await fileIo.copyFile(src, target);
        if (!ReaderPage.fontCopyValid(target, [src])) {
          ReaderPage.deleteFileQuietly(target);
          this.readerFontFamily = family;
          return;
        }
      }
      const familyName: string = `fqsys_${family}`;
      this.getUIContext().getFont().registerFont({
        familyName: familyName,
        familySrc: `file://${target}`,
      });
      await this.waitReaderFontUsable(familyName);
      this.readerFontFamily = familyName;
    } catch (error) {
      hilog.warn(0x0001, 'ReaderPage', 'prepareSystemReaderFont failed');
      this.readerFontFamily = family;
    }
  }

  /** 清理旧系统字体沙箱副本（当前目标除外），避免切换字体后残留大文件。 */
  private cleanupStaleSysFontCopies(keep: string): void {
    try {
      const names: string[] = fileIo.listFileSync(this.filesDir);
      for (const name of names) {
        if (name.indexOf('fq_sysfont_') !== 0) {
          continue;
        }
        const path: string = `${this.filesDir}/${name}`;
        if (path !== keep) {
          ReaderPage.deleteFileQuietly(path);
        }
      }
    } catch (error) {
      // 目录读取失败忽略
    }
  }

  /** 从选择器 URI 提取文件名（末段，去查询参数；百分号编码解码，坏编码回退原串）。 */
  private static fileNameFromUri(uri: string): string {
    const noQuery: string = uri.split('?')[0];
    const segments: string[] = noQuery.split('/');
    const raw: string = segments.length > 0 ? segments[segments.length - 1] : '';
    try {
      return decodeURIComponent(raw);
    } catch (error) {
      return raw;
    }
  }

  /** 字体行「添加」：文档选择器选 ttf/otf/ttc → 拷入 Download/包名/fonts/ → 新增条目并选中。 */
  private async pickCustomFont(): Promise<void> {
    const context: common.Context = getContext(this);
    const docPicker: picker.DocumentViewPicker = new picker.DocumentViewPicker(context);
    let uris: string[] = [];
    try {
      uris = await docPicker.select({
        maxSelectNumber: 1,
        fileSuffixFilters: ['ttf', 'otf', 'ttc'],
      });
    } catch (error) {
      return;
    }
    if (uris.length === 0) {
      return;
    }
    const fileName: string = ReaderPage.fileNameFromUri(uris[0]).replace(/[\\/:*?"<>|]/g, ' ').trim();
    if (fileName.length === 0) {
      promptAction.showToast({ message: '导入字体失败' });
      return;
    }
    let dst: string = '';
    try {
      const dir: string = await fqEnsureDownloadSubdir(context, 'fonts');
      dst = `${dir}/${fileName}`;
      if (ReaderPage.fileExists(dst)) {
        ReaderPage.deleteFileQuietly(dst);
      }
      await fileIo.copyFile(new fileUri.FileUri(uris[0]).path, dst);
    } catch (error) {
      hilog.warn(0x0001, 'ReaderPage', 'copy custom font failed: %{public}s', fileName);
      promptAction.showToast({ message: '导入字体失败' });
      return;
    }
    const name: string = fileName.replace(/\.(ttf|otf|ttc)$/i, '');
    const entry: FqCustomReaderFont | null = FqReaderStore.addCustomFont(name, fileName);
    if (entry === null) {
      promptAction.showToast({ message: '导入字体失败' });
      return;
    }
    this.customFonts = FqReaderStore.getSettings().customFonts;
    fqReaderSettingsBus.customFonts = this.customFonts;
    hilog.info(0x0001, 'ReaderPage', 'custom font imported: %{public}s', fileName);
    await this.selectCustomFont(entry.id);
  }

  /** 选中自定义字体（字体档 3）：注册字体后保位重排。 */
  private async selectCustomFont(id: string): Promise<void> {
    if (this.fontIndex === 3 && this.customFontId === id) {
      return;
    }
    this.customFontId = id;
    this.fontIndex = 3;
    FqReaderStore.selectCustomFont(id);
    await this.prepareReaderFont();
    this.applySettingChange(true);
    fqReaderSettingsBus.fontIndex = this.fontIndex;
    fqReaderSettingsBus.customFontId = this.customFontId;
  }

  /** 选择系统字体（字体档 4）：系统已装载直接引用，保位重排。 */
  private async selectSystemFont(family: string): Promise<void> {
    const clean: string = family.trim();
    if (clean.length === 0 || (this.fontIndex === 4 && this.systemFontFamily === clean)) {
      return;
    }
    this.systemFontFamily = clean;
    this.fontIndex = 4;
    FqReaderStore.selectSystemFont(clean);
    await this.prepareReaderFont();
    this.applySettingChange(true);
    fqReaderSettingsBus.fontIndex = this.fontIndex;
    fqReaderSettingsBus.systemFontFamily = this.systemFontFamily;
  }

  /** 长按自定义字体：确认后删除字体文件与条目（删除当前使用项时回退系统字体）。 */
  private confirmRemoveCustomFont(id: string): void {
    const font: FqCustomReaderFont | null = FqReaderStore.fontById(id);
    const name: string = font !== null ? font.name : '该字体';
    DialogManager.ShowConfirm('删除自定义字体', `将删除「${name}」字体文件与条目，删除后不可恢复`,
      '删除', (): void => {
        void this.performRemoveCustomFont(id);
      });
  }

  /** 自定义字体删除执行：删 Download 文件与条目；正使用时回退系统字体并保位重排。 */
  private async performRemoveCustomFont(id: string): Promise<void> {
    const font: FqCustomReaderFont | null = FqReaderStore.fontById(id);
    if (font !== null) {
      try {
        const dir: string = await fqEnsureDownloadSubdir(getContext(this), 'fonts');
        ReaderPage.deleteFileQuietly(`${dir}/${font.fileName}`);
      } catch (error) {
        // 目录不可用仅跳过文件删除
      }
    }
    const wasActive: boolean = this.fontIndex === 3 && this.customFontId === id;
    if (!FqReaderStore.removeCustomFont(id)) {
      return;
    }
    this.customFonts = FqReaderStore.getSettings().customFonts;
    this.customFontId = FqReaderStore.getSettings().customFontId;
    fqReaderSettingsBus.customFonts = this.customFonts;
    fqReaderSettingsBus.customFontId = this.customFontId;
    if (wasActive) {
      this.customFontId = '';
      this.fontIndex = 0;
      await this.prepareReaderFont();
      this.applySettingChange(true);
      fqReaderSettingsBus.fontIndex = this.fontIndex;
    }
  }

  private static fileExists(path: string): boolean {
    try {
      return fileIo.accessSync(path);
    } catch (error) {
      return false;
    }
  }

  /** 沙箱副本完整性：存在且大小与任一候选源一致。 */
  private static fontCopyValid(target: string, candidates: string[]): boolean {
    if (!ReaderPage.fileExists(target)) {
      return false;
    }
    const targetSize: number = ReaderPage.fileSizeQuietly(target);
    if (targetSize <= 0) {
      return false;
    }
    for (const src of candidates) {
      if (ReaderPage.fileSizeQuietly(src) === targetSize) {
        return true;
      }
    }
    return false;
  }

  private static fileSizeQuietly(path: string): number {
    try {
      return fileIo.statSync(path).size;
    } catch (error) {
      return -1;
    }
  }

  private static deleteFileQuietly(path: string): void {
    try {
      fileIo.unlinkSync(path);
    } catch (error) {
      // 目标不存在时忽略
    }
  }

  /** 弹窗宿主在 Index：镜像设置值到 fqReaderSettingsBus 并注册变更处理器（弹窗内容实时刷新）。 */
  private attachSettingsBus(): void {
    fqReaderSettingsBus.fontSize = this.fontSize;
    fqReaderSettingsBus.lineHeight = this.lineHeight;
    fqReaderSettingsBus.themeIndex = this.themeIndex;
    fqReaderSettingsBus.flipIndex = this.flipIndex;
    fqReaderSettingsBus.fontIndex = this.fontIndex;
    fqReaderSettingsBus.showParagraphComment = this.showParagraphComment;
    fqReaderSettingsBus.autoPageTurn = this.autoPageTurn;
    fqReaderSettingsBus.autoPageTurnSeconds = this.autoPageTurnSeconds;
    fqReaderSettingsBus.paragraphCommentColor = this.paragraphCommentColor;
    fqReaderSettingsBus.paragraphCommentStyle = this.paragraphCommentStyle;
    fqReaderSettingsBus.dialogueHighlightColor = this.dialogueHighlightColor;
    fqReaderSettingsBus.dialogueBgOn = this.dialogueBgOn;
    fqReaderSettingsBus.dialogueUnderlineOn = this.dialogueUnderlineOn;
    fqReaderSettingsBus.dialogueFontColorOn = this.dialogueFontColorOn;
    fqReaderSettingsBus.dialogueUnderlineStyle = this.dialogueUnderlineStyle;
    fqReaderSettingsBus.customThemes = this.customThemes;
    fqReaderSettingsBus.customThemeId = this.customThemeId;
    fqReaderSettingsBus.customFonts = this.customFonts;
    fqReaderSettingsBus.customFontId = this.customFontId;
    fqReaderSettingsBus.systemFontFamily = this.systemFontFamily;
    fqReaderSettingsBus.headerOffsetVp = this.headerOffsetVp;
    fqReaderSettingsBus.footerOffsetVp = this.footerOffsetVp;
    fqReaderSettingsBus.sideAvoidVp = this.sideAvoidVp;
    fqReaderSettingsBus.handler = {
      changeFontSize: (delta: number): void => {
        this.changeFontSize(delta);
        fqReaderSettingsBus.fontSize = this.fontSize;
      },
      changeLineHeight: (delta: number): void => {
        this.changeLineHeight(delta);
        fqReaderSettingsBus.lineHeight = this.lineHeight;
      },
      changeTheme: (index: number): void => {
        this.changeThemePreset(index);
      },
      changeFont: (index: number): void => {
        this.changeFont(index);
        fqReaderSettingsBus.fontIndex = this.fontIndex;
      },
      changeFlip: (index: number): void => {
        this.changeFlip(index);
        fqReaderSettingsBus.flipIndex = this.flipIndex;
      },
      changeColumnMode: (mode: number): void => {
        this.changeColumnMode(mode);
        fqReaderSettingsBus.columnMode = this.columnMode;
      },
      changeShowParagraphComment: (on: boolean): void => {
        this.changeShowParagraphComment(on);
        fqReaderSettingsBus.showParagraphComment = this.showParagraphComment;
      },
      changeAutoPageTurn: (on: boolean): void => {
        this.changeAutoPageTurn(on);
        fqReaderSettingsBus.autoPageTurn = this.autoPageTurn;
      },
      changeAutoPageTurnSeconds: (seconds: number): void => {
        this.changeAutoPageTurnSeconds(seconds);
        fqReaderSettingsBus.autoPageTurnSeconds = this.autoPageTurnSeconds;
      },
      changeParagraphCommentColor: (color: string): void => {
        this.changeParagraphCommentColor(color);
        fqReaderSettingsBus.paragraphCommentColor = this.paragraphCommentColor;
      },
      changeParagraphCommentStyle: (style: number): void => {
        this.changeParagraphCommentStyle(style);
        fqReaderSettingsBus.paragraphCommentStyle = this.paragraphCommentStyle;
      },
      changeDialogueHighlightColor: (color: string): void => {
        this.changeDialogueHighlightColor(color);
        fqReaderSettingsBus.dialogueHighlightColor = this.dialogueHighlightColor;
      },
      changeDialogueForms: (bgOn: boolean, underlineOn: boolean, fontColorOn: boolean): void => {
        this.changeDialogueForms(bgOn, underlineOn, fontColorOn);
        fqReaderSettingsBus.dialogueBgOn = this.dialogueBgOn;
        fqReaderSettingsBus.dialogueUnderlineOn = this.dialogueUnderlineOn;
        fqReaderSettingsBus.dialogueFontColorOn = this.dialogueFontColorOn;
      },
      changeDialogueUnderlineStyle: (style: number): void => {
        this.changeDialogueUnderlineStyle(style);
        fqReaderSettingsBus.dialogueUnderlineStyle = this.dialogueUnderlineStyle;
      },
      changePageLayoutOffsets: (headerOffsetVp: number, footerOffsetVp: number,
        sideAvoidVp: number): void => {
        this.changePageLayoutOffsets(headerOffsetVp, footerOffsetVp, sideAvoidVp);
        fqReaderSettingsBus.headerOffsetVp = this.headerOffsetVp;
        fqReaderSettingsBus.footerOffsetVp = this.footerOffsetVp;
        fqReaderSettingsBus.sideAvoidVp = this.sideAvoidVp;
      },
      pickCustomTheme: (): void => {
        this.addCustomTheme();
      },
      selectCustomTheme: (id: string): void => {
        this.selectCustomTheme(id);
      },
      editCustomTheme: (id: string): void => {
        this.openCustomThemeEditor(id);
      },
      pickCustomFont: (): void => {
        void this.pickCustomFont();
      },
      selectCustomFont: (id: string): void => {
        void this.selectCustomFont(id);
      },
      selectSystemFont: (family: string): void => {
        void this.selectSystemFont(family);
      },
      removeCustomFont: (id: string): void => {
        this.confirmRemoveCustomFont(id);
      },
    };
  }

  /** 切换预设主题（-1 跟随 / 0 纸白 / 1 米黄 / 2 青绿 / 3 夜间）：生效排版参数变化时保位重排。 */
  private changeThemePreset(index: number): void {
    if (index < -1 || index > 3 || index === this.themeIndex) {
      return;
    }
    void this.applyThemeSelection((): void => {
      this.themeIndex = index;
      this.readerColorMode = this.initialReaderMode();
    });
  }

  /** 选中自定义主题（主题档 4，持久化选中 id）：生效排版参数变化时保位重排。 */
  private selectCustomTheme(id: string): void {
    if (this.themeIndex === 4 && this.customThemeId === id) {
      return;
    }
    void this.applyThemeSelection((): void => {
      this.customThemeId = id;
      this.themeIndex = 4;
      FqReaderStore.selectCustomTheme(id);
      this.readerColorMode = this.initialReaderMode();
    });
  }

  /** 主题切换统一收口：先记生效排版参数基线 → 应用变更 → 字体档/自定义字体变化重备字体、参数变化保位重排。 */
  private async applyThemeSelection(mutate: () => void): Promise<void> {
    const beforeFontKey: string = `${this.effFontIndex()}_${this.effCustomFontId()}_${this.effSystemFontFamily()}`;
    const beforeMetricsKey: string = `${this.effFontSize()}_${this.effLineHeight()}_${this.effSideAvoidVp()}`;
    mutate();
    const fontChanged: boolean =
      `${this.effFontIndex()}_${this.effCustomFontId()}_${this.effSystemFontFamily()}` !== beforeFontKey;
    if (fontChanged) {
      await this.prepareReaderFont();
    }
    this.applySettingChange(fontChanged
      || `${this.effFontSize()}_${this.effLineHeight()}_${this.effSideAvoidVp()}` !== beforeMetricsKey);
    fqReaderSettingsBus.themeIndex = this.themeIndex;
    fqReaderSettingsBus.customThemeId = this.customThemeId;
    FqReaderStore.saveReaderAppearanceMode(this.readerColorMode);
  }

  /**
   * 从 store 同步自定义主题列表（阅读主题管理页新建/编辑/删除后）：
   * store 数组被整体替换即视为有变更；当前生效主题参数/背景变化时保位重排。
   */
  private async syncCustomThemesFromStore(): Promise<void> {
    const settings = FqReaderStore.getSettings();
    if (this.customThemes === settings.customThemes
      && this.customThemeId === settings.customThemeId
      && this.themeIndex === settings.themeIndex) {
      return;
    }
    const hadActive: boolean = this.activeCustomTheme() !== null;
    const beforeBg: string = this.customBgPathOf();
    const beforeBgColor: string = this.pageBg();
    const beforeFontColor: string = this.effFontColor();
    const beforeFontKey: string =
      `${this.effFontIndex()}_${this.effCustomFontId()}_${this.effSystemFontFamily()}`;
    const beforeMetricsKey: string = `${this.effFontSize()}_${this.effLineHeight()}_${this.effSideAvoidVp()}`;
    const prevThemeIndex: number = this.themeIndex;
    this.customThemes = settings.customThemes;
    this.customThemeId = settings.customThemeId;
    this.themeIndex = settings.themeIndex;
    if (prevThemeIndex !== this.themeIndex) {
      this.readerColorMode = this.initialReaderMode();
      FqReaderStore.saveReaderAppearanceMode(this.readerColorMode);
    }
    fqReaderSettingsBus.customThemes = this.customThemes;
    fqReaderSettingsBus.customThemeId = this.customThemeId;
    fqReaderSettingsBus.themeIndex = this.themeIndex;
    if (!hadActive) {
      return;
    }
    if (this.activeCustomTheme() === null) {
      // 当前主题已被删除：store 已回退跟随系统，按普通设置变更刷新
      this.applySettingChange(true);
      return;
    }
    const fontChanged: boolean =
      `${this.effFontIndex()}_${this.effCustomFontId()}_${this.effSystemFontFamily()}` !== beforeFontKey;
    if (fontChanged) {
      await this.prepareReaderFont();
    }
    this.applySettingChange(fontChanged
      || `${this.effFontSize()}_${this.effLineHeight()}_${this.effSideAvoidVp()}` !== beforeMetricsKey
      || this.customBgPathOf() !== beforeBg
      || this.pageBg() !== beforeBgColor
      || this.effFontColor() !== beforeFontColor);
  }

  /** 新建自定义主题：打开编辑弹窗新建模式（图片位点击选图，保存经回调流）。 */
  private addCustomTheme(): void {
    DialogManager.ShowReaderThemeEditor(null,
      (draft: FqCustomReaderTheme): void => {
        void this.saveCustomThemeDraft(draft);
      },
      (_editId: string): void => {
      },
      (_editId: string, _name: string): void => {
      });
  }

  /** 打开自定义主题编辑弹窗（双模式参数；保存/删除经回调流）。 */
  private openCustomThemeEditor(id: string): void {
    let editing: FqCustomReaderTheme | null = null;
    for (const item of this.customThemes) {
      if (item.id === id) {
        editing = item;
        break;
      }
    }
    if (editing === null) {
      return;
    }
    DialogManager.ShowReaderThemeEditor(editing,
      (draft: FqCustomReaderTheme): void => {
        void this.saveCustomThemeDraft(draft);
      },
      (editId: string): void => {
        this.confirmRemoveCustomTheme(editId);
      },
      (editId: string, name: string): void => {
        this.liveThemeName(editId, name);
      });
  }

  /** 由编辑弹窗静态值组装双模式草稿（保存/实时写回共用）。 */
  private buildEditorDraft(): FqCustomReaderTheme {
    const draft: FqCustomReaderTheme = new FqCustomReaderTheme();
    draft.name = DialogManager.readerThemeName;
    draft.lightBgPath = DialogManager.readerThemeLightBg;
    draft.lightBgColor = DialogManager.readerThemeLightBgColor;
    draft.lightFontColor = DialogManager.readerThemeLightFontColor;
    draft.lightFontSize = DialogManager.readerThemeLightFontSize;
    draft.lightFontIndex = DialogManager.readerThemeLightFontIndex;
    draft.lightCustomFontId = DialogManager.readerThemeLightCustomFontId;
    draft.lightSystemFontFamily = DialogManager.readerThemeLightSystemFontFamily;
    draft.lightLineHeight = DialogManager.readerThemeLightLineHeight;
    draft.darkBgPath = DialogManager.readerThemeDarkBg;
    draft.darkBgColor = DialogManager.readerThemeDarkBgColor;
    draft.darkFontColor = DialogManager.readerThemeDarkFontColor;
    draft.darkFontSize = DialogManager.readerThemeDarkFontSize;
    draft.darkFontIndex = DialogManager.readerThemeDarkFontIndex;
    draft.darkCustomFontId = DialogManager.readerThemeDarkCustomFontId;
    draft.darkSystemFontFamily = DialogManager.readerThemeDarkSystemFontFamily;
    draft.darkLineHeight = DialogManager.readerThemeDarkLineHeight;
    draft.lightHeaderOffsetOn = DialogManager.readerThemeLightHeaderOffsetOn;
    draft.lightHeaderOffset = DialogManager.readerThemeLightHeaderOffset;
    draft.lightFooterOffsetOn = DialogManager.readerThemeLightFooterOffsetOn;
    draft.lightFooterOffset = DialogManager.readerThemeLightFooterOffset;
    draft.lightSideAvoidOn = DialogManager.readerThemeLightSideAvoidOn;
    draft.lightSideAvoid = DialogManager.readerThemeLightSideAvoid;
    draft.darkHeaderOffsetOn = DialogManager.readerThemeDarkHeaderOffsetOn;
    draft.darkHeaderOffset = DialogManager.readerThemeDarkHeaderOffset;
    draft.darkFooterOffsetOn = DialogManager.readerThemeDarkFooterOffsetOn;
    draft.darkFooterOffset = DialogManager.readerThemeDarkFooterOffset;
    draft.darkSideAvoidOn = DialogManager.readerThemeDarkSideAvoidOn;
    draft.darkSideAvoid = DialogManager.readerThemeDarkSideAvoid;
    draft.lightDialogue = DialogManager.readerThemeLightDialogue.clone();
    draft.darkDialogue = DialogManager.readerThemeDarkDialogue.clone();
    return draft;
  }

  /** 编辑中名称实时写回：设置弹窗主题行标签即时跟随（背景图路径保持条目现值，
   *  编辑中未保存的新导入不落盘，其余参数随输入即刻生效）。 */
  private liveThemeName(id: string, name: string): void {
    const trimmed: string = name.trim();
    if (trimmed.length === 0) {
      return;
    }
    const draft: FqCustomReaderTheme = this.buildEditorDraft();
    draft.id = id;
    draft.name = trimmed;
    if (!FqReaderStore.updateCustomThemeParams(id, draft)) {
      return;
    }
    this.customThemes = FqReaderStore.getSettings().customThemes;
    fqReaderSettingsBus.customThemes = this.customThemes;
  }

  /** 保存自定义主题编辑草稿：新建追加并选中新主题 / 编辑原位替换（被换下的旧图回收）；
   *  当前生效主题排版参数变化时保位重排。 */
  private async saveCustomThemeDraft(draft: FqCustomReaderTheme): Promise<void> {
    if (draft.lightBgPath.length === 0 && draft.darkBgPath.length === 0
      && draft.lightBgColor.length === 0 && draft.darkBgColor.length === 0) {
      promptAction.showToast({ message: '请至少选择一张背景图或一个背景色', duration: 2000 });
      return;
    }
    if (draft.id.length === 0) {
      const created: FqCustomReaderTheme | null = FqReaderStore.createCustomTheme(draft);
      if (created === null) {
        promptAction.showToast({ message: '主题保存失败，请重试', duration: 2000 });
        return;
      }
      DialogManager.SettleReaderThemeBgImports();
      this.customThemes = FqReaderStore.getSettings().customThemes;
      fqReaderSettingsBus.customThemes = this.customThemes;
      this.selectCustomTheme(created.id);
      return;
    }
    const active: boolean = this.themeIndex === 4 && this.customThemeId === draft.id;
    const beforeFontKey: string = `${this.effFontIndex()}_${this.effCustomFontId()}_${this.effSystemFontFamily()}`;
    const beforeMetricsKey: string = `${this.effFontSize()}_${this.effLineHeight()}_${this.effSideAvoidVp()}`;
    let replacedLight: string = '';
    let replacedDark: string = '';
    for (const item of this.customThemes) {
      if (item.id === draft.id) {
        replacedLight = item.lightBgPath !== draft.lightBgPath ? item.lightBgPath : '';
        replacedDark = item.darkBgPath !== draft.darkBgPath ? item.darkBgPath : '';
        break;
      }
    }
    if (!FqReaderStore.updateCustomTheme(draft.id, draft)) {
      return;
    }
    DialogManager.SettleReaderThemeBgImports();
    if (replacedLight.length > 0) {
      try {
        fileIo.unlinkSync(replacedLight);
      } catch (unlinkError) {
        // 文件可能已被清理
      }
    }
    if (replacedDark.length > 0) {
      try {
        fileIo.unlinkSync(replacedDark);
      } catch (unlinkError) {
        // 文件可能已被清理
      }
    }
    this.customThemes = FqReaderStore.getSettings().customThemes;
    fqReaderSettingsBus.customThemes = this.customThemes;
    if (!active) {
      return;
    }
    const fontChanged: boolean =
      `${this.effFontIndex()}_${this.effCustomFontId()}_${this.effSystemFontFamily()}` !== beforeFontKey;
    if (fontChanged) {
      await this.prepareReaderFont();
    }
    this.applySettingChange(fontChanged
      || `${this.effFontSize()}_${this.effLineHeight()}_${this.effSideAvoidVp()}` !== beforeMetricsKey);
  }

  /** 删除自定义主题：确认弹窗 → 删条目与背景图 → 删除的是当前主题时回退跟随系统并保位重排。 */
  private confirmRemoveCustomTheme(id: string): void {
    DialogManager.ShowConfirm('删除自定义主题', '将删除该主题及其背景图，删除后不可恢复', '删除', (): void => {
      const wasActive: boolean = this.themeIndex === 4 && this.customThemeId === id;
      if (!FqReaderStore.removeCustomTheme(id)) {
        return;
      }
      this.customThemes = FqReaderStore.getSettings().customThemes;
      fqReaderSettingsBus.customThemes = this.customThemes;
      fqReaderSettingsBus.customThemeId = FqReaderStore.getSettings().customThemeId;
      if (wasActive) {
        void this.applyThemeSelection((): void => {
          this.customThemeId = '';
          this.themeIndex = -1;
          this.readerColorMode = this.initialReaderMode();
        });
      }
    });
  }

  /** 切换翻页方式：0 仿真 / 1 横滑 / 2 上下滚动（进出上下滚动时迁移阅读位置）。 */
  private changeFlip(index: number): void {
    if (index === this.flipIndex || index < 0 || index > 2) {
      return;
    }
    const prevMode: number = this.flipIndex;
    this.flipIndex = index;
    this.applySettingChange(false);
    if (index === 2) {
      // 仿真/横滑 → 上下：当前章段落入源并定位
      this.buildVertical(this.verticalStartPara(''));
    } else if (prevMode === 2) {
      // 上下 → 仿真/横滑：当前章/页已由滚动回调同步，还原邻章预载分页态
      this.shownPageOffset = this.pageIndex;
      // 双页：滚动期几何恒单栏，目标栏数不一致时保位重排（单栏用户保持原路径不变）
      if (this.resolvePagedColumns() !== this.cachedMetrics.columns) {
        this.relayoutKeepPosition();
        return;
      }
      this.preloadNeighbors(this.loadToken);
    }
  }

  /** 切换双页栏布局（0 自动 / 1 单栏 / 2 双栏）：分页模式栏数实际变化才保位重排；
   *  上下滚动不渲染栏不重排，回分页时经 changeFlip 比对校正。 */
  /** 眉页/眉脚偏移与左右避让（全局默认值）：持久化并更新本地状态；左右避让变化触发保位重排。 */
  private changePageLayoutOffsets(headerOffsetVp: number, footerOffsetVp: number,
    sideAvoidVp: number): void {
    FqReaderStore.savePageLayoutOffsets(headerOffsetVp, footerOffsetVp, sideAvoidVp);
    const saved = FqReaderStore.getSettings();
    const sideChanged: boolean = saved.sideAvoidVp !== this.sideAvoidVp;
    this.headerOffsetVp = saved.headerOffsetVp;
    this.footerOffsetVp = saved.footerOffsetVp;
    this.sideAvoidVp = saved.sideAvoidVp;
    if (!sideChanged) {
      return;
    }
    if (this.curLayout !== null) {
      this.relayoutKeepPosition();
    } else {
      this.cachedMetrics = this.buildMetrics();
    }
  }

  private changeColumnMode(mode: number): void {
    if (mode === this.columnMode || mode < 0 || mode > 2) {
      return;
    }
    this.columnMode = mode;
    FqReaderStore.saveColumnMode(mode);
    if (this.flipIndex !== 2 && this.resolvePagedColumns() !== this.cachedMetrics.columns) {
      this.relayoutKeepPosition();
    }
  }

  private changeFontSize(delta: number): void {
    const next: number = Math.min(32, Math.max(12, this.fontSize + delta));
    if (next === this.fontSize) {
      return;
    }
    this.fontSize = next;
    hilog.info(0x0001, 'FqReader2', 'fontSize %{public}s -> %{public}d', `${delta}`, next);
    this.applySettingChange(true);
  }

  private changeLineHeight(delta: number): void {
    const next: number = Math.round((this.lineHeight + delta) * 10) / 10;
    if (next === this.lineHeight || next < 1.2 || next > 2.6) {
      return;
    }
    this.lineHeight = next;
    this.applySettingChange(true);
  }

  /** 切换字体档位：先备好新字体沙箱副本并注册，再保位重排。 */
  private async changeFont(index: number): Promise<void> {
    if (index === this.fontIndex || index < 0 || index >= FQ_FONT_OPTIONS.length) {
      return;
    }
    this.fontIndex = index;
    await this.prepareReaderFont();
    this.applySettingChange(true);
  }

  /** 段评显示开关：关闭后气泡不参与分页（保位重排），开启用布局缓存计数恢复。 */
  private changeShowParagraphComment(on: boolean): void {
    if (on === this.showParagraphComment) {
      return;
    }
    this.showParagraphComment = on;
    this.applySettingChange(true);
  }

  /** 段评气泡颜色（空 = 跟随主题默认）：纯视觉设置不重排，非法值由 store 规范化回退默认。 */
  private changeParagraphCommentColor(color: string): void {
    FqReaderStore.saveParagraphCommentColor(color);
    this.paragraphCommentColor = FqReaderStore.getSettings().paragraphCommentColor;
  }

  /** 段评气泡样式（0 圆角 / 1 方形 / 2 圆形 / 3 胶囊）：纯视觉不重排，非法值由 store 钳制。 */
  private changeParagraphCommentStyle(style: number): void {
    FqReaderStore.saveParagraphCommentStyle(style);
    this.paragraphCommentStyle = FqReaderStore.getSettings().paragraphCommentStyle;
  }

  /** 对话高亮选色（空 = 关闭）：纯视觉设置不重排，非法值由 store 规范化回退关闭。 */
  private changeDialogueHighlightColor(color: string): void {
    FqReaderStore.saveDialogueHighlightColor(color);
    this.dialogueHighlightColor = FqReaderStore.getSettings().dialogueHighlightColor;
  }

  /** 对话高亮形式切换（底色/下划线/字色三开关组合，全关 = 关闭）：纯视觉不重排。 */
  private changeDialogueForms(bgOn: boolean, underlineOn: boolean, fontColorOn: boolean): void {
    FqReaderStore.saveDialogueForms(bgOn, underlineOn, fontColorOn);
    const settings: FqReaderSettings = FqReaderStore.getSettings();
    this.dialogueBgOn = settings.dialogueBgOn;
    this.dialogueUnderlineOn = settings.dialogueUnderlineOn;
    this.dialogueFontColorOn = settings.dialogueFontColorOn;
  }

  /** 对话高亮下划线线型切换（0-4）：纯视觉不重排，非法值由 store 钳制。 */
  private changeDialogueUnderlineStyle(style: number): void {
    FqReaderStore.saveDialogueUnderlineStyle(style);
    this.dialogueUnderlineStyle = FqReaderStore.getSettings().dialogueUnderlineStyle;
  }

  /** 高亮形式是否有任一开启（全关 = 关闭高亮）。 */
  private dialogueFormsOn(): boolean {
    return this.dialogueBgOn || this.dialogueUnderlineOn || this.dialogueFontColorOn;
  }

  private applySettingChange(needRelayout: boolean): void {
    this.syncReaderColorMode();
    FqReaderStore.saveSettings(this.fontSize, this.lineHeight, this.themeIndex, this.flipIndex,
      this.fontIndex, this.showParagraphComment);
    if (needRelayout) {
      this.relayoutKeepPosition();
    }
  }

  // ---------------------------------------------------------------------------
  // 加载
  // ---------------------------------------------------------------------------

  /** 听书→阅读同步：待消费的听书记录（openChapter 布局后按 cueText 定位段落）。 */
  private pendingListenResume: FqListenRecord | null = null;

  /**
   * 听书→阅读进度同步：未指定起始章且听书记录比阅读进度新时，改从听书章节续读。
   * 章节 itemId 不在本书目录（听书 tab 来源、章节体系不同）则不强行对位。
   */
  private syncListenResume(index: number, domPos: string): FqReaderResumePos {
    if (this.startChapterIndex >= 0) {
      return new FqReaderResumePos(index, domPos);
    }
    const record: FqListenRecord | null = FqAudioHistory.get(this.bookId);
    if (record === null || record.updatedAt <= 0) {
      return new FqReaderResumePos(index, domPos);
    }
    const progress: FqReaderProgress = FqReaderStore.getProgress(this.bookId);
    if (record.updatedAt <= progress.updatedAt) {
      return new FqReaderResumePos(index, domPos);
    }
    let target: number = -1;
    if (record.chapterItemId.length > 0) {
      for (let i: number = 0; i < this.chapters.length; i++) {
        if (this.chapters[i].itemId === record.chapterItemId) {
          target = i;
          break;
        }
      }
      if (target < 0) {
        return new FqReaderResumePos(index, domPos);
      }
    } else if (record.chapterIndex >= 0 && record.chapterIndex < this.chapters.length) {
      target = record.chapterIndex;
    }
    if (target < 0) {
      return new FqReaderResumePos(index, domPos);
    }
    this.pendingListenResume = record;
    hilog.info(0x0001, 'ReaderPage', `listen resume: book=${this.bookId} chapter=${target}`);
    return new FqReaderResumePos(target, target === index ? domPos : '');
  }

  /** 听书续读章内定位：cueText 片段匹配正文段落 → 'p2:段:0'；未命中回退原 domPos。 */
  private resolveListenDomPos(chapter: FqChapter, paragraphs: string[], domPos: string): string {
    const record: FqListenRecord | null = this.pendingListenResume;
    if (record === null) {
      return domPos;
    }
    this.pendingListenResume = null;
    if (record.chapterItemId.length > 0 && record.chapterItemId !== chapter.itemId) {
      return domPos;
    }
    const cue: string = record.cueText.trim();
    if (cue.length < 4) {
      return domPos;
    }
    for (let i: number = 0; i < paragraphs.length; i++) {
      if (paragraphs[i].indexOf(cue) >= 0) {
        return `p2:${i}:0`;
      }
    }
    const head: string = cue.length > 12 ? cue.substring(0, 12) : cue;
    for (let i: number = 0; i < paragraphs.length; i++) {
      if (paragraphs[i].indexOf(head) >= 0) {
        return `p2:${i}:0`;
      }
    }
    return domPos;
  }

  private async load(): Promise<void> {
    if (this.bookId.length === 0) {
      this.errorMsg = '无效的作品';
      this.loadingState = false;
      return;
    }
    const token: number = ++this.loadToken;
    this.loadingState = true;
    this.errorMsg = '';
    this.readChapters = FqReaderStore.getReadChapters(this.bookId);
    try {
      // 只读来源（书旗）：目录由来源页预载注入，不请求番茄后端；
      // 目录写入章节缓存（章节缓存页展示/离线续读兜底，shuqi: 前缀键隔离）
      if (this.readOnly) {
        if (this.chapters.length === 0 && fqIsShuqiBookId(this.bookId)) {
          // 书旗直达（「点击书籍直接进入阅读」等未预载目录的入口）：自拉目录后照常续读
          await FqBackend.get().start(getContext(this));
          const toc: FqShuqiToc =
            await FqBackend.get().shuqiToc(fqShuqiRawBookId(this.bookId));
          if (token !== this.loadToken) {
            return;
          }
          this.chapters = toc.toReaderChapters();
        }
        if (this.chapters.length === 0 && fqIsQimaoBookId(this.bookId)) {
          // 七猫直达（未预载目录的入口）：自拉目录后照常续读
          await FqBackend.get().start(getContext(this));
          const toc: FqQimaoToc =
            await FqBackend.get().qimaoToc(fqQimaoRawBookId(this.bookId));
          if (token !== this.loadToken) {
            return;
          }
          this.chapters = toc.toReaderChapters();
        }
        if (this.chapters.length === 0 && fqIsLegadoShelfId(this.bookId)) {
          // 书源书直达（未预载目录的入口）：按书架记录重建上下文自拉目录后照常续读
          const ctx: FqLegadoReaderContext | null = this.legadoCtx !== null
            ? this.legadoCtx : FqLegadoReaderContext.fromShelfId(this.bookId);
          if (ctx === null) {
            this.errorMsg = '书源书记录缺失，请重新从书源进入';
            this.loadingState = false;
            return;
          }
          this.legadoCtx = ctx;
          if (this.chapterLoader === null) {
            this.chapterLoader = (chapter: FqChapter): Promise<string> => {
              return ctx.loadText(chapter);
            };
          }
          await FqBackend.get().start(getContext(this));
          const tocChapters: FqChapter[] = await ctx.loadChapters();
          if (token !== this.loadToken) {
            return;
          }
          this.chapters = tocChapters;
        }
        if (this.chapters.length === 0) {
          this.errorMsg = '未获取到目录章节';
          this.loadingState = false;
          return;
        }
        this.totalChapters = this.chapters.length;
        FqChapterCacheStore.saveCatalog(this.bookId, this.bookTitle, this.readerCover, this.kind,
          this.chapters, false);
        // 阅读即基线：本次见到的总章数记入书架更新检测基准，并清「有更新」角标
        // （直接读不开详情页，详情缓存无种子，靠这里补基线）
        FqShelfUpdateStore.init(getContext(this));
        FqShelfUpdateStore.put(this.kind, this.bookId, this.chapters.length, false);
        this.buildChapterEstimates();
        // 续读：未指定起始章时按本机进度恢复（进度键同库，shuqi: 前缀隔离）
        const progress: FqReaderProgress = FqReaderStore.getProgress(this.bookId);
        let start: number = this.startChapterIndex;
        let domPos: string = '';
        if (start < 0 || start >= this.chapters.length) {
          start = progress.chapterIndex >= 0 && progress.chapterIndex < this.chapters.length
            ? progress.chapterIndex : 0;
          domPos = start === progress.chapterIndex ? progress.domPos : '';
        } else {
          // 分享/书旗链接指定章：按 dp 段定位章内位置
          domPos = this.initialDomPos;
        }
        const resumed: FqReaderResumePos = this.syncListenResume(start, domPos);
        await this.openChapter(resumed.index, resumed.domPos);
        return;
      }
      // 本地导入书籍：目录/正文均来自本地文件，不请求后端
      if (FqLocalBookStore.isLocalBookId(this.bookId)) {
        const localChapters: FqChapter[] = FqLocalBookStore.chapters(this.bookId);
        if (token !== this.loadToken) {
          return;
        }
        if (localChapters.length === 0) {
          this.errorMsg = '本地书籍文件不可用';
          this.loadingState = false;
          return;
        }
        this.chapters = localChapters;
        this.totalChapters = localChapters.length;
        this.buildChapterEstimates();
        const localProgress: FqReaderProgress = FqReaderStore.getProgress(this.bookId);
        let localIndex: number = this.startChapterIndex;
        let localDomPos: string = '';
        if (localIndex < 0 || localIndex >= localChapters.length) {
          localIndex = localProgress.chapterIndex >= 0 && localProgress.chapterIndex < localChapters.length
            ? localProgress.chapterIndex : 0;
          localDomPos = localIndex === localProgress.chapterIndex ? localProgress.domPos : '';
        } else {
          // 分享链接指定章：按 dp 段定位章内位置
          localDomPos = this.initialDomPos;
        }
        const resumed: FqReaderResumePos = this.syncListenResume(localIndex, localDomPos);
        await this.openChapter(resumed.index, resumed.domPos);
        return;
      }
      await FqBackend.get().start(getContext(this));
      const chapters: FqChapter[] =
        await FqBackend.get().directoryChapters(this.bookId, fqKindToTab(this.kind));
      if (token !== this.loadToken) {
        return;
      }
      if (chapters.length === 0) {
        this.errorMsg = '未获取到目录章节';
        this.loadingState = false;
        return;
      }
      this.chapters = chapters;
      this.totalChapters = chapters.length;
      // 阅读即缓存：目录加载成功后写缓存目录（离线打开缓存书/管理页展示兜底）
      FqChapterCacheStore.saveCatalog(this.bookId, this.bookTitle, '', this.kind, chapters, false);
      // 阅读即基线：本次见到的总章数记入书架更新检测基准，并清「有更新」角标
      // （直接读不开详情页，详情缓存无种子，靠这里补基线）
      FqShelfUpdateStore.init(getContext(this));
      FqShelfUpdateStore.put(this.kind, this.bookId, chapters.length, false);
      this.buildChapterEstimates();
      const progress: FqReaderProgress = FqReaderStore.getProgress(this.bookId);
      let index: number = this.startChapterIndex;
      let domPos: string = '';
      if (index < 0 || index >= chapters.length) {
        index = progress.chapterIndex >= 0 && progress.chapterIndex < chapters.length
          ? progress.chapterIndex : 0;
        domPos = index === progress.chapterIndex ? progress.domPos : '';
      } else {
        // 分享链接指定章：按 dp 段定位章内位置
        domPos = this.initialDomPos;
      }
      const resumed: FqReaderResumePos = this.syncListenResume(index, domPos);
      await this.openChapter(resumed.index, resumed.domPos);
    } catch (error) {
      // 离线兜底：目录拉取失败时回退章节缓存目录（离线打开缓存书）
      if (token === this.loadToken && this.chapters.length === 0
        && !FqLocalBookStore.isLocalBookId(this.bookId)) {
        const cachedCatalog: FqCachedCatalog | null = FqChapterCacheStore.catalog(this.bookId);
        if (cachedCatalog !== null) {
          this.chapters = cachedCatalog.chapters;
          this.totalChapters = cachedCatalog.chapters.length;
          this.buildChapterEstimates();
          const progress: FqReaderProgress = FqReaderStore.getProgress(this.bookId);
          let index: number = this.startChapterIndex;
          let domPos: string = '';
          if (index < 0 || index >= cachedCatalog.chapters.length) {
            index = progress.chapterIndex >= 0 && progress.chapterIndex < cachedCatalog.chapters.length
              ? progress.chapterIndex : 0;
            domPos = index === progress.chapterIndex ? progress.domPos : '';
          } else {
            // 分享链接指定章：按 dp 段定位章内位置
            domPos = this.initialDomPos;
          }
          const resumed: FqReaderResumePos = this.syncListenResume(index, domPos);
          await this.openChapter(resumed.index, resumed.domPos);
          return;
        }
      }
      if (token === this.loadToken) {
        this.errorMsg = fqErrorMessage(error);
        this.loadingState = false;
      }
    }
  }

  private async openChapter(index: number, domPos: string): Promise<void> {
    const chapter: FqChapter | undefined = this.chapters[index];
    if (chapter === undefined) {
      return;
    }
    const token: number = ++this.loadToken;
    hilog.info(0x0001, 'ReaderPage', `openChapter index=${index} domPos=${domPos}`);
    this.menuVisible = false;
    this.onSheetClose();
    this.refreshChapterEstimate(this.chapterIndex);
    this.chapterIndex = index;
    this.loadingState = true;
    this.errorMsg = '';
    try {
      // 段评计数预热：与正文拉取/字体注册重叠网络往返；只读书与本地书无段评请求
      if (!this.readOnly && !FqLocalBookStore.isLocalBookId(this.bookId)) {
        void FqBackend.get().chapterReviewsPayload(chapter.itemId).catch((): void => {});
      }
      const normalized: FqNormalizedChapter = await this.fetchChapterText(index);
      if (token !== this.loadToken) {
        return;
      }
      if (normalized.text.trim().length === 0) {
        this.errorMsg = '本章内容为空';
        this.loadingState = false;
        return;
      }
      await this.ensureReaderFont();
      if (token !== this.loadToken) {
        return;
      }
      this.cachedMetrics = this.buildMetrics();
      const paragraphs: string[] = this.buildParagraphs(normalized.text);
      const paraIdx: number[] = this.alignParaIdx(normalized.paraIdx, paragraphs.length);
      const ideaCounts: number[] = await this.fetchIdeaCounts(index, paraIdx);
      if (token !== this.loadToken) {
        return;
      }
      const layout: FqChapterLayout | null = await this.layoutChapter(index, paragraphs, ideaCounts, paraIdx, token);
      if (layout === null || token !== this.loadToken) {
        return;
      }
      // 排版落地（内容上屏）：push 转场窗口内仅暂存延后执行，翻章/重进立即执行
      const apply: () => void = (): void => {
        if (token !== this.loadToken) {
          return;
        }
        this.curLayout = layout;
        this.prevLayout = null;
        this.nextLayout = null;
        this.pageIndex = this.restorePageIndex(layout,
          this.resolveListenDomPos(chapter, paragraphs, domPos));
        this.shownPageOffset = this.pageIndex;
        this.chapterPages.set(index, layout.pages.length);
        this.persistChapterPages();
        this.loadingState = false;
        this.saveProgressNow();
        this.resetListenState();
        if (this.listenAlong) {
          this.syncListenHighlight();
        }
        if (this.flipIndex === 2) {
          this.buildVertical(this.verticalStartPara(domPos));
        }
        // 书源小说：按设置后台预下载后续章正文（章节缓存，0 = 关闭）
        if (this.legadoCtx !== null) {
          this.preloadLegadoChapters(index);
        }
        // 邻章预载延迟：进入阅读页的首章排版紧贴 push 转场，预载排版再叠上去会掉帧；
        // 延到转场窗口（~400ms）后再启动，转场结束即无缝衔接（预载期间翻章回退整章加载）
        setTimeout((): void => {
          if (token === this.loadToken) {
            this.preloadNeighbors(token);
          }
        }, 400);
      };
      if (this.pushTransitionActive) {
        // 转场期：只存回调，loadingState 保持 true 显示骨架，待转场结束再上屏
        this.pendingPushApply = apply;
      } else {
        apply();
      }
    } catch (error) {
      if (token === this.loadToken) {
        this.errorMsg = fqErrorMessage(error);
        this.loadingState = false;
      }
    }
  }

  /** 书源小说章节预下载：后台串行缓存后续 N 章正文（N 来自书源管理页设置，0 = 关闭；
   *  切章/换源/离页令牌作废在途预下载，不打断当前阅读）。 */
  private preloadLegadoChapters(fromIndex: number): void {
    const loader: ((chapter: FqChapter) => Promise<string>) | null = this.chapterLoader;
    if (this.legadoCtx === null || loader === null) {
      return;
    }
    const count: number = FqLegadoPrefs.chapterPreload(getContext(this));
    if (count <= 0) {
      return;
    }
    const token: number = ++this.preloadOfflineToken;
    const end: number = Math.min(this.chapters.length, fromIndex + 1 + count);
    this.runLegadoPreload(token, loader, fromIndex + 1, end);
  }

  /** 预下载正文（串行、失败跳过；令牌失效或页面不可见即停）。 */
  private async runLegadoPreload(token: number,
    loader: (chapter: FqChapter) => Promise<string>, start: number, end: number): Promise<void> {
    for (let i: number = start; i < end; i++) {
      if (token !== this.preloadOfflineToken || !this.pageShown) {
        return;
      }
      const chapter: FqChapter | undefined = this.chapters[i];
      if (chapter === undefined) {
        continue;
      }
      if (FqChapterCacheStore.read(this.bookId, chapter.itemId).trim().length > 0) {
        continue;
      }
      try {
        const text: string = await loader(chapter);
        if (text.trim().length > 0) {
          FqChapterCacheStore.write(this.bookId, chapter.itemId, chapter.title, text);
        }
      } catch (error) {
        // 单章失败跳过，不阻断后续
      }
    }
  }

  private async fetchChapterText(index: number): Promise<FqNormalizedChapter> {
    const chapter: FqChapter | undefined = this.chapters[index];
    if (chapter === undefined) {
      return new FqNormalizedChapter('', []);
    }
    // 本地导入书籍正文按导入偏移切片（无上游段 id）
    if (FqLocalBookStore.isLocalBookId(this.bookId)) {
      return new FqNormalizedChapter(FqLocalBookStore.chapterText(this.bookId, index), []);
    }
    // 只读来源（书旗）：加载器拉取最新正文、成功即写章节缓存（阅读即缓存）；
    // 失败（离线）回退已缓存正文续读；无段 id，对齐 fqapp chapterLoader
    if (this.readOnly) {
      const loader: ((chapter: FqChapter) => Promise<string>) | null = this.chapterLoader;
      if (loader === null) {
        return new FqNormalizedChapter('', []);
      }
      // 书源小说：优先命中章节缓存（整本下载/阅读即缓存后秒开、离线可读），
      // 未命中再走在线加载器并回写缓存
      if (this.legadoCtx !== null) {
        const cached: string = FqChapterCacheStore.read(this.bookId, chapter.itemId);
        if (cached.trim().length > 0) {
          return new FqNormalizedChapter(cached, []);
        }
      }
      try {
        const text: string = await loader(chapter);
        if (text.trim().length === 0) {
          throw new Error(`这一章没有取到正文（${chapter.title}）`);
        }
        FqChapterCacheStore.write(this.bookId, chapter.itemId, chapter.title, text);
        return new FqNormalizedChapter(text, []);
      } catch (error) {
        const cached: string = FqChapterCacheStore.read(this.bookId, chapter.itemId);
        if (cached.trim().length > 0) {
          return new FqNormalizedChapter(cached, []);
        }
        throw new Error(fqErrorMessage(error));
      }
    }
    // 网络优先：在线拉取最新正文并写章节缓存；失败（离线）回退缓存正文离线续读
    try {
      const normalized: FqNormalizedChapter =
        await FqBackend.get().chapterTextWithIdx(chapter.itemId, chapter.title);
      FqChapterCacheStore.write(this.bookId, chapter.itemId, chapter.title, normalized.text);
      return normalized;
    } catch (error) {
      const cached: string = FqChapterCacheStore.read(this.bookId, chapter.itemId);
      if (cached.trim().length > 0) {
        return new FqNormalizedChapter(cached, []);
      }
      throw new Error(fqErrorMessage(error));
    }
  }

  /** 章节已读进度：当前章按页位置计百分比、读毕章节 100%、未读章节 0%。 */
  private chapterProgressText(idx: number): string {
    if (idx === this.chapterIndex) {
      const layout: FqChapterLayout | null = this.curLayout;
      if (layout === null) {
        return '0%';
      }
      const total: number = layout.pages.length;
      if (total <= 0) {
        return '0%';
      }
      const pct: number = Math.round(((this.pageIndex + 1) / total) * 100);
      return `${Math.min(Math.max(pct, 1), 100)}%`;
    }
    return this.readChapters.has(idx) ? '100%' : '0%';
  }

  /** 标记章节读毕（翻过章末/下一章进入后章时调用；目录跳转不标记）。 */
  private markChapterRead(index: number): void {
    if (index < 0 || this.readChapters.has(index)) {
      return;
    }
    this.readChapters.add(index);
    // 预览模式：仅内存标记（目录显示正常），不落盘已读章节
    if (this.previewNoSave) {
      return;
    }
    FqReaderStore.saveReadChapters(this.bookId, this.readChapters);
  }

  private openPrev(): void {
    if (!this.hasPrev()) {
      return;
    }
    this.openChapter(this.chapterIndex - 1, '');
  }

  private openNext(): void {
    if (!this.hasNext()) {
      return;
    }
    this.markChapterRead(this.chapterIndex);
    this.openChapter(this.chapterIndex + 1, '');
  }

  private jumpToChapter(index: number): void {
    this.onSheetClose();
    if (index < 0 || index >= this.totalChapters || index === this.chapterIndex) {
      return;
    }
    this.openChapter(index, '');
  }

  private retry(): void {
    if (this.chapters.length === 0) {
      this.load();
    } else {
      this.openChapter(this.chapterIndex, '');
    }
  }

  // ---------------------------------------------------------------------------
  // 半模态 / 弹窗装配
  // ---------------------------------------------------------------------------

  /** 标题栏收藏菜单：一键加入/移出书架（toggle 后重建标题栏刷新图标；
   *  开启「加入书架时可选分组」时先弹分组选择，取消不加书）。 */
  private toggleShelf(): void {
    FqShelfAdd.toggle(
      new FqShelfItem(this.bookId, this.kind, this.bookTitle, this.readerCover),
      (added: boolean): void => {
        promptAction.showToast({ message: added ? '已加入书架' : '已移出书架', duration: 1500 });
      });
  }

  /** 标题栏单击：进本书详情页（覆盖进入，阅读↔详情来回切换不叠栈；本地导入书无详情不响应；
   *  书旗/七猫/书源书走对应详情链路；栈顶下一层已是同书详情页时直接返回，避免重复压栈）。 */
  private openDetailFromTitle(): void {
    if (FqLocalBookStore.isLocalBookId(this.bookId)) {
      return;
    }
    const shuqi: boolean = fqIsShuqiBookId(this.bookId);
    const qimao: boolean = fqIsQimaoBookId(this.bookId);
    const legado: boolean = fqIsLegadoShelfId(this.bookId);
    const detailId: string = shuqi ? fqShuqiRawBookId(this.bookId)
      : qimao ? fqQimaoRawBookId(this.bookId) : this.bookId;
    const names: string[] = appState.pageInfos.getAllPathName();
    if (names.length >= 2 && names[names.length - 2] === ROUTE_DETAIL && DetailNavParams.id === detailId) {
      NavPathUtils.pop();
      return;
    }
    DetailNavParams.id = detailId;
    DetailNavParams.kind = shuqi || qimao || legado ? 'book' : this.kind;
    DetailNavParams.title = this.bookTitle;
    DetailNavParams.cover = this.readerCover;
    DetailNavParams.shuqi = shuqi;
    DetailNavParams.qimao = qimao;
    DetailNavParams.legado = legado;
    // 覆盖跳转前复位本页手动隐藏的播控球（详情页正常显示播控球）
    if (this.ballHidByReader) {
      this.ballHidByReader = false;
      appState.hidePlaybackBall = false;
    }
    NavPathUtils.replace(ROUTE_DETAIL);
  }

  /** 目录半模态：公共 FqCatalogSheet（搜索/排序/定位/进度自理）。 */
  @Builder
  private CatalogSheet() {
    FqCatalogSheet({
      chapters: this.chapters,
      fontColor: this.theme().fontColor,
      currentChapterIndex: this.chapterIndex,
      progressOf: (index: number): string => this.chapterProgressText(index),
      openToken: this.sheetOpenToken,
      contentEndExtra: 56,
      chapterClick: (index: number): void => {
        this.jumpToChapter(index);
      },
    })
  }

  /** 章评半模态：公共 FqCommentSheet（当前章章末聚合桶；首拉 Loading / 错误重试 / 空态 / 分页列表）。 */
  @Builder
  private CommentSheet() {
    FqCommentSheet({
      bookId: this.bookId,
      fontColor: this.theme().fontColor,
      commentLabel: fqIsShuqiBookId(this.bookId) ? '书评' : '章评',
      chapterItemId: fqIsShuqiBookId(this.bookId) ? '' : this.currentChapterItemId(),
      chapterVersion: fqIsShuqiBookId(this.bookId) ? '' : this.currentChapterVersion(),
      cursorLoader: this.makeShuqiCommentLoader(),
      openToken: this.commentOpenToken,
      replyBookId: fqIsShuqiBookId(this.bookId) ? '' : this.bookId,
    })
  }

  /** 书旗书评加载器：页码分页（H5 每页 20 条），refresh 回到第 1 页。 */
  private makeShuqiCommentLoader(): ((refresh: boolean, sort: number) => Promise<FqBookCommentPage>) | undefined {
    if (!fqIsShuqiBookId(this.bookId)) {
      return undefined;
    }
    return (refresh: boolean, sort: number): Promise<FqBookCommentPage> =>
      this.loadShuqiComments(refresh);
  }

  private async loadShuqiComments(refresh: boolean): Promise<FqBookCommentPage> {
    if (refresh) {
      this.shuqiCommentPage = 1;
    }
    const rawBookId: string = fqShuqiRawBookId(this.bookId);
    const page: FqShuqiCommentPage = await FqBackend.get().shuqiComments(
      rawBookId, this.shuqiCommentPage, this.shuqiCommentAuthorId);
    this.shuqiCommentAuthorId = page.authorId;
    this.shuqiCommentPage = page.nextPage > 0 ? page.nextPage : this.shuqiCommentPage + 1;
    return page.toBookCommentPage();
  }

  /** 书签半模态：公共 FqBookmarkSheet（列表/空态自理；增删跳转回调本页处理）。 */
  @Builder
  private BookmarkSheet() {
    FqBookmarkSheet({
      items: this.bookmarkItems,
      fontColor: this.theme().fontColor,
      addClick: (): void => {
        this.addBookmarkAtCurrent();
      },
      itemClick: (item: FqReaderBookmark): void => {
        this.jumpToBookmark(item);
      },
      itemRemove: (item: FqReaderBookmark): void => {
        this.removeBookmark(item);
      },
    })
  }

  /** 当前章 itemId（章评入口；无章节时空串回退书评）。 */
  private currentChapterItemId(): string {
    const chapter: FqChapter | undefined = this.chapters[this.chapterIndex];
    return chapter !== undefined ? chapter.itemId : '';
  }

  /** 当前章内容版本（章评接口必传）。 */
  private currentChapterVersion(): string {
    const chapter: FqChapter | undefined = this.chapters[this.chapterIndex];
    return chapter !== undefined ? chapter.version : '';
  }

  /** 段评半模态：所评段落原文 + 段评列表（Loading / 错误重试 / 空态）。 */
  @Builder
  private ParaSheet() {
    CommonSheet({
      sheetTitle: this.paraSheetTitle(),
    }) {
      Column() {
        if (this.paraSheetText().length > 0) {
          Text(this.paraSheetText())
            .fontSize(13)
            .lineHeight(21)
            .fontColor(this.theme().fontColor)
            .opacity(0.7)
            .maxLines(4)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .width('100%')
            .padding({ left: 20, right: 20, bottom: 12 })
        }
        if (this.paraLoading) {
          Column({ space: 10 }) {
            CommonLoading({ sizeValue: 36, loadColor: appState.accentColor })
          }
          .width('100%')
          .layoutWeight(1)
          .justifyContent(FlexAlign.Center)
        } else if (this.paraError.length > 0) {
          Column({ space: 12 }) {
            Text(this.paraError)
              .fontSize(14)
              .fontColor(this.theme().fontColor)
              .textAlign(TextAlign.Center)
              .padding({ left: 32, right: 32 })
            Button('重试')
              .backgroundColor(appState.accentColor)
              .onClick(() => {
                this.loadParaComments(this.paraSheetParaIndex, true);
              })
          }
          .width('100%')
          .layoutWeight(1)
          .justifyContent(FlexAlign.Center)
        } else if (this.paraCount === 0) {
          Column() {
            Text('本段暂无段评，快来抢沙发吧')
              .fontSize(14)
              .fontColor(this.theme().fontColor)
              .opacity(0.55)
          }
          .width('100%')
          .layoutWeight(1)
          .justifyContent(FlexAlign.Center)
        } else {
          List() {
            LazyForEach(this.paraSource, (comment: FqParagraphComment) => {
              ListItem() {
                FqCommentTile({
                  comment: this.paraToBookComment(comment),
                  fontColor: this.theme().fontColor,
                  replyLoader: this.makeParaReplyLoader(),
                })
              }
            }, (comment: FqParagraphComment): string =>
              comment.id.length > 0 ? comment.id : `c${comment.createdAtMs}_${comment.text.length}`, { memoryOptimizationStrategy: LazyForEachMemOptStrategy.ENABLE_AUTO_CACHE_OPTIMIZATION })
            ListItem() {
              this.ParaMoreFooter()
            }
          }
          .width('100%')
          .layoutWeight(1)
          .cachedCount(8)
          .scrollBar(BarState.Off)
          .contentEndOffset(appState.bottomRect)
          .divider({
            strokeWidth: 0.5,
            color: this.panelDividerColor(),
            startMargin: 20,
            endMargin: 20,
          })
          .onReachEnd((): void => {
            this.loadParaComments(this.paraSheetParaIndex, false);
          })
        }
      }
      .width('100%')
      .height('100%')
    }
  }

  /** 面板内分隔线颜色（随阅读主题）。 */
  private panelDividerColor(): ResourceColor {
    return $r('sys.color.comp_divider');
  }

  /** 段评列表底态：续拉 Loading / 失败重试 / 没有更多。 */
  @Builder
  private ParaMoreFooter() {
    if (this.paraLoadingMore) {
      Row({ space: 8 }) {
        LoadingProgress()
          .width(18)
          .height(18)
          .color(appState.accentColor)
        Text('正在加载')
          .fontSize(12)
          .fontColor(this.theme().fontColor)
          .opacity(0.55)
      }
      .width('100%')
      .justifyContent(FlexAlign.Center)
      .padding({ top: 14, bottom: 14 })
    } else if (this.paraMoreFailed) {
      Text('加载失败，点击重试')
        .fontSize(12)
        .fontColor(this.theme().fontColor)
        .opacity(0.55)
        .width('100%')
        .textAlign(TextAlign.Center)
        .padding({ top: 14, bottom: 14 })
        .onClick(() => {
          this.loadParaComments(this.paraSheetParaIndex, false);
        })
    } else if (!this.paraHasMore) {
      Text('没有更多段评了')
        .fontSize(12)
        .fontColor(this.theme().fontColor)
        .opacity(0.55)
        .width('100%')
        .textAlign(TextAlign.Center)
        .padding({ top: 14, bottom: 14 })
    }
  }

  // ---------------------------------------------------------------------------
  // 换源（书源书）
  // ---------------------------------------------------------------------------

  /** 打开换源半模态并启动后台搜索（逐个启用书源搜索，结果流式上屏）。 */
  private openSwitchSource(): void {
    if (!fqIsLegadoShelfId(this.bookId)) {
      return;
    }
    this.switchSheetVisible = true;
    this.switchState.start(this.bookId, this.bookTitle,
      (candidate: FqLegadoSwitchBook): void => {
        this.applySwitchSource(candidate);
      });
  }

  /** 关闭换源半模态：状态侧令牌失效，后续源不再搜索、在途结果丢弃。 */
  private closeSwitchSheet(): void {
    this.switchSheetVisible = false;
    this.switchState.stop();
  }

  /** 换源半模态内容（独立组件：view/sheet/FqLegadoSwitchSheet）。 */
  @Builder
  private SwitchSheetHost() {
    FqLegadoSwitchSheet({
      state: this.switchState,
      fontColor: this.theme().fontColor,
    })
  }

  /** 应用换源：拉新源详情/目录 → 同名章对齐 → 切换上下文原地续读
   *  （旧书进度先落盘；原书在架则书架条目迁到新源记录）。 */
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
      await FqBackend.get().start(getContext(this));
      const book: FqLegadoBook = await FqBackend.get().legadoBookInfo(entry.sourceJson, candidate.rawJson);
      const ctx: FqLegadoReaderContext = new FqLegadoReaderContext(entry.sourceJson, book.rawJson);
      const chapters: FqChapter[] = await ctx.loadChapters();
      if (chapters.length === 0) {
        throw new Error('该源未获取到目录');
      }
      // 定位目标章：优先同名章，其次同下标（新源章节更少时收敛到末章）
      const currentChapter: FqChapter | undefined = this.chapters[this.chapterIndex];
      const oldTitle: string = currentChapter !== undefined ? currentChapter.title.trim() : '';
      let target: number = -1;
      if (oldTitle.length > 0) {
        for (let i: number = 0; i < chapters.length; i++) {
          if (chapters[i].title.trim() === oldTitle) {
            target = i;
            break;
          }
        }
      }
      if (target < 0) {
        target = Math.min(this.chapterIndex, chapters.length - 1);
      }
      // 先关弹窗（同时停止后台搜索），再切换上下文
      this.closeSwitchSheet();
      // 换源：旧源详情缓存（含目录）清掉，避免下次打开命中旧内容
      fqDetailCacheRemove('legado_book', this.bookId);
      // 旧书在途预下载作废（bookId 即将切换）
      this.preloadOfflineToken++;
      // 换源前本机听书会话仍挂在这本旧书时（听书页退出后会话常驻，播控球可再进），
      // 先释放会话：否则新听听书页可能复用旧会话（旧章节 + 新正文提供者），
      // 表现为朗读卡在换源前进度且不出声
      const previousBookId: string = this.bookId;
      if (fqAudioSession.hasSession && fqAudioSession.bookId === previousBookId) {
        fqAudioSession.close();
      }
      // 旧书进度先落盘（bookId 即将切换）
      if (!this.previewNoSave) {
        this.saveProgressNow();
      }
      this.migrateShelfOnSwitch(entry, book);
      this.bookId = fqLegadoShelfId(entry.sourceUrl,
        book.bookUrl.length > 0 ? book.bookUrl : candidate.bookUrl);
      hilog.info(0x0001, 'ReaderPage',
        `switchSource ${previousBookId} -> ${this.bookId} target=${target}/${chapters.length}`);
      this.bookTitle = book.name.length > 0 ? book.name : candidate.name;
      this.readerCover = book.coverUrl.length > 0 ? book.coverUrl : this.readerCover;
      this.legadoCtx = ctx;
      this.chapterLoader = (chapter: FqChapter): Promise<string> => ctx.loadText(chapter);
      this.chapters = chapters;
      this.totalChapters = chapters.length;
      this.chapterPages = new Map<number, number>();
      this.chapterEstimate = new Map<number, number>();
      this.readChapters = new Set<number>();
      this.curLayout = null;
      this.prevLayout = null;
      this.nextLayout = null;
      this.pageIndex = 0;
      this.shownPageOffset = 0;
      this.verticalSource.reset();
      this.rebuildTitleBar();
      FqReaderStore.saveProgress(this.bookId, target, '', -1, Date.now());
      await this.openChapter(target, '');
      this.getUIContext().getPromptAction().showToast({
        message: `已切换到「${entry.name}」`,
        duration: 1500,
      });
    } catch (error) {
      this.getUIContext().getPromptAction().showToast({
        message: `换源失败：${fqErrorMessage(error)}`,
        duration: 2000,
      });
    } finally {
      this.switchApplying = false;
    }
  }

  /** 换源时书架迁移：原书在架时移除旧源条目，写入新源记录并保持展示字段。 */
  private migrateShelfOnSwitch(entry: FqLegadoSourceEntry, book: FqLegadoBook): void {
    const oldId: string = this.bookId;
    if (!FqShelfStore.contains(oldId)) {
      return;
    }
    FqShelfStore.removeByIds([oldId]);
    fqLegadoShelf().removeByIds([oldId]);
    const record: FqLegadoShelfRecord | null = fqLegadoShelf().add(entry.sourceUrl, book.rawJson);
    if (record === null) {
      return;
    }
    FqShelfStore.addIfAbsent(new FqShelfItem(record.id, 'legado',
      book.name.length > 0 ? book.name : this.bookTitle,
      book.coverUrl.length > 0 ? book.coverUrl : this.readerCover));
  }

}
