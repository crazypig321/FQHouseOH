/**
 * 书源书阅读上下文（legado:{hash} 书架 id 关联）：
 * 详情页拉取详情/目录后构建注入阅读页（只读模式，ReaderNavParams.legadoCtx 透传），
 * 未注入上下文的入口（分享直达、章节缓存离线续读等）按书架记录重建
 * （fromShelfId：FqLegadoShelfRecord + 来源书源条目）。
 * 持有书源 sourceJson + 书籍 bookJson + 章节原始 JSON 映射（url → rawJson），
 * 支撑目录自拉（legadoToc）与章节正文加载（legadoContent）——
 * 正文请求需要章节原始 JSON（含 tag 等，规则选择依据），统一目录 FqChapter
 * 只带 url+title，故按 url 留映射，由加载器闭包捕获本上下文取用。
 */

import { FqBackend } from './FqBackend';
import { FqChapter } from '../model/FqModels';
import { FqAudioSource } from '../model/FqAudioModels';
import { FqLegadoChapter, FqLegadoToc, fqLegadoChaptersToReaderChapters,
  fqLegadoParseAudioUrl, fqLegadoParseImageEntries,
  fqLegadoParseVideoUrl, FqLegadoMediaEntry } from '../model/FqLegadoModels';
import { fqNormalizeChapterText } from './FqParser';
import { fqLegadoShelf, fqLegadoShelfId } from './FqLegadoShelf';
import { fqLegadoSources } from './FqLegadoSources';
import { fqParseObject, fqStr } from './FqJson';
import { FqLog } from './FqLogStore';

/** 书源上下文进程内记忆（按 legado:{hash} 书架 id 分键，四类上下文各存最近一次构建的实例）：
 *  页面注入的上下文实例随页面销毁，退出阅读页/详情页后从播控球等无注入入口进入时无法重建——
 *  书未上架时 fromShelfId 查不到书架记录返回 null，即使重建成功章节原始 JSON 也为空
 *  （loadText/loadAudioSource 报「上下文缺失」）。构造函数自动登记实例，
 *  fromShelfId 兜底先查记忆，命中即拿到带章节上下文的完整实例。 */
class FqLegadoCtxMemos {
  reader: FqLegadoReaderContext | null = null;
  comic: FqLegadoComicContext | null = null;
  audio: FqLegadoAudioContext | null = null;
  video: FqLegadoVideoContext | null = null;
}

const fqLegadoCtxMemo: Map<string, FqLegadoCtxMemos> = new Map<string, FqLegadoCtxMemos>();

/** 由 sourceJson(bookSourceUrl) + bookJson(bookUrl) 推导 legado:{hash} 书架 id（解析失败返回 ''）。 */
function fqCtxShelfIdOf(sourceJson: string, bookJson: string): string {
  const source = fqParseObject(sourceJson);
  const book = fqParseObject(bookJson);
  if (source === null || book === null) {
    return '';
  }
  return fqLegadoShelfId(fqStr(source, 'bookSourceUrl'), fqStr(book, 'bookUrl'));
}

/** 构造时登记上下文实例（json 解析失败/空 id 静默跳过，不影响主流程）。 */
function fqCtxMemoPut(sourceJson: string, bookJson: string,
  put: (memos: FqLegadoCtxMemos) => void): void {
  const shelfId = fqCtxShelfIdOf(sourceJson, bookJson);
  if (shelfId.length === 0) {
    return;
  }
  let memos = fqLegadoCtxMemo.get(shelfId);
  if (memos === undefined) {
    memos = new FqLegadoCtxMemos();
    fqLegadoCtxMemo.set(shelfId, memos);
  }
  put(memos);
}

export class FqLegadoReaderContext {
  private readonly sourceJson: string;
  private readonly bookJson: string;
  /** 章节地址 → 章节原始 JSON（正文请求上下文）。 */
  private readonly chapterJsons: Map<string, string> = new Map<string, string>();
  /** 是否已自拉过完整目录（loadText 缺章重试防重复拉取）。 */
  private tocFetched: boolean = false;

  constructor(sourceJson: string, bookJson: string) {
    this.sourceJson = sourceJson;
    this.bookJson = bookJson;
    fqCtxMemoPut(sourceJson, bookJson, (m: FqLegadoCtxMemos): void => {
      m.reader = this;
    });
  }

