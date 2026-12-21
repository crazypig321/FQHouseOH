/**
 * 正文替换规则页（设置 → 书源 → 正文规则；阅读页右上角「正文替换」共用）：
 * 列表展示全部规则（匹配 → 替换为，正则/范围标记，启用开关），右上角「+」添加
 * （输入添加 / 文件导入 / 网络导入）；
 * 规则由 FqReplaceRules 引擎持久化，阅读页排版时按序应用，变更经 store 总线实时刷新。
 */

import { CommonNav } from '../../view/CommonNav';
import { FqTitleBarThreeMenusOptions, ReplaceRulesNavParams } from '../../model/FqNavModels';
import {
  FQ_REPLACE_RULE_MAX,
  FqReplaceRule,
  FqReplaceRules,
} from '../../core/FqReplaceRules';
import { fqAsArray, fqAsRecord } from '../../core/FqJson';
import { FqStoreBus, fqStoreBus } from '../../core/FqStoreBus';
import { FqSheetOptions } from '../../view/sheet/CommonSheet';
import { FqReplaceRuleEditorSheet } from '../../view/sheet/FqReplaceRuleEditorSheet';
import { DialogManager } from '../../utils/DialogUtils';
import { FqMenu, FqMenuItem } from '../../view/CommonMenu';
import { CommonSearch } from '../../view/CommonCom';
import { FqBatchBar, FqBatchBarAction } from '../../view/FqBatchBar';
import { FqCacheEmptyView } from '../../view/FqCacheCommon';
import { FqShareKit } from '../../utils/share/FqShareKit';
import { fqExportTextFileSubdir } from '../../core/FqCacheExport';
import { appState } from '../../entryability/AppState';
import { FQ_TITLE_BAR_INSET } from '../../view/FqPageConst';
import { common } from '@kit.AbilityKit';
import { fileIo, picker } from '@kit.CoreFileKit';
import { util } from '@kit.ArkTS';
import http from '@ohos.net.http';
import { fqApplyImmersiveSystemBar } from '../../utils/FqImmersiveBar';

/** 规则行 FqMenu 锚点前缀（长按弹「编辑/删除」）。 */
const REPLACE_RULE_ROW_PREFIX: string = 'replace_rule_row_';
/** 规则页「添加」菜单锚点 id。 */
const REPLACE_RULES_ADD_ANCHOR_ID: string = 'replace_rules_add_anchor';
/** 规则页「更多」菜单锚点 id。 */
const REPLACE_RULES_MORE_ANCHOR_ID: string = 'replace_rules_more_anchor';
/** 规则页搜索框焦点 id。 */
const REPLACE_RULES_SEARCH_FOCUS_ID: string = 'replace_rules_search';
/** 搜索行高（CommonSearch 默认 40 + 底部留白 10）。 */
const REPLACE_RULES_SEARCH_ROW_HEIGHT: number = 64;
/** 批量底栏高度（四按钮单排 + 底部安全区余量）。 */
const REPLACE_RULES_BATCH_BAR_HEIGHT: number = 130;
/** 导入文件大小上限。 */
const REPLACE_RULES_IMPORT_MAX_BYTES: number = 4 * 1024 * 1024;
/** 导出目录名（Download/<包名>/正文规则/）。 */
const REPLACE_RULES_EXPORT_DIR: string = '正文规则';

@ComponentV2
export struct ReplaceRulesPage {
  private scroller: Scroller = new Scroller();
  @Local rules: FqReplaceRule[] = [];
  @Local storeBus: FqStoreBus = fqStoreBus;
  @Local editorVisible: boolean = false;
  /** 搜索框展开态（标题栏搜索按钮切换）。 */
  @Local showSearchBox: boolean = false;
  /** 搜索输入框实时文本。 */
  @Local searchInput: string = '';
  /** 已应用的搜索关键字（提交后才过滤）。 */
  @Local searchKeyword: string = '';
  /** 批量模式（右上角批量按钮切换）。 */
  @Local batchMode: boolean = false;
  /** 批量模式已勾选规则 id。 */
  @Local selectedIds: string[] = [];
  /** 编辑中的规则 id（空 = 新增）。 */
  private editingId: string = '';
  private editInitPattern: string = '';
  private editInitReplacement: string = '';
  private editInitRegex: boolean = false;
  private editInitScopeBook: boolean = false;
  /** 阅读页带入的当前书（默认范围可选「本书」；空 = 仅全局）。 */
  private bookId: string = '';
  private bookTitle: string = '';
  /** 网络导入进行中（防重复触发）。 */
  private netImporting: boolean = false;

