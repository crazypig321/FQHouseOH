/**
 * 分角色朗读 P2：按角色性别自动分配音色（纯算法，无 UI）。
 *
 * - 候选来自方案「未指定角色随机音色」池（FqVoicePoolItem 带性别标签），
 *   过滤已被删除/停用的引擎，同 engineId 去重；
 * - 只填 role.engineId 为空的非手工角色（role.manual = true 永不覆盖），
 *   按重要度降序分配，避免重要角色拿到复用音色；
 * - 性别优先精确匹配（男/女），角色性别未知优先进未标注桶；
 *   同性别池耗尽时在同性别内按顺序复用（不跨性别借用），仍无则留空跟随旁白；
 * - 分配结果不落库，由调用方 FqVoiceCastStore.put(cast) 持久化。
 */

import { FqVoiceCast, FqVoiceRole, FqVoicePoolItem } from './FqVoiceCast';
import { FqHttpTtsEngine } from './FqHttpTts';
import { FqTtsEngineStore } from './FqTtsEngineStore';

/** 分配规则版本（画像记录用；规则升级可据此提示重新分配）。 */
export const FQ_VOICE_ASSIGN_VERSION: number = 1;

/** 自动分配结果（计数 + 角色名摘要，供 toast / 提示条展示）。 */
export class FqVoiceAssignResult {
  /** 新分配（独占音色）角色数。 */
  assigned: number = 0;
  /** 同性别音色不足、复用已用音色的角色数。 */
  reused: number = 0;
  /** 无可用同性别音色，留空跟随旁白的角色数。 */
  unassigned: number = 0;
  /** 复用音色的角色名。 */
  reusedNames: string[] = [];
  /** 未分配（跟随旁白）的角色名。 */
  unassignedNames: string[] = [];

  hasChanges(): boolean {
    return this.assigned > 0 || this.reused > 0;
  }
}

/** 音色池可用条目（引擎已启用才算可用）。 */
class FqAssignVoice {
  readonly engineId: string;
  readonly name: string;
  readonly gender: string;
  used: boolean = false;

  constructor(engineId: string, name: string, gender: string) {
    this.engineId = engineId;
    this.name = name;
    this.gender = gender;
  }
}

/** 池条目 → 可用音色（引擎不存在/未启用返回 null）。 */
function fqAssignVoiceOf(item: FqVoicePoolItem): FqAssignVoice | null {
  const engine: FqHttpTtsEngine | null = FqTtsEngineStore.byId(item.engineId);
  if (engine === null || !engine.enabled) {
    return null;
  }
  return new FqAssignVoice(engine.id, engine.name, item.gender);
}

/** 看池里是否有可参与分配的音色（页面按钮置灰判断用）。 */
export function fqHasAssignableVoice(cast: FqVoiceCast): boolean {
  for (const item of cast.pool) {
    if (fqAssignVoiceOf(item) !== null) {
      return true;
    }
  }
  return false;
}

/** 池中缺少的性别（页面提示用）：返回 'male' / 'female' / ''（不缺）。 */
export function fqMissingVoiceGender(cast: FqVoiceCast): string {
  let hasMale: boolean = false;
  let hasFemale: boolean = false;
  for (const item of cast.pool) {
    if (fqAssignVoiceOf(item) === null) {
      continue;
    }
    if (item.gender === 'male') {
      hasMale = true;
    } else if (item.gender === 'female') {
      hasFemale = true;
    }
  }
  for (const role of cast.roles) {
    if (role.manual || role.engineId.length > 0) {
      continue;
    }
    if (role.gender === 'male' && !hasMale) {
      return 'male';
    }
    if (role.gender === 'female' && !hasFemale) {
      return 'female';
    }
  }
  return '';
}

