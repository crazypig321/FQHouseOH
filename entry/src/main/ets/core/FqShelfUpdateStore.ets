/**
 * 书架更新检测持久缓存（kind:id → { count 章节基线, update 有更新 }）。
 *
 * count = 上次检测时的章节/话总数（0 = 未检测过，无法判定更新）；
 * update = 检测到新章节的「有更新」角标状态，打开作品后清除（clearUpdate），
 * 后续检测未再增长时保持（粘性，直到用户打开过才消失）。
 */

import preferences from '@ohos.data.preferences';
import { common } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { fqAsArray, fqAsInt, fqAsRecord, fqStr } from './FqJson';

// v2：基线语义改为「首次检测用详情缓存种子」，换名作废 v1 期间存下的污染基线
const FQ_SHELF_UPDATE_STORE_NAME: string = 'fq_shelf_update_v2';
const FQ_SHELF_UPDATE_KEY_ITEMS: string = 'items';

/** 单条检测结果（内存态）。 */
class FqShelfUpdateRecord {
  readonly count: number;
  readonly update: boolean;

  constructor(count: number, update: boolean) {
    this.count = count;
    this.update = update;
  }
}

export class FqShelfUpdateStore {
  private static pref: preferences.Preferences | null = null;
  private static records: Map<string, FqShelfUpdateRecord> = new Map<string, FqShelfUpdateRecord>();

  public static init(context: common.Context): void {
    if (FqShelfUpdateStore.pref !== null) {
      return;
    }
    try {
      FqShelfUpdateStore.pref =
        preferences.getPreferencesSync(context, { name: FQ_SHELF_UPDATE_STORE_NAME });
    } catch (error) {
      FqShelfUpdateStore.pref = null;
      return;
    }
    let text: string = '';
    try {
      const raw: preferences.ValueType = FqShelfUpdateStore.pref.getSync(FQ_SHELF_UPDATE_KEY_ITEMS, '');
      if (typeof raw === 'string') {
        text = raw;
      }
    } catch (error) {
      return;
    }
    if (text.length === 0) {
      return;
    }
    try {
      const parsed: Object | null = JSON.parse(text);
      const arr: Object[] | null = fqAsArray(parsed);
      if (arr === null) {
        return;
      }
      for (const entry of arr) {
        const rec: Record<string, Object> | null = fqAsRecord(entry);
        if (rec === null) {
          continue;
        }
        const kind: string = fqStr(rec, 'kind');
        const id: string = fqStr(rec, 'id');
        const count: number = fqAsInt(rec['count'], 0);
        const updateRaw: Object | undefined = rec['update'];
        if (kind.length === 0 || id.length === 0 || count < 0) {
          continue;
        }
        FqShelfUpdateStore.records.set(`${kind}:${id}`,
          new FqShelfUpdateRecord(count, updateRaw === true));
      }
    } catch (error) {
      // 损坏缓存按空处理
    }
  }

  /** 已知章节总数（0 = 未检测过）。 */
  public static getCount(kind: string, id: string): number {
    const rec: FqShelfUpdateRecord | undefined = FqShelfUpdateStore.records.get(`${kind}:${id}`);
    if (rec !== undefined) {
      return rec.count;
    }
    return 0;
  }

  /** 是否有未读更新（「有更新」角标）。 */
  public static hasUpdate(kind: string, id: string): boolean {
    const rec: FqShelfUpdateRecord | undefined = FqShelfUpdateStore.records.get(`${kind}:${id}`);
    if (rec !== undefined) {
      return rec.update;
    }
    return false;
  }

  /** 写入检测结果：count 章节总数（>0 才落盘）；update 角标状态。 */
  public static put(kind: string, id: string, count: number, update: boolean): void {
    if (kind.length === 0 || id.length === 0 || count <= 0) {
      return;
    }
    FqShelfUpdateStore.records.set(`${kind}:${id}`, new FqShelfUpdateRecord(count, update));
    FqShelfUpdateStore.persist();
  }

  /** 打开作品后清除更新角标（章节基线保留，供下次检测比较）。 */
  public static clearUpdate(kind: string, id: string): void {
    const key: string = `${kind}:${id}`;
    const rec: FqShelfUpdateRecord | undefined = FqShelfUpdateStore.records.get(key);
    if (rec === undefined || !rec.update) {
      return;
    }
    FqShelfUpdateStore.records.set(key, new FqShelfUpdateRecord(rec.count, false));
    FqShelfUpdateStore.persist();
  }

  private static persist(): void {
    const pref: preferences.Preferences | null = FqShelfUpdateStore.pref;
    if (pref === null) {
      return;
    }
    const recs: Object[] = [];
    FqShelfUpdateStore.records.forEach((rec: FqShelfUpdateRecord, key: string): void => {
      const sep: number = key.indexOf(':');
      if (sep <= 0 || sep === key.length - 1) {
        return;
      }
      const item: Record<string, Object> = {};
      item['kind'] = key.substring(0, sep);
      item['id'] = key.substring(sep + 1);
      item['count'] = rec.count;
      item['update'] = rec.update;
      recs.push(item);
    });
    try {
      pref.putSync(FQ_SHELF_UPDATE_KEY_ITEMS, JSON.stringify(recs));
      pref.flush().catch((_error: BusinessError): void => {
        // 落盘失败不阻断
      });
    } catch (error) {
      // 忽略写入失败
    }
  }
}
