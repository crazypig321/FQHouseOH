/**
 * 通用 HdsNavDestination 封装（对齐 musicfreeOH CommonNav 模式）：
 * 统一标题栏（滚动渐变模糊 + 避让安全区）、bottomBuilder 上滑隐藏、
 * 双击标题栏回顶、返回键拦截；页面仅传 titleBarOp 与内容。
 */

import { BlurStrategy,
  HdsNavDestination,
  HdsNavigationTitle,
  HdsNavigationMenuItemOptions,
  ScrollEffectType,
  TitleBarContentOptions,
  BottomBuilderParams,
  HideMode,
  HdsTabs,
  HdsTabsController,
  HdsNavDestinationTitleMode,
  HdsAnimationMode,
  HdsBarWidthRangeOptions} from '@kit.UIDesignKit';
import { appState } from '../entryability/AppState';
import { useSidebarLayout } from '../utils/BreakpointUtils';
import { LengthMetrics } from '@kit.ArkUI';
import { themeUtils } from '../utils/ThemeUtils';
import { FqColorUtils } from '../utils/FqColorUtils';
import { FqWindowManager } from '../utils/FqWindowManager';
import { fqHdsMenuActionRecent, fqWrapHdsMenuActions } from '../model/FqNavModels';

export function titleBarOf(mainTitle: ResourceStr, subTitle?: ResourceStr,
  menus?: Array<HdsNavigationMenuItemOptions>, bottomBuilder?: BottomBuilderParams): TitleBarContentOptions {
  const title: HdsNavigationTitle = {
    mainTitle: mainTitle,
    subTitle: subTitle
  };
  const options: TitleBarContentOptions = {
    title: title
  };
  if (menus !== undefined && menus.length > 0) {
    options.menu = {
      value: fqWrapHdsMenuActions(menus)
    };
  }
  options.bottomBuilder = bottomBuilder
  return options;
}

/** 双击回顶保留平滑滚动的最大离顶距离（vp）：超过直达不动画
 *  （对齐目录 sheet / 短剧页频道条回顶——远距离平滑滚动会逐行扫过中间懒加载行，
 *  LazyForEach 反复建/销毁行，长列表动画期间主线程过载掉帧；仅近距离保留平滑）。 */
const FQ_NAV_TO_TOP_SMOOTH_MAX: number = 1200;

@ComponentV2
export struct CommonNav {
  private tabsController: HdsTabsController = new HdsTabsController();
  @Param titleBarOp?: TitleBarContentOptions = undefined
  @Param isHideBackButton: boolean = false
  /** 内嵌模式：作为 TabContent 内容挂载（主 Tab 页），非路由 NavDestination。
   *  不参与 PC 路由转场（scale/opacity/systemTransition 全部旁路）——
   *  PC pop 退场会把全局 pcNavExit* 动画到 0，内嵌实例若绑定会跟着变透明且无人复位，导致整页空白 */
  @Param embedded: boolean = false
  /** 标题栏背景延伸至状态栏，内容区从标题栏下方起排 */
  @Param avoidLayoutSafeArea: boolean = true
  /** 绑定页面滚动器（驱动标题栏滚动模糊与上滑隐藏） */
  @Param scroller: Scroller | undefined = undefined
  /** 上滑时随标题栏隐藏 bottomBuilder（搜索行） */
  @Param isSearchBarScroller: boolean = true
  /** 是否显示底部栏（结构开关：false 时内容不包 HdsTabs） */
  @Param isShowBar: boolean = false
  /** 底部栏显隐（false 隐藏，barHeight 0/56 带动画过渡；阅读页随菜单传 menuVisible） */
  @Param isShowBarController: boolean = true
  /** 底部栏内容类型：book 显示听书/下载，其余仅主按钮；主按钮文案/图标按类型区分 */
  @Param readBarKind: string = 'book'

