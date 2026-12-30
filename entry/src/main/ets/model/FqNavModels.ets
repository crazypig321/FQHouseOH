/**
 * 路由名常量 + 静态跳转参数类
 * （对齐 musicfreeOH NavModels 模式：push 纯路由名，参数由来源页赋静态字段）。
 */

import { BottomBuilderParams, HdsNavigationMenuItemOptions, HdsNavigationTitle, TitleBarContentOptions } from '@kit.UIDesignKit';
import { SymbolGlyphModifier } from '@kit.ArkUI';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { NavPathUtils } from '../utils/NavPathUtils';
import { fqCancelPendingShelfRefresh, fqImmersiveExitDelayMs } from '../utils/FqImmersiveBar';
import { FqChapter } from './FqModels';
import { appState } from '../entryability/AppState';
import { FQ_DIRECT_READ_GLOBAL, FQ_DIRECT_READ_SHELF } from '../core/FqAppSettingsStore';
import { fqLegadoShelf } from '../core/FqLegadoShelf';
import { fqLegadoSources } from '../core/FqLegadoSources';
import { fqLegadoSourceKind } from './FqLegadoModels';
import { FqLegadoAudioContext, FqLegadoComicContext, FqLegadoReaderContext, FqLegadoVideoContext } from '../core/FqLegadoReader';

export const ROUTE_SEARCH: string = 'search';

/** 最近一次 HDS 标题栏菜单项 action 触发时刻（ms，fqWrapHdsMenuActions 包装时记录）。
 *  CommonNav 标题单击/双击回顶靠 onTouch 触带检测（HDS 标题栏为 native 组件无点击 API），
 *  右侧菜单按钮只避让 130vp，菜单图标更多时点菜单项会同时命中触带检测——
 *  触带检测据此时间戳让位（菜单 action 刚触发则不当作标题点击）。 */
let lastHdsMenuActionAt: number = 0;

/** HDS 标题栏菜单项 action 是否在 withinMs 内刚触发（CommonNav 触带检测让位用）。 */
export function fqHdsMenuActionRecent(withinMs: number): boolean {
  return Date.now() - lastHdsMenuActionAt < withinMs;
}

/** 统一包装标题栏菜单 action：触发时记录时刻（全部标题栏构造点经此包装；
 *  菜单 content 仅 icon/label/action 三字段，原样拷贝 + 包一层时间戳，
 *  HDS 菜单项挂载冻结对闭包 action 无影响）。 */
export function fqWrapHdsMenuActions(menus: Array<HdsNavigationMenuItemOptions>):
  Array<HdsNavigationMenuItemOptions> {
  const wrapped: Array<HdsNavigationMenuItemOptions> = [];
  for (const item of menus) {
    const src = item.content;
    if (src === undefined) {
      wrapped.push(item);
      continue;
    }
    const srcAction: (() => void) | undefined = src.action;
    wrapped.push({
      content: {
        icon: src.icon,
        label: src.label,
        action: (): void => {
          lastHdsMenuActionAt = Date.now();
          if (srcAction !== undefined) {
            srcAction();
          }
        },
      },
    });
  }
  return wrapped;
}

