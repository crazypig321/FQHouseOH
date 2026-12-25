/**
 * 分角色朗读 P1：按书自动发现角色（识别 → 缓存 → 可编辑）。
 *
 * - 取样：首章 + 均匀抽若干章（每章截断），总文本 ≤ 40KB；
 * - 识别：端侧 Qwen3-4B（libfqllm_napi）优先 / 在线 OpenAI 兼容接口，沿用
 *   FqVoiceAiConfig 的识别方式档位（auto/llm/cloud/off）；失败降级为 L1 规则候选；
 * - 合并：主名归一、别名并集合并、性别多数投票、重要度累加，截取 Top 11（+旁白）；
 * - 缓存：`fq_voice_book_roles`（按书，LRU 200；派生缓存不进备份，已登记清除数据）。
 */

import preferences from '@ohos.data.preferences';
import { common } from '@kit.AbilityKit';
import { http } from '@kit.NetworkKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import {
  FqVoiceAiConfig,
  FqVoiceAnnotator,
  FqVoiceCast,
  FqVoiceCastStore,
  FqVoiceLlmAttributor,
  FqVoiceRole,
  FQ_VOICE_NAME_MAX,
  FQ_VOICE_ROLE_MAX,
} from './FqVoiceCast';
import { fqAsArray, fqAsRecord, fqParseObject, fqStr } from './FqJson';
import { fqStoreBus } from './FqStoreBus';
import { FqAppSettingsStore } from './FqAppSettingsStore';
import {
  FQ_VOICE_ASSIGN_VERSION,
  FqVoiceAssignResult,
  fqAssignSummaryText,
  fqAutoAssignRoleEngines,
} from './FqVoiceAutoAssign';

const TAG: string = 'FqVoiceBookRoles';
const STORE_NAME: string = 'fq_voice_book_roles';
const DOC_KEY: string = 'profiles_v1';
/** 单书角色画像上限（LRU）。 */
const MAX_PROFILES: number = 200;
/** 提示词/解析版本：升级会令旧缓存失效。 */
const PROMPT_VERSION: number = 1;
/** 取样章节数上限（首章 + 均匀抽样；6 章覆盖更多配角）。 */
const SAMPLE_CHAPTERS: number = 6;
/** 单章截断字符数。 */
const SAMPLE_CHAPTER_CHARS: number = 12000;
/** 端侧单批提示词上限字符数。 */
const LOCAL_BATCH_CHARS: number = 12000;
/** 角色数量上限（方案上限 12，留 1 位给用户手加）。 */
const ROLE_LIMIT: number = 11;
const NAME_MAX: number = 12;
const ALIAS_MAX: number = 8;
const QUOTE_MAX: number = 40;

/** 不成角色的泛称/代词黑名单。 */
const ROLE_STOPWORDS: string[] = [
  '他', '她', '我', '你', '您', '它', '他们', '她们', '我们', '你们', '大家', '众人',
  '所有人', '有人', '旁人', '对方', '此人', '那人', '这人', '自己', '别人', '老者',
  '少年', '少女', '男人', '女人', '男声', '女声', '旁白', '系统', '老师', '先生',
  '小姐', '大人', '陛下', '殿下', '掌门', '长老', '师兄', '师姐', '师弟', '师妹',
];

/** 书内角色候选。 */
export class FqBookRoleCandidate {
  name: string = '';
  aliases: string[] = [];
  /** male / female / unknown */
  gender: string = 'unknown';
  /** 估算对白段落数。 */
  importance: number = 0;
  /** 证据引文（≤40 字）。 */
  quote: string = '';
  /** 首次出现章下标。 */
  chapterIndex: number = 0;
  confidence: number = 0;

  constructor(name: string, aliases: string[], gender: string, importance: number,
    quote: string, chapterIndex: number, confidence: number) {
    this.name = name;
    this.aliases = aliases;
    this.gender = gender;
    this.importance = importance;
    this.quote = quote;
    this.chapterIndex = chapterIndex;
    this.confidence = confidence;
  }

  toRecord(): Record<string, Object> {
    const rec: Record<string, Object> = {};
    rec['name'] = this.name;
    rec['aliases'] = this.aliases;
    rec['gender'] = this.gender;
    rec['importance'] = this.importance;
    rec['quote'] = this.quote;
    rec['chapterIndex'] = this.chapterIndex;
    rec['confidence'] = this.confidence;
    return rec;
  }

  static fromRecord(rec: Record<string, Object>): FqBookRoleCandidate | null {
    const name: string = fqStr(rec, 'name').trim();
    if (name.length === 0) {
      return null;
    }
    const aliases: string[] = [];
    const rawAliases: Object[] | null = fqAsArray(rec['aliases'] as Object);
    if (rawAliases !== null) {
      for (const item of rawAliases) {
        if (typeof item === 'string' && item.trim().length > 0) {
          aliases.push(item.trim());
        }
      }
    }
    const genderRaw: string = fqStr(rec, 'gender');
    const importance: number = Number(rec['importance']);
    const confidence: number = Number(rec['confidence']);
    return new FqBookRoleCandidate(name, aliases,
      genderRaw === 'male' || genderRaw === 'female' ? genderRaw : 'unknown',
      Number.isFinite(importance) ? Math.max(0, Math.trunc(importance)) : 0,
      fqStr(rec, 'quote'), Number.isFinite(Number(rec['chapterIndex']))
        ? Math.trunc(Number(rec['chapterIndex'])) : 0,
      Number.isFinite(confidence) ? Math.min(1, Math.max(0, confidence)) : 0.5);
  }
}

