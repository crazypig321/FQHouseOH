/**
 * 书源全局偏好（与书源管理页排序/分组、发现页浏览偏好共用 fq_legado_prefs KV，
 * 「清除所有数据」已由 FqDataCleaner 的 fq_legado_prefs 条目覆盖）：
 * - 搜索并发数：聚合搜索/换源搜索同时请求的书源数（开源阅读默认 16）；
 * - 章节预下载：书源小说阅读时后台预缓存后续章节正文的数量（0 = 关闭）。
 */

import preferences from '@ohos.data.preferences';
import { common } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';

const FQ_LEGADO_PREF_STORE_NAME: string = 'fq_legado_prefs';
const FQ_LEGADO_PREF_CONCURRENCY: string = 'search_concurrency';
const FQ_LEGADO_PREF_CHAPTER_PRELOAD: string = 'chapter_preload';

/** 并发数可选项（菜单展示顺序）。 */
export const FQ_LEGADO_CONCURRENCY_OPTIONS: number[] = [1, 2, 4, 8, 12, 16, 24, 32];
/** 章节预下载可选项（0 = 关闭）。 */
export const FQ_LEGADO_CHAPTER_PRELOAD_OPTIONS: number[] = [0, 1, 2, 3, 5, 10];
/** 默认并发数（对齐开源阅读 Legado 默认 16）。 */
export const FQ_LEGADO_DEFAULT_CONCURRENCY: number = 16;
/** 默认章节预下载数量（关闭，避免默认耗流量）。 */
export const FQ_LEGADO_DEFAULT_CHAPTER_PRELOAD: number = 0;

/** 书源全局偏好读写（static；pref 句柄惰性初始化）。 */
export class FqLegadoPrefs {
  private static pref: preferences.Preferences | null = null;

  private static ensure(context: common.Context): preferences.Preferences | null {
    if (FqLegadoPrefs.pref !== null) {
      return FqLegadoPrefs.pref;
    }
    try {
      FqLegadoPrefs.pref = preferences.getPreferencesSync(context,
        { name: FQ_LEGADO_PREF_STORE_NAME });
    } catch (error) {
      FqLegadoPrefs.pref = null;
    }
    return FqLegadoPrefs.pref;
  }

  /** 搜索并发数（默认 16；越界回默认）。 */
  public static concurrency(context: common.Context): number {
    const pref: preferences.Preferences | null = FqLegadoPrefs.ensure(context);
    if (pref === null) {
      return FQ_LEGADO_DEFAULT_CONCURRENCY;
    }
    try {
      const raw: preferences.ValueType = pref.getSync(FQ_LEGADO_PREF_CONCURRENCY,
        FQ_LEGADO_DEFAULT_CONCURRENCY);
      if (typeof raw === 'number' && raw >= 1 && raw <= 64) {
        return Math.trunc(raw);
      }
    } catch (error) {
      // 读取失败回默认
    }
    return FQ_LEGADO_DEFAULT_CONCURRENCY;
  }

  /** 写搜索并发数（越界忽略）。 */
  public static setConcurrency(context: common.Context, value: number): void {
    const pref: preferences.Preferences | null = FqLegadoPrefs.ensure(context);
    if (pref === null || value < 1 || value > 64) {
      return;
    }
    try {
      pref.putSync(FQ_LEGADO_PREF_CONCURRENCY, Math.trunc(value));
      pref.flush().catch((_error: BusinessError): void => {
        // 落盘失败不阻断
      });
    } catch (error) {
      // 忽略写入失败
    }
  }

  /** 章节预下载数量（0 = 关闭；越界回默认）。 */
  public static chapterPreload(context: common.Context): number {
    const pref: preferences.Preferences | null = FqLegadoPrefs.ensure(context);
    if (pref === null) {
      return FQ_LEGADO_DEFAULT_CHAPTER_PRELOAD;
    }
    try {
      const raw: preferences.ValueType = pref.getSync(FQ_LEGADO_PREF_CHAPTER_PRELOAD,
        FQ_LEGADO_DEFAULT_CHAPTER_PRELOAD);
      if (typeof raw === 'number' && raw >= 0 && raw <= 50) {
        return Math.trunc(raw);
      }
    } catch (error) {
      // 读取失败回默认
    }
    return FQ_LEGADO_DEFAULT_CHAPTER_PRELOAD;
  }

  /** 写章节预下载数量。 */
  public static setChapterPreload(context: common.Context, value: number): void {
    const pref: preferences.Preferences | null = FqLegadoPrefs.ensure(context);
    if (pref === null || value < 0 || value > 50) {
      return;
    }
    try {
      pref.putSync(FQ_LEGADO_PREF_CHAPTER_PRELOAD, Math.trunc(value));
      pref.flush().catch((_error: BusinessError): void => {
        // 落盘失败不阻断
      });
    } catch (error) {
      // 忽略写入失败
    }
  }
}
