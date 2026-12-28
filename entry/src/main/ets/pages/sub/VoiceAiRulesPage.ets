/**
 * AI 规则仓库页（分角色朗读）：管理 AI 角色识别规则与 AI 音色分配规则。
 * - 全局启用规则 + 按书覆盖（从本书角色页进入时带入 bookId，可单独指定/跟随全局/不使用）；
 * - 规则支持导入：JSON 文件 / 粘贴 JSON / 粘贴纯文本（识别或分配规则）；
 * - 规则卡点击编辑提示词，支持删除；结构化字段（角色固定别名/性别/排除词/音色偏好）也在编辑中保留。
 */
import { common } from '@kit.AbilityKit';
import { fileIo as fs, picker } from '@kit.CoreFileKit';
import { util } from '@kit.ArkTS';
import { CommonNav, titleBarOf } from '../../view/CommonNav';
import { appState } from '../../entryability/AppState';
import { FQ_TITLE_BAR_INSET } from '../../view/FqPageConst';
import { FqStoreBus, fqStoreBus } from '../../core/FqStoreBus';
import { FqMenu, FqMenuItem } from '../../view/CommonMenu';
import { DialogManager } from '../../utils/DialogUtils';
import {
  FQ_VOICE_RULE_KIND_ASSIGN,
  FQ_VOICE_RULE_KIND_RECOGNIZE,
  FQ_VOICE_RULE_OFF,
  FqVoiceRule,
  FqVoiceRuleStore,
  fqParseVoiceRulesText,
} from '../../core/FqVoiceAiRules';
import { VoiceAiRuleNavParams } from '../../model/FqNavModels';

const ANCHOR_GLOBAL_RECOGNIZE: string = 'var_global_recognize';
const ANCHOR_GLOBAL_ASSIGN: string = 'var_global_assign';
const ANCHOR_BOOK_RECOGNIZE: string = 'var_book_recognize';
const ANCHOR_BOOK_ASSIGN: string = 'var_book_assign';

@ComponentV2
export struct VoiceAiRulesPage {
  private scroller: Scroller = new Scroller();
  @Local storeBusUse: FqStoreBus = fqStoreBus;
  @Local recognizeRules: FqVoiceRule[] = [];
  @Local assignRules: FqVoiceRule[] = [];
  @Local globalRecognizeLabel: string = '不使用';
  @Local globalAssignLabel: string = '不使用';
  @Local bookRecognizeLabel: string = '跟随全局';
  @Local bookAssignLabel: string = '跟随全局';
  @Local bookId: string = '';
  @Local bookTitle: string = '';
  @Local version: number = 0;

  aboutToAppear(): void {
    FqVoiceRuleStore.init(getContext(this));
    this.bookId = VoiceAiRuleNavParams.bookId;
    this.bookTitle = VoiceAiRuleNavParams.bookTitle;
    VoiceAiRuleNavParams.bookId = '';
    VoiceAiRuleNavParams.bookTitle = '';
    this.reload();
  }

  @Monitor('storeBusUse.voiceAiRuleVersion')
  onRuleVersionChange(): void {
    this.reload();
  }

  private reload(): void {
    this.recognizeRules = FqVoiceRuleStore.rulesOfKind(FQ_VOICE_RULE_KIND_RECOGNIZE);
    this.assignRules = FqVoiceRuleStore.rulesOfKind(FQ_VOICE_RULE_KIND_ASSIGN);
    this.globalRecognizeLabel = FqVoiceRuleStore.effectiveRuleName('', FQ_VOICE_RULE_KIND_RECOGNIZE);
    this.globalAssignLabel = FqVoiceRuleStore.effectiveRuleName('', FQ_VOICE_RULE_KIND_ASSIGN);
    if (this.bookId.length > 0) {
      this.bookRecognizeLabel = this.bookOverrideLabel(FQ_VOICE_RULE_KIND_RECOGNIZE);
      this.bookAssignLabel = this.bookOverrideLabel(FQ_VOICE_RULE_KIND_ASSIGN);
    }
    this.version += 1;
  }