export const ROUTE_DETAIL: string = 'detail';
export const ROUTE_RANK: string = 'rank';
/** 作者主页。 */
export const ROUTE_AUTHOR: string = 'author';
/** 自定义阅读页（ReaderPage，自绘分页引擎版）。 */
export const ROUTE_READER2: string = 'reader2';
/** 漫画阅读页（ComicPage，整页图片 + 仿真/覆盖/上下翻页）。 */
export const ROUTE_COMIC: string = 'comic';
/** 听书页（ListenPage，应用级播放会话）。 */
export const ROUTE_LISTEN: string = 'listen';
/** 视频播放页（PlayerPage，mpv 全屏播放器）。 */
export const ROUTE_PLAYER: string = 'player';
/** 听视频页（ListenVideoPage，播放页「听视频」进入的听剧模式）。 */
export const ROUTE_LISTEN_VIDEO: string = 'listenVideo';
/** 关于我们页（我的-关于我们，占位）。 */
export const ROUTE_ABOUT: string = 'about';
/** 我的页（「设置含我的入口」样式经设置页「用户」区路由推入）。 */
export const ROUTE_PROFILE: string = 'profile';
/** 应用设置页（「我的含设置入口」样式经我的页右上角按钮/快捷入口路由推入）。 */
export const ROUTE_SETTINGS: string = 'settings';
/** 章节缓存页（我的-章节缓存，占位）。 */
export const ROUTE_CACHED_BOOKS: string = 'cachedBooks';
/** 剧集缓存页（我的-剧集缓存，占位）。 */
export const ROUTE_CACHED_DRAMAS: string = 'cachedDramas';
/** 听书缓存页（设置-听书缓存，离线音频管理）。 */
export const ROUTE_CACHED_AUDIO: string = 'cachedAudio';
/** 漫画缓存页（设置-漫画缓存，离线漫画管理）。 */
export const ROUTE_CACHED_COMICS: string = 'cachedComics';
/** 缓存与管理页（设置-数据-缓存与管理，四类离线缓存入口集中管理）。 */
export const ROUTE_CACHE_MANAGE: string = 'cacheManage';
/** 日志页（设置-服务-日志，应用/核心运行日志查看）。 */
export const ROUTE_LOGS: string = 'logs';
/** 备份与恢复页（设置-数据-备份与恢复，书架/记录跨设备迁移）。 */
export const ROUTE_BACKUP: string = 'backup';
/** WebDAV 备份与恢复页（备份与恢复-WebDAV，云端备份/恢复）。 */
export const ROUTE_WEBDAV: string = 'webdav';
/** 导入番茄书架页（备份与恢复-其他来源，网页登录采集后合并到本机）。 */
export const ROUTE_FANQIE_IMPORT: string = 'fanqieImport';
/** 导入红果云端收藏页（备份与恢复-其他来源，扫码/验证码登录读取云端收藏后合并到本机）。 */
export const ROUTE_HONGGUO_IMPORT: string = 'hongguoImport';
/** 离线朗读设置页（设置-阅读与播放-离线朗读，音色下载/语速）。 */
export const ROUTE_TTS_SETTINGS: string = 'ttsSettings';
/** TTS 引擎管理页（设置-阅读与播放-TTS 引擎，httpTTS 在线朗读引擎导入/试听/启停）。 */
export const ROUTE_TTS_ENGINES: string = 'ttsEngines';
/** 分角色朗读方案页（离线朗读-分角色朗读，角色方案/绑定引擎/AI 说话人识别）。 */
export const ROUTE_VOICE_CASTS: string = 'voiceCasts';
/** 本书角色页（听书页分角色朗读，按书自动识别的角色画像查看/编辑/应用）。 */
export const ROUTE_BOOK_ROLES: string = 'bookRoles';
/** AI 规则仓库页（分角色朗读 AI 识别规则 / AI 音色分配规则，支持导入与按书覆盖）。 */
export const ROUTE_VOICE_AI_RULES: string = 'voiceAiRules';

/** AI 规则仓库页参数（从本书角色页进入时带入当前书，可设置本书覆盖）。 */
export class VoiceAiRuleNavParams {
  static bookId: string = '';
  static bookTitle: string = '';
}

