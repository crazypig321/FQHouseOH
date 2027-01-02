/**
 * 阅读页 / 漫画阅读页菜单侧边快捷控件：
 * - 左侧竖向亮度滑块（圆点在滑轨内部，上下滑动调节当前阅读页窗口亮度）；
 * - 右侧竖排三档阅读模式按钮（跟随软件设置 / 深色模式 / 浅色模式），仅作用于当前阅读页；
 * - 控件外观随阅读页深浅模式自适应。
 */

import { appState } from '../entryability/AppState';
import { uiMaterial } from '@kit.ArkUI';

/** 阅读页深浅模式：跟随软件设置。 */
export const FQ_READER_MODE_FOLLOW: number = 0;
/** 阅读页深浅模式：深色。 */
export const FQ_READER_MODE_DARK: number = 1;
/** 阅读页深浅模式：浅色。 */
export const FQ_READER_MODE_LIGHT: number = 2;

const FQ_READER_MODE_LABELS: string[] = ['跟随软件设置', '深色模式', '浅色模式'];
const FQ_READER_MODE_INDICES: number[] = [0, 1, 2];
/** 亮度圆球按钮序列：'auto' 环境光自动亮度 / 'system' 跟随系统亮度。 */
const FQ_BRIGHTNESS_TOGGLE_KEYS: string[] = ['auto', 'system'];

@ComponentV2
export struct FqReaderMenuSideControls {
  /** 亮度百分比（0-100）。 */
  @Param brightnessValue: number = 100;
  /** 当前阅读模式（FQ_READER_MODE_FOLLOW / DARK / LIGHT）。 */
  @Param colorMode: number = FQ_READER_MODE_DARK;
  /** 当前阅读页是否深色（控件外观随深浅模式变化）。 */
  @Param dark: boolean = true;
  /** 菜单呼出态：true 时左右控件分别从两侧滑入，false 时向两侧滑出。 */
  @Param visible: boolean = false;
  /** 是否显示右侧阅读模式组件（漫画阅读页传 false，仅保留左侧亮度组件）。 */
  @Param showModePanel: boolean = true;
  /** 是否显示右侧超分开关球（漫画阅读页传 true；与设置弹窗开关同步）。 */
  @Param showSrToggle: boolean = false;
  /** 超分增强开关激活态（激活时球体图标/描边主题色）。 */
  @Param srEnabled: boolean = false;
  /** 超分能力是否可用（false 时不渲染开关球，安全降级）。 */
  @Param srAvailable: boolean = true;
  @Event onSrToggle: () => void = (): void => {
  };
  /** 环境光自动亮度是否激活（图标主题色 / 正常色）。 */
  @Param autoBrightness: boolean = false;
  /** 是否跟随系统亮度（激活时滑块与自动亮度不可调）。 */
  @Param followSystemBrightness: boolean = false;
  @Event onBrightnessChange: (value: number) => void = (_value: number): void => {
  };
  @Event onBrightnessCommit: (value: number) => void = (_value: number): void => {
  };
  @Event onAutoBrightnessToggle: () => void = (): void => {
  };
  @Event onFollowSystemToggle: () => void = (): void => {
  };
  /** 跟随系统亮度开启期间点击/拖动亮度控件时的气泡提示回调。 */
  @Event onFollowSystemBlocked: () => void = (): void => {
  };
  @Event onColorModeChange: (mode: number) => void = (_mode: number): void => {
  };

  private adjustTimer: number = -1;
  private adjustDelta: number = 1;
  private adjustNext: number = 0;
  private adjustActive: boolean = false;

  aboutToDisappear(): void {
    this.stopAdjust();
  }

  private clampBrightness(value: number): number {
    return Math.min(100, Math.max(0, Math.round(value)));
  }

  /** 亮度按钮按下：立即增减 1，按住则每 120ms 继续递增/递减 1。 */
  private startAdjust(delta: number): void {
    if (this.followSystemBrightness) {
      return;
    }
    this.stopAdjust();
    const current: number = this.clampBrightness(this.brightnessValue);
    this.adjustDelta = delta;
    this.adjustNext = this.clampBrightness(current + delta);
    this.adjustActive = true;
    if (this.adjustNext !== current) {
      this.onBrightnessChange(this.adjustNext);
    }
    this.adjustTimer = setInterval((): void => {
      const next: number = this.clampBrightness(this.adjustNext + this.adjustDelta);
      if (next === this.adjustNext) {
        this.stopAdjust();
        return;
      }
      this.adjustNext = next;
      this.onBrightnessChange(next);
    }, 120);
  }

  /** 亮度按钮松开：停止连加/连减并持久化最终亮度。 */
  private endAdjust(): void {
    this.stopAdjust();
    if (this.adjustActive) {
      this.adjustActive = false;
      this.onBrightnessCommit(this.adjustNext);
    }
  }

