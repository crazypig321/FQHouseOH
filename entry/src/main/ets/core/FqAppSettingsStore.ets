/**
 * 应用设置持久化（设置页：深色模式 + 后台播放保活）。
 *
 * preferences 独立存储（fq_app_settings）：
 * - themeMode：0 跟随系统 / 1 浅色 / 2 深色（ApplicationContext.setColorMode 即时应用，
 *   EntryAbility onCreate 初始化时恢复）；
 * - themeColor：主题色 key（'' 跟随系统 / orange / gold / green / teal / blue / violet /
 *   pink / red / custom 自定义；预设默认 orange 番茄橙；预设色定义于资源 base/dark
 *   element/color.json 深浅自适应，appState.accentColor 全局引用，切换即时刷新；
 *   custom = 任意 hex 固定色，不随深浅切换）；
 * - themeCustomColor：自定义主题色 hex（themeColor=custom 时生效；经三方 HSB 取色器取色，
 *   默认番茄橙 #FF7A3D；themeColor=custom 时 appState.accentColor 即该值）；
 * - backgroundAudio：后台播放开关（开=支持后台播放：创建 AVSession（ENABLE_BACKGROUND_PLAY）
 *   + 申请 audioPlayback 长时任务；关=无法后台播放：不创建/销毁 AVSession（无胶囊/播控中心
 *   通知）+ 不申请/停掉长时任务，后台播放被系统停止）；
 * - pipVideo：画中画开关（开=视频播放页前台创建画中画控制器并开退后台自动小窗拉起；
 *   FqVideoMedia 后台门控按 后台播放或画中画任一开启 放行 AVSession/长时任务）；
 * - directRead：点击书籍直接进入阅读档位（0 关闭 / 1 仅书架生效 / 2 全局生效，默认 0；
 *   1=仅书架点书直达阅读，2=全部入口点书直达阅读；旧布尔值在 init 时迁移 开=2/关=0）；
 * - updateProxyDownload：更新包代理下载开关（关于页，仅用于下载更新软件包：
 *   开=经代理下载更新包，关=直连）；
 * - changelogShownVersion：更新日志已展示到的版本号（空 = 尚未记录，首次安装）；
 *   Index 冷启动比对当前版本号，不同则自动弹出更新日志 sheet；
 * - disclaimerAccepted：免责声明已同意（false = 首次安装未同意）：Index 冷启动
 *   未同意时弹免责声明弹窗，同意后不再弹（与 changelogShownVersion 同为
 *   首启簿记，不进备份恢复链路）；
 * - legadoSourcesIntroShown：书源管理页说明弹窗已展示（false = 首次进入未展示）：
 *   首进 Legado 书源页弹「书源使用说明」，关闭后记录不再弹（首启簿记，不进备份恢复链路）；
 * - startupTabIndexV2：启动默认展示页（主 Tab 下标 0-4 = 首页/短剧/书架/我的/设置，默认 0 首页；
 *   短剧 Tab 插入后换新键，旧键 startupTabIndex 0-3 在 init 时重映射迁移）；
 *   Index 冷启动按此初始化 HdsTabs/PC Tabs 与 appState.currTabsIndex；
 * - homeStyle：首页样式（0 今日焦点 / 1 排行榜立体书架 / 2 两者共存，默认 0 今日焦点）；
 *   首页按 appState.homeStyle 响应式切换顶部内容；
 * - mineSettingsStyle：我的、设置页面显示样式（0 我的含设置入口 / 1 设置含我的入口 /
 *   2 我的和设置单独显示，默认 2）：0 隐藏设置 Tab（我的页右上角设置按钮路由进设置），
 *   1 隐藏我的 Tab（设置页「用户」区入口路由进我的），2 保持双 Tab（我的页隐藏快捷入口）；
 * - dramaPageEnabled：启用短剧页开关（默认开）：关=底部隐藏短剧页签（fqVisibleTabIndexes
 *   过滤逻辑下标 1），开=恢复显示；appState.dramaPageEnabled 响应式联动主 Tab；
 * - tabBarFollowScroll：悬浮底栏是否跟随滑动显隐（默认开）：开=页面下滑时隐藏、
 *   上滑时显示，关=滚动时底栏始终显示；appState.tabBarFollowScroll 响应式联动；
 * - legadoExploreTabEnabled：开启书源发现页签（默认关）：开=底部在首页与短剧之间新增
 *   「发现」页签（fqVisibleTabIndexes 插入逻辑下标 5），关=隐藏；appState 响应式联动主 Tab；
 * - chapterCacheLimitMb：章节自动缓存大小上限（MB，默认 80，1-102400 即 1MB-100GB；
 *   章节缓存页右上角调节，仅约束阅读自动缓存，整本下载 pin 在预算外不受限）；
 * - dramaAutoCacheAhead：剧集边看边往后缓存集数（对齐 fqapp DramaCachePreferences：
 *   默认 5，0 = 关，0-50；播放页缓存 sheet「边看边缓存」开关 + 3/5/10 档）；
 * - dramaAutoCacheWifiOnly：剧集自动缓存仅 Wi-Fi（默认开；计量网络不自动缓存，
 *   手动下载不受影响）；
 * - videoQualityPref：视频清晰度偏好档名（'' 跟随默认最高档 / 360P-4K 白名单；
 *   播放页清晰度菜单切换即写入，下次进页沿用；白名单见 FQ_VIDEO_QUALITY_PREF_WHITELIST）；
 * - videoFanqieOnly：仅番茄源播放（默认开 = 固定番茄链路；
 *   关 = 智能：红果优先、异常自动回退番茄）。
 * - videoHgSignSdk：hg源签名方式（默认关 = 默认签名：内置固定签名参数三门直连，
 *   SDK v5 全模拟链仅作三门全失败后的兜底；开 = 特殊签名：SDK v5 实时签名优先，
 *   失败回退三门；播放设置菜单切换，取流请求 sign=sdk 透传后端）。
 * - videoDanmakuOn：弹幕开关（默认开 = fqapp DanmakuPreference key_enable_danmaku_by_user；
 *   播放设置弹幕开关切换即写入，下次进页沿用）；
 * - videoPlaybackRate：视频倍速（默认 1.0；fqapp PlayerPreferences player_playback_rate，
 *   0.5-3.0 与倍速滑杆范围一致，播放页/听剧页共用一份）。
 * - videoFillScreen：画面铺满（默认关 = 原始比例留黑边；开 = 全屏画面矩形 cover 撑满裁溢出，
 *   无黑边不变形；全屏底部「铺满」菜单切换）。
 * - videoGestureGuideShown：非全屏手势操作说明已展示（false = 首次看视频自动弹一次）。
 * - videoFullscreenGestureGuideShown：全屏手势操作说明已展示（false = 首次进全屏自动弹一次）。
 *   播放设置「操作说明」按当前播放状态进入对应页，可再次呼出。
 * - videoLongPressBoostSpeed：右侧屏幕长按加速倍数（默认 2 倍速；播放设置「右侧屏幕长按倍数」可调）。
 * - addShelfPickGroup：加入书架时可选分组（默认关）：开 = 各「加入书架」入口先弹分组选择
 *   弹窗（不分组 + 全部分组单选），确认后加入书架并归入选中分组；关 = 直接加入书架（未分组）。
 * - sleepTimerMode：听书定时关闭生效方式（0 关闭 / 1 此次生效 / 2 全局生效）；全局生效时
 *   定时关闭类型/分钟档/截止时间戳/剩余章节数持久化（sleepTimerType/Minutes/Deadline/Chapters），
 *   随备份恢复；此次生效仅作用于当前会话，不进备份。
 * - listenControlStyle：听书播控样式（'ball' 播控球（默认）/ 'bottom' 阅读页底部胶囊；
 *   仅影响阅读页（含边读边听）：ball = 全局悬浮播控球，bottom = 隐藏球、阅读底部中间
 *   悬浮播放/暂停键；其他页面始终播控球不受影响；设置页「阅读与播放」切换）。
 */

import preferences from '@ohos.data.preferences';
import { common, ConfigurationConstant } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { appState } from '../entryability/AppState';
import { fqThemeColorOf } from './FqThemeColors';
import { fqStoreBus } from './FqStoreBus';

const FQ_APP_SETTINGS_NAME: string = 'fq_app_settings';
const FQ_SETTINGS_KEY_THEME: string = 'themeMode';
const FQ_SETTINGS_KEY_THEME_COLOR: string = 'themeColor';
const FQ_SETTINGS_KEY_THEME_CUSTOM_COLOR: string = 'themeCustomColor';
const FQ_SETTINGS_KEY_BG_AUDIO: string = 'backgroundAudio';
const FQ_SETTINGS_KEY_PIP_VIDEO: string = 'pipVideo';
const FQ_SETTINGS_KEY_DIRECT_READ: string = 'directRead';
const FQ_SETTINGS_KEY_UPDATE_PROXY: string = 'updateProxyDownload';
const FQ_SETTINGS_KEY_CHANGELOG_SHOWN: string = 'changelogShownVersion';
const FQ_SETTINGS_KEY_DISCLAIMER_ACCEPTED: string = 'disclaimerAccepted';
const FQ_SETTINGS_KEY_LEGADO_SOURCES_INTRO: string = 'legadoSourcesIntroShown';
const FQ_SETTINGS_KEY_STARTUP_TAB: string = 'startupTabIndexV2';
/** 短剧 Tab 插入前的旧启动页键（0-3；init 读到时重映射迁移到新键）。 */
const FQ_SETTINGS_KEY_STARTUP_TAB_LEGACY: string = 'startupTabIndex';
const FQ_SETTINGS_KEY_HOME_STYLE: string = 'homeStyle';
const FQ_SETTINGS_KEY_MINE_SETTINGS_STYLE: string = 'mineSettingsStyle';
const FQ_SETTINGS_KEY_DRAMA_PAGE_ENABLED: string = 'dramaPageEnabled';
const FQ_SETTINGS_KEY_TAB_BAR_FOLLOW_SCROLL: string = 'tabBarFollowScroll';
const FQ_SETTINGS_KEY_LEGADO_EXPLORE_TAB: string = 'legadoExploreTabEnabled';
const FQ_SETTINGS_KEY_TTS_PERSON: string = 'ttsPerson';
const FQ_SETTINGS_KEY_TTS_RATE: string = 'ttsRate';
const FQ_SETTINGS_KEY_TTS_ENGINE: string = 'ttsEngineId';
const FQ_SETTINGS_KEY_TTS_CAST: string = 'ttsCastId';
const FQ_SETTINGS_KEY_SMART_REACH: string = 'smartReach';
const FQ_SETTINGS_KEY_CHAPTER_CACHE_LIMIT: string = 'chapterCacheLimitMb';
const FQ_SETTINGS_KEY_DRAMA_AUTO_AHEAD: string = 'dramaAutoCacheAhead';
const FQ_SETTINGS_KEY_DRAMA_AUTO_WIFI: string = 'dramaAutoCacheWifiOnly';
const FQ_SETTINGS_KEY_LAN_SHARE: string = 'apiLanShare';
const FQ_SETTINGS_KEY_DANMAKU_ALPHA: string = 'danmakuAlphaPercent';
const FQ_SETTINGS_KEY_DANMAKU_SPEED: string = 'danmakuSpeedTier';
const FQ_SETTINGS_KEY_DANMAKU_LINE_COUNT: string = 'danmakuLineCount';
const FQ_SETTINGS_KEY_DANMAKU_LINE_SPACE: string = 'danmakuLineSpaceTier';
const FQ_SETTINGS_KEY_DANMAKU_SIZE: string = 'danmakuSizeTier';
const FQ_SETTINGS_KEY_DANMAKU_BG_TRANSPARENT: string = 'danmakuBgTransparent';
const FQ_SETTINGS_KEY_VIDEO_HWDEC: string = 'videoHwdec';
const FQ_SETTINGS_KEY_VIDEO_QUALITY_PREF: string = 'videoQualityPref';
const FQ_SETTINGS_KEY_VIDEO_FANQIE_ONLY: string = 'videoFanqieOnly';
const FQ_SETTINGS_KEY_VIDEO_HG_SIGN_SDK: string = 'videoHgSignSdk';
const FQ_SETTINGS_KEY_VIDEO_DANMAKU_ON: string = 'videoDanmakuOn';
const FQ_SETTINGS_KEY_VIDEO_PLAYBACK_RATE: string = 'videoPlaybackRate';
const FQ_SETTINGS_KEY_VIDEO_FILL_SCREEN: string = 'videoFillScreen';
const FQ_SETTINGS_KEY_VIDEO_CROSS_SEASON: string = 'videoCrossSeasonNext';
const FQ_SETTINGS_KEY_VIDEO_GESTURE_GUIDE: string = 'videoGestureGuideShown';
const FQ_SETTINGS_KEY_VIDEO_LONG_PRESS_SPEED: string = 'videoLongPressBoostSpeed';
const FQ_SETTINGS_KEY_VIDEO_FULL_GESTURE_GUIDE: string = 'videoFullscreenGestureGuideShown';
const FQ_SETTINGS_KEY_PERSONAL_RECOMMEND: string = 'personalRecommend';
const FQ_SETTINGS_KEY_PERSONAL_REC_ACCOUNT: string = 'personalRecommendAccount';
const FQ_SETTINGS_KEY_ADD_SHELF_PICK_GROUP: string = 'addShelfPickGroup';
const FQ_SETTINGS_KEY_LISTEN_CONTROL_STYLE: string = 'listenControlStyle';
const FQ_SETTINGS_KEY_SLEEP_TIMER_MODE: string = 'sleepTimerMode';
const FQ_SETTINGS_KEY_SLEEP_TIMER_TYPE: string = 'sleepTimerType';
const FQ_SETTINGS_KEY_SLEEP_TIMER_MINUTES: string = 'sleepTimerMinutes';
const FQ_SETTINGS_KEY_SLEEP_TIMER_DEADLINE: string = 'sleepTimerDeadline';
const FQ_SETTINGS_KEY_SLEEP_TIMER_CHAPTERS: string = 'sleepTimerChapters';