  aboutToAppear(): void {
    this.bookId = ReplaceRulesNavParams.bookId;
    this.bookTitle = ReplaceRulesNavParams.bookTitle;
    ReplaceRulesNavParams.bookId = '';
    ReplaceRulesNavParams.bookTitle = '';
    this.refresh();
  }

  @Monitor('storeBus.replaceRuleVersion')
  onRulesChanged(): void {
    this.refresh();
  }

  /** 本页常驻状态栏：从阅读页（沉浸隐藏状态栏）进入时恢复显示；返回阅读页由阅读页 onShown 重新隐藏。 */
  private ensureStatusBarShown(): void {
    const context: common.UIAbilityContext =
      this.getUIContext().getHostContext() as common.UIAbilityContext;
    fqApplyImmersiveSystemBar(context, true);
  }

  private refresh(): void {
    this.rules = FqReplaceRules.all().slice();
    if (this.selectedIds.length > 0) {
      const alive: string[] = [];
      for (const rule of this.rules) {
        if (this.selectedIds.indexOf(rule.id) >= 0) {
          alive.push(rule.id);
        }
      }
      this.selectedIds = alive;
    }
  }

  /** 显示用规则（关键字过滤：匹配串/替换文本，忽略大小写）。 */
  private visibleRules(): FqReplaceRule[] {
    const keyword: string = this.searchKeyword.trim().toLowerCase();
    if (keyword.length === 0) {
      return this.rules;
    }
    const rows: FqReplaceRule[] = [];
    for (const rule of this.rules) {
      if (rule.pattern.toLowerCase().includes(keyword)
        || rule.replacement.toLowerCase().includes(keyword)) {
        rows.push(rule);
      }
    }
    return rows;
  }

