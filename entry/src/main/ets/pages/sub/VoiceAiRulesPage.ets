/**
 * AI规则仓库页（分角色朗读）：管理 AI 角色识别规则与 AI 音色分配规则。
 * - 全局启用规则 + 按书覆盖（从本书角色页进入时带入 bookId，可单独指定/跟随全局/不使用）；
 * - 规则支持导入：JSON 文件 / 粘贴 JSON / 粘贴纯文本（识别或分配规则）；
 * - 规则卡点击编辑提示词，支持删除；结构化字段（角色固定别名/性别/排除词/音色偏好）也在编辑中保留。
 */
import http from '@ohos.net.http';
import { common } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { fileIo as fs, picker } from '@kit.CoreFileKit';
import { util } from '@kit.ArkTS';
import { CommonNav } from '../../view/CommonNav';
import { appState } from '../../entryability/AppState';
import { FQ_TITLE_BAR_INSET } from '../../view/FqPageConst';
import { FqStoreBus, fqStoreBus } from '../../core/FqStoreBus';
import { FqMenu, FqMenuItem } from '../../view/CommonMenu';
import { FqCacheEmptyView } from '../../view/FqCacheCommon';
import { FqBatchBar, FqBatchBarAction } from '../../view/FqBatchBar';
import { CommonLoading, CommonSearch } from '../../view/CommonCom';
import { DialogManager } from '../../utils/DialogUtils';
import { FqShareKit } from '../../utils/share/FqShareKit';
import { fqExportTextFileSubdir } from '../../core/FqCacheExport';
import {
  FQ_VOICE_RULE_KIND_ASSIGN,
  FQ_VOICE_RULE_KIND_RECOGNIZE,
  FQ_VOICE_RULE_NAME_MAX,
  FQ_VOICE_RULE_OFF,
  FqVoiceRule,
  FqVoiceRuleRole,
  FqVoiceRuleStore,
  fqParseVoiceRulesText,
} from '../../core/FqVoiceAiRules';
import { FqBookRoleCandidate, FqBookRoleProfile, FqVoiceBookRoleStore } from '../../core/FqVoiceBookRoles';
import { FqTitleBarThreeMenusOptions, VoiceAiRuleNavParams } from '../../model/FqNavModels';
import { FqVoiceAiConfig, FqVoiceCastStore, FqVoiceLlmAttributor } from '../../core/FqVoiceCast';
import { FqLlmModel, FQ_LLM_MODEL_QWEN3_4B } from '../../core/FqLlmModel';
import { fqAsArray, fqAsRecord, fqStr } from '../../core/FqJson';

const ANCHOR_IMPORT_TITLE: string = 'voice_ai_rules_import_anchor';
const ANCHOR_MORE_TITLE: string = 'voice_ai_rules_more_anchor';
const ANCHOR_SECTION_RECOGNIZE_MENU: string = 'voice_ai_rules_recognize_menu';
const ANCHOR_SECTION_ASSIGN_MENU: string = 'voice_ai_rules_assign_menu';
const ANCHOR_GLOBAL_RECOGNIZE: string = 'var_global_recognize';
const ANCHOR_GLOBAL_ASSIGN: string = 'var_global_assign';
const ANCHOR_BOOK_RECOGNIZE: string = 'var_book_recognize';
const ANCHOR_BOOK_ASSIGN: string = 'var_book_assign';
const RULES_SEARCH_FOCUS_ID: string = 'voice_ai_rules_search';
const RULES_SEARCH_ROW_HEIGHT: number = 64;
const RULES_BATCH_BAR_HEIGHT: number = 130;
const RULES_EXPORT_DIR: string = 'AI规则';
/** 规则生成方法链接。 */
const AI_RECOGNIZE_RULE_GUIDE_URL: string =
  'https://gitee.com/crazypig321/FQHouseOH_TTS/blob/master/ai_rule/AI%E8%AF%86%E5%88%AB%E8%A7%84%E5%88%99%E7%94%9F%E6%88%90%E6%8C%87%E5%8D%97.md';
const AI_ASSIGN_RULE_GUIDE_URL: string =
  'https://gitee.com/crazypig321/FQHouseOH_TTS/blob/master/ai_rule/AI%E9%9F%B3%E8%89%B2%E5%88%86%E9%85%8D%E8%A7%84%E5%88%99%E7%94%9F%E6%88%90%E6%8C%87%E5%8D%97.md';
/** 规则生成指南原始文本地址（供 AI 自动生成规则读取）。 */
const AI_RECOGNIZE_RULE_GUIDE_RAW_URL: string =
  'https://gitee.com/crazypig321/FQHouseOH_TTS/raw/master/ai_rule/AI%E8%AF%86%E5%88%AB%E8%A7%84%E5%88%99%E7%94%9F%E6%88%90%E6%8C%87%E5%8D%97.md';