/** 章节自动缓存大小上限默认值（MB）。 */
export const FQ_CHAPTER_CACHE_LIMIT_DEFAULT_MB: number = 80;
/** 章节自动缓存大小上限最小值（MB）。 */
export const FQ_CHAPTER_CACHE_LIMIT_MIN_MB: number = 1;
/** 章节自动缓存大小上限最大值（MB，100GB）。 */
export const FQ_CHAPTER_CACHE_LIMIT_MAX_MB: number = 102400;
/** 剧集边看边往后缓存默认集数（0 = 关；对齐 fqapp DramaCachePreferences.defaultAhead）。 */
export const FQ_DRAMA_AUTO_CACHE_AHEAD_DEFAULT: number = 5;
/** 剧集边看边往后缓存集数上限（对齐 fqapp clamp(0, 50)）。 */
export const FQ_DRAMA_AUTO_CACHE_AHEAD_MAX: number = 50;
/** 边看边往后缓存可选档位（fqapp presetAheads 除 0 = 关）。 */
export const FQ_DRAMA_AUTO_CACHE_AHEAD_PRESETS: number[] = [3, 5, 10];
/** 弹幕速度档位倍率（fqapp DanmakuSettings.speedMultipliers：慢..快 5 档，默认 3 = 适中 1.0）。 */
export const FQ_DANMAKU_SPEED_MULTIPLIERS: number[] = [0.5, 0.7, 1.0, 1.25, 1.5];
/** 弹幕速度档位文案。 */
export const FQ_DANMAKU_SPEED_LABELS: string[] = ['慢', '较慢', '适中', '较快', '快'];
/** 弹幕字号档位（sp；fqapp DanmakuSettings.textSizes 5 档，默认 3 = 16sp）。 */
export const FQ_DANMAKU_TEXT_SIZES: number[] = [12, 14, 16, 18, 20];
/** 弹幕字号档位文案。 */
export const FQ_DANMAKU_SIZE_LABELS: string[] = ['小', '较小', '适中', '较大', '大'];
/** 横屏弹幕显示区域档位屏高占比（fqapp DanmakuSettings.lineSpaceFactors：单行/1/4屏/1/2屏/3/4屏，默认 2 = 1/4屏）。 */
export const FQ_DANMAKU_LINE_SPACE_FACTORS: number[] = [1.0, 0.25, 0.5, 0.75];
/** 横屏弹幕显示区域档位文案。 */
export const FQ_DANMAKU_LINE_SPACE_LABELS: string[] = ['单行', '1/4屏', '1/2屏', '3/4屏'];
/** 弹幕不透明度下限（%；fqapp 面板 20%..100%）。 */
export const FQ_DANMAKU_ALPHA_MIN_PERCENT: number = 20;
/** 弹幕不透明度上限（%）。 */
export const FQ_DANMAKU_ALPHA_MAX_PERCENT: number = 100;
/** 视频倍速下限（与播放设置倍速滑杆最小档一致）。 */
export const FQ_VIDEO_PLAYBACK_RATE_MIN: number = 0.5;
/** 视频倍速上限（与播放设置倍速滑杆最大档一致）。 */
export const FQ_VIDEO_PLAYBACK_RATE_MAX: number = 3.0;
/** 右侧屏幕长按加速默认倍数（官方/原版：2 倍速）。 */
export const FQ_VIDEO_LONG_PRESS_SPEED_DEFAULT: number = 2.0;
/** 右侧屏幕长按加速倍数可选档位。 */
export const FQ_VIDEO_LONG_PRESS_SPEED_PRESETS: number[] = [1.5, 2, 3, 4];
/** 右侧屏幕长按加速倍数下限（与可选档位最小值一致）。 */
export const FQ_VIDEO_LONG_PRESS_SPEED_MIN: number = 1.5;
/** 右侧屏幕长按加速倍数上限（与可选档位最大值一致）。 */
export const FQ_VIDEO_LONG_PRESS_SPEED_MAX: number = 4.0;
/**
 * 视频清晰度偏好档名白名单（'' = 跟随默认最高可用档）。
 * 与后端档名映射一致（短边像素映射 360P~4K）；decode 校验与 store 钳制共用。
 */
export const FQ_VIDEO_QUALITY_PREF_WHITELIST: string[] =
  ['', '360P', '480P', '540P', '720P', '1080P', '2K', '4K'];
/**
 * 账号个性化推荐账号选择白名单（'auto' = 番茄优先 / 'fanqie' 番茄 / 'hongguo' 红果）。
 * decode 校验与 store 钳制共用；白名单外值按 'auto' 处理。
 */
export const FQ_PERSONAL_REC_ACCOUNT_WHITELIST: string[] = ['auto', 'fanqie', 'hongguo'];
/**
 * 听书播控样式白名单（'ball' = 播控球（默认）/ 'bottom' = 阅读页底部胶囊）。
 * decode 校验与 store 钳制共用；白名单外值按 'ball' 处理。
 */
export const FQ_LISTEN_CONTROL_STYLE_WHITELIST: string[] = ['ball', 'bottom'];
/** 听书定时关闭生效方式：关闭。 */
export const FQ_SLEEP_MODE_OFF: number = 0;
/** 听书定时关闭生效方式：此次生效（仅本次会话，不持久化参数）。 */
export const FQ_SLEEP_MODE_SESSION: number = 1;
/** 听书定时关闭生效方式：全局生效（参数持久化并随备份恢复）。 */
export const FQ_SLEEP_MODE_GLOBAL: number = 2;
/** 听书定时关闭生效方式白名单（decode 校验与 store 钳制共用）。 */
export const FQ_SLEEP_MODE_WHITELIST: number[] = [0, 1, 2];
/** 听书定时关闭类型：无。 */
export const FQ_SLEEP_TYPE_NONE: number = 0;
/** 听书定时关闭类型：按分钟倒计时。 */
export const FQ_SLEEP_TYPE_MINUTES: number = 1;
/** 听书定时关闭类型：播完本章。 */
export const FQ_SLEEP_TYPE_CHAPTER_END: number = 2;
/** 听书定时关闭类型：播完自定义章节数。 */
export const FQ_SLEEP_TYPE_CHAPTERS: number = 3;
/** 听书定时关闭类型白名单（decode 校验与 store 钳制共用）。 */
export const FQ_SLEEP_TYPE_WHITELIST: number[] = [0, 1, 2, 3];
/** 听书定时关闭分钟档上限（分钟；备份恢复与 store 钳制一致）。 */
export const FQ_SLEEP_MINUTES_MAX: number = 1440;
/** 听书定时关闭自定义章节数上限（章；备份恢复与 store 钳制一致）。 */
export const FQ_SLEEP_CHAPTERS_MAX: number = 999;

/** 深色模式档位：跟随系统。 */
export const FQ_THEME_FOLLOW: number = 0;
/** 深色模式档位：浅色。 */
export const FQ_THEME_LIGHT: number = 1;
/** 深色模式档位：深色。 */
export const FQ_THEME_DARK: number = 2;
/** 启动默认展示页 Tab 下标上限（主 Tab 共 5 页：首页/短剧/书架/我的/设置）。 */
export const FQ_STARTUP_TAB_MAX_INDEX: number = 4;
/** 首页样式：今日焦点（默认）。 */
export const FQ_HOME_STYLE_SPOTLIGHT: number = 0;
/** 首页样式：排行榜立体书架。 */
export const FQ_HOME_STYLE_RANK: number = 1;
/** 首页样式：今日焦点和排行榜共存。 */
export const FQ_HOME_STYLE_BOTH: number = 2;
/** 首页样式档位上限。 */
export const FQ_HOME_STYLE_MAX: number = 2;
/** 我的、设置页面显示样式：我的含设置入口（隐藏设置 Tab）。 */
export const FQ_MINE_STYLE_MINE_WITH_SETTINGS: number = 0;
/** 我的、设置页面显示样式：设置含我的入口（隐藏我的 Tab）。 */
export const FQ_MINE_STYLE_SETTINGS_WITH_MINE: number = 1;
/** 我的、设置页面显示样式：我的和设置单独显示（默认，双 Tab 保留）。 */
export const FQ_MINE_STYLE_SEPARATE: number = 2;
/** 我的、设置页面显示样式档位上限。 */
export const FQ_MINE_STYLE_MAX: number = 2;
/** 点击书籍直接进入阅读：关闭（点书先进详情页）。 */
export const FQ_DIRECT_READ_OFF: number = 0;
/** 点击书籍直接进入阅读：仅作用于书架（书架点书直达阅读，其余入口进详情页）。 */
export const FQ_DIRECT_READ_SHELF: number = 1;
/** 点击书籍直接进入阅读：全局生效（所有入口点书直达阅读）。 */
export const FQ_DIRECT_READ_GLOBAL: number = 2;

