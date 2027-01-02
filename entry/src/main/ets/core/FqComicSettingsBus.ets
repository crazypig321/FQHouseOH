/**
 * 漫画设置弹窗数据总线：公共弹窗宿主在 Index（utils/DialogUtils 模式），
 * 漫画页存活期间镜像翻页方式（@Trace 驱动弹窗内容实时刷新）并注册变更处理器；
 * 变更动作（切换渲染模式/持久化）仍由漫画页完成。
 */
@ObservedV2
export class FqComicSettingsBus {
  /** 漫画翻页方式：0 仿真 / 1 覆盖 / 2 上下滚动。 */
  @Trace comicFlipIndex: number = 0;
  /** 漫画屏幕方向：0 跟随系统 / 1 竖屏 / 2 横屏。 */
  @Trace screenOrientation: number = 0;
  /** 漫画翻页模式是否显示眉页眉脚（默认显示；关闭 = 区高清零沉浸全屏）。 */
  @Trace showHeaderFooter: boolean = true;
  /** 漫画眉页上下偏移（vp，-20~20，正值向下）。 */
  @Trace headerOffsetVp: number = 0;
  /** 漫画眉脚上下偏移（vp，-20~20，正值向下）。 */
  @Trace footerOffsetVp: number = 0;
  /** 漫画翻页模式超分增强开关（镜像 FqReaderStore.comicSuperResolution）。 */
  @Trace srEnabled: boolean = false;
  /** 超分能力是否可用（设备不支持/探测失败为 false，设置弹窗隐藏该条目）。 */
  @Trace srSupported: boolean = false;
  /** 漫画页注册的变更处理器（aboutToAppear 注册、aboutToDisappear 注销）。 */
  public handler: FqComicSettingsHandler | null = null;
}

/** 漫画设置变更处理器（漫画页实现：切换翻页模式并持久化，随后回写总线）。 */
export interface FqComicSettingsHandler {
  changeFlip: (index: number) => void;
  /** 切换屏幕方向：应用系统方向并持久化，随后回写总线。 */
  changeScreenOrientation: (mode: number) => void;
  /** 调整眉页/眉脚上下偏移：持久化并驱动浮层 translate 实时更新。 */
  pageLayoutChange: (headerOffsetVp: number, footerOffsetVp: number) => void;
  /** 切换是否显示眉页眉脚：持久化并重算区高（图片重排一次）。 */
  showHeaderFooterChange: (show: boolean) => void;
  /** 切换超分增强开关：持久化并对当前槽位立即发起超分请求。 */
  srEnabledChange: (on: boolean) => void;
}

export const fqComicSettingsBus: FqComicSettingsBus = new FqComicSettingsBus();