  /** 工具栏强制前景色（漫画页纯黑底固定白色，不随深浅模式；不传走系统色）。 */
  @Param barForegroundColor: ResourceColor | undefined = undefined
  /** 标题栏右侧菜单图标强制颜色（导入页登录态按钮登录后显示主题色）；不传沿用 barForegroundColor。 */
  @Param menuIconColor: ResourceColor | undefined = undefined
  /** 双击标题栏区域时列表回滚到顶部 */
  @Param doubleTapToTop: boolean = false
  @Param scrollToTopYOffset: number = 0
  @Param scrollMaskExtraHeight?: number = 0
  /** 标题栏遮罩配色（不传 = 透明/主题色淡底；漫画阅读页传黑色，白字才看得清） */
  @Param barMaskColor: ResourceColor | undefined = undefined
  /** tab 栏遮罩配色（不传 = 组件默认；漫画阅读页传黑色） */
  @Param tabMaskColor: ResourceColor | undefined = undefined
  /** 隐藏标题栏（带动画）；阅读页阅读态传 true */
  @Param hideTitleBar: boolean = false
  /** 页面背景色；undefined 用 sys.color.background_secondary */
  @Param pageBackgroundColor: ResourceColor | undefined = undefined
  /** 是否保留品牌橙渐变背景 */
  @Param showBrandGradient: boolean = true
  /** nav标题栏模糊度 */
  @Param navBlurRadius: number = 30
  /** 标题栏模糊策略：ADAPTIVE 随滚动自适应；短剧页推荐频道等内容不滚动的场景传 ENABLE 常驻模糊 */
  @Param blurStrategy: BlurStrategy = BlurStrategy.ADAPTIVE
  /** tab遮罩高度 */
  @Param tabMaskHeight: number = 56
  /** 播控球声明（球体已上移 Index 全局层）：播放器/听书等自身页面传 false，
   *  CommonNav onShown 时写入 appState.hidePlaybackBall 供 Index 显隐球体。 */
  @Param showPlaybackBall: boolean = true

  /** 返回 true 拦截系统返回 */
  @Event backPressed: () => boolean = (): boolean => false

  /** NavDestination 显示回调（每次 onShown 触发，含从上层页面返回）。 */
  @Event onShown: () => void = (): void => {}

  /** NavDestination 隐藏回调（每次 onHidden 触发，含被新页面压栈覆盖）。 */
  @Event onHidden: () => void = (): void => {}

  /** 标题栏单击回调（标题栏可见时点击标题带，避开返回键/菜单按钮；阅读/漫画页跳详情页）。 */
  @Event onTitleTap: () => void = (): void => {}

  /** readerBar点击回调 */
  @Event readerBarClick: (key: string) => void

  @BuilderParam content: () => void;

  /** 上一次标题栏单击时间（300ms 内两次单击视为双击） */
  private lastTitleTapTime: number = 0;
  /** 页面宽度（vp，用于排除右侧菜单按钮区域） */
  private pageWidthVp: number = 0;
  /** 标题栏单击：Down 落在标题带内的触点 x（-1 未起手/已消费）。 */
  private titleTapDownX: number = -1;
  /** 标题栏单击：Down 触点 y（Up 位移校验用）。 */
  private titleTapDownY: number = 0;

  aboutToAppear(): void {
    // PC 布局 pop 退场后全局透明度停在 0，而 push(replacePath) 不触发 customNavContentTransition
    // 复位回调，新页会以透明挂载导致内容空白——此处挂载时自复位（手机端恒为 1，永不写入；
    // 内嵌 tab 页不绑定转场参数，无需复位——切 tab 挂载时复位反而会打断 pop 退场动画）
    if (!this.embedded && appState.pcNavExitOpacity !== 1) {
      appState.pcNavExitOpacity = 1;
    }
  }

