/**
 * 阅读页主题管理页（设置 → 外观 → 阅读页主题）：
 * - 列表展示全部自定义阅读主题（缩略图 + 名称 + 适用模式），点击条目进入主题设置，
 *   直接复用阅读页「自定义主题编辑」弹窗组件（DialogManager.ShowReaderThemeEditor）；
 * - 右上角：添加（新建主题 / 导入主题文件）、批量（多选导出 / 删除）、搜索（按名称过滤）；
 * - 导出为项目专属 .fqtheme 文件（Download/包名/阅读主题/，内嵌双模式背景图）。
 */

import { CommonNav } from '../../view/CommonNav';
import { FqTitleBarThreeMenusOptions } from '../../model/FqNavModels';
import {
  FqCustomReaderTheme,
  FqReaderStore,
  fqCustomThemeModeSet,
  fqCustomThemeUseDark,
} from '../../core/FqReaderStore';
import { FQ_THEME_DARK, FQ_THEME_LIGHT, FqAppSettingsStore } from '../../core/FqAppSettingsStore';
import { fqReaderSettingsBus } from '../../core/FqReaderSettingsBus';
import { fqStoreBus } from '../../core/FqStoreBus';
import {
  FQ_THEME_EXPORT_DIR,
  FQ_THEME_FILE_SUFFIX,
  FqThemeImportResult,
  fqBuildThemeFileText,
  fqImportThemeFile,
} from '../../core/FqReaderThemeFile';
import { fqExportTextFileSubdir } from '../../core/FqCacheExport';
import { FqShareKit } from '../../utils/share/FqShareKit';
import { DialogManager } from '../../utils/DialogUtils';
import { FqMenu, FqMenuItem } from '../../view/CommonMenu';
import { CommonSearch } from '../../view/CommonCom';
import { FqBatchBar, FqBatchBarAction } from '../../view/FqBatchBar';
import { FqCacheEmptyView } from '../../view/FqCacheCommon';
import { appState } from '../../entryability/AppState';
import { FQ_TITLE_BAR_INSET } from '../../view/FqPageConst';
import { fqApplyImmersiveSystemBar } from '../../utils/FqImmersiveBar';
import { common } from '@kit.AbilityKit';
import { fileIo, picker } from '@kit.CoreFileKit';
import { util } from '@kit.ArkTS';

/** 「添加」菜单锚点 id（标题栏三个菜单最左一个：右缘偏移两个菜单位 96 + 16）。 */
const READER_THEMES_ADD_ANCHOR_ID: string = 'reader_themes_add_anchor';
/** 「更多」菜单锚点 id（标题栏三个菜单最右一个：右缘 16）。 */
const READER_THEMES_MORE_ANCHOR_ID: string = 'reader_themes_more_anchor';
/** 搜索框焦点 id。 */
const READER_THEMES_SEARCH_FOCUS_ID: string = 'reader_themes_search';
/** 搜索行高（CommonSearch 默认 40 + 底部留白）。 */
const READER_THEMES_SEARCH_ROW_HEIGHT: number = 64;
/** 批量底栏高度（三按钮单排 + 底部安全区余量）。 */
const READER_THEMES_BATCH_BAR_HEIGHT: number = 120;
/** 导入文件大小上限。 */
const READER_THEMES_IMPORT_MAX_BYTES: number = 16 * 1024 * 1024;
/** 主题行 FqMenu 锚点前缀（长按弹「导出/删除」）。 */
const READER_THEME_ROW_PREFIX: string = 'reader_theme_row_';

@ComponentV2
export struct ReaderThemesPage {
  private scroller: Scroller = new Scroller();
  @Local themes: FqCustomReaderTheme[] = [];
  @Local showSearchBox: boolean = false;
  @Local searchInput: string = '';
  @Local searchKeyword: string = '';
  @Local batchMode: boolean = false;
  @Local selectedIds: string[] = [];

  aboutToAppear(): void {
    this.refresh();
  }

  /** 本页常驻状态栏：从阅读页（沉浸隐藏状态栏）进入时恢复显示。 */
  private ensureStatusBarShown(): void {
    fqApplyImmersiveSystemBar(true);
  }

  private refresh(): void {
    this.themes = FqReaderStore.getSettings().customThemes.slice();
    if (this.selectedIds.length > 0) {
      const alive: string[] = [];
      for (const theme of this.themes) {
        if (this.selectedIds.indexOf(theme.id) >= 0) {
          alive.push(theme.id);
        }
      }
      this.selectedIds = alive;
    }
  }