export class FqAppSettingsStore {
  private static pref: preferences.Preferences | null = null;
  private static context: common.Context | null = null;
  private static themeMode: number = FQ_THEME_FOLLOW;
  private static themeColor: string = 'orange';
  /** 自定义主题色 hex（themeColor=custom 时的 accentColor 值；默认番茄橙）。 */
  private static themeCustomColor: string = '#FF7A3D';
  private static backgroundAudio: boolean = true;
  /** 画中画开关（视频退后台自动小窗续播）。 */
  private static pipVideo: boolean = false;
  /** 点击书籍直接进入阅读档位（0 关闭 / 1 仅书架 / 2 全局；appState.directReadMode 响应式联动）。 */
  private static directReadMode: number = FQ_DIRECT_READ_OFF;
  private static updateProxyDownload: boolean = false;
  private static changelogShownVersion: string = '';
  /** 免责声明已同意（首启簿记，不进备份链路；false = 首次安装未同意）。 */
  private static disclaimerAccepted: boolean = false;
  /** 书源管理页说明弹窗已展示（首启簿记，不进备份链路；false = 首次进入未展示）。 */
  private static legadoSourcesIntroShown: boolean = false;
  /** 启动默认展示页（主 Tab 下标 0-4；Index 冷启动初始化 Tab 用）。 */
  private static startupTabIndex: number = 0;
  /** 首页样式（0 今日焦点 / 1 排行榜 / 2 共存；appState.homeStyle 响应式联动）。 */
  private static homeStyle: number = FQ_HOME_STYLE_SPOTLIGHT;
  /** 我的、设置页面显示样式（0 我的含设置入口 / 1 设置含我的入口 / 2 单独显示；appState 响应式联动）。 */
  private static mineSettingsStyle: number = FQ_MINE_STYLE_SEPARATE;
  /** 启用短剧页开关（关=底部隐藏短剧页签；appState.dramaPageEnabled 响应式联动主 Tab）。 */
  private static dramaPageEnabled: boolean = true;
  /** 悬浮底栏是否跟随滑动显隐（开=滚动时隐藏/显示，关=恒显；appState.tabBarFollowScroll 响应式联动）。 */
  private static tabBarFollowScroll: boolean = true;
  /** 开启书源发现页签（开=底部在首页与短剧之间新增「发现」页签；appState 响应式联动主 Tab）。 */
  private static legadoExploreTabEnabled: boolean = false;
  /** 离线朗读音色（textToSpeech person；0 默认女声聆小珊）。 */
  private static ttsPerson: number = 0;
  /** 离线朗读语速（0.5 ~ 2）。 */
  private static ttsRate: number = 1;
  /** 离线朗读引擎 id（'system' 系统朗读 | httpTTS 引擎 id；未知 id 回退 system）。 */
  private static ttsEngineId: string = 'system';
  /** 分角色朗读方案 id（'' = 关闭分角色朗读；未知 id 由会话按关闭处理）。 */
  private static ttsCastId: string = '';
  /** 智感握姿开关。 */
  private static smartReach: boolean = false;
  /** 局域网共享开关（本地接口对局域网开放，对齐 fqapp LanSharePreferences）。 */
  private static apiLanShare: boolean = false;
  /** 章节自动缓存大小上限（MB）。 */
  private static chapterCacheLimitMb: number = FQ_CHAPTER_CACHE_LIMIT_DEFAULT_MB;
  /** 剧集边看边往后缓存集数（0 = 关；播放中自动续存后面 N 集，仅 Wi-Fi）。 */
  private static dramaAutoCacheAhead: number = FQ_DRAMA_AUTO_CACHE_AHEAD_DEFAULT;
  /** 剧集自动缓存仅 Wi-Fi（计量网络不自动缓存；手动下载不受影响）。 */
  private static dramaAutoCacheWifiOnly: boolean = true;
  /** 弹幕不透明度（%，20-100；fqapp key_alpha 默认 255 即 100%）。 */
  private static danmakuAlphaPercent: number = FQ_DANMAKU_ALPHA_MAX_PERCENT;
  /** 弹幕速度档位（1-5，默认 3 适中）。 */
  private static danmakuSpeedTier: number = 3;
  /** 竖屏弹幕行数（1-4，fqapp key_line_count 默认 4）。 */
  private static danmakuLineCount: number = 4;
  /** 横屏弹幕显示区域档位（1-4，fqapp key_line_space 默认 2 = 1/4屏）。 */
  private static danmakuLineSpaceTier: number = 2;
  /** 弹幕字号档位（1-5，fqapp key_text_size 默认 3 = 16sp）。 */
  private static danmakuSizeTier: number = 3;
  /** 弹幕背景透明（不画 40% 黑底气泡，只留文字与阴影；官方气泡底色写死，此为本地开关）。 */
  private static danmakuBgTransparent: boolean = false;
  /** 视频解码方式（true 硬解 ohcodec / false 软解 FFmpeg；播放页即时切换）。 */
  private static videoHwdec: boolean = true;
  /** 视频清晰度偏好档名（'' = 跟随默认最高可用档；白名单外值回退 ''）。 */
  private static videoQualityPref: string = '';
  /** 仅番茄源播放（false = 智能红果优先自动回退；true = 播放页全程番茄链路）。默认开（默认源）。 */
  private static videoFanqieOnly: boolean = true;
  /** hg源签名方式（false = 默认签名三门直连 SDK 兜底；true = 特殊签名 SDK 优先）。 */
  private static videoHgSignSdk: boolean = false;
  /** 弹幕开关（fqapp key_enable_danmaku_by_user 默认开）。 */
  private static videoDanmakuOn: boolean = true;
  /** 视频倍速（fqapp player_playback_rate 默认 1.0；播放页/听剧页共用）。 */
  private static videoPlaybackRate: number = 1.0;
  /** 画面铺满（panscan 裁剪填满；关 = 原始比例留黑边）。 */
  private static videoFillScreen: boolean = false;
  /** 跨季续播（开 = 本季最后一集播完自动接播同系列下一季；关 = 末集播完即停）。 */
  private static videoCrossSeasonNext: boolean = false;
  /** 非全屏手势操作说明已展示（false = 首次看视频自动弹一次；播放设置「操作说明」可再呼出）。 */
  private static videoGestureGuideShown: boolean = false;
  /** 全屏手势操作说明已展示（false = 首次进入全屏自动弹一次）。 */
  private static videoFullscreenGestureGuideShown: boolean = false;
  /** 右侧屏幕长按加速倍数（默认 2 倍速；播放设置「右侧屏幕长按倍数」可调）。 */
  private static videoLongPressBoostSpeed: number = FQ_VIDEO_LONG_PRESS_SPEED_DEFAULT;
  /** 按账号个性化推荐开关（开 = 使用本机已登录红果/番茄 Cookie 请求推荐流）。 */
  private static personalRecommend: boolean = false;
  /** 账号个性化推荐账号选择（'auto' 番茄优先 / 'fanqie' / 'hongguo'；白名单外回退 'auto'）。 */
  private static personalRecommendAccount: string = 'auto';
  /** 加入书架时可选分组（开=加入前弹分组选择；关=直接加入书架「全部」）。 */
  private static addShelfPickGroup: boolean = false;
  /** 听书播控样式（'ball' 播控球 / 'bottom' 阅读页底部胶囊；白名单外回退 'ball'）。 */
  private static listenControlStyle: string = 'ball';
  /** 听书定时关闭生效方式（0 关闭 / 1 此次生效 / 2 全局生效）。 */
  private static sleepTimerMode: number = FQ_SLEEP_MODE_OFF;
  /** 全局生效时的定时关闭类型（0 无 / 1 分钟 / 2 播完本章 / 3 自定义章节数）。 */
  private static sleepTimerType: number = FQ_SLEEP_TYPE_NONE;
  /** 全局生效时的分钟档。 */
  private static sleepTimerMinutes: number = 0;
  /** 全局生效时的分钟倒计时截止时间戳（毫秒；0 = 无）。 */
  private static sleepTimerDeadline: number = 0;
  /** 全局生效时的剩余章节数（播完自定义章节）。 */
  private static sleepTimerChapters: number = 0;

