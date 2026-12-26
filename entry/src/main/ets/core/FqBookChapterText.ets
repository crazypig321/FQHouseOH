/**
 * 按书读取章节正文（与听书会话无关的公共入口）：
 * 书籍详情页「识别角色」等需要在未进听书页时取章节正文的场景使用。
 * 顺序与 FqAudioSession.fetchTtsChapterText 一致：章节缓存优先 → 外部 loader（书源）→
 * 书旗/七猫/后端正文；成功写章节缓存（与阅读/听书共享），失败回退缓存，仍无则返回空串。
 */

import { FqChapter } from '../model/FqModels';
import { FqNormalizedChapter } from '../reader/ReaderTypes';
import { FqBackend } from './FqBackend';
import { FqChapterCacheStore } from './FqChapterCacheStore';
import { FqReplaceRules } from './FqReplaceRules';
import { fqIsQimaoBookId, fqQimaoRawBookId } from '../model/FqQimaoModels';
import { fqIsShuqiBookId, fqShuqiRawBookId } from '../model/FqShuqiModels';

/** 读单章正文（失败返回空串，不抛错，由调用方按空样本跳过）。 */
export async function fqLoadBookChapterText(bookId: string, chapter: FqChapter,
  loader: ((chapter: FqChapter) => Promise<string>) | null): Promise<string> {
  const cachedText: string = FqChapterCacheStore.read(bookId, chapter.itemId);
  if (cachedText.trim().length > 0) {
    return FqReplaceRules.apply(cachedText, bookId);
  }
  try {
    if (loader !== null) {
      const text: string = await loader(chapter);
      if (text.trim().length === 0) {
        return '';
      }
      FqChapterCacheStore.write(bookId, chapter.itemId, chapter.title, text);
      return FqReplaceRules.apply(text, bookId);
    }
    if (fqIsShuqiBookId(bookId)) {
      const text: string = await FqBackend.get().shuqiChapterText(
        fqShuqiRawBookId(bookId), chapter.itemId, chapter.title);
      if (text.trim().length === 0) {
        return '';
      }
      FqChapterCacheStore.write(bookId, chapter.itemId, chapter.title, text);
      return FqReplaceRules.apply(text, bookId);
    }
    if (fqIsQimaoBookId(bookId)) {
      const text: string = await FqBackend.get().qimaoChapterText(
        fqQimaoRawBookId(bookId), chapter.itemId, chapter.title);
      if (text.trim().length === 0) {
        return '';
      }
      FqChapterCacheStore.write(bookId, chapter.itemId, chapter.title, text);
      return FqReplaceRules.apply(text, bookId);
    }
    const normalized: FqNormalizedChapter = await FqBackend.get()
      .chapterTextWithIdx(chapter.itemId, chapter.title);
    if (normalized.text.trim().length === 0) {
      return '';
    }
    FqChapterCacheStore.write(bookId, chapter.itemId, chapter.title, normalized.text);
    return FqReplaceRules.apply(normalized.text, bookId);
  } catch (error) {
    const cached: string = FqChapterCacheStore.read(bookId, chapter.itemId);
    return cached.trim().length > 0 ? FqReplaceRules.apply(cached, bookId) : '';
  }
}
