/**
 * 书源换源半模态（书源阅读页专用）：
 * - FqLegadoSwitchState：搜索状态与执行（逐源搜索同名书，结果流式上屏；
 *   关闭弹窗令牌失效——后续源不再请求、在途结果直接丢弃，避免残留请求拖慢翻页）；
 * - FqLegadoSwitchSheet：半模态内容（候选列表 / 搜索中 / 空态），点击候选回调页面换源。
 * 页面只持有 state 实例与 bindSheet 宿主，避免阅读页体积膨胀。
 */

import { FqBackend } from '../../core/FqBackend';
import { appState } from '../../entryability/AppState';
import { fqLegadoShelf, FqLegadoShelfRecord } from '../../core/FqLegadoShelf';
import { FqLegadoSourceEntry, fqLegadoSources } from '../../core/FqLegadoSources';
import { FqLegadoSearchBook, FqLegadoSwitchBook } from '../../model/FqLegadoModels';
import { FqLegadoPrefs } from '../../core/FqLegadoPrefs';
import { CommonLoading } from '../CommonCom';
import { CommonSheet } from './CommonSheet';

/** 换源搜索状态与执行（页面持有实例；弹窗组件只读渲染）。 */
@ObservedV2
export class FqLegadoSwitchState {
  @Trace searching: boolean = false;
  @Trace candidates: FqLegadoSwitchBook[] = [];
  @Trace progress: number = 0;
  @Trace total: number = 0;
  /** 搜索代数：关闭/重新打开时 ++，在途请求与后续源循环据此作废。 */
  private token: number = 0;
  private currentBookId: string = '';
  private titleFallback: string = '';
  private onPick: ((candidate: FqLegadoSwitchBook) => void) | null = null;
  /** 非书架书（如详情页直入）的来源提示：排除当前源用。 */
  private sourceUrlHint: string = '';
  /** 非书架书的作者提示（候选过滤用）。 */
  private authorHint: string = '';
  /** 并发工作协程共享游标（每次开始搜索重置）。 */
  private searchCursor: number = 0;

  /** 开始搜索（每次打开重置列表并作废旧搜索）；非书架书可带来源/作者提示。 */
  start(bookId: string, bookTitle: string, onPick: (candidate: FqLegadoSwitchBook) => void,
    currentSourceUrl: string = '', authorHint: string = ''): void {
    this.currentBookId = bookId;
    this.titleFallback = bookTitle;
    this.onPick = onPick;
    this.sourceUrlHint = currentSourceUrl;
    this.authorHint = authorHint;
    this.candidates = [];
    this.progress = 0;
    this.total = 0;
    this.searching = true;
    const token: number = ++this.token;
    this.runSearch(token);
  }

  /** 停止搜索（弹窗关闭/换源提交）：后续源不再请求，在途结果直接丢弃。 */
  stop(): void {
    this.token++;
    this.searching = false;
    this.candidates = [];
    this.progress = 0;
    this.total = 0;
    this.onPick = null;
  }

  /** 点选候选（回调页面执行实际换源）。 */
  pick(candidate: FqLegadoSwitchBook): void {
    const handler: ((candidate: FqLegadoSwitchBook) => void) | null = this.onPick;
    if (handler === null) {
      return;
    }
    handler(candidate);
  }

  /** 副标题：搜索进度 / 结果数。 */
  subtitle(): string {
    if (this.searching) {
      return `正在搜索其他书源（${this.progress}/${this.total}）`;
    }
    return this.candidates.length > 0 ? `共 ${this.candidates.length} 个可用书源` : '';
  }

  /** 并发窗口搜索（并发数读书源管理页设置，默认 16）：单源完成立即补位，
   *  每次请求前后校验令牌，弹窗关闭即中止。 */
  private async runSearch(token: number): Promise<void> {
    const record: FqLegadoShelfRecord | null = fqLegadoShelf().byId(this.currentBookId);
    const keyword: string = record !== null && record.name.trim().length > 0
      ? record.name.trim() : this.titleFallback.trim();
    const author: string = record !== null && record.author.trim().length > 0
      ? record.author.trim() : this.authorHint.trim();
    const currentSourceUrl: string = record !== null && record.sourceUrl.length > 0
      ? record.sourceUrl : this.sourceUrlHint;
    const entries: FqLegadoSourceEntry[] = [];
    for (const entry of fqLegadoSources().all()) {
      if (entry.enabled && entry.sourceUrl !== currentSourceUrl) {
        entries.push(entry);
      }
    }
    this.total = entries.length;
    if (keyword.length === 0 || entries.length === 0) {
      this.searching = false;
      return;
    }
    const context: Context | null = appState.abilityContext;
    if (context !== null) {
      try {
        await FqBackend.get().start(context);
      } catch (error) {
        this.searching = false;
        return;
      }
    }
    let concurrency: number = 16;
    if (context !== null) {
      concurrency = Math.max(1, FqLegadoPrefs.concurrency(context));
    }
    this.searchCursor = 0;
    const workerCount: number = Math.min(concurrency, entries.length);
    const workers: Promise<void>[] = [];
    for (let i: number = 0; i < workerCount; i++) {
      workers.push(this.searchWorker(token, entries, keyword, author));
    }
    await Promise.all(workers);
    if (token === this.token) {
      this.searching = false;
    }
  }

