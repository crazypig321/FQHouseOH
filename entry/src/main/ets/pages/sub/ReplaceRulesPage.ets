/**
 * 正文替换规则页（设置 → 书源 → 正文规则；阅读页右上角「正文替换」共用）：
 * 列表展示全部规则（匹配 → 替换为，正则/范围标记，启用开关），右上角「+」添加；
 * 规则由 FqReplaceRules 引擎持久化，阅读页排版时按序应用，变更经 store 总线实时刷新。
 */

import { CommonNav } from '../../view/CommonNav';
import { FqTitleBarMenuOptions, ReplaceRulesNavParams } from '../../model/FqNavModels';
import {
  FQ_REPLACE_RULE_MAX,
  FqReplaceRule,
  FqReplaceRules,
} from '../../core/FqReplaceRules';
import { FqStoreBus, fqStoreBus } from '../../core/FqStoreBus';
import { FqSheetOptions } from '../../view/sheet/CommonSheet';
import { FqReplaceRuleEditorSheet } from '../../view/sheet/FqReplaceRuleEditorSheet';
import { DialogManager } from '../../utils/DialogUtils';
import { FqMenu, FqMenuItem } from '../../view/CommonMenu';
import { appState } from '../../entryability/AppState';
import { FQ_TITLE_BAR_INSET } from '../../view/FqPageConst';
import { common } from '@kit.AbilityKit';
import { fqApplyImmersiveSystemBar } from '../../utils/FqImmersiveBar';

/** 规则行 FqMenu 锚点前缀（长按弹「编辑/删除」）。 */
const REPLACE_RULE_ROW_PREFIX: string = 'replace_rule_row_';

@ComponentV2
export struct ReplaceRulesPage {
  private scroller: Scroller = new Scroller();
  @Local rules: FqReplaceRule[] = [];
  @Local storeBus: FqStoreBus = fqStoreBus;
  @Local editorVisible: boolean = false;
  /** 编辑中的规则 id（空 = 新增）。 */
  private editingId: string = '';
  private editInitPattern: string = '';
  private editInitReplacement: string = '';
  private editInitRegex: boolean = false;
  private editInitScopeBook: boolean = false;
  /** 阅读页带入的当前书（默认范围可选「本书」；空 = 仅全局）。 */
  private bookId: string = '';
  private bookTitle: string = '';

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
  }

  build() {
    CommonNav({
      titleBarOp: FqTitleBarMenuOptions('正文规则', $r('sys.symbol.plus'), 'add', (): void => {
        this.openEditor();
      }, `共 ${this.rules.length} 条`),
      scroller: this.scroller,
      doubleTapToTop: true,
      // 页面可见时常驻状态栏（从阅读页沉浸进入时状态栏原为隐藏，需主动恢复）
      onShown: (): void => {
        this.ensureStatusBarShown();
      },
    }) {
      Stack({ alignContent: Alignment.Top }) {
        List({ space: 12, scroller: this.scroller }) {
          ForEach(this.rules, (rule: FqReplaceRule, index: number) => {
            ListItem() {
              this.RuleRow(rule)
            }
          }, (rule: FqReplaceRule): string => `${rule.id}_${rule.enabled}`)
          if (this.rules.length === 0) {
            ListItem() {
              Column({ space: 8 }) {
                Text('暂无正文替换规则')
                  .fontSize(14)
                  .fontColor($r('sys.color.font_secondary'))
                Text('点击右上角「+」添加：匹配内容与替换为，支持正则')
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
        .contentStartOffset(appState.topRect + FQ_TITLE_BAR_INSET)
        .contentEndOffset(appState.bottomRect + 24)
        .scrollBar(BarState.Off)
        .edgeEffect(EdgeEffect.Spring)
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

  /** 规则行：匹配 → 替换为，右正则/范围标记 + 启用开关；长按删除。 */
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

      Toggle({ type: ToggleType.Switch, isOn: rule.enabled })
        .selectedColor(appState.accentColor)
        .onChange((isOn: boolean): void => {
          FqReplaceRules.setEnabled(rule.id, isOn);
        })
    }
    .width('100%')
    .padding({ left: 14, right: 14, top: 12, bottom: 12 })
    .borderRadius(16)
    .backgroundColor($r('sys.color.comp_background_list_card'))
    .border({ width: 0.6, color: appState.isDark ? $r('sys.color.comp_divider') : Color.Transparent })
    .alignItems(VerticalAlign.Center)
    .id(REPLACE_RULE_ROW_PREFIX + rule.id)
    .onClick((): void => {
      // 行点击：快速开关（与右侧开关一致，方便单手操作）
      FqReplaceRules.setEnabled(rule.id, !rule.enabled);
    })
    .gesture(LongPressGesture({ repeat: false, duration: 400 })
      .onAction((): void => {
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
