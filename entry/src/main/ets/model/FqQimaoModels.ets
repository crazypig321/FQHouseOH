/**
 * 七猫数据源的模型与解析（对齐 rust/src/endpoints/qimao + upstream/qimao）。
 * 后端 /api/v1/qimao/* 已把上游字段归一化成稳定形状，这里只做类型包装，
 * 不再重做一遍字段兜底。这条链路是只读的：不写历史/书架/章节缓存/进度。
 */

import { FqBookDetail, FqChapter, FqMediaItem } from './FqModels';
import { fqAsArray, fqAsInt, fqAsRecord, fqBool, fqNum, fqStr } from '../core/FqJson';

/** FqMediaItem.source 的七猫取值。 */
export const FQ_QIMAO_SOURCE_ID: string = 'qimao';

/** 七猫统一键前缀（阅读进度/章节缓存/听书会话键隔离，防纯数字 bookId 与番茄撞号）。 */
export const FQ_QIMAO_BOOK_ID_PREFIX: string = 'qimao:';

/** 七猫统一键判据（'qimao:xxx'）。 */
export function fqIsQimaoBookId(bookId: string): boolean {
  return bookId.startsWith(FQ_QIMAO_BOOK_ID_PREFIX);
}

/** 'qimao:xxx' → 上游原始 bookId；非七猫键原样返回。 */
export function fqQimaoRawBookId(bookId: string): string {
  return fqIsQimaoBookId(bookId)
    ? bookId.substring(FQ_QIMAO_BOOK_ID_PREFIX.length) : bookId;
}

/** 七猫条目判据。 */
export function fqIsQimaoItem(item: FqMediaItem): boolean {
  return item.source === FQ_QIMAO_SOURCE_ID;
}

/**
 * 七猫搜索词 ID 识别：仅 `id:`/`id：` 前缀显式指定走 ID 直查。
 * 七猫 bookId 无长度特征（纯数字、较短），纯数字查询不做 ID 判定，
 * 由搜索页做「ID 直查命中置顶 + 关键词结果」合并，避免误伤数字书名。
 */
export function fqQimaoIdFromSearch(query: string): string | null {
  const value: string = query.trim();
  const stripped: string = value.replace(/^id\s*[:：]\s*/i, '');
  if (stripped !== value) {
    const id: string = stripped.trim();
    return id.length > 0 ? id : null;
  }
  return null;
}

/** 书籍详情（/api/v1/qimao/book 的 data）。 */
export class FqQimaoBook {
  readonly bookId: string;
  readonly name: string;
  readonly author: string;
  readonly intro: string;
  /** 分类/标签/状态逗号串（后端已拼接）。 */
  readonly kind: string;
  readonly coverUrl: string;
  /** 字数文案（后端已归一化成「132.8万字」形态）。 */
  readonly wordCount: string;
  readonly lastChapter: string;
  /** 完结 / 连载 / 空串未知。 */
  readonly status: string;
  /** 总章数（0 表示详情没拿全）。 */
  readonly chapterTotalNum: number;

  constructor(bookId: string, name: string, author: string, intro: string, kind: string,
    coverUrl: string, wordCount: string, lastChapter: string, status: string,
    chapterTotalNum: number) {
    this.bookId = bookId;
    this.name = name;
    this.author = author;
    this.intro = intro;
    this.kind = kind;
    this.coverUrl = coverUrl;
    this.wordCount = wordCount;
    this.lastChapter = lastChapter;
    this.status = status;
    this.chapterTotalNum = chapterTotalNum;
  }

  /** 转搜索卡片同款条目（七猫只读来源标记）。 */
  toMediaItem(): FqMediaItem {
    return new FqMediaItem(this.bookId, this.name, this.coverUrl, this.author,
      '', '', 'book', 0, this.intro, '', '', 0, null, FQ_QIMAO_SOURCE_ID);
  }
}

/** 空详情占位（组件默认值用）。 */
export function fqEmptyQimaoBook(): FqQimaoBook {
  return new FqQimaoBook('', '', '', '', '', '', '', '', '', 0);
}

