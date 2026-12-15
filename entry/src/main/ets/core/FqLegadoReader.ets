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
import { FqLegadoChapter, FqLegadoToc, fqLegadoChaptersToReaderChapters } from '../model/FqLegadoModels';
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
