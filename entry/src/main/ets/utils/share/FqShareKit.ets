/**
 * 分享功能工具（Deep Linking fqhouse:// scheme + 系统分享面板 systemShare）：
 * - 源端：shareRead/shareListen/shareComic/shareVideo/shareListenVideo（五页分享
 *   直达）与 shareShelf（书架多选/整架分享）构建 fqhouse://open?d=<JSON> 链接
 *   （在线内容携带分享方进度短键 ci/dp/ei/ps/ct），拉起系统分享面板（华为
 *   分享跨设备 / 复制 / 第三方渠道）；书架批量分享时
 *   在线作品生成书单链接、本地导入书以正文文件本体一并进面板；书旗来源
 *   目标端同款后端可按 id 自取，正常分享；
 * - 碰一碰 / 隔空手势（握拳）分享：setupHarmonyShare() 进程内一次注册
 *   harmonyShare 事件，触发时按导航栈顶页面构建分享内容；五页在线内容
 *   带封面缩略图（下载压缩 32KB 内），书架 Tab 多选分享所选、普通态整架
 *   （书单链接按编码长度预算截断，防 want 超限分享服务拉起失败）；
 *   构建异常 / 无内容统一 reject，避免分享 UI 悬挂卡死；
 * - 目标端：parseUri() 在 EntryAbility onCreate/onNewWant 解析分享链接、
 *   parseFileUri() 解析文件打开（本地书 .txt/.epub，skills FileOpen），
 *   applyPending() 五场景直达对应页面：链接带分享进度且本机同场景也有进度
 *   时弹窗二选一——从分享处观看（更新进度）/ 保持我的进度（本次不写，退出
 *   后仍本机进度）；仅分享进度时直达分享位置正常记录，无分享进度跟随本机；
 *   书旗/七猫走 openShuqiReader/openQimaoReader 只读链路（链接带进度按 ci/dp 定位），书架载荷
 *   幂等导入书架（fqStoreBus 自动通知刷新），本地书文件导入书架并直达阅读页；
 * - module.json5 skills 注册 scheme fqhouse + host open（action viewData）
 *   与 file 打开（general.plain-text / general.epub，linkFeature FileOpen）。
 */

import { common, Want } from '@kit.AbilityKit';
import { window } from '@kit.ArkUI';
import { systemShare, harmonyShare } from '@kit.ShareKit';
import { uniformTypeDescriptor as utd } from '@kit.ArkData';
import { fileIo, fileUri } from '@kit.CoreFileKit';
import { http } from '@kit.NetworkKit';
import { image } from '@kit.ImageKit';
import { url, util } from '@kit.ArkTS';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { appState } from '../../entryability/AppState';
import { fqLogicalIndexOf } from '../../model/FqTabsModels';
import { FQ_SHUQI_BOOK_ID_PREFIX } from '../../model/FqShuqiModels';
import { FQ_QIMAO_BOOK_ID_PREFIX } from '../../model/FqQimaoModels';
import { FqShelfItem, FqShelfStore } from '../../core/FqShelfStore';
import { FqLocalBookStore } from '../../core/FqLocalBookStore';
import { fqIsLegadoShelfId } from '../../core/FqLegadoShelf';
import { fqLegadoSources } from '../../core/FqLegadoSources';
import { FqReplaceRule, FqReplaceRules } from '../../core/FqReplaceRules';
import { FqBackend } from '../../core/FqBackend';
import { fqAudioSession } from '../../core/FqAudioSession';
import { FqCustomReaderFont, FqReaderProgress, FqReaderStore } from '../../core/FqReaderStore';
import { fqEnsureDownloadSubdir } from '../../core/FqCacheExport';
import { FqVoiceRule, FqVoiceRuleStore, fqParseVoiceRulesText } from '../../core/FqVoiceAiRules';
import { FqHttpTts, FqHttpTtsEngine } from '../../core/FqHttpTts';
import { FqTtsEngineStore } from '../../core/FqTtsEngineStore';
import { fqReaderSettingsBus } from '../../core/FqReaderSettingsBus';
import { fqStoreBus } from '../../core/FqStoreBus';
import { FQ_THEME_FILE_MAGIC, FQ_THEME_FILE_SUFFIX, FqThemeImportResult,
  fqImportThemeFile } from '../../core/FqReaderThemeFile';
import { FqLibraryBackup, FqLibraryBackupData, FqLibraryBackupRestoreResult,
  FQ_BACKUP_MAX_BYTES } from '../../core/FqLibraryBackup';
import { FqAudioHistory, FqListenRecord } from '../../core/FqAudioHistory';
import { FqWatchedProgress, FqWatchedStore } from '../../core/FqWatchedStore';
import { FqVoiceCast } from '../../core/FqVoiceCast';
import { FQ_VOICECAST_SHARE_SCENE, FqVoiceCastImportResult,
  buildVoiceCastPayload, importVoiceCastPayload } from '../FqVoiceCastConfig';
import { DialogManager } from '../DialogUtils';
import { fqParseObject, fqStr, fqAsArray, fqAsRecord, fqEmptyRecord,
  fqShallowMergeInto } from '../../core/FqJson';
import { FqChapter, fqKindToTab } from '../../model/FqModels';
import { FqShuqiToc } from '../../model/FqShuqiModels';
import { FqQimaoToc } from '../../model/FqQimaoModels';
import {
  ReaderNavParams,
  ListenNavParams,
  PlayerNavParams,
  ListenVideoNavParams,
  ComicNavParams,
  ROUTE_READER2,
  ROUTE_LEGADO_SOURCES,
  ROUTE_REPLACE_RULES,
  ROUTE_LISTEN,
  ROUTE_PLAYER,
  ROUTE_LISTEN_VIDEO,
  ROUTE_COMIC,
  ROUTE_VOICE_AI_RULES,
  ROUTE_TTS_ENGINES,
  ROUTE_VOICE_CASTS,
  ROUTE_READER_THEMES,
} from '../../model/FqNavModels';
import { NavPathUtils } from '../NavPathUtils';

const DOMAIN = 0x0000;
/** 文件打开文本类文件（主题）读取上限（含内嵌背景图 base64）。 */
const FQ_FILE_OPEN_TEXT_MAX_BYTES: number = 16 * 1024 * 1024;
/** 分享链接协议（module.json5 skills 注册）。 */
const FQ_SHARE_SCHEME: string = 'fqhouse';
/** 分享链接 host（与 skills 注册一致）。 */
const FQ_SHARE_HOST: string = 'open';
/** 场景：阅读（小说）。 */
const FQ_SHARE_SCENE_READ: string = 'read';
/** 场景：漫画阅读。 */
const FQ_SHARE_SCENE_COMIC: string = 'comic';
/** 场景：听书（kind 直接为听书 tab）。 */
const FQ_SHARE_SCENE_LISTEN: string = 'listen';
/** 场景：视频（短剧 / 漫剧）。 */
const FQ_SHARE_SCENE_VIDEO: string = 'video';
/** 场景：听视频（听剧模式）。 */
const FQ_SHARE_SCENE_LISTEN_VIDEO: string = 'listenVideo';
/** 场景：书架书单（目标端导入书架）。 */
const FQ_SHARE_SCENE_SHELF: string = 'shelf';
/** 场景：Legado 书源（链接载荷 src=书源 JSON 串数组，目标端打开即导入）。 */
const FQ_SHARE_SCENE_LEGADO: string = 'legadoSources';
/** 场景：正文替换规则（链接载荷 rr=规则记录数组，目标端打开即导入并跳转规则页）。 */
const FQ_SHARE_SCENE_REPLACE_RULES: string = 'replaceRules';
/** 场景：网页资源库一键导入（链接载荷 type + url + fallbackUrl，目标端下载后调用对应导入器）。 */
const FQ_SHARE_SCENE_IMPORT: string = 'import';
/** 分享进度短键：章下标（阅读/漫画/听书目录序，0 起）。 */
const FQ_SHARE_KEY_CHAPTER: string = 'ci';
/** 分享进度短键：段定位（阅读 p段:字符 / 漫画 img:N；缺省章首）。 */
const FQ_SHARE_KEY_DOM_POS: string = 'dp';
/** 分享进度短键：集 itemId（视频/听视频）。 */
const FQ_SHARE_KEY_EPISODE: string = 'ei';
/** 分享进度短键：章/集内定位秒。 */
const FQ_SHARE_KEY_POSITION: string = 'ps';
/** 分享进度短键：听书章内字幕锚点（≤40 字符，匹配失败回退 ps）。 */
const FQ_SHARE_KEY_CUE: string = 'ct';
/** 单次书架分享条目上限（链接载荷保护，超出截断）。 */
const FQ_SHARE_MAX_BOOKS: number = 300;
/** 单次书架分享本地书文件上限（超出截断，避免一次传输过大）。 */
const FQ_SHARE_MAX_LOCAL_BOOKS: number = 10;
/** 书单链接编码后长度上限（want 分发有体积阈值，超限分享服务拉起失败，超出截断）。 */
const FQ_SHARE_SHELF_LINK_MAX: number = 16000;
/** 分享缩略图体积上限（系统分享硬限制 32KB 内，超限降档，全档超限弃用退默认图标）。 */
const FQ_SHARE_THUMB_MAX_BYTES: number = 30 * 1024;
/** 缩略图压缩档：最长边 px / 编码格式 / 质量。WebP 同画质体积约小 30%，优先 WebP
 *  抬高分辨率与质量；超预算先降质量、再降分辨率（分辨率对观感影响大于压缩噪点）。 */
interface FqThumbRung {
  maxSide: number;
  format: string;
  quality: number;
}
const FQ_SHARE_THUMB_RUNGS: FqThumbRung[] = [
  { maxSide: 448, format: 'image/webp', quality: 80 },
  { maxSide: 384, format: 'image/webp', quality: 70 },
  { maxSide: 384, format: 'image/jpeg', quality: 78 },
  { maxSide: 384, format: 'image/jpeg', quality: 60 },
  { maxSide: 320, format: 'image/jpeg', quality: 56 },
  { maxSide: 256, format: 'image/jpeg', quality: 50 },
];

/** 栈顶分享构建结果：分享记录集 + 首链接封面（面板 / 碰一碰预览缩略图用）。 */
class FqTopShareResult {
  /** 分享记录集（空数组 = 无可分享内容，reject 无内容）。 */
  records: systemShare.SharedRecord[] = [];
  /** 首链接记录封面 URL（缩略图下载用；无封面为空串）。 */
  coverUrl: string = '';
}

