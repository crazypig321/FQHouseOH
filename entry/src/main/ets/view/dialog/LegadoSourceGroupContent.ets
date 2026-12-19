/**
 * 「书源分组」弹窗内容（书源管理页分组条「分组」筛选 / 批量「转移分组」/
 * 更多菜单「分组操作」选组 → DialogManager.ShowLegadoSourceGroups 打开，
 * 由宿主页 Index 的 CustomContentDialog 装配）：
 * 三列词网格，首项为空分组项（「全部」筛选 /「清除分组」转移，语义由 emptyLabel
 * 决定，emptyLabel 为空串时不渲染——重命名/删除分组选组无空分组语义），
 * 其后为各分组词；选中项主题色白字；点词即选并关弹窗（回调携带分组名，空串 = 空分组项）。
 */

import { DialogManager } from '../../utils/DialogUtils';
import { appState } from '../../entryability/AppState';

/** 分组筛选「未分组」哨兵（与 LegadoSourcesPage 一致；仅筛选弹窗传入，显示为「未分组」）。 */
const FQ_LEGADO_FILTER_UNGROUPED: string = '__ungrouped__';

@ComponentV2
export struct LegadoSourceGroupContent {
  build() {
    Grid() {
      if (DialogManager.legadoGroupEmptyLabel.length > 0) {
        GridItem() {
          this.GroupChip(DialogManager.legadoGroupEmptyLabel, '')
        }
      }
      ForEach(DialogManager.legadoGroupEntries, (group: string) => {
        GridItem() {
          this.GroupChip(group === FQ_LEGADO_FILTER_UNGROUPED ? '未分组' : group, group)
        }
      }, (group: string): string => group)
    }
    .columnsTemplate('1fr 1fr 1fr')
    .width('100%')
    .constraintSize({ maxHeight: 380 })
    .columnsGap(10)
    .rowsGap(10)
    .scrollBar(BarState.Off)
    .edgeEffect(EdgeEffect.Spring)
    .padding({ left: 4, right: 4, top: 4, bottom: 4 })
  }

  /** 分组词 chip（选中主题色白字，未选主色文本；点选回调分组名并关弹窗）。 */
  @Builder
  private GroupChip(label: string, group: string) {
    Text(label)
      .fontSize(13)
      .fontWeight(DialogManager.legadoGroupCurrent === group ? 600 : 400)
      .fontColor(DialogManager.legadoGroupCurrent === group
        ? Color.White : $r('sys.color.font_primary'))
      .textAlign(TextAlign.Center)
      .maxLines(1)
      .textOverflow({ overflow: TextOverflow.Ellipsis })
      .width('100%')
      .constraintSize({ minHeight: 34 })
      .padding({ left: 4, right: 4, top: 8, bottom: 8 })
      .borderRadius(10)
      .backgroundColor(DialogManager.legadoGroupCurrent === group
        ? appState.accentColor : $r('sys.color.comp_background_tertiary'))
      .onClick((): void => {
        DialogManager.PickLegadoSourceGroup(group);
      })
  }
}
