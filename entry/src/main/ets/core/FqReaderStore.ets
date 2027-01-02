/**
 * 阅读进度与阅读设置持久化（preferences，参考 musicfreeOH KVStore 用法）：
 * - 进度：每本书 { chapterIndex, domPos }（Reader Kit pageShow 的 startDomPos）。
 * - 设置：字号/行距/主题/翻页方式，全局共享，内存单例 + 落盘。
 */

import preferences from '@ohos.data.preferences';
import { common } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { fileIo } from '@kit.CoreFileKit';
import { image } from '@kit.ImageKit';
import { fqAsRecord, fqAsArray, fqKeys, fqStr, fqNum } from './FqJson';
import { appState } from '../entryability/AppState';
import { fqStoreBus } from './FqStoreBus';

const FQ_READER_STORE_NAME: string = 'fq_reader';
const FQ_READER_KEY_SETTINGS: string = 'settings';
const FQ_READER_KEY_PROGRESS: string = 'progress_';
const FQ_READER_KEY_PAGES: string = 'pages_';
const FQ_READER_KEY_READ: string = 'read_';
/** 自动翻页间隔范围与默认值（秒/页）。 */
export const FQ_AUTO_PAGE_TURN_MIN_SECONDS: number = 5;
export const FQ_AUTO_PAGE_TURN_MAX_SECONDS: number = 60;
export const FQ_AUTO_PAGE_TURN_DEFAULT_SECONDS: number = 15;
/** 自定义主题背景图压缩参数（导入即压缩，控制沙箱与备份内嵌体积）。 */
const FQ_THEME_BG_MAX_EDGE: number = 1440;
const FQ_THEME_BG_JPEG_QUALITY: number = 85;
/** 眉页/眉脚上下偏移（vp）范围与默认值（正值向下）。 */
export const FQ_PAGE_ZONE_OFFSET_MIN_VP: number = -20;
export const FQ_PAGE_ZONE_OFFSET_MAX_VP: number = 20;
/** 正文左右避让距离（vp）范围与默认值（叠加在基础边距上）。 */
export const FQ_PAGE_SIDE_AVOID_MIN_VP: number = 0;
export const FQ_PAGE_SIDE_AVOID_MAX_VP: number = 60;

/** 眉页/眉脚偏移钳制（非法值回退 0；取整）。 */
export function fqClampPageZoneOffset(value: number): number {
  if (!Number.isFinite(value)) {
    return 0;
  }
  return Math.min(FQ_PAGE_ZONE_OFFSET_MAX_VP,
    Math.max(FQ_PAGE_ZONE_OFFSET_MIN_VP, Math.round(value)));
}

/** 左右避让距离钳制（非法值回退 0；取整）。 */
export function fqClampPageSideAvoid(value: number): number {
  if (!Number.isFinite(value)) {
    return 0;
  }
  return Math.min(FQ_PAGE_SIDE_AVOID_MAX_VP,
    Math.max(FQ_PAGE_SIDE_AVOID_MIN_VP, Math.round(value)));
}

/** 自定义颜色名称最大长度（字）。 */
export const FQ_CUSTOM_COLOR_NAME_MAX: number = 8;
/** 自定义颜色色板条数上限（对话高亮色板与字色板共用）。 */
export const FQ_CUSTOM_COLOR_MAX_COUNT: number = 50;

/** 自定义颜色条目（hex 为唯一键，name 空 = 未命名）。 */
export class FqCustomColor {
  color: string = '';
  name: string = '';

  constructor(color: string = '', name: string = '') {
    this.color = color;
    this.name = name;
  }
}

/** 单书阅读进度。 */
export class FqReaderProgress {
  readonly chapterIndex: number;
  readonly domPos: string;
  /** 整书阅读百分比 0..100（书架封面角标用）；-1 = 未记录。 */
  readonly percent: number;
  /** 最近一次写入时间戳（ms）；0 = 旧记录未记录（听书→阅读同步取较新者）。 */
  readonly updatedAt: number;

  constructor(chapterIndex: number, domPos: string, percent: number = -1,
    updatedAt: number = 0) {
    this.chapterIndex = chapterIndex;
    this.domPos = domPos;
    this.percent = percent;
    this.updatedAt = updatedAt > 0 ? Math.trunc(updatedAt) : 0;
  }
}

/** 阅读设置（构造即默认值）。 */
export class FqReaderSettings {
  fontSize: number = 19;
  lineHeight: number = 1.9;
  /** -1 跟随系统深浅色 / 0 纸白 / 1 米黄 / 2 青绿 / 3 夜间 / 4 自定义主题（customThemeId 指定）。 */
  themeIndex: number = -1;
  /** 0 仿真翻页 / 1 横滑翻页 / 2 上下滚动。 */
  flipIndex: number = 0;
  /** 双页栏布局：0 自动（≥840vp 横屏双栏）/ 1 单栏（默认）/ 2 双栏（≥420vp）。
   *  默认单栏保证旧用户分页零变化；仅分页阅读生效（上下滚动恒单栏）。 */
  columnMode: number = 1;
  /** 漫画翻页方式：0 仿真 / 1 覆盖 / 2 上下滚动。 */
  comicFlipIndex: number = 0;
  /** 字体档位：0 系统（跟随系统字体设置）/ 1 书宋 / 2 黑体 / 3 自定义（customFontId）/ 4 系统字体（systemFontFamily）。 */
  fontIndex: number = 0;
  /** 段评显示开关（关闭后不显示段评气泡与计数，重新分页）。 */
  showParagraphComment: boolean = true;
  /** 段评气泡颜色（空 = 跟随主题默认图标色；#RRGGBB / #AARRGGBB）。 */
  paragraphCommentColor: string = '';
  /** 段评气泡样式（0 圆角 / 1 方形 / 2 胶囊 / 3 五角星 / 4 心形 / 5 六边形）。 */
  paragraphCommentStyle: number = 0;
  /** 音量键翻页开关（阅读页/漫画页共用；分页模式拦截音量上/下 = 上/下一页，上下滚动模式不拦截）。 */
  volumeKeyPaging: boolean = false;
  /** 阅读页自动翻页开关（呼出菜单/弹窗/sheet 时自动暂停）。 */
  autoPageTurn: boolean = false;
  /** 自动翻页间隔（秒/页，5-60）。 */
  autoPageTurnSeconds: number = FQ_AUTO_PAGE_TURN_DEFAULT_SECONDS;
  /** 屏幕区域点击翻页模式（阅读页/漫画页共用；0 右翻页 / 1 左翻页 / 2 智感握姿随握持手 / 3 双手翻页左右均下一页）。 */
  tapPagingMode: number = 0;
  /** 漫画阅读页屏幕方向（0 跟随系统：四向可转且受系统旋转锁定约束 / 1 竖屏 / 2 横屏）。 */
  comicScreenOrientation: number = 0;
  /** 漫画眉页上下偏移（vp，-20~20，默认 0；正值向下，浮层 translate 定位不影响正文）。 */
  comicHeaderOffsetVp: number = 0;
  /** 漫画眉脚上下偏移（vp，-20~20，默认 0；正值向下，浮层 translate 定位不影响正文）。 */
  comicFooterOffsetVp: number = 0;
  /** 漫画翻页模式是否显示眉页眉脚（默认显示；关闭 = 区高清零、图片沉浸全屏；上下滚动模式本就无眉页眉脚）。 */
  comicShowHeaderFooter: boolean = true;
  /** 漫画翻页模式超分增强开关（端侧 AI 4 倍超分，默认关；滚动模式不生效）。 */
  comicSuperResolution: boolean = false;
  /** 阅读页/漫画页窗口亮度百分比（0-100；-1 = 未自定义，进入页面按当前屏幕实际亮度）。 */
  readerBrightness: number = -1;
  /** 阅读页/漫画页环境光自动亮度开关。 */
  readerAutoBrightness: boolean = false;
  /** 阅读页/漫画页跟随系统亮度开关（开启时滑块与自动亮度不可调，窗口亮度跟随系统）。 */
  readerFollowSystemBrightness: boolean = false;
  /** 小说阅读页阅读模式（-1 未设置按主题推导 / 0 跟随软件设置 / 1 深色 / 2 浅色）。 */
  readerAppearanceMode: number = -1;
  /** 漫画阅读页阅读模式（-1 未设置默认深色 / 0 跟随软件设置 / 1 深色 / 2 浅色）。 */
  comicAppearanceMode: number = -1;
  /** 自定义阅读主题列表（背景图/背景色 + 独立排版参数；themeIndex=4 生效）。 */
  customThemes: FqCustomReaderTheme[] = [];
  /** 当前选中的自定义主题 id（themeIndex=4 时生效；空 = 无选中）。 */
  customThemeId: string = '';
  /** 对话高亮色（空 = 关闭高亮；#RRGGBB / #AARRGGBB）。 */
  dialogueHighlightColor: string = '';
  /** 对话高亮底色开关（引号内文本涂底色；三开关可组合，全关 = 关闭高亮）。 */
  dialogueBgOn: boolean = true;
  /** 对话高亮下划线开关（引号内文本画下划线，线型见 dialogueUnderlineStyle）。 */
  dialogueUnderlineOn: boolean = false;
  /** 对话高亮字色开关（引号内文本染高亮色）。 */
  dialogueFontColorOn: boolean = false;
  /** 下划线线型（0 实线 / 1 双线 / 2 点线 / 3 虚线 / 4 波浪线，对应 TextDecorationStyle）。 */
  dialogueUnderlineStyle: number = 0;
  /** 自定义对话高亮色板（取色器新增色，新色在前；阅读设置「高亮对话」行共用）。 */
  customDialogueColors: FqCustomColor[] = [];
  /** 自定义段评色板（与对话高亮色板独立；段评设置弹窗共用）。 */
  customParagraphColors: FqCustomColor[] = [];
  /** 自定义主题背景色板（跨主题共用；主题编辑弹窗背景色行共用）。 */
  customBgColors: FqCustomColor[] = [];
  /** 自定义字色板（取色器新增字色，新色在前；阅读主题编辑弹窗字色列表共用）。 */
  customFontColors: FqCustomColor[] = [];
  /** 自定义阅读字体列表（Download/包名/fonts/ 下的字体文件；fontIndex=3 生效）。 */
  customFonts: FqCustomReaderFont[] = [];
  /** 当前选中的自定义字体 id（fontIndex=3 时生效；空 = 无选中）。 */
  customFontId: string = '';
  /** 系统字体族名（fontIndex=4 时生效；font.getUIFontConfig 列出的 family，空 = 未选择）。 */
  systemFontFamily: string = '';
  /** 眉页上下偏移（vp，-20~20，默认 0；正值向下）。 */
  headerOffsetVp: number = 0;
  /** 眉脚上下偏移（vp，-20~20，默认 0；正值向下）。 */
  footerOffsetVp: number = 0;
  /** 正文左右避让距离（vp，0~60，默认 0；叠加在基础左右边距上）。 */
  sideAvoidVp: number = 0;
}

/** 自定义阅读字体：条目（name 展示名 + fileName 文件名），文件本体存 Download/包名/fonts/。 */
export class FqCustomReaderFont {
  id: string = '';
  name: string = '';
  fileName: string = '';
}

/** 自定义主题的对话高亮配置（override=false 跟随全局阅读设置；true 时用本组形式/颜色）。 */
export class FqThemeDialogueConfig {
  /** 是否覆盖全局对话高亮设置（false = 跟随）。 */
  override: boolean = false;
  /** 底色形式开关。 */
  bgOn: boolean = true;
  /** 下划线形式开关。 */
  underlineOn: boolean = false;
  /** 字色形式开关。 */
  fontColorOn: boolean = false;
  /** 下划线线型（0-4）。 */
  underlineStyle: number = 0;
  /** 高亮颜色（空 = 关闭；#RRGGBB / #AARRGGBB）。 */
  color: string = '';

  clone(): FqThemeDialogueConfig {
    const cfg: FqThemeDialogueConfig = new FqThemeDialogueConfig();
    cfg.override = this.override;
    cfg.bgOn = this.bgOn;
    cfg.underlineOn = this.underlineOn;
    cfg.fontColorOn = this.fontColorOn;
    cfg.underlineStyle = this.underlineStyle;
    cfg.color = this.color;
    return cfg;
  }
}

/** 自定义阅读主题：浅色/深色双模式（各配背景图 + 独立排版参数，0/-1/空 = 跟随全局阅读设置）。 */
export class FqCustomReaderTheme {
  id: string = '';
  name: string = '自定义';
  /** 浅色模式背景图沙箱绝对路径（空 = 未设置浅色模式背景图）。 */
  lightBgPath: string = '';
  /** 浅色模式背景色（#RRGGBB，空 = 未设置；图片背景优先于背景色）。 */
  lightBgColor: string = '';
  /** 浅色模式正文字色（空 = 默认墨黑 #1F2329）。 */
  lightFontColor: string = '';
  /** 浅色模式字号（0 = 跟随全局）。 */
  lightFontSize: number = 0;
  /** 浅色模式字体档位（-1 = 跟随全局；3 = 自定义字体，配 lightCustomFontId；4 = 系统字体，配 lightSystemFontFamily）。 */
  lightFontIndex: number = -1;
  /** 浅色模式自定义字体 id（lightFontIndex=3 时生效）。 */
  lightCustomFontId: string = '';
  /** 浅色模式系统字体族名（lightFontIndex=4 时生效；空 = 未选择）。 */
  lightSystemFontFamily: string = '';
  /** 浅色模式行距（0 = 跟随全局）。 */
  lightLineHeight: number = 0;
  /** 浅色模式眉页上下偏移（lightHeaderOffsetOn=false 跟随全局）。 */
  lightHeaderOffset: number = 0;
  lightHeaderOffsetOn: boolean = false;
  /** 浅色模式眉脚上下偏移（lightFooterOffsetOn=false 跟随全局）。 */
  lightFooterOffset: number = 0;
  lightFooterOffsetOn: boolean = false;
  /** 浅色模式左右避让距离（lightSideAvoidOn=false 跟随全局）。 */
  lightSideAvoid: number = 0;
  lightSideAvoidOn: boolean = false;
  /** 浅色模式对话高亮配置（override=false 跟随全局）。 */
  lightDialogue: FqThemeDialogueConfig = new FqThemeDialogueConfig();
  /** 深色模式背景图沙箱绝对路径（空 = 未设置深色模式背景图）。 */
  darkBgPath: string = '';
  /** 深色模式背景色（#RRGGBB，空 = 未设置；图片背景优先于背景色）。 */
  darkBgColor: string = '';
  /** 深色模式正文字色（空 = 默认夜间灰 #9AA0A6）。 */
  darkFontColor: string = '';
  /** 深色模式字号（0 = 跟随全局）。 */
  darkFontSize: number = 0;
  /** 深色模式字体档位（-1 = 跟随全局；3 = 自定义字体，配 darkCustomFontId；4 = 系统字体，配 darkSystemFontFamily）。 */
  darkFontIndex: number = -1;
  /** 深色模式自定义字体 id（darkFontIndex=3 时生效）。 */
  darkCustomFontId: string = '';
  /** 深色模式系统字体族名（darkFontIndex=4 时生效；空 = 未选择）。 */
  darkSystemFontFamily: string = '';
  /** 深色模式行距（0 = 跟随全局）。 */
  darkLineHeight: number = 0;
  /** 深色模式眉页上下偏移（darkHeaderOffsetOn=false 跟随全局）。 */
  darkHeaderOffset: number = 0;
  darkHeaderOffsetOn: boolean = false;
  /** 深色模式眉脚上下偏移（darkFooterOffsetOn=false 跟随全局）。 */
  darkFooterOffset: number = 0;
  darkFooterOffsetOn: boolean = false;
  /** 深色模式左右避让距离（darkSideAvoidOn=false 跟随全局）。 */
  darkSideAvoid: number = 0;
  darkSideAvoidOn: boolean = false;
  /** 深色模式对话高亮配置（override=false 跟随全局）。 */
  darkDialogue: FqThemeDialogueConfig = new FqThemeDialogueConfig();
}

