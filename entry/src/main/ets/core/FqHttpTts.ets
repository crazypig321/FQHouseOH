/**
 * httpTTS 在线朗读引擎（legado httpTTS JSON 兼容子集）。
 *
 * 引擎配置支持 legado 常见字段（name / url / contentType / enabled）与
 * 扩展字段（method / body / headers / format / maxChars）。占位符：
 * - {{speakText}}：朗读文本（URL 内自动 percent-encode，body 内原文）；
 * - {{speakTextJson}}：朗读文本（JSON 字符串转义，用于 JSON 请求体）；
 * - {{speakTextUriTwice}}：朗读文本（双重 URL 编码，百度等表单接口 tex 用，
 *   服务端表单解码一次后接口内部再解码一次，&/% 等特殊字符不丢不截断）；
 * - {{speedRate}}：语速浮点（如 1.25）；
 * - {{speedPercent}}：语速百分比整数（如 125）；
 * - {{speedScaled:min:max:base}}：语速档位映射，值 = min(max(round(base×语速), min), max)，
 *   用于百度等按档位调速的引擎（百度 spd 0~15 档、5 为常速：spd={{speedScaled:0:15:5}}）；
 * - {{style}}：引擎声明的语气当前值（styles 数组条目 value，长按引擎「语气」切换；
 *   未声明 styles 的引擎该占位符替换为空串）。
 *
 * 引擎能力声明（导入 JSON 扩展字段）：
 * - token：{header, label}——引擎需用户密钥，合成时注入 token.header 请求头；
 *   声明后长按引擎出现「填写密钥」菜单（tokenValue 持久化，密钥缺失时合成显式报错）；
 * - styles：[{value, label}]——引擎支持的语气列表，声明后长按引擎出现「语气」菜单。
 *
 * 合成链路：按引擎配置发 http 请求 → 字节嗅探（RIFF→wav / ID3|帧同步→mp3，
 * format 字段可显式指定）→ wav RIFF 解析或 fq.decodeMp3 解码 →
 * 小端 i16 PCM（sampleRate/channels 由解码结果给出）。
 * 瞬态失败（引擎接口限流、网络抖动等）自动重试，非瞬态失败立即报错。
 *
 * 内置引擎例外：url 为 fqbackend:// 时不走 http，改经 FqBackend NAPI 桥请求
 * 本地 Rust 核心的 /api/v1/tts/edge（内置 Edge 朗读），回包恒为 mp3。
 */

import http from '@ohos.net.http';
import { util } from '@kit.ArkTS';
import { BusinessError } from '@kit.BasicServicesKit';
import fq, { FqMp3DecodeResult } from 'libfqapi_napi.so';
import { FqBackend } from './FqBackend';
import { fqAsArray, fqAsRecord, fqBool, fqStr } from './FqJson';

/** 系统朗读引擎 id（非 http 引擎，CoreSpeechKit）。 */
export const FQ_TTS_SYSTEM_ENGINE_ID: string = 'system';

/** 默认单次合成字符上限（句读边界切分）。 */
export const FQ_HTTP_TTS_DEFAULT_MAX_CHARS: number = 280;

const FQ_HTTP_TTS_MIN_MAX_CHARS: number = 50;
const FQ_HTTP_TTS_MAX_MAX_CHARS: number = 1000;

/** 内置后端引擎 URL scheme：fqbackend://path?query，经 FqBackend NAPI 桥请求本地 Rust 核心。 */
export const FQ_TTS_BACKEND_SCHEME: string = 'fqbackend://';

/** 内置 Edge 引擎 id 前缀（恢复内置/备份过滤按前缀识别）。 */
export const FQ_TTS_BUILTIN_EDGE_ID_PREFIX: string = 'builtin-edge-';

/** 内置 Edge 引擎单次合成字符上限（rust tts 端点单次上限 2000，留安全余量）。 */
const FQ_TTS_BUILTIN_EDGE_MAX_CHARS: number = 500;

/** TTS 引擎音色性别标签钳制（分角色朗读自动分配/随机音色匹配用）：'' | 'male' | 'female'。 */
export function fqTtsVoiceGenderClamp(raw: string): string {
  const value: string = raw.trim().toLowerCase();
  return value === 'male' || value === 'female' ? value : '';
}

/** TTS 引擎音色年龄段钳制：'' | 'child' | 'young' | 'middle' | 'elder'。 */
export function fqTtsVoiceAgeClamp(raw: string): string {
  const value: string = raw.trim().toLowerCase();
  return value === 'child' || value === 'young' || value === 'middle' || value === 'elder'
    ? value : '';
}

/** 引擎音色特点标签条数上限。 */
export const FQ_TTS_VOICE_TAG_MAX_COUNT: number = 8;
/** 引擎音色单条特点标签长度上限。 */
export const FQ_TTS_VOICE_TAG_MAX_LEN: number = 12;

/** 引擎音色特点标签钳制（去空/去重/截断条数与长度）。 */
export function fqTtsVoiceTagsClamp(raw: string[]): string[] {
  const out: string[] = [];
  for (const item of raw) {
    if (typeof item !== 'string') {
      continue;
    }
    const tag: string = item.trim().substring(0, FQ_TTS_VOICE_TAG_MAX_LEN);
    if (tag.length === 0 || out.indexOf(tag) >= 0) {
      continue;
    }
    if (out.length >= FQ_TTS_VOICE_TAG_MAX_COUNT) {
      break;
    }
    out.push(tag);
  }
  return out;
}

