/**
 * 分角色朗读 AI 规则仓库（AI 识别规则 + AI 音色分配规则）：
 * - 规则两种形态：文本提示词（prompt）+ 结构化字段（roles 固定角色/别名/性别、exclude 排除词、
 *   genderVoices 性别音色偏好、roles[].voice 指定角色偏好音色）；
 * - 全局启用规则 + 按书覆盖（follow global / off / 指定规则）；
 * - recognitionPrompt(bookId) 拼接进角色识别与说话人识别 AI 提示词；
 * - assignmentPrompt(bookId) + 结构化偏好用于 AI 音色分配，失败/无可用时回退按性别自动分配；
 * - 持久化 preferences(name=fq_voice_ai_rules)，随备份恢复，登记清除所有数据；
 * - 版本总线上报 fqStoreBus.voiceAiRuleVersion。
 */
import preferences from '@ohos.data.preferences';
import { common } from '@kit.AbilityKit';
import { fqAsArray, fqAsRecord, fqParseObject, fqStr } from './FqJson';
import { fqStoreBus } from './FqStoreBus';
import {
  FqVoiceAiConfig,
  FqVoiceCast,
  FqVoiceCastStore,
  FqVoicePoolItem,
  FqVoiceRole,
  FqVoiceAiAnalyzer,
  FqVoiceAnnotator,
  FqVoiceLlmAttributor,
  fqEffectiveVoicePool,
  fqVoicePoolGender,
  fqVoicePoolAge,
  fqVoicePoolTags,
  fqVoiceMatchScore,
  fqVoiceEngineProfileText,
  fqNormalizeAgeHint,
  fqEngineBoundByRole,
} from './FqVoiceCast';
import { FqTtsEngineStore } from './FqTtsEngineStore';
import { FqHttpTtsEngine, fqTtsVoiceGenderLabel, fqTtsVoiceAgeLabel } from './FqHttpTts';
import { FqVoiceAssignResult, fqAutoAssignRoleEngines } from './FqVoiceAutoAssign';

const FQ_VOICE_RULE_PREF: string = 'fq_voice_ai_rules';
const FQ_VOICE_RULE_DATA_KEY: string = 'repo_v1';
export const FQ_VOICE_RULE_KIND_RECOGNIZE: string = 'recognize';
export const FQ_VOICE_RULE_KIND_ASSIGN: string = 'assign';
/** 按书覆盖：显式不使用规则（空串语义 = 跟随全局）。 */
export const FQ_VOICE_RULE_OFF: string = '__off__';
export const FQ_VOICE_RULE_MAX: number = 50;
export const FQ_VOICE_RULE_NAME_MAX: number = 40;
export const FQ_VOICE_RULE_DESC_MAX: number = 200;
export const FQ_VOICE_RULE_PROMPT_MAX: number = 4000;
const FQ_VOICE_RULE_ROLE_MAX: number = 40;
const FQ_VOICE_RULE_ALIAS_MAX: number = 12;
const FQ_VOICE_RULE_EXCLUDE_MAX: number = 40;
const FQ_VOICE_RULE_ID_MAX: number = 80;

/** 规则内的固定角色信息（识别约束 / 分配偏好）。 */
export class FqVoiceRuleRole {
  name: string = '';
  aliases: string[] = [];
  /** male / female / ''（未指定） */
  gender: string = '';
  /** 偏好的音色引擎 id 或引擎名（分配规则用；空 = 不指定）。 */
  voice: string = '';
  /** 角色年龄段（child/young/middle/elder，空 = 未指定）。 */
  age: string = '';
  /** 角色特点标签（分配匹配用）。 */
  tags: string[] = [];

  constructor(name: string = '', aliases: string[] = [], gender: string = '', voice: string = '',
    age: string = '', tags: string[] = []) {
    this.name = name;
    this.aliases = aliases;
    this.gender = gender;
    this.voice = voice;
    this.age = age;
    this.tags = tags;
  }

  toRecord(): Record<string, Object> {
    const tagRecords: Object[] = [];
    for (const tag of this.tags) {
      tagRecords.push(tag);
    }
    const rec: Record<string, Object> = {};
    rec['name'] = this.name;
    rec['aliases'] = this.aliases;
    rec['gender'] = this.gender;
    rec['voice'] = this.voice;
    rec['age'] = this.age;
    rec['tags'] = tagRecords;
    return rec;
  }

  static fromRecord(rec: Record<string, Object>): FqVoiceRuleRole | null {
    const name: string = fqStr(rec, 'name').trim().substring(0, 24);
    if (name.length === 0) {
      return null;
    }
    const aliases: string[] = [];
    const rawAliases: Object[] | null = fqAsArray(rec['aliases']);
    if (rawAliases !== null) {
      for (const item of rawAliases) {
        if (typeof item !== 'string') {
          continue;
        }
        const trimmed: string = item.trim().substring(0, 24);
        if (trimmed.length > 0 && trimmed !== name && aliases.indexOf(trimmed) < 0
          && aliases.length < FQ_VOICE_RULE_ALIAS_MAX) {
          aliases.push(trimmed);
        }
      }
    }
    const genderRaw: string = fqStr(rec, 'gender').trim().toLowerCase();
    const gender: string = genderRaw === 'male' || genderRaw === '男' ? 'male'
      : (genderRaw === 'female' || genderRaw === '女' ? 'female' : '');
    const voice: string = fqStr(rec, 'voice').trim().substring(0, 80);
    const age: string = fqNormalizeAgeHint(fqStr(rec, 'age'));
    const tagInput: string[] = [];
    const rawTags: Object[] | null = fqAsArray(rec['tags']);
    if (rawTags !== null) {
      for (const item of rawTags) {
        if (typeof item === 'string') {
          tagInput.push(item);
        }
      }
    }
    return new FqVoiceRuleRole(name, aliases, gender, voice, age, tagInput);
  }
}

