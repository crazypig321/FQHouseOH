/**
 * 应用设置页（主 Tab 第四页 + 我的-应用设置入口共用，@Param isTab 区分）：
 * - 外观：深色模式（跟随系统/浅色/深色，FqMenu 档位直选，即时生效）；
 *   启动默认展示页（首页/书架/我的/设置，FqMenu 直选，下次冷启动生效）；
 *   启用短剧页开关（关=底部隐藏短剧页签，即时生效）；
 *   悬浮底栏跟随滑动显隐开关（关=滚动时保持显示，即时生效）；
 * - 播放：开启后台播放开关（开=支持后台播放，关=无法后台播放）；
 * - 数据：缓存与管理入口、备份与恢复入口、清除所有数据（确认弹窗提示重启，清全部 KV/缓存/设置后 restartApp）；
 * - 服务：本地接口入口（状态/自测、地址与局域网共享、可用端点，ApiServicePage）+ 运行日志入口；
 * - 关于：关于我们入口。
 */

import { CommonNav } from '../view/CommonNav';
import { FQ_ROW_DIVIDER_INSET, FQ_TITLE_BAR_INSET } from '../view/FqPageConst';
import { FqMenu, FqMenuItem } from '../view/CommonMenu';
import { FqPulseDot } from '../view/FqMotionFX';
import { FqLegadoPrefs, FQ_LEGADO_CHAPTER_PRELOAD_OPTIONS, FQ_LEGADO_CONCURRENCY_OPTIONS,
  FQ_LEGADO_DEFAULT_CHAPTER_PRELOAD, FQ_LEGADO_DEFAULT_CONCURRENCY } from '../core/FqLegadoPrefs';
import { common, Want } from '@kit.AbilityKit';
import { FqTitleBarOptions, ROUTE_ABOUT, ROUTE_API_SERVICE, ROUTE_CACHE_MANAGE, ROUTE_LOGS, ROUTE_BACKUP, ROUTE_TTS_SETTINGS, ROUTE_TTS_ENGINES, ROUTE_VOICE_CASTS, ROUTE_PROFILE, ROUTE_TIPS, ROUTE_LEGADO_SOURCES, ROUTE_REPLACE_RULES, ROUTE_READER_THEMES } from '../model/FqNavModels';
import { fqDockAutoHide } from '../utils/FqDockAutoHide';
import { NavPathUtils } from '../utils/NavPathUtils';
import {
  FQ_THEME_DARK,
  FQ_THEME_FOLLOW,
  FQ_THEME_LIGHT,
  FQ_HOME_STYLE_SPOTLIGHT,
  FQ_HOME_STYLE_RANK,
  FQ_HOME_STYLE_BOTH,
  FQ_HOME_STYLE_MAX,
  FQ_MINE_STYLE_MINE_WITH_SETTINGS,
  FQ_MINE_STYLE_SETTINGS_WITH_MINE,
  FQ_MINE_STYLE_SEPARATE,
  FQ_MINE_STYLE_MAX,
  FQ_DIRECT_READ_OFF,
  FQ_DIRECT_READ_GLOBAL,
  FqAppSettingsStore,
} from '../core/FqAppSettingsStore';
import { FqReaderStore } from '../core/FqReaderStore';
import { FQ_THEME_COLOR_OPTIONS, fqThemeColorOf, fqThemeColorNameOf } from '../core/FqThemeColors';
import { FqDataCleaner } from '../core/FqDataCleaner';
import { FqUpdateChecker } from '../core/FqUpdateChecker';
import { DialogManager, FqCustomColorResult } from '../utils/DialogUtils';
import { FqSmartReach } from '../utils/FqSmartReach';
import { FqColorUtils } from '../utils/FqColorUtils';
import { MENU_CONFIG, fqVisibleTabIndexes, SETTINGS_TAB_INDEX, fqIsMainTabActive } from '../model/FqTabsModels';
import { appState } from '../entryability/AppState';

/** 滚动内容末尾偏移：悬浮底栏 56 + 底部悬浮边距 28。 */
const FQ_SETTINGS_BOTTOM_INSET: number = 84;
const FQ_THEME_ANCHOR_ID: string = 'settings_theme_anchor';
const FQ_THEME_COLOR_ANCHOR_ID: string = 'settings_theme_color_anchor';
const FQ_STARTUP_TAB_ANCHOR_ID: string = 'settings_startup_tab_anchor';
const FQ_HOME_STYLE_ANCHOR_ID: string = 'settings_home_style_anchor';
const FQ_MINE_STYLE_ANCHOR_ID: string = 'settings_mine_style_anchor';
const FQ_LEGADO_CONCURRENCY_ANCHOR_ID: string = 'settings_legado_concurrency_anchor';
const FQ_LEGADO_PRELOAD_ANCHOR_ID: string = 'settings_legado_preload_anchor';
const FQ_VIDEO_SOURCE_ANCHOR_ID: string = 'settings_video_source_anchor';
const FQ_HG_SIGN_ANCHOR_ID: string = 'settings_hg_sign_anchor';
const FQ_DIRECT_READ_ANCHOR_ID: string = 'settings_direct_read_anchor';
const FQ_LISTEN_CONTROL_ANCHOR_ID: string = 'settings_listen_control_anchor';
/** 深色模式档位文案（下标即档位值）。 */
const FQ_THEME_LABELS: string[] = ['跟随系统', '浅色', '深色'];
/** 首页样式档位文案（下标即档位值）。 */
const FQ_HOME_STYLE_LABELS: string[] = ['今日焦点', '排行榜', '今日焦点和排行榜共存'];
/** 我的、设置页面显示样式档位文案（下标即档位值）。 */
const FQ_MINE_STYLE_LABELS: string[] = ['我的含设置入口', '设置含我的入口', '我的和设置单独显示'];
/** 视频播放源档位文案（false 自动切换 = 智能选源异常回退；true 默认源 = 固定单一链路）。 */
const FQ_VIDEO_SOURCE_LABELS: string[] = ['自动切换', '默认源'];
/** 取密方式档位文案（false 默认签名速度快 = 常规线路失败后 SDK 实时签名兜底；
 * true 特殊签名 = 模拟官方 SDK 实时签名优先，风控收紧时更稳）。 */
const FQ_HG_SIGN_LABELS: string[] = ['默认', '特殊'];
/** 点击书籍直接进入阅读档位文案（下标即档位值：0 关闭 / 1 仅书架 / 2 全局）。 */
const FQ_DIRECT_READ_LABELS: string[] = ['关闭', '仅作用于书架', '全局生效'];
/** 听书播控样式档位文案（'ball' 播控球 / 'bottom' 阅读页底部胶囊）。 */
const FQ_LISTEN_CONTROL_STYLE_OPTIONS: string[] = ['ball', 'bottom'];
const FQ_LISTEN_CONTROL_LABELS: string[] = ['播控球', '底部胶囊'];

@Builder
function fqSettingsEmptyContent() {
}

/** 设置分组卡片壳（ProfilePage 卡片体系：comp_background_list_card + 深色描边）。 */
@ComponentV2
struct FqSettingsCard {
  @BuilderParam content: () => void = fqSettingsEmptyContent;

  build() {
    Column() {
      this.content()
    }
    .borderRadius(16)
    .backgroundColor($r('sys.color.comp_background_list_card'))
    .border({ width: 0.6, color: appState.isDark ? $r('sys.color.comp_divider') : Color.Transparent })
    .width('100%')
  }
}

