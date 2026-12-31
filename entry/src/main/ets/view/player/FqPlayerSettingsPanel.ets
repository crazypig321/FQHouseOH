/**
 * 播放设置面板（公共 FqSettingRow 设置行 List：倍速滑杆/解码方式菜单/铺满屏幕菜单/离线缓存/
 * 听视频/弹幕开关/弹幕设置 + 底部独立分组的分享/流转）：设置 sheet（浅色）与横屏全屏侧边栏
 * （深色）共用，dark 控配色。
 * 行点击/滑杆/开关经 @Event 回调宿主（PlayerPage 持有播放器与业务状态）。
 */
import { FqSettingRow } from '../FqSettingRow';
import { FqMenu, FqMenuItem } from '../CommonMenu';
import { appState } from '../../entryability/AppState';
import { FQ_VIDEO_LONG_PRESS_SPEED_PRESETS } from '../../core/FqAppSettingsStore';
import { FqColorUtils } from '../../utils/FqColorUtils';
import {
  FQ_DARK_CARD_BG,
  FQ_DARK_DIVIDER,
  FQ_DARK_TERTIARY_TEXT,
  FQ_DARK_TRACK,
  FQ_SPEED_MATCH_TOLERANCE,
  FQ_SPEED_SLIDER_MAX,
  FQ_SPEED_STEPS,
  fqSpeedIndexOf,
  fqSpeedStepLabel,
  fqSpeedSteps,
} from './FqSpeedKit';

/** 解码方式菜单锚点（右侧当前值 + 箭头触发）。 */
const FQ_SETTINGS_HWDEC_ANCHOR_ID: string = 'player_settings_hwdec_anchor';
/** 铺满屏幕菜单锚点（右侧当前值 + 箭头）。 */
const FQ_SETTINGS_FILL_ANCHOR_ID: string = 'player_settings_fill_anchor';
/** 右侧屏幕长按倍数菜单锚点（右侧当前值 + 箭头）。 */
const FQ_SETTINGS_BOOST_ANCHOR_ID: string = 'player_settings_boost_anchor';

/** 播放设置行描述（key 决定右侧控件：speed 滑杆 / cache、listen、danmakuSettings 箭头 / danmaku 开关）。 */
class FqSettingItem {
  readonly key: string;
  readonly title: string;
  readonly icon: Resource;
  readonly iconRotate: number;

  constructor(key: string, title: string, icon: Resource, iconRotate: number = 0) {
    this.key = key;
    this.title = title;
    this.icon = icon;
    this.iconRotate = iconRotate;
  }
}

@ComponentV2
export struct FqPlayerSettingsPanel {
  /** 深色宿主（横屏全屏侧边栏）配色开关；浅色（设置 sheet）为 false。 */
  @Param dark: boolean = false;
  /** mpv 当前倍速。 */
  @Param speed: number = 1;
  /** 倍速滑杆拖动预览值（-1 未拖动；拖动中文案实时跟随，松手提交 mpv）。 */
  @Param speedPreview: number = -1;
  /** 弹幕开关。 */
  @Param danmakuOn: boolean = true;
  /** 解码方式（true 硬解 ohcodec / false 软解 FFmpeg）。 */
  @Param hwdecOn: boolean = true;
  /** 画面铺满（true 铺满屏幕 cover 撑满裁溢出 / false 原始尺寸留黑边）。 */
  @Param fillScreen: boolean = false;
  /** 右侧屏幕长按加速倍数（默认 2）。 */
  @Param longPressBoostSpeed: number = 2;
  /** 倍速松手/点按提交（宿主调 mpv setSpeed）。 */
  @Event speedCommit: (value: number) => void = (_value: number): void => {};
  /** 倍速拖动预览（宿主更新 speedPreview 驱动文案高亮）。 */
  @Event speedPreviewChange: (value: number) => void = (_value: number): void => {};
  /** 弹幕开关切换（宿主 toggleDanmaku，含官方 Toast 文案）。 */
  @Event danmakuToggle: (on: boolean) => void = (_on: boolean): void => {};
  /** 解码方式切换（宿主 setHwDecode：mpv 运行时切 hwdec + 持久化）。 */
  @Event hwdecToggle: (on: boolean) => void = (_on: boolean): void => {};
  /** 画面铺满切换（宿主 setFillScreen：全屏画面矩形 cover/contain + 持久化）。 */
  @Event fillToggle: (fill: boolean) => void = (_fill: boolean): void => {};
  /** 右侧屏幕长按倍数切换（宿主 setLongPressBoostSpeed：更新长按快进倍数 + 持久化）。 */
  @Event longPressBoostChange: (speed: number) => void = (_speed: number): void => {};
  /** 设置行点击（cache/listen/share/danmakuSettings；倍速/弹幕行右侧控件自理）。 */
  @Event rowClick: (key: string) => void = (_key: string): void => {};

