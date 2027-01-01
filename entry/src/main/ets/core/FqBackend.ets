/**
 * 后端服务：Rust 核心生命周期 + API 客户端。
 *
 * 移植 fqapp BackendService/RustBackendTransport/ApiClient 的启动链路与
 * 请求语义（部署 → setDevicePoolKey → init → 缓存 baseUrl/capability；
 * GET 合并、并发闸、全局 `fq-N` requestId、20s/10s 分级超时）。
 * 差异：napi uv 线程池较薄，并发上限 6（Flutter 侧为 16）；
 * 与 Rust 侧 tokio 4 worker 配套，列表页/详情页的多接口并发不再排队。
 */

import { common } from '@kit.AbilityKit';
import { util } from '@kit.ArkTS';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { fileIo } from '@kit.CoreFileKit';
import http from '@ohos.net.http';
import fq, { FqBridgeResponse } from 'libfqapi_napi.so';
import { FqDeployer } from './FqDeployer';
import { FqKeyStore } from './FqKeyStore';
import {   fqParseAuthorProfile, fqParseBookComments, fqParseBookDetail, fqParseChapterCommentPage, fqParseChapterIdeaCounts, fqParseChapterIdeaMeta, fqParseChapterSummaries,
  fqParseCommentReplies,
  fqParseDanmaku, fqParseDirectory, fqParseEpisodeComments, fqParseEpisodeSource, fqParseHomepage,
  fqParseHongguoChapters, fqParseHongguoDiscovery, fqParseHongguoItems, fqParseHongguoMedia, fqHongguoQualityHeight,
  fqParseHongguoMap, fqParseParagraphCommentPage, fqParseRankBoard, fqParseRankCatalog,
  fqParseSearchTabs, fqParseSeriesFeed, fqParseSeriesRelateBook, fqParseRelatedSeries, fqLegacyChapterText, fqNormalizeChapterWithIdx, fqNormalizeChapterText, fqParseNovelChapter,
  fqParseHotSearch,
  fqIsValidMediaId, fqParseMediaIdResult,
  fqParseChapterImages } from './FqParser';
import {
  fqParseAudioToneSet,
  fqParseAudioVoices,
  fqParseLegacyAudioSource,
  fqParsePlayinfoSource,
  fqParseRelatedWorks,
  fqParseSubtitleTrack,
  fqSubtitleUnavailable,
} from './FqAudioParser';
import { fqParseObject } from './FqJson';
import { FqLegadoLogin } from './FqLegadoLogin';
import { FqLog } from './FqLogStore';
import { FqAppSettingsStore } from './FqAppSettingsStore';
import { HgHealth } from './HgHealth';
import {
  FqAuthorProfile,
  FqBookCommentPage,
  FqCommentReplyPage,
  FqBookDetail,
  FqChapter,
  FqChapterIdeaMeta,
  FqDanmakuPage,
  FqEpisodeCommentPage,
  FqEpisodeSource,
  FqEpisodeVariant,
  FqHomePage,
  FqHongguoChapters,
  FqHongguoDiscoveryPage,
  FqHongguoGridPage,
  FqHongguoMap,
  FqHotSearchEntry,
  FqMediaItem,
  FqRankBoard,
  FqRankCatalog,
  FqSearchTab,
  FqSeriesRelateBook,
  FqRelatedSeries,
} from '../model/FqModels';
import { FqNormalizedChapter, FqParagraphCommentPage } from '../reader/ReaderTypes';
import {
  FqAudioSource,
  FqAudioToneSet,
  FqAudioVoice,
  fqDefaultVoices,
  FqRelatedWork,
  FqSubtitleTrack,
  fqEmptySubtitleTrack,
} from '../model/FqAudioModels';
import {
  FqShuqiBook,
  FqShuqiCommentPage,
  FqShuqiToc,
  fqParseShuqiBook,
  fqParseShuqiChapterText,
  fqParseShuqiComments,
  fqParseShuqiSearch,
  fqParseShuqiToc,
} from '../model/FqShuqiModels';
import {
  FqQimaoBook,
  FqQimaoSearchPage,
  FqQimaoToc,
  fqParseQimaoBook,
  fqParseQimaoChapterText,
  fqParseQimaoSearchPage,
  fqParseQimaoToc,
} from '../model/FqQimaoModels';
import {
  FqLegadoBook,
  FqLegadoExploreKind,
  FqLegadoSearchBook,
  FqLegadoToc,
  fqParseLegadoBook,
  fqParseLegadoContent,
  fqParseLegadoExploreKinds,
  fqParseLegadoSearchBooks,
  fqParseLegadoToc,
} from '../model/FqLegadoModels';

const PORT: number = 52166;
const REQUEST_TIMEOUT_MS: number = 20000;
/** 短超时（ms）：装饰性数据（失败静默降级）与可回退链路（chapterText v1→legacy）。 */
export const FQ_SHORT_TIMEOUT_MS: number = 10000;
/** 漫画章节超时（ms）：后端需下载解密整话图片后才应答，长条漫话数多、耗时远超普通请求。 */
const COMIC_CONTENT_TIMEOUT_MS: number = 60000;
/** rankCatalog 内存 TTL（ms）：每次进排行榜页必拉，短缓存内直接复用。 */
const RANK_CATALOG_TTL_MS: number = 30000;
/** 评论排序：热门（官方 SmartHot 默认序）。 */
export const FQ_COMMENT_SORT_HOT: number = 1;
/** 评论排序：最新（官方 TimeDesc，fqapp UgcSort）。 */
export const FQ_COMMENT_SORT_LATEST: number = 3;
const MAX_CONCURRENCY: number = 6;
/** 瞬时错误状态码（限流/网关错误/超时）：静默重试后多半即可恢复。 */
const FQ_RETRYABLE_STATUSES: number[] = [429, 500, 502, 503, 504];
/** 瞬时错误重试间隔基数（ms）：第 n 次重试等待 n 倍，共 600ms/1200ms。 */
const FQ_RETRY_DELAY_MS: number = 600;
/** 红果原生请求超时（ms）：Go 本地调用正常 <1s，8s 覆盖红果上游慢响应；
 * 超时即回退番茄（不做二次重试，回退链路本身即恢复手段）。 */
export const FQ_HONGGUO_TIMEOUT_MS: number = 8000;
/** 红果代下载整集超时（mode=download：后端先整集下载再回包，远长于取流）。 */
export const FQ_HONGGUO_DOWNLOAD_TIMEOUT_MS: number = 180000;
/** legado 目录/正文超时（ms）：后端逐页抓目录、正文分页拼接，长书耗时远超普通请求。 */
const LEGADO_TOC_CONTENT_TIMEOUT_MS: number = 60000;
/** 书源聚合搜索单源超时（ms）：死源快速失败，不拖累聚合轮整体（legadoSearchHttp）。 */
export const FQ_LEGADO_SEARCH_TIMEOUT_MS: number = 10000;
/** 红果代下载瞬时失败重试间隔（ms）：上游抖动常见，3s/8s 两次退避，全部失败才计一次熔断失败。 */
const FQ_HONGGUO_DOWNLOAD_RETRY_DELAYS_MS: number[] = [3000, 8000];
/** 红果 detail 目录会话缓存条数上限（超过淘汰最早条目）。 */
const FQ_HONGGUO_DETAIL_CACHE_MAX: number = 8;
/** 章段评计数载荷短缓存 TTL（ms）：装饰性数据，短时复用即可；
 *  进阅读页预取与 fetchIdeaCounts 两次调用落在同一章，命中缓存免二次网络往返。 */
const CHAPTER_REVIEWS_TTL_MS: number = 60000;
/** 章段评计数载荷缓存条数上限：超过即整体清空，避免长期驻留堆积内存。 */
const CHAPTER_REVIEWS_CACHE_MAX: number = 32;

/** 章段评计数载荷缓存条目（载荷 + 写入时间戳，用于 TTL 判定）。 */
interface FqChapterReviewsCacheEntry {
  payload: Record<string, Object>;
  ts: number;
}

export class FqRequestError extends Error {
  readonly statusCode: number;

  constructor(message: string, statusCode: number) {
    super(message);
    this.statusCode = statusCode;
  }
}

export class FqBackend {
  private static readonly instance: FqBackend = new FqBackend();

  private startPromise: Promise<void> | null = null;
  private baseUrlValue: string = '';
  private capabilityValue: string = '';
  private requestIdCounter: number = 0;
  private active: number = 0;
  private waiters: Array<() => void> = [];
  private inflightGet: Map<string, Promise<Record<string, Object>>> = new Map();
  private rankCatalogValue: FqRankCatalog | null = null;
  private rankCatalogCachedAtMs: number = 0;
  /** 红果 detail 目录会话缓存（dramaId:title → 解析结果；进播放页幂等）。 */
  private hongguoDetailCache: Map<string, FqHongguoChapters> = new Map();
  /** 书源聚合搜索 loopback HTTP 在途客户端（按 tag 分组，离页中止用）。 */
  private legadoHttpClients: Map<string, http.HttpRequest[]> = new Map<string, http.HttpRequest[]>();
  /** 已取消的 legado HTTP tag（取消后尚未发出的请求直接失败）。 */
  private legadoHttpCancelled: Set<string> = new Set<string>();
  /** 章段评计数载荷短缓存（itemId → 载荷+时间戳，TTL 60s，纯内存不持久化）。 */
  private chapterReviewsCache: Map<string, FqChapterReviewsCacheEntry> = new Map();
  /** 章段评计数载荷在途去重（itemId → 请求 promise，共享同一网络往返）。 */
  private chapterReviewsInflight: Map<string, Promise<Record<string, Object>>> = new Map();

  private constructor() {
  }

  public static get(): FqBackend {
    return FqBackend.instance;
  }

  public get baseUrl(): string {
    return this.baseUrlValue;
  }

  public get capability(): string {
    return this.capabilityValue;
  }

  /**
   * 启动后端。幂等：并发/重复调用共享同一次启动；失败后清除缓存，允许重试。
   */
  public start(context: common.Context): Promise<void> {
    if (this.startPromise === null) {
      const attempt: Promise<void> = this.startInternal(context);
      attempt.catch((): void => {
        if (this.startPromise === attempt) {
          this.startPromise = null;
        }
      });
      this.startPromise = attempt;
    }
    return this.startPromise;
  }

  private async startInternal(context: common.Context): Promise<void> {
    try {
      const deployer: FqDeployer = new FqDeployer();
      await deployer.deploy(context);
      const backendDir: string = `${context.filesDir}/backend`;
      const poolKey: Uint8Array | null = await FqKeyStore.get().devicePoolKey();
      if (poolKey !== null) {
        fq.setDevicePoolKey(poolKey);
        FqLog.i('backend', '设备池加密密钥已注入');
      }
      // SDK v5 链路（红果源取流兜底）运行路径：.so 镜像 + 持久化目录 + 运行配置。
      const sdkDir: string = `${context.filesDir}/hg_sdk`;
      const sdkConfigPath: string = `${sdkDir}/sdk-app-config.encoded`;
      try {
        if (!fileIo.accessSync(sdkDir)) {
          fileIo.mkdirSync(sdkDir, true);
        }
        const sdkConfig: Uint8Array = await context.resourceManager.getRawFileContent('hg_sdk/sdk-app-config.encoded');
        const sdkFd: fileIo.File = fileIo.openSync(
          sdkConfigPath,
          fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC,
        );
        try {
          fileIo.writeSync(sdkFd.fd, sdkConfig.buffer);
        } finally {
          fileIo.closeSync(sdkFd);
        }
      } catch (error) {
        FqLog.e('backend', `SDK v5 配置部署失败: ${error instanceof Error ? error.message : String(error)}`);
      }
      fq.setSdkPaths(`${context.bundleCodeDir}/libs/arm64/libmetasec_ml.so`, sdkDir, sdkConfigPath);
      FqLog.i('backend', '初始化 Rust 核心...');
      const result: string = await fq.init(
        `${backendDir}/config/config.json`,
        `${backendDir}/config/device_pool.json`,
        `${backendDir}/config/filter.json`,
        backendDir,
        PORT,
        FqAppSettingsStore.isLanShareEnabled(),
        '',
      );
      if (result !== 'running') {
        throw new Error(`Rust core init failed: ${result}`);
      }
      this.baseUrlValue = await fq.baseUrl();
      this.capabilityValue = await fq.sessionCapability();
      FqLog.i('backend', `本地后端启动完成 (端口 ${PORT})`);
    } catch (error) {
      FqLog.e('backend', `本地后端启动失败: ${error instanceof Error ? error.message : String(error)}`);
      throw error instanceof Error ? error : new Error(String(error));
    }
  }

