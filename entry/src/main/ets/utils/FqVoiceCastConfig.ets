/**
 * 分角色朗读方案配置分享/导出/导入工具：
 * - 载荷形态 { s: 'voiceCast', v: [方案记录], e: [引擎记录] }——分享链接
 *   （FqShareKit.shareVoiceCasts）与导出文件（.fqvoice.json）共用；
 * - 引擎记录随方案一并带出（旁白/角色/音色池引用的引擎按 id 收集），
 *   引擎密钥（tokenValue）置空不带出，接收方自行填写；
 * - 导入幂等：引擎按 id 已存在跳过，方案按 id 覆盖（同 id 重复导入 = 更新）；
 * - 引擎 id 由 url+method+body 哈希生成（FqHttpTtsEngine.stableId），跨设备
 *   同配置引擎 id 一致，方案引用的 engineId 可直接移植。
 */

import { common } from '@kit.AbilityKit';
import { fileIo as fs, picker } from '@kit.CoreFileKit';
import { util } from '@kit.ArkTS';
import { fqAsArray, fqAsRecord, fqStr, fqParseObject } from '../core/FqJson';
import { FqVoiceCast, FqVoiceCastStore } from '../core/FqVoiceCast';
import { FqTtsEngineStore } from '../core/FqTtsEngineStore';
import { FqHttpTtsEngine } from '../core/FqHttpTts';

/** 分角色朗读方案分享/导出载荷场景键（链接与文件共用）。 */
export const FQ_VOICECAST_SHARE_SCENE: string = 'voiceCast';
/** 导出文件后缀（DocumentViewPicker 按 json 后缀过滤可见）。 */
export const FQ_VOICECAST_FILE_SUFFIX: string = '.fqvoice.json';

/** 方案配置导入结果：导入方案数 / 新增引擎数。 */
export class FqVoiceCastImportResult {
  public readonly castCount: number;
  public readonly engineCount: number;

  constructor(castCount: number, engineCount: number) {
    this.castCount = castCount;
    this.engineCount = engineCount;
  }
}

/** 引擎 id 去重收集（空串跳过）。 */
function collectEngineId(ids: string[], engineId: string): void {
  const trimmed: string = engineId.trim();
  if (trimmed.length === 0 || ids.indexOf(trimmed) >= 0) {
    return;
  }
  ids.push(trimmed);
}