  public static init(context: common.Context): void {
    if (FqAppSettingsStore.pref !== null) {
      return;
    }
    FqAppSettingsStore.context = context;
    try {
      FqAppSettingsStore.pref =
        preferences.getPreferencesSync(context, { name: FQ_APP_SETTINGS_NAME });
    } catch (error) {
      FqAppSettingsStore.pref = null;
      return;
    }
    const pref: preferences.Preferences = FqAppSettingsStore.pref;
    try {
      const rawTheme: preferences.ValueType = pref.getSync(FQ_SETTINGS_KEY_THEME, FQ_THEME_FOLLOW);
      if (typeof rawTheme === 'number') {
        FqAppSettingsStore.themeMode = rawTheme;
      }
      const rawThemeColor: preferences.ValueType = pref.getSync(FQ_SETTINGS_KEY_THEME_COLOR, 'orange');
      if (typeof rawThemeColor === 'string') {
        FqAppSettingsStore.themeColor = rawThemeColor;
      }
      const rawCustomColor: preferences.ValueType =
        pref.getSync(FQ_SETTINGS_KEY_THEME_CUSTOM_COLOR, '#FF7A3D');
      if (typeof rawCustomColor === 'string') {
        FqAppSettingsStore.themeCustomColor = rawCustomColor;
      }
      const rawBg: preferences.ValueType = pref.getSync(FQ_SETTINGS_KEY_BG_AUDIO, true);
      if (typeof rawBg === 'boolean') {
        FqAppSettingsStore.backgroundAudio = rawBg;
      }
      const rawPip: preferences.ValueType = pref.getSync(FQ_SETTINGS_KEY_PIP_VIDEO, false);
      if (typeof rawPip === 'boolean') {
        FqAppSettingsStore.pipVideo = rawPip;
      }
      const rawDirectRead: preferences.ValueType = pref.getSync(FQ_SETTINGS_KEY_DIRECT_READ,
        FQ_DIRECT_READ_OFF);
      if (typeof rawDirectRead === 'number') {
        // 新档位键值（0 关闭 / 1 仅书架 / 2 全局）；范围外回关闭档
        FqAppSettingsStore.directReadMode = Math.round(rawDirectRead) === FQ_DIRECT_READ_SHELF
          || Math.round(rawDirectRead) === FQ_DIRECT_READ_GLOBAL
          ? Math.round(rawDirectRead) : FQ_DIRECT_READ_OFF;
      } else if (typeof rawDirectRead === 'boolean') {
        // 旧布尔开关迁移：开 = 全局生效，关 = 关闭
        FqAppSettingsStore.directReadMode = rawDirectRead ? FQ_DIRECT_READ_GLOBAL : FQ_DIRECT_READ_OFF;
      }
      const rawProxy: preferences.ValueType = pref.getSync(FQ_SETTINGS_KEY_UPDATE_PROXY, false);
      if (typeof rawProxy === 'boolean') {
        FqAppSettingsStore.updateProxyDownload = rawProxy;
      }
      const rawShown: preferences.ValueType = pref.getSync(FQ_SETTINGS_KEY_CHANGELOG_SHOWN, '');
      if (typeof rawShown === 'string') {
        FqAppSettingsStore.changelogShownVersion = rawShown;
      }
      const rawDisclaimer: preferences.ValueType = pref.getSync(FQ_SETTINGS_KEY_DISCLAIMER_ACCEPTED, false);
      if (typeof rawDisclaimer === 'boolean') {
        FqAppSettingsStore.disclaimerAccepted = rawDisclaimer;
      }
      const rawSourcesIntro: preferences.ValueType =
        pref.getSync(FQ_SETTINGS_KEY_LEGADO_SOURCES_INTRO, false);
      if (typeof rawSourcesIntro === 'boolean') {
        FqAppSettingsStore.legadoSourcesIntroShown = rawSourcesIntro;
      }
      const rawStartupTab: preferences.ValueType = pref.getSync(FQ_SETTINGS_KEY_STARTUP_TAB, -1);
      if (typeof rawStartupTab === 'number' && rawStartupTab >= 0
        && rawStartupTab <= FQ_STARTUP_TAB_MAX_INDEX) {
        FqAppSettingsStore.startupTabIndex = Math.round(rawStartupTab);
      } else {
        // 短剧 Tab 插入（index 1）后的旧键迁移：0-3（首页/书架/我的/设置）
        // → 0-4（首页/短剧/书架/我的/设置），迁移结果顺手落新键
        const legacyTab: preferences.ValueType = pref.getSync(FQ_SETTINGS_KEY_STARTUP_TAB_LEGACY, -1);
        if (typeof legacyTab === 'number' && legacyTab >= 0 && legacyTab <= 3) {
          const legacy: number = Math.round(legacyTab);
          const migrated: number = legacy === 0 ? 0 : legacy + 1;
          FqAppSettingsStore.startupTabIndex = migrated;
          try {
            pref.putSync(FQ_SETTINGS_KEY_STARTUP_TAB, migrated);
            pref.flush().catch((_error: BusinessError): void => {
              // 落盘失败不阻断
            });
          } catch (error) {
            // 忽略写入失败
          }
        }
      }
      const rawHomeStyle: preferences.ValueType = pref.getSync(FQ_SETTINGS_KEY_HOME_STYLE,
        FQ_HOME_STYLE_SPOTLIGHT);
      if (typeof rawHomeStyle === 'number' && rawHomeStyle >= FQ_HOME_STYLE_SPOTLIGHT
        && rawHomeStyle <= FQ_HOME_STYLE_MAX) {
        FqAppSettingsStore.homeStyle = Math.round(rawHomeStyle);
      }
      const rawMineSettingsStyle: preferences.ValueType =
        pref.getSync(FQ_SETTINGS_KEY_MINE_SETTINGS_STYLE, FQ_MINE_STYLE_SEPARATE);
      if (typeof rawMineSettingsStyle === 'number' && rawMineSettingsStyle >= FQ_MINE_STYLE_MINE_WITH_SETTINGS
        && rawMineSettingsStyle <= FQ_MINE_STYLE_MAX) {
        FqAppSettingsStore.mineSettingsStyle = Math.round(rawMineSettingsStyle);
      }
      const rawDramaPageEnabled: preferences.ValueType =
        pref.getSync(FQ_SETTINGS_KEY_DRAMA_PAGE_ENABLED, true);
      if (typeof rawDramaPageEnabled === 'boolean') {
        FqAppSettingsStore.dramaPageEnabled = rawDramaPageEnabled;
      }
      const rawTabBarFollowScroll: preferences.ValueType =
        pref.getSync(FQ_SETTINGS_KEY_TAB_BAR_FOLLOW_SCROLL, true);
      if (typeof rawTabBarFollowScroll === 'boolean') {
        FqAppSettingsStore.tabBarFollowScroll = rawTabBarFollowScroll;
      }
      const rawLegadoExploreTab: preferences.ValueType =
        pref.getSync(FQ_SETTINGS_KEY_LEGADO_EXPLORE_TAB, false);
      if (typeof rawLegadoExploreTab === 'boolean') {
        FqAppSettingsStore.legadoExploreTabEnabled = rawLegadoExploreTab;
      }
      const rawTtsPerson: preferences.ValueType = pref.getSync(FQ_SETTINGS_KEY_TTS_PERSON, 0);
      if (typeof rawTtsPerson === 'number' && rawTtsPerson >= 0) {
        FqAppSettingsStore.ttsPerson = rawTtsPerson;
      }
      const rawTtsRate: preferences.ValueType = pref.getSync(FQ_SETTINGS_KEY_TTS_RATE, 1);
      if (typeof rawTtsRate === 'number' && rawTtsRate >= 0.5 && rawTtsRate <= 2) {
        FqAppSettingsStore.ttsRate = rawTtsRate;
      }
      const rawTtsEngine: preferences.ValueType = pref.getSync(FQ_SETTINGS_KEY_TTS_ENGINE, 'system');
      if (typeof rawTtsEngine === 'string' && rawTtsEngine.length > 0) {
        FqAppSettingsStore.ttsEngineId = rawTtsEngine;
      }
      const rawTtsCast: preferences.ValueType = pref.getSync(FQ_SETTINGS_KEY_TTS_CAST, '');
      if (typeof rawTtsCast === 'string') {
        FqAppSettingsStore.ttsCastId = rawTtsCast;
      }
      const rawSmartReach: preferences.ValueType = pref.getSync(FQ_SETTINGS_KEY_SMART_REACH, false);
      if (typeof rawSmartReach === 'boolean') {
        FqAppSettingsStore.smartReach = rawSmartReach;
      }
      const rawLanShare: preferences.ValueType = pref.getSync(FQ_SETTINGS_KEY_LAN_SHARE, false);
      if (typeof rawLanShare === 'boolean') {
        FqAppSettingsStore.apiLanShare = rawLanShare;
      }
      const rawCacheLimit: preferences.ValueType =
        pref.getSync(FQ_SETTINGS_KEY_CHAPTER_CACHE_LIMIT, FQ_CHAPTER_CACHE_LIMIT_DEFAULT_MB);
      if (typeof rawCacheLimit === 'number' && rawCacheLimit >= FQ_CHAPTER_CACHE_LIMIT_MIN_MB
        && rawCacheLimit <= FQ_CHAPTER_CACHE_LIMIT_MAX_MB) {
        FqAppSettingsStore.chapterCacheLimitMb = rawCacheLimit;
      }
      const rawDramaAhead: preferences.ValueType = pref.getSync(FQ_SETTINGS_KEY_DRAMA_AUTO_AHEAD,
        FQ_DRAMA_AUTO_CACHE_AHEAD_DEFAULT);
      if (typeof rawDramaAhead === 'number' && rawDramaAhead >= 0
        && rawDramaAhead <= FQ_DRAMA_AUTO_CACHE_AHEAD_MAX) {
        FqAppSettingsStore.dramaAutoCacheAhead = Math.round(rawDramaAhead);
      }
      const rawDramaWifi: preferences.ValueType = pref.getSync(FQ_SETTINGS_KEY_DRAMA_AUTO_WIFI, true);
      if (typeof rawDramaWifi === 'boolean') {
        FqAppSettingsStore.dramaAutoCacheWifiOnly = rawDramaWifi;
      }
      const rawDmAlpha: preferences.ValueType =
        pref.getSync(FQ_SETTINGS_KEY_DANMAKU_ALPHA, FQ_DANMAKU_ALPHA_MAX_PERCENT);
      if (typeof rawDmAlpha === 'number' && rawDmAlpha >= FQ_DANMAKU_ALPHA_MIN_PERCENT
        && rawDmAlpha <= FQ_DANMAKU_ALPHA_MAX_PERCENT) {
        FqAppSettingsStore.danmakuAlphaPercent = Math.round(rawDmAlpha);
      }
      const rawDmSpeed: preferences.ValueType = pref.getSync(FQ_SETTINGS_KEY_DANMAKU_SPEED, 3);
      if (typeof rawDmSpeed === 'number' && rawDmSpeed >= 1 && rawDmSpeed <= 5) {
        FqAppSettingsStore.danmakuSpeedTier = Math.round(rawDmSpeed);
      }
      const rawDmLines: preferences.ValueType = pref.getSync(FQ_SETTINGS_KEY_DANMAKU_LINE_COUNT, 4);
      if (typeof rawDmLines === 'number' && rawDmLines >= 1 && rawDmLines <= 4) {
        FqAppSettingsStore.danmakuLineCount = Math.round(rawDmLines);
      }
      const rawDmSpace: preferences.ValueType = pref.getSync(FQ_SETTINGS_KEY_DANMAKU_LINE_SPACE, 2);
      if (typeof rawDmSpace === 'number' && rawDmSpace >= 1 && rawDmSpace <= 4) {
        FqAppSettingsStore.danmakuLineSpaceTier = Math.round(rawDmSpace);
      }
      const rawDmSize: preferences.ValueType = pref.getSync(FQ_SETTINGS_KEY_DANMAKU_SIZE, 3);
      if (typeof rawDmSize === 'number' && rawDmSize >= 1 && rawDmSize <= 5) {
        FqAppSettingsStore.danmakuSizeTier = Math.round(rawDmSize);
      }
      const rawDmBg: preferences.ValueType = pref.getSync(FQ_SETTINGS_KEY_DANMAKU_BG_TRANSPARENT, false);
      if (typeof rawDmBg === 'boolean') {
        FqAppSettingsStore.danmakuBgTransparent = rawDmBg;
      }
      const rawHwdec: preferences.ValueType = pref.getSync(FQ_SETTINGS_KEY_VIDEO_HWDEC, true);
      if (typeof rawHwdec === 'boolean') {
        FqAppSettingsStore.videoHwdec = rawHwdec;
      }
      const rawQualityPref: preferences.ValueType = pref.getSync(FQ_SETTINGS_KEY_VIDEO_QUALITY_PREF, '');
      if (typeof rawQualityPref === 'string'
        && FQ_VIDEO_QUALITY_PREF_WHITELIST.indexOf(rawQualityPref) >= 0) {
        FqAppSettingsStore.videoQualityPref = rawQualityPref;
      }
      const rawFanqieOnly: preferences.ValueType = pref.getSync(FQ_SETTINGS_KEY_VIDEO_FANQIE_ONLY, true);
      if (typeof rawFanqieOnly === 'boolean') {
        FqAppSettingsStore.videoFanqieOnly = rawFanqieOnly;
      }
      const rawHgSignSdk: preferences.ValueType = pref.getSync(FQ_SETTINGS_KEY_VIDEO_HG_SIGN_SDK, false);
      if (typeof rawHgSignSdk === 'boolean') {
        FqAppSettingsStore.videoHgSignSdk = rawHgSignSdk;
      }
      const rawDanmakuOn: preferences.ValueType = pref.getSync(FQ_SETTINGS_KEY_VIDEO_DANMAKU_ON, true);
      if (typeof rawDanmakuOn === 'boolean') {
        FqAppSettingsStore.videoDanmakuOn = rawDanmakuOn;
      }
      const rawPlaybackRate: preferences.ValueType =
        pref.getSync(FQ_SETTINGS_KEY_VIDEO_PLAYBACK_RATE, 1.0);
      if (typeof rawPlaybackRate === 'number' && rawPlaybackRate >= FQ_VIDEO_PLAYBACK_RATE_MIN
        && rawPlaybackRate <= FQ_VIDEO_PLAYBACK_RATE_MAX) {
        FqAppSettingsStore.videoPlaybackRate = rawPlaybackRate;
      }
      const rawFillScreen: preferences.ValueType = pref.getSync(FQ_SETTINGS_KEY_VIDEO_FILL_SCREEN, false);
      if (typeof rawFillScreen === 'boolean') {
        FqAppSettingsStore.videoFillScreen = rawFillScreen;
      }
      const rawCrossSeason: preferences.ValueType = pref.getSync(FQ_SETTINGS_KEY_VIDEO_CROSS_SEASON, false);
      if (typeof rawCrossSeason === 'boolean') {
        FqAppSettingsStore.videoCrossSeasonNext = rawCrossSeason;
      }
      const rawGestureGuide: preferences.ValueType =
        pref.getSync(FQ_SETTINGS_KEY_VIDEO_GESTURE_GUIDE, false);
      if (typeof rawGestureGuide === 'boolean') {
        FqAppSettingsStore.videoGestureGuideShown = rawGestureGuide;
      }
      const rawFullGestureGuide: preferences.ValueType =
        pref.getSync(FQ_SETTINGS_KEY_VIDEO_FULL_GESTURE_GUIDE, false);
      if (typeof rawFullGestureGuide === 'boolean') {
        FqAppSettingsStore.videoFullscreenGestureGuideShown = rawFullGestureGuide;
      }
      const rawLongPressSpeed: preferences.ValueType =
        pref.getSync(FQ_SETTINGS_KEY_VIDEO_LONG_PRESS_SPEED, FQ_VIDEO_LONG_PRESS_SPEED_DEFAULT);
      if (typeof rawLongPressSpeed === 'number' && Number.isFinite(rawLongPressSpeed)
        && rawLongPressSpeed >= FQ_VIDEO_LONG_PRESS_SPEED_MIN
        && rawLongPressSpeed <= FQ_VIDEO_LONG_PRESS_SPEED_MAX) {
        FqAppSettingsStore.videoLongPressBoostSpeed = rawLongPressSpeed;
      }
      const rawPersonalRec: preferences.ValueType = pref.getSync(FQ_SETTINGS_KEY_PERSONAL_RECOMMEND, false);
      if (typeof rawPersonalRec === 'boolean') {
        FqAppSettingsStore.personalRecommend = rawPersonalRec;
      }
      const rawPersonalRecAccount: preferences.ValueType =
        pref.getSync(FQ_SETTINGS_KEY_PERSONAL_REC_ACCOUNT, 'auto');
      if (typeof rawPersonalRecAccount === 'string'
        && FQ_PERSONAL_REC_ACCOUNT_WHITELIST.indexOf(rawPersonalRecAccount) >= 0) {
        FqAppSettingsStore.personalRecommendAccount = rawPersonalRecAccount;
      }
      const rawAddShelfPickGroup: preferences.ValueType =
        pref.getSync(FQ_SETTINGS_KEY_ADD_SHELF_PICK_GROUP, false);
      if (typeof rawAddShelfPickGroup === 'boolean') {
        FqAppSettingsStore.addShelfPickGroup = rawAddShelfPickGroup;
      }
      const rawListenControlStyle: preferences.ValueType =
        pref.getSync(FQ_SETTINGS_KEY_LISTEN_CONTROL_STYLE, 'ball');
      if (typeof rawListenControlStyle === 'string'
        && FQ_LISTEN_CONTROL_STYLE_WHITELIST.indexOf(rawListenControlStyle) >= 0) {
        FqAppSettingsStore.listenControlStyle = rawListenControlStyle;
      }
      const rawSleepMode: preferences.ValueType =
        pref.getSync(FQ_SETTINGS_KEY_SLEEP_TIMER_MODE, FQ_SLEEP_MODE_OFF);
      if (typeof rawSleepMode === 'number' && FQ_SLEEP_MODE_WHITELIST.indexOf(Math.round(rawSleepMode)) >= 0) {
        FqAppSettingsStore.sleepTimerMode = Math.round(rawSleepMode);
      }
      const rawSleepType: preferences.ValueType = pref.getSync(FQ_SETTINGS_KEY_SLEEP_TIMER_TYPE,
        FQ_SLEEP_TYPE_NONE);
      if (typeof rawSleepType === 'number' && FQ_SLEEP_TYPE_WHITELIST.indexOf(Math.round(rawSleepType)) >= 0) {
        FqAppSettingsStore.sleepTimerType = Math.round(rawSleepType);
      }
      const rawSleepMinutes: preferences.ValueType = pref.getSync(FQ_SETTINGS_KEY_SLEEP_TIMER_MINUTES, 0);
      if (typeof rawSleepMinutes === 'number' && rawSleepMinutes >= 0
        && rawSleepMinutes <= FQ_SLEEP_MINUTES_MAX) {
        FqAppSettingsStore.sleepTimerMinutes = Math.round(rawSleepMinutes);
      }
      const rawSleepDeadline: preferences.ValueType = pref.getSync(FQ_SETTINGS_KEY_SLEEP_TIMER_DEADLINE, 0);
      if (typeof rawSleepDeadline === 'number' && Number.isFinite(rawSleepDeadline)
        && rawSleepDeadline >= 0) {
        FqAppSettingsStore.sleepTimerDeadline = rawSleepDeadline;
      }
      const rawSleepChapters: preferences.ValueType = pref.getSync(FQ_SETTINGS_KEY_SLEEP_TIMER_CHAPTERS, 0);
      if (typeof rawSleepChapters === 'number' && rawSleepChapters >= 0
        && rawSleepChapters <= FQ_SLEEP_CHAPTERS_MAX) {
        FqAppSettingsStore.sleepTimerChapters = Math.round(rawSleepChapters);
      }
    } catch (error) {
      // 损坏数据按默认值处理
    }
    FqAppSettingsStore.applyTheme();
    FqAppSettingsStore.applyThemeColor();
    appState.directReadMode = FqAppSettingsStore.directReadMode;
    appState.smartReachEnabled = FqAppSettingsStore.smartReach;
    appState.homeStyle = FqAppSettingsStore.homeStyle;
    appState.mineSettingsStyle = FqAppSettingsStore.mineSettingsStyle;
    appState.dramaPageEnabled = FqAppSettingsStore.dramaPageEnabled;
    appState.tabBarFollowScroll = FqAppSettingsStore.tabBarFollowScroll;
    appState.legadoExploreTabEnabled = FqAppSettingsStore.legadoExploreTabEnabled;
    appState.personalRecommend = FqAppSettingsStore.personalRecommend;
    appState.personalRecommendAccount = FqAppSettingsStore.personalRecommendAccount;
  }