  private bookOverrideLabel(kind: string): string {
    const overrideId: string = FqVoiceRuleStore.getBookOverrideId(this.bookId, kind);
    if (overrideId.length === 0) {
      return `跟随全局（${FqVoiceRuleStore.effectiveRuleName('', kind)}）`;
    }
    if (overrideId === FQ_VOICE_RULE_OFF) {
      return '不使用';
    }
    const rule: FqVoiceRule | null = FqVoiceRuleStore.byId(overrideId);
    return rule !== null && rule.kind === kind ? rule.name : `跟随全局（${FqVoiceRuleStore.effectiveRuleName('', kind)}）`;
  }

  private toast(message: string): void {
    this.getUIContext().getPromptAction().showToast({ message: message, duration: 1600 });
  }

  private openGlobalRuleMenu(kind: string): void {
    const items: FqMenuItem[] = [];
    const current: string = FqVoiceRuleStore.getGlobalRuleId(kind);
    const offItem: FqMenuItem = new FqMenuItem();
    offItem.label = current.length === 0 ? '不使用 ✓' : '不使用';
    offItem.onAction = (): void => {
      FqVoiceRuleStore.setGlobalRule(kind, '');
      this.reload();
    };
    items.push(offItem);
    const rules: FqVoiceRule[] = FqVoiceRuleStore.rulesOfKind(kind);
    for (const rule of rules) {
      const item: FqMenuItem = new FqMenuItem();
      item.label = rule.id === current ? `${rule.name} ✓` : rule.name;
      item.onAction = (): void => {
        FqVoiceRuleStore.setGlobalRule(kind, rule.id);
        this.reload();
      };
      items.push(item);
    }
    FqMenu.open(this.getUIContext(),
      kind === FQ_VOICE_RULE_KIND_ASSIGN ? ANCHOR_GLOBAL_ASSIGN : ANCHOR_GLOBAL_RECOGNIZE, items);
  }

  private openBookRuleMenu(kind: string): void {
    const items: FqMenuItem[] = [];
    const current: string = FqVoiceRuleStore.getBookOverrideId(this.bookId, kind);
    const followItem: FqMenuItem = new FqMenuItem();
    followItem.label = current.length === 0 ? '跟随全局 ✓' : '跟随全局';
    followItem.onAction = (): void => {
      FqVoiceRuleStore.setBookOverride(this.bookId, kind, '');
      this.reload();
    };
    items.push(followItem);
    const offItem: FqMenuItem = new FqMenuItem();
    offItem.label = current === FQ_VOICE_RULE_OFF ? '不使用 ✓' : '不使用';
    offItem.onAction = (): void => {
      FqVoiceRuleStore.setBookOverride(this.bookId, kind, FQ_VOICE_RULE_OFF);
      this.reload();
    };
    items.push(offItem);
    const rules: FqVoiceRule[] = FqVoiceRuleStore.rulesOfKind(kind);
    for (const rule of rules) {
      const item: FqMenuItem = new FqMenuItem();
      item.label = rule.id === current ? `${rule.name} ✓` : rule.name;
      item.onAction = (): void => {
        FqVoiceRuleStore.setBookOverride(this.bookId, kind, rule.id);
        this.reload();
      };
      items.push(item);
    }
    FqMenu.open(this.getUIContext(),
      kind === FQ_VOICE_RULE_KIND_ASSIGN ? ANCHOR_BOOK_ASSIGN : ANCHOR_BOOK_RECOGNIZE, items);
  }

  private editRule(rule: FqVoiceRule): void {
    DialogManager.InputMultiTextField(`编辑规则：${rule.name}`, rule.prompt,
      '输入 AI 提示词规则（留空仅保留结构化字段）', '更改后对下次识别/音色分配生效', 4000,
      (text: string): void => {
        rule.prompt = text.trim();
        if (rule.prompt.length === 0 && rule.roles.length === 0 && rule.exclude.length === 0
          && rule.genderVoices.length === 0) {
          this.toast('规则内容不能为空');
          return;
        }
        FqVoiceRuleStore.put(rule);
        this.reload();
        this.toast('已保存');
      }, '保存');
  }

