/**
 * 正文替换规则编辑半模态（正文规则页右上角添加 / 长按编辑）：
 * 匹配内容 / 替换为 / 正则开关 / 生效范围（全局或本书）。
 * 小标题与「选项」分区一致（无额外卡片底色），输入组件自带底色与圆角；
 * 保存回调交给页面调用 FqReplaceRules.add / update。
 */

import { appState } from '../../entryability/AppState';
import { CommonSheet } from './CommonSheet';

@ComponentV2
export struct FqReplaceRuleEditorSheet {
  /** 当前书 id（阅读页进入时带入；空串仅可建全局规则）。 */
  @Param bookId: string = '';
  @Param bookTitle: string = '';
  /** 编辑模式（初值来自已有规则）。 */
  @Param isEdit: boolean = false;
  @Param initPattern: string = '';
  @Param initReplacement: string = '';
  @Param initRegex: boolean = false;
  @Param initScopeBook: boolean = false;
  @Param onSave: (pattern: string, replacement: string, isRegex: boolean, bookId: string) => void =
    (_pattern: string, _replacement: string, _isRegex: boolean, _bookId: string): void => {
    };
  @Param onCancel: () => void = (): void => {
  };

  @Local editPattern: string = '';
  @Local editReplacement: string = '';
  @Local editRegex: boolean = false;
  /** 仅本书生效（bookId 为空时恒为 false）。 */
  @Local scopeBook: boolean = false;

  aboutToAppear(): void {
    this.applyInitValues();
  }

  /** 外部初值变化（同一 sheet 实例复用于不同选中文本/规则）时同步到编辑字段。 */
  @Monitor('initPattern', 'initReplacement', 'initRegex', 'initScopeBook', 'isEdit')
  onInitValuesChanged(): void {
    this.applyInitValues();
  }

  private applyInitValues(): void {
    this.editPattern = this.initPattern;
    this.editReplacement = this.initReplacement;
    this.editRegex = this.initRegex;
    this.scopeBook = this.initScopeBook && this.bookId.length > 0;
  }

