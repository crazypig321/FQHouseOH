/**
 * 主窗口系统栏样式与屏幕常亮集中管理器：
 * 1. 状态栏前景色（statusBarContentColor）：按「深色模式 / 路由栈顶深底页 / 主 Tab 深底面」
 *    统一裁决白字或黑字，解决浅色模式下短剧推荐流与播放页黑底导致状态栏隐身，
 *    且离页或切回浅色频道/主 Tab 时自动恢复；
 * 2. 屏幕常亮（setWindowKeepScreenOn）：按 owner 持锁（'drama_feed' / 'player'），
 *    消除 DramaPage 与 PlayerPage 路由切换时互相覆写常亮锁为 false 的竞态；
 *    并支持切回前台、恢复播放与缓冲恢复时强制重申（适配鸿蒙退后台或媒体中断后自动回收常亮锁）。
 */

import { window } from '@kit.ArkUI';
import { common } from '@kit.AbilityKit';
import { appState } from '../entryability/AppState';

export class FqWindowManager {
  private static mainWin: window.Window | null = null;
  private static resolvingWin: boolean = false;
  /** 当前持有屏幕常亮锁的 owner 集合（空集合 = 关闭常亮）。 */
  private static keepScreenOwners: Set<string> = new Set<string>();
  /** 最近一次下发给系统窗口的常亮值（null = 尚未下发）。 */
  private static appliedKeepScreenOn: boolean | null = null;
  /** 主 Tab 当前是否处于深底沉浸面（仅短剧 Tab 激活且停在推荐频道 0）。 */
  private static mainTabDark: boolean = false;
  /** 路由栈顶处于前台可见的深底页 owner 集合（如 'player'）。 */
  private static routeDarkOwners: Set<string> = new Set<string>();
  /** 路由栈顶显式要求深色状态栏图标的浅底页 owner 集合（如漫画页浅色模式）。 */
  private static routeLightOwners: Set<string> = new Set<string>();
  /** 最近一次下发的状态栏前景色（'' = 尚未下发）。 */
  private static appliedStatusBarContentColor: string = '';
  /** 沉浸页隐藏状态栏内容（图标/文字透明）：不切 setWindowSystemBarEnable（会塌避让区），
   *  改透明前景色 + enableStatusBarAnimation 系统渐变过渡，窗口避让区恒定不变。 */
  private static immersiveStatusBarHidden: boolean = false;

  /** EntryAbility 主窗口就绪后立即绑定并冲刷待生效状态。 */
  public static attachWindow(win: window.Window): void {
    FqWindowManager.mainWin = win;
    FqWindowManager.appliedKeepScreenOn = null;
    FqWindowManager.appliedStatusBarContentColor = '';
    FqWindowManager.flushKeepScreenOn(true);
    FqWindowManager.flushStatusBarColor(true);
  }

  /** 按 owner 设置屏幕常亮：仅在所有 owner 均释放时关闭，避免跨页互踩。 */
  public static setKeepScreenOn(owner: string, on: boolean, forceReassert: boolean = false): void {
    if (on) {
      FqWindowManager.keepScreenOwners.add(owner);
    } else {
      FqWindowManager.keepScreenOwners.delete(owner);
    }
    FqWindowManager.flushKeepScreenOn(forceReassert);
  }

  /** 当前仍有播放 owner 持锁时强制向系统重申常亮（切回前台 / 续播 / 缓冲恢复调用）。 */
  public static reassertKeepScreenOn(): void {
    if (FqWindowManager.keepScreenOwners.size > 0) {
      FqWindowManager.flushKeepScreenOn(true);
    }
  }

  /** 更新主 Tab 深底面标记，立即重算状态栏前景色。 */
  public static setMainTabDark(dark: boolean): void {
    FqWindowManager.mainTabDark = dark;
    FqWindowManager.flushStatusBarColor(false);
  }

  /** 更新路由深底页 owner（PlayerPage onShown 置 true，onHidden/离页置 false）。 */
  public static setRouteDarkStatusBar(owner: string, dark: boolean): void {
    if (dark) {
      FqWindowManager.routeDarkOwners.add(owner);
    } else {
      FqWindowManager.routeDarkOwners.delete(owner);
    }
    FqWindowManager.flushStatusBarColor(false);
  }