  /**
   * 重建监听以切换监听模式（对齐 fqapp restartForListenMode）：
   * 核心在 init 时绑定监听地址，切换回环/局域网必须整体停启核心；
   * 进行中的请求会被中断，由调用方先弹确认。
   */
  public async restartForListenMode(context: common.Context): Promise<void> {
    this.startPromise = null;
    try {
      await fq.shutdown();
    } catch (error) {
      // 关闭失败继续启动：init 幂等，核心仍在时直接返回 running
    }
    await this.start(context);
  }

  /**
   * 把后端相对资源（/src/...）锚定到带 capability 的 loopback 前缀。
   * 绝对 http(s) URL 原样返回（CDN 签名不可重编码）。
   * file:// 沙箱 URI（本地书内嵌封面）原样返回，由 Image 直接加载。
   */
  public resourceUrl(rawPath: string): string {
    if (rawPath.startsWith('http://') || rawPath.startsWith('https://')) {
      return rawPath;
    }
    if (rawPath.startsWith('//')) {
      return `https:${rawPath}`;
    }
    if (rawPath.startsWith('file://')) {
      return rawPath;
    }
    // 沙箱绝对路径（旧版本/恢复数据里本地书封面可能存裸路径）：补 file:// 让 Image 直接加载
    if (rawPath.startsWith('/data/storage/') || rawPath.startsWith('/storage/')) {
      return `file://${rawPath}`;
    }
    let path: string = rawPath;
    while (path.startsWith('/')) {
      path = path.substring(1);
    }
    const capPrefix: string = this.capabilityValue.length > 0
      ? `/_session/${this.capabilityValue}/`
      : '/';
    return `${this.baseUrlValue}${capPrefix}${path}`;
  }

  // ---------------------------------------------------------------------------
  // 请求层
  // ---------------------------------------------------------------------------

  private nextRequestId(): string {
    this.requestIdCounter += 1;
    return `fq-${this.requestIdCounter}`;
  }

  private async acquire<T>(task: () => Promise<T>): Promise<T> {
    while (this.active >= MAX_CONCURRENCY) {
      await new Promise<void>((resolve: () => void) => {
        this.waiters.push(resolve);
      });
    }
    this.active += 1;
    try {
      return await task();
    } finally {
      this.active -= 1;
      const next: (() => void) | undefined = this.waiters.shift();
      if (next !== undefined) {
        next();
      }
    }
  }

  /**
   * GET 并解析 JSON。相同 path+query 的并发请求合并为一次。
   * @param timeoutMs 超时（ms）；装饰性/可回退链路传 FQ_SHORT_TIMEOUT_MS。
   */
  public getJson(path: string, query: string,
    timeoutMs: number = REQUEST_TIMEOUT_MS): Promise<Record<string, Object>> {
    const cacheKey: string = `${path}?${query}`;
    const existing: Promise<Record<string, Object>> | undefined = this.inflightGet.get(cacheKey);
    if (existing !== undefined) {
      return existing;
    }
    const task: Promise<Record<string, Object>> = this.acquire(
      (): Promise<Record<string, Object>> => this.fetchJson(path, query, timeoutMs),
    );
    this.inflightGet.set(cacheKey, task);
    task.then(
      (): void => {
        this.inflightGet.delete(cacheKey);
      },
      (): void => {
        this.inflightGet.delete(cacheKey);
      },
    );
    return task;
  }

  /**
   * GET 并解析 JSON，瞬时错误（429/5xx/超时）静默重试最多 retries 次。
   * 上游推荐/目录接口偶发抖动时自动恢复，用户无需手动点重试。
   */
  public async getJsonRetryable(path: string, query: string,
    retries: number = 2, timeoutMs: number = REQUEST_TIMEOUT_MS): Promise<Record<string, Object>> {
    let lastError: FqRequestError | null = null;
    for (let attempt: number = 0; attempt <= retries; attempt++) {
      if (attempt > 0) {
        await new Promise<void>((resolve: () => void) => {
          setTimeout(resolve, FQ_RETRY_DELAY_MS * attempt);
        });
      }
      try {
        return await this.getJson(path, query, timeoutMs);
      } catch (error) {
        if (error instanceof FqRequestError && FQ_RETRYABLE_STATUSES.indexOf(error.statusCode) >= 0) {
          lastError = error;
          continue;
        }
        throw error instanceof Error ? error : new Error(String(error));
      }
    }
    if (lastError !== null) {
      throw lastError;
    }
    throw new Error('请求失败');
  }

  /**
   * GET 并返回原始二进制响应体（内置 Edge TTS 等音频合成端点）。
   * 不做并发合并（每次请求参数不同）；非 200/超时/取消抛 FqRequestError。
   */
  public getBinary(path: string, query: string,
    timeoutMs: number): Promise<ArrayBuffer> {
    return this.acquire((): Promise<ArrayBuffer> => this.fetchBinary(path, query, timeoutMs));
  }

  private async fetchBinary(path: string, query: string,
    timeoutMs: number): Promise<ArrayBuffer> {
    const requestId: string = this.nextRequestId();
    try {
      const resp: FqBridgeResponse =
        await fq.request(requestId, 'GET', path, query, new Uint8Array(0), timeoutMs);
      const status: number = resp.status;
      if (status === 499) {
        throw new FqRequestError('请求已取消', 499);
      }
      if (status === 504) {
        throw new FqRequestError('请求超时', 504);
      }
      if (status !== 200) {
        throw new FqRequestError(`后端错误(${status})`, status);
      }
      if (resp.body.byteLength === 0) {
        throw new FqRequestError('后端未返回数据', status);
      }
      return resp.body;
    } catch (error) {
      // 499 主动取消是预期路径，不记日志
      const status: number = error instanceof FqRequestError ? error.statusCode : -1;
      if (status !== 499) {
        FqLog.w('backend', `GET ${path} 失败: ${error instanceof Error ? error.message : String(error)}`);
      }
      throw error instanceof Error ? error : new Error(String(error));
    }
  }

  private async fetchJson(path: string, query: string,
    timeoutMs: number): Promise<Record<string, Object>> {
    const requestId: string = this.nextRequestId();
    try {
      const resp: FqBridgeResponse = await fq.request(requestId, 'GET', path, query, new Uint8Array(0), timeoutMs);
      const status: number = resp.status;
      if (status === 499) {
        throw new FqRequestError('请求已取消', 499);
      }
      if (status === 504) {
        throw new FqRequestError('请求超时', 504);
      }
      if (status !== 200) {
        throw new FqRequestError(`后端错误(${status})`, status);
      }
      const text: string = this.decodeText(resp.body);
      const payload: Record<string, Object> | null = fqParseObject(text);
      if (payload === null) {
        throw new FqRequestError('响应不是有效 JSON', status);
      }
      return payload;
    } catch (error) {
      // 404 探测（ID 查找）与 499 主动取消是预期路径，不记日志
      const status: number = error instanceof FqRequestError ? error.statusCode : -1;
      if (status !== 404 && status !== 499) {
        FqLog.w('backend', `GET ${path} 失败: ${error instanceof Error ? error.message : String(error)}`);
      }
      throw error instanceof Error ? error : new Error(String(error));
    }
  }

  /**
   * POST 并解析 JSON（账号采集类端点；requestId 由调用方管理，可用 fq.cancel 取消）。
   * 非透传响应语义：非 200 时后端返回 {success:false, error}，透出其中错误消息。
   */
  public postJson(requestId: string, path: string, bodyText: string,
    timeoutMs: number = REQUEST_TIMEOUT_MS): Promise<Record<string, Object>> {
    return this.acquire((): Promise<Record<string, Object>> =>
      this.fetchPostJson(requestId, path, bodyText, timeoutMs));
  }

  private async fetchPostJson(requestId: string, path: string, bodyText: string,
    timeoutMs: number): Promise<Record<string, Object>> {
    try {
      const body: Uint8Array = new util.TextEncoder().encodeInto(bodyText);
      const resp: FqBridgeResponse = await fq.request(requestId, 'POST', path, '', body, timeoutMs);
      const status: number = resp.status;
      if (status === 499) {
        throw new FqRequestError('请求已取消', 499);
      }
      if (status !== 200) {
        const text: string = this.decodeText(resp.body);
        const payload: Record<string, Object> | null = fqParseObject(text);
        if (payload !== null) {
          const errorRaw: Object | undefined = payload['error'];
          if (typeof errorRaw === 'string' && errorRaw.length > 0) {
            throw new FqRequestError(errorRaw, status);
          }
        }
        throw new FqRequestError(`后端错误(${status})`, status);
      }
      const text: string = this.decodeText(resp.body);
      const payload: Record<string, Object> | null = fqParseObject(text);
      if (payload === null) {
        throw new FqRequestError('响应不是有效 JSON', status);
      }
      return payload;
    } catch (error) {
      const status: number = error instanceof FqRequestError ? error.statusCode : -1;
      if (status !== 499) {
        FqLog.w('backend', `POST ${path} 失败: ${error instanceof Error ? error.message : String(error)}`);
        // 书源端点排障：失败时补记请求体首段（定位 book/chapter 上下文缺失）
        if (path.indexOf('/legado/') >= 0) {
          const brief: string = bodyText.length > 600 ? bodyText.substring(0, 600) : bodyText;
          FqLog.w('backend', `POST ${path} body=${brief}`);
        }
      }
      throw error instanceof Error ? error : new Error(String(error));
    }
  }

  private decodeText(data: ArrayBuffer): string {
    const decoder: util.TextDecoder = util.TextDecoder.create('utf-8');
    return decoder.decodeWithStream(new Uint8Array(data));
  }

  // ---------------------------------------------------------------------------
  // 业务 API
  // ---------------------------------------------------------------------------

  /** 首页推荐一页（/api/v1/recommend/homepage）。 */
  public async homepagePage(tabType: number, offset: number, sessionId: string): Promise<FqHomePage> {
    let query: string = `tab_type=${tabType}&offset=${offset}`;
    if (sessionId.length > 0) {
      query = `${query}&session_id=${encodeURIComponent(sessionId)}`;
    }
    const payload: Record<string, Object> = await this.getJsonRetryable('/api/v1/recommend/homepage', query);
    return fqParseHomepage(payload, tabType);
  }