/** 分享链接携带的分享方进度（解析自 ci/dp/ei/ps/ct 短键；chapterIndex<0 且
 * episodeItemId 为空 = 链接未带进度）。 */
class FqSharedProgress {
  /** 章/集下标（阅读/漫画/听书目录序，0 起；-1 未携带）。 */
  chapterIndex: number = -1;
  /** 段定位（阅读 p段:字符 / 漫画 img:N；空 = 章首）。 */
  domPos: string = '';
  /** 集 itemId（视频/听视频；空 = 未携带）。 */
  episodeItemId: string = '';
  /** 章/集内定位秒（0 = 起始）。 */
  positionSec: number = 0;
  /** 听书章内字幕锚点（匹配失败回退 positionSec）。 */
  cueText: string = '';
}

/** 分享功能（源端构建链接拉起分享面板 / 目标端解析导入）。 */
export class FqShareKit {
  /** 目标端待处理分享载荷（onCreate / onNewWant 解析，Index 挂载后消费）。 */
  private static pendingPayload: Record<string, Object> | null = null;
  /** 目标端待处理本地书文件 URI（文件打开 skills 命中，Index 挂载后消费）。 */
  private static pendingFileUri: string | null = null;
  /** 碰一碰 / 隔空手势分享是否已注册（进程内一次）。 */
  private static harmonyShareReady: boolean = false;

  /** 目标端是否存在待处理的分享载荷。 */
  public static hasPending(): boolean {
    return FqShareKit.pendingPayload !== null || FqShareKit.pendingFileUri !== null;
  }

  /** 作品是否可分享（书旗目标端按 id 自取、本地书走文件分享，均可分享）。 */
  public static isShareableId(id: string): boolean {
    return id.length > 0;
  }

  /**
   * 阅读页分享：直达目标设备阅读页（链接携带分享时进度；目标端本机也有进度
   * 时弹窗二选一）。本地导入书改分享正文文件本体；返回 false 表示当前书籍不可分享。
   */
  public static shareRead(): boolean {
    return FqShareKit.shareContent(FQ_SHARE_SCENE_READ, ReaderNavParams.id,
      ReaderNavParams.kind, ReaderNavParams.title, ReaderNavParams.cover);
  }

  /** 听书页分享：直达目标设备听书页（链接携带分享时进度；目标端本机也有收听历史时弹窗二选一）。 */
  public static shareListen(): boolean {
    return FqShareKit.shareContent(FQ_SHARE_SCENE_LISTEN, fqAudioSession.bookId,
      fqAudioSession.tab, fqAudioSession.title, fqAudioSession.cover);
  }

  /** 播放页分享：直达目标设备播放页（链接携带分享时进度；目标端本机也有观看记录时弹窗二选一）。 */
  public static shareVideo(): boolean {
    return FqShareKit.shareContent(FQ_SHARE_SCENE_VIDEO, PlayerNavParams.contentId,
      PlayerNavParams.kind, PlayerNavParams.title, PlayerNavParams.cover);
  }

  /** 听视频页分享：直达目标设备听视频页（链接携带分享时进度；目标端本机也有观看记录时弹窗二选一）。 */
  public static shareListenVideo(): boolean {
    return FqShareKit.shareContent(FQ_SHARE_SCENE_LISTEN_VIDEO, ListenVideoNavParams.contentId,
      ListenVideoNavParams.kind, ListenVideoNavParams.title, ListenVideoNavParams.cover);
  }

  /** 漫画阅读页分享：直达目标设备漫画页（链接携带分享时进度；目标端本机也有进度时弹窗二选一）。 */
  public static shareComic(): boolean {
    return FqShareKit.shareContent(FQ_SHARE_SCENE_COMIC, ComicNavParams.id,
      'manga', ComicNavParams.title, ComicNavParams.cover);
  }

  /**
   * 书架分享（多选 / 整架）：在线作品生成书单链接（目标端打开直接幂等导入
   * 书架），本地导入书以正文文件本体一并进入分享面板（接收方用本应用打开
   * 自动导入书架，单次最多 10 本）；全部无内容返回 false。
   */
  public static shareShelf(items: FqShelfItem[], title: string): boolean {
    const records: systemShare.SharedRecord[] = FqShareKit.buildShelfRecords(items, title);
    if (records.length === 0) {
      return false;
    }
    return FqShareKit.showRecords(records);
  }

  /**
   * 分角色朗读方案分享（单 / 批量）：构建配置链接（方案 + 引用引擎记录，
   * 不含引擎密钥）拉起系统分享面板；目标端打开链接幂等导入。
   */
  public static shareVoiceCasts(casts: FqVoiceCast[]): boolean {
    if (casts.length === 0) {
      return false;
    }
    const payload: Record<string, Object> = buildVoiceCastPayload(casts);
    const record: systemShare.SharedRecord = {
      utd: utd.UniformDataType.HYPERLINK,
      content: FqShareKit.buildUri(payload),
      title: casts.length === 1 ? casts[0].name : `分角色朗读方案·${casts.length} 个`,
      description: '番茄之家',
    };
    return FqShareKit.showRecord(record);
  }

  /**
   * 导出文件分享（书源 JSON 等）：拉起系统分享面板，接收方可保存/转发送该文件。
   * path 为公共下载目录或沙箱内已有文件路径。
   */
  public static shareExportFile(path: string, title: string, description: string): boolean {
    if (path.length === 0) {
      return false;
    }
    try {
      const record: systemShare.SharedRecord = {
        utd: utd.UniformDataType.PLAIN_TEXT,
        uri: fileUri.getUriFromPath(path),
        title,
        description,
      };
      return FqShareKit.showRecord(record);
    } catch (error) {
      hilog.error(DOMAIN, 'FqShare', 'share export file failed: %{public}s', `${error}`);
      return false;
    }
  }

  /**
   * Legado 书源链接分享：把书源 JSON 压进 fqhouse:// 链接（按体积预算截断），
   * 目标端打开链接即导入书源并跳转书源管理页；返回实际分享数量（0 = 全部超限）。
   */
  public static shareLegadoSources(sourceJsons: string[]): number {
    if (sourceJsons.length === 0) {
      return 0;
    }
    const items: string[] = [];
    let budget: number = 0;
    for (const json of sourceJsons) {
      if (json.trim().length === 0) {
        continue;
      }
      const enc: number = encodeURIComponent(json).length + 2;
      if (budget + enc > FQ_SHARE_SHELF_LINK_MAX) {
        break;
      }
      budget += enc;
      items.push(json);
    }
    if (items.length === 0) {
      return 0;
    }
    const payload: Record<string, Object> = fqEmptyRecord();
    payload['s'] = FQ_SHARE_SCENE_LEGADO;
    payload['src'] = items;
    const record: systemShare.SharedRecord = {
      utd: utd.UniformDataType.HYPERLINK,
      content: FqShareKit.buildUri(payload),
      title: `Legado 书源·${items.length} 个`,
      description: '番茄之家·Legado 书源（用番茄之家打开自动导入）',
    };
    return FqShareKit.showRecord(record) ? items.length : 0;
  }

  /**
   * 正文替换规则链接分享：把规则记录压进 fqhouse:// 链接；目标端打开链接即导入规则
   * 并跳转正文规则页。链接体积装不下全部规则时返回 0 且不弹分享面板（调用方回退
   * JSON 文件分享，避免只分享出前 N 条造成条数缺失）。
   */
  public static shareReplaceRules(rules: FqReplaceRule[]): number {
    if (rules.length === 0) {
      return 0;
    }
    const items: Record<string, Object>[] = [];
    let budget: number = 0;
    for (const rule of rules) {
      const rec: Record<string, Object> = rule.toRecord();
      const enc: number = encodeURIComponent(JSON.stringify(rec)).length + 2;
      if (budget + enc > FQ_SHARE_SHELF_LINK_MAX) {
        break;
      }
      budget += enc;
      items.push(rec);
    }
    if (items.length < rules.length) {
      return 0;
    }
    const payload: Record<string, Object> = fqEmptyRecord();
    payload['s'] = FQ_SHARE_SCENE_REPLACE_RULES;
    payload['rr'] = items;
    const record: systemShare.SharedRecord = {
      utd: utd.UniformDataType.HYPERLINK,
      content: FqShareKit.buildUri(payload),
      title: `正文替换规则·${items.length} 条`,
      description: '番茄之家·正文替换规则（用番茄之家打开自动导入）',
    };
    return FqShareKit.showRecord(record) ? items.length : 0;
  }

  /** 正文替换规则分享接收：按 id 合并导入并跳转正文规则页。 */
  private static applyReplaceRules(rec: Record<string, Object>): void {
    const list: Object[] | null = fqAsArray(rec['rr']);
    if (list === null || list.length === 0) {
      return;
    }
    const rules: FqReplaceRule[] = [];
    for (const value of list) {
      const record: Record<string, Object> | null = fqAsRecord(value);
      if (record === null) {
        continue;
      }
      const rule: FqReplaceRule | null = FqReplaceRule.fromRecord(record);
      if (rule !== null) {
        rules.push(rule);
      }
    }
    if (rules.length === 0) {
      FqShareKit.toast('未找到有效的替换规则');
      return;
    }
    const added: number = FqReplaceRules.merge(rules);
    FqShareKit.toast(added > 0 ? `已导入 ${added} 条正文替换规则` : '规则已存在，未重复导入');
    NavPathUtils.push(ROUTE_REPLACE_RULES);
  }

  /** Legado 书源分享接收：导入书源并跳转书源管理页（同地址幂等覆盖）。 */
  private static applyLegadoSources(rec: Record<string, Object>): void {    const list: Object[] | null = fqAsArray(rec['src']);
    if (list === null || list.length === 0) {
      return;
    }
    const jsons: string[] = [];
    for (const item of list) {
      if (typeof item === 'string' && item.trim().length > 0) {
        jsons.push(item);
      }
    }
    if (jsons.length === 0) {
      return;
    }
    try {
      const added: number = fqLegadoSources().importText(`[${jsons.join(',')}]`);
      FqShareKit.toast(added > 0 ? `已导入 ${added} 个书源` : '书源已存在，未重复导入');
    } catch (error) {
      FqShareKit.toast('书源导入失败');
    }
    NavPathUtils.push(ROUTE_LEGADO_SOURCES);
  }

