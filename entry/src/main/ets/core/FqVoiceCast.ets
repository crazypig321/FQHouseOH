/**
 * 分角色朗读：角色方案（cast）模型 + 仓库 + 说话人标注器 + AI 识别器。
 *
 * - 方案（FqVoiceCast）：旁白引擎 + 角色绑定列表（角色名 → httpTTS 引擎 id）
 *   + 未指定角色随机音色池（未归属对白随机分配池内引擎，性别标签就近匹配），
 *   角色引擎复用引擎池（FqTtsEngineStore），不复制引擎配置；
 * - 全局设置 FqAppSettingsStore.ttsCastId 选中一个方案（空 = 关闭，零侵入现状）；
 * - 标注器（FqVoiceAnnotator）：
 *   L1 规则引擎离线免费——引号段级标注（引号内归角色、引导语/叙述恒旁白）：
 *   性别代词追踪（角色 gender）+ 名字动词锚点 + 复数主语拦截 + 跨段归属
 *   （前置延续/后置块/紧邻轮替/未闭合引号跨段续读），
 *   产出同角色连续字符区间 FqSpeakerRun（roleId 空 = 旁白）；
 *   L2 AI 增强（FqVoiceAiAnalyzer）——用户自配 OpenAI 兼容接口逐段识别说话人，
 *   temperature 0、严格 JSON 输出，失败重试一次后回退 L1；
 * - 说话人区间与现有 offset 进度系统同构：片段切分按区间收上界（findPieceEnd），
 *   片段合成按区间查方案引擎（FqAudioSession），角色引擎失效回落旁白引擎；
 * - 数据版本走 fqStoreBus.voiceCastVersion（跨页实时刷新）；
 * - 备份恢复走 mergeCasts（按 id 合并，备份覆盖同 id），见 FqLibraryBackup。
 */

import preferences from '@ohos.data.preferences';
import http from '@ohos.net.http';
import { common } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { fqAsArray, fqAsRecord, fqStr } from './FqJson';
import { fqStoreBus } from './FqStoreBus';
import { FqHttpTtsEngine, fqTtsVoiceGenderClamp, fqTtsVoiceAgeClamp,
  fqTtsVoiceTagsClamp, fqTtsVoiceGenderLabel, fqTtsVoiceAgeLabel } from './FqHttpTts';
import { FqTtsEngineStore } from './FqTtsEngineStore';
import { FqLlmModel, FQ_LLM_MODEL_QWEN3_4B } from './FqLlmModel';
import { createSession, submit, reset, destroySession, FqLlmResult } from 'libfqllm_napi.so';

const TAG: string = 'FqVoiceCast';

const FQ_VOICE_CAST_STORE_NAME: string = 'fq_voice_casts';
const FQ_VOICE_CAST_KEY_DOC: string = 'doc_v1';
const FQ_VOICE_CAST_KEY_AI: string = 'ai_config_v1';
/** 本书 → 方案绑定（每书一套；独立于角色画像，清画像/画像失效不丢绑定）。 */
const FQ_VOICE_CAST_KEY_BINDINGS: string = 'book_bindings_v1';
/** 绑定条目数上限（LRU，超出丢最早）。 */
const FQ_VOICE_BINDING_MAX: number = 600;
const FQ_VOICE_BINDING_BOOK_MAX: number = 256;

/** 本书 → 分角色朗读方案绑定（bookId 唯一，bookTitle 仅展示）。 */
export class FqVoiceBookCastBinding {
  bookId: string;
  castId: string;
  bookTitle: string;

  constructor(bookId: string, castId: string, bookTitle: string = '') {
    this.bookId = bookId;
    this.castId = castId;
    this.bookTitle = bookTitle;
  }

  toRecord(): Record<string, Object> {
    const rec: Record<string, Object> = {};
    rec['bookId'] = this.bookId;
    rec['castId'] = this.castId;
    rec['bookTitle'] = this.bookTitle;
    return rec;
  }

  static fromRecord(rec: Record<string, Object>): FqVoiceBookCastBinding | null {
    const bookId: string = fqStr(rec, 'bookId').trim().substring(0, FQ_VOICE_BINDING_BOOK_MAX);
    const castId: string = fqStr(rec, 'castId').trim().substring(0, FQ_VOICE_ID_MAX);
    if (bookId.length === 0 || castId.length === 0) {
      return null;
    }
    return new FqVoiceBookCastBinding(bookId, castId,
      fqStr(rec, 'bookTitle').substring(0, FQ_VOICE_NAME_MAX));
  }
}
/** 方案数量上限。 */
export const FQ_VOICE_CAST_MAX: number = 20;
/** 单方案角色数量上限。 */
export const FQ_VOICE_ROLE_MAX: number = 12;
/** 单方案随机音色池条数上限。 */
export const FQ_VOICE_POOL_MAX: number = 16;
/** 方案/角色名称长度上限。 */
export const FQ_VOICE_NAME_MAX: number = 32;
/** id 长度上限。 */
export const FQ_VOICE_ID_MAX: number = 256;
/** AI 配置接口地址长度上限。 */
export const FQ_VOICE_AI_URL_MAX: number = 2048;
/** AI 配置密钥长度上限。 */
export const FQ_VOICE_AI_KEY_MAX: number = 512;
/** AI 配置模型名长度上限。 */
export const FQ_VOICE_AI_MODEL_MAX: number = 128;
/** AI 识别方式：auto = 在线优先（未配置走端侧）/ llm = 端侧优先 / cloud = 仅在线 / off = 关闭。 */
export const FQ_VOICE_AI_MODES: string[] = ['auto', 'llm', 'cloud', 'off'];

/** 情绪词归一（中英文/近义词 → 规范枚举：neutral/angry/sad/happy/surprised/fear/whisper；未知 ''）。 */
export function fqNormalizeEmotion(raw: string): string {
  const t: string = raw.trim().toLowerCase();
  if (t.length === 0) {
    return '';
  }
  if (t.indexOf('angry') >= 0 || t.indexOf('怒') >= 0 || t.indexOf('生气') >= 0) {
    return 'angry';
  }
  if (t.indexOf('sad') >= 0 || t.indexOf('悲伤') >= 0 || t.indexOf('难过') >= 0
    || t.indexOf('伤心') >= 0) {
    return 'sad';
  }
  if (t.indexOf('happy') >= 0 || t.indexOf('cheer') >= 0 || t.indexOf('joy') >= 0
    || t.indexOf('开心') >= 0 || t.indexOf('高兴') >= 0 || t.indexOf('愉快') >= 0) {
    return 'happy';
  }
  if (t.indexOf('surpris') >= 0 || t.indexOf('惊讶') >= 0 || t.indexOf('吃惊') >= 0) {
    return 'surprised';
  }
  if (t.indexOf('fear') >= 0 || t.indexOf('terrif') >= 0 || t.indexOf('scared') >= 0
    || t.indexOf('恐惧') >= 0 || t.indexOf('害怕') >= 0) {
    return 'fear';
  }
  if (t.indexOf('whisper') >= 0 || t.indexOf('低语') >= 0 || t.indexOf('轻声') >= 0) {
    return 'whisper';
  }
  if (t.indexOf('neutral') >= 0 || t.indexOf('平静') >= 0 || t.indexOf('中立') >= 0) {
    return 'neutral';
  }
  return '';
}
/** 本机/局域网模型服务 host 判定（IPv4 / 裸 IPv6 / localhost；域名视为云端接口）。 */
const FQ_VOICE_AI_LOCAL_HOST_RE: RegExp = /^(?:\d{1,3}(?:\.\d{1,3}){3}|[0-9a-fA-F:]+|localhost)$/;
/** AI 识别提示词内单段落截断长度（控制 token 消耗）。 */
const FQ_VOICE_AI_PARAGRAPH_MAX: number = 160;
/** AI 识别单批段落数上限（超长章分批请求）。 */
const FQ_VOICE_AI_BATCH_MAX: number = 120;

/** 分角色朗读的单个角色绑定（角色名 → 朗读引擎）。 */
export class FqVoiceRole {
  readonly id: string;
  /** 角色名（说话人匹配用，方案内唯一）。 */
  name: string;
  /** 绑定的 httpTTS 引擎 id（空 = 跟随旁白引擎）。 */
  engineId: string;
  /** 角色性别（'male'/'female'，空 = 未设置；用于「他/她」代词归属）。 */
  gender: string;
  /** 手工绑定过音色（用户主动切换引擎）：自动分配只填空位，永不覆盖 manual 角色。 */
  manual: boolean;
  /** 角色年龄段（'child'/'young'/'middle'/'elder'，空 = 未设置；音色匹配用）。 */
  age: string;
  /** 角色特点标签（AI 识别/规则输出，音色匹配用）。 */
  tags: string[];

  constructor(id: string, name: string, engineId: string, gender: string = '',
    manual: boolean = false, age: string = '', tags: string[] = []) {
    this.id = id;
    this.name = name;
    this.engineId = engineId;
    this.gender = FqVoiceRole.clampGender(gender);
    this.manual = manual;
    this.age = fqTtsVoiceAgeClamp(age);
    this.tags = fqTtsVoiceTagsClamp(tags);
  }

  /** 性别白名单（male/female），其余一律归为未设置。 */
  static clampGender(raw: string): string {
    const trimmed: string = raw.trim();
    return trimmed === 'male' || trimmed === 'female' ? trimmed : '';
  }

  /** 年龄段白名单（child/young/middle/elder），其余一律归为未设置。 */
  static clampAge(raw: string): string {
    return fqTtsVoiceAgeClamp(raw);
  }

  /** 特点标签钳制。 */
  static clampTags(raw: string[]): string[] {
    return fqTtsVoiceTagsClamp(raw);
  }

  toRecord(): Record<string, Object> {
    const tagRecords: Object[] = [];
    for (const tag of this.tags) {
      tagRecords.push(tag);
    }
    const record: Record<string, Object> = {
      'id': this.id,
      'name': this.name,
      'engineId': this.engineId,
      'gender': this.gender,
      'manual': this.manual,
      'age': this.age,
      'tags': tagRecords,
    };
    return record;
  }

  static fromRecord(rec: Record<string, Object>): FqVoiceRole | null {
    const id: string = fqStr(rec, 'id').trim();
    const name: string = fqStr(rec, 'name').trim();
    if (id.length === 0 || name.length === 0) {
      return null;
    }
    const tagsInput: string[] = [];
    const tagsRaw: Object[] | null = fqAsArray(rec['tags']);
    if (tagsRaw !== null) {
      for (const tagItem of tagsRaw) {
        if (typeof tagItem === 'string') {
          tagsInput.push(tagItem);
        }
      }
    }
    return new FqVoiceRole(id, name.substring(0, FQ_VOICE_NAME_MAX),
      fqStr(rec, 'engineId').substring(0, FQ_VOICE_ID_MAX), fqStr(rec, 'gender'),
      rec['manual'] === true, fqStr(rec, 'age'), tagsInput);
  }
}

/** 未指定角色随机音色池条目（引擎 + 性别标签，就近匹配「他说/她说」性别提示）。 */
export class FqVoicePoolItem {
  readonly engineId: string;
  /** 性别标签（'male'/'female'，空 = 不限）。 */
  gender: string;
  /** 已被某个方案角色占用（自动分配音色时指定）：占用后不再参与未指定角色的随机池。 */
  reservedBy: string;

  constructor(engineId: string, gender: string = '', reservedBy: string = '') {
    this.engineId = engineId;
    this.gender = FqVoiceRole.clampGender(gender);
    this.reservedBy = reservedBy.trim();
  }

  toRecord(): Record<string, Object> {
    const record: Record<string, Object> = {
      'engineId': this.engineId,
      'gender': this.gender,
      'reservedBy': this.reservedBy,
    };
    return record;
  }

  static fromRecord(rec: Record<string, Object>): FqVoicePoolItem | null {
    const engineId: string = fqStr(rec, 'engineId').trim();
    if (engineId.length === 0) {
      return null;
    }
    return new FqVoicePoolItem(engineId.substring(0, FQ_VOICE_ID_MAX), fqStr(rec, 'gender'),
      fqStr(rec, 'reservedBy').substring(0, FQ_VOICE_ID_MAX));
  }
}

/** 分角色朗读方案：旁白引擎 + 角色绑定列表 + 随机音色池。 */
export class FqVoiceCast {
  readonly id: string;
  name: string;
  /** 旁白引擎 id（空 = 跟随全局朗读引擎）。 */
  narratorEngineId: string;
  roles: FqVoiceRole[];
  /** 未指定角色随机音色池（未归属对白随机分配池内引擎，空 = 关闭）。 */
  pool: FqVoicePoolItem[];

  constructor(id: string, name: string, narratorEngineId: string, roles: FqVoiceRole[],
    pool: FqVoicePoolItem[] = []) {
    this.id = id;
    this.name = name;
    this.narratorEngineId = narratorEngineId;
    this.roles = roles;
    this.pool = pool;
  }

  findRole(roleId: string): FqVoiceRole | null {
    for (const role of this.roles) {
      if (role.id === roleId) {
        return role;
      }
    }
    return null;
  }

  toRecord(): Record<string, Object> {
    const roleRecords: Object[] = [];
    for (const role of this.roles) {
      roleRecords.push(role.toRecord());
    }
    const poolRecords: Object[] = [];
    for (const item of this.pool) {
      poolRecords.push(item.toRecord());
    }
    const record: Record<string, Object> = {
      'id': this.id,
      'name': this.name,
      'narratorEngineId': this.narratorEngineId,
      'roles': roleRecords,
      'pool': poolRecords,
    };
    return record;
  }

  static fromRecord(rec: Record<string, Object>): FqVoiceCast | null {
    const id: string = fqStr(rec, 'id').trim();
    if (id.length === 0) {
      return null;
    }
    let name: string = fqStr(rec, 'name').trim();
    if (name.length === 0) {
      name = '未命名方案';
    }
    const roles: FqVoiceRole[] = [];
    const rolesRaw: Object[] | null = fqAsArray(rec['roles']);
    if (rolesRaw !== null) {
      const seen: Set<string> = new Set<string>();
      for (const roleItem of rolesRaw) {
        if (roles.length >= FQ_VOICE_ROLE_MAX) {
          break;
        }
        const roleRec: Record<string, Object> | null = fqAsRecord(roleItem);
        if (roleRec === null) {
          continue;
        }
        const role: FqVoiceRole | null = FqVoiceRole.fromRecord(roleRec);
        if (role === null || seen.has(role.id)) {
          continue;
        }
        seen.add(role.id);
        roles.push(role);
      }
    }
    const pool: FqVoicePoolItem[] = [];
    const poolRaw: Object[] | null = fqAsArray(rec['pool']);
    if (poolRaw !== null) {
      const seenEngine: Set<string> = new Set<string>();
      for (const poolItem of poolRaw) {
        if (pool.length >= FQ_VOICE_POOL_MAX) {
          break;
        }
        const poolRec: Record<string, Object> | null = fqAsRecord(poolItem);
        if (poolRec === null) {
          continue;
        }
        const item: FqVoicePoolItem | null = FqVoicePoolItem.fromRecord(poolRec);
        if (item === null || seenEngine.has(item.engineId)) {
          continue;
        }
        seenEngine.add(item.engineId);
        pool.push(item);
      }
    }
    return new FqVoiceCast(id, name.substring(0, FQ_VOICE_NAME_MAX),
      fqStr(rec, 'narratorEngineId').substring(0, FQ_VOICE_ID_MAX), roles, pool);
  }
}

/**
 * 有效随机音色池：方案显式配置的音色池条目 + 已启用且已在 TTS 引擎页配置男/女声的引擎。
 * 池条目优先（保留池内性别覆盖与占用标记），引擎 id 去重；引擎配置了音色性别后
 * 无需再手动勾选加入音色池即可参与自动分配与未指定角色随机音色。
 */
export function fqEffectiveVoicePool(cast: FqVoiceCast): FqVoicePoolItem[] {
  const out: FqVoicePoolItem[] = [];
  const seen: Set<string> = new Set<string>();
  for (const item of cast.pool) {
    out.push(item);
    seen.add(item.engineId);
  }
  for (const engine of FqTtsEngineStore.all()) {
    if (!engine.enabled || seen.has(engine.id)) {
      continue;
    }
    if (engine.voiceGender.length === 0 && engine.voiceAge.length === 0
      && engine.voiceTags.length === 0) {
      continue;
    }
    out.push(new FqVoicePoolItem(engine.id, engine.voiceGender, ''));
    seen.add(engine.id);
  }
  return out;
}

/** 池条目有效性别：池内显式标签优先，否则回退引擎自身配置的音色性别。 */
export function fqVoicePoolGender(item: FqVoicePoolItem): string {
  if (item.gender.length > 0) {
    return item.gender;
  }
  const engine: FqHttpTtsEngine | null = FqTtsEngineStore.byId(item.engineId);
  return engine !== null ? engine.voiceGender : '';
}

/** 池条目有效年龄段（取自引擎配置）。 */
export function fqVoicePoolAge(item: FqVoicePoolItem): string {
  const engine: FqHttpTtsEngine | null = FqTtsEngineStore.byId(item.engineId);
  return engine !== null ? engine.voiceAge : '';
}

