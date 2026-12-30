/**
 * 关于页（我的-关于我们入口）：
 * - 开发者：作者；
 * - 项目地址：仓库（占位）+ 原项目仓库（浏览器打开）；
 * - 软件版本：更新日志（sheet）/ 检查更新（GitHub release，代理回退）/ 代理下载新版本（开关：仅用于下载更新软件包）；
 * - 开源与条款：GPL3.0 协议、免责声明（sheet）；
 * - 三方库：三方库列表（sheet）；
 * - 其他：温馨提醒（sheet：不可与同类软件共用）/ 支持作者（sheet + 爱发电）。
 * 内容用 List + ForEach 分组卡片渲染（SectionHeader + 卡片，对齐设置页样式）。
 */

import { CommonNav } from '../../view/CommonNav';
import { CommonSheet, FqSheetOptions } from '../../view/sheet/CommonSheet';
import { FqTitleBarOptions } from '../../model/FqNavModels';
import { bundleManager, common } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { FqAppSettingsStore } from '../../core/FqAppSettingsStore';
import { FqReleaseAsset, FqReleaseRaw, FqUpdateChecker } from '../../core/FqUpdateChecker';
import { DialogManager } from '../../utils/DialogUtils';
import { fileIo as fs, picker } from '@kit.CoreFileKit';
import { FqColorUtils } from '../../utils/FqColorUtils';
import { appState } from '../../entryability/AppState';
import { FqChangelogSheet } from '../../view/sheet/FqChangelogSheet';
import { FQ_DISCLAIMER_PARAGRAPHS } from '../../view/dialog/DisclaimerDialogContent';
import { FQ_ROW_DIVIDER_INSET } from '../../view/FqPageConst';
import { FqPulseDot } from '../../view/FqMotionFX';

const FQ_ABOUT_TAG: string = 'FqAboutPage';
const FQ_ABOUT_TOP_INSET: number = 56;
/** 滚动内容末尾偏移：悬浮底栏 56 + 底部悬浮边距 28。 */
const FQ_ABOUT_BOTTOM_INSET: number = 84;
const FQ_REPO_URL: string = 'https://github.com/crazypig321/FQHouseOH.git';
const FQ_ORIG_REPO_URL: string = 'https://github.com/ch6vip/fqapp';
const FQ_AUTHOR_URL: string = 'https://github.com/crazypig321';
const FQ_GPL_URL: string = 'https://www.gnu.org/licenses/gpl-3.0.html';
/** MIT 协议文本地址（Legado 书源引擎声明用）。 */
const FQ_MIT_URL: string = 'https://opensource.org/license/mit';

/** Legado 书源开源声明（引擎移植自 MIT 参考实现；书源内容由用户自行导入）。 */
const FQ_LEGADO_LICENSE_PARAGRAPHS: string[] = [
  '本应用的 Legado 书源功能（书源导入与管理、聚合搜索、发现页、书籍详情、目录与正文解析、换源等）由本地书源引擎实现；该引擎移植自 MIT 许可的开源项目 hadc188/reader（Legado 书源规则引擎的开源参考实现）。',
  '书源 JSON 的格式、规则语法与字段约定遵循开源阅读 Legado（gedoor/legado）项目。本应用仅提供书源解析能力，不内置、不提供、不托管任何书源内容或作品。',
  '书源内容均由用户自行导入，书源 JSON 的版权与使用条款归各书源作者及相关站点所有；使用书源获取内容时请遵守来源站点的使用条款与所在地法律法规。',
  '—— MIT License ——',
  'Copyright (c) 2026 adc',
  'Based on hadc188/reader (MIT License).',
  'Permission is hereby granted, free of charge, to any person obtaining a copy of this software and associated documentation files (the "Software"), to deal in the Software without restriction, including without limitation the rights to use, copy, modify, merge, publish, distribute, sublicense, and/or sell copies of the Software, and to permit persons to whom the Software is furnished to do so, subject to the following conditions:',
  'The above copyright notice and this permission notice shall be included in all copies or substantial portions of the Software.',
  'THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE.',
];

