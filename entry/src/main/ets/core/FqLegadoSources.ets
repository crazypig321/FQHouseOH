/**
 * Legado 书源库（filesDir/legado/sources.json，文件存储 + 原子写）。
 *
 * 书源含大段 jsLib/登录 UI，超出 preferences KV 适合体积，用单 JSON 文档落盘：
 * {version:1, sources:[{sourceUrl,name,group,enabled,addedAtMs,sourceJson}]}。
 * sourceJson 为书源原始 JSON 的规范化串（JSON.stringify 重排），请求后端时
 * 随行携带原样回传；按 bookSourceUrl 去重，重复导入 = 覆盖更新（保留启停态）。
 * 引擎运行时状态（cookie/会话/jsLib 缓存）由 rust 侧落 filesDir/legado/ 其余
 * 子目录，「清除所有数据」按目录整体删除（FqDataCleaner 的 legado 条目）。
 */

import { common } from '@kit.AbilityKit';
import { util } from '@kit.ArkTS';
import { fileIo } from '@kit.CoreFileKit';
import { fqAsArray, fqAsInt, fqAsRecord, fqBool, fqStr, fqParseObject } from './FqJson';
import { fqStoreBus } from './FqStoreBus';

/** 书源条数上限（对齐书旗/七猫第三方源体量，防超大书源包拖垮启动加载）。 */
export const FQ_LEGADO_MAX_SOURCES: number = 200;

/** 书源条目：展示元信息 + 原始 JSON（sourceJson 请求时随行回传后端）。 */
export class FqLegadoSourceEntry {
  public sourceUrl: string = '';
  public name: string = '';
  public group: string = '';
  public enabled: boolean = true;
  public addedAtMs: number = 0;
  public sourceJson: string = '';

  constructor() {
  }

  /** 备份/落盘记录。 */
  toRecord(): Record<string, Object> {
    const record: Record<string, Object> = {
      'sourceUrl': this.sourceUrl,
      'name': this.name,
      'group': this.group,
      'enabled': this.enabled,
      'addedAtMs': this.addedAtMs,
      'sourceJson': this.sourceJson,
    };
    return record;
  }

  /** 从备份/落盘记录还原；sourceUrl/sourceJson 缺失返回 null。 */
  static fromRecord(rec: Record<string, Object>): FqLegadoSourceEntry | null {
    const sourceUrl: string = fqStr(rec, 'sourceUrl').trim();
    const sourceJson: string = fqStr(rec, 'sourceJson');
    if (sourceUrl.length === 0 || sourceJson.length === 0) {
      return null;
    }
    const entry: FqLegadoSourceEntry = new FqLegadoSourceEntry();
    entry.sourceUrl = sourceUrl;
    entry.name = fqStr(rec, 'name');
    entry.group = fqStr(rec, 'group');
    entry.enabled = fqBool(rec, 'enabled');
    entry.addedAtMs = fqAsInt(rec['addedAtMs'], 0);
    entry.sourceJson = sourceJson;
    return entry;
  }
}

export class FqLegadoSourcesStore {
  private static readonly instance: FqLegadoSourcesStore = new FqLegadoSourcesStore();

  private entries: FqLegadoSourceEntry[] = [];
  private loaded: boolean = false;
  private filePath: string = '';

  private constructor() {
  }

  public static get(): FqLegadoSourcesStore {
    return FqLegadoSourcesStore.instance;
  }

  /** 启动加载（EntryAbility init 序列调用；幂等）。 */
  public init(context: common.Context): void {
    if (this.loaded) {
      return;
    }
    this.loaded = true;
    this.filePath = `${context.filesDir}/legado/sources.json`;
    this.load();
  }

  /** 全部书源（展示序：按名称排序，稳定不重排）。 */
  public all(): FqLegadoSourceEntry[] {
    return this.entries;
  }