  build() {
    CommonSheet({
      sheetTitle: this.isEdit ? '编辑正文替换规则' : '添加正文替换规则',
      sheetSubtitle: '对阅读正文按规则替换；正则需符合标准语法',
      showClose: true,
      closeClick: (): void => {
        this.onCancel();
      },
    }) {
      Column({ space: 12 }) {
        List({ space: 12 }) {
          ListItem() {
            Column({ space: 8 }) {
              this.SectionHeader('匹配内容')
              TextArea({ text: this.editPattern, placeholder: '需要替换的文字或正则表达式' })
                .width('100%')
                .height(96)
                .fontSize(16)
                .placeholderFont({ size: 14 })
                .placeholderColor($r('sys.color.font_tertiary'))
                .backgroundColor($r('sys.color.comp_background_tertiary'))
                .borderRadius(10)
                .onChange((value: string): void => {
                  this.editPattern = value;
                })
            }
            .width('100%')
          }
          ListItem() {
            Column({ space: 8 }) {
              this.SectionHeader('替换为')
              TextArea({ text: this.editReplacement, placeholder: '留空表示删除匹配到的内容' })
                .width('100%')
                .height(76)
                .fontSize(16)
                .placeholderFont({ size: 14 })
                .placeholderColor($r('sys.color.font_tertiary'))
                .backgroundColor($r('sys.color.comp_background_tertiary'))
                .borderRadius(10)
                .onChange((value: string): void => {
                  this.editReplacement = value;
                })
            }
            .width('100%')
          }
          ListItem() {
            Column({ space: 8 }) {
              this.SectionHeader('选项')
              Column() {
                Row({ space: 12 }) {
                  Column({ space: 3 }) {
                    Text('正则表达式')
                      .fontSize(14)
                      .fontColor($r('sys.color.font_primary'))
                    Text('按标准正则语法匹配（区分大小写）')
                      .fontSize(11.5)
                      .fontColor($r('sys.color.font_secondary'))
                  }
                  .alignItems(HorizontalAlign.Start)
                  .layoutWeight(1)
                  Toggle({ type: ToggleType.Switch, isOn: this.editRegex })
                    .selectedColor(appState.accentColor)
                    .onChange((isOn: boolean): void => {
                      this.editRegex = isOn;
                    })
                }
                .width('100%')
                .padding({ left: 14, right: 14, top: 12, bottom: 12 })
                .alignItems(VerticalAlign.Center)

                if (this.bookId.length > 0) {
                  Divider()
                    .strokeWidth(0.6)
                    .color($r('sys.color.comp_divider'))
                    .margin({ left: 14, right: 14 })
                  Row({ space: 8 }) {
                    Text('生效范围')
                      .fontSize(14)
                      .fontColor($r('sys.color.font_primary'))
                      .width(80)
                    Row({ space: 8 }) {
                      Text('全局')
                        .fontSize(12.5)
                        .fontWeight(this.scopeBook ? FontWeight.Normal : FontWeight.Medium)
                        .fontColor(this.scopeBook ? $r('sys.color.font_primary') : Color.White)
                        .padding({ left: 12, right: 12, top: 5, bottom: 5 })
                        .borderRadius(13)
                        .backgroundColor(this.scopeBook
                          ? $r('sys.color.comp_background_tertiary') : appState.accentColor)
                        .onClick((): void => {
                          this.scopeBook = false;
                        })
                      Text('本书')
                        .fontSize(12.5)
                        .fontWeight(this.scopeBook ? FontWeight.Medium : FontWeight.Normal)
                        .fontColor(this.scopeBook ? Color.White : $r('sys.color.font_primary'))
                        .padding({ left: 12, right: 12, top: 5, bottom: 5 })
                        .borderRadius(13)
                        .backgroundColor(this.scopeBook
                          ? appState.accentColor : $r('sys.color.comp_background_tertiary'))
                        .onClick((): void => {
                          this.scopeBook = true;
                        })
                    }
                    .layoutWeight(1).justifyContent(FlexAlign.End)
                  }
                  .width('100%')
                  .padding({ left: 14, right: 14, top: 12, bottom: 12 })
                  .alignItems(VerticalAlign.Center)
                }
              }
              .width('100%')
              .borderRadius(16)
              .backgroundColor($r('sys.color.comp_background_list_card'))
            }
            .width('100%')
          }
          if (this.bookId.length > 0 && this.bookTitle.length > 0) {
            ListItem() {
              Text(`「本书」范围仅对《${this.bookTitle}》生效`)
                .fontSize(11.5)
                .fontColor($r('sys.color.font_tertiary'))
                .width('100%')
                .textAlign(TextAlign.Center)
            }
          }
        }
        .width('100%')
        .layoutWeight(1)
        .padding({ left: 16, right: 16 })
        .scrollBar(BarState.Off)
        .edgeEffect(EdgeEffect.Spring)

        Row({ space: 10 }) {
          Button('取消')
            .layoutWeight(1)
            .height(42)
            .fontSize(14)
            .borderRadius(21)
            .backgroundColor($r('sys.color.comp_background_tertiary'))
            .fontColor($r('sys.color.font_primary'))
            .onClick((): void => {
              this.onCancel();
            })
          Button('保存')
            .layoutWeight(1)
            .height(42)
            .fontSize(14)
            .fontWeight(FontWeight.Medium)
            .borderRadius(21)
            .backgroundColor(appState.accentColor)
            .fontColor(Color.White)
            .onClick((): void => {
              this.save();
            })
        }
        .width('100%')
        .padding({
          left: 16,
          right: 16,
          top: 4,
          bottom: appState.bottomRect > 0 ? appState.bottomRect : 16,
        })
      }
      .width('100%')
      .height('100%')
    }
  }

  @Builder
  private SectionHeader(title: string) {
    Row({ space: 8 }) {
      Column()
        .width(3.5)
        .height(15)
        .borderRadius(2)
        .backgroundColor(appState.accentColor)
      Text(title)
        .fontSize(15)
        .fontWeight(FontWeight.Bold)
        .fontColor($r('sys.color.font_primary'))
    }
    .width('100%')
    .padding({ left: 4 })
  }

  private save(): void {
    const pattern: string = this.editPattern.trim();
    if (pattern.length === 0) {
      this.getUIContext().getPromptAction().showToast({ message: '请填写匹配内容', duration: 1500 });
      return;
    }
    this.onSave(pattern, this.editReplacement, this.editRegex,
      this.scopeBook && this.bookId.length > 0 ? this.bookId : '');
  }
}
