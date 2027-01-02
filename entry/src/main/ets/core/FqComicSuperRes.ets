/**
 * 漫画超分增强管理器（Core Vision Kit ImageSRAnalyzer，端侧 4 倍超分）：
 *
 * - 能力探测三级（防 API<26 模块未定义裸奔 crash）：
 *   ① deviceInfo.sdkApiVersion >= 26 → ② canIUse VisionBase syscap →
 *   ③ ImageSRAnalyzer.create() 试探（失败/801/1018700001 视为不支持）；
 *   成功后实例常驻复用（首次 create 约 1s 模型加载），destroy 由 ComicPage 离页触发。
 * - 磁盘缓存（filesDir/sr_comic/{bookId}/{url哈希}.webp，quality 90）：
 *   超分输出是 4 倍原始位图（单张解码 50MB+），不能在内存里多留；
 *   落盘后页面按显示分辨率重新解码（见 decodeForDisplay），换内存为磁盘换清晰度。
 * - 串行队列：同进程同特性禁并发（SDK 限制），同一时间只 process 一张；
 *   翻页后由页面调用 retainQueued 裁剪排队任务，只保留「新当前页 + 新下一页」的预取任务，
 *   其余取消（正在 process 的一张跑完照常落盘缓存，不中断）；换章/关开关/离页用 cancelQueued 全清。
 * - 显示解码 decodeForDisplay：缓存文件本身是 4 倍图，显示时不驻留 4 倍位图，
 *   按「原始页 2.5 倍」目标解码（缓存图 4 倍 → 缩放系数 2.5/4 = 0.625），
 *   控制单张显示位图约 13-20MB 量级，RGBA_8888 避免黑图。
 * - LRU 淘汰：缓存总量上限 256MB，按文件 mtime 淘汰最旧（每次新文件落地后异步触发）。
 */

import { image } from '@kit.ImageKit';
import { common } from '@kit.AbilityKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { deviceInfo, BusinessError } from '@kit.BasicServicesKit';
import { imageSuperResolution, visionBase } from '@kit.CoreVisionKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { fqSafeCacheId } from './FqCacheConst';

/** 日志标签（超分耗时/缓存命中）。 */
const FQ_SR_TAG: string = 'FqComicSuperRes';
/** 最低支持 API 版本（Core Vision Kit 图像超分 26.0.0 起提供）。 */
const FQ_SR_MIN_API: number = 26;
/** 缓存根目录（filesDir 下）。 */
const FQ_SR_CACHE_DIR: string = 'sr_comic';
/** 缓存总量上限 256MB（按 mtime LRU 淘汰）。 */
const FQ_SR_CACHE_LIMIT_BYTES: number = 256 * 1024 * 1024;
/** 输入合法尺寸开区间：16 < 宽高 < 2048。 */
const FQ_SR_INPUT_MIN: number = 16;
const FQ_SR_INPUT_MAX: number = 2048;
/** 超限输入等比缩放到长边 1024（官方推荐值，控内存）。 */
const FQ_SR_INPUT_TARGET_EDGE: number = 1024;
/** WebP 编码质量。 */
const FQ_SR_WEBP_QUALITY: number = 90;
/** 超分固定 4 倍放大。 */
const FQ_SR_SCALE: number = 4;
/** 显示解码目标倍率（相对原始页；缓存图已是 4 倍，故解码缩放 = 2.5/4）。 */
const FQ_SR_DISPLAY_SCALE: number = 2.5;

/** 单次超分请求结果：path 为缓存文件路径；cached 为 true 表示磁盘缓存命中（静默替换无动效）。 */
export class FqComicSrResult {
  public readonly path: string;
  public readonly cached: boolean;

  constructor(path: string, cached: boolean) {
    this.path = path;
    this.cached = cached;
  }
}

/** 图片尺寸（宽/高，px）。 */
export class FqComicImageSize {
  public readonly width: number;
  public readonly height: number;

  constructor(width: number, height: number) {
    this.width = width;
    this.height = height;
  }
}

/** 队列请求项（input 位图引用归调用方所有，管理器不释放）。 */
class FqComicSrTask {
  public readonly bookId: string;
  public readonly url: string;
  public readonly key: string;
  public readonly input: image.PixelMap;
  public readonly turnToken: number;
  public readonly resolve: (result: FqComicSrResult | null) => void;

