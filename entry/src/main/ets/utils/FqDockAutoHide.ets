/**
 * 主 Tab 悬浮底栏滚动自动收起状态（对齐 fqapp DockAutoHide 行为）：
 * 主 Tab 页面的主滚动容器在 onDidScroll 时喂入当前纵向偏移与是否触底——继续下滚收起，
 * 往回上滚展开；切 Tab / 回顶等明确动作调 reveal() 强制展开并重置基线。
 * 采用「状态切换锚点 + 最小位移阈值」判定：展开态需向下滚出上次展开锚点阈值才收起，
 * 收起态需向上离开上次收起锚点阈值才展开，避免顶部下拉回弹/触底回弹来回穿越导致底栏频繁显隐。
 * 加载更多期间调 holdExpand()/releaseExpand() 持续抑制展开，切页 Tab 调 reveal(true) 用点击动效展开。
 */

/** 方向判定最小位移阈值（vp）：过滤惯性回弹与列表重排的细微抖动。 */
const FQ_DOCK_DIR_THRESHOLD: number = 12;
/** 顶部回弹保护带（vp）：接近顶部（含下拉回弹/刷新回弹）一律视为展开区，不到此区间不更新锚点。 */
const FQ_DOCK_TOP_ZONE: number = 28;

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

  /** 主滚动容器 onDidScroll 回调喂入当前纵向偏移（vp）与是否触底：下滚收起、上滑展开。 */
  onVerticalOffset(offsetY: number, atEnd: boolean = false): void {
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
    // 顶部保护带（含下拉回弹/刷新回弹）：保持展开，不更新展开锚点，避免回弹穿过 0 反复显隐
    if (offsetY <= FQ_DOCK_TOP_ZONE) {
      if (this.collapsed && this.expandHoldCount === 0 && Date.now() >= this.expandSuppressedUntil) {
        this.collapsed = false;
        this.expandedAnchor = offsetY;
      }
      return;
    }
    if (!this.collapsed) {
      if (delta > 0) {
        if (offsetY >= this.expandedAnchor + FQ_DOCK_DIR_THRESHOLD) {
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
      // 收起态继续下滚跟随上移锚点；触底（含回弹过冲）不更新，避免回弹被当作用户上滑
      if (!atEnd && offsetY > this.collapsedAnchor) {
        this.collapsedAnchor = offsetY;
      }
      return;
    }
    if (offsetY <= this.collapsedAnchor - FQ_DOCK_DIR_THRESHOLD) {
      if (this.expandHoldCount > 0 || Date.now() < this.expandSuppressedUntil) {
        return;
      }
      this.collapsed = false;
      this.expandedAnchor = offsetY;
    }
  }

  /** 暂时抑制展开（触底加载更多/边缘回弹期间调用，ms 毫秒后恢复）。 */
  suppressExpand(ms: number = 800): void {
    const until: number = Date.now() + ms;
    if (until > this.expandSuppressedUntil) {
      this.expandSuppressedUntil = until;
    }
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
    this.hasBaseline = false;
    this.expandHoldCount = 0;
    if (this.collapsed) {
      if (useClickAnimation) {
        this.clickRevealPending = true;
      }
      this.collapsed = false;
    }
  }

  /** 消费「切 Tab 展开」标记（Index @Monitor 按此选择展开动效）。 */
  consumeClickReveal(): boolean {
    const pending: boolean = this.clickRevealPending;
    this.clickRevealPending = false;
    return pending;
  }
}

export const fqDockAutoHide: FqDockAutoHide = new FqDockAutoHide();
