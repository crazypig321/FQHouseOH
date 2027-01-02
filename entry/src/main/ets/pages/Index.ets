/**
 * 应用主入口（对齐 musicfreeOH Index 大框架）：
 * HdsNavigation + HdsTabs 悬浮底栏（barOverlap + barFloatingStyle），
 * 二级页经 .navDestination 集中页表路由。
 */

import { HdsAnimationMode, HdsNavigation, HdsNavigationTitleMode, HdsTabs, HdsTabsBackgroundStyle, HdsTabsController } from '@kit.UIDesignKit';
import { CustomContentDialog } from '@kit.ArkUI';
import { bundleManager, common } from '@kit.AbilityKit';
import { AppState, appState } from '../entryability/AppState';
import { MainTabPagesBuilder, PageMapBuilder } from '../view/FqAppPages';
import { DialogManager } from '../utils/DialogUtils';
import { ReaderSettingsDialog } from '../view/dialog/ReaderSettingsDialog';
import { ReaderThemeEditorContent } from '../view/dialog/ReaderThemeEditorContent';
import { ParagraphCommentSettingsDialogContent } from '../view/dialog/ParagraphCommentSettingsDialogContent';
import { AutoPageTurnSettingsDialogContent } from '../view/dialog/AutoPageTurnSettingsDialogContent';
import { FqReaderSettingsHandler, fqReaderSettingsBus } from '../core/FqReaderSettingsBus';
import { FqComicSettingsHandler, fqComicSettingsBus } from '../core/FqComicSettingsBus';
import { ComicSettingsDialogContent } from '../view/dialog/ComicSettingsDialogContent';
import { WebDavBackupListDialogContent } from '../view/dialog/WebDavBackupListDialogContent';
import { WebDavBackupCountDialogContent } from '../view/dialog/WebDavBackupCountDialogContent';
import { ChapterCacheLimitDialogContent } from '../view/dialog/ChapterCacheLimitDialogContent';
import { GroupNameDialogContent } from '../view/dialog/GroupNameDialogContent';
import { GroupPasswordDialogContent } from '../view/dialog/GroupPasswordDialogContent';
import { SortJumpDialogContent } from '../view/dialog/SortJumpDialogContent';
import { HomeCategoryDialogContent } from '../view/dialog/HomeCategoryDialogContent';
import { LegadoExploreCategoryContent } from '../view/dialog/LegadoExploreCategoryContent';
import { LegadoExploreSourceContent } from '../view/dialog/LegadoExploreSourceContent';
import { LegadoSourceGroupContent } from '../view/dialog/LegadoSourceGroupContent';
import { LegadoSourcesIntroContent } from '../view/dialog/LegadoSourcesIntroContent';
import { DisclaimerDialogContent } from '../view/dialog/DisclaimerDialogContent';
import { HongguoQrDialogContent } from '../view/dialog/HongguoQrDialogContent';
import { HongguoSmsLoginDialogContent } from '../view/dialog/HongguoSmsLoginDialogContent';
import { TtsImportDialogContent } from '../view/dialog/TtsImportDialogContent';
import { TtsNetImportDialogContent } from '../view/dialog/TtsNetImportDialogContent';
import { TtsTokenDialogContent } from '../view/dialog/TtsTokenDialogContent';
import { TextFieldDialogContent } from '../view/dialog/TextFieldDialogContent';
import { TextAreaDialogContent } from '../view/dialog/TextAreaDialogContent';
import { FqPlaybackBall } from '../view/FqPlaybackBall';
import { FqSheetOptions } from '../view/sheet/CommonSheet';
import { FqChangelogSheet } from '../view/sheet/FqChangelogSheet';
import { FqGroupPickSheet } from '../view/sheet/FqGroupPickSheet';
import { FqShelfAdd, fqShelfPickBus } from '../utils/FqShelfAdd';
import { FqAppSettingsStore, FQ_MINE_STYLE_MINE_WITH_SETTINGS } from '../core/FqAppSettingsStore';
import { FqReaderStore } from '../core/FqReaderStore';
import { FqDockAutoHide, fqDockAutoHide } from '../utils/FqDockAutoHide';
import { useSidebarLayout } from '../utils/BreakpointUtils';
import { PcMainLayout } from '../view/pcUI/PcMainLayout';
import { FqContinueKit } from '../utils/continue/FqContinueKit';
import { FqShareKit } from '../utils/share/FqShareKit';
import { fqPhysicalIndexOf, fqVisibleTabIndexes, fqIsDramaDarkSurfaceActive } from '../model/FqTabsModels';
import { FqWindowManager } from '../utils/FqWindowManager';
import { FQColorPicker } from '../view/dialog/FQColorPicker';