  /** 按 legado:{hash} 书架 id 重建（详情页书架入口、阅读页未注入上下文的入口）；
   *  收藏记录或来源书源缺失时回退进程内记忆，仍无返回 null（调用方显式报错）。 */
  static fromShelfId(shelfId: string): FqLegadoReaderContext | null {
    const record = fqLegadoShelf().byId(shelfId);
    if (record !== null) {
      const entry = fqLegadoSources().bySourceUrl(record.sourceUrl);
      if (entry !== null) {
        return new FqLegadoReaderContext(entry.sourceJson, record.bookJson);
      }
    }
    return fqLegadoCtxMemo.get(shelfId)?.reader ?? null;
  }

  /** 目录章节预登记（详情页已拉目录时随行注入，阅读页免重拉）。 */
  setChapters(chapters: FqLegadoChapter[]): void {
    for (const chapter of chapters) {
      this.chapterJsons.set(chapter.url, chapter.rawJson);
    }
  }

  /** 自拉目录：登记章节原始 JSON 并转统一章节列表（itemId=章节地址）。 */
  async loadChapters(): Promise<FqChapter[]> {
    const toc: FqLegadoToc = await FqBackend.get().legadoToc(this.sourceJson, this.bookJson);
    this.setChapters(toc.chapters);
    this.tocFetched = true;
    return fqLegadoChaptersToReaderChapters(toc.chapters);
  }

  /** 加载章节正文：章节原始 JSON 缺失（目录未拉/章节不在目录）显式报错，
   *  防止后端收到空上下文静默返回空文。
   *  部分书源 content 规则返回原始 HTML：与七猫/书旗同链归一化
   *  （剥隐藏块/标签/实体解码 + 章名占首行），章节缓存/TTS 落的即净文本。 */
  async loadText(chapter: FqChapter): Promise<string> {
    let chapterJson: string | undefined = this.chapterJsons.get(chapter.itemId);
    if (chapterJson === undefined && !this.tocFetched) {
      // 重建/记忆外的上下文缺章节原始 JSON：拉一次完整目录登记后重试（仍缺才是真不在目录）
      await this.loadChapters();
      chapterJson = this.chapterJsons.get(chapter.itemId);
    }
    if (chapterJson === undefined) {
      throw new Error('章节正文上下文缺失，请重新进入本书');
    }
    const raw: string =
      await FqBackend.get().legadoContent(this.sourceJson, this.bookJson, chapterJson);
    return fqNormalizeChapterText(raw, chapter.title);
  }
}

/**
 * 书源漫画上下文（legado:{hash} 书架 id 关联）：与文本上下文同构，
 * 持书源 sourceJson + 书籍 bookJson + 章节原始 JSON 映射，目录自拉 + 逐话图片地址解析
 * （漫画源 ruleContent 返回图片清单：JSON 数组 / HTML img / 换行分隔 URL）。
 */
export class FqLegadoComicContext {
  private readonly sourceJson: string;
  private readonly bookJson: string;
  /** 章节地址 → 章节原始 JSON（图片请求上下文）。 */
  private readonly chapterJsons: Map<string, string> = new Map<string, string>();
  /** 图片地址 → 书源随行请求头（legado `src="url,{headers}"`，防盗链必需）。 */
  private readonly imageHeadersByUrl: Map<string, Record<string, string>> =
    new Map<string, Record<string, string>>();

  constructor(sourceJson: string, bookJson: string) {
    this.sourceJson = sourceJson;
    this.bookJson = bookJson;
    fqCtxMemoPut(sourceJson, bookJson, (m: FqLegadoCtxMemos): void => {
      m.comic = this;
    });
  }

  /** 按 legado:{hash} 书架 id 重建（漫画页未注入上下文的入口）。 */
  static fromShelfId(shelfId: string): FqLegadoComicContext | null {
    const record = fqLegadoShelf().byId(shelfId);
    if (record !== null) {
      const entry = fqLegadoSources().bySourceUrl(record.sourceUrl);
      if (entry !== null) {
        return new FqLegadoComicContext(entry.sourceJson, record.bookJson);
      }
    }
    return fqLegadoCtxMemo.get(shelfId)?.comic ?? null;
  }

  /** 目录章节预登记（详情页已拉目录时随行注入，漫画页免重拉）。 */
  setChapters(chapters: FqLegadoChapter[]): void {
    for (const chapter of chapters) {
      this.chapterJsons.set(chapter.url, chapter.rawJson);
    }
  }