/** 本书角色页参数（听书页/详情页进入时写入，角色页消费后复位）。 */
export class BookRoleNavParams {
  static bookId: string = '';
  static bookTitle: string = '';
  /** 详情页带入的目录章节与正文加载器（无听书会话时识别/重扫用；消费后复位）。 */
  static chapters: FqChapter[] = [];
  static legadoTextCtx: FqLegadoReaderContext | null = null;
  /** 书本来源（''/'legado'/'shuqi'/'qimao'，仅诊断）。 */
  static sourceKind: string = '';
  /** 进入角色页后自动开始识别（详情页入口；已有画像时不自动跑；消费后复位）。 */
  static autoScan: boolean = false;
}
/** 端侧识别模型页（设置-阅读与播放-端侧识别模型，Qwen3-4B 模型下载/性能测试）。 */
export const ROUTE_LLM_MODEL: string = 'llmModel';
/** 本地接口页（设置-服务-本地接口，接口地址/局域网共享/可用端点，对齐 fqapp ApiServicePage）。 */
export const ROUTE_API_SERVICE: string = 'apiService';
/** DeepSeek 网页反代页（设置-服务-DeepSeek 网页反代，网页登录 + OpenAI 兼容本地接口）。 */
export const ROUTE_DEEPSEEK_PROXY: string = 'deepseekProxy';
/** 使用技巧页（设置-关于-使用技巧，常用操作图文说明）。 */
export const ROUTE_TIPS: string = 'tips';
/** Legado 书源管理页（设置-服务-Legado 书源，书源导入/启停/删除）。 */
export const ROUTE_LEGADO_SOURCES: string = 'legadoSources';

/** 发现页路由（书源管理页点击书源、「发现页签」未开启时路由直达发现页）。 */
export const ROUTE_LEGADO_EXPLORE: string = 'legadoExplore';

/** 书源登录页（长按书源「登录」：应用内 WebView 打开 loginUrl，完成抓 Cookie）。 */
export const ROUTE_LEGADO_LOGIN: string = 'legadoLogin';

/** 正文替换规则页（设置-书源；阅读页「正文替换」共用）。 */
export const ROUTE_REPLACE_RULES: string = 'replaceRules';

/** 阅读页主题管理页（设置-外观-阅读页主题；自定义主题新建/导入导出/管理）。 */
export const ROUTE_READER_THEMES: string = 'readerThemes';

/** 正文替换规则页参数（阅读页带入当前书，用于默认范围「本书」）。 */
export class ReplaceRulesNavParams {
  static bookId: string = '';
  static bookTitle: string = '';
}

/** 书源登录页参数（进入时写入，登录页消费后复位）。 */
export class LegadoLoginParams {
  static sourceUrl: string = '';
  static sourceName: string = '';
  static loginUrl: string = '';
  /** 书源 header 里的 UA（部分站点限制 WebView 默认 UA，登录页沿用）。 */
  static userAgent: string = '';
}

/** 发现页跳转参数（书源管理页点击书源行预选该书源；发现页消费后复位）。 */
export class LegadoExploreTabParams {
  static pendingSourceUrl: string = '';
}

/** 详情页跳转参数（push 前由来源页赋值，详情页 aboutToAppear 读取）。 */
export class DetailNavParams {
  static id: string = '';
  static kind: string = 'book';
  static title: string = '';
  static cover: string = '';
  /** 书旗来源（只读第三方源）：详情页走书旗加载链路（消费后由详情页复位）。 */
  static shuqi: boolean = false;
  /** 七猫来源（只读第三方源）：详情页走七猫加载链路（消费后由详情页复位）。 */
  static qimao: boolean = false;
  /** Legado 书源来源（id 为 legado:{hash} 书架 id）：详情页走书源加载链路（消费后由详情页复位）。 */
  static legado: boolean = false;
  /** 书源书来源地址（搜索/发现/单书源入口传入；书架入口由详情页按记录回填；消费后复位）。 */
  static legadoSourceUrl: string = '';
  /** 书源书搜索结果 JSON（详情请求上下文；书架入口由详情页按记录回填；消费后复位）。 */
  static legadoBookJson: string = '';
}