  build() {
    List({ space: 12 }) {
      ListItemGroup() {
        ForEach(this.settingItems(), (item: FqSettingItem) => {
          this.SettingRowItem(item)
        }, (item: FqSettingItem) => item.key)
      }
      .borderRadius(14)
      .backgroundColor(this.dark ? FQ_DARK_CARD_BG : $r('sys.color.comp_background_list_card'))
      .divider({
        strokeWidth: 0.5,
        color: this.dark ? FQ_DARK_DIVIDER : $r('sys.color.comp_divider'),
        startMargin: 48,
        endMargin: 14
      })

      // 分享/流转：底部独立分组，与上面设置条目隔开
      ListItemGroup() {
        ForEach(this.shareItems(), (item: FqSettingItem) => {
          this.SettingRowItem(item)
        }, (item: FqSettingItem) => item.key)
      }
      .borderRadius(14)
      .backgroundColor(this.dark ? FQ_DARK_CARD_BG : $r('sys.color.comp_background_list_card'))
      .divider({
        strokeWidth: 0.5,
        color: this.dark ? FQ_DARK_DIVIDER : $r('sys.color.comp_divider'),
        startMargin: 48,
        endMargin: 14
      })
    }
    .width('100%')
    .layoutWeight(1)
    .scrollBar(BarState.Off)
    .padding({ right: 20, left: 20 })
    // 深色侧边栏：内容避让状态栏 + 标题栏（浅色 sheet 由 CommonSheet 已 padding 66）
    .contentStartOffset(this.dark ? appState.topRect + 56 : 0)
    .contentEndOffset(appState.bottomRect === 0 ? 16 : appState.bottomRect)
  }

