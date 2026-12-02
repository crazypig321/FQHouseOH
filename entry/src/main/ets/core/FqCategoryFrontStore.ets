/**
 * 官方分类词表活取（/api/v1/category，代理 /reading/bookapi/new_category/front/v）。
 *
 * 探针实证（2026-11-30，probe_category3）：当前设备身份下服务端忽略
 * category_tab（6 个 tab 同返男频书词表，仅词序不同），故只活取男频表
 * （推荐/小说频道「男生」一级）；女生/出版/短剧/漫剧/漫画/听书词表维持
 * FqCategoryStore 静态转写。「热门标签」组是官方跨维度精选，载荷不含
 * （tag=1 仅 2 词），保留静态组；主题/角色/情节组按 rule.dim ×
 * down_category.dim 精确匹配重建，未入组新词（dim 10/1/3 等）官方 UI
 * 亦不展示，丢弃。
 *
 * 链路：启动读磁盘缓存秒应用 → 后台活取一次（会话级去重）→ 成功则
 * 缓存落盘 + 原位更新 FQ_CHANNEL_TREES（弹窗/分类流经引用自动可见）；
 * 任一环节失败保持现状（静态词表兜底），不阻断首页。
 */

import { common } from '@kit.AbilityKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { FqBackend } from './FqBackend';
import { FqCategoryGroup, fqUpdateMaleLiveGroups } from './FqCategoryStore';
import { fqAsArray, fqAsRecord, fqParseObject, fqStr } from './FqJson';
import { FqLog } from './FqLogStore';

const TAG: string = 'FqCategoryFront';
/** 磁盘缓存文件（files/category_front/male_groups.json）。 */
const FQ_CACHE_DIR: string = 'category_front';
const FQ_CACHE_FILE: string = 'male_groups.json';

export class FqCategoryFrontStore {
  private static filesDir: string = '';
  /** 会话内已发起过活取（成功与否都只试一次，避免重复请求）。 */
  private static refreshStarted: boolean = false;

  /** 初始化（进程内一次）：读磁盘缓存，命中即原位应用（下次启动秒生效）。 */
  public static init(context: common.Context): void {
    if (FqCategoryFrontStore.filesDir.length === 0) {
      FqCategoryFrontStore.filesDir = context.filesDir;
    }
    const groups: FqCategoryGroup[] = FqCategoryFrontStore.loadCache();
    if (groups.length > 0) {
      fqUpdateMaleLiveGroups(groups);
    }
  }

  /** 后台活取官方男频词表（会话一次；内部吞错，失败保持现状）。 */
  public static refresh(context: common.Context): void {
    if (FqCategoryFrontStore.refreshStarted) {
      return;
    }
    FqCategoryFrontStore.refreshStarted = true;
    const task = async (): Promise<void> => {
      await FqBackend.get().start(context);
      const payload: Record<string, Object> = await FqBackend.get().categoryFront(1);
      const groups: FqCategoryGroup[] = FqCategoryFrontStore.parseGroups(payload);
      if (groups.length === 0) {
        return;
      }
      FqCategoryFrontStore.saveCache(groups);
      fqUpdateMaleLiveGroups(groups);
    };
    task().catch((error: BusinessError): void => {
      FqLog.w('home', `分类词表活取失败: ${error.message}`);
    });
  }

