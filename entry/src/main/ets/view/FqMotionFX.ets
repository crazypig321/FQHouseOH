/**
 * FqMotionFX —— 书籍 / 影音通用轻量动效与视觉组件库。
 *
 * 设计原则（不影响流畅度）：
 * - 只用 GPU 合成友好的属性做循环动画：translate / scale / opacity / height（极小节点），
 *   不使用 blur() / backdropFilter / onVisibleAreaChange 每帧回调 / 定时器轮询。
 * - 循环动画统一走 animateTo({ iterations: -1 })；所有组件带 fxActive 开关，
 *   离屏 / 暂停播放时置 false 即停止动画；组件销毁后框架自动回收。
 * - 颜色全部跟随全局主题色 appState.accentColor（经 FqColorUtils 派生半透明 / 浅色）。
 *
 * 组件一览与典型用法：
 * 1. FqAuraBackdrop —— 流动呼吸光晕背景（放在卡片 / 头图 / 封面背后的 Stack 底层）：
 *      Stack() {
 *        FqAuraBackdrop({ fxIntensity: 0.32 })   // 绝对定位铺满，不吃触摸
 *        Image(...) / 内容
 *      }.width(...).height(...).borderRadius(20).clip(true)
 * 2. FqSheenSweep —— 封面扫光（叠加在卡片 / 书本封面上，宿主需 clip 圆角）：
 *      Stack() {
 *        Image(cover)...
 *        FqSheenSweep({ fxDurationMs: 2800 })
 *      }.borderRadius(12).clip(true)
 * 3. FqFlowProgress —— 流光进度条（追剧进度 / 阅读进度 / 听书进度）：
 *      FqFlowProgress({ progressValue: 0.62 })
 * 4. FqAudioBars —— 音频律动条（正在播放 / 有声书 / 听书中）：
 *      FqAudioBars({ fxActive: playing })
 * 5. FqPulseDot —— 呼吸脉冲圆点（更新中 / 正在热播 / 直播标记）：
 *      Row() { Text('更新中'); FqPulseDot() }
 * 6. FqPressCard —— 按压回弹卡片容器（带主题色光晕阴影，内容经尾随闭包传入）：
 *      FqPressCard({ onTap: () => ... }) {
 *        // 卡片内容（Image / Column ...）
 *      }
 */

import { curves } from '@kit.ArkUI';
import { appState } from '../entryability/AppState';
import { FqColorUtils } from '../utils/FqColorUtils';

/** 通用空 Builder 占位（@BuilderParam 缺省值）。 */
@Builder
function fqFxEmptyBuilder(): void {
}

/**
 * 1. 流动呼吸光晕背景：两团径向渐变光斑缓慢漂浮缩放（约 9s 往返）。
 * 纯径向渐变，无模糊，GPU 友好；hitTestBehavior=None 不拦截任何点击。
 * 放在 Stack 底层铺满（width/height 100%，宿主负责 clip 圆角）。
 */
@ComponentV2
export struct FqAuraBackdrop {
  /** 动画开关（离屏 / 暂停时置 false 停止漂移）。 */
  @Param fxActive: boolean = true;
  /** 光晕强度（0-1，建议 0.2-0.4）。 */
  @Param fxIntensity: number = 0.28;
  /** 一次往返时长（ms）。 */
  @Param fxDurationMs: number = 9000;
  /** 光斑尺寸（vp）。 */
  @Param fxBlobSize: number = 280;
  /** 漂移进度（0-1，驱动位移 / 缩放 / 透明度）。 */
  @Local drift: number = 0;

