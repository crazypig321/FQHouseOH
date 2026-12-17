/**
 * 缓存导出（章节缓存 → 合并 txt / 剧集缓存 → mp4 副本）。
 *
 * 对齐 musicfreeOH PathConst 的公共下载目录方案：
 * - 导出目录固定为公共 Download/<bundleName>/（fileUri 同步构造，无沙箱回落）；
 * - 目录不可用时通过 DOWNLOAD 模式 save（免弹窗）让系统自动重建
 *   Download/包名/ 并授予持久化权限，随后清理预置的占位空文件；
 * - 授权后直接 fs 写入（应用仅可访问自己包名子树，FAQ 67 语义）。
 */

import { common } from '@kit.AbilityKit';
import { bundleManager } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { fileIo as fs, fileUri, picker } from '@kit.CoreFileKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { FqCachedEpisode, FqDramaCacheStore } from './FqDramaCacheStore';
import { FqChapterCacheStore } from './FqChapterCacheStore';
import { FqLocalBookStore } from './FqLocalBookStore';

const TAG: string = 'FqCacheExport';

let downloadRoot: string = '';

/** 文件名清洗：去非法字符与首尾空白，超长截断，空结果回退 fallback。 */
function fqSanitizeName(raw: string, fallback: string): string {
  let name: string = raw.replace(/[\\/:*?"<>|]/g, ' ').trim();
  if (name.length > 80) {
    name = name.substring(0, 80).trim();
  }
  return name.length > 0 ? name : fallback;
}

/** 导出目录名（= 应用包名，Download/ 下的固定子目录；弹窗提示文案用）。 */
export function fqExportDirName(): string {
  try {
    const bundleInfo: bundleManager.BundleInfo =
      bundleManager.getBundleInfoForSelfSync(bundleManager.BundleFlag.GET_BUNDLE_INFO_DEFAULT);
    if (bundleInfo.name.length > 0) {
      return bundleInfo.name;
    }
  } catch (error) {
    // 回退默认名
  }
  return 'FQHouseOH';
}

/** 同步构造公共下载目录 Download/<bundleName>/ 路径；失败回退沙箱 export 目录。 */
function resolveDownloadRoot(context: common.Context): string {
  try {
    const bundleInfo: bundleManager.BundleInfo =
      bundleManager.getBundleInfoForSelfSync(bundleManager.BundleFlag.GET_BUNDLE_INFO_DEFAULT);
    const dirPath: string =
      new fileUri.FileUri('file://docs/storage/Users/currentUser/Download/' + bundleInfo.name).path;
    if (dirPath.length > 0) {
      return dirPath;
    }
  } catch (error) {
    hilog.warn(0x0001, TAG, 'resolve download root failed');
  }
  return `${context.filesDir}/export`;
}

/** 探测目录可写性：不存在则尝试直接 mkdir（公共 Download 下通常被拒绝）。 */
function probeWritable(dir: string): boolean {
  try {
    if (!fs.accessSync(dir)) {
      fs.mkdirSync(dir, true);
    }
    return true;
  } catch (error) {
    return false;
  }
}

/** DOWNLOAD 模式保存（免弹窗）：系统自动重建 Download/包名/ 并授予持久化权限。 */
async function rebuildViaDownloadMode(context: common.Context): Promise<void> {
  try {
    const docPicker: picker.DocumentViewPicker = new picker.DocumentViewPicker(context);
    const saveOptions: picker.DocumentSaveOptions = new picker.DocumentSaveOptions();
    saveOptions.pickerMode = picker.DocumentPickerMode.DOWNLOAD;
    const uris: string[] = await docPicker.save(saveOptions);
    for (const u of uris) {
      try {
        const placeholder: string = new fileUri.FileUri(u).path;
        // 防御：仅清理 0 字节占位空文件，任何有内容的文件（含历史导出）一律不动
        if (fs.accessSync(placeholder) && fs.statSync(placeholder).size === 0) {
          fs.unlinkSync(placeholder);
        }
      } catch (error) {
        // 占位文件清理失败不影响目录可用性
      }
    }
  } catch (error) {
    // 重建失败由外层探测兜底
  }
}

/** 确保导出根目录就绪（懒解析 + 按需 DOWNLOAD 模式重建）；不可用抛错。 */
async function ensureExportRoot(context: common.Context): Promise<string> {
  if (downloadRoot.length === 0) {
    downloadRoot = resolveDownloadRoot(context);
  }
  if (probeWritable(downloadRoot)) {
    return downloadRoot;
  }
  hilog.info(0x0001, TAG, `download root missing, rebuild via download mode: ${downloadRoot}`);
  await rebuildViaDownloadMode(context);
  if (probeWritable(downloadRoot)) {
    hilog.info(0x0001, TAG, `download root rebuilt: ${downloadRoot}`);
    return downloadRoot;
  }
  throw new Error('导出目录不可用，请重试');
}

/** 全本导出结果：文件路径 + 已导出章数 / 目录总章数（不等说明有未缓存章节被跳过）。 */
export class FqExportedBook {
  readonly path: string;
  readonly exportedChapters: number;
  readonly totalChapters: number;

  constructor(path: string, exportedChapters: number, totalChapters: number) {
    this.path = path;
    this.exportedChapters = exportedChapters;
    this.totalChapters = totalChapters;
  }

  get partial(): boolean {
    return this.exportedChapters < this.totalChapters;
  }
}

/** 导出正文空白标记：空白 + 零宽空格 + BOM（对齐 fqapp _exportBlankMarkers）。 */
const EXPORT_BLANK_MARKERS_RE: RegExp = /[\s\u200B\uFEFF]/g;

/** 导出正文段落首尾不可见标记（对齐 fqapp _edgeMarkers）。 */
const EXPORT_EDGE_MARKERS_RE: RegExp = /^[\u200B\uFEFF]+|[\u200B\uFEFF]+$/g;

/** 段落是否含可导出正文：去除空白与零宽字符后非空（零宽空段整段丢弃）。 */
function hasExportText(line: string): boolean {
  return line.replace(EXPORT_BLANK_MARKERS_RE, '').length > 0;
}

/**
 * 导出正文规范化（对齐 fqapp #395/#396）：段落修剪去零宽标记、丢弃零宽/纯空白空段、
 * 去掉与章节标题重复的正文首段；无可导出正文返回 null（该章按未缓存跳过）。
 */
function normalizeExportBody(text: string, chapterTitle: string): string | null {
  const paragraphs: string[] = [];
  const lines: string[] = text.replace(/\r\n?/g, '\n').replace(/\u00A0/g, ' ').split('\n');
  for (const line of lines) {
    const trimmed: string = line.trim().replace(EXPORT_EDGE_MARKERS_RE, '').trim();
    if (hasExportText(trimmed)) {
      paragraphs.push(trimmed);
    }
  }
  const wanted: string = chapterTitle.replace(/\s+/g, '');
  if (wanted.length > 0 && paragraphs.length > 0
    && paragraphs[0].replace(/\s+/g, '') === wanted) {
    paragraphs.splice(0, 1);
  }
  return paragraphs.length > 0 ? paragraphs.join('\n') : null;
}

/** 章节头规范化：标题本身是「第X章」行则原样，否则补「第N章」前缀，保证重新导入可切分。 */
function chapterHeader(title: string, index: number): string {
  const trimmed: string = title.trim();
  if (FqLocalBookStore.isChapterTitleLine(trimmed)) {
    return trimmed;
  }
  return trimmed.length > 0 ? `第${index}章 ${trimmed}` : `第${index}章`;
}

/**
 * 导出一本缓存书：按 catalog 章节顺序合并已缓存正文，
 * 直接写入 Download/<包名>/书名.txt；返回导出文件路径与章数统计。
 * 无目录或全部章节未缓存时抛错。
 */
export async function fqExportCachedBook(context: common.Context, bookId: string): Promise<FqExportedBook> {
  const catalog = FqChapterCacheStore.catalog(bookId);
  if (catalog === null) {
    throw new Error('未找到缓存目录数据');
  }
  const parts: string[] = [];
  let exported: number = 0;
  for (const chapter of catalog.chapters) {
    const text: string = FqChapterCacheStore.read(bookId, chapter.itemId);
    const body: string | null = normalizeExportBody(text, chapter.title);
    if (body === null) {
      continue;
    }
    exported++;
    parts.push(chapterHeader(chapter.title, exported));
    parts.push('');
    parts.push(body);
    parts.push('');
    parts.push('');
  }
  if (exported === 0) {
    throw new Error('暂无已缓存章节可导出');
  }
  const root: string = await ensureExportRoot(context);
  const path: string = `${root}/${fqSanitizeName(catalog.title, bookId)}.txt`;
  let file: fs.File | null = null;
  try {
    file = fs.openSync(path, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
    fs.writeSync(file.fd, parts.join('\n'));
    fs.closeSync(file);
    hilog.info(0x0001, TAG, `export book ok: ${path} chapters=${exported}/${catalog.chapters.length}`);
    return new FqExportedBook(path, exported, catalog.chapters.length);
  } catch (error) {
    const err = error as BusinessError;
    hilog.error(0x0001, TAG, `export book failed: ${path} code=${err.code} msg=${err.message}`);
    if (file !== null) {
      try {
        fs.closeSync(file);
      } catch (closeError) {
        // 忽略
      }
    }
    throw new Error('导出失败，请重试');
  }
}

/**
 * 导出一集缓存剧集：在 Download/<包名>/<剧名>/ 下创建
 * 第N集 标题.mp4 后拷入缓存正文；返回导出文件路径。
 * 源文件缺失时抛错。
 */
export async function fqExportCachedEpisode(context: common.Context,
  episode: FqCachedEpisode): Promise<string> {
  const srcPath: string = FqDramaCacheStore.filePath(episode.itemId);
  let exists: boolean = false;
  try {
    exists = fs.accessSync(srcPath);
  } catch (error) {
    exists = false;
  }
  if (!exists) {
    throw new Error('缓存文件缺失，请重新下载');
  }
  const root: string = await ensureExportRoot(context);
  const seriesDir: string = `${root}/${fqSanitizeName(episode.seriesTitle, episode.seriesId)}`;
  if (!probeWritable(seriesDir)) {
    throw new Error('创建剧集目录失败，请重试');
  }
  const path: string = `${seriesDir}/${
    fqSanitizeName(`第${episode.index}集 ${episode.title}`, episode.itemId)}.mp4`;
  let file: fs.File | null = null;
  try {
    file = fs.openSync(path, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
    fs.copyFileSync(srcPath, file.fd);
    fs.closeSync(file);
    hilog.info(0x0001, TAG, `export episode ok: ${path}`);
    return path;
  } catch (error) {
    const err = error as BusinessError;
    hilog.error(0x0001, TAG, `export episode failed: ${path} code=${err.code} msg=${err.message}`);
    if (file !== null) {
      try {
        fs.closeSync(file);
      } catch (closeError) {
        // 忽略
      }
    }
    throw new Error('导出失败，请重试');
  }
}

/**
 * 确保 Download/<包名>/<subdir>/ 子目录就绪（复用导出根目录体系：
 * 懒解析 + 按需 DOWNLOAD 模式重建持久授权），返回子目录绝对路径；不可用抛错。
 * 供自定义字体等需要在公共下载目录下长期存放文件的场景使用。
 */
export async function fqEnsureDownloadSubdir(context: common.Context, subdir: string): Promise<string> {
  const root: string = await ensureExportRoot(context);
  const dir: string = `${root}/${subdir}`;
  if (!probeWritable(dir)) {
    throw new Error('创建目录失败，请重试');
  }
  return dir;
}

/**
 * 通用文本导出：直接写入 Download/<包名>/<fileName>（复用缓存导出目录体系），
 * 返回文件路径。供日志页导出 TXT 使用。
 */
/**
 * 子目录文本导出：写入 Download/<包名>/<subdir>/<fileName>（如「书源」文件夹），
 * 复用下载目录体系（DOWNLOAD 模式重建/持久化授权），返回文件路径。
 */
export async function fqExportTextFileSubdir(context: common.Context, subdir: string,
  fileName: string, text: string): Promise<string> {
  const root: string = await ensureExportRoot(context);
  const dir: string = `${root}/${fqSanitizeName(subdir, 'exports')}`;
  if (!probeWritable(dir)) {
    throw new Error('创建导出目录失败，请重试');
  }
  const path: string = `${dir}/${fqSanitizeName(fileName, 'export.txt')}`;
  let file: fs.File | null = null;
  try {
    file = fs.openSync(path, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
    fs.writeSync(file.fd, text);
    fs.closeSync(file);
    hilog.info(0x0001, TAG, `export text(subdir) ok: ${path} bytes=${text.length}`);
    return path;
  } catch (error) {
    const err = error as BusinessError;
    hilog.error(0x0001, TAG, `export text(subdir) failed: ${path} code=${err.code} msg=${err.message}`);
    if (file !== null) {
      try {
        fs.closeSync(file);
      } catch (closeError) {
        // 忽略
      }
    }
    throw new Error('导出失败，请重试');
  }
}

export async function fqExportTextFile(context: common.Context, fileName: string,
  text: string): Promise<string> {
  const root: string = await ensureExportRoot(context);
  const path: string = `${root}/${fqSanitizeName(fileName, 'logs.txt')}`;
  let file: fs.File | null = null;
  try {
    file = fs.openSync(path, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
    fs.writeSync(file.fd, text);
    fs.closeSync(file);
    hilog.info(0x0001, TAG, `export text ok: ${path} bytes=${text.length}`);
    return path;
  } catch (error) {
    const err = error as BusinessError;
    hilog.error(0x0001, TAG, `export text failed: ${path} code=${err.code} msg=${err.message}`);
    if (file !== null) {
      try {
        fs.closeSync(file);
      } catch (closeError) {
        // 忽略
      }
    }
    throw new Error('导出失败，请重试');
  }
}
