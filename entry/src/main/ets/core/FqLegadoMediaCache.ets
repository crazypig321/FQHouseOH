/**
 * 书源媒体自动缓存（看过的内容落盘，接入「缓存管理」）：
 * - 漫画：书源漫画看过的话，图片清单 + 逐图下载落盘 offline_comic，入库 FqComicCacheStore
 *   （漫画缓存管理页可见/可删）；
 * - 听书：书源听书听过的章，音频直链下载落盘 offline_audio，入库 FqAudioCacheStore
 *   （听书缓存管理页可见/可删；再次进入听书优先读本地文件）。
 * 全部后台异步、失败静默（不阻断在线播放/阅读）；同一章并发去重。
 * 视频不缓存文件（仅浏览历史 + 进度）。
 */

import { common } from '@kit.AbilityKit';
import { http } from '@kit.NetworkKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import {
  FqComicCacheStore,
  FqCachedComicChapter,
} from './FqComicCacheStore';
import {
  FqAudioCacheStore,
  FqCachedAudioChapter,
} from './FqAudioCacheStore';

const TAG: string = 'FqLegadoCache';
/** 书源听书音频缓存音色键（与番茄音色 id 隔离，管理页显示同一书）。 */
const FQ_LEGADO_AUDIO_TONE: string = 'legado';

/** 书源媒体自动缓存（静态工具；全部后台异步）。 */
export class FqLegadoMediaCache {
  /** 在途漫画话键（bookId__itemId，防重复下载）。 */
  private static comicInflight: Set<string> = new Set<string>();
  /** 在途音频键（bookId__itemId）。 */
  private static audioInflight: Set<string> = new Set<string>();

  /** 初始化（EntryAbility 启动时调用；幂等，store 已初始化则仅记目录）。 */
  public static init(context: common.Context): void {
    // 依赖 FqComicCacheStore / FqAudioCacheStore 已 init（EntryAbility 启动序列保证）
    void context;
  }

  /** 书源听书已缓存音频文件路径（存在即已缓存）。 */
  public static cachedAudioFile(bookId: string, itemId: string): string | null {
    return FqAudioCacheStore.cachedFilePath(bookId, itemId, FQ_LEGADO_AUDIO_TONE);
  }

  /**
   * 缓存一话漫画（后台）：图片清单 + 逐图落盘 + 入库。
   * 已整话缓存/在途时跳过；失败静默（下次进入重试）。
   */
  public static cacheComicChapter(bookId: string, itemId: string, title: string,
    bookTitle: string, index: number, urls: string[],
    headersByUrl: Map<string, Record<string, string>> = new Map<string, Record<string, string>>()): void {
    if (urls.length === 0) {
      return;
    }
    const key: string = FqComicCacheStore.key(bookId, itemId);
    if (FqComicCacheStore.has(key) || FqLegadoMediaCache.comicInflight.has(key)) {
      return;
    }
    FqLegadoMediaCache.comicInflight.add(key);
    FqLegadoMediaCache.runComicCache(key, bookId, itemId, title, bookTitle, index, urls, headersByUrl)
      .catch((error: Object): void => {
        hilog.warn(0x0001, TAG, 'comic cache failed: %{public}s', `${error}`);
      })
      .finally((): void => {
        FqLegadoMediaCache.comicInflight.delete(key);
      });
  }

  /**
   * 缓存一章听书音频（后台）：直链下载落盘 + 入库。
   * 已缓存/在途时跳过；失败静默（下次播放重试）。
   */
  public static cacheAudio(bookId: string, itemId: string, title: string,
    bookTitle: string, cover: string, index: number, url: string): void {
    if (url.length === 0 || FqLegadoMediaCache.cachedAudioFile(bookId, itemId) !== null) {
      return;
    }
    const inflightKey: string = `${bookId}__${itemId}`;
    if (FqLegadoMediaCache.audioInflight.has(inflightKey)) {
      return;
    }
    FqLegadoMediaCache.audioInflight.add(inflightKey);
    FqLegadoMediaCache.runAudioCache(bookId, itemId, title, bookTitle, cover, index, url)
      .catch((error: Object): void => {
        hilog.warn(0x0001, TAG, 'audio cache failed: %{public}s', `${error}`);
      })
      .finally((): void => {
        FqLegadoMediaCache.audioInflight.delete(inflightKey);
      });
  }

  private static async runComicCache(key: string, bookId: string, itemId: string,
    title: string, bookTitle: string, index: number, urls: string[],
    headersByUrl: Map<string, Record<string, string>>): Promise<void> {
    // 列表缓存先落盘（秒开层 / 缓存管理展示用）
    FqComicCacheStore.saveImageList(bookId, itemId, urls);
    const dir: string = FqComicCacheStore.chapterDir(key);
    try {
      fs.mkdirSync(dir, true);
    } catch (error) {
      // 已存在
    }
    let done: number = 0;
    let bytes: number = 0;
    // 4 路并发下载（顺序下载整话常在分钟级，重进时缓存还没写完 → 感知为「没缓存」）
    const concurrency: number = 4;
    for (let start: number = 0; start < urls.length; start += concurrency) {
      const end: number = Math.min(start + concurrency, urls.length);
      const batch: Promise<number>[] = [];
      for (let i: number = start; i < end; i++) {
        const target: string = FqComicCacheStore.imagePath(key, i);
        let exists: boolean = false;
        try {
          exists = fs.accessSync(target);
        } catch (error) {
          exists = false;
        }
        if (exists) {
          done++;
          continue;
        }
        batch.push(FqLegadoMediaCache.downloadToFile(urls[i], target,
          headersByUrl.get(urls[i]) ?? {}, true));
      }
      if (batch.length === 0) {
        continue;
      }
      let results: number[] = [];
      try {
        results = await Promise.all(batch);
      } catch (error) {
        throw new Error(`图片下载失败（${done + 1}/${urls.length}）`);
      }
      for (const imageBytes of results) {
        if (imageBytes < 0) {
          // 单图失败：保留已落盘图，下次进入断点续传
          throw new Error(`图片下载失败（${done + 1}/${urls.length}）`);
        }
        bytes += imageBytes;
        done++;
      }
    }
    if (done === urls.length) {
      FqComicCacheStore.addChapter(new FqCachedComicChapter(key, bookId, itemId, title,
        bookTitle, index, urls.length, bytes, Date.now()));
    }
  }

