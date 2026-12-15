/**
 * Legado 书源管理页（设置-服务-Legado 书源）：
 * - 书源列表：Legado（开源阅读）书源 JSON 导入（粘贴/本地文件/网络订阅），
 *   长按弹菜单启停/查看 JSON/删除；
 * - 导入：右上角 + 按钮打开菜单——粘贴/手动输入、导入本地 JSON 文件、
 *   网络导入（输入书源订阅网址自动下载）；
 * - 说明：书源格式、去重规则与上限说明。
 */

import http from '@ohos.net.http';
import { BusinessError, pasteboard } from '@kit.BasicServicesKit';
import { picker, fileIo } from '@kit.CoreFileKit';
import { util } from '@kit.ArkTS';
import { CommonNav } from '../../view/CommonNav';
import { FqTitleBarMenuOptions } from '../../model/FqNavModels';
import { FqLegadoSourceEntry, FQ_LEGADO_MAX_SOURCES, fqLegadoSources } from '../../core/FqLegadoSources';
import { LegadoSourceNavParams, ROUTE_LEGADO_SOURCE } from '../../model/FqNavModels';
import { NavPathUtils } from '../../utils/NavPathUtils';
import { fqStoreBus, FqStoreBus } from '../../core/FqStoreBus';
import { DialogManager } from '../../utils/DialogUtils';
import { FqMenu, FqMenuItem } from '../../view/CommonMenu';
import { FqCacheEmptyView } from '../../view/FqCacheCommon';
import { CommonSheet, FqSheetOptions } from '../../view/sheet/CommonSheet';
import { appState } from '../../entryability/AppState';
import { FqColorUtils } from '../../utils/FqColorUtils';

/** 标题栏下方内容起始偏移。 */
const FQ_LEGADO_TOP_INSET: number = 56;
/** 行内分割线左侧避让：行 padding 14 + 头像 34 + 间距 12。 */
const FQ_LEGADO_ROW_DIVIDER_INSET: number = 60;
/** 导入菜单锚点（标题栏右上角按钮，菜单位置跟随按钮）。 */
const LEGADO_IMPORT_TITLE_ANCHOR_ID: string = 'legado_import_title_anchor';
/** 粘贴导入文本域长度上限（大书源包走文件/网络导入）。 */
const FQ_LEGADO_PASTE_MAX_CHARS: number = 200000;

@ComponentV2
export struct LegadoSourcesPage {
  private scroller: Scroller = new Scroller();
  /** store 版本总线（导入/启停/删除实时刷新）。 */
  @Local storeBus: FqStoreBus = fqStoreBus;
  /** 书源列表快照（store 版本变化时刷新）。 */
  @Local sources: FqLegadoSourceEntry[] = [];
  /** 网络导入进行中（防重复触发）。 */
  @Local netImporting: boolean = false;
  /** 「查看 JSON」半模态 sheet。 */
  @Local jsonSheetVisible: boolean = false;
  @Local jsonSheetTitle: string = '';
  @Local jsonSheetText: string = '';

  aboutToAppear(): void {
    this.refresh();
  }

  @Monitor('storeBus.legadoSourceVersion')
  onSourceStoreChange(): void {
    this.refresh();
  }

  build() {
    CommonNav({
      titleBarOp: FqTitleBarMenuOptions('Legado 书源',
        $r('sys.symbol.plus'), 'import', (): void => {
          this.openImportMenu(LEGADO_IMPORT_TITLE_ANCHOR_ID);
        }),
      scroller: this.scroller,
    }) {
      Stack({ alignContent: Alignment.Top }) {
        List({ space: 12 }) {
          ListItem() {
            this.SectionHeader(`书源（${this.sources.length}/${FQ_LEGADO_MAX_SOURCES}）`)
          }
          ListItem() {
            this.SourceCard()
          }
          ListItem() {
            this.SectionHeader('说明')
          }
          ListItem() {
            this.NoteCard()
          }
        }
        .width('100%')
        .height('100%')
        .padding({ left: 16, right: 16, top: 10 })
        .scrollBar(BarState.Off)
        .edgeEffect(EdgeEffect.Spring)
        .contentStartOffset(appState.topRect + FQ_LEGADO_TOP_INSET)
        // 底部避让统一走 contentEndOffset，沉浸模式底部无内容色块
        .contentEndOffset(appState.bottomRect + 24)

        // 导入菜单锚点（对齐标题栏右上角 + 按钮：单菜单右缘偏移 16）
        Row() {
          Column()
            .id(LEGADO_IMPORT_TITLE_ANCHOR_ID)
            .width(24)
            .height(24)
        }
        .width('100%')
        .justifyContent(FlexAlign.End)
        .padding({ right: 16 })
        .margin({ top: appState.topRect + 16 })
      }
      .bindSheet(this.jsonSheetVisible, this.JsonSheetBuilder(),
        FqSheetOptions((): void => {
          this.closeJsonSheet();
        }, 600))
    }
  }

