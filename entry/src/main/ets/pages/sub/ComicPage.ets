/**
 * 漫画阅读页（ComicPage，CommonNav 框架，复用 ReaderPage 阅读体验）：
 * - 正文：整页图片（Contain，纯黑底，显式定高不随菜单呼出的容器
 *   resize 缩放），一页一张图；邻图预解码为 PixelMap 经 FqComicCanvas 同帧绘制
 *   （提交翻页换源即换绘，无 Image 跨实例换源上传闪帧；未就绪回退 URL 异步加载兜底）；
 * - 翻页方式：0 仿真 / 1 覆盖（FqComicFlip flipMode=0/2）/ 2 上下滚动
 *   （webtoon：List + LazyForEach 整章图片连续纵向滚动，滚到章尾自动追加下一话）；
 * - 眉页（章节名）/眉脚（时钟/电量/章内图序），目录半模态、漫评半模态、
 *   「漫画设置」公共弹窗（仅翻页方式）、沉浸状态栏、进度持久化，
 *   均与 ReaderPage 行为对齐（不锁定应用色彩模式，工具栏跟随系统深浅色）。
 * 进度编码：domPos = 'img:N'（章内图片下标），与小说 'p2:' 格式互不冲突。
 */

import { common } from '@kit.AbilityKit';
import { display, promptAction, SymbolGlyphModifier, window } from '@kit.ArkUI';
import { image } from '@kit.ImageKit';
import { http } from '@kit.NetworkKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { batteryInfo, BusinessError } from '@kit.BasicServicesKit';
import { sensor } from '@kit.SensorServiceKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { FqLog } from '../../core/FqLogStore';
import { HdsNavigationMenuItemOptions, TitleBarContentOptions } from '@kit.UIDesignKit';
import { FqBackend, fqErrorMessage } from '../../core/FqBackend';
import { FqLegadoComicContext } from '../../core/FqLegadoReader';
import { fqIsLegadoShelfId } from '../../core/FqLegadoShelf';
import { FqLegadoMediaCache } from '../../core/FqLegadoMediaCache';
import { fqLegadoImageUrlExpired } from '../../model/FqLegadoModels';
import { FqChapter, FqCacheTaskView, fqKindToTab } from '../../model/FqModels';
import { FqReaderProgress, FqReaderSettings, FqReaderStore } from '../../core/FqReaderStore';
import { fqStoreBus } from '../../core/FqStoreBus';
import { FqReadStatsStore } from '../../core/FqReadStatsStore';
import { FqShelfItem, FqShelfStore } from '../../core/FqShelfStore';
import { FqShelfUpdateStore } from '../../core/FqShelfUpdateStore';
import { FqShelfAdd } from '../../utils/FqShelfAdd';
import { ComicNavParams, ROUTE_CACHED_COMICS, DetailNavParams, ROUTE_DETAIL } from '../../model/FqNavModels';
import { NavPathUtils } from '../../utils/NavPathUtils';
import { CommonNav, titleBarOf } from '../../view/CommonNav';
import { FqReaderMenuSideControls } from '../../view/FqReaderMenuSideControls';
import { FqSheenSweep } from '../../view/FqMotionFX';
import { useSidebarLayout } from '../../utils/BreakpointUtils';
import { CommonLoading } from '../../view/CommonCom';
import { FqBookmarkRibbon } from '../../view/FqBookmarkRibbon';
import { FqSheetOptions } from '../../view/sheet/CommonSheet';
import { FqCommentSheet, fqCommentSheetHeightVp } from '../../view/sheet/FqCommentSheet';
import { FqCatalogSheet } from '../../view/sheet/FqCatalogSheet';
import { FqBookmarkSheet, FQ_BOOKMARK_PULL_THRESHOLD_VP, FQ_BOOKMARK_PULL_DAMPING,
  FQ_BOOKMARK_PULL_MAX_VP } from '../../view/sheet/FqBookmarkSheet';
import { FqReaderBookmark, FqReaderBookmarkStore } from '../../core/FqReaderBookmarkStore';
import { FqCacheSheet } from '../../view/sheet/FqCacheSheet';
import { FqComicCacheStore } from '../../core/FqComicCacheStore';
import {
  fqComicDownloader,
  FqComicDownloader,
  FqComicDownloadTask,
  ComicDownloadStatus,
} from '../../core/FqComicDownloader';
import { appState } from '../../entryability/AppState';
import { DialogManager } from '../../utils/DialogUtils';
import { FqComicFlip } from '../../reader/FqComicFlip';
import { FqFlipTurnController } from '../../reader/FqFlipTurn';
import { FqComicCanvas } from '../../reader/FqComicCanvas';
import { fqComicSettingsBus } from '../../core/FqComicSettingsBus';
import { fqComicSuperRes, FqComicSrResult, FqComicImageSize } from '../../core/FqComicSuperRes';
import { FqVolumeKeyPaging } from '../../utils/FqVolumeKeyPaging';
import { fqAcquireImmersiveBar, fqApplyImmersiveSystemBar, fqImmersiveBarHeldBy, fqNoteImmersiveExit, fqSchedulePendingShelfRefresh } from '../../utils/FqImmersiveBar';
import { FqShareKit } from '../../utils/share/FqShareKit';
import { FqContinueKit } from '../../utils/continue/FqContinueKit';
import { fqAmbientLuxToBrightnessPercent, fqCurrentScreenBrightnessPercent } from '../../utils/FqReaderBrightness';

/** 漫画正文底色（纯黑）。 */
const FQ_COMIC_BG: string = '#000000';
/** 日志标签。 */
const FQ_COMIC_TAG: string = 'FqComicPage';
/** 漫画眉页/眉脚文字色（黑底白字）。 */
const FQ_COMIC_TEXT: string = '#E6E6E6';
/** 超分对比揭示时长（ms）：从左到右扫过图片（未扫到是原图、扫过是超分图；只扫一次，1100ms 节奏清晰）。 */
const FQ_SR_SWEEP_MS: number = 1100;
/** 对比揭示进度推进间隔（ms，约 60fps 重绘）。 */
const FQ_SR_SWEEP_INTERVAL: number = 16;
/** 滚动模式扫光覆盖层额外保留时长（ms；动画结束后的兜底撤下余量）。 */
const FQ_SR_SHEEN_HOLD_MS: number = 120;
/** 上下滚动模式 SR 缓存文件解码宽度上限（px；框架按此降采样解码，控内存）。 */
const FQ_SR_SCROLL_DECODE_MAX_W: number = 1600;

/** 上下滚动模式单图条目（所属章下标 + 章内图下标 + 图片地址）。 */
export class FqComicImageItem {
  readonly chapterIndex: number;
  readonly imageIndex: number;
  readonly url: string;
  /** SR 缓存文件路径（非空时条目渲染 file:// 该文件）；0 值尺寸表示未知。 */
  public srPath: string = '';
  public srFileW: number = 0;
  public srFileH: number = 0;

  constructor(chapterIndex: number, imageIndex: number, url: string) {
    this.chapterIndex = chapterIndex;
    this.imageIndex = imageIndex;
    this.url = url;
  }
}

/** 上下滚动模式懒加载数据源（List + LazyForEach；追加逐项通知、重置整体通知）。 */
export class FqComicImageSource implements IDataSource {
  private items: FqComicImageItem[] = [];
  private listeners: DataChangeListener[] = [];

  totalCount(): number {
    return this.items.length;
  }