/** 池条目有效特点标签（取自引擎配置）。 */
export function fqVoicePoolTags(item: FqVoicePoolItem): string[] {
  const engine: FqHttpTtsEngine | null = FqTtsEngineStore.byId(item.engineId);
  return engine !== null ? engine.voiceTags : [];
}

/** 特点标签命中数（role tags ∩ engine tags，忽略大小写）。 */
export function fqVoiceTagHitCount(roleTags: string[], voiceTags: string[]): number {
  let hits: number = 0;
  for (const tag of fqTtsVoiceTagsClamp(roleTags)) {
    const key: string = tag.toLowerCase();
    for (const voiceTag of voiceTags) {
      if (voiceTag.toLowerCase() === key) {
        hits += 1;
        break;
      }
    }
  }
  return hits;
}

/** 音色与角色属性匹配分：性别 100 / 年龄段 20 / 每个命中标签 5（用于推荐排序）。 */
export function fqVoiceMatchScore(roleGender: string, roleAge: string, roleTags: string[],
  engine: FqHttpTtsEngine): number {
  let score: number = 0;
  if (roleGender.length > 0 && engine.voiceGender === roleGender) {
    score += 100;
  }
  if (roleAge.length > 0 && engine.voiceAge === roleAge) {
    score += 20;
  }
  score += fqVoiceTagHitCount(roleTags, engine.voiceTags) * 5;
  return score;
}

/** AI 年龄段文本归一（老者→elder、少女/青年→young、孩童→child、中年→middle）。 */
export function fqNormalizeAgeHint(raw: string): string {
  const t: string = raw.trim().toLowerCase();
  if (t.length === 0) {
    return '';
  }
  if (t.indexOf('child') >= 0 || t.indexOf('童') >= 0 || t.indexOf('孩') >= 0) {
    return 'child';
  }
  if (t.indexOf('elder') >= 0 || t.indexOf('老') >= 0 || t.indexOf('翁') >= 0
    || t.indexOf('叟') >= 0 || t.indexOf('妪') >= 0 || t.indexOf('媪') >= 0) {
    return 'elder';
  }
  if (t.indexOf('middle') >= 0 || t.indexOf('中年') >= 0 || t.indexOf('壮') >= 0
    || t.indexOf('妇人') >= 0 || t.indexOf('大叔') >= 0) {
    return 'middle';
  }
  if (t.indexOf('young') >= 0 || t.indexOf('少') >= 0 || t.indexOf('青') >= 0
    || t.indexOf('姑娘') >= 0 || t.indexOf('小伙') >= 0) {
    return 'young';
  }
  return fqTtsVoiceAgeClamp(t);
}

/** 随机池/同名池候选音色：性别优先 → 年龄段优先 → 特点标签命中降序（逐级回退）。 */
export function fqVoicePoolCandidates(pool: FqVoicePoolItem[], gender: string, age: string,
  tags: string[]): FqVoicePoolItem[] {
  let tier: FqVoicePoolItem[] = pool;
  if (gender === 'male' || gender === 'female') {
    const matched: FqVoicePoolItem[] = [];
    for (const item of tier) {
      if (fqVoicePoolGender(item) === gender) {
        matched.push(item);
      }
    }
    if (matched.length > 0) {
      tier = matched;
    }
  }
  if (age.length > 0) {
    const aged: FqVoicePoolItem[] = [];
    for (const item of tier) {
      if (fqVoicePoolAge(item) === age) {
        aged.push(item);
      }
    }
    if (aged.length > 0) {
      tier = aged;
    }
  }
  const sorted: FqVoicePoolItem[] = tier.slice();
  sorted.sort((a: FqVoicePoolItem, b: FqVoicePoolItem): number =>
    fqVoiceTagHitCount(tags, fqVoicePoolTags(b)) - fqVoiceTagHitCount(tags, fqVoicePoolTags(a)));
  return sorted;
}

/** 音色参数标签文案（如「女 · 年轻 · 甜美」；全空返回空串）。 */
export function fqVoiceEngineProfileText(engine: FqHttpTtsEngine): string {
  const parts: string[] = [];
  const genderLabel: string = fqTtsVoiceGenderLabel(engine.voiceGender);
  if (genderLabel !== '未标注') {
    parts.push(genderLabel);
  }
  const ageLabel: string = fqTtsVoiceAgeLabel(engine.voiceAge);
  if (ageLabel !== '未标注') {
    parts.push(ageLabel);
  }
  for (const tag of engine.voiceTags) {
    parts.push(tag);
  }
  return parts.join(' · ');
}

/** 引擎是否已被方案某个角色绑定（绑定后不再参与未指定角色随机音色）。 */
export function fqEngineBoundByRole(cast: FqVoiceCast, engineId: string): boolean {
  for (const role of cast.roles) {
    if (role.engineId === engineId) {
      return true;
    }
  }
  return false;
}

/** AI 说话人识别配置（OpenAI 兼容 {baseUrl}/chat/completions + Bearer key + 识别方式档位）。 */
export class FqVoiceAiConfig {
  baseUrl: string;
  apiKey: string;
  model: string;
  /** 识别方式：auto/llm/cloud/off（见 FQ_VOICE_AI_MODES；非法值钳制 auto）。 */
  mode: string;
  /** 情绪朗读（实验，默认关）：识别说话人时同时标注情绪，带情绪风格的引擎按情绪换语气。 */
  emotionEnabled: boolean;
  /** 逐章预识别（默认关）：开章先识别说话人并预识别下一章，仅支持在线 AI，增加 token 消耗。 */
  preAnnotateEnabled: boolean;

  constructor(baseUrl: string = '', apiKey: string = '', model: string = '',
    mode: string = 'auto', emotionEnabled: boolean = false, preAnnotateEnabled: boolean = false) {
    this.baseUrl = baseUrl;
    this.apiKey = apiKey;
    this.model = model;
    this.mode = FqVoiceAiConfig.clampMode(mode);
    this.emotionEnabled = emotionEnabled;
    this.preAnnotateEnabled = preAnnotateEnabled;
  }

  /** 识别方式白名单钳制（非法/缺失一律 auto）。 */
  static clampMode(raw: string): string {
    const trimmed: string = raw.trim();
    return FQ_VOICE_AI_MODES.indexOf(trimmed) >= 0 ? trimmed : 'auto';
  }

  /** 配置完整（接口地址 + 模型均非空；密钥允许为空，兼容免鉴权网关）。 */
  configured(): boolean {
    return this.baseUrl.trim().length > 0 && this.model.trim().length > 0;
  }

  /** 接口地址是否本机/局域网模型服务（host 为 IP、[IPv6] 或 localhost，如 LM Studio/Ollama）。
   *  判定用于 UI：隐藏密钥行、模型改为列表选择。 */
  static isLocalBaseUrl(baseUrl: string): boolean {
    let rest: string = baseUrl.trim();
    const schemeIndex: number = rest.indexOf('://');
    if (schemeIndex >= 0) {
      rest = rest.substring(schemeIndex + 3);
    }
    const slashIndex: number = rest.indexOf('/');
    if (slashIndex >= 0) {
      rest = rest.substring(0, slashIndex);
    }
    let host: string = rest;
    if (host.startsWith('[')) {
      const closeIndex: number = host.indexOf(']');
      host = closeIndex >= 0 ? host.substring(1, closeIndex) : host.substring(1);
    } else {
      const colonIndex: number = host.indexOf(':');
      if (colonIndex >= 0) {
        host = host.substring(0, colonIndex);
      }
    }
    return FQ_VOICE_AI_LOCAL_HOST_RE.test(host);
  }

  toRecord(): Record<string, Object> {
    const record: Record<string, Object> = {
      'baseUrl': this.baseUrl,
      'apiKey': this.apiKey,
      'model': this.model,
      'mode': this.mode,
      'emotionEnabled': this.emotionEnabled,
      'preAnnotateEnabled': this.preAnnotateEnabled,
    };
    return record;
  }

  static fromRecord(rec: Record<string, Object>): FqVoiceAiConfig {
    return new FqVoiceAiConfig(
      fqStr(rec, 'baseUrl').substring(0, FQ_VOICE_AI_URL_MAX),
      fqStr(rec, 'apiKey').substring(0, FQ_VOICE_AI_KEY_MAX),
      fqStr(rec, 'model').substring(0, FQ_VOICE_AI_MODEL_MAX),
      FqVoiceAiConfig.clampMode(fqStr(rec, 'mode')),
      rec['emotionEnabled'] === true,
      rec['preAnnotateEnabled'] === true);
  }
}

/** 说话人区间：同角色（且同情绪）连续字符区间（roleId 空 = 旁白），覆盖整章正文。 */
export class FqSpeakerRun {
  readonly start: number;
  readonly end: number;
  readonly roleId: string;
  /** 情绪（P3，默认空）：neutral/angry/sad/happy/surprised/fear/whisper。 */
  readonly emotion: string;

  constructor(start: number, end: number, roleId: string, emotion: string = '') {
    this.start = start;
    this.end = end;
    this.roleId = roleId;
    this.emotion = emotion;
  }
}

/** 章节段落（标注中间结构：区间 + 不含换行的内容）。 */
class FqVoiceParagraph {
  readonly start: number;
  /** 段落正文终点（不含换行符）。 */
  readonly contentEnd: number;
  /** 段落区间终点（含换行符）。 */
  readonly end: number;
  readonly content: string;

  constructor(start: number, contentEnd: number, end: number, content: string) {
    this.start = start;
    this.contentEnd = contentEnd;
    this.end = end;
    this.content = content;
  }
}

/** 引号段（tokenize 产物：narration 或 quote 区间；quote 段关联引号组下标）。 */
class FqVoiceSegment {
  readonly start: number;
  readonly end: number;
  readonly isQuote: boolean;
  readonly groupIndex: number;

  constructor(start: number, end: number, isQuote: boolean, groupIndex: number) {
    this.start = start;
    this.end = end;
    this.isQuote = isQuote;
    this.groupIndex = groupIndex;
  }
}

/** 引号组：一对开闭引号覆盖的连续区间（未闭合截断到起始段尾）。 */
class FqVoiceGroup {
  /** 引号族（'double' = “”/"，'corner' = 「」『』）。 */
  family: string;
  readonly start: number;
  readonly end: number;
  /** 起始/结束段落下标。 */
  openPara: number;
  closePara: number;
  /** 归属角色 id（空 = 未归属）。 */
  speaker: string;
  /** 复数主语拦截（他们/众人等 → 强制旁白）。 */
  blocked: boolean;
  /** 性别提示（代词引导语 tracker 未命中时记录 male/female，随机池就近匹配）。 */
  genderHint: string;
  /** 端侧 AI 判定为旁白（音效/系统音等；跳过随机池，恒旁白朗读）。 */
  narratorForced: boolean = false;
  /** 端侧 AI 识别但未命中方案角色的说话人称呼（随机池同名一致、按性别匹配）。 */
  llmName: string = '';
  /** 情绪（P3）：neutral/angry/sad/happy/surprised/fear/whisper（空 = 未判/中立）。 */
  emotion: string = '';
  /** AI 识别出的年龄段提示（child/young/middle/elder，空 = 未判；随机池匹配用）。 */
  ageHint: string = '';
  /** AI 识别出的特点标签提示（随机池匹配用）。 */
  tagsHint: string[] = [];

  /** 随机池准入：所在段以本章对白引号开头、或同段引导语（冒号/逗号收尾 +
   *  说话动词）标记；非对白段强调性引号（如 他要的“东西”）不进池恒旁白。 */
  poolEligible: boolean = false;

  constructor(family: string, start: number, end: number, openPara: number,
    closePara: number, speaker: string, blocked: boolean, genderHint: string = '') {
    this.family = family;
    this.start = start;
    this.end = end;
    this.openPara = openPara;
    this.closePara = closePara;
    this.speaker = speaker;
    this.blocked = blocked;
    this.genderHint = genderHint;
  }
}

/** tokenize 扫描态：未闭合的开引号。 */
class FqVoiceOpenQuote {
  readonly family: string;
  readonly start: number;
  readonly openPara: number;

  constructor(family: string, start: number, openPara: number) {
    this.family = family;
    this.start = start;
    this.openPara = openPara;
  }
}

/** 段落内角色提及（性别代词追踪用，按出现位置排序）。 */
class FqVoiceMention {
  readonly idx: number;
  readonly gender: string;
  readonly id: string;

  constructor(idx: number, gender: string, id: string) {
    this.idx = idx;
    this.gender = gender;
    this.id = id;
  }
}

/** segmentSpeaker 解析结果（speaker：角色 id / PLURAL / 空；hint：代词性别提示）。 */
class FqVoiceSpeakerResult {
  readonly speaker: string;
  readonly hint: string;

  constructor(speaker: string, hint: string) {
    this.speaker = speaker;
    this.hint = hint;
  }
}

/** tokenize 结果：引号段列表 + 引号组列表。 */
class FqVoiceTokenized {
  readonly segments: FqVoiceSegment[];
  readonly groups: FqVoiceGroup[];

  constructor(segments: FqVoiceSegment[], groups: FqVoiceGroup[]) {
    this.segments = segments;
    this.groups = groups;
  }
}

/** 说话人锚点匹配结果（rank 越小优先级越高；index 为名字出现位置，未命中 -1）。 */
interface FqSpeakerMatchInfo {
  rank: number;
  index: number;
}

/** 心想类动词：段首代词 + 这些动词不是说话，回落名字锚点。 */
const THINK_VERBS: string = '心想|暗想|心道|暗道|寻思|思忖|暗忖|琢磨|盘算|回忆|想起|心念|忆起';
/** 说话人主语判定规则（在线/端侧识别与角色抽取 prompt 共用；表述与远程 AI 识别规则指南一致）。 */
export const FQ_SPEAKER_SUBJECT_RULES: string =
  '说话人判定（说话人=说话动词的主语，不是离引号最近的名字）：'
  + '1) 引号后动作/神态描写的主语才是说话人（如“王夫人指着林安骂道”说话人是王夫人）；'
  + '2) 「A对/向/朝/冲B道」A是说话人、B是听者；'
  + '3) 「B被A…道」施动者A是说话人；'
  + '4) 「他说道/她问道/又道」无名词主语时沿用上一个说话人（按性别线索对号）；'
  + '5) 引号前后既无主语也无说话动词、无法归属时判旁白。';

/** 复数主语标记（他们/众人等 → 拦截归属；末项泛化「X们」，如「弟子们齐声应道」）。 */
const PLURAL_MARKERS: string =
  '他们|她们|它们|两人|众人|大伙|大家|几人|齐声|异口同声|七嘴八舌|咱们|你们|一群'
  + '|[^\\n。！？；，、："“”「」『』]{1,4}们';
/** 性别泛称·女（段首 + 说话动词/段尾冒号 → 女性提示，如「女子说道：」「少女开口道」）。
 *  含古代/宫廷称呼（太子妃/娘娘/嬷嬷/老鸨等）与亲属称呼；太子妃/王妃/老板娘
 *  必须在本表（女表先于男表匹配，防被男表太子/王爷/老板前缀误染）。 */
const FEMALE_NOUNS: string =
  '女孩儿|女孩|小姑娘|小女孩|大小姐|姑娘家|大姑娘|姑娘|小姐|千金|少奶奶|老太太|'
  + '女子|女人|少女|少妇|妇人|妇女|农妇|老妇|老妪|老媪|女童|女娃|女官|女帝|女仆|'
  + '女侠|女士|丫鬟|小丫鬟|婢女|侍女|宫女|保姆|妈妈|母亲|老妈|老母|奶妈|奶娘|乳母|'
  + '女儿|孙女|外孙女|侄女|姐姐|大姐|表姐|堂姐|妹妹|小妹|表妹|堂妹|嫂子|大嫂|儿媳|媳妇|弟妹|婶婶|'
  + '大婶|婶子|婶母|阿姨|大娘|大妈|婆婆|老婆婆|阿婆|婆子|婆娘|老妈子|老婆子|老婆|'
  + '丈母娘|岳母|继母|后妈|后娘|干娘|夫人|太太|姨太太|奶奶|姑奶奶|姥姥|外婆|姑姑|'
  + '姑妈|姑母|姨妈|姨母|姨娘|舅妈|舅母|伯母|亲家母|师娘|师姐|师妹|道姑|尼姑|师太|'
  + '仙姑|仙子|圣女|媒婆|稳婆|产婆|老鸨|鸨母|花魁|舞姬|歌姬|侍妾|小妾|寡妇|嬷嬷|皇后|'
  + '王妃|太子妃|娘娘|公主|郡主|太后|太妃|国母|贵妃|妃子|嫔妃|主母|老板娘|护士|'
  + '空姐';
/** 性别泛称·男（段首 + 说话动词/段尾冒号 → 男性提示，如「老者叹道：」「大汉喝道」）。
 *  含古代/宫廷/江湖称呼（陛下/驸马/公公/方丈/少侠等）；前缀长的在前
 *  （老丈人|老丈、老爷子|老爷、老伯伯|老伯）。 */
