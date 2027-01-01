/**
 * 听书会话（对齐 fqapp AudioPlaybackController + AudioPlaybackScope 语义）。
 *
 * 应用级持久单例：页面 pop 不停播；close 仅由 AVSession stop 命令 /
 * EntryAbility onDestroy 触发。负责：
 * - 章节装载（generation 取消、NO_THIS_TONE 兜底、历史恢复、播完态恢复）；
 * - 音色切换（智能朗读 toneId 重载 / 真人讲书跨书 switchBookVersion）；
 * - 离线朗读（系统 CoreSpeechKit textToSpeech / httpTTS 在线引擎共用同一
 *   自渲染管线：正文句读切分串行合成，playType 0 仅合成 + onData PCM 由
 *   本应用 AudioRenderer 自渲染；http 引擎按 maxChars 切分请求解码 PCM，
 *   渲染器格式跟随解码结果。音频归属本应用（实况窗胶囊跟随 AVSession），
 *   与在线听书共享章节进度 / AVSession / 长时任务 / 睡眠定时，随时互切）；
 * - 历史持久化（5s 周期 + 暂停/切章/关闭即时写）；
 * - 睡眠定时（分钟档 + 播完本章）；
 * - AVSession 同步（胶囊/播控中心，1s 节流）与播控命令；
 * - 后台长时任务（首次播放申请，暂停保持，close 释放）。
 */

import avSession from '@ohos.multimedia.avsession';
import audio from '@ohos.multimedia.audio';
import image from '@ohos.multimedia.image';
import http from '@ohos.net.http';
import { common } from '@kit.AbilityKit';
import { promptAction } from '@kit.ArkUI';
import { BusinessError, Callback, ErrorCallback } from '@kit.BasicServicesKit';
import { textToSpeech } from '@kit.CoreSpeechKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { FqAudioEngine } from './FqAudioEngine';
import { FqMediaBgTask } from './FqMediaBgTask';
import { FqAudioHistory, FqListenRecord } from './FqAudioHistory';
import { FqReadStatsStore } from './FqReadStatsStore';
import {
  FqAppSettingsStore,
  FQ_SLEEP_MODE_OFF,
  FQ_SLEEP_MODE_SESSION,
  FQ_SLEEP_MODE_GLOBAL,
  FQ_SLEEP_TYPE_NONE,
  FQ_SLEEP_TYPE_MINUTES,
  FQ_SLEEP_TYPE_CHAPTER_END,
  FQ_SLEEP_TYPE_CHAPTERS,
} from './FqAppSettingsStore';
import { FqBackend, fqErrorMessage } from './FqBackend';
import { FqAudioCacheStore } from './FqAudioCacheStore';
import { FqChapterCacheStore } from './FqChapterCacheStore';
import { FqReplaceRules } from './FqReplaceRules';
import { FqLocalBookStore } from './FqLocalBookStore';
import { FqAvArbiter } from './FqAvArbiter';
import { FqChapter } from '../model/FqModels';
import { FqNormalizedChapter } from '../reader/ReaderTypes';
import {
  FqAudioSource,
  FqAudioTone,
  FqAudioToneSet,
  FqAudioVoice,
  fqDefaultVoices,
  FqRelatedWork,
  FqSubtitleCue,
  FqSubtitleTrack,
  fqEmptySubtitleTrack,
  fqEmptyToneSet,
} from '../model/FqAudioModels';
import { fqMergeToneVoices, fqUniqueTones } from './FqAudioParser';
import { FqShuqiToc, fqIsShuqiBookId, fqShuqiRawBookId } from '../model/FqShuqiModels';
import { FqQimaoToc, fqIsQimaoBookId, fqQimaoRawBookId } from '../model/FqQimaoModels';
import { FqHttpTts, FqHttpTtsAudio, FqHttpTtsEngine, FqHttpTtsTask,
  FqTtsTransientError,
  FQ_TTS_SYSTEM_ENGINE_ID } from './FqHttpTts';
import { FqVoiceAnnotCache } from './FqVoiceAnnotCache';
import { FqVoiceRuleStore } from './FqVoiceAiRules';
import { FqVoiceCast, FqVoiceCastStore, FqVoiceAiConfig, FqVoiceAnnotator,
  FqVoiceLlmAttributor, FqVoiceRole, FqSpeakerRun, FQ_VOICE_POOL_PREFIX } from './FqVoiceCast';
import { FqLlmModel, FQ_LLM_MODEL_QWEN3_4B } from './FqLlmModel';
import { FqTtsEngineStore } from './FqTtsEngineStore';

const TAG: string = 'FqAudioSession';

/** 离线朗读单次合成片段上限（字符，句读边界切分；官方接口单次上限 10000）。 */
const FQ_TTS_PIECE_MAX: number = 280;

/** 预合成 lookahead 预算（秒）：维持约 90 秒未播音频（约 2~3 段），
 *  播放消耗中持续预合成补齐、播过的即时释放；余量远大于单段合成耗时，
 *  网络慢/重试/倍速下段落间不再停顿。 */
const FQ_TTS_LOOKAHEAD_SECONDS: number = 90;

/** 预合成 lookahead 上限（字节回退值；16kHz/16bit/单声道 32KB/s）。 */
const FQ_TTS_LOOKAHEAD_BYTES: number = 32000 * FQ_TTS_LOOKAHEAD_SECONDS;

/** http 引擎片段合成失败的会话内退避重试间隔（ms，逐次拉长）：rust 侧
 *  已有 3 次快速重试兜瞬态抖动，这里再兜持续数秒的网络波动（WiFi 漫游、
 *  短暂断网等）——失败片段按间隔原位重读，期间已缓冲音频继续播放，
 *  全部重试耗尽才报错终止朗读。 */
const FQ_TTS_PIECE_RETRY_DELAYS_MS: number[] = [3000, 8000, 15000];

/** 情绪 → 引擎风格匹配词（style.value/label 含任一关键词即视为支持该情绪）。 */
function fqEmotionStyleKeys(emotion: string): string[] {
  if (emotion === 'angry') {
    return ['angry', '愤怒', '生气'];
  }
  if (emotion === 'sad') {
    return ['sad', 'sorrow', 'sadness', '悲伤', '难过', '伤心'];
  }
  if (emotion === 'happy') {
    return ['cheerful', 'happy', 'joy', 'excited', '开心', '高兴', '愉快', '友好'];
  }
  if (emotion === 'surprised') {
    return ['surprised', 'surprise', '惊讶', '吃惊', 'excited'];
  }
  if (emotion === 'fear') {
    return ['fear', 'fearful', 'terrified', 'scared', '恐惧', '害怕'];
  }
  if (emotion === 'whisper') {
    return ['whisper', 'whispering', '低语', '轻声'];
  }
  return [];
}

/** 引擎是否声明了该情绪的可用风格值（无匹配返回 ''）。 */
function fqStyleValueForEmotion(engine: FqHttpTtsEngine, emotion: string): string {
  const keys: string[] = fqEmotionStyleKeys(emotion);
  if (keys.length === 0) {
    return '';
  }
  for (const style of engine.styles) {
    const hay: string = `${style.value} ${style.label}`.toLowerCase();
    for (const key of keys) {
      if (hay.indexOf(key) >= 0) {
        return style.value;
      }
    }
  }
  return '';
}

/** onData 乱序到达的合成音频块（sequence 排序缓冲）。 */
class FqTtsAudioChunk {
  readonly seq: number;
  readonly data: ArrayBuffer;

  constructor(seq: number, data: ArrayBuffer) {
    this.seq = seq;
    this.data = data;
  }
}

/** 离线朗读可选音色。 */
export class FqTtsVoice {
  /** textToSpeech person 音色 id。 */
  readonly person: number;
  readonly name: string;
  readonly description: string;
  /** 是否已安装（未安装音色选中后创建引擎失败会回退）。 */
  readonly installed: boolean;

  constructor(person: number, name: string, description: string, installed: boolean) {
    this.person = person;
    this.name = name;
    this.description = description;
    this.installed = installed;
  }
}

/** 章节装载参数。 */
export class FqChapterOpenOptions {
  readonly toneId: string;
  /** 恢复位置（秒）。 */
  readonly positionSec: number;
  readonly autoplay: boolean;
  /** 恢复播完态（seek 至末尾、不自动播）。 */
  readonly completed: boolean;
  /** 离线朗读显式定位章节：不从旧朗读进度续读（从章首/原文 cue 起播）。 */
  readonly restartTts: boolean;

  constructor(toneId: string, positionSec: number, autoplay: boolean, completed: boolean,
    restartTts: boolean = false) {
    this.toneId = toneId;
    this.positionSec = positionSec;
    this.autoplay = autoplay;
    this.completed = completed;
    this.restartTts = restartTts;
  }
}

@ObservedV2
export class FqAudioSession {
  // ---- 基本标识 ----
  @Trace bookId: string = '';
  @Trace title: string = '';
  @Trace cover: string = '';
  /** 书籍简介（详情页带入；角色识别用于提取主角）。 */
  @Trace bookIntro: string = '';
  /** 目录 tab（'听书' / '小说'）。 */
  tab: string = '听书';

  // ---- 章节与装饰 ----
  @Trace chapters: FqChapter[] = [];
  @Trace index: number = 0;
  @Trace toneSet: FqAudioToneSet = fqEmptyToneSet();
  /** detail CSV voices（与 /tones 音色名合并后；智能朗读回退源）。 */
  @Trace voices: FqAudioVoice[] = fqDefaultVoices();
  @Trace relatedWorks: FqRelatedWork[] = [];
  @Trace subtitleTrack: FqSubtitleTrack = fqEmptySubtitleTrack();
  @Trace excerpt: string = '';
  private itemId: string = '';
  private rawVoices: FqAudioVoice[] = fqDefaultVoices();
  private voicesPromise: Promise<FqAudioVoice[]> | null = null;

  // ---- 播放状态 ----
  @Trace hasSession: boolean = false;
  @Trace loading: boolean = false;
  @Trace switchingVersion: boolean = false;
  @Trace wantPlay: boolean = false;
  @Trace completed: boolean = false;
  @Trace autoAdvance: boolean = true;
  @Trace errorMessage: string = '';
  @Trace positionSec: number = 0;
  @Trace durationSec: number = 0;
  /** 当前章播放进度比（0~1）：离线朗读取字符进度 ttsProgress，在线听书取 positionSec/durationSec；
   *  供播控球 / 阅读页底部胶囊的环形进度统一取用（离线朗读 positionSec 不推进，须走 ttsProgress）。 */
  @Computed
  get progressFraction(): number {
    if (this.ttsMode) {
      return this.completed ? 1 : this.ttsProgress;
    }
    if (this.durationSec > 0) {
      let position: number = this.positionSec;
      if (position < 0) {
        position = 0;
      }
      if (position > this.durationSec) {
        position = this.durationSec;
      }
      return position / this.durationSec;
    }
    return 0;
  }
  @Trace rate: number = 1;
  @Trace toneId: string = '0';
  /** 用户所选音色（与实际播放 toneId 分离：某章音源回退只改实际播放，不丢用户选择；切章仍按本值取源）。 */
  requestedToneId: string = '0';

  // ---- 睡眠定时 ----
  private sleepDeadline: number = 0;
  @Trace sleepRemainingSec: number = -1;

  @Trace sleepAtChapterEnd: boolean = false;

  /** 定时关闭所选分钟档（0 = 未选分钟档）。 */
  @Trace sleepMinutesChoice: number = 0;

  /** 定时关闭剩余章节数（播完自定义章节；0 = 未启用）。 */
  @Trace sleepChapterRemaining: number = 0;

  /** 自定义播放章节设定值（全局生效持久化的是这个设定值，下次会话重新按此起算）。 */
  private sleepChapterChoice: number = 0;

  /** 定时关闭生效方式（0 关闭 / 1 此次生效 / 2 全局生效）。 */
  @Trace sleepMode: number = FQ_SLEEP_MODE_OFF;

  // ---- 离线朗读（CoreSpeechKit textToSpeech）----
  /** 离线朗读模式（与在线听书互斥，共享章节/历史/AVSession/长时任务，随时互切）。 */
  @Trace ttsMode: boolean = false;
  /** 朗读引擎 id（'system' 系统朗读 | httpTTS 引擎 id；全局持久化设置）。 */
  @Trace ttsEngineId: string = FQ_TTS_SYSTEM_ENGINE_ID;
  /** 当前章朗读进度（0~1，字符偏移比）。 */
  @Trace ttsProgress: number = 0;
  /** 当前朗读片段原文（阅读页边听边读段落高亮用）。 */
  @Trace ttsCueText: string = '';
  /** 当前音色（textToSpeech person）。 */
  @Trace ttsVoicePerson: number = 0;
  /** 可选音色（listVoices 动态加载，失败回退静态表）。 */
  @Trace ttsVoices: FqTtsVoice[] = FqAudioSession.fallbackTtsVoices();
  /** 音色列表来自系统 listVoices（false = 静态回退表，音色下载不可用）。 */
  @Trace ttsVoicesFromSystem: boolean = false;
  /** 正在下载的音色 person（-1 无）。 */
  @Trace ttsVoiceDownloading: number = -1;
  /** 音色下载进度百分比（-1 未知/待开始）。 */
  @Trace ttsVoiceDownloadPercent: number = -1;
  private ttsEngine: textToSpeech.TextToSpeechEngine | null = null;
  private ttsEnginePerson: number = -1;
  private ttsVoicesLoaded: boolean = false;
  /** listVoices 原始结果（downloadVoice 参数源：language/person/style）。 */
  private ttsVoiceInfos: textToSpeech.VoiceInfo[] = [];
  /** listVoices / downloadVoice requestId 序号（与时间戳拼接成跨重启唯一 id）。 */
  private ttsVoicesQuerySerial: number = 0;
  private ttsVoiceDownloadSerial: number = 0;
  private ttsText: string = '';
  private ttsOffset: number = 0;
  private ttsPieceStart: number = 0;
  private ttsPieceEnd: number = 0;
  private ttsSerial: number = 0;
  /** 待重启朗读的字符偏移（stop→onStop 后续读；-1 无待重启）。 */
  private ttsRestartOffset: number = -1;
  private ttsRestartTimer: number = -1;
  /** 章节装载中暂存的定位 cue（正文就绪后按原文定位）。 */
  private ttsPendingCue: string = '';
  /** 切回在线时按比例续播的字符比（-1 无；新章时长就绪后换算秒级位置）。 */
  private pendingOnlineFraction: number = -1;
  /** 朗读估算总时长（秒；AVSession 实况窗/播控展示用，不影响实际朗读）。 */
  private ttsEstimatedDurationSec: number = 0;
  // ---- 自渲染管线（playType 0 + onData PCM → 本应用 AudioRenderer）----
  private ttsRenderer: audio.AudioRenderer | null = null;
  /** 待写入渲染器的 PCM 队列。 */
  private ttsQueue: ArrayBuffer[] = [];
  /** 写泵占用标记（按渲染器实例防并发泵）。 */
  private ttsPumpingFor: audio.AudioRenderer | null = null;
  /** 渲染器是否已 start：惰性启动，首块 PCM 写入前不启动，避免空转循环脏缓冲出电流音。 */
  private ttsRendererStarted: boolean = false;
  /** 时间戳接口异常一次性标记（flush 时重置，每个渲染器生命周期各记一次）。 */
  private ttsTimestampErrLogged: boolean = false;
  /** 合成中片段已收 PCM 字节。 */
  private ttsPieceBytes: number = 0;
  /** 已完成片段累计 PCM 字节。 */
  private ttsTotalSynthBytes: number = 0;
  /** 已完成片段的字符区间与累计字节边界（播放位置→片段映射）。 */
  private ttsPieceStarts: number[] = [];
  private ttsPieceEnds: number[] = [];
  private ttsPieceBytesAtEnd: number[] = [];
  /** 预合成游标（下一片段起始字符偏移，先于播放推进）。 */
  private ttsSynthOffset: number = 0;
  private ttsSynthInFlight: boolean = false;
  private ttsSynthDone: boolean = false;
  private ttsExpectedSeq: number = 0;
  private ttsPendingChunks: FqTtsAudioChunk[] = [];
  /** 章尾停滞检测：上一 tick 已播字节数 / 连续停滞 tick 数。 */
  private ttsPlayedAtLastTick: number = 0;
  private ttsEndStallTicks: number = 0;
  /** http 引擎在途合成任务（flush/切引擎时取消，作废在途 http 请求）。 */
  private ttsHttpTask: FqHttpTtsTask | null = null;
  /** http 片段失败会话内退避重试：已重试次数 / 下次重试时间戳（0=无待重试）。 */
  private ttsPieceRetryCount: number = 0;
  /** 当前片段已做过「角色引擎失败 → 回退旁白引擎」（防死循环）。 */
  private ttsPieceFallbackUsed: boolean = false;
  /** 本次方案会话是否已提示过引擎回退（toast 只提示一次）。 */
  private ttsCastFallbackNotified: boolean = false;
  private ttsPieceRetryAt: number = 0;
  // ---- 分角色朗读（FqVoiceCast）----
  /** 当前激活的分角色方案（null = 未开启/方案已删/旁白引擎不可用；进朗读模式与切章时解析）。 */
  private ttsCast: FqVoiceCast | null = null;
  /** 当前章说话人区间（cast 激活时非空，覆盖全文；片段切分按区间收上界、按区间路由引擎）。 */
  private ttsCastRuns: FqSpeakerRun[] = [];
  /** AI 说话人识别运行态（''=空闲 / 'llm'=端侧 / 'cloud'=在线；听书页封面角标用）。 */
  @Trace ttsAiRunning: string = '';
  /** AI 识别在途任务计数（归零清运行态）。 */
  private ttsAiRunningCount: number = 0;
  /** 在途片段使用的 http 引擎 id（退避重试原引擎重发用）。 */
  private ttsPieceEngineId: string = '';
  /** 说话人标注结果缓存（bookId:itemId:正文长度 → 区间表；容量 12 章，最旧先清）。 */
  private ttsAnnotateCache: Map<string, FqSpeakerRun[]> = new Map<string, FqSpeakerRun[]>();
  /** 下一章预识别在途键（防重复触发）。 */
  private ttsPrefetchKeys: Set<string> = new Set<string>();
  /** 冻结式打断暂停标记：临时失焦打断时保留渲染器冻结（RESUME 打断事件
   *  只会投递给收到 PAUSE 的同一渲染器实例，释放即失去自动续播能力），
   *  焦点恢复时作废冻结管线、从当前朗读位置重建续播；flushTtsAudio 统一清除。 */
  private ttsFrozenByInterrupt: boolean = false;
  /** 外部音源提供者（书源听书：按章节取音频直链）。非空即外部模式：
   *  跳过后端目录/音色/字幕等在线装饰，取源直接问自定义提供者。 */
  private externalProvider: ((itemId: string) => Promise<FqAudioSource>) | null = null;
  /** 离线朗读正文提供者（书源小说：按章节取正文，走系统 TTS / httpTTS / 分角色朗读）。
   *  非空即「书源小说朗读」模式：强制 ttsMode，章正文由提供者拉取。 */
  private ttsTextProvider: ((chapter: FqChapter) => Promise<string>) | null = null;
  /** 自渲染渲染器格式（framePos→字节换算；渲染器释放后归零待重建）。 */
  private ttsRendererRate: number = 0;
  private ttsRendererChannels: number = 1;
  // ---- 内部 ----
  private context: common.UIAbilityContext | null = null;
  private readonly engine: FqAudioEngine = new FqAudioEngine();
  private generation: number = 0;
  /** 装饰专用代际：openChapter 不递增，避免装饰回调被章节装载判过期。 */
  private decorationsGeneration: number = 0;
  private tonesPromise: Promise<FqAudioToneSet> | null = null;
  private tickTimer: number = -1;
  private lastAvSyncAt: number = 0;
  private lastHistorySaveAt: number = 0;
  /** 预览模式（分享链接「保持我的进度」进入听书）：true 期间 persistHistory 全跳过；
   *  open() 复位 false，听书页在 open().then 开头按需置位。 */
  public noPersist: boolean = false;
  /** 今日已读统计：播放中 tick 计数，满 10 次（5s）累计一次。 */
  private statPlayingTicks: number = 0;
  private avSessionValue: avSession.AVSession | null = null;
  /** 会话创建进行中（防同标签并发 create：服务侧报 session is existed 且引用被置空泄漏）。 */
  private avCreating: boolean = false;
  /** 会话代际（close/teardown 后作废在途创建）。 */
  private avEpoch: number = 0;
  private bgStarted: boolean = false;
  /** AVSession 后台播放模式最近一次已应用值（undefined=未应用，会话新建后重设）。 */
  private bgPlayModeApplied: boolean | undefined = undefined;
  private coverPixel: image.PixelMap | null = null;
  private coverPixelUrl: string = '';