  build() {
    Stack() {
      Column()
        .width(this.fxBlobSize)
        .height(this.fxBlobSize)
        .borderRadius(this.fxBlobSize / 2)
        .radialGradient({
          center: [this.fxBlobSize / 2, this.fxBlobSize / 2],
          radius: this.fxBlobSize / 2,
          colors: [
            [FqColorUtils.withOpacity(appState.accentColor, this.fxIntensity + this.drift * 0.08), 0],
            [FqColorUtils.withOpacity(appState.accentColor, 0), 1],
          ],
        })
        .position({ x: '-18%', y: '-28%' })
        .scale({ x: 1 + this.drift * 0.16, y: 1 + this.drift * 0.16 })
        .translate({ x: this.drift * 28, y: this.drift * 20 })
        .opacity(0.95 - this.drift * 0.3)

      Column()
        .width(this.fxBlobSize)
        .height(this.fxBlobSize)
        .borderRadius(this.fxBlobSize / 2)
        .radialGradient({
          center: [this.fxBlobSize / 2, this.fxBlobSize / 2],
          radius: this.fxBlobSize / 2,
          colors: [
            [FqColorUtils.withOpacity(FqColorUtils.tint(appState.accentColor, 0.35), this.fxIntensity + 0.08), 0],
            [FqColorUtils.withOpacity(appState.accentColor, 0), 1],
          ],
        })
        .position({ x: '46%', y: '32%' })
        .scale({ x: 1.18 - this.drift * 0.16, y: 1.18 - this.drift * 0.16 })
        .translate({ x: -this.drift * 24, y: -this.drift * 16 })
        .opacity(0.7 + this.drift * 0.25)
    }
    .width('100%')
    .height('100%')
    .clip(true)
    .hitTestBehavior(HitTestMode.None)
    .onAppear((): void => {
      this.startDrift();
    })
  }

  @Monitor('fxActive')
  onActiveChange(): void {
    if (this.fxActive) {
      this.startDrift();
    } else {
      this.getUIContext().animateTo({ duration: 0 }, (): void => {
        this.drift = 0;
      });
    }
  }

  private startDrift(): void {
    if (!this.fxActive) {
      return;
    }
    this.drift = 0;
    this.getUIContext().animateTo({
      duration: this.fxDurationMs,
      curve: Curve.EaseInOut,
      iterations: -1,
      playMode: PlayMode.Alternate,
    }, (): void => {
      this.drift = 1;
    });
  }
}

/**
 * 2. 封面扫光：一条斜向柔光带周期扫过封面 / 卡片（纯 translate + 渐变，无 blur）。
 * 宿主需负责圆角裁剪：宿主组件加 .borderRadius(...).clip(true)。
 * 组件自身不吃触摸（hitTestBehavior=None），叠在封面 / 内容之上即可。
 */
@ComponentV2
export struct FqSheenSweep {
  /** 动画开关。 */
  @Param fxActive: boolean = true;
  /** 单次扫光时长（ms）。 */
  @Param fxDurationMs: number = 2600;
  /** 起始延迟（ms，让扫光间隔更自然）。 */
  @Param fxDelayMs: number = 500;
  /** 光带宽度（vp）。 */
  @Param sweepWidth: number = 56;
  /** 光带扫到的最远 x 位移（vp，约等于宿主宽度 + 100）。 */
  @Param sweepTravel: number = 420;
  /** 光带峰值不透明度（0-1）。 */
  @Param sweepOpacity: number = 0.42;
  /** 光带倾斜角度（度）。 */
  @Param sweepAngle: number = 20;
  /** 光带颜色（默认白色；漫画超分用主题色）。 */
  @Param fxColor: ResourceColor = '#FFFFFF';
  /** 扫光次数（-1 无限循环；1 = 只扫一次）。 */
  @Param fxIterations: number = -1;
  /** 亮核占光带比例（0-1；1 = 整条柔光带（旧行为），<1 收成细亮线 + 窄辉光）。 */
  @Param fxCoreRatio: number = 1;
  /** 受控模式：true 时光带位移完全由 controlledX 驱动（不启动内部补间动画，外部用进度同步）。 */
  @Param controlled: boolean = false;
  /** 受控模式下光带位移（vp，相对容器左缘）。 */
  @Param controlledX: number = -120;
  /** 当前位移（驱动扫光）。 */
  @Local sweepX: number = -120;

  build() {
    Stack() {
      if (this.fxActive) {
        Column()
          .width(this.sweepWidth)
          .height('180%')
          .linearGradient({
            angle: 90,
            colors: this.sweepGradientColors(),
          })
          .rotate({ angle: this.sweepAngle })
          .translate({ x: this.controlled ? this.controlledX : this.sweepX, y: 0 })
          .position({ x: 0, y: '-40%' })
      }
    }
    .width('100%')
    .height('100%')
    .clip(true)
    .hitTestBehavior(HitTestMode.None)
    .onAppear((): void => {
      if (!this.controlled) {
        this.startSweep();
      }
    })
  }

  @Monitor('fxActive')
  onActiveChange(): void {
    if (this.controlled) {
      return;
    }
    if (this.fxActive) {
      this.startSweep();
    } else {
      this.getUIContext().animateTo({ duration: 0 }, (): void => {
        this.sweepX = -120;
      });
    }
  }