@ComponentV2
export struct SettingsPage {
  /** Tab 模式（主 Tab 第四页）：隐藏返回、双击回顶；路由推入时默认 false（带返回）。 */
  @Param isTab: boolean = false;
  private scroller: Scroller = new Scroller();
  @Local themeMode: number = FQ_THEME_FOLLOW;
  @Local backgroundAudio: boolean = true;
  @Local pipVideo: boolean = false;
  @Local fanqieOnly: boolean = true;
  /** hg源签名方式（false 默认签名 / true 特殊签名；偏好经 FqAppSettingsStore 持久化）。 */
  @Local hgSignSdk: boolean = false;
  /** 跨季续播（开 = 本季最后一集播完自动接播同系列下一季）。 */
  @Local crossSeasonNext: boolean = false;
  @Local startupTab: number = 0;
  @Local homeStyle: number = FQ_HOME_STYLE_SPOTLIGHT;
  @Local mineSettingsStyle: number = FQ_MINE_STYLE_SEPARATE;
  /** 点击书籍直接进入阅读档位（0 关闭 / 1 仅书架 / 2 全局生效）。 */
  @Local directReadMode: number = FQ_DIRECT_READ_OFF;
  /** 加入书架时可选分组（开 = 加入书架前弹分组选择；关 = 直接加入书架「全部」）。 */
  @Local addShelfPickGroup: boolean = false;
  /** 听书播控样式（'ball' 播控球（默认）/ 'bottom' 阅读页底部胶囊；仅影响阅读页）。 */
  @Local listenControlStyle: string = 'ball';
  /** 书源搜索并发数（fq_legado_prefs；默认 16，聚合搜索/换源搜索同时请求的书源数）。 */
  @Local legadoConcurrency: number = FQ_LEGADO_DEFAULT_CONCURRENCY;
  /** 书源小说章节预下载数量（0 = 关闭）。 */
  @Local legadoChapterPreload: number = FQ_LEGADO_DEFAULT_CHAPTER_PRELOAD;

  aboutToAppear(): void {
    this.themeMode = FqAppSettingsStore.getThemeMode();
    this.backgroundAudio = FqAppSettingsStore.isBackgroundAudio();
    this.pipVideo = FqAppSettingsStore.isPipVideoEnabled();
    this.fanqieOnly = FqAppSettingsStore.getVideoFanqieOnly();
    this.hgSignSdk = FqAppSettingsStore.isVideoHgSignSdk();
    this.crossSeasonNext = FqAppSettingsStore.isVideoCrossSeasonNext();
    this.startupTab = FqAppSettingsStore.getStartupTabIndex();
    this.homeStyle = FqAppSettingsStore.getHomeStyle();
    this.mineSettingsStyle = FqAppSettingsStore.getMineSettingsStyle();
    this.directReadMode = FqAppSettingsStore.getDirectReadMode();
    this.addShelfPickGroup = FqAppSettingsStore.isAddShelfPickGroupEnabled();
    this.listenControlStyle = FqAppSettingsStore.getListenControlStyle();
    this.legadoConcurrency = FqLegadoPrefs.concurrency(getContext(this));
    this.legadoChapterPreload = FqLegadoPrefs.chapterPreload(getContext(this));
    // 进入设置页静默检查更新（会话内节流，与关于页共用）：
    // 发现新版本时「关于」条目显示红点，无新版本时清空红点
    FqUpdateChecker.checkLatestSilently();
  }

  build() {
    CommonNav({
      titleBarOp: FqTitleBarOptions('应用设置', false),
      embedded: this.isTab,
      isHideBackButton: this.isTab,
      scroller: this.scroller,
      doubleTapToTop: this.isTab,
      scrollToTopYOffset: - appState.topRect - FQ_TITLE_BAR_INSET,
    }) {
      // List 分组懒建：每个分组卡片是一个 ListItem，仅构建可视区分组（设置项多时滚动不掉帧）
      List({ space: 12, scroller: this.scroller }) {
        // 「设置含我的入口」样式：我的 Tab 已隐藏，设置页顶部补「用户」区入口进我的页
        if (this.mineSettingsStyle === FQ_MINE_STYLE_SETTINGS_WITH_MINE) {
          ListItem() {
            this.SectionHeader('用户')
          }
          ListItem() {
            FqSettingsCard() {
              this.SettingRow($r('sys.symbol.person'), '#FF8B5CF6', '我的',
                '阅读热力图、最近阅读与视听统计', '', true,
                (): void => {
                  NavPathUtils.push(ROUTE_PROFILE);
                })
            }
          }
        }
        ListItem() {
          this.SectionHeader('外观')
        }
        ListItem() {
          FqSettingsCard() {
            this.ThemeRow()
            this.RowDivider()
            this.ThemeColorRow()
            this.RowDivider()
            this.SmartReachRow()
            this.RowDivider()
            this.StartupTabRow()
            this.RowDivider()
            this.HomeStyleRow()
            this.RowDivider()
            this.MineSettingsStyleRow()
            this.RowDivider()
            this.DramaPageRow()
            this.RowDivider()
            this.TabBarFollowScrollRow()
            this.RowDivider()
            this.SettingRow($r('sys.symbol.paintpalette'), '#FF8B5CF6', '阅读主题',
              '新建、导入导出与管理自定义阅读主题', '', true,
              (): void => {
                NavPathUtils.push(ROUTE_READER_THEMES);
              })
          }
        }

        ListItem() {
          this.SectionHeader('阅读与播放')
        }
        ListItem() {
          FqSettingsCard() {
            this.DirectReadRow()
            this.RowDivider()
            this.VolumeKeyPagingRow()
            this.RowDivider()
            this.AddShelfPickGroupRow()
            this.RowDivider()
            this.BackgroundAudioRow()
            this.RowDivider()
            this.ListenControlRow()
            this.RowDivider()
            this.PipVideoRow()
            this.RowDivider()
            this.CrossSeasonRow()
            this.RowDivider()
            this.VideoSourceRow()
            this.RowDivider()
            this.HgSignRow()
          }
        }

        ListItem() {
          this.SectionHeader('Legado 书源')
        }
        ListItem() {
          FqSettingsCard() {
            this.SettingRow($r('sys.symbol.book_pages'), '#FF3B82F6', '书源管理',
              '导入并管理 Legado（开源阅读）书源', '', true,
              (): void => {
                NavPathUtils.push(ROUTE_LEGADO_SOURCES);
              })
            this.RowDivider()
            this.LegadoExploreTabRow()
            this.RowDivider()
            this.LegadoConcurrencyRow()
            this.RowDivider()
            this.LegadoChapterPreloadRow()
            this.RowDivider()
            this.SettingRow($r('sys.symbol.textformat'), '#FF8B5CF6', '正文规则',
              '阅读时按规则替换正文内容（支持正则）', '', true,
              (): void => {
                NavPathUtils.push(ROUTE_REPLACE_RULES);
              })
          }
        }

        ListItem() {
          this.SectionHeader('TTS听书')
        }
        ListItem() {
          FqSettingsCard() {
            this.SettingRow($r('sys.symbol.waveform_headphones'), '#FF8B5CF6', '离线朗读',
              '朗读音色下载与语速设置', '', true,
              (): void => {
                NavPathUtils.push(ROUTE_TTS_SETTINGS);
              })
            this.RowDivider()
            this.SettingRow($r('sys.symbol.waveform_1'), '#FF3B82F6', 'TTS 引擎',
              'httpTTS 在线朗读引擎导入与管理', '', true,
              (): void => {
                NavPathUtils.push(ROUTE_TTS_ENGINES);
              })
            this.RowDivider()
            this.SettingRow($r('sys.symbol.person_2'), '#FF0EA5E9', '分角色朗读',
              '分角色朗读方案、音色分配与 AI 说话人识别', '', true,
              (): void => {
                NavPathUtils.push(ROUTE_VOICE_CASTS);
              })
          }
        }

        ListItem() {
          this.SectionHeader('数据')
        }
        ListItem() {
          FqSettingsCard() {
            this.SettingRow($r('sys.symbol.externaldrive'), '#FF3B82F6', '缓存与管理', '章节 / 剧集 / 听书 / 漫画离线缓存', '', true,
              (): void => {
                NavPathUtils.push(ROUTE_CACHE_MANAGE);
              })
            this.RowDivider()
            this.SettingRow($r('sys.symbol.archivebox'), '#FFF59E0B', '备份与恢复', '导出或恢复收藏、进度与已看剧集', '', true,
              (): void => {
                NavPathUtils.push(ROUTE_BACKUP);
              })
            this.RowDivider()
            this.SettingRow($r('sys.symbol.trash'), '#FFF43F5E', '清除所有数据', '清空全部记录、缓存与设置，完成后重启应用', '', true,
              (): void => {
                this.confirmClearAllData();
              })
          }
        }

        ListItem() {
          this.SectionHeader('服务')
        }
        ListItem() {
          FqSettingsCard() {
            this.SettingRow($r('sys.symbol.scope'), '#FF0EA5E9', '本地接口',
              '本地接口地址与可用端点', '', true,
              (): void => {
                NavPathUtils.push(ROUTE_API_SERVICE);
              })
            this.RowDivider()
            this.SettingRow($r('sys.symbol.list_bullet'), '#FF8B5CF6', '日志', '查看应用与核心运行日志', '', true,
              (): void => {
                NavPathUtils.push(ROUTE_LOGS);
              })
          }
        }

        ListItem() {
          this.SectionHeader('关于')
        }
        ListItem() {
          FqSettingsCard() {
            this.AboutEntryRow()
            this.RowDivider()
            this.SettingRow($r('sys.symbol.lightbulb'), '#FFF59E0B', '使用技巧',
              '双击标题栏回顶、书架批量操作、播放源等技巧说明', '', true,
              (): void => {
                NavPathUtils.push(ROUTE_TIPS);
              })
          }
        }
      }
      .cachedCount(4)
      .padding({ left: 16, right: 16 })
      .scrollBar(BarState.Off)
      .edgeEffect(EdgeEffect.Spring)
      .contentStartOffset(appState.topRect + FQ_TITLE_BAR_INSET)
      .contentEndOffset(appState.bottomRect + FQ_SETTINGS_BOTTOM_INSET)
      .onDidScroll(() => {
        if (this.isTab && fqIsMainTabActive(SETTINGS_TAB_INDEX)) {
          fqDockAutoHide.onVerticalOffset(this.scroller.currentOffset()?.yOffset ?? 0, this.scroller.isAtEnd());
        }
      })
      .onReachEnd(() => {
        if (this.isTab) {
          fqDockAutoHide.suppressExpand(800);
        }
      })
      .width('100%')
      .height('100%')
    }
  }