  /** 设置行（两组共用：key 决定右侧控件——speed 滑杆 / hwdec 菜单 / danmaku 开关 / 其余箭头）。 */
  @Builder
  private SettingRowItem(item: FqSettingItem) {
    ListItem() {
      FqSettingRow({
        icon: item.icon,
        iconRotateAngle: item.iconRotate,
        title: item.title,
        tintColor: this.dark ? Color.White : $r('sys.color.font'),
        click: (): void => {
          if (item.key === 'fill') {
            this.openFillMenu();
            return;
          }
          if (item.key === 'boostSpeed') {
            this.openBoostSpeedMenu();
            return;
          }
          this.rowClick(item.key);
        }
      }) {
        if (item.key === 'speed') {
          // 倍速：滑杆切换（轨道分段刻度 + 断点倍速文本标识；拖动实时预览，松手提交 mpv）
          Column({ space: 2 }) {
            Slider({
              value: fqSpeedIndexOf(this.speedPreview >= 0 ? this.speedPreview : this.speed),
              min: 0,
              max: FQ_SPEED_SLIDER_MAX,
              step: 1,
              style: SliderStyle.InSet
            })
              .width('100%')
              .height(30)
              .showSteps(true)
              .stepColor(this.dark ? FQ_DARK_TRACK : $r('sys.color.comp_background_tertiary'))
              .blockColor(appState.accentColor)
              .selectedColor(FqColorUtils.withOpacity(appState.accentColor, 0.2))
              .trackColor(this.dark ? FQ_DARK_TRACK : $r('sys.color.comp_background_tertiary'))
              .onChange((value: number, mode: SliderChangeMode): void => {
                const step: number = FQ_SPEED_STEPS[Math.round(value)];
                if (mode === SliderChangeMode.End || mode === SliderChangeMode.Click) {
                  this.speedCommit(step);
                } else {
                  this.speedPreviewChange(step);
                }
              })

            // 断点倍速文本标识：第 i 档锚定在 i/(档数-1)*100% 处，与滑杆刻度两端对齐
            Row() {
              ForEach(fqSpeedSteps(), (step: number) => {
                Text(fqSpeedStepLabel(step))
                  .fontSize(7)
                  .fontWeight(this.isCurrentSpeedStep(step) ? FontWeight.Bold : FontWeight.Normal)
                  .fontColor(this.isCurrentSpeedStep(step) ? appState.accentColor :
                    (this.dark ? FQ_DARK_TERTIARY_TEXT : $r('sys.color.font_tertiary')))
              }, (step: number) => `${step}`)
            }
            .justifyContent(FlexAlign.SpaceBetween)
            .width('100%')
            .hitTestBehavior(HitTestMode.None)
          }.layoutWeight(1)
        } else if (item.key === 'hwdec') {
          // 解码方式：当前值 + 公共 FqMenu 直选（硬件解码/软件解码，当前方式尾勾；
          // 选中即切 mpv 运行时 hwdec + 持久化，同全屏底栏解码菜单）
          Row({ space: 3 }) {
            Text(this.hwdecOn ? '硬解' : '软解')
              .fontSize(12.5)
              .fontColor(this.dark ? FQ_DARK_TERTIARY_TEXT : $r('sys.color.font_secondary'))
            SymbolGlyph($r('sys.symbol.chevron_right'))
              .fontSize(13)
              .fontColor([this.dark ? FQ_DARK_TERTIARY_TEXT : $r('sys.color.font_tertiary')])
          }
          .id(FQ_SETTINGS_HWDEC_ANCHOR_ID)
          .onClick((): void => {
            this.openHwdecMenu();
          })
        } else if (item.key === 'fill') {
          // 铺满屏幕：当前值 + 箭头（FqMenu 锚点）；整行点击弹菜单直选
          // （铺满屏幕/原始尺寸，当前项尾勾），选中经宿主 setFillScreen 切画面矩形 + 持久化
          Row({ space: 3 }) {
            Text(this.fillScreen ? '铺满屏幕' : '原始尺寸')
              .fontSize(12.5)
              .fontColor(this.dark ? FQ_DARK_TERTIARY_TEXT : $r('sys.color.font_secondary'))
            SymbolGlyph($r('sys.symbol.chevron_right'))
              .fontSize(13)
              .fontColor([this.dark ? FQ_DARK_TERTIARY_TEXT : $r('sys.color.font_tertiary')])
          }
          .id(FQ_SETTINGS_FILL_ANCHOR_ID)
        } else if (item.key === 'boostSpeed') {
          // 右侧屏幕长按倍数：当前值 + 箭头（FqMenu 锚点）；整行点击弹倍数菜单
          Row({ space: 3 }) {
            Text(`${this.longPressBoostSpeed}倍速`)
              .fontSize(12.5)
              .fontColor(this.dark ? FQ_DARK_TERTIARY_TEXT : $r('sys.color.font_secondary'))
            SymbolGlyph($r('sys.symbol.chevron_right'))
              .fontSize(13)
              .fontColor([this.dark ? FQ_DARK_TERTIARY_TEXT : $r('sys.color.font_tertiary')])
          }
          .id(FQ_SETTINGS_BOOST_ANCHOR_ID)
        } else if (item.key === 'danmaku') {
          // 弹幕开关：Switch（宿主 toggleDanmaku，含官方 Toast 文案）
          Toggle({ type: ToggleType.Switch, isOn: this.danmakuOn })
            .selectedColor(appState.accentColor)
            .onChange((isOn: boolean): void => {
              if (isOn !== this.danmakuOn) {
                this.danmakuToggle(isOn);
              }
            })
        } else {
          // 离线缓存/听视频/分享/流转/弹幕设置：跳转箭头
          SymbolGlyph($r('sys.symbol.chevron_right'))
            .fontSize(16)
            .fontColor([this.dark ? '#99FFFFFF' : $r('sys.color.font_tertiary')])
        }
      }
    }
  }