/** 阅读页跳转参数。 */
export class ReaderNavParams {
  static id: string = '';
  static kind: string = 'book';
  static title: string = '';
  /** 封面（阅读页→听书页透传，听书页封面显示用）。 */
  static cover: string = '';
  /** 定位章节下标；-1 表示跟随上次阅读进度。 */
  static chapterIndex: number = -1;
  /** 边听边读模式：跟随 fqAudioSession 高亮朗读段落（消费后由阅读页复位）。 */
  static listenAlong: boolean = false;
  /** 只读来源（书旗）：目录预载 + 注入正文加载器，旁路全部本地写入与番茄网络请求。 */
  static readOnly: boolean = false;
  /** 只读模式预载目录（进入时由阅读页消费）。 */
  static presetChapters: FqChapter[] = [];
  /** 只读模式正文加载器（null 时章节正文为空）。 */
  static chapterLoader: ((chapter: FqChapter) => Promise<string>) | null = null;
  /** 书源书阅读上下文（详情页注入，阅读页消费后复位；null 非书源书）。 */
  static legadoCtx: FqLegadoReaderContext | null = null;
  /** 定位段（domPos，如 p2:12:340；分享链接带入，进入时由阅读页消费并复位）。 */
  static initialDomPos: string = '';
  /** 预览模式（分享链接「保持我的进度」进入）：本次会话跳过全部进度写入（消费后由阅读页复位）。 */
  static previewNoSave: boolean = false;
}

/** 作者主页跳转参数。 */
export class AuthorNavParams {
  static authorId: string = '';
  static fallbackName: string = '';
  /** 详情页作者头像（加载完成前的占位显示）。 */
  static avatar: string = '';
  /** 书旗来源（无作者端点）：作者页走 shuqiSearch(作者名) 聚合，仅笔名 + 作品列表。 */
  static shuqi: boolean = false;
  /** 七猫来源（无作者端点）：作者页走 qimaoSearch(作者名) 聚合，仅笔名 + 作品列表。 */
  static qimao: boolean = false;
}

/** 听书页跳转参数。 */
export class ListenNavParams {
  static bookId: string = '';
  /** 详情 tab（fqKindToTab：小说='小说'，听书='听书'），决定目录语义。 */
  static tab: string = '听书';
  static title: string = '';
  static cover: string = '';
  /** 详情页预载章节（小说传其自身章节，TTS 按章生成音频；为空则听书页自行拉目录）。 */
  static chapters: FqChapter[] = [];
  /** 定位章节下标（详情页目录点击进页播对应章）；-1 跟随会话/历史（消费后由听书页复位）。 */
  static chapterIndex: number = -1;
  /** 阅读页带入的当前段原文：听书页拉章节字幕后匹配定位起播秒（消费后由听书页复位）。 */
  static startCueText: string = '';
  /** 定位起播秒（分享链接带入；-1 未指定，消费后由听书页复位）。 */
  static startPositionSec: number = -1;
  /** 预览模式（分享链接「保持我的进度」进入）：本次会话跳过历史/进度写入（消费后由听书页复位）。 */
  static previewNoSave: boolean = false;
  /** 书源听书上下文（详情页注入，听书页消费后复位；null 非书源听书）。 */
  static legadoCtx: FqLegadoAudioContext | null = null;
  /** 书源小说朗读上下文（详情页/阅读页注入，听书页消费后复位；非空走离线朗读/TTS/分角色朗读）。 */
  static legadoTextCtx: FqLegadoReaderContext | null = null;
}

/** 播放页跳转参数（短剧/漫剧，mpv 播放器）。 */
export class PlayerNavParams {
  /** 剧集内容 id（目录请求用，通常为 seriesId）。 */
  static contentId: string = '';
  /** 内容类型（video/manju），决定 fqKindToTab 的取流 tab。 */
  static kind: string = 'video';
  static title: string = '';
  static cover: string = '';
  /** 详情页预载剧集目录；为空则播放页自行拉目录。 */
  static chapters: FqChapter[] = [];
  /** 起播集下标；-1 未指定（走续播/从头），>=0 显式起播集（详情目录点击，跳过续播）。 */
  static startIndex: number = -1;
  /** 剧集状态（FqBookDetail.creationStatus：0 完结 / 1 连载中；-1 未知）。 */
  static creationStatus: number = -1;
  /** 剧简介（FqBookDetail.abstractText，选集面板头部小字展示）。 */
  static intro: string = '';
  /** 定位起播秒（分享链接带入；-1 未指定，消费后由播放页复位）。 */
  static startPositionSec: number = -1;
  /** 预览模式（分享链接「保持我的进度」进入）：本次会话跳过已看/进度写入（消费后由播放页复位）。 */
  static previewNoSave: boolean = false;
  /** 书源视频上下文（详情页注入，播放页消费后复位；非空即书源视频链路）。 */
  static legadoCtx: FqLegadoVideoContext | null = null;
}

