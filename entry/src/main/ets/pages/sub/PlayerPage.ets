/**
 * 视频播放页（PlayerPage，mpv 播放器，对齐 fqapp 官方短剧竖屏播放页布局）：
 * - 竖屏（fqapp video_player_chrome.dart catalog 样式）：
 *   顶栏（返回 + 「第N集」+ 播放设置菜单）、视频区 contain（底部预留 163vp 信息区）、
 *   「全屏观看」药丸 + 右侧评论按钮跟随播放区域下方（videoBottom+30）、
 *   底部信息区（自上而下：剧名行 → 细进度线（#FFFA6725、4vp）→
 *   「选集 · 已完结 · 全N集」胶囊（#E6222222、圆角 8））；
 *   控件常驻（官方竖屏无自动收起）；画面中央播放/暂停按钮点击才出现
 *   （仅非全屏渲染；暂停时常驻、播放 3s 后自动隐藏，单击画面切播放）。
 * - 全屏（fqapp _landscapeBar / _fullscreenPill）：
 *   横屏片源（videoParams.dw > dh）进入沉浸横屏（AUTO_ROTATION_LANDSCAPE +
 *   隐藏系统栏），底部控制条（播放/下一集/时间/进度/倍速/选集）3s 自动隐藏；
 *   全屏（横竖屏）单击切控件显隐、双击切播放/暂停；竖屏片源全屏顶栏避让
 *   maxTopRect（沉浸隐藏状态栏后 topRect 归零），且不渲染中央播放按钮。
 *   横屏片源全屏的选集/播放设置改走右侧边栏（深色面板 + 全屏遮罩，
 *   遮罩点击收起；底部 sheet 遮幅大影响观看，侧边栏只占右侧一条）。
 * - 选集半模态 FqStoryPanel（官方 StoryPlayerPanel 白底样式）；剧名行与
 *   「全屏观看」药丸层锚定底部信息区，恒在进度线与选集胶囊上方。
 * - 原著横幅（官方 _originalBookCard）：剧名行与进度线之间，仅剧有原著
 *   （/api/v1/series/{id} 的 video_relate_book.book_info）才显示；白方徽
 *   书本图标 + 「原著《书名》」+ 右箭头，点击进原著详情页。横幅出现时信息
 *   列向上生长（官方 informationTop 上移），全屏药丸钳制让位（官方 maximumTop）。
 * - 半模态均走公共框架 FqSheetOptions，只是不触发前景光感模糊；
 *   右上角菜单呼出「播放设置」半模态（倍速档位）；
 *   评论按钮呼出「剧评」半模态（公共 FqCommentSheet + 剧评接口加载器：
 *   /api/v1/series/{id}/comments 整部剧评论列表，sort=1 cursor 分页，
 *   对齐官方播放页评论区；弹幕接口按 30s 窗口实时分页，只适合浮层轮播）。
 * - 离线缓存（fqapp DramaDownloadSheet 语义）：选集胶囊行「缓存」入口 /
 *   播放设置「离线缓存」行呼出缓存选集半模态（已缓存集置灰打勾、任务态
 *   实时进度、默认全选未缓存集、头部「管理」进剧集缓存管理页）；
 *   已缓存集 loadEpisode 直接播本地文件，在线取流失败也回退缓存文件。
 * - 边看边往后缓存（fqapp _scheduleAutoCache/_autoCacheNext/_trimAutoCache）：
 *   起播 2s 后把后面 N 集自动排进下载队列（剧集缓存页「边看边缓存」开关 +
 *   3/5/10 档，默认 5，仅 Wi-Fi）；自动缓存的旧集跟着播放进度滚动清理
 *   （只留当前集之前 2×N 集以后，手动下载不动）；入队后剧集缓存页实时显示。
 * - 同系列（fqapp RelatedSeriesSheet/_switchRelatedSeries 语义）：选集面板
 *   「同系列」入口呼出同系列剧列表（/api/v1/series/{id}/related，双列卡片：
 *   封面 + 标题 + 集数；不可播置灰文案仍展示），选中先暂停存进度再进新剧
 *   详情页；横屏全屏改走右侧边栏深色面板。
 * - 播完自动连播；aboutToDisappear 销毁 mpv 实例并恢复沉浸前的系统 UI。
 * - 长按屏幕右侧 2 倍速快进（官方 jq3 长按带外分支 / fqapp _startBoost）：
 *   按住期间 2x、松开恢复原倍速，画面中央「2倍速快进中」指示。
 * - 全屏三分区竖滑调节：左三分之一上下滑调窗口亮度（setWindowBrightness
 *   0-100%，离页恢复跟随系统）、右三分之一上下滑调播放音量（mpv 软音量
 *   0-100，无需权限；系统 AudioManager.setVolume 已废弃不走）；滑动中中央
 *   浮层显示档位图标与百分比，松手后短驻自隐。
 * - 竖滑切集：非全屏整个视频区上滑下一集/下滑上一集；全屏中三分之一竖滑
 *   同切集（整页跟随手指，过阈值沿手势方向整页划走、换集后从对侧滑回，
 *   滑动中提示方向与目标集；无上/下一集方向橡皮筋阻尼、松手回弹）。
 * - 隔空手势：手机端由系统「隔空滑动」直接向窗口注入定向模拟滑动，由视频区
 *   竖滑切集手势消费（上滑下一集、下滑上一集），无需接入 SmartGesture API
 *   （敲一敲/划一划为穿戴产品能力，手机上不触发）。
 * - 全屏防误触锁（官方 fullscreen/d.K6）：横屏片源左侧竖直居中（圆形
 *   半透明黑底），竖屏片源最底部左边（无底色）；锁定后上下工具不可呼出、
 *   画面操作与返回手势全吞（禁止手势退出全屏），仅锁按钮可唤出
 *   （5s 自隐，任意触摸重新唤出）；解锁立即恢复控件。
 * - 清屏播放（非全屏选集行「清屏」按钮，缓存右侧/PC 全屏按钮左侧）：隐藏
 *   顶栏、底部信息区与 PC 详情侧栏等全部非播放组件，画面几何改为整页铺满
 *   （videoTopAbs/videoRegionHeight 同全屏；PC 布局同步隐藏 PcTitleBar 窗口
 *   顶栏，surface 由 contain 改 cover：横屏撑满高度、竖屏撑满宽度，无黑边），
 *   仅留画面与右下角「恢复」按钮（5s 自隐，任意触摸/PC 鼠标移动唤出）；
 *   只控显隐、不拦手势（双击切播放暂停、竖滑切集等照常可用，单击仅唤出
 *   「恢复」按钮）。
 * - 已看集标记与续播（fqapp watched_episodes.dart / video_progress 一族）：
 *   已看按集 itemId 持久化（FqWatchedStore），实际播放过（position > 0）才标记，
 *   跳集观看绝不误标中间集；续播进度（集 + 位置）暂停/切集/周期 5s/退出保存，
 *   再次进入自动续播上次看到的集与位置（播完则该集从头）。
 * - 弹幕（全屏展示）：番茄源 /api/v1/videos/{vid}/danmaku 按 cursor 续拉，
 *   红果源 /api/v1/hongguo/*（map 映射 + danmaku，方案 A：播放流不动，仅弹幕源
 *   切换；未映射/连续失败自动回退番茄源）；
 *   切集整池作废、seek 按目标时间重取；FqDanmakuView 车道避让右→左飞行，
 *   全屏控制条「弹幕」开关（官方 Toast 文案）。
 * - 弹幕样式可调（fqapp danmaku_config / playlet_danmaku_settings）：播放设置
 *   「弹幕设置」二级页（sheet 与横屏侧边栏深色变体共用）——不透明度 20-100%、
 *   速度 5 档、显示区域（竖屏 1-4 行 / 横屏 单行·1/4·1/2·3/4 屏）、字号 5 档、
 *   弹幕背景透明开关 + 恢复默认（Toast「设置成功」），FqAppSettingsStore 持久化。
 * - PC 大窗口右侧详情侧边栏（fqapp 桌面停靠目录 desktop_video_chrome）：窗口
 *   ≥1000vp 的 PC 布局常驻（横竖屏片源、全屏与否均展示，可收起成窄轨）；
 *   剧名/共N集·第N集/简介/原著横幅/入口药丸（作品详情·评论·缓存·听剧·同系列）/
 *   选集头 + >30 集分页条 + 5 列选集网格；播放区缩窄让位，几何一律走
 *   pageW()/pageH()（根 Stack 实测），不出侧边栏的设备回退屏宽屏高。
 */

import { display, promptAction, window, PiPWindow } from '@kit.ArkUI';
import { connection } from '@kit.NetworkKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { common } from '@kit.AbilityKit';
import { batteryInfo } from '@kit.BasicServicesKit';
import { Player, PlayerSurface, Media, PlayerConfig } from '@mpv-ohos/mpv-arkts';
import { CommonNav } from '../../view/CommonNav';
import { CommonSheet, FqSheetOptions } from '../../view/sheet/CommonSheet';
import { FqCacheSheet } from '../../view/sheet/FqCacheSheet';
import { FqRelatedSheet, FqRelatedList } from '../../view/sheet/FqRelatedSheet';
import { FqCommentSheet, fqCommentSheetHeightVp } from '../../view/sheet/FqCommentSheet';
import { FqMenu, FqMenuItem } from '../../view/CommonMenu';
import { FqDanmakuView, FqDanmakuViewConfig } from '../../view/FqDanmakuView';
import { FqStoryPanel } from '../../view/FqStoryPanel';
import { FqPlayerSidebar } from '../../view/player/FqPlayerSidebar';
import { FqPlayerSettingsSheet } from '../../view/player/FqPlayerSettingsSheet';
import { FqPlayerSettingsPanel } from '../../view/player/FqPlayerSettingsPanel';
import { FqPlayerGestureGuide } from '../../view/player/FqPlayerGestureGuide';
import { FqDanmakuSettingsPanel } from '../../view/player/FqDanmakuSettingsPanel';
import { fqPushBookOrDetail, PlayerNavParams, ListenVideoNavParams, ROUTE_LISTEN_VIDEO, ROUTE_CACHED_DRAMAS, DetailNavParams, ROUTE_DETAIL } from '../../model/FqNavModels';
import { FqBookCommentPage, FqChapter, FqChapterDataSource, FqCommentReplyPage, FqDanmaku, FqDanmakuPage, FqEpisodeCommentPage, FqEpisodeSource, FqEpisodeVariant, FqHongguoChapters, FqHongguoMap, FqSeriesRelateBook, FqRelatedSeries, fqKindToTab, FqCacheTaskView } from '../../model/FqModels';
import { FqBackend, FqRequestError, fqErrorMessage } from '../../core/FqBackend';
import { fqHongguoQualityHeight } from '../../core/FqParser';
import { fqAudioSession } from '../../core/FqAudioSession';
import { FqVideoMedia } from '../../core/FqVideoMedia';
import {
  FqAppSettingsStore,
  FQ_DANMAKU_SPEED_MULTIPLIERS,
  FQ_DANMAKU_TEXT_SIZES,
  FQ_DANMAKU_LINE_SPACE_FACTORS,
} from '../../core/FqAppSettingsStore';
import { FqWatchedStore, FqWatchedProgress, FqWatchHistoryRecord } from '../../core/FqWatchedStore';
import { FqShelfItem, FqShelfStore } from '../../core/FqShelfStore';
import { FqShelfAdd } from '../../utils/FqShelfAdd';
import { FqDramaCacheStore, FqCachedEpisode } from '../../core/FqDramaCacheStore';
import { fqDramaDownloader, FqDramaDownloader, FqDramaDownloadTask, DramaDownloadStatus } from '../../core/FqDramaDownloader';
import { FqReadStatsStore } from '../../core/FqReadStatsStore';
import { NavPathUtils } from '../../utils/NavPathUtils';
import { useSidebarLayout } from '../../utils/BreakpointUtils';
import { FqContinueKit } from '../../utils/continue/FqContinueKit';
import { FqShareKit } from '../../utils/share/FqShareKit';
import { FqLegadoVideoContext } from '../../core/FqLegadoReader';
import { FqColorUtils } from '../../utils/FqColorUtils';
import { FqWindowManager } from '../../utils/FqWindowManager';
import { fqFormatClock } from '../../utils/FqFormatUtils';
import { FQ_AUTO_CACHE_LOG_TAG, FQ_HONGGUO_STREAM_FALLBACK_MAX } from '../../core/FqHongguoConst';
import {
  FQ_DARK_CARD_BG,
  FQ_DARK_DIVIDER,
  FQ_DARK_TERTIARY_TEXT,
  FQ_DARK_TRACK,
  FQ_SPEED_MATCH_TOLERANCE,
  FQ_SPEED_STEPS,
  fqSpeedStepLabel,
  fqSpeedSteps,
} from '../../view/player/FqSpeedKit';
import { appState } from '../../entryability/AppState';

/** 官方竖屏播放页底部信息/进度/选集区高度（PlayerVideoLayout bottom 163）。 */
const FQ_STORY_BOTTOM_INSET: number = 163;
/** 全屏控件自动隐藏延时（官方横屏 3s，_scheduleHide）。 */
const FQ_FS_HIDE_MS: number = 3000;
/** 长按识别时长（ms）。 */
const FQ_LONG_PRESS_MS: number = 500;
/** 锁定按钮自动隐藏延时（官方 d.G6() 5s）。 */
const FQ_LOCK_HIDE_MS: number = 5000;
/** 全屏半屏竖滑调节浮层松手后驻留时长（ms）。 */
const FQ_ADJUST_HIDE_MS: number = 600;
/** 全屏竖滑灵敏度：滑过 1.2 倍屏高走完全量程（0-100）。 */
const FQ_ADJUST_FULL_SWIPE: number = 1.2;
/** 首次调节亮度起始百分比（窗口亮度只写不读，无从取当前值）。 */
const FQ_ADJUST_INIT_PERCENT: number = 50;
/** 切集竖滑提示浮层出现阈值（vp，|位移| 超过亮出方向与目标集）。 */
const FQ_EPISODE_SWIPE_HINT_VP: number = 12;
/** 切集竖滑触发阈值下限（vp）；实际取「页高 × 比例 与此值」较大者，松手时判定切不切集。 */
const FQ_EPISODE_SWIPE_TRIGGER_VP: number = 100;
/** 切集竖滑触发阈值的页高比例（松手时 |位移| 过阈值才沿手势方向划走换集）。 */
const FQ_EPISODE_SWIPE_TRIGGER_PAGE_RATIO: number = 0.25;
/** 切集划走动画：整页沿手势方向滑出时长基准（ms；按剩余行程比例缩短，跟手松手即续滑）。 */
const FQ_EPISODE_SWITCH_OUT_MS: number = 260;
/** 切集划走动画：滑出最短时长（ms；跟手位置已接近离屏时兜底）。 */
const FQ_EPISODE_SWITCH_OUT_MIN_MS: number = 120;
/** 切集划走动画：换集后新页从对侧滑入时长（ms）。 */
const FQ_EPISODE_SWITCH_IN_MS: number = 320;
/** 切集竖滑未过阈值松手整页回弹时长（ms）。 */
const FQ_EPISODE_SWIPE_BACK_MS: number = 220;
/** 切集竖滑边界橡皮筋阻尼系数（无上/下一集方向位移按此衰减）。 */
const FQ_EPISODE_SWIPE_RUBBER: number = 3;
/** 边看边往后缓存起播延时（fqapp Timer 2s：起播稳定后再排，避免抢起播带宽）。 */
const FQ_AUTO_CACHE_DELAY_MS: number = 2000;
/** 画中画诊断日志 tag。 */
const FQ_PIP_LOG_TAG: string = 'FqPip';

/** 横滑快进/快退：滑过一整屏宽度走过的秒数。 */
const FQ_SEEK_FULL_SWIPE_SEC: number = 90;
/** 横屏全屏右侧边栏宽（选集/播放设置共用）。 */
const FQ_FS_SIDE_PANEL_W: number = 300;
/** 侧边栏背景（近黑高不透明，压得住浅色画面又不糊死视频）。 */
const FQ_FS_SIDE_BG: string = '#F0141414';
/** 全屏底部倍速按钮锚点 id（FqMenu 档位菜单挂靠）。 */
const PLAYER_FS_SPEED_ANCHOR_ID: string = 'player_fs_speed_anchor';
/** 全屏底部清晰度按钮锚点 id（FqMenu 档位菜单挂靠）。 */
const PLAYER_FS_QUALITY_ANCHOR_ID: string = 'player_fs_quality_anchor';
/** 全屏底部解码按钮锚点 id（FqMenu 档位菜单挂靠）。 */
const PLAYER_FS_HWDEC_ANCHOR_ID: string = 'player_fs_hwdec_anchor';
/** 全屏底部铺满按钮锚点 id（FqMenu 档位菜单挂靠）。 */
const PLAYER_FS_FILL_ANCHOR_ID: string = 'player_fs_fill_anchor';
/** 离线缓存 sheet/侧边栏分页条粒度（与选集面板 FqStoryPanel 一致 30/段）。 */
const FQ_CACHE_PAGE_SIZE: number = 30;

/** 红果弹幕源连续失败上限（达到后整场回退番茄源，避免每次请求都白等超时）。 */
const FQ_HONGGUO_MAX_FAILS: number = 2;
/** 弹幕首批补拉上限（起播时 duration 未知被跳过，时长就绪后心跳限次补拉）。 */
const FQ_DANMAKU_FIRST_TRIES: number = 3;
/** eof 判定播完的最低进度占比（不足视为播放中断出重试卡，不误跳下一集）。 */
const FQ_EOF_FINISHED_RATIO: number = 0.97;
/** 预热下一集提前量（秒；fqapp player_page_preload _warmLead = 30s）。 */
const FQ_WARM_LEAD_SEC: number = 30;
/** PC 右侧详情侧边栏宽（对齐 fqapp 桌面停靠目录 304 一档，取本项目圆整）。 */
const FQ_PC_DETAIL_SIDEBAR_W: number = 320;
/** PC 右侧详情侧边栏最小窗口宽（对齐 fqapp 桌面 width >= 1000 才停靠）。 */
const FQ_PC_DETAIL_SIDEBAR_MIN_W: number = 1000;
/** PC 详情侧边栏背景（fqapp 桌面停靠面板 0xff1c1c1f）。 */
const FQ_PC_DETAIL_SIDEBAR_BG: string = '#FF1C1C1F';
/** PC 详情侧边栏左缘关闭长条宽（点击整条收起侧边栏）。 */
const FQ_PC_SIDEBAR_CLOSE_STRIP_W: number = 18;
/** PC 详情侧边栏关闭长条背景（略亮于面板底色以示可点）。 */
const FQ_PC_SIDEBAR_CLOSE_STRIP_BG: string = '#FF26262B';
/** PC 布局非全屏底部组件（选集行/进度等）整体抬高距离（窗口无底部手势区，留出下边距）。 */
const FQ_PC_BOTTOM_LIFT_VP: number = 12;

/** 标题季数解析（跨季续播定位用）：「第X季/X季/第X部/X部」→ X，
 *  阿拉伯数字（第2季）与中文数字一~九十九（第二季/第十一部）均支持；无季数返回 -1。 */
function fqParseSeasonNumber(title: string): number {
  const arabic: RegExpMatchArray | null = title.match(/[第\s]?(\d{1,2})\s*[季部]/);
  if (arabic !== null && arabic.length >= 2) {
    const season: number = Number(arabic[1]);
    if (Number.isFinite(season) && season > 0) {
      return season;
    }
  }
  const chinese: RegExpMatchArray | null =
    title.match(/[第\s]*([一二三四五六七八九十]{1,3})\s*[季部]/);
  if (chinese !== null && chinese.length >= 2) {
    const season: number = fqChineseNumeralValue(chinese[1]);
    if (season > 0) {
      return season;
    }
  }
  return -1;
}

/** 中文数字（一~九十九）转数值：十=10、十一=11、二十=20、二十一=21；无法解析返回 -1。 */
function fqChineseNumeralValue(text: string): number {
  let total: number = 0;
  let current: number = 0;
  for (let i: number = 0; i < text.length; i++) {
    const ch: string = text.charAt(i);
    if (ch === '十') {
      total += (current === 0 ? 1 : current) * 10;
      current = 0;
      continue;
    }
    let digit: number = -1;
    if (ch === '一') {
      digit = 1;
    } else if (ch === '二') {
      digit = 2;
    } else if (ch === '三') {
      digit = 3;
    } else if (ch === '四') {
      digit = 4;
    } else if (ch === '五') {
      digit = 5;
    } else if (ch === '六') {
      digit = 6;
    } else if (ch === '七') {
      digit = 7;
    } else if (ch === '八') {
      digit = 8;
    } else if (ch === '九') {
      digit = 9;
    }
    if (digit < 0) {
      return -1;
    }
    current = digit;
  }
  return total + current;
}

/** 选集半模态高度（官方竖屏面板 55% 屏高，PlayerVideoLayout.panelFractionFor）。 */
function fqPlayerSheetHeightVp(): number {
  const displayData: display.Display = display.getDefaultDisplaySync();
  const density: number = displayData.densityPixels > 0 ? displayData.densityPixels : 1;
  let screenHeight: number = appState.screenHeight > 0 ? appState.screenHeight : displayData.height;
  // 沉浸横屏（全屏横屏片源）时屏高取短边，避免面板超出横屏可视区
  if (displayData.rotation % 2 === 1 && appState.screenWidth > 0) {
    screenHeight = Math.min(screenHeight, appState.screenWidth);
  }
  const height: number = Math.round((screenHeight / density) * 0.55);
  return height > 0 ? height : 480;
}

@ComponentV2
export struct PlayerPage {
  /** mpv 播放器（@ObservedV2；state 经 @Trace 驱动本页渲染）。
   * onReady = XComponent surface 挂载回调：离线缓存秒开时 open 可能先于
   * surface 创建执行（aboutToAppear 同步链路零 await），mpv 无 wid 起播
   * 后补挂 surface 概率性黑屏有声音——未就绪时暂存 Media，此回调补播。 */
  @Local player: Player = new Player(new PlayerConfig({
    onReady: (): void => this.onPlayerSurfaceReady(),
    hwdec: FqAppSettingsStore.isVideoHwdec(),
  }));
  /** XComponent surface 是否已挂载（PlayerSurface 首帧构建后为 true）。 */
  private surfaceReady: boolean = false;
  /** surface 未就绪时暂存的起播媒体（onReady 回调补 open）。 */
  private pendingOpenMedia: Media | null = null;
  /** 剧集目录（详情页预载；为空则本页拉目录）。 */
  @Local episodes: FqChapter[] = [];
  /** LazyForEach 目录数据源（选集/PC 选集/离线缓存格共用；episodes 整体替换时 reload）。 */
  private episodeSource: FqChapterDataSource = new FqChapterDataSource();
  /** 当前集下标。 */
  @Local index: number = 0;
  /** 集流加载中（/api/content 取流）。 */
  @Local loading: boolean = true;
  @Local errorMsg: string = '';
  /** 选集半模态（打开时视频区撑满全屏、chrome 隐藏）。 */
  @Local sheetVisible: boolean = false;
  /** 播放设置半模态（右上角菜单呼出：倍速滑杆/离线缓存/听视频/弹幕开关，公共 FqPlayerSettingsSheet）。 */
  @Local settingsVisible: boolean = false;
  /** 倍速滑杆拖动预览值（-1 未拖动；拖动中文案实时跟随，松手提交 mpv）。 */
  @Local speedPreview: number = -1;
  /** 剧评半模态（评论按钮呼出：公共 FqCommentSheet，整部剧的评论列表）。 */
  @Local commentSheetVisible: boolean = false;
  /** 剧评打开令牌（每次打开 +1，FqCommentSheet 据此重置重载）。 */
  @Local commentOpenToken: number = 0;
  /** 全屏沉浸态（「全屏观看」进入；横屏片源锁横屏 + 隐藏系统栏）。 */
  @Local fullScreen: boolean = false;
  /** 进入 PC 沉浸全屏前窗口是否为最大化（true 退出回最大化，false recover 回自由窗口原尺寸）。 */
  private pcFullscreenWasMaximized: boolean = false;
  /** 进入 PC 沉浸全屏前窗口已是沉浸全屏（用户双击标题栏等进入）：退出保持全屏形态不缩窗。 */
  private pcFullscreenWasFullscreen: boolean = false;
  /** PC 窗口形态变化回调：全屏播放中被系统窗口化（ESC 系统窗口化快捷键/标题栏操作）→
   *  窗口形态已由系统接管，同步退出应用内全屏播放态（不再 maximize/recover 还原）。 */
  private onWindowStatusChange: (status: window.WindowStatusType) => void =
    (status: window.WindowStatusType): void => {
      if (!this.fullScreen || status === window.WindowStatusType.FULL_SCREEN) {
        return;
      }
      const pcLayout: boolean =
        useSidebarLayout(appState.WidthBp, appState.windowWidthVp, appState.displayWidthVp);
      if (!pcLayout) {
        return;
      }
      this.exitFullscreen(true);
    };
  /** 全屏控件显隐（横片源 3s 自动隐藏，单击画面切换）。 */
  @Local fsControlsVisible: boolean = true;
  /** 中央播放按钮显隐（点击才出现；暂停时常驻，播放 3s 后自动隐藏）。 */
  @Local centerBtnVisible: boolean = false;
  /** 进度条拖动预览（-1 未拖动；拖动时画面中央出时间浮层）。 */
  @Local seekPreview: number = -1;
  /** 封面绝对地址（加载占位图/面板头部；start 后由 resourceUrl 锚定）。 */
  @Local coverUrl: string = '';
  /** 弹幕开关（全屏弹幕层显隐；官方开关 Toast 文案）。 */
  @Local danmakuOn: boolean = true;
  /** 当前集已加载弹幕（offsetMs 升序，按 id 去重）。 */
  @Local danmakuItems: FqDanmaku[] = [];
  /** 弹幕层重置令牌（seek/切集 +1，清已飞/在飞状态）。 */
  @Local danmakuResetToken: number = 0;
  /** 弹幕样式配置（对齐 fqapp danmaku_config：字号/不透明度/速度倍率/背景透明；设置实时生效）。 */
  @Local danmakuCfg: FqDanmakuViewConfig = new FqDanmakuViewConfig();
  /** 弹幕不透明度（%，20-100，fqapp 默认 100）。 */
  @Local danmakuAlphaPercent: number = 100;
  /** 弹幕速度档（1-5：0.5/0.7/1.0/1.25/1.5 倍，fqapp 默认 3）。 */
  @Local danmakuSpeedTier: number = 3;
  /** 竖屏弹幕行数（1-4 行，fqapp 默认 4）。 */
  @Local danmakuLineCount: number = 4;
  /** 横屏弹幕显示区域档（1-4：单行/1/4屏/1/2屏/3/4屏，fqapp 默认 2）。 */
  @Local danmakuLineSpaceTier: number = 2;
  /** 弹幕字号档（1-5：12/14/16/18/20sp，fqapp 默认 3=16sp）。 */
  @Local danmakuSizeTier: number = 3;
  /** 弹幕背景透明（不画官方 40% 黑底气泡，本地开关）。 */
  @Local danmakuBgTransparent: boolean = false;
  /** 播放设置二级页（'' 主设置 / 'danmaku' 弹幕设置；sheet 与横屏侧边栏共用）。 */
  @Local settingsPage: string = '';
  /** 视频手势操作说明浮层（首次看视频自动弹一次；播放设置「操作说明」可再呼出）。 */
  @Local gestureGuideVisible: boolean = false;
  /** 手势说明浮层打开页（0 非全屏 / 1 全屏；按当前播放状态自动识别）。 */
  @Local gestureGuidePage: number = 0;
  /** 关联原著（剧有原著才显示横幅；装饰性数据，失败静默）。 */
  @Local originalBook: FqSeriesRelateBook | null = null;
  /** 已看集 itemId 集合（FqWatchedStore；标记后重赋值驱动选集面板刷新）。 */
  @Local watchedIds: Set<string> = new Set<string>();
  /** 横屏全屏右侧边栏（'episodes' 选集 / 'settings' 播放设置；'' 关闭）。 */
  @Local sidePanel: string = '';
  /** 离线缓存选集半模态（选集胶囊行「缓存」/播放设置「离线缓存」行呼出）。 */
  @Local cacheSheetVisible: boolean = false;
  /** 缓存 sheet/侧边栏内已勾选集 itemId（打开时默认全选未缓存集）。 */
  @Local cacheSelectedIds: Set<string> = new Set<string>();
  /** 已完整缓存集 itemId（打开时从 FqDramaCacheStore 刷新，供侧边栏与 FqCacheSheet）。 */
  @Local cacheDownloadedIds: Set<string> = new Set<string>();
  /** 缓存 sheet 打开令牌（每次打开 +1，FqCacheSheet 据此重置勾选并定位当前集）。 */
  @Local cacheOpenToken: number = 0;
  /** 缓存 sheet 来源（true = 播放设置进入：标题栏显示返回钮，返回重开播放设置）。 */
  @Local cacheFromSettings: boolean = false;
  /** 同系列半模态（选集面板「同系列」呼出；横屏全屏改走右侧边栏）。 */
  @Local relatedSheetVisible: boolean = false;
  /** 同系列条目（/api/v1/series/{id}/related，打开面板时加载）。 */
  @Local relatedList: FqRelatedSeries[] = [];
  /** 同系列加载中。 */
  @Local relatedLoading: boolean = false;
  /** 同系列加载错误文案（空串无错；展示重试按钮）。 */
  @Local relatedErrorMsg: string = '';
  /** 侧边栏缓存分页条当前段。 */
  @Local sideCachePage: number = 0;
  /** 侧边栏选集分页条当前段。 */
  @Local sideEpisodePage: number = 0;
  /** 当前集清晰度档列表（/api/content data.variants；空 = 上游仅一路流）。 */
  @Local qualityVariants: FqEpisodeVariant[] = [];
  /** 当前播放清晰度档下标（-1 = 默认流 source.url）。 */
  @Local qualityIndex: number = -1;
  /** 解码方式（true 硬解 ohcodec / false 软解 FFmpeg；偏好经 FqAppSettingsStore 持久化）。 */
  @Local hwDecode: boolean = FqAppSettingsStore.isVideoHwdec();
  /** 画面铺满（开 = 全屏画面矩形 cover 撑满裁溢出不变形；关 = 原始比例留黑边；全屏底部「铺满」菜单切换）。 */
  @Local fillScreen: boolean = FqAppSettingsStore.isVideoFillScreen();
  /** 右侧屏幕长按加速倍数（默认 2 倍速；播放设置「右侧屏幕长按倍数」可调）。 */
  @Local longPressBoostSpeed: number = FqAppSettingsStore.getVideoLongPressBoostSpeed();
  /** 侧边栏缓存网格滚动器。 */
  private sideCacheScroller: Scroller = new Scroller();
  /** 侧边栏缓存面板打开后定位当前集的定时器（0 无任务）。 */
  private cacheLocateTimer: number = 0;