/** 性别 → 偏好音色清单（引擎 id 或引擎名）。 */
export class FqVoiceRuleGenderVoice {
  gender: string = '';
  voices: string[] = [];

  constructor(gender: string = '', voices: string[] = []) {
    this.gender = gender;
    this.voices = voices;
  }

  toRecord(): Record<string, Object> {
    const rec: Record<string, Object> = {};
    rec['gender'] = this.gender;
    rec['voices'] = this.voices;
    return rec;
  }

  static fromRecord(rec: Record<string, Object>): FqVoiceRuleGenderVoice | null {
    const raw: string = fqStr(rec, 'gender').trim().toLowerCase();
    const gender: string = raw === 'male' || raw === '男' ? 'male'
      : (raw === 'female' || raw === '女' ? 'female' : '');
    if (gender.length === 0) {
      return null;
    }
    const voices: string[] = [];
    const rawVoices: Object[] | null = fqAsArray(rec['voices']);
    if (rawVoices !== null) {
      for (const item of rawVoices) {
        if (typeof item !== 'string') {
          continue;
        }
        const trimmed: string = item.trim().substring(0, 80);
        if (trimmed.length > 0 && voices.indexOf(trimmed) < 0 && voices.length < 30) {
          voices.push(trimmed);
        }
      }
    }
    return new FqVoiceRuleGenderVoice(gender, voices);
  }
}

/** 单条 AI 规则（识别 / 分配）。 */
export class FqVoiceRule {
  id: string = '';
  /** recognize / assign */
  kind: string = FQ_VOICE_RULE_KIND_RECOGNIZE;
  name: string = '';
  description: string = '';
  /** 自由文本规则（拼接进 AI 提示词）。 */
  prompt: string = '';
  roles: FqVoiceRuleRole[] = [];
  exclude: string[] = [];
  genderVoices: FqVoiceRuleGenderVoice[] = [];
  /** text / json */
  source: string = 'text';

  constructor(id: string = '', kind: string = FQ_VOICE_RULE_KIND_RECOGNIZE, name: string = '',
    description: string = '', prompt: string = '', roles: FqVoiceRuleRole[] = [],
    exclude: string[] = [], genderVoices: FqVoiceRuleGenderVoice[] = [], source: string = 'text') {
    this.id = id;
    this.kind = kind;
    this.name = name;
    this.description = description;
    this.prompt = prompt;
    this.roles = roles;
    this.exclude = exclude;
    this.genderVoices = genderVoices;
    this.source = source;
  }

  isStructured(): boolean {
    return this.roles.length > 0 || this.exclude.length > 0 || this.genderVoices.length > 0;
  }

  structuredSummary(): string {
    const parts: string[] = [];
    if (this.roles.length > 0) {
      parts.push(`固定角色 ${this.roles.length} 个`);
    }
    if (this.exclude.length > 0) {
      parts.push(`排除词 ${this.exclude.length} 个`);
    }
    if (this.genderVoices.length > 0) {
      parts.push(`性别音色偏好 ${this.genderVoices.length} 组`);
    }
    return parts.join(' · ');
  }

  toRecord(): Record<string, Object> {
    const rec: Record<string, Object> = {};
    rec['id'] = this.id;
    rec['kind'] = this.kind;
    rec['name'] = this.name;
    rec['description'] = this.description;
    rec['prompt'] = this.prompt;
    const roleRecs: Object[] = [];
    for (const role of this.roles) {
      roleRecs.push(role.toRecord());
    }
    rec['roles'] = roleRecs;
    rec['exclude'] = this.exclude;
    const genderRecs: Object[] = [];
    for (const item of this.genderVoices) {
      genderRecs.push(item.toRecord());
    }
    rec['genderVoices'] = genderRecs;
    rec['source'] = this.source;
    return rec;
  }

