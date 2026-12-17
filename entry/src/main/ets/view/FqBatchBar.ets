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
  /** 模糊层高度覆盖（0 = 按按钮行数自动计算，含底部安全区高度）。 */
  @Param heightValue: number = 0;
  /** 单排按钮上限：按钮文案较短时调大（如 6 个短按钮可单排）；超出上限仍按每排 3 个换行。 */
  @Param maxPerRow: number = 4;
  /** 取消回调。 */
  @Param onCancel: () => void = (): void => {
  };

  /** 每排按钮数：≤maxPerRow 单排均分，超出上限每排 3 个换行。 */
  private perRow(): number {
    const limit: number = this.maxPerRow > 0 ? this.maxPerRow : 4;
    return this.actions.length <= limit ? Math.max(this.actions.length, 1) : 3;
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

  /** 底栏整体高度（顶边距 14 + 头部 20 + 间距 10 + 按钮行 + 行距 + 底部避让余量）。 */
  private barHeight(): number {
    const per: number = this.perRow();
    const rowCount: number = Math.max(Math.ceil(this.actions.length / per), 1);
    const rows: number = rowCount * 36 + (rowCount - 1) * 10;
    return 14 + 20 + 10 + rows + this.bottomInset() + 6;
  }

  build() {
    Stack({ alignContent: Alignment.Bottom }) {
      // 模糊层覆盖整条底栏：高度按按钮行数 + 底部安全区自动计算，
      // 避免默认固定高度小于底栏时安全区（手势条区域）露底色
      CommonBlur({ heightValue: this.heightValue > 0 ? this.heightValue : this.barHeight() })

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
                .fontSize(this.perRow() >= 6 ? 11 : (this.perRow() > 4 ? 12 : 13))
                .padding({
                  left: this.perRow() >= 6 ? 1 : (this.perRow() > 4 ? 2 : 4),
                  right: this.perRow() >= 6 ? 1 : (this.perRow() > 4 ? 2 : 4)
                })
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
          // 键必须包含按钮文案：外层 Row 键不变会复用旧行、内层 ForEach 不重建，
          // 导致「全选/全不选」这类随状态改文案的按钮文本不刷新
          let key: string = `fq_batch_row_${rowIndex}`;
          for (const action of row) {
            key += `_${action.key}_${action.label}`;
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
    // 底栏延伸绘制到系统底部安全区（模糊层随之下探到手势条区域）
    .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.BOTTOM])
    .transition(TransitionEffect.move(TransitionEdge.BOTTOM)
      .animation({ duration: 300, curve: Curve.EaseOut }))
  }
}