/** 模式背景齐备（该模式有背景图或背景色）。 */
export function fqCustomThemeModeSet(theme: FqCustomReaderTheme, dark: boolean): boolean {
  return dark
    ? (theme.darkBgPath.length > 0 || theme.darkBgColor.length > 0)
    : (theme.lightBgPath.length > 0 || theme.lightBgColor.length > 0);
}

/** 双模式主题当前应使用的模式：仅设深色背景 → 深；仅设浅色背景 → 浅；双设 → systemDark。 */
export function fqCustomThemeUseDark(theme: FqCustomReaderTheme, systemDark: boolean): boolean {
  if (!fqCustomThemeModeSet(theme, true)) {
    return false;
  }
  if (!fqCustomThemeModeSet(theme, false)) {
    return true;
  }
  return systemDark;
}

/** 双模式背景齐备（浅/深模式各有背景图或背景色其一）。 */
export function fqCustomThemeBothModesSet(theme: FqCustomReaderTheme): boolean {
  return fqCustomThemeModeSet(theme, false) && fqCustomThemeModeSet(theme, true);
}

/** 字色规范化：仅收 6 位 #RRGGBB（8 位视为 #AARRGGBB 取 RGB 段），非法返回空串。 */
export function fqNormalizeThemeFontColor(value: string): string {
  const text: string = value.trim();
  if (/^#[0-9A-Fa-f]{6}$/.test(text)) {
    return text;
  }
  if (/^#[0-9A-Fa-f]{8}$/.test(text)) {
    return `#${text.substring(3)}`;
  }
  return '';
}

/** 对话高亮色规范化：#RRGGBB / #AARRGGBB 均可（含透明度供底色浓度），非法返回空串。 */
export function fqNormalizeDialogueColor(value: string): string {
  const text: string = value.trim();
  if (/^#[0-9A-Fa-f]{6}$/.test(text) || /^#[0-9A-Fa-f]{8}$/.test(text)) {
    return text;
  }
  return '';
}

/** 自定义颜色名称规范化：裁空白并限制最大长度（8 字）。 */
export function fqNormalizeCustomColorName(name: string): string {
  return name.trim().substring(0, FQ_CUSTOM_COLOR_NAME_MAX);
}

/** 对话高亮底色半透明化：底色形式渲染用（#RRGGBB 补 4D ≈ 30% alpha；#AARRGGBB alpha > 50% 底色过浓
 *  会盖住文字，钳到预设 4D；alpha ≤ 50% 再乘 0.75 降一档，底色比自选色更淡）。 */
export function fqSemiDialogueColor(color: string): string {
  if (color.length === 9) {
    const alpha: number = parseInt(color.substring(1, 3), 16);
    if (alpha > 0x80) {
      return `#4D${color.substring(3)}`;
    }
    const scaled: number = Math.round(alpha * 0.75);
    const hex: string = scaled <= 0 ? '00' : scaled.toString(16).toUpperCase().padStart(2, '0');
    return `#${hex}${color.substring(3)}`;
  }
  if (color.length === 7) {
    return `#4D${color.substring(1)}`;
  }
  return color;
}

/** 对话高亮下划线线型（下标与 settings.dialogueUnderlineStyle 对应）。 */
export const FQ_DIALOGUE_DECORATION_STYLES: TextDecorationStyle[] = [
  TextDecorationStyle.SOLID, TextDecorationStyle.DOUBLE, TextDecorationStyle.DOTTED,
  TextDecorationStyle.DASHED, TextDecorationStyle.WAVY,
];

/** 对话高亮下划线线型标签（与 FQ_DIALOGUE_DECORATION_STYLES 下标对应）。 */
export const FQ_DIALOGUE_DECORATION_STYLE_LABELS: string[] = ['实线', '双线', '点线', '虚线', '波浪线'];

/** 对话高亮预设色（实色：下划线/字色直接使用，底色渲染时派生半透明；标签与色值一一对应）。 */
export const FQ_DIALOGUE_COLORS: string[] = ['#FFD54F', '#81C784', '#64B5F6', '#4DD0E1', '#F06292', '#BA68C8'];
export const FQ_DIALOGUE_COLOR_LABELS: string[] = ['黄色', '绿色', '蓝色', '青色', '粉色', '紫色'];

/** 段评气泡预设色（与正文文字色同系的墨色/灰阶色板；空串 = 跟随正文文字色，单独在 UI 首项提供）。 */
export const FQ_PARAGRAPH_COMMENT_COLORS: string[] = [
  '#1F2329', '#3E2F1C', '#273128', '#4E5A66', '#6E6259', '#8A8F99', '#B8B2A8', '#E8E2D8'
];
export const FQ_PARAGRAPH_COMMENT_COLOR_LABELS: string[] = [
  '墨黑', '深棕', '墨绿', '蓝灰', '棕灰', '中灰', '浅灰', '米白'
];

/** 段评气泡样式标签（下标与 paragraphCommentStyle 对应，图标目录见 FqBubbleIcon）。 */
export const FQ_PARAGRAPH_COMMENT_STYLE_LABELS: string[] = ['圆角', '方形', '胶囊', '五角星', '心形', '六边形'];

/** 主题对话高亮配置序列化（FqThemeDialogueConfig → JSON 记录；override=false 只写 override）。 */
export function fqThemeDialogueToRecord(cfg: FqThemeDialogueConfig): Record<string, Object> {
  const rec: Record<string, Object> = {};
  rec['override'] = cfg.override;
  if (!cfg.override) {
    return rec;
  }
  rec['bgOn'] = cfg.bgOn;
  rec['underlineOn'] = cfg.underlineOn;
  rec['fontColorOn'] = cfg.fontColorOn;
  rec['underlineStyle'] = cfg.underlineStyle;
  rec['color'] = cfg.color;
  return rec;
}

function fqClampThemeName(value: string): string {
  const text: string = value.trim().substring(0, 12);
  return text.length > 0 ? text : '自定义';
}

function fqClampThemeFontSize(value: number): number {
  if (!Number.isFinite(value) || value <= 0) {
    return 0;
  }
  return fqClampFontSize(value);
}

function fqClampThemeLineHeight(value: number): number {
  if (!Number.isFinite(value) || value <= 0) {
    return 0;
  }
  return fqClampLineHeight(value);
}

function fqClampFontSize(value: number): number {
  return Math.min(32, Math.max(12, Math.round(value)));
}

function fqClampLineHeight(value: number): number {
  return Math.min(2.6, Math.max(1.2, Math.round(value * 10) / 10));
}

export class FqReaderStore {
  private static pref: preferences.Preferences | null = null;
  private static settings: FqReaderSettings = new FqReaderSettings();
  private static filesDir: string = '';
  /** 进度内存缓存（bookId → 进度实例；字段全 readonly 安全共享，写入点同步更新，
   *  消灭书架重建/阅读页高频读取的重复 getSync + JSON.parse）。 */
  private static progressCache: Map<string, FqReaderProgress> = new Map<string, FqReaderProgress>();