  constructor(bookId: string, url: string, key: string, input: image.PixelMap,
    turnToken: number, resolve: (result: FqComicSrResult | null) => void) {
    this.bookId = bookId;
    this.url = url;
    this.key = key;
    this.input = input;
    this.turnToken = turnToken;
    this.resolve = resolve;
  }
}

/** 缓存文件信息（LRU 淘汰用）。 */
class FqComicSrFileInfo {
  public readonly path: string;
  public readonly size: number;
  public readonly mtime: number;

  constructor(path: string, size: number, mtime: number) {
    this.path = path;
    this.size = size;
    this.mtime = mtime;
  }
}

export class FqComicSuperRes {
  private filesDir: string = '';
  /** 三级探测结果缓存（false 可长期信任，true 在 destroy 后下次 probe 需重建实例）。 */
  private supported: boolean = false;
  private probed: boolean = false;
  /** 分析器实例（常驻复用，避免每页重复 ~1s 模型加载）。 */
  private analyzer: imageSuperResolution.ImageSRAnalyzer | null = null;
  private probePromise: Promise<boolean> | null = null;
  /** 串行队列：同一时间只有一张在 process。 */
  private queue: FqComicSrTask[] = [];
  /** 已入队/处理中的缓存键（同 url 去重）。 */
  private queuedKeys: Set<string> = new Set<string>();
  private running: boolean = false;
  /** 当前翻页代际标记（仅记录；队列取舍改由 retainQueued / cancelQueued 显式控制）。 */
  private activeToken: number = 0;
  /** 离页销毁请求（若正在 process 则等它结束后再 destroy，避免打断服务异常）。 */
  private destroyRequested: boolean = false;

  public init(context: common.Context): void {
    if (this.filesDir.length > 0) {
      return;
    }
    this.filesDir = context.filesDir;
    try {
      fs.mkdirSync(this.cacheRoot(), true);
    } catch (error) {
      // 已存在或失败，写文件时按需再建
    }
  }

  private cacheRoot(): string {
    return `${this.filesDir}/${FQ_SR_CACHE_DIR}`;
  }

  private bookDir(bookId: string): string {
    return `${this.cacheRoot()}/${fqSafeCacheId(bookId)}`;
  }

  /**
   * url 哈希复用项目既有确定性字符串哈希 fqSafeCacheId（双哈希 + 长度，跨进程稳定），
   * 对不安全字符统一转 u_ 前缀，避免 URL 中 / : ? 等造成路径穿越或超长文件名。
   */
  private cachePath(bookId: string, url: string): string {
    return `${this.bookDir(bookId)}/${fqSafeCacheId(url)}.webp`;
  }

  /**
   * 轻量能力判断（只做版本 + syscap，不加载模型）：
   * 设置弹窗据此决定是否显示「超分增强」条目，避免进漫画页就付首次 create 的 1s 模型加载。
   */
  public capabilitySupported(): boolean {
    try {
      if (deviceInfo.sdkApiVersion < FQ_SR_MIN_API) {
        return false;
      }
      if (!canIUse('SystemCapability.AI.Vision.VisionBase')) {
        return false;
      }
      return true;
    } catch (error) {
      return false;
    }
  }

  /** 三级能力探测（带缓存；实例已常驻直接返回 true）。 */
  public probe(): Promise<boolean> {
    if (this.analyzer !== null) {
      return Promise.resolve(true);
    }
    if (this.probed && !this.supported) {
      return Promise.resolve(false);
    }
    if (this.probePromise !== null) {
      return this.probePromise;
    }
    const promise: Promise<boolean> = this.doProbe().then((ok: boolean): boolean => {
      this.probePromise = null;
      return ok;
    });
    this.probePromise = promise;
    return promise;
  }

  /** 三级探测实现：版本拦截 → syscap → create 试探（任何失败按不支持处理，防 crash）。 */
  private async doProbe(): Promise<boolean> {
    this.destroyRequested = false;
    let ok: boolean = false;
    if (this.capabilitySupported()) {
      try {
        const created: imageSuperResolution.ImageSRAnalyzer =
          await imageSuperResolution.ImageSRAnalyzer.create();
        this.analyzer = created;
        ok = true;
        hilog.info(0x0000, FQ_SR_TAG, 'ImageSRAnalyzer created');
      } catch (error) {
        const err: BusinessError = error as BusinessError;
        // 801 设备能力不支持 / 1018700001 服务异常：视为不支持，降级隐藏设置条目
        hilog.warn(0x0000, FQ_SR_TAG, 'create failed code=%{public}d message=%{public}s',
          err.code, err.message);
        ok = false;
      }
    }
    this.supported = ok;
    this.probed = true;
    return ok;
  }

