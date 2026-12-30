/**
 * FqHoloShelf —— 悬浮立体书架展示组件（独立文件，不与其他动效组件混用）。
 *
 * 视觉：
 * - 横向书架：一排略带倾斜的封面书立在带灯带与高光的隔板上；
 * - 选中书自动浮起、摆正并放大，隔板上有主题色光晕亮起（弹簧回弹）；
 * - 封面左侧模拟书脊高光，右上角可挂角标；隔板下方显示当前选中书的标题 / 副信息。
 *
 * 性能：只动画 translate / scale / rotate / opacity（GPU 合成属性），
 * 无 blur / backdropFilter / 定时器；封面加载 autoResize，不拦截拖拽。
 *
 * 用法示例：
 *   FqHoloBookshelf({
 *     items: books,                       // FqShelfFxItem[]
 *     onBookTap: (item: FqShelfFxItem, index: number): void => { ... },
 *   })
 */

import { curves } from '@kit.ArkUI';
import { appState } from '../entryability/AppState';
import { FqColorUtils } from '../utils/FqColorUtils';

/** 书架条目模型（宽高/圆角由组件统一控制，宿主只传数据）。 */
export class FqShelfFxItem {
  /** 唯一标识（ForEach key）。 */
  id: string = '';
  /** 标题。 */
  title: string = '';
  /** 副信息（作者 / 集数 / 进度等，可空）。 */
  subtitle: string = '';
  /** 封面 URL（空则渲染渐变占位封面 + 标题首字）。 */
  cover: string = '';
  /** 右上角角标（如「新」「9.6」，空则不显示）。 */
  badge: string = '';
  /** 条目强调色（undefined 跟随全局主题色）。 */
  accentColor: ResourceColor | undefined = undefined;
}

/** 立体书架懒加载数据源（条目过多时不一次性建全部节点，避免掉帧）。 */
class FqShelfFxDataSource implements IDataSource {
  private items: FqShelfFxItem[] = [];
  private listeners: DataChangeListener[] = [];

  totalCount(): number {
    return this.items.length;
  }

  getData(index: number): FqShelfFxItem {
    return this.items[index];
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

  reload(items: FqShelfFxItem[]): void {
    this.items = items;
    for (const listener of this.listeners) {
      listener.onDataReloaded();
    }
  }
}

@ComponentV2
export struct FqHoloBookshelf {
  /** 书架条目（建议 4-12 个，横向滚动）。 */
  @Param items: FqShelfFxItem[] = [];
  /** 初始选中下标（仅首次生效，后续由点击驱动）。 */
  @Param initialIndex: number = 0;
  /** 点击已选中书籍回调（首次点击仅选中，再点打开；批量模式下每次点击都触发）。 */
  @Event onBookTap: (item: FqShelfFxItem, index: number) => void =
    (_item: FqShelfFxItem, _index: number): void => {
    };
  /** 长按书籍回调（宿主用于进入批量多选）。 */
  @Event onBookLongPress: (item: FqShelfFxItem, index: number) => void =
    (_item: FqShelfFxItem, _index: number): void => {
    };
  /** 是否处于批量多选模式（封面左上角显示勾选圈，点击直接触发回调）。 */
  @Param batchMode: boolean = false;
  /** 批量多选中已勾选的条目 id 列表。 */
  @Param selectedIds: string[] = [];
  /** 当前选中下标。 */
  @Local selectedIndex: number = 0;
  private dataSource: FqShelfFxDataSource = new FqShelfFxDataSource();

  aboutToAppear(): void {
    this.selectedIndex = this.clampIndex(this.initialIndex);
    this.dataSource.reload(this.items);
  }

  @Monitor('items')
  onItemsChange(): void {
    this.selectedIndex = this.clampIndex(this.selectedIndex);
    this.dataSource.reload(this.items);
  }

  build() {
    Column() {
      if (this.items.length > 0) {
        List({ space: 12 }) {
          LazyForEach(this.dataSource, (item: FqShelfFxItem, index: number) => {
            ListItem() {
              this.bookItem(item, index)
            }
          }, (item: FqShelfFxItem): string => item.id)
        }
        .listDirection(Axis.Horizontal)
        .scrollBar(BarState.Off)
        .edgeEffect(EdgeEffect.Spring)
        .cachedCount(4)
        .width('100%')
        .height(148)
        .padding({ left: 12, right: 12 })

        this.shelfBoard()

        this.selectionInfo()
      } else {
        Row() {
          Text('书架空空如也')
            .fontSize(13)
            .fontColor($r('sys.color.font_tertiary'))
        }
        .width('100%')
        .height(160)
        .justifyContent(FlexAlign.Center)
      }
    }
    .width('100%')
  }