  constructor() {
    this.engine.onEndReached = (): void => {
      this.handleChapterEnd();
    };
    this.engine.onError = (message: string): void => {
      this.errorMessage = message.length > 0 ? message : '播放失败，请稍后重试';
      this.wantPlay = false;
      this.syncAvPlaybackState(true);
    };
    this.engine.onPausedByInterrupt = (): void => {
      this.wantPlay = false;
      this.persistHistory();
      this.syncAvPlaybackState(true);
    };
    this.engine.onResumedByInterrupt = (): void => {
      if (this.completed) {
        return;
      }
      this.wantPlay = true;
      this.syncAvPlaybackState(true);
    };
  }

  // ---------------------------------------------------------------------------
  // 生命周期
  // ---------------------------------------------------------------------------

  public init(context: common.UIAbilityContext): void {
    this.context = context;
    FqAudioHistory.init(context);
    FqChapterCacheStore.init(context);
    FqLocalBookStore.init(context);
    // 进程级 AVSession 槽位仲裁：注册听书让路（视频显式接管时 close）与活跃探针
    const self: FqAudioSession = this;
    FqAvArbiter.registerListen(
      (): void => self.close(),
      (): boolean => self.hasSession);
  }

  /** 当前章节（无目录时 null）。 */
  get chapter(): FqChapter | null {
    const chapter: FqChapter | undefined = this.chapters[this.index];
    return chapter !== undefined ? chapter : null;
  }

  get isPlaying(): boolean {
    return this.wantPlay && !this.completed && !this.loading && this.errorMessage.length === 0;
  }

  get hasFixedTone(): boolean {
    return this.toneSet.hasFixedTone;
  }

  get hasNextChapter(): boolean {
    return this.index + 1 < this.chapters.length;
  }

  get sleepActive(): boolean {
    return this.sleepDeadline > 0 || this.sleepAtChapterEnd || this.sleepChapterRemaining > 0;
  }

  /** 设置/清除外部音源提供者（书源听书进入前置位；非空即外部模式）。 */
  public setExternalSourceProvider(provider: ((itemId: string) => Promise<FqAudioSource>) | null): void {
    this.externalProvider = provider;
  }

  /** 设置/清除离线朗读正文提供者（书源小说进入前置位；非空即书源朗读模式）。 */
  public setTtsTextProvider(provider: ((chapter: FqChapter) => Promise<string>) | null): void {
    this.ttsTextProvider = provider;
  }

  /** 书源小说朗读模式（无在线音源，只能离线朗读/TTS）。 */
  get legadoTextMode(): boolean {
    return this.ttsTextProvider !== null;
  }

  /** 外部音源模式（书源听书）。 */
  get externalMode(): boolean {
    return this.externalProvider !== null;
  }

  /**
   * 打开一本书（页面进入时调用）。同书重进不清状态（续播）。
   * ttsStartIndex：离线朗读显式定位章（阅读页/目录带入）；>=0 时不在 open 内预装历史章，
   * 交给调用方紧接着的 openChapter(restartTts) 一次装载，避免「先装旧章再换章」的重复耗时。
   */
  public async open(bookId: string, tab: string, title: string, cover: string,
    presetChapters?: FqChapter[], ttsStartIndex: number = -1): Promise<void> {
    // 复位预览模式（上次分享预览不应影响本次正常进入；听书页按需在 .then 重新置位）
    this.noPersist = false;
    // 同书重进续播：但预载目录与会话内目录不一致（书源换源后书架 id 撞车/目录被替换）时
    // 不能续播——旧会话章节配新正文提供者，朗读会卡在旧进度并报「上下文缺失」，须重建会话
    if (this.hasSession && this.bookId === bookId && !this.fqPresetChaptersDiffer(presetChapters)) {
      hilog.info(0x0001, TAG, `open reuse bookId=${bookId} ttsMode=${this.ttsMode}`);
      return;
    }
    hilog.info(0x0001, TAG,
      `open bookId=${bookId} prev=${this.bookId} hasSession=${this.hasSession} preset=${presetChapters !== undefined ? presetChapters.length : -1} ttsProvider=${this.ttsTextProvider !== null} external=${this.externalProvider !== null}`);
    // 外部音源模式（书源听书）：无后端目录/音色/字幕，目录由详情页预载、取源走提供者
    const isExternal: boolean = this.externalProvider !== null;
    // 书源小说朗读模式：无在线音源，强制离线朗读（正文由提供者拉取）
    const isLegadoText: boolean = this.ttsTextProvider !== null;
    // 进程级单会话仲裁：叠栈在视频/听视频页之上打开听书时，底层视频页不释放会话
    // 会永久占住进程唯一 AVSession 槽位（create 永远报 session is existed）。
    // 先让路全部视频类持有者（暂停 + 释放会话/长时任务），再建听书会话。
    FqAvArbiter.yieldAllVideoExcept(null);
    this.generation += 1;
    const gen: number = this.generation;
    // 本地导入书：无在线音源/装饰数据，强制走离线朗读（TTS 正文按导入偏移切片）
    const isLocalBook: boolean = FqLocalBookStore.isLocalBookId(bookId);
    // 书旗只读来源：无在线音源/装饰数据，强制走离线朗读（正文 shuqiChapterText + 章节缓存回退）
    const isShuqiBook: boolean = fqIsShuqiBookId(bookId);
    // 七猫只读来源：无在线音源/装饰数据，强制走离线朗读（正文 qimaoChapterText + 章节缓存回退）
    const isQimaoBook: boolean = fqIsQimaoBookId(bookId);
    this.hasSession = true;
    this.bookId = bookId;
    this.tab = tab;
    this.title = title;
    this.cover = cover;
    this.chapters = [];
    this.toneSet = fqEmptyToneSet();
    this.voices = fqDefaultVoices();
    this.rawVoices = fqDefaultVoices();
    this.voicesPromise = null;
    this.relatedWorks = [];
    this.subtitleTrack = fqEmptySubtitleTrack();
    this.excerpt = '';
    this.index = 0;
    this.itemId = '';
    this.toneId = '0';
    this.requestedToneId = '0';
    this.positionSec = 0;
    this.durationSec = 0;
    this.completed = false;
    this.loading = true;
    this.switchingVersion = false;
    this.errorMessage = '';
    this.wantPlay = false;
    this.rate = 1;
    this.resetSleepState();
    this.restoreGlobalSleep();
    this.ttsMode = false;
    this.ttsProgress = 0;
    this.ttsCueText = '';
    this.ttsEngineId = FqAppSettingsStore.getTtsEngineId();
    this.ttsVoicePerson = FqAppSettingsStore.getTtsPerson();
    this.ttsText = '';
    this.ttsOffset = 0;
    this.ttsSerial += 1;
    this.ttsRestartOffset = -1;
    this.ttsPendingCue = '';
    this.pendingOnlineFraction = -1;
    this.ttsEstimatedDurationSec = 0;
    this.cancelTtsRestartTimer();
    this.flushTtsAudio();
    this.startTick();
    try {
      let chapters: FqChapter[] = [];
      if (presetChapters !== undefined && presetChapters.length > 0) {
        chapters = presetChapters.slice();
      } else if (isExternal) {
        throw new Error('书源听书目录缺失，请从详情页重新进入');
      } else if (isLegadoText) {
        throw new Error('书源小说目录缺失，请从详情页重新进入');
      } else if (isShuqiBook) {
        // 书旗分享/流转目标端直达：无预载目录时拉书旗目录兜底
        const toc: FqShuqiToc = await FqBackend.get().shuqiToc(fqShuqiRawBookId(bookId));
        chapters = toc.toReaderChapters();
      } else if (isQimaoBook) {
        // 七猫分享/流转目标端直达：无预载目录时拉七猫目录兜底
        const toc: FqQimaoToc = await FqBackend.get().qimaoToc(fqQimaoRawBookId(bookId));
        chapters = toc.toReaderChapters();
      } else {
        chapters = await FqBackend.get().directoryChapters(bookId, tab);
      }
      if (gen !== this.generation) {
        return;
      }
      if (chapters.length === 0) {
        throw new Error('暂无章节');
      }
      this.chapters = chapters;
    } catch (error) {
      if (gen !== this.generation) {
        return;
      }
      this.loading = false;
      this.errorMessage = fqErrorMessage(error);
      return;
    }
    // 历史恢复
    let openIndex: number = 0;
    let positionSec: number = 0;
    let toneId: string = '0';
    let completed: boolean = false;
    let autoplay: boolean = true;
    const record: FqListenRecord | null = FqAudioHistory.get(bookId);
    if (record !== null) {
      if (record.chapterIndex >= 0 && record.chapterIndex < this.chapters.length) {
        openIndex = record.chapterIndex;
      }
      positionSec = record.positionSec;
      toneId = record.toneId.length > 0 ? record.toneId : '0';
      completed = record.completed;
      if (record.mode === 'tts' && !isExternal) {
        // 离线朗读续读：恢复全局语速，位置从章首（秒级位置无法换算）
        this.ttsMode = true;
      this.rate = FqAppSettingsStore.getTtsRate();
      this.refreshTtsVoices(false);
      } else if (record.rate > 0) {
        this.rate = record.rate;
      }
      autoplay = !completed;
    }
    if (isExternal) {
      // 书源听书：在线音源模式，跳过音色/相关作品等在线装饰，只装封面
      this.ttsMode = false;
      this.loadCoverPixel(this.nextDecorationsGeneration());
    } else if (isLegadoText) {
      // 书源小说：无在线音源，强制离线朗读（系统 TTS / httpTTS / 分角色朗读），只装封面
      this.ttsMode = true;
      this.ttsVoicePerson = FqAppSettingsStore.getTtsPerson();
      this.rate = FqAppSettingsStore.getTtsRate();
      this.refreshTtsVoices(false);
      this.loadCoverPixel(this.nextDecorationsGeneration());
    } else if (isLocalBook || isShuqiBook || isQimaoBook) {
      // 本地书/书旗/七猫：跳过在线装饰（音色/相关作品），只装封面像素；强制离线朗读续读
      this.ttsMode = true;
      this.ttsVoicePerson = FqAppSettingsStore.getTtsPerson();
      this.rate = FqAppSettingsStore.getTtsRate();
      this.refreshTtsVoices(false);
      this.loadCoverPixel(this.nextDecorationsGeneration());
    } else {
      this.loadDecorations(this.nextDecorationsGeneration());
    }
    if (this.ttsMode) {
      if (ttsStartIndex >= 0 && ttsStartIndex < this.chapters.length) {
        // 显式定位章：只登记目标章，正文由调用方随即的 openChapter 装一次
        this.index = ttsStartIndex;
        this.itemId = this.chapters[ttsStartIndex].itemId;
        this.loading = true;
        hilog.info(0x0001, TAG, `open tts defer index=${ttsStartIndex} bookId=${bookId}`);
        return;
      }
      await this.openTtsChapter(openIndex, autoplay, completed ? 1 : 0, '');
      return;
    }
    await this.openChapter(openIndex, new FqChapterOpenOptions(toneId, positionSec, autoplay, completed));
  }

  /** 预载目录是否与会话内目录不同（空预载视为不校验，续播入口不带目录）。 */
  private fqPresetChaptersDiffer(preset: FqChapter[] | undefined): boolean {
    if (preset === undefined || preset.length === 0) {
      return false;
    }
    if (preset.length !== this.chapters.length) {
      return true;
    }
    const firstOld: FqChapter = this.chapters[0];
    const lastOld: FqChapter = this.chapters[this.chapters.length - 1];
    return firstOld.itemId !== preset[0].itemId
      || lastOld.itemId !== preset[preset.length - 1].itemId;
  }

  /** 装饰代际：open/close/switchBookVersion 递增，openChapter 不递增。 */
  private nextDecorationsGeneration(): number {
    this.decorationsGeneration += 1;
    return this.decorationsGeneration;
  }

  /** 释放会话（AVSession stop / Ability destroy）。 */
  public close(): void {
    if (!this.hasSession) {
      return;
    }
    this.generation += 1;
    this.decorationsGeneration += 1;
    this.persistHistory();
    this.hasSession = false;
    this.wantPlay = false;
    this.completed = false;
    this.loading = false;
    this.switchingVersion = false;
    this.errorMessage = '';
    this.resetSleepState();
    this.tonesPromise = null;
    this.voicesPromise = null;
    // 书源听书外部音源/书源小说正文提供者随会话关闭清除（下次进入由听书页重新置位）
    this.externalProvider = null;
    this.ttsTextProvider = null;
    this.ttsMode = false;
    this.ttsProgress = 0;
    this.ttsCueText = '';
    this.ttsEngineId = FqAppSettingsStore.getTtsEngineId();
    this.ttsVoicePerson = FqAppSettingsStore.getTtsPerson();
    this.ttsText = '';
    this.ttsOffset = 0;
    this.ttsSerial += 1;
    this.ttsRestartOffset = -1;
    this.ttsPendingCue = '';
    this.pendingOnlineFraction = -1;
    this.ttsEstimatedDurationSec = 0;
    this.cancelTtsRestartTimer();
    this.flushTtsAudio();
    this.shutdownTtsEngine();
    if (this.tickTimer >= 0) {
      clearInterval(this.tickTimer);
      this.tickTimer = -1;
    }
    this.engine.release().catch((): void => {
    });
    this.stopBackgroundTask();
    this.teardownAvSession();
  }

  // ---------------------------------------------------------------------------
  // 播放控制
  // ---------------------------------------------------------------------------

  public play(): void {
    if (!this.hasSession) {
      return;
    }
    if (this.ttsFrozenByInterrupt) {
      // 冻结式打断暂停：走解冻重建续播（作废旧管线，复活旧渲染器会无声），
      // 不能直接走 startTtsPipeline——冻结队列/缓冲的旧 PCM 会与新合成片段重复播
      this.resumeTtsFromInterrupt();
      return;
    }
    this.ensureAvSession();
    this.startBackgroundTask();
    if (this.completed) {
      this.completed = false;
      if (this.ttsMode) {
        this.ttsOffset = 0;
        this.ttsProgress = 0;
      } else {
        this.positionSec = 0;
        this.engine.seek(0);
      }
    }
    if (this.loading) {
      // 章节装载中：openChart 完成后按 wantPlay 起播
      this.wantPlay = true;
      this.syncAvPlaybackState(true);
      return;
    }
    this.wantPlay = true;
    if (this.ttsMode) {
      this.playTts();
    } else {
      this.engine.play().catch((error: BusinessError): void => {
        this.wantPlay = false;
        this.errorMessage = fqErrorMessage(error);
      });
    }
    this.syncAvPlaybackState(true);
  }

  public pause(): void {
    if (!this.hasSession) {
      return;
    }
    this.wantPlay = false;
    if (this.ttsMode) {
      this.stopTtsSpeak();
    } else {
      this.engine.pause().catch((): void => {
      });
    }
    this.persistHistory();
    this.syncAvPlaybackState(true);
  }

  /** 主播放/暂停键：错误态点击 = 重试。 */
  public togglePlayPause(): void {
    if (this.errorMessage.length > 0 && !this.loading) {
      if (this.ttsMode) {
        // 朗读错误重试：保留当前朗读位置续读，不回章首
        this.openTtsChapter(this.index, true, this.ttsProgress, '');
      } else {
        this.openChapter(this.index,
          new FqChapterOpenOptions(this.requestedToneId, this.positionSec, true, false));
      }
      return;
    }
    if (this.wantPlay && !this.completed) {
      this.pause();
    } else {
      this.play();
    }
  }

  public seekTo(positionSec: number): void {
    if (!this.hasSession) {
      return;
    }
    if (this.ttsMode) {
      // 播控中心拖动：时间轴为估算时长，反算字符进度比后走 TTS 定位
      if (this.ttsEstimatedDurationSec > 0) {
        let fraction: number = positionSec / this.ttsEstimatedDurationSec;
        if (fraction < 0) {
          fraction = 0;
        }
        if (fraction > 1) {
          fraction = 1;
        }
        this.seekTts(fraction);
      }
      return;
    }
    let position: number = positionSec;
    if (position < 0) {
      position = 0;
    }
    if (this.durationSec > 0 && position > this.durationSec) {
      position = this.durationSec;
    }
    this.positionSec = position;
    if (this.completed && position < this.durationSec) {
      this.completed = false;
    }
    this.engine.seek(position);
    this.syncAvPlaybackState(true);
    this.persistHistory();
  }

  public next(): void {
    if (this.index + 1 < this.chapters.length) {
      this.openChapter(this.index + 1,
        new FqChapterOpenOptions(this.requestedToneId, 0, this.wantPlay && !this.completed, false));
    }
  }

  public previous(): void {
    if (this.index > 0) {
      this.openChapter(this.index - 1,
        new FqChapterOpenOptions(this.requestedToneId, 0, this.wantPlay && !this.completed, false));
    } else if (this.ttsMode) {
      this.seekTts(0);
    } else {
      this.seekTo(0);
    }
  }

  public setRate(rate: number): void {
    if (this.ttsMode) {
      this.setTtsRate(rate);
      return;
    }
    this.rate = rate;
    this.engine.setRate(rate);
    this.persistHistory();
    this.syncAvPlaybackState(true);
  }

  public setAutoAdvance(enabled: boolean): void {
    this.autoAdvance = enabled;
  }

  // ---------------------------------------------------------------------------
  // 音色 / 版本切换
  // ---------------------------------------------------------------------------

  /** 选智能朗读音色；固定录音书内选择时切到关联小说。 */
  public selectTone(tone: FqAudioTone): void {
    if (!this.hasSession || tone.id.length === 0 || tone.id === this.toneId) {
      return;
    }
    if (this.toneSet.hasFixedTone) {
      const related: FqRelatedWork | null = this.toneSet.relatedNovel;
      if (related !== null && related.id.length > 0 && related.id !== this.bookId) {
        this.switchBookVersion(related.id,
          related.title.length > 0 ? related.title : this.title,
          related.cover.length > 0 ? related.cover : this.cover, tone.id, '小说');
      }
      return;
    }
    this.openChapter(this.index,
      new FqChapterOpenOptions(tone.id, this.positionSec, this.wantPlay && !this.completed,
        this.completed));
  }

  /** 选真人讲书（跨书到有声书版本）。 */
  public selectNarrator(tone: FqAudioTone): void {
    if (!this.hasSession || tone.id.length === 0 || tone.id === this.bookId) {
      return;
    }
    this.switchBookVersion(tone.id, tone.title.length > 0 ? tone.title : this.title, this.cover,
      '0', '听书');
  }

