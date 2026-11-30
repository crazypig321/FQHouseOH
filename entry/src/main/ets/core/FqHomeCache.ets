/**
 * 首页频道下标磁盘记忆 + 频道列表内容持久化。
 *
 * 参考 musicfreeOH infra/KVStore.ets 的 preferences 用法：
 * 同步读写 + 异步 flush 落盘。
 * 频道下标：preferences 记住用户上次选中的频道。
 * 列表内容：files/home_feed_cache/<channel>.json（冷启动有缓存直接展示，
 * 不自动刷新，右上角手动刷新后覆盖）。
 */

import preferences from '@ohos.data.preferences';
import { common } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { FqMediaItem, FqRankCatalog, FqRankCategory, FqRankEntry, FqRankTab } from '../model/FqModels';
import { fqAsArray, fqAsInt, fqAsRecord, fqBool, fqNum, fqParseObject, fqStr } from './FqJson';
import { fqParseMediaTag } from './FqParser';

const FQ_CACHE_STORE_NAME: string = 'fq_home_cache';
const FQ_CACHE_KEY_CHANNEL_INDEX: string = 'channel_index';
const FQ_FEED_DIR: string = 'home_feed_cache';
/** 单频道持久化条目上限：只存列表前 15 条（冷启动秒显首屏即可，触底续拉补全）。 */
const FQ_FEED_MAX_ITEMS: number = 15;
const TAG: string = 'FqHomeCache';

export class FqHomeCache {
  private static pref: preferences.Preferences | null = null;
  private static filesDir: string = '';

  /** 初始化（进程内一次）；失败时降级为纯内存空实现。 */
  public static init(context: common.Context): void {
    if (FqHomeCache.pref === null) {
      try {
        FqHomeCache.pref = preferences.getPreferencesSync(context, { name: FQ_CACHE_STORE_NAME });
      } catch (error) {
        FqHomeCache.pref = null;
      }
    }
    if (FqHomeCache.filesDir.length === 0) {
      FqHomeCache.filesDir = context.filesDir;
      try {
        fs.mkdirSync(`${FqHomeCache.filesDir}/${FQ_FEED_DIR}`, true);
      } catch (error) {
        // 已存在或创建失败（保存时按需再建）
      }
    }
  }

  /** 读取上次选中的频道下标，越界/损坏回退 0。 */
  public static savedChannelIndex(): number {
    const pref: preferences.Preferences | null = FqHomeCache.pref;
    if (pref === null) {
      return 0;
    }
    try {
      const raw: preferences.ValueType = pref.getSync(FQ_CACHE_KEY_CHANNEL_INDEX, 0);
      if (typeof raw === 'number') {
        return Math.trunc(raw);
      }
    } catch (error) {
      // 读取失败按默认处理
    }
    return 0;
  }

  /** 记录当前频道下标。 */
  public static saveChannelIndex(index: number): void {
    const pref: preferences.Preferences | null = FqHomeCache.pref;
    if (pref === null) {
      return;
    }
    try {
      pref.putSync(FQ_CACHE_KEY_CHANNEL_INDEX, index);
      FqHomeCache.flush(pref);
    } catch (error) {
      // 忽略写入失败
    }
  }

  private static flush(pref: preferences.Preferences): void {
    pref.flush().catch((_error: BusinessError): void => {
      // 落盘失败不阻断流程
    });
  }

  // -------------------------------------------------------------------------
  // 频道列表内容持久化（files/home_feed_cache/<channel>.json）
  // -------------------------------------------------------------------------

  private static feedPath(channelIndex: number): string {
    return `${FqHomeCache.filesDir}/${FQ_FEED_DIR}/ch_${channelIndex}.json`;
  }

  private static dramaFeedPath(): string {
    return `${FqHomeCache.filesDir}/${FQ_FEED_DIR}/drama_feed.json`;
  }

