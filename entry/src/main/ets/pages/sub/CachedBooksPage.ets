/**
 * 章节缓存页（我的-章节缓存入口，对齐 fqapp cached_books_page）：
 * 统计卡（N 本 · M 章 · 占用/上限 + 清空）+ 书卡列表（LazyForEach）；
 * 点击书卡离线续读（目录/正文命中章节缓存）；书行左滑呼出「导出/删除」
 * （HdsListItem + HdsSwipeActionOptions，对齐 musicfreeoh 插件页，按钮不常驻条目）；
 * 右上角「自动缓存上限」调节（数值 + MB/GB 单位弹窗，仅约束阅读自动缓存）；
 * 阅读时自动缓存 + 详情页「下载」整本缓存是数据来源；空态引导文案。
 */

import { SymbolGlyphModifier } from '@kit.ArkUI';
import { HdsListItem, HdsSwipeActionOptions, SwipeIconConfigurations } from '@kit.UIDesignKit';
import { CommonNav } from '../../view/CommonNav';
import { FqTitleBarMenuOptions } from '../../model/FqNavModels';
import { ROUTE_READER2, ReaderNavParams } from '../../model/FqNavModels';
import { FqCacheEmptyView, FqCacheStatsCard, fqFormatCacheBytes } from '../../view/FqCacheCommon';
import { FqChapterCacheStore, FqCachedBookSummary, FqCachedCatalog } from '../../core/FqChapterCacheStore';
import { FqBackend } from '../../core/FqBackend';
import { fqIsLegadoShelfId } from '../../core/FqLegadoShelf';
import { FqLegadoReaderContext } from '../../core/FqLegadoReader';
import { FqChapter } from '../../model/FqModels';
import { FqAppSettingsStore } from '../../core/FqAppSettingsStore';
import { fqExportCachedBook, fqExportDirName, FqExportedBook } from '../../core/FqCacheExport';
import { fqStoreBus, FqStoreBus } from '../../core/FqStoreBus';
import { DialogManager } from '../../utils/DialogUtils';
import { NavPathUtils } from '../../utils/NavPathUtils';
import { FqColorUtils } from '../../utils/FqColorUtils';
import { FQ_DANGER_TINT } from '../../view/FqPageConst';
import { appState } from '../../entryability/AppState';

/** 顶部内容起始偏移（标题栏下方）。 */
const FQ_CACHE_TOP_INSET: number = 56;
/** 行图标块配色轮换（对齐项目统计页配色）。 */
const FQ_BOOK_TINTS: string[] = ['#FF3B82F6', '#FFEF5038', '#FF10B981', '#FF8B5CF6', '#FF0EA5E9', '#FFF43F5E'];

/** 书行展示模型（缓存摘要 + 轮换配色）。 */
class CachedBookRow {
  public readonly summary: FqCachedBookSummary;
  public readonly tint: string;

  constructor(summary: FqCachedBookSummary, tint: string) {
    this.summary = summary;
    this.tint = tint;
  }
}

/** 懒加载数据源（IDataSource + onDataReloaded 整体通知）。 */
class CachedBookDataSource implements IDataSource {
  private rows: CachedBookRow[] = [];
  private listeners: DataChangeListener[] = [];

  totalCount(): number {
    return this.rows.length;
  }

  getData(index: number): CachedBookRow {
    return this.rows[index];
  }

  registerDataChangeListener(listener: DataChangeListener): void {
    if (this.listeners.indexOf(listener) === -1) {
      this.listeners.push(listener);
    }
  }

  unregisterDataChangeListener(listener: DataChangeListener): void {
    const index: number = this.listeners.indexOf(listener);
    if (index >= 0) {
      this.listeners.splice(index, 1);
    }
  }

  reload(rows: CachedBookRow[]): void {
    this.rows = rows;
    for (const listener of this.listeners) {
      listener.onDataReloaded();
    }
  }
}

@ComponentV2
export struct CachedBooksPage {
  private scroller: Scroller = new Scroller();
  private dataSource: CachedBookDataSource = new CachedBookDataSource();
  /** store 版本总线（阅读自动缓存/整本下载/删除实时刷新列表）。 */
  @Local storeBus: FqStoreBus = fqStoreBus;
  @Local bookCount: number = 0;
  @Local chapterCount: number = 0;
  @Local totalBytes: number = 0;
  /** 自动缓存上限（字节；弹窗确认后即时刷新统计卡）。 */
  @Local limitBytes: number = 0;
  /** 导出进行中（防重复点击）。 */
  @Local exporting: boolean = false;