/** 七猫状态文案 → FqBookDetail.creationStatus（0 完结 / 1 连载 / -1 未知）。 */
function fqQimaoCreationStatus(status: string): number {
  if (status === '完结') {
    return 0;
  }
  if (status === '连载') {
    return 1;
  }
  return -1;
}

/** 「132.8万字」形态文案 → 字数（解析失败 0，FqBookDetail.wordLabel 再格式化回同形态）。 */
function fqQimaoWordNumber(wordCount: string): number {
  const label: string = wordCount.trim();
  if (label.length === 0) {
    return 0;
  }
  let scale: number = 1;
  let digits: string = label;
  if (label.endsWith('万字')) {
    scale = 10000;
    digits = label.substring(0, label.length - 2);
  } else if (label.endsWith('亿字')) {
    scale = 100000000;
    digits = label.substring(0, label.length - 2);
  } else if (label.endsWith('字')) {
    digits = label.substring(0, label.length - 1);
  }
  const value: number = Number.parseFloat(digits);
  if (Number.isNaN(value) || value < 0) {
    return 0;
  }
  return Math.round(value * scale);
}

/** 「分类,标签…,状态」逗号串拆分（trim + 去空段）。 */
function fqSplitQimaoKinds(raw: string): string[] {
  const kinds: string[] = [];
  const parts: string[] = raw.split(',');
  for (const part of parts) {
    const kind: string = part.trim();
    if (kind.length > 0) {
      kinds.push(kind);
    }
  }
  return kinds;
}

/** 七猫详情 → 番茄详情模型（复用 DetailPage 展示；无评分/作者头像，评论区隐藏）。
 *  kind 逗号串：首段（分类）进书名下元信息行；全部段（含首段）进简介标签区。 */
export function fqQimaoBookToDetail(book: FqQimaoBook): FqBookDetail {
  const kinds: string[] = fqSplitQimaoKinds(book.kind);
  return new FqBookDetail(
    book.bookId,
    book.name,
    book.author,
    book.intro,
    book.coverUrl,
    kinds.length > 0 ? kinds[0] : '',
    fqQimaoCreationStatus(book.status),
    fqQimaoWordNumber(book.wordCount),
    book.chapterTotalNum,
    '',
    '',
    kinds,
    false,
    '',
    '',
    '',
    '',
  );
}

/** 目录里的一章。 */
export class FqQimaoChapter {
  readonly chapterId: string;
  readonly title: string;
  readonly isVip: boolean;

  constructor(chapterId: string, title: string, isVip: boolean) {
    this.chapterId = chapterId;
    this.title = title;
    this.isVip = isVip;
  }
}

/** 目录响应的 data。 */
export class FqQimaoToc {
  readonly path: string;
  readonly total: number;
  readonly chapters: FqQimaoChapter[];

  constructor(path: string, total: number, chapters: FqQimaoChapter[]) {
    this.path = path;
    this.total = total;
    this.chapters = chapters;
  }

  /** 七猫目录章名始终为上游真实章名（无书旗「第N章」占位回退）。 */
  get hasRealTitles(): boolean {
    return true;
  }

  /** 转阅读器章节列表。 */
  toReaderChapters(): FqChapter[] {
    const list: FqChapter[] = [];
    for (const chapter of this.chapters) {
      list.push(new FqChapter(chapter.chapterId, chapter.title, ''));
    }
    return list;
  }
}

/** 搜索响应：条目列表 + 上游分页游标（nextPage > 0 表示还有下一页，可「加载更多」）。 */
export class FqQimaoSearchPage {
  readonly items: FqMediaItem[];
  readonly nextPage: number;

  constructor(items: FqMediaItem[], nextPage: number) {
    this.items = items;
    this.nextPage = nextPage;
  }
}

