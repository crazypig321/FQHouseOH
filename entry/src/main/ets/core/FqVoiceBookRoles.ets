/**
 * 分角色朗读 P1：按书自动发现角色（识别 → 缓存 → 可编辑）。
 *
 * 两段式（P0 优化）：
 * - 本地预处理（零模型成本）：扫 8 章正文，用说话动词正则统计候选名对白次数 / 性别线索 /
 *   证据片段（≤120 字），产出候选表 + 证据；按章聚合后可增量续扫；
 * - 端侧 / 在线模型只做「候选表 + 证据」的小推理（约 2k token，单次调用）：
 *   合并同一人不同称呼、补漏、判性别；输出不再要 importance/quote；
 * - 合并：别名并集 / 包含式别名合并、性别多数投票（模型 2 票 + 本地线索票）、
 *   重要度取本地对白次数、名字必须原文命中（防幻觉）、JSON 容错 + 一次重试；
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
  FqVoicePoolItem,
  FqVoiceRole,
  FQ_VOICE_NAME_MAX,
  FQ_VOICE_ROLE_MAX,
  fqNormalizeAgeHint,
} from './FqVoiceCast';
import { fqTtsVoiceAgeClamp, fqTtsVoiceTagsClamp } from './FqHttpTts';
import { FqVoiceRuleStore, fqAssignVoiceEnginesWithRule } from './FqVoiceAiRules';
import { fqAsArray, fqAsRecord, fqParseObject, fqStr } from './FqJson';
import { fqStoreBus } from './FqStoreBus';
import { FqAppSettingsStore } from './FqAppSettingsStore';
import { fqDetailCacheGet } from './FqDetailCache';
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
const PROMPT_VERSION: number = 6;
/** 本地统计章节数（只抽取证据，不整章喂模型）。 */
const SAMPLE_CHAPTERS: number = 8;
/** 多读的候选章数（用来按对白密度筛掉无对白章，如序/说明章）。 */
const READ_EXTRA: number = 2;
/** 单章最多扫描字符数（防超长章拖慢本地正则）。 */
const CHAPTER_SCAN_CHARS: number = 60000;
/** 送入模型的候选表上限。 */
const CANDIDATE_TABLE_MAX: number = 15;
/** 送入模型的证据片段数上限。 */
const EVIDENCE_MAX: number = 8;
/** 候选统计持久化上限（按对白次数）。 */
const STAT_MAX: number = 40;
/** 统计里保存的证据片段长度。 */
const STAT_QUOTE_CHARS: number = 80;
/** 识别结束后端侧会话保留时长（热复用省冷加载；超时自动销毁回收内存）。 */
const SCAN_SESSION_WARM_MS: number = 60000;
/** 角色产出低于此数（且还有未读章）→ 自动再换一批章节二次采样（P2）。 */
const LOW_ROLE_MIN: number = 3;
/** 端侧单次输出 token 上限（只输出 11 个角色的 name/aliases/gender，约 300 token 足够）。 */
const LOCAL_MAX_NEW_TOKENS: number = 512;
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

/** 泛称类别名黑名单（模型常把这类词当年别名，单独作为称呼无法区分角色）。 */
const GENERIC_ALIASES: string[] = [
  '师兄', '师姐', '师弟', '师妹', '长老', '大人', '前辈', '道友', '师兄妹', '掌门',
  '师傅', '师父', '老师', '公子', '小姐', '姑娘', '少爷', '夫人', '老爷', '大叔',
  '大哥', '大姐', '兄弟', '兄台', '阁下', '殿下', '陛下', '将军', '先生', '女士',
];

/** 可跳过的非正文章节标题关键字（序/公告/感言等无对白章节不抽样）。 */
const SKIP_TITLE_WORDS: string[] = [
  '序言', '序章', '楔子', '前言', '简介', '内容简介', '目录', '感言', '请假',
  '公告', '上架', '完本', '通知', '更新说明',
];

/** 性别线索词（男）。 */
const MALE_HINT_WORDS: string[] = [
  '公子', '少爷', '王爷', '世子', '少年', '男子', '老者', '老头', '先生', '大叔',
  '大哥', '老大', '兄弟', '兄长', '师兄', '师弟', '师傅', '师父', '爹', '父亲',
  '皇帝', '太子', '将军', '王爷', '夫君', '相公',
];

/** 性别线索词（女）。 */
const FEMALE_HINT_WORDS: string[] = [
  '姑娘', '小姐', '夫人', '太太', '婆婆', '阿姨', '姐姐', '妹妹', '少女', '女子',
  '妇女', '师娘', '师姐', '师妹', '皇后', '公主', '妃', '娘', '母亲', '娘子',
];

/** 说话动词正则（比旧版扩充：叹/吼/叫/低语/追问/回答等，提升本地召回）。 */
const ROLE_VERB_RE: RegExp =
  /([\u4e00-\u9fa5]{2,4}?)(?:说道|说|道|问道|问|喊道|喊|笑道|笑|骂道|骂|答道|答|叹道|叹|冷哼|哼|怒吼|吼|叫道|叫|低声道|低声说|沉声道|沉声说|喃喃道|喃喃说|开口|追问|反问|回答|解释|补充|插话|接口)/g;

