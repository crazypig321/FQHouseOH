/**
 * Legado 书源书架记录（filesDir/legado/shelf.json，文件存储 + 原子写）。
 *
 * 书架条目 FqShelfItem 仅存 {id,kind,title,cover} 四字段，Legado 书源书的
 * 搜索结果 JSON（后端 bookInfo/toc 请求的 book 上下文）单独落本库，id 规则
 * `legado:{hash(sourceUrl|bookUrl)}`，与书架条目 id 一一对应（同 FqLocalBookStore
 * 的本地书记录先例）；移出书架时两库同步删。「清除所有数据」按 legado 目录
 * 整体删除（FqDataCleaner 已登记），随书源库一起清理。
 */

import { common } from '@kit.AbilityKit';
import { util } from '@kit.ArkTS';
import { fileIo } from '@kit.CoreFileKit';
import { fqAsArray, fqAsInt, fqAsRecord, fqStr, fqParseObject } from './FqJson';
import { fqStoreBus } from './FqStoreBus';

/** 书架 Legado 收藏上限。 */
export const FQ_LEGADO_MAX_SHELF_BOOKS: number = 500;

/** 书架条目 id 前缀（ShelfPage/备份按前缀识别 Legado 书源书）。 */
export const FQ_LEGADO_SHELF_ID_PREFIX: string = 'legado:';

/** 书架收藏记录：展示字段 + 原始搜索结果 JSON（请求后端时随行回传）。 */
export class FqLegadoShelfRecord {
  public id: string = '';
  public sourceUrl: string = '';
  public bookUrl: string = '';
  public name: string = '';
  public author: string = '';
  public cover: string = '';
  public bookJson: string = '';
  public addedAtMs: number = 0;

  constructor() {
  }

  /** 备份/落盘记录。 */
  toRecord(): Record<string, Object> {
    const record: Record<string, Object> = {
      'id': this.id,
      'sourceUrl': this.sourceUrl,
      'bookUrl': this.bookUrl,
      'name': this.name,
      'author': this.author,
      'cover': this.cover,
      'bookJson': this.bookJson,
      'addedAtMs': this.addedAtMs,
    };
    return record;
  }

  /** 从备份/落盘记录还原；id/sourceUrl/bookJson 缺失返回 null。 */
  static fromRecord(rec: Record<string, Object>): FqLegadoShelfRecord | null {
    const id: string = fqStr(rec, 'id').trim();
    const sourceUrl: string = fqStr(rec, 'sourceUrl').trim();
    const bookJson: string = fqStr(rec, 'bookJson');
    if (id.length === 0 || sourceUrl.length === 0 || bookJson.length === 0) {
      return null;
    }
    const record: FqLegadoShelfRecord = new FqLegadoShelfRecord();
    record.id = id;
    record.sourceUrl = sourceUrl;
    record.bookUrl = fqStr(rec, 'bookUrl');
    record.name = fqStr(rec, 'name');
    record.author = fqStr(rec, 'author');
    record.cover = fqStr(rec, 'cover');
    record.bookJson = bookJson;
    record.addedAtMs = fqAsInt(rec['addedAtMs'], 0);
    return record;
  }
}

/** Legado 书源书条目 id（书架条目与收藏记录共用）。 */
export function fqLegadoShelfId(sourceUrl: string, bookUrl: string): string {
  return FQ_LEGADO_SHELF_ID_PREFIX + fqLegadoHash(`${sourceUrl}\n${bookUrl}`);
}

/** 书架条目 id 是否为 Legado 书源书。 */
export function fqIsLegadoShelfId(id: string): boolean {
  return id.startsWith(FQ_LEGADO_SHELF_ID_PREFIX);
}

export class FqLegadoShelfStore {
  private static readonly instance: FqLegadoShelfStore = new FqLegadoShelfStore();

  private records: FqLegadoShelfRecord[] = [];
  private loaded: boolean = false;
  private filePath: string = '';

  private constructor() {
  }

  public static get(): FqLegadoShelfStore {
    return FqLegadoShelfStore.instance;
  }

  /** 启动加载（EntryAbility init 序列调用；幂等）。 */
  public init(context: common.Context): void {
    if (this.loaded) {
      return;
    }
    this.loaded = true;
    this.filePath = `${context.filesDir}/legado/shelf.json`;
    this.load();
  }

  /** 全部收藏记录。 */
  public all(): FqLegadoShelfRecord[] {
    return this.records;
  }

  /** 按 id 查记录。 */
  public byId(id: string): FqLegadoShelfRecord | null {
    const key: string = id.trim();
    for (const record of this.records) {
      if (record.id === key) {
        return record;
      }
    }
    return null;
  }

