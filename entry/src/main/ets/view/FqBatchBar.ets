/**
 * 批量多选底部操作栏（公共组件，替代各页重复的「已选数/取消 + 操作按钮」实现）：
 * - 顶部：已选数 + 取消；
 * - 按钮：ForEach 渲染，≤4 个单排均分，>4 个每排 3 个自动换行（多排显示）；
 * - 底部避让：PC 侧边栏布局固定 16，其余按手势条高度（appState.bottomRect）。
 */

import { appState } from '../entryability/AppState';
import { useSidebarLayout } from '../utils/BreakpointUtils';
import { CommonBlur } from './CommonCom';

/** 单个批量操作按钮定义。 */
export class FqBatchBarAction {
  readonly key: string;
  readonly label: string;
  /** 主按钮样式（列表卡片浅色底，如「全选」）。 */
  readonly primary: boolean;
  readonly onAction: () => void;

  constructor(key: string, label: string, primary: boolean, onAction: () => void) {
    this.key = key;
    this.label = label;
    this.primary = primary;
    this.onAction = onAction;
  }
}

@ComponentV2
export struct FqBatchBar {
  /** 左侧文案（如「已选 3 本」「已选 2 项」）。 */
  @Param countText: string = '';
  /** 操作按钮（顺序即渲染顺序）。 */
  @Param actions: FqBatchBarAction[] = [];
  @Param heightValue: Length = 116
  /** 取消回调。 */
  @Param onCancel: () => void = (): void => {
  };

  /** 每排按钮数：≤4 单排均分，>4 每排 3 个换行。 */
  private perRow(): number {
    return this.actions.length <= 4 ? Math.max(this.actions.length, 1) : 3;
  }

  /** 按每排数量切分按钮行。 */
  private rows(): FqBatchBarAction[][] {
    const rows: FqBatchBarAction[][] = [];
    const per: number = this.perRow();
    for (let i: number = 0; i < this.actions.length; i += per) {
      rows.push(this.actions.slice(i, i + per));
    }
    return rows;
  }

  private bottomInset(): number {
    return useSidebarLayout(appState.WidthBp, appState.windowWidthVp, appState.displayWidthVp)
      ? 16 : appState.bottomRect;
  }

  build() {
    Stack() {
      CommonBlur({ heightValue: this.heightValue })

      Column({ space: 10 }) {
        Row() {
          Text(this.countText)
            .fontSize(13)
            .fontColor($r('sys.color.font_secondary'))
          Blank()
          Text('取消')
            .fontSize(16)
            .fontColor($r('sys.color.font_secondary'))
            .onClick((): void => {
              this.onCancel();
            })
        }
        .width('100%')

        ForEach(this.rows(), (row: FqBatchBarAction[], rowIndex: number) => {
          Row({ space: 8 }) {
            ForEach(row, (action: FqBatchBarAction) => {
              Button(action.label)
                .layoutWeight(1)
                .height(36)
                .fontSize(13)
                .padding({ left: 4, right: 4 })
                .fontWeight(FontWeight.Medium)
                .borderRadius(10)
                .backgroundColor($r('sys.color.comp_background_secondary'))
                .fontColor($r('sys.color.font_primary'))
                .onClick((): void => {
                  action.onAction();
                })
            }, (action: FqBatchBarAction): string => `${action.key}_${action.label}`)
          }
          .width('100%')
          .alignItems(VerticalAlign.Center)
        }, (row: FqBatchBarAction[], rowIndex: number): string => {
          let key: string = `fq_batch_row_${rowIndex}`;
          for (const action of row) {
            key += `_${action.key}`;
          }
          return key;
        })
      }
      .width('100%')
      .position({ bottom: 0 })
      .padding({ top: 14, left: 16, right: 16, bottom: this.bottomInset() })
      .transition(TransitionEffect.OPACITY)
    }
    .width('100%')
    .layoutGravity(LocalizedAlignment.BOTTOM_END)
    .transition(TransitionEffect.move(TransitionEdge.BOTTOM)
      .animation({ duration: 300, curve: Curve.EaseOut }))
  }
}
