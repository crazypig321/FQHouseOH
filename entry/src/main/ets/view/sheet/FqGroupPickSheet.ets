/**
 * 公共「选分组」半模态 sheet（书架批量移入分组 + 加入书架选分组共用）：
 * - 分组列表（加锁角标 + 在架计数），点击行回调 pick 即完成选择；
 * - showUngrouped：顶部「不分组」行（加入书架单本流程）；showRemove：标题栏
 *   「移出分组」按钮（书架批量归组流程）；标题栏固定「+ 新建 / 关闭」；
 * - List 底部 contentEndOffset 避让底部安全区。
 */

import { appState } from '../../entryability/AppState';
import { FqShelfGroup, FqShelfGroupStore } from '../../core/FqShelfGroupStore';
import { FqShelfStore } from '../../core/FqShelfStore';
import { fqStoreBus, FqStoreBus } from '../../core/FqStoreBus';
import { CommonSheet } from './CommonSheet';

@ComponentV2
export struct FqGroupPickSheet {
  /** 标题（书架批量归组「移入分组」/ 加入书架「加入书架」）。 */
  @Param sheetTitle: string = '移入分组';
  /** 顶部是否显示「不分组」行（加入书架单本流程）。 */
  @Param showUngrouped: boolean = false;
  /** 标题栏是否显示「移出分组」按钮（书架批量归组流程）。 */
  @Param showRemove: boolean = false;
  /** 点击分组行（或不分组行，groupId=''）回调。 */
  @Event pick: (groupId: string, groupName: string) => void =
    (_groupId: string, _groupName: string): void => {};
  @Event removeClick: () => void = (): void => {};
  @Event addClick: () => void = (): void => {};
  @Event closeClick: () => void = (): void => {};
  /** store 版本总线（sheet 打开期间新建/删除分组后列表刷新）。 */
  @Local storeBus: FqStoreBus = fqStoreBus;

  /** 当前分组列表（读 @Trace 版本号建立依赖：分组增删改后刷新）。 */
  @Computed
  get groups(): FqShelfGroup[] {
    const version: number = this.storeBus.shelfGroupVersion;
    return version >= 0 ? FqShelfGroupStore.all() : [];
  }

  /** 分组内仍在书架的书数（'' = 未分组的书数，展示计数用）。 */
  private groupShelfCount(groupId: string): number {
    let count: number = 0;
    for (const entry of FqShelfStore.all()) {
      if (FqShelfGroupStore.groupOf(entry.id) === groupId) {
        count++;
      }
    }
    return count;
  }

  build() {
    CommonSheet({
      sheetTitle: this.sheetTitle,
      showAdd: true,
      addClick: (): void => {
        this.addClick();
      },
      showRemove: this.showRemove,
      removeClick: (): void => {
        this.removeClick();
      },
      showClose: true,
      closeClick: (): void => {
        this.closeClick();
      },
    }) {
      List() {
        if (this.showUngrouped) {
          ListItem() {
            Row() {
              Column({ space: 2 }) {
                Text('不分组')
                  .fontSize(15)
                  .fontColor($r('sys.color.font_primary'))
                  .maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                Text(`${this.groupShelfCount('')} 本`)
                  .fontSize(12)
                  .fontColor($r('sys.color.font_secondary'))
              }
              .layoutWeight(1)
              .alignItems(HorizontalAlign.Start)
            }
            .width('100%')
            .constraintSize({ minHeight: 52 })
            .padding({ top: 6, bottom: 6, left: 20, right: 20 })
            .onClick((): void => {
              this.pick('', '不分组');
            })
          }
        }

        ForEach(this.groups, (group: FqShelfGroup) => {
          ListItem() {
            Row() {
              Column({ space: 2 }) {
                Row({ space: 4 }) {
                  Text(group.name)
                    .fontSize(15)
                    .fontColor($r('sys.color.font_primary'))
                    .maxLines(1)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })
                  if (group.locked) {
                    SymbolGlyph($r('sys.symbol.lock'))
                      .fontSize(11)
                      .fontColor([$r('sys.color.icon_tertiary')])
                  }
                }
                Text(`${this.groupShelfCount(group.id)} 本`)
                  .fontSize(12)
                  .fontColor($r('sys.color.font_secondary'))
              }
              .layoutWeight(1)
              .alignItems(HorizontalAlign.Start)
            }
            .width('100%')
            .constraintSize({ minHeight: 52 })
            .padding({ top: 6, bottom: 6, left: 20, right: 20 })
            .onClick((): void => {
              this.pick(group.id, group.name);
            })
          }
        // key 含名称/加锁位：锁与重命名即时刷新（仅 id 相同会被 ForEach 复用旧行不重渲染）
        }, (group: FqShelfGroup): string => group.id + '_' + group.name + (group.locked ? '_1' : '_0'))

        if (this.groups.length === 0) {
          ListItem() {
            Text('还没有分组，点右上角 + 新建一个吧')
              .fontSize(13)
              .fontColor($r('sys.color.font_secondary'))
              .width('100%')
              .textAlign(TextAlign.Center)
              .padding({ top: 24, bottom: 24 })
          }
        }
      }
      .width('100%')
      .layoutWeight(1)
      .scrollBar(BarState.Off)
      .divider({
        strokeWidth: 0.6,
        color: $r('sys.color.comp_divider'),
        startMargin: 20,
        endMargin: 20
      })
      .contentEndOffset(appState.bottomRect)
    }
  }
}
