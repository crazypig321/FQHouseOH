/**
 * 通用格式化工具（跨页共用的纯函数，从各页逐字相同的本地副本抽公共）。
 */

/** mm:ss 播放时间。 */
export function fqFormatClock(seconds: number): string {
  let value: number = seconds;
  if (!Number.isFinite(value) || value < 0) {
    value = 0;
  }
  const total: number = Math.floor(value);
  const minutes: number = Math.floor(total / 60);
  const rest: number = total % 60;
  return `${minutes}:${rest < 10 ? '0' : ''}${rest}`;
}
