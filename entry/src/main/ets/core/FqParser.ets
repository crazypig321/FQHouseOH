/**
 * 后端 JSON 载荷解析器。
 *
 * 忠实移植 fqapp lib/models/media_item.dart 的
 * MediaItem.fromRaw / parseMediaItems / parseSearchTabs / separateManjuSearchTabs
 * 与 lib/models/book_detail.dart 的 BookDetail.fromPayload（M1 用到的子集）。
 */

import { util } from '@kit.ArkTS';
import {
  fqAsArray,
  fqAsInt,
  fqAsRecord,
  fqEmptyRecord,
  fqFirstString,
  fqIsCreatorComment,
  fqKeys,
  fqNum,
  fqParseObject,
  fqShallowMergeInto,
  fqStr,
  fqTruthyAny,
} from './FqJson';
import {
  FqAuthorProfile,
  FqAuthorWork,
  FqBookComment,
  FqBookCommentPage,
  FqCommentReply,
  FqCommentReplyPage,
  FqBookDetail,
  FqChapter,
  FqDanmaku,
  FqDanmakuPage,
  FqEpisodeCommentPage,
  FqEpisodeSource,
  FqEpisodeVariant,
  FqHomePage,
  FqHongguoChapters,
  FqHongguoDiscoveryPage,
  FqHgPanelRow,
  FqHgPanelWord,
  FqHongguoMap,
  FqMediaItem,
  FqRankBoard,
  FqRankCatalog,
  FqRankCategory,
  FqRankEntry,
  FqRankTab,
  FqSearchTab,
  FqHotSearchEntry,
  FqSeriesRelateBook,
  FqRelatedSeries,
  FqMediaTag,
  fqEmptyRankCatalog,
  fqFormatCounter,
  FqChapterIdeaMeta,
} from '../model/FqModels';
import { FqNormalizedChapter, FqParagraphComment, FqParagraphCommentPage } from '../reader/ReaderTypes';

const VIDEO_RE: RegExp = /短剧|短片|剧集|video|drama/i;
const MANGA_RE: RegExp = /漫画|轻漫|条漫|comic|manga/i;
const AUDIO_RE: RegExp = /有声|听书|音频|朗读|audio|novelfm/i;

const VIDEO_KEYS: string[] = ['video_id', 'vid', 'pseries_id', 'series_id', 'video_platform', 'use_video_model'];
const MANGA_KEYS: string[] = ['manga_id', 'comic_id', 'manga_type', 'manga_info', 'comic_info', 'is_manga', 'is_comic'];
const AUDIO_KEYS: string[] = [
  'album_id', 'audio_book_id', 'audio_id', 'listen_book_id',
  'audio_info', 'tone_id', 'is_audio', 'is_listen',
];
const TEXT_BLOB_KEYS: string[] = ['category', 'type', 'book_type_name', 'cell_alias', 'card_tips'];

const IDENTITY_KEYS: string[] = [
  'book_id', 'video_id', 'vid', 'series_id', 'pseries_id',
  'manga_id', 'comic_id', 'audio_book_id', 'audio_id', 'id', 'item_id',
];

const VISIT_KEYS: string[] = [
  'tab_item', 'cell_data', 'cell_view', 'book_data', 'search_tabs',
  'data', 'items', 'lists', 'item_data_list', 'recommend_list',
];

const SEARCH_MEDIA_ID_KEYS: string[] = [
  'book_id', 'video_id', 'vid', 'series_id', 'pseries_id',
  'manga_id', 'comic_id', 'audio_book_id', 'audio_id', 'album_id',
  'item_id', 'id',
];
const SEARCH_MEDIA_CONTENT_KEYS: string[] = [
  'title', 'name', 'raw_book_name', 'book_name',
  'thumb_url', 'cover', 'cover_url', 'poster', 'author', 'author_name',
];

// ---------------------------------------------------------------------------
// MediaItem.fromRaw
// ---------------------------------------------------------------------------

function fqNormalizeKind(value: Object | undefined): string {
  const raw: string = typeof value === 'string' ? value.trim().toLowerCase() : '';
  if (raw === 'manju' || raw === 'comic_drama' || raw === '漫剧' || raw === '动态漫') {
    return 'manju';
  }
  if (raw === 'video' || raw === 'drama' || raw === 'short_drama' || raw === 'short-drama' || raw === '短剧' || raw === '短片') {
    return 'video';
  }
  if (raw === 'manga' || raw === 'comic' || raw === '漫画') {
    return 'manga';
  }
  if (raw === 'audio' || raw === 'audiobook' || raw === 'audio_book' || raw === '听书' || raw === '有声') {
    return 'audio';
  }
  if (raw === 'book' || raw === 'novel' || raw === '小说') {
    return 'book';
  }
  return '';
}

/** Dart `_mapFrom`：Map 取本体，非空 List 取首元素。 */
function fqMapFrom(value: Object | undefined): Record<string, Object> | null {
  const asRec: Record<string, Object> | null = fqAsRecord(value);
  if (asRec !== null) {
    return asRec;
  }
  const asArr: Object[] | null = fqAsArray(value);
  if (asArr !== null && asArr.length > 0) {
    return fqAsRecord(asArr[0]);
  }
  return null;
}

function fqDig(value: Object | undefined, keys: string[]): string {
  let current: Object | undefined = value;
  for (const key of keys) {
    const rec: Record<string, Object> | null = fqAsRecord(current);
    if (rec === null) {
      return '';
    }
    current = rec[key];
  }
  if (typeof current === 'string' && current.length > 0) {
    return current;
  }
  return '';
}

function fqMatchesGenre(rec: Record<string, Object>, genre: number, genreType: number): boolean {
  const rawGenre: Object | undefined = rec['genre'];
  const genreOk: boolean = typeof rawGenre === 'number'
    ? rawGenre === genre
    : (typeof rawGenre === 'string' && rawGenre.trim() === genre.toString());
  if (!genreOk) {
    return false;
  }
  if (genreType < 0) {
    return true;
  }
  const rawType: Object | undefined = rec['genre_type'];
  return typeof rawType === 'number'
    ? rawType === genreType
    : (typeof rawType === 'string' && rawType.trim() === genreType.toString());
}

function fqTextBlob(values: Object[]): string {
  const parts: string[] = [];
  const visit = (value: Object): void => {
    if (value === null || value === undefined) {
      return;
    }
    const arr: Object[] | null = fqAsArray(value);
    if (arr !== null) {
      for (const child of arr) {
        visit(child);
      }
      return;
    }
    const rec: Record<string, Object> | null = fqAsRecord(value);
    if (rec !== null) {
      visit(rec['name']);
      visit(rec['title']);
      visit(rec['text']);
      visit(rec['category']);
      visit(rec['type']);
      visit(rec['tag_name']);
      visit(rec['tag_title']);
      return;
    }
    parts.push(`${value}`);
  };
  for (const value of values) {
    visit(value);
  }
  return parts.join(' ');
}

function fqBlobKeysOf(rec: Record<string, Object>): Object[] {
  const values: Object[] = [];
  for (const key of TEXT_BLOB_KEYS) {
    values.push(rec[key]);
  }
  return values;
}

function fqIsVideoItem(item: Record<string, Object>, bd: Record<string, Object>): boolean {
  const text: string = fqTextBlob(fqBlobKeysOf(item).concat(fqBlobKeysOf(bd)));
  return fqMatchesGenre(item, 203, -1)
    || fqMatchesGenre(bd, 203, -1)
    || fqTruthyAny(item, VIDEO_KEYS)
    || fqTruthyAny(bd, VIDEO_KEYS)
    || VIDEO_RE.test(text);
}

function fqHasManjuTag(value: Object | undefined): boolean {
  if (value === null || value === undefined) {
    return false;
  }
  const rec: Record<string, Object> | null = fqAsRecord(value);
  if (rec !== null) {
    return fqHasManjuTag(rec['text']);
  }
  const arr: Object[] | null = fqAsArray(value);
  if (arr !== null) {
    for (const child of arr) {
      if (fqHasManjuTag(child)) {
        return true;
      }
    }
    return false;
  }
  if (typeof value === 'string') {
    const trimmed: string = value.trim();
    return trimmed === '漫剧' || trimmed === '动态漫' || trimmed === '动态漫画';
  }
  return false;
}

function fqIsManjuItem(item: Record<string, Object>, bd: Record<string, Object>): boolean {
  const matches = (rec: Record<string, Object>): boolean => {
    return fqMatchesGenre(rec, 205, -1)
      || fqHasManjuTag(rec['tag_info'])
      || fqHasManjuTag(rec['cover_tag_info_list'])
      || fqHasManjuTag(rec['book_type_name'])
      || fqHasManjuTag(rec['type']);
  };
  return matches(item) || matches(bd);
}

function fqIsMangaItem(item: Record<string, Object>, bd: Record<string, Object>): boolean {
  const text: string = fqTextBlob(fqBlobKeysOf(item).concat(fqBlobKeysOf(bd)));
  return fqMatchesGenre(item, 1, 110)
    || fqMatchesGenre(bd, 1, 110)
    || fqTruthyAny(item, MANGA_KEYS)
    || fqTruthyAny(bd, MANGA_KEYS)
    || MANGA_RE.test(text);
}

function fqIsAudioItem(item: Record<string, Object>, bd: Record<string, Object>): boolean {
  const text: string = fqTextBlob(fqBlobKeysOf(item).concat(fqBlobKeysOf(bd)));
  return fqMatchesGenre(item, 4, -1)
    || fqMatchesGenre(bd, 4, -1)
    || fqTruthyAny(item, AUDIO_KEYS)
    || fqTruthyAny(bd, AUDIO_KEYS)
    || AUDIO_RE.test(text);
}

function fqValidScore(raw: Object | undefined): number {
  const text: string = typeof raw === 'string'
    ? raw.trim()
    : (typeof raw === 'number' ? raw.toString() : '');
  if (text.length === 0) {
    return 0;
  }
  const value: number = Number.parseFloat(text);
  if (!Number.isFinite(value) || value <= 0 || value > 10) {
    return 0;
  }
  return value;
}

function fqIdKeysOfKind(kind: string): string[] {
  if (kind === 'video' || kind === 'manju') {
    return ['series_id_str', 'video_id', 'vid', 'pseries_id', 'series_id', 'item_id', 'id', 'book_id', 'cell_id'];
  }
  if (kind === 'manga') {
    return ['manga_id', 'comic_id', 'book_id', 'item_id', 'id', 'cell_id'];
  }
  if (kind === 'audio') {
    return ['audio_book_id', 'audio_id', 'album_id', 'book_id', 'item_id', 'id', 'cell_id'];
  }
  return ['book_id', 'item_id', 'id', 'cell_id'];
}

/**
 * 从原始卡片记录构造 FqMediaItem。
 * @param forcedKind 非空时覆盖类型推断（如漫剧 tab 强制 'manju'）。
 */
export function fqItemFromRaw(rec: Record<string, Object>, forcedKind: string): FqMediaItem {
  const bd: Record<string, Object> = fqMapFrom(rec['book_data']) ?? rec;
  const highlightTitle: string = fqDig(rec['search_high_light'] ?? rec['title'], ['text']);

  let kind: string = forcedKind;
  if (kind.length === 0) {
    const explicitKind: string = fqNormalizeKind(rec['kind']);
    if (explicitKind.length > 0) {
      kind = explicitKind;
    } else if (fqIsManjuItem(rec, bd)) {
      kind = 'manju';
    } else if (fqIsVideoItem(rec, bd)) {
      kind = 'video';
    } else if (fqIsMangaItem(rec, bd)) {
      kind = 'manga';
    } else if (fqIsAudioItem(rec, bd)) {
      kind = 'audio';
    } else {
      kind = 'book';
    }
  }

  const isVideoKind: boolean = kind === 'video' || kind === 'manju';

  let seriesId: string = '';
  let episodeId: string = '';
  if (isVideoKind) {
    const seriesKeys: string[] = ['series_id_str', 'pseries_id', 'series_id'];
    if (fqAsArray(rec['video_data']) !== null) {
      seriesKeys.push('book_id');
    }
    seriesId = fqFirstString(rec, ['seriesId']) || fqFirstString(rec, seriesKeys) || fqFirstString(bd, seriesKeys);
    episodeId = fqFirstString(rec, ['episodeId', 'video_id', 'vid', 'item_id', 'id'])
      || fqFirstString(bd, ['video_id', 'vid', 'item_id', 'id']);
  }

  const idKeys: string[] = fqIdKeysOfKind(kind);
  const id: string = seriesId || fqFirstString(bd, idKeys) || fqFirstString(rec, idKeys);

  const title: string = highlightTitle
    || fqFirstString(rec, ['series_title', 'title', 'name', 'raw_book_name'])
    || fqFirstString(bd, ['title', 'name', 'raw_book_name', 'book_name'])
    || fqFirstString(rec, ['book_name'])
    || fqFirstString(rec, ['cell_name'])
    || '未知';

  const cover: string = fqFirstString(rec, ['series_cover', 'thumb_url', 'cover', 'cover_url', 'poster'])
    || fqFirstString(bd, ['thumb_url', 'cover', 'cover_url', 'poster']);

  const author: string = fqFirstString(rec, ['author', 'author_name'])
    || fqFirstString(bd, ['author', 'author_name']);

  const badge: string = fqFirstString(rec, ['badge', 'category', 'type', 'cell_alias', 'card_tips', 'book_type_name'])
    || fqFirstString(bd, ['badge', 'category', 'type', 'cell_alias', 'card_tips', 'book_type_name']);

  const ep: string = fqFirstString(rec, ['ep', 'serial_count', 'item_count', 'episode_count', 'episode_cnt'])
    || fqFirstString(bd, ['ep', 'serial_count', 'item_count', 'episode_count', 'episode_cnt']);

  const intro: string = fqFirstString(rec, ['series_intro', 'intro', 'abstract'])
    || fqFirstString(bd, ['series_intro', 'intro', 'abstract']);

  const scoreRawBd: Object | undefined = bd['score'];
  const scoreRaw: Object | undefined = scoreRawBd !== undefined && scoreRawBd !== null ? scoreRawBd : rec['score'];
  const score: number = fqValidScore(scoreRaw);

  const followerCount: number = Math.max(
    fqAsInt(rec['followed_cnt'], 0),
    fqAsInt(bd['followed_cnt'], 0),
  );

  // 封面角标：骑在卡片对象本体上（与 title/cover 平级），也可能在 book_data
  const tagInfo: Record<string, Object> | null = fqMapFrom(rec['tag_info']) ??
    fqMapFrom(bd['tag_info']);
  const tag: FqMediaTag | null = fqParseMediaTag(tagInfo);

  // 连载状态（fqapp MediaItem.creationStatus：bd 优先、卡片兜底，非 0/1 视为未知）
  const rawCreationStatus: number = fqAsInt(bd['creation_status'], fqAsInt(rec['creation_status'], -1));
  const creationStatus: number = rawCreationStatus === 0 || rawCreationStatus === 1 ? rawCreationStatus : -1;

  // 信息面板：分类 chips（secondary_infos data_type=3；fallback category_schema
  // name 正则提取，fqapp _secondaryCategories）+ AI 声明（ai_usage_type > 0）
  const categories: string[] = fqSecondaryCategories(
    rec['secondary_infos'] !== undefined ? rec['secondary_infos'] : bd['secondary_infos'],
    rec['category_schema'] !== undefined ? rec['category_schema'] : bd['category_schema']);
  const aiUsageType: number = fqAsInt(rec['ai_usage_type'], fqAsInt(bd['ai_usage_type'], 0));

  return new FqMediaItem(
    id, title, cover, author, badge, ep, kind, score, intro, seriesId, episodeId, followerCount, tag,
    'fanqie', creationStatus, categories, aiUsageType > 0,
  );
}