/** 单书角色画像（派生缓存）。 */
export class FqBookRoleProfile {
  bookId: string = '';
  bookTitle: string = '';
  /** model: rule / llm-local / llm-cloud */
  model: string = 'rule';
  generatedAt: number = 0;
  sampleSignature: string = '';
  status: string = 'ready';
  /** 上次「应用到方案」的目标方案 id（空 = 未应用）。 */
  appliedCastId: string = '';
  /** 用户手工编辑过候选（重新识别时保留手动字段，后续 P2 自动分配不再覆盖）。 */
  editedByUser: boolean = false;
  /** 书本来源（'' / local / shuqi / qimao / legado，仅诊断用）。 */
  sourceKind: string = '';
  /** 上次自动分配音色使用的规则版本（0 = 未分配过）。 */
  autoAssignVersion: number = 0;
  roles: FqBookRoleCandidate[] = [];

  constructor(bookId: string, bookTitle: string, model: string, generatedAt: number,
    sampleSignature: string, status: string, roles: FqBookRoleCandidate[]) {
    this.bookId = bookId;
    this.bookTitle = bookTitle;
    this.model = model;
    this.generatedAt = generatedAt;
    this.sampleSignature = sampleSignature;
    this.status = status;
    this.roles = roles;
  }

  toRecord(): Record<string, Object> {
    const roleRecords: Record<string, Object>[] = [];
    for (const role of this.roles) {
      roleRecords.push(role.toRecord());
    }
    const rec: Record<string, Object> = {};
    rec['bookId'] = this.bookId;
    rec['bookTitle'] = this.bookTitle;
    rec['model'] = this.model;
    rec['generatedAt'] = this.generatedAt;
    rec['sampleSignature'] = this.sampleSignature;
    rec['status'] = this.status;
    rec['appliedCastId'] = this.appliedCastId;
    rec['editedByUser'] = this.editedByUser;
    rec['sourceKind'] = this.sourceKind;
    rec['autoAssignVersion'] = this.autoAssignVersion;
    rec['roles'] = roleRecords;
    rec['version'] = PROMPT_VERSION;
    return rec;
  }

  static fromRecord(rec: Record<string, Object>): FqBookRoleProfile | null {
    const bookId: string = fqStr(rec, 'bookId').trim();
    if (bookId.length === 0) {
      return null;
    }
    const version: number = Number(rec['version']);
    if (Number.isFinite(version) && version !== PROMPT_VERSION) {
      return null;
    }
    const roles: FqBookRoleCandidate[] = [];
    const rawRoles: Object[] | null = fqAsArray(rec['roles'] as Object);
    if (rawRoles !== null) {
      for (const item of rawRoles) {
        const roleRec: Record<string, Object> | null = fqAsRecord(item);
        if (roleRec === null) {
          continue;
        }
        const role: FqBookRoleCandidate | null = FqBookRoleCandidate.fromRecord(roleRec);
        if (role !== null) {
          roles.push(role);
        }
      }
    }
    const profile: FqBookRoleProfile = new FqBookRoleProfile(bookId, fqStr(rec, 'bookTitle'),
      fqStr(rec, 'model'),
      Number(rec['generatedAt']) || 0, fqStr(rec, 'sampleSignature'),
      fqStr(rec, 'status').length > 0 ? fqStr(rec, 'status') : 'ready', roles);
    profile.appliedCastId = fqStr(rec, 'appliedCastId');
    profile.editedByUser = rec['editedByUser'] === true;
    profile.sourceKind = fqStr(rec, 'sourceKind');
    const assignVersion: number = Number(rec['autoAssignVersion']);
    profile.autoAssignVersion = Number.isFinite(assignVersion)
      ? Math.max(0, Math.trunc(assignVersion)) : 0;
    return profile;
  }
}

/** 角色画像仓库（preferences 单 JSON 文档；按 bookId 覆盖，LRU 上限）。 */
export class FqVoiceBookRoleStore {
  private static pref: preferences.Preferences | null = null;
  private static profiles: FqBookRoleProfile[] = [];

  public static init(context: common.Context): void {
    if (FqVoiceBookRoleStore.pref !== null) {
      return;
    }
    try {
      FqVoiceBookRoleStore.pref = preferences.getPreferencesSync(context,
        { name: STORE_NAME });
    } catch (error) {
      FqVoiceBookRoleStore.pref = null;
      return;
    }
    FqVoiceBookRoleStore.load();
  }