/** 搜索页跳转参数（短剧页搜索入口带频道语境：漫剧频道搜漫剧，其余搜短剧）。 */
export class SearchNavParams {
  /** 初始类目下标（FQ_SEARCH_CATEGORIES 序；-1 未指定走默认「综合」）。 */
  static initialCategoryIndex: number = -1;
  /** 初始关键词（书源书详情「搜索作者」入口带入；消费后复位）。 */
  static initialKeyword: string = '';
  /** 初始搜索来源（'legado' 书源聚合；空 = 默认番茄；消费后复位）。 */
  static initialSourceKind: string = '';
}

/** 听视频页跳转参数（播放页「听视频」进入；退出结果由播放页 onShown 消费）。 */
export class ListenVideoNavParams {
  /** 剧集内容 id（已看/续播持久化键，与播放页同键）。 */
  static contentId: string = '';
  /** 内容类型（video/manju），决定 fqKindToTab 的取流 tab。 */
  static kind: string = 'video';
  static title: string = '';
  static cover: string = '';
  /** 预载剧集目录（播放页 episodes）。 */
  static chapters: FqChapter[] = [];
  /** 起听集下标。 */
  static startIndex: number = 0;
  /** 起听位置（秒；播放页当前视频位置续听）。 */
  static startPositionSec: number = 0;
  /** 退出回传：听到的集下标（-1 未听）。 */
  static resultIndex: number = -1;
  /** 退出回传：听到位置（秒）。 */
  static resultPositionSec: number = 0;
  /** 预览模式（播放页预览态「听视频」带入）：本次会话跳过已看/进度写入（消费后由听视频页复位）。 */
  static previewNoSave: boolean = false;
}

/** 漫画页跳转参数。 */
export class ComicNavParams {
  static id: string = '';
  /** 定位章节下标；-1 表示跟随上次阅读进度。 */
  static chapterIndex: number = -1;
  static title: string = '';
  /** 封面（分享 / 流转载荷用）。 */
  static cover: string = '';
  /** 定位图（domPos，如 img:5；分享链接带入，进入时由漫画页消费并复位）。 */
  static initialDomPos: string = '';
  /** 预览模式（分享链接「保持我的进度」进入）：本次会话跳过全部进度写入（消费后由漫画页复位）。 */
  static previewNoSave: boolean = false;
  /** 书源漫画上下文（详情页注入，漫画页消费后复位；null 非书源漫画）。 */
  static legadoCtx: FqLegadoComicContext | null = null;
}

/** 沉浸页（阅读/漫画）pop 转场避让窗口（ms）：窗口内的进书点击延迟到窗口结束再 push。 */
const FQ_IMMERSIVE_EXIT_WINDOW_MS: number = 480;

/** 排队中的延迟进书 push 定时器（连点去重；有效句柄期间新点击直接忽略）。 */
let pendingGuardedPushTimer: number = -1;

/**
 * 书籍详情跳转分流：「点击书籍直接进入阅读」生效时（全局档，或仅书架档且来源为书架），
 * 小说（book，含书旗 shuqi: / 七猫 qimao: 前缀统一键——阅读页自拉目录 + 注入对应正文加载器）、
 * 漫画（manga）跳过详情页直接进对应阅读页（chapterIndex=-1 跟随上次进度续读），
 * 其余类型（听书/短剧/漫剧等）照旧进详情页。
 */
