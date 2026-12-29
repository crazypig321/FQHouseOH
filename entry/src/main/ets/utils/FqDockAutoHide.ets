/**
 * 主 Tab 悬浮底栏滚动自动收起状态（对齐 fqapp DockAutoHide 行为）：
 * 主 Tab 页面的主滚动容器在 onDidScroll 时喂入当前纵向偏移与是否触底——继续下滚收起，
 * 往回上滚展开；切 Tab / 回顶等明确动作调 reveal() 强制展开并重置基线。
 * 采用「状态切换锚点 + 最小位移阈值」判定：展开态需向下滚出上次展开锚点阈值才收起，
 * 收起态需向上离开上次收起锚点阈值才展开，避免顶部下拉回弹/触底回弹来回穿越导致底栏频繁显隐。
 * 加载更多期间调 holdExpand()/releaseExpand() 持续抑制展开，切页 Tab 调 reveal(true) 用点击动效展开。
 */

import { hilog } from '@kit.PerformanceAnalysisKit';
import { appState } from '../entryability/AppState';

const FQ_DOCK_LOG_TAG: string = 'FqDockAutoHide';
/** 方向判定最小位移阈值（vp）：过滤惯性回弹与列表重排的细微抖动。 */
const FQ_DOCK_DIR_THRESHOLD: number = 12;
/** 顶部回弹保护带（vp）：接近顶部（含下拉回弹/刷新回弹）一律视为展开区，不到此区间不更新锚点。 */
const FQ_DOCK_TOP_ZONE: number = 28;
/** 收起态上滑展开确认时长（ms）：触底高速度回弹会先大幅上跳再用一帧回落，确认位移持续才展开，避免闪现。 */
const FQ_DOCK_EXPAND_CONFIRM_MS: number = 80;

@ObservedV2
export class FqDockAutoHide {
  /** 悬浮底栏是否已收起（Index @Monitor 驱动 HdsTabs applyHideAnimation / applyShowAnimation）。 */
  @Trace collapsed: boolean = false;
  /** 上一次喂入的纵向偏移（vp）。 */
  private lastOffset: number = 0;
  /** 是否已有基线（切页 / reveal 后下一帧重新建立，避免跨页偏移差误判方向）。 */
  private hasBaseline: boolean = false;
  /** 展开态锚点：上次展开时的偏移（展开期间向上滚动时跟随下移，顶部保护带内不更新）。 */
  private expandedAnchor: number = 0;
  /** 收起态锚点：上次收起时的偏移（收起期间向下滚动时跟随上移；触底回弹时冻结）。 */
  private collapsedAnchor: number = 0;
  /** 展开抑制截止时刻（ms）：加载更多触底时的边缘回弹不应把已收起的底栏弹出来。 */
  private expandSuppressedUntil: number = 0;
  /** 本次收起态展开是否来自切 Tab（Index 选择 CLICK_ANIMATION，避免滚动动效回弹放大底栏）。 */
  private clickRevealPending: boolean = false;
  /** 加载更多期间的展开抑制计数（列表追加/重排期间忽略向上回弹，结束后释放）。 */
  private expandHoldCount: number = 0;
  /** 切页 reveal/重置基线后用户是否已开始滚动（拦截切页收口/延迟展开在用户下滑后再次展开底栏）。 */
  private scrolledAfterReveal: boolean = false;
  /** 收起态上滑展开的确认定时器（-1 无待确认）；滚动反向/回弹时作废，不改变状态。 */
  private expandConfirmTimer: number = -1;
  /** 最近一次喂入的触底标记：确认定时器回调时判断是否仍在触底回弹区间。 */
  private lastAtEnd: boolean = false;

