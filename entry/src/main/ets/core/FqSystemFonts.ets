/**
 * 系统字体枚举：主链路走系统字体服务 API（text.getSystemFontFullNamesByType(ALL)
 * 含系统与用户安装/主题字体——font_config 与 /system/fonts 文件扫描均拿不到主题
 * 字体的主字体文件，只能经字体服务枚举）；API 失败时回退文件扫描 + 配置族名。
 * 可读字体文件按 name 表校正族名；不可读文件（主题字体私有目录）保留路径，
 * 注册失败回退直引族名。结果进程内缓存（Promise 复用）。
 */
import { fileIo } from '@kit.CoreFileKit';
import { font } from '@kit.ArkUI';
import { text } from '@kit.ArkGraphics2D';
import { BusinessError } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';

/** 单个系统字体：family 为展示/持久化族名，path 为文件路径（空=直引族名）。 */
export class FqSystemFontEntry {
  public readonly family: string;
  public readonly path: string;

  constructor(family: string, path: string) {
    this.family = family;
    this.path = path;
  }
}

/** 待检汉字（0x4E2D「中」）：cmap 覆盖才收录（滤掉纯符号/小语种/生僻字增补字体）。 */
const FQ_HAN_PROBE: number = 0x4E2D;

/** name 表 / cmap 表单次读取上限（异常大表按截断处理，解析越界自动跳过）。 */
const FQ_NAME_TABLE_LIMIT: number = 64 * 1024;
const FQ_CMAP_TABLE_LIMIT: number = 512 * 1024;

/** 进程级缓存：null = 未加载。 */
let cachedPromise: Promise<FqSystemFontEntry[]> | null = null;

/** 字体文件解析结果：族名 + 是否覆盖汉字。 */
class FqFontParseResult {
  public readonly family: string;
  public readonly han: boolean;

  constructor(family: string, han: boolean) {
    this.family = family;
    this.han = han;
  }
}

/** 读文件指定区间（越界/失败返回 null）。 */
function readRange(fd: number, position: number, length: number): ArrayBuffer | null {
  try {
    const buffer: ArrayBuffer = new ArrayBuffer(length);
    const read: number = fileIo.readSync(fd, buffer, { offset: position, length: length });
    if (read < length) {
      return null;
    }
    return buffer;
  } catch (error) {
    return null;
  }
}

/** 4 字节 tag 转 ASCII。 */
function asciiTag(buffer: ArrayBuffer, offset: number): string {
  const view: DataView = new DataView(buffer);
  let out: string = '';
  for (let i: number = 0; i < 4; i++) {
    out += String.fromCharCode(view.getUint8(offset + i));
  }
  return out;
}

/** UTF-16BE 解码（name 表平台 0/3 字符串）。 */
function decodeUtf16be(buffer: ArrayBuffer, start: number, length: number): string {
  const view: DataView = new DataView(buffer);
  let out: string = '';
  for (let i: number = 0; i + 1 < length; i += 2) {
    out += String.fromCharCode(view.getUint16(start + i, false));
  }
  return out;
}

/** Latin-1 解码（name 表平台 1 字符串）。 */
function decodeLatin1(buffer: ArrayBuffer, start: number, length: number): string {
  const view: DataView = new DataView(buffer);
  let out: string = '';
  for (let i: number = 0; i < length; i++) {
    out += String.fromCharCode(view.getUint8(start + i));
  }
  return out;
}

/** name 表取族名：优先中文（语言低字节 0x04）+ nameID 16（排版族），
 *  回退 nameID 1；全部为空返回空串。 */
