/**
 * 「书源使用说明」弹窗内容（首次进入 Legado 书源管理页自动弹出；
 * FQ_LEGADO_SOURCES_INTRO_PARAGRAPHS 单一数据源，List 渲染）。
 */

@ComponentV2
export struct LegadoSourcesIntroContent {
  build() {
    List({ space: 10 }) {
      ForEach(FQ_LEGADO_SOURCES_INTRO_PARAGRAPHS, (paragraph: string) => {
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

/** 书源使用说明条款（首进弹窗展示）。 */
export const FQ_LEGADO_SOURCES_INTRO_PARAGRAPHS: string[] = [
  '1. 书源为「阅读」（Legado）社区格式的第三方网络书源，本应用不内置任何书源，请自行导入。',
  '2. 点击右上角 + 可通过「网络导入 / 粘贴导入 / 文件导入」三种方式导入书源，导入后默认启用。',
  '3. 点击书源行进入该书源的发现页浏览选书；长按书源行可启用/停用、查看 JSON 或删除。',
  '4. 通过右上角菜单进入批量模式，可对多个书源转移分组、导出、启用、停用或删除；分组条可按分组筛选书源。',
  '5. 已启用的书源会出现在发现页的「书源」选择列表中；书源内容来自第三方网络接口，仅供个人学习交流使用。',
];
