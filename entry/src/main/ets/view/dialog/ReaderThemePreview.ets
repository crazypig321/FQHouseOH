/**
 * 自定义主题阅读效果预览（编辑弹窗内小卡片 + bindContentCover 全屏整页预览共用）：
 * 纯展示组件，最终生效的背景（图片/纯色）、字色、字号、行距、字体、对话高亮、
 * 眉页/眉脚上下偏移与左右避让均由编辑弹窗解析后传入；
 * 整页预览复刻阅读页槽位三区（眉页章节名 / 正文多段含对话高亮 / 眉脚时钟电量进度），
 * 全屏时顶部提供深浅模式切换与退出按钮（返回键经宿主 bindContentCover onWillDismiss 处理）。
 */
import { appState } from '../../entryability/AppState';
import { FQ_DIALOGUE_DECORATION_STYLES, fqSemiDialogueColor } from '../../core/FqReaderStore';

@ComponentV2
export struct ReaderThemePreview {
  /** 是否全屏整页预览（false = 编辑弹窗内卡片）。 */
  @Param fullScreen: boolean = false;
  /** 当前模式（0 浅色 / 1 深色；全屏预览模式切换高亮用）。 */
  @Param previewMode: number = 0;
  /** 背景色（未设背景色已由编辑弹窗回退模式默认色）。 */
  @Param bgColor: string = '#F6F4EF';
  /** 背景图资源地址（file://，空 = 纯色）。 */
  @Param bgImage: string = '';
  /** 正文字色（已回退默认色）。 */
  @Param fontColor: string = '#1F2329';
  /** 正文字号（最终生效值，fp）。 */
  @Param fontSize: number = 19;
  /** 行距倍数（最终生效值）。 */
  @Param lineHeight: number = 1.9;
  /** 正文字体族名（空 = 系统默认）。 */
  @Param fontFamily: string = '';
  /** 对话高亮生效开关。 */
  @Param dialogueOn: boolean = false;
  @Param dialogueBgOn: boolean = true;
  @Param dialogueUnderlineOn: boolean = false;
  @Param dialogueFontColorOn: boolean = false;
  @Param dialogueUnderlineStyle: number = 0;
  @Param dialogueColor: string = '';
  /** 眉页上下偏移（vp，正值向下）。 */
  @Param headerOffsetVp: number = 0;
  /** 眉脚上下偏移（vp，正值向下）。 */
  @Param footerOffsetVp: number = 0;
  /** 正文左右避让距离（vp，叠加基础边距）。 */
  @Param sideAvoidVp: number = 0;
  /** 生效参数说明文案（字号/行距/字体最终值）。 */
  @Param paramsLabel: string = '';
  /** 内部内容显隐（编辑弹窗在 300ms 转场完成后才置 true：转场期间只渲染背景层，
   *  共享元素动画每帧只动一个纯色/图片矩形，消除内容重排带来的顿感）。 */
  @Param innerVisible: boolean = true;
  /** 全屏模式切换（0 浅色 / 1 深色）。 */
  @Event onModeChange: (mode: number) => void = (_mode: number): void => {};
  /** 全屏退出按钮。 */
  @Event onExit: () => void = (): void => {};

  /** 眉页区高（vp）：全屏对齐阅读页避让计算（固定基准，偏移走 translate），卡片取紧凑值。 */
  private headerZoneVp(): number {
    if (this.fullScreen) {
      return Math.max(appState.maxTopRect, 32) + 22;
    }
    return 46;
  }

  /** 眉脚区高（vp）：全屏对齐阅读页避让计算（固定基准，偏移走 translate），卡片取紧凑值。 */
  private footerZoneVp(): number {
    if (this.fullScreen) {
      return appState.bottomRect + 15;
    }
    return 38;
  }

  /** 基础左右边距 + 避让距离（vp）。 */
  private sidePaddingVp(): number {
    return (this.fullScreen ? 20 : 14) + this.sideAvoidVp;
  }

  /** 行高（fp）：字号 × 行距取一位小数（同阅读页）。 */
  private lineHeightFp(): number {
    return Math.round(this.fontSize * this.lineHeight * 10) / 10;
  }