  /** 书架分享记录集：在线作品书单链接 + 本地导入书正文文件（各自上限截断）。 */
  private static buildShelfRecords(items: FqShelfItem[],
    title: string): systemShare.SharedRecord[] {
    const books: Record<string, Object>[] = [];
    const localIds: string[] = [];
    let linkLen: number = 0;
    for (const item of items) {
      if (item.id.length === 0) {
        continue;
      }
      if (FqLocalBookStore.isLocalBookId(item.id)) {
        if (localIds.length < FQ_SHARE_MAX_LOCAL_BOOKS) {
          localIds.push(item.id);
        }
        continue;
      }
      // Legado 书源书无跨端分享链路（目标端无书源记录），跳过
      if (fqIsLegadoShelfId(item.id)) {
        continue;
      }
      if (books.length >= FQ_SHARE_MAX_BOOKS) {
        break;
      }
      const rec: Record<string, Object> = fqEmptyRecord();
      rec['i'] = item.id;
      rec['k'] = item.kind;
      rec['t'] = item.title;
      rec['c'] = item.cover;
      // 链接经 want 分发有体积阈值，编码后超限会导致分享服务拉起失败：按预算截断
      const enc: number = encodeURIComponent(JSON.stringify(rec)).length + 1;
      if (linkLen + enc > FQ_SHARE_SHELF_LINK_MAX) {
        break;
      }
      linkLen += enc;
      books.push(rec);
    }
    const records: systemShare.SharedRecord[] = [];
    if (books.length > 0) {
      const payload: Record<string, Object> = fqEmptyRecord();
      payload['s'] = FQ_SHARE_SCENE_SHELF;
      payload['b'] = books;
      const linkRecord: systemShare.SharedRecord = {
        utd: utd.UniformDataType.HYPERLINK,
        content: FqShareKit.buildUri(payload),
        title: `${title}·共 ${books.length} 部`,
        description: '番茄之家',
      };
      records.push(linkRecord);
    }
    for (const id of localIds) {
      const fileRecord: systemShare.SharedRecord | null = FqShareKit.buildLocalFileRecord(id);
      if (fileRecord !== null) {
        records.push(fileRecord);
      }
    }
    return records;
  }

  /**
   * 目标端：解析 fqhouse:// 分享链接（EntryAbility onCreate / onNewWant 调用）。
   * 解析成功存为待处理载荷（仅消费一次），返回是否命中分享链接。
   */
  public static parseUri(want: Want): boolean {
    const uri: string = want.uri ?? '';
    if (!uri.startsWith(`${FQ_SHARE_SCHEME}://`)) {
      return false;
    }
    FqShareKit.pendingPayload = null;
    FqShareKit.pendingFileUri = null;
    try {
      const parsed: url.URL = url.URL.parseURL(uri);
      const text: string | null = parsed.params.get('d');
      if (text === null || text.length === 0) {
        return false;
      }
      const rec: Record<string, Object> | null = fqParseObject(text);
      if (rec === null || fqStr(rec, 's').length === 0) {
        hilog.warn(DOMAIN, 'FqShare', '%{public}s', 'share payload invalid, skip');
        return false;
      }
      FqShareKit.pendingPayload = rec;
      hilog.info(DOMAIN, 'FqShare', 'share link parsed: scene=%{public}s', fqStr(rec, 's'));
      return true;
    } catch (error) {
      hilog.error(DOMAIN, 'FqShare', 'parse uri failed: %{public}s', `${error}`);
      return false;
    }
  }

  /**
   * 目标端：解析文件打开 want（本地书 .txt/.epub、JSON 配置 .json、阅读主题 .fqtheme，
   * skills FileOpen）。命中存为待处理文件 URI（仅消费一次），返回是否受支持文件。
   */
  public static parseFileUri(want: Want): boolean {
    const uri: string = want.uri ?? '';
    if (!uri.startsWith('file://')) {
      return false;
    }
    const lower: string = uri.toLowerCase();
    if (!lower.endsWith('.txt') && !lower.endsWith('.epub') && !lower.endsWith('.json')
      && !lower.endsWith(`.${FQ_THEME_FILE_SUFFIX}`)) {
      return false;
    }
    FqShareKit.pendingPayload = null;
    FqShareKit.pendingFileUri = uri;
    hilog.info(DOMAIN, 'FqShare', 'file open parsed: %{public}s', uri);
    return true;
  }

  /**
   * 目标端：消费待处理分享载荷——五场景直达对应页面（内容按 id 自取；链接带
   * 分享进度且本机同场景有进度时弹窗二选一，详见 applyContent），书架书单幂等
   * 导入书架并切换到书架 tab，本地书文件导入书架并直达阅读页，
   * .fqtheme 导入手主题库，.json 按内容嗅探（主题文件 / 备份 / 书源文本）。
   * 冷启动由 Index aboutToAppear 延时调用，热启动由 EntryAbility onNewWant 延时调用；
   * 载荷消费即清空，重复调用安全。
   */
  public static applyPending(): void {
    const fileUriStr: string | null = FqShareKit.pendingFileUri;
    if (fileUriStr !== null) {
      FqShareKit.pendingFileUri = null;
      FqShareKit.dispatchFileUri(fileUriStr);
      return;
    }
    const rec: Record<string, Object> | null = FqShareKit.pendingPayload;
    if (rec === null) {
      return;
    }
    FqShareKit.pendingPayload = null;
    const scene: string = fqStr(rec, 's');
    if (scene === FQ_SHARE_SCENE_SHELF) {
      FqShareKit.applyShelf(rec);
      return;
    }
    if (scene === FQ_SHARE_SCENE_LEGADO) {
      FqShareKit.applyLegadoSources(rec);
      return;
    }
    if (scene === FQ_SHARE_SCENE_REPLACE_RULES) {
      FqShareKit.applyReplaceRules(rec);
      return;
    }
    if (scene === FQ_VOICECAST_SHARE_SCENE) {
      FqShareKit.applyVoiceCastPayload(rec);
      return;
    }
    if (scene === FQ_SHARE_SCENE_IMPORT) {
      FqShareKit.applyImportResource(rec);
      return;
    }
    FqShareKit.applyContent(rec, scene);
  }

  /**
   * 注册碰一碰 / 隔空手势（握拳）分享（Index 挂载后调用一次，进程内常驻）。
   * 触发时按当前导航栈顶页面构建分享内容（链接 / 本地书文件，带封面缩略图）；
   * 书架 Tab（无压栈页）多选模式分享所选、普通态分享整架书单；
   * 构建异常 / 无内容统一 reject，交系统提示，避免分享 UI 悬挂卡死。
   */
  public static setupHarmonyShare(): void {
    if (FqShareKit.harmonyShareReady) {
      return;
    }
    FqShareKit.harmonyShareReady = true;
    const callback = (target: harmonyShare.SharableTarget): void => {
      const result: FqTopShareResult = new FqTopShareResult();
      try {
        const built: FqTopShareResult = FqShareKit.buildTopShareRecords();
        result.records = built.records;
        result.coverUrl = built.coverUrl;
      } catch (error) {
        hilog.error(DOMAIN, 'FqShare', 'harmony share build error: %{public}s', `${error}`);
        FqShareKit.rejectNoContent(target);
        return;
      }
      if (result.records.length === 0) {
        FqShareKit.rejectNoContent(target);
        return;
      }
      if (result.coverUrl.length > 0) {
        FqShareKit.fetchThumbnail(result.coverUrl).then((thumb: Uint8Array | null): void => {
          FqShareKit.sendToTarget(target, result.records, thumb);
        }).catch((_error: BusinessError): void => {
          FqShareKit.sendToTarget(target, result.records, null);
        });
        return;
      }
      FqShareKit.sendToTarget(target, result.records, null);
    };
    try {
      harmonyShare.on('knockShare', callback);
      harmonyShare.on('gesturesShare', callback);
    } catch (error) {
      hilog.error(DOMAIN, 'FqShare', 'harmony share register failed: %{public}s', `${error}`);
    }
  }

  /** 无可分享内容统一 reject（系统提示引导，防分享 UI 悬挂）。 */
  private static rejectNoContent(target: harmonyShare.SharableTarget): void {
    target.reject(harmonyShare.SharableErrorCode.NO_CONTENT_ERROR)
      .catch((error: BusinessError): void => {
        hilog.warn(DOMAIN, 'FqShare', 'reject failed: %{public}s', `${error.code}`);
      });
  }

  /** 碰一碰 / 隔空手势记录集发送：缩略图挂首记录，经 target 跨设备分享。 */
  private static sendToTarget(target: harmonyShare.SharableTarget,
    records: systemShare.SharedRecord[], thumb: Uint8Array | null): void {
    try {
      if (thumb !== null && records.length > 0) {
        records[0].thumbnail = thumb;
      }
      const data: systemShare.SharedData = new systemShare.SharedData(records[0]);
      for (let i: number = 1; i < records.length; i++) {
        data.addRecord(records[i]);
      }
      target.share(data).catch((error: BusinessError): void => {
        hilog.error(DOMAIN, 'FqShare', 'harmony share failed: %{public}s',
          `${error.code} ${error.message}`);
      });
    } catch (error) {
      hilog.error(DOMAIN, 'FqShare', 'harmony share send error: %{public}s', `${error}`);
    }
  }

  /** 五页分享：构建链接载荷（带分享方进度）并拉起系统分享面板（本地书改走正文文件分享）。 */
  private static shareContent(scene: string, id: string, kind: string,
    title: string, cover: string): boolean {
    if (FqLocalBookStore.isLocalBookId(id)) {
      return FqShareKit.shareLocalBookFile(id);
    }
    const record: systemShare.SharedRecord | null =
      FqShareKit.buildLinkRecord(scene, id, kind, title, cover,
        FqShareKit.buildSceneProgress(scene));
    if (record === null) {
      hilog.info(DOMAIN, 'FqShare', '%{public}s', 'content not shareable, skip');
      return false;
    }
    FqShareKit.showRecordWithCover(record, cover);
    return true;
  }

  /** 封面缩略图就绪后拉起分享面板（下载/压缩失败退回默认图标照常分享）。 */
  private static showRecordWithCover(record: systemShare.SharedRecord, coverUrl: string): void {
    FqShareKit.fetchThumbnail(coverUrl).then((thumb: Uint8Array | null): void => {
      if (thumb !== null) {
        record.thumbnail = thumb;
      }
      FqShareKit.showRecord(record);
    }).catch((_error: BusinessError): void => {
      FqShareKit.showRecord(record);
    });
  }