/** 音色性别显示名（编辑器/副标题）：男 / 女 / 未标注。 */
export function fqTtsVoiceGenderLabel(gender: string): string {
  if (gender === 'male') {
    return '男';
  }
  if (gender === 'female') {
    return '女';
  }
  return '未标注';
}

/** 音色年龄段显示名：小孩 / 年轻 / 中年 / 老人 / 未标注。 */
export function fqTtsVoiceAgeLabel(age: string): string {
  if (age === 'child') {
    return '小孩';
  }
  if (age === 'young') {
    return '年轻';
  }
  if (age === 'middle') {
    return '中年';
  }
  if (age === 'elder') {
    return '老人';
  }
  return '未标注';
}

/** 音色参数摘要（如「女 · 年轻 · 甜美」；未标注项省略，全空返回空串）。 */
export function fqTtsVoiceProfileSummary(gender: string, age: string,
  tags: string[]): string {
  const parts: string[] = [];
  if (gender === 'male' || gender === 'female') {
    parts.push(gender === 'male' ? '男' : '女');
  }
  if (fqTtsVoiceAgeClamp(age).length > 0) {
    parts.push(fqTtsVoiceAgeLabel(age));
  }
  for (const tag of fqTtsVoiceTagsClamp(tags)) {
    parts.push(tag);
  }
  return parts.join(' · ');
}

/** 引擎声明语气条数上限。 */
const FQ_TTS_STYLE_MAX_COUNT: number = 20;
/** 引擎声明语气 value/label 长度上限。 */
const FQ_TTS_STYLE_TEXT_MAX: number = 64;
/** 引擎 token.header/tokenLabel 长度上限。 */
const FQ_TTS_TOKEN_TEXT_MAX: number = 256;
/** 用户填写密钥长度上限。 */
const FQ_TTS_TOKEN_VALUE_MAX: number = 512;

/** fqbackend:// 请求桥超时（ms）：rust 侧 Edge 合成内部超时 30s，桥超时略放宽。 */
const FQ_TTS_BACKEND_REQUEST_TIMEOUT_MS: number = 35000;

/** 瞬态错误（引擎接口限流、网络抖动等）：synthesize 自动重试，不立即中断朗读。 */
export class FqTtsTransientError extends Error {
}

/** 引擎 JSON 错误响应体（百度限流 JSON 及常见错误字段的兼容形态）。 */
interface FqTtsJsonErrorBody {
  err_msg?: string;
  err_detail?: string;
  err_no?: number;
  msg?: string;
  message?: string;
}

/** 内置 Edge 音色（微软 Edge TTS zh-CN Neural 系 + 多语言系）。 */
export class FqTtsEdgeVoice {
  readonly voice: string;
  readonly name: string;
  readonly gender: string;
  readonly age: string;
  readonly tags: string[];

  constructor(voice: string, name: string, gender: string = '', age: string = '',
    tags: string[] = []) {
    this.voice = voice;
    this.name = name;
    this.gender = fqTtsVoiceGenderClamp(gender);
    this.age = fqTtsVoiceAgeClamp(age);
    this.tags = fqTtsVoiceTagsClamp(tags);
  }
}

/** 内置 Edge 多语言音色（en-US Multilingual 系，新一代音色，中英混读更自然）。 */
const FQ_TTS_EDGE_VOICE_AVA: FqTtsEdgeVoice =
  new FqTtsEdgeVoice('en-US-AvaMultilingualNeural', 'Ava（多语言）', 'female', 'young');
const FQ_TTS_EDGE_VOICE_EMMA: FqTtsEdgeVoice =
  new FqTtsEdgeVoice('en-US-EmmaMultilingualNeural', 'Emma（多语言）', 'female', 'young');
const FQ_TTS_EDGE_VOICE_BRIAN: FqTtsEdgeVoice =
  new FqTtsEdgeVoice('en-US-BrianMultilingualNeural', 'Brian（多语言）', 'male', 'middle');
const FQ_TTS_EDGE_VOICE_ANDREW: FqTtsEdgeVoice =
  new FqTtsEdgeVoice('en-US-AndrewMultilingualNeural', 'Andrew（多语言）', 'male', 'middle');

/** 内置 Edge 音色表（晓晓默认启用，其余默认停用；带结构化音色元数据）。 */
export const FQ_TTS_BUILTIN_EDGE_VOICES: FqTtsEdgeVoice[] = [
  new FqTtsEdgeVoice('zh-CN-XiaoxiaoNeural', '晓晓', 'female', 'young'),
  new FqTtsEdgeVoice('zh-CN-XiaoyiNeural', '晓伊', 'female', 'young'),
  new FqTtsEdgeVoice('zh-CN-YunjianNeural', '云健', 'male', 'middle'),
  new FqTtsEdgeVoice('zh-CN-YunxiNeural', '云希', 'male', 'young'),
  new FqTtsEdgeVoice('zh-CN-YunxiaNeural', '云夏', 'female', 'child'),
  new FqTtsEdgeVoice('zh-CN-YunyangNeural', '云扬', 'male', 'middle', ['播音腔']),
  FQ_TTS_EDGE_VOICE_AVA,
  FQ_TTS_EDGE_VOICE_EMMA,
  FQ_TTS_EDGE_VOICE_BRIAN,
  FQ_TTS_EDGE_VOICE_ANDREW,
];

