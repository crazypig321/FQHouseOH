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
  fqLegadoParseAudioUrl, fqLegadoParseImages, fqLegadoParseVideoUrl } from '../model/FqLegadoModels';
import { fqNormalizeChapterText } from './FqParser';
import { fqLegadoShelf } from './FqLegadoShelf';
import { fqLegadoSources } from './FqLegadoSources';

export class FqLegadoReaderContext {
  private readonly sourceJson: string;
  private readonly bookJson: string;
  /** 章节地址 → 章节原始 JSON（正文请求上下文）。 */
  private readonly chapterJsons: Map<string, string> = new Map<string, string>();

  constructor(sourceJson: string, bookJson: string) {
    this.sourceJson = sourceJson;
    this.bookJson = bookJson;
  }

  /** 按 legado:{hash} 书架 id 重建（详情页书架入口、阅读页未注入上下文的入口）；
   *  收藏记录或来源书源缺失返回 null（调用方显式报错）。 */
  static fromShelfId(shelfId: string): FqLegadoReaderContext | null {
    const record = fqLegadoShelf().byId(shelfId);
    if (record === null) {
      return null;
    }
    const entry = fqLegadoSources().bySourceUrl(record.sourceUrl);
    if (entry === null) {
      return null;
    }
    return new FqLegadoReaderContext(entry.sourceJson, record.bookJson);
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
    return fqLegadoChaptersToReaderChapters(toc.chapters);
  }

  /** 加载章节正文：章节原始 JSON 缺失（目录未拉/章节不在目录）显式报错，
   *  防止后端收到空上下文静默返回空文。
   *  部分书源 content 规则返回原始 HTML：与七猫/书旗同链归一化
   *  （剥隐藏块/标签/实体解码 + 章名占首行），章节缓存/TTS 落的即净文本。 */
  async loadText(chapter: FqChapter): Promise<string> {
    const chapterJson: string | undefined = this.chapterJsons.get(chapter.itemId);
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

  constructor(sourceJson: string, bookJson: string) {
    this.sourceJson = sourceJson;
    this.bookJson = bookJson;
  }

  /** 按 legado:{hash} 书架 id 重建（漫画页未注入上下文的入口）。 */
  static fromShelfId(shelfId: string): FqLegadoComicContext | null {
    const record = fqLegadoShelf().byId(shelfId);
    if (record === null) {
      return null;
    }
    const entry = fqLegadoSources().bySourceUrl(record.sourceUrl);
    if (entry === null) {
      return null;
    }
    return new FqLegadoComicContext(entry.sourceJson, record.bookJson);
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

  /** 加载一话图片清单（相对地址按章节页补全）。 */
  async loadImages(chapter: FqChapter): Promise<string[]> {
    const chapterJson: string | undefined = this.chapterJsons.get(chapter.itemId);
    if (chapterJson === undefined) {
      throw new Error('章节内容上下文缺失，请重新进入本书');
    }
    const raw: string =
      await FqBackend.get().legadoContent(this.sourceJson, this.bookJson, chapterJson);
    return fqLegadoParseImages(raw, chapter.itemId);
  }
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
  }

  /** 按 legado:{hash} 书架 id 重建（听书页未注入上下文的入口）。 */
  static fromShelfId(shelfId: string): FqLegadoAudioContext | null {
    const record = fqLegadoShelf().byId(shelfId);
    if (record === null) {
      return null;
    }
    const entry = fqLegadoSources().bySourceUrl(record.sourceUrl);
    if (entry === null) {
      return null;
    }
    return new FqLegadoAudioContext(entry.sourceJson, record.bookJson);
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
  }

  /** 按 legado:{hash} 书架 id 重建（播放页未注入上下文的入口）。 */
  static fromShelfId(shelfId: string): FqLegadoVideoContext | null {
    const record = fqLegadoShelf().byId(shelfId);
    if (record === null) {
      return null;
    }
    const entry = fqLegadoSources().bySourceUrl(record.sourceUrl);
    if (entry === null) {
      return null;
    }
    return new FqLegadoVideoContext(entry.sourceJson, record.bookJson);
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
    const url: string = fqLegadoParseVideoUrl(raw, chapter.itemId);
    if (url.length === 0) {
      throw new Error('未解析到视频地址，该源可能不是视频源');
    }
    return url;
  }
}
