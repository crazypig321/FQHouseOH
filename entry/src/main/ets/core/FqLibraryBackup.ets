/**
 * 书架备份与恢复（对齐 fqapp library_backup.dart 的可移植白名单方案）：
 * - 备份是显式白名单 JSON（format/version/createdAt + 各业务段），绝不整档 dump preferences；
 * - 导出与恢复写入前走同一套校验（体积/条数/字段白名单/重复检测），坏数据一律拒绝；
 * - 恢复是合并语义：只补缺失（收藏/浏览/收听/阅读进度按 id 跳过已有，
 *   已看集做并集、续播仅本机无记录时写入），绝不覆盖本机数据，可重复导入；
 * - local_ 前缀（本地 TXT 书籍）依赖设备本地文件，导出时排除并计数，导入时拒绝。
 */

import { bundleManager } from '@kit.AbilityKit';
import { buffer } from '@kit.ArkTS';
import { FqShelfItem, FqShelfStore } from './FqShelfStore';
import { FqShelfGroup, FqShelfGroupStore } from './FqShelfGroupStore';
import { FqBrowseItem, FqBrowseStore } from './FqBrowseStore';
import { FqListenRecord, FqAudioHistory } from './FqAudioHistory';
import { FqWatchedMergeOutcome, FqWatchedProgress, FqWatchedStore, FqWatchHistoryRecord } from './FqWatchedStore';
import { FqCustomColor, FqReaderProgress, FqReaderSettings, FqReaderStore, FqThemeDialogueConfig,
fqDecodeReadRanges, fqEncodeReadRanges, fqNormalizeThemeFontColor, fqNormalizeDialogueColor,
FQ_CUSTOM_COLOR_MAX_COUNT, FQ_CUSTOM_COLOR_NAME_MAX,
FQ_PAGE_ZONE_OFFSET_MIN_VP, FQ_PAGE_ZONE_OFFSET_MAX_VP,
FQ_PAGE_SIDE_AVOID_MIN_VP, FQ_PAGE_SIDE_AVOID_MAX_VP } from './FqReaderStore';
import { FqAppSettingsStore, FQ_DRAMA_AUTO_CACHE_AHEAD_MAX,
  FQ_DANMAKU_ALPHA_MIN_PERCENT, FQ_DANMAKU_ALPHA_MAX_PERCENT,
  FQ_VIDEO_QUALITY_PREF_WHITELIST, FQ_PERSONAL_REC_ACCOUNT_WHITELIST,
  FQ_LISTEN_CONTROL_STYLE_WHITELIST,
  FQ_VIDEO_PLAYBACK_RATE_MIN, FQ_VIDEO_PLAYBACK_RATE_MAX,
  FQ_VIDEO_LONG_PRESS_SPEED_MIN, FQ_VIDEO_LONG_PRESS_SPEED_MAX,
  FQ_SLEEP_MODE_WHITELIST, FQ_SLEEP_TYPE_WHITELIST,
  FQ_SLEEP_MINUTES_MAX, FQ_SLEEP_CHAPTERS_MAX } from './FqAppSettingsStore';
import { fqAsArray, fqAsRecord, fqNum, fqStr } from './FqJson';
import { FqReaderBookmark, FqReaderBookmarkStore, FQ_BOOKMARK_EXCERPT_MAX, FQ_BOOKMARK_MAX_ENTRIES } from './FqReaderBookmarkStore';
import { FqHttpTtsEngine, FQ_TTS_SYSTEM_ENGINE_ID, fqTtsIsBuiltinEdgeId } from './FqHttpTts';
import { FqTtsEngineStore } from './FqTtsEngineStore';
import { FqVoiceAiConfig, FqVoiceBookCastBinding, FqVoiceCast, FqVoiceCastStore, FQ_VOICE_AI_URL_MAX,
  FQ_VOICE_AI_KEY_MAX, FQ_VOICE_AI_MODEL_MAX, FQ_VOICE_CAST_MAX, FQ_VOICE_ID_MAX,
  FQ_VOICE_NAME_MAX, FQ_VOICE_ROLE_MAX, FQ_VOICE_POOL_MAX } from './FqVoiceCast';
import { FqLegadoSourceEntry, fqLegadoSources } from './FqLegadoSources';
import { FqLegadoShelfRecord, FQ_LEGADO_MAX_SHELF_BOOKS, fqLegadoShelf } from './FqLegadoShelf';
import { FqReplaceRule, FqReplaceRules, FQ_REPLACE_RULE_MAX } from './FqReplaceRules';
import { FqVoiceRuleStore } from './FqVoiceAiRules';

const FQ_BACKUP_FORMAT: string = 'fqhouse.library-backup';
/** 备份格式版本：v2 起包含应用设置段（外观/阅读偏好）；decode 兼容 v1（无设置段）。 */
const FQ_BACKUP_VERSION: number = 3;
/** 备份文件体积上限（导入侧文件大小检查用）。 */
export const FQ_BACKUP_MAX_BYTES: number = 16 * 1024 * 1024;
const FQ_BACKUP_MAX_RECORDS: number = 10000;
const FQ_BACKUP_MAX_EPISODES: number = 100000;
const FQ_BACKUP_MAX_THEMES: number = 50;
/** 备份内书架分组数量上限（与 FqShelfGroupStore 分组上限一致）。 */
const FQ_BACKUP_MAX_GROUPS: number = 50;
const FQ_BACKUP_MAX_TIME: number = 8640000000000000;
const FQ_BACKUP_MAX_TEXT: number = 8192;
const FQ_BACKUP_KINDS: string[] = ['book', 'audio', 'manga', 'video', 'manju', 'legado'];
/** 作品标识白名单（含 ':' 允许 shuqi: 前缀命名空间，与 FqChapterCacheStore 一致）。 */
const FQ_BACKUP_ID_PATTERN: RegExp = /^[A-Za-z0-9_:-]{1,128}$/;
const FQ_BACKUP_HTTPS_PREFIX: RegExp = /^https?:\/\/[^/\s]+/;
/** 背景图原文件 ≤ 此字节数直接内嵌；超限先压缩转 JPEG 再内嵌。 */
const FQ_BACKUP_BG_RAW_MAX: number = 512 * 1024;
/** 备份内背景图 base64 总预算（字符数；总 JSON 仍受 16MB 上限约束）。 */
const FQ_BACKUP_BG_B64_TOTAL: number = 10 * 1024 * 1024;
/** 单张背景图 base64 长度上限（decode 校验用）。 */
const FQ_BACKUP_BG_B64_PER: number = 3 * 1024 * 1024;
/** 主题色 key 白名单（与 FqAppSettingsStore 主题色档位一致）。 */
const FQ_BACKUP_THEME_COLORS: string[] =
  ['', 'orange', 'gold', 'green', 'teal', 'blue', 'violet', 'pink', 'red', 'custom'];
/** 自定义主题色 hex 校验（#RRGGBB / #AARRGGBB）。 */
const FQ_BACKUP_HEX_COLOR: RegExp = /^#[0-9A-Fa-f]{6,8}$/;

/** 封面可移植化：仅保留 http(s) 且有主机名的网络地址，其余（本地路径/沙箱 uri）清空。 */
function fqBackupPortableCover(cover: string): string {
  return FQ_BACKUP_HTTPS_PREFIX.test(cover) ? cover : '';
}

/** 作品标识校验：白名单字符集 + 拒绝本地书记录。 */
function fqBackupCheckId(id: string): string {
  if (!FQ_BACKUP_ID_PATTERN.test(id) || id.startsWith('local_')) {
    throw new Error('备份含无效作品标识或本地书籍记录');
  }
  return id;
}

/** 剧集标识校验：legado 书源章节 itemId 即章节地址（URL，含 / ? : 等字符），
 *  不能套作品标识白名单，只限非空 + 长度（2026-12-14 修复 legado 已看/续播记录导致整份恢复被拒）。 */
function fqBackupCheckEpisodeId(raw: Object | undefined): string {
  if (typeof raw !== 'string' || raw.length === 0 || raw.length > FQ_BACKUP_MAX_TEXT) {
    throw new Error('备份剧集标识无效');
  }
  return raw;
}

/** 作品类型白名单校验。 */
function fqBackupCheckKind(kind: string): void {
  if (FQ_BACKUP_KINDS.indexOf(kind) < 0) {
    throw new Error('备份含未知作品类型');
  }
}

/** 字符串字段校验（长度上限 8192）。 */
function fqBackupCheckText(rec: Record<string, Object>, key: string): string {
  const value: string = fqStr(rec, key);
  if (value.length > FQ_BACKUP_MAX_TEXT) {
    throw new Error(`备份字段 ${key} 无效或过长`);
  }
  return value;
}

/** 非负整数校验。 */
function fqBackupCheckInt(rec: Record<string, Object>, key: string, max: number): number {
  const raw: Object | undefined = rec[key];
  if (typeof raw !== 'number' || !Number.isFinite(raw) || raw < 0 ||
    raw > max || Math.trunc(raw) !== raw) {
    throw new Error(`备份字段 ${key} 无效`);
  }
  return raw;
}

/** 非负数值校验（秒/速率等允许小数）。 */
function fqBackupCheckNumber(rec: Record<string, Object>, key: string, max: number): number {
  const raw: Object | undefined = rec[key];
  if (typeof raw !== 'number' || !Number.isFinite(raw) || raw < 0 || raw > max) {
    throw new Error(`备份字段 ${key} 无效`);
  }
  return raw;
}

/** 整数区间校验（支持负值下界，如阅读主题 -1 跟随系统）。 */
function fqBackupCheckRange(rec: Record<string, Object>, key: string, min: number, max: number): number {
  const raw: Object | undefined = rec[key];
  if (typeof raw !== 'number' || !Number.isFinite(raw) || raw < min || raw > max ||
    Math.trunc(raw) !== raw) {
    throw new Error(`备份字段 ${key} 无效`);
  }
  return raw;
}

/** 布尔字段校验（播放设置段：必须为 boolean，缺省/类型错误即拒绝）。 */
function fqBackupCheckBool(rec: Record<string, Object>, key: string): boolean {
  const raw: Object | undefined = rec[key];
  if (typeof raw !== 'boolean') {
    throw new Error(`备份字段 ${key} 无效`);
  }
  return raw;
}

/** 列表段校验（存在且不超过 10000 条）。 */
function fqBackupCheckList(raw: Object | undefined): Object[] {
  const arr: Object[] | null = fqAsArray(raw ?? null);
  if (arr === null || arr.length > FQ_BACKUP_MAX_RECORDS) {
    throw new Error('备份列表无效或超过 10000 条');
  }
  return arr;
}

/** 自定义颜色色板段校验（[{color,name}] 新格式与旧 string[] 格式兼容；
 *  hex 格式规范化、name ≤ 8 字、条数上限与 FqReaderStore 一致，非法即拒绝）。 */
function fqBackupParseCustomColors(raw: Object, field: string, dialogue: boolean): FqCustomColor[] {
  const list: Object[] | null = fqAsArray(raw);
  if (list === null || list.length > FQ_CUSTOM_COLOR_MAX_COUNT) {
    throw new Error(`备份字段 ${field} 无效`);
  }
  const result: FqCustomColor[] = [];
  for (const item of list) {
    let rawColor: string = '';
    let rawName: string = '';
    if (typeof item === 'string') {
      rawColor = item;
    } else {
      const rec: Record<string, Object> | null = fqAsRecord(item);
      if (rec === null) {
        throw new Error(`备份字段 ${field} 无效`);
      }
      const colorRaw: Object | undefined = rec['color'];
      if (typeof colorRaw !== 'string') {
        throw new Error(`备份字段 ${field} 无效`);
      }
      rawColor = colorRaw;
      const nameRaw: Object | undefined = rec['name'];
      if (nameRaw !== undefined) {
        if (typeof nameRaw !== 'string') {
          throw new Error(`备份字段 ${field} 无效`);
        }
        rawName = nameRaw.trim();
        if (rawName.length > FQ_CUSTOM_COLOR_NAME_MAX) {
          throw new Error(`备份字段 ${field} 无效`);
        }
      }
    }
    if (rawColor.length === 0) {
      continue;
    }
    const normalized: string = dialogue
      ? fqNormalizeDialogueColor(rawColor) : fqNormalizeThemeFontColor(rawColor);
    if (normalized.length === 0) {
      throw new Error(`备份字段 ${field} 无效`);
    }
    let duplicated: boolean = false;
    for (const existing of result) {
      if (existing.color === normalized) {
        duplicated = true;
        break;
      }
    }
    if (duplicated) {
      continue;
    }
    result.push(new FqCustomColor(normalized, rawName));
  }
  return result;
}

/** 备份内 TTS 引擎条数上限（与 FqTtsEngineStore 引擎上限一致）。 */
const FQ_BACKUP_MAX_TTS_ENGINES: number = 50;
/** 备份内 TTS 引擎 URL 长度上限。 */
const FQ_BACKUP_TTS_URL_MAX: number = 2048;
/** 备份内 TTS 引擎 POST body 长度上限。 */
const FQ_BACKUP_TTS_BODY_MAX: number = 4096;
/** 备份内 TTS 引擎名称/请求头值长度上限。 */
const FQ_BACKUP_TTS_TEXT_MAX: number = 256;
/** 备份内 TTS 引擎单条请求头值长度上限。 */
const FQ_BACKUP_TTS_HEADER_VALUE_MAX: number = 1024;
/** 备份内 TTS 引擎密钥长度上限（与 FqHttpTts 引擎 tokenValue 钳制一致）。 */
const FQ_BACKUP_TTS_TOKEN_VALUE_MAX: number = 512;
/** 备份内 TTS 引擎语气声明条数上限。 */
const FQ_BACKUP_TTS_STYLE_MAX_COUNT: number = 20;
/** 备份内 TTS 引擎语气 value/label 长度上限。 */
const FQ_BACKUP_TTS_STYLE_TEXT_MAX: number = 64;
/** 备份内 TTS 引擎音色特点标签条数上限（与 FqHttpTts 钳制一致）。 */
const FQ_BACKUP_TTS_TAG_MAX_COUNT: number = 8;
/** 备份内 TTS 引擎单条音色特点标签长度上限。 */
const FQ_BACKUP_TTS_TAG_MAX_LEN: number = 12;

/**
 * 备份内 TTS 引擎条目校验（范围/类型与 FqHttpTtsEngine.fromRecord 钳制一致）。
 * 无效条目返回 null（跳过该条，不阻断整份恢复）。
 */
function fqBackupParseTtsEngine(rec: Record<string, Object>): FqHttpTtsEngine | null {
  const url: string = fqStr(rec, 'url').trim();
  if (url.length === 0 || url.length > FQ_BACKUP_TTS_URL_MAX
    || !(url.startsWith('http://') || url.startsWith('https://'))) {
    return null;
  }
  if (fqStr(rec, 'name').length > FQ_BACKUP_TTS_TEXT_MAX
    || fqStr(rec, 'contentType').length > FQ_BACKUP_TTS_TEXT_MAX
    || fqStr(rec, 'body').length > FQ_BACKUP_TTS_BODY_MAX
    || fqStr(rec, 'id').length > FQ_BACKUP_TTS_TEXT_MAX) {
    return null;
  }
  const headersRec: Record<string, Object> | null = fqAsRecord(rec['headers']);
  if (headersRec !== null && Object.keys(headersRec).length > 20) {
    return null;
  }
  if (headersRec !== null) {
    const keys: string[] = Object.keys(headersRec);
    for (const key of keys) {
      const value: Object | undefined = headersRec[key];
      if (key.length > FQ_BACKUP_TTS_TEXT_MAX || (typeof value === 'string'
        && value.length > FQ_BACKUP_TTS_HEADER_VALUE_MAX)) {
        return null;
      }
    }
  }
  // 密钥/语气声明校验（范围/类型与 FqHttpTtsEngine.fromRecord 钳制一致；旧备份缺省跳过）
  if (fqStr(rec, 'tokenHeader').length > FQ_BACKUP_TTS_TEXT_MAX
    || fqStr(rec, 'tokenLabel').length > FQ_BACKUP_TTS_TEXT_MAX
    || fqStr(rec, 'tokenValue').length > FQ_BACKUP_TTS_TOKEN_VALUE_MAX
    || fqStr(rec, 'styleValue').length > FQ_BACKUP_TTS_STYLE_TEXT_MAX) {
    return null;
  }
  // 音色性别/年龄段白名单 + 特点标签范围（与 FqHttpTtsEngine.fromRecord 钳制一致；旧备份缺省跳过）
  const voiceGender: string = fqStr(rec, 'voiceGender').trim().toLowerCase();
  if (voiceGender.length > 0 && voiceGender !== 'male' && voiceGender !== 'female') {
    return null;
  }
  const voiceAge: string = fqStr(rec, 'voiceAge').trim().toLowerCase();
  if (voiceAge.length > 0 && voiceAge !== 'child' && voiceAge !== 'young'
    && voiceAge !== 'middle' && voiceAge !== 'elder') {
    return null;
  }
  if (rec['voiceTags'] !== undefined) {
    const voiceTagsRaw: Object[] | null = fqAsArray(rec['voiceTags']);
    if (voiceTagsRaw === null || voiceTagsRaw.length > FQ_BACKUP_TTS_TAG_MAX_COUNT) {
      return null;
    }
    for (const tagItem of voiceTagsRaw) {
      if (typeof tagItem !== 'string' || tagItem.length > FQ_BACKUP_TTS_TAG_MAX_LEN) {
        return null;
      }
    }
  }
  const tokenRec: Record<string, Object> | null = fqAsRecord(rec['token']);
  if (tokenRec !== null
    && (fqStr(tokenRec, 'header').length > FQ_BACKUP_TTS_TEXT_MAX
      || fqStr(tokenRec, 'label').length > FQ_BACKUP_TTS_TEXT_MAX)) {
    return null;
  }
  const stylesRaw: Object[] | null = fqAsArray(rec['styles']);
  if (stylesRaw !== null) {
    if (stylesRaw.length > FQ_BACKUP_TTS_STYLE_MAX_COUNT) {
      return null;
    }
    for (const styleItem of stylesRaw) {
      const styleRec: Record<string, Object> | null = fqAsRecord(styleItem);
      if (styleRec === null
        || fqStr(styleRec, 'value').trim().length === 0
        || fqStr(styleRec, 'value').length > FQ_BACKUP_TTS_STYLE_TEXT_MAX
        || fqStr(styleRec, 'label').length > FQ_BACKUP_TTS_STYLE_TEXT_MAX) {
        return null;
      }
    }
  }
  return FqHttpTtsEngine.fromRecord(rec);
}

/**
 * 备份内分角色朗读方案条目校验（范围/类型与 FqVoiceCast.fromRecord 钳制一致）。
 * 无效条目返回 null（跳过该条，不阻断整份恢复）。
 */
function fqBackupParseVoiceCast(rec: Record<string, Object>): FqVoiceCast | null {
  const id: string = fqStr(rec, 'id').trim();
  if (id.length === 0 || id.length > FQ_VOICE_ID_MAX
    || fqStr(rec, 'name').length > FQ_VOICE_NAME_MAX
    || fqStr(rec, 'narratorEngineId').length > FQ_VOICE_ID_MAX) {
    return null;
  }
  const rolesRaw: Object[] | null = fqAsArray(rec['roles']);
  if (rolesRaw !== null) {
    if (rolesRaw.length > FQ_VOICE_ROLE_MAX) {
      return null;
    }
    for (const roleItem of rolesRaw) {
      const roleRec: Record<string, Object> | null = fqAsRecord(roleItem);
      if (roleRec === null) {
        continue;
      }
      if (fqStr(roleRec, 'id').length > FQ_VOICE_ID_MAX
        || fqStr(roleRec, 'name').length > FQ_VOICE_NAME_MAX
        || fqStr(roleRec, 'engineId').length > FQ_VOICE_ID_MAX) {
        return null;
      }
      // 角色年龄段/特点标签白名单校验（旧备份缺省跳过）
      const roleAge: string = fqStr(roleRec, 'age').trim().toLowerCase();
      if (roleAge.length > 0 && roleAge !== 'child' && roleAge !== 'young'
        && roleAge !== 'middle' && roleAge !== 'elder') {
        return null;
      }
      if (roleRec['tags'] !== undefined) {
        const roleTagsRaw: Object[] | null = fqAsArray(roleRec['tags']);
        if (roleTagsRaw === null || roleTagsRaw.length > FQ_BACKUP_TTS_TAG_MAX_COUNT) {
          return null;
        }
        for (const tagItem of roleTagsRaw) {
          if (typeof tagItem !== 'string' || tagItem.length > FQ_BACKUP_TTS_TAG_MAX_LEN) {
            return null;
          }
        }
      }
    }
  }
  const poolRaw: Object[] | null = fqAsArray(rec['pool']);
  if (poolRaw !== null) {
    if (poolRaw.length > FQ_VOICE_POOL_MAX) {
      return null;
    }
    for (const poolItem of poolRaw) {
      const poolRec: Record<string, Object> | null = fqAsRecord(poolItem);
      if (poolRec === null) {
        continue;
      }
      if (fqStr(poolRec, 'engineId').length > FQ_VOICE_ID_MAX) {
        return null;
      }
    }
  }
  return FqVoiceCast.fromRecord(rec);
}

/** 备份内 AI 说话人识别配置校验（范围/类型与 FqVoiceAiConfig 钳制一致；无效返回 null 跳过该段）。 */
function fqBackupParseVoiceAi(rec: Record<string, Object>): FqVoiceAiConfig | null {
  const baseUrl: string = fqStr(rec, 'baseUrl');
  const apiKey: string = fqStr(rec, 'apiKey');
  const model: string = fqStr(rec, 'model');
  if (baseUrl.length > FQ_VOICE_AI_URL_MAX
    || apiKey.length > FQ_VOICE_AI_KEY_MAX
    || model.length > FQ_VOICE_AI_MODEL_MAX) {
    return null;
  }
  if (baseUrl.length > 0 && !(baseUrl.startsWith('http://') || baseUrl.startsWith('https://'))) {
    return null;
  }
  // 识别方式白名单校验（旧备份缺省 auto；非法值按 auto，不整段拒绝）
  const mode: string = FqVoiceAiConfig.clampMode(fqStr(rec, 'mode'));
  // 逐章预识别开关（旧备份缺省沿用本机当前值，不重置）
  const preAnnotate: boolean = rec['preAnnotateEnabled'] === undefined
    ? FqVoiceCastStore.getAiConfig().preAnnotateEnabled : rec['preAnnotateEnabled'] === true;
  // 情绪朗读开关（旧备份缺省 false）
  return new FqVoiceAiConfig(baseUrl, apiKey, model, mode,
    rec['emotionEnabled'] === true, preAnnotate);
}

/** 已看剧集续播进度内的整剧百分比（书架角标）：旧备份缺省 -1；非法值报错。 */
function fqBackupDecodePercent(progressRec: Record<string, Object>): number {
  const percentRaw: Object | undefined = progressRec['percent'];
  if (percentRaw === undefined) {
    return -1;
  }
  if (typeof percentRaw !== 'number' || percentRaw < 0 || percentRaw > 100
    || Math.trunc(percentRaw) !== percentRaw) {
    throw new Error('备份已看进度字段 percent 无效');
  }
  return percentRaw;
}