  private static serializeItems(items: FqMediaItem[]): Record<string, Object>[] {
    const recs: Record<string, Object>[] = [];
    const count: number = Math.min(items.length, FQ_FEED_MAX_ITEMS);
    for (let i = 0; i < count; i++) {
      const item: FqMediaItem = items[i];
      const rec: Record<string, Object> = {
        'id': item.id,
        'title': item.title,
        'cover': item.cover,
        'author': item.author,
        'badge': item.badge,
        'ep': item.ep,
        'kind': item.kind,
        'score': item.score,
        'intro': item.intro,
        'seriesId': item.seriesId,
        'episodeId': item.episodeId,
        'followerCount': item.followerCount,
        'source': item.source,
        'creationStatus': item.creationStatus,
        'aiGenerated': item.aiGenerated,
      };
      if (item.categories.length > 0) {
        rec['categories'] = item.categories;
      }
      if (item.tag !== null) {
        // 促销角标一并落盘（fqapp toJson 保留 tag），冷启动缓存同样带角标
        const tagRec: Record<string, Object> = {
          'text': item.tag.text,
          'bg_color': item.tag.lightColors,
          'dark_bg_color': item.tag.darkColors,
        };
        rec['tag'] = tagRec;
      }
      recs.push(rec);
    }
    return recs;
  }

  private static deserializeItems(rawItems: Object[] | null): FqMediaItem[] {
    if (rawItems === null) {
      return [];
    }
    const items: FqMediaItem[] = [];
    for (const raw of rawItems) {
      const rec: Record<string, Object> | null = fqAsRecord(raw);
      if (rec === null) {
        continue;
      }
      const id: string = fqStr(rec, 'id');
      if (id.length === 0) {
        continue;
      }
      const rawCats: Object[] | null = fqAsArray(rec['categories']);
      const categories: string[] = [];
      if (rawCats !== null) {
        for (const cat of rawCats) {
          if (typeof cat === 'string' && cat.length > 0) {
            categories.push(cat);
          }
        }
      }
      const source: string = fqStr(rec, 'source');
      items.push(new FqMediaItem(id,
        fqStr(rec, 'title'),
        fqStr(rec, 'cover'),
        fqStr(rec, 'author'),
        fqStr(rec, 'badge'),
        fqStr(rec, 'ep'),
        fqStr(rec, 'kind'),
        fqNum(rec, 'score'),
        fqStr(rec, 'intro'),
        fqStr(rec, 'seriesId'),
        fqStr(rec, 'episodeId'),
        fqNum(rec, 'followerCount'),
        fqParseMediaTag(fqAsRecord(rec['tag'])),
        source.length > 0 ? source : 'fanqie',
        fqAsInt(rec['creationStatus'], -1),
        categories,
        fqBool(rec, 'aiGenerated')));
    }
    return items;
  }

  /** 保存某频道当前列表（截断上限；失败静默，下次成功覆盖）。 */
  public static saveFeedItems(channelIndex: number, items: FqMediaItem[]): void {
    if (FqHomeCache.filesDir.length === 0 || items.length === 0) {
      return;
    }
    const payload: Record<string, Object> = {
      'channel': channelIndex,
      'items': FqHomeCache.serializeItems(items),
    };
    FqHomeCache.writeCacheFile(FqHomeCache.feedPath(channelIndex), JSON.stringify(payload));
  }

  /** 读取某频道持久化列表；无缓存/损坏返回空数组。 */
  public static loadFeedItems(channelIndex: number): FqMediaItem[] {
    if (FqHomeCache.filesDir.length === 0) {
      return [];
    }
    let text: string = '';
    try {
      text = fs.readTextSync(FqHomeCache.feedPath(channelIndex));
    } catch (error) {
      return [];
    }
    const payload: Record<string, Object> | null = fqParseObject(text);
    if (payload === null) {
      return [];
    }
    return FqHomeCache.deserializeItems(fqAsArray(payload['items']));
  }