  /** 切换书籍版本（真人讲书 ↔ 原小说）。 */
  public async switchBookVersion(targetId: string, title: string, cover: string,
    toneId: string, tab: string): Promise<void> {
    if (!this.hasSession || this.switchingVersion || targetId.length === 0
      || targetId === this.bookId) {
      return;
    }
    this.switchingVersion = true;
    const gen: number = ++this.generation;
    const wasPlaying: boolean = this.wantPlay && !this.completed;
    try {
      const chapters: FqChapter[] = await FqBackend.get().directoryChapters(targetId, tab);
      if (gen !== this.generation) {
        return;
      }
      if (chapters.length === 0) {
        throw new Error('所选声音版本暂无目录');
      }
      const start: number = this.narratorChapterIndex(chapters);
      this.persistHistory();
      this.bookId = targetId;
      this.title = title;
      this.cover = cover;
      this.tab = tab;
      this.chapters = chapters;
      this.index = start;
      this.positionSec = 0;
      this.durationSec = 0;
      this.toneId = toneId;
      this.requestedToneId = toneId;
      this.excerpt = '';
      this.subtitleTrack = fqEmptySubtitleTrack();
      this.toneSet = fqEmptyToneSet();
      this.voices = fqDefaultVoices();
      this.rawVoices = fqDefaultVoices();
      this.voicesPromise = null;
      this.relatedWorks = [];
      this.tonesPromise = null;
      this.loadDecorations(this.nextDecorationsGeneration());
      await this.openChapter(start, new FqChapterOpenOptions(toneId, 0, wasPlaying, false));
    } catch (error) {
      if (gen === this.generation) {
        this.errorMessage = fqErrorMessage(error);
      }
    } finally {
      this.switchingVersion = false;
    }
  }

  /** 章节装载（generation 取消 + NO_THIS_TONE 兜底 + 装饰后台加载）。 */
  public async openChapter(index: number, options: FqChapterOpenOptions): Promise<void> {
    if (!this.hasSession) {
      return;
    }
    if (index < 0 || index >= this.chapters.length) {
      return;
    }
    // 离线朗读模式：同章重开（错误重试/再进听书页）保留当前朗读位置续读；
    // 异章切换秒级位置不适用，从章首朗读
    if (this.ttsMode) {
      let startFraction: number = 0;
      if (!options.restartTts && index === this.index && !this.completed && this.ttsText.length > 0) {
        startFraction = this.ttsProgress;
      }
      await this.openTtsChapter(index, options.autoplay || this.wantPlay, startFraction, '');
      return;
    }
    const chapter: FqChapter = this.chapters[index];
    const gen: number = ++this.generation;
    const wantAutoplay: boolean = options.autoplay || this.wantPlay;
    this.index = index;
    this.itemId = chapter.itemId;
    if (options.toneId.length > 0) {
      this.toneId = options.toneId;
      this.requestedToneId = options.toneId;
    }
    this.completed = options.completed;
    this.loading = true;
    // 切章先停旧音频：取流/装载期间旧章立即静下来，新章就绪后起播
    await this.engine.pause().catch((): void => {
    });
    this.errorMessage = '';
    this.excerpt = '';
    this.subtitleTrack = fqEmptySubtitleTrack();
    this.lastHistorySaveAt = Date.now();
    try {
      const source: FqAudioSource = await this.fetchSource(chapter.itemId, this.requestedToneId, gen);
      if (gen !== this.generation) {
        return;
      }
      await this.engine.load(source.url);
      if (gen !== this.generation) {
        return;
      }
      const duration: number = source.durationSec > 0 ? source.durationSec : this.engine.durationSec;
      if (duration > 0) {
        this.durationSec = duration;
      }
      this.engine.setRate(this.rate);
      let position: number = options.positionSec;
      if (this.pendingOnlineFraction >= 0) {
        // 离线朗读切回：按字符比换算秒级位置（时长未知则回退章首）
        const fraction: number = this.pendingOnlineFraction;
        this.pendingOnlineFraction = -1;
        if (this.durationSec > 1 && fraction > 0) {
          position = Math.min(this.durationSec - 1, Math.floor(fraction * this.durationSec));
        }
      }
      if (options.completed) {
        // 播完态恢复：seek 至末尾
        position = this.durationSec;
      } else if (position > 0 && this.durationSec > 0 && position > this.durationSec - 1) {
        position = 0;
      }
      if (position < 0) {
        position = 0;
      }
      this.positionSec = position;
      this.engine.seek(position);
      this.completed = options.completed;
      if (wantAutoplay && !options.completed) {
        this.wantPlay = true;
        // 自动起播不走 play()，需在此申请 audioPlayback 长时任务，否则退后台数秒后被静音
        this.startBackgroundTask();
        try {
          await this.engine.play();
        } catch (playError) {
          this.wantPlay = false;
          this.errorMessage = fqErrorMessage(playError);
        }
      } else {
        this.wantPlay = false;
      }
      this.loading = false;
      this.ensureAvSession();
      this.syncAvMetadata();
      this.syncAvPlaybackState(true);
      this.persistHistory();
      // 书源听书（外部音源）：无番茄摘要/字幕端点，跳过装饰加载
      if (this.externalProvider === null) {
        this.loadExcerpt(gen, chapter.itemId);
        this.loadSubtitles(gen, chapter.itemId, this.toneId);
      }
    } catch (error) {
      if (gen !== this.generation) {
        return;
      }
      this.wantPlay = false;
      this.loading = false;
      this.errorMessage = fqErrorMessage(error);
      this.persistHistory();
      hilog.error(0x0001, TAG, `openChapter failed: ${this.errorMessage}`);
    }
  }

  // ---------------------------------------------------------------------------
  // 睡眠定时
  // ---------------------------------------------------------------------------

  /** 清空会话内定时状态（不动持久化与生效方式）。 */
  private resetSleepState(): void {
    this.sleepDeadline = 0;
    this.sleepRemainingSec = -1;
    this.sleepAtChapterEnd = false;
    this.sleepMinutesChoice = 0;
    this.sleepChapterRemaining = 0;
    this.sleepChapterChoice = 0;
  }

  /** 进入新会话时按持久化生效方式恢复：全局生效按设定值重新起算（分钟从现在起、章节从设定数起）。 */
  private restoreGlobalSleep(): void {
    this.resetSleepState();
    this.sleepMode = FqAppSettingsStore.getSleepTimerMode();
    if (this.sleepMode !== FQ_SLEEP_MODE_GLOBAL) {
      FqAppSettingsStore.clearSleepTimerParams();
      return;
    }
    const type: number = FqAppSettingsStore.getSleepTimerType();
    if (type === FQ_SLEEP_TYPE_MINUTES) {
      const minutes: number = FqAppSettingsStore.getSleepTimerMinutes();
      if (minutes > 0) {
        this.sleepMinutesChoice = minutes;
        this.sleepDeadline = Date.now() + minutes * 60000;
        this.sleepRemainingSec = minutes * 60;
      } else {
        FqAppSettingsStore.clearSleepTimerParams();
      }
    } else if (type === FQ_SLEEP_TYPE_CHAPTER_END) {
      this.sleepAtChapterEnd = true;
    } else if (type === FQ_SLEEP_TYPE_CHAPTERS) {
      const chapters: number = FqAppSettingsStore.getSleepTimerChapters();
      if (chapters > 0) {
        this.sleepChapterChoice = chapters;
        this.sleepChapterRemaining = chapters;
      } else {
        FqAppSettingsStore.clearSleepTimerParams();
      }
    } else if (type !== FQ_SLEEP_TYPE_NONE) {
      FqAppSettingsStore.clearSleepTimerParams();
    }
  }

  /** 全局生效时把「设定值」落盘（不落剩余章节/截止时间，下次会话重新起算）；非全局清空持久化参数。 */
  private persistGlobalSleepIfNeeded(): void {
    if (this.sleepMode !== FQ_SLEEP_MODE_GLOBAL) {
      FqAppSettingsStore.clearSleepTimerParams();
      return;
    }
    if (this.sleepMinutesChoice > 0) {
      FqAppSettingsStore.setSleepTimerParams(FQ_SLEEP_TYPE_MINUTES, this.sleepMinutesChoice, 0, 0);
    } else if (this.sleepAtChapterEnd) {
      FqAppSettingsStore.setSleepTimerParams(FQ_SLEEP_TYPE_CHAPTER_END, 0, 0, 0);
    } else if (this.sleepChapterChoice > 0) {
      FqAppSettingsStore.setSleepTimerParams(FQ_SLEEP_TYPE_CHAPTERS, 0, 0, this.sleepChapterChoice);
    } else {
      FqAppSettingsStore.clearSleepTimerParams();
    }
  }

  /** 未明确开启生效方式时选中定时自动进入「此次生效」。 */
  private ensureActiveSleepMode(): void {
    if (this.sleepMode === FQ_SLEEP_MODE_OFF) {
      this.sleepMode = FQ_SLEEP_MODE_SESSION;
      FqAppSettingsStore.setSleepTimerMode(FQ_SLEEP_MODE_SESSION);
    }
  }

  /** 定时关闭生效方式：0 关闭（等同关闭定时）/ 1 此次生效 / 2 全局生效。 */
  public setSleepMode(mode: number): void {
    if (mode !== FQ_SLEEP_MODE_OFF && mode !== FQ_SLEEP_MODE_SESSION
      && mode !== FQ_SLEEP_MODE_GLOBAL) {
      return;
    }
    this.sleepMode = mode;
    FqAppSettingsStore.setSleepTimerMode(mode);
    if (mode === FQ_SLEEP_MODE_OFF) {
      this.clearSleep();
      return;
    }
    if (mode === FQ_SLEEP_MODE_SESSION) {
      FqAppSettingsStore.clearSleepTimerParams();
      return;
    }
    // 全局生效：当前会话有定时则落盘设定值，否则按已存配置重新起算
    if (this.sleepMinutesChoice > 0 || this.sleepAtChapterEnd || this.sleepChapterChoice > 0) {
      this.persistGlobalSleepIfNeeded();
    } else {
      this.restoreGlobalSleep();
    }
  }

  /** minutes <= 0 关闭定时。 */
  public setSleepMinutes(minutes: number): void {
    if (minutes <= 0) {
      this.clearSleep();
      return;
    }
    this.ensureActiveSleepMode();
    this.sleepAtChapterEnd = false;
    this.sleepChapterRemaining = 0;
    this.sleepChapterChoice = 0;
    this.sleepMinutesChoice = minutes;
    this.sleepDeadline = Date.now() + minutes * 60000;
    this.sleepRemainingSec = minutes * 60;
    this.persistGlobalSleepIfNeeded();
  }

  public setSleepAtChapterEnd(): void {
    this.ensureActiveSleepMode();
    this.sleepAtChapterEnd = true;
    this.sleepMinutesChoice = 0;
    this.sleepDeadline = 0;
    this.sleepRemainingSec = -1;
    this.sleepChapterRemaining = 0;
    this.sleepChapterChoice = 0;
    this.persistGlobalSleepIfNeeded();
  }

  /** 播放完 count 章后停止（count <= 0 关闭定时）。 */
  public setSleepChapters(count: number): void {
    const chapters: number = Math.round(count);
    if (!Number.isFinite(chapters) || chapters <= 0) {
      this.clearSleep();
      return;
    }
    this.ensureActiveSleepMode();
    this.sleepAtChapterEnd = false;
    this.sleepMinutesChoice = 0;
    this.sleepDeadline = 0;
    this.sleepRemainingSec = -1;
    this.sleepChapterChoice = chapters;
    this.sleepChapterRemaining = chapters;
    this.persistGlobalSleepIfNeeded();
  }

  /** 关闭定时：清空会话状态与全局持久化参数（生效方式由调用方单独设置）。 */
  public clearSleep(): void {
    this.resetSleepState();
    FqAppSettingsStore.clearSleepTimerParams();
  }

  /** 章尾结算定时：返回 true = 本章播完即停止；自定义章节每章递减（设定值保持不变，下次会话重新起算）。 */
  private consumeChapterSleep(): boolean {
    if (this.sleepAtChapterEnd) {
      this.sleepAtChapterEnd = false;
      return true;
    }
    if (this.sleepChapterRemaining > 0) {
      this.sleepChapterRemaining -= 1;
      if (this.sleepChapterRemaining <= 0) {
        this.sleepChapterRemaining = 0;
        return true;
      }
    }
    return false;
  }

  // ---------------------------------------------------------------------------
  // 离线朗读（CoreSpeechKit textToSpeech）
  // ---------------------------------------------------------------------------

  /** 切到离线朗读：保留当前章，按当前进度续读（字幕 cue 原文定位，比例兜底）。 */
  public switchToTts(): void {
    if (!this.hasSession || this.ttsMode || this.loading || this.switchingVersion) {
      return;
    }
    this.persistHistory();
    // 位置携带：优先当前字幕行原文（段落级精准续读），时长比例作 cue 匹配失败的兜底
    let startFraction: number = 0;
    let carryCue: string = '';
    if (!this.completed && this.positionSec > 0) {
      const posMs: number = this.positionSec * 1000;
      if (!this.subtitleTrack.isEmpty && posMs >= this.subtitleTrack.cues[0].startMs) {
        const cueIndex: number = this.subtitleTrack.indexAt(posMs);
        const cue: FqSubtitleCue | undefined =
          cueIndex >= 0 ? this.subtitleTrack.cues[cueIndex] : undefined;
        if (cue !== undefined) {
          carryCue = cue.text.trim();
        }
      }
      if (this.durationSec > 0) {
        startFraction = Math.min(0.98, this.positionSec / this.durationSec);
      }
    }
    this.ttsMode = true;
    this.ttsEngineId = FqAppSettingsStore.getTtsEngineId();
    this.ttsVoicePerson = FqAppSettingsStore.getTtsPerson();
    this.rate = FqAppSettingsStore.getTtsRate();
    this.refreshTtsVoices(false);
    this.openTtsChapter(this.index, this.wantPlay && !this.completed, startFraction, carryCue);
  }

  /** 切回在线听书：保留当前章，按朗读字符比折算秒级位置续播。 */
  public switchToOnline(): void {
    if (!this.hasSession || !this.ttsMode) {
      return;
    }
    // 本地书/书旗/七猫/书源小说无在线音源：不切回在线
    if (FqLocalBookStore.isLocalBookId(this.bookId) || fqIsShuqiBookId(this.bookId)
      || fqIsQimaoBookId(this.bookId) || this.ttsTextProvider !== null) {
      return;
    }
    this.stopTtsSpeak();
    this.persistHistory();
    // 位置携带：暂存字符比，新章时长就绪后换算秒级位置
    this.pendingOnlineFraction = this.completed ? -1 : this.ttsProgress;
    this.ttsMode = false;
    this.ttsProgress = 0;
    this.ttsCueText = '';
    this.ttsEstimatedDurationSec = 0;
    const wasPlaying: boolean = this.wantPlay && !this.completed;
    this.openChapter(this.index,
      new FqChapterOpenOptions(this.requestedToneId, 0, wasPlaying, false));
  }

  /** 设置离线朗读语速（全局持久化；朗读中即时重起当前片段）。 */
  public setTtsRate(rate: number): void {
    this.rate = rate;
    FqAppSettingsStore.setTtsRate(rate);
    if (this.ttsMode) {
      // 估算时长随语速变化：同步刷新实况窗/播控展示
      this.ttsEstimatedDurationSec = FqAudioSession.estimateTtsDurationSec(this.ttsText, rate);
      this.syncAvMetadata();
    }
    // 冻结态改语速：缓冲 PCM 仍是旧语速，作废冻结态免续播语速前后不一
    this.discardTtsFrozen();
    if (this.ttsMode && this.wantPlay && !this.completed && !this.loading
      && this.errorMessage.length === 0) {
      this.restartTtsFrom(this.ttsOffset);
    }
    this.persistHistory();
    this.syncAvPlaybackState(true);
  }

  /** 选择离线朗读音色（全局持久化；朗读中停当前播报后续读）。 */
  public selectTtsVoice(person: number): void {
    if (!this.hasSession || person === this.ttsVoicePerson) {
      return;
    }
    this.ttsVoicePerson = person;
    FqAppSettingsStore.setTtsPerson(person);
    this.shutdownTtsEngine();
    // 冻结态换音色：缓冲 PCM 仍是旧音色，作废冻结态免续播音色前后不一
    this.discardTtsFrozen();
    if (this.ttsMode && this.wantPlay && !this.completed && !this.loading
      && this.errorMessage.length === 0) {
      this.restartTtsFrom(this.ttsOffset);
    }
  }

  /** 选择朗读引擎（'system' | httpTTS 引擎 id；全局持久化；朗读中即时重起）。 */
  public selectTtsEngine(engineId: string): void {
    const target: string = engineId.length > 0 ? engineId : FQ_TTS_SYSTEM_ENGINE_ID;
    if (target === this.ttsEngineId) {
      return;
    }
    if (target !== FQ_TTS_SYSTEM_ENGINE_ID && FqTtsEngineStore.byId(target) === null) {
      return;
    }
    this.ttsEngineId = target;
    FqAppSettingsStore.setTtsEngineId(target);
    // 冻结态换引擎：缓冲 PCM 仍是旧引擎产物（格式还可能突变），作废冻结态
    this.discardTtsFrozen();
    if (this.ttsMode && this.wantPlay && !this.completed && !this.loading
      && this.errorMessage.length === 0) {
      this.restartTtsFrom(this.ttsOffset);
    }
  }

  /** 选择分角色朗读方案（'' = 关闭；全局持久化；朗读中重标注并从当前位置重起）。 */
  public selectTtsCast(castId: string): void {
    const target: string = castId.trim();
    if (target.length > 0 && FqVoiceCastStore.byId(target) === null) {
      return;
    }
    if (target === FqAppSettingsStore.getTtsCastId()) {
      return;
    }
    FqAppSettingsStore.setTtsCastId(target);
    this.resolveActiveCast();
    if (this.ttsCast !== null) {
      this.loadOrAnnotateRuns();
    }
    // 冻结态换方案：缓冲 PCM 仍是旧角色引擎产物，作废冻结态
    this.discardTtsFrozen();
    if (this.ttsMode && this.wantPlay && !this.completed && !this.loading
      && this.errorMessage.length === 0) {
      this.restartTtsFrom(this.ttsOffset);
    }
  }

  /** 章内定位（0~1 字符比）；朗读中即时重起，暂停态仅记录。 */
  public seekTts(fraction: number): void {
    if (!this.hasSession || !this.ttsMode || this.loading) {
      return;
    }
    // 冻结态定位：缓冲 PCM 对应旧位置，作废冻结态免续播时进度回跳
    this.discardTtsFrozen();
    let target: number = fraction;
    if (target < 0) {
      target = 0;
    }
    if (target > 1) {
      target = 1;
    }
    if (this.completed && target < 1) {
      this.completed = false;
    }
    this.ttsOffset = FqAudioSession.skipWhitespace(this.ttsText, Math.floor(target * this.ttsText.length));
    this.updateTtsProgress();
    if (this.wantPlay && !this.completed && this.errorMessage.length === 0) {
      this.restartTtsFrom(this.ttsOffset);
    } else {
      this.ttsCueText = '';
      this.persistHistory();
      this.syncAvPlaybackState(true);
    }
  }

  /** 按朗读片段原文定位（阅读页边听边读进入听书页续读；装载中延后，匹配失败忽略）。
   * 返回是否已受理（立即定位或装载后定位）。 */
  public seekTtsByText(cue: string): boolean {
    if (!this.hasSession || !this.ttsMode || cue.length === 0) {
      return false;
    }
    if (this.loading) {
      // 章节装载中：正文就绪后再定位
      this.ttsPendingCue = cue;
      return true;
    }
    if (this.ttsText.length === 0 || this.completed) {
      return false;
    }
    let index: number = this.ttsText.indexOf(cue);
    if (index < 0 && cue.length > 12) {
      index = this.ttsText.indexOf(cue.substring(0, 12));
    }
    if (index < 0) {
      return false;
    }
    this.seekTts(index / this.ttsText.length);
    return true;
  }

  /** 起播/续播当前片段（wantPlay 已置位）。 */
  private playTts(): void {
    if (this.completed || this.ttsText.trim().length === 0) {
      return;
    }
    this.startTtsPipeline(this.ttsOffset);
  }

