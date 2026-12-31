/**
 * TTS 引擎仓库：httpTTS 在线朗读引擎列表的持久化（preferences 单 JSON 文档）。
 *
 * - 引擎 id 由 url+method+body 哈希生成（FqHttpTtsEngine.stableId），
 *   同配置重复导入去重替换；
 * - 删除/停用正在使用的引擎时由调用方（FqAudioSession/页面）回退系统朗读；
 * - 数据版本走 fqStoreBus.ttsEngineVersion（跨页实时刷新）；
 * - 备份恢复走 mergeEngines（按 id 合并，备份覆盖同 id），见 FqLibraryBackup。
 */

import preferences from '@ohos.data.preferences';
import { common } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { fqAsArray, fqAsRecord } from './FqJson';
import { fqStoreBus } from './FqStoreBus';
import { FqHttpTtsEngine, FQ_TTS_BUILTIN_EDGE_VOICES,
  FQ_TTS_BUILTIN_EDGE_MULTILINGUAL_VOICES, fqTtsBuiltinEdgeEngine,
  fqTtsBuiltinEdgeId, fqTtsVoiceGenderClamp, fqTtsVoiceAgeClamp, fqTtsVoiceTagsClamp,
  FqTtsStyleOption } from './FqHttpTts';

const FQ_TTS_ENGINE_STORE_NAME: string = 'fq_tts_engines';
const FQ_TTS_ENGINE_KEY_DOC: string = 'doc_v1';
/** 内置 Edge 引擎播种标记 key（置位后不再自动补种，删除后靠「恢复内置」找补）。 */
const FQ_TTS_ENGINE_KEY_BUILTIN_SEEDED: string = 'builtin_edge_seeded_v1';
/** 内置 Edge 多语言音色补种标记 key（1.3.6 后期新增，老安装一次性补齐）。 */
const FQ_TTS_ENGINE_KEY_MULTILINGUAL_SEEDED: string = 'builtin_edge_multilingual_seeded_v1';
/** 引擎数量上限。 */
const FQ_TTS_ENGINE_MAX: number = 50;

export class FqTtsEngineStore {
  private static pref: preferences.Preferences | null = null;
  private static engines: FqHttpTtsEngine[] = [];

  public static init(context: common.Context): void {
    if (FqTtsEngineStore.pref !== null) {
      return;
    }
    try {
      FqTtsEngineStore.pref =
        preferences.getPreferencesSync(context, { name: FQ_TTS_ENGINE_STORE_NAME });
    } catch (error) {
      FqTtsEngineStore.pref = null;
      return;
    }
    FqTtsEngineStore.loadDoc();
    FqTtsEngineStore.seedBuiltinEdgeOnce();
    FqTtsEngineStore.seedBuiltinEdgeMultilingualOnce();
    FqTtsEngineStore.syncBuiltinEdgeMetadata();
  }

  /** 内置 Edge 引擎补全音色元数据（老安装已播种但缺 age/tags 等：仅补空字段，不覆盖用户自定义）。 */
  private static syncBuiltinEdgeMetadata(): void {
    let changed: boolean = false;
    for (const voice of FQ_TTS_BUILTIN_EDGE_VOICES) {
      const id: string = fqTtsBuiltinEdgeId(voice);
      for (let index: number = 0; index < FqTtsEngineStore.engines.length; index++) {
        const engine: FqHttpTtsEngine = FqTtsEngineStore.engines[index];
        if (engine.id !== id) {
          continue;
        }
        const gender: string = engine.voiceGender.length > 0 ? engine.voiceGender : voice.gender;
        const age: string = engine.voiceAge.length > 0 ? engine.voiceAge : voice.age;
        const tags: string[] = engine.voiceTags.length > 0 ? engine.voiceTags : voice.tags;
        if (gender === engine.voiceGender && age === engine.voiceAge
          && tags.length === engine.voiceTags.length) {
          break;
        }
        FqTtsEngineStore.engines[index] =
          FqTtsEngineStore.cloneWithVoiceProfile(engine, gender, age, tags);
        changed = true;
        break;
      }
    }
    if (changed) {
      FqTtsEngineStore.persist();
    }
  }