/**
 * 信息面板分类 chips（fqapp _secondaryCategories）：secondary_infos 中
 * data_type == 3 的 content（其余条目是演员等）；空时 fallback
 * category_schema——`{name: …}` 记录的 JSON 串，正则提 name。
 */
function fqSecondaryCategories(secondaryInfos: Object | undefined,
  fallback: Object | undefined): string[] {
  const names: string[] = [];
  const arr: Object[] | null = fqAsArray(secondaryInfos);
  if (arr !== null) {
    for (const entryValue of arr) {
      const entry: Record<string, Object> | null = fqAsRecord(entryValue);
      if (entry === null) {
        continue;
      }
      const contentType: number = fqAsInt(entry['data_type'], 0);
      const content: Object | undefined = entry['content'];
      if (contentType === 3 && typeof content === 'string' && content.trim().length > 0) {
        names.push(content.trim());
      }
    }
  }
  if (names.length === 0 && typeof fallback === 'string' && fallback.trim().length > 0) {
    const matches: string[] | null = fallback.match(/"name"\s*:\s*"([^"]+)"/g);
    if (matches !== null) {
      for (const match of matches) {
        const found: RegExpMatchArray | null = match.match(/"name"\s*:\s*"([^"]+)"/);
        const name: string = found !== null && found.length > 1 ? found[1].trim() : '';
        if (name.length > 0) {
          names.push(name);
        }
      }
    }
  }
  return names;
}

// ---------------------------------------------------------------------------
// 封面角标（fqapp lib/models/media_item.dart MediaTag.fromRaw）
// ---------------------------------------------------------------------------

/**
 * 解析封面角标（tag_info：`text` + `bg_color`/`dark_bg_color` 渐变组）。
 * 文案为空返回 null；色组只保留合规 `#RRGGBB`（畸形色值不进渲染）。
 */
export function fqParseMediaTag(rec: Record<string, Object> | null): FqMediaTag | null {
  if (rec === null) {
    return null;
  }
  const text: string = fqStr(rec, 'text').trim();
  if (text.length === 0) {
    return null;
  }
  return new FqMediaTag(text, fqHexColorListOf(rec['bg_color']), fqHexColorListOf(rec['dark_bg_color']));
}

/** 提取合规 `#RRGGBB` 色值列表（非该形状的条目丢弃）。 */
function fqHexColorListOf(value: Object | undefined): string[] {
  const out: string[] = [];
  const arr: Object[] | null = fqAsArray(value);
  if (arr === null) {
    return out;
  }
  for (const entry of arr) {
    if (typeof entry === 'string' && /^#[0-9a-fA-F]{6}$/.test(entry.trim())) {
      out.push(entry.trim());
    }
  }
  return out;
}

// ---------------------------------------------------------------------------
// parseMediaItems（首页推荐递归收集）
// ---------------------------------------------------------------------------

export function fqParseMediaItems(payload: Record<string, Object>, forcedKind: string): FqMediaItem[] {
  const root: Object = payload['data'] !== undefined ? payload['data'] : payload;
  const out: FqMediaItem[] = [];
  const seen: Set<string> = new Set<string>();

  const add = (raw: Record<string, Object>): void => {
    const item: FqMediaItem = fqItemFromRaw(raw, forcedKind);
    if (item.id.length === 0) {
      return;
    }
    const key: string = `${item.kind}:${item.id}`;
    if (seen.has(key)) {
      return;
    }
    seen.add(key);
    out.push(item);
  };

  const visit = (value: Object, depth: number): void => {
    if (depth > 14 || value === null || value === undefined) {
      return;
    }
    const arr: Object[] | null = fqAsArray(value);
    if (arr !== null) {
      for (const child of arr) {
        visit(child, depth + 1);
      }
      return;
    }
    const map: Record<string, Object> | null = fqAsRecord(value);
    if (map === null) {
      return;
    }

    // 搜索卡片可能带嵌套 video_data：把父字段与 video_detail 摊平进每个子项。
    const videoData: Object[] | null = fqAsArray(map['video_data']);
    if (videoData !== null && videoData.length > 0) {
      for (const childValue of videoData) {
        const child: Record<string, Object> | null = fqAsRecord(childValue);
        if (child === null) {
          continue;
        }
        const merged: Record<string, Object> = fqEmptyRecord();
        fqShallowMergeInto(merged, map);
        const detail: Record<string, Object> | null = fqAsRecord(child['video_detail']);
        if (detail !== null) {
          fqShallowMergeInto(merged, detail);
        }
        fqShallowMergeInto(merged, child);
        add(merged);
      }
    }

    let hasIdentity: boolean = false;
    for (const key of IDENTITY_KEYS) {
      const v: Object | undefined = map[key];
      if (v !== null && v !== undefined && `${v}`.length > 0) {
        hasIdentity = true;
        break;
      }
    }
    if (hasIdentity) {
      add(map);
    }

    for (const key of VISIT_KEYS) {
      const child: Object | undefined = map[key];
      if (child !== undefined) {
        visit(child, depth + 1);
      }
    }
  };

  visit(root, 0);
  return out;
}

// ---------------------------------------------------------------------------
// 首页：data.tab_item 选卡 + 游标提取
// ---------------------------------------------------------------------------

/** 上游 tab_item 形状非确定（数组或以序号为键的映射），统一收窄为数组。 */
function fqHomepageTabItems(data: Record<string, Object>): Object[] | null {
  const raw: Object | undefined = data['tab_item'];
  const arr: Object[] | null = fqAsArray(raw);
  if (arr !== null) {
    return arr;
  }
  const map: Record<string, Object> | null = fqAsRecord(raw);
  if (map === null) {
    return null;
  }
  const out: Object[] = [];
  for (const key of fqKeys(map)) {
    out.push(map[key]);
  }
  return out;
}

/** 深度优先取第一个非空字符串字段（对齐 Dart `_firstStringField`）。 */
function fqFirstStringField(node: Object | undefined, field: string): string {
  const rec: Record<string, Object> | null = fqAsRecord(node);
  if (rec !== null) {
    const direct: Object | undefined = rec[field];
    if (typeof direct === 'string' && direct.length > 0) {
      return direct;
    }
    for (const key of fqKeys(rec)) {
      const found: string = fqFirstStringField(rec[key], field);
      if (found.length > 0) {
        return found;
      }
    }
    return '';
  }
  const arr: Object[] | null = fqAsArray(node);
  if (arr !== null) {
    for (const element of arr) {
      const found: string = fqFirstStringField(element, field);
      if (found.length > 0) {
        return found;
      }
    }
  }
  return '';
}

export function fqParseHomepage(payload: Record<string, Object>, tabType: number): FqHomePage {
  const data: Record<string, Object> | null = fqAsRecord(payload['data']);
  const tabItems: Object[] | null = data !== null ? fqHomepageTabItems(data) : null;

  let nextOffset: number = -1;
  let sessionId: string = '';
  let matched: Record<string, Object> | null = null;

  if (tabItems !== null) {
    for (const rawValue of tabItems) {
      const raw: Record<string, Object> | null = fqAsRecord(rawValue);
      if (raw === null) {
        continue;
      }
      const rawType: string = fqStr(raw, 'tab_type');
      if (rawType !== tabType.toString()) {
        continue;
      }
      matched = raw;
      const candidate: number = fqNum(raw, 'next_offset');
      if (candidate > 0 && candidate > (nextOffset < 0 ? 0 : nextOffset)) {
        nextOffset = candidate;
      }
      const candidateSession: string = fqStr(raw, 'session_id');
      if (candidateSession.length > 0) {
        sessionId = candidateSession;
      }
    }
  }

  const selected: Record<string, Object> = matched !== null
    ? matched
    : (tabItems !== null ? fqEmptyRecord() : payload);
  const cellId: string = matched !== null ? fqFirstStringField(matched, 'cell_id_str') : '';
  const forcedKind: string = tabType === 24 ? 'manju' : '';
  const items: FqMediaItem[] = fqParseMediaItems(selected, forcedKind);
  return new FqHomePage(items, nextOffset, sessionId, cellId);
}

/**
 * 官方第二段（/api/v1/recommend/series-feed，即 bookmall/cell/change）载荷：
 * 条目 + data.next_offset/session_id 游标。短剧（t8）视频流与听书（t5）
 * 有声书流的实际分页都由本接口承载（fqapp `_seriesFlowPage`）。
 */
export function fqParseSeriesFeed(payload: Record<string, Object>): FqHomePage {
  const data: Record<string, Object> | null = fqAsRecord(payload['data']);
  if (data === null) {
    return new FqHomePage([], -1, '', '');
  }
  const nextOffset: number = fqAsInt(data['next_offset'], 0);
  const sessionId: string = fqStr(data, 'session_id');
  const items: FqMediaItem[] = fqParseMediaItems(data, '');
  return new FqHomePage(items, nextOffset, sessionId, '');
}

// ---------------------------------------------------------------------------
// 搜索：parseSearchTabs + separateManju
// ---------------------------------------------------------------------------

function fqHasMediaId(candidate: Record<string, Object>): boolean {
  for (const key of SEARCH_MEDIA_ID_KEYS) {
    const value: Object | undefined = candidate[key];
    if (value === null || value === undefined) {
      continue;
    }
    const id: string = `${value}`.trim();
    if (id.length > 0 && id !== '0') {
      return true;
    }
  }
  return false;
}

function fqIsSearchMediaNode(item: Record<string, Object>): boolean {
  const bdRec: Record<string, Object> | null = fqAsRecord(item['book_data']);
  if (bdRec !== null && fqHasMediaId(bdRec)) {
    return true;
  }
  const bdArr: Object[] | null = fqAsArray(item['book_data']);
  if (bdArr !== null) {
    for (const value of bdArr) {
      const rec: Record<string, Object> | null = fqAsRecord(value);
      if (rec !== null && fqHasMediaId(rec)) {
        return true;
      }
    }
  }
  if (!fqHasMediaId(item)) {
    return false;
  }
  for (const key of SEARCH_MEDIA_CONTENT_KEYS) {
    const value: Object | undefined = item[key];
    if (value !== null && value !== undefined && `${value}`.trim().length > 0) {
      return true;
    }
  }
  return false;
}

export function fqSeparateManjuTabs(tabs: FqSearchTab[]): FqSearchTab[] {
  const manjuItems: FqMediaItem[] = [];
  const seen: Set<string> = new Set<string>();
  let source: FqSearchTab | null = null;
  for (const tab of tabs) {
    if (tab.title === '短剧' || tab.title === '漫剧') {
      source = tab;
    }
    for (const item of tab.items) {
      if (item.kind === 'manju' && item.id.length > 0 && !seen.has(item.id)) {
        seen.add(item.id);
        manjuItems.push(item);
      }
    }
  }
  if (source === null && manjuItems.length === 0) {
    return tabs;
  }
  const manjuTab: FqSearchTab = new FqSearchTab(
    '漫剧',
    manjuItems,
    source !== null ? source.hasMore : false,
    source !== null ? source.nextOffset : 0,
  );
  const result: FqSearchTab[] = [];
  let inserted: boolean = false;
  for (const tab of tabs) {
    if (tab.title === '漫剧') {
      continue;
    }
    const keepAll: boolean = tab.title !== '短剧' && tab.title !== '小说' && tab.title !== '书籍'
      && tab.title !== '漫画' && tab.title !== '听书';
    const items: FqMediaItem[] = keepAll
      ? tab.items
      : tab.items.filter((item: FqMediaItem): boolean => item.kind !== 'manju');
    result.push(new FqSearchTab(tab.title, items, tab.hasMore, tab.nextOffset));
    if (tab.title === '短剧') {
      result.push(manjuTab);
      inserted = true;
    }
  }
  if (!inserted) {
    result.push(manjuTab);
  }
  return result;
}

/**
 * 解析 /api/search 或 /api/v1/search 载荷为分栏。
 * @param tabType 非零时只保留该 tab_type 的分栏。
 */
export function fqParseSearchTabs(payload: Record<string, Object>, tabType: number): FqSearchTab[] {
  const data: Record<string, Object> = fqAsRecord(payload['data']) ?? payload;
  const tabs: Object[] | null = fqAsArray(data['search_tabs']);
  if (tabs === null) {
    return [];
  }

  const requestedTitle: string = fqRequestedTitleOf(tabType);
  const parsed: FqSearchTab[] = [];
  for (const rawTabValue of tabs) {
    const rawTab: Record<string, Object> | null = fqAsRecord(rawTabValue);
    if (rawTab === null) {
      continue;
    }
    if (tabType !== 0) {
      const type: number = fqAsInt(rawTab['tab_type'], 0);
      const title: string = fqStr(rawTab, 'title');
      const matchesType: boolean = type === tabType
        || (type === 0 && requestedTitle.length > 0 && title === requestedTitle);
      if (!matchesType) {
        continue;
      }
    }
    const title: string = requestedTitle.length > 0 ? requestedTitle : fqStr(rawTab, 'title');
    const rawItems: Object[] | null = fqAsArray(rawTab['data']);
    const items: FqMediaItem[] = [];
    if (rawItems !== null) {
      for (const rawItemValue of rawItems) {
        const rawItem: Record<string, Object> | null = fqAsRecord(rawItemValue);
        if (rawItem === null) {
          continue;
        }
        const videoData: Object[] | null = fqAsArray(rawItem['video_data']);
        if (videoData !== null && videoData.length > 0) {
          for (const childValue of videoData) {
            const child: Record<string, Object> | null = fqAsRecord(childValue);
            if (child === null) {
              continue;
            }
            const merged: Record<string, Object> = fqEmptyRecord();
            fqShallowMergeInto(merged, rawItem);
            fqShallowMergeInto(merged, child);
            const media: FqMediaItem = fqItemFromRaw(merged, '');
            if (media.id.length > 0) {
              items.push(media);
            }
          }
        } else if (fqAsArray(rawItem['book_data']) !== null) {
          const before: number = items.length;
          for (const childValue of fqAsArray(rawItem['book_data']) ?? []) {
            const child: Record<string, Object> | null = fqAsRecord(childValue);
            if (child === null) {
              continue;
            }
            if (!fqIsSearchMediaNode(child)) {
              continue;
            }
            const merged: Record<string, Object> = fqEmptyRecord();
            fqShallowMergeInto(merged, rawItem);
            fqShallowMergeInto(merged, child);
            merged['book_data'] = child;
            const media: FqMediaItem = fqItemFromRaw(merged, '');
            if (media.id.length > 0) {
              items.push(media);
            }
          }
          if (items.length === before && fqIsSearchMediaNode(rawItem)) {
            const media: FqMediaItem = fqItemFromRaw(rawItem, '');
            if (media.id.length > 0) {
              items.push(media);
            }
          }
        } else if (fqIsSearchMediaNode(rawItem)) {
          const media: FqMediaItem = fqItemFromRaw(rawItem, '');
          if (media.id.length > 0) {
            items.push(media);
          }
        }
      }
    }
    const rawHasMore: Object | undefined = rawTab['has_more'];
    const hasMore: boolean = typeof rawHasMore === 'boolean' ? rawHasMore : true;
    const nextOffset: number = fqAsInt(rawTab['next_offset'], 0);
    parsed.push(new FqSearchTab(title, items, hasMore, nextOffset));
  }
  return fqSeparateManjuTabs(parsed);
}