function familyFromNameTable(table: ArrayBuffer): string {
  const view: DataView = new DataView(table);
  if (table.byteLength < 6) {
    return '';
  }
  const count: number = view.getUint16(2, false);
  const stringOffset: number = view.getUint16(4, false);
  let prefZh: string = '';
  let prefEn: string = '';
  let famZh: string = '';
  let famEn: string = '';
  let famAny: string = '';
  for (let i: number = 0; i < count; i++) {
    const rec: number = 6 + i * 12;
    if (rec + 12 > table.byteLength) {
      break;
    }
    const platform: number = view.getUint16(rec, false);
    const encoding: number = view.getUint16(rec + 2, false);
    const language: number = view.getUint16(rec + 4, false);
    const nameId: number = view.getUint16(rec + 6, false);
    const length: number = view.getUint16(rec + 8, false);
    const offset: number = view.getUint16(rec + 10, false);
    if (nameId !== 16 && nameId !== 1) {
      continue;
    }
    if (stringOffset + offset + length > table.byteLength) {
      continue;
    }
    let decoded: string = '';
    if (platform === 0 || (platform === 3 && (encoding === 1 || encoding === 10))) {
      decoded = decodeUtf16be(table, stringOffset + offset, length);
    } else if (platform === 1 && encoding === 0) {
      decoded = decodeLatin1(table, stringOffset + offset, length);
    } else {
      continue;
    }
    decoded = decoded.trim();
    if (decoded.length === 0) {
      continue;
    }
    const isZh: boolean = (language & 0xFF) === 0x04;
    const isEn: boolean = (language & 0xFF) === 0x09;
    if (nameId === 16) {
      if (isZh) {
        if (prefZh.length === 0) {
          prefZh = decoded;
        }
      } else if (isEn && prefEn.length === 0) {
        prefEn = decoded;
      }
    } else {
      if (isZh) {
        if (famZh.length === 0) {
          famZh = decoded;
        }
      } else if (isEn) {
        if (famEn.length === 0) {
          famEn = decoded;
        }
      } else if (famAny.length === 0) {
        famAny = decoded;
      }
    }
  }
  if (prefZh.length > 0) {
    return prefZh;
  }
  if (famZh.length > 0) {
    return famZh;
  }
  if (prefEn.length > 0) {
    return prefEn;
  }
  if (famEn.length > 0) {
    return famEn;
  }
  return famAny;
}

/** cmap 子表是否覆盖汉字（format 4 分段 / format 12 分组）；解析失败按覆盖处理（宁多勿漏）。 */
function cmapHasHan(cmap: ArrayBuffer, subtableOffset: number): boolean {
  const view: DataView = new DataView(cmap);
  if (subtableOffset + 2 > cmap.byteLength) {
    return true;
  }
  const format: number = view.getUint16(subtableOffset, false);
  if (format === 4) {
    if (subtableOffset + 14 > cmap.byteLength) {
      return true;
    }
    const segCount: number = Math.floor(view.getUint16(subtableOffset + 6, false) / 2);
    const endCodes: number = subtableOffset + 14;
    const startCodes: number = endCodes + segCount * 2 + 2;
    for (let i: number = 0; i < segCount; i++) {
      const endPos: number = endCodes + i * 2;
      const startPos: number = startCodes + i * 2;
      if (startPos + 2 > cmap.byteLength) {
        return true;
      }
      const end: number = view.getUint16(endPos, false);
      if (end < FQ_HAN_PROBE) {
        continue;
      }
      const start: number = view.getUint16(startPos, false);
      if (start <= FQ_HAN_PROBE && FQ_HAN_PROBE <= end) {
        return true;
      }
    }
    return false;
  }
  if (format === 12) {
    if (subtableOffset + 16 > cmap.byteLength) {
      return true;
    }
    const nGroups: number = view.getUint32(subtableOffset + 12, false);
    for (let i: number = 0; i < nGroups; i++) {
      const rec: number = subtableOffset + 16 + i * 12;
      if (rec + 12 > cmap.byteLength) {
        break;
      }
      const start: number = view.getUint32(rec, false);
      const end: number = view.getUint32(rec + 4, false);
      if (start <= FQ_HAN_PROBE && FQ_HAN_PROBE <= end) {
        return true;
      }
    }
    return false;
  }
  return true;
}

/** 选最优 cmap 子表并检汉字覆盖。 */
function cmapCoversHan(cmap: ArrayBuffer): boolean {
  const view: DataView = new DataView(cmap);
  if (cmap.byteLength < 4) {
    return true;
  }
  const numTables: number = view.getUint16(2, false);
  let bestRank: number = -1;
  let bestOffset: number = -1;
  for (let i: number = 0; i < numTables; i++) {
    const rec: number = 4 + i * 8;
    if (rec + 8 > cmap.byteLength) {
      break;
    }
    const platform: number = view.getUint16(rec, false);
    const encoding: number = view.getUint16(rec + 2, false);
    const offset: number = view.getUint32(rec + 4, false);
    let rank: number = -1;
    if (platform === 3 && encoding === 10) {
      rank = 4;
    } else if (platform === 0) {
      rank = 3;
    } else if (platform === 3 && encoding === 1) {
      rank = 2;
    }
    if (rank > bestRank && offset > 0 && offset < cmap.byteLength) {
      bestRank = rank;
      bestOffset = offset;
    }
  }
  if (bestOffset < 0) {
    return true;
  }
  return cmapHasHan(cmap, bestOffset);
}