  /** 标题栏区域触摸：双击回滚到顶部 */
  private handleTouch(event: TouchEvent): void {
    if (!this.doubleTapToTop || this.scroller === undefined) {
      return;
    }
    if (event.type !== TouchType.Down) {
      return;
    }
    const t: TouchObject = event.touches[0];
    // 用组件相对坐标（t.x/t.y）而非窗口坐标：右侧锚定的侧边栏（FqPlayerSidebar）
    // 组件原点不在窗口原点，windowX/windowY 会把触摸排除在标题栏带外
    // 仅响应标题栏带（状态栏下方 56vp 内）
    if (t.y < appState.topRect || t.y > appState.topRect + 56) {
      return;
    }
    // 避开左侧返回键与右侧菜单按钮
    if (!this.isHideBackButton && t.x < 72) {
      return;
    }
    if (this.pageWidthVp > 0 && t.x > this.pageWidthVp - 130) {
      return;
    }
    const now: number = Date.now();
    // 菜单项 action 刚触发（350ms 内）说明这是点菜单图标起的第二击，不回顶也不记双击
    if (fqHdsMenuActionRecent(350)) {
      return;
    }
    if (this.lastTitleTapTime > 0 && now - this.lastTitleTapTime <= 300) {
      this.lastTitleTapTime = 0;
      // 近距离平滑回滚，远距离直接跳（远距离平滑滚动逐行扫过中间懒加载行掉帧）
      try {
        const offset: OffsetResult = this.scroller.currentOffset();
        this.scroller.scrollTo({
          xOffset: 0,
          yOffset: this.scrollToTopYOffset,
          animation: offset.yOffset - this.scrollToTopYOffset <= FQ_NAV_TO_TOP_SMOOTH_MAX
            ? { duration: 300, curve: Curve.EaseOut } : undefined,
        });
      } catch (e) {
        // scroller 未绑定滚动组件（页面空态未挂载滚动流）时忽略双击回顶
      }
    } else {
      this.lastTitleTapTime = now;
    }
  }

  /** 标题栏单击：Down 记录标题带内触点，Up 位移小视为单击 → onTitleTap。
   *  仅标题栏可见（!hideTitleBar）时响应；HDS 标题栏为 native 组件无标题点击 API，
   *  与双击回顶同款触带检测（标题栏触摸会传到 HdsNavDestination 的 onTouch）。 */
  private handleTitleTapTouch(event: TouchEvent): void {
    if (this.hideTitleBar) {
      return;
    }
    if (event.type === TouchType.Down) {
      const down: TouchObject = event.touches[0];
      this.titleTapDownX = this.inTitleTapBand(down) ? down.x : -1;
      this.titleTapDownY = down.y;
      return;
    }
    if (event.type !== TouchType.Up && event.type !== TouchType.Cancel) {
      return;
    }
    const downX: number = this.titleTapDownX;
    const downY: number = this.titleTapDownY;
    this.titleTapDownX = -1;
    if (event.type === TouchType.Cancel || downX < 0 || event.changedTouches.length === 0) {
      return;
    }
    const up: TouchObject = event.changedTouches[0];
    // 位移超阈值视为滑动/拖拽，不触发单击
    if (Math.abs(up.x - downX) <= 10 && Math.abs(up.y - downY) <= 10 && this.inTitleTapBand(up)) {
      // 菜单图标超出右侧 130vp 避让带时，点菜单项同时命中本触带检测；菜单 action（native）
      // 与本回调先后次序不定，延迟一拍后按「菜单 action 是否刚触发」让位，避免点菜单项误跳详情页
      setTimeout((): void => {
        if (!fqHdsMenuActionRecent(200)) {
          this.onTitleTap();
        }
      }, 120);
    }
  }

  /** 触点是否落在标题栏单击带：标题栏 56vp 高度带内，避开左侧返回键与右侧菜单按钮。 */
  private inTitleTapBand(t: TouchObject): boolean {
    if (t.y < appState.topRect || t.y > appState.topRect + 56) {
      return false;
    }
    if (!this.isHideBackButton && t.x < 72) {
      return false;
    }
    if (this.pageWidthVp > 0 && t.x > this.pageWidthVp - 130) {
      return false;
    }
    return true;
  }

  @Monitor('isShowBarController')
  showTabBar(){
    if (this.isShowBarController) {
      this.tabsController.applyShowAnimation(HdsAnimationMode.CLICK_ANIMATION)
    }else{
      this.tabsController.applyHideAnimation(HdsAnimationMode.CLICK_ANIMATION)
    }
  }
  