  @Monitor('storeBus.chapterCacheVersion')
  onCacheDataChange(): void {
    this.refresh();
  }

  aboutToAppear(): void {
    this.refresh();
  }

  /** 重聚合缓存书列表与统计数字。 */
  private refresh(): void {
    const summaries: FqCachedBookSummary[] = FqChapterCacheStore.books();
    const rows: CachedBookRow[] = [];
    let chapters: number = 0;
    let bytes: number = 0;
    for (let i = 0; i < summaries.length; i++) {
      const summary: FqCachedBookSummary = summaries[i];
      rows.push(new CachedBookRow(summary, FQ_BOOK_TINTS[i % FQ_BOOK_TINTS.length]));
      chapters += summary.chapterCount;
      bytes += summary.byteCount;
    }
    this.bookCount = rows.length;
    this.chapterCount = chapters;
    this.totalBytes = bytes;
    this.limitBytes = FqAppSettingsStore.getChapterCacheLimitMb() * 1024 * 1024;
    this.dataSource.reload(rows);
  }

  /** 右上角「自动缓存上限」：数值 + 单位弹窗，确认后落库并立即收敛预算。 */
  private showLimitDialog(): void {
    DialogManager.InputChapterCacheLimit(this.limitBytes, (bytes: number): void => {
      FqAppSettingsStore.setChapterCacheLimitMb(Math.round(bytes / (1024 * 1024)));
      this.limitBytes = FqAppSettingsStore.getChapterCacheLimitMb() * 1024 * 1024;
      FqChapterCacheStore.enforceBudget();
      this.getUIContext().getPromptAction().showToast({ message: '已更新自动缓存上限', duration: 2000 });
    });
  }

  build() {
    CommonNav({
      titleBarOp: FqTitleBarMenuOptions('章节缓存', $r('sys.symbol.gearshape'), 'limit',
        (): void => {
          this.showLimitDialog();
        }),
      scroller: this.scroller,
    }) {
      if (this.bookCount === 0) {
        FqCacheEmptyView({
          icon: $r('sys.symbol.download'),
          tint: '#FF3B82F6',
          title: '暂无缓存章节',
          subtitle: '阅读小说后会自动保存，详情页“下载”会保存整本；下载的章节不会被自动清理。',
        })
      } else {
        List({ space: 10, scroller: this.scroller }) {
          ListItem() {
            FqCacheStatsCard({
              icon: $r('sys.symbol.book'),
              tint: '#FF3B82F6',
              title: `已缓存 ${this.bookCount} 本 · 共 ${this.chapterCount} 章`,
              subtitle: `占用 ${fqFormatCacheBytes(this.totalBytes)} / 上限 ${fqFormatCacheBytes(this.limitBytes)} · 点击可离线续读`,
            }) {
              Text('清空')
                .fontSize(13)
                .fontWeight(FontWeight.Medium)
                .fontColor(FQ_DANGER_TINT)
                .padding({ left: 10, top: 6, bottom: 6 })
                .onClick((): void => {
                  this.confirmClearAll();
                })
            }
          }

          LazyForEach(this.dataSource, (row: CachedBookRow) => {
            HdsListItem({
              customItemBuilder: (): void => {
                this.BookRow(row)
              },
              swipeActionOptions: this.bookSwipeOptions(row)
            })
          }, (row: CachedBookRow) => `${row.summary.bookId}-${row.summary.chapterCount}`, { memoryOptimizationStrategy: LazyForEachMemOptStrategy.ENABLE_AUTO_CACHE_OPTIMIZATION })
        }
        .padding({ left: 16, right: 16 })
        .width('100%')
        .height('100%')
        .scrollBar(BarState.Off)
        .edgeEffect(EdgeEffect.Spring)
        .contentStartOffset(appState.topRect + FQ_CACHE_TOP_INSET)
        .contentEndOffset(appState.bottomRect + 16)
      }
    }
  }

  /** 书行左滑操作：「导出」（accent 底 download 图标）+「删除」（HDS 删除图标）。 */
  private bookSwipeOptions(row: CachedBookRow): HdsSwipeActionOptions {
    const options: HdsSwipeActionOptions = {
      icons: [
        {
          icon: new SymbolGlyphModifier($r('sys.symbol.download'))
            .fontColor([Color.White]).fontSize(20),
          backgroundColor: appState.accentColor,
          onAction: (): void => {
            this.confirmExportBook(row);
          }
        }
      ],
      deleteIconOptions: {
        onAction: (): void => {
          this.confirmRemove(row);
        }
      }
    };
    return options;
  }