function fqRequestedTitleOf(tabType: number): string {
  if (tabType === 1) {
    return '综合';
  }
  if (tabType === 3) {
    return '书籍';
  }
  if (tabType === 11) {
    return '短剧';
  }
  if (tabType === 8) {
    return '漫画';
  }
  if (tabType === 2) {
    return '听书';
  }
  return '';
}

// ---------------------------------------------------------------------------
// 热搜榜（官方 472 榜单，fqapp HotSearch.fromPayload）
// ---------------------------------------------------------------------------

/**
 * 解析热搜榜（/api/v1/search/hot）：data[].search_tag_data[] 两层嵌套，
 * 可含无 tag 的空 cell（跳过）；按 title 去重，最多 50 条。
 */
export function fqParseHotSearch(payload: Record<string, Object>): FqHotSearchEntry[] {
  const code: number = fqAsInt(payload['code'], 0);
  if (code !== 0 && code !== 200) {
    return [];
  }
  const cells: Object[] | null = fqAsArray(payload['data']);
  if (cells === null) {
    return [];
  }
  const out: FqHotSearchEntry[] = [];
  const seen: Set<string> = new Set<string>();
  for (const cellValue of cells) {
    const cell: Record<string, Object> | null = fqAsRecord(cellValue);
    if (cell === null) {
      continue;
    }
    const tags: Object[] | null = fqAsArray(cell['search_tag_data']);
    if (tags === null) {
      continue;
    }
    for (const tagValue of tags) {
      const tag: Record<string, Object> | null = fqAsRecord(tagValue);
      if (tag === null) {
        continue;
      }
      const title: string = fqStr(tag, 'tag_title').trim();
      if (title.length === 0 || seen.has(title)) {
        continue;
      }
      seen.add(title);
      out.push(new FqHotSearchEntry(title,
        fqHotSearchValueOf(fqStr(tag, 'tag_attached')),
        fqHotSearchBadgeOf(tag['display_tag'])));
    }
  }
  return out;
}

/** `183.8万热搜值` → `183.8万`；其余形态返回空串（编辑文案不进数值列）。 */
function fqHotSearchValueOf(attached: string): string {
  const suffix: string = '热搜值';
  if (!attached.endsWith(suffix)) {
    return '';
  }
  return attached.substring(0, attached.length - suffix.length).trim();
}

/** display_tag 首个非空 text；无则空串。 */
function fqHotSearchBadgeOf(displayTag: Object | undefined): string {
  const list: Object[] | null = fqAsArray(displayTag);
  if (list === null) {
    return '';
  }
  for (const entryValue of list) {
    const entry: Record<string, Object> | null = fqAsRecord(entryValue);
    if (entry === null) {
      continue;
    }
    const text: string = fqStr(entry, 'text').trim();
    if (text.length > 0) {
      return text;
    }
  }
  return '';
}

// ---------------------------------------------------------------------------
// 书籍详情 BookDetail.fromPayload
// ---------------------------------------------------------------------------

function fqResolveDetailData(payload: Record<string, Object>): Record<string, Object> | null {
  let data: Object | undefined = payload['data'] !== undefined ? payload['data'] : payload;
  const inner: Record<string, Object> | null = fqAsRecord(data);
  if (inner !== null && fqAsRecord(inner['data']) !== null) {
    data = inner['data'];
  }
  return fqAsRecord(data);
}

function fqAuthorOf(data: Record<string, Object>): string {
  const authorInfo: Record<string, Object> | null = fqAsRecord(data['author_info']);
  if (authorInfo !== null) {
    const name: string = fqStr(authorInfo, 'author_name') || fqStr(authorInfo, 'name')
      || fqStr(authorInfo, 'user_name');
    if (name.length > 0) {
      return name;
    }
  }
  return fqStr(data, 'author');
}

/** 作者头衔徽标：user_title_infos[].title_text 优先，回退 author_role。 */
function fqAuthorTitleOf(data: Record<string, Object>): string {
  const authorInfo: Record<string, Object> | null = fqAsRecord(data['author_info']);
  if (authorInfo === null) {
    return '';
  }
  const titles: Object[] | null = fqAsArray(authorInfo['user_title_infos']);
  if (titles !== null) {
    for (const entry of titles) {
      const rec: Record<string, Object> | null = fqAsRecord(entry);
      if (rec === null) {
        continue;
      }
      const text: string = fqStr(rec, 'title_text');
      if (text.length > 0) {
        return text;
      }
    }
  }
  return fqStr(authorInfo, 'author_role');
}

/** 在读人数展示文案：formatCounter(read_count) 优先，回退 sub_info。 */
function fqReadLabelOf(data: Record<string, Object>, subInfo: string): string {
  const formatted: string = fqFormatCounter(fqStr(data, 'read_count'));
  if (formatted.length > 0) {
    return formatted;
  }
  return subInfo;
}

export function fqParseBookDetail(payload: Record<string, Object>): FqBookDetail {
  const data: Record<string, Object> | null = fqResolveDetailData(payload);
  if (data === null) {
    return new FqBookDetail('', '', '', '', '', '', -1, 0, 0, '', '', [], false, '', '', '', '');
  }
  let category: string = fqStr(data, 'category');
  const tags: string[] = [];
  const rawTags: Object | undefined = data['tags'];
  if (typeof rawTags === 'string' && rawTags.trim().length > 0) {
    const parts: string[] = rawTags.split(/[,,]/);
    for (const part of parts) {
      if (part.trim().length > 0) {
        tags.push(part.trim());
      }
    }
  } else {
    const rawTagArr: Object[] | null = fqAsArray(rawTags);
    if (rawTagArr !== null) {
      for (const tagValue of rawTagArr) {
        if (typeof tagValue === 'string' && tagValue.trim().length > 0) {
          tags.push(tagValue.trim());
        }
      }
    }
  }
  if (category.length === 0 && tags.length > 0) {
    category = tags[0];
  }
  let cover: string = fqStr(data, 'detail_page_thumb_url');
  if (cover.length === 0) {
    cover = fqStr(data, 'thumb_url');
  }
  const serialCount: number = fqAsInt(data['serial_count'], fqAsInt(data['content_chapter_number'], 0));
  const subInfo: string = fqStr(data, 'sub_info');
  const authorInfo: Record<string, Object> | null = fqAsRecord(data['author_info']);
  let authorAvatar: string = '';
  let authorId: string = '';
  if (authorInfo !== null) {
    authorAvatar = fqStr(authorInfo, 'user_avatar') || fqStr(authorInfo, 'avatar');
    authorId = fqStr(authorInfo, 'user_id');
  }
  if (authorId.length === 0) {
    // 顶层 author_id 是唯一兜底，但带命名空间：2_ 小说作者可在
    // /reading/user/basic_info/get/v 解析，1_ 漫画/漫剧作者报 CALL_SERVICE_FAIL，
    // 裸数字部分会解析成占位非作者用户 — 两者都是死胡同，1_ 直接置空。
    const fallbackId: string = fqStr(data, 'author_id');
    authorId = fallbackId.startsWith('1_') ? '' : fallbackId;
  }
  return new FqBookDetail(
    fqStr(data, 'book_id'),
    fqStr(data, 'book_name'),
    fqAuthorOf(data),
    fqStr(data, 'abstract'),
    cover,
    category,
    fqAsInt(data['creation_status'], -1),
    fqAsInt(data['word_number'], 0),
    serialCount,
    subInfo,
    fqStr(data, 'score'),
    tags,
    fqStr(data, 'authorize_type') === '1',
    fqAuthorTitleOf(data),
    authorAvatar,
    fqReadLabelOf(data, subInfo),
    authorId,
  );
}

/** 解析 JSON 文本为 FqBookDetail；失败返回空详情。 */
export function fqParseBookDetailText(text: string): FqBookDetail {
  const payload: Record<string, Object> | null = fqParseObject(text);
  if (payload === null) {
    return new FqBookDetail('', '', '', '', '', '', -1, 0, 0, '', '', [], false, '', '', '', '');
  }
  return fqParseBookDetail(payload);
}

// ---------------------------------------------------------------------------
// 作者主页（fqapp lib/models/author_profile.dart AuthorProfile.fromPayload）
// ---------------------------------------------------------------------------

/** category 逗号列表取首项（对齐 fqapp AuthorWork._firstTag）。 */
function fqFirstTagOf(raw: string): string {
  if (raw.length === 0) {
    return '';
  }
  return raw.split(/[,,]/)[0].trim();
}

/**
 * 解析作者主页（/api/v1/authors/{id}，上游 /reading/user/basic_info/get/v）。
 * 作品来自 data.author_book_info（不走 /bookshelf，对齐 fqapp 结论）；
 * 业务错误码或缺失 data 返回空 profile，由页面转成重试态。
 */
export function fqParseAuthorProfile(payload: Record<string, Object>): FqAuthorProfile {
  const code: number = fqAsInt(payload['code'], 0);
  if (code !== 0 && code !== 200) {
    return new FqAuthorProfile('', '', '', '', '', 0, 0, []);
  }
  const data: Record<string, Object> | null = fqAsRecord(payload['data']);
  if (data === null) {
    return new FqAuthorProfile('', '', '', '', '', 0, 0, []);
  }
  const works: FqAuthorWork[] = [];
  const rawWorks: Object[] | null = fqAsArray(data['author_book_info']);
  if (rawWorks !== null) {
    for (const entry of rawWorks) {
      const rec: Record<string, Object> | null = fqAsRecord(entry);
      if (rec === null) {
        continue;
      }
      const id: string = fqStr(rec, 'book_id');
      const title: string = fqStr(rec, 'book_name');
      if (id.length === 0 && title.length === 0) {
        continue;
      }
      works.push(new FqAuthorWork(
        id,
        title,
        fqStr(rec, 'thumb_url'),
        fqStr(rec, 'abstract'),
        fqFirstTagOf(fqStr(rec, 'category')),
        fqAsInt(rec['creation_status'], -1),
        fqAsInt(rec['word_number'], 0),
        fqStr(rec, 'read_count'),
      ));
    }
  }
  return new FqAuthorProfile(
    fqStr(data, 'user_id'),
    fqStr(data, 'user_name'),
    fqStr(data, 'user_avatar'),
    fqStr(data, 'description') || fqStr(data, 'author_desc'),
    fqAuthorTitleOf(data),
    fqAsInt(data['fans_num'], 0),
    fqAsInt(data['author_book_num'], 0),
    works,
  );
}

// ---------------------------------------------------------------------------
// 目录章节 + 章节试读（media_item.dart parseDirectory / chapter_summary.dart）
// ---------------------------------------------------------------------------

function fqDirectoryInner(payload: Record<string, Object>): Object | undefined {
  let data: Object | undefined = payload['data'] !== undefined ? payload['data'] : payload;
  const inner: Record<string, Object> | null = fqAsRecord(data);
  if (inner !== null && (fqAsRecord(inner['data']) !== null || fqAsArray(inner['data']) !== null)) {
    data = inner['data'];
  }
  return data;
}

function fqEntryIdOf(rec: Record<string, Object>): string {
  const id: string = fqStr(rec, 'itemId') || fqStr(rec, 'item_id')
    || fqStr(rec, 'chapter_id') || fqStr(rec, 'video_id')
    || fqStr(rec, 'vid') || fqStr(rec, 'episode_id') || fqStr(rec, 'id');
  if (id.length > 0 && id !== '0') {
    return id;
  }
  return '';
}

function fqChapterListOf(volume: Object): Object[] | null {
  if (fqAsArray(volume) !== null) {
    return fqAsArray(volume);
  }
  const rec: Record<string, Object> | null = fqAsRecord(volume);
  if (rec === null) {
    return null;
  }
  const list: Object[] | null = fqAsArray(rec['chapterList']) ?? fqAsArray(rec['chapter_list']);
  return list;
}

/** 目录载荷 -> 章节平铺列表（chapterListWithVolume 多卷拼接；version 优先条目自带，
 *  缺失从同层 item_data_list 兜底——段评接口必传 item_version）。 */
export function fqParseDirectory(payload: Record<string, Object>): FqChapter[] {
  const inner: Object | undefined = fqDirectoryInner(payload);
  const innerRec: Record<string, Object> | null = fqAsRecord(inner);
  if (innerRec === null) {
    return [];
  }
  const versions: Map<string, string> = fqDirectoryVersions(payload);
  const chapters: FqChapter[] = [];
  const volumes: Object[] | null = fqAsArray(innerRec['chapterListWithVolume']);
  if (volumes !== null) {
    for (const volume of volumes) {
      const entries: Object[] | null = fqChapterListOf(volume);
      if (entries === null) {
        continue;
      }
      for (const entry of entries) {
        const rec: Record<string, Object> | null = fqAsRecord(entry);
        if (rec === null) {
          continue;
        }
        const itemId: string = fqEntryIdOf(rec);
        if (itemId.length === 0) {
          continue;
        }
        let version: string = fqStr(rec, 'version');
        if (version.length === 0) {
          const fallback: string | undefined = versions.get(itemId);
          version = fallback !== undefined ? fallback : '';
        }
        chapters.push(new FqChapter(itemId, fqStr(rec, 'title') || fqStr(rec, 'chapter_title'), version));
      }
    }
  }
  return chapters;
}

/** 目录 item_data_list 深搜 itemId -> version（桥接 chapterList 条目缺 version 时兜底）。 */
function fqDirectoryVersions(root: Object | undefined, depth: number = 0): Map<string, string> {
  const versions: Map<string, string> = new Map();
  const rec: Record<string, Object> | null = fqAsRecord(root);
  if (rec === null || depth > 6) {
    return versions;
  }
  const list: Object[] | null = fqAsArray(rec['item_data_list']);
  if (list !== null) {
    for (const entry of list) {
      const itemRec: Record<string, Object> | null = fqAsRecord(entry);
      if (itemRec === null) {
        continue;
      }
      const id: string = fqFirstString(itemRec, ['item_id', 'itemId', 'id']);
      const version: string = fqStr(itemRec, 'version');
      if (id.length > 0 && version.length > 0) {
        versions.set(id, version);
      }
    }
  }
  if (versions.size > 0) {
    return versions;
  }
  for (const key of fqKeys(rec)) {
    const found: Map<string, string> = fqDirectoryVersions(rec[key], depth + 1);
    if (found.size > 0) {
      return found;
    }
  }
  return versions;
}

/** 章段评计数（/api/v1/chapters/{itemId}/reviews：data.data 以上游段 id（<p idx>）为键的 map，
 *  每项 count；paraIdx[i] 为第 i 个展示段对应的上游段 id，-1 表示无标记恒 0；
 *  业务码非 0/200（103001 参数非法 / 1301008 无数据）按无段评处理）。 */
