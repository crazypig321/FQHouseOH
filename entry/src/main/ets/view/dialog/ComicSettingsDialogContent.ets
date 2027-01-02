/**
 * 「漫画设置」弹窗内容（经 utils/DialogUtils 的 DialogManager.OpenDialog('漫画设置') 打开，
 * 由宿主页 CustomContentDialog 装配：无标题无按钮仅内容区，悬于工具条上方居中）：
 * 翻页方式（仿真/覆盖/上下）+ 音量键翻页开关 + 屏幕区域点击翻页功能菜单三行；
 * 当前值经 @Param 注入、变更经 @Event 回调宿主页；
 * 配色跟随系统深浅色（弹窗卡片为系统色）。
 */
import { themeUtils } from '../../utils/ThemeUtils';
import { appState } from '../../entryability/AppState';
import { DialogManager } from '../../utils/DialogUtils';
import { FqMenu, FqMenuItem } from '../CommonMenu';
import { FQ_TAP_PAGING_LABELS } from './ReaderSettingsDialogContent';

/** 漫画翻页模式标签（下标与 comicFlipIndex 对应）。 */
export const FQ_COMIC_FLIP_LABELS: string[] = ['仿真', '覆盖', '上下'];

/** 「屏幕区域点击翻页功能」菜单锚点 id（FqMenu 在该 chip 下方打开）。 */
const FQ_COMIC_TAP_PAGING_ANCHOR_ID: string = 'fq_comic_tap_paging_anchor';

/** 漫画屏幕方向菜单锚点 id。 */
const FQ_COMIC_ORIENTATION_ANCHOR_ID: string = 'fq_comic_orientation_anchor';

/** 漫画屏幕方向标签（下标与 comicScreenOrientation 对应）。 */
export const FQ_COMIC_ORIENTATION_LABELS: string[] = ['跟随系统', '竖屏', '横屏'];

@ComponentV2
export struct ComicSettingsDialogContent {
  @Param comicFlipIndex: number = 0;
  /** 音量键翻页开关（与小说阅读共用 FqReaderStore 全局设置；分页模式拦截音量上/下）。 */
  @Param volumeKeyPaging: boolean = false;
  /** 屏幕区域点击翻页模式（与小说阅读共用；0 右翻页 / 1 左翻页 / 2 智感握姿随握持手）。 */
  @Param tapPagingMode: number = 0;
  /** 漫画屏幕方向（0 跟随系统 / 1 竖屏 / 2 横屏）。 */
  @Param screenOrientation: number = 0;
  /** 翻页模式是否显示眉页眉脚（默认显示；关闭 = 区高清零、图片沉浸全屏）。 */
  @Param showHeaderFooter: boolean = true;
  /** 漫画眉页上下偏移（vp，-20~20，正值向下）。 */
  @Param headerOffsetVp: number = 0;
  /** 漫画眉脚上下偏移（vp，-20~20，正值向下）。 */
  @Param footerOffsetVp: number = 0;
  /** 超分能力是否可用（false 时隐藏「超分增强」行，用户无感降级）。 */
  @Param srSupported: boolean = false;
  /** 漫画翻页模式超分增强开关。 */
  @Param srEnabled: boolean = false;
  @Event flipChange: (index: number) => void = (_index: number): void => {};
  @Event volumeKeyPagingChange: (on: boolean) => void = (_on: boolean): void => {};
  @Event tapPagingModeChange: (mode: number) => void = (_mode: number): void => {};
  @Event screenOrientationChange: (mode: number) => void = (_mode: number): void => {};
  /** 切换是否显示眉页眉脚。 */
  @Event showHeaderFooterChange: (show: boolean) => void = (_show: boolean): void => {};
  /** 调整眉页/眉脚上下偏移（vp，-20~20）。 */
  @Event pageLayoutChange: (headerOffsetVp: number, footerOffsetVp: number) => void =
    (_headerOffsetVp: number, _footerOffsetVp: number): void => {};
  /** 切换超分增强开关。 */
  @Event srEnabledChange: (on: boolean) => void = (_on: boolean): void => {};

  /** 「屏幕方向」行说明文案（按当前档位）。 */
  private orientationDesc(): string {
    if (this.screenOrientation === 1) {
      return '固定竖屏显示';
    }
    if (this.screenOrientation === 2) {
      return '左右横屏自动旋转，受系统旋转锁定控制';
    }
    return '四向自动旋转，跟随系统旋转锁定';
  }

  /** 打开「屏幕方向」菜单：跟随系统 / 竖屏 / 横屏；选中项带尾勾。 */
  private openOrientationMenu(): void {
    const items: FqMenuItem[] = [];
    for (let mode: number = 0; mode < FQ_COMIC_ORIENTATION_LABELS.length; mode++) {
      const item: FqMenuItem = new FqMenuItem();
      item.label = FQ_COMIC_ORIENTATION_LABELS[mode];
      if (this.screenOrientation === mode) {
        item.endIcon = $r('sys.symbol.checkmark');
      }
      const picked: number = mode;
      item.onAction = (): void => {
        this.screenOrientationChange(picked);
      };
      items.push(item);
    }
    FqMenu.open(this.getUIContext(), FQ_COMIC_ORIENTATION_ANCHOR_ID, items);
  }

  /** 眉页/眉脚偏移显示文案（带符号 + vp 单位）。 */
  private offsetLabel(value: number): string {
    const rounded: number = Math.round(value);
    return `${rounded > 0 ? '+' : ''}${rounded}vp`;
  }

