/**
 * 阅读页主题文件（项目专属 .fqtheme 格式）导出 / 导入：
 * - 导出：把选中自定义主题（含双模式背景图）序列化为带魔术标识的 JSON；
 *   背景图读沙箱 fq_reader_bg/ 文件后 base64 内嵌，单文件即可移植；
 * - 导入：校验魔术标识与版本，逐条写回背景图文件并重建主题条目；
 *   自定义字体不随主题导出（字体档 3 回退跟随全局，避免悬空引用）。
 * 格式：
 *   { magic: 'fqhouse-reader-theme', version: 1, exportedAt, themes: [ ... ] }
 */

import { fileIo } from '@kit.CoreFileKit';
import { util } from '@kit.ArkTS';
import {
  FqCustomReaderTheme,
  FqReaderStore,
  FqThemeDialogueConfig,
  fqNormalizeDialogueColor,
  fqNormalizeThemeFontColor,
  fqThemeDialogueToRecord,
  fqClampPageZoneOffset,
  fqClampPageSideAvoid,
} from './FqReaderStore';
import { fqAsArray, fqAsRecord, fqNum, fqStr } from './FqJson';

/** 主题文件扩展名（不带点）。 */
export const FQ_THEME_FILE_SUFFIX: string = 'fqtheme';
/** 主题文件导出子目录（Download/包名/阅读主题/）。 */
export const FQ_THEME_EXPORT_DIR: string = '阅读主题';
/** 主题文件魔术标识（项目专属格式校验；文件打开嗅探共用，勿擅自改值）。 */
export const FQ_THEME_FILE_MAGIC: string = 'fqhouse-reader-theme';
/** 主题文件格式版本。 */
const FQ_THEME_FILE_VERSION: number = 1;
/** 单张背景图读取上限（防御异常大文件）。 */
const FQ_THEME_BG_MAX_BYTES: number = 16 * 1024 * 1024;

/** 导入结果：新增 / 跳过条数。 */
export class FqThemeImportResult {
  readonly added: number;
  readonly skipped: number;

  constructor(added: number, skipped: number) {
    this.added = added;
    this.skipped = skipped;
  }
}

/** 导入背景图文件名序号（同一毫秒内多次导入去重）。 */
let fqThemeImportSeq: number = 0;

/** 主题名称钳制（去空白、最长 12 字、空回退「自定义」）。 */
function fqThemeClampName(value: string): string {
  const text: string = value.trim().substring(0, 12);
  return text.length > 0 ? text : '自定义';
}

/** 主题字号钳制（0 = 跟随全局；否则 12-32）。 */
function fqThemeClampFontSize(value: number): number {
  if (!Number.isFinite(value) || value <= 0) {
    return 0;
  }
  return Math.min(32, Math.max(12, Math.round(value)));
}

/** 主题行距钳制（0 = 跟随全局；否则 1.2-2.6）。 */
function fqThemeClampLineHeight(value: number): number {
  if (!Number.isFinite(value) || value <= 0) {
    return 0;
  }
  return Math.min(2.6, Math.max(1.2, Math.round(value * 10) / 10));
}

/** 主题字体档位规范化：3（自定义字体，字体文件不随主题导出）回退 -1；
 *  4（系统字体）无族名回退 -1；-1/0/1/2 保留。 */
function fqThemeClampFontIndex(value: number, systemFontFamily: string): number {
  if (!Number.isFinite(value)) {
    return -1;
  }
  const index: number = Math.trunc(value);
  if (index === 3) {
    return -1;
  }
  if (index === 4) {
    return systemFontFamily.trim().length > 0 ? 4 : -1;
  }
  if (index >= -1 && index <= 2) {
    return index;
  }
  return -1;
}

/** 主题对话高亮配置解析（override=false 时其余字段回落默认）。 */
function fqThemeDialogueFromRecord(item: Object): FqThemeDialogueConfig {
  const cfg: FqThemeDialogueConfig = new FqThemeDialogueConfig();
  const rec: Record<string, Object> | null = fqAsRecord(item);
  if (rec === null) {
    return cfg;
  }
  cfg.override = rec['override'] === true;
  if (!cfg.override) {
    return cfg;
  }
  cfg.bgOn = rec['bgOn'] === true;
  cfg.underlineOn = rec['underlineOn'] === true;
  cfg.fontColorOn = rec['fontColorOn'] === true;
  const styleRaw: number = fqNum(rec, 'underlineStyle');
  cfg.underlineStyle = Number.isFinite(styleRaw) ? Math.min(4, Math.max(0, Math.trunc(styleRaw))) : 0;
  cfg.color = fqNormalizeDialogueColor(fqStr(rec, 'color'));
  return cfg;
}