/** 关于页半模态种类（单 bindSheet 内切换内容，规避同节点多 bindSheet 互斥闪关）。 */
class FqAboutSheetKind {
  public static readonly none: string = '';
  public static readonly changelog: string = 'changelog';
  public static readonly license: string = 'license';
  /** Legado 书源开源声明（MIT）。 */
  public static readonly legadoLicense: string = 'legadoLicense';
  public static readonly disclaimer: string = 'disclaimer';
  public static readonly libraries: string = 'libraries';
  public static readonly support: string = 'support';
  public static readonly notice: string = 'notice';
}

/** 三方库条目（名称 + 许可证徽标 + 用途说明）。 */
class FqLibraryEntry {
  public readonly name: string;
  public readonly license: string;
  public readonly desc: string;

  constructor(name: string, license: string, desc: string) {
    this.name = name;
    this.license = license;
    this.desc = desc;
  }
}

const FQ_LIBRARIES: FqLibraryEntry[] = [
  new FqLibraryEntry('mpv-arkts', 'GPL-2.0+', 'HarmonyOS libmpv 绑定，视频与听书播放内核'),
  new FqLibraryEntry('libmpv / FFmpeg', 'GPL 兼容', '媒体解码与渲染，随 mpv-arkts 引入'),
  new FqLibraryEntry('fqapi', 'GPL-3.0', '本项目自带的 Rust 后端核心'),
  new FqLibraryEntry('@keke/color-picker', 'MIT', 'HSB 颜色选择器组件，主题色与阅读主题自定义取色'),
  new FqLibraryEntry('fq_legado（Legado 书源引擎）', 'MIT',
    '移植自开源项目 hadc188/reader：书源搜索、发现、详情、目录与正文解析（Copyright (c) 2026 adc）'),
];

/** 关于页通用行：彩色图标块 + 标题/副标题 + 右侧文案与箭头，onTap 可空（纯展示行）。 */
class FqAboutItem {
  public readonly icon: Resource;
  public readonly tint: string;
  public readonly title: string;
  public readonly subtitle: string;
  public readonly rightText: string;
  public readonly showChevron: boolean;
  public readonly onTap: (() => void) | null;
  /** 可选图片图标（作者头像等）：非空时替代 symbol 图标圆形展示。 */
  public imageIcon: Resource | null = null;
  /** 右侧开关（代替 chevron/trailing）：开启=代理，关闭=直连。 */
  public showSwitch: boolean = false;
  /** 「检查更新」行：发现新版本时右侧显示红点与新版本号（this.latestVersion 驱动）。 */
  public isCheckUpdate: boolean = false;

  constructor(icon: Resource, tint: string, title: string, subtitle: string,
    rightText: string, showChevron: boolean, onTap: (() => void) | null) {
    this.icon = icon;
    this.tint = tint;
    this.title = title;
    this.subtitle = subtitle;
    this.rightText = rightText;
    this.showChevron = showChevron;
    this.onTap = onTap;
  }

  public performTap(): void {
    const tap: (() => void) | null = this.onTap;
    if (tap !== null) {
      tap();
    }
  }
}

/** 关于页分组：小标题 + 行集合（ForEach 数据源）。 */
class FqAboutSection {
  public readonly title: string;
  public readonly items: FqAboutItem[];

  constructor(title: string, items: FqAboutItem[]) {
    this.title = title;
    this.items = items;
  }
}

@Builder
function fqAboutEmptyContent() {
}

/** 关于页分组卡片壳（对齐设置页 FqSettingsCard：comp_background_list_card + 深色描边）。 */
@ComponentV2
struct FqAboutCard {
  @BuilderParam content: () => void = fqAboutEmptyContent;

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
export struct AboutPage {
  private scroller: Scroller = new Scroller();
  /** bindSheet 显隐（独立于 activeSheet：关闭时内容保留至关闭动画结束）。 */
  @Local sheetVisible: boolean = false;
  /** 当前半模态内容种类。 */
  @Local activeSheet: string = FqAboutSheetKind.none;
  private sheetCloseToken: number = 0;
  @Local versionName: string = '1.0.0';
  /** GitHub 最新 release 版本号；为空表示无需更新（红点/标签不展示），与 appState.latestVersion 同步。 */
  @Local latestVersion: string = appState.latestVersion;
  /** 更新包代理下载开关（仅用于下载更新软件包：开=代理，关=直连）。 */
  @Local proxyDownload: boolean = false;
  private sections: FqAboutSection[] = [];