  static fromRecord(rec: Record<string, Object>): FqVoiceRule | null {
    const kindRaw: string = fqStr(rec, 'kind').trim().toLowerCase();
    const kind: string = kindRaw === 'assign' || kindRaw === 'assignment' || kindRaw === '分配'
      ? FQ_VOICE_RULE_KIND_ASSIGN : FQ_VOICE_RULE_KIND_RECOGNIZE;
    let name: string = fqStr(rec, 'name').trim().substring(0, FQ_VOICE_RULE_NAME_MAX);
    const prompt: string = fqStr(rec, 'prompt').trim().substring(0, FQ_VOICE_RULE_PROMPT_MAX);
    if (name.length === 0) {
      name = prompt.length > 0 ? prompt.substring(0, 12) : (kind === FQ_VOICE_RULE_KIND_ASSIGN ? '自定义AI音色分配规则' : '自定义AI识别规则');
    }
    const roles: FqVoiceRuleRole[] = [];
    const rolesRaw: Object[] | null = fqAsArray(rec['roles']);
    if (rolesRaw !== null) {
      for (const item of rolesRaw) {
        if (roles.length >= FQ_VOICE_RULE_ROLE_MAX) {
          break;
        }
        const roleRec: Record<string, Object> | null = fqAsRecord(item);
        if (roleRec === null) {
          continue;
        }
        const role: FqVoiceRuleRole | null = FqVoiceRuleRole.fromRecord(roleRec);
        if (role !== null) {
          roles.push(role);
        }
      }
    }
    const exclude: string[] = [];
    const excludeRaw: Object[] | null = fqAsArray(rec['exclude']);
    if (excludeRaw !== null) {
      for (const item of excludeRaw) {
        if (typeof item !== 'string') {
          continue;
        }
        const word: string = item.trim().substring(0, 24);
        if (word.length > 0 && exclude.indexOf(word) < 0 && exclude.length < FQ_VOICE_RULE_EXCLUDE_MAX) {
          exclude.push(word);
        }
      }
    }
    const genderVoices: FqVoiceRuleGenderVoice[] = [];
    const genderRaw: Object[] | null = fqAsArray(rec['genderVoices']);
    if (genderRaw !== null) {
      for (const item of genderRaw) {
        const gvRec: Record<string, Object> | null = fqAsRecord(item);
        if (gvRec === null) {
          continue;
        }
        const gv: FqVoiceRuleGenderVoice | null = FqVoiceRuleGenderVoice.fromRecord(gvRec);
        if (gv !== null && genderVoices.length < 2) {
          genderVoices.push(gv);
        }
      }
    }
    if (prompt.length === 0 && roles.length === 0 && exclude.length === 0 && genderVoices.length === 0) {
      return null;
    }
    let id: string = fqStr(rec, 'id').trim().substring(0, FQ_VOICE_RULE_ID_MAX);
    if (id.length === 0) {
      id = `rule_${Date.now()}_${Math.floor(Math.random() * 10000)}`;
    }
    const source: string = fqStr(rec, 'source').trim() === 'json' ? 'json' : 'text';
    return new FqVoiceRule(id, kind, name, fqStr(rec, 'description').trim().substring(0, FQ_VOICE_RULE_DESC_MAX),
      prompt, roles, exclude, genderVoices, source);
  }
}

/** 按书规则覆盖（'' = 跟随全局；FQ_VOICE_RULE_OFF = 不使用规则；其他 = 规则 id）。 */
export class FqVoiceBookRuleOverride {
  bookId: string = '';
  recognizeRuleId: string = '';
  assignRuleId: string = '';

  constructor(bookId: string = '', recognizeRuleId: string = '', assignRuleId: string = '') {
    this.bookId = bookId;
    this.recognizeRuleId = recognizeRuleId;
    this.assignRuleId = assignRuleId;
  }

  isEmpty(): boolean {
    return this.recognizeRuleId.length === 0 && this.assignRuleId.length === 0;
  }

  toRecord(): Record<string, Object> {
    const rec: Record<string, Object> = {};
    rec['bookId'] = this.bookId;
    rec['recognizeRuleId'] = this.recognizeRuleId;
    rec['assignRuleId'] = this.assignRuleId;
    return rec;
  }

  static fromRecord(rec: Record<string, Object>): FqVoiceBookRuleOverride | null {
    const bookId: string = fqStr(rec, 'bookId').trim();
    if (bookId.length === 0) {
      return null;
    }
    return new FqVoiceBookRuleOverride(bookId,
      fqStr(rec, 'recognizeRuleId').trim(), fqStr(rec, 'assignRuleId').trim());
  }
}

/** 规则仓库（preferences 单 JSON 文档）。 */
export class FqVoiceRuleStore {
  private static pref: preferences.Preferences | null = null;
  private static rules: FqVoiceRule[] = [];
  private static globalRecognizeId: string = '';
  private static globalAssignId: string = '';
  private static overrides: FqVoiceBookRuleOverride[] = [];

  public static init(context: common.Context): void {
    if (FqVoiceRuleStore.pref !== null) {
      return;
    }
    try {
      FqVoiceRuleStore.pref = preferences.getPreferencesSync(context, { name: FQ_VOICE_RULE_PREF });
      const raw: preferences.ValueType = FqVoiceRuleStore.pref.getSync(FQ_VOICE_RULE_DATA_KEY, '');
      if (typeof raw !== 'string' || raw.length === 0) {
        return;
      }
      const rec: Record<string, Object> | null = fqParseObject(raw);
      if (rec === null) {
        return;
      }
      const rulesRaw: Object[] | null = fqAsArray(rec['rules']);
      if (rulesRaw !== null) {
        const seen: Set<string> = new Set<string>();
        for (const item of rulesRaw) {
          if (FqVoiceRuleStore.rules.length >= FQ_VOICE_RULE_MAX) {
            break;
          }
          const itemRec: Record<string, Object> | null = fqAsRecord(item);
          if (itemRec === null) {
            continue;
          }
          const rule: FqVoiceRule | null = FqVoiceRule.fromRecord(itemRec);
          if (rule !== null && !seen.has(rule.id)) {
            seen.add(rule.id);
            FqVoiceRuleStore.rules.push(rule);
          }
        }
      }
      FqVoiceRuleStore.globalRecognizeId = fqStr(rec, 'globalRecognizeId').trim();
      FqVoiceRuleStore.globalAssignId = fqStr(rec, 'globalAssignId').trim();
      const ovRaw: Object[] | null = fqAsArray(rec['overrides']);
      if (ovRaw !== null) {
        for (const item of ovRaw) {
          const ovRec: Record<string, Object> | null = fqAsRecord(item);
          if (ovRec === null) {
            continue;
          }
          const ov: FqVoiceBookRuleOverride | null = FqVoiceBookRuleOverride.fromRecord(ovRec);
          if (ov !== null && !ov.isEmpty()) {
            FqVoiceRuleStore.overrides.push(ov);
          }
        }
      }
    } catch (error) {
      // 读取失败保持空仓库
    }
  }