  build() {
    HdsNavDestination() {
      // PC 侧边栏布局下不渲染页面级迷你条（Index 全局悬浮 PlayBar 常驻覆盖所有页面）
      if (this.isShowBar){
        HdsTabs({ controller: this.tabsController }) {
          TabContent(){
            this.content()
          }.tabBar(this.ReadBar())//.align(Alignment.Top)
        }
        .barOverlap(true)
        .vertical(false)
        .scrollable(false)
        .barPosition(BarPosition.End)
        .barHeight(this.isShowBarController ? 56 : 0)
        .animationDuration(300)
        .barFloatingStyle({ barOpacity: this.isShowBarController ? 1 : 0 })
        .barFloatingStyle({
          barWidth: this.cappedBarWidth(),
          barBottomMargin: 28,
          systemMaterialEffect: {
            materialType: appState.materialType,
            materialLevel: appState.materialLevel
          },
          gradientMask: {
            maskHeight: !this.isShowBarController ? 0 : this.tabMaskHeight,
            maskColor: this.tabMaskColor,
          },
          adaptToHandedness: true,
        })
      }else{
        this.content()
      }
    }
    .titleBar({
      content: this.titleBarOp,
      style: {
        originalStyle: {
          backgroundStyle: {
            maskExtraHeight: this.barMaskColor !== undefined ? this.scrollMaskExtraHeight : 0,
            blurRadius: this.navBlurRadius,
            backgroundColor: this.barMaskColor ?? Color.Transparent,
          },
          contentStyle: {
            // 深浅模式切换时由 themeUtils 触发重渲染（HDS 不会自动刷新系统色）；
            // barForegroundColor 固定前景色（漫画页黑底白字）优先
            titleStyle: {
              mainTitleColor: this.barForegroundColor ?? themeUtils.textColor,
              subTitleColor: themeUtils.terTextColor
            },
            backIconStyle: { iconColor: this.barForegroundColor ?? themeUtils.textColor },
            menuStyle: {
              iconColor: this.menuIconColor ?? this.barForegroundColor ?? themeUtils.textColor
            },
            subIconStyle: {
              iconColor: this.barForegroundColor ?? themeUtils.textColor
            }
          },
        },
        scrollEffectOpts: {
          enableScrollEffect: true,
          scrollEffectType: ScrollEffectType.IMMERSIVE_GRADIENT_BLUR, // 设置模糊类型
          blurEffectiveStartOffset: LengthMetrics.vp(0), // 动态样式线性过渡的起始位置
          blurEffectiveEndOffset: LengthMetrics.vp(80), // 动态样式线性过渡的终点位置
        },
        scrollEffectStyle: {
          backgroundStyle: {
            backgroundColor: this.barMaskColor ?? FqColorUtils.withOpacity(appState.accentColor, 0.1),
            maskExtraHeight: this.scrollMaskExtraHeight, blurRadius: this.navBlurRadius }
        },
        blurStrategy: this.blurStrategy,
        systemMaterialEffect: {
          materialType: appState.materialType,
          materialLevel: appState.materialLevel
        },
      },
      avoidLayoutSafeArea: this.avoidLayoutSafeArea,
    })
    .titleMode(HdsNavDestinationTitleMode.MINI)
    .hideTitleBar(this.hideTitleBar, true)
    .bindToScrollable(this.scroller ? [this.scroller] : [])
    .hideBackButton(this.isHideBackButton)
    .onTouch((event: TouchEvent): void => {
      this.handleTouch(event);
      this.handleTitleTapTouch(event);
    })
    .onAreaChange((_old: Area, newArea: Area): void => {
      if (typeof newArea.width === 'number') {
        this.pageWidthVp = newArea.width;
      }
    })
    .backgroundColor(this.pageBackgroundColor ?? $r('sys.color.background_secondary'))
    .width('100%')
    .height('100%')
    // PC 侧边栏布局路由页转场：进场渐显 / 替换换页渐隐（pop 退场由 PcMainLayout
    // customNavContentTransition 全局接管渐隐，NavBar 侧静止）；
    // 内嵌 tab 页非路由节点、手机端均不设转场（保持系统默认横滑）
    .transition(this.embedded ? undefined :
      (useSidebarLayout(appState.WidthBp, appState.windowWidthVp, appState.displayWidthVp) ?
        TransitionEffect.OPACITY.animation({ duration: 250, curve: Curve.Smooth }) : undefined))
    // PC pop 退场渐隐参数（仅 PcMainLayout 驱动；手机端恒为 1，绑定无效；内嵌实例恒 1 旁路）
    .opacity(this.embedded ? 1 : appState.pcNavExitOpacity)
    .onBackPressed(() => {
      return this.backPressed()
    })
    .onShown(() => {
      // 向全局播控球（Index 层）声明本页是否隐藏球体
      appState.hidePlaybackBall = !this.showPlaybackBall;
      this.onShown()
      if (!this.embedded) {
        FqWindowManager.syncStatusBarColor();
      }
    })
    .onHidden(() => {
      // 隐藏球体的页面（播放器/听书）离开时复位全局标记：
      // 返回 Navigation 首页（主 Tab 非 NavDestination，无 onShown）也能恢复球体
      if (!this.showPlaybackBall) {
        appState.hidePlaybackBall = false;
      }
      this.onHidden()
      if (!this.embedded) {
        FqWindowManager.syncStatusBarColor();
        setTimeout((): void => {
          FqWindowManager.syncStatusBarColor();
        }, 0);
      }
    })
    .dynamicHideTitleBar({
      hideBottomBuilder: this.isSearchBarScroller,
      mode: HideMode.SCROLL_UP_TO
    })
    .linearGradient(this.brandGradient())
  }