  /** 当前深色模式档位（0 跟随系统 / 1 浅色 / 2 深色）。 */
  public static getThemeMode(): number {
    return FqAppSettingsStore.themeMode;
  }

  /** 切换深色模式：持久化 + ApplicationContext.setColorMode 即时应用。 */
  public static setThemeMode(mode: number): void {
    FqAppSettingsStore.themeMode = mode;
    FqAppSettingsStore.applyTheme();
    const pref: preferences.Preferences | null = FqAppSettingsStore.pref;
    if (pref === null) {
      return;
    }
    try {
      pref.putSync(FQ_SETTINGS_KEY_THEME, mode);
      pref.flush().catch((_error: BusinessError): void => {
        // 落盘失败不阻断
      });
    } catch (error) {
      // 忽略写入失败
    }
  }

  /** 当前主题色 key（'' = 跟随系统强调色；'custom' = 自定义颜色）。 */
  public static getThemeColor(): string {
    return FqAppSettingsStore.themeColor;
  }

  /** 当前自定义主题色 hex（themeColor='custom' 时作为 accentColor）。 */
  public static getThemeCustomColor(): string {
    return FqAppSettingsStore.themeCustomColor;
  }

  /** 设置自定义主题色：持久化；若当前主题色即 custom 则 accentColor 即时刷新。 */
  public static setThemeCustomColor(hex: string): void {
    FqAppSettingsStore.themeCustomColor = hex;
    if (FqAppSettingsStore.themeColor === 'custom') {
      FqAppSettingsStore.applyThemeColor();
    }
    const pref: preferences.Preferences | null = FqAppSettingsStore.pref;
    if (pref === null) {
      return;
    }
    try {
      pref.putSync(FQ_SETTINGS_KEY_THEME_CUSTOM_COLOR, hex);
      pref.flush().catch((_error: BusinessError): void => {
        // 落盘失败不阻断
      });
    } catch (error) {
      // 忽略写入失败
    }
  }

  /** 切换主题色：持久化 + appState.accentColor 即时刷新（全局高亮色联动）。 */
  public static setThemeColor(key: string): void {
    FqAppSettingsStore.themeColor = key;
    FqAppSettingsStore.applyThemeColor();
    const pref: preferences.Preferences | null = FqAppSettingsStore.pref;
    if (pref === null) {
      return;
    }
    try {
      pref.putSync(FQ_SETTINGS_KEY_THEME_COLOR, key);
      pref.flush().catch((_error: BusinessError): void => {
        // 落盘失败不阻断
      });
    } catch (error) {
      // 忽略写入失败
    }
  }

  /** 主题色写入全局状态（init 恢复与 setThemeColor 共用；custom 走自定义 hex）。 */
  private static applyThemeColor(): void {
    appState.themeColorKey = FqAppSettingsStore.themeColor;
    if (FqAppSettingsStore.themeColor === 'custom') {
      appState.accentColor = FqAppSettingsStore.themeCustomColor;
    } else {
      appState.accentColor = fqThemeColorOf(FqAppSettingsStore.themeColor);
    }
  }

  /** 后台播放开关（听书/看视频：开=支持后台播放，关=无法后台播放）。 */
  public static isBackgroundAudio(): boolean {
    return FqAppSettingsStore.backgroundAudio;
  }

  public static setBackgroundAudio(enabled: boolean): void {
    FqAppSettingsStore.backgroundAudio = enabled;
    const pref: preferences.Preferences | null = FqAppSettingsStore.pref;
    if (pref === null) {
      return;
    }
    try {
      pref.putSync(FQ_SETTINGS_KEY_BG_AUDIO, enabled);
      pref.flush().catch((_error: BusinessError): void => {
        // 落盘失败不阻断
      });
    } catch (error) {
      // 忽略写入失败
    }
  }

  /** 画中画开关（开=视频退后台自动小窗续播；需系统设置「智慧多窗→自动启动画中画」开启）。 */
  public static isPipVideoEnabled(): boolean {
    return FqAppSettingsStore.pipVideo;
  }

  public static setPipVideoEnabled(enabled: boolean): void {
    FqAppSettingsStore.pipVideo = enabled;
    const pref: preferences.Preferences | null = FqAppSettingsStore.pref;
    if (pref === null) {
      return;
    }
    try {
      pref.putSync(FQ_SETTINGS_KEY_PIP_VIDEO, enabled);
      pref.flush().catch((_error: BusinessError): void => {
        // 落盘失败不阻断
      });
    } catch (error) {
      // 忽略写入失败
    }
  }

  /** 点击书籍直接进入阅读档位（0 关闭 / 1 仅书架 / 2 全局生效）。 */
  public static getDirectReadMode(): number {
    return FqAppSettingsStore.directReadMode;
  }

  /** 设置点击书籍直接进入阅读档位（范围外静默忽略；appState.directReadMode 即时联动跳转分流）。 */
  public static setDirectReadMode(mode: number): void {
    if (!Number.isFinite(mode) || Math.round(mode) < FQ_DIRECT_READ_OFF
      || Math.round(mode) > FQ_DIRECT_READ_GLOBAL) {
      return;
    }
    FqAppSettingsStore.directReadMode = Math.round(mode);
    appState.directReadMode = FqAppSettingsStore.directReadMode;
    const pref: preferences.Preferences | null = FqAppSettingsStore.pref;
    if (pref === null) {
      return;
    }
    try {
      pref.putSync(FQ_SETTINGS_KEY_DIRECT_READ, FqAppSettingsStore.directReadMode);
      pref.flush().catch((_error: BusinessError): void => {
        // 落盘失败不阻断
      });
    } catch (error) {
      // 忽略写入失败
    }
  }

  /** 智感握姿开关（开=识别握持手，播控球与底部标签栏随握持侧适配）。 */
  public static isSmartReachEnabled(): boolean {
    return FqAppSettingsStore.smartReach;
  }

  /** 章节自动缓存大小上限（MB；仅约束阅读自动缓存，整本下载不受限）。 */
  public static getChapterCacheLimitMb(): number {
    return FqAppSettingsStore.chapterCacheLimitMb;
  }

  /** 设置章节自动缓存大小上限（MB，范围外静默忽略；页面负责随后触发预算收敛）。 */
  public static setChapterCacheLimitMb(limitMb: number): void {
    if (!Number.isFinite(limitMb) || limitMb < FQ_CHAPTER_CACHE_LIMIT_MIN_MB
      || limitMb > FQ_CHAPTER_CACHE_LIMIT_MAX_MB) {
      return;
    }
    FqAppSettingsStore.chapterCacheLimitMb = Math.round(limitMb);
    const pref: preferences.Preferences | null = FqAppSettingsStore.pref;
    if (pref === null) {
      return;
    }
    try {
      pref.putSync(FQ_SETTINGS_KEY_CHAPTER_CACHE_LIMIT, FqAppSettingsStore.chapterCacheLimitMb);
      pref.flush().catch((_error: BusinessError): void => {
        // 落盘失败不阻断
      });
    } catch (error) {
      // 忽略写入失败
    }
  }

  public static setSmartReachEnabled(enabled: boolean): void {
    FqAppSettingsStore.smartReach = enabled;
    const pref: preferences.Preferences | null = FqAppSettingsStore.pref;
    if (pref === null) {
      return;
    }
    try {
      pref.putSync(FQ_SETTINGS_KEY_SMART_REACH, enabled);
      pref.flush().catch((_error: BusinessError): void => {
        // 落盘失败不阻断
      });
    } catch (error) {
      // 忽略写入失败
    }
  }

  /** 更新包代理下载开关（仅用于下载更新软件包：开=代理，关=直连）。 */
  public static isUpdateProxyDownload(): boolean {
    return FqAppSettingsStore.updateProxyDownload;
  }

  public static setUpdateProxyDownload(enabled: boolean): void {
    FqAppSettingsStore.updateProxyDownload = enabled;
    const pref: preferences.Preferences | null = FqAppSettingsStore.pref;
    if (pref === null) {
      return;
    }
    try {
      pref.putSync(FQ_SETTINGS_KEY_UPDATE_PROXY, enabled);
      pref.flush().catch((_error: BusinessError): void => {
        // 落盘失败不阻断
      });
    } catch (error) {
      // 忽略写入失败
    }
  }

