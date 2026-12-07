import { window } from '@kit.ArkUI';
import { common } from '@kit.AbilityKit';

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
let gRequestSeq: number = 0;
let gHolderToken: number = 0;

/** 新沉浸实例接管：作废全部在途状态栏请求，返回持有者令牌。 */
export function fqAcquireImmersiveBar(): number {
  gRequestSeq++;
  return ++gHolderToken;
}

/** 令牌是否仍持有仲裁权（更新的沉浸实例进场即失去）。 */
export function fqImmersiveBarHeldBy(token: number): boolean {
  return gHolderToken === token;
}

/** 代际守卫的状态栏显示/隐藏：窗口调用落地前被更新请求作废则丢弃。 */
export function fqApplyImmersiveSystemBar(context: common.UIAbilityContext, show: boolean): void {
  const seq: number = ++gRequestSeq;
  window.getLastWindow(context).then((win: window.Window): void => {
    if (seq !== gRequestSeq) {
      return;
    }
    if (show) {
      win.setWindowSystemBarEnable(['status', 'navigation']);
    } else {
      win.setWindowSystemBarEnable(['navigation']);
    }
  }).catch((): void => {
  });
}