  private refresh(): void {
    this.sources = fqLegadoSources().all().slice();
  }

  /** 书源卡片：书源行列表 + 空态提示。 */
  @Builder
  private SourceCard() {
    Column() {
      ForEach(this.sources, (entry: FqLegadoSourceEntry, index: number) => {
        if (index > 0) {
          this.RowDivider()
        }
        this.SourceRow(entry)
      }, (entry: FqLegadoSourceEntry) =>
        `legado_src_${entry.sourceUrl}_${entry.enabled}`)
      if (this.sources.length === 0) {
        FqCacheEmptyView({
          icon: $r('sys.symbol.book'),
          tint: '#FF3B82F6',
          title: '暂无书源',
          subtitle: '点右上角 + 按钮导入 Legado（开源阅读）书源',
        })
      }
    }
    .borderRadius(16)
    .backgroundColor($r('sys.color.comp_background_list_card'))
    .border({
      width: 0.6,
      color: appState.isDark ? $r('sys.color.comp_divider') : Color.Transparent,
    })
    .width('100%')
  }

  /** 单个书源行：头像 + 名称/分组与地址 + 启用勾。 */
  @Builder
  private SourceRow(entry: FqLegadoSourceEntry) {
    Row({ space: 12 }) {
      Text(entry.name.length > 0 ? entry.name.substring(0, 1) : '书')
        .fontSize(16)
        .fontWeight(FontWeight.Bold)
        .fontColor(appState.accentColor)
        .width(34)
        .height(34)
        .borderRadius(17)
        .textAlign(TextAlign.Center)
        .backgroundColor(FqColorUtils.withOpacity(appState.accentColor, 0.12))

      Column({ space: 3 }) {
        Text(entry.name)
          .fontSize(14.5)
          .fontWeight(FontWeight.Medium)
          .fontColor(entry.enabled
            ? $r('sys.color.font_primary') : $r('sys.color.font_tertiary'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Text(this.sourceSubtitle(entry))
          .fontSize(11.5)
          .fontColor($r('sys.color.font_secondary'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)

      if (entry.enabled) {
        SymbolGlyph($r('sys.symbol.checkmark'))
          .fontSize(15)
          .fontColor([appState.accentColor])
      }
    }
    .width('100%')
    .padding({ left: 14, right: 14, top: 11, bottom: 11 })
    .alignItems(VerticalAlign.Center)
    .id(`legado_row_${entry.sourceUrl}`)
    .onClick((): void => {
      this.openSourcePage(entry);
    })
    .gesture(
      LongPressGesture({ repeat: false, duration: 400 })
        .onAction((): void => {
          this.openSourceMenu(entry);
        })
    )
  }

  /** 点击书源行：进入单书源搜索/发现页（停用书源提示先启用）。 */
  private openSourcePage(entry: FqLegadoSourceEntry): void {
    if (!entry.enabled) {
      this.getUIContext().getPromptAction().showToast({
        message: '书源已停用，长按行可启用',
        duration: 1500,
      });
      return;
    }
    LegadoSourceNavParams.sourceUrl = entry.sourceUrl;
    LegadoSourceNavParams.sourceName = entry.name;
    NavPathUtils.push(ROUTE_LEGADO_SOURCE);
  }

  /** 「查看 JSON」半模态（CommonSheet 壳：标题 + 复制按钮 + 等宽文本）。 */
  @Builder
  private JsonSheetBuilder() {
    CommonSheet({
      sheetTitle: this.jsonSheetTitle,
      sheetSubtitle: '书源 JSON',
      showManage: true,
      manageIcon: $r('sys.symbol.doc_text'),
      manageClick: (): void => {
        this.copyJson();
      },
    }) {
      Scroll() {
        Text(this.jsonSheetText)
          .fontSize(11.5)
          .fontFamily('monospace')
          .fontColor($r('sys.color.font_secondary'))
          .lineHeight(17)
          .width('100%')
          .textAlign(TextAlign.Start)
      }
      .align(Alignment.TopStart)
      .scrollBar(BarState.Off)
      .edgeEffect(EdgeEffect.Spring)
      .padding({ left: 16, right: 16, bottom: 16 })
      .width('100%')
      .height('100%')
    }
  }

  /** 说明卡片。 */
  @Builder
  private NoteCard() {
    Column({ space: 8 }) {
      this.NoteText('书源兼容 Legado（开源阅读）书源 JSON 格式（bookSourceUrl、bookSourceName 必填），支持单个对象或数组批量导入；相同地址的书源重复导入时覆盖更新，并保留启停状态。')
      this.NoteText('导入方式：右上角 + 菜单支持粘贴/手动输入、本地 JSON 文件（json/txt，2 MB 以内）与网络导入（输入书源订阅网址自动下载）。')
      this.NoteText('点击书源进入搜索/发现页；长按书源可启用/停用、查看 JSON 或删除；停用的书源不参与搜索与发现。书源上限 200 个。')
    }
    .alignItems(HorizontalAlign.Start)
    .width('100%')
    .padding(14)
    .borderRadius(16)
    .backgroundColor($r('sys.color.comp_background_list_card'))
    .border({
      width: 0.6,
      color: appState.isDark ? $r('sys.color.comp_divider') : Color.Transparent,
    })
  }

  /** 说明段落文本（统一样式）。 */
  @Builder
  private NoteText(message: string) {
    Text(message)
      .fontSize(12.5)
      .fontColor($r('sys.color.font_secondary'))
      .lineHeight(19)
      .width('100%')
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
      .margin({ left: FQ_LEGADO_ROW_DIVIDER_INSET, right: 12 })
  }

  /** 书源行副标题（分组 · 地址；停用追加「已停用」）。 */
  private sourceSubtitle(entry: FqLegadoSourceEntry): string {
    const base: string = entry.group.length > 0
      ? `${entry.group} · ${entry.sourceUrl}` : entry.sourceUrl;
    return entry.enabled ? base : `${base}（已停用）`;
  }

  /** 长按书源：启停 / 查看 JSON / 删除菜单。 */
  private openSourceMenu(entry: FqLegadoSourceEntry): void {
    const items: FqMenuItem[] = [];
    const toggleItem: FqMenuItem = new FqMenuItem();
    toggleItem.label = entry.enabled ? '停用' : '启用';
    toggleItem.icon = entry.enabled
      ? $r('sys.symbol.pause') : $r('sys.symbol.play');
    toggleItem.onAction = (): void => {
      this.toggleSource(entry);
    };
    items.push(toggleItem);
    const jsonItem: FqMenuItem = new FqMenuItem();
    jsonItem.label = '查看 JSON';
    jsonItem.icon = $r('sys.symbol.doc_text');
    jsonItem.onAction = (): void => {
      this.openJsonSheet(entry);
    };
    items.push(jsonItem);
    const deleteItem: FqMenuItem = new FqMenuItem();
    deleteItem.label = '删除';
    deleteItem.icon = $r('sys.symbol.trash');
    deleteItem.onAction = (): void => {
      this.confirmDeleteSource(entry);
    };
    items.push(deleteItem);
    FqMenu.open(this.getUIContext(), `legado_row_${entry.sourceUrl}`, items);
  }

  /** 启停书源。 */
  private toggleSource(entry: FqLegadoSourceEntry): void {
    const enabled: boolean = !entry.enabled;
    fqLegadoSources().setEnabled(entry.sourceUrl, enabled);
    this.getUIContext().getPromptAction().showToast({
      message: enabled ? '已启用' : '已停用',
      duration: 1000,
    });
  }

  /** 删除书源确认。 */
  private confirmDeleteSource(entry: FqLegadoSourceEntry): void {
    DialogManager.ShowConfirm('删除书源', `确定删除「${entry.name}」？删除后不可恢复。`,
      '删除', (): void => {
        fqLegadoSources().remove(entry.sourceUrl);
        this.getUIContext().getPromptAction()
          .showToast({ message: '已删除', duration: 1000 });
      });
  }

  /** 打开「查看 JSON」半模态。 */
  private openJsonSheet(entry: FqLegadoSourceEntry): void {
    this.jsonSheetTitle = entry.name;
    this.jsonSheetText = entry.sourceJson;
    this.jsonSheetVisible = true;
  }

  /** 关闭「查看 JSON」半模态。 */
  private closeJsonSheet(): void {
    this.jsonSheetVisible = false;
  }

  /** 复制书源 JSON 到剪贴板。 */
  private copyJson(): void {
    const data: pasteboard.PasteData =
      pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, this.jsonSheetText);
    pasteboard.getSystemPasteboard().setData(data).then((): void => {
      this.getUIContext().getPromptAction()
        .showToast({ message: '已复制书源 JSON', duration: 1200 });
    });
  }

  /** 导入菜单（右上角 + 按钮）：粘贴、文件、网络。 */
  private openImportMenu(anchorId: string): void {
    const items: FqMenuItem[] = [];
    const pasteItem: FqMenuItem = new FqMenuItem();
    pasteItem.label = '粘贴 / 手动输入';
    pasteItem.icon = $r('sys.symbol.doc_plaintext');
    pasteItem.onAction = (): void => {
      this.openPasteImportDialog();
    };
    items.push(pasteItem);
    const fileItem: FqMenuItem = new FqMenuItem();
    fileItem.label = '导入 JSON 文件';
    fileItem.icon = $r('sys.symbol.externaldrive');
    fileItem.onAction = (): void => {
      this.pickImportFile();
    };
    items.push(fileItem);
    const netItem: FqMenuItem = new FqMenuItem();
    netItem.label = '网络导入（书源订阅）';
    netItem.icon = $r('sys.symbol.download');
    netItem.onAction = (): void => {
      this.openNetImportDialog();
    };
    items.push(netItem);
    FqMenu.open(this.getUIContext(), anchorId, items);
  }

  /** 粘贴导入弹窗：多行文本输入书源 JSON，确认后解析导入。 */
  private openPasteImportDialog(): void {
    DialogManager.InputMultiTextField('导入书源', '', '粘贴书源 JSON（单对象或数组）',
      '兼容 Legado（开源阅读）书源格式，bookSourceUrl、bookSourceName 必填',
      FQ_LEGADO_PASTE_MAX_CHARS, (text: string): void => {
        this.importFromText(text);
      });
  }

  /** 网络导入弹窗：输入书源订阅网址，确认后下载并解析导入。 */
  private openNetImportDialog(): void {
    DialogManager.InputTextField('网络导入书源', '', 'https://…',
      '输入书源订阅网址，下载后自动导入（2 MB 以内）',
      (url: string): void => {
        this.importFromNet(url);
      }, '下载');
  }

  /** 从本地 JSON 文件导入：系统选择器（json/txt）→ 读取 → 解析导入。 */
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
      this.importFromText(text);
    } catch (error) {
      const err: BusinessError = error as BusinessError;
      this.getUIContext().getPromptAction().showToast({
        message: err.message.length > 0 ? err.message : '读取文件失败，请重试',
        duration: 2000,
      });
    }
  }

  /** 读取导入文件（≤2MB），UTF-8 解码为文本。 */
  private readImportFile(uri: string): string {
    const file: fileIo.File = fileIo.openSync(uri, fileIo.OpenMode.READ_ONLY);
    try {
      const stat: fileIo.Stat = fileIo.statSync(file.fd);
      if (stat.size <= 0 || stat.size > 2 * 1024 * 1024) {
        throw new Error('书源文件超过 2 MB 或不可读');
      }
      const buffer: ArrayBuffer = new ArrayBuffer(stat.size);
      fileIo.readSync(file.fd, buffer);
      const decoder: util.TextDecoder = util.TextDecoder.create('utf-8', { fatal: false });
      return decoder.decodeWithStream(new Uint8Array(buffer), { stream: false });
    } finally {
      try {
        fileIo.closeSync(file);
      } catch (closeError) {
        // 关闭失败忽略
      }
    }
  }

  /** 下载书源订阅并导入（与粘贴导入共用解析与结果提示）。 */
  private async importFromNet(url: string): Promise<void> {
    if (this.netImporting) {
      return;
    }
    this.netImporting = true;
    this.getUIContext().getPromptAction().showToast({ message: '正在下载书源…', duration: 1000 });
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
        throw new Error('书源内容为空');
      }
      if (text.length > 2 * 1024 * 1024) {
        throw new Error('书源内容超过 2 MB');
      }
      this.importFromText(text);
    } catch (error) {
      this.getUIContext().getPromptAction().showToast({
        message: error instanceof Error && error.message.length > 0
          ? error.message : '网络导入失败，请检查网址',
        duration: 2000,
      });
    } finally {
      client.destroy();
      this.netImporting = false;
    }
  }

  /** 解析并导入书源配置文本（粘贴/文件/网络共用）。 */
  private importFromText(text: string): void {
    let added: number = 0;
    try {
      added = fqLegadoSources().importText(text);
    } catch (error) {
      this.getUIContext().getPromptAction().showToast({
        message: error instanceof Error ? error.message : '导入内容不是有效的书源 JSON',
        duration: 2500,
      });
      return;
    }
    this.getUIContext().getPromptAction().showToast({
      message: added > 0
        ? `已导入 ${added} 个书源`
        : '书源已存在，配置已更新',
      duration: 1800,
    });
  }
}