  public static all(): FqVoiceRule[] {
    return FqVoiceRuleStore.rules;
  }

  public static byId(id: string): FqVoiceRule | null {
    if (id.length === 0 || id === FQ_VOICE_RULE_OFF) {
      return null;
    }
    for (const rule of FqVoiceRuleStore.rules) {
      if (rule.id === id) {
        return rule;
      }
    }
    return null;
  }

  public static rulesOfKind(kind: string): FqVoiceRule[] {
    const out: FqVoiceRule[] = [];
    for (const rule of FqVoiceRuleStore.rules) {
      if (rule.kind === kind) {
        out.push(rule);
      }
    }
    return out;
  }

  /** 新增/更新规则（同 id 覆盖；超上限拒绝）；文本新规则 id 自动生成。返回写入后的规则或 null。 */
  public static put(rule: FqVoiceRule): FqVoiceRule | null {
    if (rule.name.trim().length === 0) {
      rule.name = rule.kind === FQ_VOICE_RULE_KIND_ASSIGN ? '自定义AI音色分配规则' : '自定义AI识别规则';
    }
    if (rule.id.length === 0) {
      rule.id = `rule_${Date.now()}_${FqVoiceRuleStore.rules.length}`;
    }
    let replaced: boolean = false;
    for (let i: number = 0; i < FqVoiceRuleStore.rules.length; i++) {
      if (FqVoiceRuleStore.rules[i].id === rule.id) {
        FqVoiceRuleStore.rules[i] = rule;
        replaced = true;
        break;
      }
    }
    if (!replaced) {
      if (FqVoiceRuleStore.rules.length >= FQ_VOICE_RULE_MAX) {
        return null;
      }
      FqVoiceRuleStore.rules.push(rule);
    }
    FqVoiceRuleStore.persist();
    fqStoreBus.voiceAiRuleVersion++;
    return rule;
  }

  public static remove(id: string): boolean {
    const next: FqVoiceRule[] = [];
    let removed: boolean = false;
    for (const rule of FqVoiceRuleStore.rules) {
      if (rule.id === id) {
        removed = true;
      } else {
        next.push(rule);
      }
    }
    if (!removed) {
      return false;
    }
    FqVoiceRuleStore.rules = next;
    if (FqVoiceRuleStore.globalRecognizeId === id) {
      FqVoiceRuleStore.globalRecognizeId = '';
    }
    if (FqVoiceRuleStore.globalAssignId === id) {
      FqVoiceRuleStore.globalAssignId = '';
    }
    for (const ov of FqVoiceRuleStore.overrides) {
      if (ov.recognizeRuleId === id) {
        ov.recognizeRuleId = '';
      }
      if (ov.assignRuleId === id) {
        ov.assignRuleId = '';
      }
    }
    FqVoiceRuleStore.persist();
    fqStoreBus.voiceAiRuleVersion++;
    return true;
  }

  public static getGlobalRuleId(kind: string): string {
    return kind === FQ_VOICE_RULE_KIND_ASSIGN ? FqVoiceRuleStore.globalAssignId : FqVoiceRuleStore.globalRecognizeId;
  }

  public static setGlobalRule(kind: string, ruleId: string): void {
    const id: string = ruleId === FQ_VOICE_RULE_OFF ? '' : ruleId;
    if (kind === FQ_VOICE_RULE_KIND_ASSIGN) {
      FqVoiceRuleStore.globalAssignId = id;
    } else {
      FqVoiceRuleStore.globalRecognizeId = id;
    }
    FqVoiceRuleStore.persist();
    fqStoreBus.voiceAiRuleVersion++;
  }

  public static getBookOverrideId(bookId: string, kind: string): string {
    if (bookId.length === 0) {
      return '';
    }
    for (const ov of FqVoiceRuleStore.overrides) {
      if (ov.bookId === bookId) {
        return kind === FQ_VOICE_RULE_KIND_ASSIGN ? ov.assignRuleId : ov.recognizeRuleId;
      }
    }
    return '';
  }

  /** 设置按书覆盖：value = '' 跟随全局 / FQ_VOICE_RULE_OFF 不使用 / 规则 id。 */
  public static setBookOverride(bookId: string, kind: string, value: string): void {
    const id: string = bookId.trim();
    if (id.length === 0) {
      return;
    }
    let target: FqVoiceBookRuleOverride | null = null;
    for (const ov of FqVoiceRuleStore.overrides) {
      if (ov.bookId === id) {
        target = ov;
        break;
      }
    }
    if (target === null) {
      target = new FqVoiceBookRuleOverride(id, '', '');
      FqVoiceRuleStore.overrides.push(target);
    }
    if (kind === FQ_VOICE_RULE_KIND_ASSIGN) {
      target.assignRuleId = value;
    } else {
      target.recognizeRuleId = value;
    }
    const next: FqVoiceBookRuleOverride[] = [];
    for (const ov of FqVoiceRuleStore.overrides) {
      if (!ov.isEmpty()) {
        next.push(ov);
      }
    }
    FqVoiceRuleStore.overrides = next;
    FqVoiceRuleStore.persist();
    fqStoreBus.voiceAiRuleVersion++;
  }

  public static allOverrides(): FqVoiceBookRuleOverride[] {
    return FqVoiceRuleStore.overrides;
  }