  aboutToAppear(): void {
    try {
      const info: bundleManager.BundleInfo = bundleManager.getBundleInfoForSelfSync(
        bundleManager.BundleFlag.GET_BUNDLE_INFO_DEFAULT);
      if (info.versionName.length > 0) {
        this.versionName = info.versionName;
      }
    } catch (error) {
      const err = error as BusinessError;
      hilog.error(0x0000, FQ_ABOUT_TAG, `read versionName failed: ${JSON.stringify(err)}`);
    }
    this.proxyDownload = FqAppSettingsStore.isUpdateProxyDownload();
    this.buildSections();
    // 进入关于页静默检查更新（与设置页共用会话内节流）：
    // 最新版本高于本地时记录，供「检查更新」红点与版本号旁标签展示
    FqUpdateChecker.checkLatestSilently().then((): void => {
      this.latestVersion = appState.latestVersion;
    });
  }

  build() {
    CommonNav({
      titleBarOp: FqTitleBarOptions('关于', false),
      scroller: this.scroller,
    }) {
      List({ space: 12, scroller: this.scroller }) {
        ListItem() {
          this.AboutHeader()
        }

        ForEach(this.sections, (section: FqAboutSection) => {
          ListItem() {
            Column({ space: 12 }) {
              this.SectionHeader(section.title)
              FqAboutCard() {
                ForEach(section.items, (item: FqAboutItem, index: number) => {
                  if (index > 0) {
                    this.RowDivider()
                  }
                  this.AboutRow(item)
                }, (item: FqAboutItem) => item.title)
              }
            }
          }
        }, (section: FqAboutSection) => section.title)

        ListItem() {
          Text('仅限个人学习研究使用\n请遵守相关法律法规')
            .fontSize(12)
            .fontColor($r('sys.color.font_tertiary'))
            .textAlign(TextAlign.Center)
            .lineHeight(19)
            .width('100%')
            .padding({ top: 6, bottom: 10 })
        }
      }
      .padding({ left: 16, right: 16 })
      .width('100%')
      .height('100%')
      .scrollBar(BarState.Off)
      .edgeEffect(EdgeEffect.Spring)
      .contentStartOffset(appState.topRect + FQ_ABOUT_TOP_INSET)
      .contentEndOffset(appState.bottomRect)
      .bindSheet(this.sheetVisible, this.ActiveSheetBuilder(),
        FqSheetOptions((): void => {
          this.closeSheet();
        }, this.sheetHeight()))
    }
  }

  // ---------------------------------------------------------------------------
  // 分组数据（ForEach 数据源）
  // ---------------------------------------------------------------------------