export function fqParseChapterIdeaCounts(payload: Record<string, Object>, paraIdx: number[]): number[] {
  const counts: number[] = [];
  for (let index: number = 0; index < paraIdx.length; index++) {
    counts.push(0);
  }
  const code: number = fqAsInt(payload['code'], 0);
  if (code !== 0 && code !== 200) {
    return counts;
  }
  const dataRec: Record<string, Object> | null = fqAsRecord(payload['data']);
  if (dataRec === null) {
    return counts;
  }
  const buckets: Record<string, Object> | null = fqAsRecord(dataRec['data']);
  if (buckets === null) {
    return counts;
  }
  const bucketCounts: Map<number, number> = new Map();
  for (const key of fqKeys(buckets)) {
    const bucketIdx: number = Number.parseInt(key, 10);
    if (Number.isNaN(bucketIdx) || bucketIdx < 0) {
      continue;
    }
    const bucket: Record<string, Object> | null = fqAsRecord(buckets[key]);
    if (bucket === null) {
      continue;
    }
    bucketCounts.set(bucketIdx, fqAsInt(bucket['count'], 0));
  }
  for (let index: number = 0; index < paraIdx.length; index++) {
    const idx: number = paraIdx[index];
    if (idx < 0) {
      continue;
    }
    const bucketCount: number | undefined = bucketCounts.get(idx);
    if (bucketCount !== undefined) {
      counts[index] = bucketCount;
    }
  }
  return counts;
}

/**
 * 章末章评聚合（/api/v1/chapters/{itemId}/reviews：data.data 最大段键桶即章评，
 * 官方端从该桶进章末章评；业务码非 0/200（103001 参数非法 / 1301008 无数据）按无章评）。
 */
export function fqParseChapterIdeaMeta(payload: Record<string, Object>): FqChapterIdeaMeta {
  const code: number = fqAsInt(payload['code'], 0);
  if (code !== 0 && code !== 200) {
    return new FqChapterIdeaMeta(-1, 0);
  }
  const dataRec: Record<string, Object> | null = fqAsRecord(payload['data']);
  const buckets: Record<string, Object> | null =
    dataRec !== null ? fqAsRecord(dataRec['data']) : null;
  if (buckets !== null) {
    let endParaIndex: number = -1;
    let endCount: number = 0;
    for (const key of fqKeys(buckets)) {
      const paraIndex: number = Number.parseInt(key, 10);
      if (Number.isNaN(paraIndex) || paraIndex < 0 || paraIndex <= endParaIndex) {
        continue;
      }
      const bucket: Record<string, Object> | null = fqAsRecord(buckets[key]);
      if (bucket === null) {
        continue;
      }
      endParaIndex = paraIndex;
      endCount = fqAsInt(bucket['count'], 0);
    }
    return new FqChapterIdeaMeta(endParaIndex, endCount);
  }
  return new FqChapterIdeaMeta(-1, 0);
}

/** 某段段评列表（/api/v1/books/{bookId}/reviews 段评配方：data.data_list[i].comment 嵌套，
 *  计数藏于 comment.stat；业务码非 0/200 返回空）。 */
export function fqParseParagraphComments(payload: Record<string, Object>): FqParagraphComment[] {
  const comments: FqParagraphComment[] = [];
  const code: number = fqAsInt(payload['code'], 0);
  if (code !== 0 && code !== 200) {
    return comments;
  }
  const dataRec: Record<string, Object> | null = fqAsRecord(payload['data']);
  if (dataRec === null) {
    return comments;
  }
  const list: Object[] | null = fqAsArray(dataRec['data_list']);
  if (list === null) {
    return comments;
  }
  for (const entry of list) {
    const entryRec: Record<string, Object> | null = fqAsRecord(entry);
    if (entryRec === null) {
      continue;
    }
    const commentRec: Record<string, Object> | null = fqAsRecord(entryRec['comment']);
    if (commentRec === null) {
      continue;
    }
    const common: Record<string, Object> | null = fqAsRecord(commentRec['common']);
    const content: Record<string, Object> | null = common !== null ? fqAsRecord(common['content']) : null;
    const text: string = content !== null ? fqStr(content, 'text') : '';
    const imageList: Record<string, Object> | null =
      content !== null ? fqAsRecord(content['image_data_list']) : null;
    const imageUrls: string[] = imageList !== null
      ? fqCommentImageUrls(imageList['image_data']) : [];
    if (text.trim().length === 0 && imageUrls.length === 0) {
      continue;
    }
    const userInfo: Record<string, Object> | null = common !== null ? fqAsRecord(common['user_info']) : null;
    const baseInfo: Record<string, Object> | null = userInfo !== null ? fqAsRecord(userInfo['base_info']) : null;
    const tag: Record<string, Object> | null = userInfo !== null ? fqAsRecord(userInfo['user_tag']) : null;
    const stat: Record<string, Object> | null = fqAsRecord(commentRec['stat']);
    const expand: Record<string, Object> | null = fqAsRecord(commentRec['expand']);
    const comment: FqParagraphComment = new FqParagraphComment();
    comment.id = fqStr(commentRec, 'comment_id');
    comment.text = text;
    comment.imageUrls = imageUrls;
    comment.diggCount = stat !== null ? fqAsInt(stat['digg_count'], 0) : 0;
    comment.replyCount = stat !== null ? fqAsInt(stat['reply_count'], 0) : 0;
    comment.createdAtMs = common !== null ? fqCommentTimestampMs(common['create_timestamp']) : 0;
    comment.userName = baseInfo !== null ? fqStr(baseInfo, 'user_name') : '';
    comment.userAvatar = baseInfo !== null ? fqStr(baseInfo, 'user_avatar') : '';
    comment.isAuthor = fqIsCreatorComment(tag !== null && tag['is_author'] === true,
      userInfo !== null ? userInfo['user_id'] : undefined,
      expand !== null ? expand['creator_id'] : undefined);
    comments.push(comment);
  }
  return comments;
}

/**
 * 段评一页（段评配方 + 页级 common_list_info.total/has_more/cursor，
 * 与章评分页同构：cursor 为数字串或 {"offset":N}）。
 */
export function fqParseParagraphCommentPage(payload: Record<string, Object>): FqParagraphCommentPage {
  const comments: FqParagraphComment[] = fqParseParagraphComments(payload);
  const code: number = fqAsInt(payload['code'], 0);
  if (code !== 0 && code !== 200) {
    return new FqParagraphCommentPage(comments, 0, false, 0);
  }
  const dataRec: Record<string, Object> | null = fqAsRecord(payload['data']);
  if (dataRec === null) {
    return new FqParagraphCommentPage(comments, 0, false, 0);
  }
  const info: Record<string, Object> = fqAsRecord(dataRec['common_list_info']) ?? fqEmptyRecord();
  return new FqParagraphCommentPage(
    comments,
    fqAsInt(info['total'], 0),
    info['has_more'] === true,
    fqCursorOffset(fqStr(info, 'cursor')),
  );
}

/**
 * 评论回复一页（/api/v1/comments/{commentId}/replies 与 /api/v1/series/{sid}/comments/{cid}/replies：
 * data.reply_list[] 条目主体藏于 Common（大写 C）或 common——对齐 fqapp CommentReply.fromRaw；
 * 页级 total/has_more/cursor 在 common_list_info ?? comment_list_info（剧评回复 cursor 分页续拉）；
 * 业务码非 0/200 返回空页）。
 */
export function fqParseCommentReplies(payload: Record<string, Object>): FqCommentReplyPage {
  const replies: FqCommentReply[] = [];
  const code: number = fqAsInt(payload['code'], 0);
  if (code !== 0 && code !== 200) {
    return new FqCommentReplyPage(replies, 0, false);
  }
  const outer: Record<string, Object> | null = fqAsRecord(payload['data']);
  if (outer === null) {
    return new FqCommentReplyPage(replies, 0, false);
  }
  // 上游信封可单层（data）或双层（data.data）
  const dataRec: Record<string, Object> = fqAsRecord(outer['data']) ?? outer;
  const list: Object[] | null = fqAsArray(dataRec['reply_list']) ?? fqAsArray(dataRec['data_list']);
  if (list !== null) {
    for (const entry of list) {
      const entryRec: Record<string, Object> | null = fqAsRecord(entry);
      if (entryRec === null) {
        continue;
      }
      // reply 条目可被 {"reply": {...}} 包裹（剧评/楼中楼形状）
      const rec: Record<string, Object> = fqAsRecord(entryRec['reply']) ?? entryRec;
      const body: Record<string, Object> = fqAsRecord(rec['Common']) ?? fqAsRecord(rec['common'])
        ?? fqEmptyRecord();
      const content: Record<string, Object> = fqAsRecord(body['content']) ?? fqEmptyRecord();
      const text: string = fqStr(content, 'text');
      const imageList: Record<string, Object> | null = fqAsRecord(content['image_data_list']);
      const imageUrls: string[] = imageList !== null
        ? fqCommentImageUrls(imageList['image_data']) : [];
      if (text.length === 0 && imageUrls.length === 0) {
        continue;
      }
      const userInfo: Record<string, Object> = fqAsRecord(body['user_info']) ?? fqEmptyRecord();
      const baseInfo: Record<string, Object> = fqAsRecord(userInfo['base_info']) ?? fqEmptyRecord();
      const stat: Record<string, Object> = fqAsRecord(rec['stat']) ?? fqEmptyRecord();
      replies.push(new FqCommentReply(
        fqStr(rec, 'reply_id'),
        text,
        imageUrls,
        fqAsInt(stat['digg_count'], 0),
        fqCommentTimestampMs(body['create_timestamp']),
        fqStr(baseInfo, 'user_name'),
        fqStr(baseInfo, 'user_avatar'),
      ));
    }
  }
  const info: Record<string, Object> = fqAsRecord(dataRec['common_list_info'])
    ?? fqAsRecord(dataRec['comment_list_info']) ?? fqEmptyRecord();
  const hasMoreRaw: Object | undefined = info['has_more'];
  return new FqCommentReplyPage(
    replies,
    fqAsInt(info['total'], 0),
    hasMoreRaw === true || hasMoreRaw === 1,
    fqStr(info, 'cursor'),
  );
}

/**
 * 章评一页（/api/v1/books/{bookId}/reviews 段评配方 + 章末聚合段键 para_index，
 * 对齐 fqapp parseParagraphComments → BookCommentPage 归一）：
 * data.data_list[i].comment 嵌套（common.content / comment.stat）、
 * 页级 common_list_info.total/has_more/cursor（数字串或 {"offset":N}）。
 */
export function fqParseChapterCommentPage(payload: Record<string, Object>): FqBookCommentPage {
  const code: number = fqAsInt(payload['code'], 0);
  if (code !== 0 && code !== 200) {
    return new FqBookCommentPage([], 0, 0, '', false, 0);
  }
  const dataRec: Record<string, Object> | null = fqAsRecord(payload['data']);
  if (dataRec === null) {
    return new FqBookCommentPage([], 0, 0, '', false, 0);
  }
  const comments: FqBookComment[] = [];
  const rawList: Object[] | null = fqAsArray(dataRec['data_list']);
  if (rawList !== null) {
    for (const entry of rawList) {
      const entryRec: Record<string, Object> | null = fqAsRecord(entry);
      if (entryRec === null) {
        continue;
      }
      const commentRec: Record<string, Object> = fqAsRecord(entryRec['comment']) ?? fqEmptyRecord();
      const common: Record<string, Object> = fqAsRecord(commentRec['common']) ?? fqEmptyRecord();
      const content: Record<string, Object> = fqAsRecord(common['content']) ?? fqEmptyRecord();
      const text: string = fqStr(content, 'text');
      const imageList: Record<string, Object> | null = fqAsRecord(content['image_data_list']);
      const imageUrls: string[] = imageList !== null
        ? fqCommentImageUrls(imageList['image_data']) : [];
      if (text.length === 0 && imageUrls.length === 0) {
        continue;
      }
      const userInfo: Record<string, Object> = fqAsRecord(common['user_info']) ?? fqEmptyRecord();
      const baseInfo: Record<string, Object> = fqAsRecord(userInfo['base_info']) ?? fqEmptyRecord();
      const userTag: Record<string, Object> = fqAsRecord(userInfo['user_tag']) ?? fqEmptyRecord();
      const expand: Record<string, Object> = fqAsRecord(commentRec['expand']) ?? fqEmptyRecord();
      const stat: Record<string, Object> = fqAsRecord(commentRec['stat']) ?? fqEmptyRecord();
      comments.push(new FqBookComment(
        fqStr(commentRec, 'comment_id'),
        text,
        imageUrls,
        0,
        fqAsInt(stat['digg_count'], 0),
        fqAsInt(stat['reply_count'], 0),
        fqAsInt(stat['read_duration'], 0),
        fqCommentTimestampMs(common['create_timestamp']),
        fqStr(baseInfo, 'user_name'),
        fqStr(baseInfo, 'user_avatar'),
        fqIsCreatorComment(userTag['is_author'] === true, userInfo['user_id'], expand['creator_id']),
      ));
    }
  }
  const info: Record<string, Object> = fqAsRecord(dataRec['common_list_info']) ?? fqEmptyRecord();
  return new FqBookCommentPage(
    comments,
    fqAsInt(info['total'], 0),
    0,
    '',
    info['has_more'] === true,
    fqCursorOffset(fqStr(info, 'cursor')),
  );
}

/** 评论列表 cursor 偏移：数字串或 {"offset":N} JSON 串，非法返回 0。 */
function fqCursorOffset(cursor: string): number {
  const trimmed: string = cursor.trim();
  if (trimmed.length === 0) {
    return 0;
  }
  const direct: number = Number.parseInt(trimmed, 10);
  if (!Number.isNaN(direct)) {
    return direct;
  }
  const match: RegExpMatchArray | null = trimmed.match(new RegExp('"offset"\\s*:\\s*(\\d+)'));
  if (match !== null) {
    const value: number = Number.parseInt(match[1], 10);
    return Number.isNaN(value) ? 0 : value;
  }
  return 0;
}

const FQ_PREVIEW_MARKER_RE: RegExp = new RegExp('\\{!--[\\s\\S]*?--\\}|<!--[\\s\\S]*?-->|\\{!--[\\s\\S]*$|<!--[\\s\\S]*$', 'g');
const FQ_PREVIEW_TAG_RE: RegExp = new RegExp('</?[a-zA-Z][^>]*>', 'g');
const FQ_PREVIEW_SPACE_RE: RegExp = new RegExp('\\s+', 'g');
const FQ_DEC_ENTITY_RE: RegExp = /&#(\d+);/g;
const FQ_HEX_ENTITY_RE: RegExp = /&#x([0-9a-fA-F]+);/g;

/** 数字实体解码（&#34;、&#x22; 等十/十六进制形式）：命名实体解码链的补充。
 *  须在 &amp; 解码之后调用——上游双重转义（&amp;#34;）解码一轮后残留 &#34;。 */