/** UTF-8 字节数（体积校验用，不额外分配大缓冲）。 */
function fqBackupUtf8Length(text: string): number {
  let total: number = 0;
  for (let index: number = 0; index < text.length; index++) {
    const code: number = text.charCodeAt(index);
    if (code < 0x80) {
      total += 1;
    } else if (code < 0x800) {
      total += 2;
    } else if (code >= 0xD800 && code <= 0xDBFF) {
      total += 4;
      index++;
    } else {
      total += 3;
    }
  }
  return total;
}

/** 备份内单剧记录：已看集 itemId 列表 + 续播进度（可空）。 */
export class FqBackupWatched {
  readonly seriesId: string;
  readonly episodes: string[];
  readonly progress: FqWatchedProgress | null;

  constructor(seriesId: string, episodes: string[], progress: FqWatchedProgress | null) {
    this.seriesId = seriesId;
    this.episodes = episodes;
    this.progress = progress;
  }
}

/** 备份内单书阅读进度：章节下标 + 段内位置串 + 已读章节区间串（"a-b,c"）+ 整书百分比。 */
export class FqBackupReaderProgress {
  readonly bookId: string;
  readonly chapterIndex: number;
  readonly domPos: string;
  readonly readRanges: string;
  /** 整书阅读百分比 0..100（书架封面角标）；-1 = 旧备份未记录。 */
  readonly percent: number;
  /** 最近一次写入时间戳（ms）；0 = 旧备份未记录。 */
  readonly updatedAt: number;

  constructor(bookId: string, chapterIndex: number, domPos: string, readRanges: string,
    percent: number = -1, updatedAt: number = 0) {
    this.bookId = bookId;
    this.chapterIndex = chapterIndex;
    this.domPos = domPos;
    this.readRanges = readRanges;
    this.percent = percent;
    this.updatedAt = updatedAt > 0 ? Math.trunc(updatedAt) : 0;
  }
}

/** 备份内单条阅读书签：章 + 段内位置（与阅读进度同编码）+ 标题/摘录预览。 */
export class FqBackupBookmark {
  readonly bookId: string;
  readonly chapterIndex: number;
  readonly chapterItemId: string;
  readonly chapterTitle: string;
  readonly domPos: string;
  readonly excerpt: string;
  readonly createdAt: number;

  constructor(bookId: string, chapterIndex: number, chapterItemId: string,
    chapterTitle: string, domPos: string, excerpt: string, createdAt: number) {
    this.bookId = bookId;
    this.chapterIndex = chapterIndex;
    this.chapterItemId = chapterItemId;
    this.chapterTitle = chapterTitle;
    this.domPos = domPos;
    this.excerpt = excerpt;
    this.createdAt = createdAt > 0 ? Math.trunc(createdAt) : 0;
  }
}

/** 备份内主题对话高亮配置（override=false 跟随全局阅读设置）。 */
export class FqBackupThemeDialogue {
  readonly override: boolean;
  readonly bgOn: boolean;
  readonly underlineOn: boolean;
  readonly fontColorOn: boolean;
  readonly underlineStyle: number;
  readonly color: string;

  constructor(override: boolean = false, bgOn: boolean = true, underlineOn: boolean = false,
    fontColorOn: boolean = false, underlineStyle: number = 0, color: string = '') {
    this.override = override;
    this.bgOn = bgOn;
    this.underlineOn = underlineOn;
    this.fontColorOn = fontColorOn;
    this.underlineStyle = underlineStyle;
    this.color = color;
  }
}

/** 采集：本机主题对话高亮配置 → 备份模型。 */
function fqBackupDialogueFromConfig(cfg: FqThemeDialogueConfig): FqBackupThemeDialogue {
  return new FqBackupThemeDialogue(cfg.override, cfg.bgOn, cfg.underlineOn,
    cfg.fontColorOn, cfg.underlineStyle, cfg.color);
}

/** 恢复：备份模型 → 主题对话高亮配置（mergeCustomTheme 入参）。 */
function fqBackupDialogueToConfig(cfg: FqBackupThemeDialogue): FqThemeDialogueConfig {
  const out: FqThemeDialogueConfig = new FqThemeDialogueConfig();
  out.override = cfg.override;
  out.bgOn = cfg.bgOn;
  out.underlineOn = cfg.underlineOn;
  out.fontColorOn = cfg.fontColorOn;
  out.underlineStyle = cfg.underlineStyle;
  out.color = cfg.color;
  return out;
}

/** 解码：主题对话高亮配置段（旧备份缺省跟随全局；override=true 时字段白名单校验）。 */
function fqBackupDecodeThemeDialogue(themeRec: Record<string, Object>, key: string,
  label: string): FqBackupThemeDialogue {
  const raw: Object | undefined = themeRec[key];
  if (raw === undefined) {
    return new FqBackupThemeDialogue();
  }
  const rec: Record<string, Object> | null = fqAsRecord(raw);
  if (rec === null || rec['override'] !== true) {
    return new FqBackupThemeDialogue();
  }
  const style: number = fqBackupCheckRange(rec, 'underlineStyle', 0, 4);
  const color: string = fqStr(rec, 'color');
  if (color.length > 0 && fqNormalizeDialogueColor(color).length === 0) {
    throw new Error(`备份字段 ${label} 无效`);
  }
  return new FqBackupThemeDialogue(true, rec['bgOn'] === true, rec['underlineOn'] === true,
    rec['fontColorOn'] === true, style, color);
}

/** 备份内自定义阅读主题：浅色/深色双模式参数白名单 + 背景图 base64 内嵌（跨设备迁移）。 */
export class FqBackupCustomTheme {
  readonly id: string;
  readonly name: string;
  readonly lightBgFile: string;
  readonly lightFontColor: string;
  readonly lightFontSize: number;
  readonly lightFontIndex: number;
  readonly lightLineHeight: number;
  readonly darkBgFile: string;
  readonly darkFontColor: string;
  readonly darkFontSize: number;
  readonly darkFontIndex: number;
  readonly darkLineHeight: number;
  /** 浅色背景图 base64（预算耗尽或本机文件缺失时为空串）。 */
  readonly lightBgData: string;
  /** 深色背景图 base64（预算耗尽或本机文件缺失时为空串）。 */
  readonly darkBgData: string;
  /** 浅色模式背景色（#RRGGBB，空 = 未设置）。 */
  readonly lightBgColor: string;
  /** 深色模式背景色（#RRGGBB，空 = 未设置）。 */
  readonly darkBgColor: string;
  /** 浅色模式自定义字体 id（lightFontIndex=3 时生效，空 = 未设置）。 */
  readonly lightCustomFontId: string;
  /** 深色模式自定义字体 id（darkFontIndex=3 时生效，空 = 未设置）。 */
  readonly darkCustomFontId: string;
  /** 浅色模式对话高亮配置（override=false 跟随全局）。 */
  readonly lightDialogue: FqBackupThemeDialogue;
  /** 深色模式对话高亮配置（override=false 跟随全局）。 */
  readonly darkDialogue: FqBackupThemeDialogue;
  /** 浅色模式系统字体族名（lightFontIndex=4 时生效，空 = 未设置）。 */
  readonly lightSystemFontFamily: string;
  /** 深色模式系统字体族名（darkFontIndex=4 时生效，空 = 未设置）。 */
  readonly darkSystemFontFamily: string;
  /** 浅色模式眉页偏移覆盖（On=false 跟随全局）。 */
  readonly lightHeaderOffset: number;
  readonly lightHeaderOffsetOn: boolean;
  readonly lightFooterOffset: number;
  readonly lightFooterOffsetOn: boolean;
  readonly lightSideAvoid: number;
  readonly lightSideAvoidOn: boolean;
  readonly darkHeaderOffset: number;
  readonly darkHeaderOffsetOn: boolean;
  readonly darkFooterOffset: number;
  readonly darkFooterOffsetOn: boolean;
  readonly darkSideAvoid: number;
  readonly darkSideAvoidOn: boolean;

  constructor(id: string, name: string,
    lightBgFile: string, lightFontColor: string, lightFontSize: number,
    lightFontIndex: number, lightLineHeight: number,
    darkBgFile: string, darkFontColor: string, darkFontSize: number,
    darkFontIndex: number, darkLineHeight: number,
    lightBgData: string = '', darkBgData: string = '',
    lightBgColor: string = '', darkBgColor: string = '',
    lightCustomFontId: string = '', darkCustomFontId: string = '',
    lightDialogue: FqBackupThemeDialogue = new FqBackupThemeDialogue(),
    darkDialogue: FqBackupThemeDialogue = new FqBackupThemeDialogue(),
    lightSystemFontFamily: string = '', darkSystemFontFamily: string = '',
    lightHeaderOffset: number = 0, lightHeaderOffsetOn: boolean = false,
    lightFooterOffset: number = 0, lightFooterOffsetOn: boolean = false,
    lightSideAvoid: number = 0, lightSideAvoidOn: boolean = false,
    darkHeaderOffset: number = 0, darkHeaderOffsetOn: boolean = false,
    darkFooterOffset: number = 0, darkFooterOffsetOn: boolean = false,
    darkSideAvoid: number = 0, darkSideAvoidOn: boolean = false) {
    this.id = id;
    this.name = name;
    this.lightBgFile = lightBgFile;
    this.lightFontColor = lightFontColor;
    this.lightFontSize = lightFontSize;
    this.lightFontIndex = lightFontIndex;
    this.lightLineHeight = lightLineHeight;
    this.darkBgFile = darkBgFile;
    this.darkFontColor = darkFontColor;
    this.darkFontSize = darkFontSize;
    this.darkFontIndex = darkFontIndex;
    this.darkLineHeight = darkLineHeight;
    this.lightBgData = lightBgData;
    this.darkBgData = darkBgData;
    this.lightBgColor = lightBgColor;
    this.darkBgColor = darkBgColor;
    this.lightCustomFontId = lightCustomFontId;
    this.darkCustomFontId = darkCustomFontId;
    this.lightDialogue = lightDialogue;
    this.darkDialogue = darkDialogue;
    this.lightSystemFontFamily = lightSystemFontFamily;
    this.darkSystemFontFamily = darkSystemFontFamily;
    this.lightHeaderOffset = lightHeaderOffset;
    this.lightHeaderOffsetOn = lightHeaderOffsetOn;
    this.lightFooterOffset = lightFooterOffset;
    this.lightFooterOffsetOn = lightFooterOffsetOn;
    this.lightSideAvoid = lightSideAvoid;
    this.lightSideAvoidOn = lightSideAvoidOn;
    this.darkHeaderOffset = darkHeaderOffset;
    this.darkHeaderOffsetOn = darkHeaderOffsetOn;
    this.darkFooterOffset = darkFooterOffset;
    this.darkFooterOffsetOn = darkFooterOffsetOn;
    this.darkSideAvoid = darkSideAvoid;
    this.darkSideAvoidOn = darkSideAvoidOn;
  }
}

/** 沙箱绝对路径 → 文件名（备份 bgFile 字段；空路径返回空串）。 */
function fqBackupBaseName(path: string): string {
  const slash: number = path.lastIndexOf('/');
  return slash >= 0 ? path.substring(slash + 1) : path;
}

/** 备份内播放设置段：弹幕样式（不透明度/速度/行数/显示区域/字号/背景透明）+
 *  解码方式（硬解/软解）+ 清晰度偏好 + 边看边缓存（集数/仅 Wi-Fi）+ 画中画 +
 *  朗读音色语速。 */
export class FqBackupPlaybackSettings {
  readonly danmakuAlphaPercent: number;
  readonly danmakuSpeedTier: number;
  readonly danmakuLineCount: number;
  readonly danmakuLineSpaceTier: number;
  readonly danmakuSizeTier: number;
  readonly danmakuBgTransparent: boolean;
  readonly videoHwdec: boolean;
  /** 清晰度偏好档名（null = 旧备份缺省，恢复时跳过不重置本机）。 */
  readonly videoQualityPref: string | null;
  readonly dramaAutoCacheAhead: number;
  readonly dramaAutoCacheWifiOnly: boolean;
  readonly pipVideo: boolean;
  readonly ttsPerson: number;
  readonly ttsRate: number;
  /** 仅番茄源播放（null = 旧备份缺省，恢复时跳过不重置本机）。 */
  readonly videoFanqieOnly: boolean | null;
  /** hg源签名方式（null = 旧备份缺省，恢复时跳过不重置本机）。 */
  readonly videoHgSignSdk: boolean | null;
  /** 弹幕开关（null = 旧备份缺省，恢复时跳过不重置本机）。 */
  readonly videoDanmakuOn: boolean | null;
  /** 视频倍速（null = 旧备份缺省，恢复时跳过不重置本机）。 */
  readonly videoPlaybackRate: number | null;
  /** 画面铺满（null = 旧备份缺省，恢复时跳过不重置本机）。 */
  readonly videoFillScreen: boolean | null;
  /** 跨季续播（null = 旧备份缺省，恢复时跳过不重置本机）。 */
  readonly videoCrossSeasonNext: boolean | null;
  /** 听书播控样式（'ball' 播控球 / 'bottom' 阅读页底部胶囊；null = 旧备份缺省，恢复时跳过不重置本机）。 */
  readonly listenControlStyle: string | null;
  /** 朗读引擎 id（'system' 或引擎 id；null = 旧备份缺省，恢复时跳过不重置本机）。 */
  readonly ttsEngineId: string | null;
  /** 分角色朗读方案 id（'' = 关闭分角色朗读；null = 旧备份缺省，恢复时跳过不重置本机）。 */
  readonly ttsCastId: string | null;
  /** 视频手势操作说明已展示（null = 旧备份缺省，恢复时跳过不重置本机）。 */
  readonly videoGestureGuideShown: boolean | null;
  /** 全屏手势操作说明已展示（null = 旧备份缺省，恢复时跳过不重置本机）。 */
  readonly videoFullscreenGestureGuideShown: boolean | null;
  /** 右侧屏幕长按加速倍数（null = 旧备份缺省，恢复时跳过不重置本机）。 */
  readonly videoLongPressBoostSpeed: number | null;
  /** 听书定时关闭生效方式（0 关闭 / 1 此次生效 / 2 全局生效；null = 旧备份缺省）。 */
  readonly sleepTimerMode: number | null;
  /** 全局生效定时关闭类型（0 无 / 1 分钟 / 2 播完本章 / 3 自定义章节数；null = 旧备份缺省）。 */
  readonly sleepTimerType: number | null;
  /** 全局生效定时关闭分钟档（null = 旧备份缺省）。 */
  readonly sleepTimerMinutes: number | null;
  /** 全局生效定时关闭分钟截止时间戳（毫秒；null = 旧备份缺省）。 */
  readonly sleepTimerDeadline: number | null;
  /** 全局生效定时关闭剩余章节数（null = 旧备份缺省）。 */
  readonly sleepTimerChapters: number | null;

  constructor(danmakuAlphaPercent: number, danmakuSpeedTier: number, danmakuLineCount: number,
    danmakuLineSpaceTier: number, danmakuSizeTier: number, danmakuBgTransparent: boolean,
    videoHwdec: boolean, videoQualityPref: string | null, dramaAutoCacheAhead: number,
    dramaAutoCacheWifiOnly: boolean, pipVideo: boolean, ttsPerson: number, ttsRate: number,
    videoFanqieOnly: boolean | null = null, videoHgSignSdk: boolean | null = null,
    videoDanmakuOn: boolean | null = null, videoPlaybackRate: number | null = null,
    videoFillScreen: boolean | null = null, videoCrossSeasonNext: boolean | null = null,
    ttsEngineId: string | null = null, ttsCastId: string | null = null,
    listenControlStyle: string | null = null, videoGestureGuideShown: boolean | null = null,
    videoFullscreenGestureGuideShown: boolean | null = null,
    videoLongPressBoostSpeed: number | null = null,
    sleepTimerMode: number | null = null,
    sleepTimerType: number | null = null,
    sleepTimerMinutes: number | null = null,
    sleepTimerDeadline: number | null = null,
    sleepTimerChapters: number | null = null) {
    this.danmakuAlphaPercent = danmakuAlphaPercent;
    this.danmakuSpeedTier = danmakuSpeedTier;
    this.danmakuLineCount = danmakuLineCount;
    this.danmakuLineSpaceTier = danmakuLineSpaceTier;
    this.danmakuSizeTier = danmakuSizeTier;
    this.danmakuBgTransparent = danmakuBgTransparent;
    this.videoHwdec = videoHwdec;
    this.videoQualityPref = videoQualityPref;
    this.dramaAutoCacheAhead = dramaAutoCacheAhead;
    this.dramaAutoCacheWifiOnly = dramaAutoCacheWifiOnly;
    this.pipVideo = pipVideo;
    this.ttsPerson = ttsPerson;
    this.ttsRate = ttsRate;
    this.videoFanqieOnly = videoFanqieOnly;
    this.videoHgSignSdk = videoHgSignSdk;
    this.videoDanmakuOn = videoDanmakuOn;
    this.videoPlaybackRate = videoPlaybackRate;
    this.videoFillScreen = videoFillScreen;
    this.videoCrossSeasonNext = videoCrossSeasonNext;
    this.listenControlStyle = listenControlStyle;
    this.ttsEngineId = ttsEngineId;
    this.ttsCastId = ttsCastId;
    this.videoGestureGuideShown = videoGestureGuideShown;
    this.videoFullscreenGestureGuideShown = videoFullscreenGestureGuideShown;
    this.videoLongPressBoostSpeed = videoLongPressBoostSpeed;
    this.sleepTimerMode = sleepTimerMode;
    this.sleepTimerType = sleepTimerType;
    this.sleepTimerMinutes = sleepTimerMinutes;
    this.sleepTimerDeadline = sleepTimerDeadline;
    this.sleepTimerChapters = sleepTimerChapters;
  }
}

/** 备份内应用设置段：外观（深浅模式/主题色）+ 阅读偏好（字号/行距/主题/翻页/字体）。 */
export class FqBackupAppSettings {
  readonly themeMode: number;
  readonly themeColor: string;
  readonly themeCustomColor: string;
  readonly backgroundAudio: boolean;
  /** 启动默认展示页（主 Tab 下标 0-4 = 首页/短剧/书架/我的/设置；旧备份缺省 -1，恢复时跳过不重置本机）。 */
  readonly startupTabIndexV2: number;
  /** 首页样式（0 今日焦点 / 1 排行榜 / 2 共存；旧备份缺省 -1，恢复时跳过不重置本机）。 */
  readonly homeStyle: number;
  readonly readerFontSize: number;
  readonly readerLineHeight: number;
  readonly readerThemeIndex: number;
  readonly readerFlipIndex: number;
  readonly readerComicFlipIndex: number;
  readonly readerFontIndex: number;
  readonly readerShowParagraphComment: boolean;
  /** 段评气泡颜色（旧备份缺省为 null，恢复时跳过不重置本机）。 */
  readonly readerParagraphCommentColor: string | null;
  /** 段评气泡样式（0-5；旧备份缺省 -1，恢复时跳过不重置本机）。 */
  readonly readerParagraphCommentStyle: number;
  /** 音量键翻页开关（旧备份缺省为 false）。 */
  readonly readerVolumeKeyPaging: boolean;
  /** 屏幕区域点击翻页模式（0 右翻页 / 1 左翻页 / 2 智感握姿 / 3 双手翻页；旧备份缺省 -1，恢复时跳过不重置本机）。 */
  readonly readerTapPagingMode: number;
  /** 漫画阅读页屏幕方向（0 跟随系统 / 1 竖屏 / 2 横屏；旧备份缺省 -1，恢复时跳过不重置本机）。 */
  readonly readerComicScreenOrientation: number;
  /** 漫画眉页上下偏移（vp，-20~20；旧备份缺省 null，恢复时跳过不重置本机）。 */
  readonly readerComicHeaderOffsetVp: number | null;
  /** 漫画眉脚上下偏移（vp，-20~20；旧备份缺省 null，恢复时跳过不重置本机）。 */
  readonly readerComicFooterOffsetVp: number | null;
  /** 漫画翻页模式是否显示眉页眉脚（旧备份缺省 null，恢复时跳过不重置本机）。 */
  readonly readerComicShowHeaderFooter: boolean | null;
  /** 漫画翻页模式超分增强开关（旧备份缺省 null，恢复时跳过不重置本机）。 */
  readonly readerComicSuperResolution: boolean | null;
  /** 阅读页/漫画页窗口亮度百分比（-1 未自定义跟随屏幕实际亮度 / 0-100；旧备份缺省 -1）。 */
  readonly readerBrightness: number;
  /** 阅读页/漫画页环境光自动亮度开关（旧备份缺省 null，恢复时跳过不重置本机）。 */
  readonly readerAutoBrightness: boolean | null;
  /** 阅读页/漫画页跟随系统亮度开关（旧备份缺省 null，恢复时跳过不重置本机）。 */
  readonly readerFollowSystemBrightness: boolean | null;
  /** 小说阅读页阅读模式（-1 未设置 / 0 跟随软件设置 / 1 深色 / 2 浅色；旧备份缺省 -1）。 */
  readonly readerAppearanceMode: number;
  /** 漫画阅读页阅读模式（-1 未设置 / 0 跟随软件设置 / 1 深色 / 2 浅色；旧备份缺省 -1）。 */
  readonly comicAppearanceMode: number;
  /** 阅读页自动翻页开关（旧备份缺省 null，恢复时跳过不重置本机）。 */
  readonly readerAutoPageTurn: boolean | null;
  /** 阅读页自动翻页间隔秒数（5-60；旧备份缺省 -1）。 */
  readonly readerAutoPageTurnSeconds: number;
  /** 自定义阅读主题参数（旧备份缺省为空列表）。 */
  readonly readerCustomThemes: FqBackupCustomTheme[];
  /** 当前选中的自定义主题 id（旧备份缺省为空串）。 */
  readonly readerCustomThemeId: string;
  /** 对话高亮色（旧备份缺省为 null，恢复时跳过不重置本机）。 */
  readonly readerDialogueHighlightColor: string | null;
  /** 自定义对话高亮色板（旧备份缺省为 null，恢复时跳过不重置本机）。 */
  readonly readerCustomDialogueColors: FqCustomColor[] | null;
  /** 自定义段评色板（旧备份缺省为 null，恢复时跳过不重置本机）。 */
  readonly readerCustomParagraphColors: FqCustomColor[] | null;
  /** 自定义主题背景色板（旧备份缺省为 null，恢复时跳过不重置本机）。 */
  readonly readerCustomBgColors: FqCustomColor[] | null;
  /** 自定义字色板（旧备份缺省为 null，恢复时跳过不重置本机）。 */
  readonly readerCustomFontColors: FqCustomColor[] | null;
  /** 我的、设置页面显示样式（旧备份缺省 -1，恢复时跳过不重置本机）。 */
  readonly mineSettingsStyle: number;
  /** 启用短剧页开关（旧备份缺省 null，恢复时跳过不重置本机）。 */
  readonly dramaPageEnabled: boolean | null;
  /** 悬浮底栏是否跟随滑动显隐（旧备份缺省 null，恢复时跳过不重置本机）。 */
  readonly tabBarFollowScroll: boolean | null;
  /** 账号个性化推荐开关（旧备份缺省 null，恢复时跳过不重置本机）。 */
  readonly personalRecommend: boolean | null;
  /** 推荐账号（auto/fanqie/hongguo；旧备份缺省 null，恢复时跳过不重置本机）。 */
  readonly personalRecommendAccount: string | null;
  /** 对话高亮底色开关（旧备份缺省 null，恢复时跳过不重置本机）。 */
  readonly readerDialogueBgOn: boolean | null;
  /** 对话高亮下划线开关（旧备份缺省 null，恢复时跳过不重置本机）。 */
  readonly readerDialogueUnderlineOn: boolean | null;
  /** 对话高亮字色开关（旧备份缺省 null，恢复时跳过不重置本机）。 */
  readonly readerDialogueFontColorOn: boolean | null;
  /** 下划线线型（0-4；旧备份缺省 -1，恢复时跳过不重置本机）。 */
  readonly readerDialogueUnderlineStyle: number;
  /** 双页栏布局（0 自动 / 1 单栏 / 2 双栏；旧备份缺省 -1，恢复时跳过不重置本机）。 */
  readonly readerColumnMode: number;
  /** 系统字体族名（fontIndex=4 生效；旧备份无此字段为 null，恢复时跳过不重置本机）。 */
  readonly readerSystemFontFamily: string | null;
  /** 点击书籍直接进入阅读档位（0 关闭 / 1 仅书架 / 2 全局；旧备份缺省 -1，恢复时跳过不重置本机）。 */
  readonly directReadMode: number;
  /** 播放设置段（旧备份无此段时为 null，恢复时跳过播放设置）。 */
  readonly playback: FqBackupPlaybackSettings | null;
  /** 加入书架时可选分组（旧备份无此字段为 null，恢复时跳过不重置本机已有设置）。 */
  readonly addShelfPickGroup: boolean | null;
  /** 开启书源发现页签（旧备份无此字段为 null，恢复时跳过不重置本机已有设置）。 */
  readonly legadoExploreTabEnabled: boolean | null;
  /** 眉页上下偏移（vp，-20~20；旧备份缺省 null，恢复时跳过不重置本机）。 */
  readonly readerHeaderOffsetVp: number | null;
  /** 眉脚上下偏移（vp，-20~20；旧备份缺省 null，恢复时跳过不重置本机）。 */
  readonly readerFooterOffsetVp: number | null;
  /** 正文左右避让距离（vp，0~60；旧备份缺省 null，恢复时跳过不重置本机）。 */
  readonly readerSideAvoidVp: number | null;

