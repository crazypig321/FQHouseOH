/**
 * 「自定义主题编辑」弹窗内容（经 DialogManager.ShowReaderThemeEditor 打开，
 * 独立宿主弹窗叠加于「阅读设置」之上）：
 * 内容 List 纵向排布（超屏可滚动）+
 * 模式滑块下实时预览卡片（当前模式背景图/背景色/字色/字号/行距/字体/对话高亮即时生效，
 * 回退口径与阅读页一致：0/空 = 回退全局设置与模式默认色；对话高亮未覆盖时按全局设置渲染；
 * 深浅分别设置时预览随滑块切换模式）+
 * 「深浅模式分别设置」开关（开 = 浅色/深色模式滑块切换、参数按模式独立；
 * 关 = 隐藏模式滑块、参数同时写入两种模式；打开弹窗时按浅深参数是否一致自动初始化，
 * 运行中关闭时另一模式整套归一为当前模式值）+
 * 图片位点击选图（即选即拷沙箱，取消自动清理）+
 * 名称（实时写回主题行标签）/ 背景色（透明重置 + 取色器自定义，图片背景优先）/
 * 字色（「添加」固定卡片第一位不随滚动 +
 *  横向滚动色列表：默认 + 预设色 + 自定义字色板（取色器新增色入板持久化、新色在前））/
 * 字号 / 行距 均按当前模式独立；
 * 字体行同步阅读设置字体组件并保留「跟随」（-1 = 跟随全局）：「添加」导入卡片 +
 *  系统字体 Select（跟随系统 + 字体服务枚举列表）+ 导入字体横滚 List（长按删除）；
 * 高亮对话形式/颜色（默认跟随全局阅读设置，自定义后按模式独立：多级菜单选形式、
 *  色卡选色，自定义色板与阅读设置共用），颜色行显隐切换包动画；
 * 编辑值经 @Local 驱动刷新、onChange 同步回 DialogManager（保存按钮经其统一读取）；
 * 本页 UI 一律内联写法，禁用 @Builder 传参（按值传参不刷新，选中态会冻结在初始值）；
 * 「删除该主题」仅编辑模式显示，先关编辑弹窗再回调（回调内可再开通用确认弹窗）。
 */
import { promptAction } from '@kit.ArkUI';
import { common } from '@kit.AbilityKit';
import { fileIo, fileUri, picker } from '@kit.CoreFileKit';
import { photoAccessHelper } from '@kit.MediaLibraryKit';
import { DialogManager, FqCustomColorResult } from '../../utils/DialogUtils';
import { fqNormalizeThemeFontColor, fqNormalizeDialogueColor, FqCustomColor, FqReaderStore, FqCustomReaderFont,
  FqThemeDialogueConfig, FqReaderSettings, fqSemiDialogueColor, FQ_DIALOGUE_DECORATION_STYLES,
  FQ_DIALOGUE_DECORATION_STYLE_LABELS, FQ_DIALOGUE_COLORS,
  FQ_DIALOGUE_COLOR_LABELS } from '../../core/FqReaderStore';
import { FQ_FONT_OPTIONS, FqFontOption } from '../../core/FqOnlineParser';
import { FqSystemFontEntry, fqSystemFontListAsync, fqSystemFontPathOfAsync } from '../../core/FqSystemFonts';
import { fqEnsureDownloadSubdir } from '../../core/FqCacheExport';
import { appState } from '../../entryability/AppState';
import { themeUtils } from '../../utils/ThemeUtils';
import { rowImmersiveModifier, selectImmersiveModifier } from '../../utils/ModifierUtils';
import { FqMenu, FqMenuItem } from '../CommonMenu';
import { SettingChip } from '../CommonCom';
import { ReaderThemePreview } from './ReaderThemePreview';

/** 编辑弹窗预设字色（配合自定义背景：深色 4 档 + 浅色 1 档）。 */
const FQ_EDITOR_FONT_COLORS: string[] = ['#1F2329', '#5B4636', '#33506B', '#3D5A4C', '#E8E6E1'];
const FQ_EDITOR_FONT_COLOR_LABELS: string[] = ['墨黑', '深棕', '黛蓝', '墨绿', '米白'];
const FQ_EDITOR_TITLE_WIDTH: Length = 36
/** 全屏预览一镜到底共享元素 id（卡片与全屏层绑定同一 id）。 */
const FQ_PREVIEW_GEOMETRY_ID: string = 'fq_theme_preview_fullscreen';
/** 「高亮对话形式」菜单锚点 id（FqMenu 在该 chip 下方打开）。 */
const FQ_EDITOR_DIALOGUE_FORMS_ANCHOR_ID: string = 'fq_editor_dialogue_forms_anchor';
/** 预览字体就绪探针（同阅读页 FONT_READY_PROBE：弯引号/省略/半角/全角混排，
 *  注册字体与系统默认的测量宽度差异明显；宽度恰一致时超时亦无害）。 */
const FQ_EDITOR_FONT_READY_PROBE: string = '“”‘’…—0W8i汉啊吧嗯的';

/** 文档选择器 URI → 文件名（取最后一段并解码；异常回退原文）。 */
function fqEditorFileNameFromUri(uri: string): string {
  const raw: string = uri.substring(uri.lastIndexOf('/') + 1);
  try {
    return decodeURIComponent(raw);
  } catch (error) {
    return raw;
  }
}

/** 文件是否存在（访问失败视为不存在）。 */
function fqEditorFileExists(path: string): boolean {
  try {
    return fileIo.accessSync(path);
  } catch (error) {
    return false;
  }
}

/** 静默删除文件（不存在/删除失败不抛错）。 */
function fqEditorDeleteFileQuietly(path: string): void {
  try {
    fileIo.unlinkSync(path);
  } catch (error) {
    // 文件可能已被清理
  }
}

/** 静默取文件大小（不存在/异常返回 -1）。 */
function fqEditorFileSizeQuietly(path: string): number {
  try {
    return fileIo.statSync(path).size;
  } catch (error) {
    return -1;
  }
}

/** 沙箱字体副本完整性：存在且大小与任一候选源一致（同阅读页 fontCopyValid）。 */
function fqEditorFontCopyValid(target: string, candidates: string[]): boolean {
  if (!fqEditorFileExists(target)) {
    return false;
  }
  const targetSize: number = fqEditorFileSizeQuietly(target);
  if (targetSize <= 0) {
    return false;
  }
  for (const src of candidates) {
    if (fqEditorFileSizeQuietly(src) === targetSize) {
      return true;
    }
  }
  return false;
}

@ComponentV2
export struct ReaderThemeEditorContent {
  /** 当前编辑模式：0 浅色 / 1 深色。 */
  @Local editorMode: number = 0;
  /** 深浅模式分别设置：关 = 隐藏模式滑块、编辑参数同时写入两种模式；
   *  开 = 显示模式滑块、按模式独立编辑（打开弹窗时按浅深参数是否一致自动初始化）。 */
  @Local separateMode: boolean = false;
  @Local editorName: string = '';
  @Local editorLightBg: string = '';
  @Local editorLightBgColor: string = '';
  @Local editorLightFontColor: string = '';
  @Local editorLightFontSize: number = 0;
  @Local editorLightFontIndex: number = -1;
  @Local editorLightCustomFontId: string = '';
  /** 浅色模式系统字体族名（fontIndex=4 时生效；空 = 未选择）。 */
  @Local editorLightSystemFontFamily: string = '';
  @Local editorLightLineHeight: number = 0;
  @Local editorDarkBg: string = '';
  @Local editorDarkBgColor: string = '';
  @Local editorDarkFontColor: string = '';
  @Local editorDarkFontSize: number = 0;
  @Local editorDarkFontIndex: number = -1;
  @Local editorDarkCustomFontId: string = '';
  /** 深色模式系统字体族名（fontIndex=4 时生效；空 = 未选择）。 */
  @Local editorDarkSystemFontFamily: string = '';
  @Local editorDarkLineHeight: number = 0;
  /** 编辑中浅色模式对话高亮配置（override=false 跟随全局）。 */
  @Local lightDialogue: FqThemeDialogueConfig = new FqThemeDialogueConfig();
  /** 编辑中浅色/深色眉页、眉脚上下偏移与左右避让（On=false 跟随全局）。 */
  @Local editorLightHeaderOffset: number = 0;
  @Local editorLightHeaderOffsetOn: boolean = false;
  @Local editorLightFooterOffset: number = 0;
  @Local editorLightFooterOffsetOn: boolean = false;
  @Local editorLightSideAvoid: number = 0;
  @Local editorLightSideAvoidOn: boolean = false;
  @Local editorDarkHeaderOffset: number = 0;
  @Local editorDarkHeaderOffsetOn: boolean = false;
  @Local editorDarkFooterOffset: number = 0;
  @Local editorDarkFooterOffsetOn: boolean = false;
  @Local editorDarkSideAvoid: number = 0;
  @Local editorDarkSideAvoidOn: boolean = false;
  /** 全屏整页预览模态挂载态（bindContentCover 驱动）。先瞬时挂载空透明模态（第一帧），
   *  下一帧再动画展开内部预览层——把「模态创建 + 首帧构建」开销与动画首帧拆开。 */
  @Local previewVisible: boolean = false;
  /** 全屏预览动画显示态（模态内预览层显隐，animateTo 驱动 geometryTransition 一镜到底）。 */
  @Local previewShown: boolean = false;
  /** 全屏预览内部内容显隐：转场期间只渲染背景层（共享元素每帧只动纯色/图片矩形），
   *  300ms 转场完成后内容淡入，消除展开/收起时的顿感。 */
  @Local previewInnerReady: boolean = false;
  /** 内容淡入定时器 id（关闭时清除，防止转场中断后误触发）。 */
  private previewRevealTimerId: number = -1;
  /** 两帧打开法：模态挂载后下一帧再起动画的定时器 id。 */
  private previewOpenTimerId: number = -1;
  /** 关闭动画结束后卸载模态的定时器 id。 */
  private previewCloseTimerId: number = -1;
  /** 背景图存在性同步检测缓存（避免 build 路径每次重复 fs stat）。 */
  private bgPathCacheKey: string = '';
  private bgPathCacheVal: string = '';
  /** 编辑中深色模式对话高亮配置（override=false 跟随全局）。 */
  @Local darkDialogue: FqThemeDialogueConfig = new FqThemeDialogueConfig();
  /** 自定义对话高亮色板（与设置弹窗共用一份持久化色板）。 */
  @Local customDialogueColors: FqCustomColor[] = [];
  /** 自定义主题背景色板（跨主题共用持久化色板）。 */
  @Local customBgColors: FqCustomColor[] = [];
  /** 当前模式「高亮对话颜色」行可见（已自定义且形式未全关；切换包动画防卡片瞬缩裁掉转场）。 */
  @Local dialogueColorRowVisible: boolean = false;
  /** 自定义字色板（新色在前；打开时并入当前主题双模式旧自定义色保证可见）。 */
  @Local customColors: FqCustomColor[] = [];
  /** 自定义字体列表（与设置字体列表一致，新建字体即时可见）。 */
  @Local customFonts: FqCustomReaderFont[] = [];
  /** 系统字体列表（字体服务 API 枚举，打开时异步拉取，进程内缓存）。 */
  @Local systemFontEntries: FqSystemFontEntry[] = [];
  /** 预览字体族名（预览字体准备就绪后非空；未准备/失败回退系统字体）。 */
  @Local previewFontFamily: string = '';
  /** 字色列表滚动控制器（打开/切模式/选中变化时滚到选中项）。 */
  private colorScroller: Scroller = new Scroller();
  /** 字体列表滚动控制器（打开/切模式/选中变化时滚到选中项）。 */
  private fontScroller: Scroller = new Scroller();

  /** 选中项/模式变化：字色列表滚到选中项（已在可视区时 AUTO 不动）。 */
  @Monitor('editorMode', 'editorLightFontColor', 'editorDarkFontColor')
  onColorSelectionChanged(): void {
    this.scrollToColorSelection();
  }

  @Monitor('editorMode', 'editorLightFontIndex', 'editorDarkFontIndex',
    'editorLightCustomFontId', 'editorDarkCustomFontId')
  onFontSelectionChanged(): void {
    this.scrollToFontSelection();
  }

