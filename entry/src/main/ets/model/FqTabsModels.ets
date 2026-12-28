/**
 * 底部 Tab 菜单配置（对齐 musicfreeOH TabsModels 模式：
 *  SymbolGlyph 图标 + BottomTabBarStyle，选中色为主题色）。
 * 可见性：fqVisibleTabIndexes 按显示样式 + 短剧页开关 + 书源发现页签开关过滤，
 * 发现页（逻辑下标 5）开启时紧跟首页显示。
 */

import { SymbolGlyphModifier } from '@kit.ArkUI';
import { appState } from '../entryability/AppState';

export interface MenuItem {
  icon: Resource;
  label: string;
}

export function tabBarSymbolOf(item: MenuItem): TabBarSymbol {
  // 仅短剧页「推荐」全屏黑底视频流时未选中图标用浅色，
  // 短剧页其他频道（看剧/漫剧/最近/收藏）及所有其余 Tab 均跟随系统深浅色
  const normalColor: ResourceColor = fqIsDramaDarkSurfaceActive()
    ? '#E6FFFFFF' : $r('sys.color.icon_primary');
  const normal: SymbolGlyphModifier = new SymbolGlyphModifier(item.icon)
    .renderingStrategy(SymbolRenderingStrategy.SINGLE)
    .fontColor([normalColor]);
  const selected: SymbolGlyphModifier = new SymbolGlyphModifier(item.icon)
    .renderingStrategy(SymbolRenderingStrategy.SINGLE)
    .fontColor([appState.accentColor]);
  const symbol: TabBarSymbol = {
    normal: normal,
    selected: selected,
  };
  return symbol;
}

export const MENU_CONFIG: MenuItem[] = [
  { icon: $r('sys.symbol.house_fill_1'), label: '首页' },
  { icon: $r('sys.symbol.template_fill'), label: '短剧' },
  { icon: $r('sys.symbol.bookshelf'), label: '书架' },
  { icon: $r('sys.symbol.person_fill'), label: '我的' },
  { icon: $r('sys.symbol.gearshape_fill'), label: '设置' },
  { icon: $r('sys.symbol.rendering'), label: '发现' },
];

/** 设置 Tab 下标（MENU_CONFIG 第 5 项；我的-应用设置经主 Tab 切换进入）。 */
export const SETTINGS_TAB_INDEX: number = 4;

/** 发现 Tab 逻辑下标（MENU_CONFIG 第 6 项；仅 legadoExploreTabEnabled 开启时可见）。 */
export const EXPLORE_TAB_INDEX: number = 5;

/**
 * 我的、设置页面显示样式下的主 Tab 逻辑下标全量列表（短剧/发现页开关未过滤）：
 * 0 我的含设置入口 → [首页, 短剧, 书架, 我的]；1 设置含我的入口 → [首页, 短剧, 书架, 设置]；
 * 其余 → 全部 5 Tab（不含发现，发现页签由 fqVisibleTabIndexes 按开关单独插入）。
 */
function fqStyleTabIndexes(style: number): number[] {
  if (style === 0) {
    return [0, 1, 2, 3];
  }
  if (style === 1) {
    return [0, 1, 2, 4];
  }
  return [0, 1, 2, 3, 4];
}

/**
 * 当前可见主 Tab 逻辑下标列表：显示样式过滤 + 「启用短剧页」关闭时剔除短剧页（逻辑下标 1）
 *  + 「书源发现页签」开启时在首页后插入发现页（逻辑下标 5）。
 */
export function fqVisibleTabIndexes(style: number): number[] {
  const base: number[] = fqStyleTabIndexes(style);
  const visible: number[] = [];
  for (let index: number = 0; index < base.length; index++) {
    visible.push(base[index]);
    // 发现页签紧跟首页（首页恒在基表首位）
    if (base[index] === 0 && appState.legadoExploreTabEnabled) {
      visible.push(EXPLORE_TAB_INDEX);
    }
  }
  if (appState.dramaPageEnabled) {
    return visible;
  }
  const filtered: number[] = [];
  for (let index: number = 0; index < visible.length; index++) {
    if (visible[index] !== 1) {
      filtered.push(visible[index]);
    }
  }
  return filtered;
}

/** 逻辑下标 → Tabs 实际（物理）下标；样式下不可见时回退 0（首页）。 */
export function fqPhysicalIndexOf(logicalIndex: number, style: number): number {
  const visible: number[] = fqVisibleTabIndexes(style);
  const pos: number = visible.indexOf(logicalIndex);
  return pos >= 0 ? pos : 0;
}

/** 物理（可见列表内位置）→ 逻辑下标；越界回退 0（首页）。 */
export function fqLogicalIndexOf(physicalIndex: number, style: number): number {
  const visible: number[] = fqVisibleTabIndexes(style);
  return visible[physicalIndex] ?? 0;
}

/** 当前物理页签是否对应指定的主 Tab 逻辑下标。 */
export function fqIsMainTabActive(logicalIndex: number): boolean {
  return fqLogicalIndexOf(appState.currTabsIndex, appState.mineSettingsStyle) === logicalIndex;
}

/** 当前主 Tab 是否停在短剧页（短剧页关闭时恒 false）。 */
export function fqIsDramaTabActive(): boolean {
  if (!appState.dramaPageEnabled) {
    return false;
  }
  return fqLogicalIndexOf(appState.currTabsIndex, appState.mineSettingsStyle) === 1;
}

/** 当前是否停在短剧页的深底沉浸视频面（仅短剧 Tab 激活且停在推荐频道 0；
 *  其余频道跟随应用深浅色，底栏与状态栏与其他主 Tab 一致）。 */
export function fqIsDramaDarkSurfaceActive(): boolean {
  return fqIsDramaTabActive() && appState.dramaChannelIndex === 0;
}