  /** 标题栏右侧菜单（添加 / 搜索 / 批量 / 更多；图标静态，规避 HDS 挂载期冻结）。 */
  /** 标题栏底部插槽高度（搜索框展开时占用一行）。 */
  private titleExtraHeight(): number {
    return this.showSearchBox ? REPLACE_RULES_SEARCH_ROW_HEIGHT : 0;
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
        focusController.requestFocus(REPLACE_RULES_SEARCH_FOCUS_ID);
      } catch (error) {
        // 组件未挂载时忽略
      }
    }, 320);
  }

  build() {
    CommonNav({
      titleBarOp: FqTitleBarThreeMenusOptions(
        // 批量模式标题显示已选数（标题文本可实时刷新；菜单图标静态，规避 HDS 挂载期冻结）
        this.batchMode ? `已选 ${this.selectedIds.length} 条` : '正文规则',
        $r('sys.symbol.plus'), 'add', (): void => {
          this.openAddMenu();
        },
        $r('sys.symbol.magnifyingglass'), 'search', (): void => {
          this.toggleSearchBox();
        },
        $r('sys.symbol.dot_grid_2x2'), 'more', (): void => {
          this.openMoreMenu();
        },
        `共 ${this.rules.length} 条`, {
          builder: (): void => {
            this.TitleExtraBuilder();
          },
          height: this.titleExtraHeight(),
        }),
      scroller: this.scroller,
      // 搜索框常驻标题栏下方，不随滚动隐藏
      isSearchBarScroller: false,
      doubleTapToTop: true,
      // 批量模式中返回先退出批量，再次返回才退出页面
      backPressed: (): boolean => {
        if (this.batchMode) {
          this.exitBatchMode();
          return true;
        }
        return false;
      },
      // 页面可见时常驻状态栏（从阅读页沉浸进入时状态栏原为隐藏，需主动恢复）
      onShown: (): void => {
        this.ensureStatusBarShown();
      },
    }) {
      Stack({ alignContent: Alignment.Top }) {
        if (this.rules.length === 0) {
          // 空态：与章节缓存页共用 FqCacheEmptyView，保持 UI 一致
          FqCacheEmptyView({
            icon: $r('sys.symbol.plus'),
            tint: '#FF3B82F6',
            title: '暂无正文替换规则',
            subtitle: '点击右上角「+」输入添加或从文件导入；规则支持正则与按书生效。',
          })
        } else {
          List({ space: 12, scroller: this.scroller }) {
            ForEach(this.visibleRules(), (rule: FqReplaceRule) => {
              ListItem() {
                this.RuleRow(rule)
              }
            }, (rule: FqReplaceRule): string =>
              `${rule.id}_${rule.enabled}_${this.batchMode && this.isSelected(rule.id) ? '1' : '0'}`)
            if (this.visibleRules().length === 0) {
              ListItem() {
                Column({ space: 8 }) {
                  Text('没有匹配的规则')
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
            + (this.showSearchBox ? REPLACE_RULES_SEARCH_ROW_HEIGHT : 0))
          .contentEndOffset(appState.bottomRect + 24
            + (this.batchMode ? REPLACE_RULES_BATCH_BAR_HEIGHT : 0))
          .scrollBar(BarState.Off)
          .edgeEffect(EdgeEffect.Spring)
        }

        // 批量操作底栏（公共组件：全选/分享/导出/删除）
        if (this.batchMode) {
          FqBatchBar({
            countText: `已选 ${this.selectedIds.length} 条`,
            actions: this.batchBarActions(),
            maxPerRow: 6,
            onCancel: (): void => {
              this.exitBatchMode();
            },
          })
        }

        // 「添加」菜单锚点（标题栏三个菜单中最左一个：右缘偏移两个菜单位 96 + 16）
        Row() {
          Column()
            .id(REPLACE_RULES_ADD_ANCHOR_ID)
            .width(24)
            .height(24)
        }
        .width('100%')
        .justifyContent(FlexAlign.End)
        .padding({ right: 112 })
        .margin({ top: appState.topRect + 16 })

        // 「更多」菜单锚点（标题栏三个菜单中最右一个：右缘 16）
        Row() {
          Column()
            .id(REPLACE_RULES_MORE_ANCHOR_ID)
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

      // 编辑器半模态宿主（添加规则）
      Column()
        .width(0)
        .height(0)
        .bindSheet(this.editorVisible, this.EditorHost(), FqSheetOptions((): void => {
          this.editorVisible = false;
        }, 620))
    }
  }

  /** 标题栏底部插槽：搜索框（对齐书架页）。 */
  @Builder
  private TitleExtraBuilder() {
    Column() {
      if (this.showSearchBox) {
        CommonSearch({
          searchValue: this.searchInput,
          placeholderValue: '搜索规则内容',
          focusId: REPLACE_RULES_SEARCH_FOCUS_ID,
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

  /** 规则是否已勾选（批量模式）。 */
  private isSelected(id: string): boolean {
    return this.selectedIds.indexOf(id) >= 0;
  }

  /** 勾选/取消勾选（批量模式）。 */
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

  /** 进入/退出批量模式（右上角菜单切换，进入清空勾选；勾选圈/开关切换带过渡动画）。 */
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

  /** 批量底栏按钮（全选/启用/停用/分享/导出/删除）。 */
  private batchBarActions(): FqBatchBarAction[] {
    return [
      new FqBatchBarAction('selectAll', this.allVisibleSelected() ? '取消全选' : '全选', false,
        (): void => {
          this.toggleSelectAll();
        }),
      new FqBatchBarAction('enable', '启用', false, (): void => {
        this.batchSetEnabled(true);
      }),
      new FqBatchBarAction('disable', '停用', false, (): void => {
        this.batchSetEnabled(false);
      }),
      new FqBatchBarAction('share', '分享', false, (): void => {
        this.shareRules(this.selectedRules());
      }),
      new FqBatchBarAction('export', '导出', false, (): void => {
        this.exportRules(this.selectedRules());
      }),
      new FqBatchBarAction('delete', '删除', false, (): void => {
        this.confirmDeleteSelected();
      }),
    ];
  }

  /** 批量启用/停用勾选规则（一次落盘，保持批量模式与勾选）。 */
  private batchSetEnabled(enabled: boolean): void {
    const rows: FqReplaceRule[] = this.selectedRules();
    if (rows.length === 0) {
      this.toast('请先勾选要操作的规则');
      return;
    }
    const ids: string[] = [];
    for (const rule of rows) {
      ids.push(rule.id);
    }
    const changed: number = FqReplaceRules.setEnabledMany(ids, enabled);
    this.refresh();
    if (changed === 0) {
      this.toast(enabled ? '所选规则均已启用' : '所选规则均已停用');
      return;
    }
    this.toast(enabled ? `已启用 ${changed} 条规则` : `已停用 ${changed} 条规则`);
  }

  private allVisibleSelected(): boolean {
    const rows: FqReplaceRule[] = this.visibleRules();
    if (rows.length === 0) {
      return false;
    }
    for (const rule of rows) {
      if (!this.isSelected(rule.id)) {
        return false;
      }
    }
    return true;
  }

  private toggleSelectAll(): void {
    const rows: FqReplaceRule[] = this.visibleRules();
    const allSelected: boolean = this.allVisibleSelected();
    this.getUIContext().animateTo({ duration: 200, curve: Curve.EaseInOut }, (): void => {
      if (allSelected) {
        this.selectedIds = [];
        return;
      }
      const ids: string[] = [];
      for (const rule of rows) {
        ids.push(rule.id);
      }
      this.selectedIds = ids;
    });
  }

  /** 已勾选规则（批量导出/分享/删除）。 */
  private selectedRules(): FqReplaceRule[] {
    const rows: FqReplaceRule[] = [];
    for (const rule of this.rules) {
      if (this.isSelected(rule.id)) {
        rows.push(rule);
      }
    }
    return rows;
  }

  /** 「更多」菜单：批量模式 / 分享规则 / 导出规则 / 清除规则。 */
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
    shareItem.label = '分享规则';
    shareItem.onAction = (): void => {
      FqMenu.dismiss();
      this.shareRules(this.rules);
    };
    items.push(shareItem);
    const exportItem: FqMenuItem = new FqMenuItem();
    exportItem.icon = $r('sys.symbol.download');
    exportItem.label = '导出规则';
    exportItem.onAction = (): void => {
      FqMenu.dismiss();
      this.exportRules(this.rules);
    };
    items.push(exportItem);
    const clearItem: FqMenuItem = new FqMenuItem();
    clearItem.icon = $r('sys.symbol.trash');
    clearItem.label = '清除规则';
    clearItem.onAction = (): void => {
      FqMenu.dismiss();
      this.confirmClearAll();
    };
    items.push(clearItem);
    FqMenu.open(this.getUIContext(), REPLACE_RULES_MORE_ANCHOR_ID, items);
  }

  /** 「添加」菜单：输入添加 / 文件导入 / 网络导入。 */
  private openAddMenu(): void {
    const items: FqMenuItem[] = [];
    const inputItem: FqMenuItem = new FqMenuItem();
    inputItem.icon = $r('sys.symbol.doc_plaintext');
    inputItem.label = '输入添加';
    inputItem.onAction = (): void => {
      FqMenu.dismiss();
      this.openEditor();
    };
    items.push(inputItem);
    const fileItem: FqMenuItem = new FqMenuItem();
    fileItem.icon = $r('sys.symbol.externaldrive');
    fileItem.label = '文件导入';
    fileItem.onAction = (): void => {
      FqMenu.dismiss();
      this.pickImportFile();
    };
    items.push(fileItem);
    const netItem: FqMenuItem = new FqMenuItem();
    netItem.icon = $r('sys.symbol.download');
    netItem.label = '网络导入';
    netItem.onAction = (): void => {
      FqMenu.dismiss();
      this.openNetImportDialog();
    };
    items.push(netItem);
    FqMenu.open(this.getUIContext(), REPLACE_RULES_ADD_ANCHOR_ID, items);
  }

  /** 网络导入弹窗：输入规则 JSON 地址，下载后按 id 合并。 */
  private openNetImportDialog(): void {
    DialogManager.InputTextField('网络导入规则', '', 'https://…',
      '输入正文替换规则 JSON 地址，下载后自动导入',
      (url: string): void => {
        this.importFromNet(url);
      }, '下载');
  }

  /** 下载规则 JSON 并导入（与文件导入共用解析逻辑）。 */
  private async importFromNet(url: string): Promise<void> {
    if (this.netImporting) {
      return;
    }
    this.netImporting = true;
    this.toast('正在下载规则…');
    const client: http.HttpRequest = http.createHttp();
    try {
      const response: http.HttpResponse = await client.request(url, {
        method: http.RequestMethod.GET,
        expectDataType: http.HttpDataType.STRING,
        connectTimeout: 10000,
        readTimeout: 15000,
      });
      if (response.responseCode < 200 || response.responseCode >= 300) {
        throw new Error(`下载失败（${response.responseCode}）`);
      }
      const text: string = typeof response.result === 'string' ? response.result : '';
      if (text.trim().length === 0) {
        throw new Error('规则内容为空');
      }
      this.importRulesFromText(text);
    } catch (error) {
      this.toast(error instanceof Error && error.message.length > 0
        ? error.message : '网络导入失败，请检查网址');
    } finally {
      client.destroy();
      this.netImporting = false;
    }
  }

  /** 从本地 JSON 文件导入规则：系统选择器 → 读取 → 按 id 合并。 */
  private async pickImportFile(): Promise<void> {
    try {
      const docPicker: picker.DocumentViewPicker = new picker.DocumentViewPicker();
      const uris: string[] = await docPicker.select({
        maxSelectNumber: 1,
        fileSuffixFilters: ['json', 'txt'],
      });
      if (uris.length === 0) {
        return;
      }
      const text: string = this.readImportFile(uris[0]);
      this.importRulesFromText(text);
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
      if (stat.size <= 0 || stat.size > REPLACE_RULES_IMPORT_MAX_BYTES) {
        throw new Error('规则文件不可读或超过 4 MB');
      }
      const buffer: ArrayBuffer = new ArrayBuffer(stat.size);
      fileIo.readSync(file.fd, buffer);
      const decoder: util.TextDecoder = util.TextDecoder.create('utf-8', { fatal: false });
      return decoder.decodeWithStream(new Uint8Array(buffer), { stream: false });
    } finally {
      try {
        fileIo.closeSync(file);
      } catch (error) {
        // 关闭失败忽略
      }
    }
  }

  /** 解析导入文本（规则对象数组），按 id 合并；返回新增条数。 */
  private importRulesFromText(text: string): void {
    let parsed: Object | null = null;
    try {
      parsed = JSON.parse(text);
    } catch (error) {
      this.toast('导入内容不是有效的规则 JSON');
      return;
    }
    const values: Object[] | null = fqAsArray(parsed);
    if (values === null) {
      this.toast('导入内容需为规则对象数组');
      return;
    }
    const rules: FqReplaceRule[] = [];
    for (const value of values) {
      const rec: Record<string, Object> | null = fqAsRecord(value);
      if (rec === null) {
        continue;
      }
      const rule: FqReplaceRule | null = FqReplaceRule.fromRecord(rec);
      if (rule !== null) {
        rules.push(rule);
      }
    }
    if (rules.length === 0) {
      this.toast('未找到有效的替换规则');
      return;
    }
    const added: number = FqReplaceRules.merge(rules);
    this.refresh();
    this.toast(added > 0 ? `已导入 ${added} 条规则` : '未导入新规则（本机已存在或已达上限）');
  }

  /** 规则 JSON 导出文本。 */
  private rulesExportText(rows: FqReplaceRule[]): string {
    const records: Record<string, Object>[] = [];
    for (const rule of rows) {
      records.push(rule.toRecord());
    }
    return JSON.stringify(records);
  }

  /** 导出规则到 Download/<包名>/正文规则/。 */
  private async exportRules(rows: FqReplaceRule[]): Promise<void> {
    if (rows.length === 0) {
      this.toast('暂无可导出的规则');
      return;
    }
    try {
      await fqExportTextFileSubdir(getContext(this), REPLACE_RULES_EXPORT_DIR,
        `fqhouse-replace-rules-${Date.now()}.json`, this.rulesExportText(rows));
      this.toast(`已导出 ${rows.length} 条规则到「正文规则」文件夹`);
    } catch (error) {
      this.toast('导出失败，请重试');
    }
  }

  /** 分享规则：优先分享「对方打开即导入」的链接；体积超限回退 JSON 文件分享。 */
  private async shareRules(rows: FqReplaceRule[]): Promise<void> {
    if (rows.length === 0) {
      this.toast('暂无可分享的规则');
      return;
    }
    const sent: number = FqShareKit.shareReplaceRules(rows);
    if (sent > 0) {
      return;
    }
    try {
      const path: string = await fqExportTextFileSubdir(getContext(this), REPLACE_RULES_EXPORT_DIR,
        `fqhouse-replace-rules-${Date.now()}.json`, this.rulesExportText(rows));
      const ok: boolean = FqShareKit.shareExportFile(path, `正文替换规则·${rows.length} 条.json`,
        '番茄之家·正文替换规则（可在正文规则页导入）');
      this.toast(ok ? '规则体积较大，已改为文件分享' : '分享失败，请重试');
    } catch (error) {
      this.toast('分享失败，请重试');
    }
  }

  /** 批量删除勾选规则（确认后删除并退出批量模式）。 */
  private confirmDeleteSelected(): void {
    const rows: FqReplaceRule[] = this.selectedRules();
    if (rows.length === 0) {
      this.toast('请先勾选要删除的规则');
      return;
    }
    const ids: string[] = [];
    for (const rule of rows) {
      ids.push(rule.id);
    }
    DialogManager.ShowConfirm('删除替换规则', `确定删除选中的 ${ids.length} 条规则？删除后不可恢复。`,
      '删除', (): void => {
        for (const id of ids) {
          FqReplaceRules.remove(id);
        }
        this.exitBatchMode();
        this.refresh();
        this.toast(`已删除 ${ids.length} 条规则`);
      });
  }

  /** 清除全部规则（确认后清空）。 */
  private confirmClearAll(): void {
    if (this.rules.length === 0) {
      this.toast('暂无规则可清除');
      return;
    }
    DialogManager.ShowConfirm('清除全部规则', `确定清除全部 ${this.rules.length} 条替换规则？清除后不可恢复。`,
      '清除', (): void => {
        FqReplaceRules.clear();
        this.exitBatchMode();
        this.refresh();
        this.toast('已清除全部规则');
      });
  }

  private toast(message: string): void {
    this.getUIContext().getPromptAction().showToast({ message: message, duration: 1500 });
  }

  /** 规则行：匹配 → 替换为，右正则/范围标记 + 启用开关；长按删除。
   *  批量模式显示勾选圈，点击行勾选/取消。 */
  @Builder
  private RuleRow(rule: FqReplaceRule) {
    Row({ space: 12 }) {
      Column({ space: 6 }) {
        Text(rule.pattern)
          .fontSize(14)
          .fontColor($r('sys.color.font_primary'))
          .maxLines(2)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Text(rule.replacement.length > 0 ? `→ ${rule.replacement}` : '→ 删除匹配内容')
          .fontSize(12.5)
          .fontColor($r('sys.color.font_secondary'))
          .maxLines(2)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Row({ space: 6 }) {
          if (rule.isRegex) {
            this.Badge('正则')
          }
          this.Badge(rule.bookId.length > 0 ? '本书' : '全局')
        }
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)

      // 勾选圈固定在条目右侧（对齐书源页批量行；开关与勾选位互换带过渡动画）
      if (this.batchMode) {
        SymbolGlyph(this.isSelected(rule.id)
          ? $r('sys.symbol.checkmark_circle_fill') : $r('sys.symbol.circle'))
          .fontSize(24)
          .fontColor([this.isSelected(rule.id) ? appState.accentColor
            : $r('sys.color.icon_tertiary')])
          .transition(TransitionEffect.OPACITY)
      } else {
        Toggle({ type: ToggleType.Switch, isOn: rule.enabled })
          .selectedColor(appState.accentColor)
          .onChange((isOn: boolean): void => {
            FqReplaceRules.setEnabled(rule.id, isOn);
          })
          .transition(TransitionEffect.OPACITY)
      }
    }
    .width('100%')
    .padding({ left: 14, right: 14, top: 12, bottom: 12 })
    .borderRadius(16)
    .backgroundColor($r('sys.color.comp_background_list_card'))
    .border({ width: 0.6, color: appState.isDark ? $r('sys.color.comp_divider') : Color.Transparent })
    .alignItems(VerticalAlign.Center)
    .id(REPLACE_RULE_ROW_PREFIX + rule.id)
    .onClick((): void => {
      if (this.batchMode) {
        this.toggleSelected(rule.id);
        return;
      }
      // 点击条目进入编辑；启用开关只在右侧开关组件处切换
      this.openEditor(rule);
    })
    .gesture(LongPressGesture({ repeat: false, duration: 400 })
      .onAction((): void => {
        if (this.batchMode) {
          this.toggleSelected(rule.id);
          return;
        }
        this.openRuleMenu(rule);
      }))
  }

  @Builder
  private Badge(text: string) {
    Text(text)
      .fontSize(10.5)
      .fontColor(appState.accentColor)
      .padding({ left: 7, right: 7, top: 2, bottom: 2 })
      .borderRadius(7)
      .backgroundColor($r('sys.color.comp_background_tertiary'))
  }

  /** 长按规则：弹出「编辑 / 删除」菜单。 */
  private openRuleMenu(rule: FqReplaceRule): void {
    const items: FqMenuItem[] = [];
    const editItem: FqMenuItem = new FqMenuItem();
    editItem.label = '编辑';
    editItem.icon = $r('sys.symbol.gearshape');
    editItem.onAction = (): void => {
      this.openEditor(rule);
    };
    items.push(editItem);
    const shareItem: FqMenuItem = new FqMenuItem();
    shareItem.label = '分享';
    shareItem.icon = $r('sys.symbol.share');
    shareItem.onAction = (): void => {
      FqMenu.dismiss();
      this.shareRules([rule]);
    };
    items.push(shareItem);
    const exportItem: FqMenuItem = new FqMenuItem();
    exportItem.label = '导出';
    exportItem.icon = $r('sys.symbol.download');
    exportItem.onAction = (): void => {
      FqMenu.dismiss();
      this.exportRules([rule]);
    };
    items.push(exportItem);
    const deleteItem: FqMenuItem = new FqMenuItem();
    deleteItem.label = '删除';
    deleteItem.icon = $r('sys.symbol.trash');
    deleteItem.onAction = (): void => {
      this.confirmDelete(rule);
    };
    items.push(deleteItem);
    FqMenu.open(this.getUIContext(), REPLACE_RULE_ROW_PREFIX + rule.id, items);
  }

  private confirmDelete(rule: FqReplaceRule): void {
    DialogManager.ShowConfirm('删除替换规则',
      `确定删除「${rule.pattern.length > 20 ? `${rule.pattern.substring(0, 20)}…` : rule.pattern}」？`,
      '删除', (): void => {
        FqReplaceRules.remove(rule.id);
        this.refresh();
        this.getUIContext().getPromptAction().showToast({ message: '已删除', duration: 1200 });
      });
  }

  /** 打开编辑/新增半模态（rule 为空 = 新增）。 */
  private openEditor(rule: FqReplaceRule | null = null): void {
    if (rule === null && FqReplaceRules.all().length >= FQ_REPLACE_RULE_MAX) {
      this.getUIContext().getPromptAction().showToast({
        message: `最多 ${FQ_REPLACE_RULE_MAX} 条规则`,
        duration: 1500,
      });
      return;
    }
    this.editingId = rule !== null ? rule.id : '';
    this.editInitPattern = rule !== null ? rule.pattern : '';
    this.editInitReplacement = rule !== null ? rule.replacement : '';
    this.editInitRegex = rule !== null ? rule.isRegex : false;
    this.editInitScopeBook = rule !== null && rule.bookId.length > 0;
    this.editorVisible = true;
  }

  @Builder
  private EditorHost() {
    FqReplaceRuleEditorSheet({
      bookId: this.bookId,
      bookTitle: this.bookTitle,
      isEdit: this.editingId.length > 0,
      initPattern: this.editInitPattern,
      initReplacement: this.editInitReplacement,
      initRegex: this.editInitRegex,
      initScopeBook: this.editInitScopeBook,
      onSave: (pattern: string, replacement: string, isRegex: boolean, bookId: string): void => {
        this.editorVisible = false;
        if (this.editingId.length > 0) {
          const ok: boolean = FqReplaceRules.update(this.editingId, pattern, replacement, isRegex, bookId);
          this.editingId = '';
          if (!ok) {
            this.getUIContext().getPromptAction().showToast({
              message: '保存失败：内容为空或正则无效',
              duration: 1800,
            });
            return;
          }
          this.refresh();
          this.getUIContext().getPromptAction().showToast({ message: '规则已更新', duration: 1200 });
          return;
        }
        const rule: FqReplaceRule | null = FqReplaceRules.add(pattern, replacement, isRegex, bookId);
        if (rule === null) {
          this.getUIContext().getPromptAction().showToast({
            message: isRegex ? '正则表达式无效或内容为空' : '内容为空或已达规则上限',
            duration: 1800,
          });
          return;
        }
        this.refresh();
        this.getUIContext().getPromptAction().showToast({ message: '规则已添加', duration: 1200 });
      },
      onCancel: (): void => {
        this.editingId = '';
        this.editorVisible = false;
      },
    })
  }
}