  /** 按 bookSourceUrl 查找。 */
  public bySourceUrl(sourceUrl: string): FqLegadoSourceEntry | null {
    const key: string = sourceUrl.trim();
    for (const entry of this.entries) {
      if (entry.sourceUrl === key) {
        return entry;
      }
    }
    return null;
  }

  /**
   * 导入书源配置文本（粘贴/本地文件/网络下载共用）：
   * 支持单对象与数组两种形态；按 bookSourceUrl 去重，已存在 = 覆盖更新
   * （保留启停态与入库时间）。返回新增条数；内容无效抛错。
   */
  public importText(text: string): number {
    const trimmed: string = this.stripBom(text).trim();
    if (trimmed.length === 0) {
      throw new Error('导入内容为空');
    }
    let parsed: Object | null = null;
    try {
      parsed = JSON.parse(trimmed);
    } catch (error) {
      throw new Error('导入内容不是有效的书源 JSON');
    }
    const records: Record<string, Object>[] = [];
    if (Array.isArray(parsed)) {
      const rows: Object[] | null = fqAsArray(parsed);
      if (rows !== null) {
        for (const row of rows) {
          const rec: Record<string, Object> | null = fqAsRecord(row);
          if (rec !== null) {
            records.push(rec);
          }
        }
      }
    } else {
      const rec: Record<string, Object> | null = fqAsRecord(parsed);
      if (rec === null) {
        throw new Error('导入内容不是有效的书源 JSON');
      }
      records.push(rec);
    }
    if (records.length === 0) {
      throw new Error('书源内容为空');
    }
    let added: number = 0;
    for (const rec of records) {
      const sourceUrl: string = fqStr(rec, 'bookSourceUrl').trim();
      if (sourceUrl.length === 0) {
        continue;
      }
      const sourceJson: string = JSON.stringify(rec);
      if (sourceJson.length === 0) {
        continue;
      }
      const name: string = fqStr(rec, 'bookSourceName').trim();
      const group: string = fqStr(rec, 'bookSourceGroup').trim();
      const existing: FqLegadoSourceEntry | null = this.bySourceUrl(sourceUrl);
      if (existing !== null) {
        existing.sourceJson = sourceJson;
        if (name.length > 0) {
          existing.name = name;
        }
        existing.group = group;
        continue;
      }
      if (this.entries.length >= FQ_LEGADO_MAX_SOURCES) {
        break;
      }
      const entry: FqLegadoSourceEntry = new FqLegadoSourceEntry();
      entry.sourceUrl = sourceUrl;
      entry.name = name.length > 0 ? name : sourceUrl;
      entry.group = group;
      entry.enabled = true;
      entry.addedAtMs = Date.now();
      entry.sourceJson = sourceJson;
      this.entries.push(entry);
      added++;
    }
    this.save();
    fqStoreBus.legadoSourceVersion++;
    return added;
  }

  /** 启停书源；不存在返回 false。 */
  public setEnabled(sourceUrl: string, enabled: boolean): boolean {
    const entry: FqLegadoSourceEntry | null = this.bySourceUrl(sourceUrl);
    if (entry === null || entry.enabled === enabled) {
      return false;
    }
    entry.enabled = enabled;
    this.save();
    fqStoreBus.legadoSourceVersion++;
    return true;
  }

  /** 删除书源；不存在返回 false。 */
  public remove(sourceUrl: string): boolean {
    const key: string = sourceUrl.trim();
    let removed: boolean = false;
    for (let index: number = this.entries.length - 1; index >= 0; index--) {
      if (this.entries[index].sourceUrl === key) {
        this.entries.splice(index, 1);
        removed = true;
      }
    }
    if (removed) {
      this.save();
      fqStoreBus.legadoSourceVersion++;
    }
    return removed;
  }