  /** 底部悬浮栏宽度档位：按窗口宽钳制。
   *  HDS 档位边界为 440vp——Pura X 等窗口恰为 440vp 的设备会踩中 medium(480) 档，
   *  栏体比屏幕还宽导致左右溢出；预留左右各 15vp 边距（对齐 360vp 手机 330 档的留白）。 */
  private cappedBarWidth(): HdsBarWidthRangeOptions {
    const avail: number = appState.windowWidthVp > 0 ? appState.windowWidthVp - 30 : Number.MAX_VALUE;
    return {
      smallWidth: Math.min(330, avail),
      mediumWidth: Math.min(480, avail),
      largeWidth: Math.min(560, avail),
    };
  }

  /** 品牌橙渐变背景；showBrandGradient 为 false（阅读页）时返回 undefined。 */
  private brandGradient(): LinearGradient | undefined {
    if (!this.showBrandGradient) {
      return undefined;
    }
    const options: LinearGradientOptions = {
      angle: 180,
      colors: [[FqColorUtils.withOpacity(appState.accentColor, 0.1), 0], [FqColorUtils.withOpacity(appState.accentColor, 0), 1]],
    };
    return options;
  }

  /** 底部悬浮操作栏：小说带听书/下载，其余类型仅主按钮（开始观看/收听/阅读）；reader 为阅读工具条。 */
  @Builder
  private ReadBar() {
    if (this.readBarKind === 'reader') {
      Row() {
        this.ReaderTool($r('sys.symbol.list_bullet'), '目录')
        this.ReaderBarDivider()
        this.ReaderTool($r('sys.symbol.chevron_left'), '上一章')
        this.ReaderBarDivider()
        this.ReaderTool($r('sys.symbol.chevron_right'), '下一章')
        this.ReaderBarDivider()
        this.ReaderTool($r('sys.symbol.textformat'), '设置')
      }
      .width('100%')
      .height(this.isShowBarController ? 'auto' : 0)
      .alignItems(VerticalAlign.Center)
      .transition(TransitionEffect.OPACITY.animation({duration: 300}))
    } else {
      Row() {
        if (this.readBarKind === 'book') {
        Row() {
          ForEach([$r('sys.symbol.headphones'), $r('sys.symbol.download')], (v: Resource, i: number) => {
            Column({ space: 3 }) {
              SymbolGlyph(v)
                .fontSize(19)
                .fontColor([$r('sys.color.icon_primary')])
              Text(i === 0 ? '听书' : '下载')
                .fontSize(10.5)
                .fontColor($r('sys.color.font_primary'))
            }
            .alignItems(HorizontalAlign.Center)
            .onClick(() => this.readerBarClick(i === 0 ? '听书' : '下载'))

            if (i === 0) {
              Divider()
                .vertical(true)
                .strokeWidth(0.5)
                .height(22)
                .color($r('sys.color.comp_divider'))
                .margin({ left: 14, right: 14 })
            }
          })
        }

        Divider()
          .vertical(true)
          .strokeWidth(0.5)
          .height(22)
          .color($r('sys.color.comp_divider'))
          .margin({ left: 14, right: 14 })
      }

      Row({ space: 8 }) {
        SymbolGlyph(this.readBarIcon())
          .fontSize(19)
          .fontColor([$r('sys.color.icon')])
        Text(this.readBarLabel())
          .fontSize(15.5)
          .fontWeight(FontWeight.Bold)
          .fontColor($r('sys.color.font'))
      }
      .layoutWeight(1)
      .height(48)
      .borderRadius(24)
      .justifyContent(FlexAlign.Center)
      /*.linearGradient(this.readBarKind === 'book' ? {
        angle: 90,
        colors: [[appState.accentColor, 0], ['#E4432E', 1]],
      } : undefined)*/
      .onClick(() => this.readerBarClick(this.readBarActionLabel()))
    }
    .width('100%')
      .padding({ left: this.readBarKind != 'book' ? 0 : 10 })
      .borderRadius(24)
      .alignItems(VerticalAlign.Center)
      .justifyContent(FlexAlign.SpaceBetween)
    }
  }