function fqDecodeNumericEntities(text: string): string {
  let out: string = text.replace(FQ_DEC_ENTITY_RE, (match: string, code: string): string => {
    const cp: number = Number.parseInt(code, 10);
    if (cp > 0 && cp <= 0x10FFFF) {
      return String.fromCodePoint(cp);
    }
    return match;
  });
  out = out.replace(FQ_HEX_ENTITY_RE, (match: string, code: string): string => {
    const cp: number = Number.parseInt(code, 16);
    if (cp > 0 && cp <= 0x10FFFF) {
      return String.fromCodePoint(cp);
    }
    return match;
  });
  return out;
}

/** 试读正文清洗：剥掉音频标记/HTML 注释/标签与实体，压缩空白。 */
function fqCleanPreview(raw: string): string {
  let text: string = raw.replace(FQ_PREVIEW_MARKER_RE, ' ');
  text = text.replace(FQ_PREVIEW_TAG_RE, ' ');
  text = text.replace('&nbsp;', ' ').replace('&lt;', '<').replace('&gt;', '>')
    .replace('&quot;', '"').replace('&#39;', '\'').replace('&apos;', '\'')
    .replace('&amp;', '&');
  text = fqDecodeNumericEntities(text);
  return text.replace(FQ_PREVIEW_SPACE_RE, ' ').trim();
}

/** 试读载荷 -> itemId -> 正文开头（data.summary_item_data）。 */
export function fqParseChapterSummaries(payload: Record<string, Object>): Map<string, string> {
  const out: Map<string, string> = new Map();
  const data: Record<string, Object> | null = fqAsRecord(payload['data']);
  if (data === null) {
    return out;
  }
  const entries: Object[] | null = fqAsArray(data['summary_item_data']);
  if (entries === null) {
    return out;
  }
  for (const entry of entries) {
    const rec: Record<string, Object> | null = fqAsRecord(entry);
    if (rec === null) {
      continue;
    }
    const itemId: string = fqStr(rec, 'item_id') || fqStr(rec, 'itemId');
    const summary: string = fqCleanPreview(fqStr(rec, 'summary'));
    if (itemId.length === 0 || summary.length === 0) {
      continue;
    }
    out.set(itemId, summary);
  }
  return out;
}

// ---------------------------------------------------------------------------
// 排行榜目录：novel homepage(tab_type=2) 载荷深搜 rank_with_category_data
// ---------------------------------------------------------------------------

function fqFindRankNode(value: Object | undefined, depth: number): Record<string, Object> | null {
  if (depth > 12 || value === null || value === undefined) {
    return null;
  }
  const arr: Object[] | null = fqAsArray(value);
  if (arr !== null) {
    for (const child of arr) {
      const found: Record<string, Object> | null = fqFindRankNode(child, depth + 1);
      if (found !== null) {
        return found;
      }
    }
    return null;
  }
  const rec: Record<string, Object> | null = fqAsRecord(value);
  if (rec === null) {
    return null;
  }
  if (fqAsRecord(rec['rank_with_category_data']) !== null) {
    return rec;
  }
  for (const key of fqKeys(rec)) {
    const found: Record<string, Object> | null = fqFindRankNode(rec[key], depth + 1);
    if (found !== null) {
      return found;
    }
  }
  return null;
}

export function fqParseRankCatalog(payload: Record<string, Object>): FqRankCatalog {
  const node: Record<string, Object> | null = fqFindRankNode(payload, 0);
  if (node === null) {
    return fqEmptyRankCatalog();
  }
  const rankData: Record<string, Object> = fqAsRecord(node['rank_with_category_data']) ?? fqEmptyRecord();

  const tabs: FqRankTab[] = [];
  const rawTabs: Object[] | null = fqAsArray(rankData['rank_algo_list']);
  if (rawTabs !== null) {
    for (const rawTabValue of rawTabs) {
      const rawTab: Record<string, Object> | null = fqAsRecord(rawTabValue);
      if (rawTab === null) {
        continue;
      }
      const name: string = fqStr(rawTab, 'rank_name');
      const algo: number = fqAsInt(rawTab['rank_algo'], -1);
      if (name.length === 0 || algo < 0) {
        continue;
      }
      tabs.push(new FqRankTab(name, algo));
    }
  }

  const categories: FqRankCategory[] = [];
  const rawCategories: Object[] | null = fqAsArray(rankData['sub_info_list']);
  if (rawCategories !== null) {
    for (const rawCategoryValue of rawCategories) {
      const rawCategory: Record<string, Object> | null = fqAsRecord(rawCategoryValue);
      if (rawCategory === null) {
        continue;
      }
      const name: string = fqStr(rawCategory, 'info_name');
      const id: number = fqAsInt(rawCategory['info_id'], -1);
      if (name.length === 0 || id < 0) {
        continue;
      }
      categories.push(new FqRankCategory(name, id));
    }
  }

  const rankId: string = fqFirstString(node, ['cell_id_str', 'cell_id']);
  return new FqRankCatalog(rankId, tabs, categories);
}

// ---------------------------------------------------------------------------
// 排行榜单页：data.cell_view.cell_data（book_data / video 双路径）
// ---------------------------------------------------------------------------

function fqRankCategoryText(raw: string): string {
  const comma: number = raw.indexOf(',');
  const commaCn: number = raw.indexOf('，');
  let cut: number = -1;
  if (comma >= 0 && commaCn >= 0) {
    cut = Math.min(comma, commaCn);
  } else if (comma >= 0) {
    cut = comma;
  } else if (commaCn >= 0) {
    cut = commaCn;
  }
  if (cut > 0) {
    return raw.substring(0, cut).trim();
  }
  return raw.trim();
}

function fqRankEntryFromBook(bd: Record<string, Object>): FqRankEntry | null {
  const id: string = fqFirstString(bd, ['book_id', 'item_id', 'id']);
  const title: string = fqFirstString(bd, ['book_name', 'title', 'name']);
  if (id.length === 0 && title.length === 0) {
    return null;
  }
  return new FqRankEntry(
    0,
    id,
    title,
    fqFirstString(bd, ['thumb_url', 'cover', 'cover_url', 'poster']),
    fqFirstString(bd, ['author', 'author_name']),
    fqFirstString(bd, ['abstract', 'intro']),
    fqRankCategoryText(fqFirstString(bd, ['category'])),
    fqAsInt(bd['creation_status'], -1),
    fqAsInt(bd['word_number'], 0),
    fqAsInt(bd['read_count'], 0),
    fqValidScore(bd['score']),
    'book',
    '',
  );
}

function fqLooksLikeVideoCell(cell: Record<string, Object>): boolean {
  if (fqAsArray(cell['video_data']) !== null || fqAsRecord(cell['video_data']) !== null) {
    return true;
  }
  return fqFirstString(cell, ['series_id_str', 'pseries_id', 'video_id']).length > 0;
}

function fqRankVideoEntry(cell: Record<string, Object>, forcedKind: string): FqRankEntry | null {
  // 剧集榜（短剧/漫剧）单元格把条目包在 video_data 里：身份字段在子条目上，
  // 父 cell + 首个子条目浅合并后解析；forcedKind 强制区分漫剧/短剧（卡片无文字标记）。
  const child: Record<string, Object> | null = fqMapFrom(cell['video_data']);
  let source: Record<string, Object> = cell;
  if (child !== null) {
    const merged: Record<string, Object> = {};
    fqShallowMergeInto(merged, cell);
    fqShallowMergeInto(merged, child);
    source = merged;
  }
  const item: FqMediaItem = fqItemFromRaw(source, forcedKind);
  if (item.kind !== 'video' && item.kind !== 'manju') {
    return null;
  }
  if (item.seriesId.length === 0) {
    return null;
  }
  return new FqRankEntry(
    0,
    item.id,
    item.title,
    item.cover,
    item.author,
    item.intro,
    item.badge,
    -1,
    0,
    item.followerCount,
    item.score,
    item.kind,
    item.seriesId,
  );
}

function fqCollectRankCell(
  cell: Record<string, Object>,
  entries: FqRankEntry[],
  seen: Set<string>,
  startAt: number,
  forcedKind: string,
): void {
  let entry: FqRankEntry | null = null;

  const bdArray: Object[] | null = fqAsArray(cell['book_data']);
  if (entry === null && bdArray !== null && bdArray.length > 0) {
    const first: Record<string, Object> | null = fqAsRecord(bdArray[0]);
    if (first !== null) {
      entry = fqRankEntryFromBook(first);
    }
  }
  if (entry === null && bdArray === null) {
    const bdRec: Record<string, Object> | null = fqAsRecord(cell['book_data']);
    if (bdRec !== null) {
      entry = fqRankEntryFromBook(bdRec);
    }
  }
  if (entry === null && fqStr(cell, 'book_name').length > 0) {
    entry = fqRankEntryFromBook(cell);
  }
  if (entry === null && fqLooksLikeVideoCell(cell)) {
    entry = fqRankVideoEntry(cell, forcedKind);
  }
  if (entry === null) {
    return;
  }

  const key: string = entry.id.length > 0 ? entry.id : `t:${entry.title}`;
  if (seen.has(key)) {
    return;
  }
  seen.add(key);
  entries.push(new FqRankEntry(
    startAt + entries.length,
    entry.id,
    entry.title,
    entry.cover,
    entry.author,
    entry.abstractText,
    entry.category,
    entry.creationStatus,
    entry.wordNumber,
    entry.readCount,
    entry.score,
    entry.kind,
    entry.seriesId,
  ));
}

/**
 * 解析 /api/v1/rank/{rankId} 载荷为榜单一页。
 * @param startAt 第一名的名次（首页 1，翻页 = 已有条数 + 1）。
 * @param forcedKind 剧集榜条目强制类型（'video'/'manju'）；空 = 自动推断。
 */
export function fqParseRankBoard(payload: Record<string, Object>, startAt: number,
  forcedKind: string): FqRankBoard {
  const codeRaw: Object | undefined = payload['code'];
  if (codeRaw !== undefined && codeRaw !== null) {
    const code: number = fqAsInt(codeRaw, -1);
    if (code !== 0 && code !== 200) {
      return new FqRankBoard([], false);
    }
  }

  const data: Record<string, Object> | null = fqAsRecord(payload['data']);
  const cellView: Record<string, Object> | null = data !== null ? fqAsRecord(data['cell_view']) : null;
  const cells: Object[] | null = cellView !== null ? fqAsArray(cellView['cell_data']) : null;

  const entries: FqRankEntry[] = [];
  const seen: Set<string> = new Set<string>();
  if (cells !== null) {
    for (const cellValue of cells) {
      const cell: Record<string, Object> | null = fqAsRecord(cellValue);
      if (cell === null) {
        continue;
      }
      const nested: Object[] | null = fqAsArray(cell['cell_data']);
      if (nested !== null) {
        for (const nestedValue of nested) {
          const nestedCell: Record<string, Object> | null = fqAsRecord(nestedValue);
          if (nestedCell !== null) {
            fqCollectRankCell(nestedCell, entries, seen, startAt, forcedKind);
          }
        }
      }
      fqCollectRankCell(cell, entries, seen, startAt, forcedKind);
    }
  }

  const hasMore: boolean = data !== null && data['has_more'] === true;
  return new FqRankBoard(entries, hasMore);
}

// ---------------------------------------------------------------------------
// 书评：BookCommentPage.fromPayload（fqapp lib/models/book_comment.dart）
// ---------------------------------------------------------------------------

/** 解包 {code, data}（及嵌套 data.data）到书评页记录。 */
function fqResolveCommentData(payload: Record<string, Object>): Record<string, Object> | null {
  let data: Object | undefined = payload['data'] !== undefined ? payload['data'] : payload;
  const inner: Record<string, Object> | null = fqAsRecord(data);
  if (inner !== null && fqAsRecord(inner['data']) !== null) {
    data = inner['data'];
  }
  return fqAsRecord(data);
}

/** 评论图片 URL 列表：legacy 字符串数组或 {web_url} 映射数组，仅收 http(s)。 */
function fqCommentImageUrls(value: Object | undefined): string[] {
  const arr: Object[] | null = fqAsArray(value);
  if (arr === null) {
    return [];
  }
  const urls: string[] = [];
  for (const image of arr) {
    const rec: Record<string, Object> | null = fqAsRecord(image);
    const raw: string = rec !== null
      ? fqStr(rec, 'web_url')
      : (typeof image === 'string' ? image.trim() : '');
    if (raw.startsWith('https://') || raw.startsWith('http://')) {
      urls.push(raw);
    }
  }
  return urls;
}

/** 上游时间戳秒转毫秒（容忍毫秒值），非法返回 0。 */
function fqCommentTimestampMs(value: Object | undefined): number {
  const raw: number = fqAsInt(value, 0);
  if (raw <= 0) {
    return 0;
  }
  const ms: number = raw > 100000000000 ? raw : raw * 1000;
  return ms > 8640000000000000 ? 0 : ms;
}

/**
 * 解析 /api/v1/books/{id}/comments 载荷为书评一页：
 * data.comment[]（text/score 0-10/digg_count/reply_count/read_duration 秒/
 * user_info 嵌套）+ 页级 comment_cnt/score_cnt/context/has_more/next_offset。
 */
export function fqParseBookComments(payload: Record<string, Object>): FqBookCommentPage {
  const data: Record<string, Object> | null = fqResolveCommentData(payload);
  if (data === null) {
    return new FqBookCommentPage([], 0, 0, '', false, 0);
  }
  const comments: FqBookComment[] = [];
  const rawList: Object[] | null = fqAsArray(data['comment']);
  if (rawList !== null) {
    for (const entry of rawList) {
      const rec: Record<string, Object> | null = fqAsRecord(entry);
      if (rec === null) {
        continue;
      }
      const text: string = fqStr(rec, 'text');
      const imageUrls: string[] = fqCommentImageUrls(rec['image_url']);
      if (text.length === 0 && imageUrls.length === 0) {
        continue;
      }
      const user: Record<string, Object> = fqAsRecord(rec['user_info']) ?? fqEmptyRecord();
      comments.push(new FqBookComment(
        fqStr(rec, 'comment_id'),
        text,
        imageUrls,
        fqAsInt(rec['score'], 0),
        fqAsInt(rec['digg_count'], 0),
        fqAsInt(rec['reply_count'], 0),
        fqAsInt(rec['read_duration'], 0),
        fqCommentTimestampMs(rec['create_timestamp']),
        fqStr(user, 'user_name'),
        fqStr(user, 'user_avatar'),
        user['is_author'] === true,
      ));
    }
  }
  return new FqBookCommentPage(
    comments,
    fqAsInt(data['comment_cnt'], 0),
    fqAsInt(data['score_cnt'], 0),
    fqStr(data, 'context'),
    data['has_more'] === true,
    fqAsInt(data['next_offset'], 0),
  );
}

/**
 * 解析 /api/v1/videos/{vid}/danmaku 载荷为弹幕一页（对齐 fqapp
 * PlayletCommentPage.fromDanmakuPayload）：
 * data.data_list[i].comment.common.content.text + comment.expand.offset_time，
 * common_list_info.has_more/cursor，extra.next_query_danmaku_list_time。
 */