  public static init(context: common.Context): void {
    FqReaderStore.filesDir = context.filesDir;
    if (FqReaderStore.pref !== null) {
      return;
    }
    try {
      FqReaderStore.pref = preferences.getPreferencesSync(context, { name: FQ_READER_STORE_NAME });
    } catch (error) {
      FqReaderStore.pref = null;
      return;
    }
    let text: string = '';
    try {
      const raw: preferences.ValueType = FqReaderStore.pref.getSync(FQ_READER_KEY_SETTINGS, '');
      if (typeof raw === 'string') {
        text = raw;
      }
    } catch (error) {
      return;
    }
    if (text.length === 0) {
      return;
    }
    try {
      const parsed: Object | null = JSON.parse(text);
      const rec: Record<string, Object> | null = parsed === null ? null : fqAsRecord(parsed);
      if (rec === null) {
        return;
      }
      const fontSize: Object | undefined = rec['fontSize'];
      if (typeof fontSize === 'number') {
        FqReaderStore.settings.fontSize = fqClampFontSize(fontSize);
      }
      const lineHeight: Object | undefined = rec['lineHeight'];
      if (typeof lineHeight === 'number') {
        FqReaderStore.settings.lineHeight = fqClampLineHeight(lineHeight);
      }
      const themeIndex: Object | undefined = rec['themeIndex'];
      if (typeof themeIndex === 'number') {
        FqReaderStore.settings.themeIndex = Math.min(4, Math.max(-1, Math.trunc(themeIndex)));
      }
      // 旧版本数据（无版本号）迁移：主题重置为跟随系统（旧版无跟随档，存值语义已变化）
      const version: Object | undefined = rec['v'];
      if (typeof version !== 'number' || Math.trunc(version) < 2) {
        FqReaderStore.settings.themeIndex = -1;
      }
      // v5→v6：预设新增青绿档（插在米黄与夜间之间）——旧 2 夜间→3、旧 3 自定义→4
      if (typeof version !== 'number' || Math.trunc(version) < 6) {
        const oldTheme: number = FqReaderStore.settings.themeIndex;
        FqReaderStore.settings.themeIndex = oldTheme === 2 ? 3 : (oldTheme === 3 ? 4 : oldTheme);
      }
      const flipIndex: Object | undefined = rec['flipIndex'];
      if (typeof flipIndex === 'number') {
        FqReaderStore.settings.flipIndex = Math.min(2, Math.max(0, Math.trunc(flipIndex)));
      }
      // 双页栏布局（旧配置无此字段保持默认单栏，分页行为不变）
      const columnMode: Object | undefined = rec['columnMode'];
      if (typeof columnMode === 'number') {
        FqReaderStore.settings.columnMode = Math.min(2, Math.max(0, Math.trunc(columnMode)));
      }
      const comicFlipIndex: Object | undefined = rec['comicFlipIndex'];
      if (typeof comicFlipIndex === 'number') {
        FqReaderStore.settings.comicFlipIndex = Math.min(2, Math.max(0, Math.trunc(comicFlipIndex)));
      }
      const fontIndex: Object | undefined = rec['fontIndex'];
      if (typeof fontIndex === 'number') {
        FqReaderStore.settings.fontIndex = Math.min(4, Math.max(0, Math.trunc(fontIndex)));
      }
      // v2→v3：字体档位重排（系统档提前）——旧 0 书宋→1、旧 1 黑体→2、旧 2 系统→0
      if (typeof version !== 'number' || Math.trunc(version) < 3) {
        const oldFont: number = FqReaderStore.settings.fontIndex;
        FqReaderStore.settings.fontIndex = oldFont === 0 ? 1 : (oldFont === 1 ? 2 : 0);
      }
      const showParagraphComment: Object | undefined = rec['showParagraphComment'];
      if (typeof showParagraphComment === 'boolean') {
        FqReaderStore.settings.showParagraphComment = showParagraphComment;
      }
      // 段评气泡颜色（旧配置无此字段保持默认跟随主题；非法值回退默认）
      const paragraphCommentColor: Object | undefined = rec['paragraphCommentColor'];
      if (typeof paragraphCommentColor === 'string') {
        FqReaderStore.settings.paragraphCommentColor = fqNormalizeDialogueColor(paragraphCommentColor);
      }
      // 段评气泡样式（旧配置无此字段保持默认圆角；钳到 0..样式数-1）
      const paragraphCommentStyle: Object | undefined = rec['paragraphCommentStyle'];
      if (typeof paragraphCommentStyle === 'number') {
        FqReaderStore.settings.paragraphCommentStyle =
          Math.min(FQ_PARAGRAPH_COMMENT_STYLE_LABELS.length - 1, Math.max(0, Math.trunc(paragraphCommentStyle)));
      }
      const volumeKeyPaging: Object | undefined = rec['volumeKeyPaging'];
      if (typeof volumeKeyPaging === 'boolean') {
        FqReaderStore.settings.volumeKeyPaging = volumeKeyPaging;
      }
      const autoPageTurn: Object | undefined = rec['autoPageTurn'];
      if (typeof autoPageTurn === 'boolean') {
        FqReaderStore.settings.autoPageTurn = autoPageTurn;
      }
      const autoPageTurnSeconds: Object | undefined = rec['autoPageTurnSeconds'];
      if (typeof autoPageTurnSeconds === 'number') {
        FqReaderStore.settings.autoPageTurnSeconds = Math.min(FQ_AUTO_PAGE_TURN_MAX_SECONDS,
          Math.max(FQ_AUTO_PAGE_TURN_MIN_SECONDS, Math.round(autoPageTurnSeconds)));
      }
      const swapTapPaging: Object | undefined = rec['swapTapPaging'];
      if (typeof swapTapPaging === 'boolean') {
        FqReaderStore.settings.tapPagingMode = swapTapPaging ? 1 : 0;
      }
    const tapPagingMode: Object | undefined = rec['tapPagingMode'];
    if (typeof tapPagingMode === 'number') {
      FqReaderStore.settings.tapPagingMode = Math.min(3, Math.max(0, Math.trunc(tapPagingMode)));
    }
    // 漫画屏幕方向（旧数据缺省 0 跟随系统）
    const comicScreenOrientation: Object | undefined = rec['comicScreenOrientation'];
    if (typeof comicScreenOrientation === 'number') {
      FqReaderStore.settings.comicScreenOrientation =
        Math.min(2, Math.max(0, Math.trunc(comicScreenOrientation)));
    }
    // 漫画眉页/眉脚偏移与显示开关（旧数据缺省 0 / true；偏移钳到 -20~20）
    const comicHeaderOffsetVp: Object | undefined = rec['comicHeaderOffsetVp'];
    if (typeof comicHeaderOffsetVp === 'number') {
      FqReaderStore.settings.comicHeaderOffsetVp =
        Math.min(20, Math.max(-20, Math.trunc(comicHeaderOffsetVp)));
    }
    const comicFooterOffsetVp: Object | undefined = rec['comicFooterOffsetVp'];
    if (typeof comicFooterOffsetVp === 'number') {
      FqReaderStore.settings.comicFooterOffsetVp =
        Math.min(20, Math.max(-20, Math.trunc(comicFooterOffsetVp)));
    }
    const comicShowHeaderFooter: Object | undefined = rec['comicShowHeaderFooter'];
    if (typeof comicShowHeaderFooter === 'boolean') {
      FqReaderStore.settings.comicShowHeaderFooter = comicShowHeaderFooter;
    }
    const comicSuperResolution: Object | undefined = rec['comicSuperResolution'];
    if (typeof comicSuperResolution === 'boolean') {
      FqReaderStore.settings.comicSuperResolution = comicSuperResolution;
    }
    // 阅读页/漫画页菜单侧边控件（亮度 / 自动亮度 / 阅读模式；旧数据缺省保持默认）
    const readerBrightness: Object | undefined = rec['readerBrightness'];
    if (typeof readerBrightness === 'number') {
      FqReaderStore.settings.readerBrightness =
        Math.min(100, Math.max(-1, Math.trunc(readerBrightness)));
    }
    const readerAutoBrightness: Object | undefined = rec['readerAutoBrightness'];
    if (typeof readerAutoBrightness === 'boolean') {
      FqReaderStore.settings.readerAutoBrightness = readerAutoBrightness;
    }
    const readerFollowSystemBrightness: Object | undefined = rec['readerFollowSystemBrightness'];
    if (typeof readerFollowSystemBrightness === 'boolean') {
      FqReaderStore.settings.readerFollowSystemBrightness = readerFollowSystemBrightness;
    }
    const readerAppearanceMode: Object | undefined = rec['readerAppearanceMode'];
    if (typeof readerAppearanceMode === 'number') {
      FqReaderStore.settings.readerAppearanceMode =
        Math.min(2, Math.max(-1, Math.trunc(readerAppearanceMode)));
    }
    const comicAppearanceMode: Object | undefined = rec['comicAppearanceMode'];
    if (typeof comicAppearanceMode === 'number') {
      FqReaderStore.settings.comicAppearanceMode =
        Math.min(2, Math.max(-1, Math.trunc(comicAppearanceMode)));
    }
      // 旧版单张自定义背景（v4 及以前 customBgPath）迁移为自定义主题列表首项
      const customBgPath: Object | undefined = rec['customBgPath'];
      if (typeof customBgPath === 'string' && customBgPath.length > 0
        && FqReaderStore.settings.customThemes.length === 0) {
        const migrated: FqCustomReaderTheme = new FqCustomReaderTheme();
        migrated.id = `ct${Date.now()}`;
        migrated.name = '自定义';
        migrated.lightBgPath = customBgPath;
        FqReaderStore.settings.customThemes.push(migrated);
        if (FqReaderStore.settings.themeIndex === 4) {
          FqReaderStore.settings.customThemeId = migrated.id;
        }
      }
      // 自定义主题列表（JSON 数组，字段逐条校验，坏条目跳过）
      const customThemesRaw: Object | undefined = rec['customThemes'];
      if (typeof customThemesRaw === 'string' && customThemesRaw.length > 0) {
        try {
          const parsedThemes: Object | null = JSON.parse(customThemesRaw);
          const themeArray: Object[] | null = fqAsArray(parsedThemes);
          if (themeArray !== null) {
            const ids: Set<string> = new Set<string>();
            const themes: FqCustomReaderTheme[] = [];
            for (const item of themeArray) {
              const entry: FqCustomReaderTheme | null = FqReaderStore.decodeCustomTheme(item);
              if (entry === null || ids.has(entry.id)) {
                continue;
              }
              ids.add(entry.id);
              themes.push(entry);
            }
            FqReaderStore.settings.customThemes = themes;
          }
        } catch (error) {
          // 列表损坏按空处理
        }
      }
      const customThemeId: Object | undefined = rec['customThemeId'];
      if (typeof customThemeId === 'string') {
        FqReaderStore.settings.customThemeId = customThemeId;
      }
      // 自定义字色板（JSON 数组，逐条规范化，坏值/重复跳过）
      const customFontColorsRaw: Object | undefined = rec['customFontColors'];
      if (typeof customFontColorsRaw === 'string' && customFontColorsRaw.length > 0) {
        try {
          const parsedColors: Object | null = JSON.parse(customFontColorsRaw);
          const colorArray: Object[] | null = fqAsArray(parsedColors);
          if (colorArray !== null) {
            const colors: FqCustomColor[] = [];
            for (const item of colorArray) {
              let rawColor: string = '';
              let rawName: string = '';
              if (typeof item === 'string') {
                rawColor = item;
              } else {
                const itemRec: Record<string, Object> | null = fqAsRecord(item);
                if (itemRec === null) {
                  continue;
                }
                rawColor = fqStr(itemRec, 'color');
                rawName = fqStr(itemRec, 'name');
              }
              const normalized: string = fqNormalizeThemeFontColor(rawColor);
              if (normalized.length === 0 || FqReaderStore.indexOfCustomColor(colors, normalized) >= 0) {
                continue;
              }
              colors.push(new FqCustomColor(normalized, fqNormalizeCustomColorName(rawName)));
              if (colors.length >= FQ_CUSTOM_COLOR_MAX_COUNT) {
                break;
              }
            }
            FqReaderStore.settings.customFontColors = colors;
          }
        } catch (error) {
          // 列表损坏按空处理
        }
      }
      // 自定义字体列表（JSON 数组，字段逐条校验，坏条目跳过）
      const customFontsRaw: Object | undefined = rec['customFonts'];
      if (typeof customFontsRaw === 'string' && customFontsRaw.length > 0) {
        try {
          const parsedFonts: Object | null = JSON.parse(customFontsRaw);
          const fontArray: Object[] | null = fqAsArray(parsedFonts);
          if (fontArray !== null) {
            const ids: Set<string> = new Set<string>();
            const fonts: FqCustomReaderFont[] = [];
            for (const item of fontArray) {
              const entry: FqCustomReaderFont | null = FqReaderStore.decodeCustomFont(item);
              if (entry === null || ids.has(entry.id)) {
                continue;
              }
              ids.add(entry.id);
              fonts.push(entry);
            }
            FqReaderStore.settings.customFonts = fonts;
          }
        } catch (error) {
          // 列表损坏按空处理
        }
      }
      const customFontId: Object | undefined = rec['customFontId'];
      if (typeof customFontId === 'string') {
        FqReaderStore.settings.customFontId = customFontId;
      }
      // 系统字体族名（旧配置无此字段保持默认；裁空白 + 限长 64）
      const systemFontFamily: Object | undefined = rec['systemFontFamily'];
      if (typeof systemFontFamily === 'string') {
        FqReaderStore.settings.systemFontFamily = systemFontFamily.trim().substring(0, 64);
      }
      // 眉页/眉脚偏移与左右避让（旧配置缺省 0）
      const headerOffsetVp: Object | undefined = rec['headerOffsetVp'];
      if (typeof headerOffsetVp === 'number') {
        FqReaderStore.settings.headerOffsetVp = fqClampPageZoneOffset(headerOffsetVp);
      }
      const footerOffsetVp: Object | undefined = rec['footerOffsetVp'];
      if (typeof footerOffsetVp === 'number') {
        FqReaderStore.settings.footerOffsetVp = fqClampPageZoneOffset(footerOffsetVp);
      }
      const sideAvoidVp: Object | undefined = rec['sideAvoidVp'];
      if (typeof sideAvoidVp === 'number') {
        FqReaderStore.settings.sideAvoidVp = fqClampPageSideAvoid(sideAvoidVp);
      }
      // 对话高亮色（旧配置无此字段保持默认关闭；非法值回退关闭）
      const dialogueHighlightColor: Object | undefined = rec['dialogueHighlightColor'];
      if (typeof dialogueHighlightColor === 'string') {
        FqReaderStore.settings.dialogueHighlightColor = fqNormalizeDialogueColor(dialogueHighlightColor);
      }
      // 对话高亮形式（旧配置无此字段保持默认；三开关可组合，全关 = 关闭）
      const dialogueBgOn: Object | undefined = rec['dialogueBgOn'];
      if (typeof dialogueBgOn === 'boolean') {
        FqReaderStore.settings.dialogueBgOn = dialogueBgOn;
      }
      const dialogueUnderlineOn: Object | undefined = rec['dialogueUnderlineOn'];
      if (typeof dialogueUnderlineOn === 'boolean') {
        FqReaderStore.settings.dialogueUnderlineOn = dialogueUnderlineOn;
      }
      const dialogueFontColorOn: Object | undefined = rec['dialogueFontColorOn'];
      if (typeof dialogueFontColorOn === 'boolean') {
        FqReaderStore.settings.dialogueFontColorOn = dialogueFontColorOn;
      }
      // 下划线线型（旧配置无此字段保持默认实线；钳到 0-4）
      const dialogueUnderlineStyle: Object | undefined = rec['dialogueUnderlineStyle'];
      if (typeof dialogueUnderlineStyle === 'number') {
        FqReaderStore.settings.dialogueUnderlineStyle =
          Math.min(4, Math.max(0, Math.trunc(dialogueUnderlineStyle)));
      }
      // 过渡版单形式字段迁移（dialogueStyle 仅存在于未发布的测试数据）
      const legacyStyle: Object | undefined = rec['dialogueStyle'];
      if (typeof legacyStyle === 'string' && typeof dialogueBgOn !== 'boolean'
        && typeof dialogueUnderlineOn !== 'boolean' && typeof dialogueFontColorOn !== 'boolean') {
        if (legacyStyle === 'underline') {
          FqReaderStore.settings.dialogueBgOn = false;
          FqReaderStore.settings.dialogueUnderlineOn = true;
        } else if (legacyStyle === 'color') {
          FqReaderStore.settings.dialogueBgOn = false;
          FqReaderStore.settings.dialogueFontColorOn = true;
        }
      }
      // 自定义对话高亮色板（JSON 数组，逐条规范化，坏值/重复跳过）
      const customDialogueColorsRaw: Object | undefined = rec['customDialogueColors'];
      if (typeof customDialogueColorsRaw === 'string' && customDialogueColorsRaw.length > 0) {
        try {
          const parsedDialogueColors: Object | null = JSON.parse(customDialogueColorsRaw);
          const dialogueColorArray: Object[] | null = fqAsArray(parsedDialogueColors);
          if (dialogueColorArray !== null) {
            const dialogueColors: FqCustomColor[] = [];
            for (const item of dialogueColorArray) {
              let rawColor: string = '';
              let rawName: string = '';
              if (typeof item === 'string') {
                rawColor = item;
              } else {
                const itemRec: Record<string, Object> | null = fqAsRecord(item);
                if (itemRec === null) {
                  continue;
                }
                rawColor = fqStr(itemRec, 'color');
                rawName = fqStr(itemRec, 'name');
              }
              const normalized: string = fqNormalizeDialogueColor(rawColor);
              if (normalized.length === 0
                || FqReaderStore.indexOfCustomColor(dialogueColors, normalized) >= 0) {
                continue;
              }
              dialogueColors.push(new FqCustomColor(normalized, fqNormalizeCustomColorName(rawName)));
              if (dialogueColors.length >= FQ_CUSTOM_COLOR_MAX_COUNT) {
                break;
              }
            }
            FqReaderStore.settings.customDialogueColors = dialogueColors;
          }
        } catch (error) {
          // 列表损坏按空处理
        }
      }
      // 自定义段评色板（JSON 数组，逐条规范化，坏值/重复跳过）
      const customParagraphColorsRaw: Object | undefined = rec['customParagraphColors'];
      if (typeof customParagraphColorsRaw === 'string' && customParagraphColorsRaw.length > 0) {
        try {
          const parsedParagraphColors: Object | null = JSON.parse(customParagraphColorsRaw);
          const paragraphColorArray: Object[] | null = fqAsArray(parsedParagraphColors);
          if (paragraphColorArray !== null) {
            const paragraphColors: FqCustomColor[] = [];
            for (const item of paragraphColorArray) {
              let rawColor: string = '';
              let rawName: string = '';
              if (typeof item === 'string') {
                rawColor = item;
              } else {
                const itemRec: Record<string, Object> | null = fqAsRecord(item);
                if (itemRec === null) {
                  continue;
                }
                rawColor = fqStr(itemRec, 'color');
                rawName = fqStr(itemRec, 'name');
              }
              const normalized: string = fqNormalizeDialogueColor(rawColor);
              if (normalized.length === 0
                || FqReaderStore.indexOfCustomColor(paragraphColors, normalized) >= 0) {
                continue;
              }
              paragraphColors.push(new FqCustomColor(normalized, fqNormalizeCustomColorName(rawName)));
              if (paragraphColors.length >= FQ_CUSTOM_COLOR_MAX_COUNT) {
                break;
              }
            }
            FqReaderStore.settings.customParagraphColors = paragraphColors;
          }
        } catch (error) {
          // 列表损坏按空处理
        }
      }
      // 自定义主题背景色板（JSON 数组，逐条规范化，坏值/重复跳过）
      const customBgColorsRaw: Object | undefined = rec['customBgColors'];
      if (typeof customBgColorsRaw === 'string' && customBgColorsRaw.length > 0) {
        try {
          const parsedBgColors: Object | null = JSON.parse(customBgColorsRaw);
          const bgColorArray: Object[] | null = fqAsArray(parsedBgColors);
          if (bgColorArray !== null) {
            const bgColors: FqCustomColor[] = [];
            for (const item of bgColorArray) {
              let rawColor: string = '';
              let rawName: string = '';
              if (typeof item === 'string') {
                rawColor = item;
              } else {
                const itemRec: Record<string, Object> | null = fqAsRecord(item);
                if (itemRec === null) {
                  continue;
                }
                rawColor = fqStr(itemRec, 'color');
                rawName = fqStr(itemRec, 'name');
              }
              const normalized: string = fqNormalizeThemeFontColor(rawColor);
              if (normalized.length === 0
                || FqReaderStore.indexOfCustomColor(bgColors, normalized) >= 0) {
                continue;
              }
              bgColors.push(new FqCustomColor(normalized, fqNormalizeCustomColorName(rawName)));
              if (bgColors.length >= FQ_CUSTOM_COLOR_MAX_COUNT) {
                break;
              }
            }
            FqReaderStore.settings.customBgColors = bgColors;
          }
        } catch (error) {
          // 列表损坏按空处理
        }
      }
      // fontIndex=3（自定义字体）但列表为空或 id 未命中时回退系统字体
      if (FqReaderStore.settings.fontIndex === 3
        && FqReaderStore.fontById(FqReaderStore.settings.customFontId) === null) {
        FqReaderStore.settings.fontIndex = 0;
        FqReaderStore.settings.customFontId = '';
      }
      // fontIndex=4（系统字体档）但族名为空时回退系统默认档
      if (FqReaderStore.settings.fontIndex === 4
        && FqReaderStore.settings.systemFontFamily.length === 0) {
        FqReaderStore.settings.fontIndex = 0;
      }
    } catch (error) {
      // 损坏配置按默认处理
    }
  }