  /** 当前剧标题（@Local：跨季续播换季后标题栏实时刷新）。 */
  @Local title: string = '';
  private tab: string = '短剧';
  /** 书架状态刷新令牌（toggle 后 +1 驱动 inShelf 重算）。 */
  @Local shelfRefresh: number = 0;
  /** 剧集状态（0 完结 / 1 连载中 / -1 未知）。 */
  private creationStatus: number = -1;
  /** 异步加载令牌（页面销毁/切集后旧请求作废）。 */
  private loadToken: number = 0;
  /** 半模态关闭令牌。 */
  private sheetCloseToken: number = 0;
  /** 播放设置半模态关闭令牌。 */
  private settingsCloseToken: number = 0;
  /** 离线缓存半模态关闭令牌。 */
  private cacheCloseToken: number = 0;
  /** 剧集下载引擎单例（@Trace taskList/任务进度实时驱动缓存 sheet 刷新）。 */
  @Local dl: FqDramaDownloader = fqDramaDownloader;
  /** 剧评半模态关闭令牌。 */
  private commentCloseToken: number = 0;
  /** 同系列请求令牌（重开作废旧请求）。 */
  private relatedLoadToken: number = 0;
  /** 同系列半模态关闭令牌。 */
  private relatedCloseToken: number = 0;
  /** 剧评游标（/api/v1/series/{id}/comments 不透明续拉串；重开由加载器重置）。 */
  private seriesCommentCursor: string = '';
  /** 全屏控件自动隐藏定时器（0 无任务）。 */
  private fsHideTimer: number = 0;
  /** 中央播放按钮 3s 自动隐藏定时器（0 无任务）。 */
  private centerHideTimer: number = 0;
  /** 弹幕加载令牌（切集/seek 后旧请求作废）。 */
  private danmakuLoadToken: number = 0;
  /** 红果弹幕源映射（null = 未映射/不可用，弹幕走番茄源；方案 A：播放流不动）。 */
  private hongguoMap: FqHongguoMap | null = null;
  /** 红果映射请求令牌（离页/重进作废）。 */
  private hongguoMapToken: number = 0;
  /** 红果弹幕映射已发起（仅番茄会话需要，一次进页只发一次）。 */
  private hongguoMapRequested: boolean = false;
  /** 弹幕首批补拉次数（起播时 duration 未知被跳过，时长就绪后限次补拉）。 */
  private danmakuFirstTries: number = 0;
  /** 红果弹幕连续失败计数（达到上限整场弃用红果源，回退番茄）。 */
  private hongguoFailCount: number = 0;
  /** 红果原生会话（目录取自红果 detail）：取流同源贯穿走 hongguoEpisodeSource；
   * 弹幕直连红果（contentId 即 series id、itemId 即 vid），不经 map 标题搜索。 */
  private hongguoSession: boolean = false;
  /** 红果会话原始章节串（集序号 → detail 原始 chapter JSON，红果取流必带参数）。 */
  private hongguoRawChapters: Map<number, string> = new Map();
  /** 红果取流连续降级集数（本集降级番茄 +1、红果成功清零；达上限本场不再尝试红果）。 */
  private hongguoStreamFailCount: number = 0;
  /** 书源视频上下文（详情页注入；非空即书源视频链路：直链取流，缓存/分享/听剧不适用）。 */
  private legadoCtx: FqLegadoVideoContext | null = null;
  /** 跨季续播进行中（防连点/连播重复换季）。 */
  private crossSeasonBusy: boolean = false;
  /** 当前集已实际播放（position > 0；切集重置，已看标记 guard）。 */
  private hasDisplayed: boolean = false;
  /** 当前集流的 CENC key（空 = 明文/本地缓存/代理回退；流式未起播 eof 的代理回退判定用）。 */
  private streamKeyInUse: string = '';
  /** 流式未起播已回退后端代理（每集一次；防代理也失败后循环回退）。 */
  private streamProxyFallbackTried: boolean = false;
  /** 本次起播偏移（秒；流式未起播回退代理时沿用，续播位置不丢）。 */
  private currentLoadStartSec: number = -1;
  /** 用户选定的清晰度档名（跨集/跨进页记忆，经 FqAppSettingsStore 持久化；空 = 跟默认最高档）。 */
  private qualityPreference: string = '';
  /** 预热的下一集流（fqapp _WarmEpisode；null = 无预热；单 mpv 实例，预热=取流先行）。 */
  private warmSource: FqEpisodeSource | null = null;
  /** 预热对应集 itemId（takeWarm 匹配用）。 */
  private warmItemId: string = '';
  /** 预热时的画质偏好（偏好变了作废）。 */
  private warmQuality: string = '';
  /** 预热取流进行中（防重复发起）。 */
  private warmInFlight: boolean = false;
  /** 边看边往后缓存已排过的集下标（-1 未排；同一集起播/换流/重试只排一次）。 */
  private autoCacheFor: number = -1;
  /** 边看边往后缓存延时定时器（0 无任务）。 */
  private autoCacheTimer: number = 0;
  /** 延时定时器对应集下标（同集首帧多次到达只推延不重排）。 */
  private autoCacheTimerIndex: number = -1;
  /** 本剧续播进度（进页恢复；暂停/切集/周期/退出保存）。 */
  private progress: FqWatchedProgress | null = null;
  /** 进页待恢复的续播位置（秒；仅首开命中的那一次消费）。 */
  private pendingResumeSec: number = -1;
  /** 显式起播集下标（详情目录点击进页播对应集）；-1 未指定走续播/从头。 */
  private explicitStartIndex: number = -1;
  /** 预览模式（分享「保持我的进度」）：本次不写已看/续播记录。 */
  private previewNoSave: boolean = false;
  /** 周期保存计数（5s 一存，仅播放中）。 */
  private progressTick: number = 0;
  /** 长按右侧 2 倍速快进中（松开恢复原倍速）。 */
  @Local speedBoost: boolean = false;
  /** 快进前倍速（松开恢复）。 */
  private boostRestoreSpeed: number = -1;
  /** 横屏全屏防误触锁（锁定后控件不可呼出，仅锁按钮可唤出）。 */
  @Local fsLocked: boolean = false;
  /** 锁定按钮可见（锁定后 5s 自隐，任意触摸唤出）。 */
  @Local lockVisible: boolean = false;
  /** 锁定按钮自动隐藏定时器（0 无任务）。 */
  private lockHideTimer: number = 0;
  /** 非全屏清屏播放：隐藏全部非播放组件仅留画面，右下角常驻「恢复」按钮；
   *  只控组件显隐、不拦手势（区别于全屏防误触锁）。 */
  @Local cleanScreen: boolean = false;
  /** 清屏「恢复」按钮可见（清屏后 5s 自隐，任意触摸/PC 鼠标移动唤出，同全屏锁按钮语义）。 */
  @Local cleanRestoreVisible: boolean = true;
  /** 清屏「恢复」按钮自隐定时器（0 无任务）。 */
  private cleanRestoreHideTimer: number = 0;
  /** 全屏手势调节目标（'' 无 | 'brightness' 亮度 | 'volume' 音量）。 */
  @Local gestureAdjust: string = '';
  /** 手势调节当前百分比（0-100，浮层显示）。 */
  @Local gestureAdjustPercent: number = 0;
  /** 手势调节起始值（0-100）。 */
  private adjustStartValue: number = 0;
  /** 手势调节起始纵坐标（vp，globalY）。 */
  private adjustStartY: number = 0;
  /** 横滑快进/快退起始播放位置（秒，-1 未在滑）。 */
  private dragSeekFrom: number = -1;
  /** 手势调节浮层隐藏定时器（0 无任务）。 */
  private adjustHideTimer: number = 0;
  /** 窗口亮度百分比（-1 未手动调过；首次滑动从 50 起，离页恢复跟随系统）。 */
  private brightnessPercent: number = -1;
  /** 切集竖滑进行中（非全屏整面 / 全屏中三分之一；true 时 update/end 走切集分支）。 */
  private episodeSwipeActive: boolean = false;
  /** 切集竖滑起始纵坐标（vp，globalY）。 */
  private episodeSwipeStartY: number = 0;
  /** 切集竖滑方向（0 未定 / 1 下一集 / -1 上一集）。 */
  private episodeSwipeDir: number = 0;
  /** 切集竖滑最新位移（vp，上滑为正；松手判定是否过触发阈值）。 */
  private episodeSwipeLastDy: number = 0;
  /** 切集竖滑提示浮层（'' 隐藏；滑动中显示方向与目标集）。 */
  @Local episodeSwipeHint: string = '';
  /** 切集划走动画进行中（禁止再次触发竖滑/隔空切集）。 */
  private episodeSwitchAnimating: boolean = false;
  /** 切集划走位移（vp，整页 translateY：跟手或动画值，0 复位）。 */
  @Local episodeSwitchOffset: number = 0;
  /** 切集划走动画令牌（++ 作废进行中的延时回调：新动画/离页）。 */
  private episodeSwitchToken: number = 0;
  /** 侧边栏选集滚动器（打开时滚到当前集竖直居中）。 */
  private sideScroller: Scroller = new Scroller();
  /** 侧边栏选集定位定时器（0 无任务）。 */
  private sideLocateTimer: number = 0;
  /** 弹幕续拉游标（common_list_info.cursor）。 */
  private danmakuCursor: string = '';
  /** 弹幕还有更多（common_list_info.has_more）。 */
  private danmakuHasMore: boolean = false;
  /** 弹幕已加载覆盖到的位置（毫秒，next_query_danmaku_list_time）。 */
  private danmakuLoadedToMs: number = 0;
  /** 弹幕进度心跳定时器（0 无任务）。 */
  private danmakuTimer: number = 0;
  /** 页面已销毁（aboutToDisappear 置位）：泄漏的心跳定时器回调据此彻底失能，
   *  防止销毁后仍在周期调 syncPlayback 隐式复活出无主 AVSession 占住槽位。 */
  private pageGone: boolean = false;
  /** 听视频页返回待消费（onShown 时按听到的集/位置续看）。 */
  private listenReturnPending: boolean = false;
  /** 听视频返回切集标记：听视频页已持久化最新（集,位置），loadEpisode 跳过旧集续播回写与新集 0 位置覆盖。 */
  private listenReturnSwitch: boolean = false;
  /** 屏幕尺寸（vp，布局定位用）。 */
  private screenW: number = 0;
  private screenH: number = 0;
  /** 播放区实测宽（vp；PC 出右侧详情侧边栏后回填缩窄值，0 = 未实测回退屏宽）。 */
  @Local layoutW: number = 0;
  /** 播放区实测高（vp；0 = 未实测回退屏高）。 */
  @Local layoutH: number = 0;
  /** PC 详情侧边栏选集滚动器。 */
  private pcScroller: Scroller = new Scroller();
  /** PC 详情侧边栏选集分页条当前段。 */
  @Local pcEpisodePage: number = 0;
  /** PC 详情侧边栏内容页（'' 目录 / 'related' 同系列；选集头「同系列」按钮切换）。 */
  @Local pcPanel: string = '';
  /** PC 详情侧边栏收起（窄轨只留展开钮，fqapp 桌面目录收起语义）。 */
  @Local pcSidebarCollapsed: boolean = false;
  /** AVSession/后台播放助手（通知栏播控中心/胶囊 + 后台 audioPlayback 长时任务）。 */
  private media: FqVideoMedia = new FqVideoMedia('FqVideo');
  /** AVSession 元数据已同步时长（切集重置 -1；时长事件到达后补发元数据）。 */
  private mediaDurationSynced: number = -1;
  /** 切后台主动暂停回调（关闭后台播放时 EntryAbility onBackground 调用）。 */
  private backgroundPause: () => void = (): void => {};
  /** 视听统计累计秒（播放中每满 15s 落一次按书统计）。 */
  private statsSec: number = 0;
  /** 全屏底部菜单（倍速/清晰度）打开中：菜单关闭点击穿透守卫 + 暂停控件自动隐藏。 */
  @Local fsMenuOpen: boolean = false;
  /** 画中画控制器（设置开启且系统支持时创建；null 未启用）。 */
  private pipController: PiPWindow.PiPController | null = null;
  /** 画中画控制器创建中（防重复 create）。 */
  private pipCreating: boolean = false;
  /** 画中画小窗已拉起（退后台自动/前台手动）。 */
  private pipStarted: boolean = false;
  /** 画中画控制器已随离页销毁（create 迟到的结果直接停用丢弃）。 */
  private pipDisposed: boolean = false;
  /** 画中画自动拉起已武装（仅播放页前台显示时武装；onHidden/离页解除）。 */
  private pipArmed: boolean = false;
  /** 系统「自动启动画中画」开关（getPiPSettingSwitch 查询；查询失败按开处理保功能）。 */
  private pipSystemSwitch: boolean = true;
  /** onHidden 延迟解除武装令牌（++ 使正在等待的延迟判定作废：onShown/离页取消）。 */
  private pipHideToken: number = 0;
  /** 已同步给画中画控制器的视频内容宽（px；与 pipContentH 一起决定小窗比例）。 */
  private pipContentW: number = 0;
  /** 已同步给画中画控制器的视频内容高（px）。 */
  private pipContentH: number = 0;
  /** 上一次有效画面宽（dw；切集 stop 重置 state 期间保持旧比例，防画面先缩后撑跳变）。 */
  private lastVideoDw: number = 0;
  /** 上一次有效画面高（dh）。 */
  private lastVideoDh: number = 0;
  /** 进页首集封面遮罩已撤（video-params 到达且矩形稳定后短延时置位）。
   *  起播前沿用 9:16 回退矩形，非 9:16 片源首帧先落进错误几何的 surface，
   *  params 到达矩形重算瞬间旧帧会被拉伸一下（可见闪变）——首集用封面
   *  盖到矩形重算 + mpv 按新尺寸重呈现落地后再撤，过渡帧全部被遮住；
   *  切集有上一集比例锁存矩形稳定，不受此延长影响。 */
  @Local firstCoverHidden: boolean = false;
  /** 首集封面撤除延时（params 首达后排；0 = 未排）。 */
  private firstCoverRevealTimer: number = 0;
  /** 首集封面安全兜底延时（起播 4s 未见 params 强制撤，防纯音频流永久遮罩）。 */
  private firstCoverSafetyTimer: number = 0;
  /** 全屏顶栏电量百分比（0-100；时钟由 TextClock 自渲染）。 */
  @Local fsBatteryPercent: number = 0;
  /** 全屏顶栏充电中（chargingStatus=ENABLE）。 */
  @Local fsBatteryCharging: boolean = false;
  /** NavDestination 当前是否被覆盖/隐藏（onHidden 置 true、onShown 置 false）。 */
  private pageHidden: boolean = false;
  /** 播放中常亮心跳计数（20s 一次重申常亮，抵御系统媒体中断后自动回收常亮锁）。 */
  private keepScreenTick: number = 0;

  /** episodes 整体替换时同步 LazyForEach 数据源（aboutToAppear/loadChapters 赋值均触发）。 */
  @Monitor('episodes')
  onEpisodesChange(): void {
    this.episodeSource.reload(this.episodes);
  }

  /** 播放/缓冲状态变化时同步屏幕常亮（播放恢复或缓冲结束重申常亮，暂停/出错释放）。 */
  @Monitor('player.state.playing', 'player.state.buffering')
  onPlayerKeepScreenStateChange(): void {
    const resuming: boolean = this.player.state.playing && !this.player.state.buffering;
    this.syncKeepScreenOn(resuming);
  }

  /** 按前台可见性与活跃播放/加载态同步屏幕常亮（走集中 owner 锁，避免与短剧页互踩）。 */
  private syncKeepScreenOn(forceReassert: boolean = false): void {
    const activePlayback: boolean = this.errorMsg.length === 0
      && (this.player.state.playing || this.loading);
    const shouldKeep: boolean = !this.pageGone
      && !this.pageHidden
      && !appState.appInBackground
      && activePlayback;
    FqWindowManager.setKeepScreenOn('player', shouldKeep, forceReassert);
  }

  aboutToAppear(): void {
    this.title = PlayerNavParams.title;
    this.tab = fqKindToTab(PlayerNavParams.kind);
    this.creationStatus = PlayerNavParams.creationStatus;
    this.episodes = PlayerNavParams.chapters;
    this.episodeSource.reload(this.episodes);
    // 书源视频上下文（详情页注入）：取流走书源正文规则（直链），缓存/分享/听剧等功能不适用
    this.legadoCtx = PlayerNavParams.legadoCtx;
    PlayerNavParams.legadoCtx = null;
    // 书源视频：下载器按集 id 走书源直链解析（缓存管理同番茄：自动缓存/手动下载共用）
    const legadoCtxForDownload: FqLegadoVideoContext | null = this.legadoCtx;
    fqDramaDownloader.setExternalSourceProvider(legadoCtxForDownload !== null
      ? (itemId: string): Promise<string> =>
        legadoCtxForDownload.loadVideoUrl(new FqChapter(itemId, ''))
      : null);
    // PC 布局隐藏左侧主导航栏（onHidden 被上层页面覆盖/离页复位）
    appState.hidePcSideNav = true;
    if (PlayerNavParams.startIndex >= 0) {
      this.explicitStartIndex = PlayerNavParams.startIndex;
    }
    // 分享链接定位：显式起播集带分享秒偏移（loadEpisode 首开 Media start 消费）
    if (this.explicitStartIndex >= 0 && PlayerNavParams.startPositionSec > 0) {
      this.pendingResumeSec = PlayerNavParams.startPositionSec;
    }
    PlayerNavParams.startPositionSec = -1;
    this.previewNoSave = PlayerNavParams.previewNoSave;
    PlayerNavParams.previewNoSave = false;
    let start: number = PlayerNavParams.startIndex;
    if (start < 0 || start >= this.episodes.length) {
      start = 0;
    }
    this.index = start;
    const displayData: display.Display = display.getDefaultDisplaySync();
    const density: number = displayData.densityPixels > 0 ? displayData.densityPixels : 1;
    this.screenW = displayData.width / density;
    this.screenH = displayData.height / density;
    this.player.stream.eof.listen((eof: boolean): void => {
      if (eof) {
        this.onEpisodeEnd();
      }
    });
    // 已看集：按集 itemId 持久化（FqWatchedStore），加载本剧已看集合与续播进度
    FqWatchedStore.init(getContext(this));
    FqShelfStore.init(getContext(this));
    this.progress = FqWatchedStore.progress(PlayerNavParams.contentId);
    this.watchedIds = this.copyWatchedIds();
    // 弹幕样式：载入持久化设置（fqapp danmaku_config 五项 + 背景透明）
    this.danmakuAlphaPercent = FqAppSettingsStore.getDanmakuAlphaPercent();
    this.danmakuSpeedTier = FqAppSettingsStore.getDanmakuSpeedTier();
    this.danmakuLineCount = FqAppSettingsStore.getDanmakuLineCount();
    this.danmakuLineSpaceTier = FqAppSettingsStore.getDanmakuLineSpaceTier();
    this.danmakuSizeTier = FqAppSettingsStore.getDanmakuSizeTier();
    this.danmakuBgTransparent = FqAppSettingsStore.isDanmakuBgTransparent();
    this.applyDanmakuCfg();
    // 弹幕开关 + 倍速：载入持久化设置（fqapp key_enable_danmaku_by_user / player_playback_rate）
    this.danmakuOn = FqAppSettingsStore.isVideoDanmakuOn();
    const persistedRate: number = FqAppSettingsStore.getVideoPlaybackRate();
    if (persistedRate > 0 && Math.abs(persistedRate - 1.0) > 0.0001) {
      this.player.setSpeed(persistedRate);
    }
    // 清晰度偏好：跨进页持久化记忆（fqapp download_preference；空 = 跟默认最高档）
    this.qualityPreference = FqAppSettingsStore.getVideoQualityPref();
    // 实际播放 guard：position 走表（非加载期）才视为看过（对齐 fqapp 首帧不标）
    this.player.stream.position.listen((pos: number): void => {
      if (pos > 0 && !this.loading) {
        this.hasDisplayed = true;
        this.maybeShowFirstGestureGuide();
      }
    });
    // 画面比例锁存：新集 video-params 到达前沿用上一集有效 dw/dh，
    // 切集瞬间画面矩形不闪回 9:16 竖条（全屏横屏切集「先缩后撑」根因）
    this.player.stream.videoParams.listen((params): void => {
      if (params.dw > 0 && params.dh > 0) {
        // 进页首集 params 首达：短延时撤封面（等矩形重算与 mpv 按新尺寸
        // 重新呈现落地，撤早了会把回退几何旧帧被拉伸的过渡帧露出来）
        if (!this.firstCoverHidden && this.firstCoverRevealTimer === 0) {
          this.firstCoverRevealTimer = setTimeout((): void => {
            this.firstCoverRevealTimer = 0;
            this.firstCoverHidden = true;
          }, 120);
        }
        this.lastVideoDw = params.dw;
        this.lastVideoDh = params.dh;
      }
    });
    // 弹幕进度心跳：接近已加载右界时按 cursor 续拉；同时周期保存续播进度
    // 幂等装配：aboutToAppear 异常重入时先清旧定时器，避免旧 interval 泄漏后无法 clearInterval
    if (this.danmakuTimer !== 0) {
      clearInterval(this.danmakuTimer);
    }
    // 全屏顶栏电量先取一次（不等首个 1s tick；时钟由 TextClock 自渲染）
    this.statusTick();
    this.danmakuTimer = setInterval((): void => {
      if (this.pageGone) {
        return;
      }
      this.danmakuTick();
      this.progressSaveTick();
      this.mediaTick();
      this.warmNextTick();
      this.statusTick();
    }, 1000);
    // AVSession（通知栏播控中心/胶囊）播控命令 + 后台播放长时任务
    const mediaContext: common.UIAbilityContext | null = appState.abilityContext;
    if (mediaContext !== null) {
      this.media.init(mediaContext);
    }
    this.media.onPlay = (): void => {
      if (this.errorMsg.length > 0) {
        return;
      }
      this.player.play();
      this.syncMediaState(true);
    };
    // 被仲裁让路（听书/其他视频页接管会话）时暂停播放，防叠栈双声道
    this.media.onYield = (): void => {
      this.player.pause();
      this.saveCurrentProgress();
    };
    this.media.onPause = (): void => {
      this.player.pause();
      this.saveCurrentProgress();
      this.syncMediaState(false);
    };
    this.media.onStop = (): void => {
      this.player.pause();
      this.saveCurrentProgress();
      this.syncMediaState(false);
    };
    this.media.onPrevious = (): void => {
      if (this.player.state.position > 3) {
        this.player.seek(0);
        return;
      }
      if (this.index > 0) {
        this.loadEpisode(this.index - 1);
      } else {
        this.player.seek(0);
      }
    };
    this.media.onNext = (): void => {
      this.nextEpisode();
    };
    this.media.onSeek = (sec: number): void => {
      this.player.seek(sec);
      this.seekDanmaku(sec * 1000);
      this.saveCurrentProgress();
      this.syncMediaState(this.player.state.playing);
    };
    this.media.onFastForward = (sec: number): void => {
      this.skipPosition(sec, true);
    };
    this.media.onRewind = (sec: number): void => {
      this.skipPosition(sec, false);
    };
    // 关闭后台播放：切后台主动暂停（图标/状态一致，回前台一键续播）
    this.backgroundPause = (): void => {
      // 画中画接管后台续播：播放页前台武装中 + 系统自动小窗开关开 + 播放中
      // 才不主动暂停（退后台自动小窗继续播）；否则照常暂停，避免后台只有声音没有小窗
      if (this.pipArmed && this.pipSystemSwitch && this.player.state.playing) {
        return;
      }
      this.player.pause();
      this.saveCurrentProgress();
      this.syncMediaState(false);
    };
    appState.backgroundPauseHandlers.push(this.backgroundPause);
    // 播放页常亮与深底白色状态栏：走集中管理器按 owner 持锁（避免与短剧页互踩）；
    // 同时监听 PC 窗口形态变化（全屏播放中按 ESC 系统窗口化时同步退出全屏）
    this.pageHidden = false;
    FqWindowManager.setRouteDarkStatusBar('player', true);
    FqWindowManager.setKeepScreenOn('player', true, true);
    window.getLastWindow(getContext(this)).then((win: window.Window): void => {
      win.on('windowStatusChange', this.onWindowStatusChange);
    }).catch((): void => {
      // 监听注册失败不影响播放
    });
    // 画中画：设置开启且系统支持时前台创建控制器（退后台自动小窗续播）
    this.setupPip();
    if (this.episodes.length === 0 || !FqAppSettingsStore.getVideoFanqieOnly()) {
      // 无目录拉目录；有预载目录（详情页/搜索页/分享/观看全集）且「自动切换」：
      // 同样红果目录优先（失败回退预载目录），与看剧频道网格直进同源
      this.loadEpisodes();
    } else {
      // 「默认源」：直接用预载目录起播（不经红果）
      // 显式起播集（详情目录点击进页）优先；否则续播（fqapp resumeEpisodeIndex）
      const resumeIndex: number = this.explicitStartIndex >= 0 ? -1 : this.resumeStartIndex();
      if (resumeIndex >= 0) {
        this.index = resumeIndex;
      }
      // 番茄会话：弹幕走 map 标题搜索映射红果（hg源会话在 loadEpisodes 里直连，不发 map）
      this.tryLoadHongguoMap();
      this.loadEpisode(this.index);
    }
    // 关联原著（官方 _loadBandExtras：装饰性数据，失败静默不影响播放）
    this.loadOriginalBook();
  }

  aboutToDisappear(): void {
    // 立即失能心跳定时器回调（防泄漏 interval 在销毁后继续驱动 AVSession 复活）
    this.pageGone = true;
    // 复位 PC 左侧主导航显隐（离页交还主导航）
    appState.hidePcSideNav = false;
    // 复位清屏播放的 PC 窗口顶栏隐藏（离页交还顶栏）
    appState.hidePcTitleBar = false;
    const bgHandlerIdx: number = appState.backgroundPauseHandlers.indexOf(this.backgroundPause);
    if (bgHandlerIdx >= 0) {
      appState.backgroundPauseHandlers.splice(bgHandlerIdx, 1);
    }
    this.endSpeedBoost();
    this.markCurrentWatched();
    this.saveCurrentProgress();
    this.loadToken += 1;
    // 作废红果弹幕源映射请求（迟到的映射结果不再整池换源）
    this.hongguoMapToken += 1;
    this.dropWarmSource();
    this.cancelFsHide();
    this.cancelCenterHide();
    this.cancelLockHide();
    this.cancelCleanRestoreHide();
    this.cancelAdjustHide();
    this.resetEpisodeSwipeState();
    // 作废划走动画进行中的延时回调（离页不再换集/复位位移）
    this.episodeSwitchToken += 1;
    this.cancelSideLocate();
    if (this.autoCacheTimer !== 0) {
      clearTimeout(this.autoCacheTimer);
      this.autoCacheTimer = 0;
      this.autoCacheTimerIndex = -1;
    }
    if (this.firstCoverRevealTimer !== 0) {
      clearTimeout(this.firstCoverRevealTimer);
      this.firstCoverRevealTimer = 0;
    }
    if (this.firstCoverSafetyTimer !== 0) {
      clearTimeout(this.firstCoverSafetyTimer);
      this.firstCoverSafetyTimer = 0;
    }
    if (this.danmakuTimer !== 0) {
      clearInterval(this.danmakuTimer);
      this.danmakuTimer = 0;
    }
    if (this.fullScreen) {
      this.applyImmersive(false);
    }
    // 手动调过窗口亮度则恢复跟随系统（-1），避免亮度残留影响其他页面
    if (this.brightnessPercent >= 0) {
      this.brightnessPercent = -1;
      window.getLastWindow(getContext(this)).then((win: window.Window): void => {
        win.setWindowBrightness(-1);
      }).catch((): void => {
        // 恢复失败交由系统窗口销毁兜底
      });
    }
    // 播放页常亮与深底状态栏释放 + 仅注销本页窗口形态监听（避免误清 EntryAbility 全局监听）
    FqWindowManager.setRouteDarkStatusBar('player', false);
    FqWindowManager.setKeepScreenOn('player', false);
    window.getLastWindow(getContext(this)).then((win: window.Window): void => {
      win.off('windowStatusChange', this.onWindowStatusChange);
    }).catch((): void => {
      // 恢复失败交由系统窗口销毁兜底
    });
    this.teardownPip();
    this.media.dispose();
    this.player.destroy();
  }

  build() {
    CommonNav({
      hideTitleBar: true,
      showBrandGradient: false,
      pageBackgroundColor: Color.Black,
      showPlaybackBall: false,
      onShown: (): void => {
        this.pageHidden = false;
        appState.hidePcSideNav = true;
        // 清屏态被压栈后返回：重新隐藏 PC 窗口顶栏（画面保持铺满）
        appState.hidePcTitleBar = this.cleanScreen;
        FqWindowManager.setRouteDarkStatusBar('player', true);
        if (this.fullScreen) {
          window.getLastWindow(getContext(this)).then((win: window.Window): void => {
            win.setWindowSystemBarEnable([]);
          }).catch((): void => {
          });
        }
        this.syncKeepScreenOn(true);
        this.onNavPipShown();
      },
      onHidden: (): void => {
        this.pageHidden = true;
        appState.hidePcSideNav = false;
        // 被压栈时覆盖页需要窗口顶栏，清屏返回时 onShown 再恢复
        appState.hidePcTitleBar = false;
        FqWindowManager.setRouteDarkStatusBar('player', false);
        FqWindowManager.setKeepScreenOn('player', false);
        this.onNavPipHidden();
      },
      backPressed: (): boolean => {
        // 手势说明浮层打开时返回先关浮层
        if (this.gestureGuideVisible) {
          this.closeGestureGuide();
          return true;
        }
        // 全屏沉浸态先退全屏（官方返回语义），再返回上一页；
        // 防误触锁开启时吞掉返回手势：禁止手势退出全屏，只唤出锁按钮
        if (this.fullScreen) {
          if (this.fsLocked) {
            this.refreshLockVisibility();
            return true;
          }
          this.exitFullscreen();
          return true;
        }
        return false;
      },
    }) {
      Row() {
        Stack() {
        // 视频区（contain；面板展开时几何不变）
        Stack() {
          // surface 只取画面矩形（区域内居中，常规 contain；PC 清屏态 cover 撑满裁边），
          // mpv 填满 surface 即画面居中，黑边交给容器背景；
          // 全屏同样取 contain 矩形不撑满：PiP 小窗比例取自退后台瞬间 surface 布局尺寸，
          // 全屏撑满会让小窗比例变成屏幕比例（横屏片源左右黑边、竖屏片源上下黑边）
          Stack() {
            PlayerSurface({ player: this.player, ignoreSafeArea: false })
          }
          .width(this.videoRectWidth())
          .height(this.videoRectHeight())

          // 进页首集 params 就位前沿用封面盖住 9:16 回退矩形 → 实际比例矩形的
          // 重算过渡（非 9:16 片源旧帧被拉伸的闪变帧全部被封面遮住）
          if (this.errorMsg.length === 0 && (this.loading || this.firstPlayCoverPending())) {
            this.LoadingOverlay()
          }

          if (this.errorMsg.length === 0 && !this.loading && !this.firstPlayCoverPending()
            && this.player.state.buffering) {
            this.BufferingOverlay()
          }

          // 拖动进度时的中央时间浮层（官方 _seeking 覆盖层，24sp）
          if (this.seekPreview >= 0) {
            Text(`${fqFormatClock(this.seekPreview)} / ${fqFormatClock(this.player.state.duration)}`)
              .fontSize(24)
              .fontColor(Color.White)
          }

          // 长按倍数快进指示（官方「2倍速快进中」，长按期间显示；倍数可自定义）
          if (this.speedBoost) {
            Text(`${this.longPressBoostSpeed}倍速快进中`)
              .fontSize(13)
              .fontColor(Color.White)
              .padding({ left: 14, right: 14, top: 8, bottom: 8 })
              .borderRadius(16)
              .backgroundColor('rgba(0,0,0,0.55)')
          }

          // 全屏半屏竖滑调节浮层（左亮度/右音量：档位图标 + 百分比，松手短驻自隐；
          // 固定宽度，避免 0%→100% 文字变长时背景宽度跳动）
          if (this.gestureAdjust.length > 0) {
            Column({ space: 6 }) {
              SymbolGlyph(this.adjustIconRes())
                .fontSize(26)
                .fontColor([Color.White])
              Text(`${Math.round(this.gestureAdjustPercent)}%`)
                .fontSize(16)
                .fontColor(Color.White)
            }
            .width(84)
            .alignItems(HorizontalAlign.Center)
            .padding({ top: 14, bottom: 14 })
            .borderRadius(18)
            .backgroundColor('rgba(0,0,0,0.55)')
          }

          // 切集竖滑提示浮层（非全屏整面 / 全屏中三分之一竖滑：方向 + 目标集；
          // 边界集提示已是第一/最后一集；松手或切集即隐）
          if (this.episodeSwipeHint.length > 0) {
            Text(this.episodeSwipeHint)
              .fontSize(15)
              .fontColor(Color.White)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .constraintSize({ maxWidth: '80%' })
              .padding({ left: 16, right: 16, top: 9, bottom: 9 })
              .borderRadius(18)
              .backgroundColor('rgba(0,0,0,0.55)')
          }

          if (this.errorMsg.length > 0) {
            this.ErrorOverlay()
          }
        }
        .width('100%')
        .height(this.fullScreen ? '100%' : this.videoRegionHeight())
        .position({ x: 0, y: this.fullScreen ? 0 : this.videoTopAbs() })
        .backgroundColor(Color.Black)
        // 全屏：单击切控件显隐、双击切播放/暂停（互斥识别，双击优先）；
        // 长按屏幕右侧 2 倍速快进（锁定态全部吞掉，只唤出锁按钮）；
        // 全屏竖滑：左三分之一调亮度、右三分之一调音量（滑过 1.2 倍屏高走完全量程）、
        // 中三分之一切集；横滑：快进/快退（滑过一屏走 90s，复用中央时间浮层与进度条预览）；
        // 非全屏：单击切播放，整个视频区竖滑切集；PC 布局双击进全屏（与全屏按钮同款回调）；
        // 清屏态：双击切播放/暂停（同全屏语义），单击仅唤出「恢复」按钮
        .gesture(
          GestureGroup(GestureMode.Exclusive,
            TapGesture({ count: 2 })
              .onAction((): void => {
                if (this.fullScreen) {
                  if (this.fsLocked) {
                    this.refreshLockVisibility();
                    return;
                  }
                  this.syncFsControls(this.togglePlay());
                } else if (this.cleanScreen) {
                  this.togglePlay();
                } else if (useSidebarLayout(appState.WidthBp, appState.windowWidthVp, appState.displayWidthVp)) {
                  this.enterFullscreen();
                }
              }),
            TapGesture({ count: 1 })
              .onAction((): void => {
                this.onVideoTap();
              }),
            LongPressGesture({ duration: FQ_LONG_PRESS_MS })
              .onAction((event?: GestureEvent): void => {
                this.beginSpeedBoost(event);
              })
              .onActionEnd((): void => {
                this.endSpeedBoost();
              })
              .onActionCancel((): void => {
                this.endSpeedBoost();
              }),
            PanGesture({ fingers: 1, direction: PanDirection.Vertical })
              .onActionStart((event?: GestureEvent): void => {
                this.onAdjustPanStart(event);
              })
              .onActionUpdate((event?: GestureEvent): void => {
                this.onAdjustPanUpdate(event);
              })
              .onActionEnd((): void => {
                this.onAdjustPanEnd(true);
              })
              .onActionCancel((): void => {
                this.onAdjustPanEnd(false);
              }),
            PanGesture({ fingers: 1, direction: PanDirection.Horizontal })
              .onActionStart((event?: GestureEvent): void => {
                this.onSeekPanStart(event);
              })
              .onActionUpdate((event?: GestureEvent): void => {
                this.onSeekPanUpdate(event);
              })
              .onActionEnd((): void => {
                this.onSeekPanEnd();
              })
              .onActionCancel((): void => {
                this.onSeekPanEnd();
              })
          )
        )
        // 右上角菜单呼出的播放设置半模态（公共框架，不触发前景模糊）；
        // 二级「弹幕设置」页行数多，sheet 高度随之抬高
        .bindSheet(this.settingsVisible, this.SettingsSheetBuilder(),
          FqSheetOptions((): void => {
            this.closeSettings();
          }, 380, false))

        // 中央播放/暂停按钮（非全屏渲染：点击才出现：暂停时常驻、播放 3s 后隐藏）
        if (this.errorMsg.length === 0 && !this.loading && !this.firstPlayCoverPending() &&
          !this.sheetVisible && !this.fullScreen &&
          (!this.player.state.playing || this.centerBtnVisible)) {
          this.CenterPlayButton()
        }

        // 弹幕层：全屏竖屏片源占屏上 20%、全屏横屏片源按「显示区域」档（fqapp danmaku_config）；
        // 非全屏常驻态铺满标题栏 + 顶部安全区以下的整屏（原版 video_player_chrome 竖屏页面同款）；
        // 全屏竖屏片源沉浸后 topRect 归零，用 maxTopRect 保底下移避开摄像头孔条
        // （同 FsTopBar 语义）；且整棵子树不参与触摸测试，绝不影响底部控制条交互
        if (this.danmakuOn && this.errorMsg.length === 0 && this.danmakuItems.length > 0) {
          FqDanmakuView({
            items: this.danmakuItems,
            positionMs: Math.floor(this.player.state.position * 1000),
            resetToken: this.danmakuResetToken,
            playing: this.player.state.playing,
            config: this.danmakuCfg,
            maxLanes: this.danmakuMaxLanes(),
            landscape: this.isLandscapeDanmaku(),
            playbackRate: this.player.state.speed,
            durationMs: Math.floor(this.player.state.duration * 1000),
          })
            .width('100%')
            .height(this.fullScreen ? this.danmakuLayerHeight() : Math.max(1, this.pageH() - this.videoTopAbs()))
            .position({
              x: 0,
              y: this.fullScreen
                ? (this.isLandscapeVideo() ? appState.topRect : appState.maxTopRect)
                : this.videoTopAbs(),
            })
            .hitTestBehavior(HitTestMode.None)
        }

        // 清屏播放：隐藏非全屏全部非播放组件（顶栏/底部信息区），仅留画面 + 恢复按钮
        if (!this.fullScreen && !this.cleanScreen) {
          this.TopBar()
          this.CatalogBar()
        }

        // 清屏恢复按钮：清屏态右下角显示，5s 自隐，任意触摸/鼠标移动唤出（不拦手势）
        if (!this.fullScreen && this.cleanScreen && this.cleanRestoreVisible) {
          this.CleanRestoreButton()
        }

        if (this.fullScreen && !this.sheetVisible && this.sidePanel.length === 0 && this.fsControlsVisible) {
          this.FsTopBar()
          this.FsBottomBar()
        }

        // 全屏防误触锁：横屏左侧竖直居中（黑底圆钮）/ 竖屏最底部左边（无底色）；
        // 解锁随控件显隐，锁定后仅本按钮可唤出（5s 自隐，任意触摸重新唤出）
        if (this.fullScreen && !this.sheetVisible &&
          (this.fsLocked ? this.lockVisible : this.fsControlsVisible)) {
          this.LockButton()
        }

        // 离线缓存 sheet 常驻宿主：缓存入口在非全屏选集行内，全屏态不渲染；
        // bindSheet 挂本常驻零尺寸节点，保证任意形态（全屏/侧边栏/设置 sheet）都能呼出
        Column()
          .width(1)
          .height(1)
          .hitTestBehavior(HitTestMode.None)
          .bindSheet(this.cacheSheetVisible, this.CacheSheetBuilder(),
            FqSheetOptions((): void => {
              this.closeCacheSheet();
            }, fqPlayerSheetHeightVp(), false))

        // 同系列 sheet 常驻宿主：选集面板「同系列」呼出，横屏全屏走侧边栏不出此 sheet
        Column()
          .width(1)
          .height(1)
          .hitTestBehavior(HitTestMode.None)
          .bindSheet(this.relatedSheetVisible, this.RelatedSheetBuilder(),
            FqSheetOptions((): void => {
              this.closeRelatedSheet();
            }, fqPlayerSheetHeightVp(), false))

        // 横屏全屏右侧边栏（选集/播放设置）：全屏遮罩点击收起，深色面板贴右滑入；
        // 底部 sheet 遮幅大影响观看，侧边栏只占右侧一条，视频不停播
        if (this.fullScreen && this.isLandscapeVideo() && this.sidePanel.length > 0) {
          Column()
            .width('100%')
            .height('100%')
            .backgroundColor('rgba(0,0,0,0.35)')
            .onClick((): void => {
              this.closeSidePanel();
            })
            .transition(TransitionEffect.OPACITY.animation({ duration: 200 }))

          Column() {
            if (this.sidePanel === 'episodes') {
              this.SideEpisodes()
            } else if (this.sidePanel === 'cache') {
              this.SideCache()
            } else if (this.sidePanel === 'related') {
              this.SideRelated()
            } else {
              this.SideSettings()
            }
          }
          .width(FQ_FS_SIDE_PANEL_W)
          .height('100%')
          .position({ x: '100%', y: 0 })
          .markAnchor({ x: FQ_FS_SIDE_PANEL_W, y: 0 })
          .backgroundColor(FQ_FS_SIDE_BG)
          .transition(TransitionEffect.translate({ x: FQ_FS_SIDE_PANEL_W })
            .animation({ duration: 200, curve: Curve.Friction }))
        }

        // 手势操作说明浮层（首次看视频自动弹一次 / 播放设置「操作说明」手动呼出）；
        // 必须放在本 Stack 内覆盖：放在 Row 里会作为第三列抢占宽度导致视频画面偏移
        if (this.gestureGuideVisible) {
          FqPlayerGestureGuide({
            startPage: this.gestureGuidePage,
            close: (): void => {
              this.closeGestureGuide();
            },
          })
        }
      }
      .layoutWeight(1)
      .height('100%')
      .backgroundColor(Color.Black)
      .bindSheet(this.sheetVisible, this.EpisodeSheetBuilder(),
        FqSheetOptions((): void => {
          this.closeSheet();
        }, fqPlayerSheetHeightVp(), false))
        .onAreaChange((_oldArea: Area, newArea: Area): void => {
          this.layoutW = Number(newArea.width);
          this.layoutH = Number(newArea.height);
        })
        // 清屏态任意触摸唤出「恢复」按钮（触摸事件冒泡，画面/空白区均可达；非清屏态忽略）
        .onTouch((event: TouchEvent): void => {
          if (this.cleanScreen && !this.fullScreen && event.type === TouchType.Down) {
            this.refreshCleanRestore();
          }
        })
        // PC 全屏鼠标移动视为操作中（亮出控制条并重计 3s；完全不操作才隐藏）
        .onMouse((event: MouseEvent): void => {
          this.onFsMouseMove(event);
        })

        // PC 大窗口右侧详情侧边栏（对齐 fqapp 桌面停靠目录）：非全屏常驻；
        // 全屏随控件层显隐同步消失/出现（含收起窄轨：3s 自隐、单击唤出、sheet/横屏侧栏打开让位），
        // 播放区缩窄让位（几何走 pageW()/pageH()），面板本身不遮挡画面
        if (this.pcSidebarOn() && !this.cleanScreen && (!this.fullScreen ||
          (!this.sheetVisible && this.sidePanel.length === 0 && this.fsControlsVisible))) {
          this.PcDetailSidebar()
        }
      }
      .width('100%')
      .height('100%')
      .backgroundColor(Color.Black)
      // 切集划走动画：竖滑跟手/隔空切集时整页（视频+控件+侧栏）沿 y 划走
      .translate({ y: this.episodeSwitchOffset })
    }
  }