  /** 光带渐变：默认整条柔光；fxCoreRatio 收窄时中间细亮核、两侧窄辉光快速衰减。 */
  private sweepGradientColors(): Array<[ResourceColor, number]> {
    const core: number = Math.min(1, Math.max(0.08, this.fxCoreRatio));
    if (core >= 0.999) {
      return [
        [FqColorUtils.withOpacity(this.fxColor, 0), 0],
        [FqColorUtils.withOpacity(this.fxColor, this.sweepOpacity), 0.5],
        [FqColorUtils.withOpacity(this.fxColor, 0), 1],
      ];
    }
    const half: number = core / 2;
    const halo: number = this.sweepOpacity * 0.16;
    return [
      [FqColorUtils.withOpacity(this.fxColor, 0), 0],
      [FqColorUtils.withOpacity(this.fxColor, halo), 0.5 - half],
      [FqColorUtils.withOpacity(this.fxColor, this.sweepOpacity), 0.5],
      [FqColorUtils.withOpacity(this.fxColor, halo), 0.5 + half],
      [FqColorUtils.withOpacity(this.fxColor, 0), 1],
    ];
  }

  private startSweep(): void {
    if (!this.fxActive) {
      return;
    }
    this.sweepX = -120;
    this.getUIContext().animateTo({
      duration: this.fxDurationMs,
      delay: this.fxDelayMs,
      curve: Curve.EaseInOut,
      iterations: this.fxIterations,
      playMode: PlayMode.Normal,
    }, (): void => {
      this.sweepX = this.sweepTravel;
    });
  }
}

/**
 * 3. 流光进度条：主题色渐变填充 + 高光光带持续流过（追剧 / 阅读 / 听书进度通用）。
 * 纯 translate 光带 + 线性渐变，无布局动画；progressValue 变化直接切换宽度百分比。
 */
@ComponentV2
export struct FqFlowProgress {
  /** 进度（0-1，自动收敛）。 */
  @Param progressValue: number = 0;
  /** 进度条高度（vp）。 */
  @Param barHeight: number = 5;
  /** 填充色（undefined 跟随主题色）。 */
  @Param fillColor: ResourceColor | undefined = undefined;
  /** 轨道色（undefined 跟随系统分隔色）。 */
  @Param trackColor: ResourceColor | undefined = undefined;
  /** 流光动画开关。 */
  @Param fxActive: boolean = true;
  /** 光带单次流过时长（ms）。 */
  @Param flowDurationMs: number = 1900;
  /** 光带扫过的最远 x 位移（vp，约等于进度条宽度 + 60）。 */
  @Param flowTravel: number = 420;
  /** 当前光带位移。 */
  @Local flowX: number = -60;

  build() {
    Stack({ alignContent: Alignment.Start }) {
      Row()
        .width('100%')
        .height(this.barHeight)
        .borderRadius(this.barHeight / 2)
        .backgroundColor(this.trackColor ?? $r('sys.color.comp_divider'))

      Stack() {
        Column()
          .width('100%')
          .height('100%')
          .linearGradient({
            angle: 90,
            colors: [
              [FqColorUtils.withOpacity(this.fillColorResolved(), 0.65), 0],
              [this.fillColorResolved(), 0.6],
              [FqColorUtils.tint(this.fillColorResolved(), 0.45), 1],
            ],
          })
        if (this.fxActive) {
          Column()
            .width(40)
            .height('100%')
            .linearGradient({
              angle: 90,
              colors: [
                [FqColorUtils.withOpacity('#FFFFFF', 0), 0],
                [FqColorUtils.withOpacity('#FFFFFF', 0.75), 0.5],
                [FqColorUtils.withOpacity('#FFFFFF', 0), 1],
              ],
            })
            .translate({ x: this.flowX, y: 0 })
        }
      }
      .width(this.clampedPercent())
      .height(this.barHeight)
      .borderRadius(this.barHeight / 2)
      .clip(true)
    }
    .width('100%')
    .height(this.barHeight)
    .onAppear((): void => {
      this.startFlow();
    })
  }

  @Monitor('fxActive')
  onActiveChange(): void {
    if (this.fxActive) {
      this.startFlow();
    } else {
      this.getUIContext().animateTo({ duration: 0 }, (): void => {
        this.flowX = -60;
      });
    }
  }