  /** 单本书：底部光晕 + 封面（选中浮起摆正，未选中微倾）。 */
  @Builder
  private bookItem(item: FqShelfFxItem, index: number) {
    Stack({ alignContent: Alignment.Bottom }) {
      // 选中光晕（贴在隔板面上的主题色光斑）
      Column()
        .width(104)
        .height(26)
        .borderRadius(13)
        .radialGradient({
          center: [52, 13],
          radius: 52,
          colors: [
            [FqColorUtils.withOpacity(this.accentOf(item), 0.55), 0],
            [FqColorUtils.withOpacity(this.accentOf(item), 0), 1],
          ],
        })
        .opacity(index === this.selectedIndex ? 1 : 0)

      // 封面本体
      Stack({ alignContent: Alignment.TopStart }) {
        if (item.cover.length > 0) {
          Image(item.cover)
            .width('100%')
            .height('100%')
            .objectFit(ImageFit.Cover)
            .borderRadius(8)
            .autoResize(true)
            .interpolation(ImageInterpolation.High)
            .draggable(false)
            .backgroundColor($r('sys.color.comp_background_secondary'))
        } else {
          Column() {
            Text(this.initialOf(item.title))
              .fontSize(30)
              .fontWeight(800)
              .fontColor(Color.White)
          }
          .width('100%')
          .height('100%')
          .justifyContent(FlexAlign.Center)
          .borderRadius(8)
          .linearGradient({
            angle: 135,
            colors: [
              [FqColorUtils.withOpacity(this.accentOf(item), 0.95), 0],
              [FqColorUtils.withOpacity(FqColorUtils.tint(this.accentOf(item), 0.25), 0.9), 1],
            ],
          })
        }

        // 书脊高光条（封面左侧）
        Column()
          .width(10)
          .height('100%')
          .linearGradient({
            angle: 90,
            colors: [
              ['#4DFFFFFF', 0],
              ['#14FFFFFF', 1],
            ],
          })
          .borderRadius({ topLeft: 8, bottomLeft: 8 })

        // 封面底部微压暗，提升立体感
        Column()
          .width('100%')
          .height(26)
          .linearGradient({
            angle: 180,
            colors: [
              ['#00000000', 0],
              ['#66000000', 1],
            ],
          })
          .borderRadius({ bottomLeft: 8, bottomRight: 8 })
          .position({ x: 0, y: '100%' })
          .markAnchor({ x: 0, y: '100%' })

        // 批量多选：选中封面压暗 + 左上角勾选圈（与其他书架视图一致）
        if (this.batchMode && this.isItemSelected(item.id)) {
          Column()
            .width('100%')
            .height('100%')
            .backgroundColor('#59000000')
        }
        if (this.batchMode) {
          SymbolGlyph(this.isItemSelected(item.id) ? $r('sys.symbol.checkmark_circle_fill') : $r('sys.symbol.circle'))
            .fontSize(20)
            .fontColor([this.isItemSelected(item.id) ? appState.accentColor : Color.White])
            .position({ x: 4, y: 4 })
            .shadow({ radius: 4, color: '#66000000', offsetY: 1 })
        }

        // 右上角角标（整宽行右对齐，避免长文案超出封面被裁剪）
        if (!this.batchMode && item.badge.length > 0) {
          Row() {
            Text(item.badge)
              .fontSize(9)
              .fontWeight(700)
              .fontColor(Color.White)
              .maxLines(1)
              .padding({ left: 5, right: 5, top: 2, bottom: 2 })
              .borderRadius(4)
              .backgroundColor(FqColorUtils.withOpacity(this.accentOf(item), 0.88))
          }
          .width('100%')
          .justifyContent(FlexAlign.End)
          .padding({ top: 6, right: 6 })
          .hitTestBehavior(HitTestMode.None)
        }
      }
      .width(92)
      .height(126)
      .borderRadius(8)
      .clip(true)
      .shadow({
        radius: index === this.selectedIndex ? 14 : 6,
        color: index === this.selectedIndex
          ? FqColorUtils.withOpacity(this.accentOf(item), 0.32)
          : '#26000000',
        offsetY: index === this.selectedIndex ? 8 : 4,
      })
      .rotate({ angle: index === this.selectedIndex ? 0 : (index % 2 === 0 ? 2.4 : -2.4) })
      .scale({
        x: index === this.selectedIndex ? 1.06 : 0.95,
        y: index === this.selectedIndex ? 1.06 : 0.95,
      })
      .translate({ x: 0, y: index === this.selectedIndex ? -14 : 0 })
    }
    .width(108)
    .height(148)
    .onClick((): void => {
      this.selectItem(item, index);
    })
    .gesture(LongPressGesture()
      .onAction((): void => {
        this.onBookLongPress(item, index);
      }))
  }

