/** 「TTS引擎导入」弹窗内容：粘贴/输入 httpTTS 引擎 JSON 的多行文本域。 */

import { DialogManager } from '../../utils/DialogUtils';

/** 未输入时的示例配置（legado httpTTS 最小格式 + 常用扩展字段）。 */
const FQ_TTS_IMPORT_EXAMPLE: string =
  '{\n'
  + '  "name": "示例引擎",\n'
  + '  "url": "http://192.168.1.10:8080/tts?text={{speakText}}&rate={{speedRate}}",\n'
  + '  "format": "mp3",\n'
  + '  "maxChars": 500\n'
  + '}';

@ComponentV2
export struct TtsImportDialogContent {
  build() {
    Column({ space: 8 }) {
      TextArea({ text: DialogManager.ttsImportValue,
        placeholder: FQ_TTS_IMPORT_EXAMPLE })
        .width('100%')
        .height(170)
        .fontSize(14)
        .fontColor($r('sys.color.font_primary'))
        .placeholderColor($r('sys.color.font_tertiary'))
        .placeholderFont({ size: 13 })
        .backgroundColor($r('sys.color.comp_background_tertiary'))
        .borderRadius(10)
        .padding(10)
        .maxLength(20000)
        .showCounter(true)
        .onChange((value: string): void => {
          DialogManager.ttsImportValue = value;
        })
      Text('上方灰字为示例配置；url 中 {{speakText}} 替换为分段正文、{{speedRate}} 为当前语速。复制好配置后长按输入框粘贴，也可参照示例手动填写')
        .fontSize(11)
        .fontColor($r('sys.color.font_tertiary'))
        .width('100%')
    }
  }
}