@Entry
@ComponentV2
struct Index {
  private tabsController: HdsTabsController = new HdsTabsController();
  /** PC 侧边栏布局内容区 Tabs 控制器（barHeight 0 仅保活页面，切换经 PcSideBar） */
  private sideTabsController: TabsController = new TabsController();

  @Local appStateUse: AppState = appState
  /** 主 Tab 悬浮底栏滚动收起状态（@Local 持有 @ObservedV2 单例，@Monitor 才能绑定路径）。 */
  @Local dockAutoHide: FqDockAutoHide = fqDockAutoHide
  /** 最近一次触发底栏滚动收/展动画的时刻（ms）：切 Tab 落在动画窗口内时用点击动效收口，避免新页底栏显示不全。 */
  private dockAnimAt: number = 0
  /** 切 Tab 后底栏收口重试定时器：HDS 滚动动画中途切页会停在半展开，动画结束后补一次点击展开兜底。 */
  private dockSettleTimer: number = -1
  /** 收起态切页延迟展开定时器：用户切页后马上下滑时取消展开，避免底栏闪现一下又消失。 */
  private dockRevealDelayTimer: number = -1

  /** 首次启动 / 版本升级后自动弹出的更新日志半模态。 */
  @Local showChangelogSheet: boolean = false
  /** 当前包版本号（更新日志 sheet 默认展开版本）。 */
  @Local appVersionName: string = ''
  /** 主 Tab 绑定下标（HdsTabs index 参数）：冷启动取「启动默认展示页」设置；
   *  之后仅在 onChange（切换动画完成后）同步为落定页签——提前/同帧赋值都会让 index 参数
   *  瞬时重放、吃掉 changeIndex 的切换动画；保持同步是为防返回主页时 index 重放回跳启动页。
   *  「我的、设置页面显示样式」下 Tab 数可变，此处为物理下标（可见列表内位置）。 */
  @Local mainTabIndex: number = 0
  /** 当前所在主 Tab 的逻辑下标（0 首页 / 1 短剧 / 2 书架 / 3 我的 / 4 设置）；样式切换 reconcile 用。 */
  @Local currentLogicalTab: number = 0

  /** 「我的、设置页面显示样式」变化：当前页签被隐藏时落到对方用户页，否则保持原页签物理位置。 */
  @Monitor('appStateUse.mineSettingsStyle')
  onMineSettingsStyleChange(): void {
    if (this.isPcLayout) {
      return; // PC 布局由 PcMainLayout 同步 pcTabIndex
    }
    const style: number = appState.mineSettingsStyle;
    const visible: number[] = fqVisibleTabIndexes(style);
    let target: number = this.currentLogicalTab;
    if (visible.indexOf(target) < 0) {
      // 隐藏设置 → 落我的；隐藏我的 → 落设置（合并样式下入口在对方页内）
      target = style === FQ_MINE_STYLE_MINE_WITH_SETTINGS ? 3 : 4;
    }
    this.currentLogicalTab = target;
    const physical: number = fqPhysicalIndexOf(target, style);
    this.mainTabIndex = physical;
    appState.currTabsIndex = physical;
  }

  /** 「启用短剧页」变化：关闭时正处短剧页签则回首页，否则保持原页签逻辑位置重映射物理下标。 */
  @Monitor('appStateUse.dramaPageEnabled')
  onDramaPageEnabledChange(): void {
    if (this.isPcLayout) {
      return; // PC 布局由 PcMainLayout 同步 pcTabIndex
    }
    const style: number = appState.mineSettingsStyle;
    const visible: number[] = fqVisibleTabIndexes(style);
    let target: number = this.currentLogicalTab;
    if (visible.indexOf(target) < 0) {
      target = 0; // 短剧页签被隐藏 → 回首页
    }
    this.currentLogicalTab = target;
    const physical: number = fqPhysicalIndexOf(target, style);
    this.mainTabIndex = physical;
    appState.currTabsIndex = physical;
  }

  /** 「书源发现页签」变化：关闭时正处发现页签则回首页，否则保持原页签逻辑位置重映射物理下标。 */
  @Monitor('appStateUse.legadoExploreTabEnabled')
  onLegadoExploreTabEnabledChange(): void {
    if (this.isPcLayout) {
      return; // PC 布局由 PcMainLayout 同步 pcTabIndex
    }
    const style: number = appState.mineSettingsStyle;
    const visible: number[] = fqVisibleTabIndexes(style);
    let target: number = this.currentLogicalTab;
    if (visible.indexOf(target) < 0) {
      target = 0; // 发现页签被隐藏 → 回首页
    }
    this.currentLogicalTab = target;
    const physical: number = fqPhysicalIndexOf(target, style);
    this.mainTabIndex = physical;
    appState.currTabsIndex = physical;
  }

