/**
 * 视频播放页手势操作说明引导（全屏浮层，按当前播放状态单页展示）：
 * 非全屏只显示非全屏手势页、全屏只显示全屏三分区手势页，另一页不可见；
 * 首次看视频/首次进全屏分别自动弹一次，播放设置「操作说明」可再次呼出。
 * 「我知道了」关闭；顶部/底部避让状态栏与底部手势条安全区。
 */
import { appState } from '../../entryability/AppState';

@ComponentV2
export struct FqPlayerGestureGuide {
  /** 当前播放状态对应的页（0 非全屏 / 1 全屏）。 */
  @Param startPage: number = 0;
  /** 关闭引导（按钮/返回键）。 */
  @Event close: () => void = (): void => {};

  build() {
    Column() {
      if (this.startPage === 1) {
        this.FullPage()
      } else {
        this.NonFullPage()
      }
    }
    .width('100%')
    .height('100%')
    .padding({
      top: this.topPad() + 8,
      bottom: this.bottomPad() + 8,
      left: 16,
      right: 16,
    })
    .backgroundColor('rgba(0,0,0,0.82)')
  }

  /** 顶部安全区（状态栏 / 摄像头孔）。 */
  private topPad(): number {
    return Math.max(appState.topRect, appState.maxTopRect);
  }

  /** 底部安全区（手势条，保底留白）。 */
  private bottomPad(): number {
    return Math.max(appState.bottomRect, 16);
  }

  /** 中部区域示意图固定高度（按窗口高扣掉安全区/标题/按钮后钳制，竖屏不拉长）。 */
  private diagramHeight(): number {
    const winH: number = appState.windowHeightVp > 0 ? appState.windowHeightVp : 640;
    const avail: number = winH - this.topPad() - this.bottomPad() - 150;
    return Math.min(280, Math.max(150, avail));
  }

  /** 第 1 页：非全屏播放手势。 */
  @Builder
  private NonFullPage() {
    Column({ space: 10 }) {
      Column({ space: 4 }) {
        Text('非全屏播放')
          .fontSize(19)
          .fontWeight(FontWeight.Bold)
          .fontColor(Color.White)
        Text('在视频画面上操作')
          .fontSize(12)
          .fontColor('rgba(255,255,255,0.72)')
      }

      // 视频画面区域示意
      Stack() {
        Row({ space: 8 }) {
          // 左侧主体区：单击 / 竖滑切集 / 横滑快进快退
          Column({ space: 8 }) {
            Row({ space: 6 }) {
              SymbolGlyph($r('sys.symbol.play_fill'))
                .fontSize(15)
                .fontColor(['rgba(255,255,255,0.92)'])
              Text('单击画面  播放 / 暂停')
                .fontSize(12)
                .fontColor('rgba(255,255,255,0.92)')
            }

            Column({ space: 2 }) {
              SymbolGlyph($r('sys.symbol.arrow_up'))
                .fontSize(18)
                .fontColor([appState.accentColor])
              Text('上下滑动  切换集数')
                .fontSize(12)
                .fontColor('rgba(255,255,255,0.92)')
              SymbolGlyph($r('sys.symbol.arrow_down'))
                .fontSize(18)
                .fontColor([appState.accentColor])
            }

            Row({ space: 6 }) {
              SymbolGlyph($r('sys.symbol.arrow_left_arrow_right'))
                .fontSize(15)
                .fontColor(['rgba(255,255,255,0.92)'])
              Text('左右滑动  快进 / 快退')
                .fontSize(12)
                .fontColor('rgba(255,255,255,0.92)')
            }
          }
          .layoutWeight(2)
          .height('100%')
          .justifyContent(FlexAlign.Center)
          .alignItems(HorizontalAlign.Center)

          // 右侧高亮区：长按 2 倍速
          Column({ space: 4 }) {
            SymbolGlyph($r('sys.symbol.speed_multiple'))
              .fontSize(24)
              .fontColor([appState.accentColor])
            Text('长按右侧')
              .fontSize(12)
              .fontColor(Color.White)
            Text('2 倍速快进')
              .fontSize(12)
              .fontColor('rgba(255,255,255,0.8)')
          }
          .layoutWeight(1)
          .height('100%')
          .justifyContent(FlexAlign.Center)
          .alignItems(HorizontalAlign.Center)
          .borderRadius(12)
          .backgroundColor('rgba(255,255,255,0.07)')
          .border({ width: 1, color: 'rgba(255,255,255,0.2)', style: BorderStyle.Dashed })
        }
        .width('100%')
        .height('100%')
        .padding(12)
      }
      .width('100%')
      .height(this.diagramHeight())
      .constraintSize({ maxWidth: 520 })
      .borderRadius(18)
      .backgroundColor('rgba(255,255,255,0.05)')
      .border({ width: 1, color: 'rgba(255,255,255,0.22)' })

      // 按钮与标题同组居中、紧贴中间示意组件
      this.CloseButton()
    }
    .width('100%')
    .layoutWeight(1)
    .justifyContent(FlexAlign.Center)
    .alignItems(HorizontalAlign.Center)
  }