  /** 离线朗读章节装载：取正文 → 就绪后按 wantPlay 起播（generation 守卫）。 */
  private async openTtsChapter(index: number, autoplay: boolean, startFraction: number,
    pendingCue: string): Promise<void> {
    if (!this.hasSession) {
      return;
    }
    const chapter: FqChapter | undefined = this.chapters[index];
    if (chapter === undefined) {
      return;
    }
    const gen: number = ++this.generation;
    const wantAutoplay: boolean = autoplay || this.wantPlay;
    hilog.info(0x0001, TAG,
      `openTtsChapter index=${index}/${this.chapters.length} startFraction=${startFraction.toFixed(3)} cue=${pendingCue.length} bookId=${this.bookId}`);
    this.index = index;
    this.itemId = chapter.itemId;
    this.completed = startFraction >= 1;
    this.wantPlay = wantAutoplay && !this.completed;
    this.loading = true;
    this.errorMessage = '';
    this.ttsText = '';
    this.ttsCueText = '';
    this.ttsCastRuns = [];
    this.ttsOffset = 0;
    this.ttsProgress = this.completed ? 1 : 0;
    this.ttsSerial += 1;
    this.ttsRestartOffset = -1;
    this.ttsPendingCue = pendingCue;
    this.cancelTtsRestartTimer();
    // 切章清自渲染管线并停在途合成（免旧片段 PCM 混入新章）
    this.flushTtsAudio();
    const speakingEngine: textToSpeech.TextToSpeechEngine | null = this.ttsEngine;
    if (speakingEngine !== null && speakingEngine.isBusy()) {
      speakingEngine.stop();
    }
    this.lastHistorySaveAt = Date.now();
    // 切章先停旧音频：在线引擎立即静下来
    await this.engine.pause().catch((): void => {
    });
    if (gen !== this.generation) {
      return;
    }
    try {
      const text: string = await this.fetchTtsChapterText(index);
      if (gen !== this.generation) {
        return;
      }
      if (text.trim().length === 0) {
        throw new Error('本章暂无正文，无法离线朗读');
      }
      this.ttsText = text;
      this.ttsEstimatedDurationSec = FqAudioSession.estimateTtsDurationSec(text, this.rate);
      // 分角色朗读：正文就绪后解析方案并标注说话人区间（缓存→L1 规则先开播→AI 完成后热替换）
      this.resolveActiveCast();
      if (this.ttsCast !== null) {
        this.loadOrAnnotateRuns();
      }
      if (startFraction > 0 && startFraction < 1) {
        this.ttsOffset = FqAudioSession.skipWhitespace(text, Math.floor(startFraction * text.length));
        this.updateTtsProgress();
      }
      this.loading = false;
      this.ensureAvSession();
      this.syncAvMetadata();
      this.syncAvPlaybackState(true);
      this.persistHistory();
      // 装载期间暂存的原文定位：就绪后按 cue 定位续读
      const pendingCue: string = this.ttsPendingCue;
      this.ttsPendingCue = '';
      if (pendingCue.length > 0 && !this.completed) {
        if (this.seekTtsByText(pendingCue)) {
          return;
        }
      }
      if (this.wantPlay && !this.completed) {
        this.startBackgroundTask();
        this.startTtsPipeline(this.ttsOffset);
      }
    } catch (error) {
      if (gen !== this.generation) {
        return;
      }
      this.ttsPendingCue = '';
      this.wantPlay = false;
      this.loading = false;
      this.errorMessage = fqErrorMessage(error);
      this.persistHistory();
      hilog.error(0x0001, TAG, `openTtsChapter failed: ${this.errorMessage}`);
    }
  }

  /** 朗读正文：本地书按导入偏移切片；在线拉取并写章节缓存，失败回退缓存（离线续读）。 */
  /** 分角色识别取样：读取指定章正文（复用离线朗读取文链路；无会话/失败返回空串）。 */
  public async chapterPlainTextForRoleScan(index: number): Promise<string> {
    if (!this.hasSession || this.chapters.length === 0) {
      return '';
    }
    const safe: number = Math.min(Math.max(0, index), this.chapters.length - 1);
    try {
      return await this.fetchTtsChapterText(safe);
    } catch (error) {
      return '';
    }
  }

  /**
   * 角色识别取样用：读取指定章节正文（复用朗读正文链路——本地/书旗/七猫/书源/章节缓存回退）。
   * 越界或加载失败返回空串，由识别器按空样本跳过。
   */
  public async chapterTextAt(index: number): Promise<string> {
    if (this.chapters.length === 0 || index < 0 || index >= this.chapters.length) {
      return '';
    }
    try {
      return await this.fetchTtsChapterText(index);
    } catch (error) {
      return '';
    }
  }

  /** 是否正在播放朗读（角色识别与端侧会话互斥判断用）。 */
  public isSpeakingNow(): boolean {
    return this.hasSession && this.isPlaying;
  }

  private async fetchTtsChapterText(index: number): Promise<string> {
    const chapter: FqChapter | undefined = this.chapters[index];
    if (chapter === undefined) {
      return '';
    }
    if (FqLocalBookStore.isLocalBookId(this.bookId)) {
      return FqReplaceRules.apply(FqLocalBookStore.chapterText(this.bookId, index), this.bookId);
    }
    // 章节缓存优先：阅读页/上次朗读已落盘的正文直接复用（换源后新 id 下的当前章已在阅读时缓存），
    // 不重复跑书源正文规则，切章秒开；网络仅在未缓存时兜底
    const cachedText: string = FqChapterCacheStore.read(this.bookId, chapter.itemId);
    if (cachedText.trim().length > 0) {
      return FqReplaceRules.apply(cachedText, this.bookId);
    }
    if (this.ttsTextProvider !== null) {
      // 书源小说：正文由书源上下文加载器拉取（legado 端点），成功写章节缓存（与阅读页共享）
      try {
        const text: string = await this.ttsTextProvider(chapter);
        if (text.trim().length === 0) {
          throw new Error('本章暂无正文，无法离线朗读');
        }
        FqChapterCacheStore.write(this.bookId, chapter.itemId, chapter.title, text);
        return FqReplaceRules.apply(text, this.bookId);
      } catch (error) {
        const cached: string = FqChapterCacheStore.read(this.bookId, chapter.itemId);
        if (cached.trim().length > 0) {
          return FqReplaceRules.apply(cached, this.bookId);
        }
        throw new Error(fqErrorMessage(error));
      }
    }
    if (fqIsShuqiBookId(this.bookId)) {
      // 书旗：正文 shuqiChapterText，成功写章节缓存（'shuqi:' 键与阅读页共享），失败回退缓存
      try {
        const text: string = await FqBackend.get().shuqiChapterText(
          fqShuqiRawBookId(this.bookId), chapter.itemId, chapter.title);
        if (text.trim().length === 0) {
          throw new Error('本章暂无正文，无法离线朗读');
        }
        FqChapterCacheStore.write(this.bookId, chapter.itemId, chapter.title, text);
        return FqReplaceRules.apply(text, this.bookId);
      } catch (error) {
        const cached: string = FqChapterCacheStore.read(this.bookId, chapter.itemId);
        if (cached.trim().length > 0) {
          return FqReplaceRules.apply(cached, this.bookId);
        }
        throw new Error(fqErrorMessage(error));
      }
    }
    if (fqIsQimaoBookId(this.bookId)) {
      // 七猫：正文 qimaoChapterText，成功写章节缓存（'qimao:' 键与阅读页共享），失败回退缓存
      try {
        const text: string = await FqBackend.get().qimaoChapterText(
          fqQimaoRawBookId(this.bookId), chapter.itemId, chapter.title);
        if (text.trim().length === 0) {
          throw new Error('本章暂无正文，无法离线朗读');
        }
        FqChapterCacheStore.write(this.bookId, chapter.itemId, chapter.title, text);
        return FqReplaceRules.apply(text, this.bookId);
      } catch (error) {
        const cached: string = FqChapterCacheStore.read(this.bookId, chapter.itemId);
        if (cached.trim().length > 0) {
          return FqReplaceRules.apply(cached, this.bookId);
        }
        throw new Error(fqErrorMessage(error));
      }
    }
    try {
      const normalized: FqNormalizedChapter =
        await FqBackend.get().chapterTextWithIdx(chapter.itemId, chapter.title);
      if (normalized.text.trim().length === 0) {
        throw new Error('本章暂无正文，无法离线朗读');
      }
      FqChapterCacheStore.write(this.bookId, chapter.itemId, chapter.title, normalized.text);
      return FqReplaceRules.apply(normalized.text, this.bookId);
    } catch (error) {
      const cached: string = FqChapterCacheStore.read(this.bookId, chapter.itemId);
      if (cached.trim().length > 0) {
        return FqReplaceRules.apply(cached, this.bookId);
      }
      throw new Error(fqErrorMessage(error));
    }
  }

  /** 创建/复用朗读引擎（音色变更时重建）。 */
  private async ensureTtsEngine(): Promise<boolean> {
    if (this.ttsEngine !== null && this.ttsEnginePerson === this.ttsVoicePerson) {
      return true;
    }
    this.shutdownTtsEngine();
    if (this.context === null) {
      return false;
    }
    const extraParams: Record<string, Object> = {
      'style': 'interaction-broadcast',
      'locate': 'CN',
      'name': 'FqHouse',
      'isBackStage': true,
    };
    const params: textToSpeech.CreateEngineParams = {
      language: 'zh-CN',
      person: this.ttsVoicePerson,
      online: 1,
      extraParams: extraParams,
    };
    try {
      const engine: textToSpeech.TextToSpeechEngine = await textToSpeech.createEngine(params);
      this.ttsEngine = engine;
      this.ttsEnginePerson = this.ttsVoicePerson;
      engine.setListener(this.buildTtsListener());
      return true;
    } catch (error) {
      hilog.warn(0x0001, TAG,
        `tts createEngine failed person=${this.ttsVoicePerson}: ${fqErrorMessage(error)}`);
      return false;
    }
  }

  private buildTtsListener(): textToSpeech.SpeakListener {
    const listener: textToSpeech.SpeakListener = {
      onStart: (_requestId: string, _response: textToSpeech.StartResponse): void => {
      },
      onComplete: (requestId: string, response: textToSpeech.CompleteResponse): void => {
        this.onTtsComplete(requestId, response);
      },
      onStop: (_requestId: string, _response: textToSpeech.StopResponse): void => {
        this.runPendingTtsRestart();
      },
      onError: (requestId: string, errorCode: number, errorMessage: string): void => {
        this.onTtsError(requestId, errorCode, errorMessage);
      },
      onData: (requestId: string, audioData: ArrayBuffer, response: textToSpeech.SynthesisResponse): void => {
        this.onTtsData(requestId, audioData, response);
      },
    };
    return listener;
  }

  /** 起播/续播朗读管线（wantPlay 已置位）：引擎+渲染器就绪后从 offset 续读。
   *  http 引擎：渲染器格式由解码结果决定，首片就绪时才创建（ensureTtsRenderer）。 */
  private async startTtsPipeline(offset: number): Promise<void> {
    if (!this.ttsMode || this.ttsText.trim().length === 0) {
      return;
    }
    // 先落预合成游标：await 期间 tick 续合成也定位正确
    this.ttsSynthOffset = offset;
    const start: number = FqAudioSession.skipWhitespace(this.ttsText, this.ttsSynthOffset);
    if (start >= this.ttsText.length) {
      this.handleTtsChapterEnd();
      return;
    }
    const httpEngine: FqHttpTtsEngine | null = this.currentHttpEngine();
    if (httpEngine === null) {
      const engineReady: boolean = await this.ensureTtsEngine();
      if (!engineReady) {
        if (this.ttsMode && this.wantPlay) {
          this.wantPlay = false;
          this.errorMessage = '离线朗读引擎初始化失败，请稍后重试';
          this.persistHistory();
          this.syncAvPlaybackState(true);
        }
        return;
      }
      if (!this.ttsMode || !this.wantPlay || this.completed) {
        return;
      }
      const rendererReady: boolean = await this.ensureTtsRenderer(16000, 1);
      if (!rendererReady) {
        if (this.ttsMode && this.wantPlay) {
          this.wantPlay = false;
          this.errorMessage = '离线朗读音频设备初始化失败，请稍后重试';
          this.persistHistory();
          this.syncAvPlaybackState(true);
        }
        return;
      }
      if (!this.ttsMode || !this.wantPlay || this.completed) {
        return;
      }
    }
    this.pumpTtsWrites();
    this.ttsOffset = start;
    this.ttsCueText = this.ttsText.substring(start,
      FqAudioSession.findPieceEnd(this.ttsText, start, this.ttsPieceMaxFor(start),
        this.ttsPieceHardEndAt(start)));
    this.updateTtsProgress();
    this.syncAvPlaybackState(true);
    this.speakNextTtsPiece(start);
  }

  /** 当前生效的 http 引擎（未选/停用/不存在时 null → 系统朗读）。 */
  private currentHttpEngine(): FqHttpTtsEngine | null {
    if (this.ttsEngineId === FQ_TTS_SYSTEM_ENGINE_ID) {
      return null;
    }
    const engine: FqHttpTtsEngine | null = FqTtsEngineStore.byId(this.ttsEngineId);
    if (engine === null || !engine.enabled) {
      return null;
    }
    return engine;
  }

  /** 当前片段字符上限（http 引擎 maxChars / 系统默认）。 */
  private ttsPieceMax(): number {
    const engine: FqHttpTtsEngine | null = this.currentHttpEngine();
    return engine !== null ? engine.maxChars : FQ_TTS_PIECE_MAX;
  }

  /** 指定引擎的片段字符上限（null = 系统默认）。 */
  private pieceMaxForEngine(engine: FqHttpTtsEngine | null): number {
    return engine !== null ? engine.maxChars : FQ_TTS_PIECE_MAX;
  }

  /** 有效 http 引擎（id 非空 + 存在 + 启用），否则 null。 */
  private validHttpEngine(engineId: string): FqHttpTtsEngine | null {
    if (engineId.length === 0) {
      return null;
    }
    const engine: FqHttpTtsEngine | null = FqTtsEngineStore.byId(engineId);
    if (engine === null || !engine.enabled) {
      return null;
    }
    return engine;
  }

  /** 方案旁白引擎（方案显式指定 → 校验，无效回落全局；空/失效 = 跟随全局
   *  http 引擎，全局为系统朗读时 null → 旁白片段走系统朗读）。 */
  private castNarratorEngine(cast: FqVoiceCast): FqHttpTtsEngine | null {
    if (cast.narratorEngineId.length > 0) {
      const engine: FqHttpTtsEngine | null = this.validHttpEngine(cast.narratorEngineId);
      if (engine !== null) {
        return engine;
      }
    }
    return this.currentHttpEngine();
  }

  /** 解析当前生效的分角色方案（选中 + 存在；旁白允许为系统朗读——
   *  旁白片段走全局引擎/系统，角色片段走绑定引擎；否则 null 走单引擎现状）。 */
  private resolveActiveCast(): void {
    this.ttsCast = null;
    this.ttsCastRuns = [];
    this.ttsCastFallbackNotified = false;
    // 每书一套：本书绑定了方案时自动套用（打开/切书/重刷新）；无绑定沿用当前全局选中
    this.applyBookCastBinding();
    const castId: string = FqAppSettingsStore.getTtsCastId();
    if (castId.length === 0) {
      return;
    }
    this.ttsCast = FqVoiceCastStore.byId(castId);
  }

  /** 按书绑定套用方案（绑定存在且与全局选中不同才切；切换落全局选中，UI 选中态同步）。 */
  private applyBookCastBinding(): void {
    if (this.bookId.length === 0) {
      return;
    }
    const bound: string = FqVoiceCastStore.getBookCastId(this.bookId);
    if (bound.length === 0) {
      return;
    }
    if (bound !== FqAppSettingsStore.getTtsCastId()) {
      FqAppSettingsStore.setTtsCastId(bound);
    }
  }

  /** 逐章预识别是否生效：开关打开 + 在线 AI 已配置且识别方式为自动/在线优先（端侧不支持）。 */
  private canPreAnnotate(ai: FqVoiceAiConfig): boolean {
    return ai.preAnnotateEnabled && ai.configured()
      && (ai.mode === 'auto' || ai.mode === 'cloud');
  }

  /** 装载/标注当前章说话人区间（缓存 → L1 规则先开播 → AI 异步完成后热替换）。
   *  缓存键含方案签名与识别方式：同章换方案/改角色/切识别方式不命中旧标注。 */
  private loadOrAnnotateRuns(): void {
    const cast: FqVoiceCast | null = this.ttsCast;
    if (cast === null || this.ttsText.length === 0) {
      this.ttsCastRuns = [];
      return;
    }
    const ai: FqVoiceAiConfig = FqVoiceCastStore.getAiConfig();
    const cacheKey: string = `${this.bookId}:${this.itemId}:${this.ttsText.length}`
      + `:${FqVoiceAnnotator.castSignature(cast)}:${ai.mode}:${ai.emotionEnabled ? 1 : 0}`;
    const cached: FqSpeakerRun[] | undefined = this.ttsAnnotateCache.get(cacheKey);
    if (cached !== undefined) {
      this.ttsCastRuns = cached;
      this.prefetchNextChapterAnnotation();
      return;
    }
    // 持久化标注缓存（P3 补齐）：已定稿的说话人/情绪标注跨会话命中，免重跑端侧识别
    const persisted: FqSpeakerRun[] | null = FqVoiceAnnotCache.read(cacheKey);
    if (persisted !== null) {
      this.ttsCastRuns = persisted;
      this.cacheAnnotateRuns(cacheKey, persisted);
      this.prefetchNextChapterAnnotation();
      return;
    }
    this.ttsCastRuns = FqVoiceAnnotator.annotateRuns(this.ttsText, cast);
    this.cacheAnnotateRuns(cacheKey, this.ttsCastRuns);
    this.maybeAiEnhanceRuns(cacheKey);
  }

  /** 方案内容变化（加/改角色、换引擎）后由方案页调用：重解析方案并重标注
   *  当前章说话人（缓存键含方案签名自动失效），在途片段照旧、后续片段
   *  按新标注路由，立即生效。 */
  public refreshTtsCast(): void {
    this.resolveActiveCast();
    this.loadOrAnnotateRuns();
  }

  /** AI 增强标注（按识别方式分流）：auto = 在线优先（未配置走端侧）、
   *  llm = 仅端侧（不上传正文）、cloud = 仅在线、off = 关闭；
   *  L1 结果先行生效，AI 结果热替换（在途片段照旧），失败保留 L1。 */
  private maybeAiEnhanceRuns(cacheKey: string): void {
    const cast: FqVoiceCast | null = this.ttsCast;
    const ai: FqVoiceAiConfig = FqVoiceCastStore.getAiConfig();
    if (cast === null || this.ttsText.length === 0 || ai.mode === 'off') {
      // 识别方式关闭：L1 规则结果即最终结果，落盘缓存（下次同章免重算，也便于情绪开关 detached 时复用）
      if (cast !== null && this.ttsText.length > 0 && this.ttsCastRuns.length > 0) {
        FqVoiceAnnotCache.write(cacheKey, this.ttsCastRuns);
      }
      this.prefetchNextChapterAnnotation();
      return;
    }
    const context: common.Context | null = this.context;
    if (context === null) {
      return;
    }
    const text: string = this.ttsText;
    const rulePrompt: string = FqVoiceRuleStore.recognitionPrompt(this.bookId);
    const cloudReady: boolean = ai.configured();
    if (cloudReady && (ai.mode === 'auto' || ai.mode === 'cloud')) {
      this.runAiEnhance(
        FqVoiceAnnotator.enhanceRuns(text, cast, ai, rulePrompt), cacheKey, text, 'cloud');
      return;
    }
    if (ai.mode === 'llm' || (ai.mode === 'auto' && !cloudReady)) {
      FqLlmModel.isInstalled(context, FQ_LLM_MODEL_QWEN3_4B)
        .then((installed: boolean): void => {
          if (!installed) {
            return;
          }
          this.runAiEnhance(FqVoiceLlmAttributor.enhanceRuns(text, cast, context,
            ai.emotionEnabled, rulePrompt), cacheKey, text, 'llm');
        })
        .catch((_error: BusinessError): void => {
          // 模型状态查询失败保持 L1
        });
    }
  }

