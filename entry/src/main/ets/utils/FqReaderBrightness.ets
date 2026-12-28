/**
 * 阅读页 / 漫画阅读页亮度辅助：
 * - 读取当前屏幕实际亮度条位置（API 26 display.getBrightnessInfo）；
 * - 环境光强度（lux）→ 窗口亮度百分比映射（对数曲线，暗处不刺眼、亮处够清晰）。
 */

import { display } from '@kit.ArkUI';

/** 当前屏幕实际亮度百分比（0-100）；接口不可用/异常回退 50。 */
export function fqCurrentScreenBrightnessPercent(): number {
  try {
    const info: display.BrightnessInfo = display.getBrightnessInfo(0);
    const position: number = info.brightnessPosition ?? 0;
    if (typeof position === 'number' && Number.isFinite(position) && position > 0) {
      return Math.min(100, Math.max(1, Math.round(position * 100)));
    }
  } catch (error) {
    // 设备/系统不支持时回退默认中值
  }
  return 50;
}

/** 环境光强度（lux）→ 亮度百分比（1-100，低照度段压暗，夜间 0-1 lux 可降至 1%-4%）。 */
export function fqAmbientLuxToBrightnessPercent(lux: number): number {
  const rawLux: number = typeof lux === 'number' && Number.isFinite(lux) && lux > 0 ? lux : 0;
  const clamped: number = Math.min(1000, Math.max(0, rawLux));
  const ratio: number = Math.log(clamped + 1) / Math.log(1001);
  const shaped: number = Math.pow(ratio, 1.6);
  return Math.min(100, Math.max(1, Math.round(1 + shaped * 99)));
}
