/**
 * 章内查找（阅读页标题栏查找框）：
 * - fqFindParagraphHits：本章段落大小写不敏感、不重叠匹配（跳过首段章题），命中上限保护；
 * - fqFindLineSegments：行/段子串按对话高亮区间 + 查找命中区间联合分段，
 *   与 Span 子串切割同一坐标系（段内 UTF-16 code unit，start 含 / end 不含）。
 */

import { FqDialogueRange } from './FqDialogue';

/** 一处匹配：段下标 + 段内起止坐标。 */
export class FqFindHit {
  readonly paraIndex: number;
  readonly start: number;
  readonly end: number;

  constructor(paraIndex: number, start: number, end: number) {
    this.paraIndex = paraIndex;
    this.start = start;
    this.end = end;
  }
}

/** 查找结果（命中清单 + 是否触达上限截断）。 */
export class FqFindOutcome {
  readonly hits: FqFindHit[];
  readonly truncated: boolean;

  constructor(hits: FqFindHit[], truncated: boolean) {
    this.hits = hits;
    this.truncated = truncated;
  }
}

/** 渲染用高亮区间：段下标 + 段内起止 + 是否为当前选中命中。 */
export class FqFindRange {
  readonly paraIndex: number;
  readonly start: number;
  readonly end: number;
  readonly current: boolean;

  constructor(paraIndex: number, start: number, end: number, current: boolean) {
    this.paraIndex = paraIndex;
    this.start = start;
    this.end = end;
    this.current = current;
  }
}

/** 联合分段结果：对话高亮 + 查找命中（current=true 为当前选中一处）。 */
export class FqFindSegment {
  readonly text: string;
  readonly dialogue: boolean;
  readonly find: boolean;
  readonly current: boolean;

  constructor(text: string, dialogue: boolean, find: boolean, current: boolean) {
    this.text = text;
    this.dialogue = dialogue;
    this.find = find;
    this.current = current;
  }
}

/** 本章段落查找（大小写不敏感、不重叠、跳过首段章题；命中达到 maxHits 截断）。 */
export function fqFindParagraphHits(paragraphs: string[], query: string,
  maxHits: number): FqFindOutcome {
  const hits: FqFindHit[] = [];
  const needle: string = query.toLowerCase();
  if (needle.length === 0 || maxHits <= 0) {
    return new FqFindOutcome(hits, false);
  }
  for (let p: number = 1; p < paragraphs.length; p++) {
    const haystack: string = paragraphs[p].toLowerCase();
    let from: number = 0;
    while (from <= haystack.length - needle.length) {
      const at: number = haystack.indexOf(needle, from);
      if (at < 0) {
        break;
      }
      if (hits.length >= maxHits) {
        return new FqFindOutcome(hits, true);
      }
      hits.push(new FqFindHit(p, at, at + needle.length));
      from = at + needle.length;
    }
  }
  return new FqFindOutcome(hits, false);
}

function clampOffset(value: number, min: number, max: number): number {
  return Math.min(Math.max(value, min), max);
}

/**
 * 行/段子串联合分段：text 为段内可见子串（起于 baseOffset，UTF-16 code unit）。
 * dialogueRanges 为段内对话区间；findRanges 为章级查找区间（按 paraIndex 过滤）。
 * 无任何区间交集时返回单个普通段（dialogue/find=false）。
 */
export function fqFindLineSegments(text: string, baseOffset: number, paraIndex: number,
  dialogueRanges: FqDialogueRange[], findRanges: FqFindRange[]): FqFindSegment[] {
  const textEnd: number = baseOffset + text.length;
  const cuts: number[] = [0, text.length];
  for (const r of dialogueRanges) {
    if (r.end <= baseOffset || r.start >= textEnd) {
      continue;
    }
    cuts.push(clampOffset(r.start - baseOffset, 0, text.length));
    cuts.push(clampOffset(r.end - baseOffset, 0, text.length));
  }
  for (const r of findRanges) {
    if (r.paraIndex !== paraIndex || r.end <= baseOffset || r.start >= textEnd) {
      continue;
    }
    cuts.push(clampOffset(r.start - baseOffset, 0, text.length));
    cuts.push(clampOffset(r.end - baseOffset, 0, text.length));
  }
  cuts.sort((a: number, b: number): number => a - b);
  const segments: FqFindSegment[] = [];
  for (let i: number = 0; i + 1 < cuts.length; i++) {
    const from: number = cuts[i];
    const to: number = cuts[i + 1];
    if (to <= from) {
      continue;
    }
    const globalStart: number = baseOffset + from;
    let dialogue: boolean = false;
    for (const r of dialogueRanges) {
      if (r.start <= globalStart && globalStart < r.end) {
        dialogue = true;
        break;
      }
    }
    let find: boolean = false;
    let current: boolean = false;
    for (const r of findRanges) {
      if (r.paraIndex === paraIndex && r.start <= globalStart && globalStart < r.end) {
        find = true;
        if (r.current) {
          current = true;
        }
      }
    }
    segments.push(new FqFindSegment(text.substring(from, to), dialogue, find, current));
  }
  if (segments.length === 0) {
    segments.push(new FqFindSegment(text, false, false, false));
  }
  return segments;
}