const MALE_NOUNS: string =
  '男孩儿|男孩|男人家|男人|男子|男童|男娃|少年|青年|汉子|大汉|壮汉|老者|老汉|'
  + '老头子|老头儿|老头|老爷子|老爷|老翁|老叟|老仆|老丈人|老丈|老伯伯|老伯|伯伯|'
  + '大叔|大伯|叔叔|叔父|舅舅|舅父|姑父|姨父|姐夫|妹夫|姑爷|女婿|大哥|老哥|哥哥|'
  + '兄长|兄弟|老弟|弟弟|表哥|表弟|堂哥|堂弟|爷爷|父亲|老爸|爸爸|爹爹|爹|儿子|'
  + '孙子|外孙|侄子|小少爷|少爷|公子|相公|官人|郎君|世子|驸马|皇帝|皇上|陛下|'
  + '天子|圣上|君王|大王|王爷|侯爷|皇叔|国舅|太子|太监|公公|大人|书生|秀才|'
  + '掌柜|掌门|伙计|老板|东家|少东家|店家|店小二|小二|管家|总管|大夫|郎中|先生|'
  + '男士|道士|老道|道长|道人|道童|和尚|老和尚|小和尚|高僧|僧人|沙弥|方丈|住持|'
  + '长老|大师|法师|国师|天师|师父|师傅|师伯|师祖|师兄|师弟|少侠|大侠|侠客|'
  + '剑客|刀客|好汉|壮士|教头|寨主|头领|族长|县令|知县|知府|太守|刺史|尚书|'
  + '丞相|宰相|士兵|老兵|士卒|兵卒|亲兵|卫兵|将军|侍卫|军爷|官爷|捕快|捕头|'
  + '衙役|差役|镖师|车夫|轿夫|船夫|马夫|挑夫|脚夫|樵夫|更夫|屠夫|屠户|猎户|'
  + '猎人|渔夫|渔翁|小厮|书童|小子';
/** 单字说话动词（道/说/问）前的假动词二字词：命中则跳过该锚点
 *  （「林枫知道，」「林枫翻着小说」不作说话锚点）。 */
const FALSE_VERB_PAIRS: string[] = ['知道', '味道', '大道', '通道', '古道', '绕道',
  '河道', '渠道', '门道', '地道', '一道', '难道', '剑道', '武道', '医道', '茶道',
  '小说', '传说', '学说', '演说', '学问', '访问'];
/** 未闭合引号跨段续读的换行数上限。 */
const MAX_SPAN_PARAGRAPHS: number = 8;
/** 复数归属哨兵（拦截标记，非角色 id）。 */
const PLURAL: string = '__PLURAL__';
/** 随机音色池运行时标记前缀（run.roleId = 前缀 + 引擎 id；角色 id 不以 @ 开头）。 */
export const FQ_VOICE_POOL_PREFIX: string = '@pool:';
/** 全部对白引号字符。 */
const ALL_QUOTE_CHARS: string = '"“”「」『』';

/** 分角色方案仓库（preferences 单 JSON 文档 + AI 配置独立 key）。 */
export class FqVoiceCastStore {
  private static pref: preferences.Preferences | null = null;
  private static casts: FqVoiceCast[] = [];
  private static aiConfig: FqVoiceAiConfig = new FqVoiceAiConfig();
  private static bindings: FqVoiceBookCastBinding[] = [];
  private static idSerial: number = 0;

  public static init(context: common.Context): void {
    if (FqVoiceCastStore.pref !== null) {
      return;
    }
    try {
      FqVoiceCastStore.pref =
        preferences.getPreferencesSync(context, { name: FQ_VOICE_CAST_STORE_NAME });
    } catch (error) {
      FqVoiceCastStore.pref = null;
      return;
    }
    FqVoiceCastStore.loadDoc();
    FqVoiceCastStore.loadAi();
    FqVoiceCastStore.loadBindings();
  }

  private static loadBindings(): void {
    const pref: preferences.Preferences | null = FqVoiceCastStore.pref;
    if (pref === null) {
      return;
    }
    const list: FqVoiceBookCastBinding[] = [];
    try {
      const raw: preferences.ValueType = pref.getSync(FQ_VOICE_CAST_KEY_BINDINGS, '');
      if (typeof raw === 'string' && raw.length > 0) {
        const parsed: Object | null = JSON.parse(raw);
        const arr: Object[] | null = fqAsArray(parsed);
        if (arr !== null) {
          const seen: Set<string> = new Set<string>();
          for (const item of arr) {
            const rec: Record<string, Object> | null = fqAsRecord(item);
            if (rec === null) {
              continue;
            }
            const binding: FqVoiceBookCastBinding | null = FqVoiceBookCastBinding.fromRecord(rec);
            // 方案已删的绑定直接丢弃（清理历史残留）
            if (binding === null || seen.has(binding.bookId)
              || FqVoiceCastStore.byId(binding.castId) === null) {
              continue;
            }
            seen.add(binding.bookId);
            list.push(binding);
          }
        }
      }
    } catch (error) {
      // 损坏文档按无绑定处理
    }
    FqVoiceCastStore.bindings = list;
  }

  private static persistBindings(): void {
    const pref: preferences.Preferences | null = FqVoiceCastStore.pref;
    if (pref === null) {
      return;
    }
    const list: Object[] = [];
    for (const binding of FqVoiceCastStore.bindings) {
      list.push(binding.toRecord());
    }
    try {
      pref.putSync(FQ_VOICE_CAST_KEY_BINDINGS, JSON.stringify(list));
      pref.flush().catch((_error: BusinessError): void => {
        // 落盘失败不阻断
      });
    } catch (error) {
      // 忽略写入失败
    }
  }

  /** 本书绑定的方案 id（无绑定/方案已删返回空串）。 */
  public static getBookCastId(bookId: string): string {
    const key: string = bookId.trim();
    if (key.length === 0) {
      return '';
    }
    for (const binding of FqVoiceCastStore.bindings) {
      if (binding.bookId === key) {
        return FqVoiceCastStore.byId(binding.castId) !== null ? binding.castId : '';
      }
    }
    return '';
  }

  public static getBookBinding(bookId: string): FqVoiceBookCastBinding | null {
    const key: string = bookId.trim();
    for (const binding of FqVoiceCastStore.bindings) {
      if (binding.bookId === key) {
        return binding;
      }
    }
    return null;
  }

  /** 绑定本书的方案（同书覆盖；方案不存在忽略）。 */
  public static bindBook(bookId: string, castId: string, bookTitle: string = ''): void {
    const key: string = bookId.trim();
    if (key.length === 0 || FqVoiceCastStore.byId(castId) === null) {
      return;
    }
    const next: FqVoiceBookCastBinding[] = [];
    let replaced: boolean = false;
    for (const binding of FqVoiceCastStore.bindings) {
      if (binding.bookId === key) {
        next.push(new FqVoiceBookCastBinding(key, castId,
          bookTitle.substring(0, FQ_VOICE_NAME_MAX)));
        replaced = true;
      } else {
        next.push(binding);
      }
    }
    if (!replaced) {
      next.push(new FqVoiceBookCastBinding(key, castId,
        bookTitle.substring(0, FQ_VOICE_NAME_MAX)));
      while (next.length > FQ_VOICE_BINDING_MAX) {
        next.shift();
      }
    }
    FqVoiceCastStore.bindings = next;
    FqVoiceCastStore.persistBindings();
    fqStoreBus.voiceCastVersion++;
  }

  /** 解除本书绑定（关闭分角色朗读时）。 */
  public static unbindBook(bookId: string): void {
    const key: string = bookId.trim();
    const next: FqVoiceBookCastBinding[] = [];
    let removed: boolean = false;
    for (const binding of FqVoiceCastStore.bindings) {
      if (binding.bookId === key) {
        removed = true;
      } else {
        next.push(binding);
      }
    }
    if (!removed) {
      return;
    }
    FqVoiceCastStore.bindings = next;
    FqVoiceCastStore.persistBindings();
    fqStoreBus.voiceCastVersion++;
  }

  /** 方案被多少本书使用（展示用：书名列表）。 */
  public static booksOfCast(castId: string): string[] {
    const titles: string[] = [];
    for (const binding of FqVoiceCastStore.bindings) {
      if (binding.castId === castId) {
        titles.push(binding.bookTitle.length > 0 ? binding.bookTitle : binding.bookId);
      }
    }
    return titles;
  }

  /** 全部绑定（备份采集用）。 */
  public static allBindings(): FqVoiceBookCastBinding[] {
    return FqVoiceCastStore.bindings.slice();
  }

  /** 备份恢复：按 bookId 覆盖（目标方案不存在跳过）。 */
  public static mergeBindings(list: FqVoiceBookCastBinding[]): void {
    let changed: boolean = false;
    for (const binding of list) {
      if (FqVoiceCastStore.byId(binding.castId) === null) {
        continue;
      }
      const next: FqVoiceBookCastBinding[] = [];
      let replaced: boolean = false;
      for (const item of FqVoiceCastStore.bindings) {
        if (item.bookId === binding.bookId) {
          next.push(new FqVoiceBookCastBinding(binding.bookId, binding.castId,
            binding.bookTitle));
          replaced = true;
        } else {
          next.push(item);
        }
      }
      if (!replaced) {
        next.push(binding);
      }
      while (next.length > FQ_VOICE_BINDING_MAX) {
        next.shift();
      }
      FqVoiceCastStore.bindings = next;
      changed = true;
    }
    if (changed) {
      FqVoiceCastStore.persistBindings();
      fqStoreBus.voiceCastVersion++;
    }
  }

  private static loadDoc(): void {
    const pref: preferences.Preferences | null = FqVoiceCastStore.pref;
    if (pref === null) {
      return;
    }
    let text: string = '';
    try {
      const raw: preferences.ValueType = pref.getSync(FQ_VOICE_CAST_KEY_DOC, '');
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
      const list: Object[] | null = fqAsArray(parsed);
      if (list === null) {
        return;
      }
      const seen: Set<string> = new Set<string>();
      for (const item of list) {
        if (FqVoiceCastStore.casts.length >= FQ_VOICE_CAST_MAX) {
          break;
        }
        const rec: Record<string, Object> | null = fqAsRecord(item);
        if (rec === null) {
          continue;
        }
        const cast: FqVoiceCast | null = FqVoiceCast.fromRecord(rec);
        if (cast === null || seen.has(cast.id)) {
          continue;
        }
        seen.add(cast.id);
        FqVoiceCastStore.casts.push(cast);
      }
    } catch (error) {
      // 损坏文档按无方案处理
    }
  }

  private static loadAi(): void {
    const pref: preferences.Preferences | null = FqVoiceCastStore.pref;
    if (pref === null) {
      return;
    }
    try {
      const raw: preferences.ValueType = pref.getSync(FQ_VOICE_CAST_KEY_AI, '');
      if (typeof raw !== 'string' || raw.length === 0) {
        return;
      }
      const parsed: Object | null = JSON.parse(raw);
      const rec: Record<string, Object> | null = fqAsRecord(parsed);
      if (rec !== null) {
        FqVoiceCastStore.aiConfig = FqVoiceAiConfig.fromRecord(rec);
      }
    } catch (error) {
      // 损坏配置忽略
    }
  }

  /** 全部方案（创建序）。 */
  public static all(): FqVoiceCast[] {
    return FqVoiceCastStore.casts;
  }

  public static byId(id: string): FqVoiceCast | null {
    for (const cast of FqVoiceCastStore.casts) {
      if (cast.id === id) {
        return cast;
      }
    }
    return null;
  }

  /** 生成新 id（时间戳 + 序号，跨重启唯一）。 */
  public static newId(prefix: string): string {
    FqVoiceCastStore.idSerial += 1;
    return `${prefix}_${Date.now().toString(36)}${FqVoiceCastStore.idSerial}`;
  }

  /** 新增/替换方案（同 id 覆盖保位）；超数量上限返回 false。 */
  public static put(cast: FqVoiceCast): boolean {
    let replaced: boolean = false;
    const next: FqVoiceCast[] = [];
    for (const item of FqVoiceCastStore.casts) {
      if (item.id === cast.id) {
        next.push(cast);
        replaced = true;
      } else {
        next.push(item);
      }
    }
    if (!replaced) {
      if (FqVoiceCastStore.casts.length >= FQ_VOICE_CAST_MAX) {
        return false;
      }
      next.push(cast);
    }
    FqVoiceCastStore.casts = next;
    FqVoiceCastStore.persist();
    fqStoreBus.voiceCastVersion++;
    return true;
  }

  /** 删除方案；返回是否删除（当前选中方案的回退由调用方处理）。 */
  public static remove(id: string): boolean {
    const next: FqVoiceCast[] = [];
    let removed: boolean = false;
    for (const cast of FqVoiceCastStore.casts) {
      if (cast.id === id) {
        removed = true;
      } else {
        next.push(cast);
      }
    }
    if (!removed) {
      return false;
    }
    FqVoiceCastStore.casts = next;
    // 删方案同时清掉指向它的本书绑定（避免残留失效绑定）
    const keptBindings: FqVoiceBookCastBinding[] = [];
    let bindingsChanged: boolean = false;
    for (const binding of FqVoiceCastStore.bindings) {
      if (binding.castId === id) {
        bindingsChanged = true;
      } else {
        keptBindings.push(binding);
      }
    }
    if (bindingsChanged) {
      FqVoiceCastStore.bindings = keptBindings;
      FqVoiceCastStore.persistBindings();
    }
    FqVoiceCastStore.persist();
    fqStoreBus.voiceCastVersion++;
    return true;
  }

  /** 备份恢复：按 id 合并（备份覆盖同 id，新方案追加）；返回合并写入数。 */
  public static mergeCasts(casts: FqVoiceCast[]): number {
    let changed: number = 0;
    for (const cast of casts) {
      const next: FqVoiceCast[] = [];
      let replaced: boolean = false;
      for (const item of FqVoiceCastStore.casts) {
        if (item.id === cast.id) {
          next.push(cast);
          replaced = true;
        } else {
          next.push(item);
        }
      }
      if (!replaced && FqVoiceCastStore.casts.length < FQ_VOICE_CAST_MAX) {
        next.push(cast);
      }
      if (replaced || next.length !== FqVoiceCastStore.casts.length) {
        FqVoiceCastStore.casts = next;
        changed++;
      }
    }
    if (changed > 0) {
      FqVoiceCastStore.persist();
      fqStoreBus.voiceCastVersion++;
    }
    return changed;
  }

  /** AI 说话人识别配置（全局共享）。 */
  public static getAiConfig(): FqVoiceAiConfig {
    return FqVoiceCastStore.aiConfig;
  }

  public static setAiConfig(config: FqVoiceAiConfig): void {
    FqVoiceCastStore.aiConfig = config;
    const pref: preferences.Preferences | null = FqVoiceCastStore.pref;
    if (pref === null) {
      return;
    }
    try {
      pref.putSync(FQ_VOICE_CAST_KEY_AI, JSON.stringify(config.toRecord()));
      pref.flush().catch((_error: BusinessError): void => {
        // 落盘失败不阻断
      });
    } catch (error) {
      // 忽略写入失败
    }
    fqStoreBus.voiceCastVersion++;
  }

  private static persist(): void {
    const pref: preferences.Preferences | null = FqVoiceCastStore.pref;
    if (pref === null) {
      return;
    }
    const list: Object[] = [];
    for (const cast of FqVoiceCastStore.casts) {
      list.push(cast.toRecord());
    }
    try {
      pref.putSync(FQ_VOICE_CAST_KEY_DOC, JSON.stringify(list));
      pref.flush().catch((_error: BusinessError): void => {
        // 落盘失败不阻断
      });
    } catch (error) {
      // 忽略写入失败
    }
  }
}

/** 说话人标注器：L1 规则离线标注 + L2 AI 增强，产出同角色连续区间。 */
export class FqVoiceAnnotator {
  /** 角色名与说话动词之间的容忍间隙（排除句读与引号，防「林枫，你说」误判）。 */
  private static readonly SPEAK_GAP: string = '[^\\n。！？；，、："“”「」『』]{0,6}';
  /** 动作+逗号+动词变体间隙（「苏晴推门进来，说道：」；逗号前须 ≥1 字，防呼语「苏晴，你说」）。 */
  private static readonly SPEAK_GAP_COMMA: string =
    '[^\\n。！？；，、："“”「」『』]{1,6}[，,][^\\n。！？；，、："“”「」『』]{0,8}';
  /** 名字+短语+冒号引导间隙（「林枫挣扎着坐起身：」）。 */
  private static readonly SPEAK_COLON_GAP: string = '[^\\n。！？；，、："“”「」『』]{0,12}';
  /** 说话动词（复合动词在前，单字动词仅保留低误判的 道/说/问）。 */
  private static readonly SPEAK_VERBS: string =
    '(脱口而出|冷笑着说|大声喊着|大喊道|大叫道|笑着说道|哭着说道|怒吼道|咆哮道|嘶吼道|低吼道|'
    + '说道|问道|问到|喊道|叫道|答道|回道|吼道|骂道|叹道|哭道|催道|应道|喝道|低喝道|冷喝道|'
    + '嘀咕道|嘟囔道|喃喃道|自语道|开口道|接口道|插嘴道|附和道|反问道|解释道|吩咐道|命令道|'
    + '沉声道|冷声道|低声道|轻声道|高声道|大声道|朗声道|低语道|缓缓道|悠悠道|幽幽道|淡淡道|'
    + '惊呼道|惊叫道|惊道|失声道|追问|质问|喝问|笑问|急问|低问|呵斥|训斥|斥责|嗔道|娇嗔道|'
    + '埋怨道|抱怨道|感叹道|赞叹道|怒吼|咆哮|嘶吼|低吼|嗤笑|冷笑|轻笑|苦笑|低笑|失笑|'
    + '怒喝道|大喝道|急声道|颤声道|大笑道|怒喝|大喝|冷哼|轻哼|哼道|嘲笑|讥笑|嘲讽|'
    + '念叨|咕哝|吆喝|搭腔|答话|回嘴|顶嘴|出声|打断|'
    + '一笑|微笑|告辞|'
    + '笑着说|哭着说|低语|轻语|呢喃|嘟哝|开口|接口|插嘴|嘀咕|嘟囔|喃喃|自语|道|说|问)';

