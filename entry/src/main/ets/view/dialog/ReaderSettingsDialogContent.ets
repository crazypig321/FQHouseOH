/**
 * 「阅读设置」弹窗内容（经 utils/DialogUtils 的 DialogManager.OpenDialog('阅读设置') 打开，
 * 由宿主页 CustomContentDialog 装配：无标题无按钮仅内容区，悬于工具条上方居中）：
 * 内容 List 纵向排布（超屏可滚动）；
 * 字号+行距同排/主题/字体/翻页/段评/音量键翻页六行；当前值经 @Param 注入、变更经 @Event 回调宿主页；
 * 字体行：「添加」导入卡片 + 系统字体 Select（首项跟随系统 + 字体服务枚举列表）+ 导入字体横滚 List；
 * 主题行为「添加」固定卡片 + 横向滚动 List + ForEach（@Computed 选项，键含名称/图路径，改名换图即重建）：
 * 预设档 + 自定义主题列表（缩略图按应生效模式取图）；添加卡片固定在前，滑动主题时不随滚动划走；
 * 配色跟随系统深浅色（弹窗卡片为系统色），阅读主题常量集中于此导出供宿主页共用。
 */
import { FQ_FONT_OPTIONS, FqFontOption } from '../../core/FqOnlineParser';
import { FqCustomColor, FqCustomReaderFont, FqCustomReaderTheme, FqReaderStore, fqCustomThemeUseDark, FQ_DIALOGUE_DECORATION_STYLE_LABELS, FQ_DIALOGUE_COLORS, FQ_DIALOGUE_COLOR_LABELS, FQ_PARAGRAPH_COMMENT_COLORS, FQ_PARAGRAPH_COMMENT_COLOR_LABELS, FQ_PARAGRAPH_COMMENT_STYLE_LABELS } from '../../core/FqReaderStore';
import { FqSystemFontEntry, fqSystemFontListAsync } from '../../core/FqSystemFonts';
import { FqAppSettingsStore, FQ_THEME_DARK, FQ_THEME_LIGHT } from '../../core/FqAppSettingsStore';
import { appState } from '../../entryability/AppState';
import { themeUtils } from '../../utils/ThemeUtils';
import { selectImmersiveModifier } from '../../utils/ModifierUtils';
import { DialogManager, FqCustomColorResult } from '../../utils/DialogUtils';
import { FqMenu, FqMenuItem } from '../CommonMenu';
import { SettingChip } from '../CommonCom';

/** 阅读主题：themeColor 仅支持 6 位色值（无透明度）。 */
export interface FqReaderTheme {
  readonly fontColor: string;
  readonly background: string;
  readonly night: boolean;
  readonly label: string;
}

/** 阅读主题档位（下标与 themeIndex 对应，-1 为跟随系统，4 为自定义主题）。 */
export const FQ_READER_THEMES: FqReaderTheme[] = [
  { fontColor: '#1F2329', background: '#F6F4EF', night: false, label: '纸白' },
  { fontColor: '#3E2F1C', background: '#F0E4C8', night: false, label: '米黄' },
  { fontColor: '#273128', background: '#E8F1DF', night: false, label: '青绿' },
  { fontColor: '#9AA0A6', background: '#151719', night: true, label: '夜间' },
];

/** 翻页模式标签（下标与 flipIndex 对应）。 */
export const FQ_READER_FLIP_LABELS: string[] = ['仿真', '横滑', '上下'];

/** 双页栏布局标签（下标与 columnMode 对应；仅分页阅读生效，上下滚动恒单栏）。 */
export const FQ_READER_COLUMN_LABELS: string[] = ['自动', '单栏', '双栏'];

/** 「高亮对话形式」菜单锚点 id（FqMenu 在该 chip 下方打开）。 */
const FQ_DIALOGUE_FORMS_ANCHOR_ID: string = 'fq_dialogue_forms_anchor';

/** 「屏幕区域点击翻页功能」菜单锚点 id（FqMenu 在该 chip 下方打开）。 */
const FQ_TAP_PAGING_ANCHOR_ID: string = 'fq_tap_paging_anchor';

/** 屏幕区域点击翻页模式标签（下标与 tapPagingMode 对应；智感握姿档设置未开启时置灰不可选）。 */
export const FQ_TAP_PAGING_LABELS: string[] = ['右翻页', '左翻页', '智感握姿', '双手翻页'];

/** 生效阅读主题（-1 跟随系统：深色→夜间，浅色→纸白；4 自定义主题：字色随系统；供弹窗宿主计算跟随色卡预览）。 */
export function fqEffectiveReaderTheme(themeIndex: number, systemDark: boolean): FqReaderTheme {
  const index: number = themeIndex === -1 || themeIndex === 4 ? (systemDark ? 3 : 0) : themeIndex;
  return FQ_READER_THEMES[index] ?? FQ_READER_THEMES[0];
}

/** 主题行选项：预设档 / 自定义主题。 */
export class FqThemeOption {
  /** 'preset' 预设档 / 'custom' 自定义主题。 */
  kind: string = 'preset';
  /** 预设档主题下标（-1 跟随 / 0 纸白 / 1 米黄 / 2 青绿 / 3 夜间）。 */
  presetIndex: number = 0;
  /** 自定义主题条目（kind='custom' 时非空）。 */
  custom: FqCustomReaderTheme | null = null;
}