  /** 下载封面并压缩为分享缩略图：WebP 优先（同画质体积小约 30%），最长边最高 448px，
   *  32KB 系统硬限内取最优档（超预算先降质量、再降分辨率）；失败/无封面/全档超限返回 null。
   *  （旧版一刀切 128px 是分享预览模糊的根因；系统分享缩略图硬上限 32KB，已查证官方 FAQ） */
  private static async fetchThumbnail(coverUrl: string): Promise<Uint8Array | null> {
    if (coverUrl.length === 0 || !coverUrl.startsWith('http')) {
      return null;
    }
    const client: http.HttpRequest = http.createHttp();
    try {
      const resp: http.HttpResponse = await client.request(coverUrl, {
        method: http.RequestMethod.GET,
        expectDataType: http.HttpDataType.ARRAY_BUFFER,
        connectTimeout: 1500,
        readTimeout: 1500,
      });
      if (resp.responseCode !== 200) {
        return null;
      }
      const raw: string | Object | ArrayBuffer = resp.result;
      if (!(raw instanceof ArrayBuffer) || raw.byteLength === 0) {
        return null;
      }
      const source: image.ImageSource = image.createImageSource(raw);
      try {
        const info: image.ImageInfo = await source.getImageInfo();
        const originWidth: number = info.size.width;
        const originHeight: number = info.size.height;
        if (originWidth <= 0 || originHeight <= 0) {
          return null;
        }
        const maxSide: number = Math.max(originWidth, originHeight);
        for (const rung of FQ_SHARE_THUMB_RUNGS) {
          // 等比解码到目标档（源图更小则保持原始尺寸，不放大）
          const scale: number = Math.min(1, rung.maxSide / maxSide);
          const targetWidth: number = Math.max(1, Math.round(originWidth * scale));
          const targetHeight: number = Math.max(1, Math.round(originHeight * scale));
          const pixel: image.PixelMap = await source.createPixelMap({
            desiredSize: { width: targetWidth, height: targetHeight },
          });
          const packer: image.ImagePacker = image.createImagePacker();
          let packed: ArrayBuffer | null = null;
          try {
            packed = await packer.packToData(pixel, {
              format: rung.format,
              quality: rung.quality,
            });
          } catch (_error) {
            packed = null; // 该格式不支持等，降档继续
          } finally {
            packer.release();
            pixel.release();
          }
          if (packed !== null && packed.byteLength > 0 && packed.byteLength < FQ_SHARE_THUMB_MAX_BYTES) {
            return new Uint8Array(packed);
          }
        }
        return null;
      } finally {
        source.release();
      }
    } catch (error) {
      hilog.warn(DOMAIN, 'FqShare', 'thumbnail fetch failed: %{public}s', `${error}`);
      return null;
    } finally {
      client.destroy();
    }
  }

  /** 五页链接记录构建：id 为空 / 本地书返回 null（本地书走文件记录）；
   * progress 非空时合并进载荷（分享方进度短键）。 */
  private static buildLinkRecord(scene: string, id: string, kind: string,
    title: string, cover: string,
    progress?: Record<string, Object> | null): systemShare.SharedRecord | null {
    if (id.length === 0 || FqLocalBookStore.isLocalBookId(id)) {
      return null;
    }
    const payload: Record<string, Object> = fqEmptyRecord();
    payload['s'] = scene;
    payload['i'] = id;
    payload['k'] = kind;
    payload['t'] = title;
    payload['c'] = cover;
    if (progress !== undefined && progress !== null) {
      fqShallowMergeInto(payload, progress);
    }
    const record: systemShare.SharedRecord = {
      utd: utd.UniformDataType.HYPERLINK,
      content: FqShareKit.buildUri(payload),
      title: title.length > 0 ? title : '番茄之家分享',
      description: '番茄之家',
    };
    return record;
  }

  /** 本地书分享：沙箱正文文件本体经系统分享面板（接收方用本应用打开自动导入书架）。 */
  private static shareLocalBookFile(bookId: string): boolean {
    const record: systemShare.SharedRecord | null = FqShareKit.buildLocalFileRecord(bookId);
    if (record === null) {
      hilog.warn(DOMAIN, 'FqShare', '%{public}s', 'local book file missing, skip');
      return false;
    }
    return FqShareKit.showRecord(record);
  }

  /** 本地书文件记录构建：沙箱正文路径转 file URI（App file URI 支持跨设备分享）。 */
  private static buildLocalFileRecord(bookId: string): systemShare.SharedRecord | null {
    const path: string = FqLocalBookStore.bookFilePath(bookId);
    if (path.length === 0) {
      return null;
    }
    const title: string = FqLocalBookStore.bookTitle(bookId);
    try {
      const record: systemShare.SharedRecord = {
        utd: utd.UniformDataType.PLAIN_TEXT,
        uri: fileUri.getUriFromPath(path),
        title: `${title.length > 0 ? title : '本地书籍'}.txt`,
        description: '番茄之家·本地书籍（用番茄之家打开自动导入书架）',
      };
      return record;
    } catch (error) {
      hilog.error(DOMAIN, 'FqShare', 'file uri failed: %{public}s', `${error}`);
      return null;
    }
  }

  /**
   * 按导航栈顶页面构建分享记录集（碰一碰 / 隔空手势回调）：
   * 五页按页内身份构建（链接 / 本地书文件，在线内容带封面）；书架 Tab
   * （无压栈页）多选模式分享所选、普通态分享整架书单；其余返回空记录集。
   */
  private static buildTopShareRecords(): FqTopShareResult {
    const result: FqTopShareResult = new FqTopShareResult();
    const names: string[] = appState.pageInfos.getAllPathName();
    const top: string = names.length > 0 ? names[names.length - 1] : '';
    if (top === ROUTE_READER2) {
      const id: string = ReaderNavParams.id;
      if (FqLocalBookStore.isLocalBookId(id)) {
        result.records = FqShareKit.recordsOrEmpty(FqShareKit.buildLocalFileRecord(id));
        return result;
      }
      result.records = FqShareKit.recordsOrEmpty(FqShareKit.buildLinkRecord(FQ_SHARE_SCENE_READ,
        id, ReaderNavParams.kind, ReaderNavParams.title, ReaderNavParams.cover,
        FqShareKit.readSceneProgress(id)));
      result.coverUrl = ReaderNavParams.cover;
      return result;
    }
    if (top === ROUTE_LISTEN) {
      const id: string = fqAudioSession.bookId;
      if (FqLocalBookStore.isLocalBookId(id)) {
        result.records = FqShareKit.recordsOrEmpty(FqShareKit.buildLocalFileRecord(id));
        return result;
      }
      result.records = FqShareKit.recordsOrEmpty(FqShareKit.buildLinkRecord(FQ_SHARE_SCENE_LISTEN,
        id, fqAudioSession.tab, fqAudioSession.title, fqAudioSession.cover,
        FqShareKit.listenSceneProgress()));
      result.coverUrl = fqAudioSession.cover;
      return result;
    }
    if (top === ROUTE_COMIC) {
      result.records = FqShareKit.recordsOrEmpty(FqShareKit.buildLinkRecord(FQ_SHARE_SCENE_COMIC,
        ComicNavParams.id, 'manga', ComicNavParams.title, ComicNavParams.cover,
        FqShareKit.readSceneProgress(ComicNavParams.id)));
      result.coverUrl = ComicNavParams.cover;
      return result;
    }
    if (top === ROUTE_PLAYER) {
      result.records = FqShareKit.recordsOrEmpty(FqShareKit.buildLinkRecord(FQ_SHARE_SCENE_VIDEO,
        PlayerNavParams.contentId, PlayerNavParams.kind, PlayerNavParams.title,
        PlayerNavParams.cover, FqShareKit.watchedSceneProgress(PlayerNavParams.contentId)));
      result.coverUrl = PlayerNavParams.cover;
      return result;
    }
    if (top === ROUTE_LISTEN_VIDEO) {
      result.records = FqShareKit.recordsOrEmpty(FqShareKit.buildLinkRecord(
        FQ_SHARE_SCENE_LISTEN_VIDEO, ListenVideoNavParams.contentId, ListenVideoNavParams.kind,
        ListenVideoNavParams.title, ListenVideoNavParams.cover,
        FqShareKit.watchedSceneProgress(ListenVideoNavParams.contentId)));
      result.coverUrl = ListenVideoNavParams.cover;
      return result;
    }
    // 书架 Tab（主 Tab 无压栈页）：多选模式分享所选，普通态分享整架书单
    if (names.length === 0
      && fqLogicalIndexOf(appState.currTabsIndex, appState.mineSettingsStyle) === 2) {
      result.records = FqShareKit.buildShelfRecordsForGesture();
      return result;
    }
    return result;
  }

  /** 书架 Tab 手势/碰一碰分享记录集：多选模式分享所选（未选返回空），普通态整架。 */
  private static buildShelfRecordsForGesture(): systemShare.SharedRecord[] {
    if (appState.isBatchMode) {
      const selected: FqShelfItem[] = [];
      for (const entry of FqShelfStore.all()) {
        if (appState.batchSelectedIds.indexOf(entry.id) !== -1) {
          selected.push(new FqShelfItem(entry.id, entry.kind, entry.title, entry.cover));
        }
      }
      if (selected.length > 0) {
        return FqShareKit.buildShelfRecords(selected, '书单分享');
      }
      return [];
    }
    return FqShareKit.buildShelfRecords(FqShelfStore.all(), '书架');
  }

  /** 单记录转记录集（null 转空数组）。 */
  private static recordsOrEmpty(record: systemShare.SharedRecord | null): systemShare.SharedRecord[] {
    return record !== null ? [record] : [];
  }

  /** 构建分享链接：fqhouse://open?d=<encodeURIComponent(JSON)>。 */
  private static buildUri(payload: Record<string, Object>): string {
    return `${FQ_SHARE_SCHEME}://${FQ_SHARE_HOST}?d=${encodeURIComponent(JSON.stringify(payload))}`;
  }

  /** 拉起系统分享面板（通用单记录）。 */
  private static showRecord(record: systemShare.SharedRecord): boolean {
    return FqShareKit.showRecords([record]);
  }