  /**
   * 官方第二段一页（/api/v1/recommend/series-feed，即 bookmall/cell/change）。
   * 短剧（t8）视频流与听书（t5）有声书流的实际分页接口：
   * offset 取上一页 data.next_offset；unlimited_selector_change_type
   * 首屏 2（ChangeFilter）、翻页 1（GetMore）。
   */
  public async seriesFeedPage(tabType: number, cellId: string, offset: number,
    sessionId: string): Promise<FqHomePage> {
    const safeOffset: number = offset < 0 ? 0 : offset;
    let query: string = `cell_id=${encodeURIComponent(cellId)}&tab_type=${tabType}`
      + `&client_template=2&client_req_type=2&offset=${safeOffset}`
      + `&unlimited_selector_change_type=${safeOffset > 0 ? 1 : 2}`;
    if (sessionId.length > 0) {
      query = `${query}&session_id=${encodeURIComponent(sessionId)}`;
    }
    const payload: Record<string, Object> = await this.getJsonRetryable('/api/v1/recommend/series-feed', query);
    return fqParseSeriesFeed(payload);
  }

  /** 搜索（/api/v1/search，按 tab_type 取分栏）。
   * count：单页拉取条数（上游 1..50 有效，实测 30 可用）；默认 10 对齐 fqapp。 */
  public async searchTabs(query: string, tabType: number, offset: number,
    count: number = 10): Promise<FqSearchTab[]> {
    const safeCount: number = count < 1 ? 10 : (count > 50 ? 50 : count);
    const encoded: string = `query=${encodeURIComponent(query)}&tab_type=${tabType}`
      + `&offset=${offset < 0 ? 0 : offset}&count=${safeCount}`;
    const payload: Record<string, Object> = await this.getJson('/api/v1/search', encoded);
    const tabs: FqSearchTab[] = fqParseSearchTabs(payload, tabType);
    if (tabs.length === 0) {
      // 排障：解析出的分栏为空时记响应结构摘要（区分「上游空」与「解析不匹配」）
      FqLog.w('search', `searchTabs empty req tab=${tabType} offset=${offset} `
        + FqBackend.searchPayloadBrief(payload));
    }
    return tabs;
  }

  /** 搜索响应摘要（tab 类型/标题/条目数/分页字段），仅排障日志用。 */
  private static searchPayloadBrief(payload: Record<string, Object>): string {
    const data: Record<string, Object> | null = fqParseObject(JSON.stringify(payload));
    const root: Record<string, Object> = data !== null
      && data['data'] !== null && typeof data['data'] === 'object'
      ? (data['data'] as Record<string, Object>) : payload;
    const list: Object[] | null = Array.isArray(root['search_tabs'])
      ? (root['search_tabs'] as Object[]) : null;
    if (list === null) {
      return 'no search_tabs';
    }
    const parts: string[] = [];
    for (const item of list) {
      if (item === null || typeof item !== 'object') {
        continue;
      }
      const rec: Record<string, Object> = item as Record<string, Object>;
      const type: Object | undefined = rec['tab_type'];
      const title: Object | undefined = rec['title'];
      const rows: Object | undefined = rec['data'];
      const rowCount: number = Array.isArray(rows) ? (rows as Object[]).length : -1;
      parts.push(`{t=${type},title=${title},n=${rowCount},more=${rec['has_more']},`
        + `next=${rec['next_offset']}}`);
    }
    return `tabs=${list.length} ${parts.join(' ')}`.substring(0, 600);
  }

  /** 热搜榜（/api/v1/search/hot，官方 472 榜单；最多 50 条）。 */
  public async hotSearch(): Promise<FqHotSearchEntry[]> {
    const payload: Record<string, Object> = await this.getJson('/api/v1/search/hot', '');
    return fqParseHotSearch(payload);
  }

  /**
   * 作品 ID 精确查找（fqapp ApiClient.lookupMediaById）：
   * /api/v1/books/{id}/detail 未命中再试 directory；404 继续，其余错误记住并在
   * 两端点都未命中后抛出（源不可用可重试，不能误报「无结果」）。
   */
  public async lookupMediaById(input: string): Promise<FqMediaItem | null> {
    const id: string = input.trim();
    if (!fqIsValidMediaId(id)) {
      throw new FqRequestError('作品 ID 需为 1 至 20 位数字，且不能全为 0', 400);
    }
    let failure: Error | null = null;
    const endpoints: string[] = ['detail', 'directory'];
    for (const endpoint of endpoints) {
      try {
        const payload: Record<string, Object> =
          await this.getJson(`/api/v1/books/${id}/${endpoint}`, '');
        const item: FqMediaItem | null = fqParseMediaIdResult(payload, id);
        if (item !== null) {
          return item;
        }
      } catch (error) {
        if (error instanceof FqRequestError && error.statusCode === 404) {
          continue;
        }
        if (failure === null) {
          failure = error instanceof Error ? error : new Error(fqErrorMessage(error));
        }
      }
    }
    if (failure !== null) {
      throw failure;
    }
    return null;
  }

  // ---------------------------------------------------------------------------
  // 书旗数据源（/api/v1/shuqi/*，只读第三方源；对齐 fqapp ApiClient.shuqi*）
  // ---------------------------------------------------------------------------

  /** 书旗搜索（/api/v1/shuqi/search；单次返回全量，服务端不支持分页）。 */
  public async shuqiSearch(key: string): Promise<FqMediaItem[]> {
    const query: string = `key=${encodeURIComponent(key)}`;
    const payload: Record<string, Object> = await this.getJson('/api/v1/shuqi/search', query);
    return fqParseShuqiSearch(payload);
  }

  /** 书旗书籍详情（/api/v1/shuqi/book）。 */
  public async shuqiBook(bookId: string): Promise<FqShuqiBook> {
    const query: string = `book_id=${encodeURIComponent(bookId)}`;
    const payload: Record<string, Object> = await this.getJson('/api/v1/shuqi/book', query);
    return fqParseShuqiBook(payload);
  }

  /** 书旗目录（/api/v1/shuqi/toc；path='index' 时章名为「第N章」占位）。 */
  public async shuqiToc(bookId: string): Promise<FqShuqiToc> {
    const query: string = `book_id=${encodeURIComponent(bookId)}`;
    const payload: Record<string, Object> = await this.getJson('/api/v1/shuqi/toc', query);
    return fqParseShuqiToc(payload);
  }

  /**
   * 书旗书评一页（/api/v1/shuqi/comments，后端抓官网评论区 H5，每页 20 条）。
   * authorId 为空时后端先取书页补；拿到后由调用方回传，翻页不再多抓一次书页。
   */
  public async shuqiComments(bookId: string, page: number = 1, authorId: string = '',
    timeoutMs: number = REQUEST_TIMEOUT_MS): Promise<FqShuqiCommentPage> {
    const query: string = `book_id=${encodeURIComponent(bookId)}`
      + `&page=${page < 1 ? 1 : page}`
      + (authorId.length > 0 ? `&author_id=${encodeURIComponent(authorId)}` : '');
    const payload: Record<string, Object> =
      await this.getJson('/api/v1/shuqi/comments', query, timeoutMs);
    return fqParseShuqiComments(payload);
  }

  /** 书旗章节正文（/api/v1/shuqi/chapter；失败抛错，无本地缓存回退）。
   *  传 chapterTitle 时归一化并把章名插为首行（对齐番茄 chapterTextWithIdx 契约：
   *  排版引擎把首行渲染为加大加粗章题，正文首段才不会被套标题样式）。 */
  public async shuqiChapterText(bookId: string, chapterId: string, chapterTitle: string = ''): Promise<string> {
    const query: string = `book_id=${encodeURIComponent(bookId)}&chapter_id=${encodeURIComponent(chapterId)}`;
    const payload: Record<string, Object> = await this.getJson('/api/v1/shuqi/chapter', query);
    const text: string = fqParseShuqiChapterText(payload);
    return chapterTitle.length > 0 ? fqNormalizeChapterText(text, chapterTitle) : text;
  }

  // ---------------------------------------------------------------------------
  // 七猫数据源（/api/v1/qimao/*，只读第三方源；rust 原生实现，无上游 fqapp 对应）
  // ---------------------------------------------------------------------------

  /** 七猫搜索（/api/v1/qimao/search；上游按页返回 ~10 条/页，nextPage 游标 > 0 表示可加载更多）。 */
  public async qimaoSearch(key: string, page: number): Promise<FqQimaoSearchPage> {
    const query: string = `key=${encodeURIComponent(key)}&page=${page > 0 ? page : 1}`;
    const payload: Record<string, Object> = await this.getJson('/api/v1/qimao/search', query);
    return fqParseQimaoSearchPage(payload);
  }

  /** 七猫书籍详情（/api/v1/qimao/book）。 */
  public async qimaoBook(bookId: string): Promise<FqQimaoBook> {
    const query: string = `book_id=${encodeURIComponent(bookId)}`;
    const payload: Record<string, Object> = await this.getJson('/api/v1/qimao/book', query);
    return fqParseQimaoBook(payload);
  }

  /** 七猫目录（/api/v1/qimao/toc；章名始终为真实章名）。 */
  public async qimaoToc(bookId: string): Promise<FqQimaoToc> {
    const query: string = `book_id=${encodeURIComponent(bookId)}`;
    const payload: Record<string, Object> = await this.getJson('/api/v1/qimao/toc', query);
    return fqParseQimaoToc(payload);
  }

  /** 七猫章节正文（/api/v1/qimao/chapter；失败抛错，无本地缓存回退）。
   *  传 chapterTitle 时归一化并把章名插为首行（对齐番茄 chapterTextWithIdx 契约：
   *  排版引擎把首行渲染为加大加粗章题，正文首段才不会被套标题样式）。 */
  public async qimaoChapterText(bookId: string, chapterId: string, chapterTitle: string = ''): Promise<string> {
    const query: string = `book_id=${encodeURIComponent(bookId)}&chapter_id=${encodeURIComponent(chapterId)}`;
    const payload: Record<string, Object> = await this.getJson('/api/v1/qimao/chapter', query);
    const text: string = fqParseQimaoChapterText(payload);
    return chapterTitle.length > 0 ? fqNormalizeChapterText(text, chapterTitle) : text;
  }

  // ---------------------------------------------------------------------------
  // Legado 书源（/api/v1/legado/*，POST JSON；source 为完整书源 JSON 随行携带，
  // 引擎不落库，每次请求原样回传。失败非 200，postJson 已透出 {error} 消息）
  // ---------------------------------------------------------------------------

  /** legado 请求体拼接：sourceJson 由调用方保证为合法书源 JSON 原样嵌入，
   * 其余字符串字段经 JSON.stringify 转义。 */
  private legadoBody(sourceJson: string, extra: string): string {
    return `{"source":${this.legadoSourceWithLogin(sourceJson)}${extra}}`;
  }

  /** 书源请求体注入登录 Cookie：有登录态时把 Cookie 合并进 source.header
   *  （header 为 JSON 字符串/对象/分行文本三种写法均兼容），全链路（搜索/发现/
   *  详情/目录/正文）统一生效；无登录态原样返回，避免无谓字符串改写。 */
  private legadoSourceWithLogin(sourceJson: string): string {
    const rec: Record<string, Object> | null = fqParseObject(sourceJson);
    if (rec === null) {
      return sourceJson;
    }
    const sourceUrl: string = typeof rec['bookSourceUrl'] === 'string' ? rec['bookSourceUrl'] : '';
    const cookie: string = FqLegadoLogin.cookieOf(sourceUrl);
    if (cookie.length === 0) {
      return sourceJson;
    }
    const existing: Object | undefined = rec['header'];
    let headerText: string = '';
    if (typeof existing === 'string') {
      headerText = existing;
    }
    const headerMap: Record<string, string> = {};
    if (headerText.trim().length > 0) {
      const parsed: Record<string, Object> | null = fqParseObject(headerText.trim());
      if (parsed !== null) {
        for (const key of Object.keys(parsed)) {
          const value: Object | undefined = parsed[key];
          if (typeof value === 'string') {
            headerMap[key] = value;
          }
        }
      } else {
        // 分行 "Key: Value" 文本写法
        for (const line of headerText.split('\n')) {
          const trimmed: string = line.trim();
          const sep: number = trimmed.indexOf(':');
          if (sep > 0) {
            headerMap[trimmed.substring(0, sep).trim()] = trimmed.substring(sep + 1).trim();
          }
        }
      }
    }
    headerMap['Cookie'] = cookie;
    rec['header'] = JSON.stringify(headerMap);
    return JSON.stringify(rec);
  }