  /** 宾语/听者前导介词：名字紧跟在它们后面时不是说话人（对/向/朝/冲/跟/与/和/给/把 + 人）。 */
  private static readonly OBJECT_PREV_CHARS: string = '对向朝冲跟与和给把';
  /** 预编译正则（泛称/动词词表大，逐段重编译开销可观；一次编译全章复用）。 */
  private static readonly THINK_GUARD_RE: RegExp =
    new RegExp('^[^。！？\\n]{0,8}(?:' + THINK_VERBS + ')');
  private static readonly PRONOUN_THINK_RE: RegExp =
    new RegExp('^[他她它][^。！？\\n]{0,4}(?:' + THINK_VERBS + ')');
  private static readonly PRONOUN_VERB_RE: RegExp =
    new RegExp('^[他她它]' + FqVoiceAnnotator.SPEAK_GAP + FqVoiceAnnotator.SPEAK_VERBS);
  private static readonly PRONOUN_COMMA_RE: RegExp =
    new RegExp('^[他她它]' + FqVoiceAnnotator.SPEAK_GAP_COMMA + FqVoiceAnnotator.SPEAK_VERBS);
  private static readonly FEMALE_START_RE: RegExp = new RegExp('^(?:' + FEMALE_NOUNS + ')');
  private static readonly MALE_START_RE: RegExp = new RegExp('^(?:' + MALE_NOUNS + ')');
  private static readonly FEMALE_VERB_RE: RegExp =
    new RegExp('^(?:' + FEMALE_NOUNS + ')' + FqVoiceAnnotator.SPEAK_GAP
      + FqVoiceAnnotator.SPEAK_VERBS);
  private static readonly FEMALE_COMMA_RE: RegExp =
    new RegExp('^(?:' + FEMALE_NOUNS + ')' + FqVoiceAnnotator.SPEAK_GAP_COMMA
      + FqVoiceAnnotator.SPEAK_VERBS);
  private static readonly MALE_VERB_RE: RegExp =
    new RegExp('^(?:' + MALE_NOUNS + ')' + FqVoiceAnnotator.SPEAK_GAP
      + FqVoiceAnnotator.SPEAK_VERBS);
  private static readonly MALE_COMMA_RE: RegExp =
    new RegExp('^(?:' + MALE_NOUNS + ')' + FqVoiceAnnotator.SPEAK_GAP_COMMA
      + FqVoiceAnnotator.SPEAK_VERBS);
  private static readonly FEMALE_MID_RE: RegExp =
    new RegExp('(?:' + FEMALE_NOUNS + ')' + FqVoiceAnnotator.SPEAK_GAP
      + FqVoiceAnnotator.SPEAK_VERBS);
  private static readonly FEMALE_MID_COMMA_RE: RegExp =
    new RegExp('(?:' + FEMALE_NOUNS + ')' + FqVoiceAnnotator.SPEAK_GAP_COMMA
      + FqVoiceAnnotator.SPEAK_VERBS);
  private static readonly MALE_MID_RE: RegExp =
    new RegExp('(?:' + MALE_NOUNS + ')' + FqVoiceAnnotator.SPEAK_GAP
      + FqVoiceAnnotator.SPEAK_VERBS);
  private static readonly MALE_MID_COMMA_RE: RegExp =
    new RegExp('(?:' + MALE_NOUNS + ')' + FqVoiceAnnotator.SPEAK_GAP_COMMA
      + FqVoiceAnnotator.SPEAK_VERBS);
  private static readonly PLURAL_START_RE: RegExp = new RegExp('^(?:' + PLURAL_MARKERS + ')');
  private static readonly VERBS_TEST_RE: RegExp =
    new RegExp('(?:' + FqVoiceAnnotator.SPEAK_VERBS + ')');

  /** L1 规则标注：引号段级——tokenize 切引号段/叙述段（引号内归角色、引导语/
   *  叙述恒旁白），本地归属（性别代词追踪 + 名字锚点 + 复数拦截）+ 跨段归属
   *  （前置延续/后置块/紧邻轮替）；对白引号族（“”/「」）按章自动探测。 */
  public static annotateRuns(text: string, cast: FqVoiceCast): FqSpeakerRun[] {
    const tokenized: FqVoiceTokenized | null = FqVoiceAnnotator.annotateGroups(text, cast);
    if (tokenized === null) {
      return [];
    }
    FqVoiceAnnotator.applyRandomPool(tokenized.groups, cast);
    return FqVoiceAnnotator.runsFromSegments(tokenized.segments, tokenized.groups);
  }

  /** L1 规则管线（tokenize + 本地/跨段归属，不含随机池）：L2 AI 增强复用
   *  同一套已归属结构，仅对未归属引号组补归属；空文本返回 null。 */
  public static annotateGroups(text: string, cast: FqVoiceCast): FqVoiceTokenized | null {
    if (text.length === 0) {
      return null;
    }
    const paragraphs: FqVoiceParagraph[] = FqVoiceAnnotator.buildParagraphs(text);
    const cornerStyle: boolean = FqVoiceAnnotator.detectCornerStyle(paragraphs);
    const tokenized: FqVoiceTokenized = FqVoiceAnnotator.tokenize(text, paragraphs);
    const segments: FqVoiceSegment[] = tokenized.segments;
    const groups: FqVoiceGroup[] = tokenized.groups;
    const paraSpeaker: string[] = [];
    const paraGender: string[] = [];
    const paraInsideQuote: boolean[] = [];
    const paraHasQuote: boolean[] = [];
    const paraDialogueLead: boolean[] = [];
    for (let p: number = 0; p < paragraphs.length; p++) {
      let inside: boolean = false;
      for (const group of groups) {
        if (group.openPara < p && p < group.closePara) {
          inside = true;
          break;
        }
      }
      paraInsideQuote.push(inside);
      paraSpeaker.push(inside ? ''
        : FqVoiceAnnotator.detectSpeakerName(paragraphs[p].content, cast));
      // 段落级性别泛称锚点（剥对白引号后判定，「老者冷笑一声。」/「女子开口道：」）
      let paraGenderHint: string = '';
      if (!inside) {
        const strippedPara: string =
          FqVoiceAnnotator.stripDialogueQuotes(paragraphs[p].content).trim();
        if (strippedPara.length > 0) {
          paraGenderHint = FqVoiceAnnotator.genericGenderHint(strippedPara);
        }
      }
      paraGender.push(paraGenderHint);
      paraHasQuote.push(FqVoiceAnnotator.containsAnyQuote(paragraphs[p].content));
      paraDialogueLead.push(FqVoiceAnnotator.isDialogueLead(paragraphs[p].content, cornerStyle));
    }
    const trackers: Map<string, string> = new Map<string, string>();
    FqVoiceAnnotator.localAttribution(text, paragraphs, segments, groups, cast, trackers);
    FqVoiceAnnotator.applyContextAttribution(paragraphs, groups, paraSpeaker, paraGender,
      paraDialogueLead, paraHasQuote, paraInsideQuote, cornerStyle);
    return tokenized;
  }

  /** 章节对白引号族探测：段首「」族与“”族计数取多者为对白引号——
   *  对白段远多于他族引号段（“”书的「」多为心理/强调/技能名，
   *  「」书的“”多为嵌套引用），少数族不参与对白归属。 */
  private static detectCornerStyle(paragraphs: FqVoiceParagraph[]): boolean {
    let corner: number = 0;
    let quotes: number = 0;
    for (const paragraph of paragraphs) {
      const first: string = paragraph.content.trim().charAt(0);
      if (first === '「' || first === '『' || first === '﹁' || first === '﹃') {
        corner += 1;
      } else if (first === '“' || first === '"') {
        quotes += 1;
      }
    }
    return corner > quotes;
  }

  /** 跨段归属（组级）：前置延续——引号组前一段为说话人锚点且以冒号/逗号收尾
   *  （「林枫说道：」换行接对白），或句号收尾的短叙述锚点段（≤40 字、无引号、
   *  不含冒号；「林枫冷笑一声。」换行接独段对白），对白延续该角色；后置块——
   *  连续未归属对白组之后的首个非空纯归属锚点段（不含引号）整块归属；紧邻轮替——
   *  对话流内最近两个不同角色确立后，未归属对白组在两者间轮替（网文交替对话惯例；
   *  长旁白（>40 字）断流，防跨场景误归属；复数拦截组跳过且不改轮替状态）。
   *  性别泛称锚点段（paraGender，「老者冷笑一声。」）按同规则传播性别提示：
   *  前置延续/后置块只给未归属且无性别提示的组染性别（随机池就近匹配音色用）。 */
  private static applyContextAttribution(paragraphs: FqVoiceParagraph[],
    groups: FqVoiceGroup[], paraSpeaker: string[], paraGender: string[],
    paraDialogueLead: boolean[], paraHasQuote: boolean[], paraInsideQuote: boolean[],
    cornerStyle: boolean): void {
    const dominantFamily: string = cornerStyle ? 'corner' : 'double';
    // 前置延续：锚点段以冒号/逗号收尾 → 引号组延续锚点角色
    for (const group of groups) {
      if (group.speaker !== '' || group.blocked) {
        continue;
      }
      if (!paraDialogueLead[group.openPara]) {
        continue;
      }
      let j: number = group.openPara - 1;
      while (j >= 0 && paragraphs[j].content.trim().length === 0) {
        j -= 1;
      }
      if (j < 0 || paraSpeaker[j] === '') {
        continue;
      }
      const anchor: string = paragraphs[j].content.trim();
      const tail: string = anchor.charAt(anchor.length - 1);
      if (tail === '：' || tail === ':' || tail === '，' || tail === ',') {
        group.speaker = paraSpeaker[j];
      } else if (anchor.length <= 40 && !paraHasQuote[j]
        && (tail === '。' || tail === '！' || tail === '？'
          || tail === '.' || tail === '!' || tail === '?')
        && anchor.indexOf('：') < 0 && anchor.indexOf(':') < 0) {
        // 句号收尾的短叙述锚点段：检出角色必带说话/反应动词（纯动作段不检出），
        // 中含冒号的解释性叙述不认（防「林枫注意到一件事：天黑了。」误归属）
        group.speaker = paraSpeaker[j];
      }
    }
    // 前置延续·性别泛称：锚点段（上一段）检出泛称（「老者冷笑一声。」
    // 「女子开口道：」）→ 未归属且无性别提示的引号组就近染上性别
    for (const group of groups) {
      if (group.speaker !== '' || group.blocked || group.genderHint !== '') {
        continue;
      }
      if (!paraDialogueLead[group.openPara]) {
        continue;
      }
      let j: number = group.openPara - 1;
      while (j >= 0 && paragraphs[j].content.trim().length === 0) {
        j -= 1;
      }
      if (j < 0 || paraGender[j] === '' || paraSpeaker[j] !== '') {
        continue;
      }
      const anchor: string = paragraphs[j].content.trim();
      const tail: string = anchor.charAt(anchor.length - 1);
      if (tail === '：' || tail === ':' || tail === '，' || tail === ','
        || (anchor.length <= 40 && !paraHasQuote[j]
          && (tail === '。' || tail === '！' || tail === '？'
            || tail === '.' || tail === '!' || tail === '?')
          && anchor.indexOf('：') < 0 && anchor.indexOf(':') < 0)) {
        group.genderHint = paraGender[j];
      }
    }
    // 后置块：连续未归属对白组 → 块后首个非空纯归属锚点段（不含引号，
    // 防「“对白B”林枫笑道」类自带对白的锚点段把块整块抢归）
    for (let gi: number = 0; gi < groups.length; gi++) {
      const group: FqVoiceGroup = groups[gi];
      if (group.speaker !== '' || group.blocked) {
        continue;
      }
      if (!paraDialogueLead[group.openPara]) {
        continue;
      }
      let blockEnd: number = gi;
      while (blockEnd + 1 < groups.length
        && groups[blockEnd + 1].speaker === '' && !groups[blockEnd + 1].blocked
        && paraDialogueLead[groups[blockEnd + 1].openPara]
        && groups[blockEnd + 1].openPara === groups[blockEnd].closePara + 1) {
        blockEnd += 1;
      }
      let j: number = groups[blockEnd].closePara + 1;
      while (j < paragraphs.length && paragraphs[j].content.trim().length === 0) {
        j += 1;
      }
      if (j < paragraphs.length && !paraHasQuote[j]) {
        if (paraSpeaker[j] !== '') {
          for (let k: number = gi; k <= blockEnd; k++) {
            groups[k].speaker = paraSpeaker[j];
          }
        } else if (paraGender[j] !== '') {
          // 后置块·性别泛称：块后纯泛称锚点段 → 整块染性别（仅补空且无提示的组）
          for (let k: number = gi; k <= blockEnd; k++) {
            if (groups[k].speaker === '' && !groups[k].blocked
              && groups[k].genderHint === '') {
              groups[k].genderHint = paraGender[j];
            }
          }
        }
      }
      gi = blockEnd;
    }
    // 紧邻轮替：对话流内最近两角色确立后，未归属对白组轮替归属
    let lastSpeaker: string = '';
    let prevDistinct: string = '';
    let prevClosePara: number = -1;
    for (const group of groups) {
      for (let p: number = prevClosePara + 1; p < group.openPara; p++) {
        if (paraInsideQuote[p]) {
          continue;
        }
        if (paraSpeaker[p] !== '' && !paraHasQuote[p]) {
          if (lastSpeaker !== '' && paraSpeaker[p] !== lastSpeaker) {
            prevDistinct = lastSpeaker;
          }
          lastSpeaker = paraSpeaker[p];
        } else if (paraSpeaker[p] === '' && !paraDialogueLead[p]
          && paragraphs[p].content.trim().length > 40) {
          prevDistinct = '';
          lastSpeaker = '';
        }
      }
      prevClosePara = group.closePara;
      if (group.speaker !== '') {
        if (lastSpeaker !== '' && group.speaker !== lastSpeaker) {
          prevDistinct = lastSpeaker;
        }
        lastSpeaker = group.speaker;
        continue;
      }
      if (group.blocked) {
        continue;
      }
      if (paraDialogueLead[group.openPara] && group.family === dominantFamily) {
        if (lastSpeaker !== '' && prevDistinct !== '') {
          group.speaker = prevDistinct;
          prevDistinct = lastSpeaker;
          lastSpeaker = group.speaker;
        }
      }
    }
  }

  /** 未指定角色随机音色：未归属对白组从池内随机挑引擎（roleId = 前缀 + 引擎 id）；
   *  性别提示（genderHint）就近匹配池内同性别引擎，无匹配/无提示全池随机；
   *  相邻池组避免连续同引擎（有多选时）；blocked/narratorForced/已归属组不进池；
   *  非对白段引号（poolEligible=false 且无性别提示，强调/指代词如 他要的“东西”）恒旁白。 */
  public static applyRandomPool(groups: FqVoiceGroup[], cast: FqVoiceCast): void {
    const all: FqVoicePoolItem[] = fqEffectiveVoicePool(cast);
    if (all.length === 0) {
      return;
    }
    // 已被方案角色占用的音色不参与未指定角色随机（避免主角和路人共用同一音色）
    const pool: FqVoicePoolItem[] = [];
    for (const item of all) {
      if (item.reservedBy.length === 0 && !fqEngineBoundByRole(cast, item.engineId)) {
        pool.push(item);
      }
    }
    if (pool.length === 0) {
      return;
    }
    let lastEngineId: string = '';
    for (const group of groups) {
      if (group.blocked || group.narratorForced || group.speaker !== '') {
        continue;
      }
      // 非对白段引号（强调/指代词，如 他要的“东西”）不进池恒旁白；
      // 有性别提示（段中泛称引导，如 一个女子开口道：“住手！”）仍进池就近匹配
      if (!group.poolEligible && group.genderHint === '') {
        continue;
      }
      let candidates: FqVoicePoolItem[] = fqVoicePoolCandidates(pool, group.genderHint,
        group.ageHint, group.tagsHint);
      if (lastEngineId.length > 0 && candidates.length > 1) {
        const fresh: FqVoicePoolItem[] = [];
        for (const item of candidates) {
          if (item.engineId !== lastEngineId) {
            fresh.push(item);
          }
        }
        if (fresh.length > 0) {
          candidates = fresh;
        }
      }
      const picked: FqVoicePoolItem =
        candidates[Math.floor(Math.random() * candidates.length)];
      lastEngineId = picked.engineId;
      group.speaker = FQ_VOICE_POOL_PREFIX + picked.engineId;
    }
  }