  /** 拉起系统分享面板（多记录：首记录为面板主记录，其余 addRecord 追加）。 */
  private static showRecords(records: systemShare.SharedRecord[]): boolean {
    const context: common.UIAbilityContext | null = appState.abilityContext;
    if (context === null || records.length === 0) {
      return false;
    }
    try {
      const data: systemShare.SharedData = new systemShare.SharedData(records[0]);
      for (let i: number = 1; i < records.length; i++) {
        data.addRecord(records[i]);
      }
      const controller: systemShare.ShareController = new systemShare.ShareController(data);
      controller.show(context, {}).catch((error: BusinessError): void => {
        hilog.error(DOMAIN, 'FqShare', 'panel failed: %{public}s', `${error.code} ${error.message}`);
      });
      return true;
    } catch (error) {
      hilog.error(DOMAIN, 'FqShare', 'panel error: %{public}s', `${error}`);
      return false;
    }
  }

  /** 五场景直达：解析分享进度，链接带进度且本机同场景也有进度时弹窗二选一
   *  （从分享处观看=更新进度 / 保持我的进度=本次不写退出仍本机进度），
   *  仅分享进度时直达分享位置正常记录，无分享进度跟随本机记录；设静态参数推页。 */
  private static applyContent(rec: Record<string, Object>, scene: string): void {
    const id: string = fqStr(rec, 'i');
    if (id.length === 0) {
      return;
    }
    const kind: string = fqStr(rec, 'k');
    const title: string = fqStr(rec, 't');
    const cover: string = fqStr(rec, 'c');
    const shared: FqSharedProgress = FqShareKit.parseProgress(rec);
    if (scene === FQ_SHARE_SCENE_READ) {
      if (id.startsWith(FQ_SHUQI_BOOK_ID_PREFIX)) {
        // 书旗来源：目标端后端按 raw id 拉目录 + 只读阅读器（只读永不写进度，不弹窗）
        FqShareKit.openShuqiReader(id.substring(FQ_SHUQI_BOOK_ID_PREFIX.length), title, cover,
          shared.chapterIndex, shared.domPos)
          .catch((error: BusinessError): void => {
            hilog.error(DOMAIN, 'FqShare', 'shuqi read apply failed: %{public}s',
              `${error.code} ${error.message}`);
          });
        return;
      }
      if (id.startsWith(FQ_QIMAO_BOOK_ID_PREFIX)) {
        // 七猫来源：目标端后端按 raw id 拉目录 + 只读阅读器（只读永不写进度，不弹窗）
        FqShareKit.openQimaoReader(id.substring(FQ_QIMAO_BOOK_ID_PREFIX.length), title, cover,
          shared.chapterIndex, shared.domPos)
          .catch((error: BusinessError): void => {
            hilog.error(DOMAIN, 'FqShare', 'qimao read apply failed: %{public}s',
              `${error.code} ${error.message}`);
          });
        return;
      }
      const hasShared: boolean = shared.chapterIndex >= 0;
      const hasLocal: boolean = FqReaderStore.getProgress(id).chapterIndex >= 0;
      if (hasShared && hasLocal) {
        DialogManager.ShowConfirm('同步分享进度',
          `对方分享时读到第 ${shared.chapterIndex + 1} 章。${FqShareKit.progressChoiceMessage()}`,
          '同步分享进度', (): void => {
            FqShareKit.openRead(id, kind, title, cover, shared, false);
          },
          '保持我的进度', (): void => {
            FqShareKit.openRead(id, kind, title, cover, shared, true);
          });
        return;
      }
      FqShareKit.openRead(id, kind, title, cover, hasShared ? shared : null, false);
      return;
    }
    if (scene === FQ_SHARE_SCENE_COMIC) {
      const hasShared: boolean = shared.chapterIndex >= 0;
      const hasLocal: boolean = FqReaderStore.getProgress(id).chapterIndex >= 0;
      if (hasShared && hasLocal) {
        DialogManager.ShowConfirm('同步分享进度',
          `对方分享时看到第 ${shared.chapterIndex + 1} 话。${FqShareKit.progressChoiceMessage()}`,
          '同步分享进度', (): void => {
            FqShareKit.openComic(id, title, cover, shared, false);
          },
          '保持我的进度', (): void => {
            FqShareKit.openComic(id, title, cover, shared, true);
          });
        return;
      }
      FqShareKit.openComic(id, title, cover, hasShared ? shared : null, false);
      return;
    }
    if (scene === FQ_SHARE_SCENE_LISTEN) {
      const hasShared: boolean = shared.chapterIndex >= 0;
      const hasLocal: boolean = FqAudioHistory.get(id) !== null;
      if (hasShared && hasLocal) {
        DialogManager.ShowConfirm('同步分享进度',
          `对方分享时听到第 ${shared.chapterIndex + 1} 章${FqShareKit.positionSuffix(shared.positionSec)}。` +
          FqShareKit.progressChoiceMessage(),
          '同步分享进度', (): void => {
            FqShareKit.openListen(id, kind, title, cover, shared, false);
          },
          '保持我的进度', (): void => {
            FqShareKit.openListen(id, kind, title, cover, shared, true);
          });
        return;
      }
      FqShareKit.openListen(id, kind, title, cover, hasShared ? shared : null, false);
      return;
    }
    if (scene === FQ_SHARE_SCENE_VIDEO) {
      FqShareKit.applyVideoShare(id, kind, title, cover, shared)
        .catch((error: BusinessError): void => {
          hilog.error(DOMAIN, 'FqShare', 'video apply failed: %{public}s',
            `${error.code} ${error.message}`);
        });
      return;
    }
    if (scene === FQ_SHARE_SCENE_LISTEN_VIDEO) {
      FqShareKit.applyListenVideoShare(id, kind, title, cover, shared)
        .catch((error: BusinessError): void => {
          hilog.error(DOMAIN, 'FqShare', 'listenVideo apply failed: %{public}s',
            `${error.code} ${error.message}`);
        });
    }
  }

  /**
   * 书旗阅读直达（分享目标端 / 流转恢复复用）：拉目录 + 只读阅读器，
   * 对齐 DetailPage.openShuqiReader 链路（chapterIndex -1 按本机进度续读）；
   * 分享链接带进度时按 startChapterIndex/initialDomPos 定位分享位置。
   */
  public static async openShuqiReader(rawId: string, title: string, cover: string,
    startChapterIndex: number = -1, initialDomPos: string = ''): Promise<void> {
    const context: common.UIAbilityContext | null = appState.abilityContext;
    if (context === null || rawId.length === 0) {
      return;
    }
    await FqBackend.get().start(context);
    const toc: FqShuqiToc = await FqBackend.get().shuqiToc(rawId);
    const chapters: FqChapter[] = toc.toReaderChapters();
    if (chapters.length === 0) {
      hilog.warn(DOMAIN, 'FqShare', '%{public}s', 'shuqi toc empty, skip');
      return;
    }
    ReaderNavParams.id = `${FQ_SHUQI_BOOK_ID_PREFIX}${rawId}`;
    ReaderNavParams.kind = 'book';
    ReaderNavParams.title = title;
    ReaderNavParams.cover = cover;
    ReaderNavParams.chapterIndex = startChapterIndex;
    ReaderNavParams.listenAlong = false;
    ReaderNavParams.readOnly = true;
    ReaderNavParams.presetChapters = chapters;
    ReaderNavParams.chapterLoader = (chapter: FqChapter): Promise<string> => {
      return FqBackend.get().shuqiChapterText(rawId, chapter.itemId, chapter.title);
    };
    ReaderNavParams.initialDomPos = initialDomPos;
    NavPathUtils.push(ROUTE_READER2);
  }

  /**
   * 七猫阅读直达（分享目标端 / 流转恢复复用）：拉目录 + 只读阅读器，
   * 对齐 DetailPage.openQimaoReader 链路（chapterIndex -1 按本机进度续读）；
   * 分享链接带进度时按 startChapterIndex/initialDomPos 定位分享位置。
   */
  public static async openQimaoReader(rawId: string, title: string, cover: string,
    startChapterIndex: number = -1, initialDomPos: string = ''): Promise<void> {
    const context: common.UIAbilityContext | null = appState.abilityContext;
    if (context === null || rawId.length === 0) {
      return;
    }
    await FqBackend.get().start(context);
    const toc: FqQimaoToc = await FqBackend.get().qimaoToc(rawId);
    const chapters: FqChapter[] = toc.toReaderChapters();
    if (chapters.length === 0) {
      hilog.warn(DOMAIN, 'FqShare', '%{public}s', 'qimao toc empty, skip');
      return;
    }
    ReaderNavParams.id = `${FQ_QIMAO_BOOK_ID_PREFIX}${rawId}`;
    ReaderNavParams.kind = 'book';
    ReaderNavParams.title = title;
    ReaderNavParams.cover = cover;
    ReaderNavParams.chapterIndex = startChapterIndex;
    ReaderNavParams.listenAlong = false;
    ReaderNavParams.readOnly = true;
    ReaderNavParams.presetChapters = chapters;
    ReaderNavParams.chapterLoader = (chapter: FqChapter): Promise<string> => {
      return FqBackend.get().qimaoChapterText(rawId, chapter.itemId, chapter.title);
    };
    ReaderNavParams.initialDomPos = initialDomPos;
    NavPathUtils.push(ROUTE_READER2);
  }

  /** 分享文件接收：本地书文件导入书架 + 直达阅读页（同内容幂等复用同一本书）。 */
  private static async applyLocalBookFile(uri: string): Promise<void> {
    const context: common.UIAbilityContext | null = appState.abilityContext;
    if (context === null) {
      return;
    }
    FqLocalBookStore.init(context);
    const item: FqShelfItem = await FqLocalBookStore.importFromUri(context, uri);
    const added: boolean = FqShelfStore.addIfAbsent(item);
    FqShareKit.toast(added ? `已导入《${item.title}》` : `《${item.title}》已在书架`);
    ReaderNavParams.id = item.id;
    ReaderNavParams.kind = 'book';
    ReaderNavParams.title = item.title;
    ReaderNavParams.cover = '';
    ReaderNavParams.chapterIndex = -1;
    ReaderNavParams.listenAlong = false;
    ReaderNavParams.readOnly = false;
    ReaderNavParams.presetChapters = [];
    ReaderNavParams.chapterLoader = null;
    ReaderNavParams.initialDomPos = '';
    ReaderNavParams.previewNoSave = false;
    NavPathUtils.push(ROUTE_READER2);
  }

  // ---------------------------------------------------------------------------
  // 文件打开分发：本地书 / .fqtheme 主题 / .json 配置（书源、备份、主题）
  // ---------------------------------------------------------------------------