  private fillColorResolved(): ResourceColor {
    return this.fillColor ?? appState.accentColor;
  }

  private clampedPercent(): string {
    let value: number = this.progressValue;
    if (value < 0) {
      value = 0;
    }
    if (value > 1) {
      value = 1;
    }
    return `${value * 100}%`;
  }

  private startFlow(): void {
    if (!this.fxActive) {
      return;
    }
    this.flowX = -60;
    this.getUIContext().animateTo({
      duration: this.flowDurationMs,
      curve: Curve.Linear,
      iterations: -1,
      playMode: PlayMode.Normal,
    }, (): void => {
      this.flowX = this.flowTravel;
    });
  }
}

/**
 * 4. 音频律动条：4 根不同节奏跳动的柱子（有声书 / 听书 / 正在播放指示）。
 * 仅动画 4 个极小节点的高度，开销可忽略；fxActive=false 时静置为短条。
 */
@ComponentV2
export struct FqAudioBars {
  /** 动画开关（正在播放才跳动）。 */
  @Param fxActive: boolean = true;
  /** 柱子颜色（undefined 跟随主题色）。 */
  @Param barColor: ResourceColor | undefined = undefined;
  /** 柱子宽度（vp）。 */
  @Param barWidth: number = 3;
  /** 静置 / 波谷高度（vp）。 */
  @Param barMinHeight: number = 4;
  /** 波峰高度（vp）。 */
  @Param barMaxHeight: number = 18;
  /** 柱间距（vp）。 */
  @Param barGap: number = 2.5;
  @Local barA: number = 4;
  @Local barB: number = 4;
  @Local barC: number = 4;
  @Local barD: number = 4;

  build() {
    Row({ space: this.barGap }) {
      Column()
        .width(this.barWidth)
        .height(this.barA)
        .borderRadius(this.barWidth / 2)
        .backgroundColor(this.barColor ?? appState.accentColor)
      Column()
        .width(this.barWidth)
        .height(this.barB)
        .borderRadius(this.barWidth / 2)
        .backgroundColor(this.barColor ?? appState.accentColor)
      Column()
        .width(this.barWidth)
        .height(this.barC)
        .borderRadius(this.barWidth / 2)
        .backgroundColor(this.barColor ?? appState.accentColor)
      Column()
        .width(this.barWidth)
        .height(this.barD)
        .borderRadius(this.barWidth / 2)
        .backgroundColor(this.barColor ?? appState.accentColor)
    }
    .height(this.barMaxHeight)
    .alignItems(VerticalAlign.Bottom)
    .onAppear((): void => {
      this.startBars();
    })
  }

  @Monitor('fxActive')
  onActiveChange(): void {
    if (this.fxActive) {
      this.startBars();
    } else {
      this.getUIContext().animateTo({ duration: 0 }, (): void => {
        this.barA = this.barMinHeight;
        this.barB = this.barMinHeight;
        this.barC = this.barMinHeight;
        this.barD = this.barMinHeight;
      });
    }
  }

  private startBars(): void {
    if (!this.fxActive) {
      return;
    }
    const base: number = this.barMinHeight;
    const span: number = this.barMaxHeight - base;
    const ui = this.getUIContext();
    ui.animateTo({
      duration: 460,
      curve: Curve.EaseInOut,
      iterations: -1,
      playMode: PlayMode.Alternate,
    }, (): void => {
      this.barA = base + span;
    });
    ui.animateTo({
      duration: 620,
      delay: 90,
      curve: Curve.EaseInOut,
      iterations: -1,
      playMode: PlayMode.Alternate,
    }, (): void => {
      this.barB = base + span * 0.68;
    });
    ui.animateTo({
      duration: 540,
      delay: 170,
      curve: Curve.EaseInOut,
      iterations: -1,
      playMode: PlayMode.Alternate,
    }, (): void => {
      this.barC = base + span * 0.88;
    });
    ui.animateTo({
      duration: 700,
      delay: 40,
      curve: Curve.EaseInOut,
      iterations: -1,
      playMode: PlayMode.Alternate,
    }, (): void => {
      this.barD = base + span * 0.56;
    });
  }
}

/**
 * 5. 呼吸脉冲圆点：实心圆点 + 向外扩散淡出的光环（更新中 / 热播 / 直播标记）。
 * 只动画一个光环节点的 scale + opacity，开销极低。
 */