  /**
   * 官方载荷 → 词组（legacy schema：data.rule.dim[] 维度 + data.down_category[]
   * 瓦片）。组按 rule.dim 顺序（跳过 value 0「全部」），瓦片按 dim 串精确
   * 归组、组内去重；载荷缺失/空组返回空数组（调用方保持静态词表）。
   */
  private static parseGroups(payload: Record<string, Object>): FqCategoryGroup[] {
    const data: Record<string, Object> | null = fqAsRecord(payload['data']);
    if (data === null) {
      return [];
    }
    const rule: Record<string, Object> | null = fqAsRecord(data['rule']);
    if (rule === null) {
      return [];
    }
    const rawDims: Object[] | null = fqAsArray(rule['dim']);
    const rawTiles: Object[] | null = fqAsArray(data['down_category']);
    if (rawDims === null || rawTiles === null || rawTiles.length === 0) {
      return [];
    }
    // 维度表：name + value（value '0' 为「全部」，不下瓦片，跳过）。
    const dimLabels: string[] = [];
    const dimValues: string[] = [];
    for (const rawDim of rawDims) {
      const rec: Record<string, Object> | null = fqAsRecord(rawDim);
      if (rec === null) {
        continue;
      }
      const name: string = fqStr(rec, 'name');
      const value: string = fqStr(rec, 'value');
      if (name.length === 0 || value === '0' || value.length === 0) {
        continue;
      }
      dimLabels.push(name);
      dimValues.push(value);
    }
    if (dimLabels.length === 0) {
      return [];
    }
    // 瓦片按 dim 精确归组（未入组新词丢弃），组内同名去重。
    const wordSets: string[][] = [];
    const seen: Set<string>[] = [];
    for (let i = 0; i < dimLabels.length; i++) {
      wordSets.push([]);
      seen.push(new Set<string>());
    }
    for (const rawTile of rawTiles) {
      const rec: Record<string, Object> | null = fqAsRecord(rawTile);
      if (rec === null) {
        continue;
      }
      const name: string = fqStr(rec, 'name');
      if (name.length === 0) {
        continue;
      }
      const dim: string = fqStr(rec, 'dim');
      const index: number = dimValues.indexOf(dim);
      if (index < 0 || seen[index].has(name)) {
        continue;
      }
      seen[index].add(name);
      wordSets[index].push(name);
    }
    const groups: FqCategoryGroup[] = [];
    for (let i = 0; i < dimLabels.length; i++) {
      if (wordSets[i].length > 0) {
        groups.push(new FqCategoryGroup(dimLabels[i], wordSets[i]));
      }
    }
    return groups;
  }

  private static cachePath(): string {
    return `${FqCategoryFrontStore.filesDir}/${FQ_CACHE_DIR}/${FQ_CACHE_FILE}`;
  }

  /** 缓存落盘（失败静默，下次成功覆盖）。 */
  private static saveCache(groups: FqCategoryGroup[]): void {
    if (FqCategoryFrontStore.filesDir.length === 0) {
      return;
    }
    const recs: Record<string, Object>[] = [];
    for (const group of groups) {
      const words: Record<string, Object> = { 'label': group.label };
      const list: Object[] = [];
      for (const word of group.categories) {
        list.push(word);
      }
      words['words'] = list;
      recs.push(words);
    }
    const payload: Record<string, Object> = { 'groups': recs };
    let file: fs.File | null = null;
    try {
      fs.mkdirSync(`${FqCategoryFrontStore.filesDir}/${FQ_CACHE_DIR}`, true);
    } catch (error) {
      // 已存在
    }
    try {
      file = fs.openSync(FqCategoryFrontStore.cachePath(),
        fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
      fs.writeSync(file.fd, JSON.stringify(payload));
      fs.closeSync(file);
    } catch (error) {
      const err = error as BusinessError;
      hilog.warn(0x0001, TAG, `saveCache failed: code=${err.code}`);
      if (file !== null) {
        try {
          fs.closeSync(file);
        } catch (closeError) {
          // 忽略
        }
      }
    }
  }

  /** 读缓存；无缓存/损坏返回空数组。 */
  private static loadCache(): FqCategoryGroup[] {
    if (FqCategoryFrontStore.filesDir.length === 0) {
      return [];
    }
    let text: string = '';
    try {
      text = fs.readTextSync(FqCategoryFrontStore.cachePath());
    } catch (error) {
      return [];
    }
    const payload: Record<string, Object> | null = fqParseObject(text);
    if (payload === null) {
      return [];
    }
    const rawGroups: Object[] | null = fqAsArray(payload['groups']);
    if (rawGroups === null) {
      return [];
    }
    const groups: FqCategoryGroup[] = [];
    for (const rawGroup of rawGroups) {
      const rec: Record<string, Object> | null = fqAsRecord(rawGroup);
      if (rec === null) {
        continue;
      }
      const label: string = fqStr(rec, 'label');
      const rawWords: Object[] | null = fqAsArray(rec['words']);
      if (label.length === 0 || rawWords === null) {
        continue;
      }
      const words: string[] = [];
      for (const rawWord of rawWords) {
        if (typeof rawWord === 'string' && rawWord.length > 0) {
          words.push(rawWord);
        }
      }
      if (words.length > 0) {
        groups.push(new FqCategoryGroup(label, words));
      }
    }
    return groups;
  }
}
