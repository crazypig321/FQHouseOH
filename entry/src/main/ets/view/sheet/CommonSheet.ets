/**
 * 通用半模态 Sheet（配合 bindSheet 使用）：
 * - FqSheetOptions：统一生成 bindSheet 参数（拖拽条 + 关闭回调 + 高度）。
 * - CommonSheet：Sheet 内容壳，内部引用 CommonNav 组件承载标题栏
 *   （主标题 + 可选右侧搜索/定位/排序/关闭按钮；搜索展开时 bottomBuilder 挂
 *   CommonSearch 搜索框，样式对齐主页搜索行）。
 */

import {
  BlurStrategy,
  HdsNavDestination,
  HdsNavDestinationTitleMode,
  HdsNavigationMenuItemOptions, TitleBarContentOptions } from '@kit.UIDesignKit';
import { appState } from '../../entryability/AppState';
import { themeUtils } from '../../utils/ThemeUtils';
import { FQ_COMMENT_SORT_HOT, FQ_COMMENT_SORT_LATEST } from '../../core/FqBackend';
import { CommonSearch } from '../CommonCom';
import { CommonNav } from '../CommonNav';
import { SymbolGlyphModifier, uiMaterial } from '@kit.ArkUI';

/** 通用 bindSheet 参数：拖拽条 + 关闭回调 + 可选高度（默认 600）；前景光感模糊可选关闭；
 *  interceptDismiss 返回 true 时消费本次关闭动作（返回手势/下拉），sheet 保持打开。 */
export function FqSheetOptions(onClose: () => void, height?: SheetSize | Length,
  foregroundBlur: boolean = true, interceptDismiss?: () => boolean): SheetOptions {
  const options: SheetOptions = {
    height: height === undefined ? 600 : height,
    dragBar: true,
    showClose: false,
    preferType: SheetType.CENTER,
    backgroundColor: Color.Transparent,
    systemMaterial: new uiMaterial.ImmersiveMaterial({
      style: uiMaterial.ImmersiveStyle.ULTRA_THICK,
    }),
    shouldDismiss: (sheetDismiss: SheetDismiss): void => {
      if (interceptDismiss !== undefined && interceptDismiss()) {
        return;
      }
      sheetDismiss.dismiss();
      onClose();
    },
    onWillSpringBackWhenDismiss: ()=>{},
    onWillAppear: () => {
      if (foregroundBlur) {
        appState.pushForegroundBlur()
      }
    },
    onWillDisappear: (): void => {
      onClose();
      if (foregroundBlur) {
        appState.popForegroundBlur()
      }
    },
  };
  return options;
}

