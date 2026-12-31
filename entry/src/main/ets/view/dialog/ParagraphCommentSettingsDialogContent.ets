/**
 * 「段评设置」二级弹窗内容（经 DialogManager.OpenDialog('段评设置') 打开，宿主页 centerDialog 装配）：
 * 是否开启段评 + 选择段评颜色（跟随字色/墨色灰阶预设/自定义色）+ 选择段评样式（圆角/方形/胶囊/五角星/心形/六边形，图标见 rawfile bubble 系列）；
 * 变更即生效（经 @Event 回调设置总线 → 阅读页更新并持久化），点「完成」/外部关闭弹窗回到阅读设置。
 */
import { appState } from '../../entryability/AppState';
import {
  FqCustomColor,
  FqReaderStore,
  FQ_PARAGRAPH_COMMENT_COLORS,
  FQ_PARAGRAPH_COMMENT_COLOR_LABELS,
  FQ_PARAGRAPH_COMMENT_STYLE_LABELS,
} from '../../core/FqReaderStore';
import { themeUtils } from '../../utils/ThemeUtils';
import { DialogManager, FqCustomColorResult } from '../../utils/DialogUtils';
import { FqMenu, FqMenuItem } from '../CommonMenu';
import { fqBubbleIcon, fqParagraphCommentColorFilter } from '../../utils/FqBubbleIcon';

@ComponentV2
export struct ParagraphCommentSettingsDialogContent {
  /** 段评显示开关（关闭后不显示段评气泡与计数）。 */
  @Param commentEnabled: boolean = true;
  /** 段评气泡颜色（空 = 跟随正文文字色；#RRGGBB / #AARRGGBB）。 */
  @Param commentColor: string = '';
  /** 段评气泡样式（0 圆角 / 1 方形 / 2 胶囊 / 3 五角星 / 4 心形 / 5 六边形）。 */
  @Param commentStyle: number = 0;
  @Event commentEnabledChange: (on: boolean) => void = (_on: boolean): void => {};
  @Event commentColorChange: (color: string) => void = (_color: string): void => {};
  @Event commentStyleChange: (style: number) => void = (_style: number): void => {};

  /** 自定义段评色板（独立于对话高亮色板，弹窗打开时读入）。 */
  @Local customColors: FqCustomColor[] = [];
  /** 弹窗内本地状态：点击即更新，保证选中态与下方样式预览颜色实时联动（不依赖父级 @Param 回传时序）。 */
  @Local localEnabled: boolean = true;
  @Local localColor: string = '';
  @Local localStyle: number = 0;

  aboutToAppear(): void {
    this.localEnabled = this.commentEnabled;
    this.localColor = this.commentColor;
    this.localStyle = this.commentStyle;
    this.customColors = FqReaderStore.getCustomParagraphColors();
  }

  /** 当前颜色文案（跟随字色 / 预设色名 / 自定义）。 */
  private commentColorLabel(): string {
    if (this.localColor.length === 0) {
      return '跟随字色';
    }
    const upper: string = this.localColor.toUpperCase();
    for (let i: number = 0; i < FQ_PARAGRAPH_COMMENT_COLORS.length; i++) {
      if (FQ_PARAGRAPH_COMMENT_COLORS[i].toUpperCase() === upper) {
        return FQ_PARAGRAPH_COMMENT_COLOR_LABELS[i];
      }
    }
    return '自定义';
  }

  /** 当前样式文案（越界回退首项）。 */
  private commentStyleLabel(): string {
    if (this.localStyle >= 0 && this.localStyle < FQ_PARAGRAPH_COMMENT_STYLE_LABELS.length) {
      return FQ_PARAGRAPH_COMMENT_STYLE_LABELS[this.localStyle];
    }
    return FQ_PARAGRAPH_COMMENT_STYLE_LABELS[0];
  }

  /** 是否选中某颜色（大小写不敏感比较）。 */
  private colorSelected(color: string): boolean {
    return this.localColor.length > 0 && this.localColor.toUpperCase() === color.toUpperCase();
  }

  /** 自定义色板条目菜单锚点 id（按颜色区分）。 */
  private customColorAnchorId(color: string): string {
    return `pcs_custom_color_${color}`;
  }

  /** 打开自定义选色器（初始值为当前色，无当前色给预设首色），名称模式开启，确认入板并选中。 */
  private openCommentColorPicker(): void {
    DialogManager.ShowCustomColorPicker(
      this.localColor.length > 0 ? this.localColor : FQ_PARAGRAPH_COMMENT_COLORS[0],
      (result: FqCustomColorResult): void => {
        this.addPickedCommentColor(result.hex, result.name);
      }, true);
  }