/** 内置 Edge 多语言音色子表（老安装一次性补种用）。 */
export const FQ_TTS_BUILTIN_EDGE_MULTILINGUAL_VOICES: FqTtsEdgeVoice[] = [
  FQ_TTS_EDGE_VOICE_AVA,
  FQ_TTS_EDGE_VOICE_EMMA,
  FQ_TTS_EDGE_VOICE_BRIAN,
  FQ_TTS_EDGE_VOICE_ANDREW,
];

/** 内置 Edge 引擎固定 id（builtin-edge-xiaoxiao 形态）。 */
export function fqTtsBuiltinEdgeId(voice: FqTtsEdgeVoice): string {
  const raw: string = voice.voice.replace(/^[A-Za-z]{2}-[A-Za-z]{2}-/, '');
  const short: string = raw.endsWith('Neural') ? raw.substring(0, raw.length - 6) : raw;
  return `${FQ_TTS_BUILTIN_EDGE_ID_PREFIX}${short.toLowerCase()}`;
}

/** 是否内置 Edge 引擎 id。 */
export function fqTtsIsBuiltinEdgeId(id: string): boolean {
  return id.startsWith(FQ_TTS_BUILTIN_EDGE_ID_PREFIX);
}

/** 构造内置 Edge 引擎（fqbackend:// 直连后端 /api/v1/tts/edge，mp3 回包）。 */
export function fqTtsBuiltinEdgeEngine(voice: FqTtsEdgeVoice,
  enabled: boolean): FqHttpTtsEngine {
  const id: string = fqTtsBuiltinEdgeId(voice);
  const url: string =
    `${FQ_TTS_BACKEND_SCHEME}/api/v1/tts/edge?voice=${voice.voice}&rate={{speedRate}}&text={{speakText}}`;
  return new FqHttpTtsEngine(id, `Edge ${voice.name}`, url, 'GET', '', '', {},
    'mp3', FQ_TTS_BUILTIN_EDGE_MAX_CHARS, enabled, '', '', '', [], '', voice.gender,
    voice.age, voice.tags);
}

/** 引擎声明的语气选项（导入 JSON styles 数组条目）。 */
export class FqTtsStyleOption {
  readonly value: string;
  readonly label: string;

  constructor(value: string, label: string) {
    this.value = value;
    this.label = label;
  }
}

/** httpTTS 引擎配置。 */
export class FqHttpTtsEngine {
  /** 稳定 id（url+method+body 哈希；'system' 保留给系统朗读）。 */
  readonly id: string;
  name: string;
  /** 请求模板（含占位符；http/https）。 */
  url: string;
  /** 'GET' | 'POST'。 */
  method: string;
  /** POST 请求 Content-Type（空则用系统默认）。 */
  contentType: string;
  /** POST body 模板（含占位符）。 */
  body: string;
  /** 附加请求头。 */
  headers: Record<string, string>;
  /** 响应音频格式：'auto'（字节嗅探）| 'mp3' | 'wav'。 */
  format: string;
  /** 单次合成字符上限（50~1000）。 */
  maxChars: number;
  enabled: boolean;
  /** 密钥注入请求头名（token.header 声明；空 = 无需密钥）。 */
  tokenHeader: string;
  /** 密钥填写提示（token.label 声明）。 */
  tokenLabel: string;
  /** 用户填写的密钥值（长按引擎「填写密钥」；空 = 未填）。 */
  tokenValue: string;
  /** 声明的语气选项（styles 声明；空 = 无语气能力）。 */
  styles: FqTtsStyleOption[];
  /** 当前选中语气 value（{{style}} 替换值；无声明恒空）。 */
  styleValue: string;
  /** 音色性别（'male' | 'female' | ''；分角色朗读自动分配与随机音色按性别匹配用）。 */
  voiceGender: string;
  /** 音色年龄段（'child' | 'young' | 'middle' | 'elder' | ''；分角色朗读匹配用）。 */
  voiceAge: string;
  /** 音色特点标签（自由标签如 沉稳/甜美/威严/播音腔；分角色朗读匹配用）。 */
  voiceTags: string[];

  constructor(id: string, name: string, url: string, method: string, contentType: string,
    body: string, headers: Record<string, string>, format: string, maxChars: number,
    enabled: boolean, tokenHeader: string = '', tokenLabel: string = '',
    tokenValue: string = '', styles: FqTtsStyleOption[] = [], styleValue: string = '',
    voiceGender: string = '', voiceAge: string = '', voiceTags: string[] = []) {
    this.id = id;
    this.name = name;
    this.url = url;
    this.method = method;
    this.contentType = contentType;
    this.body = body;
    this.headers = headers;
    this.format = format;
    this.maxChars = maxChars;
    this.enabled = enabled;
    this.tokenHeader = tokenHeader;
    this.tokenLabel = tokenLabel;
    this.tokenValue = tokenValue;
    this.styles = styles;
    this.styleValue = styleValue;
    this.voiceGender = fqTtsVoiceGenderClamp(voiceGender);
    this.voiceAge = fqTtsVoiceAgeClamp(voiceAge);
    this.voiceTags = fqTtsVoiceTagsClamp(voiceTags);
  }