  public static getSettings(): FqReaderSettings {
    return FqReaderStore.settings;
  }

  public static saveSettings(fontSize: number, lineHeight: number,
    themeIndex: number, flipIndex: number, fontIndex: number, showParagraphComment: boolean): void {
    FqReaderStore.settings.fontSize = fqClampFontSize(fontSize);
    FqReaderStore.settings.lineHeight = fqClampLineHeight(lineHeight);
    FqReaderStore.settings.themeIndex = Math.min(4, Math.max(-1, Math.trunc(themeIndex)));
    FqReaderStore.settings.flipIndex = Math.min(2, Math.max(0, Math.trunc(flipIndex)));
    FqReaderStore.settings.fontIndex = Math.min(4, Math.max(0, Math.trunc(fontIndex)));
    FqReaderStore.settings.showParagraphComment = showParagraphComment;
    FqReaderStore.persistSettings();
  }

  /** 眉页/眉脚偏移与左右避让保存（全局默认值；钳制后落盘）。 */
  public static savePageLayoutOffsets(headerOffsetVp: number, footerOffsetVp: number,
    sideAvoidVp: number): void {
    FqReaderStore.settings.headerOffsetVp = fqClampPageZoneOffset(headerOffsetVp);
    FqReaderStore.settings.footerOffsetVp = fqClampPageZoneOffset(footerOffsetVp);
    FqReaderStore.settings.sideAvoidVp = fqClampPageSideAvoid(sideAvoidVp);
    FqReaderStore.persistSettings();
  }

  /** 段评气泡颜色单独保存（空 = 跟随正文文字色；纯视觉设置不触发重排，非法值回退跟随字色）。 */
  public static saveParagraphCommentColor(color: string): void {
    const normalized: string = fqNormalizeDialogueColor(color);
    if (normalized === FqReaderStore.settings.paragraphCommentColor) {
      return;
    }
    FqReaderStore.settings.paragraphCommentColor = normalized;
    FqReaderStore.persistSettings();
  }

  /** 段评气泡样式单独保存（0 圆角 / 1 方形 / 2 胶囊 / 3 五角星 / 4 心形 / 5 六边形；纯视觉不触发重排，非法值钳制）。 */
  public static saveParagraphCommentStyle(style: number): void {
    const clamped: number = Math.min(FQ_PARAGRAPH_COMMENT_STYLE_LABELS.length - 1,
      Math.max(0, Math.trunc(style)));
    if (clamped === FqReaderStore.settings.paragraphCommentStyle) {
      return;
    }
    FqReaderStore.settings.paragraphCommentStyle = clamped;
    FqReaderStore.persistSettings();
  }

  /** 漫画翻页方式单独保存（不动小说设置）。 */
  public static saveComicFlip(comicFlipIndex: number): void {
    FqReaderStore.settings.comicFlipIndex = Math.min(2, Math.max(0, Math.trunc(comicFlipIndex)));
    FqReaderStore.persistSettings();
  }

  /** 漫画眉页/眉脚偏移保存（-20~20，正值向下；纯视觉设置不重排图片，钳制后落盘）。 */
  public static saveComicPageLayout(headerOffsetVp: number, footerOffsetVp: number): void {
    FqReaderStore.settings.comicHeaderOffsetVp = Math.min(20, Math.max(-20, Math.trunc(headerOffsetVp)));
    FqReaderStore.settings.comicFooterOffsetVp = Math.min(20, Math.max(-20, Math.trunc(footerOffsetVp)));
    FqReaderStore.persistSettings();
  }

  /** 漫画翻页模式眉页眉脚显示开关保存（关闭 = 区高清零沉浸全屏，图片需重排一次）。 */
  public static saveComicShowHeaderFooter(show: boolean): void {
    FqReaderStore.settings.comicShowHeaderFooter = show;
    FqReaderStore.persistSettings();
  }

  /** 漫画翻页模式超分增强开关保存（端侧 AI 超分，默认关）。 */
  public static saveComicSuperResolution(on: boolean): void {
    FqReaderStore.settings.comicSuperResolution = on;
    FqReaderStore.persistSettings();
  }

  /** 双页栏布局单独保存（0 自动 / 1 单栏 / 2 双栏；触发阅读页保位重排）。 */
  public static saveColumnMode(columnMode: number): void {
    FqReaderStore.settings.columnMode = Math.min(2, Math.max(0, Math.trunc(columnMode)));
    FqReaderStore.persistSettings();
  }

  /** 对话高亮色单独保存（空 = 关闭；纯视觉设置不触发重排，非法值回退关闭）。 */
  public static saveDialogueHighlightColor(color: string): void {
    const normalized: string = fqNormalizeDialogueColor(color);
    if (normalized === FqReaderStore.settings.dialogueHighlightColor) {
      return;
    }
    FqReaderStore.settings.dialogueHighlightColor = normalized;
    FqReaderStore.persistSettings();
  }

  /** 对话高亮形式组合保存（底色/下划线/字色开关，全关 = 关闭；纯视觉不触发重排）。 */
  public static saveDialogueForms(bgOn: boolean, underlineOn: boolean, fontColorOn: boolean): void {
    FqReaderStore.settings.dialogueBgOn = bgOn;
    FqReaderStore.settings.dialogueUnderlineOn = underlineOn;
    FqReaderStore.settings.dialogueFontColorOn = fontColorOn;
    FqReaderStore.persistSettings();
  }

  /** 对话高亮下划线线型单独保存（0-4 对应 TextDecorationStyle 五种线型）。 */
  public static saveDialogueUnderlineStyle(style: number): void {
    const clamped: number = Math.min(4, Math.max(0, Math.trunc(style)));
    if (clamped === FqReaderStore.settings.dialogueUnderlineStyle) {
      return;
    }
    FqReaderStore.settings.dialogueUnderlineStyle = clamped;
    FqReaderStore.persistSettings();
  }

  /** 色板中查找颜色下标（按 hex 精确匹配）；未命中返回 -1。 */
  private static indexOfCustomColor(colors: FqCustomColor[], color: string): number {
    for (let i: number = 0; i < colors.length; i++) {
      if (colors[i].color === color) {
        return i;
      }
    }
    return -1;
  }

  /** 取自定义对话高亮色板。 */
  public static getCustomDialogueColors(): FqCustomColor[] {
    return FqReaderStore.settings.customDialogueColors;
  }

  /** 新增自定义对话高亮色：规范化去重后追加到末尾（已存在则移到末尾并更新名称），落盘。 */
  public static addCustomDialogueColor(color: string, name: string = ''): void {
    const normalized: string = fqNormalizeDialogueColor(color);
    if (normalized.length === 0) {
      return;
    }
    const cleanName: string = fqNormalizeCustomColorName(name);
    const next: FqCustomColor[] = [];
    for (const item of FqReaderStore.settings.customDialogueColors) {
      if (item.color !== normalized) {
        next.push(item);
      }
    }
    next.push(new FqCustomColor(normalized, cleanName));
    while (next.length > FQ_CUSTOM_COLOR_MAX_COUNT) {
      next.shift();
    }
    FqReaderStore.settings.customDialogueColors = next;
    FqReaderStore.persistSettings();
  }

  /** 编辑自定义对话高亮色（按旧 hex 定位，原地更新色值与名称；hex 变更即替换键），落盘。 */
  public static updateCustomDialogueColor(color: string, newColor: string, name: string): boolean {
    const oldNormalized: string = fqNormalizeDialogueColor(color);
    const newNormalized: string = fqNormalizeDialogueColor(newColor);
    if (oldNormalized.length === 0 || newNormalized.length === 0) {
      return false;
    }
    const cleanName: string = fqNormalizeCustomColorName(name);
    const next: FqCustomColor[] = [];
    let found: boolean = false;
    for (const item of FqReaderStore.settings.customDialogueColors) {
      if (item.color === oldNormalized) {
        if (!found) {
          next.push(new FqCustomColor(newNormalized, cleanName));
          found = true;
        }
        continue;
      }
      if (item.color === newNormalized) {
        continue;
      }
      next.push(item);
    }
    if (!found) {
      return false;
    }
    FqReaderStore.settings.customDialogueColors = next;
    FqReaderStore.persistSettings();
    return true;
  }

  /** 删除自定义对话高亮色（按 hex，色板移除，落盘）；不在色板返回 false。 */
  public static removeCustomDialogueColor(color: string): boolean {
    const normalized: string = fqNormalizeDialogueColor(color);
    if (normalized.length === 0) {
      return false;
    }
    const next: FqCustomColor[] = [];
    let found: boolean = false;
    for (const item of FqReaderStore.settings.customDialogueColors) {
      if (item.color === normalized) {
        found = true;
      } else {
        next.push(item);
      }
    }
    if (!found) {
      return false;
    }
    FqReaderStore.settings.customDialogueColors = next;
    FqReaderStore.persistSettings();
    return true;
  }

  /** 恢复自定义对话高亮色板（备份恢复整表替换：逐条规范化去重，坏值跳过）。 */
  public static restoreCustomDialogueColors(colors: FqCustomColor[]): void {
    const next: FqCustomColor[] = [];
    for (const color of colors) {
      const normalized: string = fqNormalizeDialogueColor(color.color);
      if (normalized.length === 0 || FqReaderStore.indexOfCustomColor(next, normalized) >= 0) {
        continue;
      }
      next.push(new FqCustomColor(normalized, fqNormalizeCustomColorName(color.name)));
      if (next.length >= FQ_CUSTOM_COLOR_MAX_COUNT) {
        break;
      }
    }
    FqReaderStore.settings.customDialogueColors = next;
    FqReaderStore.persistSettings();
  }

  /** 取自定义段评色板。 */
  public static getCustomParagraphColors(): FqCustomColor[] {
    return FqReaderStore.settings.customParagraphColors;
  }

  /** 新增自定义段评色：规范化去重后追加到末尾（已存在则更新名称并移到末尾），落盘。 */
  public static addCustomParagraphColor(color: string, name: string = ''): void {
    const normalized: string = fqNormalizeDialogueColor(color);
    if (normalized.length === 0) {
      return;
    }
    const cleanName: string = fqNormalizeCustomColorName(name);
    const next: FqCustomColor[] = [];
    for (const item of FqReaderStore.settings.customParagraphColors) {
      if (item.color !== normalized) {
        next.push(item);
      }
    }
    next.push(new FqCustomColor(normalized, cleanName));
    while (next.length > FQ_CUSTOM_COLOR_MAX_COUNT) {
      next.shift();
    }
    FqReaderStore.settings.customParagraphColors = next;
    FqReaderStore.persistSettings();
  }

  /** 编辑自定义段评色（按旧 hex 定位，原地更新色值与名称；hex 变更即替换键），落盘。 */
  public static updateCustomParagraphColor(color: string, newColor: string, name: string): boolean {
    const oldNormalized: string = fqNormalizeDialogueColor(color);
    const newNormalized: string = fqNormalizeDialogueColor(newColor);
    if (oldNormalized.length === 0 || newNormalized.length === 0) {
      return false;
    }
    const cleanName: string = fqNormalizeCustomColorName(name);
    const next: FqCustomColor[] = [];
    let found: boolean = false;
    for (const item of FqReaderStore.settings.customParagraphColors) {
      if (item.color === oldNormalized) {
        if (!found) {
          next.push(new FqCustomColor(newNormalized, cleanName));
          found = true;
        }
        continue;
      }
      if (item.color === newNormalized) {
        continue;
      }
      next.push(item);
    }
    if (!found) {
      return false;
    }
    FqReaderStore.settings.customParagraphColors = next;
    FqReaderStore.persistSettings();
    return true;
  }

  /** 删除自定义段评色（按 hex，色板移除，落盘）；不在色板返回 false。 */
  public static removeCustomParagraphColor(color: string): boolean {
    const normalized: string = fqNormalizeDialogueColor(color);
    if (normalized.length === 0) {
      return false;
    }
    const next: FqCustomColor[] = [];
    let found: boolean = false;
    for (const item of FqReaderStore.settings.customParagraphColors) {
      if (item.color === normalized) {
        found = true;
      } else {
        next.push(item);
      }
    }
    if (!found) {
      return false;
    }
    FqReaderStore.settings.customParagraphColors = next;
    FqReaderStore.persistSettings();
    return true;
  }

  /** 恢复自定义段评色板（备份恢复整表替换：逐条规范化去重，坏值跳过）。 */
  public static restoreCustomParagraphColors(colors: FqCustomColor[]): void {
    const next: FqCustomColor[] = [];
    for (const color of colors) {
      const normalized: string = fqNormalizeDialogueColor(color.color);
      if (normalized.length === 0 || FqReaderStore.indexOfCustomColor(next, normalized) >= 0) {
        continue;
      }
      next.push(new FqCustomColor(normalized, fqNormalizeCustomColorName(color.name)));
      if (next.length >= FQ_CUSTOM_COLOR_MAX_COUNT) {
        break;
      }
    }
    FqReaderStore.settings.customParagraphColors = next;
    FqReaderStore.persistSettings();
  }

  /** 取自定义主题背景色板。 */
  public static getCustomBgColors(): FqCustomColor[] {
    return FqReaderStore.settings.customBgColors;
  }

  /** 新增自定义背景色：规范化去重后追加到末尾（已存在则更新名称并移到末尾），落盘。 */
  public static addCustomBgColor(color: string, name: string = ''): void {
    const normalized: string = fqNormalizeThemeFontColor(color);
    if (normalized.length === 0) {
      return;
    }
    const cleanName: string = fqNormalizeCustomColorName(name);
    const next: FqCustomColor[] = [];
    for (const item of FqReaderStore.settings.customBgColors) {
      if (item.color !== normalized) {
        next.push(item);
      }
    }
    next.push(new FqCustomColor(normalized, cleanName));
    while (next.length > FQ_CUSTOM_COLOR_MAX_COUNT) {
      next.shift();
    }
    FqReaderStore.settings.customBgColors = next;
    FqReaderStore.persistSettings();
  }