  /** 备份恢复：批量合并条目记录（importText 的记录版，导入文本解析后共用）。 */
  public importRecords(records: Record<string, Object>[]): number {
    let added: number = 0;
    for (const rec of records) {
      const sourceUrl: string = fqStr(rec, 'sourceUrl').trim();
      const sourceJson: string = fqStr(rec, 'sourceJson');
      if (sourceUrl.length === 0 || sourceJson.length === 0) {
        continue;
      }
      const existing: FqLegadoSourceEntry | null = this.bySourceUrl(sourceUrl);
      if (existing !== null) {
        existing.sourceJson = sourceJson;
        existing.name = fqStr(rec, 'name');
        existing.group = fqStr(rec, 'group');
        continue;
      }
      if (this.entries.length >= FQ_LEGADO_MAX_SOURCES) {
        break;
      }
      const entry: FqLegadoSourceEntry | null = FqLegadoSourceEntry.fromRecord(rec);
      if (entry === null) {
        continue;
      }
      this.entries.push(entry);
      added++;
    }
    this.save();
    fqStoreBus.legadoSourceVersion++;
    return added;
  }

  /** 去掉 UTF-8 BOM（书源文件常带）。 */
  private stripBom(text: string): string {
    return text.length > 0 && text.charCodeAt(0) === 0xFEFF ? text.substring(1) : text;
  }

  private load(): void {
    this.entries = [];
    if (this.filePath.length === 0) {
      return;
    }
    try {
      if (!fileIo.accessSync(this.filePath)) {
        return;
      }
      const file: fileIo.File = fileIo.openSync(this.filePath, fileIo.OpenMode.READ_ONLY);
      let text: string = '';
      try {
        const stat: fileIo.Stat = fileIo.statSync(file.fd);
        const buffer: ArrayBuffer = new ArrayBuffer(stat.size);
        fileIo.readSync(file.fd, buffer);
        text = this.decodeText(buffer);
      } finally {
        fileIo.closeSync(file);
      }
      const doc: Record<string, Object> | null = fqParseObject(text);
      if (doc === null) {
        return;
      }
      const rows: Object[] | null = fqAsArray(doc['sources']);
      if (rows === null) {
        return;
      }
      for (const row of rows) {
        const rec: Record<string, Object> | null = fqAsRecord(row);
        if (rec === null) {
          continue;
        }
        const entry: FqLegadoSourceEntry | null = FqLegadoSourceEntry.fromRecord(rec);
        if (entry !== null && this.bySourceUrl(entry.sourceUrl) === null) {
          this.entries.push(entry);
        }
      }
    } catch (error) {
      // 损坏文件不阻断启动：按空库继续，下次保存覆盖
      this.entries = [];
    }
  }

  /** 原子写：先落 tmp 再 rename，写一半崩溃不损坏原库。 */
  private save(): void {
    if (this.filePath.length === 0) {
      return;
    }
    const records: Object[] = [];
    for (const entry of this.entries) {
      records.push(entry.toRecord());
    }
    const doc: Record<string, Object> = {
      'version': 1,
      'sources': records,
    };
    const text: string = JSON.stringify(doc);
    const tmpPath: string = `${this.filePath}.tmp`;
    try {
      const file: fileIo.File = fileIo.openSync(tmpPath,
        fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC);
      try {
        fileIo.writeSync(file.fd, text);
      } finally {
        fileIo.closeSync(file);
      }
      try {
        if (fileIo.accessSync(this.filePath)) {
          fileIo.unlinkSync(this.filePath);
        }
      } catch (unlinkError) {
        // 旧文件不存在/已清理，直接落新文件
      }
      fileIo.renameSync(tmpPath, this.filePath);
    } catch (error) {
      // 保存失败不抛错打断操作流程（下次变更重试）
    }
  }

  private decodeText(buffer: ArrayBuffer): string {
    const decoder: util.TextDecoder = util.TextDecoder.create('utf-8', { fatal: false });
    return decoder.decodeWithStream(new Uint8Array(buffer), { stream: false });
  }
}

/** 全局单例访问（页面/备份链路统一走 get()）。 */
export function fqLegadoSources(): FqLegadoSourcesStore {
  return FqLegadoSourcesStore.get();
}