/** 文件名主干清理（非法字符替换为下划线，空回退「方案」）。 */
function sanitizeFileStem(name: string): string {
  const cleaned: string = name.replace(/[\\/:*?"<>|\r\n]/g, '_').trim();
  return cleaned.length > 0 ? cleaned : '方案';
}

/** 疑似写死密钥特征：Bearer 头 / sk- 前缀密钥 / key 类命名后跟 8 位以上实值
 *  （{{token}} 等占位符走声明密钥机制，值已置空，不算写死）。 */
const FQ_VOICECAST_SECRET_HINT: RegExp =
  /(bearer\s+[A-Za-z0-9._+/-]{8,}|sk-[A-Za-z0-9_-]{8,}|(api[_-]?key|access[_-]?key|secret|authorization|token)["'\s=:_-]{1,4}[A-Za-z0-9+/_-]{8,})/i;

/** 方案引用的引擎实体快照（旁白/角色/音色池引用去重，缺引擎跳过）。 */
function referencedEngines(casts: FqVoiceCast[]): FqHttpTtsEngine[] {
  const ids: string[] = [];
  for (const cast of casts) {
    collectEngineId(ids, cast.narratorEngineId);
    for (const role of cast.roles) {
      collectEngineId(ids, role.engineId);
    }
    for (const item of cast.pool) {
      collectEngineId(ids, item.engineId);
    }
  }
  const engines: FqHttpTtsEngine[] = [];
  for (const id of ids) {
    const engine: FqHttpTtsEngine | null = FqTtsEngineStore.byId(id);
    if (engine !== null) {
      engines.push(engine);
    }
  }
  return engines;
}

/**
 * 方案引用的引擎是否疑似在地址/请求头/请求体中写死密钥（分享/导出前
 * 确认提示用；声明密钥 tokenValue 已在载荷中置空，此处只拦写死值）。
 */
export function voiceCastsSuspectSecret(casts: FqVoiceCast[]): boolean {
  for (const engine of referencedEngines(casts)) {
    if (FQ_VOICECAST_SECRET_HINT.test(engine.url)
      || FQ_VOICECAST_SECRET_HINT.test(engine.body)) {
      return true;
    }
    const keys: string[] = Object.keys(engine.headers);
    for (const key of keys) {
      if (FQ_VOICECAST_SECRET_HINT.test(`${key}: ${engine.headers[key]}`)) {
        return true;
      }
    }
  }
  return false;
}

/**
 * 构建方案分享/导出载荷：方案记录 + 引用引擎记录（密钥置空）。
 * 单方案 / 批量方案共用。
 */
export function buildVoiceCastPayload(casts: FqVoiceCast[]): Record<string, Object> {
  const castRecords: Object[] = [];
  for (const cast of casts) {
    castRecords.push(cast.toRecord());
  }
  const engineRecords: Object[] = [];
  for (const engine of referencedEngines(casts)) {
    const record: Record<string, Object> = engine.toRecord();
    // 密钥不随分享/导出带出，接收方按引擎声明自行填写
    record['tokenValue'] = '';
    engineRecords.push(record);
  }
  const payload: Record<string, Object> = {
    's': FQ_VOICECAST_SHARE_SCENE,
    'v': castRecords,
    'e': engineRecords,
  };
  return payload;
}

/**
 * 导入方案配置载荷（分享链接 / 配置文件共用）：引擎按 id 幂等补齐
 * （已存在跳过），方案按 id 覆盖/追加；返回导入方案数与新增引擎数。
 */
export function importVoiceCastPayload(context: common.Context,
  rec: Record<string, Object>): FqVoiceCastImportResult {
  FqTtsEngineStore.init(context);
  FqVoiceCastStore.init(context);
  let engineCount: number = 0;
  const enginesRaw: Object[] | null = fqAsArray(rec['e']);
  if (enginesRaw !== null) {
    const seen: Set<string> = new Set<string>();
    for (const item of enginesRaw) {
      const engineRec: Record<string, Object> | null = fqAsRecord(item);
      if (engineRec === null) {
        continue;
      }
      const engine: FqHttpTtsEngine | null = FqHttpTtsEngine.fromRecord(engineRec);
      if (engine === null || seen.has(engine.id)) {
        continue;
      }
      seen.add(engine.id);
      if (FqTtsEngineStore.byId(engine.id) === null && FqTtsEngineStore.put(engine)) {
        engineCount++;
      }
    }
  }
  let castCount: number = 0;
  const castsRaw: Object[] | null = fqAsArray(rec['v']);
  if (castsRaw !== null) {
    const seenCast: Set<string> = new Set<string>();
    for (const item of castsRaw) {
      const castRec: Record<string, Object> | null = fqAsRecord(item);
      if (castRec === null) {
        continue;
      }
      const cast: FqVoiceCast | null = FqVoiceCast.fromRecord(castRec);
      if (cast === null || seenCast.has(cast.id)) {
        continue;
      }
      seenCast.add(cast.id);
      if (FqVoiceCastStore.put(cast)) {
        castCount++;
      }
    }
  }
  return new FqVoiceCastImportResult(castCount, engineCount);
}

/**
 * 导出方案配置文件（系统保存选择器选位置，单方案按方案名命名、
 * 批量按个数命名）；返回保存文件名，用户取消返回 null。
 */
export async function exportVoiceCastFile(context: common.Context,
  casts: FqVoiceCast[]): Promise<string | null> {
  if (casts.length === 0) {
    return null;
  }
  const fileName: string = casts.length === 1
    ? `${sanitizeFileStem(casts[0].name)}${FQ_VOICECAST_FILE_SUFFIX}`
    : `分角色朗读方案_${casts.length}个${FQ_VOICECAST_FILE_SUFFIX}`;
  const text: string = JSON.stringify(buildVoiceCastPayload(casts), null, 2);
  const docPicker: picker.DocumentViewPicker = new picker.DocumentViewPicker(context);
  const options: picker.DocumentSaveOptions = new picker.DocumentSaveOptions();
  options.newFileNames = [fileName];
  const uris: string[] = await docPicker.save(options);
  if (uris.length === 0) {
    return null;
  }
  const file: fs.File = fs.openSync(uris[0],
    fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
  try {
    fs.writeSync(file.fd, text);
  } finally {
    fs.closeSync(file);
  }
  return fileName;
}

/**
 * 选择并导入本地方案配置文件（json 后缀过滤）；返回导入结果，
 * 用户取消返回 null，文件内容不是有效方案配置抛错。
 */
export async function importVoiceCastFile(context: common.Context):
  Promise<FqVoiceCastImportResult | null> {
  const docPicker: picker.DocumentViewPicker = new picker.DocumentViewPicker(context);
  const options: picker.DocumentSelectOptions = new picker.DocumentSelectOptions();
  options.maxSelectNumber = 1;
  options.fileSuffixFilters = ['json'];
  const uris: string[] = await docPicker.select(options);
  if (uris.length === 0) {
    return null;
  }
  const file: fs.File = fs.openSync(uris[0], fs.OpenMode.READ_ONLY);
  let text: string = '';
  try {
    const stat: fs.Stat = fs.statSync(file.fd);
    const buffer: ArrayBuffer = new ArrayBuffer(stat.size);
    fs.readSync(file.fd, buffer);
    text = util.TextDecoder.create('utf-8').decodeWithStream(new Uint8Array(buffer));
  } finally {
    fs.closeSync(file);
  }
  const rec: Record<string, Object> | null = fqParseObject(text);
  if (rec === null || fqStr(rec, 's') !== FQ_VOICECAST_SHARE_SCENE) {
    throw new Error('不是有效的分角色朗读配置文件');
  }
  return importVoiceCastPayload(context, rec);
}