  /** 取消在途请求（fq.cancel → 后端 499；requestId 为空或已结算时无副作用）。 */
  public cancelRequest(requestId: string): void {
    if (requestId.length === 0) {
      return;
    }
    try {
      fq.cancel(requestId);
    } catch (error) {
      // 请求已结算/未注册：忽略
    }
  }

  /** 重开某个 legado HTTP 聚合搜索 tag：清掉取消标记（新一轮搜索前调用）。 */
  public resetLegadoHttpTag(tag: string): void {
    if (tag.length === 0) {
      return;
    }
    this.legadoHttpCancelled.delete(tag);
  }

  /** 中止某个 tag 下全部在途 legado 搜索 HTTP（离开页面/切源时停止后台请求）。 */
  public cancelLegadoHttpTag(tag: string): void {
    if (tag.length === 0) {
      return;
    }
    this.legadoHttpCancelled.add(tag);
    const clients: http.HttpRequest[] | undefined = this.legadoHttpClients.get(tag);
    if (clients !== undefined) {
      for (const client of clients) {
        try {
          client.destroy();
        } catch (error) {
          // 已销毁忽略
        }
      }
    }
    this.legadoHttpClients.delete(tag);
  }

  /** legado 书源搜索（/api/v1/legado/search；page 1 起）。
   *  requestId 由调用方传入时可用于 cancelRequest 中断在途请求（离开页面时止损）。 */
  public async legadoSearch(sourceJson: string, key: string, page: number,
    requestId: string = ''): Promise<FqLegadoSearchBook[]> {
    const body: string = this.legadoBody(sourceJson,
      `,"key":${JSON.stringify(key)},"page":${page < 1 ? 1 : page}`);
    const payload: Record<string, Object> =
      await this.postJson(requestId.length > 0 ? requestId : this.nextRequestId(),
        '/api/v1/legado/search', body);
    return fqParseLegadoSearchBooks(payload);
  }

  /**
   * 书源聚合搜索（单源）：loopback HTTP 直连本地后端（@ohos.net.http → 后端
   * HTTP 服务，与 NAPI 同一 dispatcher），绕开 fq.request 的 napi 异步线程——
   * 每个 NAPI 在途请求占一个 libuv 线程、池深仅 4，是聚合搜索并发的真正瓶颈；
   * HTTP 路由由 rust tokio 全异步处理，十几路并发无压力。超时收紧到 10s：
   * 死源快速失败。响应语义与 postJson 一致（非 200 透出后端 error 消息）。
   */
  public async legadoSearchHttp(sourceJson: string, key: string, page: number,
    timeoutMs: number = FQ_LEGADO_SEARCH_TIMEOUT_MS,
    cancelTag: string = ''): Promise<FqLegadoSearchBook[]> {
    const base: string = this.baseUrlValue;
    if (base.length === 0) {
      throw new FqRequestError('本地后端未就绪', -1);
    }
    if (cancelTag.length > 0 && this.legadoHttpCancelled.has(cancelTag)) {
      throw new FqRequestError('已取消', -1);
    }
    const body: string = this.legadoBody(sourceJson,
      `,"key":${JSON.stringify(key)},"page":${page < 1 ? 1 : page}`);
    const header: Record<string, string> = { 'Content-Type': 'application/json' };
    const options: http.HttpRequestOptions = {
      method: http.RequestMethod.POST,
      expectDataType: http.HttpDataType.STRING,
      header: header,
      extraData: body,
      connectTimeout: 5000,
      readTimeout: timeoutMs,
    };
    const client: http.HttpRequest = http.createHttp();
    if (cancelTag.length > 0) {
      let list: http.HttpRequest[] | undefined = this.legadoHttpClients.get(cancelTag);
      if (list === undefined) {
        list = [];
        this.legadoHttpClients.set(cancelTag, list);
      }
      list.push(client);
    }
    try {
      const resp: http.HttpResponse = await client.request(`${base}/api/v1/legado/search`, options);
      if (cancelTag.length > 0 && this.legadoHttpCancelled.has(cancelTag)) {
        throw new FqRequestError('已取消', -1);
      }
      const text: string = typeof resp.result === 'string' ? resp.result : '';
      if (resp.responseCode !== 200) {
        const errPayload: Record<string, Object> | null = fqParseObject(text);
        const errorRaw: Object | undefined = errPayload !== null ? errPayload['error'] : undefined;
        if (typeof errorRaw === 'string' && errorRaw.length > 0) {
          throw new FqRequestError(errorRaw, resp.responseCode);
        }
        throw new FqRequestError(`后端错误(${resp.responseCode})`, resp.responseCode);
      }
      const payload: Record<string, Object> | null = fqParseObject(text);
      if (payload === null) {
        throw new FqRequestError('响应不是有效 JSON', resp.responseCode);
      }
      return fqParseLegadoSearchBooks(payload);
    } finally {
      try {
        client.destroy();
      } catch (error) {
        // 取消时已销毁
      }
      if (cancelTag.length > 0) {
        const list: http.HttpRequest[] | undefined = this.legadoHttpClients.get(cancelTag);
        if (list !== undefined) {
          const pos: number = list.indexOf(client);
          if (pos >= 0) {
            list.splice(pos, 1);
          }
        }
      }
    }
  }

  /** legado 书源发现页（/api/v1/legado/explore；url 为分类地址，page 1 起）。
   *  requestId 由调用方传入时可用于 cancelRequest 中断在途请求（离开页面时止损）。 */
  public async legadoExplore(sourceJson: string, url: string, page: number,
    requestId: string = ''): Promise<FqLegadoSearchBook[]> {
    const body: string = this.legadoBody(sourceJson,
      `,"url":${JSON.stringify(url)},"page":${page < 1 ? 1 : page}`);
    const payload: Record<string, Object> =
      await this.postJson(requestId.length > 0 ? requestId : this.nextRequestId(),
        '/api/v1/legado/explore', body);
    return fqParseLegadoSearchBooks(payload);
  }

  /** legado 书源发现页分类列表（/api/v1/legado/exploreKinds）。
   *  requestId 由调用方传入时可用于 cancelRequest 中断在途请求；
   *  timeoutMs 可收紧（调试探测传短超时，避免死源长时间占用）。 */
  public async legadoExploreKinds(sourceJson: string,
    requestId: string = '', timeoutMs: number = REQUEST_TIMEOUT_MS): Promise<FqLegadoExploreKind[]> {
    const payload: Record<string, Object> = await this.postJson(
      requestId.length > 0 ? requestId : this.nextRequestId(),
      '/api/v1/legado/exploreKinds', this.legadoBody(sourceJson, ''), timeoutMs);
    return fqParseLegadoExploreKinds(payload);
  }

  /** legado 书籍详情（/api/v1/legado/bookInfo；bookJson 为搜索结果条目 JSON 上下文）。
   *  timeoutMs 可收紧（书源调试全链探测传短超时）。 */
  public async legadoBookInfo(sourceJson: string, bookJson: string,
    timeoutMs: number = REQUEST_TIMEOUT_MS): Promise<FqLegadoBook> {
    const body: string = this.legadoBody(sourceJson, `,"book":${bookJson}`);
    const payload: Record<string, Object> =
      await this.postJson(this.nextRequestId(), '/api/v1/legado/bookInfo', body, timeoutMs);
    return fqParseLegadoBook(payload);
  }

  /** legado 目录（/api/v1/legado/toc；后端自动跟进目录分页，超时放宽到 60s）。 */
  public async legadoToc(sourceJson: string, bookJson: string,
    timeoutMs: number = LEGADO_TOC_CONTENT_TIMEOUT_MS): Promise<FqLegadoToc> {
    const body: string = this.legadoBody(sourceJson, `,"book":${bookJson}`);
    const payload: Record<string, Object> = await this.postJson(
      this.nextRequestId(), '/api/v1/legado/toc', body, timeoutMs);
    return fqParseLegadoToc(payload);
  }

  /** legado 章节正文（/api/v1/legado/content；后端自动拼接正文分页并剥重复标题，超时放宽到 60s）。 */
  public async legadoContent(sourceJson: string, bookJson: string, chapterJson: string,
    timeoutMs: number = LEGADO_TOC_CONTENT_TIMEOUT_MS): Promise<string> {
    const body: string = this.legadoBody(sourceJson,
      `,"book":${bookJson},"chapter":${chapterJson}`);
    const payload: Record<string, Object> = await this.postJson(
      this.nextRequestId(), '/api/v1/legado/content', body, timeoutMs);
    return fqParseLegadoContent(payload);
  }

  /** 旧版搜索（/api/search，页码分页：offset=(page-1)*9）。 */
  public async searchTabsPaged(query: string, page: number): Promise<FqSearchTab[]> {
    const encoded: string = `source=${encodeURIComponent('番茄')}&query=${encodeURIComponent(query)}`
      + `&page=${page < 1 ? 1 : page}`;
    const payload: Record<string, Object> = await this.getJson('/api/search', encoded);
    return fqParseSearchTabs(payload, 0);
  }

  /**
   * 官方分类页原始载荷（/api/v1/category，代理 /reading/bookapi/new_category/front/v）。
   * category_tab 恒传 1：切频道参数对设备身份不生效（探针实证），一份男频词表即可。
   */
  public categoryFront(categoryTab: number): Promise<Record<string, Object>> {
    const query: string = `category_tab=${categoryTab < 0 ? 0 : categoryTab}`;
    return this.getJson('/api/v1/category', query);
  }

  /** 书籍详情（/api/detail）。 */
  public async bookDetail(bookId: string, tab: string): Promise<FqBookDetail> {
    const query: string = `source=${encodeURIComponent('番茄')}&book_id=${encodeURIComponent(bookId)}`
      + `&tab=${encodeURIComponent(tab)}`;
    const payload: Record<string, Object> = await this.getJson('/api/detail', query);
    return fqParseBookDetail(payload);
  }

  /** 作者主页 + 全部作品（/api/v1/authors/{id}，作品取自 author_book_info）。 */
  public async authorProfile(authorId: string): Promise<FqAuthorProfile> {
    const payload: Record<string, Object> =
      await this.getJson(`/api/v1/authors/${encodeURIComponent(authorId)}`, '');
    return fqParseAuthorProfile(payload);
  }

  /** 书评一页 + 头部计数（/api/v1/books/{id}/comments，count/offset 分页）。
   *  详情页预览传 FQ_SHORT_TIMEOUT_MS；评论面板翻页保持默认 20s。 */
  public async bookComments(bookId: string, count: number, offset: number,
    timeoutMs: number = REQUEST_TIMEOUT_MS): Promise<FqBookCommentPage> {
    const query: string = `count=${count < 1 ? 10 : count}&offset=${offset < 0 ? 0 : offset}`;
    const payload: Record<string, Object> =
      await this.getJson(`/api/v1/books/${encodeURIComponent(bookId)}/comments`, query, timeoutMs);
    return fqParseBookComments(payload);
  }