  /** 方案签名（标注缓存键成分：方案/角色/引擎/随机池任一变化即令对应缓存失效）。
   *  注意不含 role.manual——手工标记不影响说话人归属，加进去只会让缓存无谓失效。 */
  public static castSignature(cast: FqVoiceCast): string {
    const parts: string[] = [cast.id, cast.narratorEngineId];
    for (const role of cast.roles) {
      parts.push(`${role.id}.${role.name}.${role.engineId}.${role.gender}.${role.age}`
        + `.${role.tags.join(',')}`);
    }
    for (const item of fqEffectiveVoicePool(cast)) {
      parts.push(`pool.${item.engineId}.${fqVoicePoolGender(item)}.${fqVoicePoolAge(item)}`
        + `.${fqVoicePoolTags(item).join(',')}.${item.reservedBy}`);
    }
    return parts.join('|');
  }

  /** 段落是否以本章对白引号开头（去空白；按章探测的引号族）。 */
  private static isDialogueLead(content: string, cornerStyle: boolean): boolean {
    const first: string = content.trim().charAt(0);
    if (cornerStyle) {
      return first === '「' || first === '『' || first === '﹁' || first === '﹃';
    }
    return first === '“' || first === '"';
  }

  /** L2 AI 增强标注：AI 逐段识别说话人，引号组取覆盖段内首个非空角色段
   *  （narration 段恒旁白；失败由调用方回退 L1 结果）。 */
  public static async enhanceRuns(text: string, cast: FqVoiceCast,
    ai: FqVoiceAiConfig, extraPrompt: string = ''): Promise<FqSpeakerRun[]> {
    if (text.length === 0) {
      return [];
    }
    const paragraphs: FqVoiceParagraph[] = FqVoiceAnnotator.buildParagraphs(text);
    const tokenized: FqVoiceTokenized = FqVoiceAnnotator.tokenize(text, paragraphs);
    const paraRoleIds: string[] = [];
    const paraEmotions: string[] = [];
    for (let i: number = 0; i < paragraphs.length; i++) {
      paraRoleIds.push('');
      paraEmotions.push('');
    }
    const indices: number[] = [];
    const contents: string[] = [];
    for (let i: number = 0; i < paragraphs.length; i++) {
      const content: string = paragraphs[i].content.trim();
      if (content.length > 0) {
        indices.push(i);
        contents.push(paragraphs[i].content.substring(0, FQ_VOICE_AI_PARAGRAPH_MAX));
      }
    }
    if (contents.length === 0) {
      FqVoiceAnnotator.applyRandomPool(tokenized.groups, cast);
      return FqVoiceAnnotator.runsFromSegments(tokenized.segments, tokenized.groups);
    }
    // 超长章分批识别，结果按批拼回（情绪开关开启时同批多输出 e 字段）
    const batchMax: number = FQ_VOICE_AI_BATCH_MAX;
    let cursor: number = 0;
    while (cursor < contents.length) {
      const batchEnd: number = Math.min(contents.length, cursor + batchMax);
      const batch: string[] = contents.slice(cursor, batchEnd);
      const lines: FqAiSpeakerLine[] = await FqVoiceAiAnalyzer.detectSpeakers(cast,
        batch, ai, ai.emotionEnabled, extraPrompt);
      for (let k: number = 0; k < batch.length && k < lines.length; k++) {
        const paragraphIndex: number = indices[cursor + k];
        const roleId: string = FqVoiceAnnotator.roleIdByName(cast, lines[k].name);
        paraRoleIds[paragraphIndex] = roleId;
        if (roleId.length > 0 && lines[k].emotion.length > 0 && lines[k].emotion !== 'neutral') {
          paraEmotions[paragraphIndex] = lines[k].emotion;
        }
        if (roleId.length > 0) {
          const matchedRole: FqVoiceRole | null = cast.findRole(roleId);
          if (matchedRole !== null) {
            if (matchedRole.age.length === 0 && lines[k].age.length > 0) {
              matchedRole.age = lines[k].age;
            }
            if (matchedRole.tags.length === 0 && lines[k].tags.length > 0) {
              matchedRole.tags = lines[k].tags.slice();
            }
          }
        }
      }
      cursor = batchEnd;
    }
    for (const group of tokenized.groups) {
      for (let p: number = group.openPara; p <= group.closePara; p++) {
        if (paraRoleIds[p] !== '') {
          group.speaker = paraRoleIds[p];
          if (paraEmotions[p].length > 0) {
            group.emotion = paraEmotions[p];
          }
          break;
        }
      }
    }
    FqVoiceAnnotator.applyRandomPool(tokenized.groups, cast);
    return FqVoiceAnnotator.runsFromSegments(tokenized.segments, tokenized.groups);
  }

  /** 角色称呼列表（name 支持分号分隔多称呼共用同一音色，如「张幼微;幼微」；
   *  首项为主名，空项过滤）。 */
  public static roleAliases(role: FqVoiceRole): string[] {
    const parts: string[] = role.name.split(/[;；]/);
    const aliases: string[] = [];
    for (const part of parts) {
      const trimmed: string = part.trim();
      if (trimmed.length > 0) {
        aliases.push(trimmed);
      }
    }
    return aliases;
  }

  /** 角色名 → 角色 id（任一称呼精确命中即返回；未命中返回 '' = 旁白）。 */
  public static roleIdByName(cast: FqVoiceCast, name: string): string {
    const trimmed: string = name.trim();
    if (trimmed.length === 0) {
      return '';
    }
    for (const role of cast.roles) {
      for (const alias of FqVoiceAnnotator.roleAliases(role)) {
        if (alias === trimmed) {
          return role.id;
        }
      }
    }
    return '';
  }

  public static buildParagraphs(text: string): FqVoiceParagraph[] {
    const paragraphs: FqVoiceParagraph[] = [];
    let start: number = 0;
    while (start < text.length) {
      const newline: number = text.indexOf('\n', start);
      const contentEnd: number = newline < 0 ? text.length : newline;
      const end: number = newline < 0 ? text.length : newline + 1;
      paragraphs.push(new FqVoiceParagraph(start, contentEnd, end,
        text.substring(start, contentEnd)));
      start = end;
    }
    return paragraphs;
  }

  /** 位置 → 段落下标（二分，段落按 start 有序且全覆盖）。 */
  private static paraIndexAt(paragraphs: FqVoiceParagraph[], pos: number): number {
    let lo: number = 0;
    let hi: number = paragraphs.length - 1;
    while (lo < hi) {
      const mid: number = Math.floor((lo + hi + 1) / 2);
      if (paragraphs[mid].start <= pos) {
        lo = mid;
      } else {
        hi = mid - 1;
      }
    }
    return lo;
  }

  /** 从 from 起找首个属于 chars 的字符（未找到 -1）。 */
  private static findQuoteChar(text: string, from: number, chars: string): number {
    for (let i: number = from; i < text.length; i++) {
      if (chars.indexOf(text.charAt(i)) >= 0) {
        return i;
      }
    }
    return -1;
  }

  /** [from, to) 内换行计数（to < 0 视为超限）。 */
  private static countNewlines(text: string, from: number, to: number): number {
    if (to < 0) {
      return MAX_SPAN_PARAGRAPHS + 1;
    }
    let count: number = 0;
    for (let i: number = from; i < to; i++) {
      if (text.charAt(i) === '\n') {
        count += 1;
      }
    }
    return count;
  }

  /** 段内是否含任意引号字符。 */
  private static containsAnyQuote(content: string): boolean {
    for (let i: number = 0; i < content.length; i++) {
      if (ALL_QUOTE_CHARS.indexOf(content.charAt(i)) >= 0) {
        return true;
      }
    }
    return false;
  }

  /** tokenize：全文切引号段/叙述段。未闭合引号遇换行时：同族闭引号在
   *  ≤8 个换行内且早于同族重开引号 → 跨段续读；否则截断到起始段尾
   *  （不含换行，换行归叙述）；同段内嵌套同族引号视为内容；EOF 仍开放截断。 */
  private static tokenize(text: string, paragraphs: FqVoiceParagraph[]): FqVoiceTokenized {
    const segments: FqVoiceSegment[] = [];
    const groups: FqVoiceGroup[] = [];
    const n: number = text.length;
    let i: number = 0;
    let segStart: number = 0;
    let open: FqVoiceOpenQuote | null = null;
    while (i < n) {
      const c: string = text.charAt(i);
      if (open === null) {
        if (c === '“' || c === '"' || c === '「' || c === '『') {
          if (i > segStart) {
            segments.push(new FqVoiceSegment(segStart, i, false, -1));
          }
          const family: string = (c === '「' || c === '『') ? 'corner' : 'double';
          open = new FqVoiceOpenQuote(family, i, FqVoiceAnnotator.paraIndexAt(paragraphs, i));
          i += 1;
        } else {
          i += 1;
        }
        continue;
      }
      const openSet: string = open.family === 'corner' ? '「『' : '“"';
      const closeSet: string = open.family === 'corner' ? '」』' : '”"';
      if (closeSet.indexOf(c) >= 0) {
        // 正常闭合
        groups.push(new FqVoiceGroup(open.family, open.start, i + 1, open.openPara,
          FqVoiceAnnotator.paraIndexAt(paragraphs, i), '', false));
        segments.push(new FqVoiceSegment(open.start, i + 1, true, groups.length - 1));
        segStart = i + 1;
        open = null;
        i += 1;
      } else if (openSet.indexOf(c) >= 0 && i < paragraphs[open.openPara].contentEnd) {
        i += 1; // 同段嵌套同族引号视为内容
      } else if (c === '\n') {
        const closePos: number = FqVoiceAnnotator.findQuoteChar(text, i, closeSet);
        const reopenPos: number = FqVoiceAnnotator.findQuoteChar(text, i, openSet);
        const spanNl: number = FqVoiceAnnotator.countNewlines(text, open.start, closePos);
        if (closePos >= 0 && spanNl <= MAX_SPAN_PARAGRAPHS
          && (reopenPos < 0 || closePos < reopenPos)) {
          i += 1; // 跨段续读
        } else {
          // 截断到起始段尾（不含换行）
          const endPos: number = paragraphs[open.openPara].contentEnd;
          groups.push(new FqVoiceGroup(open.family, open.start, endPos, open.openPara,
            open.openPara, '', false));
          segments.push(new FqVoiceSegment(open.start, endPos, true, groups.length - 1));
          segStart = endPos;
          open = null;
        }
      } else if (openSet.indexOf(c) >= 0) {
        // 跨段遇同族重开引号：截断到起始段尾
        const endPos: number = paragraphs[open.openPara].contentEnd;
        groups.push(new FqVoiceGroup(open.family, open.start, endPos, open.openPara,
          open.openPara, '', false));
        segments.push(new FqVoiceSegment(open.start, endPos, true, groups.length - 1));
        segStart = endPos;
        open = null;
      } else {
        i += 1;
      }
    }
    if (open !== null) {
      const endPos: number = paragraphs[open.openPara].contentEnd;
      groups.push(new FqVoiceGroup(open.family, open.start, endPos, open.openPara,
        open.openPara, '', false));
      segments.push(new FqVoiceSegment(open.start, endPos, true, groups.length - 1));
      segStart = endPos;
    }
    if (segStart < n) {
      segments.push(new FqVoiceSegment(segStart, n, false, -1));
    }
    // 随机池准入标记：组所在段以本章对白引号开头才默认可进池——非对白段的
    // 强调/指代引号（如 他要的“东西”）不进池恒旁白（跨段归属三件套同闸）
    const cornerStyle: boolean = FqVoiceAnnotator.detectCornerStyle(paragraphs);
    for (const group of groups) {
      group.poolEligible = FqVoiceAnnotator.isDialogueLead(
        paragraphs[group.openPara].content, cornerStyle);
    }
    return new FqVoiceTokenized(segments, groups);
  }

  /** pos 之后的首个引号组（无则 null）。 */
  private static nextGroupAfter(groups: FqVoiceGroup[], pos: number): FqVoiceGroup | null {
    for (const group of groups) {
      if (group.start >= pos) {
        return group;
      }
    }
    return null;
  }

  /** pos 之前的末个引号组（无则 null）。 */
  private static prevGroupBefore(groups: FqVoiceGroup[], pos: number): FqVoiceGroup | null {
    let result: FqVoiceGroup | null = null;
    for (const group of groups) {
      if (group.end <= pos) {
        result = group;
      } else {
        break;
      }
    }
    return result;
  }

  /** 本地归属：叙述段按段落切 piece——提及扫描（性别追踪，后提及者胜）→
   *  段首代词/名字锚点/复数标记解析说话人；段尾冒号/逗号 → 前置归属下一组，
   *  否则动词锚点后置归属上一组；段中夹述（同段「“……”林枫皱眉，说：“……”」，
   *  引导段带说话动词）→ 前一引号组同归；复数 → 拦截（blocked）；仅补空且未拦截的组。 */
  private static localAttribution(text: string, paragraphs: FqVoiceParagraph[],
    segments: FqVoiceSegment[], groups: FqVoiceGroup[], cast: FqVoiceCast,
    trackers: Map<string, string>): void {
    for (const seg of segments) {
      if (seg.isQuote) {
        continue;
      }
      let p: number = FqVoiceAnnotator.paraIndexAt(paragraphs, seg.start);
      while (p < paragraphs.length && paragraphs[p].start < seg.end) {
        const para: FqVoiceParagraph = paragraphs[p];
        const pieceStart: number = Math.max(seg.start, para.start);
        const pieceEnd: number = Math.min(seg.end, para.contentEnd);
        if (pieceEnd > pieceStart) {
          const piece: string = text.substring(pieceStart, pieceEnd);
          const trimmed: string = piece.trim();
          if (trimmed.length > 0) {
            const mentions: FqVoiceMention[] = [];
            for (const role of cast.roles) {
              if (role.name.length === 0
                || (role.gender !== 'male' && role.gender !== 'female')) {
                continue;
              }
              let firstIdx: number = -1;
              for (const alias of FqVoiceAnnotator.roleAliases(role)) {
                const idx: number = trimmed.indexOf(alias);
                if (idx >= 0 && (firstIdx < 0 || idx < firstIdx)) {
                  firstIdx = idx;
                }
              }
              if (firstIdx >= 0) {
                mentions.push(new FqVoiceMention(firstIdx, role.gender, role.id));
              }
            }
            mentions.sort((a: FqVoiceMention, b: FqVoiceMention): number => a.idx - b.idx);
            // 长纯旁白（无提及、无引号、>40 字）清空代词追踪：场景切换后
            // 「他」不再指上个场景的角色（对齐紧邻轮替的断流规则）
            if (mentions.length === 0 && trimmed.length > 40
              && !FqVoiceAnnotator.containsAnyQuote(trimmed)) {
              trackers.clear();
            }
            for (const m of mentions) {
              trackers.set(m.gender, m.id);
            }
            // 同段对白引导语（冒号/逗号收尾 + 说话动词）：后续同段引号组视为
            // 对白、保住随机池资格——说话人未配置角色时 sp 为空仍需打标
            // （如 「林深说道：」「他放下杯子，她说道：」）
            if (/[：,，:]$/.test(trimmed) && FqVoiceAnnotator.VERBS_TEST_RE.test(trimmed)) {
              const leadTarget: FqVoiceGroup | null =
                FqVoiceAnnotator.nextGroupAfter(groups, pieceEnd);
              if (leadTarget !== null && leadTarget.start < para.contentEnd) {
                leadTarget.poolEligible = true;
              }
            }
            const sp: FqVoiceSpeakerResult =
              FqVoiceAnnotator.segmentSpeaker(trimmed, cast, trackers);
            let effSpeaker: string = sp.speaker;
            let effHint: string = sp.hint;
            const speechVerb: boolean = FqVoiceAnnotator.VERBS_TEST_RE.test(trimmed);
            const c0: string = trimmed.charAt(0);
            const pronounGender: string = (c0 === '他' && trimmed.charAt(1) !== '们') ? 'male'
              : ((c0 === '她' && trimmed.charAt(1) !== '们') ? 'female' : '');
            if (speechVerb && effSpeaker !== PLURAL
              && (pronounGender.length > 0 || effSpeaker.length === 0)) {
              // 无名词主语的说话动词片段（他说道/她问道/又道）：沿用上一个说话人（按性别线索对号）
              const prevForSubject: FqVoiceGroup | null =
                FqVoiceAnnotator.prevGroupBefore(groups, pieceStart);
              const prevSpk: string = prevForSubject !== null ? prevForSubject.speaker : '';
              if (pronounGender.length > 0) {
                let inherited: string = '';
                if (prevSpk.length > 0) {
                  const prevRole: FqVoiceRole | null = cast.findRole(prevSpk);
                  if (prevRole !== null && prevRole.gender === pronounGender) {
                    inherited = prevSpk;
                  }
                }
                if (inherited.length === 0) {
                  inherited = trackers.get(pronounGender) ?? '';
                }
                if (inherited.length > 0) {
                  effSpeaker = inherited;
                  effHint = '';
                } else {
                  effHint = pronounGender;
                }
              } else if (prevSpk.length > 0 && (trimmed.length <= 12
                || /^(?:又|再|便|接着|随即|继续|随后|这才|然后|于是)/.test(trimmed))) {
                effSpeaker = prevSpk;
                effHint = '';
              }
            }
            if (effSpeaker !== '' || effHint !== '') {
              const endsLead: boolean = /[：,，:]$/.test(trimmed);
              const target: FqVoiceGroup | null = endsLead
                ? FqVoiceAnnotator.nextGroupAfter(groups, pieceEnd)
                : FqVoiceAnnotator.prevGroupBefore(groups, pieceStart);
              if (target !== null) {
                if (effSpeaker === PLURAL) {
                  target.blocked = true;
                } else if (effSpeaker !== '') {
                  if (target.speaker === '' && !target.blocked) {
                    target.speaker = effSpeaker;
                  }
                } else if (target.speaker === '' && !target.blocked && target.genderHint === '') {
                  target.genderHint = effHint;
                }
              }
              // 段中夹述（同段「“……”林枫皱眉，说：“……”」）：冒号/逗号收尾的
              // 引导段带说话动词时，前一引号组（同段内）同归该角色（只补空组，
              // 不改已归属；跨段前组不认，防「“对白”\n林枫说道：“对白”」误归属）
              if (endsLead && speechVerb) {
                const prev: FqVoiceGroup | null =
                  FqVoiceAnnotator.prevGroupBefore(groups, pieceStart);
                if (prev !== null && prev.speaker === '' && !prev.blocked
                  && prev.end > para.start) {
                  if (effSpeaker !== '' && effSpeaker !== PLURAL) {
                    prev.speaker = effSpeaker;
                  } else if (effSpeaker === '' && effHint !== '' && prev.genderHint === '') {
                    prev.genderHint = effHint;
                  }
                }
              }
            }
          }
        }
        p += 1;
      }
    }
  }

