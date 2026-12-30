/**
 * DeepSeek 网页反代的后台长时任务（dataTransfer）：
 * - 服务启动时申请，让应用退到后台/切到其他应用后进程不被挂起，
 *   隐藏 Web 宿主与本地 TCP 服务可继续工作；
 * - 服务停止时释放；申请失败不影响前台使用。
 */

import { common, wantAgent, WantAgent } from '@kit.AbilityKit';
import { backgroundTaskManager } from '@kit.BackgroundTasksKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';

const TAG: string = 'FqDeepSeekBgTask';

export class FqDeepSeekBgTask {
  private static applied: boolean = false;
  private static context: common.UIAbilityContext | null = null;

  public static acquire(context: common.UIAbilityContext): void {
    if (FqDeepSeekBgTask.applied) {
      return;
    }
    FqDeepSeekBgTask.applied = true;
    FqDeepSeekBgTask.context = context;
    const info: wantAgent.WantAgentInfo = {
      wants: [{
        bundleName: context.abilityInfo.bundleName,
        abilityName: context.abilityInfo.name,
      }],
      operationType: wantAgent.OperationType.START_ABILITY,
      requestCode: 0,
    };
    wantAgent.getWantAgent(info)
      .then((agent: WantAgent): void => {
        backgroundTaskManager.startBackgroundRunning(context, ['dataTransfer'], agent)
          .then((): void => {
            hilog.info(0x0001, TAG, 'background dataTransfer task started');
          })
          .catch((error: BusinessError): void => {
            if (error.code === 9800005) {
              // 应用已持有同类长时任务：视为已持有
              return;
            }
            FqDeepSeekBgTask.applied = false;
            hilog.warn(0x0001, TAG, `startBackgroundRunning failed: ${error.message}`);
          });
      })
      .catch((error: BusinessError): void => {
        FqDeepSeekBgTask.applied = false;
        hilog.warn(0x0001, TAG, `getWantAgent failed: ${error.message}`);
      });
  }

  public static release(): void {
    if (!FqDeepSeekBgTask.applied) {
      return;
    }
    FqDeepSeekBgTask.applied = false;
    const context: common.UIAbilityContext | null = FqDeepSeekBgTask.context;
    FqDeepSeekBgTask.context = null;
    if (context === null) {
      return;
    }
    backgroundTaskManager.stopBackgroundRunning(context).catch((_error: BusinessError): void => {
      // 已停止时忽略
    });
  }
}