  private stopAdjust(): void {
    if (this.adjustTimer >= 0) {
      clearInterval(this.adjustTimer);
      this.adjustTimer = -1;
    }
  }

  private panelBg(): string {
    return this.dark ? 'rgba(28,28,30,0.72)' : 'rgba(255,255,255,0.78)';
  }

  private panelBorder(): string {
    return this.dark ? 'rgba(255,255,255,0.16)' : 'rgba(255, 255, 255, 0.80)';
  }

  private panelShadow(): string {
    return this.dark ? 'rgba(0,0,0,0.28)' : 'rgba(0,0,0,0.14)';
  }

  private trackColor(): string {
    return this.dark ? 'rgba(255,255,255,0.28)' : 'rgba(0,0,0,0.14)';
  }

  private unselectedText(): string {
    return this.dark ? 'rgba(255,255,255,0.82)' : 'rgba(0,0,0,0.78)';
  }

  private ballBg(): string {
    if (this.autoBrightness) {
      return this.dark ? 'rgba(255,255,255,0.08)' : 'rgba(255, 255, 255, 0.20)';
    }
    return this.dark ? 'rgba(255,255,255,0.08)' : 'rgba(255, 255, 255, 0.20)';
  }

  private toggleActive(key: string): boolean {
    return key === 'auto' ? this.autoBrightness : this.followSystemBrightness;
  }

  private toggleDisabled(key: string): boolean {
    return key === 'auto' ? this.followSystemBrightness : false;
  }

  private toggleIcon(key: string): Resource {
    return $r('sys.symbol.sun_max');
  }

  private toggleLetter(key: string): string {
    return key === 'auto' ? 'A' : 'S';
  }

  private toggleFontSize(key: string): number {
    return 26;
  }

  @Builder
  private brightnessPanel() {
    Column({ space: 8 }) {
      Column({ space: 5 }) {
        SymbolGlyph($r('sys.symbol.plus_sun'))
          .fontSize(20)
          .fontColor([this.unselectedText()])
          .opacity(this.followSystemBrightness ? 0.4 : 1)
          .onTouch((event: TouchEvent): void => {
            if (event.type === TouchType.Down) {
              if (this.followSystemBrightness) {
                this.onFollowSystemBlocked();
                return;
              }
              this.startAdjust(1);
            } else if (event.type === TouchType.Up || event.type === TouchType.Cancel) {
              this.endAdjust();
            }
          })
        Stack() {
          Slider({
            value: this.brightnessValue,
            min: 0,
            max: 100,
            step: 1,
            style: SliderStyle.InSet,
            direction: Axis.Vertical,
            reverse: true,
          })
            .width(40)
            .height(196)
            .trackThickness(20)
            .trackColor(this.trackColor())
            .selectedColor(appState.accentColor)
            .blockColor(Color.White)
            .blockSize({ width: 13, height: 13 })
            .enabled(!this.followSystemBrightness)
            .opacity(this.followSystemBrightness ? 0.55 : 1)
            .onChange((value: number, mode: SliderChangeMode): void => {
              if (this.followSystemBrightness) {
                return;
              }
              this.onBrightnessChange(value);
              if (mode === SliderChangeMode.End || mode === SliderChangeMode.Click) {
                this.onBrightnessCommit(value);
              }
            })
            .systemMaterial(new uiMaterial.ImmersiveMaterial({
              style: uiMaterial.ImmersiveStyle.ULTRA_THIN,
            }))
          // 跟随系统亮度期间盖一层透明触控层：点击/拖动均弹出气泡提示
          if (this.followSystemBrightness) {
            Column()
              .width(40)
              .height(196)
              .hitTestBehavior(HitTestMode.Block)
              .onTouch((event: TouchEvent): void => {
                if (event.type === TouchType.Down) {
                  this.onFollowSystemBlocked();
                }
              })
          }
        }
        .width(40)
        .height(196)
        SymbolGlyph($r('sys.symbol.minus_sun'))
          .fontSize(20)
          .fontColor([this.unselectedText()])
          .opacity(this.followSystemBrightness ? 0.4 : 1)
          .onTouch((event: TouchEvent): void => {
            if (event.type === TouchType.Down) {
              if (this.followSystemBrightness) {
                this.onFollowSystemBlocked();
                return;
              }
              this.startAdjust(-1);
            } else if (event.type === TouchType.Up || event.type === TouchType.Cancel) {
              this.endAdjust();
            }
          })
      }
      .width(52)
      .justifyContent(FlexAlign.Center)
      .alignItems(HorizontalAlign.Center)
      .backgroundColor(this.ballBg())
      .borderRadius(26)
      .borderWidth(1)
      .borderColor(this.panelBorder())
      .backdropBlur(24)
      .shadow({ radius: 14, color: this.panelShadow(), offsetY: 4 })
      .padding({ top: 10, bottom: 10 })
      .onClick((): void => {
      })

      // 亮度圆球按钮（ForEach 统一渲染：'auto' 环境光自动亮度 / 'system' 跟随系统亮度）
      ForEach(FQ_BRIGHTNESS_TOGGLE_KEYS, (key: string) => {
        Stack() {
          SymbolGlyph(this.toggleIcon(key))
            .fontSize(this.toggleFontSize(key))
            .fontColor([this.toggleActive(key) ? appState.accentColor : this.unselectedText()])
            .opacity(this.toggleDisabled(key) ? 0.4 : 1)

          Text(this.toggleLetter(key))
            .fontSize(10)
            .fontColor(this.toggleActive(key) ? appState.accentColor : this.unselectedText())
            .opacity(this.toggleDisabled(key) ? 0.4 : 1)
        }
        .width(52)
        .height(52)
        .borderRadius(100)
        .backgroundColor(this.ballBg())
        .backdropBlur(24)
        .borderWidth(1)
        .borderColor(this.toggleActive(key) ? appState.accentColor : this.panelBorder())
        .shadow({ radius: 14, color: this.panelShadow(), offsetY: 4 })
        .onClick((): void => {
          if (this.toggleDisabled(key)) {
            this.onFollowSystemBlocked();
            return;
          }
          if (key === 'auto') {
            this.onAutoBrightnessToggle();
          } else {
            this.onFollowSystemToggle();
          }
        })
      }, (key: string): string => `reader-brightness-toggle-${key}`)
    }
  }