  /** piece 级说话人解析：段首单数代词（他/她/它）> 名字锚点 > 复数标记。
   *  代词分支：心想类回落名字路径；「说了什么」疑问式不归属；有动词或段尾
   *  冒号 → 按性别取最近提及角色（未追踪记录性别提示 hint，随机池就近匹配）。 */
  private static segmentSpeaker(s: string, cast: FqVoiceCast,
    trackers: Map<string, string>): FqVoiceSpeakerResult {
    const c0: string = s.charAt(0);
    if ((c0 === '他' || c0 === '她' || c0 === '它') && s.charAt(1) !== '们') {
      if (!FqVoiceAnnotator.PRONOUN_THINK_RE.test(s)) {
        const whatGuard: RegExp = /(?:说|问|道|答|喊|叫)(了)?什么/;
        if (!whatGuard.test(s)) {
          const hasVerb: boolean = FqVoiceAnnotator.PRONOUN_VERB_RE.test(s)
            || FqVoiceAnnotator.PRONOUN_COMMA_RE.test(s);
          const endsColon: boolean = /[:：]$/.test(s);
          if (hasVerb || endsColon) {
            const key: string = c0 === '他' ? 'male' : (c0 === '她' ? 'female' : '');
            if (key === '') {
              return new FqVoiceSpeakerResult('', '');
            }
            const tracked: string = trackers.get(key) ?? '';
            return tracked.length > 0
              ? new FqVoiceSpeakerResult(tracked, '')
              : new FqVoiceSpeakerResult('', key);
          }
        }
        return new FqVoiceSpeakerResult('', '');
      }
    }
    const nameSpeaker: string = FqVoiceAnnotator.detectSpeakerName(s, cast);
    if (nameSpeaker !== '') {
      return new FqVoiceSpeakerResult(nameSpeaker, '');
    }
    // 段首性别泛称（「女子说道：」「老者叹道：」）：未配置角色命中时记性别提示
    const genericGender: string = FqVoiceAnnotator.genericGenderHint(s);
    if (genericGender !== '') {
      return new FqVoiceSpeakerResult('', genericGender);
    }
    if (FqVoiceAnnotator.PLURAL_START_RE.test(s)) {
      const hasVerb: boolean = FqVoiceAnnotator.VERBS_TEST_RE.test(s);
      const endsColonComma: boolean = /[:：,，]$/.test(s);
      if (hasVerb || endsColonComma) {
        return new FqVoiceSpeakerResult(PLURAL, '');
      }
    }
    return new FqVoiceSpeakerResult('', '');
  }

  /** 段首性别泛称判定（女性/男性名词表 + 说话动词或段尾冒号）：
   *  「女子说道：」「老者叹了口气，道：」「少年：」→ female/male；
   *  心想类不判（非说话）；无命中再试段中泛称（「门外传来脚步声，
   *  一个女子开口道：」），仅要求泛称+说话动词；仍无命中返回 ''。
   *  命中仅作性别提示（不归属角色），随机音色池就近匹配同性别引擎。 */
  private static genericGenderHint(s: string): string {
    if (FqVoiceAnnotator.FEMALE_START_RE.test(s)) {
      if (!FqVoiceAnnotator.THINK_GUARD_RE.test(s)) {
        if (FqVoiceAnnotator.FEMALE_VERB_RE.test(s)
          || FqVoiceAnnotator.FEMALE_COMMA_RE.test(s) || /[:：]$/.test(s)) {
          return 'female';
        }
      }
    }
    if (FqVoiceAnnotator.MALE_START_RE.test(s)) {
      if (!FqVoiceAnnotator.THINK_GUARD_RE.test(s)) {
        if (FqVoiceAnnotator.MALE_VERB_RE.test(s)
          || FqVoiceAnnotator.MALE_COMMA_RE.test(s) || /[:：]$/.test(s)) {
          return 'male';
        }
      }
    }
    // 段中泛称（「门外传来脚步声，一个女子开口道：」）：泛称 + 说话动词
    if (FqVoiceAnnotator.FEMALE_MID_RE.test(s)
      || FqVoiceAnnotator.FEMALE_MID_COMMA_RE.test(s)) {
      return 'female';
    }
    if (FqVoiceAnnotator.MALE_MID_RE.test(s)
      || FqVoiceAnnotator.MALE_MID_COMMA_RE.test(s)) {
      return 'male';
    }
    return '';
  }

  /** 引号段/叙述段 → 同角色（且同情绪）连续区间（引号段取组说话人/情绪，blocked/narratorForced
   *  归旁白；叙述段恒旁白；相邻同角色同情绪且首尾相接合并）。 */
  public static runsFromSegments(segments: FqVoiceSegment[],
    groups: FqVoiceGroup[]): FqSpeakerRun[] {
    const runs: FqSpeakerRun[] = [];
    for (const seg of segments) {
      let roleId: string = '';
      let emotion: string = '';
      if (seg.isQuote) {
        const group: FqVoiceGroup = groups[seg.groupIndex];
        roleId = group.blocked ? '' : group.speaker;
        emotion = group.blocked ? '' : group.emotion;
      }
      const last: FqSpeakerRun | undefined = runs.length > 0 ? runs[runs.length - 1] : undefined;
      if (last !== undefined && last.roleId === roleId && last.emotion === emotion
        && last.end === seg.start) {
        runs[runs.length - 1] = new FqSpeakerRun(last.start, seg.end, roleId, emotion);
      } else {
        runs.push(new FqSpeakerRun(seg.start, seg.end, roleId, emotion));
      }
    }
    return runs;
  }

  /** piece 说话人识别：先剥对白引号内内容（对白内容里的名字/动词不作锚点），
   *  再按锚点分级匹配方案角色名字典（低 rank 优先，同级取最早出现，同位取长名）；
   *  「X说了什么」疑问式抑制该角色自锚。 */
  private static detectSpeakerName(paragraph: string, cast: FqVoiceCast): string {
    if (paragraph.trim().length === 0 || cast.roles.length === 0) {
      return '';
    }
    const stripped: string = FqVoiceAnnotator.stripDialogueQuotes(paragraph);
    if (stripped.trim().length === 0) {
      return '';
    }
    let bestRoleId: string = '';
    let bestRank: number = 99;
    let bestIndex: number = -1;
    let bestNameLen: number = 0;
    for (const role of cast.roles) {
      for (const alias of FqVoiceAnnotator.roleAliases(role)) {
        const whatKill: RegExp = new RegExp(FqVoiceAnnotator.escapeRegExp(alias)
          + '[^。！？\\n]{0,6}(?:说|问|道|答|喊|叫)(了)?什么');
        if (whatKill.test(stripped)) {
          continue;
        }
        const info: FqSpeakerMatchInfo = FqVoiceAnnotator.speakerMatchInfo(stripped, alias);
        if (info.index < 0) {
          continue;
        }
        if (bestIndex < 0 || info.rank < bestRank
          || (info.rank === bestRank && info.index < bestIndex)
          || (info.rank === bestRank && info.index === bestIndex && alias.length > bestNameLen)) {
          bestRank = info.rank;
          bestIndex = info.index;
          bestRoleId = role.id;
          bestNameLen = alias.length;
        }
      }
    }
    return bestRoleId;
  }

  /** 角色名锚点分级匹配：rank0 = 名字+动词直连 / 「X的声音」「说话的是X」弱锚点；
   *  rank1 = 名字+动作(≥1字)+逗号+动词（「苏晴推门进来，说道：」；防呼语「苏晴，你说」）；
   *  rank2 = 名字+短语(≤12字)+冒号（「林枫挣扎着坐起身：」）。未命中 index = -1。
   *  动词直连/逗号变体经 firstValidMatch 跳过假命中：名字后紧跟「的」
   *  （「林枫的师傅说道」不归林枫）、单字动词前的假动词二字词（「林枫知道，」）。 */
  private static speakerMatchInfo(paragraph: string, name: string): FqSpeakerMatchInfo {
    const escaped: string = FqVoiceAnnotator.escapeRegExp(name);
    const verbIdx: number = FqVoiceAnnotator.firstValidMatch(paragraph,
      escaped + FqVoiceAnnotator.SPEAK_GAP + '(' + FqVoiceAnnotator.SPEAK_VERBS + ')',
      name.length);
    // 「A对/向/朝/冲B道」：A 是说话人（对/向/朝/冲后的 B 是听者，firstValidMatch 跳过后置宾语）
    const prepIdx: number = FqVoiceAnnotator.firstValidMatch(paragraph,
      escaped + '(?:对|向|朝|冲)[^\\n。！？；，、："“”「」『』]{1,12}('
      + FqVoiceAnnotator.SPEAK_VERBS + ')', name.length);
    const voiceMatch: RegExpMatchArray | null =
      paragraph.match(new RegExp(escaped + '的声音'));
    const referMatch: RegExpMatchArray | null =
      paragraph.match(new RegExp('(说话|开口|回答|应答|接话|搭话)的是' + escaped));
    let rank0Index: number = verbIdx;
    if (prepIdx >= 0 && (rank0Index < 0 || prepIdx < rank0Index)) {
      rank0Index = prepIdx;
    }
    const rank0Matches: (RegExpMatchArray | null)[] = [voiceMatch, referMatch];
    for (const match of rank0Matches) {
      const index: number = match === null || match.index === undefined ? -1 : match.index;
      if (index >= 0 && (rank0Index < 0 || index < rank0Index)) {
        rank0Index = index;
      }
    }
    if (rank0Index >= 0) {
      return { rank: 0, index: rank0Index };
    }
    const commaIdx: number = FqVoiceAnnotator.firstValidMatch(paragraph,
      escaped + FqVoiceAnnotator.SPEAK_GAP_COMMA + '(' + FqVoiceAnnotator.SPEAK_VERBS + ')',
      name.length);
    if (commaIdx >= 0) {
      return { rank: 1, index: commaIdx };
    }
    const colonIdx: number = FqVoiceAnnotator.firstValidMatch(paragraph,
      escaped + FqVoiceAnnotator.SPEAK_COLON_GAP + '[:：]', name.length);
    if (colonIdx >= 0) {
      return { rank: 2, index: colonIdx };
    }
    return { rank: 99, index: -1 };
  }

  /** 全局匹配取首个有效命中位置：跳过 alias 后紧跟「的」的命中
   *  （「X的师傅说道」不归 X）与捕获组单字动词的假动词二字词命中
   *  （「X知道，」「X提到小说」）；无捕获组的模式只查「的」。 */
  private static firstValidMatch(paragraph: string, pattern: string,
    aliasLen: number): number {
    const re: RegExp = new RegExp(pattern, 'g');
    let m: RegExpExecArray | null = re.exec(paragraph);
    while (m !== null) {
      const idx: number = m.index;
      if (idx >= 0 && paragraph.charAt(idx + aliasLen) !== '的') {
        const groups: string[] = m.slice(1);
        const verb: string = groups.length > 0 ? groups[0] : '';
        const verbStart: number = idx + m[0].length - verb.length;
        const gap: string = paragraph.substring(idx + aliasLen, verbStart);
        const beforeChar: string = idx > 0 ? paragraph.charAt(idx - 1) : '';
        // 介词宾语（A对B道 的 B）、被字句受事（B被A骂道 的 B）、动作宾语（指着林安骂道）：不是说话人
        if ((beforeChar.length > 0
          && (FqVoiceAnnotator.OBJECT_PREV_CHARS.indexOf(beforeChar) >= 0
            || beforeChar === '着'))
          || gap.indexOf('被') >= 0) {
          m = re.exec(paragraph);
          continue;
        }
        if (verb.length !== 1) {
          return idx;
        }
        const prevChar: string = paragraph.charAt(idx + m[0].length - 2);
        if (prevChar.length === 0 || FALSE_VERB_PAIRS.indexOf(prevChar + verb) < 0) {
          return idx;
        }
      }
      m = re.exec(paragraph);
    }
    return -1;
  }

  /** 剥掉对白引号内内容（两族引号都剥；未闭合剥到段尾）——
   *  对白内容里出现的角色名/说话动词不是旁白锚点。 */
  private static stripDialogueQuotes(content: string): string {
    let out: string = '';
    let inQuote: boolean = false;
    let closeChars: string = '';
    for (let i: number = 0; i < content.length; i++) {
      const ch: string = content.charAt(i);
      if (!inQuote) {
        if (ch === '“' || ch === '"') {
          inQuote = true;
          closeChars = '”"';
        } else if (ch === '「' || ch === '『') {
          inQuote = true;
          closeChars = '」』';
        } else {
          out += ch;
        }
      } else {
        if (closeChars.indexOf(ch) >= 0) {
          inQuote = false;
        }
      }
    }
    return out;
  }

  private static escapeRegExp(text: string): string {
    return text.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
  }
}

/** 在线识别单段结果（说话人 + 情绪 P3 + 年龄段/特点标签）。 */
export class FqAiSpeakerLine {
  name: string;
  emotion: string;
  age: string;
  tags: string[];

  constructor(name: string, emotion: string = '', age: string = '', tags: string[] = []) {
    this.name = name;
    this.emotion = emotion;
    this.age = fqTtsVoiceAgeClamp(age);
    this.tags = fqTtsVoiceTagsClamp(tags);
  }
}

/** AI 说话人识别器（OpenAI 兼容 chat/completions；失败重试一次后抛错）。 */
export class FqVoiceAiAnalyzer {
  /** 识别段落说话人/情绪；返回与 paragraphs 等长的结果数组（未识别 = '旁白'）。 */
  public static async detectSpeakers(cast: FqVoiceCast, paragraphs: string[],
    ai: FqVoiceAiConfig, withEmotion: boolean = false,
    extraPrompt: string = ''): Promise<FqAiSpeakerLine[]> {
    const roleNames: string[] = [];
    for (const role of cast.roles) {
      for (const alias of FqVoiceAnnotator.roleAliases(role)) {
        if (roleNames.indexOf(alias) < 0) {
          roleNames.push(alias);
        }
      }
    }
    const lines: string[] = [];
    for (let i: number = 0; i < paragraphs.length; i++) {
      const content: string = paragraphs[i].replace(/\n/g, ' ');
      lines.push(`${i}: ${content}`);
    }
    const ageGuide: string = '年龄段枚举：child（孩童/小孩/儿童）、young（少女/青年/少年/姑娘）、'
      + 'middle（中年/大叔/大婶）、elder（老者/老人/老翁/老妇），无法判断省略；'
      + '标签 t 为数组，给 1~3 个简短特点词（如 沉稳/甜美/威严/活泼/磁性/播音腔），无法判断省略；';
    const speakerRule: string = FQ_SPEAKER_SUBJECT_RULES;
    const systemPrompt: string = withEmotion
      ? '你是小说朗读的说话人识别器。用户给出候选角色名与编号段落列表，'
        + '判断每个段落的主要说话人：对白段判定说话角色，旁白/叙述/描写/心理活动段一律为"旁白"。'
        + speakerRule
        + '同时对白段判断说话情绪：neutral（平静）、angry（愤怒）、sad（悲伤）、happy（高兴）、'
        + 'surprised（惊讶）、fear（恐惧）、whisper（低语）；仅情绪明显强烈时才填对应情绪，'
        + '平淡/不确定填 neutral；' + ageGuide
        + '只输出严格 JSON：{"lines":[{"i":0,"s":"角色名","e":"情绪","a":"年龄段","t":["特点"]}]}，'
        + 'i 为段落编号，s 为候选角色名之一或"旁白"，e 为情绪枚举，a 为年龄段，t 为特点标签，'
        + '不要输出 JSON 以外的任何内容。'
      : '你是小说朗读的说话人识别器。用户给出候选角色名与编号段落列表，'
        + '判断每个段落的主要说话人：对白段判定说话角色，旁白/叙述/描写/心理活动段一律为"旁白"。'
        + FQ_SPEAKER_SUBJECT_RULES
        + ageGuide
        + '只输出严格 JSON：{"lines":[{"i":0,"s":"角色名","a":"年龄段","t":["特点"]}]}，'
        + 'i 为段落编号，s 为候选角色名之一或"旁白"，a 为年龄段，t 为特点标签，'
        + '不要输出 JSON 以外的任何内容。';
    const ruleBlock: string = extraPrompt.length > 0 ? `\n\n${extraPrompt}` : '';
    const userPrompt: string =
      `候选角色：${roleNames.join('、')}\n\n段落：\n${lines.join('\n')}`;
    const content: string =
      await FqVoiceAiAnalyzer.chatCompletion(ai, `${systemPrompt}${ruleBlock}`, userPrompt);
    return FqVoiceAiAnalyzer.parseSpeakerLines(content, paragraphs.length, roleNames);
  }