  /** 编辑自定义背景色（按旧 hex 定位，原地更新色值与名称；hex 变更即替换键），落盘。 */
  public static updateCustomBgColor(color: string, newColor: string, name: string): boolean {
    const oldNormalized: string = fqNormalizeThemeFontColor(color);
    const newNormalized: string = fqNormalizeThemeFontColor(newColor);
    if (oldNormalized.length === 0 || newNormalized.length === 0) {
      return false;
    }
    const cleanName: string = fqNormalizeCustomColorName(name);
    const next: FqCustomColor[] = [];
    let found: boolean = false;
    for (const item of FqReaderStore.settings.customBgColors) {
      if (item.color === oldNormalized) {
        if (!found) {
          next.push(new FqCustomColor(newNormalized, cleanName));
          found = true;
        }
        continue;
      }
      if (item.color === newNormalized) {
        continue;
      }
      next.push(item);
    }
    if (!found) {
      return false;
    }
    FqReaderStore.settings.customBgColors = next;
    FqReaderStore.persistSettings();
    return true;
  }

  /** 删除自定义背景色（按 hex，色板移除，落盘）；不在色板返回 false。 */
  public static removeCustomBgColor(color: string): boolean {
    const normalized: string = fqNormalizeThemeFontColor(color);
    if (normalized.length === 0) {
      return false;
    }
    const next: FqCustomColor[] = [];
    let found: boolean = false;
    for (const item of FqReaderStore.settings.customBgColors) {
      if (item.color === normalized) {
        found = true;
      } else {
        next.push(item);
      }
    }
    if (!found) {
      return false;
    }
    FqReaderStore.settings.customBgColors = next;
    FqReaderStore.persistSettings();
    return true;
  }

  /** 恢复自定义背景色板（备份恢复整表替换：逐条规范化去重，坏值跳过）。 */
  public static restoreCustomBgColors(colors: FqCustomColor[]): void {
    const next: FqCustomColor[] = [];
    for (const color of colors) {
      const normalized: string = fqNormalizeThemeFontColor(color.color);
      if (normalized.length === 0 || FqReaderStore.indexOfCustomColor(next, normalized) >= 0) {
        continue;
      }
      next.push(new FqCustomColor(normalized, fqNormalizeCustomColorName(color.name)));
      if (next.length >= FQ_CUSTOM_COLOR_MAX_COUNT) {
        break;
      }
    }
    FqReaderStore.settings.customBgColors = next;
    FqReaderStore.persistSettings();
  }

  /** 音量键翻页开关单独保存（阅读页/漫画页/设置页共用；同步 AppState 全局开关实时联动）。 */
  public static saveVolumeKeyPaging(enabled: boolean): void {
    FqReaderStore.settings.volumeKeyPaging = enabled;
    appState.volumeKeyPaging = enabled;
    FqReaderStore.persistSettings();
  }

  /** 阅读页自动翻页开关与间隔保存。 */
  public static saveAutoPageTurn(enabled: boolean, seconds: number): void {
    FqReaderStore.settings.autoPageTurn = enabled;
    FqReaderStore.settings.autoPageTurnSeconds = Math.min(FQ_AUTO_PAGE_TURN_MAX_SECONDS,
      Math.max(FQ_AUTO_PAGE_TURN_MIN_SECONDS, Math.round(seconds)));
    FqReaderStore.persistSettings();
  }

  /** 屏幕区域点击翻页模式保存（阅读页/漫画页共用；同步 AppState 供触区点击实时读取）。 */
  public static saveTapPagingMode(mode: number): void {
    const clamped: number = Math.min(3, Math.max(0, Math.trunc(mode)));
    FqReaderStore.settings.tapPagingMode = clamped;
    appState.tapPagingMode = clamped;
    FqReaderStore.persistSettings();
  }

  /** 阅读页/漫画页亮度与自动亮度保存（percent<0 表示跟随当前屏幕实际亮度；followSystem=true 时跟随系统亮度）。 */
  public static saveReaderBrightness(percent: number, auto: boolean, followSystem: boolean = false): void {
    const clamped: number = percent < 0 ? -1 : Math.min(100, Math.max(0, Math.round(percent)));
    FqReaderStore.settings.readerBrightness = clamped;
    FqReaderStore.settings.readerAutoBrightness = auto && !followSystem;
    FqReaderStore.settings.readerFollowSystemBrightness = followSystem;
    FqReaderStore.persistSettings();
  }

  /** 小说阅读页阅读模式保存（-1 按主题推导 / 0 跟随软件设置 / 1 深色 / 2 浅色）。 */
  public static saveReaderAppearanceMode(mode: number): void {
    const clamped: number = Math.min(2, Math.max(-1, Math.trunc(mode)));
    if (FqReaderStore.settings.readerAppearanceMode === clamped) {
      return;
    }
    FqReaderStore.settings.readerAppearanceMode = clamped;
    FqReaderStore.persistSettings();
  }

  /** 漫画阅读页阅读模式保存（-1 默认深色 / 0 跟随软件设置 / 1 深色 / 2 浅色）。 */
  public static saveComicAppearanceMode(mode: number): void {
    const clamped: number = Math.min(2, Math.max(-1, Math.trunc(mode)));
    if (FqReaderStore.settings.comicAppearanceMode === clamped) {
      return;
    }
    FqReaderStore.settings.comicAppearanceMode = clamped;
    FqReaderStore.persistSettings();
  }

  /** 漫画阅读页屏幕方向保存（0 跟随系统 / 1 竖屏 / 2 横屏；应用由漫画页负责）。 */
  public static saveComicScreenOrientation(mode: number): void {
    const clamped: number = Math.min(2, Math.max(0, Math.trunc(mode)));
    if (FqReaderStore.settings.comicScreenOrientation === clamped) {
      return;
    }
    FqReaderStore.settings.comicScreenOrientation = clamped;
    FqReaderStore.persistSettings();
  }

  /** 取自定义字色板（新色在前）。 */
  public static getCustomFontColors(): FqCustomColor[] {
    return FqReaderStore.settings.customFontColors;
  }

  /** 新增自定义字色：规范化去重后插到最前（已存在则提前并更新名称），落盘。 */
  public static addCustomFontColor(color: string, name: string = ''): void {
    const normalized: string = fqNormalizeThemeFontColor(color);
    if (normalized.length === 0) {
      return;
    }
    const cleanName: string = fqNormalizeCustomColorName(name);
    const next: FqCustomColor[] = [new FqCustomColor(normalized, cleanName)];
    for (const item of FqReaderStore.settings.customFontColors) {
      if (item.color !== normalized) {
        next.push(item);
      }
    }
    while (next.length > FQ_CUSTOM_COLOR_MAX_COUNT) {
      next.pop();
    }
    FqReaderStore.settings.customFontColors = next;
    FqReaderStore.persistSettings();
  }

  /** 编辑自定义字色（按旧 hex 定位，原地更新色值与名称；hex 变更即替换键），落盘。 */
  public static updateCustomFontColor(color: string, newColor: string, name: string): boolean {
    const oldNormalized: string = fqNormalizeThemeFontColor(color);
    const newNormalized: string = fqNormalizeThemeFontColor(newColor);
    if (oldNormalized.length === 0 || newNormalized.length === 0) {
      return false;
    }
    const cleanName: string = fqNormalizeCustomColorName(name);
    const next: FqCustomColor[] = [];
    let found: boolean = false;
    for (const item of FqReaderStore.settings.customFontColors) {
      if (item.color === oldNormalized) {
        if (!found) {
          next.push(new FqCustomColor(newNormalized, cleanName));
          found = true;
        }
        continue;
      }
      if (item.color === newNormalized) {
        continue;
      }
      next.push(item);
    }
    if (!found) {
      return false;
    }
    FqReaderStore.settings.customFontColors = next;
    FqReaderStore.persistSettings();
    return true;
  }

  /** 删除自定义字色（按 hex，色板移除，落盘）；不在色板返回 false。 */
  public static removeCustomFontColor(color: string): boolean {
    const normalized: string = fqNormalizeThemeFontColor(color);
    if (normalized.length === 0) {
      return false;
    }
    const next: FqCustomColor[] = [];
    let found: boolean = false;
    for (const item of FqReaderStore.settings.customFontColors) {
      if (item.color === normalized) {
        found = true;
      } else {
        next.push(item);
      }
    }
    if (!found) {
      return false;
    }
    FqReaderStore.settings.customFontColors = next;
    FqReaderStore.persistSettings();
    return true;
  }

  /** 恢复自定义字色板（备份恢复整表替换：逐条规范化去重，坏值跳过）。 */
  public static restoreCustomFontColors(colors: FqCustomColor[]): void {
    const next: FqCustomColor[] = [];
    for (const color of colors) {
      const normalized: string = fqNormalizeThemeFontColor(color.color);
      if (normalized.length === 0 || FqReaderStore.indexOfCustomColor(next, normalized) >= 0) {
        continue;
      }
      next.push(new FqCustomColor(normalized, fqNormalizeCustomColorName(color.name)));
      if (next.length >= FQ_CUSTOM_COLOR_MAX_COUNT) {
        break;
      }
    }
    FqReaderStore.settings.customFontColors = next;
    FqReaderStore.persistSettings();
  }

  /** 自定义字体条目解析（JSON 记录 → 模型；id/fileName 缺失返回 null）。 */
  private static decodeCustomFont(item: Object): FqCustomReaderFont | null {
    const rec: Record<string, Object> | null = fqAsRecord(item);
    if (rec === null) {
      return null;
    }
    const id: string = fqStr(rec, 'id');
    const fileName: string = fqStr(rec, 'fileName');
    if (id.trim().length === 0 || fileName.trim().length === 0) {
      return null;
    }
    const entry: FqCustomReaderFont = new FqCustomReaderFont();
    entry.id = id.trim();
    entry.fileName = fileName.trim();
    const name: string = fqStr(rec, 'name').trim().substring(0, 12);
    entry.name = name.length > 0 ? name : entry.fileName;
    return entry;
  }

  /** 自定义主题条目解析（JSON 记录 → 模型；id 缺失或无任何背景图返回 null，参数越界钳制）。
   *  兼容旧版单模式条目（bgPath + dark 标记）：按 dark 路由到对应模式的图与参数。 */
  private static decodeCustomTheme(item: Object): FqCustomReaderTheme | null {
    const rec: Record<string, Object> | null = fqAsRecord(item);
    if (rec === null) {
      return null;
    }
    const id: string = fqStr(rec, 'id');
    if (id.trim().length === 0) {
      return null;
    }
    const lightBgPath: string = fqStr(rec, 'lightBgPath');
    const darkBgPath: string = fqStr(rec, 'darkBgPath');
    const legacyBgPath: string = fqStr(rec, 'bgPath');
    const lightBgColor: string = fqNormalizeThemeFontColor(fqStr(rec, 'lightBgColor'));
    const darkBgColor: string = fqNormalizeThemeFontColor(fqStr(rec, 'darkBgColor'));
    if (lightBgPath.length === 0 && darkBgPath.length === 0 && legacyBgPath.length === 0
      && lightBgColor.length === 0 && darkBgColor.length === 0) {
      return null;
    }
    const entry: FqCustomReaderTheme = new FqCustomReaderTheme();
    entry.id = id.trim();
    entry.name = fqClampThemeName(fqStr(rec, 'name'));
    // 旧版单模式条目判定须同时排除背景色：新版纯背景色条目（无图有色）若误入旧版分支，
    // 会按旧字段名（fontSize/fontIndex/lineHeight）读取而全部落空，参数与颜色丢失（与备份 decode 口径一致）。
    if (lightBgPath.length === 0 && darkBgPath.length === 0
      && lightBgColor.length === 0 && darkBgColor.length === 0) {
      const legacyDark: boolean = rec['dark'] === true;
      if (legacyDark) {
        entry.darkBgPath = legacyBgPath;
      } else {
        entry.lightBgPath = legacyBgPath;
      }
      const legacyFontColor: string = fqNormalizeThemeFontColor(fqStr(rec, 'fontColor'));
      const legacyFontSize: number = fqClampThemeFontSize(fqNum(rec, 'fontSize'));
      const legacyFontIndexRaw: number = fqNum(rec, 'fontIndex');
      const legacyFontIndex: number = Number.isFinite(legacyFontIndexRaw) && legacyFontIndexRaw >= -1
        ? Math.trunc(legacyFontIndexRaw) : -1;
      const legacyLineHeight: number = fqClampThemeLineHeight(fqNum(rec, 'lineHeight'));
      if (legacyDark) {
        entry.darkFontColor = legacyFontColor;
        entry.darkFontSize = legacyFontSize;
        entry.darkFontIndex = legacyFontIndex;
        entry.darkLineHeight = legacyLineHeight;
      } else {
        entry.lightFontColor = legacyFontColor;
        entry.lightFontSize = legacyFontSize;
        entry.lightFontIndex = legacyFontIndex;
        entry.lightLineHeight = legacyLineHeight;
      }
    } else {
      entry.lightBgPath = lightBgPath;
      entry.lightBgColor = lightBgColor;
      entry.lightFontColor = fqNormalizeThemeFontColor(fqStr(rec, 'lightFontColor'));
      entry.lightFontSize = fqClampThemeFontSize(fqNum(rec, 'lightFontSize'));
      const lightFontIndexRaw: number = fqNum(rec, 'lightFontIndex');
      entry.lightFontIndex = Number.isFinite(lightFontIndexRaw) && lightFontIndexRaw >= -1
        ? Math.trunc(lightFontIndexRaw) : -1;
      entry.lightCustomFontId = fqStr(rec, 'lightCustomFontId').trim();
      entry.lightSystemFontFamily = fqStr(rec, 'lightSystemFontFamily').trim().substring(0, 64);
      entry.lightLineHeight = fqClampThemeLineHeight(fqNum(rec, 'lightLineHeight'));
      entry.lightHeaderOffsetOn = rec['lightHeaderOffsetOn'] === true;
      entry.lightHeaderOffset = entry.lightHeaderOffsetOn
        ? fqClampPageZoneOffset(fqNum(rec, 'lightHeaderOffset')) : 0;
      entry.lightFooterOffsetOn = rec['lightFooterOffsetOn'] === true;
      entry.lightFooterOffset = entry.lightFooterOffsetOn
        ? fqClampPageZoneOffset(fqNum(rec, 'lightFooterOffset')) : 0;
      entry.lightSideAvoidOn = rec['lightSideAvoidOn'] === true;
      entry.lightSideAvoid = entry.lightSideAvoidOn
        ? fqClampPageSideAvoid(fqNum(rec, 'lightSideAvoid')) : 0;
      entry.darkBgPath = darkBgPath;
      entry.darkBgColor = darkBgColor;
      entry.darkFontColor = fqNormalizeThemeFontColor(fqStr(rec, 'darkFontColor'));
      entry.darkFontSize = fqClampThemeFontSize(fqNum(rec, 'darkFontSize'));
      const darkFontIndexRaw: number = fqNum(rec, 'darkFontIndex');
      entry.darkFontIndex = Number.isFinite(darkFontIndexRaw) && darkFontIndexRaw >= -1
        ? Math.trunc(darkFontIndexRaw) : -1;
      entry.darkCustomFontId = fqStr(rec, 'darkCustomFontId').trim();
      entry.darkSystemFontFamily = fqStr(rec, 'darkSystemFontFamily').trim().substring(0, 64);
      entry.darkLineHeight = fqClampThemeLineHeight(fqNum(rec, 'darkLineHeight'));
      entry.darkHeaderOffsetOn = rec['darkHeaderOffsetOn'] === true;
      entry.darkHeaderOffset = entry.darkHeaderOffsetOn
        ? fqClampPageZoneOffset(fqNum(rec, 'darkHeaderOffset')) : 0;
      entry.darkFooterOffsetOn = rec['darkFooterOffsetOn'] === true;
      entry.darkFooterOffset = entry.darkFooterOffsetOn
        ? fqClampPageZoneOffset(fqNum(rec, 'darkFooterOffset')) : 0;
      entry.darkSideAvoidOn = rec['darkSideAvoidOn'] === true;
      entry.darkSideAvoid = entry.darkSideAvoidOn
        ? fqClampPageSideAvoid(fqNum(rec, 'darkSideAvoid')) : 0;
    }
    entry.lightDialogue = FqReaderStore.decodeThemeDialogue(rec['lightDialogue']);
    entry.darkDialogue = FqReaderStore.decodeThemeDialogue(rec['darkDialogue']);
    return entry;
  }