/** 搜索响应 → 卡片条目（后端已过滤运营位/短剧条目并按 id 去重；这里再按 kind:id 兜底）。 */
export function fqParseQimaoSearch(payload: Record<string, Object>): FqMediaItem[] {
  const items: FqMediaItem[] = [];
  const seen: Set<string> = new Set<string>();
  const rows: Object[] | null = fqAsArray(payload['data']);
  if (rows === null) {
    return items;
  }
  for (const row of rows) {
    const rec: Record<string, Object> | null = fqAsRecord(row);
    if (rec === null) {
      continue;
    }
    const item: FqMediaItem = fqQimaoItemFromSearch(rec);
    if (item.id.length === 0) {
      continue;
    }
    const key: string = `${item.kind}:${item.id}`;
    if (seen.has(key)) {
      continue;
    }
    seen.add(key);
    items.push(item);
  }
  return items;
}

/** 搜索响应 → 分页结果（items + nextPage 游标；游标由 rust `meta.next_page` 透传，0 = 没有下一页）。 */
export function fqParseQimaoSearchPage(payload: Record<string, Object>): FqQimaoSearchPage {
  const items: FqMediaItem[] = fqParseQimaoSearch(payload);
  const nextPage: number = fqNum(payload, 'nextPage');
  return new FqQimaoSearchPage(items, nextPage);
}

/** 搜索条目 → FqMediaItem（badge/ep 置空、kind 固定 book、评分取官方 score 字段
 *  （0-10 分制，仅搜索接口有；详情接口无评分）；status 映射 creationStatus 供搜索页完结状态筛选）。 */
function fqQimaoItemFromSearch(rec: Record<string, Object>): FqMediaItem {
  return new FqMediaItem(
    fqStr(rec, 'bookId'),
    fqStr(rec, 'name'),
    fqStr(rec, 'coverUrl'),
    fqStr(rec, 'author'),
    '',
    '',
    'book',
    fqNum(rec, 'score'),
    fqStr(rec, 'intro'),
    '',
    '',
    0,
    null,
    FQ_QIMAO_SOURCE_ID,
    fqQimaoCreationStatus(fqStr(rec, 'status')),
  );
}

/** 详情响应 data → FqQimaoBook；data 缺失返回空占位。 */
export function fqParseQimaoBook(payload: Record<string, Object>): FqQimaoBook {
  const data: Record<string, Object> | null = fqAsRecord(payload['data']);
  if (data === null) {
    return fqEmptyQimaoBook();
  }
  return new FqQimaoBook(
    fqStr(data, 'bookId'),
    fqStr(data, 'name'),
    fqStr(data, 'author'),
    fqStr(data, 'intro'),
    fqStr(data, 'kind'),
    fqStr(data, 'coverUrl'),
    fqStr(data, 'wordCount'),
    fqStr(data, 'lastChapter'),
    fqStr(data, 'status'),
    fqAsInt(data['chapterTotalNum'], 0),
  );
}

/** 目录响应 data → FqQimaoToc；data 缺失返回空目录。 */
export function fqParseQimaoToc(payload: Record<string, Object>): FqQimaoToc {
  const data: Record<string, Object> | null = fqAsRecord(payload['data']);
  if (data === null) {
    return new FqQimaoToc('', 0, []);
  }
  const chapters: FqQimaoChapter[] = [];
  const rows: Object[] | null = fqAsArray(data['chapters']);
  if (rows !== null) {
    for (const row of rows) {
      const rec: Record<string, Object> | null = fqAsRecord(row);
      if (rec === null) {
        continue;
      }
      const id: string = fqStr(rec, 'chapterId');
      if (id.length === 0) {
        continue;
      }
      chapters.push(new FqQimaoChapter(id, fqStr(rec, 'title'), fqBool(rec, 'isVip')));
    }
  }
  const total: number = fqAsInt(data['total'], 0);
  return new FqQimaoToc(fqStr(data, 'path'), total > 0 ? total : chapters.length, chapters);
}

/** 正文响应 data.content → 章节文本；缺失返回空串（调用方按空章报错）。 */
export function fqParseQimaoChapterText(payload: Record<string, Object>): string {
  const data: Record<string, Object> | null = fqAsRecord(payload['data']);
  if (data === null) {
    return '';
  }
  return fqStr(data, 'content');
}