/** 解析单个字体文件（TTF/OTF/TTC 首字体面）：返回族名 + 汉字覆盖，失败返回 null。 */
function parseFontFile(fd: number): FqFontParseResult | null {
  const head: ArrayBuffer | null = readRange(fd, 0, 12);
  if (head === null) {
    return null;
  }
  let sfnt: number = 0;
  const tag: string = asciiTag(head, 0);
  const version: number = new DataView(head).getUint32(0, false);
  if (tag === 'ttcf') {
    const ttcHead: ArrayBuffer | null = readRange(fd, 12, 4);
    if (ttcHead === null) {
      return null;
    }
    sfnt = new DataView(ttcHead).getUint32(0, false);
  } else if (version !== 0x00010000 && version !== 0x4F54544F && version !== 0x74727565) {
    return null;
  }
  const dirHead: ArrayBuffer | null = readRange(fd, sfnt, 12);
  if (dirHead === null) {
    return null;
  }
  const numTables: number = new DataView(dirHead).getUint16(4, false);
  if (numTables === 0 || numTables > 256) {
    return null;
  }
  const records: ArrayBuffer | null = readRange(fd, sfnt + 12, numTables * 16);
  if (records === null) {
    return null;
  }
  const recView: DataView = new DataView(records);
  let nameOffset: number = -1;
  let nameLength: number = 0;
  let cmapOffset: number = -1;
  let cmapLength: number = 0;
  for (let i: number = 0; i < numTables; i++) {
    const rec: number = i * 16;
    const tableTag: string = asciiTag(records, rec);
    const offset: number = recView.getUint32(rec + 8, false);
    const length: number = recView.getUint32(rec + 12, false);
    if (tableTag === 'name' && nameOffset < 0) {
      nameOffset = offset;
      nameLength = length;
    } else if (tableTag === 'cmap' && cmapOffset < 0) {
      cmapOffset = offset;
      cmapLength = length;
    }
  }
  if (nameOffset <= 0 || nameLength <= 0) {
    return null;
  }
  const nameTable: ArrayBuffer | null = readRange(fd, nameOffset, Math.min(nameLength, FQ_NAME_TABLE_LIMIT));
  if (nameTable === null) {
    return null;
  }
  const family: string = familyFromNameTable(nameTable);
  if (family.length === 0) {
    return null;
  }
  let han: boolean = true;
  if (cmapOffset > 0 && cmapLength > 4) {
    const cmapTable: ArrayBuffer | null = readRange(fd, cmapOffset, Math.min(cmapLength, FQ_CMAP_TABLE_LIMIT));
    if (cmapTable !== null) {
      han = cmapCoversHan(cmapTable);
    }
  }
  return new FqFontParseResult(family, han);
}

/** 探测字体文件（打开 + 解析；不可读/解析失败返回 null）。 */
function probeFontFile(path: string): FqFontParseResult | null {
  try {
    const file = fileIo.openSync(path, fileIo.OpenMode.READ_ONLY);
    try {
      return parseFontFile(file.fd);
    } finally {
      fileIo.closeSync(file);
    }
  } catch (error) {
    return null;
  }
}

/** 字体文件扩展名判定（ttf/otf/ttc）。 */
function isFontFileName(name: string): boolean {
  const lower: string = name.toLowerCase();
  return lower.endsWith('.ttf') || lower.endsWith('.otf') || lower.endsWith('.ttc');
}

/** 扫描目录：文件级字体条目（族名去重，含汉字过滤）。 */
function scanFontDir(dir: string, seen: Set<string>, entries: FqSystemFontEntry[]): void {
  let names: string[] = [];
  try {
    names = fileIo.listFileSync(dir);
  } catch (error) {
    return;
  }
  for (const name of names) {
    if (!isFontFileName(name)) {
      continue;
    }
    const path: string = `${dir}/${name}`;
    const probe: FqFontParseResult | null = probeFontFile(path);
    if (probe === null || !probe.han || seen.has(probe.family)) {
      continue;
    }
    seen.add(probe.family);
    entries.push(new FqSystemFontEntry(probe.family, path));
  }
}

/** 配置族名补充（无文件也可直引：主题应用中的动态字体）。 */
function addConfigFamily(name: string, seen: Set<string>, entries: FqSystemFontEntry[]): void {
  const trimmed: string = name.trim();
  if (trimmed.length === 0 || seen.has(trimmed)) {
    return;
  }
  seen.add(trimmed);
  entries.push(new FqSystemFontEntry(trimmed, ''));
}

