/**
 * 章节说话人/情绪标注结果的持久化缓存（P3 补齐，派生缓存、不进备份）：
 * - 目录：filesDir/voice_annot_cache/（已登记 FqDataCleaner 清除清单）；
 * - 键：与内存标注缓存一致的完整 cacheKey（书/章/正文长度/方案签名/识别方式/情绪开关）；
 * - 只存「已定稿」的标注（识别方式关闭时的 L1 结果、或 AI 增强成功后的结果），
 *   L1 先行结果不落盘，避免下次直接命中 L1 而跳过 AI；
 * - 容量：最多 60 个文件，超出按修改时间淘汰最旧。
 */

import { common } from '@kit.AbilityKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { FqSpeakerRun, fqNormalizeEmotion } from './FqVoiceCast';
import { fqSafeCacheId } from './FqCacheConst';
import { fqAsArray, fqAsRecord, fqStr } from './FqJson';

const TAG: string = 'FqVoiceAnnotCache';
const FQ_ANNOT_DIR: string = 'voice_annot_cache';
const FQ_ANNOT_MAX_FILES: number = 60;
const FQ_ANNOT_MAX_RUNS: number = 5000;

export class FqVoiceAnnotCache {
  private static dir: string = '';

  public static init(context: common.Context): void {
    if (FqVoiceAnnotCache.dir.length > 0) {
      return;
    }
    FqVoiceAnnotCache.dir = `${context.filesDir}/${FQ_ANNOT_DIR}`;
    try {
      fs.mkdirSync(FqVoiceAnnotCache.dir, true);
    } catch (error) {
      // 已存在或创建失败（写时按需再建）
    }
  }

  private static pathFor(key: string): string {
    return `${FqVoiceAnnotCache.dir}/${fqSafeCacheId(key)}.json`;
  }

  /** 读取章节标注（命中返回 runs；未命中/损坏返回 null）。 */
  public static read(key: string): FqSpeakerRun[] | null {
    if (FqVoiceAnnotCache.dir.length === 0) {
      return null;
    }
    const path: string = FqVoiceAnnotCache.pathFor(key);
    try {
      if (!fs.accessSync(path)) {
        return null;
      }
      const text: string = fs.readTextSync(path);
      const root: Record<string, Object> | null = fqAsRecord(JSON.parse(text));
      if (root === null || fqStr(root, 'k') !== key) {
        return null;
      }
      const arr: Object[] | null = fqAsArray(root['r'] as Object);
      if (arr === null) {
        return null;
      }
      const runs: FqSpeakerRun[] = [];
      for (const item of arr) {
        if (runs.length >= FQ_ANNOT_MAX_RUNS) {
          break;
        }
        const rec: Record<string, Object> | null = fqAsRecord(item);
        if (rec === null) {
          continue;
        }
        const start: number = Number(rec['s']);
        const end: number = Number(rec['e']);
        if (!Number.isFinite(start) || !Number.isFinite(end) || end <= start || start < 0) {
          continue;
        }
        const roleId: string = fqStr(rec, 'r');
        const emotion: string = fqNormalizeEmotion(fqStr(rec, 'm'));
        runs.push(new FqSpeakerRun(Math.trunc(start), Math.trunc(end), roleId, emotion));
      }
      if (runs.length === 0) {
        return null;
      }
      return runs;
    } catch (error) {
      hilog.warn(0x0001, TAG, 'read failed: %{public}s', `${error}`);
      return null;
    }
  }

  /** 写入章节标注（紧凑 JSON；超出文件上限淘汰最旧）。 */
  public static write(key: string, runs: FqSpeakerRun[]): void {
    if (FqVoiceAnnotCache.dir.length === 0 || runs.length === 0) {
      return;
    }
    try {
      fs.mkdirSync(FqVoiceAnnotCache.dir, true);
      const records: Object[] = [];
      for (const run of runs) {
        const rec: Record<string, Object> = {};
        rec['s'] = run.start;
        rec['e'] = run.end;
        rec['r'] = run.roleId;
        if (run.emotion.length > 0) {
          rec['m'] = run.emotion;
        }
        records.push(rec);
      }
      const root: Record<string, Object> = {};
      root['k'] = key;
      root['r'] = records;
      const path: string = FqVoiceAnnotCache.pathFor(key);
      const file: fs.File = fs.openSync(path,
        fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
      try {
        fs.writeSync(file.fd, JSON.stringify(root));
      } finally {
        fs.closeSync(file);
      }
      FqVoiceAnnotCache.prune();
    } catch (error) {
      hilog.warn(0x0001, TAG, 'write failed: %{public}s', `${error}`);
    }
  }

  /** 清理旧文件：文件数超上限时按 mtime 淘汰最旧。 */
  private static prune(): void {
    try {
      const names: string[] = fs.listFileSync(FqVoiceAnnotCache.dir);
      if (names.length <= FQ_ANNOT_MAX_FILES) {
        return;
      }
      const items: FqAnnotFileRec[] = [];
      for (const name of names) {
        const path: string = `${FqVoiceAnnotCache.dir}/${name}`;
        try {
          const stat: fs.Stat = fs.statSync(path);
          items.push(new FqAnnotFileRec(path, stat.mtime * 1000));
        } catch (error) {
          // 单文件 stat 失败跳过
        }
      }
      items.sort((a: FqAnnotFileRec, b: FqAnnotFileRec): number => a.mtime - b.mtime);
      const removeCount: number = items.length - FQ_ANNOT_MAX_FILES;
      for (let i: number = 0; i < removeCount; i++) {
        try {
          fs.unlinkSync(items[i].path);
        } catch (error) {
          // 忽略删除失败
        }
      }
    } catch (error) {
      // 目录列举失败忽略
    }
  }
}

/** 标注缓存文件记录（mtime 排序用）。 */
class FqAnnotFileRec {
  readonly path: string;
  readonly mtime: number;

  constructor(path: string, mtime: number) {
    this.path = path;
    this.mtime = mtime;
  }
}
