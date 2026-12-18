/**
 * Legado 书源库（filesDir/legado/sources.json，文件存储 + 原子写）。
 *
 * 书源含大段 jsLib/登录 UI，超出 preferences KV 适合体积，用单 JSON 文档落盘：
 * {version:1, sources:[{sourceUrl,name,group,enabled,addedAtMs,sourceJson}]}。
 * sourceJson 为书源原始 JSON 的规范化串（JSON.stringify 重排），请求后端时
 * 随行携带原样回传；按 bookSourceUrl 去重，重复导入 = 覆盖更新（保留启停态）。
 * 启动注册只记路径不加载（init），整文件读取 + JSON.parse 延迟到首次访问
 * （ensureLoaded），大书源包不拖累冷启动；byUrl Map 索引保证去重/查找 O(1)。
 * 引擎运行时状态（cookie/会话/jsLib 缓存）由 rust 侧落 filesDir/legado/ 其余
 * 子目录，「清除所有数据」按目录整体删除（FqDataCleaner 的 legado 条目）。
 */

import { common } from '@kit.AbilityKit';
import { util } from '@kit.ArkTS';
import { fileIo } from '@kit.CoreFileKit';
import { fqAsArray, fqAsInt, fqAsRecord, fqBool, fqStr, fqParseObject } from './FqJson';
import { fqStoreBus } from './FqStoreBus';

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
  /** sourceUrl → 条目索引（与 entries 同步维护，去重/查找 O(1)）。 */
  private byUrl: Map<string, FqLegadoSourceEntry> = new Map<string, FqLegadoSourceEntry>();
  private initialized: boolean = false;
  private loaded: boolean = false;
  private filePath: string = '';

  private constructor() {
  }

  public static get(): FqLegadoSourcesStore {
    return FqLegadoSourcesStore.instance;
  }

  /** 启动注册（EntryAbility init 序列调用；幂等）：只登记落盘路径，
   *  实际加载延迟到首次访问（ensureLoaded），大书源包不拖冷启动。 */
  public init(context: common.Context): void {
    if (this.initialized) {
      return;
    }
    this.initialized = true;
    this.filePath = `${context.filesDir}/legado/sources.json`;
  }

  /** 懒加载（首次访问触发；未注册路径或已加载为空操作）。 */
  private ensureLoaded(): void {
    if (!this.initialized || this.loaded) {
      return;
    }
    this.loaded = true;
    this.load();
  }

  /** 全部书源（入库序；页面侧自行过滤与排序）。 */
  public all(): FqLegadoSourceEntry[] {
    this.ensureLoaded();
    return this.entries;
  }

  /** 按 bookSourceUrl 查找。 */
  public bySourceUrl(sourceUrl: string): FqLegadoSourceEntry | null {
    this.ensureLoaded();
    const entry: FqLegadoSourceEntry | undefined = this.byUrl.get(sourceUrl.trim());
    return entry === undefined ? null : entry;
  }

  /**
   * 导入书源配置文本（粘贴/本地文件/网络下载共用）：
   * 支持单对象与数组两种形态；按 bookSourceUrl 去重，已存在 = 覆盖更新
   * （保留启停态与入库时间）。返回新增条数；内容无效抛错。
   */
  public importText(text: string): number {
    this.ensureLoaded();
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
      const existing: FqLegadoSourceEntry | undefined = this.byUrl.get(sourceUrl);
      if (existing !== undefined) {
        existing.sourceJson = sourceJson;
        if (name.length > 0) {
          existing.name = name;
        }
        existing.group = group;
        continue;
      }
      const entry: FqLegadoSourceEntry = new FqLegadoSourceEntry();
      entry.sourceUrl = sourceUrl;
      entry.name = name.length > 0 ? name : sourceUrl;
      entry.group = group;
      entry.enabled = true;
      entry.addedAtMs = Date.now();
      entry.sourceJson = sourceJson;
      this.entries.push(entry);
      this.byUrl.set(sourceUrl, entry);
      added++;
    }
    this.save();
    fqStoreBus.legadoSourceVersion++;
    return added;
  }

  /** 启停书源；不存在返回 false。 */
  /** 可视化编辑保存：替换书源 JSON（名称/分组同步派生；地址不可改，避免级联数据脱钩）。 */
  public updateJson(sourceUrl: string, sourceJson: string): boolean {
    this.ensureLoaded();
    const entry: FqLegadoSourceEntry | undefined = this.byUrl.get(sourceUrl.trim());
    const rec: Record<string, Object> | null = fqParseObject(sourceJson);
    if (entry === undefined || rec === null) {
      return false;
    }
    entry.sourceJson = sourceJson;
    entry.name = fqStr(rec, 'bookSourceName');
    entry.group = fqStr(rec, 'bookSourceGroup');
    this.save();
    fqStoreBus.legadoSourceVersion++;
    return true;
  }

  public setEnabled(sourceUrl: string, enabled: boolean): boolean {    this.ensureLoaded();
    const entry: FqLegadoSourceEntry | undefined = this.byUrl.get(sourceUrl.trim());
    if (entry === undefined || entry.enabled === enabled) {
      return false;
    }
    entry.enabled = enabled;
    this.save();
    fqStoreBus.legadoSourceVersion++;
    return true;
  }

  /** 删除书源；不存在返回 false。 */
  public remove(sourceUrl: string): boolean {
    this.ensureLoaded();
    const key: string = sourceUrl.trim();
    const entry: FqLegadoSourceEntry | undefined = this.byUrl.get(key);
    if (entry === undefined) {
      return false;
    }
    const index: number = this.entries.indexOf(entry);
    if (index >= 0) {
      this.entries.splice(index, 1);
    }
    this.byUrl.delete(key);
    this.save();
    fqStoreBus.legadoSourceVersion++;
    return true;
  }

  /**
   * 批量修改分组（书源管理页批量「转移分组」）：entry.group 与 sourceJson 的
   * bookSourceGroup 同步改写（导出/回传后端保持一致）；单次落盘 + 单次版本广播。
   * group 传空串 = 清除分组。返回实际修改条数（地址不存在或分组未变跳过）。
   */
  public setGroupMany(sourceUrls: string[], group: string): number {
    this.ensureLoaded();
    const target: string = group.trim();
    let changed: number = 0;
    for (const url of sourceUrls) {
      const entry: FqLegadoSourceEntry | undefined = this.byUrl.get(url.trim());
      if (entry === undefined || entry.group === target) {
        continue;
      }
      entry.group = target;
      entry.sourceJson = this.rewriteSourceJsonGroup(entry.sourceJson, target);
      changed++;
    }
    if (changed > 0) {
      this.save();
      fqStoreBus.legadoSourceVersion++;
    }
    return changed;
  }

  /** 批量追加分组 token（保留书源原有分组；书源调试失败自动归入「失效书源」用）；
   *  单次落盘 + 单次版本广播；返回实际修改条数。 */
  public addGroupTokenMany(sourceUrls: string[], token: string): number {
    this.ensureLoaded();
    const key: string = token.trim();
    if (key.length === 0) {
      return 0;
    }
    let changed: number = 0;
    for (const url of sourceUrls) {
      const entry: FqLegadoSourceEntry | undefined = this.byUrl.get(url.trim());
      if (entry === undefined) {
        continue;
      }
      const tokens: string[] = this.splitGroupTokens(entry.group);
      if (tokens.indexOf(key) >= 0) {
        continue;
      }
      tokens.push(key);
      if (this.applyGroupTokens(entry, tokens)) {
        changed++;
      }
    }
    if (changed > 0) {
      this.save();
      fqStoreBus.legadoSourceVersion++;
    }
    return changed;
  }

  /** 批量移除分组 token（保留其余分组；调试通过后移出「失效书源」用）；
   *  单次落盘 + 单次版本广播；返回实际修改条数。 */
  public removeGroupTokenMany(sourceUrls: string[], token: string): number {
    this.ensureLoaded();
    const key: string = token.trim();
    if (key.length === 0) {
      return 0;
    }
    let changed: number = 0;
    for (const url of sourceUrls) {
      const entry: FqLegadoSourceEntry | undefined = this.byUrl.get(url.trim());
      if (entry === undefined) {
        continue;
      }
      const tokens: string[] = this.splitGroupTokens(entry.group);
      if (tokens.indexOf(key) < 0) {
        continue;
      }
      const next: string[] = tokens.filter((item: string): boolean => item !== key);
      if (this.applyGroupTokens(entry, next)) {
        changed++;
      }
    }
    if (changed > 0) {
      this.save();
      fqStoreBus.legadoSourceVersion++;
    }
    return changed;
  }

  /** 批量启停书源（单次落盘 + 单次版本广播）；返回实际修改条数。 */
  public setEnabledMany(sourceUrls: string[], enabled: boolean): number {
    this.ensureLoaded();
    let changed: number = 0;
    for (const url of sourceUrls) {
      const entry: FqLegadoSourceEntry | undefined = this.byUrl.get(url.trim());
      if (entry === undefined || entry.enabled === enabled) {
        continue;
      }
      entry.enabled = enabled;
      changed++;
    }
    if (changed > 0) {
      this.save();
      fqStoreBus.legadoSourceVersion++;
    }
    return changed;
  }

  /** 批量删除书源（单次落盘 + 单次版本广播）；返回实际删除条数。 */
  public removeMany(sourceUrls: string[]): number {
    this.ensureLoaded();
    let removed: number = 0;
    for (const url of sourceUrls) {
      const key: string = url.trim();
      const entry: FqLegadoSourceEntry | undefined = this.byUrl.get(key);
      if (entry === undefined) {
        continue;
      }
      const index: number = this.entries.indexOf(entry);
      if (index >= 0) {
        this.entries.splice(index, 1);
      }
      this.byUrl.delete(key);
      removed++;
    }
    if (removed > 0) {
      this.save();
      fqStoreBus.legadoSourceVersion++;
    }
    return removed;
  }

  /** 改写书源原始 JSON 的 bookSourceGroup（解析失败原样返回，不阻断分组修改）。 */
  private rewriteSourceJsonGroup(sourceJson: string, group: string): string {
    const rec: Record<string, Object> | null = fqParseObject(sourceJson);
    if (rec === null) {
      return sourceJson;
    }
    rec['bookSourceGroup'] = group;
    return JSON.stringify(rec);
  }

  /**
   * 分组 token 重命名（书源管理页更多菜单「分组操作-重命名分组」）：
   * 分组含 oldToken 的书源替换为 newToken（其余 token 保留），entry.group 与
   * sourceJson 的 bookSourceGroup 同步改写；单次落盘 + 单次版本广播。
   * 返回实际修改条数（token 相同或为空返回 0）。
   */
  public renameGroupToken(oldToken: string, newToken: string): number {
    this.ensureLoaded();
    const oldKey: string = oldToken.trim();
    const newKey: string = newToken.trim();
    if (oldKey.length === 0 || newKey.length === 0 || oldKey === newKey) {
      return 0;
    }
    let changed: number = 0;
    for (const entry of this.entries) {
      const tokens: string[] = this.splitGroupTokens(entry.group);
      if (tokens.indexOf(oldKey) < 0) {
        continue;
      }
      const next: string[] = [];
      for (const token of tokens) {
        const mapped: string = token === oldKey ? newKey : token;
        if (next.indexOf(mapped) < 0) {
          next.push(mapped);
        }
      }
      if (this.applyGroupTokens(entry, next)) {
        changed++;
      }
    }
    if (changed > 0) {
      this.save();
      fqStoreBus.legadoSourceVersion++;
    }
    return changed;
  }

  /**
   * 删除分组 token（书源管理页更多菜单「分组操作-删除分组」）：从所有含该
   * token 的书源分组中移除（token 删空的源分组字段一并清空，书源本身保留）；
   * 单次落盘 + 单次版本广播。返回实际修改条数。
   */
  public removeGroupToken(token: string): number {
    this.ensureLoaded();
    const key: string = token.trim();
    if (key.length === 0) {
      return 0;
    }
    let changed: number = 0;
    for (const entry of this.entries) {
      const tokens: string[] = this.splitGroupTokens(entry.group);
      if (tokens.indexOf(key) < 0) {
        continue;
      }
      const next: string[] = tokens.filter((item: string): boolean => item !== key);
      if (this.applyGroupTokens(entry, next)) {
        changed++;
      }
    }
    if (changed > 0) {
      this.save();
      fqStoreBus.legadoSourceVersion++;
    }
    return changed;
  }

  /** 拆分分组 token：按 , ， ; ； 拆分去空去重（与页面 fqLegadoGroupTokens 同规则）。 */
  private splitGroupTokens(group: string): string[] {
    const tokens: string[] = [];
    const parts: string[] = group.split(/[,，;；]/);
    for (const part of parts) {
      const token: string = part.trim();
      if (token.length > 0 && tokens.indexOf(token) < 0) {
        tokens.push(token);
      }
    }
    return tokens;
  }

  /** 重写单条分组（tokens 已定）：分组无变化返回 false，有变化同步改写 sourceJson。 */
  private applyGroupTokens(entry: FqLegadoSourceEntry, tokens: string[]): boolean {
    const joined: string = tokens.join(',');
    if (entry.group === joined) {
      return false;
    }
    entry.group = joined;
    entry.sourceJson = this.rewriteSourceJsonGroup(entry.sourceJson, joined);
    return true;
  }

  /** 备份恢复：批量合并条目记录（importText 的记录版，导入文本解析后共用）。 */
  public importRecords(records: Record<string, Object>[]): number {
    this.ensureLoaded();
    let added: number = 0;
    for (const rec of records) {
      const sourceUrl: string = fqStr(rec, 'sourceUrl').trim();
      const sourceJson: string = fqStr(rec, 'sourceJson');
      if (sourceUrl.length === 0 || sourceJson.length === 0) {
        continue;
      }
      const existing: FqLegadoSourceEntry | undefined = this.byUrl.get(sourceUrl);
      if (existing !== undefined) {
        existing.sourceJson = sourceJson;
        existing.name = fqStr(rec, 'name');
        existing.group = fqStr(rec, 'group');
        continue;
      }
      const entry: FqLegadoSourceEntry | null = FqLegadoSourceEntry.fromRecord(rec);
      if (entry === null) {
        continue;
      }
      this.entries.push(entry);
      this.byUrl.set(entry.sourceUrl, entry);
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
    this.byUrl.clear();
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
        if (entry !== null && !this.byUrl.has(entry.sourceUrl)) {
          this.entries.push(entry);
          this.byUrl.set(entry.sourceUrl, entry);
        }
      }
    } catch (error) {
      // 损坏文件不阻断启动：按空库继续，下次保存覆盖
      this.entries = [];
      this.byUrl.clear();
    }
  }

  /** 确保 legado 目录存在：清除所有数据会整目录删除，
   *  备份恢复等写入前必须重建父目录（否则写文件静默失败，冷启后书源丢失，2026-12-17 修复）。 */
  private ensureDir(): void {
    const dir: string = this.filePath.substring(0, this.filePath.lastIndexOf('/'));
    if (dir.length === 0 || fileIo.accessSync(dir)) {
      return;
    }
    try {
      fileIo.mkdirSync(dir, true);
    } catch (error) {
      // 并发创建/已存在：以最终状态为准，写文件时仍会再校验
    }
  }

  /** 原子写：先落 tmp 再 rename，写一半崩溃不损坏原库。 */
  private save(): void {
    if (this.filePath.length === 0) {
      return;
    }
    try {
      this.ensureDir();
    } catch (error) {
      // 目录探测失败也继续尝试写文件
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