  /** 存储序列化（preferences / 备份共用形态）。 */
  toRecord(): Record<string, Object> {
    const styleRecords: Object[] = [];
    for (const style of this.styles) {
      const styleRecord: Record<string, Object> = {
        'value': style.value,
        'label': style.label,
      };
      styleRecords.push(styleRecord);
    }
    const tagRecords: Object[] = [];
    for (const tag of this.voiceTags) {
      tagRecords.push(tag);
    }
    const record: Record<string, Object> = {
      'id': this.id,
      'name': this.name,
      'url': this.url,
      'method': this.method,
      'contentType': this.contentType,
      'body': this.body,
      'headers': this.headers,
      'format': this.format,
      'maxChars': this.maxChars,
      'enabled': this.enabled,
      'tokenHeader': this.tokenHeader,
      'tokenLabel': this.tokenLabel,
      'tokenValue': this.tokenValue,
      'styles': styleRecords,
      'styleValue': this.styleValue,
      'voiceGender': this.voiceGender,
      'voiceAge': this.voiceAge,
      'voiceTags': tagRecords,
    };
    return record;
  }

  /** 从存储/导入 JSON 记录还原（url 非法返回 null）。 */
  static fromRecord(rec: Record<string, Object>): FqHttpTtsEngine | null {
    const url: string = fqStr(rec, 'url').trim();
    const isBackendUrl: boolean = url.startsWith(FQ_TTS_BACKEND_SCHEME);
    if (url.length === 0
      || !(isBackendUrl || url.startsWith('http://') || url.startsWith('https://'))) {
      return null;
    }
    let name: string = fqStr(rec, 'name').trim();
    if (name.length === 0) {
      name = isBackendUrl ? 'Edge 引擎' : FqHttpTtsEngine.hostOf(url);
    }
    const method: string = fqStr(rec, 'method').trim().toUpperCase() === 'POST' ? 'POST' : 'GET';
    const contentType: string = fqStr(rec, 'contentType').trim();
    const body: string = fqStr(rec, 'body');
    const formatRaw: string = fqStr(rec, 'format').trim().toLowerCase();
    const format: string = formatRaw === 'mp3' || formatRaw === 'wav' ? formatRaw : 'auto';
    const rawMaxChars: Object | undefined = rec['maxChars'];
    let maxChars: number = FQ_HTTP_TTS_DEFAULT_MAX_CHARS;
    if (typeof rawMaxChars === 'number' && Number.isFinite(rawMaxChars) && rawMaxChars > 0) {
      maxChars = Math.min(FQ_HTTP_TTS_MAX_MAX_CHARS,
        Math.max(FQ_HTTP_TTS_MIN_MAX_CHARS, Math.round(rawMaxChars)));
    }
    const enabledRaw: Object | undefined = rec['enabled'];
    const enabled: boolean = enabledRaw === undefined ? true : fqBool(rec, 'enabled');
    const headersRec: Record<string, Object> | null = fqAsRecord(rec['headers']);
    const headers: Record<string, string> = {};
    if (headersRec !== null) {
      const keys: string[] = Object.keys(headersRec);
      for (const key of keys) {
        const value: Object | undefined = headersRec[key];
        if (typeof value === 'string' && key.length > 0) {
          headers[key] = value;
        }
      }
    }
    let id: string = fqStr(rec, 'id').trim();
    if (id.length === 0 || id === FQ_TTS_SYSTEM_ENGINE_ID) {
      id = FqHttpTtsEngine.stableId(url, method, body);
    }
    // 密钥声明：token.header 必填非空，缺省整个声明忽略
    const tokenRec: Record<string, Object> | null = fqAsRecord(rec['token']);
    let tokenHeader: string = '';
    let tokenLabel: string = '';
    if (tokenRec !== null) {
      const header: string = fqStr(tokenRec, 'header').trim();
      if (header.length > 0 && header.length <= FQ_TTS_TOKEN_TEXT_MAX) {
        tokenHeader = header;
        tokenLabel = fqStr(tokenRec, 'label').trim().substring(0, FQ_TTS_TOKEN_TEXT_MAX);
      }
    }
    if (tokenHeader.length === 0) {
      // 持久化/备份记录为 toRecord 扁平形态（无嵌套 token 对象）：回退读扁平声明字段
      const header: string = fqStr(rec, 'tokenHeader').trim();
      if (header.length > 0 && header.length <= FQ_TTS_TOKEN_TEXT_MAX) {
        tokenHeader = header;
        tokenLabel = fqStr(rec, 'tokenLabel').trim().substring(0, FQ_TTS_TOKEN_TEXT_MAX);
      }
    }
    const tokenValue: string = fqStr(rec, 'tokenValue').substring(0, FQ_TTS_TOKEN_VALUE_MAX);
    // 语气声明：value 必填非空，label 缺省回退 value
    const stylesRaw: Object[] | null = fqAsArray(rec['styles']);
    const styles: FqTtsStyleOption[] = [];
    if (stylesRaw !== null) {
      for (const styleItem of stylesRaw) {
        if (styles.length >= FQ_TTS_STYLE_MAX_COUNT) {
          break;
        }
        const styleRec: Record<string, Object> | null = fqAsRecord(styleItem);
        if (styleRec === null) {
          continue;
        }
        const value: string = fqStr(styleRec, 'value').trim();
        if (value.length === 0 || value.length > FQ_TTS_STYLE_TEXT_MAX) {
          continue;
        }
        let label: string = fqStr(styleRec, 'label').trim();
        if (label.length === 0 || label.length > FQ_TTS_STYLE_TEXT_MAX) {
          label = value;
        }
        styles.push(new FqTtsStyleOption(value, label));
      }
    }
    // 语气当前值：必须在声明列表内，缺省/非法回退首个声明语气（无声明恒空）
    let styleValue: string = fqStr(rec, 'styleValue').substring(0, FQ_TTS_STYLE_TEXT_MAX);
    if (!styles.some((style: FqTtsStyleOption): boolean => style.value === styleValue)) {
      styleValue = styles.length > 0 ? styles[0].value : '';
    }
    const voiceGender: string = fqTtsVoiceGenderClamp(fqStr(rec, 'voiceGender'));
    const voiceAge: string = fqTtsVoiceAgeClamp(fqStr(rec, 'voiceAge'));
    const voiceTagsRaw: Object[] | null = fqAsArray(rec['voiceTags']);
    const voiceTagsInput: string[] = [];
    if (voiceTagsRaw !== null) {
      for (const tagItem of voiceTagsRaw) {
        if (typeof tagItem === 'string') {
          voiceTagsInput.push(tagItem);
        }
      }
    }
    const voiceTags: string[] = fqTtsVoiceTagsClamp(voiceTagsInput);
    return new FqHttpTtsEngine(id, name, url, method, contentType, body, headers, format,
      maxChars, enabled, tokenHeader, tokenLabel, tokenValue, styles, styleValue, voiceGender,
      voiceAge, voiceTags);
  }