  /** 自拉目录：登记章节原始 JSON 并转统一章节列表（itemId=章节地址）。 */
  async loadChapters(): Promise<FqChapter[]> {
    const toc: FqLegadoToc = await FqBackend.get().legadoToc(this.sourceJson, this.bookJson);
    this.setChapters(toc.chapters);
    return fqLegadoChaptersToReaderChapters(toc.chapters);
  }

  /** 加载一话图片清单（相对地址按章节页补全；保留书源随行请求头）。 */
  async loadImages(chapter: FqChapter): Promise<string[]> {
    const chapterJson: string | undefined = this.chapterJsons.get(chapter.itemId);
    if (chapterJson === undefined) {
      throw new Error('章节内容上下文缺失，请重新进入本书');
    }
    const raw: string =
      await FqBackend.get().legadoContent(this.sourceJson, this.bookJson, chapterJson);
    const entries: FqLegadoMediaEntry[] = fqLegadoParseImageEntries(raw, chapter.itemId);
    // 仅在解析不到图片时记录原始返回（正常加载不再刷日志）
    if (entries.length === 0) {
      FqLog.w('legado', `comic raw len=${raw.length} body=${raw.length > 400
        ? raw.substring(0, 400) : raw}`);
      // 空图常见原因：上游要求登录（如漫客栈接口返回 302 用户未登录）/ 线路失效。
      // 给出可行动提示，而不是模糊的「未获取到漫画图片」
      throw new Error('该源未返回图片：可能需要登录，或该线路已失效，请尝试登录书源或更换书源');
    }
    this.imageHeadersByUrl.clear();
    const urls: string[] = [];
    for (const entry of entries) {
      urls.push(entry.url);
      if (Object.keys(entry.headers).length > 0) {
        this.imageHeadersByUrl.set(entry.url, entry.headers);
      }
    }
    return urls;
  }

  /** 指定图片的请求头：书源随行头（含防盗链 Referer）优先，缺省 Referer=书源地址。 */
  imageHeadersFor(url: string): Record<string, string> {
    const headers: Record<string, string> = {};
    const suited: Record<string, string> | undefined = this.imageHeadersByUrl.get(url);
    if (suited !== undefined) {
      for (const key of Object.keys(suited)) {
        headers[key] = suited[key];
      }
    }
    if (headers['Referer'] === undefined) {
      const referer: string = FqLegadoComicContext.sourceReferer(this.sourceJson);
      if (referer.length > 0) {
        headers['Referer'] = referer;
      }
    }
    if (headers['User-Agent'] === undefined) {
      headers['User-Agent'] = FqLegadoComicContext.IMAGE_UA;
    }
    return headers;
  }

  /** 书源地址（Referer 兜底）。 */
  private static sourceReferer(sourceJson: string): string {
    const source: Record<string, Object> | null = fqParseObject(sourceJson);
    return source !== null ? fqStr(source, 'bookSourceUrl').trim() : '';
  }

  private static readonly IMAGE_UA: string = 'Mozilla/5.0 (Linux; Android 13) AppleWebKit/537.36 '
    + '(KHTML, like Gecko) Chrome/126.0.0.0 Mobile Safari/537.36';
}

/**
 * 书源听书上下文（legado:{hash} 书架 id 关联）：与文本上下文同构，
 * 章节正文规则返回音频直链（JSON src / 纯 URL / HTML audio），供听书页外部取源提供者使用。
 */
export class FqLegadoAudioContext {
  private readonly sourceJson: string;
  private readonly bookJson: string;
  /** 章节地址 → 章节原始 JSON（音频请求上下文）。 */
  private readonly chapterJsons: Map<string, string> = new Map<string, string>();

  constructor(sourceJson: string, bookJson: string) {
    this.sourceJson = sourceJson;
    this.bookJson = bookJson;
    fqCtxMemoPut(sourceJson, bookJson, (m: FqLegadoCtxMemos): void => {
      m.audio = this;
    });
  }

  /** 按 legado:{hash} 书架 id 重建（听书页未注入上下文的入口）。 */
  static fromShelfId(shelfId: string): FqLegadoAudioContext | null {
    const record = fqLegadoShelf().byId(shelfId);
    if (record !== null) {
      const entry = fqLegadoSources().bySourceUrl(record.sourceUrl);
      if (entry !== null) {
        return new FqLegadoAudioContext(entry.sourceJson, record.bookJson);
      }
    }
    return fqLegadoCtxMemo.get(shelfId)?.audio ?? null;
  }