  private static load(): void {
    const pref: preferences.Preferences | null = FqVoiceBookRoleStore.pref;
    if (pref === null) {
      return;
    }
    try {
      const raw: preferences.ValueType = pref.getSync(DOC_KEY, '');
      if (typeof raw !== 'string' || raw.length === 0) {
        return;
      }
      const list: Object[] | null = fqAsArray(JSON.parse(raw) as Object);
      if (list === null) {
        return;
      }
      const profiles: FqBookRoleProfile[] = [];
      for (const item of list) {
        const rec: Record<string, Object> | null = fqAsRecord(item);
        if (rec === null) {
          continue;
        }
        const profile: FqBookRoleProfile | null = FqBookRoleProfile.fromRecord(rec);
        if (profile !== null) {
          profiles.push(profile);
        }
      }
      FqVoiceBookRoleStore.profiles = profiles;
    } catch (error) {
      FqVoiceBookRoleStore.profiles = [];
    }
  }

  private static persist(): void {
    const pref: preferences.Preferences | null = FqVoiceBookRoleStore.pref;
    if (pref === null) {
      return;
    }
    const list: Record<string, Object>[] = [];
    for (const profile of FqVoiceBookRoleStore.profiles) {
      list.push(profile.toRecord());
    }
    try {
      pref.putSync(DOC_KEY, JSON.stringify(list));
      pref.flush().catch((_error: BusinessError): void => {
        // 落盘失败不阻断
      });
    } catch (error) {
      // 忽略写入失败
    }
  }

  public static byBookId(bookId: string): FqBookRoleProfile | null {
    const key: string = bookId.trim();
    if (key.length === 0) {
      return null;
    }
    for (const profile of FqVoiceBookRoleStore.profiles) {
      if (profile.bookId === key) {
        return profile;
      }
    }
    return null;
  }

  public static put(profile: FqBookRoleProfile): void {
    const next: FqBookRoleProfile[] = [];
    for (const item of FqVoiceBookRoleStore.profiles) {
      if (item.bookId !== profile.bookId) {
        next.push(item);
      }
    }
    next.push(profile);
    while (next.length > MAX_PROFILES) {
      next.shift();
    }
    FqVoiceBookRoleStore.profiles = next;
    FqVoiceBookRoleStore.persist();
    fqStoreBus.bookRoleVersion++;
  }

  public static remove(bookId: string): void {
    const next: FqBookRoleProfile[] = [];
    for (const item of FqVoiceBookRoleStore.profiles) {
      if (item.bookId !== bookId) {
        next.push(item);
      }
    }
    FqVoiceBookRoleStore.profiles = next;
    FqVoiceBookRoleStore.persist();
    fqStoreBus.bookRoleVersion++;
  }

  public static all(): FqBookRoleProfile[] {
    return FqVoiceBookRoleStore.profiles.slice();
  }
}

/** 识别进度回调。 */
export interface FqBookRoleScanHooks {
  onProgress: (phase: string, current: number, total: number) => void;
}

/** 「应用到方案」结果统计。 */
export class FqBookRoleApplyResult {
  /** 新增角色数。 */
  added: number = 0;
  /** 命中既有角色（补别名/补性别）数。 */
  merged: number = 0;
  /** 方案角色已满被丢弃数。 */
  skipped: number = 0;
}

/** 应用目标方案：已选中方案优先，否则新建「书名 分角色」（旁白跟随全局）。 */
export function fqPickOrCreateCast(bookTitle: string): FqVoiceCast {
  const selectedId: string = FqAppSettingsStore.getTtsCastId();
  if (selectedId.length > 0) {
    const selected: FqVoiceCast | null = FqVoiceCastStore.byId(selectedId);
    if (selected !== null) {
      return selected;
    }
  }
  const title: string = bookTitle.trim().length > 0 ? bookTitle : '本书';
  const cast: FqVoiceCast = new FqVoiceCast(FqVoiceCastStore.newId('cast'),
    `${title} 分角色`, '', [], []);
  FqVoiceCastStore.put(cast);
  return cast;
}

/** 本书的应用目标方案：上次应用过的方案优先（再次应用即覆盖同一方案），
 *  其次当前选中方案，最后新建「书名 分角色」。 */
export function fqPickBookCast(profile: FqBookRoleProfile, bookTitle: string): FqVoiceCast {
  if (profile.appliedCastId.length > 0) {
    const applied: FqVoiceCast | null = FqVoiceCastStore.byId(profile.appliedCastId);
    if (applied !== null) {
      return applied;
    }
  }
  return fqPickOrCreateCast(bookTitle);
}

/** 把本书识别结果并进方案：别名并集合并 + 补性别；引擎绑定一律留空（跟随旁白，
 *  音色分配留给后续阶段）；命中既有角色时不改动已绑定引擎。 */