  /**
   * 短剧弹幕一页（/api/v1/videos/{vid}/danmaku，官方 DanmakuRequestHelper）：
   * vid 为当前集 id（group_id），seriesId 进 series_id；时间单位毫秒，cursor 续拉。
   */
  public async videoDanmaku(vid: string, seriesId: string, startOffsetMs: number,
    itemDurationSec: number, cursor: string): Promise<FqDanmakuPage> {
    const query: string = `series_id=${encodeURIComponent(seriesId)}`
      + `&start_offset_time=${startOffsetMs < 0 ? 0 : startOffsetMs}`
      + `&playlet_item_duration=${itemDurationSec < 0 ? 0 : itemDurationSec}`
      + (cursor.length > 0 ? `&cursor=${encodeURIComponent(cursor)}` : '');
    const payload: Record<string, Object> =
      await this.getJson(`/api/v1/videos/${encodeURIComponent(vid)}/danmaku`, query, FQ_SHORT_TIMEOUT_MS);
    return fqParseDanmaku(payload);
  }

  /**
   * 短剧当前集弹幕窗口一页（/api/v1/videos/{vid}/danmaku，官方 DanmakuRequestHelper）：
   * 上游按 30s 窗口实时分页（playlet_item_duration=0 只吐 [0,30s) 窗口且逐次采样），
   * 仅适合浮层随播放位置轮询，不能当评论全量列表用；
   * vid 为当前集 id（group_id），seriesId 进 series_id，cursor 为不透明续拉串。
   */
  public async episodeComments(vid: string, seriesId: string,
    cursor: string): Promise<FqEpisodeCommentPage> {
    const query: string = `series_id=${encodeURIComponent(seriesId)}`
      + '&start_offset_time=0&playlet_item_duration=0'
      + (cursor.length > 0 ? `&cursor=${encodeURIComponent(cursor)}` : '');
    const payload: Record<string, Object> =
      await this.getJson(`/api/v1/videos/${encodeURIComponent(vid)}/danmaku`, query);
    return fqParseEpisodeComments(payload);
  }

  /**
   * 红果弹幕源映射（/api/v1/hongguo/map）：番茄剧名 → 红果剧
   * （hongguo_series_id + vids 按集对位）。matched=false 为未匹配，
   * 播放页保持番茄弹幕源；请求异常由调用方静默回退。
   */
  public async hongguoMap(seriesId: string, title: string): Promise<FqHongguoMap> {
    const query: string = `series_id=${encodeURIComponent(seriesId)}`
      + `&title=${encodeURIComponent(title)}`;
    const payload: Record<string, Object> =
      await this.getJson('/api/v1/hongguo/map', query, FQ_SHORT_TIMEOUT_MS);
    return fqParseHongguoMap(payload);
  }

  /**
   * 红果弹幕一页（/api/v1/hongguo/danmaku，响应结构与番茄弹幕同构，
   * fqParseDanmaku 直接解析）：seriesId/vid 为 hongguoMap 映射出的红果 id，
   * 时间单位与番茄弹幕一致（start 毫秒 / duration 秒），
   * cursor 为上页 common_list_info.cursor 续拉串（首页空串，不传则弹幕稀疏）。
   */
  public async hongguoDanmaku(seriesId: string, vid: string, startOffsetMs: number,
    itemDurationSec: number, cursor: string = ''): Promise<FqDanmakuPage> {
    const query: string = `series_id=${encodeURIComponent(seriesId)}`
      + `&vid=${encodeURIComponent(vid)}`
      + `&start_offset_time=${startOffsetMs < 0 ? 0 : startOffsetMs}`
      + `&playlet_item_duration=${itemDurationSec < 0 ? 0 : itemDurationSec}`
      + (cursor.length > 0 ? `&cursor=${encodeURIComponent(cursor)}` : '');
    const payload: Record<string, Object> =
      await this.getJson('/api/v1/hongguo/danmaku', query, FQ_SHORT_TIMEOUT_MS);
    return fqParseDanmaku(payload);
  }

  /**
   * 红果原生内容源（/api/v1/hongguo/native/*，Go 核心 libduanju_core.so
   * 透传，设计文档 docs/go-hongguo-integration.md）：响应为 Go data
   * 原样 JSON，解析模型随 UI 接入另行定义；瞬时错误（429/5xx/超时）
   * 经 getJsonRetryable 静默重试。首次调用触发 Go 核心懒加载
   * （dlopen + initialize），稍慢属预期。
   */
  public hongguoNativeBoards(): Promise<Record<string, Object>> {
    return this.getJsonRetryable('/api/v1/hongguo/native/boards', '');
  }

  /** 红果分类页/频道流：source 传 'hongguo'，category 见 categories 端点。 */
  public hongguoNativeCatalog(source: string, category: string, page: number = 1,
    query: string = '', force: boolean = false): Promise<Record<string, Object>> {
    const q: string = `source=${encodeURIComponent(source)}`
      + `&category=${encodeURIComponent(category)}`
      + `&page=${page < 1 ? 1 : page}`
      + (query.length > 0 ? `&query=${encodeURIComponent(query)}` : '')
      + (force ? '&force=1' : '');
    return this.getJsonRetryable('/api/v1/hongguo/native/catalog', q);
  }

  /** 红果分类目录。 */
  public hongguoNativeCategories(source: string,
    force: boolean = false): Promise<Record<string, Object>> {
    const q: string = `source=${encodeURIComponent(source)}` + (force ? '&force=1' : '');
    return this.getJsonRetryable('/api/v1/hongguo/native/categories', q);
  }

  /** 红果榜单内容：board 取 boards 端点返回的榜单 id，page 1 起。 */
  public hongguoNativeRankings(board: string, page: number = 1,
    force: boolean = false): Promise<Record<string, Object>> {
    const q: string = `board=${encodeURIComponent(board)}`
      + `&page=${page < 1 ? 1 : page}`
      + (force ? '&force=1' : '');
    return this.getJsonRetryable('/api/v1/hongguo/native/rankings', q);
  }

  /** 红果推荐流：category 为推荐频道 genre；command='more' 翻页。 */
  public hongguoNativeRecommendations(category: string, force: boolean = false,
    command: string = ''): Promise<Record<string, Object>> {
    const q: string = `category=${encodeURIComponent(category)}`
      + (force ? '&force=1' : '')
      + (command.length > 0 ? `&command=${encodeURIComponent(command)}` : '');
    return this.getJsonRetryable('/api/v1/hongguo/native/recommendations', q);
  }

  /** 红果搜索联想。 */
  public hongguoNativeSuggestions(query: string): Promise<Record<string, Object>> {
    return this.getJsonRetryable('/api/v1/hongguo/native/suggestions',
      `query=${encodeURIComponent(query)}`);
  }

  /** 红果剧详情/章节列表：dramaId 形如 'hongguo:<id>'。 */
  public hongguoNativeDetail(dramaId: string,
    title: string = ''): Promise<Record<string, Object>> {
    const q: string = `drama_id=${encodeURIComponent(dramaId)}`
      + (title.length > 0 ? `&title=${encodeURIComponent(title)}` : '');
    return this.getJsonRetryable('/api/v1/hongguo/native/detail', q);
  }

  /** 红果取流（播放地址/清晰度）：chapterJson 为 detail 响应中章节对象的
   * JSON 串（含取流所需的加密地址），index 为集序号。 */
  public hongguoNativeMedia(dramaId: string, chapterJson: string, index: number,
    quality: number = 0, title: string = '', force: boolean = false): Promise<Record<string, Object>> {
    const q: string = `drama_id=${encodeURIComponent(dramaId)}`
      + `&chapter=${encodeURIComponent(chapterJson)}`
      + `&index=${index < 0 ? 0 : index}`
      + `&quality=${quality < 0 ? 0 : quality}`
      + (title.length > 0 ? `&title=${encodeURIComponent(title)}` : '')
      + (force ? '&force=1' : '');
    return this.getJsonRetryable('/api/v1/hongguo/native/media', q);
  }

  // ---------------------------------------------------------------------------
  // 红果优先双源（健康时串行只发红果；熔断/失败由调用方回退番茄链路）
  // ---------------------------------------------------------------------------

  /** 红果原生请求公共段：熔断期直接抛错（调用方零延迟回退番茄），
   * 成败计入 HgHealth（8s 超时，失败不重试——回退链路即恢复手段）。 */
  private async hongguoHealthRequest(path: string, query: string,
    timeoutMs: number = FQ_HONGGUO_TIMEOUT_MS): Promise<Record<string, Object>> {
    const health: HgHealth = HgHealth.get();
    if (health.shouldBypass(Date.now())) {
      throw new FqRequestError('红果源暂时不可用', 503);
    }
    try {
      const payload: Record<string, Object> = await this.getJson(path, query, timeoutMs);
      health.recordSuccess();
      return payload;
    } catch (error) {
      health.recordFailure(Date.now());
      throw error instanceof Error ? error : new Error(String(error));
    }
  }

  /** 红果原生网格一页（catalog，page 1 起 + hasMore 翻页）；
   * 失败/熔断抛错，调用方回退番茄链路。kind 为条目强制类型（'video'/'manju'）。 */
  public async hongguoGridPage(category: string, page: number,
    kind: string): Promise<FqHongguoGridPage> {
    const query: string = `source=${encodeURIComponent('hongguo')}`
      + `&category=${encodeURIComponent(category)}`
      + `&page=${page < 1 ? 1 : page}`;
    const payload: Record<string, Object> = await this.hongguoHealthRequest(
      '/api/v1/hongguo/native/catalog', query);
    return new FqHongguoGridPage(fqParseHongguoItems(payload, kind), payload['hasMore'] === true);
  }

  /** hg源 landpage 维度分类一页（/api/v1/hongguo/native/discovery?genre=&gender=
   * &theme=&role=&epoch=&sort=&online_time=&page=）：条目为服务端按维度过滤的
   * 结果（无客户端二次过滤）；page 1 附带筛选面板 rows（构建果子源分类树，
   * 兼作果子源可用性探测）。失败/熔断抛错，调用方显错可重试（不回退番茄）。
   * genre：'short_play'（短剧）/'comic_series'（漫剧）；query 为维度参数串
   * （gender/theme/role/epoch/sort/online_time，值已 encodeURIComponent）。 */
  public async hongguoDiscoveryPage(genre: string, query: string, page: number,
    kind: string): Promise<FqHongguoDiscoveryPage> {
    const fullQuery: string = `genre=${encodeURIComponent(genre)}`
      + (query.length > 0 ? `&${query}` : '')
      + `&page=${page < 1 ? 1 : page}`;
    const payload: Record<string, Object> = await this.hongguoHealthRequest(
      '/api/v1/hongguo/native/discovery', fullQuery);
    return fqParseHongguoDiscovery(payload, kind);
  }

  /** 红果原生目录（detail，会话缓存幂等；dramaId 为纯数字 id，内部补
   * 'hongguo:' 前缀）。失败/熔断抛错，调用方回退番茄 directoryChapters。 */
  public async hongguoDramaChapters(dramaId: string,
    title: string = ''): Promise<FqHongguoChapters> {
    const cacheKey: string = `${dramaId}:${title}`;
    const cached: FqHongguoChapters | undefined = this.hongguoDetailCache.get(cacheKey);
    if (cached !== undefined) {
      return cached;
    }
    const query: string = `drama_id=${encodeURIComponent(`hongguo:${dramaId}`)}`
      + (title.length > 0 ? `&title=${encodeURIComponent(title)}` : '');
    const payload: Record<string, Object> = await this.hongguoHealthRequest(
      '/api/v1/hongguo/native/detail', query);
    const chapters: FqHongguoChapters = fqParseHongguoChapters(payload);
    if (chapters.chapters.length === 0) {
      throw new FqRequestError('暂无剧集', 502);
    }
    if (this.hongguoDetailCache.size >= FQ_HONGGUO_DETAIL_CACHE_MAX) {
      const oldestKey: string | undefined = this.hongguoDetailCache.keys().next().value;
      if (oldestKey !== undefined) {
        this.hongguoDetailCache.delete(oldestKey);
      }
    }
    this.hongguoDetailCache.set(cacheKey, chapters);
    return chapters;
  }