  /** 「Tab栏跟随滑动显隐」变化：关闭时强制展开底栏并重置滚动基线，开启后恢复正常跟随。 */
  @Monitor('appStateUse.tabBarFollowScroll')
  onTabBarFollowScrollChange(): void {
    if (this.isPcLayout) {
      return;
    }
    if (!this.appStateUse.tabBarFollowScroll) {
      fqDockAutoHide.reveal(false);
      if (!appState.isBatchMode) {
        this.tabsController.applyShowAnimation(HdsAnimationMode.CLICK_ANIMATION);
      }
    } else {
      fqDockAutoHide.resetBaseline();
    }
  }

  /** 监听 tabbar的显示和消失 */
  @Monitor('appStateUse.isBatchMode')
  isShowTabBar(){
    // PC 侧边栏布局无 HdsTabs，控制器未挂载，跳过
    if (this.isPcLayout) {
      return;
    }
    if (this.appStateUse.isBatchMode || this.dockAutoHide.collapsed) {
      this.tabsController.applyHideAnimation(HdsAnimationMode.CLICK_ANIMATION)
    } else {
      this.tabsController.applyShowAnimation(HdsAnimationMode.CLICK_ANIMATION)
    }
  }

  /** 主 Tab 页向下滚动：悬浮底栏收起为最小化（滚动动效）；向上滚动恢复展开。 */
  @Monitor('dockAutoHide.collapsed')
  onDockCollapsedChange(): void {
    if (this.isPcLayout || appState.isBatchMode) {
      return;
    }
    // 统一用 CLICK_ANIMATION：SCROLL_ANIMATION 带滚动回弹放大，且切页打断时会让底栏停在半展开（显示不全）
    fqDockAutoHide.consumeClickReveal();
    this.dockAnimAt = Date.now();
    if (this.dockAutoHide.collapsed) {
      if (this.dockSettleTimer >= 0) {
        clearTimeout(this.dockSettleTimer);
        this.dockSettleTimer = -1;
      }
      if (this.dockRevealDelayTimer >= 0) {
        clearTimeout(this.dockRevealDelayTimer);
        this.dockRevealDelayTimer = -1;
      }
      this.tabsController.applyHideAnimation(HdsAnimationMode.CLICK_ANIMATION);
    } else {
      this.tabsController.applyShowAnimation(HdsAnimationMode.CLICK_ANIMATION);
    }
  }

  /** 切 Tab 时收口底栏显隐状态：收起态用点击动效展开；若刚触发过滚动收/展动画（动画中途切页），
   *  用点击动效强制落到完整展开态并在动画时长后补一次重试，避免新页面底栏停在半展开/显示不全。 */
  private settleDockOnTabSwitch(): void {
    // onChange 晚于 onSelected：用户若已在切页动画中立刻下滑，不再强制展开（避免闪现）；
    // 仍须清掉上一页遗留的偏移基线，否则新页首帧 onDidScroll 的跨页偏移差会被误判为上滑而展开底栏
    if (fqDockAutoHide.hasScrolledAfterReveal()) {
      fqDockAutoHide.resetBaselineKeepScroll();
      return;
    }
    const wasCollapsed: boolean = this.dockAutoHide.collapsed;
    if (this.isPcLayout || appState.isBatchMode) {
      fqDockAutoHide.reveal(false);
      return;
    }
    if (wasCollapsed) {
      // 收起态切页延迟 160ms 展开；期间用户已开始下滑则保持收起
      fqDockAutoHide.resetBaseline();
      if (this.dockRevealDelayTimer >= 0) {
        clearTimeout(this.dockRevealDelayTimer);
      }
      this.dockRevealDelayTimer = setTimeout((): void => {
        this.dockRevealDelayTimer = -1;
        if (this.isPcLayout || appState.isBatchMode || fqDockAutoHide.hasScrolledAfterReveal()) {
          return;
        }
        fqDockAutoHide.reveal(true);
        this.scheduleDockSettleRetry();
      }, 160);
      return;
    }
    fqDockAutoHide.reveal(true);
    if (this.dockAnimAt > 0 && Date.now() - this.dockAnimAt < 900) {
      this.dockAnimAt = 0;
      this.tabsController.applyShowAnimation(HdsAnimationMode.CLICK_ANIMATION);
      this.scheduleDockSettleRetry();
    }
  }

  /** 动画时长后再补一次点击展开：HDS 滚动动画进行中切页时首次 applyShowAnimation 会被忽略/停在半展开。 */
  private scheduleDockSettleRetry(): void {
    if (this.dockSettleTimer >= 0) {
      clearTimeout(this.dockSettleTimer);
    }
    this.dockSettleTimer = setTimeout((): void => {
      this.dockSettleTimer = -1;
      if (this.isPcLayout || appState.isBatchMode || this.dockAutoHide.collapsed
        || fqDockAutoHide.hasScrolledAfterReveal()) {
        return;
      }
      this.tabsController.applyShowAnimation(HdsAnimationMode.CLICK_ANIMATION);
    }, 600);
  }