  /** 当前章识别完成后预识别下一章（仅在线 AI；结果写持久化缓存，进章直接命中）。 */
  private prefetchNextChapterAnnotation(): void {
    const cast: FqVoiceCast | null = this.ttsCast;
    const context: common.Context | null = this.context;
    if (cast === null || context === null) {
      return;
    }
    const ai: FqVoiceAiConfig = FqVoiceCastStore.getAiConfig();
    if (!this.canPreAnnotate(ai)) {
      return;
    }
    const nextIndex: number = this.index + 1;
    if (nextIndex < 0 || nextIndex >= this.chapters.length) {
      return;
    }
    const chapter: FqChapter = this.chapters[nextIndex];
    const bookId: string = this.bookId;
    const castSig: string = FqVoiceAnnotator.castSignature(cast);
    const aiMode: string = ai.mode;
    const emotion: boolean = ai.emotionEnabled;
    const flightKey: string = `${bookId}:${chapter.itemId}:${castSig}:${aiMode}:${emotion ? 1 : 0}`;
    if (this.ttsPrefetchKeys.has(flightKey)) {
      return;
    }
    this.ttsPrefetchKeys.add(flightKey);
    const clone: FqVoiceCast | null = FqVoiceCast.fromRecord(cast.toRecord());
    const prefetchCast: FqVoiceCast = clone !== null ? clone : cast;
    this.fetchTtsChapterText(nextIndex)
      .then((nextText: string): void => {
        this.ttsPrefetchKeys.delete(flightKey);
        if (nextText.trim().length === 0) {
          return;
        }
        const curAi: FqVoiceAiConfig = FqVoiceCastStore.getAiConfig();
        if (this.bookId !== bookId || !this.canPreAnnotate(curAi)
          || curAi.mode !== aiMode || curAi.emotionEnabled !== emotion) {
          return;
        }
        const liveCast: FqVoiceCast | null = this.ttsCast;
        if (liveCast === null || FqVoiceAnnotator.castSignature(liveCast) !== castSig) {
          return;
        }
        const nextKey: string = `${bookId}:${chapter.itemId}:${nextText.length}`
          + `:${castSig}:${aiMode}:${emotion ? 1 : 0}`;
        if (this.ttsAnnotateCache.has(nextKey) || FqVoiceAnnotCache.read(nextKey) !== null) {
          return;
        }
        const nextRulePrompt: string = FqVoiceRuleStore.recognitionPrompt(bookId);
        hilog.info(0x0001, TAG,
          `voice cast pre-annotate next chapter: ${nextIndex}/${this.chapters.length} chars=${nextText.length}`);
        FqVoiceAnnotator.enhanceRuns(nextText, prefetchCast, curAi, nextRulePrompt)
          .then((runs: FqSpeakerRun[]): void => {
            if (runs.length > 0) {
              FqVoiceAnnotCache.write(nextKey, runs);
              this.cacheAnnotateRuns(nextKey, runs);
              hilog.info(0x0001, TAG, `voice cast pre-annotate ready: ${runs.length}`);
            }
          })
          .catch((error: BusinessError): void => {
            hilog.warn(0x0001, TAG, `voice cast pre-annotate failed: ${error.message}`);
          });
      })
      .catch((_error: BusinessError): void => {
        this.ttsPrefetchKeys.delete(flightKey);
      });
  }

  /** AI 增强结果热替换（同章守卫：切章/切书/方案/识别方式变化后结果作废），
   *  失败保留 L1；完成后触发下一章预识别。 */
  private runAiEnhance(task: Promise<FqSpeakerRun[]>, cacheKey: string, text: string,
    engine: string): Promise<void> {
    const cast: FqVoiceCast | null = this.ttsCast;
    const bookId: string = this.bookId;
    const itemId: string = this.itemId;
    this.ttsAiRunningCount += 1;
    this.ttsAiRunning = engine;
    return task
      .then((runs: FqSpeakerRun[]): void => {
        this.settleAiEnhance();
        if (this.ttsCast !== cast || this.bookId !== bookId || this.itemId !== itemId
          || this.ttsText !== text) {
          return;
        }
        this.ttsCastRuns = runs;
        this.cacheAnnotateRuns(cacheKey, runs);
        FqVoiceAnnotCache.write(cacheKey, runs);
        hilog.info(0x0001, TAG, `voice cast ai(${engine}) runs ready: ${runs.length}`);
        this.prefetchNextChapterAnnotation();
      })
      .catch((error: BusinessError): void => {
        this.settleAiEnhance();
        hilog.warn(0x0001, TAG, `voice cast ai(${engine}) enhance failed: ${error.message}`);
        if (this.ttsCast === cast && this.bookId === bookId && this.itemId === itemId) {
          this.prefetchNextChapterAnnotation();
        }
      });
  }

  /** AI 识别任务结束（计数归零清运行态角标）。 */
  private settleAiEnhance(): void {
    this.ttsAiRunningCount = Math.max(0, this.ttsAiRunningCount - 1);
    if (this.ttsAiRunningCount === 0) {
      this.ttsAiRunning = '';
    }
  }

  /** 标注结果缓存（容量 12 章，最旧先清）。 */
  private cacheAnnotateRuns(cacheKey: string, runs: FqSpeakerRun[]): void {
    this.ttsAnnotateCache.delete(cacheKey);
    this.ttsAnnotateCache.set(cacheKey, runs);
    while (this.ttsAnnotateCache.size > 12) {
      const first: IteratorResult<string> = this.ttsAnnotateCache.keys().next();
      if (first.done === true) {
        break;
      }
      this.ttsAnnotateCache.delete(first.value);
    }
  }

  /** offset 所在说话人区间（未命中 null）。 */
  private castRunAt(start: number): FqSpeakerRun | null {
    for (const run of this.ttsCastRuns) {
      if (start >= run.start && start < run.end) {
        return run;
      }
    }
    return null;
  }

  /** offset 所在区间的终点（未命中返回正文长度）。 */
  private castRunEndAt(start: number): number {
    for (const run of this.ttsCastRuns) {
      if (run.start > start) {
        break;
      }
      if (start < run.end) {
        return run.end;
      }
    }
    return this.ttsText.length;
  }

  /** offset 处片段的合成引擎（随机池 run 直接解析池引擎；角色引擎失效回落旁白引擎）。 */
  private castEngineForOffset(cast: FqVoiceCast, start: number): FqHttpTtsEngine | null {
    const run: FqSpeakerRun | null = this.castRunAt(start);
    if (run !== null && run.roleId.length > 0) {
      if (run.roleId.startsWith(FQ_VOICE_POOL_PREFIX)) {
        const poolEngine: FqHttpTtsEngine | null =
          this.validHttpEngine(run.roleId.substring(FQ_VOICE_POOL_PREFIX.length));
        if (poolEngine !== null) {
          return poolEngine;
        }
      } else {
        const role: FqVoiceRole | null = cast.findRole(run.roleId);
        if (role !== null && role.engineId.length > 0) {
          const engine: FqHttpTtsEngine | null = this.validHttpEngine(role.engineId);
          if (engine !== null) {
            return engine;
          }
        }
      }
    }
    return this.castNarratorEngine(cast);
  }

  /** offset 处片段字符上限（分角色 = 该片段引擎 maxChars）。 */
  private ttsPieceMaxFor(start: number): number {
    const cast: FqVoiceCast | null = this.ttsCast;
    if (cast !== null) {
      return this.pieceMaxForEngine(this.castEngineForOffset(cast, start));
    }
    return this.ttsPieceMax();
  }

  /** offset 处片段强制上界（分角色 = 说话人区间终点；未启用 -1）。 */
  private ttsPieceHardEndAt(start: number): number {
    if (this.ttsCast === null) {
      return -1;
    }
    return this.castRunEndAt(start);
  }

  /** 失败重试引擎：在途片段引擎优先（分角色区间路由结果），否则全局引擎。 */
  private retryEngineFor(start: number): FqHttpTtsEngine | null {
    if (this.ttsCast !== null) {
      const inFlight: FqHttpTtsEngine | null = this.validHttpEngine(this.ttsPieceEngineId);
      if (inFlight !== null) {
        return inFlight;
      }
      return this.castEngineForOffset(this.ttsCast, start);
    }
    return this.currentHttpEngine();
  }

  /** 分角色引擎格式适配现渲染器（声道转换 + 采样率线性重采样；失败 null）。 */
  private adaptAudioToRenderer(audio: FqHttpTtsAudio): FqHttpTtsAudio | null {
    let pcm: ArrayBuffer = audio.pcm;
    let channels: number = audio.channels;
    let sampleRate: number = audio.sampleRate;
    if (channels === 2 && this.ttsRendererChannels === 1) {
      pcm = FqAudioSession.stereoToMono(pcm);
      channels = 1;
    } else if (channels === 1 && this.ttsRendererChannels === 2) {
      pcm = FqAudioSession.monoToStereo(pcm);
      channels = 2;
    }
    if (sampleRate !== this.ttsRendererRate) {
      pcm = FqAudioSession.resamplePcm(pcm, sampleRate, this.ttsRendererRate, channels);
      sampleRate = this.ttsRendererRate;
    }
    if (sampleRate !== this.ttsRendererRate || channels !== this.ttsRendererChannels) {
      return null;
    }
    return new FqHttpTtsAudio(sampleRate, channels, pcm);
  }

  /** 立体声 PCM 折单声道（16bit LE）。 */
  private static stereoToMono(pcm: ArrayBuffer): ArrayBuffer {
    const src: Int16Array = new Int16Array(pcm);
    const frames: number = Math.floor(src.length / 2);
    const out: Int16Array = new Int16Array(frames);
    for (let i: number = 0; i < frames; i++) {
      const avg: number = Math.round((src[i * 2] + src[i * 2 + 1]) / 2);
      out[i] = Math.max(-32768, Math.min(32767, avg));
    }
    return out.buffer;
  }

  /** 单声道 PCM 复制立体声（16bit LE）。 */
  private static monoToStereo(pcm: ArrayBuffer): ArrayBuffer {
    const src: Int16Array = new Int16Array(pcm);
    const out: Int16Array = new Int16Array(src.length * 2);
    for (let i: number = 0; i < src.length; i++) {
      out[i * 2] = src[i];
      out[i * 2 + 1] = src[i];
    }
    return out.buffer;
  }

  /** 16bit LE PCM 线性插值重采样。 */
  private static resamplePcm(pcm: ArrayBuffer, fromRate: number, toRate: number,
    channels: number): ArrayBuffer {
    if (fromRate <= 0 || toRate <= 0 || channels <= 0) {
      return new ArrayBuffer(0);
    }
    const src: Int16Array = new Int16Array(pcm);
    const srcFrames: number = Math.floor(src.length / channels);
    const dstFrames: number = Math.floor(srcFrames * toRate / fromRate);
    if (dstFrames <= 0) {
      return new ArrayBuffer(0);
    }
    const out: Int16Array = new Int16Array(dstFrames * channels);
    const step: number = fromRate / toRate;
    for (let frame: number = 0; frame < dstFrames; frame++) {
      const pos: number = frame * step;
      const i0: number = Math.floor(pos);
      const i1: number = Math.min(srcFrames - 1, i0 + 1);
      const frac: number = pos - i0;
      for (let ch: number = 0; ch < channels; ch++) {
        const s0: number = src[i0 * channels + ch];
        const s1: number = src[i1 * channels + ch];
        out[frame * channels + ch] = Math.max(-32768, Math.min(32767,
          Math.round(s0 + (s1 - s0) * frac)));
      }
    }
    return out.buffer;
  }

  /** 合成下一片段（playType 0 仅合成，PCM 经 onData 自渲染播放；
   *  http 引擎：请求→解码→PCM 入队，串行由 ttsHttpTask/ttsSerial 守卫）。 */
  private speakNextTtsPiece(fromOffset: number): void {
    if (!this.ttsMode || !this.wantPlay || this.completed || this.loading || this.ttsSynthInFlight) {
      return;
    }
    let start: number = FqAudioSession.skipWhitespace(this.ttsText, fromOffset);
    let end: number = -1;
    while (start < this.ttsText.length) {
      const pieceEnd: number = FqAudioSession.findPieceEnd(this.ttsText, start,
        this.ttsPieceMaxFor(start), this.ttsPieceHardEndAt(start));
      if (FqAudioSession.hasSpeakableChar(this.ttsText.substring(start, pieceEnd))) {
        end = pieceEnd;
        break;
      }
      // 无可发音字符的片段（如整段仅「……」/引号/标点的独立段）：合成必返空
      // （Edge 服务正常收束但不发任何音频，表现为后端错误 502），直接跳过续下一段
      start = FqAudioSession.skipWhitespace(this.ttsText, pieceEnd);
    }
    if (end < 0) {
      this.ttsSynthDone = true;
      return;
    }
    const piece: string = this.ttsText.substring(start, end);
    this.ttsPieceStart = start;
    this.ttsPieceEnd = end;
    this.ttsPieceFallbackUsed = false;
    this.ttsSynthOffset = end;
    this.ttsPieceBytes = 0;
    this.ttsExpectedSeq = 0;
    this.ttsPendingChunks = [];
    this.ttsSerial += 1;
    this.ttsSynthInFlight = true;
    // 分角色朗读激活：片段引擎按说话人区间路由（角色引擎→旁白）；否则全局引擎/系统
    const httpEngine: FqHttpTtsEngine | null = this.ttsCast !== null
      ? this.castEngineForOffset(this.ttsCast, start)
      : this.currentHttpEngine();
    this.ttsPieceEngineId = httpEngine !== null ? httpEngine.id : '';
    if (httpEngine !== null) {
      this.speakHttpTtsPiece(httpEngine, start, end, piece);
      return;
    }
    const speakExtra: Record<string, Object> = {
      'speed': this.rate,
      'languageContext': 'zh-CN',
      'playType': 0,
      'queueMode': 1,
      'isBackStage': true,
    };
    const speakParams: textToSpeech.SpeakParams = {
      requestId: `fqTts${this.ttsSerial}`,
      extraParams: speakExtra,
    };
    const engine: textToSpeech.TextToSpeechEngine | null = this.ttsEngine;
    if (engine === null) {
      this.ttsSynthInFlight = false;
      return;
    }
    try {
      engine.speak(piece, speakParams);
    } catch (error) {
      this.ttsSynthInFlight = false;
      this.wantPlay = false;
      this.errorMessage = fqErrorMessage(error);
      this.persistHistory();
      this.syncAvPlaybackState(true);
    }
  }

  /** offset 处片段的情绪风格覆盖值（情绪朗读开启 + 引擎声明匹配风格才返回；否则 '' 走引擎默认语气）。 */
  private castStyleForOffset(engine: FqHttpTtsEngine, start: number): string {
    if (!FqVoiceCastStore.getAiConfig().emotionEnabled) {
      return '';
    }
    const run: FqSpeakerRun | null = this.castRunAt(start);
    if (run === null || run.emotion.length === 0) {
      return '';
    }
    const style: string = fqStyleValueForEmotion(engine, run.emotion);
    if (style.length > 0) {
      hilog.info(0x0001, TAG, 'voice cast emotion style engine=%{public}s emotion=%{public}s style=%{public}s',
        engine.id, run.emotion, style);
    }
    return style;
  }

  /** http 引擎合成当前片段（在线朗读）：请求 → 嗅探/解码 → PCM 入队。 */
  private speakHttpTtsPiece(httpEngine: FqHttpTtsEngine, start: number, end: number,
    piece: string): void {
    const serial: number = this.ttsSerial;
    const task: FqHttpTtsTask = new FqHttpTtsTask();
    this.ttsHttpTask = task;
    const styleOverride: string = this.castStyleForOffset(httpEngine, start);
    FqHttpTts.synthesize(httpEngine, piece, this.rate, task, styleOverride)
      .then((audio: FqHttpTtsAudio): void => {
        if (serial !== this.ttsSerial || !this.ttsMode) {
          return;
        }
        this.ttsHttpTask = null;
        this.onHttpTtsPieceReady(serial, start, end, audio);
      })
      .catch((error: BusinessError): void => {
        if (serial !== this.ttsSerial || !this.ttsMode) {
          return;
        }
        this.ttsHttpTask = null;
        const message: string = error.message.length > 0 ? error.message : '在线朗读失败，请稍后重试';
        // 角色引擎配置类错误（缺密钥/鉴权失败等，非瞬态网络错误）：自动回退旁白引擎继续读，
        // 避免对白处中断
        const errObj: Error = error as Error;
        const configError: boolean = !(errObj instanceof FqTtsTransientError);
        if (configError && this.ttsCast !== null && !this.ttsPieceFallbackUsed) {
          const narrator: FqHttpTtsEngine | null = this.castNarratorEngine(this.ttsCast);
          if (narrator !== null && narrator.id !== httpEngine.id) {
            this.ttsPieceFallbackUsed = true;
            this.ttsPieceEngineId = narrator.id;
            this.ttsPieceRetryCount = 0;
            this.ttsPieceRetryAt = 0;
            hilog.warn(0x0001, TAG,
              `cast role engine unusable (${httpEngine.id}) → fallback narrator (${narrator.id}): ${message}`);
            if (!this.ttsCastFallbackNotified) {
              this.ttsCastFallbackNotified = true;
              try {
                promptAction.showToast({
                  message: `角色引擎「${httpEngine.name}」不可用，已回退旁白引擎`,
                  duration: 2500,
                });
              } catch (toastError) {
                // 弹提示失败不影响回退朗读
              }
            }
            this.speakHttpTtsPiece(narrator, start, end, piece);
            return;
          }
        }
        // 网络波动不断读：片段失败先按退避间隔在会话内原位重试（期间已
        // 缓冲音频继续播放），重试耗尽才终止朗读报错。
        if (this.ttsPieceRetryCount < FQ_TTS_PIECE_RETRY_DELAYS_MS.length) {
          const delay: number = FQ_TTS_PIECE_RETRY_DELAYS_MS[this.ttsPieceRetryCount];
          this.ttsPieceRetryCount += 1;
          this.ttsPieceRetryAt = Date.now() + delay;
          hilog.warn(0x0001, TAG,
            `http tts synth failed, retry ${this.ttsPieceRetryCount}/${FQ_TTS_PIECE_RETRY_DELAYS_MS.length} in ${delay}ms: ${message}`);
          return;
        }
        this.ttsPieceRetryAt = 0;
        this.ttsSynthInFlight = false;
        this.wantPlay = false;
        this.errorMessage = message;
        this.persistHistory();
        this.syncAvPlaybackState(true);
        hilog.error(0x0001, TAG, `http tts synth failed: ${message}`);
      });
  }