  /** 搜索工作协程：从共享游标取下一个源，直到取完或弹窗关闭。 */
  private async searchWorker(token: number, entries: FqLegadoSourceEntry[],
    keyword: string, author: string): Promise<void> {
    while (true) {
      if (token !== this.token) {
        return;
      }
      const index: number = this.searchCursor;
      this.searchCursor += 1;
      if (index >= entries.length) {
        return;
      }
      const entry: FqLegadoSourceEntry = entries[index];
      try {
        const books: FqLegadoSearchBook[] =
          await FqBackend.get().legadoSearchHttp(entry.sourceJson, keyword, 1);
        if (token !== this.token) {
          return;
        }
        const matched: FqLegadoSwitchBook[] = this.matchBooks(entry, books, keyword, author);
        if (matched.length > 0) {
          this.candidates = this.candidates.concat(matched);
        }
      } catch (error) {
        // 单源搜索失败忽略，继续下一个源
      }
      if (token !== this.token) {
        return;
      }
      this.progress += 1;
    }
  }

  /** 候选过滤：书名（去空白小写）全等；作者双方均非空时需一致；每源只取首条。 */
  private matchBooks(entry: FqLegadoSourceEntry, books: FqLegadoSearchBook[],
    keyword: string, author: string): FqLegadoSwitchBook[] {
    const target: string = keyword.replace(/\s+/g, '').toLowerCase();
    for (const book of books) {
      const name: string = book.name.replace(/\s+/g, '').toLowerCase();
      if (name !== target) {
        continue;
      }
      const bookAuthor: string = book.author.trim();
      if (author.length > 0 && bookAuthor.length > 0 && bookAuthor !== author) {
        continue;
      }
      return [new FqLegadoSwitchBook(entry.sourceUrl, entry.name, book.name,
        bookAuthor, book.lastChapter, book.bookUrl, book.rawJson)];
    }
    return [];
  }
}

/** 换源半模态内容（挂在页面的 bindSheet 宿主上；数据来自 FqLegadoSwitchState）。 */
@ComponentV2
export struct FqLegadoSwitchSheet {
  @Param state: FqLegadoSwitchState = new FqLegadoSwitchState();
  /** 文本色（随阅读主题前景色）。 */
  @Param fontColor: ResourceColor = Color.Black;

  build() {
    CommonSheet({
      sheetTitle: '换源',
      sheetSubtitle: this.state.subtitle(),
    }) {
      Column() {
        if (this.state.candidates.length > 0) {
          List() {
            ForEach(this.state.candidates, (candidate: FqLegadoSwitchBook) => {
              ListItem() {
                this.CandidateRow(candidate)
              }
            }, (candidate: FqLegadoSwitchBook): string => candidate.sourceUrl)
            if (this.state.searching) {
              ListItem() {
                Row({ space: 8 }) {
                  LoadingProgress()
                    .width(16)
                    .height(16)
                    .color(appState.accentColor)
                  Text(this.state.subtitle())
                    .fontSize(12)
                    .fontColor(this.fontColor)
                    .opacity(0.55)
                }
                .width('100%')
                .justifyContent(FlexAlign.Center)
                .padding({ top: 10, bottom: 10 })
              }
            }
          }
          .width('100%')
          .layoutWeight(1)
          .scrollBar(BarState.Off)
          .contentEndOffset(appState.bottomRect)
          .divider({
            strokeWidth: 0.5,
            color: $r('sys.color.comp_divider'),
            startMargin: 20,
            endMargin: 20,
          })
        } else if (this.state.searching) {
          Column({ space: 12 }) {
            CommonLoading({ sizeValue: 32, loadColor: appState.accentColor })
            Text(this.state.subtitle())
              .fontSize(13)
              .fontColor(this.fontColor)
              .opacity(0.6)
          }
          .width('100%')
          .layoutWeight(1)
          .justifyContent(FlexAlign.Center)
        } else {
          Column() {
            Text('未在其他书源找到同名书籍')
              .fontSize(14)
              .fontColor(this.fontColor)
              .opacity(0.55)
          }
          .width('100%')
          .layoutWeight(1)
          .justifyContent(FlexAlign.Center)
        }
      }
      .width('100%')
      .height('100%')
    }
  }

  /** 候选行：书名 + 作者/最新章节，行尾来源书源标签。 */
  @Builder
  private CandidateRow(candidate: FqLegadoSwitchBook) {
    Row({ space: 12 }) {
      Column({ space: 4 }) {
        Text(candidate.name)
          .fontSize(15)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.fontColor)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Text(this.subLine(candidate))
          .fontSize(12)
          .fontColor(this.fontColor)
          .opacity(0.55)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)
      Text(candidate.sourceName)
        .fontSize(11)
        .fontColor(appState.accentColor)
        .padding({ left: 8, right: 8, top: 3, bottom: 3 })
        .borderRadius(10)
        .backgroundColor($r('sys.color.comp_background_tertiary'))
        .maxLines(1)
        .constraintSize({ maxWidth: 120 })
        .textOverflow({ overflow: TextOverflow.Ellipsis })
    }
    .width('100%')
    .padding({ left: 20, right: 20, top: 12, bottom: 12 })
    .onClick((): void => {
      this.state.pick(candidate);
    })
  }

  /** 候选副行：作者 + 最新章节。 */
  private subLine(candidate: FqLegadoSwitchBook): string {
    const parts: string[] = [];
    if (candidate.author.length > 0) {
      parts.push(candidate.author);
    }
    if (candidate.lastChapter.length > 0) {
      parts.push(`最新：${candidate.lastChapter}`);
    }
    return parts.join(' · ');
  }
}