@ComponentV2
export struct ReaderSettingsDialogContent {
  @Param fontSize: number = 19;
  @Param lineHeight: number = 1.9;
  @Param themeIndex: number = 0;
  @Param flipIndex: number = 0;
  /** 双页栏布局（0 自动 / 1 单栏 / 2 双栏；仅分页阅读生效）。 */
  @Param columnMode: number = 1;
  @Param fontIndex: number = 0;
  /** 段评显示开关（关闭后不显示段评气泡与计数）。 */
  @Param showParagraphComment: boolean = true;
  /** 段评气泡颜色（空 = 跟随主题默认图标色）。 */
  @Param paragraphCommentColor: string = '';
  /** 段评气泡样式（0 圆角 / 1 方形 / 2 圆形 / 3 胶囊）。 */
  @Param paragraphCommentStyle: number = 0;
  /** 对话高亮色（空 = 关闭；#RRGGBB / #AARRGGBB）。 */
  @Param dialogueHighlightColor: string = '';
  /** 对话高亮底色开关（三开关可组合，全关 = 关闭高亮）。 */
  @Param dialogueBgOn: boolean = true;
  /** 对话高亮下划线开关（线型见 dialogueUnderlineStyle）。 */
  @Param dialogueUnderlineOn: boolean = false;
  /** 对话高亮字色开关。 */
  @Param dialogueFontColorOn: boolean = false;
  /** 下划线线型（0-4 对应 TextDecorationStyle 五种线型）。 */
  @Param dialogueUnderlineStyle: number = 0;
  /** 音量键翻页开关（分页模式音量上/下 = 上/下一页，优先于调节音量）。 */
  @Param volumeKeyPaging: boolean = false;
  /** 自动翻页开关与间隔（秒/页）。 */
  @Param autoPageTurn: boolean = false;
  @Param autoPageTurnSeconds: number = 15;
  /** 屏幕区域点击翻页模式（0 右翻页 / 1 左翻页 / 2 智感握姿随握持手）。 */
  @Param tapPagingMode: number = 0;
  /** 自定义阅读主题列表（数组整体替换，经 @Monitor 同步数据源）。 */
  @Param customThemes: FqCustomReaderTheme[] = [];
  /** 当前选中的自定义主题 id（themeIndex=3 时生效）。 */
  @Param customThemeId: string = '';
  /** 自定义阅读字体列表（fontIndex=3 生效，文件存 Download/包名/fonts/）。 */
  @Param customFonts: FqCustomReaderFont[] = [];
  /** 当前选中的自定义字体 id（fontIndex=3 时生效）。 */
  @Param customFontId: string = '';
  /** 系统字体族名（fontIndex=4 时生效；空 = 未选择）。 */
  @Param systemFontFamily: string = '';
  /** 眉页上下偏移（vp，-60~60，默认 0；正值向下）。 */
  @Param headerOffsetVp: number = 0;
  /** 眉脚上下偏移（vp，-60~60，默认 0；正值向下）。 */
  @Param footerOffsetVp: number = 0;
  /** 正文左右避让距离（vp，0~60，默认 0）。 */
  @Param sideAvoidVp: number = 0;
  /** 「跟随系统」色卡预览背景（当前生效主题背景）。 */
  @Param followThemeBg: string = '#F6F4EF';
  /** 「跟随系统」色卡预览字色（当前生效主题字色）。 */
  @Param followThemeFont: string = '#1F2329';
  @Event fontSizeChange: (delta: number) => void = (_delta: number): void => {};
  @Event lineHeightChange: (delta: number) => void = (_delta: number): void => {};
  @Event themeChange: (index: number) => void = (_index: number): void => {};
  @Event fontChange: (index: number) => void = (_index: number): void => {};
  @Event flipChange: (index: number) => void = (_index: number): void => {};
  @Event columnModeChange: (mode: number) => void = (_mode: number): void => {};
  @Event showParagraphCommentChange: (on: boolean) => void = (_on: boolean): void => {};
  /** 对话高亮选色（空串 = 关闭高亮）。 */
  @Event dialogueHighlightColorChange: (color: string) => void = (_color: string): void => {};
  /** 切换对话高亮形式（底色/下划线/字色三开关组合，全关 = 关闭）。 */
  @Event dialogueFormsChange: (bgOn: boolean, underlineOn: boolean, fontColorOn: boolean) => void =
    (_bgOn: boolean, _underlineOn: boolean, _fontColorOn: boolean): void => {};
  /** 切换下划线线型（0-4）。 */
  @Event dialogueUnderlineStyleChange: (style: number) => void = (_style: number): void => {};
  @Event volumeKeyPagingChange: (on: boolean) => void = (_on: boolean): void => {};
  /** 眉页/眉脚上下偏移与左右避让（vp；全局默认值）。 */
  @Event pageLayoutChange: (headerOffsetVp: number, footerOffsetVp: number, sideAvoidVp: number) => void =
    (_headerOffsetVp: number, _footerOffsetVp: number, _sideAvoidVp: number): void => {};
  @Event tapPagingModeChange: (mode: number) => void = (_mode: number): void => {};
  /** 图库选图新增自定义主题。 */
  @Event addCustomThemeChange: () => void = (): void => {};
  /** 选中指定自定义主题。 */
  @Event selectCustomThemeChange: (id: string) => void = (_id: string): void => {};
  /** 长按自定义主题：编辑参数（名称/字色/字号/字体/行距）。 */
  @Event editCustomThemeChange: (id: string) => void = (_id: string): void => {};
  /** 字体行「添加」chip：文档选择器选字体文件导入。 */
  @Event addCustomFontChange: () => void = (): void => {};
  /** 选中指定自定义字体（fontIndex 切到 3）。 */
  @Event selectCustomFontChange: (id: string) => void = (_id: string): void => {};
  /** 选择系统字体族（fontIndex 切到 4）。 */
  @Event selectSystemFontChange: (family: string) => void = (_family: string): void => {};
  /** 长按自定义字体：确认后删除字体文件与条目。 */
  @Event removeCustomFontChange: (id: string) => void = (_id: string): void => {};

  /** 主题列表滚动控制器（打开/选中变化时滚到选中项）。 */
  private themeScroller: Scroller = new Scroller();
  /** 字体列表滚动控制器（打开/选中变化时滚到选中项）。 */
  private fontScroller: Scroller = new Scroller();
  /** 自定义对话高亮色板（持久化于 FqReaderStore，弹窗打开时读入）。 */
  @Local customColors: FqCustomColor[] = [];
  /** 系统字体列表（字体服务 API 枚举，打开时异步拉取，进程内缓存）。 */
  @Local systemFontEntries: FqSystemFontEntry[] = [];
  /** 高亮对话颜色行显隐（aboutToAppear 初始化 + @Monitor 同步，切换包 animateTo 让卡片高度与行转场同步过渡）。 */
  @Local colorRowVisible: boolean = true;

  aboutToAppear(): void {
    this.customColors = FqReaderStore.getCustomDialogueColors();
    this.colorRowVisible = this.dialogueFormsOn();
    void this.loadSystemFonts();
  }

  /** 拉取系统字体列表（字体服务 API 主链路，失败回退扫描，均无则空列表）。 */
  private async loadSystemFonts(): Promise<void> {
    try {
      this.systemFontEntries = await fqSystemFontListAsync();
    } catch (error) {
      this.systemFontEntries = [];
    }
  }

  /** 眉页/眉脚偏移显示文案（带符号 + vp 单位）。 */
  private offsetLabel(value: number): string {
    const rounded: number = Math.round(value);
    return `${rounded > 0 ? '+' : ''}${rounded}vp`;
  }

  /** 双页行说明文案（按当前选中模式，简短说明生效条件）。 */
  private columnModeHint(): string {
    if (this.columnMode === 0) {
      return '宽屏横屏时自动双栏';
    }
    if (this.columnMode === 2) {
      return '屏幕够宽时左右双栏';
    }
    return '始终单栏';
  }

  /** 选中项变化：主题列表滚到选中项（已在可视区时 AUTO 不动）。 */
  @Monitor('themeIndex', 'customThemeId')
  onThemeSelectionChanged(): void {
    this.scrollToThemeSelection();
  }

  /** 选中项变化：字体列表滚到选中项（已在可视区时 AUTO 不动）。 */
  @Monitor('fontIndex', 'customFontId')
  onFontSelectionChanged(): void {
    this.scrollToFontSelection();
  }

