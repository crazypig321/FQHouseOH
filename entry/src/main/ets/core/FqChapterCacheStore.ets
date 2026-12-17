/**
 * 章节缓存存储（对齐 fqapp ChapterCacheStore 的文件型子集）：
 * - 正文：files/chapter_cache/<bookId>/<itemId>.txt（UTF-8）；
 * - 目录：files/chapter_cache/<bookId>/catalog.json（书名/封面/类型/章节表，
 *   阅读页目录加载成功后写入；离线打开缓存书与管理页展示的兜底数据源）；
 * - 阅读页 fetchChapterText 成功后自动 write（阅读即缓存）；
 * - 详情页「下载」走 downloadBook 整本顺序缓存（markPinned 标记，大小限制外）；
 * - 自动缓存大小上限（FqAppSettingsStore.chapterCacheLimitMb，章节缓存页可调，
 *   默认 80MB）：超限按最久未读淘汰（read 命中刷新 mtime），init 与上限调整时收敛；
 * - 变更后 fqStoreBus.chapterCacheVersion++ 驱动管理页刷新。
 * 明文落盘（后端已解密，存应用沙箱）。
 */

import { common } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { FqChapter } from '../model/FqModels';
import { FqBackend } from './FqBackend';
import { fqAsArray, fqAsRecord, fqParseObject, fqStr } from './FqJson';
import { fqStoreBus } from './FqStoreBus';
import { FqAppSettingsStore } from './FqAppSettingsStore';
import { fqSafeCacheId } from './FqCacheConst';

const TAG: string = 'FqChapterCache';
const FQ_CACHE_DIR: string = 'chapter_cache';
const FQ_CATALOG_FILE: string = 'catalog.json';
/** 目录/章节文件名安全字符（防路径穿越；含 ':' 允许 shuqi: 前缀命名空间）。 */
const FQ_SAFE_ID: RegExp = /^[A-Za-z0-9_:-]{1,128}$/;
/** 整本下载 pin 标记文件名（pin 的书在自动缓存大小限制外，不受限）。 */
const FQ_PINNED_FILE: string = 'pinned';
/** 非安全章节 id 的哈希文件名 → 原始 id 映射文件（缓存页展示/去重用）。 */
const FQ_KEYS_FILE: string = 'keys.json';

/** 缓存书目录元数据（catalog.json 反解；离线打开缓存书的兜底数据）。 */
export class FqCachedCatalog {
  public readonly title: string;
  public readonly cover: string;
  public readonly kind: string;
  public readonly chapters: FqChapter[];

  constructor(title: string, cover: string, kind: string, chapters: FqChapter[]) {
    this.title = title;
    this.cover = cover;
    this.kind = kind;
    this.chapters = chapters;
  }
}

/** 管理页按书聚合的缓存摘要。 */
export class FqCachedBookSummary {
  public readonly bookId: string;
  public readonly title: string;
  public readonly cover: string;
  public readonly kind: string;
  public readonly chapterCount: number;
  public readonly byteCount: number;

  constructor(bookId: string, title: string, cover: string, kind: string,
    chapterCount: number, byteCount: number) {
    this.bookId = bookId;
    this.title = title;
    this.cover = cover;
    this.kind = kind;
    this.chapterCount = chapterCount;
    this.byteCount = byteCount;
  }
}

/** 预算收敛用的章节文件记录（路径 + 最后读取时间 + 字节数）。 */
class FqChapterFileRec {
  public readonly path: string;
  public readonly mtime: number;
  public readonly size: number;

  constructor(path: string, mtime: number, size: number) {
    this.path = path;
    this.mtime = mtime;
    this.size = size;
  }
}

export class FqChapterCacheStore {
  private static filesDir: string = '';

  public static init(context: common.Context): void {
    if (FqChapterCacheStore.filesDir.length > 0) {
      return;
    }
    FqChapterCacheStore.filesDir = context.filesDir;
    try {
      fs.mkdirSync(FqChapterCacheStore.cacheRoot(), true);
    } catch (error) {
      // 已存在或创建失败（后续写按需再建）
    }
    FqChapterCacheStore.enforceBudget();
  }

  private static cacheRoot(): string {
    return `${FqChapterCacheStore.filesDir}/${FQ_CACHE_DIR}`;
  }

  private static bookDir(bookId: string): string {
    return `${FqChapterCacheStore.cacheRoot()}/${bookId}`;
  }