  /** 请求 chat/completions（失败重试一次）。 */
  private static async chatCompletion(ai: FqVoiceAiConfig, systemPrompt: string,
    userPrompt: string): Promise<string> {
    let lastError: Error = new Error('AI 识别失败');
    for (let attempt: number = 0; attempt < 2; attempt++) {
      try {
        return await FqVoiceAiAnalyzer.requestOnce(ai, systemPrompt, userPrompt);
      } catch (error) {
        lastError = error instanceof Error ? error : new Error('AI 识别失败');
      }
    }
    throw lastError;
  }

  /** 在线识别连通性测试：发一条极小对话请求，验证接口地址/密钥/模型可用。 */
  public static async testConnection(ai: FqVoiceAiConfig): Promise<void> {
    const content: string = await FqVoiceAiAnalyzer.chatCompletion(ai,
      '你是接口连通性测试。', '请只回复：ok');
    if (content.trim().length === 0) {
      throw new Error('AI 接口返回为空');
    }
  }

  /** 对外暴露通用 OpenAI 兼容对话调用（规则 AI 音色分配等复用）。 */
  public static async complete(ai: FqVoiceAiConfig, systemPrompt: string,
    userPrompt: string): Promise<string> {
    return await FqVoiceAiAnalyzer.chatCompletion(ai, systemPrompt, userPrompt);
  }

  private static async requestOnce(ai: FqVoiceAiConfig, systemPrompt: string,
    userPrompt: string): Promise<string> {
    const url: string = FqVoiceAiAnalyzer.completionsUrl(ai.baseUrl);
    const messages: Object[] = [];
    const systemMessage: Record<string, Object> = {
      'role': 'system',
      'content': systemPrompt,
    };
    const userMessage: Record<string, Object> = {
      'role': 'user',
      'content': userPrompt,
    };
    messages.push(systemMessage);
    messages.push(userMessage);
    const body: Record<string, Object> = {
      'model': ai.model.trim(),
      'temperature': 0,
      'messages': messages,
    };
    const client: http.HttpRequest = http.createHttp();
    try {
      const response: http.HttpResponse = await client.request(url, {
        method: http.RequestMethod.POST,
        header: {
          'Content-Type': 'application/json',
          'Authorization': `Bearer ${ai.apiKey.trim()}`,
        },
        extraData: JSON.stringify(body),
        expectDataType: http.HttpDataType.STRING,
        connectTimeout: 15000,
        readTimeout: 90000,
      });
      if (response.responseCode < 200 || response.responseCode >= 300) {
        throw new Error(`AI 接口返回 ${response.responseCode}`);
      }
      const text: string = typeof response.result === 'string' ? response.result : '';
      if (text.length === 0) {
        throw new Error('AI 接口返回为空');
      }
      let root: Record<string, Object> | null = null;
      try {
        root = fqAsRecord(JSON.parse(text));
      } catch (parseError) {
        root = null;
      }
      if (root === null) {
        throw new Error('AI 接口返回不是有效 JSON');
      }
      const choices: Object[] | null = fqAsArray(root['choices']);
      if (choices === null || choices.length === 0) {
        throw new Error('AI 接口返回缺少 choices');
      }
      const choiceRec: Record<string, Object> | null = fqAsRecord(choices[0]);
      const messageRec: Record<string, Object> | null = choiceRec === null
        ? null : fqAsRecord(choiceRec['message']);
      const content: string = messageRec === null ? '' : fqStr(messageRec, 'content');
      if (content.trim().length === 0) {
        throw new Error('AI 接口返回缺少回复内容');
      }
      return content;
    } finally {
      client.destroy();
    }
  }

  /** 兼容 {baseUrl}（含/不含末尾斜杠、已含 /chat/completions）与 /v1 前缀。 */
  private static completionsUrl(baseUrl: string): string {
    const trimmed: string = baseUrl.trim().replace(/\/+$/, '');
    if (trimmed.endsWith('/chat/completions')) {
      return trimmed;
    }
    return `${trimmed}/chat/completions`;
  }

  /** 拉取 OpenAI 兼容模型列表（{base}/models → data[].id，去重保序；本地模型服务选择用）。 */
  public static async listModels(ai: FqVoiceAiConfig): Promise<string[]> {
    const base: string = ai.baseUrl.trim().replace(/\/+$/, '')
      .replace(/\/chat\/completions$/, '');
    const url: string = `${base}/models`;
    const client: http.HttpRequest = http.createHttp();
    try {
      const response: http.HttpResponse = await client.request(url, {
        method: http.RequestMethod.GET,
        header: {
          'Authorization': `Bearer ${ai.apiKey.trim()}`,
        },
        expectDataType: http.HttpDataType.STRING,
        connectTimeout: 8000,
        readTimeout: 15000,
      });
      if (response.responseCode < 200 || response.responseCode >= 300) {
        throw new Error(`模型接口返回 ${response.responseCode}`);
      }
      const text: string = typeof response.result === 'string' ? response.result : '';
      if (text.length === 0) {
        throw new Error('模型接口返回为空');
      }
      let root: Record<string, Object> | null = null;
      try {
        root = fqAsRecord(JSON.parse(text));
      } catch (parseError) {
        root = null;
      }
      if (root === null) {
        throw new Error('模型接口返回不是有效 JSON');
      }
      const data: Object[] | null = fqAsArray(root['data']);
      if (data === null) {
        throw new Error('模型接口返回缺少模型列表');
      }
      const models: string[] = [];
      for (const item of data) {
        const rec: Record<string, Object> | null = fqAsRecord(item);
        if (rec === null) {
          continue;
        }
        const id: string = fqStr(rec, 'id').trim();
        if (id.length > 0 && models.indexOf(id) < 0) {
          models.push(id);
        }
      }
      return models;
    } finally {
      client.destroy();
    }
  }

  /** 解析标签字段（支持字符串数组或逗号/顿号分隔字符串），钳制条数与长度。 */
  private static recordTags(raw: Object | undefined): string[] {
    const values: string[] = [];
    if (raw === undefined) {
      return values;
    }
    const arr: Object[] | null = fqAsArray(raw);
    if (arr !== null) {
      for (const item of arr) {
        if (typeof item === 'string') {
          values.push(item);
        }
      }
    } else if (typeof raw === 'string') {
      for (const part of raw.split(/[，,、\s]+/)) {
        values.push(part);
      }
    }
    return fqTtsVoiceTagsClamp(values);
  }

  /** 解析严格 JSON 回复 → 角色名数组（越界/未识别/非法一律 '旁白'）。 */
  private static parseSpeakerLines(content: string, total: number,
    roleNames: string[]): FqAiSpeakerLine[] {
    const result: FqAiSpeakerLine[] = [];
    for (let i: number = 0; i < total; i++) {
      result.push(new FqAiSpeakerLine('旁白'));
    }
    // 剥离 markdown 代码围栏，取首个 { 到末个 } 的子串
    let jsonText: string = content.replace(/```json/g, '').replace(/```/g, '').trim();
    const firstBrace: number = jsonText.indexOf('{');
    const lastBrace: number = jsonText.lastIndexOf('}');
    if (firstBrace < 0 || lastBrace <= firstBrace) {
      return result;
    }
    jsonText = jsonText.substring(firstBrace, lastBrace + 1);
    let root: Record<string, Object> | null = null;
    try {
      root = fqAsRecord(JSON.parse(jsonText));
    } catch (parseError) {
      root = null;
    }
    if (root === null) {
      return result;
    }
    const lines: Object[] | null = fqAsArray(root['lines']);
    if (lines === null) {
      return result;
    }
    for (const lineItem of lines) {
      const lineRec: Record<string, Object> | null = fqAsRecord(lineItem);
      if (lineRec === null) {
        continue;
      }
      const indexRaw: Object | undefined = lineRec['i'];
      const name: string = fqStr(lineRec, 's').trim();
      if (typeof indexRaw !== 'number' || !Number.isInteger(indexRaw)
        || indexRaw < 0 || indexRaw >= total || name.length === 0) {
        continue;
      }
      if (name === '旁白' || name === 'narrator' || roleNames.indexOf(name) >= 0) {
        const isNarrator: boolean = name === '旁白' || name === 'narrator';
        const emotion: string = isNarrator ? '' : fqNormalizeEmotion(fqStr(lineRec, 'e'));
        const age: string = isNarrator ? '' : fqNormalizeAgeHint(fqStr(lineRec, 'a'));
        const tags: string[] = isNarrator ? [] : FqVoiceAiAnalyzer.recordTags(lineRec['t']);
        result[indexRaw] = new FqAiSpeakerLine(name === 'narrator' ? '旁白' : name, emotion,
          age, tags);
      }
    }
    return result;
  }
}

/** 端侧说话人识别引擎（Qwen3-4B via libfqllm_napi）常量。 */
/** 每批基础组数（滑窗合并的起步切片，对齐旧固定 10 组切片）。 */
const FQ_VOICE_LLM_BATCH_BASE: number = 10;
/** 滑窗合并后单批组数上限。 */
const FQ_VOICE_LLM_BATCH_MAX: number = 16;
/** 单批输出 token 基线（10 条 JSON 记录余量）。 */
const FQ_VOICE_LLM_MAX_NEW_TOKENS: number = 256;
/** 单批输出 token 上限（合并批随组数线性放大封顶）。 */
const FQ_VOICE_LLM_MAX_NEW_TOKENS_CAP: number = 512;
/** 上下文窗口：首批组前段数。 */
const FQ_VOICE_LLM_WINDOW_BEFORE: number = 6;
/** 上下文窗口：末批组后段数（不含）。 */
const FQ_VOICE_LLM_WINDOW_AFTER: number = 3;
/** 窗口字符上限（超长裁头，保留靠近对白的尾部）。 */
const FQ_VOICE_LLM_WINDOW_CHARS: number = 2000;
/** 单条对白截断长度。 */
const FQ_VOICE_LLM_QUOTE_CHARS: number = 120;
/** 会话空闲销毁间隔（释放约 2.9GB 推理内存）。 */
const FQ_VOICE_LLM_IDLE_DESTROY_MS: number = 3 * 60 * 1000;

/**
 * 端侧说话人识别引擎：L1 规则先出结果（同步开播），仅对规则未归属的
 * 引号组分批（基础 10 组/批，相邻窗口重叠时滑窗合并至 ≤16 组/批 + 前后段落窗口）
 * 喂 Qwen3-4B 批处理 JSON 模式归属，输出 [{"id":N,"speaker":"名或旁白"}]；
 * 名字命中方案角色 → 归属，「旁白」（音效/系统音等）→ narratorForced 恒旁白
 * （防随机池误配音色），未命中/解析失败保持 L1；会话惰性创建 + 批间 reset +
 * 空闲 3 分钟自动销毁。
 */
export class FqVoiceLlmAttributor {
  private static sessionId: number = -1;
  private static idleTimer: number = -1;
  private static chain: Promise<void> = Promise.resolve();

  /** 端侧增强标注（全章串行；模型未下载/无角色/推理失败抛错，调用方回退 L1）。 */
  public static enhanceRuns(text: string, cast: FqVoiceCast,
    context: common.Context, emotionEnabled: boolean = false,
    extraPrompt: string = ''): Promise<FqSpeakerRun[]> {
    const task: Promise<FqSpeakerRun[]> = FqVoiceLlmAttributor.chain
      .then((): Promise<FqSpeakerRun[]> =>
        FqVoiceLlmAttributor.doEnhance(text, cast, context, emotionEnabled, extraPrompt));
    FqVoiceLlmAttributor.chain = task.then((): void => {}, (): void => {});
    return task;
  }

  /**
   * 共享端侧推理（角色发现等其它场景复用同一会话）：串行排队 + 惰性创建 + 空闲销毁。
   * 严禁另外 createSession 第二份 4B 模型——两份会话叠加会触发系统
   * RSS_THRESHOLD_KILLER 直接杀进程（无 JS 日志，表现为闪退）。
   */
  public static runText(context: common.Context, prompt: string,
    maxTokens: number): Promise<string> {
    const tEnqueue: number = Date.now();
    const task: Promise<string> = FqVoiceLlmAttributor.chain
      .then((): Promise<string> =>
        FqVoiceLlmAttributor.doRunText(context, prompt, maxTokens, tEnqueue));
    FqVoiceLlmAttributor.chain = task.then((): void => {}, (): void => {});
    return task;
  }

  /** 立即释放端侧会话（角色识别结束后调用，回收约 2.9GB）。 */
  public static releaseSession(): void {
    FqVoiceLlmAttributor.destroySessionNow();
  }

  /** 延迟释放端侧会话（保留一小段时间热复用，超时自动销毁回收内存）。 */
  public static releaseSessionDelayed(ms: number): void {
    if (FqVoiceLlmAttributor.sessionId < 0) {
      return;
    }
    FqVoiceLlmAttributor.clearIdleTimer();
    FqVoiceLlmAttributor.idleTimer = setTimeout((): void => {
      FqVoiceLlmAttributor.idleTimer = -1;
      FqVoiceLlmAttributor.destroySessionNow();
    }, Math.max(1000, ms));
  }

  private static async doRunText(context: common.Context, prompt: string,
    maxTokens: number, tEnqueue: number): Promise<string> {
    FqVoiceLlmAttributor.clearIdleTimer();
    try {
      const tStart: number = Date.now();
      const queueMs: number = tStart - tEnqueue;
      const warm: boolean = FqVoiceLlmAttributor.sessionId >= 0;
      const sessionId: number = await FqVoiceLlmAttributor.ensureSession(context);
      reset(sessionId);
      const tSubmit: number = Date.now();
      const ensureMs: number = tSubmit - tStart;
      const result: FqLlmResult = await submit(sessionId, prompt, maxTokens);
      hilog.info(0x0001, TAG,
        'voice llm run promptTok=%{public}d genTok=%{public}d loadMs=%{public}d prefillMs=%{public}d decodeMs=%{public}d status=%{public}d queueMs=%{public}d warm=%{public}s ensureMs=%{public}d submitMs=%{public}d',
        result.promptLen, result.genLen, Math.round(result.loadUs / 1000),
        Math.round(result.prefillUs / 1000), Math.round(result.decodeUs / 1000),
        result.status, queueMs, warm ? 'yes' : 'no', ensureMs,
        Date.now() - tSubmit);
      if (result.status === 4 || result.status === 5) {
        throw new Error('端侧识别推理失败');
      }
      const text: string = result.text.trim();
      if (text.length === 0) {
        throw new Error('端侧识别未返回内容');
      }
      return text;
    } finally {
      FqVoiceLlmAttributor.scheduleIdleDestroy();
    }
  }

