/**
 * 阅读设置弹窗数据总线：公共弹窗宿主在 Index（utils/DialogUtils 模式），
 * 阅读页存活期间镜像设置值（@Trace 驱动弹窗内容实时刷新）并注册变更处理器；
 * 变更动作（重排/持久化/换字体）仍由阅读页完成。
 */
import { FqCustomReaderFont, FqCustomReaderTheme } from './FqReaderStore';

@ObservedV2
export class FqReaderSettingsBus {
  @Trace fontSize: number = 19;
  @Trace lineHeight: number = 1.9;
  @Trace themeIndex: number = 0;
  @Trace flipIndex: number = 0;
  /** 双页栏布局（0 自动 / 1 单栏 / 2 双栏）。 */
  @Trace columnMode: number = 1;
  @Trace fontIndex: number = 0;
  @Trace showParagraphComment: boolean = true;
  /** 阅读页自动翻页开关与间隔（秒/页）。 */
  @Trace autoPageTurn: boolean = false;
  @Trace autoPageTurnSeconds: number = 15;
  /** 段评气泡颜色（空 = 跟随主题默认图标色）。 */
  @Trace paragraphCommentColor: string = '';
  /** 段评气泡样式（0 圆角 / 1 方形 / 2 胶囊 / 3 五角星 / 4 心形 / 5 六边形）。 */
  @Trace paragraphCommentStyle: number = 0;
  /** 对话高亮色（空 = 关闭；#RRGGBB / #AARRGGBB）。 */
  @Trace dialogueHighlightColor: string = '';
  /** 对话高亮底色开关（三开关可组合，全关 = 关闭高亮）。 */
  @Trace dialogueBgOn: boolean = true;
  /** 对话高亮下划线开关（线型见 dialogueUnderlineStyle）。 */
  @Trace dialogueUnderlineOn: boolean = false;
  /** 对话高亮字色开关。 */
  @Trace dialogueFontColorOn: boolean = false;
  /** 下划线线型（0 实线 / 1 双线 / 2 点线 / 3 虚线 / 4 波浪线）。 */
  @Trace dialogueUnderlineStyle: number = 0;
  /** 自定义阅读主题列表（镜像阅读页，数组整体替换驱动刷新）。 */
  @Trace customThemes: FqCustomReaderTheme[] = [];
  /** 当前选中的自定义主题 id（themeIndex=3 时生效）。 */
  @Trace customThemeId: string = '';
  /** 自定义阅读字体列表（镜像阅读页，数组整体替换驱动刷新）。 */
  @Trace customFonts: FqCustomReaderFont[] = [];
  /** 当前选中的自定义字体 id（fontIndex=3 时生效）。 */
  @Trace customFontId: string = '';
  /** 系统字体族名（fontIndex=4 时生效；空 = 未选择）。 */
  @Trace systemFontFamily: string = '';
  /** 眉页上下偏移（vp，-60~60，默认 0；正值向下）。 */
  @Trace headerOffsetVp: number = 0;
  /** 眉脚上下偏移（vp，-60~60，默认 0；正值向下）。 */
  @Trace footerOffsetVp: number = 0;
  /** 正文左右避让距离（vp，0~60，默认 0）。 */
  @Trace sideAvoidVp: number = 0;
  /** 阅读页注册的变更处理器（aboutToAppear 注册、aboutToDisappear 注销）。 */
  public handler: FqReaderSettingsHandler | null = null;
}

/** 阅读设置变更处理器（阅读页实现：更新本地状态、持久化并按需重排，随后回写总线）。 */
export interface FqReaderSettingsHandler {
  changeFontSize: (delta: number) => void;
  changeLineHeight: (delta: number) => void;
  /** 切换预设主题（-1 跟随系统 / 0 纸白 / 1 米黄 / 2 夜间）。 */
  changeTheme: (index: number) => void;
  changeFont: (index: number) => void;
  changeFlip: (index: number) => void;
  /** 切换双页栏布局（0 自动 / 1 单栏 / 2 双栏；阅读页保位重排）。 */
  changeColumnMode: (mode: number) => void;
  changeShowParagraphComment: (on: boolean) => void;
  /** 自动翻页开关 / 间隔（秒/页）。 */
  changeAutoPageTurn: (on: boolean) => void;
  changeAutoPageTurnSeconds: (seconds: number) => void;
  /** 段评气泡颜色（空串 = 跟随主题默认图标色）。 */
  changeParagraphCommentColor: (color: string) => void;
  /** 段评气泡样式（0 圆角 / 1 方形 / 2 胶囊 / 3 五角星 / 4 心形 / 5 六边形）。 */
  changeParagraphCommentStyle: (style: number) => void;
  /** 对话高亮选色（空串 = 关闭高亮）。 */
  changeDialogueHighlightColor: (color: string) => void;
  /** 切换对话高亮形式组合（底色/下划线/字色开关，全关 = 关闭）。 */
  changeDialogueForms: (bgOn: boolean, underlineOn: boolean, fontColorOn: boolean) => void;
  /** 选择对话高亮下划线线型（0-4 对应 TextDecorationStyle 五种线型）。 */
  changeDialogueUnderlineStyle: (style: number) => void;
  /** 眉页/眉脚上下偏移与左右避让（vp；全局默认值）。 */
  changePageLayoutOffsets: (headerOffsetVp: number, footerOffsetVp: number, sideAvoidVp: number) => void;
  /** 图库选图新增自定义主题并选中。 */
  pickCustomTheme: () => void;
  /** 选中指定自定义主题（themeIndex 切到 3）。 */
  selectCustomTheme: (id: string) => void;
  /** 长按自定义主题：打开编辑弹窗（名称/字色/字号/字体/行距/删除）。 */
  editCustomTheme: (id: string) => void;
  /** 字体行「添加」chip：文档选择器选 ttf/otf/ttc → 拷入 Download/包名/fonts/ → 新增条目并选中。 */
  pickCustomFont: () => void;
  /** 选中指定自定义字体（fontIndex 切到 3）。 */
  selectCustomFont: (id: string) => void;
  /** 选择系统字体族（fontIndex 切到 4；系统已装载，直接引用）。 */
  selectSystemFont: (family: string) => void;
  /** 长按自定义字体：确认后删除字体文件与条目（删除当前使用项时回退系统字体）。 */
  removeCustomFont: (id: string) => void;
}

export const fqReaderSettingsBus: FqReaderSettingsBus = new FqReaderSettingsBus();