  /** 更新路由浅底页 owner（漫画页浅色模式置 true 强制深色图标，离页置 false）。 */
  public static setRouteLightStatusBar(owner: string, light: boolean): void {
    if (light) {
      FqWindowManager.routeLightOwners.add(owner);
    } else {
      FqWindowManager.routeLightOwners.delete(owner);
    }
    FqWindowManager.flushStatusBarColor(false);
  }

  /** 重算并同步状态栏前景色（深浅模式切换 / 路由显隐 / 回前台调用）。 */
  public static syncStatusBarColor(force: boolean = false): void {
    FqWindowManager.flushStatusBarColor(force);
  }

  /** 沉浸页隐藏/恢复状态栏内容：true = 内容色透明（视觉隐藏，避让区保留）；false = 恢复正常前景色。
   *  切换走 setWindowSystemBarProperties（enableStatusBarAnimation 已开），系统渐变过渡，
   *  不触发 avoidAreaChange，返回页标题栏与列表不会跳变。 */
  public static setImmersiveStatusBarHidden(hidden: boolean): void {
    if (FqWindowManager.immersiveStatusBarHidden === hidden) {
      return;
    }
    FqWindowManager.immersiveStatusBarHidden = hidden;
    FqWindowManager.flushStatusBarColor(false);
  }

  /** 兜底获取主窗口（attachWindow 之前被早调用时异步补齐并冲刷）。 */
  private static ensureWindow(): window.Window | null {
    if (FqWindowManager.mainWin !== null) {
      return FqWindowManager.mainWin;
    }
    if (FqWindowManager.resolvingWin) {
      return null;
    }
    const context: common.UIAbilityContext | null = appState.abilityContext;
    if (context === null) {
      return null;
    }
    FqWindowManager.resolvingWin = true;
    window.getLastWindow(context).then((win: window.Window): void => {
      FqWindowManager.resolvingWin = false;
      if (FqWindowManager.mainWin === null) {
        FqWindowManager.attachWindow(win);
      }
    }).catch((): void => {
      FqWindowManager.resolvingWin = false;
    });
    return null;
  }

  private static flushKeepScreenOn(force: boolean): void {
    const win: window.Window | null = FqWindowManager.ensureWindow();
    if (win === null) {
      return;
    }
    const desired: boolean = FqWindowManager.keepScreenOwners.size > 0;
    if (!force && FqWindowManager.appliedKeepScreenOn === desired) {
      return;
    }
    FqWindowManager.appliedKeepScreenOn = desired;
    win.setWindowKeepScreenOn(desired).catch((): void => {
      // 下发失败复位缓存，允许后续重试
      FqWindowManager.appliedKeepScreenOn = null;
    });
  }

  private static shouldUseLightStatusBarContent(): boolean {
    if (FqWindowManager.routeLightOwners.size > 0) {
      return false;
    }
    if (appState.isDark) {
      return true;
    }
    if (appState.pageInfos.size() > 0) {
      return FqWindowManager.routeDarkOwners.size > 0;
    }
    return FqWindowManager.mainTabDark;
  }

  private static flushStatusBarColor(force: boolean): void {
    const win: window.Window | null = FqWindowManager.ensureWindow();
    if (win === null) {
      return;
    }
    const contentColor: string = FqWindowManager.immersiveStatusBarHidden
      ? '#00000000'
      : (FqWindowManager.shouldUseLightStatusBarContent() ? '#FFFFFF' : '#000000');
    if (!force && FqWindowManager.appliedStatusBarContentColor === contentColor) {
      return;
    }
    FqWindowManager.appliedStatusBarContentColor = contentColor;
    const props: window.SystemBarProperties = {
      statusBarContentColor: contentColor,
      enableStatusBarAnimation: true,
    };
    win.setWindowSystemBarProperties(props).catch((): void => {
      // 自由窗口/不支持设备静默忽略，复位缓存以便切回全屏后重试
      FqWindowManager.appliedStatusBarContentColor = '';
    });
  }
}
