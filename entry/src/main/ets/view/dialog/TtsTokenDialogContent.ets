/** 「TTS引擎密钥」弹窗内容：输入引擎声明的 API 密钥（长按引擎「填写密钥」）。 */

import { DialogManager } from '../../utils/DialogUtils';

@ComponentV2
export struct TtsTokenDialogContent {
  build() {
    Column({ space: 8 }) {
      TextInput({ text: DialogManager.ttsTokenValue,
        placeholder: '粘贴或输入密钥' })
        .width('100%')
        .fontSize(14)
        .fontColor($r('sys.color.font_primary'))
        .placeholderColor($r('sys.color.font_tertiary'))
        .backgroundColor($r('sys.color.comp_background_tertiary'))
        .borderRadius(10)
        .padding(10)
        .maxLength(512)
        .onChange((value: string): void => {
          DialogManager.ttsTokenValue = value;
        })
      if (DialogManager.ttsTokenLabel.length > 0) {
        Text(DialogManager.ttsTokenLabel)
          .fontSize(11)
          .fontColor($r('sys.color.font_tertiary'))
          .width('100%')
      }
      Text('密钥保存在本机引擎配置中，合成时注入引擎声明的请求头；保存空内容可清除已填密钥')
        .fontSize(11)
        .fontColor($r('sys.color.font_tertiary'))
        .width('100%')
    }
  }
}