  /** 主滚动容器 onDidScroll 回调喂入当前纵向偏移（vp）与是否触底：下滚收起、上滑展开。 */
  onVerticalOffset(offsetY: number, atEnd: boolean = false): void {
    if (!appState.tabBarFollowScroll) {
      return;
    }
    if (!this.hasBaseline) {
      this.lastOffset = offsetY;
      this.expandedAnchor = offsetY;
      this.collapsedAnchor = offsetY;
      this.hasBaseline = true;
      return;
    }
    const delta: number = offsetY - this.lastOffset;
    if (Math.abs(delta) < 0.01) {
      return;
    }
    this.lastOffset = offsetY;
    this.lastAtEnd = atEnd;
    this.scrolledAfterReveal = true;
    // 顶部保护带（含下拉回弹/刷新回弹）：保持展开，不更新展开锚点，避免回弹穿过 0 反复显隐
    if (offsetY <= FQ_DOCK_TOP_ZONE) {
      if (this.collapsed && this.expandHoldCount === 0 && Date.now() >= this.expandSuppressedUntil) {
        hilog.info(0x0001, FQ_DOCK_LOG_TAG, 'EXPAND-TOP-ZONE offset=%{public}s delta=%{public}s',
          offsetY.toFixed(1), delta.toFixed(1));
        this.collapsed = false;
        this.expandedAnchor = offsetY;
      }
      return;
    }
    if (!this.collapsed) {
      if (delta > 0) {
        if (offsetY >= this.expandedAnchor + FQ_DOCK_DIR_THRESHOLD) {
          hilog.info(0x0001, FQ_DOCK_LOG_TAG,
            'COLLAPSE offset=%{public}s anchor=%{public}s delta=%{public}s atEnd=%{public}s',
            offsetY.toFixed(1), this.expandedAnchor.toFixed(1), delta.toFixed(1),
            atEnd ? 'true' : 'false');
          this.collapsed = true;
          this.collapsedAnchor = offsetY;
        }
      } else if (offsetY < this.expandedAnchor) {
        // 向上滚动（非顶部保护带）跟随下移展开锚点；后续需再向下滚出阈值才收起
        this.expandedAnchor = offsetY;
      }
      return;
    }
    if (delta > 0) {
      // 收起态继续下滚跟随当前偏移为新锚点（触底回弹过冲后回落再下滚，避免锚点停在过冲峰值）；
      // 触底（含回弹过冲）不更新，避免回弹被当作用户上滑
      if (!atEnd) {
        this.collapsedAnchor = offsetY;
      }
      return;
    }
    // 触底（含边缘回弹过冲期间）忽略向上位移，防止底栏被触底回弹误展开
    if (atEnd) {
      hilog.info(0x0001, FQ_DOCK_LOG_TAG,
        'ignore-up-at-end offset=%{public}s delta=%{public}s anchor=%{public}s hold=%{public}d',
        offsetY.toFixed(1), delta.toFixed(1), this.collapsedAnchor.toFixed(1), this.expandHoldCount);
      return;
    }
    if (offsetY <= this.collapsedAnchor - FQ_DOCK_DIR_THRESHOLD) {
      if (this.expandHoldCount > 0 || Date.now() < this.expandSuppressedUntil) {
        hilog.info(0x0001, FQ_DOCK_LOG_TAG,
          'expand-suppressed offset=%{public}s anchor=%{public}s hold=%{public}d suppressMs=%{public}d',
          offsetY.toFixed(1), this.collapsedAnchor.toFixed(1), this.expandHoldCount,
          Math.round(this.expandSuppressedUntil - Date.now()));
        return;
      }
      // 高速触底回弹：先大幅上跳（本应展开）再一帧回落收起，造成底栏闪现。
      // 改为确认位移持续一段时间且期间未反向再真正展开。
      if (this.expandConfirmTimer < 0) {
        hilog.info(0x0001, FQ_DOCK_LOG_TAG,
          'expand-pending offset=%{public}s anchor=%{public}s delta=%{public}s',
          offsetY.toFixed(1), this.collapsedAnchor.toFixed(1), delta.toFixed(1));
        this.expandConfirmTimer = setTimeout((): void => {
          this.expandConfirmTimer = -1;
          if (!this.collapsed || this.lastAtEnd || this.expandHoldCount > 0
            || Date.now() < this.expandSuppressedUntil) {
            return;
          }
          if (this.lastOffset > this.collapsedAnchor - FQ_DOCK_DIR_THRESHOLD) {
            hilog.info(0x0001, FQ_DOCK_LOG_TAG, 'expand-cancelled offset=%{public}s anchor=%{public}s',
              this.lastOffset.toFixed(1), this.collapsedAnchor.toFixed(1));
            return;
          }
          hilog.info(0x0001, FQ_DOCK_LOG_TAG,
            'EXPAND offset=%{public}s anchor=%{public}s confirmed=true',
            this.lastOffset.toFixed(1), this.collapsedAnchor.toFixed(1));
          this.collapsed = false;
          this.expandedAnchor = this.lastOffset;
        }, FQ_DOCK_EXPAND_CONFIRM_MS);
      }
      return;
    }
    if (atEnd || offsetY >= this.collapsedAnchor - 80) {
      hilog.info(0x0001, FQ_DOCK_LOG_TAG,
        'collapsed-up-small offset=%{public}s delta=%{public}s anchor=%{public}s atEnd=%{public}s',
        offsetY.toFixed(1), delta.toFixed(1), this.collapsedAnchor.toFixed(1),
        atEnd ? 'true' : 'false');
    }
  }