  constructor(themeMode: number, themeColor: string, themeCustomColor: string,
    backgroundAudio: boolean, readerFontSize: number, readerLineHeight: number,
    readerThemeIndex: number, readerFlipIndex: number, readerComicFlipIndex: number,
    readerFontIndex: number, readerShowParagraphComment: boolean,
    readerVolumeKeyPaging: boolean,
    readerCustomThemes: FqBackupCustomTheme[], readerCustomThemeId: string,
    playback: FqBackupPlaybackSettings | null = null,
    startupTabIndexV2: number = -1,
    homeStyle: number = -1,
    readerDialogueHighlightColor: string | null = null,
    readerCustomDialogueColors: FqCustomColor[] | null = null,
    mineSettingsStyle: number = -1,
    dramaPageEnabled: boolean | null = null,
    readerColumnMode: number = -1,
    readerSystemFontFamily: string | null = null,
    personalRecommend: boolean | null = null,
    personalRecommendAccount: string | null = null,
    readerDialogueBgOn: boolean | null = null,
    readerDialogueUnderlineOn: boolean | null = null,
    readerDialogueFontColorOn: boolean | null = null,
    readerDialogueUnderlineStyle: number = -1,
    directReadMode: number = -1,
    readerTapPagingMode: number = -1,
    addShelfPickGroup: boolean | null = null,
    legadoExploreTabEnabled: boolean | null = null,
    readerComicScreenOrientation: number = -1,
    readerParagraphCommentColor: string | null = null,
    readerParagraphCommentStyle: number = -1,
    readerBrightness: number = -1,
    readerAutoBrightness: boolean | null = null,
    readerAppearanceMode: number = -1,
    comicAppearanceMode: number = -1,
    readerAutoPageTurn: boolean | null = null,
    readerAutoPageTurnSeconds: number = -1,
    tabBarFollowScroll: boolean | null = null,
    readerFollowSystemBrightness: boolean | null = null,
    readerCustomFontColors: FqCustomColor[] | null = null,
    readerHeaderOffsetVp: number | null = null,
    readerFooterOffsetVp: number | null = null,
    readerSideAvoidVp: number | null = null,
    readerCustomParagraphColors: FqCustomColor[] | null = null,
    readerCustomBgColors: FqCustomColor[] | null = null,
    readerComicHeaderOffsetVp: number | null = null,
    readerComicFooterOffsetVp: number | null = null,
    readerComicShowHeaderFooter: boolean | null = null,
    readerComicSuperResolution: boolean | null = null) {
    this.themeMode = themeMode;
    this.themeColor = themeColor;
    this.themeCustomColor = themeCustomColor;
    this.backgroundAudio = backgroundAudio;
    this.startupTabIndexV2 = startupTabIndexV2;
    this.homeStyle = homeStyle;
    this.readerFontSize = readerFontSize;
    this.readerLineHeight = readerLineHeight;
    this.readerThemeIndex = readerThemeIndex;
    this.readerFlipIndex = readerFlipIndex;
    this.readerComicFlipIndex = readerComicFlipIndex;
    this.readerFontIndex = readerFontIndex;
    this.readerShowParagraphComment = readerShowParagraphComment;
    this.readerParagraphCommentColor = readerParagraphCommentColor;
    this.readerParagraphCommentStyle = readerParagraphCommentStyle;
    this.readerVolumeKeyPaging = readerVolumeKeyPaging;
    this.readerCustomThemes = readerCustomThemes;
    this.readerCustomThemeId = readerCustomThemeId;
    this.readerDialogueHighlightColor = readerDialogueHighlightColor;
    this.readerCustomDialogueColors = readerCustomDialogueColors;
    this.readerCustomParagraphColors = readerCustomParagraphColors;
    this.readerCustomBgColors = readerCustomBgColors;
    this.readerCustomFontColors = readerCustomFontColors;
    this.mineSettingsStyle = mineSettingsStyle;
    this.dramaPageEnabled = dramaPageEnabled;
    this.tabBarFollowScroll = tabBarFollowScroll;
    this.readerColumnMode = readerColumnMode;
    this.readerSystemFontFamily = readerSystemFontFamily;
    this.personalRecommend = personalRecommend;
    this.personalRecommendAccount = personalRecommendAccount;
    this.readerDialogueBgOn = readerDialogueBgOn;
    this.readerDialogueUnderlineOn = readerDialogueUnderlineOn;
    this.readerDialogueFontColorOn = readerDialogueFontColorOn;
    this.readerDialogueUnderlineStyle = readerDialogueUnderlineStyle;
    this.directReadMode = directReadMode;
    this.readerTapPagingMode = readerTapPagingMode;
    this.addShelfPickGroup = addShelfPickGroup;
    this.legadoExploreTabEnabled = legadoExploreTabEnabled;
    this.readerComicScreenOrientation = readerComicScreenOrientation;
    this.readerComicHeaderOffsetVp = readerComicHeaderOffsetVp;
    this.readerComicFooterOffsetVp = readerComicFooterOffsetVp;
    this.readerComicShowHeaderFooter = readerComicShowHeaderFooter;
    this.readerComicSuperResolution = readerComicSuperResolution;
    this.readerBrightness = readerBrightness;
    this.readerAutoBrightness = readerAutoBrightness;
    this.readerFollowSystemBrightness = readerFollowSystemBrightness;
    this.readerAppearanceMode = readerAppearanceMode;
    this.comicAppearanceMode = comicAppearanceMode;
    this.readerAutoPageTurn = readerAutoPageTurn;
    this.readerAutoPageTurnSeconds = readerAutoPageTurnSeconds;
    this.playback = playback;
    this.readerHeaderOffsetVp = readerHeaderOffsetVp;
    this.readerFooterOffsetVp = readerFooterOffsetVp;
    this.readerSideAvoidVp = readerSideAvoidVp;
  }
}

/** 备份内书架分组段：分组名 + 组内作品 id（采集时排除 local_ 与不在书架的书）+ 加锁标志。 */
export class FqBackupShelfGroup {
  readonly name: string;
  readonly books: string[];
  /** 分组是否加锁（旧备份无此字段 = false；应用内密码不进备份，仅恢复加锁标志）。 */
  readonly locked: boolean;

  constructor(name: string, books: string[], locked: boolean = false) {
    this.name = name;
    this.books = books;
    this.locked = locked;
  }
}

/** 采集/解析完成并通过校验的备份数据。 */
export class FqLibraryBackupData {
  readonly createdAt: number;
  readonly appVersion: string;
  readonly shelf: FqShelfItem[];
  readonly browse: FqBrowseItem[];
  readonly listen: FqListenRecord[];
  readonly watched: FqBackupWatched[];
  readonly reader: FqBackupReaderProgress[];
  readonly excludedLocalRecords: number;
  /** 应用设置段（v1 备份无此段时为 null，恢复时跳过）。 */
  readonly settings: FqBackupAppSettings | null;
  /** 书架分组段（旧备份无此段时为 null，恢复时跳过）。 */
  readonly groups: FqBackupShelfGroup[] | null;
  /** 短剧观看历史段（旧备份无此段时为 null，恢复时跳过）。 */
  readonly watchHistory: FqWatchHistoryRecord[] | null;
  /** 阅读书签段（旧备份无此段时为 null，恢复时跳过）。 */
  readonly bookmarks: FqBackupBookmark[] | null;
  /** TTS 引擎段（旧备份无此段时为 null，恢复时按 id 合并）。 */
  readonly ttsEngines: FqHttpTtsEngine[] | null;
  /** 分角色朗读方案段（旧备份无此段时为 null，恢复时按 id 合并）。 */
  readonly voiceCasts: FqVoiceCast[] | null;
  /** AI 说话人识别配置段（旧备份无此段时为 null，恢复时整体应用）。 */
  readonly voiceCastAi: FqVoiceAiConfig | null;
  /** Legado 书源段（旧备份无此段时为 null，恢复时按地址合并）。 */
  readonly legadoSources: FqLegadoSourceEntry[] | null;
  /** Legado 书源书收藏段（旧备份无此段时为 null，恢复时按 id 合并）。 */
  readonly legadoShelf: FqLegadoShelfRecord[] | null;
  /** 阅读正文替换规则段（旧备份无此段时为 null，恢复时按 id 合并）。 */
  readonly replaceRules: FqReplaceRule[] | null;
  /** 本书→朗读方案绑定段（旧备份无此段时为 null，恢复时按 bookId 覆盖）。 */
  readonly voiceBookCastBindings: FqVoiceBookCastBinding[] | null;
  /** AI 规则仓库段（旧备份无此段为 null，恢复时按 id 合并规则/补入全局与按书覆盖）。 */
  readonly voiceAiRules: Record<string, Object> | null;

  constructor(createdAt: number, appVersion: string, shelf: FqShelfItem[],
    browse: FqBrowseItem[], listen: FqListenRecord[], watched: FqBackupWatched[],
    reader: FqBackupReaderProgress[], excludedLocalRecords: number,
    settings: FqBackupAppSettings | null, groups: FqBackupShelfGroup[] | null = null,
    watchHistory: FqWatchHistoryRecord[] | null = null,
    bookmarks: FqBackupBookmark[] | null = null,
    ttsEngines: FqHttpTtsEngine[] | null = null,
    voiceCasts: FqVoiceCast[] | null = null,
    voiceCastAi: FqVoiceAiConfig | null = null,
    legadoSources: FqLegadoSourceEntry[] | null = null,
    legadoShelf: FqLegadoShelfRecord[] | null = null,
    replaceRules: FqReplaceRule[] | null = null,
    voiceBookCastBindings: FqVoiceBookCastBinding[] | null = null,
    voiceAiRules: Record<string, Object> | null = null) {
    this.createdAt = createdAt;
    this.appVersion = appVersion;
    this.shelf = shelf;
    this.browse = browse;
    this.listen = listen;
    this.watched = watched;
    this.reader = reader;
    this.excludedLocalRecords = excludedLocalRecords;
    this.settings = settings;
    this.groups = groups;
    this.watchHistory = watchHistory;
    this.bookmarks = bookmarks;
    this.ttsEngines = ttsEngines;
    this.voiceCasts = voiceCasts;
    this.voiceCastAi = voiceCastAi;
    this.legadoSources = legadoSources;
    this.legadoShelf = legadoShelf;
    this.replaceRules = replaceRules;
    this.voiceBookCastBindings = voiceBookCastBindings;
    this.voiceAiRules = voiceAiRules;
  }

  /** 已看集总数（预览统计用）。 */
  public episodeCount(): number {
    let total: number = 0;
    for (const entry of this.watched) {
      total += entry.episodes.length;
    }
    return total;
  }

  /** AI规则仓库规则条数（预览统计用；旧备份无此段返回 0）。 */
  public voiceAiRuleCount(): number {
    if (this.voiceAiRules === null) {
      return 0;
    }
    const rulesRaw: Object[] | null = fqAsArray(this.voiceAiRules['rules']);
    return rulesRaw !== null ? rulesRaw.length : 0;
  }
}

/** 恢复结果统计（页面提示文案用）。 */
export class FqLibraryBackupRestoreResult {
  readonly shelfAdded: number;
  readonly browseAdded: number;
  readonly listenAdded: number;
  readonly readerAdded: number;
  readonly episodesAdded: number;
  readonly progressAdded: number;
  /** 应用设置段是否已随恢复应用（v1 备份无设置段时为 false）。 */
  readonly settingsApplied: boolean;
  /** 播放设置段是否已随恢复应用（备份无播放段时为 false）。 */
  readonly playbackApplied: boolean;
  /** 书架分组段是否已随恢复应用（旧备份无分组段时为 false）。 */
  readonly groupsApplied: boolean;
  /** Legado 书源新增条数（旧备份无书源段/全部已存在时为 0）。 */
  readonly legadoSourcesAdded: number;
  /** Legado 书源书收藏新增条数（旧备份无此段/全部已存在时为 0）。 */
  readonly legadoShelfAdded: number;
  /** 正文替换规则新增条数（旧备份无此段/全部已存在时为 0）。 */
  readonly replaceRulesAdded: number;
  /** AI规则仓库合并条数（旧备份无此段时为 0）。 */
  readonly voiceAiRulesMerged: number;

  constructor(shelfAdded: number, browseAdded: number, listenAdded: number,
    readerAdded: number, episodesAdded: number, progressAdded: number,
    settingsApplied: boolean, playbackApplied: boolean = false,
    groupsApplied: boolean = false, legadoSourcesAdded: number = 0,
    legadoShelfAdded: number = 0, replaceRulesAdded: number = 0,
    voiceAiRulesMerged: number = 0) {
    this.shelfAdded = shelfAdded;
    this.browseAdded = browseAdded;
    this.listenAdded = listenAdded;
    this.readerAdded = readerAdded;
    this.episodesAdded = episodesAdded;
    this.progressAdded = progressAdded;
    this.settingsApplied = settingsApplied;
    this.playbackApplied = playbackApplied;
    this.groupsApplied = groupsApplied;
    this.legadoSourcesAdded = legadoSourcesAdded;
    this.legadoShelfAdded = legadoShelfAdded;
    this.replaceRulesAdded = replaceRulesAdded;
    this.voiceAiRulesMerged = voiceAiRulesMerged;
  }
}