  /** 生效规则：按书覆盖优先（off=无），否则全局；规则缺失回退 null。 */
  public static effectiveRule(bookId: string, kind: string): FqVoiceRule | null {
    const overrideId: string = FqVoiceRuleStore.getBookOverrideId(bookId, kind);
    if (overrideId === FQ_VOICE_RULE_OFF) {
      return null;
    }
    if (overrideId.length > 0) {
      const overridden: FqVoiceRule | null = FqVoiceRuleStore.byId(overrideId);
      if (overridden !== null && overridden.kind === kind) {
        return overridden;
      }
    }
    const globalId: string = FqVoiceRuleStore.getGlobalRuleId(kind);
    if (globalId.length === 0) {
      return null;
    }
    const globalRule: FqVoiceRule | null = FqVoiceRuleStore.byId(globalId);
    return globalRule !== null && globalRule.kind === kind ? globalRule : null;
  }

  /** 规则生效显示名（供页面/菜单展示）。 */
  public static effectiveRuleName(bookId: string, kind: string): string {
    const overrideId: string = FqVoiceRuleStore.getBookOverrideId(bookId, kind);
    if (overrideId === FQ_VOICE_RULE_OFF) {
      return '不使用';
    }
    const rule: FqVoiceRule | null = FqVoiceRuleStore.effectiveRule(bookId, kind);
    if (rule === null) {
      return '不使用';
    }
    return overrideId.length > 0 ? `${rule.name}（本书）` : rule.name;
  }

  /** 识别规则文本：拼接进角色抽取 / 说话人识别 AI 提示词。 */
  public static recognitionPrompt(bookId: string): string {
    const rule: FqVoiceRule | null = FqVoiceRuleStore.effectiveRule(bookId, FQ_VOICE_RULE_KIND_RECOGNIZE);
    if (rule === null) {
      return '';
    }
    const lines: string[] = [];
    lines.push('【用户自定义角色识别规则（必须遵守）】');
    if (rule.prompt.length > 0) {
      lines.push(rule.prompt);
    }
    if (rule.roles.length > 0) {
      lines.push('固定角色信息（主名/别名/性别优先按此执行）：');
      for (const role of rule.roles) {
        const aliasText: string = role.aliases.length > 0 ? `，别名：${role.aliases.join('、')}` : '';
        const genderText: string = role.gender === 'male' ? '男' : (role.gender === 'female' ? '女' : '未指定');
        const ageText: string = role.age.length > 0 ? fqTtsVoiceAgeLabel(role.age) : '未指定';
        const tagsText: string = role.tags.length > 0 ? role.tags.join('、') : '未指定';
        lines.push(`- ${role.name}${aliasText}，性别：${genderText}，年龄段：${ageText}，特点：${tagsText}`);
      }
    }
    if (rule.exclude.length > 0) {
      lines.push(`排除/不要识别为角色：${rule.exclude.join('、')}`);
    }
    return lines.length > 1 ? lines.join('\n') : '';
  }

  /** 分配规则文本：拼接进 AI 音色分配提示词。 */
  public static assignmentPrompt(bookId: string): string {
    const rule: FqVoiceRule | null = FqVoiceRuleStore.effectiveRule(bookId, FQ_VOICE_RULE_KIND_ASSIGN);
    if (rule === null) {
      return '';
    }
    const lines: string[] = [];
    lines.push('【用户自定义音色分配规则（必须遵守）】');
    if (rule.prompt.length > 0) {
      lines.push(rule.prompt);
    }
    if (rule.genderVoices.length > 0) {
      lines.push('性别音色偏好：');
      for (const gv of rule.genderVoices) {
        lines.push(`- ${gv.gender === 'male' ? '男' : '女'}：${gv.voices.join('、')}`);
      }
    }
    if (rule.roles.length > 0) {
      const voiced: string[] = [];
      for (const role of rule.roles) {
        if (role.voice.length > 0) {
          const attrs: string[] = [];
          if (role.gender.length > 0) {
            attrs.push(`性别：${role.gender === 'male' ? '男' : '女'}`);
          }
          if (role.age.length > 0) {
            attrs.push(`年龄段：${fqTtsVoiceAgeLabel(role.age)}`);
          }
          if (role.tags.length > 0) {
            attrs.push(`特点：${role.tags.join('、')}`);
          }
          const attrText: string = attrs.length > 0 ? `（${attrs.join('，')}）` : '';
          voiced.push(`- ${role.name}${attrText} → ${role.voice}`);
        }
      }
      if (voiced.length > 0) {
        lines.push('角色指定偏好音色：');
        lines.push(...voiced);
      }
    }
    return lines.length > 1 ? lines.join('\n') : '';
  }

  public static exportPayload(): Record<string, Object> {
    const ruleRecs: Object[] = [];
    for (const rule of FqVoiceRuleStore.rules) {
      ruleRecs.push(rule.toRecord());
    }
    const ovRecs: Object[] = [];
    for (const ov of FqVoiceRuleStore.overrides) {
      ovRecs.push(ov.toRecord());
    }
    const rec: Record<string, Object> = {};
    rec['format'] = 'fqhouse.voice-ai-rules';
    rec['rules'] = ruleRecs;
    rec['globalRecognizeId'] = FqVoiceRuleStore.globalRecognizeId;
    rec['globalAssignId'] = FqVoiceRuleStore.globalAssignId;
    rec['overrides'] = ovRecs;
    return rec;
  }