  /** 显示用主题（名称关键字过滤，忽略大小写）。 */
  private visibleThemes(): FqCustomReaderTheme[] {
    const keyword: string = this.searchKeyword.trim().toLowerCase();
    if (keyword.length === 0) {
      return this.themes;
    }
    const rows: FqCustomReaderTheme[] = [];
    for (const theme of this.themes) {
      if (theme.name.toLowerCase().includes(keyword)) {
        rows.push(theme);
      }
    }
    return rows;
  }

  /** 标题栏底部插槽高度（搜索框展开时占用一行）。 */
  private titleExtraHeight(): number {
    return this.showSearchBox ? READER_THEMES_SEARCH_ROW_HEIGHT : 0;
  }

  /** 展开/收起搜索框（展开后延时请求焦点呼出键盘）。 */
  private toggleSearchBox(): void {
    this.getUIContext().animateTo({ duration: 250, curve: Curve.EaseInOut }, (): void => {
      this.showSearchBox = !this.showSearchBox;
    });
    if (!this.showSearchBox) {
      this.searchKeyword = '';
      this.searchInput = '';
      return;
    }
    const focusController = this.getUIContext().getFocusController();
    setTimeout((): void => {
      try {
        focusController.requestFocus(READER_THEMES_SEARCH_FOCUS_ID);
      } catch (error) {
        // 组件未挂载时忽略
      }
    }, 320);
  }

  build() {
    CommonNav({
      titleBarOp: FqTitleBarThreeMenusOptions(
        this.batchMode ? `已选 ${this.selectedIds.length} 个` : '阅读主题',
        $r('sys.symbol.plus'), 'add', (): void => {
          this.openAddMenu();
        },
        $r('sys.symbol.magnifyingglass'), 'search', (): void => {
          this.toggleSearchBox();
        },
        $r('sys.symbol.dot_grid_2x2'), 'more', (): void => {
          this.openMoreMenu();
        },
        `共 ${this.themes.length} 个`, {
          builder: (): void => {
            this.TitleExtraBuilder();
          },
          height: this.titleExtraHeight(),
        }),
      scroller: this.scroller,
      isSearchBarScroller: false,
      doubleTapToTop: true,
      backPressed: (): boolean => {
        if (this.batchMode) {
          this.exitBatchMode();
          return true;
        }
        return false;
      },
      onShown: (): void => {
        this.ensureStatusBarShown();
        // 阅读设置里可能新建/编辑/删除过主题，返回本页时以 store 为准刷新列表
        this.refresh();
      },
    }) {
      Stack({ alignContent: Alignment.Top }) {
        if (this.themes.length === 0) {
          FqCacheEmptyView({
            icon: $r('sys.symbol.paintpalette'),
            tint: '#FF8B5CF6',
            title: '暂无阅读主题',
            subtitle: '点击右上角「+」新建主题或导入阅读主题文件；新建后可在阅读设置里选用。',
          })
        } else {
          List({ space: 12, scroller: this.scroller }) {
            ForEach(this.visibleThemes(), (theme: FqCustomReaderTheme) => {
              ListItem() {
                this.ThemeRow(theme)
              }
            }, (theme: FqCustomReaderTheme): string =>
              `${theme.id}_${theme.name}_${theme.lightBgPath}_${theme.darkBgPath}`
              + `_${theme.lightBgColor}_${theme.darkBgColor}`
              + `_${this.batchMode && this.isSelected(theme.id) ? '1' : '0'}`)
            if (this.visibleThemes().length === 0) {
              ListItem() {
                Column({ space: 8 }) {
                  Text('没有匹配的主题')
                    .fontSize(14)
                    .fontColor($r('sys.color.font_secondary'))
                  Text('换个关键字试试，或清空搜索')
                    .fontSize(12)
                    .fontColor($r('sys.color.font_tertiary'))
                }
                .width('100%')
                .padding({ top: 80, left: 24, right: 24 })
                .alignItems(HorizontalAlign.Center)
              }
            }
          }
          .width('100%')
          .height('100%')
          .padding({ left: 16, right: 16 })
          .contentStartOffset(appState.topRect + FQ_TITLE_BAR_INSET
            + (this.showSearchBox ? READER_THEMES_SEARCH_ROW_HEIGHT : 0))
          .contentEndOffset(appState.bottomRect + 24
            + (this.batchMode ? READER_THEMES_BATCH_BAR_HEIGHT : 0))
          .scrollBar(BarState.Off)
          .edgeEffect(EdgeEffect.Spring)
        }

        // 批量操作底栏（全选 / 导出 / 删除）
        if (this.batchMode) {
          FqBatchBar({
            countText: `已选 ${this.selectedIds.length} 个`,
            actions: this.batchBarActions(),
            maxPerRow: 4,
            onCancel: (): void => {
              this.exitBatchMode();
            },
          })
        }

        // 「添加」菜单锚点
        Row() {
          Column()
            .id(READER_THEMES_ADD_ANCHOR_ID)
            .width(24)
            .height(24)
        }
        .width('100%')
        .justifyContent(FlexAlign.End)
        .padding({ right: 112 })
        .margin({ top: appState.topRect + 16 })

        // 「更多」菜单锚点（标题栏最右一个）
        Row() {
          Column()
            .id(READER_THEMES_MORE_ANCHOR_ID)
            .width(24)
            .height(24)
        }
        .width('100%')
        .justifyContent(FlexAlign.End)
        .padding({ right: 16 })
        .margin({ top: appState.topRect + 16 })
      }
      .width('100%')
      .height('100%')
    }
  }