  // ---------------------------------------------------------------------------
  // 控件层（官方竖屏常驻：顶栏 / 剧名行 / 全屏药丸+评论 / 细进度线 / 选集胶囊）
  // ---------------------------------------------------------------------------

  /** 顶栏：渐变底、返回 + 「第N集」+ 倍速菜单（官方竖屏顶栏标题就是集数）。 */
  @Builder
  private TopBar() {
    Column() {
      Row() {
        Row() {
          SymbolGlyph($r('sys.symbol.chevron_left'))
            .fontSize(22)
            .fontColor([Color.White])
        }
        .width(40)
        .height(44)
        .justifyContent(FlexAlign.Center)
        .onClick((): void => {
          NavPathUtils.pop();
        })

        Text(`第${this.episodes.length > 0 ? this.index + 1 : 1}集`)
          .fontSize(16)
          .fontWeight(FontWeight.Medium)
          .fontColor(Color.White)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .layoutWeight(1)
          .padding({ left: 4 })

        // PC 侧边栏在场时设置按钮移入侧边栏标题右侧，顶栏不再显示
        if (!this.pcSidebarOn()) {
          Row() {
            SymbolGlyph($r('sys.symbol.dot_grid_2x2'))
              .fontSize(22)
              .fontColor([Color.White])
          }
          .width(40)
          .height(44)
          .justifyContent(FlexAlign.Center)
          .onClick((): void => {
            this.openSettings();
          })
        }
      }
      .height(44)
      .width('100%')
      .alignItems(VerticalAlign.Center)
    }
    .width('100%')
    .padding({ top: appState.topRect, left: 8, right: 8 })
    .linearGradient({
      angle: 180,
      colors: [['rgba(0,0,0,0.54)', 0.0], ['rgba(0,0,0,0.0)', 1.0]],
    })
    .position({ x: 0, y: 0 })
  }

  /** 剧名行：锚定底部信息区顶（恒在进度线/选集胶囊上方），点击回剧集详情。 */
  @Builder
  private SeriesTitleRow() {
    Row() {
      Row({ space: 4 }) {
        Text(this.title)
          .fontSize(16)
          .fontWeight(FontWeight.Bold)
          .fontColor(Color.White)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          // 官方标题行 Shadow(black45, blur 8)：原著横幅撑高信息列后剧名行
          // 可能压到画面下沿，靠阴影保可读
          .textShadow({ radius: 8, color: 'rgba(0,0,0,0.45)', offsetX: 0, offsetY: 0 })
        SymbolGlyph($r('sys.symbol.chevron_right'))
          .fontSize(16)
          .fontColor([Color.White])
          .opacity(0.85)
      }
      .constraintSize({ maxWidth: '100%' })
      .onClick((): void => {
        this.openSeriesDetailFromTitle();
      })
    }
    .width('100%')
    .padding({ left: 6, right: 6 })
  }

  /** 剧名行点击进剧集详情（官方 onOpenSeriesDetail 同语义）：从详情页进来的
   *  原路返回（详情就在栈顶下）；看剧/漫剧/最近/收藏网格直进播放页等场景
   *  改推入本剧详情页（先暂停并保存进度，返回播放页保持暂停由用户手动续播）。 */
  private openSeriesDetailFromTitle(): void {
    if (PlayerNavParams.contentId.length === 0) {
      NavPathUtils.pop();
      return;
    }
    const names: string[] = appState.pageInfos.getAllPathName();
    if (names.length >= 2 && names[names.length - 2] === ROUTE_DETAIL
      && DetailNavParams.id === PlayerNavParams.contentId) {
      NavPathUtils.pop();
      return;
    }
    if (this.fullScreen) {
      this.exitFullscreen();
    }
    this.player.pause();
    this.saveCurrentProgress();
    DetailNavParams.id = PlayerNavParams.contentId;
    DetailNavParams.kind = PlayerNavParams.kind;
    DetailNavParams.title = this.title;
    DetailNavParams.cover = PlayerNavParams.cover;
    DetailNavParams.legado = this.legadoCtx !== null;
    NavPathUtils.push(ROUTE_DETAIL);
  }

  /**
   * 原著横幅（官方 _originalBookCard）：深色圆角条，白色小方徽（20×20、
   * 深色书本图标）+「原著《书名》」14sp bold 白 + 右箭头；点击进原著详情页
   * （官方 /related kind=book 跳转链路）。
   */
  @Builder
  private OriginalBookBanner() {
    Row({ space: 8 }) {
      Row() {
        SymbolGlyph($r('sys.symbol.book_open_fill'))
          .fontSize(13)
          .fontColor(['#FF1B1B1B'])
      }
      .width(20)
      .height(20)
      .borderRadius(5)
      .backgroundColor(Color.White)
      .justifyContent(FlexAlign.Center)
      .alignItems(VerticalAlign.Center)

      Text(`原著《${this.originalBookTitle()}》`)
        .fontSize(14)
        .fontWeight(FontWeight.Bold)
        .fontColor(Color.White)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .layoutWeight(1)

      SymbolGlyph($r('sys.symbol.chevron_right'))
        .fontSize(14)
        .fontColor([Color.White])
        .opacity(0.85)
    }
    .width('100%')
    .height(44)
    .padding({ left: 12, right: 12 })
    .borderRadius(10)
    .backgroundColor('rgba(255,255,255,0.08)')
    .alignItems(VerticalAlign.Center)
    .onClick((): void => {
      this.openOriginalBook();
    })
  }

  /**
   * 「全屏观看」药丸（官方 _fullscreenPill）：水平居中，纵向在画面下沿与
   * 底部信息区之间的空带居中（不与剧名行/进度线/选集胶囊重叠）。
   */
  @Builder
  private FullscreenPill() {
    Row({ space: 4 }) {
      SymbolGlyph($r('sys.symbol.arrow_up_left_and_arrow_down_right'))
        .fontSize(16)
        .fontColor([Color.White])
      Text('全屏观看')
        .fontSize(14)
        .fontWeight(FontWeight.Bold)
        .fontColor(Color.White)
    }
    .padding({ left: 16, right: 16, top: 6, bottom: 6 })
    .borderRadius(8)
    .backgroundColor('#B3262626')
    .alignItems(VerticalAlign.Center)
    .onClick((): void => {
      this.enterFullscreen();
    })
  }

  /** 中央播放/暂停按钮（暂停态实心、播放态半透明提示可暂停）。 */
  @Builder
  private CenterPlayButton() {
    Row() {
      SymbolGlyph(this.player.state.playing ? $r('sys.symbol.pause_fill') : $r('sys.symbol.play_fill'))
        .fontSize(30)
        .fontColor([Color.White])
    }
    .width(64)
    .height(64)
    .borderRadius(32)
    .justifyContent(FlexAlign.Center)
    .backgroundColor('rgba(0,0,0,0.28)')
    .opacity(this.player.state.playing ? 0.45 : 1)
    .position({
      x: this.pageW() / 2,
      y: this.videoTopAbs() + this.videoRegionHeight() / 2,
    })
    .markAnchor({ x: '50%', y: '50%' })
    .onClick((): void => {
      this.syncFsControls(this.togglePlay());
    })
  }

  /** 细进度线：4vp 轨道、官方橙进度、白拖点；两侧显示当前时间/总时长。 */
  @Builder
  private SeekBar() {
    Row() {
      Text(fqFormatClock(this.displayPosition()))
        .fontSize(11)
        .fontColor('rgba(255,255,255,0.85)')
        .margin({ right: 8 })
      this.SeekSlider()
      Text(fqFormatClock(this.player.state.duration))
        .fontSize(11)
        .fontColor('rgba(255,255,255,0.85)')
        .margin({ left: 8 })
    }
    .width('100%')
    .padding({ left: 16, right: 16 })
    .height(30)
  }

  /** 进度滑杆（竖屏进度线与横屏控制条共用）。 */
  @Builder
  private SeekSlider() {
    Slider({
      value: this.displayPosition(),
      min: 0,
      max: this.displayDuration(),
      step: 1,
    })
      .layoutWeight(1)
      .height(30)
      .trackThickness(4)
      .trackColor('rgba(255,255,255,0.3)')
      .selectedColor(appState.accentColor)
      .blockColor(Color.White)
      .blockSize({ width: 14, height: 14 })
      .onChange((value: number, mode: SliderChangeMode) => {
        if (mode === SliderChangeMode.Begin || mode === SliderChangeMode.Moving) {
          this.seekPreview = value;
        } else {
          if (mode === SliderChangeMode.End || mode === SliderChangeMode.Click) {
            this.player.seek(value);
            this.seekDanmaku(value * 1000);
          }
          this.seekPreview = -1;
          this.scheduleFsHide();
        }
      })
  }

  /** 选集胶囊：深灰条「选集 · 已完结 · 全82集 ↑」（官方 player-catalog-bar）。 */
  @Builder
  private CatalogBar() {
    Column({ space: 12 }){
      // 「全屏观看」药丸：视频实际画面出现（尺寸就绪）才显示，加载占位期不出现；
      // PC 布局不出药丸，全屏入口移到选集行缓存按钮右侧
      if (this.player.state.videoParams.dw > 0 && !this.pcSidebarOn()) {
        this.FullscreenPill()
      }

      Column({ space: 2 }){
        this.SeriesTitleRow()

        // 原著横幅（官方 _originalBookCard）：剧名行与进度线之间，仅有原著时显示
        if (this.originalBook !== null) {
          this.OriginalBookBanner()
        }
      }.padding({ left: 10, right: 10 })

      this.SeekBar()

      Row() {
        Row() {
          Text(this.catalogLabel())
            .fontSize(14)
            .fontWeight(FontWeight.Bold)
            .fontColor(Color.White)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .layoutWeight(1)
          // 官方 keyboard_arrow_up：本地用已验证的 chevron_right 旋转 -90° 等价
          SymbolGlyph($r('sys.symbol.chevron_right'))
            .fontSize(20)
            .fontColor([Color.White])
            .rotate({ angle: -90 })
        }
        .height(40)
        .padding({ left: 16, right: 12 })
        .borderRadius(8)
        .backgroundColor('#E6222222')
        .alignItems(VerticalAlign.Center)
        .layoutWeight(1)
        .onClick((): void => {
          this.openCatalog();
        })

        // 评论入口：并入选集行右端，呼出剧评半模态（公共 FqCommentSheet）
        Column({ space: 1 }) {
          SymbolGlyph($r('sys.symbol.message'))
            .fontSize(22)
            .fontColor([Color.White])
            .opacity(0.9)
          Text('评论')
            .fontSize(11)
            .fontWeight(FontWeight.Bold)
            .fontColor('rgba(255,255,255,0.9)')
        }
        .width(44)
        .height(40)
        .margin({ left: 8 })
        .borderRadius(8)
        .backgroundColor('#E6222222')
        .alignItems(HorizontalAlign.Center)
        .justifyContent(FlexAlign.Center)
        .onClick((): void => {
          this.openComments();
        })
        .bindSheet(this.commentSheetVisible, this.CommentsSheetBuilder(),
          FqSheetOptions((): void => {
            this.closeComments();
          }, fqCommentSheetHeightVp(), false))

        // 缓存入口：并入选集行右端（评论旁），呼出离线缓存选集半模态
        Column({ space: 1 }) {
          SymbolGlyph($r('sys.symbol.download'))
            .fontSize(22)
            .fontColor([Color.White])
            .opacity(0.9)
          Text('缓存')
            .fontSize(11)
            .fontWeight(FontWeight.Bold)
            .fontColor('rgba(255,255,255,0.9)')
        }
        .width(44)
        .height(40)
        .margin({ left: 8 })
        .borderRadius(8)
        .backgroundColor('#E6222222')
        .alignItems(HorizontalAlign.Center)
        .justifyContent(FlexAlign.Center)
        .onClick((): void => {
          this.openCacheSheet();
        })

        // 清屏播放入口：缓存按钮右侧（PC 布局位于全屏按钮左侧），
        // 隐藏全部非播放组件，仅留画面与右下角恢复按钮
        Column({ space: 1 }) {
          SymbolGlyph($r('sys.symbol.eye_slash'))
            .fontSize(22)
            .fontColor([Color.White])
            .opacity(0.9)
          Text('清屏')
            .fontSize(11)
            .fontWeight(FontWeight.Bold)
            .fontColor('rgba(255,255,255,0.9)')
        }
        .width(44)
        .height(40)
        .margin({ left: 8 })
        .borderRadius(8)
        .backgroundColor('#E6222222')
        .alignItems(HorizontalAlign.Center)
        .justifyContent(FlexAlign.Center)
        .onClick((): void => {
          this.enterCleanScreen();
        })

        // 全屏入口（PC 布局）：缓存按钮右侧按钮，替代「全屏观看」药丸
        if (this.pcSidebarOn()) {
          Column({ space: 1 }) {
            SymbolGlyph($r('sys.symbol.arrow_up_left_and_arrow_down_right'))
              .fontSize(22)
              .fontColor([Color.White])
              .opacity(0.9)
            Text('全屏')
              .fontSize(11)
              .fontWeight(FontWeight.Bold)
              .fontColor('rgba(255,255,255,0.9)')
          }
          .width(44)
          .height(40)
          .margin({ left: 8 })
          .borderRadius(8)
          .backgroundColor('#E6222222')
          .alignItems(HorizontalAlign.Center)
          .justifyContent(FlexAlign.Center)
          .onClick((): void => {
            this.enterFullscreen();
          })
        }
      }
      .width('100%')
      .padding({ left: 16, right: 16 })
    }.layoutGravity(LocalizedAlignment.BOTTOM_END)// stack组件中子组件对齐位置
    // PC 窗口无底部手势区（bottomRect 为 0），底部组件整体抬高留出下边距
    .offset({ bottom: appState.bottomRect + (this.pcSidebarOn() ? FQ_PC_BOTTOM_LIFT_VP : 0) })
  }

  /**
   * 清屏播放恢复按钮（非全屏清屏态右下角，44×40 深底圆角与选集行按钮同款）：
   * 点按退出清屏；显示 5s 自隐，任意触摸/PC 鼠标移动重新唤出（同全屏锁按钮语义）；
   * 清屏只控组件显隐、不拦手势（区别于全屏防误触锁）。
   */
  @Builder
  private CleanRestoreButton() {
    Column({ space: 1 }) {
      SymbolGlyph($r('sys.symbol.eye'))
        .fontSize(22)
        .fontColor([Color.White])
        .opacity(0.9)
      Text('恢复')
        .fontSize(11)
        .fontWeight(FontWeight.Bold)
        .fontColor('rgba(255,255,255,0.9)')
    }
    .width(44)
    .height(40)
    .borderRadius(8)
    .backgroundColor('#E6222222')
    .alignItems(HorizontalAlign.Center)
    .justifyContent(FlexAlign.Center)
    .margin({ right: 16 })
    .layoutGravity(LocalizedAlignment.BOTTOM_END)
    // 与选集行同款底部避让：底部手势区 + PC 窗口整体抬升
    .offset({ bottom: appState.bottomRect + (this.pcSidebarOn() ? FQ_PC_BOTTOM_LIFT_VP : 0) })
    .transition(TransitionEffect.OPACITY)
    .onClick((): void => {
      this.exitCleanScreen();
    })
  }

  /** 进入清屏播放：隐藏非播放组件、画面铺满整页（PC 布局同步隐藏窗口顶栏），
   *  「恢复」按钮显示并 5s 自隐（任意触摸唤出）。 */
  private enterCleanScreen(): void {
    this.cleanScreen = true;
    appState.hidePcTitleBar = true;
    this.cleanRestoreVisible = true;
    this.scheduleCleanRestoreHide();
  }

  /** 退出清屏播放：恢复全部非播放组件与 PC 窗口顶栏，注销自隐计时。 */
  private exitCleanScreen(): void {
    this.cleanScreen = false;
    appState.hidePcTitleBar = false;
    this.cancelCleanRestoreHide();
    this.cleanRestoreVisible = true;
  }

  /** 唤出清屏「恢复」按钮并重新计时自隐（清屏态任意触摸/PC 鼠标移动调用）。 */
  private refreshCleanRestore(): void {
    if (!this.cleanScreen || this.fullScreen) {
      return;
    }
    this.cleanRestoreVisible = true;
    this.scheduleCleanRestoreHide();
  }

  /** 清屏「恢复」按钮 5s 自隐计时（同全屏锁按钮 FQ_LOCK_HIDE_MS）。 */
  private scheduleCleanRestoreHide(): void {
    this.cancelCleanRestoreHide();
    this.cleanRestoreHideTimer = setTimeout((): void => {
      this.cleanRestoreHideTimer = 0;
      this.cleanRestoreVisible = false;
    }, FQ_LOCK_HIDE_MS);
  }

  private cancelCleanRestoreHide(): void {
    if (this.cleanRestoreHideTimer !== 0) {
      clearTimeout(this.cleanRestoreHideTimer);
      this.cleanRestoreHideTimer = 0;
    }
  }

  // ---------------------------------------------------------------------------
  // 全屏控件层（官方 _landscapeBar：顶栏 + 底部控制条，3s 自动隐藏）
  // ---------------------------------------------------------------------------

  /** 全屏顶栏：渐变底、返回（退全屏）+「剧名(粗) 第N集」+ 倍速菜单。 */
  @Builder
  private FsTopBar() {
    Column() {
      Row() {
        Row() {
          SymbolGlyph($r('sys.symbol.chevron_left'))
            .fontSize(22)
            .fontColor([Color.White])
        }
        .width(40)
        .height(44)
        .justifyContent(FlexAlign.Center)
        .onClick((): void => {
          this.exitFullscreen();
        })

        Row({ space: 6 }) {
          Text(this.title)
            .fontSize(16)
            .fontWeight(FontWeight.Bold)
            .fontColor(Color.White)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .flexShrink(1)
            .padding({ left: 4 })
          Text(`第${this.episodes.length > 0 ? this.index + 1 : 1}集`)
            .fontSize(16)
            .fontColor(Color.White)
            .maxLines(1)
        }
        .layoutWeight(1)
        .alignItems(VerticalAlign.Center)

        // 系统状态（时钟 + 电量图标）：设置按钮前，全屏观看时对齐系统状态栏信息
        Row({ space: 6 }) {
          TextClock()
            .format('HH:mm')
            .fontSize(14)
            .fontWeight(FontWeight.Medium)
            .fontColor(Color.White)
          SymbolGlyph(this.batteryIcon())
            .fontSize(18)
            .fontColor([Color.White])
        }
        .alignItems(VerticalAlign.Center)
        .margin({ right: 8 })

        // PC 侧边栏在场时设置按钮移入侧边栏标题右侧，全屏顶栏不再显示
        if (!this.pcSidebarOn()) {
          Row() {
            SymbolGlyph($r('sys.symbol.dot_grid_2x2'))
              .fontSize(22)
              .fontColor([Color.White])
          }
          .width(40)
          .height(44)
          .justifyContent(FlexAlign.Center)
          .onClick((): void => {
            this.openSettings();
          })
        }
      }
      .height(44)
      .width('100%')
      .alignItems(VerticalAlign.Center)
    }
    .width('100%')
    // 竖屏片源全屏沉浸隐藏状态栏后 topRect 归零，用 maxTopRect 保底避让；
    // 横屏片源维持 topRect（沉浸态贴边）；左右 padding 横竖屏区分（竖屏 8）
    .padding({ top: this.isLandscapeVideo() ? appState.topRect : appState.maxTopRect, left: this.isLandscapeVideo() ? 20 : 8, right: this.isLandscapeVideo() ? 20 : 8 })
    .linearGradient({
      angle: 180,
      colors: [['rgba(0,0,0,0.54)', 0.0], ['rgba(0,0,0,0.0)', 1.0]],
    })
    .position({ x: 0, y: 0 })
    // 控制条触摸不触发自动隐藏（按下暂停计时，抬起恢复），仅空闲超时隐藏
    .onTouch((event: TouchEvent): void => {
      this.onFsBarTouch(event);
    })
  }

  /** 全屏底部控制条（官方 _landscapeBar）：播放/下一集/时间/进度/总时长 + 倍速/选集。 */
  @Builder
  private FsBottomBar() {
    Column() {
      Row() {
        SymbolGlyph(this.player.state.playing ? $r('sys.symbol.pause_fill') : $r('sys.symbol.play_fill'))
          .fontSize(26)
          .fontColor([Color.White])
          .onClick((): void => {
            this.syncFsControls(this.togglePlay());
          })

        SymbolGlyph($r('sys.symbol.forward_end_fill'))
          .fontSize(24)
          .fontColor([Color.White])
          .margin({ left: 18 })
          .onClick((): void => {
            this.nextEpisode();
            this.scheduleFsHide();
          })

        Text(fqFormatClock(this.displayPosition()))
          .fontSize(14)
          .fontWeight(FontWeight.Bold)
          .fontColor(Color.White)
          .margin({ left: 18, right: 10 })

        this.SeekSlider()

        Text(fqFormatClock(this.player.state.duration))
          .fontSize(14)
          .fontWeight(FontWeight.Bold)
          .fontColor(Color.White)
          .margin({ left: 10 })
      }
      .width('100%')
      .height(44)
      .alignItems(VerticalAlign.Center)

      Row({ space: 24 }) {
        Text(this.fillScreen ? '铺满' : '原始')
          .fontSize(14)
          .fontWeight(FontWeight.Medium)
          .fontColor(Color.White)
          .id(PLAYER_FS_FILL_ANCHOR_ID)
          .onClick((): void => {
            this.openFillMenu();
          })

        Text('弹幕')
          .fontSize(14)
          .fontWeight(FontWeight.Medium)
          .fontColor(Color.White)
          .opacity(this.danmakuOn ? 1 : 0.45)
          .onClick((): void => {
            this.toggleDanmaku();
          })

        Text(`${this.player.state.speed}×`)
          .fontSize(14)
          .fontWeight(FontWeight.Medium)
          .fontColor(Color.White)
          .id(PLAYER_FS_SPEED_ANCHOR_ID)
          .onClick((): void => {
            this.openSpeedMenu();
          })

        Text(this.qualityLabel())
          .fontSize(14)
          .fontWeight(FontWeight.Medium)
          .fontColor(Color.White)
          .id(PLAYER_FS_QUALITY_ANCHOR_ID)
          .onClick((): void => {
            this.openQualityMenu();
          })

        Text(this.hwDecode ? '硬解' : '软解')
          .fontSize(14)
          .fontWeight(FontWeight.Medium)
          .fontColor(Color.White)
          .id(PLAYER_FS_HWDEC_ANCHOR_ID)
          .onClick((): void => {
            this.openDecodeMenu();
          })

        Text('选集')
          .fontSize(14)
          .fontWeight(FontWeight.Medium)
          .fontColor(Color.White)
          .onClick((): void => {
            this.openCatalog();
          })

        // PC 布局：选集右侧「缩小」图标按钮，点击退出全屏（还原窗口形态）
        if (useSidebarLayout(appState.WidthBp, appState.windowWidthVp, appState.displayWidthVp)) {
          SymbolGlyph($r('sys.symbol.arrow_down_right_and_arrow_up_left'))
            .fontSize(18)
            .fontColor([Color.White])
            .onClick((): void => {
              this.exitFullscreen();
            })
        }
      }
      .width('100%')
      .height(36)
      .justifyContent(FlexAlign.End)
      .alignItems(VerticalAlign.Center)
    }
    .width('100%')
    .padding({ left: 20, right: 20, bottom: appState.bottomRect > 0 ? appState.bottomRect : 8 })
    .linearGradient({
      angle: 180,
      colors: [['rgba(0,0,0,0.0)', 0.0], ['rgba(0,0,0,0.5)', 1.0]],
    })
    .position({ x: 0, y: '100%' })
    .markAnchor({ x: 0, y: '100%' })
    // 控制条触摸不触发自动隐藏（按下暂停计时，抬起恢复），仅空闲超时隐藏
    .onTouch((event: TouchEvent): void => {
      this.onFsBarTouch(event);
    })
  }

  /**
   * 全屏防误触锁按钮（官方 uk3/c）：横屏片源左侧竖直居中（44 圆形半透明
   * 黑底）；竖屏片源最底部左边（无底色，避让底部条第二行左空带）；
   * 锁定 lock_fill / 解锁 lock_open；点按切换锁定。
   */
  @Builder
  private LockButton() {
    if (this.isLandscapeVideo()) {
      Row() {
        SymbolGlyph(this.fsLocked ? $r('sys.symbol.lock_fill') : $r('sys.symbol.lock_open'))
          .fontSize(20)
          .fontColor([Color.White])
      }
      .width(44)
      .height(44)
      .borderRadius(22)
      .justifyContent(FlexAlign.Center)
      .backgroundColor('rgba(78, 78, 78, 0.45)')
      .position({ x: 36, y: '50%' })
      .markAnchor({ x: 0, y: '50%' })
      .onClick((): void => {
        this.toggleLock();
      })
    } else {
      Row() {
        SymbolGlyph(this.fsLocked ? $r('sys.symbol.lock_fill') : $r('sys.symbol.lock_open'))
          .fontSize(22)
          .fontColor([Color.White])
      }
      .padding({
        left: 16,
        bottom: 12 + (appState.bottomRect > 0 ? appState.bottomRect : 0),
      })
      .position({ x: 0, y: '100%' })
      .markAnchor({ x: 0, y: '100%' })
      .onClick((): void => {
        this.toggleLock();
      })
    }
  }

  /** 加载占位：封面 contain + spinner（官方 PlayerCover/PlayerLoadingFeedback）。 */
  @Builder
  private LoadingOverlay() {
    Stack() {
      if (this.coverUrl.length > 0) {
        Image(this.coverUrl)
          .width('100%')
          .height('100%')
          .objectFit(ImageFit.Contain)
          .backgroundColor(Color.Black)
          .autoResize(true)
      }
      Column({ space: 10 }) {
        LoadingProgress()
          .width(42)
          .height(42)
          .color(Color.White)
        Text(`正在加载第 ${this.index + 1} 集`)
          .fontSize(13)
          .fontColor('rgba(255,255,255,0.85)')
      }
    }
    .width('100%')
    .height('100%')
  }

  /** 缓冲指示（起播后 mpv buffering，不遮画面只出 spinner）。 */
  @Builder
  private BufferingOverlay() {
    Column({ space: 10 }) {
      LoadingProgress()
        .width(42)
        .height(42)
        .color(Color.White)
      Text('缓冲中…')
        .fontSize(13)
        .fontColor('rgba(255,255,255,0.85)')
    }
  }