  /** 启动默认展示页菜单：首页/书架/我的/设置 四选项（主 Tab 同名），选中打勾，下次冷启动生效。 */
  private openStartupTabMenu(): void {
    const items: FqMenuItem[] = [];
    const visible: number[] = fqVisibleTabIndexes(appState.mineSettingsStyle);
    for (let index: number = 0; index < MENU_CONFIG.length; index++) {
      // 当前显示样式 / 短剧页开关下被隐藏的页签不出现在选项里
      if (visible.indexOf(index) < 0) {
        continue;
      }
      const item: FqMenuItem = new FqMenuItem();
      item.label = MENU_CONFIG[index].label;
      if (index === this.startupTab) {
        item.endIcon = $r('sys.symbol.checkmark');
      }
      const picked: number = index;
      item.onAction = (): void => {
        this.applyStartupTab(picked);
      };
      items.push(item);
    }
    FqMenu.open(this.getUIContext(), FQ_STARTUP_TAB_ANCHOR_ID, items);
  }

  private applyStartupTab(index: number): void {
    this.startupTab = index;
    FqAppSettingsStore.setStartupTabIndex(index);
  }

  /** 首页样式菜单：今日焦点/排行榜/共存 三选项（当前档尾勾，点击即时切换）。 */
  private openHomeStyleMenu(): void {
    const items: FqMenuItem[] = [];
    const styles: number[] = [FQ_HOME_STYLE_SPOTLIGHT, FQ_HOME_STYLE_RANK, FQ_HOME_STYLE_BOTH];
    for (const style of styles) {
      const item: FqMenuItem = new FqMenuItem();
      item.label = FQ_HOME_STYLE_LABELS[style];
      if (style === this.homeStyle) {
        item.endIcon = $r('sys.symbol.checkmark');
      }
      const picked: number = style;
      item.onAction = (): void => {
        this.applyHomeStyle(picked);
      };
      items.push(item);
    }
    FqMenu.open(this.getUIContext(), FQ_HOME_STYLE_ANCHOR_ID, items);
  }

  private applyHomeStyle(style: number): void {
    if (style < 0 || style > FQ_HOME_STYLE_MAX) {
      return;
    }
    this.homeStyle = style;
    FqAppSettingsStore.setHomeStyle(style);
  }

  /** 点击书籍直接进入阅读菜单：关闭/仅作用于书架/全局生效 三档（当前档尾勾，点击即时生效）。 */
  private openDirectReadMenu(): void {
    const items: FqMenuItem[] = [];
    for (let mode: number = FQ_DIRECT_READ_OFF; mode <= FQ_DIRECT_READ_GLOBAL; mode++) {
      const item: FqMenuItem = new FqMenuItem();
      item.label = FQ_DIRECT_READ_LABELS[mode];
      if (mode === this.directReadMode) {
        item.endIcon = $r('sys.symbol.checkmark');
      }
      const picked: number = mode;
      item.onAction = (): void => {
        this.applyDirectReadMode(picked);
      };
      items.push(item);
    }
    FqMenu.open(this.getUIContext(), FQ_DIRECT_READ_ANCHOR_ID, items);
  }

  private applyDirectReadMode(mode: number): void {
    if (mode < FQ_DIRECT_READ_OFF || mode > FQ_DIRECT_READ_GLOBAL) {
      return;
    }
    this.directReadMode = mode;
    FqAppSettingsStore.setDirectReadMode(mode);
  }

  /** 我的、设置页面显示样式菜单：三选项（当前档尾勾，点击即时生效）。 */
  private openMineSettingsStyleMenu(): void {
    const items: FqMenuItem[] = [];
    const styles: number[] =
      [FQ_MINE_STYLE_MINE_WITH_SETTINGS, FQ_MINE_STYLE_SETTINGS_WITH_MINE, FQ_MINE_STYLE_SEPARATE];
    for (const style of styles) {
      const item: FqMenuItem = new FqMenuItem();
      item.label = FQ_MINE_STYLE_LABELS[style];
      if (style === this.mineSettingsStyle) {
        item.endIcon = $r('sys.symbol.checkmark');
      }
      const picked: number = style;
      item.onAction = (): void => {
        this.applyMineSettingsStyle(picked);
      };
      items.push(item);
    }
    FqMenu.open(this.getUIContext(), FQ_MINE_STYLE_ANCHOR_ID, items);
  }

  private applyMineSettingsStyle(style: number): void {
    if (style < 0 || style > FQ_MINE_STYLE_MAX) {
      return;
    }
    this.mineSettingsStyle = style;
    FqAppSettingsStore.setMineSettingsStyle(style);
  }

  private openThemeMenu(): void {
    const items: FqMenuItem[] = [];
    const modes: number[] = [FQ_THEME_FOLLOW, FQ_THEME_LIGHT, FQ_THEME_DARK];
    for (const mode of modes) {
      const item: FqMenuItem = new FqMenuItem();
      item.label = FQ_THEME_LABELS[mode];
      if (mode === this.themeMode) {
        item.endIcon = $r('sys.symbol.checkmark');
      }
      const picked: number = mode;
      item.onAction = (): void => {
        this.applyThemeMode(picked);
      };
      items.push(item);
    }
    FqMenu.open(this.getUIContext(), FQ_THEME_ANCHOR_ID, items);
  }