  /** 保存短剧「推荐」流首屏缓存（含分类与 AI 声明字段；冷启秒显海报封面避免干等黑屏）。 */
  public static saveDramaFeedItems(items: FqMediaItem[]): void {
    if (FqHomeCache.filesDir.length === 0 || items.length === 0) {
      return;
    }
    const payload: Record<string, Object> = {
      'items': FqHomeCache.serializeItems(items),
    };
    FqHomeCache.writeCacheFile(FqHomeCache.dramaFeedPath(), JSON.stringify(payload));
  }

  /** 读取短剧「推荐」流持久化缓存；无缓存/损坏返回空数组。 */
  public static loadDramaFeedItems(): FqMediaItem[] {
    if (FqHomeCache.filesDir.length === 0) {
      return [];
    }
    let text: string = '';
    try {
      text = fs.readTextSync(FqHomeCache.dramaFeedPath());
    } catch (error) {
      return [];
    }
    const payload: Record<string, Object> | null = fqParseObject(text);
    if (payload === null) {
      return [];
    }
    return FqHomeCache.deserializeItems(fqAsArray(payload['items']));
  }

  // -------------------------------------------------------------------------
  // 首页排行榜持久化（files/home_feed_cache/rank_catalog.json + rank_<board>.json）
  // -------------------------------------------------------------------------

  private static rankCatalogPath(): string {
    return `${FqHomeCache.filesDir}/${FQ_FEED_DIR}/rank_catalog.json`;
  }

  private static rankBoardPath(rankId: string, algo: number, categoryId: number): string {
    const safe: string = rankId.replace(/[^0-9A-Za-z_-]/g, '_');
    return `${FqHomeCache.filesDir}/${FQ_FEED_DIR}/rank_${safe}_a${algo}_c${categoryId}.json`;
  }