  /** 是否 PC 侧边栏布局（2in1/平板恒开；手机恒关；其余设备自由窗口判定）。 */
  @Computed
  get isPcLayout(): boolean {
    return useSidebarLayout(appState.WidthBp, appState.windowWidthVp, appState.displayWidthVp);
  }

  /** 底栏渐变遮罩：仅短剧「推荐」沉浸视频流透明不遮画面，其余频道与 Tab 用默认渐变。 */
  @Computed
  get tabGradientMask(): HdsTabsBackgroundStyle | undefined {
    return fqIsDramaDarkSurfaceActive() ? { maskColor: Color.Transparent } : undefined;
  }

  /** 主 Tab / 短剧频道 / Tab 显示设置变化时同步状态栏前景色（深底白字 / 浅底黑字）。 */
  @Monitor('appStateUse.currTabsIndex', 'appStateUse.dramaChannelIndex',
    'appStateUse.dramaPageEnabled', 'appStateUse.mineSettingsStyle')
  onMainTabSurfaceChange(): void {
    FqWindowManager.setMainTabDark(fqIsDramaDarkSurfaceActive());
  }

  aboutToAppear(): void {
    // 启动默认展示页（设置 → 外观「启动默认展示页」）：冷启动直接落在所选主 Tab
    // （所选 Tab 在「我的、设置页面显示样式」下被隐藏时回退首页）
    const startupTab: number = FqAppSettingsStore.getStartupTabIndex();
    this.mainTabIndex = fqPhysicalIndexOf(startupTab, appState.mineSettingsStyle);
    this.currentLogicalTab = fqVisibleTabIndexes(appState.mineSettingsStyle)[this.mainTabIndex] ?? 0;
    appState.currTabsIndex = this.mainTabIndex;
    FqWindowManager.setMainTabDark(fqIsDramaDarkSurfaceActive());
    appState.switchMainTab = (index: number): void => {
      // index 为逻辑下标（MENU_CONFIG 序），按当前显示样式映射为物理下标再切换
      const physical: number = fqPhysicalIndexOf(index, appState.mineSettingsStyle);
      if (this.isPcLayout) {
        this.sideTabsController.changeIndex(physical);
      } else {
        this.tabsController.changeIndex(physical);
      }
    };
    DialogManager.Register((): void => {
      if (DialogManager.dialogChangeKey === '阅读设置' || DialogManager.dialogChangeKey === '漫画设置') {
        appState.settingsDialogVisible = true;
        this.settingsDialog.open()
      } else {
        this.centerDialog.open()
      }
    }, (message: string): void => {
      this.getUIContext().getPromptAction().showToast({ message: message, duration: 2000 })
    }, (): void => {
      if (DialogManager.dialogChangeKey === '阅读设置' || DialogManager.dialogChangeKey === '漫画设置') {
        appState.settingsDialogVisible = false;
        this.settingsDialog.close()
      } else {
        this.centerDialog.close()
      }
    })
    this.checkDisclaimerOnLaunch()
    // 应用流转目标端：待恢复接续载荷 → 延迟待 Navigation 挂载后推入对应场景页面
    if (FqContinueKit.hasPending()) {
      setTimeout((): void => {
        FqContinueKit.applyPending();
      }, 500);
    }
    // 分享链接冷启动：待处理分享载荷 → 延迟待 Navigation 挂载后直达对应页面 / 导入书架
    if (FqShareKit.hasPending()) {
      setTimeout((): void => {
        FqShareKit.applyPending();
      }, 500);
    }
    // 碰一碰 / 隔空手势（握拳）分享：进程内一次注册（按导航栈顶页面构建分享内容）
    FqShareKit.setupHarmonyShare();
  }

  /**
   * 首次打开应用或版本更新后冷启动自动弹出更新日志 sheet（参考 musicfreeOH Index）：
   * 「已展示版本」与当前包版本不一致即弹出并记录（首次安装 pref 为空同样弹出）。
   */
  private checkChangelogOnLaunch(): void {
    try {
      const info: bundleManager.BundleInfo = bundleManager.getBundleInfoForSelfSync(
        bundleManager.BundleFlag.GET_BUNDLE_INFO_DEFAULT)
      if (info.versionName.length === 0) {
        return
      }
      this.appVersionName = info.versionName
      if (FqAppSettingsStore.getChangelogShownVersion() === this.appVersionName) {
        return
      }
      FqAppSettingsStore.setChangelogShownVersion(this.appVersionName)
      // 延迟弹出，等待主页渲染完成
      setTimeout((): void => {
        this.showChangelogSheet = true
      }, 600)
    } catch (error) {
      // 版本号读取失败不弹
    }
  }