  /** 标题栏底部插槽：搜索框。 */
  @Builder
  private TitleExtraBuilder() {
    Column() {
      if (this.showSearchBox) {
        CommonSearch({
          searchValue: this.searchInput,
          placeholderValue: '搜索主题名称',
          focusId: READER_THEMES_SEARCH_FOCUS_ID,
          submit: (_value: string, _event: SubmitEvent): void => {
            this.searchKeyword = this.searchInput.trim();
          },
          change: (v: string): void => {
            this.searchInput = v;
          },
          didDelete: (): void => {
            this.searchInput = '';
            this.searchKeyword = '';
          },
        })
          .width('100%')
          .padding({ left: 16, right: 16 })
          .margin({ bottom: 10 })
          .transition(TransitionEffect.move(TransitionEdge.TOP))
      }
    }
    .width('100%')
    .height('100%')
    .justifyContent(FlexAlign.Start)
  }

  /** 主题缩略图路径（按当前应生效模式取背景图）。 */
  private thumbPathOf(theme: FqCustomReaderTheme): string {
    const mode: number = FqAppSettingsStore.getThemeMode();
    const baseDark: boolean = mode === FQ_THEME_DARK ? true
      : (mode === FQ_THEME_LIGHT ? false : appState.isDark);
    return fqCustomThemeUseDark(theme, baseDark) ? theme.darkBgPath : theme.lightBgPath;
  }

  /** 主题纯色缩略图（按当前应生效模式取背景色；无图无色返回透明）。 */
  private thumbBgColorOf(theme: FqCustomReaderTheme): string {
    const mode: number = FqAppSettingsStore.getThemeMode();
    const baseDark: boolean = mode === FQ_THEME_DARK ? true
      : (mode === FQ_THEME_LIGHT ? false : appState.isDark);
    const color: string = fqCustomThemeUseDark(theme, baseDark)
      ? theme.darkBgColor : theme.lightBgColor;
    return color.length > 0 ? color : 'transparent';
  }

  /** 主题适用模式文案。 */
  private themeSubtitle(theme: FqCustomReaderTheme): string {
    const hasLight: boolean = fqCustomThemeModeSet(theme, false);
    const hasDark: boolean = fqCustomThemeModeSet(theme, true);
    if (hasLight && hasDark) {
      return '浅色 · 深色';
    }
    if (hasDark) {
      return '深色模式';
    }
    return '浅色模式';
  }

  /** 是否为当前选中的阅读主题。 */
  private isActiveTheme(theme: FqCustomReaderTheme): boolean {
    const settings = FqReaderStore.getSettings();
    return settings.themeIndex === 4 && settings.customThemeId === theme.id;
  }

