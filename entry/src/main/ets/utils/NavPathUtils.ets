import { appState } from '../entryability/AppState';
import { useSidebarLayout } from './BreakpointUtils';

/** 路由操作工具（对齐 musicfreeOH NavPathUtils 模式）。 */
export class NavPathUtils {
  static push(key: string): void {
    // PC 侧边栏布局：页面在内容区 Navigation 内替换栈顶（栈不增长，返回恒回主内容）
    if (useSidebarLayout(appState.WidthBp, appState.windowWidthVp, appState.displayWidthVp)) {
      appState.pageInfos.replacePath({ name: key });
      return;
    }
    appState.pageInfos.pushPathByName(key, false);
  }

  static pop(): void {
    // 第二参为 animated：此前固定 false 导致所有页出栈无转场动画（进入有、退出无）；
    // 恢复默认动画，与 push 出入场对称。
    appState.pageInfos.pop(true);
  }

  /** 替换栈顶进新页（覆盖当前页：返回不回旧页，避免旧页残留状态/进度与新页不一致；
   *  PC 侧边栏布局 push 本就替换栈顶，两布局行为一致）。 */
  static replace(key: string): void {
    appState.pageInfos.replacePathByName(key, false);
  }

  static clear(): void {
    appState.pageInfos.clear(false);
  }
}