  /** 文件打开统一入口：按后缀分发（.json 还需按内容嗅探）。 */
  private static dispatchFileUri(uri: string): void {
    const lower: string = uri.toLowerCase();
    if (lower.endsWith(`.${FQ_THEME_FILE_SUFFIX}`)) {
      FqShareKit.applyThemeFileText(uri);
      return;
    }
    if (lower.endsWith('.json')) {
      FqShareKit.applyJsonFile(uri);
      return;
    }
    FqShareKit.applyLocalBookFile(uri).catch((error: BusinessError): void => {
      hilog.error(DOMAIN, 'FqShare', 'local book import failed: %{public}s', `${error.message}`);
      FqShareKit.toast(`导入失败：${error.message}`);
    });
  }

  /** 读取文件文本（UTF-8，去 BOM；超限抛错）。 */
  private static readFileText(uri: string, maxBytes: number): string {
    const file: fileIo.File = fileIo.openSync(uri, fileIo.OpenMode.READ_ONLY);
    try {
      const stat: fileIo.Stat = fileIo.statSync(file.fd);
      if (stat.size <= 0) {
        throw new Error('文件内容为空');
      }
      if (stat.size > maxBytes) {
        throw new Error('文件过大，无法导入');
      }
      const buf: ArrayBuffer = new ArrayBuffer(stat.size);
      const read: number = fileIo.readSync(file.fd, buf);
      const bytes: Uint8Array = new Uint8Array(buf.slice(0, read));
      const decoder: util.TextDecoder = util.TextDecoder.create('utf-8', { fatal: false });
      let text: string = decoder.decodeWithStream(bytes, { stream: false });
      if (text.length > 0 && text.charCodeAt(0) === 0xFEFF) {
        text = text.substring(1);
      }
      return text;
    } finally {
      fileIo.closeSync(file);
    }
  }

  /** .fqtheme 主题文件（或内容为 fqtheme 的 JSON）导入主题库。 */
  private static applyThemeFileText(uri: string): void {
    let text: string = '';
    try {
      text = FqShareKit.readFileText(uri, FQ_FILE_OPEN_TEXT_MAX_BYTES);
    } catch (error) {
      FqShareKit.toast(error instanceof Error && error.message.length > 0
        ? error.message : '读取主题文件失败，请重试');
      return;
    }
    FqShareKit.importThemeText(text);
  }

  /** 主题文本导入 + 设置总线同步（等价主题页导入后的刷新链）。 */
  private static importThemeText(text: string): void {
    try {
      const result: FqThemeImportResult = fqImportThemeFile(text);
      fqReaderSettingsBus.customThemes = FqReaderStore.getSettings().customThemes.slice();
      fqReaderSettingsBus.customThemeId = FqReaderStore.getSettings().customThemeId;
      fqStoreBus.readerThemeVersion++;
      if (result.added > 0) {
        FqShareKit.toast(`已导入 ${result.added} 个主题，可在阅读设置中选用`);
      } else {
        FqShareKit.toast('未导入新主题（文件中没有可用主题）');
      }
    } catch (error) {
      FqShareKit.toast(error instanceof Error && error.message.length > 0
        ? error.message : '主题文件导入失败');
    }
  }

  /** .json 文件：按内容嗅探——阅读主题 → 整库备份 → Legado 书源。 */
  private static applyJsonFile(uri: string): void {
    let text: string = '';
    try {
      text = FqShareKit.readFileText(uri, FQ_BACKUP_MAX_BYTES);
    } catch (error) {
      FqShareKit.toast(error instanceof Error && error.message.length > 0
        ? error.message : '读取文件失败，请重试');
      return;
    }
    const rec: Record<string, Object> | null = fqParseObject(text);
    if (rec !== null && fqStr(rec, 'magic') === FQ_THEME_FILE_MAGIC) {
      FqShareKit.importThemeText(text);
      return;
    }
    if (rec !== null && fqStr(rec, 'format') === 'fqhouse.library-backup') {
      FqShareKit.applyBackupText(text);
      return;
    }
    FqShareKit.applyLegadoSourcesText(text);
  }

  /** 整库备份文件：确认后按合并语义恢复（不覆盖本机已有记录）。 */
  private static applyBackupText(text: string): void {
    let data: FqLibraryBackupData | null = null;
    try {
      data = FqLibraryBackup.decode(text);
    } catch (error) {
      FqShareKit.toast(error instanceof Error && error.message.length > 0
        ? error.message : '备份文件校验失败');
      return;
    }
    const backup: FqLibraryBackupData = data;
    DialogManager.ShowConfirm('恢复备份',
      `检测到一份备份（收藏 ${backup.shelf.length} 条、收听 ${backup.listen.length} 条、` +
      `阅读进度 ${backup.reader.length} 本）。恢复采用合并方式，只补充缺失记录，不会覆盖本机已有数据。`,
      '恢复', (): void => {
        try {
          const result: FqLibraryBackupRestoreResult = FqLibraryBackup.restore(backup);
          FqShareKit.toast(`恢复完成：新增收藏 ${result.shelfAdded} 条、浏览 ${result.browseAdded} 条、` +
            `收听 ${result.listenAdded} 条、阅读进度 ${result.readerAdded} 本`);
        } catch (error) {
          FqShareKit.toast(error instanceof Error && error.message.length > 0
            ? error.message : '恢复失败，请重试');
        }
      });
  }

  /** 其余 JSON 按 Legado 书源导入（支持单对象与数组）。 */
  private static applyLegadoSourcesText(text: string): void {
    try {
      const added: number = fqLegadoSources().importText(text);
      FqShareKit.toast(added > 0 ? `已导入 ${added} 个书源` : '书源已存在，未重复导入');
      NavPathUtils.push(ROUTE_LEGADO_SOURCES);
    } catch (error) {
      const message: string = error instanceof Error && error.message.length > 0
        ? error.message : '';
      FqShareKit.toast(message.length > 0 ? message : '无法识别的 JSON 文件');
    }
  }

  // ---------------------------------------------------------------------------
  // 源端：分享方进度采集（短键 ci/dp/ei/ps/ct，页面内分享时各进度 store 已 init）
  // ---------------------------------------------------------------------------

  /** 按场景采集分享方进度载荷（无进度返回 null）。 */
  private static buildSceneProgress(scene: string): Record<string, Object> | null {
    if (scene === FQ_SHARE_SCENE_READ) {
      return FqShareKit.readSceneProgress(ReaderNavParams.id);
    }
    if (scene === FQ_SHARE_SCENE_COMIC) {
      return FqShareKit.readSceneProgress(ComicNavParams.id);
    }
    if (scene === FQ_SHARE_SCENE_LISTEN) {
      return FqShareKit.listenSceneProgress();
    }
    if (scene === FQ_SHARE_SCENE_VIDEO) {
      return FqShareKit.watchedSceneProgress(PlayerNavParams.contentId);
    }
    if (scene === FQ_SHARE_SCENE_LISTEN_VIDEO) {
      return FqShareKit.watchedSceneProgress(ListenVideoNavParams.contentId);
    }
    return null;
  }

  /** 阅读/漫画进度载荷（ci/dp；无进度 null）。 */
  private static readSceneProgress(bookId: string): Record<string, Object> | null {
    const progress: FqReaderProgress = FqReaderStore.getProgress(bookId);
    if (progress.chapterIndex < 0) {
      return null;
    }
    const rec: Record<string, Object> = fqEmptyRecord();
    rec[FQ_SHARE_KEY_CHAPTER] = progress.chapterIndex;
    if (progress.domPos.length > 0) {
      rec[FQ_SHARE_KEY_DOM_POS] = progress.domPos;
    }
    return rec;
  }

  /** 听书进度载荷（ci/ps/ct；收听历史优先，会话兜底）。 */
  private static listenSceneProgress(): Record<string, Object> | null {
    const record: FqListenRecord | null = FqAudioHistory.get(fqAudioSession.bookId);
    if (record !== null && record.chapterIndex >= 0) {
      const rec: Record<string, Object> = fqEmptyRecord();
      rec[FQ_SHARE_KEY_CHAPTER] = record.chapterIndex;
      if (record.positionSec > 0) {
        rec[FQ_SHARE_KEY_POSITION] = Math.round(record.positionSec);
      }
      if (record.cueText.length > 0) {
        rec[FQ_SHARE_KEY_CUE] = record.cueText;
      }
      return rec;
    }
    // 会话兜底：收听历史尚未落盘（进入不足一个保存周期即分享）
    if (fqAudioSession.hasSession && fqAudioSession.index >= 0) {
      const rec: Record<string, Object> = fqEmptyRecord();
      rec[FQ_SHARE_KEY_CHAPTER] = fqAudioSession.index;
      if (fqAudioSession.positionSec > 0) {
        rec[FQ_SHARE_KEY_POSITION] = Math.round(fqAudioSession.positionSec);
      }
      return rec;
    }
    return null;
  }

  /** 视频/听视频进度载荷（ei/ps；无观看记录 null）。 */
  private static watchedSceneProgress(contentId: string): Record<string, Object> | null {
    const progress: FqWatchedProgress | null = FqWatchedStore.progress(contentId);
    if (progress === null || progress.episodeId.length === 0) {
      return null;
    }
    const rec: Record<string, Object> = fqEmptyRecord();
    rec[FQ_SHARE_KEY_EPISODE] = progress.episodeId;
    if (progress.position > 0) {
      rec[FQ_SHARE_KEY_POSITION] = Math.round(progress.position);
    }
    return rec;
  }

  // ---------------------------------------------------------------------------
  // 目标端：分享进度解析与五页直达
  // ---------------------------------------------------------------------------

  /** 解析链接分享进度短键（无进度键时 chapterIndex=-1 / episodeItemId 空）。 */
  private static parseProgress(rec: Record<string, Object>): FqSharedProgress {
    const progress: FqSharedProgress = new FqSharedProgress();
    const chapterRaw: Object | undefined = rec[FQ_SHARE_KEY_CHAPTER];
    if (typeof chapterRaw === 'number' && Number.isFinite(chapterRaw) && chapterRaw >= 0) {
      progress.chapterIndex = Math.trunc(chapterRaw);
    }
    progress.domPos = fqStr(rec, FQ_SHARE_KEY_DOM_POS);
    progress.episodeItemId = fqStr(rec, FQ_SHARE_KEY_EPISODE);
    const positionRaw: Object | undefined = rec[FQ_SHARE_KEY_POSITION];
    if (typeof positionRaw === 'number' && Number.isFinite(positionRaw) && positionRaw > 0) {
      progress.positionSec = Math.trunc(positionRaw);
    }
    progress.cueText = fqStr(rec, FQ_SHARE_KEY_CUE);
    return progress;
  }