  public isSupported(): boolean {
    return this.supported;
  }

  /** 翻页代际切换：只更新代际标记，不清空队列（下一张预取要继续算，队列取舍见 retainQueued / cancelQueued）。 */
  public setActiveToken(token: number): void {
    this.activeToken = token;
  }

  /**
   * 裁剪排队任务：只保留 url 命中 keepUrls 的任务（翻页后传「新当前页 + 新下一页」），
   * 其余取消并 resolve(null)（正在 process 的一张不受影响，跑完照常落盘缓存）。
   * 返回被取消任务的 url 列表：调用方据此同步清理页面侧在途标记，避免翻页后当前页因标记残留无法重新入队。
   */
  public retainQueued(keepUrls: string[]): string[] {
    const keep: FqComicSrTask[] = [];
    const cancelled: string[] = [];
    for (const task of this.queue) {
      if (keepUrls.indexOf(task.url) >= 0) {
        keep.push(task);
      } else {
        this.queuedKeys.delete(task.key);
        cancelled.push(task.url);
        task.resolve(null);
      }
    }
    this.queue = keep;
    return cancelled;
  }

  /** 清空全部排队任务（换章 / 跳页 / 关开关 / 切翻页模式 / 离页）；返回被取消任务的 url 列表。 */
  public cancelQueued(): string[] {
    const pending: FqComicSrTask[] = this.queue;
    this.queue = [];
    const cancelled: string[] = [];
    for (const task of pending) {
      this.queuedKeys.delete(task.key);
      cancelled.push(task.url);
      task.resolve(null);
    }
    return cancelled;
  }

  /** 提交一页超分请求：磁盘缓存命中直接返回路径；未命中按串行队列处理。 */
  public request(bookId: string, url: string, inputPixelMap: image.PixelMap,
    turnToken: number): Promise<FqComicSrResult | null> {
    if (!this.supported || this.filesDir.length === 0 || bookId.length === 0 || url.length === 0) {
      return Promise.resolve(null);
    }
    const key: string = this.cachePath(bookId, url);
    if (this.hasCacheFile(key)) {
      hilog.info(0x0000, FQ_SR_TAG, 'cache hit url=%{public}s',
        url.length > 120 ? url.substring(0, 120) : url);
      return Promise.resolve(new FqComicSrResult(key, true));
    }
    if (this.queuedKeys.has(key)) {
      return Promise.resolve(null);
    }
    return new Promise<FqComicSrResult | null>((resolve: (result: FqComicSrResult | null) => void) => {
      this.queuedKeys.add(key);
      this.queue.push(new FqComicSrTask(bookId, url, key, inputPixelMap, turnToken, resolve));
      this.pump();
    });
  }

  /** 查询某图是否已有 SR 磁盘缓存：有则返回缓存文件绝对路径，无则返回空串（同步、供滚动模式换源预填）。 */
  public cachedPathFor(bookId: string, url: string): string {
    if (this.filesDir.length === 0 || bookId.length === 0 || url.length === 0) { return ''; }
    const path: string = this.cachePath(bookId, url);
    return this.hasCacheFile(path) ? path : '';
  }

  /** 读图片文件尺寸（滚动模式缓存直换路径用；失败返回 null）。 */
  public async readImageSize(path: string): Promise<FqComicImageSize | null> {
    let source: image.ImageSource | null = null;
    let file: fs.File | null = null;
    try {
      file = fs.openSync(path, fs.OpenMode.READ_ONLY);
      source = image.createImageSource(file.fd);
      const info: image.ImageInfo = await source.getImageInfo();
      if (info.size.width <= 0 || info.size.height <= 0) { return null; }
      return new FqComicImageSize(info.size.width, info.size.height);
    } catch (error) {
      return null;
    } finally {
      if (source !== null) { try { source.release(); } catch (e) { /* 忽略 */ } }
      if (file !== null) { try { fs.closeSync(file); } catch (e) { /* 忽略 */ } }
    }
  }