  private applyThemeMode(mode: number): void {
    this.themeMode = mode;
    FqAppSettingsStore.setThemeMode(mode);
  }

  /** 主题色菜单：色板 + 名称 + 选中勾（点击即时切换全局高亮色；自定义颜色开 HSB 取色器）。 */
  private openThemeColorMenu(): void {
    const items: FqMenuItem[] = [];
    for (const option of FQ_THEME_COLOR_OPTIONS) {
      const item: FqMenuItem = new FqMenuItem();
      item.label = option.name;
      if (option.key === 'custom') {
        item.swatch = FqAppSettingsStore.getThemeCustomColor();
        item.onAction = (): void => {
          this.openCustomColorPicker();
        };
      } else {
        item.swatch = fqThemeColorOf(option.key);
        const picked: string = option.key;
        item.onAction = (): void => {
          FqAppSettingsStore.setThemeColor(picked);
        };
      }
      if (option.key === FqAppSettingsStore.getThemeColor()) {
        item.endIcon = $r('sys.symbol.checkmark');
      }
      items.push(item);
    }
    FqMenu.open(this.getUIContext(), FQ_THEME_COLOR_ANCHOR_ID, items);
  }

  /** 打开自定义颜色取色器（公共弹窗：底部确认/取消，确认后应用所选颜色）。 */
  private openCustomColorPicker(): void {
    DialogManager.ShowCustomColorPicker(FqAppSettingsStore.getThemeCustomColor(),
      (result: FqCustomColorResult): void => {
        FqAppSettingsStore.setThemeCustomColor(result.hex);
        FqAppSettingsStore.setThemeColor('custom');
      });
  }

  private confirmClearAllData(): void {
    DialogManager.ShowConfirm('清除所有数据',
      '将清空浏览 / 收听 / 观看记录、阅读统计与进度、书架收藏、本地书籍及全部离线缓存，并重置应用设置；已导出到「Download/应用包名」文件夹的文件不受影响；完成后应用将自动重启',
      '清除', (): void => {
        this.performClearAllData();
      });
  }

  /** 执行清除：清空全部 KV 与数据目录后 restartApp 重启（主线程 + 应用获焦时调用）。 */
  private async performClearAllData(): Promise<void> {
    const context: common.UIAbilityContext | null = appState.abilityContext;
    if (context === null) {
      this.toast('清除失败，请稍后重试');
      return;
    }
    this.toast('正在清除数据…');
    const ok: boolean = await FqDataCleaner.clearAll(context);
    if (!ok) {
      this.toast('部分数据清除失败，将在重启后重试清理');
    }
    try {
      const want: Want = {
        bundleName: context.abilityInfo.bundleName,
        abilityName: context.abilityInfo.name,
      };
      context.getApplicationContext().restartApp(want);
    } catch (error) {
      this.toast('清除完成，请手动重启应用');
    }
  }

  @Builder
  private SectionHeader(title: string) {
    Row({ space: 8 }) {
      Column()
        .width(3.5)
        .height(15)
        .borderRadius(2)
        .backgroundColor(appState.accentColor)
      Text(title)
        .fontSize(16)
        .fontWeight(FontWeight.Bold)
        .fontColor($r('sys.color.font_primary'))
    }
    .width('100%')
  }

  @Builder
  private RowDivider() {
    Divider()
      .strokeWidth(0.6)
      .color($r('sys.color.comp_divider'))
      .margin({ left: FQ_ROW_DIVIDER_INSET, right: 12 })
  }