  /** 全屏播放三分区手势页。 */
  @Builder
  private FullPage() {
    Column({ space: 10 }) {
      Column({ space: 4 }) {
        Text('全屏播放')
          .fontSize(19)
          .fontWeight(FontWeight.Bold)
          .fontColor(Color.White)
        Text('屏幕分为左、中、右三个区域')
          .fontSize(12)
          .fontColor('rgba(255,255,255,0.72)')
      }

      // 全屏三分区示意
      Stack() {
        Column() {
          Row({ space: 6 }) {
            this.ZoneCard($r('sys.symbol.sun_max'), '亮度', ['上下滑动', '调节屏幕亮度'])
            this.ZoneCard($r('sys.symbol.film'), '切集', ['上下滑动 切换剧集', '双击 播放 / 暂停', '单击 显隐控制条'])
            this.ZoneCard($r('sys.symbol.speaker_wave_3_fill'), '音量', ['上下滑动', '调节播放音量', '长按 2 倍速'])
          }
          .width('100%')
          .layoutWeight(1)

          Row({ space: 6 }) {
            SymbolGlyph($r('sys.symbol.arrow_left_arrow_right'))
              .fontSize(15)
              .fontColor(['rgba(255,255,255,0.92)'])
            Text('左右滑动  快进 / 快退')
              .fontSize(12)
              .fontColor('rgba(255,255,255,0.92)')
          }
          .width('100%')
          .justifyContent(FlexAlign.Center)
          .padding({ top: 8 })
        }
        .width('100%')
        .height('100%')
        .padding(12)
      }
      .width('100%')
      .height(this.diagramHeight())
      .constraintSize({ maxWidth: 520 })
      .borderRadius(18)
      .backgroundColor('rgba(255,255,255,0.05)')
      .border({ width: 1, color: 'rgba(255,255,255,0.22)' })

      // 按钮与标题同组居中、紧贴中间示意组件
      this.CloseButton()
    }
    .width('100%')
    .layoutWeight(1)
    .justifyContent(FlexAlign.Center)
    .alignItems(HorizontalAlign.Center)
  }

  /** 「我知道了」按钮（两页共用：与标题同组居中，紧贴中间示意组件）。 */
  @Builder
  private CloseButton() {
    Button('我知道了')
      .type(ButtonType.Capsule)
      .width(160)
      .height(40)
      .fontSize(15)
      .fontColor(Color.White)
      .backgroundColor(appState.accentColor)
      .margin({ top: 14 })
      .onClick((): void => {
        this.close();
      })
  }

  /** 全屏三分区单区卡片：图标 + 区域名 + 手势说明。 */
  @Builder
  private ZoneCard(icon: Resource, title: string, lines: string[]) {
    Column({ space: 5 }) {
      SymbolGlyph(icon)
        .fontSize(24)
        .fontColor([appState.accentColor])
      Text(title)
        .fontSize(14)
        .fontWeight(FontWeight.Bold)
        .fontColor(Color.White)
      ForEach(lines, (line: string) => {
        Text(line)
          .fontSize(11)
          .fontColor('rgba(255,255,255,0.78)')
          .textAlign(TextAlign.Center)
          .maxLines(1)
      }, (line: string) => line)
    }
    .layoutWeight(1)
    .height('100%')
    .justifyContent(FlexAlign.Center)
    .alignItems(HorizontalAlign.Center)
    .padding({ left: 4, right: 4, top: 8, bottom: 8 })
    .borderRadius(12)
    .backgroundColor('rgba(255,255,255,0.07)')
    .border({ width: 1, color: 'rgba(255,255,255,0.2)', style: BorderStyle.Dashed })
  }
}