export class FqLibraryBackup {
  /** 采集本机数据生成备份（排除 local_ 本地书记录并计数，其余字段过白名单校验）。 */
  public static async capture(): Promise<FqLibraryBackupData> {
    let excluded: number = 0;
    const shelf: FqShelfItem[] = [];
    for (const item of FqShelfStore.all()) {
      if (item.id.startsWith('local_')) {
        excluded++;
        continue;
      }
      fqBackupCheckId(item.id);
      fqBackupCheckKind(item.kind);
      shelf.push(new FqShelfItem(item.id, item.kind, item.title, fqBackupPortableCover(item.cover)));
    }
    const browse: FqBrowseItem[] = [];
    for (const item of FqBrowseStore.all()) {
      if (item.id.startsWith('local_')) {
        excluded++;
        continue;
      }
      fqBackupCheckId(item.id);
      fqBackupCheckKind(item.kind);
      browse.push(new FqBrowseItem(item.id, item.kind, item.title,
        fqBackupPortableCover(item.cover), item.visitedAt,
        item.legadoSourceUrl, item.legadoBookJson));
    }
    const listen: FqListenRecord[] = [];
    for (const record of FqAudioHistory.all()) {
      if (record.bookId.startsWith('local_')) {
        excluded++;
        continue;
      }
      fqBackupCheckId(record.bookId);
      listen.push(new FqListenRecord(record.bookId, record.chapterIndex, record.positionSec,
        record.durationSec, record.toneId, record.rate, record.completed, record.title,
        fqBackupPortableCover(record.cover), record.mode, record.updatedAt, record.cueText,
        record.chapterItemId));
    }
    const watchedIds: Map<string, Set<string>> = FqWatchedStore.allWatched();
    const watchedProgress: Map<string, FqWatchedProgress> = FqWatchedStore.allProgress();
    const seriesIds: Set<string> = new Set<string>();
    watchedIds.forEach((_ids: Set<string>, seriesId: string): void => {
      seriesIds.add(seriesId);
    });
    watchedProgress.forEach((_progress: FqWatchedProgress, seriesId: string): void => {
      seriesIds.add(seriesId);
    });
    const watched: FqBackupWatched[] = [];
    seriesIds.forEach((seriesId: string): void => {
      if (seriesId.startsWith('local_')) {
        excluded++;
        return;
      }
      fqBackupCheckId(seriesId);
      const ids: Set<string> | undefined = watchedIds.get(seriesId);
      const episodes: string[] = [];
      if (ids !== undefined) {
        ids.forEach((episodeId: string): void => {
          episodes.push(episodeId);
        });
      }
      const progress: FqWatchedProgress | null = watchedProgress.get(seriesId) ?? null;
      if (episodes.length > 0 || progress !== null) {
        watched.push(new FqBackupWatched(seriesId, episodes, progress));
      }
    });
    const reader: FqBackupReaderProgress[] = [];
    for (const bookId of FqReaderStore.progressBookIds()) {
      if (bookId.startsWith('local_')) {
        excluded++;
        continue;
      }
      const progress: FqReaderProgress = FqReaderStore.getProgress(bookId);
      if (progress.chapterIndex < 0) {
        continue;
      }
      reader.push(new FqBackupReaderProgress(bookId, progress.chapterIndex, progress.domPos,
        fqEncodeReadRanges(FqReaderStore.getReadChapters(bookId)), progress.percent,
        progress.updatedAt));
    }
    const readerSettings: FqReaderSettings = FqReaderStore.getSettings();
    // 自定义阅读主题：双模式参数（bgPath 取 basename）+ 背景图 base64 内嵌
    // （导入即压缩为小图；旧大图备份时再压缩；总预算超限的图降级为仅参数，不阻断备份）
    const customThemes: FqBackupCustomTheme[] = [];
    let bgBudget: number = FQ_BACKUP_BG_B64_TOTAL;
    for (const theme of readerSettings.customThemes) {
      const lightBgFile: string = fqBackupBaseName(theme.lightBgPath);
      const darkBgFile: string = fqBackupBaseName(theme.darkBgPath);
      let lightBgData: string = '';
      let darkBgData: string = '';
      if (lightBgFile.length > 0 && bgBudget > 0) {
        const bytes: ArrayBuffer | null =
          await FqReaderStore.loadBgBytesForBackup(lightBgFile, FQ_BACKUP_BG_RAW_MAX);
        if (bytes !== null) {
          lightBgData = buffer.from(bytes).toString('base64');
          bgBudget -= lightBgData.length;
        }
      }
      if (darkBgFile.length > 0 && bgBudget > 0) {
        const bytes: ArrayBuffer | null =
          await FqReaderStore.loadBgBytesForBackup(darkBgFile, FQ_BACKUP_BG_RAW_MAX);
        if (bytes !== null) {
          darkBgData = buffer.from(bytes).toString('base64');
          bgBudget -= darkBgData.length;
        }
      }
      customThemes.push(new FqBackupCustomTheme(theme.id, theme.name,
        lightBgFile, theme.lightFontColor, theme.lightFontSize,
        theme.lightFontIndex, theme.lightLineHeight,
        darkBgFile, theme.darkFontColor, theme.darkFontSize,
        theme.darkFontIndex, theme.darkLineHeight,
        lightBgData, darkBgData, theme.lightBgColor, theme.darkBgColor,
        theme.lightCustomFontId, theme.darkCustomFontId,
        fqBackupDialogueFromConfig(theme.lightDialogue),
        fqBackupDialogueFromConfig(theme.darkDialogue),
        theme.lightSystemFontFamily, theme.darkSystemFontFamily,
        theme.lightHeaderOffset, theme.lightHeaderOffsetOn,
        theme.lightFooterOffset, theme.lightFooterOffsetOn,
        theme.lightSideAvoid, theme.lightSideAvoidOn,
        theme.darkHeaderOffset, theme.darkHeaderOffsetOn,
        theme.darkFooterOffset, theme.darkFooterOffsetOn,
        theme.darkSideAvoid, theme.darkSideAvoidOn));
    }
    const playback: FqBackupPlaybackSettings = new FqBackupPlaybackSettings(
      FqAppSettingsStore.getDanmakuAlphaPercent(),
      FqAppSettingsStore.getDanmakuSpeedTier(),
      FqAppSettingsStore.getDanmakuLineCount(),
      FqAppSettingsStore.getDanmakuLineSpaceTier(),
      FqAppSettingsStore.getDanmakuSizeTier(),
      FqAppSettingsStore.isDanmakuBgTransparent(),
      FqAppSettingsStore.isVideoHwdec(),
      FqAppSettingsStore.getVideoQualityPref(),
      FqAppSettingsStore.getDramaAutoCacheAhead(),
      FqAppSettingsStore.isDramaAutoCacheWifiOnly(),
      FqAppSettingsStore.isPipVideoEnabled(),
      FqAppSettingsStore.getTtsPerson(),
      FqAppSettingsStore.getTtsRate(),
      FqAppSettingsStore.getVideoFanqieOnly(),
      FqAppSettingsStore.isVideoHgSignSdk(),
      FqAppSettingsStore.isVideoDanmakuOn(),
      FqAppSettingsStore.getVideoPlaybackRate(),
      FqAppSettingsStore.isVideoFillScreen(),
      FqAppSettingsStore.isVideoCrossSeasonNext(),
      FqAppSettingsStore.getTtsEngineId(),
      FqAppSettingsStore.getTtsCastId(),
      FqAppSettingsStore.getListenControlStyle(),
      FqAppSettingsStore.isVideoGestureGuideShown(),
      FqAppSettingsStore.isVideoFullscreenGestureGuideShown(),
      FqAppSettingsStore.getVideoLongPressBoostSpeed(),
      FqAppSettingsStore.getSleepTimerMode(),
      FqAppSettingsStore.getSleepTimerType(),
      FqAppSettingsStore.getSleepTimerMinutes(),
      FqAppSettingsStore.getSleepTimerDeadline(),
      FqAppSettingsStore.getSleepTimerChapters());
    const settings: FqBackupAppSettings = new FqBackupAppSettings(
      FqAppSettingsStore.getThemeMode(),
      FqAppSettingsStore.getThemeColor(),
      FqAppSettingsStore.getThemeCustomColor(),
      FqAppSettingsStore.isBackgroundAudio(),
      readerSettings.fontSize,
      readerSettings.lineHeight,
      readerSettings.themeIndex,
      readerSettings.flipIndex,
      readerSettings.comicFlipIndex,
      readerSettings.fontIndex,
      readerSettings.showParagraphComment,
      readerSettings.volumeKeyPaging,
      customThemes,
      readerSettings.customThemeId,
      playback,
      FqAppSettingsStore.getStartupTabIndex(),
      FqAppSettingsStore.getHomeStyle(),
      readerSettings.dialogueHighlightColor,
      readerSettings.customDialogueColors,
      FqAppSettingsStore.getMineSettingsStyle(),
      FqAppSettingsStore.getDramaPageEnabled(),
      readerSettings.columnMode,
      // 系统字体族仅在字体档 4 生效时采集（否则 null，恢复时跳过不重置本机选择）
      readerSettings.fontIndex === 4 && readerSettings.systemFontFamily.length > 0
        ? readerSettings.systemFontFamily : null,
      FqAppSettingsStore.getPersonalRecommend(),
      FqAppSettingsStore.getPersonalRecommendAccount(),
      readerSettings.dialogueBgOn,
      readerSettings.dialogueUnderlineOn,
      readerSettings.dialogueFontColorOn,
      readerSettings.dialogueUnderlineStyle,
      FqAppSettingsStore.getDirectReadMode(),
      readerSettings.tapPagingMode,
      FqAppSettingsStore.isAddShelfPickGroupEnabled(),
      FqAppSettingsStore.getLegadoExploreTabEnabled(),
      readerSettings.comicScreenOrientation,
      readerSettings.paragraphCommentColor,
      readerSettings.paragraphCommentStyle,
      readerSettings.readerBrightness,
      readerSettings.readerAutoBrightness,
      readerSettings.readerAppearanceMode,
      readerSettings.comicAppearanceMode,
      readerSettings.autoPageTurn,
      readerSettings.autoPageTurnSeconds,
      FqAppSettingsStore.isTabBarFollowScrollEnabled(),
      readerSettings.readerFollowSystemBrightness,
      readerSettings.customFontColors,
      readerSettings.headerOffsetVp,
      readerSettings.footerOffsetVp,
      readerSettings.sideAvoidVp,
      readerSettings.customParagraphColors,
      readerSettings.customBgColors,
      readerSettings.comicHeaderOffsetVp,
      readerSettings.comicFooterOffsetVp,
      readerSettings.comicShowHeaderFooter,
      readerSettings.comicSuperResolution);
    // 短剧观看历史段（短剧页「最近」频道）：local_ 排除，封面可移植化
    const watchHistory: FqWatchHistoryRecord[] = [];
    for (const record of FqWatchedStore.historyAll()) {
      if (record.id.startsWith('local_')) {
        excluded++;
        continue;
      }
      fqBackupCheckId(record.id);
      watchHistory.push(new FqWatchHistoryRecord(record.id, record.kind, record.title,
        fqBackupPortableCover(record.cover), record.episodeId, record.episodeIndex,
        record.position, record.duration, record.percent, record.updatedAt));
    }
    // 书架分组段：分组 + 组内作品（仅书架内可移植书；local_ 与不在书架的书排除）
    const shelfIdSet: Set<string> = new Set<string>();
    for (const item of shelf) {
      shelfIdSet.add(item.id);
    }
    const groups: FqBackupShelfGroup[] = [];
    for (const group of FqShelfGroupStore.all()) {
      const books: string[] = [];
      for (const bookId of FqShelfGroupStore.booksOf(group.id)) {
        if (shelfIdSet.has(bookId)) {
          books.push(bookId);
        }
      }
      groups.push(new FqBackupShelfGroup(group.name, books, group.locked));
    }
    // 阅读书签段：local_ 排除（本地书依赖设备本地文件）
    const bookmarks: FqBackupBookmark[] = [];
    for (const item of FqReaderBookmarkStore.all()) {
      if (item.bookId.startsWith('local_')) {
        excluded++;
        continue;
      }
      fqBackupCheckId(item.bookId);
      bookmarks.push(new FqBackupBookmark(item.bookId, item.chapterIndex, item.chapterItemId,
        item.chapterTitle, item.domPos, item.excerpt, item.createdAt));
    }
    // TTS 引擎段：用户导入的 httpTTS 引擎全量（含停用项；恢复按 id 合并）。
    // 内置 Edge 引擎（builtin-edge-*）随版本内置、由引擎管理页恢复，不进备份。
    const ttsEngines: FqHttpTtsEngine[] = [];
    for (const engine of FqTtsEngineStore.all()) {
      if (fqTtsIsBuiltinEdgeId(engine.id)) {
        continue;
      }
      ttsEngines.push(engine);
    }
    // 分角色朗读方案段：全量方案（恢复按 id 合并，备份覆盖同 id）。
    const voiceCasts: FqVoiceCast[] = [];
    for (const cast of FqVoiceCastStore.all()) {
      voiceCasts.push(cast);
    }
    // AI 说话人识别配置段（全局共享；随方案段一起备份）。
    const voiceCastAi: FqVoiceAiConfig = FqVoiceCastStore.getAiConfig();
    // 本书→方案绑定段（每书一套；恢复按 bookId 覆盖）。
    const voiceBookCastBindings: FqVoiceBookCastBinding[] = [];
    for (const binding of FqVoiceCastStore.allBindings()) {
      voiceBookCastBindings.push(binding);
    }
    // Legado 书源段：全量书源（含停用项；恢复按 bookSourceUrl 合并）。
    const legadoSources: FqLegadoSourceEntry[] = [];
    for (const entry of fqLegadoSources().all()) {
      legadoSources.push(entry);
    }
    // Legado 书源书收藏段：全量记录（恢复按 id 合并）。
    const legadoShelf: FqLegadoShelfRecord[] = [];
    for (const record of fqLegadoShelf().all()) {
      legadoShelf.push(record);
    }
    // 正文替换规则段：全量规则（恢复按 id 合并，本机已有不覆盖）。
    const replaceRules: FqReplaceRule[] = [];
    for (const rule of FqReplaceRules.all()) {
      replaceRules.push(rule);
    }
    return new FqLibraryBackupData(Date.now(), FqLibraryBackup.appVersion(),
      shelf, browse, listen, watched, reader, excluded, settings, groups, watchHistory,
      bookmarks, ttsEngines, voiceCasts, voiceCastAi, legadoSources, legadoShelf,
      replaceRules, voiceBookCastBindings, FqVoiceRuleStore.exportPayload());
  }

  /** 序列化为备份 JSON 文本（体积超限抛错）。 */
  public static encode(data: FqLibraryBackupData): string {
    const root: Record<string, Object> = {};
    root['format'] = FQ_BACKUP_FORMAT;
    root['version'] = FQ_BACKUP_VERSION;
    root['createdAt'] = data.createdAt;
    root['appVersion'] = data.appVersion;
    root['excludedLocalRecords'] = data.excludedLocalRecords;
    const shelf: Object[] = [];
    for (const item of data.shelf) {
      const rec: Record<string, Object> = {};
      rec['id'] = item.id;
      rec['kind'] = item.kind;
      rec['title'] = item.title;
      rec['cover'] = item.cover;
      shelf.push(rec);
    }
    root['shelf'] = shelf;
    const browse: Object[] = [];
    for (const item of data.browse) {
      const rec: Record<string, Object> = {};
      rec['id'] = item.id;
      rec['kind'] = item.kind;
      rec['title'] = item.title;
      rec['cover'] = item.cover;
      rec['visitedAt'] = item.visitedAt;
      if (item.legadoSourceUrl.length > 0 || item.legadoBookJson.length > 0) {
        rec['legadoSourceUrl'] = item.legadoSourceUrl;
        rec['legadoBookJson'] = item.legadoBookJson;
      }
      browse.push(rec);
    }
    root['browse'] = browse;
    const listen: Object[] = [];
    for (const record of data.listen) {
      const rec: Record<string, Object> = {};
      rec['bookId'] = record.bookId;
      rec['chapterIndex'] = record.chapterIndex;
      rec['positionSec'] = record.positionSec;
      rec['durationSec'] = record.durationSec;
      rec['toneId'] = record.toneId;
      rec['rate'] = record.rate;
      rec['completed'] = record.completed;
      rec['title'] = record.title;
      rec['cover'] = record.cover;
      rec['mode'] = record.mode;
      listen.push(rec);
    }
    root['listen'] = listen;
    const watched: Object[] = [];
    for (const entry of data.watched) {
      const rec: Record<string, Object> = {};
      rec['seriesId'] = entry.seriesId;
      const episodes: Object[] = [];
      for (const episodeId of entry.episodes) {
        episodes.push(episodeId);
      }
      rec['episodes'] = episodes;
      if (entry.progress !== null) {
        const progressRec: Record<string, Object> = {};
        progressRec['episodeId'] = entry.progress.episodeId;
        progressRec['position'] = entry.progress.position;
        progressRec['duration'] = entry.progress.duration;
        if (entry.progress.percent >= 0) {
          progressRec['percent'] = entry.progress.percent;
        }
        rec['progress'] = progressRec;
      }
      watched.push(rec);
    }
    root['watched'] = watched;
    // 短剧观看历史段（旧备份无此段）
    if (data.watchHistory !== null) {
      const watchHistory: Object[] = [];
      for (const record of data.watchHistory) {
        const rec: Record<string, Object> = {};
        rec['id'] = record.id;
        rec['kind'] = record.kind;
        rec['title'] = record.title;
        rec['cover'] = record.cover;
        rec['episodeId'] = record.episodeId;
        rec['episodeIndex'] = record.episodeIndex;
        rec['position'] = record.position;
        rec['duration'] = record.duration;
        if (record.percent >= 0) {
          rec['percent'] = record.percent;
        }
        rec['updatedAt'] = record.updatedAt;
        watchHistory.push(rec);
      }
      root['watchHistory'] = watchHistory;
    }
    const reader: Object[] = [];
    for (const entry of data.reader) {
      const rec: Record<string, Object> = {};
      rec['bookId'] = entry.bookId;
      rec['chapterIndex'] = entry.chapterIndex;
      rec['domPos'] = entry.domPos;
      rec['read'] = entry.readRanges;
      if (entry.percent >= 0) {
        rec['percent'] = entry.percent;
      }
      if (entry.updatedAt > 0) {
        rec['updatedAt'] = entry.updatedAt;
      }
      reader.push(rec);
    }
    root['reader'] = reader;
    // 阅读书签段（旧备份无此段）
    if (data.bookmarks !== null) {
      const bookmarks: Object[] = [];
      for (const item of data.bookmarks) {
        const rec: Record<string, Object> = {};
        rec['bookId'] = item.bookId;
        rec['chapterIndex'] = item.chapterIndex;
        rec['chapterItemId'] = item.chapterItemId;
        rec['chapterTitle'] = item.chapterTitle;
        rec['domPos'] = item.domPos;
        rec['excerpt'] = item.excerpt;
        rec['createdAt'] = item.createdAt;
        bookmarks.push(rec);
      }
      root['bookmarks'] = bookmarks;
    }
    // 书架分组段（旧备份无此段）
    if (data.groups !== null) {
      const groups: Object[] = [];
      for (const group of data.groups) {
        const rec: Record<string, Object> = {};
        rec['name'] = group.name;
        rec['locked'] = group.locked;
        const books: Object[] = [];
        for (const bookId of group.books) {
          books.push(bookId);
        }
        rec['books'] = books;
        groups.push(rec);
      }
      root['groups'] = groups;
    }
    if (data.settings !== null) {
      const settings: Record<string, Object> = {};
      settings['themeMode'] = data.settings.themeMode;
      settings['themeColor'] = data.settings.themeColor;
      settings['themeCustomColor'] = data.settings.themeCustomColor;
      settings['backgroundAudio'] = data.settings.backgroundAudio;
      settings['startupTabIndexV2'] = data.settings.startupTabIndexV2;
      settings['homeStyle'] = data.settings.homeStyle;
      settings['readerFontSize'] = data.settings.readerFontSize;
      settings['readerLineHeight'] = data.settings.readerLineHeight;
      settings['readerThemeIndex'] = data.settings.readerThemeIndex;
      settings['readerFlipIndex'] = data.settings.readerFlipIndex;
      settings['readerColumnMode'] = data.settings.readerColumnMode;
      settings['readerComicFlipIndex'] = data.settings.readerComicFlipIndex;
      settings['readerFontIndex'] = data.settings.readerFontIndex;
      settings['readerShowParagraphComment'] = data.settings.readerShowParagraphComment;
      if (data.settings.readerHeaderOffsetVp !== null) {
        settings['readerHeaderOffsetVp'] = data.settings.readerHeaderOffsetVp;
      }
      if (data.settings.readerFooterOffsetVp !== null) {
        settings['readerFooterOffsetVp'] = data.settings.readerFooterOffsetVp;
      }
      if (data.settings.readerSideAvoidVp !== null) {
        settings['readerSideAvoidVp'] = data.settings.readerSideAvoidVp;
      }
      settings['readerParagraphCommentColor'] = data.settings.readerParagraphCommentColor ?? '';
      if (data.settings.readerParagraphCommentStyle >= 0) {
        settings['readerParagraphCommentStyle'] = data.settings.readerParagraphCommentStyle;
      }
      settings['readerVolumeKeyPaging'] = data.settings.readerVolumeKeyPaging;
      // 阅读页/漫画页菜单侧边控件（亮度 / 自动亮度 / 阅读模式）
      settings['readerBrightness'] = data.settings.readerBrightness;
      if (data.settings.readerAutoBrightness !== null) {
        settings['readerAutoBrightness'] = data.settings.readerAutoBrightness;
      }
      if (data.settings.readerFollowSystemBrightness !== null) {
        settings['readerFollowSystemBrightness'] = data.settings.readerFollowSystemBrightness;
      }
      if (data.settings.readerAppearanceMode >= 0) {
        settings['readerAppearanceMode'] = data.settings.readerAppearanceMode;
      }
      if (data.settings.comicAppearanceMode >= 0) {
        settings['comicAppearanceMode'] = data.settings.comicAppearanceMode;
      }
      // 阅读页自动翻页开关与间隔
      if (data.settings.readerAutoPageTurn !== null) {
        settings['readerAutoPageTurn'] = data.settings.readerAutoPageTurn;
      }
      if (data.settings.readerAutoPageTurnSeconds >= 0) {
        settings['readerAutoPageTurnSeconds'] = data.settings.readerAutoPageTurnSeconds;
      }
      const customThemes: Object[] = [];
      for (const theme of data.settings.readerCustomThemes) {
        const themeRec: Record<string, Object> = {};
        themeRec['id'] = theme.id;
        themeRec['name'] = theme.name;
        themeRec['lightBgFile'] = theme.lightBgFile;
        themeRec['lightBgColor'] = theme.lightBgColor;
        themeRec['lightFontColor'] = theme.lightFontColor;
        themeRec['lightFontSize'] = theme.lightFontSize;
        themeRec['lightFontIndex'] = theme.lightFontIndex;
        themeRec['lightLineHeight'] = theme.lightLineHeight;
        themeRec['lightHeaderOffsetOn'] = theme.lightHeaderOffsetOn;
        themeRec['lightHeaderOffset'] = theme.lightHeaderOffset;
        themeRec['lightFooterOffsetOn'] = theme.lightFooterOffsetOn;
        themeRec['lightFooterOffset'] = theme.lightFooterOffset;
        themeRec['lightSideAvoidOn'] = theme.lightSideAvoidOn;
        themeRec['lightSideAvoid'] = theme.lightSideAvoid;
        themeRec['darkBgFile'] = theme.darkBgFile;
        themeRec['darkBgColor'] = theme.darkBgColor;
        themeRec['darkFontColor'] = theme.darkFontColor;
        themeRec['darkFontSize'] = theme.darkFontSize;
        themeRec['darkFontIndex'] = theme.darkFontIndex;
        themeRec['darkLineHeight'] = theme.darkLineHeight;
        themeRec['darkHeaderOffsetOn'] = theme.darkHeaderOffsetOn;
        themeRec['darkHeaderOffset'] = theme.darkHeaderOffset;
        themeRec['darkFooterOffsetOn'] = theme.darkFooterOffsetOn;
        themeRec['darkFooterOffset'] = theme.darkFooterOffset;
        themeRec['darkSideAvoidOn'] = theme.darkSideAvoidOn;
        themeRec['darkSideAvoid'] = theme.darkSideAvoid;
        themeRec['lightCustomFontId'] = theme.lightCustomFontId;
        themeRec['darkCustomFontId'] = theme.darkCustomFontId;
        const lightDialogueRec: Record<string, Object> = {};
        lightDialogueRec['override'] = theme.lightDialogue.override;
        const darkDialogueRec: Record<string, Object> = {};
        darkDialogueRec['override'] = theme.darkDialogue.override;
        if (theme.lightDialogue.override) {
          lightDialogueRec['bgOn'] = theme.lightDialogue.bgOn;
          lightDialogueRec['underlineOn'] = theme.lightDialogue.underlineOn;
          lightDialogueRec['fontColorOn'] = theme.lightDialogue.fontColorOn;
          lightDialogueRec['underlineStyle'] = theme.lightDialogue.underlineStyle;
          lightDialogueRec['color'] = theme.lightDialogue.color;
        }
        if (theme.darkDialogue.override) {
          darkDialogueRec['bgOn'] = theme.darkDialogue.bgOn;
          darkDialogueRec['underlineOn'] = theme.darkDialogue.underlineOn;
          darkDialogueRec['fontColorOn'] = theme.darkDialogue.fontColorOn;
          darkDialogueRec['underlineStyle'] = theme.darkDialogue.underlineStyle;
          darkDialogueRec['color'] = theme.darkDialogue.color;
        }
        themeRec['lightDialogue'] = lightDialogueRec;
        themeRec['darkDialogue'] = darkDialogueRec;
        // 主题级系统字体族（fontIndex=4 时生效；旧备份无此字段为空串）
        themeRec['lightSystemFontFamily'] = theme.lightSystemFontFamily;
        themeRec['darkSystemFontFamily'] = theme.darkSystemFontFamily;
        if (theme.lightBgData.length > 0) {
          themeRec['lightBgData'] = theme.lightBgData;
        }
        if (theme.darkBgData.length > 0) {
          themeRec['darkBgData'] = theme.darkBgData;
        }
        customThemes.push(themeRec);
      }
      settings['readerCustomThemes'] = customThemes;
      settings['readerCustomThemeId'] = data.settings.readerCustomThemeId;
      // 系统字体族（fontIndex=4 生效；旧备份无此字段跳过）
      if (data.settings.readerSystemFontFamily !== null) {
        settings['readerSystemFontFamily'] = data.settings.readerSystemFontFamily;
      }
      // 对话高亮色（空串 = 关闭；旧备份无此字段）
      settings['readerDialogueHighlightColor'] = data.settings.readerDialogueHighlightColor ?? '';
      // 自定义对话高亮色板（[{color,name}] 新格式；旧备份无此字段跳过）
      if (data.settings.readerCustomDialogueColors !== null) {
        const dialogueColorRecs: Object[] = [];
        for (const item of data.settings.readerCustomDialogueColors) {
          const rec: Record<string, Object> = {};
          rec['color'] = item.color;
          rec['name'] = item.name;
          dialogueColorRecs.push(rec);
        }
        settings['readerCustomDialogueColors'] = dialogueColorRecs;
      }
      // 自定义段评色板（[{color,name}]；旧备份无此字段跳过）
      if (data.settings.readerCustomParagraphColors !== null) {
        const paragraphColorRecs: Object[] = [];
        for (const item of data.settings.readerCustomParagraphColors) {
          const rec: Record<string, Object> = {};
          rec['color'] = item.color;
          rec['name'] = item.name;
          paragraphColorRecs.push(rec);
        }
        settings['readerCustomParagraphColors'] = paragraphColorRecs;
      }
      // 自定义主题背景色板（[{color,name}]；旧备份无此字段跳过）
      if (data.settings.readerCustomBgColors !== null) {
        const bgColorRecs: Object[] = [];
        for (const item of data.settings.readerCustomBgColors) {
          const rec: Record<string, Object> = {};
          rec['color'] = item.color;
          rec['name'] = item.name;
          bgColorRecs.push(rec);
        }
        settings['readerCustomBgColors'] = bgColorRecs;
      }
      // 自定义字色板（[{color,name}]；旧备份无此字段跳过）
      if (data.settings.readerCustomFontColors !== null) {
        const fontColorRecs: Object[] = [];
        for (const item of data.settings.readerCustomFontColors) {
          const rec: Record<string, Object> = {};
          rec['color'] = item.color;
          rec['name'] = item.name;
          fontColorRecs.push(rec);
        }
        settings['readerCustomFontColors'] = fontColorRecs;
      }
      // 对话高亮形式三开关（旧备份无此字段跳过）
      if (data.settings.readerDialogueBgOn !== null) {
        settings['readerDialogueBgOn'] = data.settings.readerDialogueBgOn;
      }
      if (data.settings.readerDialogueUnderlineOn !== null) {
        settings['readerDialogueUnderlineOn'] = data.settings.readerDialogueUnderlineOn;
      }
      if (data.settings.readerDialogueFontColorOn !== null) {
        settings['readerDialogueFontColorOn'] = data.settings.readerDialogueFontColorOn;
      }
      // 下划线线型（旧备份无此字段跳过）
      if (data.settings.readerDialogueUnderlineStyle >= 0) {
        settings['readerDialogueUnderlineStyle'] = data.settings.readerDialogueUnderlineStyle;
      }
      settings['mineSettingsStyle'] = data.settings.mineSettingsStyle;
      // 启用短剧页开关（旧备份无此字段跳过）
      if (data.settings.dramaPageEnabled !== null) {
        settings['dramaPageEnabled'] = data.settings.dramaPageEnabled;
      }
      // 悬浮底栏跟随滑动显隐（旧备份无此字段跳过）
      if (data.settings.tabBarFollowScroll !== null) {
        settings['tabBarFollowScroll'] = data.settings.tabBarFollowScroll;
      }
      // 账号个性化推荐开关（旧备份无此字段跳过）
      if (data.settings.personalRecommend !== null) {
        settings['personalRecommend'] = data.settings.personalRecommend;
      }
      // 推荐账号（旧备份无此字段跳过）
      if (data.settings.personalRecommendAccount !== null) {
        settings['personalRecommendAccount'] = data.settings.personalRecommendAccount;
      }
      // 点击书籍直接进入阅读档位（旧备份无此字段跳过）
      if (data.settings.directReadMode >= 0) {
        settings['directReadMode'] = data.settings.directReadMode;
      }
      // 屏幕区域点击翻页模式（旧备份无此字段跳过）
      if (data.settings.readerTapPagingMode >= 0) {
        settings['readerTapPagingMode'] = data.settings.readerTapPagingMode;
      }
      // 漫画屏幕方向（旧备份无此字段跳过）
      if (data.settings.readerComicScreenOrientation >= 0) {
        settings['readerComicScreenOrientation'] = data.settings.readerComicScreenOrientation;
      }
      // 漫画眉页/眉脚偏移与显示开关（旧备份无此字段跳过）
      if (data.settings.readerComicHeaderOffsetVp !== null) {
        settings['readerComicHeaderOffsetVp'] = data.settings.readerComicHeaderOffsetVp;
      }
      if (data.settings.readerComicFooterOffsetVp !== null) {
        settings['readerComicFooterOffsetVp'] = data.settings.readerComicFooterOffsetVp;
      }
      if (data.settings.readerComicShowHeaderFooter !== null) {
        settings['readerComicShowHeaderFooter'] = data.settings.readerComicShowHeaderFooter;
      }
      if (data.settings.readerComicSuperResolution !== null) {
        settings['readerComicSuperResolution'] = data.settings.readerComicSuperResolution;
      }
      // 加入书架时可选分组（旧备份无此字段跳过）
      if (data.settings.addShelfPickGroup !== null) {
        settings['addShelfPickGroup'] = data.settings.addShelfPickGroup;
      }
      // 开启书源发现页签（旧备份无此字段跳过）
      if (data.settings.legadoExploreTabEnabled !== null) {
        settings['legadoExploreTabEnabled'] = data.settings.legadoExploreTabEnabled;
      }
      if (data.settings.playback !== null) {
        const playback: Record<string, Object> = {};
        playback['danmakuAlphaPercent'] = data.settings.playback.danmakuAlphaPercent;
        playback['danmakuSpeedTier'] = data.settings.playback.danmakuSpeedTier;
        playback['danmakuLineCount'] = data.settings.playback.danmakuLineCount;
        playback['danmakuLineSpaceTier'] = data.settings.playback.danmakuLineSpaceTier;
        playback['danmakuSizeTier'] = data.settings.playback.danmakuSizeTier;
        playback['danmakuBgTransparent'] = data.settings.playback.danmakuBgTransparent;
        playback['videoHwdec'] = data.settings.playback.videoHwdec;
        playback['videoQualityPref'] = data.settings.playback.videoQualityPref ?? '';
        playback['dramaAutoCacheAhead'] = data.settings.playback.dramaAutoCacheAhead;
        playback['dramaAutoCacheWifiOnly'] = data.settings.playback.dramaAutoCacheWifiOnly;
        playback['pipVideo'] = data.settings.playback.pipVideo;
        playback['ttsPerson'] = data.settings.playback.ttsPerson;
        playback['ttsRate'] = data.settings.playback.ttsRate;
        playback['videoFanqieOnly'] = data.settings.playback.videoFanqieOnly === true;
        playback['videoHgSignSdk'] = data.settings.playback.videoHgSignSdk === true;
        playback['videoDanmakuOn'] = data.settings.playback.videoDanmakuOn === true;
        playback['videoPlaybackRate'] = data.settings.playback.videoPlaybackRate ?? 1;
        playback['videoFillScreen'] = data.settings.playback.videoFillScreen === true;
        playback['videoCrossSeasonNext'] = data.settings.playback.videoCrossSeasonNext === true;
        // 朗读引擎（旧备份无此字段跳过，恢复时目标引擎须存在才应用）
        if (data.settings.playback.ttsEngineId !== null) {
          playback['ttsEngineId'] = data.settings.playback.ttsEngineId;
        }
        // 分角色朗读方案（旧备份无此字段跳过；'' = 关闭分角色朗读）
        if (data.settings.playback.ttsCastId !== null) {
          playback['ttsCastId'] = data.settings.playback.ttsCastId;
        }
        // 听书播控样式（旧备份无此字段跳过）
        if (data.settings.playback.listenControlStyle !== null) {
          playback['listenControlStyle'] = data.settings.playback.listenControlStyle;
        }
        // 视频手势操作说明已展示（旧备份无此字段跳过）
        if (data.settings.playback.videoGestureGuideShown !== null) {
          playback['videoGestureGuideShown'] = data.settings.playback.videoGestureGuideShown;
        }
        // 全屏手势操作说明已展示（旧备份无此字段跳过）
        if (data.settings.playback.videoFullscreenGestureGuideShown !== null) {
          playback['videoFullscreenGestureGuideShown'] =
            data.settings.playback.videoFullscreenGestureGuideShown;
        }
        // 右侧屏幕长按加速倍数（旧备份无此字段跳过）
        if (data.settings.playback.videoLongPressBoostSpeed !== null) {
          playback['videoLongPressBoostSpeed'] = data.settings.playback.videoLongPressBoostSpeed;
        }
        // 听书定时关闭生效方式与全局生效参数（旧备份无此字段跳过）
        if (data.settings.playback.sleepTimerMode !== null) {
          playback['sleepTimerMode'] = data.settings.playback.sleepTimerMode;
        }
        if (data.settings.playback.sleepTimerType !== null) {
          playback['sleepTimerType'] = data.settings.playback.sleepTimerType;
        }
        if (data.settings.playback.sleepTimerMinutes !== null) {
          playback['sleepTimerMinutes'] = data.settings.playback.sleepTimerMinutes;
        }
        if (data.settings.playback.sleepTimerDeadline !== null) {
          playback['sleepTimerDeadline'] = data.settings.playback.sleepTimerDeadline;
        }
        if (data.settings.playback.sleepTimerChapters !== null) {
          playback['sleepTimerChapters'] = data.settings.playback.sleepTimerChapters;
        }
        settings['playback'] = playback;
      }
      root['settings'] = settings;
    }
    // TTS 引擎段（旧备份无此段）
    if (data.ttsEngines !== null) {
      const ttsEngines: Object[] = [];
      for (const engine of data.ttsEngines) {
        ttsEngines.push(engine.toRecord());
      }
      root['ttsEngines'] = ttsEngines;
    }
    // 分角色朗读方案段（旧备份无此段）
    if (data.voiceCasts !== null) {
      const voiceCasts: Object[] = [];
      for (const cast of data.voiceCasts) {
        voiceCasts.push(cast.toRecord());
      }
      root['voiceCasts'] = voiceCasts;
    }
    // AI 说话人识别配置段（旧备份无此段）
    if (data.voiceCastAi !== null) {
      root['voiceCastAi'] = data.voiceCastAi.toRecord();
    }
    // 本书→方案绑定段（旧备份无此段）
    if (data.voiceBookCastBindings !== null) {
      const bindings: Object[] = [];
      for (const binding of data.voiceBookCastBindings) {
        bindings.push(binding.toRecord());
      }
      root['voiceBookCastBindings'] = bindings;
    }
    // AI 规则仓库段（旧备份无此段）
    if (data.voiceAiRules !== null) {
      root['voiceAiRules'] = data.voiceAiRules;
    }
    // Legado 书源段（旧备份无此段）
    if (data.legadoSources !== null) {
      const legadoSources: Object[] = [];
      for (const entry of data.legadoSources) {
        legadoSources.push(entry.toRecord());
      }
      root['legadoSources'] = legadoSources;
    }
    // Legado 书源书收藏段（旧备份无此段）
    if (data.legadoShelf !== null) {
      const legadoShelf: Object[] = [];
      for (const record of data.legadoShelf) {
        legadoShelf.push(record.toRecord());
      }
      root['legadoShelf'] = legadoShelf;
    }
    // 正文替换规则段（旧备份无此段）
    if (data.replaceRules !== null) {
      const rules: Object[] = [];
      for (const rule of data.replaceRules) {
        rules.push(rule.toRecord());
      }
      root['replaceRules'] = rules;
    }
    const text: string = JSON.stringify(root);
    if (fqBackupUtf8Length(text) > FQ_BACKUP_MAX_BYTES) {
      throw new Error('备份数据超过 16 MB');
    }
    return text;
  }