  /** 备份恢复合并：按 id 合并规则（备份覆盖同 id）；全局与按书覆盖仅在本机为空时补入。返回合并的规则条数。 */
  public static mergeBackup(payload: Record<string, Object>): number {
    let merged: number = 0;
    const rulesRaw: Object[] | null = fqAsArray(payload['rules']);
    if (rulesRaw !== null) {
      for (const item of rulesRaw) {
        const rec: Record<string, Object> | null = fqAsRecord(item);
        if (rec === null) {
          continue;
        }
        const rule: FqVoiceRule | null = FqVoiceRule.fromRecord(rec);
        if (rule === null) {
          continue;
        }
        let found: boolean = false;
        for (let i: number = 0; i < FqVoiceRuleStore.rules.length; i++) {
          if (FqVoiceRuleStore.rules[i].id === rule.id) {
            FqVoiceRuleStore.rules[i] = rule;
            found = true;
            merged += 1;
            break;
          }
        }
        if (!found && FqVoiceRuleStore.rules.length < FQ_VOICE_RULE_MAX) {
          FqVoiceRuleStore.rules.push(rule);
          merged += 1;
        }
      }
    }
    if (FqVoiceRuleStore.globalRecognizeId.length === 0) {
      FqVoiceRuleStore.globalRecognizeId = fqStr(payload, 'globalRecognizeId').trim();
    }
    if (FqVoiceRuleStore.globalAssignId.length === 0) {
      FqVoiceRuleStore.globalAssignId = fqStr(payload, 'globalAssignId').trim();
    }
    const ovRaw: Object[] | null = fqAsArray(payload['overrides']);
    if (ovRaw !== null) {
      for (const item of ovRaw) {
        const rec: Record<string, Object> | null = fqAsRecord(item);
        if (rec === null) {
          continue;
        }
        const ov: FqVoiceBookRuleOverride | null = FqVoiceBookRuleOverride.fromRecord(rec);
        if (ov === null || ov.isEmpty()) {
          continue;
        }
        let exists: boolean = false;
        for (const current of FqVoiceRuleStore.overrides) {
          if (current.bookId === ov.bookId) {
            exists = true;
            break;
          }
        }
        if (!exists) {
          FqVoiceRuleStore.overrides.push(ov);
        }
      }
    }
    FqVoiceRuleStore.persist();
    fqStoreBus.voiceAiRuleVersion++;
    return merged;
  }

  private static persist(): void {
    if (FqVoiceRuleStore.pref === null) {
      return;
    }
    try {
      FqVoiceRuleStore.pref.putSync(FQ_VOICE_RULE_DATA_KEY, JSON.stringify(FqVoiceRuleStore.exportPayload()));
      FqVoiceRuleStore.pref.flush();
    } catch (error) {
      // 写盘失败不阻断交互
    }
  }
}

/**
 * 解析导入文本：
 * - JSON（单条规则对象 / 规则数组 / {rules:[...]}）→ 规则数组；
 * - 非 JSON 纯文本 → 返回空数组（由页面按文本规则创建）。
 */
export function fqParseVoiceRulesText(text: string): FqVoiceRule[] {
  const trimmed: string = text.trim();
  if (trimmed.length === 0) {
    return [];
  }
  let parsed: Object | null = null;
  try {
    parsed = JSON.parse(trimmed) as Object;
  } catch (error) {
    return [];
  }
  const out: FqVoiceRule[] = [];
  const arr: Object[] | null = fqAsArray(parsed);
  if (arr !== null) {
    for (const item of arr) {
      const rec: Record<string, Object> | null = fqAsRecord(item);
      if (rec === null) {
        continue;
      }
      const rule: FqVoiceRule | null = FqVoiceRule.fromRecord(rec);
      if (rule !== null) {
        rule.source = 'json';
        out.push(rule);
      }
    }
    return out;
  }
  const rec: Record<string, Object> | null = fqAsRecord(parsed);
  if (rec === null) {
    return [];
  }
  const nested: Object[] | null = fqAsArray(rec['rules']);
  if (nested !== null) {
    for (const item of nested) {
      const itemRec: Record<string, Object> | null = fqAsRecord(item);
      if (itemRec === null) {
        continue;
      }
      const rule: FqVoiceRule | null = FqVoiceRule.fromRecord(itemRec);
      if (rule !== null) {
        rule.source = 'json';
        out.push(rule);
      }
    }
    return out;
  }
  const single: FqVoiceRule | null = FqVoiceRule.fromRecord(rec);
  if (single !== null) {
    single.source = 'json';
    out.push(single);
  }
  return out;
}