  private static loadDoc(): void {
    const pref: preferences.Preferences | null = FqTtsEngineStore.pref;
    if (pref === null) {
      return;
    }
    let text: string = '';
    try {
      const raw: preferences.ValueType = pref.getSync(FQ_TTS_ENGINE_KEY_DOC, '');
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
        const rec: Record<string, Object> | null = fqAsRecord(item);
        if (rec === null) {
          continue;
        }
        const engine: FqHttpTtsEngine | null = FqHttpTtsEngine.fromRecord(rec);
        if (engine === null || seen.has(engine.id)) {
          continue;
        }
        seen.add(engine.id);
        FqTtsEngineStore.engines.push(engine);
      }
    } catch (error) {
      // 损坏文档按无引擎处理
    }
  }

  /**
   * 首次启动播种内置 Edge 引擎（晓晓启用、其余停用）。
   * 播种标记只置位一次：之后删除内置引擎不自动复活，走「恢复内置 Edge 引擎」。
   */
  private static seedBuiltinEdgeOnce(): void {
    const pref: preferences.Preferences | null = FqTtsEngineStore.pref;
    if (pref === null) {
      return;
    }
    try {
      const raw: preferences.ValueType = pref.getSync(FQ_TTS_ENGINE_KEY_BUILTIN_SEEDED, false);
      if (raw === true) {
        return;
      }
      pref.putSync(FQ_TTS_ENGINE_KEY_BUILTIN_SEEDED, true);
      pref.flush().catch((_error: BusinessError): void => {
        // 落盘失败不阻断（下次启动可能重播，覆盖同 id 无害）
      });
    } catch (error) {
      return;
    }
    for (const voice of FQ_TTS_BUILTIN_EDGE_VOICES) {
      if (FqTtsEngineStore.byId(fqTtsBuiltinEdgeId(voice)) === null) {
        FqTtsEngineStore.put(fqTtsBuiltinEdgeEngine(voice, voice.voice === 'zh-CN-XiaoxiaoNeural'));
      }
    }
  }

  /**
   * 一次性补种多语言音色（Ava/Emma/Andrew/Brian，默认停用）。
   * 老安装首启由 seedBuiltinEdgeOnce 播过 6 个 zh-CN 音色、标记已置位，
   * 后续版本新增的多语言音色靠这里一次性补齐；新安装两轮幂等无重复。
   * 标记置位后删除不复活，走「恢复内置 Edge 引擎」。
   */
  private static seedBuiltinEdgeMultilingualOnce(): void {
    const pref: preferences.Preferences | null = FqTtsEngineStore.pref;
    if (pref === null) {
      return;
    }
    try {
      const raw: preferences.ValueType = pref.getSync(FQ_TTS_ENGINE_KEY_MULTILINGUAL_SEEDED, false);
      if (raw === true) {
        return;
      }
      pref.putSync(FQ_TTS_ENGINE_KEY_MULTILINGUAL_SEEDED, true);
      pref.flush().catch((_error: BusinessError): void => {
        // 落盘失败不阻断（下次启动可能重播，覆盖同 id 无害）
      });
    } catch (error) {
      return;
    }
    for (const voice of FQ_TTS_BUILTIN_EDGE_MULTILINGUAL_VOICES) {
      if (FqTtsEngineStore.byId(fqTtsBuiltinEdgeId(voice)) === null) {
        FqTtsEngineStore.put(fqTtsBuiltinEdgeEngine(voice, false));
      }
    }
  }

  /** 恢复内置 Edge 引擎（导入菜单）：补回缺失音色（晓晓启用、其余停用）；返回补回数。 */
  public static restoreBuiltinEdgeEngines(): number {
    let added: number = 0;
    for (const voice of FQ_TTS_BUILTIN_EDGE_VOICES) {
      if (FqTtsEngineStore.byId(fqTtsBuiltinEdgeId(voice)) === null) {
        if (FqTtsEngineStore.put(fqTtsBuiltinEdgeEngine(voice,
          voice.voice === 'zh-CN-XiaoxiaoNeural'))) {
          added++;
        }
      }
    }
    return added;
  }

  /** 全部引擎（导入序）。 */
  public static all(): FqHttpTtsEngine[] {
    return FqTtsEngineStore.engines;
  }

  public static byId(id: string): FqHttpTtsEngine | null {
    for (const engine of FqTtsEngineStore.engines) {
      if (engine.id === id) {
        return engine;
      }
    }
    return null;
  }

  /** 新增/替换引擎（同 id 覆盖，保位）；超数量上限返回 false。 */
  public static put(engine: FqHttpTtsEngine): boolean {
    let replaced: boolean = false;
    const next: FqHttpTtsEngine[] = [];
    for (const item of FqTtsEngineStore.engines) {
      if (item.id === engine.id) {
        next.push(engine);
        replaced = true;
      } else {
        next.push(item);
      }
    }
    if (!replaced) {
      if (FqTtsEngineStore.engines.length >= FQ_TTS_ENGINE_MAX) {
        return false;
      }
      next.push(engine);
    }
    FqTtsEngineStore.engines = next;
    FqTtsEngineStore.persist();
    fqStoreBus.ttsEngineVersion++;
    return true;
  }

  /** 启用/停用引擎（未知 id 返回 false）。 */
  public static setEnabled(id: string, enabled: boolean): boolean {
    for (let index: number = 0; index < FqTtsEngineStore.engines.length; index++) {
      const engine: FqHttpTtsEngine = FqTtsEngineStore.engines[index];
      if (engine.id === id) {
        if (engine.enabled === enabled) {
          return true;
        }
        FqTtsEngineStore.engines[index] = FqTtsEngineStore.cloneWithEnabled(engine, enabled);
        FqTtsEngineStore.persist();
        fqStoreBus.ttsEngineVersion++;
        return true;
      }
    }
    return false;
  }

  /** 删除引擎；返回是否删除（当前选中引擎的回退由调用方处理）。 */
  public static remove(id: string): boolean {
    const next: FqHttpTtsEngine[] = [];
    let removed: boolean = false;
    for (const engine of FqTtsEngineStore.engines) {
      if (engine.id === id) {
        removed = true;
      } else {
        next.push(engine);
      }
    }
    if (!removed) {
      return false;
    }
    FqTtsEngineStore.engines = next;
    FqTtsEngineStore.persist();
    fqStoreBus.ttsEngineVersion++;
    return true;
  }

  /** 备份恢复：按 id 合并（备份覆盖同 id，新引擎追加）；返回合并写入数。 */
  public static mergeEngines(engines: FqHttpTtsEngine[]): number {
    let changed: number = 0;
    for (const engine of engines) {
      const next: FqHttpTtsEngine[] = [];
      let replaced: boolean = false;
      for (const item of FqTtsEngineStore.engines) {
        if (item.id === engine.id) {
          next.push(engine);
          replaced = true;
        } else {
          next.push(item);
        }
      }
      if (!replaced && FqTtsEngineStore.engines.length < FQ_TTS_ENGINE_MAX) {
        next.push(engine);
      }
      if (replaced || next.length !== FqTtsEngineStore.engines.length) {
        FqTtsEngineStore.engines = next;
        changed++;
      }
    }
    if (changed > 0) {
      FqTtsEngineStore.persist();
      fqStoreBus.ttsEngineVersion++;
    }
    return changed;
  }

  /** 设置引擎密钥（长按菜单「填写密钥」；空串清除）。 */
  public static setTokenValue(id: string, tokenValue: string): boolean {
    for (let index = 0; index < FqTtsEngineStore.engines.length; index++) {
      const engine: FqHttpTtsEngine = FqTtsEngineStore.engines[index];
      if (engine.id === id) {
        if (engine.tokenValue === tokenValue) {
          return true;
        }
        FqTtsEngineStore.engines[index] = FqTtsEngineStore.cloneWithTokenValue(engine, tokenValue);
        FqTtsEngineStore.persist();
        fqStoreBus.ttsEngineVersion++;
        return true;
      }
    }
    return false;
  }

  /** 设置引擎语气（长按菜单「语气」；value 需在声明列表内）。 */
  public static setStyleValue(id: string, styleValue: string): boolean {
    for (let index = 0; index < FqTtsEngineStore.engines.length; index++) {
      const engine: FqHttpTtsEngine = FqTtsEngineStore.engines[index];
      if (engine.id === id) {
        if (!engine.styles.some((style: FqTtsStyleOption): boolean => style.value === styleValue)) {
          return false;
        }
        if (engine.styleValue === styleValue) {
          return true;
        }
        FqTtsEngineStore.engines[index] = FqTtsEngineStore.cloneWithStyleValue(engine, styleValue);
        FqTtsEngineStore.persist();
        fqStoreBus.ttsEngineVersion++;
        return true;
      }
    }
    return false;
  }

  /** 设置引擎音色性别（长按菜单「音色性别」；'' 清除）。 */
  public static setVoiceGender(id: string, voiceGender: string): boolean {
    const gender: string = fqTtsVoiceGenderClamp(voiceGender);
    for (let index: number = 0; index < FqTtsEngineStore.engines.length; index++) {
      const engine: FqHttpTtsEngine = FqTtsEngineStore.engines[index];
      if (engine.id === id) {
        if (engine.voiceGender === gender) {
          return true;
        }
        FqTtsEngineStore.engines[index] = FqTtsEngineStore.cloneWithVoiceProfile(engine, gender,
          engine.voiceAge, engine.voiceTags);
        FqTtsEngineStore.persist();
        fqStoreBus.ttsEngineVersion++;
        return true;
      }
    }
    return false;
  }

  /** 设置引擎音色参数（性别 + 年龄段 + 特点标签；编辑 sheet 保存用）。 */
  public static setVoiceProfile(id: string, voiceGender: string, voiceAge: string,
    voiceTags: string[]): boolean {
    const gender: string = fqTtsVoiceGenderClamp(voiceGender);
    const age: string = fqTtsVoiceAgeClamp(voiceAge);
    const tags: string[] = fqTtsVoiceTagsClamp(voiceTags);
    for (let index: number = 0; index < FqTtsEngineStore.engines.length; index++) {
      const engine: FqHttpTtsEngine = FqTtsEngineStore.engines[index];
      if (engine.id === id) {
        if (engine.voiceGender === gender && engine.voiceAge === age
          && engine.voiceTags.join('|') === tags.join('|')) {
          return true;
        }
        FqTtsEngineStore.engines[index] =
          FqTtsEngineStore.cloneWithVoiceProfile(engine, gender, age, tags);
        FqTtsEngineStore.persist();
        fqStoreBus.ttsEngineVersion++;
        return true;
      }
    }
    return false;
  }

  private static cloneWithEnabled(engine: FqHttpTtsEngine, enabled: boolean): FqHttpTtsEngine {
    return new FqHttpTtsEngine(engine.id, engine.name, engine.url, engine.method,
      engine.contentType, engine.body, engine.headers, engine.format, engine.maxChars, enabled,
      engine.tokenHeader, engine.tokenLabel, engine.tokenValue, engine.styles, engine.styleValue,
      engine.voiceGender, engine.voiceAge, engine.voiceTags);
  }

  private static cloneWithTokenValue(engine: FqHttpTtsEngine, tokenValue: string): FqHttpTtsEngine {
    return new FqHttpTtsEngine(engine.id, engine.name, engine.url, engine.method,
      engine.contentType, engine.body, engine.headers, engine.format, engine.maxChars,
      engine.enabled, engine.tokenHeader, engine.tokenLabel, tokenValue, engine.styles,
      engine.styleValue, engine.voiceGender, engine.voiceAge, engine.voiceTags);
  }

  private static cloneWithStyleValue(engine: FqHttpTtsEngine, styleValue: string): FqHttpTtsEngine {
    return new FqHttpTtsEngine(engine.id, engine.name, engine.url, engine.method,
      engine.contentType, engine.body, engine.headers, engine.format, engine.maxChars,
      engine.enabled, engine.tokenHeader, engine.tokenLabel, engine.tokenValue, engine.styles,
      styleValue, engine.voiceGender, engine.voiceAge, engine.voiceTags);
  }

  private static cloneWithVoiceProfile(engine: FqHttpTtsEngine, voiceGender: string,
    voiceAge: string, voiceTags: string[]): FqHttpTtsEngine {
    return new FqHttpTtsEngine(engine.id, engine.name, engine.url, engine.method,
      engine.contentType, engine.body, engine.headers, engine.format, engine.maxChars,
      engine.enabled, engine.tokenHeader, engine.tokenLabel, engine.tokenValue, engine.styles,
      engine.styleValue, voiceGender, voiceAge, voiceTags);
  }

  private static persist(): void {
    const pref: preferences.Preferences | null = FqTtsEngineStore.pref;
    if (pref === null) {
      return;
    }
    const list: Object[] = [];
    for (const engine of FqTtsEngineStore.engines) {
      list.push(engine.toRecord());
    }
    try {
      pref.putSync(FQ_TTS_ENGINE_KEY_DOC, JSON.stringify(list));
      pref.flush().catch((_error: BusinessError): void => {
        // 落盘失败不阻断
      });
    } catch (error) {
      // 忽略写入失败
    }
  }
}