  private static async runAudioCache(bookId: string, itemId: string, title: string,
    bookTitle: string, cover: string, index: number, url: string): Promise<void> {
    const key: string = FqAudioCacheStore.key(bookId, itemId, FQ_LEGADO_AUDIO_TONE);
    const partPath: string = FqAudioCacheStore.partPath(key);
    try {
      fs.mkdirSync(FqAudioCacheStore.filePath(key).substring(0,
        FqAudioCacheStore.filePath(key).lastIndexOf('/')), true);
    } catch (error) {
      // 已存在
    }
    const bytes: number = await FqLegadoMediaCache.downloadToFile(url, partPath);
    if (bytes <= 0) {
      throw new Error('音频下载失败');
    }
    // 完成后原子改名入库
    try {
      fs.renameSync(partPath, FqAudioCacheStore.filePath(key));
    } catch (error) {
      throw new Error('音频缓存入库失败');
    }
    FqAudioCacheStore.addChapter(new FqCachedAudioChapter(key, bookId, itemId,
      FQ_LEGADO_AUDIO_TONE, title, bookTitle, cover, index, bytes, Date.now()));
  }

  /** 下载请求头：默认浏览器 UA，调用方（书源漫画防盗链）可覆盖同名字段。 */
  private static mergeDownloadHeaders(headers: Record<string, string>): Record<string, string> {
    const merged: Record<string, string> = {
      'User-Agent': 'Mozilla/5.0 (Linux; Android 13) AppleWebKit/537.36',
    };
    for (const key of Object.keys(headers)) {
      merged[key] = headers[key];
    }
    return merged;
  }

  /** 图片字节魔数校验（JPEG/PNG/GIF/WebP/BMP/AVIF）：漫画站异常响应（403 页/JSON/
   *  空提示）绝不能当图片落盘，否则缓存管理里是坏图且阅读时解码失败。 */
  private static isImageBytes(data: ArrayBuffer): boolean {
    if (data.byteLength < 12) {
      return false;
    }
    const head: Uint8Array = new Uint8Array(data.slice(0, 12));
    // JPEG FF D8 FF
    if (head[0] === 0xFF && head[1] === 0xD8 && head[2] === 0xFF) {
      return true;
    }
    // PNG 89 50 4E 47
    if (head[0] === 0x89 && head[1] === 0x50 && head[2] === 0x4E && head[3] === 0x47) {
      return true;
    }
    // GIF "GIF8"
    if (head[0] === 0x47 && head[1] === 0x49 && head[2] === 0x46 && head[3] === 0x38) {
      return true;
    }
    // BMP "BM"
    if (head[0] === 0x42 && head[1] === 0x4D) {
      return true;
    }
    // WebP: "RIFF"...."WEBP"
    if (head[0] === 0x52 && head[1] === 0x49 && head[2] === 0x46 && head[3] === 0x46
      && head[8] === 0x57 && head[9] === 0x45 && head[10] === 0x42 && head[11] === 0x50) {
      return true;
    }
    // AVIF/HEIF: ...."ftyp"
    if (head[4] === 0x66 && head[5] === 0x74 && head[6] === 0x79 && head[7] === 0x70) {
      return true;
    }
    return false;
  }

  /** 下载到文件（返回字节数，-1 失败）。 */
  private static async downloadToFile(url: string, target: string,
    headers: Record<string, string> = {}, expectImage: boolean = false): Promise<number> {
    const client: http.HttpRequest = http.createHttp();
    try {
      const response: http.HttpResponse = await client.request(url, {
        method: http.RequestMethod.GET,
        expectDataType: http.HttpDataType.ARRAY_BUFFER,
        usingCache: true,
        connectTimeout: 15000,
        readTimeout: 120000,
        header: FqLegadoMediaCache.mergeDownloadHeaders(headers),
      });
      if (response.responseCode < 200 || response.responseCode >= 300) {
        hilog.warn(0x0001, TAG, 'http %{public}d: %{public}s', response.responseCode, url);
        return -1;
      }
      const result: string | Object | ArrayBuffer = response.result;
      if (!(result instanceof ArrayBuffer) || result.byteLength === 0) {
        return -1;
      }
      if (expectImage && !FqLegadoMediaCache.isImageBytes(result)) {
        hilog.warn(0x0001, TAG, 'not an image (skip cache): %{public}s', url);
        return -1;
      }
      const file: fs.File = fs.openSync(target,
        fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
      try {
        fs.writeSync(file.fd, result);
      } finally {
        fs.closeSync(file);
      }
      return result.byteLength;
    } catch (error) {
      const err: BusinessError = error as BusinessError;
      hilog.warn(0x0001, TAG, 'download failed: %{public}s code=%{public}d', url, err.code);
      return -1;
    } finally {
      try {
        client.destroy();
      } catch (error) {
        // 忽略销毁失败
      }
    }
  }
}
