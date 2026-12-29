/**
 * 全局应用状态：NavPathStack 与当前 Tab 索引统一持于此单例
 * （对齐 musicfreeOH AppState 模式，页面通过 appState.pageInfos 路由）。
 */
import { hdsMaterial } from "@kit.UIDesignKit";
import { window } from '@kit.ArkUI';
import { common } from '@kit.AbilityKit';

@ObservedV2
export class AppState {
  /** 全局导航栈（Navigation 根节点使用） */
  @Trace pageInfos: NavPathStack = new NavPathStack();
  @Trace currTabsIndex: number = 0;
  /** 状态栏避让高度（vp，全屏沉浸模式下由 EntryAbility 跟踪） */
  @Trace topRect: number = 0;
  /** 状态栏可见期间的最大避让高度（vp）：阅读页隐藏状态栏后仍覆盖摄像头孔条，眉页定位用 */
  @Trace maxTopRect: number = 0;
  /** 底部手势区避让高度（vp） */
  @Trace bottomRect: number = 0;
  /** 屏幕物理宽度（px，启动时由 EntryAbility 同步） */
  @Trace screenWidth: number = 0;
  /** 屏幕物理高度（px，启动时由 EntryAbility 同步） */
  @Trace screenHeight: number = 0;
  /** 当前窗口宽度（vp，EntryAbility 跟踪；PC 侧边栏布局判定用） */
  @Trace windowWidthVp: number = 0;
  /** 当前窗口高度（vp，EntryAbility 跟踪；播控球 Y 轴拖动钳制用） */
  @Trace windowHeightVp: number = 0;
  /** 物理屏宽度（vp，与窗口宽度差值判定是否以自由窗口方式运行） */
  @Trace displayWidthVp: number = 0;
  /** 2in1 系统三键（最小化/最大化/关闭）避让宽度（vp；0 = 无窗口三键形态） */
  @Trace decorButtonWidth: number = 0;
  /** 主窗口形态（EntryAbility 经 windowStatusChange 跟踪；平板 PcTitleBar 仅自由多窗形态显示） */
  @Trace windowStatus: window.WindowStatusType = window.WindowStatusType.UNDEFINED;
  /** PC 侧边栏展开/收起（PcSideBar 宽度切换） */
  @Trace sidebarExpanded: boolean = true;
  /** 播放页清屏播放时隐藏 PC 窗口顶栏（PcTitleBar），画面占满整个窗口。 */
  @Trace hidePcTitleBar: boolean = false;
  // 是否开启模糊
  @Trace isForegroundBlur: boolean = false;
  /** 前景模糊引用计数（sheet/弹窗呼出 push、消失 pop；归零自动关闭，二级弹层互不影响）。 */
  private foregroundBlurCount: number = 0;

  /** 前景模糊计数 +1（sheet/弹窗 onWillAppear 调用；计数 >0 即开启模糊）。 */
  public pushForegroundBlur(): void {
    this.foregroundBlurCount++;
    this.isForegroundBlur = true;
  }

  /** 前景模糊计数 -1（sheet/弹窗 onWillDisappear 调用；归零才关闭，二级弹层关闭不影响底层模糊）。 */
  public popForegroundBlur(): void {
    if (this.foregroundBlurCount > 0) {
      this.foregroundBlurCount--;
    }
    if (this.foregroundBlurCount === 0) {
      this.isForegroundBlur = false;
    }
  }
  // 设备断点获取
  @Trace WidthBp: number = 1
  @Trace HeightBp: number = 1

  // PC 布局路由退场渐隐参数（仅 PcMainLayout 的 customNavContentTransition 驱动；
  // CommonNav 路由实例绑定 opacity，内嵌 tab 实例旁路；手机端恒为 1）
  @Trace pcNavExitOpacity: number = 1;

  // 沉浸光感参数
  @Trace materialLevel: hdsMaterial.MaterialLevel = hdsMaterial.MaterialLevel.ADAPTIVE;
  @Trace materialType: hdsMaterial.MaterialType = hdsMaterial.MaterialType.IMMERSIVE;

