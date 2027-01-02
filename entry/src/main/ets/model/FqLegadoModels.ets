/**
 * Legado 书源引擎的模型与解析（对齐 rust/src/endpoints/legado + crates/fq_legado）。
 * 后端 /api/v1/legado/* 已把引擎结果序列化成 camelCase 稳定形状（serde rename_all），
 * 这里只做类型包装，不再重做字段兜底。
 */

import { fqAsArray, fqAsInt, fqFirstString, fqParseObject, fqAsRecord, fqBool, fqStr } from '../core/FqJson';
import { FqBookDetail, FqChapter } from './FqModels';

/** 常用 HTML 命名实体（书源抓取文本常残留未解码实体；lrm/rlm/zwj/zwnj 等控制类置空）。 */
const FQ_LEGADO_HTML_ENTITIES: Record<string, string> = {
  'nbsp': ' ',
  'ensp': ' ',
  'emsp': ' ',
  'amp': '&',
  'lt': '<',
  'gt': '>',
  'quot': '"',
  'apos': "'",
  'hellip': '…',
  'mdash': '—',
  'ndash': '–',
  'middot': '·',
  'bull': '•',
  'times': '×',
  'ldquo': '\u201C',
  'rdquo': '\u201D',
  'lsquo': '\u2018',
  'rsquo': '\u2019',
  'lrm': '',
  'rlm': '',
  'zwnj': '',
  'zwj': '',
};

/** 已知命名实体集合（区分「映射为空」与「未知实体原样保留」）。 */
const FQ_LEGADO_KNOWN_ENTITIES: Set<string> = new Set<string>([
  'nbsp', 'ensp', 'emsp', 'amp', 'lt', 'gt', 'quot', 'apos', 'hellip', 'mdash',
  'ndash', 'middot', 'bull', 'times', 'ldquo', 'rdquo', 'lsquo', 'rsquo',
  'lrm', 'rlm', 'zwnj', 'zwj',
]);