  /** 段间距（vp）：同阅读页 max(6, 字号 × 0.5 取整)。 */
  private paraGapVp(): number {
    return Math.max(6, Math.round(this.fontSize * 0.5));
  }

  /** 眉页/眉脚文字字号（fp）：全屏对齐阅读页，卡片紧凑。 */
  private zoneFontFp(): number {
    return this.fullScreen ? 14 : 10;
  }

  /** 眉脚进度/时间字号（fp）。 */
  private zoneSmallFp(): number {
    return this.fullScreen ? 12 : 9;
  }

  /** 对话行字色。 */
  private dialogueFontColor(): string {
    return this.dialogueOn && this.dialogueFontColorOn ? this.dialogueColor : this.fontColor;
  }

  /** 对话行底色。 */
  private dialogueBgColor(): string {
    return this.dialogueOn && this.dialogueBgOn ? fqSemiDialogueColor(this.dialogueColor) : 'transparent';
  }

  /** 对话行下划线装饰。 */
  private dialogueDecoration(): DecorationStyleInterface {
    if (this.dialogueOn && this.dialogueUnderlineOn) {
      const styleIndex: number = this.dialogueUnderlineStyle >= 0
        && this.dialogueUnderlineStyle < FQ_DIALOGUE_DECORATION_STYLES.length
        ? this.dialogueUnderlineStyle : 0;
      return {
        type: TextDecorationType.Underline,
        color: this.dialogueColor,
        style: FQ_DIALOGUE_DECORATION_STYLES[styleIndex],
      };
    }
    return { type: TextDecorationType.None };
  }