@ComponentV2
export struct CommonSheet {
  @Param sheetTitle: ResourceStr = '';
  /** 标题栏副标题（可选；如目录 sheet 的「双击标题栏滚回顶部」操作提示）。 */
  @Param sheetSubtitle: string = '';
  /** 标题栏右侧是否显示搜索按钮。 */
  @Param showSearch: boolean = false;
  /** 搜索框是否展开（bottomBuilder）。 */
  @Param searchActive: boolean = false;
  @Param searchValue: string = '';
  @Param searchPlaceholder: ResourceStr = '搜索';
  /** CommonSearch 焦点定位 id（使用方传入且保持稳定）。 */
  @Param focusId: string = 'common_sheet_search';
  /** 标题栏右侧是否显示定位按钮（目录滚动到当前章节）。 */
  @Param showLocate: boolean = false;
  /** 标题栏右侧是否显示排序按钮（正/倒序切换）。 */
  @Param showSort: boolean = false;
  /** 当前是否正序（控制排序按钮箭头方向）。 */
  @Param sortAscending: boolean = true;
  /** 标题栏右侧是否显示关闭按钮。 */
  @Param showClose: boolean = false;
  /** 标题栏右侧是否显示管理按钮（关闭钮之前）。 */
  @Param showManage: boolean = false;
  /** 管理按钮图标（默认下载圈箭头，听书声音设置等场景可换波形图标）。 */
  @Param manageIcon: Resource = $r('sys.symbol.circle_and_arrow_down');
  /** 标题栏左侧是否显示 HDS 返回按钮（二级页返回上一级）。 */
  @Param showBack: boolean = false;
  /** 标题栏右侧是否显示「恢复默认」按钮（关闭钮之前）。 */
  @Param showReset: boolean = false;
  /** 标题栏右侧是否显示新建按钮（分组 sheet 新建分组，管理钮之前）。 */
  @Param showAdd: boolean = false;
  /** 标题栏右侧是否显示排序编辑按钮（分组管理进入/退出排序模式）。 */
  @Param showOrder: boolean = false;
  /** 排序模式激活（排序按钮主题色高亮）。 */
  @Param orderActive: boolean = false;
  /** 标题栏右侧是否显示编辑按钮（阅读排行进入/退出编辑模式，管理钮之前）。 */
  @Param showEdit: boolean = false;
  /** 编辑模式激活（编辑按钮主题色高亮）。 */
  @Param editActive: boolean = false;
  /** 标题栏右侧是否显示全选按钮（编辑模式，编辑钮之后）。 */
  @Param showSelectAll: boolean = false;
  /** 全选状态（全选按钮主题色高亮，未全选显示空圈）。 */
  @Param selectAllActive: boolean = false;
  /** 标题栏右侧是否显示移出分组按钮（关闭钮之前）。 */
  @Param showRemove: boolean = false;
  /** 标题栏右侧是否显示评论排序图标组（火焰=热门 / 时钟=最新，评论弹层用；选中项主题色高亮）。 */
  @Param showCommentSort: boolean = false;
  /** 评论排序当前值（1 热门 / 3 最新）。 */
  @Param commentSort: number = FQ_COMMENT_SORT_HOT;
  /** 隐藏 HDS 标题栏（内容区自绘头部：返回/关闭等 HDS 标题栏放不下的控件）。 */
  @Param hideTitleBar: boolean = false;
  @Event searchToggle: () => void = (): void => {};
  @Event searchChange: (value: string) => void = (_value: string): void => {};
  @Event searchSubmit: (value: string) => void = (_value: string): void => {};
  @Event locateClick: () => void = (): void => {};
  @Event sortClick: () => void = (): void => {};
  @Event closeClick: () => void = (): void => {};
  @Event manageClick: () => void = (): void => {};
  @Event backClick: () => void = (): void => {};
  @Event resetClick: () => void = (): void => {};
  @Event addClick: () => void = (): void => {};
  @Event orderClick: () => void = (): void => {};
  @Event editClick: () => void = (): void => {};
  @Event selectAllClick: () => void = (): void => {};
  @Event removeClick: () => void = (): void => {};
  @Event commentSortChange: (sort: number) => void = (_sort: number): void => {};
  /** 双击标题栏回顶（长列表 sheet 传入回调启用；300ms 内两次单击视为双击）。 */
  @Param doubleTapToTop: boolean = false;
  @Event titleDoubleTap: () => void = (): void => {};
  @BuilderParam content: () => void;

  /** 上一次标题栏单击时间（300ms 内两次单击视为双击）。 */
  private lastTitleTapTime: number = 0;
  /** Sheet 宽度（vp，用于排除右侧菜单按钮区域）。 */
  private sheetWidthVp: number = 0;