export function fqParseDanmaku(payload: Record<string, Object>): FqDanmakuPage {
  const data: Record<string, Object> | null = fqResolveCommentData(payload);
  if (data === null) {
    return new FqDanmakuPage([], false, '', 0);
  }
  const items: FqDanmaku[] = [];
  const rawList: Object[] | null = fqAsArray(data['data_list']);
  if (rawList !== null) {
    for (const entry of rawList) {
      const rec: Record<string, Object> | null = fqAsRecord(entry);
      if (rec === null) {
        continue;
      }
      const comment: Record<string, Object> = fqAsRecord(rec['comment']) ?? fqEmptyRecord();
      const common: Record<string, Object> = fqAsRecord(comment['common']) ?? fqEmptyRecord();
      const content: Record<string, Object> = fqAsRecord(common['content']) ?? fqEmptyRecord();
      const text: string = fqStr(content, 'text');
      // 弹幕是纯文字时间轴：空文本条目不进弹幕流
      if (text.length === 0) {
        continue;
      }
      const expand: Record<string, Object> = fqAsRecord(comment['expand']) ?? fqEmptyRecord();
      const offsetMs: number = fqAsInt(expand['offset_time'], fqAsInt(expand['offset'], 0));
      const id: string = fqStr(comment, 'comment_id');
      items.push(new FqDanmaku(
        id.length > 0 ? id : `d${offsetMs}_${text.length}`,
        text,
        offsetMs,
      ));
    }
  }
  const info: Record<string, Object> = fqAsRecord(data['common_list_info']) ?? fqEmptyRecord();
  const extra: Record<string, Object> = fqAsRecord(data['extra']) ?? fqEmptyRecord();
  return new FqDanmakuPage(
    items,
    info['has_more'] === true,
    fqStr(info, 'cursor'),
    fqAsInt(extra['next_query_danmaku_list_time'], 0),
  );
}

/**
 * 解析 /api/v1/hongguo/map 载荷（后端红果弹幕源映射）：
 * matched + hongguo_series_id + title + vids[]；
 * matched=true 但缺 series id 或 vids 为空视为未匹配（调用方保持番茄源）。
 */
export function fqParseHongguoMap(payload: Record<string, Object>): FqHongguoMap {
  const hongguoSeriesId: string = fqStr(payload, 'hongguo_series_id');
  const title: string = fqStr(payload, 'title');
  const vids: string[] = [];
  const rawList: Object[] | null = fqAsArray(payload['vids']);
  if (rawList !== null) {
    for (const entry of rawList) {
      if (typeof entry === 'string' && entry.length > 0) {
        vids.push(entry);
      }
    }
  }
  const matched: boolean = payload['matched'] === true
    && hongguoSeriesId.length > 0 && vids.length > 0;
  return new FqHongguoMap(matched, hongguoSeriesId, title, vids);
}

// ---------------------------------------------------------------------------
// 红果原生内容源（/api/v1/hongguo/native/*，Go libduanju_core 透传）
// ---------------------------------------------------------------------------

/** 红果条目 id 去 'hongguo:' 前缀：与番茄 series_id 同为纯数字长 ID，下游零感知。 */
function fqHongguoNumericId(rawId: string): string {
  const trimmed: string = rawId.trim();
  const separator: number = trimmed.indexOf(':');
  return separator >= 0 ? trimmed.substring(separator + 1).trim() : trimmed;
}

/** 红果剧集清晰度档名（短边像素 → 档名，与番茄 variant_display_name 映射一致）。 */
function fqHongguoQualityName(height: number): string {
  if (height <= 0) {
    return '';
  }
  if (height <= 360) {
    return '360P';
  }
  if (height <= 480) {
    return '480P';
  }
  if (height <= 540) {
    return '540P';
  }
  if (height <= 720) {
    return '720P';
  }
  if (height <= 1080) {
    return '1080P';
  }
  if (height <= 1440) {
    return '2K';
  }
  return '4K';
}

/** 清晰度偏好档名 → media 端点请求用短边像素（无法解析回 0 = 默认最高档）。 */
export function fqHongguoQualityHeight(name: string): number {
  const trimmed: string = name.trim();
  if (trimmed === '2K') {
    return 1440;
  }
  if (trimmed === '4K') {
    return 2160;
  }
  const parsed: number = Number.parseInt(trimmed, 10);
  if (Number.isNaN(parsed) || parsed <= 0) {
    return 0;
  }
  return parsed;
}

/**
 * 红果原生内容条目（catalog/recommendations/rankings 共用，items 形状同构；
 * rankings 条目外层带 drama 包装）。id 去 'hongguo:' 前缀与番茄互通，
 * kind 由频道传入（'video'/'manju'）；ep 为集数数字串（网格副标题
 * 「分类·N集」直接可用）；score 0-10；creationStatus 按 releaseStatus 映射。
 */
export function fqParseHongguoItems(payload: Record<string, Object>, kind: string): FqMediaItem[] {
  const out: FqMediaItem[] = [];
  const rawItems: Object[] | null = fqAsArray(payload['items']);
  if (rawItems === null) {
    return out;
  }
  const seen: Set<string> = new Set<string>();
  for (const entry of rawItems) {
    const wrapper: Record<string, Object> | null = fqAsRecord(entry);
    if (wrapper === null) {
      continue;
    }
    const rec: Record<string, Object> = fqAsRecord(wrapper['drama']) ?? wrapper;
    const id: string = fqHongguoNumericId(fqFirstString(rec, ['id', 'sourceId', 'source_id']));
    const title: string = fqStr(rec, 'title').trim();
    if (id.length === 0 || title.length === 0 || seen.has(id)) {
      continue;
    }
    seen.add(id);
    const categories: string[] = [];
    const category: string = fqStr(rec, 'category').trim();
    if (category.length > 0) {
      categories.push(category);
    }
    const rawTags: Object[] | null = fqAsArray(rec['tags']);
    if (rawTags !== null) {
      for (const tagValue of rawTags) {
        if (typeof tagValue !== 'string') {
          continue;
        }
        const tag: string = tagValue.trim();
        if (tag.length > 0 && categories.indexOf(tag) < 0) {
          categories.push(tag);
        }
      }
    }
    const parsedScore: number = Number.parseFloat(fqStr(rec, 'score').trim());
    const score: number = Number.isNaN(parsedScore) ? 0 : Math.min(10, Math.max(0, parsedScore));
    // 封面角标（tag_info：上新/爆款渐变标签，landpage 透传；无则不显示）。
    const tag: FqMediaTag | null = fqParseMediaTag(fqMapFrom(rec['tag_info']));
    const releaseStatus: string = fqStr(rec, 'releaseStatus').trim();
    const creationStatus: number = releaseStatus === 'finished' ? 0
      : releaseStatus === 'ongoing' ? 1 : -1;
    const episodes: number = fqAsInt(rec['episodes'], 0);
    out.push(new FqMediaItem(
      id,
      title,
      fqStr(rec, 'cover'),
      '',
      rec['vip'] === true ? 'VIP' : '',
      episodes > 0 ? `${episodes}` : '',
      kind,
      score,
      fqStr(rec, 'description'),
      id,
      '',
      0,
      tag,
      'hongguo',
      creationStatus,
      categories,
      false,
    ));
  }
  return out;
}

/**
 * hg源 landpage 维度分类一页（/api/v1/hongguo/native/discovery）：items 复用
 * fqParseHongguoItems（结果已服务端按维度过滤），rows 为 page 1 附带的筛选
 * 面板（selector_rows → {type, label, items: {id, name}}），缺失回退空数组
 * （调用方静态兜底）。
 */
export function fqParseHongguoDiscovery(payload: Record<string, Object>,
  kind: string): FqHongguoDiscoveryPage {
  const items: FqMediaItem[] = fqParseHongguoItems(payload, kind);
  const rows: FqHgPanelRow[] = [];
  const rawRows: Object[] | null = fqAsArray(payload['rows']);
  if (rawRows !== null) {
    for (const rowEntry of rawRows) {
      const rowRec: Record<string, Object> | null = fqAsRecord(rowEntry);
      if (rowRec === null) {
        continue;
      }
      const type: string = fqStr(rowRec, 'type').trim();
      const label: string = fqStr(rowRec, 'label').trim();
      const words: FqHgPanelWord[] = [];
      const rawWords: Object[] | null = fqAsArray(rowRec['items']);
      if (rawWords !== null) {
        for (const wordEntry of rawWords) {
          const wordRec: Record<string, Object> | null = fqAsRecord(wordEntry);
          if (wordRec === null) {
            continue;
          }
          const id: string = fqStr(wordRec, 'id').trim();
          const name: string = fqStr(wordRec, 'name').trim();
          if (id.length > 0 && name.length > 0) {
            words.push(new FqHgPanelWord(id, name));
          }
        }
      }
      if (type.length > 0 && words.length > 0) {
        rows.push(new FqHgPanelRow(type, label, words));
      }
    }
  }
  return new FqHongguoDiscoveryPage(items, payload['hasMore'] === true, rows);
}

/** 红果集 vid：videoUrl 'hongguo-cenc://<vid>' 优先，回退 id 末段（sid:vid）。 */
function fqHongguoEpisodeVid(rec: Record<string, Object>): string {
  const videoUrl: string = fqStr(rec, 'videoUrl').trim();
  const markerIndex: number = videoUrl.indexOf('hongguo-cenc://');
  if (markerIndex >= 0) {
    const vid: string = videoUrl.substring(markerIndex + 'hongguo-cenc://'.length).trim();
    if (vid.length > 0) {
      return vid;
    }
  }
  const id: string = fqStr(rec, 'id').trim();
  if (id.length === 0) {
    return '';
  }
  const lastSeparator: number = id.lastIndexOf(':');
  return lastSeparator >= 0 ? id.substring(lastSeparator + 1).trim() : id;
}

/**
 * 红果原生目录（/api/v1/hongguo/native/detail）：chapters → FqChapter[]
 * （itemId=集 vid 纯数字）+ 集序号 → 原始 chapter JSON 串（取流回喂）。
 * 无效条目跳过，rawByIndex 键与 chapters 数组下标严格对齐。
 */
export function fqParseHongguoChapters(payload: Record<string, Object>): FqHongguoChapters {
  const chapters: FqChapter[] = [];
  const rawByIndex: Map<number, string> = new Map<number, string>();
  const rawChapters: Object[] | null = fqAsArray(payload['chapters']);
  if (rawChapters === null) {
    return new FqHongguoChapters(chapters, rawByIndex);
  }
  for (const entry of rawChapters) {
    const rec: Record<string, Object> | null = fqAsRecord(entry);
    if (rec === null) {
      continue;
    }
    const vid: string = fqHongguoEpisodeVid(rec);
    if (vid.length === 0) {
      continue;
    }
    const title: string = fqStr(rec, 'title').trim();
    const chapterIndex: number = chapters.length;
    chapters.push(new FqChapter(vid, title.length > 0 ? title : `第${chapterIndex + 1}集`));
    rawByIndex.set(chapterIndex, JSON.stringify(rec));
  }
  return new FqHongguoChapters(chapters, rawByIndex);
}

/**
 * 红果取流结果（/api/v1/hongguo/native/media）：url 为 CDN 直链，或全 VVC
 * （bytevc2）集代下载回退时后端返回的 `/src/` 明文相对路径（由调用方
 * resourceUrl 锚定，box 已重写 bvc2→vvi1 供 mpv 软解）；keyHex=
 * decryptionKey；variants 按 qualities 生成档位（换档走带 quality 重取流
 * 链路，variant 自身不携带 url）。
 */
export function fqParseHongguoMedia(payload: Record<string, Object>): FqEpisodeSource {
  const url: string = fqStr(payload, 'url').trim();
  if (url.length === 0) {
    throw new Error('获取播放地址失败');
  }
  const keyHex: string = fqStr(payload, 'decryptionKey').trim();
  const variants: FqEpisodeVariant[] = [];
  const seenNames: Set<string> = new Set<string>();
  const rawQualities: Object[] | null = fqAsArray(payload['qualities']);
  if (rawQualities !== null) {
    for (const entry of rawQualities) {
      const height: number = fqAsInt(entry, 0);
      const name: string = fqHongguoQualityName(height);
      if (name.length === 0 || seenNames.has(name)) {
        continue;
      }
      seenNames.add(name);
      variants.push(new FqEpisodeVariant(name, '', keyHex, height));
    }
  }
  return new FqEpisodeSource(url, keyHex, variants,
    fqHongguoQualityName(fqAsInt(payload['quality'], 0)));
}

/**
 * 解析 /api/v1/videos/{vid}/danmaku 载荷为集评一页（同一弹幕接口的全量列表形态，
 * start_offset_time=0 + cursor 续拉；官方每集评论区即弹幕流）：
 * data.data_list[i].comment 嵌套（common.content / common.user_info.base_info /
 * comment.stat），common_list_info.total/has_more/cursor（cursor 为不透明续拉串）。
 */
export function fqParseEpisodeComments(payload: Record<string, Object>): FqEpisodeCommentPage {
  const data: Record<string, Object> | null = fqResolveCommentData(payload);
  if (data === null) {
    return new FqEpisodeCommentPage([], 0, false, '');
  }
  const comments: FqBookComment[] = [];
  const rawList: Object[] | null = fqAsArray(data['data_list']);
  if (rawList !== null) {
    for (const entry of rawList) {
      const entryRec: Record<string, Object> | null = fqAsRecord(entry);
      if (entryRec === null) {
        continue;
      }
      const commentRec: Record<string, Object> = fqAsRecord(entryRec['comment']) ?? fqEmptyRecord();
      const common: Record<string, Object> = fqAsRecord(commentRec['common']) ?? fqEmptyRecord();
      const content: Record<string, Object> = fqAsRecord(common['content']) ?? fqEmptyRecord();
      const text: string = fqStr(content, 'text');
      const imageList: Record<string, Object> | null = fqAsRecord(content['image_data_list']);
      const imageUrls: string[] = imageList !== null
        ? fqCommentImageUrls(imageList['image_data']) : [];
      if (text.length === 0 && imageUrls.length === 0) {
        continue;
      }
      const userInfo: Record<string, Object> = fqAsRecord(common['user_info']) ?? fqEmptyRecord();
      const baseInfo: Record<string, Object> = fqAsRecord(userInfo['base_info']) ?? fqEmptyRecord();
      const stat: Record<string, Object> = fqAsRecord(commentRec['stat']) ?? fqEmptyRecord();
      comments.push(new FqBookComment(
        fqStr(commentRec, 'comment_id'),
        text,
        imageUrls,
        0,
        fqAsInt(stat['digg_count'], 0),
        fqAsInt(stat['reply_count'], 0),
        0,
        fqCommentTimestampMs(common['create_timestamp']),
        fqStr(baseInfo, 'user_name'),
        fqStr(baseInfo, 'user_avatar'),
        false,
      ));
    }
  }
  const info: Record<string, Object> = fqAsRecord(data['common_list_info']) ?? fqEmptyRecord();
  return new FqEpisodeCommentPage(
    comments,
    fqAsInt(info['total'], 0),
    info['has_more'] === true,
    fqStr(info, 'cursor'),
  );
}

// ---------------------------------------------------------------------------
// 短剧关联原著（fqapp lib/models/series_detail.dart SeriesRelateBook/_relateBook/
// _seriesVideoData/_selectSeriesRecord/_seriesRelateBook）
// ---------------------------------------------------------------------------

/** 按视频 ID 分桶信封里的系列记录候选（key = 分桶键，record = 系列记录）。 */
class FqSeriesRecordCandidate {
  readonly key: string;
  readonly record: Record<string, Object>;

