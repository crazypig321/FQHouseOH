import { appState } from '../entryability/AppState';
import { FqWindowManager } from './FqWindowManager';

/**
 * 沉浸页（阅读/漫画）系统栏集中仲裁。
 *
 * 背景：阅读页 aboutToAppear 隐藏状态栏、退出时恢复，均为异步 window 调用；
 * 快速「退出→再进入」时，上一实例的在途恢复/延迟书架刷新会落进新一次
 * push 转场（~400ms）中途——沉浸布局下避让区突变会让书架（实时绑 topRect）
 * 在白色加载页下整表跳动/重建，观感像「白页从右侧怼一下/页面左划」，
 * 且随异步时序随机出现。
 *
 * 仲裁规则：
 * - 所有状态栏变更走代际守卫（gRequestSeq），只有最新请求生效，
 *   在途旧请求落地前被新请求作废；
 * - 新沉浸实例进场（aboutToAppear/onShown）fqAcquireImmersiveBar 接管，
 *   作废一切在途状态栏请求并成为持有者；
 * - 旧实例销毁时若已被新实例接管（fqImmersiveBarHeldBy 为 false），
 *   不再恢复状态栏、不再触发延迟书架刷新（新实例离场时会补上）。
 */
let gHolderToken: number = 0;
/** 当前已下发的状态栏可见性（true=显示 / false=沉浸隐藏 / null=未知）：
 *  幂等判重，重复下发同一状态直接跳过（避免退出阅读页时 backpress 与
 *  aboutToDisappear 双写状态栏）。启动时状态栏默认可见。 */
let gSystemBarShown: boolean | null = true;
/** 离页书架刷新定时器句柄（集中持有，供进书点击在 push 前取消）。 */
let gShelfRefreshTimer: number = -1;

/** 新沉浸实例接管：返回持有者令牌（旧实例凭令牌判断是否仍持有仲裁权）。 */
export function fqAcquireImmersiveBar(): number {
  return ++gHolderToken;
}

/** 令牌是否仍持有仲裁权（更新的沉浸实例进场即失去）。 */
export function fqImmersiveBarHeldBy(token: number): boolean {
  return gHolderToken === token;
}

/** 沉浸页状态栏显示/隐藏：幂等（与已下发状态一致直接 resolve）；
 *  不再调用 setWindowSystemBarEnable（系统栏显隐无动画且会改窗口避让区，返回页标题栏/
 *  列表在转场里被推下或跳回）；改为仅切换状态栏内容色透明/正常（FqWindowManager，
 *  enableStatusBarAnimation 系统渐变过渡），窗口避让区恒定不变 → 无布局跳变且渐显渐隐。
 *  返回 Promise 保留给调用方（恢复后执行 pop，语义不变）。 */
export function fqApplyImmersiveSystemBar(show: boolean): Promise<void> {
  if (gSystemBarShown === show) {
    return Promise.resolve();
  }
  gSystemBarShown = show;
  FqWindowManager.setImmersiveStatusBarHidden(!show);
  return Promise.resolve();
}

/** 稳定状态栏避让高（页面顶部布局用）：优先实时 topRect（>0），
 *  否则保留调用方冻结值（阅读页隐藏状态栏期间 topRect 塌 0 不跟随），
 *  再否则回退 maxTopRect（状态栏可见期间的最大避让高）。 */
export function fqStableTopInset(current: number): number {
  if (appState.topRect > 0) {
    return appState.topRect;
  }
  return current > 0 ? current : appState.maxTopRect;
}

/**
 * 调度离页书架刷新（阅读/漫画页退出后延迟触发的 readerProgressVersion）。
 * 定时器句柄集中持有：快速「退出→再进入」时，push 往往要等 pop 转场（~400ms）
 * 结束才真正启动，恰与这枚 400ms 定时器同时点触发——新沉浸实例的令牌接管
 * 与定时器回调谁先执行是次序竞态，令牌守卫挡不住「刷新先跑」；只有进书点击
 * （fqPushBookOrDetail）在 push 前主动取消才能确定性消除书架整表重建
 * 落进新转场中途的问题（观感「白页从右侧怼一下/左划」）。
 */
export function fqSchedulePendingShelfRefresh(delayMs: number, fire: () => void): void {
  fqCancelPendingShelfRefresh();
  gShelfRefreshTimer = setTimeout((): void => {
    gShelfRefreshTimer = -1;
    fire();
  }, delayMs);
}

/** 取消挂起的离页书架刷新（进书点击 push 前调用；下次阅读页退出会重新调度）。 */
export function fqCancelPendingShelfRefresh(): void {
  if (gShelfRefreshTimer >= 0) {
    clearTimeout(gShelfRefreshTimer);
    gShelfRefreshTimer = -1;
  }
}

/** 最近一次沉浸页退出时刻（返回/销毁时记录），供进书点击避让 pop 转场窗口。 */
let gLastImmersiveExitAt: number = 0;

/** 记录沉浸页退出时刻（backpress 与 aboutToDisappear 各记一次，均≈转场起点）。 */
export function fqNoteImmersiveExit(): void {
  gLastImmersiveExitAt = Date.now();
}

/** 距上次沉浸页退出还需等待多少 ms 才越过 pop 转场窗口（0 = 已越过）。
 *  快速「退出→再进书」时新 push 与仍在进行的 pop 转场重叠（旧白页右出未完 +
 *  新白页右入同时进行，书架自左侧渐露），观感「白页怼一下/像从左划入」；
 *  点击 push 前据此延迟到窗口结束即可让两段动画串行。 */
export function fqImmersiveExitDelayMs(windowMs: number): number {
  const remainMs: number = windowMs - (Date.now() - gLastImmersiveExitAt);
  return remainMs > 0 ? remainMs : 0;
}