  build() {
    HdsNavDestination() {
      Column() {
        this.content()
      }
      .width('100%')
      .height('100%')
      .padding({ top: this.hideTitleBar ? 8 : 66 })
    }
    .titleBar({
      content: this.titleBarContent(),
      style: {
        originalStyle: {
          contentStyle: {
            // 深浅模式切换时由 themeUtils 触发重渲染（HDS 不会自动刷新系统色）
            titleStyle: { mainTitleColor: themeUtils.textColor, subTitleColor: themeUtils.terTextColor },
            backIconStyle: { iconColor: themeUtils.textColor },
            menuStyle: {
              iconColor: themeUtils.textColor
            },
            subIconStyle: {
              iconColor: themeUtils.textColor
            }
          },
        },
        scrollEffectOpts: {
          enableScrollEffect: false,
        },
        blurStrategy: BlurStrategy.ADAPTIVE,
        systemMaterialEffect: {
          materialType: appState.materialType,
          materialLevel: appState.materialLevel
        },
      },
      avoidLayoutSafeArea: false,
    })
    .hideTitleBar(this.hideTitleBar, true)
    .hideBackButton(!this.showBack)
    // 兜底：backIcon.action 未触发时（HDS 标题栏挂载后动态换装的按钮 action 不绑定），
    // 默认返回钮/系统返回走此回调；showBack 时消费返回事件并回调 backClick
    .onBackPressed((): boolean => {
      if (this.showBack) {
        this.backClick();
        return true;
      }
      return false;
    })
    .titleMode(HdsNavDestinationTitleMode.MODAL)
    .onTouch((event: TouchEvent): void => {
      this.handleTouch(event);
    })
    .onAreaChange((_old: Area, newArea: Area): void => {
      if (typeof newArea.width === 'number') {
        this.sheetWidthVp = newArea.width;
      }
    })
    // 内容层透明：sheet 材质（blurStyle/systemMaterial）即唯一可见层，
    // 否则 HdsNavDestination 默认不透明底色盖住材质层，视觉成「两层」
    .backgroundColor(Color.Transparent)
  }

  /** 标题栏区域触摸：双击回顶（对齐 CommonNav；sheet 标题栏带为组件顶部 66vp，
   *  用组件相对坐标，避开左侧返回键与右侧菜单按钮）。 */
  private handleTouch(event: TouchEvent): void {
    if (!this.doubleTapToTop) {
      return;
    }
    if (event.type !== TouchType.Down) {
      return;
    }
    const t: TouchObject = event.touches[0];
    if (t.y < 0 || t.y > 66) {
      return;
    }
    if (this.showBack && t.x < 72) {
      return;
    }
    if (this.sheetWidthVp > 0 && t.x > this.sheetWidthVp - 130) {
      return;
    }
    const now: number = Date.now();
    if (this.lastTitleTapTime > 0 && now - this.lastTitleTapTime <= 300) {
      this.lastTitleTapTime = 0;
      this.titleDoubleTap();
    } else {
      this.lastTitleTapTime = now;
    }
  }