  /** 单本缓存书行：图标块 + 书名 + 章数/大小 + 右箭头（导出/删除左滑呼出）。 */
  @Builder
  private BookRow(row: CachedBookRow) {
    Row({ space: 12 }) {
      Stack() {
        SymbolGlyph($r('sys.symbol.book'))
          .fontSize(19)
          .fontColor([row.tint])
      }
      .width(38)
      .height(38)
      .borderRadius(10)
      .backgroundColor(FqColorUtils.withOpacity(row.tint, 0.12))

      Column({ space: 3 }) {
        Text(row.summary.title)
          .fontSize(14.5)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('sys.color.font_primary'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Text(`已缓存 ${row.summary.chapterCount} 章 · ${fqFormatCacheBytes(row.summary.byteCount)}`)
          .fontSize(11.5)
          .fontColor($r('sys.color.font_secondary'))
          .maxLines(1)
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)

      SymbolGlyph($r('sys.symbol.chevron_right'))
        .fontSize(13)
        .fontColor([$r('sys.color.font_tertiary')])
    }
    .padding({ left: 14, right: 14, top: 10, bottom: 10 })
    .borderRadius(16)
    .backgroundColor($r('sys.color.comp_background_list_card'))
    .border({ width: 0.6, color: appState.isDark ? $r('sys.color.comp_divider') : Color.Transparent })
    .width('100%')
    .onClick((): void => {
      this.openBook(row);
    })
  }

  /** 导出确认：提示导出路径后再执行。 */
  private confirmExportBook(row: CachedBookRow): void {
    DialogManager.ShowConfirm('导出这本书',
      `${row.summary.title} 将导出到 Download/FQHouseOH 文件夹里。`, '导出',
      (): void => {
        this.exportBook(row);
      });
  }

  /** 导出单本：按目录顺序合并已缓存章节到 Download/<包名>/书名.txt。 */
  private async exportBook(row: CachedBookRow): Promise<void> {
    if (this.exporting) {
      return;
    }
    this.exporting = true;
    this.getUIContext().getPromptAction().showToast({ message: '正在导出…', duration: 1000 });
    try {
      const result: FqExportedBook = await fqExportCachedBook(getContext(this), row.summary.bookId);
      const name: string = result.path.substring(result.path.lastIndexOf('/') + 1);
      if (result.partial) {
        this.getUIContext().getPromptAction().showToast({
          message: `已导出 ${name}（${result.exportedChapters}/${result.totalChapters} 章，未缓存章节已跳过）`,
          duration: 3000,
        });
      } else {
        this.getUIContext().getPromptAction().showToast({ message: `已导出 ${name}`, duration: 2500 });
      }
    } catch (error) {
      const message: string = error instanceof Error && error.message.length > 0 ? error.message : '导出失败，请重试';
      this.getUIContext().getPromptAction().showToast({ message: message, duration: 2000 });
    } finally {
      this.exporting = false;
    }
  }

  /** 点击离线续读：书旗/七猫缓存书（shuqi: / qimao: 前缀）走只读阅读器
   *  （缓存目录预载 + 加载器，离线回退缓存正文）；
   *  其余走阅读页目录/正文优先命中章节缓存。 */
  private openBook(row: CachedBookRow): void {
    if (row.summary.bookId.startsWith('shuqi:')) {
      this.openShuqiBook(row);
      return;
    }
    if (row.summary.bookId.startsWith('qimao:')) {
      this.openQimaoBook(row);
      return;
    }
    // 书源小说缓存书（legado:{hash}）：只读阅读器 + 缓存目录预载；
    // 有收藏记录时在线拉最新正文（失败回退缓存），无记录则直接读缓存正文离线续读
    if (fqIsLegadoShelfId(row.summary.bookId)) {
      this.openLegadoBook(row);
      return;
    }
    ReaderNavParams.id = row.summary.bookId;
    ReaderNavParams.kind = row.summary.kind.length > 0 ? row.summary.kind : 'book';
    ReaderNavParams.title = row.summary.title;
    ReaderNavParams.cover = row.summary.cover;
    ReaderNavParams.chapterIndex = -1;
    ReaderNavParams.listenAlong = false;
    NavPathUtils.push(ROUTE_READER2);
  }

  /** 书旗缓存书离线续读：缓存目录预载 + 注入正文加载器（在线拉最新并补缓存，离线回退缓存正文续读）。 */
  private openShuqiBook(row: CachedBookRow): void {
    const bookId: string = row.summary.bookId;
    const catalog: FqCachedCatalog | null = FqChapterCacheStore.catalog(bookId);
    if (catalog === null || catalog.chapters.length === 0) {
      this.getUIContext().getPromptAction().showToast({ message: '缓存目录不可用，无法续读', duration: 1500 });
      return;
    }
    const rawBookId: string = bookId.substring('shuqi:'.length);
    ReaderNavParams.id = bookId;
    ReaderNavParams.kind = 'book';
    ReaderNavParams.title = row.summary.title;
    ReaderNavParams.cover = row.summary.cover;
    ReaderNavParams.chapterIndex = -1;
    ReaderNavParams.listenAlong = false;
    ReaderNavParams.readOnly = true;
    ReaderNavParams.presetChapters = catalog.chapters;
    ReaderNavParams.chapterLoader = (chapter: FqChapter): Promise<string> => {
      return FqBackend.get().shuqiChapterText(rawBookId, chapter.itemId, chapter.title);
    };
    NavPathUtils.push(ROUTE_READER2);
  }

  /** 七猫缓存书离线续读：缓存目录预载 + 注入正文加载器（在线拉最新并补缓存，离线回退缓存正文续读）。 */
  private openQimaoBook(row: CachedBookRow): void {
    const bookId: string = row.summary.bookId;
    const catalog: FqCachedCatalog | null = FqChapterCacheStore.catalog(bookId);
    if (catalog === null || catalog.chapters.length === 0) {
      this.getUIContext().getPromptAction().showToast({ message: '缓存目录不可用，无法续读', duration: 1500 });
      return;
    }
    const rawBookId: string = bookId.substring('qimao:'.length);
    ReaderNavParams.id = bookId;
    ReaderNavParams.kind = 'book';
    ReaderNavParams.title = row.summary.title;
    ReaderNavParams.cover = row.summary.cover;
    ReaderNavParams.chapterIndex = -1;
    ReaderNavParams.listenAlong = false;
    ReaderNavParams.readOnly = true;
    ReaderNavParams.presetChapters = catalog.chapters;
    ReaderNavParams.chapterLoader = (chapter: FqChapter): Promise<string> => {
      return FqBackend.get().qimaoChapterText(rawBookId, chapter.itemId, chapter.title);
    };
    NavPathUtils.push(ROUTE_READER2);
  }

  /** 书源缓存书离线续读：缓存目录预载 + 加载器（有书源上下文在线拉最新，
   *  失败/无上下文回退缓存正文；无上下文也完全可离线读已缓存章节）。 */
  private openLegadoBook(row: CachedBookRow): void {
    const bookId: string = row.summary.bookId;
    const catalog: FqCachedCatalog | null = FqChapterCacheStore.catalog(bookId);
    if (catalog === null || catalog.chapters.length === 0) {
      this.getUIContext().getPromptAction().showToast({ message: '缓存目录不可用，无法续读', duration: 1500 });
      return;
    }
    const ctx: FqLegadoReaderContext | null = FqLegadoReaderContext.fromShelfId(bookId);
    ReaderNavParams.id = bookId;
    ReaderNavParams.kind = 'book';
    ReaderNavParams.title = row.summary.title;
    ReaderNavParams.cover = row.summary.cover;
    ReaderNavParams.chapterIndex = -1;
    ReaderNavParams.listenAlong = false;
    ReaderNavParams.readOnly = true;
    ReaderNavParams.presetChapters = catalog.chapters;
    ReaderNavParams.legadoCtx = ctx;
    ReaderNavParams.chapterLoader = (chapter: FqChapter): Promise<string> => {
      if (ctx !== null) {
        return ctx.loadText(chapter);
      }
      return Promise.resolve(FqChapterCacheStore.read(bookId, chapter.itemId));
    };
    NavPathUtils.push(ROUTE_READER2);
  }

  /** 删单本确认（对齐 fqapp 文案）。 */
  private confirmRemove(row: CachedBookRow): void {
    DialogManager.ShowConfirm('删除这本书的缓存', '只清理缓存正文与目录，阅读历史和排版设置会保留。', '删除',
      (): void => {
        FqChapterCacheStore.removeBook(row.summary.bookId);
      });
  }

  /** 清空全部确认（对齐 fqapp 文案）。 */
  private confirmClearAll(): void {
    DialogManager.ShowConfirm('清空全部章节缓存', '只清理缓存正文与目录，阅读历史和排版设置会保留。', '清空',
      (): void => {
        FqChapterCacheStore.clearAll();
      });
  }
}