  // 智感握姿开关（持久化设置，FqAppSettingsStore 启动恢复，设置页切换时更新）
  @Trace smartReachEnabled: boolean = false;

  /** 智感握姿当前握持手（'right' 默认 / 'left' 左手握持）：FqSmartReach 订阅系统握持手识别更新，
   *  播控球侧位与 HdsTabs handedness 适配据此渲染。 */
  @Trace holdingHand: string = 'right';

  /** 批量多选模式（书架页长按进入）：主 TabBar 随之隐藏（barHeight 0/56，参考阅读页底栏模式） */
  @Trace isBatchMode: boolean = false;

  /** 批量多选当前勾选 id（书架页单源维护，碰一碰/隔空手势分享所选用） */
  @Trace batchSelectedIds: string[] = [];

  /** 全局悬浮播控球隐藏标记：播放器/听书页经 CommonNav onShown 声明，Index 据此显隐球体。 */
  @Trace hidePlaybackBall: boolean = false;

  /** 跟读阅读页存活标记：ReaderPage 挂载/显示时按 listenAlong 写入、销毁时清零，
   *  播控球据此把「进入听书页」改为覆盖进入，避免 跟读↔听书 经球体来回切换无限叠栈。 */
  @Trace listenAlongReading: boolean = false;

  /** 应用当前生效是否深色模式（EntryAbility 启动与 onConfigurationUpdate 同步，含应用强制深浅） */
  @Trace isDark: boolean = false;

  /** 系统真实深浅色（系统切换/配置更新同步；阅读页跟随软件设置判色用） */
  @Trace systemDark: boolean = false;

  /** 阅读页是否正在临时锁定应用 colorMode（true 时配置更新不代表系统真实深浅） */
  public readerColorModeLocked: boolean = false;

  /** 阅读设置 / 漫画设置弹窗是否打开（打开时隐藏阅读页与漫画页左右侧边快捷控件） */
  @Trace settingsDialogVisible: boolean = false;

  /** 主题色 key（外观设置；'' = 跟随系统，默认 'orange' 番茄橙；持久化于 FqAppSettingsStore） */
  @Trace themeColorKey: string = 'orange';

  /** 全局主题色（所有高亮 / 选中 / 强调色统一引用；资源定义深浅自适应，
   *  半透明变体经 FqColorUtils.withOpacity(appState.accentColor, x) 派生） */
  @Trace accentColor: ResourceColor = $r('app.color.theme_color_orange');

  /** 音量键翻页开关（设置页/小说阅读/漫画阅读三处开关实时同步；
   *  持久化于 FqReaderStore，EntryAbility 启动时初始化，写入统一走 FqReaderStore.saveVolumeKeyPaging）。 */
  @Trace volumeKeyPaging: boolean = false;

  /** 屏幕区域点击翻页模式（0 右翻页：右侧点击下一页 / 1 左翻页：左侧点击下一页 /
   *  2 智感握姿：握持手一侧点击下一页 / 3 双手翻页：左右两侧点击均为下一页；小说阅读/漫画阅读触区点击实时读取；
   *  持久化于 FqReaderStore，EntryAbility 启动时初始化，写入统一走 FqReaderStore.saveTapPagingMode）。 */
  @Trace tapPagingMode: number = 0;

  /** 点击书籍直接进入阅读档位（0 关闭 / 1 仅书架生效 / 2 全局生效；
   *  点小说/漫画跳过详情页，从上次进度直接开读；
   *  持久化于 FqAppSettingsStore，写入统一走 FqAppSettingsStore.setDirectReadMode）。 */
  @Trace directReadMode: number = 0;

  /** 首页样式（0 今日焦点 / 1 排行榜立体书架 / 2 两者共存；首页顶部内容据此响应式切换；
   *  持久化于 FqAppSettingsStore，写入统一走 FqAppSettingsStore.setHomeStyle）。 */
  @Trace homeStyle: number = 0;