  constructor(key: string, record: Record<string, Object>) {
    this.key = key;
    this.record = record;
  }
}

/** 系列记录的 series_id（series_id_str 优先，数字转字符串；对齐 _seriesId）。 */
function fqSeriesRecordId(record: Record<string, Object>): string {
  const explicit: string = fqStr(record, 'series_id_str').trim();
  if (explicit.length > 0) {
    return explicit;
  }
  return fqStr(record, 'series_id').trim();
}

/** 系列记录判定（对齐 _isSeriesRecord）：series_title 或 series_id 任一非空。 */
function fqIsSeriesRecord(record: Record<string, Object>): boolean {
  return fqStr(record, 'series_title').trim().length > 0
    || fqSeriesRecordId(record).length > 0;
}

/** 在按 ID 分桶的容器里选系列记录（对齐 _selectSeriesRecord）：桶值为桶嵌套
 * video_data 或字段直挂；先按 series_id 唯一匹配、再按桶键唯一匹配，
 * 最后仅一条候选时收下；无匹配或多条歧义返回 null。 */
function fqSelectSeriesRecord(container: Record<string, Object>,
  requestedSeriesId: string): Record<string, Object> | null {
  const candidates: FqSeriesRecordCandidate[] = [];
  const keys: string[] = Object.keys(container);
  for (const key of keys) {
    const bucket: Record<string, Object> | null = fqAsRecord(container[key]);
    if (bucket === null) {
      continue;
    }
    const nested: Record<string, Object> | null = fqAsRecord(bucket['video_data']);
    const record: Record<string, Object> = nested ?? bucket;
    if (fqIsSeriesRecord(record)) {
      candidates.push(new FqSeriesRecordCandidate(key, record));
    }
  }
  if (requestedSeriesId.length > 0) {
    let seriesMatch: Record<string, Object> | null = null;
    let seriesCount: number = 0;
    for (const candidate of candidates) {
      const id: string = fqSeriesRecordId(candidate.record);
      if (id.length > 0 && id === requestedSeriesId) {
        seriesCount++;
        seriesMatch = candidate.record;
      }
    }
    if (seriesCount === 1) {
      return seriesMatch;
    }
    let keyMatch: Record<string, Object> | null = null;
    let keyCount: number = 0;
    for (const candidate of candidates) {
      if (candidate.key === requestedSeriesId) {
        keyCount++;
        keyMatch = candidate.record;
      }
    }
    if (keyCount === 1) {
      return keyMatch;
    }
    if (seriesCount > 1 || keyCount > 1 || candidates.length !== 1) {
      return null;
    }
    return candidates[0].record;
  }
  return candidates.length === 1 ? candidates[0].record : null;
}

/** 定位本次请求命中的系列记录（对齐 _seriesVideoData）：桥接形态 data.video_data
 * 直挂系列记录；上游新信封按视频 ID 分桶（data 或 data.video_data 键为 ID）。 */
function fqLocateSeriesRecord(data: Record<string, Object>,
  requestedSeriesId: string): Record<string, Object> | null {
  const normalized: Record<string, Object> | null = fqAsRecord(data['video_data']);
  if (normalized !== null) {
    if (fqIsSeriesRecord(normalized)) {
      return normalized;
    }
    const nested: Record<string, Object> | null =
      fqSelectSeriesRecord(normalized, requestedSeriesId);
    return nested ?? normalized;
  }
  return fqSelectSeriesRecord(data, requestedSeriesId);
}

/** 解析单个关联原著信封（对齐 _relateBook）：book_info.book_id/book_name/thumb_url，
 * id 或书名缺失返回 null。 */
function fqRelateBookOf(raw: Object | undefined): FqSeriesRelateBook | null {
  const relate: Record<string, Object> | null = fqAsRecord(raw);
  if (relate === null) {
    return null;
  }
  const info: Record<string, Object> | null = fqAsRecord(relate['book_info']);
  if (info === null) {
    return null;
  }
  const id: string = fqStr(info, 'book_id');
  const title: string = fqStr(info, 'book_name');
  if (id.length === 0 || title.length === 0) {
    return null;
  }
  return new FqSeriesRelateBook(id, title, fqStr(info, 'thumb_url'));
}

/** 多形态定位关联原著（对齐 _seriesRelateBook）：直挂 data.video_relate_book 优先；
 * 否则在 data / data.video_data 的桶值里找（book_info 字段直挂或桶内
 * video_relate_book），命中本次选中系列记录的桶优先，未命中时按 book_id
 * 去重后唯一才收下，歧义返回 null。 */
function fqLocateRelateBook(data: Record<string, Object>,
  selected: Record<string, Object> | null): FqSeriesRelateBook | null {
  const direct: FqSeriesRelateBook | null = fqRelateBookOf(data['video_relate_book']);
  if (direct !== null) {
    return direct;
  }
  const sources: Record<string, Object>[] = [data];
  const bucketSource: Record<string, Object> | null = fqAsRecord(data['video_data']);
  if (bucketSource !== null) {
    sources.push(bucketSource);
  }
  let selectedBook: FqSeriesRelateBook | null = null;
  const books: FqSeriesRelateBook[] = [];
  for (const source of sources) {
    const keys: string[] = Object.keys(source);
    for (const key of keys) {
      const value: Record<string, Object> | null = fqAsRecord(source[key]);
      if (value === null) {
        continue;
      }
      const ownBook: FqSeriesRelateBook | null = fqRelateBookOf(value);
      if (ownBook !== null) {
        books.push(ownBook);
      }
      const related: FqSeriesRelateBook | null = fqRelateBookOf(value['video_relate_book']);
      if (related === null) {
        continue;
      }
      if (selected !== null && (value === selected || value['video_data'] === selected)) {
        selectedBook = related;
      } else {
        books.push(related);
      }
    }
  }
  if (selectedBook !== null) {
    return selectedBook;
  }
  const uniqueIds: Set<string> = new Set<string>();
  let picked: FqSeriesRelateBook | null = null;
  for (const book of books) {
    if (book.id.length > 0) {
      uniqueIds.add(book.id);
      picked = book;
    }
  }
  return uniqueIds.size === 1 ? picked : null;
}

/**
 * 解析短剧关联原著（/api/v1/series/{id}，官方 SaasBookInfo：book_id/book_name/
 * thumb_url）。信封多形态（对齐 fqapp 08ac59ab）：桥接形态 data.video_relate_book
 * 直挂；上游新信封按视频 ID 分桶（data / data.video_data 键为 ID，video_relate_book
 * 挂桶内或 book_info 字段直挂）。业务错误（code 非 0/200）或剧无原著关联返回 null。
 */
export function fqParseSeriesRelateBook(payload: Record<string, Object>,
  requestedSeriesId: string): FqSeriesRelateBook | null {
  const code: Object | undefined = payload['code'];
  if (typeof code === 'number' && code !== 0 && code !== 200) {
    return null;
  }
  if (typeof code === 'string' && code !== '0' && code !== '200') {
    return null;
  }
  const data: Record<string, Object> | null = fqAsRecord(payload['data']);
  if (data === null) {
    return null;
  }
  const selected: Record<string, Object> | null =
    fqLocateSeriesRecord(data, requestedSeriesId);
  return fqLocateRelateBook(data, selected);
}

// ---------------------------------------------------------------------------
// 同系列剧（fqapp lib/models/related_series.dart RelatedSeries.fromPayload）
// ---------------------------------------------------------------------------

/**
 * 解析同系列剧（/api/v1/series/{id}/related，scene=10 的 data[0].video_data，
 * 官方 lo3/f.java:281-285）。只取第一个 cell——后续 cell 是一般推荐，不混入；
 * 解析规则对齐 fqapp：id/title 缺失或重复跳过（含当前 seriesId）、
 * content_type 白名单 {1,1002,1004,1007}（1004/1007 为漫剧 manju）、
 * disable_play / 1002 / 1007 置 unavailable（仍展示）。
 */
export function fqParseRelatedSeries(payload: Record<string, Object>,
  currentSeriesId: string): FqRelatedSeries[] {
  const result: FqRelatedSeries[] = [];
  const cells: Object[] | null = fqAsArray(payload['data']);
  if (cells === null || cells.length === 0) {
    return result;
  }
  const cell: Record<string, Object> | null = fqAsRecord(cells[0]);
  if (cell === null) {
    return result;
  }
  const entries: Object[] | null = fqAsArray(cell['video_data']);
  if (entries === null) {
    return result;
  }
  const seen: Set<string> = new Set<string>();
  seen.add(currentSeriesId);
  for (const raw of entries) {
    const entry: Record<string, Object> | null = fqAsRecord(raw);
    if (entry === null) {
      continue;
    }
    // 19 位 id 双精度不可靠：series_id_str 优先，字符串原样校验
    const id: string = fqFirstString(entry, ['series_id_str', 'series_id']).trim();
    const title: string = fqStr(entry, 'title').trim();
    if (id.length === 0 || !/^[1-9][0-9]*$/.test(id) || title.length === 0 || seen.has(id)) {
      continue;
    }
    const type: number = fqAsInt(entry['content_type'], -1);
    if (type !== 1 && type !== 1002 && type !== 1004 && type !== 1007) {
      continue;
    }
    seen.add(id);
    const episodes: number = Math.max(0, fqAsInt(entry['episode_cnt'], 0));
    const disablePlay: Object | undefined = entry['disable_play'];
    const unavailable: boolean = disablePlay === true || fqAsInt(disablePlay, 0) === 1 ||
      type === 1002 || type === 1007;
    result.push(new FqRelatedSeries(id, title, fqStr(entry, 'cover'), episodes,
      type === 1004 || type === 1007 ? 'manju' : 'video', unavailable));
  }
  return result;
}

// ---------------------------------------------------------------------------
// 章节正文：提取与清洗（对齐 fqapp _extractChapterText / normalizeChapterText）
// ---------------------------------------------------------------------------

/** 旧版 /api/content 深度取正文：content/text/article_content/body 任一命中即用。 */
export function fqLegacyChapterText(payload: Record<string, Object>): string {
  return fqVisitChapterText(payload, 0);
}

function fqVisitChapterText(value: Object | undefined, depth: number): string {
  if (depth > 7 || value === undefined) {
    return '';
  }
  const rec: Record<string, Object> | null = fqAsRecord(value);
  if (rec !== null) {
    const preferred: string[] = ['content', 'text', 'article_content', 'body'];
    for (const key of preferred) {
      const candidate: Object | undefined = rec[key];
      if (typeof candidate === 'string' && candidate.trim().length > 0) {
        return candidate;
      }
    }
    for (const key of fqKeys(rec)) {
      const found: string = fqVisitChapterText(rec[key], depth + 1);
      if (found.length > 0) {
        return found;
      }
    }
    return '';
  }
  const arr: Object[] | null = fqAsArray(value);
  if (arr !== null) {
    for (const child of arr) {
      const found: string = fqVisitChapterText(child, depth + 1);
      if (found.length > 0) {
        return found;
      }
    }
  }
  return '';
}

/**
 * v1 图文章节（/api/v1/chapters/{id}/novel，后端 DH 解密）：
 * 仅接受显式解密成功（content_decrypted）的 content 字符串。
 */
export function fqParseNovelChapter(payload: Record<string, Object>): string {
  const data: Record<string, Object> | null = fqAsRecord(payload['data']);
  if (data === null) {
    return '';
  }
  const flag: Object | undefined = data['content_decrypted'];
  if (typeof flag !== 'boolean' || !flag) {
    return '';
  }
  const content: Object | undefined = data['content'];
  if (typeof content !== 'string') {
    return '';
  }
  return content;
}