  /**
   * 首次启动免责声明（checkChangelogOnLaunch 之前的门禁）：
   * - 已同意过（disclaimerAccepted）→ 直接走更新日志流程；
   * - 老版本升级用户（此前启动过、changelogShownVersion 非空）→ 静默视为已同意，不打扰；
   * - 首次安装（两者皆空）→ 弹免责声明弹窗，同意后记录并继续走更新日志流程，
   *   不同意弹「退出应用」确认，退出或重新弹回免责声明（点外部/返回不关闭，必须二选一）。
   */
  private checkDisclaimerOnLaunch(): void {
    if (FqAppSettingsStore.isDisclaimerAccepted()) {
      this.checkChangelogOnLaunch()
      return
    }
    if (FqAppSettingsStore.getChangelogShownVersion().length > 0) {
      // 老版本升级用户：此前已在正常使用，静默视为已同意
      FqAppSettingsStore.setDisclaimerAccepted(true)
      this.checkChangelogOnLaunch()
      return
    }
    // 首次安装：延迟弹出，等待主页渲染完成
    setTimeout((): void => {
      this.showDisclaimerDialog()
    }, 600)
  }

  /** 弹首次免责声明：同意 → 记录 + 继续更新日志流程；不同意 → 退出确认。 */
  private showDisclaimerDialog(): void {
    DialogManager.ShowDisclaimer(
      (): void => {
        FqAppSettingsStore.setDisclaimerAccepted(true)
        setTimeout((): void => {
          this.checkChangelogOnLaunch()
        }, 400)
      },
      (): void => {
        this.confirmExitAfterDisagree()
      })
  }

  /** 不同意免责声明 → 「退出应用」确认：确认退出终止应用；取消/关闭确认弹窗后回到免责声明。 */
  private confirmExitAfterDisagree(): void {
    // 关闭确认弹窗的各条路径（取消按钮/点外部/返回）一律弹回免责声明
    DialogManager.onDialogClosed = (): void => {
      this.showDisclaimerDialog()
    }
    DialogManager.ShowConfirm('退出应用', '不同意免责声明将无法使用本应用，确定退出吗？', '退出',
      (): void => {
        // 退出路径：解除弹回，直接终止应用
        DialogManager.onDialogClosed = null
        const context: common.UIAbilityContext | null = appState.abilityContext
        if (context !== null) {
          context.terminateSelf().catch((): void => {
          })
        }
      }, '继续使用', (): void => {
      })
  }

  /** 全局播控球显隐：播放器/听书页经 CommonNav onShown 置 hidePlaybackBall。 */
  @Computed
  get showPlaybackBall(): boolean {
    return !appState.hidePlaybackBall;
  }

  build() {
    Stack() {
      if (this.isPcLayout) {
        // PC 侧边栏布局：PcTitleBar + PcSideBar + 内容区 Navigation
        PcMainLayout({ tabsController: this.sideTabsController, initialTabIndex: this.mainTabIndex })
      } else {
        HdsNavigation(appState.pageInfos) {
          HdsTabs({ controller: this.tabsController, index: this.mainTabIndex }) {
            MainTabPagesBuilder()
          }
          .barOverlap(true)
          .vertical(false)
          .scrollable(false)
          .barPosition(BarPosition.End)
          // 批量多选模式下隐藏 tab 栏（对齐 musicfreeOH Index）
          .barHeight(56)
          .animationDuration(500)
          .barFloatingStyle({
            barBottomMargin: 28,
            systemMaterialEffect: {
              materialType: appState.materialType,
              materialLevel: appState.materialLevel
            },
            // 短剧页底栏渐变遮罩透明（@Computed：切到短剧 = 透明，其余 = 默认）
            gradientMask: this.tabGradientMask,
            // 智感握姿：随设置开关 handedness 适配
            adaptToHandedness: appState.smartReachEnabled,
          })
          .onSelected((index: number) => {
            appState.currTabsIndex = index
            this.settleDockOnTabSwitch()
          })
          // 切换动画完成后才同步 index 绑定值，避免参数瞬时重放吃掉动画
          .onChange((index: number) => {
            this.mainTabIndex = index
            this.currentLogicalTab = fqVisibleTabIndexes(appState.mineSettingsStyle)[index] ?? 0
            this.settleDockOnTabSwitch()
          })
        }
        .titleMode(HdsNavigationTitleMode.MINI)
        .mode(NavigationMode.Stack)
        // 画中画还原锚点（PiPController navigationId）
        .id('main_nav')
        .hideBackButton(true)
        .hideTitleBar(true)
        .navDestination(this.pageMap)
        .width('100%')
        .height('100%')
        .foregroundBlurStyle(appState.isForegroundBlur ? BlurStyle.Thin : BlurStyle.NONE,
          { colorMode: ThemeColorMode.SYSTEM, adaptiveColor: AdaptiveColor.DEFAULT, scale: 0.3 })
      }
      if (this.showPlaybackBall) {
        FqPlaybackBall({ ballAtRight: appState.holdingHand !== 'left' })
      }
      // 加入书架选分组 sheet 隐形宿主（1×1；独立节点挂 bindSheet，规避同节点多 bindSheet 互斥闪关）
      Column()
        .width(1)
        .height(1)
        .bindSheet(fqShelfPickBus.pickVisible, this.ShelfPickSheetBuilder(), this.shelfPickSheetOptions())
    }
    .width('100%')
    .height('100%')
    .bindSheet(this.showChangelogSheet, this.ChangelogSheetBuilder(), this.changelogSheetOptions())
  }