  /** 红果取流（同源贯穿：仅红果目录会话调用；失败不跨源回退，调用方重试）。
   * chapterJson 为会话章节串（番茄目录数字 itemId 构建；rawByIndex 快照），
   * qualityHeight 为短边像素（fqHongguoQualityHeight 换算；0 = 默认最高档）；
       * url 为 CDN 直链或 VVC 回退 /src/ 锚定后的绝对地址，mpv 直连。refresh 为播放失败重试专用：
   * 跳过后端 5 分钟取流缓存强制重取（换签名换 CDN 边缘），正常切集不传。 */
  public async hongguoEpisodeSource(dramaId: string, chapterJson: string, index: number,
    qualityHeight: number, title: string = '', refresh: boolean = false): Promise<FqEpisodeSource> {
    const query: string = `drama_id=${encodeURIComponent(`hongguo:${dramaId}`)}`
      + `&chapter=${encodeURIComponent(chapterJson)}`
      + `&index=${index < 0 ? 0 : index}`
      + `&quality=${qualityHeight < 0 ? 0 : qualityHeight}`
      + (FqAppSettingsStore.isVideoHgSignSdk() ? '&sign=sdk' : '')
      + (title.length > 0 ? `&title=${encodeURIComponent(title)}` : '')
      + (refresh ? '&refresh=1' : '');
    const payload: Record<string, Object> = await this.hongguoHealthRequest(
      '/api/v1/hongguo/native/media', query);
    const source: FqEpisodeSource = fqParseHongguoMedia(payload);
    // 全 bvc2（VVC）集后端自动回退代下载：url 为 /src/ 明文相对路径
    // （box 已重写 bvc2→vvi1/vvcC），resourceUrl 锚定成后端绝对地址供
    // mpv 软解；普通编码集 url 仍是 CDN 直链（resourceUrl 原样返回）。
    const url: string = this.resourceUrl(source.url);
    if (!url.startsWith('http://') && !url.startsWith('https://')) {
      throw new FqRequestError('获取播放地址失败', 502);
    }
    return new FqEpisodeSource(url, source.keyHex, source.variants, source.quality);
  }

  /** 红果代下载取流（mode=download，离线缓存/边看边缓存专用）：后端先解析
   *  再整集代下载（CENC 密文 + key sidecar 落 src/），url 为 /src/ 明文本地
   *  相对路径（resourceUrl 锚定后由下载器直存，播放免密钥）。后台下载不走
   *  熔断读门（播放侧熔断时批量下载不整批 503 秒失败），成败仍计入
   *  HgHealth；瞬时失败（429/500/502）按退避静默重试，整链失败才计一次。
   *  重试（调用方传 refresh 或退避重试）带 refresh=1 跳后端 5 分钟取流缓存
   *  强制重取，换签名换 CDN 边缘（对齐听书链路 2026-11-29 的修复模式）。 */
  public async hongguoEpisodeSourceDownload(dramaId: string, chapterJson: string, index: number,
    qualityHeight: number, title: string = '', refresh: boolean = false): Promise<FqEpisodeSource> {
    const baseQuery: string = `drama_id=${encodeURIComponent(`hongguo:${dramaId}`)}`
      + `&chapter=${encodeURIComponent(chapterJson)}`
      + `&index=${index < 0 ? 0 : index}`
      + `&quality=${qualityHeight < 0 ? 0 : qualityHeight}`
      + `&mode=download`
      + (FqAppSettingsStore.isVideoHgSignSdk() ? '&sign=sdk' : '')
      + (title.length > 0 ? `&title=${encodeURIComponent(title)}` : '');
    const health: HgHealth = HgHealth.get();
    let lastError: Error | null = null;
    let source: FqEpisodeSource | null = null;
    let url: string = '';
    for (let attempt: number = 0; attempt <= FQ_HONGGUO_DOWNLOAD_RETRY_DELAYS_MS.length; attempt++) {
      if (attempt > 0) {
        await new Promise<void>((resolve: () => void): void => {
          setTimeout(resolve, FQ_HONGGUO_DOWNLOAD_RETRY_DELAYS_MS[attempt - 1]);
        });
      }
      const query: string = baseQuery + ((refresh || attempt > 0) ? '&refresh=1' : '');
      try {
        const payload: Record<string, Object> = await this.getJson(
          '/api/v1/hongguo/native/media', query, FQ_HONGGUO_DOWNLOAD_TIMEOUT_MS);
        const parsed: FqEpisodeSource = fqParseHongguoMedia(payload);
        const resolved: string = this.resourceUrl(parsed.url);
        if (!resolved.startsWith('http://') && !resolved.startsWith('https://')) {
          throw new FqRequestError('获取播放地址失败', 502);
        }
        source = parsed;
        url = resolved;
        break;
      } catch (error) {
        lastError = error instanceof Error ? error : new Error(String(error));
        const retryable: boolean = error instanceof FqRequestError
          && [429, 500, 502].indexOf(error.statusCode) >= 0;
        if (!retryable) {
          break;
        }
      }
    }
    if (source === null) {
      health.recordFailure(Date.now());
      throw lastError !== null ? lastError : new Error('请求失败');
    }
    health.recordSuccess();
    return new FqEpisodeSource(url, source.keyHex, source.variants, source.quality);
  }

  /** hg源批量预取（mode=prefetch，下载队列暖缓存用）：一次批量 resolve 暖
   * 后端 5 分钟 video_info 缓存，后续各集取流/代下载命中缓存免逐集解析。
   * 后台 fire-and-forget 调用：不走熔断读门、不抛错，失败吞掉记 0。 */
  public async hongguoPrefetch(vids: string[]): Promise<number> {
    if (vids.length === 0) {
      return 0;
    }
    const query: string = `mode=prefetch&vids=${encodeURIComponent(vids.join(','))}`;
    try {
      const payload: Record<string, Object> = await this.getJson(
        '/api/v1/hongguo/native/media', query, FQ_HONGGUO_DOWNLOAD_TIMEOUT_MS);
      const prefetched: Object | undefined = payload['prefetched'];
      return typeof prefetched === 'number' ? prefetched : 0;
    } catch (error) {
      return 0;
    }
  }

  /** 后端播放代下载缓存占用（/api/v1/media_cache）：听书/剧集代下载与
   * VVC 回退落在后端 src/ 的临时媒体（512MB 共享预算自动驱逐），返回
   * 占用字节数；后端未启动 src 目录不存在时返回 0。 */
  public async mediaCacheBytes(): Promise<number> {
    const payload: Record<string, Object> = await this.getJson('/api/v1/media_cache', '');
    const bytes: Object | undefined = payload['bytes'];
    return typeof bytes === 'number' ? bytes : 0;
  }

  /** 清空后端播放代下载缓存（/api/v1/media_cache/clear）：删除 src/ 下
   * 全部代下载临时文件（含 .part 残留），正在播放/下载中的文件自动跳过。 */
  public async mediaCacheClear(): Promise<void> {
    await this.getJson('/api/v1/media_cache/clear', '');
  }

  /**
   * 短剧剧评一页（/api/v1/series/{id}/comments，官方 gx1/m.java:168-181：
   * 播放页评论区即整部剧的评论列表）：sort 1=热门（官方「全部」SmartHot）、
   * 3=最新（TimeDesc，fqapp UgcSort），cursor 续拉（不透明串）；
   * 响应与弹幕列表同形（data_list + common_list_info）；
   * 详情页预览传 timeoutMs=FQ_SHORT_TIMEOUT_MS，面板翻页保持默认。
   */
  public async seriesComments(seriesId: string, cursor: string, sort: number = FQ_COMMENT_SORT_HOT,
    timeoutMs: number = REQUEST_TIMEOUT_MS): Promise<FqEpisodeCommentPage> {
    const safeSort: number = sort === FQ_COMMENT_SORT_LATEST ? FQ_COMMENT_SORT_LATEST : FQ_COMMENT_SORT_HOT;
    const query: string = `sort=${safeSort}&count=20`
      + (cursor.length > 0 ? `&cursor=${encodeURIComponent(cursor)}` : '');
    const payload: Record<string, Object> =
      await this.getJson(`/api/v1/series/${encodeURIComponent(seriesId)}/comments`, query, timeoutMs);
    return fqParseEpisodeComments(payload);
  }

  /**
   * 书评最新一页（/api/v1/books/{id}/reviews，commentapi 评论列表 API：
   * 与剧评同族接口，sort=3 TimeDesc 最新排序，cursor 续拉）：
   * 热门排序走 bookComments（legacy 端点 count/offset），本方法仅承接「最新」；
   * 响应与剧评同形（data_list + common_list_info），fqParseEpisodeComments 直接解析。
   */
  public async bookCommentsLatest(bookId: string, cursor: string,
    timeoutMs: number = REQUEST_TIMEOUT_MS): Promise<FqEpisodeCommentPage> {
    const query: string = 'sort=3&count=20'
      + (cursor.length > 0 ? `&cursor=${encodeURIComponent(cursor)}` : '');
    const payload: Record<string, Object> =
      await this.getJson(`/api/v1/books/${encodeURIComponent(bookId)}/reviews`, query, timeoutMs);
    return fqParseEpisodeComments(payload);
  }

  /**
   * 短剧关联原著（/api/v1/series/{id}，官方播放页底部 BottomRelateBookView 数据源）。
   * 上游信封多形态（对齐 fqapp 08ac59ab）：桥接形态 data.video_relate_book 直挂，
   * 新信封按视频 ID 分桶，fqParseSeriesRelateBook 按 seriesId 定位。剧无原著
   * 关联返回 null；装饰性数据，异常由调用方静默降级。
   */
  public async seriesRelateBook(seriesId: string): Promise<FqSeriesRelateBook | null> {
    const payload: Record<string, Object> =
      await this.getJson(`/api/v1/series/${encodeURIComponent(seriesId)}`, '', FQ_SHORT_TIMEOUT_MS);
    return fqParseSeriesRelateBook(payload, seriesId);
  }

  /**
   * 同系列剧（/api/v1/series/{id}/related，官方 scene=10 lo3/f.java 的
   * data[0].video_data）。无同系列关联返回空列表；解析规则见
   * fqParseRelatedSeries（去重当前剧、content_type 白名单、不可播仍展示）。
   */
  public async relatedSeries(seriesId: string): Promise<FqRelatedSeries[]> {
    const payload: Record<string, Object> = await this.getJson(
      `/api/v1/series/${encodeURIComponent(seriesId)}/related`, '', FQ_SHORT_TIMEOUT_MS);
    return fqParseRelatedSeries(payload, seriesId);
  }

  /** 章段评计数原始载荷（/api/v1/chapters/{itemId}/reviews?comment_source=3）：
   *  60s 短缓存 + 在途去重——阅读页进章提前预热与 fetchIdeaCounts 共用同一往返，
   *  网络请求与正文拉取/字体注册重叠；失败照旧抛错由调用方决定降级。 */
  public chapterReviewsPayload(itemId: string): Promise<Record<string, Object>> {
    const cached: FqChapterReviewsCacheEntry | undefined = this.chapterReviewsCache.get(itemId);
    if (cached !== undefined) {
      if (Date.now() - cached.ts < CHAPTER_REVIEWS_TTL_MS) {
        return Promise.resolve(cached.payload);
      }
      this.chapterReviewsCache.delete(itemId);
    }
    const inflight: Promise<Record<string, Object>> | undefined = this.chapterReviewsInflight.get(itemId);
    if (inflight !== undefined) {
      return inflight;
    }
    const task: Promise<Record<string, Object>> = this.loadChapterReviewsPayload(itemId);
    this.chapterReviewsInflight.set(itemId, task);
    return task;
  }

