/**
 * 缓存层共用常量（从各 store 逐字相同的本地副本抽公共；
 * FqChapterCacheStore 的 FQ_SAFE_ID 含 ':' 允许 shuqi: 命名空间，为其专属变体，不在此处）。
 */

/** 键/文件名安全字符校验（防路径穿越）。 */
export const FQ_SAFE_ID: RegExp = /^[A-Za-z0-9_-]{1,128}$/;

/** 任意 id → 文件/键安全 id：安全字符（FQ_SAFE_ID）原样返回；其余（书源章节 URL 等）
 *  用确定性双哈希 + 长度（跨进程稳定、防路径穿越与超长文件名）。 */
export function fqSafeCacheId(rawId: string): string {
  if (FQ_SAFE_ID.test(rawId)) {
    return rawId;
  }
  let h1: number = 5381;
  let h2: number = 0x811c9dc5;
  for (let i: number = 0; i < rawId.length; i++) {
    const c: number = rawId.charCodeAt(i);
    h1 = ((h1 << 5) + h1 + c) | 0;
    h2 = ((h2 ^ c) * 16777619) >>> 0;
  }
  return `u_${(h1 >>> 0).toString(16)}_${h2.toString(16)}_${rawId.length}`;
}
/** 章节键前缀（音频/漫画章缓存记录键）。 */
export const FQ_CHAPTER_KEY_PREFIX: string = 'ch.';
/** 下载未完成临时文件后缀。 */
export const FQ_PART_SUFFIX: string = '.part';