  /** 加入书架选分组 sheet 的 bindSheet 参数。 */
  private shelfPickSheetOptions(): SheetOptions {
    return FqSheetOptions((): void => {
      FqShelfAdd.cancelPick();
    }, 480);
  }

  /** 加入书架选分组半模态（与书架「移入分组」同款公共组件；不分组 + 全部分组）。 */
  @Builder
  ShelfPickSheetBuilder() {
    FqGroupPickSheet({
      sheetTitle: '加入书架',
      showUngrouped: true,
      pick: (groupId: string, _groupName: string): void => {
        FqShelfAdd.pickGroupId(groupId);
      },
      addClick: (): void => {
        FqShelfAdd.createGroupAndPick();
      },
      closeClick: (): void => {
        FqShelfAdd.cancelPick();
      },
    })
  }

  /** 更新日志 sheet 的 bindSheet 参数（抽成方法，避免 @Entry build 根节点校验误报）。 */
  private changelogSheetOptions(): SheetOptions {
    return FqSheetOptions((): void => {
      this.showChangelogSheet = false
    }, 440);
  }

  /** 启动自动弹出的更新日志 sheet（与关于页同款，默认展开当前版本）。 */
  @Builder
  ChangelogSheetBuilder() {
    FqChangelogSheet({
      focusVersion: this.appVersionName,
      closeClick: (): void => {
        this.showChangelogSheet = false
      },
    })
  }

  /** 返回手势（导航栈空时到达，二级页出栈由 Navigation 处理，参考 musicfreeOH Index.onBackPress）：
   * 多选模式先退多选 → 非首页 tab 回首页 → 首页弹退出确认弹窗。 */
  onBackPress(): boolean {
    if (appState.isBatchMode) {
      this.getUIContext().animateTo({ duration: 250, curve: Curve.EaseInOut }, (): void => {
        appState.isBatchMode = false;
      });
      return true;
    }
    if (appState.currTabsIndex !== 0) {
      if (this.isPcLayout) {
        this.sideTabsController.changeIndex(0);
      } else {
        this.tabsController.changeIndex(0);
      }
      return true;
    }
    this.showExitConfirm();
    return true;
  }

  /** 退出确认（共用确认弹窗）：确认后终止应用。 */
  private showExitConfirm(): void {
    DialogManager.ShowConfirm('退出应用', '是否确认退出应用？', '退出', (): void => {
      const context: common.UIAbilityContext | null = appState.abilityContext;
      if (context !== null) {
        context.terminateSelf().catch((): void => {
        });
      }
    });
  }

  @Builder
  pageMap(name: string) {
    PageMapBuilder(name)
  }

  /** 居中弹窗内容边距：数据弹窗 15/24、分类类 6/12、主题编辑 18/12（键在 show 时读取）。 */
  private dialogContentPadding(): Padding {
    const key: string = DialogManager.dialogChangeKey;
    if (key === '自定义主题编辑' || key === '段评设置' || key === '自动翻页设置') {
      return { top: 18, bottom: 12, left: 22, right: 22 };
    }
    if (key === '首页分类' || key === '发现分类' || key === '发现书源' || key === '书源分组') {
      return { top: 6, bottom: 10, left: 12, right: 12 };
    }
    return { top: 15, bottom: 15, left: 24, right: 24 };
  }

