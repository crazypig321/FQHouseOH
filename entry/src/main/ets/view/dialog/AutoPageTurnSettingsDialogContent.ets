/**
 * 「自动翻页设置」二级弹窗内容（经 DialogManager.OpenDialog('自动翻页设置') 打开，宿主页 centerDialog 装配）：
 * 第一排开关控制是否开启自动翻页，下方滑块调节翻页间隔（秒/页）；
 * 变更即生效（经 @Event 回调设置总线 → 阅读页更新并持久化），点「完成」/外部关闭弹窗回到阅读设置。
 */
import { appState } from '../../entryability/AppState';
import {
  FqReaderStore,
  FQ_AUTO_PAGE_TURN_MIN_SECONDS,
  FQ_AUTO_PAGE_TURN_MAX_SECONDS,
  FQ_AUTO_PAGE_TURN_DEFAULT_SECONDS,
} from '../../core/FqReaderStore';
import { themeUtils } from '../../utils/ThemeUtils';

@ComponentV2
export struct AutoPageTurnSettingsDialogContent {
  /** 自动翻页开关。 */
  @Param autoPageTurn: boolean = false;
  /** 自动翻页间隔（秒/页）。 */
  @Param autoPageTurnSeconds: number = FQ_AUTO_PAGE_TURN_DEFAULT_SECONDS;
  @Event autoPageTurnChange: (on: boolean) => void = (_on: boolean): void => {};
  @Event autoPageTurnSecondsChange: (seconds: number) => void = (_seconds: number): void => {};

  @Local localEnabled: boolean = false;
  @Local localSeconds: number = FQ_AUTO_PAGE_TURN_DEFAULT_SECONDS;

  aboutToAppear(): void {
    this.localEnabled = this.autoPageTurn;
    this.localSeconds = Math.min(FQ_AUTO_PAGE_TURN_MAX_SECONDS,
      Math.max(FQ_AUTO_PAGE_TURN_MIN_SECONDS, Math.round(this.autoPageTurnSeconds)));
  }

  private clampSeconds(value: number): number {
    return Math.min(FQ_AUTO_PAGE_TURN_MAX_SECONDS,
      Math.max(FQ_AUTO_PAGE_TURN_MIN_SECONDS, Math.round(value)));
  }

  build() {
    Column({ space: 14 }) {
      Row({ space: 12 }) {
        Column({ space: 2 }) {
          Text('开启自动翻页')
            .fontSize(14)
            .fontColor(themeUtils.textColor)
          Text(this.localEnabled ? `每 ${this.localSeconds} 秒自动翻下一页` : '不自动翻页')
            .fontSize(11)
            .fontColor(themeUtils.terTextColor)
        }
        .layoutWeight(1)
        .alignItems(HorizontalAlign.Start)
        Toggle({ type: ToggleType.Switch, isOn: this.localEnabled })
          .selectedColor(appState.accentColor)
          .switchPointColor(Color.White)
          .onChange((isOn: boolean): void => {
            this.localEnabled = isOn;
            this.autoPageTurnChange(isOn);
          })
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)

      Divider()
        .color($r('sys.color.comp_divider'))

      Column({ space: 10 }) {
        Row() {
          Text('翻页速度')
            .fontSize(14)
            .fontColor(themeUtils.textColor)
          Blank()
          Text(`${this.localSeconds} 秒/页`)
            .fontSize(12)
            .fontColor(themeUtils.terTextColor)
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)
        Slider({
          value: this.localSeconds,
          min: FQ_AUTO_PAGE_TURN_MIN_SECONDS,
          max: FQ_AUTO_PAGE_TURN_MAX_SECONDS,
          step: 1,
        })
          .width('100%')
          .selectedColor(appState.accentColor)
          .trackColor($r('sys.color.comp_divider'))
          .blockColor(appState.accentColor)
          .onChange((value: number): void => {
            const next: number = this.clampSeconds(value);
            if (next === this.localSeconds) {
              return;
            }
            this.localSeconds = next;
            this.autoPageTurnSecondsChange(next);
          })
        Row() {
          Text(`${FQ_AUTO_PAGE_TURN_MIN_SECONDS} 秒（更快）`)
            .fontSize(10)
            .fontColor(themeUtils.terTextColor)
          Blank()
          Text(`${FQ_AUTO_PAGE_TURN_MAX_SECONDS} 秒（更慢）`)
            .fontSize(10)
            .fontColor(themeUtils.terTextColor)
        }
        .width('100%')
      }
      .width('100%')
    }
    .width('100%')
  }
}