  /** 阅读页悬浮条工具键（对齐听书/下载小键样式），点击按文案分发 readerBarClick。 */
  @Builder
  private ReaderTool(icon: Resource, label: string) {
    Column({ space: 3 }) {
      SymbolGlyph(icon)
        .fontSize(19)
        .fontColor([this.barForegroundColor ?? $r('sys.color.icon_primary')])
      Text(label)
        .fontSize(10.5)
        .fontColor(this.barForegroundColor ?? $r('sys.color.font_primary'))
    }
    .alignItems(HorizontalAlign.Center)
    .layoutWeight(1)
    .onClick(() => {
      this.readerBarClick(label);
    })
  }

  /** 阅读页悬浮条键间分隔线。 */
  @Builder
  private ReaderBarDivider() {
    Divider()
      .vertical(true)
      .strokeWidth(0.5)
      .height(22)
      .color(this.barForegroundColor !== undefined
        ? '#33FFFFFF' : $r('sys.color.comp_divider'))
  }

  /** 主按钮文案：观看 / 收听 / 阅读（对齐 fqapp _readLabel）。 */
  private readBarLabel(): string {
    if (this.readBarKind === 'video' || this.readBarKind === 'manju') {
      return '开始观看';
    }
    if (this.readBarKind === 'audio') {
      return '开始收听';
    }
    return '开始阅读';
  }

  /** 主按钮点击回调标识（页面据此区分动作）。 */
  private readBarActionLabel(): string {
    if (this.readBarKind === 'video' || this.readBarKind === 'manju') {
      return '观看';
    }
    if (this.readBarKind === 'audio') {
      return '收听';
    }
    return '阅读';
  }

  /** 主按钮图标：按内容类型区分（对齐 fqapp homeKindIcon）。 */
  private readBarIcon(): Resource {
    if (this.readBarKind === 'video' || this.readBarKind === 'manju') {
      return $r('sys.symbol.film');
    }
    if (this.readBarKind === 'audio') {
      return $r('sys.symbol.headphones');
    }
    if (this.readBarKind === 'manga') {
      return $r('sys.symbol.book_pages');
    }
    return $r('sys.symbol.book');
  }
}

/**
 * 双击回顶部 y 轴偏移值（标题栏 56）
 */
export function ScrollToTopYOffset(yOffset?: number): number {
  if (yOffset) {
    return -(appState.topRect + 56 + yOffset)
  } else {
    return -(appState.topRect + 56)
  }
}
