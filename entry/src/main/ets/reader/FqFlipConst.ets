/**
 * 仿真/平移翻页共用判定常量（FqComicFlip / FqReaderFlip 共用，
 * 从原两处逐字相同的本地副本抽公共）。
 */

/** 平移模式：松手完成动画时长（ms）。 */
export const FQ_FLIP_SETTLE_DURATION: number = 260;
/** 平移模式：回弹时长（ms）。 */
export const FQ_FLIP_BACK_DURATION: number = 220;
/** 松手翻页判定：位移超过页宽比例。 */
export const FQ_FLIP_DISTANCE_RATIO: number = 1 / 3;
/** 松手翻页判定：横向速度阈值（vp/s）。 */
export const FQ_FLIP_VELOCITY_VPS: number = 600;
/** 仿真自动翻页定时器周期（ms，对齐示例 TIMER_DURATION）。 */
export const FQ_SIM_TIMER_MS: number = 8.3;
/** 仿真后退式每 tick 折点横移步长（px，对齐示例 FLIP_X_DIFF）。 */
export const FQ_SIM_BACK_STEP_PX: number = 100;
/** 仿真前进式收敛份数（对齐示例 DISTANCE_FRACTION）。 */
export const FQ_SIM_SETTLE_DIV: number = 20;