  /** 更新日志已展示到的版本号（空 = 尚未记录，首次安装）。 */
  public static getChangelogShownVersion(): string {
    return FqAppSettingsStore.changelogShownVersion;
  }

  public static setChangelogShownVersion(version: string): void {
    FqAppSettingsStore.changelogShownVersion = version;
    const pref: preferences.Preferences | null = FqAppSettingsStore.pref;
    if (pref === null) {
      return;
    }
    try {
      pref.putSync(FQ_SETTINGS_KEY_CHANGELOG_SHOWN, version);
      pref.flush().catch((_error: BusinessError): void => {
        // 落盘失败不阻断
      });
    } catch (error) {
      // 忽略写入失败
    }
  }

  /** 免责声明是否已同意（false = 首次安装未同意，Index 冷启动据此弹免责声明）。 */
  public static isDisclaimerAccepted(): boolean {
    return FqAppSettingsStore.disclaimerAccepted;
  }

  /** 标记免责声明已同意（首启同意后写入，之后冷启动不再弹）。 */
  public static setDisclaimerAccepted(accepted: boolean): void {
    FqAppSettingsStore.disclaimerAccepted = accepted;
    const pref: preferences.Preferences | null = FqAppSettingsStore.pref;
    if (pref === null) {
      return;
    }
    try {
      pref.putSync(FQ_SETTINGS_KEY_DISCLAIMER_ACCEPTED, accepted);
      pref.flush().catch((_error: BusinessError): void => {
        // 落盘失败不阻断
      });
    } catch (error) {
      // 忽略写入失败
    }
  }

  /** 书源管理页说明弹窗是否已展示（false = 首次进入未展示）。 */
  public static isLegadoSourcesIntroShown(): boolean {
    return FqAppSettingsStore.legadoSourcesIntroShown;
  }

  /** 标记书源管理页说明弹窗已展示（首进弹出后写入，之后进入不再弹）。 */
  public static setLegadoSourcesIntroShown(shown: boolean): void {
    FqAppSettingsStore.legadoSourcesIntroShown = shown;
    const pref: preferences.Preferences | null = FqAppSettingsStore.pref;
    if (pref === null) {
      return;
    }
    try {
      pref.putSync(FQ_SETTINGS_KEY_LEGADO_SOURCES_INTRO, shown);
      pref.flush().catch((_error: BusinessError): void => {
        // 落盘失败不阻断
      });
    } catch (error) {
      // 忽略写入失败
    }
  }

  /** 启动默认展示页（主 Tab 下标 0-4 = 首页/短剧/书架/我的/设置；Index 冷启动初始化 Tab 用）。 */
  public static getStartupTabIndex(): number {
    return FqAppSettingsStore.startupTabIndex;
  }

  /** 设置启动默认展示页（范围外静默忽略）。 */
  public static setStartupTabIndex(index: number): void {
    if (!Number.isFinite(index) || index < 0 || index > FQ_STARTUP_TAB_MAX_INDEX) {
      return;
    }
    FqAppSettingsStore.startupTabIndex = Math.round(index);
    const pref: preferences.Preferences | null = FqAppSettingsStore.pref;
    if (pref === null) {
      return;
    }
    try {
      pref.putSync(FQ_SETTINGS_KEY_STARTUP_TAB, FqAppSettingsStore.startupTabIndex);
      pref.flush().catch((_error: BusinessError): void => {
        // 落盘失败不阻断
      });
    } catch (error) {
      // 忽略写入失败
    }
  }

  /** 首页样式（0 今日焦点 / 1 排行榜 / 2 两者共存；首页顶部内容据此切换）。 */
  public static getHomeStyle(): number {
    return FqAppSettingsStore.homeStyle;
  }

  /** 设置首页样式（范围外静默忽略；appState.homeStyle 即时联动刷新首页）。 */
  public static setHomeStyle(style: number): void {
    if (!Number.isFinite(style) || style < FQ_HOME_STYLE_SPOTLIGHT
      || style > FQ_HOME_STYLE_MAX) {
      return;
    }
    FqAppSettingsStore.homeStyle = Math.round(style);
    appState.homeStyle = FqAppSettingsStore.homeStyle;
    const pref: preferences.Preferences | null = FqAppSettingsStore.pref;
    if (pref === null) {
      return;
    }
    try {
      pref.putSync(FQ_SETTINGS_KEY_HOME_STYLE, FqAppSettingsStore.homeStyle);
      pref.flush().catch((_error: BusinessError): void => {
        // 落盘失败不阻断
      });
    } catch (error) {
      // 忽略写入失败
    }
  }

  /** 我的、设置页面显示样式（0 我的含设置入口 / 1 设置含我的入口 / 2 单独显示）。 */
  public static getMineSettingsStyle(): number {
    return FqAppSettingsStore.mineSettingsStyle;
  }

  /** 设置我的、设置页面显示样式（范围外静默忽略；appState.mineSettingsStyle 即时联动主 Tab）。 */
  public static setMineSettingsStyle(style: number): void {
    if (!Number.isFinite(style) || style < FQ_MINE_STYLE_MINE_WITH_SETTINGS
      || style > FQ_MINE_STYLE_MAX) {
      return;
    }
    FqAppSettingsStore.mineSettingsStyle = Math.round(style);
    appState.mineSettingsStyle = FqAppSettingsStore.mineSettingsStyle;
    const pref: preferences.Preferences | null = FqAppSettingsStore.pref;
    if (pref === null) {
      return;
    }
    try {
      pref.putSync(FQ_SETTINGS_KEY_MINE_SETTINGS_STYLE, FqAppSettingsStore.mineSettingsStyle);
      pref.flush().catch((_error: BusinessError): void => {
        // 落盘失败不阻断
      });
    } catch (error) {
      // 忽略写入失败
    }
  }

  /** 启用短剧页开关（关=底部隐藏短剧页签，开=恢复显示）。 */
  public static getDramaPageEnabled(): boolean {
    return FqAppSettingsStore.dramaPageEnabled;
  }

  /** 设置启用短剧页开关（appState.dramaPageEnabled 即时联动主 Tab 可见列表）。 */
  public static setDramaPageEnabled(enabled: boolean): void {
    FqAppSettingsStore.dramaPageEnabled = enabled;
    appState.dramaPageEnabled = enabled;
    const pref: preferences.Preferences | null = FqAppSettingsStore.pref;
    if (pref === null) {
      return;
    }
    try {
      pref.putSync(FQ_SETTINGS_KEY_DRAMA_PAGE_ENABLED, enabled);
      pref.flush().catch((_error: BusinessError): void => {
        // 落盘失败不阻断
      });
    } catch (error) {
      // 忽略写入失败
    }
  }

  /** 悬浮底栏是否跟随滑动显隐（开=跟随滑动收起/展开，关=恒显）。 */
  public static isTabBarFollowScrollEnabled(): boolean {
    return FqAppSettingsStore.tabBarFollowScroll;
  }

  /** 设置悬浮底栏是否跟随滑动显隐（appState.tabBarFollowScroll 即时联动）。 */
  public static setTabBarFollowScrollEnabled(enabled: boolean): void {
    FqAppSettingsStore.tabBarFollowScroll = enabled;
    appState.tabBarFollowScroll = enabled;
    const pref: preferences.Preferences | null = FqAppSettingsStore.pref;
    if (pref === null) {
      return;
    }
    try {
      pref.putSync(FQ_SETTINGS_KEY_TAB_BAR_FOLLOW_SCROLL, enabled);
      pref.flush().catch((_error: BusinessError): void => {
        // 落盘失败不阻断
      });
    } catch (error) {
      // 忽略写入失败
    }
  }

  /** 开启书源发现页签开关（开=底部新增「发现」页签，关=隐藏）。 */
  public static getLegadoExploreTabEnabled(): boolean {
    return FqAppSettingsStore.legadoExploreTabEnabled;
  }

  /** 设置书源发现页签开关（appState.legadoExploreTabEnabled 即时联动主 Tab 可见列表）。 */
  public static setLegadoExploreTabEnabled(enabled: boolean): void {
    FqAppSettingsStore.legadoExploreTabEnabled = enabled;
    appState.legadoExploreTabEnabled = enabled;
    const pref: preferences.Preferences | null = FqAppSettingsStore.pref;
    if (pref === null) {
      return;
    }
    try {
      pref.putSync(FQ_SETTINGS_KEY_LEGADO_EXPLORE_TAB, enabled);
      pref.flush().catch((_error: BusinessError): void => {
        // 落盘失败不阻断
      });
    } catch (error) {
      // 忽略写入失败
    }
  }

  /** 离线朗读音色（textToSpeech person）。 */
  public static getTtsPerson(): number {
    return FqAppSettingsStore.ttsPerson;
  }

  public static setTtsPerson(person: number): void {
    FqAppSettingsStore.ttsPerson = person;
    const pref: preferences.Preferences | null = FqAppSettingsStore.pref;
    if (pref === null) {
      return;
    }
    try {
      pref.putSync(FQ_SETTINGS_KEY_TTS_PERSON, person);
      pref.flush().catch((_error: BusinessError): void => {
        // 落盘失败不阻断
      });
    } catch (error) {
      // 忽略写入失败
    }
  }

  /** 离线朗读语速（0.5 ~ 2）。 */
  public static getTtsRate(): number {
    return FqAppSettingsStore.ttsRate;
  }

  public static setTtsRate(rate: number): void {
    FqAppSettingsStore.ttsRate = rate;
    const pref: preferences.Preferences | null = FqAppSettingsStore.pref;
    if (pref === null) {
      return;
    }
    try {
      pref.putSync(FQ_SETTINGS_KEY_TTS_RATE, rate);
      pref.flush().catch((_error: BusinessError): void => {
        // 落盘失败不阻断
      });
    } catch (error) {
      // 忽略写入失败
    }
  }

  /** 离线朗读引擎 id（'system' | httpTTS 引擎 id）。 */
  public static getTtsEngineId(): string {
    return FqAppSettingsStore.ttsEngineId;
  }

  public static setTtsEngineId(engineId: string): void {
    FqAppSettingsStore.ttsEngineId = engineId;
    const pref: preferences.Preferences | null = FqAppSettingsStore.pref;
    if (pref === null) {
      return;
    }
    try {
      pref.putSync(FQ_SETTINGS_KEY_TTS_ENGINE, engineId);
      pref.flush().catch((_error: BusinessError): void => {
        // 落盘失败不阻断
      });
    } catch (error) {
      // 忽略写入失败
    }
  }

  /** 分角色朗读方案 id（'' = 关闭）。 */
  public static getTtsCastId(): string {
    return FqAppSettingsStore.ttsCastId;
  }

  public static setTtsCastId(castId: string): void {
    FqAppSettingsStore.ttsCastId = castId;
    // 选中方案切换计入分角色版本：驱动 TTS 引擎页入口行等跨页刷新
    fqStoreBus.voiceCastVersion++;
    const pref: preferences.Preferences | null = FqAppSettingsStore.pref;
    if (pref === null) {
      return;
    }
    try {
      pref.putSync(FQ_SETTINGS_KEY_TTS_CAST, castId);
      pref.flush().catch((_error: BusinessError): void => {
        // 落盘失败不阻断
      });
    } catch (error) {
      // 忽略写入失败
    }
  }

  /** 局域网共享开关（对齐 fqapp LanSharePreferences：默认关，开=本地接口对局域网开放）。 */
  public static isLanShareEnabled(): boolean {
    return FqAppSettingsStore.apiLanShare;
  }

  /** 剧集边看边往后缓存集数（0 = 不自动缓存；对齐 fqapp DramaCachePreferences.ahead）。 */
  public static getDramaAutoCacheAhead(): number {
    return FqAppSettingsStore.dramaAutoCacheAhead;
  }