  getData(index: number): FqComicImageItem {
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

  /** 追加单条（onDataAdd 逐项通知，滚动位置稳定）。 */
  append(item: FqComicImageItem): void {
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

  /** 单条目数据变更通知（SR 换源后刷新对应 ListItem）。 */
  changeAt(index: number): void {
    for (const listener of this.listeners) {
      listener.onDataChange(index);
    }
  }
}

@ComponentV2
export struct ComicPage {
  @Local loadingState: boolean = true;
  /** 邻页图片预载中（翻页门禁拒绝时亮起「加载中」提示，避免用户以为卡死）。 */
  @Local flipWaiting: boolean = false;
  @Local errorMsg: string = '';
  @Local menuVisible: boolean = false;
  @Local sheetVisible: boolean = false;
  /** 漫画页窗口亮度百分比（仅本页生效，离页恢复跟随系统）。 */
  @Local brightnessPercent: number = 100;
  /** 环境光自动亮度开关（激活时图标主题色，订阅环境光实时调亮度）。 */
  @Local autoBrightness: boolean = false;
  /** 跟随系统亮度开关（激活时亮度滑块与自动亮度不可调，窗口亮度跟随系统）。 */
  @Local followSystemBrightness: boolean = false;
  private brightnessApplied: boolean = false;
  private ambientListening: boolean = false;
  private ambientSmoothPercent: number = -1;
  /** 目录打开令牌：每次打开 +1（公共 FqCatalogSheet 据此重置搜索/排序并定位当前章）。 */
  @Local sheetOpenToken: number = 0;
  /** 漫评半模态（标题栏评论键呼出）。 */
  @Local commentSheetVisible: boolean = false;
  @Local chapterIndex: number = 0;
  @Local totalChapters: number = 0;
  /** 翻页方式：0 仿真 / 1 覆盖 / 2 上下滚动。 */
  @Local comicFlipIndex: number = 0;
  /** 音量键翻页开关（AppState 全局共享：设置页/小说阅读/漫画阅读三处开关实时同步）。 */
  @Computed
  get volumeKeyPaging(): boolean {
    return appState.volumeKeyPaging;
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
  private onAmbientLightData(intensity: number): void {
    if (!this.autoBrightness || this.followSystemBrightness || !this.pageShown) {
      return;
    }
    const target: number = fqAmbientLuxToBrightnessPercent(intensity);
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
  /** 书架状态刷新令牌（toggle 后 +1 驱动 inShelf 重算）。 */
  @Local shelfRefresh: number = 0;
  /** 当前漫画是否在书架（标题栏收藏菜单状态）。 */
  @Computed
  get inShelf(): boolean {
    const tick: number = this.shelfRefresh;
    return tick >= 0 && FqShelfStore.contains(this.bookId);
  }
  /** 当前章图片 / 邻章预载缓存（引用替换驱动翻页容器刷新）。 */
  @Local curImages: string[] = [];
  @Local prevImages: string[] = [];
  @Local nextImages: string[] = [];
  /** 当前页（章内图片下标）。 */
  @Local pageIndex: number = 0;
  /** 眉脚电量百分比（-1 未知；时钟由 TextClock 自渲染）。 */
  @Local batteryLevel: number = -1;
  /** 上下滚动模式：章尾追加中 / 已到最后一话（提示去重）。 */
  @Local verticalAppending: boolean = false;
  /** 分页模式图高（窗口高 - 眉页/眉脚区；显式定值，菜单呼出容器 resize 不再缩放图片）。 */
  @Local pagedImageHeightVp: number = 0;
  /** 三槽位图源（下标 0..2 对应 slot -1..+1；PixelMap 优先 / URL 回退，整体替换驱动重渲染）。 */
  @Local slotSources: Array<image.PixelMap | string> = ['', '', ''];
  /** 翻页容器眉页/眉脚区高（vp，避让区变化/切换显示开关时更新）。 */
  @Local headerZoneVp: number = 20;
  @Local footerZoneVp: number = 20;
  /** 漫画眉页上下偏移（vp，-20~20；镜像 FqReaderStore，弹窗调整实时驱动 translate）。 */
  @Local comicHeaderOffsetVp: number = 0;
  /** 漫画眉脚上下偏移（vp，-20~20；镜像 FqReaderStore，弹窗调整实时驱动 translate）。 */
  @Local comicFooterOffsetVp: number = 0;
  /** 漫画翻页模式是否显示眉页眉脚（镜像 FqReaderStore；关闭 = 区高清零沉浸全屏）。 */
  @Local comicShowHeaderFooter: boolean = true;
  /** 超分对比揭示进行中（光带覆盖层挂载中；顺带驱动光带位置）。 */
  @Local srSheenActive: boolean = false;
  /** 对比揭示覆盖位图（SR 图；null = 无揭示，槽位画主图即可）。 */
  @Local srSweepOverlayMap: image.PixelMap | null = null;
  /** 对比揭示进度（0-1，左→右）。 */
  @Local srSweepProgress: number = 0;
  /** 阅读体高（vp；菜单隐藏时实测校准，0=未测回退全窗高）。
   *  显式定高 + 顶偏移补偿：呼出菜单标题栏下压内容区时，阅读体钉在窗口原位不动。 */
  @Local bodyHeightVp: number = 0;
  /** 标题栏下压补偿量（vp，外层实测；0=未下压）。 */
  @Local bodyTopCompVp: number = 0;
  /** 离线缓存 sheet（独立零尺寸宿主，标题栏下载键呼出）。 */
  @Local cacheSheetVisible: boolean = false;
  private cacheCloseToken: number = 0;
  /** 缓存 sheet 打开令牌（FqCacheSheet 据此重置勾选并定位当前话）。 */
  @Local cacheOpenToken: number = 0;
  /** 当前书已离线话集合（打开 sheet 时刷新）。 */
  @Local cacheDownloadedIds: Set<string> = new Set<string>();
  /** 漫画下载器单例（@Trace taskList 驱动缓存格任务态实时刷新）。 */
  @Local dl: FqComicDownloader = fqComicDownloader;
  /** 书签半模态（标题栏「书签」呼出；条目由本页持有，增删后刷新）。 */
  @Local bookmarkSheetVisible: boolean = false;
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

  private bookId: string = '';
  private bookTitle: string = '';
  private bookCover: string = '';
  private startChapterIndex: number = -1;
  /** 书源漫画上下文（详情页注入，消费后复位；非空即书源漫画链路）。 */
  private legadoCtx: FqLegadoComicContext | null = null;
  /** 外部定位话内图片（分享链接 dp；空 = 不定位）。 */
  private initialDomPos: string = '';
  /** 预览模式（分享「保持我的进度」）：本次退出前不写阅读进度/已读话。 */
  private previewNoSave: boolean = false;
  private chapters: FqChapter[] = [];
  private loadToken: number = 0;
  private clockTimer: number = -1;
  /** 标题栏菜单（@Local：PC 全屏切换后整体重赋值，驱动右上角全屏按钮图标刷新）。 */
  @Local titleBarOp: TitleBarContentOptions | undefined = undefined;
  /** 进入 PC 沉浸全屏前窗口已是系统全屏（平板全屏形态）：退出时不 recover，保持系统全屏。 */
  private pcFsWasFullScreen: boolean = false;
  /** 各章图片缓存（跨章翻页/上下追加复用，会话内有效）。 */
  private chapterImageCache: Map<number, string[]> = new Map();
  /** 已读章节集合（翻过章末/下一话/上下滚动进后章时标记，目录进度用；目录跳转不标记）。 */
  private readChapters: Set<number> = new Set();
  /** 上下滚动模式数据源与滚动控制器。 */
  private verticalSource: FqComicImageSource = new FqComicImageSource();
  private verticalScroller: Scroller = new Scroller();
  /** 外部动画翻页触发器（音量键）：FqComicFlip 挂载时注册，走触区点击同款动画。 */
  private flipTurn: FqFlipTurnController = new FqFlipTurnController();
  /** 「已经是最后一话」提示去重（跳章/重建时复位）。 */
  private verticalEndedToastOnce: boolean = false;
  /** 上下滚动源中已载入的最高话下标（话尾提前追加下一话，防整屏翻页被截成半屏）。 */
  private verticalMaxChapter: number = -1;
  /** 图片预解码缓存（URL → PixelMap，翻页提交同帧渲染）。 */
  private pixelCache: Map<string, image.PixelMap> = new Map();
  /** 在途预解码去重。 */
  private pixelInflight: Set<string> = new Set();
  /** 缓存 LRU 序列。 */
  private pixelOrder: string[] = [];
  /** 预解码失败 URL（放行翻页兜底 + 后台重试）。 */
  private pixelFailed: Set<string> = new Set();
  /** 预解码失败 toast 只提示一次（诊断通道）。 */
  private decodeFailToastShown: boolean = false;
  /** 超分增强开关镜像（FqReaderStore.comicSuperResolution；@Local 供右上角状态图标响应开关切换）。 */
  @Local srEnabled: boolean = false;
  /** 已超分页计数（每提交一次超分结果 +1，触发右上角图标状态刷新）。 */
  @Local srAppliedTick: number = 0;
  /** 上下滚动模式当前可见条目 url（驱动超分图标变色）。 */
  @Local verticalCurrentUrl: string = '';
  /** 超分翻页令牌：翻页/退出递增，用于失效过期请求与取消在途扫描。 */
  private srTurnToken: number = 0;
  /** 超分请求在途 URL 集合（去重，防止槽位反复预载重复入队）。 */
  private srPendingUrls: Set<string> = new Set<string>();
  /** 已替换为超分显示位图的 URL 集合（避免同一页重复解码替换）。 */
  private srAppliedUrls: Set<string> = new Set<string>();
  /** 超分对比揭示进度推进定时器句柄（-1 = 无在途）。 */
  private srRevealTimer: number = -1;
  /** 滚动模式扫光覆盖层撤下定时器句柄（-1 = 无在途）。 */
  private srSheenTimer: number = -1;
  /** 本次开启超分是否已扫过一次光（true = 后续翻页/滚动完成不再重复扫；仅开启开关时重置为 false）。
   *  初始为 true：持久化已开启进入页面不扫，只有显式开启开关后才扫一次。 */
  private srSheenConsumed: boolean = true;
  private disposed: boolean = false;
  /** 页面当前可见（NavDestination onShown/onHidden 维护；被压栈隐藏时注销音量键拦截）。 */
  private pageShown: boolean = true;
  /** 状态栏隐藏延迟定时器：push/返回转场（~400ms）进行中不隐藏状态栏，
   *  否则窗口避让区在转场中途塌陷，底层书架（实时绑 topRect）随之上跳（阅读页同款）。 */
  private systemBarDeferTimer: number = -1;
  /** 沉浸系统栏仲裁令牌（fqAcquireImmersiveBar，阅读页同款）。 */
  private immersiveToken: number = 0;
  /** 返回退出已发起（等待状态栏恢复落地后 pop）：防等待期间重复返回触发多次 pop。 */
  private exitingByBack: boolean = false;
  /** 退出转场内容收起（@Local 驱动重渲染）：返回键发起退出时置位，漫画图/工具栏整树
   *  Visibility.None 不再参与绘制，退出转场期间出页只剩纯色背景——主页重组与封面
   *  重解码不再与重内容出页同帧抢渲染掉帧（阅读页同款方案 B）。 */
  @Local exitContentCollapsed: boolean = false;

  aboutToAppear(): void {
    this.bookId = ComicNavParams.id;
    this.bookTitle = ComicNavParams.title;
    this.bookCover = ComicNavParams.cover;
    this.startChapterIndex = ComicNavParams.chapterIndex;
    this.initialDomPos = ComicNavParams.initialDomPos;
    ComicNavParams.initialDomPos = '';
    this.previewNoSave = ComicNavParams.previewNoSave;
    ComicNavParams.previewNoSave = false;
    // 书源漫画上下文（详情页注入）：有则目录/图片走书源端点，标题栏隐藏段评/缓存/分享
    this.legadoCtx = ComicNavParams.legadoCtx;
    ComicNavParams.legadoCtx = null;
    // 书架直达（未经过详情页注入上下文）：按 shelf 记录重建书源上下文，目录自拉
    if (this.legadoCtx === null && fqIsLegadoShelfId(this.bookId)) {
      const shelfCtx: FqLegadoComicContext | null =
        FqLegadoComicContext.fromShelfId(this.bookId);
      if (shelfCtx !== null) {
        this.legadoCtx = shelfCtx;
      }
    }
    // 预载本书书签：右上角色带标识（已收藏页）渲染依赖 bookmarkItems
    this.reloadBookmarkItems();
    // PC 布局：进入漫画页隐藏左侧主导航，内容区铺满（PlayerPage 同款）
    appState.hidePcSideNav = true;
    // 书架状态先就绪（同步 init），标题栏收藏图标按在架状态初建
    FqShelfStore.init(getContext(this));
    this.rebuildTitleBar();
    FqReaderStore.init(getContext(this));
    FqReadStatsStore.init(getContext(this));
    const readerSettings = FqReaderStore.getSettings();
    this.comicFlipIndex = readerSettings.comicFlipIndex;
    // 侧边亮度/自动亮度/跟随系统：持久化值优先；未自定义（-1）时滑块对齐当前屏幕实际亮度
    this.followSystemBrightness = readerSettings.readerFollowSystemBrightness;
    this.brightnessPercent = readerSettings.readerBrightness >= 0
      ? readerSettings.readerBrightness : fqCurrentScreenBrightnessPercent();
    this.autoBrightness = readerSettings.readerAutoBrightness && !this.followSystemBrightness;
    this.brightnessApplied = !this.followSystemBrightness
      && (readerSettings.readerBrightness >= 0 || this.autoBrightness);
    // 屏幕方向设置（0 跟随系统 / 1 竖屏 / 2 横屏）：进页应用，离页还原
    this.applyScreenOrientation(readerSettings.comicScreenOrientation);
    this.comicHeaderOffsetVp = readerSettings.comicHeaderOffsetVp;
    this.comicFooterOffsetVp = readerSettings.comicFooterOffsetVp;
    this.comicShowHeaderFooter = readerSettings.comicShowHeaderFooter;
    // 超分增强：能力轻判断先决定设置弹窗条目显隐（不加载模型）；开关打开时才 probe 预建分析器（首次 ~1s）
    fqComicSuperRes.init(getContext(this));
    this.srEnabled = readerSettings.comicSuperResolution;
    fqComicSettingsBus.srEnabled = this.srEnabled;
    fqComicSettingsBus.srSupported = fqComicSuperRes.capabilitySupported();
    if (this.srEnabled) {
      fqComicSuperRes.probe().then((ok: boolean): void => {
        if (this.disposed) {
          return;
        }
        fqComicSettingsBus.srSupported = ok;
        if (ok) {
          this.superResSlots();
        }
      });
    }
    this.updateZones();
    this.refreshFooterStatus();
    this.clockTimer = setInterval((): void => {
      this.refreshFooterStatus();
      // 阅读页驻留累计今日已读时长（30s 心跳，按书+全局双层）
      FqReadStatsStore.addBookSeconds(this.bookId, 30, 'manga', this.bookTitle, this.bookCover);
    }, 30000);
    // 接管沉浸系统栏仲裁：作废上一沉浸实例退出时仍在途的状态栏恢复请求
    this.immersiveToken = fqAcquireImmersiveBar();
    this.deferSystemBarHide();
    this.attachSettingsBus();
    this.load();
  }

  aboutToDisappear(): void {
    this.disposed = true;
    this.stopAmbientLight();
    if (this.autoBrightness) {
      FqReaderStore.saveReaderBrightness(this.brightnessPercent, true, false);
    }
    this.restoreWindowBrightness();
    // 离页还原系统方向（避免竖屏/横屏设置泄漏到其他页面）
    this.restoreScreenOrientation();
    // 超分：取消在途扫描 + 清空队列 + 销毁分析器（唯一调用方）
    this.beginSrTurn();
    this.clearSrQueue();
    fqComicSuperRes.destroy().catch((): void => {
    });
    this.releasePixelCache();
    this.cancelSystemBarHide();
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
    // 离页强制 +1，保证「最近观看」排序即时刷新。集中调度 + 令牌守卫
    // （阅读页同款）：延迟到 pop 转场后，快速退出→再进入时由进书点击取消，
    // 避免书架全量重建落进退出/进入转场中途。
    fqSchedulePendingShelfRefresh(400, (): void => {
      if (fqImmersiveBarHeldBy(this.immersiveToken)) {
        fqStoreBus.readerProgressBookId = this.bookId;
        fqStoreBus.readerProgressVersion++;
      }
    });
    fqComicSettingsBus.handler = null;
    DialogManager.CloseDialog();
    if (this.clockTimer >= 0) {
      clearInterval(this.clockTimer);
      this.clockTimer = -1;
    }
    // 离页退出 PC 沉浸全屏并恢复左侧主导航可见
    this.exitPcFullscreenOnLeave();
    appState.hidePcSideNav = false;
  }

  /** 重建标题栏菜单（aboutToAppear 初建 + PC 全屏切换后刷新右上角全屏按钮图标）。 */
  private rebuildTitleBar(): void {
    const menus: Array<HdsNavigationMenuItemOptions> = [];
    // 书源漫画无段评/缓存/分享/流转（后端评论与离线下载均按漫画 id 体系，书源链路不适用）
    if (this.legadoCtx === null) {
      menus.push({
        content: {
          icon: $r('sys.symbol.message'),
          label: '段评',
          action: (): void => {
            this.openCommentSheet();
          },
        },
      });
      menus.push({
        content: {
          icon: $r('sys.symbol.download'),
          label: '缓存',
          action: (): void => {
            this.openCacheSheet();
          },
        },
      });
    }
    // 收藏（一键加入/移出书架）：书签前
    menus.push({
      content: {
        // 已在书架时 checkmark 实心 + 主题色高亮（fontSize 显式 24 与 HDS 菜单图标一致，避免首帧 16fp 偏小）
        icon: this.inShelf
          ? new SymbolGlyphModifier($r('sys.symbol.bookshelf_badge_checkmark_fill'))
            .fontColor([appState.accentColor]).fontSize(24)
          : $r('sys.symbol.bookshelf_badge_plus'),
          // label 恒为「收藏」：HDS 菜单项挂载后冻结，动态文案会停在挂载期值误导操作；
          // 在架状态由挂载期图标初态 + toggle toast 反馈
          label: '收藏',
        action: (): void => {
          this.toggleShelf();
        },
      },
    });
    // 书签：当前页收藏/列表跳转（半模态）
    menus.push({
      content: {
        icon: $r('sys.symbol.bookmark'),
        label: '书签',
        action: (): void => {
          this.openBookmarkSheet();
        },
      },
    });
    // 全屏/窗口切换按钮紧随书签之后
    this.appendPcFullscreenMenu(menus);
    if (this.legadoCtx === null) {
      // 分享：直达链接拉起系统分享面板（目标端按 id 拉目录图片、跟随本机进度）
      menus.push({
        content: {
          icon: $r('sys.symbol.share'),
          label: '分享',
          action: (): void => {
            FqShareKit.shareComic();
          },
        },
      });
      // 应用流转：拉起系统设备选择面板（接续到其他设备续读）
      menus.push({
        content: {
          icon: $r('sys.symbol.superdevice'),
          label: '流转',
          action: (): void => {
            FqContinueKit.startInAppContinuation();
          },
        },
      });
    }
    this.titleBarOp = titleBarOf(this.bookTitle, undefined, menus);
  }

  /** PC 布局：标题栏右上角末尾追加全屏/窗口切换菜单项（手机 useSidebarLayout 为 false 不追加）。 */
  private appendPcFullscreenMenu(menus: Array<HdsNavigationMenuItemOptions>): void {
    if (!useSidebarLayout(appState.WidthBp, appState.windowWidthVp, appState.displayWidthVp)) {
      return;
    }
    menus.push({
      content: {
        icon: appState.pcImmersiveFullscreen
          ? $r('sys.symbol.arrow_down_right_and_arrow_up_left')
          : $r('sys.symbol.arrow_up_left_and_arrow_down_right'),
        label: appState.pcImmersiveFullscreen ? '窗口' : '全屏',
        action: (): void => {
          this.togglePcFullscreen();
        },
      },
    });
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

  build() {
    CommonNav({
      hideTitleBar: !this.menuVisible,
      titleBarOp: this.titleBarOp,
      pageBackgroundColor: FQ_COMIC_BG,
      showBrandGradient: false,
      // 标题栏/底栏遮罩：黑色 + 加高，白字在漫画图上才看得清（遮罩随标题栏/工具栏显隐，阅读态全隐藏）
      scrollMaskExtraHeight: 48,
      tabMaskHeight: 150,
      barMaskColor: Color.Black,
      tabMaskColor: Color.Black,
      isShowBar: true,
      isShowBarController: this.menuVisible,
      readBarKind: 'reader',
      // 纯黑底：标题栏/底部工具条前景固定白色，不随深浅模式（sheet 内仍走系统色）
      barForegroundColor: Color.White,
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
        // 重新接管沉浸系统栏仲裁（onShown 在转场早期即触发，先于上层页销毁）
        this.immersiveToken = fqAcquireImmersiveBar();
        // 重新应用本页窗口亮度（被压栈时已还原系统）
        this.applyWindowBrightness();
        if (this.autoBrightness) {
          this.startAmbientLight();
        }
        // 返回本页的转场同样不在中途隐藏状态栏（onShown 在转场早期即触发，重挂延迟窗口）
        if (!this.menuVisible) {
          this.deferSystemBarHide();
        }
      },
      onHidden: (): void => {
        this.pageShown = false;
        this.syncVolumeKeyConsumer();
        // 被压栈隐藏期间不把本页亮度泄漏给覆盖页
        this.stopAmbientLight();
        if (this.autoBrightness) {
          FqReaderStore.saveReaderBrightness(this.brightnessPercent, true, false);
        }
        this.restoreWindowBrightness();
        // 被压栈期间不定时隐藏状态栏，交由覆盖页管理；返回时 onShown 重挂
        this.cancelSystemBarHide();
        // PC 布局：被压栈隐藏时恢复左侧主导航，覆盖页正常展示
        appState.hidePcSideNav = false;
      },
    }) {
      // 外层：跟随容器（呼出菜单时被标题栏压缩，实测下压量）
      Stack() {
        // 内层：阅读体（显式定高 + 顶偏移补偿，钉在窗口原位——菜单呼出/收起全程图片不动）
        Stack() {
          if (this.comicFlipIndex === 2) {
            this.VerticalBody()
          } else {
            FqComicFlip({
              flipMode: this.comicFlipIndex === 0 ? 0 : 2,
              snapshotPrefix: 'fq_comic',
              hasPrev: this.flipHasPrev(),
              hasNext: this.flipHasNext(),
              turnController: this.flipTurn,
              canTurn: (isNext: boolean): boolean => this.flipTargetReady(isNext),
              headerZoneVp: this.headerZoneVp,
              footerZoneVp: this.footerZoneVp,
              headerOffsetVp: this.comicHeaderOffsetVp,
              footerOffsetVp: this.comicFooterOffsetVp,
              pageBgColor: FQ_COMIC_BG,
              pageRenderer: (slot: number): void => {
                this.imageSlot(slot);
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

          // 超分对比揭示：主题色光带随揭示进度从左到右扫过（受 srSweepProgress 驱动，不拦截触摸）
          if (this.srSheenActive) {
            Column() {
              FqSheenSweep({
                fxActive: true,
                controlled: this.comicFlipIndex !== 2,
                controlledX: -15 + this.srSweepProgress * appState.windowWidthVp,
                fxDurationMs: FQ_SR_SWEEP_MS,
                fxDelayMs: 0,
                fxIterations: 1,
                fxColor: appState.accentColor,
                fxCoreRatio: 0.12,
                sweepWidth: 30,
                sweepOpacity: 0.85,
                sweepAngle: 0,
                sweepTravel: Math.max(420, appState.windowWidthVp + 120),
              })
            }
            .width('100%')
            .height('100%')
            .padding({
              top: this.comicFlipIndex === 2 ? 0 : this.headerZoneVp,
              bottom: this.comicFlipIndex === 2 ? 0 : this.footerZoneVp,
            })
            .hitTestBehavior(HitTestMode.None)
          }

          // 当前页书签标识（上下滚动模式页面外右上角；仿真/覆盖在 imageSlot 槽位页内）
          if (this.comicFlipIndex === 2 && this.currentPageBookmarked()) {
            FqBookmarkRibbon({ color: appState.accentColor })
          }

          // 右上角超分状态标识（叠层不拦截触摸；开启超分且翻页模式显示，当前页已超分亮主题色）
          if (this.srEnabled && !this.menuVisible
            && ((this.comicFlipIndex !== 2 && this.imageForSlot(0).length > 0)
              || (this.comicFlipIndex === 2 && this.verticalCurrentUrl.length > 0))) {
            Column() {
              SymbolGlyph($r('sys.symbol.wand_and_stars'))
                .fontSize(16)
                .fontColor([this.srAppliedNow() ? appState.accentColor : FQ_COMIC_TEXT])
                .opacity(this.srAppliedNow() ? 0.9 : 0.45)
            }
            .width('100%')
            .height('100%')
            .justifyContent(FlexAlign.Start)
            .alignItems(HorizontalAlign.End)
            // 与眉页文本垂直齐平（眉页在眉区内底部对齐，区底 = headerZoneVp）；
            // 固定基准不含偏移，不受眉页位置调整影响；眉区隐藏时兜底贴状态栏下方
            .position({ top: Math.max(this.headerZoneVp - 18, 8), right: 14 })
            .hitTestBehavior(HitTestMode.None)
            .transition(TransitionEffect.OPACITY.animation({ duration: 300 }))
          }

          // 邻页预载中提示（翻页门禁拒绝时显示；就绪自动消失，不拦截触摸）
          if (this.flipWaiting && this.comicFlipIndex !== 2 && !this.loadingState
            && this.errorMsg.length === 0) {
            Row({ space: 8 }) {
              LoadingProgress()
                .width(18)
                .height(18)
                .color(FQ_COMIC_TEXT)
              Text('加载中…')
                .fontSize(12)
                .fontColor(FQ_COMIC_TEXT)
            }
            .padding({ left: 14, right: 14, top: 7, bottom: 7 })
            .backgroundColor('#66000000')
            .borderRadius(18)
            .layoutGravity(LocalizedAlignment.BOTTOM)
            .margin({ bottom: 96 })
            .hitTestBehavior(HitTestMode.None)
          }

          // 漫评半模态宿主（0 尺寸稳定节点）
          Column()
            .width(0)
            .height(0)
            .bindSheet(this.commentSheetVisible, this.CommentSheet(), FqSheetOptions((): void => {
              this.onCommentSheetClose();
            }, fqCommentSheetHeightVp()))

          // 书签半模态宿主（0 尺寸稳定节点）
          Column()
            .width(0)
            .height(0)
            .bindSheet(this.bookmarkSheetVisible, this.BookmarkSheet(), FqSheetOptions((): void => {
              this.onBookmarkSheetClose();
            }, this.bookmarkSheetHeightVp()))

          // 离线缓存 sheet 宿主（0 尺寸稳定节点，标题栏下载键呼出）
          Column()
            .width(0)
            .height(0)
            .bindSheet(this.cacheSheetVisible, this.CacheSheetBuilder(), FqSheetOptions((): void => {
              this.closeCacheSheet();
            }, this.fqRatioSheetHeightVp()))

          if (this.loadingState) {
            Column({ space: 12 }) {
              CommonLoading({ sizeValue: 36, loadColor: appState.accentColor })
              Text('正在加载本话内容')
                .fontSize(14)
                .fontColor(FQ_COMIC_TEXT)
            }
            .width('100%')
            .height('100%')
            .justifyContent(FlexAlign.Center)
            .backgroundColor(FQ_COMIC_BG)
          } else if (this.errorMsg.length > 0) {
            Column({ space: 12 }) {
              Text(this.errorMsg)
                .fontSize(14)
                .fontColor(FQ_COMIC_TEXT)
                .textAlign(TextAlign.Center)
                .padding({ left: 32, right: 32 })
              Button('重试')
                .backgroundColor(appState.accentColor)
                .onClick(() => this.retry())
            }
            .width('100%')
            .height('100%')
            .justifyContent(FlexAlign.Center)
            .backgroundColor(FQ_COMIC_BG)
          }

          // 下拉书签提示条（跟手位移渐显；armed 后文案切「松手…」+ 箭头向上）
          if (this.bookmarkPullVp > 0) {
            Row({ space: 6 }) {
              SymbolGlyph(this.pullArmed ? $r('sys.symbol.arrow_up') : $r('sys.symbol.arrow_down'))
                .fontSize(14)
                .fontColor([FQ_COMIC_TEXT])
              Text(this.pullRemoving
                ? (this.pullArmed ? '松手删除书签' : '下拉删除书签')
                : (this.pullArmed ? '松手添加书签' : '下拉添加书签'))
                .fontSize(13)
                .fontColor(FQ_COMIC_TEXT)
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
            dark: true,
            visible: this.menuVisible && !this.sheetVisible && !appState.settingsDialogVisible,
            showModePanel: false,
            showSrToggle: true,
            srEnabled: this.srEnabled,
            srAvailable: fqComicSettingsBus.srSupported,
            onSrToggle: (): void => {
              this.changeSuperResolution(!this.srEnabled);
            },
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
          })
        }
        .width('100%')
        .height(this.bodyHeightVp > 0 ? this.bodyHeightVp : '100%')
        .offset({ y: -this.bodyTopCompVp })
        .alignContent(Alignment.Top)
        .backgroundColor(FQ_COMIC_BG)
        .bindSheet(this.sheetVisible, this.CatalogSheet(), FqSheetOptions((): void => {
          this.onSheetClose();
        }))
      }
      .width('100%')
      .height('100%')
      .alignContent(Alignment.Top)
      .onAreaChange((_oldArea: Area, newArea: Area): void => {
        this.onBodyAreaChange(newArea);
      })
    }
  }

  // ---------------------------------------------------------------------------
  // 翻页模式正文
  // ---------------------------------------------------------------------------

  /** 仿真/覆盖模式槽位图（slot：-1 / 0 / +1，章内邻图优先，越界取预载邻章）：
   *  显式定高（窗口高 - 眉页/眉脚区），菜单呼出容器 resize 不缩放图片（治“弹一下”）；
   *  图源经 FqComicCanvas：预解码 PixelMap 同帧 Contain 绘制（提交翻页换源即换绘，
   *  无 Image 跨实例换源上传，治“闪一下”），未就绪回退 URL 异步加载兜底。 */
  @Builder
  private imageSlot(slot: number) {
    if (this.imageForSlot(slot).length > 0) {
      FqComicCanvas({
        source: this.slotSources[slot + 1],
        heightVp: this.pagedImageHeightVp,
        srOverlayPixelMap: slot === 0 ? this.srSweepOverlayMap : null,
        srProgress: slot === 0 ? this.srSweepProgress : 0,
      })
    }
  }

  /** 槽位页整页右上角书签标识（覆盖层：含眉页区，随快照翻页/下拉位移；菜单呼出时隐藏避让标题栏）。 */
  @Builder
  private slotRibbon(slot: number) {
    if (!this.menuVisible && this.slotBookmarked(slot)) {
      FqBookmarkRibbon({ color: appState.accentColor })
    }
  }

  /** 槽位图片地址（空串 = 无图，越界且邻章未预载）。 */
  private imageForSlot(slot: number): string {
    const images: string[] = this.curImages;
    const index: number = this.pageIndex + slot;
    if (index >= 0 && index < images.length) {
      return images[index];
    }
    if (index < 0) {
      return this.prevImages.length > 0 ? this.prevImages[this.prevImages.length - 1] : '';
    }
    return this.nextImages.length > 0 ? this.nextImages[0] : '';
  }

  // ---------------------------------------------------------------------------
  // 图片预解码（PixelMap 缓存：翻页提交同帧渲染，杜绝旧图残留闪帧）
  // ---------------------------------------------------------------------------

  /** 刷新三槽位图源（页面状态或解码完成后调用；整体替换驱动槽位重渲染）。 */
  private refreshSlotSources(): void {
    const sources: Array<image.PixelMap | string> = [];
    for (let slot: number = -1; slot <= 1; slot++) {
      const url: string = this.imageForSlot(slot);
      const map: image.PixelMap | undefined = url.length > 0 ? this.pixelCache.get(url) : undefined;
      sources.push(map !== undefined ? map : url);
    }
    this.slotSources = sources;
  }

  /** 翻页后裁剪超分队列：只保留新当前页与新下一页的预取任务，其余取消并同步清在途标记。 */
  private retainSrQueueForSlots(): void {
    const keep: string[] = [];
    for (let slot: number = 0; slot <= 1; slot++) {
      const url: string = this.imageForSlot(slot);
      if (url.length > 0) {
        keep.push(url);
      }
    }
    const cancelled: string[] = fqComicSuperRes.retainQueued(keep);
    for (const url of cancelled) {
      this.srPendingUrls.delete(url);
    }
  }

  /** 清空超分排队任务并同步清在途标记（换章 / 跳页 / 关开关 / 切翻页模式 / 离页）。 */
  private clearSrQueue(): void {
    const cancelled: string[] = fqComicSuperRes.cancelQueued();
    for (const url of cancelled) {
      this.srPendingUrls.delete(url);
    }
  }

  /** 预解码当前三槽位图（上下滚动模式跳过）。 */
  private preloadVisiblePixels(): void {
    if (this.comicFlipIndex === 2 || this.curImages.length === 0) {
      return;
    }
    // 裁剪超分队列：保住新当前页与新下一页的预取任务，其余取消（翻页后可直接用上超分图）
    this.retainSrQueueForSlots();
    this.refreshSlotSources();
    // 当前页优先解码/超分，其次下一页预取，最后上一页
    const slots: number[] = [0, 1, -1];
    for (const slot of slots) {
      this.ensurePixelMap(this.imageForSlot(slot));
    }
  }

  /** 图片请求头：书源漫画带随行头（防盗链 Referer 等）；普通漫画空头。 */
  private pixelRequestHeaders(url: string): Record<string, string> {
    return this.legadoCtx !== null ? this.legadoCtx.imageHeadersFor(url) : {};
  }

  /** 预解码单图（缓存/在途去重；失败记录 + 日志 + 一次性 toast 诊断，可重试）。 */
  private ensurePixelMap(url: string): void {
    if (url.length === 0) {
      return;
    }
    if (this.pixelCache.has(url)) {
      // 已解码页也检查超分：磁盘缓存命中需静默替换、开关运行中开启需补发当前槽位请求
      const existing: image.PixelMap | undefined = this.pixelCache.get(url);
      if (existing !== undefined) {
        this.requestSuperRes(url, existing);
      }
      return;
    }
    if (this.pixelInflight.has(url)) {
      return;
    }
    this.pixelInflight.add(url);
    ComicPage.fetchPixelMap(url, this.pixelRequestHeaders(url)).then((map: image.PixelMap) => {
      this.pixelInflight.delete(url);
      if (this.disposed) {
        this.releasePixelMapQuietly(map);
        return;
      }
      this.pixelFailed.delete(url);
      this.pixelCache.set(url, map);
      this.pixelOrder.push(url);
      this.trimPixelCache();
      this.refreshSlotSources();
      // 邻页预载完成：收起「加载中」提示（用户可直接再翻）
      this.flipWaiting = false;
      // 像素图就绪后切入超分管线（仅翻页模式；滚动模式分支不动）
      this.requestSuperRes(url, map);
    }).catch((error: BusinessError) => {
      this.pixelInflight.delete(url);
      if (this.disposed) {
        return;
      }
      this.pixelFailed.add(url);
      // 预载失败也收起提示（翻页已放行走 URL 兜底，不再假装加载中）
      this.flipWaiting = false;
      hilog.error(0x0000, FQ_COMIC_TAG, 'fetchPixelMap failed: %{public}s code=%{public}d message=%{public}s',
        url, error.code, error.message);
      // 日志页留痕（hilog 在真机上不易取，排障时看应用内日志）
      FqLog.w('comic', `图片加载失败 code=${error.code} ${error.message} url=${url.length > 180
        ? url.substring(0, 180) : url}`);
      // 书源漫画本地缓存解码失败（历史缓存曾把非图片响应当图存盘）：删除该话缓存，
      // 下次进入按在线重新拉取，避免一直读坏文件（番茄源缓存不动，行为保持原样）
      if (url.startsWith('file://') && this.legadoCtx !== null) {
        const current: FqChapter | undefined = this.chapters[this.chapterIndex];
        if (current !== undefined) {
          FqComicCacheStore.removeChapter(FqComicCacheStore.key(this.bookId, current.itemId));
          FqLog.w('comic', `已清理坏图片缓存 chapter=${current.title}`);
        }
      }
      if (!this.decodeFailToastShown) {
        this.decodeFailToastShown = true;
        promptAction.showToast({ message: '图片预载失败，已回退在线加载', duration: 2000 });
      }
    });
  }

  /** 翻页目标页图源是否就绪（FqComicFlip canTurn 门禁）：
   *  已解码 / 无图 / 曾失败（回退 URL 兜底）→ 放行；未就绪 → 拒绝并触发预解码。 */
  private flipTargetReady(isNext: boolean): boolean {
    const url: string = this.imageForSlot(isNext ? 1 : -1);
    if (url.length === 0 || this.pixelCache.has(url) || this.pixelFailed.has(url)) {
      return true;
    }
    // 目标页未解码：亮「加载中」提示并触发预解码，就绪后用户再翻
    this.flipWaiting = true;
    this.ensurePixelMap(url);
    return false;
  }

  /** 下载并解码网络图片（http → ArrayBuffer → ImageSource → PixelMap）；
   *  本地离线图片（file://）直接读盘解码，不走网络。 */
  private static async fetchPixelMap(url: string,
    headers: Record<string, string> = {}): Promise<image.PixelMap> {
    if (url.startsWith('file://')) {
      return ComicPage.fetchLocalPixelMap(url.substring('file://'.length));
    }
    const client: http.HttpRequest = http.createHttp();
    try {
      const response: http.HttpResponse = await client.request(url, {
        method: http.RequestMethod.GET,
        expectDataType: http.HttpDataType.ARRAY_BUFFER,
        usingCache: true,
        connectTimeout: 15000,
        readTimeout: 30000,
        header: headers,
      });
      if (response.responseCode < 200 || response.responseCode >= 300) {
        throw new Error(`HTTP ${response.responseCode}`);
      }
      const result: string | Object | ArrayBuffer = response.result;
      if (!(result instanceof ArrayBuffer)) {
        throw new Error('图片数据格式异常');
      }
      const source: image.ImageSource = image.createImageSource(result);
      const map: image.PixelMap = await source.createPixelMap();
      source.release();
      return map;
    } finally {
      client.destroy();
    }
  }

  /** 本地图片解码（读盘 → ImageSource → PixelMap）。 */
  private static async fetchLocalPixelMap(path: string): Promise<image.PixelMap> {
    const file: fs.File = fs.openSync(path, fs.OpenMode.READ_ONLY);
    try {
      const stat: fs.Stat = fs.statSync(path);
      const buffer: ArrayBuffer = new ArrayBuffer(stat.size);
      fs.readSync(file.fd, buffer);
      const source: image.ImageSource = image.createImageSource(buffer);
      const map: image.PixelMap = await source.createPixelMap();
      source.release();
      return map;
    } finally {
      fs.closeSync(file);
    }
  }

  /** LRU 淘汰超限条目（当前三槽位在用条目跳过；上限 12 张约 60-80MB 解码内存，
   *  减少快翻场景邻图淘汰后的回退重解码）。 */
  private trimPixelCache(): void {
    const cap: number = 12;
    while (this.pixelOrder.length > cap) {
      let evicted: boolean = false;
      for (let index: number = 0; index < this.pixelOrder.length; index++) {
        const url: string = this.pixelOrder[index];
        if (this.urlInUse(url)) {
          continue;
        }
        this.pixelOrder.splice(index, 1);
        const map: image.PixelMap | undefined = this.pixelCache.get(url);
        this.pixelCache.delete(url);
        if (map !== undefined) {
          this.releasePixelMapQuietly(map);
        }
        evicted = true;
        break;
      }
      if (!evicted) {
        break;
      }
    }
  }

  /** URL 是否被当前三槽位显示（淘汰保护）。 */
  private urlInUse(url: string): boolean {
    return this.imageForSlot(-1) === url || this.imageForSlot(0) === url || this.imageForSlot(1) === url;
  }

  private releasePixelMapQuietly(map: image.PixelMap): void {
    try {
      map.release();
    } catch (error) {
      // 释放失败忽略
    }
  }

  /** 释放全部预解码图片（页面销毁）。 */
  private releasePixelCache(): void {
    this.cancelSrSweep();
    this.pixelCache.forEach((map: image.PixelMap): void => {
      this.releasePixelMapQuietly(map);
    });
    this.pixelCache.clear();
    this.pixelOrder = [];
    this.pixelInflight.clear();
    this.pixelFailed.clear();
    this.srPendingUrls.clear();
    this.srAppliedUrls.clear();
  }

  // ---------------------------------------------------------------------------
  // 超分增强（端侧 AI 4 倍超分；翻页模式走槽位管线带扫描动效，滚动模式换源直显）
  // ---------------------------------------------------------------------------

  /** 翻页令牌切换：代际递增（结果回传判定用）+ 取消在途扫描动效；队列取舍见 retainSrQueueForSlots / clearSrQueue。 */
  private beginSrTurn(): void {
    this.srTurnToken += 1;
    fqComicSuperRes.setActiveToken(this.srTurnToken);
    this.cancelSrSweep();
  }

  /** 对当前三槽位已解码页发起超分（当前页优先；下一页由槽位预载自然带入）。 */
  private superResSlots(): void {
    if (this.comicFlipIndex === 2 || !this.srEnabled || !fqComicSuperRes.isSupported()) {
      return;
    }
    const slots: number[] = [0, 1, -1];
    for (const slot of slots) {
      const url: string = this.imageForSlot(slot);
      if (url.length === 0) {
        continue;
      }
      const map: image.PixelMap | undefined = this.pixelCache.get(url);
      if (map !== undefined) {
        this.requestSuperRes(url, map);
      }
    }
  }

  /** 上下滚动模式：为可见区间+下一张发起超分；已有磁盘缓存的直接换源（无动效）。 */
  private superResScrollWindow(first: number, last: number): void {
    if (!this.srEnabled || !fqComicSuperRes.isSupported() || this.bookId.length === 0) { return; }
    const total: number = this.verticalSource.totalCount();
    const end: number = Math.min(last + 1, total - 1);
    for (let i = first; i <= end; i++) {
      if (i < 0 || i >= total) { continue; }
      const item: FqComicImageItem | undefined = this.verticalSource.getData(i);
      if (item === undefined || item.url.length === 0) { continue; }
      if (item.srPath.length > 0 || this.srAppliedUrls.has(item.url) || this.srPendingUrls.has(item.url)) { continue; }
      const cachedPath: string = fqComicSuperRes.cachedPathFor(this.bookId, item.url);
      if (cachedPath.length > 0) {
        // 磁盘已有 SR 缓存：读文件尺寸后直接换源，不占 NPU 队列
        this.srAppliedUrls.add(item.url);
        this.applyScrollSrPath(i, item, cachedPath);
        if (item.url === this.verticalCurrentUrl) {
          this.playScrollSrSheenOnce();
        }
        continue;
      }
      this.requestScrollSr(i, item);
    }
  }

  /** 滚动模式换源：写 item.srPath 并通知对应条目刷新（item 已不在源中则跳过）。 */
  private applyScrollSrPath(index: number, item: FqComicImageItem, path: string): void {
    if (this.verticalSource.getData(index) !== item) { return; }
    item.srPath = path;
    if (item.srFileW <= 0) {
      // 无尺寸信息（仅缓存直换且未读过文件尺寸时）：异步补读文件尺寸后刷新
      this.fillSrFileDims(index, item, path);
      return;
    }
    this.verticalSource.changeAt(index);
  }

  /** 异步读取 SR 缓存文件尺寸（滚动模式缓存直换路径用）。 */
  private fillSrFileDims(index: number, item: FqComicImageItem, path: string): void {
    fqComicSuperRes.readImageSize(path).then((size: FqComicImageSize | null): void => {
      if (size === null || this.disposed || this.verticalSource.getData(index) !== item
        || item.srPath !== path) { return; }
      item.srFileW = size.width;
      item.srFileH = size.height;
      this.verticalSource.changeAt(index);
    }).catch((): void => {});
  }

  /** 滚动模式单图超分请求：原图解码（超限等比缩到长边 2040，让 SR 输入合法化避免内部 1024 缩水）→ 入队。 */
  private requestScrollSr(index: number, item: FqComicImageItem): void {
    this.srPendingUrls.add(item.url);
    const token: number = this.srTurnToken;
    fqComicSuperRes.decodeInputWithinLimit(item.url, 2040).then((input: image.PixelMap | null): void => {
      if (input === null) {
        this.srPendingUrls.delete(item.url);
        return;
      }
      const info: image.ImageInfo = input.getImageInfoSync();
      item.srFileW = info.size.width * 4;
      item.srFileH = info.size.height * 4;
      fqComicSuperRes.request(this.bookId, item.url, input, token).then((result: FqComicSrResult | null): void => {
        this.srPendingUrls.delete(item.url);
        try { input.release(); } catch (e) { /* 释放失败忽略 */ }
        if (this.disposed || result === null) { return; }
        this.onScrollSrResult(index, item, result.path);
      }).catch((): void => {
        this.srPendingUrls.delete(item.url);
      });
    }).catch((): void => {
      this.srPendingUrls.delete(item.url);
    });
  }

  /** 滚动模式结果处理：只换源不动效；item 已不在源中则仅视为落缓存（下次滚动预填命中）。 */
  private onScrollSrResult(index: number, item: FqComicImageItem, path: string): void {
    if (!this.srEnabled) {
      // 开关已关闭：在途任务结果只落磁盘缓存，不再换源
      return;
    }
    this.srAppliedUrls.add(item.url);
    this.srAppliedTick += 1;
    if (this.verticalSource.getData(index) !== item) { return; }
    item.srPath = path;
    this.verticalSource.changeAt(index);
    // 当前可见页超分上屏：主题色光带扫一次（只扫一次；预取邻图静默换源不扫光）
    if (item.url === this.verticalCurrentUrl) {
      this.playScrollSrSheenOnce();
    }
  }

  /** 像素图就绪挂钩：命中磁盘缓存静默替换，未命中入串行队列（当前页/下一页 token 管理）。 */
  private requestSuperRes(url: string, input: image.PixelMap): void {
    if (this.comicFlipIndex === 2 || !this.srEnabled || !fqComicSuperRes.isSupported()) {
      return;
    }
    if (url.length === 0 || this.bookId.length === 0) {
      return;
    }
    if (this.srAppliedUrls.has(url) || this.srPendingUrls.has(url)) {
      return;
    }
    this.srPendingUrls.add(url);
    const requestToken: number = this.srTurnToken;
    fqComicSuperRes.request(this.bookId, url, input, requestToken)
      .then((result: FqComicSrResult | null): void => {
        this.srPendingUrls.delete(url);
        if (this.disposed || result === null) {
          return;
        }
        this.onSuperResResult(url, result);
      })
      .catch((): void => {
        this.srPendingUrls.delete(url);
      });
  }

  /** 结果处理：离开槽位只落缓存不替换；缓存命中或非当前槽位静默替换；当前槽位（含翻页接手的预取任务）扫光一次。 */
  private onSuperResResult(url: string, result: FqComicSrResult): void {
    if (!this.srEnabled) {
      // 开关已关闭：在途任务结果只落磁盘缓存，不再上屏
      return;
    }
    if (this.comicFlipIndex === 2) {
      // 滚动模式：无扫描动效；条目可能在源中任意位置，按 url 重新定位
      this.srAppliedUrls.add(url);
      this.srAppliedTick += 1;
      for (let i = 0; i < this.verticalSource.totalCount(); i++) {
        const item: FqComicImageItem | undefined = this.verticalSource.getData(i);
        if (item !== undefined && item.url === url) {
          if (this.verticalSource.getData(i) === item) {
            item.srPath = result.path;
            this.verticalSource.changeAt(i);
          }
          break;
        }
      }
      return;
    }
    if (!this.urlInUse(url)) {
      return;
    }
    if (url !== this.imageForSlot(0)) {
      this.applySuperResSilently(url, result.path);
      return;
    }
    // 当前页：无论是否命中磁盘缓存都走上屏流程（本次开启后的首次由 startSrSweep 判定做对比揭示）
    this.startSrSweep(url, result.path);
  }

  /** 静默替换：解码显示位图后直接换槽位源（无动效）；离开槽位则释放。 */
  private applySuperResSilently(url: string, path: string): void {
    fqComicSuperRes.decodeForDisplay(path).then((srMap: image.PixelMap | null): void => {
      if (srMap === null) {
        return;
      }
      if (this.disposed || !this.srEnabled || this.srAppliedUrls.has(url)) {
        this.releasePixelMapQuietly(srMap);
        return;
      }
      if (!this.urlInUse(url)) {
        this.releasePixelMapQuietly(srMap);
        return;
      }
      this.commitSuperResMap(url, srMap);
    }).catch((): void => {
    });
  }

  /** 超分结果上屏（当前页）：本次开启后的首次结果走对比揭示扫光（不管有没有磁盘缓存命中），
   *  已揭示过 / 翻页已离开则静默替换。 */
  private startSrSweep(url: string, path: string): void {
    fqComicSuperRes.decodeForDisplay(path).then((srMap: image.PixelMap | null): void => {
      if (srMap === null) {
        return;
      }
      if (this.disposed || this.srAppliedUrls.has(url)) {
        this.releasePixelMapQuietly(srMap);
        return;
      }
      if (!this.srEnabled) {
        // 开关已关闭：解码位图直接丢弃
        this.releasePixelMapQuietly(srMap);
        return;
      }
      if (url !== this.imageForSlot(0)) {
        // 翻页已离开当前槽位：仍在槽位可静默替换，否则释放（不扫光）
        if (this.urlInUse(url)) {
          this.commitSuperResMap(url, srMap);
        } else {
          this.releasePixelMapQuietly(srMap);
        }
        return;
      }
      if (this.srSheenConsumed) {
        // 本次开启已揭示过一次：后续（翻页等）静默替换，不再扫光
        this.commitSuperResMap(url, srMap);
        return;
      }
      this.startSrReveal(url, srMap);
    }).catch((): void => {
    });
  }

  /** 对比揭示扫光：主画面保持原图，SR 位图按进度从左到右裁剪盖出（未扫到是原图、扫过是超分图），
   *  主题色光带同步右移；扫满后提交 SR 位图并撤下揭示层。 */
  private startSrReveal(url: string, srMap: image.PixelMap): void {
    this.srSheenConsumed = true;
    this.cancelSrSweep();
    this.srSweepOverlayMap = srMap;
    this.srSweepProgress = 0;
    this.srSheenActive = true;
    const startAt: number = Date.now();
    this.srRevealTimer = setInterval((): void => {
      if (this.disposed) {
        this.cancelSrSweep();
        return;
      }
      const elapsed: number = Date.now() - startAt;
      const progress: number = Math.min(1, elapsed / FQ_SR_SWEEP_MS);
      this.srSweepProgress = progress;
      if (progress >= 1) {
        this.finishSrReveal(url, srMap);
      }
    }, FQ_SR_SWEEP_INTERVAL);
  }

  /** 揭示完成：撤下光带与揭示层，把 SR 位图提交为槽位主图（原图安全释放）；
   *  若期间翻页/关开关/已超分则释放未提交的 SR 位图（磁盘缓存仍在）。 */
  private finishSrReveal(url: string, srMap: image.PixelMap): void {
    if (this.srRevealTimer >= 0) {
      clearInterval(this.srRevealTimer);
      this.srRevealTimer = -1;
    }
    this.srSheenActive = false;
    this.srSweepOverlayMap = null;
    this.srSweepProgress = 0;
    if (this.disposed || !this.srEnabled || this.srAppliedUrls.has(url) || url !== this.imageForSlot(0)) {
      this.releasePixelMapQuietly(srMap);
      return;
    }
    this.commitSuperResMap(url, srMap);
  }

  /** 槽位替换为 SR 显示位图：pixelCache 同步更新该 url 映射并安全释放原位图。 */
  private commitSuperResMap(url: string, srMap: image.PixelMap): void {
    const old: image.PixelMap | undefined = this.pixelCache.get(url);
    this.pixelCache.set(url, srMap);
    this.srAppliedUrls.add(url);
    this.srAppliedTick += 1;
    this.refreshSlotSources();
    if (old !== undefined && old !== srMap) {
      this.releasePixelMapQuietly(old);
    }
  }

  /** 当前页是否已超分（读 tick 建立渲染依赖；Set 非响应式靠计数触发刷新）。 */
  private srAppliedNow(): boolean {
    const _tick: number = this.srAppliedTick;
    if (this.comicFlipIndex === 2) {
      return this.verticalCurrentUrl.length > 0 && this.srAppliedUrls.has(this.verticalCurrentUrl);
    }
    return this.srAppliedUrls.has(this.imageForSlot(0));
  }

  /** 滚动模式：本次开启超分后的首次当前可见页换源，主题色光带单次扫过；扫过即消费。 */
  private playScrollSrSheenOnce(): void {
    if (this.srSheenConsumed || this.disposed) {
      return;
    }
    this.srSheenConsumed = true;
    if (this.srSheenTimer >= 0) {
      clearTimeout(this.srSheenTimer);
      this.srSheenTimer = -1;
    }
    this.srSheenActive = true;
    this.srSheenTimer = setTimeout((): void => {
      this.srSheenTimer = -1;
      this.srSheenActive = false;
    }, FQ_SR_SWEEP_MS + FQ_SR_SHEEN_HOLD_MS);
  }

  /** 取消在途对比揭示（翻页/关开关/离页时撤下光带与揭示层，并释放未提交的 SR 位图）。 */
  private cancelSrSweep(): void {
    if (this.srRevealTimer >= 0) {
      clearInterval(this.srRevealTimer);
      this.srRevealTimer = -1;
    }
    if (this.srSheenTimer >= 0) {
      clearTimeout(this.srSheenTimer);
      this.srSheenTimer = -1;
    }
    this.srSheenActive = false;
    const overlay: image.PixelMap | null = this.srSweepOverlayMap;
    this.srSweepOverlayMap = null;
    this.srSweepProgress = 0;
    if (overlay !== null) {
      this.releasePixelMapQuietly(overlay);
    }
  }

  /** 槽位图所属章下标（-1 无章）。 */
  private slotChapterIndex(slot: number): number {
    const index: number = this.pageIndex + slot;
    if (index >= 0 && index < this.curImages.length) {
      return this.chapterIndex;
    }
    if (index < 0) {
      return this.pageIndex > 0 ? this.chapterIndex
        : (this.prevImages.length > 0 ? this.chapterIndex - 1 : -1);
    }
    return this.pageIndex + 1 < this.curImages.length ? this.chapterIndex
      : (this.nextImages.length > 0 ? this.chapterIndex + 1 : -1);
  }

  /** 槽位图在所属章内的图片下标（-1 无图）。 */
  private slotImageInChapter(slot: number): number {
    const index: number = this.pageIndex + slot;
    if (index >= 0 && index < this.curImages.length) {
      return index;
    }
    if (index < 0) {
      return this.prevImages.length > 0 ? this.prevImages.length - 1 : -1;
    }
    return this.nextImages.length > 0 ? 0 : -1;
  }

  /** 槽位所属章图片总数（0 无图）。 */
  private slotChapterImageCount(slot: number): number {
    const chapter: number = this.slotChapterIndex(slot);
    if (chapter === this.chapterIndex) {
      return this.curImages.length;
    }
    if (chapter === this.chapterIndex - 1) {
      return this.prevImages.length;
    }
    if (chapter === this.chapterIndex + 1) {
      return this.nextImages.length;
    }
    return 0;
  }

  /** 槽位所属章标题。 */
  private slotChapterTitle(slot: number): string {
    const chapter: number = this.slotChapterIndex(slot);
    const item: FqChapter | undefined = this.chapters[chapter];
    return item !== undefined ? item.title : '';
  }

  /** 槽位眉页：章节名（菜单弹出淡出；空槽位/横屏不渲染，随仿真截图卷曲）。 */
  @Builder
  private slotHeader(slot: number) {
    if (!this.menuVisible && !this.isLandscapeNow() && this.slotChapterIndex(slot) >= 0) {
      Text(this.slotChapterTitle(slot))
        .fontColor(FQ_COMIC_TEXT)
        .fontSize(14)
        .opacity(0.5)
        .maxLines(1)
        .width('100%')
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .padding({ left: 20, right: 20 })
        .hitTestBehavior(HitTestMode.None)
        .transition(TransitionEffect.OPACITY.animation({ duration: 300 }))
    }
  }

  /** 槽位眉脚：左时钟+电量图标，右章内图序（菜单弹出淡出；横屏不渲染，随仿真截图卷曲）。 */
  @Builder
  private slotFooter(slot: number) {
    if (!this.menuVisible && !this.isLandscapeNow() && this.slotChapterIndex(slot) >= 0) {
      Row({ space: 5 }) {
        TextClock()
          .format('HH:mm')
          .fontColor(FQ_COMIC_TEXT)
          .fontSize(12)
          .opacity(0.5)
        SymbolGlyph(this.batteryIcon())
          .fontSize(14)
          .fontColor([FQ_COMIC_TEXT])
          .opacity(0.5)
        Blank()
        Text(this.slotFooterPages(slot))
          .fontColor(FQ_COMIC_TEXT)
          .fontSize(12)
          .opacity(0.5)
          .maxLines(1)
      }
      .alignItems(VerticalAlign.Center)
      .width('100%')
      .padding({ left: 20, right: 20 })
      .hitTestBehavior(HitTestMode.None)
      .transition(TransitionEffect.OPACITY.animation({ duration: 300 }))
    }
  }

  /** 眉脚章内图序：第N张/共M张。 */
  private slotFooterPages(slot: number): string {
    const count: number = this.slotChapterImageCount(slot);
    const image: number = this.slotImageInChapter(slot);
    if (count <= 0 || image < 0) {
      return '';
    }
    return `${image + 1}/${count}`;
  }

  private flipHasPrev(): boolean {
    return this.pageIndex > 0 || (this.chapterIndex > 0 && this.prevImages.length > 0);
  }

  private flipHasNext(): boolean {
    return this.pageIndex + 1 < this.curImages.length
      || (this.chapterIndex + 1 < this.totalChapters && this.nextImages.length > 0);
  }

  /** 翻页完成：章内翻图或跨章切换（邻章已预载时无缝，未就绪回退整章加载）。 */
  private onFlipTurn(isNext: boolean): void {
    this.beginSrTurn();
    this.flipWaiting = false;
    if (isNext) {
      if (this.pageIndex + 1 < this.curImages.length) {
        this.pageIndex += 1;
        this.saveProgressNow();
      } else if (this.nextImages.length > 0) {
        this.markChapterRead(this.chapterIndex);
        this.switchToChapter(this.nextImages, this.chapterIndex + 1, 0);
      } else if (this.chapterIndex + 1 < this.totalChapters) {
        this.markChapterRead(this.chapterIndex);
        this.openChapter(this.chapterIndex + 1, '');
      }
    } else {
      if (this.pageIndex - 1 >= 0) {
        this.pageIndex -= 1;
        this.saveProgressNow();
      } else if (this.prevImages.length > 0) {
        const lastIndex: number = Math.max(0, this.prevImages.length - 1);
        this.switchToChapter(this.prevImages, this.chapterIndex - 1, lastIndex);
      } else if (this.chapterIndex > 0) {
        this.openChapter(this.chapterIndex - 1, '');
      }
    }
    this.preloadVisiblePixels();
  }

  /** 邻章无缝切换（预载就绪后的跨章翻页路径；旧章图片顺势转为反向邻章）。 */
  private switchToChapter(targetImages: string[], targetChapter: number, pageIndex: number): void {
    const oldImages: string[] = this.curImages;
    const goingNext: boolean = targetChapter > this.chapterIndex;
    this.curImages = targetImages;
    this.chapterIndex = targetChapter;
    this.pageIndex = pageIndex;
    if (goingNext) {
      this.prevImages = oldImages;
      this.nextImages = [];
    } else {
      this.nextImages = oldImages;
      this.prevImages = [];
    }
    this.saveProgressNow();
    this.preloadVisiblePixels();
    this.preloadNeighbors(this.loadToken);
  }

  // ---------------------------------------------------------------------------
  // 上下滚动模式（webtoon）
  // ---------------------------------------------------------------------------

  /** 上下滚动模式正文：整章图片连续纵向滚动，滚到章尾自动追加下一话。 */
  @Builder
  private VerticalBody() {
    Column() {
      List({ scroller: this.verticalScroller }) {
        LazyForEach(this.verticalSource, (item: FqComicImageItem) => {
          ListItem() {
            if (item.srPath.length > 0 && item.srFileW > 0 && item.srFileH > 0) {
              Image(`file://${item.srPath}`)
                .sourceSize({
                  width: Math.min(item.srFileW, FQ_SR_SCROLL_DECODE_MAX_W),
                  height: Math.max(1, Math.round(item.srFileH * Math.min(item.srFileW, FQ_SR_SCROLL_DECODE_MAX_W) / item.srFileW))
                })
                .width('100%')
                .objectFit(ImageFit.Contain)
                .draggable(false)
            } else {
              Image(item.url)
                .width('100%')
                .objectFit(ImageFit.Contain)
                .draggable(false)
            }
          }
        }, (item: FqComicImageItem): string => `${item.chapterIndex}_${item.imageIndex}`, { memoryOptimizationStrategy: LazyForEachMemOptStrategy.ENABLE_AUTO_CACHE_OPTIMIZATION })
      }
      .width('100%')
      .layoutWeight(1)
      .scrollBar(BarState.Off)
      .cachedCount(4)
      .onScrollIndex((first: number, last: number): void => {
        this.onVerticalScrollIndex(first, last);
      })
      .onReachEnd((): void => {
        this.onVerticalReachEnd();
      })
      .onClick((event: ClickEvent): void => {
        this.onVerticalTap(event.x);
      })

      if (this.verticalAppending) {
        Row({ space: 8 }) {
          CommonLoading({ sizeValue: 18, loadColor: FQ_COMIC_TEXT })
          Text('正在加载下一话')
            .fontSize(12)
            .fontColor(FQ_COMIC_TEXT)
            .opacity(0.6)
        }
        .width('100%')
        .height(44)
        .justifyContent(FlexAlign.Center)
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor(FQ_COMIC_BG)
    // 退出转场内容收起：整树不参与布局与绘制，出页只剩 CommonNav 纯色底
    // （FQ_COMIC_BG 一致），转场渲染开销降到最低；页面随即销毁，不涉恢复。
    .visibility(this.exitContentCollapsed ? Visibility.None : Visibility.Visible)
  }

  /** 上下滚动模式重建：当前章图片入源并定位（startImage 章内图下标）。 */
  private buildVertical(startImage: number): void {
    this.verticalSource.reset();
    this.verticalEndedToastOnce = false;
    const images: string[] = this.curImages;
    for (let i: number = 0; i < images.length; i++) {
      this.verticalSource.append(new FqComicImageItem(this.chapterIndex, i, images[i]));
    }
    this.verticalMaxChapter = this.chapterIndex;
    this.prefetchNextVerticalChapter();
    const target: number = Math.min(Math.max(0, startImage), Math.max(0, images.length - 1));
    setTimeout((): void => {
      if (this.verticalSource.totalCount() > target) {
        this.verticalScroller.scrollToIndex(target, false);
      }
    }, 50);
  }

  /** 滚动位置 → 阅读进度（首可见条目所属章/图，驱动目录定位与进度持久化）。 */
  private onVerticalScrollIndex(first: number, last: number): void {
    if (first < 0 || first >= this.verticalSource.totalCount()) {
      return;
    }
    const item: FqComicImageItem = this.verticalSource.getData(first);
    this.verticalCurrentUrl = item.url;
    this.superResScrollWindow(first, last);
    if (item.chapterIndex !== this.chapterIndex || item.imageIndex !== this.pageIndex) {
      const chapterChanged: boolean = item.chapterIndex !== this.chapterIndex;
      if (item.chapterIndex > this.chapterIndex) {
        // 上下滚动滚进后话 = 前话已整话读过
        this.markChapterRead(this.chapterIndex);
      }
      this.chapterIndex = item.chapterIndex;
      this.pageIndex = item.imageIndex;
      this.saveProgressNow();
      if (chapterChanged) {
        // 滚进新话 = 源中已含新话，仅跨话时提前追加下下话（保持一话预取余量）
        this.prefetchNextVerticalChapter();
      }
    }
  }

  /** 滚到已载内容末尾：兜底重试追加下一话（预取失败/未完成时）；无下话提示一次。 */
  private onVerticalReachEnd(): void {
    if (this.verticalAppending || this.loadingState) {
      return;
    }
    const nextIndex: number = this.verticalMaxChapter + 1;
    if (nextIndex >= this.totalChapters) {
      if (!this.verticalEndedToastOnce) {
        this.verticalEndedToastOnce = true;
        promptAction.showToast({ message: '已经是最后一话了', duration: 1500 });
      }
      return;
    }
    this.appendVerticalChapter(nextIndex, false);
  }

  /** 上下滚动提前追加下一话入源（话尾整屏翻页有内容可滚，不因余量不足被截成半屏）。 */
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
      const images: string[] = await this.fetchChapterImages(index);
      if (token !== this.loadToken) {
        return;
      }
      for (let i: number = 0; i < images.length; i++) {
        this.verticalSource.append(new FqComicImageItem(index, i, images[i]));
      }
      this.verticalMaxChapter = Math.max(this.verticalMaxChapter, index);
    } catch (error) {
      if (!silent) {
        promptAction.showToast({ message: fqErrorMessage(error), duration: 1500 });
      }
    }
    this.verticalAppending = false;
  }

  // ---------------------------------------------------------------------------
  // 行为（对齐 ReaderPage）
  // ---------------------------------------------------------------------------

  /** ReadBar 悬浮工具条分发：目录 / 设置 / 上一话 / 下一话。 */
  private onReadBarAction(key: string): void {
    if (key === '目录') {
      this.openSheet();
    } else if (key === '设置') {
      DialogManager.OpenDialog('漫画设置');
    } else if (key === '上一章') {
      this.openPrev();
    } else if (key === '下一章') {
      this.openNext();
    }
  }

  // ---------------------------------------------------------------------------
  // 书签（标题栏「书签」：当前页收藏 / 列表跳转 / 删除；仿真/覆盖下拉快捷添加删除）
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

  /** 当前阅读位置（进度同款编码）：'img:章内图下标'（翻页/垂直均取 pageIndex）。 */
  private currentDomPos(): string {
    if (this.pageIndex < 0 || this.pageIndex >= this.curImages.length) {
      return '';
    }
    return `img:${this.pageIndex}`;
  }

  /** 当前页书签 key（bookId|chapterItemId|img:N；空 = 位置未就绪）。 */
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
   *  bookmarkItems 在每次增删后整体替换，pageIndex 变化亦会触发重算。 */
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
   *  章界邻页（邻话预载图）按所属话算 key；章内按本章算。 */
  private slotBookmarked(slot: number): boolean {
    const index: number = this.pageIndex + slot;
    let chapterIndex: number = this.chapterIndex;
    let imageIndex: number = -1;
    if (index >= 0 && index < this.curImages.length) {
      imageIndex = index;
    } else if (index < 0) {
      if (this.prevImages.length > 0) {
        chapterIndex = this.chapterIndex - 1;
        imageIndex = this.prevImages.length - 1;
      }
    } else if (this.nextImages.length > 0) {
      chapterIndex = this.chapterIndex + 1;
      imageIndex = 0;
    }
    if (imageIndex < 0) {
      return false;
    }
    const chapter: FqChapter | undefined = this.chapters[chapterIndex];
    if (chapter === undefined) {
      return false;
    }
    const key: string = `${this.bookId}|${chapter.itemId}|img:${imageIndex}`;
    for (let i = 0; i < this.bookmarkItems.length; i++) {
      if (this.bookmarkItems[i].key === key) {
        return true;
      }
    }
    return false;
  }

  /** 添加当前页书签：正文未就绪提示；同位置已有提示；摘录 = 章内页序。 */
  private addBookmarkAtCurrent(): void {
    const domPos: string = this.currentDomPos();
    const chapter: FqChapter | undefined = this.chapters[this.chapterIndex];
    if (domPos.length === 0 || chapter === undefined) {
      promptAction.showToast({ message: '阅读位置尚未就绪', duration: 1500 });
      return;
    }
    const record: FqReaderBookmark = new FqReaderBookmark(this.bookId, this.chapterIndex,
      chapter.itemId, chapter.title, domPos, `第 ${this.pageIndex + 1} 页`, Date.now());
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
      for (let i = 0; i < this.chapters.length; i++) {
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

  /** 同章章内重定位：翻页/覆盖直接设图下标，上下滚动源内定位条目滚动。 */
  private repositionInsideChapter(domPos: string): void {
    if (this.curImages.length === 0) {
      return;
    }
    const target: number = this.restoreImageIndex(domPos, this.curImages.length);
    if (target === this.pageIndex) {
      return;
    }
    if (this.comicFlipIndex === 2) {
      // 源内定位所属章+图下标的条目（滚动回调自行更新进度）
      for (let i = 0; i < this.verticalSource.totalCount(); i++) {
        const item: FqComicImageItem = this.verticalSource.getData(i);
        if (item.chapterIndex === this.chapterIndex && item.imageIndex === target) {
          this.verticalScroller.scrollToIndex(i, true);
          break;
        }
      }
      return;
    }
    this.beginSrTurn();
    this.clearSrQueue();
    this.pageIndex = target;
    this.saveProgressNow();
    this.preloadVisiblePixels();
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
  // 下拉书签（仿真/覆盖翻页：FqComicFlip 竖直下拉，阈值 80vp、阻尼 0.7、上限 240）
  // ---------------------------------------------------------------------------

  /** 下拉书签启用：翻页容器挂载（仿真/覆盖）+ 正文就绪 + 无菜单遮挡。 */
  private flipPullEnabled(): boolean {
    return this.comicFlipIndex !== 2 && this.curImages.length > 0 && !this.loadingState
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

  /** 系统返回：先关漫评/目录半模态，再放行返回上一页。
   *  工具栏不在此拦截：左上角返回按钮点击即退出漫画页（对齐 fqapp），
   *  工具栏关闭走正文点击/菜单键。 */
  private handleBackPressed(): boolean {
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
    // 返回放行前先恢复系统状态栏，等窗口调用落地后再执行 pop（阅读页同款：
    // 避免状态栏显隐触发的 avoidAreaChange 落进 pop 转场中途，返回页标题栏/列表中途位移）。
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
      // 与阅读页同款：退出保留 pop 动画，重内容已在置位收起，转场出页只渲染纯色背景。
      NavPathUtils.pop();
    });
    return true;
  }

  /** 沉浸控制：阅读时隐藏系统状态栏，菜单呼出（标题栏/工具栏出现）时恢复。
   *  同时驱动音量键翻页拦截同步：菜单/半模态/开关任一变化即重算注册态。 */
  @Monitor('menuVisible', 'comicFlipIndex', 'volumeKeyPaging', 'sheetVisible',
    'commentSheetVisible', 'cacheSheetVisible', 'bookmarkSheetVisible')
  onComicOverlayChange(): void {
    // 状态栏隐藏延迟窗口（进场/返回转场）内不动状态栏，由 deferSystemBarHide 定时器统一收口
    // （阅读页同款：避免转场中途避让区塌陷导致底层书架上跳）。
    if (this.systemBarDeferTimer < 0) {
      this.applySystemBar(this.menuVisible);
    }
    this.syncVolumeKeyConsumer();
  }

  /** 音量键翻页拦截同步：仅页面在顶 + 开关开
   *  + 无菜单/半模态遮挡时消费音量上/下键（优先于系统音量）。 */
  private syncVolumeKeyConsumer(): void {
    const want: boolean = this.pageShown && this.volumeKeyPaging
      && !this.menuVisible && !this.sheetVisible && !this.commentSheetVisible
      && !this.cacheSheetVisible && !this.bookmarkSheetVisible;
    FqVolumeKeyPaging.sync(want, (): void => {
      this.onVolumeKey(false);
    }, (): void => {
      this.onVolumeKey(true);
    });
  }

  /** 音量键动作：分页模式（仿真/覆盖）走触区点击同款动画翻页，上下滚动模式整屏平滑滚动。 */
  private onVolumeKey(next: boolean): void {
    if (this.comicFlipIndex === 2) {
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
   *  滚动量 = 整屏窗口高，下限 200vp 防异常小值。 */
  private verticalScrollPage(next: boolean): void {
    const deltaVp: number = Math.max(200, this.screenHeightVp());
    this.getUIContext().animateTo({ duration: 300, curve: Curve.EaseOut }, (): void => {
      this.verticalScroller.scrollBy(0, next ? deltaVp : -deltaVp);
    });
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
   *  底层书架（实时绑 topRect）随之上跳；推迟到转场结束后再隐（阅读页同款）。 */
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

  /** 避让区高度（供 @Monitor 监听状态栏/手势条变化）。 */
  @Computed
  get avoidBottom(): number {
    return appState.bottomRect;
  }

  @Computed
  get avoidTop(): number {
    return appState.maxTopRect;
  }

  /** 避让区变化：更新翻页容器眉页/眉脚区高。 */
  @Monitor('avoidBottom', 'avoidTop')
  onAvoidAreaChange(): void {
    this.updateZones();
  }

  private updateZones(): void {
    // 横屏或关闭显示开关：无眉页/眉脚，图片按内容区全高全屏显示
    const landscape: boolean = this.isLandscapeNow();
    const hideZones: boolean = landscape || !this.comicShowHeaderFooter;
    // 眉页区 = 状态栏避让 + 22；眉脚区 = 手势条避让 + 15（基线对齐小说页 buildMetrics）
    this.headerZoneVp = hideZones ? 0 : Math.max(appState.maxTopRect, 32) + 22;
    this.footerZoneVp = hideZones ? 0 : appState.bottomRect + 15;
    const body: number = this.bodyHeightVp > 0 ? this.bodyHeightVp : this.screenHeightVp();
    // 图片定高 = 阅读体高 - 眉页/眉脚区高（随开关/横屏自动跟随，切开关图片尺寸正确重算）
    this.pagedImageHeightVp = body - this.headerZoneVp - this.footerZoneVp;
  }

  /** 当前是否横屏（窗口宽 > 高；旋转/小窗切换由 windowWidth/windowHeight 驱动）。 */
  private isLandscapeNow(): boolean {
    return this.windowWidth > this.windowHeight;
  }

  /** 内容区窗口纵坐标基线（vp，globalPosition.y；-1 = 未测）：
   *  标题栏收起（容器最靠上）时的位置，呼出下压按此差值上补偿。 */
  private bodyTopBaseVp: number = -1;

  /** 外层实测（onAreaChange）：
   *  - 高度基线（bodyHeightVp）：容器最大高（标题栏收起），内层阅读体按此定高，容器压缩不再重排；
   *  - 顶压补偿（bodyTopCompVp）= 当前窗口纵坐标 - 基线（globalPosition.y）：
   *    标题栏呼出把内容区整体下压 → 上移等量钉回窗口原位；底部压缩（ReadBar）不改变
   *    顶坐标 → 零补偿，仅靠定高保持不动。两类压缩均不产生图片位移。 */
  private onBodyAreaChange(area: Area): void {
    const heightVp: number = typeof area.height === 'number' ? area.height : 0;
    const topVp: number = typeof area.globalPosition.y === 'number' ? area.globalPosition.y : -1;
    if (heightVp <= 0) {
      return;
    }
    if (this.bodyHeightVp <= 0 || heightVp >= this.bodyHeightVp) {
      if (this.bodyHeightVp !== heightVp) {
        this.bodyHeightVp = heightVp;
        this.updateZones();
      }
    }
    if (topVp < 0) {
      return;
    }
    if (this.bodyTopBaseVp < 0 || topVp <= this.bodyTopBaseVp) {
      this.bodyTopBaseVp = topVp;
    }
    const comp: number = topVp - this.bodyTopBaseVp;
    this.bodyTopCompVp = comp > 0.5 ? comp : 0;
  }

  /** 窗口高（vp，含避让区整屏）。 */
  private screenHeightVp(): number {
    const displayData: display.Display = display.getDefaultDisplaySync();
    const density: number = displayData.densityPixels > 0 ? displayData.densityPixels : 1;
    return (appState.screenHeight > 0 ? appState.screenHeight : displayData.height) / density;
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

  /** 窗口尺寸变化：重置实测基线（onAreaChange 重新校准），更新眉页/眉脚区。 */
  @Monitor('windowWidth', 'windowHeight')
  onWindowSizeChange(): void {
    this.bodyHeightVp = 0;
    this.bodyTopCompVp = 0;
    this.bodyTopBaseVp = -1;
    this.updateZones();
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
    this.getUIContext().animateTo({ duration: 300 }, (): void => {
      this.menuVisible = !this.menuVisible;
    });
  }

  private openCommentSheet(): void {
    this.commentSheetVisible = true;
  }

  private onCommentSheetClose(): void {
    this.commentSheetVisible = false;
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
  // 设置（fqComicSettingsBus 桥接「漫画设置」弹窗）
  // ---------------------------------------------------------------------------

  /** 弹窗宿主在 Index：镜像翻页方式/屏幕方向/眉页眉脚设置并注册变更处理器（弹窗内容实时刷新）。 */
  private attachSettingsBus(): void {
    const st: FqReaderSettings = FqReaderStore.getSettings();
    fqComicSettingsBus.comicFlipIndex = this.comicFlipIndex;
    fqComicSettingsBus.screenOrientation = st.comicScreenOrientation;
    fqComicSettingsBus.showHeaderFooter = st.comicShowHeaderFooter;
    fqComicSettingsBus.srEnabled = st.comicSuperResolution;
    fqComicSettingsBus.headerOffsetVp = st.comicHeaderOffsetVp;
    fqComicSettingsBus.footerOffsetVp = st.comicFooterOffsetVp;
    fqComicSettingsBus.handler = {
      changeFlip: (index: number): void => {
        this.changeFlip(index);
      },
      changeScreenOrientation: (mode: number): void => {
        this.changeScreenOrientation(mode);
      },
      pageLayoutChange: (headerOffsetVp: number, footerOffsetVp: number): void => {
        this.changePageLayout(headerOffsetVp, footerOffsetVp);
      },
      showHeaderFooterChange: (show: boolean): void => {
        this.changeShowHeaderFooter(show);
      },
      srEnabledChange: (on: boolean): void => {
        this.changeSuperResolution(on);
      },
    };
  }

  /** 设置弹窗/侧边开关切换超分增强：持久化 + 总线镜像；开启时立即对当前页发起超分，关闭时取消在途。 */
  private changeSuperResolution(on: boolean): void {
    FqReaderStore.saveComicSuperResolution(on);
    this.srEnabled = on;
    fqComicSettingsBus.srEnabled = on;
    if (!on) {
      this.beginSrTurn();
      this.clearSrQueue();
      this.cancelSrSweep();
      // 撤销已上屏的 SR 显示，当前页恢复原图
      this.revertSuperResDisplay();
      return;
    }
    // 开启超分：重置扫光消费标记，本次开启后首次超分上屏扫光一次
    this.srSheenConsumed = false;
    fqComicSuperRes.probe().then((ok: boolean): void => {
      if (this.disposed) {
        return;
      }
      fqComicSettingsBus.srSupported = ok;
      if (ok && this.srEnabled) {
        if (this.comicFlipIndex === 2) {
          this.superResScrollCurrent();
        } else {
          this.superResSlots();
        }
      }
    });
  }

  /** 关闭超分时撤销已上屏的 SR 显示，恢复原图：
   *  滚动模式把已换源的条目恢复为原图 URL 直显；
   *  翻页模式保留当前 SR 画面，异步重解码原图后在 pixelCache 里原子替换（不降级 URL 分支，避免闪屏）。 */
  private revertSuperResDisplay(): void {
    // 滚动模式：已换源条目恢复原图 URL
    const total: number = this.verticalSource.totalCount();
    for (let i = 0; i < total; i++) {
      const item: FqComicImageItem | undefined = this.verticalSource.getData(i);
      if (item !== undefined && item.srPath.length > 0) {
        item.srPath = '';
        item.srFileW = 0;
        item.srFileH = 0;
        this.verticalSource.changeAt(i);
      }
    }
    this.srAppliedTick += 1;
    if (this.comicFlipIndex === 2) {
      this.srAppliedUrls.clear();
      return;
    }
    // 翻页模式：逐张重解码原图后替换缓存中的 SR 位图（替换完成前画面保持 SR 图，无空档）
    const revertUrls: string[] = Array.from(this.srAppliedUrls);
    for (const url of revertUrls) {
      const map: image.PixelMap | undefined = this.pixelCache.get(url);
      if (map !== undefined) {
        this.replaceSrWithOriginal(url, map);
      } else {
        this.srAppliedUrls.delete(url);
      }
    }
  }

  /** 关闭超分后恢复原图：异步解码原图，完成后把 pixelCache 中该 url 的 SR 位图原子替换为原图位图，
   *  期间槽位仍显示 SR 位图（PixelMap→PixelMap 同帧换绘），不会降级到 Image URL 分支造成闪屏。 */
  private replaceSrWithOriginal(url: string, srMap: image.PixelMap): void {
    ComicPage.fetchPixelMap(url, this.pixelRequestHeaders(url)).then((origMap: image.PixelMap): void => {
      if (this.disposed) {
        this.releasePixelMapQuietly(origMap);
        return;
      }
      const cur: image.PixelMap | undefined = this.pixelCache.get(url);
      if (cur !== srMap) {
        // 期间状态已变（重新开超分替换 / 换章清缓存）：放弃本次替换
        this.releasePixelMapQuietly(origMap);
        return;
      }
      this.pixelCache.set(url, origMap);
      this.srAppliedUrls.delete(url);
      this.srAppliedTick += 1;
      this.refreshSlotSources();
      // 延迟释放旧 SR 位图：等画布切到新位图后再释放，避免释放瞬间绘制已回收位图
      setTimeout((): void => {
        this.releasePixelMapQuietly(srMap);
      }, 0);
      if (this.srEnabled) {
        // 期间又重新开启超分：基于恢复的原图重新发起（磁盘缓存命中会静默换回 SR）
        this.requestSuperRes(url, origMap);
      }
    }).catch((error: BusinessError): void => {
      if (this.disposed) {
        return;
      }
      // 原图解码失败：保留当前 SR 画面，清掉超分标记（后续翻页/重进按常规链路处理）
      if (this.srAppliedUrls.delete(url)) {
        this.srAppliedTick += 1;
      }
      hilog.error(0x0000, FQ_COMIC_TAG, 'revert original decode failed: %{public}s code=%{public}d message=%{public}s',
        url, error.code, error.message);
    });
  }

  /** 滚动模式开启超分后立即对当前可见页发起（定位 verticalCurrentUrl 所在条目，含下一张预取）。 */
  private superResScrollCurrent(): void {
    const total: number = this.verticalSource.totalCount();
    for (let i = 0; i < total; i++) {
      const item: FqComicImageItem | undefined = this.verticalSource.getData(i);
      if (item !== undefined && item.url === this.verticalCurrentUrl) {
        this.superResScrollWindow(Math.max(0, i - 1), i);
        return;
      }
    }
  }

  /** 设置弹窗调整眉页/眉脚偏移：持久化 + 镜像 + 回写总线（translate 浮层实时生效，不重排图片）。 */
  private changePageLayout(headerOffsetVp: number, footerOffsetVp: number): void {
    FqReaderStore.saveComicPageLayout(headerOffsetVp, footerOffsetVp);
    const st: FqReaderSettings = FqReaderStore.getSettings();
    this.comicHeaderOffsetVp = st.comicHeaderOffsetVp;
    this.comicFooterOffsetVp = st.comicFooterOffsetVp;
    fqComicSettingsBus.headerOffsetVp = st.comicHeaderOffsetVp;
    fqComicSettingsBus.footerOffsetVp = st.comicFooterOffsetVp;
  }

  /** 设置弹窗切换眉页眉脚显示：持久化 + 镜像 + 区高/图片尺寸重算（区高在 0 与基准间切换）。 */
  private changeShowHeaderFooter(show: boolean): void {
    FqReaderStore.saveComicShowHeaderFooter(show);
    this.comicShowHeaderFooter = show;
    fqComicSettingsBus.showHeaderFooter = show;
    this.updateZones();
  }

  /**
   * 应用漫画屏幕方向：0 跟随系统（四向可转，受系统旋转锁定约束）/
   * 1 竖屏 / 2 横屏（左右两个横向方向都可旋转，受旋转锁定约束）；设置即时生效。
   */
  private applyScreenOrientation(mode: number): void {
    const clamped: number = Math.min(2, Math.max(0, Math.trunc(mode)));
    const target: window.Orientation = clamped === 1 ? window.Orientation.PORTRAIT
      : clamped === 2 ? window.Orientation.AUTO_ROTATION_LANDSCAPE_RESTRICTED
        : window.Orientation.AUTO_ROTATION_RESTRICTED;
    window.getLastWindow(getContext(this)).then((win: window.Window): void => {
      if (this.disposed) {
        return;
      }
      win.setPreferredOrientation(target).catch((_error: BusinessError): void => {
        // 方向切换失败不打断阅读
      });
    }).catch((_error: BusinessError): void => {
      // 取窗口失败忽略
    });
  }

  /** 离页还原系统默认方向（UNSPECIFIED，与播放页退出同款）。 */
  private restoreScreenOrientation(): void {
    window.getLastWindow(getContext(this)).then((win: window.Window): void => {
      win.setPreferredOrientation(window.Orientation.UNSPECIFIED).catch(
        (_error: BusinessError): void => {
          // 忽略
        });
    }).catch((_error: BusinessError): void => {
      // 忽略
    });
  }

  /** 设置弹窗切换屏幕方向：持久化 + 立即应用 + 回写总线。 */
  private changeScreenOrientation(mode: number): void {
    if (FqReaderStore.getSettings().comicScreenOrientation === mode) {
      return;
    }
    FqReaderStore.saveComicScreenOrientation(mode);
    this.applyScreenOrientation(mode);
    fqComicSettingsBus.screenOrientation = Math.min(2, Math.max(0, Math.trunc(mode)));
  }

  /** 切换翻页方式：0/1 仅换渲染模式，进出上下滚动模式时迁移阅读位置。 */
  private changeFlip(index: number): void {
    if (index === this.comicFlipIndex || index < 0 || index > 2) {
      return;
    }
    const prevMode: number = this.comicFlipIndex;
    this.beginSrTurn();
    this.clearSrQueue();
    this.comicFlipIndex = index;
    FqReaderStore.saveComicFlip(index);
    fqComicSettingsBus.comicFlipIndex = index;
    if (prevMode === 2) {
      // 上下 → 仿真/覆盖：缓存命中直接还原分页态，缺失回退整章重载
      this.restorePagedFromVertical();
    } else {
      // 仿真/覆盖 → 上下：当前章图片入源并定位
      this.buildVertical(this.pageIndex);
    }
  }

  /** 上下 → 分页：按当前滚动位置还原当前章分页态。 */
  private restorePagedFromVertical(): void {
    const images: string[] | undefined = this.chapterImageCache.get(this.chapterIndex);
    if (images === undefined || images.length === 0) {
      this.openChapter(this.chapterIndex, `img:${this.pageIndex}`);
      return;
    }
    this.curImages = images;
    if (this.pageIndex >= images.length) {
      this.pageIndex = Math.max(0, images.length - 1);
    }
    this.prevImages = [];
    this.nextImages = [];
    this.saveProgressNow();
    this.beginSrTurn();
    this.preloadVisiblePixels();
    this.preloadNeighbors(this.loadToken);
  }

  // ---------------------------------------------------------------------------
  // 加载
  // ---------------------------------------------------------------------------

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
      await FqBackend.get().start(getContext(this));
      // 书源漫画：目录自拉书源端点；番茄漫画走后端目录
      const chapters: FqChapter[] = this.legadoCtx !== null
        ? await this.legadoCtx.loadChapters()
        : await FqBackend.get().directoryChapters(this.bookId, fqKindToTab('manga'));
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
      // 阅读即基线：本次见到的总话数记入书架更新检测基准，并清「有更新」角标
      // （直接读不开详情页，详情缓存无种子，靠这里补基线）
      FqShelfUpdateStore.init(getContext(this));
      FqShelfUpdateStore.put('manga', this.bookId, chapters.length, false);
      const progress: FqReaderProgress = FqReaderStore.getProgress(this.bookId);
      let index: number = this.startChapterIndex;
      let domPos: string = '';
      if (index < 0 || index >= chapters.length) {
        index = progress.chapterIndex >= 0 && progress.chapterIndex < chapters.length
          ? progress.chapterIndex : 0;
        domPos = index === progress.chapterIndex ? progress.domPos : '';
      } else {
        // 分享链接指定话：按 dp 定位话内图片
        domPos = this.initialDomPos;
      }
      await this.openChapter(index, domPos);
    } catch (error) {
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
    this.beginSrTurn();
    this.clearSrQueue();
    hilog.info(0x0001, 'ComicPage', `openChapter index=${index} domPos=${domPos}`);
    this.menuVisible = false;
    this.onSheetClose();
    this.chapterIndex = index;
    this.loadingState = true;
    this.errorMsg = '';
    try {
      const images: string[] = await this.fetchChapterImages(index);
      if (token !== this.loadToken) {
        return;
      }
      if (images.length === 0) {
        this.errorMsg = '本话内容为空';
        this.loadingState = false;
        return;
      }
      this.curImages = images;
      this.prevImages = [];
      this.nextImages = [];
      this.pageIndex = this.restoreImageIndex(domPos, images.length);
      this.loadingState = false;
      this.saveProgressNow();
      if (this.comicFlipIndex === 2) {
        this.buildVertical(this.pageIndex);
      } else {
        this.preloadVisiblePixels();
      }
      this.preloadNeighbors(token);
    } catch (error) {
      if (token === this.loadToken) {
        this.errorMsg = fqErrorMessage(error);
        this.loadingState = false;
      }
    }
  }

  /** 章图片获取（三层：会话缓存 → 离线整话（本地文件）→ 列表缓存（秒开）
   *  → 请求后端并回填列表缓存）。 */
  private async fetchChapterImages(index: number): Promise<string[]> {
    const cached: string[] | undefined = this.chapterImageCache.get(index);
    if (cached !== undefined) {
      return cached;
    }
    const chapter: FqChapter | undefined = this.chapters[index];
    if (chapter === undefined) {
      return [];
    }
    // 书源漫画：离线整话优先（看过的已后台落盘）→ 半缓存混排（已落盘图走本地）
    // → 书源正文端点取图并后台缓存该话
    if (this.legadoCtx !== null) {
      const local: string[] | null =
        FqComicCacheStore.cachedChapterImages(this.bookId, chapter.itemId);
      if (local !== null) {
        this.chapterImageCache.set(index, local);
        return local;
      }
      // 半缓存：后台缓存还没下完（或历史坏文件被清理）时，已落盘图直接读本地，
      // 缺的走在线地址（来自列表缓存，免再请求正文），并续跑后台缓存
      const listCacheRaw: string[] | null =
        FqComicCacheStore.cachedImageList(this.bookId, chapter.itemId);
      // 列表缓存里的 CDN 签名（auth_key）可能已过期：继续用会整页 403，
      // 此时丢弃缓存回源重取图片清单（本地已落盘图片仍按 index 复用）
      let listCache: string[] | null = listCacheRaw;
      if (listCache !== null) {
        for (const cachedUrl of listCache) {
          if (fqLegadoImageUrlExpired(cachedUrl)) {
            FqLog.w('comic', '书源漫画图片列表签名已过期，回源重取');
            listCache = null;
            break;
          }
        }
      }
      const fileMap: Map<number, string> =
        FqComicCacheStore.cachedChapterFileMap(this.bookId, chapter.itemId);
      if (listCache !== null && fileMap.size > 0) {
        FqLog.w('comic', `书源漫画半缓存命中 ${fileMap.size}/${listCache.length} 张，缺图走在线`);
        const merged: string[] = [];
        for (let i: number = 0; i < listCache.length; i++) {
          const file: string | undefined = fileMap.get(i);
          merged.push(file !== undefined ? file : listCache[i]);
        }
        this.chapterImageCache.set(index, merged);
        const resumeHeaders: Map<string, Record<string, string>> =
          new Map<string, Record<string, string>>();
        for (const imageUrl of listCache) {
          resumeHeaders.set(imageUrl, this.legadoCtx.imageHeadersFor(imageUrl));
        }
        FqLegadoMediaCache.cacheComicChapter(this.bookId, chapter.itemId, chapter.title,
          this.bookTitle, index + 1, listCache, resumeHeaders);
        return merged;
      }
      let images: string[] = [];
      try {
        images = await this.legadoCtx.loadImages(chapter);
      } catch (error) {
        // 回源失败（如需登录/线路失效）时，只要本地已缓存部分图片就先显示本地，
        // 不再整话报错；没有本地图片才把原因抛给页面
        const localFiles: Map<number, string> =
          FqComicCacheStore.cachedChapterFileMap(this.bookId, chapter.itemId);
        if (localFiles.size > 0) {
          FqLog.w('comic', `图片清单获取失败，用已缓存图片显示 ${localFiles.size} 张`);
          const indexes: number[] = [];
          localFiles.forEach((_value: string, key: number): void => {
            indexes.push(key);
          });
          indexes.sort((a: number, b: number): number => a - b);
          const localOnly: string[] = [];
          for (const itemIndex of indexes) {
            const file: string | undefined = localFiles.get(itemIndex);
            if (file !== undefined) {
              localOnly.push(file);
            }
          }
          this.chapterImageCache.set(index, localOnly);
          return localOnly;
        }
        const reason: Error = error instanceof Error ? error : new Error(String(error));
        throw reason;
      }
      if (images.length > 0) {
        this.chapterImageCache.set(index, images);
        // 看过的这一话后台落盘，接入漫画缓存管理（失败静默，不阻断在线看图）
        const headerMap: Map<string, Record<string, string>> = new Map<string, Record<string, string>>();
        if (this.legadoCtx !== null) {
          for (const imageUrl of images) {
            headerMap.set(imageUrl, this.legadoCtx.imageHeadersFor(imageUrl));
          }
        }
        FqLegadoMediaCache.cacheComicChapter(this.bookId, chapter.itemId, chapter.title,
          this.bookTitle, index + 1, images, headerMap);
      }
      return images;
    }
    // 离线层：整话已下载 → file:// 本地路径，不走网络
    const local: string[] | null =
      FqComicCacheStore.cachedChapterImages(this.bookId, chapter.itemId);
    if (local !== null) {
      this.chapterImageCache.set(index, local);
      return local;
    }
    // 秒开层：图片 URL 列表缓存命中（TTL 内），列表不再请求后端
    const listCache: string[] | null =
      FqComicCacheStore.cachedImageList(this.bookId, chapter.itemId);
    if (listCache !== null) {
      this.chapterImageCache.set(index, listCache);
      return listCache;
    }
    const images: string[] = await FqBackend.get().chapterImages(chapter.itemId, this.bookId);
    if (images.length > 0) {
      this.chapterImageCache.set(index, images);
      FqComicCacheStore.saveImageList(this.bookId, chapter.itemId, images);
    }
    return images;
  }

  /** 邻章预载（后台，token 保护；先 next 后 prev；上下滚动模式按需追加不预载）。 */
  private async preloadNeighbors(token: number): Promise<void> {
    if (this.comicFlipIndex === 2) {
      return;
    }
    const nextIndex: number = this.chapterIndex + 1;
    if (nextIndex < this.totalChapters && this.nextImages.length === 0) {
      try {
        const images: string[] = await this.fetchChapterImages(nextIndex);
        if (token === this.loadToken && images.length > 0) {
          this.nextImages = images;
          // 跨章目标从 URL 兜底变为真实地址 → 立即刷新槽位并预解码（否则跨章翻页必走 URL 路径闪旧页）
          this.preloadVisiblePixels();
        }
      } catch (error) {
        // 邻章预载失败不阻断（跨章时回退整章加载路径）
      }
    }
    if (token !== this.loadToken) {
      return;
    }
    const prevIndex: number = this.chapterIndex - 1;
    if (prevIndex >= 0 && this.prevImages.length === 0) {
      try {
        const images: string[] = await this.fetchChapterImages(prevIndex);
        if (token === this.loadToken && images.length > 0) {
          this.prevImages = images;
          this.preloadVisiblePixels();
        }
      } catch (error) {
        // 邻章预载失败不阻断
      }
    }
  }

  /** 恢复图下标：'img:N' 进度解析，非法/越界回退首图。 */
  private restoreImageIndex(domPos: string, total: number): number {
    if (domPos.startsWith('img:')) {
      const n: number = parseInt(domPos.substring(4), 10);
      if (!Number.isNaN(n) && n >= 0 && n < total) {
        return n;
      }
    }
    return 0;
  }

  /** 进度持久化：domPos = 'img:章内图下标'；percent = 整书百分比（封面角标用）。 */
  private saveProgressNow(): void {
    // 预览模式（分享「保持我的进度」）：本次不写阅读进度
    if (this.previewNoSave) {
      return;
    }
    if (this.chapters.length === 0
      || this.chapterIndex < 0 || this.chapterIndex >= this.chapters.length) {
      return;
    }
    FqReaderStore.saveProgress(this.bookId, this.chapterIndex, `img:${this.pageIndex}`,
      this.bookPercent());
  }

  /** 整书阅读百分比 0..100（章数未知返回 -1）：（章序 + 章内图比例）/ 总章数。 */
  private bookPercent(): number {
    if (this.chapters.length === 0 || this.chapterIndex < 0
      || this.chapterIndex >= this.chapters.length) {
      return -1;
    }
    const total: number = this.curImages.length;
    const fraction: number = total > 1 ? this.pageIndex / (total - 1) : 0;
    const percent: number = Math.round(((this.chapterIndex + fraction) / this.chapters.length) * 100);
    return Math.min(100, Math.max(0, percent));
  }

  /** 章节已读进度：当前章按图位置计百分比、读毕章节 100%、未读章节 0%。 */
  private chapterProgressText(idx: number): string {
    if (idx === this.chapterIndex) {
      const total: number = this.curImages.length;
      if (total <= 0) {
        return '0%';
      }
      const pct: number = Math.round(((this.pageIndex + 1) / total) * 100);
      return `${Math.min(Math.max(pct, 1), 100)}%`;
    }
    return this.readChapters.has(idx) ? '100%' : '0%';
  }

  /** 标记章节读毕（翻过章末/下一话/上下滚动进后章时调用；目录跳转不标记）。 */
  private markChapterRead(index: number): void {
    if (index < 0 || this.readChapters.has(index)) {
      return;
    }
    this.readChapters.add(index);
    // 预览模式：仅内存标记（目录显示正常），不落盘已读话
    if (this.previewNoSave) {
      return;
    }
    FqReaderStore.saveReadChapters(this.bookId, this.readChapters);
  }

  // ---------------------------------------------------------------------------
  // 半模态装配
  // ---------------------------------------------------------------------------

  /** 目录半模态：公共 FqCatalogSheet（搜索/排序/定位/进度自理）。 */
  @Builder
  private CatalogSheet() {
    FqCatalogSheet({
      chapters: this.chapters,
      fontColor: $r('sys.color.font_primary'),
      currentChapterIndex: this.chapterIndex,
      progressOf: (index: number): string => this.chapterProgressText(index),
      openToken: this.sheetOpenToken,
      contentEndExtra: 56,
      chapterClick: (index: number): void => {
        this.jumpToChapter(index);
      },
    })
  }

  /** 标题栏收藏菜单：一键加入/移出书架（toggle 后重建标题栏刷新图标；
   *  开启「加入书架时可选分组」时先弹分组选择，取消不加书）。 */
  private toggleShelf(): void {
    FqShelfAdd.toggle(
      new FqShelfItem(this.bookId, 'manga', this.bookTitle, this.bookCover),
      (added: boolean): void => {
        this.shelfRefresh += 1;
        this.rebuildTitleBar();
        promptAction.showToast({ message: added ? '已加入书架' : '已移出书架', duration: 1500 });
      });
  }

  /** 标题栏单击：进本漫画详情页（覆盖进入，漫画↔详情来回切换不叠栈；
   *  栈顶下一层已是同漫画详情页时直接返回，避免重复压栈）。 */
  private openDetailFromTitle(): void {
    const names: string[] = appState.pageInfos.getAllPathName();
    if (names.length >= 2 && names[names.length - 2] === ROUTE_DETAIL && DetailNavParams.id === this.bookId) {
      NavPathUtils.pop();
      return;
    }
    DetailNavParams.id = this.bookId;
    DetailNavParams.kind = 'manga';
    DetailNavParams.title = this.bookTitle;
    DetailNavParams.cover = this.bookCover;
    DetailNavParams.shuqi = false;
    DetailNavParams.qimao = false;
    NavPathUtils.replace(ROUTE_DETAIL);
  }

  /** 漫评半模态：公共 FqCommentSheet（首拉 Loading / 错误重试 / 空态 / 分页列表）。 */
  @Builder
  private CommentSheet() {
    FqCommentSheet({
      bookId: this.bookId,
      fontColor: $r('sys.color.font_primary'),
      commentLabel: '漫评',
      replyBookId: this.bookId,
    })
  }

  /** 书签半模态：公共 FqBookmarkSheet（右上角标识定位当前页书签）。 */
  @Builder
  private BookmarkSheet() {
    FqBookmarkSheet({
      items: this.bookmarkItems,
      fontColor: $r('sys.color.font_primary'),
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

  /** 离线缓存选话半模态（公共 FqCacheSheet 组件，标题栏下载键呼出）。 */
  @Builder
  private CacheSheetBuilder() {
    FqCacheSheet({
      sheetTitle: `离线缓存 · ${this.bookTitle}`,
      items: this.chapters,
      currentIndex: this.chapterIndex,
      downloadedIds: this.cacheDownloadedIds,
      taskViewOf: (itemId: string): FqCacheTaskView | null =>
        this.dl.taskOfItem(this.bookId, itemId),
      openToken: this.cacheOpenToken,
      itemLabel: '话',
      manageClick: (): void => {
        this.closeCacheSheet();
        NavPathUtils.replace(ROUTE_CACHED_COMICS);
      },
      closeClick: (): void => {
        this.closeCacheSheet();
      },
      download: (itemIds: string[]): void => {
        this.confirmCacheDownload(itemIds);
      },
      taskClick: (itemId: string): void => {
        this.onCacheTaskClick(itemId);
      },
    })
  }

  /** 缓存 sheet 高度（屏高 75%，vp）。 */
  private fqRatioSheetHeightVp(): number {
    return Math.round(this.screenHeightVp() * 0.75);
  }

  /** 打开离线缓存选话半模态：刷新当前书已离线集合后呼出。 */
  private openCacheSheet(): void {
    if (this.chapters.length === 0) {
      promptAction.showToast({ message: '目录加载中', duration: 1500 });
      return;
    }
    this.cacheDownloadedIds = FqComicCacheStore.cachedItemIds(this.bookId);
    this.cacheOpenToken += 1;
    this.getUIContext().animateTo({ duration: 200 }, (): void => {
      this.cacheSheetVisible = true;
    });
  }

  /** 关闭离线缓存半模态：延迟一拍置 isShow（面板事件内同步改 isShow 会被框架丢弃）。 */
  private closeCacheSheet(): void {
    const token: number = ++this.cacheCloseToken;
    setTimeout((): void => {
      if (token === this.cacheCloseToken) {
        this.getUIContext().animateTo({ duration: 200 }, (): void => {
          this.cacheSheetVisible = false;
        });
      }
    }, 0);
  }

  /** 下载勾选话（FqCacheSheet 回传 itemId 数组；已离线/已在队列的 enqueue 内部跳过）。 */
  private confirmCacheDownload(itemIds: string[]): void {
    if (itemIds.length === 0) {
      return;
    }
    for (let i: number = 0; i < this.chapters.length; i++) {
      const chapter: FqChapter | undefined = this.chapters[i];
      if (chapter !== undefined && itemIds.includes(chapter.itemId)) {
        this.dl.enqueue(this.bookId, chapter.itemId, chapter.title,
          this.bookTitle, i + 1);
      }
    }
  }

  /** 缓存任务格点击（FqCacheSheet 转发）：失败重试 / 暂停继续。 */
  private onCacheTaskClick(itemId: string): void {
    const task: FqComicDownloadTask | null = this.dl.taskOfItem(this.bookId, itemId);
    if (task === null) {
      return;
    }
    if (task.status === ComicDownloadStatus.Failed) {
      this.dl.retry(task.key);
    } else if (task.status === ComicDownloadStatus.Paused) {
      this.dl.resume(task.key);
    }
  }
}