  /** 目录章节预登记（详情页已拉目录时随行注入，听书页免重拉）。 */
  setChapters(chapters: FqLegadoChapter[]): void {
    for (const chapter of chapters) {
      this.chapterJsons.set(chapter.url, chapter.rawJson);
    }
  }

  /** 自拉目录：登记章节原始 JSON 并转统一章节列表（itemId=章节地址）。 */
  async loadChapters(): Promise<FqChapter[]> {
    const toc: FqLegadoToc = await FqBackend.get().legadoToc(this.sourceJson, this.bookJson);
    this.setChapters(toc.chapters);
    return fqLegadoChaptersToReaderChapters(toc.chapters);
  }

  /** 加载一章音频直链（itemId 即章节地址）。 */
  async loadAudioSource(itemId: string): Promise<FqAudioSource> {
    const chapterJson: string | undefined = this.chapterJsons.get(itemId);
    if (chapterJson === undefined) {
      throw new Error('章节内容上下文缺失，请重新进入本书');
    }
    const raw: string =
      await FqBackend.get().legadoContent(this.sourceJson, this.bookJson, chapterJson);
    const url: string = fqLegadoParseAudioUrl(raw, itemId);
    if (url.length === 0) {
      throw new Error('未解析到音频地址，该源可能不是听书源');
    }
    return new FqAudioSource(itemId, url, '', 0);
  }
}

/**
 * 书源视频上下文（legado:{hash} 书架 id 关联）：章节正文规则返回视频直链
 * （JSON url / 纯 URL / HTML video / m3u8），供播放页取流注入使用。
 */
export class FqLegadoVideoContext {
  private readonly sourceJson: string;
  private readonly bookJson: string;
  /** 章节地址 → 章节原始 JSON（视频请求上下文）。 */
  private readonly chapterJsons: Map<string, string> = new Map<string, string>();

  constructor(sourceJson: string, bookJson: string) {
    this.sourceJson = sourceJson;
    this.bookJson = bookJson;
    fqCtxMemoPut(sourceJson, bookJson, (m: FqLegadoCtxMemos): void => {
      m.video = this;
    });
  }

  /** 按 legado:{hash} 书架 id 重建（播放页未注入上下文的入口）。 */
  static fromShelfId(shelfId: string): FqLegadoVideoContext | null {
    const record = fqLegadoShelf().byId(shelfId);
    if (record !== null) {
      const entry = fqLegadoSources().bySourceUrl(record.sourceUrl);
      if (entry !== null) {
        return new FqLegadoVideoContext(entry.sourceJson, record.bookJson);
      }
    }
    return fqLegadoCtxMemo.get(shelfId)?.video ?? null;
  }

  /** 目录章节预登记（详情页已拉目录时随行注入，播放页免重拉）。 */
  setChapters(chapters: FqLegadoChapter[]): void {
    for (const chapter of chapters) {
      this.chapterJsons.set(chapter.url, chapter.rawJson);
    }
  }

  /** 自拉目录：登记章节原始 JSON 并转统一章节列表（itemId=章节地址）。 */
  async loadChapters(): Promise<FqChapter[]> {
    const toc: FqLegadoToc = await FqBackend.get().legadoToc(this.sourceJson, this.bookJson);
    this.setChapters(toc.chapters);
    return fqLegadoChaptersToReaderChapters(toc.chapters);
  }

  /** 加载一集视频直链（相对地址按章节页补全）。 */
  async loadVideoUrl(chapter: FqChapter): Promise<string> {
    const chapterJson: string | undefined = this.chapterJsons.get(chapter.itemId);
    if (chapterJson === undefined) {
      throw new Error('章节内容上下文缺失，请重新进入本书');
    }
    const raw: string =
      await FqBackend.get().legadoContent(this.sourceJson, this.bookJson, chapterJson);
    const trimmed: string = raw.trim();
    // 书源规则自身报错（「⚠ 未找到播放数据 / 播放器无响应 …」）：直接透出原因，
    // 不能当视频地址去开播放器（否则表现为一直缓冲不出来，2026-12-21）
    if (trimmed.startsWith('⚠')) {
      FqLog.w('legado', `video rule warning: ${trimmed.substring(0, 240)}`);
      throw new Error(trimmed.length > 160 ? trimmed.substring(0, 160) : trimmed);
    }
    const url: string = fqLegadoParseVideoUrl(raw, chapter.itemId);
    if (url.length === 0) {
      FqLog.w('legado', `video url empty raw=${trimmed.substring(0, 240)}`);
      throw new Error('未解析到视频地址，该源可能不是视频源');
    }
    return url;
  }
}