  /** 高亮形式开关回流的颜色行显隐：包进 animateTo（不包动画时卡片高度瞬变会裁掉行退出转场，faqs-arkui-477）。 */
  @Monitor('dialogueBgOn', 'dialogueUnderlineOn', 'dialogueFontColorOn')
  onDialogueFormsParamChanged(): void {
    const target: boolean = this.dialogueFormsOn();
    if (target === this.colorRowVisible) {
      return;
    }
    this.getUIContext().animateTo({ duration: 200, curve: Curve.EaseInOut }, (): void => {
      this.colorRowVisible = target;
    });
  }

  /** 主题行滚动选项（预设 4 项 + 自定义主题列表；key 含名称/图路径，改名即重建项）。「添加」卡片固定在列表前端不随滚动。 */
  @Computed
  get themeOptions(): FqThemeOption[] {
    const options: FqThemeOption[] = [];
    const presetIndexes: number[] = [-1, 0, 1, 2, 3];
    for (const presetIndex of presetIndexes) {
      const option: FqThemeOption = new FqThemeOption();
      option.kind = 'preset';
      option.presetIndex = presetIndex;
      options.push(option);
    }
    for (const theme of this.customThemes) {
      const option: FqThemeOption = new FqThemeOption();
      option.kind = 'custom';
      option.custom = theme;
      options.push(option);
    }
    return options;
  }