  /** 公共居中弹窗（参数/按钮/标题集中在 DialogManager，键在 show 时读取）：
   *  数据弹窗、自定义主题编辑、分类/选择书源/书源分组、免责声明共用本宿主。 */
  private centerDialog: CustomDialogController = new CustomDialogController({
    builder: CustomContentDialog({
      primaryTitle: DialogManager.DialogTitle(DialogManager.dialogChangeKey),
      contentBuilder: (): void => {
        this.DialogContentBuilder(DialogManager.dialogChangeKey)
      },
      buttons: DialogManager.DialogButtons(DialogManager.dialogChangeKey),
      contentAreaPadding: this.dialogContentPadding(),
    }),
    onWillDismiss: (dialog: DismissDialogAction): void => {
      // 免责声明必须点「同意/不同意」，点外部/返回不关闭
      if (DialogManager.dialogChangeKey !== '免责声明') {
        dialog.dismiss()
      }
    },
    onWillAppear: (): void => {
      appState.pushForegroundBlur()
    },
    onWillDisappear: (): void => {
      const key: string = DialogManager.dialogChangeKey;
      appState.popForegroundBlur()
      if (key === '自定义主题编辑') {
        // 主题编辑叠在阅读设置之上：只清编辑态，保留外层弹窗键（与旧独立宿主一致）
        DialogManager.ClearReaderThemeEditor();
        return;
      }
      DialogManager.DisappearDialog(key);
    },
    onDidDisappear: (): void => {
      // 「删除该主题」暂存回调：等编辑弹窗完全消失后再开通用确认（避免同控制器关闭中重开导致空白）
      DialogManager.RunPendingReaderThemeDelete();
      // 书源分组选组暂存回调：等弹窗完全消失后再回调（重命名分组需要紧接打开「分组命名」）
      DialogManager.RunPendingLegadoGroupPick();
    }
  });

  /** 「阅读设置」公共弹窗：内容组件在 view/dialog，无标题无按钮仅内容区，悬于工具条上方。 */
  private settingsDialog: CustomDialogController = new CustomDialogController({
    builder: CustomContentDialog({
      contentBuilder: (): void => {
        this.DialogContentBuilder(DialogManager.dialogChangeKey)
      },
      contentAreaPadding: { top: 20, bottom: 10, left: 24, right: 24 },
    }),
    alignment: DialogAlignment.Bottom,
    // 工具栏顶 = 窗口底 - (悬浮底边距28 + 栏高56)；弹窗 Bottom 基准为导航避让区底（比窗口底高 bottomRect）。
    // 原 dy=-bottomRect-84 离工具栏偏远：dy 收 12vp + 内容底边距 20→10，弹窗底边贴近工具栏上沿留约 4~8vp 呼吸感；
    // 窗口化时 bottomRect=0，动态计算保证始终贴近工具栏上沿。
    offset: { dx: 0, dy: - appState.bottomRect - 72 },
    autoCancel: true,
    // 「阅读设置」/「漫画设置」不触发前景模糊（阅读内容保持原样，规则见 AGENTS.md）
    onWillDisappear: (): void => {
      appState.settingsDialogVisible = false;
      DialogManager.DisappearDialog(DialogManager.dialogChangeKey);
    },
  });

  /** 「自定义主题编辑」叠加在「阅读设置」之上，与分类/选择书源/书源分组/免责声明
   *  均由公共 centerDialog 承载（各自标题/按钮/边距在 DialogManager 配置）。 */