export function fqApplyBookRolesToCast(profile: FqBookRoleProfile,
  cast: FqVoiceCast): FqBookRoleApplyResult {
  const result: FqBookRoleApplyResult = new FqBookRoleApplyResult();
  for (const candidate of profile.roles) {
    const names: string[] = [];
    if (candidate.name.length > 0) {
      names.push(candidate.name);
    }
    for (const alias of candidate.aliases) {
      if (names.indexOf(alias) < 0) {
        names.push(alias);
      }
    }
    if (names.length === 0) {
      continue;
    }
    let target: FqVoiceRole | null = null;
    for (const role of cast.roles) {
      const roleNames: string[] = FqVoiceAnnotator.roleAliases(role);
      for (const name of names) {
        if (roleNames.indexOf(name) >= 0) {
          target = role;
          break;
        }
      }
      if (target !== null) {
        break;
      }
    }
    if (target !== null) {
      // 本书角色页为准：覆盖主名/别名与性别；已绑定的音色与 manual 标记保留
      const rebuilt: string = names.join(';').substring(0, FQ_VOICE_NAME_MAX);
      if (rebuilt !== target.name) {
        target.name = rebuilt;
      }
      if (candidate.gender !== 'unknown' && target.gender !== candidate.gender) {
        target.gender = candidate.gender;
      }
      result.merged += 1;
      continue;
    }
    if (cast.roles.length >= FQ_VOICE_ROLE_MAX) {
      result.skipped += 1;
      continue;
    }
    cast.roles.push(new FqVoiceRole(FqVoiceCastStore.newId('role'),
      names.join(';').substring(0, FQ_VOICE_NAME_MAX), '',
      candidate.gender === 'unknown' ? '' : candidate.gender));
    result.added += 1;
  }
  if (result.added > 0 || result.merged > 0) {
    FqVoiceCastStore.put(cast);
  }
  return result;
}

/** 画像应用结果：并入角色 + 按性别自动分配音色。 */
export class FqBookRoleApplyOutcome {
  roles: FqBookRoleApplyResult = new FqBookRoleApplyResult();
  voices: FqVoiceAssignResult = new FqVoiceAssignResult();
  /** 可直接展示的摘要（空串 = 无变化）。 */
  summary: string = '';
}

/** 角色在本书画像中的重要度（按任一别名命中候选；未命中按 0）。 */
function fqRoleImportanceOf(profile: FqBookRoleProfile, role: FqVoiceRole): number {
  const names: string[] = FqVoiceAnnotator.roleAliases(role);
  for (const candidate of profile.roles) {
    const candidateNames: string[] = [candidate.name].concat(candidate.aliases);
    for (const name of names) {
      if (candidateNames.indexOf(name) >= 0) {
        return candidate.importance;
      }
    }
  }
  return 0;
}

/**
 * 应用画像到方案：先并入角色（别名合并），再按性别自动分配音色
 * （只填空位，手工绑定/已绑定引擎的角色不动），最后回写画像与方案。
 */
export function fqApplyBookRolesAndAssign(profile: FqBookRoleProfile,
  cast: FqVoiceCast): FqBookRoleApplyOutcome {
  const outcome: FqBookRoleApplyOutcome = new FqBookRoleApplyOutcome();
  outcome.roles = fqApplyBookRolesToCast(profile, cast);
  outcome.voices = fqAutoAssignRoleEngines(cast,
    (role: FqVoiceRole): number => fqRoleImportanceOf(profile, role));
  if (outcome.voices.hasChanges()) {
    FqVoiceCastStore.put(cast);
  }
  profile.appliedCastId = cast.id;
  profile.autoAssignVersion = FQ_VOICE_ASSIGN_VERSION;
  FqVoiceBookRoleStore.put(profile);
  const parts: string[] = [];
  if (outcome.roles.added > 0) {
    parts.push(`新增 ${outcome.roles.added} 个角色`);
  }
  if (outcome.roles.merged > 0) {
    parts.push(`合并 ${outcome.roles.merged} 个角色`);
  }
  if (outcome.roles.skipped > 0) {
    parts.push(`${outcome.roles.skipped} 个超出角色上限`);
  }
  const voiceText: string = fqAssignSummaryText(outcome.voices);
  if (voiceText.length > 0) {
    parts.push(voiceText);
  }
  outcome.summary = parts.length > 0 ? parts.join('；') : '方案角色已是最新，无需变更';
  return outcome;
}


/** 取样章节（index + 文本）。 */
export class FqRoleSample {
  index: number = 0;
  text: string = '';

  constructor(index: number, text: string) {
    this.index = index;
    this.text = text;
  }
}

function fqHash(text: string): string {
  let hash: number = 5381;
  for (let i: number = 0; i < text.length; i++) {
    hash = ((hash << 5) + hash + text.charCodeAt(i)) | 0;
  }
  return (hash >>> 0).toString(16);
}