  /** 引擎稳定 id：url+method+body 哈希（同配置重复导入去重）。 */
  static stableId(url: string, method: string, body: string): string {
    const source: string = `${method}\n${url}\n${body}`;
    let hash: number = 5381;
    for (let i: number = 0; i < source.length; i++) {
      hash = ((hash << 5) + hash + source.charCodeAt(i)) | 0;
    }
    return `e${(hash >>> 0).toString(36)}`;
  }

  /** URL host（引擎名缺省回退）。 */
  private static hostOf(url: string): string {
    const rest: string = url.startsWith('https://') ? url.substring(8) : url.substring(7);
    const slash: number = rest.indexOf('/');
    return slash > 0 ? rest.substring(0, slash) : rest;
  }
}

/** 解码后的合成音频（小端 i16 交错 PCM）。 */
export class FqHttpTtsAudio {
  readonly sampleRate: number;
  readonly channels: number;
  readonly pcm: ArrayBuffer;

  constructor(sampleRate: number, channels: number, pcm: ArrayBuffer) {
    this.sampleRate = sampleRate;
    this.channels = channels;
    this.pcm = pcm;
  }
}

/** 可取消的合成任务（flush/切引擎时作废在途 http 请求）。 */
export class FqHttpTtsTask {
  private client: http.HttpRequest | null = null;
  private cancelled: boolean = false;

  isCancelled(): boolean {
    return this.cancelled;
  }

  cancel(): void {
    this.cancelled = true;
    const client: http.HttpRequest | null = this.client;
    this.client = null;
    if (client !== null) {
      FqHttpTts.safeDestroy(client);
    }
  }

  /** 绑定底层 http 客户端（仅 FqHttpTts.synthesize 内部使用）。 */
  bind(client: http.HttpRequest): void {
    if (this.cancelled) {
      FqHttpTts.safeDestroy(client);
      return;
    }
    this.client = client;
  }
}

export class FqHttpTts {
  /**
   * 解析 httpTTS 导入 JSON（legado 单对象或数组）。
   * 无效 JSON 或无有效条目时抛错。
   */
  static parseEnginesJson(raw: string): FqHttpTtsEngine[] {
    const trimmed: string = raw.trim();
    if (trimmed.length === 0) {
      throw new Error('导入内容为空');
    }
    const parsed: Object | null = JSON.parse(trimmed);
    const items: Object[] = [];
    if (parsed !== null && fqAsRecord(parsed) !== null) {
      items.push(parsed);
    } else {
      const arr: Object[] | null = fqAsArray(parsed);
      if (arr === null) {
        throw new Error('导入内容不是有效的 httpTTS JSON');
      }
      for (const item of arr) {
        items.push(item);
      }
    }
    const engines: FqHttpTtsEngine[] = [];
    for (const item of items) {
      const rec: Record<string, Object> | null = fqAsRecord(item);
      if (rec === null) {
        continue;
      }
      // 导入通道不收内置引擎配置（防止手贴覆盖/伪造内置项，内置引擎走「恢复内置」菜单）
      if (fqStr(rec, 'url').trim().startsWith(FQ_TTS_BACKEND_SCHEME)) {
        throw new Error('内置 Edge 引擎无需导入：请在引擎管理页选择「恢复内置 Edge 引擎」添加');
      }
      const engine: FqHttpTtsEngine | null = FqHttpTtsEngine.fromRecord(rec);
      if (engine !== null) {
        engines.push(engine);
      }
    }
    if (engines.length === 0) {
      throw new Error('导入内容中没有有效的 TTS 引擎（url 必须为 http(s) 地址）');
    }
    return engines;
  }