/** 按性别自动分配音色：只填空位，不覆盖手工绑定与外链引擎角色。 */
export function fqAutoAssignRoleEngines(cast: FqVoiceCast,
  importanceOf?: (role: FqVoiceRole) => number): FqVoiceAssignResult {
  const result: FqVoiceAssignResult = new FqVoiceAssignResult();
  if (cast.pool.length === 0) {
    return result;
  }
  const voices: FqAssignVoice[] = [];
  const seen: Set<string> = new Set<string>();
  for (const item of cast.pool) {
    const voice: FqAssignVoice | null = fqAssignVoiceOf(item);
    if (voice === null || seen.has(voice.engineId)) {
      continue;
    }
    seen.add(voice.engineId);
    // 已被手工/既有角色占用的引擎先标记，优先给新角色分配独占音色
    for (const role of cast.roles) {
      if (role.engineId === voice.engineId) {
        voice.used = true;
        break;
      }
    }
    voices.push(voice);
  }
  if (voices.length === 0) {
    return result;
  }
  const maleVoices: FqAssignVoice[] = [];
  const femaleVoices: FqAssignVoice[] = [];
  const untaggedVoices: FqAssignVoice[] = [];
  for (const voice of voices) {
    if (voice.gender === 'male') {
      maleVoices.push(voice);
    } else if (voice.gender === 'female') {
      femaleVoices.push(voice);
    } else {
      untaggedVoices.push(voice);
    }
  }
  // 待分配角色：engineId 空且非手工，按重要度降序（同分按原顺序）
  const pending: FqVoiceRole[] = [];
  for (const role of cast.roles) {
    if (!role.manual && role.engineId.length === 0) {
      pending.push(role);
    }
  }
  pending.sort((a: FqVoiceRole, b: FqVoiceRole): number =>
    (importanceOf === undefined ? 0 : importanceOf(b))
      - (importanceOf === undefined ? 0 : importanceOf(a)));
  for (const role of pending) {
    const pool: FqAssignVoice[] = fqVoiceCandidatesOf(role, maleVoices, femaleVoices,
      untaggedVoices);
    if (pool.length === 0) {
      result.unassigned += 1;
      result.unassignedNames.push(role.name);
      continue;
    }
    const fresh: FqAssignVoice | null = fqFirstUnused(pool);
    if (fresh !== null) {
      fresh.used = true;
      role.engineId = fresh.engineId;
      result.assigned += 1;
      continue;
    }
    // 同性别音色已全部占用：复用（不跨性别借用，避免男声读女角）
    const reuse: FqAssignVoice = pool[0];
    role.engineId = reuse.engineId;
    result.reused += 1;
    result.reusedNames.push(role.name);
  }
  return result;
}

/** 角色候选音色：按性别精确匹配，未知性别优先进未标注桶。 */
function fqVoiceCandidatesOf(role: FqVoiceRole, maleVoices: FqAssignVoice[],
  femaleVoices: FqAssignVoice[], untaggedVoices: FqAssignVoice[]): FqAssignVoice[] {
  if (role.gender === 'male') {
    return maleVoices;
  }
  if (role.gender === 'female') {
    return femaleVoices;
  }
  if (untaggedVoices.length > 0) {
    return untaggedVoices;
  }
  return maleVoices.length >= femaleVoices.length ? maleVoices : femaleVoices;
}

function fqFirstUnused(voices: FqAssignVoice[]): FqAssignVoice | null {
  for (const voice of voices) {
    if (!voice.used) {
      return voice;
    }
  }
  return null;
}

/** 分配结果摘要（toast 文案；无变化返回空串）。 */
export function fqAssignSummaryText(result: FqVoiceAssignResult): string {
  if (!result.hasChanges() && result.unassigned === 0) {
    return '';
  }
  const parts: string[] = [];
  if (result.assigned > 0) {
    parts.push(`分配 ${result.assigned} 个`);
  }
  if (result.reused > 0) {
    parts.push(`复用音色 ${result.reused} 个`);
  }
  if (result.unassigned > 0) {
    parts.push(`${result.unassigned} 个跟随旁白`);
  }
  return `已为角色分配音色：${parts.join('、')}`;
}