  /** 取色确认：与预设同色不进色板；新色入板并选中。 */
  private addPickedCommentColor(hex: string, name: string): void {
    if (FQ_PARAGRAPH_COMMENT_COLORS.indexOf(hex) < 0) {
      FqReaderStore.addCustomParagraphColor(hex, name);
      this.customColors = FqReaderStore.getCustomParagraphColors();
    }
    this.localColor = hex;
    this.commentColorChange(hex);
  }

  /** 长按自定义色卡：FqMenu 菜单（编辑 / 删除）。 */
  private openCustomColorMenu(item: FqCustomColor): void {
    const items: FqMenuItem[] = [];
    const editItem: FqMenuItem = new FqMenuItem();
    editItem.label = '编辑';
    editItem.onAction = (): void => {
      this.editCommentColor(item);
    };
    items.push(editItem);
    const deleteItem: FqMenuItem = new FqMenuItem();
    deleteItem.label = '删除';
    deleteItem.icon = $r('sys.symbol.trash');
    deleteItem.onAction = (): void => {
      this.confirmRemoveCommentColor(item.color);
    };
    items.push(deleteItem);
    FqMenu.open(this.getUIContext(), this.customColorAnchorId(item.color), items);
  }

  /** 编辑自定义色：以当前色与名称重开取色器，确认原地更新（hex 变更即替换键）。 */
  private editCommentColor(item: FqCustomColor): void {
    DialogManager.ShowCustomColorPicker(item.color,
      (result: FqCustomColorResult): void => {
        const updated: boolean = FqReaderStore.updateCustomParagraphColor(item.color, result.hex, result.name);
        this.customColors = FqReaderStore.getCustomParagraphColors();
        if (updated && this.colorSelected(item.color) && result.hex !== item.color) {
          this.localColor = result.hex;
          this.commentColorChange(result.hex);
        }
      }, true, item.name);
  }

  /** 长按自定义色卡菜单「删除」：确认后从色板移除；移除的是当前色则回到跟随字色。 */
  private confirmRemoveCommentColor(color: string): void {
    DialogManager.ShowConfirm('移除自定义颜色', '从色卡中移除该颜色', '移除', (): void => {
      FqReaderStore.removeCustomParagraphColor(color);
      this.customColors = FqReaderStore.getCustomParagraphColors();
      if (this.colorSelected(color)) {
        this.localColor = '';
        this.commentColorChange('');
      }
    });
  }

  /** 样式预览下标数组（每次渲染新建，配合含颜色的 ForEach key 强制重建预览项，确保 ImageSpan 着色随颜色更新）。 */
  private stylePreviewIndices(): number[] {
    const arr: number[] = [];
    for (let i: number = 0; i < FQ_PARAGRAPH_COMMENT_STYLE_LABELS.length; i++) {
      arr.push(i);
    }
    return arr;
  }