  /** 设置边看边往后缓存集数（范围外静默忽略）。 */
  public static setDramaAutoCacheAhead(ahead: number): void {
    if (!Number.isFinite(ahead) || ahead < 0 || ahead > FQ_DRAMA_AUTO_CACHE_AHEAD_MAX) {
      return;
    }
    FqAppSettingsStore.dramaAutoCacheAhead = Math.round(ahead);
    const pref: preferences.Preferences | null = FqAppSettingsStore.pref;
    if (pref === null) {
      return;
    }
    try {
      pref.putSync(FQ_SETTINGS_KEY_DRAMA_AUTO_AHEAD, FqAppSettingsStore.dramaAutoCacheAhead);
      pref.flush().catch((_error: BusinessError): void => {
        // 落盘失败不阻断
      });
    } catch (error) {
      // 忽略写入失败
    }
  }

  /** 剧集自动缓存仅 Wi-Fi（默认开；测不出网络形态按不满足处理）。 */
  public static isDramaAutoCacheWifiOnly(): boolean {
    return FqAppSettingsStore.dramaAutoCacheWifiOnly;
  }

  public static setDramaAutoCacheWifiOnly(wifiOnly: boolean): void {
    FqAppSettingsStore.dramaAutoCacheWifiOnly = wifiOnly;
    const pref: preferences.Preferences | null = FqAppSettingsStore.pref;
    if (pref === null) {
      return;
    }
    try {
      pref.putSync(FQ_SETTINGS_KEY_DRAMA_AUTO_WIFI, wifiOnly);
      pref.flush().catch((_error: BusinessError): void => {
        // 落盘失败不阻断
      });
    } catch (error) {
      // 忽略写入失败
    }
  }

  /** 弹幕不透明度（%，20-100）。 */
  public static getDanmakuAlphaPercent(): number {
    return FqAppSettingsStore.danmakuAlphaPercent;
  }

  public static setDanmakuAlphaPercent(percent: number): void {
    if (!Number.isFinite(percent)) {
      return;
    }
    FqAppSettingsStore.danmakuAlphaPercent =
      Math.round(Math.min(FQ_DANMAKU_ALPHA_MAX_PERCENT, Math.max(FQ_DANMAKU_ALPHA_MIN_PERCENT, percent)));
    FqAppSettingsStore.putDanmaku(FQ_SETTINGS_KEY_DANMAKU_ALPHA, FqAppSettingsStore.danmakuAlphaPercent);
  }

  /** 弹幕速度档位（1-5；倍率见 FQ_DANMAKU_SPEED_MULTIPLIERS）。 */
  public static getDanmakuSpeedTier(): number {
    return FqAppSettingsStore.danmakuSpeedTier;
  }

  public static setDanmakuSpeedTier(tier: number): void {
    FqAppSettingsStore.danmakuSpeedTier = FqAppSettingsStore.clampDanmakuTier(tier, 5, 3);
    FqAppSettingsStore.putDanmaku(FQ_SETTINGS_KEY_DANMAKU_SPEED, FqAppSettingsStore.danmakuSpeedTier);
  }

  /** 竖屏弹幕行数（1-4）。 */
  public static getDanmakuLineCount(): number {
    return FqAppSettingsStore.danmakuLineCount;
  }

  public static setDanmakuLineCount(count: number): void {
    FqAppSettingsStore.danmakuLineCount = FqAppSettingsStore.clampDanmakuTier(count, 4, 4);
    FqAppSettingsStore.putDanmaku(FQ_SETTINGS_KEY_DANMAKU_LINE_COUNT, FqAppSettingsStore.danmakuLineCount);
  }

  /** 横屏弹幕显示区域档位（1-4；占比见 FQ_DANMAKU_LINE_SPACE_FACTORS）。 */
  public static getDanmakuLineSpaceTier(): number {
    return FqAppSettingsStore.danmakuLineSpaceTier;
  }

  public static setDanmakuLineSpaceTier(tier: number): void {
    FqAppSettingsStore.danmakuLineSpaceTier = FqAppSettingsStore.clampDanmakuTier(tier, 4, 2);
    FqAppSettingsStore.putDanmaku(FQ_SETTINGS_KEY_DANMAKU_LINE_SPACE, FqAppSettingsStore.danmakuLineSpaceTier);
  }

  /** 弹幕字号档位（1-5；字号见 FQ_DANMAKU_TEXT_SIZES）。 */
  public static getDanmakuSizeTier(): number {
    return FqAppSettingsStore.danmakuSizeTier;
  }

  public static setDanmakuSizeTier(tier: number): void {
    FqAppSettingsStore.danmakuSizeTier = FqAppSettingsStore.clampDanmakuTier(tier, 5, 3);
    FqAppSettingsStore.putDanmaku(FQ_SETTINGS_KEY_DANMAKU_SIZE, FqAppSettingsStore.danmakuSizeTier);
  }

  /** 弹幕背景透明（不画黑底气泡，只留文字与阴影）。 */
  public static isDanmakuBgTransparent(): boolean {
    return FqAppSettingsStore.danmakuBgTransparent;
  }

  public static setDanmakuBgTransparent(transparent: boolean): void {
    FqAppSettingsStore.danmakuBgTransparent = transparent;
    FqAppSettingsStore.putDanmaku(FQ_SETTINGS_KEY_DANMAKU_BG_TRANSPARENT, transparent);
  }

  /** 视频解码方式（true 硬解 ohcodec / false 软解 FFmpeg）。 */
  public static isVideoHwdec(): boolean {
    return FqAppSettingsStore.videoHwdec;
  }

  public static setVideoHwdec(enabled: boolean): void {
    FqAppSettingsStore.videoHwdec = enabled;
    const pref: preferences.Preferences | null = FqAppSettingsStore.pref;
    if (pref === null) {
      return;
    }
    try {
      pref.putSync(FQ_SETTINGS_KEY_VIDEO_HWDEC, enabled);
      pref.flush().catch((_error: BusinessError): void => {
        // 落盘失败不阻断
      });
    } catch (error) {
      // 忽略写入失败
    }
  }

  /** 视频清晰度偏好档名（'' = 跟随默认最高可用档；跨进页记忆）。 */
  public static getVideoQualityPref(): string {
    return FqAppSettingsStore.videoQualityPref;
  }

  public static setVideoQualityPref(quality: string): void {
    // 白名单外值一律回退 ''（跟随默认），与备份 decode 校验口径一致。
    FqAppSettingsStore.videoQualityPref =
      FQ_VIDEO_QUALITY_PREF_WHITELIST.indexOf(quality) >= 0 ? quality : '';
    const pref: preferences.Preferences | null = FqAppSettingsStore.pref;
    if (pref === null) {
      return;
    }
    try {
      pref.putSync(FQ_SETTINGS_KEY_VIDEO_QUALITY_PREF, FqAppSettingsStore.videoQualityPref);
      pref.flush().catch((_error: BusinessError): void => {
        // 落盘失败不阻断
      });
    } catch (error) {
      // 忽略写入失败
    }
  }

  /** 仅番茄源播放（false = 智能红果优先自动回退；true = 短剧/漫剧播放全程番茄链路）。 */
  public static getVideoFanqieOnly(): boolean {
    return FqAppSettingsStore.videoFanqieOnly;
  }

  public static setVideoFanqieOnly(enabled: boolean): void {
    FqAppSettingsStore.videoFanqieOnly = enabled;
    const pref: preferences.Preferences | null = FqAppSettingsStore.pref;
    if (pref === null) {
      return;
    }
    try {
      pref.putSync(FQ_SETTINGS_KEY_VIDEO_FANQIE_ONLY, enabled);
      pref.flush().catch((_error: BusinessError): void => {
        // 落盘失败不阻断
      });
    } catch (error) {
      // 忽略写入失败
    }
  }

  /** hg源签名方式（false = 默认签名：三门直连 SDK 兜底；true = 特殊签名：SDK 优先回退三门）。 */
  public static isVideoHgSignSdk(): boolean {
    return FqAppSettingsStore.videoHgSignSdk;
  }

  public static setVideoHgSignSdk(enabled: boolean): void {
    FqAppSettingsStore.videoHgSignSdk = enabled;
    const pref: preferences.Preferences | null = FqAppSettingsStore.pref;
    if (pref === null) {
      return;
    }
    try {
      pref.putSync(FQ_SETTINGS_KEY_VIDEO_HG_SIGN_SDK, enabled);
      pref.flush().catch((_error: BusinessError): void => {
        // 落盘失败不阻断
      });
    } catch (error) {
      // 忽略写入失败
    }
  }

  /** 弹幕开关（fqapp key_enable_danmaku_by_user；播放设置切换即写入，跨进页沿用）。 */
  public static isVideoDanmakuOn(): boolean {
    return FqAppSettingsStore.videoDanmakuOn;
  }

  public static setVideoDanmakuOn(on: boolean): void {
    FqAppSettingsStore.videoDanmakuOn = on;
    const pref: preferences.Preferences | null = FqAppSettingsStore.pref;
    if (pref === null) {
      return;
    }
    try {
      pref.putSync(FQ_SETTINGS_KEY_VIDEO_DANMAKU_ON, on);
      pref.flush().catch((_error: BusinessError): void => {
        // 落盘失败不阻断
      });
    } catch (error) {
      // 忽略写入失败
    }
  }

  /** 视频倍速（fqapp player_playback_rate；范围外静默忽略）。 */
  public static getVideoPlaybackRate(): number {
    return FqAppSettingsStore.videoPlaybackRate;
  }

  public static setVideoPlaybackRate(rate: number): void {
    if (!Number.isFinite(rate) || rate < FQ_VIDEO_PLAYBACK_RATE_MIN
      || rate > FQ_VIDEO_PLAYBACK_RATE_MAX) {
      return;
    }
    FqAppSettingsStore.videoPlaybackRate = rate;
    const pref: preferences.Preferences | null = FqAppSettingsStore.pref;
    if (pref === null) {
      return;
    }
    try {
      pref.putSync(FQ_SETTINGS_KEY_VIDEO_PLAYBACK_RATE, rate);
      pref.flush().catch((_error: BusinessError): void => {
        // 落盘失败不阻断
      });
    } catch (error) {
      // 忽略写入失败
    }
  }

  /** 画面铺满（全屏底部「铺满」菜单切换：开 = cover 撑满裁溢出不变形，关 = 原始比例留黑边）。 */
  public static isVideoFillScreen(): boolean {
    return FqAppSettingsStore.videoFillScreen;
  }

  public static setVideoFillScreen(fill: boolean): void {
    FqAppSettingsStore.videoFillScreen = fill;
    const pref: preferences.Preferences | null = FqAppSettingsStore.pref;
    if (pref === null) {
      return;
    }
    try {
      pref.putSync(FQ_SETTINGS_KEY_VIDEO_FILL_SCREEN, fill);
      pref.flush().catch((_error: BusinessError): void => {
        // 落盘失败不阻断
      });
    } catch (error) {
      // 忽略写入失败
    }
  }

  /** 跨季续播（开 = 本季最后一集播完自动接播同系列下一季；关 = 末集播完即停）。 */
  public static isVideoCrossSeasonNext(): boolean {
    return FqAppSettingsStore.videoCrossSeasonNext;
  }

  public static setVideoCrossSeasonNext(enabled: boolean): void {
    FqAppSettingsStore.videoCrossSeasonNext = enabled;
    const pref: preferences.Preferences | null = FqAppSettingsStore.pref;
    if (pref === null) {
      return;
    }
    try {
      pref.putSync(FQ_SETTINGS_KEY_VIDEO_CROSS_SEASON, enabled);
      pref.flush().catch((_error: BusinessError): void => {
        // 落盘失败不阻断
      });
    } catch (error) {
      // 忽略写入失败
    }
  }

  /** 视频手势操作说明是否已展示（false = 首次看视频自动弹一次）。 */
  public static isVideoGestureGuideShown(): boolean {
    return FqAppSettingsStore.videoGestureGuideShown;
  }

  /** 标记视频手势操作说明已展示（首次弹出后写入，之后不再自动弹）。 */
  public static setVideoGestureGuideShown(shown: boolean): void {
    FqAppSettingsStore.videoGestureGuideShown = shown;
    const pref: preferences.Preferences | null = FqAppSettingsStore.pref;
    if (pref === null) {
      return;
    }
    try {
      pref.putSync(FQ_SETTINGS_KEY_VIDEO_GESTURE_GUIDE, shown);
      pref.flush().catch((_error: BusinessError): void => {
        // 落盘失败不阻断
      });
    } catch (error) {
      // 忽略写入失败
    }
  }