  @Builder
  private headerView() {
    Row({ space: 5 }) {
      Text('第 1 章')
        .fontColor(this.fontColor)
        .fontSize(this.zoneFontFp())
        .opacity(0.5)
        .fontFamily(this.fontFamily)
        .maxLines(1)
      Text('暮色四合')
        .fontColor(this.fontColor)
        .fontSize(this.zoneFontFp())
        .opacity(0.5)
        .fontFamily(this.fontFamily)
        .maxLines(1)
        .layoutWeight(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
    }
    .width('100%')
    .alignItems(VerticalAlign.Center)
    .padding({ left: this.sidePaddingVp(), right: this.sidePaddingVp() })
  }

  @Builder
  private footerView() {
    Row({ space: 5 }) {
      Text('21:30')
        .fontColor(this.fontColor)
        .fontSize(this.zoneSmallFp())
        .opacity(0.5)
        .fontFamily(this.fontFamily)
      SymbolGlyph($r('sys.symbol.battery_75percent'))
        .fontSize(this.zoneFontFp())
        .fontColor([this.fontColor])
        .opacity(0.5)
      Blank()
      Text('12 / 345')
        .fontColor(this.fontColor)
        .fontSize(this.zoneSmallFp())
        .opacity(0.5)
        .fontFamily(this.fontFamily)
        .maxLines(1)
    }
    .width('100%')
    .alignItems(VerticalAlign.Center)
    .padding({ left: this.sidePaddingVp(), right: this.sidePaddingVp() })
  }

  @Builder
  private bodyView() {
    Column({ space: this.paraGapVp() }) {
      Text('暮色四合，远处的山峦渐渐隐入云雾之中，只剩下天边一抹淡淡的余晖。')
        .fontSize(this.fontSize)
        .fontColor(this.fontColor)
        .lineHeight(this.lineHeightFp())
        .fontFamily(this.fontFamily)
      Text('“你终于来了。”')
        .fontSize(this.fontSize)
        .fontColor(this.dialogueFontColor())
        .lineHeight(this.lineHeightFp())
        .fontFamily(this.fontFamily)
        .backgroundColor(this.dialogueBgColor())
        .decoration(this.dialogueDecoration())
      Text('她合上书页，轻轻叹了口气，屋子里安静得能听见窗外风拂过树梢的声音。')
        .fontSize(this.fontSize)
        .fontColor(this.fontColor)
        .lineHeight(this.lineHeightFp())
        .fontFamily(this.fontFamily)
      Text('“明天，我们还会再见的。”')
        .fontSize(this.fontSize)
        .fontColor(this.dialogueFontColor())
        .lineHeight(this.lineHeightFp())
        .fontFamily(this.fontFamily)
        .backgroundColor(this.dialogueBgColor())
        .decoration(this.dialogueDecoration())
      Text('窗外的风拂过树梢，带走了最后一点余温。')
        .fontSize(this.fontSize)
        .fontColor(this.fontColor)
        .lineHeight(this.lineHeightFp())
        .fontFamily(this.fontFamily)
      if (this.paramsLabel.length > 0) {
        Text(this.paramsLabel)
          .fontSize(this.fullScreen ? 11 : 9)
          .fontColor(this.fontColor)
          .opacity(0.55)
          .maxLines(2)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .margin({ top: 4 })
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .padding({ left: this.sidePaddingVp(), right: this.sidePaddingVp() })
  }

  /** 全屏顶部覆盖行：左侧深浅模式切换，右侧退出按钮。 */
  @Builder
  private overlayTop() {
    Row() {
      Row({ space: 2 }) {
        Text('浅色')
          .fontSize(12)
          .fontColor(this.previewMode === 0 ? '#FFFFFF' : 'rgba(255,255,255,0.75)')
          .backgroundColor(this.previewMode === 0 ? appState.accentColor : 'transparent')
          .borderRadius(12)
          .padding({ left: 12, right: 12, top: 5, bottom: 5 })
          .onClick((): void => {
            this.onModeChange(0);
          })
        Text('深色')
          .fontSize(12)
          .fontColor(this.previewMode === 1 ? '#FFFFFF' : 'rgba(255,255,255,0.75)')
          .backgroundColor(this.previewMode === 1 ? appState.accentColor : 'transparent')
          .borderRadius(12)
          .padding({ left: 12, right: 12, top: 5, bottom: 5 })
          .onClick((): void => {
            this.onModeChange(1);
          })
      }
      .backgroundColor('rgba(0,0,0,0.35)')
      .borderRadius(14)
      .padding(2)

      Blank()

      Row({ space: 3 }) {
        SymbolGlyph($r('sys.symbol.xmark'))
          .fontSize(12)
          .fontColor(['#FFFFFF'])
        Text('退出预览')
          .fontSize(12)
          .fontColor('#FFFFFF')
      }
      .backgroundColor('rgba(0,0,0,0.45)')
      .borderRadius(14)
      .padding({ left: 10, right: 12, top: 6, bottom: 6 })
      .onClick((): void => {
        this.onExit();
      })
    }
    .width('100%')
    .padding({
      left: 16,
      right: 16,
      top: this.fullScreen ? Math.max(appState.maxTopRect, 16) + 8 : 0,
    })
    .alignItems(VerticalAlign.Center)
  }

  build() {
    Stack({ alignContent: Alignment.TopStart }) {
      if (this.bgImage.length > 0) {
        Image(this.bgImage)
          .objectFit(ImageFit.Cover)
          .width('100%')
          .height('100%')
          // 按窗口尺寸降采样解码：大图不按原分辨率解码，消除全屏预览展开首帧的解码卡顿
          .sourceSize({ width: appState.windowWidthVp, height: appState.windowHeightVp })
          .draggable(false)
      }
      if (this.innerVisible) {
        Column() {
          if (this.fullScreen) {
            Column() {
              this.headerView()
            }
            .width('100%')
            .height(this.headerZoneVp())
            .justifyContent(FlexAlign.End)
            .translate({ y: this.headerOffsetVp })
          }

          Column() {
            this.bodyView()
          }
          .width('100%')
          .layoutWeight(1)
          .justifyContent(FlexAlign.Start)

          if (this.fullScreen) {
            Column() {
              this.footerView()
            }
            .width('100%')
            .height(this.footerZoneVp())
            .justifyContent(FlexAlign.Start)
            .translate({ y: this.footerOffsetVp })
          }
        }
        .width('100%')
        .height('100%')
        .transition(TransitionEffect.opacity(220))
      }

      if (this.fullScreen && this.innerVisible) {
        this.overlayTop()
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor(this.bgColor)
    .clip(true)
  }
}