export function fqPushBookOrDetail(id: string, kind: string, title: string, cover: string,
  fromShelf: boolean = false): void {
  // 连点去重：已有排队中的延迟 push 时忽略后续点击
  if (pendingGuardedPushTimer >= 0) {
    hilog.info(0x0000, 'fqNavDebug', 'dup push click ignored: id=%{public}s', id);
    return;
  }
  // 刚退出阅读/漫画页（pop 转场 ~400ms 可能仍在进行）时延迟到转场结束再 push：
  // 否则新进动画与退出动画重叠（旧白页右出未完 + 新白页右入同时进行，书架自左侧
  // 渐露），观感「白页从右侧怼一下/像从左划入」。慢速点击零影响（窗口外直接放行）。
  const exitDelayMs: number = fqImmersiveExitDelayMs(FQ_IMMERSIVE_EXIT_WINDOW_MS);
  if (exitDelayMs > 0) {
    hilog.info(0x0000, 'fqNavDebug',
      'guard push id=%{public}s kind=%{public}s delay=%{public}d', id, kind, exitDelayMs);
    pendingGuardedPushTimer = setTimeout((): void => {
      pendingGuardedPushTimer = -1;
      fqPushBookOrDetail(id, kind, title, cover, fromShelf);
    }, exitDelayMs);
    return;
  }
  // 进书/详情点击 push 前取消上一阅读实例退出时挂起的延迟书架刷新：
  // 快速「退出阅读→再进书」时该刷新恰与本次 push 同时启动，书架整表重建
  // 落进转场中途即观感「白页从右侧怼一下/左划」（刷新由下次阅读退出补上）。
  fqCancelPendingShelfRefresh();
  // 书源书（legado: 前缀 id）：统一进书源详情页（详情页按收藏记录/调用方上下文回填；
  // 不走直读，避免阅读/漫画页缺少书源上下文）
  if (id.startsWith('legado:')) {
    // 「点击书籍直接进入阅读」对书源书籍/漫画生效：需本机有该书收藏记录
    // （阅读/漫画页据此重建书源上下文）；否则仍进详情页回填上下文
    const directReadLegado: boolean = appState.directReadMode === FQ_DIRECT_READ_GLOBAL
      || (appState.directReadMode === FQ_DIRECT_READ_SHELF && fromShelf);
    const legadoRecord = fqLegadoShelf().byId(id);
    // 书架条目 kind 恒为 'legado'，真实类型按所属书源推导；仅书籍类可直达阅读
    let legadoActualKind: string = '';
    if (legadoRecord !== null) {
      const legadoEntry = fqLegadoSources().bySourceUrl(legadoRecord.sourceUrl);
      legadoActualKind = legadoEntry !== null ? fqLegadoSourceKind(legadoEntry.sourceJson) : 'book';
    }
    if (directReadLegado && legadoRecord !== null && legadoActualKind === 'book') {
      ReaderNavParams.id = id;
      ReaderNavParams.kind = 'book';
      ReaderNavParams.title = title;
      ReaderNavParams.cover = cover;
      ReaderNavParams.chapterIndex = -1;
      ReaderNavParams.listenAlong = false;
      ReaderNavParams.readOnly = false;
      ReaderNavParams.presetChapters = [];
      ReaderNavParams.chapterLoader = null;
      ReaderNavParams.initialDomPos = '';
      ReaderNavParams.previewNoSave = false;
      NavPathUtils.push(ROUTE_READER2);
      return;
    }
    DetailNavParams.id = id;
    DetailNavParams.kind = kind;
    DetailNavParams.title = title;
    DetailNavParams.cover = cover;
    DetailNavParams.legado = true;
    DetailNavParams.legadoSourceUrl = '';
    DetailNavParams.legadoBookJson = '';
    NavPathUtils.push(ROUTE_DETAIL);
    return;
  }
  const directRead: boolean = appState.directReadMode === FQ_DIRECT_READ_GLOBAL
    || (appState.directReadMode === FQ_DIRECT_READ_SHELF && fromShelf);
  if (directRead && kind === 'book') {
    ReaderNavParams.id = id;
    ReaderNavParams.kind = 'book';
    ReaderNavParams.title = title;
    ReaderNavParams.cover = cover;
    ReaderNavParams.chapterIndex = -1;
    ReaderNavParams.listenAlong = false;
    NavPathUtils.push(ROUTE_READER2);
    return;
  }
  if (directRead && kind === 'manga') {
    ComicNavParams.id = id;
    ComicNavParams.title = title;
    ComicNavParams.chapterIndex = -1;
    ComicNavParams.cover = cover;
    NavPathUtils.push(ROUTE_COMIC);
    return;
  }
  DetailNavParams.id = id;
  DetailNavParams.kind = kind;
  DetailNavParams.title = title;
  DetailNavParams.cover = cover;
  NavPathUtils.push(ROUTE_DETAIL);
}