  /** http 引擎片段就绪：渲染器格式跟随解码结果创建 → 记片段边界 → 入队驱动写泵。 */
  private async onHttpTtsPieceReady(serial: number, start: number, end: number,
    audioIn: FqHttpTtsAudio): Promise<void> {
    let audio: FqHttpTtsAudio = audioIn;
    // 播放中格式突变：渲染器无法热切换（进度映射会断）
    if (this.ttsRenderer !== null
      && (this.ttsRendererRate !== audio.sampleRate || this.ttsRendererChannels !== audio.channels)) {
      if (this.ttsCast === null) {
        this.ttsSynthInFlight = false;
        this.wantPlay = false;
        this.errorMessage = '引擎音频格式中途变化，已停止朗读';
        this.persistHistory();
        this.syncAvPlaybackState(true);
        return;
      }
      // 分角色朗读：角色引擎与旁白引擎格式可能不同，线性重采样/声道转换适配现渲染器
      const adapted: FqHttpTtsAudio | null = this.adaptAudioToRenderer(audio);
      if (adapted === null) {
        this.ttsSynthInFlight = false;
        this.wantPlay = false;
        this.errorMessage = '分角色引擎音频格式无法适配，已停止朗读';
        this.persistHistory();
        this.syncAvPlaybackState(true);
        return;
      }
      audio = adapted;
    }
    const rendererReady: boolean = await this.ensureTtsRenderer(audio.sampleRate, audio.channels);
    if (serial !== this.ttsSerial || !this.ttsMode) {
      return;
    }
    if (!rendererReady) {
      this.ttsSynthInFlight = false;
      this.wantPlay = false;
      this.errorMessage = '离线朗读音频设备初始化失败，请稍后重试';
      this.persistHistory();
      this.syncAvPlaybackState(true);
      return;
    }
    this.ttsPieceRetryCount = 0;
    this.ttsPieceBytes += audio.pcm.byteLength;
    this.ttsQueue.push(audio.pcm);
    this.ttsTotalSynthBytes += this.ttsPieceBytes;
    this.ttsPieceStarts.push(start);
    this.ttsPieceEnds.push(end);
    this.ttsPieceBytesAtEnd.push(this.ttsTotalSynthBytes);
    this.ttsPieceBytes = 0;
    this.ttsSynthInFlight = false;
    this.pumpTtsWrites();
    if (end >= this.ttsText.length) {
      this.ttsSynthDone = true;
      return;
    }
    if (this.wantPlay && !this.completed && this.ttsUnplayedBytes() < this.ttsLookaheadBytes()) {
      this.speakNextTtsPiece(end);
    }
  }

  /** onData：按 sequence 排序后入 PCM 队列并驱动写泵。 */
  private onTtsData(requestId: string, audioData: ArrayBuffer,
    response: textToSpeech.SynthesisResponse): void {
    if (!this.ttsMode || requestId !== `fqTts${this.ttsSerial}`) {
      return;
    }
    const seq: number = response.sequence;
    if (seq === this.ttsExpectedSeq) {
      this.ttsExpectedSeq += 1;
      this.enqueueTtsAudio(audioData);
      while (this.ttsPendingChunks.length > 0) {
        const head: FqTtsAudioChunk = this.ttsPendingChunks[0];
        if (head.seq !== this.ttsExpectedSeq) {
          break;
        }
        this.ttsExpectedSeq += 1;
        this.ttsPendingChunks.shift();
        this.enqueueTtsAudio(head.data);
      }
      return;
    }
    if (seq > this.ttsExpectedSeq) {
      let pos: number = this.ttsPendingChunks.length;
      for (let i: number = 0; i < this.ttsPendingChunks.length; i++) {
        if (this.ttsPendingChunks[i].seq > seq) {
          pos = i;
          break;
        }
      }
      this.ttsPendingChunks.splice(pos, 0, new FqTtsAudioChunk(seq, audioData));
    }
    // seq < expected：重复块，丢弃
  }

  private enqueueTtsAudio(buffer: ArrayBuffer): void {
    this.ttsPieceBytes += buffer.byteLength;
    this.ttsQueue.push(buffer);
    this.pumpTtsWrites();
  }

  /** PCM 写泵：队列 → renderer.write（背压由 write 的 Promise 天然承担）。
   * 渲染器惰性启动：首块 PCM 就绪才 start，播放失败/合成卡住时渲染器
   * 从未空转，不再循环底层脏缓冲出电流音。 */
  private async pumpTtsWrites(): Promise<void> {
    const renderer: audio.AudioRenderer | null = this.ttsRenderer;
    if (renderer === null || this.ttsPumpingFor === renderer) {
      return;
    }
    this.ttsPumpingFor = renderer;
    let startFailed: boolean = false;
    try {
      if (this.ttsQueue.length > 0 && !this.ttsRendererStarted) {
        try {
          await renderer.start();
        } catch (error) {
          // start 失败：与 ensureTtsRenderer 创建失败同口径报错并让位
          const err: BusinessError = error as BusinessError;
          hilog.warn(0x0001, TAG, `start tts renderer failed: ${err.code} ${err.message}`);
          startFailed = true;
        }
        if (this.ttsRenderer !== renderer) {
          // 启动期间管线被 flush：释放让位
          renderer.release().catch((): void => {
          });
          startFailed = true;
        } else if (!startFailed) {
          this.ttsRendererStarted = true;
        }
      }
      if (!startFailed) {
        while (this.ttsRenderer === renderer && this.ttsQueue.length > 0) {
          const buffer: ArrayBuffer = this.ttsQueue[0];
          const written: number = await renderer.write(buffer);
          if (this.ttsQueue.length === 0 || this.ttsQueue[0] !== buffer) {
            continue;
          }
          if (written >= buffer.byteLength) {
            this.ttsQueue.shift();
          } else if (written > 0) {
            this.ttsQueue[0] = buffer.slice(written);
          } else {
            this.ttsQueue.shift();
          }
        }
      }
    } catch (error) {
      // 渲染器已释放/状态异常：静默退出，等下一次 pump
    }
    if (startFailed && this.ttsRenderer === renderer) {
      this.ttsRenderer = null;
      renderer.release().catch((): void => {
      });
      if (this.ttsMode && this.wantPlay) {
        this.wantPlay = false;
        this.errorMessage = '离线朗读音频设备初始化失败，请稍后重试';
        this.persistHistory();
        this.syncAvPlaybackState(true);
      }
    }
    if (this.ttsPumpingFor === renderer) {
      this.ttsPumpingFor = null;
    }
  }

  private onTtsComplete(requestId: string, response: textToSpeech.CompleteResponse): void {
    if (!this.ttsMode || requestId !== `fqTts${this.ttsSerial}`) {
      return;
    }
    // playType 0：仅合成完成（type=0）。记录片段边界，lookahead 预算内继续预合成
    if (response.type !== 0) {
      return;
    }
    // 残留乱序块按序补入（计入本片段）
    for (const chunk of this.ttsPendingChunks) {
      this.ttsPieceBytes += chunk.data.byteLength;
      this.ttsQueue.push(chunk.data);
    }
    this.ttsPendingChunks = [];
    this.ttsTotalSynthBytes += this.ttsPieceBytes;
    this.ttsPieceStarts.push(this.ttsPieceStart);
    this.ttsPieceEnds.push(this.ttsPieceEnd);
    this.ttsPieceBytesAtEnd.push(this.ttsTotalSynthBytes);
    this.ttsPieceBytes = 0;
    this.ttsSynthInFlight = false;
    this.pumpTtsWrites();
    if (this.ttsPieceEnd >= this.ttsText.length) {
      this.ttsSynthDone = true;
      return;
    }
    if (this.wantPlay && !this.completed && this.ttsUnplayedBytes() < this.ttsLookaheadBytes()) {
      this.speakNextTtsPiece(this.ttsPieceEnd);
    }
  }

  /** 渲染器已播字节数（帧数 × 声道数 × 2 字节采样）。 */
  private ttsPlayedBytes(): number {
    const renderer: audio.AudioRenderer | null = this.ttsRenderer;
    if (renderer === null) {
      return 0;
    }
    try {
      const info: audio.AudioTimestampInfo = renderer.getAudioTimestampInfoSync();
      return info.framePos * this.ttsRendererChannels * 2;
    } catch (error) {
      if (!this.ttsTimestampErrLogged) {
        this.ttsTimestampErrLogged = true;
        const err: BusinessError = error as BusinessError;
        hilog.warn(0x0001, TAG, `tts timestamp failed: ${err.code} ${err.message}`);
      }
      return 0;
    }
  }

  /** 已合成未播放字节数（lookahead 预算判据）。 */
  private ttsUnplayedBytes(): number {
    return this.ttsTotalSynthBytes + this.ttsPieceBytes - this.ttsPlayedBytes();
  }

  /** lookahead 预算（字节）：约 90 秒未播音频，按渲染器格式换算（未知回退系统默认）。 */
  private ttsLookaheadBytes(): number {
    if (this.ttsRendererRate > 0 && this.ttsRendererChannels > 0) {
      return this.ttsRendererRate * this.ttsRendererChannels * 2 * FQ_TTS_LOOKAHEAD_SECONDS;
    }
    return FQ_TTS_LOOKAHEAD_BYTES;
  }

  /** 章尾精确判尾容差（字节）：约 20ms 音频（16k 单声道 = 640）。 */
  private ttsEndSlackBytes(): number {
    if (this.ttsRendererRate > 0 && this.ttsRendererChannels > 0) {
      return Math.round(this.ttsRendererRate * this.ttsRendererChannels * 2 * 0.02);
    }
    return 640;
  }

  /** 播放进度 → 片段定位（进度/高亮/章尾判定），tick 驱动。 */
  private updateTtsPlayback(): void {
    const totalBytes: number = this.ttsTotalSynthBytes + this.ttsPieceBytes;
    if (totalBytes <= 0) {
      // 整章无可发音内容（片段全被跳过）：无音频可播，合成流程走完即判章尾
      // 切下一章，否则永久停在「正在朗读」
      if (this.ttsSynthDone && !this.ttsSynthInFlight) {
        this.finishTtsPlayback();
      }
      return;
    }
    const playedBytes: number = this.ttsPlayedBytes();
    let pieceIndex: number = -1;
    for (let i: number = 0; i < this.ttsPieceBytesAtEnd.length; i++) {
      if (playedBytes < this.ttsPieceBytesAtEnd[i]) {
        pieceIndex = i;
        break;
      }
    }
    if (pieceIndex >= 0) {
      const newOffset: number = this.ttsPieceStarts[pieceIndex];
      if (newOffset !== this.ttsOffset) {
        this.ttsOffset = newOffset;
        this.ttsCueText = this.ttsText.substring(this.ttsPieceStarts[pieceIndex],
          this.ttsPieceEnds[pieceIndex]);
        this.updateTtsProgress();
        this.persistHistory();
      }
    } else if (this.ttsSynthDone && !this.ttsSynthInFlight
      && playedBytes >= totalBytes - this.ttsEndSlackBytes()) {
      // 已播完所有已合成音频且合成完毕：章尾（精确判尾：pieceIndex == -1
      // 时 playedBytes 已越过全部片段边界）
      this.ttsEndStallTicks = 0;
      this.finishTtsPlayback();
      return;
    }
    // 停滞兜底：合成已全部完毕、PCM 已全部写入渲染器，但播放位置停滞
    // （部分设备的 framePos 推不到末尾、或时间戳接口异常恒回 0，上面的
    // 精确判尾永远到不了）。连续 2 个 tick（约 1 秒）无推进同样判章尾，
    // 否则离线朗读播完一章后卡住不自动切下一章。
    if (this.ttsSynthDone && !this.ttsSynthInFlight && this.ttsQueue.length === 0) {
      if (playedBytes === this.ttsPlayedAtLastTick) {
        this.ttsEndStallTicks += 1;
      } else {
        this.ttsEndStallTicks = 0;
      }
      if (this.ttsEndStallTicks >= 2) {
        this.ttsEndStallTicks = 0;
        hilog.info(0x0001, TAG,
          `tts end by stall: played=${playedBytes} total=${totalBytes}`);
        this.finishTtsPlayback();
        return;
      }
    } else {
      this.ttsEndStallTicks = 0;
    }
    this.ttsPlayedAtLastTick = playedBytes;
  }

  /** 播放追平后继续预合成（lookahead 预算内）。 */
  private maybeContinueTtsSynth(): void {
    if (!this.ttsMode || !this.wantPlay || this.completed || this.loading
      || this.errorMessage.length > 0) {
      return;
    }
    // 片段失败退避重试到期：原位重读失败片段（不跳段不越过），等待期间
    // 已缓冲音频继续播放。
    if (this.ttsSynthInFlight && this.ttsPieceRetryAt > 0) {
      if (Date.now() < this.ttsPieceRetryAt) {
        return;
      }
      this.ttsPieceRetryAt = 0;
      const httpEngine: FqHttpTtsEngine | null = this.retryEngineFor(this.ttsPieceStart);
      if (httpEngine !== null) {
        const start: number = this.ttsPieceStart;
        const end: number = this.ttsPieceEnd;
        this.speakHttpTtsPiece(httpEngine, start, end, this.ttsText.substring(start, end));
      } else {
        // 引擎被停用/切走：释放合成占用，交回常规续合成路径
        this.ttsSynthInFlight = false;
      }
      return;
    }
    if (this.ttsSynthInFlight || this.ttsSynthDone) {
      return;
    }
    if (this.ttsUnplayedBytes() >= this.ttsLookaheadBytes()) {
      return;
    }
    this.speakNextTtsPiece(this.ttsSynthOffset);
  }

  /** 渲染器播完全章：清管线并进入章尾流程。 */
  private finishTtsPlayback(): void {
    this.flushTtsAudio();
    this.handleTtsChapterEnd();
  }

  /** 清空自渲染管线：作废在途回调、取消在途 http 合成、丢弃队列/片段表、释放渲染器。 */
  private flushTtsAudio(): void {
    this.ttsSerial += 1;
    const httpTask: FqHttpTtsTask | null = this.ttsHttpTask;
    this.ttsHttpTask = null;
    if (httpTask !== null) {
      httpTask.cancel();
    }
    this.ttsQueue = [];
    this.ttsPendingChunks = [];
    this.ttsPieceBytes = 0;
    this.ttsTotalSynthBytes = 0;
    this.ttsPieceStarts = [];
    this.ttsPieceEnds = [];
    this.ttsPieceBytesAtEnd = [];
    this.ttsSynthOffset = 0;
    this.ttsSynthInFlight = false;
    this.ttsSynthDone = false;
    this.ttsPieceRetryCount = 0;
    this.ttsPieceRetryAt = 0;
    this.ttsPieceEngineId = '';
    this.ttsExpectedSeq = 0;
    this.ttsPlayedAtLastTick = 0;
    this.ttsEndStallTicks = 0;
    // 冻结式打断暂停随管线一并作废（管线不在，RESUME 无处投递，标记留着只会误触发）
    this.ttsFrozenByInterrupt = false;
    this.ttsRendererStarted = false;
    this.ttsTimestampErrLogged = false;
    this.ttsRendererRate = 0;
    this.ttsRendererChannels = 1;
    const renderer: audio.AudioRenderer | null = this.ttsRenderer;
    this.ttsRenderer = null;
    if (renderer !== null) {
      renderer.release().catch((): void => {
      });
    }
  }

  /** 创建自渲染 AudioRenderer（16bit 小端 PCM，媒体流；采样率/声道由引擎解码结果决定）。
   *  仅创建不启动：首块 PCM 写入时才惰性 start（pumpTtsWrites），
   *  播放失败/合成卡住时渲染器从未空转，不会循环脏缓冲出电流音。 */
  private async ensureTtsRenderer(sampleRate: number, channels: number): Promise<boolean> {
    if (this.ttsRenderer !== null) {
      return true;
    }
    const samplingRate: audio.AudioSamplingRate | null = FqAudioSession.samplingRateOf(sampleRate);
    const channelMask: audio.AudioChannel | null = FqAudioSession.channelMaskOf(channels);
    if (samplingRate === null || channelMask === null) {
      hilog.warn(0x0001, TAG, `tts renderer unsupported format: ${sampleRate}Hz/${channels}ch`);
      return false;
    }
    const streamInfo: audio.AudioStreamInfo = {
      samplingRate: samplingRate,
      channels: channelMask,
      sampleFormat: audio.AudioSampleFormat.SAMPLE_FORMAT_S16LE,
      encodingType: audio.AudioEncodingType.ENCODING_TYPE_RAW,
    };
    const rendererInfo: audio.AudioRendererInfo = {
      usage: audio.StreamUsage.STREAM_USAGE_MUSIC,
      rendererFlags: 0,
    };
    const options: audio.AudioRendererOptions = {
      streamInfo: streamInfo,
      rendererInfo: rendererInfo,
    };
    let renderer: audio.AudioRenderer;
    try {
      renderer = await audio.createAudioRenderer(options);
    } catch (error) {
      const err: BusinessError = error as BusinessError;
      hilog.warn(0x0001, TAG, `create tts renderer failed: ${err.code} ${err.message}`);
      return false;
    }
    renderer.on('audioInterrupt', (event: audio.InterruptEvent): void => {
      this.onTtsRendererInterrupt(event);
    });
    this.ttsRenderer = renderer;
    this.ttsRendererRate = sampleRate;
    this.ttsRendererChannels = channels;
    this.ttsRendererStarted = false;
    return true;
  }

  /** 采样率 → AudioSamplingRate 枚举（不支持返回 null）。 */
  public static samplingRateOf(sampleRate: number): audio.AudioSamplingRate | null {
    switch (sampleRate) {
      case 8000:
        return audio.AudioSamplingRate.SAMPLE_RATE_8000;
      case 11025:
        return audio.AudioSamplingRate.SAMPLE_RATE_11025;
      case 12000:
        return audio.AudioSamplingRate.SAMPLE_RATE_12000;
      case 16000:
        return audio.AudioSamplingRate.SAMPLE_RATE_16000;
      case 22050:
        return audio.AudioSamplingRate.SAMPLE_RATE_22050;
      case 24000:
        return audio.AudioSamplingRate.SAMPLE_RATE_24000;
      case 32000:
        return audio.AudioSamplingRate.SAMPLE_RATE_32000;
      case 44100:
        return audio.AudioSamplingRate.SAMPLE_RATE_44100;
      case 48000:
        return audio.AudioSamplingRate.SAMPLE_RATE_48000;
      default:
        return null;
    }
  }

  /** 声道数 → AudioChannel 枚举（不支持返回 null）。 */
  public static channelMaskOf(channels: number): audio.AudioChannel | null {
    if (channels === 1) {
      return audio.AudioChannel.CHANNEL_1;
    }
    if (channels === 2) {
      return audio.AudioChannel.CHANNEL_2;
    }
    return null;
  }

  /** 音频焦点被打断（来电/其他应用抢焦点）：
    * PAUSE（临时失焦）冻结式暂停——保留渲染器（RESUME 打断事件只会投递给
    * 收到 PAUSE 的同一渲染器实例），焦点恢复时作废冻结管线重建续播；
    * STOP（永久失焦）不会再有 RESUME，走全量暂停；RESUME 仅冻结态响应。 */
  private onTtsRendererInterrupt(event: audio.InterruptEvent): void {
    if (!this.ttsMode) {
      return;
    }
    if (event.hintType === audio.InterruptHint.INTERRUPT_HINT_PAUSE
      || event.hintType === audio.InterruptHint.INTERRUPT_HINT_STOP) {
      if (!this.wantPlay || this.ttsFrozenByInterrupt) {
        return;
      }
      if (event.hintType === audio.InterruptHint.INTERRUPT_HINT_PAUSE) {
        this.freezeTtsByInterrupt();
      } else {
        this.pause();
      }
      return;
    }
    if (event.hintType === audio.InterruptHint.INTERRUPT_HINT_RESUME
      && this.ttsFrozenByInterrupt) {
      this.resumeTtsFromInterrupt();
    }
  }

  /** 冻结式打断暂停：渲染器保留待 RESUME（冻结期间只是停流，不释放），
   *  仅落暂停态（UI/播控呈现暂停）。合成由 wantPlay 门控自然背压停止，
   *  在途合成落地入队无害（续播时随管线一并作废）。 */
  private freezeTtsByInterrupt(): void {
    this.ttsFrozenByInterrupt = true;
    this.wantPlay = false;
    hilog.info(0x0001, TAG,
      `tts interrupt freeze: offset=${this.ttsOffset}/${this.ttsText.length} played=${this.ttsPlayedBytes()} pieces=${this.ttsPieceStarts.length} inFlight=${this.ttsSynthInFlight}`);
    const renderer: audio.AudioRenderer | null = this.ttsRenderer;
    if (renderer !== null && renderer.state === audio.AudioState.STATE_RUNNING) {
      // SHARE 型打断系统未代停：自暂停兜底（FORCE 型系统已停，非 RUNNING 跳过）
      renderer.pause().catch((): void => {
      });
    }
    this.persistHistory();
    this.syncAvPlaybackState(true);
  }