  @Builder
  private modePanel() {
    Column({ space: 2 }) {
      ForEach(FQ_READER_MODE_INDICES, (index: number) => {
        Text(FQ_READER_MODE_LABELS[index])
          .fontSize(index === FQ_READER_MODE_FOLLOW ? 10.5 : 12.5)
          .fontWeight(this.colorMode === index ? FontWeight.Medium : FontWeight.Regular)
          .fontColor(this.colorMode === index ? Color.White : this.unselectedText())
          .textAlign(TextAlign.Center)
          .width(84)
          .height(40)
          .borderRadius(20)
          .backgroundColor(this.colorMode === index ? appState.accentColor : Color.Transparent)
          .onClick((): void => {
            this.onColorModeChange(index);
          })
      }, (index: number): string => `reader-mode-${index}`)
    }
    .padding(4)
    .backgroundColor(this.ballBg())
    .borderRadius(24)
    .borderWidth(1)
    .borderColor(this.panelBorder())
    .backdropBlur(24)
    .shadow({ radius: 14, color: this.panelShadow(), offsetY: 4 })
    .onClick((): void => {
    })
  }

  /** 右侧超分开关球（与亮度球同款圆形浮球，图标主题色表达开启态）。 */
  @Builder
  private srToggleBall() {
    Stack() {
      SymbolGlyph($r('sys.symbol.wand_and_stars'))
        .fontSize(24)
        .fontColor([this.srEnabled ? appState.accentColor : this.unselectedText()])
      Text('AI')
        .fontSize(9)
        .fontColor(this.srEnabled ? appState.accentColor : this.unselectedText())
    }
    .width(52)
    .height(52)
    .borderRadius(100)
    .backgroundColor(this.ballBg())
    .backdropBlur(24)
    .borderWidth(1)
    .borderColor(this.srEnabled ? appState.accentColor : this.panelBorder())
    .shadow({ radius: 14, color: this.panelShadow(), offsetY: 4 })
    .onClick((): void => {
      this.onSrToggle();
    })
  }

  build() {
    Stack() {
      if (this.visible) {
        Row() {
          this.brightnessPanel()
        }
        .layoutGravity(LocalizedAlignment.START)
        .margin({ left: 12 })
        .hitTestBehavior(HitTestMode.Default)
        .transition(TransitionEffect.translate({ x: -120, y: 0 })
          .animation({ duration: 280, curve: Curve.EaseOut }))

        if (this.showModePanel) {
          Row() {
            this.modePanel()
          }
          .layoutGravity(LocalizedAlignment.END)
          .margin({ right: 12 })
          .hitTestBehavior(HitTestMode.Default)
          .transition(TransitionEffect.translate({ x: 120, y: 0 })
            .animation({ duration: 280, curve: Curve.EaseOut }))
        }

        if (this.showSrToggle && this.srAvailable && !this.showModePanel) {
          Row() {
            this.srToggleBall()
          }
          .layoutGravity(LocalizedAlignment.END)
          .margin({ right: 12 })
          .hitTestBehavior(HitTestMode.Default)
          .transition(TransitionEffect.translate({ x: 120, y: 0 })
            .animation({ duration: 280, curve: Curve.EaseOut }))
        }
      }
    }
    .width('100%')
    .height('100%')
    .hitTestBehavior(this.visible ? HitTestMode.Transparent : HitTestMode.None)
  }
}
