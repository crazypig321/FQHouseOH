/**
 * 分角色朗读 P2：按角色性别自动分配音色（纯算法，无 UI）。
 *
 * - 候选来自方案「未指定角色随机音色」池（FqVoicePoolItem 带性别标签），
 *   过滤已被删除/停用的引擎、同 engineId 去重、已被其它角色占用的条目不参与；
 * - 只填 role.engineId 为空的非手工角色（role.manual = true 永不覆盖），
 *   按重要度降序分配，避免重要角色拿到复用音色；
 * - 分配成功后把池条目标记 reservedBy = 角色 id：该音色不再出现于未指定角色随机池
 *   （主角与路人共用同一音色听感混乱），角色解绑/删除时由 fqReleaseRoleReservations 释放；
 * - 性别优先精确匹配，同性别池耗尽时在同性别内复用（不跨性别借用），仍无则留空跟随旁白。
 */

import { FqVoiceCast, FqVoiceRole, FqVoicePoolItem, fqEffectiveVoicePool,
  fqVoicePoolGender, fqVoicePoolAge, fqVoicePoolTags, fqVoiceTagHitCount, fqEngineBoundByRole }
  from './FqVoiceCast';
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
  readonly item: FqVoicePoolItem;
  readonly engineId: string;
  readonly name: string;
  readonly gender: string;
  readonly age: string;
  readonly tags: string[];
  used: boolean = false;

  constructor(item: FqVoicePoolItem, name: string, gender: string, age: string = '',
    tags: string[] = []) {
    this.item = item;
    this.engineId = item.engineId;
    this.name = name;
    this.gender = gender;
    this.age = age;
    this.tags = tags;
  }
}

/** 池条目 → 可用音色（引擎不存在/未启用返回 null）。 */
function fqAssignVoiceOf(item: FqVoicePoolItem): FqAssignVoice | null {
  const engine: FqHttpTtsEngine | null = FqTtsEngineStore.byId(item.engineId);
  if (engine === null || !engine.enabled) {
    return null;
  }
  return new FqAssignVoice(item, engine.name, fqVoicePoolGender(item), fqVoicePoolAge(item),
    fqVoicePoolTags(item));
}

/** 清理失效占用：角色已删除或已不绑该引擎时，池条目恢复为可用。 */
export function fqSyncPoolReservations(cast: FqVoiceCast): boolean {
  let changed: boolean = false;
  for (const item of cast.pool) {
    if (item.reservedBy.length === 0) {
      continue;
    }
    let holder: FqVoiceRole | null = null;
    for (const role of cast.roles) {
      if (role.id === item.reservedBy) {
        holder = role;
        break;
      }
    }
    if (holder === null || holder.engineId !== item.engineId) {
      item.reservedBy = '';
      changed = true;
    }
  }
  return changed;
}

/** 释放某个角色占用的池音色（角色解绑/删除时调用）。 */
export function fqReleaseRoleReservations(cast: FqVoiceCast, roleId: string): boolean {
  let changed: boolean = false;
  for (const item of cast.pool) {
    if (item.reservedBy === roleId) {
      item.reservedBy = '';
      changed = true;
    }
  }
  return changed;
}

/** 有效音色池里是否有可参与新分配的音色（未被角色占用且引擎可用）。 */
export function fqHasAssignableVoice(cast: FqVoiceCast): boolean {
  for (const item of fqEffectiveVoicePool(cast)) {
    if (item.reservedBy.length === 0 && fqAssignVoiceOf(item) !== null) {
      return true;
    }
  }
  return false;
}

/** 有效音色池中缺少的性别（页面提示用）：返回 'male' / 'female' / ''（不缺）。 */
export function fqMissingVoiceGender(cast: FqVoiceCast): string {
  let hasMale: boolean = false;
  let hasFemale: boolean = false;
  for (const item of fqEffectiveVoicePool(cast)) {
    if (item.reservedBy.length > 0 || fqEngineBoundByRole(cast, item.engineId)
      || fqAssignVoiceOf(item) === null) {
      continue;
    }
    const gender: string = fqVoicePoolGender(item);
    if (gender === 'male') {
      hasMale = true;
    } else if (gender === 'female') {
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
  fqSyncPoolReservations(cast);
  const allPool: FqVoicePoolItem[] = fqEffectiveVoicePool(cast);
  if (allPool.length === 0) {
    return result;
  }
  const voices: FqAssignVoice[] = [];
  const seen: Set<string> = new Set<string>();
  for (const item of allPool) {
    // 已被其它角色占用的音色不再参与分配（主角音色不回流到随机池/其它角色）
    if (item.reservedBy.length > 0) {
      continue;
    }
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
    const pool: FqAssignVoice[] = fqVoiceCandidatesOf(role, voices);
    if (pool.length === 0) {
      result.unassigned += 1;
      result.unassignedNames.push(role.name);
      continue;
    }
    const fresh: FqAssignVoice | null = fqFirstUnused(pool);
    const target: FqAssignVoice = fresh !== null ? fresh : pool[0];
    target.used = true;
    role.engineId = target.engineId;
    if (target.item.reservedBy.length === 0) {
      target.item.reservedBy = role.id;
    }
    if (fresh !== null) {
      result.assigned += 1;
    } else {
      // 同属性音色已全部占用：复用（优先同性别/同年龄段，避免男声读女角）
      result.reused += 1;
      result.reusedNames.push(role.name);
    }
  }
  return result;
}

/**
 * 角色候选音色分级：精确性别+年龄段 → 同性别任意年龄 → 不分性别（逐级回退）；
 * 同级内按特点标签命中数降序排列（标签匹配优先推荐）。
 */
function fqVoiceCandidatesOf(role: FqVoiceRole, voices: FqAssignVoice[]): FqAssignVoice[] {
  let pool: FqAssignVoice[] = voices;
  if (role.gender === 'male' || role.gender === 'female') {
    const sameGender: FqAssignVoice[] = [];
    for (const voice of pool) {
      if (voice.gender === role.gender) {
        sameGender.push(voice);
      }
    }
    if (sameGender.length > 0) {
      pool = sameGender;
    }
  }
  if (role.age.length > 0) {
    const sameAge: FqAssignVoice[] = [];
    for (const voice of pool) {
      if (voice.age === role.age) {
        sameAge.push(voice);
      }
    }
    if (sameAge.length > 0) {
      pool = sameAge;
    }
  }
  const sorted: FqAssignVoice[] = pool.slice();
  sorted.sort((a: FqAssignVoice, b: FqAssignVoice): number =>
    fqVoiceTagHitCount(role.tags, b.tags) - fqVoiceTagHitCount(role.tags, a.tags));
  return sorted;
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