  /** 我的、设置页面显示样式（0 我的含设置入口 / 1 设置含我的入口 / 2 单独显示；
   *  主 Tab 可见列表与两页入口据此响应式切换；
   *  持久化于 FqAppSettingsStore，写入统一走 FqAppSettingsStore.setMineSettingsStyle）。 */
  @Trace mineSettingsStyle: number = 2;

  /** 启用短剧页开关（关=底部隐藏短剧页签，主 Tab 可见列表据此响应式切换；
   *  持久化于 FqAppSettingsStore，写入统一走 FqAppSettingsStore.setDramaPageEnabled）。 */
  @Trace dramaPageEnabled: boolean = true;

  /** 悬浮底栏是否跟随滑动显隐（开=上滑隐藏、下滑显示；关=滚动时始终显示；
   *  持久化于 FqAppSettingsStore，写入统一走 FqAppSettingsStore.setTabBarFollowScrollEnabled）。 */
  @Trace tabBarFollowScroll: boolean = true;

  /** 开启书源发现页签（开=底部在首页与短剧之间新增「发现」页签，主 Tab 可见列表据此响应式切换；
   *  持久化于 FqAppSettingsStore，写入统一走 FqAppSettingsStore.setLegadoExploreTabEnabled）。 */
  @Trace legadoExploreTabEnabled: boolean = false;

  /** 按账号个性化推荐开关（开=携带本机已登录红果/番茄 Cookie 走纯 ArkTS 签名直连上游推荐流；
   *  关或未登录时回退匿名流；持久化于 FqAppSettingsStore）。 */
  @Trace personalRecommend: boolean = false;

  /** 账号个性化推荐账号选择（'auto' 番茄优先 / 'fanqie' 番茄 / 'hongguo' 红果；
   *  双账号登录时据此决定推荐用哪个账号；持久化于 FqAppSettingsStore）。 */
  @Trace personalRecommendAccount: string = 'auto';

  /** 短剧页当前频道下标（0 推荐 / 1 看剧 / 2 漫剧 / 3 最近 / 4 收藏）：
   *  仅 0（推荐全屏视频流）为深底沉浸面，1-4 跟随应用深浅色与主题色渐变；
   *  底栏渐变遮罩/图标配色与状态栏前景色据此联动。 */
  @Trace dramaChannelIndex: number = 0;

  /** 静默检查更新发现的 GitHub 新版本号（空 = 暂无更新；设置页「关于」红点与关于页新版本标签共用）。 */
  @Trace latestVersion: string = '';

  /** PC 沉浸全屏（视频「全屏观看」）：窗口 maximize(ENTER_IMMERSIVE) 期间，
   *  PcMainLayout 据此隐藏顶部标题栏与左侧导航栏，内容区铺满全屏。 */
  @Trace pcImmersiveFullscreen: boolean = false;

  /** 隐藏 PC 左侧主导航栏（播放页等沉浸内容页 onShown 置位、onHidden/离页复位；
   *  仅 PcMainLayout 消费，手机布局不受影响）。 */
  @Trace hidePcSideNav: boolean = false;

  /** 主 Ability 上下文（EntryAbility 注入：退出应用 terminateSelf 用）。 */
  public abilityContext: common.UIAbilityContext | null = null;

  /** 切后台主动暂停回调列表（关闭后台播放时 EntryAbility onBackground 调用；
   * 播放页 aboutToAppear 注册、aboutToDisappear 注销）。 */
  public backgroundPauseHandlers: Array<() => void> = [];

  /** 应用是否在后台（EntryAbility onBackground/onForeground 置位；
   * 播放页画中画 onHidden 延迟判定用：切后台保持武装让小窗拉起）。 */
  public appInBackground: boolean = false;

  /** 主 Tab 切换回调（Index 注入 tabsController.changeIndex；页面内跳转一级 Tab 用，如我的-应用设置）。 */
  public switchMainTab: ((index: number) => void) | null = null;
}

export const appState: AppState = new AppState();