  private static async doEnhance(text: string, cast: FqVoiceCast,
    context: common.Context, emotionEnabled: boolean = false,
    extraPrompt: string = ''): Promise<FqSpeakerRun[]> {
    const tokenized: FqVoiceTokenized | null = FqVoiceAnnotator.annotateGroups(text, cast);
    if (tokenized === null) {
      return [];
    }
    const groups: FqVoiceGroup[] = tokenized.groups;
    const roleNames: string[] = [];
    for (const role of cast.roles) {
      const label: string = FqVoiceLlmAttributor.roleLabel(role);
      if (label.length > 0) {
        roleNames.push(label);
      }
    }
    // 仅规则未归属的组进批（blocked 复数拦截组保持旁白）
    const pending: FqVoiceGroup[] = [];
    for (const group of groups) {
      if (group.speaker === '' && !group.blocked && !group.narratorForced) {
        pending.push(group);
      }
    }
    if (roleNames.length === 0 || pending.length === 0) {
      FqVoiceAnnotator.applyRandomPool(groups, cast);
      return FqVoiceAnnotator.runsFromSegments(tokenized.segments, groups);
    }
    const paragraphs: FqVoiceParagraph[] = FqVoiceAnnotator.buildParagraphs(text);
    FqVoiceLlmAttributor.clearIdleTimer();
    let applied: number = 0;
    try {
      const sessionId: number = await FqVoiceLlmAttributor.ensureSession(context);
      const t0: number = Date.now();
      let batches: number = 0;
      let prefillTok: number = 0;
      let prefillMs: number = 0;
      let decodeTok: number = 0;
      let decodeMs: number = 0;
      let index: number = 0;
      while (index < pending.length) {
        const batch: FqVoiceGroup[] =
          FqVoiceLlmAttributor.packBatch(paragraphs, pending, index);
        const prompt: string =
          FqVoiceLlmAttributor.buildPrompt(text, paragraphs, batch, roleNames, emotionEnabled, extraPrompt);
        reset(sessionId);
        const result: FqLlmResult = await submit(sessionId, prompt,
          FqVoiceLlmAttributor.maxTokensFor(batch.length));
        if (result.status === 4) {
          throw new Error('端侧识别推理失败');
        }
        if (result.status === 2) {
          hilog.warn(0x0001, TAG,
            `voice llm batch hit max new tokens: ${batch.length} groups`);
        }
        batches += 1;
        prefillTok += result.promptLen;
        prefillMs += Math.round(result.prefillUs / 1000);
        decodeTok += result.genLen;
        decodeMs += Math.round(result.decodeUs / 1000);
        applied += FqVoiceLlmAttributor.applyBatch(batch, result.text, cast,
          emotionEnabled);
        index += batch.length;
      }
      hilog.info(0x0001, TAG,
        `voice llm attributed: ${applied}/${pending.length} groups, batches=${batches}, `
        + `prefill=${prefillTok}tok/${prefillMs}ms, decode=${decodeTok}tok/${decodeMs}ms, `
        + `${Date.now() - t0}ms`);
    } catch (error) {
      // 失败释放会话（多为加载/内存问题），调用方回退 L1 结果
      FqVoiceLlmAttributor.destroySessionNow();
      const message: string = error instanceof Error ? error.message : '端侧识别失败';
      throw new Error(message);
    } finally {
      FqVoiceLlmAttributor.scheduleIdleDestroy();
    }
    FqVoiceLlmAttributor.applyNamedPool(groups, cast);
    FqVoiceAnnotator.applyRandomPool(groups, cast);
    return FqVoiceAnnotator.runsFromSegments(tokenized.segments, groups);
  }

  /** LLM 识别但未配置角色的说话人：同名对白组共用同一池音色（按性别优先
   *  匹配，不同名字尽量错开引擎）；池空保持未归属（旁白朗读）。 */
  private static applyNamedPool(groups: FqVoiceGroup[], cast: FqVoiceCast): void {
    const all: FqVoicePoolItem[] = fqEffectiveVoicePool(cast);
    if (all.length === 0) {
      return;
    }
    const pool: FqVoicePoolItem[] = [];
    for (const item of all) {
      if (item.reservedBy.length === 0 && !fqEngineBoundByRole(cast, item.engineId)) {
        pool.push(item);
      }
    }
    if (pool.length === 0) {
      return;
    }
    const assigned: Map<string, string> = new Map<string, string>();
    const usedEngines: Set<string> = new Set<string>();
    for (const group of groups) {
      if (group.llmName.length === 0 || group.speaker !== ''
        || group.blocked || group.narratorForced) {
        continue;
      }
      let roleId: string = assigned.get(group.llmName) ?? '';
      if (roleId.length === 0) {
        let candidates: FqVoicePoolItem[] = fqVoicePoolCandidates(pool, group.genderHint,
          group.ageHint, group.tagsHint);
        if (candidates.length > 1) {
          const fresh: FqVoicePoolItem[] = [];
          for (const item of candidates) {
            if (!usedEngines.has(item.engineId)) {
              fresh.push(item);
            }
          }
          if (fresh.length > 0) {
            candidates = fresh;
          }
        }
        const picked: FqVoicePoolItem =
          candidates[Math.floor(Math.random() * candidates.length)];
        roleId = FQ_VOICE_POOL_PREFIX + picked.engineId;
        usedEngines.add(picked.engineId);
        assigned.set(group.llmName, roleId);
      }
      group.speaker = roleId;
    }
  }

  /** 会话惰性创建（模型已下载才允许；真机整堆载入约 22.7s 计入首次 submit）。 */
  private static async ensureSession(context: common.Context): Promise<number> {
    if (FqVoiceLlmAttributor.sessionId >= 0) {
      return FqVoiceLlmAttributor.sessionId;
    }
    const installed: boolean = await FqLlmModel.isInstalled(context, FQ_LLM_MODEL_QWEN3_4B);
    if (!installed) {
      throw new Error('端侧识别模型未下载');
    }
    const dir: string = await FqLlmModel.modelDir(context, FQ_LLM_MODEL_QWEN3_4B);
    const sessionId: number = createSession(dir);
    if (sessionId < 0) {
      throw new Error('端侧识别会话创建失败');
    }
    FqVoiceLlmAttributor.sessionId = sessionId;
    return sessionId;
  }

  /** 滑窗合并打包：起步切 FQ_VOICE_LLM_BATCH_BASE 组（对齐旧固定切片，允许窗口
   *  裁尾），随后逐组扩展——合并窗口不超上限才并入（相邻批窗口高度重叠时合并，
   *  少喂重复上下文省 prefill），单批组数封顶 FQ_VOICE_LLM_BATCH_MAX。 */
  private static packBatch(paragraphs: FqVoiceParagraph[], pending: FqVoiceGroup[],
    from: number): FqVoiceGroup[] {
    const end: number = Math.min(pending.length, from + FQ_VOICE_LLM_BATCH_BASE);
    const batch: FqVoiceGroup[] = pending.slice(from, end);
    let next: number = end;
    while (next < pending.length && batch.length < FQ_VOICE_LLM_BATCH_MAX) {
      const candidate: FqVoiceGroup = pending[next];
      const merged: string = FqVoiceLlmAttributor.windowText(paragraphs,
        batch[0].openPara - FQ_VOICE_LLM_WINDOW_BEFORE,
        candidate.closePara + FQ_VOICE_LLM_WINDOW_AFTER);
      if (merged.length > FQ_VOICE_LLM_WINDOW_CHARS) {
        break;
      }
      batch.push(candidate);
      next += 1;
    }
    return batch;
  }

  /** 单批输出 token 上限：10 组基线 256，随合并批组数线性放大，封顶 512。 */
  private static maxTokensFor(count: number): number {
    const scaled: number =
      Math.round(FQ_VOICE_LLM_MAX_NEW_TOKENS * count / FQ_VOICE_LLM_BATCH_BASE);
    return Math.min(FQ_VOICE_LLM_MAX_NEW_TOKENS_CAP,
      Math.max(FQ_VOICE_LLM_MAX_NEW_TOKENS, scaled));
  }

  /** 窗口文本：段落 [from, to) trim 后空格连接（buildPrompt/packBatch 共用）。 */
  private static windowText(paragraphs: FqVoiceParagraph[], from: number,
    to: number): string {
    const start: number = Math.max(0, from);
    const stop: number = Math.min(paragraphs.length, to);
    const parts: string[] = [];
    for (let p: number = start; p < stop; p++) {
      const content: string = paragraphs[p].content.trim();
      if (content.length > 0) {
        parts.push(content);
      }
    }
    return parts.join(' ');
  }

  /** 批处理 prompt：单行指令 + 已知角色 + 命名/旁白规则 + 窗口片段 + 编号对白列表。 */
  private static buildPrompt(text: string, paragraphs: FqVoiceParagraph[],
    batch: FqVoiceGroup[], roleNames: string[], emotionEnabled: boolean = false,
    extraPrompt: string = ''): string {
    const first: FqVoiceGroup = batch[0];
    const last: FqVoiceGroup = batch[batch.length - 1];
    const fullWindow: string = FqVoiceLlmAttributor.windowText(paragraphs,
      first.openPara - FQ_VOICE_LLM_WINDOW_BEFORE,
      last.closePara + FQ_VOICE_LLM_WINDOW_AFTER);
    let windowText: string = fullWindow;
    if (windowText.length > FQ_VOICE_LLM_WINDOW_CHARS) {
      windowText = windowText.substring(windowText.length - FQ_VOICE_LLM_WINDOW_CHARS);
    }
    const quoteParts: string[] = [];
    for (let i: number = 0; i < batch.length; i++) {
      const quote: string = text.substring(batch[i].start, batch[i].end);
      const clipped: string = quote.length > FQ_VOICE_LLM_QUOTE_CHARS
        ? quote.substring(0, FQ_VOICE_LLM_QUOTE_CHARS) : quote;
      quoteParts.push(`${i + 1}. ${clipped}`);
    }
    const ageRule: string = 'age为说话人年龄段（child 孩童/小孩/儿童、young 少女/青年/少年/姑娘、'
      + 'middle 中年/大叔/大婶、elder 老者/老人/老翁/老妇），无法判断省略；'
      + 'tags为说话人特点标签数组（如 沉稳/甜美/威严/活泼/磁性/播音腔，1~3个），无法判断省略；';
    const outputRule: string = emotionEnabled
      ? '输出要求：只输出一个JSON数组，不要输出任何其他文字，'
        + '格式[{"id":1,"speaker":"名字或旁白","gender":"男或女","age":"年龄段","tags":["特点"],"emotion":"情绪"}]，'
        + 'id与对白列表编号一致，gender为该说话人的性别（男或女），' + ageRule
        + 'emotion为这句对白的情绪：neutral（平静）、angry（愤怒）、sad（悲伤）、happy（高兴）、'
        + 'surprised（惊讶）、fear（恐惧）、whisper（低语）；'
        + '仅当情绪明显强烈时才填 emotion，平淡/不确定可省略或填 neutral；'
        + '旁白或无法判断时省略 gender、age、tags 与 emotion 字段。'
      : '输出要求：只输出一个JSON数组，不要输出任何其他文字，'
        + '格式[{"id":1,"speaker":"名字或旁白","gender":"男或女","age":"年龄段","tags":["特点"]}]，'
        + 'id与对白列表编号一致，gender为该说话人的性别（男或女），' + ageRule
        + '旁白或无法判断时省略gender、age、tags字段。';
    return `根据小说上下文判断对白列表中每条引号内容的说话人。已知主要角色：${roleNames.join('、')}。`
      + '规则：拟声音效（如"砰砰砰！""啪嗒。"）、短信提示音、屏幕/工牌/日期文字、电梯语音、'
      + '原文引用的词语，说话人是"旁白"；短信内容按发短信的人；结合动作描写、称呼、对话轮替判断；'
      + FQ_SPEAKER_SUBJECT_RULES
      + '不在已知角色中的人物按正文称呼原样输出名字，并判断其性别、年龄段与特点。'
      + (extraPrompt.length > 0 ? `\n${extraPrompt}` : '')
      + outputRule
      + `小说片段：${windowText} 对白列表：${quoteParts.join(' ')}`;
  }

  /** 解析单批 JSON 结果写回组：名字命中方案角色 → 归属；「旁白」→ narratorForced；
   *  未命中/解析失败保持 L1。返回成功写回条数。 */
  private static applyBatch(batch: FqVoiceGroup[], content: string,
    cast: FqVoiceCast, emotionEnabled: boolean = false): number {
    const cleaned: string = content.replace(/```json/g, '').replace(/```/g, '').trim();
    const start: number = cleaned.indexOf('[');
    const end: number = cleaned.lastIndexOf(']');
    if (start < 0 || end <= start) {
      return 0;
    }
    let parsed: Object | null = null;
    try {
      parsed = JSON.parse(cleaned.substring(start, end + 1));
    } catch (error) {
      parsed = null;
    }
    const arr: Object[] | null = fqAsArray(parsed);
    if (arr === null) {
      return 0;
    }
    let applied: number = 0;
    for (const item of arr) {
      const rec: Record<string, Object> | null = fqAsRecord(item);
      if (rec === null) {
        continue;
      }
      const idRaw: Object | undefined = rec['id'];
      const speaker: string = fqStr(rec, 'speaker').trim();
      if (typeof idRaw !== 'number' || !Number.isInteger(idRaw)
        || idRaw < 1 || idRaw > batch.length || speaker.length === 0) {
        continue;
      }
      const group: FqVoiceGroup = batch[idRaw - 1];
      if (speaker.indexOf('旁白') >= 0 || speaker === 'narrator') {
        group.narratorForced = true;
        applied += 1;
        continue;
      }
      const roleId: string = FqVoiceLlmAttributor.resolveRoleId(speaker, cast);
      const emotion: string = emotionEnabled
        ? fqNormalizeEmotion(fqStr(rec, 'emotion')) : '';
      const age: string = fqNormalizeAgeHint(fqStr(rec, 'age'));
      const tags: string[] = FqVoiceLlmAttributor.recordTags(rec['tags']);
      if (roleId.length > 0) {
        group.speaker = roleId;
        if (emotion.length > 0 && emotion !== 'neutral') {
          group.emotion = emotion;
        }
        const matchedRole: FqVoiceRole | null = cast.findRole(roleId);
        if (matchedRole !== null) {
          if (matchedRole.age.length === 0 && age.length > 0) {
            matchedRole.age = age;
          }
          if (matchedRole.tags.length === 0 && tags.length > 0) {
            matchedRole.tags = tags.slice();
          }
        }
        applied += 1;
        continue;
      }
      // 未命中方案角色：记录称呼/性别/年龄段/特点（随机池同名一致、按属性匹配音色）
      group.llmName = speaker;
      if (emotion.length > 0 && emotion !== 'neutral') {
        group.emotion = emotion;
      }
      const gender: string = FqVoiceLlmAttributor.parseGender(fqStr(rec, 'gender'));
      if (gender.length > 0) {
        group.genderHint = gender;
      }
      if (age.length > 0) {
        group.ageHint = age;
      }
      if (tags.length > 0) {
        group.tagsHint = tags;
      }
      applied += 1;
    }
    return applied;
  }

  /** 解析标签字段（支持字符串数组或逗号/顿号分隔字符串），钳制条数与长度。 */
  private static recordTags(raw: Object | undefined): string[] {
    const values: string[] = [];
    if (raw === undefined) {
      return values;
    }
    const arr: Object[] | null = fqAsArray(raw);
    if (arr !== null) {
      for (const item of arr) {
        if (typeof item === 'string') {
          values.push(item);
        }
      }
    } else if (typeof raw === 'string') {
      for (const part of raw.split(/[，,、\s]+/)) {
        values.push(part);
      }
    }
    return fqTtsVoiceTagsClamp(values);
  }

  /** LLM 输出性别字段 → male/female（男/male/m → male，女/female/f → female）。 */
  private static parseGender(raw: string): string {
    const trimmed: string = raw.trim();
    if (trimmed.length === 0) {
      return '';
    }
    if (trimmed.indexOf('男') >= 0 || trimmed === 'male' || trimmed === 'm') {
      return 'male';
    }
    if (trimmed.indexOf('女') >= 0 || trimmed === 'female' || trimmed === 'f') {
      return 'female';
    }
    return '';
  }

  /** AI 输出名 → 角色 id：任一称呼精确匹配，回落包含匹配（输出夹带称呼/修饰）。 */
  private static resolveRoleId(speaker: string, cast: FqVoiceCast): string {
    const exact: string = FqVoiceAnnotator.roleIdByName(cast, speaker);
    if (exact.length > 0) {
      return exact;
    }
    for (const role of cast.roles) {
      for (const alias of FqVoiceAnnotator.roleAliases(role)) {
        if (alias.length > 0 && speaker.indexOf(alias) >= 0) {
          return role.id;
        }
      }
    }
    return '';
  }

  /** prompt 内角色展示：主名（也称别名1、别名2）；无称呼返回 ''。 */
  private static roleLabel(role: FqVoiceRole): string {
    const aliases: string[] = FqVoiceAnnotator.roleAliases(role);
    if (aliases.length === 0) {
      return '';
    }
    if (aliases.length === 1) {
      return aliases[0];
    }
    return `${aliases[0]}（也称${aliases.slice(1).join('、')}）`;
  }

  private static clearIdleTimer(): void {
    if (FqVoiceLlmAttributor.idleTimer >= 0) {
      clearTimeout(FqVoiceLlmAttributor.idleTimer);
      FqVoiceLlmAttributor.idleTimer = -1;
    }
  }

  private static scheduleIdleDestroy(): void {
    FqVoiceLlmAttributor.clearIdleTimer();
    FqVoiceLlmAttributor.idleTimer = setTimeout((): void => {
      FqVoiceLlmAttributor.idleTimer = -1;
      FqVoiceLlmAttributor.destroySessionNow();
    }, FQ_VOICE_LLM_IDLE_DESTROY_MS);
  }

  private static destroySessionNow(): void {
    if (FqVoiceLlmAttributor.sessionId >= 0) {
      destroySession(FqVoiceLlmAttributor.sessionId);
      FqVoiceLlmAttributor.sessionId = -1;
      hilog.info(0x0001, TAG, 'voice llm session destroyed (idle)');
    }
  }
}