  /** 解冻续播：不复活冻结渲染器——系统强制打断会作废其底层流/丢弃内缓冲
   *  （后台播放实测 start 成功但无声），改走「手动暂停后再点播放」同路径：
   *  作废冻结管线后从当前朗读位置重新合成起播，保证有声（当前句从头读）。 */
  private resumeTtsFromInterrupt(): void {
    this.ttsFrozenByInterrupt = false;
    hilog.info(0x0001, TAG,
      `tts interrupt resume: offset=${this.ttsOffset}/${this.ttsText.length} completed=${this.completed} loading=${this.loading} err=${this.errorMessage.length}`);
    if (!this.ttsMode || this.completed || this.loading || this.errorMessage.length > 0) {
      return;
    }
    // 打断回调由音频服务派发：回调内同步 release 渲染器有重入风险，延迟重建
    setTimeout((): void => {
      this.flushTtsAudio();
      this.play();
    }, 0);
  }

  /** 冻结态下变更朗读参数（定位/语速/音色/引擎）：冻结缓冲 PCM 已过时，
   *  作废冻结态并落全量暂停，等用户手动续播（新参数从当前进度重新合成）。 */
  private discardTtsFrozen(): void {
    if (!this.ttsFrozenByInterrupt) {
      return;
    }
    this.flushTtsAudio();
    this.persistHistory();
    this.syncAvPlaybackState(true);
  }

  private onTtsError(requestId: string, errorCode: number, errorMessage: string): void {
    if (requestId !== `fqTts${this.ttsSerial}` || !this.ttsMode) {
      return;
    }
    hilog.error(0x0001, TAG, `tts error ${errorCode}: ${errorMessage}`);
    this.flushTtsAudio();
    this.wantPlay = false;
    this.errorMessage = errorMessage.length > 0 ? errorMessage : `离线朗读失败（${errorCode}）`;
    this.persistHistory();
    this.syncAvPlaybackState(true);
  }

  /** 停止合成与自渲染播放并作废在途回调。 */
  private stopTtsSpeak(): void {
    this.ttsSerial += 1;
    this.ttsRestartOffset = -1;
    this.cancelTtsRestartTimer();
    this.flushTtsAudio();
    const engine: textToSpeech.TextToSpeechEngine | null = this.ttsEngine;
    if (engine !== null && engine.isBusy()) {
      engine.stop();
    }
  }

  /** 变速/定位/换音色续读：停合成清管线，onStop（或 600ms 超时兜底）后从 offset 重起。 */
  private restartTtsFrom(offset: number): void {
    this.ttsRestartOffset = offset;
    this.cancelTtsRestartTimer();
    this.flushTtsAudio();
    const engine: textToSpeech.TextToSpeechEngine | null = this.ttsEngine;
    if (engine !== null && engine.isBusy()) {
      engine.stop();
      this.ttsRestartTimer = setTimeout((): void => {
        this.ttsRestartTimer = -1;
        this.runPendingTtsRestart();
      }, 600);
      return;
    }
    this.runPendingTtsRestart();
  }

  /** stop→onStop 续读（无待重启时忽略）。 */
  private runPendingTtsRestart(): void {
    if (this.ttsRestartTimer >= 0) {
      clearTimeout(this.ttsRestartTimer);
      this.ttsRestartTimer = -1;
    }
    const offset: number = this.ttsRestartOffset;
    if (offset < 0) {
      return;
    }
    this.ttsRestartOffset = -1;
    if (!this.ttsMode || !this.wantPlay || this.completed || this.loading) {
      return;
    }
    this.startTtsPipeline(offset);
  }

  private handleTtsChapterEnd(): void {
    hilog.info(0x0001, TAG,
      `tts chapter end: index=${this.index}/${this.chapters.length} auto=${this.autoAdvance}`);
    this.completed = true;
    this.wantPlay = false;
    this.ttsProgress = 1;
    this.ttsCueText = '';
    this.persistHistory();
    this.syncAvPlaybackState(true);
    if (this.consumeChapterSleep()) {
      return;
    }
    if (this.autoAdvance && this.index + 1 < this.chapters.length) {
      this.openChapter(this.index + 1,
        new FqChapterOpenOptions(this.requestedToneId, 0, true, false));
    }
  }

  private updateTtsProgress(): void {
    if (this.ttsText.length === 0) {
      this.ttsProgress = 0;
      return;
    }
    const progress: number = this.ttsOffset / this.ttsText.length;
    this.ttsProgress = Math.min(1, Math.max(0, progress));
  }

  /** 动态加载可选音色（listVoices；force 强刷状态，失败/为空保留静态回退表）。 */
  public refreshTtsVoices(force: boolean): void {
    if (!force && this.ttsVoicesLoaded) {
      return;
    }
    const query: textToSpeech.VoiceQuery = {
      // 时间戳 + 序号全局唯一：hsp 侧对 requestId 去重且记忆跨应用冷启动存活，
      // 固定前缀短序号（fqVoices1）每次冷启动归零重复即被拒（40000 repeated）
      requestId: `${Date.now()}${this.ttsVoicesQuerySerial += 1}`,
      online: 1,
    };
    textToSpeech.listVoices(query)
      .then((list: textToSpeech.VoiceInfo[]): void => {
        if (list.length === 0) {
          hilog.warn(0x0001, TAG, 'listVoices returned empty');
          return;
        }
        this.ttsVoiceInfos = list;
        const voices: FqTtsVoice[] = [];
        for (const info of list) {
          // 仅中文音色（8 劳拉为英语音色，无法朗读中文正文）；EOM 不可用
          if (info.language.indexOf('zh') !== 0 || info.status === 'EOM') {
            continue;
          }
          // 13/0 同为聆小珊（文档不一致）：统一为 0
          const person: number = info.person === 13 ? 0 : info.person;
          const installed: boolean = info.status === undefined || info.status === 'INSTALLED';
          let merged: boolean = false;
          for (let i: number = 0; i < voices.length; i++) {
            if (voices[i].person === person) {
              // 重复音色合并：任一已安装即视为已安装
              if (installed && !voices[i].installed) {
                voices[i] = new FqTtsVoice(person, voices[i].name, voices[i].description, true);
              }
              merged = true;
              break;
            }
          }
          if (merged) {
            continue;
          }
          voices.push(new FqTtsVoice(person, FqAudioSession.ttsVoiceName(person),
            info.description.length > 0 ? info.description : FqAudioSession.ttsVoiceDesc(person),
            installed));
        }
        if (voices.length === 0) {
          return;
        }
        this.ttsVoices = voices;
        this.ttsVoicesLoaded = true;
        this.ttsVoicesFromSystem = true;
      })
      .catch((error: BusinessError): void => {
        // 保留静态回退表
        hilog.error(0x0001, TAG, `listVoices failed: ${error.code} ${error.message}`);
      });
  }

  /** 选离线朗读音色（设置页用：无播放会话也生效，全局持久化）。 */
  public applyTtsVoiceChoice(person: number): void {
    if (this.hasSession) {
      this.selectTtsVoice(person);
      return;
    }
    if (person === this.ttsVoicePerson) {
      return;
    }
    this.ttsVoicePerson = person;
    FqAppSettingsStore.setTtsPerson(person);
  }

  /** 下载未安装音色（系统弹窗确认后下载；@Trace 下载态驱动 UI）。
   * 返回是否已受理（无音色信息时 false）。 */
  public downloadTtsVoice(person: number): boolean {
    if (this.ttsVoiceDownloading >= 0) {
      return true;
    }
    let info: textToSpeech.VoiceInfo | undefined = undefined;
    for (const item of this.ttsVoiceInfos) {
      if (item.person === person || (person === 0 && item.person === 13)) {
        info = item;
        if (item.person === person) {
          break;
        }
      }
    }
    if (info === undefined) {
      return false;
    }
    const params: textToSpeech.VoiceDownload = {
      // 同 listVoices：时间戳 + 序号全局唯一（hsp 对 requestId 去重跨冷启动存活）
      requestId: `${Date.now()}${this.ttsVoiceDownloadSerial += 1}`,
      language: info.language,
      person: info.person,
      style: info.style.length > 0 ? info.style : 'interaction-broadcast',
    };
    this.ttsVoiceDownloading = person;
    this.ttsVoiceDownloadPercent = -1;
    textToSpeech.downloadVoice(params, (error: BusinessError,
      response: textToSpeech.DownloadResponse): void => {
      if (error !== undefined && error !== null) {
        // 1002300010 已下载过：直接标记已安装
        if (error.code === 1002300010) {
          this.markTtsVoiceInstalled(person);
        } else {
          hilog.error(0x0001, TAG,
            `downloadVoice failed person=${person}: ${error.code} ${error.message}`);
        }
        this.resetTtsVoiceDownload();
        return;
      }
      if (response === undefined || response === null) {
        this.resetTtsVoiceDownload();
        return;
      }
      const startCallback: Callback<string> = (_info: string): void => {
        this.ttsVoiceDownloadPercent = -1;
      };
      const progressCallback: Callback<string> = (schedule: string): void => {
        this.ttsVoiceDownloadPercent = FqAudioSession.parseDownloadPercent(schedule);
      };
      const cancelCallback: Callback<string> = (_info: string): void => {
        this.resetTtsVoiceDownload();
      };
      const errorCallback: ErrorCallback<BusinessError> = (err: BusinessError): void => {
        hilog.error(0x0001, TAG,
          `download voice error person=${person}: ${err.code} ${err.message}`);
        this.resetTtsVoiceDownload();
      };
      const completeCallback: Callback<textToSpeech.VoiceInfo> =
        (_voice: textToSpeech.VoiceInfo): void => {
          this.markTtsVoiceInstalled(person);
          this.resetTtsVoiceDownload();
          response.off('start', startCallback);
          response.off('progress', progressCallback);
          response.off('complete', completeCallback);
          response.off('cancel', cancelCallback);
          response.off('error', errorCallback);
        };
      response.on('start', startCallback);
      response.on('progress', progressCallback);
      response.on('complete', completeCallback);
      response.on('cancel', cancelCallback);
      response.on('error', errorCallback);
    });
    return true;
  }

  /** 标记音色已安装（重建数组触发 @Trace 刷新）。 */
  private markTtsVoiceInstalled(person: number): void {
    const voices: FqTtsVoice[] = [];
    for (const voice of this.ttsVoices) {
      voices.push(new FqTtsVoice(voice.person, voice.name, voice.description,
        voice.installed || voice.person === person));
    }
    this.ttsVoices = voices;
  }

  private resetTtsVoiceDownload(): void {
    this.ttsVoiceDownloading = -1;
    this.ttsVoiceDownloadPercent = -1;
  }

  /** 解析下载进度字符串中的首个 0~100 整数（无法解析返回 -1）。 */
  private static parseDownloadPercent(value: string): number {
    let start: number = -1;
    for (let i: number = 0; i < value.length; i++) {
      const isDigit: boolean = value.charCodeAt(i) >= 48 && value.charCodeAt(i) <= 57;
      if (isDigit && start < 0) {
        start = i;
      }
      if (!isDigit && start >= 0) {
        return FqAudioSession.clampPercent(Number(value.substring(start, i)));
      }
    }
    if (start >= 0) {
      return FqAudioSession.clampPercent(Number(value.substring(start)));
    }
    return -1;
  }

  private static clampPercent(value: number): number {
    if (!Number.isFinite(value)) {
      return -1;
    }
    return Math.min(100, Math.max(0, Math.round(value)));
  }

  /** 朗读估算总时长（秒）：有效字数 / (语速 × 基准 4.5 字/秒)；仅 AVSession 展示用。 */
  private static estimateTtsDurationSec(text: string, rate: number): number {
    const charCount: number = text.replace(/\s+/g, '').length;
    if (charCount === 0) {
      return 0;
    }
    const effectiveRate: number = rate > 0 ? rate : 1;
    return Math.max(1, Math.round(charCount / (4.5 * effectiveRate)));
  }

  private shutdownTtsEngine(): void {
    const engine: textToSpeech.TextToSpeechEngine | null = this.ttsEngine;
    this.ttsEngine = null;
    this.ttsEnginePerson = -1;
    if (engine !== null) {
      try {
        engine.shutdown();
      } catch (error) {
        // 忽略关闭异常
      }
    }
  }

  private cancelTtsRestartTimer(): void {
    if (this.ttsRestartTimer >= 0) {
      clearTimeout(this.ttsRestartTimer);
      this.ttsRestartTimer = -1;
    }
  }

  /** 跳过 offset 起的空白字符。 */
  private static skipWhitespace(text: string, offset: number): number {
    let index: number = offset;
    if (index < 0) {
      index = 0;
    }
    while (index < text.length) {
      const code: number = text.charCodeAt(index);
      if (code !== 32 && code !== 10 && code !== 13 && code !== 9 && code !== 0x3000) {
        break;
      }
      index += 1;
    }
    return index;
  }

  /** 片段是否含可发音字符（字母/数字/汉字/假名/谚文等；纯标点/省略号段返回 false，
   * TTS 服务对此类片段不产音频，需跳过不合成）。 */
  private static hasSpeakableChar(text: string): boolean {
    for (let i: number = 0; i < text.length; i++) {
      const code: number = text.charCodeAt(i);
      if ((code >= 0x41 && code <= 0x5A) || (code >= 0x61 && code <= 0x7A)
        || (code >= 0x30 && code <= 0x39)
        || (code >= 0xC0 && code <= 0x24F)
        || (code >= 0x370 && code <= 0x4FF)
        || (code >= 0x4E00 && code <= 0x9FFF)
        || (code >= 0x3400 && code <= 0x4DBF)
        || (code >= 0x3040 && code <= 0x31FF)
        || (code >= 0xAC00 && code <= 0xD7AF)
        || (code >= 0xFF10 && code <= 0xFF19)
        || (code >= 0xFF21 && code <= 0xFF3A)
        || (code >= 0xFF41 && code <= 0xFF5A)) {
        return true;
      }
    }
    return false;
  }

  /** 片段窗口内最后一个句读断点（换行即段界；无句读 1.5 倍扩找再硬切）。
   *  hardEnd > start 时为强制上界（分角色说话人区间终点），limit/extended 均不越过。 */
  private static findPieceEnd(text: string, start: number, pieceMax: number,
    hardEnd: number = -1): number {
    const textEnd: number = hardEnd > start && hardEnd <= text.length ? hardEnd : text.length;
    const limit: number = Math.min(textEnd, start + pieceMax);
    let end: number = -1;
    for (let i: number = start + 1; i < limit; i++) {
      const ch: string = text.charAt(i);
      if (ch === '\n') {
        return i;
      }
      if (FqAudioSession.isTtsBreakChar(ch)) {
        let j: number = i + 1;
        // 断点后闭合引号跟随
        while (j < limit && FqAudioSession.isTtsCloseQuote(text.charAt(j))) {
          j += 1;
        }
        end = j;
      }
    }
    if (end > start) {
      return end;
    }
    if (limit >= textEnd) {
      return textEnd;
    }
    // 窗口内无句读：1.5 倍扩找
    const extended: number = Math.min(textEnd, start + Math.floor(pieceMax * 1.5));
    for (let i: number = limit; i < extended; i++) {
      const ch: string = text.charAt(i);
      if (ch === '\n' || FqAudioSession.isTtsBreakChar(ch)) {
        return i;
      }
    }
    return extended;
  }

  private static isTtsBreakChar(ch: string): boolean {
    return ch === '。' || ch === '！' || ch === '？' || ch === '；' || ch === '!' || ch === '?';
  }

  private static isTtsCloseQuote(ch: string): boolean {
    return ch === '”' || ch === '』' || ch === '」' || ch === '"' || ch === '’';
  }

  /** 音色显示名（设置页入口右侧文案用，公开静态）。 */
  public static ttsVoiceName(person: number): string {
    if (person === 21) {
      return '凌飞哲';
    }
    if (person === 8) {
      return '劳拉';
    }
    return '聆小珊';
  }

  private static ttsVoiceDesc(person: number): string {
    if (person === 21) {
      return '男声';
    }
    if (person === 8) {
      return '英语女声';
    }
    return '女声';
  }

  /** listVoices 不可用时的静态音色表。 */
  private static fallbackTtsVoices(): FqTtsVoice[] {
    const voices: FqTtsVoice[] = [];
    voices.push(new FqTtsVoice(0, '聆小珊', '女声', true));
    voices.push(new FqTtsVoice(21, '凌飞哲', '男声（需在系统下载音色）', false));
    return voices;
  }

  // ---------------------------------------------------------------------------
  // 内部：取源 / 装饰 / 定时
  // ---------------------------------------------------------------------------

  private async fetchSource(itemId: string, toneId: string,
    gen: number): Promise<FqAudioSource> {
    // 书源听书：取源直接问外部提供者（无音色/离线缓存概念）
    if (this.externalProvider !== null) {
      return await this.externalProvider(itemId);
    }
    // 离线优先：该章当前音色已缓存直接回本地文件（durationSec 由引擎 prepare 后补全）
    const cachedPath: string | null = FqAudioCacheStore.cachedFilePath(this.bookId, itemId, toneId);
    if (cachedPath !== null) {
      return new FqAudioSource(itemId, `file://${cachedPath}`, toneId, 0);
    }
    const backend: FqBackend = FqBackend.get();
    try {
      return await backend.audioChapterSource(this.bookId, itemId, toneId);
    } catch (error) {
      const message: string = fqErrorMessage(error);
      if (!message.includes('NO_THIS_TONE')) {
        throw new Error(message);
      }
      // 纯 TTS 书无默认音色：等待音色表就绪后取首个可用音色重试一次。
      // 回退只改实际播放音色（toneId 驱动界面展示/字幕/下载），
      // requestedToneId（用户所选）保持不变：下一章仍按用户选择取源。
      const fallback: string | null = await this.awaitSelectableTone(gen);
      if (fallback === null || gen !== this.generation) {
        throw new Error(message);
      }
      this.toneId = fallback;
      const fallbackCached: string | null =
        FqAudioCacheStore.cachedFilePath(this.bookId, itemId, fallback);
      if (fallbackCached !== null) {
        return new FqAudioSource(itemId, `file://${fallbackCached}`, fallback, 0);
      }
      return await backend.audioChapterSource(this.bookId, itemId, fallback);
    }
  }

  private async awaitSelectableTone(gen: number): Promise<string | null> {
    const immediate: string | null = this.firstSelectableTone();
    if (immediate !== null) {
      return immediate;
    }
    const pending: Promise<FqAudioToneSet> | null = this.tonesPromise;
    if (pending === null) {
      return null;
    }
    await pending;
    if (gen !== this.generation) {
      return null;
    }
    const fromTones: string | null = this.firstSelectableTone();
    if (fromTones !== null) {
      return fromTones;
    }
    const voicesPending: Promise<FqAudioVoice[]> | null = this.voicesPromise;
    if (voicesPending !== null) {
      await voicesPending;
      if (gen !== this.generation) {
        return null;
      }
    }
    return this.firstSelectableTone();
  }

  private firstSelectableTone(): string | null {
    for (const tone of this.toneSet.ttsTones) {
      if (tone.id.trim().length > 0) {
        return tone.id;
      }
    }
    for (const tone of this.toneSet.narratorTones) {
      if (tone.id.trim().length > 0) {
        return tone.id;
      }
    }
    for (const voice of this.voices) {
      const id: string = voice.id.trim();
      if (id.length > 0 && id !== '0') {
        return voice.id;
      }
    }
    return null;
  }

  // ---------------------------------------------------------------------------
  // 声音设置面板可选项（fqapp _onlineOptions / _selectableTone / _ttsBookId）
  // ---------------------------------------------------------------------------

  /** fqapp _ttsBookId：固定录音需关联小说才可智能朗读，否则 null。 */
  public ttsTargetId(): string | null {
    if (!this.toneSet.hasFixedTone) {
      return this.bookId;
    }
    const related: FqRelatedWork | null = this.toneSet.relatedNovel;
    if (related !== null && related.id.length > 0 && related.id !== this.bookId) {
      return related.id;
    }
    return null;
  }

