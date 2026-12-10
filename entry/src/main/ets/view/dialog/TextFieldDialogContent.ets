/** 「文本输入」弹窗内容：通用单字段文本输入（AI 识别配置、方案/角色命名等）。 */

import { DialogManager } from '../../utils/DialogUtils';

@ComponentV2
export struct TextFieldDialogContent {
  build() {
    Column({ space: 8 }) {
      TextInput({ text: DialogManager.textInputValue,
        placeholder: DialogManager.textInputPlaceholder })
        .width('100%')
        .fontSize(14)
        .fontColor($r('sys.color.font_primary'))
        .placeholderColor($r('sys.color.font_tertiary'))
        .backgroundColor($r('sys.color.comp_background_tertiary'))
        .borderRadius(10)
        .padding(10)
        .maxLength(512)
        .onChange((value: string): void => {
          DialogManager.textInputValue = value;
        })
      if (DialogManager.textInputHint.length > 0) {
        Text(DialogManager.textInputHint)
          .fontSize(11)
          .fontColor($r('sys.color.font_tertiary'))
          .width('100%')
      }
    }
  }
}