/** 读沙箱背景图为 base64（文件缺失/异常返回空串）。 */
function fqReadBgBase64(path: string): string {
  const clean: string = path.trim();
  if (clean.length === 0) {
    return '';
  }
  let file: fileIo.File | null = null;
  try {
    file = fileIo.openSync(clean, fileIo.OpenMode.READ_ONLY);
    const size: number = fileIo.statSync(file.fd).size;
    if (size <= 0 || size > FQ_THEME_BG_MAX_BYTES) {
      return '';
    }
    const data: ArrayBuffer = new ArrayBuffer(size);
    fileIo.readSync(file.fd, data);
    return new util.Base64Helper().encodeToStringSync(new Uint8Array(data));
  } catch (error) {
    return '';
  } finally {
    if (file !== null) {
      try {
        fileIo.closeSync(file);
      } catch (closeError) {
        // 关闭失败忽略
      }
    }
  }
}

/** base64 写回沙箱背景图（写入成功返回 true）。 */
function fqWriteBgBase64(fileName: string, base64: string): boolean {
  try {
    const bytes: Uint8Array = new util.Base64Helper().decodeSync(base64);
    if (bytes.length === 0) {
      return false;
    }
    const data: ArrayBuffer = new ArrayBuffer(bytes.length);
    new Uint8Array(data).set(bytes);
    return FqReaderStore.writeBgBytes(fileName, data);
  } catch (error) {
    return false;
  }
}

/** 主题 → 导出记录（双模式参数 + 内嵌背景图 base64）。 */
function fqThemeToExportRecord(theme: FqCustomReaderTheme): Record<string, Object> {
  const rec: Record<string, Object> = {};
  rec['name'] = theme.name;
  rec['lightBgColor'] = theme.lightBgColor;
  rec['lightFontColor'] = theme.lightFontColor;
  rec['lightFontSize'] = theme.lightFontSize;
  rec['lightFontIndex'] = theme.lightFontIndex;
  rec['lightCustomFontId'] = theme.lightCustomFontId;
  rec['lightSystemFontFamily'] = theme.lightSystemFontFamily;
  rec['lightLineHeight'] = theme.lightLineHeight;
  rec['lightHeaderOffsetOn'] = theme.lightHeaderOffsetOn;
  rec['lightHeaderOffset'] = theme.lightHeaderOffset;
  rec['lightFooterOffsetOn'] = theme.lightFooterOffsetOn;
  rec['lightFooterOffset'] = theme.lightFooterOffset;
  rec['lightSideAvoidOn'] = theme.lightSideAvoidOn;
  rec['lightSideAvoid'] = theme.lightSideAvoid;
  rec['lightDialogue'] = fqThemeDialogueToRecord(theme.lightDialogue);
  rec['darkBgColor'] = theme.darkBgColor;
  rec['darkFontColor'] = theme.darkFontColor;
  rec['darkFontSize'] = theme.darkFontSize;
  rec['darkFontIndex'] = theme.darkFontIndex;
  rec['darkCustomFontId'] = theme.darkCustomFontId;
  rec['darkSystemFontFamily'] = theme.darkSystemFontFamily;
  rec['darkLineHeight'] = theme.darkLineHeight;
  rec['darkHeaderOffsetOn'] = theme.darkHeaderOffsetOn;
  rec['darkHeaderOffset'] = theme.darkHeaderOffset;
  rec['darkFooterOffsetOn'] = theme.darkFooterOffsetOn;
  rec['darkFooterOffset'] = theme.darkFooterOffset;
  rec['darkSideAvoidOn'] = theme.darkSideAvoidOn;
  rec['darkSideAvoid'] = theme.darkSideAvoid;
  rec['darkDialogue'] = fqThemeDialogueToRecord(theme.darkDialogue);
  const lightBgData: string = fqReadBgBase64(theme.lightBgPath);
  if (lightBgData.length > 0) {
    rec['lightBgData'] = lightBgData;
  }
  const darkBgData: string = fqReadBgBase64(theme.darkBgPath);
  if (darkBgData.length > 0) {
    rec['darkBgData'] = darkBgData;
  }
  return rec;
}

/** 生成主题文件文本（JSON，单文件含内嵌背景图）。 */
export function fqBuildThemeFileText(themes: FqCustomReaderTheme[]): string {
  const records: Record<string, Object>[] = [];
  for (const theme of themes) {
    records.push(fqThemeToExportRecord(theme));
  }
  const root: Record<string, Object> = {};
  root['magic'] = FQ_THEME_FILE_MAGIC;
  root['version'] = FQ_THEME_FILE_VERSION;
  root['exportedAt'] = Date.now();
  root['themes'] = records;
  return JSON.stringify(root);
}

