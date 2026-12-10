/**
 * 页面级共用布局/配色常量（从各页逐字相同的本地副本抽公共；
 * 各页语义不同的偏移（如 HomePage 的 FQ_HOME_TOP_INSET 含搜索插槽 176）保持各自本地定义）。
 */

/** 标题栏高度（列表内容起始偏移避让用）。 */
export const FQ_TITLE_BAR_INSET: number = 56;
/** 行内分割线左右避让：左侧行 padding 14 + 图标块 34 + 间距 12，右侧对称一致。 */
export const FQ_ROW_DIVIDER_INSET: number = 60;
/** 危险操作（清空/删除）文字色。 */
export const FQ_DANGER_TINT: string = '#FFF43F5E';
