/**
 * 书架连载状态持久缓存（kind:id → creationStatus）。
 *
 * 书架封面角标与「连载状态」筛选共用：曾打开过详情页的条目可直接取详情缓存，
 * 无缓存的条目由书架页后台联网拉详情补全后落盘到这里，下次进书架直接命中不再请求。
 * 仅缓存已知状态（0 完结 / 1 连载中 / 4 停更），未知不落盘。
 */

import preferences from '@ohos.data.preferences';
import { common } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { fqAsArray, fqAsInt, fqAsRecord, fqStr } from './FqJson';

const FQ_SERIAL_STATUS_STORE_NAME: string = 'fq_serial_status';
const FQ_SERIAL_STATUS_KEY_ITEMS: string = 'items';

export class FqSerialStatusStore {
  private static pref: preferences.Preferences | null = null;
  private static statuses: Map<string, number> = new Map<string, number>();

  public static init(context: common.Context): void {
    if (FqSerialStatusStore.pref !== null) {
      return;
    }
    try {
      FqSerialStatusStore.pref =
        preferences.getPreferencesSync(context, { name: FQ_SERIAL_STATUS_STORE_NAME });
    } catch (error) {
      FqSerialStatusStore.pref = null;
      return;
    }
    let text: string = '';
    try {
      const raw: preferences.ValueType = FqSerialStatusStore.pref.getSync(FQ_SERIAL_STATUS_KEY_ITEMS, '');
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
        const status: number = fqAsInt(rec['status'], -1);
        if (kind.length === 0 || id.length === 0
          || (status !== 0 && status !== 1 && status !== 4)) {
          continue;
        }
        FqSerialStatusStore.statuses.set(`${kind}:${id}`, status);
      }
    } catch (error) {
      // 损坏缓存按空处理
    }
  }

  /** 连载状态（0 完结 / 1 连载中 / 4 停更）；未知 -1。 */
  public static get(kind: string, id: string): number {
    const value: number | undefined = FqSerialStatusStore.statuses.get(`${kind}:${id}`);
    if (value !== undefined) {
      return value;
    }
    return -1;
  }

  /** 写入已知状态（内存即时 + 落盘异步）；仅接受 0/1/4。 */
  public static put(kind: string, id: string, status: number): void {
    if (kind.length === 0 || id.length === 0
      || (status !== 0 && status !== 1 && status !== 4)) {
      return;
    }
    FqSerialStatusStore.statuses.set(`${kind}:${id}`, status);
    FqSerialStatusStore.persist();
  }

  private static persist(): void {
    const pref: preferences.Preferences | null = FqSerialStatusStore.pref;
    if (pref === null) {
      return;
    }
    const recs: Object[] = [];
    FqSerialStatusStore.statuses.forEach((status: number, key: string): void => {
      const sep: number = key.indexOf(':');
      if (sep <= 0 || sep === key.length - 1) {
        return;
      }
      const rec: Record<string, Object> = {};
      rec['kind'] = key.substring(0, sep);
      rec['id'] = key.substring(sep + 1);
      rec['status'] = status;
      recs.push(rec);
    });
    try {
      pref.putSync(FQ_SERIAL_STATUS_KEY_ITEMS, JSON.stringify(recs));
      pref.flush().catch((_error: BusinessError): void => {
        // 落盘失败不阻断
      });
    } catch (error) {
      // 忽略写入失败
    }
  }
}