  /** 播放设置行（设置组：key 决定右侧控件——speed 滑杆 / cache、listen、danmakuSettings 箭头 / danmaku 开关）。 */
  private settingItems(): FqSettingItem[] {
    const items: FqSettingItem[] = [
      new FqSettingItem('speed', '倍速', $r('sys.symbol.speed_multiple')),
      new FqSettingItem('boostSpeed', '右侧屏幕长按倍数', $r('sys.symbol.chevron_down_2_circle'), -90),
      new FqSettingItem('hwdec', '解码方式', $r('sys.symbol.video')),
      new FqSettingItem('fill', '铺满屏幕', $r('sys.symbol.arrow_up_left_and_arrow_down_right')),
      new FqSettingItem('cache', '离线缓存', $r('sys.symbol.download')),
      new FqSettingItem('listen', '听视频', $r('sys.symbol.waveform_tv')),
      new FqSettingItem('danmaku', '弹幕开关', $r('sys.symbol.ellipsis_bubble')),
      new FqSettingItem('danmakuSettings', '弹幕设置', $r('sys.symbol.textformat')),
      new FqSettingItem('gestureGuide', '操作说明', $r('sys.symbol.hand_raised_hexagon'))
    ];
    return items;
  }

  /** 分享/流转行（底部独立分组）。 */
  private shareItems(): FqSettingItem[] {
    const items: FqSettingItem[] = [
      new FqSettingItem('share', '分享', $r('sys.symbol.share')),
      new FqSettingItem('continue', '流转', $r('sys.symbol.superdevice'))
    ];
    return items;
  }

  /** 解码方式菜单：公共 FqMenu 档位直选（硬件解码/软件解码，当前方式尾勾）。
   *  选中即经宿主 setHwDecode 切 mpv 运行时 hwdec + 偏好持久化。 */
  private openHwdecMenu(): void {
    const items: Array<FqMenuItem> = [];
    const hwItem: FqMenuItem = new FqMenuItem();
    hwItem.label = '硬件解码';
    if (this.hwdecOn) {
      hwItem.endIcon = $r('sys.symbol.checkmark');
    }
    hwItem.onAction = (): void => {
      this.hwdecToggle(true);
    };
    items.push(hwItem);
    const swItem: FqMenuItem = new FqMenuItem();
    swItem.label = '软件解码';
    if (!this.hwdecOn) {
      swItem.endIcon = $r('sys.symbol.checkmark');
    }
    swItem.onAction = (): void => {
      this.hwdecToggle(false);
    };
    items.push(swItem);
    FqMenu.open(this.getUIContext(), FQ_SETTINGS_HWDEC_ANCHOR_ID, items);
  }

  /** 铺满屏幕菜单：公共 FqMenu 档位直选（铺满屏幕/原始尺寸，当前项尾勾）。
   *  选中即经宿主 setFillScreen 切全屏画面矩形 cover/contain + 偏好持久化。 */
  private openFillMenu(): void {
    const items: Array<FqMenuItem> = [];
    const fillItem: FqMenuItem = new FqMenuItem();
    fillItem.label = '铺满屏幕';
    if (this.fillScreen) {
      fillItem.endIcon = $r('sys.symbol.checkmark');
    }
    fillItem.onAction = (): void => {
      this.fillToggle(true);
    };
    items.push(fillItem);
    const originItem: FqMenuItem = new FqMenuItem();
    originItem.label = '原始尺寸';
    if (!this.fillScreen) {
      originItem.endIcon = $r('sys.symbol.checkmark');
    }
    originItem.onAction = (): void => {
      this.fillToggle(false);
    };
    items.push(originItem);
    FqMenu.open(this.getUIContext(), FQ_SETTINGS_FILL_ANCHOR_ID, items);
  }

  /** 右侧屏幕长按倍数菜单：公共 FqMenu 档位直选（1.5/2/3/4 倍速，当前项尾勾）。 */
  private openBoostSpeedMenu(): void {
    const items: Array<FqMenuItem> = [];
    for (const speed of FQ_VIDEO_LONG_PRESS_SPEED_PRESETS) {
      const boostItem: FqMenuItem = new FqMenuItem();
      boostItem.label = `${speed}倍速`;
      if (Math.abs(speed - this.longPressBoostSpeed) < 0.01) {
        boostItem.endIcon = $r('sys.symbol.checkmark');
      }
      boostItem.onAction = (): void => {
        this.longPressBoostChange(speed);
      };
      items.push(boostItem);
    }
    FqMenu.open(this.getUIContext(), FQ_SETTINGS_BOOST_ANCHOR_ID, items);
  }

  /** 断点倍速高亮判定（当前值取拖动预览优先；容差内视为命中该断点）。 */
  private isCurrentSpeedStep(step: number): boolean {
    const value: number = this.speedPreview >= 0 ? this.speedPreview : this.speed;
    return Math.abs(value - step) < FQ_SPEED_MATCH_TOLERANCE;
  }
}