  /**
   * 合成一段文本：按引擎配置请求 → 嗅探/解码 → PCM。
   * task.cancel() 可随时作废在途请求（Promise 会以异常结算）。
   * 瞬态失败（引擎接口限流、网络抖动）自动重试，最多 3 次尝试。
   */
  static async synthesize(engine: FqHttpTtsEngine, text: string, rate: number,
    task: FqHttpTtsTask, styleOverride: string = ''): Promise<FqHttpTtsAudio> {
    if (text.length === 0) {
      throw new Error('朗读文本为空');
    }
    if (engine.url.startsWith(FQ_TTS_BACKEND_SCHEME)) {
      return FqHttpTts.synthesizeViaBackend(engine, text, rate, task, styleOverride);
    }
    let lastError: Error = new Error('引擎合成失败');
    for (let attempt: number = 0; attempt < 3; attempt++) {
      if (attempt > 0) {
        await FqHttpTts.waitRetryDelay(attempt, task);
        if (task.isCancelled()) {
          throw new Error('已取消');
        }
      }
      try {
        return await FqHttpTts.synthesizeDirect(engine, text, rate, task, styleOverride);
      } catch (error) {
        const err: Error = error as Error;
        if (task.isCancelled()) {
          throw err;
        }
        lastError = err;
        if (!(error instanceof FqTtsTransientError)) {
          throw err;
        }
      }
    }
    throw lastError;
  }

  /** 重试间隔等待（attempt×1.5s，每 250ms 检查一次任务取消，取消立即返回）。 */
  private static waitRetryDelay(attempt: number, task: FqHttpTtsTask): Promise<void> {
    return new Promise<void>((resolve: (value: void) => void) => {
      const stepMs: number = 250;
      const totalMs: number = attempt * 1500;
      let waited: number = 0;
      const timer: number = setInterval(() => {
        waited += stepMs;
        if (waited >= totalMs || task.isCancelled()) {
          clearInterval(timer);
          resolve();
        }
      }, stepMs);
    });
  }

  /** 单次直连合成（无重试）：瞬态失败抛 FqTtsTransientError，由 synthesize 统一重试。 */
  private static async synthesizeDirect(engine: FqHttpTtsEngine, text: string,
    rate: number, task: FqHttpTtsTask, styleOverride: string = ''): Promise<FqHttpTtsAudio> {
    if (engine.tokenHeader.length > 0 && engine.tokenValue.trim().length === 0) {
      throw new Error('该引擎需要密钥：长按引擎「填写密钥」后使用');
    }
    const url: string = FqHttpTts.applyPlaceholders(
      FqHttpTts.applyEngineValues(engine, engine.url, styleOverride), text, true, rate);
    const isPost: boolean = engine.method === 'POST';
    const client: http.HttpRequest = http.createHttp();
    task.bind(client);
    if (task.isCancelled()) {
      throw new Error('已取消');
    }
    const header: Record<string, string> = FqHttpTts.buildHeader(engine);
    const options: http.HttpRequestOptions = {
      method: isPost ? http.RequestMethod.POST : http.RequestMethod.GET,
      expectDataType: http.HttpDataType.ARRAY_BUFFER,
      header: header,
      connectTimeout: 10000,
      readTimeout: 30000,
    };
    if (isPost) {
      options.extraData = FqHttpTts.applyPlaceholders(
        FqHttpTts.applyEngineValues(engine, engine.body, styleOverride), text, false, rate);
    }
    try {
      let response: http.HttpResponse;
      try {
        response = await client.request(url, options);
      } catch (error) {
        if (task.isCancelled()) {
          throw new Error('已取消');
        }
        const err: BusinessError = error as BusinessError;
        throw new FqTtsTransientError(
          `引擎请求失败：${err.message !== undefined ? err.message : '网络错误'}`);
      }
      if (task.isCancelled()) {
        throw new Error('已取消');
      }
      if (response.responseCode < 200 || response.responseCode >= 300) {
        const message: string = `引擎响应失败（${response.responseCode}）`;
        if (response.responseCode === 429 || response.responseCode >= 500) {
          throw new FqTtsTransientError(message);
        }
        throw new Error(message);
      }
      const result: Object = response.result;
      if (!(result instanceof ArrayBuffer) || result.byteLength === 0) {
        throw new FqTtsTransientError('引擎未返回音频数据');
      }
      const audio: FqHttpTtsAudio =
        await FqHttpTts.decodeAudio(engine, new Uint8Array(result));
      if (task.isCancelled()) {
        throw new Error('已取消');
      }
      return audio;
    } finally {
      FqHttpTts.safeDestroy(client);
    }
  }

  /** 试听短句（引擎管理页）：合成一小段固定文本。 */
  static previewText(): string {
    return '你好，这是TTS引擎试听。';
  }