  /** 实际拉取章段评计数载荷并落短缓存；finally 保证在途表清理（失败同样复位以便重试）。 */
  private async loadChapterReviewsPayload(itemId: string): Promise<Record<string, Object>> {
    try {
      const payload: Record<string, Object> = await this.getJson(
        `/api/v1/chapters/${encodeURIComponent(itemId)}/reviews`, 'comment_source=3', FQ_SHORT_TIMEOUT_MS);
      if (this.chapterReviewsCache.size >= CHAPTER_REVIEWS_CACHE_MAX) {
        this.chapterReviewsCache.clear();
      }
      const entry: FqChapterReviewsCacheEntry = { payload: payload, ts: Date.now() };
      this.chapterReviewsCache.set(itemId, entry);
      return payload;
    } finally {
      this.chapterReviewsInflight.delete(itemId);
    }
  }

  /** 章段评气泡计数（基于 chapterReviewsPayload 的短缓存/在途去重，data.data 按段 map）；
   *  paraIdx[i] 为第 i 个展示段对应的上游段 id（-1 无标记恒 0）；
   *  装饰性数据，失败返回全 0。 */
  public async chapterIdeaCounts(itemId: string, paraIdx: number[]): Promise<number[]> {
    try {
      const payload: Record<string, Object> = await this.chapterReviewsPayload(itemId);
      return fqParseChapterIdeaCounts(payload, paraIdx);
    } catch (error) {
      const counts: number[] = [];
      for (let index: number = 0; index < paraIdx.length; index++) {
        counts.push(0);
      }
      return counts;
    }
  }

  /**
   * 评论接口业务码校验：code 非 0/200（如上游瞬断 code=100）直接抛错，
   * 避免 parser 把异常载荷静默解析成空页、被 UI 当成「暂无评论」。
   */
  private ensureCommentBizOk(payload: Record<string, Object>, what: string = ''): void {
    const code: Object | undefined = payload['code'];
    let ok: boolean = false;
    if (typeof code === 'number') {
      ok = code === 0 || code === 200;
    } else if (typeof code === 'string') {
      ok = code === '0' || code === '200';
    }
    if (!ok) {
      // 排障：code 缺失/异常时把上游载荷首段落日志（不含正文用户信息之外的内容）
      let brief: string = '';
      try {
        brief = JSON.stringify(payload);
      } catch (error) {
        brief = '';
      }
      if (brief.length > 800) {
        brief = brief.substring(0, 800);
      }
      hilog.warn(0x0001, 'FqBackend', `comments biz failed ${what} payload=${brief}`);
      throw new FqRequestError(`评论服务暂时不可用（code=${code}），请重试`, 0);
    }
  }

  /**
   * 某段段评一页（/api/v1/books/{bookId}/reviews 段评配方，fqapp paragraphComments）：
   * group_id=章节 itemId、group_type=15、server_channel=38（43 官方值恒空、39 仅部分书命中）、
   * item_version 必传（目录 version）；cursor 为上页 common_list_info.cursor 数字串（首页空）。
   */
  public async paragraphComments(bookId: string, itemId: string, itemVersion: string,
    paraIndex: number, count: number, cursor: string): Promise<FqParagraphCommentPage> {
    let query: string = `book_id=${encodeURIComponent(bookId)}`
      + `&group_id=${encodeURIComponent(itemId)}`
      + `&group_type=15&comment_source=2&comment_type=1&server_channel=38`
      + `&para_index=${paraIndex}`
      + `&item_version=${encodeURIComponent(itemVersion)}`
      + `&count=${count < 1 ? 20 : count}`;
    if (cursor.length > 0) {
      query += `&cursor=${encodeURIComponent(cursor)}`;
    }
    const payload: Record<string, Object> =
      await this.getJson(`/api/v1/books/${encodeURIComponent(bookId)}/reviews`, query);
    this.ensureCommentBizOk(payload, `paragraph book=${bookId} item=${itemId} para=${paraIndex}`);
    const page: FqParagraphCommentPage = fqParseParagraphCommentPage(payload);
    hilog.info(0x0001, 'FqBackend',
      `paragraphComments ver=${itemVersion} para=${paraIndex} code=${payload['code']} n=${page.comments.length} total=${page.totalCount} more=${page.hasMore}`);
    return page;
  }

  /**
   * 章末章评聚合信息（/api/v1/chapters/{itemId}/reviews?comment_source=3 的
   * 最大段键桶，官方端章评入口；业务码非 0/200 抛错由调用方处理）。
   */
  public async chapterIdeaMeta(itemId: string): Promise<FqChapterIdeaMeta> {
    const payload: Record<string, Object> = await this.getJson(
      `/api/v1/chapters/${encodeURIComponent(itemId)}/reviews`, 'comment_source=3');
    this.ensureCommentBizOk(payload, `ideaMeta item=${itemId}`);
    return fqParseChapterIdeaMeta(payload);
  }

  /**
   * 章评一页（/api/v1/books/{bookId}/reviews 段评配方 + 章末聚合段键 para_index）：
   * group_id=章节 itemId、group_type=15、comment_source=2、comment_type=1、
   * server_channel=38、item_version 必传；cursor 为上页 common_list_info.cursor 数字串。
   */
  public async chapterComments(bookId: string, itemId: string, itemVersion: string,
    paraIndex: number, count: number, cursor: string): Promise<FqBookCommentPage> {
    let query: string = `book_id=${encodeURIComponent(bookId)}`
      + `&group_id=${encodeURIComponent(itemId)}`
      + `&group_type=15&comment_source=2&comment_type=1&server_channel=38`
      + `&para_index=${paraIndex}`
      + `&item_version=${encodeURIComponent(itemVersion)}`
      + `&count=${count < 1 ? 20 : count}`;
    if (cursor.length > 0) {
      query += `&cursor=${encodeURIComponent(cursor)}`;
    }
    const payload: Record<string, Object> =
      await this.getJson(`/api/v1/books/${encodeURIComponent(bookId)}/reviews`, query);
    this.ensureCommentBizOk(payload, `chapter book=${bookId} item=${itemId} para=${paraIndex}`);
    const page: FqBookCommentPage = fqParseChapterCommentPage(payload);
    hilog.info(0x0001, 'FqBackend',
      `chapterComments ver=${itemVersion} para=${paraIndex} code=${payload['code']} n=${page.comments.length} total=${page.totalCount}`);
    return page;
  }

  /**
   * 评论回复一页（/api/v1/comments/{commentId}/replies，对齐 fqapp commentReplies）：
   * comment_id / group_id / book_id 三参必填；段评/章评/书评/漫评均 group_id=bookId
   * （fqapp 段评回复实证）；cursor 为上游游标续拉（响应 common_list_info.cursor，空串拉首屏），
   * count 为单页条数（上游单页有上限，翻页靠游标推进，勿靠加大 count）。
   */
  public async commentReplies(commentId: string, groupId: string, bookId: string,
    count: number = 20, cursor: string = ''): Promise<FqCommentReplyPage> {
    const query: string = `comment_id=${encodeURIComponent(commentId)}`
      + `&group_id=${encodeURIComponent(groupId)}`
      + `&book_id=${encodeURIComponent(bookId)}`
      + `&count=${count < 1 ? 20 : count}`
      + (cursor.length > 0 ? `&cursor=${encodeURIComponent(cursor)}` : '');
    const payload: Record<string, Object> = await this.getJson(
      `/api/v1/comments/${encodeURIComponent(commentId)}/replies`, query);
    this.ensureCommentBizOk(payload, `replies cid=${commentId}`);
    const page: FqCommentReplyPage = fqParseCommentReplies(payload);
    hilog.info(0x0001, 'FqBackend',
      `commentReplies cid=${commentId} code=${payload['code']} n=${page.replies.length} total=${page.totalCount} more=${page.hasMore}`);
    return page;
  }

  /**
    * 短剧剧评回复一页（/api/v1/series/{sid}/comments/{cid}/replies，官方
    * playlet/detail/page/content/y.java:161-165：group_id=series_id、group_type=1、
    * comment_type=2、comment_source=501，cursor 续拉）——与书评回复（comment_source=502、
    * group_type=15）分属不同评论体系，端点与参数均不能复用；响应同 reply_list 形状。
    */
  public async seriesCommentReplies(seriesId: string, commentId: string, cursor: string,
    count: number = 50): Promise<FqCommentReplyPage> {
    const query: string = `count=${count < 1 ? 50 : count > 50 ? 50 : count}`
      + (cursor.length > 0 ? `&cursor=${encodeURIComponent(cursor)}` : '');
    const payload: Record<string, Object> = await this.getJson(
      `/api/v1/series/${encodeURIComponent(seriesId)}/comments/${encodeURIComponent(commentId)}/replies`,
      query);
    this.ensureCommentBizOk(payload, `seriesReplies sid=${seriesId}`);
    const page: FqCommentReplyPage = fqParseCommentReplies(payload);
    hilog.info(0x0001, 'FqBackend',
      `seriesCommentReplies sid=${seriesId} cid=${commentId} code=${payload['code']} n=${page.replies.length} total=${page.totalCount} more=${page.hasMore}`);
    return page;
  }

  /**
   * 排行榜目录（藏于 novel homepage tab_type=2 载荷）。
   * 30s 内存 TTL：每次进排行榜页必拉，短缓存内直接复用。
   */
  public async rankCatalog(): Promise<FqRankCatalog> {
    const now: number = Date.now();
    if (this.rankCatalogValue !== null && now - this.rankCatalogCachedAtMs < RANK_CATALOG_TTL_MS) {
      return this.rankCatalogValue;
    }
    const payload: Record<string, Object> = await this.getJson('/api/v1/recommend/homepage', 'tab_type=2&offset=0');
    const catalog: FqRankCatalog = fqParseRankCatalog(payload);
    this.rankCatalogValue = catalog;
    this.rankCatalogCachedAtMs = now;
    return catalog;
  }

  /**
   * 榜单一页（/api/v1/rank/{rankId}）。
   * @param algo rank_algo（algo_type）。
   * @param categoryId rank_sub_info_id。
   * @param offset 已加载条数（服务端续拉游标）。
   * @param startAt 第一名的名次（首页 1）。
   * @param genreTab 剧集榜上游 genre_tab（短剧 4 / 漫剧 5）；0 = 不传（后端默认 2 小说）。
   * @param forcedKind 剧集榜条目强制类型（'video'/'manju'）；空 = 自动推断。
   */
  public async rankBoard(rankId: string, algo: number, categoryId: number, offset: number,
    startAt: number, genreTab: number, forcedKind: string): Promise<FqRankBoard> {
    let query: string = `algo_type=${algo}&rank_sub_info_id=${categoryId}`;
    if (offset > 0) {
      query = `${query}&offset=${offset}`;
    }
    if (genreTab > 0) {
      query = `${query}&genre_tab=${genreTab}`;
    }
    const payload: Record<string, Object> =
      await this.getJson(`/api/v1/rank/${encodeURIComponent(rankId)}`, query);
    return fqParseRankBoard(payload, startAt, forcedKind);
  }