/** 字体服务 API 枚举：逐名取描述符；可读文件按 name 表校正族名（不过滤
 *  生僻字增补字体如「汉仪旗黑 L3」——选中后常用字回退系统主题字体渲染）；
 *  不可读文件（主题字体私有目录）保留描述符路径与族名。返回收录数。 */
async function loadApiFontEntries(names: string[], seen: Set<string>,
  entries: FqSystemFontEntry[]): Promise<number> {
  const probes: Array<Promise<text.FontDescriptor | null>> = [];
  for (const fullName of names) {
    probes.push(text.getFontDescriptorByFullName(fullName, text.SystemFontType.ALL)
      .then((descriptor: text.FontDescriptor): text.FontDescriptor | null => descriptor)
      .catch((_error: BusinessError): text.FontDescriptor | null => null));
  }
  const descriptors: Array<text.FontDescriptor | null> = await Promise.all(probes);
  let added: number = 0;
  for (let i: number = 0; i < descriptors.length; i++) {
    const descriptor: text.FontDescriptor | null = descriptors[i];
    if (descriptor === null) {
      continue;
    }
    let family: string = (descriptor.fontFamily ?? '').trim();
    if (family.length === 0) {
      family = (descriptor.fullName ?? '').trim();
    }
    if (family.length === 0) {
      family = names[i].trim();
    }
    let path: string = (descriptor.path ?? '').trim();
    if (path.indexOf('file://') === 0) {
      path = path.substring('file://'.length);
    }
    if (path.length > 0) {
      const probe: FqFontParseResult | null = probeFontFile(path);
      if (probe !== null && probe.family.length > 0) {
        family = probe.family;
      }
      // probe === null：不可读（主题字体私有目录），保留描述符路径与族名
    }
    if (family.length === 0 || seen.has(family)) {
      continue;
    }
    seen.add(family);
    entries.push(new FqSystemFontEntry(family, path));
    added++;
  }
  return added;
}

/** 全量系统字体列表（字体服务 API 主链路，无结果时回退文件扫描 + 配置族名）。 */
async function loadSystemFontList(): Promise<FqSystemFontEntry[]> {
  const seen: Set<string> = new Set<string>();
  const entries: FqSystemFontEntry[] = [];
  let apiCount: number = 0;
  let apiFailed: boolean = false;
  try {
    const names: string[] = await text.getSystemFontFullNamesByType(text.SystemFontType.ALL);
    apiCount = await loadApiFontEntries(names, seen, entries);
  } catch (error) {
    apiFailed = true;
  }
  if (apiCount === 0) {
    const dirs: string[] = [];
    try {
      for (const dir of font.getUIFontConfig().fontDir) {
        const trimmed: string = dir.trim();
        if (trimmed.length > 0 && dirs.indexOf(trimmed) < 0) {
          dirs.push(trimmed);
        }
      }
    } catch (error) {
      // 配置读取失败仅走回退目录
    }
    if (dirs.indexOf('/system/fonts') < 0) {
      dirs.push('/system/fonts');
    }
    for (const dir of dirs) {
      scanFontDir(dir, seen, entries);
    }
    try {
      const config: font.UIFontConfig = font.getUIFontConfig();
      for (const generic of config.generic) {
        addConfigFamily(generic.family, seen, entries);
        for (const alias of generic.alias) {
          addConfigFamily(alias.name, seen, entries);
        }
      }
    } catch (error) {
      // 忽略配置读取失败
    }
  }
  const families: string[] = [];
  for (const entry of entries) {
    families.push(entry.family);
  }
  hilog.info(0x0001, 'FqSystemFonts', 'load api=%{public}d failed=%{public}d total=%{public}d fonts=%{public}s',
    apiCount, apiFailed ? 1 : 0, entries.length, families.join(','));
  return entries;
}

/** 全量系统字体列表（Promise 进程内缓存）。 */
export function fqSystemFontListAsync(): Promise<FqSystemFontEntry[]> {
  if (cachedPromise === null) {
    cachedPromise = loadSystemFontList();
  }
  return cachedPromise;
}

/** 按族名取字体文件路径（无文件返回空串）。 */
export async function fqSystemFontPathOfAsync(family: string): Promise<string> {
  const entries: FqSystemFontEntry[] = await fqSystemFontListAsync();
  for (const entry of entries) {
    if (entry.family === family && entry.path.length > 0) {
      return entry.path;
    }
  }
  return '';
}