  /** 暂时抑制展开（触底加载更多/边缘回弹期间调用，ms 毫秒后恢复）。 */
  suppressExpand(ms: number = 800): void {
    const until: number = Date.now() + ms;
    if (until > this.expandSuppressedUntil) {
      this.expandSuppressedUntil = until;
    }
    hilog.info(0x0001, FQ_DOCK_LOG_TAG, 'suppressExpand ms=%{public}d', ms);
  }

  /** 加载更多期间持续抑制展开（列表追加/上屏期间不让回弹把底栏弹出来）；必须与 releaseExpand 配对。 */
  holdExpand(): void {
    this.expandHoldCount += 1;
  }

  /** 释放一次加载更多展开抑制。 */
  releaseExpand(): void {
    if (this.expandHoldCount > 0) {
      this.expandHoldCount -= 1;
    }
  }

  /** 强制展开（切 Tab / 回顶等明确动作）并重置方向基线。
   *  useClickAnimation=true 时本次收起态展开由切 Tab 触发，Index 用 CLICK_ANIMATION 避免滚动回弹放大。 */
  reveal(useClickAnimation: boolean = false): void {
    const wasCollapsed: boolean = this.collapsed;
    this.clearExpandConfirm();
    this.hasBaseline = false;
    this.expandHoldCount = 0;
    this.scrolledAfterReveal = false;
    if (this.collapsed) {
      if (useClickAnimation) {
        this.clickRevealPending = true;
      }
      this.collapsed = false;
    }
    hilog.info(0x0001, FQ_DOCK_LOG_TAG, 'reveal useClick=%{public}s wasCollapsed=%{public}s',
      useClickAnimation ? 'true' : 'false', wasCollapsed ? 'true' : 'false');
  }

  /** 消费「切 Tab 展开」标记（Index @Monitor 按此选择展开动效）。 */
  consumeClickReveal(): boolean {
    const pending: boolean = this.clickRevealPending;
    this.clickRevealPending = false;
    return pending;
  }

  /** 切页后用户是否已开始滚动（切页收口/延迟展开需跳过，避免下滑中底栏闪现）。 */
  hasScrolledAfterReveal(): boolean {
    return this.scrolledAfterReveal;
  }

  /** 仅重置方向基线/滚动标记，不改变当前收起态。 */
  resetBaseline(): void {
    this.clearExpandConfirm();
    this.hasBaseline = false;
    this.scrolledAfterReveal = false;
    hilog.info(0x0001, FQ_DOCK_LOG_TAG, 'resetBaseline collapsed=%{public}s',
      this.collapsed ? 'true' : 'false');
  }

  /** 仅重置方向基线，保留滚动标记：切页动画中用户已开始滚动时清掉跨页偏移差，避免新页首帧误判闪现。 */
  resetBaselineKeepScroll(): void {
    this.clearExpandConfirm();
    this.hasBaseline = false;
    hilog.info(0x0001, FQ_DOCK_LOG_TAG, 'resetBaselineKeepScroll collapsed=%{public}s',
      this.collapsed ? 'true' : 'false');
  }

  /** 取消待确认的上滑展开定时器。 */
  private clearExpandConfirm(): void {
    if (this.expandConfirmTimer >= 0) {
      clearTimeout(this.expandConfirmTimer);
      this.expandConfirmTimer = -1;
    }
  }
}

export const fqDockAutoHide: FqDockAutoHide = new FqDockAutoHide();