  /** 弹窗中间自定义组件（按 DialogManager 标识分发）。 */
  @Builder
  DialogContentBuilder(key: string) {
    if (key === '通用确认') {
      Text(DialogManager.confirmMessage)
        .fontSize(14)
        .fontColor($r('sys.color.font_primary'))
        .width('100%')
    } else if (key === '首页分类') {
      HomeCategoryDialogContent()
    } else if (key === '发现分类') {
      LegadoExploreCategoryContent()
    } else if (key === '发现书源') {
      LegadoExploreSourceContent()
    } else if (key === '书源分组') {
      LegadoSourceGroupContent()
    } else if (key === '书源说明') {
      LegadoSourcesIntroContent()
    } else if (key === '免责声明') {
      DisclaimerDialogContent()
    } else if (key === '阅读设置') {
      ReaderSettingsDialog()
    } else if (key === '自定义主题编辑') {
      ReaderThemeEditorContent()
    } else if (key === '段评设置') {
      ParagraphCommentSettingsDialogContent({
        commentEnabled: fqReaderSettingsBus.showParagraphComment,
        commentColor: fqReaderSettingsBus.paragraphCommentColor,
        commentStyle: fqReaderSettingsBus.paragraphCommentStyle,
        commentEnabledChange: (on: boolean): void => {
          const handler: FqReaderSettingsHandler | null = fqReaderSettingsBus.handler;
          if (handler !== null) {
            handler.changeShowParagraphComment(on);
          }
        },
        commentColorChange: (color: string): void => {
          const handler: FqReaderSettingsHandler | null = fqReaderSettingsBus.handler;
          if (handler !== null) {
            handler.changeParagraphCommentColor(color);
          }
        },
        commentStyleChange: (style: number): void => {
          const handler: FqReaderSettingsHandler | null = fqReaderSettingsBus.handler;
          if (handler !== null) {
            handler.changeParagraphCommentStyle(style);
          }
        },
      })
    } else if (key === '自动翻页设置') {
      AutoPageTurnSettingsDialogContent({
        autoPageTurn: fqReaderSettingsBus.autoPageTurn,
        autoPageTurnSeconds: fqReaderSettingsBus.autoPageTurnSeconds,
        autoPageTurnChange: (on: boolean): void => {
          const handler: FqReaderSettingsHandler | null = fqReaderSettingsBus.handler;
          if (handler !== null) {
            handler.changeAutoPageTurn(on);
          }
        },
        autoPageTurnSecondsChange: (seconds: number): void => {
          const handler: FqReaderSettingsHandler | null = fqReaderSettingsBus.handler;
          if (handler !== null) {
            handler.changeAutoPageTurnSeconds(seconds);
          }
        },
      })
    } else if (key === '漫画设置') {
      ComicSettingsDialogContent({
        comicFlipIndex: fqComicSettingsBus.comicFlipIndex,
        volumeKeyPaging: appState.volumeKeyPaging,
        tapPagingMode: appState.tapPagingMode,
        screenOrientation: fqComicSettingsBus.screenOrientation,
        showHeaderFooter: fqComicSettingsBus.showHeaderFooter,
        headerOffsetVp: fqComicSettingsBus.headerOffsetVp,
        footerOffsetVp: fqComicSettingsBus.footerOffsetVp,
        srSupported: fqComicSettingsBus.srSupported,
        srEnabled: fqComicSettingsBus.srEnabled,
        flipChange: (index: number): void => {
          const handler: FqComicSettingsHandler | null = fqComicSettingsBus.handler;
          if (handler !== null) {
            handler.changeFlip(index);
          }
        },
        volumeKeyPagingChange: (on: boolean): void => {
          FqReaderStore.saveVolumeKeyPaging(on);
        },
        tapPagingModeChange: (mode: number): void => {
          FqReaderStore.saveTapPagingMode(mode);
        },
        screenOrientationChange: (mode: number): void => {
          const handler: FqComicSettingsHandler | null = fqComicSettingsBus.handler;
          if (handler !== null) {
            handler.changeScreenOrientation(mode);
          } else {
            FqReaderStore.saveComicScreenOrientation(mode);
          }
        },
        showHeaderFooterChange: (show: boolean): void => {
          const handler: FqComicSettingsHandler | null = fqComicSettingsBus.handler;
          if (handler !== null) {
            handler.showHeaderFooterChange(show);
          } else {
            FqReaderStore.saveComicShowHeaderFooter(show);
          }
        },
        pageLayoutChange: (headerOffsetVp: number, footerOffsetVp: number): void => {
          const handler: FqComicSettingsHandler | null = fqComicSettingsBus.handler;
          if (handler !== null) {
            handler.pageLayoutChange(headerOffsetVp, footerOffsetVp);
          } else {
            FqReaderStore.saveComicPageLayout(headerOffsetVp, footerOffsetVp);
          }
        },
        srEnabledChange: (on: boolean): void => {
          const handler: FqComicSettingsHandler | null = fqComicSettingsBus.handler;
          if (handler !== null) {
            handler.srEnabledChange(on);
          } else {
            FqReaderStore.saveComicSuperResolution(on);
          }
        },
      })
    } else if (key === '自定义颜色') {
      FQColorPicker()
    } else if (key === '选择WebDAV备份') {
      WebDavBackupListDialogContent()
    } else if (key === '备份保留数量') {
      WebDavBackupCountDialogContent()
    } else if (key === '章节缓存限制') {
      ChapterCacheLimitDialogContent()
    } else if (key === '分组命名') {
      GroupNameDialogContent()
    } else if (key === '分组密码') {
      GroupPasswordDialogContent()
    } else if (key === '跳转排序') {
      SortJumpDialogContent()
    } else if (key === '红果扫码登录') {
      HongguoQrDialogContent()
    } else if (key === '红果验证码登录') {
      HongguoSmsLoginDialogContent()
    } else if (key === 'TTS引擎导入') {
      TtsImportDialogContent()
    } else if (key === 'TTS网络导入') {
      TtsNetImportDialogContent()
    } else if (key === 'TTS引擎密钥') {
      TtsTokenDialogContent()
    } else if (key === '文本输入') {
      TextFieldDialogContent()
    } else if (key === '多行文本输入') {
      TextAreaDialogContent()
    }
  }
}