@ComponentV2
export struct FqPulseDot {
  /** 动画开关。 */
  @Param fxActive: boolean = true;
  /** 圆点直径（vp）。 */
  @Param dotSize: number = 6;
  /** 光环直径（vp，也是组件占位尺寸）。 */
  @Param ringSizeValue: number = 16;
  /** 圆点与光环颜色（undefined 跟随主题色）。 */
  @Param dotColor: ResourceColor | undefined = undefined;
  /** 扩散进度（0-1）。 */
  @Local ringProgress: number = 0;

  build() {
    Stack() {
      Column()
        .width(this.ringSizeValue)
        .height(this.ringSizeValue)
        .borderRadius(this.ringSizeValue / 2)
        .border({ width: 1.5, color: this.dotColor ?? appState.accentColor })
        .scale({ x: 0.55 + this.ringProgress * 0.8, y: 0.55 + this.ringProgress * 0.8 })
        .opacity((1 - this.ringProgress) * 0.85)
      Column()
        .width(this.dotSize)
        .height(this.dotSize)
        .borderRadius(this.dotSize / 2)
        .backgroundColor(this.dotColor ?? appState.accentColor)
    }
    .width(this.ringSizeValue)
    .height(this.ringSizeValue)
    .alignContent(Alignment.Center)
    .onAppear((): void => {
      this.startPulse();
    })
  }

  @Monitor('fxActive')
  onActiveChange(): void {
    if (this.fxActive) {
      this.startPulse();
    } else {
      this.getUIContext().animateTo({ duration: 0 }, (): void => {
        this.ringProgress = 0;
      });
    }
  }

  private startPulse(): void {
    if (!this.fxActive) {
      return;
    }
    this.ringProgress = 0;
    this.getUIContext().animateTo({
      duration: 1600,
      curve: Curve.Linear,
      iterations: -1,
      playMode: PlayMode.Normal,
    }, (): void => {
      this.ringProgress = 1;
    });
  }
}

/**
 * 6. 按压回弹卡片容器：按住轻微缩小、松手弹簧回弹，同时主题色光晕阴影加深。
 * 内容经尾随闭包传入；圆角与裁剪由本组件统一处理，点击走 onTap 回调。
 * 仅按压瞬间有动画，静止态零开销。
 */
@ComponentV2
export struct FqPressCard {
  /** 卡片宽度（默认铺满，宿主可传固定值）。 */
  @Param fxWidth: Length = '100%';
  /** 卡片圆角（vp）。 */
  @Param fxCornerRadius: number = 16;
  /** 按压缩放比例（建议 0.94-0.98）。 */
  @Param pressScaleValue: number = 0.965;
  /** 是否开启主题色光晕阴影。 */
  @Param fxGlow: boolean = true;
  /** 是否裁剪内容（圆角封面等建议开启）。 */
  @Param fxClipContent: boolean = true;
  /** 点击回调。 */
  @Event onTap: () => void = (): void => {
  }
  /** 卡片内容（尾随闭包传入）。 */
  @BuilderParam fxContent: () => void = fqFxEmptyBuilder;
  /** 是否处于按压态。 */
  @Local pressed: boolean = false;

  build() {
    Stack() {
      this.fxContent()
    }
    .width(this.fxWidth)
    .borderRadius(this.fxCornerRadius)
    .clip(this.fxClipContent)
    .scale({ x: this.pressed ? this.pressScaleValue : 1, y: this.pressed ? this.pressScaleValue : 1 })
    .shadow({
      radius: this.fxGlow ? (this.pressed ? 20 : 8) : 0,
      color: this.fxGlow ? FqColorUtils.withOpacity(appState.accentColor, this.pressed ? 0.36 : 0.14) : '#00000000',
      offsetY: this.pressed ? 8 : 3,
    })
    .onTouch((event: TouchEvent): void => {
      this.handleTouch(event);
    })
    .onClick((): void => {
      this.onTap();
    })
  }

  private handleTouch(event: TouchEvent): void {
    if (event.type === TouchType.Down) {
      this.setPressed(true);
    } else if (event.type === TouchType.Up || event.type === TouchType.Cancel) {
      this.setPressed(false);
    }
  }

  private setPressed(value: boolean): void {
    if (this.pressed === value) {
      return;
    }
    this.getUIContext().animateTo({
      duration: value ? 110 : 340,
      curve: value ? Curve.EaseOut : curves.springCurve(10, 1, 228, 30),
    }, (): void => {
      this.pressed = value;
    });
  }
}