  /** 解码网络/本地图片为 SR 输入：宽高均在 (16,2048) 内原尺寸解码，否则等比缩到长边 limit（≤2040 保证 processTask 不再内部缩水）；失败返回 null。 */
  public async decodeInputWithinLimit(url: string, limit: number): Promise<image.PixelMap | null> {
    let source: image.ImageSource | null = null;
    try {
      source = image.createImageSource(url);
      if (source === null) { return null; }
      const info: image.ImageInfo = await source.getImageInfo();
      const w: number = info.size.width;
      const h: number = info.size.height;
      if (w <= FQ_SR_INPUT_MIN || h <= FQ_SR_INPUT_MIN) { return null; }
      const options: image.DecodingOptions = { desiredPixelFormat: image.PixelMapFormat.RGBA_8888 };
      if (w >= FQ_SR_INPUT_MAX || h >= FQ_SR_INPUT_MAX) {
        const scale: number = limit / Math.max(w, h);
        options.desiredSize = { width: Math.max(17, Math.round(w * scale)), height: Math.max(17, Math.round(h * scale)) };
      }
      return await source.createPixelMap(options);
    } catch (error) {
      hilog.warn(0x0000, FQ_SR_TAG, 'decodeInputWithinLimit failed: %{public}s', `${error}`);
      return null;
    } finally {
      if (source !== null) { try { source.release(); } catch (e) { /* 忽略 */ } }
    }
  }

  private hasCacheFile(path: string): boolean {
    try {
      return fs.accessSync(path);
    } catch (error) {
      return false;
    }
  }

  /** 串行泵：同一时间只 process 一张（SDK 同进程禁并发）。 */
  private pump(): void {
    if (this.running) {
      return;
    }
    if (this.destroyRequested) {
      this.destroyAnalyzerIfIdle().catch((): void => {
      });
      return;
    }
    const task: FqComicSrTask | undefined = this.queue.shift();
    if (task === undefined) {
      return;
    }
    this.running = true;
    this.processTask(task).then((result: FqComicSrResult | null): void => {
      this.running = false;
      this.queuedKeys.delete(task.key);
      task.resolve(result);
      if (result !== null) {
        // 新文件落地后异步触发 LRU 淘汰，避免占住阅读帧；
        // 不主动 bump comicCacheVersion：阅读中每页都产生 SR 文件，主动通知会频繁刷新管理页，
        // 管理页进入/onShow 时重新统计总字节即可（清空/删整本由管理页显式调用 clear 接口）。
        setTimeout((): void => {
          this.prune();
        }, 100);
      }
      this.pump();
    }).catch((): void => {
      this.running = false;
      this.queuedKeys.delete(task.key);
      task.resolve(null);
      this.pump();
    });
  }

  /** 单张处理：校验输入尺寸 → 超分 → WebP 落盘。 */
  private async processTask(task: FqComicSrTask): Promise<FqComicSrResult | null> {
    const analyzer: imageSuperResolution.ImageSRAnalyzer | null = this.analyzer;
    if (analyzer === null) {
      return null;
    }
    const startAt: number = Date.now();
    let sendMap: image.PixelMap = task.input;
    let ownedMap: image.PixelMap | null = null;
    let srMap: image.PixelMap | null = null;
    try {
      const info: image.ImageInfo = task.input.getImageInfoSync();
      let width: number = info.size.width;
      let height: number = info.size.height;
      if (width <= 0 || height <= 0) {
        return null;
      }
      const valid: boolean = width > FQ_SR_INPUT_MIN && width < FQ_SR_INPUT_MAX
        && height > FQ_SR_INPUT_MIN && height < FQ_SR_INPUT_MAX;
      if (!valid) {
        // clone 后再 scale，避免改动调用方 pixelCache 里的原图；长边统一缩到 1024（推荐值）
        const longEdge: number = Math.max(width, height);
        const scale: number = FQ_SR_INPUT_TARGET_EDGE / longEdge;
        const targetWidth: number = Math.max(1, Math.round(width * scale));
        const targetHeight: number = Math.max(1, Math.round(height * scale));
        const cloned: image.PixelMap = await task.input.clone();
        await cloned.scale(targetWidth / width, targetHeight / height);
        sendMap = cloned;
        ownedMap = cloned;
      }
      // Request 声明为 class 但运行时无构造函数，必须用对象字面量构造（new 会抛 Constructor is false）
      const imageData: visionBase.ImageData = { pixelMap: sendMap };
      const request: visionBase.Request = { inputData: imageData };
      const response: imageSuperResolution.ISPResponse = await analyzer.process(request);
      srMap = response.pixelMap;
      try {
        fs.mkdirSync(this.bookDir(task.bookId), true);
      } catch (error) {
        // 目录已存在
      }
      await this.encodeWebpToFile(srMap, task.key);
      const cost: number = Date.now() - startAt;
      hilog.info(0x0000, FQ_SR_TAG, 'sr done cost=%{public}dms url=%{public}s', cost,
        task.url.length > 120 ? task.url.substring(0, 120) : task.url);
      return new FqComicSrResult(task.key, false);
    } catch (error) {
      const err: BusinessError = error as BusinessError;
      hilog.error(0x0000, FQ_SR_TAG, 'process failed code=%{public}d message=%{public}s',
        err.code, err.message);
      return null;
    } finally {
      if (ownedMap !== null) {
        try {
          ownedMap.release();
        } catch (error) {
          // 释放失败忽略
        }
      }
      if (srMap !== null) {
        try {
          srMap.release();
        } catch (error) {
          // 释放失败忽略
        }
      }
    }
  }

