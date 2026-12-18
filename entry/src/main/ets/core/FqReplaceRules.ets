/**
 * 阅读正文替换规则引擎底座（对齐开源阅读 Legado 的替换净化思路）：
 * - 规则：普通文本替换 / 正则替换，可全局生效或仅限单本书，按创建顺序依次应用；
 * - 存储：filesDir/replace_rules/rules.json（已登记「清除所有数据」，并随备份链路迁移）；
 * - 应用：阅读页排版前对章节正文执行（单条规则异常/超长自动跳过，不影响阅读）；
 * - 选中文本建规则：addFromSelection() 供后续阅读页选中菜单接入（"选中 → 替换为"）。
 * 本文件只提供引擎与数据结构，不含 UI。
 */

import { common } from '@kit.AbilityKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { fqAsArray, fqAsInt, fqBool, fqParseObject, fqStr } from './FqJson';
import { fqStoreBus } from './FqStoreBus';

const TAG: string = 'FqReplaceRules';
/** 数据目录（filesDir 下；FqDataCleaner 已登记）。 */
const FQ_REPLACE_DIR: string = 'replace_rules';
const FQ_REPLACE_FILE: string = 'rules.json';
/** 规则条数上限（防止正文替换拖慢排版）。 */
export const FQ_REPLACE_RULE_MAX: number = 200;
/** 匹配串/正则长度上限。 */
export const FQ_REPLACE_PATTERN_MAX: number = 500;
/** 替换文本长度上限。 */
export const FQ_REPLACE_REPLACEMENT_MAX: number = 500;

/** 单条正文替换规则。 */
export class FqReplaceRule {
  public id: string = '';
  /** 匹配串（普通文本或正则表达式）。 */
  public pattern: string = '';
  /** 替换为（空串 = 删除匹配内容）。 */
  public replacement: string = '';
  public isRegex: boolean = false;
  public enabled: boolean = true;
  /** 生效范围：空串 = 全局；否则为书 id（番茄 id / legado:{hash} 等）。 */
  public bookId: string = '';
  public createdAt: number = 0;

  constructor(id: string = '', pattern: string = '', replacement: string = '',
    isRegex: boolean = false, enabled: boolean = true, bookId: string = '',
    createdAt: number = 0) {
    this.id = id;
    this.pattern = pattern;
    this.replacement = replacement;
    this.isRegex = isRegex;
    this.enabled = enabled;
    this.bookId = bookId;
    this.createdAt = createdAt;
  }

  toRecord(): Record<string, Object> {
    const rec: Record<string, Object> = {};
    rec['id'] = this.id;
    rec['pattern'] = this.pattern;
    rec['replacement'] = this.replacement;
    rec['isRegex'] = this.isRegex;
    rec['enabled'] = this.enabled;
    rec['bookId'] = this.bookId;
    rec['createdAt'] = this.createdAt;
    return rec;
  }

  static fromRecord(rec: Record<string, Object>): FqReplaceRule | null {
    const id: string = fqStr(rec, 'id').trim();
    const pattern: string = fqStr(rec, 'pattern');
    if (id.length === 0 || pattern.length === 0) {
      return null;
    }
    return new FqReplaceRule(id, pattern.substring(0, FQ_REPLACE_PATTERN_MAX),
      fqStr(rec, 'replacement').substring(0, FQ_REPLACE_REPLACEMENT_MAX),
      fqBool(rec, 'isRegex'), fqBool(rec, 'enabled'), fqStr(rec, 'bookId'),
      fqAsInt(rec['createdAt'], 0));
  }
}

/** 正文替换规则引擎（静态单例；持久化 + 应用 + 变更广播）。 */
export class FqReplaceRules {
  private static filesDir: string = '';
  private static rules: FqReplaceRule[] = [];
  private static seq: number = 0;

  /** 启动初始化（幂等；加载失败按空规则表处理）。 */
  public static init(context: common.Context): void {
    FqReplaceRules.filesDir = context.filesDir;
    FqReplaceRules.load();
  }