  /** 主题行：缩略图 + 名称/适用模式 + 使用中标记或批量勾选圈。 */
  @Builder
  private ThemeRow(theme: FqCustomReaderTheme) {
    Row({ space: 12 }) {
      Stack() {
        if (this.thumbPathOf(theme).length > 0) {
          Image(`file://${this.thumbPathOf(theme)}`)
            .objectFit(ImageFit.Cover)
            .width(44)
            .height(44)
            .borderRadius(10)
            .clip(true)
            .draggable(false)
        } else {
          Column()
            .width(44)
            .height(44)
            .borderRadius(10)
            .backgroundColor(this.thumbBgColorOf(theme))
        }
      }
      .width(44)
      .height(44)
      .borderRadius(10)
      .border({
        width: 0.6,
        color: appState.isDark ? $r('sys.color.comp_divider') : Color.Transparent,
      })
      .clip(true)

      Column({ space: 3 }) {
        Text(theme.name)
          .fontSize(14.5)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('sys.color.font_primary'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Text(this.themeSubtitle(theme))
          .fontSize(11.5)
          .fontColor($r('sys.color.font_secondary'))
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)

      if (this.batchMode) {
        SymbolGlyph(this.isSelected(theme.id)
          ? $r('sys.symbol.checkmark_circle_fill') : $r('sys.symbol.circle'))
          .fontSize(24)
          .fontColor([this.isSelected(theme.id) ? appState.accentColor
            : $r('sys.color.icon_tertiary')])
          .transition(TransitionEffect.OPACITY)
      } else {
        if (this.isActiveTheme(theme)) {
          Text('使用中')
            .fontSize(10.5)
            .fontColor(appState.accentColor)
            .padding({ left: 7, right: 7, top: 2, bottom: 2 })
            .borderRadius(7)
            .backgroundColor($r('sys.color.comp_background_tertiary'))
        }
        SymbolGlyph($r('sys.symbol.chevron_right'))
          .fontSize(13)
          .fontColor([$r('sys.color.font_tertiary')])
      }
    }
    .width('100%')
    .padding({ left: 14, right: 14, top: 11, bottom: 11 })
    .borderRadius(16)
    .backgroundColor($r('sys.color.comp_background_list_card'))
    .border({ width: 0.6, color: appState.isDark ? $r('sys.color.comp_divider') : Color.Transparent })
    .alignItems(VerticalAlign.Center)
    .id(READER_THEME_ROW_PREFIX + theme.id)
    .onClick((): void => {
      if (this.batchMode) {
        this.toggleSelected(theme.id);
        return;
      }
      this.openEditEditor(theme);
    })
    .gesture(LongPressGesture({ repeat: false, duration: 400 })
      .onAction((): void => {
        if (this.batchMode) {
          this.toggleSelected(theme.id);
          return;
        }
        this.openRowMenu(theme);
      }))
  }

  /** 主题是否已勾选（批量模式）。 */
  private isSelected(id: string): boolean {
    return this.selectedIds.indexOf(id) >= 0;
  }

  /** 勾选/取消勾选。 */
  private toggleSelected(id: string): void {
    this.getUIContext().animateTo({ duration: 200, curve: Curve.EaseInOut }, (): void => {
      const index: number = this.selectedIds.indexOf(id);
      if (index >= 0) {
        this.selectedIds.splice(index, 1);
      } else {
        this.selectedIds.push(id);
      }
    });
  }

  private toggleBatchMode(): void {
    if (this.batchMode) {
      this.exitBatchMode();
      return;
    }
    this.getUIContext().animateTo({ duration: 220, curve: Curve.EaseInOut }, (): void => {
      this.batchMode = true;
      this.selectedIds = [];
    });
  }

  private exitBatchMode(): void {
    this.getUIContext().animateTo({ duration: 220, curve: Curve.EaseInOut }, (): void => {
      this.batchMode = false;
      this.selectedIds = [];
    });
  }

  /** 批量底栏按钮（全选 / 分享 / 导出 / 删除）。 */
  private batchBarActions(): FqBatchBarAction[] {
    return [
      new FqBatchBarAction('selectAll', this.allVisibleSelected() ? '取消全选' : '全选', false,
        (): void => {
          this.toggleSelectAll();
        }),
      new FqBatchBarAction('share', '分享', false, (): void => {
        this.shareThemes(this.selectedThemes());
      }),
      new FqBatchBarAction('export', '导出', false, (): void => {
        this.exportThemes(this.selectedThemes());
      }),
      new FqBatchBarAction('delete', '删除', false, (): void => {
        this.confirmDeleteSelected();
      }),
    ];
  }

  private allVisibleSelected(): boolean {
    const rows: FqCustomReaderTheme[] = this.visibleThemes();
    if (rows.length === 0) {
      return false;
    }
    for (const theme of rows) {
      if (!this.isSelected(theme.id)) {
        return false;
      }
    }
    return true;
  }

  private toggleSelectAll(): void {
    const rows: FqCustomReaderTheme[] = this.visibleThemes();
    const allSelected: boolean = this.allVisibleSelected();
    this.getUIContext().animateTo({ duration: 200, curve: Curve.EaseInOut }, (): void => {
      if (allSelected) {
        this.selectedIds = [];
        return;
      }
      const ids: string[] = [];
      for (const theme of rows) {
        ids.push(theme.id);
      }
      this.selectedIds = ids;
    });
  }

  /** 已勾选主题（批量导出/删除）。 */
  private selectedThemes(): FqCustomReaderTheme[] {
    const rows: FqCustomReaderTheme[] = [];
    for (const theme of this.themes) {
      if (this.isSelected(theme.id)) {
        rows.push(theme);
      }
    }
    return rows;
  }

  /** 「添加」菜单：新建主题 / 导入主题文件。 */
  private openAddMenu(): void {
    const items: FqMenuItem[] = [];
    const createItem: FqMenuItem = new FqMenuItem();
    createItem.icon = $r('sys.symbol.plus');
    createItem.label = '新建主题';
    createItem.onAction = (): void => {
      FqMenu.dismiss();
      this.openNewEditor();
    };
    items.push(createItem);
    const importItem: FqMenuItem = new FqMenuItem();
    importItem.icon = $r('sys.symbol.externaldrive');
    importItem.label = '导入主题文件';
    importItem.onAction = (): void => {
      FqMenu.dismiss();
      void this.pickImportFile();
    };
    items.push(importItem);
    FqMenu.open(this.getUIContext(), READER_THEMES_ADD_ANCHOR_ID, items);
  }

  /** 「更多」菜单：批量模式 / 分享主题 / 导出全部 / 清除全部主题。 */
  private openMoreMenu(): void {
    const items: FqMenuItem[] = [];
    const batchItem: FqMenuItem = new FqMenuItem();
    batchItem.icon = $r('sys.symbol.list_bullet');
    batchItem.label = this.batchMode ? '退出批量模式' : '批量模式';
    batchItem.onAction = (): void => {
      FqMenu.dismiss();
      this.toggleBatchMode();
    };
    items.push(batchItem);
    const shareItem: FqMenuItem = new FqMenuItem();
    shareItem.icon = $r('sys.symbol.share');
    shareItem.label = '分享主题';
    shareItem.onAction = (): void => {
      FqMenu.dismiss();
      this.shareThemes(this.themes);
    };
    items.push(shareItem);
    const exportItem: FqMenuItem = new FqMenuItem();
    exportItem.icon = $r('sys.symbol.download');
    exportItem.label = '导出主题';
    exportItem.onAction = (): void => {
      FqMenu.dismiss();
      this.exportThemes(this.themes);
    };
    items.push(exportItem);
    const clearItem: FqMenuItem = new FqMenuItem();
    clearItem.icon = $r('sys.symbol.trash');
    clearItem.label = '清除主题';
    clearItem.onAction = (): void => {
      FqMenu.dismiss();
      this.confirmClearAll();
    };
    items.push(clearItem);
    FqMenu.open(this.getUIContext(), READER_THEMES_MORE_ANCHOR_ID, items);
  }

  /** 长按主题行菜单：编辑 / 分享 / 导出 / 删除。 */
  private openRowMenu(theme: FqCustomReaderTheme): void {
    const items: FqMenuItem[] = [];
    const editItem: FqMenuItem = new FqMenuItem();
    editItem.icon = $r('sys.symbol.gearshape');
    editItem.label = '编辑';
    editItem.onAction = (): void => {
      FqMenu.dismiss();
      this.openEditEditor(theme);
    };
    items.push(editItem);
    const shareItem: FqMenuItem = new FqMenuItem();
    shareItem.icon = $r('sys.symbol.share');
    shareItem.label = '分享';
    shareItem.onAction = (): void => {
      FqMenu.dismiss();
      this.shareThemes([theme]);
    };
    items.push(shareItem);
    const exportItem: FqMenuItem = new FqMenuItem();
    exportItem.icon = $r('sys.symbol.download');
    exportItem.label = '导出';
    exportItem.onAction = (): void => {
      FqMenu.dismiss();
      this.exportThemes([theme]);
    };
    items.push(exportItem);
    const deleteItem: FqMenuItem = new FqMenuItem();
    deleteItem.icon = $r('sys.symbol.trash');
    deleteItem.label = '删除';
    deleteItem.onAction = (): void => {
      FqMenu.dismiss();
      this.confirmDelete(theme.id);
    };
    items.push(deleteItem);
    const anchorId: string = READER_THEME_ROW_PREFIX + theme.id;
    FqMenu.open(this.getUIContext(), anchorId, items);
  }

  /** 新建主题：打开阅读页同款「自定义主题编辑」弹窗（新建模式）。 */
  private openNewEditor(): void {
    DialogManager.ShowReaderThemeEditor(null,
      (draft: FqCustomReaderTheme): void => {
        this.saveDraft(draft);
      },
      (_editId: string): void => {
      },
      (_editId: string, _name: string): void => {
      });
  }

  /** 编辑主题：打开阅读页同款「自定义主题编辑」弹窗（编辑模式）。 */
  private openEditEditor(theme: FqCustomReaderTheme): void {
    DialogManager.ShowReaderThemeEditor(theme,
      (draft: FqCustomReaderTheme): void => {
        this.saveDraft(draft);
      },
      (editId: string): void => {
        this.confirmDelete(editId);
      },
      (editId: string, name: string): void => {
        this.liveThemeName(editId, name);
      });
  }

  /** 由编辑弹窗静态值组装双模式草稿（实时写回共用）。 */
  private buildEditorDraft(): FqCustomReaderTheme {
    const draft: FqCustomReaderTheme = new FqCustomReaderTheme();
    draft.name = DialogManager.readerThemeName;
    draft.lightBgPath = DialogManager.readerThemeLightBg;
    draft.lightBgColor = DialogManager.readerThemeLightBgColor;
    draft.lightFontColor = DialogManager.readerThemeLightFontColor;
    draft.lightFontSize = DialogManager.readerThemeLightFontSize;
    draft.lightFontIndex = DialogManager.readerThemeLightFontIndex;
    draft.lightCustomFontId = DialogManager.readerThemeLightCustomFontId;
    draft.lightSystemFontFamily = DialogManager.readerThemeLightSystemFontFamily;
    draft.lightLineHeight = DialogManager.readerThemeLightLineHeight;
    draft.darkBgPath = DialogManager.readerThemeDarkBg;
    draft.darkBgColor = DialogManager.readerThemeDarkBgColor;
    draft.darkFontColor = DialogManager.readerThemeDarkFontColor;
    draft.darkFontSize = DialogManager.readerThemeDarkFontSize;
    draft.darkFontIndex = DialogManager.readerThemeDarkFontIndex;
    draft.darkCustomFontId = DialogManager.readerThemeDarkCustomFontId;
    draft.darkSystemFontFamily = DialogManager.readerThemeDarkSystemFontFamily;
    draft.darkLineHeight = DialogManager.readerThemeDarkLineHeight;
    draft.lightHeaderOffsetOn = DialogManager.readerThemeLightHeaderOffsetOn;
    draft.lightHeaderOffset = DialogManager.readerThemeLightHeaderOffset;
    draft.lightFooterOffsetOn = DialogManager.readerThemeLightFooterOffsetOn;
    draft.lightFooterOffset = DialogManager.readerThemeLightFooterOffset;
    draft.lightSideAvoidOn = DialogManager.readerThemeLightSideAvoidOn;
    draft.lightSideAvoid = DialogManager.readerThemeLightSideAvoid;
    draft.darkHeaderOffsetOn = DialogManager.readerThemeDarkHeaderOffsetOn;
    draft.darkHeaderOffset = DialogManager.readerThemeDarkHeaderOffset;
    draft.darkFooterOffsetOn = DialogManager.readerThemeDarkFooterOffsetOn;
    draft.darkFooterOffset = DialogManager.readerThemeDarkFooterOffset;
    draft.darkSideAvoidOn = DialogManager.readerThemeDarkSideAvoidOn;
    draft.darkSideAvoid = DialogManager.readerThemeDarkSideAvoid;
    draft.lightDialogue = DialogManager.readerThemeLightDialogue.clone();
    draft.darkDialogue = DialogManager.readerThemeDarkDialogue.clone();
    return draft;
  }

  /** 编辑中名称实时写回（仅更新名称与排版参数，背景图路径保持条目现值）。 */
  private liveThemeName(id: string, name: string): void {
    const trimmed: string = name.trim();
    if (trimmed.length === 0) {
      return;
    }
    const draft: FqCustomReaderTheme = this.buildEditorDraft();
    draft.id = id;
    draft.name = trimmed;
    if (!FqReaderStore.updateCustomThemeParams(id, draft)) {
      return;
    }
    this.refresh();
    fqReaderSettingsBus.customThemes = this.themes;
  }

  /** 保存编辑草稿（新建追加 / 编辑原位替换，换下的旧图回收）。 */
  private saveDraft(draft: FqCustomReaderTheme): void {
    if (draft.lightBgPath.length === 0 && draft.darkBgPath.length === 0
      && draft.lightBgColor.length === 0 && draft.darkBgColor.length === 0) {
      this.toast('请至少选择一张背景图或一个背景色');
      return;
    }
    if (draft.id.length === 0) {
      const created: FqCustomReaderTheme | null = FqReaderStore.createCustomTheme(draft);
      if (created === null) {
        this.toast('主题保存失败，请重试');
        return;
      }
      DialogManager.SettleReaderThemeBgImports();
      this.afterThemesChanged();
      this.toast('主题已添加，可在阅读设置中选用');
      return;
    }
    let replacedLight: string = '';
    let replacedDark: string = '';
    for (const item of this.themes) {
      if (item.id === draft.id) {
        replacedLight = item.lightBgPath !== draft.lightBgPath ? item.lightBgPath : '';
        replacedDark = item.darkBgPath !== draft.darkBgPath ? item.darkBgPath : '';
        break;
      }
    }
    if (!FqReaderStore.updateCustomTheme(draft.id, draft)) {
      return;
    }
    DialogManager.SettleReaderThemeBgImports();
    this.unlinkQuietly(replacedLight);
    this.unlinkQuietly(replacedDark);
    this.afterThemesChanged();
    this.toast('主题已更新');
  }

  /** 主题列表变化后刷新并同步设置总线（阅读设置弹窗镜像）+ 通知阅读页同步本地主题列表。 */
  private afterThemesChanged(): void {
    this.refresh();
    fqReaderSettingsBus.customThemes = this.themes;
    fqReaderSettingsBus.customThemeId = FqReaderStore.getSettings().customThemeId;
    fqStoreBus.readerThemeVersion++;
  }

  private confirmDelete(id: string): void {
    DialogManager.ShowConfirm('删除阅读主题', '将删除该主题及其背景图，删除后不可恢复', '删除', (): void => {
      const wasSelected: boolean = FqReaderStore.getSettings().customThemeId === id;
      if (!FqReaderStore.removeCustomTheme(id)) {
        return;
      }
      if (wasSelected && FqReaderStore.getSettings().themeIndex === 4) {
        const settings = FqReaderStore.getSettings();
        FqReaderStore.saveSettings(settings.fontSize, settings.lineHeight, -1,
          settings.flipIndex, settings.fontIndex, settings.showParagraphComment);
      }
      this.afterThemesChanged();
      this.toast('已删除');
    });
  }

  private confirmDeleteSelected(): void {
    const rows: FqCustomReaderTheme[] = this.selectedThemes();
    if (rows.length === 0) {
      this.toast('请先勾选要删除的主题');
      return;
    }
    const ids: string[] = [];
    for (const theme of rows) {
      ids.push(theme.id);
    }
    DialogManager.ShowConfirm('删除阅读主题', `确定删除选中的 ${ids.length} 个主题？删除后不可恢复。`,
      '删除', (): void => {
        const selectedId: string = FqReaderStore.getSettings().customThemeId;
        let removedSelected: boolean = false;
        let removed: number = 0;
        for (const id of ids) {
          if (id === selectedId) {
            removedSelected = true;
          }
          if (FqReaderStore.removeCustomTheme(id)) {
            removed++;
          }
        }
        if (removedSelected && FqReaderStore.getSettings().themeIndex === 4) {
          const settings = FqReaderStore.getSettings();
          FqReaderStore.saveSettings(settings.fontSize, settings.lineHeight, -1,
            settings.flipIndex, settings.fontIndex, settings.showParagraphComment);
        }
        this.exitBatchMode();
        this.afterThemesChanged();
        this.toast(`已删除 ${removed} 个主题`);
      });
  }

  /** 清除全部主题（确认后删除条目与背景图，当前选中主题回退跟随系统）。 */
  private confirmClearAll(): void {
    if (this.themes.length === 0) {
      this.toast('暂无主题可清除');
      return;
    }
    const total: number = this.themes.length;
    DialogManager.ShowConfirm('清除全部主题', `确定清除全部 ${total} 个阅读主题？清除后不可恢复。`,
      '清除', (): void => {
        const ids: string[] = [];
        for (const theme of this.themes) {
          ids.push(theme.id);
        }
        let removed: number = 0;
        for (const id of ids) {
          if (FqReaderStore.removeCustomTheme(id)) {
            removed++;
          }
        }
        if (FqReaderStore.getSettings().themeIndex === 4
          && FqReaderStore.getSettings().customThemeId.length === 0) {
          const settings = FqReaderStore.getSettings();
          FqReaderStore.saveSettings(settings.fontSize, settings.lineHeight, -1,
            settings.flipIndex, settings.fontIndex, settings.showParagraphComment);
        }
        this.exitBatchMode();
        this.afterThemesChanged();
        this.toast(`已清除 ${removed} 个主题`);
      });
  }

  /** 导出主题到 Download/包名/阅读主题/（.fqtheme 文件，内嵌背景图）。 */
  private async exportThemes(rows: FqCustomReaderTheme[]): Promise<void> {
    if (rows.length === 0) {
      this.toast('暂无可导出的主题');
      return;
    }
    try {
      const text: string = fqBuildThemeFileText(rows);
      const fileName: string = `fqhouse-reader-theme-${Date.now()}.${FQ_THEME_FILE_SUFFIX}`;
      await fqExportTextFileSubdir(getContext(this), FQ_THEME_EXPORT_DIR, fileName, text);
      this.toast(`已导出 ${rows.length} 个主题到「${FQ_THEME_EXPORT_DIR}」文件夹`);
    } catch (error) {
      this.toast('导出失败，请重试');
    }
  }

  /** 分享主题：导出 .fqtheme 文件后拉起系统分享面板（对方在阅读主题页导入）。 */
  private async shareThemes(rows: FqCustomReaderTheme[]): Promise<void> {
    if (rows.length === 0) {
      this.toast('暂无可分享的主题');
      return;
    }
    try {
      const text: string = fqBuildThemeFileText(rows);
      const fileName: string = `fqhouse-reader-theme-${Date.now()}.${FQ_THEME_FILE_SUFFIX}`;
      const path: string =
        await fqExportTextFileSubdir(getContext(this), FQ_THEME_EXPORT_DIR, fileName, text);
      const title: string = rows.length === 1
        ? `阅读主题·${rows[0].name}` : `阅读主题·${rows.length} 个`;
      const ok: boolean = FqShareKit.shareExportFile(path, `${title}.${FQ_THEME_FILE_SUFFIX}`,
        '番茄之家·阅读主题（在阅读主题页导入）');
      if (!ok) {
        this.toast('分享失败，请重试');
      }
    } catch (error) {
      this.toast('分享失败，请重试');
    }
  }

  /** 从本地选择 .fqtheme 文件导入。 */
  private async pickImportFile(): Promise<void> {
    try {
      const docPicker: picker.DocumentViewPicker = new picker.DocumentViewPicker();
      const uris: string[] = await docPicker.select({
        maxSelectNumber: 1,
        fileSuffixFilters: [FQ_THEME_FILE_SUFFIX],
      });
      if (uris.length === 0) {
        return;
      }
      const text: string = this.readImportFile(uris[0]);
      const result: FqThemeImportResult = fqImportThemeFile(text);
      this.afterThemesChanged();
      if (result.added > 0) {
        this.toast(`已导入 ${result.added} 个主题`);
      } else {
        this.toast('未导入新主题（文件中没有可用主题）');
      }
    } catch (error) {
      const message: string = error instanceof Error && error.message.length > 0
        ? error.message : '读取文件失败，请重试';
      this.toast(message);
    }
  }

  /** 读取导入文件（UTF-8 解码为文本）。 */
  private readImportFile(uri: string): string {
    const file: fileIo.File = fileIo.openSync(uri, fileIo.OpenMode.READ_ONLY);
    try {
      const stat: fileIo.Stat = fileIo.statSync(file.fd);
      if (stat.size <= 0 || stat.size > READER_THEMES_IMPORT_MAX_BYTES) {
        throw new Error('主题文件不可读或超过 16 MB');
      }
      const bufferData: ArrayBuffer = new ArrayBuffer(stat.size);
      fileIo.readSync(file.fd, bufferData);
      const decoder: util.TextDecoder = util.TextDecoder.create('utf-8', { fatal: false });
      return decoder.decodeWithStream(new Uint8Array(bufferData), { stream: false });
    } finally {
      try {
        fileIo.closeSync(file);
      } catch (error) {
        // 关闭失败忽略
      }
    }
  }

  private unlinkQuietly(path: string): void {
    if (path.length === 0) {
      return;
    }
    try {
      fileIo.unlinkSync(path);
    } catch (error) {
      // 文件可能已被清理
    }
  }

  private toast(message: string): void {
    this.getUIContext().getPromptAction().showToast({ message: message, duration: 1500 });
  }
}
