/**
 * 免责声明弹窗内容（Index 首次启动弹窗 + 关于页免责声明 sheet 共用文案）：
 * 五条编号条款，List 渲染（FQ_DISCLAIMER_PARAGRAPHS 单一数据源）。
 */

@ComponentV2
export struct DisclaimerDialogContent {
  build() {
    List({ space: 10 }) {
      ForEach(FQ_DISCLAIMER_PARAGRAPHS, (paragraph: string) => {
        ListItem() {
          Text(paragraph)
            .fontSize(13.5)
            .fontColor($r('sys.color.font_secondary'))
            .lineHeight(21)
            .width('100%')
        }
      }, (paragraph: string) => paragraph)
    }
    .width('100%')
    .constraintSize({ maxHeight: 340 })
    .scrollBar(BarState.Off)
    .edgeEffect(EdgeEffect.Spring)
  }
}

/** 免责声明条款（首次启动弹窗与关于页 sheet 共用，改动两处同步生效）。 */
export const FQ_DISCLAIMER_PARAGRAPHS: string[] = [
  '1. 本应用仅供个人学习、研究和技术交流使用，严禁用于任何商业用途或违法用途。',
  '2. 应用内的书籍、短剧、漫剧、漫画、听书等内容均来自第三方网络接口聚合，本应用不存储、不制作、不修改、不传播任何内容。',
  '3. 用户使用本应用所产生的一切行为及其后果，均由用户自行承担，与开发者无关。',
  '4. 若本应用侵犯了任何第三方权益，请通过原项目仓库 Issue 联系处理，收到反馈后将及时移除相关内容。',
  '5. 使用本应用即表示你已阅读并同意以上条款；请遵守你所在地区的相关法律法规。',
];