/** 预置结构化音色偏好：角色指定 voice 或性别偏好音色在池内可用时优先分配（按性别→年龄→标签匹配）。 */
function fqApplyStructuredVoicePrefs(cast: FqVoiceCast, rule: FqVoiceRule): FqVoiceAssignResult {
  const result: FqVoiceAssignResult = new FqVoiceAssignResult();
  const findVoice = (hint: string, genderWanted: string, ageWanted: string,
    tagsWanted: string[]): FqVoicePoolItem | null => {
    const key: string = hint.trim().toLowerCase();
    if (key.length === 0) {
      return null;
    }
    let best: FqVoicePoolItem | null = null;
    let bestScore: number = -1;
    for (const item of fqEffectiveVoicePool(cast)) {
      if (item.reservedBy.length > 0 || fqEngineBoundByRole(cast, item.engineId)) {
        continue;
      }
      const engine: FqHttpTtsEngine | null = FqTtsEngineStore.byId(item.engineId);
      if (engine === null || !engine.enabled) {
        continue;
      }
      const nameMatch: boolean = engine.name.trim().toLowerCase() === key
        || engine.id.trim().toLowerCase() === key
        || engine.name.trim().toLowerCase().indexOf(key) >= 0;
      if (!nameMatch) {
        continue;
      }
      const gender: string = fqVoicePoolGender(item);
      if (genderWanted.length > 0 && gender.length > 0 && gender !== genderWanted) {
        continue;
      }
      const score: number = fqVoiceMatchScore(genderWanted, ageWanted, tagsWanted, engine);
      if (best === null || score > bestScore) {
        best = item;
        bestScore = score;
      }
    }
    return best;
  };
  for (const role of cast.roles) {
    if (role.manual || role.engineId.length > 0) {
      continue;
    }
    const aliases: string[] = FqVoiceAnnotator.roleAliases(role);
    for (const ruleRole of rule.roles) {
      const ruleNames: string[] = [ruleRole.name].concat(ruleRole.aliases);
      let hit: boolean = false;
      for (const name of aliases) {
        if (ruleNames.indexOf(name) >= 0) {
          hit = true;
          break;
        }
      }
      if (!hit) {
        continue;
      }
      if (role.age.length === 0 && ruleRole.age.length > 0) {
        role.age = ruleRole.age;
      }
      if (role.tags.length === 0 && ruleRole.tags.length > 0) {
        role.tags = ruleRole.tags.slice();
      }
      if (ruleRole.voice.length === 0) {
        continue;
      }
      const item: FqVoicePoolItem | null = findVoice(ruleRole.voice,
        role.gender.length > 0 ? role.gender : ruleRole.gender, role.age, role.tags);
      if (item !== null) {
        role.engineId = item.engineId;
        item.reservedBy = role.id;
        result.assigned += 1;
        break;
      }
    }
    if (role.engineId.length > 0) {
      continue;
    }
    for (const gv of rule.genderVoices) {
      if (role.gender.length > 0 && role.gender !== gv.gender) {
        continue;
      }
      for (const hint of gv.voices) {
        const item: FqVoicePoolItem | null = findVoice(hint, gv.gender, role.age, role.tags);
        if (item !== null) {
          role.engineId = item.engineId;
          item.reservedBy = role.id;
          result.assigned += 1;
          break;
        }
      }
      if (role.engineId.length > 0) {
        break;
      }
    }
  }
  return result;
}

/** 规则文本 + 可用音色清单拼装 AI 分配提示词。 */
function fqBuildAssignPrompt(cast: FqVoiceCast, rule: FqVoiceRule): string {
  const roleLines: string[] = [];
  for (const role of cast.roles) {
    if (role.manual || role.engineId.length > 0) {
      continue;
    }
    const g: string = role.gender === 'male' ? '男' : (role.gender === 'female' ? '女' : '未指定');
    const a: string = role.age.length > 0 ? fqTtsVoiceAgeLabel(role.age) : '未指定';
    const t: string = role.tags.length > 0 ? role.tags.join('、') : '未指定';
    roleLines.push(`- ${role.name}（性别：${g}，年龄段：${a}，特点：${t}）`);
  }
  const voiceLines: string[] = [];
  for (const item of fqEffectiveVoicePool(cast)) {
    if (item.reservedBy.length > 0 || fqEngineBoundByRole(cast, item.engineId)) {
      continue;
    }
    const engine: FqHttpTtsEngine | null = FqTtsEngineStore.byId(item.engineId);
    if (engine === null || !engine.enabled) {
      continue;
    }
    const gender: string = fqVoicePoolGender(item);
    const g: string = gender === 'male' ? '男' : (gender === 'female' ? '女' : '不限');
    const a: string = fqVoicePoolAge(item).length > 0
      ? fqTtsVoiceAgeLabel(fqVoicePoolAge(item)) : '不限';
    const t: string = fqVoicePoolTags(item).join('、');
    voiceLines.push(`- ${engine.name}（id: ${engine.id}，性别：${g}，年龄段：${a}`
      + `${t.length > 0 ? `，特点：${t}` : ''}）`);
  }
  let ruleText: string = '【用户自定义音色分配规则（必须遵守）】';
  if (rule.prompt.length > 0) {
    ruleText += `\n${rule.prompt}`;
  }
  if (rule.genderVoices.length > 0) {
    ruleText += '\n性别音色偏好：';
    for (const gv of rule.genderVoices) {
      ruleText += `\n- ${gv.gender === 'male' ? '男' : '女'}：${gv.voices.join('、')}`;
    }
  }
  const voicedRoles: string[] = [];
  for (const rr of rule.roles) {
    if (rr.voice.length > 0) {
      voicedRoles.push(`${rr.name}→${rr.voice}`);
    }
  }
  if (voicedRoles.length > 0) {
    ruleText += `\n角色指定偏好音色：${voicedRoles.join('；')}`;
  }
  return `你是分角色朗读的音色分配器。请根据用户规则为以下角色分配合适的音色引擎。\n`
    + '分配原则：先按角色性别匹配，再按年龄段匹配（小孩/年轻/中年/老人），再按特点标签契合度排序；'
    + '精确性别+年龄段优先，无匹配时逐级回退（同性别任意年龄 → 其他音色）。\n'
    + `${ruleText}\n\n待分配角色：\n${roleLines.join('\n')}\n\n可选音色：\n${voiceLines.join('\n')}\n\n`
    + '只输出严格 JSON：{"assign":[{"role":"角色名","voice":"引擎名或id"}]}，'
    + '每个角色最多选一个音色，不要输出 JSON 以外的任何内容。';
}