  /** 点击眉页位置值：输入精确数值（-20~20，超出钳制）。 */
  private editHeaderOffset(): void {
    DialogManager.InputNumberField('眉页位置', `${Math.round(this.headerOffsetVp)}`, '输入 -20~20 的数字',
      '范围 -20~20，正值向下靠近正文', -20, 20, (value: number): void => {
        this.pageLayoutChange(value, this.footerOffsetVp);
      });
  }

  /** 点击眉脚位置值：输入精确数值（-20~20，超出钳制）。 */
  private editFooterOffset(): void {
    DialogManager.InputNumberField('眉脚位置', `${Math.round(this.footerOffsetVp)}`, '输入 -20~20 的数字',
      '范围 -20~20，正值向下靠近底部', -20, 20, (value: number): void => {
        this.pageLayoutChange(this.headerOffsetVp, value);
      });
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
    FqMenu.open(this.getUIContext(), FQ_COMIC_TAP_PAGING_ANCHOR_ID, items);
  }

  build() {
    Column({ space: 16 }) {
      Row({ space: 12 }) {
        Text('翻页')
          .fontSize(14)
          .fontColor(themeUtils.textColor)
          .width(36)
        ForEach(FQ_COMIC_FLIP_LABELS, (label: string, index: number) => {
          Text(label)
            .fontSize(12)
            .fontColor(this.comicFlipIndex === index ? '#FFFFFF' : themeUtils.textColor)
            .backgroundColor(this.comicFlipIndex === index ? appState.accentColor : 'transparent')
            .borderRadius(13)
            .padding({ left: 12, right: 12, top: 6, bottom: 6 })
            .onClick((): void => {
              this.flipChange(index);
            })
        }, (label: string): string => label)
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)

      Row({ space: 12 }) {
        Text('翻页')
          .fontSize(14)
          .fontColor(themeUtils.textColor)
          .width(36)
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
        .id(FQ_COMIC_TAP_PAGING_ANCHOR_ID)
        .onClick((): void => {
          this.openTapPagingMenu();
        })
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)

      Row({ space: 12 }) {
        Text('屏幕方向')
          .fontSize(14)
          .fontColor(themeUtils.textColor)
        Text(this.orientationDesc())
          .fontSize(12)
          .fontColor(themeUtils.terTextColor)
          .layoutWeight(1)
          .maxLines(2)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Row({ space: 2 }) {
          Text(FQ_COMIC_ORIENTATION_LABELS[this.screenOrientation])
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
        .id(FQ_COMIC_ORIENTATION_ANCHOR_ID)
        .onClick((): void => {
          this.openOrientationMenu();
        })
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)

      Row({ space: 12 }) {
        Text('显示眉页眉脚')
          .fontSize(14)
          .fontColor(themeUtils.textColor)
        Text('关闭后翻页模式沉浸全屏（上下滚动模式无眉页眉脚）')
          .fontSize(12)
          .fontColor(themeUtils.terTextColor)
          .layoutWeight(1)
          .maxLines(2)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Toggle({ type: ToggleType.Switch, isOn: this.showHeaderFooter })
          .selectedColor(appState.accentColor)
          .switchPointColor(Color.White)
          .onChange((isOn: boolean): void => {
            this.showHeaderFooterChange(isOn);
          })
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)

      if (this.srSupported) {
        Row({ space: 12 }) {
          Text('超分增强')
            .fontSize(14)
            .fontColor(themeUtils.textColor)
          Text('翻页模式 AI 重建更清晰；滚动模式不生效，首次每页约 1-2 秒')
            .fontSize(12)
            .fontColor(themeUtils.terTextColor)
            .layoutWeight(1)
            .maxLines(2)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
          Toggle({ type: ToggleType.Switch, isOn: this.srEnabled })
            .selectedColor(appState.accentColor)
            .switchPointColor(Color.White)
            .onChange((isOn: boolean): void => {
              this.srEnabledChange(isOn);
            })
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)
      }

      Row({ space: 12 }) {
        Text('眉页位置')
          .fontSize(14)
          .fontColor(themeUtils.textColor)
        Text('正值向下靠近正文')
          .fontSize(12)
          .fontColor(themeUtils.terTextColor)
          .layoutWeight(1)
          .maxLines(2)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Row({ space: 2 }) {
          Text(this.offsetLabel(this.headerOffsetVp))
            .fontSize(12)
            .fontColor(themeUtils.textColor)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
        // 数值 chip 对齐小说设置弹窗：灰色背景 + 正文色；主题色仅用于点击后弹出菜单的组件
        .backgroundColor($r('app.color.reader_chip_bg'))
        .borderRadius(13)
        .padding({ left: 12, right: 12, top: 6, bottom: 6 })
        .constraintSize({ maxWidth: 150 })
        .onClick((): void => {
          this.editHeaderOffset();
        })
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)

      Row({ space: 12 }) {
        Text('眉脚位置')
          .fontSize(14)
          .fontColor(themeUtils.textColor)
        Text('正值向下靠近底部')
          .fontSize(12)
          .fontColor(themeUtils.terTextColor)
          .layoutWeight(1)
          .maxLines(2)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Row({ space: 2 }) {
          Text(this.offsetLabel(this.footerOffsetVp))
            .fontSize(12)
            .fontColor(themeUtils.textColor)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
        // 数值 chip 对齐小说设置弹窗：灰色背景 + 正文色；主题色仅用于点击后弹出菜单的组件
        .backgroundColor($r('app.color.reader_chip_bg'))
        .borderRadius(13)
        .padding({ left: 12, right: 12, top: 6, bottom: 6 })
        .constraintSize({ maxWidth: 150 })
        .onClick((): void => {
          this.editFooterOffset();
        })
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
    }
    .width('100%')
  }
}