  /** 二选一弹窗说明尾句（与两个按钮文案对应）。 */
  private static progressChoiceMessage(): string {
    return `「同步分享进度」将更新你的进度；「保持我的进度」本次不记录，退出后仍是你现在的进度。`;
  }

  /** 定位秒 →（m:ss）后缀（≤0 返回空串）。 */
  private static positionSuffix(sec: number): string {
    if (sec <= 0) {
      return '';
    }
    const total: number = Math.floor(sec);
    const minutes: number = Math.floor(total / 60);
    const rest: number = total % 60;
    return `（${minutes}:${rest < 10 ? '0' : ''}${rest}）`;
  }

  /** 剧集 itemId → 目录下标（itemId 空 / 未命中返回 -1）。 */
  private static indexOfEpisode(episodes: FqChapter[], itemId: string): number {
    if (itemId.length === 0) {
      return -1;
    }
    for (let index: number = 0; index < episodes.length; index++) {
      if (episodes[index].itemId === itemId) {
        return index;
      }
    }
    return -1;
  }

  /** 阅读页直达：shared 定位分享进度（null 跟随本机记录）；preview 本次不写进度。 */
  private static openRead(id: string, kind: string, title: string, cover: string,
    shared: FqSharedProgress | null, preview: boolean): void {
    ReaderNavParams.id = id;
    ReaderNavParams.kind = kind.length > 0 ? kind : 'book';
    ReaderNavParams.title = title;
    ReaderNavParams.cover = cover;
    ReaderNavParams.chapterIndex = shared !== null ? shared.chapterIndex : -1;
    ReaderNavParams.listenAlong = false;
    ReaderNavParams.readOnly = false;
    ReaderNavParams.presetChapters = [];
    ReaderNavParams.chapterLoader = null;
    ReaderNavParams.initialDomPos = shared !== null ? shared.domPos : '';
    ReaderNavParams.previewNoSave = preview;
    NavPathUtils.push(ROUTE_READER2);
  }

  /** 漫画页直达：shared 定位分享进度（null 跟随本机记录）；preview 本次不写进度。 */
  private static openComic(id: string, title: string, cover: string,
    shared: FqSharedProgress | null, preview: boolean): void {
    ComicNavParams.id = id;
    ComicNavParams.chapterIndex = shared !== null ? shared.chapterIndex : -1;
    ComicNavParams.title = title;
    ComicNavParams.cover = cover;
    ComicNavParams.initialDomPos = shared !== null ? shared.domPos : '';
    ComicNavParams.previewNoSave = preview;
    NavPathUtils.push(ROUTE_COMIC);
  }

  /** 听书页直达：shared 定位分享进度（null 跟随本机历史）；preview 本次不写历史。 */
  private static openListen(id: string, kind: string, title: string, cover: string,
    shared: FqSharedProgress | null, preview: boolean): void {
    ListenNavParams.bookId = id;
    ListenNavParams.tab = kind.length > 0 ? kind : '听书';
    ListenNavParams.title = title;
    ListenNavParams.cover = cover;
    ListenNavParams.chapters = [];
    ListenNavParams.chapterIndex = shared !== null ? shared.chapterIndex : -1;
    ListenNavParams.startCueText = shared !== null ? shared.cueText : '';
    ListenNavParams.startPositionSec = shared !== null && shared.positionSec > 0
      ? shared.positionSec : -1;
    ListenNavParams.previewNoSave = preview;
    NavPathUtils.push(ROUTE_LISTEN);
  }

  /** 播放页直达：startIndex>=0 显式起播集、startPositionSec 秒偏移；
   * preview 本次不写观看记录。 */
  private static openVideo(id: string, kind: string, title: string, cover: string,
    episodes: FqChapter[], startIndex: number, startPositionSec: number,
    preview: boolean): void {
    PlayerNavParams.contentId = id;
    PlayerNavParams.kind = kind.length > 0 ? kind : 'video';
    PlayerNavParams.title = title;
    PlayerNavParams.cover = cover;
    PlayerNavParams.chapters = episodes;
    PlayerNavParams.startIndex = startIndex;
    PlayerNavParams.startPositionSec = startPositionSec;
    PlayerNavParams.creationStatus = -1;
    PlayerNavParams.intro = '';
    PlayerNavParams.previewNoSave = preview;
    NavPathUtils.push(ROUTE_PLAYER);
  }

  /** 听视频页直达：预载剧集目录起听；preview 本次不写已看/续播记录。 */
  private static openListenVideo(id: string, kind: string, title: string, cover: string,
    episodes: FqChapter[], startIndex: number, startPositionSec: number,
    preview: boolean): void {
    ListenVideoNavParams.contentId = id;
    ListenVideoNavParams.kind = kind;
    ListenVideoNavParams.title = title;
    ListenVideoNavParams.cover = cover;
    ListenVideoNavParams.chapters = episodes;
    ListenVideoNavParams.startIndex = startIndex;
    ListenVideoNavParams.startPositionSec = startPositionSec;
    ListenVideoNavParams.resultIndex = -1;
    ListenVideoNavParams.resultPositionSec = 0;
    ListenVideoNavParams.previewNoSave = preview;
    NavPathUtils.push(ROUTE_LISTEN_VIDEO);
  }

  /** 视频直达：拉剧集目录解析分享集 → 本机也有观看记录时弹窗二选一 → 推播放页。 */
  private static async applyVideoShare(id: string, kind: string, title: string,
    cover: string, shared: FqSharedProgress): Promise<void> {
    const context: common.UIAbilityContext | null = appState.abilityContext;
    if (context === null) {
      return;
    }
    await FqBackend.get().start(context);
    let episodes: FqChapter[] = [];
    try {
      episodes = await FqBackend.get().directoryChapters(id,
        fqKindToTab(kind.length > 0 ? kind : 'video'));
    } catch (error) {
      // 目录拉取失败：推空目录，播放页自行拉取续播（原链路兜底）
    }
    const sharedIndex: number = FqShareKit.indexOfEpisode(episodes, shared.episodeItemId);
    const hasLocal: boolean = FqWatchedStore.progress(id) !== null;
    if (sharedIndex >= 0 && hasLocal) {
      DialogManager.ShowConfirm('同步分享进度',
        `对方分享时看到第 ${sharedIndex + 1} 集${FqShareKit.positionSuffix(shared.positionSec)}。` +
        FqShareKit.progressChoiceMessage(),
        '同步分享进度', (): void => {
          FqShareKit.openVideo(id, kind, title, cover, episodes,
            sharedIndex, shared.positionSec, false);
        },
        '保持我的进度', (): void => {
          FqShareKit.openVideo(id, kind, title, cover, episodes,
            sharedIndex, shared.positionSec, true);
        });
      return;
    }
    FqShareKit.openVideo(id, kind, title, cover, episodes,
      sharedIndex >= 0 ? sharedIndex : -1, sharedIndex >= 0 ? shared.positionSec : -1, false);
  }

  /** 听视频直达：拉剧集目录（页面无自拉）解析分享集 → 本机也有观看记录时
   *  弹窗二选一 → 推听视频页。 */
  private static async applyListenVideoShare(id: string, kind: string, title: string,
    cover: string, shared: FqSharedProgress): Promise<void> {
    const context: common.UIAbilityContext | null = appState.abilityContext;
    if (context === null) {
      return;
    }
    await FqBackend.get().start(context);
    const kindSafe: string = kind.length > 0 ? kind : 'video';
    let episodes: FqChapter[] = [];
    try {
      episodes = await FqBackend.get().directoryChapters(id, fqKindToTab(kindSafe));
    } catch (error) {
      // 目录拉取失败：听视频页无自拉目录，无法直达
    }
    if (episodes.length === 0) {
      hilog.warn(DOMAIN, 'FqShare', '%{public}s', 'listenVideo episodes empty, skip');
      return;
    }
    const sharedIndex: number = FqShareKit.indexOfEpisode(episodes, shared.episodeItemId);
    const hasLocal: boolean = FqWatchedStore.progress(id) !== null;
    if (sharedIndex >= 0 && hasLocal) {
      DialogManager.ShowConfirm('同步分享进度',
        `对方分享时听到第 ${sharedIndex + 1} 集${FqShareKit.positionSuffix(shared.positionSec)}。` +
        FqShareKit.progressChoiceMessage(),
        '同步分享进度', (): void => {
          FqShareKit.openListenVideo(id, kindSafe, title, cover, episodes,
            sharedIndex, shared.positionSec, false);
        },
        '保持我的进度', (): void => {
          FqShareKit.openListenVideo(id, kindSafe, title, cover, episodes,
            sharedIndex, shared.positionSec, true);
        });
      return;
    }
    FqShareKit.openListenVideo(id, kindSafe, title, cover, episodes,
      sharedIndex >= 0 ? sharedIndex : -1, sharedIndex >= 0 ? shared.positionSec : 0, false);
  }

  /** 书架书单导入：幂等加入书架（fqStoreBus 通知书架页实时刷新）+ 切到书架 tab。 */
  private static applyShelf(rec: Record<string, Object>): void {
    const booksRaw: Object[] | null = fqAsArray(rec['b']);
    if (booksRaw === null) {
      return;
    }
    let added: number = 0;
    for (const raw of booksRaw) {
      const bookRec: Record<string, Object> | null = fqAsRecord(raw);
      if (bookRec === null) {
        continue;
      }
      const id: string = fqStr(bookRec, 'i');
      if (id.length === 0) {
        continue;
      }
      if (FqShelfStore.addIfAbsent(new FqShelfItem(id, fqStr(bookRec, 'k'),
        fqStr(bookRec, 't'), fqStr(bookRec, 'c')))) {
        added++;
      }
    }
    if (added > 0) {
      const switchTab: ((index: number) => void) | null = appState.switchMainTab;
      if (switchTab !== null) {
        switchTab(1);
      }
    }
    FqShareKit.toast(added > 0 ? `已导入 ${added} 部作品到书架` : '分享的作品已在书架');
  }