  private removeRule(rule: FqVoiceRule): void {
    DialogManager.ShowConfirm('删除规则', `确定删除「${rule.name}」吗？`, '删除', (): void => {
      FqVoiceRuleStore.remove(rule.id);
      this.reload();
      this.toast('已删除');
    });
  }

  private importParsed(text: string, sourceLabel: string): void {
    const parsed: FqVoiceRule[] = fqParseVoiceRulesText(text);
    if (parsed.length === 0) {
      this.toast('未识别到有效规则，请检查内容');
      return;
    }
    let count: number = 0;
    for (const rule of parsed) {
      if (FqVoiceRuleStore.put(rule) !== null) {
        count += 1;
      }
    }
    this.reload();
    this.toast(count > 0 ? `已导入 ${count} 条规则${sourceLabel}` : '规则数量已达上限');
  }

  private pasteRuleText(kind: string): void {
    const isAssign: boolean = kind === FQ_VOICE_RULE_KIND_ASSIGN;
    DialogManager.InputMultiTextField(
      isAssign ? '粘贴分配规则文本' : '粘贴识别规则文本', '',
      isAssign ? '输入 AI 音色分配规则提示词…' : '输入 AI 角色识别规则提示词…',
      '纯文本将保存为一条文本规则；结构化规则请用 JSON 导入', 4000,
      (text: string): void => {
        const trimmed: string = text.trim();
        if (trimmed.length === 0) {
          this.toast('内容不能为空');
          return;
        }
        const existing: number = FqVoiceRuleStore.rulesOfKind(kind).length + 1;
        const rule: FqVoiceRule = new FqVoiceRule('', kind,
          `${isAssign ? '自定义分配规则' : '自定义识别规则'} ${existing}`,
          '', trimmed, [], [], [], 'text');
        if (FqVoiceRuleStore.put(rule) === null) {
          this.toast('规则数量已达上限');
          return;
        }
        this.reload();
        this.toast('已添加规则');
      }, '保存');
  }

  private pasteRuleJson(): void {
    DialogManager.InputMultiTextField('粘贴规则 JSON', '',
      '粘贴单条规则、规则数组或 {"rules":[...]}…',
      '支持自由文本 prompt 与结构化 roles/exclude/genderVoices 字段', 20000,
      (text: string): void => {
        this.importParsed(text, '');
      }, '导入');
  }

  private async importRuleFile(): Promise<void> {
    try {
      const context: common.Context = getContext(this);
      const docPicker: picker.DocumentViewPicker = new picker.DocumentViewPicker(context);
      const options: picker.DocumentSelectOptions = new picker.DocumentSelectOptions();
      options.maxSelectNumber = 1;
      options.fileSuffixFilters = ['json'];
      const uris: string[] = await docPicker.select(options);
      if (uris.length === 0) {
        return;
      }
      const file: fs.File = fs.openSync(uris[0], fs.OpenMode.READ_ONLY);
      let text: string = '';
      try {
        const stat: fs.Stat = fs.statSync(file.fd);
        const buffer: ArrayBuffer = new ArrayBuffer(stat.size);
        fs.readSync(file.fd, buffer);
        text = util.TextDecoder.create('utf-8').decodeWithStream(new Uint8Array(buffer));
      } finally {
        fs.closeSync(file);
      }
      this.importParsed(text, '');
    } catch (error) {
      this.toast('导入失败，请确认文件为有效规则 JSON');
    }
  }