  private buildSections(): void {
    const sections: FqAboutSection[] = [];
    const authorItem: FqAboutItem =
      new FqAboutItem($r('sys.symbol.person_fill'), '#FF8B5CF6', 'crazypig321', '', '', true,
        (): void => {
          this.openExternal(FQ_AUTHOR_URL);
        });
    authorItem.imageIcon = $r('app.media.crazypig321');
    sections.push(new FqAboutSection('开发者', [authorItem]));
    sections.push(new FqAboutSection('项目地址', [
      new FqAboutItem($r('sys.symbol.house'), '#FF3B82F6', '仓库', FQ_REPO_URL, '', true,
        (): void => {
          this.openExternal(FQ_REPO_URL);
        }),
      new FqAboutItem($r('sys.symbol.arrow_up_right'), '#FF0EA5E9', '原项目仓库', FQ_ORIG_REPO_URL, '', true,
        (): void => {
          this.openExternal(FQ_ORIG_REPO_URL);
        }),
    ]));
    const proxyItem: FqAboutItem =
      new FqAboutItem($r('sys.symbol.download'), '#FFEF5038', '代理下载新版本',
        '仅用于下载更新软件包，开启后经代理下载，关闭则直连', '', false, null);
    proxyItem.showSwitch = true;
    const checkUpdateItem: FqAboutItem =
      new FqAboutItem($r('sys.symbol.arrow_clockwise'), '#FF10B981', '检查更新', '检查是否有新版本', '', true,
        (): void => {
          this.checkUpdate();
        });
    checkUpdateItem.isCheckUpdate = true;
    sections.push(new FqAboutSection('软件版本', [
      new FqAboutItem($r('sys.symbol.clock'), '#FF3B82F6', '更新日志', `当前版本 v${this.versionName}`, '', true,
        (): void => {
          this.openSheet(FqAboutSheetKind.changelog);
        }),
      checkUpdateItem,
      proxyItem,
    ]));
    sections.push(new FqAboutSection('开源与条款', [
      new FqAboutItem($r('sys.symbol.textformat'), '#FF8B5CF6', '开源许可', 'GPL3.0 协议', '', true,
        (): void => {
          this.openSheet(FqAboutSheetKind.license);
        }),
      new FqAboutItem($r('sys.symbol.book_pages'), '#FF0EA5E9', 'Legado 书源开源声明', 'MIT 许可与来源说明', '', true,
        (): void => {
          this.openSheet(FqAboutSheetKind.legadoLicense);
        }),
      new FqAboutItem($r('sys.symbol.hand_raised_hexagon'), '#FFF43F5E', '免责声明', '使用前请仔细阅读', '', true,
        (): void => {
          this.openSheet(FqAboutSheetKind.disclaimer);
        }),
    ]));
    sections.push(new FqAboutSection('三方库', [
      new FqAboutItem($r('sys.symbol.store'), '#FF0EA5E9', '三方库列表', '本项目所使用到的三方库列表', '', true,
        (): void => {
          this.openSheet(FqAboutSheetKind.libraries);
        }),
    ]));
    sections.push(new FqAboutSection('其他', [
     /* new FqAboutItem($r('sys.symbol.exclamationmark_circle'), '#FFF59E0B', '温馨提醒', '不可与同类软件共用', '', true,
        (): void => {
          this.openSheet(FqAboutSheetKind.notice);
        }),*/
      new FqAboutItem($r('sys.symbol.hand_thumbsup'), '#FFF43F5E', '支持作者', '感谢每一份支持', '', true,
        (): void => {
          this.openSheet(FqAboutSheetKind.support);
        }),
    ]));
    this.sections = sections;
  }

  // ---------------------------------------------------------------------------
  // 主内容
  // ---------------------------------------------------------------------------

