/**
 * 使用技巧页（设置-关于-使用技巧入口）：
 * - 双击标题栏回到顶部；
 * - 书架筛选、排序与分组加密；
 * - 书架长按批量操作；
 * - 视频分类选源与播放源、取密方式搭配说明；
 * - 自定义阅读主题的长按再次编辑（深浅双套）。
 * 每个技巧独立分组（小标题 + 卡片）；每段说明文本紧跟对应截图（交错排布，
 * 截图 resources/base/media/tips_*.{png,jpg}，1320x2232 竖屏）。
 */

import { CommonNav } from '../../view/CommonNav';
import { FqTitleBarOptions } from '../../model/FqNavModels';
import { appState } from '../../entryability/AppState';

/** 标题栏下方内容起始偏移。 */
const FQ_TIPS_TOP_INSET: number = 56;

/** 技巧文本块：一段说明 + 紧随其后的对应截图。 */
class FqTipBlock {
  public readonly text: string;
  public readonly images: Resource[];

  constructor(text: string, images: Resource[]) {
    this.text = text;
    this.images = images;
  }
}

/** 技巧分组：小标题 + 文本块列表。 */
class FqTipSection {
  public readonly title: string;
  public readonly blocks: FqTipBlock[];

  constructor(title: string, blocks: FqTipBlock[]) {
    this.title = title;
    this.blocks = blocks;
  }
}

/** 全部技巧分组（ForEach 数据源）。 */
const FQ_TIP_SECTIONS: FqTipSection[] = [
  new FqTipSection('双击标题栏回到顶部', [
    new FqTipBlock('在书架、浏览历史、设置等长列表页面，双击顶部标题栏即可快速回到列表顶部，无需反复上滑。',
      [$r('app.media.tips_double_tap_top')]),
    new FqTipBlock('短剧页的看剧、漫剧、最近、收藏频道里，双击当前已选中的标签（300ms 内连点两次）同样快速回到列表顶部。',
      [$r('app.media.tips_drama_tab_top')]),
  ]),
  new FqTipSection('书架筛选、排序与分组加密', [
    new FqTipBlock('筛选：书架顶部「筛选」支持按类目（小说、短剧、漫剧、漫画、听书）、状态（未看完、已看完）、来源（本地、在线）组合筛选；点击分组标签只看该分组，长按分组标签可重命名或删除。',
      [$r('app.media.tips_shelf_filter')]),
    new FqTipBlock('排序：书架右上角「更多」菜单 →「排序方式」，支持按名称、进度、最近观看、加入时间的正倒序共 8 种排序，选择自动记忆。',
      [$r('app.media.tips_shelf_sort')]),
    new FqTipBlock('加密：新建分组时可勾选「加锁」，加锁后进入分组需验证身份，组内作品将在书架、搜索和浏览历史中隐藏；需要解锁时长按分组标签选「取消加锁」并验证即可。',
      [$r('app.media.tips_shelf_lock'), $r('app.media.tips_shelf_lock2')]),
  ]),
  new FqTipSection('书架长按批量操作', [
    new FqTipBlock('长按书架任一作品进入多选模式，继续点选多个作品后，底部操作栏可批量移出书架或移入分组；按返回键或点「取消」退出多选。',
      [$r('app.media.tips_shelf_batch')]),
  ]),
  new FqTipSection('视频分类选源与播放源、取密方式', [
    new FqTipBlock('分类选源：首页「分类」弹窗中，短剧、漫剧顶部可切换内容源——「果子源」为官方维度分类（主题、设定、背景、时间与男生、女生自由组合），「默认源」为番茄词表搜索；选源只影响分类列表的内容来源，不影响播放。',
      [$r('app.media.tips_video_category')]),
    new FqTipBlock('播放源机制：设置 →「阅读与播放」→「视频播放源」决定短剧、漫剧的播放与缓存链路——「自动切换」智能选源、异常自动回退；「默认源」固定单一链路，更稳定。',
      [$r('app.media.tips_play_source')]),
    new FqTipBlock('取密方式搭配：「取密方式」仅在播放源为「自动切换」时生效——「默认」取密速度快，常规线路失败后自动用实时签名兜底；「特殊」取密在风控收紧时更稳，但首次取流较慢（需要 JIT，未获取到会自动回退默认），下次取流生效。',
      []),
    new FqTipBlock('提示：默认源播放多次重试失败时，可切换为「自动切换」播放源 +「特殊」取密的组合尝试播放。',
      []),
  ]),
  new FqTipSection('自定义阅读主题的再次编辑', [
    new FqTipBlock('长按编辑：阅读设置里创建的自定义主题需要再次调整时，长按主题行中的自定义主题卡片，即可打开「编辑自定义主题」弹窗，重新修改背景、字色、字号等，也可在此删除该主题。',
      [$r('app.media.tips_reader_theme_longpress')]),
    new FqTipBlock('深浅双套：编辑弹窗顶部可在「浅色模式 / 深色模式」间切换，两套样式分别配置、互不影响；两种模式都配置后，主题会跟随应用的深色模式设置自动切换。',
      [$r('app.media.tips_reader_theme_edit')]),
  ]),
];

@ComponentV2
export struct TipsPage {
  private scroller: Scroller = new Scroller();

  build() {
    CommonNav({
      titleBarOp: FqTitleBarOptions('使用技巧', false),
      scroller: this.scroller,
    }) {
      List({ space: 12 }) {
        ForEach(FQ_TIP_SECTIONS, (section: FqTipSection) => {
          ListItem() {
            Column({ space: 12 }) {
              this.SectionHeader(section.title)
              this.SectionCard(section)
            }
          }
        }, (section: FqTipSection) => section.title)
        ListItem() {
          Text('更多技巧持续补充中')
            .fontSize(12)
            .fontColor($r('sys.color.font_tertiary'))
            .textAlign(TextAlign.Center)
            .width('100%')
            .padding({ top: 6, bottom: 10 })
        }
      }
      .padding({ left: 16, right: 16, top: 10, bottom: 40 })
      .width('100%')
      .scrollBar(BarState.Off)
      .edgeEffect(EdgeEffect.Spring)
      .contentStartOffset(appState.topRect + FQ_TIPS_TOP_INSET)
      .contentEndOffset(appState.bottomRect + 24)
    }
  }

  /** 小标题（设置页 SectionHeader 同款：强调色竖条 + 加粗标题）。 */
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

  /** 技巧卡片：每段说明文本后紧跟对应截图（与设置页卡片壳同款）。 */
  @Builder
  private SectionCard(section: FqTipSection) {
    Column({ space: 12 }) {
      ForEach(section.blocks, (block: FqTipBlock) => {
        Column({ space: 8 }) {
          Text(block.text)
            .fontSize(13.5)
            .fontColor($r('sys.color.font_secondary'))
            .lineHeight(22)
            .width('100%')
          ForEach(block.images, (image: Resource) => {
            Image(image)
              .width('100%')
              .borderRadius(12)
              .objectFit(ImageFit.Contain)
              .draggable(false)
          }, (image: Resource) => `${section.title}_${block.text}_${image.id}`)
        }
        .width('100%')
      }, (block: FqTipBlock) => block.text)
    }
    .padding(14)
    .borderRadius(16)
    .backgroundColor($r('sys.color.comp_background_list_card'))
    .border({ width: 0.6, color: appState.isDark ? $r('sys.color.comp_divider') : Color.Transparent })
    .width('100%')
  }
}