  /** 解析并全量校验备份文本；任何字段不合规即抛错（中文消息直呈用户）。 */
  public static decode(text: string): FqLibraryBackupData {
    let clean: string = text;
    if (clean.startsWith('\uFEFF')) {
      clean = clean.substring(1);
    }
    let parsed: Object | null = null;
    try {
      parsed = JSON.parse(clean);
    } catch (error) {
      throw new Error('文件不是有效的 UTF-8 JSON 备份');
    }
    const root: Record<string, Object> | null = fqAsRecord(parsed);
    if (root === null) {
      throw new Error('文件不是有效的 UTF-8 JSON 备份');
    }
    const versionRaw: Object | undefined = root['version'];
    if (fqStr(root, 'format') !== FQ_BACKUP_FORMAT ||
      (versionRaw !== 1 && versionRaw !== 2 && versionRaw !== 3)) {
      throw new Error('不是受支持的备份文件，请使用本应用导出的备份');
    }
    // 备份版本号（1/2/3）：v3 起阅读主题含青绿预设与主题级自定义字体，
    // v2 及以前的 readerThemeIndex（2=夜间 3=自定义）需迁移到新档位（3=夜间 4=自定义）。
    const backupVersion: number = versionRaw === 3 ? 3 : (versionRaw === 2 ? 2 : 1);
    const createdAt: number = fqBackupCheckInt(root, 'createdAt', FQ_BACKUP_MAX_TIME);
    const appVersion: string = root['appVersion'] === undefined
      ? '' : fqBackupCheckText(root, 'appVersion');
    const shelf: FqShelfItem[] = [];
    const shelfIds: Set<string> = new Set<string>();
    for (const value of fqBackupCheckList(root['shelf'])) {
      const rec: Record<string, Object> | null = fqAsRecord(value);
      if (rec === null) {
        throw new Error('备份收藏记录格式无效');
      }
      fqBackupCheckKind(fqStr(rec, 'kind'));
      const id: string = fqBackupCheckId(fqStr(rec, 'id'));
      if (shelfIds.has(id)) {
        throw new Error('备份中有重复的收藏');
      }
      shelfIds.add(id);
      shelf.push(new FqShelfItem(id, fqStr(rec, 'kind'),
        fqBackupCheckText(rec, 'title'),
        fqBackupPortableCover(fqBackupCheckText(rec, 'cover'))));
    }
    const browse: FqBrowseItem[] = [];
    const browseIds: Set<string> = new Set<string>();
    for (const value of fqBackupCheckList(root['browse'])) {
      const rec: Record<string, Object> | null = fqAsRecord(value);
      if (rec === null) {
        throw new Error('备份浏览记录格式无效');
      }
      fqBackupCheckKind(fqStr(rec, 'kind'));
      const id: string = fqBackupCheckId(fqStr(rec, 'id'));
      if (browseIds.has(id)) {
        throw new Error('备份中有重复的浏览记录');
      }
      browseIds.add(id);
      browse.push(new FqBrowseItem(id, fqStr(rec, 'kind'),
        fqBackupCheckText(rec, 'title'),
        fqBackupPortableCover(fqBackupCheckText(rec, 'cover')),
        fqBackupCheckInt(rec, 'visitedAt', FQ_BACKUP_MAX_TIME),
        fqStr(rec, 'legadoSourceUrl'), fqStr(rec, 'legadoBookJson')));
    }
    const listen: FqListenRecord[] = [];
    const listenIds: Set<string> = new Set<string>();
    for (const value of fqBackupCheckList(root['listen'])) {
      const rec: Record<string, Object> | null = fqAsRecord(value);
      if (rec === null) {
        throw new Error('备份收听记录格式无效');
      }
      const bookId: string = fqBackupCheckId(fqStr(rec, 'bookId'));
      if (listenIds.has(bookId)) {
        throw new Error('备份中有重复的收听记录');
      }
      listenIds.add(bookId);
      const rate: number = fqBackupCheckNumber(rec, 'rate', 10);
      if (rate <= 0) {
        throw new Error('备份字段 rate 无效');
      }
      listen.push(new FqListenRecord(bookId,
        fqBackupCheckInt(rec, 'chapterIndex', 2147483647),
        fqBackupCheckNumber(rec, 'positionSec', 1e12),
        fqBackupCheckNumber(rec, 'durationSec', 1e12),
        fqBackupCheckText(rec, 'toneId'),
        rate,
        rec['completed'] === true,
        fqBackupCheckText(rec, 'title'),
        fqBackupPortableCover(fqBackupCheckText(rec, 'cover')),
        fqBackupCheckText(rec, 'mode') === 'tts' ? 'tts' : 'online',
        // 新增字段（听书→阅读同步）：旧备份缺省
        fqNum(rec, 'updatedAt'), fqStr(rec, 'cueText'), fqStr(rec, 'chapterItemId')));
    }
    const watched: FqBackupWatched[] = [];
    const watchedKeys: Set<string> = new Set<string>();
    let episodeTotal: number = 0;
    for (const value of fqBackupCheckList(root['watched'])) {
      const rec: Record<string, Object> | null = fqAsRecord(value);
      if (rec === null) {
        throw new Error('备份已看记录格式无效');
      }
      const seriesId: string = fqBackupCheckId(fqStr(rec, 'seriesId'));
      if (watchedKeys.has(seriesId)) {
        throw new Error('备份中有重复的已看记录');
      }
      watchedKeys.add(seriesId);
      const episodes: string[] = [];
      for (const episodeValue of fqBackupCheckList(rec['episodes'])) {
        if (typeof episodeValue !== 'string') {
          throw new Error('备份已看集记录无效');
        }
        episodes.push(fqBackupCheckEpisodeId(episodeValue));
      }
      episodeTotal += episodes.length;
      if (episodeTotal > FQ_BACKUP_MAX_EPISODES) {
        throw new Error('已看剧集超过 100000 条');
      }
      let progress: FqWatchedProgress | null = null;
      const progressRaw: Object | undefined = rec['progress'];
      if (progressRaw !== undefined) {
        const progressRec: Record<string, Object> | null = fqAsRecord(progressRaw);
        if (progressRec === null) {
          throw new Error('备份续播进度格式无效');
        }
        progress = new FqWatchedProgress(fqBackupCheckEpisodeId(progressRec['episodeId']),
          fqBackupCheckNumber(progressRec, 'position', 1e12),
          fqBackupCheckNumber(progressRec, 'duration', 1e12),
          fqBackupDecodePercent(progressRec));
      }
      watched.push(new FqBackupWatched(seriesId, episodes, progress));
    }
    // 短剧观看历史段（旧备份无此段 → null，恢复时跳过）
    let watchHistory: FqWatchHistoryRecord[] | null = null;
    if (root['watchHistory'] !== undefined) {
      watchHistory = [];
      const watchHistoryIds: Set<string> = new Set<string>();
      for (const value of fqBackupCheckList(root['watchHistory'])) {
        const rec: Record<string, Object> | null = fqAsRecord(value);
        if (rec === null) {
          throw new Error('备份观看历史格式无效');
        }
        const id: string = fqBackupCheckId(fqStr(rec, 'id'));
        if (watchHistoryIds.has(id)) {
          throw new Error('备份中有重复的观看历史');
        }
        watchHistoryIds.add(id);
        const kindRaw: string = fqStr(rec, 'kind');
        if (kindRaw !== 'video' && kindRaw !== 'manju') {
          throw new Error('备份观看历史类型无效');
        }
        watchHistory.push(new FqWatchHistoryRecord(
          id,
          kindRaw,
          fqBackupCheckText(rec, 'title'),
          fqBackupPortableCover(fqBackupCheckText(rec, 'cover')),
          fqStr(rec, 'episodeId'),
          fqBackupCheckRange(rec, 'episodeIndex', -1, 2147483647),
          fqBackupCheckNumber(rec, 'position', 1e12),
          fqBackupCheckNumber(rec, 'duration', 1e12),
          fqBackupDecodePercent(rec),
          fqBackupCheckInt(rec, 'updatedAt', FQ_BACKUP_MAX_TIME)));
      }
    }
    const reader: FqBackupReaderProgress[] = [];
    const readerIds: Set<string> = new Set<string>();
    for (const value of fqBackupCheckList(root['reader'])) {
      const rec: Record<string, Object> | null = fqAsRecord(value);
      if (rec === null) {
        throw new Error('备份阅读进度格式无效');
      }
      const bookId: string = fqBackupCheckId(fqStr(rec, 'bookId'));
      if (readerIds.has(bookId)) {
        throw new Error('备份中有重复的阅读进度');
      }
      readerIds.add(bookId);
      // 整书百分比（书架封面角标）：旧备份缺省 -1
      const percentRaw: Object | undefined = rec['percent'];
      let percent: number = -1;
      if (percentRaw !== undefined && typeof percentRaw === 'number') {
        if (percentRaw < 0 || percentRaw > 100 || Math.trunc(percentRaw) !== percentRaw) {
          throw new Error('备份字段 percent 无效');
        }
        percent = percentRaw;
      }
      reader.push(new FqBackupReaderProgress(bookId,
        fqBackupCheckInt(rec, 'chapterIndex', 2147483647),
        fqBackupCheckText(rec, 'domPos'),
        fqBackupCheckText(rec, 'read'),
        percent, fqNum(rec, 'updatedAt')));
    }
    // 阅读书签段（旧备份无此段 → null，恢复时跳过；条数上限与本机书签存储一致）
    let bookmarks: FqBackupBookmark[] | null = null;
    if (root['bookmarks'] !== undefined) {
      const bookmarkList: Object[] = fqBackupCheckList(root['bookmarks']);
      if (bookmarkList.length > FQ_BOOKMARK_MAX_ENTRIES) {
        throw new Error(`备份书签超过 ${FQ_BOOKMARK_MAX_ENTRIES} 条上限`);
      }
      bookmarks = [];
      const bookmarkKeys: Set<string> = new Set<string>();
      for (const value of bookmarkList) {
        const rec: Record<string, Object> | null = fqAsRecord(value);
        if (rec === null) {
          throw new Error('备份阅读书签格式无效');
        }
        const entry: FqBackupBookmark = new FqBackupBookmark(
          fqBackupCheckId(fqStr(rec, 'bookId')),
          fqBackupCheckInt(rec, 'chapterIndex', 2147483647),
          fqBackupCheckText(rec, 'chapterItemId'),
          fqBackupCheckText(rec, 'chapterTitle'),
          fqBackupCheckText(rec, 'domPos'),
          fqBackupCheckText(rec, 'excerpt'),
          fqBackupCheckInt(rec, 'createdAt', FQ_BACKUP_MAX_TIME));
        const key: string = `${entry.bookId}|${entry.chapterItemId}|${entry.domPos}`;
        if (bookmarkKeys.has(key)) {
          throw new Error('备份中有重复的阅读书签');
        }
        bookmarkKeys.add(key);
        bookmarks.push(entry);
      }
    }
    let excluded: number = 0;
    if (root['excludedLocalRecords'] !== undefined) {
      excluded = fqBackupCheckInt(root, 'excludedLocalRecords', 2147483647);
    }
    // 书架分组段（旧备份无此段：null，恢复时跳过；存在则全量白名单校验）
    let groups: FqBackupShelfGroup[] | null = null;
    const groupsRaw: Object | undefined = root['groups'];
    if (groupsRaw !== undefined) {
      const groupsList: Object[] | null = fqAsArray(groupsRaw);
      if (groupsList === null || groupsList.length > FQ_BACKUP_MAX_GROUPS) {
        throw new Error('备份书架分组段格式无效');
      }
      groups = [];
      const groupNames: Set<string> = new Set<string>();
      for (const groupValue of groupsList) {
        const groupRec: Record<string, Object> | null = fqAsRecord(groupValue);
        if (groupRec === null) {
          throw new Error('备份书架分组段格式无效');
        }
        const name: string = fqBackupCheckText(groupRec, 'name');
        if (name.trim().length === 0 || name.length > 30 || groupNames.has(name)) {
          throw new Error('备份分组名称无效或重复');
        }
        groupNames.add(name);
        const books: string[] = [];
        const bookIds: Set<string> = new Set<string>();
        for (const bookValue of fqBackupCheckList(groupRec['books'])) {
          if (typeof bookValue !== 'string') {
            throw new Error('备份分组内作品记录无效');
          }
          fqBackupCheckId(bookValue);
          if (bookIds.has(bookValue)) {
            throw new Error('备份分组内有重复作品');
          }
          bookIds.add(bookValue);
          books.push(bookValue);
        }
        groups.push(new FqBackupShelfGroup(name, books, groupRec['locked'] === true));
      }
    }
    // 应用设置段：v1 备份无此段（settings 为 null，恢复时跳过）；v2 起必有且全量校验。
    let settings: FqBackupAppSettings | null = null;
    const settingsRaw: Object | undefined = root['settings'];
    if (settingsRaw !== undefined) {
      const settingsRec: Record<string, Object> | null = fqAsRecord(settingsRaw);
      if (settingsRec === null) {
        throw new Error('备份设置段格式无效');
      }
      const themeMode: number = fqBackupCheckInt(settingsRec, 'themeMode', 2);
      const themeColor: string = fqStr(settingsRec, 'themeColor');
      if (FQ_BACKUP_THEME_COLORS.indexOf(themeColor) < 0) {
        throw new Error('备份字段 themeColor 无效');
      }
      const themeCustomColor: string = fqStr(settingsRec, 'themeCustomColor');
      if (!FQ_BACKUP_HEX_COLOR.test(themeCustomColor)) {
        throw new Error('备份字段 themeCustomColor 无效');
      }
      // 启动默认展示页（短剧 Tab 插入后换 V2 字段：0-4；旧备份缺省 -1：恢复时跳过，
      // 不重置本机设置。旧字段 startupTabIndex（0-3）重映射 0→0/1→2/2→3/3→4 后并入）
      let startupTabIndexV2: number = settingsRec['startupTabIndexV2'] === undefined ? -1
        : fqBackupCheckRange(settingsRec, 'startupTabIndexV2', 0, 4);
      const legacyStartupTab: Object | undefined = settingsRec['startupTabIndex'];
      if (startupTabIndexV2 < 0 && legacyStartupTab !== undefined) {
        const legacy: number = fqBackupCheckRange(settingsRec, 'startupTabIndex', 0, 3);
        startupTabIndexV2 = legacy === 0 ? 0 : legacy + 1;
      }
      // 首页样式（旧备份缺省 -1：恢复时跳过，不重置本机设置）
      const homeStyle: number = settingsRec['homeStyle'] === undefined ? -1
        : fqBackupCheckRange(settingsRec, 'homeStyle', 0, 2);
      const readerFontSize: number = fqBackupCheckInt(settingsRec, 'readerFontSize', 32);
      if (readerFontSize < 12) {
        throw new Error('备份字段 readerFontSize 无效');
      }
      const readerLineHeight: number = fqBackupCheckNumber(settingsRec, 'readerLineHeight', 2.6);
      if (readerLineHeight < 1.2) {
        throw new Error('备份字段 readerLineHeight 无效');
      }
      const showParaRaw: Object | undefined = settingsRec['readerShowParagraphComment'];
      // 段评气泡颜色（旧备份无此字段：null，恢复时跳过不重置本机；'' = 跟随主题默认）
      let readerParagraphCommentColor: string | null = null;
      if (settingsRec['readerParagraphCommentColor'] !== undefined) {
        const paraColorRaw: string = fqStr(settingsRec, 'readerParagraphCommentColor');
        if (paraColorRaw.length > 0 && fqNormalizeDialogueColor(paraColorRaw).length === 0) {
          throw new Error('备份字段 readerParagraphCommentColor 无效');
        }
        readerParagraphCommentColor = paraColorRaw;
      }
      // 段评气泡样式（旧备份无此字段：-1，恢复时跳过；范围与 store 钳制一致 0-5）
      const readerParagraphCommentStyle: number =
        settingsRec['readerParagraphCommentStyle'] === undefined ? -1
          : fqBackupCheckRange(settingsRec, 'readerParagraphCommentStyle', 0, 5);
      // 音量键翻页开关（旧备份缺省 false）
      const volumeKeyRaw: Object | undefined = settingsRec['readerVolumeKeyPaging'];
      // 自定义阅读主题段（旧 v2 备份无此字段：空列表 + 空选中 id，全量白名单校验）
      const customThemes: FqBackupCustomTheme[] = [];
      const themesRaw: Object | undefined = settingsRec['readerCustomThemes'];
      if (themesRaw !== undefined) {
        const themesList: Object[] | null = fqAsArray(themesRaw);
        if (themesList === null || themesList.length > FQ_BACKUP_MAX_THEMES) {
          throw new Error('备份自定义主题段格式无效');
        }
          const themeIds: Set<string> = new Set<string>();
          let bgDataTotal: number = 0;
        for (const themeValue of themesList) {
          const themeRec: Record<string, Object> | null = fqAsRecord(themeValue);
          if (themeRec === null) {
            throw new Error('备份自定义主题格式无效');
          }
          const themeId: string = fqBackupCheckId(fqStr(themeRec, 'id'));
          if (themeIds.has(themeId)) {
            throw new Error('备份中有重复的自定义主题');
          }
          themeIds.add(themeId);
          let lightBgFile: string = fqStr(themeRec, 'lightBgFile');
          let darkBgFile: string = fqStr(themeRec, 'darkBgFile');
          let lightBgColor: string = fqNormalizeThemeFontColor(fqStr(themeRec, 'lightBgColor'));
          let darkBgColor: string = fqNormalizeThemeFontColor(fqStr(themeRec, 'darkBgColor'));
          let lightFontColor: string = '';
          let lightFontSize: number = 0;
          let lightFontIndex: number = -1;
          let lightLineHeight: number = 0;
          let darkFontColor: string = '';
          let darkFontSize: number = 0;
          let darkFontIndex: number = -1;
          let darkLineHeight: number = 0;
          // 主题级自定义字体 id（fontIndex=3 时生效；v3 起携带，空或合法 id）
          let lightCustomFontId: string = fqStr(themeRec, 'lightCustomFontId');
          let darkCustomFontId: string = fqStr(themeRec, 'darkCustomFontId');
          if ((lightCustomFontId.length > 0 && !FQ_BACKUP_ID_PATTERN.test(lightCustomFontId))
            || (darkCustomFontId.length > 0 && !FQ_BACKUP_ID_PATTERN.test(darkCustomFontId))) {
            throw new Error('备份字段 customFontId 无效');
          }
          // 主题对话高亮配置（旧备份缺省跟随全局阅读设置）
          const lightDialogue: FqBackupThemeDialogue =
            fqBackupDecodeThemeDialogue(themeRec, 'lightDialogue', 'lightDialogue');
          const darkDialogue: FqBackupThemeDialogue =
            fqBackupDecodeThemeDialogue(themeRec, 'darkDialogue', 'darkDialogue');
          // 主题级系统字体族（fontIndex=4 时生效；旧备份缺省空串，长度与内容校验同全局设置）
          const lightSystemFontFamily: string = fqStr(themeRec, 'lightSystemFontFamily').trim();
          const darkSystemFontFamily: string = fqStr(themeRec, 'darkSystemFontFamily').trim();
          if (lightSystemFontFamily.length > 64 || darkSystemFontFamily.length > 64) {
            throw new Error('备份字段 systemFontFamily 无效');
          }
          if (lightBgFile.length === 0 && darkBgFile.length === 0
            && lightBgColor.length === 0 && darkBgColor.length === 0) {
            // 旧版单模式备份（bgFile + dark 标记）：按 dark 路由到对应模式
            const legacyBgFile: string = fqStr(themeRec, 'bgFile');
            if (legacyBgFile.length === 0) {
              throw new Error('备份字段 bgFile 无效');
            }
            const legacyDark: boolean = themeRec['dark'] === true;
            if (legacyDark) {
              darkBgFile = legacyBgFile;
            } else {
              lightBgFile = legacyBgFile;
            }
            const legacyFontColor: string = fqNormalizeThemeFontColor(fqStr(themeRec, 'fontColor'));
            const legacyFontSize: number = fqBackupCheckInt(themeRec, 'fontSize', 32);
            if (legacyFontSize !== 0 && legacyFontSize < 12) {
              throw new Error('备份字段 fontSize 无效');
            }
            const legacyLineHeight: number = fqBackupCheckNumber(themeRec, 'lineHeight', 2.6);
            if (legacyLineHeight !== 0 && legacyLineHeight < 1.2) {
              throw new Error('备份字段 lineHeight 无效');
            }
            const legacyFontIndex: number = fqBackupCheckRange(themeRec, 'fontIndex', -1, 8);
            if (legacyDark) {
              darkFontColor = legacyFontColor;
              darkFontSize = legacyFontSize;
              darkFontIndex = legacyFontIndex;
              darkLineHeight = legacyLineHeight;
            } else {
              lightFontColor = legacyFontColor;
              lightFontSize = legacyFontSize;
              lightFontIndex = legacyFontIndex;
              lightLineHeight = legacyLineHeight;
            }
          } else {
            lightFontColor = fqNormalizeThemeFontColor(fqStr(themeRec, 'lightFontColor'));
            lightFontSize = fqBackupCheckInt(themeRec, 'lightFontSize', 32);
            if (lightFontSize !== 0 && lightFontSize < 12) {
              throw new Error('备份字段 lightFontSize 无效');
            }
            lightFontIndex = fqBackupCheckRange(themeRec, 'lightFontIndex', -1, 8);
            lightLineHeight = fqBackupCheckNumber(themeRec, 'lightLineHeight', 2.6);
            if (lightLineHeight !== 0 && lightLineHeight < 1.2) {
              throw new Error('备份字段 lightLineHeight 无效');
            }
            darkFontColor = fqNormalizeThemeFontColor(fqStr(themeRec, 'darkFontColor'));
            darkFontSize = fqBackupCheckInt(themeRec, 'darkFontSize', 32);
            if (darkFontSize !== 0 && darkFontSize < 12) {
              throw new Error('备份字段 darkFontSize 无效');
            }
            darkFontIndex = fqBackupCheckRange(themeRec, 'darkFontIndex', -1, 8);
            darkLineHeight = fqBackupCheckNumber(themeRec, 'darkLineHeight', 2.6);
            if (darkLineHeight !== 0 && darkLineHeight < 1.2) {
              throw new Error('备份字段 darkLineHeight 无效');
            }
          }
          // 眉页/眉脚偏移与左右避让（旧备份缺省跟随全局；有覆盖才校验范围）
          let lightHeaderOffsetOn: boolean = themeRec['lightHeaderOffsetOn'] === true;
          let lightHeaderOffset: number = 0;
          if (lightHeaderOffsetOn) {
            lightHeaderOffset = fqBackupCheckRange(themeRec, 'lightHeaderOffset',
              FQ_PAGE_ZONE_OFFSET_MIN_VP, FQ_PAGE_ZONE_OFFSET_MAX_VP);
          }
          let lightFooterOffsetOn: boolean = themeRec['lightFooterOffsetOn'] === true;
          let lightFooterOffset: number = 0;
          if (lightFooterOffsetOn) {
            lightFooterOffset = fqBackupCheckRange(themeRec, 'lightFooterOffset',
              FQ_PAGE_ZONE_OFFSET_MIN_VP, FQ_PAGE_ZONE_OFFSET_MAX_VP);
          }
          let lightSideAvoidOn: boolean = themeRec['lightSideAvoidOn'] === true;
          let lightSideAvoid: number = 0;
          if (lightSideAvoidOn) {
            lightSideAvoid = fqBackupCheckRange(themeRec, 'lightSideAvoid',
              FQ_PAGE_SIDE_AVOID_MIN_VP, FQ_PAGE_SIDE_AVOID_MAX_VP);
          }
          let darkHeaderOffsetOn: boolean = themeRec['darkHeaderOffsetOn'] === true;
          let darkHeaderOffset: number = 0;
          if (darkHeaderOffsetOn) {
            darkHeaderOffset = fqBackupCheckRange(themeRec, 'darkHeaderOffset',
              FQ_PAGE_ZONE_OFFSET_MIN_VP, FQ_PAGE_ZONE_OFFSET_MAX_VP);
          }
          let darkFooterOffsetOn: boolean = themeRec['darkFooterOffsetOn'] === true;
          let darkFooterOffset: number = 0;
          if (darkFooterOffsetOn) {
            darkFooterOffset = fqBackupCheckRange(themeRec, 'darkFooterOffset',
              FQ_PAGE_ZONE_OFFSET_MIN_VP, FQ_PAGE_ZONE_OFFSET_MAX_VP);
          }
          let darkSideAvoidOn: boolean = themeRec['darkSideAvoidOn'] === true;
          let darkSideAvoid: number = 0;
          if (darkSideAvoidOn) {
            darkSideAvoid = fqBackupCheckRange(themeRec, 'darkSideAvoid',
              FQ_PAGE_SIDE_AVOID_MIN_VP, FQ_PAGE_SIDE_AVOID_MAX_VP);
          }
          if (lightBgFile.length > 0 && (lightBgFile.length > 128 || lightBgFile.indexOf('/') >= 0
            || lightBgFile.indexOf('\\') >= 0)) {
            throw new Error('备份字段 lightBgFile 无效');
          }
          if (darkBgFile.length > 0 && (darkBgFile.length > 128 || darkBgFile.indexOf('/') >= 0
            || darkBgFile.indexOf('\\') >= 0)) {
            throw new Error('备份字段 darkBgFile 无效');
          }
          if (lightBgFile.length === 0 && darkBgFile.length === 0
            && lightBgColor.length === 0 && darkBgColor.length === 0) {
            throw new Error('备份字段 bgFile 无效');
          }
          // 背景图 base64 内嵌（旧备份缺省为空串；需有对应文件名；单张与总量设上限）
          let lightBgData: string = fqStr(themeRec, 'lightBgData');
          let darkBgData: string = fqStr(themeRec, 'darkBgData');
          if (lightBgData.length > FQ_BACKUP_BG_B64_PER || darkBgData.length > FQ_BACKUP_BG_B64_PER) {
            throw new Error('备份字段 bgData 无效');
          }
          if (lightBgFile.length === 0) {
            lightBgData = '';
          }
          if (darkBgFile.length === 0) {
            darkBgData = '';
          }
          bgDataTotal += lightBgData.length + darkBgData.length;
          if (bgDataTotal > FQ_BACKUP_BG_B64_TOTAL) {
            throw new Error('备份背景图数据超限');
          }
          customThemes.push(new FqBackupCustomTheme(themeId,
            fqBackupCheckText(themeRec, 'name'),
            lightBgFile, lightFontColor, lightFontSize, lightFontIndex, lightLineHeight,
            darkBgFile, darkFontColor, darkFontSize, darkFontIndex, darkLineHeight,
            lightBgData, darkBgData, lightBgColor, darkBgColor,
            lightCustomFontId, darkCustomFontId, lightDialogue, darkDialogue,
            lightSystemFontFamily, darkSystemFontFamily,
            lightHeaderOffset, lightHeaderOffsetOn,
            lightFooterOffset, lightFooterOffsetOn,
            lightSideAvoid, lightSideAvoidOn,
            darkHeaderOffset, darkHeaderOffsetOn,
            darkFooterOffset, darkFooterOffsetOn,
            darkSideAvoid, darkSideAvoidOn));
        }
      }
      const customThemeId: string = fqStr(settingsRec, 'readerCustomThemeId');
      if (customThemeId.length > 0 && !FQ_BACKUP_ID_PATTERN.test(customThemeId)) {
        throw new Error('备份字段 readerCustomThemeId 无效');
      }
      // 对话高亮色（旧备份无此字段：null，恢复时跳过不重置本机；'' = 关闭高亮）
      let readerDialogueHighlightColor: string | null = null;
      if (settingsRec['readerDialogueHighlightColor'] !== undefined) {
        const dialogueColorRaw: string = fqStr(settingsRec, 'readerDialogueHighlightColor');
        if (dialogueColorRaw.length > 0 && fqNormalizeDialogueColor(dialogueColorRaw).length === 0) {
          throw new Error('备份字段 readerDialogueHighlightColor 无效');
        }
        readerDialogueHighlightColor = dialogueColorRaw;
      }
      // 自定义对话高亮色板（旧备份无此字段：null，恢复时跳过；兼容旧 string[] 与 [{color,name}]）
      let readerCustomDialogueColors: FqCustomColor[] | null = null;
      const dialogueColorsRaw: Object | undefined = settingsRec['readerCustomDialogueColors'];
      if (dialogueColorsRaw !== undefined) {
        readerCustomDialogueColors = fqBackupParseCustomColors(dialogueColorsRaw,
          'readerCustomDialogueColors', true);
      }
      // 自定义段评色板（旧备份无此字段：null，恢复时跳过；兼容 string[] 与 [{color,name}]）
      let readerCustomParagraphColors: FqCustomColor[] | null = null;
      const paragraphColorsRaw: Object | undefined = settingsRec['readerCustomParagraphColors'];
      if (paragraphColorsRaw !== undefined) {
        readerCustomParagraphColors = fqBackupParseCustomColors(paragraphColorsRaw,
          'readerCustomParagraphColors', true);
      }
      // 自定义主题背景色板（旧备份无此字段：null，恢复时跳过；兼容 string[] 与 [{color,name}]）
      let readerCustomBgColors: FqCustomColor[] | null = null;
      const bgColorsRaw: Object | undefined = settingsRec['readerCustomBgColors'];
      if (bgColorsRaw !== undefined) {
        readerCustomBgColors = fqBackupParseCustomColors(bgColorsRaw, 'readerCustomBgColors', false);
      }
      // 自定义字色板（旧备份无此字段：null，恢复时跳过；兼容 string[] 与 [{color,name}]）
      let readerCustomFontColors: FqCustomColor[] | null = null;
      const fontColorsRaw: Object | undefined = settingsRec['readerCustomFontColors'];
      if (fontColorsRaw !== undefined) {
        readerCustomFontColors = fqBackupParseCustomColors(fontColorsRaw, 'readerCustomFontColors', false);
      }
      // 我的、设置页面显示样式（旧备份无此字段：-1，恢复时跳过不重置本机）
      const mineSettingsStyle: number = settingsRec['mineSettingsStyle'] === undefined ? -1
        : fqBackupCheckRange(settingsRec, 'mineSettingsStyle', 0, 2);
      // 对话高亮形式三开关（旧备份无此字段：null，恢复时跳过不重置本机）
      let readerDialogueBgOn: boolean | null = null;
      if (settingsRec['readerDialogueBgOn'] !== undefined) {
        readerDialogueBgOn = fqBackupCheckBool(settingsRec, 'readerDialogueBgOn');
      }
      let readerDialogueUnderlineOn: boolean | null = null;
      if (settingsRec['readerDialogueUnderlineOn'] !== undefined) {
        readerDialogueUnderlineOn = fqBackupCheckBool(settingsRec, 'readerDialogueUnderlineOn');
      }
      let readerDialogueFontColorOn: boolean | null = null;
      if (settingsRec['readerDialogueFontColorOn'] !== undefined) {
        readerDialogueFontColorOn = fqBackupCheckBool(settingsRec, 'readerDialogueFontColorOn');
      }
      // 旧过渡版单形式字段迁移（仅未发布测试数据会携带）
      if (readerDialogueBgOn === null && readerDialogueUnderlineOn === null
        && readerDialogueFontColorOn === null && settingsRec['readerDialogueStyle'] !== undefined) {
        const styleRaw: string = fqStr(settingsRec, 'readerDialogueStyle');
        if (styleRaw === 'background') {
          readerDialogueBgOn = true;
        } else if (styleRaw === 'underline') {
          readerDialogueUnderlineOn = true;
        } else if (styleRaw === 'color') {
          readerDialogueFontColorOn = true;
        } else {
          throw new Error('备份字段 readerDialogueStyle 无效');
        }
      }
      // 下划线线型（旧备份无此字段：-1，恢复时跳过；范围与 store 钳制一致 0-4）
      const readerDialogueUnderlineStyle: number = settingsRec['readerDialogueUnderlineStyle'] === undefined ? -1
        : fqBackupCheckRange(settingsRec, 'readerDialogueUnderlineStyle', 0, 4);
      // 启用短剧页开关（旧备份无此字段：null，恢复时跳过不重置本机）
      const dramaPageEnabled: boolean | null = settingsRec['dramaPageEnabled'] === undefined ? null
        : fqBackupCheckBool(settingsRec, 'dramaPageEnabled');
      // 悬浮底栏跟随滑动显隐（旧备份无此字段：null，恢复时跳过不重置本机）
      const tabBarFollowScroll: boolean | null = settingsRec['tabBarFollowScroll'] === undefined ? null
        : fqBackupCheckBool(settingsRec, 'tabBarFollowScroll');
      // 账号个性化推荐开关（旧备份无此字段：null，恢复时跳过不重置本机）
      const personalRecommend: boolean | null = settingsRec['personalRecommend'] === undefined ? null
        : fqBackupCheckBool(settingsRec, 'personalRecommend');
      // 推荐账号（旧备份无此字段：null，恢复时跳过不重置本机）
      let personalRecommendAccount: string | null = null;
      if (settingsRec['personalRecommendAccount'] !== undefined) {
        const recAccountRaw: string = fqBackupCheckText(settingsRec, 'personalRecommendAccount');
        if (FQ_PERSONAL_REC_ACCOUNT_WHITELIST.indexOf(recAccountRaw) < 0) {
          throw new Error('备份字段 personalRecommendAccount 无效');
        }
        personalRecommendAccount = recAccountRaw;
      }
      // 点击书籍直接进入阅读档位（旧备份无此字段：-1，恢复时跳过；范围与 store 钳制一致 0-2）
      const directReadMode: number = settingsRec['directReadMode'] === undefined ? -1
        : fqBackupCheckRange(settingsRec, 'directReadMode', 0, 2);
      // 屏幕区域点击翻页模式（旧备份无此字段：-1，恢复时跳过不重置本机；范围与 store 钳制一致 0-3）
      const readerTapPagingMode: number = settingsRec['readerTapPagingMode'] === undefined ? -1
        : fqBackupCheckRange(settingsRec, 'readerTapPagingMode', 0, 3);
      // 漫画屏幕方向（旧备份无此字段：-1，恢复时跳过；范围与 store 钳制一致 0-2）
      const readerComicScreenOrientation: number =
        settingsRec['readerComicScreenOrientation'] === undefined ? -1
          : fqBackupCheckRange(settingsRec, 'readerComicScreenOrientation', 0, 2);
      // 漫画眉页/眉脚偏移与显示开关（旧备份缺省 null，恢复时跳过不重置本机；范围与 store 钳制一致）
      const readerComicHeaderOffsetVp: number | null =
        settingsRec['readerComicHeaderOffsetVp'] === undefined ? null
          : fqBackupCheckRange(settingsRec, 'readerComicHeaderOffsetVp',
            FQ_PAGE_ZONE_OFFSET_MIN_VP, FQ_PAGE_ZONE_OFFSET_MAX_VP);
      const readerComicFooterOffsetVp: number | null =
        settingsRec['readerComicFooterOffsetVp'] === undefined ? null
          : fqBackupCheckRange(settingsRec, 'readerComicFooterOffsetVp',
            FQ_PAGE_ZONE_OFFSET_MIN_VP, FQ_PAGE_ZONE_OFFSET_MAX_VP);
      const readerComicShowHeaderFooter: boolean | null =
        settingsRec['readerComicShowHeaderFooter'] === undefined ? null
          : fqBackupCheckBool(settingsRec, 'readerComicShowHeaderFooter');
      const readerComicSuperResolution: boolean | null =
        settingsRec['readerComicSuperResolution'] === undefined ? null
          : fqBackupCheckBool(settingsRec, 'readerComicSuperResolution');
      // 阅读页/漫画页菜单侧边控件（亮度 -1..100 / 自动亮度布尔 / 阅读模式 -1..2；旧备份缺省跳过）
      const readerBrightness: number = settingsRec['readerBrightness'] === undefined ? -1
        : fqBackupCheckRange(settingsRec, 'readerBrightness', -1, 100);
      const readerAutoBrightness: boolean | null = settingsRec['readerAutoBrightness'] === undefined ? null
        : fqBackupCheckBool(settingsRec, 'readerAutoBrightness');
      const readerFollowSystemBrightness: boolean | null =
        settingsRec['readerFollowSystemBrightness'] === undefined ? null
          : fqBackupCheckBool(settingsRec, 'readerFollowSystemBrightness');
      const readerAppearanceMode: number = settingsRec['readerAppearanceMode'] === undefined ? -1
        : fqBackupCheckRange(settingsRec, 'readerAppearanceMode', 0, 2);
      const comicAppearanceMode: number = settingsRec['comicAppearanceMode'] === undefined ? -1
        : fqBackupCheckRange(settingsRec, 'comicAppearanceMode', 0, 2);
      // 阅读页自动翻页（旧备份缺省跳过；间隔范围与 store 钳制一致 5-60）
      const readerAutoPageTurn: boolean | null = settingsRec['readerAutoPageTurn'] === undefined ? null
        : fqBackupCheckBool(settingsRec, 'readerAutoPageTurn');
      const readerAutoPageTurnSeconds: number = settingsRec['readerAutoPageTurnSeconds'] === undefined ? -1
        : fqBackupCheckRange(settingsRec, 'readerAutoPageTurnSeconds', 5, 60);
      // 眉页/眉脚偏移与左右避让（旧备份缺省 null，恢复时跳过不重置本机；范围与 store 钳制一致）
      const readerHeaderOffsetVp: number | null = settingsRec['readerHeaderOffsetVp'] === undefined ? null
        : fqBackupCheckRange(settingsRec, 'readerHeaderOffsetVp',
          FQ_PAGE_ZONE_OFFSET_MIN_VP, FQ_PAGE_ZONE_OFFSET_MAX_VP);
      const readerFooterOffsetVp: number | null = settingsRec['readerFooterOffsetVp'] === undefined ? null
        : fqBackupCheckRange(settingsRec, 'readerFooterOffsetVp',
          FQ_PAGE_ZONE_OFFSET_MIN_VP, FQ_PAGE_ZONE_OFFSET_MAX_VP);
      const readerSideAvoidVp: number | null = settingsRec['readerSideAvoidVp'] === undefined ? null
        : fqBackupCheckRange(settingsRec, 'readerSideAvoidVp',
          FQ_PAGE_SIDE_AVOID_MIN_VP, FQ_PAGE_SIDE_AVOID_MAX_VP);
      // 加入书架时可选分组（旧备份无此字段：null，恢复时跳过不重置本机已有设置）
      const addShelfPickGroup: boolean | null = settingsRec['addShelfPickGroup'] === undefined ? null
        : fqBackupCheckBool(settingsRec, 'addShelfPickGroup');
      // 开启书源发现页签（旧备份无此字段：null，恢复时跳过不重置本机已有设置）
      const legadoExploreTabEnabled: boolean | null = settingsRec['legadoExploreTabEnabled'] === undefined ? null
        : fqBackupCheckBool(settingsRec, 'legadoExploreTabEnabled');
      // 双页栏布局（旧备份无此字段：-1，恢复时跳过不重置本机）
      const readerColumnMode: number = settingsRec['readerColumnMode'] === undefined ? -1
        : fqBackupCheckRange(settingsRec, 'readerColumnMode', 0, 2);
      // 播放设置段（旧备份无此段：null，恢复时跳过播放设置；存在则全量白名单校验）
      let playback: FqBackupPlaybackSettings | null = null;
      const playbackRaw: Object | undefined = settingsRec['playback'];
      if (playbackRaw !== undefined) {
        const pbRec: Record<string, Object> | null = fqAsRecord(playbackRaw);
        if (pbRec === null) {
          throw new Error('备份播放设置段格式无效');
        }
        const pbAlpha: number = fqBackupCheckRange(pbRec, 'danmakuAlphaPercent',
          FQ_DANMAKU_ALPHA_MIN_PERCENT, FQ_DANMAKU_ALPHA_MAX_PERCENT);
        const pbSpeed: number = fqBackupCheckRange(pbRec, 'danmakuSpeedTier', 1, 5);
        const pbLines: number = fqBackupCheckRange(pbRec, 'danmakuLineCount', 1, 4);
        const pbSpace: number = fqBackupCheckRange(pbRec, 'danmakuLineSpaceTier', 1, 4);
        const pbSize: number = fqBackupCheckRange(pbRec, 'danmakuSizeTier', 1, 5);
        const pbTtsRate: number = fqBackupCheckNumber(pbRec, 'ttsRate', 2);
        if (pbTtsRate < 0.5) {
          throw new Error('备份字段 ttsRate 无效');
        }
        // 清晰度偏好（旧备份无此字段跳过，不重置本机；'' 是合法值 = 跟随最高档）
        let pbQualityPref: string | null = null;
        if (pbRec['videoQualityPref'] !== undefined) {
          const pbQuality: string = fqBackupCheckText(pbRec, 'videoQualityPref');
          if (FQ_VIDEO_QUALITY_PREF_WHITELIST.indexOf(pbQuality) < 0) {
            throw new Error('备份字段 videoQualityPref 无效');
          }
          pbQualityPref = pbQuality;
        }
        // 仅番茄源播放（旧备份无此字段为 null，恢复时跳过不重置本机已有设置）
        const pbFanqieOnly: boolean | null = pbRec['videoFanqieOnly'] === undefined ? null
          : fqBackupCheckBool(pbRec, 'videoFanqieOnly');
        // hg源签名方式（旧备份无此字段为 null，恢复时跳过不重置本机已有设置）
        const pbHgSignSdk: boolean | null = pbRec['videoHgSignSdk'] === undefined ? null
          : fqBackupCheckBool(pbRec, 'videoHgSignSdk');
        // 弹幕开关（旧备份无此字段为 null，恢复时跳过不重置本机已有设置）
        const pbDanmakuOn: boolean | null = pbRec['videoDanmakuOn'] === undefined ? null
          : fqBackupCheckBool(pbRec, 'videoDanmakuOn');
        // 视频倍速（旧备份无此字段为 null，恢复时跳过不重置本机已有设置）
        let pbPlaybackRate: number | null = null;
        if (pbRec['videoPlaybackRate'] !== undefined) {
          const pbRate: number =
            fqBackupCheckRange(pbRec, 'videoPlaybackRate', FQ_VIDEO_PLAYBACK_RATE_MIN, FQ_VIDEO_PLAYBACK_RATE_MAX);
          pbPlaybackRate = pbRate;
        }
        // 画面铺满（旧备份无此字段为 null，恢复时跳过不重置本机已有设置）
        const pbFillScreen: boolean | null = pbRec['videoFillScreen'] === undefined ? null
          : fqBackupCheckBool(pbRec, 'videoFillScreen');
        // 跨季续播（旧备份无此字段为 null，恢复时跳过不重置本机已有设置）
        const pbCrossSeason: boolean | null = pbRec['videoCrossSeasonNext'] === undefined ? null
          : fqBackupCheckBool(pbRec, 'videoCrossSeasonNext');
        // 朗读引擎 id（旧备份无此字段为 null，恢复时目标引擎须存在才应用）
        let pbTtsEngineId: string | null = null;
        if (pbRec['ttsEngineId'] !== undefined) {
          const pbEngineId: string = fqBackupCheckText(pbRec, 'ttsEngineId').trim();
          if (pbEngineId.length > FQ_BACKUP_TTS_TEXT_MAX) {
            throw new Error('备份字段 ttsEngineId 无效');
          }
          pbTtsEngineId = pbEngineId.length > 0 ? pbEngineId : null;
        }
        // 分角色朗读方案 id（旧备份无此字段为 null，恢复时跳过不重置本机；
        // '' 是合法值 = 关闭分角色朗读）
        let pbTtsCastId: string | null = null;
        if (pbRec['ttsCastId'] !== undefined) {
          const pbCastId: string = fqBackupCheckText(pbRec, 'ttsCastId').trim();
          if (pbCastId.length > FQ_VOICE_ID_MAX) {
            throw new Error('备份字段 ttsCastId 无效');
          }
          pbTtsCastId = pbCastId;
        }
        // 听书播控样式（旧备份无此字段为 null，恢复时跳过不重置本机已有设置）
        let pbListenControlStyle: string | null = null;
        if (pbRec['listenControlStyle'] !== undefined) {
          const pbListenStyle: string = fqBackupCheckText(pbRec, 'listenControlStyle');
          if (FQ_LISTEN_CONTROL_STYLE_WHITELIST.indexOf(pbListenStyle) < 0) {
            throw new Error('备份字段 listenControlStyle 无效');
          }
          pbListenControlStyle = pbListenStyle;
        }
        // 视频手势操作说明已展示（旧备份无此字段为 null，恢复时跳过不重置本机）
        const pbGestureGuide: boolean | null = pbRec['videoGestureGuideShown'] === undefined ? null
          : fqBackupCheckBool(pbRec, 'videoGestureGuideShown');
        // 全屏手势操作说明已展示（旧备份无此字段为 null，恢复时跳过不重置本机）
        const pbFullGestureGuide: boolean | null = pbRec['videoFullscreenGestureGuideShown'] === undefined
          ? null : fqBackupCheckBool(pbRec, 'videoFullscreenGestureGuideShown');
        // 右侧屏幕长按加速倍数（旧备份无此字段为 null，恢复时跳过不重置本机）
        let pbLongPressSpeed: number | null = null;
        if (pbRec['videoLongPressBoostSpeed'] !== undefined) {
          pbLongPressSpeed = fqBackupCheckRange(pbRec, 'videoLongPressBoostSpeed',
            FQ_VIDEO_LONG_PRESS_SPEED_MIN, FQ_VIDEO_LONG_PRESS_SPEED_MAX);
        }
        // 听书定时关闭生效方式与全局生效参数（旧备份无此字段为 null，恢复时跳过不重置本机）
        let pbSleepMode: number | null = null;
        if (pbRec['sleepTimerMode'] !== undefined) {
          const rawMode: number = fqBackupCheckRange(pbRec, 'sleepTimerMode', 0, 2);
          if (FQ_SLEEP_MODE_WHITELIST.indexOf(rawMode) < 0) {
            throw new Error('备份字段 sleepTimerMode 无效');
          }
          pbSleepMode = rawMode;
        }
        let pbSleepType: number | null = null;
        if (pbRec['sleepTimerType'] !== undefined) {
          const rawType: number = fqBackupCheckRange(pbRec, 'sleepTimerType', 0, 3);
          if (FQ_SLEEP_TYPE_WHITELIST.indexOf(rawType) < 0) {
            throw new Error('备份字段 sleepTimerType 无效');
          }
          pbSleepType = rawType;
        }
        let pbSleepMinutes: number | null = null;
        if (pbRec['sleepTimerMinutes'] !== undefined) {
          pbSleepMinutes = fqBackupCheckRange(pbRec, 'sleepTimerMinutes', 0, FQ_SLEEP_MINUTES_MAX);
        }
        let pbSleepDeadline: number | null = null;
        if (pbRec['sleepTimerDeadline'] !== undefined) {
          pbSleepDeadline = fqBackupCheckNumber(pbRec, 'sleepTimerDeadline', 9999999999999);
        }
        let pbSleepChapters: number | null = null;
        if (pbRec['sleepTimerChapters'] !== undefined) {
          pbSleepChapters = fqBackupCheckRange(pbRec, 'sleepTimerChapters', 0, FQ_SLEEP_CHAPTERS_MAX);
        }
        playback = new FqBackupPlaybackSettings(pbAlpha, pbSpeed, pbLines, pbSpace, pbSize,
          fqBackupCheckBool(pbRec, 'danmakuBgTransparent'),
          fqBackupCheckBool(pbRec, 'videoHwdec'),
          pbQualityPref,
          fqBackupCheckInt(pbRec, 'dramaAutoCacheAhead', FQ_DRAMA_AUTO_CACHE_AHEAD_MAX),
          fqBackupCheckBool(pbRec, 'dramaAutoCacheWifiOnly'),
          fqBackupCheckBool(pbRec, 'pipVideo'),
          fqBackupCheckInt(pbRec, 'ttsPerson', 2147483647),
          pbTtsRate,
          pbFanqieOnly,
          pbHgSignSdk,
          pbDanmakuOn,
          pbPlaybackRate,
          pbFillScreen,
          pbCrossSeason,
          pbTtsEngineId,
          pbTtsCastId,
          pbListenControlStyle,
          pbGestureGuide,
          pbFullGestureGuide,
          pbLongPressSpeed,
          pbSleepMode,
          pbSleepType,
          pbSleepMinutes,
          pbSleepDeadline,
          pbSleepChapters);
      }
      // 旧备份（v1/v2）主题档位迁移：2=夜间→3，3=自定义→4；v3 备份已是新档位。
      let readerThemeIndex: number =
        fqBackupCheckRange(settingsRec, 'readerThemeIndex', -1, backupVersion < 3 ? 3 : 4);
      if (backupVersion < 3) {
        if (readerThemeIndex === 3) {
          readerThemeIndex = 4;
        } else if (readerThemeIndex === 2) {
          readerThemeIndex = 3;
        }
      }
      // 系统字体族（旧备份无此字段：null，恢复时跳过；裁空白 + 限长与 store 钳制一致）
      let readerSystemFontFamily: string | null = null;
      if (settingsRec['readerSystemFontFamily'] !== undefined) {
        const sysFamilyRaw: string = fqStr(settingsRec, 'readerSystemFontFamily').trim();
        if (sysFamilyRaw.length > 64) {
          throw new Error('备份字段 readerSystemFontFamily 无效');
        }
        readerSystemFontFamily = sysFamilyRaw.length > 0 ? sysFamilyRaw : null;
      }
      settings = new FqBackupAppSettings(themeMode, themeColor, themeCustomColor,
        settingsRec['backgroundAudio'] === true,
        readerFontSize,
        readerLineHeight,
        readerThemeIndex,
        fqBackupCheckRange(settingsRec, 'readerFlipIndex', 0, 2),
        fqBackupCheckRange(settingsRec, 'readerComicFlipIndex', 0, 2),        fqBackupCheckRange(settingsRec, 'readerFontIndex', 0, 8),
        typeof showParaRaw === 'boolean' ? showParaRaw : true,
        typeof volumeKeyRaw === 'boolean' ? volumeKeyRaw : false,
        customThemes,
        customThemeId,
        playback,
        startupTabIndexV2,
        homeStyle,
        readerDialogueHighlightColor,
        readerCustomDialogueColors,
        mineSettingsStyle,
        dramaPageEnabled,
        readerColumnMode,
        readerSystemFontFamily,
        personalRecommend,
        personalRecommendAccount,
        readerDialogueBgOn,
        readerDialogueUnderlineOn,
        readerDialogueFontColorOn,
        readerDialogueUnderlineStyle,
        directReadMode,
        readerTapPagingMode,
        addShelfPickGroup,
        legadoExploreTabEnabled,
        readerComicScreenOrientation,
        readerParagraphCommentColor,
        readerParagraphCommentStyle,
        readerBrightness,
        readerAutoBrightness,
        readerAppearanceMode,
        comicAppearanceMode,
        readerAutoPageTurn,
        readerAutoPageTurnSeconds,
        tabBarFollowScroll,
        readerFollowSystemBrightness,
        readerCustomFontColors,
        readerHeaderOffsetVp,
        readerFooterOffsetVp,
        readerSideAvoidVp,
        readerCustomParagraphColors,
        readerCustomBgColors,
        readerComicHeaderOffsetVp,
        readerComicFooterOffsetVp,
        readerComicShowHeaderFooter,
        readerComicSuperResolution);
    }
    // TTS 引擎段（旧备份无此段为 null；无效条目跳过不阻断，重复 id 保留首条）
    let ttsEngines: FqHttpTtsEngine[] | null = null;
    if (root['ttsEngines'] !== undefined) {
      const engineRecs: Object[] = fqBackupCheckList(root['ttsEngines']);
      if (engineRecs.length > FQ_BACKUP_MAX_TTS_ENGINES) {
        throw new Error('备份 TTS 引擎数量超限');
      }
      const engines: FqHttpTtsEngine[] = [];
      const seenEngineIds: Set<string> = new Set<string>();
      for (const value of engineRecs) {
        const rec: Record<string, Object> | null = fqAsRecord(value);
        if (rec === null) {
          continue;
        }
        const engine: FqHttpTtsEngine | null = fqBackupParseTtsEngine(rec);
        if (engine === null || seenEngineIds.has(engine.id)) {
          continue;
        }
        seenEngineIds.add(engine.id);
        engines.push(engine);
      }
      ttsEngines = engines;
    }
    // 分角色朗读方案段（旧备份无此段为 null；无效条目跳过不阻断，重复 id 保留首条）
    let voiceCasts: FqVoiceCast[] | null = null;
    if (root['voiceCasts'] !== undefined) {
      const castRecs: Object[] = fqBackupCheckList(root['voiceCasts']);
      if (castRecs.length > FQ_VOICE_CAST_MAX) {
        throw new Error('备份分角色朗读方案数量超限');
      }
      const casts: FqVoiceCast[] = [];
      const seenCastIds: Set<string> = new Set<string>();
      for (const value of castRecs) {
        const rec: Record<string, Object> | null = fqAsRecord(value);
        if (rec === null) {
          continue;
        }
        const cast: FqVoiceCast | null = fqBackupParseVoiceCast(rec);
        if (cast === null || seenCastIds.has(cast.id)) {
          continue;
        }
        seenCastIds.add(cast.id);
        casts.push(cast);
      }
      voiceCasts = casts;
    }
    // AI 说话人识别配置段（旧备份无此段为 null；无效配置置 null 跳过不重置本机）
    let voiceCastAi: FqVoiceAiConfig | null = null;
    if (root['voiceCastAi'] !== undefined) {
      const aiRec: Record<string, Object> | null = fqAsRecord(root['voiceCastAi']);
      if (aiRec !== null) {
        voiceCastAi = fqBackupParseVoiceAi(aiRec);
      }
    }
    // AI 规则仓库段（旧备份无此段为 null；无效段跳过不重置本机）
    let voiceAiRules: Record<string, Object> | null = null;
    if (root['voiceAiRules'] !== undefined) {
      voiceAiRules = fqAsRecord(root['voiceAiRules']);
    }
    // 本书→方案绑定段（旧备份无此段为 null；无效条目跳过，重复 bookId 保留首条）
    let voiceBookCastBindings: FqVoiceBookCastBinding[] | null = null;
    if (root['voiceBookCastBindings'] !== undefined) {
      const bindRecs: Object[] = fqBackupCheckList(root['voiceBookCastBindings']);
      const bindings: FqVoiceBookCastBinding[] = [];
      const seenBooks: Set<string> = new Set<string>();
      for (const value of bindRecs) {
        const rec: Record<string, Object> | null = fqAsRecord(value);
        if (rec === null) {
          continue;
        }
        const binding: FqVoiceBookCastBinding | null = FqVoiceBookCastBinding.fromRecord(rec);
        if (binding === null || seenBooks.has(binding.bookId)) {
          continue;
        }
        seenBooks.add(binding.bookId);
        bindings.push(binding);
      }
      voiceBookCastBindings = bindings;
    }
    // Legado 书源段（旧备份无此段为 null；无效条目跳过不阻断，重复地址保留首条）
    let legadoSources: FqLegadoSourceEntry[] | null = null;
    if (root['legadoSources'] !== undefined) {
      const sourceRecs: Object[] = fqBackupCheckList(root['legadoSources']);
      const sources: FqLegadoSourceEntry[] = [];
      const seenSourceUrls: Set<string> = new Set<string>();
      for (const value of sourceRecs) {
        const rec: Record<string, Object> | null = fqAsRecord(value);
        if (rec === null) {
          continue;
        }
        const entry: FqLegadoSourceEntry | null = FqLegadoSourceEntry.fromRecord(rec);
        if (entry === null || seenSourceUrls.has(entry.sourceUrl)) {
          continue;
        }
        seenSourceUrls.add(entry.sourceUrl);
        sources.push(entry);
      }
      legadoSources = sources;
    }
    // Legado 书源书收藏段（旧备份无此段为 null；无效条目跳过不阻断，重复 id 保留首条）
    let legadoShelf: FqLegadoShelfRecord[] | null = null;
    if (root['legadoShelf'] !== undefined) {
      const shelfRecs: Object[] = fqBackupCheckList(root['legadoShelf']);
      if (shelfRecs.length > FQ_LEGADO_MAX_SHELF_BOOKS) {
        throw new Error('备份 Legado 书源书收藏数量超限');
      }
      const records: FqLegadoShelfRecord[] = [];
      const seenIds: Set<string> = new Set<string>();
      for (const value of shelfRecs) {
        const rec: Record<string, Object> | null = fqAsRecord(value);
        if (rec === null) {
          continue;
        }
        const record: FqLegadoShelfRecord | null = FqLegadoShelfRecord.fromRecord(rec);
        if (record === null || seenIds.has(record.id)) {
          continue;
        }
        seenIds.add(record.id);
        records.push(record);
      }
      legadoShelf = records;
    }
    // 正文替换规则段（旧备份无此段为 null；无效/重复 id 跳过，数量超限截断）
    let replaceRules: FqReplaceRule[] | null = null;
    if (root['replaceRules'] !== undefined) {
      const ruleRecs: Object[] = fqBackupCheckList(root['replaceRules']);
      const rules: FqReplaceRule[] = [];
      const seenRuleIds: Set<string> = new Set<string>();
      for (const value of ruleRecs) {
        if (rules.length >= FQ_REPLACE_RULE_MAX) {
          break;
        }
        const rec: Record<string, Object> | null = fqAsRecord(value);
        if (rec === null) {
          continue;
        }
        const rule: FqReplaceRule | null = FqReplaceRule.fromRecord(rec);
        if (rule === null || seenRuleIds.has(rule.id)) {
          continue;
        }
        seenRuleIds.add(rule.id);
        rules.push(rule);
      }
      replaceRules = rules;
    }
    return new FqLibraryBackupData(createdAt, appVersion, shelf, browse, listen,
      watched, reader, excluded, settings, groups, watchHistory, bookmarks, ttsEngines,
      voiceCasts, voiceCastAi, legadoSources, legadoShelf, replaceRules, voiceBookCastBindings,
      voiceAiRules);
  }