const AI_ASSIGN_RULE_GUIDE_RAW_URL: string =
  'https://gitee.com/crazypig321/FQHouseOH_TTS/raw/master/ai_rule/AI%E9%9F%B3%E8%89%B2%E5%88%86%E9%85%8D%E8%A7%84%E5%88%99%E7%94%9F%E6%88%90%E6%8C%87%E5%8D%97.md';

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
  @Local netImporting: boolean = false;
  @Local aiGenerating: boolean = false;
  @Local aiGeneratingTip: string = '';
  @Local showSearchBox: boolean = false;
  @Local searchInput: string = '';
  @Local searchKeyword: string = '';
  @Local batchMode: boolean = false;
  @Local batchKind: string = '';
  @Local selectedIds: string[] = [];
  /** AI生成任务序号（返回/离页递增，异步结果据此丢弃并中断在线请求）。 */
  private aiGenerateSeq: number = 0;
  private guideFetchClient: http.HttpRequest | null = null;
  private onlineRuleClient: http.HttpRequest | null = null;

  aboutToAppear(): void {
    FqVoiceRuleStore.init(getContext(this));
    this.bookId = VoiceAiRuleNavParams.bookId;
    this.bookTitle = VoiceAiRuleNavParams.bookTitle;
    VoiceAiRuleNavParams.bookId = '';
    VoiceAiRuleNavParams.bookTitle = '';
    this.reload();
  }

  aboutToDisappear(): void {
    this.cancelAiGeneration();
  }

  @Monitor('storeBusUse.voiceAiRuleVersion')
  onRuleVersionChange(): void {
    this.reload();
  }

  private reload(): void {
    this.recognizeRules = FqVoiceRuleStore.rulesOfKind(FQ_VOICE_RULE_KIND_RECOGNIZE);
    this.assignRules = FqVoiceRuleStore.rulesOfKind(FQ_VOICE_RULE_KIND_ASSIGN);
    if (this.batchMode) {
      const alive: string[] = [];
      for (const id of this.selectedIds) {
        if (FqVoiceRuleStore.byId(id) !== null) {
          alive.push(id);
        }
      }
      this.selectedIds = alive;
    }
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
    DialogManager.InputMultiTextField('编辑AI规则', rule.prompt,
      '输入AI提示词规则（留空仅保留结构化字段）', '更改后对下次识别/音色分配生效', 4000,
      (text: string, name: string): void => {
        const nextName: string = name.trim();
        if (nextName.length === 0) {
          this.toast('AI规则名称不能为空');
          return;
        }
        rule.prompt = text.trim();
        if (rule.prompt.length === 0 && rule.roles.length === 0 && rule.exclude.length === 0
          && rule.genderVoices.length === 0) {
          this.toast('AI规则内容不能为空');
          return;
        }
        rule.name = nextName.substring(0, FQ_VOICE_RULE_NAME_MAX);
        FqVoiceRuleStore.put(rule);
        this.reload();
        this.toast('已保存');
      }, '保存', true, rule.name);
  }

  private removeRule(rule: FqVoiceRule): void {
    DialogManager.ShowConfirm('删除AI规则', `确定删除「${rule.name}」吗？`, '删除', (): void => {
      FqVoiceRuleStore.remove(rule.id);
      this.reload();
      this.toast('已删除');
    });
  }

  private importParsed(text: string, sourceLabel: string, customName: string = ''): void {
    const parsed: FqVoiceRule[] = fqParseVoiceRulesText(text);
    if (parsed.length === 0) {
      this.toast('未识别到有效AI规则，请检查内容');
      return;
    }
    let count: number = 0;
    let index: number = 0;
    for (const rule of parsed) {
      index += 1;
      if (customName.length > 0) {
        rule.name = (parsed.length > 1 ? `${customName} ${index}` : customName)
          .substring(0, FQ_VOICE_RULE_NAME_MAX);
      }
      if (FqVoiceRuleStore.put(rule) !== null) {
        count += 1;
      }
    }
    this.reload();
    this.toast(count > 0 ? `已导入 ${count} 条AI规则${sourceLabel}` : 'AI规则数量已达上限');
  }

  private pasteRuleText(kind: string): void {
    const isAssign: boolean = kind === FQ_VOICE_RULE_KIND_ASSIGN;
    DialogManager.InputMultiTextField(
      isAssign ? '粘贴AI音色分配规则文本' : '粘贴AI识别规则文本', '',
      isAssign ? '输入AI音色分配规则提示词…' : '输入AI角色识别规则提示词…',
      '纯文本将保存为一条AI规则；结构化AI规则请用 JSON 导入', 4000,
      (text: string, name: string): void => {
        const trimmed: string = text.trim();
        if (trimmed.length === 0) {
          this.toast('内容不能为空');
          return;
        }
        const existing: number = FqVoiceRuleStore.rulesOfKind(kind).length + 1;
        const ruleName: string = name.length > 0
          ? name.substring(0, FQ_VOICE_RULE_NAME_MAX)
          : `${isAssign ? '自定义AI音色分配规则' : '自定义AI识别规则'} ${existing}`;
        const rule: FqVoiceRule = new FqVoiceRule('', kind, ruleName,
          '', trimmed, [], [], [], 'text');
        if (FqVoiceRuleStore.put(rule) === null) {
          this.toast('AI规则数量已达上限');
          return;
        }
        this.reload();
        this.toast('已添加AI规则');
      }, '保存', true);
  }

  /** 右上角「+」菜单：导入规则（粘贴 JSON / 粘贴文本 / 本地 JSON 文件 / 网络导入）。 */
  private openImportMenu(): void {
    const items: FqMenuItem[] = [];
    const pasteJsonItem: FqMenuItem = new FqMenuItem();
    pasteJsonItem.label = '粘贴 JSON';
    pasteJsonItem.icon = $r('sys.symbol.doc_plaintext');
    pasteJsonItem.onAction = (): void => {
      this.pasteRuleJson();
    };
    items.push(pasteJsonItem);
    const pasteRecognizeItem: FqMenuItem = new FqMenuItem();
    pasteRecognizeItem.label = '粘贴AI识别规则文本';
    pasteRecognizeItem.icon = $r('sys.symbol.doc_text');
    pasteRecognizeItem.onAction = (): void => {
      this.pasteRuleText(FQ_VOICE_RULE_KIND_RECOGNIZE);
    };
    items.push(pasteRecognizeItem);
    const pasteAssignItem: FqMenuItem = new FqMenuItem();
    pasteAssignItem.label = '粘贴AI音色分配规则文本';
    pasteAssignItem.icon = $r('sys.symbol.waveform');
    pasteAssignItem.onAction = (): void => {
      this.pasteRuleText(FQ_VOICE_RULE_KIND_ASSIGN);
    };
    items.push(pasteAssignItem);
    const fileItem: FqMenuItem = new FqMenuItem();
    fileItem.label = '导入 JSON 文件';
    fileItem.icon = $r('sys.symbol.externaldrive');
    fileItem.onAction = (): void => {
      void this.importRuleFile();
    };
    items.push(fileItem);
    const netItem: FqMenuItem = new FqMenuItem();
    netItem.label = '网络导入';
    netItem.icon = $r('sys.symbol.download');
    netItem.onAction = (): void => {
      this.openNetImportDialog();
    };
    items.push(netItem);
    const autoGenItem: FqMenuItem = new FqMenuItem();
    autoGenItem.label = 'AI自动生成规则';
    autoGenItem.icon = $r('sys.symbol.wand_and_stars');
    autoGenItem.subItems = this.buildAutoGenerateSubItems();
    items.push(autoGenItem);
    FqMenu.open(this.getUIContext(), ANCHOR_IMPORT_TITLE, items);
  }

  /** AI自动生成规则二级菜单：自动生成AI识别规则 / 自动生成AI音色分配规则（本书视图下生成本书规则并绑定）。 */
  private buildAutoGenerateSubItems(): FqMenuItem[] {
    const forBook: boolean = this.bookId.length > 0;
    const subItems: FqMenuItem[] = [];
    const recognizeItem: FqMenuItem = new FqMenuItem();
    recognizeItem.label = forBook ? '自动生成本书AI识别规则' : '自动生成AI识别规则';
    recognizeItem.onAction = (): void => {
      FqMenu.dismiss();
      void this.generateRuleFromGuide(FQ_VOICE_RULE_KIND_RECOGNIZE, forBook);
    };
    subItems.push(recognizeItem);
    const assignItem: FqMenuItem = new FqMenuItem();
    assignItem.label = forBook ? '自动生成本书AI音色分配规则' : '自动生成AI音色分配规则';
    assignItem.onAction = (): void => {
      FqMenu.dismiss();
      void this.generateRuleFromGuide(FQ_VOICE_RULE_KIND_ASSIGN, forBook);
    };
    subItems.push(assignItem);
    return subItems;
  }

  /** 返回/离页中断AI生成：递增任务序号、关闭加载遮罩并销毁进行中的网络请求。 */
  private cancelAiGeneration(): void {
    if (!this.aiGenerating && this.guideFetchClient === null && this.onlineRuleClient === null) {
      return;
    }
    this.aiGenerateSeq += 1;
    this.aiGenerating = false;
    this.aiGeneratingTip = '';
    if (this.guideFetchClient !== null) {
      const client: http.HttpRequest = this.guideFetchClient;
      this.guideFetchClient = null;
      try {
        client.destroy();
      } catch (error) {
        // 已销毁时忽略
      }
    }
    if (this.onlineRuleClient !== null) {
      const client: http.HttpRequest = this.onlineRuleClient;
      this.onlineRuleClient = null;
      try {
        client.destroy();
      } catch (error) {
        // 已销毁时忽略
      }
    }
  }

  /** 获取规则生成指南原始文本（可在返回时通过 cancelAiGeneration 销毁请求中断）。 */
  private async fetchRuleGuide(url: string): Promise<string> {
    const client: http.HttpRequest = http.createHttp();
    this.guideFetchClient = client;
    try {
      const response: http.HttpResponse = await client.request(url, {
        method: http.RequestMethod.GET,
        expectDataType: http.HttpDataType.STRING,
        connectTimeout: 10000,
        readTimeout: 15000,
      });
      if (response.responseCode < 200 || response.responseCode >= 300) {
        throw new Error(`获取AI规则生成指南失败（${response.responseCode}）`);
      }
      return typeof response.result === 'string' ? response.result : '';
    } finally {
      if (this.guideFetchClient === client) {
        this.guideFetchClient = null;
      }
      try {
        client.destroy();
      } catch (error) {
        // 已销毁时忽略
      }
    }
  }

  /** 在线AI请求（独立持有 client，返回时可销毁中断）。 */
  private async requestOnlineRule(ai: FqVoiceAiConfig, systemPrompt: string,
    userPrompt: string): Promise<string> {
    const base: string = ai.baseUrl.trim().replace(/\/+$/, '');
    const url: string = base.endsWith('/chat/completions') ? base : `${base}/chat/completions`;
    const messages: Object[] = [];
    const systemMessage: Record<string, Object> = {
      'role': 'system',
      'content': systemPrompt,
    };
    const userMessage: Record<string, Object> = {
      'role': 'user',
      'content': userPrompt,
    };
    messages.push(systemMessage);
    messages.push(userMessage);
    const body: Record<string, Object> = {
      'model': ai.model.trim(),
      'temperature': 0,
      'messages': messages,
    };
    const client: http.HttpRequest = http.createHttp();
    this.onlineRuleClient = client;
    try {
      const response: http.HttpResponse = await client.request(url, {
        method: http.RequestMethod.POST,
        header: {
          'Content-Type': 'application/json',
          'Authorization': `Bearer ${ai.apiKey.trim()}`,
        },
        extraData: JSON.stringify(body),
        expectDataType: http.HttpDataType.STRING,
        connectTimeout: 15000,
        readTimeout: 90000,
      });
      if (response.responseCode < 200 || response.responseCode >= 300) {
        throw new Error(`AI接口返回 ${response.responseCode}`);
      }
      const text: string = typeof response.result === 'string' ? response.result : '';
      if (text.length === 0) {
        throw new Error('AI接口返回为空');
      }
      let root: Record<string, Object> | null = null;
      try {
        root = fqAsRecord(JSON.parse(text));
      } catch (parseError) {
        root = null;
      }
      if (root === null) {
        throw new Error('AI接口返回不是有效 JSON');
      }
      const choices: Object[] | null = fqAsArray(root['choices']);
      if (choices === null || choices.length === 0) {
        throw new Error('AI接口返回缺少 choices');
      }
      const choiceRec: Record<string, Object> | null = fqAsRecord(choices[0]);
      const messageRec: Record<string, Object> | null = choiceRec === null
        ? null : fqAsRecord(choiceRec['message']);
      const content: string = messageRec === null ? '' : fqStr(messageRec, 'content');
      if (content.trim().length === 0) {
        throw new Error('AI接口返回缺少回复内容');
      }
      return content;
    } finally {
      if (this.onlineRuleClient === client) {
        this.onlineRuleClient = null;
      }
      try {
        client.destroy();
      } catch (error) {
        // 已销毁时忽略
      }
    }
  }

  /** 本书专属规则的上下文（书名 + 已识别的本书角色画像）。 */
  private buildBookRuleContext(profile: FqBookRoleProfile | null): string {
    const lines: string[] = [];
    lines.push(`本书书名：《${this.bookTitle.length > 0 ? this.bookTitle : '未知'}》。`);
    const roles: FqBookRoleCandidate[] = profile === null ? [] : profile.roles;
    if (roles.length > 0) {
      lines.push('本书抽样识别到的部分角色（仅供参考，可能不完整，不代表全书只有这些角色）：');
      for (let i: number = 0; i < roles.length && i < 30; i++) {
        const role: FqBookRoleCandidate = roles[i];
        const aliasText: string = role.aliases.length > 0 ? `，别名：${role.aliases.join('、')}` : '';
        const genderText: string = role.gender === 'male' ? '男' : (role.gender === 'female' ? '女' : '未指定');
        const ageText: string = role.age.length > 0 ? role.age : '未指定';
        const tagsText: string = role.tags.length > 0 ? role.tags.join('、') : '未指定';
        lines.push(`- ${role.name}${aliasText}，性别：${genderText}，年龄段：${ageText}，特点：${tagsText}`);
      }
    } else {
      lines.push('本书暂无已识别的角色画像，请依据书名与通用叙事规律生成针对本书的规则。');
    }
    return lines.join('\n');
  }

  /** 本书画像转规则固定角色（AI 未输出 roles 时兜底）。 */
  private bookRolesToRuleRoles(profile: FqBookRoleProfile | null): FqVoiceRuleRole[] {
    const out: FqVoiceRuleRole[] = [];
    if (profile === null) {
      return out;
    }
    for (const role of profile.roles) {
      if (out.length >= 40) {
        break;
      }
      const gender: string = role.gender === 'male' || role.gender === 'female' ? role.gender : '';
      out.push(new FqVoiceRuleRole(role.name, role.aliases.slice(), gender, '', role.age, role.tags.slice()));
    }
    return out;
  }

  /** 端侧AI精简版生成指令（不拉取整份指南，缩短 prefill 耗时；默认生成通用规则，forBook 时生成本书专属规则）。 */
  private buildCompactRulePrompt(kind: string, forBook: boolean, bookContext: string): string {
    const scope: string = forBook
      ? `你是FQHouseOH的AI规则生成助手。请为本书生成一条专属、可直接导入的规则，只输出一个合法JSON对象，不要输出解释或Markdown。\n${bookContext}\n`
      : '你是FQHouseOH的AI规则生成助手。请生成一条通用、可直接导入的规则，只输出一个合法JSON对象，不要输出解释或Markdown。\n';
    const ruleScope: string = forBook
      ? `1.必须是针对本书《${this.bookTitle}》的专属规则：name/description 体现本书，prompt 可参考上述抽样角色及其判定/分配倾向，但不得假设全书只有这些角色，其余未列出角色须按通用判定/分配原则正常处理；roles 只填上述已确认角色（没有则可为空），不要编造角色；`
      : '1.必须是适用于任意书籍的通用规则，禁止出现任何具体书名、角色名、别名、人物关系或剧情，roles必须为空数组[]；';
    if (kind === FQ_VOICE_RULE_KIND_ASSIGN) {
      const rolesHint: string = forBook ? '[{"name":"角色名","aliases":["别名"],"gender":"male/female/空","age":"child/young/middle/elder/空","tags":["特点"],"voice":"音色名或关键词"}]' : '[]';
      const genderPart: string = forBook ? '' : 'genderVoices仅给出通用的男/女备选音色关键词，不要绑定具体角色。';
      return scope
        + `JSON结构：{"kind":"assign","name":"不超过20字","description":"不超过60字","prompt":"分配规则正文，不超过800字","roles":${rolesHint},"genderVoices":[{"gender":"male","voices":["男声关键词"]},{"gender":"female","voices":["女声关键词"]}],"exclude":[]}\n`
        + `规则要求：${ruleScope}2.严格使用候选音色列表中的引擎名或id，不要编造音色；3.按性别→年龄段→特点标签匹配优先（年龄段枚举 child 小孩/young 年轻/middle 中年/elder 老人），精确性别+年龄段优先，无匹配时逐级回退；4.旁白优先选择名称含“旁白/叙述”的音色；5.同一音色不重复分配给多个角色；6.结合身份、年龄、性格选择气质合适的音色。\n`
        + `prompt中明确要求AI：为角色输出年龄段与特点标签并按其匹配音色；只输出严格JSON：{"assign":[{"role":"角色名","voice":"候选音色名或id"}]}。${genderPart}`;
    }
    const rolesHint: string = forBook ? '[{"name":"角色名","aliases":["别名"],"gender":"male/female/空","age":"child/young/middle/elder/空","tags":["特点"],"voice":""}]' : '[]';
    return scope
      + `JSON结构：{"kind":"recognize","name":"不超过20字","description":"不超过60字","prompt":"识别规则正文，不超过1200字","roles":${rolesHint},"exclude":["排除词"],"genderVoices":[]}\n`
      + `规则要求：${ruleScope}2.旁白、心理活动、动作、环境描写、引号外文字一律判为旁白；3.引号内对白按说话动词的主语判定说话人（不是离引号最近的名字）：引号后动作/神态描写的主语才是说话人（如“王夫人指着林安骂道”归王夫人）；「A对/向/朝/冲B道」A是说话人、B是听者；「B被A…道」施动者A是说话人；无名词主语的「他说道/她问道/又道」沿用上一个说话人（按性别线索对号）；引号前后无主语也无说话动词时判旁白；4.拟声词、语气词、短信/屏幕/牌匾/日期文字、系统播报等非人物对白一律判为旁白，短信内容按发信人归属；5.角色称呼优先归到方案角色主名或别名，无法确定时判为旁白；6.识别说话人时要求输出角色特点标签并映射年龄段（老者/老人→elder、少女/青年→young、孩童/小孩→child、中年→middle）；7.exclude仅列出通用拟声词与干扰项。`;
  }

  /** 从AI回复中提取 JSON 文本（兼容 Markdown 代码块与前后说明）。 */
  private extractRuleJson(raw: string): string {
    const cleaned: string = raw.replace(/```json/g, '').replace(/```/g, '').trim();
    const objStart: number = cleaned.indexOf('{');
    const arrStart: number = cleaned.indexOf('[');
    let start: number = -1;
    if (objStart < 0) {
      start = arrStart;
    } else if (arrStart < 0) {
      start = objStart;
    } else {
      start = Math.min(objStart, arrStart);
    }
    if (start < 0) {
      return cleaned;
    }
    const end: number = start === objStart ? cleaned.lastIndexOf('}') : cleaned.lastIndexOf(']');
    if (end <= start) {
      return cleaned;
    }
    return cleaned.substring(start, end + 1);
  }

  /** 调用在线或端侧AI，按生成指南自动生成一条规则并加入对应规则分类。 */
  private async generateRuleFromGuide(kind: string, forBook: boolean = false): Promise<void> {
    if (this.aiGenerating) {
      this.toast('正在生成AI规则，请稍候…');
      return;
    }
    const token: number = ++this.aiGenerateSeq;
    this.aiGenerating = true;
    this.aiGeneratingTip = '正在准备AI规则生成…';
    try {
      const ai: FqVoiceAiConfig = FqVoiceCastStore.getAiConfig();
      if (ai.mode === 'off') {
        this.toast('识别方式已关闭，请先在分角色朗读页开启端侧或在线AI');
        return;
      }
      const context: common.Context = getContext(this);
      const onlineReady: boolean = ai.configured() && (ai.mode === 'auto' || ai.mode === 'cloud');
      const localAllowed: boolean = ai.mode === 'llm' || ai.mode === 'auto';
      let localReady: boolean = false;
      if (localAllowed) {
        localReady = await FqLlmModel.isInstalled(context, FQ_LLM_MODEL_QWEN3_4B);
      }
      if (token !== this.aiGenerateSeq) {
        return;
      }
      if (!onlineReady && !localReady) {
        if (ai.mode === 'cloud') {
          this.toast('请先在分角色朗读页配置在线识别接口');
        } else if (ai.mode === 'llm') {
          this.toast('请先在分角色朗读页下载端侧识别模型');
        } else {
          this.toast('请先配置在线识别或下载端侧识别模型');
        }
        return;
      }
      const isAssign: boolean = kind === FQ_VOICE_RULE_KIND_ASSIGN;
      const kindLabel: string = isAssign ? 'AI音色分配规则' : 'AI识别规则';
      const bindBook: boolean = forBook && this.bookId.length > 0;
      const bookProfile: FqBookRoleProfile | null = bindBook ? FqVoiceBookRoleStore.byBookId(this.bookId) : null;
      const bookContext: string = bindBook ? this.buildBookRuleContext(bookProfile) : '';
      let output: string = '';
      if (onlineReady) {
        this.aiGeneratingTip = '正在获取AI规则生成指南…';
        const guideUrl: string = isAssign ? AI_ASSIGN_RULE_GUIDE_RAW_URL : AI_RECOGNIZE_RULE_GUIDE_RAW_URL;
        let guide: string = '';
        try {
          guide = await this.fetchRuleGuide(guideUrl);
        } catch (error) {
          if (!localReady) {
            throw error as Error;
          }
          guide = '';
        }
        if (token !== this.aiGenerateSeq) {
          return;
        }
        if (guide.trim().length > 0) {
          const schemaHint: string = isAssign
            ? '{"kind":"assign","name":"规则名","description":"说明","prompt":"规则正文","roles":[{"name":"角色名","aliases":["别名"],"gender":"male/female/空","age":"child/young/middle/elder/空","tags":["特点"],"voice":"音色名或关键词"}],"genderVoices":[{"gender":"male","voices":["男声关键词"]},{"gender":"female","voices":["女声关键词"]}],"exclude":[]}'
            : '{"kind":"recognize","name":"规则名","description":"说明","prompt":"规则正文","roles":[{"name":"角色名","aliases":["别名"],"gender":"male/female/空","age":"child/young/middle/elder/空","tags":["特点"],"voice":""}],"exclude":["排除词"],"genderVoices":[]}';
          const guideText: string = guide.length > 8000 ? guide.substring(0, 8000) : guide;
          const systemPrompt: string = `你是 FQHouseOH 的${kindLabel}生成助手。请严格遵循用户提供的官方生成指南，`
            + `生成一条可直接导入的${kindLabel}；只输出一个合法 JSON 对象，不要输出解释、Markdown 代码块或任何额外文字。`;
          const bookScopePrompt: string = bindBook
            ? `请为本书生成一条专属、可直接导入的${kindLabel}。要求：kind 必须为 "${isAssign ? 'assign' : 'recognize'}"；`
              + `${bookContext}\n`
              + 'name 不超过 20 字且体现本书；description 与 prompt 针对本书（可参考上述抽样角色及其判定/分配倾向，但不得假设全书只有这些角色，其余未列出角色须按通用判定/分配原则正常处理）；prompt 清晰可执行；'
              + 'roles 只填写上述已确认的抽样角色（主名/别名/性别/年龄段/特点，没有则可为空），不要编造不存在的角色；'
              + '字段遵守指南中的结构、数量与长度限制。'
              + (isAssign ? '' : 'prompt 必须明确说话人按说话动词的主语判定（不是离引号最近的名字）：引号后动作/神态描写的主语才是说话人；「A对/向/朝/冲B道」A是说话人、B是听者；「B被A…道」施动者A是说话人；「他说道/她问道/又道」无名词主语时沿用上一个说话人（按性别线索对号）；引号前后既无主语也无说话动词时判旁白。')
              + 'prompt 必须要求输出角色特点标签并映射年龄段（老者/老人/老翁→elder、中年/大叔/大婶→middle、少女/青年/少年→young、孩童/小孩/儿童→child），分配时按性别→年龄段→特点标签匹配。'
            : `请生成一条通用、可直接导入的${kindLabel}。要求：kind 必须为 "${isAssign ? 'assign' : 'recognize'}"；`
              + 'name 不超过 20 字；prompt 清晰可执行；字段遵守指南中的结构、数量与长度限制。'
              + (isAssign ? '' : 'prompt 必须明确说话人按说话动词的主语判定（不是离引号最近的名字）：引号后动作/神态描写的主语才是说话人；「A对/向/朝/冲B道」A是说话人、B是听者；「B被A…道」施动者A是说话人；「他说道/她问道/又道」无名词主语时沿用上一个说话人（按性别线索对号）；引号前后既无主语也无说话动词时判旁白。')
              + 'prompt 必须要求输出角色特点标签并映射年龄段（老者/老人/老翁→elder、中年/大叔/大婶→middle、少女/青年/少年→young、孩童/小孩/儿童→child），分配时按性别→年龄段→特点标签匹配。'
              + '注意：生成的是适用于任意书籍的通用规则，禁止照搬或参考指南中的示例书名、角色名、别名、人物关系和剧情；'
              + 'roles 必须为空数组 []；prompt 中不得出现任何具体角色名或书名，只描述通用的判定/分配原则；'
              + 'genderVoices 仅可使用通用音色关键词。';
          const userPrompt: string = `官方生成指南：\n${guideText}\n\n` + bookScopePrompt
            + `输出 JSON 结构参考：${schemaHint}`;
          this.aiGeneratingTip = `正在生成${kindLabel}…`;
          let lastError: Error = new Error('AI规则生成失败，请重试');
          for (let attempt: number = 0; attempt < 2 && output.trim().length === 0; attempt++) {
            if (token !== this.aiGenerateSeq) {
              return;
            }
            try {
              output = await this.requestOnlineRule(ai, systemPrompt, userPrompt);
            } catch (error) {
              lastError = error instanceof Error ? error : new Error('AI调用失败');
              if (token !== this.aiGenerateSeq) {
                return;
              }
            }
          }
          if (output.trim().length === 0 && !localReady) {
            throw lastError;
          }
        }
      }
      if (output.trim().length === 0 && localReady) {
        if (token !== this.aiGenerateSeq) {
          return;
        }
        this.aiGeneratingTip = `正在用端侧AI生成${bindBook ? '本书' : ''}${kindLabel}…`;
        output = await FqVoiceLlmAttributor.runText(context,
          this.buildCompactRulePrompt(kind, bindBook, bookContext), 1024);
      }
      if (token !== this.aiGenerateSeq) {
        return;
      }
      if (output.trim().length === 0) {
        throw new Error('AI未返回有效内容，请稍后重试');
      }
      const parsed: FqVoiceRule[] = fqParseVoiceRulesText(this.extractRuleJson(output));
      if (token !== this.aiGenerateSeq) {
        return;
      }
      if (parsed.length === 0) {
        throw new Error('AI生成的规则格式无效，请重试');
      }
      const rule: FqVoiceRule = parsed[0];
      rule.kind = kind;
      rule.source = 'json';
      if (bindBook) {
        // 本书专属规则：保留 AI 输出的本书角色，未给出时用本书画像补齐
        if (rule.roles.length === 0) {
          rule.roles = this.bookRolesToRuleRoles(bookProfile);
        }
        if (rule.name.trim().length === 0) {
          rule.name = `本书${isAssign ? 'AI音色分配规则' : 'AI识别规则'}`;
        }
      } else {
        // 通用规则：清空具体角色绑定，避免带入示例/上一本书的角色
        rule.roles = [];
        if (rule.name.trim().length === 0) {
          rule.name = isAssign ? 'AI自动生成音色分配规则' : 'AI自动生成识别规则';
        }
      }
      rule.name = rule.name.trim().substring(0, FQ_VOICE_RULE_NAME_MAX);
      if (FqVoiceRuleStore.put(rule) === null) {
        this.toast('AI规则数量已达上限');
        return;
      }
      if (bindBook) {
        FqVoiceRuleStore.setBookOverride(this.bookId, kind, rule.id);
      }
      this.reload();
      this.toast(`已生成${bindBook ? '本书' : ''}${kindLabel}：${rule.name}`);
    } catch (error) {
      if (token !== this.aiGenerateSeq) {
        return;
      }
      this.toast(error instanceof Error && error.message.length > 0
        ? error.message : 'AI规则生成失败，请重试');
    } finally {
      if (token === this.aiGenerateSeq) {
        this.aiGenerating = false;
        this.aiGeneratingTip = '';
      }
    }
  }

  /** 网络导入弹窗：输入规则订阅网址，确认后下载并导入。 */
  private openNetImportDialog(): void {
    DialogManager.InputTextField('网络导入AI规则', '', 'https://…',
      '输入AI规则订阅网址（JSON），下载后自动导入',
      (url: string): void => {
        void this.importRuleFromNet(url.trim());
      }, '下载');
  }

  /** 下载规则订阅并导入（与粘贴/文件导入共用解析与结果提示）。 */
  private async importRuleFromNet(url: string): Promise<void> {
    if (url.length === 0) {
      this.toast('请输入AI规则订阅网址');
      return;
    }
    if (this.netImporting) {
      return;
    }
    this.netImporting = true;
    this.toast('正在下载AI规则…');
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
        throw new Error('AI规则内容为空');
      }
      this.importParsed(text, '（网络）');
    } catch (error) {
      this.toast(error instanceof Error && error.message.length > 0
        ? error.message : '网络导入失败，请检查网址');
    } finally {
      client.destroy();
      this.netImporting = false;
    }
  }

  private pasteRuleJson(): void {
    DialogManager.InputMultiTextField('粘贴AI规则 JSON', '',
      '粘贴单条AI规则、AI规则数组或 {"rules":[...]}…',
      '支持自由文本 prompt 与结构化 roles/exclude/genderVoices 字段', 20000,
      (text: string, name: string): void => {
        this.importParsed(text, '', name);
      }, '导入', true);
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
      this.toast('导入失败，请确认文件为有效AI规则 JSON');
    }
  }

  /** 标题栏底部插槽高度（搜索框展开时占用一行）。 */
  private titleExtraHeight(): number {
    return this.showSearchBox ? RULES_SEARCH_ROW_HEIGHT : 0;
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
        focusController.requestFocus(RULES_SEARCH_FOCUS_ID);
      } catch (error) {
        // 组件未挂载时忽略
      }
    }, 320);
  }

  /** 搜索关键字是否命中规则（名称/描述/提示词/结构化摘要，忽略大小写）。 */
  private matchRule(rule: FqVoiceRule, keyword: string): boolean {
    return rule.name.toLowerCase().includes(keyword)
      || rule.description.toLowerCase().includes(keyword)
      || rule.prompt.toLowerCase().includes(keyword)
      || rule.structuredSummary().toLowerCase().includes(keyword);
  }

  /** 按搜索关键字过滤某类规则（读取 @Local 快照，增删改后标题计数与列表同步刷新）。 */
  private visibleRulesOfKind(kind: string): FqVoiceRule[] {
    const source: FqVoiceRule[] = kind === FQ_VOICE_RULE_KIND_ASSIGN ? this.assignRules : this.recognizeRules;
    const keyword: string = this.searchKeyword.trim().toLowerCase();
    if (keyword.length === 0) {
      return source;
    }
    const rows: FqVoiceRule[] = [];
    for (const rule of source) {
      if (this.matchRule(rule, keyword)) {
        rows.push(rule);
      }
    }
    return rows;
  }

  /** 批量模式下当前作用域的可见规则。 */
  private visibleBatchRules(): FqVoiceRule[] {
    if (this.batchKind.length > 0) {
      return this.visibleRulesOfKind(this.batchKind);
    }
    return this.visibleRulesOfKind(FQ_VOICE_RULE_KIND_RECOGNIZE)
      .concat(this.visibleRulesOfKind(FQ_VOICE_RULE_KIND_ASSIGN));
  }

  /** 某类或全部规则（kind 为空 = 全部）。 */
  private rulesOfKindOrAll(kind: string): FqVoiceRule[] {
    if (kind.length === 0) {
      return FqVoiceRuleStore.all().slice();
    }
    return FqVoiceRuleStore.rulesOfKind(kind);
  }

  private isSelected(id: string): boolean {
    return this.selectedIds.indexOf(id) >= 0;
  }

  private canBatchRule(rule: FqVoiceRule): boolean {
    return this.batchMode && (this.batchKind.length === 0 || rule.kind === this.batchKind);
  }

  private toggleSelected(id: string): void {
    this.getUIContext().animateTo({ duration: 200, curve: Curve.EaseInOut }, (): void => {
      const next: string[] = [];
      let found: boolean = false;
      for (const selected of this.selectedIds) {
        if (selected === id) {
          found = true;
        } else {
          next.push(selected);
        }
      }
      if (!found) {
        next.push(id);
      }
      this.selectedIds = next;
    });
  }

  private enterBatchMode(kind: string): void {
    this.getUIContext().animateTo({ duration: 220, curve: Curve.EaseInOut }, (): void => {
      this.batchKind = kind;
      this.batchMode = true;
      this.selectedIds = [];
    });
  }

  private exitBatchMode(): void {
    this.getUIContext().animateTo({ duration: 200, curve: Curve.EaseInOut }, (): void => {
      this.batchMode = false;
      this.batchKind = '';
      this.selectedIds = [];
    });
  }

  private allVisibleSelected(): boolean {
    const rows: FqVoiceRule[] = this.visibleBatchRules();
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
    const rows: FqVoiceRule[] = this.visibleBatchRules();
    if (this.allVisibleSelected()) {
      const next: string[] = [];
      for (const selected of this.selectedIds) {
        let inVisible: boolean = false;
        for (const rule of rows) {
          if (rule.id === selected) {
            inVisible = true;
            break;
          }
        }
        if (!inVisible) {
          next.push(selected);
        }
      }
      this.selectedIds = next;
      return;
    }
    const next: string[] = this.selectedIds.slice();
    for (const rule of rows) {
      if (next.indexOf(rule.id) < 0) {
        next.push(rule.id);
      }
    }
    this.selectedIds = next;
  }

  private selectedRules(): FqVoiceRule[] {
    const rows: FqVoiceRule[] = [];
    for (const rule of FqVoiceRuleStore.all()) {
      if (this.isSelected(rule.id)) {
        rows.push(rule);
      }
    }
    return rows;
  }

  private batchBarActions(): FqBatchBarAction[] {
    return [
      new FqBatchBarAction('selectAll', this.allVisibleSelected() ? '取消全选' : '全选', false,
        (): void => {
          this.toggleSelectAll();
        }),
      new FqBatchBarAction('share', '分享', false, (): void => {
        void this.shareRules(this.selectedRules());
      }),
      new FqBatchBarAction('export', '导出', false, (): void => {
        void this.exportRules(this.selectedRules(), '暂无可导出的AI规则');
      }),
      new FqBatchBarAction('delete', '删除', false, (): void => {
        this.confirmDeleteSelected();
      }),
    ];
  }

  /** 规则 JSON 导出文本。 */
  private rulesExportText(rows: FqVoiceRule[]): string {
    const records: Record<string, Object>[] = [];
    for (const rule of rows) {
      records.push(rule.toRecord());
    }
    return JSON.stringify(records);
  }

  /** 导出规则到 Download/<包名>/AI规则/。 */
  private async exportRules(rows: FqVoiceRule[], emptyMessage: string): Promise<void> {
    if (rows.length === 0) {
      this.toast(emptyMessage);
      return;
    }
    try {
      await fqExportTextFileSubdir(getContext(this), RULES_EXPORT_DIR,
        `fqhouse-voice-ai-rules-${Date.now()}.json`, this.rulesExportText(rows));
      this.toast(`已导出 ${rows.length} 条AI规则到「AI规则」文件夹`);
    } catch (error) {
      this.toast('导出失败，请重试');
    }
  }

  /** 分享规则：导出 JSON 文件后拉起系统分享面板。 */
  private async shareRules(rows: FqVoiceRule[]): Promise<void> {
    if (rows.length === 0) {
      this.toast('暂无可分享的AI规则');
      return;
    }
    try {
      const path: string = await fqExportTextFileSubdir(getContext(this), RULES_EXPORT_DIR,
        `fqhouse-voice-ai-rules-${Date.now()}.json`, this.rulesExportText(rows));
      const ok: boolean = FqShareKit.shareExportFile(path, `AI规则·${rows.length} 条.json`,
        '番茄之家·AI规则（可在AI规则页导入）');
      this.toast(ok ? '已打开分享面板' : '分享失败，请重试');
    } catch (error) {
      this.toast('分享失败，请重试');
    }
  }

  private confirmDeleteSelected(): void {
    const rows: FqVoiceRule[] = this.selectedRules();
    if (rows.length === 0) {
      this.toast('请先勾选要删除的AI规则');
      return;
    }
    const ids: string[] = [];
    for (const rule of rows) {
      ids.push(rule.id);
    }
    DialogManager.ShowConfirm('删除AI规则', `确定删除选中的 ${ids.length} 条AI规则？删除后不可恢复。`,
      '删除', (): void => {
        for (const id of ids) {
          FqVoiceRuleStore.remove(id);
        }
        this.exitBatchMode();
        this.reload();
        this.toast(`已删除 ${ids.length} 条AI规则`);
      });
  }

  private confirmDeleteRows(rows: FqVoiceRule[], title: string): void {
    if (rows.length === 0) {
      this.toast('暂无可删除的AI规则');
      return;
    }
    const ids: string[] = [];
    for (const rule of rows) {
      ids.push(rule.id);
    }
    DialogManager.ShowConfirm(title, `确定删除全部 ${ids.length} 条AI规则？删除后不可恢复。`,
      '删除', (): void => {
        for (const id of ids) {
          FqVoiceRuleStore.remove(id);
        }
        this.exitBatchMode();
        this.reload();
        this.toast(`已删除 ${ids.length} 条AI规则`);
      });
  }

  /** 分类小标题右侧菜单：批量操作 / 导出 / 分享 / 删除。 */
  private openKindMenu(kind: string): void {
    const items: FqMenuItem[] = [];
    const batchItem: FqMenuItem = new FqMenuItem();
    batchItem.icon = $r('sys.symbol.list_bullet');
    batchItem.label = this.batchMode && this.batchKind === kind ? '退出批量操作' : '批量操作';
    batchItem.onAction = (): void => {
      FqMenu.dismiss();
      if (this.batchMode && this.batchKind === kind) {
        this.exitBatchMode();
      } else {
        this.enterBatchMode(kind);
      }
    };
    items.push(batchItem);
    const exportItem: FqMenuItem = new FqMenuItem();
    exportItem.icon = $r('sys.symbol.download');
    exportItem.label = '导出';
    exportItem.onAction = (): void => {
      FqMenu.dismiss();
      void this.exportRules(this.rulesOfKindOrAll(kind), '暂无可导出的AI规则');
    };
    items.push(exportItem);
    const shareItem: FqMenuItem = new FqMenuItem();
    shareItem.icon = $r('sys.symbol.share');
    shareItem.label = '分享';
    shareItem.onAction = (): void => {
      FqMenu.dismiss();
      void this.shareRules(this.rulesOfKindOrAll(kind));
    };
    items.push(shareItem);
    const deleteItem: FqMenuItem = new FqMenuItem();
    deleteItem.icon = $r('sys.symbol.trash');
    deleteItem.label = '删除';
    deleteItem.onAction = (): void => {
      FqMenu.dismiss();
      this.confirmDeleteRows(this.rulesOfKindOrAll(kind),
        kind === FQ_VOICE_RULE_KIND_ASSIGN ? '删除AI音色分配规则' : '删除AI识别规则');
    };
    items.push(deleteItem);
    FqMenu.open(this.getUIContext(),
      kind === FQ_VOICE_RULE_KIND_ASSIGN ? ANCHOR_SECTION_ASSIGN_MENU : ANCHOR_SECTION_RECOGNIZE_MENU, items);
  }

  /** 规则生成方法二级菜单：AI识别规则生成方法 / AI音色分配规则生成方法。 */
  private buildRuleGuideSubItems(): FqMenuItem[] {
    const subItems: FqMenuItem[] = [];
    const recognizeItem: FqMenuItem = new FqMenuItem();
    recognizeItem.label = 'AI识别规则生成方法';
    recognizeItem.onAction = (): void => {
      FqMenu.dismiss();
      this.openRuleGuideLink(AI_RECOGNIZE_RULE_GUIDE_URL);
    };
    subItems.push(recognizeItem);
    const assignItem: FqMenuItem = new FqMenuItem();
    assignItem.label = 'AI音色分配规则生成方法';
    assignItem.onAction = (): void => {
      FqMenu.dismiss();
      this.openRuleGuideLink(AI_ASSIGN_RULE_GUIDE_URL);
    };
    subItems.push(assignItem);
    return subItems;
  }

  /** 用系统浏览器打开规则生成方法链接。 */
  private openRuleGuideLink(url: string): void {
    if (url.length === 0) {
      this.toast('链接待补充');
      return;
    }
    const context: common.UIAbilityContext | null = appState.abilityContext;
    if (context === null) {
      this.toast('打开链接失败');
      return;
    }
    context.openLink(url, { appLinkingOnly: false }).catch((_error: BusinessError): void => {
      this.toast('打开链接失败');
    });
  }

  /** 标题栏更多菜单：批量操作 / 导出全部 / 分享全部 / 删除全部 / 规则生成方法。 */
  private openMoreMenu(): void {
    const items: FqMenuItem[] = [];
    const batchItem: FqMenuItem = new FqMenuItem();
    batchItem.icon = $r('sys.symbol.list_bullet');
    batchItem.label = this.batchMode ? '退出批量操作' : '批量操作';
    batchItem.onAction = (): void => {
      FqMenu.dismiss();
      if (this.batchMode) {
        this.exitBatchMode();
      } else {
        this.enterBatchMode('');
      }
    };
    items.push(batchItem);
    const exportItem: FqMenuItem = new FqMenuItem();
    exportItem.icon = $r('sys.symbol.download');
    exportItem.label = '导出全部';
    exportItem.onAction = (): void => {
      FqMenu.dismiss();
      void this.exportRules(this.rulesOfKindOrAll(''), '暂无可导出的AI规则');
    };
    items.push(exportItem);
    const shareItem: FqMenuItem = new FqMenuItem();
    shareItem.icon = $r('sys.symbol.share');
    shareItem.label = '分享全部';
    shareItem.onAction = (): void => {
      FqMenu.dismiss();
      void this.shareRules(this.rulesOfKindOrAll(''));
    };
    items.push(shareItem);
    const deleteItem: FqMenuItem = new FqMenuItem();
    deleteItem.icon = $r('sys.symbol.trash');
    deleteItem.label = '删除全部';
    deleteItem.onAction = (): void => {
      FqMenu.dismiss();
      this.confirmDeleteRows(this.rulesOfKindOrAll(''), '删除全部AI规则');
    };
    items.push(deleteItem);
    const guideItem: FqMenuItem = new FqMenuItem();
    guideItem.icon = $r('sys.symbol.doc_text');
    guideItem.label = '规则生成方法';
    guideItem.subItems = this.buildRuleGuideSubItems();
    items.push(guideItem);
    FqMenu.open(this.getUIContext(), ANCHOR_MORE_TITLE, items);
  }

  private selectorValue(isBook: boolean, kind: string): string {
    const isAssign: boolean = kind === FQ_VOICE_RULE_KIND_ASSIGN;
    if (isBook) {
      return isAssign ? this.bookAssignLabel : this.bookRecognizeLabel;
    }
    return isAssign ? this.globalAssignLabel : this.globalRecognizeLabel;
  }

  @Builder
  private SelectorRow(icon: Resource, title: string, anchorId: string, isBook: boolean, kind: string) {
    Row({ space: 12 }) {
      SymbolGlyph(icon)
        .fontSize(20)
        .fontColor([appState.accentColor])
      Column({ space: 2 }) {
        Text(title)
          .fontSize(13.5)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('sys.color.font_primary'))
        Text(this.selectorValue(isBook, kind))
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
        Text(rule.kind === FQ_VOICE_RULE_KIND_ASSIGN ? 'AI音色分配规则' : 'AI识别规则')
          .fontSize(10.5)
          .fontColor(appState.accentColor)
          .padding({ left: 8, right: 8, top: 3, bottom: 3 })
          .backgroundColor($r('sys.color.comp_background_tertiary'))
          .borderRadius(10)
        Text(rule.source === 'json' ? 'JSON' : '文本')
          .fontSize(10.5)
          .fontColor($r('sys.color.font_secondary'))
        if (this.canBatchRule(rule)) {
          SymbolGlyph(this.isSelected(rule.id)
            ? $r('sys.symbol.checkmark_circle_fill') : $r('sys.symbol.circle'))
            .fontSize(24)
            .fontColor([this.isSelected(rule.id) ? appState.accentColor
              : $r('sys.color.icon_tertiary')])
        }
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
      if (!this.batchMode) {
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
    }
    .width('100%')
    .padding(14)
    .backgroundColor($r('sys.color.comp_background_tertiary'))
    .borderRadius(16)
    .alignItems(HorizontalAlign.Start)
    .onClick((): void => {
      if (this.canBatchRule(rule)) {
        this.toggleSelected(rule.id);
      }
    })
  }

  /** 标题栏底部插槽：搜索框（对齐正文规则页）。 */
  @Builder
  private TitleExtraBuilder() {
    Column() {
      if (this.showSearchBox) {
        CommonSearch({
          searchValue: this.searchInput,
          placeholderValue: '搜索AI规则名称或内容',
          focusId: RULES_SEARCH_FOCUS_ID,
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
  }

  build() {
    CommonNav({
      titleBarOp: FqTitleBarThreeMenusOptions(
        this.batchMode ? `已选 ${this.selectedIds.length} 条` : 'AI规则',
        $r('sys.symbol.plus'), 'add', (): void => {
          this.openImportMenu();
        },
        $r('sys.symbol.magnifyingglass'), 'search', (): void => {
          this.toggleSearchBox();
        },
        $r('sys.symbol.dot_grid_2x2'), 'more', (): void => {
          this.openMoreMenu();
        },
        this.bookId.length > 0 ? `本书：${this.bookTitle}` : 'AI识别与AI音色分配规则', {
          builder: (): void => {
            this.TitleExtraBuilder();
          },
          height: this.titleExtraHeight(),
        }),
      scroller: this.scroller,
      isSearchBarScroller: false,
      doubleTapToTop: true,
      backPressed: (): boolean => {
        if (this.aiGenerating) {
          this.cancelAiGeneration();
          this.toast('已取消AI规则生成');
          return true;
        }
        if (this.batchMode) {
          this.exitBatchMode();
          return true;
        }
        return false;
      },
    }) {
      Stack({ alignContent: Alignment.Top }) {
        List({ space: 12, scroller: this.scroller }) {
          if (this.bookId.length > 0) {
          ListItem() {
            this.SectionTitle(`本书AI规则（${this.bookTitle}）`)
          }
          ListItem() {
            this.SelectorRow($r('sys.symbol.person_2'), '本书AI识别规则',
              ANCHOR_BOOK_RECOGNIZE, true, FQ_VOICE_RULE_KIND_RECOGNIZE)
          }
          ListItem() {
            this.SelectorRow($r('sys.symbol.person_badge_waveform'), '本书AI音色分配规则',
              ANCHOR_BOOK_ASSIGN, true, FQ_VOICE_RULE_KIND_ASSIGN)
          }
        }
        ListItem() {
          this.SectionTitle('全局AI规则')
        }
        ListItem() {
          this.SelectorRow($r('sys.symbol.person_2'), '全局AI识别规则',
            ANCHOR_GLOBAL_RECOGNIZE, false, FQ_VOICE_RULE_KIND_RECOGNIZE)
        }
        ListItem() {
          this.SelectorRow($r('sys.symbol.person_badge_waveform'), '全局AI音色分配规则',
            ANCHOR_GLOBAL_ASSIGN, false, FQ_VOICE_RULE_KIND_ASSIGN)
        }
        ListItem() {
          Row({ space: 8 }) {
            Column()
              .width(3.5)
              .height(15)
              .borderRadius(2)
              .backgroundColor(appState.accentColor)
            Text(`AI识别规则（${this.visibleRulesOfKind(FQ_VOICE_RULE_KIND_RECOGNIZE).length}）`)
              .fontSize(16)
              .fontWeight(FontWeight.Bold)
              .fontColor($r('sys.color.font_primary'))
            Blank()
            Row() {
              SymbolGlyph($r('sys.symbol.dot_grid_2x2'))
                .fontSize(17)
                .fontColor([$r('sys.color.icon_secondary')])
            }
            .id(ANCHOR_SECTION_RECOGNIZE_MENU)
            .padding({ left: 8, right: 4, top: 6, bottom: 6 })
            .onClick((): void => {
              this.openKindMenu(FQ_VOICE_RULE_KIND_RECOGNIZE);
            })
          }
          .width('100%')
          .padding({ top: 4 })
          .alignItems(VerticalAlign.Center)
        }
          if (this.recognizeRules.length === 0) {
            ListItem() {
              FqCacheEmptyView({
                icon: $r('sys.symbol.person_2'),
                tint: '#FF3B82F6',
                title: '暂无AI识别规则',
                subtitle: '点击右上角 + 导入或粘贴文本创建',
                heightValue: 170,
              })
            }
          } else if (this.visibleRulesOfKind(FQ_VOICE_RULE_KIND_RECOGNIZE).length === 0) {
            ListItem() {
              FqCacheEmptyView({
                icon: $r('sys.symbol.person_2'),
                tint: '#FF3B82F6',
                title: '没有匹配的AI规则',
                subtitle: '换个关键字试试，或清空搜索',
                heightValue: 170,
              })
            }
          } else {
            ForEach(this.visibleRulesOfKind(FQ_VOICE_RULE_KIND_RECOGNIZE), (rule: FqVoiceRule) => {
              ListItem() {
                this.RuleCard(rule)
              }
            }, (rule: FqVoiceRule): string =>
              `rec_${rule.id}_${this.version}_${this.isSelected(rule.id) ? '1' : '0'}`)
          }
          ListItem() {
            Row({ space: 8 }) {
              Column()
                .width(3.5)
                .height(15)
                .borderRadius(2)
                .backgroundColor(appState.accentColor)
              Text(`AI音色分配规则（${this.visibleRulesOfKind(FQ_VOICE_RULE_KIND_ASSIGN).length}）`)
                .fontSize(16)
                .fontWeight(FontWeight.Bold)
                .fontColor($r('sys.color.font_primary'))
              Blank()
              Row() {
                SymbolGlyph($r('sys.symbol.dot_grid_2x2'))
                  .fontSize(17)
                  .fontColor([$r('sys.color.icon_secondary')])
              }
              .id(ANCHOR_SECTION_ASSIGN_MENU)
              .padding({ left: 8, right: 4, top: 6, bottom: 6 })
              .onClick((): void => {
                this.openKindMenu(FQ_VOICE_RULE_KIND_ASSIGN);
              })
            }
            .width('100%')
            .padding({ top: 4 })
            .alignItems(VerticalAlign.Center)
          }
          if (this.assignRules.length === 0) {
            ListItem() {
              FqCacheEmptyView({
                icon: $r('sys.symbol.person_badge_waveform'),
                tint: '#FF3B82F6',
                title: '暂无AI音色分配规则',
                subtitle: '点击右上角 + 导入或粘贴文本创建',
                heightValue: 170,
              })
            }
          } else if (this.visibleRulesOfKind(FQ_VOICE_RULE_KIND_ASSIGN).length === 0) {
            ListItem() {
              FqCacheEmptyView({
                icon: $r('sys.symbol.person_badge_waveform'),
                tint: '#FF3B82F6',
                title: '没有匹配的AI规则',
                subtitle: '换个关键字试试，或清空搜索',
                heightValue: 170,
              })
            }
          } else {
            ForEach(this.visibleRulesOfKind(FQ_VOICE_RULE_KIND_ASSIGN), (rule: FqVoiceRule) => {
              ListItem() {
                this.RuleCard(rule)
              }
            }, (rule: FqVoiceRule): string =>
              `asg_${rule.id}_${this.version}_${this.isSelected(rule.id) ? '1' : '0'}`)
          }
        }
        .width('100%')
        .height('100%')
        .padding({ left: 16, right: 16 })
        .contentStartOffset(appState.topRect + FQ_TITLE_BAR_INSET
          + (this.showSearchBox ? RULES_SEARCH_ROW_HEIGHT : 0))
        .contentEndOffset(appState.bottomRect + 24
          + (this.batchMode ? RULES_BATCH_BAR_HEIGHT : 0))
        .scrollBar(BarState.Off)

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

        // 「+」菜单锚点（标题栏三个菜单中最左一个：右缘偏移两个菜单位 96 + 16）
        Row() {
          Column()
            .id(ANCHOR_IMPORT_TITLE)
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
            .id(ANCHOR_MORE_TITLE)
            .width(24)
            .height(24)
        }
        .width('100%')
        .justifyContent(FlexAlign.End)
        .padding({ right: 16 })
        .margin({ top: appState.topRect + 16 })

        if (this.aiGenerating) {
          Column({ space: 12 }) {
            CommonLoading({ sizeValue: 34, loadColor: appState.accentColor })
            Text(this.aiGeneratingTip)
              .fontSize(14)
              .fontColor($r('sys.color.font_primary'))
          }
          .width('100%')
          .height('100%')
          .justifyContent(FlexAlign.Center)
          .alignItems(HorizontalAlign.Center)
          .backgroundColor('#66000000')
          .onClick((): void => {
          })
        }
      }
      .width('100%')
      .height('100%')
    }
  }
}