  private static chapterPath(bookId: string, chapterId: string): string {
    // 章节 id 可能是书源章节 URL（含 / : ?）：文件名为确定性哈希安全 id
    return `${FqChapterCacheStore.bookDir(bookId)}/${fqSafeCacheId(chapterId)}.txt`;
  }

  /** 章节 id → 文件名映射（仅非安全 id 需要；缓存页展示/整本下载去重用）。 */
  private static keysPath(bookId: string): string {
    return `${FqChapterCacheStore.bookDir(bookId)}/${FQ_KEYS_FILE}`;
  }

  private static readKeys(bookId: string): Record<string, string> {
    const map: Record<string, string> = {};
    try {
      const text: string = fs.readTextSync(FqChapterCacheStore.keysPath(bookId));
      const rec: Record<string, Object> | null = fqParseObject(text);
      if (rec === null) {
        return map;
      }
      for (const key of Object.keys(rec)) {
        const value: Object | undefined = rec[key];
        if (typeof value === 'string') {
          map[key] = value;
        }
      }
    } catch (error) {
      // 无映射文件（旧缓存/安全 id）按空处理
    }
    return map;
  }

  /** 记录哈希文件名 → 原始章节 id（安全 id 原样文件名，无需记录）。 */
  private static recordKey(bookId: string, chapterId: string): void {
    const safe: string = fqSafeCacheId(chapterId);
    if (safe === chapterId) {
      return;
    }
    const map: Record<string, string> = FqChapterCacheStore.readKeys(bookId);
    if (map[safe] === chapterId) {
      return;
    }
    map[safe] = chapterId;
    let file: fs.File | null = null;
    try {
      file = fs.openSync(FqChapterCacheStore.keysPath(bookId),
        fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
      fs.writeSync(file.fd, JSON.stringify(map));
    } catch (error) {
      // 映射写入失败不影响正文缓存
    } finally {
      if (file !== null) {
        try {
          fs.closeSync(file);
        } catch (error) {
          // 忽略关闭失败
        }
      }
    }
  }

  private static ensureBookDir(bookId: string): boolean {
    if (FqChapterCacheStore.filesDir.length === 0 || !FQ_SAFE_ID.test(bookId)) {
      return false;
    }
    const dir: string = FqChapterCacheStore.bookDir(bookId);
    try {
      fs.mkdirSync(dir, true);
      return true;
    } catch (error) {
      // 目录已存在（EEXIST）等场景：存在即视为成功
      try {
        return fs.accessSync(dir);
      } catch (accessError) {
        return false;
      }
    }
  }

  /** 写入一章正文（阅读自动缓存/整本下载共用）；成功返回 true。 */
  public static write(bookId: string, chapterId: string, title: string, text: string): boolean {
    if (chapterId.length === 0 || text.trim().length === 0
      || !FqChapterCacheStore.ensureBookDir(bookId)) {
      hilog.warn(0x0001, TAG,
        `write rejected: bookId=${bookId} chapterId=${chapterId} textLen=${text.length} filesDir=${FqChapterCacheStore.filesDir}`);
      return false;
    }
    const path: string = FqChapterCacheStore.chapterPath(bookId, chapterId);
    let file: fs.File | null = null;
    try {
      file = fs.openSync(path, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
      fs.writeSync(file.fd, text);
      fs.closeSync(file);
      FqChapterCacheStore.recordKey(bookId, chapterId);
      hilog.info(0x0001, TAG, `write ok: ${path} bytes=${text.length}`);
      fqStoreBus.chapterCacheVersion++;
      return true;
    } catch (error) {
      const err = error as BusinessError;
      hilog.error(0x0001, TAG,
        `write failed: ${path} code=${err.code} msg=${err.message}`);
      if (file !== null) {
        try {
          fs.closeSync(file);
        } catch (closeError) {
          // 句柄关闭失败不影响结果
        }
      }
      return false;
    }
  }

  /** 读一章缓存正文（未命中返回空串；命中刷新 mtime 作为 LRU「最近读取」依据）。 */
  public static read(bookId: string, chapterId: string): string {
    if (!FQ_SAFE_ID.test(bookId) || chapterId.length === 0) {
      return '';
    }
    const path: string = FqChapterCacheStore.chapterPath(bookId, chapterId);
    try {
      const text: string = fs.readTextSync(path);
      fs.utimes(path, Date.now());
      return text;
    } catch (error) {
      return '';
    }
  }

  public static has(bookId: string, chapterId: string): boolean {
    try {
      return fs.accessSync(FqChapterCacheStore.chapterPath(bookId, chapterId));
    } catch (error) {
      return false;
    }
  }

  /** 已缓存章节 itemId 集合（详情页/下载去重用）。 */
  public static cachedChapterIds(bookId: string): Set<string> {
    const ids: Set<string> = new Set<string>();
    if (!FQ_SAFE_ID.test(bookId)) {
      return ids;
    }
    const dir: string = FqChapterCacheStore.bookDir(bookId);
    try {
      const names: string[] = fs.listFileSync(dir);
      // 非安全章节 id（书源章节 URL）文件名为哈希：按映射文件还原原始 itemId
      const keys: Record<string, string> = FqChapterCacheStore.readKeys(bookId);
      for (const name of names) {
        if (!name.endsWith('.txt')) {
          continue;
        }
        const fileId: string = name.substring(0, name.length - 4);
        const original: string | undefined = keys[fileId];
        ids.add(original !== undefined ? original : fileId);
      }
    } catch (error) {
      // 无缓存目录
    }
    return ids;
  }

  /** 写入/刷新书目录（catalog.json）；已存在且 overwrite=false 时跳过（避免阅读页反复整写）。 */
  public static saveCatalog(bookId: string, title: string, cover: string, kind: string,
    chapters: FqChapter[], overwrite: boolean = false): void {
    if (chapters.length === 0 || !FqChapterCacheStore.ensureBookDir(bookId)) {
      return;
    }
    const path: string = `${FqChapterCacheStore.bookDir(bookId)}/${FQ_CATALOG_FILE}`;
    if (!overwrite && fs.accessSync(path)) {
      return;
    }
    const chapterRecs: Record<string, Object>[] = [];
    for (const chapter of chapters) {
      const rec: Record<string, Object> = {
        'itemId': chapter.itemId,
        'title': chapter.title,
      };
      chapterRecs.push(rec);
    }
    const catalog: Record<string, Object> = {
      'id': bookId,
      'title': title,
      'cover': cover,
      'kind': kind,
      'chapters': chapterRecs,
    };
    let file: fs.File | null = null;
    try {
      file = fs.openSync(path, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
      fs.writeSync(file.fd, JSON.stringify(catalog));
      fs.closeSync(file);
      hilog.info(0x0001, TAG, `saveCatalog ok: ${path} chapters=${chapters.length}`);
    } catch (error) {
      const err = error as BusinessError;
      hilog.error(0x0001, TAG, `saveCatalog failed: ${path} code=${err.code} msg=${err.message}`);
      if (file !== null) {
        try {
          fs.closeSync(file);
        } catch (closeError) {
          // 忽略
        }
      }
    }
  }

  /** 读缓存书目录（catalog.json；无目录返回 null）。 */
  public static catalog(bookId: string): FqCachedCatalog | null {
    if (!FQ_SAFE_ID.test(bookId)) {
      return null;
    }
    let text: string = '';
    try {
      text = fs.readTextSync(`${FqChapterCacheStore.bookDir(bookId)}/${FQ_CATALOG_FILE}`);
    } catch (error) {
      return null;
    }
    const rec: Record<string, Object> | null = fqParseObject(text);
    if (rec === null) {
      return null;
    }
    const rawChapters: Object[] | null = fqAsArray(rec['chapters']);
    const chapters: FqChapter[] = [];
    if (rawChapters !== null) {
      for (const raw of rawChapters) {
        const chapterRec: Record<string, Object> | null = fqAsRecord(raw);
        if (chapterRec === null) {
          continue;
        }
        const itemId: string = fqStr(chapterRec, 'itemId');
        if (itemId.length === 0) {
          continue;
        }
        chapters.push(new FqChapter(itemId, fqStr(chapterRec, 'title'), ''));
      }
    }
    if (chapters.length === 0) {
      return null;
    }
    return new FqCachedCatalog(fqStr(rec, 'title'), fqStr(rec, 'cover'), fqStr(rec, 'kind'), chapters);
  }

  /** 管理页：按书聚合的缓存摘要（按最近缓存时间倒序）。 */
  public static books(): FqCachedBookSummary[] {
    const summaries: FqCachedBookSummary[] = [];
    let bookIds: string[] = [];
    try {
      bookIds = fs.listFileSync(FqChapterCacheStore.cacheRoot());
    } catch (error) {
      return summaries;
    }
    for (const bookId of bookIds) {
      if (!FQ_SAFE_ID.test(bookId)) {
        continue;
      }
      const dir: string = FqChapterCacheStore.bookDir(bookId);
      let names: string[] = [];
      try {
        names = fs.listFileSync(dir);
      } catch (error) {
        continue;
      }
      const catalog: FqCachedCatalog | null = FqChapterCacheStore.catalog(bookId);
      let count: number = 0;
      let bytes: number = 0;
      let latestMtime: number = 0;
      for (const name of names) {
        if (!name.endsWith('.txt')) {
          continue;
        }
        try {
          const stat: fs.Stat = fs.statSync(`${dir}/${name}`);
          count++;
          bytes += stat.size;
          if (stat.mtime > latestMtime) {
            latestMtime = stat.mtime;
          }
        } catch (error) {
          // 单文件统计失败跳过
        }
      }
      if (count === 0) {
        continue;
      }
      const title: string = catalog !== null && catalog.title.length > 0 ? catalog.title : bookId;
      const cover: string = catalog !== null ? catalog.cover : '';
      const kind: string = catalog !== null && catalog.kind.length > 0 ? catalog.kind : 'book';
      summaries.push(new FqCachedBookSummary(bookId, title, cover, kind, count, bytes));
    }
    summaries.sort((a: FqCachedBookSummary, b: FqCachedBookSummary): number => b.chapterCount - a.chapterCount);
    return summaries;
  }

  /** 删除单本书缓存（正文 + 目录）；成功返回 true。 */
  public static removeBook(bookId: string): boolean {
    if (!FQ_SAFE_ID.test(bookId)) {
      return false;
    }
    const dir: string = FqChapterCacheStore.bookDir(bookId);
    try {
      const names: string[] = fs.listFileSync(dir);
      for (const name of names) {
        try {
          fs.unlinkSync(`${dir}/${name}`);
        } catch (error) {
          // 单文件删除失败继续
        }
      }
      fs.rmdirSync(dir);
      fqStoreBus.chapterCacheVersion++;
      return true;
    } catch (error) {
      return false;
    }
  }

  /** 清空全部章节缓存。 */
  public static clearAll(): void {
    let bookIds: string[] = [];
    try {
      bookIds = fs.listFileSync(FqChapterCacheStore.cacheRoot());
    } catch (error) {
      return;
    }
    for (const bookId of bookIds) {
      FqChapterCacheStore.removeBook(bookId);
    }
    fqStoreBus.chapterCacheVersion++;
  }

  /** 标记整本下载（pin：LRU 预算外，永不淘汰）。 */
  public static markPinned(bookId: string): void {
    if (!FQ_SAFE_ID.test(bookId) || !FqChapterCacheStore.ensureBookDir(bookId)) {
      return;
    }
    let file: fs.File | null = null;
    try {
      file = fs.openSync(`${FqChapterCacheStore.bookDir(bookId)}/${FQ_PINNED_FILE}`,
        fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE);
    } catch (error) {
      // pin 标记失败退化为预算内（不影响下载本身）
    } finally {
      if (file !== null) {
        try {
          fs.closeSync(file);
        } catch (closeError) {
          // 忽略
        }
      }
    }
  }

  /** 是否整本下载（pin 在 LRU 预算外）。 */
  public static isPinned(bookId: string): boolean {
    if (!FQ_SAFE_ID.test(bookId)) {
      return false;
    }
    try {
      return fs.accessSync(`${FqChapterCacheStore.bookDir(bookId)}/${FQ_PINNED_FILE}`);
    } catch (error) {
      return false;
    }
  }

  /**
   * 自动缓存大小上限收敛：阅读自动缓存总占用超过 FqAppSettingsStore
   * 上限（章节缓存页可调）时按最久未读淘汰；整本下载 pin 的书在限制外
   * 不参与淘汰、不做限制。init 与上限调整时执行（单次会话内的少量超出
   * 由下次收敛）。
   */
  public static enforceBudget(): void {
    const limitBytes: number = FqAppSettingsStore.getChapterCacheLimitMb() * 1024 * 1024;
    const bookIds: string[] = [];
    try {
      const all: string[] = fs.listFileSync(FqChapterCacheStore.cacheRoot());
      for (const bookId of all) {
        if (FQ_SAFE_ID.test(bookId) && !FqChapterCacheStore.isPinned(bookId)) {
          bookIds.push(bookId);
        }
      }
    } catch (error) {
      return;
    }
    const files: FqChapterFileRec[] = [];
    for (const bookId of bookIds) {
      const dir: string = FqChapterCacheStore.bookDir(bookId);
      let names: string[] = [];
      try {
        names = fs.listFileSync(dir);
      } catch (error) {
        continue;
      }
      for (const name of names) {
        if (!name.endsWith('.txt')) {
          continue;
        }
        try {
          const stat: fs.Stat = fs.statSync(`${dir}/${name}`);
          files.push(new FqChapterFileRec(`${dir}/${name}`, stat.mtime, stat.size));
        } catch (error) {
          // 单文件统计失败跳过
        }
      }
    }
    let bytes: number = 0;
    for (const file of files) {
      bytes += file.size;
    }
    if (bytes <= limitBytes) {
      return;
    }
    files.sort((a: FqChapterFileRec, b: FqChapterFileRec): number => a.mtime - b.mtime);
    let removedAny: boolean = false;
    for (const file of files) {
      if (bytes <= limitBytes) {
        break;
      }
      try {
        fs.unlinkSync(file.path);
        bytes -= file.size;
        removedAny = true;
      } catch (error) {
        // 单文件删除失败继续
      }
    }
    if (removedAny) {
      // 被淘汰一空的残书（无正文）连目录/catalog 一起清掉，避免空目录累积。
      for (const bookId of bookIds) {
        FqChapterCacheStore.dropEmptyBook(bookId);
      }
      fqStoreBus.chapterCacheVersion++;
    }
  }

  /** 无正文的残书连 catalog 一起移除（预算收敛后置清理）。 */
  private static dropEmptyBook(bookId: string): void {
    const dir: string = FqChapterCacheStore.bookDir(bookId);
    let names: string[] = [];
    try {
      names = fs.listFileSync(dir);
    } catch (error) {
      return;
    }
    for (const name of names) {
      if (name.endsWith('.txt')) {
        return;
      }
    }
    FqChapterCacheStore.removeBook(bookId);
  }

  /**
   * 整本缓存（详情页「下载」）：顺序拉取目录章节正文写入缓存，
   * 已缓存章节跳过；onProgress 汇报累计完成/总数。
   * presetChapters/chapterTextLoader：书旗来源注入（预载目录 + 书旗正文加载器，
   * 缺省走番茄 directoryChapters/chapterText）。
   */
  public static async downloadBook(context: common.Context, bookId: string, title: string,
    cover: string, kind: string, tab: string,
    onProgress: (done: number, total: number) => void,
    presetChapters?: FqChapter[],
    chapterTextLoader?: (chapter: FqChapter) => Promise<string>): Promise<void> {
    await FqBackend.get().start(context);
    let chapters: FqChapter[] = [];
    if (presetChapters !== undefined && presetChapters.length > 0) {
      chapters = presetChapters.slice();
    } else {
      chapters = await FqBackend.get().directoryChapters(bookId, tab);
    }
    if (chapters.length === 0) {
      throw new Error('未获取到目录章节');
    }
    FqChapterCacheStore.saveCatalog(bookId, title, cover, kind, chapters, true);
    FqChapterCacheStore.markPinned(bookId);
    const cached: Set<string> = FqChapterCacheStore.cachedChapterIds(bookId);
    let done: number = 0;
    for (const chapter of chapters) {
      if (cached.has(chapter.itemId)) {
        done++;
        onProgress(done, chapters.length);
        continue;
      }
      try {
        let text: string = '';
        if (chapterTextLoader !== undefined) {
          text = await chapterTextLoader(chapter);
        } else {
          text = await FqBackend.get().chapterText(chapter.itemId, chapter.title);
        }
        if (text.trim().length > 0) {
          FqChapterCacheStore.write(bookId, chapter.itemId, chapter.title, text);
        }
      } catch (error) {
        hilog.warn(0x0001, TAG, `downloadBook chapter failed: ${chapter.itemId}`);
      }
      done++;
      onProgress(done, chapters.length);
    }
    fqStoreBus.chapterCacheVersion++;
  }
}