  /** 合并恢复到本机（只补缺失，绝不覆盖本机已有记录）。 */
  public static restore(data: FqLibraryBackupData): FqLibraryBackupRestoreResult {
    let shelfAdded: number = 0;
    for (const item of data.shelf) {
      if (FqShelfStore.addIfAbsent(item)) {
        shelfAdded++;
      }
    }
    const browseAdded: number = FqBrowseStore.mergeItems(data.browse);
    const listenAdded: number = FqAudioHistory.mergeRecords(data.listen);
    let episodesAdded: number = 0;
    let progressAdded: number = 0;
    for (const entry of data.watched) {
      const outcome: FqWatchedMergeOutcome =
        FqWatchedStore.merge(entry.seriesId, entry.episodes, entry.progress);
      episodesAdded += outcome.episodesAdded;
      if (outcome.progressWritten) {
        progressAdded++;
      }
    }
    // 短剧观看历史段（旧备份无此段跳过）：只补本机缺失的剧
    if (data.watchHistory !== null) {
      FqWatchedStore.mergeHistory(data.watchHistory);
    }
    let readerAdded: number = 0;
    for (const entry of data.reader) {
      if (FqReaderStore.getProgress(entry.bookId).chapterIndex < 0) {
        FqReaderStore.saveProgress(entry.bookId, entry.chapterIndex, entry.domPos,
          entry.percent, entry.updatedAt);
        const chapters: Set<number> = fqDecodeReadRanges(entry.readRanges);
        if (chapters.size > 0) {
          FqReaderStore.saveReadChapters(entry.bookId, chapters);
        }
        readerAdded++;
      }
    }
    // 阅读书签段（旧备份无此段跳过）：锚点已存在的跳过，只补缺失，达上限静默停止
    if (data.bookmarks !== null) {
      const records: FqReaderBookmark[] = [];
      for (const entry of data.bookmarks) {
        records.push(new FqReaderBookmark(entry.bookId, entry.chapterIndex, entry.chapterItemId,
          entry.chapterTitle, entry.domPos,
          entry.excerpt.substring(0, FQ_BOOKMARK_EXCERPT_MAX), entry.createdAt));
      }
      FqReaderBookmarkStore.merge(records);
    }
    // 书架分组段（旧备份无此段跳过）：同名分组映射到本机分组（缺失则新建），
    // 组内作品仅补未分组的书（assignIfUnassigned，不覆盖本机已有归属）。
    let groupsApplied: boolean = false;
    if (data.groups !== null) {
      groupsApplied = true;
      const shelfIds: Set<string> = new Set<string>();
      for (const item of FqShelfStore.all()) {
        shelfIds.add(item.id);
      }
      for (const group of data.groups) {
        let local: FqShelfGroup | null = FqShelfGroupStore.groupByName(group.name);
        if (local === null) {
          local = FqShelfGroupStore.addGroup(group.name);
        }
        if (local === null) {
          // 名称非法或分组数达上限：跳过该组，不阻断整份恢复
          continue;
        }
        // 加锁标志仅置位不清除（本机已加锁保持不变；应用内密码不进备份，
        // 恢复后的加锁分组按设备凭据/本机密码验证）
        if (group.locked) {
          FqShelfGroupStore.setLocked(local.id, true);
        }
        const books: string[] = [];
        for (const bookId of group.books) {
          if (shelfIds.has(bookId)) {
            books.push(bookId);
          }
        }
        if (books.length > 0) {
          FqShelfGroupStore.assignIfUnassigned(books, local.id);
        }
      }
    }
    // 应用设置段：深浅模式/主题色/后台播放 + 阅读偏好即时应用（v1 备份无此段跳过）。
    // TTS 引擎段先于设置段合并（朗读引擎选择的恢复依赖合并后的引擎列表）。
    if (data.ttsEngines !== null && data.ttsEngines.length > 0) {
      FqTtsEngineStore.mergeEngines(data.ttsEngines);
    }
    // 分角色朗读方案段（旧备份无此段跳过）：按 id 合并（备份覆盖同 id，新方案追加）。
    if (data.voiceCasts !== null && data.voiceCasts.length > 0) {
      FqVoiceCastStore.mergeCasts(data.voiceCasts);
    }
    // 本书→方案绑定段（旧备份无此段跳过）：按 bookId 覆盖，目标方案不存在跳过。
    if (data.voiceBookCastBindings !== null && data.voiceBookCastBindings.length > 0) {
      FqVoiceCastStore.mergeBindings(data.voiceBookCastBindings);
    }
    // AI 说话人识别配置段（旧备份无此段跳过；无效段解码时已置 null，不重置本机配置）。
    if (data.voiceCastAi !== null) {
      FqVoiceCastStore.setAiConfig(data.voiceCastAi);
    }
    // AI 规则仓库段（旧备份无此段跳过）：按 id 合并规则，缺失的全局/按书覆盖补入
    let voiceAiRulesMerged: number = 0;
    if (data.voiceAiRules !== null) {
      voiceAiRulesMerged = FqVoiceRuleStore.mergeBackup(data.voiceAiRules);
    }
    // Legado 书源段（旧备份无此段跳过）：按 bookSourceUrl 合并
    // （已存在的覆盖更新，新书源追加；达上限静默停止）。
    let legadoSourcesAdded: number = 0;
    if (data.legadoSources !== null && data.legadoSources.length > 0) {
      const records: Record<string, Object>[] = [];
      for (const entry of data.legadoSources) {
        records.push(entry.toRecord());
      }
      legadoSourcesAdded = fqLegadoSources().importRecords(records);
    }
    // Legado 书源书收藏段（旧备份无此段跳过）：按 id 合并，只补本机缺失的
    // （本机已有记录不覆盖，保持合并语义）。
    let legadoShelfAdded: number = 0;
    if (data.legadoShelf !== null && data.legadoShelf.length > 0) {
      const records: Record<string, Object>[] = [];
      for (const record of data.legadoShelf) {
        if (fqLegadoShelf().byId(record.id) === null) {
          records.push(record.toRecord());
        }
      }
      legadoShelfAdded = fqLegadoShelf().importRecords(records);
    }
    // 正文替换规则段（旧备份无此段跳过）：按 id 合并，只补本机缺失的规则。
    let replaceRulesAdded: number = 0;
    if (data.replaceRules !== null && data.replaceRules.length > 0) {
      replaceRulesAdded = FqReplaceRules.merge(data.replaceRules);
    }
    let settingsApplied: boolean = false;
    let playbackApplied: boolean = false;
    if (data.settings !== null) {
      const settings: FqBackupAppSettings = data.settings;
      FqAppSettingsStore.setThemeCustomColor(settings.themeCustomColor);
      FqAppSettingsStore.setThemeMode(settings.themeMode);
      FqAppSettingsStore.setThemeColor(settings.themeColor);
      FqAppSettingsStore.setBackgroundAudio(settings.backgroundAudio);
      // 启动默认展示页（旧备份无此字段跳过，不重置本机已有设置）
      if (settings.startupTabIndexV2 >= 0) {
        FqAppSettingsStore.setStartupTabIndex(settings.startupTabIndexV2);
      }
      // 首页样式（旧备份无此字段跳过，不重置本机已有设置）
      if (settings.homeStyle >= 0) {
        FqAppSettingsStore.setHomeStyle(settings.homeStyle);
      }
      // 播放设置段（旧备份无此段跳过；弹幕样式/解码方式/边看边缓存/画中画/朗读音色语速）
      if (settings.playback !== null) {
        const playback: FqBackupPlaybackSettings = settings.playback;
        FqAppSettingsStore.setDanmakuAlphaPercent(playback.danmakuAlphaPercent);
        FqAppSettingsStore.setDanmakuSpeedTier(playback.danmakuSpeedTier);
        FqAppSettingsStore.setDanmakuLineCount(playback.danmakuLineCount);
        FqAppSettingsStore.setDanmakuLineSpaceTier(playback.danmakuLineSpaceTier);
        FqAppSettingsStore.setDanmakuSizeTier(playback.danmakuSizeTier);
        FqAppSettingsStore.setDanmakuBgTransparent(playback.danmakuBgTransparent);
        FqAppSettingsStore.setVideoHwdec(playback.videoHwdec);
        // 清晰度偏好（旧备份无此字段为 null，跳过不重置本机已有偏好）
        if (playback.videoQualityPref !== null) {
          FqAppSettingsStore.setVideoQualityPref(playback.videoQualityPref);
        }
        FqAppSettingsStore.setDramaAutoCacheAhead(playback.dramaAutoCacheAhead);
        FqAppSettingsStore.setDramaAutoCacheWifiOnly(playback.dramaAutoCacheWifiOnly);
        FqAppSettingsStore.setPipVideoEnabled(playback.pipVideo);
        FqAppSettingsStore.setTtsPerson(playback.ttsPerson);
        FqAppSettingsStore.setTtsRate(playback.ttsRate);
        // 仅番茄源播放（旧备份无此字段为 null，跳过不重置本机已有设置）
        if (playback.videoFanqieOnly !== null) {
          FqAppSettingsStore.setVideoFanqieOnly(playback.videoFanqieOnly);
        }
        // hg源签名方式（旧备份无此字段为 null，跳过不重置本机已有设置）
        if (playback.videoHgSignSdk !== null) {
          FqAppSettingsStore.setVideoHgSignSdk(playback.videoHgSignSdk);
        }
        // 弹幕开关（旧备份无此字段为 null，跳过不重置本机已有设置）
        if (playback.videoDanmakuOn !== null) {
          FqAppSettingsStore.setVideoDanmakuOn(playback.videoDanmakuOn);
        }
        // 视频倍速（旧备份无此字段为 null，跳过不重置本机已有设置）
        if (playback.videoPlaybackRate !== null) {
          FqAppSettingsStore.setVideoPlaybackRate(playback.videoPlaybackRate);
        }
        // 画面铺满（旧备份无此字段为 null，跳过不重置本机已有设置）
        if (playback.videoFillScreen !== null) {
          FqAppSettingsStore.setVideoFillScreen(playback.videoFillScreen);
        }
        // 跨季续播（旧备份无此字段为 null，跳过不重置本机已有设置）
        if (playback.videoCrossSeasonNext !== null) {
          FqAppSettingsStore.setVideoCrossSeasonNext(playback.videoCrossSeasonNext);
        }
        // 朗读引擎（旧备份无此字段跳过；目标引擎须已存在（含引擎段合并结果）才应用，
        // 否则保持本机已有选择）
        if (playback.ttsEngineId !== null) {
          if (playback.ttsEngineId === FQ_TTS_SYSTEM_ENGINE_ID
            || FqTtsEngineStore.byId(playback.ttsEngineId) !== null) {
            FqAppSettingsStore.setTtsEngineId(playback.ttsEngineId);
          }
        }
        // 分角色朗读方案（旧备份无此字段跳过；'' = 关闭；
        // 目标方案须已存在（含方案段合并结果）才应用，否则保持本机已有选择）
        if (playback.ttsCastId !== null) {
          if (playback.ttsCastId.length === 0
            || FqVoiceCastStore.byId(playback.ttsCastId) !== null) {
            FqAppSettingsStore.setTtsCastId(playback.ttsCastId);
          }
        }
        // 听书播控样式（旧备份无此字段为 null，跳过不重置本机已有设置）
        if (playback.listenControlStyle !== null) {
          FqAppSettingsStore.setListenControlStyle(playback.listenControlStyle);
        }
        // 视频手势操作说明已展示（旧备份无此字段为 null，跳过不重置本机已有设置）
        if (playback.videoGestureGuideShown !== null) {
          FqAppSettingsStore.setVideoGestureGuideShown(playback.videoGestureGuideShown);
        }
        // 全屏手势操作说明已展示（旧备份无此字段为 null，跳过不重置本机已有设置）
        if (playback.videoFullscreenGestureGuideShown !== null) {
          FqAppSettingsStore.setVideoFullscreenGestureGuideShown(playback.videoFullscreenGestureGuideShown);
        }
        // 右侧屏幕长按加速倍数（旧备份无此字段为 null，跳过不重置本机已有设置）
        if (playback.videoLongPressBoostSpeed !== null) {
          FqAppSettingsStore.setVideoLongPressBoostSpeed(playback.videoLongPressBoostSpeed);
        }
        // 听书定时关闭生效方式与全局生效参数（旧备份缺省跳过，不重置本机）
        if (playback.sleepTimerMode !== null) {
          FqAppSettingsStore.setSleepTimerMode(playback.sleepTimerMode);
        }
        if (playback.sleepTimerType !== null && playback.sleepTimerMinutes !== null
          && playback.sleepTimerDeadline !== null && playback.sleepTimerChapters !== null) {
          FqAppSettingsStore.setSleepTimerParams(playback.sleepTimerType, playback.sleepTimerMinutes,
            playback.sleepTimerDeadline, playback.sleepTimerChapters);
        }
        playbackApplied = true;
      }
      // 系统字体族（旧备份无此字段跳过，不重置本机已有选择；fontIndex=4 时生效）
      if (settings.readerSystemFontFamily !== null) {
        FqReaderStore.selectSystemFont(settings.readerSystemFontFamily);
      }
      // 字体档 4 但备份未携带系统字体族（旧备份边界）时回退系统默认档
      const restoreFontIndex: number = settings.readerFontIndex === 4
        && (settings.readerSystemFontFamily === null
          || settings.readerSystemFontFamily.length === 0)
        ? 0 : settings.readerFontIndex;
      FqReaderStore.saveSettings(settings.readerFontSize, settings.readerLineHeight,
        settings.readerThemeIndex, settings.readerFlipIndex, restoreFontIndex,
        settings.readerShowParagraphComment);
      FqReaderStore.saveComicFlip(settings.readerComicFlipIndex);
      // 双页栏布局（旧备份无此字段跳过，不重置本机已有设置）
      if (settings.readerColumnMode >= 0) {
        FqReaderStore.saveColumnMode(settings.readerColumnMode);
      }
      FqReaderStore.saveVolumeKeyPaging(settings.readerVolumeKeyPaging);
      // 段评气泡颜色（旧备份无此字段跳过，不重置本机已有设置）
      if (settings.readerParagraphCommentColor !== null) {
        FqReaderStore.saveParagraphCommentColor(settings.readerParagraphCommentColor);
      }
      // 段评气泡样式（旧备份无此字段跳过，不重置本机已有设置）
      if (settings.readerParagraphCommentStyle >= 0) {
        FqReaderStore.saveParagraphCommentStyle(settings.readerParagraphCommentStyle);
      }
      // 对话高亮色（旧备份无此字段跳过，不重置本机已有设置）
      if (settings.readerDialogueHighlightColor !== null) {
        FqReaderStore.saveDialogueHighlightColor(settings.readerDialogueHighlightColor);
      }
      // 自定义对话高亮色板（旧备份无此字段跳过，不重置本机已有色板）
      if (settings.readerCustomDialogueColors !== null) {
        FqReaderStore.restoreCustomDialogueColors(settings.readerCustomDialogueColors);
      }
      // 自定义段评色板（旧备份无此字段跳过，不重置本机已有色板）
      if (settings.readerCustomParagraphColors !== null) {
        FqReaderStore.restoreCustomParagraphColors(settings.readerCustomParagraphColors);
      }
      // 自定义主题背景色板（旧备份无此字段跳过，不重置本机已有色板）
      if (settings.readerCustomBgColors !== null) {
        FqReaderStore.restoreCustomBgColors(settings.readerCustomBgColors);
      }
      // 自定义字色板（旧备份无此字段跳过，不重置本机已有色板）
      if (settings.readerCustomFontColors !== null) {
        FqReaderStore.restoreCustomFontColors(settings.readerCustomFontColors);
      }
      // 对话高亮形式三开关（旧备份无此字段跳过；任一开关存在即一组恢复，缺项用本机当前值兜底）
      if (settings.readerDialogueBgOn !== null || settings.readerDialogueUnderlineOn !== null
        || settings.readerDialogueFontColorOn !== null) {
        const curForms: FqReaderSettings = FqReaderStore.getSettings();
        FqReaderStore.saveDialogueForms(
          settings.readerDialogueBgOn ?? curForms.dialogueBgOn,
          settings.readerDialogueUnderlineOn ?? curForms.dialogueUnderlineOn,
          settings.readerDialogueFontColorOn ?? curForms.dialogueFontColorOn);
      }
      // 下划线线型（旧备份无此字段跳过，不重置本机已有设置）
      if (settings.readerDialogueUnderlineStyle >= 0) {
        FqReaderStore.saveDialogueUnderlineStyle(settings.readerDialogueUnderlineStyle);
      }
      // 我的、设置页面显示样式（旧备份无此字段跳过，不重置本机已有样式）
      if (settings.mineSettingsStyle >= 0) {
        FqAppSettingsStore.setMineSettingsStyle(settings.mineSettingsStyle);
      }
      // 启用短剧页开关（旧备份无此字段跳过，不重置本机已有设置）
      if (settings.dramaPageEnabled !== null) {
        FqAppSettingsStore.setDramaPageEnabled(settings.dramaPageEnabled);
      }
      // 悬浮底栏跟随滑动显隐（旧备份无此字段跳过，不重置本机已有设置）
      if (settings.tabBarFollowScroll !== null) {
        FqAppSettingsStore.setTabBarFollowScrollEnabled(settings.tabBarFollowScroll);
      }
      // 账号个性化推荐开关（旧备份无此字段跳过，不重置本机已有设置）
      if (settings.personalRecommend !== null) {
        FqAppSettingsStore.setPersonalRecommend(settings.personalRecommend);
      }
      // 推荐账号（旧备份无此字段跳过，不重置本机已有设置）
      if (settings.personalRecommendAccount !== null) {
        FqAppSettingsStore.setPersonalRecommendAccount(settings.personalRecommendAccount);
      }
      // 点击书籍直接进入阅读档位（旧备份无此字段跳过，不重置本机已有设置）
      if (settings.directReadMode >= 0) {
        FqAppSettingsStore.setDirectReadMode(settings.directReadMode);
      }
      // 屏幕区域点击翻页模式（旧备份无此字段跳过，不重置本机已有设置）
      if (settings.readerTapPagingMode >= 0) {
        FqReaderStore.saveTapPagingMode(settings.readerTapPagingMode);
      }
      // 漫画屏幕方向（旧备份无此字段跳过，不重置本机已有设置）
      if (settings.readerComicScreenOrientation >= 0) {
        FqReaderStore.saveComicScreenOrientation(settings.readerComicScreenOrientation);
      }
      // 漫画眉页/眉脚偏移与显示开关（旧备份无此字段跳过，不重置本机已有设置）
      if (settings.readerComicHeaderOffsetVp !== null || settings.readerComicFooterOffsetVp !== null) {
        const curComicLayout: FqReaderSettings = FqReaderStore.getSettings();
        FqReaderStore.saveComicPageLayout(
          settings.readerComicHeaderOffsetVp ?? curComicLayout.comicHeaderOffsetVp,
          settings.readerComicFooterOffsetVp ?? curComicLayout.comicFooterOffsetVp);
      }
      if (settings.readerComicShowHeaderFooter !== null) {
        FqReaderStore.saveComicShowHeaderFooter(settings.readerComicShowHeaderFooter);
      }
      if (settings.readerComicSuperResolution !== null) {
        FqReaderStore.saveComicSuperResolution(settings.readerComicSuperResolution);
      }
      // 阅读页/漫画页亮度 / 自动亮度 / 跟随系统亮度（旧备份无此字段跳过，不重置本机已有设置）
      if (settings.readerFollowSystemBrightness !== null || settings.readerAutoBrightness !== null
        || settings.readerBrightness >= 0) {
        const curBrightnessSettings: FqReaderSettings = FqReaderStore.getSettings();
        const followSystem: boolean = settings.readerFollowSystemBrightness ?? curBrightnessSettings.readerFollowSystemBrightness;
        const autoBright: boolean = settings.readerAutoBrightness ?? curBrightnessSettings.readerAutoBrightness;
        FqReaderStore.saveReaderBrightness(settings.readerBrightness, autoBright && !followSystem, followSystem);
      }
      // 小说/漫画阅读模式（旧备份无此字段跳过，不重置本机已有设置）
      if (settings.readerAppearanceMode >= 0) {
        FqReaderStore.saveReaderAppearanceMode(settings.readerAppearanceMode);
      }
      if (settings.comicAppearanceMode >= 0) {
        FqReaderStore.saveComicAppearanceMode(settings.comicAppearanceMode);
      }
      // 阅读页自动翻页（旧备份无此字段跳过，不重置本机已有设置）
      if (settings.readerAutoPageTurn !== null || settings.readerAutoPageTurnSeconds >= 0) {
        const curReader: FqReaderSettings = FqReaderStore.getSettings();
        FqReaderStore.saveAutoPageTurn(settings.readerAutoPageTurn ?? curReader.autoPageTurn,
          settings.readerAutoPageTurnSeconds >= 0
            ? settings.readerAutoPageTurnSeconds : curReader.autoPageTurnSeconds);
      }
      // 眉页/眉脚偏移与左右避让（旧备份无此字段跳过，不重置本机已有设置）
      if (settings.readerHeaderOffsetVp !== null || settings.readerFooterOffsetVp !== null
        || settings.readerSideAvoidVp !== null) {
        const curOffsets: FqReaderSettings = FqReaderStore.getSettings();
        FqReaderStore.savePageLayoutOffsets(
          settings.readerHeaderOffsetVp ?? curOffsets.headerOffsetVp,
          settings.readerFooterOffsetVp ?? curOffsets.footerOffsetVp,
          settings.readerSideAvoidVp ?? curOffsets.sideAvoidVp);
      }
      // 加入书架时可选分组（旧备份无此字段跳过，不重置本机已有设置）
      if (settings.addShelfPickGroup !== null) {
        FqAppSettingsStore.setAddShelfPickGroupEnabled(settings.addShelfPickGroup);
      }
      // 开启书源发现页签（旧备份无此字段跳过，不重置本机已有设置）
      if (settings.legadoExploreTabEnabled !== null) {
        FqAppSettingsStore.setLegadoExploreTabEnabled(settings.legadoExploreTabEnabled);
      }
      // 自定义阅读主题：先写回内嵌背景图文件（本机已有同名文件保留现状），
      // 再按模式校验重建条目（无内嵌数据的旧备份仍走沙箱文件存在性校验）
      for (const theme of settings.readerCustomThemes) {
        try {
          if (theme.lightBgData.length > 0) {
            FqReaderStore.writeBgBytes(theme.lightBgFile,
              buffer.from(theme.lightBgData, 'base64').buffer);
          }
          if (theme.darkBgData.length > 0) {
            FqReaderStore.writeBgBytes(theme.darkBgFile,
              buffer.from(theme.darkBgData, 'base64').buffer);
          }
        } catch (error) {
          // 单张背景图数据损坏时跳过该图，不阻断整份恢复
        }
      }
      for (const theme of settings.readerCustomThemes) {
        FqReaderStore.mergeCustomTheme(theme.id, theme.name,
          theme.lightBgFile, theme.lightFontColor, theme.lightFontSize,
          theme.lightFontIndex, theme.lightLineHeight,
          theme.darkBgFile, theme.darkFontColor, theme.darkFontSize,
          theme.darkFontIndex, theme.darkLineHeight,
          theme.lightBgColor, theme.darkBgColor,
          theme.lightCustomFontId, theme.darkCustomFontId,
          fqBackupDialogueToConfig(theme.lightDialogue),
          fqBackupDialogueToConfig(theme.darkDialogue),
          theme.lightSystemFontFamily, theme.darkSystemFontFamily,
          theme.lightHeaderOffset, theme.lightHeaderOffsetOn,
          theme.lightFooterOffset, theme.lightFooterOffsetOn,
          theme.lightSideAvoid, theme.lightSideAvoidOn,
          theme.darkHeaderOffset, theme.darkHeaderOffsetOn,
          theme.darkFooterOffset, theme.darkFooterOffsetOn,
          theme.darkSideAvoid, theme.darkSideAvoidOn);
      }
      if (settings.readerCustomThemeId.length > 0
        && FqReaderStore.hasCustomTheme(settings.readerCustomThemeId)) {
        FqReaderStore.selectCustomTheme(settings.readerCustomThemeId);
      }
      settingsApplied = true;
    }
    return new FqLibraryBackupRestoreResult(shelfAdded, browseAdded, listenAdded,
      readerAdded, episodesAdded, progressAdded, settingsApplied, playbackApplied, groupsApplied,
      legadoSourcesAdded, legadoShelfAdded, replaceRulesAdded, voiceAiRulesMerged);
  }

  /** 当前应用版本号（备份元信息；获取失败返回空串）。 */
  private static appVersion(): string {
    try {
      const info: bundleManager.BundleInfo =
        bundleManager.getBundleInfoForSelfSync(bundleManager.BundleFlag.GET_BUNDLE_INFO_DEFAULT);
      if (info.versionName.length > 0) {
        return info.versionName;
      }
    } catch (error) {
      // 回退空串
    }
    return '';
  }
}