/** HTML 实体（命名 / 十进制 / 十六进制）。 */
const FQ_LEGADO_ENTITY_RE: RegExp = /&(#[0-9]+|#x[0-9A-Fa-f]+|[a-zA-Z][a-zA-Z0-9]*);/g;

/** 零宽 / 双向控制字符（含已解码的 \u200E 等）。 */
const FQ_LEGADO_CTRL_RE: RegExp = /[\u200B-\u200F\u202A-\u202E\u2060\uFEFF]/g;

/** Unicode 码点 → 字符（含增补平面代理对；非法码点返回空串）。 */
function fqLegadoCodePoint(code: number): string {
  if (Number.isNaN(code) || code <= 0 || code > 0x10FFFF) {
    return '';
  }
  if (code <= 0xFFFF) {
    return String.fromCharCode(code);
  }
  const offset: number = code - 0x10000;
  return String.fromCharCode(Math.floor(offset / 0x400) + 0xD800, (offset % 0x400) + 0xDC00);
}

/** 书源抓取文本清洗：块级标签转换行、剥离其余 HTML 标签、解码 HTML 实体（&nbsp;/&lrm; 等，
 *  命名/十进制/十六进制）、去零宽与双向控制字符、逐行去首尾空白并压缩连续空行。
 *  只清符号，文字内容（含「更新时间：2024-08-28 22:04」等元信息）原样保留。 */
export function fqLegadoCleanText(raw: string): string {
  if (raw.length === 0) {
    return '';
  }
  let text: string = raw.replace(/<br\s*\/?>/gi, '\n')
    .replace(/<\/(p|div|h[1-6]|li|tr|blockquote)>/gi, '\n')
    .replace(/<[^>]*>/g, '');
  text = text.replace(FQ_LEGADO_ENTITY_RE, (entity: string, body: string): string => {
    if (body.startsWith('#x') || body.startsWith('#X')) {
      return fqLegadoCodePoint(parseInt(body.substring(2), 16));
    }
    if (body.startsWith('#')) {
      return fqLegadoCodePoint(parseInt(body.substring(1), 10));
    }
    if (FQ_LEGADO_KNOWN_ENTITIES.has(body)) {
      return FQ_LEGADO_HTML_ENTITIES[body];
    }
    return entity;
  });
  text = text.replace(/\u00A0/g, ' ').replace(FQ_LEGADO_CTRL_RE, '');
  return fqLegadoJoinLines(text);
}

/** 逐行去首尾空白、压缩连续空行、去首尾空行。 */
function fqLegadoJoinLines(text: string): string {
  const kept: string[] = [];
  for (const line of text.split('\n')) {
    const trimmed: string = line.trim();
    if (trimmed.length === 0) {
      if (kept.length > 0) {
        kept.push('');
      }
      continue;
    }
    kept.push(trimmed);
  }
  while (kept.length > 0 && kept[kept.length - 1].length === 0) {
    kept.pop();
  }
  return kept.join('\n');
}

/** 简介正文长度上限（字符；超出截断，避免异常源返回超长文本）。 */
const FQ_LEGADO_INTRO_MAX_CHARS: number = 2000;

/** 「简介」标题行：整行仅为标题（可带 emoji/【】前缀）或「简介：正文」。 */
const FQ_LEGADO_INTRO_HEAD_ONLY_RE: RegExp =
  /^[^\u4e00-\u9fffA-Za-z0-9]{0,4}\s*(?:【\s*)?(?:内容简介|作品简介|剧情简介|故事简介|简介)(?:\s*】)?\s*$/;
const FQ_LEGADO_INTRO_HEAD_COLON_RE: RegExp =
  /^[^\u4e00-\u9fffA-Za-z0-9]{0,4}\s*(?:【\s*)?(?:内容简介|作品简介|剧情简介|故事简介|简介)(?:\s*】)?\s*[:：]\s*(.*)$/;

/** 元信息行：emoji/符号前缀 + 字段（📕书名/🏷️ 标签/📍版权）或 字段：值（更新时间：…）。 */
const FQ_LEGADO_INTRO_META_SYMBOL_RE: RegExp =
  /^[^\u4e00-\u9fffA-Za-z0-9]{1,4}\s*(?:书名|作者|字数|分类|标签|角色|评分|在线|更新|来源|版权|又名|状态|连载|最新章节|更新时间|发布时间|简介|内容简介|作品简介|剧情简介|故事简介)\s*[:：]?/;
const FQ_LEGADO_INTRO_META_COLON_RE: RegExp =
  /^(?:书名|作者|字数|分类|标签|角色|评分|在线|更新|来源|版权|又名|状态|连载|最新章节|更新时间|发布时间|简介|内容简介|作品简介|剧情简介|故事简介)\s*[:：]/;

/** 免责声明/版权行：出现即截断其后内容。 */
const FQ_LEGADO_INTRO_DISCLAIMER_RE: RegExp =
  /(本书源仅供|仅供学习研究|请于24小时内删除|正版免费|请支持正版|版权来源|免责声明|侵权联系|如有侵权|授权七猫|授权.*负责)/;

/** 书源简介清洗：部分书源规则把整个详情模板（<style> CSS + 元信息卡片 + 免责声明）当简介返回，
 *  这里剥离模板噪声，只保留真正的简介正文：
 *  1) 删除误入的 CSS 块（.card { ... }）与样式声明行；
 *  2) 优先识别「简介」标题行，只取标题后的正文，到元信息块/免责声明为止；
 *  3) 无标题则过滤元信息行（📕书名/更新时间：…）与免责声明后内容；
 *  4) 正常简介（无明显噪声）原样保留，不改变普通书源观感。 */
export function fqLegadoCleanIntro(raw: string): string {
  const cleaned: string = fqLegadoCleanText(raw);
  if (cleaned.length === 0) {
    return '';
  }
  let text: string = cleaned;
  let hadCss: boolean = false;
  for (let pass = 0; pass < 2; pass++) {
    text = text.replace(/[^\s{}][^{}]*\{[^{}]*\}/g, (block: string): string => {
      if (/[:;]/.test(block)) {
        hadCss = true;
        return '\n';
      }
      return block;
    });
  }
  const lines: string[] = text.split('\n');
  // 定位简介标题行（纯标题行 / 「简介：正文」行）
  let headIndex: number = -1;
  let headRest: string = '';
  for (let i = 0; i < lines.length; i++) {
    const line: string = lines[i].trim();
    if (line.length === 0) {
      continue;
    }
    const withBody: RegExpMatchArray | null = line.match(FQ_LEGADO_INTRO_HEAD_COLON_RE);
    if (withBody !== null) {
      headIndex = i;
      headRest = withBody.length > 1 ? withBody[1].trim() : '';
      break;
    }
    if (FQ_LEGADO_INTRO_HEAD_ONLY_RE.test(line)) {
      headIndex = i;
      headRest = '';
      break;
    }
  }
  const body: string[] = [];
  let noiseHits: number = hadCss || headIndex >= 0 ? 1 : 0;
  let stopped: boolean = false;
  const pushLine = (rawLine: string): void => {
    const line: string = rawLine.trim();
    if (line.length === 0) {
      if (body.length > 0 && body[body.length - 1].length > 0) {
        body.push('');
      }
      return;
    }
    if (FQ_LEGADO_INTRO_DISCLAIMER_RE.test(line)) {
      noiseHits++;
      stopped = true;
      return;
    }
    if (FQ_LEGADO_INTRO_META_SYMBOL_RE.test(line) || FQ_LEGADO_INTRO_META_COLON_RE.test(line)) {
      noiseHits++;
      return;
    }
    // 残留样式行：花括号行或 CSS 声明行（background: #fff;）
    if (line.includes('{') || line.includes('}')) {
      noiseHits++;
      return;
    }
    if (/^[a-zA-Z-]+\s*:\s*[^。！？，]{1,80};\s*$/.test(line)) {
      noiseHits++;
      return;
    }
    body.push(line);
  };
  const start: number = headIndex >= 0 ? headIndex + 1 : 0;
  if (headIndex >= 0 && headRest.length > 0) {
    pushLine(headRest);
  }
  for (let i = start; i < lines.length && !stopped; i++) {
    pushLine(lines[i]);
  }
  while (body.length > 0 && body[body.length - 1].length === 0) {
    body.pop();
  }
  const result: string = body.join('\n');
  if (headIndex < 0 && noiseHits < 2) {
    // 未发现明显模板噪声：保留原清洗文本（普通简介不受影响）
    return cleaned;
  }
  return result.length > FQ_LEGADO_INTRO_MAX_CHARS
    ? result.substring(0, FQ_LEGADO_INTRO_MAX_CHARS) : result;
}

/** 书源名称/分组关键词（声明类型为 0/缺省时兜底）。 */
const FQ_LEGADO_AUDIO_WORDS: string[] = ['听书', '有声', '音频', '广播', '朗读', '评书'];
const FQ_LEGADO_VIDEO_WORDS: string[] = ['视频', '短剧', '影视', '剧场', '电影', '剧集', '漫剧'];
const FQ_LEGADO_MANGA_WORDS: string[] = ['漫画', '条漫', 'manhua', 'manga'];

/** 文本包含任一关键词。 */
function fqLegadoHasWord(text: string, words: string[]): boolean {
  for (const word of words) {
    if (text.includes(word)) {
      return true;
    }
  }
  return false;
}

/** 正文规则嗅探（声明类型缺失/为 0 时兜底）：规则里出现视频/音频/图片形态判断类型
 *  （m3u8、mp4、mp3、img 等）。无法判定返回空串。 */
function fqLegadoKindOfContentRule(rec: Record<string, Object>): string {
  const rule: string = fqStr(rec, 'ruleContent').toLowerCase();
  if (rule.length === 0) {
    return '';
  }
  if (rule.includes('m3u8') || rule.includes('.mp4') || rule.includes('<video') || rule.includes('video')) {
    return 'video';
  }
  if (rule.includes('.mp3') || rule.includes('.m4a') || rule.includes('.aac') || rule.includes('audio')) {
    return 'audio';
  }
  if (rule.includes('<img') || rule.includes('.jpg') || rule.includes('.png') || rule.includes('.webp')) {
    return 'manga';
  }
  return '';
}

/** 书源类型 → 应用内容类型：1 音频 → audio、2 漫画 → manga、3 文件/其他 → video
 *  （兼容 "AUDIO" 字符串写法）；声明为 0/缺省时按书源名称/分组关键词与正文规则形态兜底
 *  （大量视频/漫画源未声明类型或统一标 0），无法判定回退 book。详情页按此分化展示与路由。 */
export function fqLegadoSourceKind(sourceJson: string): string {
  let parsed: Object | null = null;
  try {
    parsed = JSON.parse(sourceJson);
  } catch (error) {
    return 'book';
  }
  const rec: Record<string, Object> | null = fqAsRecord(parsed);
  if (rec === null) {
    return 'book';
  }
  const raw: Object | undefined = rec['bookSourceType'];
  if (typeof raw === 'string' && raw.trim().toUpperCase() === 'AUDIO') {
    return 'audio';
  }
  const type: number = fqAsInt(raw, 0);
  if (type === 1) {
    return 'audio';
  }
  if (type === 2) {
    return 'manga';
  }
  if (type === 3) {
    return 'video';
  }
  // 声明类型为 0/缺省：名称/分组关键词兜底（「XX影视」「XX听书」「XX漫画」等）
  const haystack: string =
    `${fqStr(rec, 'bookSourceName')} ${fqStr(rec, 'bookSourceGroup')} ${fqStr(rec, 'bookSourceUrl')}`.toLowerCase();
  if (haystack.trim().length > 0) {
    if (fqLegadoHasWord(haystack, FQ_LEGADO_AUDIO_WORDS)) {
      return 'audio';
    }
    if (fqLegadoHasWord(haystack, FQ_LEGADO_VIDEO_WORDS)) {
      return 'video';
    }
    if (fqLegadoHasWord(haystack, FQ_LEGADO_MANGA_WORDS)) {
      return 'manga';
    }
  }
  // 正文规则形态兜底（名称无信号时看规则里出现的媒体形态）
  const byRule: string = fqLegadoKindOfContentRule(rec);
  if (byRule.length > 0) {
    return byRule;
  }
  return 'book';
}

/** 媒体地址补全：http(s) 原样；// → https；/ → 章节站点根；相对路径 → 章节页目录拼全。 */
function fqLegadoAbsoluteMediaUrl(raw: string, baseUrl: string): string {
  const url: string = raw.trim();
  if (url.length === 0) {
    return '';
  }
  if (/^https?:\/\//i.test(url)) {
    return url;
  }
  if (url.startsWith('//')) {
    return `https:${url}`;
  }
  const originMatch: RegExpMatchArray | null = baseUrl.match(/^https?:\/\/[^/?#]+/i);
  const origin: string = originMatch !== null ? originMatch[0] : '';
  if (origin.length === 0) {
    return url;
  }
  if (url.startsWith('/')) {
    return `${origin}${url}`;
  }
  const baseNoQuery: string = baseUrl.split('#')[0].split('?')[0];
  const slash: number = baseNoQuery.lastIndexOf('/');
  const dir: string = slash > origin.length ? baseNoQuery.substring(0, slash + 1) : `${origin}/`;
  const relative: string = url.startsWith('./') ? url.substring(2) : url;
  return `${dir}${relative}`;
}

/** 媒体地址清洗：HTML 实体还原 + 去包裹引号/括号。 */
function fqLegadoMediaUrlClean(raw: string): string {
  const cleaned: string = raw.trim()
    .replace(/&amp;/g, '&')
    .replace(/&quot;/g, '"')
    .replace(/&#39;/g, "'")
    .replace(/^["'(]+|["')]+$/g, '')
    .trim();
  return cleaned;
}

/** HTML 中的 src 地址（src / data-src / data-original / url()）。 */
function fqLegadoExtractSrcFromHtml(text: string, out: string[]): void {
  const attrRe: RegExp = /(?:data-original|data-src|data-echo|src)\s*=\s*["']([^"']+)["']/gi;
  let match: RegExpExecArray | null = attrRe.exec(text);
  while (match !== null) {
    out.push(match[1]);
    match = attrRe.exec(text);
  }
  const cssRe: RegExp = /url\(\s*["']?([^"')]+)["']?\s*\)/gi;
  let cssMatch: RegExpExecArray | null = cssRe.exec(text);
  while (cssMatch !== null) {
    out.push(cssMatch[1]);
    cssMatch = cssRe.exec(text);
  }
}

/** 递归收集正文规则返回节点里的媒体地址字符串（JSON 数组/对象/字符串）。 */
function fqLegadoCollectMediaNodes(node: Object | null, out: string[]): void {
  if (node === null) {
    return;
  }
  if (typeof node === 'string') {
    if (node.includes('<img') || node.includes('url(')) {
      fqLegadoExtractSrcFromHtml(node, out);
    } else {
      out.push(node);
    }
    return;
  }
  const arr: Object[] | null = fqAsArray(node);
  if (arr !== null) {
    for (const item of arr) {
      fqLegadoCollectMediaNodes(item, out);
    }
    return;
  }
  const rec: Record<string, Object> | null = fqAsRecord(node);
  if (rec !== null) {
    const keys: string[] = ['src', 'url', 'image', 'img', 'content', 'data', 'list', 'images', 'video', 'audio', 'playUrl'];
    for (const key of keys) {
      const value: Object | undefined = rec[key];
      if (value !== undefined) {
        fqLegadoCollectMediaNodes(value, out);
      }
    }
  }
}

/** 正文规则返回 → 候选媒体地址串（JSON 优先，其次 HTML，最后按空白/逗号切分）。 */
function fqLegadoMediaCandidates(raw: string): string[] {
  const text: string = raw.trim();
  const candidates: string[] = [];
  if (text.length === 0) {
    return candidates;
  }
  if (text.startsWith('[') || text.startsWith('{')) {
    let parsed: Object | null = null;
    try {
      parsed = JSON.parse(text);
    } catch (error) {
      parsed = null;
    }
    if (parsed !== null) {
      fqLegadoCollectMediaNodes(parsed, candidates);
    }
  }
  if (candidates.length === 0) {
    fqLegadoExtractSrcFromHtml(text, candidates);
  }
  if (candidates.length === 0 && !text.startsWith('[') && !text.startsWith('{')) {
    const parts: string[] = text.split(/[\s,]+/);
    for (const part of parts) {
      candidates.push(part);
    }
  }
  return candidates;
}

/** 候选地址归一 + 去重（过滤空串与明显非地址片段）。 */
function fqLegadoMediaUrls(candidates: string[], baseUrl: string): string[] {
  const urls: string[] = [];
  const seen: Set<string> = new Set<string>();
  for (const candidate of candidates) {
    const cleaned: string = fqLegadoMediaUrlClean(candidate);
    if (cleaned.length === 0 || cleaned.includes('<') || cleaned.includes(' ')) {
      continue;
    }
    const absolute: string = fqLegadoAbsoluteMediaUrl(cleaned, baseUrl);
    if (absolute.length === 0 || seen.has(absolute)) {
      continue;
    }
    seen.add(absolute);
    urls.push(absolute);
  }
  return urls;
}

/** 外部地址补全（协议相对 // → https、站点根 / → 源站 origin、相对路径按 base 补全；
 *  http(s) 原样返回）。书源封面/媒体地址统一走本函数，避免相对路径被当成后端资源。 */
export function fqLegadoAbsoluteUrl(rawUrl: string, baseUrl: string): string {
  return fqLegadoAbsoluteMediaUrl(rawUrl, baseUrl);
}

/** 漫画图片条目：图片地址 + 书源随行请求头（legado `src="url,{json}"` 写法，
 *  json 里 `headers` 为图片请求头，典型防盗链站点要求 Referer=章节接口地址）。 */
export class FqLegadoMediaEntry {
  readonly url: string;
  readonly headers: Record<string, string>;

  constructor(url: string, headers: Record<string, string>) {
    this.url = url;
    this.headers = headers;
  }
}

/** 解析 `url,{"headers":{...}}`：返回去头地址与请求头（无头返回空表）。 */
function fqLegadoSplitMediaHeaders(candidate: string): FqLegadoMediaEntry {
  const marker: number = candidate.indexOf(',{');
  if (marker < 0) {
    return new FqLegadoMediaEntry(candidate, {});
  }
  if (marker === 0) {
    // 只有 `,{headers}` 没有地址（规则输出 `x` 为空时留下的残片）：
    // 不能把请求头并入相对地址，否则会被补成 `<章节页>,{...}` 的假 URL 去请求（403）
    return new FqLegadoMediaEntry('', {});
  }
  const url: string = candidate.substring(0, marker).trim();
  const jsonText: string = candidate.substring(marker + 1).trim();
  const headers: Record<string, string> = {};
  const parsed: Record<string, Object> | null = fqParseObject(jsonText);
  if (parsed !== null) {
    const headerRec: Record<string, Object> | null = fqAsRecord(parsed['headers']);
    if (headerRec !== null) {
      for (const key of Object.keys(headerRec)) {
        const value: Object = headerRec[key];
        if (typeof value === 'string') {
          headers[key] = value;
        }
      }
    }
  }
  return new FqLegadoMediaEntry(url, headers);
}

/** 漫画正文（ruleContent）→ 图片条目（地址 + 随行请求头），相对地址按章节页补全。 */
export function fqLegadoParseImageEntries(raw: string, baseUrl: string): FqLegadoMediaEntry[] {
  const entries: FqLegadoMediaEntry[] = [];
  const seen: Set<string> = new Set<string>();
  for (const candidate of fqLegadoMediaCandidates(raw)) {
    const split: FqLegadoMediaEntry = fqLegadoSplitMediaHeaders(candidate);
    const cleaned: string = fqLegadoMediaUrlClean(split.url);
    if (cleaned.length === 0 || cleaned.includes('<') || cleaned.includes(' ')) {
      continue;
    }
    const absolute: string = fqLegadoAbsoluteMediaUrl(cleaned, baseUrl);
    if (absolute.length === 0 || seen.has(absolute)) {
      continue;
    }
    seen.add(absolute);
    entries.push(new FqLegadoMediaEntry(absolute, split.headers));
  }
  return entries;
}

/** 漫画正文（ruleContent）→ 图片地址清单：支持 JSON 数组/对象、HTML img、换行分隔 URL，
 *  相对地址按章节页补全。 */
export function fqLegadoParseImages(raw: string, baseUrl: string): string[] {
  return fqLegadoMediaUrls(fqLegadoMediaCandidates(raw), baseUrl);
}

/** 听书正文（ruleContent）→ 音频直链：取候选里首个 mp3/m4a/aac/ogg/wav/flac 或带 src 的地址。 */
export function fqLegadoParseAudioUrl(raw: string, baseUrl: string): string {
  const urls: string[] = fqLegadoMediaUrls(fqLegadoMediaCandidates(raw), baseUrl);
  for (const url of urls) {
    if (/\.(mp3|m4a|aac|ogg|wav|flac)(\?|$)/i.test(url)) {
      return url;
    }
  }
  return urls.length > 0 ? urls[0] : '';
}

/** 图片地址是否带已过期的 `auth_key=<unix 秒>-…` 签名（签到型 CDN 常见，过期必 403）。
 *  用于把「列表缓存里的旧签名」判为不可用，强制回源重取图片清单。 */
export function fqLegadoImageUrlExpired(url: string): boolean {
  const match: RegExpExecArray | null = /[?&]auth_key=(\d{9,12})/.exec(url);
  if (match === null) {
    return false;
  }
  const issuedAt: number = Number(match[1]);
  if (!Number.isFinite(issuedAt) || issuedAt <= 0) {
    return false;
  }
  // 留 60s 余量，避免刚过期边界抖动
  return issuedAt * 1000 < Date.now() - 60000;
}

/** 视频正文（ruleContent）→ 视频直链：取候选里首个 m3u8/mp4/flv/mkv/mov 地址。 */
export function fqLegadoParseVideoUrl(raw: string, baseUrl: string): string {
  const urls: string[] = fqLegadoMediaUrls(fqLegadoMediaCandidates(raw), baseUrl);
  for (const url of urls) {
    if (/\.(m3u8|mp4|flv|mkv|mov)(\?|$)/i.test(url)) {
      return url;
    }
  }
  return urls.length > 0 ? urls[0] : '';
}

/** 内容形态嗅探（声明类型与实际内容不符时纠正用）：
 *  能解析出多图 → images；单地址为音频/视频后缀 → audio/video；否则 text。 */
export function fqLegadoSniffMedia(raw: string, baseUrl: string): string {
  const urls: string[] = fqLegadoMediaUrls(fqLegadoMediaCandidates(raw), baseUrl);
  const imageCount: number = urls.filter((url: string): boolean =>
    /\.(jpg|jpeg|png|webp|gif|bmp|avif)(\?|$)/i.test(url)).length;
  if (imageCount > 0) {
    return 'images';
  }
  if (urls.length === 1) {
    if (/\.(m3u8|mp4|flv|mkv|mov)(\?|$)/i.test(urls[0])) {
      return 'video';
    }
    if (/\.(mp3|m4a|aac|ogg|wav|flac)(\?|$)/i.test(urls[0])) {
      return 'audio';
    }
  }
  return 'text';
}

/** 声明类型缺失且名称/规则均无信号时是否需要内容嗅探（详情页首章内容嗅探兜底用）。 */
export function fqLegadoShouldSniff(sourceJson: string): boolean {
  let parsed: Object | null = null;
  try {
    parsed = JSON.parse(sourceJson);
  } catch (error) {
    return false;
  }
  const rec: Record<string, Object> | null = fqAsRecord(parsed);
  if (rec === null) {
    return false;
  }
  const raw: Object | undefined = rec['bookSourceType'];
  if (typeof raw === 'string' && raw.trim().toUpperCase() === 'AUDIO') {
    return false;
  }
  const type: number = fqAsInt(raw, 0);
  if (type === 1 || type === 2 || type === 3) {
    return false;
  }
  const haystack: string =
    `${fqStr(rec, 'bookSourceName')} ${fqStr(rec, 'bookSourceGroup')} ${fqStr(rec, 'bookSourceUrl')}`.toLowerCase();
  if (haystack.trim().length > 0
    && (fqLegadoHasWord(haystack, FQ_LEGADO_AUDIO_WORDS)
      || fqLegadoHasWord(haystack, FQ_LEGADO_VIDEO_WORDS)
      || fqLegadoHasWord(haystack, FQ_LEGADO_MANGA_WORDS))) {
    return false;
  }
  return fqLegadoKindOfContentRule(rec).length === 0;
}

/** 搜索/发现结果条目（SearchBook）；rawJson 为后端返回的原始记录串（详情/目录请求上下文、书架收藏入库）。 */
export class FqLegadoSearchBook {
  readonly name: string;
  readonly author: string;
  readonly bookUrl: string;
  readonly origin: string;
  readonly coverUrl: string;
  readonly intro: string;
  readonly kind: string;
  readonly lastChapter: string;
  readonly updateTime: string;
  readonly wordCount: string;
  readonly rawJson: string;
  /** 0-10 评分，0 表示未知（从书源原始条目提取，发现页筛选用）。 */
  readonly score: number;
  /** 连载状态：0 完结 / 1 连载 / -1 未知（对齐 FqMediaItem.creationStatus，发现页筛选用）。 */
  readonly creationStatus: number;

  constructor(name: string, author: string, bookUrl: string, origin: string,
    coverUrl: string, intro: string, kind: string, lastChapter: string,
    updateTime: string, wordCount: string, rawJson: string,
    score: number, creationStatus: number) {
    this.name = name;
    this.author = author;
    this.bookUrl = bookUrl;
    this.origin = origin;
    this.coverUrl = coverUrl;
    this.intro = intro;
    this.kind = kind;
    this.lastChapter = lastChapter;
    this.updateTime = updateTime;
    this.wordCount = wordCount;
    this.rawJson = rawJson;
    this.score = score;
    this.creationStatus = creationStatus;
  }
}

/** 评分候选键（书源原始条目常见命名；七猫为字符串 "9.4"）。 */
const FQ_LEGADO_SCORE_KEYS: string[] = ['score', 'rating', 'star', 'grade'];

/** 状态文本候选键（值形如「已完结/连载中」；数字键语义因源而异，不猜数字只认文本）。 */
const FQ_LEGADO_STATUS_TEXT_KEYS: string[] = ['status', 'serialization', 'bookStatus'];

/** 书源原始条目评分（0-10 分制，一位小数；>10 且 ≤100 视为百分制折算，无法解析返回 0）。 */
function fqLegadoRawScore(rawRec: Record<string, Object> | null): number {
  if (rawRec === null) {
    return 0;
  }
  const text: string = fqFirstString(rawRec, FQ_LEGADO_SCORE_KEYS);
  if (text.length === 0) {
    return 0;
  }
  const value: number = Number.parseFloat(text);
  if (Number.isNaN(value) || value <= 0) {
    return 0;
  }
  const score: number = value > 10 ? (value <= 100 ? value / 10 : 0) : value;
  return Math.round(score * 10) / 10;
}

/** 连载状态（0 完结 / 1 连载 / -1 未知）：优先书源原始条目的显式字段（is_over/creationStatus），
 *  再看文本状态键，最后兜底 kind 分类文本里的「完结/连载」标记。 */
function fqLegadoRawStatus(rawRec: Record<string, Object> | null, kind: string): number {
  if (rawRec !== null) {
    // is_over："1"=已完结、"0"=连载中（七猫等源）
    const isOver: string = fqFirstString(rawRec, ['is_over', 'isOver']);
    if (isOver === '1') {
      return 0;
    }
    if (isOver === '0') {
      return 1;
    }
    // creationStatus：0=已完结、1=连载中（番茄系约定；0 会被 fqFirstString 跳过，须直读）
    const creationRaw: Object | undefined = rawRec['creationStatus'] !== undefined
      ? rawRec['creationStatus'] : rawRec['creation_status'];
    const creation: number = fqAsInt(creationRaw, -1);
    if (creation === 0) {
      return 0;
    }
    if (creation === 1) {
      return 1;
    }
    const statusText: string = fqFirstString(rawRec, FQ_LEGADO_STATUS_TEXT_KEYS);
    if (statusText.includes('未完结')) {
      return 1;
    }
    if (statusText.includes('完结')) {
      return 0;
    }
    if (statusText.includes('连载')) {
      return 1;
    }
  }
  if (kind.includes('未完结')) {
    return 1;
  }
  if (kind.includes('完结')) {
    return 0;
  }
  if (kind.includes('连载')) {
    return 1;
  }
  return -1;
}

/** 标签文本拆分为多个标签：兼容英文逗号、中文逗号、顿号、换行、斜杠、竖线、分号分隔
 *  （HTML 书源的 kind/tags 常以换行拼接多标签，如漫画人「热血 \n 冒险 \n 奇幻」），
 *  逐项清洗去空去重，单项长度上限 20，最多 12 个。 */
function fqLegadoSplitTagText(raw: string): string[] {
  const tags: string[] = [];
  const seen: Set<string> = new Set<string>();
  const parts: string[] = raw.split(/[,\n\r，、/|;；]+/);
  for (const part of parts) {
    const text: string = fqLegadoCleanText(part).trim();
    if (text.length > 0 && text.length <= 20 && !seen.has(text)) {
      seen.add(text);
      tags.push(text);
    }
  }
  return tags.length > 12 ? tags.slice(0, 12) : tags;
}

/** 源站原始条目标签候选键（七猫为 ptags 数组）。 */
const FQ_LEGADO_TAG_KEYS: string[] = ['ptags', 'tags', 'labels', 'cats'];

/** 源站原始条目标签（ptags 等键：字符串数组或分隔字符串），清洗去重，上限 12 个。 */
function fqLegadoRawTags(rawRec: Record<string, Object> | null): string[] {
  const tags: string[] = [];
  if (rawRec === null) {
    return tags;
  }
  const seen: Set<string> = new Set<string>();
  for (const key of FQ_LEGADO_TAG_KEYS) {
    const raw: Object | undefined = rawRec[key];
    if (raw === undefined) {
      continue;
    }
    const rows: Object[] | null = fqAsArray(raw);
    if (rows !== null) {
      for (const row of rows) {
        const text: string = typeof row === 'string' ? fqLegadoCleanText(row).trim()
          : (typeof row === 'number' ? row.toString() : '');
        if (text.length > 0 && text.length <= 20 && !seen.has(text)) {
          seen.add(text);
          tags.push(text);
        }
      }
      continue;
    }
    if (typeof raw === 'string') {
      for (const text of fqLegadoSplitTagText(raw)) {
        if (!seen.has(text)) {
          seen.add(text);
          tags.push(text);
        }
      }
    }
  }
  return tags.length > 12 ? tags.slice(0, 12) : tags;
}

/** 换源候选：其他书源搜索命中的同名书籍（携带源信息与搜索条目原始 JSON）。 */
export class FqLegadoSwitchBook {
  readonly sourceUrl: string;
  readonly sourceName: string;
  readonly name: string;
  readonly author: string;
  readonly lastChapter: string;
  readonly bookUrl: string;
  readonly rawJson: string;

  constructor(sourceUrl: string, sourceName: string, name: string, author: string,
    lastChapter: string, bookUrl: string, rawJson: string) {
    this.sourceUrl = sourceUrl;
    this.sourceName = sourceName;
    this.name = name;
    this.author = author;
    this.lastChapter = lastChapter;
    this.bookUrl = bookUrl;
    this.rawJson = rawJson;
  }
}

/** 目录里的一章（BookChapter）；rawJson 为原始记录串（正文请求上下文）。 */
export class FqLegadoChapter {
  readonly title: string;
  readonly url: string;
  readonly index: number;
  readonly tag: string;
  readonly isVip: boolean;
  readonly isPay: boolean;
  readonly isVolume: boolean;
  readonly rawJson: string;

  constructor(title: string, url: string, index: number, tag: string,
    isVip: boolean, isPay: boolean, isVolume: boolean, rawJson: string) {
    this.title = title;
    this.url = url;
    this.index = index;
    this.tag = tag;
    this.isVip = isVip;
    this.isPay = isPay;
    this.isVolume = isVolume;
    this.rawJson = rawJson;
  }
}

/** 目录响应（{chapters:[...]}）。 */
export class FqLegadoToc {
  readonly chapters: FqLegadoChapter[];

  constructor(chapters: FqLegadoChapter[]) {
    this.chapters = chapters;
  }
}

/** 书籍详情（Book，字段按需取用）；rawJson 为后端返回的原始记录串（目录/正文请求上下文）。 */
export class FqLegadoBook {
  readonly name: string;
  readonly author: string;
  readonly bookUrl: string;
  readonly origin: string;
  readonly coverUrl: string;
  readonly tocUrl: string;
  readonly intro: string;
  readonly kind: string;
  readonly lastChapter: string;
  readonly wordCount: string;
  readonly updateTime: string;
  readonly rawJson: string;

  constructor(name: string, author: string, bookUrl: string, origin: string,
    coverUrl: string, tocUrl: string, intro: string, kind: string,
    lastChapter: string, wordCount: string, updateTime: string, rawJson: string) {
    this.name = name;
    this.author = author;
    this.bookUrl = bookUrl;
    this.origin = origin;
    this.coverUrl = coverUrl;
    this.tocUrl = tocUrl;
    this.intro = intro;
    this.kind = kind;
    this.lastChapter = lastChapter;
    this.wordCount = wordCount;
    this.updateTime = updateTime;
    this.rawJson = rawJson;
  }
}

/** 发现页分类项（ExploreKind：title/url/type/action/chars/default/viewName/style）。 */
export class FqLegadoExploreKind {
  readonly title: string;
  readonly url: string;
  readonly kindType: string;
  readonly action: string;
  /** JSON 键 default（保留字，属性名用 defaultFlag）。 */
  readonly defaultFlag: string;
  readonly viewName: string;

  constructor(title: string, url: string, kindType: string, action: string,
    defaultFlag: string, viewName: string) {
    this.title = title;
    this.url = url;
    this.kindType = kindType;
    this.action = action;
    this.defaultFlag = defaultFlag;
    this.viewName = viewName;
  }
}

/** 搜索/发现响应（data = SearchBook[]）→ 条目列表；缺失返回空列表。 */
export function fqParseLegadoSearchBooks(payload: Record<string, Object>): FqLegadoSearchBook[] {
  const books: FqLegadoSearchBook[] = [];
  const rows: Object[] | null = fqAsArray(payload['data']);
  if (rows === null) {
    return books;
  }
  for (const row of rows) {
    const rec: Record<string, Object> | null = fqAsRecord(row);
    if (rec === null) {
      continue;
    }
    const kind: string = fqLegadoCleanText(fqStr(rec, 'kind'));
    // 引擎透传的书源原始条目 JSON（JSON 规则源才有）：评分/连载状态从这里提取
    const engineRaw: string = fqStr(rec, 'rawJson');
    const rawRec: Record<string, Object> | null = engineRaw.length > 0 ? fqParseObject(engineRaw) : null;
    const book: FqLegadoSearchBook = new FqLegadoSearchBook(
      fqStr(rec, 'name'),
      fqStr(rec, 'author'),
      fqStr(rec, 'bookUrl'),
      fqStr(rec, 'origin'),
      fqStr(rec, 'coverUrl'),
      fqLegadoCleanIntro(fqStr(rec, 'intro')),
      kind,
      fqLegadoCleanText(fqStr(rec, 'lastChapter')),
      fqStr(rec, 'updateTime'),
      fqStr(rec, 'wordCount'),
      JSON.stringify(rec),
      fqLegadoRawScore(rawRec),
      fqLegadoRawStatus(rawRec, kind),
    );
    if (book.bookUrl.length === 0) {
      continue;
    }
    books.push(book);
  }
  return books;
}

/** 书籍详情响应（data = Book）→ FqLegadoBook；data 缺失返回空占位。 */
export function fqParseLegadoBook(payload: Record<string, Object>): FqLegadoBook {
  const data: Record<string, Object> | null = fqAsRecord(payload['data']);
  if (data === null) {
    return new FqLegadoBook('', '', '', '', '', '', '', '', '', '', '', '');
  }
  return new FqLegadoBook(
    fqStr(data, 'name'),
    fqStr(data, 'author'),
    fqStr(data, 'bookUrl'),
    fqStr(data, 'origin'),
    fqStr(data, 'coverUrl'),
    fqStr(data, 'tocUrl'),
    fqLegadoCleanIntro(fqStr(data, 'intro')),
    fqLegadoCleanText(fqStr(data, 'kind')),
    fqLegadoCleanText(fqStr(data, 'latestChapterTitle')),
    fqStr(data, 'wordCount'),
    fqStr(data, 'updateTime'),
    JSON.stringify(data),
  );
}

/** 目录响应（data = {chapters:[...]}）→ FqLegadoToc；data 缺失返回空目录。 */
export function fqParseLegadoToc(payload: Record<string, Object>): FqLegadoToc {
  const chapters: FqLegadoChapter[] = [];
  const data: Record<string, Object> | null = fqAsRecord(payload['data']);
  if (data === null) {
    return new FqLegadoToc(chapters);
  }
  const rows: Object[] | null = fqAsArray(data['chapters']);
  if (rows !== null) {
    for (const row of rows) {
      const rec: Record<string, Object> | null = fqAsRecord(row);
      if (rec === null) {
        continue;
      }
      const url: string = fqStr(rec, 'url');
      if (url.length === 0) {
        continue;
      }
      chapters.push(new FqLegadoChapter(
        fqLegadoCleanText(fqStr(rec, 'title')),
        url,
        fqAsInt(rec['index'], 0),
        fqStr(rec, 'tag'),
        fqBool(rec, 'isVip'),
        fqBool(rec, 'isPay'),
        fqBool(rec, 'isVolume'),
        JSON.stringify(rec),
      ));
    }
  }
  return new FqLegadoToc(chapters);
}

/** 发现页分类响应（data = ExploreKind[]）→ 分类列表；缺失返回空列表。 */
export function fqParseLegadoExploreKinds(payload: Record<string, Object>): FqLegadoExploreKind[] {
  const kinds: FqLegadoExploreKind[] = [];
  const rows: Object[] | null = fqAsArray(payload['data']);
  if (rows === null) {
    return kinds;
  }
  for (const row of rows) {
    const rec: Record<string, Object> | null = fqAsRecord(row);
    if (rec === null) {
      continue;
    }
    kinds.push(new FqLegadoExploreKind(
      fqStr(rec, 'title'),
      fqStr(rec, 'url'),
      fqStr(rec, 'type'),
      fqStr(rec, 'action'),
      fqStr(rec, 'default'),
      fqStr(rec, 'viewName'),
    ));
  }
  return kinds;
}

/** 正文响应（data = {content:string}）→ 章节文本；缺失返回空串（调用方按空章报错）。 */
export function fqParseLegadoContent(payload: Record<string, Object>): string {
  const data: Record<string, Object> | null = fqAsRecord(payload['data']);
  if (data === null) {
    return '';
  }
  return fqStr(data, 'content');
}

/** 书源书额外信息：从随行条目 JSON 的嵌套 rawJson 提取的源站字段
 *  （条目 id、标签、评分、连载状态），供详情页作品 ID 行/标签药丸/评分卡/状态展示。 */
export class FqLegadoRawExtras {
  readonly bookId: string;
  readonly tags: string[];
  readonly score: number;
  readonly creationStatus: number;

  constructor(bookId: string, tags: string[], score: number, creationStatus: number) {
    this.bookId = bookId;
    this.tags = tags;
    this.score = score;
    this.creationStatus = creationStatus;
  }
}

/** 书源条目随行 JSON（引擎 SearchBook 行，含嵌套 rawJson）→ 源站额外信息；
 *  无嵌套原始条目（非 JSON 规则源）返回 null。 */
export function fqLegadoRawExtrasOf(bookJson: string): FqLegadoRawExtras | null {
  const rec: Record<string, Object> | null = bookJson.length > 0 ? fqParseObject(bookJson) : null;
  if (rec === null) {
    return null;
  }
  const rawRec: Record<string, Object> | null = fqParseObject(fqStr(rec, 'rawJson'));
  if (rawRec === null) {
    return null;
  }
  const kind: string = fqLegadoCleanText(fqStr(rec, 'kind'));
  return new FqLegadoRawExtras(
    fqFirstString(rawRec, ['id', 'bookId', 'book_id']),
    fqLegadoRawTags(rawRec),
    fqLegadoRawScore(rawRec),
    fqLegadoRawStatus(rawRec, kind),
  );
}

/** 书源条目原始 JSON → 封面地址（详情/搜索条目 coverUrl 为空时的兜底：
 *  常见字段名 cover/pic/image/thumb 等，优先嵌套 rawJson 原始条目）。 */
export function fqLegadoCoverFromRaw(bookJson: string): string {
  const rec: Record<string, Object> | null = bookJson.length > 0 ? fqParseObject(bookJson) : null;
  if (rec === null) {
    return '';
  }
  const rawRec: Record<string, Object> | null = fqParseObject(fqStr(rec, 'rawJson'));
  const keys: string[] = ['cover', 'coverUrl', 'pic', 'picUrl', 'image', 'imageUrl',
    'img', 'imgUrl', 'thumb', 'thumbUrl', 'poster'];
  if (rawRec !== null) {
    const fromRaw: string = fqFirstString(rawRec, keys);
    if (fromRaw.length > 0) {
      return fromRaw;
    }
  }
  return fqFirstString(rec, keys);
}

/** 书源详情 → 统一详情页 FqBookDetail（书源书走番茄详情壳）：
 *  额外信息（随行条目 JSON 提取）优先：作品 ID/评分/状态直接采用，标签优先源站原始
 *  标签（ptags 等），无则按 kind 拆分分类目标签（支持逗号/换行/顿号等分隔，首项作主分类）。 */
export function fqLegadoBookToDetail(book: FqLegadoBook, extras: FqLegadoRawExtras | null): FqBookDetail {
  let tags: string[] = extras !== null ? extras.tags : [];
  if (tags.length === 0 && book.kind.length > 0) {
    tags = fqLegadoSplitTagText(book.kind);
  }
  const scoreText: string = extras !== null && extras.score > 0 ? extras.score.toFixed(1) : '';
  const creationStatus: number = extras !== null ? extras.creationStatus : -1;
  return new FqBookDetail(
    extras !== null ? extras.bookId : '',
    book.name, book.author, book.intro, book.coverUrl,
    tags.length > 0 ? tags[0] : '',
    creationStatus, 0, 0, '', scoreText, tags, false, '', '', '', '');
}

/** legado 目录章节 → 统一目录 FqChapter（itemId 用章节地址；阅读接入后作正文定位键）。 */
export function fqLegadoChaptersToReaderChapters(chapters: FqLegadoChapter[]): FqChapter[] {
  const rows: FqChapter[] = [];
  for (const chapter of chapters) {
    rows.push(new FqChapter(chapter.url, chapter.title));
  }
  return rows;
}