  /** 目录章节（/api/directory，多卷平铺）。 */
  public async directoryChapters(bookId: string, tab: string): Promise<FqChapter[]> {
    const query: string = `source=${encodeURIComponent('番茄')}&book_id=${encodeURIComponent(bookId)}`
      + `&tab=${encodeURIComponent(tab)}`;
    const payload: Record<string, Object> = await this.getJsonRetryable('/api/directory', query);
    const chapters: FqChapter[] = fqParseDirectory(payload);
    let versioned: number = 0;
    for (const chapter of chapters) {
      if (chapter.version.length > 0) {
        versioned++;
      }
    }
    hilog.info(0x0001, 'FqBackend', `directoryChapters n=${chapters.length} versioned=${versioned}`);
    return chapters;
  }

  /**
   * 剧集可播放流（/api/content，ohos 不带 mode → 后端 c1 整集下载解密后
   * loopback /src/ Range 供流，mpv 拉明文无需 key_hex 解密）。
   * quality 为用户选定的清晰度档名（空 = 默认最高档）：后端命中 variants
   * 档时按该档取流，并以 quality 回显实际起播档。
   * 相对路径由 resourceUrl 锚定；锚定后仍非 http(s) 视为失败。
   */
  public async episodeSource(itemId: string, tab: string, quality: string = ''): Promise<FqEpisodeSource> {
    let query: string = `source=${encodeURIComponent('番茄')}&item_id=${encodeURIComponent(itemId)}`
      + `&tab=${encodeURIComponent(tab)}`;
    if (quality.length > 0) {
      query = `${query}&quality=${encodeURIComponent(quality)}`;
    }
    const payload: Record<string, Object> = await this.getJsonRetryable('/api/content', query, 1);
    const source: FqEpisodeSource = fqParseEpisodeSource(payload);
    const url: string = this.resourceUrl(source.url);
    if (!url.startsWith('http://') && !url.startsWith('https://')) {
      throw new Error('获取播放地址失败');
    }
    const variants: FqEpisodeVariant[] = [];
    for (const variant of source.variants) {
      const variantUrl: string = this.resourceUrl(variant.url);
      if (variantUrl.startsWith('http://') || variantUrl.startsWith('https://')) {
        variants.push(new FqEpisodeVariant(variant.name, variantUrl, variant.keyHex, variant.height));
      }
    }
    return new FqEpisodeSource(url, source.keyHex, variants, source.quality);
  }

  /**
    * 剧集可播放流（流式直连，对齐 fqapp 恒带 mode=stream）：后端只解析
    * CDN 直链与 CENC key_hex 不代下载，客户端 mpv 带 decryption_key
    * 边下边解密秒开；URL 锚定与校验同 episodeSource。
    * key_hex 可为空（明文档），此时 mpv 按明文直读。
    */
  public async episodeSourceStream(itemId: string, tab: string, quality: string = ''): Promise<FqEpisodeSource> {
    let query: string = `source=${encodeURIComponent('番茄')}&item_id=${encodeURIComponent(itemId)}`
      + `&tab=${encodeURIComponent(tab)}&mode=stream`;
    if (quality.length > 0) {
      query = `${query}&quality=${encodeURIComponent(quality)}`;
    }
    const payload: Record<string, Object> = await this.getJsonRetryable('/api/content', query, 1);
    const source: FqEpisodeSource = fqParseEpisodeSource(payload);
    const url: string = this.resourceUrl(source.url);
    if (!url.startsWith('http://') && !url.startsWith('https://')) {
      throw new Error('获取播放地址失败');
    }
    const variants: FqEpisodeVariant[] = [];
    for (const variant of source.variants) {
      const variantUrl: string = this.resourceUrl(variant.url);
      if (variantUrl.startsWith('http://') || variantUrl.startsWith('https://')) {
        variants.push(new FqEpisodeVariant(variant.name, variantUrl, variant.keyHex, variant.height));
      }
    }
    return new FqEpisodeSource(url, source.keyHex, variants, source.quality);
  }

  /** 章节试读（/api/v1/books/{id}/chapters/summary）；装饰性数据，失败返回空 Map。 */
  public async chapterSummaries(bookId: string, itemIds: string[]): Promise<Map<string, string>> {
    if (itemIds.length === 0) {
      return new Map();
    }
    try {
      const ids: string = itemIds.map((value: string): string => encodeURIComponent(value)).join(',');
      const payload: Record<string, Object> = await this.getJson(
        `/api/v1/books/${encodeURIComponent(bookId)}/chapters/summary`, `item_ids=${ids}`,
        FQ_SHORT_TIMEOUT_MS);
      return fqParseChapterSummaries(payload);
    } catch (error) {
      return new Map();
    }
  }

  /**
   * 章节正文（fqapp chapterContent/contentText 语义）：
   * v1 图文接口（/api/v1/chapters/{id}/novel，后端 DH 解密）优先，
   * 失败/未解密回退旧版 /api/content 文本桥（深度取 content/text 等字段）。
   */
  public async chapterText(itemId: string, chapterTitle: string): Promise<string> {
    const normalized: FqNormalizedChapter = await this.chapterTextWithIdx(itemId, chapterTitle);
    return normalized.text;
  }

  /**
   * 章节正文 + 上游段 id（<p idx="N">，段评 para_index 对齐用；无标记 -1）。
   */
  public async chapterTextWithIdx(itemId: string, chapterTitle: string): Promise<FqNormalizedChapter> {
    try {
      const novelPayload: Record<string, Object> = await this.getJson(
        `/api/v1/chapters/${encodeURIComponent(itemId)}/novel`, '', FQ_SHORT_TIMEOUT_MS);
      const rawNovel: string = fqParseNovelChapter(novelPayload);
      const novel: FqNormalizedChapter = fqNormalizeChapterWithIdx(rawNovel, chapterTitle);
      if (novel.text.trim().length > 0) {
        return novel;
      }
    } catch (error) {
      // 回退旧版文本桥
    }
    const query: string = `source=${encodeURIComponent('番茄')}&item_id=${encodeURIComponent(itemId)}`
      + `&tab=${encodeURIComponent('小说')}`;
    const payload: Record<string, Object> = await this.getJson('/api/content', query);
    return fqNormalizeChapterWithIdx(fqLegacyChapterText(payload), chapterTitle);
  }

  // ---------------------------------------------------------------------------
  // 听书 API
  // ---------------------------------------------------------------------------

  /**
   * 漫画章节图片（/api/content?tab=漫画&cmd=1，对齐 comic.html）：
   * data.images 数组或 content/images 字符串（base64 解码后 <img> 抽取）。
   * 相对路径由 resourceUrl 锚定；锚定后仍非 http(s) 的条目丢弃。
   */
  /**
   * 漫画一话图片（`/api/v1/manga/{itemId}?book_id=`，对齐 fqapp `_contentUrl`）。
   * 必须带 book_id：上游 chapter 级取图失败时，后端要按 book_id 走整本
   * batch_full 兜底（不带 book_id 的整本兜底同样会空返回，2026-12-21 修复）。
   */
  public async chapterImages(itemId: string, bookId: string = ''): Promise<string[]> {
    const query: string = bookId.trim().length > 0
      ? `book_id=${encodeURIComponent(bookId.trim())}` : '';
    const payload: Record<string, Object> = await this.getJson(
      `/api/v1/manga/${encodeURIComponent(itemId)}`, query, COMIC_CONTENT_TIMEOUT_MS);
    const rawImages: string[] = fqParseChapterImages(payload);
    const images: string[] = [];
    for (const raw of rawImages) {
      const url: string = this.resourceUrl(raw.trim());
      if (url.startsWith('http://') || url.startsWith('https://')) {
        images.push(url);
      }
    }
    if (images.length === 0) {
      throw new Error('未获取到漫画图片');
    }
    return images;
  }

  /**
   * 章节可播放流（/reading/reader/audio/playinfo 桥）。
   * OH 恒带 mode=download：后端整章下载解密，地址改写为 /src/ 相对路径，
   * 由 resourceUrl 锚定（avPlayer 解不了 CENC 密文）。
   * 上游业务错误（NO_THIS_TONE 等）原样抛出，由会话层做音色回退。
   */
  public async audioChapterSource(bookId: string, chapterId: string,
    toneId: string): Promise<FqAudioSource> {
    const tone: string = toneId.trim().length > 0 ? toneId.trim() : '0';
    const path: string = `/api/v1/audio/books/${encodeURIComponent(bookId)}`
      + `/chapters/${encodeURIComponent(chapterId)}`;
    const payload: Record<string, Object> =
      await this.getJson(path, `tone_id=${encodeURIComponent(tone)}&mode=download`);
    let source: FqAudioSource;
    try {
      source = fqParsePlayinfoSource(payload, chapterId, tone);
    } catch (error) {
      const message: string = error instanceof Error ? error.message : `${error}`;
      // 只有「形状对不上」才回退 legacy mget；业务错误（NO_THIS_TONE 等）必须透传
      if (!message.includes('未获取到音频地址')) {
        throw new Error(message);
      }
      source = fqParseLegacyAudioSource(payload, chapterId, tone);
    }
    return new FqAudioSource(source.itemId, this.resourceUrl(source.url), source.toneId,
      source.durationSec);
  }

  /** 音色表（智能朗读 tts + 真人讲书）。 */
  public async audioTones(bookId: string): Promise<FqAudioToneSet> {
    const payload: Record<string, Object> =
      await this.getJson(`/api/v1/books/${encodeURIComponent(bookId)}/tones`, '');
    return fqParseAudioToneSet(payload);
  }

  /**
   * 小说 detail 的 tones CSV voices（fqapp ApiClient.audioVoices）：
   * /tones 无 tts 音色时智能朗读面板的回退数据源。失败退默认音色。
   */
  public async audioVoices(bookId: string): Promise<FqAudioVoice[]> {
    try {
      const query: string = `source=${encodeURIComponent('番茄')}`
        + `&book_id=${encodeURIComponent(bookId)}&tab=${encodeURIComponent('小说')}`;
      const payload: Record<string, Object> = await this.getJson('/api/detail', query, FQ_SHORT_TIMEOUT_MS);
      return fqParseAudioVoices(payload);
    } catch (error) {
      return fqDefaultVoices();
    }
  }

  /** 相关作品（原著小说 / 改编短剧）。 */
  public async relatedWorks(bookId: string): Promise<FqRelatedWork[]> {
    const payload: Record<string, Object> =
      await this.getJson(`/api/v1/books/${encodeURIComponent(bookId)}/related`, '', FQ_SHORT_TIMEOUT_MS);
    return fqParseRelatedWorks(payload);
  }

  /**
   * 边听边读字幕（speech-text 桥）。装饰性数据：
   * 业务错误（1301008 无字幕）与请求失败一律退空轨，不阻塞播放。
   */
  public async chapterTimeline(itemId: string, toneId: string): Promise<FqSubtitleTrack> {
    const tone: string = toneId.trim().length > 0 ? toneId.trim() : '1';
    try {
      const payload: Record<string, Object> = await this.getJson(
        `/api/v1/chapters/${encodeURIComponent(itemId)}/timeline`,
        `genre=1&tone_id=${encodeURIComponent(tone)}`, FQ_SHORT_TIMEOUT_MS);
      if (fqSubtitleUnavailable(payload)) {
        return fqEmptySubtitleTrack();
      }
      return fqParseSubtitleTrack(payload);
    } catch (error) {
      return fqEmptySubtitleTrack();
    }
  }
}

/** 统一错误文案：FqRequestError 优先，其余退化为字符串。 */
export function fqErrorMessage(error: Object): string {
  if (error instanceof FqRequestError) {
    const message: string = error.message;
    if (message.length > 0) {
      return message;
    }
  }
  const text: string = `${error}`;
  if (text.length > 0 && text !== '[object Object]') {
    return text;
  }
  return '请求失败，请稍后重试';
}