  /**
   * 收藏/更新书源书：bookJson 为该书的搜索结果 JSON（name/author/coverUrl/bookUrl
   * 取自其字段）；同 sourceUrl+bookUrl 重复收藏 = 更新记录（返回既有 id 对应记录）。
   * 记录满或 bookJson 无效返回 null。
   */
  public add(sourceUrl: string, bookJson: string): FqLegadoShelfRecord | null {
    const source: string = sourceUrl.trim();
    const rec: Record<string, Object> | null = fqParseObject(bookJson);
    if (source.length === 0 || rec === null) {
      return null;
    }
    const bookUrl: string = fqStr(rec, 'bookUrl');
    if (bookUrl.length === 0) {
      return null;
    }
    const id: string = fqLegadoShelfId(source, bookUrl);
    const existing: FqLegadoShelfRecord | null = this.byId(id);
    if (existing !== null) {
      existing.bookJson = JSON.stringify(rec);
      existing.name = fqStr(rec, 'name');
      existing.author = fqStr(rec, 'author');
      existing.cover = fqStr(rec, 'coverUrl');
      this.save();
      fqStoreBus.legadoShelfVersion++;
      return existing;
    }
    if (this.records.length >= FQ_LEGADO_MAX_SHELF_BOOKS) {
      return null;
    }
    const record: FqLegadoShelfRecord = new FqLegadoShelfRecord();
    record.id = id;
    record.sourceUrl = source;
    record.bookUrl = bookUrl;
    record.name = fqStr(rec, 'name');
    record.author = fqStr(rec, 'author');
    record.cover = fqStr(rec, 'coverUrl');
    record.bookJson = JSON.stringify(rec);
    record.addedAtMs = Date.now();
    this.records.push(record);
    this.save();
    fqStoreBus.legadoShelfVersion++;
    return record;
  }

  /** 移除收藏记录；不存在返回 false。 */
  public remove(id: string): boolean {
    const key: string = id.trim();
    let removed: boolean = false;
    for (let index: number = this.records.length - 1; index >= 0; index--) {
      if (this.records[index].id === key) {
        this.records.splice(index, 1);
        removed = true;
      }
    }
    if (removed) {
      this.save();
      fqStoreBus.legadoShelfVersion++;
    }
    return removed;
  }

  /** 批量移除（书架多选移出书架时与 FqShelfStore.removeByIds 同步调用）。 */
  public removeByIds(ids: string[]): void {
    if (ids.length === 0) {
      return;
    }
    const removing: Set<string> = new Set<string>(ids);
    const next: FqLegadoShelfRecord[] = [];
    for (const record of this.records) {
      if (!removing.has(record.id)) {
        next.push(record);
      }
    }
    if (next.length !== this.records.length) {
      this.records = next;
      this.save();
      fqStoreBus.legadoShelfVersion++;
    }
  }

  /** 备份恢复：批量合并记录（按 id 去重，已存在 = 更新）。返回合并条数。 */
  public importRecords(records: Record<string, Object>[]): number {
    let merged: number = 0;
    for (const rec of records) {
      const record: FqLegadoShelfRecord | null = FqLegadoShelfRecord.fromRecord(rec);
      if (record === null) {
        continue;
      }
      const existing: FqLegadoShelfRecord | null = this.byId(record.id);
      if (existing !== null) {
        existing.bookJson = record.bookJson;
        existing.name = record.name;
        existing.author = record.author;
        existing.cover = record.cover;
        merged++;
        continue;
      }
      if (this.records.length >= FQ_LEGADO_MAX_SHELF_BOOKS) {
        break;
      }
      this.records.push(record);
      merged++;
    }
    if (merged > 0) {
      this.save();
      fqStoreBus.legadoShelfVersion++;
    }
    return merged;
  }

  private load(): void {
    this.records = [];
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
      const rows: Object[] | null = fqAsArray(doc['books']);
      if (rows === null) {
        return;
      }
      for (const row of rows) {
        const rec: Record<string, Object> | null = fqAsRecord(row);
        if (rec === null) {
          continue;
        }
        const record: FqLegadoShelfRecord | null = FqLegadoShelfRecord.fromRecord(rec);
        if (record !== null && this.byId(record.id) === null) {
          this.records.push(record);
        }
      }
    } catch (error) {
      // 损坏文件不阻断启动：按空库继续，下次保存覆盖
      this.records = [];
    }
  }

  /** 确保 legado 目录存在：清除所有数据会整目录删除，
   *  备份恢复等写入前必须重建父目录（否则写文件静默失败，冷启后收藏丢失，2026-12-17 修复）。 */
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
    for (const record of this.records) {
      records.push(record.toRecord());
    }
    const doc: Record<string, Object> = {
      'version': 1,
      'books': records,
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
export function fqLegadoShelf(): FqLegadoShelfStore {
  return FqLegadoShelfStore.get();
}

/** 稳定散列（FNV-1a 32bit 双种子拼 16 位 hex）：sourceUrl+bookUrl → 条目 id 后缀。 */
function fqLegadoHash(text: string): string {
  let h1: number = 0x811c9dc5;
  let h2: number = 0x01000193;
  for (let index: number = 0; index < text.length; index++) {
    const code: number = text.charCodeAt(index);
    h1 = (h1 ^ code) * 0x01000193 % 0x100000000;
    h2 = (h2 ^ ((code << 3) & 0xff) ^ (code >> 8)) * 0x811c9dc5 % 0x100000000;
  }
  return (h1 >>> 0).toString(16).padStart(8, '0') + (h2 >>> 0).toString(16).padStart(8, '0');
}