  /** 主题对话高亮配置解析（JSON 记录 → 模型；缺省/非法字段回落默认值，override=false 跟随全局）。 */
  private static decodeThemeDialogue(item: Object): FqThemeDialogueConfig {
    const cfg: FqThemeDialogueConfig = new FqThemeDialogueConfig();
    const rec: Record<string, Object> | null = fqAsRecord(item);
    if (rec === null) {
      return cfg;
    }
    cfg.override = rec['override'] === true;
    if (!cfg.override) {
      return cfg;
    }
    cfg.bgOn = rec['bgOn'] === true;
    cfg.underlineOn = rec['underlineOn'] === true;
    cfg.fontColorOn = rec['fontColorOn'] === true;
    const styleRaw: number = fqNum(rec, 'underlineStyle');
    cfg.underlineStyle = Number.isFinite(styleRaw) ? Math.min(4, Math.max(0, Math.trunc(styleRaw))) : 0;
    cfg.color = fqNormalizeDialogueColor(fqStr(rec, 'color'));
    return cfg;
  }

  /** 主题对话高亮配置净化（override=false 时其余字段回落默认；线型/颜色钳制）。 */
  private static sanitizeThemeDialogue(draft: FqThemeDialogueConfig): FqThemeDialogueConfig {
    const cfg: FqThemeDialogueConfig = new FqThemeDialogueConfig();
    if (!draft.override) {
      return cfg;
    }
    cfg.override = true;
    cfg.bgOn = draft.bgOn;
    cfg.underlineOn = draft.underlineOn;
    cfg.fontColorOn = draft.fontColorOn;
    cfg.underlineStyle = Math.min(4, Math.max(0, Math.trunc(draft.underlineStyle)));
    cfg.color = fqNormalizeDialogueColor(draft.color);
    return cfg;
  }

  /** 主题草稿参数净化（名称/字色/字号/字体/行距钳制；背景图路径原样透传）。 */
  private static sanitizeTheme(draft: FqCustomReaderTheme): FqCustomReaderTheme {
    const entry: FqCustomReaderTheme = new FqCustomReaderTheme();
    entry.name = fqClampThemeName(draft.name);
    entry.lightBgPath = draft.lightBgPath;
    entry.lightBgColor = fqNormalizeThemeFontColor(draft.lightBgColor);
    entry.lightFontColor = fqNormalizeThemeFontColor(draft.lightFontColor);
    entry.lightFontSize = fqClampThemeFontSize(draft.lightFontSize);
    entry.lightFontIndex = draft.lightFontIndex >= -1 ? Math.trunc(draft.lightFontIndex) : -1;
    entry.lightCustomFontId = draft.lightCustomFontId.trim();
    entry.lightSystemFontFamily = draft.lightSystemFontFamily.trim().substring(0, 64);
    entry.lightLineHeight = fqClampThemeLineHeight(draft.lightLineHeight);
    entry.lightHeaderOffsetOn = draft.lightHeaderOffsetOn;
    entry.lightHeaderOffset = draft.lightHeaderOffsetOn
      ? fqClampPageZoneOffset(draft.lightHeaderOffset) : 0;
    entry.lightFooterOffsetOn = draft.lightFooterOffsetOn;
    entry.lightFooterOffset = draft.lightFooterOffsetOn
      ? fqClampPageZoneOffset(draft.lightFooterOffset) : 0;
    entry.lightSideAvoidOn = draft.lightSideAvoidOn;
    entry.lightSideAvoid = draft.lightSideAvoidOn
      ? fqClampPageSideAvoid(draft.lightSideAvoid) : 0;
    entry.darkBgPath = draft.darkBgPath;
    entry.darkBgColor = fqNormalizeThemeFontColor(draft.darkBgColor);
    entry.darkFontColor = fqNormalizeThemeFontColor(draft.darkFontColor);
    entry.darkFontSize = fqClampThemeFontSize(draft.darkFontSize);
    entry.darkFontIndex = draft.darkFontIndex >= -1 ? Math.trunc(draft.darkFontIndex) : -1;
    entry.darkCustomFontId = draft.darkCustomFontId.trim();
    entry.darkSystemFontFamily = draft.darkSystemFontFamily.trim().substring(0, 64);
    entry.darkLineHeight = fqClampThemeLineHeight(draft.darkLineHeight);
    entry.darkHeaderOffsetOn = draft.darkHeaderOffsetOn;
    entry.darkHeaderOffset = draft.darkHeaderOffsetOn
      ? fqClampPageZoneOffset(draft.darkHeaderOffset) : 0;
    entry.darkFooterOffsetOn = draft.darkFooterOffsetOn;
    entry.darkFooterOffset = draft.darkFooterOffsetOn
      ? fqClampPageZoneOffset(draft.darkFooterOffset) : 0;
    entry.darkSideAvoidOn = draft.darkSideAvoidOn;
    entry.darkSideAvoid = draft.darkSideAvoidOn
      ? fqClampPageSideAvoid(draft.darkSideAvoid) : 0;
    entry.lightDialogue = FqReaderStore.sanitizeThemeDialogue(draft.lightDialogue);
    entry.darkDialogue = FqReaderStore.sanitizeThemeDialogue(draft.darkDialogue);
    return entry;
  }

  /** 图片导入序号（同一毫秒内多次选图去重）。 */
  private static themeImportSeq: number = 0;

  /**
   * 系统图库选图 URI → 压缩转 JPEG（限最长边 1440、质量 85）写入沙箱
   * fq_reader_bg/ct{时间戳}_{序号}.jpg（不落条目）；压缩失败回退原图拷贝。
   * 先写临时文件再原子改名，失败不产生脏文件；返回沙箱绝对路径（失败返回空串）。
   */
  public static async importThemeImage(uri: string): Promise<string> {
    const filesDir: string = FqReaderStore.filesDir;
    if (filesDir.length === 0 || uri.length === 0) {
      return '';
    }
    let ext: string = 'jpg';
    const dot: number = uri.lastIndexOf('.');
    const slash: number = uri.lastIndexOf('/');
    if (dot > slash && dot < uri.length - 1) {
      const raw: string = uri.substring(dot + 1).toLowerCase();
      if (raw === 'png' || raw === 'gif' || raw === 'webp' || raw === 'bmp' || raw === 'heic') {
        ext = raw;
      }
    }
    FqReaderStore.themeImportSeq += 1;
    const name: string = `ct${Date.now()}_${FqReaderStore.themeImportSeq}`;
    const dir: string = `${filesDir}/fq_reader_bg`;
    const tmpBase: string = `${dir}/${name}_new`;
    let target: string = `${dir}/${name}.jpg`;
    let src: fileIo.File | null = null;
    let dst: fileIo.File | null = null;
    let wroteJpeg: boolean = false;
    try {
      try {
        fileIo.mkdirSync(dir);
      } catch (error) {
        // 目录已存在
      }
      src = fileIo.openSync(uri, fileIo.OpenMode.READ_ONLY);
      // 压缩为 JPEG 小图（备份内嵌体积可控）；失败回退原图拷贝
      const packed: ArrayBuffer | null =
        await FqReaderStore.packJpegBytes(src.fd, FQ_THEME_BG_MAX_EDGE, FQ_THEME_BG_JPEG_QUALITY);
      if (packed !== null) {
        dst = fileIo.openSync(`${tmpBase}.jpg`,
          fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC);
        fileIo.writeSync(dst.fd, packed);
        fileIo.closeSync(dst);
        dst = null;
        wroteJpeg = true;
      } else {
        dst = fileIo.openSync(`${tmpBase}.${ext}`,
          fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC);
        fileIo.copyFileSync(src.fd, dst.fd);
        fileIo.closeSync(dst);
        dst = null;
        target = `${dir}/${name}.${ext}`;
      }
      fileIo.closeSync(src);
      src = null;
      try {
        fileIo.unlinkSync(target);
      } catch (unlinkError) {
        // 目标不存在属正常
      }
      fileIo.renameSync(wroteJpeg ? `${tmpBase}.jpg` : `${tmpBase}.${ext}`, target);
      return target;
    } catch (error) {
      if (src !== null) {
        try {
          fileIo.closeSync(src);
        } catch (closeError) {
          // 忽略关闭失败
        }
      }
      if (dst !== null) {
        try {
          fileIo.closeSync(dst);
        } catch (closeError) {
          // 忽略关闭失败
        }
      }
      try {
        fileIo.unlinkSync(`${tmpBase}.jpg`);
      } catch (cleanError) {
        // 忽略清理失败
      }
      try {
        fileIo.unlinkSync(`${tmpBase}.${ext}`);
      } catch (cleanError) {
        // 忽略清理失败
      }
      return '';
    }
  }

  /** 图片 fd 解码 → 最长边压到 maxEdge（小图不放大）→ JPEG（quality）字节；失败返回 null。 */
  private static async packJpegBytes(fd: number, maxEdge: number, quality: number):
    Promise<ArrayBuffer | null> {
    let source: image.ImageSource | null = null;
    let pixelMap: image.PixelMap | null = null;
    let packer: image.ImagePacker | null = null;
    try {
      source = image.createImageSource(fd);
      const info: image.ImageInfo = await source.getImageInfo();
      const width: number = info.size.width;
      const height: number = info.size.height;
      if (width <= 0 || height <= 0) {
        return null;
      }
      let targetWidth: number = width;
      let targetHeight: number = height;
      const longer: number = Math.max(width, height);
      if (longer > maxEdge) {
        const scale: number = maxEdge / longer;
        targetWidth = Math.max(1, Math.round(width * scale));
        targetHeight = Math.max(1, Math.round(height * scale));
      }
      pixelMap = await source.createPixelMap({
        desiredSize: { width: targetWidth, height: targetHeight },
      });
      packer = image.createImagePacker();
      return await packer.packing(pixelMap, { format: 'image/jpeg', quality: quality });
    } catch (error) {
      return null;
    } finally {
      if (pixelMap !== null) {
        pixelMap.release();
      }
      if (packer !== null) {
        packer.release();
      }
      if (source !== null) {
        source.release();
      }
    }
  }

  /**
   * 备份内嵌用：读背景图文件字节（文件 ≤ rawMax 直接读原文，超限压缩转 JPEG 控制体积）。
   * 文件名仅允许 fq_reader_bg/ 下的裸文件名；失败返回 null。
   */
  public static async loadBgBytesForBackup(fileName: string, rawMax: number):
    Promise<ArrayBuffer | null> {
    const clean: string = fileName.trim();
    if (FqReaderStore.filesDir.length === 0 || clean.length === 0
      || clean.length > 128 || clean.indexOf('/') >= 0 || clean.indexOf('\\') >= 0) {
      return null;
    }
    const path: string = `${FqReaderStore.filesDir}/fq_reader_bg/${clean}`;
    let size: number = -1;
    try {
      size = fileIo.statSync(path).size;
    } catch (error) {
      return null;
    }
    if (size <= 0) {
      return null;
    }
    if (size <= rawMax) {
      try {
        const data: ArrayBuffer = new ArrayBuffer(size);
        const file: fileIo.File = fileIo.openSync(path, fileIo.OpenMode.READ_ONLY);
        try {
          fileIo.readSync(file.fd, data);
        } finally {
          fileIo.closeSync(file);
        }
        return data;
      } catch (error) {
        return null;
      }
    }
    // 旧版导入的大图：压缩后再内嵌
    let src: fileIo.File | null = null;
    try {
      src = fileIo.openSync(path, fileIo.OpenMode.READ_ONLY);
      return await FqReaderStore.packJpegBytes(src.fd, FQ_THEME_BG_MAX_EDGE, FQ_THEME_BG_JPEG_QUALITY);
    } catch (error) {
      return null;
    } finally {
      if (src !== null) {
        try {
          fileIo.closeSync(src);
        } catch (closeError) {
          // 忽略关闭失败
        }
      }
    }
  }

  /** 备份恢复：背景图字节写入沙箱 fq_reader_bg/（本机已有同名文件保留现状）；失败返回 false。 */
  public static writeBgBytes(fileName: string, data: ArrayBuffer): boolean {
    const clean: string = fileName.trim();
    if (FqReaderStore.filesDir.length === 0 || clean.length === 0
      || clean.length > 128 || clean.indexOf('/') >= 0 || clean.indexOf('\\') >= 0) {
      return false;
    }
    const dir: string = `${FqReaderStore.filesDir}/fq_reader_bg`;
    const target: string = `${dir}/${clean}`;
    try {
      if (fileIo.accessSync(target)) {
        return true;
      }
    } catch (error) {
      // 文件不存在，继续写入
    }
    try {
      fileIo.mkdirSync(dir);
    } catch (error) {
      // 目录已存在
    }
    const tmp: string = `${target}.tmp`;
    let dst: fileIo.File | null = null;
    try {
      dst = fileIo.openSync(tmp,
        fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC);
      fileIo.writeSync(dst.fd, data);
      fileIo.closeSync(dst);
      dst = null;
      fileIo.renameSync(tmp, target);
      return true;
    } catch (error) {
      if (dst !== null) {
        try {
          fileIo.closeSync(dst);
        } catch (closeError) {
          // 忽略关闭失败
        }
      }
      try {
        fileIo.unlinkSync(tmp);
      } catch (cleanError) {
        // 忽略清理失败
      }
      return false;
    }
  }