  /** WebP（quality 90）写盘：先写 .part 再 rename，避免半截文件被当成有效缓存。 */
  private async encodeWebpToFile(pixelMap: image.PixelMap, path: string): Promise<void> {
    const tmpPath: string = `${path}.part`;
    const packer: image.ImagePacker = image.createImagePacker();
    let file: fs.File | null = null;
    try {
      file = fs.openSync(tmpPath, fs.OpenMode.CREATE | fs.OpenMode.READ_WRITE | fs.OpenMode.TRUNC);
      await packer.packToFile(pixelMap, file.fd, {
        format: 'image/webp',
        quality: FQ_SR_WEBP_QUALITY,
      });
    } finally {
      if (file !== null) {
        try {
          fs.closeSync(file);
        } catch (error) {
          // 关闭失败忽略
        }
      }
      try {
        packer.release();
      } catch (error) {
        // 释放失败忽略
      }
    }
    fs.renameSync(tmpPath, path);
  }

  /**
   * 显示解码：缓存文件本身是 4 倍超分图，直接全量解码会驻留 50MB+ 位图；
   * 目标显示尺寸取 min(4x 原始页, 2.5x 原始页) = 2.5x 原始页，相对 4 倍缓存图缩放 0.625，
   * 显式 RGBA_8888 避免部分设备解码成非 RGBA 格式出现黑图。
   */
  public async decodeForDisplay(path: string): Promise<image.PixelMap | null> {
    let file: fs.File | null = null;
    let source: image.ImageSource | null = null;
    try {
      file = fs.openSync(path, fs.OpenMode.READ_ONLY);
      source = image.createImageSource(file.fd);
      const info: image.ImageInfo = await source.getImageInfo();
      const cachedWidth: number = info.size.width;
      const cachedHeight: number = info.size.height;
      if (cachedWidth <= 0 || cachedHeight <= 0) {
        return null;
      }
      const factor: number = FQ_SR_DISPLAY_SCALE / FQ_SR_SCALE;
      const displayWidth: number = Math.max(1, Math.round(cachedWidth * factor));
      const displayHeight: number = Math.max(1, Math.round(cachedHeight * factor));
      const map: image.PixelMap = await source.createPixelMap({
        desiredSize: { width: displayWidth, height: displayHeight },
        desiredPixelFormat: image.PixelMapFormat.RGBA_8888,
      });
      return map;
    } catch (error) {
      hilog.warn(0x0000, FQ_SR_TAG, 'decodeForDisplay failed: %{public}s', `${error}`);
      return null;
    } finally {
      if (source !== null) {
        try {
          source.release();
        } catch (error) {
          // 释放失败忽略
        }
      }
      if (file !== null) {
        try {
          fs.closeSync(file);
        } catch (error) {
          // 关闭失败忽略
        }
      }
    }
  }