/** 引号特征（判断段落是否为对白）。 */
const QUOTE_CHAR_RE: RegExp = /[“"「『]/;

/** 冒号式对白说话人（`名字：“……”` / `名字:「……」`，补充没有「说/道」动词的网文排版）。 */
const COLON_SPEAKER_RE: RegExp =
  /(?:^|[。！？!?\s])([\u4e00-\u9fa5]{2,4})[：:]\s*[“"「『]/g;

/** 常见汉语姓氏 + 1~2 字名（兜底找最频繁人名，保证主角不会完全漏掉）。 */
const SURNAME_NAME_RE: RegExp =
  /[赵钱孙李周吴郑王冯陈褚卫蒋沈韩杨朱秦尤许何吕施张孔曹严华金魏陶姜戚谢邹喻柏章云苏潘葛奚范彭郎鲁韦昌马苗凤花方俞任袁柳鲍史唐费廉岑薛雷贺倪汤滕殷罗毕郝邬安常乐于时傅皮卞齐康伍余元卜顾孟平黄和穆萧尹姚邵汪祁毛禹狄米贝明臧计伏成戴谈宋茅庞熊纪舒屈项祝董梁杜阮蓝闵席季麻强贾路娄危江童颜郭梅盛林刁钟徐邱骆高夏蔡田樊胡凌霍虞万支柯管卢莫经房解应宗丁宣邓郁单杭洪包诸左石崔吉龚程邢滑裴陆荣翁惠甄曲家封储靳松井段富巫乌焦巴弓牧隗山谷车侯全秋仲伊宫宁仇栾甘厉戎祖武符刘景詹束龙叶幸司黎薄印宿白怀蒲从鄂索咸赖卓蔺屠蒙池乔阴胥苍闻莘党翟谭贡姬申扶堵冉雍桑桂牛寿通边燕浦尚农温庄晏柴瞿阎充慕连茹习艾鱼容向古易廖居衡步都耿满弘匡国文寇广禄东欧沃利蔚越隆师聂晁融冷辛简饶曾沙鞠须丰巢关查荆红游权盖益桓公][\u4e00-\u9fa5]{1,2}/g;

/** 人名清洗：剥掉前置代词与尾部副词（"他说" / "韩立轻" 这类正则噪音）。 */
const PRONOUN_PREFIXES: string[] = [
  '他们', '她们', '我们', '你们', '咱们', '大家', '众人', '他', '她', '我', '你', '您',
  '它', '这', '那', '其',
];
const NAME_TAIL_TRIM: string = '淡冷轻缓沉低微大声笑怒哼叹';

function fqCleanEvidenceName(raw: string): string {
  let name: string = fqNormalizeName(raw);
  for (const prefix of PRONOUN_PREFIXES) {
    if (name.startsWith(prefix)) {
      name = name.substring(prefix.length);
      break;
    }
  }
  while (name.length > 2 && NAME_TAIL_TRIM.indexOf(name.charAt(name.length - 1)) >= 0) {
    name = name.substring(0, name.length - 1);
  }
  return name;
}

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
  /** 角色年龄段（child/young/middle/elder，空 = 未识别）。 */
  age: string = '';
  /** 角色特点标签（识别输出，用于音色匹配）。 */
  tags: string[] = [];

  constructor(name: string, aliases: string[], gender: string, importance: number,
    quote: string, chapterIndex: number, confidence: number, age: string = '',
    tags: string[] = []) {
    this.name = name;
    this.aliases = aliases;
    this.gender = gender;
    this.importance = importance;
    this.quote = quote;
    this.chapterIndex = chapterIndex;
    this.confidence = confidence;
    this.age = fqTtsVoiceAgeClamp(age);
    this.tags = fqTtsVoiceTagsClamp(tags);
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
    rec['importance'] = this.importance;
    rec['quote'] = this.quote;
    rec['chapterIndex'] = this.chapterIndex;
    rec['confidence'] = this.confidence;
    rec['age'] = this.age;
    rec['tags'] = tagRecords;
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
    const tagInput: string[] = [];
    const rawTags: Object[] | null = fqAsArray(rec['tags']);
    if (rawTags !== null) {
      for (const item of rawTags) {
        if (typeof item === 'string') {
          tagInput.push(item);
        }
      }
    }
    return new FqBookRoleCandidate(name, aliases,
      genderRaw === 'male' || genderRaw === 'female' ? genderRaw : 'unknown',
      Number.isFinite(importance) ? Math.max(0, Math.trunc(importance)) : 0,
      fqStr(rec, 'quote'), Number.isFinite(Number(rec['chapterIndex']))
        ? Math.trunc(Number(rec['chapterIndex'])) : 0,
      Number.isFinite(confidence) ? Math.min(1, Math.max(0, confidence)) : 0.5,
      fqStr(rec, 'age'), tagInput);
  }
}

/** 本地聚合的角色统计（增量识别与重要度计算用；随画像持久化）。 */
export class FqBookRoleStat {
  name: string = '';
  /** 对白线索出现次数（本地正则统计）。 */
  count: number = 0;
  /** 性别线索票数（本地称谓/代词）。 */
  male: number = 0;
  female: number = 0;
  chapterIndex: number = 0;
  /** 证据片段（对白所在段，≤120 字）。 */
  quote: string = '';

  constructor(name: string, count: number, male: number, female: number,
    chapterIndex: number, quote: string) {
    this.name = name;
    this.count = count;
    this.male = male;
    this.female = female;
    this.chapterIndex = chapterIndex;
    this.quote = quote;
  }

  toRecord(): Record<string, Object> {
    const rec: Record<string, Object> = {};
    rec['name'] = this.name;
    rec['count'] = this.count;
    rec['male'] = this.male;
    rec['female'] = this.female;
    rec['chapterIndex'] = this.chapterIndex;
    rec['quote'] = this.quote;
    return rec;
  }

  static fromRecord(rec: Record<string, Object>): FqBookRoleStat | null {
    const name: string = fqStr(rec, 'name').trim();
    if (name.length === 0) {
      return null;
    }
    const num = (v: Object | undefined): number => {
      const n: number = Number(v);
      return Number.isFinite(n) ? Math.max(0, Math.trunc(n)) : 0;
    };
    return new FqBookRoleStat(name, num(rec['count']), num(rec['male']), num(rec['female']),
      num(rec['chapterIndex']), fqStr(rec, 'quote').substring(0, STAT_QUOTE_CHARS));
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
  /** 上次识别总耗时（毫秒；慢设备提示用）。 */
  scanMs: number = 0;
  /** 已统计过的章节下标（增量识别：再次识别只扫新章，全部扫过则重扫）。 */
  analyzedChapters: number[] = [];
  /** 聚合角色统计（本地线索：对白次数 / 性别票 / 证据片段）。 */
  stats: FqBookRoleStat[] = [];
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
    rec['scanMs'] = this.scanMs;
    rec['analyzedChapters'] = this.analyzedChapters;
    const statRecords: Object[] = [];
    for (const stat of this.stats) {
      statRecords.push(stat.toRecord());
    }
    rec['stats'] = statRecords;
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
    const scanMsRaw: number = Number(rec['scanMs']);
    profile.scanMs = Number.isFinite(scanMsRaw) ? Math.max(0, Math.trunc(scanMsRaw)) : 0;
    const rawAnalyzed: Object[] | null = fqAsArray(rec['analyzedChapters']);
    if (rawAnalyzed !== null) {
      for (const item of rawAnalyzed) {
        const index: number = Number(item);
        if (Number.isFinite(index) && index >= 0 && profile.analyzedChapters.indexOf(index) < 0) {
          profile.analyzedChapters.push(Math.trunc(index));
        }
      }
    }
    const rawStats: Object[] | null = fqAsArray(rec['stats']);
    if (rawStats !== null) {
      for (const item of rawStats) {
        const statRec: Record<string, Object> | null = fqAsRecord(item);
        if (statRec === null) {
          continue;
        }
        const stat: FqBookRoleStat | null = FqBookRoleStat.fromRecord(statRec);
        if (stat !== null) {
          profile.stats.push(stat);
        }
      }
      if (profile.stats.length > STAT_MAX) {
        profile.stats = profile.stats.slice(0, STAT_MAX);
      }
    }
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

/** 应用目标选择结果：目标方案 + 该方案还被哪些书共用（提示是否复制独立方案）。 */
export class FqBookCastPick {
  cast: FqVoiceCast | null = null;
  /** 除本书外，还绑定到该方案的其他书名（空 = 未共用）。 */
  sharedTitles: string[] = [];
  /** 目标方案是否为本次新建。 */
  created: boolean = false;
}

/** 深拷贝一份方案给本书（新 id/名称；角色与音色池复制，池的占用角色 id 重映射）。 */
export function fqForkCastForBook(source: FqVoiceCast, bookTitle: string): FqVoiceCast | null {
  const title: string = bookTitle.trim().length > 0 ? bookTitle : '本书';
  const cast: FqVoiceCast = new FqVoiceCast(FqVoiceCastStore.newId('cast'),
    `${title} 分角色`, source.narratorEngineId, [], []);
  const idMap: Map<string, string> = new Map<string, string>();
  for (const role of source.roles) {
    const newRoleId: string = FqVoiceCastStore.newId('role');
    idMap.set(role.id, newRoleId);
    cast.roles.push(new FqVoiceRole(newRoleId, role.name, role.engineId, role.gender,
      role.manual, role.age, role.tags));
  }
  for (const item of source.pool) {
    const mapped: string | undefined = item.reservedBy.length > 0
      ? idMap.get(item.reservedBy) : undefined;
    cast.pool.push(new FqVoicePoolItem(item.engineId, item.gender,
      mapped === undefined ? '' : mapped));
  }
  if (!FqVoiceCastStore.put(cast)) {
    return null;
  }
  return cast;
}

/**
 * 为本书挑选应用目标：本书绑定方案 → 画像应用记录 → 新建「书名 分角色」，
 * 绝不复用其它书的方案（全局选中方案不再作为目标）；目标方案仍被其它书绑定时
 * 通过 sharedTitles 提示用户选择「复制独立方案」或「继续共用」。
 */
export function fqPickBookCastTarget(profile: FqBookRoleProfile,
  bookTitle: string): FqBookCastPick {
  const pick: FqBookCastPick = new FqBookCastPick();
  const bookId: string = profile.bookId;
  let targetId: string = FqVoiceCastStore.getBookCastId(bookId);
  if (targetId.length === 0 && profile.appliedCastId.length > 0) {
    targetId = profile.appliedCastId;
  }
  if (targetId.length > 0) {
    const cast: FqVoiceCast | null = FqVoiceCastStore.byId(targetId);
    if (cast !== null) {
      pick.cast = cast;
      const others: string[] = [];
      for (const binding of FqVoiceCastStore.allBindings()) {
        if (binding.castId === cast.id && binding.bookId !== bookId) {
          others.push(binding.bookTitle.length > 0 ? binding.bookTitle : binding.bookId);
        }
      }
      pick.sharedTitles = others;
      return pick;
    }
  }
  const title: string = bookTitle.trim().length > 0 ? bookTitle : '本书';
  const created: FqVoiceCast = new FqVoiceCast(FqVoiceCastStore.newId('cast'),
    `${title} 分角色`, '', [], []);
  if (FqVoiceCastStore.put(created)) {
    pick.cast = created;
    pick.created = true;
  }
  return pick;
}

/** 本书的应用目标方案（兼容旧调用：取 fqPickBookCastTarget 的首选）。 */
export function fqPickBookCast(profile: FqBookRoleProfile, bookTitle: string): FqVoiceCast {
  const pick: FqBookCastPick = fqPickBookCastTarget(profile, bookTitle);
  if (pick.cast !== null) {
    return pick.cast;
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
      if (candidate.age.length > 0) {
        target.age = candidate.age;
      }
      if (candidate.tags.length > 0) {
        target.tags = candidate.tags.slice();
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
      candidate.gender === 'unknown' ? '' : candidate.gender, false, candidate.age,
      candidate.tags));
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
  // 每书一套：应用即把本书绑定到该方案，切书时自动套用
  FqVoiceCastStore.bindBook(profile.bookId, cast.id, profile.bookTitle);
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


/** 异步版应用：规则指定了 AI 分配规则时按规则分配音色，否则走按性别自动分配。 */
export async function fqApplyBookRolesAndAssignAsync(profile: FqBookRoleProfile,
  cast: FqVoiceCast, context: common.Context): Promise<FqBookRoleApplyOutcome> {
  const outcome: FqBookRoleApplyOutcome = new FqBookRoleApplyOutcome();
  outcome.roles = fqApplyBookRolesToCast(profile, cast);
  outcome.voices = await fqAssignVoiceEnginesWithRule(cast, profile.bookId, context);
  if (outcome.voices.hasChanges()) {
    FqVoiceCastStore.put(cast);
  }
  profile.appliedCastId = cast.id;
  profile.autoAssignVersion = FQ_VOICE_ASSIGN_VERSION;
  FqVoiceBookRoleStore.put(profile);
  FqVoiceCastStore.bindBook(profile.bookId, cast.id, profile.bookTitle);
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
  outcome.summary = parts.length > 0 ? parts.join('，') : '方案角色已是最新，无需变更';
  return outcome;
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

function fqIsGenericAlias(name: string): boolean {
  return GENERIC_ALIASES.indexOf(name) >= 0;
}

function fqIsSkippableTitle(title: string): boolean {
  const trimmed: string = title.trim();
  if (trimmed.length === 0) {
    return false;
  }
  for (const word of SKIP_TITLE_WORDS) {
    if (trimmed.indexOf(word) >= 0) {
      return true;
    }
  }
  return trimmed.startsWith('序');
}

/** 段落性别线索票（称谓词 + 他/她；返回 [male, female]）。 */
function fqGenderVotesOf(text: string): number[] {
  let male: number = 0;
  let female: number = 0;
  for (const word of MALE_HINT_WORDS) {
    male += fqCountOf(text, word);
  }
  for (const word of FEMALE_HINT_WORDS) {
    female += fqCountOf(text, word);
  }
  // 代词：她 → 女；他（排除「其他」「他们」）→ 男
  female += fqCountOf(text, '她');
  const heMatches: RegExpMatchArray | null = text.match(/[^其]他(?!们)/g);
  if (heMatches !== null) {
    male += heMatches.length;
  }
  return [male, female];
}

function fqCountOf(text: string, word: string): number {
  if (word.length === 0) {
    return 0;
  }
  let count: number = 0;
  let from: number = 0;
  while (true) {
    const at: number = text.indexOf(word, from);
    if (at < 0) {
      break;
    }
    count += 1;
    from = at + word.length;
  }
  return count;
}

/** 统计里增加一次对白线索（同名累加）。 */
function fqAddStat(stats: Map<string, FqBookRoleStat>, name: string, chapterIndex: number,
  male: number, female: number, snippet: string): void {
  const existing: FqBookRoleStat | undefined = stats.get(name);
  if (existing === undefined) {
    stats.set(name, new FqBookRoleStat(name, 1, male, female, chapterIndex, snippet));
    return;
  }
  existing.count += 1;
  existing.male += male;
  existing.female += female;
  if (existing.quote.length === 0 && snippet.length > 0) {
    existing.quote = snippet;
  }
}

/**
 * 本地抽取单章证据（零模型成本）：
 * 逐段找「人名 + 说话动词」→ 累加对白次数与该段性别线索票，记下含对白段落作为证据片段；
 * 同时把含引号段落收进 corpus（供幻觉校验用）。
 */
function fqAccumulateChapter(text: string, chapterIndex: number,
  stats: Map<string, FqBookRoleStat>, corpus: string[]): void {
  let paragraphs: string[] = text.split(/\n+/);
  // 无换行排版（整章一段）：退化为按句号/问叹号切分，避免整章只计 1 次对白
  if (paragraphs.length <= 2 && text.length > 500) {
    paragraphs = text.split(/[。！？!?]+/);
  }
  for (const rawPara of paragraphs) {
    const para: string = rawPara.trim();
    if (para.length === 0) {
      continue;
    }
    const hasQuote: boolean = QUOTE_CHAR_RE.test(para);
    if (hasQuote && corpus.length < 600) {
      corpus.push(para.length > STAT_QUOTE_CHARS ? para.substring(0, STAT_QUOTE_CHARS) : para);
    }
    ROLE_VERB_RE.lastIndex = 0;
    let match: RegExpExecArray | null = ROLE_VERB_RE.exec(para);
    const names: string[] = [];
    while (match !== null) {
      const name: string = fqCleanEvidenceName(match[1]);
      if (!fqIsStopword(name) && names.indexOf(name) < 0) {
        names.push(name);
      }
      match = ROLE_VERB_RE.exec(para);
    }
    COLON_SPEAKER_RE.lastIndex = 0;
    let colonMatch: RegExpExecArray | null = COLON_SPEAKER_RE.exec(para);
    while (colonMatch !== null) {
      const name: string = fqCleanEvidenceName(colonMatch[1]);
      if (!fqIsStopword(name) && names.indexOf(name) < 0) {
        names.push(name);
      }
      colonMatch = COLON_SPEAKER_RE.exec(para);
    }
    if (names.length === 0) {
      continue;
    }
    const votes: number[] = fqGenderVotesOf(para);
    const snippet: string = para.length > STAT_QUOTE_CHARS
      ? para.substring(0, STAT_QUOTE_CHARS) : para;
    for (const name of names) {
      fqAddStat(stats, name, chapterIndex, votes[0], votes[1], snippet);
    }
  }
}

/** 统计按对白次数降序（同次数按名字稳定排序）。 */
function fqSortedStats(stats: Map<string, FqBookRoleStat>): FqBookRoleStat[] {
  const list: FqBookRoleStat[] = [];
  stats.forEach((stat: FqBookRoleStat): void => {
    list.push(stat);
  });
  list.sort((a: FqBookRoleStat, b: FqBookRoleStat): number => {
    if (b.count !== a.count) {
      return b.count - a.count;
    }
    return a.name < b.name ? -1 : (a.name > b.name ? 1 : 0);
  });
  return list;
}

/** 章节对白段落数（含引号段计数；0 = 无对白章，如序/说明章）。 */
function fqDialogueParagraphCount(text: string): number {
  let paragraphs: string[] = text.split(/\n+/);
  if (paragraphs.length <= 2 && text.length > 500) {
    paragraphs = text.split(/[。！？!?]+/);
  }
  let count: number = 0;
  for (const rawPara of paragraphs) {
    const para: string = rawPara.trim();
    if (para.length > 0 && QUOTE_CHAR_RE.test(para)) {
      count += 1;
    }
  }
  return count;
}

/** 已读候选章（下标 + 正文，密度筛选前暂存）。 */
class FqReadChapter {
  readonly index: number;
  readonly text: string;

  constructor(index: number, text: string) {
    this.index = index;
    this.text = text;
  }
}

/** 单轮 AI 尝试结果（候选 + 模型来源 + 耗时）。 */
class FqAiAttempt {
  candidates: FqBookRoleCandidate[] = [];
  model: string = 'rule';
  aiMs: number = 0;
}


/** 角色中间草稿（模型名集合 + 性别票 + 年龄段/特点）。 */
class FqRoleDraft {
  names: string[] = [];
  male: number = 0;
  female: number = 0;
  age: string = '';
  tags: string[] = [];
}

/** 模型输出的一条角色记录 → 草稿（名字/别名必须原文命中，防幻觉）。 */
function fqDraftFromRecord(rec: Record<string, Object>, corpusText: string,
  statNames: Set<string>): FqRoleDraft | null {
  const name: string = fqNormalizeName(fqStr(rec, 'name'));
  if (name.length < 2 || fqIsStopword(name) || fqIsGenericAlias(name)) {
    return null;
  }
  // 幻觉校验：名字必须出现在本地统计（候选表）或原文证据语料里
  if (!statNames.has(name) && corpusText.length > 0 && corpusText.indexOf(name) < 0) {
    return null;
  }
  const draft: FqRoleDraft = new FqRoleDraft();
  draft.names.push(name);
  const rawAliases: Object[] | null = fqAsArray(rec['aliases'] as Object);
  if (rawAliases !== null) {
    for (const item of rawAliases) {
      if (typeof item !== 'string') {
        continue;
      }
      const alias: string = fqNormalizeName(item);
      if (alias.length < 2 || alias === name || fqIsStopword(alias) || fqIsGenericAlias(alias)) {
        continue;
      }
      if (!statNames.has(alias) && corpusText.length > 0 && corpusText.indexOf(alias) < 0) {
        continue;
      }
      if (draft.names.indexOf(alias) < 0 && draft.names.length <= ALIAS_MAX) {
        draft.names.push(alias);
      }
    }
  }
  const gender: string = fqStr(rec, 'gender').trim();
  // 模型性别判给 2 票（优先于单条本地线索噪音，但多条本地线索可翻盘）
  if (gender === 'male') {
    draft.male += 2;
  } else if (gender === 'female') {
    draft.female += 2;
  }
  draft.age = fqNormalizeAgeHint(fqStr(rec, 'age'));
  const rawTags: Object[] | null = fqAsArray(rec['tags']);
  const tagInput: string[] = [];
  if (rawTags !== null) {
    for (const item of rawTags) {
      if (typeof item === 'string') {
        tagInput.push(item);
      }
    }
  } else if (rec['tags'] !== undefined && typeof rec['tags'] === 'string') {
    for (const part of fqStr(rec, 'tags').split(/[，,、\s]+/)) {
      tagInput.push(part);
    }
  }
  draft.tags = fqTtsVoiceTagsClamp(tagInput);
  return draft;
}

/** 两份草稿性别票是否冲突（一方偏男、另一方偏女）。 */
function fqDraftGenderConflict(a: FqRoleDraft, b: FqRoleDraft): boolean {
  const aMale: boolean = a.male > a.female;
  const aFemale: boolean = a.female > a.male;
  const bMale: boolean = b.male > b.female;
  const bFemale: boolean = b.female > b.male;
  return (aMale && bFemale) || (aFemale && bMale);
}

/** 是否同一人：任一名字精确相同，或一方的名字被另一方包含（长度≥2、差 1 字，
 *  如「唐婉/唐婉儿」；性别冲突不合并，避免「韩立/韩立明」这类误合）。 */
function fqDraftRelated(a: FqRoleDraft, b: FqRoleDraft): boolean {
  for (const na of a.names) {
    for (const nb of b.names) {
      if (na === nb) {
        return true;
      }
      const shorter: string = na.length <= nb.length ? na : nb;
      const longer: string = na.length <= nb.length ? nb : na;
      if (shorter.length >= 2 && longer.length - shorter.length <= 1
        && (longer.startsWith(shorter) || longer.endsWith(shorter))
        && !fqDraftGenderConflict(a, b)) {
        return true;
      }
    }
  }
  return false;
}

/** 合并草稿：别名并集（精确/包含式同人判定），性别票累加。 */
function fqMergeDrafts(list: FqRoleDraft[]): FqRoleDraft[] {
  const merged: FqRoleDraft[] = [];
  for (const incoming of list) {
    let target: FqRoleDraft | null = null;
    for (const existing of merged) {
      if (fqDraftRelated(existing, incoming)) {
        target = existing;
        break;
      }
    }
    if (target === null) {
      merged.push(incoming);
      continue;
    }
    for (const name of incoming.names) {
      if (target.names.indexOf(name) < 0 && target.names.length <= ALIAS_MAX) {
        target.names.push(name);
      }
    }
    target.male += incoming.male;
    target.female += incoming.female;
    if (target.age.length === 0 && incoming.age.length > 0) {
      target.age = incoming.age;
    }
    if (target.tags.length === 0 && incoming.tags.length > 0) {
      target.tags = incoming.tags.slice();
    }
  }
  return merged;
}

/**
 * 校验 + 合并 + 定稿：名字/别名原文命中、别名并集合并、性别多数投票
 * （模型 2 票 + 本地线索票）、重要度取本地对白次数、截 Top 11。
 */
function fqFinalizeRoles(records: Record<string, Object>[], stats: FqBookRoleStat[],
  corpusText: string): FqBookRoleCandidate[] {
  const statByName: Map<string, FqBookRoleStat> = new Map<string, FqBookRoleStat>();
  const statNames: Set<string> = new Set<string>();
  for (const stat of stats) {
    statByName.set(stat.name, stat);
    statNames.add(stat.name);
  }
  const drafts: FqRoleDraft[] = [];
  for (const rec of records) {
    const draft: FqRoleDraft | null = fqDraftFromRecord(rec, corpusText, statNames);
    if (draft !== null) {
      drafts.push(draft);
    }
  }
  const roles: FqBookRoleCandidate[] = [];
  for (const draft of fqMergeDrafts(drafts)) {
    let count: number = 0;
    let male: number = draft.male;
    let female: number = draft.female;
    let best: FqBookRoleStat | null = null;
    for (const name of draft.names) {
      const stat: FqBookRoleStat | undefined = statByName.get(name);
      if (stat === undefined) {
        continue;
      }
      count += stat.count;
      male += stat.male;
      female += stat.female;
      if (best === null || stat.count > best.count) {
        best = stat;
      }
    }
    // 主名取本地对白次数最多的称呼（模型给的 name 只作为候选名与别名保留）
    const canonical: string = best !== null ? best.name : draft.names[0];
    const aliases: string[] = [];
    for (const name of draft.names) {
      if (name !== canonical && aliases.length < ALIAS_MAX) {
        aliases.push(name);
      }
    }
    const gender: string = male > female ? 'male' : (female > male ? 'female' : 'unknown');
    const importance: number = count > 0 ? count : 1;
    const confidence: number = count >= 5 ? 0.9 : (count >= 2 ? 0.75 : 0.5);
    roles.push(new FqBookRoleCandidate(canonical, aliases, gender, importance,
      best !== null ? best.quote : '', best !== null ? best.chapterIndex : 0, confidence,
      draft.age, draft.tags));
  }
  roles.sort((a: FqBookRoleCandidate, b: FqBookRoleCandidate): number =>
    b.importance - a.importance);
  return roles.slice(0, ROLE_LIMIT);
}

/** 确保本地对白次数最高的角色（通常是主角）出现在识别结果中。 */
function fqEnsureTopStatRole(roles: FqBookRoleCandidate[], stats: FqBookRoleStat[]): FqBookRoleCandidate[] {
  if (stats.length === 0) {
    return roles;
  }
  const top: FqBookRoleStat = stats[0];
  for (const role of roles) {
    if (role.name === top.name || role.aliases.indexOf(top.name) >= 0) {
      return roles;
    }
  }
  const gender: string = top.male > top.female ? 'male' : (top.female > top.male ? 'female' : 'unknown');
  const next: FqBookRoleCandidate[] = roles.slice();
  next.push(new FqBookRoleCandidate(top.name, [], gender, top.count, top.quote,
    top.chapterIndex, 0.6));
  next.sort((a: FqBookRoleCandidate, b: FqBookRoleCandidate): number => b.importance - a.importance);
  return next.slice(0, ROLE_LIMIT);
}

/** 角色是否已存在（主名/别名任一命中）。 */
function fqRolePresent(roles: FqBookRoleCandidate[], name: string): boolean {
  for (const role of roles) {
    if (role.name === name || role.aliases.indexOf(name) >= 0) {
      return true;
    }
  }
  return false;
}

/** 把兜底主角并入结果（已有则不重复加）。 */
function fqEnsureFallbackProtagonist(roles: FqBookRoleCandidate[],
  fullText: string): FqBookRoleCandidate[] {
  const protagonist: FqBookRoleCandidate | null = fqFallbackProtagonist(fullText);
  if (protagonist === null || fqRolePresent(roles, protagonist.name)) {
    return roles;
  }
  const next: FqBookRoleCandidate[] = roles.slice();
  next.push(protagonist);
  next.sort((a: FqBookRoleCandidate, b: FqBookRoleCandidate): number => b.importance - a.importance);
  return next.slice(0, ROLE_LIMIT);
}

/** 兜底主角抽取：全文中最频繁的姓氏人名（仅在本地统计与模型均无结果时使用）。 */
function fqFallbackProtagonist(text: string): FqBookRoleCandidate | null {
  if (text.trim().length === 0) {
    return null;
  }
  const counts: Map<string, number> = new Map<string, number>();
  SURNAME_NAME_RE.lastIndex = 0;
  let match: RegExpExecArray | null = SURNAME_NAME_RE.exec(text);
  while (match !== null) {
    const name: string = fqCleanEvidenceName(match[0]);
    if (!fqIsStopword(name) && !fqIsGenericAlias(name)) {
      counts.set(name, (counts.get(name) ?? 0) + 1);
    }
    match = SURNAME_NAME_RE.exec(text);
  }
  let bestName: string = '';
  let bestCount: number = 0;
  counts.forEach((count: number, name: string): void => {
    if (count > bestCount) {
      bestCount = count;
      bestName = name;
    }
  });
  if (bestCount < 3 || bestName.length === 0) {
    return null;
  }
  return new FqBookRoleCandidate(bestName, [], 'unknown', bestCount, '', 0, 0.4);
}

/** 从简介提取最可能的主角名（姓氏人名出现次数最高；不要求出现多次）。 */
function fqProtagonistFromIntro(intro: string): string {
  const trimmed: string = intro.trim();
  if (trimmed.length === 0) {
    return '';
  }
  const counts: Map<string, number> = new Map<string, number>();
  SURNAME_NAME_RE.lastIndex = 0;
  let match: RegExpExecArray | null = SURNAME_NAME_RE.exec(trimmed);
  while (match !== null) {
    const name: string = fqCleanEvidenceName(match[0]);
    if (name.length >= 2 && name.length <= 3 && !fqIsStopword(name) && !fqIsGenericAlias(name)) {
      counts.set(name, (counts.get(name) ?? 0) + 1);
    }
    match = SURNAME_NAME_RE.exec(trimmed);
  }
  let bestName: string = '';
  let bestCount: number = 0;
  counts.forEach((count: number, name: string): void => {
    if (count > bestCount) {
      bestCount = count;
      bestName = name;
    }
  });
  return bestName;
}

/** 简介提取的主角补入结果（须在正文抽样中出现过，避免简介里的出版社/作者等词误判）。 */
function fqEnsureIntroProtagonist(roles: FqBookRoleCandidate[], intro: string,
  fullText: string): FqBookRoleCandidate[] {
  const name: string = fqProtagonistFromIntro(intro);
  if (name.length === 0 || fqRolePresent(roles, name)) {
    return roles;
  }
  if (fullText.length > 0 && fullText.indexOf(name) < 0) {
    return roles;
  }
  const next: FqBookRoleCandidate[] = roles.slice();
  next.push(new FqBookRoleCandidate(name, [], 'unknown', 9999, '', 0, 0.6));
  next.sort((a: FqBookRoleCandidate, b: FqBookRoleCandidate): number => b.importance - a.importance);
  return next.slice(0, ROLE_LIMIT);
}

/** bookId（qimao:xx / shuqi:xx）→ 详情缓存里的简介（扫描入口未带简介时兜底）。 */
function fqDetailIntroOf(bookId: string): string {
  let kind: string = '';
  let rawId: string = bookId;
  if (bookId.startsWith('qimao:')) {
    kind = 'qimao_book';
    rawId = bookId.substring('qimao:'.length);
  } else if (bookId.startsWith('shuqi:')) {
    kind = 'shuqi_book';
    rawId = bookId.substring('shuqi:'.length);
  }
  if (kind.length === 0 || rawId.length === 0) {
    return '';
  }
  const entry = fqDetailCacheGet(kind, rawId);
  return entry !== null ? entry.detail.abstractText : '';
}

/** 无模型兜底：直接按本地统计生成角色（对白次数即重要度）。 */
function fqRolesFromStats(stats: FqBookRoleStat[]): FqBookRoleCandidate[] {
  const roles: FqBookRoleCandidate[] = [];
  for (const stat of stats.slice(0, ROLE_LIMIT)) {
    const gender: string = stat.male > stat.female ? 'male'
      : (stat.female > stat.male ? 'female' : 'unknown');
    roles.push(new FqBookRoleCandidate(stat.name, [], gender, stat.count, stat.quote,
      stat.chapterIndex, 0.4));
  }
  return roles;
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
      Math.max(role.confidence, manual.confidence),
      manual.age.length > 0 ? manual.age : role.age,
      manual.tags.length > 0 ? manual.tags : role.tags));
  }
  return result;
}

/** 提示词：候选表 + 证据片段（约 2k token，模型只做合并/补漏/判性别）。 */
function fqBuildRolePrompt(stats: FqBookRoleStat[], corpus: string[] = [],
  bookIntro: string = '', rulePrompt: string = ''): string {
  const parts: string[] = [];
  parts.push('你是小说角色抽取器。下面给出从多章对白本地统计的【候选角色表】、对应【证据片段】、【对白片段】与【书籍简介】。');
  if (bookIntro.trim().length > 0) {
    const introText: string = bookIntro.trim().length > 1200
      ? bookIntro.trim().substring(0, 1200) : bookIntro.trim();
    parts.push('注意：书籍简介通常会直接点出主角姓名，请优先从简介中确认主角，并确保主角出现在输出 roles 中。');
    parts.push('');
    parts.push('【书籍简介】');
    parts.push(introText);
  }
  parts.push('任务：1) 把同一人的不同称呼归并为主名 + aliases；2) 补上候选表漏掉的有对白角色（可从对白片段中的称呼/上下文找出）；'
    + '3) 判断每个角色性别；4) 排除旁白/拟声词/泛称。');
  parts.push('重点：主角（第一主角）必须识别出来，不得遗漏；即使候选表稀疏或只有 1 个名字，也要结合对白线索与书名/上下文把主角及主要角色补全。');
  parts.push('规则：');
  parts.push('- 优先输出有对白角色，主角即使对白线索少也必须保留；旁白、叙述者、拟声词（如“砰！”）、泛称（他/她/我/你/众人/老师等）不要；');
  parts.push('- aliases 只放证据中出现过的真实称呼，不要泛称（师兄/长老/大人/前辈/道友等），不要单字；');
  parts.push('- 说话人取说话动词的主语，不是离引号最近的名字：A对/向/朝/冲B道中A说话、B是听者；B被A骂道取施动者A；引号后动作/神态描写的主语才是说话人（如“王夫人指着林安骂道”说话人是王夫人）；无名词主语的“他说道/她问道/又道”沿用上一说话人（按性别线索对号）；引号前后无主语也无说话动词、无法归属判旁白；');
  parts.push('- gender 依据证据中的他/她、称谓判断：male / female / unknown（不确定填 unknown）；');
  parts.push('- age 依据证据中的年龄/身份线索映射：老者/老人/老汉/老翁/老妇→elder，'
    + '中年/大叔/大婶/妇人→middle，少女/青年/少年/姑娘/小伙子→young，孩童/小孩/儿童→child，'
    + '不确定省略或填 unknown；');
  parts.push('- tags 为 1~3 个简短角色特点词（如 沉稳/甜美/威严/活泼/磁性/播音腔），不确定给空数组[]；');
  parts.push('- 最多 11 个角色，按对白多少排序（候选表已按次数排好，可参考）；');
  parts.push('- 只输出 JSON，不要解释、不要 markdown 代码块：');
  parts.push('{"roles":[{"name":"","aliases":[],"gender":"male|female|unknown","age":"child|young|middle|elder|unknown","tags":[]}]}');
  parts.push('示例1（都市）：{"roles":[{"name":"林安","aliases":["安哥"],"gender":"male","age":"young","tags":["爽朗"]},'
    + '{"name":"唐婉","aliases":[],"gender":"female","age":"young","tags":["温柔"]}]}');
  parts.push('示例2（修仙）：{"roles":[{"name":"韩立","aliases":["韩道友","韩兄"],"gender":"male","age":"young","tags":["沉稳"]},'
    + '{"name":"南宫婉","aliases":["南宫仙子"],"gender":"female","age":"young","tags":["清冷"]}]}');
  parts.push('若无法判断输出 {"roles":[]}。');
  if (rulePrompt.length > 0) {
    parts.push('');
    parts.push(rulePrompt);
  }
  parts.push('');
  parts.push('【候选角色表】');
  for (const stat of stats.slice(0, CANDIDATE_TABLE_MAX)) {
    const hint: string = stat.male > stat.female ? '偏男'
      : (stat.female > stat.male ? '偏女' : '未知');
    parts.push(`${stat.name}（对白 ${stat.count} 次，线索${hint}）`);
  }
  parts.push('');
  parts.push('【证据片段】');
  for (const stat of stats.slice(0, EVIDENCE_MAX)) {
    parts.push(`[${stat.name}] ${stat.quote}`);
  }
  if (corpus.length > 0) {
    parts.push('');
    parts.push('【对白片段】（用于发现候选表遗漏的角色与称呼）');
    for (const line of corpus.slice(0, 24)) {
      parts.push(line);
    }
  }
  return parts.join('\n');
}

function fqTryJson(text: string): Object | null {
  if (text.length === 0) {
    return null;
  }
  try {
    const parsed: Object = JSON.parse(text) as Object;
    return parsed;
  } catch (error) {
    return null;
  }
}

/** 花括号扫描兜底：抽出文本里所有顶层 JSON 对象。 */
function fqCollectJsonObjects(text: string): Object[] {
  const results: Object[] = [];
  let depth: number = 0;
  let start: number = -1;
  let inStr: boolean = false;
  let esc: boolean = false;
  for (let i: number = 0; i < text.length; i++) {
    const ch: string = text.charAt(i);
    if (inStr) {
      if (esc) {
        esc = false;
      } else if (ch === '\\') {
        esc = true;
      } else if (ch === '"') {
        inStr = false;
      }
      continue;
    }
    if (ch === '"') {
      inStr = true;
      continue;
    }
    if (ch === '{') {
      if (depth === 0) {
        start = i;
      }
      depth += 1;
      continue;
    }
    if (ch === '}') {
      if (depth > 0) {
        depth -= 1;
        if (depth === 0 && start >= 0) {
          const obj: Object | null = fqTryJson(text.substring(start, i + 1));
          if (obj !== null) {
            results.push(obj);
          }
          start = -1;
        }
      }
    }
  }
  return results;
}

/** 从模型输出容错提取角色记录（支持 {...roles}、裸数组、多块、代码块包裹）。 */
function fqExtractRoleRecords(text: string): Record<string, Object>[] {
  const records: Record<string, Object>[] = [];
  const stripped: string = text.replace(/```[a-zA-Z]*/g, '');
  const items: Object[] = [];
  const pushFromParsed: (parsed: Object | null) => void = (parsed: Object | null): void => {
    if (parsed === null) {
      return;
    }
    const rec: Record<string, Object> | null = fqAsRecord(parsed);
    if (rec !== null) {
      const rolesArr: Object[] | null = fqAsArray(rec['roles'] as Object);
      if (rolesArr !== null) {
        for (const item of rolesArr) {
          items.push(item);
        }
      } else if (rec['name'] !== undefined) {
        items.push(rec);
      }
      return;
    }
    const arr: Object[] | null = fqAsArray(parsed);
    if (arr !== null) {
      for (const item of arr) {
        items.push(item);
      }
    }
  };
  let whole: Object | null = fqTryJson(stripped.trim());
  if (whole === null) {
    const firstBrace: number = stripped.indexOf('{');
    const lastBrace: number = stripped.lastIndexOf('}');
    if (firstBrace >= 0 && lastBrace > firstBrace) {
      whole = fqTryJson(stripped.substring(firstBrace, lastBrace + 1));
    }
  }
  if (whole === null) {
    const firstBracket: number = stripped.indexOf('[');
    const lastBracket: number = stripped.lastIndexOf(']');
    if (firstBracket >= 0 && lastBracket > firstBracket) {
      whole = fqTryJson(stripped.substring(firstBracket, lastBracket + 1));
    }
  }
  pushFromParsed(whole);
  if (items.length === 0) {
    for (const obj of fqCollectJsonObjects(stripped)) {
      pushFromParsed(obj);
    }
  }
  for (const item of items) {
    const rec: Record<string, Object> | null = fqAsRecord(item);
    if (rec !== null) {
      records.push(rec);
    }
  }
  return records;
}

/** 模型输出日志 + 角色记录提取（便于定位解析失败原因）。 */
function fqExtractLogged(scope: string, output: string): Record<string, Object>[] {
  const records: Record<string, Object>[] = fqExtractRoleRecords(output);
  hilog.info(0x0001, TAG,
    '%{public}s output len=%{public}d records=%{public}d head=%{public}s',
    scope, output.length, records.length,
    output.replace(/\s+/g, ' ').substring(0, 160));
  return records;
}

/**
 * 端侧推理（复用 FqVoiceLlmAttributor 的共享会话）：绝不另开第二份 4B 模型，
 * 双会话叠加会触发系统 RSS_THRESHOLD_KILLER 直接杀进程（无 JS 日志的闪退）。
 */
class FqRoleLocalEngine {
  static async chat(context: common.Context, prompt: string): Promise<string> {
    return await FqVoiceLlmAttributor.runText(context, prompt, LOCAL_MAX_NEW_TOKENS);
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

  /** 可抽样章节下标（跳过序/公告等非正文标题；全被过滤时回退全部章节）。 */
  static usableIndexes(total: number, titles: string[] = []): number[] {
    const usable: number[] = [];
    if (total <= 0) {
      return usable;
    }
    for (let i: number = 0; i < total; i++) {
      const title: string = i < titles.length ? titles[i] : '';
      if (title.length > 0 && fqIsSkippableTitle(title)) {
        continue;
      }
      usable.push(i);
    }
    if (usable.length === 0) {
      for (let i: number = 0; i < total; i++) {
        usable.push(i);
      }
    }
    return usable;
  }

  /** 从候选下标里均匀分散取至多 count 个。 */
  static pickSpread(usable: number[], count: number): number[] {
    const picked: number[] = [];
    if (usable.length === 0 || count <= 0) {
      return picked;
    }
    const take: number = Math.min(count, usable.length);
    for (let i: number = 0; i < take; i++) {
      const pos: number = take === 1 ? 0
        : Math.round((usable.length - 1) * i / (take - 1));
      const index: number = usable[pos];
      if (picked.indexOf(index) < 0) {
        picked.push(index);
      }
    }
    return picked;
  }

  /** 取样章节下标：跳过序/公告等非正文标题，取首章 + 均匀分散至多 SAMPLE_CHAPTERS 章。 */
  static sampleIndexes(total: number, titles: string[] = []): number[] {
    return FqBookRoleScanner.pickSpread(
      FqBookRoleScanner.usableIndexes(total, titles), SAMPLE_CHAPTERS);
  }

  static async scan(context: common.Context, bookId: string, bookTitle: string,
    chapterCount: number,
    readChapter: (index: number) => Promise<string>,
    hooks: FqBookRoleScanHooks, sourceKind: string = '',
    chapterTitles: string[] = [], bookIntro: string = ''): Promise<FqBookRoleProfile> {
    if (FqBookRoleScanner.scanning) {
      throw new Error('角色识别进行中，请稍候');
    }
    FqBookRoleScanner.scanning = true;
    FqBookRoleScanner.cancelled = false;
    try {
      return await FqBookRoleScanner.doScan(context, bookId, bookTitle, chapterCount,
        readChapter, hooks, sourceKind, chapterTitles, bookIntro);
    } finally {
      FqBookRoleScanner.scanning = false;
      if (FqBookRoleScanner.cancelled) {
        // 用户离开页面中断：立即释放（4B 常驻约 2.9GB，前台 RSS 超阈值会被系统杀）
        FqVoiceLlmAttributor.releaseSession();
      } else {
        // 正常结束保留一小段热会话：紧接着再识别可省约 16s 冷加载，超时自动销毁
        FqVoiceLlmAttributor.releaseSessionDelayed(SCAN_SESSION_WARM_MS);
      }
    }
  }

  /** 单轮模型尝试：在线 → 端侧（按 mode），含「解析 0 条时一次严格格式重试」。 */
  private static async tryAiModels(context: common.Context, ai: FqVoiceAiConfig,
    mode: string, stats: FqBookRoleStat[], corpus: string[], fullText: string,
    bookIntro: string, hooks: FqBookRoleScanHooks, rulePrompt: string = ''): Promise<FqAiAttempt> {
    const attempt: FqAiAttempt = new FqAiAttempt();
    const baseText: string = fullText.length > 0 ? fullText : corpus.join('\n');
    const corpusText: string = bookIntro.trim().length > 0 ? baseText + '\n' + bookIntro : baseText;
    const prompt: string = fqBuildRolePrompt(stats, corpus, bookIntro, rulePrompt);
    const cloudReady: boolean = ai.configured() && (mode === 'auto' || mode === 'cloud');
    const localReady: boolean = mode === 'auto' || mode === 'llm';
    if (cloudReady) {
      try {
        FqBookRoleScanner.throwIfCancelled();
        hooks.onProgress('cloud', 1, 1);
        const tCloud: number = Date.now();
        let output: string = await fqRoleCloudChat(ai, prompt);
        let parsed: FqBookRoleCandidate[] =
          fqFinalizeRoles(fqExtractLogged('role', output), stats, corpusText);
        if (parsed.length === 0) {
          // 解析/输出不合规：一次纠错重试（只补一句格式约束）
          output = await fqRoleCloudChat(ai,
            `${prompt}\n只输出 JSON，不要任何解释或代码块。`);
          parsed = fqFinalizeRoles(fqExtractLogged('role', output), stats, corpusText);
        }
        const ms: number = Date.now() - tCloud;
        hilog.info(0x0001, TAG, 'cloud parsed=%{public}d ms=%{public}d', parsed.length, ms);
        if (parsed.length > 0) {
          attempt.candidates = parsed;
          attempt.model = 'llm-cloud';
          attempt.aiMs = ms;
          return attempt;
        }
      } catch (error) {
        hilog.warn(0x0001, TAG, 'cloud scan failed: %{public}s', `${error}`);
        // 中断不是失败：直接结束，不落规则兜底
        FqBookRoleScanner.throwIfCancelled();
      }
    }
    if (localReady) {
      try {
        FqBookRoleScanner.throwIfCancelled();
        hooks.onProgress('local', 1, 1);
        const tLocal: number = Date.now();
        let output: string = await FqRoleLocalEngine.chat(context, prompt);
        FqBookRoleScanner.throwIfCancelled();
        let parsed: FqBookRoleCandidate[] =
          fqFinalizeRoles(fqExtractLogged('role', output), stats, corpusText);
        if (parsed.length === 0) {
          FqBookRoleScanner.throwIfCancelled();
          output = await FqRoleLocalEngine.chat(context,
            `${prompt}\n只输出 JSON，不要任何解释或代码块。`);
          FqBookRoleScanner.throwIfCancelled();
          parsed = fqFinalizeRoles(fqExtractLogged('role', output), stats, corpusText);
        }
        const ms: number = Date.now() - tLocal;
        hilog.info(0x0001, TAG, 'local parsed=%{public}d ms=%{public}d', parsed.length, ms);
        if (parsed.length > 0) {
          attempt.candidates = parsed;
          attempt.model = 'llm-local';
          attempt.aiMs = ms;
        }
      } catch (error) {
        hilog.warn(0x0001, TAG, 'local scan failed: %{public}s', `${error}`);
        FqBookRoleScanner.throwIfCancelled();
      }
    }
    return attempt;
  }

  private static async doScan(context: common.Context, bookId: string, bookTitle: string,
    chapterCount: number,
    readChapter: (index: number) => Promise<string>,
    hooks: FqBookRoleScanHooks, sourceKind: string,
    chapterTitles: string[], bookIntro: string): Promise<FqBookRoleProfile> {
    const resolvedIntro: string = bookIntro.trim().length > 0 ? bookIntro.trim() : fqDetailIntroOf(bookId);
    const ai: FqVoiceAiConfig = FqVoiceCastStore.getAiConfig();
    const mode: string = ai.mode;
    const rulePrompt: string = FqVoiceRuleStore.recognitionPrompt(bookId);
    const tScanStart: number = Date.now();
    hilog.info(0x0001, TAG,
      'scan mode=%{public}s configured=%{public}s book=%{public}s chapters=%{public}d',
      mode, ai.configured() ? 'yes' : 'no', bookId, chapterCount);
    if (mode === 'off') {
      // 识别方式关闭 = 不识别（不静默降级规则/在线，避免用户以为已关闭却仍调模型）
      throw new Error('识别方式已关闭，请先在分角色朗读页把「识别方式」改为自动/端侧/在线');
    }
    const usable: number[] = FqBookRoleScanner.usableIndexes(chapterCount, chapterTitles);
    if (usable.length === 0) {
      throw new Error('本书暂无章节，无法识别角色');
    }
    // 增量识别：沿用上次统计，本次从「未统计过的章节」里均匀取一批（最多 8 章）；
    // 全书都统计过了才清空统计从头重扫（用户点「重新识别」相当于继续补扫到全书）。
    const previous: FqBookRoleProfile | null = FqVoiceBookRoleStore.byBookId(bookId);
    const statsMap: Map<string, FqBookRoleStat> = new Map<string, FqBookRoleStat>();
    let analyzed: number[] = [];
    if (previous !== null) {
      for (const stat of previous.stats) {
        statsMap.set(stat.name,
          new FqBookRoleStat(stat.name, stat.count, stat.male, stat.female,
            stat.chapterIndex, stat.quote));
      }
      for (const index of previous.analyzedChapters) {
        analyzed.push(index);
      }
    }
    const corpus: string[] = [];
    let fullText: string = '';
    let candidates: FqBookRoleCandidate[] = [];
    let model: string = 'rule';
    let aiMs: number = 0;
    let readMs: number = 0;
    let stats: FqBookRoleStat[] = [];
    let pass: number = 0;
    while (true) {
      const remaining: number[] = [];
      for (const index of usable) {
        if (analyzed.indexOf(index) < 0) {
          remaining.push(index);
        }
      }
      const incremental: boolean = remaining.length > 0 && analyzed.length > 0;
      let todo: number[] = [];
      if (remaining.length > 0) {
        todo = FqBookRoleScanner.pickSpread(remaining, SAMPLE_CHAPTERS + READ_EXTRA);
      } else {
        if (pass > 0) {
          break;
        }
        statsMap.clear();
        analyzed = [];
        todo = FqBookRoleScanner.pickSpread(usable, SAMPLE_CHAPTERS + READ_EXTRA);
      }
      hilog.info(0x0001, TAG,
        'scan plan pass=%{public}d book=%{public}s usable=%{public}d analyzed=%{public}d todo=%{public}d incremental=%{public}s',
        pass, bookId, usable.length, analyzed.length, todo.length, incremental ? 'yes' : 'no');
      const readChapters: FqReadChapter[] = [];
      for (let i: number = 0; i < todo.length; i++) {
        FqBookRoleScanner.throwIfCancelled();
        hooks.onProgress('sample', i + 1, todo.length);
        const raw: string = await readChapter(todo[i]);
        FqBookRoleScanner.throwIfCancelled();
        readChapters.push(new FqReadChapter(todo[i],
          raw.trim().substring(0, CHAPTER_SCAN_CHARS)));
      }
      // 对白密度筛选：丢掉无对白章（序/说明/公告等）；整本都无引号时退回全部已读章
      const dense: FqReadChapter[] = [];
      for (const chapter of readChapters) {
        if (fqDialogueParagraphCount(chapter.text) > 0) {
          dense.push(chapter);
        }
      }
      const keep: FqReadChapter[] = dense.length > 0 ? dense : readChapters;
      for (const chapter of keep) {
        fqAccumulateChapter(chapter.text, chapter.index, statsMap, corpus);
        if (fullText.length < 200000) {
          fullText += chapter.text + '\n';
        }
      }
      // 读过的章都记「已评估」，避免下次重复抽到空白章
      for (const chapter of readChapters) {
        analyzed.push(chapter.index);
      }
      readMs = Date.now() - tScanStart;
      hilog.info(0x0001, TAG, 'scan density pass=%{public}d read=%{public}d keep=%{public}d',
        pass, readChapters.length, keep.length);
      stats = fqSortedStats(statsMap).slice(0, STAT_MAX);
      const promptChars: number = stats.length > 0 || corpus.length > 0
        ? fqBuildRolePrompt(stats, corpus, resolvedIntro, rulePrompt).length : 0;
      hilog.info(0x0001, TAG,
        'scan evidence pass=%{public}d stats=%{public}d corpus=%{public}d promptChars=%{public}d readMs=%{public}d',
        pass, stats.length, corpus.length, promptChars, readMs);
      if (stats.length > 0 || corpus.length > 0) {
        const attempt: FqAiAttempt = await FqBookRoleScanner.tryAiModels(context, ai, mode,
          stats, corpus, fullText, resolvedIntro, hooks, rulePrompt);
        aiMs += attempt.aiMs;
        if (attempt.candidates.length > 0) {
          candidates = attempt.candidates;
          model = attempt.model;
        }
      }
      if (candidates.length >= LOW_ROLE_MIN || pass >= 1) {
        break;
      }
      let hasMore: boolean = false;
      for (const index of usable) {
        if (analyzed.indexOf(index) < 0) {
          hasMore = true;
          break;
        }
      }
      if (!hasMore) {
        break;
      }
      // 低产出且还有章节可读：自动再换一批章节二次采样（P2）
      hilog.info(0x0001, TAG, 'scan low roles=%{public}d → resample pass=%{public}d',
        candidates.length, pass + 1);
      pass += 1;
    }
    const startStats: FqBookRoleStat[] = stats;
    if (candidates.length === 0) {
      hooks.onProgress('rule', 1, 1);
      candidates = fqRolesFromStats(startStats);
      model = 'rule';
    }
    candidates = fqEnsureIntroProtagonist(candidates, resolvedIntro, fullText);
    candidates = fqEnsureTopStatRole(candidates, startStats);
    candidates = fqEnsureFallbackProtagonist(candidates, fullText);
    analyzed.sort((a: number, b: number): number => a - b);
    const signature: string =
      `${PROMPT_VERSION}:${fqHash(`${analyzed.join(',')}|${stats.length}`)}`;
    const keepManual: boolean = previous !== null && previous.editedByUser;
    let mergedRoles: FqBookRoleCandidate[] = candidates;
    if (keepManual && previous !== null) {
      mergedRoles = fqKeepManualEdits(mergedRoles, previous.roles);
    }
    const profile: FqBookRoleProfile = new FqBookRoleProfile(bookId, bookTitle, model,
      Date.now(), signature, mergedRoles.length > 0 ? 'ready' : 'empty', mergedRoles);
    profile.sourceKind = sourceKind;
    profile.editedByUser = keepManual;
    profile.analyzedChapters = analyzed;
    profile.stats = stats;
    profile.scanMs = Date.now() - tScanStart;
    FqVoiceBookRoleStore.put(profile);
    hilog.info(0x0001, TAG,
      'scan done model=%{public}s stats=%{public}d analyzed=%{public}d roles=%{public}d readMs=%{public}d aiMs=%{public}d totalMs=%{public}d',
      model, stats.length, analyzed.length, mergedRoles.length, readMs, aiMs,
      Date.now() - tScanStart);
    return profile;
  }
}