  @Builder
  private SelectorRow(icon: Resource, title: string, value: string, anchorId: string, isBook: boolean, kind: string) {
    Row({ space: 12 }) {
      SymbolGlyph(icon)
        .fontSize(20)
        .fontColor([appState.accentColor])
      Column({ space: 2 }) {
        Text(title)
          .fontSize(13.5)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('sys.color.font_primary'))
        Text(value)
          .fontSize(11.5)
          .fontColor($r('sys.color.font_secondary'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)
      SymbolGlyph($r('sys.symbol.chevron_right'))
        .fontSize(16)
        .fontColor([$r('sys.color.icon_tertiary')])
    }
    .width('100%')
    .padding({ left: 14, right: 14, top: 12, bottom: 12 })
    .backgroundColor($r('sys.color.comp_background_tertiary'))
    .borderRadius(16)
    .alignItems(VerticalAlign.Center)
    .id(anchorId)
    .onClick((): void => {
      if (isBook) {
        this.openBookRuleMenu(kind);
      } else {
        this.openGlobalRuleMenu(kind);
      }
    })
  }

  @Builder
  private SectionTitle(title: string) {
    Text(title)
      .fontSize(18)
      .fontWeight(FontWeight.Bold)
      .fontColor($r('sys.color.font_primary'))
      .width('100%')
      .padding({ top: 4 })
  }

  @Builder
  private RuleCard(rule: FqVoiceRule) {
    Column({ space: 8 }) {
      Row({ space: 8 }) {
        Text(rule.name)
          .fontSize(14)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('sys.color.font_primary'))
          .layoutWeight(1)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Text(rule.kind === FQ_VOICE_RULE_KIND_ASSIGN ? '分配规则' : '识别规则')
          .fontSize(10.5)
          .fontColor(appState.accentColor)
          .padding({ left: 8, right: 8, top: 3, bottom: 3 })
          .backgroundColor($r('sys.color.comp_background_tertiary'))
          .borderRadius(10)
        Text(rule.source === 'json' ? 'JSON' : '文本')
          .fontSize(10.5)
          .fontColor($r('sys.color.font_secondary'))
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
      if (rule.prompt.length > 0) {
        Text(rule.prompt)
          .fontSize(12)
          .lineHeight(18)
          .fontColor($r('sys.color.font_secondary'))
          .maxLines(3)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%')
      }
      if (rule.structuredSummary().length > 0) {
        Text(rule.structuredSummary())
          .fontSize(11.5)
          .fontColor($r('sys.color.font_tertiary'))
          .width('100%')
      }
      Row({ space: 8 }) {
        Blank()
        Text('编辑')
          .fontSize(12)
          .fontColor(appState.accentColor)
          .padding({ left: 10, right: 10, top: 5, bottom: 5 })
          .backgroundColor($r('sys.color.comp_background_tertiary'))
          .borderRadius(12)
          .onClick((): void => {
            this.editRule(rule);
          })
        Text('删除')
          .fontSize(12)
          .fontColor($r('sys.color.warning'))
          .padding({ left: 10, right: 10, top: 5, bottom: 5 })
          .backgroundColor($r('sys.color.comp_background_tertiary'))
          .borderRadius(12)
          .onClick((): void => {
            this.removeRule(rule);
          })
      }
      .width('100%')
    }
    .width('100%')
    .padding(14)
    .backgroundColor($r('sys.color.comp_background_tertiary'))
    .borderRadius(16)
    .alignItems(HorizontalAlign.Start)
  }

  build() {
    CommonNav({
      titleBarOp: titleBarOf('AI 规则仓库', this.bookId.length > 0 ? `本书：${this.bookTitle}` : '识别与音色分配规则'),
      scroller: this.scroller,
    }) {
      List({ space: 12, scroller: this.scroller }) {
        ListItem() {
          Row({ space: 8 }) {
            Text('导入 JSON')
              .fontSize(12.5)
              .fontColor(appState.accentColor)
              .padding({ left: 12, right: 12, top: 8, bottom: 8 })
              .backgroundColor($r('sys.color.comp_background_tertiary'))
              .borderRadius(16)
              .onClick((): void => {
                void this.importRuleFile();
              })
            Text('粘贴 JSON')
              .fontSize(12.5)
              .fontColor(appState.accentColor)
              .padding({ left: 12, right: 12, top: 8, bottom: 8 })
              .backgroundColor($r('sys.color.comp_background_tertiary'))
              .borderRadius(16)
              .onClick((): void => {
                this.pasteRuleJson();
              })
            Text('粘贴识别规则')
              .fontSize(12.5)
              .fontColor(appState.accentColor)
              .padding({ left: 12, right: 12, top: 8, bottom: 8 })
              .backgroundColor($r('sys.color.comp_background_tertiary'))
              .borderRadius(16)
              .onClick((): void => {
                this.pasteRuleText(FQ_VOICE_RULE_KIND_RECOGNIZE);
              })
            Text('粘贴分配规则')
              .fontSize(12.5)
              .fontColor(appState.accentColor)
              .padding({ left: 12, right: 12, top: 8, bottom: 8 })
              .backgroundColor($r('sys.color.comp_background_tertiary'))
              .borderRadius(16)
              .onClick((): void => {
                this.pasteRuleText(FQ_VOICE_RULE_KIND_ASSIGN);
              })
          }
          .width('100%')
        }
        if (this.bookId.length > 0) {
          ListItem() {
            this.SectionTitle(`本书规则（${this.bookTitle}）`)
          }
          ListItem() {
            this.SelectorRow($r('sys.symbol.doc_text'), '本书识别规则', this.bookRecognizeLabel,
              ANCHOR_BOOK_RECOGNIZE, true, FQ_VOICE_RULE_KIND_RECOGNIZE)
          }
          ListItem() {
            this.SelectorRow($r('sys.symbol.waveform'), '本书音色分配规则', this.bookAssignLabel,
              ANCHOR_BOOK_ASSIGN, true, FQ_VOICE_RULE_KIND_ASSIGN)
          }
        }
        ListItem() {
          this.SectionTitle('全局规则')
        }
        ListItem() {
          this.SelectorRow($r('sys.symbol.doc_text'), '全局识别规则', this.globalRecognizeLabel,
            ANCHOR_GLOBAL_RECOGNIZE, false, FQ_VOICE_RULE_KIND_RECOGNIZE)
        }
        ListItem() {
          this.SelectorRow($r('sys.symbol.waveform'), '全局音色分配规则', this.globalAssignLabel,
            ANCHOR_GLOBAL_ASSIGN, false, FQ_VOICE_RULE_KIND_ASSIGN)
        }
        ListItem() {
          this.SectionTitle(`识别规则（${this.recognizeRules.length}）`)
        }
        if (this.recognizeRules.length === 0) {
          ListItem() {
            Text('还没有识别规则，可点击上方按钮导入或粘贴文本创建。')
              .fontSize(12)
              .fontColor($r('sys.color.font_secondary'))
              .width('100%')
          }
        } else {
          ForEach(this.recognizeRules, (rule: FqVoiceRule) => {
            ListItem() {
              this.RuleCard(rule)
            }
          }, (rule: FqVoiceRule): string => `rec_${rule.id}_${this.version}`)
        }
        ListItem() {
          this.SectionTitle(`音色分配规则（${this.assignRules.length}）`)
        }
        if (this.assignRules.length === 0) {
          ListItem() {
            Text('还没有分配规则，可点击上方按钮导入或粘贴文本创建。')
              .fontSize(12)
              .fontColor($r('sys.color.font_secondary'))
              .width('100%')
          }
        } else {
          ForEach(this.assignRules, (rule: FqVoiceRule) => {
            ListItem() {
              this.RuleCard(rule)
            }
          }, (rule: FqVoiceRule): string => `asg_${rule.id}_${this.version}`)
        }
      }
      .width('100%')
      .height('100%')
      .padding({ left: 16, right: 16 })
      .contentStartOffset(appState.topRect + FQ_TITLE_BAR_INSET)
      .contentEndOffset(appState.bottomRect + 24)
      .scrollBar(BarState.Off)
    }
  }
}