  /** 全部规则（创建顺序，依次应用）。 */
  public static all(): FqReplaceRule[] {
    return FqReplaceRules.rules;
  }

  /** 当前书生效的规则（全局 + 本书，仅启用项）。 */
  public static forBook(bookId: string): FqReplaceRule[] {
    const rows: FqReplaceRule[] = [];
    for (const rule of FqReplaceRules.rules) {
      if (!rule.enabled) {
        continue;
      }
      if (rule.bookId.length > 0 && rule.bookId !== bookId) {
        continue;
      }
      rows.push(rule);
    }
    return rows;
  }

  /**
   * 应用到正文：按规则顺序执行普通替换/正则替换；单条异常跳过；
   * 空匹配、超长匹配在写入时已钳制。
   */
  public static apply(text: string, bookId: string): string {
    if (text.length === 0 || FqReplaceRules.rules.length === 0) {
      return text;
    }
    let out: string = text;
    const rows: FqReplaceRule[] = FqReplaceRules.forBook(bookId);
    for (const rule of rows) {
      if (out.length === 0) {
        return out;
      }
      try {
        if (rule.isRegex) {
          out = out.replace(new RegExp(rule.pattern, 'g'), rule.replacement);
        } else {
          out = out.split(rule.pattern).join(rule.replacement);
        }
      } catch (error) {
        hilog.warn(0x0000, TAG, 'apply rule skipped: %{public}s', rule.id);
      }
    }
    return out;
  }

  /** 新增规则（返回 null 表示校验失败/已达上限）。 */
  public static add(pattern: string, replacement: string, isRegex: boolean,
    bookId: string = ''): FqReplaceRule | null {
    const match: string = pattern.trim();
    if (match.length === 0 || FqReplaceRules.rules.length >= FQ_REPLACE_RULE_MAX) {
      return null;
    }
    if (isRegex) {
      try {
        new RegExp(match);
      } catch (error) {
        return null;
      }
    }
    const rule: FqReplaceRule = new FqReplaceRule(FqReplaceRules.nextId(), match,
      replacement.substring(0, FQ_REPLACE_REPLACEMENT_MAX), isRegex, true, bookId,
      Date.now());
    FqReplaceRules.rules.push(rule);
    FqReplaceRules.save();
    return rule;
  }

  /** 选中文本快速建规则（"选中 → 替换为指定文本"，普通文本匹配）。 */
  public static addFromSelection(selectedText: string, replacement: string,
    bookId: string = ''): FqReplaceRule | null {
    return FqReplaceRules.add(selectedText, replacement, false, bookId);
  }

  /** 编辑已有规则（校验失败返回 false；成功按新内容覆盖并落盘）。 */
  public static update(id: string, pattern: string, replacement: string, isRegex: boolean,
    bookId: string): boolean {
    const rule: FqReplaceRule | null = FqReplaceRules.byId(id);
    const match: string = pattern.trim();
    if (rule === null || match.length === 0) {
      return false;
    }
    if (isRegex) {
      try {
        new RegExp(match);
      } catch (error) {
        return false;
      }
    }
    rule.pattern = match.substring(0, FQ_REPLACE_PATTERN_MAX);
    rule.replacement = replacement.substring(0, FQ_REPLACE_REPLACEMENT_MAX);
    rule.isRegex = isRegex;
    rule.bookId = bookId;
    FqReplaceRules.save();
    return true;
  }

  public static remove(id: string): boolean {
    const index: number = FqReplaceRules.indexOf(id);
    if (index < 0) {
      return false;
    }
    FqReplaceRules.rules.splice(index, 1);
    FqReplaceRules.save();
    return true;
  }

  public static setEnabled(id: string, enabled: boolean): boolean {
    const rule: FqReplaceRule | null = FqReplaceRules.byId(id);
    if (rule === null || rule.enabled === enabled) {
      return false;
    }
    rule.enabled = enabled;
    FqReplaceRules.save();
    return true;
  }