  /** 缓存目录总字节数（管理页统计；同步遍历可接受）。 */
  public totalBytes(): number {
    if (this.filesDir.length === 0) {
      return 0;
    }
    const files: FqComicSrFileInfo[] = [];
    this.collectFiles(this.cacheRoot(), files);
    let total: number = 0;
    for (const item of files) {
      total += item.size;
    }
    return total;
  }

  /** 清空全部超分缓存（管理页「清空全部离线缓存」与漫画缓存页清空）。 */
  public clearAll(): void {
    if (this.filesDir.length === 0) {
      return;
    }
    try {
      fs.rmdirSync(this.cacheRoot());
    } catch (error) {
      // 目录不存在跳过
    }
    try {
      fs.mkdirSync(this.cacheRoot(), true);
    } catch (error) {
      // 忽略
    }
  }

  /** 删除整本书的超分缓存（删整本漫画缓存时同步清理；按书目录组织故单话删除不动）。 */
  public clearBook(bookId: string): void {
    if (this.filesDir.length === 0 || bookId.length === 0) {
      return;
    }
    try {
      fs.rmdirSync(this.bookDir(bookId));
    } catch (error) {
      // 目录不存在跳过
    }
  }

  /**
   * LRU 淘汰：总量超 256MB 按文件 mtime 从旧到新删除。
   * 阅读中会持续产生新缓存，靠这里兜底防止无限增长。
   */
  public prune(): void {
    if (this.filesDir.length === 0) {
      return;
    }
    const files: FqComicSrFileInfo[] = [];
    this.collectFiles(this.cacheRoot(), files);
    let total: number = 0;
    for (const item of files) {
      total += item.size;
    }
    if (total <= FQ_SR_CACHE_LIMIT_BYTES) {
      return;
    }
    files.sort((a: FqComicSrFileInfo, b: FqComicSrFileInfo): number => a.mtime - b.mtime);
    for (const item of files) {
      if (total <= FQ_SR_CACHE_LIMIT_BYTES) {
        break;
      }
      try {
        fs.unlinkSync(item.path);
        total -= item.size;
      } catch (error) {
        // 单文件删除失败跳过
      }
    }
    // 清理可能留下的空书目录
    try {
      const bookDirs: string[] = fs.listFileSync(this.cacheRoot());
      for (const name of bookDirs) {
        const dir: string = `${this.cacheRoot()}/${name}`;
        try {
          if (fs.listFileSync(dir).length === 0) {
            fs.rmdirSync(dir);
          }
        } catch (error) {
          // 单目录检查失败跳过
        }
      }
    } catch (error) {
      // 根目录不可读忽略
    }
  }

  /** 递归收集缓存文件（path/size/mtime）。 */
  private collectFiles(dir: string, out: FqComicSrFileInfo[]): void {
    let names: string[] = [];
    try {
      names = fs.listFileSync(dir);
    } catch (error) {
      return;
    }
    for (const name of names) {
      const full: string = `${dir}/${name}`;
      let stat: fs.Stat | null = null;
      try {
        stat = fs.statSync(full);
      } catch (error) {
        continue;
      }
      if (stat.isDirectory()) {
        this.collectFiles(full, out);
      } else if (stat.isFile()) {
        out.push(new FqComicSrFileInfo(full, stat.size, stat.mtime));
      }
    }
  }

  /** 释放分析器并清空队列（ComicPage aboutToDisappear 唯一触发）。 */
  public async destroy(): Promise<void> {
    this.destroyRequested = true;
    const pending: FqComicSrTask[] = this.queue;
    this.queue = [];
    for (const task of pending) {
      this.queuedKeys.delete(task.key);
      task.resolve(null);
    }
    if (!this.running) {
      await this.destroyAnalyzerIfIdle();
    }
  }

  private async destroyAnalyzerIfIdle(): Promise<void> {
    if (this.running) {
      return;
    }
    const analyzer: imageSuperResolution.ImageSRAnalyzer | null = this.analyzer;
    this.analyzer = null;
    if (analyzer !== null) {
      try {
        await analyzer.destroy();
      } catch (error) {
        // 销毁失败忽略
      }
    }
  }
}

/** 全局单例（EntryAbility 注入 context；漫画页/缓存管理页共用）。 */
export const fqComicSuperRes: FqComicSuperRes = new FqComicSuperRes();