/** 单条主题导入：写背景图并重建条目；成功返回 true。 */
function fqImportOneTheme(rec: Record<string, Object>): boolean {
  fqThemeImportSeq += 1;
  const suffix: string = `${Date.now()}_${fqThemeImportSeq}`;
  const lightBgBase64: string = fqStr(rec, 'lightBgData');
  const darkBgBase64: string = fqStr(rec, 'darkBgData');
  const lightBgColor: string = fqNormalizeThemeFontColor(fqStr(rec, 'lightBgColor'));
  const darkBgColor: string = fqNormalizeThemeFontColor(fqStr(rec, 'darkBgColor'));
  let lightFile: string = '';
  let darkFile: string = '';
  if (lightBgBase64.length > 0) {
    const name: string = `fqtheme_${suffix}_l.jpg`;
    if (fqWriteBgBase64(name, lightBgBase64)) {
      lightFile = name;
    }
  }
  if (darkBgBase64.length > 0) {
    const name: string = `fqtheme_${suffix}_d.jpg`;
    if (fqWriteBgBase64(name, darkBgBase64)) {
      darkFile = name;
    }
  }
  if (lightFile.length === 0 && darkFile.length === 0
    && lightBgColor.length === 0 && darkBgColor.length === 0) {
    return false;
  }
  const lightFamily: string = fqStr(rec, 'lightSystemFontFamily').trim().substring(0, 64);
  const darkFamily: string = fqStr(rec, 'darkSystemFontFamily').trim().substring(0, 64);
  const id: string = `ctimp${suffix}`;
  const ok: boolean = FqReaderStore.mergeCustomTheme(id, fqThemeClampName(fqStr(rec, 'name')),
    lightFile, fqNormalizeThemeFontColor(fqStr(rec, 'lightFontColor')),
    fqThemeClampFontSize(fqNum(rec, 'lightFontSize')),
    fqThemeClampFontIndex(fqNum(rec, 'lightFontIndex'), lightFamily),
    fqThemeClampLineHeight(fqNum(rec, 'lightLineHeight')),
    darkFile, fqNormalizeThemeFontColor(fqStr(rec, 'darkFontColor')),
    fqThemeClampFontSize(fqNum(rec, 'darkFontSize')),
    fqThemeClampFontIndex(fqNum(rec, 'darkFontIndex'), darkFamily),
    fqThemeClampLineHeight(fqNum(rec, 'darkLineHeight')),
    lightBgColor, darkBgColor, '', '',
    fqThemeDialogueFromRecord(rec['lightDialogue']),
    fqThemeDialogueFromRecord(rec['darkDialogue']),
    lightFamily, darkFamily,
    fqClampPageZoneOffset(fqNum(rec, 'lightHeaderOffset')), rec['lightHeaderOffsetOn'] === true,
    fqClampPageZoneOffset(fqNum(rec, 'lightFooterOffset')), rec['lightFooterOffsetOn'] === true,
    fqClampPageSideAvoid(fqNum(rec, 'lightSideAvoid')), rec['lightSideAvoidOn'] === true,
    fqClampPageZoneOffset(fqNum(rec, 'darkHeaderOffset')), rec['darkHeaderOffsetOn'] === true,
    fqClampPageZoneOffset(fqNum(rec, 'darkFooterOffset')), rec['darkFooterOffsetOn'] === true,
    fqClampPageSideAvoid(fqNum(rec, 'darkSideAvoid')), rec['darkSideAvoidOn'] === true);
  if (!ok) {
    fqUnlinkQuietly(lightFile);
    fqUnlinkQuietly(darkFile);
  }
  return ok;
}

/** 静默删除文件（空路径/不存在忽略）。 */
function fqUnlinkQuietly(path: string): void {
  if (path.length === 0) {
    return;
  }
  try {
    fileIo.unlinkSync(path);
  } catch (error) {
    // 文件可能已被清理
  }
}

/** 解析主题文件文本并导入；格式非法抛错，单条损坏跳过。 */
export function fqImportThemeFile(text: string): FqThemeImportResult {
  let parsed: Object | null = null;
  try {
    parsed = JSON.parse(text);
  } catch (error) {
    throw new Error('文件不是有效的阅读主题格式');
  }
  const root: Record<string, Object> | null = fqAsRecord(parsed);
  if (root === null || fqStr(root, 'magic') !== FQ_THEME_FILE_MAGIC) {
    throw new Error('不是本应用的阅读主题文件');
  }
  const list: Object[] | null = fqAsArray(root['themes']);
  if (list === null || list.length === 0) {
    throw new Error('主题文件内容为空');
  }
  let added: number = 0;
  let skipped: number = 0;
  for (const item of list) {
    const rec: Record<string, Object> | null = fqAsRecord(item);
    if (rec === null || !fqImportOneTheme(rec)) {
      skipped++;
    } else {
      added++;
    }
  }
  return new FqThemeImportResult(added, skipped);
}