  build() {
    Column({ space: 14 }) {
      Row({ space: 12 }) {
        Column({ space: 2 }) {
          Text('开启段评')
            .fontSize(14)
            .fontColor(themeUtils.textColor)
          Text(this.localEnabled ? '显示段评气泡与评论数' : '不显示段评气泡与评论数')
            .fontSize(11)
            .fontColor(themeUtils.terTextColor)
        }
        .layoutWeight(1)
        .alignItems(HorizontalAlign.Start)
        Toggle({ type: ToggleType.Switch, isOn: this.localEnabled })
          .selectedColor(appState.accentColor)
          .switchPointColor(Color.White)
          .onChange((isOn: boolean): void => {
            this.localEnabled = isOn;
            this.commentEnabledChange(isOn);
          })
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)

      Divider()
        .color($r('sys.color.comp_divider'))

      Column({ space: 8 }) {
        Row() {
          Text('段评颜色')
            .fontSize(14)
            .fontColor(themeUtils.textColor)
          Blank()
          Text(this.commentColorLabel())
            .fontSize(12)
            .fontColor(themeUtils.terTextColor)
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)
        Row({ space: 10 }) {
          Column({ space: 3 }) {
            Column() {
              SymbolGlyph($r('sys.symbol.textformat'))
                .fontSize(13)
                .fontColor([themeUtils.textColor])
            }
            .width(24)
            .height(24)
            .borderRadius(12)
            .backgroundColor($r('app.color.reader_chip_bg'))
            .border({
              width: this.localColor.length === 0 ? 2 : 1,
              color: this.localColor.length === 0 ? appState.accentColor : themeUtils.terTextColor,
            })
            .justifyContent(FlexAlign.Center)
            Text('跟随字色')
              .fontSize(9)
              .fontColor(themeUtils.textColor)
              .opacity(this.localColor.length === 0 ? 1 : 0.6)
          }
          .alignItems(HorizontalAlign.Center)
          .onClick((): void => {
            this.localColor = '';
            this.commentColorChange('');
          })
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
            this.openCommentColorPicker();
          })
          List({ space: 10 }) {
            ForEach(FQ_PARAGRAPH_COMMENT_COLORS, (value: string, index: number) => {
              ListItem() {
                Column({ space: 3 }) {
                  Column()
                    .width(24)
                    .height(24)
                    .borderRadius(12)
                    .backgroundColor(value)
                    .border({
                      width: this.colorSelected(value) ? 2 : 1,
                      color: this.colorSelected(value) ? appState.accentColor : themeUtils.terTextColor,
                    })
                  Text(FQ_PARAGRAPH_COMMENT_COLOR_LABELS[index])
                    .fontSize(9)
                    .fontColor(themeUtils.textColor)
                    .opacity(this.colorSelected(value) ? 1 : 0.6)
                }
                .alignItems(HorizontalAlign.Center)
                .onClick((): void => {
                  this.localColor = value;
                  this.commentColorChange(value);
                })
              }
            }, (value: string): string => `pcolor_${value}`)
            ForEach(this.customColors, (item: FqCustomColor) => {
              ListItem() {
                Column({ space: 3 }) {
                  Column()
                    .width(24)
                    .height(24)
                    .borderRadius(12)
                    .backgroundColor(item.color)
                    .border({
                      width: this.colorSelected(item.color) ? 2 : 1,
                      color: this.colorSelected(item.color) ? appState.accentColor : themeUtils.terTextColor,
                    })
                  Text(item.name.length > 0 ? item.name : '自定义')
                    .fontSize(9)
                    .fontColor(themeUtils.textColor)
                    .opacity(this.colorSelected(item.color) ? 1 : 0.6)
                    .maxLines(1)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })
                }
                .alignItems(HorizontalAlign.Center)
                .id(this.customColorAnchorId(item.color))
                .onClick((): void => {
                  this.localColor = item.color;
                  this.commentColorChange(item.color);
                })
                .gesture(LongPressGesture()
                  .onAction((): void => {
                    this.openCustomColorMenu(item);
                  }))
              }
            }, (item: FqCustomColor): string => `pcc_${item.color}_${item.name}`)
          }
          .listDirection(Axis.Horizontal)
          .layoutWeight(1)
          .height(46)
          .scrollBar(BarState.Off)
          .edgeEffect(EdgeEffect.Spring)
          .alignListItem(ListItemAlign.Center)
        }
        .width('100%')
        .height(46)
        .alignItems(VerticalAlign.Center)
      }
      .width('100%')
      .alignItems(HorizontalAlign.Start)

      Column({ space: 8 }) {
        Row() {
          Text('段评样式')
            .fontSize(14)
            .fontColor(themeUtils.textColor)
          Blank()
          Text(this.commentStyleLabel())
            .fontSize(12)
            .fontColor(themeUtils.terTextColor)
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)
        List({ space: 10 }) {
          ForEach(this.stylePreviewIndices(), (index: number) => {
            ListItem() {
              Column({ space: 4 }) {
                // 参考正文气泡渲染：ImageSpan + colorFilter 着色，随 localColor 重建实时变色
                Text() {
                  ImageSpan(fqBubbleIcon(8, index))
                    .width(28)
                    .height(28)
                    .supportSvg2(true)
                    .colorFilter(fqParagraphCommentColorFilter(this.localColor, themeUtils.textColor))
                }
                .height(28)
                .fontSize(0)
                Text(FQ_PARAGRAPH_COMMENT_STYLE_LABELS[index])
                  .fontSize(11)
                  .fontColor(this.localStyle === index ? appState.accentColor : themeUtils.textColor)
              }
              .padding({ left: 10, right: 10, top: 8, bottom: 8 })
              .backgroundColor($r('app.color.reader_chip_bg'))
              .borderRadius(12)
              .border({
                width: this.localStyle === index ? 2 : 1,
                color: this.localStyle === index ? appState.accentColor : themeUtils.terTextColor,
              })
              .alignItems(HorizontalAlign.Center)
              .onClick((): void => {
                this.localStyle = index;
                this.commentStyleChange(index);
              })
            }
          }, (index: number): string => `pstyle_${index}_${this.localColor}_${this.localStyle}`)
        }
        .listDirection(Axis.Horizontal)
        .width('100%')
        .height(66)
        .scrollBar(BarState.Off)
        .edgeEffect(EdgeEffect.Spring)
        .alignListItem(ListItemAlign.Center)
      }
      .width('100%')
      .alignItems(HorizontalAlign.Start)
    }
    .width('100%')
  }
}
