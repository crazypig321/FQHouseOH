/**
 * hg源内联取流共用常量（推荐页内联 DramaPage 与播放页 PlayerPage 共用，
 * 原两处本地副本注释互指「与播放页共用/同值」，抽公共防漂移）。
 */

/** 边看边缓存日志标签。 */
export const FQ_AUTO_CACHE_LOG_TAG: string = 'FqAutoCache';
/** 红果内联取流连续降级上限（达到后本场不再尝试红果取流，直接走番茄源）。 */
export const FQ_HONGGUO_STREAM_FALLBACK_MAX: number = 3;