  /** 加载/取流失败重试卡。 */
  @Builder
  private ErrorOverlay() {
    Column({ space: 14 }) {
      Text(this.errorMsg)
        .fontSize(14)
        .fontColor('rgba(255,255,255,0.9)')
        .maxLines(3)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
      Button('重试')
        .type(ButtonType.Capsule)
        .height(34)
        .fontSize(14)
        .backgroundColor(appState.accentColor)
        .onClick((): void => {
          this.retry();
        })
    }
    .alignItems(HorizontalAlign.Center)
    .padding({ left: 26, right: 26, top: 22, bottom: 22 })
    .borderRadius(16)
    .backgroundColor('rgba(0,0,0,0.7)')
    .onClick((): void => {
    })
  }

  /** 选集半模态（官方 StoryPlayerPanel 白底样式）。 */
  @Builder
  private EpisodeSheetBuilder() {
    FqStoryPanel({
      episodes: this.episodes,
      currentIndex: this.index,
      watchedIds: this.watchedIds,
      seriesTitle: this.title,
      seriesCover: this.coverUrl,
      seriesIntro: PlayerNavParams.intro,
      episodeLabel: this.episodeLabel(),
      showFavorite: true,
      favoriteActive: this.inShelf,
      onToggleFavorite: (): void => {
        this.toggleShelf();
      },
      onOpenRelatedSeries: (): void => {
        this.openRelatedSeries();
      },
      onOpenSeries: (): void => {
        this.closeSheet();
        this.openSeriesDetailFromTitle();
      },
      onSelectEpisode: (index: number): void => {
        this.closeSheet();
        this.loadEpisode(index);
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
        this.loadRelatedSeries();
      },
      itemClick: (entry: FqRelatedSeries): void => {
        this.switchRelatedSeries(entry);
      },
    })
  }

  /** 剧评半模态：公共 FqCommentSheet + 剧评接口加载器 + 剧评回复 cursor 加载器
   *  （首拉 Loading / 错误重试 / 空态 / cursor 分页列表，评论为整部剧的；
   *  回复展开走 series 剧评回复端点，游标由 FqReplySection 记账）。 */
  @Builder
  private CommentsSheetBuilder() {
    FqCommentSheet({
      bookId: PlayerNavParams.contentId,
      fontColor: $r('sys.color.font_primary'),
      commentLabel: '剧评',
      cursorLoader: (refresh: boolean): Promise<FqBookCommentPage> => this.loadSeriesComments(refresh),
      replyCursorLoader: (commentId: string, cursor: string): Promise<FqCommentReplyPage> =>
        FqBackend.get().seriesCommentReplies(PlayerNavParams.contentId, commentId, cursor),
      openToken: this.commentOpenToken,
    })
  }