  /** 分角色朗读方案配置导入：引擎按 id 幂等补齐、方案覆盖/追加后提示。 */
  private static applyVoiceCastPayload(rec: Record<string, Object>): void {
    const context: common.UIAbilityContext | null = appState.abilityContext;
    if (context === null) {
      return;
    }
    const result: FqVoiceCastImportResult = importVoiceCastPayload(context, rec);
    let message: string;
    if (result.castCount > 0) {
      message = `已导入 ${result.castCount} 个朗读方案`;
      if (result.engineCount > 0) {
        message += `，新增 ${result.engineCount} 个朗读引擎`;
      }
    } else {
      message = '方案导入失败：方案已在列表或数量已达上限';
    }
    FqShareKit.toast(message);
  }

  /** 网页资源库一键导入：通过 URL 下载资源（优先 url，失败尝试 fallbackUrl）后调用对应导入器。 */
  private static applyImportResource(rec: Record<string, Object>): void {
    const context: common.UIAbilityContext | null = appState.abilityContext;
    if (context === null) {
      FqShareKit.toast('导入失败：应用上下文未就绪');
      return;
    }
    const type: string = fqStr(rec, 'type').trim();
    const url: string = fqStr(rec, 'url').trim();
    const fallbackUrl: string = fqStr(rec, 'fallbackUrl').trim();
    const fileNameHint: string = fqStr(rec, 'file').trim();
    if (type.length === 0 || (url.length === 0 && fallbackUrl.length === 0)) {
      FqShareKit.toast('导入链接无效');
      return;
    }
    if (!FqShareKit.isSupportedImportType(type)) {
      FqShareKit.toast(`暂不支持一键导入类型：${type}`);
      return;
    }
    FqShareKit.toast('正在下载资源…');
    FqShareKit.downloadAndImportResource(context, type, url, fallbackUrl, fileNameHint)
      .catch((error: BusinessError): void => {
        FqShareKit.toast(error.message.length > 0 ? error.message : '资源导入失败');
      });
  }

  /** 支持一键导入的资源类型。 */
  private static isSupportedImportType(type: string): boolean {
    return type === 'book-source' || type === 'replace-rule' || type === 'voice-cast'
      || type === 'theme' || type === 'ai-rule' || type === 'tts-engine' || type === 'font';
  }

  /** 依次尝试候选地址下载并导入资源。 */
  private static async downloadAndImportResource(context: common.UIAbilityContext,
    type: string, url: string, fallbackUrl: string, fileNameHint: string): Promise<void> {
    const urls: string[] = [];
    if (url.length > 0) {
      urls.push(url);
    }
    if (fallbackUrl.length > 0 && fallbackUrl !== url) {
      urls.push(fallbackUrl);
    }
    let lastError: string = '资源下载失败';
    for (const target of urls) {
      try {
        if (type === 'font') {
          const bytes: ArrayBuffer = await FqShareKit.httpGetBytes(target);
          await FqShareKit.importFontBytes(context, bytes, fileNameHint, target);
        } else {
          const text: string = await FqShareKit.httpGetText(target);
          FqShareKit.importJsonResource(context, type, text);
        }
        return;
      } catch (error) {
        lastError = error instanceof Error && error.message.length > 0
          ? error.message : '资源下载失败';
        hilog.warn(DOMAIN, 'FqShare', 'import url failed: %{public}s (%{public}s)', target, lastError);
      }
    }
    throw new Error(lastError);
  }

  /** 下载文本资源（JSON / .fqtheme）。 */
  private static async httpGetText(target: string): Promise<string> {
    const client: http.HttpRequest = http.createHttp();
    try {
      const resp: http.HttpResponse = await client.request(target, {
        method: http.RequestMethod.GET,
        expectDataType: http.HttpDataType.STRING,
        connectTimeout: 15000,
        readTimeout: 30000,
        header: { 'User-Agent': 'FQHouseOH' },
      });
      if (resp.responseCode < 200 || resp.responseCode >= 300) {
        throw new Error(`资源下载失败：HTTP ${resp.responseCode}`);
      }
      if (typeof resp.result !== 'string') {
        throw new Error('资源响应格式错误');
      }
      return resp.result as string;
    } finally {
      client.destroy();
    }
  }

  /** 下载字体二进制资源。 */
  private static async httpGetBytes(target: string): Promise<ArrayBuffer> {
    const client: http.HttpRequest = http.createHttp();
    try {
      const resp: http.HttpResponse = await client.request(target, {
        method: http.RequestMethod.GET,
        expectDataType: http.HttpDataType.ARRAY_BUFFER,
        connectTimeout: 15000,
        readTimeout: 60000,
        header: { 'User-Agent': 'FQHouseOH' },
      });
      if (resp.responseCode < 200 || resp.responseCode >= 300) {
        throw new Error(`字体下载失败：HTTP ${resp.responseCode}`);
      }
      if (!(resp.result instanceof ArrayBuffer)) {
        throw new Error('字体响应格式错误');
      }
      return resp.result;
    } finally {
      client.destroy();
    }
  }

  /** 按资源类型调用应用内导入器并跳转对应管理页。 */
  private static importJsonResource(context: common.UIAbilityContext, type: string, text: string): void {
    if (type === 'book-source') {
      FqShareKit.applyLegadoSourcesText(text);
      return;
    }
    if (type === 'theme') {
      FqShareKit.importThemeText(text);
      NavPathUtils.push(ROUTE_READER_THEMES);
      return;
    }
    if (type === 'replace-rule') {
      FqShareKit.applyReplaceRulesText(text);
      return;
    }
    if (type === 'voice-cast') {
      const rec: Record<string, Object> | null = fqParseObject(text);
      if (rec === null) {
        throw new Error('分角色朗读方案格式错误');
      }
      const result: FqVoiceCastImportResult = importVoiceCastPayload(context, rec);
      let message: string = result.castCount > 0
        ? `已导入 ${result.castCount} 个朗读方案` : '方案已存在或数量已达上限';
      if (result.castCount > 0 && result.engineCount > 0) {
        message += `，新增 ${result.engineCount} 个朗读引擎`;
      }
      FqShareKit.toast(message);
      NavPathUtils.push(ROUTE_VOICE_CASTS);
      return;
    }
    if (type === 'ai-rule') {
      const rules: FqVoiceRule[] = fqParseVoiceRulesText(text);
      if (rules.length === 0) {
        throw new Error('未识别到有效的 AI 规则');
      }
      let added: number = 0;
      for (const rule of rules) {
        if (FqVoiceRuleStore.put(rule) !== null) {
          added++;
        }
      }
      FqShareKit.toast(added > 0 ? `已导入 ${added} 条 AI 规则` : '规则已存在或数量已达上限');
      NavPathUtils.push(ROUTE_VOICE_AI_RULES);
      return;
    }
    if (type === 'tts-engine') {
      const engines: FqHttpTtsEngine[] = FqHttpTts.parseEnginesJson(text);
      let added: number = 0;
      for (const engine of engines) {
        if (FqTtsEngineStore.put(engine)) {
          added++;
        }
      }
      FqShareKit.toast(added > 0 ? `已导入 ${added} 个朗读引擎` : '引擎已存在或数量已达上限');
      NavPathUtils.push(ROUTE_TTS_ENGINES);
      return;
    }
    throw new Error('不支持的资源类型');
  }

  /** 正文替换规则文本导入（数组 JSON → 校验 → 按 id 合并）。 */
  private static applyReplaceRulesText(text: string): void {
    const parsed: Object | null = JSON.parse(text) as Object;
    const list: Object[] | null = fqAsArray(parsed);
    if (list === null || list.length === 0) {
      throw new Error('正文替换规则格式错误');
    }
    const rules: FqReplaceRule[] = [];
    for (const item of list) {
      const itemRec: Record<string, Object> | null = fqAsRecord(item);
      if (itemRec === null) {
        continue;
      }
      const rule: FqReplaceRule | null = FqReplaceRule.fromRecord(itemRec);
      if (rule !== null) {
        rules.push(rule);
      }
    }
    if (rules.length === 0) {
      throw new Error('未识别到有效的正文替换规则');
    }
    const added: number = FqReplaceRules.merge(rules);
    FqShareKit.toast(added > 0 ? `已导入 ${added} 条正文替换规则` : '规则已存在或数量已达上限');
    NavPathUtils.push(ROUTE_REPLACE_RULES);
  }

  /** 字体二进制保存到 Download/包名/fonts/ 并新增自定义字体条目。 */
  private static async importFontBytes(context: common.UIAbilityContext, bytes: ArrayBuffer,
    fileNameHint: string, url: string): Promise<void> {
    let fileName: string = fileNameHint.replace(/[\\/:*?"<>|]/g, ' ').trim();
    if (fileName.length === 0) {
      const idx: number = url.lastIndexOf('/');
      const tail: string = idx >= 0 ? url.substring(idx + 1) : url;
      fileName = tail.split('?')[0].replace(/[\\/:*?"<>|]/g, ' ').trim();
    }
    if (!/\.(ttf|otf|ttc)$/i.test(fileName)) {
      throw new Error('字体文件名无效');
    }
    const dir: string = await fqEnsureDownloadSubdir(context, 'fonts');
    const dst: string = `${dir}/${fileName}`;
    try {
      if (fileIo.accessSync(dst)) {
        fileIo.unlinkSync(dst);
      }
    } catch (error) {
      // 文件不存在可忽略
    }
    const file: fileIo.File = fileIo.openSync(dst,
      fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC);
    try {
      fileIo.writeSync(file.fd, bytes);
    } finally {
      fileIo.closeSync(file);
    }
    const name: string = fileName.replace(/\.(ttf|otf|ttc)$/i, '');
    const entry: FqCustomReaderFont | null = FqReaderStore.addCustomFont(name, fileName);
    if (entry === null) {
      throw new Error('字体导入失败');
    }
    fqReaderSettingsBus.customFonts = FqReaderStore.getSettings().customFonts.slice();
    FqShareKit.toast(`已导入字体：${name}，可在阅读字体设置中选择`);
  }

  /** 静态上下文 Toast（经主窗口 UIContext 弹出）。 */
  private static toast(message: string): void {
    const context: common.UIAbilityContext | null = appState.abilityContext;
    if (context === null) {
      return;
    }
    window.getLastWindow(context).then((win: window.Window): void => {
      win.getUIContext().getPromptAction().showToast({ message: message, duration: 2500 });
    }).catch((_error: BusinessError): void => {
      // 窗口获取失败仅日志，不打断导入
      hilog.warn(DOMAIN, 'FqShare', '%{public}s', 'toast window unavailable');
    });
  }
}