function fqNormalizeName(raw: string): string {
  return raw.replace(/[\s，。！？、,.!?：:；“”"'”’（）()]/g, '').substring(0, NAME_MAX);
}

function fqIsStopword(name: string): boolean {
  return ROLE_STOPWORDS.indexOf(name) >= 0 || name.length < 2;
}

/** L1 规则候选（无模型时的兜底）：说话动词前的人名 + 引号数量粗估。 */
function fqExtractRuleCandidates(text: string, chapterIndex: number): FqBookRoleCandidate[] {
  const counts: Map<string, number> = new Map<string, number>();
  const quote: Map<string, string> = new Map<string, string>();
  const verbRe: RegExp = /([\u4e00-\u9fa5]{2,4})(?:说道|说|道|问道|问|喊道|喊|笑道|笑|答道|答|怒道|冷哼|喃喃道|低声道|沉声道)/g;
  let match: RegExpExecArray | null = verbRe.exec(text);
  while (match !== null) {
    const name: string = fqNormalizeName(match[1]);
    if (!fqIsStopword(name)) {
      counts.set(name, (counts.get(name) ?? 0) + 1);
      if (!quote.has(name)) {
        quote.set(name, match[0].substring(0, QUOTE_MAX));
      }
    }
    match = verbRe.exec(text);
  }
  const result: FqBookRoleCandidate[] = [];
  counts.forEach((count: number, name: string): void => {
    result.push(new FqBookRoleCandidate(name, [], 'unknown', count,
      quote.get(name) ?? '', chapterIndex, 0.4));
  });
  result.sort((a: FqBookRoleCandidate, b: FqBookRoleCandidate): number =>
    b.importance - a.importance);
  return result;
}

/** 合并候选：别名交集合并且性别投票/重要度累加。 */
function fqMergeCandidates(list: FqBookRoleCandidate[]): FqBookRoleCandidate[] {
  const merged: FqBookRoleCandidate[] = [];
  for (const incoming of list) {
    let target: FqBookRoleCandidate | null = null;
    for (const existing of merged) {
      const existingNames: string[] = [existing.name].concat(existing.aliases);
      const incomingNames: string[] = [incoming.name].concat(incoming.aliases);
      let hit: boolean = false;
      for (const name of incomingNames) {
        if (existingNames.indexOf(name) >= 0) {
          hit = true;
          break;
        }
      }
      if (hit) {
        target = existing;
        break;
      }
    }
    if (target === null) {
      merged.push(new FqBookRoleCandidate(incoming.name, incoming.aliases.slice(),
        incoming.gender, incoming.importance, incoming.quote,
        incoming.chapterIndex, incoming.confidence));
      continue;
    }
    const mergedRole: FqBookRoleCandidate = target;
    mergedRole.importance += incoming.importance;
    if (mergedRole.quote.length === 0) {
      mergedRole.quote = incoming.quote;
    }
    if (mergedRole.gender === 'unknown' && incoming.gender !== 'unknown') {
      mergedRole.gender = incoming.gender;
    }
    const names: string[] = [mergedRole.name].concat(mergedRole.aliases);
    const addName: (name: string) => void = (name: string): void => {
      if (name.length === 0 || name === mergedRole.name || names.indexOf(name) >= 0) {
        return;
      }
      if (mergedRole.aliases.length < ALIAS_MAX) {
        mergedRole.aliases.push(name);
        names.push(name);
      }
    };
    addName(incoming.name);
    for (const alias of incoming.aliases) {
      addName(alias);
    }
    mergedRole.confidence = Math.max(mergedRole.confidence, incoming.confidence);
  }
  merged.sort((a: FqBookRoleCandidate, b: FqBookRoleCandidate): number =>
    b.importance - a.importance);
  return merged.slice(0, ROLE_LIMIT);
}

/** 重新识别时保留用户手工改过的条目（命中同名的沿用旧名字/别名/性别，重要度取新值）。 */
function fqKeepManualEdits(fresh: FqBookRoleCandidate[],
  previous: FqBookRoleCandidate[]): FqBookRoleCandidate[] {
  const result: FqBookRoleCandidate[] = [];
  for (const role of fresh) {
    const names: string[] = [role.name].concat(role.aliases);
    let manual: FqBookRoleCandidate | null = null;
    for (const old of previous) {
      const oldNames: string[] = [old.name].concat(old.aliases);
      for (const name of names) {
        if (oldNames.indexOf(name) >= 0) {
          manual = old;
          break;
        }
      }
      if (manual !== null) {
        break;
      }
    }
    if (manual === null) {
      result.push(role);
      continue;
    }
    result.push(new FqBookRoleCandidate(manual.name, manual.aliases.slice(), manual.gender,
      role.importance, role.quote.length > 0 ? role.quote : manual.quote, role.chapterIndex,
      Math.max(role.confidence, manual.confidence)));
  }
  return result;
}

/** 提示词（端侧单 user 消息 / 在线 system+user 共用正文）。 */
function fqBuildRolePrompt(samples: FqRoleSample[]): string {
  const parts: string[] = [];
  parts.push('你是小说角色抽取器。给定若干章节节选，输出书中"有对白"的角色清单。');
  parts.push('规则：');
  parts.push('1) 只输出说话角色，旁白、叙述者、泛称（他/她/我/你/众人/老师等）不要输出；');
  parts.push('2) 同一人物的不同称呼合并到 aliases（如 韩立/韩道友/韩兄）；');
  parts.push('3) gender 根据称呼、他/她、亲属称谓、说话动词判断，不确定输出 unknown；');
  parts.push('4) importance = 该人物对白段落数估算（整数）；');
  parts.push('5) 名字去空白与标点，长度 2-12 字；aliases 只放真实称呼，不放师兄/长老/大人等泛称，'
    + '不放单字；尽量列全所有有对白的角色（含只出场几次的配角），最多 11 个，按 importance 降序；');
  parts.push('6) 只输出 JSON，不要任何解释：');
  parts.push('{"roles":[{"name":"","aliases":[],"gender":"male|female|unknown","importance":0,"quote":""}]}');
  parts.push('示例：{"roles":[{"name":"韩立","aliases":["韩道友","韩兄"],'
    + '"gender":"male","importance":37,"quote":"韩立淡淡道：既然来了，就留下吧。"},'
    + '{"name":"南宫婉","aliases":["南宫仙子"],"gender":"female","importance":21,'
    + '"quote":"南宫婉轻声道：你总算来了。"}]}');
  parts.push('若无法判断输出 {"roles":[]}。');
  parts.push('');
  for (const sample of samples) {
    parts.push(`【第 ${sample.index + 1} 章节选】`);
    parts.push(sample.text);
    parts.push('');
  }
  return parts.join('\n');
}

/** 从模型输出提取 JSON 角色数组（容忍前后缀文本/代码块）。 */
function fqParseRolesOutput(text: string, chapterIndex: number): FqBookRoleCandidate[] {
  const start: number = text.indexOf('{');
  const end: number = text.lastIndexOf('}');
  if (start < 0 || end <= start) {
    return [];
  }
  let parsed: Record<string, Object> | null = null;
  try {
    parsed = fqParseObject(text.substring(start, end + 1));
  } catch (error) {
    parsed = null;
  }
  if (parsed === null) {
    return [];
  }
  const rawRoles: Object[] | null = fqAsArray(parsed['roles'] as Object);
  if (rawRoles === null) {
    return [];
  }
  const roles: FqBookRoleCandidate[] = [];
  for (const item of rawRoles) {
    const rec: Record<string, Object> | null = fqAsRecord(item);
    if (rec === null) {
      continue;
    }
    const name: string = fqNormalizeName(fqStr(rec, 'name'));
    if (name.length === 0 || fqIsStopword(name)) {
      continue;
    }
    const aliases: string[] = [];
    const rawAliases: Object[] | null = fqAsArray(rec['aliases'] as Object);
    if (rawAliases !== null) {
      for (const alias of rawAliases) {
        if (typeof alias !== 'string') {
          continue;
        }
        const normalized: string = fqNormalizeName(alias);
        if (normalized.length > 0 && normalized !== name && !fqIsStopword(normalized)) {
          aliases.push(normalized);
        }
      }
    }
    const genderRaw: string = fqStr(rec, 'gender').trim();
    const gender: string = genderRaw === 'male' || genderRaw === 'female'
      ? genderRaw : 'unknown';
    const importanceRaw: number = Number(rec['importance']);
    const importance: number = Number.isFinite(importanceRaw)
      ? Math.max(1, Math.trunc(importanceRaw)) : 1;
    roles.push(new FqBookRoleCandidate(name, aliases.slice(0, ALIAS_MAX), gender,
      importance, fqStr(rec, 'quote').substring(0, QUOTE_MAX), chapterIndex, 0.75));
  }
  return roles;
}

/**
 * 端侧推理（复用 FqVoiceLlmAttributor 的共享会话）：绝不另开第二份 4B 模型，
 * 双会话叠加会触发系统 RSS_THRESHOLD_KILLER 直接杀进程（无 JS 日志的闪退）。
 */
class FqRoleLocalEngine {
  static async chat(context: common.Context, prompt: string): Promise<string> {
    return await FqVoiceLlmAttributor.runText(context, prompt, 1024);
  }
}

/** 在线 OpenAI 兼容调用（chat/completions，单轮）。 */
async function fqRoleCloudChat(ai: FqVoiceAiConfig, prompt: string): Promise<string> {
  const base: string = ai.baseUrl.trim().replace(/\/+$/, '')
    .replace(/\/chat\/completions$/, '');
  const url: string = `${base}/chat/completions`;
  const messages: Record<string, Object>[] = [];
  const systemMsg: Record<string, Object> = {};
  systemMsg['role'] = 'system';
  systemMsg['content'] = '你是严谨的中文小说角色抽取器，只输出 JSON。';
  messages.push(systemMsg);
  const userMsg: Record<string, Object> = {};
  userMsg['role'] = 'user';
  userMsg['content'] = prompt;
  messages.push(userMsg);
  const body: Record<string, Object> = {};
  body['model'] = ai.model;
  body['messages'] = messages;
  body['temperature'] = 0;
  body['stream'] = false;
  const client: http.HttpRequest = http.createHttp();
  try {
    const headers: Record<string, string> = {};
    headers['Content-Type'] = 'application/json';
    if (ai.apiKey.trim().length > 0) {
      headers['Authorization'] = `Bearer ${ai.apiKey.trim()}`;
    }
    const response: http.HttpResponse = await client.request(url, {
      method: http.RequestMethod.POST,
      header: headers,
      extraData: JSON.stringify(body),
      connectTimeout: 15000,
      readTimeout: 60000,
    });
    if (response.responseCode < 200 || response.responseCode >= 300) {
      throw new Error(`AI 接口错误(${response.responseCode})`);
    }
    const text: string = typeof response.result === 'string'
      ? response.result : JSON.stringify(response.result);
    const root: Record<string, Object> | null = fqParseObject(text);
    const choices: Object[] | null = root === null ? null : fqAsArray(root['choices'] as Object);
    if (choices === null || choices.length === 0) {
      throw new Error('AI 接口返回缺少 choices');
    }
    const choiceRec: Record<string, Object> | null = fqAsRecord(choices[0]);
    const messageRec: Record<string, Object> | null =
      choiceRec === null ? null : fqAsRecord(choiceRec['message']);
    const content: string = messageRec === null ? '' : fqStr(messageRec, 'content');
    if (content.trim().length === 0) {
      throw new Error('AI 接口返回缺少回复内容');
    }
    return content;
  } finally {
    client.destroy();
  }
}

/** 识别编排：取样 → (在线/端侧/规则) → 合并 → 落库。 */
export class FqBookRoleScanner {
  /** 识别进行中标记（端侧会话内存开销大，禁止并发；页面据此禁用入口）。 */
  private static scanning: boolean = false;
  /** 用户离开页面请求中断（下次检查点抛「已取消」，不再后台跑）。 */
  private static cancelled: boolean = false;

  /** 是否正在识别（页面进度态判断）。 */
  static isScanning(): boolean {
    return FqBookRoleScanner.scanning;
  }

  /** 请求中断识别（离开听书页/本书角色页时调用；非阻塞，检查点生效）。 */
  static cancel(): void {
    if (FqBookRoleScanner.scanning) {
      FqBookRoleScanner.cancelled = true;
      hilog.info(0x0001, TAG, 'scan cancel requested');
    }
  }

  /** 检查点：被取消则抛错结束（finally 里释放端侧会话）。 */
  private static throwIfCancelled(): void {
    if (FqBookRoleScanner.cancelled) {
      throw new Error('已取消识别');
    }
  }

  /** 取一个取样章节下标序列（首章 + 均匀抽样去重）。 */
  static sampleIndexes(total: number): number[] {
    const indexes: number[] = [];
    if (total <= 0) {
      return indexes;
    }
    const wanted: number[] = [0];
    if (total > 1) {
      const steps: number = SAMPLE_CHAPTERS - 1;
      for (let i: number = 1; i <= steps; i++) {
        wanted.push(Math.floor((total - 1) * i / steps));
      }
    }
    for (const index of wanted) {
      if (indexes.indexOf(index) < 0) {
        indexes.push(index);
      }
    }
    return indexes;
  }

  static async scan(context: common.Context, bookId: string, bookTitle: string,
    chapterCount: number,
    readChapter: (index: number) => Promise<string>,
    hooks: FqBookRoleScanHooks, sourceKind: string = ''): Promise<FqBookRoleProfile> {
    if (FqBookRoleScanner.scanning) {
      throw new Error('角色识别进行中，请稍候');
    }
    FqBookRoleScanner.scanning = true;
    FqBookRoleScanner.cancelled = false;
    try {
      return await FqBookRoleScanner.doScan(context, bookId, bookTitle, chapterCount,
        readChapter, hooks, sourceKind);
    } finally {
      FqBookRoleScanner.scanning = false;
      // 识别结束立即释放端侧会话：4B 常驻约 2.9GB，前台 RSS 超阈值会被系统直接杀进程
      FqVoiceLlmAttributor.releaseSession();
    }
  }

  private static async doScan(context: common.Context, bookId: string, bookTitle: string,
    chapterCount: number,
    readChapter: (index: number) => Promise<string>,
    hooks: FqBookRoleScanHooks, sourceKind: string): Promise<FqBookRoleProfile> {

    const indexes: number[] = FqBookRoleScanner.sampleIndexes(chapterCount);
    if (indexes.length === 0) {
      throw new Error('本书暂无章节，无法识别角色');
    }
    const samples: FqRoleSample[] = [];
    const signatureParts: string[] = [];
    for (let i: number = 0; i < indexes.length; i++) {
      FqBookRoleScanner.throwIfCancelled();
      hooks.onProgress('sample', i + 1, indexes.length);
      const raw: string = await readChapter(indexes[i]);
      FqBookRoleScanner.throwIfCancelled();
      const text: string = raw.trim().substring(0, SAMPLE_CHAPTER_CHARS);
      samples.push(new FqRoleSample(indexes[i], text));
      signatureParts.push(`${indexes[i]}:${text.length}`);
    }
    const signature: string = `${PROMPT_VERSION}:${fqHash(signatureParts.join('|'))}`;
    let sampleChars: number = 0;
    for (const sample of samples) {
      sampleChars += sample.text.length;
    }
    hilog.info(0x0001, TAG,
      'scan sample book=%{public}s chapters=%{public}d samples=%{public}d chars=%{public}d',
      bookId, chapterCount, samples.length, sampleChars);
    const ai: FqVoiceAiConfig = FqVoiceCastStore.getAiConfig();
    const mode: string = ai.mode;
    hilog.info(0x0001, TAG,
      'scan mode=%{public}s configured=%{public}s book=%{public}s samples=%{public}d',
      mode, ai.configured() ? 'yes' : 'no', bookId, samples.length);
    if (mode === 'off') {
      // 识别方式关闭 = 不识别（不静默降级规则/在线，避免用户以为已关闭却仍调模型）
      throw new Error('识别方式已关闭，请先在分角色朗读页把「识别方式」改为自动/端侧/在线');
    }
    let candidates: FqBookRoleCandidate[] = [];
    let model: string = 'rule';
    {
      const cloudReady: boolean = ai.configured() && (mode === 'auto' || mode === 'cloud');
      const localReady: boolean = mode === 'auto' || mode === 'llm';
      if (cloudReady) {
        try {
          FqBookRoleScanner.throwIfCancelled();
          hooks.onProgress('cloud', 1, 1);
          const output: string = await fqRoleCloudChat(ai, fqBuildRolePrompt(samples));
          candidates = fqParseRolesOutput(output, samples[0].index);
          if (candidates.length > 0) {
            model = 'llm-cloud';
          }
        } catch (error) {
          hilog.warn(0x0001, TAG, 'cloud scan failed: %{public}s', `${error}`);
          // 中断不是失败：直接结束，不落规则兜底
          FqBookRoleScanner.throwIfCancelled();
        }
      }
      if (candidates.length === 0 && localReady) {
        try {
          // 端侧分批：按字符预算切批，多批结果合并
          const batches: FqRoleSample[][] = FqBookRoleScanner.packBatches(samples);
          const localRoles: FqBookRoleCandidate[] = [];
          for (let i: number = 0; i < batches.length; i++) {
            FqBookRoleScanner.throwIfCancelled();
            hooks.onProgress('local', i + 1, batches.length);
            const output: string = await FqRoleLocalEngine.chat(context,
              fqBuildRolePrompt(batches[i]));
            FqBookRoleScanner.throwIfCancelled();
            const parsed: FqBookRoleCandidate[] =
              fqParseRolesOutput(output, batches[i][0].index);
            hilog.info(0x0001, TAG,
              'local batch %{public}d/%{public}d samples=%{public}d parsed=%{public}d',
              i + 1, batches.length, batches[i].length, parsed.length);
            for (const role of parsed) {
              localRoles.push(role);
            }
          }
          if (localRoles.length > 0) {
            candidates = localRoles;
            model = 'llm-local';
          }
        } catch (error) {
          hilog.warn(0x0001, TAG, 'local scan failed: %{public}s', `${error}`);
          FqBookRoleScanner.throwIfCancelled();
        }
      }
    }
    if (candidates.length === 0) {
      hooks.onProgress('rule', 1, samples.length);
      for (const sample of samples) {
        FqBookRoleScanner.throwIfCancelled();
        const ruleRoles: FqBookRoleCandidate[] =
          fqExtractRuleCandidates(sample.text, sample.index);
        for (const role of ruleRoles) {
          candidates.push(role);
        }
      }
      model = 'rule';
    }
    const previous: FqBookRoleProfile | null = FqVoiceBookRoleStore.byBookId(bookId);
    let mergedRoles: FqBookRoleCandidate[] = fqMergeCandidates(candidates);
    const keepManual: boolean = previous !== null && previous.editedByUser;
    if (keepManual && previous !== null) {
      mergedRoles = fqKeepManualEdits(mergedRoles, previous.roles);
    }
    const profile: FqBookRoleProfile = new FqBookRoleProfile(bookId, bookTitle, model,
      Date.now(), signature, mergedRoles.length > 0 ? 'ready' : 'empty', mergedRoles);
    profile.sourceKind = sourceKind;
    profile.editedByUser = keepManual;
    FqVoiceBookRoleStore.put(profile);
    hilog.info(0x0001, TAG, 'scan done model=%{public}s candidates=%{public}d roles=%{public}d',
      model, candidates.length, mergedRoles.length);
    return profile;
  }

  private static packBatches(samples: FqRoleSample[]): FqRoleSample[][] {
    const batches: FqRoleSample[][] = [];
    let current: FqRoleSample[] = [];
    let size: number = 0;
    for (const sample of samples) {
      const cost: number = sample.text.length;
      if (current.length > 0 && size + cost > LOCAL_BATCH_CHARS) {
        batches.push(current);
        current = [];
        size = 0;
      }
      current.push(sample);
      size += cost;
    }
    if (current.length > 0) {
      batches.push(current);
    }
    return batches;
  }
}