  /** 隔板：顶部高光 + 主题色灯带 + 立体台面渐变。 */
  @Builder
  private shelfBoard() {
    Column() {
      // 顶部高光
      Row()
        .width('100%')
        .height(1.5)
        .linearGradient({
          angle: 90,
          colors: [
            ['#00FFFFFF', 0],
            [this.boardHighlight(), 0.5],
            ['#00FFFFFF', 1],
          ],
        })
      // 主题色灯带
      Row()
        .width('100%')
        .height(1.5)
        .linearGradient({
          angle: 90,
          colors: [
            [FqColorUtils.withOpacity(appState.accentColor, 0), 0],
            [FqColorUtils.withOpacity(appState.accentColor, 0.5), 0.5],
            [FqColorUtils.withOpacity(appState.accentColor, 0), 1],
          ],
        })
      // 台面
      Row()
        .width('100%')
        .height(12)
        .borderRadius(6)
        .linearGradient({
          angle: 180,
          colors: [
            [this.boardSurfaceTop(), 0],
            [this.boardSurfaceBottom(), 1],
          ],
        })
    }
    .width('100%')
    .padding({ left: 12, right: 12 })
  }

  /** 选中书信息条：标题 + 副信息 + 数量计数。 */
  @Builder
  private selectionInfo() {
    Row({ space: 8 }) {
      Column({ space: 2 }) {
        Text(this.currentTitle())
          .fontSize(14)
          .fontWeight(600)
          .fontColor($r('sys.color.font_primary'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        if (this.currentSubtitle().length > 0) {
          Text(this.currentSubtitle())
            .fontSize(11)
            .fontColor($r('sys.color.font_secondary'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)

      Text(`${this.selectedIndex + 1} / ${this.items.length}`)
        .fontSize(11)
        .fontColor($r('sys.color.font_tertiary'))
    }
    .width('100%')
    .alignItems(VerticalAlign.Center)
    .padding({ left: 20, right: 20, top: 10 })
  }

  private isItemSelected(id: string): boolean {
    return this.selectedIds.indexOf(id) !== -1;
  }

  private selectItem(item: FqShelfFxItem, index: number): void {
    // 批量多选模式：点击直接交给宿主切换勾选
    if (this.batchMode) {
      this.onBookTap(item, index);
      return;
    }
    if (this.selectedIndex !== index) {
      this.getUIContext().animateTo({
        duration: 420,
        curve: curves.springCurve(12, 1, 240, 28),
      }, (): void => {
        this.selectedIndex = index;
      });
      return;
    }
    // 已选中的书再次点击才触发打开回调（首次点击仅选中/浮起）
    this.onBookTap(item, index);
  }

  private clampIndex(value: number): number {
    if (this.items.length === 0) {
      return 0;
    }
    const index: number = Math.trunc(value);
    if (index < 0) {
      return 0;
    }
    if (index >= this.items.length) {
      return this.items.length - 1;
    }
    return index;
  }

  private currentItem(): FqShelfFxItem | null {
    if (this.items.length === 0) {
      return null;
    }
    const item: FqShelfFxItem | undefined = this.items[this.clampIndex(this.selectedIndex)];
    return item !== undefined ? item : null;
  }

  private currentTitle(): string {
    const item: FqShelfFxItem | null = this.currentItem();
    return item !== null ? item.title : '';
  }

  private currentSubtitle(): string {
    const item: FqShelfFxItem | null = this.currentItem();
    return item !== null ? item.subtitle : '';
  }

  private accentOf(item: FqShelfFxItem): ResourceColor {
    return item.accentColor ?? appState.accentColor;
  }

  private initialOf(title: string): string {
    return title.length > 0 ? title.substring(0, 1) : '书';
  }

  private boardHighlight(): string {
    return appState.isDark ? '#33FFFFFF' : '#33000000';
  }

  private boardSurfaceTop(): string {
    return appState.isDark ? '#3C3C40' : '#FFFFFF';
  }

  private boardSurfaceBottom(): string {
    return appState.isDark ? '#1C1C1F' : '#E6E6EB';
  }
}
