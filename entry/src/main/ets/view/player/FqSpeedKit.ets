/**
 * 播放倍速档位与深色面板配色（播放页 / 听视频页 / 播放·弹幕设置面板共用，
 * 从原三处逐字相同的本地副本抽公共：PlayerPage / ListenVideoPage / 两个设置面板）。
 */

/** 播放设置倍速档位（0.5-2.0 步进 0.25 + 2.5× / 2.75× / 3×）。 */
export const FQ_SPEED_STEPS: number[] = [0.5, 0.75, 1.0, 1.25, 1.5, 1.75, 2.0, 2.5, 2.75, 3.0];
/** 倍速滑杆值 = 档位下标（0..N-1 步进 1；非均匀倍速经下标映射）。 */
export const FQ_SPEED_SLIDER_MAX: number = FQ_SPEED_STEPS.length - 1;
/** 档位命中容差（±；档位标识高亮判定）。 */
export const FQ_SPEED_MATCH_TOLERANCE: number = 0.125;
/** 深色宿主卡片底。 */
export const FQ_DARK_CARD_BG: string = '#26FFFFFF';
/** 深色宿主分隔线。 */
export const FQ_DARK_DIVIDER: string = '#1FFFFFFF';
/** 深色宿主滑杆轨道。 */
export const FQ_DARK_TRACK: string = '#33FFFFFF';
/** 深色宿主次级文本。 */
export const FQ_DARK_TERTIARY_TEXT: string = '#99FFFFFF';

/** 倍速滑杆断点值（0.5 → 2.0 步进 0.25 + 2.5× / 2.75× / 3×）。 */
export function fqSpeedSteps(): number[] {
  return FQ_SPEED_STEPS;
}

/** 倍速值最近档位下标（档外值钳到最近档；滑杆取值用）。 */
export function fqSpeedIndexOf(value: number): number {
  let best: number = 0;
  let bestDiff: number = Number.MAX_VALUE;
  for (let i: number = 0; i < FQ_SPEED_STEPS.length; i++) {
    const diff: number = Math.abs(FQ_SPEED_STEPS[i] - value);
    if (diff < bestDiff) {
      bestDiff = diff;
      best = i;
    }
  }
  return best;
}

/** 倍速断点显示文案（去尾零，如 0.75× / 1× / 1.5×）。 */
export function fqSpeedStepLabel(step: number): string {
  const rounded: number = Math.round(step * 100) / 100;
  return `${rounded}×`;
}