/**
 * 单自定义菜单标题栏配置（FqTitleBarOptions 固定菜单组合的轻量替代）：
 * 标题 + 右上角单个自定义图标菜单（听视频页语速菜单等）。
 */
export function FqTitleBarMenuOptions(mainTitle: ResourceStr, menuIcon: Resource,
  menuLabel: string, menuAction: () => void, subTitle?: ResourceStr,
  bottomBuilder?: BottomBuilderParams): TitleBarContentOptions {
  const title: HdsNavigationTitle = {
    mainTitle: mainTitle,
  };
  if (subTitle !== undefined) {
    title.subTitle = subTitle;
  }
  const menus: HdsNavigationMenuItemOptions[] = [{
    content: {
      icon: menuIcon,
      label: menuLabel,
      action: menuAction,
    },
  }];
  const content: TitleBarContentOptions = {
    title: title,
    menu: { value: fqWrapHdsMenuActions(menus) },
  };
  if (bottomBuilder !== undefined) {
    content.bottomBuilder = bottomBuilder;
  }
  return content;
}

/**
 * 双自定义菜单标题栏配置（网页登录浮层等右上角需要两个图标菜单的场景）：
 * 标题 + 右上角两个自定义图标菜单（first 在前、second 在后）。
 */
export function FqTitleBarTwoMenusOptions(mainTitle: ResourceStr,
  firstIcon: Resource, firstLabel: string, firstAction: () => void,
  secondIcon: Resource, secondLabel: string, secondAction: () => void,
  subTitle?: ResourceStr, bottomBuilder?: BottomBuilderParams): TitleBarContentOptions {
  const title: HdsNavigationTitle = {
    mainTitle: mainTitle,
  };
  if (subTitle !== undefined) {
    title.subTitle = subTitle;
  }
  const menus: HdsNavigationMenuItemOptions[] = [{
    content: {
      icon: firstIcon,
      label: firstLabel,
      action: firstAction,
    },
  }, {
    content: {
      icon: secondIcon,
      label: secondLabel,
      action: secondAction,
    },
  }];
  const content: TitleBarContentOptions = {
    title: title,
    menu: { value: fqWrapHdsMenuActions(menus) },
  };
  if (bottomBuilder !== undefined) {
    content.bottomBuilder = bottomBuilder;
  }
  return content;
}

/**
 * 三自定义菜单标题栏配置（右上角需要三个图标菜单的场景，如 TTS 引擎页）：
 * 标题 + 右上角三个自定义图标菜单（first 在前、third 在后）+ 可选 bottomBuilder。
 */
export function FqTitleBarThreeMenusOptions(mainTitle: ResourceStr,
  firstIcon: Resource, firstLabel: string, firstAction: () => void,
  secondIcon: Resource, secondLabel: string, secondAction: () => void,
  thirdIcon: Resource, thirdLabel: string, thirdAction: () => void,
  subTitle?: ResourceStr, bottomBuilder?: BottomBuilderParams): TitleBarContentOptions {
  const title: HdsNavigationTitle = {
    mainTitle: mainTitle,
  };
  if (subTitle !== undefined) {
    title.subTitle = subTitle;
  }
  const menus: HdsNavigationMenuItemOptions[] = [{
    content: {
      icon: firstIcon,
      label: firstLabel,
      action: firstAction,
    },
  }, {
    content: {
      icon: secondIcon,
      label: secondLabel,
      action: secondAction,
    },
  }, {
    content: {
      icon: thirdIcon,
      label: thirdLabel,
      action: thirdAction,
    },
  }];
  const content: TitleBarContentOptions = {
    title: title,
    menu: { value: fqWrapHdsMenuActions(menus) },
  };
  if (bottomBuilder !== undefined) {
    content.bottomBuilder = bottomBuilder;
  }
  return content;
}