/** 解析 AI 分配 JSON → [role, voice] 对。 */
function fqParseAssignPairs(content: string): string[][] {
  const cleaned: string = content.replace(/```json/g, '').replace(/```/g, '').trim();
  const start: number = cleaned.indexOf('[');
  const end: number = cleaned.lastIndexOf(']');
  let arr: Object[] | null = null;
  if (start >= 0 && end > start) {
    try {
      arr = fqAsArray(JSON.parse(cleaned.substring(start, end + 1)) as Object);
    } catch (error) {
      arr = null;
    }
  }
  const pairs: string[][] = [];
  if (arr === null) {
    const obj: Record<string, Object> | null = fqParseObject(cleaned);
    if (obj !== null) {
      arr = fqAsArray(obj['assign']);
    }
  }
  if (arr === null) {
    return pairs;
  }
  for (const item of arr) {
    const rec: Record<string, Object> | null = fqAsRecord(item);
    if (rec === null) {
      continue;
    }
    const role: string = fqStr(rec, 'role').trim();
    const voice: string = fqStr(rec, 'voice').trim();
    if (role.length > 0 && voice.length > 0) {
      pairs.push([role, voice]);
    }
  }
  return pairs;
}

/**
 * AI 按规则分配音色：结构化偏好优先，其次调用 AI（在线/端侧按模式）解析结果，
 * 剩余空位交回按性别自动分配兜底；无分配规则/识别关闭时直接走按性别自动分配。
 */
export async function fqAssignVoiceEnginesWithRule(cast: FqVoiceCast, bookId: string,
  context: common.Context): Promise<FqVoiceAssignResult> {
  const rule: FqVoiceRule | null = FqVoiceRuleStore.effectiveRule(bookId, FQ_VOICE_RULE_KIND_ASSIGN);
  if (rule === null) {
    return fqAutoAssignRoleEngines(cast);
  }
  const ai: FqVoiceAiConfig = FqVoiceCastStore.getAiConfig();
  const result: FqVoiceAssignResult = new FqVoiceAssignResult();
  const prefs: FqVoiceAssignResult = fqApplyStructuredVoicePrefs(cast, rule);
  result.assigned += prefs.assigned;
  result.reused += prefs.reused;
  result.unassigned += prefs.unassigned;
  result.reusedNames.push(...prefs.reusedNames);
  result.unassignedNames.push(...prefs.unassignedNames);
  let aiApplied: boolean = false;
  const hasPending: boolean = cast.roles.some((role: FqVoiceRole): boolean =>
    !role.manual && role.engineId.length === 0);
  if (hasPending && ai.mode !== 'off') {
    const systemPrompt: string = fqBuildAssignPrompt(cast, rule);
    const userPrompt: string = '请按规则输出音色分配 JSON。';
    let output: string = '';
    if (ai.configured() && (ai.mode === 'auto' || ai.mode === 'cloud')) {
      try {
        output = await FqVoiceAiAnalyzer.complete(ai, systemPrompt, userPrompt);
      } catch (error) {
        output = '';
      }
    }
    if (output.trim().length === 0 && ai.mode !== 'cloud') {
      try {
        output = await FqVoiceLlmAttributor.runText(context, `${systemPrompt}\n${userPrompt}`, 512);
      } catch (error) {
        output = '';
      }
    }
    const pairs: string[][] = fqParseAssignPairs(output);
    for (const pair of pairs) {
      const roleName: string = pair[0];
      const voiceName: string = pair[1];
      let roleHit: FqVoiceRole | null = null;
      for (const role of cast.roles) {
        if (role.manual || role.engineId.length > 0) {
          continue;
        }
        const aliases: string[] = FqVoiceAnnotator.roleAliases(role);
        if (aliases.indexOf(roleName) >= 0) {
          roleHit = role;
          break;
        }
      }
      if (roleHit === null) {
        continue;
      }
      const key: string = voiceName.toLowerCase();
      let itemHit: FqVoicePoolItem | null = null;
      for (const item of fqEffectiveVoicePool(cast)) {
        if (item.reservedBy.length > 0 || fqEngineBoundByRole(cast, item.engineId)) {
          continue;
        }
        const engine: FqHttpTtsEngine | null = FqTtsEngineStore.byId(item.engineId);
        if (engine === null || !engine.enabled) {
          continue;
        }
        if (engine.id.toLowerCase() === key || engine.name.trim().toLowerCase() === key
          || engine.name.trim().toLowerCase().indexOf(key) >= 0) {
          itemHit = item;
          break;
        }
      }
      if (itemHit === null) {
        continue;
      }
      roleHit.engineId = itemHit.engineId;
      itemHit.reservedBy = roleHit.id;
      result.assigned += 1;
      aiApplied = true;
    }
  }
  if (aiApplied) {
    FqVoiceCastStore.put(cast);
  }
  const fallback: FqVoiceAssignResult = fqAutoAssignRoleEngines(cast);
  result.assigned += fallback.assigned;
  result.reused += fallback.reused;
  result.unassigned += fallback.unassigned;
  result.reusedNames.push(...fallback.reusedNames);
  result.unassignedNames.push(...fallback.unassignedNames);
  if (result.hasChanges() || aiApplied) {
    FqVoiceCastStore.put(cast);
  }
  return result;
}