  /**
   * fqbackend:// 引擎合成：模板拆 path+query（占位符照常替换）→
   * FqBackend.getBinary 走 NAPI 桥 → mp3 解码。仅 GET 语义。
   */
  private static async synthesizeViaBackend(engine: FqHttpTtsEngine, text: string,
    rate: number, task: FqHttpTtsTask, styleOverride: string = ''): Promise<FqHttpTtsAudio> {
    const rest: string = engine.url.substring(FQ_TTS_BACKEND_SCHEME.length);
    const queryIndex: number = rest.indexOf('?');
    const path: string = queryIndex >= 0 ? rest.substring(0, queryIndex) : rest;
    const rawQuery: string = queryIndex >= 0 ? rest.substring(queryIndex + 1) : '';
    const query: string = FqHttpTts.applyPlaceholders(
      FqHttpTts.applyEngineValues(engine, rawQuery, styleOverride), text, true, rate);
    const audio: ArrayBuffer = await FqBackend.get()
      .getBinary(path.startsWith('/') ? path : `/${path}`, query, FQ_TTS_BACKEND_REQUEST_TIMEOUT_MS);
    if (task.isCancelled()) {
      throw new Error('已取消');
    }
    if (audio.byteLength === 0) {
      throw new Error('引擎未返回音频数据');
    }
    return FqHttpTts.decodeAudio(engine, new Uint8Array(audio));
  }

  private static decodeAudio(engine: FqHttpTtsEngine,
    bytes: Uint8Array): Promise<FqHttpTtsAudio> {
    const format: string = FqHttpTts.sniffFormat(bytes, engine.format);
    if (format === 'wav') {
      return Promise.resolve(FqHttpTts.parseWav(bytes));
    }
    if (format === 'mp3') {
      return fq.decodeMp3(bytes)
        .then((result: FqMp3DecodeResult): FqHttpTtsAudio =>
          new FqHttpTtsAudio(result.sampleRate, result.channels, result.pcm))
        .catch((error: BusinessError): FqHttpTtsAudio => {
          throw new Error(`mp3 解码失败：${error.message !== undefined ? error.message : '未知错误'}`);
        });
    }
    const jsonError: string | null = FqHttpTts.extractJsonError(bytes);
    if (jsonError !== null) {
      throw new FqTtsTransientError(jsonError);
    }
    throw new Error('无法识别引擎音频格式（仅支持 mp3/wav，可在引擎 format 字段指定）');
  }

  /**
   * 字节嗅探：RIFF→wav；ID3 / MPEG 帧同步→mp3。
   * 魔数嗅探优先（真音频必有标准文件头）；声明了 format 但嗅探不出时，
   * 先检查是否为 JSON 错误响应（如引擎接口限流返回 JSON），是则抛瞬态错误，
   * 否则兜底信任声明格式。
   */
  private static sniffFormat(bytes: Uint8Array, declared: string): string {
    const sniffed: string = FqHttpTts.sniffMagic(bytes);
    if (sniffed !== '') {
      return sniffed;
    }
    if (declared === 'mp3' || declared === 'wav') {
      const jsonError: string | null = FqHttpTts.extractJsonError(bytes);
      if (jsonError !== null) {
        throw new FqTtsTransientError(jsonError);
      }
      return declared;
    }
    return '';
  }

  /** 纯魔数嗅探：RIFF→wav；ID3 / MPEG 帧同步→mp3；识别不出返回空串。 */
  private static sniffMagic(bytes: Uint8Array): string {
    const len: number = bytes.byteLength;
    if (len >= 12 && bytes[0] === 0x52 && bytes[1] === 0x49 && bytes[2] === 0x46
      && bytes[3] === 0x46 && bytes[8] === 0x57 && bytes[9] === 0x41
      && bytes[10] === 0x56 && bytes[11] === 0x45) {
      return 'wav';
    }
    if (len >= 3 && bytes[0] === 0x49 && bytes[1] === 0x44 && bytes[2] === 0x33) {
      return 'mp3';
    }
    if (len >= 2 && bytes[0] === 0xFF && (bytes[1] & 0xE0) === 0xE0) {
      return 'mp3';
    }
    return '';
  }

  /**
   * JSON 错误响应提取（引擎接口限流/报错时常以 HTTP 200 + JSON 返回错误，
   * 如百度 {"err_no":529,"err_msg":"ratelimit error",...}）。
   * 返回可读错误消息；不是 JSON（首字节非 {）时返回 null。
   */
  private static extractJsonError(bytes: Uint8Array): string | null {
    if (bytes.byteLength < 2 || bytes[0] !== 0x7B) {
      return null;
    }
    let body: string = '';
    try {
      body = util.TextDecoder.create('utf-8', { fatal: false }).decodeToString(bytes);
    } catch (error) {
      return null;
    }
    try {
      const parsed: FqTtsJsonErrorBody = JSON.parse(body) as FqTtsJsonErrorBody;
      const msg: string = parsed.err_msg ?? parsed.msg ?? parsed.message ?? parsed.err_detail ?? '';
      const no: string = parsed.err_no !== undefined ? String(parsed.err_no) : '';
      if (msg.length > 0 || no.length > 0) {
        const suffix: string = no.length > 0 ? `（${no}）` : '';
        return `引擎接口错误：${msg}${suffix}`;
      }
    } catch (error) {
      // 非 JSON 结构：走兜底原文提示
    }
    return `引擎返回了非音频内容：${body.substring(0, 80)}`;
  }