  /** 右侧屏幕长按加速倍数（默认 2 倍速）。 */
  public static getVideoLongPressBoostSpeed(): number {
    return FqAppSettingsStore.videoLongPressBoostSpeed;
  }

  /** 设置右侧屏幕长按加速倍数（范围外静默忽略）。 */
  public static setVideoLongPressBoostSpeed(speed: number): void {
    if (!Number.isFinite(speed) || speed < FQ_VIDEO_LONG_PRESS_SPEED_MIN
      || speed > FQ_VIDEO_LONG_PRESS_SPEED_MAX) {
      return;
    }
    FqAppSettingsStore.videoLongPressBoostSpeed = speed;
    const pref: preferences.Preferences | null = FqAppSettingsStore.pref;
    if (pref === null) {
      return;
    }
    try {
      pref.putSync(FQ_SETTINGS_KEY_VIDEO_LONG_PRESS_SPEED, speed);
      pref.flush().catch((_error: BusinessError): void => {
        // 落盘失败不阻断
      });
    } catch (error) {
      // 忽略写入失败
    }
  }

  /** 全屏手势操作说明是否已展示（false = 首次进入全屏自动弹一次）。 */
  public static isVideoFullscreenGestureGuideShown(): boolean {
    return FqAppSettingsStore.videoFullscreenGestureGuideShown;
  }

  /** 标记全屏手势操作说明已展示（首次全屏弹出后写入，之后不再自动弹）。 */
  public static setVideoFullscreenGestureGuideShown(shown: boolean): void {
    FqAppSettingsStore.videoFullscreenGestureGuideShown = shown;
    const pref: preferences.Preferences | null = FqAppSettingsStore.pref;
    if (pref === null) {
      return;
    }
    try {
      pref.putSync(FQ_SETTINGS_KEY_VIDEO_FULL_GESTURE_GUIDE, shown);
      pref.flush().catch((_error: BusinessError): void => {
        // 落盘失败不阻断
      });
    } catch (error) {
      // 忽略写入失败
    }
  }

  /** 听书播控样式（'ball' 播控球（默认）/ 'bottom' 阅读页底部胶囊；白名单外回退 'ball'）。 */
  public static getListenControlStyle(): string {
    return FqAppSettingsStore.listenControlStyle;
  }

  public static setListenControlStyle(style: string): void {
    if (FQ_LISTEN_CONTROL_STYLE_WHITELIST.indexOf(style) < 0) {
      return;
    }
    FqAppSettingsStore.listenControlStyle = style;
    const pref: preferences.Preferences | null = FqAppSettingsStore.pref;
    if (pref === null) {
      return;
    }
    try {
      pref.putSync(FQ_SETTINGS_KEY_LISTEN_CONTROL_STYLE, style);
      pref.flush().catch((_error: BusinessError): void => {
        // 落盘失败不阻断
      });
    } catch (error) {
      // 忽略写入失败
    }
  }

  /** 听书定时关闭生效方式（0 关闭 / 1 此次生效 / 2 全局生效）。 */
  public static getSleepTimerMode(): number {
    return FqAppSettingsStore.sleepTimerMode;
  }

  public static setSleepTimerMode(mode: number): void {
    if (FQ_SLEEP_MODE_WHITELIST.indexOf(mode) < 0) {
      return;
    }
    FqAppSettingsStore.sleepTimerMode = mode;
    FqAppSettingsStore.putSleepTimer(FQ_SETTINGS_KEY_SLEEP_TIMER_MODE, mode);
  }

  /** 全局生效定时关闭类型（0 无 / 1 分钟 / 2 播完本章 / 3 自定义章节数）。 */
  public static getSleepTimerType(): number {
    return FqAppSettingsStore.sleepTimerType;
  }

  public static getSleepTimerMinutes(): number {
    return FqAppSettingsStore.sleepTimerMinutes;
  }

  public static getSleepTimerDeadline(): number {
    return FqAppSettingsStore.sleepTimerDeadline;
  }

  public static getSleepTimerChapters(): number {
    return FqAppSettingsStore.sleepTimerChapters;
  }

  /** 写入全局生效定时参数（类型/分钟/截止时间戳/章节数；越界按 0 落盘）。 */
  public static setSleepTimerParams(type: number, minutes: number, deadline: number,
    chapters: number): void {
    const safeType: number = FQ_SLEEP_TYPE_WHITELIST.indexOf(type) >= 0 ? type : FQ_SLEEP_TYPE_NONE;
    FqAppSettingsStore.sleepTimerType = safeType;
    FqAppSettingsStore.sleepTimerMinutes = Number.isFinite(minutes) && minutes >= 0
      ? Math.min(FQ_SLEEP_MINUTES_MAX, Math.round(minutes)) : 0;
    FqAppSettingsStore.sleepTimerDeadline = Number.isFinite(deadline) && deadline >= 0
      ? deadline : 0;
    FqAppSettingsStore.sleepTimerChapters = Number.isFinite(chapters) && chapters >= 0
      ? Math.min(FQ_SLEEP_CHAPTERS_MAX, Math.round(chapters)) : 0;
    FqAppSettingsStore.putSleepTimer(FQ_SETTINGS_KEY_SLEEP_TIMER_TYPE, FqAppSettingsStore.sleepTimerType);
    FqAppSettingsStore.putSleepTimer(FQ_SETTINGS_KEY_SLEEP_TIMER_MINUTES,
      FqAppSettingsStore.sleepTimerMinutes);
    FqAppSettingsStore.putSleepTimer(FQ_SETTINGS_KEY_SLEEP_TIMER_DEADLINE,
      FqAppSettingsStore.sleepTimerDeadline);
    FqAppSettingsStore.putSleepTimer(FQ_SETTINGS_KEY_SLEEP_TIMER_CHAPTERS,
      FqAppSettingsStore.sleepTimerChapters);
  }

  /** 清空全局生效定时参数（保留生效方式本身）。 */
  public static clearSleepTimerParams(): void {
    FqAppSettingsStore.setSleepTimerParams(FQ_SLEEP_TYPE_NONE, 0, 0, 0);
  }

  private static putSleepTimer(key: string, value: preferences.ValueType): void {
    const pref: preferences.Preferences | null = FqAppSettingsStore.pref;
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

  /** 弹幕设置恢复默认（fqapp 官方五键回出厂值；本地另含背景透明开关）。 */
  public static resetDanmakuSettings(): void {
    FqAppSettingsStore.danmakuAlphaPercent = FQ_DANMAKU_ALPHA_MAX_PERCENT;
    FqAppSettingsStore.danmakuSpeedTier = 3;
    FqAppSettingsStore.danmakuLineCount = 4;
    FqAppSettingsStore.danmakuLineSpaceTier = 2;
    FqAppSettingsStore.danmakuSizeTier = 3;
    FqAppSettingsStore.danmakuBgTransparent = false;
    FqAppSettingsStore.putDanmaku(FQ_SETTINGS_KEY_DANMAKU_ALPHA, FqAppSettingsStore.danmakuAlphaPercent);
    FqAppSettingsStore.putDanmaku(FQ_SETTINGS_KEY_DANMAKU_SPEED, FqAppSettingsStore.danmakuSpeedTier);
    FqAppSettingsStore.putDanmaku(FQ_SETTINGS_KEY_DANMAKU_LINE_COUNT, FqAppSettingsStore.danmakuLineCount);
    FqAppSettingsStore.putDanmaku(FQ_SETTINGS_KEY_DANMAKU_LINE_SPACE, FqAppSettingsStore.danmakuLineSpaceTier);
    FqAppSettingsStore.putDanmaku(FQ_SETTINGS_KEY_DANMAKU_SIZE, FqAppSettingsStore.danmakuSizeTier);
    FqAppSettingsStore.putDanmaku(FQ_SETTINGS_KEY_DANMAKU_BG_TRANSPARENT,
      FqAppSettingsStore.danmakuBgTransparent);
  }

  /** 弹幕档位钳制（1..max，非法值回退 fallback）。 */
  private static clampDanmakuTier(tier: number, max: number, fallback: number): number {
    if (!Number.isFinite(tier)) {
      return fallback;
    }
    return Math.round(Math.min(max, Math.max(1, tier)));
  }

  /** 弹幕设置键落盘（失败静默）。 */
  private static putDanmaku(key: string, value: preferences.ValueType): void {
    const pref: preferences.Preferences | null = FqAppSettingsStore.pref;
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

  public static getPersonalRecommend(): boolean {
    return FqAppSettingsStore.personalRecommend;
  }

  public static setPersonalRecommend(enabled: boolean): void {
    FqAppSettingsStore.personalRecommend = enabled;
    appState.personalRecommend = enabled;
    const pref: preferences.Preferences | null = FqAppSettingsStore.pref;
    if (pref === null) {
      return;
    }
    try {
      pref.putSync(FQ_SETTINGS_KEY_PERSONAL_RECOMMEND, enabled);
      pref.flush().catch((_error: BusinessError): void => {
        // 落盘失败不阻断
      });
    } catch (error) {
      // 忽略写入失败
    }
  }

  public static getPersonalRecommendAccount(): string {
    return FqAppSettingsStore.personalRecommendAccount;
  }

  public static setPersonalRecommendAccount(account: string): void {
    if (FQ_PERSONAL_REC_ACCOUNT_WHITELIST.indexOf(account) < 0) {
      return;
    }
    FqAppSettingsStore.personalRecommendAccount = account;
    appState.personalRecommendAccount = account;
    const pref: preferences.Preferences | null = FqAppSettingsStore.pref;
    if (pref === null) {
      return;
    }
    try {
      pref.putSync(FQ_SETTINGS_KEY_PERSONAL_REC_ACCOUNT, account);
      pref.flush().catch((_error: BusinessError): void => {
        // 落盘失败不阻断
      });
    } catch (error) {
      // 忽略写入失败
    }
  }

  /** 加入书架时可选分组（开=各加入书架入口先弹分组选择弹窗；关=直接加入书架「全部」）。 */
  public static isAddShelfPickGroupEnabled(): boolean {
    return FqAppSettingsStore.addShelfPickGroup;
  }

  public static setAddShelfPickGroupEnabled(enabled: boolean): void {
    FqAppSettingsStore.addShelfPickGroup = enabled;
    const pref: preferences.Preferences | null = FqAppSettingsStore.pref;
    if (pref === null) {
      return;
    }
    try {
      pref.putSync(FQ_SETTINGS_KEY_ADD_SHELF_PICK_GROUP, enabled);
      pref.flush().catch((_error: BusinessError): void => {
        // 落盘失败不阻断
      });
    } catch (error) {
      // 忽略写入失败
    }
  }

  public static setLanShare(enabled: boolean): void {
    FqAppSettingsStore.apiLanShare = enabled;
    const pref: preferences.Preferences | null = FqAppSettingsStore.pref;
    if (pref === null) {
      return;
    }
    try {
      pref.putSync(FQ_SETTINGS_KEY_LAN_SHARE, enabled);
      pref.flush().catch((_error: BusinessError): void => {
        // 落盘失败不阻断
      });
    } catch (error) {
      // 忽略写入失败
    }
  }

  private static applyTheme(): void {
    const context: common.Context | null = FqAppSettingsStore.context;
    if (context === null) {
      return;
    }
    let mode: ConfigurationConstant.ColorMode = ConfigurationConstant.ColorMode.COLOR_MODE_NOT_SET;
    if (FqAppSettingsStore.themeMode === FQ_THEME_DARK) {
      mode = ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
    } else if (FqAppSettingsStore.themeMode === FQ_THEME_LIGHT) {
      mode = ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT;
    }
    try {
      context.getApplicationContext().setColorMode(mode);
    } catch (error) {
      // 应用失败保持当前模式
    }
  }
}