  private titleBarContent(): TitleBarContentOptions {
    const content: TitleBarContentOptions = {
      title: {
        mainTitle: this.sheetTitle,
        subTitle: this.sheetSubtitle.length > 0 ? this.sheetSubtitle : undefined,
      },
    };
    if (this.showBack) {
      content.backIcon = {
        action: (): void => {
          this.backClick();
        },
      };
    }
    const menus: HdsNavigationMenuItemOptions[] = [];
    if (this.showSearch) {
      menus.push({
        content: {
          icon: $r('sys.symbol.magnifyingglass'),
          label: 'search',
          action: (): void => {
            this.searchToggle();
          },
        },
      });
    }
    if (this.showLocate) {
      menus.push({
        content: {
          icon: $r('sys.symbol.scope'),
          label: 'locate',
          action: (): void => {
            this.locateClick();
          },
        },
      });
    }
    if (this.showSort) {
      menus.push({
        content: {
          // 正序 text_and_arrow_down / 倒序 text_and_arrow_up（目录排序）
          icon: this.sortAscending ? $r('sys.symbol.text_and_arrow_down') : $r('sys.symbol.text_and_arrow_up'),
          label: 'sort',
          action: (): void => {
            this.sortClick();
          },
        },
      });
    }
    if (this.showAdd) {
      menus.push({
        content: {
          icon: $r('sys.symbol.plus'),
          label: 'add',
          action: (): void => {
            this.addClick();
          },
        },
      });
    }
    if (this.showOrder) {
      menus.push({
        content: {
          // 排序模式激活时主题色高亮（fontSize 显式 24 与 HDS 菜单图标一致，避免首帧 16fp 偏小）
          icon: this.orderActive
            ? new SymbolGlyphModifier($r('sys.symbol.arrow_left_arrow_right'))
              .fontColor([appState.accentColor]).fontSize(24)
            : $r('sys.symbol.arrow_left_arrow_right'),
          label: 'order',
          action: (): void => {
            this.orderClick();
          },
        },
      });
    }
    if (this.showSelectAll) {
      menus.push({
        content: {
          // 全选状态主题色高亮（fontSize 显式 24 与 HDS 菜单图标一致，避免首帧 16fp 偏小）
          icon: this.selectAllActive
            ? new SymbolGlyphModifier($r('sys.symbol.checkmark_square_on_square'))
              .fontColor([appState.accentColor]).fontSize(24)
            : $r('sys.symbol.checkmark_square_on_square'),
          label: '全选',
          action: (): void => {
            this.selectAllClick();
          },
        },
      });
    }
    if (this.showRemove) {
      menus.push({
        content: {
          icon: $r('sys.symbol.trash'),
          label: 'remove',
          action: (): void => {
            this.removeClick();
          },
        },
      });
    }
    if (this.showEdit) {
      menus.push({
        content: {
          // 编辑模式激活时主题色高亮（fontSize 显式 24 与 HDS 菜单图标一致，避免首帧 16fp 偏小）
          icon: this.editActive
            ? new SymbolGlyphModifier($r('sys.symbol.square_and_pencil'))
              .fontColor([appState.accentColor]).fontSize(24)
            : $r('sys.symbol.square_and_pencil'),
          label: 'edit',
          action: (): void => {
            this.editClick();
          },
        },
      });
    }
    if (this.showManage) {
      menus.push({
        content: {
          icon: this.manageIcon,
          label: 'manage',
          action: (): void => {
            this.manageClick();
          },
        },
      });
    }
    if (this.showReset) {
      menus.push({
        content: {
          icon: $r('sys.symbol.arrow_counterclockwise'),
          label: 'reset',
          action: (): void => {
            this.resetClick();
          },
        },
      });
    }
    if (this.showCommentSort) {
      menus.push({
        content: {
          // 评论排序：火焰=热门（选中主题色高亮；HDS 菜单图标默认 24vp，SymbolGlyph 不设 fontSize 会以 16fp 首帧渲染偏小）
          icon: this.commentSort === FQ_COMMENT_SORT_HOT
            ? new SymbolGlyphModifier($r('sys.symbol.flame')).fontColor([appState.accentColor]).fontSize(24)
            : $r('sys.symbol.flame'),
          label: '热门',
          action: (): void => {
            this.commentSortChange(FQ_COMMENT_SORT_HOT);
          },
        },
      });
      menus.push({
        content: {
          // 评论排序：时钟=最新（选中主题色高亮，fontSize 与火焰一致）
          icon: this.commentSort === FQ_COMMENT_SORT_LATEST
            ? new SymbolGlyphModifier($r('sys.symbol.clock')).fontColor([appState.accentColor]).fontSize(24)
            : $r('sys.symbol.clock'),
          label: '最新',
          action: (): void => {
            this.commentSortChange(FQ_COMMENT_SORT_LATEST);
          },
        },
      });
    }
    if (this.showClose) {
      menus.push({
        content: {
          icon: $r('sys.symbol.xmark'),
          label: 'close',
          action: (): void => {
            this.closeClick();
          },
        },
      });
    }
    if (menus.length > 0) {
      content.menu = { value: menus };
    }
    if (this.showSearch && this.searchActive) {
      content.bottomBuilder = {
        builder: (): void => {
          this.SearchBar();
        },
        height: 52,
      };
    }
    return content;
  }

  /** 标题栏 bottomBuilder：CommonSearch 搜索框（对齐主页搜索行）。 */
  @Builder
  private SearchBar() {
    Column() {
      CommonSearch({
        searchValue: this.searchValue,
        placeholderValue: this.searchPlaceholder,
        focusId: this.focusId,
        change: (value: string): void => {
          this.searchChange(value);
        },
        submit: (value: string, _event: SubmitEvent): void => {
          this.searchSubmit(value);
        },
        didDelete: (): void => {
          this.searchChange('');
        },
        click: (): void => {
        },
      })
    }
    .padding({ left: 16, right: 16 })
    .width('100%')
  }
}