  /** WAV RIFF 解析（仅 PCM s16le 单/双声道；data 与 fmt 顺序不限）。 */
  private static parseWav(bytes: Uint8Array): FqHttpTtsAudio {
    const view: DataView = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength);
    const total: number = bytes.byteLength;
    if (total < 44) {
      throw new Error('wav 数据不完整');
    }
    let offset: number = 12;
    let audioFormat: number = 0;
    let channels: number = 0;
    let sampleRate: number = 0;
    let bitsPerSample: number = 0;
    let dataStart: number = -1;
    let dataLength: number = 0;
    while (offset + 8 <= total) {
      const chunkId: string = String.fromCharCode(bytes[offset], bytes[offset + 1],
        bytes[offset + 2], bytes[offset + 3]);
      const chunkSize: number = view.getUint32(offset + 4, true);
      if (chunkId === 'fmt ' && offset + 24 <= total) {
        audioFormat = view.getUint16(offset + 8, true);
        channels = view.getUint16(offset + 10, true);
        sampleRate = view.getUint32(offset + 12, true);
        bitsPerSample = view.getUint16(offset + 22, true);
      } else if (chunkId === 'data') {
        dataStart = offset + 8;
        dataLength = Math.min(chunkSize, total - dataStart);
      }
      if (chunkSize < 0 || chunkSize > total) {
        break;
      }
      offset += 8 + chunkSize + (chunkSize % 2);
    }
    if (audioFormat !== 1 || bitsPerSample !== 16 || channels < 1 || channels > 2
      || sampleRate < 8000 || sampleRate > 48000 || dataStart < 0 || dataLength <= 0) {
      throw new Error('仅支持 PCM s16le 单/双声道 wav');
    }
    const start: number = bytes.byteOffset + dataStart;
    const pcm: ArrayBuffer = bytes.buffer.slice(start, start + dataLength);
    return new FqHttpTtsAudio(sampleRate, channels, pcm);
  }

  /** 占位符替换（encode=true 时 speakText 用 percent-encode，URL 用）。 */
  private static applyPlaceholders(template: string, text: string, encode: boolean,
    rate: number): string {
    const speakText: string = encode ? encodeURIComponent(text) : text;
    const speakJsonRaw: string = FqHttpTts.jsonEscape(text);
    const speakJson: string = encode ? encodeURIComponent(speakJsonRaw) : speakJsonRaw;
    const speakUriTwice: string = encodeURIComponent(encodeURIComponent(text));
    const rateStr: string = String(Math.round(rate * 100) / 100);
    const percentStr: number = Math.round(rate * 100);
    return template
      .replace(new RegExp('\\{\\{speakTextJson\\}\\}', 'g'), speakJson)
      .replace(new RegExp('\\{\\{speakTextUriTwice\\}\\}', 'g'), speakUriTwice)
      .replace(new RegExp('\\{\\{speakText\\}\\}', 'g'), speakText)
      .replace(new RegExp('\\{\\{speedRate\\}\\}', 'g'), rateStr)
      .replace(new RegExp('\\{\\{speedPercent\\}\\}', 'g'), String(percentStr))
      .replace(new RegExp('\\{\\{speedScaled:(-?\\d+):(-?\\d+):(-?\\d+)\\}\\}', 'g'),
        (substring: string, minRaw: string, maxRaw: string, baseRaw: string): string => {
          const min: number = parseInt(minRaw, 10);
          const max: number = parseInt(maxRaw, 10);
          const base: number = parseInt(baseRaw, 10);
          if (max <= min) {
            return substring;
          }
          const value: number = Math.min(max, Math.max(min, Math.round(base * rate)));
          return String(value);
        });
  }

  /** JSON 字符串转义（{{speakTextJson}} 用：引号 / 反斜杠 / 控制字符）。 */
  private static jsonEscape(text: string): string {
    let out: string = '';
    for (let i = 0; i < text.length; i++) {
      const ch: string = text.charAt(i);
      const code: number = text.charCodeAt(i);
      if (ch === '"') {
        out += '\\"';
      } else if (ch === '\\') {
        out += '\\\\';
      } else if (code === 0x0A) {
        out += '\\n';
      } else if (code === 0x0D) {
        out += '\\r';
      } else if (code === 0x09) {
        out += '\\t';
      } else if (code < 0x20) {
        out += '\\u' + code.toString(16).padStart(4, '0');
      } else {
        out += ch;
      }
    }
    return out;
  }

  /** 引擎级占位符替换（{{style}} → 指定风格覆盖或当前语气；无声明替换为空串）。 */
  private static applyEngineValues(engine: FqHttpTtsEngine, template: string,
    styleOverride: string = ''): string {
    if (template.indexOf('{{style}}') < 0) {
      return template;
    }
    const style: string = styleOverride.length > 0 ? styleOverride : engine.styleValue;
    return template.replace(new RegExp('\\{\\{style\\}\\}', 'g'), style);
  }

  private static buildHeader(engine: FqHttpTtsEngine): Record<string, string> {
    const header: Record<string, string> = {};
    const keys: string[] = Object.keys(engine.headers);
    for (const key of keys) {
      header[key] = FqHttpTts.applyEngineValues(engine, engine.headers[key]);
    }
    if (engine.tokenHeader.length > 0 && engine.tokenValue.trim().length > 0) {
      header[engine.tokenHeader] = engine.tokenValue.trim();
    }
    if (engine.method === 'POST' && engine.contentType.length > 0) {
      header['Content-Type'] = engine.contentType;
    }
    return header;
  }

  static safeDestroy(client: http.HttpRequest): void {
    try {
      client.destroy();
    } catch (error) {
      // 重复 destroy 等异常忽略
    }
  }
}
