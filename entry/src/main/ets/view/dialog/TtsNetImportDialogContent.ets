/** 「TTS网络导入」弹窗内容：输入 httpTTS 引擎配置网址（JSON）。 */

import { DialogManager } from '../../utils/DialogUtils';

@ComponentV2
export struct TtsNetImportDialogContent {
  build() {
    Column({ space: 8 }) {
      TextInput({ text: DialogManager.ttsNetImportValue,
        placeholder: 'http(s)://…/engines.json' })
        .width('100%')
        .fontSize(14)
        .fontColor($r('sys.color.font_primary'))
        .placeholderColor($r('sys.color.font_tertiary'))
        .backgroundColor($r('sys.color.comp_background_tertiary'))
        .borderRadius(10)
        .padding(10)
        .maxLength(2000)
        .onChange((value: string): void => {
          DialogManager.ttsNetImportValue = value;
        })
      Text('输入引擎配置 JSON 的下载地址，点「下载」自动获取并导入（与开源阅读网络导入一致）')
        .fontSize(11)
        .fontColor($r('sys.color.font_tertiary'))
        .width('100%')
    }
  }
}