  /** 批量启停（一次落盘；返回实际变更条数）。 */
  public static setEnabledMany(ids: string[], enabled: boolean): number {
    let changed: number = 0;
    for (const rule of FqReplaceRules.rules) {
      if (ids.indexOf(rule.id) < 0 || rule.enabled === enabled) {
        continue;
      }
      rule.enabled = enabled;
      changed++;
    }
    if (changed > 0) {
      FqReplaceRules.save();
    }
    return changed;
  }

  public static clear(): void {
    if (FqReplaceRules.rules.length === 0) {
      return;
    }
    FqReplaceRules.rules = [];
    FqReplaceRules.save();
  }

  /** 备份恢复：按 id 合并（本机已有同 id 不覆盖；补齐缺失项）。 */
  public static merge(records: FqReplaceRule[]): number {
    let added: number = 0;
    for (const rule of records) {
      if (FqReplaceRules.byId(rule.id) !== null) {
        continue;
      }
      if (FqReplaceRules.rules.length >= FQ_REPLACE_RULE_MAX) {
        break;
      }
      FqReplaceRules.rules.push(rule);
      added++;
    }
    if (added > 0) {
      FqReplaceRules.save();
    }
    return added;
  }

  private static byId(id: string): FqReplaceRule | null {
    for (const rule of FqReplaceRules.rules) {
      if (rule.id === id) {
        return rule;
      }
    }
    return null;
  }

  private static indexOf(id: string): number {
    for (let i: number = 0; i < FqReplaceRules.rules.length; i++) {
      if (FqReplaceRules.rules[i].id === id) {
        return i;
      }
    }
    return -1;
  }

  private static nextId(): string {
    FqReplaceRules.seq += 1;
    return `${Date.now()}_${FqReplaceRules.seq}`;
  }

  private static dirPath(): string {
    return `${FqReplaceRules.filesDir}/${FQ_REPLACE_DIR}`;
  }

  private static filePath(): string {
    return `${FqReplaceRules.dirPath()}/${FQ_REPLACE_FILE}`;
  }

  private static load(): void {
    FqReplaceRules.rules = [];
    if (FqReplaceRules.filesDir.length === 0) {
      return;
    }
    let text: string = '';
    try {
      text = fs.readTextSync(FqReplaceRules.filePath());
    } catch (error) {
      return;
    }
    const parsed: Record<string, Object> | null = fqParseObject(text);
    if (parsed === null) {
      return;
    }
    const rows: Object[] | null = fqAsArray(parsed['rules']);
    if (rows === null) {
      return;
    }
    for (const row of rows) {
      const rec: Record<string, Object> | null = fqParseObject(JSON.stringify(row));
      if (rec === null) {
        continue;
      }
      const rule: FqReplaceRule | null = FqReplaceRule.fromRecord(rec);
      if (rule !== null && FqReplaceRules.rules.length < FQ_REPLACE_RULE_MAX) {
        FqReplaceRules.rules.push(rule);
      }
    }
  }

  private static save(): void {
    fqStoreBus.replaceRuleVersion++;
    if (FqReplaceRules.filesDir.length === 0) {
      return;
    }
    try {
      fs.mkdirSync(FqReplaceRules.dirPath(), true);
    } catch (error) {
      // 目录已存在
    }
    const records: Object[] = [];
    for (const rule of FqReplaceRules.rules) {
      records.push(rule.toRecord());
    }
    const doc: Record<string, Object> = {};
    doc['version'] = 1;
    doc['rules'] = records;
    const path: string = FqReplaceRules.filePath();
    let file: fs.File | null = null;
    try {
      file = fs.openSync(path, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
      fs.writeSync(file.fd, JSON.stringify(doc));
    } catch (error) {
      hilog.error(0x0000, TAG, 'save failed: %{public}s', `${error}`);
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
}
