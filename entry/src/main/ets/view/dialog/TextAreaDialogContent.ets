/** 「多行文本输入」弹窗内容：通用多行文本域（书源粘贴导入等大段 JSON 输入）。 */

import { DialogManager } from '../../utils/DialogUtils';

@ComponentV2
export struct TextAreaDialogContent {
  build() {
    Column({ space: 8 }) {
      if (DialogManager.multiTextInputShowName) {
        TextInput({ text: DialogManager.multiTextInputName,
          placeholder: 'AI规则名称（留空自动命名）' })
          .width('100%')
          .height(42)
          .fontSize(14)
          .fontColor($r('sys.color.font_primary'))
          .placeholderColor($r('sys.color.font_tertiary'))
          .placeholderFont({ size: 13 })
          .backgroundColor($r('sys.color.comp_background_tertiary'))
          .borderRadius(10)
          .padding({ left: 10, right: 10 })
          .maxLength(40)
          .onChange((value: string): void => {
            DialogManager.multiTextInputName = value;
          })
      }
      TextArea({ text: DialogManager.multiTextInputValue,
        placeholder: DialogManager.multiTextInputPlaceholder })
        .width('100%')
        .height(200)
        .fontSize(14)
        .fontColor($r('sys.color.font_primary'))
        .placeholderColor($r('sys.color.font_tertiary'))
        .placeholderFont({ size: 13 })
        .backgroundColor($r('sys.color.comp_background_tertiary'))
        .borderRadius(10)
        .padding(10)
        .maxLength(DialogManager.multiTextInputMaxLength)
        .showCounter(true)
        .onChange((value: string): void => {
          DialogManager.multiTextInputValue = value;
        })
      if (DialogManager.multiTextInputHint.length > 0) {
        Text(DialogManager.multiTextInputHint)
          .fontSize(11)
          .fontColor($r('sys.color.font_tertiary'))
          .width('100%')
      }
    }
  }
}