  /**
    * 离线缓存选集半模态（公共 FqCacheSheet 组件，CommonSheet 承载）：
    * 标题栏主标题 + 右侧「管理」「关闭」菜单；>30 集分页条横向滚动直达；
    * 集数网格复选（已缓存置灰打勾、任务态实时进度/排队/暂停/失败、
    * 选中橙底描边打勾、默认全选未缓存集）、全选 + 下载按钮。
    */
  @Builder
  private CacheSheetBuilder() {
    FqCacheSheet({
      sheetTitle: `离线缓存 · ${this.title}`,
      items: this.episodes,
      currentIndex: this.index,
      downloadedIds: this.cacheDownloadedIds,
      taskViewOf: (itemId: string): FqCacheTaskView | null => this.dl.taskOf(itemId),
      openToken: this.cacheOpenToken,
      itemLabel: '集',
      showBack: this.cacheFromSettings,
      backClick: (): void => {
        // 播放设置进入：返回重开播放设置（主设置页）
        this.closeCacheSheet();
        this.openSettings();
      },
      manageClick: (): void => {
        this.closeCacheSheet();
        NavPathUtils.push(ROUTE_CACHED_DRAMAS);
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

  /** 打开离线缓存选集半模态：刷新缓存/勾选状态（默认全选未缓存集）。
   *  fromSettings：播放设置进入（标题栏带返回钮，返回重开播放设置）；
   *  横屏沉浸全屏：改走右侧边栏（与切集/播放设置同款 UI，不退全屏）；
   *  其余形态（竖屏全屏/非全屏）原样呼出底部 sheet（openToken 驱动组件重置定位）。 */
  private openCacheSheet(fromSettings: boolean = false): void {
    if (this.episodes.length === 0) {
      this.getUIContext().getPromptAction().showToast({ message: '剧集目录加载中', duration: 1500 });
      return;
    }
    this.cacheFromSettings = fromSettings;
    this.closeSettings();
    if (this.fullScreen && this.isLandscapeVideo()) {
      this.refreshCacheSheetState();
      this.locateSideCacheToCurrent();
      this.openSidePanel('cache');
      return;
    }
    if (this.sidePanel.length > 0) {
      this.closeSidePanel();
    }
    if (this.fullScreen) {
      // 全屏（竖屏片源）缓存 sheet 打开期间暂停控件自动隐藏（关闭后恢复空闲计时）
      this.cancelFsHide();
    }
    this.refreshCacheSheetState();
    this.cacheOpenToken += 1;
    this.getUIContext().animateTo({ duration: 200 }, (): void => {
      this.cacheSheetVisible = true;
    });
  }

  /** 侧边栏缓存面板打开后定位当前集（分页条选中段跟随）。 */
  private locateSideCacheToCurrent(): void {
    this.cancelCacheLocate();
    this.sideCachePage = Math.floor(this.index / FQ_CACHE_PAGE_SIZE);
    this.cacheLocateTimer = setTimeout((): void => {
      this.cacheLocateTimer = 0;
      this.sideCacheScroller.scrollToIndex(this.index, false, ScrollAlign.CENTER);
    }, 120);
  }

  /** 缓存格：已缓存置灰打勾 / 任务态橙色（进度%/排队/暂停/失败）/ 可选集（选中橙底描边打勾）。 */
  @Builder
  private CacheEpisodeCell(episode: FqChapter, index: number, dark: boolean) {
    Row({ space: 3 }) {
      Text(this.cacheCellLabel(episode, index))
        .fontSize(13)
        .fontColor(this.cacheCellTextColor(episode, dark))
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
      if (this.cacheCellShowCheck(episode)) {
        SymbolGlyph($r('sys.symbol.checkmark'))
          .fontSize(13)
          .fontColor([this.cacheCellTextColor(episode, dark)])
      }
    }
    .height(32)
    .width('100%')
    .padding({ left: 6, right: 6 })
    .borderRadius(8)
    .backgroundColor(this.cacheCellBg(episode, dark))
    .border({ width: this.cacheCellSelected(episode) ? 1 : 0, color: appState.accentColor })
    .justifyContent(FlexAlign.Center)
    .alignItems(VerticalAlign.Center)
    .onClick((): void => {
      this.onCacheCellClick(episode);
    })
  }

  private cancelCacheLocate(): void {
    if (this.cacheLocateTimer !== 0) {
      clearTimeout(this.cacheLocateTimer);
      this.cacheLocateTimer = 0;
    }
  }

  /** 缓存分页条尾段下标。 */
  private cacheLastPage(): number {
    return Math.max(0, Math.ceil(this.episodes.length / FQ_CACHE_PAGE_SIZE) - 1);
  }

  /** 缓存分页条标签（「1-30」「31-60」…）。 */
  private cachePageLabels(): string[] {
    const labels: string[] = [];
    const pages: number = this.cacheLastPage() + 1;
    for (let page: number = 0; page < pages; page++) {
      const start: number = page * FQ_CACHE_PAGE_SIZE + 1;
      const end: number = Math.min((page + 1) * FQ_CACHE_PAGE_SIZE, this.episodes.length);
      labels.push(`${start}-${end}`);
    }
    return labels;
  }

  /** 刷新缓存 sheet 状态：已缓存集合 + 默认全选未缓存集。 */
  private refreshCacheSheetState(): void {
    const cached: Set<string> = FqDramaCacheStore.cachedEpisodeIds(PlayerNavParams.contentId);
    this.cacheDownloadedIds = cached;
    const selected: Set<string> = new Set<string>();
    for (const episode of this.episodes) {
      if (!cached.has(episode.itemId)) {
        selected.add(episode.itemId);
      }
    }
    this.cacheSelectedIds = selected;
  }

  /** 关闭离线缓存半模态：延迟一拍置 isShow（面板事件内同步改 isShow 会被框架丢弃）。 */
  private closeCacheSheet(): void {
    const token: number = ++this.cacheCloseToken;
    setTimeout((): void => {
      if (token === this.cacheCloseToken) {
        this.getUIContext().animateTo({ duration: 200 }, (): void => {
          this.cacheSheetVisible = false;
        });
        this.resumeFsAutoHide();
      }
    }, 0);
  }

  /** 未缓存集数（全选按钮置灰判定）。 */
  private cachePendingCount(): number {
    let count: number = 0;
    for (const episode of this.episodes) {
      if (!this.cacheDownloadedIds.has(episode.itemId)) {
        count++;
      }
    }
    return count;
  }

  /** 全选判定（存在未缓存集且全部已勾选）。 */
  private cacheAllSelected(): boolean {
    if (this.cachePendingCount() === 0) {
      return false;
    }
    for (const episode of this.episodes) {
      if (!this.cacheDownloadedIds.has(episode.itemId) && !this.cacheSelectedIds.has(episode.itemId)) {
        return false;
      }
    }
    return true;
  }

  /** 全选/取消全选未缓存集。 */
  private toggleCacheSelectAll(): void {
    if (this.cachePendingCount() === 0) {
      return;
    }
    if (this.cacheAllSelected()) {
      this.cacheSelectedIds = new Set<string>();
      return;
    }
    const selected: Set<string> = new Set<string>();
    for (const episode of this.episodes) {
      if (!this.cacheDownloadedIds.has(episode.itemId)) {
        selected.add(episode.itemId);
      }
    }
    this.cacheSelectedIds = selected;
  }

  /** 缓存格点击：已缓存不响应；失败重试/暂停继续；可选集勾选切换。 */
  private onCacheCellClick(episode: FqChapter): void {
    if (this.cacheDownloadedIds.has(episode.itemId)) {
      return;
    }
    const task: FqDramaDownloadTask | null = this.dl.taskOf(episode.itemId);
    if (task !== null) {
      if (task.status === DramaDownloadStatus.Failed) {
        this.dl.retry(episode.itemId);
      } else if (task.status === DramaDownloadStatus.Paused) {
        this.dl.resume(episode.itemId);
      }
      return;
    }
    const next: Set<string> = new Set<string>(this.cacheSelectedIds);
    if (next.has(episode.itemId)) {
      next.delete(episode.itemId);
    } else {
      next.add(episode.itemId);
    }
    this.cacheSelectedIds = next;
  }

  /** 下载勾选集（FqCacheSheet/侧边栏回传 itemId 数组；已完整缓存/已在队列的
   *  enqueue 内部跳过），完成后清空侧边栏勾选。 */
  private confirmCacheDownload(itemIds: string[]): void {
    if (itemIds.length === 0) {
      return;
    }
    for (let i: number = 0; i < this.episodes.length; i++) {
      const episode: FqChapter | undefined = this.episodes[i];
      if (episode !== undefined && itemIds.includes(episode.itemId)) {
        this.dl.enqueue(PlayerNavParams.contentId, episode.itemId, episode.title,
          this.title, PlayerNavParams.cover, PlayerNavParams.kind, i + 1, false,
          this.qualityPreference, this.hongguoSession ? (this.hongguoRawChapters.get(i) ?? '') : '');
      }
    }
    this.cacheSelectedIds = new Set<string>();
  }

  /** 缓存任务格点击（FqCacheSheet 转发）：失败重试 / 暂停继续。 */
  private onCacheTaskClick(itemId: string): void {
    const task: FqDramaDownloadTask | null = this.dl.taskOf(itemId);
    if (task === null) {
      return;
    }
    if (task.status === DramaDownloadStatus.Failed) {
      this.dl.retry(itemId);
    } else if (task.status === DramaDownloadStatus.Paused) {
      this.dl.resume(itemId);
    }
  }

  /** 侧边栏勾选集转有序 itemId 数组（按剧集目录顺序）。 */
  private cacheSelectedIdList(): string[] {
    const itemIds: string[] = [];
    for (const episode of this.episodes) {
      if (this.cacheSelectedIds.has(episode.itemId)) {
        itemIds.push(episode.itemId);
      }
    }
    return itemIds;
  }

  /** 缓存格是否选中（未缓存、无任务且已勾选，橙色描边判定）。 */
  private cacheCellSelected(episode: FqChapter): boolean {
    return !this.cacheDownloadedIds.has(episode.itemId)
      && this.dl.taskOf(episode.itemId) === null
      && this.cacheSelectedIds.has(episode.itemId);
  }

  /** 缓存格文案：已缓存 / 任务态（下载百分比）/ 第 N 集。 */
  private cacheCellLabel(episode: FqChapter, index: number): string {
    if (this.cacheDownloadedIds.has(episode.itemId)) {
      return '已缓存';
    }
    const task: FqDramaDownloadTask | null = this.dl.taskOf(episode.itemId);
    if (task !== null) {
      if (task.status === DramaDownloadStatus.Downloading) {
        if (task.totalBytes > 0) {
          return `${Math.floor(task.receivedBytes / task.totalBytes * 100)}%`;
        }
        return '下载中';
      }
      if (task.status === DramaDownloadStatus.Waiting) {
        return '排队中';
      }
      if (task.status === DramaDownloadStatus.Paused) {
        return '已暂停';
      }
      if (task.status === DramaDownloadStatus.Failed) {
        return '失败';
      }
      return '已缓存';
    }
    return `第 ${index + 1} 集`;
  }

  /** 缓存格文字色：已缓存系统三级、失败红、任务/选中橙、普通系统主色。 */
  private cacheCellTextColor(episode: FqChapter, dark: boolean): ResourceColor {
    if (this.cacheDownloadedIds.has(episode.itemId)) {
      return dark ? FQ_DARK_TERTIARY_TEXT : $r('sys.color.font_tertiary');
    }
    const task: FqDramaDownloadTask | null = this.dl.taskOf(episode.itemId);
    if (task !== null) {
      if (task.status === DramaDownloadStatus.Failed) {
        return '#FFD33918';
      }
      return appState.accentColor;
    }
    if (this.cacheSelectedIds.has(episode.itemId)) {
      return appState.accentColor;
    }
    return dark ? Color.White : $r('sys.color.font_primary');
  }

  /** 缓存格底色：任务/选中主题色 8% 底，其余浅色黑 6% / 深色白 15% 底。 */
  private cacheCellBg(episode: FqChapter, dark: boolean): ResourceColor {
    if (!this.cacheDownloadedIds.has(episode.itemId)
      && (this.dl.taskOf(episode.itemId) !== null || this.cacheSelectedIds.has(episode.itemId))) {
      return FqColorUtils.withOpacity(appState.accentColor, 0.08);
    }
    return dark ? FQ_DARK_CARD_BG : '#0F000000';
  }

  /** 缓存格尾随勾：已缓存或选中。 */
  private cacheCellShowCheck(episode: FqChapter): boolean {
    return this.cacheDownloadedIds.has(episode.itemId) || this.cacheCellSelected(episode);
  }

  /** 播放设置半模态（公共 FqPlayerSettingsSheet：HDS 标题栏 + 播放设置/弹幕设置两级页；
   *  弹幕设置页 nav 返回按钮回播放设置、右上「恢复默认」，参数与事件桥接本页业务状态）。 */
  @Builder
  private SettingsSheetBuilder() {
    FqPlayerSettingsSheet({
      page: this.settingsPage,
      speed: this.player.state.speed,
      speedPreview: this.speedPreview,
      danmakuOn: this.danmakuOn,
      hwdecOn: this.hwDecode,
      fillScreen: this.fillScreen,
      longPressBoostSpeed: this.longPressBoostSpeed,
      danmakuIsLandscape: this.isLandscapeDanmaku(),
      alphaPercent: this.danmakuAlphaPercent,
      speedTier: this.danmakuSpeedTier,
      lineCount: this.danmakuLineCount,
      lineSpaceTier: this.danmakuLineSpaceTier,
      sizeTier: this.danmakuSizeTier,
      bgTransparent: this.danmakuBgTransparent,
      speedCommit: (value: number): void => {
        this.player.setSpeed(value);
        FqAppSettingsStore.setVideoPlaybackRate(value);
      },
      speedPreviewChange: (value: number): void => {
        this.speedPreview = value;
      },
      danmakuToggle: (on: boolean): void => {
        this.toggleDanmaku();
      },
      hwdecToggle: (on: boolean): void => {
        this.setHwDecode(on);
      },
      fillToggle: (fill: boolean): void => {
        this.setFillScreen(fill);
      },
      longPressBoostChange: (speed: number): void => {
        this.setLongPressBoostSpeed(speed);
      },
      rowClick: (key: string): void => {
        this.onSettingRowClick(key);
      },
      alphaChange: (value: number): void => {
        this.setDanmakuAlpha(value);
      },
      speedTierChange: (tier: number): void => {
        this.setDanmakuSpeedTier(tier);
      },
      lineCountChange: (count: number): void => {
        this.setDanmakuLineCount(count);
      },
      lineSpaceTierChange: (tier: number): void => {
        this.setDanmakuLineSpaceTier(tier);
      },
      sizeTierChange: (tier: number): void => {
        this.setDanmakuSizeTier(tier);
      },
      bgTransparentChange: (on: boolean): void => {
        this.setDanmakuBgTransparent(on);
      },
      backClick: (): void => {
        this.settingsPage = '';
      },
      resetClick: (): void => {
        this.resetDanmakuSettings();
      },
      closeClick: (): void => {
        this.closeSettings();
      },
    })
  }

  /** 设置行点击：听视频进听剧模式页；离线缓存呼出缓存选集半模态；
   * 分享拉起系统分享面板（直达链接）；流转拉起接续设备选择面板；
   * 弹幕设置进二级设置页；操作说明重新弹出手势引导（倍速/弹幕行右侧控件自理）。 */
  private onSettingRowClick(key: string): void {
    // 书源视频：缓存/下载同番茄体系（自动缓存 + 手动下载），听剧/分享/流转不适用
    if (this.legadoCtx !== null && (key === 'listen' || key === 'share' || key === 'continue')) {
      this.closeSettings();
      this.legadoFeatureUnavailable();
      return;
    }
    if (key === 'cache') {
      this.openCacheSheet(true);
    } else if (key === 'listen') {
      this.openListenMode();
    } else if (key === 'share') {
      this.closeSettings();
      FqShareKit.shareVideo();
    } else if (key === 'continue') {
      this.closeSettings();
      FqContinueKit.startInAppContinuation();
    } else if (key === 'danmakuSettings') {
      this.settingsPage = 'danmaku';
    } else if (key === 'gestureGuide') {
      if (this.sidePanel.length > 0) {
        this.closeSidePanel();
      } else {
        this.closeSettings();
      }
      this.showGestureGuide(this.fullScreen ? 1 : 0);
    }
  }

  /** 首次看视频自动弹手势说明（非全屏/全屏各自首次触发，按当前状态显示对应页）。 */
  private maybeShowFirstGestureGuide(): void {
    if (this.gestureGuideVisible) {
      return;
    }
    if (this.fullScreen) {
      if (!FqAppSettingsStore.isVideoFullscreenGestureGuideShown()) {
        FqAppSettingsStore.setVideoFullscreenGestureGuideShown(true);
        this.showGestureGuide(1);
      }
      return;
    }
    if (FqAppSettingsStore.isVideoGestureGuideShown()) {
      return;
    }
    FqAppSettingsStore.setVideoGestureGuideShown(true);
    this.showGestureGuide(0);
  }

  /** 标记全屏手势说明已展示（首次进入全屏时触发一次）。 */
  private maybeShowFirstFullscreenGestureGuide(): void {
    if (FqAppSettingsStore.isVideoFullscreenGestureGuideShown()) {
      return;
    }
    FqAppSettingsStore.setVideoFullscreenGestureGuideShown(true);
    this.showGestureGuide(1);
  }

  /** 弹出手势操作说明浮层（page：0 非全屏 / 1 全屏；全屏暂停控件自动隐藏）。 */
  private showGestureGuide(page: number): void {
    this.gestureGuidePage = page === 1 ? 1 : 0;
    this.gestureGuideVisible = true;
    if (this.fullScreen) {
      this.cancelFsHide();
    }
  }

  /** 关闭手势操作说明浮层（全屏恢复控件自动隐藏计时）。 */
  private closeGestureGuide(): void {
    if (!this.gestureGuideVisible) {
      return;
    }
    this.gestureGuideVisible = false;
    if (this.fullScreen) {
      this.resumeFsAutoHide();
    }
  }

  /**
   * 听视频（fqapp listen_mode_page 语义）：暂停视频页播放，推入听视频页
   * （独立 mpv 只听不看）；全屏沉浸先退全屏。已看/续播由听视频页写入同键
   * FqWatchedStore，退出回传结果由 onNavShown 消费续看。
   */
  private openListenMode(): void {
    if (this.legadoCtx !== null) {
      this.closeSettings();
      this.legadoFeatureUnavailable();
      return;
    }
    if (this.episodes.length === 0) {
      this.getUIContext().getPromptAction().showToast({ message: '剧集目录加载中', duration: 1500 });
      return;
    }
    if (this.fullScreen) {
      this.exitFullscreen();
    }
    this.closeSettings();
    if (this.sidePanel.length > 0) {
      this.closeSidePanel();
    }
    this.player.pause();
    this.saveCurrentProgress();
    // 让路听视频页：释放本页 AVSession/后台任务（通知栏由听视频会话接管）
    this.media.release();
    ListenVideoNavParams.contentId = PlayerNavParams.contentId;
    ListenVideoNavParams.kind = PlayerNavParams.kind;
    ListenVideoNavParams.title = this.title;
    ListenVideoNavParams.cover = PlayerNavParams.cover;
    ListenVideoNavParams.chapters = this.episodes;
    ListenVideoNavParams.startIndex = this.index;
    ListenVideoNavParams.startPositionSec = this.player.state.position;
    ListenVideoNavParams.resultIndex = -1;
    ListenVideoNavParams.resultPositionSec = 0;
    // 预览模式（分享「保持我的进度」）透传：听视频页同样不写已看/续播
    ListenVideoNavParams.previewNoSave = this.previewNoSave;
    this.listenReturnPending = true;
    NavPathUtils.push(ROUTE_LISTEN_VIDEO);
  }

  /**
   * NavDestination 显示回调（含从听视频页返回）：按听到的集/位置续看
   * （fqapp sync_progress_strategy_listen_mode）并自动续播——
   * 跨集走切集链路偏移起播（open 自动播），同集 seek 到听到位置后 play；
   * 续播记录由听视频页退出时写入，这里跳过 loadEpisode 的旧集回写。
   */
  private onNavShown(): void {
    // 剧集缓存管理页删除后返回：离线缓存 sheet/侧边栏还开着的话同步刷新
    // 已缓存集合与任务态（删除不会主动通知播放页，不刷新会一直显示已缓存）。
    if (this.cacheSheetVisible || this.sidePanel === 'cache') {
      this.refreshCacheSheetState();
    }
    if (!this.listenReturnPending) {
      return;
    }
    this.listenReturnPending = false;
    const listenIndex: number = ListenVideoNavParams.resultIndex;
    const listenPos: number = ListenVideoNavParams.resultPositionSec;
    ListenVideoNavParams.resultIndex = -1;
    ListenVideoNavParams.resultPositionSec = 0;
    if (listenIndex < 0) {
      return;
    }
    if (listenIndex !== this.index && listenIndex < this.episodes.length) {
      this.pendingResumeSec = listenPos > 0 ? listenPos : -1;
      // 听视频页已把（新集,听到位置）写入 FqWatchedStore：
      // loadEpisode 跳过旧集续播回写与新集 0 位置覆盖，起播位置由 Media start 对齐
      this.listenReturnSwitch = true;
      this.loadEpisode(listenIndex);
      // 中央按钮随新集起播短暂显示暂停态，3s 自动隐藏（对齐手动点击播放）
      this.centerBtnVisible = true;
      this.scheduleCenterHide();
      return;
    }
    if (listenPos > 0) {
      this.player.seek(listenPos);
    }
    // 退出听视频自动续播 + 重建 openListenMode 让路的 AVSession/后台任务
    this.player.play();
    this.media.ensureSession('video');
    this.media.startBackground();
    this.pushMediaMetadata();
    this.syncMediaState(true);
    // 中央按钮短暂显示暂停态，3s 自动隐藏（对齐手动点击播放的交互）
    this.centerBtnVisible = true;
    this.scheduleCenterHide();
  }

  /** AVSession 元数据推送（剧名/集名/时长/封面）。 */
  private pushMediaMetadata(): void {
    const episode: FqChapter | undefined = this.episodes[this.index];
    this.media.updateMetadata(
      `${PlayerNavParams.contentId}:${episode !== undefined ? episode.itemId : this.index}`,
      this.title,
      episode !== undefined ? episode.title : '',
      this.player.state.duration,
      this.coverUrl);
  }

  /** AVSession 播放态立即同步（播放意图优先，绕过 mpv 状态异步）+ 画中画按钮状态。 */
  private syncMediaState(playing: boolean): void {
    this.media.syncPlayback(true, playing, this.player.state.speed, this.player.state.position);
    const controller: PiPWindow.PiPController | null = this.pipController;
    if (controller !== null) {
      try {
        controller.updatePiPControlStatus(PiPWindow.PiPControlType.VIDEO_PLAY_PAUSE,
          playing ? PiPWindow.PiPControlStatus.PLAY : PiPWindow.PiPControlStatus.PAUSE);
      } catch (error) {
        // 控制器未创建/已销毁时忽略
      }
    }
  }

  // ---------------------------------------------------------------------------
  // 画中画（设置开启 + 系统支持：退后台自动小窗续播；关小窗暂停保存）
  // ---------------------------------------------------------------------------

  /** 播放页回到前台显示（NavDestination onShown，含从听视频页返回）：
   *  取消待执行的延迟解除武装，再重新武装画中画退后台自动拉起。 */
  private onNavPipShown(): void {
    this.onNavShown();
    this.pipHideToken += 1;
    this.setPipAutoStart(true);
  }

  /** 播放页被覆盖/退出（NavDestination onHidden）：延迟解除画中画自动拉起——
   *  应用切后台也会触发 onHidden，此时须保持武装让小窗正常拉起，
   *  延迟后按 appState.appInBackground 判定：仅页内路由覆盖（推听视频页等）才真正解除。 */
  private onNavPipHidden(): void {
    this.pipHideToken += 1;
    const token: number = this.pipHideToken;
    setTimeout((): void => {
      if (token !== this.pipHideToken || appState.appInBackground) {
        return;
      }
      this.setPipAutoStart(false);
    }, 200);
  }

  /** 前台创建画中画控制器（XComponent 方式：画面 + 播放/暂停 + 上一集/下一集）。 */
  private setupPip(): void {
    if (!PiPWindow.isPiPEnabled() || !FqAppSettingsStore.isPipVideoEnabled()) {
      return;
    }
    const context: common.UIAbilityContext | null = appState.abilityContext;
    if (context === null || this.pipController !== null || this.pipCreating) {
      return;
    }
    this.pipCreating = true;
    // 画中画还原锚点：手机端 Index / PC 侧边栏 PcMainLayout 的 Navigation id
    const pcLayout: boolean = useSidebarLayout(appState.WidthBp, appState.windowWidthVp, appState.displayWidthVp);
    const config: PiPWindow.PiPConfiguration = {
      context: context,
      componentController: this.player,
      navigationId: pcLayout ? 'pc_main_nav' : 'main_nav',
      templateType: PiPWindow.PiPTemplateType.VIDEO_PLAY,
      controlGroups: [PiPWindow.VideoPlayControlGroup.VIDEO_PREVIOUS_NEXT],
    };
    PiPWindow.create(config).then((controller: PiPWindow.PiPController): void => {
      this.pipCreating = false;
      // 离页后 create 才返回：控制器直接停用丢弃，绝不武装自动拉起
      if (this.pipDisposed) {
        try {
          controller.setAutoStartEnabled(false);
          controller.off('stateChange');
          controller.off('controlEvent');
        } catch (error) {
          // 控制器状态异常时忽略
        }
        controller.stopPiP().catch((): void => {
          // 小窗未启动时停止报错忽略
        });
        return;
      }
      this.pipController = controller;
      // 控制器就位即同步当前片源尺寸（视频先于控制器就绪的补推；后续变化走 @Monitor）
      this.syncPipContentSize();
      controller.on('stateChange', (state: PiPWindow.PiPState, reason: string): void => {
        this.onPipStateChange(state, reason);
      });
      controller.on('controlEvent', (control: PiPWindow.ControlEventParam): void => {
        this.onPipControlEvent(control);
      });
      // 播放页正在显示：先武装退后台自动拉起（须前台调用），再查系统开关，
      // 避免系统开关查询异常中断武装导致退后台小窗拉不起来
      this.setPipAutoStart(true);
      // 系统「自动启动画中画」开关：关时退后台不豁免暂停（小窗拉不起来，只有声音没有画面）
      try {
        controller.getPiPSettingSwitch().then((enabled: boolean): void => {
          this.pipSystemSwitch = enabled;
        }).catch((): void => {
          // 查询失败按系统开关开启处理（保画中画功能）
          this.pipSystemSwitch = true;
        });
      } catch (error) {
        // 查询同步异常同样按系统开关开启处理
        this.pipSystemSwitch = true;
      }
    }).catch((): void => {
      // 创建失败静默降级：不影响正常播放（画中画为可选能力）
      this.pipCreating = false;
    });
  }

  /** 视频尺寸就绪/变化（起播、切集、换清晰度）即同步画中画小窗比例（@Trace 深层路径监听）。 */
  @Monitor('player.state.videoParams.dw', 'player.state.videoParams.dh')
  onPipVideoSizeChange(): void {
    this.syncPipContentSize();
  }

  /** 向画中画控制器同步视频内容尺寸（updateContentSize：小窗比例跟随片源比例，消除黑边）。
   *  force=true 时跳过等值守卫强制重推：小窗拉起（STARTED）时启动前的 updateContentSize
   *  未必已生效（窗口尚不存在），须在窗口存活期间重推一次让比例实时校正。 */
  private syncPipContentSize(force: boolean = false): void {
    const controller: PiPWindow.PiPController | null = this.pipController;
    if (controller === null) {
      return;
    }
    const dw: number = Math.round(this.player.state.videoParams.dw);
    const dh: number = Math.round(this.player.state.videoParams.dh);
    if (dw <= 0 || dh <= 0 || (!force && dw === this.pipContentW && dh === this.pipContentH)) {
      return;
    }
    try {
      controller.updateContentSize(dw, dh);
      this.pipContentW = dw;
      this.pipContentH = dh;
    } catch (error) {
      // 控制器未创建/已销毁（401）时忽略；留日志便于定位小窗比例异常
      hilog.warn(0x0001, FQ_PIP_LOG_TAG,
        `updateContentSize failed: dw=${dw}, dh=${dh}, err=${JSON.stringify(error)}`);
    }
  }

  /** 画中画小窗诊断：拉起后记录窗口实际尺寸与片源尺寸，用于定位竖屏片源比例异常。 */
  private logPipWindowSize(): void {
    const controller: PiPWindow.PiPController | null = this.pipController;
    if (controller === null) {
      return;
    }
    const dw: number = this.player.state.videoParams.dw;
    const dh: number = this.player.state.videoParams.dh;
    controller.getPiPWindowInfo().then((info: PiPWindow.PiPWindowInfo): void => {
      hilog.info(0x0001, FQ_PIP_LOG_TAG,
        `pip window: ${info.size.width}x${info.size.height}, scale=${info.size.scale}, video: ${dw}x${dh}`);
    }).catch((): void => {
      // 窗口信息查询失败不影响播放
    });
  }

  /**
   * 武装/解除画中画退后台自动拉起：仅播放页前台显示期间武装
   * （onShown 武装、onHidden/离页解除），退出播放页后画中画不再生效。
   */
  private setPipAutoStart(enable: boolean): void {
    const controller: PiPWindow.PiPController | null = this.pipController;
    if (controller === null) {
      return;
    }
    this.pipArmed = enable;
    try {
      controller.setAutoStartEnabled(enable);
    } catch (error) {
      // 控制器状态异常时忽略
    }
  }

  /**
   * 离页销毁画中画：先停播（退出播放页不再有视频声音），再解除自动拉起 +
   * 退订事件 + 关小窗；create 迟到的结果也一并作废（pipDisposed）。
   */
  private teardownPip(): void {
    this.pipDisposed = true;
    // 作废 onHidden 可能挂起的延迟解除武装令牌（离页已同步解除）
    this.pipHideToken += 1;
    const controller: PiPWindow.PiPController | null = this.pipController;
    if (controller !== null && this.player.state.playing) {
      this.player.pause();
      this.saveCurrentProgress();
      this.syncMediaState(false);
    }
    this.pipController = null;
    this.pipArmed = false;
    this.pipStarted = false;
    if (controller === null) {
      return;
    }
    try {
      controller.setAutoStartEnabled(false);
      controller.off('stateChange');
      controller.off('controlEvent');
    } catch (error) {
      // 控制器状态异常时忽略
    }
    controller.stopPiP().catch((): void => {
      // 小窗未启动时停止报错忽略
    });
  }

  /** 画中画状态回调：用户主动关小窗（关闭按钮/拖拽删除）暂停并保存续播进度；
   *  小窗异常终止（ERROR）同样停播，避免退后台只剩声音没有小窗。 */
  private onPipStateChange(state: PiPWindow.PiPState, reason: string): void {
    if (state === PiPWindow.PiPState.STARTED) {
      this.pipStarted = true;
      // 小窗拉起兜底再同步一次比例：启动前的 updateContentSize 未必生效，
      // 窗口存活期间强制重推让比例实时校正（横屏默认比例碰巧正确、竖屏会黑边）
      this.syncPipContentSize(true);
      this.logPipWindowSize();
      return;
    }
    if (state === PiPWindow.PiPState.STOPPED) {
      this.pipStarted = false;
      if (reason === 'panelActionDelete' || reason === 'dragDelete') {
        this.player.pause();
        this.saveCurrentProgress();
        this.syncMediaState(false);
      }
      return;
    }
    if (state === PiPWindow.PiPState.ERROR) {
      this.pipStarted = false;
      if (this.player.state.playing) {
        this.player.pause();
        this.saveCurrentProgress();
        this.syncMediaState(false);
      }
    }
  }

  /** 画中画控制事件：播放/暂停、上一集/下一集（对齐播控中心语义）。 */
  private onPipControlEvent(control: PiPWindow.ControlEventParam): void {
    if (control.controlType === PiPWindow.PiPControlType.VIDEO_PLAY_PAUSE) {
      if (control.status === PiPWindow.PiPControlStatus.PLAY) {
        this.player.play();
        this.syncMediaState(true);
      } else {
        this.player.pause();
        this.saveCurrentProgress();
        this.syncMediaState(false);
      }
      return;
    }
    if (control.controlType === PiPWindow.PiPControlType.VIDEO_NEXT) {
      this.nextEpisode();
      return;
    }
    if (control.controlType === PiPWindow.PiPControlType.VIDEO_PREVIOUS) {
      if (this.player.state.position > 3) {
        this.player.seek(0);
        return;
      }
      if (this.index > 0) {
        this.loadEpisode(this.index - 1);
      } else {
        this.player.seek(0);
      }
    }
  }

  /** 播控中心快进/快退 ±sec 秒（夹在 [0, 时长]；同步弹幕、续播进度与播放态）。 */
  private skipPosition(sec: number, forward: boolean): void {
    const target: number = forward
      ? Math.min(this.player.state.position + sec, this.player.state.duration)
      : Math.max(this.player.state.position - sec, 0);
    this.player.seek(target);
    this.seekDanmaku(target * 1000);
    this.saveCurrentProgress();
    this.syncMediaState(this.player.state.playing);
  }

  /** AVSession 周期同步（1s 节流内含；时长事件到达后补发元数据）+ 视听统计累计。 */
  private mediaTick(): void {
    const duration: number = this.player.state.duration;
    if (duration > 0 && Math.abs(duration - this.mediaDurationSynced) > 0.5) {
      this.mediaDurationSynced = duration;
      this.pushMediaMetadata();
    }
    // 封面拉取失败自动退避重试（成功后幂等），后台胶囊/播控中心不再永久缺封面
    this.media.ensureCoverLoaded(this.coverUrl);
    this.media.syncPlayback(false, this.player.state.playing, this.player.state.speed,
      this.player.state.position);
    // 播放中累计视听统计（每 15s 落一次按书+全局），并按 20s 心跳重申常亮防系统超时回收
    if (this.player.state.playing) {
      this.statsSec += 1;
      if (this.statsSec >= 15) {
        this.statsSec = 0;
        FqReadStatsStore.addBookSeconds(PlayerNavParams.contentId, 15,
          PlayerNavParams.kind, PlayerNavParams.title, PlayerNavParams.cover);
      }
      if (!this.pageHidden && !appState.appInBackground && this.errorMsg.length === 0) {
        this.keepScreenTick += 1;
        if (this.keepScreenTick >= 20) {
          this.keepScreenTick = 0;
          FqWindowManager.setKeepScreenOn('player', true, true);
        }
      }
    } else {
      this.statsSec = 0;
      this.keepScreenTick = 0;
      if (!this.loading) {
        FqWindowManager.setKeepScreenOn('player', false);
      }
    }
  }

  /** 全屏顶栏状态刷新（1s tick）：电量仅值变化才赋值，避免整栏重渲染（时钟由 TextClock 自渲染）。 */
  private statusTick(): void {
    const percent: number = batteryInfo.batterySOC;
    if (percent !== this.fsBatteryPercent) {
      this.fsBatteryPercent = percent;
    }
    const charging: boolean =
      batteryInfo.chargingStatus === batteryInfo.BatteryChargeState.ENABLE;
    if (charging !== this.fsBatteryCharging) {
      this.fsBatteryCharging = charging;
    }
  }

  /** 全屏顶栏电量图标：充电 battery_bolt；否则按系统电量档位（对齐漫画页映射）。 */
  private batteryIcon(): Resource {
    if (this.fsBatteryCharging) {
      return $r('sys.symbol.battery_bolt');
    }
    const level: number = this.fsBatteryPercent;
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

  /** 倍速显示文案（拖动中取预览值；最多两位小数去尾零，如 0.75× / 1× / 1.5×）。 */
  private speedLabel(): string {
    const value: number = this.speedPreview >= 0 ? this.speedPreview : this.player.state.speed;
    const rounded: number = Math.round(value * 100) / 100;
    return `${rounded}×`;
  }

  /** 断点倍速高亮判定（当前值取拖动预览优先；容差内视为命中该断点）。 */
  private isCurrentSpeedStep(step: number): boolean {
    const value: number = this.speedPreview >= 0 ? this.speedPreview : this.player.state.speed;
    return Math.abs(value - step) < FQ_SPEED_MATCH_TOLERANCE;
  }

  // ---------------------------------------------------------------------------
  // 横屏全屏右侧边栏（选集/播放设置）
  // ---------------------------------------------------------------------------

  /** 侧边栏·选集（公共 FqPlayerSidebar 壳：标题「选集」+ 右上「同系列」文本按钮 + 关闭）。 */
  @Builder
  private SideEpisodes() {
    FqPlayerSidebar({
      title: '选集',
      showRelated: true,
      relatedClick: (): void => {
        this.openRelatedSeries();
      },
      showLocate: true,
      locateClick: (): void => {
        // 定位当前集：分页条选中段跟随 + 滚动当前集竖直居中
        this.sideEpisodePage = Math.floor(this.index / FQ_CACHE_PAGE_SIZE);
        this.sideScroller.scrollToIndex(this.index, false, ScrollAlign.CENTER);
      },
      showFavorite: true,
      favoriteAtLeading: true,
      favoriteActive: this.inShelf,
      favoriteClick: (): void => {
        this.toggleShelf();
      },
      showClose: true,
      closeClick: (): void => {
        this.closeSidePanel();
      },
      panelBgColor: FQ_FS_SIDE_BG,
      scroller: this.sideScroller,
      doubleTapToTop: true,
      content: (): void => {
        this.SideEpisodesBody();
      },
    })
  }

  /** 侧边栏·选集内容体：>30 集分页条横向直达 + 4 列序号格（当前集橙、已看灰、普通白），点选切集并收起。 */
  @Builder
  private SideEpisodesBody() {
    Column() {
      if (this.episodes.length === 0) {
        Column() {
          Text('暂无剧集')
            .fontSize(14)
            .fontColor('#99FFFFFF')
        }
        .width('100%')
        .layoutWeight(1)
        .justifyContent(FlexAlign.Center)
      } else {
        if (this.episodes.length > FQ_CACHE_PAGE_SIZE) {
          this.SideEpisodePagingStrip()
        }
        Grid(this.sideScroller) {
          // LazyForEach 按需构建：上千集仅构建可视区格子；Repeat.virtualScroll
          // 复用节点会渲染错位（滚动后集数文案错乱），弃用
          LazyForEach(this.episodeSource, (episode: FqChapter, index: number) => {
            GridItem() {
              Row() {
                Text(`${index + 1}`)
                  .fontSize(15)
                  .fontWeight(index === this.index ? FontWeight.Bold : FontWeight.Normal)
                  .fontColor(this.sideEpisodeColor(index))
              }
              .width('100%')
              .aspectRatio(1)
              .justifyContent(FlexAlign.Center)
              .alignItems(VerticalAlign.Center)
              .borderRadius(8)
              .backgroundColor(index === this.index
                ? FqColorUtils.withOpacity(appState.accentColor, 0.1) : '#26FFFFFF')
              .onClick((): void => {
                this.closeSidePanel();
                this.loadEpisode(index);
              })
            }
          }, (episode: FqChapter): string => episode.itemId,
            { memoryOptimizationStrategy: LazyForEachMemOptStrategy.ENABLE_AUTO_CACHE_OPTIMIZATION })
        }
        .columnsTemplate('1fr 1fr 1fr 1fr')
        .columnsGap(8)
        .rowsGap(8)
        .scrollBar(BarState.Off)
        .padding({ left: 12, right: 12, top: 4, bottom: 16 })
        .width('100%')
        .layoutWeight(1)
        .onScrollIndex((first: number, last: number): void => {
          const page: number = Math.floor(first / FQ_CACHE_PAGE_SIZE);
          if (page !== this.sideEpisodePage && page >= 0 && page <= this.cacheLastPage()) {
            this.sideEpisodePage = page;
          }
        })
      }
    }
    .width('100%')
    .height('100%')
    // 避让浮动标题栏（状态栏 + 56 标题栏高；Grid 无 contentStartOffset，用外层 padding）
    .padding({ top: appState.topRect + 56 })
  }

  /** 侧边栏选集 >30 集分页条（深色，横向滚动直达 + 滚动联动；对齐非全屏选集面板分段条）。 */
  @Builder
  private SideEpisodePagingStrip() {
    Scroll() {
      Row({ space: 20 }) {
        ForEach(this.cachePageLabels(), (label: string, page: number) => {
          Text(label)
            .fontSize(14)
            .fontWeight(page === this.sideEpisodePage ? FontWeight.Bold : FontWeight.Normal)
            .fontColor(page === this.sideEpisodePage ? Color.White : FQ_DARK_TERTIARY_TEXT)
            .onClick((): void => {
              this.sideEpisodePage = page;
              this.sideScroller.scrollToIndex(page * FQ_CACHE_PAGE_SIZE, false, ScrollAlign.START);
            })
        }, (label: string) => label)
      }
      .padding({ left: 16, right: 16 })
    }
    .width('100%')
    .height(32)
    .scrollable(ScrollDirection.Horizontal)
    .scrollBar(BarState.Off)
  }

  // ---------------------------------------------------------------------------
  // PC 右侧详情侧边栏（fqapp 桌面停靠目录 desktop_video_chrome）
  // ---------------------------------------------------------------------------

  /** PC 详情侧边栏入口药丸（作品详情/评论/缓存/听剧/同系列，深色圆角芯片；芯片间留间隔）。 */
  @Builder
  private PcSidebarPill(label: string, onClick: () => void) {
    Text(label)
      .fontSize(13)
      .fontColor(Color.White)
      .padding({ left: 14, right: 14, top: 6, bottom: 6 })
      .borderRadius(15)
      .backgroundColor('#33FFFFFF')
      .margin({ right: 8, bottom: 8 })
      .onClick((): void => {
        onClick();
      })
  }

  /** PC 详情侧边栏选集 >30 集分页条（横向滚动直达 + 滚动联动）。 */
  @Builder
  private PcEpisodePagingStrip() {
    Scroll() {
      Row({ space: 16 }) {
        ForEach(this.cachePageLabels(), (label: string, page: number) => {
          Text(label)
            .fontSize(12)
            .fontWeight(page === this.pcEpisodePage ? FontWeight.Bold : FontWeight.Normal)
            .fontColor(page === this.pcEpisodePage ? Color.White : FQ_DARK_TERTIARY_TEXT)
            .onClick((): void => {
              this.pcEpisodePage = page;
              this.pcScroller.scrollToIndex(page * FQ_CACHE_PAGE_SIZE, false, ScrollAlign.START);
            })
        }, (label: string) => label)
      }
      .padding({ left: 2, right: 2 })
    }
    .width('100%')
    .height(24)
    .scrollable(ScrollDirection.Horizontal)
    .scrollBar(BarState.Off)
  }

  /**
   * PC 右侧详情侧边栏（fqapp 桌面停靠目录）：左缘关闭长条 + 剧名 + 设置按钮（顶栏原设置按钮移入）/
   * 共N集·第N集 / 简介 3 行 / 原著横幅 / 入口药丸（作品详情/评论/缓存/听剧/同系列）/ 选集头 /
   * 分页条 / 5 列选集网格（集数区独立滚动，滚动不动上方固定区，分段按钮直达）；
   * 同系列页顶部标题栏不显示；横竖屏片源、全屏与否均常驻，播放区缩窄让位。
   */
  @Builder
  private PcDetailSidebar() {
    if (this.pcSidebarCollapsed) {
      // 收起窄轨：只留展开钮（向左，展开拉回侧边栏）
      Column() {
        SymbolGlyph($r('sys.symbol.chevron_left'))
          .fontSize(20)
          .fontColor([Color.White])
      }
      .width(FQ_PC_SIDEBAR_CLOSE_STRIP_W)
      .height('100%')
      .backgroundColor(FQ_PC_DETAIL_SIDEBAR_BG)
      .justifyContent(FlexAlign.Center)
      .onClick((): void => {
        this.pcSidebarCollapsed = false;
      })
    } else {
      Row() {
        // 关闭长条：整个侧边栏左缘竖条，点击收起整个侧边栏
        Column() {
          SymbolGlyph($r('sys.symbol.chevron_right'))
            .fontSize(20)
            .fontColor(['#99FFFFFF'])
        }
        .width(FQ_PC_SIDEBAR_CLOSE_STRIP_W)
        .height('100%')
        .backgroundColor(FQ_PC_SIDEBAR_CLOSE_STRIP_BG)
        .justifyContent(FlexAlign.Center)
        .onClick((): void => {
          this.pcSidebarCollapsed = true;
        })

        Column() {
          if (this.pcPanel === 'related') {
            // 同系列页（选集头「同系列」/药丸进入）：标题栏返回按钮 + 深色双列卡片网格
            FqPlayerSidebar({
              title: '同系列剧',
              showBack: true,
              backClick: (): void => {
                this.pcPanel = '';
              },
              panelBgColor: FQ_PC_DETAIL_SIDEBAR_BG,
              content: (): void => {
                this.PcRelatedBody();
              },
            })
          } else {
            // 目录页（公共 FqPlayerSidebar 壳）：标题=剧名 + 右上定位按钮（滚动到当前集）/
            // 设置按钮（PC 把顶栏原设置按钮移到标题栏右侧）
            FqPlayerSidebar({
              title: this.title,
              showLocate: true,
              locateClick: (): void => {
                // 定位当前集：分页条选中段跟随 + 滚动当前集竖直居中
                this.pcEpisodePage = Math.floor(this.index / FQ_CACHE_PAGE_SIZE);
                this.pcScroller.scrollToIndex(this.index, false, ScrollAlign.CENTER);
              },
              showSettings: true,
              settingsClick: (): void => {
                this.openSettings();
              },
              panelBgColor: FQ_PC_DETAIL_SIDEBAR_BG,
              scroller: this.pcScroller,
              doubleTapToTop: true,
              content: (): void => {
                this.PcCatalogBody();
              },
            })
          }
        }
        .width(FQ_PC_DETAIL_SIDEBAR_W - FQ_PC_SIDEBAR_CLOSE_STRIP_W)
        .height('100%')
        .backgroundColor(FQ_PC_DETAIL_SIDEBAR_BG)
      }
      .width(FQ_PC_DETAIL_SIDEBAR_W)
      .height('100%')
    }
  }

  /** 作品详情入口（fqapp 桌面「作品详情」）：暂停存进度后进本剧详情页。 */
  private openDramaDetail(): void {
    this.player.pause();
    this.saveCurrentProgress();
    fqPushBookOrDetail(PlayerNavParams.contentId, PlayerNavParams.kind, this.title, PlayerNavParams.cover);
  }

  /** PC 侧边栏·目录内容体：固定区（不随集数滚动）+ 独立滚动集数网格（分段按钮直达当前段）。 */
  @Builder
  private PcCatalogBody() {
    Column() {
      // 固定区（不随集数滚动）：集数/状态、简介、原著横幅、入口药丸、选集头、分段条
      Column({ space: 10 }) {
        // 集数/状态 + 当前集
        Text(`共${this.episodes.length}集 · 第${this.episodes.length > 0 ? this.index + 1 : 1}集 · ${this.episodeLabel()}`)
          .fontSize(12)
          .fontColor('#99FFFFFF')
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })

        // 简介（3 行，fqapp 桌面 synopsis）
        if (PlayerNavParams.intro.length > 0) {
          Text(PlayerNavParams.intro)
            .fontSize(12)
            .fontColor('#99FFFFFF')
            .maxLines(3)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .lineHeight(18)
        }

        // 原著横幅（有原著才显示）
        if (this.originalBook !== null) {
          this.OriginalBookBanner()
        }

        // 入口药丸（fqapp 桌面 Wrap 按钮组）
        Flex({ wrap: FlexWrap.Wrap }) {
          this.PcSidebarPill('作品详情', (): void => {
            this.openDramaDetail();
          })
          this.PcSidebarPill('评论', (): void => {
            this.openComments();
          })
          this.PcSidebarPill('缓存', (): void => {
            this.openCacheSheet();
          })
          this.PcSidebarPill('听剧', (): void => {
            this.openListenMode();
          })
          this.PcSidebarPill('同系列', (): void => {
            this.openRelatedSeries();
          })
        }
        .width('100%')

        // 选集头（右侧「同系列」入口：点击侧边栏内容切换为同系列组件，目录让位）
        Row({ space: 8 }) {
          Text('选集')
            .fontSize(15)
            .fontWeight(FontWeight.Bold)
            .fontColor(Color.White)

          Text(this.episodeLabel())
            .fontSize(12)
            .fontColor('#99FFFFFF')
            .layoutWeight(1)

          Text('同系列')
            .fontSize(13)
            .fontColor(Color.White)
            .padding({ left: 12, right: 12, top: 5, bottom: 5 })
            .borderRadius(13)
            .backgroundColor('#33FFFFFF')
            .onClick((): void => {
              this.openRelatedSeries();
            })
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)

        if (this.episodes.length > FQ_CACHE_PAGE_SIZE) {
          this.PcEpisodePagingStrip()
        }

        if (this.episodes.length === 0) {
          Text('暂无剧集')
            .fontSize(13)
            .fontColor('#99FFFFFF')
            .padding({ top: 24, bottom: 24 })
        }
      }
      .width('100%')
      .padding({ left: 16, right: 16, top: 2 })
      .alignItems(HorizontalAlign.Start)

      if (this.episodes.length > 0) {
        // 集数网格独立滚动（占满余高）：分段按钮 scrollToIndex 直达当前段，
        // 滚动只动集数，不动上方固定区
        Grid(this.pcScroller) {
          // LazyForEach 按需构建：上千集仅构建可视区格子；Repeat.virtualScroll
          // 复用节点会渲染错位（滚动后集数文案错乱），弃用
          LazyForEach(this.episodeSource, (episode: FqChapter, index: number) => {
            GridItem() {
              Row() {
                Text(`${index + 1}`)
                  .fontSize(14)
                  .fontWeight(index === this.index ? FontWeight.Bold : FontWeight.Normal)
                  .fontColor(this.sideEpisodeColor(index))
              }
              .width('100%')
              .aspectRatio(1)
              .justifyContent(FlexAlign.Center)
              .alignItems(VerticalAlign.Center)
              .borderRadius(8)
              .backgroundColor(index === this.index
                ? FqColorUtils.withOpacity(appState.accentColor, 0.1) : '#26FFFFFF')
              .onClick((): void => {
                this.loadEpisode(index);
              })
            }
          }, (episode: FqChapter): string => episode.itemId,
            { memoryOptimizationStrategy: LazyForEachMemOptStrategy.ENABLE_AUTO_CACHE_OPTIMIZATION })
        }
        .columnsTemplate('1fr 1fr 1fr 1fr 1fr')
        .columnsGap(8)
        .rowsGap(8)
        .scrollBar(BarState.Off)
        .edgeEffect(EdgeEffect.Spring)
        .width('100%')
        .layoutWeight(1)
        .padding({ left: 16, right: 16, top: 8, bottom: 16 })
        .onScrollIndex((first: number, last: number): void => {
          const page: number = Math.floor(first / FQ_CACHE_PAGE_SIZE);
          if (page !== this.pcEpisodePage && page >= 0 && page <= this.cacheLastPage()) {
            this.pcEpisodePage = page;
          }
        })
      }
    }
    .width('100%')
    .height('100%')
    // 避让浮动标题栏（状态栏 + 56 标题栏高；Grid 无 contentStartOffset，用外层 padding）
    .padding({ top: appState.topRect + 56 })
  }

  /** PC 侧边栏·同系列内容体：深色双列卡片网格，选中新剧进详情页。 */
  @Builder
  private PcRelatedBody() {
    Column() {
      FqRelatedList({
        items: this.relatedList,
        loading: this.relatedLoading,
        errorMsg: this.relatedErrorMsg,
        dark: true,
        retryClick: (): void => {
          this.loadRelatedSeries();
        },
        itemClick: (entry: FqRelatedSeries): void => {
          this.switchRelatedSeries(entry);
        },
      })
        .width('100%')
        .layoutWeight(1)
    }
    .width('100%')
    .height('100%')
    // 避让浮动标题栏（状态栏 + 56 标题栏高；Grid 无 contentStartOffset，用外层 padding）
    .padding({ top: appState.topRect + 56 })
  }

  /** 侧边栏·播放设置（公共 FqPlayerSidebar 壳）：主设置页/二级「弹幕设置」页，
   *  标题栏随 settingsPage 切换（弹幕页：返回按钮 + 右上「恢复默认」+ 关闭）。 */
  @Builder
  private SideSettings() {
    FqPlayerSidebar({
      title: this.settingsPage === 'danmaku' ? '弹幕设置' : '播放设置',
      showBack: this.settingsPage === 'danmaku',
      backClick: (): void => {
        this.settingsPage = '';
      },
      showReset: this.settingsPage === 'danmaku',
      resetClick: (): void => {
        this.resetDanmakuSettings();
      },
      showClose: true,
      closeClick: (): void => {
        this.closeSidePanel();
      },
      panelBgColor: FQ_FS_SIDE_BG,
      content: (): void => {
        this.SideSettingsBody();
      },
    })
  }

  /** 侧边栏·播放设置内容体：主设置页（FqPlayerSettingsPanel 深色）/弹幕设置页（FqDanmakuSettingsPanel 深色）。 */
  @Builder
  private SideSettingsBody() {
    if (this.settingsPage === 'danmaku') {
      FqDanmakuSettingsPanel({
        dark: true,
        isLandscape: this.isLandscapeDanmaku(),
        alphaPercent: this.danmakuAlphaPercent,
        speedTier: this.danmakuSpeedTier,
        lineCount: this.danmakuLineCount,
        lineSpaceTier: this.danmakuLineSpaceTier,
        sizeTier: this.danmakuSizeTier,
        bgTransparent: this.danmakuBgTransparent,
        alphaChange: (value: number): void => {
          this.setDanmakuAlpha(value);
        },
        speedTierChange: (tier: number): void => {
          this.setDanmakuSpeedTier(tier);
        },
        lineCountChange: (count: number): void => {
          this.setDanmakuLineCount(count);
        },
        lineSpaceTierChange: (tier: number): void => {
          this.setDanmakuLineSpaceTier(tier);
        },
        sizeTierChange: (tier: number): void => {
          this.setDanmakuSizeTier(tier);
        },
        bgTransparentChange: (on: boolean): void => {
          this.setDanmakuBgTransparent(on);
        },
      })
    } else {
      FqPlayerSettingsPanel({
        dark: true,
        speed: this.player.state.speed,
        speedPreview: this.speedPreview,
        danmakuOn: this.danmakuOn,
        hwdecOn: this.hwDecode,
        fillScreen: this.fillScreen,
        longPressBoostSpeed: this.longPressBoostSpeed,
        speedCommit: (value: number): void => {
          this.player.setSpeed(value);
        },
        speedPreviewChange: (value: number): void => {
          this.speedPreview = value;
        },
        danmakuToggle: (on: boolean): void => {
          this.toggleDanmaku();
        },
        hwdecToggle: (on: boolean): void => {
          this.setHwDecode(on);
        },
        fillToggle: (fill: boolean): void => {
          this.setFillScreen(fill);
        },
        longPressBoostChange: (speed: number): void => {
          this.setLongPressBoostSpeed(speed);
        },
        rowClick: (key: string): void => {
          this.onSettingRowClick(key);
        },
      })
    }
  }

  /** 侧边栏·同系列（横屏全屏形态，公共 FqPlayerSidebar 壳）：深色双列卡片网格，选中新剧进详情页。
    *  标题栏左侧返回按钮回选集侧边栏（此前仅关闭，看完同系列回选集得多点一步）。 */
  @Builder
  private SideRelated() {
    FqPlayerSidebar({
      title: '同系列剧',
      showBack: true,
      backClick: (): void => {
        this.openSidePanel('episodes');
      },
      showClose: true,
      closeClick: (): void => {
        this.closeSidePanel();
      },
      panelBgColor: FQ_FS_SIDE_BG,
      content: (): void => {
        this.SideRelatedBody();
      },
    })
  }

  /** 侧边栏·同系列内容体。 */
  @Builder
  private SideRelatedBody() {
    Column() {
      FqRelatedList({
        items: this.relatedList,
        loading: this.relatedLoading,
        errorMsg: this.relatedErrorMsg,
        dark: true,
        retryClick: (): void => {
          this.loadRelatedSeries();
        },
        itemClick: (entry: FqRelatedSeries): void => {
          this.switchRelatedSeries(entry);
        },
      })
        .width('100%')
        .layoutWeight(1)
    }
    .width('100%')
    .height('100%')
    // 避让浮动标题栏（状态栏 + 56 标题栏高；Grid 无 contentStartOffset，用外层 padding）
    .padding({ top: appState.topRect + 56 })
  }

  /** 侧边栏·离线缓存（横屏全屏形态，公共 FqPlayerSidebar 壳）：标题栏返回（回播放设置侧边栏）+
   *  右上管理（进剧集缓存页面，与底部半模态「管理」一致）/关闭；>30 集分页条横向滚动直达；
   *  集数网格 3 列复选（4 列勾选态文字超出单格宽度）/全选/下载行与底部半模态同款逻辑。 */
  @Builder
  private SideCache() {
    FqPlayerSidebar({
      title: `离线缓存 · ${this.title}`,
      showBack: true,
      backClick: (): void => {
        this.openSidePanel('settings');
      },
      showManage: true,
      manageClick: (): void => {
        this.closeSidePanel();
        if (this.fullScreen) {
          window.getLastWindow(getContext(this)).then((win: window.Window): void => {
            win.setWindowSystemBarEnable(['status', 'navigation']);
          }).catch((): void => {
          });
        }
        NavPathUtils.push(ROUTE_CACHED_DRAMAS);
      },
      showClose: true,
      closeClick: (): void => {
        this.closeSidePanel();
      },
      panelBgColor: FQ_FS_SIDE_BG,
      content: (): void => {
        this.SideCacheBody();
      },
    })
  }

  /** 侧边栏·离线缓存内容体。 */
  @Builder
  private SideCacheBody() {
    Column() {
      if (this.episodes.length > FQ_CACHE_PAGE_SIZE) {
        this.SideCachePagingStrip()
      }

      Grid(this.sideCacheScroller) {
        // LazyForEach 按需构建：上千集仅构建可视区格子；Repeat.virtualScroll
        // 复用节点会渲染错位（滚动后集数/状态文案错乱），弃用
        LazyForEach(this.episodeSource, (episode: FqChapter, index: number) => {
          GridItem() {
            this.CacheEpisodeCell(episode, index, true)
          }
        }, (episode: FqChapter): string => episode.itemId,
          { memoryOptimizationStrategy: LazyForEachMemOptStrategy.ENABLE_AUTO_CACHE_OPTIMIZATION })
      }
      .columnsTemplate('1fr 1fr 1fr')
      .columnsGap(8)
      .rowsGap(8)
      .width('100%')
      .layoutWeight(1)
      .scrollBar(BarState.Off)
      .padding({ left: 12, right: 12, top: 4, bottom: 8 })
      .onScrollIndex((first: number, last: number): void => {
        const page: number = Math.floor(first / FQ_CACHE_PAGE_SIZE);
        if (page !== this.sideCachePage && page >= 0 && page <= this.cacheLastPage()) {
          this.sideCachePage = page;
        }
      })

      Row() {
        Text(this.cacheAllSelected() ? '取消全选' : '全选')
          .fontSize(14)
          .fontColor(this.cachePendingCount() === 0 ? FQ_DARK_TERTIARY_TEXT : appState.accentColor)
          .padding({ left: 4, right: 4, top: 10, bottom: 10 })
          .onClick((): void => {
            this.toggleCacheSelectAll();
          })

        Blank()

        Button(`下载 (${this.cacheSelectedIds.size})`)
          .type(ButtonType.Capsule)
          .height(36)
          .fontSize(14)
          .fontColor(Color.White)
          .backgroundColor(this.cacheSelectedIds.size > 0 ? appState.accentColor : '#33000000')
          .enabled(this.cacheSelectedIds.size > 0)
          .onClick((): void => {
            this.confirmCacheDownload(this.cacheSelectedIdList());
          })
      }
      .width('100%')
      .padding({ left: 16, right: 16, bottom: 16, top: 12 })
      .alignItems(VerticalAlign.Center)
    }
    .width('100%')
    .height('100%')
    // 避让浮动标题栏（状态栏 + 56 标题栏高；Grid 无 contentStartOffset，用外层 padding）
    .padding({ top: appState.topRect + 56 })
  }

  /** 侧边栏缓存 >30 集分页条（深色配色，横向滚动直达 + 滚动联动）。 */
  @Builder
  private SideCachePagingStrip() {
    Scroll() {
      Row({ space: 20 }) {
        ForEach(this.cachePageLabels(), (label: string, page: number) => {
          Text(label)
            .fontSize(14)
            .fontWeight(page === this.sideCachePage ? FontWeight.Bold : FontWeight.Normal)
            .fontColor(page === this.sideCachePage ? Color.White : FQ_DARK_TERTIARY_TEXT)
            .onClick((): void => {
              this.sideCachePage = page;
              this.sideCacheScroller.scrollToIndex(page * FQ_CACHE_PAGE_SIZE, false, ScrollAlign.START);
            })
        }, (label: string) => label)
      }
      .padding({ left: 16, right: 16 })
    }
    .width('100%')
    .height(32)
    .scrollable(ScrollDirection.Horizontal)
    .scrollBar(BarState.Off)
  }

  /** 侧边栏选集格文字色：当前集主题色、已看（按集 itemId 记录）灰、普通白。 */
  private sideEpisodeColor(index: number): ResourceColor {
    if (index === this.index) {
      return appState.accentColor;
    }
    const episode: FqChapter | undefined = this.episodes[index];
    if (episode !== undefined && this.watchedIds.has(episode.itemId)) {
      return '#99FFFFFF';
    }
    return Color.White;
  }

  // ---------------------------------------------------------------------------
  // 布局几何（官方 PlayerVideoLayout 竖屏语义）
  // ---------------------------------------------------------------------------

  /**
   * 播放区宽（vp）：根 Stack 实测宽（PC 侧边栏挤占后回填；未实测回退屏宽）。
   * 几何一律走这里而不是屏宽，PC 大窗口出右侧详情侧边栏时画面区按缩窄后布局。
   */
  private pageW(): number {
    return this.layoutW > 0 ? this.layoutW : this.screenW;
  }

  /** 播放区高（vp）：根 Stack 实测高（未实测回退屏高）。 */
  private pageH(): number {
    return this.layoutH > 0 ? this.layoutH : this.screenH;
  }

  /** PC 右侧详情侧边栏显隐：PC 布局且窗口够宽（对齐 fqapp 桌面停靠目录阈值）时常驻。 */
  private pcSidebarOn(): boolean {
    return useSidebarLayout(appState.WidthBp, appState.windowWidthVp, appState.displayWidthVp) &&
      appState.windowWidthVp >= FQ_PC_DETAIL_SIDEBAR_MIN_W;
  }

  /** 视频区顶：全屏/清屏铺满贴顶；常驻态顶栏 44 + 状态栏（与面板展开无关，面板只是覆盖）。 */
  private videoTopAbs(): number {
    if (this.fullScreen || this.cleanScreen) {
      return 0;
    }
    return appState.topRect + 44;
  }

  /** 视频区高：全屏/清屏撑满整页；常驻态 = 屏高 − 顶栏 − 底部 163 信息区（与面板展开无关）。 */
  private videoRegionHeight(): number {
    if (this.fullScreen || this.cleanScreen) {
      return this.pageH();
    }
    return Math.max(0,
      this.pageH() - (appState.topRect + 44) - appState.bottomRect - FQ_STORY_BOTTOM_INSET);
  }

  /**
   * 底部信息区顶（官方 163 信息区）：剧名行锚点，
   * 恒在细进度线与选集胶囊上方（自上而下：剧名行 → 进度线 → 选集胶囊）。
   */
  private infoTop(): number {
    return this.pageH() - appState.bottomRect - FQ_STORY_BOTTOM_INSET;
  }

  /**
   * 画面（contain 矩形）下沿：「全屏观看」药丸 + 评论按钮跟随播放区域下方
   * （官方 _PortraitControlsLayout videoBottom + 20；未知尺寸回退 9:16 预览）。
   */
  private videoBottom(): number {
    const regionH: number = this.videoRegionHeight();
    const videoH: number = Math.min(regionH, this.pageW() / this.videoDw() * this.videoDh());
    return this.videoTopAbs() + (regionH + videoH) / 2;
  }

  /**
   * PC 布局清屏态横屏视频 surface 走 cover 矩形：撑满窗口高度（无上下黑边），
   * 溢出部分居中裁剪，窗口内只见画面内容。
   * 竖屏视频不做 cover 裁切（裁完只剩中间一竖条）：按原比例 contain 居中显示。
   * （contain → cover = 两边约束同取 min 改取 max；手机清屏保持 contain 不变。）
   */
  private cleanCoverRect(): boolean {
    if (!this.cleanScreen || this.fullScreen ||
      !useSidebarLayout(appState.WidthBp, appState.windowWidthVp, appState.displayWidthVp)) {
      return false;
    }
    return this.videoDw() >= this.videoDh();
  }

  /** 全屏铺满矩形（全屏底部「铺满」菜单开启 + 全屏态）：画面矩形按视频比例
   *  cover 撑满区域、溢出居中由屏幕边缘裁掉（无黑边不变形）；非全屏保持 contain
   *  （inline 区域 cover 溢出会遮挡底部信息带）。 */
  private fillCoverRect(): boolean {
    return this.fullScreen && this.fillScreen;
  }

  /** 非全屏画面矩形宽：surface 只取画面比例矩形（区域内居中，mpv 填满无黑边）；
   *  常规 contain；PC 清屏态 / 全屏「铺满」态 cover（撑满裁溢出）。 */
  private videoRectWidth(): number {
    const regionH: number = this.videoRegionHeight();
    const byHeight: number = regionH / this.videoDh() * this.videoDw();
    const cover: boolean = this.cleanCoverRect() || this.fillCoverRect();
    return cover
      ? Math.max(1, Math.max(this.pageW(), byHeight))
      : Math.max(1, Math.min(this.pageW(), byHeight));
  }

  /** 非全屏画面矩形高：与 videoRectWidth 同一约束的另一边（contain 取 min；cover 取 max）。 */
  private videoRectHeight(): number {
    const regionH: number = this.videoRegionHeight();
    const byWidth: number = this.pageW() / this.videoDw() * this.videoDh();
    const cover: boolean = this.cleanCoverRect() || this.fillCoverRect();
    return cover
      ? Math.max(1, Math.max(regionH, byWidth))
      : Math.max(1, Math.min(regionH, byWidth));
  }

  /** 底部信息列内容高：剧名行 22 + 进度线 30 + 选集行 40 + 间距 12×3；原著横幅 +12+44。 */
  private bandContentHeight(): number {
    const base: number = 22 + 12 + 30 + 12 + 40;
    return this.originalBook !== null ? base + 12 + 44 : base;
  }

  /** 底部信息列顶（列自底向上生长，官方 informationTop；药丸让位钳制用）。 */
  private bandTopAbs(): number {
    return this.pageH() - appState.bottomRect - this.bandContentHeight();
  }

  // ---------------------------------------------------------------------------
  // 文案
  // ---------------------------------------------------------------------------

  /** 选集胶囊文案：官方「选集 · ${状态} · 全N集」（e6r/ag_/agb）。 */
  private catalogLabel(): string {
    const count: number = this.episodes.length;
    if (this.creationStatus === 0) {
      return `选集 · 已完结 · 全${count}集`;
    }
    if (this.creationStatus === 1) {
      return `选集 · 连载中 · 全${count}集`;
    }
    return `选集 · 全${count}集`;
  }

  /** 面板头部集数/状态文案（官方 seriesEpisodeLabel：更新至N/已完结 共N）。 */
  private episodeLabel(): string {
    const count: number = this.episodes.length;
    if (this.creationStatus === 1) {
      return `更新至${count}集`;
    }
    if (this.creationStatus === 0) {
      return `已完结 共${count}集`;
    }
    return `共${count}集`;
  }

  /** 当前剧是否在书架（选集面板/全屏选集侧边栏收藏按钮状态）。 */
  @Computed
  get inShelf(): boolean {
    const tick: number = this.shelfRefresh;
    return tick >= 0 && FqShelfStore.contains(PlayerNavParams.contentId);
  }

  /** 选集面板/全屏侧边栏收藏：一键加入/移出书架（开启「加入书架时可选分组」时先弹分组选择）。 */
  private toggleShelf(): void {
    if (this.legadoCtx !== null) {
      this.legadoFeatureUnavailable();
      return;
    }
    FqShelfAdd.toggle(
      new FqShelfItem(PlayerNavParams.contentId, PlayerNavParams.kind, this.title, this.coverUrl),
      (added: boolean): void => {
        this.shelfRefresh += 1;
        promptAction.showToast({ message: added ? '已加入书架' : '已移出书架', duration: 1500 });
      });
  }

  /** 书源视频功能占位提示（缓存/分享/流转/听剧/评论/收藏等番茄链路功能不适用）。 */
  private legadoFeatureUnavailable(): void {
    promptAction.showToast({ message: '书源视频暂不支持该功能', duration: 1500 });
  }

  // ---------------------------------------------------------------------------
  // 行为
  // ---------------------------------------------------------------------------

  /** 进度条显示值（拖动预览优先）。 */
  private displayPosition(): number {
    return this.seekPreview >= 0 ? this.seekPreview : this.player.state.position;
  }

  /** 进度条最大值（时长未知时占位 1，避免 max<=min）。 */
  private displayDuration(): number {
    const duration: number = this.player.state.duration;
    return duration > 0 ? duration : 1;
  }

  /** 有效画面宽：state 有值用 state，切集 stop 重置期间沿用锁存，均无回退 9（竖屏比例）。 */
  private videoDw(): number {
    const dw: number = this.player.state.videoParams.dw;
    const dh: number = this.player.state.videoParams.dh;
    if (dw > 0 && dh > 0) {
      return dw;
    }
    return this.lastVideoDw > 0 && this.lastVideoDh > 0 ? this.lastVideoDw : 9;
  }

  /** 有效画面高：state 有值用 state，切集 stop 重置期间沿用锁存，均无回退 16。 */
  private videoDh(): number {
    const dw: number = this.player.state.videoParams.dw;
    const dh: number = this.player.state.videoParams.dh;
    if (dw > 0 && dh > 0) {
      return dh;
    }
    return this.lastVideoDw > 0 && this.lastVideoDh > 0 ? this.lastVideoDh : 16;
  }

  /** 横屏片源判定（官方 videoParams.dw > dh；加载前沿用上一集比例，无历史按竖屏处理）。 */
  private isLandscapeVideo(): boolean {
    return this.videoDw() > this.videoDh();
  }

  /** 进页首集起播封面遮罩是否仍需延长（撤除时机见 firstCoverHidden 注释；
   *  切集有上一集比例锁存矩形稳定，不延长）。 */
  private firstPlayCoverPending(): boolean {
    return !this.firstCoverHidden;
  }

  /** 首集封面安全兜底：起播后 4s 内 video-params 始终未到（纯音频流/解码异常）
   *  也强制撤封面，避免永久遮罩。 */
  private scheduleFirstCoverSafety(): void {
    if (this.firstCoverHidden || this.firstCoverSafetyTimer !== 0) {
      return;
    }
    this.firstCoverSafetyTimer = setTimeout((): void => {
      this.firstCoverSafetyTimer = 0;
      this.firstCoverHidden = true;
    }, 4000);
  }

  /** 打开播放设置（横屏全屏走右侧边栏，其余右上角菜单半模态）。 */
  private openSettings(): void {
    this.speedPreview = -1;
    this.settingsPage = '';
    if (this.fullScreen && this.isLandscapeVideo()) {
      this.openSidePanel('settings');
      return;
    }
    this.getUIContext().animateTo({ duration: 200 }, (): void => {
      this.settingsVisible = true;
    });
    if (this.fullScreen) {
      // 全屏设置 sheet 打开期间暂停控件自动隐藏（关闭后恢复空闲计时）
      this.cancelFsHide();
    }
  }

  /** 打开剧评半模态：bump 打开令牌（重置重载剧评列表），数据由 FqCommentSheet 自理。 */
  private openComments(): void {
    if (this.legadoCtx !== null) {
      this.legadoFeatureUnavailable();
      return;
    }
    this.commentCloseToken += 1;
    this.commentOpenToken += 1;
    this.commentSheetVisible = true;
  }

  /**
   * 剧评页加载器（/api/v1/series/{id}/comments，官方 gx1/m.java：整部剧评论列表，
   * sort=1 最热 + cursor 续拉）：refresh 自动作废旧游标从首页重取；
   * 失败向上抛由 FqCommentSheet 落错误态。
   */
  private async loadSeriesComments(refresh: boolean): Promise<FqBookCommentPage> {
    if (PlayerNavParams.contentId.length === 0) {
      return new FqBookCommentPage([], 0, 0, '', false, 0);
    }
    if (refresh) {
      this.seriesCommentCursor = '';
    }
    const cursorIn: string = this.seriesCommentCursor;
    const page: FqEpisodeCommentPage = await FqBackend.get().seriesComments(
      PlayerNavParams.contentId, cursorIn);
    this.seriesCommentCursor = page.cursor;
    return new FqBookCommentPage(page.comments, page.totalCount, 0, '', page.hasMore, 0);
  }

  // ---------------------------------------------------------------------------
  // 同系列（fqapp RelatedSeriesSheet / _switchRelatedSeries）
  // ---------------------------------------------------------------------------

  /** 打开同系列列表（PC 详情侧边栏在场则内容页切换；横屏全屏走右侧边栏深色面板，其余底部半模态）。 */
  private openRelatedSeries(): void {
    // 书源视频：同系列依赖番茄/红果剧集关系接口，书源链路无此数据
    if (this.legadoCtx !== null) {
      promptAction.showToast({ message: '书源视频暂不支持查看同系列', duration: 1800 });
      return;
    }
    this.loadRelatedSeries();
    if (this.pcSidebarOn()) {
      this.pcPanel = 'related';
      return;
    }
    if (this.fullScreen && this.isLandscapeVideo()) {
      this.openSidePanel('related');
      return;
    }
    if (this.sidePanel.length > 0) {
      this.closeSidePanel();
    }
    if (this.fullScreen) {
      // 全屏（竖屏片源）sheet 打开期间暂停控件自动隐藏（关闭后恢复空闲计时）
      this.cancelFsHide();
    }
    this.getUIContext().animateTo({ duration: 200 }, (): void => {
      this.relatedSheetVisible = true;
    });
  }

  /** 加载同系列列表（/api/v1/series/{id}/related；失败落错误态可重试）。 */
  private async loadRelatedSeries(): Promise<void> {
    const seriesId: string = PlayerNavParams.contentId;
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

  /**
   * 选中间系列剧 → 新剧详情页（fqapp _switchRelatedSeries 语义：旧剧暂停、
   * 进度已存、详情页之上再起播）。不可播（即将上线/内容不可播）不响应；
   * 全屏先退沉浸（窗口级方向/系统栏设置不带入详情页）。
   */
  private switchRelatedSeries(entry: FqRelatedSeries): void {
    if (entry.unavailable || entry.id.length === 0) {
      return;
    }
    if (this.fullScreen) {
      this.exitFullscreen();
    }
    this.closeRelatedSheet();
    this.closeSidePanel();
    this.pcPanel = '';
    this.player.pause();
    this.saveCurrentProgress();
    DetailNavParams.id = entry.id;
    DetailNavParams.kind = entry.kind;
    DetailNavParams.title = entry.title;
    DetailNavParams.cover = entry.cover;
    NavPathUtils.push(ROUTE_DETAIL);
  }

  /**
   * 跨季续播（fqapp 无此能力，本项目新增；设置「跨季续播」开关，默认关）：
   * 本季最后一集播完（或播控下一首到末集）自动接播同系列下一季——标题解析
   * 「第X季/X季/第X部/X部」（阿拉伯/中文数字）定位当前季 +1，当前剧名解析
   * 不出季数（多为第一季）时跳过第一季条目防倒退；没有更高季停在末帧，
   * 拉新季目录后原位换季（进度/已看按新季 id 分库互不迁移，对齐 fqapp
   * 手动切季语义，新季走番茄链路从第 1 集播起并 toast 提示）；
   * 请求失败同样静默停在末帧（与关开关时行为一致）。
   */
  private async crossSeasonContinue(): Promise<void> {
    if (!FqAppSettingsStore.isVideoCrossSeasonNext() || this.crossSeasonBusy) {
      return;
    }
    const seriesId: string = PlayerNavParams.contentId;
    if (seriesId.length === 0) {
      return;
    }
    this.crossSeasonBusy = true;
    try {
      await FqBackend.get().start(getContext(this));
      const list: FqRelatedSeries[] = await FqBackend.get().relatedSeries(seriesId);
      const next: FqRelatedSeries | null = this.pickNextSeason(list);
      if (next === null) {
        return;
      }
      const chapters: FqChapter[] =
        await FqBackend.get().directoryChapters(next.id, fqKindToTab(next.kind));
      if (chapters.length === 0) {
        return;
      }
      // 旧季进度随播放持续落盘；此处再兜一次存，然后原位换季
      this.saveCurrentProgress();
      PlayerNavParams.contentId = next.id;
      PlayerNavParams.kind = next.kind;
      PlayerNavParams.title = next.title;
      PlayerNavParams.cover = next.cover;
      this.title = next.title;
      this.tab = fqKindToTab(next.kind);
      this.creationStatus = -1;
      this.hongguoSession = false;
      this.hongguoRawChapters = new Map();
      this.hongguoStreamFailCount = 0;
      this.explicitStartIndex = -1;
      this.episodes = chapters;
      this.episodeSource.reload(chapters);
      this.progress = FqWatchedStore.progress(next.id);
      this.watchedIds = this.copyWatchedIds();
      this.relatedList = [];
      this.relatedErrorMsg = '';
      // 换季封面/标题实时刷新：coverUrl 清空重解析新季封面
      this.coverUrl = '';
      this.resolveCover();
      this.tryLoadHongguoMap();
      promptAction.showToast({ message: `已连播《${next.title}》`, duration: 1500 });
      this.loadEpisode(0);
    } catch (error) {
      // 下一季定位/目录拉取失败：静默停在末帧
    } finally {
      this.crossSeasonBusy = false;
    }
  }

  /** 定位下一季：可播条目里按标题季数精确取当前季 +1，没有精确档再取首个
   *  更高季兜底；当前剧名解析不出季数（多为第一季）时跳过第一季条目防倒退，
   *  取首个可播项。没有更高季返回 null：末季播完即停，绝不往回播。 */
  private pickNextSeason(list: FqRelatedSeries[]): FqRelatedSeries | null {
    const currentSeason: number = fqParseSeasonNumber(this.title);
    let fallback: FqRelatedSeries | null = null;
    for (const entry of list) {
      if (entry.unavailable || entry.id.length === 0) {
        continue;
      }
      const season: number = fqParseSeasonNumber(entry.title);
      if (currentSeason < 0) {
        // 当前剧名无季数（多为第一季）：跳过第一季，防止续播倒退回第一季
        if (fallback === null && season !== 1) {
          fallback = entry;
        }
        continue;
      }
      if (season === currentSeason + 1) {
        return entry;
      }
      if (fallback === null && season > currentSeason) {
        fallback = entry;
      }
    }
    return fallback;
  }

  /** 关闭同系列半模态（延迟一拍置 isShow，同 closeSheet 语义）。 */
  private closeRelatedSheet(): void {
    const token: number = ++this.relatedCloseToken;
    setTimeout((): void => {
      if (token === this.relatedCloseToken) {
        this.getUIContext().animateTo({ duration: 200 }, (): void => {
          this.relatedSheetVisible = false;
        });
        this.resumeFsAutoHide();
      }
    }, 0);
  }

  /** 全屏底部倍速按钮：公共 FqMenu 档位直选（0.5-2.0 步进 0.25 + 3× 直跳，
   *  当前档尾勾标识；选中即提交 mpv，无需打开播放设置半模态）。
   *  菜单打开期间暂停控件自动隐藏（关闭后恢复空闲计时）。 */
  private openSpeedMenu(): void {
    const items: Array<FqMenuItem> = [];
    const steps: number[] = fqSpeedSteps();
    for (const step of steps) {
      const item: FqMenuItem = new FqMenuItem();
      item.label = fqSpeedStepLabel(step);
      if (this.isCurrentSpeedStep(step)) {
        item.endIcon = $r('sys.symbol.checkmark');
      }
      item.onAction = (): void => {
        this.player.setSpeed(step);
        FqAppSettingsStore.setVideoPlaybackRate(step);
      };
      items.push(item);
    }
    this.fsMenuOpen = true;
    this.cancelFsHide();
    FqMenu.open(this.getUIContext(), PLAYER_FS_SPEED_ANCHOR_ID, items, (): void => {
      this.fsMenuOpen = false;
      this.resumeFsAutoHide();
    });
  }

  /** 当前清晰度按钮文案：选中档显示档名；默认流显示「清晰度」。 */
  private qualityLabel(): string {
    if (this.qualityIndex >= 0 && this.qualityIndex < this.qualityVariants.length) {
      return this.qualityVariants[this.qualityIndex].name;
    }
    return '清晰度';
  }

  /** 全屏底部清晰度按钮：公共 FqMenu 档位直选（默认流 + variants 档位，
   *  当前档尾勾标识；选中即切流，mpv 按当前位置续播）。
   *  菜单打开期间暂停控件自动隐藏（关闭后恢复空闲计时）。 */
  private openQualityMenu(): void {
    const items: Array<FqMenuItem> = [];
    const defaultItem: FqMenuItem = new FqMenuItem();
    defaultItem.label = '默认';
    if (this.qualityIndex < 0) {
      defaultItem.endIcon = $r('sys.symbol.checkmark');
    }
    defaultItem.onAction = (): void => {
      this.switchQuality(-1);
    };
    items.push(defaultItem);
    for (let i: number = 0; i < this.qualityVariants.length; i++) {
      const variant: FqEpisodeVariant = this.qualityVariants[i];
      const item: FqMenuItem = new FqMenuItem();
      item.label = variant.name;
      if (this.qualityIndex === i) {
        item.endIcon = $r('sys.symbol.checkmark');
      }
      item.onAction = (): void => {
        this.switchQuality(i);
      };
      items.push(item);
    }
    this.fsMenuOpen = true;
    this.cancelFsHide();
    FqMenu.open(this.getUIContext(), PLAYER_FS_QUALITY_ANCHOR_ID, items, (): void => {
      this.fsMenuOpen = false;
      this.resumeFsAutoHide();
    });
  }

  /** 全屏底部解码按钮：公共 FqMenu 档位直选（硬件解码/软件解码，当前方式尾勾）。
   *  切换即时生效（mpv 运行时切 hwdec 重初始化解码链）+ 偏好持久化。
   *  菜单打开期间暂停控件自动隐藏（关闭后恢复空闲计时）。 */
  private openDecodeMenu(): void {
    const items: Array<FqMenuItem> = [];
    const hwItem: FqMenuItem = new FqMenuItem();
    hwItem.label = '硬件解码';
    if (this.hwDecode) {
      hwItem.endIcon = $r('sys.symbol.checkmark');
    }
    hwItem.onAction = (): void => {
      this.setHwDecode(true);
    };
    items.push(hwItem);
    const swItem: FqMenuItem = new FqMenuItem();
    swItem.label = '软件解码';
    if (!this.hwDecode) {
      swItem.endIcon = $r('sys.symbol.checkmark');
    }
    swItem.onAction = (): void => {
      this.setHwDecode(false);
    };
    items.push(swItem);
    this.fsMenuOpen = true;
    this.cancelFsHide();
    FqMenu.open(this.getUIContext(), PLAYER_FS_HWDEC_ANCHOR_ID, items, (): void => {
      this.fsMenuOpen = false;
      this.resumeFsAutoHide();
    });
  }

  /** 切换解码方式：mpv 运行时切 hwdec（当前视频即时生效，硬解失败自动回退软解），
   * 偏好经 FqAppSettingsStore 持久化（下次进页随 PlayerConfig 初始化）。 */
  private setHwDecode(enabled: boolean): void {
    if (enabled === this.hwDecode) {
      return;
    }
    this.hwDecode = enabled;
    FqAppSettingsStore.setVideoHwdec(enabled);
    this.player.setHardwareDecode(enabled);
  }

  /** 全屏底部铺满按钮：公共 FqMenu 直选（铺满屏幕 = 画面矩形 cover 撑满裁溢出，无黑边不变形 /
   *  原始尺寸 = 保持比例留黑边），当前项尾勾；切换即时生效 + 偏好持久化。
   *  菜单打开期间暂停控件自动隐藏（关闭后恢复空闲计时）。 */
  private openFillMenu(): void {
    const items: Array<FqMenuItem> = [];
    const fillItem: FqMenuItem = new FqMenuItem();
    fillItem.label = '铺满屏幕';
    if (this.fillScreen) {
      fillItem.endIcon = $r('sys.symbol.checkmark');
    }
    fillItem.onAction = (): void => {
      this.setFillScreen(true);
    };
    items.push(fillItem);
    const originItem: FqMenuItem = new FqMenuItem();
    originItem.label = '原始尺寸';
    if (!this.fillScreen) {
      originItem.endIcon = $r('sys.symbol.checkmark');
    }
    originItem.onAction = (): void => {
      this.setFillScreen(false);
    };
    items.push(originItem);
    this.fsMenuOpen = true;
    this.cancelFsHide();
    FqMenu.open(this.getUIContext(), PLAYER_FS_FILL_ANCHOR_ID, items, (): void => {
      this.fsMenuOpen = false;
      this.resumeFsAutoHide();
    });
  }

  /** 切换画面铺满（全屏态生效：画面矩形 cover 撑满裁溢出，无黑边不变形，@Local 驱动即时重排），
   * 偏好经 FqAppSettingsStore 持久化（下次进页沿用）。 */
  private setFillScreen(fill: boolean): void {
    if (fill === this.fillScreen) {
      return;
    }
    this.fillScreen = fill;
    FqAppSettingsStore.setVideoFillScreen(fill);
  }

  /** 设置右侧屏幕长按加速倍数（持久化；长按快进实时光标读本字段）。 */
  private setLongPressBoostSpeed(speed: number): void {
    this.longPressBoostSpeed = speed;
    FqAppSettingsStore.setVideoLongPressBoostSpeed(speed);
  }

  /**
   * 切换清晰度档：后端按档重新取流下载解密（loopback /src/ 明文供 mpv），
   * 原位置续播；档名跨集/跨进页记忆（后续集上游仍有该档则沿用，偏好经
   * FqAppSettingsStore 持久化，下次进页直接沿用）。
   * 下载模式 variant url 为上游密文流，mpv 无法直连，必须走重取流链路。
   */
  private switchQuality(index: number): void {
    if (this.loading || index === this.qualityIndex) {
      return;
    }
    const name: string = index >= 0 && index < this.qualityVariants.length
      ? this.qualityVariants[index].name : '';
    const position: number = this.player.state.position;
    this.qualityPreference = name;
    FqAppSettingsStore.setVideoQualityPref(name);
    if (position > 0) {
      this.pendingResumeSec = position;
    }
    this.loadEpisode(this.index, true);
  }

  /**
   * 预热下一集心跳（fqapp _updateWarmNext，1s 心跳驱动）：
   * 剩 FQ_WARM_LEAD_SEC 秒时预取下一集流地址，切集免等取流。
   * 加载中/已预热/取流中不重复；离线缓存集不预热（本地秒开无需预热）。
   */
  private warmNextTick(): void {
    if (this.loading || this.warmInFlight || this.warmSource !== null || !this.player.state.playing) {
      return;
    }
    const next: FqChapter | undefined = this.episodes[this.index + 1];
    if (next === undefined || FqDramaCacheStore.has(next.itemId)) {
      return;
    }
    const duration: number = this.player.state.duration;
    const remain: number = duration - this.player.state.position;
    if (duration <= 0 || remain > FQ_WARM_LEAD_SEC) {
      return;
    }
    this.warmNextEpisode(next);
  }

  /** 预取下一集流（fqapp _updateWarmNext 取流段）：完成后仅当仍是邻集才存，失败静默。 */
  private async warmNextEpisode(episode: FqChapter): Promise<void> {
    const itemId: string = episode.itemId;
    const quality: string = this.qualityPreference;
    const nextIndex: number = this.index + 1;
    this.warmInFlight = true;
    try {
      await FqBackend.get().start(getContext(this));
      const source: FqEpisodeSource = await this.fetchEpisodeSource(nextIndex);
      const current: FqChapter | undefined = this.episodes[this.index + 1];
      if (current !== undefined && current.itemId === itemId && this.qualityPreference === quality) {
        this.warmItemId = itemId;
        this.warmQuality = quality;
        this.warmSource = source;
      }
    } catch (error) {
      // 预热失败静默：切集时走常规取流
    } finally {
      this.warmInFlight = false;
    }
  }

  /** 领取预热流（fqapp _takeWarm）：itemId 且画质偏好一致才命中；否则作废返回 null。 */
  private takeWarmSource(itemId: string): FqEpisodeSource | null {
    const warm: FqEpisodeSource | null = this.warmSource;
    if (warm !== null && this.warmItemId === itemId && this.warmQuality === this.qualityPreference) {
      this.warmSource = null;
      return warm;
    }
    this.dropWarmSource();
    return null;
  }

  /** 丢弃预热（fqapp _dropWarm）。 */
  private dropWarmSource(): void {
    this.warmSource = null;
    this.warmItemId = '';
    this.warmQuality = '';
  }

  /** 关闭剧评半模态：延迟一拍置 isShow（面板事件内同步改 isShow 会被框架丢弃）。 */
  private closeComments(): void {
    const token: number = ++this.commentCloseToken;
    setTimeout((): void => {
      if (token === this.commentCloseToken) {
        this.commentSheetVisible = false;
      }
    }, 0);
  }

  /** 关闭播放设置半模态：延迟一拍置 isShow（面板事件内同步改 isShow 会被框架丢弃）。 */
  private closeSettings(): void {
    this.speedPreview = -1;
    this.settingsPage = '';
    const token: number = ++this.settingsCloseToken;
    setTimeout((): void => {
      if (token === this.settingsCloseToken) {
        this.getUIContext().animateTo({ duration: 200 }, (): void => {
          this.settingsVisible = false;
        });
        this.resumeFsAutoHide();
      }
    }, 0);
  }

  /** 画面单击：锁定态只唤出锁按钮（官方 G6）；全屏切控件显隐，非全屏切播放。 */
  private onVideoTap(): void {
    // FqMenu 关闭点击穿透守卫：全屏档位菜单打开期间画面单击不切控件显隐
    if (this.fsMenuOpen) {
      return;
    }
    if (this.fullScreen && this.fsLocked) {
      this.refreshLockVisibility();
      return;
    }
    if (this.fullScreen) {
      this.toggleFsControls();
    } else if (this.cleanScreen) {
      // 清屏态单击不切播放（双击切），仅唤出「恢复」按钮
      this.refreshCleanRestore();
    } else {
      this.togglePlay();
    }
  }

  /** 全屏控件显隐切换（播放态显示时重新计时自动隐藏，暂停态常驻）。 */
  private toggleFsControls(): void {
    if (this.fsControlsVisible) {
      this.fsControlsVisible = false;
      this.cancelFsHide();
    } else {
      this.fsControlsVisible = true;
      if (this.player.state.playing) {
        this.scheduleFsHide();
      }
    }
  }

  /**
   * 全屏内播放状态切换后同步控制条（mpv 状态异步，以切换意图为准）：
   * 播放 → 亮出 3s 自动隐藏；暂停 → 亮出常驻。
   */
  private syncFsControls(nowPlaying: boolean): void {
    if (!this.fullScreen) {
      return;
    }
    this.fsControlsVisible = true;
    if (nowPlaying) {
      this.scheduleFsHide(nowPlaying);
    } else {
      this.cancelFsHide();
    }
  }

  /**
   * 全屏控件 3s 自动隐藏计时（暂停态跳过：控制条常驻可见）；
   * 显式传入播放意图可避开 mpv 状态异步延迟。
   */
  private scheduleFsHide(playing: boolean | null = null): void {
    this.cancelFsHide();
    const isPlaying: boolean = playing === null ? this.player.state.playing : playing;
    if (!isPlaying) {
      return;
    }
    this.fsHideTimer = setTimeout((): void => {
      this.fsHideTimer = 0;
      this.fsControlsVisible = false;
    }, FQ_FS_HIDE_MS);
  }

  private cancelFsHide(): void {
    if (this.fsHideTimer !== 0) {
      clearTimeout(this.fsHideTimer);
      this.fsHideTimer = 0;
    }
  }

  /**
   * 浮层（档位菜单/半模态/侧边栏等）关闭后恢复全屏控件显隐与空闲自动隐藏：
   * 亮出控制条，播放态重新计 3s（暂停态常驻不计时）。
   */
  private resumeFsAutoHide(): void {
    if (!this.fullScreen) {
      return;
    }
    this.fsControlsVisible = true;
    this.scheduleFsHide();
  }

  /**
   * 全屏顶/底控制条触摸：按下暂停自动隐藏，抬起/移出/取消恢复计时
   * （控制条本身的操作不触发自动隐藏，仅空闲超时隐藏）。
   */
  private onFsBarTouch(event: TouchEvent): void {
    if (!this.fullScreen) {
      return;
    }
    if (event.type === TouchType.Down) {
      this.cancelFsHide();
    } else if (event.type === TouchType.Up || event.type === TouchType.Move ||
      event.type === TouchType.Cancel) {
      this.scheduleFsHide();
    }
  }

  /**
   * 全屏播放区鼠标移动（PC）：视为操作中——亮出控制条并重计 3s 空闲隐藏，
   * 完全不操作才倒计时隐藏。鼠标事件冒泡，控制条/锁按钮上的移动同样到达这里
   * （onHover 进出不可靠：容器与子组件间移动会产生伪进出，不用）。
   */
  private onFsMouseMove(event: MouseEvent): void {
    // 非全屏清屏态：鼠标移动唤出「恢复」按钮并重计自隐（其余非全屏态忽略）
    if (!this.fullScreen) {
      if (this.cleanScreen &&
        (event.action === MouseAction.Hover || event.action === MouseAction.Move)) {
        this.refreshCleanRestore();
      }
      return;
    }
    if (this.fsLocked || this.fsMenuOpen ||
      this.sheetVisible || this.sidePanel.length > 0) {
      return;
    }
    if (event.action !== MouseAction.Hover && event.action !== MouseAction.Move) {
      return;
    }
    this.fsControlsVisible = true;
    this.scheduleFsHide();
  }

  /** 进入全屏沉浸：横屏片源锁横屏并隐藏系统栏（官方 _enterFullscreen）。 */
  private enterFullscreen(): void {
    this.fullScreen = true;
    // 清屏「恢复」按钮全屏态不渲染，挂起自隐计时（退全屏回来重显重计）
    this.cancelCleanRestoreHide();
    this.fsControlsVisible = true;
    this.scheduleFsHide();
    this.applyImmersive(true);
    // 首次进入全屏自动弹全屏手势说明（已弹过/当前正显示引导则不重复）
    if (!this.gestureGuideVisible) {
      this.maybeShowFirstFullscreenGestureGuide();
    }
  }

  /** 退出全屏沉浸：恢复方向与系统栏；离开横屏解除防误触锁（官方 _releaseLock）。
   *  windowFormSettled：窗口形态已被系统接管（PC 全屏中按 ESC 系统窗口化等），
   *  跳过 maximize/recover 还原，仅恢复应用内状态与系统栏。 */
  private exitFullscreen(windowFormSettled: boolean = false): void {
    this.fullScreen = false;
    this.fsLocked = false;
    this.lockVisible = false;
    this.cancelFsHide();
    this.cancelLockHide();
    this.fsControlsVisible = true;
    this.applyImmersive(false, windowFormSettled);
    // 仍处清屏态：重显「恢复」按钮并重计自隐
    if (this.cleanScreen) {
      this.refreshCleanRestore();
    }
  }

  /** 沉浸全屏：进入隐藏系统栏（横屏片源同时锁 AUTO_ROTATION_LANDSCAPE），退出恢复。
   *  PC 侧边栏布局额外接管窗口：进入 maximize(ENTER_IMMERSIVE) 沉浸全屏（隐藏系统标题栏/Dock，
   *  PcMainLayout 同步隐藏应用内标题栏与侧边栏）；退出按进入前窗口状态还原
   *  （最大化 → maximize(EXIT_IMMERSIVE)，自由窗口 → recover() 恢复原尺寸位置）；
   *  windowFormSettled 为 true 时窗口形态已被系统接管（ESC 系统窗口化），跳过还原。 */
  private applyImmersive(enter: boolean, windowFormSettled: boolean = false): void {
    window.getLastWindow(getContext(this)).then((win: window.Window): void => {
      const pcLayout: boolean = useSidebarLayout(appState.WidthBp, appState.windowWidthVp, appState.displayWidthVp);
      if (enter) {
        if (pcLayout) {
          const status: window.WindowStatusType = win.getWindowStatus();
          this.pcFullscreenWasMaximized = status === window.WindowStatusType.MAXIMIZE;
          this.pcFullscreenWasFullscreen = status === window.WindowStatusType.FULL_SCREEN;
          appState.pcImmersiveFullscreen = true;
          win.maximize(window.MaximizePresentation.ENTER_IMMERSIVE).catch((): void => {
            // 窗口沉浸全屏失败保持原窗口形态，仅应用内隐藏标题栏/侧边栏
          });
        }
        if (this.isLandscapeVideo()) {
          win.setPreferredOrientation(window.Orientation.AUTO_ROTATION_LANDSCAPE);
        }
        win.setWindowSystemBarEnable([]);
      } else {
        if (pcLayout) {
          appState.pcImmersiveFullscreen = false;
          if (windowFormSettled) {
            // 窗口形态已被系统接管（ESC 系统窗口化等）：保持用户所选形态，不 maximize/recover
          } else if (this.pcFullscreenWasFullscreen) {
            // 进入前已是沉浸全屏：保持全屏形态，仅恢复应用内标题栏/侧边栏
          } else if (this.pcFullscreenWasMaximized) {
            win.maximize(window.MaximizePresentation.EXIT_IMMERSIVE).catch((): void => {
              // 还原失败保持现状，窗口形态由用户手动调整
            });
          } else {
            win.recover().catch((): void => {
              // 还原失败保持现状，窗口形态由用户手动调整
            });
          }
        }
        win.setPreferredOrientation(window.Orientation.UNSPECIFIED);
        win.setWindowSystemBarEnable(['status', 'navigation']);
      }
    }).catch((): void => {
      // 沉浸设置失败保持系统默认 UI，不影响播放
    });
  }

  /** 封面锚定（start 后 baseUrl 就绪；官方面板头/加载占位同源）。 */
  private resolveCover(): void {
    if (this.coverUrl.length === 0 && PlayerNavParams.cover.length > 0) {
      this.coverUrl = FqBackend.get().resourceUrl(PlayerNavParams.cover);
    }
  }

  /** 加载关联原著（/api/v1/series/{id} 的 video_relate_book；失败静默，不显示横幅）。 */
  private async loadOriginalBook(): Promise<void> {
    // 书源视频无番茄/红果剧集关系数据，不发原著关联请求
    if (this.legadoCtx !== null) {
      return;
    }
    const seriesId: string = PlayerNavParams.contentId;
    if (seriesId.length === 0) {
      return;
    }
    try {
      await FqBackend.get().start(getContext(this));
      this.originalBook = await FqBackend.get().seriesRelateBook(seriesId);
    } catch (error) {
      this.originalBook = null;
    }
  }

  /** 原著书名（横幅文案；无原著为空）。 */
  private originalBookTitle(): string {
    return this.originalBook !== null ? this.originalBook.title : '';
  }

  /** 原著横幅点击 → 原著详情页（官方 kind=book 跳转链路；先暂停播放）。 */
  private openOriginalBook(): void {
    const book: FqSeriesRelateBook | null = this.originalBook;
    if (book === null || book.id.length === 0) {
      return;
    }
    this.player.pause();
    // 暂停即保存续播进度（fqapp 暂停写入点；进详情页期间周期保存已停）
    this.saveCurrentProgress();
    fqPushBookOrDetail(book.id, 'book', book.title, book.cover);
  }

  /** 拉剧集目录并建立播放会话：红果官网详情改版后 vid_list 仅回少量
   * v1_ 令牌集（取流梯子查不到），剧集全集与红果会话章节统一改由番茄
   * 目录数字 itemId 构建（itemId 即红果 vid，与番茄目录集 id 完全一致，
   * 已看/续播/弹幕/离线缓存记录跨源通用）；红果不可用回退番茄会话。 */
  private async loadEpisodes(): Promise<void> {
    const token: number = ++this.loadToken;
    this.loading = true;
    this.errorMsg = '';
    // 进页预载目录（详情页/搜索页/分享/观看全集传入的番茄目录）：全集基准
    const preloaded: FqChapter[] = this.episodes;
    try {
      await FqBackend.get().start(getContext(this));
      this.resolveCover();
      let episodes: FqChapter[] = [];
      this.hongguoSession = false;
      this.hongguoRawChapters = new Map();
      this.hongguoStreamFailCount = 0;
      // 红果可用性探测（「仅番茄源播放」开启时跳过；失败/熔断/剧不在红果
      // → 纯番茄会话）。书源视频不走红果链路（contentId 非番茄/红果 id，
      // 探测必报「缺少有效的drama_id参数」）2026-12-21 修复
      let hongguoChapters: FqHongguoChapters | null = null;
      if (this.legadoCtx === null && !FqAppSettingsStore.getVideoFanqieOnly()) {
        try {
          hongguoChapters = await FqBackend.get().hongguoDramaChapters(
            PlayerNavParams.contentId, this.title);
          if (token !== this.loadToken) {
            return;
          }
        } catch (error) {
          // 红果失败/熔断/剧不在红果：回退番茄目录（会话切番茄源）
          if (token !== this.loadToken) {
            return;
          }
        }
      }
      // 番茄目录全集（数字 itemId）：预载的目录直接用（详情页等入口已拉好），无预载再拉
      if (preloaded.length > 0) {
        episodes = preloaded;
      } else {
        try {
          episodes = await FqBackend.get().directoryChapters(PlayerNavParams.contentId, this.tab);
        } catch (error) {
          if (token !== this.loadToken) {
            return;
          }
        }
      }
      // 红果会话：番茄目录可用且 itemId 全数字 → 会话章节串按目录构建（全集
      // 可播）；目录不可用退回红果 detail 章节（尽力而为，旧剧仍可能回全量）
      if (hongguoChapters !== null) {
        this.hongguoSession = true;
        if (episodes.length > 0 && this.numericItemIds(episodes)) {
          this.hongguoRawChapters = this.buildHongguoRawChapters(episodes);
        } else {
          this.hongguoRawChapters = hongguoChapters.rawByIndex;
          episodes = hongguoChapters.chapters;
        }
      }
      if (token !== this.loadToken) {
        return;
      }
      this.loading = false;
      if (episodes.length === 0) {
        this.errorMsg = '暂无剧集';
        return;
      }
      this.episodes = episodes;
      // 显式起播集（详情目录点击进页）优先；否则续播（fqapp resumeEpisodeIndex）
      const resumeIndex: number = this.explicitStartIndex >= 0 ? -1 : this.resumeStartIndex();
      let target: number = resumeIndex >= 0 ? resumeIndex : 0;
      if (this.explicitStartIndex >= 0) {
        target = this.explicitStartIndex < episodes.length ? this.explicitStartIndex : 0;
      }
      // 番茄会话：弹幕经 map 标题搜索映射红果（hg源会话直连，见 fetchDanmaku，不发 map）
      if (!this.hongguoSession) {
        this.tryLoadHongguoMap();
      }
      this.loadEpisode(target);
    } catch (error) {
      if (token !== this.loadToken) {
        return;
      }
      this.loading = false;
      this.errorMsg = fqErrorMessage(error);
    }
  }

  /** 红果会话章节串构建：番茄目录数字 itemId → detail 同构 chapter JSON
   * （videoUrl 为后端 chapter_vid 识别的 hongguo-cenc:// 形态）。 */
  private buildHongguoRawChapters(chapters: FqChapter[]): Map<number, string> {
    const rawByIndex: Map<number, string> = new Map<number, string>();
    const sid: string = PlayerNavParams.contentId;
    for (let i: number = 0; i < chapters.length; i++) {
      const vid: string = chapters[i].itemId;
      const title: string = chapters[i].title.length > 0 ? chapters[i].title : `第${i + 1}集`;
      rawByIndex.set(i, `{"id":"hongguo:${sid}:${vid}"`
        + `,"title":${JSON.stringify(title)},"videoUrl":"hongguo-cenc://${vid}"}`);
    }
    return rawByIndex;
  }

  /** 目录 itemId 是否全为纯数字（红果取流梯子只认数字 vid，v1_ 令牌查不到）。 */
  private numericItemIds(chapters: FqChapter[]): boolean {
    for (let i: number = 0; i < chapters.length; i++) {
      if (!/^[0-9]+$/.test(chapters[i].itemId)) {
        return false;
      }
    }
    return true;
  }

  /** 在线取流一集（同源贯穿 + 单集降级）：红果会话走 hongguoEpisodeSource
   * （会话章节串由番茄目录数字 itemId 构建 + 清晰度偏好换算短边像素），
   * 瞬时失败静默重试一次，
   * 再失败本集降级番茄取流（集 id 跨源一致，进度/已看/缓存记录不受影响），
   * 连续降级达上限本场不再尝试红果；番茄会话 / 仅番茄开关走流式直连
   * （对齐 fqapp player 恒 mode=stream：后端只解析 CDN 直链与 CENC key，
   * 不整集代下载，起播快且不易后端 500）。 */
  private async fetchEpisodeSource(index: number, refresh: boolean = false): Promise<FqEpisodeSource> {
    const episode: FqChapter | undefined = this.episodes[index];
    if (episode === undefined) {
      throw new FqRequestError('暂无剧集', 502);
    }
    // 书源视频：直接向书源正文规则取视频直链（明文流，无 CENC key/清晰度档）
    if (this.legadoCtx !== null) {
      const url: string = await this.legadoCtx.loadVideoUrl(episode);
      return new FqEpisodeSource(url);
    }
    if (this.hongguoSession && !FqAppSettingsStore.getVideoFanqieOnly()
      && this.hongguoStreamFailCount < FQ_HONGGUO_STREAM_FALLBACK_MAX) {
      const chapterJson: string = this.hongguoRawChapters.get(index) ?? '';
      for (let attempt: number = 0; attempt < 2; attempt++) {
        try {
          const source: FqEpisodeSource = await FqBackend.get().hongguoEpisodeSource(
            PlayerNavParams.contentId, chapterJson, index,
            fqHongguoQualityHeight(this.qualityPreference), this.title, refresh || attempt > 0);
          this.hongguoStreamFailCount = 0;
          return source;
        } catch (error) {
          // 熔断中（503）不重试直接降级；其余失败静默重试一次（间歇性抽风多数可恢复）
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
        'hongguo stream fallback to fanqie, episode %{public}d', index);
    }
    return FqBackend.get().episodeSourceStream(episode.itemId, this.tab, this.qualityPreference);
  }

  /** 加载并起播一集（/api/content 取流 → mpv open）。refresh 为播放失败
   * 重试/切清晰度档专用：跳过后端 5 分钟取流缓存强制重取（换签名换 CDN
   * 边缘），正常切集/连播不传保持缓存秒开。 */
  private async loadEpisode(index: number, refresh: boolean = false): Promise<void> {
    const episode: FqChapter | undefined = this.episodes[index];
    if (episode === undefined) {
      return;
    }
    // 预热作废（fqapp _dropWarm）：切到非预热目标集即丢弃，避免旧预热占位挡住新邻集预热
    if (episode.itemId !== this.warmItemId) {
      this.dropWarmSource();
    }
    // 离开的旧集：实际播放过才标已看/存续播进度（this.index 尚未切换）；
    // 听视频返回切集例外——续播记录以听视频页写入的（新集,听到位置）为准，
    // 跳过旧集回写，避免用进听视频前的旧位置覆盖
    const wasDisplayed: boolean = this.hasDisplayed;
    const switched: boolean = index !== this.index;
    const keepListenProgress: boolean = this.listenReturnSwitch;
    this.listenReturnSwitch = false;
    this.markCurrentWatched();
    if (!keepListenProgress) {
      this.saveCurrentProgress();
    }
    // 选集/切集立即停掉旧集播放（旧集声音即刻消失），不等新集取流完成
    this.player.stop();
    const token: number = ++this.loadToken;
    // 续播位置（仅进页首开那一次）：Media start 偏移起播
    let startSec: number = -1;
    if (this.pendingResumeSec > 0) {
      startSec = this.pendingResumeSec;
      this.pendingResumeSec = -1;
    }
    this.index = index;
    this.loading = true;
    this.errorMsg = '';
    this.seekPreview = -1;
    // 流式直连状态重置（新集重新判定未起播回退；currentLoadStartSec 记录
    // 本次起播偏移，流式未起播回退代理时沿用）
    this.streamKeyInUse = '';
    this.streamProxyFallbackTried = false;
    this.currentLoadStartSec = startSec;
    // 切集且剧评面板开着：bump 打开令牌让面板重置重载（顺带刷新最新评论）
    if (switched && this.commentSheetVisible) {
      this.commentOpenToken += 1;
    }
    try {
      let playUrl: string = '';
      // CENC 内容密钥（红果 cenc-aes-ctr 流必带；番茄 /src/ 与本地缓存为明文，空串）
      let playKeyHex: string = '';
      // 清晰度档重置（离线缓存/取流失败回退均按默认流处理）
      this.qualityVariants = [];
      this.qualityIndex = -1;
      // 离线缓存命中：直接播本地文件，跳过在线取流（无网也可看已缓存集）
      if (FqDramaCacheStore.has(episode.itemId)) {
        this.resolveCover();
        playUrl = FqDramaCacheStore.filePath(episode.itemId);
        // 缓存文件是下载时的那一档，清晰度菜单只回显该档名
        // （本地文件无法换档，与 fqapp 离线回放 toSource 单档语义一致）
        const cachedEpisode: FqCachedEpisode | null = FqDramaCacheStore.episodeOf(episode.itemId);
        if (cachedEpisode !== null && cachedEpisode.variantName.length > 0) {
          this.qualityVariants = [new FqEpisodeVariant(cachedEpisode.variantName, playUrl, '', 0)];
          this.qualityIndex = 0;
        }
      } else {
        await FqBackend.get().start(getContext(this));
        this.resolveCover();
        // 预热命中（fqapp _takeWarm）：免取流直接用预取地址；refresh 重试
        // 例外（坏地址重试不作废预热但本次绕开，强制重取新流换边缘）
        let source: FqEpisodeSource | null = refresh ? null : this.takeWarmSource(episode.itemId);
        if (source === null) {
          source = await this.fetchEpisodeSource(index, refresh);
        }
        playUrl = source.url;
        playKeyHex = source.keyHex;
        this.qualityVariants = source.variants;
        if (source.quality.length > 0) {
          for (let i: number = 0; i < source.variants.length; i++) {
            if (source.variants[i].name === source.quality) {
              this.qualityIndex = i;
              break;
            }
          }
        }
      }
      if (token !== this.loadToken) {
        return;
      }
      this.startEpisodePlayback(episode, playUrl, playKeyHex, startSec, wasDisplayed, switched, keepListenProgress);
    } catch (error) {
      if (token !== this.loadToken) {
        return;
      }
      // 在线取流失败回退离线缓存（联网失败仍可看已缓存集）
      if (FqDramaCacheStore.has(episode.itemId)) {
        this.startEpisodePlayback(episode, FqDramaCacheStore.filePath(episode.itemId), '',
          startSec, wasDisplayed, switched, keepListenProgress);
        return;
      }
      this.loading = false;
      this.errorMsg = fqErrorMessage(error);
    }
  }

  /** surface 挂载回调（PlayerConfig.onReady）：标记就绪并补播暂存的起播媒体。 */
  private onPlayerSurfaceReady(): void {
    this.surfaceReady = true;
    const pending: Media | null = this.pendingOpenMedia;
    if (pending !== null) {
      this.pendingOpenMedia = null;
      this.player.open(pending);
      this.loading = false;
      this.syncKeepScreenOn(true);
    }
  }

  /**
   * 起播公共尾段（在线取流 / 离线缓存命中 / 取流失败回退缓存共用）：
   * 关听书、mpv open（含续播 start 偏移与 CENC decryptionKey）、AVSession/后台任务、
   * 续播记录重置与弹幕整池作废。keyHex 为空即明文流（番茄 /src/、本地缓存）。
   */
  private startEpisodePlayback(episode: FqChapter, url: string, keyHex: string, startSec: number,
    wasDisplayed: boolean, switched: boolean, keepListenProgress: boolean): void {
    // 记录当前集流的 CENC key（空 = 明文/本地缓存/代理回退）：流式直连未起播
    // 的 eof 据此判定是否可回退后端代理
    this.streamKeyInUse = keyHex;
    // 进页首集起播：排封面遮罩安全兜底（params 4s 未到也撤，防永久遮罩）
    this.scheduleFirstCoverSafety();
    // surface 未就绪：暂存 Media 延到 onReady 回调补播（loading 保持 true 盖住空窗）；
    // 就绪则立即起播并关 loading
    if (this.surfaceReady) {
      this.loading = false;
      this.player.open(startSec > 0
        ? new Media(url, { start: startSec, decryptionKey: keyHex })
        : new Media(url, { decryptionKey: keyHex }));
      if (!this.pageGone && !this.pageHidden && !appState.appInBackground) {
        FqWindowManager.setKeepScreenOn('player', true, true);
      }
    } else {
      this.pendingOpenMedia = startSec > 0
        ? new Media(url, { start: startSec, decryptionKey: keyHex })
        : new Media(url, { decryptionKey: keyHex });
    }
    // 播放视频即停止听书（fqAudioSession 完整关闭链路：进度持久化、
    // 引擎释放、后台任务停止、AVSession 销毁、播控球消失）
    if (fqAudioSession.hasSession) {
      fqAudioSession.close();
    }
    // 新集起播：重置「实际播放」guard（旧集残余走表不再计入）
    this.hasDisplayed = false;
    // AVSession/后台长时任务：会话确保 + 元数据（时长随 1s tick 补发）
    this.mediaDurationSynced = -1;
    this.media.ensureSession('video');
    this.media.startBackground();
    this.pushMediaMetadata();
    if (wasDisplayed && switched && !keepListenProgress && !this.previewNoSave) {
      // 切集：续播记录立即指向新集（位置 0；周期/暂停/退出再精化），
      // 避免切集后立刻退出仍续播回旧集；同集重试不覆盖原位置
      // （听视频返回切集跳过：新集起播位置由听到的位置决定，不重置为 0；
      //  预览模式跳过：续播记录保持本机值）
      this.progress = new FqWatchedProgress(episode.itemId, 0, 0, this.seriesPercent(0));
      FqWatchedStore.saveProgress(PlayerNavParams.contentId, this.progress);
    }
    // 弹幕整池作废（切集），按 0 起取新集首批
    this.resetDanmaku();
    // 边看边往后缓存：起播延时 2s 排后面 N 集（同集去重，切集作废旧定时器）
    this.scheduleAutoCache();
  }

  /**
   * 边看边往后缓存（fqapp _scheduleAutoCache 同款）：这一集起播后延时 2s 把
   * 后面 ahead 集排进离线下载队列（仅 Wi-Fi、只保留最近一段），断网也能接着看。
   * 同一集起播/换流/重试只排一次；切集/离页（loadToken 变化）后旧定时器作废。
   */
  private scheduleAutoCache(): void {
    if (FqAppSettingsStore.getDramaAutoCacheAhead() <= 0) {
      hilog.info(0x0001, FQ_AUTO_CACHE_LOG_TAG, 'schedule skip: ahead=0 (off)');
      return;
    }
    if (this.autoCacheFor === this.index) {
      return;
    }
    if (this.autoCacheTimer !== 0 && this.autoCacheTimerIndex === this.index) {
      return;
    }
    if (this.autoCacheTimer !== 0) {
      clearTimeout(this.autoCacheTimer);
    }
    const token: number = this.loadToken;
    const index: number = this.index;
    this.autoCacheTimerIndex = index;
    this.autoCacheTimer = setTimeout((): void => {
      this.autoCacheTimer = 0;
      this.autoCacheTimerIndex = -1;
      // 切集/离页后旧定时器作废（fqapp 用播放器实例判活，这里用加载令牌等价）
      if (token !== this.loadToken) {
        hilog.info(0x0001, FQ_AUTO_CACHE_LOG_TAG,
          `timer stale: token ${token} != ${this.loadToken}`);
        return;
      }
      this.autoCacheNext();
    }, FQ_AUTO_CACHE_DELAY_MS);
    hilog.info(0x0001, FQ_AUTO_CACHE_LOG_TAG,
      `scheduled index=${index} token=${token} in ${FQ_AUTO_CACHE_DELAY_MS}ms`);
  }

  /**
   * 排后面 ahead 集自动缓存（fqapp autoCacheEpisodes 范围：index+1 .. index+ahead）。
   * 仅 Wi-Fi：测不出网络形态按「不是 Wi-Fi」处理——自动缓存没有流量确认兜底；
   * 排上了才算这一集处理过，早退不算，否则该集永远没机会再自动缓存。
   */
  private async autoCacheNext(): Promise<void> {
    const index: number = this.index;
    const ahead: number = FqAppSettingsStore.getDramaAutoCacheAhead();
    if (ahead <= 0) {
      hilog.info(0x0001, FQ_AUTO_CACHE_LOG_TAG, 'next skip: ahead=0 (off)');
      return;
    }
    const start: number = index + 1;
    if (start <= 0 || start >= this.episodes.length) {
      hilog.info(0x0001, FQ_AUTO_CACHE_LOG_TAG,
        `next skip: no upcoming (index=${index}, eps=${this.episodes.length})`);
      return;
    }
    if (FqAppSettingsStore.isDramaAutoCacheWifiOnly() && !(await this.isUnmeteredOnline())) {
      hilog.info(0x0001, FQ_AUTO_CACHE_LOG_TAG, 'next skip: wifi-only gate blocked');
      return;
    }
    const end: number = Math.min(start + ahead, this.episodes.length);
    let enqueued: number = 0;
    for (let i: number = start; i < end; i++) {
      const episode: FqChapter | undefined = this.episodes[i];
      if (episode !== undefined) {
        this.dl.enqueue(PlayerNavParams.contentId, episode.itemId, episode.title,
          this.title, PlayerNavParams.cover, PlayerNavParams.kind, i + 1, true,
          this.qualityPreference, this.hongguoSession ? (this.hongguoRawChapters.get(i) ?? '') : '');
        enqueued++;
      }
    }
    hilog.info(0x0001, FQ_AUTO_CACHE_LOG_TAG,
      `enqueued ${enqueued} auto episodes (index=${index}, ahead=${ahead})`);
    this.autoCacheFor = index;
    this.trimAutoCache(ahead);
  }

  /** 当前默认网络是否 Wi-Fi / 以太网承载（fqapp foldConnectivity 同款判据：
   *  按承载类型判定而非系统 metered 标志——部分设备把 Wi-Fi 网络标为计量，
   *  用 metered 标志会误拦自动缓存；探测失败按计量网络处理，fail-closed）。 */
  private async isUnmeteredOnline(): Promise<boolean> {
    try {
      const hasNet: boolean = await connection.hasDefaultNet();
      if (!hasNet) {
        hilog.info(0x0001, FQ_AUTO_CACHE_LOG_TAG, 'net probe: no default net');
        return false;
      }
      const netHandle: connection.NetHandle = await connection.getDefaultNet();
      const caps: connection.NetCapabilities = await connection.getNetCapabilities(netHandle);
      let unmetered: boolean = false;
      const bearers: string[] = [];
      for (const bearer of caps.bearerTypes) {
        bearers.push(`${bearer}`);
        if (bearer === connection.NetBearType.BEARER_WIFI
          || bearer === connection.NetBearType.BEARER_ETHERNET) {
          unmetered = true;
        }
      }
      hilog.info(0x0001, FQ_AUTO_CACHE_LOG_TAG,
        `net probe: bearers=${bearers.join('|')}, unmetered=${unmetered}`);
      return unmetered;
    } catch (error) {
      hilog.info(0x0001, FQ_AUTO_CACHE_LOG_TAG, 'net probe: exception, treated as metered');
      return false;
    }
  }

  /**
   * 跟着播放进度丢掉自动缓存的旧集（fqapp _trimAutoCache）：只删 auto 记录，
   * 用户手动下的集一律不动；只留当前集之前 2×ahead 以后的。
   */
  private trimAutoCache(ahead: number): void {
    const cutoff: number = this.index - ahead * 2;
    if (cutoff <= 0) {
      return;
    }
    const doomed: string[] = [];
    for (const episode of FqDramaCacheStore.episodesOf(PlayerNavParams.contentId)) {
      if (episode.auto && episode.index - 1 < cutoff) {
        doomed.push(episode.itemId);
      }
    }
    for (const itemId of doomed) {
      FqDramaCacheStore.removeEpisode(itemId);
    }
    hilog.info(0x0001, FQ_AUTO_CACHE_LOG_TAG,
      `trim: cutoff=${cutoff}, removed=${doomed.length}`);
  }

  /**
   * 标记当前集已看（对齐 fqapp watched_episodes.dart：按集 itemId 逐集持久化）：
   * 实际播放过（hasDisplayed）才标，绝不按「当前集之前」补造中间集；
   * 切集（loadEpisode 入口）与页面销毁时调用。
   */
  private markCurrentWatched(): void {
    if (!this.hasDisplayed) {
      return;
    }
    // 预览模式（分享「保持我的进度」）：本次不标已看
    if (this.previewNoSave) {
      return;
    }
    const episode: FqChapter | undefined = this.episodes[this.index];
    if (episode === undefined || episode.itemId.length === 0) {
      return;
    }
    if (FqWatchedStore.mark(PlayerNavParams.contentId, episode.itemId)) {
      this.watchedIds = this.copyWatchedIds();
    }
  }

  /** 从 store 拷贝本剧已看集合（Set 重赋值驱动选集面板刷新）。 */
  private copyWatchedIds(): Set<string> {
    const ids: Set<string> = new Set<string>();
    FqWatchedStore.ids(PlayerNavParams.contentId).forEach((id: string): void => {
      ids.add(id);
    });
    return ids;
  }

  /**
   * 进页续播集下标（fqapp startEpisodeIndex ?? resumeEpisodeIndex ?? 0）：
   * 按集 itemId 匹配进度记录；命中且未播完时挂待恢复位置（首开 Media start 消费），
   * 播完则该集从头；无记录/不在目录返回 -1。
   */
  private resumeStartIndex(): number {
    const saved: FqWatchedProgress | null = this.progress;
    if (saved === null) {
      return -1;
    }
    for (let index: number = 0; index < this.episodes.length; index++) {
      if (this.episodes[index].itemId === saved.episodeId) {
        const finished: boolean = saved.duration > 0 && saved.position >= saved.duration - 0.5;
        this.pendingResumeSec = finished ? -1 : saved.position;
        return index;
      }
    }
    return -1;
  }

  /**
   * 保存当前集续播进度（fqapp _persistProgress：以集 itemId 为键、与已看分开记录）；
   * 实际播放过才存（hasDisplayed guard，首帧/起播不存）。
   */
  private saveCurrentProgress(): void {
    if (!this.hasDisplayed) {
      return;
    }
    // 预览模式（分享「保持我的进度」）：本次不写续播（this.progress 保持本机值）
    if (this.previewNoSave) {
      return;
    }
    const episode: FqChapter | undefined = this.episodes[this.index];
    if (episode === undefined || episode.itemId.length === 0) {
      return;
    }
    this.progress = new FqWatchedProgress(episode.itemId,
      this.player.state.position, this.player.state.duration,
      this.seriesPercent(this.episodeFraction()));
    FqWatchedStore.saveProgress(PlayerNavParams.contentId, this.progress);
    // 观看历史（短剧页「最近」频道）：按剧 upsert，最新在前
    FqWatchedStore.recordHistory(new FqWatchHistoryRecord(
      PlayerNavParams.contentId, PlayerNavParams.kind, PlayerNavParams.title,
      PlayerNavParams.cover, episode.itemId, this.index,
      this.player.state.position, this.player.state.duration,
      this.progress.percent, Date.now()));
  }

  /** 整剧百分比 0..100（书架角标）：(当前集下标 + 集内比例)/总集数；无效返回 -1。 */
  private seriesPercent(fraction: number): number {
    const total: number = this.episodes.length;
    if (total <= 0 || this.index < 0 || this.index >= total) {
      return -1;
    }
    const value: number = Math.round(((this.index + fraction) / total) * 100);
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

  /** 周期保存续播进度（5s 一存，仅播放中；暂停不重复盖时间戳）。 */
  private progressSaveTick(): void {
    this.progressTick += 1;
    if (this.progressTick < 5) {
      return;
    }
    this.progressTick = 0;
    if (this.player.state.playing) {
      this.saveCurrentProgress();
    }
  }

  /**
   * 长按屏幕右侧 2 倍速快进（官方 jq3 长按带外分支 / fqapp _startBoost）：
   * 按住期间 2x，松开恢复原倍速；锁定态不响应（只唤出锁按钮）。
   */
  private beginSpeedBoost(event?: GestureEvent): void {
    if (this.fsLocked) {
      this.refreshLockVisibility();
      return;
    }
    if (this.speedBoost || event === undefined) {
      return;
    }
    // 真机偶发 fingerList 元素为 undefined（jscrash 2026-12-03），缺指直接忽略
    const fingerX: number | undefined = event.fingerList[0]?.globalX;
    if (fingerX === undefined) {
      return;
    }
    // 仅屏幕右侧生效（globalX 与 display 宽同取当前方向、统一换算 vp）
    const displayData: display.Display = display.getDefaultDisplaySync();
    const density: number = displayData.densityPixels > 0 ? displayData.densityPixels : 1;
    const widthVp: number = displayData.width / density;
    if (fingerX < widthVp / 2) {
      return;
    }
    const current: number = this.player.state.speed;
    this.boostRestoreSpeed = current > 0 ? current : 1.0;
    this.speedBoost = true;
    this.player.setSpeed(this.longPressBoostSpeed);
  }

  /** 松开长按：结束倍数快进，恢复原倍速。 */
  private endSpeedBoost(): void {
    if (!this.speedBoost) {
      return;
    }
    this.speedBoost = false;
    this.player.setSpeed(this.boostRestoreSpeed > 0 ? this.boostRestoreSpeed : 1.0);
    this.boostRestoreSpeed = -1;
  }

  /**
   * 竖滑手势起始：非全屏整个视频区 / 全屏中三分之一 → 切集竖滑；
   * 全屏左三分之一 → 窗口亮度（-1 未调过从 50 起）、右三分之一 → 播放器
   * 软音量（mpv state.volume，钳制 0-100）；锁定态只唤出锁按钮；
   * 半模态/侧边栏打开时不响应。
   */
  private onAdjustPanStart(event?: GestureEvent): void {
    if (this.fsLocked) {
      this.refreshLockVisibility();
      return;
    }
    if (this.sheetVisible || this.settingsVisible || this.commentSheetVisible ||
      this.sidePanel.length > 0 || event === undefined) {
      return;
    }
    // 真机偶发 fingerList 元素为 undefined（jscrash 2026-12-03），缺指直接忽略
    const fingerX: number | undefined = event.fingerList[0]?.globalX;
    const fingerY: number | undefined = event.fingerList[0]?.globalY;
    if (fingerX === undefined || fingerY === undefined) {
      return;
    }
    // 非全屏：整个视频区竖滑 = 切集（上滑下一集 / 下滑上一集）
    if (!this.fullScreen) {
      this.startEpisodeSwipe(event);
      return;
    }
    this.cancelAdjustHide();
    // 左中右三分区判定（globalX 与 display 宽同取当前方向、统一换算 vp，同长按快进）
    const displayData: display.Display = display.getDefaultDisplaySync();
    const density: number = displayData.densityPixels > 0 ? displayData.densityPixels : 1;
    const widthVp: number = displayData.width / density;
    const globalX: number = fingerX;
    if (globalX > widthVp / 3 && globalX < widthVp * 2 / 3) {
      this.startEpisodeSwipe(event);
      return;
    }
    if (globalX <= widthVp / 3) {
      this.gestureAdjust = 'brightness';
      this.adjustStartValue = this.brightnessPercent >= 0 ? this.brightnessPercent : FQ_ADJUST_INIT_PERCENT;
    } else {
      this.gestureAdjust = 'volume';
      const current: number = this.player.state.volume;
      this.adjustStartValue = current > 100 ? 100 : (current < 0 ? 0 : current);
    }
    this.adjustStartY = fingerY;
    this.gestureAdjustPercent = this.adjustStartValue;
  }

  /**
   * 竖滑过程：上滑增大、下滑减小（滑过 FQ_ADJUST_FULL_SWIPE 倍屏高走完全量程）；
   * 亮度即时写窗口 setWindowBrightness（最小 0.01 防全黑），音量即时写 mpv setVolume。
   */
  private onAdjustPanUpdate(event?: GestureEvent): void {
    if (this.episodeSwipeActive) {
      this.updateEpisodeSwipe(event);
      return;
    }
    if (this.gestureAdjust.length === 0 || event === undefined) {
      return;
    }
    // 真机偶发 fingerList 元素为 undefined（jscrash 2026-12-03），缺指直接忽略
    const fingerY: number | undefined = event.fingerList[0]?.globalY;
    if (fingerY === undefined) {
      return;
    }
    const displayData: display.Display = display.getDefaultDisplaySync();
    const density: number = displayData.densityPixels > 0 ? displayData.densityPixels : 1;
    const heightVp: number = displayData.height / density;
    const dy: number = this.adjustStartY - fingerY;
    const delta: number = heightVp > 0 ? dy / (heightVp * FQ_ADJUST_FULL_SWIPE) * 100 : 0;
    let value: number = this.adjustStartValue + delta;
    if (value < 0) {
      value = 0;
    }
    if (value > 100) {
      value = 100;
    }
    this.gestureAdjustPercent = value;
    if (this.gestureAdjust === 'brightness') {
      this.brightnessPercent = value;
      window.getLastWindow(getContext(this)).then((win: window.Window): void => {
        win.setWindowBrightness(Math.max(0.01, value / 100));
      }).catch((): void => {
        // 亮度设置失败保持当前亮度，不影响调节浮层展示
      });
    } else {
      this.player.setVolume(value);
    }
  }

  /** 竖滑结束/取消：切集竖滑按松手位移判定切集或回弹（commit=false 中断必回弹）；
   *  调节浮层短驻后自隐（连续滑动重新开始则保持显示）。 */
  private onAdjustPanEnd(commit: boolean): void {
    if (this.episodeSwipeActive) {
      this.endEpisodeSwipe(commit);
      return;
    }
    if (this.gestureAdjust.length === 0) {
      return;
    }
    this.cancelAdjustHide();
    this.adjustHideTimer = setTimeout((): void => {
      this.adjustHideTimer = 0;
      this.gestureAdjust = '';
    }, FQ_ADJUST_HIDE_MS);
  }

  private cancelAdjustHide(): void {
    if (this.adjustHideTimer !== 0) {
      clearTimeout(this.adjustHideTimer);
      this.adjustHideTimer = 0;
    }
  }

  /** 切集竖滑可用前置（有集数、无错误、划走动画不在进行、无半模态/侧边栏遮挡）。 */
  private episodeSwipeReady(): boolean {
    return this.episodes.length > 1 && this.errorMsg.length === 0 && !this.episodeSwitchAnimating &&
      !this.sheetVisible && !this.settingsVisible && !this.commentSheetVisible && this.sidePanel.length === 0;
  }

  /** 切集竖滑提示文案（方向 + 目标集；边界集提示已是第一/最后一集）。 */
  private episodeSwipeHintText(dir: number): string {
    if (dir > 0) {
      const next: FqChapter | undefined = this.episodes[this.index + 1];
      if (next === undefined) {
        return '已是最后一集';
      }
      return `下一集 ${next.title}`;
    }
    if (dir < 0) {
      const prev: FqChapter | undefined = this.episodes[this.index - 1];
      if (prev === undefined) {
        return '已是第一集';
      }
      return `上一集 ${prev.title}`;
    }
    return '上滑下一集 · 下滑上一集';
  }

  /** 切集竖滑起始：记录起点并亮出初始提示（整页跟手，切不切集松手判定）。 */
  private startEpisodeSwipe(event?: GestureEvent): void {
    this.resetEpisodeSwipeState();
    if (!this.episodeSwipeReady() || event === undefined) {
      return;
    }
    // 真机偶发 fingerList 元素为 undefined（jscrash 2026-12-03），缺指直接忽略
    const fingerY: number | undefined = event.fingerList[0]?.globalY;
    if (fingerY === undefined) {
      return;
    }
    // 挤掉上一轮调节浮层（两浮层同居中会叠影）
    if (this.gestureAdjust.length > 0) {
      this.cancelAdjustHide();
      this.gestureAdjust = '';
    }
    this.episodeSwipeActive = true;
    this.episodeSwipeStartY = fingerY;
    this.episodeSwipeHint = this.episodeSwipeHintText(0);
  }

  /**
   * 切集竖滑过程：整页 1:1 跟手（切不切集松手判定，过程不锁死）；过提示阈值
   * 亮方向文案；无上/下一集方向橡皮筋阻尼（拉不动）。
   */
  private updateEpisodeSwipe(event?: GestureEvent): void {
    if (!this.episodeSwipeActive || event === undefined) {
      return;
    }
    // 真机偶发 fingerList 元素为 undefined（jscrash 2026-12-03），缺指直接忽略
    const fingerY: number | undefined = event.fingerList[0]?.globalY;
    if (fingerY === undefined) {
      return;
    }
    const dy: number = this.episodeSwipeStartY - fingerY;
    this.episodeSwipeLastDy = dy;
    const canNext: boolean = this.index + 1 < this.episodes.length;
    const canPrev: boolean = this.index > 0;
    // 方向提示（边界集提示已是第一/最后一集）
    let dir: number = 0;
    if (dy > FQ_EPISODE_SWIPE_HINT_VP) {
      dir = 1;
    } else if (dy < -FQ_EPISODE_SWIPE_HINT_VP) {
      dir = -1;
    }
    if (dir !== this.episodeSwipeDir) {
      this.episodeSwipeDir = dir;
      this.episodeSwipeHint = this.episodeSwipeHintText(dir);
    }
    // 整页跟手（-dy：手上移页上移）；无上/下一集方向橡皮筋阻尼（位移衰减，松手回弹）
    if ((dy > 0 && !canNext) || (dy < 0 && !canPrev)) {
      this.episodeSwitchOffset = -dy / FQ_EPISODE_SWIPE_RUBBER;
    } else {
      this.episodeSwitchOffset = -dy;
    }
  }

  /** 切集竖滑触发阈值（vp）：页高 1/4 与下限较大者（需多划一些，松手时判定）。 */
  private episodeSwipeTriggerVp(): number {
    return Math.max(this.pageH() * FQ_EPISODE_SWIPE_TRIGGER_PAGE_RATIO, FQ_EPISODE_SWIPE_TRIGGER_VP);
  }

  /** 切集竖滑结束：|位移| 过触发阈值沿手势方向划走换集；未过阈值/中断/
   *  无目标集整页弹回原位；随后清态。 */
  private endEpisodeSwipe(commit: boolean): void {
    if (this.episodeSwipeActive) {
      const dy: number = this.episodeSwipeLastDy;
      const threshold: number = this.episodeSwipeTriggerVp();
      let switched: boolean = false;
      if (commit && dy >= threshold && this.index + 1 < this.episodes.length) {
        switched = this.playEpisodeSwitchAnim(this.index + 1);
      } else if (commit && dy <= -threshold && this.index > 0) {
        switched = this.playEpisodeSwitchAnim(this.index - 1);
      }
      if (!switched && !this.episodeSwitchAnimating && this.episodeSwitchOffset !== 0) {
        this.getUIContext().animateTo({ duration: FQ_EPISODE_SWIPE_BACK_MS, curve: Curve.Friction }, (): void => {
          this.episodeSwitchOffset = 0;
        });
      }
    }
    this.resetEpisodeSwipeState();
  }

  /** 清切集竖滑全部状态与提示浮层（不做回弹动画，重开滑/离页用）。 */
  private resetEpisodeSwipeState(): void {
    this.episodeSwipeActive = false;
    this.episodeSwipeDir = 0;
    this.episodeSwipeLastDy = 0;
    this.episodeSwipeHint = '';
  }

  /**
   * 切集划走动画：整页沿手势方向滑出（下一集向上/上一集向下），出场后瞬移到
   * 对侧、加载目标集、再滑入复位；从跟手松手位置续滑时按剩余行程比例缩短时长
   * （松手即续走不顿挫）；动画期间禁止再次触发；令牌作废离页后仍在排队的延时
   * 回调。返回是否成功启动。
   */
  private playEpisodeSwitchAnim(target: number): boolean {
    if (this.episodeSwitchAnimating || target < 0 || target >= this.episodes.length) {
      return false;
    }
    this.episodeSwitchAnimating = true;
    this.episodeSwitchToken += 1;
    const token: number = this.episodeSwitchToken;
    const travel: number = this.pageH();
    const outOffset: number = target > this.index ? -travel : travel;
    // 出场：从当前跟手位置沿手势方向续滑离屏（静止起滑用 EaseIn，续滑用 EaseOut 更顺）
    const from: number = this.episodeSwitchOffset;
    const remainRatio: number = travel > 0
      ? Math.min(1, Math.max(0, Math.abs(outOffset - from) / travel))
      : 1;
    const outMs: number = Math.max(FQ_EPISODE_SWITCH_OUT_MIN_MS,
      Math.round(FQ_EPISODE_SWITCH_OUT_MS * remainRatio));
    const outCurve: Curve = from === 0 ? Curve.EaseIn : Curve.EaseOut;
    this.getUIContext().animateTo({ duration: outMs, curve: outCurve }, (): void => {
      this.episodeSwitchOffset = outOffset;
    });
    setTimeout((): void => {
      if (token !== this.episodeSwitchToken) {
        return;
      }
      // 出场完成：瞬移对侧（间隔一帧让跳变先渲染），换集后滑入
      this.episodeSwitchOffset = -outOffset;
      this.loadEpisode(target);
      setTimeout((): void => {
        if (token !== this.episodeSwitchToken) {
          return;
        }
        this.getUIContext().animateTo({ duration: FQ_EPISODE_SWITCH_IN_MS, curve: Curve.EaseOut }, (): void => {
          this.episodeSwitchOffset = 0;
        });
        setTimeout((): void => {
          if (token !== this.episodeSwitchToken) {
            return;
          }
          this.episodeSwitchAnimating = false;
          this.episodeSwitchOffset = 0;
        }, FQ_EPISODE_SWITCH_IN_MS + 60);
      }, 40);
    }, outMs + 30);
    return true;
  }

  /**
   * 视频区横滑快进/快退起始：记录起始播放位置并亮出中央时间浮层；
   * 锁定态只唤出锁按钮；半模态/侧边栏打开或未就绪（出错/无时长）时不响应。
   */
  private onSeekPanStart(event?: GestureEvent): void {
    if (this.fsLocked) {
      this.refreshLockVisibility();
      return;
    }
    if (this.errorMsg.length > 0 || this.player.state.duration <= 0 ||
      this.sheetVisible || this.settingsVisible || this.commentSheetVisible || this.sidePanel.length > 0) {
      return;
    }
    this.dragSeekFrom = this.player.state.position;
    this.seekPreview = this.dragSeekFrom;
  }

  /**
   * 横滑过程：offsetX 相对滑过屏宽的比例 × FQ_SEEK_FULL_SWIPE_SEC 得到偏移秒数，
   * 目标夹在 [0, 时长]；复用 seekPreview 驱动中央时间浮层与进度条预览（同拖动进度条）。
   */
  private onSeekPanUpdate(event?: GestureEvent): void {
    if (this.dragSeekFrom < 0 || event === undefined) {
      return;
    }
    const displayData: display.Display = display.getDefaultDisplaySync();
    const density: number = displayData.densityPixels > 0 ? displayData.densityPixels : 1;
    const widthVp: number = displayData.width / density;
    const deltaSec: number = widthVp > 0 ? event.offsetX / widthVp * FQ_SEEK_FULL_SWIPE_SEC : 0;
    const duration: number = this.player.state.duration;
    let target: number = this.dragSeekFrom + deltaSec;
    if (target < 0) {
      target = 0;
    }
    if (duration > 0 && target > duration) {
      target = duration;
    }
    this.seekPreview = target;
  }

  /** 横滑结束/取消：松手落到目标位置（同步弹幕、续播进度与播放态，同 skipPosition）。 */
  private onSeekPanEnd(): void {
    if (this.dragSeekFrom < 0) {
      return;
    }
    const target: number = this.seekPreview;
    this.dragSeekFrom = -1;
    this.seekPreview = -1;
    if (target >= 0 && Math.abs(target - this.player.state.position) >= 0.5) {
      this.player.seek(target);
      this.seekDanmaku(target * 1000);
      this.saveCurrentProgress();
      this.syncMediaState(this.player.state.playing);
    }
  }

  /** 调节浮层图标：亮度按高低切太阳档位、音量按档位切喇叭波纹（0 静音斜杠）。 */
  private adjustIconRes(): Resource {
    if (this.gestureAdjust === 'brightness') {
      return this.gestureAdjustPercent < 25 ? $r('sys.symbol.sun_min') : $r('sys.symbol.sun_max');
    }
    if (this.gestureAdjustPercent <= 0) {
      return $r('sys.symbol.speaker_slash_fill');
    }
    if (this.gestureAdjustPercent < 34) {
      return $r('sys.symbol.speaker_wave_1_fill');
    }
    if (this.gestureAdjustPercent < 67) {
      return $r('sys.symbol.speaker_wave_2_fill');
    }
    return $r('sys.symbol.speaker_wave_3_fill');
  }

  /** 锁定态任意触摸：唤出锁按钮并重新计 5s 自隐（官方 d.G6()）。 */
  private refreshLockVisibility(): void {
    this.lockVisible = true;
    this.scheduleLockHide();
  }

  /**
   * 全屏防误触锁切换（官方 d.K6）：锁定 → 控件隐藏且不可呼出、画面操作全吞，
   * 仅锁按钮可唤出（5s 自隐）；解锁 → 控件立即恢复可见；锁不改变播放状态。
   */
  private toggleLock(): void {
    if (this.fsLocked) {
      this.fsLocked = false;
      this.lockVisible = false;
      this.cancelLockHide();
      this.fsControlsVisible = true;
      this.scheduleFsHide();
    } else {
      this.fsLocked = true;
      this.fsControlsVisible = false;
      this.cancelFsHide();
      this.lockVisible = true;
      this.scheduleLockHide();
    }
  }

  /** 锁定按钮自动隐藏计时（锁定后 5s；官方 d.G6()）。 */
  private scheduleLockHide(): void {
    this.cancelLockHide();
    this.lockHideTimer = setTimeout((): void => {
      this.lockHideTimer = 0;
      if (this.fsLocked) {
        this.lockVisible = false;
      }
    }, FQ_LOCK_HIDE_MS);
  }

  private cancelLockHide(): void {
    if (this.lockHideTimer !== 0) {
      clearTimeout(this.lockHideTimer);
      this.lockHideTimer = 0;
    }
  }

  /**
   * 播放暂停切换：mpv 状态异步更新，判定一律以返回的切换意图为准；
   * 暂停即保存续播进度（fqapp 暂停写入点）；中央按钮点击才出现
   * （暂停常驻/播放 3s 隐藏）。
   */
  private togglePlay(): boolean {
    if (this.errorMsg.length > 0) {
      return this.player.state.playing;
    }
    const wasPlaying: boolean = this.player.state.playing;
    if (this.player.state.eof) {
      this.player.play();
    } else {
      this.player.playOrPause();
    }
    const nowPlaying: boolean = !wasPlaying;
    this.centerBtnVisible = true;
    // AVSession 播放态与屏幕常亮立即同步（意图优先，绕过 mpv 状态异步）
    this.syncMediaState(nowPlaying);
    FqWindowManager.setKeepScreenOn('player',
      nowPlaying && !this.pageGone && !this.pageHidden && !appState.appInBackground, nowPlaying);
    if (wasPlaying) {
      // 点击后进入暂停：按钮常驻
      this.cancelCenterHide();
      this.saveCurrentProgress();
    } else {
      // 点击后进入播放：3s 后自动隐藏
      this.scheduleCenterHide();
    }
    return nowPlaying;
  }

  /** 中央播放按钮 3s 自动隐藏计时。 */
  private scheduleCenterHide(): void {
    this.cancelCenterHide();
    this.centerHideTimer = setTimeout((): void => {
      this.centerHideTimer = 0;
      this.centerBtnVisible = false;
    }, FQ_FS_HIDE_MS);
  }

  private cancelCenterHide(): void {
    if (this.centerHideTimer !== 0) {
      clearTimeout(this.centerHideTimer);
      this.centerHideTimer = 0;
    }
  }

  // ---------------------------------------------------------------------------
  // 弹幕（/api/v1/videos/{vid}/danmaku，vid = 当前集 itemId）
  // ---------------------------------------------------------------------------

  /** 切集：弹幕整池作废（官方 w()），按 0 起取新集首批。 */
  private resetDanmaku(): void {
    this.danmakuLoadToken += 1;
    this.danmakuCursor = '';
    this.danmakuHasMore = false;
    this.danmakuLoadedToMs = 0;
    this.danmakuFirstTries = 0;
    this.danmakuItems = [];
    this.danmakuResetToken += 1;
    this.fetchDanmaku(0);
  }

  /** seek：清已飞状态、cursor 清空，按目标时间重取（官方 ON_SEEK_FINISH）。 */
  private seekDanmaku(targetMs: number): void {
    this.danmakuCursor = '';
    this.danmakuHasMore = false;
    this.danmakuFirstTries = 0;
    this.danmakuResetToken += 1;
    this.fetchDanmaku(Math.max(0, targetMs));
  }

  /** 弹幕进度心跳：接近已加载右界时按 cursor 续拉下一批；
   * 起播时 duration 未知导致首批被跳过的，时长就绪后限次补拉首批。 */
  private danmakuTick(): void {
    if (this.legadoCtx !== null) {
      return;
    }
    if (this.errorMsg.length > 0 || this.episodes.length === 0 || !this.danmakuOn) {
      return;
    }
    const posMs: number = Math.floor(this.player.state.position * 1000);
    if (this.danmakuHasMore && posMs + 4000 >= this.danmakuLoadedToMs) {
      this.fetchDanmaku(this.danmakuLoadedToMs);
      return;
    }
    if (this.danmakuItems.length === 0 && this.danmakuFirstTries < FQ_DANMAKU_FIRST_TRIES
      && this.player.state.duration > 0 && !this.loading) {
      // 弹幕池仍空（起播早于时长就绪被跳过 / 空页把游标带进死胡同）：
      // 清游标限次重拉首批（对齐 hongguoTV：时长一就绪立刻拉，失败限次重试）
      this.danmakuFirstTries += 1;
      this.danmakuCursor = '';
      this.danmakuHasMore = false;
      this.danmakuLoadedToMs = 0;
      this.fetchDanmaku(0);
    }
  }

  /** 当前集对应的红果 vid（映射成功且下标在 vids 范围内；否则空串走番茄源）。 */
  private hongguoVidForIndex(): string {
    const map: FqHongguoMap | null = this.hongguoMap;
    if (map === null) {
      return '';
    }
    return this.index >= 0 && this.index < map.vids.length ? map.vids[this.index] : '';
  }

  /** 尝试映射红果弹幕源（仅番茄会话；hg源会话直连红果弹幕，见 fetchDanmaku）。
   * 一次进页只发一次；异步发起，不阻塞起播；失败静默保持番茄源。 */
  private async tryLoadHongguoMap(): Promise<void> {
    // 书源视频没有红果/番茄弹幕源，不做标题映射（避免无效请求与错误日志）
    if (this.legadoCtx !== null) {
      return;
    }
    if (this.hongguoMapRequested) {
      return;
    }
    this.hongguoMapRequested = true;
    const token: number = ++this.hongguoMapToken;
    const seriesId: string = PlayerNavParams.contentId;
    if (seriesId.length === 0 || this.title.length === 0) {
      return;
    }
    try {
      const map: FqHongguoMap = await FqBackend.get().hongguoMap(seriesId, this.title);
      if (token !== this.hongguoMapToken) {
        return;
      }
      this.hongguoMap = map.matched ? map : null;
      this.hongguoFailCount = 0;
      if (map.matched) {
        // 映射到达：弹幕整池换源重取（此前已按番茄源取过首批）
        this.resetDanmaku();
      }
    } catch (error) {
      // 映射失败静默降级：保持番茄弹幕源
      if (token === this.hongguoMapToken) {
        this.hongguoMap = null;
      }
    }
  }

  /** 取弹幕一页：hg源会话直连红果（contentId 即 series id、itemId 即 vid，
   * 不经 map 标题搜索——搜索偶发空/失败会让整集没弹幕）；番茄会话经 map
   * 映射走红果；失败/未映射回退番茄源；按 id 去重合并、offsetMs 升序。 */
  private async fetchDanmaku(startMs: number): Promise<void> {
    // 书源视频无弹幕源（红果/番茄端点都不认 legado:{hash}），直接跳过不发请求
    if (this.legadoCtx !== null) {
      return;
    }
    const episode: FqChapter | undefined = this.episodes[this.index];
    if (episode === undefined || episode.itemId.length === 0) {
      return;
    }
    const token: number = ++this.danmakuLoadToken;
    const durationSec: number = Math.floor(this.player.state.duration);
    // hg源会话：时长未知（流未就绪）红果弹幕拉不了（后端窗口校验要求时长），
    // 番茄端点也不认红果 vid、会拿「成功但空」的页把游标带进死胡同——不发请求，
    // 留给 danmakuTick 在时长就绪后马上补拉首批
    if (this.hongguoSession && durationSec === 0) {
      return;
    }
    // 红果弹幕目标：hg源会话直连；番茄会话经 map 标题搜索对位
    let hongguoSeriesId: string = '';
    let hongguoVid: string = '';
    if (this.hongguoSession) {
      hongguoSeriesId = PlayerNavParams.contentId;
      hongguoVid = episode.itemId;
    } else {
      const map: FqHongguoMap | null = this.hongguoMap;
      hongguoVid = this.hongguoVidForIndex();
      if (map !== null && hongguoVid.length > 0) {
        hongguoSeriesId = map.hongguoSeriesId;
      }
    }
    if (hongguoSeriesId.length > 0 && hongguoVid.length > 0
      && this.hongguoFailCount < FQ_HONGGUO_MAX_FAILS && durationSec > 0) {
      try {
        const page: FqDanmakuPage = await FqBackend.get().hongguoDanmaku(
          hongguoSeriesId, hongguoVid, startMs, durationSec, this.danmakuCursor);
        if (token !== this.danmakuLoadToken) {
          return;
        }
        this.hongguoFailCount = 0;
        // 红果「成功但空」且整池仍空（items 空 + 无更多）：map 大概率对位到红果
        // 无弹幕的剧/集，整场弃用红果、落入番茄回退——否则空页也按成功 return，
        // 番茄弹幕（fq 源剧 id 有效、本可拿到）永远拉不到，整集没弹幕；
        // 红果部分窗口稀疏（池非空）不触发，保持红果链路
        if (page.items.length === 0 && !page.hasMore && this.danmakuItems.length === 0) {
          this.hongguoFailCount = FQ_HONGGUO_MAX_FAILS;
          this.danmakuCursor = '';
        } else {
          this.applyDanmakuPage(page, startMs);
          return;
        }
      } catch (error) {
        if (token !== this.danmakuLoadToken) {
          return;
        }
        // 红果源本次失败：计入失败数并回退番茄源（连续失败整场弃用红果）；
        // cursor 是源内不透明串，换源前清空避免串源
        this.hongguoFailCount += 1;
        this.danmakuCursor = '';
      }
    }
    try {
      const page: FqDanmakuPage = await FqBackend.get().videoDanmaku(
        episode.itemId, PlayerNavParams.contentId,
        startMs, durationSec, this.danmakuCursor);
      if (token !== this.danmakuLoadToken) {
        return;
      }
      this.applyDanmakuPage(page, startMs);
    } catch (error) {
      // 弹幕拉取失败静默降级：不影响播放
      if (token === this.danmakuLoadToken) {
        this.danmakuHasMore = false;
      }
    }
  }

  /** 合并一页弹幕入池：按 id 去重、保持 offsetMs 升序，推进 cursor/已加载右界。 */
  private applyDanmakuPage(page: FqDanmakuPage, startMs: number): void {
    // hongguoTV 2026-11-25 atEnd 修复：服务端下一窗口越过本集时长时停止翻页，
    // 否则会以 start >= duration 续拉——红果端点窗口校验直接 400，连续失败累计
    // 会整场弃用红果弹幕源（hg源会话回退番茄端点也拿不到弹幕），片尾弹幕丢失。
    const durationMs: number = Math.floor(this.player.state.duration * 1000);
    const atEnd: boolean = durationMs > 0 && page.nextQueryMs >= durationMs;
    this.danmakuCursor = atEnd ? '' : page.cursor;
    this.danmakuHasMore = atEnd ? false : page.hasMore;
    this.danmakuLoadedToMs = page.nextQueryMs > startMs ? page.nextQueryMs : startMs + 5000;
    const seen: Set<string> = new Set<string>();
    const merged: FqDanmaku[] = [];
    for (const item of this.danmakuItems) {
      if (!seen.has(item.id)) {
        seen.add(item.id);
        merged.push(item);
      }
    }
    for (const item of page.items) {
      if (!seen.has(item.id)) {
        seen.add(item.id);
        merged.push(item);
      }
    }
    merged.sort((a: FqDanmaku, b: FqDanmaku): number => a.offsetMs - b.offsetMs);
    this.danmakuItems = merged;
  }

  /** 弹幕开关（官方 Toast 文案：弹幕已开启/已关闭；开关状态持久化）。 */
  private toggleDanmaku(): void {
    this.danmakuOn = !this.danmakuOn;
    FqAppSettingsStore.setVideoDanmakuOn(this.danmakuOn);
    this.getUIContext().getPromptAction().showToast({
      message: this.danmakuOn ? '弹幕已开启' : '弹幕已关闭',
      duration: 1200,
    });
    this.scheduleFsHide();
  }

  /** 重建弹幕样式配置（设置实时生效，无需清在飞弹幕）。 */
  private applyDanmakuCfg(): void {
    this.danmakuCfg = new FqDanmakuViewConfig(this.danmakuFontSize(), this.danmakuAlphaPercent,
      FQ_DANMAKU_SPEED_MULTIPLIERS[this.danmakuSpeedTier - 1], this.danmakuBgTransparent);
  }

  /** 弹幕「显示区域」语义上下文：横屏片源全屏=单行/1/4屏/1/2屏/3/4屏；竖屏=1-4 行。 */
  private isLandscapeDanmaku(): boolean {
    return this.fullScreen && this.isLandscapeVideo();
  }

  /** 弹幕字号（fqapp 5 档 12-20sp，默认 16）。 */
  private danmakuFontSize(): number {
    const tier: number = Math.min(5, Math.max(1, this.danmakuSizeTier));
    return FQ_DANMAKU_TEXT_SIZES[tier - 1];
  }

  private setDanmakuAlpha(percent: number): void {
    this.danmakuAlphaPercent = Math.round(percent);
    FqAppSettingsStore.setDanmakuAlphaPercent(this.danmakuAlphaPercent);
    this.applyDanmakuCfg();
  }

  private setDanmakuSpeedTier(tier: number): void {
    this.danmakuSpeedTier = Math.min(5, Math.max(1, tier));
    FqAppSettingsStore.setDanmakuSpeedTier(this.danmakuSpeedTier);
    this.applyDanmakuCfg();
  }

  private setDanmakuLineCount(count: number): void {
    this.danmakuLineCount = Math.min(4, Math.max(1, count));
    FqAppSettingsStore.setDanmakuLineCount(this.danmakuLineCount);
  }

  private setDanmakuLineSpaceTier(tier: number): void {
    this.danmakuLineSpaceTier = Math.min(4, Math.max(1, tier));
    FqAppSettingsStore.setDanmakuLineSpaceTier(this.danmakuLineSpaceTier);
  }

  private setDanmakuSizeTier(tier: number): void {
    this.danmakuSizeTier = Math.min(5, Math.max(1, tier));
    FqAppSettingsStore.setDanmakuSizeTier(this.danmakuSizeTier);
    this.applyDanmakuCfg();
  }

  private setDanmakuBgTransparent(on: boolean): void {
    this.danmakuBgTransparent = on;
    FqAppSettingsStore.setDanmakuBgTransparent(on);
    this.applyDanmakuCfg();
  }

  /** 恢复默认弹幕设置（对齐 fqapp：落默认值 + Toast「设置成功」）。 */
  private resetDanmakuSettings(): void {
    FqAppSettingsStore.resetDanmakuSettings();
    this.danmakuAlphaPercent = FqAppSettingsStore.getDanmakuAlphaPercent();
    this.danmakuSpeedTier = FqAppSettingsStore.getDanmakuSpeedTier();
    this.danmakuLineCount = FqAppSettingsStore.getDanmakuLineCount();
    this.danmakuLineSpaceTier = FqAppSettingsStore.getDanmakuLineSpaceTier();
    this.danmakuSizeTier = FqAppSettingsStore.getDanmakuSizeTier();
    this.danmakuBgTransparent = FqAppSettingsStore.isDanmakuBgTransparent();
    this.applyDanmakuCfg();
    this.getUIContext().getPromptAction().showToast({ message: '设置成功', duration: 1200 });
  }

  /**
   * 弹幕层高（对齐 fqapp 显示区域档）：
   * 横屏全屏 = 档位屏高占比（单行=一条行高）；竖屏全屏 = 屏上 20%。
   */
  private danmakuLayerHeight(): Length {
    if (this.fullScreen && this.isLandscapeVideo()) {
      const laneH: number = this.danmakuFontSize() + 12;
      const tier: number = Math.min(4, Math.max(1, this.danmakuLineSpaceTier));
      if (tier === 1) {
        return laneH + 4;
      }
      const factor: number = FQ_DANMAKU_LINE_SPACE_FACTORS[tier - 1];
      return Math.max(laneH + 4, Math.round(this.pageH() * factor));
    }
    return '20%';
  }

  /** 弹幕最大车道（竖屏=设置行数 1-4；横屏=区域高度按行高折算，封顶 12）。 */
  private danmakuMaxLanes(): number {
    if (this.fullScreen && this.isLandscapeVideo()) {
      const laneH: number = this.danmakuFontSize() + 12;
      const heightVp: number = Number(this.danmakuLayerHeight());
      return Math.max(1, Math.min(12, Math.floor(heightVp / laneH)));
    }
    return this.danmakuLineCount;
  }

  /** 下一集（横屏控制条/自动连播共用）；末集且开跨季续播时自动接播同系列下一季。 */
  private nextEpisode(): void {
    if (this.index + 1 < this.episodes.length) {
      this.loadEpisode(this.index + 1);
      return;
    }
    this.crossSeasonContinue();
  }

  /**
   * 播完回调：实际播放过（hasDisplayed）且进度到 97% 才自动连播下一集。
   * mpv 打不开流同样触发 eof（加载失败）：未起播的 eof 先回退后端代理
   * 整集下载一次（CDN 边缘 403 换链路即好），仍失败才出重试卡；
   * 播放中断的 eof（进度未到 97%，CDN 半途断流）同样出重试卡并保留
   * 断点，不再误跳下一集；末集停在末帧。
   */
  private onEpisodeEnd(): void {
    // 取流中忽略（player.stop 后旧流残余事件；stop 本身不触发 eof）
    if (this.loading) {
      return;
    }
    if (!this.hasDisplayed) {
      // 流式直连未起播（CDN 边缘 403 / 解密失败等）：回退后端代理整集下载一次
      if (this.streamKeyInUse.length > 0 && !this.streamProxyFallbackTried) {
        const fallbackEpisode: FqChapter | undefined = this.episodes[this.index];
        if (fallbackEpisode !== undefined) {
          this.streamProxyFallbackTried = true;
          this.loadEpisodeViaProxy(fallbackEpisode, this.loadToken);
          return;
        }
      }
      this.loading = false;
      if (this.errorMsg.length === 0) {
        this.errorMsg = '视频加载失败，请重试';
      }
      return;
    }
    // 进度到 97% 才算播完：中断的 eof（CDN 半途断流）保留断点出重试卡，
    // 不把没看完的集误连播到下一集；时长未知（0）按老行为连播
    const duration: number = this.player.state.duration;
    const position: number = this.player.state.position;
    if (duration > 0 && position < duration * FQ_EOF_FINISHED_RATIO) {
      this.pendingResumeSec = position;
      this.errorMsg = '播放中断，请重试';
      return;
    }
    this.nextEpisode();
  }

  /** 流式直连未起播的后端代理回退（/api/content 整集代下载 + /src/ 供流，
   * 自带下载重试换边缘；沿用本次起播偏移，续播位置不丢）。 */
  private async loadEpisodeViaProxy(episode: FqChapter, token: number): Promise<void> {
    hilog.info(0x0001, FQ_AUTO_CACHE_LOG_TAG, 'stream play fallback to backend proxy');
    this.loading = true;
    this.errorMsg = '';
    try {
      const source: FqEpisodeSource = await FqBackend.get().episodeSource(
        episode.itemId, this.tab, this.qualityPreference);
      if (token !== this.loadToken) {
        return;
      }
      this.startEpisodePlayback(episode, source.url, source.keyHex, this.currentLoadStartSec,
        false, false, false);
    } catch (error) {
      if (token !== this.loadToken) {
        return;
      }
      this.loading = false;
      this.errorMsg = fqErrorMessage(error);
    }
  }

  /** 失败重试：无目录先拉目录，否则重取当前集（refresh 强制重取新流，
   * 换签名换 CDN 边缘——坏地址在 5 分钟缓存期内点重试才救得回来）。 */
  private retry(): void {
    if (this.episodes.length === 0) {
      this.loadEpisodes();
    } else {
      this.loadEpisode(this.index, true);
    }
  }

  private openCatalog(): void {
    if (this.episodes.length === 0) {
      return;
    }
    // PC 布局：选集点击呼出右侧详情侧边栏（收起则展开），定位到当前集，不开底部半模态
    if (this.pcSidebarOn()) {
      this.pcSidebarCollapsed = false;
      this.pcPanel = '';
      this.pcEpisodePage = Math.floor(this.index / FQ_CACHE_PAGE_SIZE);
      setTimeout((): void => {
        this.pcScroller.scrollToIndex(this.index, false, ScrollAlign.CENTER);
      }, 120);
      return;
    }
    // 横屏全屏走右侧边栏（少遮挡画面），其余走官方底部半模态
    if (this.fullScreen && this.isLandscapeVideo()) {
      this.openSidePanel('episodes');
      return;
    }
    // 官方面板展开 200ms：视频区随面板撑满全屏（_positionVideo panelFraction）
    if (this.fullScreen) {
      // 全屏（竖屏片源）选集 sheet 打开期间暂停控件自动隐藏（关闭后恢复空闲计时）
      this.cancelFsHide();
    }
    this.getUIContext().animateTo({ duration: 200 }, (): void => {
      this.sheetVisible = true;
    });
  }

  /** 横屏全屏右侧边栏打开：收控件、面板贴右滑入；选集滚到当前集竖直居中。 */
  private openSidePanel(kind: string): void {
    this.cancelFsHide();
    this.settingsPage = '';
    this.fsControlsVisible = false;
    this.getUIContext().animateTo({ duration: 200 }, (): void => {
      this.sidePanel = kind;
    });
    if (kind === 'episodes' && this.episodes.length > 0) {
      this.cancelSideLocate();
      this.sideEpisodePage = Math.floor(this.index / FQ_CACHE_PAGE_SIZE);
      this.sideLocateTimer = setTimeout((): void => {
        this.sideLocateTimer = 0;
        this.sideScroller.scrollToIndex(this.index, false, ScrollAlign.CENTER);
      }, 120);
    }
  }

  /** 关闭横屏全屏右侧边栏：面板滑出，亮出全屏控件并重新计自动隐藏。 */
  private closeSidePanel(): void {
    this.cancelSideLocate();
    this.settingsPage = '';
    this.getUIContext().animateTo({ duration: 200 }, (): void => {
      this.sidePanel = '';
    });
    this.fsControlsVisible = true;
    this.scheduleFsHide();
  }

  private cancelSideLocate(): void {
    if (this.sideLocateTimer !== 0) {
      clearTimeout(this.sideLocateTimer);
      this.sideLocateTimer = 0;
    }
  }

  /** 关闭半模态：延迟一拍置 isShow（面板事件内同步改 isShow 会被框架丢弃）。 */
  private closeSheet(): void {
    const token: number = ++this.sheetCloseToken;
    setTimeout((): void => {
      if (token === this.sheetCloseToken) {
        this.getUIContext().animateTo({ duration: 200 }, (): void => {
          this.sheetVisible = false;
        });
        this.resumeFsAutoHide();
      }
    }, 0);
  }
}