  /** 通用设置行：彩色图标块 + 标题/副标题 + 右侧文案与箭头。 */
  @Builder
  private SettingRow(icon: Resource, tint: string, title: string, subtitle: string,
    rightText: string, showChevron: boolean, onTap: () => void) {
    Row({ space: 12 }) {
      Stack() {
        SymbolGlyph(icon)
          .fontSize(17)
          .fontColor([tint])
      }
      .width(34)
      .height(34)
      .borderRadius(10)
      .backgroundColor(FqColorUtils.withOpacity(tint, 0.12))

      Column({ space: 3 }) {
        Text(title)
          .fontSize(14.5)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('sys.color.font_primary'))
        if (subtitle.length > 0) {
          Text(subtitle)
            .fontSize(11.5)
            .fontColor($r('sys.color.font_secondary'))
        }
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)

      if (rightText.length > 0) {
        Text(rightText)
          .fontSize(12.5)
          .fontColor($r('sys.color.font_secondary'))
          .maxLines(1)
      }
      if (showChevron) {
        SymbolGlyph($r('sys.symbol.chevron_right'))
          .fontSize(13)
          .fontColor([$r('sys.color.font_tertiary')])
      }
    }
    .padding({ left: 14, right: 14, top: 11, bottom: 11 })
    .width('100%')
    .onClick(onTap)
  }

  /** 关于条目行：静默检查发现新版本时「关于」右侧显示红点（颜色同关于页「检查更新」标记）。 */
  @Builder
  private AboutEntryRow() {
    Row({ space: 12 }) {
      Stack() {
        SymbolGlyph($r('sys.symbol.info_circle'))
          .fontSize(17)
          .fontColor(['#FF8B5CF6'])
      }
      .width(34)
      .height(34)
      .borderRadius(10)
      .backgroundColor(FqColorUtils.withOpacity('#FF8B5CF6', 0.12))

      Column({ space: 3 }) {
        Text('关于')
          .fontSize(14.5)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('sys.color.font_primary'))
        Text('版本与开源信息')
          .fontSize(11.5)
          .fontColor($r('sys.color.font_secondary'))
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)

      if (appState.latestVersion.length > 0) {
        FqPulseDot({ dotSize: 6, ringSizeValue: 16, dotColor: '#FFE5484D' })
          .transition(TransitionEffect.OPACITY)
      }
      SymbolGlyph($r('sys.symbol.chevron_right'))
        .fontSize(13)
        .fontColor([$r('sys.color.font_tertiary')])
    }
    .padding({ left: 14, right: 14, top: 11, bottom: 11 })
    .width('100%')
    .onClick((): void => {
      NavPathUtils.push(ROUTE_ABOUT);
    })
  }

  /** 深色模式行（锚点 FqMenu 三档直选）。 */
  @Builder
  private ThemeRow() {
    Row({ space: 12 }) {
      Stack() {
        SymbolGlyph($r('sys.symbol.moon'))
          .fontSize(17)
          .fontColor(['#FF8B5CF6'])
      }
      .width(34)
      .height(34)
      .borderRadius(10)
      .backgroundColor(FqColorUtils.withOpacity('#FF8B5CF6', 0.12))

      Column({ space: 3 }) {
        Text('深色模式')
          .fontSize(14.5)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('sys.color.font_primary'))
        Text('切换应用外观，即时生效')
          .fontSize(11.5)
          .fontColor($r('sys.color.font_secondary'))
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)

      Text(FQ_THEME_LABELS[this.themeMode])
        .fontSize(12.5)
        .fontColor($r('sys.color.font_secondary'))
      SymbolGlyph($r('sys.symbol.chevron_right'))
        .fontSize(13)
        .fontColor([$r('sys.color.font_tertiary')])
    }
    .id(FQ_THEME_ANCHOR_ID)
    .padding({ left: 14, right: 14, top: 11, bottom: 11 })
    .width('100%')
    .onClick((): void => {
      this.openThemeMenu();
    })
  }

  /** 主题色行（锚点 FqMenu 色板直选：跟随系统/番茄橙/琥珀金/松石绿/青碧/蔚蓝/紫罗兰/樱花粉/绯红）。 */
  @Builder
  private ThemeColorRow() {
    Row({ space: 12 }) {
      Stack() {
        SymbolGlyph($r('sys.symbol.paintpalette'))
          .fontSize(17)
          .fontColor([appState.accentColor])
      }
      .width(34)
      .height(34)
      .borderRadius(10)
      .backgroundColor(FqColorUtils.withOpacity(appState.accentColor, 0.12))

      Column({ space: 3 }) {
        Text('主题色')
          .fontSize(14.5)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('sys.color.font_primary'))
        Text('高亮与选中颜色，即时生效')
          .fontSize(11.5)
          .fontColor($r('sys.color.font_secondary'))
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)

      Row({ space: 6 }) {
        Row()
          .width(12)
          .height(12)
          .borderRadius(6)
          .backgroundColor(appState.accentColor)
        Text(fqThemeColorNameOf(appState.themeColorKey))
          .fontSize(12.5)
          .fontColor($r('sys.color.font_secondary'))
      }
      .alignItems(VerticalAlign.Center)
      SymbolGlyph($r('sys.symbol.chevron_right'))
        .fontSize(13)
        .fontColor([$r('sys.color.font_tertiary')])
    }
    .id(FQ_THEME_COLOR_ANCHOR_ID)
    .padding({ left: 14, right: 14, top: 11, bottom: 11 })
    .width('100%')
    .onClick((): void => {
      this.openThemeColorMenu();
    })
  }

  /** 智感握姿行（Toggle：开=识别握持手，播控球与底部标签栏随握持侧换边）。 */
  @Builder
  private SmartReachRow() {
    Row({ space: 12 }) {
      Stack() {
        SymbolGlyph($r('sys.symbol.hand_thumbsup'))
          .fontSize(17)
          .fontColor(['#FF14B8A6'])
      }
      .width(34)
      .height(34)
      .borderRadius(10)
      .backgroundColor(FqColorUtils.withOpacity('#FF14B8A6', 0.12))

      Column({ space: 3 }) {
        Text('智感握姿')
          .fontSize(14.5)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('sys.color.font_primary'))
        Text('识别握持手，播控球、底部标签栏与阅读屏幕区域点击翻页区域随拇指可达区域换边')
          .fontSize(11.5)
          .fontColor($r('sys.color.font_secondary'))
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)

      Toggle({ type: ToggleType.Switch, isOn: appState.smartReachEnabled })
        .selectedColor(appState.accentColor)
        .onChange((isOn: boolean): void => {
          FqAppSettingsStore.setSmartReachEnabled(isOn);
          FqSmartReach.setEnabled(isOn);
        })
    }
    .padding({ left: 14, right: 14, top: 11, bottom: 11 })
    .width('100%')
  }

  /** 启动默认展示页行（锚点 FqMenu 四选项：首页/书架/我的/设置；选中项下次冷启动生效）。 */
  @Builder
  private StartupTabRow() {
    Row({ space: 12 }) {
      Stack() {
        SymbolGlyph($r('sys.symbol.main_auxiliary_screen'))
          .fontSize(17)
          .fontColor(['#FF22C55E'])
      }
      .width(34)
      .height(34)
      .borderRadius(10)
      .backgroundColor(FqColorUtils.withOpacity('#FF22C55E', 0.12))

      Column({ space: 3 }) {
        Text('启动默认展示页')
          .fontSize(14.5)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('sys.color.font_primary'))
        Text('冷启动默认打开的页面，选择后下次启动生效')
          .fontSize(11.5)
          .fontColor($r('sys.color.font_secondary'))
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)

      Text(this.startupTab >= 0 && this.startupTab < MENU_CONFIG.length
        ? MENU_CONFIG[this.startupTab].label : '')
        .fontSize(12.5)
        .fontColor($r('sys.color.font_secondary'))
      SymbolGlyph($r('sys.symbol.chevron_right'))
        .fontSize(13)
        .fontColor([$r('sys.color.font_tertiary')])
    }
    .id(FQ_STARTUP_TAB_ANCHOR_ID)
    .padding({ left: 14, right: 14, top: 11, bottom: 11 })
    .width('100%')
    .onClick((): void => {
      this.openStartupTabMenu();
    })
  }

  /** 首页样式行（锚点 FqMenu 三选项：今日焦点/排行榜/共存；首页顶部区块即时切换）。 */
  @Builder
  private HomeStyleRow() {
    Row({ space: 12 }) {
      Stack() {
        SymbolGlyph($r('sys.symbol.house'))
          .fontSize(17)
          .fontColor(['#FF0EA5E9'])
      }
      .width(34)
      .height(34)
      .borderRadius(10)
      .backgroundColor(FqColorUtils.withOpacity('#FF0EA5E9', 0.12))

      Column({ space: 3 }) {
        Text('首页样式')
          .fontSize(14.5)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('sys.color.font_primary'))
        Text('首页顶部展示今日焦点还是排行榜卡片，即时生效')
          .fontSize(11.5)
          .fontColor($r('sys.color.font_secondary'))
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)

      Text(this.homeStyle >= 0 && this.homeStyle < FQ_HOME_STYLE_LABELS.length
        ? FQ_HOME_STYLE_LABELS[this.homeStyle] : '')
        .fontSize(12.5)
        .fontColor($r('sys.color.font_secondary'))
      SymbolGlyph($r('sys.symbol.chevron_right'))
        .fontSize(13)
        .fontColor([$r('sys.color.font_tertiary')])
    }
    .id(FQ_HOME_STYLE_ANCHOR_ID)
    .padding({ left: 14, right: 14, top: 11, bottom: 11 })
    .width('100%')
    .onClick((): void => {
      this.openHomeStyleMenu();
    })
  }

  /** 我的、设置页面显示样式行（锚点 FqMenu 三选项：合并入口或单独显示，即时生效）。 */
  @Builder
  private MineSettingsStyleRow() {
    Row({ space: 12 }) {
      Stack() {
        SymbolGlyph($r('sys.symbol.square_grid_2x2'))
          .fontSize(17)
          .fontColor(['#FF6366F1'])
      }
      .width(34)
      .height(34)
      .borderRadius(10)
      .backgroundColor(FqColorUtils.withOpacity('#FF6366F1', 0.12))

      Column({ space: 3 }) {
        Text('我的、设置页面显示样式')
          .fontSize(14.5)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('sys.color.font_primary'))
        Text('选择「我的」与「设置」的组合方式，即时生效')
          .fontSize(11.5)
          .fontColor($r('sys.color.font_secondary'))
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)

      Text(this.mineSettingsStyle >= 0 && this.mineSettingsStyle < FQ_MINE_STYLE_LABELS.length
        ? FQ_MINE_STYLE_LABELS[this.mineSettingsStyle] : '')
        .fontSize(12.5)
        .fontColor($r('sys.color.font_secondary'))
      SymbolGlyph($r('sys.symbol.chevron_right'))
        .fontSize(13)
        .fontColor([$r('sys.color.font_tertiary')])
    }
    .id(FQ_MINE_STYLE_ANCHOR_ID)
    .padding({ left: 14, right: 14, top: 11, bottom: 11 })
    .width('100%')
    .onClick((): void => {
      this.openMineSettingsStyleMenu();
    })
  }

  /** 启用短剧页行（Toggle：关=底部隐藏短剧页签，开=恢复显示，即时生效）。 */
  @Builder
  private DramaPageRow() {
    Row({ space: 12 }) {
      Stack() {
        SymbolGlyph($r('sys.symbol.template'))
          .fontSize(17)
          .fontColor(['#FFEC4899'])
      }
      .width(34)
      .height(34)
      .borderRadius(10)
      .backgroundColor(FqColorUtils.withOpacity('#FFEC4899', 0.12))

      Column({ space: 3 }) {
        Text('启用短剧页')
          .fontSize(14.5)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('sys.color.font_primary'))
        Text('关闭后底部隐藏短剧页签，重新开启即恢复')
          .fontSize(11.5)
          .fontColor($r('sys.color.font_secondary'))
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)

      Toggle({ type: ToggleType.Switch, isOn: appState.dramaPageEnabled })
        .selectedColor(appState.accentColor)
        .onChange((isOn: boolean): void => {
          FqAppSettingsStore.setDramaPageEnabled(isOn);
        })
    }
    .padding({ left: 14, right: 14, top: 11, bottom: 11 })
    .width('100%')
  }

  /** 悬浮底栏跟随滑动显隐行（Toggle：开=滚动时收起/展开，关=恒显，即时生效）。 */
  @Builder
  private TabBarFollowScrollRow() {
    Row({ space: 12 }) {
      Stack() {
        SymbolGlyph($r('sys.symbol.rectangle_stack'))
          .fontSize(17)
          .fontColor(['#FF0EA5E9'])
      }
      .width(34)
      .height(34)
      .borderRadius(10)
      .backgroundColor(FqColorUtils.withOpacity('#FF0EA5E9', 0.12))

      Column({ space: 3 }) {
        Text('Tab栏跟随滑动显隐')
          .fontSize(14.5)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('sys.color.font_primary'))
        Text('开启后滑动页面时自动隐藏或显示底部 Tab 栏')
          .fontSize(11.5)
          .fontColor($r('sys.color.font_secondary'))
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)

      Toggle({ type: ToggleType.Switch, isOn: appState.tabBarFollowScroll })
        .selectedColor(appState.accentColor)
        .onChange((isOn: boolean): void => {
          FqAppSettingsStore.setTabBarFollowScrollEnabled(isOn);
        })
    }
    .padding({ left: 14, right: 14, top: 11, bottom: 11 })
    .width('100%')
  }

  /** 开启书源发现页签行（Toggle：开=底部新增「发现」页签，按书源浏览发现页，即时生效）。 */
  @Builder
  private LegadoExploreTabRow() {
    Row({ space: 12 }) {
      Stack() {
        SymbolGlyph($r('sys.symbol.radial'))
          .fontSize(17)
          .fontColor(['#FF3B82F6'])
      }
      .width(34)
      .height(34)
      .borderRadius(10)
      .backgroundColor(FqColorUtils.withOpacity('#FF3B82F6', 0.12))

      Column({ space: 3 }) {
        Text('开启书源发现页签')
          .fontSize(14.5)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('sys.color.font_primary'))
        Text('开启后底部新增「发现」页签，按书源浏览发现页内容')
          .fontSize(11.5)
          .fontColor($r('sys.color.font_secondary'))
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)

      Toggle({ type: ToggleType.Switch, isOn: appState.legadoExploreTabEnabled })
        .selectedColor(appState.accentColor)
        .onChange((isOn: boolean): void => {
          FqAppSettingsStore.setLegadoExploreTabEnabled(isOn);
        })
    }
    .padding({ left: 14, right: 14, top: 11, bottom: 11 })
    .width('100%')
  }

  /** Legado 书源-搜索并发数行（锚点 FqMenu：1/2/4/8/12/16/24/32，默认 16；
   *  聚合搜索与换源搜索的并发窗口即时生效）。 */
  @Builder
  private LegadoConcurrencyRow() {
    Row({ space: 12 }) {
      Stack() {
        SymbolGlyph($r('sys.symbol.square_stack_3d'))
          .fontSize(17)
          .fontColor(['#FF8B5CF6'])
      }
      .width(34)
      .height(34)
      .borderRadius(10)
      .backgroundColor(FqColorUtils.withOpacity('#FF8B5CF6', 0.12))

      Column({ space: 3 }) {
        Text('并发数量')
          .fontSize(14.5)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('sys.color.font_primary'))
        Text('书源聚合搜索与换源搜索同时请求的书源数')
          .fontSize(11.5)
          .fontColor($r('sys.color.font_secondary'))
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)

      Text(`${this.legadoConcurrency}`)
        .fontSize(12.5)
        .fontColor($r('sys.color.font_secondary'))
      SymbolGlyph($r('sys.symbol.chevron_right'))
        .fontSize(13)
        .fontColor([$r('sys.color.font_tertiary')])
    }
    .id(FQ_LEGADO_CONCURRENCY_ANCHOR_ID)
    .padding({ left: 14, right: 14, top: 11, bottom: 11 })
    .width('100%')
    .onClick((): void => {
      this.openLegadoConcurrencyMenu();
    })
  }

  /** Legado 书源-章节预下载行（锚点 FqMenu：关闭/1/2/3/5/10 章）。 */
  @Builder
  private LegadoChapterPreloadRow() {
    Row({ space: 12 }) {
      Stack() {
        SymbolGlyph($r('sys.symbol.download'))
          .fontSize(17)
          .fontColor(['#FFF59E0B'])
      }
      .width(34)
      .height(34)
      .borderRadius(10)
      .backgroundColor(FqColorUtils.withOpacity('#FFF59E0B', 0.12))

      Column({ space: 3 }) {
        Text('章节预下载')
          .fontSize(14.5)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('sys.color.font_primary'))
        Text('书源小说阅读时后台预缓存后续章节正文')
          .fontSize(11.5)
          .fontColor($r('sys.color.font_secondary'))
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)

      Text(this.legadoChapterPreload > 0 ? `${this.legadoChapterPreload} 章` : '关闭')
        .fontSize(12.5)
        .fontColor($r('sys.color.font_secondary'))
      SymbolGlyph($r('sys.symbol.chevron_right'))
        .fontSize(13)
        .fontColor([$r('sys.color.font_tertiary')])
    }
    .id(FQ_LEGADO_PRELOAD_ANCHOR_ID)
    .padding({ left: 14, right: 14, top: 11, bottom: 11 })
    .width('100%')
    .onClick((): void => {
      this.openLegadoChapterPreloadMenu();
    })
  }

  private openLegadoConcurrencyMenu(): void {
    const items: FqMenuItem[] = [];
    for (const option of FQ_LEGADO_CONCURRENCY_OPTIONS) {
      const item: FqMenuItem = new FqMenuItem();
      item.label = `${option}`;
      item.endIcon = this.legadoConcurrency === option ? $r('sys.symbol.checkmark') : '';
      const picked: number = option;
      item.onAction = (): void => {
        this.legadoConcurrency = picked;
        FqLegadoPrefs.setConcurrency(getContext(this), picked);
      };
      items.push(item);
    }
    FqMenu.open(this.getUIContext(), FQ_LEGADO_CONCURRENCY_ANCHOR_ID, items);
  }

  private openLegadoChapterPreloadMenu(): void {
    const items: FqMenuItem[] = [];
    for (const option of FQ_LEGADO_CHAPTER_PRELOAD_OPTIONS) {
      const item: FqMenuItem = new FqMenuItem();
      item.label = option === 0 ? '关闭' : `${option} 章`;
      item.endIcon = this.legadoChapterPreload === option ? $r('sys.symbol.checkmark') : '';
      const picked: number = option;
      item.onAction = (): void => {
        this.legadoChapterPreload = picked;
        FqLegadoPrefs.setChapterPreload(getContext(this), picked);
      };
      items.push(item);
    }
    FqMenu.open(this.getUIContext(), FQ_LEGADO_PRELOAD_ANCHOR_ID, items);
  }

  /** 点击书籍直接进入阅读行（锚点 FqMenu 三档：关闭/仅作用于书架/全局生效；
   *  点小说/漫画跳过详情页从进度直接开读，即时生效；书架内书源书籍（已收藏、
   *  且书源类型为书籍）同样直达阅读，书源漫画/听书/视频仍进详情页）。 */
  @Builder
  private DirectReadRow() {
    Row({ space: 12 }) {
      Stack() {
        SymbolGlyph($r('sys.symbol.book'))
          .fontSize(17)
          .fontColor(['#FFF59E0B'])
      }
      .width(34)
      .height(34)
      .borderRadius(10)
      .backgroundColor(FqColorUtils.withOpacity('#FFF59E0B', 0.12))

      Column({ space: 3 }) {
        Text('点击书籍直接进入阅读')
          .fontSize(14.5)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('sys.color.font_primary'))
              Text('开启后点小说、漫画跳过详情页，从上次进度继续阅读；书架内的书源书籍也支持（需已收藏，书源漫画/听书/视频仍进详情页）')
          .fontSize(11.5)
          .fontColor($r('sys.color.font_secondary'))
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)

      Text(this.directReadMode >= 0 && this.directReadMode < FQ_DIRECT_READ_LABELS.length
        ? FQ_DIRECT_READ_LABELS[this.directReadMode] : '')
        .fontSize(12.5)
        .fontColor($r('sys.color.font_secondary'))
      SymbolGlyph($r('sys.symbol.chevron_right'))
        .fontSize(13)
        .fontColor([$r('sys.color.font_tertiary')])
    }
    .id(FQ_DIRECT_READ_ANCHOR_ID)
    .padding({ left: 14, right: 14, top: 11, bottom: 11 })
    .width('100%')
    .onClick((): void => {
      this.openDirectReadMenu();
    })
  }

  /** 音量键翻页行（Toggle：与小说/漫画阅读设置弹窗内开关同源同步，全局共用）。 */
  @Builder
  private VolumeKeyPagingRow() {
    Row({ space: 12 }) {
      Stack() {
        SymbolGlyph($r('sys.symbol.speaker_wave_2'))
          .fontSize(17)
          .fontColor(['#FF0EA5E9'])
      }
      .width(34)
      .height(34)
      .borderRadius(10)
      .backgroundColor(FqColorUtils.withOpacity('#FF0EA5E9', 0.12))

      Column({ space: 3 }) {
        Text('音量键翻页')
          .fontSize(14.5)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('sys.color.font_primary'))
        Text('分页模式音量上/下键代替翻页，与阅读页设置内开关同步')
          .fontSize(11.5)
          .fontColor($r('sys.color.font_secondary'))
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)

      Toggle({ type: ToggleType.Switch, isOn: appState.volumeKeyPaging })
        .selectedColor(appState.accentColor)
        .onChange((isOn: boolean): void => {
          FqReaderStore.saveVolumeKeyPaging(isOn);
        })
    }
    .padding({ left: 14, right: 14, top: 11, bottom: 11 })
    .width('100%')
  }

  /** 加入书架时可选分组行（Toggle：开=加入书架前弹分组选择，先归组再加入；关=直接加入书架「全部」）。 */
  @Builder
  private AddShelfPickGroupRow() {
    Row({ space: 12 }) {
      Stack() {
        SymbolGlyph($r('sys.symbol.arrow_right_folder_circle'))
          .fontSize(17)
          .fontColor(['#FFF59E0B'])
      }
      .width(34)
      .height(34)
      .borderRadius(10)
      .backgroundColor(FqColorUtils.withOpacity('#FFF59E0B', 0.12))

      Column({ space: 3 }) {
        Text('加入书架时可选分组')
          .fontSize(14.5)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('sys.color.font_primary'))
        Text('开启后加入书架前先选一个分组，关闭则直接加入书架未分组')
          .fontSize(11.5)
          .fontColor($r('sys.color.font_secondary'))
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)

      Toggle({ type: ToggleType.Switch, isOn: this.addShelfPickGroup })
        .selectedColor(appState.accentColor)
        .onChange((isOn: boolean): void => {
          this.addShelfPickGroup = isOn;
          FqAppSettingsStore.setAddShelfPickGroupEnabled(isOn);
        })
    }
    .padding({ left: 14, right: 14, top: 11, bottom: 11 })
    .width('100%')
  }

  /** 开启后台播放行（Toggle 开关：开=支持后台播放，关=无法后台播放）。 */
  @Builder
  private BackgroundAudioRow() {
    Row({ space: 12 }) {
      Stack() {
        SymbolGlyph($r('sys.symbol.play'))
          .fontSize(17)
          .fontColor(['#FF10B981'])
      }
      .width(34)
      .height(34)
      .borderRadius(10)
      .backgroundColor(FqColorUtils.withOpacity('#FF10B981', 0.12))

      Column({ space: 3 }) {
        Text('开启后台播放')
          .fontSize(14.5)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('sys.color.font_primary'))
        Text('开启后支持后台播放，支持播控中心和实况窗显示')
          .fontSize(11.5)
          .fontColor($r('sys.color.font_secondary'))
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)

      Toggle({ type: ToggleType.Switch, isOn: this.backgroundAudio })
        .selectedColor(appState.accentColor)
        .onChange((isOn: boolean): void => {
          this.backgroundAudio = isOn;
          FqAppSettingsStore.setBackgroundAudio(isOn);
        })
    }
    .padding({ left: 14, right: 14, top: 11, bottom: 11 })
    .width('100%')
  }

  /** 画中画播放行（Toggle 开关：开=视频退后台自动小窗续播，需系统智慧多窗开关配合）。 */
  @Builder
  private PipVideoRow() {
    Row({ space: 12 }) {
      Stack() {
        SymbolGlyph($r('sys.symbol.smal_window_playback'))
          .fontSize(17)
          .fontColor(['#FF06B6D4'])
      }
      .width(34)
      .height(34)
      .borderRadius(10)
      .backgroundColor(FqColorUtils.withOpacity('#FF06B6D4', 0.12))

      Column({ space: 3 }) {
        Text('画中画播放')
          .fontSize(14.5)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('sys.color.font_primary'))
        Text('开启后视频退后台自动小窗续播（需系统「智慧多窗」开关）')
          .fontSize(11.5)
          .fontColor($r('sys.color.font_secondary'))
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)

      Toggle({ type: ToggleType.Switch, isOn: this.pipVideo })
        .selectedColor(appState.accentColor)
        .onChange((isOn: boolean): void => {
          this.pipVideo = isOn;
          FqAppSettingsStore.setPipVideoEnabled(isOn);
        })
    }
    .padding({ left: 14, right: 14, top: 11, bottom: 11 })
    .width('100%')
  }

  /** 跨季续播行（Toggle 开关：开 = 本季最后一集播完自动接播同系列下一季）。 */
  @Builder
  private CrossSeasonRow() {
    Row({ space: 12 }) {
      Stack() {
        SymbolGlyph($r('sys.symbol.media_sound'))
          .fontSize(17)
          .fontColor(['#FF8B5A2B'])
      }
      .width(34)
      .height(34)
      .borderRadius(10)
      .backgroundColor(FqColorUtils.withOpacity('#FF8B5A2B', 0.12))

      Column({ space: 3 }) {
        Text('跨季续播')
          .fontSize(14.5)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('sys.color.font_primary'))
        Text('开启后本季播完自动接播同系列下一季')
          .fontSize(11.5)
          .fontColor($r('sys.color.font_secondary'))
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)

      Toggle({ type: ToggleType.Switch, isOn: this.crossSeasonNext })
        .selectedColor(appState.accentColor)
        .onChange((isOn: boolean): void => {
          this.crossSeasonNext = isOn;
          FqAppSettingsStore.setVideoCrossSeasonNext(isOn);
        })
    }
    .padding({ left: 14, right: 14, top: 11, bottom: 11 })
    .width('100%')
  }

  /** 视频播放源行（锚点 FqMenu：自动切换 = 智能选源、异常自动回退；默认源 = 固定单一链路）。 */
  @Builder
  private VideoSourceRow() {
    Row({ space: 12 }) {
      Stack() {
        SymbolGlyph($r('sys.symbol.resolution_video'))
          .fontSize(17)
          .fontColor(['#FF0EA5E9'])
      }
      .width(34)
      .height(34)
      .borderRadius(10)
      .backgroundColor(FqColorUtils.withOpacity('#FF0EA5E9', 0.12))

      Column({ space: 3 }) {
        Text('视频播放源')
          .fontSize(14.5)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('sys.color.font_primary'))
        Text('短剧/漫剧播放与缓存走哪种源播放形式，默认视频多次重试失效时，可选择自动切换+特殊取密来尝试播放视频')
          .fontSize(11.5)
          .fontColor($r('sys.color.font_secondary'))
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)

      Text(FQ_VIDEO_SOURCE_LABELS[this.fanqieOnly ? 1 : 0])
        .fontSize(12.5)
        .fontColor($r('sys.color.font_secondary'))
      SymbolGlyph($r('sys.symbol.chevron_right'))
        .fontSize(13)
        .fontColor([$r('sys.color.font_tertiary')])
    }
    .id(FQ_VIDEO_SOURCE_ANCHOR_ID)
    .padding({ left: 14, right: 14, top: 11, bottom: 11 })
    .width('100%')
    .onClick((): void => {
      this.openVideoSourceMenu();
    })
  }

  /** 视频播放源菜单：自动切换/默认源 两选项（当前档尾勾，点击即时生效）。 */
  private openVideoSourceMenu(): void {
    const items: FqMenuItem[] = [];
    const options: boolean[] = [false, true];
    for (const option of options) {
      const item: FqMenuItem = new FqMenuItem();
      item.label = FQ_VIDEO_SOURCE_LABELS[option ? 1 : 0];
      if (option === this.fanqieOnly) {
        item.endIcon = $r('sys.symbol.checkmark');
      }
      const picked: boolean = option;
      item.onAction = (): void => {
        this.fanqieOnly = picked;
        FqAppSettingsStore.setVideoFanqieOnly(picked);
      };
      items.push(item);
    }
    FqMenu.open(this.getUIContext(), FQ_VIDEO_SOURCE_ANCHOR_ID, items);
  }

  /** 听书播控样式行（锚点 FqMenu：播控球 = 全局悬浮球；底部胶囊 = 阅读页底部中间
   *  悬浮播放/暂停胶囊 + 封面进度球，播控球在阅读页隐藏；仅影响阅读页（含边读边听），其他页面始终播控球）。 */
  @Builder
  private ListenControlRow() {
    Row({ space: 12 }) {
      Stack() {
        SymbolGlyph($r('sys.symbol.play_circle'))
          .fontSize(17)
          .fontColor(['#FF10B981'])
      }
      .width(34)
      .height(34)
      .borderRadius(10)
      .backgroundColor(FqColorUtils.withOpacity('#FF10B981', 0.12))

      Column({ space: 3 }) {
        Text('听书播控样式')
          .fontSize(14.5)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('sys.color.font_primary'))
        Text('听书时阅读页的播放控制样式：悬浮播控球或底部胶囊，其他页面不受影响')
          .fontSize(11.5)
          .fontColor($r('sys.color.font_secondary'))
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)

      Text(FQ_LISTEN_CONTROL_LABELS[this.listenControlStyle === 'bottom' ? 1 : 0])
        .fontSize(12.5)
        .fontColor($r('sys.color.font_secondary'))
      SymbolGlyph($r('sys.symbol.chevron_right'))
        .fontSize(13)
        .fontColor([$r('sys.color.font_tertiary')])
    }
    .id(FQ_LISTEN_CONTROL_ANCHOR_ID)
    .padding({ left: 14, right: 14, top: 11, bottom: 11 })
    .width('100%')
    .onClick((): void => {
      this.openListenControlMenu();
    })
  }

  /** 听书播控样式菜单：播控球/底部胶囊 两选项（当前档尾勾，点击即时生效）。 */
  private openListenControlMenu(): void {
    const items: FqMenuItem[] = [];
    for (const option of FQ_LISTEN_CONTROL_STYLE_OPTIONS) {
      const item: FqMenuItem = new FqMenuItem();
      item.label = FQ_LISTEN_CONTROL_LABELS[FQ_LISTEN_CONTROL_STYLE_OPTIONS.indexOf(option)];
      if (option === this.listenControlStyle) {
        item.endIcon = $r('sys.symbol.checkmark');
      }
      const picked: string = option;
      item.onAction = (): void => {
        this.listenControlStyle = picked;
        FqAppSettingsStore.setListenControlStyle(picked);
      };
      items.push(item);
    }
    FqMenu.open(this.getUIContext(), FQ_LISTEN_CONTROL_ANCHOR_ID, items);
  }

  /** 取密方式行（锚点 FqMenu：默认签名速度快、常规线路失败后 SDK 实时签名兜底；
   *  特殊签名 = 模拟官方 SDK 实时签名优先，风控收紧时更稳；仅「视频播放源 =
   *  自动切换」时走红果链路生效（默认源固定番茄链路）；特殊签名与剧集下载
   *  的 SDK 链路均依赖系统 JIT 权限，缺失时自动回退常规线路）。 */
  @Builder
  private HgSignRow() {
    Row({ space: 12 }) {
      Stack() {
        SymbolGlyph($r('sys.symbol.ohos_lock'))
          .fontSize(17)
          .fontColor(['#FF10B981'])
      }
      .width(34)
      .height(34)
      .borderRadius(10)
      .backgroundColor(FqColorUtils.withOpacity('#FF10B981', 0.12))

      Column({ space: 3 }) {
        Text('取密方式')
          .fontSize(14.5)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('sys.color.font_primary'))
        Text('仅视频播放源为「自动切换」时生效：特殊模式（需JIT，如手机没获取到JIT会回退默认模式），特殊更稳，但首次取流较慢，下次取流生效')
          .fontSize(11.5)
          .fontColor($r('sys.color.font_secondary'))
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)

      Text(FQ_HG_SIGN_LABELS[this.hgSignSdk ? 1 : 0])
        .fontSize(12.5)
        .fontColor($r('sys.color.font_secondary'))
      SymbolGlyph($r('sys.symbol.chevron_right'))
        .fontSize(13)
        .fontColor([$r('sys.color.font_tertiary')])
    }
    .id(FQ_HG_SIGN_ANCHOR_ID)
    .padding({ left: 14, right: 14, top: 11, bottom: 11 })
    .width('100%')
    .onClick((): void => {
      this.openHgSignMenu();
    })
  }

  /** 取密方式菜单：默认签名/特殊签名 两选项（当前档尾勾，点击持久化，下次取流生效）。 */
  private openHgSignMenu(): void {
    const items: FqMenuItem[] = [];
    const options: boolean[] = [false, true];
    for (const option of options) {
      const item: FqMenuItem = new FqMenuItem();
      item.label = FQ_HG_SIGN_LABELS[option ? 1 : 0];
      if (option === this.hgSignSdk) {
        item.endIcon = $r('sys.symbol.checkmark');
      }
      const picked: boolean = option;
      item.onAction = (): void => {
        this.hgSignSdk = picked;
        FqAppSettingsStore.setVideoHgSignSdk(picked);
      };
      items.push(item);
    }
    FqMenu.open(this.getUIContext(), FQ_HG_SIGN_ANCHOR_ID, items);
  }

  /** 页面内统一 toast。 */
  private toast(message: string): void {
    this.getUIContext().getPromptAction().showToast({ message: message, duration: 1500 });
  }
}