  /** 新建自定义主题（draft 需至少一张背景图或一个背景色）；返回新条目（失败返回 null）。 */
  public static createCustomTheme(draft: FqCustomReaderTheme): FqCustomReaderTheme | null {
    const entry: FqCustomReaderTheme = FqReaderStore.sanitizeTheme(draft);
    if (entry.lightBgPath.length === 0 && entry.darkBgPath.length === 0
      && entry.lightBgColor.length === 0 && entry.darkBgColor.length === 0) {
      return null;
    }
    entry.id = `ct${Date.now()}`;
    if (FqReaderStore.hasCustomTheme(entry.id)) {
      return null;
    }
    FqReaderStore.settings.customThemes = FqReaderStore.settings.customThemes.concat([entry]);
    FqReaderStore.persistSettings();
    return entry;
  }

  /** 保存自定义主题编辑结果（全量替换，含双模式背景图路径）；条目不存在返回 false。 */
  public static updateCustomTheme(id: string, draft: FqCustomReaderTheme): boolean {
    const next: FqCustomReaderTheme[] = [];
    let found: boolean = false;
    for (const item of FqReaderStore.settings.customThemes) {
      if (item.id === id) {
        const updated: FqCustomReaderTheme = FqReaderStore.sanitizeTheme(draft);
        updated.id = item.id;
        next.push(updated);
        found = true;
      } else {
        next.push(item);
      }
    }
    if (!found) {
      return false;
    }
    FqReaderStore.settings.customThemes = next;
    FqReaderStore.persistSettings();
    return true;
  }

  /** 编辑弹窗名称实时写回：仅更新名称与排版参数，双模式背景图路径保持条目现值
   *  （编辑中未保存的新导入不落盘，取消时由编辑弹窗清理）。 */
  public static updateCustomThemeParams(id: string, draft: FqCustomReaderTheme): boolean {
    const next: FqCustomReaderTheme[] = [];
    let found: boolean = false;
    for (const item of FqReaderStore.settings.customThemes) {
      if (item.id === id) {
        const updated: FqCustomReaderTheme = FqReaderStore.sanitizeTheme(draft);
        updated.id = item.id;
        updated.lightBgPath = item.lightBgPath;
        updated.darkBgPath = item.darkBgPath;
        next.push(updated);
        found = true;
      } else {
        next.push(item);
      }
    }
    if (!found) {
      return false;
    }
    FqReaderStore.settings.customThemes = next;
    FqReaderStore.persistSettings();
    return true;
  }

  /** 删除自定义主题（连同双模式背景图文件；若为当前选中同时清空 customThemeId）。 */
  public static removeCustomTheme(id: string): boolean {
    const list: FqCustomReaderTheme[] = FqReaderStore.settings.customThemes;
    const next: FqCustomReaderTheme[] = [];
    let found: boolean = false;
    for (const item of list) {
      if (item.id === id) {
        found = true;
        try {
          fileIo.unlinkSync(item.lightBgPath);
        } catch (unlinkError) {
          // 文件可能已被清理
        }
        try {
          fileIo.unlinkSync(item.darkBgPath);
        } catch (unlinkError) {
          // 文件可能已被清理
        }
      } else {
        next.push(item);
      }
    }
    if (!found) {
      return false;
    }
    const wasSelected: boolean = FqReaderStore.settings.customThemeId === id;
    FqReaderStore.settings.customThemes = next;
    if (wasSelected) {
      FqReaderStore.settings.customThemeId = '';
    }
    FqReaderStore.persistSettings();
    return true;
  }

  /** 选中自定义主题（themeIndex 由调用方切换到 4）。 */
  public static selectCustomTheme(id: string): void {
    FqReaderStore.settings.customThemeId = id;
    FqReaderStore.persistSettings();
  }

  /** 按 id 查找自定义字体（未命中返回 null）。 */
  public static fontById(id: string): FqCustomReaderFont | null {
    if (id.length === 0) {
      return null;
    }
    for (const item of FqReaderStore.settings.customFonts) {
      if (item.id === id) {
        return item;
      }
    }
    return null;
  }

  /** 新增自定义字体条目（fileName 去重：命中返回既有条目）；
   * name 展示名、fileName 为 Download/包名/fonts/ 下文件名。 */
  public static addCustomFont(name: string, fileName: string): FqCustomReaderFont | null {
    const cleanName: string = name.trim().substring(0, 12);
    const cleanFile: string = fileName.trim();
    if (cleanFile.length === 0) {
      return null;
    }
    for (const item of FqReaderStore.settings.customFonts) {
      if (item.fileName === cleanFile) {
        return item;
      }
    }
    const entry: FqCustomReaderFont = new FqCustomReaderFont();
    entry.id = `cf${Date.now()}`;
    entry.name = cleanName.length > 0 ? cleanName : cleanFile;
    entry.fileName = cleanFile;
    FqReaderStore.settings.customFonts = FqReaderStore.settings.customFonts.concat([entry]);
    FqReaderStore.persistSettings();
    return entry;
  }

  /** 选中自定义字体（fontIndex 由调用方切到 3）。 */
  public static selectCustomFont(id: string): void {
    FqReaderStore.settings.customFontId = id;
    FqReaderStore.persistSettings();
  }

  /** 选中系统字体族（fontIndex 由调用方切到 4；系统已装载，直接引用无需注册）。 */
  public static selectSystemFont(family: string): void {
    FqReaderStore.settings.systemFontFamily = family.trim().substring(0, 64);
    FqReaderStore.persistSettings();
  }

  /** 删除自定义字体条目（Download 文件由调用方删除；若为当前选中同时清空 customFontId）。 */
  public static removeCustomFont(id: string): boolean {
    const next: FqCustomReaderFont[] = [];
    let found: boolean = false;
    for (const item of FqReaderStore.settings.customFonts) {
      if (item.id === id) {
        found = true;
      } else {
        next.push(item);
      }
    }
    if (!found) {
      return false;
    }
    FqReaderStore.settings.customFonts = next;
    if (FqReaderStore.settings.customFontId === id) {
      FqReaderStore.settings.customFontId = '';
    }
    // 自定义主题引用了被删字体时清引用：fontIndex 3 回退跟随全局（-1），
    // 避免主题继续指向已删除的字体 id 而静默回退系统字体。
    for (const theme of FqReaderStore.settings.customThemes) {
      if (theme.lightCustomFontId === id) {
        theme.lightCustomFontId = '';
        if (theme.lightFontIndex === 3) {
          theme.lightFontIndex = -1;
        }
      }
      if (theme.darkCustomFontId === id) {
        theme.darkCustomFontId = '';
        if (theme.darkFontIndex === 3) {
          theme.darkFontIndex = -1;
        }
      }
    }
    FqReaderStore.persistSettings();
    return true;
  }

  /** 备份恢复合并：按模式校验背景图文件仍在本机沙箱时重建条目
   *  （单模式缺图自动降级为只保留另一模式，双模式图均缺失跳过）。 */
  public static mergeCustomTheme(id: string, name: string,
    lightBgFile: string, lightFontColor: string, lightFontSize: number,
    lightFontIndex: number, lightLineHeight: number,
    darkBgFile: string, darkFontColor: string, darkFontSize: number,
    darkFontIndex: number, darkLineHeight: number,
    lightBgColor: string = '', darkBgColor: string = '',
    lightCustomFontId: string = '', darkCustomFontId: string = '',
    lightDialogue: FqThemeDialogueConfig | null = null,
    darkDialogue: FqThemeDialogueConfig | null = null,
    lightSystemFontFamily: string = '', darkSystemFontFamily: string = '',
    lightHeaderOffset: number = 0, lightHeaderOffsetOn: boolean = false,
    lightFooterOffset: number = 0, lightFooterOffsetOn: boolean = false,
    lightSideAvoid: number = 0, lightSideAvoidOn: boolean = false,
    darkHeaderOffset: number = 0, darkHeaderOffsetOn: boolean = false,
    darkFooterOffset: number = 0, darkFooterOffsetOn: boolean = false,
    darkSideAvoid: number = 0, darkSideAvoidOn: boolean = false): boolean {
    const cleanId: string = id.trim();
    if (cleanId.length === 0) {
      return false;
    }
    for (const item of FqReaderStore.settings.customThemes) {
      if (item.id === cleanId) {
        return false;
      }
    }
    const entry: FqCustomReaderTheme = new FqCustomReaderTheme();
    entry.id = cleanId;
    entry.name = fqClampThemeName(name);
    const cleanLightColor: string = fqNormalizeThemeFontColor(lightBgColor);
    const cleanDarkColor: string = fqNormalizeThemeFontColor(darkBgColor);
    if (FqReaderStore.themeBgFileExists(lightBgFile) || cleanLightColor.length > 0) {
      if (FqReaderStore.themeBgFileExists(lightBgFile)) {
        entry.lightBgPath = `${FqReaderStore.filesDir}/fq_reader_bg/${lightBgFile.trim()}`;
      }
      entry.lightBgColor = cleanLightColor;
      entry.lightFontColor = fqNormalizeThemeFontColor(lightFontColor);
      entry.lightFontSize = fqClampThemeFontSize(lightFontSize);
      entry.lightFontIndex = lightFontIndex >= -1 ? Math.trunc(lightFontIndex) : -1;
      entry.lightCustomFontId = lightCustomFontId.trim();
      entry.lightSystemFontFamily = lightSystemFontFamily.trim().substring(0, 64);
      entry.lightLineHeight = fqClampThemeLineHeight(lightLineHeight);
      entry.lightHeaderOffsetOn = lightHeaderOffsetOn;
      entry.lightHeaderOffset = lightHeaderOffsetOn ? fqClampPageZoneOffset(lightHeaderOffset) : 0;
      entry.lightFooterOffsetOn = lightFooterOffsetOn;
      entry.lightFooterOffset = lightFooterOffsetOn ? fqClampPageZoneOffset(lightFooterOffset) : 0;
      entry.lightSideAvoidOn = lightSideAvoidOn;
      entry.lightSideAvoid = lightSideAvoidOn ? fqClampPageSideAvoid(lightSideAvoid) : 0;
      entry.lightDialogue = FqReaderStore.sanitizeThemeDialogue(
        lightDialogue !== null ? lightDialogue : new FqThemeDialogueConfig());
    }
    if (FqReaderStore.themeBgFileExists(darkBgFile) || cleanDarkColor.length > 0) {
      if (FqReaderStore.themeBgFileExists(darkBgFile)) {
        entry.darkBgPath = `${FqReaderStore.filesDir}/fq_reader_bg/${darkBgFile.trim()}`;
      }
      entry.darkBgColor = cleanDarkColor;
      entry.darkFontColor = fqNormalizeThemeFontColor(darkFontColor);
      entry.darkFontSize = fqClampThemeFontSize(darkFontSize);
      entry.darkFontIndex = darkFontIndex >= -1 ? Math.trunc(darkFontIndex) : -1;
      entry.darkCustomFontId = darkCustomFontId.trim();
      entry.darkSystemFontFamily = darkSystemFontFamily.trim().substring(0, 64);
      entry.darkLineHeight = fqClampThemeLineHeight(darkLineHeight);
      entry.darkHeaderOffsetOn = darkHeaderOffsetOn;
      entry.darkHeaderOffset = darkHeaderOffsetOn ? fqClampPageZoneOffset(darkHeaderOffset) : 0;
      entry.darkFooterOffsetOn = darkFooterOffsetOn;
      entry.darkFooterOffset = darkFooterOffsetOn ? fqClampPageZoneOffset(darkFooterOffset) : 0;
      entry.darkSideAvoidOn = darkSideAvoidOn;
      entry.darkSideAvoid = darkSideAvoidOn ? fqClampPageSideAvoid(darkSideAvoid) : 0;
      entry.darkDialogue = FqReaderStore.sanitizeThemeDialogue(
        darkDialogue !== null ? darkDialogue : new FqThemeDialogueConfig());
    }
    if (!fqCustomThemeModeSet(entry, false) && !fqCustomThemeModeSet(entry, true)) {
      return false;
    }
    FqReaderStore.settings.customThemes = FqReaderStore.settings.customThemes.concat([entry]);
    FqReaderStore.persistSettings();
    return true;
  }

  /** 备份背景图文件是否仍在本机沙箱（fq_reader_bg/ 下）。 */
  private static themeBgFileExists(fileName: string): boolean {
    const clean: string = fileName.trim();
    if (clean.length === 0 || clean.indexOf('/') >= 0 || clean.indexOf('\\') >= 0) {
      return false;
    }
    try {
      return fileIo.accessSync(`${FqReaderStore.filesDir}/fq_reader_bg/${clean}`);
    } catch (error) {
      return false;
    }
  }

  /** 是否存在指定 id 的自定义主题。 */
  public static hasCustomTheme(id: string): boolean {
    for (const item of FqReaderStore.settings.customThemes) {
      if (item.id === id) {
        return true;
      }
    }
    return false;
  }

