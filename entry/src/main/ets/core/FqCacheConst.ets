/**
 * 缓存层共用常量（从各 store 逐字相同的本地副本抽公共；
 * FqChapterCacheStore 的 FQ_SAFE_ID 含 ':' 允许 shuqi: 命名空间，为其专属变体，不在此处）。
 */

/** 键/文件名安全字符校验（防路径穿越）。 */
export const FQ_SAFE_ID: RegExp = /^[A-Za-z0-9_-]{1,128}$/;
/** 章节键前缀（音频/漫画章缓存记录键）。 */
export const FQ_CHAPTER_KEY_PREFIX: string = 'ch.';
/** 下载未完成临时文件后缀。 */
export const FQ_PART_SUFFIX: string = '.part';