  /** 预览字体随模式/字体档位/自定义字体/系统族名变化重新准备（editorMode 必须监控：
   *  浅深字体档不同时切模式不触发字体字段变化）。 */
  @Monitor('editorMode', 'editorLightFontIndex', 'editorDarkFontIndex',
    'editorLightCustomFontId', 'editorDarkCustomFontId', 'editorLightSystemFontFamily',
    'editorDarkSystemFontFamily')
  onPreviewFontTargetChanged(): void {
    void this.preparePreviewFont();
  }

  /** 对话高亮配置/模式变化：颜色行显隐翻转包动画（不包动画卡片瞬缩会裁掉行退出转场）。 */
  @Monitor('editorMode', 'lightDialogue', 'darkDialogue')
  onDialogueConfigChanged(): void {
    const next: boolean = this.curDialogueColorRowOn();
    if (next === this.dialogueColorRowVisible) {
      return;
    }
    this.getUIContext().animateTo({ duration: 200, curve: Curve.EaseInOut }, (): void => {
      this.dialogueColorRowVisible = next;
    });
  }

  aboutToAppear(): void {
    this.editorName = DialogManager.readerThemeName;
    this.editorLightBg = DialogManager.readerThemeLightBg;
    this.editorLightBgColor = DialogManager.readerThemeLightBgColor;
    this.editorLightFontColor = DialogManager.readerThemeLightFontColor;
    this.editorLightFontSize = DialogManager.readerThemeLightFontSize;
    this.editorLightFontIndex = DialogManager.readerThemeLightFontIndex;
    this.editorLightCustomFontId = DialogManager.readerThemeLightCustomFontId;
    this.editorLightSystemFontFamily = DialogManager.readerThemeLightSystemFontFamily;
    this.editorLightLineHeight = DialogManager.readerThemeLightLineHeight;
    this.editorDarkBg = DialogManager.readerThemeDarkBg;
    this.editorDarkBgColor = DialogManager.readerThemeDarkBgColor;
    this.editorDarkFontColor = DialogManager.readerThemeDarkFontColor;
    this.editorDarkFontSize = DialogManager.readerThemeDarkFontSize;
    this.editorDarkFontIndex = DialogManager.readerThemeDarkFontIndex;
    this.editorDarkCustomFontId = DialogManager.readerThemeDarkCustomFontId;
    this.editorDarkSystemFontFamily = DialogManager.readerThemeDarkSystemFontFamily;
    this.editorDarkLineHeight = DialogManager.readerThemeDarkLineHeight;
    this.editorLightHeaderOffset = DialogManager.readerThemeLightHeaderOffset;
    this.editorLightHeaderOffsetOn = DialogManager.readerThemeLightHeaderOffsetOn;
    this.editorLightFooterOffset = DialogManager.readerThemeLightFooterOffset;
    this.editorLightFooterOffsetOn = DialogManager.readerThemeLightFooterOffsetOn;
    this.editorLightSideAvoid = DialogManager.readerThemeLightSideAvoid;
    this.editorLightSideAvoidOn = DialogManager.readerThemeLightSideAvoidOn;
    this.editorDarkHeaderOffset = DialogManager.readerThemeDarkHeaderOffset;
    this.editorDarkHeaderOffsetOn = DialogManager.readerThemeDarkHeaderOffsetOn;
    this.editorDarkFooterOffset = DialogManager.readerThemeDarkFooterOffset;
    this.editorDarkFooterOffsetOn = DialogManager.readerThemeDarkFooterOffsetOn;
    this.editorDarkSideAvoid = DialogManager.readerThemeDarkSideAvoid;
    this.editorDarkSideAvoidOn = DialogManager.readerThemeDarkSideAvoidOn;
    this.lightDialogue = DialogManager.readerThemeLightDialogue.clone();
    this.darkDialogue = DialogManager.readerThemeDarkDialogue.clone();
    this.separateMode = !this.lightDarkEqual();
    this.customDialogueColors = FqReaderStore.getCustomDialogueColors();
    this.customBgColors = FqReaderStore.getCustomBgColors();
    this.dialogueColorRowVisible = this.curDialogueColorRowOn();
    this.customColors = FqReaderStore.getCustomFontColors();
    this.customColors = this.mergeLegacyColor(this.customColors, this.editorLightFontColor);
    this.customColors = this.mergeLegacyColor(this.customColors, this.editorDarkFontColor);
    this.customFonts = FqReaderStore.getSettings().customFonts;
    void this.loadSystemFonts();
    void this.preparePreviewFont();
  }

  /** 拉取系统字体列表（字体服务 API 主链路，失败回退扫描，均无则空列表）。 */
  private async loadSystemFonts(): Promise<void> {
    try {
      this.systemFontEntries = await fqSystemFontListAsync();
    } catch (error) {
      this.systemFontEntries = [];
    }
  }

  build() {
    List({ space: 14 }) {
      ListItem() {
        Row({ space: 12 }) {
          Text('深浅模式分别设置')
            .fontSize(14)
            .fontColor(themeUtils.textColor)
          Text(this.separateMode ? '浅色与深色参数分开保存' : '参数同时用于浅色与深色')
            .fontSize(12)
            .fontColor(themeUtils.terTextColor)
            .layoutWeight(1)
          Toggle({ type: ToggleType.Switch, isOn: this.separateMode })
            .selectedColor(appState.accentColor)
            .switchPointColor(Color.White)
            .onChange((isOn: boolean): void => {
              this.onSeparateModeToggle(isOn);
            })
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)
      }

      if (this.separateMode) {
        ListItem() {
          Row() {
            Stack({ alignContent: Alignment.Start }) {
              Row()
                .width('50%')
                .height(34)
                .borderRadius(8)
                .layoutGravity(this.editorMode === 0 ? LocalizedAlignment.START : LocalizedAlignment.END)// stack组件中子组件对齐位置
                .backgroundColor($r('sys.color.comp_background_list_card'))

              Row() {
                Text('浅色模式')
                  .fontSize(13)
                  .fontWeight(this.editorMode === 0 ? FontWeight.Bold : FontWeight.Normal)
                  .fontColor(this.editorMode === 0 ? appState.accentColor : $r('sys.color.font_tertiary'))
                  .height(26)
                  .layoutWeight(1)
                  .textAlign(TextAlign.Center)
                  .onClick((): void => {
                    this.switchEditorMode(0);
                  })
                Text('深色模式')
                  .fontSize(13)
                  .fontWeight(this.editorMode === 1 ? FontWeight.Bold : FontWeight.Normal)
                  .fontColor(this.editorMode === 1 ? appState.accentColor : $r('sys.color.font_tertiary'))
                  .height(26)
                  .layoutWeight(1)
                  .textAlign(TextAlign.Center)
                  .onClick((): void => {
                    this.switchEditorMode(1);
                  })
              }
              .width('100%')
            }
            .width('100%')
            .borderRadius(10)
            .backgroundColor($r('app.color.reader_chip_bg'))
            .padding(3)
          }
          .width('100%')
          .justifyContent(FlexAlign.Center)
          .transition(TransitionEffect.OPACITY.animation({ duration: 200, curve: Curve.EaseInOut })
            .combine(TransitionEffect.translate({ y: 10 })))
        }
      }

      ListItem() {
        Column() {
          ReaderThemePreview({
            fullScreen: false,
            previewMode: this.editorMode,
            bgColor: this.previewBgColor(),
            bgImage: this.previewBgSource(),
            fontColor: this.previewFontColor(),
            fontSize: this.previewFontSize(),
            lineHeight: this.previewLineHeight(),
            fontFamily: this.previewFontFamily,
            dialogueOn: this.previewDialogueOn(),
            dialogueBgOn: this.previewDialogue().bgOn,
            dialogueUnderlineOn: this.previewDialogue().underlineOn,
            dialogueFontColorOn: this.previewDialogue().fontColorOn,
            dialogueUnderlineStyle: this.previewDialogue().underlineStyle,
            dialogueColor: this.previewDialogue().color,
            headerOffsetVp: this.previewHeaderOffsetVp(),
            footerOffsetVp: this.previewFooterOffsetVp(),
            sideAvoidVp: this.previewSideAvoidVp(),
            paramsLabel: this.previewParamsLabel(),
          })
        }
        .width('100%')
        .height(170)
        .borderRadius(12)
        .clip(true)
        .geometryTransition(FQ_PREVIEW_GEOMETRY_ID, { follow: true })
        .transition(TransitionEffect.opacity(0.99))
        .onClick((): void => {
          this.openPreview();
        })
        .bindContentCover(this.previewVisible, this.fullPreviewCover(), {
          modalTransition: ModalTransition.NONE,
          onWillDismiss: (action: DismissContentCoverAction): void => {
            if (!this.previewVisible) {
              action.dismiss();
              return;
            }
            this.closePreview();
          },
          onDisappear: (): void => {
            this.clearPreviewTimers();
            this.previewVisible = false;
            this.previewShown = false;
            this.previewInnerReady = false;
          },
        })
      }

      ListItem() {
        Row({ space: 10 }) {
          Column({ space: 3 }) {
            if (this.curBg().length > 0) {
              Image(`file://${this.curBg()}`)
                .objectFit(ImageFit.Cover)
                .width(40)
                .height(40)
                .borderRadius(8)
                .clip(true)
                .draggable(false)
            } else {
              Column()
                .width(40)
                .height(40)
                .borderRadius(8)
                .backgroundColor($r('app.color.reader_chip_bg'))
                .border({
                  width: 1,
                  color: themeUtils.terTextColor,
                  style: BorderStyle.Dashed,
                })
                .justifyContent(FlexAlign.Center)
            }
            Text(this.curBg().length > 0 ? '换图' : '选图')
              .fontSize(9)
              .fontColor(themeUtils.textColor)
              .opacity(0.6)
          }
          .alignItems(HorizontalAlign.Center)
          .onClick((): void => {
            void this.pickImage();
          })

          Column({ space: 3 }) {
            TextInput({ text: this.editorName, placeholder: '主题名称' })
              .maxLength(12)
              .height(40)
              .fontSize(14)
              .fontColor(themeUtils.textColor)
              .placeholderColor(themeUtils.terTextColor)
              .backgroundColor($r('app.color.reader_chip_bg'))
              .borderRadius(10)
              .onChange((value: string): void => {
                this.editorName = value;
                DialogManager.readerThemeName = value;
                DialogManager.LiveReaderThemeName(value);
              })

            Text('自定义名称')
              .fontSize(9)
              .fontColor(themeUtils.textColor)
              .opacity(0.6)
          }.alignItems(HorizontalAlign.Center).layoutWeight(1)
        }
        .width('100%')
        .alignItems(VerticalAlign.Top)
      }

      ListItem() {
        Row({ space: 8 }) {
          Text('背景色')
            .fontSize(14)
            .fontColor(themeUtils.textColor)
            .width(45)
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
            this.openBgColorPicker(
              this.curBgColor().length > 0 ? this.curBgColor() : '#F5F0E6', this.bgColorNameOf(this.curBgColor()));
          })
          Column({ space: 3 }) {
            Column()
              .width(24)
              .height(24)
              .borderRadius(12)
              .backgroundColor($r('app.color.reader_chip_bg'))
              .border({
                width: this.curBgColor().length === 0 ? 2 : 1,
                color: this.curBgColor().length === 0 ? appState.accentColor : themeUtils.terTextColor,
              })
            Text('透明')
              .fontSize(9)
              .fontColor(themeUtils.textColor)
              .opacity(this.curBgColor().length === 0 ? 1 : 0.6)
          }
          .alignItems(HorizontalAlign.Center)
          .onClick((): void => {
            this.applyCurBgColor('');
          })
          if (this.curBgColor().length > 0) {
            Column({ space: 3 }) {
              Column()
                .width(24)
                .height(24)
                .borderRadius(12)
                .backgroundColor(this.curBgColor())
                .border({
                  width: 2,
                  color: appState.accentColor,
                })
              Text('自定义')
                .fontSize(9)
                .fontColor(themeUtils.textColor)
                .opacity(1)
            }
            .alignItems(HorizontalAlign.Center)
            .onClick((): void => {
              this.openBgColorPicker(this.curBgColor(), this.bgColorNameOf(this.curBgColor()));
            })
          }
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)
      }