  /** 声音设置-智能朗读可选项：/tones tts 优先，空则回退 detail CSV voices。 */
  public onlineToneOptions(): FqAudioTone[] {
    const target: string | null = this.ttsTargetId();
    if (target === null) {
      return [];
    }
    const narratorIds: string[] = [];
    for (const tone of this.toneSet.narratorTones) {
      narratorIds.push(tone.id);
    }
    const offlineIds: string[] = [];
    for (const tone of this.toneSet.offlineTones) {
      offlineIds.push(tone.id);
    }
    const options: FqAudioTone[] = [];
    const seen: string[] = [];
    for (const tone of fqUniqueTones(this.toneSet.ttsTones)) {
      if (this.selectableToneId(tone.id, narratorIds, offlineIds) && !seen.includes(tone.id)) {
        seen.push(tone.id);
        options.push(tone);
      }
    }
    if (options.length > 0) {
      return options;
    }
    for (const voice of this.voices) {
      if (this.selectableToneId(voice.id, narratorIds, offlineIds) && !seen.includes(voice.id)) {
        seen.push(voice.id);
        options.push(new FqAudioTone(voice.id, voice.label, '', '', '', false));
      }
    }
    return options;
  }

  private selectableToneId(toneId: string, narratorIds: string[], offlineIds: string[]): boolean {
    const id: string = toneId.trim();
    return id.length > 0 && id !== '0' && !narratorIds.includes(id) && !offlineIds.includes(id);
  }

  /** 音色表 / CSV voices / 相关作品 / 播控封面（后台装饰，失败容忍；decGen 与章节装载解耦）。 */
  private loadDecorations(decGen: number): void {
    const backend: FqBackend = FqBackend.get();
    const tonesPromise: Promise<FqAudioToneSet> = backend.audioTones(this.bookId)
      .then((toneSet: FqAudioToneSet): FqAudioToneSet => {
        hilog.info(0x0001, TAG, `tones book=${this.bookId} tts=${toneSet.ttsTones.length}`
          + ` narrator=${toneSet.narratorTones.length} offline=${toneSet.offlineTones.length}`
          + ` genre=${toneSet.genreType} related=${toneSet.relatedNovel !== null}`);
        if (decGen === this.decorationsGeneration) {
          this.toneSet = toneSet;
          this.applyVoices(decGen);
        }
        return toneSet;
      })
      .catch((error: BusinessError): FqAudioToneSet => {
        hilog.info(0x0001, TAG, `tones failed book=${this.bookId}: ${fqErrorMessage(error)}`);
        return fqEmptyToneSet();
      });
    this.tonesPromise = tonesPromise;
    const voicesPromise: Promise<FqAudioVoice[]> = backend.audioVoices(this.bookId)
      .then((list: FqAudioVoice[]): FqAudioVoice[] => {
        const ids: string[] = [];
        for (const voice of list) {
          ids.push(voice.id);
        }
        hilog.info(0x0001, TAG, `voices book=${this.bookId} csv=[${ids.join(',')}]`);
        if (decGen === this.decorationsGeneration) {
          this.rawVoices = list;
          this.applyVoices(decGen);
        }
        return list;
      })
      .catch((): FqAudioVoice[] => fqDefaultVoices());
    this.voicesPromise = voicesPromise;
    backend.relatedWorks(this.bookId)
      .then((works: FqRelatedWork[]): void => {
        if (decGen === this.decorationsGeneration) {
          this.relatedWorks = works;
        }
      })
      .catch((): void => {
      });
    this.loadCoverPixel(decGen);
  }

  /** /tones 真实音色名覆盖 CSV 占位标签后落到 voices。 */
  private applyVoices(decGen: number): void {
    if (decGen !== this.decorationsGeneration) {
      return;
    }
    this.voices = fqMergeToneVoices(this.toneSet, this.rawVoices);
  }

  private loadExcerpt(gen: number, itemId: string): void {
    FqBackend.get().chapterSummaries(this.bookId, [itemId])
      .then((map: Map<string, string>): void => {
        if (gen !== this.generation || this.itemId !== itemId) {
          return;
        }
        const text: string | undefined = map.get(itemId);
        this.excerpt = text !== undefined ? text : '';
      })
      .catch((): void => {
      });
  }

  private loadSubtitles(gen: number, itemId: string, toneId: string): void {
    FqBackend.get().chapterTimeline(itemId, toneId)
      .then((track: FqSubtitleTrack): void => {
        if (gen !== this.generation || this.itemId !== itemId) {
          return;
        }
        this.subtitleTrack = track;
      })
      .catch((): void => {
      });
  }

  /** 500ms 轮询：位置、睡眠倒计时、AVSession/历史节流同步。 */
  private startTick(): void {
    if (this.tickTimer >= 0) {
      return;
    }
    this.tickTimer = setInterval((): void => {
      this.tick();
    }, 500);
  }

  private tick(): void {
    if (!this.hasSession) {
      return;
    }
    // 设置开关：后台播放关闭时停长时任务 + 销毁 AVSession（无法后台播放，无胶囊/播控中心通知）
    if (!FqAppSettingsStore.isBackgroundAudio()) {
      if (this.bgStarted) {
        this.stopBackgroundTask();
      }
      this.teardownAvSession();
    } else {
      this.ensureAvSession();
      this.syncBackgroundPlayMode();
    }
    const now: number = Date.now();
    if (this.engine.isPlaying) {
      // 兜底：任何路径进入播放态都确保持有长时任务（startBackgroundTask 内部去重）
      this.startBackgroundTask();
      this.positionSec = this.engine.positionSec;
      const duration: number = this.engine.durationSec;
      if (duration > 0 && Math.abs(duration - this.durationSec) > 0.5) {
        this.durationSec = duration;
      }
    }
    const ttsActive: boolean = this.ttsMode && this.wantPlay && !this.completed && !this.loading
      && this.errorMessage.length === 0;
    if (ttsActive) {
      // 朗读中同样需要长时任务兜底（息屏/后台续读）
      this.startBackgroundTask();
      // 自渲染播放位置推进（进度/高亮/章尾）与 lookahead 预合成续投
      this.updateTtsPlayback();
      this.maybeContinueTtsSynth();
    }
    if (this.sleepDeadline > 0) {
      const remainSec: number = (this.sleepDeadline - now) / 1000;
      this.sleepRemainingSec = Math.max(0, Math.ceil(remainSec));
      if (remainSec <= 0) {
        this.sleepDeadline = 0;
        this.sleepRemainingSec = -1;
        this.sleepMinutesChoice = 0;
        this.pause();
      }
    }
    if (now - this.lastAvSyncAt >= 1000) {
      this.syncAvPlaybackState(false);
    }
    if ((this.engine.isPlaying || ttsActive) && now - this.lastHistorySaveAt >= 5000) {
      this.lastHistorySaveAt = now;
      this.persistHistory(false);
    }
    // 播放中累计今日已读时长（每 10 次 tick = 5 秒落一次）
    if (this.engine.isPlaying || ttsActive) {
      this.statPlayingTicks += 1;
      if (this.statPlayingTicks >= 10) {
        this.statPlayingTicks = 0;
        FqReadStatsStore.addBookSeconds(this.bookId, 5,
          this.tab === '听书' ? 'audio' : 'book', this.title, this.cover);
      }
    } else {
      this.statPlayingTicks = 0;
    }
  }

  private handleChapterEnd(): void {
    if (!this.hasSession || this.completed) {
      return;
    }
    this.completed = true;
    this.positionSec = this.durationSec;
    this.persistHistory();
    this.syncAvPlaybackState(true);
    if (this.consumeChapterSleep()) {
      this.wantPlay = false;
      return;
    }
    if (this.autoAdvance && this.index + 1 < this.chapters.length) {
      this.openChapter(this.index + 1,
        new FqChapterOpenOptions(this.requestedToneId, 0, true, false));
    } else {
      this.wantPlay = false;
    }
  }

  private persistHistory(notify: boolean = true): void {
    if (this.noPersist) {
      return;
    }
    if (!this.hasSession || this.bookId.length === 0 || this.chapters.length === 0) {
      return;
    }
    // 离线朗读：秒级位置无意义，写 0 + mode='tts'（章节进度与在线共享）
    const positionSec: number = this.ttsMode ? 0 : this.positionSec;
    const durationSec: number = this.ttsMode ? 0 : this.durationSec;
    const chapter: FqChapter | undefined = this.chapters[this.index];
    FqAudioHistory.put(new FqListenRecord(this.bookId, this.index, positionSec,
      durationSec, this.requestedToneId, this.rate, this.completed, this.title, this.cover,
      this.ttsMode ? 'tts' : 'online', Date.now(), this.currentListenCueText(),
      chapter !== undefined ? chapter.itemId : ''), notify);
  }

  /** 听书→阅读同步锚点：当前播放/朗读位置附近的正文片段（≤40 字符）。 */
  private currentListenCueText(): string {
    if (this.ttsMode) {
      // 离线朗读：ttsOffset 即当前朗读字符位（ttsText 为同源归一化正文）
      const rest: string = this.ttsText.length > this.ttsOffset
        ? this.ttsText.substring(this.ttsOffset) : '';
      return FqAudioSession.clipCueText(rest);
    }
    if (this.positionSec <= 0 || this.subtitleTrack.isEmpty) {
      return '';
    }
    const cueIndex: number = this.subtitleTrack.indexAt(this.positionSec * 1000);
    if (cueIndex < 0) {
      return '';
    }
    return FqAudioSession.clipCueText(this.subtitleTrack.cues[cueIndex].text);
  }

  private static clipCueText(text: string): string {
    const trimmed: string = text.trim();
    return trimmed.length > 40 ? trimmed.substring(0, 40) : trimmed;
  }

  /** 真人讲书目录对位：核心标题 → 序号 → 原下标。 */
  private narratorChapterIndex(chapters: FqChapter[]): number {
    const current: FqChapter | undefined = this.chapters[this.index];
    if (current === undefined) {
      return 0;
    }
    const want: string = FqAudioSession.chapterCore(current.title);
    if (want.length > 0) {
      for (let i: number = 0; i < chapters.length; i++) {
        if (FqAudioSession.chapterCore(chapters[i].title) === want) {
          return i;
        }
      }
    }
    const ordinal: number | null = FqAudioSession.chapterOrdinal(current.title);
    if (ordinal !== null) {
      for (let i: number = 0; i < chapters.length; i++) {
        if (FqAudioSession.chapterOrdinal(chapters[i].title) === ordinal) {
          return i;
        }
      }
    }
    return this.index < chapters.length ? this.index : 0;
  }

  /** `第一章合着…` / `001 合着…` → `合着…`。 */
  private static chapterCore(title: string): string {
    return title.trim()
      .replace(new RegExp('^(?:第\\s*[0-9零一二三四五六七八九十百千]+\\s*[章节集回话]?|\\d+)'
        + '\\s*[、.，,：:·\\-]?\\s*'), '')
      .trim();
  }

  /** 标题携带的首个数字序号（无数字 null）。 */
  private static chapterOrdinal(title: string): number | null {
    const match: RegExpExecArray | null = new RegExp('\\d+').exec(title);
    if (match === null) {
      return null;
    }
    const value: number = Number(match[0]);
    return Number.isFinite(value) ? value : null;
  }

  // ---------------------------------------------------------------------------
  // AVSession / 后台长时任务
  // ---------------------------------------------------------------------------

  private ensureAvSession(): void {
    if (this.avSessionValue !== null || this.avCreating || this.context === null) {
      return;
    }
    // 设置开关：后台播放关闭时不创建 AVSession（无胶囊/播控中心通知）
    if (!FqAppSettingsStore.isBackgroundAudio()) {
      return;
    }
    this.avCreating = true;
    const epoch: number = this.avEpoch;
    const context: common.UIAbilityContext = this.context;
    avSession.createAVSession(context, 'FqListen', 'audio')
      .then((session: avSession.AVSession): void => {
        this.avCreating = false;
        if (epoch !== this.avEpoch) {
          // teardown 已作废本次创建：立即销毁防泄漏（先 deactivate 再 destroy）
          session.deactivate().catch((error: BusinessError): void => {
            hilog.warn(0x0001, TAG, `AVSession deactivate failed (stale): ${error.message}`);
          }).then((): Promise<void> => session.destroy()).catch((error: BusinessError): void => {
            hilog.warn(0x0001, TAG, `AVSession destroy failed (stale): ${error.message}`);
          });
          return;
        }
        this.avSessionValue = session;
        session.on('play', (): void => {
          hilog.info(0x0001, TAG, 'AVSession cmd: play');
          this.play();
        });
        session.on('pause', (): void => {
          hilog.info(0x0001, TAG, 'AVSession cmd: pause');
          this.pause();
        });
        session.on('playNext', (): void => {
          hilog.info(0x0001, TAG, 'AVSession cmd: playNext');
          this.next();
        });
        session.on('playPrevious', (): void => {
          hilog.info(0x0001, TAG, 'AVSession cmd: playPrevious');
          this.previous();
        });
        session.on('stop', (): void => {
          hilog.info(0x0001, TAG, 'AVSession cmd: stop');
          this.close();
        });
        session.on('seek', (time: number): void => {
          hilog.info(0x0001, TAG, `AVSession cmd: seek ${time}`);
          this.seekTo(time / 1000);
        });
        this.syncAvMetadata();
        this.syncAvPlaybackState(true);
        this.bgPlayModeApplied = undefined;
        this.syncBackgroundPlayMode();
        session.activate().catch((error: BusinessError): void => {
          hilog.warn(0x0001, TAG, `AVSession activate failed: ${error.message}`);
        });
      })
      .catch((error: BusinessError): void => {
        this.avCreating = false;
        const created: avSession.AVSession | null =
          epoch === this.avEpoch ? this.avSessionValue : null;
        this.avSessionValue = null;
        if (created !== null) {
          // 创建成功但注册链路异常：销毁防泄漏
          created.deactivate().catch((): void => {
          }).then((): Promise<void> => created.destroy()).catch((): void => {
          });
        } else {
          hilog.warn(0x0001, TAG, `AVSession create failed: ${error.message}`);
        }
      });
  }

  /** 销毁 AVSession（关闭后台播放/close：无胶囊/播控中心通知）。 */
  private teardownAvSession(): void {
    this.avEpoch += 1;
    this.avCreating = false;
    const session: avSession.AVSession | null = this.avSessionValue;
    this.avSessionValue = null;
    this.bgPlayModeApplied = undefined;
    if (session !== null) {
      // deactivate 失败也必须 destroy：泄漏会永久阻塞本应用后续 create（session is existed）
      session.deactivate().catch((error: BusinessError): void => {
        hilog.warn(0x0001, TAG, `AVSession deactivate failed: ${error.message}`);
      }).then((): Promise<void> => session.destroy()).catch((error: BusinessError): void => {
        hilog.warn(0x0001, TAG, `AVSession destroy failed: ${error.message}`);
      });
    }
    this.coverPixel = null;
    this.coverPixelUrl = '';
  }

  private syncAvMetadata(): void {
    const session: avSession.AVSession | null = this.avSessionValue;
    if (session === null) {
      return;
    }
    const chapter: FqChapter | undefined = this.chapters[this.index];
    const meta: avSession.AVMetadata = {
      assetId: `${this.bookId}:${this.itemId}:${this.toneId}`,
      title: this.title,
      artist: chapter !== undefined ? chapter.title : '',
      duration: Math.round((this.ttsMode ? this.ttsEstimatedDurationSec : this.durationSec) * 1000),
    };
    if (this.coverPixel !== null && this.coverPixelUrl === this.cover) {
      meta.mediaImage = this.coverPixel;
    }
    session.setAVMetadata(meta).catch((): void => {
    });
  }

  private syncAvPlaybackState(force: boolean): void {
    const session: avSession.AVSession | null = this.avSessionValue;
    if (session === null) {
      return;
    }
    const now: number = Date.now();
    if (!force && now - this.lastAvSyncAt < 1000) {
      return;
    }
    this.lastAvSyncAt = now;
    let state: avSession.PlaybackState = avSession.PlaybackState.PLAYBACK_STATE_PAUSE;
    if (this.completed) {
      state = avSession.PlaybackState.PLAYBACK_STATE_COMPLETED;
    } else if (this.wantPlay) {
      state = avSession.PlaybackState.PLAYBACK_STATE_PLAY;
    }
    const playback: avSession.AVPlaybackState = {
      state: state,
      speed: this.rate,
      position: {
        elapsedTime: Math.round((this.ttsMode
          ? this.ttsProgress * this.ttsEstimatedDurationSec
          : this.positionSec) * 1000),
        updateTime: now,
      },
    };
    session.setAVPlaybackState(playback).catch((): void => {
    });
  }

  /** 拉取封面 → PixelMap（AVSession mediaImage；decGen 与章节装载解耦）。 */
  private loadCoverPixel(decGen: number): void {
    const url: string = this.cover;
    if (url.length === 0 || url === this.coverPixelUrl) {
      return;
    }
    if (url.startsWith('file://')) {
      // 本地书封面（沙箱 file URI）：直接解码，不走 http
      try {
        const localSource: image.ImageSource = image.createImageSource(url);
        localSource.createPixelMap()
          .then((pixel: image.PixelMap): void => {
            if (decGen !== this.decorationsGeneration) {
              return;
            }
            this.coverPixel = pixel;
            this.coverPixelUrl = url;
            this.syncAvMetadata();
          })
          .catch((): void => {
          });
      } catch (error) {
        // 沙箱 URI 解码失败：无封面像素（播控不显示封面）
      }
      return;
    }
    const client: http.HttpRequest = http.createHttp();
    client.request(url, {
      expectDataType: http.HttpDataType.ARRAY_BUFFER,
      usingCache: true,
      connectTimeout: 10000,
      readTimeout: 15000,
    })
      .then((response: http.HttpResponse): Promise<image.PixelMap> => {
        if (decGen !== this.decorationsGeneration) {
          return Promise.reject(new Error('stale'));
        }
        if (response.responseCode < 200 || response.responseCode >= 300
          || !(response.result instanceof ArrayBuffer)) {
          return Promise.reject(new Error(`cover fetch failed: ${response.responseCode}`));
        }
        const source: image.ImageSource = image.createImageSource(response.result);
        return source.createPixelMap();
      })
      .then((pixel: image.PixelMap): void => {
        if (decGen !== this.decorationsGeneration) {
          return;
        }
        this.coverPixel = pixel;
        this.coverPixelUrl = url;
        this.syncAvMetadata();
      })
      .catch((): void => {
        client.destroy();
      });
  }

  /** AVSession 后台播放模式随设置开关：开=允许后台播放，关=禁止（后台被系统停止）。 */
  private syncBackgroundPlayMode(): void {
    const session: avSession.AVSession | null = this.avSessionValue;
    if (session === null) {
      return;
    }
    const enabled: boolean = FqAppSettingsStore.isBackgroundAudio();
    if (this.bgPlayModeApplied === enabled) {
      return;
    }
    this.bgPlayModeApplied = enabled;
    session.setBackgroundPlayMode(enabled
      ? avSession.BackgroundPlayMode.ENABLE_BACKGROUND_PLAY
      : avSession.BackgroundPlayMode.DISABLE_BACKGROUND_PLAY).catch((): void => {
      });
  }

  /** 后台长时任务（audioPlayback：应用级引用计数共享，首个引用申请，release 释放）。 */
  private startBackgroundTask(): void {
    // 设置开关：关闭后台播放后不再申请长时任务（无法后台播放）
    if (!FqAppSettingsStore.isBackgroundAudio()) {
      return;
    }
    if (this.bgStarted || this.context === null) {
      return;
    }
    this.bgStarted = true;
    FqMediaBgTask.acquire(this.context);
  }

  private stopBackgroundTask(): void {
    if (!this.bgStarted) {
      return;
    }
    this.bgStarted = false;
    FqMediaBgTask.release();
  }
}

export const fqAudioSession: FqAudioSession = new FqAudioSession();
