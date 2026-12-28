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

/** 环境光强度（lux）→ 亮度百分比（15-100，按对数曲线映射）。 */
export function fqAmbientLuxToBrightnessPercent(lux: number): number {
  const rawLux: number = typeof lux === 'number' && Number.isFinite(lux) && lux > 0 ? lux : 1;
  const clamped: number = Math.min(1000, Math.max(1, rawLux));
  const ratio: number = Math.log(clamped) / Math.log(1000);
  return Math.min(100, Math.max(15, Math.round(15 + ratio * 85)));
}