/**
 * HDS 标题栏内容配置（样式统一由 view/CommonNav 的 CommonNav 提供）：
 * 标题 + 书架（onShelf，shelfActive 控制实心图标）/刷新（onRefresh）/
 * 搜索（showSearch）/排行（showRank）菜单 + 可选分类（onCategory，
 * categoryActive 控制主题色高亮，置于菜单末位 = 顶部最右侧）+ 可选 bottomBuilder。
 */
export function FqTitleBarOptions(mainTitle: ResourceStr, showSearch: boolean,
  bottomBuilder?: BottomBuilderParams, onRefresh?: () => void,
  showRank?: boolean, onShelf?: () => void, shelfActive?: boolean,
  subTitle?: ResourceStr, onCategory?: () => void, categoryActive?: boolean,
  onSettings?: () => void, onAiRoles?: () => void): TitleBarContentOptions {
  const title: HdsNavigationTitle = {
    mainTitle: mainTitle,
  };
  if (subTitle !== undefined) {
    title.subTitle = subTitle;
  }
  const content: TitleBarContentOptions = {
    title: title,
  };
  const menus: HdsNavigationMenuItemOptions[] = [];
  if (onShelf !== undefined) {
    menus.push({
      content: {
        // 已在书架时用主题橙高亮（SymbolGlyphModifier 携带 fontColor）
        icon: shelfActive === true
          ? new SymbolGlyphModifier($r('sys.symbol.bookshelf_badge_checkmark_fill'))
            .fontColor([appState.accentColor])
          : $r('sys.symbol.bookshelf_badge_plus'),
        label: 'shelf',
        action: onShelf,
      },
    });
  }
  if (showSearch) {
    menus.push({
      content: {
        icon: $r('sys.symbol.magnifyingglass'),
        label: 'search',
        action: (): void => {
          NavPathUtils.push(ROUTE_SEARCH);
        },
      },
    });
  }
  if (onRefresh !== undefined) {
    menus.push({
      content: {
        icon: $r('sys.symbol.arrow_clockwise'),
        label: 'refresh',
        action: onRefresh,
      },
    });
  }
  if (showRank === true) {
    menus.push({
      content: {
        icon: $r('sys.symbol.medal'),
        label: '榜单',
        action: (): void => {
          NavPathUtils.push(ROUTE_RANK);
        },
      },
    });
  }
  if (onCategory !== undefined) {
    menus.push({
      content: {
        // 分类浏览中用主题色高亮（SymbolGlyphModifier 携带 fontColor）
        icon: categoryActive === true
          ? new SymbolGlyphModifier($r('sys.symbol.rectangle_stack')).fontColor([appState.accentColor])
          : $r('sys.symbol.rectangle_stack'),
        label: '分类',
        action: onCategory,
      },
    });
  }
  if (onSettings !== undefined) {
    menus.push({
      content: {
        icon: $r('sys.symbol.gearshape'),
        label: '设置',
        action: onSettings,
      },
    });
  }
  if (onAiRoles !== undefined) {
    menus.push({
      content: {
        icon: $r('sys.symbol.AI'),
        label: '识别角色',
        action: onAiRoles,
      },
    });
  }
  if (menus.length > 0) {
    content.menu = { value: fqWrapHdsMenuActions(menus) };
  }
  if (bottomBuilder !== undefined) {
    content.bottomBuilder = bottomBuilder;
  }
  return content;
}