  /** 设置整体落盘（记录 v:5，含小说与漫画全部字段及自定义主题列表）。 */
  private static persistSettings(): void {
    const pref: preferences.Preferences | null = FqReaderStore.pref;
    if (pref === null) {
      return;
    }
    const rec: Record<string, Object> = {};
    rec['v'] = 6;
    rec['fontSize'] = FqReaderStore.settings.fontSize;
    rec['lineHeight'] = FqReaderStore.settings.lineHeight;
    rec['themeIndex'] = FqReaderStore.settings.themeIndex;
    rec['flipIndex'] = FqReaderStore.settings.flipIndex;
    rec['columnMode'] = FqReaderStore.settings.columnMode;
    rec['comicFlipIndex'] = FqReaderStore.settings.comicFlipIndex;
    rec['fontIndex'] = FqReaderStore.settings.fontIndex;
    rec['showParagraphComment'] = FqReaderStore.settings.showParagraphComment;
    rec['paragraphCommentColor'] = FqReaderStore.settings.paragraphCommentColor;
    rec['paragraphCommentStyle'] = FqReaderStore.settings.paragraphCommentStyle;
    rec['volumeKeyPaging'] = FqReaderStore.settings.volumeKeyPaging;
    rec['autoPageTurn'] = FqReaderStore.settings.autoPageTurn;
    rec['autoPageTurnSeconds'] = FqReaderStore.settings.autoPageTurnSeconds;
    rec['tapPagingMode'] = FqReaderStore.settings.tapPagingMode;
    rec['comicScreenOrientation'] = FqReaderStore.settings.comicScreenOrientation;
    rec['comicHeaderOffsetVp'] = FqReaderStore.settings.comicHeaderOffsetVp;
    rec['comicFooterOffsetVp'] = FqReaderStore.settings.comicFooterOffsetVp;
    rec['comicShowHeaderFooter'] = FqReaderStore.settings.comicShowHeaderFooter;
    rec['comicSuperResolution'] = FqReaderStore.settings.comicSuperResolution;
    rec['readerBrightness'] = FqReaderStore.settings.readerBrightness;
    rec['readerAutoBrightness'] = FqReaderStore.settings.readerAutoBrightness;
    rec['readerFollowSystemBrightness'] = FqReaderStore.settings.readerFollowSystemBrightness;
    rec['readerAppearanceMode'] = FqReaderStore.settings.readerAppearanceMode;
    rec['comicAppearanceMode'] = FqReaderStore.settings.comicAppearanceMode;
    rec['headerOffsetVp'] = FqReaderStore.settings.headerOffsetVp;
    rec['footerOffsetVp'] = FqReaderStore.settings.footerOffsetVp;
    rec['sideAvoidVp'] = FqReaderStore.settings.sideAvoidVp;
    rec['dialogueHighlightColor'] = FqReaderStore.settings.dialogueHighlightColor;
    rec['dialogueBgOn'] = FqReaderStore.settings.dialogueBgOn;
    rec['dialogueUnderlineOn'] = FqReaderStore.settings.dialogueUnderlineOn;
    rec['dialogueFontColorOn'] = FqReaderStore.settings.dialogueFontColorOn;
    rec['dialogueUnderlineStyle'] = FqReaderStore.settings.dialogueUnderlineStyle;
    rec['customDialogueColors'] = JSON.stringify(FqReaderStore.settings.customDialogueColors);
    rec['customParagraphColors'] = JSON.stringify(FqReaderStore.settings.customParagraphColors);
    rec['customBgColors'] = JSON.stringify(FqReaderStore.settings.customBgColors);
    const themes: Record<string, Object>[] = [];
    for (const item of FqReaderStore.settings.customThemes) {
      const themeRec: Record<string, Object> = {};
      themeRec['id'] = item.id;
      themeRec['name'] = item.name;
      themeRec['lightBgPath'] = item.lightBgPath;
      themeRec['lightBgColor'] = item.lightBgColor;
      themeRec['lightFontColor'] = item.lightFontColor;
      themeRec['lightFontSize'] = item.lightFontSize;
      themeRec['lightFontIndex'] = item.lightFontIndex;
      themeRec['lightCustomFontId'] = item.lightCustomFontId;
      themeRec['lightSystemFontFamily'] = item.lightSystemFontFamily;
      themeRec['lightLineHeight'] = item.lightLineHeight;
      themeRec['lightHeaderOffsetOn'] = item.lightHeaderOffsetOn;
      themeRec['lightHeaderOffset'] = item.lightHeaderOffset;
      themeRec['lightFooterOffsetOn'] = item.lightFooterOffsetOn;
      themeRec['lightFooterOffset'] = item.lightFooterOffset;
      themeRec['lightSideAvoidOn'] = item.lightSideAvoidOn;
      themeRec['lightSideAvoid'] = item.lightSideAvoid;
      themeRec['darkBgPath'] = item.darkBgPath;
      themeRec['darkBgColor'] = item.darkBgColor;
      themeRec['darkFontColor'] = item.darkFontColor;
      themeRec['darkFontSize'] = item.darkFontSize;
      themeRec['darkFontIndex'] = item.darkFontIndex;
      themeRec['darkCustomFontId'] = item.darkCustomFontId;
      themeRec['darkSystemFontFamily'] = item.darkSystemFontFamily;
      themeRec['darkLineHeight'] = item.darkLineHeight;
      themeRec['darkHeaderOffsetOn'] = item.darkHeaderOffsetOn;
      themeRec['darkHeaderOffset'] = item.darkHeaderOffset;
      themeRec['darkFooterOffsetOn'] = item.darkFooterOffsetOn;
      themeRec['darkFooterOffset'] = item.darkFooterOffset;
      themeRec['darkSideAvoidOn'] = item.darkSideAvoidOn;
      themeRec['darkSideAvoid'] = item.darkSideAvoid;
      themeRec['lightDialogue'] = fqThemeDialogueToRecord(item.lightDialogue);
      themeRec['darkDialogue'] = fqThemeDialogueToRecord(item.darkDialogue);
      themes.push(themeRec);
    }
    rec['customThemes'] = JSON.stringify(themes);
    rec['customThemeId'] = FqReaderStore.settings.customThemeId;
    rec['customFontColors'] = JSON.stringify(FqReaderStore.settings.customFontColors);
    const fonts: Record<string, Object>[] = [];
    for (const item of FqReaderStore.settings.customFonts) {
      const fontRec: Record<string, Object> = {};
      fontRec['id'] = item.id;
      fontRec['name'] = item.name;
      fontRec['fileName'] = item.fileName;
      fonts.push(fontRec);
    }
    rec['customFonts'] = JSON.stringify(fonts);
    rec['customFontId'] = FqReaderStore.settings.customFontId;
    rec['systemFontFamily'] = FqReaderStore.settings.systemFontFamily;
    try {
      pref.putSync(FQ_READER_KEY_SETTINGS, JSON.stringify(rec));
      pref.flush().catch((): void => {
        // 落盘失败不阻断
      });
    } catch (error) {
      // 序列化/写入失败不阻断
    }
  }

  /** 读取单书进度；无记录时 chapterIndex 为 -1。 */
  public static getProgress(bookId: string): FqReaderProgress {
    const cached: FqReaderProgress | undefined = FqReaderStore.progressCache.get(bookId);
    if (cached !== undefined) {
      return cached;
    }
    const pref: preferences.Preferences | null = FqReaderStore.pref;
    if (pref === null || bookId.length === 0) {
      return new FqReaderProgress(-1, '');
    }
    let text: string = '';
    try {
      const raw: preferences.ValueType = pref.getSync(`${FQ_READER_KEY_PROGRESS}${bookId}`, '');
      if (typeof raw === 'string') {
        text = raw;
      }
    } catch (error) {
      return new FqReaderProgress(-1, '');
    }
    if (text.length === 0) {
      return new FqReaderProgress(-1, '');
    }
    try {
      const parsed: Object | null = JSON.parse(text);
      const rec: Record<string, Object> | null = parsed === null ? null : fqAsRecord(parsed);
      if (rec === null) {
        return new FqReaderProgress(-1, '');
      }
      const chapterIndex: Object | undefined = rec['chapterIndex'];
      const domPos: Object | undefined = rec['domPos'];
      if (typeof chapterIndex !== 'number' || typeof domPos !== 'string') {
        return new FqReaderProgress(-1, '');
      }
      const percentRaw: Object | undefined = rec['percent'];
      let percent: number = -1;
      if (typeof percentRaw === 'number' && percentRaw >= 0 && percentRaw <= 100) {
        percent = Math.trunc(percentRaw);
      }
      const updatedAtRaw: Object | undefined = rec['updatedAt'];
      let updatedAt: number = 0;
      if (typeof updatedAtRaw === 'number' && updatedAtRaw > 0) {
        updatedAt = Math.trunc(updatedAtRaw);
      }
      const progress: FqReaderProgress =
        new FqReaderProgress(Math.trunc(chapterIndex), domPos, percent, updatedAt);
      FqReaderStore.progressCache.set(bookId, progress);
      return progress;
    } catch (error) {
      return new FqReaderProgress(-1, '');
    }
  }

  /** updatedAt：-1（默认）= 写入当前时间戳；≥0 = 保留传入值（备份恢复）。 */
  public static saveProgress(bookId: string, chapterIndex: number, domPos: string,
    percent: number = -1, updatedAt: number = -1): void {
    const pref: preferences.Preferences | null = FqReaderStore.pref;
    if (pref === null || bookId.length === 0) {
      return;
    }
    const prevPercent: number = FqReaderStore.getProgress(bookId).percent;
    // percent < 0：调用方未提供（导入/恢复/进度回填等），保留既有整书百分比
    const eff: number = percent >= 0 ? Math.min(100, Math.max(0, Math.trunc(percent)))
      : prevPercent;
    const rec: Record<string, Object> = {};
    rec['chapterIndex'] = chapterIndex;
    rec['domPos'] = domPos;
    const effUpdatedAt: number = updatedAt >= 0 ? Math.trunc(updatedAt) : Date.now();
    rec['updatedAt'] = effUpdatedAt;
    if (eff >= 0) {
      rec['percent'] = eff;
    }
    try {
      pref.putSync(`${FQ_READER_KEY_PROGRESS}${bookId}`, JSON.stringify(rec));
      pref.flush().catch((_error: BusinessError): void => {
        // 落盘失败不阻断
      });
      // 内存缓存同步更新（含 updatedAt 语义：0 = 未记录）
      FqReaderStore.progressCache.set(bookId,
        new FqReaderProgress(chapterIndex, domPos, eff, effUpdatedAt));
    } catch (error) {
      // 忽略写入失败
    }
    // 整书百分比变化（含首次记录）→ 版本总线 +1，书架封面角标实时刷新
    if (prevPercent !== eff) {
      fqStoreBus.readerProgressBookId = bookId;
      fqStoreBus.readerProgressVersion++;
    }
  }

  /** 读取单书各章已排版页数（chapterIndex → 页数）。 */
  public static getChapterPages(bookId: string): Map<number, number> {
    const result: Map<number, number> = new Map();
    const pref: preferences.Preferences | null = FqReaderStore.pref;
    if (pref === null || bookId.length === 0) {
      return result;
    }
    let text: string = '';
    try {
      const raw: preferences.ValueType = pref.getSync(`${FQ_READER_KEY_PAGES}${bookId}`, '');
      if (typeof raw === 'string') {
        text = raw;
      }
    } catch (error) {
      return result;
    }
    if (text.length === 0) {
      return result;
    }
    try {
      const parsed: Object | null = JSON.parse(text);
      const rec: Record<string, Object> | null = parsed === null ? null : fqAsRecord(parsed);
      if (rec === null) {
        return result;
      }
      for (const key of fqKeys(rec)) {
        const value: Object | undefined = rec[key];
        const index: number = Number.parseInt(key, 10);
        if (typeof value === 'number' && value > 0 && !Number.isNaN(index) && index >= 0) {
          result.set(index, Math.trunc(value));
        }
      }
    } catch (error) {
      // 损坏数据按空处理
    }
    return result;
  }

  public static saveChapterPages(bookId: string, pages: Map<number, number>): void {
    const pref: preferences.Preferences | null = FqReaderStore.pref;
    if (pref === null || bookId.length === 0) {
      return;
    }
    const rec: Record<string, Object> = {};
    pages.forEach((value: number, key: number): void => {
      rec[`${key}`] = value;
    });
    try {
      pref.putSync(`${FQ_READER_KEY_PAGES}${bookId}`, JSON.stringify(rec));
      pref.flush().catch((_error: BusinessError): void => {
        // 落盘失败不阻断
      });
    } catch (error) {
      // 忽略写入失败
    }
  }

  /** 读取单书已读章节集合（读毕章节，目录进度用；"a-b,c" 区间串持久化）。 */
  public static getReadChapters(bookId: string): Set<number> {
    const result: Set<number> = new Set();
    const pref: preferences.Preferences | null = FqReaderStore.pref;
    if (pref === null || bookId.length === 0) {
      return result;
    }
    let text: string = '';
    try {
      const raw: preferences.ValueType = pref.getSync(`${FQ_READER_KEY_READ}${bookId}`, '');
      if (typeof raw === 'string') {
        text = raw;
      }
    } catch (error) {
      return result;
    }
    return fqDecodeReadRanges(text);
  }

  public static saveReadChapters(bookId: string, chapters: Set<number>): void {
    const pref: preferences.Preferences | null = FqReaderStore.pref;
    if (pref === null || bookId.length === 0) {
      return;
    }
    try {
      pref.putSync(`${FQ_READER_KEY_READ}${bookId}`, fqEncodeReadRanges(chapters));
      pref.flush().catch((_error: BusinessError): void => {
        // 落盘失败不阻断
      });
    } catch (error) {
      // 忽略写入失败
    }
  }

  /** 全部有阅读进度的书 id（备份导出用）。 */
  public static progressBookIds(): string[] {
    const result: string[] = [];
    const pref: preferences.Preferences | null = FqReaderStore.pref;
    if (pref === null) {
      return result;
    }
    const all: Record<string, Object> | null = fqAsRecord(pref.getAllSync());
    if (all === null) {
      return result;
    }
    for (const key of Object.keys(all)) {
      if (key.startsWith(FQ_READER_KEY_PROGRESS)) {
        result.push(key.substring(FQ_READER_KEY_PROGRESS.length));
      }
    }
    return result;
  }
}

/** 已读章节区间串编码：连续下标合并为 "a-b"，单值 "a"，逗号连接。 */
export function fqEncodeReadRanges(chapters: Set<number>): string {
  const indices: number[] = [];
  chapters.forEach((value: number): void => {
    if (value >= 0) {
      indices.push(value);
    }
  });
  indices.sort((a: number, b: number): number => a - b);
  const parts: string[] = [];
  let index: number = 0;
  while (index < indices.length) {
    let end: number = index;
    while (end + 1 < indices.length && indices[end + 1] === indices[end] + 1) {
      end++;
    }
    parts.push(end === index ? `${indices[index]}` : `${indices[index]}-${indices[end]}`);
    index = end + 1;
  }
  return parts.join(',');
}

/** 已读章节区间串解码："a-b,c" → 下标集合；越界/非法片段跳过。 */
export function fqDecodeReadRanges(text: string): Set<number> {
  const result: Set<number> = new Set();
  if (text.trim().length === 0) {
    return result;
  }
  const parts: string[] = text.split(',');
  for (const part of parts) {
    if (part.length === 0) {
      continue;
    }
    const dash: number = part.indexOf('-');
    if (dash < 0) {
      const value: number = Number.parseInt(part, 10);
      if (!Number.isNaN(value) && value >= 0) {
        result.add(value);
      }
      continue;
    }
    const start: number = Number.parseInt(part.substring(0, dash), 10);
    const end: number = Number.parseInt(part.substring(dash + 1), 10);
    if (Number.isNaN(start) || Number.isNaN(end) || start < 0 || end < start) {
      continue;
    }
    for (let value: number = start; value <= end; value++) {
      result.add(value);
    }
  }
  return result;
}