  /** 头部：应用图标 + 名称 + 版本 + 标语（fqapp About 页样式）。 */
  @Builder
  private AboutHeader() {
    Column({ space: 10 }) {
      Image($r('app.media.foreground'))
        .width(84)
        .height(84)
        .borderRadius(22)
        .objectFit(ImageFit.Cover)
        .draggable(false)
      Text('FQHouseOH')
        .fontSize(22)
        .fontWeight(FontWeight.Bold)
        .fontColor($r('sys.color.font_primary'))
      Row({ space: 6 }) {
        Text(`v${this.versionName}`)
          .fontSize(12.5)
          .fontColor($r('sys.color.font_secondary'))
        if (this.latestVersion.length > 0) {
          Text(`新版本 ${this.latestVersion}`)
            .fontSize(10)
            .fontColor($r('sys.color.font_secondary'))
            .maxLines(1)
            .padding({ left: 5, right: 5, top: 3, bottom: 3 })
            .borderRadius(3)
            .backgroundColor($r('sys.color.comp_background_tertiary'))
            .onClick((): void => {
              this.checkUpdate();
            })
        }
      }
      Text('小说 / 短剧 / 漫剧 / 漫画 / 听书聚合客户端')
        .fontSize(12.5)
        .fontColor($r('sys.color.font_tertiary'))
      Text('移植自 ch6vip 的开源项目 fqapp')
        .fontSize(11)
        .fontColor($r('sys.color.font_tertiary'))
    }
    .alignItems(HorizontalAlign.Center)
    .width('100%')
    .padding({ top: 4, bottom: 6 })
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

  @Builder
  private AboutRow(item: FqAboutItem) {
    Row({ space: 12 }) {
      if (item.imageIcon !== null) {
        Image(item.imageIcon)
          .width(34)
          .height(34)
          .borderRadius(17)
          .objectFit(ImageFit.Cover)
          .clip(true)
      } else {
        Stack() {
          SymbolGlyph(item.icon)
            .fontSize(17)
            .fontColor([item.tint])
        }
        .width(34)
        .height(34)
        .borderRadius(10)
        .backgroundColor(FqColorUtils.withOpacity(item.tint, 0.12))
      }

      Column({ space: 3 }) {
        Text(item.title)
          .fontSize(14.5)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('sys.color.font_primary'))
        if (item.subtitle.length > 0) {
          Text(item.subtitle)
            .fontSize(11.5)
            .fontColor($r('sys.color.font_secondary'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)

      if (item.isCheckUpdate && this.latestVersion.length > 0) {
        FqPulseDot({ dotSize: 6, ringSizeValue: 16, dotColor: '#FFE5484D' })
          .transition(TransitionEffect.OPACITY)
        Text(`新版本 ${this.latestVersion}`)
          .fontSize(12.5)
          .fontColor($r('sys.color.font_secondary'))
          .maxLines(1)
      }
      if (item.rightText.length > 0) {
        Text(item.rightText)
          .fontSize(12.5)
          .fontColor($r('sys.color.font_secondary'))
          .maxLines(1)
      }
      if (item.showSwitch) {
        Toggle({ type: ToggleType.Switch, isOn: this.proxyDownload })
          .selectedColor(appState.accentColor)
          .onChange((isOn: boolean): void => {
            this.proxyDownload = isOn;
            FqAppSettingsStore.setUpdateProxyDownload(isOn);
          })
      }
      if (item.showChevron) {
        SymbolGlyph($r('sys.symbol.chevron_right'))
          .fontSize(13)
          .fontColor([$r('sys.color.font_tertiary')])
      }
    }
    .padding({ left: 14, right: 14, top: 11, bottom: 11 })
    .width('100%')
    .onClick((): void => {
      item.performTap();
    })
  }

  // ---------------------------------------------------------------------------
  // 半模态
  // ---------------------------------------------------------------------------

  /** 单 bindSheet：按 activeSheet 切换半模态内容。 */
  @Builder
  private ActiveSheetBuilder() {
    if (this.activeSheet === FqAboutSheetKind.changelog) {
      this.ChangelogSheetBuilder()
    } else if (this.activeSheet === FqAboutSheetKind.license) {
      this.LicenseSheetBuilder()
    } else if (this.activeSheet === FqAboutSheetKind.legadoLicense) {
      this.LegadoLicenseSheetBuilder()
    } else if (this.activeSheet === FqAboutSheetKind.disclaimer) {
      this.DisclaimerSheetBuilder()
    } else if (this.activeSheet === FqAboutSheetKind.libraries) {
      this.LibrariesSheetBuilder()
    } else if (this.activeSheet === FqAboutSheetKind.support) {
      this.SupportSheetBuilder()
    } else if (this.activeSheet === FqAboutSheetKind.notice) {
      this.NoticeSheetBuilder()
    }
  }

  /** 更新日志 sheet：共用 FqChangelogSheet（Index 启动自动弹出同款）。 */
  @Builder
  private ChangelogSheetBuilder() {
    FqChangelogSheet({
      focusVersion: this.versionName,
      closeClick: (): void => {
        this.closeSheet();
      },
    })
  }

  @Builder
  private LicenseSheetBuilder() {
    CommonSheet({
      sheetTitle: '开源许可',
      showClose: true,
      closeClick: (): void => {
        this.closeSheet();
      },
    }) {
      List({ space: 12 }) {
        ForEach([
          '本应用基于 GNU General Public License v3.0（GPL-3.0）协议开源。',
          '你可以自由地使用、复制、修改和分发本软件，但分发时必须提供完整源代码，且衍生作品必须同样以 GPL-3.0 协议发布。',
          '本软件按「现状」提供，不提供任何明示或暗示的担保。在适用法律允许的最大范围内，作者不对任何损失承担责任。',
          '完整协议文本请参阅：',
        ], (paragraph: string) => {
          ListItem() {
            Text(paragraph)
              .fontSize(13.5)
              .fontColor($r('sys.color.font_secondary'))
              .lineHeight(22)
          }
        }, (paragraph: string) => paragraph)
        ListItem() {
          Text(FQ_GPL_URL)
            .fontSize(13)
            .fontColor(appState.accentColor)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .onClick((): void => {
              this.openExternal(FQ_GPL_URL);
            })
        }
      }
      .padding({ left: 20, right: 20, bottom: 24 })
      .width('100%')
      .height('100%')
      .scrollBar(BarState.Off)
      .edgeEffect(EdgeEffect.Spring)
    }
  }

  /** Legado 书源开源声明 sheet：引擎移植来源（MIT）+ 书源内容免责 + 完整 MIT 声明。 */
  @Builder
  private LegadoLicenseSheetBuilder() {
    CommonSheet({
      sheetTitle: 'Legado 书源开源声明',
      showClose: true,
      closeClick: (): void => {
        this.closeSheet();
      },
    }) {
      List({ space: 12 }) {
        ForEach(FQ_LEGADO_LICENSE_PARAGRAPHS, (paragraph: string) => {
          ListItem() {
            Text(paragraph)
              .fontSize(13.5)
              .fontColor($r('sys.color.font_secondary'))
              .lineHeight(22)
          }
        }, (paragraph: string) => paragraph)
        ListItem() {
          Text(FQ_MIT_URL)
            .fontSize(13)
            .fontColor(appState.accentColor)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .onClick((): void => {
              this.openExternal(FQ_MIT_URL);
            })
        }
      }
      .padding({ left: 20, right: 20 })
      .width('100%')
      .height('100%')
      .scrollBar(BarState.Off)
      .contentEndOffset(24)
      .edgeEffect(EdgeEffect.Spring)
    }
  }

  @Builder
  private DisclaimerSheetBuilder() {
    CommonSheet({
      sheetTitle: '免责声明',
      showClose: true,
      closeClick: (): void => {
        this.closeSheet();
      },
    }) {
      List({ space: 12 }) {
        ForEach(FQ_DISCLAIMER_PARAGRAPHS, (paragraph: string) => {
          ListItem() {
            Text(paragraph)
              .fontSize(13.5)
              .fontColor($r('sys.color.font_secondary'))
              .lineHeight(22)
          }
        }, (paragraph: string) => paragraph)
      }
      .padding({ left: 20, right: 20, bottom: 24 })
      .width('100%')
      .height('100%')
      .scrollBar(BarState.Off)
      .edgeEffect(EdgeEffect.Spring)
    }
  }

  /** 温馨提醒 sheet：不可与同类软件共用（本地后端冲突导致启动失败）。 */
  @Builder
  private NoticeSheetBuilder() {
    CommonSheet({
      sheetTitle: '温馨提醒',
      showClose: true,
      closeClick: (): void => {
        this.closeSheet();
      },
    }) {
      List({ space: 12 }) {
        ForEach([
          '1. 本软件不可与原版 fqapp 及其他基于相同本地后端的同类软件同时使用。',
          '2. 原因：此类软件会在设备本地启动相同的后端服务（监听同一端口、占用相同的运行时资源），同时存在会相互冲突，导致后端启动失败，表现为内容加载失败、页面空白或功能异常。',
          '3. 解决方式：请先彻底关掉同类软件，再启动本软件，即可恢复。',
        ], (paragraph: string) => {
          ListItem() {
            Text(paragraph)
              .fontSize(13.5)
              .fontColor($r('sys.color.font_secondary'))
              .lineHeight(22)
          }
        }, (paragraph: string) => paragraph)
      }
      .padding({ left: 20, right: 20, bottom: 24 })
      .width('100%')
      .height('100%')
      .scrollBar(BarState.Off)
      .edgeEffect(EdgeEffect.Spring)
    }
  }

  @Builder
  private LibrariesSheetBuilder() {
    CommonSheet({
      sheetTitle: '三方库列表',
      showClose: true,
      closeClick: (): void => {
        this.closeSheet();
      },
    }) {
      List() {
        ForEach(FQ_LIBRARIES, (entry: FqLibraryEntry, index: number) => {
          ListItem() {
            Column() {
              if (index > 0) {
                Divider()
                  .strokeWidth(0.6)
                  .color($r('sys.color.comp_divider'))
              }
              Row({ space: 12 }) {
                Column({ space: 5 }) {
                  Row({ space: 8 }) {
                    Text(entry.name)
                      .fontSize(14.5)
                      .fontWeight(FontWeight.Medium)
                      .fontColor($r('sys.color.font_primary'))
                    Text(entry.license)
                      .fontSize(10.5)
                      .fontColor(appState.accentColor)
                      .padding({ left: 8, right: 8, top: 2, bottom: 2 })
                      .borderRadius(8)
                      .backgroundColor(FqColorUtils.withOpacity(appState.accentColor, 0.12))
                  }
                  Text(entry.desc)
                    .fontSize(11.5)
                    .fontColor($r('sys.color.font_secondary'))
                }
                .alignItems(HorizontalAlign.Start)
                .layoutWeight(1)
              }
              .padding({ top: 12, bottom: 12 })
              .width('100%')
            }
            .width('100%')
          }
        }, (entry: FqLibraryEntry) => entry.name)
      }
      .padding({ left: 20, right: 20, bottom: 24 })
      .width('100%')
      .height('100%')
      .scrollBar(BarState.Off)
      .edgeEffect(EdgeEffect.Spring)
    }
  }

  /** 支持作者：二维码卡片（musicfreeOH PaySupport 样式）。 */
  @Builder
  private SupportSheetBuilder() {
    CommonSheet({
      sheetTitle: '支持作者',
      showClose: true,
      closeClick: (): void => {
        this.closeSheet();
      },
    }) {
      List() {
        ListItem() {
          Column({ space: 16 }) {
            Text('如果你也喜欢 FQHouseOH 项目，欢迎打赏作者')
              .fontSize(14)
              .fontColor($r('sys.color.font_secondary'))
              .textAlign(TextAlign.Center)
            Column({ space: 5 }) {
              Image($r('app.media.erweima'))
                .width(140)
                .height(140)
                .borderRadius(10)
                .objectFit(ImageFit.Cover)
                .draggable(false)
              Text('微信 / 支付宝')
                .textAlign(TextAlign.Center)
                .fontSize(14)
                .fontColor($r('sys.color.font_tertiary'))
            }
            .borderRadius(12)
            .padding(12)
            .backgroundColor($r('sys.color.comp_background_list_card'))
          }
          .alignItems(HorizontalAlign.Center)
          .width('100%')
          .padding({ top: 10, bottom: 24 })
        }
      }
      .width('100%')
      .height('100%')
      .scrollBar(BarState.Off)
      .edgeEffect(EdgeEffect.Spring)
    }
  }

  /** 各半模态高度。 */
  private sheetHeight(): SheetSize | Length {
    switch (this.activeSheet) {
      case FqAboutSheetKind.changelog:
        return 440;
      case FqAboutSheetKind.license:
        return 500;
      case FqAboutSheetKind.disclaimer:
        return 480;
      case FqAboutSheetKind.libraries:
        return 460;
      case FqAboutSheetKind.support:
        return 420;
      case FqAboutSheetKind.notice:
        return 440;
      default:
        return 600;
    }
  }

  // ---------------------------------------------------------------------------
  // 行为
  // ---------------------------------------------------------------------------

  /** 打开半模态：切换内容并置 isShow。 */
  private openSheet(kind: string): void {
    this.sheetCloseToken += 1;
    this.activeSheet = kind;
    this.sheetVisible = true;
  }

  /**
   * 关闭半模态：仅切 isShow，内容保留到下次 openSheet 再切换。
   * 标题栏（HDS menu）事件回调内同步改 isShow 会因重入渲染被丢弃，故延迟一拍。
   */
  private closeSheet(): void {
    const token: number = ++this.sheetCloseToken;
    setTimeout((): void => {
      if (token === this.sheetCloseToken) {
        this.sheetVisible = false;
      }
    }, 0);
  }

  /** 检查更新：拉取 GitHub 最新 release（按代理开关排序直连/代理），有新版本时确认后下载。 */
  private async checkUpdate(): Promise<void> {
    this.toast('正在检查更新…');
    const release: FqReleaseRaw | null = await FqUpdateChecker.fetchLatestRelease(this.proxyDownload);
    if (release === null) {
      this.toast('检查更新失败，请稍后重试');
      return;
    }
    const tag = release.tag_name;
    if (tag === undefined || !FqUpdateChecker.isNewerVersion(tag, this.versionName)) {
      appState.latestVersion = '';
      this.latestVersion = '';
      this.toast('当前已是最新版本');
      return;
    }
    this.latestVersion = tag;
    appState.latestVersion = tag;
    const asset: FqReleaseAsset | null = FqUpdateChecker.pickReleaseAsset(release);
    if (asset === null) {
      this.toast('发布页未提供软件包，请到发布页查看');
      return;
    }
    DialogManager.ShowConfirm('发现新版本', `发现新版本 ${tag}，是否下载新版本安装包？`, '下载', (): void => {
      this.pickSaveLocationAndDownload(asset);
    });
  }

  /** 弹出系统保存器选择存放位置，确认后下载软件包写入。 */
  private pickSaveLocationAndDownload(asset: FqReleaseAsset): void {
    const context: common.UIAbilityContext | null = appState.abilityContext;
    if (context === null) {
      this.toast('保存文件失败');
      return;
    }
    try {
      const documentPicker: picker.DocumentViewPicker = new picker.DocumentViewPicker(context);
      const options: picker.DocumentSaveOptions = new picker.DocumentSaveOptions();
      options.newFileNames = [asset.name];
      documentPicker.save(options).then((uris: string[]): void => {
        if (uris.length === 0) {
          return;
        }
        this.downloadUpdate(asset, uris[0]);
      }).catch((_error: BusinessError): void => {
        this.toast('保存文件失败');
      });
    } catch (error) {
      this.toast('无法打开文件保存器');
    }
  }

  /** 下载软件包：直连不通时依次走国内代理，经缓存目录中转写入保存位置。 */
  private async downloadUpdate(asset: FqReleaseAsset, destUri: string): Promise<void> {
    const context: common.UIAbilityContext | null = appState.abilityContext;
    if (context === null) {
      return;
    }
    this.toast('正在下载新版本…');
    const tempPath: string = `${context.cacheDir}/update_${Date.now().toString()}_${asset.name}`;
    const urls: string[] = FqUpdateChecker.orderedUrls(asset.url, this.proxyDownload);
    let ok: boolean = false;
    for (const url of urls) {
      let lastReport: number = 0;
      ok = await FqUpdateChecker.downloadToFile(url, tempPath, (downloaded: number, total: number): void => {
        if (downloaded - lastReport >= 4 * 1024 * 1024) {
          lastReport = downloaded;
          const sizeText: string = total > 0
            ? `${(downloaded / 1048576).toFixed(1)}MB/${(total / 1048576).toFixed(1)}MB`
            : `${(downloaded / 1048576).toFixed(1)}MB`;
          this.toast(`正在下载新版本… ${sizeText}`);
        }
      });
      if (ok) {
        break;
      }
    }
    if (!ok) {
      this.unlinkTemp(tempPath);
      this.toast('下载失败，请稍后重试');
      return;
    }
    try {
      const src: fs.File = fs.openSync(tempPath, fs.OpenMode.READ_ONLY);
      const dst: fs.File = fs.openSync(destUri, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
      try {
        fs.copyFileSync(src.fd, dst.fd);
      } finally {
        fs.closeSync(src);
        fs.closeSync(dst);
      }
      this.toast(`新版本 ${asset.name} 已保存`);
    } catch (error) {
      this.toast('保存文件失败');
    } finally {
      this.unlinkTemp(tempPath);
    }
  }

  /** 删除下载中转文件（不存在时忽略）。 */
  private unlinkTemp(path: string): void {
    try {
      fs.unlinkSync(path);
    } catch (error) {
      // 忽略清理失败
    }
  }

  /** 页面内统一 toast。 */
  private toast(message: string): void {
    this.getUIContext().getPromptAction().showToast({ message: message, duration: 1500 });
  }

  /** 用系统浏览器打开外部链接。 */
  private openExternal(url: string): void {
    const context: common.UIAbilityContext | null = appState.abilityContext;
    if (context === null) {
      return;
    }
    context.openLink(url, { appLinkingOnly: false }).catch((_error: BusinessError): void => {
      this.getUIContext().getPromptAction().showToast({ message: '打开链接失败', duration: 1500 });
    });
  }
}