const FQ_HIDDEN_BLOCK_RE: RegExp = /<(script|style|head|template|noscript|title)[\s\S]*?<\/\1\s*>/gi;
const FQ_MARKER_RE: RegExp = /\{!--[\s\S]*?--\}|<!--[\s\S]*?-->/g;
const FQ_TRUNCATED_MARKER_RE: RegExp = /\{!--\s*PGC_[A-Z_]+:[^\n]*$/gm;
const FQ_BREAK_RE: RegExp =
  /<\/(p|div|h[1-6]|li|tr|dt|dd|blockquote|pre|section|article|ul|ol|dl|table|figure|figcaption|header|footer|aside|main|address)>|<(br|hr)\b[^>]*>/gi;
const FQ_TAG_RE: RegExp = /<\/?[a-zA-Z][^>]*>/g;
const FQ_LINE_BREAK_RE: RegExp = /\r\n?|[\u0085\u2028\u2029]/g;
const FQ_EDGE_MARKER_RE: RegExp = /^[\u200B\uFEFF]+|[\u200B\uFEFF]+$/g;
const FQ_TITLE_SPACE_RE: RegExp = /\s+/g;

/**
 * 章节正文清洗（fqapp normalizeChapterText 的正则版）：
 * 隐藏块 → 内容标记（音频头/注释）→ 块级标签转行 → 剥内联标签 →
 * 实体解码 → 行归一化；首行固定为章节标题（排版引擎把 txt 首行
 * 渲染为加大加粗的章题，标题须占住该行，正文段落才不会被套标题样式）。
 */
export function fqNormalizeChapterText(raw: string, chapterTitle: string): string {
  let text: string = raw;
  text = text.replace(FQ_HIDDEN_BLOCK_RE, '');
  text = text.replace(FQ_MARKER_RE, '');
  text = text.replace(FQ_TRUNCATED_MARKER_RE, '');
  text = text.replace(FQ_BREAK_RE, '\n');
  text = text.replace(FQ_TAG_RE, '');
  text = text.replace(/&nbsp;/g, ' ').replace(/&lt;/g, '<').replace(/&gt;/g, '>')
    .replace(/&quot;/g, '"').replace(/&#39;/g, '\'').replace(/&apos;/g, '\'')
    .replace(/&ldquo;/g, '\u201C').replace(/&rdquo;/g, '\u201D')
    .replace(/&mdash;/g, '\u2014').replace(/&hellip;/g, '\u2026')
    .replace(/&amp;/g, '&');
  text = fqDecodeNumericEntities(text);
  text = text.replace(/\u00A0/g, ' ');
  text = text.replace(FQ_LINE_BREAK_RE, '\n');

  const lines: string[] = text.split('\n');
  const paragraphs: string[] = [];
  for (const line of lines) {
    const trimmed: string = line.trim().replace(FQ_EDGE_MARKER_RE, '').trim();
    if (trimmed.length > 0) {
      paragraphs.push(trimmed);
    }
  }
  const title: string = chapterTitle.trim();
  if (title.length > 0) {
    if (paragraphs.length === 0
      || paragraphs[0].replace(FQ_TITLE_SPACE_RE, '') !== title.replace(FQ_TITLE_SPACE_RE, '')) {
      paragraphs.unshift(title);
    }
  }
  return paragraphs.join('\n');
}

/** 块级 token：<br>/<hr> 开标签、块级闭标签、<p ...> 开标签（可能带 idx 属性）。 */
const FQ_BLOCK_TOKEN_RE: RegExp =
  /<(br|hr)\b[^>]*>|<\/(?:p|div|h[1-6]|li|tr|dt|dd|blockquote|pre|section|article|ul|ol|dl|table|figure|figcaption|header|footer|aside|main|address)\s*>|<p\b[^>]*>/gi;
/** <p ...> 开标签内的上游段 id 属性。 */
const FQ_P_IDX_ATTR_RE: RegExp = /\bidx\s*=\s*["']?(\d+)/i;

/**
 * 清洗单个上游段缓冲为若干展示行（fqapp parseChapterContent 语义）：
 * 内联标签 → 实体 → 行归一化 → 按 '\n' 拆行 → 修剪去空；
 * 首个非空行携带 idx（一个上游 <p> 可拆多个展示行，id 属于第一行），
 * 其余行 -1。返回产出非空行数（0 = 空段，调用方据此保留 activeIdx）。
 */
function fqPushNormalizedLines(buf: string, idx: number, paragraphs: string[], paraIdx: number[]): number {
  let text: string = buf;
  text = text.replace(FQ_TAG_RE, '');
  text = text.replace(/&nbsp;/g, ' ').replace(/&lt;/g, '<').replace(/&gt;/g, '>')
    .replace(/&quot;/g, '"').replace(/&#39;/g, '\'').replace(/&apos;/g, '\'')
    .replace(/&ldquo;/g, '\u201C').replace(/&rdquo;/g, '\u201D')
    .replace(/&mdash;/g, '\u2014').replace(/&hellip;/g, '\u2026')
    .replace(/&amp;/g, '&');
  text = fqDecodeNumericEntities(text);
  text = text.replace(/\u00A0/g, ' ');
  text = text.replace(FQ_LINE_BREAK_RE, '\n');
  const pieces: string[] = text.split('\n');
  let emitted: number = 0;
  for (let i = 0; i < pieces.length; i++) {
    const trimmed: string = pieces[i].trim().replace(FQ_EDGE_MARKER_RE, '').trim();
    if (trimmed.length === 0) {
      continue;
    }
    paragraphs.push(trimmed);
    paraIdx.push(emitted === 0 ? idx : -1);
    emitted++;
  }
  return emitted;
}

/**
 * 章节正文归一化 + 上游段 id 提取（段评 para_index 对齐的关键，fqapp parseChapterContent）：
 * 服务器段评按上游 <p idx="N"> 段 id 分桶，而展示段落是清洗后的文本行，
 * 空段 / 段内换行 / 插图等都会让「行号 == 段 id」漂移，必须按 idx 逐行对齐。
 * 规则：idx 归属该 <p> 的首个非空展示行；空 <p> 消耗 id 但不产行；
 * </p> 后 idx 无条件复位；无标记来源（缓存/本地书/纯文本）全部 -1。
 */
export function fqNormalizeChapterWithIdx(raw: string, chapterTitle: string): FqNormalizedChapter {
  let html: string = raw;
  html = html.replace(FQ_HIDDEN_BLOCK_RE, '');
  html = html.replace(FQ_MARKER_RE, '');
  html = html.replace(FQ_TRUNCATED_MARKER_RE, '');

  const paragraphs: string[] = [];
  const paraIdx: number[] = [];
  let activeIdx: number = -1;
  let buf: string = '';
  let last: number = 0;
  const tokenRe: RegExp = new RegExp(FQ_BLOCK_TOKEN_RE.source, 'gi');
  let match: RegExpExecArray | null = tokenRe.exec(html);
  while (match !== null) {
    buf += html.substring(last, match.index);
    last = match.index + match[0].length;
    const token: string = match[0];
    if (token.startsWith('<p')) {
      // <p ...> 开标签：先冲刷缓冲（产出则复位 idx），再取新 idx（缺属性 -1）
      const emitted: number = fqPushNormalizedLines(buf, activeIdx, paragraphs, paraIdx);
      buf = '';
      if (emitted > 0) {
        activeIdx = -1;
      }
      const idxMatch: RegExpExecArray | null = FQ_P_IDX_ATTR_RE.exec(token);
      activeIdx = idxMatch !== null ? Number.parseInt(idxMatch[1], 10) : -1;
    } else if (/^<\/p[\s>]/i.test(token)) {
      // </p>：冲刷缓冲后 idx 无条件复位（空 <p> 消耗 id 不产行）
      fqPushNormalizedLines(buf, activeIdx, paragraphs, paraIdx);
      buf = '';
      activeIdx = -1;
    } else {
      // 其余块级边界（<br>/<hr>/</div> 等）：冲刷，产出才复位（段内续行无 idx）
      const emitted: number = fqPushNormalizedLines(buf, activeIdx, paragraphs, paraIdx);
      buf = '';
      if (emitted > 0) {
        activeIdx = -1;
      }
    }
    match = tokenRe.exec(html);
  }
  buf += html.substring(last);
  fqPushNormalizedLines(buf, activeIdx, paragraphs, paraIdx);

  const title: string = chapterTitle.trim();
  if (title.length > 0) {
    if (paragraphs.length === 0
      || paragraphs[0].replace(FQ_TITLE_SPACE_RE, '') !== title.replace(FQ_TITLE_SPACE_RE, '')) {
      paragraphs.unshift(title);
      paraIdx.unshift(-1);
    }
  }
  return new FqNormalizedChapter(paragraphs.join('\n'), paraIdx);
}

// ---------------------------------------------------------------------------
// /api/content 剧集播放流（fqapp EpisodeSource.fromResponse）
// ---------------------------------------------------------------------------

const FQ_EPISODE_URL_KEYS: string[] = ['video_url', 'play_url', 'main_url', 'url'];
const FQ_EPISODE_NESTED_KEYS: string[] = ['data', 'video_info', 'video_list', 'play_info_list', 'video_model'];

/**
 * 剧集播放流：data.video_url ?? main_url 优先，缺失时深度回退搜索
 * （老后端形状，对齐 fqapp _extractVideoUrl）；variants 为清晰度档（高→低）。
 * 地址保持原始形状（/src/ 相对或绝对 URL），锚定由 FqBackend.resourceUrl 负责。
 */
export function fqParseEpisodeSource(payload: Record<string, Object>): FqEpisodeSource {
  const data: Record<string, Object> | null = fqAsRecord(payload['data']);
  const root: Record<string, Object> = data !== null ? data : payload;
  let rawUrl: string = fqFirstString(root, ['video_url', 'main_url']).trim();
  if (rawUrl.length === 0) {
    rawUrl = fqExtractEpisodeUrl(payload, 0);
  }
  if (rawUrl.length === 0) {
    throw new Error('获取播放地址失败');
  }
  const variants: FqEpisodeVariant[] = [];
  const rawVariants: Object[] | null = fqAsArray(root['variants']);
  if (rawVariants !== null) {
    for (const row of rawVariants) {
      const rec: Record<string, Object> | null = fqAsRecord(row);
      if (rec === null) {
        continue;
      }
      const name: string = fqStr(rec, 'name').trim();
      const url: string = fqStr(rec, 'url').trim();
      if (name.length === 0 || url.length === 0) {
        continue;
      }
      variants.push(new FqEpisodeVariant(name, url, fqStr(rec, 'key_hex').trim(),
        fqAsInt(rec['height'], 0)));
    }
  }
  return new FqEpisodeSource(rawUrl, fqStr(root, 'key_hex').trim(), variants,
    fqStr(root, 'quality').trim());
}

/** 老后端形状深度回退：字符串候选（http(s)://、/src/）→ 嵌套 JSON 串 → 优先键 → 任意子节点。 */
function fqExtractEpisodeUrl(value: Object | null, depth: number): string {
  if (value === null || depth > 7) {
    return '';
  }
  if (typeof value === 'string') {
    const trimmed: string = value.trim();
    if (trimmed.startsWith('http://') || trimmed.startsWith('https://')
      || trimmed.startsWith('/src/')) {
      return trimmed;
    }
    if (trimmed.startsWith('{')) {
      try {
        return fqExtractEpisodeUrl(JSON.parse(trimmed), depth + 1);
      } catch (error) {
        return '';
      }
    }
    return '';
  }
  const rows: Object[] | null = fqAsArray(value);
  if (rows !== null) {
    for (let index: number = rows.length - 1; index >= 0; index--) {
      const found: string = fqExtractEpisodeUrl(rows[index], depth + 1);
      if (found.length > 0) {
        return found;
      }
    }
    return '';
  }
  const rec: Record<string, Object> | null = fqAsRecord(value);
  if (rec === null) {
    return '';
  }
  for (const key of FQ_EPISODE_URL_KEYS) {
    const found: string = fqExtractEpisodeUrl(rec[key], depth + 1);
    if (found.length > 0) {
      return found;
    }
  }
  for (const key of FQ_EPISODE_NESTED_KEYS) {
    const found: string = fqExtractEpisodeUrl(rec[key], depth + 1);
    if (found.length > 0) {
      return found;
    }
  }
  const keys: string[] = fqKeys(rec);
  for (const key of keys) {
    const found: string = fqExtractEpisodeUrl(rec[key], depth + 1);
    if (found.length > 0) {
      return found;
    }
  }
  return '';
}

// ---------------------------------------------------------------------------
// 漫画章节图片（/api/content?tab=漫画，对齐 comic.html loadChapter/decodeBase64Maybe）
// ---------------------------------------------------------------------------

const FQ_IMG_SRC_RE: RegExp = /<img\b[^>]*\bsrc\s*=\s*["']([^"']+)["']/gi;

/** HTML 抽取 <img src> 列表（保持出现顺序，忽略空白项）。 */
export function fqExtractImgSrcs(html: string): string[] {
  const srcs: string[] = [];
  if (html.length === 0) {
    return srcs;
  }
  FQ_IMG_SRC_RE.lastIndex = 0;
  let match: RegExpExecArray | null = FQ_IMG_SRC_RE.exec(html);
  while (match !== null) {
    const src: string = match[1].trim();
    if (src.length > 0) {
      srcs.push(src);
    }
    match = FQ_IMG_SRC_RE.exec(html);
  }
  return srcs;
}

/** Base64（含 URL-safe 变体）解码为 UTF-8 文本；已含 <img 或解码失败返回原文。 */
export function fqDecodeBase64Text(raw: string): string {
  if (raw.length === 0 || /<img/i.test(raw)) {
    return raw;
  }
  let normalized: string = raw.replace(/-/g, '+').replace(/_/g, '/');
  while (normalized.length % 4 !== 0) {
    normalized += '=';
  }
  try {
    const bytes: Uint8Array = new util.Base64Helper().decodeSync(normalized);
    return util.TextDecoder.create('utf-8').decodeToString(bytes);
  } catch (error) {
    return raw;
  }
}

/**
 * 漫画章节图片解析：data.images 数组直接收；
 * images/content 字符串先按 HTML 抽取，空则 base64 解码后抽取。
 */
export function fqParseChapterImages(payload: Record<string, Object>): string[] {
  // 兼容两种响应形态：旧 /api/content 带 data 包装；v1 /api/v1/manga/{id}
  // 直接返回 {images:[...]} 或 {content:"<img…>"}（2026-12-21 修复）
  const data: Record<string, Object> = fqAsRecord(payload['data']) ?? payload;
  const rawImages: Object | undefined = data['images'];
  const rawArr: Object[] | null = fqAsArray(rawImages);
  if (rawArr !== null) {
    const images: string[] = [];
    for (const entry of rawArr) {
      const src: string = typeof entry === 'string' ? entry.trim() : '';
      if (src.length > 0) {
        images.push(src);
      }
    }
    return images;
  }
  let html: string = '';
  if (typeof rawImages === 'string') {
    html = rawImages;
  } else {
    const content: Object | undefined = data['content'];
    if (typeof content === 'string') {
      html = content;
    }
  }
  const direct: string[] = fqExtractImgSrcs(html);
  if (direct.length > 0) {
    return direct;
  }
  return fqExtractImgSrcs(fqDecodeBase64Text(html));
}

// ---------------------------------------------------------------------------
// 作品 ID 精确查找（fqapp lib/models/media_id.dart）
// ---------------------------------------------------------------------------

/** 有效作品 ID：1~20 位数字且含非零位。 */
export function fqIsValidMediaId(id: string): boolean {
  return /^[0-9]{1,20}$/.test(id) && /[1-9]/.test(id);
}

/**
 * 搜索词中识别作品 ID（mediaIdFromSearch）：
 * `id:`/`id：` 前缀显式指定（允许较短 ID）；否则仅 15~20 位纯数字视作 ID，
 * 短数字书名（如 1984）仍走关键词搜索。返回 null 表示关键词搜索。
 */
export function fqMediaIdFromSearch(query: string): string | null {
  const value: string = query.trim();
  const stripped: string = value.replace(/^id\s*[:：]\s*/i, '');
  if (stripped !== value) {
    return stripped.trim();
  }
  return /^[0-9]{15,20}$/.test(value) ? value : null;
}

/** 标题字段存在性：字符串非空，或 {text: 非空} 映射。 */
function fqMediaIdHasTitle(rec: Record<string, Object>): boolean {
  const keys: string[] = ['title', 'book_name', 'name', 'raw_book_name'];
  for (const key of keys) {
    const raw: Object | undefined = rec[key];
    if (raw === undefined || raw === null) {
      continue;
    }
    if (typeof raw === 'string' && raw.trim().length > 0) {
      return true;
    }
    const sub: Record<string, Object> | null = fqAsRecord(raw);
    if (sub !== null) {
      const text: Object | undefined = sub['text'];
      if (typeof text === 'string' && text.trim().length > 0) {
        return true;
      }
    }
  }
  return false;
}

/** parseMediaIdResult 递归节点：穿过 metadata 包装（book_info/book_data/data，深度≤5）。 */
function fqVisitMediaIdNode(value: Object | undefined, depth: number, id: string): FqMediaItem | null {
  if (depth > 5 || value === undefined || value === null) {
    return null;
  }
  const arr: Object[] | null = fqAsArray(value);
  if (arr !== null) {
    for (const entry of arr) {
      const found: FqMediaItem | null = fqVisitMediaIdNode(entry, depth + 1, id);
      if (found !== null) {
        return found;
      }
    }
    return null;
  }
  const rec: Record<string, Object> | null = fqAsRecord(value);
  if (rec === null) {
    return null;
  }
  const codeRaw: Object | undefined = rec['code'];
  if (codeRaw !== undefined && codeRaw !== null) {
    const code: number = Number(codeRaw);
    if (code !== 0 && code !== 200) {
      return null;
    }
  }
  if (rec['success'] === false) {
    return null;
  }
  if (fqMediaIdHasTitle(rec)) {
    const item: FqMediaItem = fqItemFromRaw(rec, '');
    if (item.id === id) {
      return item;
    }
  }
  const wrapKeys: string[] = ['book_info', 'book_data', 'data'];
  for (const key of wrapKeys) {
    const found: FqMediaItem | null = fqVisitMediaIdNode(rec[key], depth + 1, id);
    if (found !== null) {
      return found;
    }
  }
  return null;
}

/**
 * ID 查找结果解析（parseMediaIdResult）：只有带真实标题且 id 精确相等的
 * 整部作品身份才算命中；遍历 metadata 包装，不取推荐位或单个目录章节。
 */
export function fqParseMediaIdResult(payload: Record<string, Object>, id: string): FqMediaItem | null {
  return fqVisitMediaIdNode(payload, 0, id);
}