  build() {
    List({ space: 16 }) {
      ListItem() {
        Row({ space: 16 }) {
          Row({ space: 10 }) {
            Text('字号')
              .fontSize(14)
              .fontColor(themeUtils.textColor)
            SettingChip($r('sys.symbol.minus'), (): void => {
              this.fontSizeChange(-1);
            })
            Text(`${this.fontSize}`)
              .fontSize(14)
              .fontColor(themeUtils.textColor)
              .width(22)
              .textAlign(TextAlign.Center)
            SettingChip($r('sys.symbol.plus'), (): void => {
              this.fontSizeChange(1);
            })
          }
          .layoutWeight(1)
          .justifyContent(FlexAlign.SpaceBetween)

          Divider()
            .vertical(true)
            .height(20)
            .color($r('sys.color.comp_divider'))

          Row({ space: 10 }) {
            Text('行距')
              .fontSize(14)
              .fontColor(themeUtils.textColor)
            SettingChip($r('sys.symbol.minus'), (): void => {
              this.lineHeightChange(-0.1);
            })
            Text(`${this.lineHeight.toFixed(1)}`)
              .fontSize(14)
              .fontColor(themeUtils.textColor)
              .width(28)
              .textAlign(TextAlign.Center)
            SettingChip($r('sys.symbol.plus'), (): void => {
              this.lineHeightChange(0.1);
            })
          }
          .layoutWeight(1)
          .justifyContent(FlexAlign.SpaceBetween)
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)
        .justifyContent(FlexAlign.SpaceBetween)
      }

      ListItem() {
        Column({ space: 4 }) {
          Row() {
            Text('眉页位置')
              .fontSize(14)
              .fontColor(themeUtils.textColor)
            Text('正值向下靠近正文')
              .fontSize(11)
              .fontColor(themeUtils.terTextColor)
              .margin({ left: 8 })
            Blank()
            Text(this.offsetLabel(this.headerOffsetVp))
              .fontSize(12)
              .fontColor(themeUtils.terTextColor)
          }
          .width('100%')
          .alignItems(VerticalAlign.Center)
          Slider({
            value: this.headerOffsetVp,
            min: -60,
            max: 60,
            step: 1,
          })
            .width('100%')
            .selectedColor(appState.accentColor)
            .trackColor($r('sys.color.comp_divider'))
            .blockColor(appState.accentColor)
            .onChange((value: number): void => {
              this.pageLayoutChange(Math.round(value), this.footerOffsetVp, this.sideAvoidVp);
            })
        }
        .width('100%')
      }

      ListItem() {
        Column({ space: 4 }) {
          Row() {
            Text('眉脚位置')
              .fontSize(14)
              .fontColor(themeUtils.textColor)
            Text('正值向下靠近底部')
              .fontSize(11)
              .fontColor(themeUtils.terTextColor)
              .margin({ left: 8 })
            Blank()
            Text(this.offsetLabel(this.footerOffsetVp))
              .fontSize(12)
              .fontColor(themeUtils.terTextColor)
          }
          .width('100%')
          .alignItems(VerticalAlign.Center)
          Slider({
            value: this.footerOffsetVp,
            min: -60,
            max: 60,
            step: 1,
          })
            .width('100%')
            .selectedColor(appState.accentColor)
            .trackColor($r('sys.color.comp_divider'))
            .blockColor(appState.accentColor)
            .onChange((value: number): void => {
              this.pageLayoutChange(this.headerOffsetVp, Math.round(value), this.sideAvoidVp);
            })
        }
        .width('100%')
      }

      ListItem() {
        Column({ space: 4 }) {
          Row() {
            Text('左右避让')
              .fontSize(14)
              .fontColor(themeUtils.textColor)
            Text('正文左右额外留白')
              .fontSize(11)
              .fontColor(themeUtils.terTextColor)
              .margin({ left: 8 })
            Blank()
            Text(`${Math.round(this.sideAvoidVp)}vp`)
              .fontSize(12)
              .fontColor(themeUtils.terTextColor)
          }
          .width('100%')
          .alignItems(VerticalAlign.Center)
          Slider({
            value: this.sideAvoidVp,
            min: 0,
            max: 60,
            step: 1,
          })
            .width('100%')
            .selectedColor(appState.accentColor)
            .trackColor($r('sys.color.comp_divider'))
            .blockColor(appState.accentColor)
            .onChange((value: number, mode: SliderChangeMode): void => {
              if (mode === SliderChangeMode.End || mode === SliderChangeMode.Click) {
                this.pageLayoutChange(this.headerOffsetVp, this.footerOffsetVp, Math.round(value));
              }
            })
        }
        .width('100%')
      }

      ListItem() {
        Row({ space: 8 }) {
          Text('主题')
            .fontSize(14)
            .fontColor(themeUtils.textColor)
            .width(36)
          this.AddThemeCard()
          List({ space: 12, scroller: this.themeScroller }) {
            ForEach(this.themeOptions, (option: FqThemeOption) => {
              ListItem() {
                this.ThemeOptionView(option)
              }
            }, (option: FqThemeOption): string => this.optionKeyOf(option))
          }
          .listDirection(Axis.Horizontal)
          .layoutWeight(1)
          .height(54)
          .scrollBar(BarState.Off)
          .edgeEffect(EdgeEffect.Spring)
          .alignListItem(ListItemAlign.Center)
          .onAppear((): void => {
            this.scrollToThemeSelection();
          })
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)
      }

      ListItem() {
        Row({ space: 8 }) {
          Text('字体')
            .fontSize(14)
            .fontColor(themeUtils.textColor)
            .width(36)
          this.AddFontCard()
          Select(this.systemFontSelectOptions())
            .selected(this.systemFontSelectIndex())
            .value(this.systemFontSelectValue())
            .font({ size: 12 })
            .fontColor(themeUtils.textColor)
            .optionFont({ size: 14 })
            .optionFontColor(themeUtils.textColor)
            .selectedOptionFont({ size: 14 })
            .selectedOptionFontColor(appState.accentColor)
            .height(28)
            .constraintSize({ maxWidth: 150 })
            .backgroundColor($r('app.color.reader_chip_bg'))
            .borderRadius(14)
            .onSelect((index: number, _value: string): void => {
              if (index <= 0) {
                this.fontChange(0);
                return;
              }
              const entry: FqSystemFontEntry | undefined = this.systemFontEntries[index - 1];
              if (entry !== undefined) {
                this.selectSystemFontChange(entry.family);
              }
            })
            .attributeModifier(selectImmersiveModifier)
          List({ space: 8, scroller: this.fontScroller }) {
            if (this.fontIndex === 1 || this.fontIndex === 2) {
              ListItem() {
                this.LegacyFontChip()
              }
            }
            ForEach(this.customFonts, (font: FqCustomReaderFont) => {
              ListItem() {
                this.CustomFontChip(font)
              }
            }, (font: FqCustomReaderFont): string => `cf_${font.id}_${font.name}`)
          }
          .listDirection(Axis.Horizontal)
          .layoutWeight(1)
          .height(28)
          .scrollBar(BarState.Off)
          .edgeEffect(EdgeEffect.Spring)
          .alignListItem(ListItemAlign.Center)
          .onAppear((): void => {
            this.scrollToFontSelection();
          })
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)
      }

      ListItem() {
        Row({ space: 12 }) {
          Text('翻页')
            .fontSize(14)
            .fontColor(themeUtils.textColor)
            .width(36)
          ForEach(FQ_READER_FLIP_LABELS, (label: string, index: number) => {
            Text(label)
              .fontSize(12)
              .fontColor(this.flipIndex === index ? '#FFFFFF' : themeUtils.textColor)
              .backgroundColor(this.flipIndex === index ? appState.accentColor : 'transparent')
              .borderRadius(13)
              .padding({ left: 12, right: 12, top: 6, bottom: 6 })
              .onClick((): void => {
                this.flipChange(index);
              })
          }, (label: string): string => label)
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)
      }

      ListItem() {
        Row({ space: 12 }) {
          Text('双页')
            .fontSize(14)
            .fontColor(themeUtils.textColor)
            .width(36)
          ForEach(FQ_READER_COLUMN_LABELS, (label: string, index: number) => {
            Text(label)
              .fontSize(12)
              .fontColor(this.columnMode === index ? '#FFFFFF' : themeUtils.textColor)
              .backgroundColor(this.columnMode === index ? appState.accentColor : 'transparent')
              .borderRadius(13)
              .padding({ left: 12, right: 12, top: 6, bottom: 6 })
              .onClick((): void => {
                this.columnModeChange(index);
              })
          }, (label: string): string => label)
          Text(this.columnModeHint())
            .fontSize(11)
            .fontColor(themeUtils.terTextColor)
            .layoutWeight(1)
            .maxLines(1)
            .textAlign(TextAlign.End)
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)
      }

      ListItem() {
        Row({ space: 12 }) {
          Text('音量键翻页')
            .fontSize(14)
            .fontColor(themeUtils.textColor)
          Text(this.volumeKeyPaging ? '音量上/下键代替翻页' : '音量键保持调节系统音量')
            .fontSize(12)
            .fontColor(themeUtils.terTextColor)
            .layoutWeight(1)
          Toggle({ type: ToggleType.Switch, isOn: this.volumeKeyPaging })
            .selectedColor(appState.accentColor)
            .switchPointColor(Color.White)
            .onChange((isOn: boolean): void => {
              this.volumeKeyPagingChange(isOn);
            })
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)
      }

      ListItem() {
        Row({ space: 12 }) {
          Text('自动翻页')
            .fontSize(14)
            .fontColor(themeUtils.textColor)
          Text(this.autoPageTurn ? `每 ${this.autoPageTurnSeconds} 秒自动翻一页` : '关闭自动翻页')
            .fontSize(12)
            .fontColor(themeUtils.terTextColor)
            .layoutWeight(1)
          Row({ space: 2 }) {
            Text(this.autoPageTurnChipLabel())
              .fontSize(12)
              .fontColor(this.autoPageTurn ? '#FFFFFF' : themeUtils.textColor)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
            SymbolGlyph($r('sys.symbol.chevron_down'))
              .fontSize(12)
              .fontColor([this.autoPageTurn ? '#FFFFFF' : themeUtils.textColor])
          }
          .backgroundColor(this.autoPageTurn ? appState.accentColor : $r('app.color.reader_chip_bg'))
          .borderRadius(13)
          .padding({ left: 12, right: 10, top: 6, bottom: 6 })
          .constraintSize({ maxWidth: 150 })
          .onClick((): void => {
            this.openAutoPageTurnDialog();
          })
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)
      }

      ListItem() {
        Row({ space: 12 }) {
          Text('屏幕区域点击翻页')
            .fontSize(14)
            .fontColor(themeUtils.textColor)
          Text(this.tapPagingDesc())
            .fontSize(this.tapPagingMode === 2 ? 10 : 12)
            .fontColor(themeUtils.terTextColor)
            .layoutWeight(1)
            .maxLines(2)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
          Row({ space: 2 }) {
            Text(FQ_TAP_PAGING_LABELS[this.tapPagingMode])
              .fontSize(12)
              .fontColor('#FFFFFF')
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
            SymbolGlyph($r('sys.symbol.chevron_down'))
              .fontSize(12)
              .fontColor(['#FFFFFF'])
          }
          .backgroundColor(appState.accentColor)
          .borderRadius(13)
          .padding({ left: 12, right: 10, top: 6, bottom: 6 })
          .constraintSize({ maxWidth: 150 })
          .id(FQ_TAP_PAGING_ANCHOR_ID)
          .onClick((): void => {
            this.openTapPagingMenu();
          })
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)
      }

      ListItem() {
        Row({ space: 12 }) {
          Text('段评')
            .fontSize(14)
            .fontColor(themeUtils.textColor)
            .width(36)
          Text(this.showParagraphComment ? '显示段评气泡与评论数' : '不显示段评气泡与评论数')
            .fontSize(12)
            .fontColor(themeUtils.terTextColor)
            .layoutWeight(1)
          Row({ space: 2 }) {
            Text(this.paragraphCommentChipLabel())
              .fontSize(12)
              .fontColor(this.showParagraphComment ? '#FFFFFF' : themeUtils.textColor)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
            SymbolGlyph($r('sys.symbol.chevron_down'))
              .fontSize(12)
              .fontColor([this.showParagraphComment ? '#FFFFFF' : themeUtils.textColor])
          }
          .backgroundColor(this.showParagraphComment ? appState.accentColor : $r('app.color.reader_chip_bg'))
          .borderRadius(13)
          .padding({ left: 12, right: 10, top: 6, bottom: 6 })
          .constraintSize({ maxWidth: 150 })
          .onClick((): void => {
            this.openParagraphCommentDialog();
          })
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)
      }

      ListItem() {
        Row({ space: 12 }) {
          Text('高亮对话形式')
            .fontSize(14)
            .fontColor(themeUtils.textColor)
          Text('对话引号内文本，可多选')
            .fontSize(12)
            .fontColor(themeUtils.terTextColor)
            .layoutWeight(1)
          Row({ space: 2 }) {
            Text(this.dialogueFormsLabel())
              .fontSize(12)
              .fontColor(this.dialogueFormsOn() ? '#FFFFFF' : themeUtils.textColor)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
            SymbolGlyph($r('sys.symbol.chevron_down'))
              .fontSize(12)
              .fontColor([this.dialogueFormsOn() ? '#FFFFFF' : themeUtils.textColor])
          }
          .backgroundColor(this.dialogueFormsOn() ? appState.accentColor : $r('app.color.reader_chip_bg'))
          .borderRadius(13)
          .padding({ left: 12, right: 10, top: 6, bottom: 6 })
          .constraintSize({ maxWidth: 150 })
          .id(FQ_DIALOGUE_FORMS_ANCHOR_ID)
          .onClick((): void => {
            this.openDialogueFormsMenu();
          })
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)
      }

      if (this.colorRowVisible) {
        ListItem() {
          Row({ space: 12 }) {
            Text('高亮对话颜色')
              .fontSize(14)
              .fontColor(themeUtils.textColor)
          Column({ space: 3 }) {
            Column() {
              SymbolGlyph($r('sys.symbol.plus'))
                .fontSize(14)
                .fontColor([themeUtils.terTextColor])
            }
            .width(24)
            .height(24)
            .borderRadius(12)
            .backgroundColor($r('app.color.reader_chip_bg'))
            .border({
              width: 1,
              color: themeUtils.terTextColor,
              style: BorderStyle.Dashed,
            })
            .justifyContent(FlexAlign.Center)
            Text('添加')
              .fontSize(9)
              .fontColor(themeUtils.textColor)
              .opacity(0.6)
          }
          .alignItems(HorizontalAlign.Center)
          .onClick((): void => {
            this.openDialogueColorPicker();
          })
          List({ space: 8 }) {
            ForEach(this.dialoguePresetColors(), (color: string, index: number) => {
              ListItem() {
                Column({ space: 3 }) {
                  Column()
                    .width(24)
                    .height(24)
                    .borderRadius(12)
                    .backgroundColor(color)
                    .border({
                      width: this.dialogueHighlightColor === color ? 2 : 1,
                      color: this.dialogueHighlightColor === color ? appState.accentColor : themeUtils.terTextColor,
                    })
                  Text(FQ_DIALOGUE_COLOR_LABELS[index])
                    .fontSize(9)
                    .fontColor(themeUtils.textColor)
                    .opacity(this.dialogueHighlightColor === color ? 1 : 0.6)
                }
                .alignItems(HorizontalAlign.Center)
                .onClick((): void => {
                  this.dialogueHighlightColorChange(color);
                })
              }
            }, (color: string): string => color)
            ForEach(this.customColors, (item: FqCustomColor) => {
              ListItem() {
                Column({ space: 3 }) {
                  Column()
                    .width(24)
                    .height(24)
                    .borderRadius(12)
                    .backgroundColor(item.color)
                    .border({
                      width: this.dialogueHighlightColor === item.color ? 2 : 1,
                      color: this.dialogueHighlightColor === item.color ? appState.accentColor : themeUtils.terTextColor,
                    })
                  Text(item.name.length > 0 ? item.name : '自定义')
                    .fontSize(9)
                    .fontColor(themeUtils.textColor)
                    .opacity(this.dialogueHighlightColor === item.color ? 1 : 0.6)
                    .maxLines(1)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })
                }
                .alignItems(HorizontalAlign.Center)
                .id(this.customColorAnchorId(item.color))
                .onClick((): void => {
                  this.dialogueHighlightColorChange(item.color);
                })
                .gesture(LongPressGesture()
                  .onAction((): void => {
                    this.openCustomColorMenu(item);
                  }))
              }
            }, (item: FqCustomColor): string => `cd_${item.color}_${item.name}`)
          }
          .listDirection(Axis.Horizontal)
          .layoutWeight(1)
          .height(44)
          .scrollBar(BarState.Off)
          .edgeEffect(EdgeEffect.Spring)
          .alignListItem(ListItemAlign.Center)
          }
          .width('100%')
          .alignItems(VerticalAlign.Center)
          .transition(TransitionEffect.OPACITY.animation({ duration: 200, curve: Curve.EaseInOut })
            .combine(TransitionEffect.translate({ y: 10 })))
        }
      }
    }
    .width('100%')
    .constraintSize({ maxHeight: this.contentMaxHeightVp() })
    .scrollBar(BarState.Off)
    .edgeEffect(EdgeEffect.Spring)
  }

  /** 弹窗内容最大高度（vp，约屏高 58%）：超出部分内部滚动，避免内容增高后撑出屏幕。 */
  private contentMaxHeightVp(): number {
    const win: number = appState.windowHeightVp;
    const fallback: number = Number.isFinite(win) && win > 0
      ? win : this.getUIContext().px2vp(appState.screenHeight);
    const base: number = Number.isFinite(fallback) && fallback > 0 ? fallback : 800;
    return Math.round(base * 0.58);
  }

  /** 主题行选项键（ForEach 稳定键：自定义主题键含名称/双模式图路径与背景色，改名/换图/换色即重建该项）。 */
  private optionKeyOf(option: FqThemeOption): string {
    if (option.kind === 'custom' && option.custom !== null) {
      return `c_${option.custom.id}_${option.custom.name}_${option.custom.lightBgPath}_${option.custom.darkBgPath}_${option.custom.lightBgColor}_${option.custom.darkBgColor}`;
    }
    return `p_${option.presetIndex}`;
  }

  /** 段评行胶囊文案：开启显示「颜色 · 样式」，关闭显示「关闭」。 */
  private paragraphCommentChipLabel(): string {
    if (!this.showParagraphComment) {
      return '关闭';
    }
    const styleIndex: number = this.paragraphCommentStyle >= 0
      && this.paragraphCommentStyle < FQ_PARAGRAPH_COMMENT_STYLE_LABELS.length
      ? this.paragraphCommentStyle : 0;
    let colorText: string = '自定义';
    if (this.paragraphCommentColor.length === 0) {
      colorText = '跟随字色';
    } else {
      for (let i: number = 0; i < FQ_PARAGRAPH_COMMENT_COLORS.length; i++) {
        if (FQ_PARAGRAPH_COMMENT_COLORS[i].toUpperCase() === this.paragraphCommentColor.toUpperCase()) {
          colorText = FQ_PARAGRAPH_COMMENT_COLOR_LABELS[i];
          break;
        }
      }
    }
    return `${colorText} · ${FQ_PARAGRAPH_COMMENT_STYLE_LABELS[styleIndex]}`;
  }

  /** 自动翻页行胶囊文案：开启显示「N秒/页」，关闭显示「关闭」。 */
  private autoPageTurnChipLabel(): string {
    return this.autoPageTurn ? `${this.autoPageTurnSeconds}秒/页` : '关闭';
  }

  /** 打开「自动翻页设置」二级弹窗（开关 + 翻页速度滑块）。 */
  private openAutoPageTurnDialog(): void {
    DialogManager.OpenDialog('自动翻页设置');
  }

  /** 打开「段评设置」二级弹窗（是否开启 + 选择段评颜色与样式）。 */
  private openParagraphCommentDialog(): void {
    DialogManager.OpenDialog('段评设置');
  }

  /** 高亮形式是否有任一开启（全关 = 关闭高亮，颜色行随之隐藏）。 */
  private dialogueFormsOn(): boolean {
    return this.dialogueBgOn || this.dialogueUnderlineOn || this.dialogueFontColorOn;
  }

  /** 「高亮对话形式」行当前值文案：已开形式名以「 + 」拼接，全关显示「关闭」。 */
  private dialogueFormsLabel(): string {
    if (!this.dialogueFormsOn()) {
      return '关闭';
    }
    const parts: string[] = [];
    if (this.dialogueBgOn) {
      parts.push('底色');
    }
    if (this.dialogueUnderlineOn) {
      parts.push('下划线');
    }
    if (this.dialogueFontColorOn) {
      parts.push('字色');
    }
    return parts.join(' + ');
  }

  /** 打开「高亮对话形式」多级菜单：关闭 / 底色 / 下划线（子菜单首项「关闭」+ 五种线型）/ 字色；
   *  选中项带尾勾，选线型即开启或切换下划线，子菜单「关闭」项关闭下划线。 */
  private openDialogueFormsMenu(): void {
    const items: FqMenuItem[] = [];
    const offItem: FqMenuItem = new FqMenuItem();
    offItem.label = '关闭';
    if (!this.dialogueFormsOn()) {
      offItem.endIcon = $r('sys.symbol.checkmark');
    }
    offItem.onAction = (): void => {
      this.dialogueFormsChange(false, false, false);
    };
    items.push(offItem);
    const bgItem: FqMenuItem = new FqMenuItem();
    bgItem.label = '底色';
    if (this.dialogueBgOn) {
      bgItem.endIcon = $r('sys.symbol.checkmark');
    }
    bgItem.onAction = (): void => {
      this.dialogueFormsChange(!this.dialogueBgOn, this.dialogueUnderlineOn, this.dialogueFontColorOn);
    };
    items.push(bgItem);
    const ulItem: FqMenuItem = new FqMenuItem();
    ulItem.label = '下划线';
    if (this.dialogueUnderlineOn) {
      ulItem.endIcon = $r('sys.symbol.checkmark');
    }
    const ulOffItem: FqMenuItem = new FqMenuItem();
    ulOffItem.label = '关闭';
    if (!this.dialogueUnderlineOn) {
      ulOffItem.endIcon = $r('sys.symbol.checkmark');
    }
    ulOffItem.onAction = (): void => {
      this.dialogueFormsChange(this.dialogueBgOn, false, this.dialogueFontColorOn);
    };
    ulItem.subItems.push(ulOffItem);
    for (let index: number = 0; index < FQ_DIALOGUE_DECORATION_STYLE_LABELS.length; index++) {
      const styleItem: FqMenuItem = new FqMenuItem();
      styleItem.label = FQ_DIALOGUE_DECORATION_STYLE_LABELS[index];
      if (this.dialogueUnderlineOn && this.dialogueUnderlineStyle === index) {
        styleItem.endIcon = $r('sys.symbol.checkmark');
      }
      const picked: number = index;
      styleItem.onAction = (): void => {
        this.dialogueUnderlineStyleChange(picked);
        this.dialogueFormsChange(this.dialogueBgOn, true, this.dialogueFontColorOn);
      };
      ulItem.subItems.push(styleItem);
    }
    items.push(ulItem);
    const fcItem: FqMenuItem = new FqMenuItem();
    fcItem.label = '字色';
    if (this.dialogueFontColorOn) {
      fcItem.endIcon = $r('sys.symbol.checkmark');
    }
    fcItem.onAction = (): void => {
      this.dialogueFormsChange(this.dialogueBgOn, this.dialogueUnderlineOn, !this.dialogueFontColorOn);
    };
    items.push(fcItem);
    FqMenu.open(this.getUIContext(), FQ_DIALOGUE_FORMS_ANCHOR_ID, items);
  }

  /** 「屏幕区域点击翻页功能」行说明文案（按当前模式）。 */
  private tapPagingDesc(): string {
    if (this.tapPagingMode === 1) {
      return '点击左侧下一页，右侧上一页';
    }
    if (this.tapPagingMode === 2) {
      return '随握持手方向翻页，需软件设置智感握姿开启';
    }
    if (this.tapPagingMode === 3) {
      return '点击左侧或右侧均为下一页';
    }
    return '点击右侧下一页，左侧上一页';
  }

  /** 打开「屏幕区域点击翻页」菜单：右翻页（默认）/ 左翻页 / 智感握姿（设置开启智感握姿时可选，
   *  未开启时置灰、点击气泡提示需先去设置开启）；选中项带尾勾。 */
  private openTapPagingMenu(): void {
    const items: FqMenuItem[] = [];
    for (let mode: number = 0; mode < FQ_TAP_PAGING_LABELS.length; mode++) {
      const item: FqMenuItem = new FqMenuItem();
      item.label = FQ_TAP_PAGING_LABELS[mode];
      if (mode === 2) {
        item.enabled = appState.smartReachEnabled;
        item.disabledHint = '需在软件设置页开启智感握姿开关';
      }
      if (this.tapPagingMode === mode) {
        item.endIcon = $r('sys.symbol.checkmark');
      }
      const picked: number = mode;
      item.onAction = (): void => {
        this.tapPagingModeChange(picked);
      };
      items.push(item);
    }
    FqMenu.open(this.getUIContext(), FQ_TAP_PAGING_ANCHOR_ID, items);
  }

  /** 对话高亮预设色板（实色单板；底色形式渲染时派生半透明）。 */
  private dialoguePresetColors(): string[] {
    return FQ_DIALOGUE_COLORS;
  }

  /** 自定义色板条目菜单锚点 id（按颜色区分）。 */
  private customColorAnchorId(color: string): string {
    return `rs_custom_color_${color}`;
  }

  /** 对话高亮自定义选色：取色器初始值为当前色（无当前色给预设首色），名称模式开启，确认入板并选中。 */
  private openDialogueColorPicker(): void {
    DialogManager.ShowCustomColorPicker(
      this.dialogueHighlightColor.length > 0 ? this.dialogueHighlightColor : this.dialoguePresetColors()[0],
      (result: FqCustomColorResult): void => {
        this.addPickedDialogueColor(result.hex, result.name);
      }, true);
  }

  /** 取色确认：与预设同色不进色板；新色入板置顶（持久保留）并选中。 */
  private addPickedDialogueColor(hex: string, name: string): void {
    if (FQ_DIALOGUE_COLORS.indexOf(hex) < 0) {
      FqReaderStore.addCustomDialogueColor(hex, name);
      this.customColors = FqReaderStore.getCustomDialogueColors();
    }
    this.dialogueHighlightColorChange(hex);
  }

  /** 长按自定义对话色卡：FqMenu 菜单（编辑 / 删除）。 */
  private openCustomColorMenu(item: FqCustomColor): void {
    const items: FqMenuItem[] = [];
    const editItem: FqMenuItem = new FqMenuItem();
    editItem.label = '编辑';
    editItem.onAction = (): void => {
      this.editDialogueColor(item);
    };
    items.push(editItem);
    const deleteItem: FqMenuItem = new FqMenuItem();
    deleteItem.label = '删除';
    deleteItem.icon = $r('sys.symbol.trash');
    deleteItem.onAction = (): void => {
      this.confirmRemoveDialogueColor(item.color);
    };
    items.push(deleteItem);
    FqMenu.open(this.getUIContext(), this.customColorAnchorId(item.color), items);
  }

  /** 编辑自定义对话色：以当前色与名称重开取色器，确认原地更新（hex 变更即替换键）。 */
  private editDialogueColor(item: FqCustomColor): void {
    DialogManager.ShowCustomColorPicker(item.color,
      (result: FqCustomColorResult): void => {
        const updated: boolean = FqReaderStore.updateCustomDialogueColor(item.color, result.hex, result.name);
        this.customColors = FqReaderStore.getCustomDialogueColors();
        if (updated && this.dialogueHighlightColor === item.color && result.hex !== item.color) {
          this.dialogueHighlightColorChange(result.hex);
        }
      }, true, item.name);
  }

  /** 长按自定义对话色卡菜单「删除」：确认后从色板移除（不自动消失）；移除的是当前色则清空高亮色。 */
  private confirmRemoveDialogueColor(color: string): void {
    DialogManager.ShowConfirm('移除自定义颜色', '从色卡中移除该颜色', '移除', (): void => {
      FqReaderStore.removeCustomDialogueColor(color);
      this.customColors = FqReaderStore.getCustomDialogueColors();
      if (this.dialogueHighlightColor === color) {
        this.dialogueHighlightColorChange('');
      }
    });
  }

  /** 主题列表滚到当前选中项（-1..3 预设档按档位定位；4 按选中 id 定位自定义主题；未命中不动）。 */
  private scrollToThemeSelection(): void {
    let index: number = this.themeIndex + 1;
    if (this.themeIndex === 4) {
      let pos: number = -1;
      for (let i: number = 0; i < this.customThemes.length; i++) {
        if (this.customThemes[i].id === this.customThemeId) {
          pos = i;
          break;
        }
      }
      if (pos < 0) {
        return;
      }
      index = 5 + pos;
    }
    this.themeScroller.scrollToIndex(index, false, ScrollAlign.AUTO);
  }

  /** 字体列表滚到当前选中项（档 1/2 旧预设 chip 置顶；档 3 按选中 id 定位导入
   *  字体；跟随系统/系统字体由 Select 呈现，列表无需滚动；未命中不动）。 */
  private scrollToFontSelection(): void {
    let index: number = -1;
    if (this.fontIndex === 1 || this.fontIndex === 2) {
      index = 0;
    } else if (this.fontIndex === 3) {
      for (let i: number = 0; i < this.customFonts.length; i++) {
        if (this.customFonts[i].id === this.customFontId) {
          index = i;
          break;
        }
      }
    }
    if (index < 0) {
      return;
    }
    this.fontScroller.scrollToIndex(index, false, ScrollAlign.AUTO);
  }

  /** 系统字体 Select 选项：首项「跟随系统」+ 字体服务枚举的字体列表。 */
  private systemFontSelectOptions(): SelectOption[] {
    const options: SelectOption[] = [{ value: '跟随系统' }];
    for (const entry of this.systemFontEntries) {
      options.push({ value: entry.family });
    }
    return options;
  }

  /** 系统字体 Select 当前选中下标（0 跟随系统；档 4 按族名定位，未命中回 0）。 */
  private systemFontSelectIndex(): number {
    if (this.fontIndex === 4) {
      for (let i: number = 0; i < this.systemFontEntries.length; i++) {
        if (this.systemFontEntries[i].family === this.systemFontFamily) {
          return i + 1;
        }
      }
    }
    return 0;
  }

  /** 系统字体 Select 显示文案（跟随系统/系统字体族名/旧预设档/「自定义字体」）。 */
  private systemFontSelectValue(): string {
    if (this.fontIndex === 4 && this.systemFontFamily.length > 0) {
      return this.systemFontFamily;
    }
    if (this.fontIndex === 1 || this.fontIndex === 2) {
      const option: FqFontOption | undefined = FQ_FONT_OPTIONS[this.fontIndex];
      return option !== undefined ? option.label : '跟随系统';
    }
    if (this.fontIndex === 3) {
      return '自定义字体';
    }
    return '跟随系统';
  }

  /** 自定义主题缩略图：按当前应生效模式（应用强制深/浅或系统深浅）取背景图。 */
  private thumbPathOf(theme: FqCustomReaderTheme): string {
    const mode: number = FqAppSettingsStore.getThemeMode();
    const baseDark: boolean = mode === FQ_THEME_DARK ? true
      : (mode === FQ_THEME_LIGHT ? false : appState.isDark);
    return fqCustomThemeUseDark(theme, baseDark) ? theme.darkBgPath : theme.lightBgPath;
  }

  /** 自定义主题纯色缩略图：按当前应生效模式取背景色（无图也无色时透明）。 */
  private thumbBgColorOf(theme: FqCustomReaderTheme): string {
    const mode: number = FqAppSettingsStore.getThemeMode();
    const baseDark: boolean = mode === FQ_THEME_DARK ? true
      : (mode === FQ_THEME_LIGHT ? false : appState.isDark);
    const color: string = fqCustomThemeUseDark(theme, baseDark)
      ? theme.darkBgColor : theme.lightBgColor;
    return color.length > 0 ? color : 'transparent';
  }

  /** 主题行选项卡片：34 色位 + 名称标签（自定义主题显示背景图缩略图，长按编辑）。 */
  @Builder
  private ThemeOptionView(option: FqThemeOption) {
    if (option.kind === 'preset') {
      Column({ space: 4 }) {
        if (option.presetIndex === -1) {
          Column() {
            SymbolGlyph($r('sys.symbol.sun_max'))
              .fontSize(18)
              .fontColor([this.followThemeFont])
          }
          .width(34)
          .height(34)
          .borderRadius(17)
          .backgroundColor(this.followThemeBg)
          .border({
            width: this.themeIndex === -1 ? 2 : 1,
            color: this.themeIndex === -1 ? appState.accentColor : themeUtils.terTextColor,
          })
          .justifyContent(FlexAlign.Center)
        } else {
          Column()
            .width(34)
            .height(34)
            .borderRadius(17)
            .backgroundColor(FQ_READER_THEMES[option.presetIndex].background)
            .border({
              width: this.themeIndex === option.presetIndex ? 2 : 1,
              color: this.themeIndex === option.presetIndex ? appState.accentColor : themeUtils.terTextColor,
            })
        }
        Text(option.presetIndex === -1 ? '跟随' : FQ_READER_THEMES[option.presetIndex].label)
          .fontSize(10)
          .fontColor(themeUtils.textColor)
          .opacity(this.themeIndex === option.presetIndex ? 1 : 0.6)
      }
      .alignItems(HorizontalAlign.Center)
      .onClick((): void => {
        this.themeChange(option.presetIndex);
      })
    } else if (option.kind === 'custom' && option.custom !== null) {
      Column({ space: 4 }) {
        Stack() {
          if (this.thumbPathOf(option.custom).length > 0) {
            Image(`file://${this.thumbPathOf(option.custom)}`)
              .objectFit(ImageFit.Cover)
              .width(34)
              .height(34)
              .draggable(false)
          } else {
            Column()
              .width(34)
              .height(34)
              .backgroundColor(this.thumbBgColorOf(option.custom))
          }
          if (this.themeIndex === 4 && this.customThemeId === option.custom.id) {
            SymbolGlyph($r('sys.symbol.checkmark'))
              .fontSize(14)
              .fontColor([appState.accentColor])
          }
        }
        .width(34)
        .height(34)
        .borderRadius(17)
        .clip(true)
        .border({
          width: this.themeIndex === 4 && this.customThemeId === option.custom.id ? 2 : 1,
          color: this.themeIndex === 4 && this.customThemeId === option.custom.id
            ? appState.accentColor : themeUtils.terTextColor,
        })
        Text(option.custom.name)
          .fontSize(10)
          .fontColor(themeUtils.textColor)
          .opacity(this.themeIndex === 4 && this.customThemeId === option.custom.id ? 1 : 0.6)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .constraintSize({ maxWidth: 44 })
      }
      .alignItems(HorizontalAlign.Center)
      .onClick((): void => {
        this.selectCustomThemeChange(option.custom !== null ? option.custom.id : '');
      })
      .gesture(LongPressGesture()
        .onAction((): void => {
          this.editCustomThemeChange(option.custom !== null ? option.custom.id : '');
        }))
    }
  }

  /** 「添加」固定卡片：置于主题滚动列表前端，滑动主题时不随滚动划走。 */
  @Builder
  private AddThemeCard() {
    Column({ space: 4 }) {
      Column() {
        SymbolGlyph($r('sys.symbol.plus'))
          .fontSize(18)
          .fontColor([themeUtils.terTextColor])
      }
      .width(34)
      .height(34)
      .borderRadius(17)
      .backgroundColor($r('app.color.reader_chip_bg'))
      .border({
        width: 1,
        color: themeUtils.terTextColor,
        style: BorderStyle.Dashed,
      })
      .justifyContent(FlexAlign.Center)
      Text('添加')
        .fontSize(10)
        .fontColor(themeUtils.textColor)
        .opacity(0.6)
    }
    .alignItems(HorizontalAlign.Center)
    .margin({ right: 4 })
    .onClick((): void => {
      this.addCustomThemeChange();
    })
  }

  /** 字体行「添加」卡片：与主题行「添加」同款虚线圆（无下方标签），固定在滚动列表前端不随滚动划走。 */
  @Builder
  private AddFontCard() {
    Column() {
      SymbolGlyph($r('sys.symbol.plus'))
        .fontSize(18)
        .fontColor([themeUtils.terTextColor])
    }
    .width(34)
    .height(34)
    .borderRadius(100)
    .backgroundColor($r('app.color.reader_chip_bg'))
    .border({
      width: 1,
      color: themeUtils.terTextColor,
      style: BorderStyle.Dashed,
    })
    .justifyContent(FlexAlign.Center)
    .margin({ right: 4 })
    .onClick((): void => {
      this.addCustomFontChange();
    })
  }

  /** 旧预设档 chip（书宋/黑体）：仅当前选中档 1/2 时展示（预设档已并入系统字体
   *  Select，保留选中态展示避免老设置无选中入口）。 */
  @Builder
  private LegacyFontChip() {
    Text(this.systemFontSelectValue())
      .fontSize(12)
      .fontColor('#FFFFFF')
      .backgroundColor(appState.accentColor)
      .borderRadius(13)
      .padding({ left: 12, right: 12, top: 6, bottom: 6 })
      .maxLines(1)
      .textOverflow({ overflow: TextOverflow.Ellipsis })
      .constraintSize({ maxWidth: 120 })
  }

  /** 自定义字体 chip：选中高亮（fontIndex=3 且 id 命中），长按删除。 */
  @Builder
  private CustomFontChip(font: FqCustomReaderFont) {
    Text(font.name)
      .fontSize(12)
      .fontColor(this.fontIndex === 3 && this.customFontId === font.id
        ? '#FFFFFF' : themeUtils.textColor)
      .backgroundColor(this.fontIndex === 3 && this.customFontId === font.id
        ? appState.accentColor : 'transparent')
      .borderRadius(13)
      .padding({ left: 12, right: 12, top: 6, bottom: 6 })
      .maxLines(1)
      .textOverflow({ overflow: TextOverflow.Ellipsis })
      .constraintSize({ maxWidth: 120 })
      .onClick((): void => {
        this.selectCustomFontChange(font.id);
      })
      .gesture(LongPressGesture()
        .onAction((): void => {
          this.removeCustomFontChange(font.id);
        }))
  }
}