  /** 缓存文件整体写入（失败静默，下次成功覆盖）。 */
  private static writeCacheFile(path: string, text: string): void {
    if (FqHomeCache.filesDir.length === 0) {
      return;
    }
    let file: fs.File | null = null;
    try {
      fs.mkdirSync(`${FqHomeCache.filesDir}/${FQ_FEED_DIR}`, true);
    } catch (error) {
      // 已存在
    }
    try {
      file = fs.openSync(path, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
      fs.writeSync(file.fd, text);
      fs.closeSync(file);
    } catch (error) {
      const err = error as BusinessError;
      hilog.warn(0x0001, TAG, `writeCacheFile failed: ${path} code=${err.code}`);
      if (file !== null) {
        try {
          fs.closeSync(file);
        } catch (closeError) {
          // 忽略
        }
      }
    }
  }

  /** 保存排行榜目录（tabs + categories；冷启动 chips/换榜直接可交互）。 */
  public static saveRankCatalog(catalog: FqRankCatalog): void {
    if (catalog.isEmpty) {
      return;
    }
    const tabs: Record<string, Object>[] = [];
    for (const tab of catalog.tabs) {
      tabs.push({ 'name': tab.name, 'algo': tab.algo });
    }
    const cats: Record<string, Object>[] = [];
    for (const category of catalog.categories) {
      cats.push({ 'name': category.name, 'id': category.id });
    }
    const payload: Record<string, Object> = {
      'rankId': catalog.rankId,
      'tabs': tabs,
      'categories': cats,
    };
    FqHomeCache.writeCacheFile(FqHomeCache.rankCatalogPath(), JSON.stringify(payload));
  }

  /** 读取排行榜目录；无缓存/损坏返回 null。 */
  public static loadRankCatalog(): FqRankCatalog | null {
    if (FqHomeCache.filesDir.length === 0) {
      return null;
    }
    let text: string = '';
    try {
      text = fs.readTextSync(FqHomeCache.rankCatalogPath());
    } catch (error) {
      return null;
    }
    const payload: Record<string, Object> | null = fqParseObject(text);
    if (payload === null) {
      return null;
    }
    const rankId: string = fqStr(payload, 'rankId');
    const rawTabs: Object[] | null = fqAsArray(payload['tabs']);
    if (rankId.length === 0 || rawTabs === null || rawTabs.length === 0) {
      return null;
    }
    const tabs: FqRankTab[] = [];
    for (const rawTab of rawTabs) {
      const rec: Record<string, Object> | null = fqAsRecord(rawTab);
      if (rec === null) {
        continue;
      }
      const name: string = fqStr(rec, 'name');
      const algo: number = Math.trunc(fqNum(rec, 'algo'));
      if (name.length === 0 || algo < 0) {
        continue;
      }
      tabs.push(new FqRankTab(name, algo));
    }
    if (tabs.length === 0) {
      return null;
    }
    const categories: FqRankCategory[] = [];
    const rawCats: Object[] | null = fqAsArray(payload['categories']);
    if (rawCats !== null) {
      for (const rawCat of rawCats) {
        const rec: Record<string, Object> | null = fqAsRecord(rawCat);
        if (rec === null) {
          continue;
        }
        const name: string = fqStr(rec, 'name');
        const id: number = Math.trunc(fqNum(rec, 'id'));
        if (name.length === 0 || id < 0) {
          continue;
        }
        categories.push(new FqRankCategory(name, id));
      }
    }
    return new FqRankCatalog(rankId, tabs, categories);
  }

  /** 保存某榜单首页内容（截断上限）。 */
  public static saveRankBoard(rankId: string, algo: number, categoryId: number,
    entries: FqRankEntry[]): void {
    if (entries.length === 0) {
      return;
    }
    const recs: Record<string, Object>[] = [];
    const count: number = Math.min(entries.length, FQ_FEED_MAX_ITEMS);
    for (let i: number = 0; i < count; i++) {
      const entry: FqRankEntry = entries[i];
      recs.push({
        'position': entry.position,
        'id': entry.id,
        'title': entry.title,
        'cover': entry.cover,
        'author': entry.author,
        'abstractText': entry.abstractText,
        'category': entry.category,
        'creationStatus': entry.creationStatus,
        'wordNumber': entry.wordNumber,
        'readCount': entry.readCount,
        'score': entry.score,
        'kind': entry.kind,
        'seriesId': entry.seriesId,
      });
    }
    const payload: Record<string, Object> = { 'entries': recs };
    FqHomeCache.writeCacheFile(FqHomeCache.rankBoardPath(rankId, algo, categoryId),
      JSON.stringify(payload));
  }

  /** 读取某榜单持久化内容；无缓存/损坏返回空数组。 */
  public static loadRankBoard(rankId: string, algo: number, categoryId: number): FqRankEntry[] {
    if (FqHomeCache.filesDir.length === 0) {
      return [];
    }
    let text: string = '';
    try {
      text = fs.readTextSync(FqHomeCache.rankBoardPath(rankId, algo, categoryId));
    } catch (error) {
      return [];
    }
    const payload: Record<string, Object> | null = fqParseObject(text);
    if (payload === null) {
      return [];
    }
    const rawEntries: Object[] | null = fqAsArray(payload['entries']);
    if (rawEntries === null) {
      return [];
    }
    const entries: FqRankEntry[] = [];
    for (const rawEntry of rawEntries) {
      const rec: Record<string, Object> | null = fqAsRecord(rawEntry);
      if (rec === null) {
        continue;
      }
      const id: string = fqStr(rec, 'id');
      if (id.length === 0) {
        continue;
      }
      entries.push(new FqRankEntry(
        Math.trunc(fqNum(rec, 'position')),
        id,
        fqStr(rec, 'title'),
        fqStr(rec, 'cover'),
        fqStr(rec, 'author'),
        fqStr(rec, 'abstractText'),
        fqStr(rec, 'category'),
        Math.trunc(fqNum(rec, 'creationStatus')),
        Math.trunc(fqNum(rec, 'wordNumber')),
        Math.trunc(fqNum(rec, 'readCount')),
        Math.trunc(fqNum(rec, 'score')),
        fqStr(rec, 'kind'),
        fqStr(rec, 'seriesId'),
      ));
    }
    return entries;
  }
}