      if (this.customBgColors.length > 0) {
        ListItem() {
          Row({ space: 12 }) {
            List({ space: 8 }) {
              ForEach(this.customBgColors, (item: FqCustomColor) => {
                ListItem() {
                  Column({ space: 3 }) {
                    Column()
                      .width(24)
                      .height(24)
                      .borderRadius(12)
                      .backgroundColor(item.color)
                      .border({
                        width: this.bgColorSelected(item.color) ? 2 : 1,
                        color: this.bgColorSelected(item.color) ? appState.accentColor : themeUtils.terTextColor,
                      })
                    Text(item.name.length > 0 ? item.name : '自定义')
                      .fontSize(9)
                      .fontColor(themeUtils.textColor)
                      .opacity(this.bgColorSelected(item.color) ? 1 : 0.6)
                      .maxLines(1)
                      .textOverflow({ overflow: TextOverflow.Ellipsis })
                  }
                  .alignItems(HorizontalAlign.Center)
                  .id(this.bgColorAnchorId(item.color))
                  .onClick((): void => {
                    this.applyCurBgColor(item.color);
                  })
                  .gesture(LongPressGesture()
                    .onAction((): void => {
                      this.openBgColorMenu(item);
                    }))
                }
              }, (item: FqCustomColor): string => `cb_${item.color}_${item.name}`)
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
        }
      }

      ListItem() {
        Row({ space: 8 }) {
          Text('字色')
            .fontSize(14)
            .fontColor(themeUtils.textColor)
            .width(FQ_EDITOR_TITLE_WIDTH)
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
            DialogManager.ShowCustomColorPicker(
              this.curFontColor().length > 0 ? this.curFontColor() : '#1F2329',
              (result: FqCustomColorResult): void => {
                this.confirmPickedColor(result.hex, result.name);
              }, true);
          })
          List({ space: 8, scroller: this.colorScroller }) {
            ListItem() {
              Column({ space: 3 }) {
                Column()
                  .width(24)
                  .height(24)
                  .borderRadius(12)
                  .backgroundColor($r('app.color.reader_chip_bg'))
                  .border({
                    width: this.curFontColor().length === 0 ? 2 : 1,
                    color: this.curFontColor().length === 0 ? appState.accentColor : themeUtils.terTextColor,
                  })
                Text('默认')
                  .fontSize(9)
                  .fontColor(themeUtils.textColor)
                  .opacity(this.curFontColor().length === 0 ? 1 : 0.6)
              }
              .alignItems(HorizontalAlign.Center)
              .onClick((): void => {
                this.applyCurFontColor('');
              })
            }
            ForEach(FQ_EDITOR_FONT_COLORS, (color: string, index: number) => {
              ListItem() {
                Column({ space: 3 }) {
                  Column()
                    .width(24)
                    .height(24)
                    .borderRadius(12)
                    .backgroundColor(color)
                    .border({
                      width: this.curFontColor() === color ? 2 : 1,
                      color: this.curFontColor() === color ? appState.accentColor : themeUtils.terTextColor,
                    })
                  Text(FQ_EDITOR_FONT_COLOR_LABELS[index])
                    .fontSize(9)
                    .fontColor(themeUtils.textColor)
                    .opacity(this.curFontColor() === color ? 1 : 0.6)
                }
                .alignItems(HorizontalAlign.Center)
                .onClick((): void => {
                  this.applyCurFontColor(color);
                })
              }
            }, (color: string): string => `p_${color}`)
            ForEach(this.customColors, (item: FqCustomColor) => {
              ListItem() {
                Column({ space: 3 }) {
                  Column()
                    .width(24)
                    .height(24)
                    .borderRadius(12)
                    .backgroundColor(item.color)
                    .border({
                      width: this.curFontColor() === item.color ? 2 : 1,
                      color: this.curFontColor() === item.color ? appState.accentColor : themeUtils.terTextColor,
                    })
                  Text(item.name.length > 0 ? item.name : '自定义')
                    .fontSize(9)
                    .fontColor(themeUtils.textColor)
                    .opacity(this.curFontColor() === item.color ? 1 : 0.6)
                    .maxLines(1)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })
                }
                .alignItems(HorizontalAlign.Center)
                .id(this.fontColorAnchorId(item.color))
                .onClick((): void => {
                  this.applyCurFontColor(item.color);
                })
                .gesture(LongPressGesture()
                  .onAction((): void => {
                    this.openFontColorMenu(item);
                  }))
              }
            }, (item: FqCustomColor): string => `c_${item.color}_${item.name}`)
          }
          .listDirection(Axis.Horizontal)
          .layoutWeight(1)
          .height(44)
          .scrollBar(BarState.Off)
          .edgeEffect(EdgeEffect.Spring)
          .alignListItem(ListItemAlign.Center)
          .onAppear((): void => {
            this.scrollToColorSelection();
          })
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)
      }

      ListItem() {
        Row({ space: 8 }) {
          Text('字号')
            .fontSize(14)
            .fontColor(themeUtils.textColor)
            .width(FQ_EDITOR_TITLE_WIDTH)
          Text('跟随')
            .fontSize(12)
            .fontColor(this.curFontSize() <= 0 ? '#FFFFFF' : themeUtils.textColor)
            .backgroundColor(this.curFontSize() <= 0 ? appState.accentColor : 'transparent')
            .borderRadius(13)
            .padding({ left: 10, right: 10, top: 5, bottom: 5 })
            .onClick((): void => {
              this.applyCurFontSize(0);
            })
          SettingChip($r('sys.symbol.minus'), (): void => {
            this.stepCurFontSize(-1);
          })
          Text(this.curFontSize() > 0 ? `${this.curFontSize()}` : '跟随')
            .fontSize(13)
            .fontColor(themeUtils.textColor)
            .width(FQ_EDITOR_TITLE_WIDTH)
            .textAlign(TextAlign.Center)
          SettingChip($r('sys.symbol.plus'), (): void => {
            this.stepCurFontSize(1);
          })
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)
      }

      ListItem() {
        Row({ space: 8 }) {
          Text('行距')
            .fontSize(14)
            .fontColor(themeUtils.textColor)
            .width(FQ_EDITOR_TITLE_WIDTH)
          Text('跟随')
            .fontSize(12)
            .fontColor(this.curLineHeight() <= 0 ? '#FFFFFF' : themeUtils.textColor)
            .backgroundColor(this.curLineHeight() <= 0 ? appState.accentColor : 'transparent')
            .borderRadius(13)
            .padding({ left: 10, right: 10, top: 5, bottom: 5 })
            .onClick((): void => {
              this.applyCurLineHeight(0);
            })
          SettingChip($r('sys.symbol.minus'), (): void => {
            this.stepCurLineHeight(-0.1);
          })
          Text(this.curLineHeight() > 0 ? this.curLineHeight().toFixed(1) : '跟随')
            .fontSize(13)
            .fontColor(themeUtils.textColor)
            .width(FQ_EDITOR_TITLE_WIDTH)
            .textAlign(TextAlign.Center)
          SettingChip($r('sys.symbol.plus'), (): void => {
            this.stepCurLineHeight(0.1);
          })
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)
      }

      ListItem() {
        Row({ space: 8 }) {
          Text('眉页位置')
            .fontSize(14)
            .fontColor(themeUtils.textColor)
          Text('跟随全局')
            .fontSize(12)
            .fontColor(!this.curHeaderOffsetOn() ? '#FFFFFF' : themeUtils.textColor)
            .backgroundColor(!this.curHeaderOffsetOn() ? appState.accentColor : 'transparent')
            .borderRadius(13)
            .padding({ left: 10, right: 10, top: 5, bottom: 5 })
            .onClick((): void => {
              this.applyCurHeaderOffset(0, false);
            })
          Text(this.curHeaderOffsetOn() ? this.offsetLabel(this.curHeaderOffset())
            : `跟随全局(${this.offsetLabel(this.globalHeaderOffsetVp())})`)
            .fontSize(11)
            .fontColor(themeUtils.textColor)
            .padding({ left: 10, right: 10, top: 5, bottom: 5 })
            .borderRadius(13)
            .backgroundColor($r('app.color.reader_chip_bg'))
            .onClick((): void => {
              this.editHeaderOffset();
            })
          Text('正值向下靠近正文')
            .fontSize(11)
            .fontColor(themeUtils.terTextColor)
            .maxLines(1)
            .textAlign(TextAlign.End)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .layoutWeight(1)
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)
      }

      ListItem() {
        Row({ space: 8 }) {
          Text('眉脚位置')
            .fontSize(14)
            .fontColor(themeUtils.textColor)
          Text('跟随全局')
            .fontSize(12)
            .fontColor(!this.curFooterOffsetOn() ? '#FFFFFF' : themeUtils.textColor)
            .backgroundColor(!this.curFooterOffsetOn() ? appState.accentColor : 'transparent')
            .borderRadius(13)
            .padding({ left: 10, right: 10, top: 5, bottom: 5 })
            .onClick((): void => {
              this.applyCurFooterOffset(0, false);
            })
          Text(this.curFooterOffsetOn() ? this.offsetLabel(this.curFooterOffset())
            : `跟随全局(${this.offsetLabel(this.globalFooterOffsetVp())})`)
            .fontSize(11)
            .fontColor(themeUtils.textColor)
            .padding({ left: 10, right: 10, top: 5, bottom: 5 })
            .borderRadius(13)
            .backgroundColor($r('app.color.reader_chip_bg'))
            .onClick((): void => {
              this.editFooterOffset();
            })
          Text('正值向下靠近底部')
            .fontSize(11)
            .fontColor(themeUtils.terTextColor)
            .maxLines(1)
            .textAlign(TextAlign.End)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .layoutWeight(1)
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)
      }

      ListItem() {
        Row({ space: 8 }) {
          Text('左右避让')
            .fontSize(14)
            .fontColor(themeUtils.textColor)
          Text('跟随全局')
            .fontSize(12)
            .fontColor(!this.curSideAvoidOn() ? '#FFFFFF' : themeUtils.textColor)
            .backgroundColor(!this.curSideAvoidOn() ? appState.accentColor : 'transparent')
            .borderRadius(13)
            .padding({ left: 10, right: 10, top: 5, bottom: 5 })
            .onClick((): void => {
              this.applyCurSideAvoid(0, false);
            })
          Text(this.curSideAvoidOn() ? `${this.curSideAvoid()}vp`
            : `跟随全局(${this.globalSideAvoidVp()}vp)`)
            .fontSize(11)
            .fontColor(themeUtils.textColor)
            .padding({ left: 10, right: 10, top: 5, bottom: 5 })
            .borderRadius(13)
            .backgroundColor($r('app.color.reader_chip_bg'))
            .onClick((): void => {
              this.editSideAvoid();
            })
          Text('正文左右额外留白')
            .fontSize(11)
            .fontColor(themeUtils.terTextColor)
            .maxLines(1)
            .textAlign(TextAlign.End)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .layoutWeight(1)
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)
      }

      ListItem() {
        Row({ space: 8 }) {
          Text('字体')
            .fontSize(14)
            .fontColor(themeUtils.textColor)
            .width(FQ_EDITOR_TITLE_WIDTH)
          Text('跟随')
            .fontSize(12)
            .fontColor(this.curFontIndex() <= -1 ? '#FFFFFF' : themeUtils.textColor)
            .backgroundColor(this.curFontIndex() <= -1 ? appState.accentColor : 'transparent')
            .borderRadius(13)
            .padding({ left: 10, right: 10, top: 5, bottom: 5 })
            .onClick((): void => {
              this.applyCurFontIndex(-1);
            })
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
            void this.pickCustomFont();
          })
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
                this.applyCurFontIndex(0);
                return;
              }
              const entry: FqSystemFontEntry | undefined = this.systemFontEntries[index - 1];
              if (entry !== undefined) {
                this.applyCurSystemFont(entry.family);
              }
            })
            .attributeModifier(selectImmersiveModifier)
          List({ space: 8, scroller: this.fontScroller }) {
            if (this.curFontIndex() === 1 || this.curFontIndex() === 2) {
              ListItem() {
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
            }
            ForEach(this.customFonts, (font: FqCustomReaderFont) => {
              ListItem() {
                Text(font.name)
                  .fontSize(12)
                  .fontColor(this.curFontIndex() === 3 && this.curCustomFontId() === font.id
                    ? '#FFFFFF' : themeUtils.textColor)
                  .backgroundColor(this.curFontIndex() === 3 && this.curCustomFontId() === font.id
                    ? appState.accentColor : 'transparent')
                  .borderRadius(13)
                  .padding({ left: 12, right: 12, top: 6, bottom: 6 })
                  .maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                  .constraintSize({ maxWidth: 120 })
                  .onClick((): void => {
                    this.applyCurCustomFont(font.id);
                  })
                  .gesture(LongPressGesture()
                    .onAction((): void => {
                      this.confirmRemoveCustomFont(font);
                    }))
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
          Text('高亮对话形式')
            .fontSize(14)
            .fontColor(themeUtils.textColor)
          Text('对话引号内文本，可多选')
            .fontSize(12)
            .fontColor(themeUtils.terTextColor)
            .layoutWeight(1)
          Row({ space: 2 }) {
            Text(this.editorDialogueFormsLabel())
              .fontSize(12)
              .fontColor(this.editorDialogueFormsOn() ? '#FFFFFF' : themeUtils.textColor)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
            SymbolGlyph($r('sys.symbol.chevron_down'))
              .fontSize(12)
              .fontColor([this.editorDialogueFormsOn() ? '#FFFFFF' : themeUtils.textColor])
          }
          .backgroundColor(this.editorDialogueFormsOn() ? appState.accentColor : $r('app.color.reader_chip_bg'))
          .borderRadius(13)
          .padding({ left: 10, right: 8, top: 5, bottom: 5 })
          .constraintSize({ maxWidth: 150 })
          .id(FQ_EDITOR_DIALOGUE_FORMS_ANCHOR_ID)
          .onClick((): void => {
            this.openThemeDialogueFormsMenu();
          })
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)
      }

      if (this.dialogueColorRowVisible) {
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
              this.openThemeDialogueColorPicker();
            })
            List({ space: 8 }) {
              ForEach(FQ_DIALOGUE_COLORS, (color: string, index: number) => {
                ListItem() {
                  Column({ space: 3 }) {
                    Column()
                      .width(24)
                      .height(24)
                      .borderRadius(12)
                      .backgroundColor(color)
                      .border({
                        width: this.curDialogue().color === color ? 2 : 1,
                        color: this.curDialogue().color === color ? appState.accentColor : themeUtils.terTextColor,
                      })
                    Text(FQ_DIALOGUE_COLOR_LABELS[index])
                      .fontSize(9)
                      .fontColor(themeUtils.textColor)
                      .opacity(this.curDialogue().color === color ? 1 : 0.6)
                  }
                  .alignItems(HorizontalAlign.Center)
                  .onClick((): void => {
                    this.applyCurDialogueColor(color);
                  })
                }
              }, (color: string): string => color)
              ForEach(this.customDialogueColors, (item: FqCustomColor) => {
                ListItem() {
                  Column({ space: 3 }) {
                    Column()
                      .width(24)
                      .height(24)
                      .borderRadius(12)
                      .backgroundColor(item.color)
                      .border({
                        width: this.curDialogue().color === item.color ? 2 : 1,
                        color: this.curDialogue().color === item.color ? appState.accentColor : themeUtils.terTextColor,
                      })
                    Text(item.name.length > 0 ? item.name : '自定义')
                      .fontSize(9)
                      .fontColor(themeUtils.textColor)
                      .opacity(this.curDialogue().color === item.color ? 1 : 0.6)
                      .maxLines(1)
                      .textOverflow({ overflow: TextOverflow.Ellipsis })
                  }
                  .alignItems(HorizontalAlign.Center)
                  .id(this.dialogueColorAnchorId(item.color))
                  .onClick((): void => {
                    this.applyCurDialogueColor(item.color);
                  })
                  .gesture(LongPressGesture()
                    .onAction((): void => {
                      this.openDialogueColorMenu(item);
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

      if (DialogManager.IsReaderThemeEditorEdit()) {
        ListItem() {
          Text('删除该主题')
            .fontSize(13)
            .fontColor('#E5443C')
            .width('100%')
            .textAlign(TextAlign.Center)
            .padding({ top: 2, bottom: 2 })
            .onClick((): void => {
              DialogManager.RequestReaderThemeEditorDelete();
            })
        }
      }
    }
    .width('100%')
    .scrollBar(BarState.Off)
    .edgeEffect(EdgeEffect.Spring)
  }

  /** 预览背景图路径（当前模式；文件不存在视为未设置，回退纯色）。 */
  private previewBgPath(): string {
    const path: string = this.curBg();
    if (path === this.bgPathCacheKey) {
      return this.bgPathCacheVal;
    }
    const val: string = path.length > 0 && fqEditorFileExists(path) ? path : '';
    this.bgPathCacheKey = path;
    this.bgPathCacheVal = val;
    return val;
  }

  /** 预览背景图资源地址（未设置返回空串 = 不绘制背景图）。 */
  private previewBgSource(): string {
    const path: string = this.previewBgPath();
    return path.length > 0 ? `file://${path}` : '';
  }

  /** 预览背景色：当前模式背景色优先，未设置回退模式默认底色（浅纸白/深夜间）。 */
  private previewBgColor(): string {
    if (this.curBgColor().length > 0) {
      return this.curBgColor();
    }
    return this.editorMode === 0 ? '#F6F4EF' : '#151719';
  }

  /** 预览正文字色：当前模式字色优先，未设置回退模式预设（浅墨黑/深夜间灰）。 */
  private previewFontColor(): string {
    const color: string = this.curFontColor();
    if (color.length > 0) {
      return color;
    }
    return this.editorMode === 0 ? '#1F2329' : '#9AA0A6';
  }

  /** 生效字号：当前模式覆盖优先，否则跟随全局阅读设置（最终生效值）。 */
  private previewFontSize(): number {
    return this.curFontSize() > 0 ? this.curFontSize() : FqReaderStore.getSettings().fontSize;
  }

  /** 生效行距：当前模式覆盖优先，否则跟随全局阅读设置（最终生效值）。 */
  private previewLineHeight(): number {
    return this.curLineHeight() > 0 ? this.curLineHeight() : FqReaderStore.getSettings().lineHeight;
  }

  /** 生效字体档位：当前模式覆盖（>=0）优先，否则跟随全局阅读设置。 */
  private previewFontIndex(): number {
    const index: number = this.curFontIndex();
    return index >= 0 ? index : FqReaderStore.getSettings().fontIndex;
  }

  /** 生效自定义字体 id（字体档 3 生效）。 */
  private previewCustomFontId(): string {
    const index: number = this.curFontIndex();
    return index >= 0 ? this.curCustomFontId() : FqReaderStore.getSettings().customFontId;
  }

  /** 生效系统字体族名（字体档 4 生效）。 */
  private previewSystemFontFamily(): string {
    const index: number = this.curFontIndex();
    return index >= 0 ? this.curSystemFontFamily() : FqReaderStore.getSettings().systemFontFamily;
  }

  /** 生效字体显示名（预览参数说明用；跟随全局时显示解析后的全局字体）。 */
  private previewFontLabel(): string {
    const index: number = this.previewFontIndex();
    if (index === 1 || index === 2) {
      const option: FqFontOption | undefined = FQ_FONT_OPTIONS[index];
      return option !== undefined ? option.label : '系统';
    }
    if (index === 3) {
      const font: FqCustomReaderFont | null = FqReaderStore.fontById(this.previewCustomFontId());
      return font !== null ? font.name : '自定义';
    }
    if (index === 4) {
      const family: string = this.previewSystemFontFamily();
      return family.length > 0 ? family : '系统';
    }
    return '系统';
  }

  /** 预览参数说明文案（字号/行距/字体均显示最终生效值）。 */
  private previewParamsLabel(): string {
    return `字号 ${this.previewFontSize()} · 行距 ${this.previewLineHeight().toFixed(1)} · 字体 ${this.previewFontLabel()}`;
  }

  /** 全局眉页偏移（跟随全局显示用）。 */
  private globalHeaderOffsetVp(): number {
    return FqReaderStore.getSettings().headerOffsetVp;
  }

  private globalFooterOffsetVp(): number {
    return FqReaderStore.getSettings().footerOffsetVp;
  }

  private globalSideAvoidVp(): number {
    return FqReaderStore.getSettings().sideAvoidVp;
  }

  /** 生效眉页偏移（当前模式覆盖优先，否则全局）。 */
  private previewHeaderOffsetVp(): number {
    return this.curHeaderOffsetOn() ? this.curHeaderOffset() : this.globalHeaderOffsetVp();
  }

  private previewFooterOffsetVp(): number {
    return this.curFooterOffsetOn() ? this.curFooterOffset() : this.globalFooterOffsetVp();
  }

  private previewSideAvoidVp(): number {
    return this.curSideAvoidOn() ? this.curSideAvoid() : this.globalSideAvoidVp();
  }

  /** 偏移显示文案（带符号 + vp）。 */
  private offsetLabel(value: number): string {
    const rounded: number = Math.round(value);
    return `${rounded > 0 ? '+' : ''}${rounded}vp`;
  }

  /** 点击眉页位置值：输入精确数值（-20~20，超出钳制），确认后写入当前模式覆盖。 */
  private editHeaderOffset(): void {
    DialogManager.InputNumberField('眉页位置', `${Math.round(this.previewHeaderOffsetVp())}`,
      '输入 -20~20 的数字', '范围 -20~20，正值向下靠近正文', -20, 20, (value: number): void => {
        this.applyCurHeaderOffset(value, true);
      });
  }

  /** 点击眉脚位置值：输入精确数值（-20~20，超出钳制），确认后写入当前模式覆盖。 */
  private editFooterOffset(): void {
    DialogManager.InputNumberField('眉脚位置', `${Math.round(this.previewFooterOffsetVp())}`,
      '输入 -20~20 的数字', '范围 -20~20，正值向下靠近底部', -20, 20, (value: number): void => {
        this.applyCurFooterOffset(value, true);
      });
  }

  /** 点击左右避让值：输入精确数值（0~60，超出钳制），确认后写入当前模式覆盖。 */
  private editSideAvoid(): void {
    DialogManager.InputNumberField('左右避让', `${Math.round(this.previewSideAvoidVp())}`,
      '输入 0~60 的数字', '范围 0~60，正文左右额外留白', 0, 60, (value: number): void => {
        this.applyCurSideAvoid(value, true);
      });
  }

  /** 清理全屏预览相关定时器（打开/淡入/卸载）。 */
  private clearPreviewTimers(): void {
    if (this.previewRevealTimerId >= 0) {
      clearTimeout(this.previewRevealTimerId);
      this.previewRevealTimerId = -1;
    }
    if (this.previewOpenTimerId >= 0) {
      clearTimeout(this.previewOpenTimerId);
      this.previewOpenTimerId = -1;
    }
    if (this.previewCloseTimerId >= 0) {
      clearTimeout(this.previewCloseTimerId);
      this.previewCloseTimerId = -1;
    }
  }

  /** 起展开动画：模态已在上一帧挂载完成，此帧只跑共享元素一镜到底（无模态创建开销）。
   *  转场期间只渲染背景层，260ms 后内容淡入。 */
  private animatePreviewOpen(): void {
    this.previewOpenTimerId = -1;
    this.getUIContext().animateTo({ duration: 260, curve: Curve.FastOutSlowIn }, (): void => {
      this.previewShown = true;
    });
    this.previewRevealTimerId = setTimeout((): void => {
      this.previewRevealTimerId = -1;
      this.getUIContext().animateTo({ duration: 220, curve: Curve.EaseOut }, (): void => {
        this.previewInnerReady = true;
      });
    }, 220);
  }

  /** 打开全屏整页预览（两帧法：第一帧瞬时挂载透明模态并预热背景图解码，下一帧再起
   *  geometryTransition 一镜到底 260ms——把模态创建+首帧构建与动画首帧拆开）。
   *  id 常驻不清理，避免关闭转场配对中断。 */
  private openPreview(): void {
    if (this.previewShown) {
      return;
    }
    this.clearPreviewTimers();
    if (this.previewVisible) {
      // 关闭动画收尾窗口内再次点击：模态仍在，直接重新展开
      this.previewInnerReady = false;
      this.animatePreviewOpen();
      return;
    }
    this.previewInnerReady = false;
    this.previewShown = false;
    this.previewVisible = true;
    this.previewOpenTimerId = setTimeout((): void => {
      this.animatePreviewOpen();
    }, 16);
  }

  /** 关闭全屏整页预览（共享元素一镜到底 260ms；返回键经 onWillDismiss 同走此处）。
   *  收起前先淡出内容层，收起动画每帧只动背景矩形；动画结束后再卸载模态。 */
  private closePreview(): void {
    if (!this.previewVisible) {
      return;
    }
    this.clearPreviewTimers();
    if (!this.previewShown) {
      // 尚未起展开动画（挂载窗口/展开定时等待中）：直接卸载模态
      this.previewInnerReady = false;
      this.previewVisible = false;
      return;
    }
    this.getUIContext().animateTo({ duration: 260, curve: Curve.FastOutSlowIn }, (): void => {
      this.previewInnerReady = false;
      this.previewShown = false;
    });
    this.previewCloseTimerId = setTimeout((): void => {
      this.previewCloseTimerId = -1;
      this.previewVisible = false;
    }, 280);
  }

  /** 全屏整页预览内容（bindContentCover builder，无参按引用读取状态）。
   *  挂载帧（previewShown=false）只渲染透明空根 + 离屏预热背景图解码；
   *  下一帧 previewShown 置真才挂载共享元素预览层并随 animateTo 一镜到底。 */
  @Builder
  private fullPreviewCover() {
    Stack() {
      if (this.previewVisible && !this.previewShown && this.previewBgSource().length > 0) {
        Image(this.previewBgSource())
          .objectFit(ImageFit.Cover)
          .width('100%')
          .height('100%')
          .sourceSize({ width: appState.windowWidthVp, height: appState.windowHeightVp })
          .opacity(0)
          .hitTestBehavior(HitTestMode.None)
          .draggable(false)
      }
      if (this.previewShown) {
        Column() {
          ReaderThemePreview({
            fullScreen: true,
            previewMode: this.editorMode,
            bgColor: this.previewBgColor(),
            bgImage: this.previewBgSource(),
            fontColor: this.previewFontColor(),
            fontSize: this.previewFontSize(),
            lineHeight: this.previewLineHeight(),
            fontFamily: this.previewFontFamily,
            dialogueOn: this.previewDialogueOn(),
            dialogueBgOn: this.previewDialogue().bgOn,
            dialogueUnderlineOn: this.previewDialogue().underlineOn,
            dialogueFontColorOn: this.previewDialogue().fontColorOn,
            dialogueUnderlineStyle: this.previewDialogue().underlineStyle,
            dialogueColor: this.previewDialogue().color,
            headerOffsetVp: this.previewHeaderOffsetVp(),
            footerOffsetVp: this.previewFooterOffsetVp(),
            sideAvoidVp: this.previewSideAvoidVp(),
            paramsLabel: this.previewParamsLabel(),
            innerVisible: this.previewInnerReady,
            onModeChange: (mode: number): void => {
              this.switchEditorMode(mode);
            },
            onExit: (): void => {
              this.closePreview();
            },
          })
        }
        .width('100%')
        .height('100%')
        .geometryTransition(FQ_PREVIEW_GEOMETRY_ID)
        .transition(TransitionEffect.opacity(0.99))
      }
    }
    .width('100%')
    .height('100%')
  }

  /** 预览行高（fp）：字号 × 行距取一位小数（同阅读页 lineHeightFp）。 */
  private previewLineHeightFp(): number {
    return Math.round(this.previewFontSize() * this.previewLineHeight() * 10) / 10;
  }

  /** 预览段间距（vp）：同阅读页 max(6, 字号 × 0.5 取整)。 */
  private previewParaGap(): number {
    return Math.max(6, Math.round(this.previewFontSize() * 0.5));
  }

  /** 预览对话高亮配置：当前模式 override 时用主题配置，否则回退全局阅读设置。 */
  private previewDialogue(): FqThemeDialogueConfig {
    const cfg: FqThemeDialogueConfig = this.curDialogue();
    if (cfg.override) {
      return cfg;
    }
    const settings: FqReaderSettings = FqReaderStore.getSettings();
    const global: FqThemeDialogueConfig = new FqThemeDialogueConfig();
    global.override = true;
    global.bgOn = settings.dialogueBgOn;
    global.underlineOn = settings.dialogueUnderlineOn;
    global.fontColorOn = settings.dialogueFontColorOn;
    global.underlineStyle = settings.dialogueUnderlineStyle;
    global.color = settings.dialogueHighlightColor;
    return global;
  }

  /** 预览对话高亮生效中（配置了高亮色且任一形式开启，同阅读页渲染口径）。 */
  private previewDialogueOn(): boolean {
    const cfg: FqThemeDialogueConfig = this.previewDialogue();
    return cfg.color.length > 0 && (cfg.bgOn || cfg.underlineOn || cfg.fontColorOn);
  }

  /** 预览对话行字色（字色形式开启且高亮生效时染高亮色，否则正文色）。 */
  private previewDialogueFontColor(): string {
    const cfg: FqThemeDialogueConfig = this.previewDialogue();
    return this.previewDialogueOn() && cfg.fontColorOn ? cfg.color : this.previewFontColor();
  }

  /** 预览对话行底色（底色形式开启且高亮生效时半透明高亮色，否则透明）。 */
  private previewDialogueBgColor(): string {
    const cfg: FqThemeDialogueConfig = this.previewDialogue();
    return this.previewDialogueOn() && cfg.bgOn ? fqSemiDialogueColor(cfg.color) : 'transparent';
  }

  /** 预览对话行下划线装饰（下划线形式开启且高亮生效时按线型画高亮色下划线）。 */
  private previewDialogueDecoration(): DecorationStyleInterface {
    const cfg: FqThemeDialogueConfig = this.previewDialogue();
    if (this.previewDialogueOn() && cfg.underlineOn) {
      const styleIndex: number = cfg.underlineStyle >= 0 && cfg.underlineStyle < FQ_DIALOGUE_DECORATION_STYLES.length
        ? cfg.underlineStyle : 0;
      return {
        type: TextDecorationType.Underline,
        color: cfg.color,
        style: FQ_DIALOGUE_DECORATION_STYLES[styleIndex],
      };
    }
    return { type: TextDecorationType.None };
  }

  /** 预览字体准备（对齐阅读页字体管线）：档 1/2 拷沙箱副本 + 注册（与阅读页共用副本），
   *  档 3 注册 Download/包名/fonts/ 自定义字体，档 4 拷系统字体副本 + 注册 fqsys_<family>
   *  （font_config 未收录的系统字体直引族名不渲染），其余回退系统字体。 */
  private async preparePreviewFont(): Promise<void> {
    const index: number = this.previewFontIndex();
    if (index === 3) {
      await this.preparePreviewCustomFont(this.previewCustomFontId());
      return;
    }
    if (index === 4) {
      await this.preparePreviewSystemFont();
      return;
    }
    if (index !== 1 && index !== 2) {
      this.previewFontFamily = '';
      return;
    }
    const option: FqFontOption | undefined = FQ_FONT_OPTIONS[index];
    if (option === undefined) {
      this.previewFontFamily = '';
      return;
    }
    const context: common.Context = getContext(this);
    const target: string = `${context.filesDir}/fq_reader2_font_${index}.ttf`;
    try {
      if (!fqEditorFontCopyValid(target, option.candidates)) {
        fqEditorDeleteFileQuietly(target);
        let copied: boolean = false;
        for (const src of option.candidates) {
          if (!fqEditorFileExists(src)) {
            continue;
          }
          await fileIo.copyFile(src, target);
          if (fqEditorFontCopyValid(target, option.candidates)) {
            copied = true;
            break;
          }
          fqEditorDeleteFileQuietly(target);
        }
        if (!copied) {
          this.previewFontFamily = '';
          return;
        }
      }
      this.getUIContext().getFont().registerFont({
        familyName: option.name,
        familySrc: `file://${target}`,
      });
      await this.waitPreviewFontUsable(option.name);
      this.previewFontFamily = option.name;
    } catch (error) {
      this.previewFontFamily = '';
    }
  }

  /** 预览系统字体准备（档 4，对齐阅读页 prepareSystemReaderFont）：字体服务定位字体文件，
   *  拷沙箱副本后注册 fqsys_<family>（未收录 font_config 的系统字体直引族名不渲染，必须拷贝注册）；
   *  无文件/拷贝失败回退直引族名；不清理旧副本（避免误删阅读页正在使用的字体文件）。 */
  private async preparePreviewSystemFont(): Promise<void> {
    const family: string = this.previewSystemFontFamily();
    if (family.length === 0) {
      this.previewFontFamily = '';
      return;
    }
    const src: string = await fqSystemFontPathOfAsync(family);
    if (src.length === 0) {
      this.previewFontFamily = family;
      return;
    }
    const dot: number = src.lastIndexOf('.');
    const ext: string = dot >= 0 ? src.substring(dot) : '.ttf';
    const safeName: string = family.replace(/\//g, '_');
    const context: common.Context = getContext(this);
    const target: string = `${context.filesDir}/fq_sysfont_${safeName}${ext}`;
    try {
      if (!fqEditorFontCopyValid(target, [src])) {
        fqEditorDeleteFileQuietly(target);
        await fileIo.copyFile(src, target);
        if (!fqEditorFontCopyValid(target, [src])) {
          fqEditorDeleteFileQuietly(target);
          this.previewFontFamily = family;
          return;
        }
      }
      const familyName: string = `fqsys_${family}`;
      this.getUIContext().getFont().registerFont({
        familyName: familyName,
        familySrc: `file://${target}`,
      });
      await this.waitPreviewFontUsable(familyName);
      this.previewFontFamily = familyName;
    } catch (error) {
      this.previewFontFamily = family;
    }
  }

  /** 预览自定义字体准备（档 3）：注册 Download/包名/fonts/ 下选中字体；文件缺失回退系统字体。 */
  private async preparePreviewCustomFont(fontId: string): Promise<void> {
    const font: FqCustomReaderFont | null = FqReaderStore.fontById(fontId);
    if (font === null) {
      this.previewFontFamily = '';
      return;
    }
    let path: string = '';
    try {
      const dir: string = await fqEnsureDownloadSubdir(getContext(this), 'fonts');
      path = `${dir}/${font.fileName}`;
    } catch (error) {
      this.previewFontFamily = '';
      return;
    }
    if (!fqEditorFileExists(path)) {
      this.previewFontFamily = '';
      return;
    }
    const familyName: string = `fqc_${font.id}`;
    this.getUIContext().getFont().registerFont({
      familyName: familyName,
      familySrc: `file://${path}`,
    });
    await this.waitPreviewFontUsable(familyName);
    this.previewFontFamily = familyName;
  }

  /** 预览字体注册异步生效轮询（同阅读页：注册后测宽与系统默认出现差异即就绪，上限 600ms）。 */
  private async waitPreviewFontUsable(familyName: string): Promise<void> {
    const utils = this.getUIContext().getMeasureUtils();
    const base: number = utils.measureText({
      textContent: FQ_EDITOR_FONT_READY_PROBE, fontSize: 18 });
    const deadline: number = Date.now() + 600;
    while (Date.now() < deadline) {
      const withFam: number = utils.measureText({
        textContent: FQ_EDITOR_FONT_READY_PROBE, fontSize: 18, fontFamily: familyName });
      if (Math.abs(withFam - base) > 0.5) {
        return;
      }
      await new Promise<void>((resolve: (value: void) => void) => setTimeout(resolve, 50));
    }
  }

  /** 当前模式背景图路径。 */
  private curBg(): string {
    return this.editorMode === 0 ? this.editorLightBg : this.editorDarkBg;
  }

  /** 应用背景图路径到指定模式。 */
  private applyBgTo(mode: number, path: string): void {
    if (mode === 0) {
      this.editorLightBg = path;
      DialogManager.readerThemeLightBg = path;
    } else {
      this.editorDarkBg = path;
      DialogManager.readerThemeDarkBg = path;
    }
  }

  /** 当前模式背景色（空 = 透明，未设置）。 */
  private curBgColor(): string {
    return this.editorMode === 0 ? this.editorLightBgColor : this.editorDarkBgColor;
  }

  /** 取色器确认背景色：规范化后应用到当前模式（图片背景优先，色仅作纯色背景）。 */
  private applyPickedBgColor(hex: string): void {
    const normalized: string = fqNormalizeThemeFontColor(hex);
    if (normalized.length === 0) {
      return;
    }
    this.applyCurBgColor(normalized);
  }

  /** 应用背景色到指定模式（空串 = 透明），并同步编辑弹窗静态值。 */
  private applyBgColorTo(mode: number, color: string): void {
    if (mode === 0) {
      this.editorLightBgColor = color;
      DialogManager.readerThemeLightBgColor = color;
    } else {
      this.editorDarkBgColor = color;
      DialogManager.readerThemeDarkBgColor = color;
    }
  }

  /** 应用当前编辑背景色（共用设置时双模式同写）。 */
  private applyCurBgColor(color: string): void {
    for (const mode of this.editModes()) {
      this.applyBgColorTo(mode, color);
    }
  }

  /** 色板中同名背景色（大小写不敏感比较）。 */
  private bgColorSelected(color: string): boolean {
    const cur: string = this.curBgColor();
    return cur.length > 0 && color.length > 0 && cur.toUpperCase() === color.toUpperCase();
  }

  /** 背景色在色板中的名称（未收录返回空串）。 */
  private bgColorNameOf(color: string): string {
    const upper: string = color.toUpperCase();
    for (const item of this.customBgColors) {
      if (item.color.toUpperCase() === upper) {
        return item.name;
      }
    }
    return '';
  }

  /** 背景色板条目菜单锚点 id。 */
  private bgColorAnchorId(color: string): string {
    return `rte_bg_color_${color}`;
  }

  /** 打开背景色取色器（名称模式开启）：确认后入背景色板并应用到当前模式背景色。 */
  private openBgColorPicker(initial: string, initialName: string): void {
    DialogManager.ShowCustomColorPicker(initial,
      (result: FqCustomColorResult): void => {
        this.confirmPickedBgColor(result.hex, result.name);
      }, true, initialName);
  }

  /** 取色确认：规范化后入背景色板（已存在且有新名时更新名称）并应用为当前模式背景色。 */
  private confirmPickedBgColor(hex: string, name: string): void {
    const normalized: string = fqNormalizeThemeFontColor(hex);
    if (normalized.length === 0) {
      return;
    }
    let exists: boolean = false;
    const upper: string = normalized.toUpperCase();
    for (const item of this.customBgColors) {
      if (item.color.toUpperCase() === upper) {
        exists = true;
        break;
      }
    }
    // 已有同色且未填名称时保留原名；否则入板（同色更新名称）
    if (!exists || name.length > 0) {
      FqReaderStore.addCustomBgColor(normalized, name);
      this.customBgColors = FqReaderStore.getCustomBgColors();
    }
    this.applyPickedBgColor(normalized);
  }

  /** 长按自定义背景色卡：FqMenu 菜单（编辑 / 删除）。 */
  private openBgColorMenu(item: FqCustomColor): void {
    const items: FqMenuItem[] = [];
    const editItem: FqMenuItem = new FqMenuItem();
    editItem.label = '编辑';
    editItem.onAction = (): void => {
      this.editBgColor(item);
    };
    items.push(editItem);
    const deleteItem: FqMenuItem = new FqMenuItem();
    deleteItem.label = '删除';
    deleteItem.icon = $r('sys.symbol.trash');
    deleteItem.onAction = (): void => {
      this.confirmRemoveBgColor(item.color);
    };
    items.push(deleteItem);
    FqMenu.open(this.getUIContext(), this.bgColorAnchorId(item.color), items);
  }

  /** 编辑自定义背景色：预填色值与名称重开取色器，确认原地更新（hex 变更即替换键）。 */
  private editBgColor(item: FqCustomColor): void {
    DialogManager.ShowCustomColorPicker(item.color,
      (result: FqCustomColorResult): void => {
        const updated: boolean = FqReaderStore.updateCustomBgColor(item.color, result.hex, result.name);
        this.customBgColors = FqReaderStore.getCustomBgColors();
        if (updated && result.hex !== item.color && this.bgColorSelected(item.color)) {
          this.applyPickedBgColor(result.hex);
        }
      }, true, item.name);
  }

  /** 长按自定义背景色卡菜单「删除」：确认后从色板移除；移除的是当前背景色则恢复透明。 */
  private confirmRemoveBgColor(color: string): void {
    DialogManager.ShowConfirm('移除自定义颜色', '从色卡中移除该颜色', '移除', (): void => {
      FqReaderStore.removeCustomBgColor(color);
      this.customBgColors = FqReaderStore.getCustomBgColors();
      if (this.bgColorSelected(color)) {
        this.applyCurBgColor('');
      }
    });
  }

  /** 当前模式字色。 */
  private curFontColor(): string {
    return this.editorMode === 0 ? this.editorLightFontColor : this.editorDarkFontColor;
  }

  /** 当前模式字号。 */
  private curFontSize(): number {
    return this.editorMode === 0 ? this.editorLightFontSize : this.editorDarkFontSize;
  }

  /** 当前模式字体档位。 */
  private curFontIndex(): number {
    return this.editorMode === 0 ? this.editorLightFontIndex : this.editorDarkFontIndex;
  }

  /** 当前模式自定义字体 id（fontIndex=3 时生效）。 */
  private curCustomFontId(): string {
    return this.editorMode === 0 ? this.editorLightCustomFontId : this.editorDarkCustomFontId;
  }

  /** 当前模式系统字体族名（fontIndex=4 时生效）。 */
  private curSystemFontFamily(): string {
    return this.editorMode === 0 ? this.editorLightSystemFontFamily : this.editorDarkSystemFontFamily;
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
    if (this.curFontIndex() === 4) {
      for (let i: number = 0; i < this.systemFontEntries.length; i++) {
        if (this.systemFontEntries[i].family === this.curSystemFontFamily()) {
          return i + 1;
        }
      }
    }
    return 0;
  }

  /** 系统字体 Select 显示文案（跟随系统/系统字体族名/旧预设档/「自定义字体」）。 */
  private systemFontSelectValue(): string {
    const index: number = this.curFontIndex();
    if (index === 4 && this.curSystemFontFamily().length > 0) {
      return this.curSystemFontFamily();
    }
    if (index === 1 || index === 2) {
      const option: FqFontOption | undefined = FQ_FONT_OPTIONS[index];
      return option !== undefined ? option.label : '跟随系统';
    }
    if (index === 3) {
      return '自定义字体';
    }
    return '跟随系统';
  }

  /** 字体列表滚到当前选中项（旧预设档 chip 置顶；档 3 按选中 id 定位导入字体；
   *  跟随系统/系统字体由 Select 呈现，列表无需滚动；未命中不动）。 */
  private scrollToFontSelection(): void {
    let index: number = -1;
    const fontIndex: number = this.curFontIndex();
    if (fontIndex === 1 || fontIndex === 2) {
      index = 0;
    } else if (fontIndex === 3) {
      for (let i: number = 0; i < this.customFonts.length; i++) {
        if (this.customFonts[i].id === this.curCustomFontId()) {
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

  /** 当前模式行距。 */
  private curLineHeight(): number {
    return this.editorMode === 0 ? this.editorLightLineHeight : this.editorDarkLineHeight;
  }

  /** 切换浅色/深色编辑模式（滑块位移动画）。 */
  private switchEditorMode(mode: number): void {
    if (this.editorMode === mode) {
      return;
    }
    this.getUIContext().animateTo({ duration: 250, curve: Curve.EaseInOut }, (): void => {
      this.editorMode = mode;
    });
  }

  /** 本次编辑写入的目标模式：分别设置仅当前模式；共用设置双模式同写。 */
  private editModes(): number[] {
    return this.separateMode ? [this.editorMode] : [0, 1];
  }

  /** 「深浅模式分别设置」开关切换：关闭时另一模式整套归一为当前模式值（参数开始双模式同写）。 */
  private onSeparateModeToggle(on: boolean): void {
    if (on === this.separateMode) {
      return;
    }
    if (!on) {
      this.collapseOtherMode();
    }
    this.getUIContext().animateTo({ duration: 250, curve: Curve.EaseInOut }, (): void => {
      this.separateMode = on;
    });
  }

  /** 关闭分别设置：另一模式背景图/背景色/字色/字号/字体/行距/对话高亮整套同步为当前模式值。 */
  private collapseOtherMode(): void {
    const other: number = this.editorMode === 0 ? 1 : 0;
    this.applyBgTo(other, this.curBg());
    this.applyBgColorTo(other, this.curBgColor());
    this.applyFontColorTo(other, this.curFontColor());
    this.applyFontSizeTo(other, this.curFontSize());
    this.applyFontStateTo(other, this.curFontIndex(), this.curCustomFontId(), this.curSystemFontFamily());
    this.applyLineHeightTo(other, this.curLineHeight());
    this.applyHeaderOffsetTo(other, this.curHeaderOffset(), this.curHeaderOffsetOn());
    this.applyFooterOffsetTo(other, this.curFooterOffset(), this.curFooterOffsetOn());
    this.applySideAvoidTo(other, this.curSideAvoid(), this.curSideAvoidOn());
    this.updateDialogueTo(other, this.curDialogue());
  }

  /** 浅深两模式全部编辑参数是否一致（打开弹窗时一致则默认关闭分别设置）。 */
  private lightDarkEqual(): boolean {
    return this.editorLightBg === this.editorDarkBg
      && this.editorLightBgColor === this.editorDarkBgColor
      && this.editorLightFontColor === this.editorDarkFontColor
      && this.editorLightFontSize === this.editorDarkFontSize
      && this.editorLightFontIndex === this.editorDarkFontIndex
      && this.editorLightCustomFontId === this.editorDarkCustomFontId
      && this.editorLightSystemFontFamily === this.editorDarkSystemFontFamily
      && this.editorLightLineHeight === this.editorDarkLineHeight
      && this.editorLightHeaderOffset === this.editorDarkHeaderOffset
      && this.editorLightHeaderOffsetOn === this.editorDarkHeaderOffsetOn
      && this.editorLightFooterOffset === this.editorDarkFooterOffset
      && this.editorLightFooterOffsetOn === this.editorDarkFooterOffsetOn
      && this.editorLightSideAvoid === this.editorDarkSideAvoid
      && this.editorLightSideAvoidOn === this.editorDarkSideAvoidOn
      && this.dialogueEqual(this.lightDialogue, this.darkDialogue);
  }

  /** 对话高亮配置逐字段相等。 */
  private dialogueEqual(a: FqThemeDialogueConfig, b: FqThemeDialogueConfig): boolean {
    return a.override === b.override && a.bgOn === b.bgOn && a.underlineOn === b.underlineOn
      && a.fontColorOn === b.fontColorOn && a.underlineStyle === b.underlineStyle && a.color === b.color;
  }

  /** 图片位点击选图：图库选图 → 拷入沙箱 → 记入未保存清单 → 预览当前模式。 */
  private async pickImage(): Promise<void> {
    try {
      const photoPicker: photoAccessHelper.PhotoViewPicker = new photoAccessHelper.PhotoViewPicker();
      const result: photoAccessHelper.PhotoSelectResult = await photoPicker.select({
        MIMEType: photoAccessHelper.PhotoViewMIMETypes.IMAGE_TYPE,
        maxSelectNumber: 1,
      });
      if (result.photoUris.length === 0) {
        return;
      }
      const previous: string = this.curBg();
      const path: string = await FqReaderStore.importThemeImage(result.photoUris[0]);
      if (path.length === 0) {
        promptAction.showToast({ message: '背景图导入失败，请重试', duration: 2000 });
        return;
      }
      DialogManager.TrackReaderThemeBgImport(previous, path);
      for (const mode of this.editModes()) {
        this.applyBgTo(mode, path);
      }
    } catch (error) {
      // 用户取消选图或选择器异常，保持现状
    }
  }

  /** 取色器确认：规范化后入自定义字色板（新色在前、持久化）并选中。 */
  private confirmPickedColor(hex: string, name: string): void {
    const normalized: string = fqNormalizeThemeFontColor(hex);
    if (normalized.length === 0) {
      return;
    }
    FqReaderStore.addCustomFontColor(normalized, name);
    this.customColors = FqReaderStore.getCustomFontColors();
    this.applyCurFontColor(normalized);
  }

  /** 自定义字色条目菜单锚点 id。 */
  private fontColorAnchorId(color: string): string {
    return `rte_font_color_${color}`;
  }

  /** 长按自定义字色：FqMenu 菜单（编辑 / 删除）。 */
  private openFontColorMenu(item: FqCustomColor): void {
    const items: FqMenuItem[] = [];
    const editItem: FqMenuItem = new FqMenuItem();
    editItem.label = '编辑';
    editItem.onAction = (): void => {
      this.editCustomFontColor(item);
    };
    items.push(editItem);
    const deleteItem: FqMenuItem = new FqMenuItem();
    deleteItem.label = '删除';
    deleteItem.icon = $r('sys.symbol.trash');
    deleteItem.onAction = (): void => {
      this.confirmRemoveCustomColor(item.color);
    };
    items.push(deleteItem);
    FqMenu.open(this.getUIContext(), this.fontColorAnchorId(item.color), items);
  }

  /** 编辑自定义字色：以当前色与名称重开取色器，确认原地更新（hex 变更即替换键）。 */
  private editCustomFontColor(item: FqCustomColor): void {
    DialogManager.ShowCustomColorPicker(item.color,
      (result: FqCustomColorResult): void => {
        const updated: boolean = FqReaderStore.updateCustomFontColor(item.color, result.hex, result.name);
        this.customColors = FqReaderStore.getCustomFontColors();
        this.customColors = this.mergeLegacyColor(this.customColors, this.editorLightFontColor);
        this.customColors = this.mergeLegacyColor(this.customColors, this.editorDarkFontColor);
        if (updated && result.hex !== item.color
          && (this.editorLightFontColor === item.color || this.editorDarkFontColor === item.color)) {
          const normalized: string = fqNormalizeThemeFontColor(result.hex);
          if (normalized.length > 0) {
            if (this.editorLightFontColor === item.color) {
              this.applyFontColorTo(0, normalized);
            }
            if (this.editorDarkFontColor === item.color) {
              this.applyFontColorTo(1, normalized);
            }
          }
        }
      }, true, item.name);
  }

  /** 长按自定义字色菜单「删除」：确认弹窗删除（色板移除落盘；当前选中/主题已用色保持不变，重新打开并入逻辑保证仍可见）。 */
  private confirmRemoveCustomColor(color: string): void {
    DialogManager.ShowConfirm('删除自定义字色', `将删除自定义字色 ${color}，删除后不可恢复`, '删除', (): void => {
      FqReaderStore.removeCustomFontColor(color);
      const next: FqCustomColor[] = [];
      for (const item of this.customColors) {
        if (item.color !== color) {
          next.push(item);
        }
      }
      this.customColors = next;
    });
  }

  /** 字色列表滚到当前选中项（空=默认；预设色按档位；自定义色按色板下标；未命中不动）。 */
  private scrollToColorSelection(): void {
    const color: string = this.curFontColor();
    let index: number = 0;
    if (color.length > 0) {
      const presetPos: number = FQ_EDITOR_FONT_COLORS.indexOf(color);
      if (presetPos >= 0) {
        index = 1 + presetPos;
      } else {
        let customPos: number = -1;
        for (let i: number = 0; i < this.customColors.length; i++) {
          if (this.customColors[i].color === color) {
            customPos = i;
            break;
          }
        }
        if (customPos < 0) {
          return;
        }
        index = 6 + customPos;
      }
    }
    this.colorScroller.scrollToIndex(index, false, ScrollAlign.AUTO);
  }

  /** 旧自定义字色并入色板（非预设、非重复时插最前，仅本次显示不落盘）。 */
  private mergeLegacyColor(colors: FqCustomColor[], color: string): FqCustomColor[] {
    const normalized: string = fqNormalizeThemeFontColor(color);
    if (normalized.length === 0 || FQ_EDITOR_FONT_COLORS.indexOf(normalized) >= 0) {
      return colors;
    }
    for (const item of colors) {
      if (item.color === normalized) {
        return colors;
      }
    }
    return [new FqCustomColor(normalized, '')].concat(colors);
  }

  /** 应用字色到指定模式，并同步编辑弹窗静态值。 */
  private applyFontColorTo(mode: number, color: string): void {
    if (mode === 0) {
      this.editorLightFontColor = color;
      DialogManager.readerThemeLightFontColor = color;
    } else {
      this.editorDarkFontColor = color;
      DialogManager.readerThemeDarkFontColor = color;
    }
  }

  /** 应用当前编辑字色（共用设置时双模式同写）。 */
  private applyCurFontColor(color: string): void {
    for (const mode of this.editModes()) {
      this.applyFontColorTo(mode, color);
    }
  }

  /** 应用字号到指定模式，并同步编辑弹窗静态值。 */
  private applyFontSizeTo(mode: number, size: number): void {
    if (mode === 0) {
      this.editorLightFontSize = size;
      DialogManager.readerThemeLightFontSize = size;
    } else {
      this.editorDarkFontSize = size;
      DialogManager.readerThemeDarkFontSize = size;
    }
  }

  /** 应用当前编辑字号（共用设置时双模式同写）。 */
  private applyCurFontSize(size: number): void {
    for (const mode of this.editModes()) {
      this.applyFontSizeTo(mode, size);
    }
  }

  private stepCurFontSize(delta: number): void {
    const base: number = this.curFontSize() > 0 ? this.curFontSize()
      : FqReaderStore.getSettings().fontSize;
    this.applyCurFontSize(Math.min(32, Math.max(12, base + delta)));
  }

  /** 应用字体档位/自定义字体 id/系统字体族名三件套到指定模式，并同步编辑弹窗静态值。 */
  private applyFontStateTo(mode: number, fontIndex: number, customFontId: string,
    systemFontFamily: string): void {
    if (mode === 0) {
      this.editorLightFontIndex = fontIndex;
      this.editorLightCustomFontId = customFontId;
      this.editorLightSystemFontFamily = systemFontFamily;
      DialogManager.readerThemeLightFontIndex = fontIndex;
      DialogManager.readerThemeLightCustomFontId = customFontId;
      DialogManager.readerThemeLightSystemFontFamily = systemFontFamily;
    } else {
      this.editorDarkFontIndex = fontIndex;
      this.editorDarkCustomFontId = customFontId;
      this.editorDarkSystemFontFamily = systemFontFamily;
      DialogManager.readerThemeDarkFontIndex = fontIndex;
      DialogManager.readerThemeDarkCustomFontId = customFontId;
      DialogManager.readerThemeDarkSystemFontFamily = systemFontFamily;
    }
  }

  /** 应用当前编辑字体档位（共用设置时双模式同写）。 */
  private applyCurFontIndex(index: number): void {
    for (const mode of this.editModes()) {
      this.applyFontStateTo(mode, index,
        mode === 0 ? this.editorLightCustomFontId : this.editorDarkCustomFontId,
        mode === 0 ? this.editorLightSystemFontFamily : this.editorDarkSystemFontFamily);
    }
  }

  /** 选中自定义字体：档位固定 3，同时记录字体 id（两个不同自定义字体需可区分）。 */
  private applyCurCustomFont(fontId: string): void {
    for (const mode of this.editModes()) {
      this.applyFontStateTo(mode, 3, fontId,
        mode === 0 ? this.editorLightSystemFontFamily : this.editorDarkSystemFontFamily);
    }
  }

  /** 选中系统字体族（档位固定 4，按模式记录族名）。 */
  private applyCurSystemFont(family: string): void {
    const clean: string = family.trim().substring(0, 64);
    for (const mode of this.editModes()) {
      this.applyFontStateTo(mode, 4,
        mode === 0 ? this.editorLightCustomFontId : this.editorDarkCustomFontId, clean);
    }
  }

  /** 字体行「添加」：文档选择器选 ttf/otf/ttc → 拷入 Download/包名/fonts/ →
   *  新增条目并选中（与阅读设置字体导入同链路）。 */
  private async pickCustomFont(): Promise<void> {
    const context: common.Context = getContext(this);
    const docPicker: picker.DocumentViewPicker = new picker.DocumentViewPicker(context);
    let uris: string[] = [];
    try {
      uris = await docPicker.select({
        maxSelectNumber: 1,
        fileSuffixFilters: ['ttf', 'otf', 'ttc'],
      });
    } catch (error) {
      return;
    }
    if (uris.length === 0) {
      return;
    }
    const fileName: string = fqEditorFileNameFromUri(uris[0]).replace(/[\\/:*?"<>|]/g, ' ').trim();
    if (fileName.length === 0) {
      promptAction.showToast({ message: '导入字体失败' });
      return;
    }
    try {
      const dir: string = await fqEnsureDownloadSubdir(context, 'fonts');
      const dst: string = `${dir}/${fileName}`;
      if (fqEditorFileExists(dst)) {
        fqEditorDeleteFileQuietly(dst);
      }
      await fileIo.copyFile(new fileUri.FileUri(uris[0]).path, dst);
    } catch (error) {
      promptAction.showToast({ message: '导入字体失败' });
      return;
    }
    const name: string = fileName.replace(/\.(ttf|otf|ttc)$/i, '');
    const entry: FqCustomReaderFont | null = FqReaderStore.addCustomFont(name, fileName);
    if (entry === null) {
      promptAction.showToast({ message: '导入字体失败' });
      return;
    }
    this.customFonts = FqReaderStore.getSettings().customFonts;
    this.applyCurCustomFont(entry.id);
  }

  /** 长按自定义字体：确认后删除字体文件与条目（草稿正引用该字体时回退跟随全局）。 */
  private confirmRemoveCustomFont(font: FqCustomReaderFont): void {
    DialogManager.ShowConfirm('删除自定义字体', `将删除「${font.name}」字体文件与条目，删除后不可恢复`,
      '删除', (): void => {
        void this.performRemoveCustomFont(font.id);
      });
  }

  /** 自定义字体删除执行：删 Download 文件与条目（主题内引用由 Store 统一清理）。 */
  private async performRemoveCustomFont(id: string): Promise<void> {
    const font: FqCustomReaderFont | null = FqReaderStore.fontById(id);
    if (font !== null) {
      try {
        const dir: string = await fqEnsureDownloadSubdir(getContext(this), 'fonts');
        fqEditorDeleteFileQuietly(`${dir}/${font.fileName}`);
      } catch (error) {
        // 目录不可用仅跳过文件删除
      }
    }
    if (!FqReaderStore.removeCustomFont(id)) {
      return;
    }
    this.customFonts = FqReaderStore.getSettings().customFonts;
    if (this.curFontIndex() === 3 && this.curCustomFontId() === id) {
      // 草稿正引用被删字体：回退跟随全局（清档位与字体 id，保留族名）
      for (const mode of this.editModes()) {
        this.applyFontStateTo(mode, -1, '',
          mode === 0 ? this.editorLightSystemFontFamily : this.editorDarkSystemFontFamily);
      }
    }
  }

  /** 应用行距到指定模式，并同步编辑弹窗静态值。 */
  private applyLineHeightTo(mode: number, value: number): void {
    if (mode === 0) {
      this.editorLightLineHeight = value;
      DialogManager.readerThemeLightLineHeight = value;
    } else {
      this.editorDarkLineHeight = value;
      DialogManager.readerThemeDarkLineHeight = value;
    }
  }

  /** 应用当前编辑行距（共用设置时双模式同写）。 */
  private applyCurLineHeight(value: number): void {
    for (const mode of this.editModes()) {
      this.applyLineHeightTo(mode, value);
    }
  }

  private stepCurLineHeight(delta: number): void {
    const base: number = this.curLineHeight() > 0 ? this.curLineHeight()
      : FqReaderStore.getSettings().lineHeight;
    this.applyCurLineHeight(Math.min(2.6, Math.max(1.2, Math.round((base + delta) * 10) / 10)));
  }

  /** 当前模式眉页偏移覆盖值与开关。 */
  private curHeaderOffset(): number {
    return this.editorMode === 0 ? this.editorLightHeaderOffset : this.editorDarkHeaderOffset;
  }

  private curHeaderOffsetOn(): boolean {
    return this.editorMode === 0 ? this.editorLightHeaderOffsetOn : this.editorDarkHeaderOffsetOn;
  }

  private curFooterOffset(): number {
    return this.editorMode === 0 ? this.editorLightFooterOffset : this.editorDarkFooterOffset;
  }

  private curFooterOffsetOn(): boolean {
    return this.editorMode === 0 ? this.editorLightFooterOffsetOn : this.editorDarkFooterOffsetOn;
  }

  private curSideAvoid(): number {
    return this.editorMode === 0 ? this.editorLightSideAvoid : this.editorDarkSideAvoid;
  }

  private curSideAvoidOn(): boolean {
    return this.editorMode === 0 ? this.editorLightSideAvoidOn : this.editorDarkSideAvoidOn;
  }

  /** 眉页偏移应用到指定模式（同步编辑弹窗静态值）。 */
  private applyHeaderOffsetTo(mode: number, value: number, on: boolean): void {
    if (mode === 0) {
      this.editorLightHeaderOffset = value;
      this.editorLightHeaderOffsetOn = on;
      DialogManager.readerThemeLightHeaderOffset = value;
      DialogManager.readerThemeLightHeaderOffsetOn = on;
    } else {
      this.editorDarkHeaderOffset = value;
      this.editorDarkHeaderOffsetOn = on;
      DialogManager.readerThemeDarkHeaderOffset = value;
      DialogManager.readerThemeDarkHeaderOffsetOn = on;
    }
  }

  private applyCurHeaderOffset(value: number, on: boolean): void {
    for (const mode of this.editModes()) {
      this.applyHeaderOffsetTo(mode, value, on);
    }
  }

  private applyFooterOffsetTo(mode: number, value: number, on: boolean): void {
    if (mode === 0) {
      this.editorLightFooterOffset = value;
      this.editorLightFooterOffsetOn = on;
      DialogManager.readerThemeLightFooterOffset = value;
      DialogManager.readerThemeLightFooterOffsetOn = on;
    } else {
      this.editorDarkFooterOffset = value;
      this.editorDarkFooterOffsetOn = on;
      DialogManager.readerThemeDarkFooterOffset = value;
      DialogManager.readerThemeDarkFooterOffsetOn = on;
    }
  }

  private applyCurFooterOffset(value: number, on: boolean): void {
    for (const mode of this.editModes()) {
      this.applyFooterOffsetTo(mode, value, on);
    }
  }

  private applySideAvoidTo(mode: number, value: number, on: boolean): void {
    if (mode === 0) {
      this.editorLightSideAvoid = value;
      this.editorLightSideAvoidOn = on;
      DialogManager.readerThemeLightSideAvoid = value;
      DialogManager.readerThemeLightSideAvoidOn = on;
    } else {
      this.editorDarkSideAvoid = value;
      this.editorDarkSideAvoidOn = on;
      DialogManager.readerThemeDarkSideAvoid = value;
      DialogManager.readerThemeDarkSideAvoidOn = on;
    }
  }

  private applyCurSideAvoid(value: number, on: boolean): void {
    for (const mode of this.editModes()) {
      this.applySideAvoidTo(mode, value, on);
    }
  }

  /** 当前模式对话高亮配置。 */
  private curDialogue(): FqThemeDialogueConfig {
    return this.editorMode === 0 ? this.lightDialogue : this.darkDialogue;
  }

  /** 当前模式已自定义且形式未全关（「高亮对话颜色」行显示条件；全关 = 该主题关闭高亮）。 */
  private curDialogueColorRowOn(): boolean {
    const cfg: FqThemeDialogueConfig = this.curDialogue();
    return cfg.override && (cfg.bgOn || cfg.underlineOn || cfg.fontColorOn);
  }

  /** 形式值 chip 高亮（已自定义且有任一形式开启）。 */
  private editorDialogueFormsOn(): boolean {
    return this.curDialogueColorRowOn();
  }

  /** 形式文案拼接：已开形式名以「 + 」拼接，全关「关闭」。 */
  private dialogueFormsTextOf(cfg: FqThemeDialogueConfig): string {
    if (!cfg.bgOn && !cfg.underlineOn && !cfg.fontColorOn) {
      return '关闭';
    }
    const parts: string[] = [];
    if (cfg.bgOn) {
      parts.push('底色');
    }
    if (cfg.underlineOn) {
      parts.push('下划线');
    }
    if (cfg.fontColorOn) {
      parts.push('字色');
    }
    return parts.join(' + ');
  }

  /** 形式值 chip 文案：跟随显示「跟随」（与菜单「跟随」项同步），已自定义显示已选形式，全关「关闭」。 */
  private editorDialogueFormsLabel(): string {
    const cfg: FqThemeDialogueConfig = this.curDialogue();
    if (!cfg.override) {
      return '跟随';
    }
    return this.dialogueFormsTextOf(cfg);
  }

  /** 应用对话高亮配置到指定模式（整实例克隆重赋值驱动 V2 刷新），同步编辑弹窗静态值。 */
  private updateDialogueTo(mode: number, cfg: FqThemeDialogueConfig): void {
    const clean: FqThemeDialogueConfig = cfg.clone();
    if (mode === 0) {
      this.lightDialogue = clean;
      DialogManager.readerThemeLightDialogue = clean.clone();
    } else {
      this.darkDialogue = clean;
      DialogManager.readerThemeDarkDialogue = clean.clone();
    }
  }

  /** 应用当前编辑对话高亮配置（共用设置时双模式同写）。 */
  private updateCurDialogue(cfg: FqThemeDialogueConfig): void {
    for (const mode of this.editModes()) {
      this.updateDialogueTo(mode, cfg);
    }
  }

  /** 回退跟随全局阅读设置（override=false）。 */
  private applyCurDialogueFollow(): void {
    this.updateCurDialogue(new FqThemeDialogueConfig());
  }

  /** 应用当前模式对话高亮形式（三开关；开启任一即视为已自定义）。 */
  private applyCurDialogueForms(bgOn: boolean, underlineOn: boolean, fontColorOn: boolean): void {
    const next: FqThemeDialogueConfig = this.curDialogue().clone();
    next.override = true;
    next.bgOn = bgOn;
    next.underlineOn = underlineOn;
    next.fontColorOn = fontColorOn;
    this.updateCurDialogue(next);
  }

  /** 切换当前模式下划线线型。 */
  private applyCurDialogueUnderlineStyle(style: number): void {
    const next: FqThemeDialogueConfig = this.curDialogue().clone();
    next.override = true;
    next.underlineStyle = style;
    this.updateCurDialogue(next);
  }

  /** 打开「高亮对话形式」多级菜单：跟随 / 关闭 / 底色 / 下划线（子菜单：关闭 + 五种线型）/ 字色。
   *  跟随、关闭为单选（与形式项互斥带尾勾；跟随时颜色行不显示）；三个形式项为开关，
   *  跟随态点任一形式 = 按全局阅读设置种子后强制开启该形式。 */
  private openThemeDialogueFormsMenu(): void {
    const cfg: FqThemeDialogueConfig = this.curDialogue().clone();
    const following: boolean = !cfg.override;
    const items: FqMenuItem[] = [];
    const followItem: FqMenuItem = new FqMenuItem();
    followItem.label = '跟随';
    if (following) {
      followItem.endIcon = $r('sys.symbol.checkmark');
    }
    followItem.onAction = (): void => {
      this.applyCurDialogueFollow();
    };
    items.push(followItem);
    const offItem: FqMenuItem = new FqMenuItem();
    offItem.label = '关闭';
    if (!following && !cfg.bgOn && !cfg.underlineOn && !cfg.fontColorOn) {
      offItem.endIcon = $r('sys.symbol.checkmark');
    }
    offItem.onAction = (): void => {
      this.applyCurDialogueForms(false, false, false);
    };
    items.push(offItem);
    const bgItem: FqMenuItem = new FqMenuItem();
    bgItem.label = '底色';
    if (!following && cfg.bgOn) {
      bgItem.endIcon = $r('sys.symbol.checkmark');
    }
    bgItem.onAction = (): void => {
      if (following) {
        this.startCustomFromFollow(true, false, false);
      } else {
        this.applyCurDialogueForms(!cfg.bgOn, cfg.underlineOn, cfg.fontColorOn);
      }
    };
    items.push(bgItem);
    const ulItem: FqMenuItem = new FqMenuItem();
    ulItem.label = '下划线';
    if (!following && cfg.underlineOn) {
      ulItem.endIcon = $r('sys.symbol.checkmark');
    }
    const ulOffItem: FqMenuItem = new FqMenuItem();
    ulOffItem.label = '关闭';
    if (!following && !cfg.underlineOn) {
      ulOffItem.endIcon = $r('sys.symbol.checkmark');
    }
    ulOffItem.onAction = (): void => {
      if (following) {
        this.startCustomFromFollow(false, false, false);
      } else {
        this.applyCurDialogueForms(cfg.bgOn, false, cfg.fontColorOn);
      }
    };
    ulItem.subItems.push(ulOffItem);
    for (let index: number = 0; index < FQ_DIALOGUE_DECORATION_STYLE_LABELS.length; index++) {
      const styleItem: FqMenuItem = new FqMenuItem();
      styleItem.label = FQ_DIALOGUE_DECORATION_STYLE_LABELS[index];
      if (!following && cfg.underlineOn && cfg.underlineStyle === index) {
        styleItem.endIcon = $r('sys.symbol.checkmark');
      }
      const picked: number = index;
      styleItem.onAction = (): void => {
        if (following) {
          this.startCustomFromFollow(false, true, false);
          this.applyCurDialogueUnderlineStyle(picked);
        } else {
          this.applyCurDialogueUnderlineStyle(picked);
          this.applyCurDialogueForms(cfg.bgOn, true, cfg.fontColorOn);
        }
      };
      ulItem.subItems.push(styleItem);
    }
    items.push(ulItem);
    const fcItem: FqMenuItem = new FqMenuItem();
    fcItem.label = '字色';
    if (!following && cfg.fontColorOn) {
      fcItem.endIcon = $r('sys.symbol.checkmark');
    }
    fcItem.onAction = (): void => {
      if (following) {
        this.startCustomFromFollow(false, false, true);
      } else {
        this.applyCurDialogueForms(cfg.bgOn, cfg.underlineOn, !cfg.fontColorOn);
      }
    };
    items.push(fcItem);
    FqMenu.open(this.getUIContext(), FQ_EDITOR_DIALOGUE_FORMS_ANCHOR_ID, items);
  }

  /** 跟随态点任一高亮形式：按全局阅读设置种子（未选形式沿用全局）后强制开启所选形式。 */
  private startCustomFromFollow(bgOn: boolean, underlineOn: boolean, fontColorOn: boolean): void {
    const settings = FqReaderStore.getSettings();
    const next: FqThemeDialogueConfig = new FqThemeDialogueConfig();
    next.override = true;
    next.bgOn = bgOn || settings.dialogueBgOn;
    next.underlineOn = underlineOn || settings.dialogueUnderlineOn;
    next.fontColorOn = fontColorOn || settings.dialogueFontColorOn;
    next.underlineStyle = settings.dialogueUnderlineStyle;
    next.color = settings.dialogueHighlightColor;
    this.updateCurDialogue(next);
  }

  /** 当前模式对话高亮自定义选色：取色器初始值为当前色（无当前色给预设首色），名称模式开启。 */
  private openThemeDialogueColorPicker(): void {
    const cfg: FqThemeDialogueConfig = this.curDialogue();
    DialogManager.ShowCustomColorPicker(
      cfg.color.length > 0 ? cfg.color : FQ_DIALOGUE_COLORS[0],
      (result: FqCustomColorResult): void => {
        this.confirmPickedDialogueColor(result.hex, result.name);
      }, true);
  }

  /** 取色确认：规范化后与预设同色不进色板；新色入板（持久保留）并选中。 */
  private confirmPickedDialogueColor(hex: string, name: string): void {
    const normalized: string = fqNormalizeDialogueColor(hex);
    if (normalized.length === 0) {
      return;
    }
    if (FQ_DIALOGUE_COLORS.indexOf(normalized) < 0) {
      FqReaderStore.addCustomDialogueColor(normalized, name);
      this.customDialogueColors = FqReaderStore.getCustomDialogueColors();
    }
    this.applyCurDialogueColor(normalized);
  }

  /** 应用当前模式对话高亮颜色。 */
  private applyCurDialogueColor(color: string): void {
    const next: FqThemeDialogueConfig = this.curDialogue().clone();
    next.override = true;
    next.color = color;
    this.updateCurDialogue(next);
  }

  /** 自定义对话色条目菜单锚点 id。 */
  private dialogueColorAnchorId(color: string): string {
    return `rte_dialogue_color_${color}`;
  }

  /** 长按自定义对话色卡：FqMenu 菜单（编辑 / 删除）。 */
  private openDialogueColorMenu(item: FqCustomColor): void {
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
    FqMenu.open(this.getUIContext(), this.dialogueColorAnchorId(item.color), items);
  }

  /** 编辑自定义对话色：以当前色与名称重开取色器，确认原地更新（hex 变更即替换键）。 */
  private editDialogueColor(item: FqCustomColor): void {
    DialogManager.ShowCustomColorPicker(item.color,
      (result: FqCustomColorResult): void => {
        const updated: boolean = FqReaderStore.updateCustomDialogueColor(item.color, result.hex, result.name);
        this.customDialogueColors = FqReaderStore.getCustomDialogueColors();
        if (updated && this.curDialogue().color === item.color && result.hex !== item.color) {
          this.applyCurDialogueColor(result.hex);
        }
      }, true, item.name);
  }

  /** 长按自定义对话色卡菜单「删除」：确认后从色板移除（不自动消失）；移除的是当前色则清空高亮色。 */
  private confirmRemoveDialogueColor(color: string): void {
    DialogManager.ShowConfirm('移除自定义颜色', '从色卡中移除该颜色', '移除', (): void => {
      FqReaderStore.removeCustomDialogueColor(color);
      this.customDialogueColors = FqReaderStore.getCustomDialogueColors();
      if (this.curDialogue().color === color) {
        this.applyCurDialogueColor('');
      }
    });
  }
}
